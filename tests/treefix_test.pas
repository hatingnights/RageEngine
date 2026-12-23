program treefix_test;
{ Several threads, each with its own AVL tree, adding and removing at the same time, as the symbol
  loader and the rest of RageEngine do. FCL trees (LazUtils' TAvgLvlTree is one) share one node
  manager with an unguarded free list: without ragetreefix this corrupts them. Build with -dNOFIX to
  see that. }
{$mode objfpc}{$H+}
uses
  {$IFNDEF NOFIX}ragetreefix,{$ENDIF} Classes, SysUtils, AVL_Tree;

type
  TWorker = class(TThread)
    Seed: Integer;
    Error: string;
    procedure Execute; override;
  end;

function ByValue(Data1, Data2: Pointer): Integer;
begin
  if PtrUInt(Data1) < PtrUInt(Data2) then Result := -1
  else if PtrUInt(Data1) > PtrUInt(Data2) then Result := 1
  else Result := 0;
end;

procedure TWorker.Execute;
var
  Tree: TAVLTree;
  I, Round_: Integer;
  X: PtrUInt;
begin
  try
    for Round_ := 1 to 60 do
    begin
      Tree := TAVLTree.Create(@ByValue);
      try
        X := Seed;
        for I := 1 to 4000 do
        begin
          X := (X * 1103515245 + 12345) and $FFFFFF;
          Tree.Add(Pointer(X + 1));
        end;
        X := Seed;
        for I := 1 to 2000 do
        begin
          X := (X * 1103515245 + 12345) and $FFFFFF;
          Tree.Remove(Pointer(X + 1));
        end;
        Tree.ConsistencyCheck;
        if Tree.Count <> 2000 then raise Exception.Create('count ' + IntToStr(Tree.Count));
      finally
        Tree.Free;
      end;
    end;
  except
    on E: Exception do Error := E.ClassName + ': ' + E.Message;
  end;
end;

var
  Workers: array[0..5] of TWorker;
  I: Integer;
  Failed: Boolean = False;
begin
  for I := 0 to High(Workers) do
  begin
    Workers[I] := TWorker.Create(True);
    Workers[I].Seed := I * 7919 + 1;
  end;
  for I := 0 to High(Workers) do Workers[I].Start;
  for I := 0 to High(Workers) do
  begin
    Workers[I].WaitFor;
    if Workers[I].Error <> '' then
    begin
      WriteLn('FAIL thread ', I, ': ', Workers[I].Error);
      Failed := True;
    end;
    Workers[I].Free;
  end;
  if Failed then Halt(1);
  WriteLn('ok   six threads with their own trees');
  WriteLn('ALL PASS');
end.
