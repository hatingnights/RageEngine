unit mcpengine;

{ Shared by the engine tools: runs work on the main thread against the granted process (with the
  script gate raised), resolves addresses, reads and writes typed values, keeps the log of the
  changes made by AI clients, and cleans up when a grant ends. }

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, commonTypeDefs, SysUtils, fpjson, mcpcore, mcpsafety;

const
  MAX_CHANGES = 1000;

type
  { One piece of engine work. Fill the fields on the HTTP thread, then Perform: Execute runs on the
    main thread once the target is checked, with Lua evaluation of text blocked. }
  TTargetWork = class
    Ctx: TMCPCallContext;
    Tier: TMCPTier;
    Output: TJSONObject;
    constructor Create(ACtx: TMCPCallContext; ATier: TMCPTier);
    destructor Destroy; override;
    procedure Run;
    procedure Execute; virtual; abstract;
  end;

  { A modification made by an AI client, listed by list_changes and undone by undo_change. }
  TAIChange = class
    Id: Integer;
    Kind: string;            // write, patch, script, table, freeze, alloc, symbol, pause
    Tier: TMCPTier;          // needed to undo it through a tool
    PID: DWORD;
    Created: QWord;          // process instance
    Summary: string;
    Time: TDateTime;
    Undone: Boolean;
    { Main thread, the same process still open. Raises EToolError. }
    procedure Revert(Force: Boolean); virtual; abstract;
    { Freezes and pauses must not outlive the grant. }
    function EndsWithGrant: Boolean; virtual;
    { False when reverting does not write to the process RageEngine has open. }
    function NeedsSameProcess: Boolean; virtual;
    procedure Describe(O: TJSONObject); virtual;
  end;

  { Bytes replaced in the process: typed writes and code patches. }
  TByteChange = class(TAIChange)
    Address: PtrUInt;
    OldBytes, NewBytes: TBytes;
    Code: Boolean;
    procedure Revert(Force: Boolean); override;
    procedure Describe(O: TJSONObject); override;
  end;

  TCleanupProc = procedure;

  TModuleRow = record
    Name, Path: string;
    Base, Size: PtrUInt;
  end;
  TModuleRows = array of TModuleRow;

{ Modules of a process as Windows lists them now. }
function ModuleRows(PID: DWORD): TModuleRows;

{ Runs Work on the main thread and returns its Output (the caller owns it); frees Work. }
function Perform(Work: TTargetWork; TimeoutMs: Cardinal = 15000): TJSONObject;

{ Main thread: the grant allows Tier and RageEngine still works on the granted process. }
procedure CheckTarget(Tier: TMCPTier);
{ Main thread: opens a process the way the GUI does. }
function OpenTarget(PID: DWORD; out Err: string): Boolean;

{ Main thread. Address expressions of Cheat Engine, without Lua. Steps receives the pointer chain. }
function ResolveAddress(const Expr: string; Steps: TJSONArray = nil): PtrUInt;
function AddressText(A: PtrUInt): string;
function ModuleOffset(A: PtrUInt): string;       // "game.exe+1A2B" or ''
function SymbolAt(A: PtrUInt): string;           // symbol+offset or ''
function ProtectionText(Protect: DWORD): string; // e.g. "RW-"
function RegionText(A: PtrUInt): string;         // protection of the page holding A, '' when free

function ReadBytes(A: PtrUInt; Size: Integer): TBytes;          // all of them, or read_failed
function ReadAvailable(A: PtrUInt; Size: Integer): TBytes;      // the readable prefix
procedure WriteBytes(A: PtrUInt; const B: TBytes; Code: Boolean = False);

function BytesText(const B: TBytes): string;     // "48 8B 05"
function ValueJson(const B: TBytes; Kind: TValueKind; Offset: Integer = 0): TJSONData;
{ The bytes of a value given as text (or a JSON number). Raises invalid_argument. }
function EncodeValue(Kind: TValueKind; const Text: string): TBytes;
function ValueText(Ctx: TMCPCallContext; const Name: string): string;
function KindArgument(Ctx: TMCPCallContext; const Name: string = 'type'): TValueKind;

