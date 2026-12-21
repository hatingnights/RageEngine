unit mcpserver;

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, fphttpserver, fpjson, jsonparser,
  jwaWindows, ProcessHandlerUnit, NewKernelHandler, LuaHandler,
  lauxlib, lua, syncobjs, mcpcore, peanalyzer, rageversion;

type
  TLocalHTTPServer = class(TFPHTTPServer)
  public
    property Address;
  end;

  TScanEntry = record
    Address: PtrUInt;
    LastInt32: Int32;
    LastFloat: Single;
  end;

  TMCPServerThread = class(TThread)
  private
    FServer: TLocalHTTPServer;
    FPort: Word;
    FToken: string;
    FScanResults: array of TScanEntry;
    FLuaCode: string;
    FLuaOutput: string;
    FClient: string;
    procedure ExecLuaSync;
    procedure HandleRequest(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    function DispatchJsonRpc(const ReqJson: string): string;
    function ToolListJson: TJSONObject;
    function CallTool(const ToolName: string; Args: TJSONObject): TJSONObject;
  protected
    procedure Execute; override;
  public
    constructor Create(APort: Word = 18337);
    destructor Destroy; override;
    procedure StopServer;
    property Port: Word read FPort;
  end;

var
  MCPThread: TMCPServerThread = nil;
  MCPMaxRequestBytes: Integer = 1024 * 1024;

function StartMCPServer(APort: Word = 18337): Boolean;
procedure StopMCPServer;
function IsMCPServerRunning: Boolean;
function GetMCPConfigJson(APort: Word = 18337): string;
function GetMCPPort: Word;
procedure SetMCPWriteWorkspace(Enabled: Boolean);
procedure SetMCPAnalyze(Enabled: Boolean);
procedure RevokeMCPPermissions;

implementation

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
    Result := Result + IntToHex(Bytes[I], 2);
end;
function StartMCPServer(APort: Word): Boolean;
begin
  if MCPThread <> nil then Exit(True);
  try
    MCPThread := TMCPServerThread.Create(APort);
    Result := True;
  except
    MCPThread := nil;
    Result := False;
  end;
end;

procedure StopMCPServer;
begin
  if MCPThread <> nil then
  begin
    MCPThread.StopServer;
    MCPThread.WaitFor;
    FreeAndNil(MCPThread);
  end;
end;

function IsMCPServerRunning: Boolean;
begin
  Result := (MCPThread <> nil) and not MCPThread.Finished;
end;

function GetMCPConfigJson(APort: Word): string;
begin
  if MCPThread = nil then Exit('{}');
  Result := '{"mcpServers":{"rage-engine":{"url":"http://127.0.0.1:' +
    IntToStr(APort) + '/mcp","headers":{"Authorization":"Bearer ' +
    MCPThread.FToken + '"}}}}';
end;

{ TMCPServerThread }

constructor TMCPServerThread.Create(APort: Word);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FPort := APort;
  FToken := NewLocalToken;
  FClient := 'unknown';
  Core.NewSession;
  FServer := TLocalHTTPServer.Create(nil);
  FServer.Address := '127.0.0.1';
  FServer.Port := FPort;
  FServer.Threaded := True;
  FServer.OnRequest := @HandleRequest;
  Start;
end;

destructor TMCPServerThread.Destroy;
begin
  StopServer;
  FreeAndNil(FServer);
  inherited Destroy;
end;

procedure TMCPServerThread.StopServer;
begin
  if FServer <> nil then
    FServer.Active := False;
end;

procedure TMCPServerThread.Execute;
begin
  try
    FServer.Active := True;
  except
  end;
end;

procedure TMCPServerThread.ExecLuaSync;
var
  L: Plua_State;
  Err: Integer;
begin
  L := LuaVM;
  if L = nil then
  begin
    FLuaOutput := 'LuaVM is not initialized.';
    Exit;
  end;
  Err := luaL_loadstring(L, PChar(FLuaCode));
  if Err = 0 then
    Err := lua_pcall(L, 0, 1, 0);
  if Err <> 0 then
  begin
    FLuaOutput := 'Lua error: ' + string(lua_tostring(L, -1));
    lua_pop(L, 1);
  end
  else
  begin
    if lua_gettop(L) > 0 then
    begin
      FLuaOutput := string(lua_tostring(L, -1));
      lua_pop(L, 1);
    end
    else
      FLuaOutput := 'OK';
  end;
end;

procedure TMCPServerThread.HandleRequest(Sender: TObject;
  var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
begin
  AResponse.ContentType := 'application/json';
  if ARequest.URI <> '/mcp' then
  begin
    AResponse.Code := 404;
    AResponse.Content := '{"error":"Endpoint not found"}';
    Exit;
  end;
  if ARequest.CustomHeaders.Values['Origin'] <> '' then
  begin
    AResponse.Code := 403;
    AResponse.Content := '{"error":"Browser origins are not allowed"}';
    Exit;
  end;
  if ARequest.Authorization <> 'Bearer ' + FToken then
  begin
    AResponse.Code := 401;
    AResponse.Content := '{"error":"Authentication required"}';
    Exit;
  end;
  if ARequest.Method = 'GET' then
  begin
    AResponse.Code := 200;
    AResponse.ContentType := 'application/json';
    AResponse.Content := '{"status":"ok","server":"RageEngine-MCP","port":' + IntToStr(FPort) + '}';
    Exit;
  end;

  if ARequest.Method = 'POST' then
  begin
    AResponse.Code := 200;
    AResponse.ContentType := 'application/json';
    if Length(ARequest.Content) > MCPMaxRequestBytes then
    begin
      AResponse.Code := 413;
      AResponse.Content := '{"error":"Request too large"}';
      Exit;
    end;
    AResponse.Content := DispatchJsonRpc(ARequest.Content);
    if AResponse.Content = '' then AResponse.Code := 202;
    Exit;
  end;

  AResponse.Code := 405;
  AResponse.Content := '{"error":"Method not allowed"}';
end;

function MakeTextResult(const TextVal: string; IsError: Boolean = False): TJSONObject;
var
  Arr: TJSONArray;
  Item: TJSONObject;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  Item := TJSONObject.Create;
  Item.Add('type', 'text');
  Item.Add('text', TextVal);
  Arr.Add(Item);
  Result.Add('content', Arr);
  if IsError then
    Result.Add('isError', True);
end;

function TMCPServerThread.ToolListJson: TJSONObject;
var
  I: Integer;
  M: TMCPToolMeta;
  T: TJSONObject;
  Tools: TJSONArray;
begin
  Result := TJSONObject.Create;
  Tools := TJSONArray.Create;
  for I := 0 to ToolCount - 1 do
  begin
    M := ToolMetaAt(I);
    if not Core.Allowed(M.Permission) then Continue; // availability in current mode
    T := TJSONObject.Create;
    T.Add('name', M.Name);
    T.Add('description', M.Description + ' [' + M.Category + ', needs ' + PermissionName(M.Permission) + ']');
    T.Add('inputSchema', GetJSON(M.InputSchema));
    Tools.Add(T);
  end;
  Result.Add('tools', Tools);
end;

function GetMCPPort: Word;
begin
  if MCPThread <> nil then Result := MCPThread.Port else Result := 0;
end;

procedure SetMCPWriteWorkspace(Enabled: Boolean);
begin
  if Enabled then Core.SetPermissions(Core.GetPermissions + [mpWriteWorkspace])
  else Core.SetPermissions(Core.GetPermissions - [mpWriteWorkspace]);
end;

procedure SetMCPAnalyze(Enabled: Boolean);
begin
  if Enabled then Core.SetPermissions(Core.GetPermissions + [mpAnalyze])
  else Core.SetPermissions(Core.GetPermissions - [mpAnalyze]);
end;

procedure RevokeMCPPermissions;
begin
  Core.RevokeAll;
end;

function ValidateArgs(const M: TMCPToolMeta; Args: TJSONObject; out Err: string): Boolean;
var
  Schema: TJSONObject;
  Props: TJSONObject;
  Req, EnumArr: TJSONArray;
  I, J: Integer;
  K, Ty: string;
  P: TJSONObject;
  V: TJSONData;
  EnumOk: Boolean;
begin
  Result := False;
  Err := '';
  Schema := TJSONObject(GetJSON(M.InputSchema));
  try
    Props := Schema.Objects['properties'];
    if Schema.Find('required') is TJSONArray then
    begin
      Req := Schema.Arrays['required'];
      for I := 0 to Req.Count - 1 do
        if (Args = nil) or (Args.Find(Req.Strings[I]) = nil) then
        begin
          Err := 'Missing required parameter: ' + Req.Strings[I];
          Exit;
        end;
    end;
    if Args = nil then Exit(True);
    for I := 0 to Args.Count - 1 do
    begin
      K := Args.Names[I];
      if not (Props.Find(K) is TJSONObject) then
      begin
        Err := 'Unknown parameter: ' + K;
        Exit;
      end;
      P := Props.Objects[K];
      V := Args.Items[I];
      Ty := P.Get('type', '');
      if Ty = 'string' then
      begin
        if V.JSONType <> jtString then begin Err := K + ' must be a string'; Exit; end;
        if Length(V.AsString) > P.Get('maxLength', MaxInt) then begin Err := K + ' is too long'; Exit; end;
        if P.Find('enum') is TJSONArray then
        begin
          EnumArr := P.Arrays['enum'];
          EnumOk := False;
          for J := 0 to EnumArr.Count - 1 do
            if EnumArr.Strings[J] = V.AsString then EnumOk := True;
          if not EnumOk then begin Err := K + ' has an unsupported value'; Exit; end;
        end;
      end
      else if Ty = 'integer' then
      begin
        if not ((V.JSONType = jtNumber) and (TJSONNumber(V).NumberType in [ntInteger, ntInt64])) then
        begin Err := K + ' must be an integer'; Exit; end;
        if V.AsInt64 < P.Get('minimum', Int64(Low(Int64))) then begin Err := K + ' is below the minimum'; Exit; end;
        if V.AsInt64 > P.Get('maximum', Int64(High(Int64))) then begin Err := K + ' is above the maximum'; Exit; end;
      end;
    end;
    Result := True;
  finally
    Schema.Free;
  end;
end;

function ArgInt(Args: TJSONObject; const Key: string; Def: Integer): Integer;
begin
  if (Args <> nil) and (Args.Find(Key) <> nil) then Result := Args.Get(Key, Def) else Result := Def;
end;

function ArgStr(Args: TJSONObject; const Key, Def: string): string;
begin
  if (Args <> nil) and (Args.Find(Key) <> nil) then Result := Args.Get(Key, Def) else Result := Def;
end;

function PermsToJson(P: TMCPPermissions): TJSONArray;
var
  X: TMCPPermission;
begin
  Result := TJSONArray.Create;
  for X := Low(TMCPPermission) to High(TMCPPermission) do
    if X in P then Result.Add(PermissionName(X));
end;

{ Executes one registry tool. Returns structured data; Failed/Summary describe the outcome. }
function ExecuteCoreTool(const Name, Client: string; Args: TJSONObject;
  out Failed: Boolean; out Summary: string): TJSONObject;
var
  Err, PathArg: string;
  B: TBytes;
  Id, A, Bn, I: Integer;
  Cmp, Meta: TJSONObject;
  Arr: TJSONArray;
  Doc: TJSONObject;
  R: TPEAnalysisResult;
  Sz: Int64;
  Sr: TSearchRec;
begin
  Failed := False;
  Summary := 'ok';
  Result := TJSONObject.Create;

  if Name = 'get_engine_info' then
  begin
    Result.Add('name', 'RageEngine');
    Result.Add('version', RAGE_VERSION);
    Result.Add('api_version', MCP_API_VERSION);
    Result.Add('snapshot_format_version', SNAPSHOT_FORMAT_VERSION);
    Result.Add('compiler', 'FPC ' + {$I %FPCVERSION%});
    Result.Add('arch', 'x86_64');
    Result.Add('transport', 'http://127.0.0.1 (streamable POST, no SSE)');
  end
  else if Name = 'get_engine_status' then
  begin
    Result.Add('running', IsMCPServerRunning);
    Result.Add('port', GetMCPPort);
    Result.Add('uptime_seconds', Core.Uptime);
    Result.Add('calls_logged', Core.AuditCount);
    Result.Add('permissions', PermsToJson(Core.GetPermissions));
  end
  else if Name = 'get_capabilities' then
  begin
    Arr := TJSONArray.Create;
    for I := 0 to ToolCount - 1 do
    begin
      Meta := TJSONObject.Create;
      Meta.Add('name', ToolMetaAt(I).Name);
      Meta.Add('category', ToolMetaAt(I).Category);
      Meta.Add('permission', PermissionName(ToolMetaAt(I).Permission));
      Meta.Add('timeout_ms', ToolMetaAt(I).TimeoutMs);
      Meta.Add('version', ToolMetaAt(I).Version);
      Meta.Add('doc', ToolMetaAt(I).Doc);
      Meta.Add('available', Core.Allowed(ToolMetaAt(I).Permission));
      Arr.Add(Meta);
    end;
    Result.Add('tools', Arr);
    Result.Add('process_access', 'disabled (no authorization model in this build)');
  end
  else if Name = 'get_diagnostics' then
  begin
    Result.Add('permissions', PermsToJson(Core.GetPermissions));
    Result.Add('max_request_bytes', MCPMaxRequestBytes);
    Result.Add('max_buffer_bytes', MAX_BUFFER_BYTES);
    Result.Add('audit_entries', Core.AuditCount);
    Result.Add('bookmarks', Core.BookmarkCount);
    Result.Add('snapshots', Core.SnapshotCount);
    Result.Add('binding', '127.0.0.1');
  end
  else if Name = 'get_session_info' then
  begin
    Result.Add('session', Core.Session);
    Result.Add('uptime_seconds', Core.Uptime);
    Result.Add('client', Client);
    Result.Add('permissions', PermsToJson(Core.GetPermissions));
  end
  else if Name = 'get_tool_history' then
  begin
    Arr := Core.AuditPage(ArgInt(Args, 'offset', 0), ArgInt(Args, 'limit', 20), ArgStr(Args, 'filter', ''));
    Result.Add('items', Arr);
    Result.Add('total_logged', Core.AuditCount);
  end
  else if Name = 'analyze_pe_file' then
  begin
    PathArg := ArgStr(Args, 'path', '');
    if (Pos('..', PathArg) > 0) or (Pos('\\', PathArg) = 1) or (Pos('//', PathArg) = 1) then
    begin
      Failed := True; Summary := 'Path rejected';
      Result.Add('error', 'Relative traversal and UNC paths are not accepted');
      Exit;
    end;
    if not FileExists(PathArg) then
    begin
      Failed := True; Summary := 'File not found';
      Result.Add('error', 'File not found');
      Exit;
    end;
    Sz := 0;
    if SysUtils.FindFirst(PathArg, faAnyFile, Sr) = 0 then begin Sz := Sr.Size; SysUtils.FindClose(Sr); end;
    if Sz > 512 * 1024 * 1024 then
    begin
      Failed := True; Summary := 'File too large';
      Result.Add('error', 'File exceeds 512 MiB');
      Exit;
    end;
    R := AnalyzePEFile(PathArg);
    Result.Free;
    Result := PEAnalysisToJSON(R);
    Failed := not R.Valid;
    if Failed then Summary := R.ErrorMsg else Summary := R.Architecture;
  end
  else if Name = 'inspect_buffer' then
  begin
    if not HexToBytes(ArgStr(Args, 'hex', ''), B, Err) then
    begin
      Failed := True; Summary := Err;
      Result.Add('error', Err);
      Exit;
    end;
    Result.Free;
    Result := InspectBuffer(B, ArgStr(Args, 'endianness', 'little'));
    Summary := IntToStr(Length(B)) + ' bytes';
  end
  else if Name = 'add_bookmark' then
  begin
    Id := Core.AddBookmark(ArgStr(Args, 'name', ''), ArgStr(Args, 'address', ''),
      ArgStr(Args, 'note', ''), 'ai:' + Client, pvUnverified, Err);
    if Id = 0 then
    begin
      Failed := True; Summary := Err;
      Result.Add('error', Err);
    end
    else
    begin
      Result.Add('id', Id);
      Result.Add('provenance', 'unverified');
      Summary := 'bookmark ' + IntToStr(Id);
    end;
  end
  else if Name = 'list_bookmarks' then
  begin
    Result.Free;
    Result := Core.BookmarksJson(ArgInt(Args, 'offset', 0), ArgInt(Args, 'limit', 20));
  end
  else if Name = 'save_snapshot' then
  begin
    if not HexToBytes(ArgStr(Args, 'hex', ''), B, Err) then
    begin
      Failed := True; Summary := Err;
      Result.Add('error', Err);
      Exit;
    end;
    Id := Core.AddSnapshot(ArgStr(Args, 'name', ''), ArgStr(Args, 'note', ''), B, Err);
    if Id = 0 then
    begin
      Failed := True; Summary := Err;
      Result.Add('error', Err);
    end
    else
    begin
      Result.Add('id', Id);
      Result.Add('sha1', SHA1Hex(B));
      Summary := 'snapshot ' + IntToStr(Id);
    end;
  end
  else if Name = 'list_snapshots' then
  begin
    Result.Free;
    Result := Core.SnapshotsJson;
  end
  else if Name = 'get_snapshot_metadata' then
  begin
    Meta := Core.SnapshotMeta(ArgInt(Args, 'id', 0));
    if Meta = nil then
    begin
      Failed := True; Summary := 'Snapshot not found';
      Result.Add('error', Summary);
    end
    else
    begin
      Result.Free;
      Result := Meta;
    end;
  end
  else if Name = 'compare_snapshots' then
  begin
    A := ArgInt(Args, 'a', 0);
    Bn := ArgInt(Args, 'b', 0);
    Cmp := Core.CompareSnapshots(A, Bn, ArgInt(Args, 'max_runs', 50));
    if Cmp = nil then
    begin
      Failed := True; Summary := 'Snapshot not found';
      Result.Add('error', Summary);
    end
    else
    begin
      Result.Free;
      Result := Cmp;
      Summary := IntToStr(Cmp.Get('changed_bytes', 0)) + ' bytes differ';
    end;
  end
  else if Name = 'export_analysis' then
  begin
    Doc := Result;
    Doc.Add('format', 'rageengine-analysis');
    Doc.Add('format_version', 1);
    Doc.Add('session', Core.Session);
    Doc.Add('bookmarks', Core.BookmarksJson(0, 100));
    Doc.Add('snapshots', Core.SnapshotsJson);
    Doc.Add('note', 'AI-originated entries carry provenance "unverified" until a human confirms them.');
  end
  else
  begin
    Failed := True; Summary := 'Unknown tool';
    Result.Add('error', 'Unknown tool: ' + Name);
  end;
end;

function WrapToolResult(Data: TJSONObject; Failed: Boolean): TJSONObject;
var
  Arr: TJSONArray;
  Item: TJSONObject;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  Item := TJSONObject.Create;
  Item.Add('type', 'text');
  Item.Add('text', Data.AsJSON);
  Arr.Add(Item);
  Result.Add('content', Arr);
  Result.Add('structuredContent', Data);
  if Failed then Result.Add('isError', True);
end;

function ParseHexAddr(const S: string; out Addr: PtrUInt): Boolean;
var
  Clean: string;
begin
  Clean := Trim(S);
  if (Length(Clean) >= 2) and ((Copy(Clean, 1, 2) = '0x') or (Copy(Clean, 1, 2) = '0X')) then
    Clean := '$' + Copy(Clean, 3, Length(Clean) - 2)
  else if (Length(Clean) > 0) and (Clean[1] <> '$') then
    Clean := '$' + Clean;
  Result := TryStrToQWord(Clean, QWord(Addr));
end;

function TMCPServerThread.CallTool(const ToolName: string; Args: TJSONObject): TJSONObject;
var
  Snap: THandle;
  PE: TProcessEntry32;
  ME: TModuleEntry32;
  Filter, OutStr, AddrStr, ValType, ValStr, HexStr, ModeStr, PatStr, Token: string;
  TargetPID: DWORD;
  Addr, ScanAddr: PtrUInt;
  ReadSz, BytesRead, BytesWritten: PtrUInt;
  Buf: array of Byte;
  PatBytes: array of Byte;
  PatMask: array of Boolean;
  NextRes: array of TScanEntry;
  i, j, k, Count, NextCount: Integer;
  I32: Int32;
  I64: Int64;
  F32: Single;
  F64: Double;
  MBI: Windows.TMemoryBasicInformation;
  TargetBytes: array[0..7] of Byte;
  TargetLen: Integer;
  Match: Boolean;
begin
  if ToolName = 'get_process_info' then
  begin
    Result := MakeTextResult('{"pid":' + IntToStr(processid) +
      ',"attached":' + BoolToStr(processhandle <> 0, 'true', 'false') +
      ',"scanResults":' + IntToStr(Length(FScanResults)) + '}');
    Exit;
  end;

  if ToolName = 'list_processes' then
  begin
    Filter := '';
    if (Args <> nil) and (Args.Find('filter') <> nil) then
      Filter := LowerCase(Args.Get('filter', ''));
    OutStr := '';
    Snap := CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if Snap <> INVALID_HANDLE_VALUE then
    begin
      PE.dwSize := SizeOf(PE);
      if Process32First(Snap, PE) then
      repeat
        if (Filter = '') or (Pos(Filter, LowerCase(string(PE.szExeFile))) > 0) then
          OutStr := OutStr + IntToStr(PE.th32ProcessID) + ': ' + string(PE.szExeFile) + LineEnding;
      until not Process32Next(Snap, PE);
      CloseHandle(Snap);
    end;
    Exit(MakeTextResult(OutStr));
  end;

  if ToolName = 'open_process' then
  begin
    if (Args = nil) or (Args.Find('pid') = nil) then
      Exit(MakeTextResult('Missing required parameter: pid', True));
    TargetPID := DWORD(Args.Get('pid', 0));
    ProcessHandler.processid := TargetPID;
    ProcessHandler.processhandle := NewKernelHandler.OpenProcess(PROCESS_ALL_ACCESS, False, TargetPID);
    SetLength(FScanResults, 0);
    if processhandle <> 0 then
      Exit(MakeTextResult('Attached to PID ' + IntToStr(TargetPID)))
    else
      Exit(MakeTextResult('Failed to attach to PID ' + IntToStr(TargetPID), True));
  end;

  if ToolName = 'run_lua' then
  begin
    if (Args = nil) or (Args.Find('code') = nil) then
      Exit(MakeTextResult('Missing required parameter: code', True));
    FLuaCode := Args.Get('code', '');
    FLuaOutput := '';
    Synchronize(@ExecLuaSync);
    Exit(MakeTextResult(FLuaOutput));
  end;

  if processhandle = 0 then
    Exit(MakeTextResult('No process attached. Call open_process first.', True));

  if ToolName = 'list_modules' then
  begin
    OutStr := '';
    Snap := CreateToolhelp32Snapshot(TH32CS_SNAPMODULE or TH32CS_SNAPMODULE32, processid);
    if Snap = INVALID_HANDLE_VALUE then
      Exit(MakeTextResult('Failed to enumerate modules.', True));
    ME.dwSize := SizeOf(ME);
    if Module32First(Snap, ME) then
    repeat
      OutStr := OutStr + '0x' + IntToHex(PtrUInt(ME.modBaseAddr), 1) + ' (' +
        IntToStr(ME.modBaseSize div 1024) + ' KB) ' + string(ME.szModule) + LineEnding;
    until not Module32Next(Snap, ME);
    CloseHandle(Snap);
    Exit(MakeTextResult(OutStr));
  end;

  if ToolName = 'read_memory' then
  begin
    AddrStr := Args.Get('address', '');
    ReadSz := Args.Get('size', 16);
    if (ReadSz < 1) or (ReadSz > 4096) then ReadSz := 64;
    if not ParseHexAddr(AddrStr, Addr) then
      Exit(MakeTextResult('Invalid hex address: ' + AddrStr, True));

    SetLength(Buf, ReadSz);
    BytesRead := 0;
    if ReadProcessMemory(processhandle, Pointer(Addr), @Buf[0], ReadSz, BytesRead) then
    begin
      HexStr := '';
      for i := 0 to Integer(BytesRead) - 1 do
        HexStr := HexStr + IntToHex(Buf[i], 2) + ' ';
      OutStr := 'Address: 0x' + IntToHex(Addr, 1) + LineEnding + 'Bytes (' + IntToStr(BytesRead) + '): ' + Trim(HexStr);
      if BytesRead >= 4 then
      begin
        Move(Buf[0], I32, 4);
        Move(Buf[0], F32, 4);
        OutStr := OutStr + LineEnding + 'int32: ' + IntToStr(I32) + ' | float: ' + FloatToStr(F32);
      end;
      if BytesRead >= 8 then
      begin
        Move(Buf[0], I64, 8);
        Move(Buf[0], F64, 8);
        OutStr := OutStr + LineEnding + 'int64: ' + IntToStr(I64) + ' | double: ' + FloatToStr(F64);
      end;
      Exit(MakeTextResult(OutStr));
    end
    else
      Exit(MakeTextResult('ReadProcessMemory failed at ' + AddrStr, True));
  end;

  if ToolName = 'write_memory' then
  begin
    AddrStr := Args.Get('address', '');
    ValType := LowerCase(Args.Get('type', 'int32'));
    ValStr := Args.Get('value', '');
    if not ParseHexAddr(AddrStr, Addr) then
      Exit(MakeTextResult('Invalid hex address: ' + AddrStr, True));

    if ValType = 'bytes' then
    begin
      ValStr := Trim(ValStr);
      SetLength(Buf, 0);
      i := 1;
      while i <= Length(ValStr) do
      begin
        while (i <= Length(ValStr)) and (ValStr[i] = ' ') do Inc(i);
        Token := '';
        while (i <= Length(ValStr)) and (ValStr[i] <> ' ') do
        begin
          Token := Token + ValStr[i];
          Inc(i);
        end;
        if Token <> '' then
        begin
          SetLength(Buf, Length(Buf) + 1);
          Buf[High(Buf)] := Byte(StrToIntDef('$' + Token, 0));
        end;
      end;
      if Length(Buf) = 0 then Exit(MakeTextResult('No bytes provided.', True));
      BytesWritten := 0;
      if WriteProcessMemory(processhandle, Pointer(Addr), @Buf[0], Length(Buf), BytesWritten) then
        Exit(MakeTextResult('Wrote ' + IntToStr(BytesWritten) + ' bytes at 0x' + IntToHex(Addr, 1)))
      else
        Exit(MakeTextResult('WriteProcessMemory failed at ' + AddrStr, True));
    end
    else if ValType = 'string' then
    begin
      if Length(ValStr) = 0 then Exit(MakeTextResult('Empty string.', True));
      BytesWritten := 0;
      if WriteProcessMemory(processhandle, Pointer(Addr), PChar(ValStr), Length(ValStr) + 1, BytesWritten) then
        Exit(MakeTextResult('Wrote ' + IntToStr(BytesWritten) + ' bytes at 0x' + IntToHex(Addr, 1)))
      else
        Exit(MakeTextResult('WriteProcessMemory failed at ' + AddrStr, True));
    end;

    TargetLen := 0;
    if ValType = 'int32' then begin I32 := StrToIntDef(ValStr, 0); Move(I32, TargetBytes[0], 4); TargetLen := 4; end
    else if ValType = 'int64' then begin I64 := StrToInt64Def(ValStr, 0); Move(I64, TargetBytes[0], 8); TargetLen := 8; end
    else if ValType = 'float' then begin F32 := StrToFloatDef(ValStr, 0); Move(F32, TargetBytes[0], 4); TargetLen := 4; end
    else if ValType = 'double' then begin F64 := StrToFloatDef(ValStr, 0); Move(F64, TargetBytes[0], 8); TargetLen := 8; end
    else Exit(MakeTextResult('Unsupported type: ' + ValType, True));

    BytesWritten := 0;
    if WriteProcessMemory(processhandle, Pointer(Addr), @TargetBytes[0], TargetLen, BytesWritten) then
      Exit(MakeTextResult('Wrote ' + IntToStr(BytesWritten) + ' bytes at 0x' + IntToHex(Addr, 1)))
    else
      Exit(MakeTextResult('WriteProcessMemory failed at ' + AddrStr, True));
  end;

  if ToolName = 'aob_scan' then
  begin
    PatStr := Trim(Args.Get('pattern', ''));
    SetLength(PatBytes, 0);
    SetLength(PatMask, 0);
    i := 1;
    while i <= Length(PatStr) do
    begin
      while (i <= Length(PatStr)) and (PatStr[i] = ' ') do Inc(i);
      Token := '';
      while (i <= Length(PatStr)) and (PatStr[i] <> ' ') do
      begin
        Token := Token + PatStr[i];
        Inc(i);
      end;
      if Token <> '' then
      begin
        SetLength(PatBytes, Length(PatBytes) + 1);
        SetLength(PatMask, Length(PatMask) + 1);
        if (Token = '?') or (Token = '??') then
        begin
          PatBytes[High(PatBytes)] := 0;
          PatMask[High(PatMask)] := False;
        end
        else
        begin
          PatBytes[High(PatBytes)] := Byte(StrToIntDef('$' + Token, 0));
          PatMask[High(PatMask)] := True;
        end;
      end;
    end;
    if Length(PatBytes) = 0 then Exit(MakeTextResult('Empty AoB pattern.', True));

    OutStr := '';
    Count := 0;
    ScanAddr := 0;
    while (VirtualQueryEx(processhandle, Pointer(ScanAddr), MBI, SizeOf(MBI)) <> 0) and (Count < 50) do
    begin
      if (MBI.State = MEM_COMMIT) and
         ((MBI.Protect and (PAGE_GUARD or PAGE_NOACCESS)) = 0) and
         (MBI.RegionSize > 0) and (MBI.RegionSize <= 32 * 1024 * 1024) then
      begin
        SetLength(Buf, MBI.RegionSize);
        BytesRead := 0;
        if ReadProcessMemory(processhandle, MBI.BaseAddress, @Buf[0], MBI.RegionSize, BytesRead) and
           (BytesRead >= PtrUInt(Length(PatBytes))) then
        begin
          for j := 0 to Integer(BytesRead) - Length(PatBytes) do
          begin
            Match := True;
            for k := 0 to High(PatBytes) do
            begin
              if PatMask[k] and (Buf[j + k] <> PatBytes[k]) then
              begin
                Match := False;
                Break;
              end;
            end;
            if Match then
            begin
              OutStr := OutStr + '0x' + IntToHex(PtrUInt(MBI.BaseAddress) + PtrUInt(j), 1) + LineEnding;
              Inc(Count);
              if Count >= 50 then Break;
            end;
          end;
        end;
      end;
      ScanAddr := PtrUInt(MBI.BaseAddress) + MBI.RegionSize;
      if ScanAddr = 0 then Break;
    end;

    if Count = 0 then Exit(MakeTextResult('No AoB matches found.'));
    Exit(MakeTextResult('Found ' + IntToStr(Count) + ' AoB match(es):' + LineEnding + OutStr));
  end;

  if ToolName = 'scan_memory' then
  begin
    ModeStr := LowerCase(Args.Get('mode', 'first'));
    ValType := LowerCase(Args.Get('type', 'int32'));
    ValStr := Args.Get('value', '');

    if ModeStr = 'reset' then
    begin
      SetLength(FScanResults, 0);
      Exit(MakeTextResult('Scan results cleared.'));
    end;

    if ValType = 'float' then
    begin
      F32 := StrToFloatDef(ValStr, 0);
      Move(F32, TargetBytes[0], 4);
      TargetLen := 4;
    end
    else
    begin
      I32 := StrToIntDef(ValStr, 0);
      Move(I32, TargetBytes[0], 4);
      TargetLen := 4;
    end;

    if ModeStr = 'first' then
    begin
      SetLength(FScanResults, 0);
      ScanAddr := 0;
      Count := 0;
      while (VirtualQueryEx(processhandle, Pointer(ScanAddr), MBI, SizeOf(MBI)) <> 0) and (Count < 50000) do
      begin
        if (MBI.State = MEM_COMMIT) and
           ((MBI.Protect and (PAGE_READWRITE or PAGE_WRITECOPY or PAGE_EXECUTE_READWRITE)) <> 0) and
           ((MBI.Protect and (PAGE_GUARD or PAGE_NOACCESS)) = 0) and
           (MBI.RegionSize > 0) and (MBI.RegionSize <= 32 * 1024 * 1024) then
        begin
          SetLength(Buf, MBI.RegionSize);
          BytesRead := 0;
          if ReadProcessMemory(processhandle, MBI.BaseAddress, @Buf[0], MBI.RegionSize, BytesRead) and (BytesRead >= 4) then
          begin
            i := 0;
            while (i <= Integer(BytesRead) - 4) and (Count < 50000) do
            begin
              if CompareMem(@Buf[i], @TargetBytes[0], 4) then
              begin
                SetLength(FScanResults, Count + 1);
                FScanResults[Count].Address := PtrUInt(MBI.BaseAddress) + PtrUInt(i);
                Move(Buf[i], FScanResults[Count].LastInt32, 4);
                Move(Buf[i], FScanResults[Count].LastFloat, 4);
                Inc(Count);
              end;
              Inc(i, 4);
            end;
          end;
        end;
        ScanAddr := PtrUInt(MBI.BaseAddress) + MBI.RegionSize;
        if ScanAddr = 0 then Break;
      end;
    end
    else
    begin
      if Length(FScanResults) = 0 then
        Exit(MakeTextResult('No active scan results. Run mode="first" first.', True));
      SetLength(NextRes, 0);
      NextCount := 0;
      for i := 0 to High(FScanResults) do
      begin
        BytesRead := 0;
        if ReadProcessMemory(processhandle, Pointer(FScanResults[i].Address), @Buf[0], 4, BytesRead) and (BytesRead = 4) then
        begin
          Move(Buf[0], I32, 4);
          Move(Buf[0], F32, 4);
          Match := False;
          if ModeStr = 'next' then Match := CompareMem(@Buf[0], @TargetBytes[0], 4)
          else if ModeStr = 'changed' then Match := (I32 <> FScanResults[i].LastInt32)
          else if ModeStr = 'unchanged' then Match := (I32 = FScanResults[i].LastInt32)
          else if ModeStr = 'increased' then
          begin
            if ValType = 'float' then Match := (F32 > FScanResults[i].LastFloat)
            else Match := (I32 > FScanResults[i].LastInt32);
          end
          else if ModeStr = 'decreased' then
          begin
            if ValType = 'float' then Match := (F32 < FScanResults[i].LastFloat)
            else Match := (I32 < FScanResults[i].LastInt32);
          end;
          if Match then
          begin
            SetLength(NextRes, NextCount + 1);
            NextRes[NextCount].Address := FScanResults[i].Address;
            NextRes[NextCount].LastInt32 := I32;
            NextRes[NextCount].LastFloat := F32;
            Inc(NextCount);
          end;
        end;
      end;
      FScanResults := NextRes;
    end;

    OutStr := 'Matches: ' + IntToStr(Length(FScanResults)) + LineEnding;
    Count := Length(FScanResults);
    if Count > 50 then Count := 50;
    for i := 0 to Count - 1 do
      OutStr := OutStr + '0x' + IntToHex(FScanResults[i].Address, 1) + LineEnding;
    Exit(MakeTextResult(OutStr));
  end;

  Result := MakeTextResult('Unknown tool: ' + ToolName, True);
end;

function TMCPServerThread.DispatchJsonRpc(const ReqJson: string): string;
var
  Data: TJSONData;
  ReqObj, RespObj, ParamsObj, ResObj, ServerInfo, Caps: TJSONObject;
  IdData: TJSONData;
  RpcMethod, ToolName, ClientVer, ArgErr, Summ: string;
  CallArgs, Data2: TJSONObject;
  Meta: TMCPToolMeta;
  Seq, T0: Int64;
  Dur: Integer;
  Failed: Boolean;
begin
  RespObj := TJSONObject.Create;
  RespObj.Add('jsonrpc', '2.0');
  try
    Data := GetJSON(ReqJson);
    if not (Data is TJSONObject) then
    begin
      Data.Free;
      RespObj.Add('id', TJSONNull.Create);
      RespObj.Add('error', TJSONObject.Create(['code', -32600, 'message', 'Invalid Request']));
      Result := RespObj.AsJSON;
      RespObj.Free;
      Exit;
    end;

    ReqObj := TJSONObject(Data);
    IdData := ReqObj.Find('id');
    if IdData <> nil then
      RespObj.Add('id', IdData.Clone)
    else
      RespObj.Add('id', TJSONNull.Create);

    RpcMethod := ReqObj.Get('method', '');
    if (ReqObj.Get('jsonrpc', '') = '2.0') and (RpcMethod <> '') and (IdData = nil) then
    begin
      ReqObj.Free;
      RespObj.Free;
      Exit('');
    end;
    ParamsObj := nil;
    if ReqObj.Find('params') is TJSONObject then
      ParamsObj := TJSONObject(ReqObj.Find('params'));

    if (ReqObj.Get('jsonrpc', '') <> '2.0') or (RpcMethod = '') then
      RespObj.Add('error', TJSONObject.Create(['code', -32600, 'message', 'Invalid Request']))
    else if RpcMethod = 'ping' then
      RespObj.Add('result', TJSONObject.Create)
    else if RpcMethod = 'initialize' then
    begin
      ResObj := TJSONObject.Create;
      ClientVer := '';
      if ParamsObj <> nil then
      begin
        ClientVer := ParamsObj.Get('protocolVersion', '');
        if ParamsObj.Find('clientInfo') is TJSONObject then
          FClient := Copy(RedactSecrets(TJSONObject(ParamsObj.Find('clientInfo')).Get('name', 'unknown')), 1, 48);
      end;
      if (ClientVer <> '2024-11-05') and (ClientVer <> '2025-03-26') and (ClientVer <> '2025-06-18') then
        ClientVer := '2025-06-18';
      ResObj.Add('protocolVersion', ClientVer);
      ServerInfo := TJSONObject.Create;
      ServerInfo.Add('name', 'RageEngine-MCP');
      ServerInfo.Add('version', RAGE_VERSION);
      ResObj.Add('serverInfo', ServerInfo);
      Caps := TJSONObject.Create;
      Caps.Add('tools', TJSONObject.Create);
      ResObj.Add('capabilities', Caps);
      Core.Log(FClient, 'initialize', 'ok', 'protocol ' + ClientVer, 0);
      RespObj.Add('result', ResObj);
    end
    else if RpcMethod = 'notifications/initialized' then
    begin
      RespObj.Add('result', TJSONObject.Create);
    end
    else if RpcMethod = 'tools/list' then
    begin
      RespObj.Add('result', ToolListJson);
    end
    else if RpcMethod = 'tools/call' then
    begin
      if ParamsObj = nil then
        RespObj.Add('error', TJSONObject.Create(['code', -32602, 'message', 'Missing params']))
      else
      begin
        ToolName := ParamsObj.Get('name', '');
        CallArgs := nil;
        if ParamsObj.Find('arguments') is TJSONObject then
          CallArgs := TJSONObject(ParamsObj.Find('arguments'));
        T0 := GetTickCount64;
        if not FindToolMeta(ToolName, Meta) then
        begin
          Core.Log(FClient, Copy(ToolName, 1, 48), 'error', 'unknown tool', 0);
          RespObj.Add('error', TJSONObject.Create(['code', -32602, 'message', 'Unknown tool']));
        end
        else if not Core.Allowed(Meta.Permission) then
        begin
          Core.Log(FClient, ToolName, 'denied', 'needs ' + PermissionName(Meta.Permission), 0);
          Data2 := TJSONObject.Create;
          Data2.Add('error', 'Permission "' + PermissionName(Meta.Permission) +
            '" is not granted. Enable it in the MCP Manager.');
          RespObj.Add('result', WrapToolResult(Data2, True));
        end
        else if not ValidateArgs(Meta, CallArgs, ArgErr) then
        begin
          Core.Log(FClient, ToolName, 'error', ArgErr, 0);
          RespObj.Add('error', TJSONObject.Create(['code', -32602, 'message', ArgErr]));
        end
        else
        begin
          Seq := Core.BeginCall(FClient, ToolName);
          try
            Data2 := ExecuteCoreTool(ToolName, FClient, CallArgs, Failed, Summ);
          except
            on E: Exception do
            begin
              Failed := True; Summ := E.ClassName;
              Data2 := TJSONObject.Create;
              Data2.Add('error', 'Internal error');
            end;
          end;
          Dur := Integer(GetTickCount64 - T0);
          if Dur > Meta.TimeoutMs then Summ := Summ + ' (exceeded ' + IntToStr(Meta.TimeoutMs) + ' ms budget)';
          if Failed then Core.EndCall(Seq, 'error', Summ, Dur) else Core.EndCall(Seq, 'ok', Summ, Dur);
          RespObj.Add('result', WrapToolResult(Data2, Failed));
        end;
      end;
    end
    else
    begin
      RespObj.Add('error', TJSONObject.Create(['code', -32601, 'message', 'Method not found: ' + RpcMethod]));
    end;

    ReqObj.Free;
  except
    on E: Exception do
    begin
      RespObj.Add('error', TJSONObject.Create(['code', -32603, 'message', E.Message]));
    end;
  end;

  Result := RespObj.AsJSON;
  RespObj.Free;
end;

end.
