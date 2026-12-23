unit ragewidgetset;

{ Takes the place of the LCL unit Interfaces: the same Windows widgetset, with
  the program's own message boxes. MessageDlg, ShowMessage, QuestionDlg,
  Application.MessageBox and LCLIntf.MessageBox all end up in these three
  methods. Owner window, caption, buttons, default and Escape results are chosen
  as the LCL's widgetset chooses them; only the window that shows them differs,
  and in light mode not even that. }

{$mode objfpc}{$H+}

interface

uses
  {$IFnDEF DisableUTF8RTL}
  LazUTF8,
  {$ENDIF}
  InterfaceBase;

implementation

uses
  Windows, Forms, Controls, Dialogs, Buttons, LCLType, Win32Int, Win32WSDialogs, ragemsgbox;

type
  TRageWidgetSet = class(TWin32WidgetSet)
  private
    function Show(const DialogCaption, DialogMessage: string; DialogType: LongInt;
      const Choices: TRageBoxButtons; DefaultIndex: integer): PtrInt;
  public
    function AskUser(const DialogCaption, DialogMessage: string; DialogType: LongInt;
      Buttons: TDialogButtons; HelpCtx: Longint): LongInt; override;
    function PromptUser(const DialogCaption, DialogMessage: String; DialogType: longint;
      Buttons: PLongint; ButtonCount, DefaultIndex, EscapeResult: Longint): Longint; override;
    function MessageBox(hWnd: LCLType.HWND; lpText, lpCaption: PChar; uType: Cardinal): Integer; override;
  end;

function TRageWidgetSet.Show(const DialogCaption, DialogMessage: string; DialogType: LongInt;
  const Choices: TRageBoxButtons; DefaultIndex: integer): PtrInt;
var
  owner: Windows.HWND;
  caption: string;
  icon: TRageBoxIcon;
  state: TApplicationState;
begin
  if Assigned(Screen.ActiveCustomForm) then
    owner := Screen.ActiveCustomForm.Handle
  else
  if Assigned(Application.MainForm) then
    owner := Application.MainFormHandle
  else
    owner := AppHandle;

  if DialogCaption <> '' then
    caption := DialogCaption
  else
  case DialogType of
    idDialogConfirm,
    idDialogInfo,
    idDialogWarning,
    idDialogError: caption := GetDialogCaption(DialogType);
  else
    caption := Application.Title;
  end;

  case DialogType of
    idDialogConfirm: icon := biQuestion;
    idDialogInfo: icon := biInfo;
    idDialogWarning: icon := biWarning;
    idDialogError: icon := biError;
    idDialogShield: icon := biShield;
  else
    icon := biNone;
  end;

  state := SaveApplicationState;
  try
    result := RageBox(owner, UTF8ToUTF16(caption), UTF8ToUTF16(DialogMessage), icon, Choices,
      DefaultIndex, true, false, false);
  finally
    RestoreApplicationState(state);
  end;
end;

function TRageWidgetSet.AskUser(const DialogCaption, DialogMessage: string; DialogType: LongInt;
  Buttons: TDialogButtons; HelpCtx: Longint): LongInt;
var
  choices: TRageBoxButtons;
  i, default: integer;
  r: PtrInt;
begin
  r := -1;
  if RageBoxThemed and (Buttons.Count > 0) then
  begin
    choices := nil;
    SetLength(choices, Buttons.Count);
    default := -1;
    for i := 0 to Buttons.Count - 1 do
    begin
      choices[i].Value := Buttons[i].ModalResult;
      choices[i].Caption := UTF8ToUTF16(Buttons[i].Caption);
      if (default < 0) and Assigned(Buttons.DefaultButton) and
         (Buttons[i].ModalResult = Buttons.DefaultButton.ModalResult) then
        default := i;
    end;
    r := Show(DialogCaption, DialogMessage, DialogType, choices, default);
  end;

  if r < 0 then
    exit(inherited AskUser(DialogCaption, DialogMessage, DialogType, Buttons, HelpCtx));

  if r = IDCANCEL then
  begin
    if Assigned(Buttons.CancelButton) then
      r := Buttons.CancelButton.ModalResult
    else
      r := mrCancel;
  end;
  result := r;
end;

function TRageWidgetSet.PromptUser(const DialogCaption, DialogMessage: String; DialogType: longint;
  Buttons: PLongint; ButtonCount, DefaultIndex, EscapeResult: Longint): Longint;
var
  choices: TRageBoxButtons;
  i: integer;
  r: PtrInt;
begin
  r := -1;
  if RageBoxThemed and (ButtonCount > 0) then
  begin
    choices := nil;
    SetLength(choices, ButtonCount);
    for i := 0 to ButtonCount - 1 do
    begin
      choices[i].Value := Buttons[i];
      choices[i].Caption := UTF8ToUTF16(GetButtonCaption(Buttons[i]));
    end;
    r := Show(DialogCaption, DialogMessage, DialogType, choices, DefaultIndex);
  end;

  if r < 0 then
    exit(inherited PromptUser(DialogCaption, DialogMessage, DialogType, Buttons, ButtonCount,
      DefaultIndex, EscapeResult));

  if r = IDCANCEL then r := EscapeResult;
  result := r;
end;

function TRageWidgetSet.MessageBox(hWnd: LCLType.HWND; lpText, lpCaption: PChar; uType: Cardinal): Integer;
var
  t, c: UnicodeString;
begin
  t := UTF8ToUTF16(string(lpText));
  c := UTF8ToUTF16(string(lpCaption));
  result := RageMessageBox(hWnd, PWideChar(t), PWideChar(c), uType);
end;

initialization
  CreateWidgetset(TRageWidgetSet);

finalization
  FreeWidgetSet;

end.
