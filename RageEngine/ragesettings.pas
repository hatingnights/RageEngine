unit ragesettings;

{ RageEngine settings model: typed definitions with defaults and ranges, JSON
  persistence (atomic write), import/export, reset, search and schema migration.
  No LCL dependency so it can be tested with fpc alone. Only settings that are
  wired to real behaviour are defined here. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, fpjson, jsonparser, Windows;

const
  SETTINGS_SCHEMA_VERSION = 2;

type
  TSettingKind = (skBool, skInt, skEnum);

  TSettingDef = record
    Key: string;
    Category: string;
    Title: string;
    Hint: string;
    Kind: TSettingKind;
    Default: string;
    MinV, MaxV: Int64;
    Choices: string;        // comma separated, skEnum only
    NeedsRestart: Boolean;
  end;

  TLoadReport = record
    Loaded: Boolean;
    FromVersion: Integer;
    Migrated: Boolean;
    Applied: Integer;
    Rejected: Integer;       // invalid value, default kept
    Unknown: Integer;        // keys not in the schema, dropped
    Note: string;
  end;

  TRageSettings = class
  private
    FValues: TStringList;
    FPath: string;
    function ReadSettingsFile(const APath: string; out Err: string): Boolean;
  public
    LastReport: TLoadReport;
    constructor Create(const APath: string);
    destructor Destroy; override;
    function Count: Integer;
    function DefAt(I: Integer): TSettingDef;
    function Find(const Key: string; out D: TSettingDef): Boolean;
    function Categories: TStringList;
    function GetStr(const Key: string): string;
    function GetBool(const Key: string): Boolean;
    function GetInt(const Key: string): Int64;
    function Validate(const Key, Value: string; out Err: string): Boolean;
    function SetValue(const Key, Value: string; out Err: string): Boolean;
    function IsDefault(const Key: string): Boolean;
    procedure ResetKey(const Key: string);
    procedure ResetCategory(const Category: string);
    procedure ResetAll;
    function Search(const Query: string): TStringList;
    function ToJson: TJSONObject;
    function ApplyJson(Doc: TJSONObject): TLoadReport;
    function LoadFromFile(const APath: string; out Err: string): Boolean;
    function SaveToFile(const APath: string; out Err: string): Boolean;
    function Reload(out Err: string): Boolean;
    function Save(out Err: string): Boolean;
    property Path: string read FPath;
  end;

function DefaultSettingsPath: string;
function SettingsDefCount: Integer;
{ Settings that let AI clients in without asking: the person switches them on by hand, with a
  confirmation; a file that is imported never does. }
function IsGuardedSetting(const Key: string): Boolean;
{ The second one only means something with the first one on. }
procedure NormalizeGuarded(Pending: TStrings);
{ Puts an imported file's values into the pending ones of the dialog. Returns how many guarded
  settings it would have switched on and left as they were. }
function MergeImported(Imported: TRageSettings; Pending: TStrings): Integer;

var
  AppSettings: TRageSettings = nil;

implementation

var
  Defs: array of TSettingDef;
  InitErr: string;

procedure Def(const Key, Cat, Title, Hint: string; Kind: TSettingKind;
  const Default: string; MinV, MaxV: Int64; const Choices: string; Restart: Boolean);
var
  D: TSettingDef;
begin
  D.Key := Key; D.Category := Cat; D.Title := Title; D.Hint := Hint; D.Kind := Kind;
  D.Default := Default; D.MinV := MinV; D.MaxV := MaxV; D.Choices := Choices;
  D.NeedsRestart := Restart;
  SetLength(Defs, Length(Defs) + 1);
  Defs[High(Defs)] := D;
end;

procedure RegisterDefs;
begin
  Def('general.show_dashboard', 'General', 'Show the dashboard at startup',
    'Opens the RageEngine dashboard when the program starts.', skBool, 'false', 0, 0, '', False);
  Def('appearance.show_status_bar', 'Appearance', 'Show the status bar',
    'Process and MCP state at the bottom of the main window.', skBool, 'true', 0, 0, '', False);
  Def('mcp.port', 'MCP', 'MCP server port',
    'Loopback port of the MCP endpoint. Applied the next time the server starts.', skInt, '18337', 1024, 65535, '', True);
  Def('mcp.autostart', 'MCP', 'Start the MCP server at launch',
    'The server always starts read-only; permissions are never remembered.', skBool, 'false', 0, 0, '', False);
  Def('mcp.auto_approve', 'MCP', 'Auto-approve AI access requests',
    'Grants requests without asking, except "script". Protected processes stay refused.', skBool, 'false', 0, 0, '', False);
  Def('mcp.auto_approve_script', 'MCP', 'Also auto-approve script (Lua: full access to this PC)',
    'Then any client with the token gets full access to this PC without asking.', skBool, 'false', 0, 0, '', False);
  Def('security.max_request_kib', 'Security', 'Maximum request size (KiB)',
    'Larger MCP requests are rejected with HTTP 413.', skInt, '1024', 16, 4096, '', False);
  Def('security.confirm_grants', 'Security', 'Confirm before granting permissions',
    'Ask for confirmation in the MCP Manager before enabling analyze or write_workspace.', skBool, 'true', 0, 0, '', False);
  Def('workspace.max_bookmarks', 'Workspace', 'Maximum bookmarks',
    'Upper bound on bookmarks kept in memory.', skInt, '1000', 10, 5000, '', False);
  Def('workspace.max_snapshots', 'Workspace', 'Maximum snapshots',
    'Upper bound on snapshots kept in memory (each up to 64 KiB).', skInt, '64', 1, 256, '', False);
  Def('performance.refresh_ms', 'Performance', 'UI refresh interval (ms)',
    'How often the dashboard and MCP Manager refresh.', skInt, '1000', 250, 5000, '', False);
  Def('logging.audit_entries', 'Logging', 'Audit log size (entries)',
    'Number of MCP calls kept in the audit log; the oldest are dropped first.', skInt, '1000', 100, 5000, '', False);
end;

function SettingsDefCount: Integer;
begin
  Result := Length(Defs);
end;

function IsGuardedSetting(const Key: string): Boolean;
begin
  Result := (Key = 'mcp.auto_approve') or (Key = 'mcp.auto_approve_script');
end;

procedure NormalizeGuarded(Pending: TStrings);
begin
  if Pending.Values['mcp.auto_approve'] <> 'true' then Pending.Values['mcp.auto_approve_script'] := 'false';
end;

function MergeImported(Imported: TRageSettings; Pending: TStrings): Integer;
var
  I: Integer;
  Key: string;
begin
  Result := 0;
  for I := 0 to Imported.Count - 1 do
  begin
    Key := Imported.DefAt(I).Key;
    if IsGuardedSetting(Key) and (Imported.GetStr(Key) = 'true') and (Pending.Values[Key] <> 'true') then
      Inc(Result)
    else
      Pending.Values[Key] := Imported.GetStr(Key);
  end;
  NormalizeGuarded(Pending);
end;

function DefaultSettingsPath: string;
var
  Base: string;
begin
  Base := SysUtils.GetEnvironmentVariable('APPDATA');
  if Base = '' then Base := GetTempDir;
  Result := IncludeTrailingPathDelimiter(Base) + 'RageEngine' + PathDelim + 'settings.json';
end;

{ TRageSettings }

constructor TRageSettings.Create(const APath: string);
begin
  inherited Create;
  FPath := APath;
  FValues := TStringList.Create;
  FValues.CaseSensitive := True;
  ResetAll;
end;

destructor TRageSettings.Destroy;
begin
  FValues.Free;
  inherited Destroy;
end;

function TRageSettings.Count: Integer;
begin
  Result := Length(Defs);
end;

function TRageSettings.DefAt(I: Integer): TSettingDef;
begin
  Result := Defs[I];
end;

function TRageSettings.Find(const Key: string; out D: TSettingDef): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Defs) do
    if Defs[I].Key = Key then
    begin
      D := Defs[I];
      Exit(True);
    end;
  Result := False;
