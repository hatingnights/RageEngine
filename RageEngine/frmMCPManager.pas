unit frmMCPManager;

{ RageEngine MCP Manager: server control, permissions, activity monitor and
  the AI workspace (bookmarks, snapshots). Built in code so it needs no .lfm. }

{$mode objfpc}{$H+}

interface

procedure ShowMCPManager;

implementation

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Dialogs,
  Clipbrd, Graphics, fpjson, jsonparser, fphttpclient,
  mcpserver, mcpcore, frmStaticPE, ragesettings, betterControls;

type
  TMCPManagerForm = class(TForm)
  private
    Tree: TTreeView;
    BottomBar: TPanel;
    Panels: array[0..2] of TPanel;
    FPage: Integer;
    StatusLabel, ResultLabel: TLabel;
    PortEdit: TEdit;
    AnalyzeCheck, WriteCheck: TCheckBox;
    ActivityList, BookmarkList, SnapshotList: TListView;
    FilterEdit: TEdit;
    Refresher: TTimer;
    procedure ShowPage(Index: Integer);
    procedure TreeChange(Sender: TObject; Node: TTreeNode);
    procedure CloseClick(Sender: TObject);
    procedure BuildServerTab(Tab: TPanel);
    procedure BuildActivityTab(Tab: TPanel);
    procedure BuildWorkspaceTab(Tab: TPanel);
    function AddButton(Host: TWinControl; const ACaption: string; X, Y, W: Integer;
      Handler: TNotifyEvent): TButton;
    function AddList(Host: TWinControl; const Cols: array of string;
      const Widths: array of Integer): TListView;
    function CurrentPort: Word;
    procedure RefreshAll(Sender: TObject);
    procedure RefreshStatus;
    procedure RefreshActivity;
    procedure RefreshWorkspace;
    procedure DoStart(Sender: TObject);
    procedure DoStop(Sender: TObject);
    procedure DoRestart(Sender: TObject);
    procedure DoCopyHttp(Sender: TObject);
    procedure DoCopyBridge(Sender: TObject);
    procedure DoTest(Sender: TObject);
    procedure DoPermissions(Sender: TObject);
    procedure DoRevoke(Sender: TObject);
    procedure DoOpenPE(Sender: TObject);
    procedure DoClearAudit(Sender: TObject);
    procedure DoExportAudit(Sender: TObject);
    procedure DoAddBookmark(Sender: TObject);
    procedure DoImportSnapshot(Sender: TObject);
    procedure DoExportSnapshot(Sender: TObject);
    procedure DoExportDiff(Sender: TObject);
    procedure DoExportAnalysis(Sender: TObject);
    procedure SaveText(const Title, Filter, Ext, Content: string);
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  Instance: TMCPManagerForm = nil;

constructor TMCPManagerForm.Create(AOwner: TComponent);
const
  NavNames: array[0..2] of string = ('Server', 'AI Activity', 'AI Workspace');
var
  I: Integer;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine | MCP Manager';
  Position := poScreenCenter;
  Width := 900;
  Height := 620;
  Constraints.MinWidth := 640;
  Constraints.MinHeight := 420;
  // Same layout as the Settings dialog: category tree on the left, pages on the right, button bar at the bottom.
  BottomBar := TPanel.Create(Self);
  BottomBar.Parent := Self;
  BottomBar.Align := alBottom;
  BottomBar.Height := 37;
  BottomBar.BevelOuter := bvNone;
  with TButton.Create(Self) do
  begin
    Parent := BottomBar;
    Caption := 'Close';
    Anchors := [akTop, akRight];
    SetBounds(BottomBar.Width - 91, 6, 80, 25);
    OnClick := @CloseClick;
  end;
  Tree := TTreeView.Create(Self);
  Tree.Parent := Self;
  Tree.Align := alLeft;
  Tree.Width := 153;
  Tree.ReadOnly := True;
  Tree.ShowRoot := False;
  Tree.HideSelection := False;
  Tree.ScrollBars := ssVertical;
  for I := 0 to 2 do
  begin
    Tree.Items.Add(nil, NavNames[I]);
    Panels[I] := TPanel.Create(Self);
    Panels[I].Parent := Self;
    Panels[I].Align := alClient;
    Panels[I].BevelOuter := bvNone;
    Panels[I].Visible := False;
  end;
  Tree.OnChange := @TreeChange;
  BuildServerTab(Panels[0]);
  BuildActivityTab(Panels[1]);
  BuildWorkspaceTab(Panels[2]);
  StatusLabel.Font.Color := $00006EF8; // Rage accent #F86E00
  Refresher := TTimer.Create(Self);
  Refresher.Interval := 1000;
  Refresher.OnTimer := @RefreshAll;
  Tree.Items[0].Selected := True;
  ShowPage(0);
  RefreshAll(nil);
