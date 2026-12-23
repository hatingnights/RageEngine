unit ragemsgbox;

{ Message boxes in the program's colours.

  The window is a real Windows dialog (class #32770) holding ordinary static and
  button controls, so the keyboard (Enter, Escape, Tab, the arrows, the
  accelerator letters, Ctrl+C), the close button, automation tools and the live
  tests treat it like the system's message box. Only the painting is ours. Like
  the system's it runs its own message loop and can be shown from any thread.

  In light mode the system's own box is used. }

{$mode objfpc}{$H+}

interface

uses
  windows;

type
  TRageBoxIcon = (biNone, biInfo, biWarning, biError, biQuestion, biShield);
  TRageBoxButton = record
    Value: PtrInt;
    Caption: UnicodeString;
  end;
  TRageBoxButtons = array of TRageBoxButton;

// true while the dark theme is in use: only then are the boxes ours
function RageBoxThemed: boolean;

// the Value of the button pressed, IDCANCEL for Escape or the close button, -1 if there is no window.
// PlainLetters: an accelerator letter works without Alt, as in MessageBox and unlike a task dialog
function RageBox(Owner: HWND; const Title, Text: UnicodeString; Icon: TRageBoxIcon;
  const Buttons: TRageBoxButtons; DefaultIndex: integer; Closable, TopMost, PlainLetters: boolean): PtrInt;

// parameters and results of the Windows function
function RageMessageBox(Wnd: HWND; Text, Caption: PWideChar; Flags: UINT): integer;

// stand in for the Windows calls of the program's own code; the text is UTF-8 or ANSI
function MessageBox(Wnd: HWND; Text, Caption: PAnsiChar; Flags: UINT): integer;
function MessageBoxA(Wnd: HWND; Text, Caption: PAnsiChar; Flags: UINT): integer;

implementation

uses
  // nothing of the LCL's forms here: ragewidgetset needs this unit before the widgetset exists
  sysutils, messages, multimon, graphics, ragetheme, ragenc, ragetoolicons;

const
  FIRST_PRESSED = 1000;     // EndDialog result for the button with index 0
  TEXT_ID = 200;
  BUTTON_SUBCLASS = $52424F58;

type
  PBox = ^TBox;
  TBox = record
    Title, Text: UnicodeString;
    Icon: TRageBoxIcon;
    Buttons: TRageBoxButtons;
    Ids: array of integer;           // control id of each button
    DefaultIndex: integer;
    Closable: boolean;
    PlainLetters: boolean;
    Owner: HWND;
    Font: HFONT;
    BodyBrush, BandBrush: HBRUSH;
    BandTop: integer;
    IconLeft, IconTop, IconSize: integer;
  end;

  TTemplate = packed record
    style, exstyle: DWORD;
    cdit: Word;
    x, y, cx, cy: SmallInt;
    menu, windowclass, title: Word;
  end;

  TCustomDrawInfo = record
    hdr: record
      hwndFrom: HWND;
      idFrom: UINT_PTR;
      code: UINT;
    end;
    dwDrawStage: DWORD;
    hdc: HDC;
    rc: TRect;
    dwItemSpec: DWORD_PTR;
    uItemState: UINT;
    lItemlParam: LPARAM;
  end;
  PCustomDrawInfo = ^TCustomDrawInfo;

var
  ButtonProcAddress: TRageSubclassProc;

function DialogBoxIndirectParamW(instance: HINST; template: Pointer; parent: HWND; proc: Pointer; param: LPARAM): PtrInt;
  stdcall; external 'user32.dll' name 'DialogBoxIndirectParamW';

function DwmSetWindowAttribute(wnd: HWND; attribute: DWORD; value: Pointer; size: DWORD): HRESULT;
  stdcall; external 'dwmapi.dll' name 'DwmSetWindowAttribute';

function SetWindowTheme(wnd: HWND; appname, idlist: PWideChar): HRESULT; stdcall; external 'uxtheme.dll' name 'SetWindowTheme';

function RageBoxThemed: boolean;
begin
  result := RageDark;
end;

procedure DarkTitle(h: HWND);
var
  on_: DWORD;
begin
  on_ := 1;
  // 20 is the documented attribute; Windows 10 1809 to 1909 know it as 19
  if DwmSetWindowAttribute(h, 20, @on_, SizeOf(on_)) <> S_OK then
    DwmSetWindowAttribute(h, 19, @on_, SizeOf(on_));
end;

function Rgb24(c: TColor): COLORREF;
begin
  result := COLORREF(ColorToRGB(c));
end;

procedure Fill(dc: HDC; left, top, right, bottom: integer; color: TColor);
var
  r: TRect;
  b: HBRUSH;
begin
  r.Left := left;
  r.Top := top;
  r.Right := right;
  r.Bottom := bottom;
  b := CreateSolidBrush(Rgb24(color));
  FillRect(dc, r, b);
  DeleteObject(b);
end;

// the text the system's box puts on the clipboard with Ctrl+C
procedure CopyBox(dlg: HWND; box: PBox);
const
  RULE = '---------------------------'#13#10;
var
  s, b: UnicodeString;
  i, j: integer;
  h: HGLOBAL;
  p: PWideChar;
begin
  b := '';
  for i := 0 to High(box^.Buttons) do
  begin
    for j := 1 to Length(box^.Buttons[i].Caption) do
      if box^.Buttons[i].Caption[j] <> '&' then b := b + box^.Buttons[i].Caption[j];
    b := b + '   ';
  end;
  s := RULE + box^.Title + #13#10 + RULE + box^.Text + #13#10 + RULE + b + #13#10 + RULE;

  if not OpenClipboard(dlg) then exit;
  EmptyClipboard;
  h := GlobalAlloc(GMEM_MOVEABLE, (Length(s) + 1) * SizeOf(WideChar));
  if h <> 0 then
  begin
    p := PWideChar(GlobalLock(h));
    Move(PWideChar(s)^, p^, (Length(s) + 1) * SizeOf(WideChar));
    GlobalUnlock(h);
    SetClipboardData(CF_UNICODETEXT, h);
  end;
  CloseClipboard;
end;

function ButtonProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
begin
  if (msg = WM_KEYDOWN) and ((wp = WPARAM(Ord('C'))) or (wp = VK_INSERT)) and (GetKeyState(VK_CONTROL) < 0) then
    CopyBox(GetParent(h), PBox(data));
  if msg = WM_NCDESTROY then
    RemoveWindowSubclass(h, ButtonProcAddress, id);
  result := DefSubclassProc(h, msg, wp, lp);
  // a letter typed while the box comes up must not answer it
  if (msg = WM_GETDLGCODE) and not PBox(data)^.PlainLetters then
    result := result or DLGC_WANTCHARS;
end;

procedure PaintButton(box: PBox; info: PCustomDrawInfo);
var
  h: HWND;
  r, inner: TRect;
  face, border, text: TColor;
  hot, pressed, primary: boolean;
  cues: LRESULT;
  caption: array[0..255] of WideChar;
  old: HGDIOBJ;
  flags: UINT;
  b: HBRUSH;
begin
  h := info^.hdr.hwndFrom;
  r := info^.rc;
  primary := (GetWindowLongW(h, GWL_STYLE) and $F) = BS_DEFPUSHBUTTON;
  hot := (info^.uItemState and $40) <> 0;
  pressed := (info^.uItemState and $1) <> 0;
  cues := SendMessageW(h, $129 {WM_QUERYUISTATE}, 0, 0);

  // the same three looks as the program's own buttons
  if primary then
  begin
    if pressed then face := rtAccentPressed
    else if hot then face := rtAccentHover
    else face := rtAccent;
    border := face;
    text := rtOnAccent;
  end
  else
  begin
    face := rtBgRaised;
    if pressed then face := rtBgInput
    else if hot then face := RageBlend(face, rtText, 18);
    if hot then border := rtTextDisabled else border := rtBorderStrong;
    if GetFocus = h then border := rtAccent;
    text := rtText;
  end;

  Fill(info^.hdc, r.Left, r.Top, r.Right, r.Bottom, border);
  Fill(info^.hdc, r.Left + 1, r.Top + 1, r.Right - 1, r.Bottom - 1, face);

  // keyboard focus on a filled button: a second line inside
  if primary and (GetFocus = h) and ((cues and 1) = 0) then
  begin
    inner := r;
    InflateRect(inner, -2, -2);
    b := CreateSolidBrush(Rgb24(rtOnAccent));
    FrameRect(info^.hdc, inner, b);
    DeleteObject(b);
  end;

  FillChar(caption, SizeOf(caption), 0);
  GetWindowTextW(h, @caption[0], Length(caption));
  old := SelectObject(info^.hdc, box^.Font);
  SetBkMode(info^.hdc, TRANSPARENT);
  SetTextColor(info^.hdc, Rgb24(text));
  flags := DT_CENTER or DT_VCENTER or DT_SINGLELINE;
  if (cues and 2) <> 0 then flags := flags or $00100000; // DT_HIDEPREFIX
  DrawTextW(info^.hdc, @caption[0], -1, r, flags);
  SelectObject(info^.hdc, old);
end;

// the sign of the box, from the masks of ragetoolicons, over the body colour
procedure PaintIcon(dc: HDC; box: PBox);
var
  info: BITMAPINFO;
  pixels: array of DWORD;
  i, size, a: integer;
  mark: TRageMark;
  fore, back: COLORREF;

  function Mix(shift: integer): DWORD;
  begin
    result := DWORD((integer((fore shr shift) and $FF) * a + integer((back shr shift) and $FF) * (255 - a)) div 255);
  end;

begin
  size := box^.IconSize;
  if size = 0 then exit;
  case box^.Icon of
    biWarning: begin mark := rmWarning; fore := Rgb24(rtWarning); end;
    biError: begin mark := rmError; fore := Rgb24(rtDanger); end;
    biQuestion: begin mark := rmQuestion; fore := Rgb24(rtAccent); end;
    biShield: begin mark := rmShield; fore := Rgb24(rtWarning); end;
  else
    mark := rmInfo;
    fore := Rgb24(rtInfo);
  end;
  back := Rgb24(rtBgSurface);

  SetLength(pixels, size * size);
  for i := 0 to size * size - 1 do
  begin
    case size of
      32: a := RageMarks32[mark, i];
      48: a := RageMarks48[mark, i];
    else
      a := RageMarks64[mark, i];
    end;
    // a DIB pixel is $00RRGGBB, a COLORREF $00BBGGRR
    pixels[i] := Mix(16) or (Mix(8) shl 8) or (Mix(0) shl 16);
  end;

  FillChar(info, SizeOf(info), 0);
  info.bmiHeader.biSize := SizeOf(info.bmiHeader);
  info.bmiHeader.biWidth := size;
  info.bmiHeader.biHeight := -size;
  info.bmiHeader.biPlanes := 1;
  info.bmiHeader.biBitCount := 32;
  info.bmiHeader.biCompression := BI_RGB;
  SetDIBitsToDevice(dc, box^.IconLeft, box^.IconTop, size, size, 0, 0, 0, size, @pixels[0], info, DIB_RGB_COLORS);
end;

procedure BuildBox(dlg: HWND; box: PBox);
var
  dc: HDC;
  dpi, pad, textleft, textw, texth, texttop, maxtext, maxheight, clientw, clienth, content: integer;
  buttonh, gap, total, i, j, x, id: integer;
  widths: array of integer;
  work: TRect;
  mi: MONITORINFO;
  near: HWND;
  r: TRect;
  old: HGDIOBJ;
  style, exstyle: DWORD;
  scrolls, taken: boolean;
  control: HWND;
  body: UnicodeString;

  function S(v: integer): integer;
  begin
    result := MulDiv(v, dpi, 96);
  end;

begin
  dc := GetDC(dlg);
  dpi := GetDeviceCaps(dc, LOGPIXELSX);

  box^.Font := CreateFontW(-MulDiv(9, dpi, 72), 0, 0, 0, FW_NORMAL, 0, 0, 0, DEFAULT_CHARSET,
    OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS, 5 {CLEARTYPE_QUALITY}, DEFAULT_PITCH, 'Segoe UI');
  old := SelectObject(dc, box^.Font);

  near := box^.Owner;
  if near = 0 then near := GetActiveWindow;
  if near = 0 then near := dlg;
  FillChar(mi, SizeOf(mi), 0);
  mi.cbSize := SizeOf(mi);
  if GetMonitorInfo(MonitorFromWindow(near, MONITOR_DEFAULTTONEAREST), @mi) then
    work := mi.rcWork
  else
    SystemParametersInfo(SPI_GETWORKAREA, 0, @work, 0);

  pad := S(20);
  box^.IconSize := 0;
  textleft := pad;
  if box^.Icon <> biNone then
  begin
    if dpi < 120 then box^.IconSize := 32
    else if dpi <= 168 then box^.IconSize := 48
    else box^.IconSize := 64;
    textleft := pad + box^.IconSize + S(16);
  end;

  maxtext := S(440);
  if maxtext > work.Right - work.Left - S(140) then maxtext := work.Right - work.Left - S(140);
  r.Left := 0;
  r.Top := 0;
  r.Right := maxtext;
  r.Bottom := 0;
  if box^.Text = '' then
  begin
    textw := 0;
    texth := S(16);
  end
  else
  begin
    DrawTextW(dc, PWideChar(box^.Text), Length(box^.Text), r,
      DT_CALCRECT or DT_WORDBREAK or DT_NOPREFIX or DT_EDITCONTROL or DT_EXPANDTABS);
    textw := r.Right - r.Left;
    texth := r.Bottom - r.Top;
  end;

  maxheight := (work.Bottom - work.Top) * 6 div 10;
  scrolls := texth > maxheight;
  if scrolls then
  begin
    texth := maxheight;
    textw := maxtext + GetSystemMetrics(SM_CXVSCROLL);
  end;

  buttonh := S(28);
  gap := S(8);
  total := 0;
  SetLength(widths, Length(box^.Buttons));
  for i := 0 to High(box^.Buttons) do
  begin
    r.Left := 0;
    r.Top := 0;
    r.Right := 0;
    r.Bottom := 0;
    DrawTextW(dc, PWideChar(box^.Buttons[i].Caption), -1, r, DT_CALCRECT or DT_SINGLELINE);
    widths[i] := r.Right + S(32);
    if widths[i] < S(88) then widths[i] := S(88);
    inc(total, widths[i]);
    if i > 0 then inc(total, gap);
  end;
  SelectObject(dc, old);
  ReleaseDC(dlg, dc);

  clientw := textleft + textw + pad + S(4);
  if clientw < total + S(32) then clientw := total + S(32);
  if clientw < S(340) then clientw := S(340);

  content := texth;
  if content < box^.IconSize then content := box^.IconSize;
  texttop := pad;
  if texth < box^.IconSize then texttop := pad + (box^.IconSize - texth) div 2;
  box^.IconLeft := pad;
  box^.IconTop := pad;
  box^.BandTop := pad + content + pad;
  clienth := box^.BandTop + S(52);

  style := DWORD(GetWindowLongW(dlg, GWL_STYLE));
  exstyle := DWORD(GetWindowLongW(dlg, GWL_EXSTYLE));
  r.Left := 0;
  r.Top := 0;
  r.Right := clientw;
  r.Bottom := clienth;
  AdjustWindowRectEx(r, style, false, exstyle);
  SetWindowPos(dlg, 0,
    work.Left + (work.Right - work.Left - (r.Right - r.Left)) div 2,
    work.Top + (work.Bottom - work.Top - (r.Bottom - r.Top)) div 2,
    r.Right - r.Left, r.Bottom - r.Top, SWP_NOZORDER or SWP_NOACTIVATE);

  if scrolls then
  begin
    body := UTF8Decode(StringReplace(StringReplace(UTF8Encode(box^.Text), #13#10, #10, [rfReplaceAll]),
      #10, #13#10, [rfReplaceAll]));
    control := CreateWindowExW(0, 'EDIT', PWideChar(body),
      WS_CHILD or WS_VISIBLE or WS_VSCROLL or ES_MULTILINE or ES_READONLY,
      textleft, texttop, textw, texth, dlg, HMENU(TEXT_ID), HInstance, nil);
    SetWindowTheme(control, 'DarkMode_Explorer', nil); // its scroll bar is white otherwise
  end
  else
    control := CreateWindowExW(0, 'STATIC', PWideChar(box^.Text),
      WS_CHILD or WS_VISIBLE or WS_GROUP or SS_LEFT or SS_NOPREFIX or $2000 {SS_EDITCONTROL},
      textleft, texttop, textw + S(4), texth, dlg, HMENU(TEXT_ID), HInstance, nil);
  SendMessageW(control, WM_SETFONT, WPARAM(box^.Font), 0);

  SetLength(box^.Ids, Length(box^.Buttons));
  x := clientw - S(16) - total;
  for i := 0 to High(box^.Buttons) do
  begin
    // the control ids of the system's box where they exist: IDOK, IDCANCEL, IDYES...
    id := 100 + i;
    if (box^.Buttons[i].Value > 0) and (box^.Buttons[i].Value < 100) then
    begin
      taken := false;
      for j := 0 to i - 1 do
        if box^.Ids[j] = box^.Buttons[i].Value then taken := true;
      if not taken then id := box^.Buttons[i].Value;
    end;
    box^.Ids[i] := id;

    style := WS_CHILD or WS_VISIBLE or WS_TABSTOP;
    if i = 0 then style := style or WS_GROUP;
    if i = box^.DefaultIndex then style := style or BS_DEFPUSHBUTTON;
    control := CreateWindowExW(0, 'BUTTON', PWideChar(box^.Buttons[i].Caption), style,
      x, box^.BandTop + (S(52) - buttonh) div 2, widths[i], buttonh, dlg, HMENU(PtrUInt(id)), HInstance, nil);
    SendMessageW(control, WM_SETFONT, WPARAM(box^.Font), 0);
    SetWindowSubclass(control, ButtonProcAddress, BUTTON_SUBCLASS, DWORD_PTR(box));
    inc(x, widths[i] + gap);
  end;
end;

function BoxProc(dlg: HWND; msg: UINT; wp: WPARAM; lp: LPARAM): PtrInt; stdcall;
var
  box: PBox;
  dc: HDC;
  r: TRect;
  i, id: integer;
  info: PCustomDrawInfo;
begin
  result := 0;

  if msg = WM_INITDIALOG then
  begin
    box := PBox(lp);
    SetWindowLongPtrW(dlg, GWLP_USERDATA, lp);
    BuildBox(dlg, box);
    SetWindowTextW(dlg, PWideChar(box^.Title));
    DarkTitle(dlg);
    if not box^.Closable then
      EnableMenuItem(GetSystemMenu(dlg, false), SC_CLOSE, MF_BYCOMMAND or MF_GRAYED);
    if (box^.DefaultIndex >= 0) and (box^.DefaultIndex < Length(box^.Ids)) then
    begin
      SendMessageW(dlg, WM_USER + 1 {DM_SETDEFID}, WPARAM(box^.Ids[box^.DefaultIndex]), 0);
      // focuses it the dialog manager's way, which also keeps the default style on one button
      SendMessageW(dlg, WM_NEXTDLGCTL, WPARAM(GetDlgItem(dlg, box^.Ids[box^.DefaultIndex])), 1);
    end;
    case box^.Icon of
      biError: MessageBeep(MB_ICONHAND);
      biWarning: MessageBeep(MB_ICONEXCLAMATION);
      biInfo: MessageBeep(MB_ICONASTERISK);
    end;
    exit(0); // the focus is set already
  end;

  box := PBox(GetWindowLongPtrW(dlg, GWLP_USERDATA));
  if box = nil then exit;

  case msg of
    WM_ERASEBKGND:
      begin
        dc := HDC(wp);
        GetClientRect(dlg, r);
        Fill(dc, 0, 0, r.Right, box^.BandTop, rtBgSurface);
        Fill(dc, 0, box^.BandTop, r.Right, box^.BandTop + 1, rtBorder);
        Fill(dc, 0, box^.BandTop + 1, r.Right, r.Bottom, rtBgRaised);
        PaintIcon(dc, box);
        SetWindowLongPtrW(dlg, 0 {DWLP_MSGRESULT}, 1);
        exit(1);
      end;

    WM_CTLCOLORDLG:
      exit(PtrInt(box^.BodyBrush));

    WM_CTLCOLORSTATIC:
      begin
        SetTextColor(HDC(wp), Rgb24(rtText));
        SetBkColor(HDC(wp), Rgb24(rtBgSurface));
        exit(PtrInt(box^.BodyBrush));
      end;

    WM_CTLCOLORBTN:
      exit(PtrInt(box^.BandBrush));

    WM_NOTIFY:
      begin
        info := PCustomDrawInfo(lp);
        if (info^.hdr.code = UINT(-12) {NM_CUSTOMDRAW}) and (info^.dwDrawStage = 1 {CDDS_PREPAINT}) then
        begin
          PaintButton(box, info);
          SetWindowLongPtrW(dlg, 0 {DWLP_MSGRESULT}, 4 {CDRF_SKIPDEFAULT});
          exit(1);
        end;
      end;

    WM_COMMAND:
      begin
        id := LOWORD(wp);
        for i := 0 to High(box^.Ids) do
          if box^.Ids[i] = id then
          begin
            if HIWORD(wp) = BN_CLICKED then EndDialog(dlg, FIRST_PRESSED + i);
            exit(1);
          end;
        // Escape and the close button
        if (id = IDCANCEL) and box^.Closable then
        begin
          EndDialog(dlg, IDCANCEL);
          exit(1);
        end;
      end;
  end;
end;

function RageBox(Owner: HWND; const Title, Text: UnicodeString; Icon: TRageBoxIcon;
  const Buttons: TRageBoxButtons; DefaultIndex: integer; Closable, TopMost, PlainLetters: boolean): PtrInt;
var
  box: TBox;
  template: TTemplate;
  r: PtrInt;
begin
  box.Title := Title;
  box.Text := Text;
  box.Icon := Icon;
  box.Buttons := Buttons;
  box.Ids := nil;
  box.DefaultIndex := DefaultIndex;
  if (box.DefaultIndex < 0) or (box.DefaultIndex > High(Buttons)) then box.DefaultIndex := 0;
  box.Closable := Closable;
  box.PlainLetters := PlainLetters;
  box.Owner := Owner;
  box.Font := 0;
  box.BandTop := 0;
  box.IconSize := 0;
  box.BodyBrush := CreateSolidBrush(Rgb24(rtBgSurface));
  box.BandBrush := CreateSolidBrush(Rgb24(rtBgRaised));

  FillChar(template, SizeOf(template), 0);
  template.style := WS_POPUP or WS_CAPTION or WS_SYSMENU or $80 {DS_MODALFRAME};
  template.exstyle := WS_EX_DLGMODALFRAME;
  if TopMost then template.exstyle := template.exstyle or WS_EX_TOPMOST;

  r := DialogBoxIndirectParamW(HInstance, @template, Owner, @BoxProc, LPARAM(@box));

  DeleteObject(box.BodyBrush);
  DeleteObject(box.BandBrush);
  if box.Font <> 0 then DeleteObject(box.Font);

  if r = IDCANCEL then
    result := IDCANCEL
  else
  if (r >= FIRST_PRESSED) and (r - FIRST_PRESSED <= High(Buttons)) then
    result := Buttons[r - FIRST_PRESSED].Value
  else
    result := -1;
end;

type
  TButtonText = function(index: UINT): PWideChar; stdcall;

// the captions of the system's box, in the language of Windows
function SystemCaption(index: integer; const fallback: UnicodeString): UnicodeString;
var
  get: TButtonText;
  p: PWideChar;
begin
  result := fallback;
  get := TButtonText(GetProcAddress(GetModuleHandle('user32.dll'), 'MB_GetString'));
  if assigned(get) then
  begin
    p := get(index);
    if (p <> nil) and (p^ <> #0) then result := p;
  end;
end;

function RageMessageBox(Wnd: HWND; Text, Caption: PWideChar; Flags: UINT): integer;
var
  buttons: TRageBoxButtons;
  icon: TRageBoxIcon;
  closable: boolean;
  title, body: UnicodeString;
  r: PtrInt;

  procedure Add(value, stringindex: integer; const fallback: UnicodeString);
  begin
    SetLength(buttons, Length(buttons) + 1);
    buttons[High(buttons)].Value := value;
    buttons[High(buttons)].Caption := SystemCaption(stringindex, fallback);
  end;

begin
  if not RageBoxThemed then
    exit(windows.MessageBoxW(Wnd, Text, Caption, Flags));

  buttons := nil;
  closable := true;
  case Flags and $F of
    MB_OKCANCEL: begin Add(IDOK, 0, 'OK'); Add(IDCANCEL, 1, 'Cancel'); end;
    MB_ABORTRETRYIGNORE:
      begin
        Add(IDABORT, 2, '&Abort'); Add(IDRETRY, 3, '&Retry'); Add(IDIGNORE, 4, '&Ignore');
        closable := false;
      end;
    MB_YESNOCANCEL: begin Add(IDYES, 5, '&Yes'); Add(IDNO, 6, '&No'); Add(IDCANCEL, 1, 'Cancel'); end;
    MB_YESNO:
      begin
        Add(IDYES, 5, '&Yes'); Add(IDNO, 6, '&No');
        closable := false;
      end;
    MB_RETRYCANCEL: begin Add(IDRETRY, 3, '&Retry'); Add(IDCANCEL, 1, 'Cancel'); end;
    6 {MB_CANCELTRYCONTINUE}:
      begin
        Add(IDCANCEL, 1, 'Cancel'); Add(10, 9, '&Try Again'); Add(11, 10, '&Continue');
      end;
  else
    Add(IDOK, 0, 'OK');
  end;

  case Flags and $F0 of
    MB_ICONHAND: icon := biError;
    MB_ICONQUESTION: icon := biQuestion;
    MB_ICONEXCLAMATION: icon := biWarning;
    MB_ICONASTERISK: icon := biInfo;
  else
    icon := biNone;
  end;

  if Caption = nil then title := 'Error' else title := Caption;
  if Text = nil then body := '' else body := Text;

  r := RageBox(Wnd, title, body, icon, buttons, (Flags and $F00) shr 8, closable,
    (Flags and (MB_TOPMOST or MB_SYSTEMMODAL)) <> 0, true);
  if r < 0 then
    exit(windows.MessageBoxW(Wnd, Text, Caption, Flags));
  if (r = IDCANCEL) and ((Flags and $F) = MB_OK) then r := IDOK;
  result := r;
end;

// UTF-8, as the program keeps its text; anything else is in the system's code page
function Decode(p: PAnsiChar): UnicodeString;
var
  n: integer;
  codepage: UINT;
  flags: DWORD;
begin
  result := '';
  if p = nil then exit;
  codepage := CP_UTF8;
  flags := 8; // MB_ERR_INVALID_CHARS
  n := MultiByteToWideChar(codepage, flags, p, -1, nil, 0);
  if n = 0 then
  begin
    codepage := CP_ACP;
    flags := 0;
    n := MultiByteToWideChar(codepage, flags, p, -1, nil, 0);
  end;
  if n <= 1 then exit;
  SetLength(result, n);
  MultiByteToWideChar(codepage, flags, p, -1, PWideChar(result), n);
  SetLength(result, n - 1);
end;

function MessageBox(Wnd: HWND; Text, Caption: PAnsiChar; Flags: UINT): integer;
var
  t, c: UnicodeString;
  pc: PWideChar;
begin
  t := Decode(Text);
  c := Decode(Caption);
  if Caption = nil then pc := nil else pc := PWideChar(c);
  result := RageMessageBox(Wnd, PWideChar(t), pc, Flags);
end;

function MessageBoxA(Wnd: HWND; Text, Caption: PAnsiChar; Flags: UINT): integer;
begin
  result := MessageBox(Wnd, Text, Caption, Flags);
end;

initialization
  ButtonProcAddress := @ButtonProc;

end.