{ changes; main thread }
procedure AddChange(C: TAIChange);
function ChangesJson(Offset, Limit: Integer): TJSONObject;
function FindChange(Id: Integer): TAIChange;
function ChangeCount: Integer;
function ChangeAt(I: Integer): TAIChange;    // 0 is the oldest
procedure UndoChange(C: TAIChange; Force: Boolean);
{ The person's "undo AI changes" button: newest first, only on the process they were made on. }
procedure UndoAllChanges(out Done, Failed: Integer; out Report: string);
function PendingChangeCount: Integer;

procedure RegisterGrantCleanup(Proc: TCleanupProc);
procedure GrantEnded(const Reason: string);

{ Schema fragments shared by the tools. }
const
  AddressSchema = '"address":{"type":"string","maxLength":512,"description":"0x7FF6..., module+offset, symbol or [pointer]+offset"}';
  TypeSchema = '"type":{"type":"string","enum":["i8","u8","i16","u16","i32","u32","i64","u64","f32","f64","string_utf8","string_utf16","bytes"]}';

implementation

uses
  Forms, jwatlhelp32, mcpaccess, mcpdispatch, ragescriptgate, NewKernelHandler, ProcessHandlerUnit,
  symbolhandler, symbolhandlerstructs, CEFuncProc, MainUnit;

var
  Changes: array of TAIChange;
  NextChange: Integer = 0;
  Cleanups: array of TCleanupProc;

function ModuleRows(PID: DWORD): TModuleRows;
const
  WOW_FLAG = $10;          // TH32CS_SNAPMODULE32
var
  Snap: THandle;
  E: MODULEENTRY32W;
  N, I: Integer;
  Listed: Boolean;
begin
  Result := nil;
  N := 0;
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPMODULE or WOW_FLAG, PID);
  if Snap = INVALID_HANDLE_VALUE then Exit;
  try
    E.dwSize := SizeOf(E);
    if Module32FirstW(Snap, E) then
      repeat
        // for a 32 bit process Windows names the program itself in both of its module lists
        Listed := False;
        for I := 0 to N - 1 do
          if Result[I].Base = PtrUInt(E.modBaseAddr) then Listed := True;
        if Listed then Continue;
        if N >= Length(Result) then SetLength(Result, N * 2 + 64);
        Result[N].Name := UTF8Encode(UnicodeString(PWideChar(@E.szModule[0])));
        Result[N].Path := UTF8Encode(UnicodeString(PWideChar(@E.szExePath[0])));
        Result[N].Base := PtrUInt(E.modBaseAddr);
        Result[N].Size := E.modBaseSize;
        Inc(N);
      until not Module32NextW(Snap, E);
  finally
    CloseHandle(Snap);
  end;
  SetLength(Result, N);
end;

{ ---- running on the target ------------------------------------------------------------------------ }

constructor TTargetWork.Create(ACtx: TMCPCallContext; ATier: TMCPTier);
begin
  inherited Create;
  Ctx := ACtx;
  Tier := ATier;
end;

destructor TTargetWork.Destroy;
begin
  Output.Free;
  inherited Destroy;
end;

procedure TTargetWork.Run;
begin
  // the engine is not reentrant: nothing runs on the process while a dialog is in the middle of something
  if Application.ModalLevel > 0 then
    raise EToolError.CreateTool('busy_ui', 'A dialog is open in RageEngine', 'Ask the person to close it, then retry');
  CheckTarget(Tier);
  if Ctx <> nil then Ctx.Target := Access.TargetText;
  Inc(RageNoScript);
  try
    Execute;
  finally
    Dec(RageNoScript);
  end;
end;

function Perform(Work: TTargetWork; TimeoutMs: Cardinal): TJSONObject;
begin
  try
    // fail fast on the HTTP thread; Run checks again where it matters
    Access.Check(Work.Tier);
    RunOnMain(@Work.Run, TimeoutMs, Work.Ctx);
    Result := Work.Output;
    Work.Output := nil;
  finally
    // safe: RunOnMain returns only when Run finished or will never start
    Work.Free;
  end;
end;

procedure CheckTarget(Tier: TMCPTier);
var
  T, Current: TProcessIdentity;
  Err: string;