end;

procedure TMCPManagerForm.ShowPage(Index: Integer);
var
  I: Integer;
begin
  FPage := Index;
  for I := 0 to 2 do
  begin
    Panels[I].Visible := I = Index;
  end;
  RefreshAll(nil);
end;

procedure TMCPManagerForm.TreeChange(Sender: TObject; Node: TTreeNode);
begin
  if Node <> nil then ShowPage(Node.Index);
end;

procedure TMCPManagerForm.CloseClick(Sender: TObject);
begin
  Close;
end;

function TMCPManagerForm.AddButton(Host: TWinControl; const ACaption: string;
  X, Y, W: Integer; Handler: TNotifyEvent): TButton;
begin
  Result := TButton.Create(Self);
  Result.Parent := Host;
  Result.SetBounds(X, Y, W, 30);
  Result.Caption := ACaption;
  Result.OnClick := Handler;
end;

function TMCPManagerForm.AddList(Host: TWinControl; const Cols: array of string;
  const Widths: array of Integer): TListView;
var
  I: Integer;
  C: TListColumn;
begin
  Result := TListView.Create(Self);
  Result.Parent := Host;
  Result.ViewStyle := vsReport;
  Result.ReadOnly := True;
  Result.RowSelect := True;
  Result.GridLines := True;
  for I := 0 to High(Cols) do
  begin
    C := Result.Columns.Add;
    C.Caption := Cols[I];
    C.Width := Widths[I];
  end;
end;

procedure TMCPManagerForm.BuildServerTab(Tab: TPanel);
var
  L: TLabel;
begin
  StatusLabel := TLabel.Create(Self);
  StatusLabel.Parent := Tab;
  StatusLabel.SetBounds(16, 16, 700, 20);
  StatusLabel.Font.Style := [fsBold];

  L := TLabel.Create(Self); L.Parent := Tab; L.SetBounds(16, 52, 40, 20); L.Caption := 'Port';
  PortEdit := TEdit.Create(Self); PortEdit.Parent := Tab;
  PortEdit.SetBounds(60, 48, 80, 26); PortEdit.Text := '18337';
  AddButton(Tab, 'Start', 156, 46, 80, @DoStart);
  AddButton(Tab, 'Stop', 244, 46, 80, @DoStop);
  AddButton(Tab, 'Restart (new token)', 332, 46, 150, @DoRestart);

  AddButton(Tab, 'Copy HTTP config', 16, 96, 150, @DoCopyHttp);
  AddButton(Tab, 'Copy stdio bridge config', 174, 96, 190, @DoCopyBridge);
  AddButton(Tab, 'Test connection', 372, 96, 130, @DoTest);

  L := TLabel.Create(Self); L.Parent := Tab; L.SetBounds(16, 150, 700, 20);
  L.Caption := 'Permissions. Read-only is the default; each grant applies immediately and can be revoked.';
  AnalyzeCheck := TCheckBox.Create(Self); AnalyzeCheck.Parent := Tab;
  AnalyzeCheck.SetBounds(16, 178, 560, 22);
  AnalyzeCheck.Caption := 'analyze: allow static PE analysis of files on disk, buffer inspection, snapshot diff';
  AnalyzeCheck.OnClick := @DoPermissions;
  WriteCheck := TCheckBox.Create(Self); WriteCheck.Parent := Tab;
  WriteCheck.SetBounds(16, 206, 560, 22);
  WriteCheck.Caption := 'write_workspace: allow bookmarks and snapshots to be created by clients';
  WriteCheck.OnClick := @DoPermissions;
  AddButton(Tab, 'Revoke all now', 16, 240, 140, @DoRevoke);
  AddButton(Tab, 'Open PE Analyzer', 164, 240, 150, @DoOpenPE);

  ResultLabel := TLabel.Create(Self);
  ResultLabel.Parent := Tab;
  ResultLabel.SetBounds(16, 290, 820, 80);
  ResultLabel.AutoSize := False;
  ResultLabel.WordWrap := True;
