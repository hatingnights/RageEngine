program tcc_test;
{ Loads the four TCC DLLs built by scripts\build.ps1 (their folder is the argument) and uses them the
  way tcclib.pas does: C is compiled into memory through the binary writer at a chosen address. The
  code of the native 64 bit one is run; the others are checked for code at the right place. No window,
  no target process: this runs in CI too. }
{$mode objfpc}{$H+}
uses
  Windows, SysUtils;

type
  TState = Pointer;
  TWriter = procedure(UserData: Pointer; Address: PtrUInt; Data: Pointer; Size, Protection: LongInt); cdecl;
  TErrorFunc = procedure(Opaque: Pointer; Text: PAnsiChar); cdecl;

var
  tcc_new: function: TState; cdecl;
  tcc_delete: procedure(S: TState); cdecl;
  tcc_set_options: procedure(S: TState; Options: PAnsiChar); cdecl;
  tcc_set_output_type: function(S: TState; Kind: LongInt): LongInt; cdecl;
  tcc_set_error_func: procedure(S: TState; Opaque: Pointer; Func: TErrorFunc); cdecl;
  tcc_compile_string: function(S: TState; Source: PAnsiChar): LongInt; cdecl;
  tcc_set_binary_writer_func: procedure(S: TState; Param: Pointer; Writer: TWriter); cdecl;
  tcc_relocate: function(S: TState; Address: PtrUInt): LongInt; cdecl;
  tcc_get_symbol: function(S: TState; Name: PAnsiChar): Pointer; cdecl;

  Errors: string;
  Base: PtrUInt;
  Image: array[0..65535] of Byte;
  Written: PtrUInt;
  Direct: Boolean;    // write into this process at Base, to run it
  Failures: Integer = 0;

procedure Check(const Name: string; Ok: Boolean; const Extra: string = '');
begin
  if Ok then WriteLn('ok   ', Name)
  else
  begin
    Inc(Failures);
    WriteLn('FAIL ', Name, ' ', Extra);
  end;
end;

procedure OnError(Opaque: Pointer; Text: PAnsiChar); cdecl;
begin
  Errors := Errors + string(Text) + ' ';
end;

procedure Writer(UserData: Pointer; Address: PtrUInt; Data: Pointer; Size, Protection: LongInt); cdecl;
begin
  if (Address < Base) or (Address - Base + Size > SizeOf(Image)) then Exit;
  if Address - Base + Size > Written then Written := Address - Base + Size;
  if Direct then Move(Data^, Pointer(Address)^, Size)
  else Move(Data^, Image[Address - Base], Size);
end;

function Load(const FileName: string): HMODULE;

  function Get(const Name: PAnsiChar): Pointer;
  begin
    Result := GetProcAddress(Load, Name);
    if Result = nil then Check(ExtractFileName(FileName) + ' exports ' + string(Name), False);
  end;

begin
  Result := LoadLibrary(PChar(FileName));
  if Result = 0 then Exit;
  Pointer(tcc_new) := Get('tcc_new');
  Pointer(tcc_delete) := Get('tcc_delete');
  Pointer(tcc_set_options) := Get('tcc_set_options');
  Pointer(tcc_set_output_type) := Get('tcc_set_output_type');
  Pointer(tcc_set_error_func) := Get('tcc_set_error_func');
  Pointer(tcc_compile_string) := Get('tcc_compile_string');
  Pointer(tcc_set_binary_writer_func) := Get('tcc_set_binary_writer_func');
  Pointer(tcc_relocate) := Get('tcc_relocate');
  Pointer(tcc_get_symbol) := Get('tcc_get_symbol');
  // the other exports tcclib.pas asks for
  Get('tcc_add_include_path');
  Get('tcc_output_file');
  Get('tcc_get_stab');
  Get('tcc_get_symbols');
  Get('tcc_set_symbol_lookup_func');
  Get('tcc_install_filehook');
end;

function NewState: TState;
begin
  Errors := '';
  Result := tcc_new();
  tcc_set_error_func(Result, nil, @OnError);
  tcc_set_options(Result, '-nostdlib');
  tcc_set_output_type(Result, 1);    // into memory
end;

procedure Test(const Folder, Name: string; Native64: Boolean);
var
  Module: HMODULE;
  S: TState;
  Symbol, Code: PtrUInt;
  F: function(X: LongInt): LongInt;
  Memory: Pointer;
  Size: LongInt;
begin
  Module := Load(Folder + Name);
  Check(Name + ' loads', Module <> 0, SysErrorMessage(GetLastError));
  if Module = 0 then Exit;
  Direct := Native64;
  Memory := nil;
  if Native64 then
  begin
    Memory := VirtualAlloc(nil, SizeOf(Image), MEM_COMMIT or MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    Base := PtrUInt(Memory);
  end
  else
    Base := $00400000;
  Written := 0;
  FillChar(Image, SizeOf(Image), 0);

  S := NewState;
  tcc_set_binary_writer_func(S, nil, @Writer);
  Check(Name + ' compiles', tcc_compile_string(S, 'static int k = 6; int f(int x) { return x * k; }') = 0, Errors);
  Size := tcc_relocate(S, 0);
  Check(Name + ' sizes the code', Size > 0, Errors);
  Check(Name + ' relocates', tcc_relocate(S, Base) >= 0, Errors);
  Symbol := PtrUInt(tcc_get_symbol(S, 'f'));
  Check(Name + ' places the function', (Symbol >= Base) and (Symbol < Base + SizeOf(Image)) and (Written > 0),
    Format('symbol %x base %x written %d', [Symbol, Base, Written]));
  if (Symbol >= Base) and (Symbol < Base + SizeOf(Image)) then
    if Native64 then
    begin
      Code := Symbol;
      Pointer(F) := Pointer(Code);
      FlushInstructionCache(GetCurrentProcess, Memory, SizeOf(Image));
      Check(Name + ' code runs', F(7) = 42);
    end
    else
      Check(Name + ' code starts with a frame', Image[Symbol - Base] = $55);    // push ebp / rbp
  tcc_delete(S);

  S := NewState;
  Check(Name + ' refuses wrong C with a reason',
    (tcc_compile_string(S, 'int g(void) { return nothing_declared; }') <> 0) and (Pos('undeclared', Errors) > 0), Errors);
  tcc_delete(S);
  if Memory <> nil then VirtualFree(Memory, 0, MEM_RELEASE);
  FreeLibrary(Module);
end;

var
  Folder: string;
begin
  Folder := IncludeTrailingPathDelimiter(ParamStr(1));
  Test(Folder, 'tcc64-64.dll', True);
  Test(Folder, 'tcc64-32.dll', False);
  Test(Folder, 'tcc64-64-linux.dll', False);
  Test(Folder, 'tcc64-32-linux.dll', False);
  if Failures > 0 then
  begin
    WriteLn(Failures, ' FAILED');
    Halt(1);
  end;
  WriteLn('ALL PASS');
end.
