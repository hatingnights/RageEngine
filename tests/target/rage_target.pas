program rage_target;
{ Process with known contents for the live MCP tests, built for 64 and 32 bit. First argument: a
  folder. It writes info.json there once (addresses), state.json ten times a second (current values) and obeys
  command.txt: "hit" takes 7 from health, "heal" restores it, "quit" ends. Ends by itself after ten
  minutes. }
{$mode objfpc}{$H+}
{$APPTYPE GUI}
{$asmmode intel}
uses
  Windows, SysUtils;

type
  PInner = ^TInner;
  TInner = record
    Pad: array[0..3] of QWord;
    Value: LongInt;              // +20
  end;
  POuter = ^TOuter;
  TOuter = record
    Pad: array[0..1] of QWord;
    Inner: PInner;               // +10
  end;
  { three of these are compared by the structure tools }
  PUnit = ^TUnit;
  TUnit = record
    Kind: LongInt;               // +0, the same in all
    Life: LongInt;               // +4, differs
    Speed: Single;               // +8
    Name: array[0..15] of AnsiChar;  // +C
  end;

var
  // static, so that module+offset finds them again
  Health: LongInt = 100;
  Money: Int64 = 9000000123;
  Speed: Single = 3.5;
  Counter: LongInt = 0;
  PlayerName: array[0..31] of AnsiChar = 'RageTargetPlayer'#0;
  Root: POuter = nil;
  Units: array[0..2] of PUnit;
  Folder: string;

{ The only code that writes Counter: what watch_start must find. }
procedure BumpCounter; assembler; nostackframe;
asm
{$ifdef CPU64}
  inc dword ptr [rip + Counter]
{$else}
  inc dword ptr [Counter]
{$endif}
  ret
end;

{ Distinctive bytes for the pattern scans. }
function Signature: LongInt; assembler; nostackframe;
asm
  mov eax, $52414745
  mov eax, $31337BEE
  mov eax, $0DDBA11
  ret
end;

{ Written aside and then moved into place: a test that pauses the process must never find the file
  half written. The move is skipped while the reader has the old one open; the next turn writes again. }
procedure WriteText(const Name, Text: string);
var
  H: THandle;
  S, Part: AnsiString;
  Written: DWORD;
begin
  S := Text;
  Part := AnsiString(Folder + Name + '.part');
  H := CreateFileA(PAnsiChar(Part), GENERIC_WRITE, FILE_SHARE_READ, nil, CREATE_ALWAYS, 0, 0);
  if H = INVALID_HANDLE_VALUE then Exit;
  Written := 0;
  if S <> '' then WriteFile(H, S[1], Length(S), Written, nil);
  CloseHandle(H);
  MoveFileExA(PAnsiChar(Part), PAnsiChar(AnsiString(Folder + Name)), MOVEFILE_REPLACE_EXISTING);
end;

function Hex(P: Pointer): string;
begin
  Result := '"0x' + IntToHex(PtrUInt(P), 1) + '"';
end;

function Rel(P: Pointer): string;
begin
  Result := '"rage_target.exe+' + IntToHex(PtrUInt(P) - GetModuleHandle(nil), 1) + '"';
end;

function Command: string;
var
  H: THandle;
  Buffer: array[0..63] of AnsiChar;
  Got: DWORD;
begin
  Result := '';
  H := CreateFileA(PAnsiChar(AnsiString(Folder + 'command.txt')), GENERIC_READ, FILE_SHARE_READ, nil, OPEN_EXISTING, 0, 0);
  if H = INVALID_HANDLE_VALUE then Exit;
  Got := 0;
  FillChar(Buffer, SizeOf(Buffer), 0);
  ReadFile(H, Buffer, SizeOf(Buffer) - 1, Got, nil);
  CloseHandle(H);
  Result := Trim(string(PAnsiChar(@Buffer[0])));
  if Result <> '' then SysUtils.DeleteFile(Folder + 'command.txt');
end;

var
  I, K: Integer;
  C: string;
begin
  Folder := IncludeTrailingPathDelimiter(ParamStr(1));
  New(Root);
  FillChar(Root^, SizeOf(Root^), 0);
  New(Root^.Inner);
  FillChar(Root^.Inner^, SizeOf(Root^.Inner^), 0);
  Root^.Inner^.Value := 424242;
  for K := 0 to 2 do
  begin
    New(Units[K]);
    FillChar(Units[K]^, SizeOf(TUnit), 0);
    Units[K]^.Kind := 7;
    Units[K]^.Life := 50 + 25 * K;
    Units[K]^.Speed := 1.5;
    StrPCopy(Units[K]^.Name, 'unit' + IntToStr(K));
  end;
  Signature;
  WriteText('info.json', '{"pid":' + IntToStr(GetCurrentProcessId) +
    ',"bits":' + IntToStr(8 * SizeOf(Pointer)) +
    ',"health":' + Rel(@Health) + ',"money":' + Rel(@Money) + ',"speed":' + Rel(@Speed) +
    ',"counter":' + Rel(@Counter) + ',"name":' + Rel(@PlayerName) + ',"root":' + Rel(@Root) +
    ',"value":' + Hex(@Root^.Inner^.Value) + ',"signature":' + Rel(@Signature) +
    ',"writer":' + Rel(@BumpCounter) +
    ',"units":[' + Hex(Units[0]) + ',' + Hex(Units[1]) + ',' + Hex(Units[2]) + ']}');
  for I := 1 to 6000 do
  begin
    BumpCounter;
    C := Command;
    if C = 'hit' then Dec(Health, 7)
    else if C = 'heal' then Health := 100
    else if C = 'quit' then Break;
    WriteText('state.json', '{"health":' + IntToStr(Health) + ',"money":' + IntToStr(Money) +
      ',"counter":' + IntToStr(Counter) + ',"value":' + IntToStr(Root^.Inner^.Value) +
      ',"name":"' + string(PAnsiChar(@PlayerName[0])) + '"}');
    Sleep(100);
  end;
end.
