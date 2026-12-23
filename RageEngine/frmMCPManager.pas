unit frmMCPManager;

{ RageEngine MCP Manager: server control, permissions, activity monitor and
  the AI workspace (bookmarks, snapshots). Built in code so it needs no .lfm. }

{$mode objfpc}{$H+}

interface

procedure ShowMCPManager;
procedure MCPManagerSettingsApplied;   // the settings dialog changed something

implementation

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Dialogs,
  Clipbrd, Graphics, fpjson, jsonparser, fphttpclient,
  mcpserver, mcpcore, mcpaccess, mcpengine, frmMCPAccess, frmStaticPE, ragesettings, ragelistsync, rageversion,
  betterControls, ragetheme;

type
  TMCPManagerForm = class(TForm)
  private
    Tree: TTreeView;
    BottomBar: TPanel;
    Panels: array[0..3] of TPanel;
    AccessLabel, AutoLabel: TLabel;
    AutoOffButton, AutoResumeButton: TButton;
    ChangeList: TListView;
    FChangesShown: Int64;
    FPage: Integer;
    StatusLabel, ResultLabel: TLabel;
    PortEdit: TEdit;
    AnalyzeCheck, WriteCheck: TCheckBox;
    ActivityList, BookmarkList, SnapshotList: TListView;
    FilterEdit: TEdit;
    Refresher: TTimer;
    StartButton, StopButton, GrantButton, RevokeButton: TButton;
    FActivityRevision, FWorkspaceRevision: Int64;   // what the lists currently show
    FShownFilter: string;
    procedure ApplySettings;
    procedure FormShown(Sender: TObject);
    procedure FormHidden(Sender: TObject);
    procedure FilterChange(Sender: TObject);
    procedure ShowPage(Index: Integer);
    procedure TreeChange(Sender: TObject; Node: TTreeNode);
    procedure CloseClick(Sender: TObject);
    procedure BuildServerTab(Tab: TPanel);
    procedure BuildActivityTab(Tab: TPanel);
    procedure BuildWorkspaceTab(Tab: TPanel);
    procedure BuildAccessTab(Tab: TPanel);
    procedure RefreshAccess;
    procedure DoGrant(Sender: TObject);
    procedure DoRevokeProcess(Sender: TObject);
    procedure DoUndo(Sender: TObject);
    procedure DoAutoOff(Sender: TObject);
    procedure DoAutoResume(Sender: TObject);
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
  NavNames: array[0..3] of string = ('Server', 'AI Activity', 'AI Workspace', 'AI Access');
var
  I: Integer;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine | MCP Manager';
  Position := poScreenCenter;
  Width := RageScale(900);
  Height := RageScale(620);
  Constraints.MinWidth := RageScale(720);
  Constraints.MinHeight := RageScale(440);
  // Same layout as the Settings dialog: category tree on the left, pages on the right, button bar at the bottom.
  BottomBar := TPanel.Create(Self);
  BottomBar.Parent := Self;
  BottomBar.Align := alBottom;
  BottomBar.Height := RageScale(52);
  BottomBar.BevelOuter := bvNone;
  with TButton.Create(Self) do
  begin
    Parent := BottomBar;
    Caption := 'Close';
    Anchors := [akTop, akRight];
    SetBounds(BottomBar.Width - RageScale(96), RageScale(12), RageScale(84), RageScale(28));
    OnClick := @CloseClick;
  end;
  Tree := TTreeView.Create(Self);
  Tree.Parent := Self;
  Tree.Align := alLeft;
  Tree.Width := RageScale(160);
  Tree.BorderSpacing.Left := RageScale(12);
  Tree.BorderSpacing.Top := RageScale(12);
  Tree.ReadOnly := True;
  Tree.ShowRoot := False;
  Tree.HideSelection := False;
  Tree.ScrollBars := ssAutoVertical;   // arrows only when there is something to scroll
  Tree.RowSelect := True;
  Tree.DefaultItemHeight := RageScale(24);
  for I := 0 to 3 do
  begin
    Tree.Items.Add(nil, NavNames[I]);
    Panels[I] := TPanel.Create(Self);
    Panels[I].Parent := Self;
    Panels[I].Align := alClient;
    Panels[I].BorderSpacing.Top := RageScale(12);
    Panels[I].BorderSpacing.Right := RageScale(12);
    Panels[I].BorderSpacing.Left := RageScale(12);
    Panels[I].BevelOuter := bvNone;
    Panels[I].Visible := False;
  end;
  Tree.OnChange := @TreeChange;
  BuildServerTab(Panels[0]);
  BuildActivityTab(Panels[1]);
  BuildWorkspaceTab(Panels[2]);
  BuildAccessTab(Panels[3]);
  FActivityRevision := -1;
  FWorkspaceRevision := -1;
  Refresher := TTimer.Create(Self);
  Refresher.Enabled := False;   // runs only while the window is visible
  Refresher.OnTimer := @RefreshAll;
  OnShow := @FormShown;
  OnHide := @FormHidden;
  Tree.Items[0].Selected := True;
  ShowPage(0);
