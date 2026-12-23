unit mcpaccess;

{ Which AI client may do what to which process. One target at a time, held in memory only.
  A grant is (process id, creation time, path, tiers, epoch): a process that ends, or a reused id,
  never inherits it. Nothing here opens the process for reading or writing and nothing touches the
  GUI, so it is testable standalone; the GUI side (dialog, opening the process) is elsewhere.

  Revoke is called on the main thread only: the cleanup it triggers talks to the engine. }

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, syncobjs, fpjson, mcpcore;

const
  REQUEST_COOLDOWN_MS = 60000;   // after a refusal
  MAX_REASON = 300;

type
  TProcessIdentity = record
    PID: DWORD;
    Created: QWord;    // FILETIME of the creation
    Name: string;      // file name
    Path: string;      // full path when readable
  end;

  TProcessRow = record
    PID, ParentPID: DWORD;
    Name: string;
  end;
  TProcessRows = array of TProcessRow;

  TAccessRequest = record
    Serial: Integer;   // 0 = none
    Client: string;    // self declared
    Reason: string;
    Target: TProcessIdentity;
    Tiers: TMCPTiers;
    Since: QWord;
  end;

  TAccessNotify = procedure of object;
  TAccessCleanup = procedure(const Reason: string) of object;

  TMCPAccess = class
  private
    FLock: TCriticalSection;
    FActive: Boolean;
    FTarget: TProcessIdentity;
    FTiers: TMCPTiers;
    FEpoch: Integer;
    FSince: TDateTime;
    FHandle: THandle;            // SYNCHRONIZE on the target, to see it end
    FPending: TAccessRequest;
    FNextSerial: Integer;
    FDeniedAt: QWord;
    FLastEvent: string;          // why there is no grant any more
    FLastSerial: Integer;        // request answered last
    FLastAnswer: string;         // granted | denied | cancelled
    FAutoApprove, FAutoScript, FAutoSuspended: Boolean;
    FGrantAutomatic: Boolean;    // the grant in force was (partly) given without asking
    procedure CloseTarget;
  public
    OnChange: TAccessNotify;     // any thread
    OnCleanup: TAccessCleanup;   // main thread, when a grant ends
    constructor Create;
    destructor Destroy; override;

    { A client asks. Returns 'granted' when the grant already covers it, else 'pending'.
      Raises EToolError when the request cannot even be shown to the person. }
    function Request(const Client, Reason: string; PID: DWORD; Tiers: TMCPTiers): string;
    function PendingRequest(out R: TAccessRequest): Boolean;
    { The person answered. Tiers is what they ticked; empty means refused. Automatic: nobody was
      asked, because the person switched auto-approval on. Main thread. }
    procedure Answer(Serial: Integer; Tiers: TMCPTiers; Automatic: Boolean = False);
    procedure CancelPending(const Why: string);

    { Grant given by the person from the GUI (and by Answer). Main thread. }
    procedure Grant(const Target: TProcessIdentity; Tiers: TMCPTiers; const Source: string;
      Automatic: Boolean = False);

    { Auto-approval, the person's opt-in setting. Script only together with Approve. Switching
      something on ends a suspension. }
    procedure SetAutoApproval(Approve, Script: Boolean);
    { A revoke by the person has to stick: requests are asked again until they switch it on anew
      or the server restarts. }
    procedure SuspendAutoApproval;
    procedure ResumeAutoApproval;
    function AutoApprovalState: string;     // off | on | on_with_script | suspended
    { What of a waiting request may be approved without asking; empty: ask the person. Only levels
      not already held count, so that asking again for what is missing reaches the person. }
    function AutoTiers(const R: TAccessRequest): TMCPTiers;
    { Ends the grant: new epoch, cleanup, pending request dropped. Main thread. }
    procedure Revoke(const Reason: string);
    { Ends the grant when the process is gone or RageEngine works on another one. Main thread. }
    procedure VerifyTarget(OpenedPID: DWORD);

    { Raises EToolError (no_access, tier_required, process_exited, process_changed). }
    procedure Check(Tier: TMCPTier);
    function Active: Boolean;
    function Allowed(Tier: TMCPTier): Boolean;
    function Tiers: TMCPTiers;
    function Target: TProcessIdentity;
    function Epoch: Integer;
    function TargetText: string;         // "game.exe (1234)", empty without a grant
    function StatusJson: TJSONObject;
  end;

