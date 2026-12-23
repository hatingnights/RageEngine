unit mcptools_code;

{ Changing code in the granted process: Auto Assembler scripts, instruction patches, allocations,
  pause and resume ("control"), and registered symbols ("modify"). The Auto Assembler always works
  on the target, never on RageEngine itself (targetself is False). }

{$mode objfpc}{$H+}

interface

procedure RegisterCodeTools;

implementation

uses
  Windows, Classes, SysUtils, fpjson,
  mcpcore, mcpsafety, mcpaccess, mcpengine, ragescriptgate,
  autoassembler, Assemblerunit, disassembler, symbolhandler, ProcessHandlerUnit, NewKernelHandler,
  CEDebugger, CEFuncProc, frmautoinjectunit, globals, memoryquery;

const
  MAX_PATCH = 512;

type
  { an enabled script; undo runs its [DISABLE] section }
  TScriptChange = class(TAIChange)
    Handle: string;
    Code: TStringList;
    Info: TDisableInfo;
    WithScript: Boolean;
    constructor Create;
    destructor Destroy; override;
    procedure Revert(Force: Boolean); override;
    procedure Describe(O: TJSONObject); override;
  end;

  TAllocationChange = class(TAIChange)
    Address: PtrUInt;
    Size: Integer;
    procedure Revert(Force: Boolean); override;
    procedure Describe(O: TJSONObject); override;
  end;

  TSymbolChange = class(TAIChange)
    Name: string;
    procedure Revert(Force: Boolean); override;
  end;

  { keeps its own handle: the process must be resumed even if RageEngine moved on }
  TPauseChange = class(TAIChange)
    Handle: THandle;
    destructor Destroy; override;
    procedure Revert(Force: Boolean); override;
    function EndsWithGrant: Boolean; override;
    function NeedsSameProcess: Boolean; override;
  end;

  TScriptWork = class(TTargetWork)
    Action, Script, Handle: string;
    procedure Execute; override;
  private
    procedure Prepare(List: TStringList; out WithScript: Boolean);
    procedure Check;
    procedure Enable;
    procedure Disable;
  end;

  TPatchWork = class(TTargetWork)
    Expr, Bytes, Expected: string;
    Lines: TStringList;
    NopFill: Boolean;
    destructor Destroy; override;
    procedure Execute; override;
  end;

  TGenerateWork = class(TTargetWork)
    Expr, Kind, SymbolName: string;
    procedure Execute; override;
  end;

  TMemoryWork = class(TTargetWork)
    Action, Near, Expr, Name: string;
    Size: Integer;
    procedure Execute; override;
  end;

var
  NextHandle: Integer = 0;

{ ---- change records -------------------------------------------------------------------------------- }

{ Runs a script section without any dialog. }
function Assembled(Code: TStrings; Enable, CheckOnly: Boolean; Info: TDisableInfo; out Why: string): Boolean;
var
  Warn: Boolean;
begin
  Why := '';
  Warn := WarnOnNearbyAllocationFailure;
  WarnOnNearbyAllocationFailure := False;
  try
    try
      // targetself is False, always
      Result := autoassemble(Code, False, Enable, CheckOnly, False, Info);
      if not Result then Why := 'the assembler refused the script';
    except
      on E: Exception do
      begin
        Result := False;
        Why := E.Message;
      end;
    end;
  finally
    WarnOnNearbyAllocationFailure := Warn;
  end;
end;

constructor TScriptChange.Create;
begin
  inherited Create;
  Code := TStringList.Create;
  Info := TDisableInfo.Create;
end;

destructor TScriptChange.Destroy;
begin
  Info.Free;
  Code.Free;
  inherited Destroy;
end;

procedure TScriptChange.Revert(Force: Boolean);
var
  Why: string;
  Gate: Integer;
