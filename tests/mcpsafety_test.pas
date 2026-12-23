program mcpsafety_test;
{ Validators for what an MCP client sends: text that Cheat Engine would evaluate as Lua must be
  refused, ordinary addresses, values, scripts and tables must pass. }
{$mode objfpc}{$H+}
uses
  Classes, SysUtils, mcpsafety;

var
  Fails: Integer = 0;

procedure Check(C: Boolean; const N: string);
begin
  if C then WriteLn('ok   ', N) else begin WriteLn('FAIL ', N); Inc(Fails); end;
end;

const
  GoodAddresses: array[0..13] of string = ('401000', '0x7FF612340000', 'game.exe+1A2B', 'GAME.EXE',
    '[game.exe+10]', '[[game.exe+10]+8]+20', '"my game.exe"+10', '[ "client-1.dll" + 4 ] - 8',
    'kernel32.Sleep+3', 'kernel32!CreateFileA', 'std::vector<int,std::allocator<int> >::size',
    '(dword)[rax_holder]+4', 'THREADSTACK0-00000100', 'playerBase');
  BadAddresses: array[0..15] of string = ('os.execute''calc''', 'os.execute"calc"', 'os.execute "calc"',
    'os.execute(1)', '[os.exit()]', '$os.exit', 'game.exe+$10', '"print(1).dll"', 'load{}', 'a;b',
    'x=1', '[10', '10]', 'f`x`', 'a'#10'b', '(readInteger)');
  BadScripts: array[0..9] of string = ('{$lua}'#10'print(1)'#10'{$asm}', '{$LUACODE x=rax}',
    'luacall(print(1))', 'define(q,LUACALL(os.exit()))', 'include(x.cea)', 'loadbinary(mem,c:\a.bin)',
    'loadlibrary(evil.dll)', 'mov eax,$os', 'usemono()', 'lua/*c*/call(x)');
  GoodScripts: array[0..3] of string = (
    '[ENABLE]'#10'alloc(mem,1000)'#10'mem:'#10'mov eax,$10'#10'jmp return'#10'[DISABLE]'#10'dealloc(mem)',
    '{ comment with a "quote" }'#10'aobscanmodule(INJECT,"game.exe",89 43 08)'#10'db ''text'',0',
    '{$strict}'#10'{$try}'#10'nop'#10'{$except}'#10'{$asm}', 'registersymbol(x) // it''s fine');

var
  I, Version: Integer;
  Why, Dir, FileName: string;
  Off: Int64;
  V: QWord;
  D: Double;
  B, M: TBytes;

procedure WriteTable(const Body: string);
var
  L: TStringList;
begin
  L := TStringList.Create;
  try
    L.Text := '<?xml version="1.0" encoding="utf-8"?><CheatTable CheatEngineTableVersion="46">' + Body + '</CheatTable>';
    L.SaveToFile(FileName);
  finally
    L.Free;
  end;
end;

function Reasons(const Body: string): string;
begin
  WriteTable(Body);
  Result := TableReasons(FileName, Version);
end;

const
  Entry = '<CheatEntries><CheatEntry><ID>0</ID><Description>"hp (current)"</Description>' +
    '<VariableType>4 Bytes</VariableType><Address>"game.exe"+10</Address><Offsets><Offset>18</Offset>' +
    '<Offset>-8</Offset></Offsets></CheatEntry></CheatEntries>';
  BadTables: array[0..6] of string = (
    '<LuaScript>os.exit()</LuaScript>',
    '<Forms><UDF1 Class="TCEForm"/></Forms>',
    '<CheatEntries><CheatEntry><Address>os.execute''x''</Address></CheatEntry></CheatEntries>',
    '<CheatEntries><CheatEntry><Offsets><Offset>os.exit()</Offset></Offsets></CheatEntry></CheatEntries>',
    '<CheatEntries><CheatEntry><Hotkeys><Hotkey><ActivateSound>]]) os.exit() --</ActivateSound></Hotkey></Hotkeys></CheatEntry></CheatEntries>',
    '<UserdefinedSymbols><SymbolEntry><Name>a</Name><Address>$luaThing</Address></SymbolEntry></UserdefinedSymbols>',
    '<Files><File Name="x"/></Files>');

begin
  for I := 0 to High(GoodAddresses) do
    Check(CheckAddressExpression(GoodAddresses[I], Why), 'address accepted: ' + GoodAddresses[I] + ' ' + Why);
  for I := 0 to High(BadAddresses) do
    Check(not CheckAddressExpression(BadAddresses[I], Why), 'address refused: ' + CleanText(BadAddresses[I], 80));
  Check(not CheckAddressExpression(StringOfChar('a', 600), Why), 'oversized address refused');

  Check(CheckSymbolName('player.hp_1') and not CheckSymbolName('1a') and not CheckSymbolName('a b')
    and not CheckSymbolName('a''b'), 'symbol names');
  Check(TryParseOffset('10', Off) and (Off = 16), 'offset 10 is hex');
  Check(TryParseOffset('-0x8', Off) and (Off = -8), 'negative offset');
  Check(not TryParseOffset('x+1', Off) and not TryParseOffset('100000000', Off), 'bad offsets');

  Check(TryParseInteger(vkI32, '-1', V) and (V = $FFFFFFFF), 'i32 -1');
  Check(TryParseInteger(vkU8, '255', V) and not TryParseInteger(vkU8, '256', V), 'u8 range');
  Check(TryParseInteger(vkI8, '-128', V) and not TryParseInteger(vkI8, '-129', V)
    and not TryParseInteger(vkI8, '128', V) and TryParseInteger(vkI8, '0xFF', V), 'i8 range and hex bit pattern');
  Check(TryParseInteger(vkU64, '18446744073709551615', V) and (V = High(QWord))
    and not TryParseInteger(vkU64, '18446744073709551616', V), 'u64 limit');
  Check(TryParseInteger(vkI64, '-9223372036854775808', V), 'i64 minimum');
  Check(not TryParseInteger(vkI32, 'os.exit()', V) and not TryParseInteger(vkI32, '1+1', V)
    and not TryParseInteger(vkI32, '1.5', V) and not TryParseInteger(vkU32, '-1', V), 'non-integers refused');
  Check(TryParseFloat('-1.5e3', D) and (D = -1500), 'float with exponent');
  Check(not TryParseFloat('nan', D) and not TryParseFloat('1,5', D) and not TryParseFloat('math.pi', D)
    and not TryParseFloat('e5', D) and not TryParseFloat('1e', D) and not TryParseFloat('', D), 'non-floats refused');

  Check(TryParseByteList('48 8B ?? 05', True, B, M) and (Length(B) = 4) and (M[2] = 0) and (B[3] = 5), 'pattern');
  Check(TryParseByteList('488B05', False, B, M) and (Length(B) = 3), 'bytes without spaces');
  Check(not TryParseByteList('48 ??', False, B, M) and not TryParseByteList('4 8', False, B, M)
    and not TryParseByteList('zz', True, B, M) and not TryParseByteList('', True, B, M), 'bad byte lists');

  for I := 0 to High(BadScripts) do
    Check(ScriptReasons(BadScripts[I]) <> '', 'script needs "script": ' + CleanText(BadScripts[I], 40));
  for I := 0 to High(GoodScripts) do
    Check(ScriptReasons(GoodScripts[I]) = '', 'script accepted ' + IntToStr(I) + ' ' + ScriptReasons(GoodScripts[I]));
  Check(CheckScriptWaits('createthreadandwait(x,5000)', Why) and not CheckScriptWaits('createthreadandwait(x)', Why)
    and not CheckScriptWaits('CreateThreadAndWait(x,0)', Why)
    and not CheckScriptWaits('createthreadandwait(a,100)'#10'createthreadandwait(b)', Why), 'thread waits need a limit');

  Dir := GetTempDir + 'mcpsafety-' + IntToStr(GetProcessID) + PathDelim;
  ForceDirectories(Dir);
  FileName := Dir + 't.CT';
  Check((Reasons(Entry + '<LuaScript/>') = '') and (Version = 46), 'plain table accepted');
  for I := 0 to High(BadTables) do
    Check(Reasons(Entry + BadTables[I]) <> '', 'table needs "script" ' + IntToStr(I));
  WriteTable('');
  FileName := Dir + 'u.CT';
  with TStringList.Create do
  begin
    Text := '<NotATable/>';
    SaveToFile(FileName);
    Free;
  end;
  try
    TableReasons(FileName, Version);
    Check(False, 'other XML refused');
  except
    Check(True, 'other XML refused');
  end;
  DeleteFile(Dir + 't.CT');
  DeleteFile(Dir + 'u.CT');
  RemoveDir(Dir);

  Check(CleanText('a'#13#10'b', 10) = 'a  b', 'control characters removed');
  Check(Length(CleanText('aaaè', 4)) = 3, 'UTF-8 not cut in half');

  if Fails > 0 then Halt(1);
  WriteLn('ALL PASS');
end.
