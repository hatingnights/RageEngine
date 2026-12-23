unit mcpjsonslice;

{ A small JSON reader for the stdio bridge. It checks that a text is one valid JSON value and finds
  the members of an object as slices of that text, so messages pass through byte for byte: numbers
  keep every digit and strings keep their escapes. Linear in the size of the document, with a limit
  on nesting. FPC RTL only. }

{$mode objfpc}{$H+}

interface

type
  TJsonKind = (jkNone, jkObject, jkArray, jkString, jkNumber, jkTrue, jkFalse, jkNull);

  TJsonSlice = record
    Kind: TJsonKind;
    Start: SizeInt;    // 1-based index of the first character of the value
    Len: SizeInt;
  end;

const
  JSON_MAX_DEPTH = 256;

{ True when S is one JSON value, with only whitespace around it, in valid UTF-8 }
function JsonDocument(const S: RawByteString; out Root: TJsonSlice): Boolean;
{ The last member called Name of an object; Kind is jkNone when there is none }
function JsonMember(const S: RawByteString; const Obj: TJsonSlice; const Name: RawByteString): TJsonSlice;
{ The characters of a value as they are in S }
function JsonRaw(const S: RawByteString; const V: TJsonSlice): RawByteString;
{ The decoded content (UTF-8) of a string; empty for anything else }
function JsonText(const S: RawByteString; const V: TJsonSlice): RawByteString;
{ S as a JSON string literal }
function JsonQuote(const S: RawByteString): RawByteString;
function ValidUtf8(const S: RawByteString): Boolean;

implementation

type
  TReader = record
    P, Last: PAnsiChar;    // Last is the character after the end
    Depth: Integer;
  end;

function ValidUtf8(const S: RawByteString): Boolean;
var
  I, N, K, Need: SizeInt;
  B, B1: Byte;
begin
  N := Length(S);
  I := 1;
  while I <= N do
  begin
    B := Byte(S[I]);
    if B < $80 then
    begin
      Inc(I);
      Continue;
    end;
    case B of
      $C2..$DF: Need := 1;
      $E0..$EF: Need := 2;
      $F0..$F4: Need := 3;
    else
      Exit(False);
    end;
    if I + Need > N then Exit(False);
    B1 := Byte(S[I + 1]);
    // no overlong forms, no UTF-16 surrogates, nothing past U+10FFFF
    if ((B = $E0) and (B1 < $A0)) or ((B = $ED) and (B1 > $9F)) or
       ((B = $F0) and (B1 < $90)) or ((B = $F4) and (B1 > $8F)) then Exit(False);
    for K := 1 to Need do
      if Byte(S[I + K]) and $C0 <> $80 then Exit(False);
    Inc(I, Need + 1);
  end;
  Result := True;
end;

