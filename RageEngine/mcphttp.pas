unit mcphttp;

{ Loopback HTTP transport for the MCP server, on top of fphttpserver (FCL only, testable standalone).
  It adds what the FCL server lacks:
  - a start that reports whether the port is really listening, on a port nobody else can share;
  - a 413 answer sent before an oversized body is read, 411 for chunked bodies;
  - a stop that always returns (the FCL one leaves the thread blocked in accept);
  - a guard against a body longer than its Content-Length overflowing the FCL read buffer;
  - a read deadline, so a silent client cannot keep a connection, and therefore Stop, waiting. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, syncobjs, sockets, ssockets, fphttpserver;

const
  HTTP_MAX_HEADER_BYTES = 16 * 1024;
  HTTP_MAX_BODY_BYTES = 16 * 1024 * 1024;   // hard cap; the request handler applies its own, lower one
  HTTP_READ_DEADLINE_MS = 10000;            // from accept to the last byte of the request
  HTTP_SEND_TIMEOUT_MS = 5000;
  HTTP_THREAD_START_MS = 30000;             // a new thread can take seconds on a loaded machine

type
  TLoopbackHTTPServer = class(TFPHTTPServer)
  private
    FReady: TEvent;          // set when listening, or when the accept loop ended
    FListening: Boolean;
    FStopping: Boolean;
    FActive: LongInt;        // connection threads still running
    FMaxBody: Integer;       // larger declared bodies are refused with 413
    procedure AcceptIdle(Sender: TObject);
    procedure MarkListening;
  protected
    function GetSocketHandler(const ASecure: Boolean): TSocketHandler; override;
    function CreateConnection(Data: TSocketStream): TFPHTTPConnection; override;
    function CreateConnectionThread(Conn: TFPHTTPConnection): TFPHTTPConnectionThread; override;
    procedure DoConnect(Sender: TObject; Data: TSocketStream); override;
    procedure CreateServerSocket; override;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
  end;

  { Owns the server and runs its accept loop. }
  TLoopbackListener = class(TThread)
  private
    FServer: TLoopbackHTTPServer;
    FPort: Word;
    FError: string;
    FStarted: Boolean;
    FRunning: TEvent;   // the accept thread got the CPU
  protected
    procedure Execute; override;
  public
    constructor Create(APort: Word; AOnRequest: THTTPServerRequestHandler);
    destructor Destroy; override;
    { Starts listening. False, with the reason, when the port cannot be opened.
      TimeoutMs counts from the moment the new thread actually runs. }
    function Listen(TimeoutMs: Cardinal; out ErrorText: string): Boolean;
    { Stops accepting and waits for the running requests, serving Synchronize calls meanwhile. }
    procedure Shutdown;
    function ActiveConnections: Integer;
    procedure SetMaxBody(Bytes: Integer);
    property Port: Word read FPort;
  end;

{ True when the client closed its side: it will not read an answer. Any further input is discarded.
  Call it only after the whole request was read. }
function ClientGone(Connection: TFPHTTPConnection): Boolean;

implementation

uses
  winsock2;

const
  SO_EXCLUSIVE = -5;   // SO_EXCLUSIVEADDRUSE: not even a socket with SO_REUSEADDR can share the port
  DRAIN_LIMIT = 4 * 1024 * 1024;

type
  { One client socket. While the headers are read it hands out one byte per call, so the FCL
    connection never buffers body bytes: it copies that whole buffer into a string sized by
    Content-Length, which overflows the heap when a client sends more than it declared. }
  TGuardedSocketHandler = class(TSocketHandler)
  private
    FServer: TLoopbackHTTPServer;
    FDeadline: QWord;
    FHeaderBytes, FEndMatch: Integer;
    FInBody: Boolean;
  public
    function Recv(const Buffer; Count: Integer): Integer; override;
  end;

  TGuardedConnection = class(TFPHTTPConnection)
  private
    procedure DiscardUnread;
    procedure Refuse(const Status, Text: AnsiString; Drain: Int64);
  protected
    procedure SetupSocket; override;
    procedure ReadRequestContent(ARequest: TFPHTTPConnectionRequest); override;
  public
    destructor Destroy; override;
  end;

  TCountedConnectionThread = class(TFPHTTPConnectionThread)
  private
    FServer: TLoopbackHTTPServer;
  public
    constructor CreateCounted(AServer: TLoopbackHTTPServer; AConnection: TFPHTTPConnection);
    procedure Execute; override;
  end;

function ClientGone(Connection: TFPHTTPConnection): Boolean;
var
  Readable: TFDSet;
  NoWait: TTimeVal;
  Buf: array[0..1023] of Byte;
  H: TSocket;
begin
  if (Connection = nil) or (Connection.Socket = nil) then Exit(True);
  H := Connection.Socket.Handle;
  FD_ZERO(Readable);
  FD_SET(H, Readable);
  NoWait.tv_sec := 0;
  NoWait.tv_usec := 0;
  if select(0, @Readable, nil, nil, @NoWait) <= 0 then Exit(False);
  Result := winsock2.recv(H, Buf, SizeOf(Buf), 0) <= 0;
end;

{ TGuardedSocketHandler }

function TGuardedSocketHandler.Recv(const Buffer; Count: Integer): Integer;
var
  Readable: TFDSet;
  Wait: TTimeVal;
  R: Integer;
  B: Byte;
begin
  // wait in short slices so that Stop and the deadline are noticed
  repeat
    if FServer.FStopping or (GetTickCount64 > FDeadline) then Exit(-1);
    FD_ZERO(Readable);
    FD_SET(Socket.Handle, Readable);
    Wait.tv_sec := 0;
    Wait.tv_usec := 100000;
    R := select(0, @Readable, nil, nil, @Wait);
    if R < 0 then Exit(-1);
  until R > 0;

  if not FInBody and (Count > 1) then Count := 1;
  Result := inherited Recv(Buffer, Count);
  if FInBody or (Result <> 1) then Exit;

  Inc(FHeaderBytes);
  if FHeaderBytes > HTTP_MAX_HEADER_BYTES then Exit(-1);
  B := PByte(@Buffer)^;
  // look for CR LF CR LF, the end of the headers
  if (B = 13) and not Odd(FEndMatch) then Inc(FEndMatch)
  else if (B = 10) and Odd(FEndMatch) then Inc(FEndMatch)
  else if B = 13 then FEndMatch := 1
  else FEndMatch := 0;
  FInBody := FEndMatch = 4;
end;

{ TGuardedConnection }

destructor TGuardedConnection.Destroy;
begin
  DiscardUnread;
  inherited Destroy;   // closes the socket
end;

procedure TGuardedConnection.DiscardUnread;
// Closing a socket that still holds input (a trailing CR LF, a body longer than declared) sends a
// reset instead of an orderly close, and the client may then lose the response it has not read yet.
var
  Readable: TFDSet;
  NoWait: TTimeVal;
  Buf: array[0..4095] of Byte;
  N, Total: Integer;
begin
  if Socket = nil then Exit;
  Total := 0;
  repeat
    FD_ZERO(Readable);
    FD_SET(Socket.Handle, Readable);
    NoWait.tv_sec := 0;
    NoWait.tv_usec := 0;
    if select(0, @Readable, nil, nil, @NoWait) <= 0 then Break;
    N := recv(Socket.Handle, Buf, SizeOf(Buf), 0);
    Inc(Total, N);
  until (N <= 0) or (Total >= HTTP_MAX_BODY_BYTES);
end;

procedure TGuardedConnection.SetupSocket;
begin
  inherited SetupSocket;
  Socket.IOTimeout := HTTP_SEND_TIMEOUT_MS;
end;

procedure TGuardedConnection.Refuse(const Status, Text: AnsiString; Drain: Int64);
var
  Reply, Body: AnsiString;
  Buf: array[0..4095] of Byte;
  N: Integer;
begin
  Body := '{"error":"' + Text + '"}';
  Reply := 'HTTP/1.1 ' + Status + #13#10'Content-Type: application/json'#13#10'Content-Length: ' +
    IntToStr(Length(Body)) + #13#10'Connection: close'#13#10#13#10 + Body;
  Socket.WriteBuffer(Reply[1], Length(Reply));
  // take in what is still coming, or the close turns into a reset that loses the answer
  if Drain > DRAIN_LIMIT then Drain := DRAIN_LIMIT;
  winsock2.shutdown(Socket.Handle, SD_SEND);
  while Drain > 0 do
  begin
    N := Socket.Read(Buf, SizeOf(Buf));
    if N <= 0 then Break;
    Dec(Drain, N);
  end;
end;

procedure TGuardedConnection.ReadRequestContent(ARequest: TFPHTTPConnectionRequest);
var
  Max: Integer;
begin
  // checked before the FCL allocates or reads the body
  Max := TLoopbackHTTPServer(Server).FMaxBody;
  if ARequest.ContentLength > Max then
  begin
    Refuse('413 Payload Too Large', 'Request body too large', ARequest.ContentLength);
    Abort;
  end;
  inherited ReadRequestContent(ARequest);
end;

{ TCountedConnectionThread }

constructor TCountedConnectionThread.CreateCounted(AServer: TLoopbackHTTPServer;
  AConnection: TFPHTTPConnection);
begin
  FServer := AServer;
  InterlockedIncrement(AServer.FActive);
  try
    inherited CreateConnection(AConnection);
  except
    InterlockedDecrement(AServer.FActive);
    raise;
  end;
end;

procedure TCountedConnectionThread.Execute;
var
  Server: TLoopbackHTTPServer;
begin
  Server := FServer;
  try
    inherited Execute;   // handles the request and frees the connection
  finally
    InterlockedDecrement(Server.FActive);   // last use of the server by this thread
  end;
end;

{ TLoopbackHTTPServer }

constructor TLoopbackHTTPServer.Create(AOwner: TComponent);
begin
  inherited Create(AOwner);
  FReady := TEvent.Create(nil, True, False, '');
  Address := '127.0.0.1';
  Threaded := True;
  FMaxBody := HTTP_MAX_BODY_BYTES;
  // with an idle timeout the accept loop wakes up and can see that it has to stop
  AcceptIdleTimeout := 100;
  OnAcceptIdle := @AcceptIdle;
end;

destructor TLoopbackHTTPServer.Destroy;
begin
  inherited Destroy;
  FReady.Free;
end;

procedure TLoopbackHTTPServer.CreateServerSocket;
var
  Before: array of Byte;
  I, Size: Integer;
  P: Pointer;
  Exclusive: LongInt;
begin
  Size := InstanceSize;
  SetLength(Before, Size);
  Move(Pointer(Self)^, Before[0], Size);
  inherited CreateServerSocket;
  // The FCL keeps its TInetServer private and binds it with no hook in between: it is the one
  // field that just went from nil to an object. Set the option before Bind; a failure only means
  // the port stays as shareable as Windows leaves it.
  I := 0;
  while I + SizeOf(Pointer) <= Size do
  begin
    P := PPointer(PByte(Pointer(Self)) + I)^;
    if (PPointer(@Before[I])^ = nil) and (P <> nil) and (TObject(P) is TInetServer) then
    begin
      Exclusive := 1;
      winsock2.setsockopt(TInetServer(P).Socket, SOL_SOCKET, SO_EXCLUSIVE, @Exclusive, SizeOf(Exclusive));
      Break;
    end;
    Inc(I, SizeOf(Pointer));
  end;
end;

procedure TLoopbackHTTPServer.MarkListening;
begin
  if not FListening then
  begin
    FListening := True;
    FReady.SetEvent;
  end;
end;

procedure TLoopbackHTTPServer.AcceptIdle(Sender: TObject);
begin
  MarkListening;
  // on the accept thread: a stop requested before the loop started is not lost
  if FStopping then Active := False;
end;

procedure TLoopbackHTTPServer.DoConnect(Sender: TObject; Data: TSocketStream);
begin
  MarkListening;
  if FStopping then
  begin
    // under a steady stream of clients the loop is never idle
    Data.Free;
    Active := False;
    Exit;
  end;
  inherited DoConnect(Sender, Data);
end;

function TLoopbackHTTPServer.GetSocketHandler(const ASecure: Boolean): TSocketHandler;
var
  H: TGuardedSocketHandler;
begin
  H := TGuardedSocketHandler.Create;
  H.FServer := Self;
  H.FDeadline := GetTickCount64 + HTTP_READ_DEADLINE_MS;
  Result := H;
end;

function TLoopbackHTTPServer.CreateConnection(Data: TSocketStream): TFPHTTPConnection;
begin
  Result := TGuardedConnection.Create(Self, Data);
end;

function TLoopbackHTTPServer.CreateConnectionThread(Conn: TFPHTTPConnection): TFPHTTPConnectionThread;
begin
  Result := TCountedConnectionThread.CreateCounted(Self, Conn);
end;

{ TLoopbackListener }

constructor TLoopbackListener.Create(APort: Word; AOnRequest: THTTPServerRequestHandler);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FRunning := TEvent.Create(nil, True, False, '');
  FPort := APort;
  FServer := TLoopbackHTTPServer.Create(nil);
  FServer.Port := APort;
  FServer.OnRequest := AOnRequest;
end;

destructor TLoopbackListener.Destroy;
begin
  Shutdown;
  inherited Destroy;
  FreeAndNil(FServer);
  FreeAndNil(FRunning);
end;

procedure TLoopbackListener.Execute;
begin
  FRunning.SetEvent;
  try
    FServer.Active := True;   // blocks in the accept loop until stopped
  except
    on E: Exception do FError := E.Message;
  end;
  // the FCL keeps the socket when bind or listen raise
  FServer.FreeServerSocket;
  FServer.FReady.SetEvent;
end;

function TLoopbackListener.Listen(TimeoutMs: Cardinal; out ErrorText: string): Boolean;
begin
  FStarted := True;
  Start;
  FRunning.WaitFor(HTTP_THREAD_START_MS);
  FServer.FReady.WaitFor(TimeoutMs);
  Result := FServer.FListening;
  ErrorText := '';
  if Result then Exit;
  if FError <> '' then
    ErrorText := 'Port ' + IntToStr(FPort) + ' is not available (' + FError + ')'
  else
    ErrorText := 'The server did not start listening on port ' + IntToStr(FPort) + ' in time';
end;

procedure TLoopbackListener.Shutdown;
begin
  if not FStarted then Exit;
  FServer.FStopping := True;
  WaitFor;
  while FServer.FActive > 0 do
    if GetCurrentThreadId = MainThreadID then CheckSynchronize(10) else Sleep(10);
end;

procedure TLoopbackListener.SetMaxBody(Bytes: Integer);
begin
  if (Bytes > 0) and (Bytes <= HTTP_MAX_BODY_BYTES) then FServer.FMaxBody := Bytes;
end;

function TLoopbackListener.ActiveConnections: Integer;
begin
  Result := FServer.FActive;
end;

end.
