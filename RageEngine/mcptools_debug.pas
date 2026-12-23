unit mcptools_debug;

{ The debugger for AI clients ("control"): watches that record which instructions write, access or
  execute an address, and breaking and stepping. Breakpoint callbacks run on the main thread (the
  debug thread synchronizes to it), record and let the program continue. Everything the AI set is
  removed when its access ends, and the debugger is detached if the AI attached it. }

{$mode objfpc}{$H+}

interface

procedure RegisterDebugTools;

implementation

uses
  Windows, Classes, commonTypeDefs, SysUtils, fpjson,
  mcpcore, mcpsafety, mcpaccess, mcpengine,
  jwatlhelp32, CEDebugger, debughelper, debugeventhandler, DebuggerInterfaceAPIWrapper, debuggertypedefinitions,
  breakpointtypedef, contexthandler, disassembler, ProcessHandlerUnit, CEFuncProc;

const
  MAX_INSTRUCTIONS = 200;
  MAX_WATCHES = 4;

type
  THit = record
    Instruction: PtrUInt;
    Text, ModuleName: string;
    Count: Int64;
    Thread: DWORD;
    Registers: string;     // "RAX=1 RBX=2 ..."
  end;

  TWatch = class
    Id, Kind: string;
    Address: PtrUInt;
    Size: Integer;
    Breakpoint: PBreakpoint;
    Active, Break_: Boolean;
    Total: Int64;
    Hits: array of THit;
    Ips: array of PtrUInt;      // raw instruction pointer of each hit entry
    function OnHit(bp: pointer; Context: pointer): Boolean;
    function Json(Limit: Integer): TJSONObject;
  end;

  TDebugWork = class(TTargetWork)
    Action, WatchId, Kind, Expr: string;
    Size, Limit: Integer;
    Over: Boolean;
    procedure Execute; override;
  private
    procedure Debugger;
    procedure Start;
    procedure Stop;
    procedure Context;
  end;

var
  // never freed while running: the debugger still looks at the callback object when it cleans up
  Watches: TFPList;
  NextWatch: Integer = 0;
  AttachedByAI: Boolean = False;

function Registers(Context: pointer): string;
var
  C: TContextInfo;
  List: PContextElementRegisterList;
  I: Integer;
begin
  Result := '';
  C := getBestContextHandler;
  if C = nil then Exit;
  List := C.getGeneralPurposeRegisters;
  if List = nil then Exit;
  for I := 0 to High(List^) do
    Result := Result + List^[I].name + '=' + IntToHex(List^[I].getValue(Context), 1) + ' ';
  Result := Trim(Result);
end;

function InstructionPointer(Context: pointer): PtrUInt;
var
  C: TContextInfo;
begin
  Result := 0;
  C := getBestContextHandler;
  if (C <> nil) and (C.InstructionPointerRegister <> nil) then
    Result := C.InstructionPointerRegister^.getValue(Context);
end;

function DisassembleAt(A: PtrUInt): string;
var
  D: TDisassembler;
  At: PtrUInt;
  Description: string;
begin
  D := TDisassembler.Create;
  try
    D.showsymbols := True;
    D.showmodules := True;
    At := A;
    D.disassemble(At, Description);
    Result := Trim(D.LastDisassembleData.prefix + ' ' + D.LastDisassembleData.opcode) + ' ' +
      D.LastDisassembleData.parameters;
  finally
    D.Free;
  end;
end;

function TWatch.OnHit(bp: pointer; Context: pointer): Boolean;
var
  Ip, At: PtrUInt;
  I, N: Integer;
  D: TDisassembler;
  Description: string;
  H: THit;