begin
  Gate := RageNoScript;
  if WithScript then
  begin
    CheckTarget(mtControl);
    RageNoScript := 0;
  end;
  try
    if not Assembled(Code, False, False, Info, Why) then
      raise EToolError.CreateTool('write_failed', 'The [DISABLE] section failed: ' + Why);
  finally
    RageNoScript := Gate;
  end;
end;

procedure TScriptChange.Describe(O: TJSONObject);
begin
  O.Add('handle', Handle);
end;

procedure TAllocationChange.Revert(Force: Boolean);
begin
  if not VirtualFreeEx(processhandle, Pointer(Address), 0, MEM_RELEASE) then
    raise EToolError.CreateTool('write_failed', 'Cannot free the memory at ' + AddressText(Address));
end;

procedure TAllocationChange.Describe(O: TJSONObject);
begin
  O.Add('address', AddressText(Address));
  O.Add('size', Size);
end;

procedure TSymbolChange.Revert(Force: Boolean);
begin
  symhandler.DeleteUserdefinedSymbol(Name);
end;

destructor TPauseChange.Destroy;
begin
  if Handle <> 0 then CloseHandle(Handle);
  inherited Destroy;
end;

procedure TPauseChange.Revert(Force: Boolean);
begin
  if Assigned(ntResumeProcess) and (Handle <> 0) then ntResumeProcess(Handle);
end;

function TPauseChange.NeedsSameProcess: Boolean;
begin
  Result := False;
end;

function TPauseChange.EndsWithGrant: Boolean;
begin
  Result := True;
end;

{ ---- scripts ---------------------------------------------------------------------------------------- }

{ Levels and limits of a script; both sections must be present so that it can be undone. }
procedure TScriptWork.Prepare(List: TStringList; out WithScript: Boolean);
var
  Why, Reasons: string;
  EnablePos, DisablePos: Integer;
begin
  if Length(Script) > MAX_SCRIPT_LENGTH then raise EToolError.CreateTool('too_large', 'The script is too long');
  if not CheckScriptWaits(Script, Why) then raise EToolError.CreateTool('invalid_argument', Why);
  Reasons := ScriptReasons(Script);
  WithScript := Reasons <> '';
  if WithScript and not Access.Allowed(mtScript) then
    raise EToolError.CreateTool('tier_required', 'This script needs the "script" level: ' + Reasons,
      'Remove those directives, or ask the person with request_access levels ["script"]');
  List.Text := Script;
  GetEnableAndDisablePos(List, EnablePos, DisablePos);
  if (EnablePos < 0) or (DisablePos < 0) then
    raise EToolError.CreateTool('invalid_argument', 'The script needs one [ENABLE] and one [DISABLE] section',
      'aa_generate_injection gives a template');
end;

procedure TScriptWork.Check;
var
  List: TStringList;
  WithScript: Boolean;
  Info: TDisableInfo;
  Why: string;
  Ok: Boolean;
begin
  List := TStringList.Create;
  Info := TDisableInfo.Create;
  try
    Prepare(List, WithScript);
    // loadlibrary injects the file even while only checking
    if Pos('loadlibrary', LowerCase(Script)) > 0 then
      raise EToolError.CreateTool('invalid_argument', 'aa_check cannot check loadlibrary: it loads the file at once');
    if WithScript then RageNoScript := 0;
    Ok := Assembled(List, True, True, Info, Why);
    if Ok then
    begin
      Ok := Assembled(List, False, True, Info, Why);
      if not Ok then Why := '[DISABLE]: ' + Why;
    end
    else
      Why := '[ENABLE]: ' + Why;
    Output := TJSONObject.Create(['valid', Ok]);
    if not Ok then Output.Add('error', Why);
    if WithScript then Output.Add('uses_script_level', True);
    if Ok then Ctx.Summary := 'valid' else Ctx.Summary := 'invalid: ' + Why;
  finally
    Info.Free;
    List.Free;
  end;
end;