end;

procedure TMCPManagerForm.ApplySettings;
begin
  PortEdit.Text := IntToStr(AppSettings.GetInt('mcp.port'));
  Refresher.Interval := Integer(AppSettings.GetInt('performance.refresh_ms'));
end;

procedure TMCPManagerForm.FormShown(Sender: TObject);
begin
  ApplySettings;
  Refresher.Enabled := True;
  RefreshAll(nil);
end;

procedure TMCPManagerForm.FormHidden(Sender: TObject);
begin
  Refresher.Enabled := False;
end;

procedure TMCPManagerForm.FilterChange(Sender: TObject);
begin
  RefreshAll(nil);
end;

procedure TMCPManagerForm.ShowPage(Index: Integer);
var
  I: Integer;
begin
  FPage := Index;
  for I := 0 to 3 do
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
  Result.SetBounds(RageScale(X), RageScale(Y), RageScale(W), RageScale(28));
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
  for I := 0 to High(Cols) do
  begin
    C := Result.Columns.Add;
    C.Caption := Cols[I];
    C.Width := RageScale(Widths[I]);
  end;
end;

procedure TMCPManagerForm.BuildServerTab(Tab: TPanel);
var
  L: TLabel;

  procedure Put(C: TControl; X, Y, W, H: Integer);
  begin
    C.Parent := Tab;
    C.SetBounds(RageScale(X), RageScale(Y), RageScale(W), RageScale(H));
  end;

begin
  StatusLabel := TLabel.Create(Self);
  Put(StatusLabel, 0, 0, 700, 22);
  StatusLabel.Font.Style := [fsBold];
  StatusLabel.Font.Size := 10;

  L := TLabel.Create(Self); Put(L, 0, 41, 40, 20); L.Caption := 'Port';
  PortEdit := TEdit.Create(Self); Put(PortEdit, 40, 38, 80, 24);
  StartButton := AddButton(Tab, 'Start', 132, 36, 88, @DoStart);
  StartButton.Primary := True;
  StopButton := AddButton(Tab, 'Stop', 228, 36, 88, @DoStop);
  AddButton(Tab, 'Restart (new token)', 324, 36, 152, @DoRestart);

  AddButton(Tab, 'Copy HTTP config', 0, 76, 152, @DoCopyHttp);
  AddButton(Tab, 'Copy stdio bridge config', 160, 76, 188, @DoCopyBridge);
  AddButton(Tab, 'Test connection', 356, 76, 120, @DoTest);

  L := TLabel.Create(Self); Put(L, 0, 128, 700, 20); L.Font.Color := rtTextMuted;
  L.Caption := 'Workspace permissions. Read-only is the default. Access to a process is on the "AI Access" page.';
  AnalyzeCheck := TCheckBox.Create(Self); Put(AnalyzeCheck, 0, 154, 560, 22);
  AnalyzeCheck.Caption := 'analyze: allow static PE analysis of files on disk, buffer inspection, snapshot diff';
  AnalyzeCheck.OnClick := @DoPermissions;
  WriteCheck := TCheckBox.Create(Self); Put(WriteCheck, 0, 180, 560, 22);
  WriteCheck.Caption := 'write_workspace: allow bookmarks and snapshots to be created by clients';
  WriteCheck.OnClick := @DoPermissions;
  AddButton(Tab, 'Revoke all now', 0, 214, 132, @DoRevoke);
  AddButton(Tab, 'Open PE Analyzer', 140, 214, 148, @DoOpenPE);

  ResultLabel := TLabel.Create(Self);
  Put(ResultLabel, 0, 260, 680, 80);
  ResultLabel.Font.Color := rtTextMuted;
  ResultLabel.AutoSize := False;
  ResultLabel.WordWrap := True;
