unit first;

{$mode objfpc}{$H+}

interface

{$ifdef windows}
uses
  betterDLLSearchPath, Classes, SysUtils;
{$endif}

implementation

{$ifdef windows}
uses windows, registry, Win32Int;


procedure setDPIAware;   //won't work in windows 10 anymore
type
  PROCESS_DPI_AWARENESS=(PROCESS_DPI_UNAWARE=0, PROCESS_SYSTEM_DPI_AWARE=1, PROCESS_PER_MONITOR_DPI_AWARE=2);

var
  SetProcessDpiAwareness:function(value: PROCESS_DPI_AWARENESS):HRESULT; stdcall;
  SetProcessDPIAware:function: BOOL; stdcall;
  l: HModule;
begin
 // OutputDebugString('setDPIAware');
  l:=LoadLibrary('Shcore.dll');
  if l<>0 then
  begin
    farproc(SetProcessDpiAwareness):=GetProcAddress(l,'SetProcessDpiAwareness');

    if assigned(SetProcessDpiAwareness) then
    begin
     // OutputDebugString('p1');
      SetProcessDpiAwareness(PROCESS_SYSTEM_DPI_AWARE);
      exit;
    end;
  end;


  //still here, probably win8.0 or 7
  l:=LoadLibrary('user32.dll');
  if l<>0 then
  begin
   // OutputDebugString('p2');
    farproc(SetProcessDPIAware):=GetProcAddress(l,'SetProcessDPIAware');
    if assigned(SetProcessDPIAware) then
      SetProcessDPIAware;
  end;

  OutputDebugString('p3');
end;

procedure setDPIUnaware;
//the manifest already declares the process DPI aware and that can not be undone, but windows created
//by this thread from now on can still be unaware (Windows 10 1607 and later)
var
  SetThreadDpiAwarenessContext: function(context: THandle): THandle; stdcall;
begin
  farproc(SetThreadDpiAwarenessContext):=GetProcAddress(GetModuleHandle('user32.dll'),'SetThreadDpiAwarenessContext');
  if assigned(SetThreadDpiAwarenessContext) then
    SetThreadDpiAwarenessContext(THandle(-1)); //DPI_AWARENESS_CONTEXT_UNAWARE
end;

var
  i: integer;
  //istrainer: boolean;
  r: TRegistry;
  hassetdpiaware: boolean;
initialization
  //todo, check registry if not a trainer

  //istrainer:=false;
  hassetdpiaware:=false;

  for i:=1 to Paramcount do
  begin
    if ParamStr(i)='DPIAWARE' then
    begin
      setDPIAware;
      hassetdpiaware:=true;
    end;

    //if pos('.CETRAINER', uppercase(ParamStr(i)))>0 then
    //  istrainer:=true;
  end;

  if not hassetdpiaware then
  begin
    //check the registry (the same key the settings dialog writes, see strCheatEngine in MainUnit2)
    r := TRegistry.Create;
    r.RootKey := HKEY_CURRENT_USER;

    if r.OpenKeyReadOnly('\Software\'+{$ifdef altname}'Runtime Modifier'{$else}'RageEngine'{$endif}) and
       r.ValueExists('DPI Aware') and (r.ReadBool('DPI Aware')=false) then
      setDPIUnaware
    else
      setDPIAware; //default config is enabled

    r.free;
    r:=nil;
  end;
{$endif}




end.

