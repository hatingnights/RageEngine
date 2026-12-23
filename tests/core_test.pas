program core_test;
{$mode objfpc}{$H+}
uses Windows, SysUtils, fpjson, jsonparser, mcpcore, mcpaccess;
var Fails: Integer = 0;
procedure Check(C: Boolean; const N: string);
begin
  if C then WriteLn('ok   ', N) else begin WriteLn('FAIL ', N); Inc(Fails); end;
end;
const
  BadPaths: array[0..7] of string = ('\\host\share\a.exe', '//host/share/a.exe', '\/host\share\a.exe',
    '/\host\share\a.exe', '\\?\C:\a.exe', '//./pipe/x', '\??\UNC\host\share\a.exe', '..\..\x.exe');
  OddFloats: array[0..3] of string = ('FFFFFFFFFFFFFFFF', '0100807F', '0000807F', '010000000000F07F');
type
  TCleanupCount = class
    Count: Integer;
    Reason: string;
    procedure Run(const AReason: string);
  end;

procedure TCleanupCount.Run(const AReason: string);
begin
  Inc(Count);
  Reason := AReason;
end;

function ErrorCode(Tier: TMCPTier): string;
begin
  Result := '';
  try
    Access.Check(Tier);
  except
    on E: EToolError do Result := E.Code;
  end;
end;

function RequestError(PID: DWORD; Tiers: TMCPTiers): string;
begin
  try
    Result := Access.Request('t', 'because', PID, Tiers);
  except
    on E: EToolError do Result := E.Code;
  end;
end;

{ A process of our own that waits, to be granted and then ended. }
function StartVictim(out PI: TProcessInformation): Boolean;
var
  SI: TStartupInfo;
  Line: string;
begin
  FillChar(SI, SizeOf(SI), 0);
  SI.cb := SizeOf(SI);
  SI.dwFlags := STARTF_USESHOWWINDOW;
  SI.wShowWindow := SW_HIDE;
  Line := 'cmd.exe /c ping -n 30 127.0.0.1 >nul';
  UniqueString(Line);
  Result := CreateProcess(nil, PChar(Line), nil, nil, False, CREATE_NO_WINDOW, nil, nil, SI, PI);
end;

procedure AccessModel;
var
  PI: TProcessInformation;
  Cleanup: TCleanupCount;
  Id: TProcessIdentity;
  R: TAccessRequest;
  Err: string;
  Epoch: Integer;
  S: TJSONObject;
begin
  Cleanup := TCleanupCount.Create;
  Access.OnCleanup := @Cleanup.Run;
  Check(ErrorCode(mtInspect) = 'no_access', 'no process access by default');
  Check(RequestError(4, [mtInspect]) <> 'pending', 'the system process is never granted');
  Check(RequestError(GetCurrentProcessId, [mtInspect]) = 'no_access', 'RageEngine itself is never granted');
  Check(StartVictim(PI), 'started a process to grant');
  try
    Check(RequestError(PI.dwProcessId, [mtInspect, mtScript]) = 'pending', 'request waits for the person');
    Check(RequestError(PI.dwProcessId, [mtInspect, mtScript]) = 'pending', 'the same request again is the same one');
    Check(RequestError(PI.dwProcessId, [mtModify]) = 'conflict', 'only one request can wait');
    Check(Access.PendingRequest(R) and (R.Target.PID = PI.dwProcessId), 'pending request is readable');
    Access.Answer(R.Serial, [mtInspect, mtControl]);     // control was not asked
    Check(Access.Allowed(mtInspect) and not Access.Allowed(mtControl) and not Access.Allowed(mtScript),
      'only what was asked and ticked is granted');
    Check(ErrorCode(mtModify) = 'tier_required', 'other levels are refused');
    Check(RequestError(PI.dwProcessId, [mtInspect]) = 'granted', 'covered request answers granted');
    Check(RequestError(PI.dwProcessId, [mtModify]) = 'pending', 'more levels ask again');
    Check(Access.PendingRequest(R), 'second request pending');
    Access.Answer(R.Serial, []);
    Check(Access.Allowed(mtInspect) and not Access.Allowed(mtModify), 'refusal keeps what was granted');
    Check(RequestError(PI.dwProcessId, [mtModify]) = 'no_access', 'a refusal pauses new requests');
    Epoch := Access.Epoch;
    Access.VerifyTarget(PI.dwProcessId);
    Check(Access.Active, 'grant holds while the process is open');
    Access.VerifyTarget(PI.dwProcessId + 4);
    Check(not Access.Active and (Cleanup.Count = 1) and (Cleanup.Reason = 'process_changed') and (Access.Epoch > Epoch),
      'opening another process revokes and cleans up');
    Check(QueryIdentity(PI.dwProcessId, Id, Err), 'identity of the process');
    Access.Grant(Id, [mtInspect, mtModify], 'person');
    Check(Access.Allowed(mtModify), 'grant by the person');
    TerminateProcess(PI.hProcess, 0);
    WaitForSingleObject(PI.hProcess, 5000);
    Access.VerifyTarget(PI.dwProcessId);
    Check(not Access.Active and (Cleanup.Reason = 'process_exited'), 'a process that ends revokes');
    S := Access.StatusJson;
    Check((S.Get('state', '') = 'revoked') and (S.Get('ended_because', '') = 'process_exited'), 'status says why');
    S.Free;
    Check(ErrorCode(mtInspect) = 'process_exited', 'calls after it say the process ended');
  finally
    CloseHandle(PI.hThread);
    CloseHandle(PI.hProcess);
    Access.OnCleanup := nil;
    Cleanup.Free;
  end;
