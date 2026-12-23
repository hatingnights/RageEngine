unit mcptools_memory;

{ Tools that read the granted process: information, modules, regions, addresses, memory, code,
  symbols and structures. All need "inspect". }

{$mode objfpc}{$H+}

interface

procedure RegisterMemoryTools;

implementation

uses
  Windows, Classes, commonTypeDefs, SysUtils, Math, fpjson,
  mcpcore, mcpsafety, mcpaccess, mcpprotocol, mcpengine,
  NewKernelHandler, ProcessHandlerUnit, symbolhandler, symbolhandlerstructs,
  disassembler, LastDisassembleData, Assemblerunit, StructuresFrm2;

const
  DUMP_PAGE = 4096;        // bytes per reply of read_memory

type
  TInfoWork = class(TTargetWork)
    procedure Execute; override;
  end;

  TModulesWork = class(TTargetWork)
    Filter: string;
    Offset, Limit: Integer;
    procedure Execute; override;
  end;

  TRegionsWork = class(TTargetWork)
    StartText, StopText, Kind, Module: string;
    Offset, Limit: Integer;
    procedure Execute; override;
  end;

  TResolveWork = class(TTargetWork)
    Expr: string;
    procedure Execute; override;
  end;

  TReadWork = class(TTargetWork)
    Expr: string;
    Size, Offset: Integer;
    HasKind: Boolean;
    Kind: TValueKind;
    procedure Execute; override;
  end;

  TValuesWork = class(TTargetWork)
    Items: TJSONArray;     // a copy owned by the work
    destructor Destroy; override;
    procedure Execute; override;
  end;

  TDisasmWork = class(TTargetWork)
    Expr: string;
    Count, Before: Integer;
    procedure Execute; override;
  end;

  TAssembleWork = class(TTargetWork)
    Expr: string;
    Lines: TStringList;
    destructor Destroy; override;
    procedure Execute; override;
  end;

  TSymbolsWork = class(TTargetWork)
    Query, Module: string;
    Offset, Limit: Integer;
    procedure Execute; override;
  end;

  TSnapshotWork = class(TTargetWork)
    Expr, Name, Note: string;
    Size: Integer;
    procedure Execute; override;
  end;

  TDissectWork = class(TTargetWork)
    Expressions: TStringList;
    Size: Integer;
    OnlyDifferences: Boolean;
    destructor Destroy; override;
    procedure Execute; override;
  end;

{ ---- modules ------------------------------------------------------------------------------------- }

function ModuleJson(const M: TModuleRow): TJSONObject;
begin
  Result := TJSONObject.Create(['name', M.Name, 'base', AddressText(M.Base), 'size', Int64(M.Size),
    'path', M.Path]);
end;

procedure TInfoWork.Execute;
var
  T: TProcessIdentity;
  Rows: TModuleRows;
  Arch: string;
begin
  T := Access.Target;
  Rows := ModuleRows(T.PID);
  if ProcessHandler.SystemArchitecture = archArm then
  begin
    if ProcessHandler.is64Bit then Arch := 'arm64' else Arch := 'arm';
  end
  else if ProcessHandler.is64Bit then Arch := 'x86_64'
  else Arch := 'x86';
  Output := IdentityJson(T);
  Output.Add('architecture', Arch);
  Output.Add('pointer_size', ProcessHandler.pointersize);
  Output.Add('module_count', Length(Rows));
  if Length(Rows) > 0 then Output.Add('main_module', ModuleJson(Rows[0]));
  Output.Add('granted_levels', TiersJson(Access.Tiers));
end;

procedure TModulesWork.Execute;
var
  Rows: TModuleRows;
  I, Seen: Integer;
  Items: TJSONArray;
begin
  Rows := ModuleRows(Access.Target.PID);
  Items := TJSONArray.Create;
  Seen := 0;
  for I := 0 to High(Rows) do
  begin
    if (Filter <> '') and (Pos(Filter, LowerCase(Rows[I].Name)) = 0) then Continue;
    Inc(Seen);
    if (Seen > Offset) and (Items.Count < Limit) then Items.Add(ModuleJson(Rows[I]));
  end;
  Output := TJSONObject.Create;
  Output.Add('modules', Items);
  Output.Add('total', Seen);
  AddNextCursor(Output, Offset + Items.Count, Seen);
  Ctx.Summary := IntToStr(Seen) + ' modules';
end;

{ ---- regions -------------------------------------------------------------------------------------- }

function RegionType(T: DWORD): string;
begin
  case T of
    MEM_IMAGE: Result := 'image';
    MEM_MAPPED: Result := 'mapped';
  else
    Result := 'private';
  end;
