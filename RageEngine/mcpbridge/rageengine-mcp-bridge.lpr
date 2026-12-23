program rageengine_mcp_bridge;

{ stdio transport for RageEngine's local MCP endpoint: the native form of rageengine-mcp-bridge.py,
  with the same options, behaviour and messages (tests\test_bridge.py runs against both).

  Reads JSON-RPC messages from stdin, sends each to http://127.0.0.1:<port>/mcp and writes the
  answers (and progress notifications) to stdout. The token comes from RAGEENGINE_MCP_TOKEN or,
  without it, from the session file the running server writes, so a client configuration does not
  change when the server restarts. }

{$mode objfpc}{$H+}
{$APPTYPE CONSOLE}
{$codepage utf8}

uses
  Windows, WinSock2, SysUtils, Classes, base64, mcpjsonslice;

const
  MaxMessage = 1024 * 1024;              // one request
  MaxResponse = 32 * 1024 * 1024;        // everything received for one request
  MaxHeader = 64 * 1024;
  MaxParallel = 8;
  DefaultUrl = 'http://127.0.0.1:18337/mcp';
  ModernVersion = '2026-07-28';
  VersionMeta = 'io.modelcontextprotocol/protocolVersion';
  LF = #10;
  CRLF = #13#10;

type
  EUnavailable = class(Exception);
  ETransport = class(Exception);
  ECancelled = class(Exception);

  TMessage = record
    Payload: RawByteString;
    Method: RawByteString;
    IdRaw: RawByteString;       // as sent; '' for a notification
    IdKey: RawByteString;       // its value, to match answers and cancellations
    Version: RawByteString;     // params._meta protocol version, when it is text
    Name: RawByteString;        // params.name or params.uri, for the methods that send it as a header
    HasVersion, HasName, Modern: Boolean;
  end;

  TReplyHandler = procedure(const Text: RawByteString; const Root: TJsonSlice) of object;

  { one request being answered on its own thread }
  TSlot = record
    Busy: Boolean;
    Serial: Int64;
    Key: RawByteString;
    Modern: Boolean;
    Cancelled: LongInt;
    Thread: TThread;
  end;

  TForward = class
  private
    FMessage: TMessage;
    FCancel: PLongInt;
    FAnswered: Boolean;
    procedure Deliver(const Text: RawByteString; const Root: TJsonSlice);
    function Cancelled: Boolean;
  public
    constructor Create(const Message: TMessage; Cancel: PLongInt);
    procedure Run;
  end;

  THealth = class
    Reply: RawByteString;
    procedure Collect(const Text: RawByteString; const Root: TJsonSlice);
  end;

  TWorker = class(TThread)
  private
    FMessage: TMessage;
    FSlot: Integer;
  protected
    procedure Execute; override;
  public
    constructor Create(const Message: TMessage; Slot: Integer);
  end;

var
  UrlArgument: RawByteString;
  TokenEnvironment: RawByteString;
  SessionFile: UnicodeString;
  Timeout: Double = 120;
  LegacyVersion: RawByteString;     // negotiated by initialize
  OutputLock, SlotLock: TRTLCriticalSection;
  FreeSlots: THandle;               // semaphore
  Slots: array[0..MaxParallel - 1] of TSlot;
  NextSerial: Int64;

// ---- console ----------------------------------------------------------------------------------------

procedure WriteHandle(Handle: THandle; const S: RawByteString);
var
  Offset: SizeInt;
  Written: DWORD;
begin
  Offset := 0;
  while Offset < Length(S) do
  begin
    Written := 0;
    if not Windows.WriteFile(Handle, S[Offset + 1], Length(S) - Offset, Written, nil) or (Written = 0) then Exit;
    Inc(Offset, Written);
  end;
end;

// one message, one line: line breaks can only be white space in JSON
procedure Emit(const Text: RawByteString);
var
  Line: RawByteString;
  I, N: SizeInt;