procedure TScriptWork.Enable;
var
  C: TScriptChange;
  Why: string;
  Symbols, Allocations: TJSONArray;
  I, Gate: Integer;
begin
  C := TScriptChange.Create;
  try
    Prepare(C.Code, C.WithScript);
    Gate := RageNoScript;
    if C.WithScript then RageNoScript := 0;
    try
      if not Assembled(C.Code, True, False, C.Info, Why) then
        raise EToolError.CreateTool('invalid_argument', 'The script failed: ' + Why, 'Check it with aa_check');
    finally
      RageNoScript := Gate;
    end;
    Inc(NextHandle);
    C.Handle := 'aa-' + IntToStr(NextHandle);
    C.Kind := 'script';
    C.Tier := mtControl;
    C.Summary := 'enabled script ' + C.Handle;
    AddChange(C);
  except
    C.Free;
    raise;
  end;
  Ctx.ChangeId := C.Id;
  Ctx.Summary := C.Summary;
  Symbols := TJSONArray.Create;
  for I := 0 to C.Info.registeredsymbols.Count - 1 do Symbols.Add(C.Info.registeredsymbols[I]);
  Allocations := TJSONArray.Create;
  for I := 0 to High(C.Info.allocs) do
    Allocations.Add(TJSONObject.Create(['name', C.Info.allocs[I].varname, 'address', AddressText(C.Info.allocs[I].address),
      'size', Int64(C.Info.allocs[I].size)]));
  Output := TJSONObject.Create(['handle', C.Handle, 'change_id', C.Id]);
  Output.Add('registered_symbols', Symbols);
  Output.Add('allocations', Allocations);
end;

procedure TScriptWork.Disable;
var
  I: Integer;
  C: TAIChange;
begin
  for I := ChangeCount - 1 downto 0 do
  begin
    C := ChangeAt(I);
    if (C is TScriptChange) and (TScriptChange(C).Handle = Handle) then
    begin
      UndoChange(C, False);
      Ctx.ChangeId := C.Id;
      Ctx.Summary := 'disabled ' + Handle;
      Output := TJSONObject.Create(['disabled', Handle]);
      Exit;
    end;
  end;
  raise EToolError.CreateTool('not_found', 'No enabled script "' + CleanText(Handle, 32) + '"', 'See list_changes');
end;

procedure TScriptWork.Execute;
begin
  if Action = 'check' then Check
  else if Action = 'enable' then Enable
  else Disable;
end;

{ ---- patches ----------------------------------------------------------------------------------------- }

destructor TPatchWork.Destroy;
begin
  Lines.Free;
  inherited Destroy;
end;

function Listing(Address: PtrUInt; Size: Integer): TJSONArray;
var
  D: TDisassembler;
  At: PtrUInt;
  Description, Text: string;
begin
  Result := TJSONArray.Create;
  D := TDisassembler.Create;
  try
    D.showsymbols := True;
    D.showmodules := True;
    At := Address;
    while (At < Address + PtrUInt(Size)) and (Result.Count < 64) do
    begin
      Text := AddressText(At);
      D.disassemble(At, Description);
      Result.Add(Text + '  ' + Trim(D.LastDisassembleData.prefix + ' ' + D.LastDisassembleData.opcode) + ' ' +
        D.LastDisassembleData.parameters);
    end;
  finally
    D.Free;
  end;
end;

procedure TPatchWork.Execute;
var
  A, At: PtrUInt;
  I, Total, Covered: Integer;
  Asm_: TAssemblerBytes;
  New_, Old, Mask, Want: TBytes;
  D: TDisassembler;
  Description: string;
  C: TByteChange;
  Before: TJSONArray;
  Ok: Boolean;
