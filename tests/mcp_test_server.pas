program mcp_test_server;
{ The MCP transport, protocol, access model, dispatcher and engine-free tools behind a console
  program, with a few fake tools. tests\test_mcp_protocol.py drives it over HTTP and stdin:
    quit | stop | start | cycles N | answer <tiers> | open <pid> | busy on|off
  Each command is answered with one line on stdout. No LCL, no engine. }
{$mode objfpc}{$H+}
uses
  Windows, SysUtils, Classes, syncobjs, fpjson, fphttpserver,
  mcpcore, mcpaccess, mcpdispatch, mcphttp, mcpprotocol, mcpsafety,
  mcptools_session, mcptools_workspace;

const
  TOKEN = '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff';

type
  TStdinReader = class(TThread)
  protected
    procedure Execute; override;
  end;

  TFakeDriver = class(TMCPJobDriver)
    Started, Duration: QWord;
    function Poll: Boolean; override;
    procedure Cancel; override;
  end;

  TMainCall = class
    SleepMs: Integer;
    Duration: Integer;
    Job: TMCPJob;
    Reason: string;
    procedure SleepOnMain;
    procedure StartJob;
    procedure Revoke;
  end;

var
  Commands: TThreadList;
  Listener: TLoopbackListener = nil;
  Protocol: TMCPProtocol = nil;
  Port: Word;
  OpenedPID: DWORD = 0;
  Busy: Boolean = False;
  CancelledJobs: Integer = 0;
  MainCalls: Integer = 0;

procedure TStdinReader.Execute;
var
  S: string;
begin
  repeat
    if Eof(Input) then S := 'quit' else ReadLn(S);
    Commands.Add(TObject(StrNew(PChar(S))));
  until (S = 'quit') or Terminated;
end;

function TFakeDriver.Poll: Boolean;
var
  Elapsed: QWord;
begin
  Elapsed := GetTickCount64 - Started;
  Result := Elapsed >= Duration;
  if Result then Job.Succeed(TJSONObject.Create(['value', 42]))
  else Job.SetProgress(Elapsed / Duration, 'working');
end;

procedure TFakeDriver.Cancel;
begin
  Inc(CancelledJobs);
end;

procedure TMainCall.SleepOnMain;
begin
  Sleep(SleepMs);
  Inc(MainCalls);
end;

procedure TMainCall.StartJob;
var
  D: TFakeDriver;
begin
  D := TFakeDriver.Create;
  D.Started := GetTickCount64;
  D.Duration := Duration;
  Job := AddJob('fake', D);
  Job.AddRef;
end;

procedure TMainCall.Revoke;
begin
  Access.Revoke(Reason);
end;

{ ---- fake tools ---------------------------------------------------------------------------------- }