end;

procedure TRegionsWork.Execute;
var
  M: TMemoryBasicInformation;
  A, Stop, Base: PtrUInt;
  Rows: TModuleRows;
  I, Seen: Integer;
  Items: TJSONArray;
  Item: TJSONObject;
  P: DWORD;
  Keep: Boolean;

  function ModuleName(At: PtrUInt): string;
  var
    K: Integer;
  begin
    Result := '';
    for K := 0 to High(Rows) do
      if (At >= Rows[K].Base) and (At < Rows[K].Base + Rows[K].Size) then Exit(Rows[K].Name);
  end;

begin
  Rows := ModuleRows(Access.Target.PID);
  A := 0;
  Stop := High(PtrUInt) shr 1;
  if StartText <> '' then A := ResolveAddress(StartText);
  if StopText <> '' then Stop := ResolveAddress(StopText);
  if Module <> '' then
  begin
    I := 0;
    while (I <= High(Rows)) and not SameText(Rows[I].Name, Module) do Inc(I);
    if I > High(Rows) then raise EToolError.CreateTool('not_found', 'No such module: ' + Module, 'Use list_modules');
    A := Rows[I].Base;
    Stop := Rows[I].Base + Rows[I].Size;
  end;
  Items := TJSONArray.Create;
  Seen := 0;
  FillChar(M, SizeOf(M), 0);
  while (A < Stop) and (VirtualQueryEx(processhandle, Pointer(A), M, SizeOf(M)) <> 0) do
  begin
    Base := PtrUInt(M.BaseAddress);
    if M.State = MEM_COMMIT then
    begin
      P := M.Protect and $FF;
      Keep := M.Protect and PAGE_GUARD = 0;
      case Kind of
        'writable': Keep := Keep and ((P = PAGE_READWRITE) or (P = PAGE_WRITECOPY) or (P = PAGE_EXECUTE_READWRITE) or (P = PAGE_EXECUTE_WRITECOPY));
        'executable': Keep := Keep and ((P = PAGE_EXECUTE) or (P = PAGE_EXECUTE_READ) or (P = PAGE_EXECUTE_READWRITE) or (P = PAGE_EXECUTE_WRITECOPY));
        'readable': Keep := Keep and (P <> PAGE_NOACCESS) and (P <> PAGE_EXECUTE);
      else
        Keep := True;
      end;
      if Keep then
      begin
        Inc(Seen);
        if (Seen > Offset) and (Items.Count < Limit) then
        begin
          Item := TJSONObject.Create(['base', AddressText(Base), 'size', Int64(M.RegionSize),
            'protection', ProtectionText(M.Protect), 'type', RegionType(M._Type)]);
          if M._Type = MEM_IMAGE then Item.Add('module', ModuleName(Base));
          Items.Add(Item);
        end;
      end;
    end;
    if Base + M.RegionSize <= A then Break;
    A := Base + M.RegionSize;
  end;
  Output := TJSONObject.Create;
  Output.Add('regions', Items);
  Output.Add('total', Seen);
  AddNextCursor(Output, Offset + Items.Count, Seen);
  Ctx.Summary := IntToStr(Seen) + ' regions';
end;

{ ---- resolve and read ------------------------------------------------------------------------------ }

procedure TResolveWork.Execute;
var
  A: PtrUInt;
  Steps: TJSONArray;
begin
  Steps := TJSONArray.Create;
  try
    A := ResolveAddress(Expr, Steps);
    Output := TJSONObject.Create;
    Output.Add('address', AddressText(A));
    Output.Add('module_offset', ModuleOffset(A));
    Output.Add('symbol', SymbolAt(A));
    Output.Add('protection', RegionText(A));
    Output.Add('static', ModuleOffset(A) <> '');
    if Steps.Count > 0 then
    begin
      Output.Add('pointer_chain', Steps);
      Steps := nil;
    end;
    Ctx.Summary := AddressText(A);
  finally
    Steps.Free;
  end;
end;

procedure TReadWork.Execute;
var
  A: PtrUInt;
  B, Page: TBytes;
  Got, Start, I, J, N, Step: Integer;
  Dump, Line, Text: string;
  Values: TJSONArray;
  First: TJSONObject;