begin
  A := ResolveAddress(Expr);
  New_ := nil;
  if Lines <> nil then
  begin
    At := A;
    for I := 0 to Lines.Count - 1 do
    begin
      Asm_ := nil;
      try
        Ok := Assemble(Lines[I], At, Asm_) and (Length(Asm_) > 0);
      except
        Ok := False;
      end;
      if not Ok then
        raise EToolError.CreateTool('invalid_argument', 'Cannot assemble "' + CleanText(Lines[I], 80) + '"',
          'Use Cheat Engine syntax: numbers are hex');
      SetLength(New_, Length(New_) + Length(Asm_));
      Move(Asm_[0], New_[Length(New_) - Length(Asm_)], Length(Asm_));
      Inc(At, Length(Asm_));
    end;
  end
  else if not TryParseByteList(Bytes, False, New_, Mask) then
    raise EToolError.CreateTool('invalid_argument', 'bytes must be hex bytes such as "90 90"');
  if (Length(New_) = 0) or (Length(New_) > MAX_PATCH) then
    raise EToolError.CreateTool('invalid_argument', 'A patch is 1 to ' + IntToStr(MAX_PATCH) + ' bytes');

  // fill to the end of the last instruction touched, so that nothing runs half an instruction
  Total := Length(New_);
  if NopFill and (ProcessHandler.SystemArchitecture = archX86) then
  begin
    D := TDisassembler.Create;
    try
      At := A;
      Covered := 0;
      while Covered < Length(New_) do
      begin
        D.disassemble(At, Description);
        if At <= A + PtrUInt(Covered) then Break;
        Covered := At - A;
      end;
      if Covered > Total then Total := Covered;
    finally
      D.Free;
    end;
    I := Length(New_);
    SetLength(New_, Total);
    while I < Total do
    begin
      New_[I] := $90;
      Inc(I);
    end;
  end;

  Old := ReadBytes(A, Length(New_));
  if Expected <> '' then
  begin
    if not TryParseByteList(Expected, False, Want, Mask) then
      raise EToolError.CreateTool('invalid_argument', 'expected must be hex bytes');
    if (Length(Want) > Length(Old)) or not CompareMem(@Want[0], @Old[0], Length(Want)) then
      raise EToolError.CreateTool('conflict', 'The code is not the expected one; nothing was written',
        'Current bytes: ' + BytesText(Old));
  end;
  Before := Listing(A, Length(New_));
  try
    WriteBytes(A, New_, True);
  except
    Before.Free;
    raise;
  end;
  C := TByteChange.Create;
  C.Kind := 'patch';
  C.Tier := mtControl;
  C.Code := True;
  C.Address := A;
  C.OldBytes := Old;
  C.NewBytes := New_;
  C.Summary := 'patched ' + IntToStr(Length(New_)) + ' bytes at ' + AddressText(A);
  AddChange(C);
  Ctx.ChangeId := C.Id;
  Ctx.Summary := C.Summary;
  Output := TJSONObject.Create(['change_id', C.Id, 'address', AddressText(A), 'module_offset', ModuleOffset(A),
    'old_bytes', BytesText(Old), 'new_bytes', BytesText(New_)]);
  Output.Add('before', Before);
  Output.Add('after', Listing(A, Length(New_)));
end;

{ ---- generation --------------------------------------------------------------------------------------- }

procedure TGenerateWork.Execute;
var
  A: PtrUInt;
  List: TStringList;
  Far: Boolean;
begin
  A := ResolveAddress(Expr);
  Far := ProcessHandler.is64Bit and (FindFreeBlockForRegion(A, 4096) = nil);
  List := TStringList.Create;
  try
    // the generators fill these sections; only the AOB one would add them itself
    List.Add('[ENABLE]');
    List.Add('');
    List.Add('[DISABLE]');
    List.Add('');
    try
      if Kind = 'aob' then GenerateAOBInjectionScript(List, IntToHex(A, 1), SymbolName, 10, Far)
      else if Kind = 'full' then GenerateFullInjectionScript(List, IntToHex(A, 1), 10, Far)
      else GenerateCodeInjectionScript(List, IntToHex(A, 1), Far);
    except
      on E: Exception do
        raise EToolError.CreateTool('invalid_address', 'Cannot generate a script here: ' + E.Message);
    end;
    Output := TJSONObject.Create(['address', AddressText(A), 'kind', Kind, 'script', List.Text]);
    Output.Add('next_step', 'Add your code after the newmem label, then aa_check and aa_enable');
    Ctx.Summary := Kind + ' injection at ' + AddressText(A);
  finally
    List.Free;
  end;
