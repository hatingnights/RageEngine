unit ragetrack;

{ Theme colours for the native track bar: its parent is asked how to draw it, so
  the parent window is subclassed. }

{$mode objfpc}{$H+}

interface

uses
  windows, Classes, SysUtils, Controls;

procedure RageThemeTrackBar(control: TWinControl);

implementation

uses
  messages, jwawindows, CommCtrl, graphics, ragetheme, ragenc;

var
  ParentProcAddress: TRageSubclassProc;

function ParentProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
var
  cd: LPNMCUSTOMDRAW;
  r: TRect;
  b: HBRUSH;
  thick, middle: integer;

  procedure fill(const area: TRect; color: TColor);
  begin
    b:=CreateSolidBrush(ColorToRGB(color));
    windows.FillRect(cd^.hdc, area, b);
    DeleteObject(b);
  end;

begin
  if msg=WM_NCDESTROY then
  begin
    RemoveWindowSubclass(h, ParentProcAddress, id);
    exit(DefSubclassProc(h, msg, wp, lp));
  end;

  if (msg=WM_NOTIFY) and (windows.PNMHDR(lp)^.hwndFrom=HWND(data)) and (windows.PNMHDR(lp)^.code=UINT(NM_CUSTOMDRAW)) then
  begin
    cd:=LPNMCUSTOMDRAW(lp);
    case cd^.dwDrawStage of
      CDDS_PREPAINT: exit(CDRF_NOTIFYITEMDRAW);
      CDDS_ITEMPREPAINT:
      begin
        r:=cd^.rc;
        case cd^.dwItemSpec of
          TBCD_CHANNEL:
          begin
            thick:=RageScale(4);
            middle:=(r.Top+r.Bottom) div 2;
            r.Top:=middle-thick div 2;
            r.Bottom:=r.Top+thick;
            fill(r, rtBorderStrong);
          end;
          TBCD_THUMB:
          begin
            if (cd^.uItemState and CDIS_SELECTED)<>0 then fill(r, rtAccentPressed)
            else if (cd^.uItemState and CDIS_HOT)<>0 then fill(r, rtAccentHover)
            else fill(r, rtAccent);
          end;
          else
            exit(CDRF_DODEFAULT);
        end;
        exit(CDRF_SKIPDEFAULT);
      end;
    end;
  end;

  result:=DefSubclassProc(h, msg, wp, lp);
end;

procedure RageThemeTrackBar(control: TWinControl);
var
  h, p: HWND;
begin
  h:=control.Handle;
  p:=windows.GetParent(h);
  if p=0 then exit;
  SetWindowSubclass(p, @ParentProc, UINT_PTR(h), DWORD_PTR(h));
  InvalidateRect(h, nil, true);
end;

initialization
  ParentProcAddress:=@ParentProc;

end.
