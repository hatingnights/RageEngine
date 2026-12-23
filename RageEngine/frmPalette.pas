unit frmPalette;

{ Command palette: type to filter, Enter to run. Commands are registered by
  the main form so the palette never depends on it. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

type
  TPaletteProc = procedure of object;

procedure RegisterPaletteCommand(const Title: string; Proc: TPaletteProc);
procedure ShowPalette;

implementation

uses
  Forms, Controls, StdCtrls, LCLType, betterControls, ragetheme;

type
  TCmd = record
    Title: string;
    Proc: TPaletteProc;
  end;

  TPaletteForm = class(TForm)
  private
    Edit: TEdit;
    List: TListBox;
    Shown: array of Integer;
    Chosen: TPaletteProc;   // run by ShowPalette once the palette is gone
    procedure Refilter(Sender: TObject);
    procedure EditKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
    procedure ListDblClick(Sender: TObject);
    procedure RunSelected;
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  Cmds: array of TCmd;

procedure RegisterPaletteCommand(const Title: string; Proc: TPaletteProc);
begin
  SetLength(Cmds, Length(Cmds) + 1);
  Cmds[High(Cmds)].Title := Title;
  Cmds[High(Cmds)].Proc := Proc;
end;

constructor TPaletteForm.Create(AOwner: TComponent);
begin
  inherited CreateNew(AOwner);
  BorderStyle := bsToolWindow;
  Caption := 'Command palette';
  Position := poMainFormCenter;
  Width := RageScale(480);
  Height := RageScale(360);
  KeyPreview := True;
  Edit := TEdit.Create(Self);
  Edit.Parent := Self;
  Edit.Align := alTop;
  Edit.BorderSpacing.Around := RageScale(8);
  Edit.TextHint := 'Type a command';
  Edit.OnChange := @Refilter;
  Edit.OnKeyDown := @EditKeyDown;
  List := TListBox.Create(Self);
  List.Parent := Self;
  List.Align := alClient;
  List.BorderSpacing.Left := RageScale(8);
  List.BorderSpacing.Right := RageScale(8);
  List.BorderSpacing.Bottom := RageScale(8);
  List.ItemHeight := RageScale(24);
  List.OnDblClick := @ListDblClick;
  Refilter(nil);
  ActiveControl := Edit;
end;

procedure TPaletteForm.Refilter(Sender: TObject);
var
  I: Integer;
  Q: string;
begin
  Q := LowerCase(Trim(Edit.Text));
  List.Items.BeginUpdate;
  try
    List.Items.Clear;
    SetLength(Shown, 0);
    for I := 0 to High(Cmds) do
      if (Q = '') or (Pos(Q, LowerCase(Cmds[I].Title)) > 0) then
      begin
        List.Items.Add(Cmds[I].Title);
        SetLength(Shown, Length(Shown) + 1);
        Shown[High(Shown)] := I;
      end;
  finally
    List.Items.EndUpdate;
  end;
  if List.Items.Count > 0 then List.ItemIndex := 0;
end;

procedure TPaletteForm.RunSelected;
begin
  if (List.ItemIndex < 0) or (List.ItemIndex > High(Shown)) then Exit;
  Chosen := Cmds[Shown[List.ItemIndex]].Proc;
  // on a modal form Close only ends the modal loop after this handler returns
  ModalResult := mrOk;
end;

procedure TPaletteForm.EditKeyDown(Sender: TObject; var Key: Word; Shift: TShiftState);
begin
  case Key of
    VK_RETURN: begin Key := 0; RunSelected; end;
    VK_ESCAPE: begin Key := 0; Close; end;
    VK_DOWN: begin Key := 0; if List.ItemIndex < List.Items.Count - 1 then List.ItemIndex := List.ItemIndex + 1; end;
    VK_UP: begin Key := 0; if List.ItemIndex > 0 then List.ItemIndex := List.ItemIndex - 1; end;
  end;
end;

procedure TPaletteForm.ListDblClick(Sender: TObject);
begin
  RunSelected;
end;

procedure ShowPalette;
var
  F: TPaletteForm;
  P: TPaletteProc;
begin
  P := nil;
  F := TPaletteForm.Create(nil);
  try
    if F.ShowModal = mrOk then P := F.Chosen;
  finally
    F.Free;
  end;
  if Assigned(P) then P();
end;

end.