begin
  if DispatchStopping then raise EToolError.CreateTool('cancelled', 'The server is stopping');
  Access.Check(Tier);
  T := Access.Target;
  if ProcessHandler.processid <> T.PID then
  begin
    Access.Revoke('process_changed');
    raise EToolError.CreateTool('process_changed', 'RageEngine is working on another process: the grant ended',
      'Ask for access again with request_access');
  end;
  if (processhandle = 0) or not QueryIdentity(T.PID, Current, Err) or not SameProcess(Current, T) then
  begin
    Access.Revoke('process_exited');
    raise EToolError.CreateTool('process_exited', T.Name + ' has ended',
      'Ask for access to the new process with request_access');
  end;
end;

function OpenTarget(PID: DWORD; out Err: string): Boolean;
var
  H: THandle;
  OldName: string;
  OldProcess: DWORD;
  OldHandle: THandle;
begin
  Err := '';
  if (ProcessHandler.processid = PID) and (processhandle <> 0) then Exit(True);
  // try first: a failed open in the engine would leave the window without any process
  H := Windows.OpenProcess(PROCESS_ALL_ACCESS, False, PID);
  if H = 0 then
  begin
    Err := 'Windows refused to open process ' + IntToStr(PID) + ': ' + SysErrorMessage(GetLastError);
    Exit(False);
  end;
  CloseHandle(H);
  if (Application.ModalLevel > 0) or not MainForm.openprocessPrologue then
  begin
    Err := 'RageEngine is busy; close any open dialog first';
    Exit(False);
  end;
  DetachIfPossible;
  OldName := Copy(MainForm.ProcessLabel.Caption, Pos('-', MainForm.ProcessLabel.Caption) + 1, MaxInt);
  OldProcess := ProcessHandler.processid;
  OldHandle := processhandle;
  ProcessHandler.processid := PID;
  Open_Process;
  if processhandle = 0 then
  begin
    Err := 'RageEngine could not open process ' + IntToStr(PID);
    Exit(False);
  end;
  MainForm.ProcessLabel.Caption := IntToHex(PID, 8) + '-' + GetProcessNameFromProcessID(PID);
  MainForm.openProcessEpilogue(OldName, OldProcess, OldHandle, True);
  Result := True;
end;

{ ---- addresses ------------------------------------------------------------------------------------ }

function AddressText(A: PtrUInt): string;
begin
  Result := '0x' + IntToHex(A, 1);
end;

function LookupName(const Expr: string; out A: PtrUInt): Boolean;
var
  Bad: Boolean;
begin
  A := symhandler.getAddressFromName(Expr, False, Bad, nil, False);
  if Bad then
  begin
    // a module loaded after the process was opened
    symhandler.reinitialize(False);
    A := symhandler.getAddressFromName(Expr, False, Bad, nil, False);
  end;
  Result := not Bad;
end;

function PointerAt(A: PtrUInt): PtrUInt;
var
  B: TBytes;
begin
  B := ReadBytes(A, ProcessHandler.pointersize);
  Result := 0;
  Move(B[0], Result, Length(B));
end;

{ Works out the brackets from the inside, recording each pointer read. }
function ResolveChain(const Expr: string; Steps: TJSONArray; Depth: Integer): PtrUInt;
var
  S, Inner: string;
  I, J, Level: Integer;
  Quote: Boolean;
  At, Value: PtrUInt;
begin
  if Depth > 16 then raise EToolError.CreateTool('invalid_address', 'Too many nested pointers');
  S := Expr;
  I := 1;
  Quote := False;
  while I <= Length(S) do
  begin
    if S[I] = '"' then Quote := not Quote
    else if (S[I] = '[') and not Quote then
    begin
      Level := 1;
      J := I;
      while Level > 0 do
      begin
        Inc(J);
        if S[J] = '[' then Inc(Level)
        else if S[J] = ']' then Dec(Level);
      end;
      Inner := Copy(S, I + 1, J - I - 1);
      At := ResolveChain(Inner, Steps, Depth + 1);
      try
        Value := PointerAt(At);
      except
        on E: EToolError do
          raise EToolError.CreateTool('invalid_address', 'Broken pointer chain: cannot read ' +
            AddressText(At) + ' for [' + Inner + ']', 'Check each step with resolve_address');
      end;
      if Steps <> nil then
        Steps.Add(TJSONObject.Create(['expression', '[' + Inner + ']', 'read_at', AddressText(At),
          'value', AddressText(Value)]));
      S := Copy(S, 1, I - 1) + IntToHex(Value, 1) + Copy(S, J + 1, MaxInt);
      Continue;
    end;
    Inc(I);
  end;
  if not LookupName(S, Result) then
    raise EToolError.CreateTool('invalid_address', 'Cannot resolve "' + S + '"',
      'Use list_modules for module names; symbols can still be loading for a few seconds after a process is opened');
