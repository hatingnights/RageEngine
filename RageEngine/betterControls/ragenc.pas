unit ragenc;

{ Flat one-pixel frames for native controls, in place of the raised and sunken
  edges Windows draws around them. The window is subclassed, so scroll bars and
  everything else it does stay as they are. }

{$mode objfpc}{$H+}

interface

uses
  windows, messages;

type
  TRageFrameKind = (
    rfField,   // edits: the frame turns accent with the focus
    rfList,    // lists, trees, memos that only show text
    rfBox      // containers: inside colour is the window background
  );

procedure RageFlatFrame(h: HWND; kind: TRageFrameKind);
// dark frames for the menus that pop up; call once, from the main thread
procedure RageFrameMenus;
// the same frame for a control that draws its border in the client area
procedure RagePaintClientFrame(h: HWND; focused: boolean);

type
  TRageSubclassProc = function(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;

function SetWindowSubclass(h: HWND; proc: TRageSubclassProc; id: UINT_PTR; data: DWORD_PTR): BOOL; stdcall; external 'comctl32.dll' name 'SetWindowSubclass';
function RemoveWindowSubclass(h: HWND; proc: TRageSubclassProc; id: UINT_PTR): BOOL; stdcall; external 'comctl32.dll' name 'RemoveWindowSubclass';
function DefSubclassProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM): LRESULT; stdcall; external 'comctl32.dll' name 'DefSubclassProc';

implementation

uses
  SysUtils, graphics, ragetheme;

const
  FRAME_ID = $52414745;

procedure Frame(dc: HDC; r: TRect; color: TColor);
var
  b: HBRUSH;
begin
  b := CreateSolidBrush(ColorToRGB(color));
  FrameRect(dc, r, b);
  DeleteObject(b);
end;

procedure PaintEdge(h: HWND; kind: TRageFrameKind);
var
  dc: HDC;
  r: TRect;
  i, w: integer;
  outer, inner: TColor;
begin
  if (GetWindowLong(h, GWL_EXSTYLE) and WS_EX_CLIENTEDGE) <> 0 then
    w := GetSystemMetrics(SM_CXEDGE)
  else
  if (GetWindowLong(h, GWL_STYLE) and WS_BORDER) <> 0 then
    w := 1
  else
  if (GetWindowLong(h, GWL_EXSTYLE) and WS_EX_STATICEDGE) <> 0 then
    w := 1
  else
    exit;

  if (kind = rfField) and (GetFocus = h) then outer := rtAccent else outer := rtBorderStrong;
  if kind = rfBox then
  begin
    outer := rtBorder;
    inner := rtBgBase;
  end
  else
    inner := rtBgInput;

  GetWindowRect(h, r);
  OffsetRect(r, -r.Left, -r.Top);
  dc := GetWindowDC(h);
  if dc = 0 then exit;
  Frame(dc, r, outer);
  for i := 1 to w - 1 do
  begin
    InflateRect(r, -1, -1);
    Frame(dc, r, inner);
  end;
  ReleaseDC(h, dc);
end;

var
  FrameProcAddress: TRageSubclassProc;

function FrameProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
begin
  if msg = WM_NCDESTROY then
  begin
    RemoveWindowSubclass(h, FrameProcAddress, id);
    exit(DefSubclassProc(h, msg, wp, lp));
  end;

  result := DefSubclassProc(h, msg, wp, lp);
  case msg of
    WM_NCPAINT, WM_ENABLE:
      PaintEdge(h, TRageFrameKind(data));
    WM_SETFOCUS, WM_KILLFOCUS:
      RedrawWindow(h, nil, 0, RDW_FRAME or RDW_INVALIDATE);
    // the visual style redraws the border when the mouse comes and goes
    WM_MOUSEMOVE, WM_MOUSELEAVE:
      if TRageFrameKind(data) = rfField then
        PaintEdge(h, rfField);
  end;
end;

procedure RageFlatFrame(h: HWND; kind: TRageFrameKind);
begin
  if h = 0 then exit;
  if SetWindowSubclass(h, @FrameProc, FRAME_ID, DWORD_PTR(ord(kind))) then
    SetWindowPos(h, 0, 0, 0, 0, 0, SWP_NOMOVE or SWP_NOSIZE or SWP_NOZORDER or SWP_NOACTIVATE or SWP_FRAMECHANGED);
end;

// Windows draws a nearly white edge around menus that hold pictures: paint over it
procedure PaintMenuFrame(h: HWND; dc: HDC);
var
  r: TRect;
  i: integer;
begin
  GetWindowRect(h, r);
  OffsetRect(r, -r.Left, -r.Top);
  Frame(dc, r, rtBorderStrong);
  for i := 1 to 2 do
  begin
    InflateRect(r, -1, -1);
    Frame(dc, r, rtBgMenu);
  end;
end;

var
  MenuProcAddress: TRageSubclassProc;
  MenuHook: HHOOK = 0;

function MenuProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
var
  dc: HDC;
begin
  if msg = WM_NCDESTROY then
  begin
    RemoveWindowSubclass(h, MenuProcAddress, id);
    exit(DefSubclassProc(h, msg, wp, lp));
  end;
  result := DefSubclassProc(h, msg, wp, lp);
  case msg of
    WM_NCPAINT:
      begin
        dc := GetWindowDC(h);
        if dc <> 0 then
        begin
          PaintMenuFrame(h, dc);
          ReleaseDC(h, dc);
        end;
      end;
    WM_PRINT:
      PaintMenuFrame(h, HDC(wp));
  end;
end;

function CbtProc(code: longint; wp: WPARAM; lp: LPARAM): LRESULT; stdcall;
var
  name: array[0..15] of char;
begin
  if (code = HCBT_CREATEWND) and (GetClassName(HWND(wp), @name[0], Length(name)) = 6)
    and (StrLComp(@name[0], '#32768', 6) = 0) then
    SetWindowSubclass(HWND(wp), MenuProcAddress, FRAME_ID + 2, 0);
  result := CallNextHookEx(MenuHook, code, wp, lp);
end;

procedure RageFrameMenus;
begin
  if MenuHook = 0 then
    MenuHook := SetWindowsHookEx(WH_CBT, @CbtProc, 0, GetCurrentThreadId);
end;

procedure RagePaintClientFrame(h: HWND; focused: boolean);
var
  dc: HDC;
  r: TRect;
begin
  GetClientRect(h, r);
  dc := GetDC(h);
  if dc = 0 then exit;
  if focused then Frame(dc, r, rtAccent) else Frame(dc, r, rtBorderStrong);
  InflateRect(r, -1, -1);
  Frame(dc, r, rtBgInput);
  ReleaseDC(h, dc);
end;

initialization
  FrameProcAddress:=@FrameProc;
  MenuProcAddress:=@MenuProc;

finalization
  if MenuHook<>0 then
    UnhookWindowsHookEx(MenuHook);

end.