end;

function TRageSettings.Categories: TStringList;
var
  I: Integer;
begin
  Result := TStringList.Create;
  for I := 0 to High(Defs) do
    if Result.IndexOf(Defs[I].Category) < 0 then Result.Add(Defs[I].Category);
end;

function TRageSettings.GetStr(const Key: string): string;
var
  D: TSettingDef;
begin
  if not Find(Key, D) then Exit('');
  Result := FValues.Values[Key];
  if Result = '' then Result := D.Default;
end;

function TRageSettings.GetBool(const Key: string): Boolean;
begin
  Result := GetStr(Key) = 'true';
end;

function TRageSettings.GetInt(const Key: string): Int64;
var
  D: TSettingDef;
begin
  if not Find(Key, D) then Exit(0);
  Result := StrToInt64Def(GetStr(Key), StrToInt64Def(D.Default, 0));
end;

function TRageSettings.Validate(const Key, Value: string; out Err: string): Boolean;
var
  D: TSettingDef;
  N: Int64;
  L: TStringList;
begin
  Err := '';
  if not Find(Key, D) then
  begin
    Err := 'Unknown setting';
    Exit(False);
  end;
  case D.Kind of
    skBool:
      Result := (Value = 'true') or (Value = 'false');
    skInt:
      begin
        Result := TryStrToInt64(Value, N) and (N >= D.MinV) and (N <= D.MaxV);
        if not Result then
          Err := Format('Expected an integer between %d and %d', [D.MinV, D.MaxV]);
      end;
    skEnum:
      begin
        L := TStringList.Create;
        try
          L.CommaText := D.Choices;
          Result := L.IndexOf(Value) >= 0;
        finally
          L.Free;
        end;
      end;
  end;
  if (not Result) and (Err = '') then Err := 'Invalid value';