end;

function ResolveAddress(const Expr: string; Steps: TJSONArray): PtrUInt;
var
  Why: string;
begin
  if not CheckAddressExpression(Expr, Why) then
    raise EToolError.CreateTool('invalid_address', 'Not an address expression: ' + Why,
      'Examples: 0x1400012A0, game.exe+1A2B, [game.exe+2F0]+18');
  Result := ResolveChain(Trim(Expr), Steps, 0);
end;

function ModuleOffset(A: PtrUInt): string;
var
  Info: TModuleInfo;
begin
  Result := '';
  if symhandler.getmodulebyaddress(A, Info) then
  begin
    Result := Info.modulename;
    if (Pos(' ', Result) > 0) or (Pos('+', Result) > 0) or (Pos('-', Result) > 0) then Result := '"' + Result + '"';
    if A <> Info.baseaddress then Result := Result + '+' + IntToHex(A - Info.baseaddress, 1);
  end;
end;

function SymbolAt(A: PtrUInt): string;
var
  Found: Boolean;
begin
  Result := symhandler.getNameFromAddress(A, True, False, False, nil, @Found);
  if not Found then Result := '';
end;

function ProtectionText(Protect: DWORD): string;
begin
  Result := '---';
  case Protect and $FF of
    PAGE_READONLY: Result := 'R--';
    PAGE_READWRITE: Result := 'RW-';
    PAGE_WRITECOPY: Result := 'RC-';
    PAGE_EXECUTE: Result := '--X';
    PAGE_EXECUTE_READ: Result := 'R-X';
    PAGE_EXECUTE_READWRITE: Result := 'RWX';
    PAGE_EXECUTE_WRITECOPY: Result := 'RCX';
  end;
  if Protect and PAGE_GUARD <> 0 then Result := Result + ' guard';
end;

function RegionText(A: PtrUInt): string;
var
  M: TMemoryBasicInformation;
begin
  FillChar(M, SizeOf(M), 0);
  if (VirtualQueryEx(processhandle, Pointer(A), M, SizeOf(M)) = 0) or (M.State <> MEM_COMMIT) then Exit('');
  Result := ProtectionText(M.Protect);
end;

{ ---- memory --------------------------------------------------------------------------------------- }

function ReadAvailable(A: PtrUInt; Size: Integer): TBytes;
var
  Done: PtrUInt;
  Got: Integer;
  Part: Integer;
begin
  SetLength(Result, Size);
  Done := 0;
  if (Size > 0) and ReadProcessMemory(processhandle, Pointer(A), @Result[0], Size, Done) and (Done = PtrUInt(Size)) then
    Exit;
  // page by page up to the first unreadable one
  Got := 0;
  while Got < Size do
  begin
    Part := 4096 - Integer((A + PtrUInt(Got)) and $FFF);
    if Part > Size - Got then Part := Size - Got;
    Done := 0;
    if not ReadProcessMemory(processhandle, Pointer(A + PtrUInt(Got)), @Result[Got], Part, Done) then Break;
    Inc(Got, Done);
    if Done <> PtrUInt(Part) then Break;
  end;
  SetLength(Result, Got);
end;

function ReadBytes(A: PtrUInt; Size: Integer): TBytes;
begin
  Result := ReadAvailable(A, Size);
  if Length(Result) <> Size then
    raise EToolError.CreateTool('read_failed', 'Cannot read ' + IntToStr(Size) + ' bytes at ' + AddressText(A),
      'Check the address with resolve_address or list_memory_regions');
end;

procedure WriteBytes(A: PtrUInt; const B: TBytes; Code: Boolean);
var
  Old, Dummy: DWORD;
  Done: PtrUInt;
  Changed, Ok: Boolean;
begin
  if Length(B) = 0 then Exit;
  Changed := VirtualProtectEx(processhandle, Pointer(A), Length(B), PAGE_EXECUTE_READWRITE, Old);
  Done := 0;
  Ok := WriteProcessMemory(processhandle, Pointer(A), @B[0], Length(B), Done) and (Done = PtrUInt(Length(B)));
  if Changed then VirtualProtectEx(processhandle, Pointer(A), Length(B), Old, Dummy);
  if Code then FlushInstructionCache(processhandle, Pointer(A), Length(B));
  if not Ok then
    raise EToolError.CreateTool('write_failed', 'Cannot write ' + IntToStr(Length(B)) + ' bytes at ' + AddressText(A));