begin
  A := ResolveAddress(Expr);
  Start := Offset;
  if Start >= Size then raise EToolError.CreateTool('invalid_argument', 'cursor is past the requested size');
  N := Min(DUMP_PAGE, Size - Start);
  Page := ReadAvailable(A + PtrUInt(Start), N);
  Got := Length(Page);
  if Got = 0 then
    raise EToolError.CreateTool('read_failed', 'Cannot read ' + AddressText(A + PtrUInt(Start)),
      'Check the address with resolve_address or list_memory_regions');
  Output := TJSONObject.Create;
  Output.Add('address', AddressText(A + PtrUInt(Start)));
  Output.Add('module_offset', ModuleOffset(A + PtrUInt(Start)));
  Output.Add('bytes_read', Got);
  if Got < N then Output.Add('partial', True);
  Dump := '';
  I := 0;
  while I < Got do
  begin
    Line := '+' + IntToHex(Start + I, 4) + ' ';
    Text := '';
    for J := 0 to 15 do
      if I + J < Got then
      begin
        Line := Line + ' ' + IntToHex(Page[I + J], 2);
        if (Page[I + J] >= 32) and (Page[I + J] < 127) then Text := Text + Chr(Page[I + J])
        else Text := Text + '.';
      end
      else
        Line := Line + '   ';
    Dump := Dump + Line + '  ' + Text + #10;
    Inc(I, 16);
  end;
  Output.Add('dump', Dump);
  if HasKind then
  begin
    Values := TJSONArray.Create;
    Step := ValueKindSize(Kind);
    if Step = 0 then
      Values.Add(ValueJson(Page, Kind))
    else
    begin
      I := 0;
      while (I + Step <= Got) and (Values.Count < 256) do
      begin
        Values.Add(ValueJson(Page, Kind, I));
        Inc(I, Step);
      end;
    end;
    Output.Add('type', ValueKindNames[Kind]);
    Output.Add('values', Values);
  end
  else
  begin
    First := TJSONObject.Create;
    B := Copy(Page, 0, 8);
    if Length(B) >= 4 then
    begin
      First.Add('i32', ValueJson(B, vkI32));
      First.Add('f32', ValueJson(B, vkF32));
    end;
    if Length(B) >= 8 then
    begin
      First.Add('i64', ValueJson(B, vkI64));
      First.Add('f64', ValueJson(B, vkF64));
    end;
    Output.Add('first_value_as', First);
  end;
  AddNextCursor(Output, Start + N, Size);
  if (Got < N) and (Output.Find('next_cursor') <> nil) then
  begin
    Output.Delete('next_cursor');
    Output.Delete('truncated');
  end;
  Ctx.Summary := IntToStr(Got) + ' bytes at ' + AddressText(A);
end;

destructor TValuesWork.Destroy;
begin
  Items.Free;
  inherited Destroy;
end;

procedure TValuesWork.Execute;
var
  I, Len: Integer;
  Item, Row: TJSONObject;
  Rows: TJSONArray;
  Kind: TValueKind;
  A: PtrUInt;
  B: TBytes;
begin
  Rows := TJSONArray.Create;
  for I := 0 to Items.Count - 1 do
  begin
    Item := Items.Objects[I];
    Row := TJSONObject.Create;
    Row.Add('address', Item.Get('address', ''));
    try
      if not TryValueKind(Item.Get('type', 'i32'), Kind) then
        raise EToolError.CreateTool('invalid_argument', 'Unknown type');
      A := ResolveAddress(Item.Get('address', ''));
      Row.Add('resolved', AddressText(A));
      Len := ValueKindSize(Kind);
      if Len = 0 then
      begin
        Len := Item.Get('length', 32);
        if Kind = vkUtf16 then Len := Len * 2;
      end;
      if ValueKindSize(Kind) = 0 then B := ReadAvailable(A, Len) else B := ReadBytes(A, Len);
      if Length(B) = 0 then raise EToolError.CreateTool('read_failed', 'Cannot read this address');
      Row.Add('value', ValueJson(B, Kind));
    except
      on E: EToolError do Row.Add('error', E.Message);
    end;
    Rows.Add(Row);
  end;
  Output := TJSONObject.Create;
  Output.Add('values', Rows);
  Ctx.Summary := IntToStr(Rows.Count) + ' values';
end;

{ ---- code ------------------------------------------------------------------------------------------ }

procedure TDisasmWork.Execute;
var
  D: TDisassembler;
  A, At: PtrUInt;
  I: Integer;
  Items: TJSONArray;
  Item: TJSONObject;
  Description, Text: string;
  L: TLastDisassembleData;
  B: TBytes;
  Probe: Byte;
  Done: PtrUInt;
