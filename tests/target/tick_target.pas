program tick_target;
{ Small process for the live tests: ten times a second writes GetTickCount64 (which the speedhack
  scales, unlike Sleep) to the file given as first argument. Ends by itself after two minutes. }
{$mode objfpc}{$H+}
{$APPTYPE GUI}
uses
  Windows, SysUtils;
var
  Path: AnsiString;
  I: Integer;

procedure WriteTick;
var
  H: THandle;
  S: AnsiString;
  Written: DWORD;
begin
  S := IntToStr(GetTickCount64);
  H := CreateFileA(PAnsiChar(Path), GENERIC_WRITE, FILE_SHARE_READ, nil, CREATE_ALWAYS, 0, 0);
  if H = INVALID_HANDLE_VALUE then Exit;
  Written := 0;
  WriteFile(H, S[1], Length(S), Written, nil);
  CloseHandle(H);
end;

begin
  Path := ParamStr(1);
  for I := 1 to 1200 do
  begin
    WriteTick;
    Sleep(100);
  end;
end.