end;

{ ---- values --------------------------------------------------------------------------------------- }

function BytesText(const B: TBytes): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(B) do
  begin
    if I > 0 then Result := Result + ' ';
    Result := Result + IntToHex(B[I], 2);
  end;
end;

function ValueJson(const B: TBytes; Kind: TValueKind; Offset: Integer): TJSONData;
var
  Size, I: Integer;
  U: QWord;
  S32: Single;
  D64: Double;
  W: UnicodeString;
  S: string;

  function Float(V: Double): TJSONData;
  begin
    if V <> V then Result := TJSONString.Create('NaN')
    else if (V > 1.7e308) or (V < -1.7e308) then Result := TJSONString.Create('Infinity')
    else Result := TJSONFloatNumber.Create(V);
  end;

begin
  Size := ValueKindSize(Kind);
  if (Size > 0) and (Offset + Size > Length(B)) then Exit(TJSONNull.Create);
  U := 0;
  if Size > 0 then Move(B[Offset], U, Size);
  case Kind of
    vkI8: Result := TJSONIntegerNumber.Create(ShortInt(U));
    vkU8, vkU16: Result := TJSONIntegerNumber.Create(Integer(U));
    vkI16: Result := TJSONIntegerNumber.Create(SmallInt(U));
    vkI32: Result := TJSONIntegerNumber.Create(LongInt(U));
    vkU32: Result := TJSONInt64Number.Create(Int64(U));
    vkI64: Result := TJSONString.Create(IntToStr(Int64(U)));
    vkU64: Result := TJSONString.Create(IntToStr(U));
    vkF32:
      begin
        if (U and $7F800000) = $7F800000 then
        begin
          if U and $007FFFFF <> 0 then Exit(TJSONString.Create('NaN'));
          Exit(TJSONString.Create('Infinity'));
        end;
        Move(B[Offset], S32, 4);
        Result := Float(S32);
      end;
    vkF64:
      begin
        if (U and QWord($7FF0000000000000)) = QWord($7FF0000000000000) then
        begin
          if U and QWord($000FFFFFFFFFFFFF) <> 0 then Exit(TJSONString.Create('NaN'));
          Exit(TJSONString.Create('Infinity'));
        end;
        Move(B[Offset], D64, 8);
        Result := Float(D64);
      end;
    vkUtf8:
      begin
        I := Offset;
        while (I < Length(B)) and (B[I] <> 0) do Inc(I);
        SetString(S, PAnsiChar(@B[0]) + Offset, I - Offset);
        Result := TJSONString.Create(S);
      end;
    vkUtf16:
      begin
        W := '';
        I := Offset;
        while (I + 1 < Length(B)) and ((B[I] <> 0) or (B[I + 1] <> 0)) do
        begin
          W := W + WideChar(B[I] or (B[I + 1] shl 8));
          Inc(I, 2);
        end;
        Result := TJSONString.Create(UTF8Encode(W));
      end;
  else
    Result := TJSONString.Create(BytesText(Copy(B, Offset, Length(B) - Offset)));
  end;
end;

function EncodeValue(Kind: TValueKind; const Text: string): TBytes;
var
  U: QWord;
  D: Double;
  S32: Single;
  W: UnicodeString;
  Mask: TBytes;

  procedure Bad(const What: string);
  begin
    raise EToolError.CreateTool('invalid_argument', '"' + CleanText(Text, 40) + '" is not ' + What,
      'Numbers: decimal or 0x hex, floats with a dot; no expressions');
  end;

