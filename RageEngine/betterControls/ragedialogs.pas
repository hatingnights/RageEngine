unit ragedialogs;

{ InputQuery and InputBox drawn with the program's own controls: the LCL builds
  theirs from plain ones, which stay light in dark mode. Same behaviour: modal,
  Enter accepts, Escape cancels, the field has the focus.

  Message boxes are in ragemsgbox. }

{$mode objfpc}{$H+}

interface

// installs the themed input dialog; only when the dark theme is in use
procedure RageInstallDialogs;

implementation

uses
  Classes, SysUtils, Math, Forms, Controls, StdCtrls, ExtCtrls, LCLType, InterfaceBase,
  betterControls, ragetheme;

function RageInputDialog(const InputCaption, InputPrompt: string; MaskInput: Boolean;
  var Value: string): Boolean;
var
  Form: TForm;
  Prompt: TLabel;
  Edit: TEdit;
  Bar: TPanel;
  Ok, Cancel: TButton;
  w: integer;
begin
  Form := TForm.CreateNew(nil, 0);
  try
    Form.DisableAutoSizing;
    Form.PopupMode := pmAuto;
    Form.BorderStyle := bsDialog;
    Form.Caption := InputCaption;
    Form.Position := poScreenCenter;
    w := Max(RageScale(420), Screen.Width div 5);
    w := Min(w, Screen.Width - RageScale(40));

    Prompt := TLabel.Create(Form);
    Prompt.Parent := Form;
    Prompt.ShowAccelChar := False;
    Prompt.Caption := InputPrompt;
    Prompt.Align := alTop;
    Prompt.WordWrap := True;
    Prompt.Constraints.MaxWidth := w - RageScale(32);
    Prompt.BorderSpacing.Left := RageScale(16);
    Prompt.BorderSpacing.Right := RageScale(16);
    Prompt.BorderSpacing.Top := RageScale(16);

    Edit := TEdit.Create(Form);
    Edit.Parent := Form;
    Edit.Top := Prompt.Top + Prompt.Height + 1;
    Edit.Align := alTop;
    Edit.Constraints.MinWidth := w - RageScale(32);
    Edit.BorderSpacing.Left := RageScale(16);
    Edit.BorderSpacing.Right := RageScale(16);
    Edit.BorderSpacing.Top := RageScale(8);
    Edit.Text := Value;
    if MaskInput then
    begin
      Edit.EchoMode := emPassword;
      Edit.PasswordChar := '*';
    end;
    Edit.TabOrder := 0;

    Bar := TPanel.Create(Form);
    Bar.Parent := Form;
    Bar.BevelOuter := bvNone;
    Bar.Top := Edit.Top + Edit.Height + 1;
    Bar.Align := alTop;
    Bar.Height := RageScale(56);
    Bar.TabOrder := 1;

    Cancel := TButton.Create(Form);
    Cancel.Parent := Bar;
    Cancel.Caption := 'Cancel';
    Cancel.Cancel := True;
    Cancel.ModalResult := mrCancel;
    Cancel.SetBounds(0, 0, RageScale(88), RageScale(28));
    Cancel.AnchorParallel(akRight, RageScale(16), Bar);
    Cancel.AnchorParallel(akTop, RageScale(14), Bar);
    Cancel.Anchors := [akTop, akRight];
    Ok := TButton.Create(Form);
    Ok.Parent := Bar;
    Ok.Caption := 'OK';
    Ok.Default := True;
    Ok.ModalResult := mrOk;
    Ok.SetBounds(0, 0, RageScale(88), RageScale(28));
    Ok.AnchorToNeighbour(akRight, RageScale(8), Cancel);
    Ok.AnchorParallel(akTop, 0, Cancel);
    Ok.Anchors := [akTop, akRight];

    Form.ClientWidth := w;
    Form.AutoSize := True;
    Form.EnableAutoSizing;
    Form.ActiveControl := Edit;
    Result := Form.ShowModal = mrOk;
    if Result then
      Value := Edit.Text;
  finally
    Form.Free;
  end;
end;

procedure RageInstallDialogs;
begin
  InterfaceBase.InputDialogFunction := @RageInputDialog;
end;

end.
