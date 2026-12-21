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
  ragesettings, rageapply, betterControls;

type
  TRageSettingsForm = class(TForm)
  private
    SearchEdit: TEdit;
    Tree: TTreeView;
    Page: TScrollBox;
    Pending: TStringList;
    Cats: TStringList;
    InRebuild: Boolean;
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
      B.SetBounds(Bar.Width - X, 6, W, 25);
    end
    else
      B.SetBounds(X, 6, W, 25);
    B.OnClick := H;
  end;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine settings';
  Position := poMainFormCenter;
  BorderIcons := [biSystemMenu];
  Width := 820;
  Height := 560;
  Constraints.MinWidth := 640;
  Constraints.MinHeight := 380;
  Pending := TStringList.Create;
  for I := 0 to AppSettings.Count - 1 do
    Pending.Values[AppSettings.DefAt(I).Key] := AppSettings.GetStr(AppSettings.DefAt(I).Key);
  Cats := AppSettings.Categories;

  Bar := TPanel.Create(Self);
  Bar.Parent := Self;
  Bar.Align := alBottom;
  Bar.Height := 37;
  Bar.BevelOuter := bvNone;
  AddBtn('Reset category', 8, 110, @ResetCategoryClick, False);
  AddBtn('Reset all', 126, 80, @ResetAllClick, False);
  AddBtn('Import...', 214, 80, @ImportClick, False);
  AddBtn('Export...', 302, 80, @ExportClick, False);
  AddBtn('Cancel', 91, 80, @CancelClick, True);
  AddBtn('OK', 177, 80, @OkClick, True);

  LeftPane := TPanel.Create(Self);
  LeftPane.Parent := Self;
  LeftPane.Align := alLeft;
  LeftPane.Width := 170;
  LeftPane.BevelOuter := bvNone;
  SearchEdit := TEdit.Create(Self);
  SearchEdit.Parent := LeftPane;
  SearchEdit.Align := alTop;
  SearchEdit.TextHint := 'Search settings';
  SearchEdit.OnChange := @SearchChange;
  Tree := TTreeView.Create(Self);
  Tree.Parent := LeftPane;
  Tree.Align := alClient;
  Tree.ReadOnly := True;
  Tree.ShowRoot := False;
  Tree.HideSelection := False;
  Tree.ScrollBars := ssVertical;
  Page := TScrollBox.Create(Self);
  Page.Parent := Self;
  Page.Align := alClient;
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
  I, Y: Integer;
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
      Y := 14;
      if Keys.Count = 0 then
      begin
        Lb := TLabel.Create(Self);
        Lb.Parent := Page;
        Lb.SetBounds(16, Y, 400, 20);
        Lb.Caption := 'No settings match.';
      end;
      for I := 0 to Keys.Count - 1 do
      begin
        AppSettings.Find(Keys[I], D);
        if D.Kind = skBool then
        begin
          Cb := TCheckBox.Create(Self);
          Cb.Parent := Page;
          Cb.SetBounds(16, Y, 520, 22);
          Cb.Caption := D.Title;
          Cb.Hint := D.Key;
          Cb.Checked := Pending.Values[D.Key] = 'true';
          Cb.OnClick := @BoolClick;
          Inc(Y, 24);
        end
        else
        begin
          Lb := TLabel.Create(Self);
          Lb.Parent := Page;
          Lb.SetBounds(16, Y + 4, 300, 20);
          Lb.Caption := D.Title + Format('  [%d - %d]', [D.MinV, D.MaxV]);
          Ed := TEdit.Create(Self);
          Ed.Parent := Page;
          Ed.SetBounds(330, Y, 100, 24);
          Ed.Hint := D.Key;
          Ed.Text := Pending.Values[D.Key];
          if not AppSettings.Validate(D.Key, Ed.Text, Err) then Ed.Font.Color := clRed;
          Ed.OnChange := @IntChange;
          Inc(Y, 28);
        end;
        HintLbl := TLabel.Create(Self);
        HintLbl.Parent := Page;
        HintLbl.SetBounds(34, Y, 560, 18);
        HintLbl.Caption := D.Hint;
        if D.NeedsRestart then HintLbl.Caption := HintLbl.Caption + ' (takes effect on restart of the server)';
        HintLbl.Font.Color := $00AF9C96;
        Inc(Y, 34);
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
begin
  if InRebuild then Exit;
  if TCheckBox(Sender).Checked then Pending.Values[TCheckBox(Sender).Hint] := 'true'
  else Pending.Values[TCheckBox(Sender).Hint] := 'false';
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
    TEdit(Sender).Font.Color := clRed;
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
  Err: string;
  I: Integer;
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
    for I := 0 to Tmp.Count - 1 do
      Pending.Values[Tmp.DefAt(I).Key] := Tmp.GetStr(Tmp.DefAt(I).Key);
    RebuildPage;
    ShowMessage(Format('Imported %d setting(s). Invalid values replaced by defaults: %d. Unknown keys ignored: %d.%s',
      [R.Applied, R.Rejected, R.Unknown, LineEnding + 'Press OK to apply.']));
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