var
  Access: TMCPAccess = nil;

function ListProcessRows: TProcessRows;
function QueryIdentity(PID: DWORD; out Id: TProcessIdentity; out Err: string): Boolean;
{ RageEngine itself, other copies of it, and the processes Windows cannot lose. }
function IsProtectedProcess(const Id: TProcessIdentity; out Why: string): Boolean;
function SameProcess(const A, B: TProcessIdentity): Boolean;
function IdentityJson(const Id: TProcessIdentity): TJSONObject;

implementation

uses
  jwatlhelp32, mcpsafety;

const
  PROCESS_QUERY_LIMITED = $1000;

function QueryFullProcessImageNameW(hProcess: THandle; dwFlags: DWORD; lpExeName: PWideChar;
  var lpdwSize: DWORD): BOOL; stdcall; external 'kernel32.dll';

function HasEnded(H: THandle): Boolean;
var
  Code: DWORD;
begin
  Result := GetExitCodeProcess(H, Code) and (Code <> STILL_ACTIVE);
end;

function ListProcessRows: TProcessRows;
var
  Snap: THandle;
  E: PROCESSENTRY32W;
  N: Integer;
begin
  Result := nil;
  N := 0;
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
  if Snap = INVALID_HANDLE_VALUE then Exit;
  try
    E.dwSize := SizeOf(E);
    if Process32FirstW(Snap, E) then
      repeat
        if N >= Length(Result) then SetLength(Result, N * 2 + 64);
        Result[N].PID := E.th32ProcessID;
        Result[N].ParentPID := E.th32ParentProcessID;
        Result[N].Name := UTF8Encode(UnicodeString(PWideChar(@E.szExeFile[0])));
        Inc(N);
      until not Process32NextW(Snap, E);
  finally
    CloseHandle(Snap);
  end;
  SetLength(Result, N);
end;

function QueryIdentity(PID: DWORD; out Id: TProcessIdentity; out Err: string): Boolean;
var
  H: THandle;
  Created, Exited, Kernel, User: TFileTime;
  Buf: array[0..1023] of WideChar;
  Size: DWORD;
  S: UnicodeString;
begin
  Result := False;
  Err := '';
  Id.PID := PID;
  Id.Created := 0;
  Id.Name := '';
  Id.Path := '';
  H := OpenProcess(PROCESS_QUERY_LIMITED, False, PID);
  if H = 0 then
  begin
    Err := 'Process ' + IntToStr(PID) + ' cannot be read (' + SysErrorMessage(GetLastError) + ')';
    Exit;
  end;
  try
    if not GetProcessTimes(H, Created, Exited, Kernel, User) then
    begin
      Err := 'Cannot read the creation time of process ' + IntToStr(PID);
      Exit;
    end;
    Id.Created := (QWord(Created.dwHighDateTime) shl 32) or Created.dwLowDateTime;
    // a process that ended but still has open handles answers GetProcessTimes too
    if HasEnded(H) then
    begin
      Err := 'Process ' + IntToStr(PID) + ' has ended';
      Exit;
    end;
    Size := Length(Buf);
    if QueryFullProcessImageNameW(H, 0, @Buf[0], Size) then
    begin
      SetString(S, PWideChar(@Buf[0]), Size);
      Id.Path := UTF8Encode(S);
      Id.Name := ExtractFileName(Id.Path);
    end;
  finally
    CloseHandle(H);
  end;
  if Id.Name = '' then
  begin
    Err := 'Cannot read the name of process ' + IntToStr(PID);
    Exit;
  end;
  Result := True;
end;

function IsProtectedProcess(const Id: TProcessIdentity; out Why: string): Boolean;
const
  Critical: array[0..9] of string = ('csrss', 'lsass', 'wininit', 'winlogon', 'services', 'smss',
    'system', 'registry', 'memory compression', 'lsaiso');
var
  Base: string;
  I: Integer;
begin
  Why := '';
  if (Id.PID = 0) or (Id.PID = 4) then Why := 'it is the Windows kernel';
  if Id.PID = GetCurrentProcessId then Why := 'it is RageEngine itself';
  Base := LowerCase(Id.Name);
  if ExtractFileExt(Base) = '.exe' then Base := ChangeFileExt(Base, '');
  for I := 0 to High(Critical) do
    if Base = Critical[I] then Why := 'Windows cannot run without it';
  if (Pos('rageengine', Base) = 1) or SameText(Id.Path, ParamStr(0)) then
    Why := 'it is another RageEngine';
  Result := Why <> '';
