program pointerscan_test;
{ The pointer scanner on this process: a static variable leads through two heap blocks to a value,
  and the path it finds must lead there again. }
{$mode objfpc}{$H+}
uses
  Windows, SysUtils, jwatlhelp32, mcppointerscan;

var
  Fails: Integer = 0;

procedure Check(C: Boolean; const N: string);
begin
  if C then WriteLn('ok   ', N) else begin WriteLn('FAIL ', N); Inc(Fails); end;
end;

type
  PInner = ^TInner;
  TInner = record
    Pad: array[0..3] of QWord;
    Value: QWord;            // +20
  end;
  POuter = ^TOuter;
  TOuter = record
    Pad: array[0..1] of QWord;
    Inner: PInner;           // +10
  end;

var
  Root: POuter;              // static

function Modules: TPSModules;
var
  Snap: THandle;
  E: MODULEENTRY32W;
  N: Integer;
begin
  Result := nil;
  N := 0;
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPMODULE, GetCurrentProcessId);
  E.dwSize := SizeOf(E);
  if Module32FirstW(Snap, E) then
    repeat
      SetLength(Result, N + 1);
      Result[N].Name := UTF8Encode(UnicodeString(PWideChar(@E.szModule[0])));
      Result[N].Base := PtrUInt(E.modBaseAddr);
      Result[N].Size := E.modBaseSize;
      Inc(N);
    until not Module32NextW(Snap, E);
  CloseHandle(Snap);
end;

var
  S: TPointerScanner;
  H: THandle;
  List: TPSModules;
  I: Integer;
  Target, A: QWord;
  Exe, Wanted: string;
  Hit: Boolean;
begin
  New(Root);
  FillChar(Root^, SizeOf(Root^), 0);
  New(Root^.Inner);
  FillChar(Root^.Inner^, SizeOf(Root^.Inner^), 0);
  Root^.Inner^.Value := 12345;
  Target := PtrUInt(@Root^.Inner^.Value);
  List := Modules;
  Exe := ExtractFileName(ParamStr(0));
  Wanted := Exe + '+' + IntToHex(PtrUInt(@Root) - GetModuleHandle(nil), 1);
  H := OpenProcess(PROCESS_VM_READ or PROCESS_QUERY_INFORMATION, False, GetCurrentProcessId);
  S := TPointerScanner.Create(H, SizeOf(Pointer), Target, 3, $100, 2000, List, Exe);
  try
    S.Start;
    S.WaitFor;
    Check(S.ErrorText = '', 'scan finished ' + S.ErrorText);
    Check(S.PointerCount > 100, 'pointers indexed (' + IntToStr(S.PointerCount) + ')');
    Hit := False;
    for I := 0 to High(S.Paths) do
      if PathExpression(S.Paths[I]) = '[[' + Wanted + ']+10]+20' then Hit := True;
    Check(Hit, 'finds [[' + Wanted + ']+10]+20 among ' + IntToStr(Length(S.Paths)) + ' paths');
    for I := 0 to High(S.Paths) do
    begin
      if not FollowPath(GetCurrentProcess, SizeOf(Pointer), List, S.Paths[I], A) or (A <> Target) then
      begin
        Check(False, 'path leads to the target: ' + PathExpression(S.Paths[I]));
        Break;
      end;
    end;
    Check(Length(S.Paths) > 0, 'every path followed leads to the target');
  finally
    S.Free;
  end;
  if Fails > 0 then Halt(1);
  WriteLn('ALL PASS');
end.