end;

procedure TMCPManagerForm.BuildActivityTab(Tab: TPanel);
var
  Bar: TPanel;
begin
  Bar := TPanel.Create(Self);
  Bar.Parent := Tab; Bar.Align := alTop; Bar.Height := RageScale(36); Bar.BevelOuter := bvNone;
  FilterEdit := TEdit.Create(Self); FilterEdit.Parent := Bar;
  FilterEdit.SetBounds(0, RageScale(2), RageScale(240), RageScale(24));
  FilterEdit.TextHint := 'filter: tool, status or client';
  FilterEdit.OnChange := @FilterChange;
  AddButton(Bar, 'Clear log', 248, 0, 92, @DoClearAudit);
  AddButton(Bar, 'Export TSV', 348, 0, 100, @DoExportAudit);
  ActivityList := AddList(Tab, ['Time', 'Client', 'Tool', 'Status', 'ms', 'Summary', 'Level', 'Process'],
    [128, 76, 116, 52, 36, 160, 56, 72]);
  ActivityList.Align := alClient;
end;

procedure TMCPManagerForm.BuildWorkspaceTab(Tab: TPanel);
var
  Bar: TPanel;
  Head: TLabel;

  // the two section titles; lists and titles stack from the top
  function Title(const Cap: string; Below: TControl): TLabel;
  var
    L: TLabel;
  begin
    L := TLabel.Create(Self);
    L.Parent := Tab;
    L.Top := Below.Top + Below.Height + 1;
    L.Align := alTop;
    L.BorderSpacing.Top := RageScale(8);
    L.BorderSpacing.Bottom := RageScale(4);
    L.Font.Color := rtTextMuted;
    L.Caption := Cap;
    Result := L;
  end;

begin
  Bar := TPanel.Create(Self);
  Bar.Parent := Tab; Bar.Align := alTop; Bar.Height := RageScale(32); Bar.BevelOuter := bvNone;
  AddButton(Bar, 'Add bookmark', 0, 0, 108, @DoAddBookmark);
  AddButton(Bar, 'Import snapshot', 116, 0, 120, @DoImportSnapshot);
  AddButton(Bar, 'Export snapshot', 244, 0, 120, @DoExportSnapshot);
  AddButton(Bar, 'Export diff (MD)', 372, 0, 120, @DoExportDiff);
  AddButton(Bar, 'Export analysis', 500, 0, 120, @DoExportAnalysis);
  Head := Title('Bookmarks (provenance: AI entries are "unverified")', Bar);
  BookmarkList := AddList(Tab, ['Id', 'Name', 'Address', 'Provenance', 'Source', 'Note'],
    [40, 130, 140, 88, 108, 188]);
  BookmarkList.Top := Head.Top + Head.Height + 1; BookmarkList.Align := alTop; BookmarkList.Height := RageScale(200);
  Title('Snapshots (SHA-1 integrity digest checked on every listing)', BookmarkList);
  SnapshotList := AddList(Tab, ['Id', 'Name', 'Size', 'Integrity', 'SHA-1', 'Session'],
    [40, 130, 60, 64, 260, 140]);
  SnapshotList.Align := alClient;