end;

function TRageSettings.SetValue(const Key, Value: string; out Err: string): Boolean;
begin
  Result := Validate(Key, Value, Err);
  if Result then FValues.Values[Key] := Value;
end;

function TRageSettings.IsDefault(const Key: string): Boolean;
var
  D: TSettingDef;
begin
  Result := Find(Key, D) and (GetStr(Key) = D.Default);
end;

procedure TRageSettings.ResetKey(const Key: string);
var
  D: TSettingDef;
begin
  if Find(Key, D) then FValues.Values[Key] := D.Default;
end;

procedure TRageSettings.ResetCategory(const Category: string);
var
  I: Integer;
begin
  for I := 0 to High(Defs) do
    if Defs[I].Category = Category then FValues.Values[Defs[I].Key] := Defs[I].Default;
end;

procedure TRageSettings.ResetAll;
var
  I: Integer;
begin
  FValues.Clear;
  for I := 0 to High(Defs) do FValues.Values[Defs[I].Key] := Defs[I].Default;
end;

function TRageSettings.Search(const Query: string): TStringList;
var
  I: Integer;
  Q: string;
begin
  Result := TStringList.Create;
  Q := LowerCase(Trim(Query));
  for I := 0 to High(Defs) do
    if (Q = '') or (Pos(Q, LowerCase(Defs[I].Title + ' ' + Defs[I].Hint + ' ' + Defs[I].Key + ' ' + Defs[I].Category)) > 0) then
      Result.Add(Defs[I].Key);
end;

function TRageSettings.ToJson: TJSONObject;
var
  Vals: TJSONObject;
  I: Integer;
  D: TSettingDef;
begin
  Result := TJSONObject.Create;
  Result.Add('format', 'rageengine-settings');
  Result.Add('schema_version', SETTINGS_SCHEMA_VERSION);
  Vals := TJSONObject.Create;
  for I := 0 to High(Defs) do
  begin
    D := Defs[I];
    case D.Kind of
      skBool: Vals.Add(D.Key, GetStr(D.Key) = 'true');
      skInt: Vals.Add(D.Key, GetInt(D.Key));
    else
      Vals.Add(D.Key, GetStr(D.Key));
    end;
  end;
  Result.Add('values', Vals);
end;

{ Legacy layouts:
  v0/v1 (no "values" object): flat keys, mcp_port / mcp_autostart / dashboard style names.
  v1 stored a nested "mcp": {"port":..} object. Both are mapped onto the v2 keys. }
function LegacyKey(const Old: string): string;
begin
  case Old of
    'mcp_port', 'port': Result := 'mcp.port';
    'mcp_autostart', 'autostart': Result := 'mcp.autostart';
    'show_dashboard': Result := 'general.show_dashboard';
    'status_bar': Result := 'appearance.show_status_bar';
    'max_request_kib': Result := 'security.max_request_kib';
    'refresh_ms': Result := 'performance.refresh_ms';
    'audit_entries': Result := 'logging.audit_entries';
  else
    Result := '';
  end;
end;

function JsonScalarToString(D: TJSONData): string;
begin
  case D.JSONType of
    jtBoolean: if D.AsBoolean then Result := 'true' else Result := 'false';
    jtNumber, jtString: Result := D.AsString;
  else
    Result := '';
  end;
end;