end;

function SameProcess(const A, B: TProcessIdentity): Boolean;
begin
  Result := (A.PID = B.PID) and (A.Created = B.Created) and (A.Created <> 0);
end;

function IdentityJson(const Id: TProcessIdentity): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('pid', Int64(Id.PID));
  Result.Add('name', Id.Name);
  if Id.Path <> '' then Result.Add('path', Id.Path);
end;

{ TMCPAccess }

constructor TMCPAccess.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FEpoch := 1;
  FLastEvent := 'none';
end;

destructor TMCPAccess.Destroy;
begin
  CloseTarget;
  FLock.Free;
  inherited Destroy;
end;

procedure TMCPAccess.CloseTarget;
begin
  if FHandle <> 0 then CloseHandle(FHandle);
  FHandle := 0;
end;

function TMCPAccess.Request(const Client, Reason: string; PID: DWORD; Tiers: TMCPTiers): string;
var
  Id: TProcessIdentity;
  Row: TProcessRow;
  Err, Why: string;
  Wait: Int64;
  Notify: Boolean;
begin
  Tiers := Tiers - [mtRead];
  if Tiers = [] then
    raise EToolError.CreateTool('invalid_argument', 'No access level was asked for');
  Id.PID := 0; Id.Created := 0; Id.Name := ''; Id.Path := '';
  // analyze and write_workspace concern files and the workspace, not a process
  if Tiers * PROCESS_TIERS <> [] then
  begin
    if not QueryIdentity(PID, Id, Err) then
    begin
      // Windows does not let the critical ones be queried: say what they are, not that they are gone
      Id.PID := PID;
      Id.Name := '';
      for Row in ListProcessRows do
        if Row.PID = PID then Id.Name := Row.Name;
      if (Id.Name <> '') and IsProtectedProcess(Id, Why) then
        raise EToolError.CreateTool('no_access', 'Access to ' + Id.Name + ' is never granted: ' + Why);
      raise EToolError.CreateTool('not_found', Err, 'Use list_processes to find the process id');
    end;
    if IsProtectedProcess(Id, Why) then
      raise EToolError.CreateTool('no_access', 'Access to ' + Id.Name + ' is never granted: ' + Why);
  end;
  Notify := False;
  FLock.Enter;
  try
    if (Tiers * WORKSPACE_TIERS - Core.WorkspaceTiers = []) and ((Tiers * PROCESS_TIERS = [])
      or (FActive and SameProcess(FTarget, Id) and (Tiers * PROCESS_TIERS - FTiers = []))) then
      Exit('granted');
    if FPending.Serial <> 0 then
    begin
      if (FPending.Target.PID = Id.PID) and (FPending.Target.Created = Id.Created) and (FPending.Tiers = Tiers) then
        Exit('pending');
      raise EToolError.CreateTool('conflict', 'Another request is waiting for the person',
        'Poll get_access_status; only one request can be pending');
    end;
    if FDeniedAt <> 0 then
    begin
      Wait := Int64(FDeniedAt) + REQUEST_COOLDOWN_MS - Int64(GetTickCount64);
      if Wait > 0 then
        raise EToolError.CreateTool('no_access', 'The person refused. Wait ' +
          IntToStr((Wait + 999) div 1000) + ' seconds before asking again',
          'Explain to the person why the access would help before retrying');
    end;
    Inc(FNextSerial);
    FPending.Serial := FNextSerial;
    FPending.Client := CleanText(Client, 48);
    FPending.Reason := CleanText(Reason, MAX_REASON);
    FPending.Target := Id;
    FPending.Tiers := Tiers;
    FPending.Since := GetTickCount64;
    Notify := True;
    Result := 'pending';
  finally
    FLock.Leave;
  end;
  if Notify then
  begin
    Core.Touch;
    if Assigned(OnChange) then OnChange();
  end;
end;

function TMCPAccess.PendingRequest(out R: TAccessRequest): Boolean;
begin
  FLock.Enter;
  try
    R := FPending;
    Result := FPending.Serial <> 0;
  finally
    FLock.Leave;
  end;
end;