function DoEcho(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := TJSONObject.Create(['text', Ctx.Str('text'), 'client', Ctx.Client]);
end;

function DoSleepMain(Ctx: TMCPCallContext): TJSONObject;
var
  C: TMainCall;
begin
  C := TMainCall.Create;
  try
    C.SleepMs := Ctx.Int('ms');
    RunOnMain(@C.SleepOnMain, Ctx.Int('timeout_ms', 15000), Ctx);
    Result := TJSONObject.Create(['slept', C.SleepMs, 'main_calls', MainCalls]);
  finally
    C.Free;
  end;
end;

function DoFakeJob(Ctx: TMCPCallContext): TJSONObject;
var
  C: TMainCall;
begin
  C := TMainCall.Create;
  try
    C.Duration := Ctx.Int('duration_ms', 100);
    RunOnMain(@C.StartJob, 15000, Ctx);
    try
      Result := WaitForJob(Ctx, C.Job, Ctx.Int('wait_ms', 10000));
    finally
      C.Job.Release;
    end;
  finally
    C.Free;
  end;
end;

function DoFail(Ctx: TMCPCallContext): TJSONObject;
begin
  if Ctx.Bool('crash') then raise Exception.Create('boom');
  raise EToolError.CreateTool('read_failed', 'Cannot read 0x10', 'Check the address');
end;

function DoBig(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := TJSONObject.Create(['text', StringOfChar('x', Ctx.Int('size'))]);
end;

function DoBytes(Ctx: TMCPCallContext): TJSONObject;
const
  // "ok", two invalid bytes, a space and a euro sign
  Raw: array[0..7] of Byte = ($6F, $6B, $FF, $C3, $20, $E2, $82, $AC);
var
  S: string;
begin
  SetString(S, PAnsiChar(@Raw[0]), Length(Raw));
  // the constructor replaces invalid bytes itself, assignment keeps them: both must come out valid
  Result := TJSONObject.Create(['text', S, 'raw', '']);
  Result.Strings['raw'] := S;
end;

function DoNeedsInspect(Ctx: TMCPCallContext): TJSONObject;
begin
  Ctx.Target := Access.TargetText;
  Result := TJSONObject.Create(['target', Access.TargetText]);
end;

function DoNeedsAnalyze(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := TJSONObject.Create(['allowed', True]);
end;

function DoRevoke(Ctx: TMCPCallContext): TJSONObject;
var
  C: TMainCall;
begin
  C := TMainCall.Create;
  try
    C.Reason := 'revoked';
    RunOnMain(@C.Revoke);
    Result := TJSONObject.Create(['cancelled_jobs', CancelledJobs]);
  finally
    C.Free;
  end;
end;

function DoCounters(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := TJSONObject.Create(['cancelled_jobs', CancelledJobs, 'main_calls', MainCalls]);
end;

procedure RegisterFakeTools;
begin
  RegisterTool('test_echo', 'Echo', 'test', mtRead, [tfReadOnly], 'Echo. {tier}',
    Schema('"text":{"type":"string","maxLength":100}', 'text'), @DoEcho);
  RegisterTool('test_sleep_main', 'Sleep on main', 'test', mtRead, [], 'Sleeps on the main thread.',
    Schema('"ms":{"type":"integer","minimum":0,"maximum":20000},"timeout_ms":{"type":"integer"}', 'ms'), @DoSleepMain);
  RegisterTool('test_job', 'Fake job', 'test', mtRead, [], 'A job that takes a while.',
    Schema('"duration_ms":{"type":"integer"},"wait_ms":{"type":"integer"}'), @DoFakeJob);
  RegisterTool('test_fail', 'Fail', 'test', mtRead, [], 'Fails.', Schema('"crash":{"type":"boolean"}'), @DoFail);
  RegisterTool('test_big', 'Big', 'test', mtRead, [], 'Big.', Schema('"size":{"type":"integer"}', 'size'), @DoBig);
  RegisterTool('test_bytes', 'Bytes', 'test', mtRead, [], 'Invalid UTF-8.', Schema(''), @DoBytes);
  RegisterTool('test_inspect', 'Needs inspect', 'test', mtInspect, [], 'Needs a process grant. {tier}', Schema(''), @DoNeedsInspect);
  RegisterTool('test_analyze', 'Needs analyze', 'test', mtAnalyze, [], 'Needs analyze.', Schema(''), @DoNeedsAnalyze);
  RegisterTool('test_revoke', 'Revoke', 'test', mtRead, [tfControlPlane], 'The person presses Revoke.', Schema(''), @DoRevoke);
  RegisterTool('test_counters', 'Counters', 'test', mtRead, [tfControlPlane], 'Counters.', Schema(''), @DoCounters);
  RegisterTool('test_types', 'Types', 'test', mtRead, [], 'Schema validation.',
    Schema('"list":{"type":"array","maxItems":2,"items":{"type":"object","properties":{"n":{"type":"number"}},' +
      '"required":["n"],"additionalProperties":false}},"flag":{"type":"boolean"},' +
      '"count":{"type":"integer","minimum":1,"maximum":5},"mode":{"type":"string","enum":["a","b"]}'), @DoCounters);
end;

{ ---- server --------------------------------------------------------------------------------------- }

function BusyReason: string;
begin
  if Busy then Result := 'A dialog is open in the test' else Result := '';
end;

function StartServer(out Err: string): Boolean;
var
  L: TLoopbackListener;
begin
  DispatchStart;
  Core.NewSession;
  Protocol := TMCPProtocol.Create(TOKEN, 'test', SessionInstructions);
  Protocol.Port := Port;
  L := TLoopbackListener.Create(Port, @Protocol.HandleHttp);
  L.SetMaxBody(65536);
  Result := L.Listen(3000, Err);
  if Result then Listener := L
  else
  begin
    L.Free;
    FreeAndNil(Protocol);
  end;
  SessionPort := Port;
  SessionServerVersion := 'test';
end;

procedure StopServer;
begin
  if Listener = nil then Exit;
  DispatchStop;
  FreeAndNil(Listener);
  FreeAndNil(Protocol);
  Access.Revoke('server stopped');
  Core.RevokeWorkspace;
end;

procedure Answer(const Text: string);
var
  R: TAccessRequest;
  Tiers: TMCPTiers;
  T: TMCPTier;
  Parts: TStringList;
  I: Integer;
begin
  if not Access.PendingRequest(R) then
  begin
    WriteLn('ERR nothing pending');
    Exit;
  end;
  Tiers := [];
  Parts := TStringList.Create;
  try
    Parts.CommaText := Text;
    for I := 0 to Parts.Count - 1 do
      if TryTierByName(Parts[I], T) then Include(Tiers, T);
  finally
    Parts.Free;
  end;
  if (Tiers * PROCESS_TIERS) <> [] then OpenedPID := R.Target.PID;
  Access.Answer(R.Serial, Tiers);
  WriteLn('OK answered ', R.Client, ' | ', R.Reason);
end;

procedure RunCommand(const Line: string; var Quit: Boolean);
var
  Verb, Rest, Err: string;
  I, N, Bad: Integer;
  T0: QWord;
begin
  Verb := Line;
  Rest := '';
  if Pos(' ', Line) > 0 then
  begin
    Verb := Copy(Line, 1, Pos(' ', Line) - 1);
    Rest := Copy(Line, Pos(' ', Line) + 1, MaxInt);
  end;
  case Verb of
    'quit': begin Quit := True; Exit; end;
    'stop':
      begin
        T0 := GetTickCount64;
        StopServer;
        WriteLn('OK stopped ', GetTickCount64 - T0);
      end;
    'start':
      if StartServer(Err) then WriteLn('OK started') else WriteLn('ERR ', Err);
    'cycles':
      begin
        N := StrToIntDef(Rest, 100);
        StopServer;
        Bad := 0;
        T0 := GetTickCount64;
        for I := 1 to N do
        begin
          if not StartServer(Err) then Inc(Bad);
          StopServer;
        end;
        if not StartServer(Err) then Inc(Bad);
        WriteLn('OK cycles ', N, ' failures ', Bad, ' ms ', GetTickCount64 - T0);
      end;
    'answer': Answer(Rest);
    'allow':
      begin
        // what the person does with the Manager checkboxes
        if Rest = 'all' then Core.SetWorkspaceTiers(WORKSPACE_TIERS) else Core.RevokeWorkspace;
        WriteLn('OK allow ', Rest);
      end;
    'open':
      begin
        OpenedPID := StrToIntDef(Rest, 0);
        WriteLn('OK opened ', OpenedPID);
      end;
    'busy':
      begin
        Busy := Rest = 'on';
        WriteLn('OK busy ', Rest);
      end;
  else
    WriteLn('ERR unknown command');
  end;
  Flush(Output);
end;

var
  Reader: TStdinReader;
  Err: string;
  Quit: Boolean;
  List: TList;
  Line: PChar;
  I: Integer;
begin
  SetMultiByteConversionCodePage(CP_UTF8);
  Randomize;
  Commands := TThreadList.Create;
  DispatchBusyReason := @BusyReason;
  SessionLuaDocPath := ExpandFileName(ParamStr(2));
  RegisterSessionTools;
  RegisterWorkspaceTools;
  RegisterFakeTools;
  Port := StrToIntDef(ParamStr(1), 0);
  if Port = 0 then
  begin
    for I := 1 to 50 do
    begin
      Port := 20000 + Random(20000);
      if StartServer(Err) then Break;
    end;
  end
  else
    StartServer(Err);
  if Listener = nil then
  begin
    WriteLn('ERR ', Err);
    Halt(1);
  end;
  WriteLn('READY ', Port, ' ', TOKEN);
  Flush(Output);
  Reader := TStdinReader.Create(False);
  Quit := False;
  while not Quit do
  begin
    CheckSynchronize(10);
    PollJobs;
    if Access.Active then Access.VerifyTarget(OpenedPID)
    else Access.VerifyTarget(0);
    List := Commands.LockList;
    try
      if List.Count > 0 then
      begin
        Line := PChar(List[0]);
        List.Delete(0);
      end
      else
        Line := nil;
    finally
      Commands.UnlockList;
    end;
    if Line <> nil then
    begin
      RunCommand(StrPas(Line), Quit);
      StrDispose(Line);
    end;
  end;
  StopServer;
  WriteLn('OK bye');
  Flush(Output);
  // the reader is blocked on stdin after end of input only if quit came as a command
  ExitProcess(0);
end.