end;

function TMCPManagerForm.CurrentPort: Word;
var
  V: Integer;
begin
  V := StrToIntDef(Trim(PortEdit.Text), 0);
  if (V < 1024) or (V > 65535) then V := Integer(AppSettings.GetInt('mcp.port'));
  Result := Word(V);
end;

procedure TMCPManagerForm.RefreshAll(Sender: TObject);
begin
  RefreshStatus;
  case FPage of
    1: if (Core.Revision <> FActivityRevision) or (Trim(FilterEdit.Text) <> FShownFilter) then
         RefreshActivity;
    2: if Core.Revision <> FWorkspaceRevision then
         RefreshWorkspace;
    3: RefreshAccess;
  end;
end;

procedure TMCPManagerForm.RefreshStatus;
var
  Running: Boolean;
  S: string;
begin
  Running := IsMCPServerRunning;
  // the pair says what can be done now; the accent is on what starts something
  StartButton.Enabled := not Running;
  StopButton.Enabled := Running;
  if Running then
    S := 'Running on 127.0.0.1:' + IntToStr(GetMCPPort) +
      '  |  session ' + Core.Session + '  |  calls logged ' + IntToStr(Core.AuditCount)
  else if MCPLastStartError <> '' then
    S := 'Stopped. Start failed: ' + MCPLastStartError
  else
    S := 'Stopped';
  if StatusLabel.Caption <> S then StatusLabel.Caption := S;
  if Running then StatusLabel.Font.Color := rtSuccess
  else if MCPLastStartError <> '' then StatusLabel.Font.Color := rtDanger
  else StatusLabel.Font.Color := rtTextMuted;
  AnalyzeCheck.OnClick := nil;
  WriteCheck.OnClick := nil;
  AnalyzeCheck.Checked := mtAnalyze in Core.WorkspaceTiers;
  WriteCheck.Checked := mtWriteWorkspace in Core.WorkspaceTiers;
  AnalyzeCheck.OnClick := @DoPermissions;
  WriteCheck.OnClick := @DoPermissions;
  // every start is read-only, so a grant made while stopped would be discarded
  AnalyzeCheck.Enabled := Running;
  WriteCheck.Enabled := Running;
end;

procedure TMCPManagerForm.RefreshActivity;
var
  Arr: TJSONArray;
  I: Integer;
  O: TJSONObject;
  Rows: TListRows;
begin
  // read the revision first: a change made while filling is picked up on the next tick
  FActivityRevision := Core.Revision;
  FShownFilter := Trim(FilterEdit.Text);
  Arr := Core.AuditPage(0, 100, FShownFilter);
  try
    SetLength(Rows, Arr.Count);
    for I := 0 to Arr.Count - 1 do
    begin
      O := Arr.Objects[I];
      Rows[I] := ListRow(O.Get('seq', Int64(0)), [O.Get('time', ''), O.Get('client', ''), O.Get('tool', ''),
        O.Get('status', ''), IntToStr(O.Get('duration_ms', 0)), O.Get('summary', ''), O.Get('tier', ''),
        O.Get('target', '')]);
    end;
    UpdateList(ActivityList, Rows);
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
  Rows: TListRows;
  Integrity: string;