procedure SkipSpace(var R: TReader); inline;
begin
  while (R.P < R.Last) and (R.P^ in [' ', #9, #10, #13]) do Inc(R.P);
end;

function ReadString(var R: TReader): Boolean;
var
  I: Integer;
begin
  Result := False;
  Inc(R.P);    // the opening quote
  while R.P < R.Last do
  begin
    case R.P^ of
      '"':
        begin
          Inc(R.P);
          Exit(True);
        end;
      #0..#31: Exit;
      '\':
        begin
          Inc(R.P);
          if R.P >= R.Last then Exit;
          case R.P^ of
            '"', '\', '/', 'b', 'f', 'n', 'r', 't': ;
            'u':
              begin
                if R.Last - R.P < 5 then Exit;
                for I := 1 to 4 do
                  if not (R.P[I] in ['0'..'9', 'a'..'f', 'A'..'F']) then Exit;
                Inc(R.P, 4);
              end;
          else
            Exit;
          end;
        end;
    end;
    Inc(R.P);
  end;
end;

function ReadDigits(var R: TReader): Boolean;
begin
  Result := (R.P < R.Last) and (R.P^ in ['0'..'9']);
  while (R.P < R.Last) and (R.P^ in ['0'..'9']) do Inc(R.P);
end;

function ReadNumber(var R: TReader): Boolean;
begin
  Result := False;
  if R.P^ = '-' then Inc(R.P);
  if R.P >= R.Last then Exit;
  if R.P^ = '0' then Inc(R.P)
  else if not ReadDigits(R) then Exit;
  if (R.P < R.Last) and (R.P^ = '.') then
  begin
    Inc(R.P);
    if not ReadDigits(R) then Exit;
  end;
  if (R.P < R.Last) and (R.P^ in ['e', 'E']) then
  begin
    Inc(R.P);
    if (R.P < R.Last) and (R.P^ in ['+', '-']) then Inc(R.P);
    if not ReadDigits(R) then Exit;
  end;
  Result := True;
end;

function ReadWord(var R: TReader; const Word: ShortString): Boolean;
var
  I: Integer;
begin
  Result := R.Last - R.P >= Length(Word);
  if not Result then Exit;
  for I := 1 to Length(Word) do
    if R.P[I - 1] <> Word[I] then Exit(False);
  Inc(R.P, Length(Word));
end;

function ReadValue(var R: TReader; out Kind: TJsonKind): Boolean; forward;

{ R.P is on the opening bracket }
function ReadContainer(var R: TReader; IsObject: Boolean): Boolean;
var
  Closing: AnsiChar;
  Inner: TJsonKind;
begin
  Result := False;
  if R.Depth >= JSON_MAX_DEPTH then Exit;
  Inc(R.Depth);
  if IsObject then Closing := '}' else Closing := ']';
  Inc(R.P);
  SkipSpace(R);
  if (R.P < R.Last) and (R.P^ = Closing) then
  begin
    Inc(R.P);
    Dec(R.Depth);
    Exit(True);
  end;
  repeat
    if IsObject then
    begin
      SkipSpace(R);
      if (R.P >= R.Last) or (R.P^ <> '"') or not ReadString(R) then Exit;
      SkipSpace(R);
      if (R.P >= R.Last) or (R.P^ <> ':') then Exit;
      Inc(R.P);
    end;
    if not ReadValue(R, Inner) then Exit;
    SkipSpace(R);
    if R.P >= R.Last then Exit;
    if R.P^ = Closing then
    begin
      Inc(R.P);
      Dec(R.Depth);
      Exit(True);
    end;
    if R.P^ <> ',' then Exit;
    Inc(R.P);
  until False;
end;

function ReadValue(var R: TReader; out Kind: TJsonKind): Boolean;
begin
  Result := False;
  Kind := jkNone;
  SkipSpace(R);
  if R.P >= R.Last then Exit;
  case R.P^ of
    '{': begin Kind := jkObject; Result := ReadContainer(R, True); end;
    '[': begin Kind := jkArray; Result := ReadContainer(R, False); end;
    '"': begin Kind := jkString; Result := ReadString(R); end;
    '-', '0'..'9': begin Kind := jkNumber; Result := ReadNumber(R); end;
    't': begin Kind := jkTrue; Result := ReadWord(R, 'true'); end;
    'f': begin Kind := jkFalse; Result := ReadWord(R, 'false'); end;
    'n': begin Kind := jkNull; Result := ReadWord(R, 'null'); end;
  end;
end;

{ Reads the value at R.P into a slice of the text that starts at Base }
function ReadSlice(var R: TReader; Base: PAnsiChar; out V: TJsonSlice): Boolean;
var
  From: PAnsiChar;
begin
  V.Start := 0;
  V.Len := 0;
  SkipSpace(R);
  From := R.P;
  Result := ReadValue(R, V.Kind);
  if Result then
  begin
    V.Start := From - Base + 1;
    V.Len := R.P - From;
  end;
end;

function JsonDocument(const S: RawByteString; out Root: TJsonSlice): Boolean;
var
  R: TReader;
begin
  Root.Kind := jkNone;
  Root.Start := 0;
  Root.Len := 0;
  if (S = '') or not ValidUtf8(S) then Exit(False);
  R.P := PAnsiChar(Pointer(S));
  R.Last := R.P + Length(S);
  R.Depth := 0;
  Result := ReadSlice(R, PAnsiChar(Pointer(S)), Root);
  if Result then
  begin
    SkipSpace(R);
    Result := R.P = R.Last;
  end;
  if not Result then Root.Kind := jkNone;
end;

function JsonRaw(const S: RawByteString; const V: TJsonSlice): RawByteString;
begin
  if V.Kind = jkNone then Result := ''
  else Result := Copy(S, V.Start, V.Len);
end;

function HexValue(C: AnsiChar): Integer;
begin
  case C of
    '0'..'9': Result := Ord(C) - Ord('0');
    'a'..'f': Result := Ord(C) - Ord('a') + 10;
    'A'..'F': Result := Ord(C) - Ord('A') + 10;
  else
    Result := 0;
  end;
end;

function Utf8Of(Code: Cardinal): RawByteString;
var
  B: array[0..3] of Byte;
  N: Integer;
begin
  if Code < $80 then
  begin
    B[0] := Code;
    N := 1;
  end
  else if Code < $800 then
  begin
    B[0] := $C0 or (Code shr 6);
    B[1] := $80 or (Code and $3F);
    N := 2;
  end
  else if Code < $10000 then
  begin
    B[0] := $E0 or (Code shr 12);
    B[1] := $80 or ((Code shr 6) and $3F);
    B[2] := $80 or (Code and $3F);
    N := 3;
  end
  else
  begin
    B[0] := $F0 or (Code shr 18);
    B[1] := $80 or ((Code shr 12) and $3F);
    B[2] := $80 or ((Code shr 6) and $3F);
    B[3] := $80 or (Code and $3F);
    N := 4;
  end;
  SetString(Result, PAnsiChar(@B[0]), N);
end;

function JsonText(const S: RawByteString; const V: TJsonSlice): RawByteString;
var
  I, Last, Used: SizeInt;
  Code, Low: Cardinal;
  Buf: RawByteString;

  procedure Add(const Part: RawByteString);
  begin
    Move(Pointer(Part)^, Buf[Used + 1], Length(Part));
    Inc(Used, Length(Part));
  end;

  procedure AddChar(C: AnsiChar);
  begin
    Inc(Used);
    Buf[Used] := C;
  end;

  function Unit16(At: SizeInt): Cardinal;
  begin
    Result := (HexValue(S[At]) shl 12) or (HexValue(S[At + 1]) shl 8) or
      (HexValue(S[At + 2]) shl 4) or HexValue(S[At + 3]);
  end;

begin
  if V.Kind <> jkString then Exit('');
  // decoding never makes the text longer than its escaped form
  SetLength(Buf, V.Len);
  Used := 0;
  I := V.Start + 1;
  Last := V.Start + V.Len - 2;    // the character before the closing quote
  while I <= Last do
  begin
    if S[I] <> '\' then
    begin
      AddChar(S[I]);
      Inc(I);
      Continue;
    end;
    Inc(I);
    case S[I] of
      'b': AddChar(#8);
      'f': AddChar(#12);
      'n': AddChar(#10);
      'r': AddChar(#13);
      't': AddChar(#9);
      'u':
        begin
          Code := Unit16(I + 1);
          Inc(I, 4);
          if (Code >= $D800) and (Code <= $DBFF) and (I + 6 <= Last) and (S[I + 1] = '\') and (S[I + 2] = 'u') then
          begin
            Low := Unit16(I + 3);
            if (Low >= $DC00) and (Low <= $DFFF) then
            begin
              Code := $10000 + ((Code - $D800) shl 10) + (Low - $DC00);
              Inc(I, 6);
            end;
          end;
          if (Code >= $D800) and (Code <= $DFFF) then Code := $FFFD;    // half a surrogate pair
          Add(Utf8Of(Code));
        end;
    else
      AddChar(S[I]);    // " \ /
    end;
    Inc(I);
  end;
  SetLength(Buf, Used);
  Result := Buf;
end;

function JsonMember(const S: RawByteString; const Obj: TJsonSlice; const Name: RawByteString): TJsonSlice;
var
  R: TReader;
  Base: PAnsiChar;
  Key, Value: TJsonSlice;
begin
  Result.Kind := jkNone;
  Result.Start := 0;
  Result.Len := 0;
  if Obj.Kind <> jkObject then Exit;
  Base := PAnsiChar(Pointer(S));
  R.P := Base + Obj.Start;              // after the opening brace
  R.Last := Base + Obj.Start + Obj.Len - 1;
  R.Depth := 1;
  SkipSpace(R);
  while R.P < R.Last do
  begin
    if not ReadSlice(R, Base, Key) then Exit;
    SkipSpace(R);
    Inc(R.P);    // ':'
    if not ReadSlice(R, Base, Value) then Exit;
    if JsonText(S, Key) = Name then Result := Value;
    SkipSpace(R);
    if (R.P < R.Last) and (R.P^ = ',') then Inc(R.P);
    SkipSpace(R);
  end;
end;

function JsonQuote(const S: RawByteString): RawByteString;
var
  I: SizeInt;
  Part: RawByteString;
begin
  Result := '"';
  for I := 1 to Length(S) do
  begin
    case S[I] of
      '"': Part := '\"';
      '\': Part := '\\';
      #8: Part := '\b';
      #9: Part := '\t';
      #10: Part := '\n';
      #12: Part := '\f';
      #13: Part := '\r';
      #0..#7, #11, #14..#31:
        Part := '\u00' + Copy('0123456789abcdef', (Ord(S[I]) shr 4) + 1, 1) +
          Copy('0123456789abcdef', (Ord(S[I]) and 15) + 1, 1);
    else
      Part := S[I];
    end;
    Result := Result + Part;
  end;
  Result := Result + '"';
end;

end.