function TRageSettings.ApplyJson(Doc: TJSONObject): TLoadReport;
var
  Vals: TJSONObject;
  I: Integer;
  K, Err: string;
  V: TJSONData;
  Legacy: Boolean;
  Mapped: string;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.FromVersion := Doc.Get('schema_version', 0);
  if Result.FromVersion > SETTINGS_SCHEMA_VERSION then
  begin
    Result.Note := 'File is from a newer RageEngine (schema ' + IntToStr(Result.FromVersion) + '); defaults kept';
    Exit;
  end;
  Legacy := not (Doc.Find('values') is TJSONObject);
  if Legacy then Vals := Doc else Vals := Doc.Objects['values'];
  Result.Migrated := Legacy or (Result.FromVersion < SETTINGS_SCHEMA_VERSION);
  for I := 0 to Vals.Count - 1 do
  begin
    K := Vals.Names[I];
    if Legacy and ((K = 'schema_version') or (K = 'format')) then Continue;
    V := Vals.Items[I];
    if Legacy and (V is TJSONObject) then
    begin
      // v1 nested form: {"mcp":{"port":18337,"autostart":true}}
      Mapped := '';
      if K = 'mcp' then
      begin
        if TJSONObject(V).Find('port') <> nil then
          if SetValue('mcp.port', JsonScalarToString(TJSONObject(V).Find('port')), Err) then Inc(Result.Applied) else Inc(Result.Rejected);
        if TJSONObject(V).Find('autostart') <> nil then
          if SetValue('mcp.autostart', JsonScalarToString(TJSONObject(V).Find('autostart')), Err) then Inc(Result.Applied) else Inc(Result.Rejected);
      end
      else
        Inc(Result.Unknown);
      Continue;
    end;
    Mapped := K;
    if Legacy then
    begin
      Mapped := LegacyKey(K);
      if Mapped = '' then begin Inc(Result.Unknown); Continue; end;
    end;
    if SetValue(Mapped, JsonScalarToString(V), Err) then
      Inc(Result.Applied)
    else if Err = 'Unknown setting' then
      Inc(Result.Unknown)
    else
      Inc(Result.Rejected);
  end;
  Result.Loaded := True;
end;

function TRageSettings.LoadFromFile(const APath: string; out Err: string): Boolean;
begin
  // runs while the program starts: a locked or unreadable file must leave the defaults, not stop it
  try
    Result := ReadSettingsFile(APath, Err);
  except
    on E: Exception do
    begin
      Result := False;
      Err := 'Cannot read the settings file: ' + E.Message;
      LastReport.Note := Err;
    end;
  end;
end;

function TRageSettings.ReadSettingsFile(const APath: string; out Err: string): Boolean;
var
  FS: TFileStream;
  Data: TJSONData;
  Doc: TJSONObject;
begin
  Err := '';
  Result := False;
  FillChar(LastReport, SizeOf(LastReport), 0);
  if not FileExists(APath) then
  begin
    Err := 'No settings file; defaults in use';
    LastReport.Note := Err;
    Exit;
  end;
  FS := TFileStream.Create(APath, fmOpenRead or fmShareDenyWrite);
  try
    if FS.Size > 256 * 1024 then
    begin
      Err := 'Settings file is too large';
      Exit;
    end;
    try
      Data := GetJSON(FS);
    except
      on E: Exception do
      begin
        Err := 'Settings file is not valid JSON: ' + E.Message;
        LastReport.Note := Err;
        Exit;
      end;
    end;
  finally
    FS.Free;
  end;
  try
    if not (Data is TJSONObject) then
    begin
      Err := 'Settings file must contain a JSON object';
      Exit;
    end;
    Doc := TJSONObject(Data);
    LastReport := ApplyJson(Doc);
    Result := LastReport.Loaded;
    if not Result then Err := LastReport.Note;
  finally
    Data.Free;
  end;
end;

function TRageSettings.SaveToFile(const APath: string; out Err: string): Boolean;
var
  Doc: TJSONObject;
  Tmp: string;
  SL: TStringList;
begin
  Err := '';
  Result := False;
  if not ForceDirectories(ExtractFileDir(APath)) then
  begin
    Err := 'Cannot create settings folder';
    Exit;
  end;
  Doc := ToJson;
  SL := TStringList.Create;
  try
    SL.Text := Doc.FormatJSON;
    Tmp := APath + '.tmp';
    try
      SL.SaveToFile(Tmp);
    except
      on E: Exception do begin Err := 'Cannot write settings: ' + E.Message; Exit; end;
    end;
    // Replace in one step so a crash never leaves a half-written settings.json
    if not MoveFileExW(PWideChar(UnicodeString(Tmp)), PWideChar(UnicodeString(APath)),
         MOVEFILE_REPLACE_EXISTING or 8 {MOVEFILE_WRITE_THROUGH}) then
    begin
      Err := 'Cannot replace settings file (error ' + IntToStr(GetLastError) + ')';
      SysUtils.DeleteFile(Tmp);
      Exit;
    end;
    Result := True;
  finally
    SL.Free;
    Doc.Free;
  end;
end;

function TRageSettings.Reload(out Err: string): Boolean;
begin
  Result := LoadFromFile(FPath, Err);
end;

function TRageSettings.Save(out Err: string): Boolean;
begin
  Result := SaveToFile(FPath, Err);
end;

initialization
  RegisterDefs;
  AppSettings := TRageSettings.Create(DefaultSettingsPath);
  AppSettings.Reload(InitErr); // a missing or broken file leaves defaults and is described in LastReport.Note

finalization
  FreeAndNil(AppSettings);

end.