end;

{ ---- memory, pause, symbols ---------------------------------------------------------------------------- }

procedure TMemoryWork.Execute;
var
  C: TAllocationChange;
  P: TPauseChange;
  S: TSymbolChange;
  A, Preferred: PtrUInt;
  Block: Pointer;
  I: Integer;
  Found: TAIChange;
  Why: string;
begin
  if Action = 'allocate' then
  begin
    Preferred := 0;
    if Near <> '' then
    begin
      Preferred := ResolveAddress(Near);
      Preferred := PtrUInt(FindFreeBlockForRegion(Preferred, Size));
      if Preferred = 0 then raise EToolError.CreateTool('write_failed', 'No free memory close enough to ' + Near);
    end;
    Block := VirtualAllocEx(processhandle, Pointer(Preferred), Size, MEM_COMMIT or MEM_RESERVE, PAGE_EXECUTE_READWRITE);
    if Block = nil then raise EToolError.CreateTool('write_failed', 'Allocation failed: ' + SysErrorMessage(GetLastError));
    C := TAllocationChange.Create;
    C.Kind := 'alloc';
    C.Tier := mtControl;
    C.Address := PtrUInt(Block);
    C.Size := Size;
    C.Summary := 'allocated ' + IntToStr(Size) + ' bytes at ' + AddressText(C.Address);
    AddChange(C);
    Ctx.ChangeId := C.Id;
    Ctx.Summary := C.Summary;
    Output := TJSONObject.Create(['address', AddressText(C.Address), 'size', Size, 'protection', 'RWX', 'change_id', C.Id]);
  end
  else if Action = 'free' then
  begin
    A := ResolveAddress(Expr);
    Found := nil;
    for I := ChangeCount - 1 downto 0 do
      if (ChangeAt(I) is TAllocationChange) and not ChangeAt(I).Undone and (TAllocationChange(ChangeAt(I)).Address = A) then
      begin
        Found := ChangeAt(I);
        Break;
      end;
    if Found = nil then
      raise EToolError.CreateTool('not_found', 'Only memory from allocate_memory can be freed', 'See list_changes');
    UndoChange(Found, False);
    Ctx.ChangeId := Found.Id;
    Output := TJSONObject.Create(['freed', AddressText(A)]);
  end
  else if Action = 'pause' then
  begin
    if not Assigned(ntSuspendProcess) then raise EToolError.CreateTool('engine_error', 'Suspending is not available');
    P := TPauseChange.Create;
    // PROCESS_SUSPEND_RESUME
    P.Handle := Windows.OpenProcess($0800, False, ProcessHandler.processid);
    if P.Handle = 0 then
    begin
      P.Free;
      raise EToolError.CreateTool('engine_error', 'Windows refused to suspend the process');
    end;
    ntSuspendProcess(P.Handle);
    P.Kind := 'pause';
    P.Tier := mtControl;
    P.Summary := 'paused the process';
    AddChange(P);
    Ctx.ChangeId := P.Id;
    Output := TJSONObject.Create(['paused', True, 'change_id', P.Id]);
  end
  else if Action = 'resume' then
  begin
    A := 0;
    for I := ChangeCount - 1 downto 0 do
    begin
      Found := ChangeAt(I);
      if (Found is TPauseChange) and not Found.Undone and (Found.PID = ProcessHandler.processid) then
      begin
        UndoChange(Found, True);
        Inc(A);
      end;
    end;
    if A = 0 then raise EToolError.CreateTool('conflict', 'The process was not paused by pause_process');
    Output := TJSONObject.Create(['paused', False]);
  end
  else
  begin
    if not CheckSymbolName(Name) then
      raise EToolError.CreateTool('invalid_argument', 'A symbol name is letters, digits, _ and dots, starting with a letter');
    if symhandler.GetUserdefinedSymbolByName(Name) <> 0 then
      raise EToolError.CreateTool('conflict', Name + ' already exists');
    if not CheckAddressExpression(Expr, Why) then raise EToolError.CreateTool('invalid_address', Why);
    A := ResolveAddress(Expr);
    symhandler.AddUserdefinedSymbol(Expr, Name);
    S := TSymbolChange.Create;
    S.Kind := 'symbol';
    S.Tier := mtModify;
    S.Name := Name;
    S.Summary := 'registered symbol ' + Name + ' = ' + CleanText(Expr, 60);
    AddChange(S);
    Ctx.ChangeId := S.Id;
    Output := TJSONObject.Create(['name', Name, 'address', AddressText(A), 'change_id', S.Id]);
  end;