begin
  Result := False;   // let the program continue
  if not Active then Exit;
  if Break_ then
  begin
    Inc(Total);
    Exit(True);      // stay stopped for debug_context and debug_step
  end;
  Ip := InstructionPointer(Context);
  Inc(Total);
  for I := 0 to High(Ips) do
    if Ips[I] = Ip then
    begin
      Inc(Hits[I].Count);
      Exit;
    end;
  if Length(Hits) >= MAX_INSTRUCTIONS then Exit;
  At := Ip;
  // a data breakpoint fires after the instruction: step back to it (REP stays on itself)
  if (Kind <> 'execute') and (CurrentDebuggerInterface <> nil) and CurrentDebuggerInterface.watchpointsTriggerAfterExecution then
  begin
    D := TDisassembler.Create;
    try
      D.disassemble(At, Description);
      At := Ip;
      if (ProcessHandler.SystemArchitecture <> archX86) or (Copy(D.LastDisassembleData.opcode, 1, 3) <> 'REP') then
        At := previousopcode(Ip, D);
    finally
      D.Free;
    end;
  end;
  H.Instruction := At;
  H.Text := DisassembleAt(At);
  H.ModuleName := ModuleOffset(At);
  H.Count := 1;
  H.Thread := 0;
  if (debuggerthread <> nil) and (TDebuggerThread(debuggerthread).CurrentThread <> nil) then
    H.Thread := TDebuggerThread(debuggerthread).CurrentThread.ThreadId;
  H.Registers := Registers(Context);
  N := Length(Hits);
  SetLength(Hits, N + 1);
  SetLength(Ips, N + 1);
  Hits[N] := H;
  Ips[N] := Ip;
end;

function TWatch.Json(Limit: Integer): TJSONObject;
var
  Items: TJSONArray;
  Item: TJSONObject;
  Order: array of Integer;
  I, J, T: Integer;
begin
  Result := TJSONObject.Create(['watch_id', Id, 'kind', Kind, 'address', AddressText(Address), 'size', Size,
    'active', Active, 'total_hits', Total]);
  SetLength(Order, Length(Hits));
  for I := 0 to High(Order) do Order[I] := I;
  // most frequent first
  for I := 1 to High(Order) do
  begin
    T := Order[I];
    J := I - 1;
    while (J >= 0) and (Hits[Order[J]].Count < Hits[T].Count) do
    begin
      Order[J + 1] := Order[J];
      Dec(J);
    end;
    Order[J + 1] := T;
  end;
  Items := TJSONArray.Create;
  for I := 0 to High(Order) do
  begin
    if Items.Count >= Limit then Break;
    with Hits[Order[I]] do
    begin
      Item := TJSONObject.Create(['address', AddressText(Instruction), 'module_offset', ModuleName,
        'instruction', Text, 'count', Count, 'thread', Int64(Thread), 'registers', Registers]);
    end;
    Items.Add(Item);
  end;
  Result.Add('instructions', Items);
  if Length(Hits) > Items.Count then Result.Add('truncated', True);
end;

function FindWatch(const Id: string): TWatch;
var
  I: Integer;
begin
  for I := 0 to Watches.Count - 1 do
    if (TWatch(Watches[I]).Id = Id) then Exit(TWatch(Watches[I]));
  raise EToolError.CreateTool('not_found', 'No watch "' + CleanText(Id, 32) + '"', 'Start one with watch_start');
end;

function ActiveWatches: Integer;
var
  I: Integer;
begin
  Result := 0;
  for I := 0 to Watches.Count - 1 do
    if TWatch(Watches[I]).Active then Inc(Result);
end;

function Attached: Boolean;
begin
  Result := debuggerthread <> nil;
end;

procedure Attach;
begin
  if Attached then Exit;
  if not startdebuggerifneeded(False) or not Attached then
    raise EToolError.CreateTool('debugger_unavailable', 'The debugger could not attach to this process',
      'Another debugger may be attached; the person can change the debugger method in the settings');
  AttachedByAI := True;
end;

{ Continue a thread stopped at a breakpoint, else nothing. }
procedure ContinueIfStopped(Option: TContinueOption);
begin
  if Attached and TDebuggerThread(debuggerthread).isWaitingToContinue then
    TDebuggerThread(debuggerthread).ContinueDebugging(Option);
end;

function GetThreadContextRaw(Thread: THandle; Context: Pointer): BOOL; stdcall;
  external 'kernel32.dll' name 'GetThreadContext';
function SetThreadContextRaw(Thread: THandle; Context: Pointer): BOOL; stdcall;
  external 'kernel32.dll' name 'SetThreadContext';
function Wow64GetThreadContextRaw(Thread: THandle; Context: Pointer): BOOL; stdcall;
  external 'kernel32.dll' name 'Wow64GetThreadContext';
