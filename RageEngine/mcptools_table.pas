unit mcptools_table;

{ The address table (cheat table): list, add, change, remove, save and load; plus typed memory
  writes and the change log. Listing needs "inspect", everything that changes needs "modify";
  Auto Assembler records need "control" (and "script" when the script reaches Lua or files), and
  tables that carry code need "script". }

{$mode objfpc}{$H+}

interface

procedure RegisterTableTools;

{ Folder of the user's cheat tables; RAGEENGINE_TABLES_DIR overrides it. }
function TablesFolder: string;

implementation

uses
  Windows, Classes, commonTypeDefs, SysUtils, Math, fpjson, shlobj, DOM, XMLRead, XMLWrite,
  mcpcore, mcpsafety, mcpaccess, mcpprotocol, mcpengine, ragescriptgate,
  MainUnit, addresslist, MemoryRecordUnit, OpenSave, ProcessHandlerUnit, NewKernelHandler,
  CEFuncProc, globals;

const
  MAX_OFFSETS = 32;

type
  { entry added by a client: undo removes it }
  TAddedRecord = class(TAIChange)
    RecordId: Integer;
    procedure Revert(Force: Boolean); override;
    procedure Describe(O: TJSONObject); override;
  end;

  { entry removed by a client: undo puts it back from its XML }
  TRemovedRecord = class(TAIChange)
    Xml: string;
    ParentId: Integer;
    procedure Revert(Force: Boolean); override;
  end;

  { fields of an entry before a client changed them }
  TEditedRecord = class(TAIChange)
    RecordId: Integer;
    Description, Address: string;
    Offsets: array of string;
    VarType: TVariableType;
    Script: string;
    procedure Revert(Force: Boolean); override;
    procedure Describe(O: TJSONObject); override;
  end;

  { an entry frozen or a script enabled through the table }
  TActivatedRecord = class(TAIChange)
    RecordId: Integer;
    IsFreeze: Boolean;
    procedure Revert(Force: Boolean); override;
    function EndsWithGrant: Boolean; override;
    function NeedsSameProcess: Boolean; override;
    procedure Describe(O: TJSONObject); override;
  end;

  TRecordWork = class(TTargetWork)
    Action: string;            // add | update | remove
    Id, ParentId: Integer;
    HasValue, HasActive, Active, IsGroup, HasScript: Boolean;
    Description, Address, TypeName, Value, Script: string;
    HasDescription, HasAddress, HasType, HasOffsets: Boolean;
    Offsets: array of Int64;   // application order: [[base]+Offsets[0]]+Offsets[1]
    Length_: Integer;
    procedure Execute; override;
  private
    procedure Add;
    procedure Update;
    procedure Remove;
  end;

  TListWork = class(TTargetWork)
    Offset, Limit: Integer;
    procedure Execute; override;
  end;

  TFileWork = class(TTargetWork)
    Name: string;
    Save, Overwrite, Merge, Replace: Boolean;
    procedure Execute; override;
  end;

  TWriteWork = class(TTargetWork)
    Expr, Value, Expected: string;
    Kind: TValueKind;
    HasExpected: Boolean;
    procedure Execute; override;
  end;

  TChangesWork = class(TTargetWork)
    Offset, Limit: Integer;
    procedure Execute; override;
  end;

  TUndoWork = class(TTargetWork)
    ChangeId: Integer;
    Force: Boolean;
    procedure Execute; override;
  end;

{ ---- helpers -------------------------------------------------------------------------------------- }

function Records: TAddresslist;
begin
  Result := MainForm.addresslist;
  if Result = nil then raise EToolError.CreateTool('engine_error', 'The address list is not available');
end;

function RecordById(Id: Integer): TMemoryRecord;
begin
  Result := Records.getRecordWithID(Id);
  if Result = nil then
    raise EToolError.CreateTool('not_found', 'No table entry with id ' + IntToStr(Id), 'Use table_list');
end;

function TypeText(M: TMemoryRecord): string;
begin
  case M.VarType of
    vtByte: Result := 'u8';
    vtWord: Result := 'u16';
    vtDword: Result := 'i32';
    vtQword: Result := 'i64';
    vtSingle: Result := 'f32';
    vtDouble: Result := 'f64';
    vtString: if M.Extra.stringData.unicode then Result := 'string_utf16' else Result := 'string_utf8';
    vtByteArray: Result := 'bytes';
    vtBinary: Result := 'binary';
    vtAutoAssembler: Result := 'auto_assembler';
    vtCustom: Result := 'custom:' + M.CustomTypeName;
  else
    Result := 'other';
  end;
end;

function VarTypeOf(Kind: TValueKind): TVariableType;
begin
  case Kind of
    vkI8, vkU8: Result := vtByte;
    vkI16, vkU16: Result := vtWord;
    vkI32, vkU32: Result := vtDword;
    vkI64, vkU64: Result := vtQword;
    vkF32: Result := vtSingle;
    vkF64: Result := vtDouble;
    vkUtf8, vkUtf16: Result := vtString;
  else
    Result := vtByteArray;
  end;
end;

function RecordJson(M: TMemoryRecord; WithScript: Boolean): TJSONObject;
var
  Offsets: TJSONArray;
  I: Integer;
  A: PtrUInt;
begin
  Result := TJSONObject.Create;
  Result.Add('id', M.ID);
  Result.Add('description', CleanText(M.Description, 200));
  if M.Parent <> nil then Result.Add('parent_id', M.Parent.ID);
  if M.IsGroupHeader then
  begin
    Result.Add('type', 'group');
    Result.Add('active', M.Active);
    Exit;
  end;
  Result.Add('type', TypeText(M));
  Result.Add('active', M.Active);
  if M.VarType = vtAutoAssembler then
  begin
    if WithScript and (M.AutoAssemblerData.script <> nil) then
      Result.Add('script', Copy(M.AutoAssemblerData.script.Text, 1, 4000));
    Exit;
  end;
  Result.Add('address', CleanText(M.interpretableaddress, 512));
  if M.isPointer then
  begin
    Offsets := TJSONArray.Create;
    for I := M.OffsetCount - 1 downto 0 do Offsets.Add(CleanText(M.offsets[I].offsetText, 64));
    Result.Add('offsets', Offsets);
  end;
  M.ReinterpretAddress;
  A := M.GetRealAddress;
  if A <> 0 then
  begin
    Result.Add('resolved', AddressText(A));
    Result.Add('value', CleanText(M.GetValue, 200));
  end
  else
    Result.Add('value', TJSONNull.Create);
end;

{ ---- change records -------------------------------------------------------------------------------- }

procedure Unfreeze(M: TMemoryRecord);
var
  Warn: Boolean;
begin
  if not M.Active then Exit;
  Warn := WarnOnNearbyAllocationFailure;
  WarnOnNearbyAllocationFailure := False;
  try
    M.Active := False;
  finally
    WarnOnNearbyAllocationFailure := Warn;
  end;
end;

procedure TAddedRecord.Revert(Force: Boolean);
var
  M: TMemoryRecord;
begin
  M := Records.getRecordWithID(RecordId);
  if M = nil then Exit;
  if M.Active then Unfreeze(M);
  M.Free;
  MainForm.editedsincelastsave := True;
end;

procedure TAddedRecord.Describe(O: TJSONObject);
begin
  O.Add('record_id', RecordId);
end;

function RecordXml(M: TMemoryRecord): string;
var
  Doc: TXMLDocument;
  Root: TDOMNode;
  S: TStringStream;
begin
  Doc := TXMLDocument.Create;
  S := TStringStream.Create('');
  try
    Root := Doc.AppendChild(Doc.CreateElement('CheatEntries'));
    M.getXMLNode(Root, False);
    WriteXMLFile(Doc, S);
    Result := S.DataString;
  finally
    S.Free;
    Doc.Free;
  end;
end;

procedure TRemovedRecord.Revert(Force: Boolean);
var
  Doc: TXMLDocument;
  S: TStringStream;
  Before: Integer;
  M, Parent: TMemoryRecord;
begin
  Doc := nil;
  S := TStringStream.Create(Xml);
  try
    ReadXMLFile(Doc, S);
    Before := Records.Count;
    Records.loadTableXMLFromNode(Doc.DocumentElement);
    MainForm.editedsincelastsave := True;
    if (ParentId <> -1) and (Records.Count > Before) then
    begin
      Parent := Records.getRecordWithID(ParentId);
      M := Records[Before];
      if Parent <> nil then M.appendToEntry(Parent);
    end;
  finally
    Doc.Free;
    S.Free;
  end;
end;

procedure TEditedRecord.Revert(Force: Boolean);
var
  M: TMemoryRecord;
  I: Integer;
begin
  M := RecordById(RecordId);
  M.Description := Description;
  if VarType = vtAutoAssembler then
    M.AutoAssemblerData.script.Text := Script
  else
  begin
    M.VarType := VarType;
    M.interpretableaddress := Address;
    M.OffsetCount := Length(Offsets);
    for I := 0 to High(Offsets) do M.offsets[I].offsetText := Offsets[I];
    M.ReinterpretAddress;
  end;
  MainForm.editedsincelastsave := True;
end;

procedure TEditedRecord.Describe(O: TJSONObject);
begin
  O.Add('record_id', RecordId);
end;

procedure TActivatedRecord.Revert(Force: Boolean);
var
  M: TMemoryRecord;
begin
  M := Records.getRecordWithID(RecordId);
  if M <> nil then Unfreeze(M);
end;

function TActivatedRecord.EndsWithGrant: Boolean;
begin
  Result := IsFreeze;
end;

function TActivatedRecord.NeedsSameProcess: Boolean;
begin
  // switching a freeze off writes nothing; a script's [DISABLE] does
  Result := not IsFreeze;
end;

procedure TActivatedRecord.Describe(O: TJSONObject);
begin
  O.Add('record_id', RecordId);
end;

{ ---- levels for scripts ------------------------------------------------------------------------- }

procedure CheckScriptText(const Script: string);
var
  Why: string;
begin
  if Length(Script) > MAX_SCRIPT_LENGTH then raise EToolError.CreateTool('too_large', 'The script is too long');
  if not CheckScriptWaits(Script, Why) then raise EToolError.CreateTool('invalid_argument', Why);
end;

{ Records that switching M on or off runs: itself and, to be safe, everything below it. }
procedure Affected(M: TMemoryRecord; List: TList);
var
  I: Integer;
begin
  List.Add(M);
  for I := 0 to M.Count - 1 do Affected(M.Child[I], List);
end;

{ Raises unless the grant covers switching M. Returns True when script is needed. }
function CheckActivation(M: TMemoryRecord): Boolean;
var
  List: TList;
  I: Integer;
  R: TMemoryRecord;
  Reasons, Why: string;
begin
  Result := False;
  List := TList.Create;
  try
    Affected(M, List);
    for I := 0 to List.Count - 1 do
    begin
      R := TMemoryRecord(List[I]);
      if (R.VarType <> vtAutoAssembler) or (R.AutoAssemblerData.script = nil) then Continue;
      CheckTarget(mtControl);
      if not CheckScriptWaits(R.AutoAssemblerData.script.Text, Why) then
        raise EToolError.CreateTool('invalid_argument', Why);
      Reasons := ScriptReasons(R.AutoAssemblerData.script.Text);
      // an asynchronous record runs on another thread, outside the script gate
      if R.Async then
        if Reasons = '' then Reasons := 'it runs asynchronously' else Reasons := Reasons + ', it runs asynchronously';
      if Reasons <> '' then
      begin
        if not Access.Allowed(mtScript) then
          raise EToolError.CreateTool('tier_required', 'The script of "' + CleanText(R.Description, 80) +
            '" needs the "script" level: ' + Reasons, 'Ask the person with request_access levels ["script"]');
        Result := True;
      end;
    end;
  finally
    List.Free;
  end;
end;

procedure SwitchRecord(M: TMemoryRecord; State, WithScript: Boolean);
var
  Gate: Integer;
  Warn: Boolean;
begin
  Gate := RageNoScript;
  Warn := WarnOnNearbyAllocationFailure;
  if WithScript then RageNoScript := 0;
  WarnOnNearbyAllocationFailure := False;
  try
    M.Active := State;
  finally
    RageNoScript := Gate;
    WarnOnNearbyAllocationFailure := Warn;
  end;
  if (M.Active <> State) and not M.AsyncProcessing then
  begin
    if (M.VarType = vtAutoAssembler) and (M.LastAAExecutionFailedReason <> '') then
      raise EToolError.CreateTool('invalid_argument', 'The script failed: ' + M.LastAAExecutionFailedReason);
    raise EToolError.CreateTool('write_failed', 'The entry did not switch ' + BoolToStr(State, 'on', 'off'));
  end;
end;

{ ---- add, update, remove --------------------------------------------------------------------------- }

procedure WriteValue(W: TRecordWork; M: TMemoryRecord);
var
  A: PtrUInt;
  Old, New_: TBytes;
  Kind: TValueKind;
  C: TByteChange;
begin
  if M.IsGroupHeader or (M.VarType in [vtAutoAssembler, vtCustom, vtBinary]) then
    raise EToolError.CreateTool('invalid_argument', 'A value cannot be set on a ' + TypeText(M) + ' entry');
  case M.VarType of
    vtByte: Kind := vkU8;
    vtWord: Kind := vkU16;
    vtDword: Kind := vkI32;
    vtQword: Kind := vkI64;
    vtSingle: Kind := vkF32;
    vtDouble: Kind := vkF64;
    vtString: if M.Extra.stringData.unicode then Kind := vkUtf16 else Kind := vkUtf8;
  else
    Kind := vkBytes;
  end;
  if (W.TypeName <> '') and W.HasType then TryValueKind(W.TypeName, Kind)
  else if (Kind in INTEGER_KINDS) and (W.Value <> '') and (W.Value[1] <> '-') then
    // the table does not say signed or unsigned: accept both
    case Kind of
      vkI32: Kind := vkU32;
      vkI64: Kind := vkU64;
    end;
  New_ := EncodeValue(Kind, W.Value);
  M.ReinterpretAddress;
  A := M.GetRealAddress;
  if A = 0 then raise EToolError.CreateTool('invalid_address', 'The address of this entry cannot be resolved now');
  Old := ReadBytes(A, Length(New_));
  WriteBytes(A, New_);
  C := TByteChange.Create;
  C.Kind := 'write';
  C.Tier := mtModify;
  C.Address := A;
  C.OldBytes := Old;
  C.NewBytes := New_;
  C.Summary := 'value of "' + CleanText(M.Description, 60) + '" = ' + CleanText(W.Value, 40);
  AddChange(C);
  W.Ctx.ChangeId := C.Id;
end;

procedure SetOffsets(M: TMemoryRecord; const Offsets: array of Int64);
var
  I, N: Integer;
begin
  N := Length(Offsets);
  M.OffsetCount := N;
  // the engine applies the last offset first
  for I := 0 to N - 1 do M.offsets[N - 1 - I].offset := Offsets[I];
end;

procedure Activate(W: TRecordWork; M: TMemoryRecord; State: Boolean);
var
  WithScript: Boolean;
  C: TActivatedRecord;
begin
  if M.Active = State then Exit;
  WithScript := CheckActivation(M);
  SwitchRecord(M, State, WithScript);
  if State then
  begin
    C := TActivatedRecord.Create;
    C.IsFreeze := M.VarType <> vtAutoAssembler;
    if C.IsFreeze then
    begin
      C.Kind := 'freeze';
      C.Tier := mtModify;
      C.Summary := 'froze "' + CleanText(M.Description, 80) + '"';
    end
    else
    begin
      C.Kind := 'script';
      C.Tier := mtControl;
      C.Summary := 'enabled script "' + CleanText(M.Description, 80) + '"';
    end;
    C.RecordId := M.ID;
    AddChange(C);
    W.Ctx.ChangeId := C.Id;
  end;
end;

procedure TRecordWork.Add;
var
  M, Parent: TMemoryRecord;
  Kind: TValueKind;
  C: TAddedRecord;
  Len: Integer;
  Bytes: TBytes;
begin
  if HasScript then
  begin
    // a stored script runs later from the window, outside any gate: keep Lua out unless allowed
    CheckTarget(mtControl);
    CheckScriptText(Script);
    if ScriptReasons(Script) <> '' then CheckTarget(mtScript);
    Records.addAutoAssembleScript(Script);
    M := Records[Records.Count - 1];
  end
  else if IsGroup then
  begin
    Records.SelectedRecord := nil;
    Records.CreateGroup(Description, False);
    M := Records[Records.Count - 1];
  end
  else
  begin
    if Address = '' then raise EToolError.CreateTool('invalid_argument', 'address is required');
    if not TryValueKind(TypeName, Kind) then
      raise EToolError.CreateTool('invalid_argument', 'Unknown type: ' + TypeName);
    Len := Length_;
    if Len = 0 then
    begin
      if Kind = vkBytes then
      begin
        Len := 8;
        if HasValue then
        begin
          Bytes := EncodeValue(vkBytes, Value);
          Len := Length(Bytes);
        end;
      end
      else if (Kind in [vkUtf8, vkUtf16]) and HasValue then Len := Length(UTF8Decode(Value))
      else Len := 32;
    end;
    M := Records.addaddress(Description, Address, [], 0, VarTypeOf(Kind), '', Len, 0, Kind = vkUtf16);
    SetOffsets(M, Offsets);
    M.ShowAsSigned := Kind in SIGNED_KINDS;
    M.ReinterpretAddress;
  end;
  if HasDescription then M.Description := Description;
  if ParentId <> -1 then
  begin
    Parent := Records.getRecordWithID(ParentId);
    if Parent = nil then
    begin
      M.Free;
      raise EToolError.CreateTool('not_found', 'No parent entry with id ' + IntToStr(ParentId));
    end;
    M.appendToEntry(Parent);
  end;
  MainForm.editedsincelastsave := True;
  C := TAddedRecord.Create;
  C.Kind := 'table';
  C.Tier := mtModify;
  C.RecordId := M.ID;
  C.Summary := 'added table entry "' + CleanText(M.Description, 80) + '"';
  AddChange(C);
  Ctx.ChangeId := C.Id;
  if HasValue then WriteValue(Self, M);
  if HasActive and Active then Activate(Self, M, True);
  Output := TJSONObject.Create(['entry', RecordJson(M, True), 'change_id', C.Id]);
end;

procedure TRecordWork.Update;
var
  M: TMemoryRecord;
  C: TEditedRecord;
  I: Integer;
  Kind: TValueKind;
  Edits, WasActive: Boolean;
begin
  M := RecordById(Id);
  Edits := HasDescription or HasAddress or HasType or HasOffsets or HasScript;
  if HasScript then
  begin
    if M.VarType <> vtAutoAssembler then
      raise EToolError.CreateTool('invalid_argument', 'Only an Auto Assembler entry has a script');
    if M.Active then raise EToolError.CreateTool('conflict', 'Disable the entry before changing its script');
    CheckTarget(mtControl);
    CheckScriptText(Script);
    if ScriptReasons(Script) <> '' then CheckTarget(mtScript);
  end;
  if (HasAddress or HasType or HasOffsets) and (M.IsGroupHeader or (M.VarType = vtAutoAssembler)) then
    raise EToolError.CreateTool('invalid_argument', 'This entry has no address or type');
  if Edits then
  begin
    C := TEditedRecord.Create;
    C.Kind := 'table';
    C.Tier := mtModify;
    C.RecordId := M.ID;
    C.Description := M.Description;
    C.VarType := M.VarType;
    if M.VarType = vtAutoAssembler then C.Script := M.AutoAssemblerData.script.Text
    else
    begin
      C.Address := M.interpretableaddress;
      SetLength(C.Offsets, M.OffsetCount);
      for I := 0 to High(C.Offsets) do C.Offsets[I] := M.offsets[I].offsetText;
    end;
    C.Summary := 'edited table entry "' + CleanText(M.Description, 80) + '"';
    AddChange(C);
    Ctx.ChangeId := C.Id;
  end;
  // a frozen entry is switched off while it changes, else the old value comes back
  WasActive := M.Active and (M.VarType <> vtAutoAssembler) and (HasValue or HasAddress or HasType or HasOffsets);
  if WasActive then Unfreeze(M);
  if HasDescription then M.Description := Description;
  if HasScript then M.AutoAssemblerData.script.Text := Script;
  if HasType then
  begin
    if not TryValueKind(TypeName, Kind) then raise EToolError.CreateTool('invalid_argument', 'Unknown type: ' + TypeName);
    M.VarType := VarTypeOf(Kind);
    if Kind in [vkUtf8, vkUtf16] then
    begin
      M.Extra.stringData.unicode := Kind = vkUtf16;
      if Length_ > 0 then M.Extra.stringData.length := Length_
      else if M.Extra.stringData.length = 0 then M.Extra.stringData.length := 32;
    end
    else if Kind = vkBytes then
    begin
      if Length_ > 0 then M.Extra.byteData.bytelength := Length_
      else if M.Extra.byteData.bytelength = 0 then M.Extra.byteData.bytelength := 8;
    end;
    M.ShowAsSigned := Kind in SIGNED_KINDS;
  end;
  if HasAddress then M.interpretableaddress := Address;
  if HasOffsets then SetOffsets(M, Offsets);
  if HasAddress or HasType or HasOffsets then M.ReinterpretAddress;
  MainForm.editedsincelastsave := True;
  if HasValue then WriteValue(Self, M);
  if WasActive and not (HasActive and not Active) then SwitchRecord(M, True, False);
  if HasActive then Activate(Self, M, Active);
  Output := TJSONObject.Create(['entry', RecordJson(M, False)]);
  if Ctx.ChangeId <> 0 then Output.Add('change_id', Ctx.ChangeId);
end;

procedure TRecordWork.Remove;
var
  M: TMemoryRecord;
  C: TRemovedRecord;
  List: TList;
  I: Integer;
begin
  M := RecordById(Id);
  List := TList.Create;
  try
    Affected(M, List);
    for I := 0 to List.Count - 1 do
      if (TMemoryRecord(List[I]).VarType = vtAutoAssembler) and TMemoryRecord(List[I]).Active then
        raise EToolError.CreateTool('conflict', 'An enabled script would be removed without being disabled',
          'Set active false first with table_update');
  finally
    List.Free;
  end;
  C := TRemovedRecord.Create;
  C.Kind := 'table';
  C.Tier := mtModify;
  C.Xml := RecordXml(M);
  if M.Parent <> nil then C.ParentId := M.Parent.ID else C.ParentId := -1;
  C.Summary := 'removed table entry "' + CleanText(M.Description, 80) + '"';
  // restoring a script entry later must not smuggle Lua in either
  if M.Active then Unfreeze(M);
  M.Free;
  MainForm.editedsincelastsave := True;
  AddChange(C);
  Ctx.ChangeId := C.Id;
  Output := TJSONObject.Create(['removed', Id, 'change_id', C.Id]);
end;

procedure TRecordWork.Execute;
begin
  if Action = 'add' then Add
  else if Action = 'update' then Update
  else Remove;
end;

procedure TListWork.Execute;
var
  Items: TJSONArray;
  I: Integer;
begin
  Items := TJSONArray.Create;
  I := Offset;
  while (I < Records.Count) and (Items.Count < Limit) do
  begin
    Items.Add(RecordJson(Records[I], False));
    Inc(I);
  end;
  Output := TJSONObject.Create(['total', Records.Count, 'unsaved_changes', MainForm.editedsincelastsave]);
  Output.Add('entries', Items);
  AddNextCursor(Output, I, Records.Count);
  Ctx.Summary := IntToStr(Items.Count) + ' of ' + IntToStr(Records.Count) + ' entries';
end;

{ ---- files ------------------------------------------------------------------------------------------ }

function TablesFolder: string;
var
  Buffer: array[0..MAX_PATH] of WideChar;
begin
  Result := SysUtils.GetEnvironmentVariable('RAGEENGINE_TABLES_DIR');
  if Result = '' then Result := tablesdir;
  if (Result = '') and (SHGetFolderPathW(0, CSIDL_PERSONAL, 0, 0, @Buffer[0]) = S_OK) then
    Result := UTF8Encode(UnicodeString(PWideChar(@Buffer[0]))) + PathDelim + 'My Cheat Tables';
  if Result <> '' then Result := IncludeTrailingPathDelimiter(Result);
end;

function TablePath(const Name: string): string;
var
  I: Integer;
  Leaf: string;
begin
  Leaf := Name;
  if not SameText(ExtractFileExt(Leaf), '.CT') then Leaf := Leaf + '.CT';
  if (Name = '') or (Length(Leaf) > 128) or (Leaf[1] = '.') then
    raise EToolError.CreateTool('invalid_argument', 'Give a plain file name such as "game.CT"');
  for I := 1 to Length(Leaf) do
    if Leaf[I] in [#0..#31, '\', '/', ':', '*', '?', '"', '<', '>', '|'] then
      raise EToolError.CreateTool('invalid_argument', 'A table name cannot contain path characters');
  if TablesFolder = '' then raise EToolError.CreateTool('not_found', 'There is no tables folder');
  Result := TablesFolder + Leaf;
end;

procedure TFileWork.Execute;
var
  Path, Reasons, Previous: string;
  Version, Before: Integer;
begin
  Path := TablePath(Name);
  if Save then
  begin
    if FileExists(Path) and not Overwrite then
      raise EToolError.CreateTool('conflict', ExtractFileName(Path) + ' exists', 'Use overwrite true to replace it');
    ForceDirectories(ExtractFileDir(Path));
    // no signing: it could ask for the person's key
    SaveXML(Path, True, True);
    Output := TJSONObject.Create(['saved', ExtractFileName(Path), 'folder', ExtractFileDir(Path), 'entries', Records.Count]);
    Ctx.Summary := 'saved ' + ExtractFileName(Path);
    Exit;
  end;
  if not FileExists(Path) then
    raise EToolError.CreateTool('not_found', 'No table ' + ExtractFileName(Path) + ' in ' + TablesFolder);
  try
    Reasons := TableReasons(Path, Version);
  except
    on E: Exception do raise EToolError.CreateTool('invalid_argument', 'Not a cheat table: ' + E.Message);
  end;
  if Version > Integer(CurrentTableVersion) then
    raise EToolError.CreateTool('invalid_argument', 'The table was made by a newer version');
  if (Reasons <> '') and not Access.Allowed(mtScript) then
    raise EToolError.CreateTool('tier_required', 'This table needs the "script" level: it has ' + Reasons,
      'Ask the person with request_access levels ["script"], or ask them to open it themselves');
  if (Records.Count > 0) and not Merge and not Replace then
    raise EToolError.CreateTool('conflict', 'The table is not empty', 'Use merge true to add, or replace true');
  if Replace and MainForm.editedsincelastsave and (Records.Count > 0) then
    raise EToolError.CreateTool('conflict', 'The current table has unsaved changes',
      'Save it with table_save first, or use merge');
  Previous := GetCurrentDir;
  Before := Records.Count;
  if Reasons <> '' then RageNoScript := 0;
  try
    LoadTable(Path, Merge);
  finally
    SetCurrentDir(Previous);
  end;
  Output := TJSONObject.Create(['loaded', ExtractFileName(Path), 'entries', Records.Count, 'merged', Merge]);
  if Merge then Output.Add('added', Records.Count - Before);
  Core.Log('ai:' + Ctx.Client, 'table', 'ok', 'loaded ' + ExtractFileName(Path), 0, Access.TargetText);
  Ctx.Summary := 'loaded ' + ExtractFileName(Path);
end;

{ ---- memory writes and the change log ---------------------------------------------------------------- }

procedure TWriteWork.Execute;
var
  A: PtrUInt;
  New_, Old, Want: TBytes;
  C: TByteChange;
begin
  A := ResolveAddress(Expr);
  New_ := EncodeValue(Kind, Value);
  Old := ReadBytes(A, Length(New_));
  if HasExpected then
  begin
    Want := EncodeValue(Kind, Expected);
    if (Length(Want) > Length(Old)) or not CompareMem(@Want[0], @Old[0], Length(Want)) then
      raise EToolError.CreateTool('conflict', 'The value is not the expected one; nothing was written',
        'Read it again with read_memory (current bytes: ' + BytesText(Old) + ')');
  end;
  WriteBytes(A, New_);
  C := TByteChange.Create;
  C.Kind := 'write';
  C.Tier := mtModify;
  C.Address := A;
  C.OldBytes := Old;
  C.NewBytes := New_;
  C.Summary := 'wrote ' + ValueKindNames[Kind] + ' ' + CleanText(Value, 40) + ' at ' + AddressText(A);
  AddChange(C);
  Ctx.ChangeId := C.Id;
  Ctx.Summary := C.Summary;
  Output := TJSONObject.Create(['address', AddressText(A), 'module_offset', ModuleOffset(A)]);
  Output.Add('old_value', ValueJson(Old, Kind));
  Output.Add('new_value', ValueJson(ReadBytes(A, Length(New_)), Kind));
  Output.Add('change_id', C.Id);
end;

procedure TChangesWork.Execute;
begin
  Output := ChangesJson(Offset, Limit);
end;

procedure TUndoWork.Execute;
var
  C: TAIChange;
begin
  C := FindChange(ChangeId);
  if C = nil then raise EToolError.CreateTool('not_found', 'No change ' + IntToStr(ChangeId), 'Use list_changes');
  CheckTarget(C.Tier);
  UndoChange(C, Force);
  Output := TJSONObject.Create(['undone', C.Id, 'summary', C.Summary]);
  Ctx.ChangeId := C.Id;
  Ctx.Summary := 'undid ' + C.Summary;
end;

{ ---- handlers ---------------------------------------------------------------------------------------- }

procedure ReadOffsets(Ctx: TMCPCallContext; W: TRecordWork);
var
  Arr: TJSONArray;
  I: Integer;
  V: Int64;
  D: TJSONData;
begin
  Arr := Ctx.Arr('offsets');
  W.HasOffsets := Arr <> nil;
  if Arr = nil then Exit;
  SetLength(W.Offsets, Arr.Count);
  for I := 0 to Arr.Count - 1 do
  begin
    D := Arr.Items[I];
    if D.JSONType = jtNumber then V := D.AsInt64
    else if (D.JSONType <> jtString) or not TryParseOffset(D.AsString, V) then
      raise EToolError.CreateTool('invalid_argument', 'offsets must be signed hex strings such as "1A" or "-8"');
    if (V > High(LongInt)) or (V < Low(LongInt)) then
      raise EToolError.CreateTool('invalid_argument', 'offset out of range');
    W.Offsets[I] := V;
  end;
end;

function RecordWork(Ctx: TMCPCallContext; const Action: string): TRecordWork;
var
  Why: string;
begin
  Result := TRecordWork.Create(Ctx, mtModify);
  try
    Result.Action := Action;
    Result.Id := Ctx.Int('id', -1);
    Result.ParentId := Ctx.Int('parent_id', -1);
    Result.HasDescription := Ctx.Has('description');
    Result.Description := CleanText(Ctx.Str('description'), 200);
    Result.HasAddress := Ctx.Has('address');
    Result.Address := Trim(Ctx.Str('address'));
    if Result.HasAddress and not CheckAddressExpression(Result.Address, Why) then
      raise EToolError.CreateTool('invalid_address', 'Not an address expression: ' + Why);
    Result.HasType := Ctx.Has('type');
    Result.TypeName := Ctx.Str('type', 'i32');
    Result.HasValue := Ctx.Has('value');
    if Result.HasValue then Result.Value := ValueText(Ctx, 'value');
    Result.HasActive := Ctx.Has('active') or Ctx.Has('freeze');
    Result.Active := Ctx.Bool('active') or Ctx.Bool('freeze');
    Result.HasScript := Ctx.Has('script');
    Result.Script := Ctx.Str('script');
    Result.IsGroup := Ctx.Bool('group');
    Result.Length_ := Ctx.Int('length', 0);
    ReadOffsets(Ctx, Result);
  except
    Result.Free;
    raise;
  end;
end;

function DoTableAdd(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Perform(RecordWork(Ctx, 'add'), 30000);
end;

function DoTableUpdate(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Perform(RecordWork(Ctx, 'update'), 30000);
end;

function DoTableRemove(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Perform(RecordWork(Ctx, 'remove'), 30000);
end;

function DoTableList(Ctx: TMCPCallContext): TJSONObject;
var
  W: TListWork;
begin
  W := TListWork.Create(Ctx, mtInspect);
  W.Offset := PageOffset(Ctx);
  W.Limit := PageLimit(Ctx, 50, 150);
  Result := Perform(W);
end;

function FileWork(Ctx: TMCPCallContext; Save: Boolean): TJSONObject;
var
  W: TFileWork;
begin
  W := TFileWork.Create(Ctx, mtModify);
  W.Name := Ctx.Str('name');
  W.Save := Save;
  W.Overwrite := Ctx.Bool('overwrite');
  W.Merge := Ctx.Bool('merge');
  W.Replace := Ctx.Bool('replace');
  Result := Perform(W, 30000);
end;

function DoTableSave(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := FileWork(Ctx, True);
end;

function DoTableLoad(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := FileWork(Ctx, False);
end;

function DoWriteMemory(Ctx: TMCPCallContext): TJSONObject;
var
  W: TWriteWork;
begin
  W := TWriteWork.Create(Ctx, mtModify);
  W.Expr := Ctx.Str('address');
  W.Kind := KindArgument(Ctx);
  W.Value := ValueText(Ctx, 'value');
  W.HasExpected := Ctx.Has('expected_old');
  if W.HasExpected then W.Expected := ValueText(Ctx, 'expected_old');
  Result := Perform(W);
end;

function DoListChanges(Ctx: TMCPCallContext): TJSONObject;
var
  W: TChangesWork;
begin
  W := TChangesWork.Create(Ctx, mtModify);
  W.Offset := PageOffset(Ctx);
  W.Limit := PageLimit(Ctx, 50, 100);
  Result := Perform(W);
end;

function DoUndoChange(Ctx: TMCPCallContext): TJSONObject;
var
  W: TUndoWork;
begin
  if not Ctx.Has('change_id') then
    raise EToolError.CreateTool('invalid_argument', 'change_id is required', 'Use list_changes');
  W := TUndoWork.Create(Ctx, mtModify);
  W.ChangeId := Ctx.Int('change_id');
  W.Force := Ctx.Bool('force');
  Result := Perform(W);
end;

function ReadTableResource(Ctx: TMCPCallContext; const Uri: string; out MimeType: string): string;
var
  W: TListWork;
  O: TJSONObject;
begin
  MimeType := 'application/json';
  W := TListWork.Create(Ctx, mtInspect);
  W.Limit := 150;
  O := Perform(W);
  try
    Result := O.AsJSON;
  finally
    O.Free;
  end;
end;

procedure RegisterTableTools;
const
  Value = '"value":{"description":"Number as text or JSON number, text, or bytes"}';
  Entry = '"description":{"type":"string","maxLength":200},' + AddressSchema + ',' + TypeSchema + ',' +
    '"offsets":{"type":"array","maxItems":32,"description":"Pointer offsets in order: [[address]+o0]+o1"},' +
    '"length":{"type":"integer","minimum":1,"maximum":4096},' + Value + ',' +
    '"freeze":{"type":"boolean"},"active":{"type":"boolean"},"script":{"type":"string","maxLength":65536}';
begin
  RegisterTool('write_memory', 'Write memory', 'modify', mtModify, [tfDestructive, tfOpenWorld],
    'Writes a typed value at an address and returns the old one. With expected_old nothing is written ' +
    'if the value changed meanwhile. {tier}Undo with undo_change. To patch code use patch_code.',
    Schema(AddressSchema + ',' + TypeSchema + ',' + Value + ',"expected_old":{"description":"Guard value"}',
      'address,type,value'), @DoWriteMemory);
  RegisterTool('list_changes', 'List AI changes', 'modify', mtModify, [tfReadOnly],
    'Every write, patch, script, freeze and table edit made by AI clients, newest first. {tier}',
    Schema('"limit":{"type":"integer","minimum":1,"maximum":100},"cursor":{"type":"string","maxLength":16}'),
    @DoListChanges);
  RegisterTool('undo_change', 'Undo a change', 'modify', mtModify, [tfDestructive],
    'Restores what one change replaced. Refuses with conflict when the bytes changed since, unless ' +
    'force. {tier}Undoing a patch or script also needs control.',
    Schema('"change_id":{"type":"integer","minimum":1},"force":{"type":"boolean"}', 'change_id'), @DoUndoChange);
  RegisterTool('table_list', 'List the address table', 'table', mtInspect, [tfReadOnly, tfOpenWorld],
    'Entries of the cheat table with addresses, types, current values and which are frozen or enabled. {tier}',
    Schema('"limit":{"type":"integer","minimum":1,"maximum":150},"cursor":{"type":"string","maxLength":16}'),
    @DoTableList);
  RegisterTool('table_add', 'Add a table entry', 'table', mtModify, [tfOpenWorld],
    'Adds an address (with optional pointer offsets), a group (group true) or an Auto Assembler script ' +
    'to the cheat table the person sees; value writes it, freeze keeps it. {tier}A script entry needs ' +
    'control, and script when it runs Lua or reads files.',
    Schema(Entry + ',"group":{"type":"boolean"},"parent_id":{"type":"integer","minimum":0}'), @DoTableAdd);
  RegisterTool('table_update', 'Change a table entry', 'table', mtModify, [tfDestructive, tfOpenWorld],
    'Changes description, address, offsets, type or value of an entry, freezes it or enables its script ' +
    '(active). {tier}Enabling a script needs control. Freezes end with your access.',
    Schema('"id":{"type":"integer","minimum":0},' + Entry, 'id'), @DoTableUpdate);
  RegisterTool('table_remove', 'Remove a table entry', 'table', mtModify, [tfDestructive],
    'Removes an entry and its children; undo_change brings them back. {tier}Enabled scripts must be ' +
    'disabled first.', Schema('"id":{"type":"integer","minimum":0}', 'id'), @DoTableRemove);
  RegisterTool('table_save', 'Save the table', 'table', mtModify, [],
    'Saves the cheat table as a .CT file in the tables folder. {tier}An existing file needs overwrite true.',
    Schema('"name":{"type":"string","maxLength":128},"overwrite":{"type":"boolean"}', 'name'), @DoTableSave);
  RegisterTool('table_load', 'Load a table', 'table', mtModify, [tfDestructive],
    'Loads a .CT file from the tables folder, merging or replacing. A table with Lua, forms, embedded ' +
    'files or computed addresses needs script, because loading runs them. {tier}',
    Schema('"name":{"type":"string","maxLength":128},"merge":{"type":"boolean"},"replace":{"type":"boolean"}',
      'name'), @DoTableLoad);

  RegisterResource('rageengine://table', 'table', 'Address table', 'Entries of the cheat table',
    'application/json', mtInspect, @ReadTableResource);
end;

end.
