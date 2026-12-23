unit mcptools_scan;

{ Value and pattern scans on the granted process, on the engine's own TMemScan. A scan runs on the
  engine's threads as a job; a timer on the main thread watches it. All need "inspect". }

{$mode objfpc}{$H+}

interface

procedure RegisterScanTools;

implementation

uses
  Windows, Classes, commonTypeDefs, SysUtils, Math, fpjson,
  mcpcore, mcpsafety, mcpaccess, mcpdispatch, mcpengine, mcppointerscan,
  memscan, symbolhandler, symbolhandlerstructs, ProcessHandlerUnit, NewKernelHandler,
  disassembler, frmautoinjectunit, groupscancommandparser;

const
  MAX_SCANS = 4;
  HEADER_BYTES = 7;    // string[6] in front of the addresses: NORMAL or REGION

type
  TScanSession = class
    Id: string;
    Scan: TMemScan;
    TypeName: string;
    Kind: TValueKind;
    VarType: TVariableType;
    Grouped, All: Boolean;
    GroupEntry: Integer;       // bytes per result of a grouped scan
    FirstDone: Boolean;
    JobId: string;
    Found: Int64;
    RegionOnly: Boolean;       // unknown initial value: every address, not listed
    Temporary: Boolean;        // aob_scan closes it itself
    UniqueWanted: Boolean;
    destructor Destroy; override;
  end;

  TScanDriver = class(TMCPJobDriver)
    Session: TScanSession;
    AobLimit: Integer;
    function Poll: Boolean; override;
    procedure Cancel; override;
  end;

  TScanParameters = record
    Comparison, TypeName, Value, Value2, Rounding: string;
    Module, StartText, StopText, Writable, Executable, CopyOnWrite: string;
    Alignment: Integer;
    CaseSensitive: Boolean;
  end;

  TStartScanWork = class(TTargetWork)
    P: TScanParameters;
    Aob: Boolean;
    AobLimit: Integer;
    JobId: string;
    procedure Execute; override;
  end;

  TNextScanWork = class(TTargetWork)
    ScanId: string;
    P: TScanParameters;
    JobId: string;
    procedure Execute; override;
  end;

  TResultsWork = class(TTargetWork)
    ScanId: string;
    Offset, Limit: Integer;
    procedure Execute; override;
  end;

  TScanCommand = class(TTargetWork)
    ScanId, Command: string;
    procedure Execute; override;
  end;

type
  { Kept until closed, across grants: paths are checked again after the program restarts. }
  TPointerSession = class
    Id: string;
    Paths: TPointerPaths;
    PointerSize: Integer;
    Truncated: Boolean;
    JobId: string;
    ProgramName: string;     // paths of one program are not shown to a grant on another
    Scanner: TPointerScanner;
    destructor Destroy; override;
  end;

  TPointerDriver = class(TMCPJobDriver)
    Session: TPointerSession;
    function Poll: Boolean; override;
    procedure Cancel; override;
  end;

  TPointerStartWork = class(TTargetWork)
    Expr, Module: string;
    Depth, MaxOffset, MaxResults: Integer;
    JobId: string;
    procedure Execute; override;
  end;

  TPointerPageWork = class(TTargetWork)
    ScanId, Expr: string;
    Offset, Limit: Integer;
    Rescan: Boolean;
    procedure Execute; override;
  end;

  TSignatureWork = class(TTargetWork)
    Expr: string;
    MinBytes: Integer;
    procedure Execute; override;
  end;

  TPointerCloseWork = class(TTargetWork)
    ScanId: string;
    procedure Execute; override;
  end;

var
  Sessions: array of TScanSession;
  Pointers: array of TPointerSession;
  NextScanId: Integer = 0;
  NextPointerId: Integer = 0;

destructor TPointerSession.Destroy;
begin
  Scanner.Free;
  inherited Destroy;
end;

destructor TScanSession.Destroy;
begin
  Scan.Free;    // stops a running scan and deletes its files
  inherited Destroy;
end;

procedure RemoveSession(S: TScanSession);
var
  I, J: Integer;
begin
  for I := 0 to High(Sessions) do
    if Sessions[I] = S then
    begin
      for J := I to High(Sessions) - 1 do Sessions[J] := Sessions[J + 1];
      SetLength(Sessions, Length(Sessions) - 1);
      S.Free;
      Exit;
    end;
end;

function FindSession(const Id: string): TScanSession;
var
  I: Integer;
begin
  for I := 0 to High(Sessions) do
    if Sessions[I].Id = Id then Exit(Sessions[I]);
  raise EToolError.CreateTool('not_found', 'No scan "' + CleanText(Id, 32) + '"',
    'Scans end with the access grant; start one with scan_start');
end;

procedure Idle(S: TScanSession);
var
  Job: TMCPJob;
begin
  if S.JobId = '' then Exit;
  Job := FindJob(S.JobId);
  if Job = nil then Exit;
  try
    if Job.State = jsRunning then
      raise EToolError.CreateTool('conflict', 'Scan ' + S.Id + ' is still running (' + S.JobId + ')',
        'Wait with get_job or stop it with cancel_job');
  finally
    Job.Release;
  end;
end;

procedure CloseAllScans;
begin
  while Length(Sessions) > 0 do RemoveSession(Sessions[High(Sessions)]);
end;

{ ---- result files --------------------------------------------------------------------------------- }

function HeaderSize(S: TScanSession): Integer;
begin
  Result := HEADER_BYTES;
  if S.Grouped then Inc(Result, SizeOf(DWORD));    // the number of elements
end;

function EntrySize(S: TScanSession): Integer;
begin
  if S.Grouped then Result := S.GroupEntry
  else if S.All then Result := SizeOf(TBitAddress)
  else Result := SizeOf(PtrUInt);
end;

{ Number of listed addresses; RegionOnly when the scan only recorded regions. }
function ListedCount(S: TScanSession; out RegionOnly: Boolean): Int64;
var
  F: TFileStream;
  Header: string[6];
begin
  Result := 0;
  RegionOnly := False;
  if not FileExists(S.Scan.ScanresultFolder + 'ADDRESSES.TMP') then Exit;
  F := TFileStream.Create(S.Scan.ScanresultFolder + 'ADDRESSES.TMP', fmOpenRead or fmShareDenyNone);
  try
    if F.Size < HEADER_BYTES then Exit;
    F.ReadBuffer(Header, HEADER_BYTES);
    if Header = 'REGION' then
    begin
      RegionOnly := True;
      Exit;
    end;
    Result := (F.Size - HeaderSize(S)) div EntrySize(S);
  finally
    F.Free;
  end;
end;

function ResultsPage(S: TScanSession; Offset, Limit: Integer): TJSONArray;
var
  F, M: TFileStream;
  I, Count: Int64;
  Buffer: array of Byte;
  Address: PtrUInt;
  Extra: PtrUInt;
  Item: TJSONObject;
  Size, Len: Integer;
  Value, Previous: TBytes;
  Kind: TValueKind;
  RegionOnly: Boolean;
  Name: string;
begin
  Result := TJSONArray.Create;
  Count := ListedCount(S, RegionOnly);
  if (Count = 0) or (Offset >= Count) then Exit;
  M := nil;
  F := TFileStream.Create(S.Scan.ScanresultFolder + 'ADDRESSES.TMP', fmOpenRead or fmShareDenyNone);
  try
    Size := ValueKindSize(S.Kind);
    if (Size > 0) and not S.All and not S.Grouped and FileExists(S.Scan.ScanresultFolder + 'MEMORY.TMP') then
      M := TFileStream.Create(S.Scan.ScanresultFolder + 'MEMORY.TMP', fmOpenRead or fmShareDenyNone);
    SetLength(Buffer, EntrySize(S));
    I := Offset;
    while (I < Count) and (Result.Count < Limit) do
    begin
      F.Position := HeaderSize(S) + I * EntrySize(S);
      F.ReadBuffer(Buffer[0], Length(Buffer));
      Address := 0;
      Move(Buffer[0], Address, SizeOf(Address));
      Item := TJSONObject.Create(['address', AddressText(Address)]);
      Name := ModuleOffset(Address);
      if Name <> '' then Item.Add('module_offset', Name);
      Kind := S.Kind;
      Len := Size;
      if S.All then
      begin
        Extra := 0;
        Move(Buffer[SizeOf(PtrUInt)], Extra, SizeOf(Extra));
        case Extra of
          Ord(vtByte): Kind := vkU8;
          Ord(vtWord): Kind := vkU16;
          Ord(vtDword): Kind := vkI32;
          Ord(vtQword): Kind := vkI64;
          Ord(vtSingle): Kind := vkF32;
          Ord(vtDouble): Kind := vkF64;
        else
          Kind := vkI32;
        end;
        Len := ValueKindSize(Kind);
        Item.Add('type', ValueKindNames[Kind]);
      end
      else if Kind = vkUtf8 then
        Len := Max(16, Length(S.Scan.LastScanValue))
      else if Kind = vkUtf16 then
        Len := Max(16, Length(S.Scan.LastScanValue)) * 2
      else if (Kind = vkBytes) or S.Grouped then
      begin
        Kind := vkBytes;
        Len := 16;
      end;
      Value := ReadAvailable(Address, Len);
      if Length(Value) > 0 then Item.Add('value', ValueJson(Value, Kind))
      else Item.Add('value', TJSONNull.Create);
      if (M <> nil) and ((I + 1) * Size <= M.Size) then
      begin
        SetLength(Previous, Size);
        M.Position := I * Size;
        M.ReadBuffer(Previous[0], Size);
        Item.Add('previous', ValueJson(Previous, Kind));
      end;
      Result.Add(Item);
      Inc(I);
    end;
  finally
    M.Free;
    F.Free;
  end;
end;

function Summary(S: TScanSession): TJSONObject;
begin
  Result := TJSONObject.Create(['scan_id', S.Id, 'type', S.TypeName, 'found', S.Found]);
  if S.RegionOnly then
    Result.Add('note', 'All values were recorded; change the value and use scan_next to narrow (nothing to list yet)')
  else if S.Found > 0 then
    Result.Add('first_results', ResultsPage(S, 0, 10));
end;

{ ---- the job --------------------------------------------------------------------------------------- }

function TScanDriver.Poll: Boolean;
var
  Total, Done, Found: QWord;
  Listed: Int64;
  Output: TJSONObject;
  RegionOnly: Boolean;
begin
  Result := Session.Scan.waittillreallydone(0);
  if not Result then
  begin
    Total := 0; Done := 0; Found := 0;
    Session.Scan.GetProgress(Total, Done, Found);
    if Total > 0 then Job.SetProgress(Done / Total, IntToStr(Found) + ' found so far');
    Exit;
  end;
  if Session.Scan.hasError then
  begin
    Job.Fail('engine_error', 'Scan failed: ' + Session.Scan.GetErrorString);
    RemoveSession(Session);
    Exit;
  end;
  Listed := ListedCount(Session, RegionOnly);
  Session.RegionOnly := RegionOnly;
  if RegionOnly then Session.Found := Session.Scan.GetFoundCount else Session.Found := Listed;
  Session.FirstDone := True;
  Session.JobId := '';
  if Session.Temporary then
  begin
    // aob_scan: the result is the whole answer
    Output := TJSONObject.Create(['found', Session.Found]);
    Output.Add('matches', ResultsPage(Session, 0, AobLimit));
    Output.Add('unique', Session.Found = 1);
    if Session.Found > AobLimit then Output.Add('truncated', True);
    RemoveSession(Session);
  end
  else
    Output := Summary(Session);
  Job.Succeed(Output);
end;

procedure TScanDriver.Cancel;
var
  T0: QWord;
begin
  // the result files of an interrupted scan are not usable: the scan is closed
  if not Session.Scan.waittillreallydone(0) then
  begin
    Session.Scan.TerminateScan(False);
    T0 := GetTickCount64;
    while not Session.Scan.waittillreallydone(10) and (GetTickCount64 - T0 < 10000) do CheckSynchronize(1);
  end;
  RemoveSession(Session);
end;

{ ---- parameters ------------------------------------------------------------------------------------ }

procedure BadValue(const Text, What: string);
begin
  raise EToolError.CreateTool('invalid_argument', '"' + CleanText(Text, 40) + '" is not ' + What,
    'Numbers: decimal or 0x hex, floats with a dot; no expressions');
end;

{ The number as the scanner expects it, checked: Cheat Engine would run anything else as Lua. }
function ScanNumber(Kind: TValueKind; All: Boolean; const Text: string): string;
var
  U: QWord;
  D: Double;
begin
  if (Kind in [vkF32, vkF64]) or All then
  begin
    if not TryParseFloat(Text, D) then BadValue(Text, 'a number');
    Result := Trim(Text);
    if Result[1] = '+' then Delete(Result, 1, 1);
    Exit;
  end;
  if not TryParseInteger(Kind, Text, U) then BadValue(Text, 'a ' + ValueKindNames[Kind] + ' value');
  if Kind in SIGNED_KINDS then
  begin
    case Kind of
      vkI8: Result := IntToStr(ShortInt(U));
      vkI16: Result := IntToStr(SmallInt(U));
      vkI32: Result := IntToStr(LongInt(U));
    else
      Result := IntToStr(Int64(U));
    end;
  end
  else
    Result := IntToStr(U);
end;

function Bounds(Kind: TValueKind; out Low_, High_: Int64): Boolean;
begin
  Result := Kind in SIGNED_KINDS;
  case Kind of
    vkI8: begin Low_ := -128; High_ := 127; end;
    vkI16: begin Low_ := -32768; High_ := 32767; end;
    vkI32: begin Low_ := Low(LongInt); High_ := High(LongInt); end;
  else
    begin Low_ := Low(Int64); High_ := High(Int64); end;
  end;
end;

{ Turns a comparison into the scanner's option and values. }
procedure Comparison(S: TScanSession; const P: TScanParameters; First: Boolean;
  out Option: TScanOption; out V1, V2: string);
var
  C: string;
  Low_, High_, N: Int64;
  Bytes, Mask: TBytes;
  I: Integer;
begin
  C := P.Comparison;
  V1 := '';
  V2 := '';
  Option := soExactValue;
  if C = 'exact' then Option := soExactValue
  else if C = 'greater' then Option := soBiggerThan
  else if C = 'less' then Option := soSmallerThan
  else if C = 'between' then Option := soValueBetween
  else if (C = 'unknown') and First then Option := soUnknownValue
  else if (C = 'increased') and not First then Option := soIncreasedValue
  else if (C = 'decreased') and not First then Option := soDecreasedValue
  else if (C = 'changed') and not First then Option := soChanged
  else if (C = 'unchanged') and not First then Option := soUnchanged
  else if (C = 'increased_by') and not First then Option := soIncreasedValueBy
  else if (C = 'decreased_by') and not First then Option := soDecreasedValueBy
  else
    raise EToolError.CreateTool('invalid_argument', 'comparison "' + C + '" does not fit this scan',
      'First scan: exact, greater, less, between, unknown. Next: exact, greater, less, between, ' +
      'increased, decreased, changed, unchanged, increased_by, decreased_by');

  if (S.Kind in [vkUtf8, vkUtf16, vkBytes]) or S.Grouped then
  begin
    if not (Option in [soExactValue, soChanged, soUnchanged]) then
      raise EToolError.CreateTool('invalid_argument', 'Text, bytes and grouped scans only compare exact, changed or unchanged');
  end;
  if Option in [soUnknownValue, soIncreasedValue, soDecreasedValue, soChanged, soUnchanged] then Exit;
  if P.Value = '' then raise EToolError.CreateTool('invalid_argument', 'This comparison needs "value"');

  if S.Grouped then
  begin
    if Length(P.Value) > 512 then BadValue(P.Value, 'a group command');
    for I := 1 to Length(P.Value) do
      if not (P.Value[I] in ['A'..'Z', 'a'..'z', '0'..'9', ' ', ':', '.', '-', '+', '*', '?', '''']) then
        BadValue(P.Value, 'a group command such as "4:100 f:2.5 BS:64"');
    V1 := P.Value;
    Exit;
  end;
  case S.Kind of
    vkUtf8, vkUtf16:
      begin
        if Length(P.Value) > 256 then BadValue(P.Value, 'short enough');
        V1 := P.Value;
      end;
    vkBytes:
      begin
        if not TryParseByteList(P.Value, True, Bytes, Mask) or (Length(Bytes) > 256) then
          BadValue(P.Value, 'a byte pattern such as "48 8B ?? 05" (at most 256 bytes)');
        for I := 0 to High(Bytes) do
        begin
          if I > 0 then V1 := V1 + ' ';
          if Mask[I] = 0 then V1 := V1 + '??' else V1 := V1 + IntToHex(Bytes[I], 2);
        end;
      end;
  else
    begin
      V1 := ScanNumber(S.Kind, S.All, P.Value);
      if Option = soValueBetween then
      begin
        if P.Value2 = '' then raise EToolError.CreateTool('invalid_argument', 'between needs "value2"');
        V2 := ScanNumber(S.Kind, S.All, P.Value2);
      end
      else if (Option in [soBiggerThan, soSmallerThan]) and Bounds(S.Kind, Low_, High_) and not S.All then
      begin
        // the scanner compares unsigned here: a signed "greater" is a signed "between"
        N := StrToInt64(V1);
        if ((Option = soBiggerThan) and (N = High_)) or ((Option = soSmallerThan) and (N = Low_)) then
          raise EToolError.CreateTool('invalid_argument', 'No ' + S.TypeName + ' value can be beyond ' + V1);
        if Option = soBiggerThan then
        begin
          V1 := IntToStr(N + 1);
          V2 := IntToStr(High_);
        end
        else
        begin
          V2 := IntToStr(N - 1);
          V1 := IntToStr(Low_);
        end;
        Option := soValueBetween;
      end;
    end;
  end;
end;

function Rounding(const Name: string): TRoundingType;
begin
  if Name = 'truncated' then Result := rtTruncated
  else if Name = 'extreme' then Result := rtExtremerounded
  else Result := rtRounded;
end;

function Flag(const Choice: string; Letter: Char): string;
begin
  if Choice = 'yes' then Result := '+' + Letter
  else if Choice = 'no' then Result := '-' + Letter
  else Result := '*' + Letter;
end;

{ Main thread. }
function RunJob(S: TScanSession; AobLimit: Integer): string;
var
  Driver: TScanDriver;
  Job: TMCPJob;
begin
  Driver := TScanDriver.Create;
  Driver.Session := S;
  Driver.AobLimit := AobLimit;
  Job := AddJob('scan', Driver);
  Job.Epoch := Access.Epoch;
  S.JobId := Job.Id;
  Result := Job.Id;
end;

procedure TStartScanWork.Execute;
var
  S: TScanSession;
  Option: TScanOption;
  V1, V2: string;
  Start, Stop: PtrUInt;
  Info: TModuleInfo;
  Align, I: Integer;
  Method: TFastScanMethod;
  Unicode, Hex: Boolean;
  G: string;
  Parser: TGroupscanCommandParser;
begin
  if (Length(Sessions) >= MAX_SCANS) and not Aob then
    raise EToolError.CreateTool('conflict', 'There are ' + IntToStr(MAX_SCANS) + ' open scans',
      'Close one with scan_close');
  if RunningJobs >= MAX_RUNNING_JOBS then
    raise EToolError.CreateTool('conflict', 'Too many operations are running');
  Start := 0;
  Stop := PtrUInt($00007FFFFFFFFFFF);
  if ProcessHandler.pointersize = 4 then Stop := $FFFFFFFF;
  if P.StartText <> '' then Start := ResolveAddress(P.StartText);
  if P.StopText <> '' then Stop := ResolveAddress(P.StopText);
  if P.Module <> '' then
  begin
    if not symhandler.getmodulebyname(P.Module, Info) then
      raise EToolError.CreateTool('not_found', 'No such module: ' + CleanText(P.Module, 100), 'Use list_modules');
    Start := Info.baseaddress;
    Stop := Info.baseaddress + Info.basesize;
  end;
  if Stop <= Start then raise EToolError.CreateTool('invalid_argument', 'The end address is not after the start');

  S := TScanSession.Create;
  try
    S.TypeName := P.TypeName;
    S.Grouped := P.TypeName = 'grouped';
    S.All := P.TypeName = 'all';
    S.Kind := vkI32;
    if not S.Grouped and not S.All and not TryValueKind(P.TypeName, S.Kind) then
      raise EToolError.CreateTool('invalid_argument', 'Unknown type: ' + P.TypeName);
    Comparison(S, P, True, Option, V1, V2);
    case S.Kind of
      vkI8, vkU8: S.VarType := vtByte;
      vkI16, vkU16: S.VarType := vtWord;
      vkI32, vkU32: S.VarType := vtDword;
      vkI64, vkU64: S.VarType := vtQword;
      vkF32: S.VarType := vtSingle;
      vkF64: S.VarType := vtDouble;
      vkUtf8, vkUtf16: S.VarType := vtString;
    else
      S.VarType := vtByteArray;
    end;
    if S.All then S.VarType := vtAll;
    if S.Grouped then
    begin
      S.VarType := vtGrouped;
      // address and one 32-bit offset per element, counted by the engine's own parser
      G := V1;
      Parser := TGroupscanCommandParser.create;
      try
        try
          Parser.parse(G);
        except
          on E: Exception do BadValue(G, 'a group command such as "4:100 f:2.5"');
        end;
        S.GroupEntry := SizeOf(PtrUInt) + SizeOf(DWORD) * Length(Parser.elements);
      finally
        Parser.Free;
      end;
      if S.GroupEntry = SizeOf(PtrUInt) then BadValue(G, 'a group command such as "4:100 f:2.5"');
    end;

    // alignment as in the GUI's fast scan
    Align := P.Alignment;
    if Align = 0 then
      case S.Kind of
        vkI8, vkU8, vkUtf8, vkUtf16, vkBytes: Align := 1;
        vkI16, vkU16: Align := 2;
      else
        Align := 4;
      end;
    if S.All and (P.Alignment = 0) then Align := 1;
    if Align <= 1 then Method := fsmNotAligned else Method := fsmAligned;
    if S.Grouped then Method := fsmNotAligned;

    Inc(NextScanId);
    S.Id := 'scan-' + IntToStr(NextScanId);
    S.Temporary := Aob;
    S.Scan := TMemScan.Create(nil);
    S.Scan.Silent := True;
    S.Scan.parseProtectionflags(Flag(P.Writable, 'W') + Flag(P.Executable, 'X') + Flag(P.CopyOnWrite, 'C'));
    Unicode := S.Kind = vkUtf16;
    Hex := S.Kind = vkBytes;
    SetLength(Sessions, Length(Sessions) + 1);
    Sessions[High(Sessions)] := S;
    try
      if Method = fsmAligned then
        S.Scan.firstscan(Option, S.VarType, Rounding(P.Rounding), V1, V2, Start, Stop, Hex, False, Unicode,
          P.CaseSensitive, Method, IntToHex(Align, 1))
      else
        S.Scan.firstscan(Option, S.VarType, Rounding(P.Rounding), V1, V2, Start, Stop, Hex, False, Unicode,
          P.CaseSensitive, Method, '');
      JobId := RunJob(S, AobLimit);
    except
      RemoveSession(S);
      S := nil;
      raise;
    end;
  except
    if (S <> nil) and (S.Scan = nil) then S.Free;
    raise;
  end;
  Output := TJSONObject.Create(['scan_id', S.Id]);
end;

procedure TNextScanWork.Execute;
var
  S: TScanSession;
  Option: TScanOption;
  V1, V2: string;
begin
  S := FindSession(ScanId);
  Idle(S);
  if not S.FirstDone then raise EToolError.CreateTool('conflict', 'The first scan did not finish');
  if RunningJobs >= MAX_RUNNING_JOBS then
    raise EToolError.CreateTool('conflict', 'Too many operations are running');
  Comparison(S, P, False, Option, V1, V2);
  S.Scan.NextScan(Option, Rounding(P.Rounding), V1, V2, S.Kind = vkBytes, False, S.Kind = vkUtf16,
    P.CaseSensitive, False, False, '');
  JobId := RunJob(S, 0);
  Output := TJSONObject.Create(['scan_id', S.Id]);
end;

procedure TResultsWork.Execute;
var
  S: TScanSession;
  Count: Int64;
  RegionOnly: Boolean;
  Items: TJSONArray;
begin
  S := FindSession(ScanId);
  Idle(S);
  if not S.FirstDone then raise EToolError.CreateTool('conflict', 'The first scan did not finish');
  Count := ListedCount(S, RegionOnly);
  Items := ResultsPage(S, Offset, Limit);
  Output := TJSONObject.Create(['scan_id', S.Id, 'found', S.Found]);
  if RegionOnly then
    Output.Add('note', 'Unknown initial value: use scan_next first, then the results can be listed');
  Output.Add('results', Items);
  AddNextCursor(Output, Offset + Items.Count, Count);
  Ctx.Summary := IntToStr(Items.Count) + ' of ' + IntToStr(Count) + ' results';
end;

procedure TScanCommand.Execute;
var
  S: TScanSession;
  RegionOnly: Boolean;
  Listed: Int64;
begin
  S := FindSession(ScanId);
  if Command = 'close' then
  begin
    if S.JobId <> '' then CancelJob(S.JobId, 'scan closed');
    // cancelling already removed it
    try
      S := FindSession(ScanId);
      RemoveSession(S);
    except
      on EToolError do ;
    end;
    Output := TJSONObject.Create(['closed', ScanId]);
  end
  else
  begin
    Idle(S);
    if not S.Scan.canUndo then
      raise EToolError.CreateTool('conflict', 'There is no earlier result to go back to', 'Only the last scan_next can be undone');
    S.Scan.undoLastScan;
    Listed := ListedCount(S, RegionOnly);
    S.RegionOnly := RegionOnly;
    if RegionOnly then S.Found := 0 else S.Found := Listed;
    Output := Summary(S);
  end;
end;

{ ---- signatures ------------------------------------------------------------------------------------ }

procedure TSignatureWork.Execute;
var
  A, At: PtrUInt;
  Info: TModuleInfo;
  D: TDisassembler;
  Description, Pattern: string;
  Offset, I: Integer;
  Bytes, Mask: TBytes;
  Silent: Boolean;
begin
  A := ResolveAddress(Expr);
  if not symhandler.getmodulebyaddress(A, Info) then
    raise EToolError.CreateTool('invalid_address', 'A signature needs an address inside a module');
  D := TDisassembler.Create;
  try
    At := A;
    while At < A + PtrUInt(MinBytes) do
    begin
      I := At - A;
      D.disassemble(At, Description);
      if At - A <= PtrUInt(I) then Break;
    end;
  finally
    D.Free;
  end;
  Offset := 0;
  Pattern := GetUniqueAOB(Info, A, At - A, Offset);
  Pattern := StringReplace(Pattern, '*', '??', [rfReplaceAll]);
  if not TryParseByteList(Pattern, True, Bytes, Mask) then
    raise EToolError.CreateTool('not_found', 'No unique signature around this address',
      'Try another instruction nearby');
  Output := TJSONObject.Create(['pattern', Pattern, 'offset', Offset, 'module', Info.modulename,
    'address', AddressText(A), 'module_offset', ModuleOffset(A)]);
  Output.Add('note', 'address = first match of the pattern in the module + offset; check it with aob_scan');
  Ctx.Summary := 'signature of ' + IntToStr(Length(Bytes)) + ' bytes';
end;

{ ---- pointer scan ---------------------------------------------------------------------------------- }

procedure RemovePointers(P: TPointerSession);
var
  I, J: Integer;
begin
  for I := 0 to High(Pointers) do
    if Pointers[I] = P then
    begin
      for J := I to High(Pointers) - 1 do Pointers[J] := Pointers[J + 1];
      SetLength(Pointers, Length(Pointers) - 1);
      P.Free;
      Exit;
    end;
end;

function FindPointers(const Id: string): TPointerSession;
var
  I: Integer;
begin
  for I := 0 to High(Pointers) do
    if (Pointers[I].Id = Id) and SameText(Pointers[I].ProgramName, Access.Target.Name) then Exit(Pointers[I]);
  raise EToolError.CreateTool('not_found', 'No pointer scan "' + CleanText(Id, 32) + '"',
    'Start one with pointer_scan_start');
end;

function TargetModules: TPSModules;
var
  Rows: TModuleRows;
  I: Integer;
begin
  Rows := ModuleRows(Access.Target.PID);
  SetLength(Result, Length(Rows));
  for I := 0 to High(Rows) do
  begin
    Result[I].Name := Rows[I].Name;
    Result[I].Base := Rows[I].Base;
    Result[I].Size := Rows[I].Size;
  end;
end;

function PathJson(P: TPointerSession; const Modules: TPSModules; Index: Integer): TJSONObject;
var
  I: Integer;
  Offsets: TJSONArray;
  A: QWord;
begin
  Offsets := TJSONArray.Create;
  for I := 0 to High(P.Paths[Index].Offsets) do Offsets.Add(IntToHex(P.Paths[Index].Offsets[I], 1));
  Result := TJSONObject.Create(['expression', PathExpression(P.Paths[Index]), 'module', P.Paths[Index].Module,
    'module_offset', IntToHex(P.Paths[Index].Offset, 1)]);
  Result.Add('offsets', Offsets);
  if FollowPath(processhandle, P.PointerSize, Modules, P.Paths[Index], A) then
    Result.Add('resolves_to', AddressText(A));
end;

function PathPage(P: TPointerSession; Offset, Limit: Integer): TJSONObject;
var
  Items: TJSONArray;
  Modules: TPSModules;
  I: Integer;
begin
  Modules := TargetModules;
  Items := TJSONArray.Create;
  I := Offset;
  while (I <= High(P.Paths)) and (Items.Count < Limit) do
  begin
    Items.Add(PathJson(P, Modules, I));
    Inc(I);
  end;
  Result := TJSONObject.Create(['scan_id', P.Id, 'found', Length(P.Paths)]);
  if P.Truncated then Result.Add('incomplete', 'A limit was reached: not every path is listed');
  Result.Add('paths', Items);
  AddNextCursor(Result, Offset + Items.Count, Length(P.Paths));
end;

{ Shorter paths and smaller offsets first. }
procedure SortPaths(var Paths: TPointerPaths);

  function Weight(const P: TPointerPath): Int64;
  var
    I: Integer;
  begin
    Result := Int64(Length(P.Offsets)) shl 40;
    for I := 0 to High(P.Offsets) do Inc(Result, Abs(P.Offsets[I]));
  end;

var
  I, J: Integer;
  T: TPointerPath;
  W: Int64;
begin
  // at most a few thousand paths
  for I := 1 to High(Paths) do
  begin
    T := Paths[I];
    W := Weight(T);
    J := I - 1;
    while (J >= 0) and (Weight(Paths[J]) > W) do
    begin
      Paths[J + 1] := Paths[J];
      Dec(J);
    end;
    Paths[J + 1] := T;
  end;
end;

function TPointerDriver.Poll: Boolean;
var
  Output: TJSONObject;
begin
  Result := Session.Scanner.Finished;
  if not Result then
  begin
    Job.SetProgress(Session.Scanner.Progress, IntToStr(Length(Session.Scanner.Paths)) + ' paths so far');
    Exit;
  end;
  if Session.Scanner.ErrorText <> '' then
  begin
    Job.Fail('engine_error', 'Pointer scan failed: ' + Session.Scanner.ErrorText);
    RemovePointers(Session);
    Exit;
  end;
  Session.Paths := Session.Scanner.Paths;
  Session.Truncated := Session.Scanner.Truncated;
  FreeAndNil(Session.Scanner);
  Session.JobId := '';
  SortPaths(Session.Paths);
  if Access.Active and (ProcessHandler.processid = Access.Target.PID) then
    Output := PathPage(Session, 0, 20)
  else
    Output := TJSONObject.Create(['scan_id', Session.Id, 'found', Length(Session.Paths)]);
  Job.Succeed(Output);
end;

procedure TPointerDriver.Cancel;
begin
  RemovePointers(Session);   // the thread is stopped by the destructor
end;

procedure TPointerStartWork.Execute;
var
  P: TPointerSession;
  Target: PtrUInt;
  H: THandle;
  Driver: TPointerDriver;
  Job: TMCPJob;
begin
  if Length(Pointers) >= MAX_SCANS then
    raise EToolError.CreateTool('conflict', 'There are ' + IntToStr(MAX_SCANS) + ' pointer scans', 'Close one with pointer_scan_close');
  if RunningJobs >= MAX_RUNNING_JOBS then
    raise EToolError.CreateTool('conflict', 'Too many operations are running');
  Target := ResolveAddress(Expr);
  H := Windows.OpenProcess(PROCESS_VM_READ or PROCESS_QUERY_INFORMATION, False, Access.Target.PID);
  if H = 0 then raise EToolError.CreateTool('read_failed', 'Cannot open the process for reading');
  P := TPointerSession.Create;
  Inc(NextPointerId);
  P.Id := 'ptr-' + IntToStr(NextPointerId);
  P.PointerSize := ProcessHandler.pointersize;
  P.ProgramName := Access.Target.Name;
  P.Scanner := TPointerScanner.Create(H, P.PointerSize, Target, Depth, MaxOffset, MaxResults, TargetModules, Module);
  SetLength(Pointers, Length(Pointers) + 1);
  Pointers[High(Pointers)] := P;
  Driver := TPointerDriver.Create;
  Driver.Session := P;
  Job := AddJob('pointer_scan', Driver);
  Job.Epoch := Access.Epoch;
  P.JobId := Job.Id;
  JobId := Job.Id;
  P.Scanner.Start;
  Output := TJSONObject.Create(['scan_id', P.Id]);
end;

procedure TPointerPageWork.Execute;
var
  P: TPointerSession;
  Target: PtrUInt;
  Modules: TPSModules;
  Kept: TPointerPaths;
  I, N, Before: Integer;
  A: QWord;
begin
  P := FindPointers(ScanId);
  if P.Scanner <> nil then
    raise EToolError.CreateTool('conflict', 'This pointer scan is still running (' + P.JobId + ')', 'Wait with get_job');
  if Rescan then
  begin
    Target := ResolveAddress(Expr);
    Modules := TargetModules;
    Before := Length(P.Paths);
    Kept := nil;
    SetLength(Kept, Before);
    N := 0;
    for I := 0 to High(P.Paths) do
      if FollowPath(processhandle, P.PointerSize, Modules, P.Paths[I], A) and (A = Target) then
      begin
        Kept[N] := P.Paths[I];
        Inc(N);
      end;
    SetLength(Kept, N);
    P.Paths := Kept;
    Output := PathPage(P, 0, Limit);
    Output.Add('removed', Before - N);
    Ctx.Summary := IntToStr(N) + ' of ' + IntToStr(Before) + ' paths left';
  end
  else
  begin
    Output := PathPage(P, Offset, Limit);
    Ctx.Summary := IntToStr(Length(P.Paths)) + ' paths';
  end;
end;

procedure TPointerCloseWork.Execute;
var
  P: TPointerSession;
begin
  P := FindPointers(ScanId);
  if (P.Scanner <> nil) and (P.JobId <> '') then CancelJob(P.JobId, 'pointer scan closed')
  else RemovePointers(P);
  Output := TJSONObject.Create(['closed', ScanId]);
end;

{ ---- handlers -------------------------------------------------------------------------------------- }

function WaitArgument(Ctx: TMCPCallContext): Integer;
begin
  Result := Ctx.Int('wait_ms', 10000);
  if Result > 45000 then Result := 45000;
end;

function Parameters(Ctx: TMCPCallContext): TScanParameters;
begin
  Result.Comparison := Ctx.Str('comparison', 'exact');
  Result.TypeName := Ctx.Str('type', 'i32');
  Result.Value := ValueText(Ctx, 'value');
  Result.Value2 := ValueText(Ctx, 'value2');
  Result.Rounding := Ctx.Str('rounding', 'rounded');
  Result.Module := Ctx.Str('module');
  Result.StartText := Ctx.Str('start');
  Result.StopText := Ctx.Str('end');
  Result.Writable := Ctx.Str('writable', 'yes');
  Result.Executable := Ctx.Str('executable', 'any');
  Result.CopyOnWrite := Ctx.Str('copy_on_write', 'no');
  Result.Alignment := Ctx.Int('alignment', 0);
  Result.CaseSensitive := Ctx.Bool('case_sensitive', True);
end;

{ Waits for the job and returns its result, or how to follow it. }
function Follow(Ctx: TMCPCallContext; const ScanId, JobId: string): TJSONObject;
var
  Job: TMCPJob;
  Outcome: TJSONObject;
  State: string;
begin
  Job := FindJob(JobId);
  if Job = nil then raise EToolError.CreateTool('not_found', 'The scan job is gone');
  try
    Outcome := WaitForJob(Ctx, Job, WaitArgument(Ctx));
  finally
    Job.Release;
  end;
  State := Outcome.Get('state', '');
  if State = 'done' then
  begin
    Result := TJSONObject(Outcome.Extract('result'));
    Result.Add('state', 'done');
    Ctx.Summary := IntToStr(Result.Get('found', Int64(0))) + ' found';
    Outcome.Free;
  end
  else if State = 'running' then
  begin
    Result := Outcome;
    if ScanId <> '' then Result.Add('scan_id', ScanId);
    Result.Add('next_step', 'get_job waits for the result');
    Ctx.Summary := 'running ' + JobId;
  end
  else
  begin
    State := 'The scan did not finish';
    if Outcome.Find('error') is TJSONObject then State := Outcome.Objects['error'].Get('message', State);
    Outcome.Free;
    raise EToolError.CreateTool('cancelled', State);
  end;
end;

function DoScanStart(Ctx: TMCPCallContext): TJSONObject;
var
  W: TStartScanWork;
  Out_: TJSONObject;
  ScanId, JobId: string;
begin
  W := TStartScanWork.Create(Ctx, mtInspect);
  W.P := Parameters(Ctx);
  W.Aob := False;
  W.AobLimit := 0;
  try
    Access.Check(mtInspect);
    RunOnMain(@W.Run, 20000, Ctx);
    ScanId := W.Output.Get('scan_id', '');
    JobId := W.JobId;
  finally
    W.Free;
  end;
  Out_ := Follow(Ctx, ScanId, JobId);
  Result := Out_;
end;

function DoScanNext(Ctx: TMCPCallContext): TJSONObject;
var
  W: TNextScanWork;
  ScanId, JobId: string;
begin
  W := TNextScanWork.Create(Ctx, mtInspect);
  W.ScanId := Ctx.Str('scan_id');
  W.P := Parameters(Ctx);
  try
    Access.Check(mtInspect);
    RunOnMain(@W.Run, 20000, Ctx);
    ScanId := W.ScanId;
    JobId := W.JobId;
  finally
    W.Free;
  end;
  Result := Follow(Ctx, ScanId, JobId);
end;

function DoAobScan(Ctx: TMCPCallContext): TJSONObject;
var
  W: TStartScanWork;
  JobId: string;
begin
  W := TStartScanWork.Create(Ctx, mtInspect);
  W.P := Parameters(Ctx);
  W.P.Comparison := 'exact';
  W.P.TypeName := 'bytes';
  W.P.Value := Ctx.Str('pattern');
  W.P.Writable := Ctx.Str('writable', 'any');
  W.P.CopyOnWrite := 'any';
  W.Aob := True;
  W.AobLimit := PageLimit(Ctx, 20, 200);
  try
    Access.Check(mtInspect);
    RunOnMain(@W.Run, 20000, Ctx);
    JobId := W.JobId;
  finally
    W.Free;
  end;
  Result := Follow(Ctx, '', JobId);
end;

function DoPointerStart(Ctx: TMCPCallContext): TJSONObject;
var
  W: TPointerStartWork;
  ScanId, JobId: string;
begin
  W := TPointerStartWork.Create(Ctx, mtInspect);
  W.Expr := Ctx.Str('address');
  W.Module := Ctx.Str('module');
  W.Depth := Ctx.Int('max_depth', 4);
  W.MaxOffset := Ctx.Int('max_offset', 2048);
  W.MaxResults := Ctx.Int('max_results', 1000);
  try
    Access.Check(mtInspect);
    RunOnMain(@W.Run, 20000, Ctx);
    ScanId := W.Output.Get('scan_id', '');
    JobId := W.JobId;
  finally
    W.Free;
  end;
  Result := Follow(Ctx, ScanId, JobId);
end;

function PointerPage(Ctx: TMCPCallContext; Rescan: Boolean): TJSONObject;
var
  W: TPointerPageWork;
begin
  W := TPointerPageWork.Create(Ctx, mtInspect);
  W.ScanId := Ctx.Str('scan_id');
  W.Rescan := Rescan;
  W.Expr := Ctx.Str('address');
  W.Offset := PageOffset(Ctx);
  W.Limit := PageLimit(Ctx, 50, 100);
  Result := Perform(W, 30000);
end;

function DoPointerResults(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := PointerPage(Ctx, False);
end;

function DoPointerRescan(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := PointerPage(Ctx, True);
end;

function DoPointerClose(Ctx: TMCPCallContext): TJSONObject;
var
  W: TPointerCloseWork;
begin
  W := TPointerCloseWork.Create(Ctx, mtInspect);
  W.ScanId := Ctx.Str('scan_id');
  Result := Perform(W);
end;

function DoSignature(Ctx: TMCPCallContext): TJSONObject;
var
  W: TSignatureWork;
begin
  W := TSignatureWork.Create(Ctx, mtInspect);
  W.Expr := Ctx.Str('address');
  W.MinBytes := Ctx.Int('min_bytes', 5);
  Result := Perform(W, 30000);
end;

function DoScanResults(Ctx: TMCPCallContext): TJSONObject;
var
  W: TResultsWork;
begin
  W := TResultsWork.Create(Ctx, mtInspect);
  W.ScanId := Ctx.Str('scan_id');
  W.Offset := PageOffset(Ctx);
  W.Limit := PageLimit(Ctx, 50, 300);
  Result := Perform(W);
end;

function Command(Ctx: TMCPCallContext; const Name: string): TJSONObject;
var
  W: TScanCommand;
begin
  W := TScanCommand.Create(Ctx, mtInspect);
  W.ScanId := Ctx.Str('scan_id');
  W.Command := Name;
  Result := Perform(W);
end;

function DoScanClose(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Command(Ctx, 'close');
end;

function DoScanUndo(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Command(Ctx, 'undo');
end;

procedure RegisterScanTools;
const
  Values = '"value":{"description":"Number as text or JSON number; text; byte pattern; group command"},' +
    '"value2":{"description":"Upper bound for between"},';
  Wait = '"wait_ms":{"type":"integer","minimum":0,"maximum":45000}';
  Range = '"module":{"type":"string","maxLength":260},"start":{"type":"string","maxLength":512},' +
    '"end":{"type":"string","maxLength":512},';
  Protect = '"writable":{"type":"string","enum":["yes","no","any"]},"executable":{"type":"string","enum":["yes","no","any"]},';
begin
  RegisterTool('scan_start', 'First scan', 'scan', mtInspect, [tfOpenWorld],
    'Searches the process memory for a value and opens a scan. comparison: exact, greater, less, ' +
    'between or unknown (value not known yet). Default: writable memory, natural alignment. {tier}' +
    'Returns scan_id, found and the first results, or job_id after wait_ms. Narrow with scan_next; at ' +
    'most 4 open scans.',
    Schema('"type":{"type":"string","enum":["i8","u8","i16","u16","i32","u32","i64","u64","f32","f64",' +
      '"string_utf8","string_utf16","bytes","all","grouped"]},' +
      '"comparison":{"type":"string","enum":["exact","greater","less","between","unknown"]},' + Values + Range +
      Protect + '"copy_on_write":{"type":"string","enum":["yes","no","any"]},' +
      '"alignment":{"type":"integer","minimum":1,"maximum":4096},"case_sensitive":{"type":"boolean"},' +
      '"rounding":{"type":"string","enum":["rounded","extreme","truncated"]},' + Wait, 'type'), @DoScanStart);
  RegisterTool('scan_next', 'Next scan', 'scan', mtInspect, [tfOpenWorld],
    'Keeps the results of a scan that now match: exact, greater, less, between, increased, decreased, ' +
    'changed, unchanged, increased_by or decreased_by. Call it after the value changed in the program. ' +
    '{tier}increased and decreased compare the raw unsigned bits for integers, like the GUI.',
    Schema('"scan_id":{"type":"string","maxLength":32},"comparison":{"type":"string","enum":["exact",' +
      '"greater","less","between","increased","decreased","changed","unchanged","increased_by","decreased_by"]},' +
      Values + '"rounding":{"type":"string","enum":["rounded","extreme","truncated"]},' +
      '"case_sensitive":{"type":"boolean"},' + Wait, 'scan_id,comparison'), @DoScanNext);
  RegisterTool('scan_results', 'Scan results', 'scan', mtInspect, [tfReadOnly, tfOpenWorld],
    'Addresses of a scan with their current and previous values. {tier}At most 300 per page.',
    Schema('"scan_id":{"type":"string","maxLength":32},"limit":{"type":"integer","minimum":1,"maximum":300},' +
      '"cursor":{"type":"string","maxLength":16}', 'scan_id'), @DoScanResults);
  RegisterTool('scan_close', 'Close a scan', 'scan', mtInspect, [tfIdempotent],
    'Frees a scan and its files (running or not). {tier}',
    Schema('"scan_id":{"type":"string","maxLength":32}', 'scan_id'), @DoScanClose);
  RegisterTool('scan_undo', 'Undo the last scan', 'scan', mtInspect, [],
    'Goes back to the results before the last scan_next. {tier}Only one step.',
    Schema('"scan_id":{"type":"string","maxLength":32}', 'scan_id'), @DoScanUndo);
  RegisterTool('aob_scan', 'Find a byte pattern', 'scan', mtInspect, [tfReadOnly, tfOpenWorld],
    'Finds a byte pattern with ?? wildcards, in all memory or one module, and says whether it is ' +
    'unique. Use it to locate code again after an update. {tier}Up to 200 matches.',
    Schema('"pattern":{"type":"string","maxLength":1024},' + Range + Protect +
      '"limit":{"type":"integer","minimum":1,"maximum":200},' + Wait, 'pattern'), @DoAobScan);

  RegisterTool('aob_signature', 'Make a signature', 'scan', mtInspect, [tfReadOnly, tfOpenWorld],
    'Builds a byte pattern that is unique in its module and marks the instruction at address, to find ' +
    'it again after an update. {tier}Returns pattern and offset from the match.',
    Schema(AddressSchema + ',"min_bytes":{"type":"integer","minimum":1,"maximum":32}', 'address'), @DoSignature);
  RegisterTool('pointer_scan_start', 'Pointer scan', 'pointers', mtInspect, [tfOpenWorld],
    'Finds paths that start inside a module and lead to an address, so the value can be found again ' +
    'after a restart. {tier}Then restart the program, find the value again and call pointer_scan_rescan. ' +
    'Returns expressions usable as addresses. Up to 7 levels and 4 kept scans.',
    Schema(AddressSchema + ',"max_depth":{"type":"integer","minimum":1,"maximum":7},' +
      '"max_offset":{"type":"integer","minimum":0,"maximum":8192},' +
      '"max_results":{"type":"integer","minimum":1,"maximum":5000},' +
      '"module":{"type":"string","maxLength":260,"description":"Only paths starting in this module"},' + Wait,
      'address'), @DoPointerStart);
  RegisterTool('pointer_scan_results', 'Pointer paths', 'pointers', mtInspect, [tfReadOnly, tfOpenWorld],
    'The paths of a pointer scan with where each leads now, shortest first. {tier}100 per page.',
    Schema('"scan_id":{"type":"string","maxLength":32},"limit":{"type":"integer","minimum":1,"maximum":100},' +
      '"cursor":{"type":"string","maxLength":16}', 'scan_id'), @DoPointerResults);
  RegisterTool('pointer_scan_rescan', 'Narrow pointer paths', 'pointers', mtInspect, [tfOpenWorld],
    'Keeps the paths that now lead to address. Run it after the program restarted (with a new grant) ' +
    'and you found the value again. {tier}',
    Schema('"scan_id":{"type":"string","maxLength":32},' + AddressSchema +
      ',"limit":{"type":"integer","minimum":1,"maximum":100}', 'scan_id,address'), @DoPointerRescan);
  RegisterTool('pointer_scan_close', 'Close a pointer scan', 'pointers', mtInspect, [tfIdempotent],
    'Stops and forgets a pointer scan. {tier}',
    Schema('"scan_id":{"type":"string","maxLength":32}', 'scan_id'), @DoPointerClose);

  RegisterGrantCleanup(@CloseAllScans);
end;

end.
