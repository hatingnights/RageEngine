unit mcpcore;

{ RageEngine MCP core: access tiers, tool registry, audit log, bookmarks and snapshots.
  No engine dependencies, testable standalone. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, syncobjs, fpjson, jsonparser, sha1, DateUtils;

const
  MCP_API_VERSION = '3.0';
  SNAPSHOT_FORMAT_VERSION = 1;
  MAX_BUFFER_BYTES = 65536;
  MAX_AUDIT_ENTRIES = 1000;
  MAX_BOOKMARKS = 1000;
  MAX_SNAPSHOTS = 64;
  MAX_AUDIT_ARGS = 200;

type
  { What a person can allow. read is always on; analyze and write_workspace concern files and the
    workspace; inspect to script concern one process and are held by mcpaccess. }
  TMCPTier = (mtRead, mtAnalyze, mtWriteWorkspace, mtInspect, mtModify, mtControl, mtScript);
  TMCPTiers = set of TMCPTier;

const
  WORKSPACE_TIERS = [mtAnalyze, mtWriteWorkspace];
  PROCESS_TIERS = [mtInspect, mtModify, mtControl, mtScript];

type
  { A failure the model can act on: it becomes an isError result with code, message and hint. }
  EToolError = class(Exception)
  public
    Code, Hint: string;
    constructor CreateTool(const ACode, AMessage: string; const AHint: string = '');
  end;

  { One tool call, as seen by the handler. Handlers run on the HTTP thread and reach the engine
    only through mcpdispatch. }
  TMCPCallContext = class
  private
    function Find(const Name: string): TJSONData;
  public
    Client: string;
    Args: TJSONObject;      // never nil, owned by the caller
    Target: string;         // process the call acted on, for the audit log
    ChangeId: Integer;      // modification made by the call, for the audit log
    Summary: string;        // short outcome for the audit log, default 'ok'
    function Has(const Name: string): Boolean;
    function Str(const Name: string; const Default: string = ''): string;
    function Int(const Name: string; Default: Int64 = 0): Int64;
    function Bool(const Name: string; Default: Boolean = False): Boolean;
    function Arr(const Name: string): TJSONArray;     // nil when absent
    { True when the client gave up (closed the connection or sent notifications/cancelled). }
    function Cancelled: Boolean; virtual;
    procedure Progress(Value, Total: Double; const Msg: string); virtual;
  end;

  TMCPToolHandler = function(Ctx: TMCPCallContext): TJSONObject;

  TMCPToolFlag = (tfReadOnly, tfDestructive, tfIdempotent, tfOpenWorld,
    tfControlPlane);   // never waits for a free request slot (status, jobs, cancel)
  TMCPToolFlags = set of TMCPToolFlag;

  TMCPTool = record
    Name, Title, Category, Description: string;
    Tier: TMCPTier;          // the least a call needs; a handler can require more
    Flags: TMCPToolFlags;
    InputSchema: string;     // JSON object text
    Handler: TMCPToolHandler;
  end;

  TAuditEntry = record
    Seq: Int64;
    Time: TDateTime;
    Client: string;
    Tool: string;
    Tier: string;
    Target: string;
    Args: string;            // redacted, at most MAX_AUDIT_ARGS
    Status: string;          // ok | error | denied | cancelled | running
    DurationMs: Integer;
    Summary: string;
    ChangeId: Integer;
  end;

  TProvenance = (pvVerified, pvUnverified, pvStale, pvError, pvManual);

  TBookmark = record
    Id: Integer;
    Name: string;
    Address: string;
    Note: string;
    Source: string;       // 'ai:<client>' or 'manual'
    Provenance: TProvenance;
    Session: string;
    Created: TDateTime;
  end;

  TSnapshot = record
    Id: Integer;
    Name: string;
    Session: string;
    Created: TDateTime;
    Note: string;
    Data: TBytes;
    Digest: string;       // SHA-1 hex, integrity only (not a security boundary)
  end;

  TDiffRun = record
    Offset: Integer;
    Length: Integer;
  end;

  TMCPCore = class
  private
    FLock: TCriticalSection;
    FSeq: Int64;
    FAudit: array of TAuditEntry;
    FBookmarks: array of TBookmark;
    FSnaps: array of TSnapshot;
    FNextBookmark, FNextSnap: Integer;
    FSession: string;
    FWorkspaceTiers: TMCPTiers;
    FStarted: TDateTime;
    FRevision: Int64;
    function BookmarkRange(Offset, Limit: Integer): TJSONObject;
  public
    constructor Create;
    destructor Destroy; override;
    { New id and uptime, no workspace grant. The log, bookmarks and snapshots stay:
      they live as long as the application. }
    procedure NewSession;
    function Session: string;
    { Changes whenever something the lists show changes. }
    function Revision: Int64;
    procedure Touch;
    function Uptime: Int64;
    function WorkspaceTiers: TMCPTiers;
    procedure SetWorkspaceTiers(T: TMCPTiers);
    function WorkspaceAllowed(T: TMCPTier): Boolean;
    procedure RevokeWorkspace;

    function BeginCall(const Client, Tool: string; const Tier: string = '';
      const Args: string = ''): Int64;
    procedure EndCall(Seq: Int64; const Status, Summary: string; DurMs: Integer;
      const Target: string = ''; ChangeId: Integer = 0);
    procedure Log(const Client, Tool, Status, Summary: string; DurMs: Integer;
      const Target: string = '');
    function AuditCount: Integer;
    function AuditPage(Offset, Limit: Integer; const Filter: string): TJSONArray;
    function AuditAsText: string;
    procedure ClearAudit;

    function AddBookmark(const AName, Addr, Note, Source: string;
      Prov: TProvenance; out Err: string): Integer;
    function BookmarksJson(Offset, Limit: Integer): TJSONObject;   // one page, at most 100
    function AllBookmarksJson: TJSONObject;                        // for lists and exports
    function BookmarkCount: Integer;

    function AddSnapshot(const AName, Note: string; const Data: TBytes;
      out Err: string): Integer;
    function SnapshotsJson: TJSONObject;
    function SnapshotMeta(Id: Integer): TJSONObject;
    function CompareSnapshots(A, B: Integer; MaxRuns: Integer): TJSONObject;
    function SnapshotExportJson(Id: Integer): TJSONObject;
    function SnapshotImportJson(Doc: TJSONObject; out Err: string): Integer;
    function SnapshotMarkdown(A, B: Integer): string;
    function SnapshotCount: Integer;
  end;

function ProvenanceName(P: TProvenance): string;
function TierName(T: TMCPTier): string;
function TryTierByName(const Name: string; out T: TMCPTier): Boolean;
function TierList(T: TMCPTiers): string;              // "inspect, modify"
function TiersJson(T: TMCPTiers): TJSONArray;
function HexToBytes(const S: string; out B: TBytes; out Err: string): Boolean;
function BytesToHex(const B: TBytes; Count: Integer = -1): string;
function SHA1Hex(const B: TBytes): string;
function RedactSecrets(const S: string): string;
function ParseAddress(const S: string; out V: QWord): Boolean;
{ True for paths the file tools must not open: relative traversal, UNC and device paths. }
function IsPathRejected(const Path: string): Boolean;
function DiffBytes(const A, B: TBytes; MaxRuns: Integer;
  out Runs: array of TDiffRun; out RunCount, ChangedBytes: Integer): Boolean;
function InspectBuffer(const B: TBytes; Endian: string): TJSONObject;

{ Lists take "limit" and an opaque "cursor"; the reply carries "next_cursor" when there is more. }
function PageOffset(Ctx: TMCPCallContext): Integer;
function PageLimit(Ctx: TMCPCallContext; Default, Max: Integer): Integer;
procedure AddNextCursor(Res: TJSONObject; NextOffset, Total: Int64);
{ Input schema text for an object with the given "name": ... property definitions. }
function Schema(const Properties: string; const Required: string = ''): string;

procedure RegisterTool(const Name, Title, Category: string; Tier: TMCPTier; Flags: TMCPToolFlags;
  const Description, InputSchema: string; Handler: TMCPToolHandler);
function ToolCount: Integer;
function ToolAt(I: Integer): TMCPTool;
function FindTool(const Name: string; out T: TMCPTool): Boolean;

var
  Core: TMCPCore = nil;
  // Runtime limits, set from the settings (defaults are the constants above).
  LimitAudit: Integer = MAX_AUDIT_ENTRIES;
  LimitBookmarks: Integer = MAX_BOOKMARKS;
  LimitSnapshots: Integer = MAX_SNAPSHOTS;

implementation

var
  Tools: array of TMCPTool;

constructor EToolError.CreateTool(const ACode, AMessage: string; const AHint: string);
begin
  inherited Create(AMessage);
  Code := ACode;
  Hint := AHint;
end;

{ TMCPCallContext }

function TMCPCallContext.Find(const Name: string): TJSONData;
begin
  Result := nil;
  if Args <> nil then Result := Args.Find(Name);
  if (Result <> nil) and (Result.JSONType = jtNull) then Result := nil;
end;

function TMCPCallContext.Has(const Name: string): Boolean;
begin
  Result := Find(Name) <> nil;
end;

function TMCPCallContext.Str(const Name: string; const Default: string): string;
var
  D: TJSONData;
begin
  D := Find(Name);
  if D = nil then Result := Default else Result := D.AsString;
end;

function TMCPCallContext.Int(const Name: string; Default: Int64): Int64;
var
  D: TJSONData;
begin
  D := Find(Name);
  if D = nil then Result := Default else Result := D.AsInt64;
end;

function TMCPCallContext.Bool(const Name: string; Default: Boolean): Boolean;
var
  D: TJSONData;
begin
  D := Find(Name);
  if D = nil then Result := Default else Result := D.AsBoolean;
end;

function TMCPCallContext.Arr(const Name: string): TJSONArray;
var
  D: TJSONData;
begin
  D := Find(Name);
  if D is TJSONArray then Result := TJSONArray(D) else Result := nil;
end;

function TMCPCallContext.Cancelled: Boolean;
begin
  Result := False;
end;

procedure TMCPCallContext.Progress(Value, Total: Double; const Msg: string);
begin
end;

{ paging and schemas }

function PageOffset(Ctx: TMCPCallContext): Integer;
var
  S: string;
begin
  S := Ctx.Str('cursor', '');
  if S = '' then Exit(0);
  if not TryStrToInt(S, Result) or (Result < 0) then
    raise EToolError.CreateTool('invalid_argument', 'Invalid cursor', 'Use next_cursor from the previous reply');
end;

function PageLimit(Ctx: TMCPCallContext; Default, Max: Integer): Integer;
begin
  Result := Ctx.Int('limit', Default);
  if Result < 1 then Result := 1;
  if Result > Max then Result := Max;
end;

procedure AddNextCursor(Res: TJSONObject; NextOffset, Total: Int64);
begin
  if NextOffset >= Total then Exit;
  Res.Add('truncated', True);
  Res.Add('next_cursor', IntToStr(NextOffset));
end;

function Schema(const Properties, Required: string): string;
var
  Names: TStringList;
  I: Integer;
begin
  Result := '{"type":"object","properties":{' + Properties + '}';
  if Required <> '' then
  begin
    Names := TStringList.Create;
    try
      Names.CommaText := Required;
      Result := Result + ',"required":[';
      for I := 0 to Names.Count - 1 do
      begin
        if I > 0 then Result := Result + ',';
        Result := Result + '"' + Names[I] + '"';
      end;
      Result := Result + ']';
    finally
      Names.Free;
    end;
  end;
  Result := Result + ',"additionalProperties":false}';
end;

{ registry }

procedure RegisterTool(const Name, Title, Category: string; Tier: TMCPTier; Flags: TMCPToolFlags;
  const Description, InputSchema: string; Handler: TMCPToolHandler);
var
  T: TMCPTool;
begin
  T.Name := Name; T.Title := Title; T.Category := Category; T.Tier := Tier; T.Flags := Flags;
  T.Description := Description; T.InputSchema := InputSchema; T.Handler := Handler;
  SetLength(Tools, Length(Tools) + 1);
  Tools[High(Tools)] := T;
end;

function ToolCount: Integer;
begin
  Result := Length(Tools);
end;

function ToolAt(I: Integer): TMCPTool;
begin
  Result := Tools[I];
end;

function FindTool(const Name: string; out T: TMCPTool): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(Tools) do
    if Tools[I].Name = Name then
    begin
      T := Tools[I];
      Exit(True);
    end;
  Result := False;
end;

{ tiers }

const
  TierNames: array[TMCPTier] of string =
    ('read', 'analyze', 'write_workspace', 'inspect', 'modify', 'control', 'script');

function TierName(T: TMCPTier): string;
begin
  Result := TierNames[T];
end;

function TryTierByName(const Name: string; out T: TMCPTier): Boolean;
var
  X: TMCPTier;
begin
  for X := Low(TMCPTier) to High(TMCPTier) do
    if TierNames[X] = Name then
    begin
      T := X;
      Exit(True);
    end;
  Result := False;
end;

function TierList(T: TMCPTiers): string;
var
  X: TMCPTier;
begin
  Result := '';
  for X := Low(TMCPTier) to High(TMCPTier) do
    if X in T then
    begin
      if Result <> '' then Result := Result + ', ';
      Result := Result + TierNames[X];
    end;
end;

function TiersJson(T: TMCPTiers): TJSONArray;
var
  X: TMCPTier;
begin
  Result := TJSONArray.Create;
  for X := Low(TMCPTier) to High(TMCPTier) do
    if X in T then Result.Add(TierNames[X]);
end;

function ProvenanceName(P: TProvenance): string;
begin
  case P of
    pvVerified: Result := 'verified';
    pvUnverified: Result := 'unverified';
    pvStale: Result := 'stale';
    pvError: Result := 'error';
    pvManual: Result := 'manual';
  end;
end;

function HexToBytes(const S: string; out B: TBytes; out Err: string): Boolean;
var
  I, N, Hi: Integer;
  C: Char;
  V: Integer;
begin
  SetLength(B, 0);
  Err := '';
  N := 0;
  Hi := -1;
  SetLength(B, Length(S) div 2 + 1);
  for I := 1 to Length(S) do
  begin
    C := S[I];
    case C of
      '0'..'9': V := Ord(C) - 48;
      'a'..'f': V := Ord(C) - 87;
      'A'..'F': V := Ord(C) - 55;
      ' ', #9, #10, #13: Continue;
    else
      SetLength(B, 0);
      Err := 'Invalid hex character at position ' + IntToStr(I);
      Exit(False);
    end;
    if Hi < 0 then
      Hi := V
    else
    begin
      if N >= MAX_BUFFER_BYTES then
      begin
        SetLength(B, 0);
        Err := 'Buffer exceeds ' + IntToStr(MAX_BUFFER_BYTES) + ' bytes';
        Exit(False);
      end;
      B[N] := Byte(Hi * 16 + V);
      Inc(N);
      Hi := -1;
    end;
  end;
  if Hi >= 0 then
  begin
    SetLength(B, 0);
    Err := 'Odd number of hex digits';
    Exit(False);
  end;
  SetLength(B, N);
  Result := N > 0;
  if not Result then Err := 'Empty buffer';
end;

function BytesToHex(const B: TBytes; Count: Integer): string;
var
  I: Integer;
begin
  if (Count < 0) or (Count > Length(B)) then Count := Length(B);
  Result := '';
  for I := 0 to Count - 1 do
    Result := Result + IntToHex(B[I], 2);
end;

function SHA1Hex(const B: TBytes): string;
var
  Ctx: TSHA1Context;
  Dig: TSHA1Digest;
  I: Integer;
begin
  SHA1Init(Ctx);
  if Length(B) > 0 then SHA1Update(Ctx, B[0], Length(B));
  SHA1Final(Ctx, Dig);
  Result := '';
  for I := 0 to High(Dig) do Result := Result + LowerCase(IntToHex(Dig[I], 2));
end;

function RedactSecrets(const S: string): string;
var
  I, RunStart: Integer;
  Out_: string;
  Marker: string;
begin
  // 1) "Bearer <token>" -> "Bearer [redacted]"
  Result := '';
  Marker := 'Bearer ';
  I := 1;
  while I <= Length(S) do
  begin
    if Copy(S, I, Length(Marker)) = Marker then
    begin
      Result := Result + Marker + '[redacted]';
      Inc(I, Length(Marker));
      while (I <= Length(S)) and not (S[I] in [' ', '"', #13, #10]) do Inc(I);
    end
    else
    begin
      Result := Result + S[I];
      Inc(I);
    end;
  end;
  // 2) any run of >= 32 hex digits (token shaped) -> [redacted]
  Out_ := '';
  I := 1;
  while I <= Length(Result) do
  begin
    if Result[I] in ['0'..'9', 'a'..'f', 'A'..'F'] then
    begin
      RunStart := I;
      while (I <= Length(Result)) and (Result[I] in ['0'..'9', 'a'..'f', 'A'..'F']) do Inc(I);
      if I - RunStart >= 32 then Out_ := Out_ + '[redacted]'
      else Out_ := Out_ + Copy(Result, RunStart, I - RunStart);
    end
    else
    begin
      Out_ := Out_ + Result[I];
      Inc(I);
    end;
  end;
  Result := Out_;
end;

function ParseAddress(const S: string; out V: QWord): Boolean;
var
  T: string;
begin
  T := Trim(S);
  if (Length(T) > 2) and (T[1] = '0') and (UpCase(T[2]) = 'X') then
    T := '$' + Copy(T, 3, MaxInt);
  if (T <> '') and (T[1] <> '$') then T := '$' + T;
  Result := (Length(T) <= 17) and TryStrToQWord(T, V);
end;

function IsPathRejected(const Path: string): Boolean;
var
  P: string;
begin
  // Windows reads "\/host\share" and "//host/share" as UNC too
  P := StringReplace(Path, '/', '\', [rfReplaceAll]);
  Result := (Pos('..', P) > 0)
    or (Pos('\\', P) = 1)       // UNC, \\?\ and \\.\
    or (Pos('\??\', P) = 1);    // NT object namespace
end;

function DiffBytes(const A, B: TBytes; MaxRuns: Integer;
  out Runs: array of TDiffRun; out RunCount, ChangedBytes: Integer): Boolean;
var
  I, N, Start: Integer;
begin
  RunCount := 0;
  ChangedBytes := 0;
  N := Length(A);
  if Length(B) < N then N := Length(B);
  if MaxRuns > Length(Runs) then MaxRuns := Length(Runs);
  I := 0;
  while I < N do
  begin
    if A[I] <> B[I] then
    begin
      Start := I;
      while (I < N) and (A[I] <> B[I]) do
      begin
        Inc(ChangedBytes);
        Inc(I);
      end;
      if RunCount < MaxRuns then
      begin
        Runs[RunCount].Offset := Start;
        Runs[RunCount].Length := I - Start;
      end;
      Inc(RunCount);
    end
    else
      Inc(I);
  end;
  Result := Length(A) = Length(B);
end;

function InspectBuffer(const B: TBytes; Endian: string): TJSONObject;
var
  Hex, Ascii: string;
  I, N: Integer;
  Big: Boolean;
  U: array[0..7] of Byte;
  V32: LongWord;
  V64: QWord;
  F32: Single;
  F64: Double;
  Obj: TJSONObject;

  procedure Load(Cnt: Integer);
  var K: Integer;
  begin
    FillChar(U, SizeOf(U), 0);
    for K := 0 to Cnt - 1 do
      if Big then U[K] := B[Cnt - 1 - K] else U[K] := B[K];
  end;

begin
  Big := LowerCase(Endian) = 'big';
  N := Length(B);
  Hex := '';
  Ascii := '';
  for I := 0 to N - 1 do
  begin
    if I < 256 then
    begin
      Hex := Hex + IntToHex(B[I], 2) + ' ';
      if (B[I] >= 32) and (B[I] < 127) then Ascii := Ascii + Chr(B[I]) else Ascii := Ascii + '.';
    end;
  end;
  Result := TJSONObject.Create;
  Result.Add('size', N);
  if Big then Result.Add('endianness', 'big') else Result.Add('endianness', 'little');
  Result.Add('hex', Trim(Hex));
  Result.Add('ascii', Ascii);
  Result.Add('truncated_view', N > 256);
  if N >= 4 then
  begin
    Load(4);
    Move(U[0], V32, 4);
    Move(U[0], F32, 4);
    Obj := TJSONObject.Create;
    Obj.Add('uint32', Int64(V32));
    Obj.Add('int32', Int64(LongInt(V32)));
    if (V32 and $7F800000) <> $7F800000 then Obj.Add('float', Double(F32))
    else Obj.Add('float', TJSONNull.Create);   // NaN or infinity
    Result.Add('first4', Obj);
  end;
  if N >= 8 then
  begin
    Load(8);
    Move(U[0], V64, 8);
    Move(U[0], F64, 8);
    Obj := TJSONObject.Create;
    Obj.Add('uint64', '0x' + IntToHex(V64, 16));
    Obj.Add('int64', Int64(V64));
    if (V64 and QWord($7FF0000000000000)) <> QWord($7FF0000000000000) then Obj.Add('double', F64)
    else Obj.Add('double', TJSONNull.Create);
    Result.Add('first8', Obj);
  end;
end;

{ TMCPCore }

constructor TMCPCore.Create;
begin
  inherited Create;
  FLock := TCriticalSection.Create;
  FNextBookmark := 1;
  FNextSnap := 1;
  FStarted := Now;
  NewSession;
end;

destructor TMCPCore.Destroy;
begin
  FLock.Free;
  inherited Destroy;
end;

procedure TMCPCore.NewSession;
begin
  FLock.Enter;
  try
    FSession := FormatDateTime('yyyymmdd"T"hhnnss', Now) + '-' + IntToHex(Random($FFFF), 4);
    FStarted := Now;
    FWorkspaceTiers := [];
    Inc(FRevision);
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.Session: string;
begin
  FLock.Enter;
  try Result := FSession; finally FLock.Leave; end;
end;

procedure TMCPCore.Touch;
begin
  FLock.Enter;   // a critical section: entering it again on the same thread is fine
  try Inc(FRevision); finally FLock.Leave; end;
end;

function TMCPCore.Revision: Int64;
begin
  FLock.Enter;
  try Result := FRevision; finally FLock.Leave; end;
end;

function TMCPCore.Uptime: Int64;
begin
  Result := SecondsBetween(Now, FStarted);
end;

function TMCPCore.WorkspaceTiers: TMCPTiers;
begin
  FLock.Enter;
  try Result := FWorkspaceTiers; finally FLock.Leave; end;
end;

procedure TMCPCore.SetWorkspaceTiers(T: TMCPTiers);
begin
  FLock.Enter;
  try
    FWorkspaceTiers := T * WORKSPACE_TIERS;
    Inc(FRevision);
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.WorkspaceAllowed(T: TMCPTier): Boolean;
begin
  Result := (T = mtRead) or (T in WorkspaceTiers);
end;

procedure TMCPCore.RevokeWorkspace;
begin
  SetWorkspaceTiers([]);
end;

function TMCPCore.BeginCall(const Client, Tool, Tier, Args: string): Int64;
var
  E: TAuditEntry;
  I, Drop: Integer;
begin
  FLock.Enter;
  try
    Inc(FSeq);
    Result := FSeq;
    E.Seq := FSeq; E.Time := Now; E.Client := Client; E.Tool := Tool;
    E.Tier := Tier; E.Target := ''; E.ChangeId := 0;
    E.Args := Copy(RedactSecrets(Args), 1, MAX_AUDIT_ARGS);
    E.Status := 'running'; E.DurationMs := 0; E.Summary := '';
    Drop := Length(FAudit) - LimitAudit + 1;
    if Drop > 0 then
    begin
      for I := 0 to Length(FAudit) - Drop - 1 do FAudit[I] := FAudit[I + Drop];
      SetLength(FAudit, Length(FAudit) - Drop);
    end;
    SetLength(FAudit, Length(FAudit) + 1);
    FAudit[High(FAudit)] := E;
    Inc(FRevision);
  finally
    FLock.Leave;
  end;
end;

procedure TMCPCore.EndCall(Seq: Int64; const Status, Summary: string; DurMs: Integer;
  const Target: string; ChangeId: Integer);
var
  I: Integer;
begin
  FLock.Enter;
  try
    for I := High(FAudit) downto 0 do
      if FAudit[I].Seq = Seq then
      begin
        FAudit[I].Status := Status;
        FAudit[I].Summary := Copy(RedactSecrets(Summary), 1, 200);
        FAudit[I].DurationMs := DurMs;
        FAudit[I].Target := Copy(Target, 1, 100);
        FAudit[I].ChangeId := ChangeId;
        Inc(FRevision);
        Break;
      end;
  finally
    FLock.Leave;
  end;
end;

procedure TMCPCore.Log(const Client, Tool, Status, Summary: string; DurMs: Integer;
  const Target: string);
begin
  EndCall(BeginCall(Client, Tool), Status, Summary, DurMs, Target);
end;

function TMCPCore.AuditCount: Integer;
begin
  FLock.Enter;
  try Result := Length(FAudit); finally FLock.Leave; end;
end;

function TMCPCore.AuditPage(Offset, Limit: Integer; const Filter: string): TJSONArray;
var
  I, Skipped, Taken: Integer;
  O: TJSONObject;
  F: string;
begin
  Result := TJSONArray.Create;
  if Limit < 1 then Limit := 20;
  if Limit > 100 then Limit := 100;
  if Offset < 0 then Offset := 0;
  F := LowerCase(Filter);
  Skipped := 0; Taken := 0;
  FLock.Enter;
  try
    for I := High(FAudit) downto 0 do
    begin
      if (F <> '') and (Pos(F, LowerCase(FAudit[I].Tool + ' ' + FAudit[I].Status + ' ' + FAudit[I].Client)) = 0) then
        Continue;
      if Skipped < Offset then begin Inc(Skipped); Continue; end;
      if Taken >= Limit then Break;
      O := TJSONObject.Create;
      O.Add('seq', FAudit[I].Seq);
      O.Add('time', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', FAudit[I].Time));
      O.Add('client', FAudit[I].Client);
      O.Add('tool', FAudit[I].Tool);
      if FAudit[I].Tier <> '' then O.Add('tier', FAudit[I].Tier);
      if FAudit[I].Target <> '' then O.Add('target', FAudit[I].Target);
      if FAudit[I].Args <> '' then O.Add('arguments', FAudit[I].Args);
      O.Add('status', FAudit[I].Status);
      O.Add('duration_ms', FAudit[I].DurationMs);
      O.Add('summary', FAudit[I].Summary);
      if FAudit[I].ChangeId <> 0 then O.Add('change_id', FAudit[I].ChangeId);
      Result.Add(O);
      Inc(Taken);
    end;
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.AuditAsText: string;
var
  I: Integer;
begin
  Result := '';
  FLock.Enter;
  try
    for I := 0 to High(FAudit) do
      Result := Result + FormatDateTime('yyyy-mm-dd hh:nn:ss', FAudit[I].Time) + #9 +
        FAudit[I].Client + #9 + FAudit[I].Tool + #9 + FAudit[I].Tier + #9 + FAudit[I].Target + #9 +
        StringReplace(StringReplace(FAudit[I].Args, #13, ' ', [rfReplaceAll]), #10, ' ', [rfReplaceAll]) + #9 +
        FAudit[I].Status + #9 + IntToStr(FAudit[I].DurationMs) + 'ms' + #9 + FAudit[I].Summary + #9 +
        IntToStr(FAudit[I].ChangeId) + LineEnding;
  finally
    FLock.Leave;
  end;
end;

procedure TMCPCore.ClearAudit;
begin
  FLock.Enter;
  try
    SetLength(FAudit, 0);
    Inc(FRevision);
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.AddBookmark(const AName, Addr, Note, Source: string;
  Prov: TProvenance; out Err: string): Integer;
var
  A: QWord;
  B: TBookmark;
begin
  Err := '';
  Result := 0;
  if (Trim(AName) = '') or (Length(AName) > 64) then begin Err := 'Invalid name'; Exit; end;
  if not ParseAddress(Addr, A) then begin Err := 'Invalid address'; Exit; end;
  if Length(Note) > 512 then begin Err := 'Note too long'; Exit; end;
  FLock.Enter;
  try
    if Length(FBookmarks) >= LimitBookmarks then begin Err := 'Bookmark limit reached'; Exit; end;
    B.Id := FNextBookmark; Inc(FNextBookmark);
    B.Name := AName; B.Address := '0x' + IntToHex(A, 1); B.Note := Note;
    B.Source := Source; B.Provenance := Prov; B.Session := FSession; B.Created := Now;
    SetLength(FBookmarks, Length(FBookmarks) + 1);
    FBookmarks[High(FBookmarks)] := B;
    Result := B.Id;
    Inc(FRevision);
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.BookmarkCount: Integer;
begin
  FLock.Enter;
  try Result := Length(FBookmarks); finally FLock.Leave; end;
end;

function TMCPCore.BookmarksJson(Offset, Limit: Integer): TJSONObject;
begin
  if Limit < 1 then Limit := 20;
  if Limit > 100 then Limit := 100;
  if Offset < 0 then Offset := 0;
  Result := BookmarkRange(Offset, Limit);
end;

function TMCPCore.AllBookmarksJson: TJSONObject;
begin
  Result := BookmarkRange(0, MaxInt);
end;

function TMCPCore.BookmarkRange(Offset, Limit: Integer): TJSONObject;
var
  Arr: TJSONArray;
  I, Last: Integer;
  O: TJSONObject;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  FLock.Enter;
  try
    Result.Add('total', Length(FBookmarks));
    if Limit > Length(FBookmarks) - Offset then Last := High(FBookmarks)
    else Last := Offset + Limit - 1;
    for I := Offset to Last do
    begin
      O := TJSONObject.Create;
      O.Add('id', FBookmarks[I].Id);
      O.Add('name', FBookmarks[I].Name);
      O.Add('address', FBookmarks[I].Address);
      O.Add('note', FBookmarks[I].Note);
      O.Add('source', FBookmarks[I].Source);
      O.Add('provenance', ProvenanceName(FBookmarks[I].Provenance));
      O.Add('session', FBookmarks[I].Session);
      Arr.Add(O);
    end;
    Result.Add('offset', Offset);
    Result.Add('items', Arr);
    if Last < High(FBookmarks) then Result.Add('next_offset', Last + 1);
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.AddSnapshot(const AName, Note: string; const Data: TBytes;
  out Err: string): Integer;
var
  S: TSnapshot;
begin
  Err := '';
  Result := 0;
  if (Trim(AName) = '') or (Length(AName) > 64) then begin Err := 'Invalid name'; Exit; end;
  if (Length(Data) = 0) or (Length(Data) > MAX_BUFFER_BYTES) then begin Err := 'Invalid size'; Exit; end;
  FLock.Enter;
  try
    if Length(FSnaps) >= LimitSnapshots then begin Err := 'Snapshot limit reached'; Exit; end;
    S.Id := FNextSnap; Inc(FNextSnap);
    S.Name := AName; S.Note := Note; S.Session := FSession; S.Created := Now;
    S.Data := Copy(Data, 0, Length(Data));
    S.Digest := SHA1Hex(S.Data);
    SetLength(FSnaps, Length(FSnaps) + 1);
    FSnaps[High(FSnaps)] := S;
    Result := S.Id;
    Inc(FRevision);
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.SnapshotCount: Integer;
begin
  FLock.Enter;
  try Result := Length(FSnaps); finally FLock.Leave; end;
end;

function SnapMeta(const S: TSnapshot): TJSONObject;
begin
  Result := TJSONObject.Create;
  Result.Add('id', S.Id);
  Result.Add('name', S.Name);
  Result.Add('session', S.Session);
  Result.Add('created', FormatDateTime('yyyy-mm-dd"T"hh:nn:ss', S.Created));
  Result.Add('size', Length(S.Data));
  Result.Add('sha1', S.Digest);
  Result.Add('integrity', SHA1Hex(S.Data) = S.Digest);
  Result.Add('note', S.Note);
end;

function TMCPCore.SnapshotsJson: TJSONObject;
var
  Arr: TJSONArray;
  I: Integer;
begin
  Result := TJSONObject.Create;
  Arr := TJSONArray.Create;
  FLock.Enter;
  try
    for I := 0 to High(FSnaps) do Arr.Add(SnapMeta(FSnaps[I]));
  finally
    FLock.Leave;
  end;
  Result.Add('snapshots', Arr);
end;

function TMCPCore.SnapshotMeta(Id: Integer): TJSONObject;
var
  I: Integer;
begin
  Result := nil;
  FLock.Enter;
  try
    for I := 0 to High(FSnaps) do
      if FSnaps[I].Id = Id then Exit(SnapMeta(FSnaps[I]));
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.CompareSnapshots(A, B: Integer; MaxRuns: Integer): TJSONObject;
var
  I: Integer;
  SA, SB: TBytes;
  FoundA, FoundB: Boolean;
  Runs: array of TDiffRun;
  RunCount, Changed: Integer;
  Arr: TJSONArray;
  O: TJSONObject;
  SameLen: Boolean;
begin
  Result := nil;
  FoundA := False; FoundB := False;
  FLock.Enter;
  try
    for I := 0 to High(FSnaps) do
    begin
      if FSnaps[I].Id = A then begin SA := Copy(FSnaps[I].Data, 0, MaxInt); FoundA := True; end;
      if FSnaps[I].Id = B then begin SB := Copy(FSnaps[I].Data, 0, MaxInt); FoundB := True; end;
    end;
  finally
    FLock.Leave;
  end;
  if not (FoundA and FoundB) then Exit;
  if (MaxRuns < 1) or (MaxRuns > 200) then MaxRuns := 50;
  SetLength(Runs, MaxRuns);
  SameLen := DiffBytes(SA, SB, MaxRuns, Runs, RunCount, Changed);
  Result := TJSONObject.Create;
  Result.Add('a', A); Result.Add('b', B);
  Result.Add('size_a', Length(SA)); Result.Add('size_b', Length(SB));
  Result.Add('same_length', SameLen);
  Result.Add('compared_bytes', Integer(Length(SA) < Length(SB)) * Length(SA) + Integer(Length(SA) >= Length(SB)) * Length(SB));
  Result.Add('changed_bytes', Changed);
  Result.Add('run_count', RunCount);
  Arr := TJSONArray.Create;
  for I := 0 to RunCount - 1 do
  begin
    if I >= MaxRuns then Break;
    O := TJSONObject.Create;
    O.Add('offset', Runs[I].Offset);
    O.Add('length', Runs[I].Length);
    Arr.Add(O);
  end;
  Result.Add('runs', Arr);
  Result.Add('runs_truncated', RunCount > MaxRuns);
end;

function TMCPCore.SnapshotExportJson(Id: Integer): TJSONObject;
var
  I: Integer;
begin
  Result := nil;
  FLock.Enter;
  try
    for I := 0 to High(FSnaps) do
      if FSnaps[I].Id = Id then
      begin
        Result := SnapMeta(FSnaps[I]);
        Result.Add('format', 'rageengine-snapshot');
        Result.Add('format_version', SNAPSHOT_FORMAT_VERSION);
        Result.Add('hex', BytesToHex(FSnaps[I].Data));
        Exit;
      end;
  finally
    FLock.Leave;
  end;
end;

function TMCPCore.SnapshotImportJson(Doc: TJSONObject; out Err: string): Integer;
var
  B: TBytes;
  Hex: string;
begin
  Result := 0;
  if Doc.Get('format', '') <> 'rageengine-snapshot' then begin Err := 'Not a RageEngine snapshot'; Exit; end;
  if Doc.Get('format_version', 0) <> SNAPSHOT_FORMAT_VERSION then begin Err := 'Unsupported format_version'; Exit; end;
  Hex := Doc.Get('hex', '');
  if not HexToBytes(Hex, B, Err) then Exit;
  if SHA1Hex(B) <> Doc.Get('sha1', '') then begin Err := 'Integrity check failed (sha1 mismatch)'; Exit; end;
  Result := AddSnapshot(Doc.Get('name', 'imported'), Doc.Get('note', ''), B, Err);
end;

function TMCPCore.SnapshotMarkdown(A, B: Integer): string;
var
  R: TJSONObject;
  Runs: TJSONArray;
  I: Integer;
begin
  R := CompareSnapshots(A, B, 200);
  if R = nil then Exit('Snapshot not found.' + LineEnding);
  try
    Result := '# Snapshot diff ' + IntToStr(A) + ' vs ' + IntToStr(B) + LineEnding + LineEnding +
      '- Session: ' + Session + LineEnding +
      '- Changed bytes: ' + IntToStr(R.Get('changed_bytes', 0)) + LineEnding +
      '- Runs: ' + IntToStr(R.Get('run_count', 0)) + LineEnding + LineEnding +
      '| Offset | Length |' + LineEnding + '|---|---|' + LineEnding;
    Runs := R.Arrays['runs'];
    for I := 0 to Runs.Count - 1 do
      Result := Result + '| 0x' + IntToHex(Runs.Objects[I].Get('offset', 0), 1) + ' | ' +
        IntToStr(Runs.Objects[I].Get('length', 0)) + ' |' + LineEnding;
  finally
    R.Free;
  end;
end;

initialization
  Randomize;
  Core := TMCPCore.Create;

finalization
  FreeAndNil(Core);

end.