begin
  A := ResolveAddress(Expr);
  Done := 0;
  if not ReadProcessMemory(processhandle, Pointer(A), @Probe, 1, Done) then
    raise EToolError.CreateTool('read_failed', 'Cannot read code at ' + AddressText(A));
  D := TDisassembler.Create;
  Items := TJSONArray.Create;
  try
    D.showsymbols := True;
    D.showmodules := True;
    for I := 1 to Before do A := previousopcode(A, D);
    At := A;
    for I := 1 to Count + Before do
    begin
      Item := TJSONObject.Create(['address', AddressText(At)]);
      Text := ModuleOffset(At);
      if Text <> '' then Item.Add('module_offset', Text);
      D.disassemble(At, Description);
      L := D.LastDisassembleData;
      SetLength(B, Length(L.Bytes));
      if Length(B) > 0 then Move(L.Bytes[0], B[0], Length(B));
      Item.Add('bytes', BytesText(B));
      Text := Trim(L.prefix + ' ' + L.opcode);
      if L.parameters <> '' then Text := Text + ' ' + L.parameters;
      Item.Add('instruction', Text);
      Items.Add(Item);
      if Length(B) = 0 then Break;
    end;
    Output := TJSONObject.Create;
    Output.Add('instructions', Items);
    Items := nil;
    Output.Add('next_address', AddressText(At));
    Ctx.Summary := IntToStr(Count + Before) + ' instructions at ' + AddressText(A);
  finally
    Items.Free;
    D.Free;
  end;
end;

destructor TAssembleWork.Destroy;
begin
  Lines.Free;
  inherited Destroy;
end;

procedure TAssembleWork.Execute;
var
  A, At: PtrUInt;
  I: Integer;
  Bytes: TAssemblerBytes;
  B, All: TBytes;
  Items: TJSONArray;
  Done: Boolean;
  Why: string;
begin
  A := ResolveAddress(Expr);
  At := A;
  Items := TJSONArray.Create;
  All := nil;
  try
    for I := 0 to Lines.Count - 1 do
    begin
      Bytes := nil;
      Why := '';
      try
        Done := Assemble(Lines[I], At, Bytes) and (Length(Bytes) > 0);
      except
        on E: Exception do
        begin
          Done := False;
          Why := ': ' + E.Message;
        end;
      end;
      if not Done then
        raise EToolError.CreateTool('invalid_argument', 'Cannot assemble "' + Lines[I] + '"' + Why,
          'Use Cheat Engine syntax: numbers are hex, #10 is decimal');
      SetLength(B, Length(Bytes));
      Move(Bytes[0], B[0], Length(B));
      Items.Add(TJSONObject.Create(['address', AddressText(At), 'instruction', Lines[I], 'bytes', BytesText(B)]));
      SetLength(All, Length(All) + Length(B));
      Move(B[0], All[Length(All) - Length(B)], Length(B));
      Inc(At, Length(B));
    end;
    Output := TJSONObject.Create;
    Output.Add('instructions', Items);
    Items := nil;
    Output.Add('bytes', BytesText(All));
    Output.Add('size', Length(All));
    Ctx.Summary := IntToStr(Length(All)) + ' bytes';
  finally
    Items.Free;
  end;
end;

{ ---- symbols ---------------------------------------------------------------------------------------- }

procedure TSymbolsWork.Execute;
var
  Rows: TModuleRows;
  I, J, Seen: Integer;
  List: TStringList;
  Items: TJSONArray;
  Needle: string;
  More: Boolean;
begin
  Rows := ModuleRows(Access.Target.PID);
  Needle := LowerCase(Query);
  Items := TJSONArray.Create;
  List := TStringList.Create;
  Seen := 0;
  More := False;
  try
    for I := 0 to High(Rows) do
    begin
      if (Module <> '') and not SameText(Rows[I].Name, Module) then Continue;
      symhandler.GetSymbolList(Rows[I].Base, List);
      for J := 0 to List.Count - 1 do
        if Pos(Needle, LowerCase(List[J])) > 0 then
        begin
          Inc(Seen);
          if Seen <= Offset then Continue;
          if Items.Count >= Limit then
          begin
            More := True;
            Break;
          end;
          Items.Add(TJSONObject.Create(['name', CleanText(List[J], 200), 'module', Rows[I].Name,
            'address', AddressText(PtrUInt(List.Objects[J]))]));
        end;
      if More then Break;
    end;
    Output := TJSONObject.Create;
    Output.Add('symbols', Items);
    Items := nil;
    if More then
    begin
      Output.Add('truncated', True);
      Output.Add('next_cursor', IntToStr(Offset + Limit));
    end;
    if not symhandler.isloaded then Output.Add('symbols_still_loading', True);
    Ctx.Summary := IntToStr(Seen) + ' symbols';
  finally
    Items.Free;
    List.Free;
  end;
end;

