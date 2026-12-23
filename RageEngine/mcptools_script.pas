unit mcptools_script;

{ Lua for AI clients. It can do everything Cheat Engine can, on the whole PC: it needs the "script"
  level, which the person switches on separately. It runs on the main thread with a time limit; the
  limit stops Lua code, not a single engine call that blocks. }

{$mode objfpc}{$H+}

interface

procedure RegisterScriptTools;

implementation

uses
  Windows, Classes, SysUtils, fpjson,
  mcpcore, mcpsafety, mcpaccess, mcpengine, ragescriptgate,
  lua, lauxlib, LuaHandler;

const
  DEFAULT_TIMEOUT = 10;
  MAX_TIMEOUT = 45;
  MAX_OUTPUT = 20000;
  MAX_VALUES = 32;

type
  TLuaWork = class(TTargetWork)
    Code: string;
    Seconds: Integer;
    procedure Execute; override;
  end;

var
  Deadline: QWord = 0;
  Expired: Boolean = False;

{ No managed types here: lua_error unwinds through this frame. }
procedure TimeoutHook(L: Plua_State; ar: Plua_Debug); cdecl;
begin
  if GetTickCount64 < Deadline then Exit;
  Expired := True;
  // from now on every instruction fails, so that a pcall loop cannot go on
  lua_sethook(L, @TimeoutHook, LUA_MASKCOUNT, 1);
  lua_pushstring(L, 'the time limit of this execution was reached');
  lua.lua_error(L);
end;

function ValueText_(L: Plua_State; Index: Integer): string;
begin
  case lua_type(L, Index) of
    LUA_TNIL: Result := 'nil';
    LUA_TBOOLEAN: if lua_toboolean(L, Index) then Result := 'true' else Result := 'false';
    LUA_TNUMBER, LUA_TSTRING: Result := Lua_ToString(L, Index);
  else
    Result := lua_typename(L, lua_type(L, Index));
  end;
  if Length(Result) > 4000 then Result := Copy(Result, 1, 4000) + '...';
end;

procedure TLuaWork.Execute;
var
  L: Plua_State;
  Printed: TStringList;
  Previous: TStrings;
  Base, Status, I, Gate: Integer;
  Values: TJSONArray;
  Text: string;
  Started: QWord;
begin
  L := LuaVM;
  if L = nil then raise EToolError.CreateTool('engine_error', 'Lua is not available');
  if Deadline <> 0 then raise EToolError.CreateTool('conflict', 'A script is already running');
  Base := lua_gettop(L);
  Printed := TStringList.Create;
  Previous := lua_oldprintoutput;
  Gate := RageNoScript;
  Values := TJSONArray.Create;
  try
    lua_setPrintOutput(Printed);
    RageNoScript := 0;
    Started := GetTickCount64;
    Status := luaL_loadstring(L, PChar(Code));
    if Status = 0 then
    begin
      Expired := False;
      Deadline := Started + QWord(Seconds) * 1000;
      lua_sethook(L, @TimeoutHook, LUA_MASKCOUNT, 100000);
      try
        Status := lua.lua_pcall(L, 0, LUA_MULTRET, 0);
      finally
        lua_sethook(L, nil, 0, 0);
        Deadline := 0;
      end;
    end;
    Output := TJSONObject.Create(['ok', Status = 0]);
    if Status = 0 then
    begin
      for I := Base + 1 to lua_gettop(L) do
      begin
        if Values.Count >= MAX_VALUES then Break;
        Values.Add(ValueText_(L, I));
      end;
      Output.Add('returns', Values);
      Values := nil;
      Ctx.Summary := 'script ran';
    end
    else
    begin
      Text := ValueText_(L, -1);
      if Expired then Output.Add('timed_out', True);
      Output.Add('error', Text);
      Ctx.Summary := 'script failed: ' + CleanText(Text, 100);
    end;
    Text := Printed.Text;
    if Length(Text) > MAX_OUTPUT then
    begin
      SetLength(Text, MAX_OUTPUT);
      Output.Add('output_truncated', True);
    end;
    if Text <> '' then Output.Add('output', Text);
    Output.Add('duration_ms', Int64(GetTickCount64 - Started));
  finally
    lua_settop(L, Base);
    RageNoScript := Gate;
    lua_setPrintOutput(Previous);
    Printed.Free;
    Values.Free;
  end;
end;

function DoExecuteLua(Ctx: TMCPCallContext): TJSONObject;
var
  W: TLuaWork;
begin
  if (Ctx.Str('code') <> '') and (Ctx.Str('code')[1] = #27) then
    raise EToolError.CreateTool('invalid_argument', 'Only Lua source text is accepted');
  W := TLuaWork.Create(Ctx, mtScript);
  W.Code := Ctx.Str('code');
  W.Seconds := Ctx.Int('timeout_s', DEFAULT_TIMEOUT);
  Result := Perform(W, 20000);
end;

procedure RegisterScriptTools;
begin
  RegisterTool('execute_lua', 'Run Lua', 'script', mtScript, [tfDestructive, tfOpenWorld],
    'Runs Cheat Engine Lua and returns printed output and return values. It can do anything on this ' +
    'PC, not only in the granted process. {tier}Prefer the specific tools; look names up with ' +
    'lua_api_search. Time limit 10 s, at most 45.',
    Schema('"code":{"type":"string","minLength":1,"maxLength":65536},' +
      '"timeout_s":{"type":"integer","minimum":1,"maximum":45}', 'code'), @DoExecuteLua);
end;

end.
