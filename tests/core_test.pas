program core_test;
{$mode objfpc}{$H+}
uses SysUtils, fpjson, jsonparser, mcpcore;
var Fails: Integer = 0;
procedure Check(C: Boolean; const N: string);
begin
  if C then WriteLn('ok   ', N) else begin WriteLn('FAIL ', N); Inc(Fails); end;
end;
var
  B, B2: TBytes; Err: string; Id1, Id2, Id: Integer;
  R: TJSONObject; D: TJSONData; Tok: string;
begin
  Tok := '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
  Check(Pos('0123', RedactSecrets('auth Bearer ' + Tok + ' x')) = 0, 'redact bearer');
  Check(Pos('0123', RedactSecrets('raw ' + Tok)) = 0, 'redact bare hex token');
  Check(RedactSecrets('addr 0x7FF612340000') = 'addr 0x7FF612340000', 'short hex kept');
  Check(HexToBytes('de ad be ef', B, Err) and (Length(B) = 4), 'hex parse');
  Check(not HexToBytes('abc', B, Err), 'odd hex rejected');
  Check(not HexToBytes('zz', B, Err), 'bad hex rejected');
  Check(not HexToBytes('', B, Err), 'empty rejected');
  Check(not Core.Allowed(mpWriteWorkspace), 'default read-only');
  Core.SetPermissions([mpRead, mpWriteWorkspace]);
  Check(Core.Allowed(mpWriteWorkspace), 'grant');
  Core.RevokeAll;
  Check(not Core.Allowed(mpWriteWorkspace), 'revoke');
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
  Id := Core.BeginCall('t', 'get_engine_info'); Core.EndCall(Id, 'ok', 'Bearer ' + Tok, 3);
  D := Core.AuditPage(0, 10, '');
  Check(Pos('0123', D.AsJSON) = 0, 'audit redacted');
  D.Free;
  Check(ToolCount = 15, 'registry populated');
  if Fails > 0 then Halt(1);
  WriteLn('ALL PASS');
end.