{ ---- structures and snapshots ------------------------------------------------------------------------ }

procedure TSnapshotWork.Execute;
var
  A: PtrUInt;
  B: TBytes;
  Id: Integer;
  Err: string;
begin
  A := ResolveAddress(Expr);
  B := ReadBytes(A, Size);
  Id := Core.AddSnapshot(Name, Note, B, Err);
  if Id = 0 then raise EToolError.CreateTool('invalid_argument', Err);
  Output := TJSONObject.Create(['id', Id, 'address', AddressText(A), 'size', Size, 'sha1', SHA1Hex(B)]);
  Ctx.Summary := 'snapshot ' + IntToStr(Id);
end;

destructor TDissectWork.Destroy;
begin
  Expressions.Free;
  inherited Destroy;
end;

function FieldKind(V: TVariableType; out Kind: TValueKind): Boolean;
begin
  Result := True;
  case V of
    vtByte: Kind := vkU8;
    vtWord: Kind := vkU16;
    vtDword: Kind := vkI32;
    vtQword: Kind := vkI64;
    vtSingle: Kind := vkF32;
    vtDouble: Kind := vkF64;
    vtString: Kind := vkUtf8;
    vtUnicodeString: Kind := vkUtf16;
    vtPointer: Kind := vkU64;
  else
    Kind := vkBytes;
    Result := False;
  end;
end;

procedure TDissectWork.Execute;
var
  S: TDissectedStruct;
  Base: array of PtrUInt;
  Data: array of TBytes;
  I, J, Size_, Count: Integer;
  E: TStructelement;
  Items, Values: TJSONArray;
  Row: TJSONObject;
  Kind: TValueKind;
  Differs: Boolean;
  Field: TBytes;
  First: string;
  V: TJSONData;
  P: PtrUInt;
  TypeName: string;
begin
  SetLength(Base, Expressions.Count);
  SetLength(Data, Expressions.Count);
  for I := 0 to Expressions.Count - 1 do
  begin
    Base[I] := ResolveAddress(Expressions[I]);
    Data[I] := ReadAvailable(Base[I], Size);
    if Length(Data[I]) = 0 then
      raise EToolError.CreateTool('read_failed', 'Cannot read ' + AddressText(Base[I]));
  end;
  S := TDissectedStruct.create('mcp');
  Items := TJSONArray.Create;
  try
    S.autoGuessStruct(Base[0], 0, Size);
    Count := 0;
    for I := 0 to S.count - 1 do
    begin
      E := S[I];
      Size_ := E.Bytesize;
      if (Size_ <= 0) or (E.Offset >= Size) then Continue;
      if not FieldKind(E.VarType, Kind) then Kind := vkBytes;
      TypeName := ValueKindNames[Kind];
      if E.VarType = vtPointer then TypeName := 'pointer';
      Values := TJSONArray.Create;
      Differs := False;
      First := '';
      for J := 0 to High(Base) do
      begin
        if E.Offset + Size_ > Length(Data[J]) then
        begin
          Values.Add(TJSONNull.Create);
          Continue;
        end;
        Field := Copy(Data[J], E.Offset, Size_);
        if E.VarType = vtPointer then
        begin
          P := 0;
          Move(Field[0], P, Min(Length(Field), SizeOf(P)));
          if ModuleOffset(P) <> '' then V := TJSONString.Create(ModuleOffset(P))
          else V := TJSONString.Create(AddressText(P));
        end
        else
          V := ValueJson(Field, Kind);
        if J = 0 then First := BytesText(Field)
        else if BytesText(Field) <> First then Differs := True;
        Values.Add(V);
      end;
      if OnlyDifferences and not Differs then
      begin
        Values.Free;
        Continue;
      end;
      Row := TJSONObject.Create(['offset', E.Offset, 'type', TypeName, 'size', Size_]);
      if E.Name <> '' then Row.Add('name', E.Name);
      if Length(Base) = 1 then
      begin
        Row.Add('value', Values.Items[0].Clone);
        Values.Free;
      end
      else
      begin
        Row.Add('values', Values);
        Row.Add('differs', Differs);
      end;
      Items.Add(Row);
      Inc(Count);
      if Count >= 300 then Break;
    end;
    Output := TJSONObject.Create;
    Output.Add('address', AddressText(Base[0]));
    Output.Add('size', Size);
    Output.Add('fields', Items);
    Items := nil;
    Output.Add('note', 'Field types are guesses from the current values');
    Ctx.Summary := IntToStr(Count) + ' fields';
  finally
    Items.Free;
    S.Free;
  end;
end;

{ ---- handlers -------------------------------------------------------------------------------------- }