begin
  Result := nil;
  case Kind of
    vkI8..vkU64:
      begin
        if not TryParseInteger(Kind, Text, U) then Bad('a ' + ValueKindNames[Kind] + ' value');
        SetLength(Result, ValueKindSize(Kind));
        Move(U, Result[0], Length(Result));
      end;
    vkF32:
      begin
        if not TryParseFloat(Text, D) or (Abs(D) > 3.4e38) then Bad('a 32-bit float');
        S32 := D;
        SetLength(Result, 4);
        Move(S32, Result[0], 4);
      end;
    vkF64:
      begin
        if not TryParseFloat(Text, D) then Bad('a number');
        SetLength(Result, 8);
        Move(D, Result[0], 8);
      end;
    vkUtf8:
      begin
        if Text = '' then Bad('a non empty string');
        SetLength(Result, Length(Text));
        Move(Text[1], Result[0], Length(Text));
      end;
    vkUtf16:
      begin
        W := UTF8Decode(Text);
        if W = '' then Bad('a non empty string');
        SetLength(Result, Length(W) * 2);
        Move(W[1], Result[0], Length(Result));
      end;
  else
    if not TryParseByteList(Text, False, Result, Mask) then Bad('a list of hex bytes such as "90 90"');
  end;
end;

function ValueText(Ctx: TMCPCallContext; const Name: string): string;
var
  D: TJSONData;
  F: TFormatSettings;
begin
  D := Ctx.Args.Find(Name);
  if (D = nil) or (D.JSONType = jtNull) then Exit('');
  case D.JSONType of
    jtString: Result := D.AsString;
    jtNumber:
      if TJSONNumber(D).NumberType = ntFloat then
      begin
        F := DefaultFormatSettings;
        F.DecimalSeparator := '.';
        if (Frac(D.AsFloat) = 0) and (Abs(D.AsFloat) < 1e15) then Result := IntToStr(Round(D.AsFloat))
        else Result := FloatToStr(D.AsFloat, F);
      end
      else
        Result := D.AsString;
  else
    raise EToolError.CreateTool('invalid_argument', Name + ' must be a string or a number');
  end;
  if Length(Result) > 4096 then raise EToolError.CreateTool('too_large', Name + ' is too long');
end;

function KindArgument(Ctx: TMCPCallContext; const Name: string): TValueKind;
begin
  if not TryValueKind(Ctx.Str(Name, 'i32'), Result) then
    raise EToolError.CreateTool('invalid_argument', 'Unknown type: ' + Ctx.Str(Name));
end;

{ ---- changes -------------------------------------------------------------------------------------- }

function TAIChange.NeedsSameProcess: Boolean;
begin
  Result := True;
end;

function TAIChange.EndsWithGrant: Boolean;
begin
  Result := False;
end;

procedure TAIChange.Describe(O: TJSONObject);
begin
end;

procedure TByteChange.Revert(Force: Boolean);
var
  Current: TBytes;
begin
  Current := ReadBytes(Address, Length(NewBytes));
  if not Force and not CompareMem(@Current[0], @NewBytes[0], Length(NewBytes)) then
    raise EToolError.CreateTool('conflict', 'The bytes at ' + AddressText(Address) + ' changed since (now ' +
      BytesText(Current) + ')', 'Use force true to write the old bytes anyway');
  WriteBytes(Address, OldBytes, Code);
end;

procedure TByteChange.Describe(O: TJSONObject);
begin
  O.Add('address', AddressText(Address));
  O.Add('old_bytes', BytesText(OldBytes));
  O.Add('new_bytes', BytesText(NewBytes));
end;

procedure AddChange(C: TAIChange);
var
  I, J: Integer;
  T: TProcessIdentity;
begin
  T := Access.Target;
  Inc(NextChange);
  C.Id := NextChange;
  C.PID := T.PID;
  C.Created := T.Created;
  C.Time := Now;
  if Length(Changes) >= MAX_CHANGES then
  begin
    // drop the oldest already undone, else the oldest
    J := 0;
    for I := 0 to High(Changes) do
      if Changes[I].Undone then
      begin
        J := I;
        Break;
      end;
    Changes[J].Free;
    for I := J to High(Changes) - 1 do Changes[I] := Changes[I + 1];
    SetLength(Changes, Length(Changes) - 1);
  end;
  SetLength(Changes, Length(Changes) + 1);
  Changes[High(Changes)] := C;
  Core.Touch;
end;

