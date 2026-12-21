unit mcpserver;

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, fphttpserver, fpjson, jsonparser,
  jwaWindows, ProcessHandlerUnit, NewKernelHandler, syncobjs;

type
  TMCPServerThread = class(TThread)
  private
    FServer: TFPHTTPServer;
    FPort: Word;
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
    // Server stopped or port unavailable
  end;
end;

procedure TMCPServerThread.HandleRequest(Sender: TObject;
  var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  Body: string;
begin
  AResponse.CustomHeaders.Values['Access-Control-Allow-Origin'] := '*';
  AResponse.CustomHeaders.Values['Access-Control-Allow-Headers'] := 'Content-Type';

  if ARequest.Method = 'OPTIONS' then
  begin
    AResponse.Code := 204;
    AResponse.Content := '';
    Exit;
  end;

  if (ARequest.Method = 'GET') then
  begin
    AResponse.Code := 200;
    AResponse.ContentType := 'application/json';
    AResponse.Content := '{"status":"ok","server":"RageEngine-MCP","port":' + IntToStr(FPort) + '}';
    Exit;
  end;

  if ARequest.Method = 'POST' then
  begin
    Body := ARequest.Content;
    AResponse.Code := 200;
    AResponse.ContentType := 'application/json';
    AResponse.Content := DispatchJsonRpc(Body);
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

  AddTool('get_process_info', 'Get the currently attached process PID and handle status.', TJSONObject.Create, []);

  P := TJSONObject.Create;
  P.Add('filter', TJSONObject.Create(['type', 'string', 'description', 'Optional substring filter for process name']));
  AddTool('list_processes', 'List running Windows processes with PID and executable name.', P, []);

  P := TJSONObject.Create;
  P.Add('pid', TJSONObject.Create(['type', 'integer', 'description', 'Target process ID']));
  AddTool('open_process', 'Attach RageEngine to a target process by PID.', P, ['pid']);

  P := TJSONObject.Create;
  P.Add('address', TJSONObject.Create(['type', 'string', 'description', 'Hexadecimal memory address (e.g. 0x7FF600001000)']));
  P.Add('size', TJSONObject.Create(['type', 'integer', 'description', 'Number of bytes to read (1..4096)']));
  AddTool('read_memory', 'Read raw memory from the currently attached process.', P, ['address', 'size']);

  P := TJSONObject.Create;
  P.Add('address', TJSONObject.Create(['type', 'string', 'description', 'Hexadecimal memory address']));
  P.Add('type', TJSONObject.Create(['type', 'string', 'description', 'Value type: int32, int64, float, double']));
  P.Add('value', TJSONObject.Create(['type', 'string', 'description', 'New value to write']));
  AddTool('write_memory', 'Write a typed value to memory in the currently attached process.', P, ['address', 'type', 'value']);

  P := TJSONObject.Create;
  P.Add('type', TJSONObject.Create(['type', 'string', 'description', 'Value type: int32 or float']));
  P.Add('value', TJSONObject.Create(['type', 'string', 'description', 'Exact value to search for']));
  AddTool('scan_memory', 'Scan committed memory of the attached process for an exact value (returns up to 100 addresses).', P, ['type', 'value']);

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
  Filter, OutStr, AddrStr, ValType, ValStr, HexStr: string;
  TargetPID: DWORD;
  Addr, ScanAddr: PtrUInt;
  ReadSz, BytesRead, BytesWritten: PtrUInt;
  Buf: array of Byte;
  i, Count: Integer;
  I32: Int32;
  I64: Int64;
  F32: Single;
  F64: Double;
  MBI: Windows.TMemoryBasicInformation;
  TargetBytes: array[0..7] of Byte;
  TargetLen: Integer;
begin
  if ToolName = 'get_process_info' then
  begin
    Result := MakeTextResult('{"pid":' + IntToStr(processid) + ',"attached":' + BoolToStr(processhandle <> 0, 'true', 'false') + '}');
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
    Result := MakeTextResult(OutStr);
    Exit;
  end;

  if ToolName = 'open_process' then
  begin
    if (Args = nil) or (Args.Find('pid') = nil) then
      Exit(MakeTextResult('Missing required parameter: pid', True));
    TargetPID := DWORD(Args.Get('pid', 0));
    ProcessHandler.processid := TargetPID;
    ProcessHandler.processhandle := NewKernelHandler.OpenProcess(PROCESS_ALL_ACCESS, False, TargetPID);
    if processhandle <> 0 then
      Result := MakeTextResult('Attached to PID ' + IntToStr(TargetPID))
    else
      Result := MakeTextResult('Failed to attach to PID ' + IntToStr(TargetPID), True);
    Exit;
  end;

  if processhandle = 0 then
    Exit(MakeTextResult('No process attached. Call open_process first.', True));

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
      Result := MakeTextResult(OutStr);
    end
    else
      Result := MakeTextResult('ReadProcessMemory failed at ' + AddrStr, True);
    Exit;
  end;

  if ToolName = 'write_memory' then
  begin
    AddrStr := Args.Get('address', '');
    ValType := LowerCase(Args.Get('type', 'int32'));
    ValStr := Args.Get('value', '');
    if not ParseHexAddr(AddrStr, Addr) then
      Exit(MakeTextResult('Invalid hex address: ' + AddrStr, True));

    TargetLen := 0;
    if ValType = 'int32' then
    begin
      I32 := StrToIntDef(ValStr, 0);
      Move(I32, TargetBytes[0], 4);
      TargetLen := 4;
    end
    else if ValType = 'int64' then
    begin
      I64 := StrToInt64Def(ValStr, 0);
      Move(I64, TargetBytes[0], 8);
      TargetLen := 8;
    end
    else if ValType = 'float' then
    begin
      F32 := StrToFloatDef(ValStr, 0);
      Move(F32, TargetBytes[0], 4);
      TargetLen := 4;
    end
    else if ValType = 'double' then
    begin
      F64 := StrToFloatDef(ValStr, 0);
      Move(F64, TargetBytes[0], 8);
      TargetLen := 8;
    end
    else
      Exit(MakeTextResult('Unsupported type: ' + ValType, True));

    BytesWritten := 0;
    if WriteProcessMemory(processhandle, Pointer(Addr), @TargetBytes[0], TargetLen, BytesWritten) then
      Result := MakeTextResult('Wrote ' + IntToStr(BytesWritten) + ' bytes at 0x' + IntToHex(Addr, 1))
    else
      Result := MakeTextResult('WriteProcessMemory failed at ' + AddrStr, True);
    Exit;
  end;

  if ToolName = 'scan_memory' then
  begin
    ValType := LowerCase(Args.Get('type', 'int32'));
    ValStr := Args.Get('value', '');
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

    OutStr := '';
    Count := 0;
    ScanAddr := 0;
    while (VirtualQueryEx(processhandle, Pointer(ScanAddr), MBI, SizeOf(MBI)) <> 0) and (Count < 100) do
    begin
      if (MBI.State = MEM_COMMIT) and
         ((MBI.Protect and (PAGE_READWRITE or PAGE_WRITECOPY or PAGE_EXECUTE_READWRITE)) <> 0) and
         ((MBI.Protect and (PAGE_GUARD or PAGE_NOACCESS)) = 0) and
         (MBI.RegionSize > 0) and (MBI.RegionSize <= 32 * 1024 * 1024) then
      begin
        SetLength(Buf, MBI.RegionSize);
        BytesRead := 0;
        if ReadProcessMemory(processhandle, MBI.BaseAddress, @Buf[0], MBI.RegionSize, BytesRead) and (BytesRead >= PtrUInt(TargetLen)) then
        begin
          i := 0;
          while (i <= Integer(BytesRead) - TargetLen) and (Count < 100) do
          begin
            if CompareMem(@Buf[i], @TargetBytes[0], TargetLen) then
            begin
              OutStr := OutStr + '0x' + IntToHex(PtrUInt(MBI.BaseAddress) + PtrUInt(i), 1) + LineEnding;
              Inc(Count);
            end;
            Inc(i, TargetLen);
          end;
        end;
      end;
      ScanAddr := PtrUInt(MBI.BaseAddress) + MBI.RegionSize;
      if ScanAddr = 0 then Break;
    end;

    if Count = 0 then
      Result := MakeTextResult('No matches found.')
    else
      Result := MakeTextResult('Found ' + IntToStr(Count) + ' match(es):' + LineEnding + OutStr);
    Exit;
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