end;

{ Opt-in auto-approval: what it may approve, script apart, protected processes, revoke. }
procedure AutoApproval;
var
  PI: TProcessInformation;
  R: TAccessRequest;
  S: TJSONObject;
  Log: TJSONData;

  function Ask(Tiers: TMCPTiers): TMCPTiers;
  begin
    Result := [];
    if (RequestError(PI.dwProcessId, Tiers) = 'pending') and Access.PendingRequest(R) then Result := Access.AutoTiers(R);
  end;

begin
  Core.RevokeWorkspace;
  Check(Access.AutoApprovalState = 'off', 'auto-approval is off by default');
  Check(StartVictim(PI), 'started a process to grant');
  try
    Check(Ask([mtInspect, mtModify]) = [], 'off: the person is asked');
    Access.CancelPending('test');
    Access.SetAutoApproval(False, True);
    Check(Access.AutoApprovalState = 'off', 'the script option alone switches nothing on');
    Access.SetAutoApproval(True, False);
    Check(Access.AutoApprovalState = 'on', 'on');
    Check(Ask([mtInspect, mtScript]) = [mtInspect], 'on: everything but script');
    Access.Answer(R.Serial, Access.AutoTiers(R), True);
    Check(Access.Allowed(mtInspect) and not Access.Allowed(mtScript), 'granted without script');
    S := Access.StatusJson;
    Check(S.Get('approved_automatically', False) and (S.Get('auto_approval', '') = 'on'), 'status says it was automatic');
    S.Free;
    Log := Core.AuditPage(0, 10, 'auto');
    Check(Pos('auto-approved inspect', Log.AsJSON) > 0, 'the log marks it as automatic');
    Log.Free;
    Check(Ask([mtInspect, mtScript]) = [], 'asking again for what is missing reaches the person');
    Access.CancelPending('test');
    Check(Ask([mtScript]) = [], 'script alone is asked');
    Access.CancelPending('test');
    Check(RequestError(4, [mtInspect]) = 'no_access', 'a protected process stays refused');
    Check(RequestError(GetCurrentProcessId, [mtInspect]) = 'no_access', 'so does RageEngine');
    Access.SetAutoApproval(True, True);
    Check((Ask([mtScript]) = [mtScript]) and (Access.AutoApprovalState = 'on_with_script'), 'script with the second option');
    Access.Answer(R.Serial, [mtScript], True);
    Check(Access.Allowed(mtScript), 'script granted automatically');
    Access.SuspendAutoApproval;       // what a revoke by the person does
    Access.Revoke('revoked by the person');
    Check(Access.AutoApprovalState = 'suspended', 'a revoke suspends it');
    Check(Ask([mtInspect]) = [], 'so the client cannot get it back by asking');
    Access.CancelPending('test');
    Access.SetAutoApproval(True, True);
    Check(Access.AutoApprovalState = 'suspended', 'applying unchanged settings does not resume');
    Access.ResumeAutoApproval;
    Check(Ask([mtInspect]) = [mtInspect], 'resumed');
    Access.CancelPending('test');
    Access.SuspendAutoApproval;
    Access.SetAutoApproval(False, False);
    Access.SetAutoApproval(True, False);
    Check(Access.AutoApprovalState = 'on', 'switching it on anew ends the suspension');
    Access.SetAutoApproval(False, False);
    Check(Ask([mtInspect]) = [], 'switched off again');
    Access.CancelPending('test');
    Check(Ask([mtAnalyze]) = [], 'workspace levels are asked too when off');
    Access.CancelPending('test');
    Access.SetAutoApproval(True, False);
    Check((Ask([mtAnalyze]) = [mtAnalyze]), 'and approved when on');
    Access.Answer(R.Serial, [mtAnalyze], True);
    Check(Core.WorkspaceAllowed(mtAnalyze), 'analyze granted automatically');
    Access.SetAutoApproval(False, False);
    Core.RevokeWorkspace;
  finally
    TerminateProcess(PI.hProcess, 0);
    CloseHandle(PI.hThread);
    CloseHandle(PI.hProcess);
  end;
