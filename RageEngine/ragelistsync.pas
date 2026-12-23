unit ragelistsync;

{ Refreshes a report list in place: clearing and refilling it on every tick lost the
  selection and the scroll position. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, ComCtrls, fpjson;

type
  TListRow = record
    Key: PtrInt;               // identifies the entry across refreshes; never 0
    Cells: array of string;    // caption, then the sub items
  end;
  TListRows = array of TListRow;

function ListRow(Key: PtrInt; const Cells: array of string): TListRow;
procedure UpdateList(List: TCustomListView; const Rows: TListRows);

implementation

type
  TListAccess = class(TCustomListView);

function ListRow(Key: PtrInt; const Cells: array of string): TListRow;
var
  I: Integer;
begin
  Result.Key := Key;
  SetLength(Result.Cells, Length(Cells));
  for I := 0 to High(Cells) do Result.Cells[I] := Cells[I];
end;

procedure UpdateList(List: TCustomListView; const Rows: TListRows);
var
  L: TListAccess;
  I, J: Integer;
  Keep: PtrInt;
  It, Sel: TListItem;
begin
  L := TListAccess(List);
  Keep := 0;
  if L.Selected <> nil then Keep := PtrInt(L.Selected.Data);
  L.Items.BeginUpdate;
  try
    while L.Items.Count > Length(Rows) do L.Items.Delete(L.Items.Count - 1);
    while L.Items.Count < Length(Rows) do L.Items.Add;
    Sel := nil;
    for I := 0 to High(Rows) do
    begin
      It := L.Items[I];
      It.Data := Pointer(Rows[I].Key);
      It.Caption := Rows[I].Cells[0];
      while It.SubItems.Count < High(Rows[I].Cells) do It.SubItems.Add('');
      for J := 1 to High(Rows[I].Cells) do
        if It.SubItems[J - 1] <> Rows[I].Cells[J] then It.SubItems[J - 1] := Rows[I].Cells[J];
      if (Keep <> 0) and (Rows[I].Key = Keep) then Sel := It;
    end;
    if L.Selected <> Sel then L.Selected := Sel;
    if Sel <> nil then L.ItemFocused := Sel;
  finally
    L.Items.EndUpdate;
  end;
end;

end.