procedure TMCPAccess.SetAutoApproval(Approve, Script: Boolean);
begin
  Script := Script and Approve;
  FLock.Enter;
  try
    if (Approve and not FAutoApprove) or (Script and not FAutoScript) then FAutoSuspended := False;
    FAutoApprove := Approve;
    FAutoScript := Script;
  finally
    FLock.Leave;
  end;
  Core.Touch;
end;

procedure TMCPAccess.SuspendAutoApproval;
var
  Was: Boolean;
begin
  FLock.Enter;
  try
    Was := FAutoApprove and not FAutoSuspended;
    FAutoSuspended := True;
  finally
    FLock.Leave;
  end;
  if Was then Core.Log('person', 'auto_approval', 'ok', 'suspended by a revoke', 0);
end;

procedure TMCPAccess.ResumeAutoApproval;
begin
  FLock.Enter;
  try
    FAutoSuspended := False;
  finally
    FLock.Leave;
  end;
  Core.Touch;
end;

function TMCPAccess.AutoApprovalState: string;
begin
  FLock.Enter;
  try
    if not FAutoApprove then Result := 'off'
    else if FAutoSuspended then Result := 'suspended'
    else if FAutoScript then Result := 'on_with_script'
    else Result := 'on';
  finally
    FLock.Leave;
  end;
end;

function TMCPAccess.AutoTiers(const R: TAccessRequest): TMCPTiers;
begin
  Result := [];
  FLock.Enter;
  try
    if not FAutoApprove or FAutoSuspended then Exit;
    Result := R.Tiers - Core.WorkspaceTiers;
    if FActive and SameProcess(FTarget, R.Target) then Result := Result - FTiers;
    if not FAutoScript then Exclude(Result, mtScript);
  finally
    FLock.Leave;
  end;
end;

procedure TMCPAccess.Answer(Serial: Integer; Tiers: TMCPTiers; Automatic: Boolean);
var
  R: TAccessRequest;
  Now_: TProcessIdentity;
  Err: string;
  ProcessTiers: TMCPTiers;
begin
  FLock.Enter;
  try
    if (FPending.Serial = 0) or (FPending.Serial <> Serial) then Exit;
    R := FPending;
    FPending.Serial := 0;
    Tiers := Tiers * R.Tiers;   // never more than was asked
    FLastSerial := Serial;
    if Tiers = [] then
    begin
      FLastAnswer := 'denied';
      FDeniedAt := GetTickCount64;
    end
    else
      FLastAnswer := 'granted';
  finally
    FLock.Leave;
  end;
  if Tiers = [] then
  begin
    Core.Log('person', 'access', 'denied', 'refused ' + TierList(R.Tiers) + ' for ' + R.Client, 0,
      R.Target.Name + ' (' + IntToStr(R.Target.PID) + ')');
    if Assigned(OnChange) then OnChange();
    Exit;
  end;
  // the process could have ended and its id been reused while the dialog was open
  if (Tiers * PROCESS_TIERS <> []) and (not QueryIdentity(R.Target.PID, Now_, Err) or not SameProcess(Now_, R.Target)) then
  begin
    FLock.Enter;
    try FLastAnswer := 'cancelled'; FLastEvent := 'process_exited'; finally FLock.Leave; end;
    Core.Log('person', 'access', 'error', 'the process ended before the answer', 0, R.Target.Name);
    if Assigned(OnChange) then OnChange();
    Exit;
  end;
  if Tiers * WORKSPACE_TIERS <> [] then
    Core.SetWorkspaceTiers(Core.WorkspaceTiers + Tiers * WORKSPACE_TIERS);
  ProcessTiers := Tiers * PROCESS_TIERS;
  if ProcessTiers <> [] then
  begin
    if Automatic and (Tiers * WORKSPACE_TIERS <> []) then
      Core.Log('auto', 'access', 'ok', 'auto-approved ' + TierList(Tiers * WORKSPACE_TIERS) + ' for ' + R.Client, 0);
    Grant(R.Target, ProcessTiers, R.Client, Automatic);
  end
  else
  begin
    if Automatic then Core.Log('auto', 'access', 'ok', 'auto-approved ' + TierList(Tiers) + ' for ' + R.Client, 0)
    else Core.Log('person', 'access', 'ok', 'allowed ' + TierList(Tiers), 0);
    if Assigned(OnChange) then OnChange();
  end;
end;

