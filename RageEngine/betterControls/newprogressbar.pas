unit newProgressBar;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, ComCtrls, CommCtrl, controls, messages, lmessages,
  Win32Extra, LCLClasses,LCLProc;

type
  TNewProgressBar=class(TProgressBar)
  private
  protected
    procedure ChildHandlesCreated; override;

  public
  end;


implementation

uses graphics, Menus, Win32WSMenus, betterControls, ragetheme, ragenc;

const
  BAR_ID = $52414750;

// the accent on a field, with a hairline frame: the visual style cannot be recoloured
procedure PaintBar(h: HWND; dc: HDC);
var
  r, bar: TRect;
  range: PBRANGE;
  pos: integer;
  b: HBRUSH;

  procedure fill(const area: TRect; color: TColor);
  begin
    b:=CreateSolidBrush(ColorToRGB(color));
    windows.FillRect(dc, area, b);
    DeleteObject(b);
  end;

begin
  windows.GetClientRect(h, r);
  fill(r, rtBgInput);
  FillChar(range, sizeof(range), 0);
  SendMessage(h, PBM_GETRANGE, 1, LPARAM(@range));
  pos:=SendMessage(h, PBM_GETPOS, 0, 0);
  if (range.iHigh<=range.iLow) or (pos<=range.iLow) then exit;
  if pos>range.iHigh then pos:=range.iHigh;
  bar:=r;
  if (GetWindowLong(h, GWL_STYLE) and PBS_VERTICAL)<>0 then
    bar.Top:=r.Bottom-MulDiv(r.Bottom-r.Top, pos-range.iLow, range.iHigh-range.iLow)
  else
    bar.Right:=r.Left+MulDiv(r.Right-r.Left, pos-range.iLow, range.iHigh-range.iLow);
  fill(bar, rtAccent);
end;

var
  BarProcAddress: TRageSubclassProc;

function BarProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
var
  ps: windows.TPaintStruct;
  dc: HDC;
begin
  case msg of
    WM_NCDESTROY:
      begin
        RemoveWindowSubclass(h, BarProcAddress, id);
        exit(DefSubclassProc(h, msg, wp, lp));
      end;
    WM_PAINT:
      if (GetWindowLong(h, GWL_STYLE) and PBS_MARQUEE)=0 then
      begin
        dc:=windows.BeginPaint(h, @ps);
        PaintBar(h, dc);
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
  result:=DefSubclassProc(h, msg, wp, lp);
  case msg of
    PBM_SETPOS, PBM_DELTAPOS, PBM_STEPIT, PBM_SETRANGE, PBM_SETRANGE32:
      InvalidateRect(h, nil, false);
  end;
end;

procedure TNewProgressBar.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;

  if ShouldAppsUseDarkMode() then
  begin
    AllowDarkModeForWindow(handle,1);
    SetWindowTheme(Handle,'','');
    SetWindowSubclass(handle, @BarProc, BAR_ID, 0);
    RageFlatFrame(handle, rfList);
    // the styling above can drop what was set before the window existed
    SendMessage(handle, PBM_SETRANGE32, Min, Max);
    SendMessage(handle, PBM_SETPOS, Position, 0);
  end;
end;


initialization
  BarProcAddress:=@BarProc;

end.
