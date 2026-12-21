unit mcpserver;

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, fphttpserver, fpjson, jsonparser,
  jwaWindows, ProcessHandlerUnit, NewKernelHandler, LuaHandler,
  lauxlib, lua, syncobjs;

type
  TScanEntry = record
    Address: PtrUInt;
    LastInt32: Int32;
    LastFloat: Single;
  end;

  TMCPServerThread = class(TThread)
  private
    FServer: TFPHTTPServer;
    FPort: Word;
    FScanResults: array of TScanEntry;
    FLuaCode: string;
    FLuaOutput: string;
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

function StartMCPServer(APort: Word = 18337): Boolean;
procedure StopMCPServer;
function IsMCPServerRunning: Boolean;
function GetMCPConfigJson(APort: Word = 18337): string;

implementation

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
  Result := MCPThread <> nil;
end;

function GetMCPConfigJson(APort: Word): string;
begin
  Result :=
    '{' + LineEnding +
    '  "mcpServers": {' + LineEnding +
    '    "rage-engine": {' + LineEnding +
    '      "url": "http://127.0.0.1:' + IntToStr(APort) + '/mcp"' + LineEnding +
    '    }' + LineEnding +
    '  }' + LineEnding +
    '}';
end;

{ TMCPServerThread }

constructor TMCPServerThread.Create(APort: Word);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FPort := APort;
  FServer := TFPHTTPServer.Create(nil);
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
  AResponse.CustomHeaders.Values['Access-Control-Allow-Origin'] := '*';
  AResponse.CustomHeaders.Values['Access-Control-Allow-Headers'] := 'Content-Type';

  if ARequest.Method = 'OPTIONS' then
  begin
    AResponse.Code := 204;
    AResponse.Content := '';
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
    AResponse.Content := DispatchJsonRpc(ARequest.Content);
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
  Tools: TJSONArray;

  procedure AddTool(const AName, ADesc: string; Props: TJSONObject; Req: array of string);
  var
    T, Schema: TJSONObject;
    ReqArr: TJSONArray;
    i: Integer;
  begin
    T := TJSONObject.Create;
    T.Add('name', AName);
    T.Add('description', ADesc);
    Schema := TJSONObject.Create;
    Schema.Add('type', 'object');
    Schema.Add('properties', Props);
    if Length(Req) > 0 then
    begin
      ReqArr := TJSONArray.Create;
      for i := 0 to High(Req) do
        ReqArr.Add(Req[i]);
      Schema.Add('required', ReqArr);
    end;
    T.Add('inputSchema', Schema);
    Tools.Add(T);
  end;

var
  P: TJSONObject;
begin
  Result := TJSONObject.Create;
  Tools := TJSONArray.Create;

  AddTool('get_process_info', 'Get the currently attached process PID, handle status, and scan count.', TJSONObject.Create, []);

  P := TJSONObject.Create;
  P.Add('filter', TJSONObject.Create(['type', 'string', 'description', 'Optional substring filter for process name']));
  AddTool('list_processes', 'List running Windows processes with PID and executable name.', P, []);

  AddTool('list_modules', 'List loaded DLLs/modules (base address, size, name) of the currently attached process.', TJSONObject.Create, []);

  P := TJSONObject.Create;
  P.Add('pid', TJSONObject.Create(['type', 'integer', 'description', 'Target process ID']));
  AddTool('open_process', 'Attach RageEngine to a target process by PID.', P, ['pid']);

  P := TJSONObject.Create;
  P.Add('address', TJSONObject.Create(['type', 'string', 'description', 'Hexadecimal memory address (e.g. 0x7FF600001000)']));
  P.Add('size', TJSONObject.Create(['type', 'integer', 'description', 'Number of bytes to read (1..4096)']));
  AddTool('read_memory', 'Read raw bytes, int32, int64, float, double, and ASCII from the attached process.', P, ['address', 'size']);

  P := TJSONObject.Create;
  P.Add('address', TJSONObject.Create(['type', 'string', 'description', 'Hexadecimal memory address']));
  P.Add('type', TJSONObject.Create(['type', 'string', 'description', 'Value type: int32, int64, float, double, bytes, string']));
  P.Add('value', TJSONObject.Create(['type', 'string', 'description', 'New value (or space-separated hex bytes for bytes type)']));
  AddTool('write_memory', 'Write typed data or raw hex bytes to memory in the attached process.', P, ['address', 'type', 'value']);

  P := TJSONObject.Create;
  P.Add('mode', TJSONObject.Create(['type', 'string', 'description', 'Scan mode: first, next, changed, unchanged, increased, decreased, reset']));
  P.Add('type', TJSONObject.Create(['type', 'string', 'description', 'Value type: int32 or float']));
  P.Add('value', TJSONObject.Create(['type', 'string', 'description', 'Exact value (required for first/next)']));
  AddTool('scan_memory', 'Perform First Scan or Next Scan on the attached process memory.', P, ['mode']);

  P := TJSONObject.Create;
  P.Add('pattern', TJSONObject.Create(['type', 'string', 'description', 'Hex pattern with ?? wildcards (e.g. "48 8B 05 ?? ?? ?? ??")']));
  AddTool('aob_scan', 'Scan executable/committed memory for an Array of Bytes (AoB) pattern with wildcards.', P, ['pattern']);

  P := TJSONObject.Create;
  P.Add('code', TJSONObject.Create(['type', 'string', 'description', 'Lua code to execute inside RageEngine (supports autoAssemble, disassemble, getAddress, etc.)']));
  AddTool('run_lua', 'Execute Lua script in RageEngine main thread (full access to Auto-Assembler, Disassembler, AddressList, PointerScan).', P, ['code']);

  Result.Add('tools', Tools);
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
  RpcMethod, ToolName: string;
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
    ParamsObj := nil;
    if ReqObj.Find('params') is TJSONObject then
      ParamsObj := TJSONObject(ReqObj.Find('params'));

    if RpcMethod = 'initialize' then
    begin
      ResObj := TJSONObject.Create;
      ResObj.Add('protocolVersion', '2024-11-05');
      ServerInfo := TJSONObject.Create;
      ServerInfo.Add('name', 'RageEngine-MCP');
      ServerInfo.Add('version', '1.0.0');
      ResObj.Add('serverInfo', ServerInfo);
      Caps := TJSONObject.Create;
      Caps.Add('tools', TJSONObject.Create);
      ResObj.Add('capabilities', Caps);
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
        if ParamsObj.Find('arguments') is TJSONObject then
          RespObj.Add('result', CallTool(ToolName, TJSONObject(ParamsObj.Find('arguments'))))
        else
          RespObj.Add('result', CallTool(ToolName, nil));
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
