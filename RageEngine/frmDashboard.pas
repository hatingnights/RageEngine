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

implementation

uses
  Forms, Controls, StdCtrls, ExtCtrls, ComCtrls, Graphics, LCLIntf, fpjson,
  mcpcore, mcpserver, ragesettings, rageversion, rageapply,
  frmMCPManager, frmStaticPE, frmRageSettings, betterControls;

type
  TDashboardForm = class(TForm)
  private
    EngineLabel, ProcessLabel, McpLabel, PermLabel: TLabel;
    ActivityList: TListView;
    Refresher: TTimer;
    ToggleButton: TButton;
    procedure Tick(Sender: TObject);
    procedure ToggleClick(Sender: TObject);
    procedure ManagerClick(Sender: TObject);
    procedure PEClick(Sender: TObject);
    procedure SettingsClick(Sender: TObject);
    procedure DocsClick(Sender: TObject);
    procedure FolderClick(Sender: TObject);
    procedure PaletteClick(Sender: TObject);
    procedure CloseClick(Sender: TObject);
    function Heading(const Cap: string; Y: Integer): TLabel;
    function Line(Y: Integer): TLabel;
    procedure Btn(const Cap: string; X, Y, W: Integer; H: TNotifyEvent);
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  Instance: TDashboardForm = nil;

function TDashboardForm.Heading(const Cap: string; Y: Integer): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(20, Y, 600, 20);
  Result.Caption := Cap;
  Result.Font.Style := [fsBold];
  Result.Font.Color := $00006EF8; // Rage accent
end;

function TDashboardForm.Line(Y: Integer): TLabel;
begin
  Result := TLabel.Create(Self);
  Result.Parent := Self;
  Result.SetBounds(36, Y, 700, 20);
  Result.Anchors := [akLeft, akTop, akRight];
end;

procedure TDashboardForm.Btn(const Cap: string; X, Y, W: Integer; H: TNotifyEvent);
var
  B: TButton;
begin
  B := TButton.Create(Self);
  B.Parent := Self;
  B.SetBounds(X, Y, W, 28);
  B.Caption := Cap;
  B.OnClick := H;
  if Cap = 'Start MCP server' then ToggleButton := B;
end;

constructor TDashboardForm.Create(AOwner: TComponent);
var
  C: TListColumn;
  Bar: TPanel;
  B: TButton;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine | Dashboard';
  Position := poMainFormCenter;
  Width := 800;
  Height := 600;
  Constraints.MinWidth := 640;
  Constraints.MinHeight := 480;

  Heading('Engine', 14);
  EngineLabel := Line(38);
  Heading('Attached process', 68);
  ProcessLabel := Line(92);
  Heading('MCP server', 122);
  McpLabel := Line(146);
  PermLabel := Line(168);

  Heading('Quick actions', 202);
  Btn('Start MCP server', 36, 228, 150, @ToggleClick);
  Btn('MCP Manager', 194, 228, 120, @ManagerClick);
  Btn('PE Analyzer', 322, 228, 110, @PEClick);
  Btn('Settings', 440, 228, 90, @SettingsClick);
  Btn('Command palette', 538, 228, 130, @PaletteClick);
  Btn('Documentation', 36, 262, 120, @DocsClick);
  Btn('Settings folder', 164, 262, 120, @FolderClick);

  Heading('Recent MCP activity', 306);
  Bar := TPanel.Create(Self);
  Bar.Parent := Self;
  Bar.Align := alBottom;
  Bar.Height := 37;
  Bar.BevelOuter := bvNone;
  B := TButton.Create(Self);
  B.Parent := Bar;
  B.Caption := 'Close';
  B.Anchors := [akTop, akRight];
  B.SetBounds(Bar.Width - 91, 6, 80, 25);
  B.OnClick := @CloseClick;

  ActivityList := TListView.Create(Self);
  ActivityList.Parent := Self;
  ActivityList.SetBounds(20, 330, Width - 40, Height - 330 - 50);
  ActivityList.Anchors := [akLeft, akTop, akRight, akBottom];
  ActivityList.ViewStyle := vsReport;
  ActivityList.ReadOnly := True;
  ActivityList.RowSelect := True;
  C := ActivityList.Columns.Add; C.Caption := 'Time'; C.Width := 140;
  C := ActivityList.Columns.Add; C.Caption := 'Client'; C.Width := 100;
  C := ActivityList.Columns.Add; C.Caption := 'Tool'; C.Width := 160;
  C := ActivityList.Columns.Add; C.Caption := 'Status'; C.Width := 70;
  C := ActivityList.Columns.Add; C.Caption := 'Summary'; C.Width := 260;

  Refresher := TTimer.Create(Self);
  Refresher.Interval := Integer(AppSettings.GetInt('performance.refresh_ms'));
  Refresher.OnTimer := @Tick;
  Tick(nil);
end;

procedure TDashboardForm.Tick(Sender: TObject);
var
  Arr: TJSONArray;
  I: Integer;
  O: TJSONObject;
  It: TListItem;
  P: TMCPPermissions;
  S: string;
begin
  EngineLabel.Caption := 'RageEngine ' + RAGE_VERSION + '  |  MCP API ' + MCP_API_VERSION +
    '  |  settings: ' + AppSettings.Path;
  if Assigned(DashboardProcessText) then ProcessLabel.Caption := DashboardProcessText()
  else ProcessLabel.Caption := 'unknown';
  if IsMCPServerRunning then
  begin
    McpLabel.Caption := Format('Running on 127.0.0.1:%d  |  session %s  |  uptime %d s  |  calls logged %d',
      [GetMCPPort, Core.Session, Core.Uptime, Core.AuditCount]);
    ToggleButton.Caption := 'Stop MCP server';
  end
  else
  begin
    McpLabel.Caption := Format('Stopped (configured port %d)', [AppSettings.GetInt('mcp.port')]);
    ToggleButton.Caption := 'Start MCP server';
  end;
  P := Core.GetPermissions;
  S := 'read';
  if mpAnalyze in P then S := S + ', analyze';
  if mpWriteWorkspace in P then S := S + ', write_workspace';
  PermLabel.Caption := 'Permissions: ' + S + '  |  bookmarks ' + IntToStr(Core.BookmarkCount) +
    '  |  snapshots ' + IntToStr(Core.SnapshotCount);
  Arr := Core.AuditPage(0, 12, '');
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
        It.SubItems.Add(O.Get('summary', ''));
      end;
    finally
      ActivityList.Items.EndUpdate;
    end;
  finally
    Arr.Free;
  end;
end;

procedure TDashboardForm.ToggleClick(Sender: TObject);
begin
  if IsMCPServerRunning then
    StopMCPServer
  else if not StartMCPServer(Word(AppSettings.GetInt('mcp.port'))) then
    Caption := 'RageEngine | Dashboard (MCP start failed: port in use?)';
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
  Refresher.Interval := Integer(AppSettings.GetInt('performance.refresh_ms'));
  Tick(nil);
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

end.