end;

procedure TMCPManagerForm.BuildActivityTab(Tab: TPanel);
var
  Bar: TPanel;
begin
  Bar := TPanel.Create(Self);
  Bar.Parent := Tab; Bar.Align := alTop; Bar.Height := 46; Bar.BevelOuter := bvNone;
  FilterEdit := TEdit.Create(Self); FilterEdit.Parent := Bar;
  FilterEdit.SetBounds(12, 10, 220, 26);
  FilterEdit.TextHint := 'filter: tool, status or client';
  AddButton(Bar, 'Clear log', 244, 8, 90, @DoClearAudit);
  AddButton(Bar, 'Export TSV', 342, 8, 100, @DoExportAudit);
  ActivityList := AddList(Tab, ['Time', 'Client', 'Tool', 'Status', 'ms', 'Summary'],
    [150, 100, 160, 80, 60, 300]);
  ActivityList.Align := alClient;
end;

procedure TMCPManagerForm.BuildWorkspaceTab(Tab: TPanel);
var
  Bar: TPanel;
  Lbl: TLabel;
begin
  Bar := TPanel.Create(Self);
  Bar.Parent := Tab; Bar.Align := alTop; Bar.Height := 46; Bar.BevelOuter := bvNone;
  AddButton(Bar, 'Add bookmark', 12, 8, 110, @DoAddBookmark);
  AddButton(Bar, 'Import snapshot', 130, 8, 120, @DoImportSnapshot);
  AddButton(Bar, 'Export snapshot', 258, 8, 120, @DoExportSnapshot);
  AddButton(Bar, 'Export diff (MD)', 386, 8, 120, @DoExportDiff);
  AddButton(Bar, 'Export analysis', 514, 8, 120, @DoExportAnalysis);
  Lbl := TLabel.Create(Self); Lbl.Parent := Tab; Lbl.Align := alTop;
  Lbl.Caption := ' Bookmarks (provenance: AI entries are "unverified")';
  BookmarkList := AddList(Tab, ['Id', 'Name', 'Address', 'Provenance', 'Source', 'Note'],
    [40, 140, 150, 90, 120, 280]);
  BookmarkList.Align := alTop; BookmarkList.Height := 200;
  Lbl := TLabel.Create(Self); Lbl.Parent := Tab; Lbl.Align := alTop;
  Lbl.Caption := ' Snapshots (SHA-1 integrity digest checked on every listing)';
  SnapshotList := AddList(Tab, ['Id', 'Name', 'Size', 'Integrity', 'SHA-1', 'Session'],
    [40, 140, 70, 70, 300, 160]);
  SnapshotList.Align := alClient;
  // Align order: labels/lists were created top-down so they stack in that order
end;

function TMCPManagerForm.CurrentPort: Word;
var
  V: Integer;
begin
  V := StrToIntDef(Trim(PortEdit.Text), 0);
  if (V < 1024) or (V > 65535) then V := 18337;
  Result := Word(V);
end;

procedure TMCPManagerForm.RefreshAll(Sender: TObject);
begin
  RefreshStatus;
  case FPage of
    1: RefreshActivity;
    2: RefreshWorkspace;
  end;
end;

procedure TMCPManagerForm.RefreshStatus;
var
  P: TMCPPermissions;
begin
  if IsMCPServerRunning then
    StatusLabel.Caption := 'Running on 127.0.0.1:' + IntToStr(GetMCPPort) +
      '  |  session ' + Core.Session + '  |  calls logged ' + IntToStr(Core.AuditCount)
  else
    StatusLabel.Caption := 'Stopped';
  P := Core.GetPermissions;
  AnalyzeCheck.OnClick := nil;
  WriteCheck.OnClick := nil;
  AnalyzeCheck.Checked := mpAnalyze in P;
  WriteCheck.Checked := mpWriteWorkspace in P;
  AnalyzeCheck.OnClick := @DoPermissions;
  WriteCheck.OnClick := @DoPermissions;
end;

procedure TMCPManagerForm.RefreshActivity;
var
  Arr: TJSONArray;
  I: Integer;
  O: TJSONObject;
  It: TListItem;
