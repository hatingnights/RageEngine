unit frmMCPAccess;

{ What the person sees of the access model: the window that asks before an AI client gets a process,
  the same window for allowing it on the process that is already open, revoke and undo, and the
  opt-in auto-approval (its warnings, its indicator, switching it off). Built in code so it needs no
  .lfm. }

{$mode objfpc}{$H+}

interface

{ Shows or closes the question for the pending request. Main thread, from the server's timer. }
procedure PollAccessDialog;
procedure CloseAccessDialog;
{ The person allows AI access on the process open in RageEngine. }
procedure ShowGrantDialog;
procedure RevokeAIAccess;
procedure UndoAIChanges;
{ "AI: inspect, modify -> game.exe", empty without a grant. }
function AccessSummary: string;
{ True while the process is being opened after "Allow". }
function AccessBusy: Boolean;
{ The warning a person accepts before auto-approval (or its script part) goes on. }
function ConfirmAutoApproval(Script: Boolean): Boolean;
{ "AUTO-APPROVE ON" and the like for the status bar, empty while it is off. }
function AutoApprovalIndicator: string;
{ Switches the setting off and saves it. }
procedure DisableAutoApproval;
{ After a revoke suspended it: asks again, then lets it approve again. }
procedure ResumeAutoApprovalAsked;

implementation

uses
  Windows, Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, Dialogs, Graphics,
  mcpcore, mcpaccess, mcpengine, mcpserver, ragesettings, rageapply, ProcessHandlerUnit, NewKernelHandler,
  MainUnit, betterControls, ragetheme;

const
  ALLOW_DELAY_MS = 1500;   // a click meant for something else must not grant access
  DIALOG_WIDTH = 600;

type
  TAccessForm = class(TForm)
  private
    FSerial: Integer;                  // 0: the person grants on the open process
    FTarget: TProcessIdentity;
    FBoxes: array[TMCPTier] of TCheckBox;
    FAllow, FDeny: TButton;
    FTimer: TTimer;
    FShownAt: QWord;
    FNextTop: Integer;
    FAnswered: Boolean;
    procedure Place(C: TControl; Space: Integer);
    function AddText(const S: string; Bold: Boolean = False): TLabel;
    procedure AddBox(T: TMCPTier; Checked: Boolean);
    function Chosen: TMCPTiers;
    procedure UpdateAllow(Sender: TObject);
    procedure AllowClick(Sender: TObject);
    procedure DenyClick(Sender: TObject);
    procedure Closed(Sender: TObject; var CloseAction: TCloseAction);
  protected
    procedure DestroyWnd; override;
  public
    constructor CreateAsking(AOwner: TComponent; Serial: Integer; const Target: TProcessIdentity;
      const Title, Heading: string; const Lines: array of string; Offered, Preselected: TMCPTiers;
      const AllowText, DenyText: string);
  end;

var
  Question: TAccessForm = nil;
  Opening: Boolean = False;

function TierText(T: TMCPTier): string;
begin
  case T of
    mtAnalyze: Result := 'analyze: read program files on this PC to analyse them';
    mtWriteWorkspace: Result := 'write_workspace: create bookmarks and snapshots';
    mtInspect: Result := 'inspect: read this process (memory, code, searches)';
    mtModify: Result := 'modify: change values and the address table, freeze values';
    mtControl: Result := 'control: change code and use the debugger. Runs code inside this process, ' +
      'which can do anything your Windows account can';
    mtScript: Result := 'script: run Lua. FULL ACCESS TO THIS PC, not limited to this process';
  else
    Result := TierName(T);
  end;
end;

{ Windows destroys the windows a window owns together with it, and the LCL makes a dialog that is
  opened while this window is the active one (Settings, a message box, an error) its owned window.
  This window goes away by itself when the request is withdrawn, or right after "Allow": the dialog
  would vanish with it and leave every other window disabled. So what it owns is handed to the main
  window before it is destroyed. }
function HandOver(Window: HWND; From: LPARAM): BOOL; stdcall;
var
  Main: HWND;
begin
  Result := True;
  if (GetWindow(Window, GW_OWNER) <> HWND(From)) or not IsWindowVisible(Window) then Exit;
  Main := 0;
  if (Application.MainForm <> nil) and Application.MainForm.HandleAllocated then Main := Application.MainForm.Handle;
  SetWindowLongPtr(Window, GWL_HWNDPARENT, Main);
  // it took the topmost style from this window; it keeps it only if the main window has it
  if (Main = 0) or (GetWindowLong(Main, GWL_EXSTYLE) and WS_EX_TOPMOST = 0) then
    SetWindowPos(Window, HWND_NOTOPMOST, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
end;

procedure TAccessForm.DestroyWnd;
begin
  if HandleAllocated then EnumThreadWindows(GetCurrentThreadId, @HandOver, LPARAM(Handle));
  inherited DestroyWnd;
end;

procedure TAccessForm.Place(C: TControl; Space: Integer);
begin
  C.Parent := Self;
  C.Top := FNextTop;
  Inc(FNextTop, 1000);
  C.Align := alTop;
  C.BorderSpacing.Left := RageScale(16);
  C.BorderSpacing.Right := RageScale(16);
  C.BorderSpacing.Top := RageScale(Space);
end;

function TAccessForm.AddText(const S: string; Bold: Boolean): TLabel;
var
  L: TLabel;
begin
  L := TLabel.Create(Self);
  Place(L, 8);
  L.ShowAccelChar := False;    // names and reasons come from outside
  L.WordWrap := True;
  L.AutoSize := True;
  L.Constraints.MaxWidth := RageScale(DIALOG_WIDTH - 32);
  if Bold then L.Font.Style := [fsBold];
  L.Caption := S;
  Result := L;
end;

procedure TAccessForm.AddBox(T: TMCPTier; Checked: Boolean);
var
  B: TCheckBox;
begin
  B := TCheckBox.Create(Self);
  Place(B, 6);
  B.Caption := TierText(T);
  B.Checked := Checked;
  B.OnChange := @UpdateAllow;
  FBoxes[T] := B;
end;

constructor TAccessForm.CreateAsking(AOwner: TComponent; Serial: Integer; const Target: TProcessIdentity;
  const Title, Heading: string; const Lines: array of string; Offered, Preselected: TMCPTiers;
  const AllowText, DenyText: string);
var
  I: Integer;
  T: TMCPTier;
  Bar: TPanel;
begin
  inherited CreateNew(AOwner);
  FSerial := Serial;
  FTarget := Target;
  Caption := Title;
  BorderStyle := bsDialog;
  FormStyle := fsSystemStayOnTop;
  Position := poScreenCenter;
  Width := RageScale(DIALOG_WIDTH);
  Constraints.MinWidth := RageScale(DIALOG_WIDTH);
  AutoSize := True;
  OnClose := @Closed;

  AddText(Heading, True).Font.Size := 10;
  for I := 0 to High(Lines) do AddText(Lines[I]);
  AddText('Allow:', True);
  for T := Low(TMCPTier) to High(TMCPTier) do
    if T in Offered then AddBox(T, T in Preselected);
  AddText('Access ends when you revoke it (MCP menu or status bar), when the process closes, when you ' +
    'open another process, or when the server stops.').Font.Color := rtTextMuted;

  Bar := TPanel.Create(Self);
  Place(Bar, 10);
  Bar.BevelOuter := bvNone;
  Bar.Height := RageScale(40);
  Bar.BorderSpacing.Bottom := RageScale(12);
  FDeny := TButton.Create(Self);
  FDeny.Parent := Bar;
  FDeny.Caption := DenyText;
  FDeny.SetBounds(RageScale(DIALOG_WIDTH - 32 - 120), RageScale(8), RageScale(120), RageScale(28));
  FDeny.Default := True;
  FDeny.Cancel := True;
  FDeny.OnClick := @DenyClick;
  FAllow := TButton.Create(Self);
  FAllow.Parent := Bar;
  FAllow.Caption := AllowText;
  FAllow.SetBounds(RageScale(DIALOG_WIDTH - 32 - 120 - 8 - 140), RageScale(8), RageScale(140), RageScale(28));
  FAllow.OnClick := @AllowClick;
  ActiveControl := FDeny;

  FShownAt := GetTickCount64;
  FTimer := TTimer.Create(Self);
  FTimer.Interval := 200;
  FTimer.OnTimer := @UpdateAllow;
  UpdateAllow(nil);
end;

function TAccessForm.Chosen: TMCPTiers;
var
  T: TMCPTier;
begin
  Result := [];
  for T := Low(TMCPTier) to High(TMCPTier) do
    if (FBoxes[T] <> nil) and FBoxes[T].Checked then Include(Result, T);
end;

procedure TAccessForm.UpdateAllow(Sender: TObject);
var
  T: TMCPTier;
  Ready: Boolean;
begin
  // a question of the client appears by itself: a click meant for something else can neither tick a
  // level nor allow it
  Ready := (FSerial = 0) or (GetTickCount64 - FShownAt >= ALLOW_DELAY_MS);
  for T := Low(TMCPTier) to High(TMCPTier) do
    if FBoxes[T] <> nil then FBoxes[T].Enabled := Ready;
  if FAllow <> nil then FAllow.Enabled := Ready and (Chosen <> []);
end;

{ Gives the access, for the button (Serial 0: the person, on the open process) and for
  auto-approval. Returns what went wrong. }
function Approve(Serial: Integer; const Target: TProcessIdentity; Tiers: TMCPTiers;
  Automatic: Boolean): string;
var
  Err: string;
begin
  Result := '';
  // the grant first: it ends an older one while that process is still open; then open the new one
  Opening := True;
  try
    try
      if Serial <> 0 then Access.Answer(Serial, Tiers, Automatic)
      else Access.Grant(Target, Tiers, 'person');
      Err := '';
      if (Tiers * PROCESS_TIERS <> []) and Access.Active and SameProcess(Access.Target, Target)
        and not OpenTarget(Target.PID, Err) then
      begin
        Access.Revoke('the process could not be opened');
        Result := Err;
      end;
    except
      on E: Exception do Result := E.Message;
    end;
  finally
    Opening := False;
  end;
end;

procedure TAccessForm.AllowClick(Sender: TObject);
var
  Tiers: TMCPTiers;
  Err: string;
begin
  Tiers := Chosen;
  if (Tiers = []) or ((FSerial <> 0) and (GetTickCount64 - FShownAt < ALLOW_DELAY_MS)) then Exit;
  FAnswered := True;
  Err := Approve(FSerial, FTarget, Tiers, False);
  Close;
  if Err <> '' then ShowMessage(Err);
end;

procedure TAccessForm.DenyClick(Sender: TObject);
begin
  Close;
end;

procedure TAccessForm.Closed(Sender: TObject; var CloseAction: TCloseAction);
begin
  // every way of closing it without "Allow" is a refusal
  if (FSerial <> 0) and not FAnswered then
  begin
    FAnswered := True;
    Access.Answer(FSerial, []);
  end;
  CloseAction := caFree;
  if Question = Self then Question := nil;
end;

procedure CloseAccessDialog;
var
  F: TAccessForm;
begin
  F := Question;
  if F = nil then Exit;
  Question := nil;
  F.FAnswered := True;    // the request is gone: closing is not a refusal
  F.Close;
end;

var
  Appearing: TForm = nil;        // the window that must not be activated while it is shown
  ActivationHook: HHOOK = 0;

function RefuseActivation(Code: LongInt; W: WPARAM; L: LPARAM): LRESULT; stdcall;
begin
  if (Code = HCBT_ACTIVATE) and (Appearing <> nil) and Appearing.HandleAllocated and (HWND(W) = Appearing.Handle) then
    Exit(1);
  Result := CallNextHookEx(ActivationHook, Code, W, L);
end;

{ The window appears on top and flashes but is never activated, not even for a moment: the keyboard
  stays where it was, so a key meant for something else cannot answer it, and a dialog opened
  afterwards does not become its owned window. A click on it activates it as usual. }
procedure ShowWithoutStealingFocus(F: TForm);
var
  Flash: TFlashWInfo;
begin
  Appearing := F;
  ActivationHook := SetWindowsHookEx(WH_CBT, @RefuseActivation, 0, GetCurrentThreadId);
  try
    F.Show;
  finally
    if ActivationHook <> 0 then UnhookWindowsHookEx(ActivationHook);
    ActivationHook := 0;
    Appearing := nil;
  end;
  SetWindowPos(F.Handle, HWND_TOPMOST, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOACTIVATE);
  FillChar(Flash, SizeOf(Flash), 0);
  Flash.cbSize := SizeOf(Flash);
  Flash.hwnd := F.Handle;
  Flash.dwFlags := FLASHW_ALL or FLASHW_TIMERNOFG;
  Flash.uCount := 5;
  FlashWindowEx(@Flash);
end;

function ProcessLines(const T: TProcessIdentity): string;
begin
  Result := 'Process: ' + T.Name + '  (PID ' + IntToStr(T.PID) + ')';
  if T.Path <> '' then Result := Result + LineEnding + T.Path;
end;

procedure PollAccessDialog;
var
  R: TAccessRequest;
  Lines: array of string;
  N: Integer;
  Auto: TMCPTiers;
  Err: string;
begin
  if Opening or (Access = nil) then Exit;
  if not Access.PendingRequest(R) then
  begin
    CloseAccessDialog;
    Exit;
  end;
  if (Question <> nil) and (Question.FSerial = R.Serial) then Exit;
  if Application.ModalLevel > 0 then Exit;    // shown once the other dialog is closed
  CloseAccessDialog;
  Auto := Access.AutoTiers(R);
  if Auto <> [] then
  begin
    // not in the middle of the person's own scan: opening another process would pull it from under them
    if (R.Target.PID <> 0) and (R.Target.PID <> ProcessHandler.processid) and MainForm.ProgressBar.Visible then Exit;
    // no window and no message box: a failure goes to the log and to the client
    Err := Approve(R.Serial, R.Target, Auto, True);
    if Err <> '' then Core.Log('auto', 'access', 'error', Err, 0, R.Target.Name);
    Exit;
  end;
  SetLength(Lines, 3);
  Lines[0] := 'Client (the name it gave itself): "' + R.Client + '"';
  Lines[1] := 'Reason it gave: "' + R.Reason + '"';
  N := 2;
  if R.Target.PID <> 0 then
  begin
    Lines[N] := ProcessLines(R.Target);
    Inc(N);
  end;
  SetLength(Lines, N);
  Question := TAccessForm.CreateAsking(Application, R.Serial, R.Target, 'RageEngine | AI access request',
    'An AI client asks for access. Allow it only if you asked for this.', Lines, R.Tiers,
    R.Tiers - [mtControl, mtScript], 'Allow selected', 'Deny');
  ShowWithoutStealingFocus(Question);
end;

procedure ShowGrantDialog;
var
  T: TProcessIdentity;
  Err, Why: string;
  F: TAccessForm;
begin
  if not IsMCPServerRunning then
  begin
    ShowMessage('Start the MCP server first.');
    Exit;
  end;
  if (ProcessHandler.processid = 0) or (processhandle = 0) then
  begin
    ShowMessage('Open a process first.');
    Exit;
  end;
  if not QueryIdentity(ProcessHandler.processid, T, Err) then
  begin
    ShowMessage(Err);
    Exit;
  end;
  if IsProtectedProcess(T, Why) then
  begin
    ShowMessage('AI access to ' + T.Name + ' is never granted: ' + Why);
    Exit;
  end;
  F := TAccessForm.CreateAsking(Application, 0, T, 'RageEngine | Allow AI access',
    'Let AI clients connected to the MCP server work on this process?', [ProcessLines(T)],
    PROCESS_TIERS, [mtInspect], 'Allow', 'Cancel');
  F.ShowModal;    // frees itself
end;

procedure RevokeAIAccess;
begin
  RevokeMCPPermissions;
  Core.Log('person', 'revoke_all', 'ok', 'all AI access revoked', 0);
end;

procedure UndoAIChanges;
var
  Done, Failed: Integer;
  Report: string;
begin
  if PendingChangeCount = 0 then
  begin
    ShowMessage('There are no AI changes to undo.');
    Exit;
  end;
  if MessageDlg('Undo ' + IntToStr(PendingChangeCount) + ' changes made by AI clients?' + LineEnding +
    'Values, patches, scripts and table entries go back to what they were.', mtConfirmation,
    [mbYes, mbNo], 0) <> mrYes then Exit;
  UndoAllChanges(Done, Failed, Report);
  if Failed = 0 then ShowMessage(IntToStr(Done) + ' changes undone.')
  else ShowMessage(IntToStr(Done) + ' changes undone, ' + IntToStr(Failed) + ' could not be:' + LineEnding + Report);
end;

function ConfirmAutoApproval(Script: Boolean): Boolean;
var
  Text: string;
begin
  if Script then
    Text := 'Also auto-approve the "script" level?' + LineEnding + LineEnding +
      '"script" runs Cheat Engine Lua: full access to this PC, not limited to one process. With this on, ' +
      'any AI client that holds the server token gets it without asking you.'
  else
    Text := 'Turn on auto-approval of AI access requests?' + LineEnding + LineEnding +
      'Any AI client that holds the server token will be able to attach to any process that is not ' +
      'protected, browsers and password managers included, and read or change it without asking you.';
  Text := Text + LineEnding + LineEnding + 'It stays on until you switch it off. Revoking access suspends it.';
  Result := MessageDlg(Text, mtWarning, [mbYes, mbNo], 0, mbNo) = mrYes;
end;

function AutoApprovalIndicator: string;
var
  State: string;
begin
  Result := '';
  if Access = nil then Exit;
  State := Access.AutoApprovalState;
  if State = 'on' then Result := 'Auto-approve ON (click to stop)'
  else if State = 'on_with_script' then Result := 'Auto-approve ON + script (click to stop)'
  else if State = 'suspended' then Result := 'Auto-approve suspended';
end;

procedure DisableAutoApproval;
var
  Err: string;
begin
  AppSettings.SetValue('mcp.auto_approve', 'false', Err);
  AppSettings.SetValue('mcp.auto_approve_script', 'false', Err);
  ApplyRageSettings;
  Core.Log('person', 'auto_approval', 'ok', 'switched off', 0);
  if not AppSettings.Save(Err) then
    ShowMessage('Auto-approval is off now, but the setting could not be saved: ' + Err);
end;

procedure ResumeAutoApprovalAsked;
begin
  if Access.AutoApprovalState <> 'suspended' then Exit;
  if not ConfirmAutoApproval(False) then Exit;
  if AppSettings.GetBool('mcp.auto_approve_script') and not ConfirmAutoApproval(True) then
  begin
    DisableAutoApproval;    // the person does not want what is set: nothing is approved by itself
    Exit;
  end;
  Access.ResumeAutoApproval;
  Core.Log('person', 'auto_approval', 'ok', 'resumed', 0);
end;

function AccessSummary: string;
begin
  Result := '';
  if (Access <> nil) and Access.Active then
    Result := 'AI: ' + TierList(Access.Tiers) + ' -> ' + Access.Target.Name;
end;

function AccessBusy: Boolean;
begin
  Result := Opening;
end;

end.
