program mcphttp_test;
{ Transport checks without the GUI: start failures are reported, Stop always returns,
  and hostile requests neither crash the server nor keep it from stopping.
  On a busy machine a new thread can take seconds to run, so the checks wait for the state they
  need (requests answered, handler entered) instead of sleeping for a fixed time. }
{$mode objfpc}{$H+}
uses
  SysUtils, Classes, syncobjs, ssockets, fphttpserver, mcphttp;

var
  PORT: Word;          // picked at start: two runs at once must not share one
  Fails: Integer = 0;
  Answered: LongInt = 0;   // replies received by the hammering clients

procedure Check(C: Boolean; const N: string);
begin
  if C then WriteLn('ok   ', N) else begin WriteLn('FAIL ', N); Inc(Fails); end;
  Flush(Output);
end;

type
  TApp = class
    MainThreadCalls: Integer;
    SyncEntered: Boolean;   // the handler that needs the main thread is running
    procedure Request(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    procedure OnMain;
  end;

  THammer = class(TThread)
  protected
    procedure Execute; override;
  end;

var
  App: TApp;

procedure TApp.OnMain;
begin
  Inc(MainThreadCalls);
end;

procedure TApp.Request(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
begin
  // a handler that needs the main thread while it is stopping the server
  if ARequest.URI = '/sync' then
  begin
    SyncEntered := True;
    Sleep(300);
    TThread.Synchronize(nil, @OnMain);
  end;
  AResponse.Content := 'len=' + IntToStr(Length(ARequest.Content));
end;

function Connect: TInetSocket;
begin
  Result := TInetSocket.Create('127.0.0.1', PORT);
  Result.IOTimeout := 4000;
end;

procedure SendText(S: TInetSocket; const T: AnsiString);
begin
  if T <> '' then S.Write(T[1], Length(T));
end;

function ReadAll(S: TInetSocket): AnsiString;
var
  Buf: array[0..4095] of Byte;
  N: Integer;
  Piece: AnsiString;
begin
  Result := '';
  repeat
    N := S.Read(Buf, SizeOf(Buf));
    if N > 0 then
    begin
      SetString(Piece, PAnsiChar(@Buf[0]), N);
      Result := Result + Piece;
    end;
  until N <= 0;
end;

function Exchange(const Req: AnsiString; ReadDelayMs: Integer = 0): AnsiString;
var
  S: TInetSocket;
begin
  S := Connect;
  try
    SendText(S, Req);
    if ReadDelayMs > 0 then Sleep(ReadDelayMs);
    Result := ReadAll(S);
  finally
    S.Free;
  end;
end;

function Post(const Path, Body: AnsiString): AnsiString;
begin
  Result := Exchange('POST ' + Path + ' HTTP/1.1'#13#10'Content-Length: ' + IntToStr(Length(Body)) +
    #13#10#13#10 + Body);
end;

procedure THammer.Execute;
begin
  while not Terminated do
    try
      if Pos('200 OK', Post('/x', 'abc')) > 0 then InterlockedIncrement(Answered);
    except
      Sleep(5);   // the server is gone
    end;
end;

function NewServer(out Err: string): TLoopbackListener;
begin
  Result := TLoopbackListener.Create(PORT, @App.Request);
  if not Result.Listen(3000, Err) then FreeAndNil(Result);
end;

type
  TProbe = class(TThread)
    Ran: QWord;
  protected
    procedure Execute; override;
  end;

procedure TProbe.Execute;
begin
  Ran := GetTickCount64;
end;

// How long this machine takes to run a new thread: explains a failed timing check.
function ThreadStartMs: Int64;
var
  P: TProbe;
  T0: QWord;
begin
  T0 := GetTickCount64;
  P := TProbe.Create(False);
  P.WaitFor;
  Result := P.Ran - T0;
  P.Free;
end;

function PortIsFree: Boolean;
var
  S: TInetSocket;
begin
  try
    S := TInetSocket.Create('127.0.0.1', PORT, 500);
    S.Free;
    Result := False;
  except
    Result := True;
  end;
end;

function TimedStop(var L: TLoopbackListener): Integer;
var
  T0: QWord;
begin
  T0 := GetTickCount64;
  FreeAndNil(L);
  Result := Integer(GetTickCount64 - T0);
end;

// A port nobody is listening on, different from one run to the next.
procedure PickPort;
var
  L: TLoopbackListener;
  Err: string;
  I: Integer;
begin
  Randomize;
  for I := 1 to 50 do
  begin
    PORT := 20000 + Random(20000);
    L := NewServer(Err);
    if L <> nil then
    begin
      L.Free;
      Exit;
    end;
  end;
  WriteLn('FAIL no free port: ', Err);
  Halt(1);
end;

var
  L, Other: TLoopbackListener;
  Err, R: string;
  I, Worst, Bad, D, Lost: Integer;
  Idle: TInetSocket;
  Hammers: array[0..5] of THammer;
  Total: Integer;
  S: TInetSocket;
  Head: AnsiString;
  T0: QWord;
begin
  App := TApp.Create;
  PickPort;

  // start and stop many times
  Worst := 0; Bad := 0;
  for I := 1 to 100 do
  begin
    L := NewServer(Err);
    if L = nil then begin Inc(Bad); Continue; end;
    if (I mod 10 = 0) and (Pos('len=3', Post('/x', 'abc')) = 0) then Inc(Bad);
    D := TimedStop(L);
    if D > Worst then Worst := D;
  end;
  Check(Bad = 0, '100 starts and stops, requests answered (' + IntToStr(Bad) + ' failures)');
  Check(Worst < 1000, 'every stop returns within 1 s (worst ' + IntToStr(Worst) + ' ms)');
  Check(PortIsFree, 'port released after stop');

  // busy port
  L := NewServer(Err);
  Check(L <> nil, 'first listener starts');
  Other := NewServer(Err);
  Check((Other = nil) and (Pos(IntToStr(PORT), Err) > 0), 'busy port is reported: ' + Err);
  FreeAndNil(Other);
  Check(Pos('len=2', Post('/x', 'ab')) > 0, 'first listener unaffected');
  FreeAndNil(L);
  L := NewServer(Err);
  Check(L <> nil, 'start works once the port is free again');

  // body longer than declared: used to overflow the FCL read buffer and crash
  Bad := 0;
  for I := 1 to 20 do
    try
      Exchange('POST /x HTTP/1.1'#13#10'Content-Length: 1'#13#10#13#10 + StringOfChar('A', 3900));
    except
      // the server may reset the connection because of the unread bytes
    end;
  R := Post('/x', 'abcd');
  Check(Pos('len=4', R) > 0, 'server survives bodies longer than Content-Length');
  R := Exchange('POST /x HTTP/1.1'#13#10'Content-Length: 2'#13#10#13#10'ABCDEF');
  Check(Pos('len=2', R) > 0, 'only the declared bytes are read');
  // bytes left unread must not turn the close into a reset that throws the reply away
  Lost := 0;
  for I := 1 to 50 do
    try
      if Pos('len=3', Exchange('POST /x HTTP/1.1'#13#10'Content-Length: 3'#13#10#13#10'abc'#13#10, 5)) = 0 then Inc(Lost);
    except
      Inc(Lost);
    end;
  Check(Lost = 0, 'a slow reader gets the reply despite trailing bytes (' + IntToStr(Lost) + ' of 50 lost)');

  // headers arriving in small pieces
  S := Connect;
  Head := 'POST /x HTTP/1.1'#13#10'Content-Length: 3'#13#10#13#10'xyz';
  for I := 1 to Length(Head) do
  begin
    SendText(S, Head[I]);
    if I mod 7 = 0 then Sleep(2);
  end;
  Check(Pos('len=3', ReadAll(S)) > 0, 'byte by byte request handled');
  S.Free;

  // oversized headers and absurd Content-Length are dropped
  try
    R := Exchange('GET /x HTTP/1.1'#13#10'X-Pad: ' + StringOfChar('p', HTTP_MAX_HEADER_BYTES + 100) + #13#10#13#10);
  except
    R := '';
  end;
  Check(Pos('200 OK', R) = 0, 'oversized headers refused');
  try
    R := Exchange('POST /x HTTP/1.1'#13#10'Content-Length: 2000000000'#13#10#13#10'abc');
  except
    R := '';
  end;
  Check(Pos('200 OK', R) = 0, 'huge Content-Length refused without reading');
  Check(Pos('len=1', Post('/x', 'a')) > 0, 'server still answers');

  // a silent client must not delay Stop
  Idle := Connect;
  Sleep(250);
  Check(L.ActiveConnections = 1, 'silent client is being served');
  D := TimedStop(L);
  Check(D < 1000, 'stop with a silent client connected (' + IntToStr(D) + ' ms)');
  Idle.Free;

  // clients hammering while stopping: stop once they are really being served
  L := NewServer(Err);
  for I := 0 to High(Hammers) do Hammers[I] := THammer.Create(False);
  T0 := GetTickCount64;
  while (Answered < 200) and (GetTickCount64 - T0 < 60000) do Sleep(10);
  Total := Answered;
  D := TimedStop(L);
  for I := 0 to High(Hammers) do Hammers[I].Terminate;
  for I := 0 to High(Hammers) do
  begin
    Hammers[I].WaitFor;
    Hammers[I].Free;
  end;
  Check((D < 2000) and (Total >= 200), 'stop under load (' + IntToStr(D) + ' ms, ' + IntToStr(Total) + ' answered before it)');
  Check(PortIsFree, 'port released after stop under load');

  // a request waiting for the main thread while the main thread stops the server
  L := NewServer(Err);
  S := Connect;
  SendText(S, 'GET /sync HTTP/1.1'#13#10#13#10);
  // a request not read yet is dropped by Stop, so wait until it is really running
  T0 := GetTickCount64;
  while not App.SyncEntered and (GetTickCount64 - T0 < 60000) do Sleep(10);
  D := TimedStop(L);
  Check((App.MainThreadCalls = 1) and (D < 2000), 'stop serves Synchronize calls instead of deadlocking (' + IntToStr(D) + ' ms)');
  Check(Pos('len=0', ReadAll(S)) > 0, 'the running request is completed');
  S.Free;

  App.Free;
  if Fails > 0 then
  begin
    WriteLn('note: a new thread currently takes ', ThreadStartMs, ' ms to run on this machine');
    Halt(1);
  end;
  WriteLn('ALL PASS');
end.