begin
  FWorkspaceRevision := Core.Revision;
  R := Core.AllBookmarksJson;
  try
    Arr := R.Arrays['items'];
    SetLength(Rows, Arr.Count);
    for I := 0 to Arr.Count - 1 do
    begin
      O := Arr.Objects[I];
      Rows[I] := ListRow(O.Get('id', 0), [IntToStr(O.Get('id', 0)), O.Get('name', ''), O.Get('address', ''),
        O.Get('provenance', ''), O.Get('source', ''), O.Get('note', '')]);
    end;
    UpdateList(BookmarkList, Rows);
  finally
    R.Free;
  end;
  R := Core.SnapshotsJson;
  try
    Arr := R.Arrays['snapshots'];
    SetLength(Rows, Arr.Count);
    for I := 0 to Arr.Count - 1 do
    begin
      O := Arr.Objects[I];
      if O.Get('integrity', False) then Integrity := 'ok' else Integrity := 'FAILED';
      Rows[I] := ListRow(O.Get('id', 0), [IntToStr(O.Get('id', 0)), O.Get('name', ''), IntToStr(O.Get('size', 0)),
        Integrity, O.Get('sha1', ''), O.Get('session', '')]);
    end;
    UpdateList(SnapshotList, Rows);
  finally
    R.Free;
  end;
end;

procedure TMCPManagerForm.DoStart(Sender: TObject);
var
  Err: string;
begin
  if IsMCPServerRunning then
  begin
    ResultLabel.Caption := 'Already running.';
    Exit;
  end;
  if StartMCPServer(CurrentPort, Err) then
    ResultLabel.Caption := 'Started. The bearer token is generated per start; copy the config after starting.'
  else
    ResultLabel.Caption := 'Failed to start: ' + Err;
  RefreshStatus;
end;

procedure TMCPManagerForm.DoStop(Sender: TObject);
begin
  StopMCPServer;
  ResultLabel.Caption := 'Stopped. The token is discarded.';
  RefreshStatus;
end;

procedure TMCPManagerForm.DoRestart(Sender: TObject);
var
  Err: string;
begin
  StopMCPServer;
  if StartMCPServer(CurrentPort, Err) then
    ResultLabel.Caption := 'Restarted with a new token and a new session. Previous client configs are invalid.'
  else
    ResultLabel.Caption := 'Restart failed: ' + Err;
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
  Root, Srv: TJSONObject;
  Args: TJSONArray;
  Bridge: string;
  Native: Boolean;
begin
  // no token in it: the bridge reads it from the session file the running server writes
  Bridge := ExtractFilePath(ParamStr(0)) + 'rageengine-mcp-bridge';
  // the native bridge is built by scripts\build.ps1; a build of the program alone has the script
  Native := FileExists(Bridge + '.exe');
  Root := TJSONObject.Create;
  try
    Srv := TJSONObject.Create;
    Args := TJSONArray.Create;
    if Native then
      Srv.Add('command', Bridge + '.exe')
    else
    begin
      Srv.Add('command', 'python');
      Args.Add(Bridge + '.py');
    end;
    Args.Add('--url');
    Args.Add('http://127.0.0.1:' + IntToStr(CurrentPort) + '/mcp');
    Srv.Add('args', Args);
    Root.Add('mcpServers', TJSONObject.Create(['rage-engine', Srv]));
    Clipboard.AsText := Root.FormatJSON;
  finally
    Root.Free;
  end;
  ResultLabel.Caption := 'stdio bridge config copied. It holds no token: the bridge reads the current one ' +
    'while the server runs.';
  if not Native then ResultLabel.Caption := ResultLabel.Caption + ' Requires Python on PATH.';
end;

procedure TMCPManagerForm.DoTest(Sender: TObject);
const
  Body = '{"jsonrpc":"2.0","id":1,"method":"server/discover","params":{"_meta":{' +
    '"io.modelcontextprotocol/protocolVersion":"2026-07-28",' +
    '"io.modelcontextprotocol/clientCapabilities":{},' +
    '"io.modelcontextprotocol/clientInfo":{"name":"rageengine-manager","version":"' + RAGE_VERSION + '"}}}}';