begin
  SetLength(Line, Length(Text) + 1);
  N := 0;
  for I := 1 to Length(Text) do
    if not (Text[I] in [#10, #13]) then
    begin
      Inc(N);
      Line[N] := Text[I];
    end;
  Line[N + 1] := LF;
  SetLength(Line, N + 1);
  EnterCriticalSection(OutputLock);
  try
    WriteHandle(GetStdHandle(STD_OUTPUT_HANDLE), Line);
  finally
    LeaveCriticalSection(OutputLock);
  end;
end;

procedure Say(const Text: RawByteString);
begin
  EnterCriticalSection(OutputLock);
  try
    WriteHandle(GetStdHandle(STD_ERROR_HANDLE), Text + LF);
  finally
    LeaveCriticalSection(OutputLock);
  end;
end;

procedure Note(const Text: RawByteString);
begin
  Say('rageengine-mcp-bridge: ' + Text);
end;

procedure EmitError(const IdRaw: RawByteString; Code: Integer; const Message: RawByteString);
begin
  Emit('{"jsonrpc":"2.0","id":' + IdRaw + ',"error":{"code":' + IntToStr(Code) + ',"message":' +
    JsonQuote(Message) + '}}');
end;

// ---- where the server is ----------------------------------------------------------------------------

// The port of a local MCP endpoint, or 0 when the URL is anything else.
function LoopbackPort(const Url: RawByteString): Integer;
const
  Head = 'http://127.0.0.1:';
var
  I, Port: Integer;
begin
  Result := 0;
  if not SameText(Copy(Url, 1, Length(Head)), Head) then Exit;
  Port := 0;
  I := Length(Head) + 1;
  while (I <= Length(Url)) and (Url[I] in ['0'..'9']) do
  begin
    Port := Port * 10 + Ord(Url[I]) - Ord('0');
    if Port > 65535 then Exit;
    Inc(I);
  end;
  if (Port > 0) and (Copy(Url, I, MaxInt) = '/mcp') then Result := Port;
end;

function ReadWholeFile(const FileName: UnicodeString; out Data: RawByteString): Boolean;
var
  Handle: THandle;
  Size, Got: DWORD;
begin
  Result := False;
  Data := '';
  Handle := CreateFileW(PWideChar(FileName), GENERIC_READ,
    FILE_SHARE_READ or FILE_SHARE_WRITE or FILE_SHARE_DELETE, nil, OPEN_EXISTING, 0, 0);
  if Handle = INVALID_HANDLE_VALUE then Exit;
  try
    Size := GetFileSize(Handle, nil);
    if Size > 64 * 1024 then Exit;
    SetLength(Data, Size);
    Got := 0;
    if (Size > 0) and not Windows.ReadFile(Handle, Data[1], Size, Got, nil) then Exit;
    SetLength(Data, Got);
    Result := True;
  finally
    CloseHandle(Handle);
  end;
end;

function IsAlphaNumeric(const S: RawByteString): Boolean;
var
  I: Integer;
begin
  for I := 1 to Length(S) do
    if not (S[I] in ['0'..'9', 'a'..'z', 'A'..'Z']) then Exit(False);
  Result := S <> '';
end;

// The port and the token the server takes now.
procedure CurrentEndpoint(out Port: Integer; out Token: RawByteString);
const
  NotRunning = 'The RageEngine MCP server is not running (MCP menu > Start MCP Server)';
var
  Data, Url: RawByteString;
  Root, UrlValue, TokenValue: TJsonSlice;
begin
  if TokenEnvironment <> '' then
  begin
    if UrlArgument <> '' then Port := LoopbackPort(UrlArgument)
    else Port := LoopbackPort(DefaultUrl);
    Token := TokenEnvironment;
    Exit;
  end;
  if not ReadWholeFile(SessionFile, Data) then raise EUnavailable.Create(NotRunning);
  if Copy(Data, 1, 3) = #$EF#$BB#$BF then Delete(Data, 1, 3);
  if not JsonDocument(Data, Root) then raise EUnavailable.Create(NotRunning);
  UrlValue := JsonMember(Data, Root, 'url');
  TokenValue := JsonMember(Data, Root, 'token');
  if (UrlValue.Kind = jkNone) or (TokenValue.Kind = jkNone) then raise EUnavailable.Create(NotRunning);
  Url := JsonText(Data, UrlValue);
  Token := JsonText(Data, TokenValue);
  Port := LoopbackPort(Url);
  if (Port = 0) or not IsAlphaNumeric(Token) then
    raise EUnavailable.Create('The RageEngine session file is not usable');
  if (UrlArgument <> '') and (LoopbackPort(UrlArgument) <> Port) then
    raise EUnavailable.Create('The running RageEngine server is on port ' + IntToStr(Port) + ', not the configured one');
end;

// ---- HTTP -------------------------------------------------------------------------------------------

type
  TConnection = class
  private
    FSocket: TSocket;
    FCancel: PLongInt;
    FBuffer: RawByteString;    // received, not used yet
    FChunked, FDone: Boolean;
    FRemaining: Int64;         // of the body, or of the chunk; -1: until the server closes
    FReceived: Int64;
    procedure CheckCancelled;
    function Receive: Boolean;
    function ReadLine: RawByteString;
  public
    Status: Integer;
    Kind: RawByteString;       // media type of the answer
    constructor Create(Port: Integer; Cancel: PLongInt);
    destructor Destroy; override;
    procedure Send(const Data: RawByteString);
    procedure ReadHeaders;
    function ReadBody(out Piece: RawByteString): Boolean;
  end;

constructor TConnection.Create(Port: Integer; Cancel: PLongInt);
var
  Address: TSockAddrIn;
  Milliseconds: DWORD;
begin
  FCancel := Cancel;
  FSocket := INVALID_SOCKET;
  CheckCancelled;
  FSocket := WinSock2.socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
  if FSocket = INVALID_SOCKET then raise ETransport.Create('no socket');
  Milliseconds := Round(Timeout * 1000);
  if Milliseconds = 0 then Milliseconds := 1;
  setsockopt(FSocket, SOL_SOCKET, SO_SNDTIMEO, PAnsiChar(@Milliseconds), SizeOf(Milliseconds));
  FillChar(Address, SizeOf(Address), 0);
  Address.sin_family := AF_INET;
  Address.sin_port := htons(Port);
  Address.sin_addr.S_addr := htonl($7F000001);
  if WinSock2.connect(FSocket, TSockAddr(Address), SizeOf(Address)) <> 0 then
    raise ETransport.Create('cannot connect');
end;

destructor TConnection.Destroy;
begin
  if FSocket <> INVALID_SOCKET then closesocket(FSocket);
  inherited Destroy;
end;

procedure TConnection.CheckCancelled;
begin
  if (FCancel <> nil) and (InterlockedExchangeAdd(FCancel^, 0) <> 0) then raise ECancelled.Create('cancelled');
end;

procedure TConnection.Send(const Data: RawByteString);
var
  Offset: SizeInt;
  N: LongInt;
begin
  Offset := 0;
  while Offset < Length(Data) do
  begin
    CheckCancelled;
    N := WinSock2.send(FSocket, Data[Offset + 1], Length(Data) - Offset, 0);
    if N <= 0 then raise ETransport.Create('send failed');
    Inc(Offset, N);
  end;
end;

// adds what arrives to the buffer; False when the server closed. Looks for a cancellation ten times a
// second, so a stream that never ends by itself can be closed.
function TConnection.Receive: Boolean;
var
  Chunk: array[0..65535] of Byte;
  Readable: TFDSet;
  Wait: TTimeVal;
  Started: QWord;
  N, Old: LongInt;
begin
  Started := GetTickCount64;
  repeat
    CheckCancelled;
    FD_ZERO(Readable);
    FD_SET(FSocket, Readable);
    Wait.tv_sec := 0;
    Wait.tv_usec := 100000;
    N := select(0, @Readable, nil, nil, @Wait);
    if N < 0 then raise ETransport.Create('select failed');
    if N > 0 then Break;
    if GetTickCount64 - Started > Timeout * 1000 then raise ETransport.Create('timed out');
  until False;
  N := recv(FSocket, Chunk, SizeOf(Chunk), 0);
  if N < 0 then raise ETransport.Create('connection lost');
  if N = 0 then Exit(False);
  Inc(FReceived, N);
  if FReceived > MaxResponse + MaxHeader then raise ETransport.Create('Response exceeds transport limit');
  Old := Length(FBuffer);
  SetLength(FBuffer, Old + N);
  Move(Chunk, FBuffer[Old + 1], N);
  Result := True;
end;

function TConnection.ReadLine: RawByteString;
var
  At: SizeInt;
begin
  repeat
    At := Pos(LF, FBuffer);
    if At > 0 then Break;
    if (Length(FBuffer) > MaxHeader) or not Receive then raise ETransport.Create('incomplete answer');
  until False;
  Result := Copy(FBuffer, 1, At - 1);
  Delete(FBuffer, 1, At);
  if (Result <> '') and (Result[Length(Result)] = #13) then SetLength(Result, Length(Result) - 1);
end;

procedure TConnection.ReadHeaders;
var
  Line, Name, Value: RawByteString;
  At: SizeInt;
  Total: SizeInt;
begin
  repeat
    Line := ReadLine;
    if Copy(Line, 1, 5) <> 'HTTP/' then raise ETransport.Create('not an HTTP answer');
    At := Pos(' ', Line);
    Status := StrToIntDef(Copy(Line, At + 1, 3), 0);
    if (At = 0) or (Status < 100) then raise ETransport.Create('not an HTTP answer');
    Kind := '';
    FChunked := False;
    FRemaining := -1;
    Total := 0;
    repeat
      Line := ReadLine;
      if Line = '' then Break;
      Inc(Total, Length(Line));
      if Total > MaxHeader then raise ETransport.Create('headers too long');
      At := Pos(':', Line);
      if At = 0 then Continue;
      Name := LowerCase(Trim(Copy(Line, 1, At - 1)));
      Value := Trim(Copy(Line, At + 1, MaxInt));
      if Name = 'content-type' then
      begin
        At := Pos(';', Value);
        if At > 0 then Value := Copy(Value, 1, At - 1);
        Kind := LowerCase(Trim(Value));
      end
      else if Name = 'content-length' then
      begin
        FRemaining := StrToInt64Def(Value, -1);
        if FRemaining < 0 then raise ETransport.Create('bad Content-Length');
      end
      else if (Name = 'transfer-encoding') and (Pos('chunked', LowerCase(Value)) > 0) then
        FChunked := True;
    until False;
  until Status >= 200;
  if FChunked then FRemaining := 0;
  if (Status = 204) or (Status = 304) then
  begin
    FChunked := False;
    FRemaining := 0;
  end;
end;

// the next part of the body; False after the last one
function TConnection.ReadBody(out Piece: RawByteString): Boolean;
var
  Line: RawByteString;
  Take: Int64;
  At: SizeInt;
begin
  Piece := '';
  if FDone then Exit(False);
  if FChunked and (FRemaining = 0) then
  begin
    Line := ReadLine;
    At := Pos(';', Line);
    if At > 0 then Line := Copy(Line, 1, At - 1);
    FRemaining := StrToInt64Def('$' + Trim(Line), -1);
    if (FRemaining < 0) or (FRemaining > MaxResponse) then raise ETransport.Create('bad chunk');
    if FRemaining = 0 then
    begin
      FDone := True;
      Exit(False);
    end;
  end;
  if (not FChunked) and (FRemaining = 0) then Exit(False);
  if FBuffer = '' then
    if not Receive then
    begin
      if FRemaining < 0 then
      begin
        FDone := True;
        Exit(False);
      end;
      raise ETransport.Create('incomplete answer');
    end;
  Take := Length(FBuffer);
  if (FRemaining >= 0) and (Take > FRemaining) then Take := FRemaining;
  Piece := Copy(FBuffer, 1, Take);
  Delete(FBuffer, 1, Take);
  if FRemaining > 0 then
  begin
    Dec(FRemaining, Take);
    if FChunked and (FRemaining = 0) then ReadLine;    // the CRLF after the data
  end;
  Result := True;
end;

// A header value as the protocol wants it: plain when it can be, else =?base64?...?=
function HeaderValue(const Value: RawByteString): RawByteString;
var
  I: Integer;
  Plain: Boolean;
begin
  Plain := True;
  for I := 1 to Length(Value) do
    if not (Value[I] in [#32..#126]) then Plain := False;
  if (Value <> '') and ((Value[1] = ' ') or (Value[Length(Value)] = ' ')) then Plain := False;
  if (Copy(Value, 1, 9) = '=?base64?') and (Copy(Value, Length(Value) - 1, 2) = '?=') then Plain := False;
  if Plain then Result := Value
  else Result := '=?base64?' + EncodeStringBase64(Value) + '?=';
end;

function RequestHeaders(const Message: TMessage; const Token: RawByteString): RawByteString;
begin
  if (Pos(#13, Token) > 0) or (Pos(#10, Token) > 0) then raise ETransport.Create('bad token');
  Result := 'Content-Type: application/json' + CRLF +
    'Authorization: Bearer ' + Token + CRLF +
    'Accept: application/json, text/event-stream' + CRLF;
  if Message.HasVersion then
  begin
    Result := Result + 'MCP-Protocol-Version: ' + HeaderValue(Message.Version) + CRLF +
      'Mcp-Method: ' + HeaderValue(Message.Method) + CRLF;
    if Message.HasName then Result := Result + 'Mcp-Name: ' + HeaderValue(Message.Name) + CRLF;
  end
  else if (LegacyVersion <> '') and (Message.Method <> 'initialize') then
    Result := Result + 'MCP-Protocol-Version: ' + LegacyVersion + CRLF;
end;

// Sends one message. OnReply gets every JSON value the server answers with. Returns the HTTP status.
function Exchange(const Message: TMessage; Cancel: PLongInt; OnReply: TReplyHandler): Integer;

  procedure Deliver(const Text: RawByteString; Required: Boolean);
  var
    Root: TJsonSlice;
  begin
    if not JsonDocument(Text, Root) then
    begin
      if Required then raise ETransport.Create('the answer is not JSON');
      Exit;
    end;
    if OnReply <> nil then OnReply(Text, Root);
  end;

var
  Connection: TConnection;
  Port: Integer;
  Token, Piece, Raw, Line, Data: RawByteString;
  Pending: TMemoryStream;
  HaveData: Boolean;
  At, From: SizeInt;
  Total: Int64;

  procedure TakeLine(const Text: RawByteString);
  var
    I: Integer;
  begin
    if Copy(Text, 1, 5) = 'data:' then
    begin
      I := 6;
      while (I <= Length(Text)) and (Text[I] = ' ') do Inc(I);
      if HaveData then Data := Data + LF;
      Data := Data + Copy(Text, I, MaxInt);
      HaveData := True;
    end
    else if (Text = '') and HaveData then
    begin
      Deliver(Data, True);
      Data := '';
      HaveData := False;
    end;
  end;

begin
  CurrentEndpoint(Port, Token);
  Connection := TConnection.Create(Port, Cancel);
  try
    Connection.Send('POST /mcp HTTP/1.1' + CRLF + 'Host: 127.0.0.1:' + IntToStr(Port) + CRLF +
      'Accept-Encoding: identity' + CRLF + 'Content-Length: ' + IntToStr(Length(Message.Payload)) + CRLF +
      RequestHeaders(Message, Token) + 'Connection: close' + CRLF + CRLF);
    Connection.Send(Message.Payload);
    Connection.ReadHeaders;
    Result := Connection.Status;
    Total := 0;
    if Connection.Kind = 'text/event-stream' then
    begin
      Line := '';
      Data := '';
      HaveData := False;
      while Connection.ReadBody(Piece) do
      begin
        Inc(Total, Length(Piece));
        if Total > MaxResponse then raise ETransport.Create('Response exceeds transport limit');
        From := Length(Line);
        Line := Line + Piece;
        repeat
          At := Pos(LF, Line, From + 1);
          if At = 0 then Break;
          Raw := Copy(Line, 1, At - 1);
          Delete(Line, 1, At);
          From := 0;
          while (Raw <> '') and (Raw[Length(Raw)] = #13) do SetLength(Raw, Length(Raw) - 1);
          TakeLine(Raw);
        until False;
      end;
      if Line <> '' then TakeLine(Line);
      TakeLine('');
    end
    else
    begin
      Pending := TMemoryStream.Create;
      try
        while Connection.ReadBody(Piece) do
        begin
          if Piece <> '' then Pending.WriteBuffer(Piece[1], Length(Piece));
          if Pending.Size > MaxResponse then raise ETransport.Create('Response exceeds transport limit');
        end;
        SetLength(Raw, Pending.Size);
        if Raw <> '' then Move(Pending.Memory^, Raw[1], Pending.Size);
      finally
        Pending.Free;
      end;
      if Trim(Raw) <> '' then Deliver(Raw, Result < 400);
    end;
  finally
    Connection.Free;
  end;
end;

// ---- requests ---------------------------------------------------------------------------------------

// the value of an id, so that the server's way of writing it does not matter
function IdentityOf(const Text: RawByteString; const Value: TJsonSlice): RawByteString;
begin
  case Value.Kind of
    jkString: Result := 's' + JsonText(Text, Value);
    jkNumber: Result := 'n' + JsonRaw(Text, Value);
    jkNone: Result := 'null';
  else
    Result := JsonRaw(Text, Value);
  end;
end;

constructor TForward.Create(const Message: TMessage; Cancel: PLongInt);
begin
  FMessage := Message;
  FCancel := Cancel;
end;

function TForward.Cancelled: Boolean;
begin
  Result := (FCancel <> nil) and (InterlockedExchangeAdd(FCancel^, 0) <> 0);
end;

procedure TForward.Deliver(const Text: RawByteString; const Root: TJsonSlice);
var
  Id, Result_, Version: TJsonSlice;
  Reply, Negotiated: RawByteString;
  I: Integer;
  Ascii: Boolean;
begin
  if Cancelled or (Root.Kind <> jkObject) then Exit;
  Id := JsonMember(Text, Root, 'id');
  if (JsonMember(Text, Root, 'method').Kind <> jkNone) and (Id.Kind = jkNone) then
  begin
    Emit(Text);    // progress
    Exit;
  end;
  Result_ := JsonMember(Text, Root, 'result');
  if (Result_.Kind = jkNone) and (JsonMember(Text, Root, 'error').Kind = jkNone) then Exit;
  Reply := Text;
  if Id.Kind = jkNone then      // refused before the id was read
    Insert('"id":' + FMessage.IdRaw + ',', Reply, Root.Start + 1)
  else if Id.Kind = jkNull then
    Reply := Copy(Text, 1, Id.Start - 1) + FMessage.IdRaw + Copy(Text, Id.Start + Id.Len, MaxInt)
  else if IdentityOf(Text, Id) <> FMessage.IdKey then
    Exit;
  if (FMessage.Method = 'initialize') and (Result_.Kind = jkObject) then
  begin
    Version := JsonMember(Text, Result_, 'protocolVersion');
    if Version.Kind = jkString then
    begin
      Negotiated := JsonText(Text, Version);
      Ascii := True;
      for I := 1 to Length(Negotiated) do
        if not (Negotiated[I] in [#32..#126]) then Ascii := False;
      if Ascii then LegacyVersion := Negotiated;
    end;
  end;
  FAnswered := True;
  Emit(Reply);
end;

// Handles one request: emits the server's answer, or an error of our own.
procedure TForward.Run;
var
  Status: Integer;
  Text: RawByteString;
begin
  try
    Status := Exchange(FMessage, FCancel, @Deliver);
    if (Status = 401) and (TokenEnvironment = '') and not Cancelled and not FAnswered then
      Status := Exchange(FMessage, FCancel, @Deliver);    // the server restarted meanwhile
    if not FAnswered and not Cancelled then
    begin
      if Status = 401 then Text := 'The server refused the token'
      else Text := 'HTTP ' + IntToStr(Status) + ' from the server';
      EmitError(FMessage.IdRaw, -32000, Text);
    end;
  except
    on E: EUnavailable do
      if not Cancelled then EmitError(FMessage.IdRaw, -32000, E.Message);
    on E: ECancelled do ;
    on E: Exception do
      if not Cancelled then
      begin
        Note('request failed: ' + E.ClassName + ' ' + E.Message);
        EmitError(FMessage.IdRaw, -32000, 'Local transport failed');
      end;
  end;
end;

procedure Forward_(const Message: TMessage; Cancel: PLongInt);
var
  Job: TForward;
begin
  Job := TForward.Create(Message, Cancel);
  try
    Job.Run;
  finally
    Job.Free;
  end;
end;

procedure Notify(const Message: TMessage);
begin
  try
    Exchange(Message, nil, nil);
  except
    on E: Exception do Note('notification not delivered: ' + E.ClassName + ' ' + E.Message);
  end;
end;

constructor TWorker.Create(const Message: TMessage; Slot: Integer);
begin
  FMessage := Message;
  FSlot := Slot;
  inherited Create(False);
end;

procedure TWorker.Execute;
begin
  try
    Forward_(FMessage, @Slots[FSlot].Cancelled);
  finally
    EnterCriticalSection(SlotLock);
    Slots[FSlot].Busy := False;
    LeaveCriticalSection(SlotLock);
    ReleaseSemaphore(FreeSlots, 1, nil);
  end;
end;

procedure Start(const Message: TMessage);
var
  I: Integer;
begin
  WaitForSingleObject(FreeSlots, INFINITE);
  EnterCriticalSection(SlotLock);
  I := 0;
  while (I < MaxParallel - 1) and Slots[I].Busy do Inc(I);
  Slots[I].Busy := True;
  Inc(NextSerial);
  Slots[I].Serial := NextSerial;
  Slots[I].Key := Message.IdKey;
  Slots[I].Modern := Message.Modern;
  Slots[I].Cancelled := 0;
  LeaveCriticalSection(SlotLock);
  if Slots[I].Thread <> nil then
  begin
    Slots[I].Thread.WaitFor;
    Slots[I].Thread.Free;
  end;
  Slots[I].Thread := TWorker.Create(Message, I);
end;

// the newest running request with that id, or -1
function FindSlot(const Key: RawByteString): Integer;
var
  I: Integer;
begin
  Result := -1;
  for I := 0 to MaxParallel - 1 do
    if Slots[I].Busy and (Slots[I].Key = Key) and ((Result < 0) or (Slots[I].Serial > Slots[Result].Serial)) then
      Result := I;
end;

procedure Cancel(const Message: TMessage; const Key: RawByteString);
var
  I: Integer;
  Serial: Int64;
  Modern: Boolean;
begin
  Serial := 0;
  Modern := True;
  EnterCriticalSection(SlotLock);
  I := FindSlot(Key);
  if I >= 0 then
  begin
    Serial := Slots[I].Serial;
    Modern := Slots[I].Modern;
  end;
  LeaveCriticalSection(SlotLock);
  if I < 0 then Exit;
  // an old-style server does not take a closed connection as a cancel
  if not Modern then Notify(Message);
  EnterCriticalSection(SlotLock);
  if Slots[I].Busy and (Slots[I].Serial = Serial) then InterlockedExchange(Slots[I].Cancelled, 1);
  LeaveCriticalSection(SlotLock);
end;

procedure Handle(const Line: RawByteString);
var
  Text: RawByteString;
  Root, Version, Method, Id, Params, Meta, Named: TJsonSlice;
  Message: TMessage;
  First, Last: SizeInt;
  NameKey: RawByteString;
begin
  First := 1;
  Last := Length(Line);
  if Copy(Line, 1, 3) = #$EF#$BB#$BF then First := 4;
  while (First <= Last) and (Line[First] in [#9..#13, ' ']) do Inc(First);
  while (Last >= First) and (Line[Last] in [#9..#13, ' ']) do Dec(Last);
  Text := Copy(Line, First, Last - First + 1);
  if not JsonDocument(Text, Root) then
  begin
    EmitError('null', -32700, 'Invalid JSON message');
    Exit;
  end;
  Version := JsonMember(Text, Root, 'jsonrpc');
  Method := JsonMember(Text, Root, 'method');
  if (Root.Kind <> jkObject) or (Version.Kind <> jkString) or (JsonText(Text, Version) <> '2.0') or
     (Method.Kind <> jkString) then
  begin
    // a client's response to us: we never ask anything
    if not ((Root.Kind = jkObject) and ((JsonMember(Text, Root, 'result').Kind <> jkNone) or
       (JsonMember(Text, Root, 'error').Kind <> jkNone))) then
      EmitError('null', -32600, 'Invalid request');
    Exit;
  end;
  Message := Default(TMessage);
  Message.Payload := Text;
  Message.Method := JsonText(Text, Method);
  Id := JsonMember(Text, Root, 'id');
  Params := JsonMember(Text, Root, 'params');
  Meta := JsonMember(Text, Params, '_meta');
  Version := JsonMember(Text, Meta, VersionMeta);
  Message.Modern := Version.Kind <> jkNone;
  if Version.Kind = jkString then
  begin
    Message.HasVersion := True;
    Message.Version := JsonText(Text, Version);
    NameKey := '';
    if (Message.Method = 'tools/call') or (Message.Method = 'prompts/get') then NameKey := 'name';
    if Message.Method = 'resources/read' then NameKey := 'uri';
    if NameKey <> '' then
    begin
      Named := JsonMember(Text, Params, NameKey);
      if Named.Kind = jkString then
      begin
        Message.HasName := True;
        Message.Name := JsonText(Text, Named);
      end;
    end;
  end;
  if Id.Kind = jkNone then
  begin
    if Message.Method = 'notifications/cancelled' then
    begin
      if Params.Kind = jkObject then
        Cancel(Message, IdentityOf(Text, JsonMember(Text, Params, 'requestId')));
    end
    else
      Notify(Message);
    Exit;
  end;
  Message.IdRaw := JsonRaw(Text, Id);
  Message.IdKey := IdentityOf(Text, Id);
  if Message.Method = 'initialize' then
    Forward_(Message, nil)    // later messages depend on the answer
  else
    Start(Message);
end;

procedure Run;
var
  Input: THandle;
  Chunk: array[0..65535] of Byte;
  Got: DWORD;
  Buffer, Line: RawByteString;
  At, From, Old: SizeInt;
  Skipping: Boolean;
  I: Integer;
  Deadline, Now_: QWord;

  procedure Take(const Text: RawByteString);
  var
    K: SizeInt;
  begin
    for K := 1 to Length(Text) do
      if not (Text[K] in [#9..#13, ' ']) then
      begin
        Handle(Text);
        Exit;
      end;
  end;

begin
  Input := GetStdHandle(STD_INPUT_HANDLE);
  Buffer := '';
  Skipping := False;
  repeat
    Got := 0;
    if not Windows.ReadFile(Input, Chunk, SizeOf(Chunk), Got, nil) or (Got = 0) then Break;
    Old := Length(Buffer);
    SetLength(Buffer, Old + Got);
    Move(Chunk, Buffer[Old + 1], Got);
    From := Old;
    repeat
      At := Pos(LF, Buffer, From + 1);
      if At = 0 then Break;
      Line := Copy(Buffer, 1, At);
      Delete(Buffer, 1, At);
      From := 0;
      if Skipping then Skipping := False    // the rest of an oversized line
      else if Length(Line) > MaxMessage then EmitError('null', -32700, 'Invalid JSON message')
      else Take(Line);
    until False;
    if Length(Buffer) > MaxMessage then
    begin
      if not Skipping then EmitError('null', -32700, 'Invalid JSON message');
      Skipping := True;
    end;
    if Skipping then Buffer := '';
  until False;
  if (Buffer <> '') and not Skipping then Take(Buffer);
  // let the running requests finish
  Deadline := GetTickCount64 + Round((Timeout + 5) * 1000);
  for I := 0 to MaxParallel - 1 do
    if Slots[I].Thread <> nil then
    begin
      Now_ := GetTickCount64;
      if Now_ >= Deadline then Break;
      WaitForSingleObject(Slots[I].Thread.Handle, Deadline - Now_);
    end;
end;

procedure THealth.Collect(const Text: RawByteString; const Root: TJsonSlice);
var
  Value: TJsonSlice;
begin
  Value := JsonMember(Text, Root, 'result');
  if (Reply = '') and (Value.Kind <> jkNone) then Reply := JsonRaw(Text, Value);
end;

function Health: Integer;
var
  Message: TMessage;
  Collected: THealth;
  Status: Integer;
begin
  Message := Default(TMessage);
  Message.Method := 'server/discover';
  Message.Modern := True;
  Message.HasVersion := True;
  Message.Version := ModernVersion;
  Message.Payload := '{"jsonrpc":"2.0","id":"health","method":"server/discover","params":{"_meta":{"' +
    VersionMeta + '":"' + ModernVersion + '","io.modelcontextprotocol/clientCapabilities":{},' +
    '"io.modelcontextprotocol/clientInfo":{"name":"rageengine-mcp-bridge","version":"3"}}}}';
  Collected := THealth.Create;
  try
    try
      Status := Exchange(Message, nil, @Collected.Collect);
    except
      on E: Exception do
      begin
        Note('health check failed: ' + E.Message);
        Exit(1);
      end;
    end;
    if (Status <> 200) or (Collected.Reply = '') then
    begin
      Note('health check failed: HTTP ' + IntToStr(Status));
      Exit(1);
    end;
    Say(Collected.Reply);
    Result := 0;
  finally
    Collected.Free;
  end;
end;

// ---- command line -----------------------------------------------------------------------------------

function CommandLineToArgvW(lpCmdLine: PWideChar; var pNumArgs: LongInt): PPWideChar; stdcall;
  external 'shell32.dll';

function Environment(const Name: UnicodeString): UnicodeString;
var
  Size: DWORD;
begin
  Result := '';
  Size := GetEnvironmentVariableW(PWideChar(Name), nil, 0);
  if Size = 0 then Exit;
  SetLength(Result, Size);
  Size := GetEnvironmentVariableW(PWideChar(Name), PWideChar(Result), Size);
  SetLength(Result, Size);
end;

procedure Usage(const Problem: RawByteString);
const
  Line = 'usage: rageengine-mcp-bridge [-h] [--url URL] [--timeout TIMEOUT] [--health] [--session-file SESSION_FILE] [legacy_url]';
begin
  if Problem = '' then
  begin
    Emit(Line);
    Halt(0);
  end;
  Say(Line);
  Say('rageengine-mcp-bridge: error: ' + Problem);
  Halt(2);
end;

procedure ParseArguments(out HealthCheck: Boolean);
var
  Arguments: PPWideChar;
  Count, I: LongInt;
  Current, Name, Value, Url, Legacy: UnicodeString;
  At, Code: Integer;
  HasValue: Boolean;

  function Next: UnicodeString;
  begin
    if HasValue then Exit(Value);
    Inc(I);
    if I >= Count then Usage('argument ' + UTF8Encode(Name) + ': expected one argument');
    Result := Arguments[I];
  end;

begin
  HealthCheck := False;
  Url := '';
  Legacy := '';
  SessionFile := '';
  Count := 0;
  Arguments := CommandLineToArgvW(GetCommandLineW, Count);
  I := 1;
  while I < Count do
  begin
    Current := Arguments[I];
    Name := Current;
    Value := '';
    HasValue := False;
    At := Pos('=', Current);
    if (Copy(Current, 1, 2) = '--') and (At > 0) then
    begin
      Name := Copy(Current, 1, At - 1);
      Value := Copy(Current, At + 1, MaxInt);
      HasValue := True;
    end;
    if (Name = '-h') or (Name = '--help') then Usage('')
    else if Name = '--url' then Url := Next
    else if Name = '--health' then HealthCheck := True
    else if Name = '--session-file' then SessionFile := Next
    else if Name = '--timeout' then
    begin
      Val(Trim(UTF8Encode(Next)), Timeout, Code);
      if Code <> 0 then Usage('argument --timeout: invalid float value');
    end
    else if (Copy(Name, 1, 1) <> '-') and (Legacy = '') then Legacy := Current
    else Usage('unrecognized arguments: ' + UTF8Encode(Current));
    Inc(I);
  end;
  LocalFree(HLOCAL(Arguments));
  if Url = '' then Url := Legacy;
  UrlArgument := UTF8Encode(Url);
  if ((UrlArgument <> '') and (LoopbackPort(UrlArgument) = 0)) or not ((Timeout > 0) and (Timeout <= 600)) then
    Usage('Expected a local HTTP MCP endpoint and timeout in (0, 600].');
  if SessionFile = '' then
  begin
    SessionFile := Environment('LOCALAPPDATA');
    if (SessionFile <> '') and (SessionFile[Length(SessionFile)] <> '\') then SessionFile := SessionFile + '\';
    SessionFile := SessionFile + 'RageEngine\mcp-session.json';
  end;
  TokenEnvironment := UTF8Encode(Environment('RAGEENGINE_MCP_TOKEN'));
end;

var
  Data: TWSAData;
  HealthCheck: Boolean;
  I, Code: Integer;
begin
  SetMultiByteConversionCodePage(CP_UTF8);
  InitCriticalSection(OutputLock);
  InitCriticalSection(SlotLock);
  FreeSlots := CreateSemaphore(nil, MaxParallel, MaxParallel, nil);
  if WSAStartup($0202, Data) <> 0 then Halt(1);
  ParseArguments(HealthCheck);
  Code := 0;
  if HealthCheck then Code := Health
  else Run;
  // a request that is still running after its timeout must not keep the process alive
  for I := 0 to MaxParallel - 1 do
    if (Slots[I].Thread <> nil) and not Slots[I].Thread.Finished then ExitProcess(Code);
  Halt(Code);
end.