function DoProcessInfo(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Perform(TInfoWork.Create(Ctx, mtInspect));
end;

function DoListModules(Ctx: TMCPCallContext): TJSONObject;
var
  W: TModulesWork;
begin
  W := TModulesWork.Create(Ctx, mtInspect);
  W.Filter := LowerCase(Ctx.Str('filter'));
  W.Offset := PageOffset(Ctx);
  W.Limit := PageLimit(Ctx, 100, 200);
  Result := Perform(W);
end;

function DoListRegions(Ctx: TMCPCallContext): TJSONObject;
var
  W: TRegionsWork;
begin
  W := TRegionsWork.Create(Ctx, mtInspect);
  W.StartText := Ctx.Str('start');
  W.StopText := Ctx.Str('end');
  W.Kind := Ctx.Str('kind', 'all');
  W.Module := Ctx.Str('module');
  W.Offset := PageOffset(Ctx);
  W.Limit := PageLimit(Ctx, 100, 300);
  Result := Perform(W, 30000);
end;

function DoResolve(Ctx: TMCPCallContext): TJSONObject;
var
  W: TResolveWork;
begin
  W := TResolveWork.Create(Ctx, mtInspect);
  W.Expr := Ctx.Str('address');
  Result := Perform(W);
end;

function DoReadMemory(Ctx: TMCPCallContext): TJSONObject;
var
  W: TReadWork;
begin
  W := TReadWork.Create(Ctx, mtInspect);
  W.Expr := Ctx.Str('address');
  W.Size := Ctx.Int('size', 256);
  W.Offset := PageOffset(Ctx);
  W.HasKind := Ctx.Has('type');
  if W.HasKind then W.Kind := KindArgument(Ctx);
  Result := Perform(W);
end;

function DoReadValues(Ctx: TMCPCallContext): TJSONObject;
var
  W: TValuesWork;
begin
  W := TValuesWork.Create(Ctx, mtInspect);
  W.Items := TJSONArray(Ctx.Arr('items').Clone);
  Result := Perform(W);
end;

function DoDisassemble(Ctx: TMCPCallContext): TJSONObject;
var
  W: TDisasmWork;
begin
  W := TDisasmWork.Create(Ctx, mtInspect);
  W.Expr := Ctx.Str('address');
  W.Count := Ctx.Int('count', 20);
  W.Before := Ctx.Int('before', 0);
  Result := Perform(W);
end;

function DoAssemble(Ctx: TMCPCallContext): TJSONObject;
var
  W: TAssembleWork;
  I: Integer;
begin
  W := TAssembleWork.Create(Ctx, mtInspect);
  W.Expr := Ctx.Str('address');
  W.Lines := TStringList.Create;
  for I := 0 to Ctx.Arr('instructions').Count - 1 do W.Lines.Add(Ctx.Arr('instructions').Strings[I]);
  Result := Perform(W);
end;

function DoFindSymbols(Ctx: TMCPCallContext): TJSONObject;
var
  W: TSymbolsWork;
begin
  W := TSymbolsWork.Create(Ctx, mtInspect);
  W.Query := Ctx.Str('query');
  W.Module := Ctx.Str('module');
  W.Offset := PageOffset(Ctx);
  W.Limit := PageLimit(Ctx, 100, 200);
  Result := Perform(W, 30000);
end;

function DoSnapshotMemory(Ctx: TMCPCallContext): TJSONObject;
var
  W: TSnapshotWork;
begin
  W := TSnapshotWork.Create(Ctx, mtInspect);
  W.Expr := Ctx.Str('address');
  W.Size := Ctx.Int('size');
  W.Name := Ctx.Str('name');
  W.Note := Ctx.Str('note');
  Result := Perform(W);
end;

function DoDissect(Ctx: TMCPCallContext): TJSONObject;
var
  W: TDissectWork;
begin
  W := TDissectWork.Create(Ctx, mtInspect);
  W.Expressions := TStringList.Create;
  W.Expressions.Add(Ctx.Str('address'));
  W.Size := Ctx.Int('size', 256);
  Result := Perform(W, 30000);
end;

function DoCompareStructures(Ctx: TMCPCallContext): TJSONObject;
var
  W: TDissectWork;
  I: Integer;
begin
  W := TDissectWork.Create(Ctx, mtInspect);
  W.Expressions := TStringList.Create;
  for I := 0 to Ctx.Arr('addresses').Count - 1 do W.Expressions.Add(Ctx.Arr('addresses').Strings[I]);
  W.Size := Ctx.Int('size', 256);
  W.OnlyDifferences := Ctx.Bool('only_differences');
  Result := Perform(W, 30000);
end;

{ ---- resources -------------------------------------------------------------------------------------- }

function ResourceText(O: TJSONObject; out MimeType: string): string;
begin
  MimeType := 'application/json';
  try
    Result := O.AsJSON;
  finally
    O.Free;
  end;
end;

function ReadModules(Ctx: TMCPCallContext; const Uri: string; out MimeType: string): string;
var
  W: TModulesWork;
begin
  W := TModulesWork.Create(Ctx, mtInspect);
  W.Limit := 200;
  Result := ResourceText(Perform(W), MimeType);
end;

{ "address" and "key=value" of rageengine://name/address?key=value }
function UriParts(const Uri, Prefix, Key: string; Default: Integer; out Address: string): Integer;
var
  P, I: Integer;
  Query, Encoded: string;
begin
  Encoded := Copy(Uri, Length(Prefix) + 1, MaxInt);
  Result := Default;
  P := Pos('?', Encoded);
  if P > 0 then
  begin
    Query := Copy(Encoded, P + 1, MaxInt);
    SetLength(Encoded, P - 1);
    if Copy(Query, 1, Length(Key) + 1) = Key + '=' then
      Result := StrToIntDef(Copy(Query, Length(Key) + 2, MaxInt), Default);
  end;
  // percent decoding
  Address := '';
  I := 1;
  while I <= Length(Encoded) do
  begin
    if (Encoded[I] = '%') and (I + 2 <= Length(Encoded)) then
    begin
      P := StrToIntDef('$' + Copy(Encoded, I + 1, 2), -1);
      if P >= 0 then
      begin
        Address := Address + Chr(P);
        Inc(I, 3);
        Continue;
      end;
    end;
    Address := Address + Encoded[I];
    Inc(I);
  end;
end;

function ReadMemoryResource(Ctx: TMCPCallContext; const Uri: string; out MimeType: string): string;
var
  W: TReadWork;
  Address: string;
  Size: Integer;
begin
  Size := UriParts(Uri, 'rageengine://memory/', 'size', 256, Address);
  if (Size < 1) or (Size > DUMP_PAGE) then
    raise EToolError.CreateTool('invalid_argument', 'size must be 1 to ' + IntToStr(DUMP_PAGE));
  W := TReadWork.Create(Ctx, mtInspect);
  W.Expr := Address;
  W.Size := Size;
  Result := ResourceText(Perform(W), MimeType);
end;

function ReadDisasmResource(Ctx: TMCPCallContext; const Uri: string; out MimeType: string): string;
var
  W: TDisasmWork;
  Address: string;
  Count: Integer;
begin
  Count := UriParts(Uri, 'rageengine://disasm/', 'count', 20, Address);
  if (Count < 1) or (Count > 200) then raise EToolError.CreateTool('invalid_argument', 'count must be 1 to 200');
  W := TDisasmWork.Create(Ctx, mtInspect);
  W.Expr := Address;
  W.Count := Count;
  Result := ResourceText(Perform(W), MimeType);
end;

procedure RegisterMemoryTools;
const
  Paging = '"limit":{"type":"integer","minimum":1,"maximum":300},"cursor":{"type":"string","maxLength":16}';
  ReadOnly = [tfReadOnly, tfOpenWorld];
begin
  RegisterTool('get_process_info', 'Process information', 'process', mtInspect, ReadOnly,
    'Name, path, architecture, pointer size and main module of the granted process. {tier}',
    Schema(''), @DoProcessInfo);
  RegisterTool('list_modules', 'List modules', 'process', mtInspect, ReadOnly,
    'Loaded modules with base address and size. Use the names in address expressions (module+offset). ' +
    '{tier}', Schema('"filter":{"type":"string","maxLength":64},' + Paging), @DoListModules);
  RegisterTool('list_memory_regions', 'List memory regions', 'process', mtInspect, ReadOnly,
    'Committed memory regions with protection and type. Filter by kind (writable, executable, ' +
    'readable), module or address range. {tier}',
    Schema('"start":{"type":"string","maxLength":512},"end":{"type":"string","maxLength":512},' +
      '"kind":{"type":"string","enum":["all","writable","executable","readable"]},' +
      '"module":{"type":"string","maxLength":260},' + Paging), @DoListRegions);
  RegisterTool('resolve_address', 'Resolve an address', 'memory', mtInspect, ReadOnly,
    'Evaluates an address expression: numeric value, module+offset, symbol, protection and, for ' +
    'pointers in brackets, each step of the chain. Use it to check a pointer path. {tier}',
    Schema(AddressSchema, 'address'), @DoResolve);
  RegisterTool('read_memory', 'Read memory', 'memory', mtInspect, ReadOnly,
    'Hex and ASCII dump of up to 65536 bytes, 4096 per reply (cursor for the rest). With type the ' +
    'bytes are also decoded as consecutive values. {tier}For many separate values use read_values.',
    Schema(AddressSchema + ',"size":{"type":"integer","minimum":1,"maximum":65536},' + TypeSchema +
      ',"cursor":{"type":"string","maxLength":16}', 'address'), @DoReadMemory);
  RegisterTool('read_values', 'Read many values', 'memory', mtInspect, ReadOnly,
    'Reads up to 256 typed values in one call; each item has address and type (strings take length in ' +
    'characters). Failures are reported per item. {tier}',
    Schema('"items":{"type":"array","minItems":1,"maxItems":256,"items":{"type":"object","properties":{' +
      AddressSchema + ',' + TypeSchema + ',"length":{"type":"integer","minimum":1,"maximum":1024}},' +
      '"required":["address","type"],"additionalProperties":false}}', 'items'), @DoReadValues);
  RegisterTool('disassemble', 'Disassemble', 'code', mtInspect, ReadOnly,
    'Instructions from an address with bytes and module+offset; before adds instructions preceding it ' +
    '(a heuristic on x86). {tier}At most 200. Change code with patch_code or aa_enable.',
    Schema(AddressSchema + ',"count":{"type":"integer","minimum":1,"maximum":200},' +
      '"before":{"type":"integer","minimum":0,"maximum":50}', 'address'), @DoDisassemble);
  RegisterTool('assemble', 'Assemble', 'code', mtInspect, ReadOnly,
    'Turns instructions into bytes as if placed at address; nothing is written. Cheat Engine syntax ' +
    '(numbers are hex). {tier}To write them use patch_code.',
    Schema(AddressSchema + ',"instructions":{"type":"array","minItems":1,"maxItems":64,' +
      '"items":{"type":"string","maxLength":200}}', 'address,instructions'), @DoAssemble);
  RegisterTool('find_symbols', 'Find symbols', 'process', mtInspect, ReadOnly,
    'Exported and debug symbols whose name contains the query, in one module or all. Symbols load for ' +
    'a few seconds after a process is opened. {tier}',
    Schema('"query":{"type":"string","minLength":2,"maxLength":100},"module":{"type":"string","maxLength":260},' +
      Paging, 'query'), @DoFindSymbols);
  RegisterTool('snapshot_memory', 'Snapshot memory', 'workspace', mtInspect, [tfOpenWorld],
    'Saves a region of the process as a snapshot in the workspace; take another later and use ' +
    'compare_snapshots (which needs the analyze level). {tier}At most 65536 bytes.',
    Schema(AddressSchema + ',"size":{"type":"integer","minimum":1,"maximum":65536},' +
      '"name":{"type":"string","maxLength":64},"note":{"type":"string","maxLength":512}', 'address,size,name'),
    @DoSnapshotMemory);
  RegisterTool('dissect_structure', 'Dissect a structure', 'memory', mtInspect, ReadOnly,
    'Guesses the fields (offset, type, value) of the object at address. Use it after finding a value to ' +
    'see its neighbours. {tier}At most 4096 bytes.',
    Schema(AddressSchema + ',"size":{"type":"integer","minimum":4,"maximum":4096}', 'address'), @DoDissect);
  RegisterTool('compare_structures', 'Compare structures', 'memory', mtInspect, ReadOnly,
    'Lays the structure guessed at the first address over 2 to 8 instances and shows every field side ' +
    'by side; only_differences keeps the changing ones. {tier}',
    Schema('"addresses":{"type":"array","minItems":2,"maxItems":8,"items":{"type":"string","maxLength":512}},' +
      '"size":{"type":"integer","minimum":4,"maximum":4096},"only_differences":{"type":"boolean"}', 'addresses'),
    @DoCompareStructures);

  RegisterResource('rageengine://modules', 'modules', 'Modules', 'Modules of the granted process',
    'application/json', mtInspect, @ReadModules);
  RegisterResourceTemplate('rageengine://memory/{address}{?size}', 'memory', 'Memory dump',
    'Bytes at an address expression (percent encoded), 1 to 4096', 'application/json', mtInspect,
    @ReadMemoryResource);
  RegisterResourceTemplate('rageengine://disasm/{address}{?count}', 'disassembly', 'Disassembly',
    'Instructions at an address expression (percent encoded), 1 to 200', 'application/json', mtInspect,
    @ReadDisasmResource);
end;

end.