var
  C: TFPHTTPClient;
  Request, Answer: TStringStream;
  T0, Elapsed: QWord;
  Reply: TJSONData;
  Versions: TJSONData;
begin
  if not IsMCPServerRunning then begin ResultLabel.Caption := 'Server is not running.'; Exit; end;
  C := TFPHTTPClient.Create(nil);
  Request := TStringStream.Create(Body);
  Answer := TStringStream.Create('');
  try
    C.ConnectTimeout := 2000;
    C.IOTimeout := 3000;
    C.AddHeader('Authorization', 'Bearer ' + GetMCPToken);
    C.AddHeader('Content-Type', 'application/json');
    C.AddHeader('Accept', 'application/json, text/event-stream');
    C.AddHeader('MCP-Protocol-Version', '2026-07-28');
    C.AddHeader('Mcp-Method', 'server/discover');
    C.RequestBody := Request;
    T0 := GetTickCount64;
    try
      C.HTTPMethod('POST', 'http://127.0.0.1:' + IntToStr(GetMCPPort) + '/mcp', Answer, [200]);
      Elapsed := GetTickCount64 - T0;
      Reply := GetJSON(Answer.DataString);
      try
        Versions := Reply.FindPath('result.supportedVersions');
        if Versions = nil then
          ResultLabel.Caption := 'Unexpected answer: ' + Copy(RedactSecrets(Answer.DataString), 1, 200)
        else
          ResultLabel.Caption := 'OK in ' + IntToStr(Elapsed) + ' ms. Protocol versions: ' + Versions.AsJSON;
      finally
        Reply.Free;
      end;
    except
      on E: Exception do
        ResultLabel.Caption := 'Connection test failed: ' + E.Message;
    end;
  finally
    Answer.Free;
    Request.Free;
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
  Widening := (WantAnalyze and not (mtAnalyze in Core.WorkspaceTiers)) or
              (WantWrite and not (mtWriteWorkspace in Core.WorkspaceTiers));
  if Widening and AppSettings.GetBool('security.confirm_grants') then
    if MessageDlg('Allow connected AI clients to use these capabilities?' + LineEnding +
       'You can revoke them at any time.', mtConfirmation, [mbYes, mbNo], 0) <> mrYes then
    begin
      RefreshStatus; // put the checkboxes back to the real state
      Exit;
    end;
  // taking a level away is a revoke: auto-approval must not hand it straight back
  if ((mtAnalyze in Core.WorkspaceTiers) and not WantAnalyze)
    or ((mtWriteWorkspace in Core.WorkspaceTiers) and not WantWrite) then Access.SuspendAutoApproval;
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
    Doc.Add('bookmarks', Core.AllBookmarksJson);
    Doc.Add('snapshots', Core.SnapshotsJson);
    SaveText('Export analysis', 'JSON|*.json', 'json', Doc.FormatJSON);
  finally
    Doc.Free;
  end;
end;

procedure TMCPManagerForm.BuildAccessTab(Tab: TPanel);
var
  Bar: TPanel;
begin
  Bar := TPanel.Create(Self);
  Bar.Parent := Tab; Bar.Align := alTop; Bar.Height := RageScale(158); Bar.BevelOuter := bvNone;
  AccessLabel := TLabel.Create(Self);
  AccessLabel.Parent := Bar;
  AccessLabel.AutoSize := False;
  AccessLabel.WordWrap := True;
  AccessLabel.ShowAccelChar := False;
  AccessLabel.SetBounds(0, 0, RageScale(680), RageScale(38));
  AccessLabel.Font.Style := [fsBold];
  GrantButton := AddButton(Bar, 'Allow AI on open process', 0, 44, 188, @DoGrant);
  GrantButton.Primary := True;
  RevokeButton := AddButton(Bar, 'Revoke AI access', 196, 44, 136, @DoRevokeProcess);
  AddButton(Bar, 'Undo AI changes', 340, 44, 136, @DoUndo);
  AutoLabel := TLabel.Create(Self);
  AutoLabel.Parent := Bar;
  AutoLabel.AutoSize := False;
  AutoLabel.WordWrap := True;
  AutoLabel.SetBounds(0, RageScale(84), RageScale(680), RageScale(34));
  AutoOffButton := AddButton(Bar, 'Turn off auto-approval', 0, 120, 188, @DoAutoOff);
  AutoResumeButton := AddButton(Bar, 'Resume auto-approval', 196, 120, 188, @DoAutoResume);
  ChangeList := AddList(Tab, ['Id', 'Time', 'Kind', 'State', 'What'], [50, 150, 70, 70, 360]);
  ChangeList.Align := alClient;
  FChangesShown := -1;
