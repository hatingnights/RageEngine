unit ragechoice;

{ Radio and check groups: the LCL builds their buttons from plain ones, which
  the theme cannot colour. The group gets the flat frame and each button is
  painted here. }

{$mode objfpc}{$H+}

interface

uses
  windows, Classes, SysUtils, Controls, StdCtrls;

// call when the group's window and its buttons exist
procedure RageChoiceGroup(group: TWinControl);

implementation

uses
  messages, graphics, ragetheme, ragenc, newGroupBox;

const
  CHOICE_ID = $52414743;

var
  ChoiceProcAddress: TRageSubclassProc;

function IsRadio(h: HWND): boolean;
var
  kind: LongInt;
begin
  kind := GetWindowLong(h, GWL_STYLE) and $F;
  result := (kind = BS_RADIOBUTTON) or (kind = BS_AUTORADIOBUTTON);
end;

procedure PaintChoice(h: HWND; dc: HDC);
var
  r, textarea: TRect;
  buffer: array[0..511] of WideChar;
  size, state, top: integer;
  b: HBRUSH;
  font, old: HGDIOBJ;
  enabled, focused: boolean;
  checked: TCheckBoxState;
begin
  windows.GetClientRect(h, r);
  b := CreateSolidBrush(ColorToRGB(rtBgBase));
  windows.FillRect(dc, r, b);
  DeleteObject(b);

  enabled := IsWindowEnabled(h);
  focused := GetFocus = h;
  state := SendMessage(h, BM_GETCHECK, 0, 0);
  size := RageScale(14);
  if size > r.Bottom then size := r.Bottom;
  top := (r.Bottom - size) div 2;

  if IsRadio(h) then
    RageDrawRadio(dc, Rect(0, top, size, top + size), state = BST_CHECKED, enabled, false, focused, rtBgBase)
  else
  begin
    checked := cbUnchecked;
    if state = BST_CHECKED then checked := cbChecked;
    if state = BST_INDETERMINATE then checked := cbGrayed;
    RageDrawCheck(dc, Rect(0, top, size, top + size), checked, enabled, false, focused, rtBgBase);
  end;

  buffer[0] := #0;
  GetWindowTextW(h, @buffer[0], Length(buffer));
  font := HGDIOBJ(SendMessage(h, WM_GETFONT, 0, 0));
  old := 0;
  if font <> 0 then old := SelectObject(dc, font);
  SetBkMode(dc, TRANSPARENT);
  if enabled then
    SetTextColor(dc, ColorToRGB(rtText))
  else
    SetTextColor(dc, ColorToRGB(rtTextDisabled));
  textarea := r;
  textarea.Left := size + RageScale(5);
  DrawTextW(dc, @buffer[0], -1, textarea, DT_SINGLELINE or DT_VCENTER);
  if old <> 0 then SelectObject(dc, old);
end;

function ChoiceProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
var
  ps: windows.TPaintStruct;
  dc: HDC;
begin
  case msg of
    WM_NCDESTROY:
      begin
        RemoveWindowSubclass(h, ChoiceProcAddress, id);
        exit(DefSubclassProc(h, msg, wp, lp));
      end;
    WM_PAINT:
      begin
        dc := windows.BeginPaint(h, @ps);
        PaintChoice(h, dc);
        windows.EndPaint(h, @ps);
        exit(0);
      end;
    // the LCL counts these messages: it must still see them
    WM_ERASEBKGND:
      begin
        DefSubclassProc(h, msg, wp, lp);
        exit(1);
      end;
  end;
  result := DefSubclassProc(h, msg, wp, lp);
  case msg of
    BM_SETCHECK, BM_SETSTATE, BM_SETSTYLE, WM_SETFOCUS, WM_KILLFOCUS, WM_ENABLE, WM_SETTEXT:
      InvalidateRect(h, nil, false);
  end;
end;

procedure RageChoiceGroup(group: TWinControl);
var
  i: integer;
  c: TControl;
begin
  if not group.HandleAllocated then exit;
  if OriginalGroupBoxHandler = 0 then
    OriginalGroupBoxHandler := SetWindowLongPtr(group.Handle, GWLP_WNDPROC, UINT_PTR(@GroupBoxSubClass))
  else
    SetWindowLongPtr(group.Handle, GWLP_WNDPROC, UINT_PTR(@GroupBoxSubClass));

  for i := 0 to group.ControlCount - 1 do
  begin
    c := group.Controls[i];
    if (c is TCustomCheckBox) or (c is TRadioButton) then
      SetWindowSubclass(TWinControl(c).Handle, ChoiceProcAddress, CHOICE_ID, 0);
  end;
  InvalidateRect(group.Handle, nil, true);
end;

initialization
  ChoiceProcAddress := @ChoiceProc;

end.
