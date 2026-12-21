program settings_test;
{$mode objfpc}{$H+}
uses SysUtils, Classes, fpjson, jsonparser, ragesettings;
var Fails: Integer = 0;
procedure Check(C: Boolean; const N: string);
begin
  if C then WriteLn('ok   ', N) else begin WriteLn('FAIL ', N); Inc(Fails); end;
end;
procedure WriteFile(const P, T: string);
var SL: TStringList;
begin
  SL := TStringList.Create; try SL.Text := T; SL.SaveToFile(P); finally SL.Free; end;
end;
var
  S, S2: TRageSettings; Err, Dir, P: string; R: TLoadReport; Doc: TJSONData; L: TStringList;
begin
  Dir := IncludeTrailingPathDelimiter(GetTempDir) + 'rage-settings-test';
  ForceDirectories(Dir);
  P := Dir + PathDelim + 'settings.json';
  DeleteFile(P);
  S := TRageSettings.Create(P);
  Check(S.GetInt('mcp.port') = 18337, 'default port');
  Check(not S.GetBool('mcp.autostart'), 'default autostart off');
  Check(not S.SetValue('mcp.port', '80', Err), 'port below range rejected');
  Check(not S.SetValue('mcp.port', 'abc', Err), 'port not a number rejected');
  Check(not S.SetValue('mcp.autostart', 'yes', Err), 'bool must be true/false');
  Check(not S.SetValue('nope.key', '1', Err) and (Err = 'Unknown setting'), 'unknown key rejected');
  Check(S.GetInt('mcp.port') = 18337, 'rejected values leave state unchanged');
  Check(S.SetValue('mcp.port', '20000', Err) and S.SetValue('mcp.autostart', 'true', Err), 'valid values accepted');
  Check(S.Save(Err), 'save');
  Check(not FileExists(P + '.tmp'), 'no temp file left behind');
  S2 := TRageSettings.Create(P);
  Check(S2.Reload(Err) and (S2.GetInt('mcp.port') = 20000) and S2.GetBool('mcp.autostart'), 'round trip');
  Check(S2.LastReport.FromVersion = SETTINGS_SCHEMA_VERSION, 'schema version written');
  S2.Free;
  S.ResetCategory('MCP');
  Check((S.GetInt('mcp.port') = 18337) and S.IsDefault('mcp.autostart'), 'reset category');
  S.SetValue('logging.audit_entries', '500', Err);
  S.ResetAll;
  Check(S.GetInt('logging.audit_entries') = 1000, 'reset all');
  L := S.Search('snapshot'); Check((L.Count = 1) and (L[0] = 'workspace.max_snapshots'), 'search finds snapshots'); L.Free;
  L := S.Search('MCP'); Check(L.Count >= 2, 'search by category'); L.Free;
  L := S.Search('zzzz'); Check(L.Count = 0, 'search no match'); L.Free;
  // migration: v1 nested layout
  WriteFile(P, '{"schema_version":1,"mcp":{"port":19000,"autostart":true}}');
  Check(S.Reload(Err) and (S.GetInt('mcp.port') = 19000) and S.GetBool('mcp.autostart') and S.LastReport.Migrated, 'migrate v1 nested');
  // migration: v0 flat legacy keys + junk
  S.ResetAll;
  WriteFile(P, '{"mcp_port":19001,"show_dashboard":false,"mystery":1,"refresh_ms":99999}');
  Check(S.Reload(Err), 'migrate v0 loads');
  R := S.LastReport;
  Check((S.GetInt('mcp.port') = 19001) and not S.GetBool('general.show_dashboard'), 'v0 keys mapped');
  Check((R.Unknown = 1) and (R.Rejected = 1) and (S.GetInt('performance.refresh_ms') = 1000), 'unknown dropped, out of range rejected');
  // corrupt / hostile files
  WriteFile(P, '{not json');
  S.ResetAll;
  Check(not S.Reload(Err) and (S.GetInt('mcp.port') = 18337), 'corrupt file keeps defaults');
  WriteFile(P, '[1,2,3]');
  Check(not S.Reload(Err), 'non-object rejected');
  WriteFile(P, '{"schema_version":99,"values":{"mcp.port":25000}}');
  Check(not S.Reload(Err) and (S.GetInt('mcp.port') = 18337), 'newer schema not applied');
  // import/export document
  S.SetValue('mcp.port', '21000', Err);
  Doc := S.ToJson;
  Check(TJSONObject(Doc).Objects['values'].Get('mcp.port', 0) = 21000, 'export has typed values');
  S.ResetAll;
  R := S.ApplyJson(TJSONObject(Doc));
  Check((S.GetInt('mcp.port') = 21000) and (R.Rejected = 0), 'import applies export');
  Doc.Free;
  S.Free;
  if Fails > 0 then Halt(1);
  WriteLn('ALL PASS');
end.