function Wow64SetThreadContextRaw(Thread: THandle; Context: Pointer): BOOL; stdcall;
  external 'kernel32.dll' name 'Wow64SetThreadContext';

{ Lets the debug thread finish whatever it is handling: it waits for the main thread for each hit. }
procedure Settle(Ms: QWord);
var
  Start: QWord;
begin
  Start := GetTickCount64;
  repeat
    CheckSynchronize(10);
  until GetTickCount64 - Start >= Ms;
end;

{ Clears the debug registers of every thread that still point into one of the removed watches. The
  engine can write an older context back while it handles a hit; with the debugger gone, such a
  leftover breakpoint raises an exception nobody handles and the program dies. }
procedure ClearRegisters(PID: DWORD; const Removed: array of TWatch);
var
  Buffer: array[0..1232 + 16] of Byte;
  Base: PByte;
  Wow: BOOL;
  Snap, Thread: THandle;
  E: THREADENTRY32;

  function Watched(A: QWord): Boolean;
  var
    I: Integer;
  begin
    Result := False;
    for I := 0 to High(Removed) do
      if (A >= Removed[I].Address) and (A < Removed[I].Address + PtrUInt(Removed[I].Size)) then Exit(True);
  end;

  { offsets of Dr0..Dr3 and Dr7 in the CONTEXT of this kind of thread, and their width }
  procedure Clear(FlagsAt, DrAt, Dr7At, Width: Integer; Flags: DWORD);
  var
    I: Integer;
    A, Dr7: QWord;
    Changed, Got: Boolean;
  begin
    FillChar(Buffer, SizeOf(Buffer), 0);
    PDWORD(Base + FlagsAt)^ := Flags;
    if Wow then Got := Wow64GetThreadContextRaw(Thread, Base) else Got := GetThreadContextRaw(Thread, Base);
    if not Got then Exit;
    Dr7 := 0;
    Move((Base + Dr7At)^, Dr7, Width);
    Changed := False;
    for I := 0 to 3 do
    begin
      A := 0;
      Move((Base + DrAt + I * Width)^, A, Width);
      if (Dr7 and (QWord(3) shl (2 * I)) <> 0) and Watched(A) then
      begin
        Dr7 := Dr7 and not (QWord(3) shl (2 * I));
        FillChar((Base + DrAt + I * Width)^, Width, 0);
        Changed := True;
      end;
    end;
    if not Changed then Exit;
    Move(Dr7, (Base + Dr7At)^, Width);
    PDWORD(Base + FlagsAt)^ := Flags;
    if Wow then Wow64SetThreadContextRaw(Thread, Base) else SetThreadContextRaw(Thread, Base);
  end;

begin
  if (Length(Removed) = 0) or (PID = 0) then Exit;
  Base := PByte((PtrUInt(@Buffer[0]) + 15) and not PtrUInt(15));
  Wow := not ProcessHandler.is64Bit;
  Snap := CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
  if Snap = INVALID_HANDLE_VALUE then Exit;
  try
    E.dwSize := SizeOf(E);
    if Thread32First(Snap, E) then
      repeat
        if E.th32OwnerProcessID <> PID then Continue;
        // suspend and resume, get and set context
        Thread := OpenThread($0002 or $0008 or $0010, False, E.th32ThreadID);
        if Thread = 0 then Continue;
        if SuspendThread(Thread) <> DWORD(-1) then
        begin
          if Wow then Clear(0, 4, 24, 4, $00010010)           // WOW64_CONTEXT
          else Clear($30, $48, $70, 8, $00100010);            // CONTEXT, AMD64
          ResumeThread(Thread);
        end;
        CloseHandle(Thread);
      until not Thread32Next(Snap, E);
  finally
    CloseHandle(Snap);
  end;
end;

procedure RemoveWatch(W: TWatch);
var
  BP: PBreakpoint;
begin
  if not W.Active then Exit;
  W.Active := False;
  // the debugger may have been restarted meanwhile: only remove what is still there
  if Attached and (W.Breakpoint <> nil) then
  begin
    BP := TDebuggerThread(debuggerthread).isBreakpoint(W.Address, 0, True);
    if (BP <> nil) and ((BP = W.Breakpoint) or (BP^.owner = W.Breakpoint)) then
      TDebuggerThread(debuggerthread).RemoveBreakpoint(W.Breakpoint);
  end;
  W.Breakpoint := nil;
  if W.Break_ then ContinueIfStopped(co_run);
