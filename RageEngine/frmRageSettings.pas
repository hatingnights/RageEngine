unit frmRageSettings;

{ RageEngine settings dialog, laid out like the client's own Settings window:
  category tree on the left, page on the right, button bar at the bottom.
  Edits are held in a pending list and only committed (validated, saved,
  applied) on OK. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

var
  OnRageSettingsApplied: TNotifyEvent = nil;

function ShowRageSettings: Boolean;

implementation

uses
  Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Dialogs, Graphics, fpjson, jsonparser,
  ragesettings, rageapply, mcpaccess, frmMCPAccess, betterControls, ragetheme;

type
  TRageSettingsForm = class(TForm)
  private
    SearchEdit: TEdit;
    Tree: TTreeView;
    Page: TScrollBox;
    Pending: TStringList;
    Cats: TStringList;
    InRebuild: Boolean;
    SwitchedOn: Boolean;      // the person confirmed an auto-approval option in this dialog
    procedure UpdateDependent;
    procedure BuildTree;
    procedure RebuildPage;
    procedure TreeChange(Sender: TObject; Node: TTreeNode);
    procedure SearchChange(Sender: TObject);
    procedure BoolClick(Sender: TObject);
    procedure IntChange(Sender: TObject);
    procedure ResetCategoryClick(Sender: TObject);
    procedure ResetAllClick(Sender: TObject);
    procedure ImportClick(Sender: TObject);
    procedure ExportClick(Sender: TObject);
    procedure OkClick(Sender: TObject);
    procedure CancelClick(Sender: TObject);
    function CurrentCategory: string;
    function SelectedKeys: TStringList;
  public
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;
  end;

constructor TRageSettingsForm.Create(AOwner: TComponent);
var
  Bar, LeftPane: TPanel;
  I: Integer;
  procedure AddBtn(const Cap: string; X, W: Integer; H: TNotifyEvent; RightAnchored: Boolean);
  var B: TButton;
  begin
    B := TButton.Create(Self);
    B.Parent := Bar;
    B.Caption := Cap;
    if RightAnchored then
    begin
      B.Anchors := [akTop, akRight];
      B.SetBounds(Bar.Width - RageScale(X), RageScale(12), RageScale(W), RageScale(28));
    end
    else
      B.SetBounds(RageScale(X), RageScale(12), RageScale(W), RageScale(28));
    B.OnClick := H;
    B.Primary := Cap = 'OK';
  end;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine settings';
  Position := poMainFormCenter;
  BorderIcons := [biSystemMenu];
  Width := RageScale(820);
  Height := RageScale(560);
  Constraints.MinWidth := RageScale(640);
  Constraints.MinHeight := RageScale(380);
  Pending := TStringList.Create;
  for I := 0 to AppSettings.Count - 1 do
    Pending.Values[AppSettings.DefAt(I).Key] := AppSettings.GetStr(AppSettings.DefAt(I).Key);
  Cats := AppSettings.Categories;

  Bar := TPanel.Create(Self);
  Bar.Parent := Self;
  Bar.Align := alBottom;
  Bar.Height := RageScale(52);
  Bar.BevelOuter := bvNone;
  AddBtn('Reset category', 12, 112, @ResetCategoryClick, False);
  AddBtn('Reset all', 132, 84, @ResetAllClick, False);
  AddBtn('Import...', 224, 84, @ImportClick, False);
  AddBtn('Export...', 316, 84, @ExportClick, False);
  AddBtn('Cancel', 96, 84, @CancelClick, True);
  AddBtn('OK', 188, 84, @OkClick, True);

  LeftPane := TPanel.Create(Self);
  LeftPane.Parent := Self;
  LeftPane.Align := alLeft;
  LeftPane.Width := RageScale(180);
  LeftPane.BorderSpacing.Left := RageScale(12);
  LeftPane.BorderSpacing.Top := RageScale(12);
  LeftPane.BevelOuter := bvNone;
  SearchEdit := TEdit.Create(Self);
  SearchEdit.Parent := LeftPane;
  SearchEdit.Align := alTop;
  SearchEdit.BorderSpacing.Bottom := RageScale(8);
  SearchEdit.TextHint := 'Search settings';
  SearchEdit.OnChange := @SearchChange;
  Tree := TTreeView.Create(Self);
  Tree.Parent := LeftPane;
  Tree.Align := alClient;
  Tree.ReadOnly := True;
  Tree.ShowRoot := False;
  Tree.HideSelection := False;
  Tree.ScrollBars := ssAutoVertical;   // arrows only when there is something to scroll
  Tree.RowSelect := True;
  Tree.DefaultItemHeight := RageScale(24);
  Page := TScrollBox.Create(Self);
  Page.Parent := Self;
  Page.Align := alClient;
  Page.BorderSpacing.Left := RageScale(8);
  Page.BorderSpacing.Top := RageScale(8);
  Page.BorderStyle := bsNone;
  BuildTree;
  Tree.OnChange := @TreeChange;
  Tree.Items[0].Selected := True;
  RebuildPage;
end;

destructor TRageSettingsForm.Destroy;
begin
  Pending.Free;
  Cats.Free;
  inherited Destroy;
end;

procedure TRageSettingsForm.BuildTree;
var
  I: Integer;
begin
  Tree.Items.Clear;
  for I := 0 to Cats.Count - 1 do Tree.Items.Add(nil, Cats[I]);
end;

function TRageSettingsForm.CurrentCategory: string;
begin
  if (Tree.Selected <> nil) then Result := Tree.Selected.Text else Result := '';
end;

function TRageSettingsForm.SelectedKeys: TStringList;
var
  I: Integer;
  Hits: TStringList;
  D: TSettingDef;
begin
  Result := TStringList.Create;
  if Trim(SearchEdit.Text) <> '' then
  begin
    Hits := AppSettings.Search(SearchEdit.Text);
    try
      Result.Assign(Hits);
    finally
      Hits.Free;
    end;
  end
  else
    for I := 0 to AppSettings.Count - 1 do
    begin
      D := AppSettings.DefAt(I);
      if D.Category = CurrentCategory then Result.Add(D.Key);
    end;
end;

procedure TRageSettingsForm.RebuildPage;
var
  Keys: TStringList;
  I, Y, X: Integer;
  D: TSettingDef;
  Cb: TCheckBox;
  Lb, HintLbl: TLabel;
  Ed: TEdit;
  Err: string;
begin
  InRebuild := True;
  try
    while Page.ControlCount > 0 do Page.Controls[0].Free;
    Keys := SelectedKeys;
    try
      Y := RageScale(12);
      if Keys.Count = 0 then
      begin
        Lb := TLabel.Create(Self);
        Lb.Parent := Page;
        Lb.Font.Color := rtTextMuted;
        Lb.SetBounds(RageScale(16), Y, RageScale(400), RageScale(20));
        Lb.Caption := 'No settings match.';
      end;
      for I := 0 to Keys.Count - 1 do
      begin
        AppSettings.Find(Keys[I], D);
        // an option that depends on the one above it sits under it
        if D.Key = 'mcp.auto_approve_script' then X := 20 else X := 0;
        if D.Kind = skBool then
        begin
          Cb := TCheckBox.Create(Self);
          Cb.Parent := Page;
          Cb.SetBounds(RageScale(16 + X), Y, RageScale(520), RageScale(22));
          Cb.Caption := D.Title;
          Cb.Hint := D.Key;
          Cb.Checked := Pending.Values[D.Key] = 'true';
          if D.Key = 'mcp.auto_approve_script' then Cb.Enabled := Pending.Values['mcp.auto_approve'] = 'true';
          Cb.OnClick := @BoolClick;
          Inc(Y, RageScale(24));
        end
        else
        begin
          Lb := TLabel.Create(Self);
          Lb.Parent := Page;
          Lb.SetBounds(RageScale(16), Y + RageScale(4), RageScale(300), RageScale(20));
          Lb.Caption := D.Title + Format('  [%d - %d]', [D.MinV, D.MaxV]);
          Ed := TEdit.Create(Self);
          Ed.Parent := Page;
          Ed.SetBounds(RageScale(330), Y, RageScale(100), RageScale(24));
          Ed.Hint := D.Key;
          Ed.Text := Pending.Values[D.Key];
          if not AppSettings.Validate(D.Key, Ed.Text, Err) then Ed.Font.Color := rtDanger;
          Ed.OnChange := @IntChange;
          Inc(Y, RageScale(28));
        end;
        HintLbl := TLabel.Create(Self);
        HintLbl.Parent := Page;
        HintLbl.SetBounds(RageScale(35 + X), Y, RageScale(560), RageScale(18));
        HintLbl.Caption := D.Hint;
        if D.NeedsRestart then HintLbl.Caption := HintLbl.Caption + ' (takes effect on restart of the server)';
        HintLbl.Font.Color := rtTextMuted;
        Inc(Y, RageScale(34));
      end;
    finally
      Keys.Free;
    end;
  finally
    InRebuild := False;
  end;
end;

procedure TRageSettingsForm.TreeChange(Sender: TObject; Node: TTreeNode);
begin
  if Trim(SearchEdit.Text) = '' then RebuildPage;
end;

procedure TRageSettingsForm.SearchChange(Sender: TObject);
begin
  RebuildPage;
end;

procedure TRageSettingsForm.BoolClick(Sender: TObject);
var
  Box: TCheckBox;
  Key: string;
begin
  if InRebuild then Exit;
  Box := TCheckBox(Sender);
  Key := Box.Hint;
  // letting AI clients in without asking takes a second, informed yes
  if Box.Checked and IsGuardedSetting(Key) and (Pending.Values[Key] <> 'true') then
  begin
    if not ConfirmAutoApproval(Key = 'mcp.auto_approve_script') then
    begin
      InRebuild := True;
      Box.Checked := False;
      InRebuild := False;
      Exit;
    end;
    SwitchedOn := True;
  end;
  if Box.Checked then Pending.Values[Key] := 'true' else Pending.Values[Key] := 'false';
  if Key = 'mcp.auto_approve' then UpdateDependent;
end;

{ The script option follows the one above it. The boxes are kept: this runs inside a click. }
procedure TRageSettingsForm.UpdateDependent;
var
  I: Integer;
  Box: TCheckBox;
begin
  NormalizeGuarded(Pending);
  for I := 0 to Page.ControlCount - 1 do
    if (Page.Controls[I] is TCheckBox) and (Page.Controls[I].Hint = 'mcp.auto_approve_script') then
    begin
      Box := TCheckBox(Page.Controls[I]);
      InRebuild := True;
      Box.Checked := Pending.Values['mcp.auto_approve_script'] = 'true';
      Box.Enabled := Pending.Values['mcp.auto_approve'] = 'true';
      InRebuild := False;
    end;
end;

procedure TRageSettingsForm.IntChange(Sender: TObject);
var
  Err: string;
begin
  if InRebuild then Exit;
  Pending.Values[TEdit(Sender).Hint] := Trim(TEdit(Sender).Text);
  if AppSettings.Validate(TEdit(Sender).Hint, Trim(TEdit(Sender).Text), Err) then
    TEdit(Sender).Font.Color := clDefault
  else
    TEdit(Sender).Font.Color := rtDanger;
end;

procedure TRageSettingsForm.ResetCategoryClick(Sender: TObject);
var
  Keys: TStringList;
  I: Integer;
  D: TSettingDef;
begin
  Keys := SelectedKeys;
  try
    for I := 0 to Keys.Count - 1 do
      if AppSettings.Find(Keys[I], D) then Pending.Values[D.Key] := D.Default;
  finally
    Keys.Free;
  end;
  RebuildPage;
end;

procedure TRageSettingsForm.ResetAllClick(Sender: TObject);
var
  I: Integer;
begin
  if MessageDlg('Reset every setting to its default?', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then Exit;
  for I := 0 to AppSettings.Count - 1 do
    Pending.Values[AppSettings.DefAt(I).Key] := AppSettings.DefAt(I).Default;
  RebuildPage;
end;

procedure TRageSettingsForm.ImportClick(Sender: TObject);
var
  D: TOpenDialog;
  Tmp: TRageSettings;
  Err, Note: string;
  R: TLoadReport;
begin
  D := TOpenDialog.Create(Self);
  Tmp := TRageSettings.Create('');
  try
    D.Filter := 'RageEngine settings|*.json';
    if not D.Execute then Exit;
    if not Tmp.LoadFromFile(D.FileName, Err) then
    begin
      ShowMessage('Import failed: ' + Err);
      Exit;
    end;
    R := Tmp.LastReport;
    Note := '';
    if MergeImported(Tmp, Pending) > 0 then
      Note := LineEnding + 'Auto-approval of AI requests is never switched on by a file: tick it yourself if you want it.';
    RebuildPage;
    ShowMessage(Format('Imported %d setting(s). Invalid values replaced by defaults: %d. Unknown keys ignored: %d.%s',
      [R.Applied, R.Rejected, R.Unknown, Note + LineEnding + 'Press OK to apply.']));
  finally
    Tmp.Free;
    D.Free;
  end;
end;

procedure TRageSettingsForm.ExportClick(Sender: TObject);
var
  D: TSaveDialog;
  Tmp: TRageSettings;
  Err: string;
  I: Integer;
begin
  D := TSaveDialog.Create(Self);
  Tmp := TRageSettings.Create('');
  try
    D.Filter := 'RageEngine settings|*.json';
    D.DefaultExt := 'json';
    D.Options := D.Options + [ofOverwritePrompt];
    if not D.Execute then Exit;
    for I := 0 to Tmp.Count - 1 do
      Tmp.SetValue(Tmp.DefAt(I).Key, Pending.Values[Tmp.DefAt(I).Key], Err); // invalid pending values stay at default
    if not Tmp.SaveToFile(D.FileName, Err) then ShowMessage('Export failed: ' + Err);
  finally
    Tmp.Free;
    D.Free;
  end;
end;

procedure TRageSettingsForm.OkClick(Sender: TObject);
var
  I: Integer;
  K, Err: string;
begin
  for I := 0 to AppSettings.Count - 1 do
  begin
    K := AppSettings.DefAt(I).Key;
    if not AppSettings.Validate(K, Pending.Values[K], Err) then
    begin
      ShowMessage(AppSettings.DefAt(I).Title + ': ' + Err);
      Exit;
    end;
  end;
  NormalizeGuarded(Pending);
  for I := 0 to AppSettings.Count - 1 do
  begin
    K := AppSettings.DefAt(I).Key;
    AppSettings.SetValue(K, Pending.Values[K], Err);
  end;
  if not AppSettings.Save(Err) then
  begin
    ShowMessage('Settings applied but could not be saved: ' + Err);
  end;
  ApplyRageSettings;
  // ticking it again after a revoke is switching it on again
  if SwitchedOn then Access.ResumeAutoApproval;
  if Assigned(OnRageSettingsApplied) then OnRageSettingsApplied(Self);
  ModalResult := mrOk;
end;

procedure TRageSettingsForm.CancelClick(Sender: TObject);
begin
  ModalResult := mrCancel;
end;

function ShowRageSettings: Boolean;
var
  F: TRageSettingsForm;
begin
  F := TRageSettingsForm.Create(nil);
  try
    Result := F.ShowModal = mrOk;
  finally
    F.Free;
  end;
end;

end.