end;

procedure TMCPManagerForm.RefreshAccess;
var
  S: string;
  I: Integer;
  C: TAIChange;
  Rows: TListRows;
  State: string;
begin
  if Access.Active then
    S := 'AI clients may ' + TierList(Access.Tiers) + ' on ' + Access.TargetText
  else
    S := 'No AI client has access to a process.';
  if AccessLabel.Caption <> S then AccessLabel.Caption := S;
  GrantButton.Primary := not Access.Active;   // more can still be granted, but it is no longer the next step
  RevokeButton.Enabled := Access.Active;
  State := Access.AutoApprovalState;
  if State = 'on' then
    S := 'Auto-approval is ON: requests are granted without asking, except "script". Protected processes stay refused.'
  else if State = 'on_with_script' then
    S := 'Auto-approval is ON, "script" included: any client with the token gets full access to this PC.'
  else if State = 'suspended' then
    S := 'Auto-approval is suspended after your revoke: requests are asked again.'
  else
    S := 'Auto-approval is off: every request is asked. It is in RageEngine settings, MCP.';
  if AutoLabel.Caption <> S then AutoLabel.Caption := S;
  if State = 'off' then AutoLabel.Font.Color := rtTextMuted
  else if State = 'suspended' then AutoLabel.Font.Color := rtText
  else AutoLabel.Font.Color := rtAccent;
  AutoOffButton.Enabled := State <> 'off';
  AutoResumeButton.Enabled := State = 'suspended';
  if Core.Revision = FChangesShown then Exit;
  FChangesShown := Core.Revision;
  SetLength(Rows, ChangeCount);
  for I := 0 to ChangeCount - 1 do
  begin
    C := ChangeAt(ChangeCount - 1 - I);    // newest first
    if C.Undone then State := 'undone' else State := 'in effect';
    Rows[I] := ListRow(C.Id, [IntToStr(C.Id), FormatDateTime('yyyy-mm-dd hh:nn:ss', C.Time), C.Kind, State, C.Summary]);
  end;
  UpdateList(ChangeList, Rows);
end;

procedure TMCPManagerForm.DoGrant(Sender: TObject);
begin
  ShowGrantDialog;
  RefreshAccess;
end;

procedure TMCPManagerForm.DoRevokeProcess(Sender: TObject);
begin
  RevokeAIAccess;
  RefreshAccess;
end;

procedure TMCPManagerForm.DoAutoOff(Sender: TObject);
begin
  DisableAutoApproval;
  RefreshAccess;
end;

procedure TMCPManagerForm.DoAutoResume(Sender: TObject);
begin
  ResumeAutoApprovalAsked;
  RefreshAccess;
end;

procedure TMCPManagerForm.DoUndo(Sender: TObject);
begin
  UndoAIChanges;
  FChangesShown := -1;
  RefreshAccess;
end;

procedure ShowMCPManager;
begin
  if Instance = nil then Instance := TMCPManagerForm.Create(Application);
  Instance.Show;
  Instance.BringToFront;
end;

procedure MCPManagerSettingsApplied;
begin
  if Instance <> nil then Instance.ApplySettings;
end;

end.