begin
  Arr := Core.AuditPage(0, 100, Trim(FilterEdit.Text));
  try
    ActivityList.Items.BeginUpdate;
    try
      ActivityList.Items.Clear;
      for I := 0 to Arr.Count - 1 do
      begin
        O := Arr.Objects[I];
        It := ActivityList.Items.Add;
        It.Caption := O.Get('time', '');
        It.SubItems.Add(O.Get('client', ''));
        It.SubItems.Add(O.Get('tool', ''));
        It.SubItems.Add(O.Get('status', ''));
        It.SubItems.Add(IntToStr(O.Get('duration_ms', 0)));
        It.SubItems.Add(O.Get('summary', ''));
      end;
    finally
      ActivityList.Items.EndUpdate;
    end;
  finally
    Arr.Free;
  end;
end;

procedure TMCPManagerForm.RefreshWorkspace;
var
  R: TJSONObject;
  Arr: TJSONArray;
  I: Integer;
  O: TJSONObject;
  It: TListItem;
begin
  R := Core.BookmarksJson(0, 100);
  try
    Arr := R.Arrays['items'];
    BookmarkList.Items.BeginUpdate;
    try
      BookmarkList.Items.Clear;
      for I := 0 to Arr.Count - 1 do
      begin
        O := Arr.Objects[I];
        It := BookmarkList.Items.Add;
        It.Caption := IntToStr(O.Get('id', 0));
        It.SubItems.Add(O.Get('name', ''));
        It.SubItems.Add(O.Get('address', ''));
        It.SubItems.Add(O.Get('provenance', ''));
        It.SubItems.Add(O.Get('source', ''));
        It.SubItems.Add(O.Get('note', ''));
      end;
    finally
      BookmarkList.Items.EndUpdate;
    end;
  finally
    R.Free;
  end;
  R := Core.SnapshotsJson;
  try
    Arr := R.Arrays['snapshots'];
    SnapshotList.Items.BeginUpdate;
    try
      SnapshotList.Items.Clear;
      for I := 0 to Arr.Count - 1 do
      begin
        O := Arr.Objects[I];
        It := SnapshotList.Items.Add;
        It.Caption := IntToStr(O.Get('id', 0));
        It.SubItems.Add(O.Get('name', ''));
        It.SubItems.Add(IntToStr(O.Get('size', 0)));
        if O.Get('integrity', False) then It.SubItems.Add('ok') else It.SubItems.Add('FAILED');
        It.SubItems.Add(O.Get('sha1', ''));
        It.SubItems.Add(O.Get('session', ''));
      end;
    finally
      SnapshotList.Items.EndUpdate;
    end;
  finally
    R.Free;
  end;
end;

procedure TMCPManagerForm.DoStart(Sender: TObject);
begin
  if IsMCPServerRunning then
  begin
    ResultLabel.Caption := 'Already running.';
    Exit;
  end;
  if StartMCPServer(CurrentPort) then
    ResultLabel.Caption := 'Started. The bearer token is generated per start; copy the config after starting.'
  else
    ResultLabel.Caption := 'Failed to start (port in use?).';
  RefreshStatus;
end;

procedure TMCPManagerForm.DoStop(Sender: TObject);
begin
  StopMCPServer;
  ResultLabel.Caption := 'Stopped. The token is discarded.';
  RefreshStatus;
end;

procedure TMCPManagerForm.DoRestart(Sender: TObject);
begin
  StopMCPServer;
  if StartMCPServer(CurrentPort) then
    ResultLabel.Caption := 'Restarted with a new token and a new session. Previous client configs are invalid.'
  else
    ResultLabel.Caption := 'Restart failed (port in use?).';
  RefreshStatus;
end;

procedure TMCPManagerForm.DoCopyHttp(Sender: TObject);
begin
  if not IsMCPServerRunning then begin ResultLabel.Caption := 'Start the server first.'; Exit; end;
  Clipboard.AsText := GetMCPConfigJson(GetMCPPort);
  ResultLabel.Caption := 'HTTP config copied (contains the bearer token; do not share it).';
end;

procedure TMCPManagerForm.DoCopyBridge(Sender: TObject);
var
  Root, Srv, Env: TJSONObject;
  Args: TJSONArray;
  Tok: string;
  Cfg: TJSONData;
  P: Integer;