end;

{ ---- handlers ------------------------------------------------------------------------------------------- }

function ScriptWork(Ctx: TMCPCallContext; const Action: string): TJSONObject;
var
  W: TScriptWork;
begin
  W := TScriptWork.Create(Ctx, mtControl);
  W.Action := Action;
  W.Script := Ctx.Str('script');
  W.Handle := Ctx.Str('handle');
  Result := Perform(W, 30000);
end;

function DoAACheck(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := ScriptWork(Ctx, 'check');
end;

function DoAAEnable(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := ScriptWork(Ctx, 'enable');
end;

function DoAADisable(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := ScriptWork(Ctx, 'disable');
end;

function DoPatch(Ctx: TMCPCallContext): TJSONObject;
var
  W: TPatchWork;
  I: Integer;
begin
  if Ctx.Has('instructions') = Ctx.Has('bytes') then
    raise EToolError.CreateTool('invalid_argument', 'Give either instructions or bytes');
  W := TPatchWork.Create(Ctx, mtControl);
  W.Expr := Ctx.Str('address');
  W.Bytes := Ctx.Str('bytes');
  W.Expected := Ctx.Str('expected');
  W.NopFill := Ctx.Bool('nop_fill', True);
  if Ctx.Has('instructions') then
  begin
    W.Lines := TStringList.Create;
    for I := 0 to Ctx.Arr('instructions').Count - 1 do W.Lines.Add(Ctx.Arr('instructions').Strings[I]);
  end;
  Result := Perform(W);
end;

function DoGenerate(Ctx: TMCPCallContext): TJSONObject;
var
  W: TGenerateWork;
begin
  W := TGenerateWork.Create(Ctx, mtControl);
  W.Expr := Ctx.Str('address');
  W.Kind := Ctx.Str('kind', 'aob');
  W.SymbolName := Ctx.Str('symbol', 'INJECT');
  if not CheckSymbolName(W.SymbolName) then
  begin
    W.Free;
    raise EToolError.CreateTool('invalid_argument', 'symbol must be a plain name');
  end;
  Result := Perform(W, 30000);
end;

function MemoryWork(Ctx: TMCPCallContext; const Action: string; Tier: TMCPTier): TJSONObject;
var
  W: TMemoryWork;
begin
  W := TMemoryWork.Create(Ctx, Tier);
  W.Action := Action;
  W.Near := Ctx.Str('near');
  W.Expr := Ctx.Str('address');
  W.Name := Ctx.Str('name');
  W.Size := Ctx.Int('size', 4096);
  Result := Perform(W);
end;

function DoAllocate(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := MemoryWork(Ctx, 'allocate', mtControl);
end;

function DoFree(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := MemoryWork(Ctx, 'free', mtControl);
end;

function DoPause(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := MemoryWork(Ctx, 'pause', mtControl);
end;

function DoResume(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := MemoryWork(Ctx, 'resume', mtControl);
end;

function DoRegisterSymbol(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := MemoryWork(Ctx, 'symbol', mtModify);
end;

procedure RegisterCodeTools;
const
  ScriptArg = '"script":{"type":"string","maxLength":65536}';
begin
  RegisterTool('aa_check', 'Check a script', 'code', mtControl, [tfReadOnly, tfOpenWorld],
    'Assembles both sections of an Auto Assembler script without changing the process. {tier}The script ' +
    'level is also needed for Lua or file directives. See rageengine://docs/auto-assembler.',
    Schema(ScriptArg, 'script'), @DoAACheck);
  RegisterTool('aa_enable', 'Enable a script', 'code', mtControl, [tfDestructive, tfOpenWorld],
    'Runs the [ENABLE] section (injections, allocations, symbols) and returns a handle for aa_disable. ' +
    'Both sections are required. {tier}Lua or file directives also need script.',
    Schema(ScriptArg, 'script'), @DoAAEnable);
  RegisterTool('aa_disable', 'Disable a script', 'code', mtControl, [tfIdempotent],
    'Runs the [DISABLE] section of a script enabled by aa_enable. {tier}Same as undo_change on it.',
    Schema('"handle":{"type":"string","maxLength":32}', 'handle'), @DoAADisable);
  RegisterTool('patch_code', 'Patch code', 'code', mtControl, [tfDestructive, tfOpenWorld],
    'Replaces instructions with new instructions or bytes, filling the rest of the last instruction with ' +
    'NOPs. Returns old and new code. {tier}Undo with undo_change. expected guards against stale addresses.',
    Schema(AddressSchema + ',"instructions":{"type":"array","minItems":1,"maxItems":64,"items":{"type":"string","maxLength":200}},' +
      '"bytes":{"type":"string","maxLength":2048},"expected":{"type":"string","maxLength":2048},' +
      '"nop_fill":{"type":"boolean"}', 'address'), @DoPatch);
  RegisterTool('aa_generate_injection', 'Generate an injection script', 'code', mtControl, [tfReadOnly, tfOpenWorld],
    'Writes the Auto Assembler template for injecting code at an instruction: aob (finds it again after ' +
    'updates), code (fixed address) or full (restores many bytes). {tier}Edit it, then aa_check.',
    Schema(AddressSchema + ',"kind":{"type":"string","enum":["aob","code","full"]},' +
      '"symbol":{"type":"string","maxLength":32}', 'address'), @DoGenerate);
  RegisterTool('allocate_memory', 'Allocate memory', 'code', mtControl, [],
    'Reserves executable memory in the process, optionally within jump range of near. {tier}Free it with ' +
    'free_memory.', Schema('"size":{"type":"integer","minimum":1,"maximum":1048576},"near":{"type":"string","maxLength":512}'),
    @DoAllocate);
  RegisterTool('free_memory', 'Free memory', 'code', mtControl, [tfDestructive],
    'Frees memory that allocate_memory returned. {tier}', Schema(AddressSchema, 'address'), @DoFree);
  RegisterTool('pause_process', 'Pause the process', 'code', mtControl, [],
    'Suspends every thread of the process until resume_process (or the end of your access). {tier}',
    Schema(''), @DoPause);
  RegisterTool('resume_process', 'Resume the process', 'code', mtControl, [tfIdempotent],
    'Resumes after pause_process. {tier}', Schema(''), @DoResume);
  RegisterTool('register_symbol', 'Register a symbol', 'code', mtModify, [],
    'Names an address so that expressions and scripts can use it. {tier}Undo with undo_change.',
    Schema('"name":{"type":"string","maxLength":64},' + AddressSchema, 'name,address'), @DoRegisterSymbol);
end;

end.
