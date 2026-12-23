unit mcpserver;

{ The MCP server as the application sees it: start, stop, client configuration and the main thread
  timer. The protocol is in mcpprotocol, the transport in mcphttp, the tools in mcptools_*. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, mcphttp, mcpprotocol, mcpcore;

var
  MCPThread: TLoopbackListener = nil;
  MCPMaxRequestBytes: Integer = 1024 * 1024;

{ True once the port is listening. Otherwise False and ErrorText says why. }
function StartMCPServer(APort: Word; out ErrorText: string): Boolean;
{ Returns when the running requests are done. Also revokes every grant. }
procedure StopMCPServer;
{ Reason of the last failed start, empty after a successful one. }
function MCPLastStartError: string;
function IsMCPServerRunning: Boolean;
function GetMCPConfigJson(APort: Word = 18337): string;
function GetMCPPort: Word;
function GetMCPToken: string;
{ Where a running server leaves its address and token for the stdio bridge. }
function MCPSessionFile: string;
procedure SetMCPWriteWorkspace(Enabled: Boolean);
procedure SetMCPAnalyze(Enabled: Boolean);
{ Ends every grant: process and workspace. }
procedure RevokeMCPPermissions;

implementation

uses
  Windows, Forms, ExtCtrls, fpjson, jsonparser, mcpaccess, mcpdispatch, mcpengine,
  mcptools_session, mcptools_workspace, mcptools_memory, mcptools_scan, mcptools_table,
  mcptools_code, mcptools_debug, mcptools_script,
  ProcessHandlerUnit, NewKernelHandler, debughelper, MainUnit, rageversion, frmMCPAccess;

type
  TServerClock = class
    Timer: TTimer;
    StopRequested: Boolean;
    procedure Tick(Sender: TObject);
  end;

var
  Protocol: TMCPProtocol = nil;
  Clock: TServerClock = nil;
  LastStartError: string = '';
  Registered: Boolean = False;

function BCryptGenRandom(Algorithm: Pointer; Buffer: Pointer; Size, Flags: Cardinal): LongInt;
  stdcall; external 'bcrypt.dll';

function NewLocalToken: string;
var
  Bytes: array[0..31] of Byte;
  I: Integer;
begin
  if BCryptGenRandom(nil, @Bytes[0], SizeOf(Bytes), 2) <> 0 then
    raise Exception.Create('Unable to generate MCP token');
  Result := '';
  for I := Low(Bytes) to High(Bytes) do
    Result := Result + LowerCase(IntToHex(Bytes[I], 2));
end;

{ ---- what the engine adds to get_status ------------------------------------------------------------ }

procedure EngineStatus(Status: TJSONObject);
var
  Open_: Boolean;
begin
  Open_ := (ProcessHandler.processid <> 0) and (processhandle <> 0);
  Status.Add('process_open_in_window', Open_);
  if Open_ then Status.Add('opened_pid', Int64(ProcessHandler.processid));
  Status.Add('dialog_open', Application.ModalLevel > 0);
  Status.Add('debugger_attached', debuggerthread <> nil);
  if (MainForm <> nil) and (MainForm.addresslist <> nil) then Status.Add('table_entries', MainForm.addresslist.Count);
  Status.Add('ai_changes_in_effect', PendingChangeCount);
end;

procedure RegisterOnce;
begin
  if Registered then Exit;
  Registered := True;
  SessionServerVersion := RAGE_VERSION;
  SessionLuaDocPath := ExtractFilePath(ParamStr(0)) + 'celua.txt';
  SessionEngineStatus := @EngineStatus;
  RegisterSessionTools;
  RegisterWorkspaceTools;
  RegisterMemoryTools;
  RegisterScanTools;
  RegisterTableTools;
  RegisterCodeTools;
  RegisterDebugTools;
  RegisterScriptTools;
end;

{ ---- session file ----------------------------------------------------------------------------------- }

function MCPSessionFile: string;
begin
  Result := SysUtils.GetEnvironmentVariable('LOCALAPPDATA');
  if Result = '' then Exit;
  Result := IncludeTrailingPathDelimiter(Result) + 'RageEngine' + PathDelim + 'mcp-session.json';
end;

{ Written for the bridge: the user's profile keeps it from other accounts. }
procedure WriteSessionFile(APort: Word);
var
  Doc: TJSONObject;
  Path, Temp: string;
  S: TStringList;
begin
  Path := MCPSessionFile;
  if Path = '' then Exit;
  Doc := TJSONObject.Create(['url', 'http://127.0.0.1:' + IntToStr(APort) + '/mcp', 'token', Protocol.Token,
    'pid', Int64(GetCurrentProcessId), 'version', RAGE_VERSION]);
  S := TStringList.Create;
  try
    try
      ForceDirectories(ExtractFileDir(Path));
      S.Text := Doc.AsJSON;
      Temp := Path + '.' + IntToStr(GetCurrentProcessId) + '.tmp';
      S.SaveToFile(Temp);
      if not MoveFileExW(PWideChar(UTF8Decode(Temp)), PWideChar(UTF8Decode(Path)), MOVEFILE_REPLACE_EXISTING) then
        SysUtils.DeleteFile(Temp);
    except
      on E: Exception do Core.Log('system', 'session_file', 'error', E.Message, 0);
    end;
  finally
    S.Free;
    Doc.Free;
  end;
end;

procedure DeleteSessionFile;
var
  Path: string;
  S: TStringList;
  Doc: TJSONData;
  Ours: Boolean;
begin
  Path := MCPSessionFile;
  if (Path = '') or not FileExists(Path) then Exit;
  S := TStringList.Create;
  Doc := nil;
  try
    try
      S.LoadFromFile(Path);
      Doc := GetJSON(S.Text);
      // another copy of RageEngine may have replaced it
      Ours := (Doc is TJSONObject) and (TJSONObject(Doc).Get('pid', Int64(0)) = Int64(GetCurrentProcessId));
      if Ours then SysUtils.DeleteFile(Path);
    except
      on Exception do ;
    end;
  finally
    Doc.Free;
    S.Free;
  end;
end;

{ ---- the clock -------------------------------------------------------------------------------------- }

procedure TServerClock.Tick(Sender: TObject);
begin
  // a job of this timer can process messages: do not run inside ourselves
  Timer.Enabled := False;
  try
    if StopRequested then
    begin
      if not DispatchInJob then
      begin
        StopRequested := False;
        StopMCPServer;
      end;
      Exit;
    end;
    // while the process of a new grant is being opened it is not yet "the opened one"
    if (MCPThread = nil) or AccessBusy then Exit;
    MCPThread.SetMaxBody(MCPMaxRequestBytes);
    Access.VerifyTarget(ProcessHandler.processid);
    PollJobs;
    PollAccessDialog;
  finally
    Timer.Enabled := (MCPThread <> nil) or StopRequested;
  end;
end;

procedure StartClock;
begin
  if Clock = nil then
  begin
    Clock := TServerClock.Create;
    Clock.Timer := TTimer.Create(nil);
    Clock.Timer.Enabled := False;
    Clock.Timer.Interval := 100;
    Clock.Timer.OnTimer := @Clock.Tick;
  end;
  Clock.StopRequested := False;
  Clock.Timer.Enabled := True;
end;

{ ---- start and stop --------------------------------------------------------------------------------- }

function StartMCPServer(APort: Word; out ErrorText: string): Boolean;
var
  Server: TLoopbackListener;
begin
  ErrorText := '';
  if IsMCPServerRunning then Exit(True);
  StopMCPServer;   // a thread that ended on its own must not block a new start
  if MCPThread <> nil then
  begin
    ErrorText := 'the server is still stopping';
    LastStartError := ErrorText;
    Exit(False);
  end;
  Server := nil;
  try
    RegisterOnce;
    Core.NewSession;   // read-only, before the port opens
    Access.ResumeAutoApproval;   // a restart ends a suspension made by a revoke
    Protocol := TMCPProtocol.Create(NewLocalToken, RAGE_VERSION, SessionInstructions);
    Protocol.Port := APort;
    SessionPort := APort;
    Server := TLoopbackListener.Create(APort, @Protocol.HandleHttp);
    Server.SetMaxBody(MCPMaxRequestBytes);
    DispatchStart;
    Result := Server.Listen(3000, ErrorText);
  except
    on E: Exception do
    begin
      ErrorText := E.Message;
      Result := False;
    end;
  end;
  if Result then
  begin
    MCPThread := Server;
    WriteSessionFile(APort);
    StartClock;
  end
  else
  begin
    FreeAndNil(Server);
    FreeAndNil(Protocol);
  end;
  LastStartError := ErrorText;
end;

procedure StopMCPServer;
var
  Server: TLoopbackListener;
begin
  LastStartError := '';
  Server := MCPThread;
  if Server = nil then Exit;
  // Called from inside a tool (a script stopping the server): the request that runs it is waiting
  // for this very call to return, so stop from the timer afterwards.
  if DispatchInJob and (Clock <> nil) then
  begin
    Clock.StopRequested := True;
    Clock.Timer.Enabled := True;
    Exit;
  end;
  MCPThread := nil;   // waiting below can run main-thread code that asks for the server
  DispatchStop;       // releases requests that wait for the main thread
  Server.Free;
  FreeAndNil(Protocol);
  DeleteSessionFile;
  CloseAccessDialog;
  if Access <> nil then
  begin
    Access.CancelPending('server stopped');
    if Access.Active then Access.Revoke('server_stopped');
  end;
  if Core <> nil then Core.RevokeWorkspace;
end;

function MCPLastStartError: string;
begin
  Result := LastStartError;
end;

function IsMCPServerRunning: Boolean;
begin
  Result := (MCPThread <> nil) and not MCPThread.Finished;
end;

function GetMCPToken: string;
begin
  if (MCPThread = nil) or (Protocol = nil) then Result := '' else Result := Protocol.Token;
end;

function GetMCPConfigJson(APort: Word): string;
begin
  if (MCPThread = nil) or (Protocol = nil) then Exit('{}');
  Result := '{"mcpServers":{"rage-engine":{"type":"http","url":"http://127.0.0.1:' +
    IntToStr(APort) + '/mcp","headers":{"Authorization":"Bearer ' + Protocol.Token + '"}}}}';
end;

function GetMCPPort: Word;
begin
  if MCPThread <> nil then Result := MCPThread.Port else Result := 18337;
end;

procedure SetWorkspace(Tier: TMCPTier; Enabled: Boolean);
begin
  if Enabled then Core.SetWorkspaceTiers(Core.WorkspaceTiers + [Tier])
  else Core.SetWorkspaceTiers(Core.WorkspaceTiers - [Tier]);
end;

procedure SetMCPWriteWorkspace(Enabled: Boolean);
begin
  SetWorkspace(mtWriteWorkspace, Enabled);
end;

procedure SetMCPAnalyze(Enabled: Boolean);
begin
  SetWorkspace(mtAnalyze, Enabled);
end;

procedure RevokeMCPPermissions;
begin
  CloseAccessDialog;
  if Access <> nil then
  begin
    Access.SuspendAutoApproval;   // else the client could just ask again
    Access.CancelPending('revoked by the person');
    if Access.Active then Access.Revoke('revoked by the person');
  end;
  if Core <> nil then Core.RevokeWorkspace;
end;

finalization
  // the windows are gone by now: end the grant without touching them
  if Access <> nil then Access.OnCleanup := nil;
  StopMCPServer;
  if Clock <> nil then
  begin
    Clock.Timer.Free;
    FreeAndNil(Clock);
  end;

end.
