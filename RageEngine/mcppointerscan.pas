unit mcppointerscan;

{ Finds static pointer paths to an address: a path starts inside a module, so it can survive a
  restart of the program. Reverse search over an index of all pointers in writable and image
  memory. Its own thread and process handle, Windows API only, testable standalone. This is not the
  GUI's pointer scanner and does not read or write its files. }

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils;

const
  PS_MAX_PAIRS = 16 * 1000 * 1000;   // pointers kept in the index (16 bytes each)
  PS_MAX_FRONTIER = 200000;          // addresses followed per level
  PS_MAX_BYTES = QWord(8) * 1024 * 1024 * 1024;

type
  TPSModule = record
    Name: string;
    Base, Size: QWord;
  end;
  TPSModules = array of TPSModule;

  { [[[Module+Offset]+Offsets[0]]+Offsets[1]]... }
  TPointerPath = record
    Module: string;
    Offset: QWord;
    Offsets: array of Int64;
  end;
  TPointerPaths = array of TPointerPath;

  TPointerScanner = class(TThread)
  private
    FProcess: THandle;
    FPointerSize: Integer;
    FTarget: QWord;
    FMaxDepth, FMaxOffset, FMaxResults: Integer;
    FModules: TPSModules;
    FStaticModule: string;
  protected
    procedure Execute; override;
  public
    Paths: TPointerPaths;
    Progress: Double;          // 0..1
    Truncated: Boolean;
    ErrorText: string;
    PointerCount: Int64;
    { Takes ownership of Process (closed on destroy). }
    constructor Create(Process: THandle; PointerSize: Integer; Target: QWord;
      MaxDepth, MaxOffset, MaxResults: Integer; const Modules: TPSModules; const StaticModule: string);
    destructor Destroy; override;
  end;

{ Walks a path in the process now. }
function FollowPath(Process: THandle; PointerSize: Integer; const Modules: TPSModules;
  const Path: TPointerPath; out Address: QWord): Boolean;
{ The path as a Cheat Engine address expression. }
function PathExpression(const Path: TPointerPath): string;

implementation

type
  TPair = record
    Value, At: QWord;
  end;

constructor TPointerScanner.Create(Process: THandle; PointerSize: Integer; Target: QWord;
  MaxDepth, MaxOffset, MaxResults: Integer; const Modules: TPSModules; const StaticModule: string);
begin
  inherited Create(True);
  FreeOnTerminate := False;
  FProcess := Process;
  FPointerSize := PointerSize;
  FTarget := Target;
  FMaxDepth := MaxDepth;
  FMaxOffset := MaxOffset;
  FMaxResults := MaxResults;
  FModules := Copy(Modules, 0, Length(Modules));
  FStaticModule := StaticModule;
end;

destructor TPointerScanner.Destroy;
begin
  Terminate;
  if not Suspended then WaitFor;
  if FProcess <> 0 then CloseHandle(FProcess);
  inherited Destroy;
end;

function ModuleAt(const Modules: TPSModules; A: QWord): Integer;
var
  I: Integer;
begin
  for I := 0 to High(Modules) do
    if (A >= Modules[I].Base) and (A < Modules[I].Base + Modules[I].Size) then Exit(I);
  Result := -1;
end;

procedure SortPairs(var A: array of TPair; L, R: Int64);
var
  I, J: Int64;
  Pivot: QWord;
  T: TPair;
begin
  while L < R do
  begin
    I := L;
    J := R;
    Pivot := A[L + (R - L) div 2].Value;
    repeat
      while A[I].Value < Pivot do Inc(I);
      while A[J].Value > Pivot do Dec(J);
      if I <= J then
      begin
        T := A[I]; A[I] := A[J]; A[J] := T;
        Inc(I);
        Dec(J);
      end;
    until I > J;
    // recurse on the smaller side
    if J - L < R - I then
    begin
      if L < J then SortPairs(A, L, J);
      L := I;
    end
    else
    begin
      if I < R then SortPairs(A, I, R);
      R := J;
    end;
  end;
end;

procedure TPointerScanner.Execute;
type
  TRegion = record
    Base, Size: QWord;
    Source: Boolean;     // pointers are looked for here
  end;
  TNode = record
    Address: QWord;
    Parent: Integer;     // -1: the target
    Offset: Int64;       // added to the pointer at Address to reach the parent
  end;
var
  Regions: array of TRegion;
  RegionCount: Integer;
  Pairs: array of TPair;
  PairCount: Int64;
  Nodes: array of TNode;
  NodeCount: Integer;
  Visited: array of QWord;     // open addressing set of addresses, 0 = empty
  VisitedCount: Integer;

  function Slot(const Table: array of QWord; A: QWord): Integer;
  begin
    Result := Integer(((A shr 2) * QWord($9E3779B97F4A7C15)) shr 40) and High(Table);
    while (Table[Result] <> 0) and (Table[Result] <> A) do Result := (Result + 1) and High(Table);
  end;

  { True when A was already in the set; adds it otherwise. }
  function Seen(A: QWord): Boolean;
  var
    Old: array of QWord;
    I, S: Integer;
  begin
    S := Slot(Visited, A);
    if Visited[S] = A then Exit(True);
    Visited[S] := A;
    Inc(VisitedCount);
    if VisitedCount * 2 > Length(Visited) then
    begin
      Old := Visited;
      Visited := nil;
      SetLength(Visited, Length(Old) * 2);
      for I := 0 to High(Old) do
        if Old[I] <> 0 then Visited[Slot(Visited, Old[I])] := Old[I];
    end;
    Result := False;
  end;

  { binary search for the first pair with Value >= V }
  function First(V: QWord): Int64;
  var
    L, H, M: Int64;
  begin
    L := 0;
    H := PairCount;
    while L < H do
    begin
      M := (L + H) div 2;
      if Pairs[M].Value < V then L := M + 1 else H := M;
    end;
    Result := L;
  end;

  function Readable(V: QWord): Boolean;
  var
    L, H, M: Integer;
  begin
    L := 0;
    H := RegionCount - 1;
    while L <= H do
    begin
      M := (L + H) div 2;
      if V < Regions[M].Base then H := M - 1
      else if V >= Regions[M].Base + Regions[M].Size then L := M + 1
      else Exit(True);
    end;
    Result := False;
  end;

  procedure ListRegions;
  var
    Info: TMemoryBasicInformation;
    A: QWord;
    P: DWORD;
  begin
    A := $10000;
    RegionCount := 0;
    while (not Terminated) and (VirtualQueryEx(FProcess, Pointer(PtrUInt(A)), Info, SizeOf(Info)) = SizeOf(Info)) do
    begin
      P := Info.Protect and $FF;
      if (Info.State = MEM_COMMIT) and (Info.Protect and PAGE_GUARD = 0) and (P <> PAGE_NOACCESS) and (P <> PAGE_EXECUTE) then
      begin
        if RegionCount >= Length(Regions) then SetLength(Regions, RegionCount * 2 + 256);
        Regions[RegionCount].Base := PtrUInt(Info.BaseAddress);
        Regions[RegionCount].Size := Info.RegionSize;
        Regions[RegionCount].Source := (P = PAGE_READWRITE) or (P = PAGE_WRITECOPY) or (P = PAGE_EXECUTE_READWRITE)
          or (P = PAGE_EXECUTE_WRITECOPY) or (Info._Type = MEM_IMAGE);
        Inc(RegionCount);
      end;
      if PtrUInt(Info.BaseAddress) + Info.RegionSize <= A then Break;
      A := PtrUInt(Info.BaseAddress) + Info.RegionSize;
      if (FPointerSize = 4) and (A > $FFFFFFFF) then Break;
    end;
  end;

  procedure Index_;
  const
    CHUNK = 1024 * 1024;
  var
    R, K, Count: Integer;
    Offset, Total, Done, Part: QWord;
    Got: PtrUInt;
    Buffer: array of Byte;
    V: QWord;
  begin
    Total := 0;
    for R := 0 to RegionCount - 1 do
      if Regions[R].Source then Inc(Total, Regions[R].Size);
    Done := 0;
    SetLength(Buffer, CHUNK);
    PairCount := 0;
    for R := 0 to RegionCount - 1 do
    begin
      if not Regions[R].Source then Continue;
      Offset := 0;
      while Offset < Regions[R].Size do
      begin
        if Terminated then Exit;
        Part := Regions[R].Size - Offset;
        if Part > CHUNK then Part := CHUNK;
        Got := 0;
        if ReadProcessMemory(FProcess, Pointer(PtrUInt(Regions[R].Base + Offset)), @Buffer[0], Part, Got) or (Got > 0) then
        begin
          Count := Got div FPointerSize;
          for K := 0 to Count - 1 do
          begin
            V := 0;
            Move(Buffer[K * FPointerSize], V, FPointerSize);
            if (V >= $10000) and Readable(V) then
            begin
              if PairCount >= PS_MAX_PAIRS then
              begin
                Truncated := True;
                Exit;
              end;
              if PairCount >= Length(Pairs) then SetLength(Pairs, PairCount * 2 + 65536);
              Pairs[PairCount].Value := V;
              Pairs[PairCount].At := Regions[R].Base + Offset + QWord(K) * FPointerSize;
              Inc(PairCount);
            end;
          end;
        end;
        Inc(Offset, Part);
        Inc(Done, Part);
        if Total > 0 then Progress := 0.6 * Done / Total;
        if Done > PS_MAX_BYTES then
        begin
          Truncated := True;
          Exit;
        end;
      end;
    end;
  end;

  procedure Found(Node: Integer; Module: Integer; At: QWord);
  var
    P: TPointerPath;
    N, Count: Integer;
  begin
    P.Module := FModules[Module].Name;
    P.Offset := At - FModules[Module].Base;
    Count := 0;
    N := Node;
    while N >= 0 do
    begin
      Inc(Count);
      N := Nodes[N].Parent;
    end;
    SetLength(P.Offsets, Count);
    N := Node;
    Count := 0;
    while N >= 0 do
    begin
      P.Offsets[Count] := Nodes[N].Offset;
      Inc(Count);
      N := Nodes[N].Parent;
    end;
    SetLength(Paths, Length(Paths) + 1);
    Paths[High(Paths)] := P;
  end;

  procedure Search;
  var
    Depth, FrontStart, FrontEnd, I, Module: Integer;
    J: Int64;
    Target, Low_: QWord;
    Parent: Integer;
  begin
    NodeCount := 0;
    FrontStart := 0;
    FrontEnd := 0;    // level 0 is the target itself
    for Depth := 1 to FMaxDepth do
    begin
      if Terminated then Exit;
      I := FrontStart;
      repeat
        if Depth = 1 then
        begin
          Target := FTarget;
          Parent := -1;
        end
        else
        begin
          if I >= FrontEnd then Break;
          Target := Nodes[I].Address;
          Parent := I;
        end;
        if Target >= QWord(FMaxOffset) then Low_ := Target - QWord(FMaxOffset) else Low_ := 0;
        J := First(Low_);
        while (J < PairCount) and (Pairs[J].Value <= Target) do
        begin
          if Terminated then Exit;
          if not Seen(Pairs[J].At) then
          begin
            if NodeCount >= Length(Nodes) then SetLength(Nodes, NodeCount * 2 + 4096);
            Nodes[NodeCount].Address := Pairs[J].At;
            Nodes[NodeCount].Parent := Parent;
            Nodes[NodeCount].Offset := Int64(Target - Pairs[J].Value);
            Module := ModuleAt(FModules, Pairs[J].At);
            if Module >= 0 then
            begin
              // a static pointer ends the path: nothing to search above it
              if (FStaticModule = '') or SameText(FModules[Module].Name, FStaticModule) then
              begin
                Found(NodeCount, Module, Pairs[J].At);
                if Length(Paths) >= FMaxResults then
                begin
                  Truncated := True;
                  Exit;
                end;
              end;
              Nodes[NodeCount].Address := 0;
            end;
            Inc(NodeCount);
            if NodeCount - FrontEnd >= PS_MAX_FRONTIER then
            begin
              Truncated := True;
              Break;
            end;
          end;
          Inc(J);
        end;
        Inc(I);
      until (Depth = 1) or (NodeCount - FrontEnd >= PS_MAX_FRONTIER);
      // the nodes found at this level are the next frontier; static ones are not followed
      FrontStart := FrontEnd;
      FrontEnd := NodeCount;
      I := FrontStart;
      while I < FrontEnd do
      begin
        if Nodes[I].Address = 0 then Nodes[I].Address := High(QWord);   // no pointer points there
        Inc(I);
      end;
      Progress := 0.7 + 0.3 * Depth / FMaxDepth;
      if FrontEnd = FrontStart then Break;
    end;
  end;

begin
  SetLength(Visited, 65536);
  VisitedCount := 0;
  try
    try
      ListRegions;
      Index_;
      if Terminated then Exit;
      PointerCount := PairCount;
      if PairCount > 1 then SortPairs(Pairs, 0, PairCount - 1);
      Progress := 0.7;
      Search;
    except
      on E: Exception do ErrorText := E.Message;
    end;
  finally
    Progress := 1;
  end;
end;

function FollowPath(Process: THandle; PointerSize: Integer; const Modules: TPSModules;
  const Path: TPointerPath; out Address: QWord): Boolean;
var
  I: Integer;
  V: QWord;
  Got: PtrUInt;
begin
  Address := 0;
  Result := False;
  I := 0;
  while (I <= High(Modules)) and not SameText(Modules[I].Name, Path.Module) do Inc(I);
  if I > High(Modules) then Exit;
  Address := Modules[I].Base + Path.Offset;
  for I := 0 to High(Path.Offsets) do
  begin
    V := 0;
    Got := 0;
    if not ReadProcessMemory(Process, Pointer(PtrUInt(Address)), @V, PointerSize, Got) or (Got <> PtrUInt(PointerSize)) then Exit;
    if V = 0 then Exit;
    Address := V + QWord(Path.Offsets[I]);
  end;
  Result := True;
end;

function PathExpression(const Path: TPointerPath): string;
var
  I: Integer;
  Name: string;
begin
  Name := Path.Module;
  if (Pos(' ', Name) > 0) or (Pos('+', Name) > 0) or (Pos('-', Name) > 0) then Name := '"' + Name + '"';
  Result := Name + '+' + IntToHex(Path.Offset, 1);
  for I := 0 to High(Path.Offsets) do
    if Path.Offsets[I] >= 0 then Result := '[' + Result + ']+' + IntToHex(Path.Offsets[I], 1)
    else Result := '[' + Result + ']-' + IntToHex(-Path.Offsets[I], 1);
end;

end.
