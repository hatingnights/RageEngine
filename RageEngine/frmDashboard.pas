unit frmDashboard;

{ RageEngine dashboard: live state of the engine, the MCP server and the
  attached process, recent MCP activity, and quick actions. Everything shown
  is read from real state; nothing is a placeholder. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

var
  DashboardProcessText: function: string = nil;  // set by the main form
  DashboardOpenPalette: TNotifyEvent = nil;

procedure ShowDashboard;
procedure DashboardSettingsApplied;   // the settings dialog changed something

implementation

uses
  Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Graphics, LCLIntf, FileUtil, fpjson,
  mcpcore, mcpserver, frmMCPAccess, ragesettings, rageversion, rageapply,
  frmMCPManager, frmStaticPE, frmRageSettings, ragelistsync, betterControls, ragetheme;

type
  TDashboardForm = class(TForm)
  private
    EngineLabel, SettingsLabel, ProcessLabel, McpLabel, PermLabel: TLabel;
    ActivityList: TListView;
    Refresher: TTimer;
    ToggleButton: TButton;
    FShownRevision: Int64;   // what the activity list currently shows
    procedure ApplySettings;
    procedure FormShown(Sender: TObject);
    procedure FormHidden(Sender: TObject);
    procedure Tick(Sender: TObject);
    procedure ToggleClick(Sender: TObject);
    procedure ManagerClick(Sender: TObject);
    procedure PEClick(Sender: TObject);
    procedure SettingsClick(Sender: TObject);
    procedure DocsClick(Sender: TObject);
    procedure FolderClick(Sender: TObject);
    procedure PaletteClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    function Heading(const Cap: string): TLabel;
    function Line: TLabel;
    procedure Btn(Host: TWinControl; const Cap: string; H: TNotifyEvent);
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  Instance: TDashboardForm = nil;

// the rows are stacked from the top, so they follow the font and the screen scaling
procedure Stack(C: TControl; Host: TWinControl; Above: Integer);
var
  I, Y: Integer;
begin
  Y := 0;
  for I := 0 to Host.ControlCount - 1 do
    if (Host.Controls[I] <> C) and (Host.Controls[I].Align = alTop) and
      (Host.Controls[I].Top + Host.Controls[I].Height >= Y) then
      Y := Host.Controls[I].Top + Host.Controls[I].Height;
  C.Parent := Host;
  C.Top := Y + 1;
  C.Align := alTop;
  C.BorderSpacing.Left := RageScale(16);
  C.BorderSpacing.Right := RageScale(16);
  C.BorderSpacing.Top := RageScale(Above);
end;

function TDashboardForm.Heading(const Cap: string): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Caption := Cap;
  Result.Font.Style := [fsBold];
  Result.Font.Size := 10;
  Result.Font.Color := rtText;   // changing the size would leave the system's black
  Stack(Result, Self, 14);
end;

function TDashboardForm.Line: TLabel;
begin
  Result := TLabel.Create(Self);
  Result.ShowAccelChar := False;
  Result.Font.Color := rtTextMuted;
  Stack(Result, Self, 4);
end;

procedure TDashboardForm.Btn(Host: TWinControl; const Cap: string; H: TNotifyEvent);
var
  B: TButton;
begin
  B := TButton.Create(Self);
  B.Caption := Cap;
  B.OnClick := H;
  B.Parent := Host;
  B.Constraints.MinHeight := RageScale(28);
  B.Constraints.MinWidth := RageScale(104);
  B.AutoSize := True;
  if Cap = 'Start MCP server' then
  begin
    ToggleButton := B;
    B.Primary := True;
    B.Constraints.MinWidth := RageScale(140);
  end;
end;

constructor TDashboardForm.Create(AOwner: TComponent);
var
  C: TListColumn;
  Bar, Actions: TPanel;
  B: TButton;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine | Dashboard';
  Position := poMainFormCenter;
  Width := RageScale(800);
  Height := RageScale(600);
  Constraints.MinWidth := RageScale(640);
  Constraints.MinHeight := RageScale(480);

  Heading('Engine');
  EngineLabel := Line;
  SettingsLabel := Line;
  Heading('Attached process');
  ProcessLabel := Line;
  Heading('MCP server');
  McpLabel := Line;
  PermLabel := Line;

  Heading('Quick actions');
  // the buttons wrap onto a second row when the window is narrow
  Actions := TPanel.Create(Self);
  Actions.BevelOuter := bvNone;
  Actions.ChildSizing.HorizontalSpacing := RageScale(8);
  Actions.ChildSizing.VerticalSpacing := RageScale(8);
  Actions.ChildSizing.EnlargeHorizontal := crsAnchorAligning;
  Actions.ChildSizing.ControlsPerLine := 4;
  Actions.ChildSizing.Layout := cclLeftToRightThenTopToBottom;
  Actions.AutoSize := True;
  Stack(Actions, Self, 8);
  Btn(Actions, 'Start MCP server', @ToggleClick);
  Btn(Actions, 'MCP Manager', @ManagerClick);
  Btn(Actions, 'PE Analyzer', @PEClick);
  Btn(Actions, 'Settings', @SettingsClick);
  Btn(Actions, 'Command palette', @PaletteClick);
  Btn(Actions, 'Documentation', @DocsClick);
  Btn(Actions, 'Settings folder', @FolderClick);

  Heading('Recent MCP activity');
  Bar := TPanel.Create(Self);
  Bar.Parent := Self;
  Bar.Align := alBottom;
  Bar.Height := RageScale(52);
  Bar.BevelOuter := bvNone;
  B := TButton.Create(Self);
  B.Parent := Bar;
  B.Caption := 'Close';
  B.Anchors := [akTop, akRight];
  B.SetBounds(Bar.Width - RageScale(96), RageScale(12), RageScale(80), RageScale(28));
  B.OnClick := @CloseClick;

  ActivityList := TListView.Create(Self);
  ActivityList.Parent := Self;
  ActivityList.Top := 5000;   // below everything stacked above it
  ActivityList.Align := alClient;
  ActivityList.BorderSpacing.Left := RageScale(16);
  ActivityList.BorderSpacing.Right := RageScale(16);
  ActivityList.BorderSpacing.Top := RageScale(8);
  ActivityList.ViewStyle := vsReport;
  ActivityList.ReadOnly := True;
  ActivityList.RowSelect := True;
  C := ActivityList.Columns.Add; C.Caption := 'Time'; C.Width := RageScale(140);
  C := ActivityList.Columns.Add; C.Caption := 'Client'; C.Width := RageScale(100);
  C := ActivityList.Columns.Add; C.Caption := 'Tool'; C.Width := RageScale(160);
  C := ActivityList.Columns.Add; C.Caption := 'Status'; C.Width := RageScale(70);
  C := ActivityList.Columns.Add; C.Caption := 'Summary'; C.Width := RageScale(260);

  FShownRevision := -1;
  Refresher := TTimer.Create(Self);
  Refresher.Enabled := False;   // runs only while the window is visible
  Refresher.OnTimer := @Tick;
  OnShow := @FormShown;
  OnHide := @FormHidden;
  Tick(nil);
end;

procedure TDashboardForm.ApplySettings;
begin
  Refresher.Interval := Integer(AppSettings.GetInt('performance.refresh_ms'));
  Tick(nil);
end;

procedure TDashboardForm.FormShown(Sender: TObject);
begin
  ApplySettings;
  Refresher.Enabled := True;
end;

procedure TDashboardForm.FormHidden(Sender: TObject);
begin
  Refresher.Enabled := False;
end;

function MinimizeText(const Path: string; Limit: Integer): string;
begin
  Result := Path;
  if Length(Result) > Limit then
    Result := Copy(Path, 1, Limit div 2 - 2) + '...' + Copy(Path, Length(Path) - Limit div 2 + 2, Limit);
end;

procedure TDashboardForm.Tick(Sender: TObject);
var
  Arr: TJSONArray;
  I: Integer;
  O: TJSONObject;
  Rows: TListRows;
  S: string;
begin
  EngineLabel.Caption := 'RageEngine ' + RAGE_VERSION + '  |  MCP API ' + MCP_API_VERSION;
  // a long path keeps its start and its file name
  SettingsLabel.Caption := 'Settings: ' + MinimizeText(AppSettings.Path, 90);
  if Assigned(DashboardProcessText) then ProcessLabel.Caption := DashboardProcessText()
  else ProcessLabel.Caption := 'unknown';
  if IsMCPServerRunning then
  begin
    McpLabel.Caption := Format('Running on 127.0.0.1:%d  |  session %s  |  uptime %d s  |  calls logged %d',
      [GetMCPPort, Core.Session, Core.Uptime, Core.AuditCount]);
    ToggleButton.Caption := 'Stop MCP server';
    ToggleButton.Primary := False;   // the accent invites to start, not to stop
  end
  else
  begin
    S := Format('Stopped (configured port %d)', [AppSettings.GetInt('mcp.port')]);
    if MCPLastStartError <> '' then S := S + '  |  start failed: ' + MCPLastStartError;
    McpLabel.Caption := S;
    ToggleButton.Caption := 'Start MCP server';
    ToggleButton.Primary := True;
  end;
  S := 'read';
  if Core.WorkspaceTiers <> [] then S := S + ', ' + TierList(Core.WorkspaceTiers);
  if AccessSummary <> '' then S := S + '  |  ' + AccessSummary;
  if AutoApprovalIndicator <> '' then S := S + '  |  ' + AutoApprovalIndicator;
  PermLabel.Caption := 'Permissions: ' + S + '  |  bookmarks ' + IntToStr(Core.BookmarkCount) +
    '  |  snapshots ' + IntToStr(Core.SnapshotCount);
  if Core.Revision = FShownRevision then Exit;
  FShownRevision := Core.Revision;
  Arr := Core.AuditPage(0, 12, '');
  try
    SetLength(Rows, Arr.Count);
    for I := 0 to Arr.Count - 1 do
    begin
      O := Arr.Objects[I];
      Rows[I] := ListRow(O.Get('seq', Int64(0)), [O.Get('time', ''), O.Get('client', ''), O.Get('tool', ''),
        O.Get('status', ''), O.Get('summary', '')]);
    end;
    UpdateList(ActivityList, Rows);
  finally
    Arr.Free;
  end;
end;

procedure TDashboardForm.ToggleClick(Sender: TObject);
var
  Err: string;
begin
  if IsMCPServerRunning then
    StopMCPServer
  else
    StartMCPServer(Word(AppSettings.GetInt('mcp.port')), Err);   // Tick shows a failure
  Tick(nil);
end;

procedure TDashboardForm.ManagerClick(Sender: TObject);
begin
  ShowMCPManager;
end;

procedure TDashboardForm.PEClick(Sender: TObject);
begin
  ShowStaticPEAnalyzer;
end;

procedure TDashboardForm.SettingsClick(Sender: TObject);
begin
  ShowRageSettings;
  ApplySettings;
end;

procedure TDashboardForm.DocsClick(Sender: TObject);
begin
  OpenURL(RAGE_DOCS_URL);
end;

procedure TDashboardForm.FolderClick(Sender: TObject);
begin
  ForceDirectories(ExtractFileDir(AppSettings.Path));
  OpenDocument(ExtractFileDir(AppSettings.Path));
end;

procedure TDashboardForm.PaletteClick(Sender: TObject);
begin
  if Assigned(DashboardOpenPalette) then DashboardOpenPalette(Self);
end;

procedure TDashboardForm.CloseClick(Sender: TObject);
begin
  Close;
end;

procedure ShowDashboard;
begin
  if Instance = nil then Instance := TDashboardForm.Create(Application);
  Instance.Show;
  Instance.BringToFront;
end;

procedure DashboardSettingsApplied;
begin
  if Instance <> nil then Instance.ApplySettings;
end;

end.