function ChangeJson(C: TAIChange): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('change_id', C.Id);
  Result.Add('kind', C.Kind);
  Result.Add('summary', C.Summary);
  Result.Add('time', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', C.Time));
  Result.Add('pid', Int64(C.PID));
  Result.Add('undone', C.Undone);
  C.Describe(Result);
end;

function ChangesJson(Offset, Limit: Integer): TJSONObject;
var
  Items: TJSONArray;
  I: Integer;
begin
  Items := TJSONArray.Create;
  // newest first
  I := High(Changes) - Offset;
  while (I >= 0) and (Items.Count < Limit) do
  begin
    Items.Add(ChangeJson(Changes[I]));
    Dec(I);
  end;
  Result := TJSONObject.Create;
  Result.Add('changes', Items);
  Result.Add('total', Length(Changes));
  AddNextCursor(Result, Offset + Items.Count, Length(Changes));
end;

function FindChange(Id: Integer): TAIChange;
var
  I: Integer;
begin
  for I := 0 to High(Changes) do
    if Changes[I].Id = Id then Exit(Changes[I]);
  Result := nil;
end;

function ChangeCount: Integer;
begin
  Result := Length(Changes);
end;

function ChangeAt(I: Integer): TAIChange;
begin
  Result := Changes[I];
end;

{ The process the change was made on is the one RageEngine has open now. }
function OnSameProcess(C: TAIChange): Boolean;
var
  Id: TProcessIdentity;
  Err: string;
begin
  Result := (ProcessHandler.processid = C.PID) and (processhandle <> 0)
    and QueryIdentity(C.PID, Id, Err) and (Id.Created = C.Created);
end;

procedure UndoChange(C: TAIChange; Force: Boolean);
begin
  if C.Undone then raise EToolError.CreateTool('conflict', 'Change ' + IntToStr(C.Id) + ' is already undone');
  if C.NeedsSameProcess and not OnSameProcess(C) then
    raise EToolError.CreateTool('process_changed', 'Change ' + IntToStr(C.Id) + ' was made on another process instance');
  Inc(RageNoScript);
  try
    C.Revert(Force);
  finally
    Dec(RageNoScript);
  end;
  C.Undone := True;
  Core.Touch;
end;

procedure UndoAllChanges(out Done, Failed: Integer; out Report: string);
var
  I: Integer;
begin
  Done := 0;
  Failed := 0;
  Report := '';
  for I := High(Changes) downto 0 do
    if not Changes[I].Undone then
    try
      UndoChange(Changes[I], False);
      Inc(Done);
    except
      on E: Exception do
      begin
        Inc(Failed);
        if Failed <= 5 then Report := Report + '#' + IntToStr(Changes[I].Id) + ' ' + Changes[I].Summary + ': ' + E.Message + LineEnding;
      end;
    end;
  Core.Log('person', 'undo_all', 'ok', IntToStr(Done) + ' undone, ' + IntToStr(Failed) + ' not', 0);
end;

function PendingChangeCount: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to High(Changes) do
    if not Changes[I].Undone then Inc(Result);
end;

procedure RegisterGrantCleanup(Proc: TCleanupProc);
begin
  SetLength(Cleanups, Length(Cleanups) + 1);
  Cleanups[High(Cleanups)] := Proc;
end;

type
  TCleanupRunner = class
    procedure Run(const Reason: string);
  end;

var
  Runner: TCleanupRunner;

procedure TCleanupRunner.Run(const Reason: string);
begin
  GrantEnded(Reason);
end;

procedure GrantEnded(const Reason: string);
var
  I: Integer;
begin
  CancelAllJobs('access ended: ' + Reason);
  for I := 0 to High(Cleanups) do
  try
    Cleanups[I]();
  except
    on E: Exception do Core.Log('system', 'cleanup', 'error', E.Message, 0);
  end;
  // freezes and pauses end with the grant; writes and patches stay and can be undone by the person
  for I := High(Changes) downto 0 do
    if not Changes[I].Undone and Changes[I].EndsWithGrant then
    try
      if OnSameProcess(Changes[I]) then
      begin
        Changes[I].Revert(True);
        Core.Log('system', 'undo', 'ok', Changes[I].Summary, 0);
      end;
      Changes[I].Undone := True;
    except
      on E: Exception do Core.Log('system', 'undo', 'error', Changes[I].Summary + ': ' + E.Message, 0);
    end;
end;

initialization
  Runner := TCleanupRunner.Create;
  Access.OnCleanup := @Runner.Run;

finalization
  if Access <> nil then Access.OnCleanup := nil;
  while Length(Changes) > 0 do
  begin
    Changes[High(Changes)].Free;
    SetLength(Changes, Length(Changes) - 1);
  end;
  FreeAndNil(Runner);

end.