procedure TMCPAccess.CancelPending(const Why: string);
var
  Had: Boolean;
begin
  FLock.Enter;
  try
    Had := FPending.Serial <> 0;
    if Had then
    begin
      FLastSerial := FPending.Serial;
      FLastAnswer := 'cancelled';
      FPending.Serial := 0;
    end;
  finally
    FLock.Leave;
  end;
  if Had then
  begin
    Core.Log('system', 'access', 'cancelled', Why, 0);
    if Assigned(OnChange) then OnChange();
  end;
end;

procedure TMCPAccess.Grant(const Target: TProcessIdentity; Tiers: TMCPTiers; const Source: string;
  Automatic: Boolean);
var
  Why, Name: string;
  Keep: Boolean;
  H: THandle;
begin
  Tiers := Tiers * PROCESS_TIERS;
  if Tiers = [] then Exit;
  if IsProtectedProcess(Target, Why) then
    raise EToolError.CreateTool('no_access', 'Access to ' + Target.Name + ' is never granted: ' + Why);
  Keep := FActive and SameProcess(FTarget, Target);
  if FActive and not Keep then Revoke('process_changed');
  H := OpenProcess(SYNCHRONIZE or PROCESS_QUERY_LIMITED, False, Target.PID);
  if H = 0 then H := OpenProcess(PROCESS_QUERY_LIMITED, False, Target.PID);
  FLock.Enter;
  try
    if Keep then
    begin
      CloseTarget;
      FTiers := FTiers + Tiers;
    end
    else
    begin
      CloseTarget;
      Inc(FEpoch);
      FTarget := Target;
      FTiers := Tiers;
      FSince := Now;
      FActive := True;
      FGrantAutomatic := False;
    end;
    if Automatic then FGrantAutomatic := True;
    FHandle := H;
    FLastEvent := 'granted';
    FLastAnswer := 'granted';   // an earlier refusal is history, and so is its pause
    FDeniedAt := 0;
    Name := Target.Name + ' (' + IntToStr(Target.PID) + ')';
  finally
    FLock.Leave;
  end;
  if Automatic then Core.Log('auto', 'access', 'ok', 'auto-approved ' + TierList(Tiers) + ' for ' + Source, 0, Name)
  else Core.Log('person', 'access', 'ok', 'allowed ' + TierList(Tiers) + ' to ' + Source, 0, Name);
  if Assigned(OnChange) then OnChange();
end;

procedure TMCPAccess.Revoke(const Reason: string);
var
  Had: Boolean;
  Name: string;
begin
  FLock.Enter;
  try
    Had := FActive;
    Name := '';
    if Had then Name := FTarget.Name + ' (' + IntToStr(FTarget.PID) + ')';
    FActive := False;
    FTiers := [];
    Inc(FEpoch);
    if Had then FLastEvent := Reason;
    CloseTarget;
    if FPending.Serial <> 0 then
    begin
      FLastSerial := FPending.Serial;
      FLastAnswer := 'cancelled';
      FPending.Serial := 0;
    end;
  finally
    FLock.Leave;
  end;
  if Had then
  begin
    Core.Log('system', 'revoke', 'ok', Reason, 0, Name);
    if Assigned(OnCleanup) then OnCleanup(Reason);
  end;
  Core.Touch;
  if Assigned(OnChange) then OnChange();
end;

procedure TMCPAccess.VerifyTarget(OpenedPID: DWORD);
var
  R: TAccessRequest;
  Id: TProcessIdentity;
  Err: string;
begin
  if PendingRequest(R) and (R.Target.PID <> 0)
    and (not QueryIdentity(R.Target.PID, Id, Err) or not SameProcess(Id, R.Target)) then
    CancelPending('the requested process ended');
  if not FActive then Exit;
  if (FHandle <> 0) and HasEnded(FHandle) then Revoke('process_exited')
  else if (FHandle = 0) and (not QueryIdentity(FTarget.PID, Id, Err) or not SameProcess(Id, FTarget)) then
    Revoke('process_exited')
  else if OpenedPID <> FTarget.PID then Revoke('process_changed');
end;

procedure TMCPAccess.Check(Tier: TMCPTier);
var
  Code, Msg: string;