begin
  if not IsMCPServerRunning then begin ResultLabel.Caption := 'Start the server first.'; Exit; end;
  // token is read back from the HTTP config to avoid exposing a second accessor
  Cfg := GetJSON(GetMCPConfigJson(GetMCPPort));
  try
    Tok := TJSONObject(Cfg).Objects['mcpServers'].Objects['rage-engine'].Objects['headers'].Get('Authorization', '');
  finally
    Cfg.Free;
  end;
  P := Pos('Bearer ', Tok);
  if P = 1 then Tok := Copy(Tok, 8, MaxInt);
  Root := TJSONObject.Create;
  try
    Srv := TJSONObject.Create;
    Srv.Add('command', 'python');
    Args := TJSONArray.Create;
    Args.Add(ExtractFilePath(ParamStr(0)) + 'rageengine-mcp-bridge.py');
    Args.Add('--url');
    Args.Add('http://127.0.0.1:' + IntToStr(GetMCPPort) + '/mcp');
    Srv.Add('args', Args);
    Env := TJSONObject.Create;
    Env.Add('RAGEENGINE_MCP_TOKEN', Tok);
    Srv.Add('env', Env);
    Root.Add('mcpServers', TJSONObject.Create(['rage-engine', Srv]));
    Clipboard.AsText := Root.FormatJSON;
  finally
    Root.Free;
  end;
  ResultLabel.Caption := 'stdio bridge config copied (contains the token). Requires Python on PATH.';
end;

procedure TMCPManagerForm.DoTest(Sender: TObject);
var
  C: TFPHTTPClient;
  Cfg: TJSONData;
  Tok, Body: string;
  T0: QWord;
begin
  if not IsMCPServerRunning then begin ResultLabel.Caption := 'Server is not running.'; Exit; end;
  Cfg := GetJSON(GetMCPConfigJson(GetMCPPort));
  try
    Tok := TJSONObject(Cfg).Objects['mcpServers'].Objects['rage-engine'].Objects['headers'].Get('Authorization', '');
  finally
    Cfg.Free;
  end;
  C := TFPHTTPClient.Create(nil);
  try
    C.ConnectTimeout := 2000;
    C.IOTimeout := 3000;
    C.AddHeader('Authorization', Tok);
    T0 := GetTickCount64;
    try
      Body := C.Get('http://127.0.0.1:' + IntToStr(GetMCPPort) + '/mcp');
      ResultLabel.Caption := 'OK in ' + IntToStr(GetTickCount64 - T0) + ' ms: ' + RedactSecrets(Body);
    except
      on E: Exception do
        ResultLabel.Caption := 'Connection test failed: ' + E.Message;
    end;
  finally
    C.Free;
  end;
end;

procedure TMCPManagerForm.DoPermissions(Sender: TObject);
var
  WantAnalyze, WantWrite, Widening: Boolean;