end;

var
  B, B2: TBytes; Err: string; Id1, Id2, Id, I: Integer;
  R: TJSONObject; D: TJSONData; Tok: string; Rev: Int64;
begin
  Tok := '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  Check(Pos('0123', RedactSecrets('auth Bearer ' + Tok + ' x')) = 0, 'redact bearer');
  Check(Pos('0123', RedactSecrets('raw ' + Tok)) = 0, 'redact bare hex token');
  Check(RedactSecrets('addr 0x7FF612340000') = 'addr 0x7FF612340000', 'short hex kept');
  Check(HexToBytes('de ad be ef', B, Err) and (Length(B) = 4), 'hex parse');
  Check(not HexToBytes('abc', B, Err), 'odd hex rejected');
  Check(not HexToBytes('zz', B, Err), 'bad hex rejected');
  Check(not HexToBytes('', B, Err), 'empty rejected');
  Check(not Core.WorkspaceAllowed(mtWriteWorkspace), 'default read-only');
  Core.SetWorkspaceTiers([mtWriteWorkspace, mtScript]);
  Check(Core.WorkspaceAllowed(mtWriteWorkspace) and (Core.WorkspaceTiers = [mtWriteWorkspace]),
    'grant, process levels are not workspace levels');
  Core.RevokeWorkspace;
  Check(not Core.WorkspaceAllowed(mtWriteWorkspace), 'revoke');
  Check(Core.AddBookmark('x', 'zzzz', '', 'manual', pvManual, Err) = 0, 'bad address rejected');
  Id := Core.AddBookmark('hp', '0x7FF612340000', 'n', 'ai:test', pvUnverified, Err);
  Check(Id = 1, 'bookmark added');
  R := Core.BookmarksJson(0, 10);
  Check(R.Arrays['items'].Objects[0].Get('provenance', '') = 'unverified', 'ai provenance unverified');
  R.Free;
  HexToBytes('00112233445566778899', B, Err);
  HexToBytes('00112299445566778800', B2, Err);
  Id1 := Core.AddSnapshot('a', '', B, Err);
  Id2 := Core.AddSnapshot('b', '', B2, Err);
  R := Core.CompareSnapshots(Id1, Id2, 10);
  Check((R <> nil) and (R.Get('changed_bytes', 0) = 2) and (R.Get('run_count', 0) = 2), 'diff runs');
  R.Free;
  R := Core.SnapshotExportJson(Id1);
  Check(Core.SnapshotImportJson(R, Err) > 0, 'export/import roundtrip');
  R.Strings['hex'] := 'ff';
  Check(Core.SnapshotImportJson(R, Err) = 0, 'tamper rejected: ' + Err);
  R.Free;
  R := InspectBuffer(B, 'big');
  Check(R.Objects['first4'].Get('uint32', Int64(0)) = $00112233, 'big endian u32');
  R.Free;
  R := InspectBuffer(B, 'little');
  Check(R.Objects['first4'].Get('uint32', Int64(0)) = $33221100, 'little endian u32');
  R.Free;
  Id := Core.BeginCall('t', 'get_status', 'read', 'token=' + Tok); Core.EndCall(Id, 'ok', 'Bearer ' + Tok, 3);
  D := Core.AuditPage(0, 10, '');
  Check(Pos('0123', D.AsJSON) = 0, 'audit redacted');
  D.Free;

  // a new server session is read-only again and keeps the log and the workspace
  Core.SetWorkspaceTiers([mtAnalyze, mtWriteWorkspace]);
  Id1 := Core.BookmarkCount; Id2 := Core.SnapshotCount; Id := Core.AuditCount;
  Rev := Core.Revision;
  Core.NewSession;
  Check(Core.WorkspaceTiers = [], 'new session revokes every grant');
  Check((Core.BookmarkCount = Id1) and (Core.SnapshotCount = Id2) and (Core.AuditCount = Id) and (Id2 > 0) and (Id > 0),
    'new session keeps log, bookmarks and snapshots');
  HexToBytes('aabb', B, Err);
  Check(Core.AddSnapshot('later', '', B, Err) > Id2, 'snapshot ids stay unique across sessions');
  Check(Core.Revision > Rev, 'revision grows with changes');
  Rev := Core.Revision;
  Core.AuditPage(0, 10, '').Free;
  Check(Core.Revision = Rev, 'reading does not change the revision');

  // lists and exports return every bookmark, the MCP page stays capped
  for I := 1 to 150 do Core.AddBookmark('b' + IntToStr(I), IntToHex(I, 4), '', 'manual', pvManual, Err);
  R := Core.AllBookmarksJson;
  Check((R.Arrays['items'].Count = Core.BookmarkCount) and (R.Get('total', 0) = Core.BookmarkCount) and (Core.BookmarkCount > 150),
    'all bookmarks exported (' + IntToStr(R.Arrays['items'].Count) + ')');
  R.Free;
  R := Core.BookmarksJson(0, 1000);
  Check((R.Arrays['items'].Count = 100) and (R.Get('next_offset', 0) = 100), 'one page is at most 100');
  R.Free;
  R := Core.BookmarksJson(100000, 100);
  Check(R.Arrays['items'].Count = 0, 'offset past the end is empty');
  R.Free;

  // paths the PE analyzer must refuse
  for I := 0 to High(BadPaths) do
    Check(IsPathRejected(BadPaths[I]), 'path refused: ' + BadPaths[I]);
  Check(not IsPathRejected('C:\Windows\System32\notepad.exe') and not IsPathRejected('C:/Windows/notepad.exe'),
    'normal paths accepted');

  // NaN and infinity decode as null instead of raising
  for I := 0 to High(OddFloats) do
  begin
    HexToBytes(OddFloats[I], B, Err);
    try
      R := InspectBuffer(B, 'little');
      Check(R.Objects['first4'].Find('float') <> nil, 'decodes ' + OddFloats[I]);
      R.Free;
    except
      on E: Exception do Check(False, OddFloats[I] + ' raised ' + E.ClassName);
    end;
  end;
  HexToBytes('FFFF7F7F', B, Err);
  R := InspectBuffer(B, 'little');
  Check(R.Objects['first4'].Find('float').JSONType = jtNumber, 'largest finite float is a number');
  R.Free;
  HexToBytes('000000000000F07F', B, Err);
  R := InspectBuffer(B, 'little');
  Check(R.Objects['first8'].Find('double').JSONType = jtNull, 'infinite double is null');
  R.Free;

  AccessModel;
  AutoApproval;

  if Fails > 0 then Halt(1);
  WriteLn('ALL PASS');
end.