end;

{ Removes watches and makes sure nothing of them is left in the threads. }
procedure RemoveWatches(const Which: array of TWatch);
var
  Removed: array of TWatch;
  I, N: Integer;
begin
  Removed := nil;
  N := 0;
  for I := 0 to High(Which) do
    if Which[I].Active then
    begin
      SetLength(Removed, N + 1);
      Removed[N] := Which[I];
      Inc(N);
      RemoveWatch(Which[I]);
    end;
  if (N = 0) or not Attached then Exit;
  Settle(250);
  ClearRegisters(ProcessHandler.processid, Removed);
  Settle(150);     // a hit already raised still reaches the debugger
end;

procedure RemoveAllWatches;
var
  All: array of TWatch;
  I: Integer;
begin
  SetLength(All, Watches.Count);
  for I := 0 to Watches.Count - 1 do All[I] := TWatch(Watches[I]);
  RemoveWatches(All);
end;

{ Breakpoints other than the watches ever set here: the person's own. }
function PersonHasBreakpoints: Boolean;
var
  List: TAddressArray;
  I, J: Integer;
  Ours: Boolean;
begin
  Result := False;
  if not Attached then Exit;
  TDebuggerThread(debuggerthread).getBreakpointAddresses(List);
  for I := 0 to High(List) do
  begin
    Ours := False;
    for J := 0 to Watches.Count - 1 do
      if TWatch(Watches[J]).Address = List[I] then Ours := True;
    if not Ours then Exit(True);
  end;
end;

procedure DebuggerCleanup;
begin
  RemoveAllWatches;
  if AttachedByAI and Attached and not PersonHasBreakpoints then DetachIfPossible;
  AttachedByAI := False;
end;

{ ---- work ------------------------------------------------------------------------------------------- }

procedure TDebugWork.Debugger;
var
  Items: TJSONArray;
  I: Integer;
  W: TWatch;
begin
  if Action = 'attach' then Attach
  else if Action = 'detach' then
  begin
    if not Attached then raise EToolError.CreateTool('conflict', 'No debugger is attached');
    RemoveAllWatches;
    if not AttachedByAI then
      raise EToolError.CreateTool('conflict', 'The person attached this debugger; only your watches were removed');
    if PersonHasBreakpoints then
      raise EToolError.CreateTool('conflict', 'The person has breakpoints set; only your watches were removed');
    DetachIfPossible;
    AttachedByAI := False;
  end;
  Items := TJSONArray.Create;
  for I := 0 to Watches.Count - 1 do
  begin
    W := TWatch(Watches[I]);
    if W.Active then
      Items.Add(TJSONObject.Create(['watch_id', W.Id, 'kind', W.Kind, 'address', AddressText(W.Address), 'total_hits', W.Total]));
  end;
  Output := TJSONObject.Create(['attached', Attached, 'attached_by_you', AttachedByAI,
    'stopped', Attached and TDebuggerThread(debuggerthread).isWaitingToContinue]);
  Output.Add('watches', Items);
end;

procedure TDebugWork.Start;
var
  W: TWatch;
  A: PtrUInt;
  WasAttached: Boolean;
  BP: PBreakpoint;
begin
  if ActiveWatches >= MAX_WATCHES then
    raise EToolError.CreateTool('conflict', 'At most ' + IntToStr(MAX_WATCHES) + ' watches (the processor has 4 debug registers)',
      'Stop one with watch_stop');
  A := ResolveAddress(Expr);
  if (Kind <> 'execute') and (Kind <> 'break') and (RegionText(A) = '') then
    raise EToolError.CreateTool('invalid_address', 'No memory at ' + AddressText(A));
  WasAttached := Attached;
  Attach;
  W := TWatch.Create;
  Inc(NextWatch);
  W.Id := 'watch-' + IntToStr(NextWatch);
  W.Kind := Kind;
  W.Address := A;
  W.Size := Size;
  W.Active := True;
  W.Break_ := Kind = 'break';
  Watches.Add(W);
  BP := nil;
  try
    try
      if Kind = 'writes' then BP := TDebuggerThread(debuggerthread).SetOnWriteBreakpoint(A, Size, 0, @W.OnHit)
      else if Kind = 'accesses' then BP := TDebuggerThread(debuggerthread).SetOnAccessBreakpoint(A, Size, 0, @W.OnHit)
      else
      begin
        W.Size := 1;
        BP := TDebuggerThread(debuggerthread).SetOnExecuteBreakpoint(A, False, 0, @W.OnHit);
      end;
    except
      on E: Exception do
      begin
        W.Active := False;
        raise EToolError.CreateTool('debugger_unavailable', 'Cannot set the breakpoint: ' + E.Message);
      end;
    end;
    if BP = nil then
    begin
      W.Active := False;
      raise EToolError.CreateTool('debugger_unavailable', 'Cannot set the breakpoint (no free debug register)');
    end;
    W.Breakpoint := BP;
  except
    if not WasAttached then DebuggerCleanup;
    raise;
  end;
  Output := TJSONObject.Create(['watch_id', W.Id, 'kind', Kind, 'address', AddressText(A), 'size', W.Size,
    'attached_debugger', not WasAttached]);
  if W.Break_ then Output.Add('next_step', 'When the instruction runs the process stops: debug_context, debug_step, debug_continue')
  else Output.Add('next_step', 'Let the program do the thing, then watch_results');
  Ctx.Summary := Kind + ' watch on ' + AddressText(A);
end;

procedure TDebugWork.Stop;
var
  W: TWatch;
begin
  W := FindWatch(WatchId);
  Output := W.Json(Limit);
  RemoveWatches([W]);
  Output.Booleans['active'] := False;
end;

procedure TDebugWork.Context;
var
  T: TDebugThreadHandler;
  Ip: PtrUInt;
  Regs: TJSONObject;
  C: TContextInfo;
  List: PContextElementRegisterList;
  I: Integer;
begin
  if not Attached or not TDebuggerThread(debuggerthread).isWaitingToContinue then
    raise EToolError.CreateTool('conflict', 'The process is not stopped at a breakpoint', 'Use debug_break first and make the code run');
  if Action = 'step' then
  begin
    if Over then ContinueIfStopped(co_stepover) else ContinueIfStopped(co_stepinto);
    Output := TJSONObject.Create(['stepping', True, 'next_step', 'debug_context shows where it stopped']);
    Exit;
  end;
  if Action = 'continue' then
  begin
    for I := 0 to Watches.Count - 1 do
      if TWatch(Watches[I]).Break_ then RemoveWatches([TWatch(Watches[I])]);
    ContinueIfStopped(co_run);
    Output := TJSONObject.Create(['running', True]);
    Exit;
  end;
  T := TDebuggerThread(debuggerthread).CurrentThread;
  Ip := InstructionPointer(T.context);
  C := getBestContextHandler;
  List := C.getGeneralPurposeRegisters;
  Regs := TJSONObject.Create;
  for I := 0 to High(List^) do Regs.Add(List^[I].name, IntToHex(List^[I].getValue(T.context), 1));
  Output := TJSONObject.Create(['stopped', True, 'thread', Int64(T.ThreadId), 'address', AddressText(Ip),
    'module_offset', ModuleOffset(Ip), 'instruction', DisassembleAt(Ip)]);
  Output.Add('registers', Regs);
end;

procedure TDebugWork.Execute;
begin
  if (Action = 'attach') or (Action = 'detach') or (Action = 'status') then Debugger
  else if Action = 'start' then Start
  else if Action = 'results' then
  begin
    Output := FindWatch(WatchId).Json(Limit);
    Ctx.Summary := IntToStr(Output.Get('total_hits', Int64(0))) + ' hits';
  end
  else if Action = 'stop' then Stop
  else Context;
end;

{ ---- handlers ----------------------------------------------------------------------------------------- }

function Work(Ctx: TMCPCallContext; const Action: string): TJSONObject;
var
  W: TDebugWork;
begin
  W := TDebugWork.Create(Ctx, mtControl);
  W.Action := Action;
  W.WatchId := Ctx.Str('watch_id');
  W.Kind := Ctx.Str('kind', 'writes');
  W.Expr := Ctx.Str('address');
  W.Size := Ctx.Int('size', 4);
  W.Limit := PageLimit(Ctx, 30, 100);
  W.Over := Ctx.Bool('over');
  // attaching can wait a few seconds for Windows
  Result := Perform(W, 30000);
end;

function DoDebugger(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Work(Ctx, Ctx.Str('action', 'status'));
end;

function DoWatchStart(Ctx: TMCPCallContext): TJSONObject;
var
  Size: Integer;
begin
  Size := Ctx.Int('size', 4);
  if not (Size in [1, 2, 4, 8]) then raise EToolError.CreateTool('invalid_argument', 'size must be 1, 2, 4 or 8');
  Result := Work(Ctx, 'start');
end;

function DoWatchResults(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Work(Ctx, 'results');
end;

function DoWatchStop(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Work(Ctx, 'stop');
end;

function DoBreak(Ctx: TMCPCallContext): TJSONObject;
var
  W: TDebugWork;
begin
  W := TDebugWork.Create(Ctx, mtControl);
  W.Action := 'start';
  W.Kind := 'break';
  W.Expr := Ctx.Str('address');
  W.Size := 1;
  Result := Perform(W, 30000);
end;

function DoContext(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Work(Ctx, 'context');
end;

function DoStep(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Work(Ctx, 'step');
end;

function DoContinue(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Work(Ctx, 'continue');
end;

procedure RegisterDebugTools;
const
  WatchArg = '"watch_id":{"type":"string","maxLength":32}';
begin
  RegisterTool('debugger', 'Debugger', 'debug', mtControl, [],
    'Attaches or detaches the debugger, or reports its state and your watches. watch_start attaches by ' +
    'itself. {tier}A debugger makes anti-debugging programs misbehave; ask the person if unsure.',
    Schema('"action":{"type":"string","enum":["status","attach","detach"]}'), @DoDebugger);
  RegisterTool('watch_start', 'Watch an address', 'debug', mtControl, [tfOpenWorld],
    'Records which instructions write (or access, or execute) an address, without stopping the program. ' +
    'Use it to find the code that changes a value. {tier}Up to 4 watches; size 1, 2, 4 or 8.',
    Schema('"kind":{"type":"string","enum":["writes","accesses","execute"]},' + AddressSchema +
      ',"size":{"type":"integer","minimum":1,"maximum":8}', 'kind,address'), @DoWatchStart);
  RegisterTool('watch_results', 'Watch results', 'debug', mtControl, [tfReadOnly],
    'Instructions that hit a watch with count, registers and module+offset, most frequent first. ' +
    '{tier}Then disassemble or patch_code them.',
    Schema(WatchArg + ',"limit":{"type":"integer","minimum":1,"maximum":100}', 'watch_id'), @DoWatchResults);
  RegisterTool('watch_stop', 'Stop a watch', 'debug', mtControl, [],
    'Removes a watch and returns its final results. {tier}',
    Schema(WatchArg + ',"limit":{"type":"integer","minimum":1,"maximum":100}', 'watch_id'), @DoWatchStop);
  RegisterTool('debug_break', 'Break at an instruction', 'debug', mtControl, [tfOpenWorld],
    'Stops the process when the instruction at address runs, so registers can be read and stepped. The ' +
    'program freezes meanwhile: continue soon. {tier}',
    Schema(AddressSchema, 'address'), @DoBreak);
  RegisterTool('debug_context', 'Stopped state', 'debug', mtControl, [tfReadOnly],
    'Thread, instruction and registers while the process is stopped at your breakpoint. {tier}',
    Schema(''), @DoContext);
  RegisterTool('debug_step', 'Step', 'debug', mtControl, [],
    'Runs one instruction of the stopped thread (over calls with over). {tier}',
    Schema('"over":{"type":"boolean"}'), @DoStep);
  RegisterTool('debug_continue', 'Continue', 'debug', mtControl, [tfIdempotent],
    'Resumes the program and removes your break breakpoints. {tier}', Schema(''), @DoContinue);

  RegisterGrantCleanup(@DebuggerCleanup);
end;

initialization
  Watches := TFPList.Create;

finalization
  while Watches.Count > 0 do
  begin
    TWatch(Watches[0]).Free;
    Watches.Delete(0);
  end;
  Watches.Free;

end.