begin
  // Capture the request first: the refresh timer keeps running while the prompt is open
  // and would otherwise reset the checkboxes to the not-yet-granted state.
  WantAnalyze := AnalyzeCheck.Checked;
  WantWrite := WriteCheck.Checked;
  Widening := (WantAnalyze and not Core.Allowed(mpAnalyze)) or
              (WantWrite and not Core.Allowed(mpWriteWorkspace));
  if Widening and AppSettings.GetBool('security.confirm_grants') then
    if MessageDlg('Allow connected AI clients to use these capabilities?' + LineEnding +
       'You can revoke them at any time.', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then
    begin
      RefreshStatus; // put the checkboxes back to the real state
      Exit;
    end;
  SetMCPAnalyze(WantAnalyze);
  SetMCPWriteWorkspace(WantWrite);
  Core.Log('manager', 'permissions', 'ok', 'analyze=' + BoolToStr(WantAnalyze, True) +
    ' write_workspace=' + BoolToStr(WantWrite, True), 0);
end;

procedure TMCPManagerForm.DoRevoke(Sender: TObject);
begin
  RevokeMCPPermissions;
  Core.Log('manager', 'revoke_all', 'ok', 'permissions reset to read-only', 0);
  RefreshStatus;
  ResultLabel.Caption := 'All grants revoked. Effective on the next request.';
end;

procedure TMCPManagerForm.DoOpenPE(Sender: TObject);
begin
  ShowStaticPEAnalyzer;
end;

procedure TMCPManagerForm.DoClearAudit(Sender: TObject);
begin
  Core.ClearAudit;
  RefreshActivity;
end;

procedure TMCPManagerForm.SaveText(const Title, Filter, Ext, Content: string);
var
  D: TSaveDialog;
  SL: TStringList;
begin
  D := TSaveDialog.Create(Self);
  try
    D.Title := Title;
    D.Filter := Filter;
    D.DefaultExt := Ext;
    D.Options := D.Options + [ofOverwritePrompt];
    if D.Execute then
    begin
      SL := TStringList.Create;
      try
        SL.Text := Content;
        SL.SaveToFile(D.FileName);
      finally
        SL.Free;
      end;
    end;
  finally
    D.Free;
  end;
end;

procedure TMCPManagerForm.DoExportAudit(Sender: TObject);
begin
  SaveText('Export activity log', 'Tab separated|*.tsv', 'tsv', Core.AuditAsText);
end;

procedure TMCPManagerForm.DoAddBookmark(Sender: TObject);
var
  N, A, Err: string;
begin
  N := ''; A := '';
  if not InputQuery('Add bookmark', 'Name', N) then Exit;
  if not InputQuery('Add bookmark', 'Address (hex)', A) then Exit;
  if Core.AddBookmark(N, A, '', 'manual', pvManual, Err) = 0 then
    ResultLabel.Caption := 'Bookmark rejected: ' + Err;
  RefreshWorkspace;
end;

procedure TMCPManagerForm.DoImportSnapshot(Sender: TObject);
var
  D: TOpenDialog;
  SL: TStringList;
  Doc: TJSONData;
  Err: string;
  Id: Integer;
begin
  D := TOpenDialog.Create(Self);
  SL := TStringList.Create;
  try
    D.Filter := 'RageEngine snapshot|*.json';
    if not D.Execute then Exit;
    SL.LoadFromFile(D.FileName);
    if Length(SL.Text) > 400000 then begin ShowMessage('File too large for a snapshot.'); Exit; end;
    try
      Doc := GetJSON(SL.Text);
    except
      on E: Exception do begin ShowMessage('Invalid JSON: ' + E.Message); Exit; end;
    end;
    try
      if not (Doc is TJSONObject) then begin ShowMessage('Not a snapshot document.'); Exit; end;
      Id := Core.SnapshotImportJson(TJSONObject(Doc), Err);
      if Id = 0 then ShowMessage('Import rejected: ' + Err);
    finally
      Doc.Free;
    end;
  finally
    SL.Free;
    D.Free;
  end;
  RefreshWorkspace;
end;

procedure TMCPManagerForm.DoExportSnapshot(Sender: TObject);
var
  Doc: TJSONObject;
begin
  if SnapshotList.Selected = nil then begin ShowMessage('Select a snapshot first.'); Exit; end;
  Doc := Core.SnapshotExportJson(StrToIntDef(SnapshotList.Selected.Caption, 0));
  if Doc = nil then Exit;
  try
    SaveText('Export snapshot', 'JSON|*.json', 'json', Doc.FormatJSON);
  finally
    Doc.Free;
  end;
end;

procedure TMCPManagerForm.DoExportDiff(Sender: TObject);
var
  A, B: string;
begin
  A := ''; B := '';
  if not InputQuery('Snapshot diff', 'Snapshot id A', A) then Exit;
  if not InputQuery('Snapshot diff', 'Snapshot id B', B) then Exit;
  SaveText('Export diff', 'Markdown|*.md', 'md',
    Core.SnapshotMarkdown(StrToIntDef(A, 0), StrToIntDef(B, 0)));
end;

procedure TMCPManagerForm.DoExportAnalysis(Sender: TObject);
var
  Doc: TJSONObject;
begin
  Doc := TJSONObject.Create;
  try
    Doc.Add('format', 'rageengine-analysis');
    Doc.Add('format_version', 1);
    Doc.Add('session', Core.Session);
    Doc.Add('bookmarks', Core.BookmarksJson(0, 100));
    Doc.Add('snapshots', Core.SnapshotsJson);
    SaveText('Export analysis', 'JSON|*.json', 'json', Doc.FormatJSON);
  finally
    Doc.Free;
  end;
end;

procedure ShowMCPManager;
begin
  if Instance = nil then Instance := TMCPManagerForm.Create(Application);
  Instance.Show;
  Instance.BringToFront;
end;

end.
