unit ragescriptgate;

{ Several Cheat Engine paths evaluate plain text as Lua: unknown symbols (autorun\luasymbols.lua),
  "$name" in addresses, Auto Assembler directives. That is what a person at the keyboard expects,
  but not what an AI client without the "script" level may do. While RageNoScript is above zero the
  current thread refuses those paths. The MCP tools raise it around engine calls. }

{$mode objfpc}{$H+}

interface

threadvar
  RageNoScript: Integer;

{ Raises when scripting is blocked on this thread; What names the refused construct. }
procedure RageCheckScript(const What: string);

implementation

uses
  SysUtils;

procedure RageCheckScript(const What: string);
begin
  if RageNoScript > 0 then
    raise Exception.Create(What + ' needs the "script" access level');
end;

end.