begin
  FLock.Enter;
  try
    if FActive and (FHandle <> 0) and HasEnded(FHandle) then
      raise EToolError.CreateTool('process_exited', FTarget.Name + ' has ended',
        'Ask for access to the new process with request_access');
    if FActive and (Tier in FTiers) then Exit;
    if FActive then
      raise EToolError.CreateTool('tier_required', 'This needs the "' + TierName(Tier) +
        '" level; the person allowed only: ' + TierList(FTiers),
        'Call request_access with pid ' + IntToStr(FTarget.PID) + ' and levels ["' + TierName(Tier) + '"]');
    Code := 'no_access';
    Msg := 'No process access has been allowed';
    if (FLastEvent = 'process_exited') or (FLastEvent = 'process_changed') then
    begin
      Code := FLastEvent;
      if Code = 'process_exited' then Msg := 'The process of the previous grant has ended'
      else Msg := 'RageEngine is working on another process: the previous grant ended';
    end;
  finally
    FLock.Leave;
  end;
  raise EToolError.CreateTool(Code, Msg + '. This needs the "' + TierName(Tier) + '" level',
    'Call list_processes, then request_access, then poll get_access_status');
end;

function TMCPAccess.Active: Boolean;
begin
  Result := FActive;
end;

function TMCPAccess.Allowed(Tier: TMCPTier): Boolean;
begin
  FLock.Enter;
  try Result := FActive and (Tier in FTiers); finally FLock.Leave; end;
end;

function TMCPAccess.Tiers: TMCPTiers;
begin
  FLock.Enter;
  try
    if FActive then Result := FTiers else Result := [];
  finally
    FLock.Leave;
  end;
end;

function TMCPAccess.Target: TProcessIdentity;
begin
  FLock.Enter;
  try Result := FTarget; finally FLock.Leave; end;
end;

function TMCPAccess.Epoch: Integer;
begin
  FLock.Enter;
  try Result := FEpoch; finally FLock.Leave; end;
end;

function TMCPAccess.TargetText: string;
begin
  FLock.Enter;
  try
    if FActive then Result := FTarget.Name + ' (' + IntToStr(FTarget.PID) + ')'
    else Result := '';
  finally
    FLock.Leave;
  end;
end;

function TMCPAccess.StatusJson: TJSONObject;
var
  Wait: Int64;
  Pending: TJSONObject;
begin
  Result := TJSONObject.Create;
  FLock.Enter;
  try
    if FPending.Serial <> 0 then Result.Add('state', 'pending')
    else if FActive then Result.Add('state', 'granted')
    else if (FLastAnswer = 'denied') then Result.Add('state', 'denied')
    else if FLastEvent <> 'none' then Result.Add('state', 'revoked')
    else Result.Add('state', 'none');
    if FActive then
    begin
      Result.Add('target', IdentityJson(FTarget));
      Result.Add('levels', TiersJson(FTiers));
      Result.Add('since', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', FSince));
      if FGrantAutomatic then Result.Add('approved_automatically', True);
    end;
    if not FAutoApprove then Result.Add('auto_approval', 'off')
    else if FAutoSuspended then Result.Add('auto_approval', 'suspended')
    else if FAutoScript then Result.Add('auto_approval', 'on_with_script')
    else Result.Add('auto_approval', 'on');
    Result.Add('workspace_levels', TiersJson(Core.WorkspaceTiers));
    Result.Add('epoch', FEpoch);
    if FPending.Serial <> 0 then
    begin
      Pending := TJSONObject.Create;
      Pending.Add('request_id', FPending.Serial);
      if FPending.Target.PID <> 0 then Pending.Add('target', IdentityJson(FPending.Target));
      Pending.Add('levels', TiersJson(FPending.Tiers));
      Result.Add('pending', Pending);
    end;
    if FLastSerial <> 0 then
    begin
      Result.Add('last_request_id', FLastSerial);
      Result.Add('last_answer', FLastAnswer);
    end;
    if not FActive and (FLastEvent <> 'none') then Result.Add('ended_because', FLastEvent);
    if FDeniedAt <> 0 then
    begin
      Wait := Int64(FDeniedAt) + REQUEST_COOLDOWN_MS - Int64(GetTickCount64);
      if Wait > 0 then Result.Add('cooldown_seconds', (Wait + 999) div 1000);
    end;
  finally
    FLock.Leave;
  end;
end;

initialization
  Access := TMCPAccess.Create;

finalization
  FreeAndNil(Access);

end.
