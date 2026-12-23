unit mcpsafety;

{ Validation of the text an MCP client sends before it reaches the engine. Cheat Engine evaluates
  plain text as Lua in several places (see ragescriptgate), and some of that text is stored and
  evaluated again later from the GUI, outside any gate. So the rule here is an allow list: an
  address expression must have no syntax that could call a function, a number must be a number,
  and a table is inspected before it is loaded. FCL only, testable standalone. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

const
  MAX_ADDRESS_LENGTH = 512;
  MAX_SCRIPT_LENGTH = 65536;

type
  TValueKind = (vkI8, vkU8, vkI16, vkU16, vkI32, vkU32, vkI64, vkU64, vkF32, vkF64,
    vkUtf8, vkUtf16, vkBytes);

const
  ValueKindNames: array[TValueKind] of string = ('i8', 'u8', 'i16', 'u16', 'i32', 'u32', 'i64',
    'u64', 'f32', 'f64', 'string_utf8', 'string_utf16', 'bytes');
  NUMERIC_KINDS = [vkI8..vkF64];
  INTEGER_KINDS = [vkI8..vkU64];
  SIGNED_KINDS = [vkI8, vkI16, vkI32, vkI64];

function TryValueKind(const Name: string; out K: TValueKind): Boolean;
function ValueKindSize(K: TValueKind): Integer;   // 0 for strings and bytes

{ An address expression: hex, module+offset, symbol, [pointer]+offset, "module name"+offset,
  (dword) casts. No '$', no quotes other than around a plain module name, no parentheses other than
  casts. }
function CheckAddressExpression(const S: string; out Why: string): Boolean;
function CheckSymbolName(const S: string): Boolean;
{ A signed hex pointer offset such as "10", "-8" or "0x1C". }
function TryParseOffset(const S: string; out Value: Int64): Boolean;

{ Integer literal (decimal or 0x hex) within the range of the kind. Hex is taken as the bit
  pattern, so 0xFF is valid for i8. }
function TryParseInteger(K: TValueKind; const S: string; out Value: QWord): Boolean;
function TryParseFloat(const S: string; out Value: Double): Boolean;   // '.' as separator
{ "48 8B ?? 05": pairs of hex digits, '?' wildcards allowed when AllowWildcards. }
function TryParseByteList(const S: string; AllowWildcards: Boolean; out Bytes: TBytes;
  out Mask: TBytes): Boolean;

{ The reasons why an Auto Assembler script needs the "script" level (Lua, files, DLL loading).
  Empty when it does not. }
function ScriptReasons(const Script: string): string;
{ False when the script would wait without a time limit for a thread in the target. }
function CheckScriptWaits(const Script: string; out Why: string): Boolean;

{ Reads a .CT file and returns why loading it needs the "script" level (empty when it does not).
  Raises when the file is not a cheat table. TableVersion returns its format version. }
function TableReasons(const FileName: string; out TableVersion: Integer): string;

{ Removes control characters and cuts to MaxLength: for text shown to a person or stored. }
function CleanText(const S: string; MaxLength: Integer): string;

implementation

uses
  DOM, XMLRead;

function TryValueKind(const Name: string; out K: TValueKind): Boolean;
var
  X: TValueKind;
begin
  for X := Low(TValueKind) to High(TValueKind) do
    if ValueKindNames[X] = Name then
    begin
      K := X;
      Exit(True);
    end;
  K := vkI32;
  Result := False;
end;

function ValueKindSize(K: TValueKind): Integer;
begin
  case K of
    vkI8, vkU8: Result := 1;
    vkI16, vkU16: Result := 2;
    vkI32, vkU32, vkF32: Result := 4;
    vkI64, vkU64, vkF64: Result := 8;
  else
    Result := 0;
  end;
end;

function CleanText(const S: string; MaxLength: Integer): string;
var
  I: Integer;
begin
  Result := S;
  for I := 1 to Length(Result) do
    if Result[I] < ' ' then Result[I] := ' ';
  if Length(Result) > MaxLength then
  begin
    // do not cut a UTF-8 sequence in half
    I := MaxLength;
    while (I > 0) and ((Ord(Result[I + 1]) and $C0) = $80) do Dec(I);
    SetLength(Result, I);
  end;
end;

function IsCast(const S: string): Boolean;
const
  Casts: array[0..12] of string = ('byte', 'word', 'dword', 'qword', 'char', 'short', 'long',
    'longlong', 'int', 'int64', 'uint64', 'float', 'double');
var
  I: Integer;
  T: string;
begin
  T := LowerCase(Trim(S));
  for I := 0 to High(Casts) do
    if Casts[I] = T then Exit(True);
  Result := False;
end;

function CheckAddressExpression(const S: string; out Why: string): Boolean;
var
  I, Close, Depth: Integer;
  C: Char;
  Prev: Char;     // last character before this one that is not a space
  Name: string;

  function Fail(const Msg: string): Boolean;
  begin
    Why := Msg;
    Result := False;
  end;

var
  J: Integer;
begin
  Why := '';
  if Trim(S) = '' then Exit(Fail('the address is empty'));
  if Length(S) > MAX_ADDRESS_LENGTH then Exit(Fail('the address is too long'));
  Depth := 0;
  Prev := #0;
  I := 1;
  while I <= Length(S) do
  begin
    C := S[I];
    case C of
      #0..#31: Exit(Fail('control characters are not allowed'));
      '$', '''', '`', '{', '}', ';', '=', '|', '^', '%', '\':
        Exit(Fail('the character ' + C + ' is not allowed in an address (use 0x for hex)'));
      '"':
        begin
          // only around a module or symbol name that starts an operand
          if not (Prev in [#0, '[', '+', '-', '*', ')']) then
            Exit(Fail('a quoted name must start an operand'));
          Close := I + 1;
          while (Close <= Length(S)) and (S[Close] <> '"') do Inc(Close);
          if Close > Length(S) then Exit(Fail('unbalanced quote'));
          Name := Copy(S, I + 1, Close - I - 1);
          for J := 1 to Length(Name) do
            if Name[J] in [#0..#31, '$', '''', '`', '{', '}', ';', '=', '|', '^', '%', '\', '(', ')', '[', ']'] then
              Exit(Fail('the quoted name contains a character that is not allowed'));
          I := Close;
          C := '"';
        end;
      '(':
        begin
          Close := I + 1;
          while (Close <= Length(S)) and (S[Close] <> ')') do Inc(Close);
          if (Close > Length(S)) or not IsCast(Copy(S, I + 1, Close - I - 1)) then
            Exit(Fail('parentheses are only allowed for casts such as (dword)'));
          I := Close;
          C := ')';
        end;
      ')': Exit(Fail('unbalanced parenthesis'));
      '[': Inc(Depth);
      ']':
        begin
          Dec(Depth);
          if Depth < 0 then Exit(Fail('unbalanced bracket'));
        end;
    end;
    if C <> ' ' then Prev := C;
    Inc(I);
  end;
  if Depth <> 0 then Exit(Fail('unbalanced bracket'));
  Result := True;
end;

function CheckSymbolName(const S: string): Boolean;
var
  I: Integer;
begin
  if (S = '') or (Length(S) > 64) or not (S[1] in ['A'..'Z', 'a'..'z', '_']) then Exit(False);
  for I := 2 to Length(S) do
    if not (S[I] in ['A'..'Z', 'a'..'z', '0'..'9', '_', '.']) then Exit(False);
  Result := True;
end;

function TryHex(const S: string; out V: QWord): Boolean;
var
  I: Integer;
  D: Integer;
begin
  V := 0;
  if (S = '') or (Length(S) > 16) then Exit(False);
  for I := 1 to Length(S) do
  begin
    case S[I] of
      '0'..'9': D := Ord(S[I]) - Ord('0');
      'a'..'f': D := Ord(S[I]) - Ord('a') + 10;
      'A'..'F': D := Ord(S[I]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    V := (V shl 4) or QWord(D);
  end;
  Result := True;
end;

function TryDecimal(const S: string; out V: QWord): Boolean;
var
  I: Integer;
  D: QWord;
begin
  V := 0;
  if (S = '') or (Length(S) > 20) then Exit(False);
  for I := 1 to Length(S) do
  begin
    if not (S[I] in ['0'..'9']) then Exit(False);
    D := Ord(S[I]) - Ord('0');
    if (V > High(QWord) div 10) or ((V = High(QWord) div 10) and (D > High(QWord) mod 10)) then
      Exit(False);
    V := V * 10 + D;
  end;
  Result := True;
end;

function TryParseOffset(const S: string; out Value: Int64): Boolean;
var
  T: string;
  Negative: Boolean;
  V: QWord;
begin
  Value := 0;
  T := Trim(S);
  Negative := (T <> '') and (T[1] = '-');
  if (T <> '') and (T[1] in ['-', '+']) then Delete(T, 1, 1);
  if (Length(T) > 2) and (T[1] = '0') and (T[2] in ['x', 'X']) then Delete(T, 1, 2);
  if not TryHex(T, V) or (V > QWord($7FFFFFFF)) then Exit(False);
  if Negative then Value := -Int64(V) else Value := Int64(V);
  Result := True;
end;

function TryParseInteger(K: TValueKind; const S: string; out Value: QWord): Boolean;
var
  T: string;
  Negative, IsHex: Boolean;
  V, Mask: QWord;
  Bits: Integer;
begin
  Value := 0;
  if not (K in INTEGER_KINDS) then Exit(False);
  T := Trim(S);
  Negative := (T <> '') and (T[1] = '-');
  if Negative then Delete(T, 1, 1);
  IsHex := (Length(T) > 2) and (T[1] = '0') and (T[2] in ['x', 'X']);
  if IsHex then
  begin
    if Negative or not TryHex(Copy(T, 3, MaxInt), V) then Exit(False);
  end
  else if not TryDecimal(T, V) then Exit(False);
  Bits := ValueKindSize(K) * 8;
  if Bits = 64 then Mask := High(QWord) else Mask := (QWord(1) shl Bits) - 1;
  if Negative then
  begin
    if not (K in SIGNED_KINDS) or (V > QWord(1) shl (Bits - 1)) then Exit(False);
    Value := (QWord(0) - V) and Mask;
  end
  else
  begin
    if V > Mask then Exit(False);
    if not IsHex and (K in SIGNED_KINDS) and (V > Mask shr 1) then Exit(False);
    Value := V;
  end;
  Result := True;
end;

function TryParseFloat(const S: string; out Value: Double): Boolean;
var
  T: string;
  I, Digits, ExpDigits: Integer;
  Dot, Exponent: Boolean;
  F: TFormatSettings;
begin
  Value := 0;
  T := Trim(S);
  if (T = '') or (Length(T) > 64) then Exit(False);
  Digits := 0; ExpDigits := 0;
  Dot := False; Exponent := False;
  I := 1;
  if T[I] in ['+', '-'] then Inc(I);
  while I <= Length(T) do
  begin
    case T[I] of
      '0'..'9': if Exponent then Inc(ExpDigits) else Inc(Digits);
      '.': if Dot or Exponent then Exit(False) else Dot := True;
      'e', 'E':
        begin
          if Exponent or (Digits = 0) then Exit(False);
          Exponent := True;
          if (I < Length(T)) and (T[I + 1] in ['+', '-']) then Inc(I);
        end;
    else
      Exit(False);
    end;
    Inc(I);
  end;
  if (Digits = 0) or (Exponent and ((ExpDigits = 0) or (ExpDigits > 3))) then Exit(False);
  F := DefaultFormatSettings;
  F.DecimalSeparator := '.';
  F.ThousandSeparator := #0;
  Result := TryStrToFloat(T, Value, F);
end;

function TryParseByteList(const S: string; AllowWildcards: Boolean; out Bytes: TBytes;
  out Mask: TBytes): Boolean;
var
  I, N: Integer;
  Token: string;
  V: QWord;

  function Put(const T: string): Boolean;
  begin
    if AllowWildcards and ((T = '?') or (T = '??') or (T = '**') or (T = '*')) then
    begin
      Bytes[N] := 0; Mask[N] := 0;
    end
    else
    begin
      if (Length(T) <> 2) or not TryHex(T, V) then Exit(False);
      Bytes[N] := Byte(V); Mask[N] := $FF;
    end;
    Inc(N);
    Result := True;
  end;

begin
  SetLength(Bytes, Length(S) + 1);
  SetLength(Mask, Length(S) + 1);
  N := 0;
  Token := '';
  for I := 1 to Length(S) + 1 do
  begin
    if (I > Length(S)) or (S[I] in [' ', #9, #10, #13, ',']) then
    begin
      if Token <> '' then
        if not Put(Token) then Exit(False);
      Token := '';
    end
    else
    begin
      Token := Token + S[I];
      // "488B" without spaces
      if Length(Token) = 2 then
      begin
        if not Put(Token) then Exit(False);
        Token := '';
      end;
    end;
  end;
  SetLength(Bytes, N);
  SetLength(Mask, N);
  Result := N > 0;
end;

{ Removes //, block and brace comments but keeps brace directives, like the assembler does. }
function StripComments(const S: string): string;
var
  I, N: Integer;
  Quote: Char;
begin
  SetLength(Result, Length(S));
  N := 0;
  Quote := #0;
  I := 1;
  while I <= Length(S) do
  begin
    if Quote <> #0 then
    begin
      if (S[I] = Quote) or (S[I] in [#10, #13]) then Quote := #0;
    end
    else if (S[I] = '/') and (I < Length(S)) and (S[I + 1] = '/') then
    begin
      while (I <= Length(S)) and not (S[I] in [#10, #13]) do Inc(I);
      Continue;
    end
    else if (S[I] = '/') and (I < Length(S)) and (S[I + 1] = '*') then
    begin
      Inc(I, 2);
      while (I < Length(S)) and not ((S[I] = '*') and (S[I + 1] = '/')) do Inc(I);
      Inc(I, 2);
      Continue;
    end
    else if (S[I] = '{') and not ((I < Length(S)) and (S[I + 1] = '$')) then
    begin
      while (I <= Length(S)) and (S[I] <> '}') do Inc(I);
      Inc(I);
      Continue;
    end
    else if S[I] in ['''', '"'] then Quote := S[I];
    Inc(N);
    Result[N] := S[I];
    Inc(I);
  end;
  SetLength(Result, N);
end;

{ True when a '$' that is not a brace directive is followed by something that is not a hex number:
  Cheat Engine would look it up as a Lua global or expression. }
function HasLuaDollar(const S: string): Boolean;
var
  I, J: Integer;
begin
  for I := 1 to Length(S) do
    if (S[I] = '$') and not ((I > 1) and (S[I - 1] = '{')) then
    begin
      J := I + 1;
      while (J <= Length(S)) and (S[J] in ['0'..'9', 'a'..'f', 'A'..'F']) do Inc(J);
      if (J = I + 1) or ((J <= Length(S)) and (S[J] in ['g'..'z', 'G'..'Z', '_', '.', '(', '''', '"', ':', '{'])) then
        Exit(True);
    end;
  Result := False;
end;

function ScriptReasons(const Script: string): string;
const
  Marks: array[0..9] of array[0..1] of string = (
    ('{$lua', 'Lua block'), ('luacall', 'luacall'), ('include(', 'include reads a file'),
    ('loadbinary', 'loadbinary reads a file'), ('loadlibrary', 'loadlibrary loads a DLL'),
    ('usemono', 'Lua command usemono'), ('findmonomethod', 'Lua command findmonomethod'),
    ('getmonostruct', 'Lua command getmonostruct'), ('usejava', 'Lua command usejava'),
    ('{$c', 'C code block'));
var
  Raw, Bare: string;
  I: Integer;

  procedure Add(const Reason: string);
  begin
    if Pos(Reason, Result) > 0 then Exit;
    if Result <> '' then Result := Result + ', ';
    Result := Result + Reason;
  end;

begin
  Result := '';
  Raw := LowerCase(Script);
  Bare := LowerCase(StripComments(Script));
  for I := 0 to High(Marks) do
    if (Pos(Marks[I][0], Raw) > 0) or (Pos(Marks[I][0], Bare) > 0) then Add(Marks[I][1]);
  if HasLuaDollar(Bare) then Add('a $name that Cheat Engine evaluates as Lua');
end;

function CheckScriptWaits(const Script: string; out Why: string): Boolean;
var
  Bare: string;
  P, Close, Comma, Ms: Integer;
begin
  Why := '';
  Bare := LowerCase(StripComments(Script));
  P := Pos('createthreadandwait', Bare);
  while P > 0 do
  begin
    Delete(Bare, 1, P + Length('createthreadandwait') - 1);
    Close := Pos(')', Bare);
    Comma := Pos(',', Bare);
    if (Comma = 0) or (Comma > Close) or not TryStrToInt(Trim(Copy(Bare, Comma + 1, Close - Comma - 1)), Ms)
      or (Ms < 1) or (Ms > 10000) then
    begin
      Why := 'createthreadandwait needs a time limit of 1 to 10000 ms: createthreadandwait(label,5000)';
      Exit(False);
    end;
    P := Pos('createthreadandwait', Bare);
  end;
  Result := True;
end;

{ cheat tables }

function TableReasons(const FileName: string; out TableVersion: Integer): string;
var
  Doc: TXMLDocument;
  Root: TDOMElement;
  Reasons: string;

  procedure Add(const Reason: string);
  begin
    if Pos(Reason, Reasons) > 0 then Exit;
    if Reasons <> '' then Reasons := Reasons + ', ';
    Reasons := Reasons + Reason;
  end;

  function HasElements(Node: TDOMNode): Boolean;
  var
    C: TDOMNode;
  begin
    C := Node.FirstChild;
    while C <> nil do
    begin
      if C.NodeType = ELEMENT_NODE then Exit(True);
      C := C.NextSibling;
    end;
    Result := False;
  end;

  procedure Walk(Node: TDOMNode; const Parent: string);
  var
    C: TDOMNode;
    Name, Text, Why: string;
    Offset: Int64;
  begin
    C := Node.FirstChild;
    while C <> nil do
    begin
      if C.NodeType = ELEMENT_NODE then
      begin
        Name := UTF8Encode(C.NodeName);
        Text := Trim(UTF8Encode(C.TextContent));
        if Name = 'LuaScript' then
        begin
          if Text <> '' then Add('a Lua script');
        end
        else if (Name = 'Forms') or (Name = 'Files') then
        begin
          if HasElements(C) then Add('embedded ' + LowerCase(Name));
        end
        else if (Name = 'ActivateSound') or (Name = 'DeactivateSound') then
          Add('hotkey sounds (run through Lua)')
        else if (Name = 'Address') or (Name = 'AddressString') then
        begin
          if (Text <> '') and not CheckAddressExpression(Text, Why) then
            Add('an address that could run Lua');
        end
        else if Name = 'Offset' then
        begin
          if (Text <> '') and not TryParseOffset(Text, Offset) then Add('a computed pointer offset');
        end
        else if (Name = 'Value') and (Parent = 'Hotkey') then
        begin
          if (Pos('(', Text) > 0) or (Pos('[', Text) > 0) then Add('a computed hotkey value');
        end
        else if Name = 'AssemblerScript' then
        begin
          // not run by loading; reported when it is activated
        end
        else
          Walk(C, Name);
      end;
      C := C.NextSibling;
    end;
  end;

begin
  Reasons := '';
  TableVersion := 0;
  Doc := nil;
  try
    ReadXMLFile(Doc, FileName);
    Root := Doc.DocumentElement;
    if (Root = nil) or (UTF8Encode(Root.NodeName) <> 'CheatTable') then
      raise Exception.Create('Not a cheat table (the root element is not CheatTable)');
    TableVersion := StrToIntDef(UTF8Encode(Root.GetAttribute('CheatEngineTableVersion')), 0);
    Walk(Root, 'CheatTable');
  finally
    Doc.Free;
  end;
  Result := Reasons;
end;

end.
