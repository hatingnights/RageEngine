unit ragetabs;

{ Flat tabs for the native tab control: the whole control is painted here, the
  pages stay ordinary child windows on top of it. }

{$mode objfpc}{$H+}

interface

uses
  windows, Classes, SysUtils, ComCtrls, Controls;

// takes over the painting of a tab control whose tabs are at the top
procedure RageFlatTabs(control: TWinControl);

implementation

uses
  graphics, ragetheme, ragenc;

const
  TABS_ID = $52414754;
  TCM_GETITEMCOUNT_ = $1304;
  TCM_GETITEMRECT_ = $130A;
  TCM_GETCURSEL_ = $130B;

function TabCaption(control: TWinControl; index: integer): string;
var
  i, k: integer;
  pc: TPageControl;
begin
  result:='';
  if control is TCustomTabControl then
  begin
    if (control is TTabControl) then
    begin
      if index<TTabControl(control).Tabs.Count then result:=TTabControl(control).Tabs[index];
      exit;
    end;
    if control is TPageControl then
    begin
      pc:=TPageControl(control);
      k:=-1;
      for i:=0 to pc.PageCount-1 do
        if pc.Pages[i].TabVisible then
        begin
          inc(k);
          if k=index then exit(pc.Pages[i].Caption);
        end;
      exit;
    end;
  end;
end;

procedure PaintTabs(h: HWND; dc: HDC; control: TWinControl);
var
  client, r: TRect;
  i, count, selected, bottom: integer;
  b: HBRUSH;
  old: HGDIOBJ;
  w: UnicodeString;

  procedure fill(const area: TRect; color: TColor);
  begin
    b:=CreateSolidBrush(ColorToRGB(color));
    windows.FillRect(dc, area, b);
    DeleteObject(b);
  end;

  procedure frame(const area: TRect; color: TColor);
  begin
    b:=CreateSolidBrush(ColorToRGB(color));
    windows.FrameRect(dc, area, b);
    DeleteObject(b);
  end;

begin
  windows.GetClientRect(h, client);
  fill(client, rtBgBase);
  count:=SendMessage(h, TCM_GETITEMCOUNT_, 0, 0);
  if count<=0 then exit;
  selected:=SendMessage(h, TCM_GETCURSEL_, 0, 0);
  bottom:=0;
  for i:=0 to count-1 do
    if (SendMessage(h, TCM_GETITEMRECT_, i, LPARAM(@r))<>0) and (r.Bottom>bottom) then
      bottom:=r.Bottom;

  r:=client;
  r.Top:=bottom;
  frame(r, rtBorder);

  old:=SelectObject(dc, control.Font.Reference.Handle);
  SetBkMode(dc, TRANSPARENT);
  for i:=0 to count-1 do
  begin
    if SendMessage(h, TCM_GETITEMRECT_, i, LPARAM(@r))=0 then continue;
    if i=selected then
    begin
      r.Bottom:=bottom+1;
      fill(r, rtBgRaised);
      fill(Rect(r.Left, r.Top, r.Right, r.Top+RageScale(2)), rtAccent);
      SetTextColor(dc, ColorToRGB(rtText));
    end
    else
      SetTextColor(dc, ColorToRGB(rtTextMuted));
    w:=UTF8Decode(TabCaption(control, i));
    DrawTextW(dc, PWideChar(w), length(w), r, DT_SINGLELINE or DT_VCENTER or DT_CENTER);
  end;
  SelectObject(dc, old);
end;

procedure PaintBase(h: HWND; dc: HDC);
var
  r: TRect;
  b: HBRUSH;
begin
  if dc=0 then exit;
  windows.GetClientRect(h, r);
  b:=CreateSolidBrush(ColorToRGB(rtBgBase));
  windows.FillRect(dc, r, b);
  DeleteObject(b);
end;

var
  TabsProcAddress: TRageSubclassProc;

function TabsProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
var
  ps: windows.TPaintStruct;
  dc: HDC;
begin
  case msg of
    WM_NCDESTROY:
      begin
        RemoveWindowSubclass(h, TabsProcAddress, id);
        exit(DefSubclassProc(h, msg, wp, lp));
      end;
    WM_PAINT:
      begin
        dc:=windows.BeginPaint(h, @ps);
        PaintTabs(h, dc, TWinControl(data));
        windows.EndPaint(h, @ps);
        exit(0);
      end;
    // the pages ask their parent to paint what lies behind them
    // the LCL counts these messages: it must still see them, then the base is painted over
    WM_ERASEBKGND, WM_PRINTCLIENT:
      begin
        DefSubclassProc(h, msg, wp, lp);
        PaintBase(h, HDC(wp));
        exit(1);
      end;
  end;
  result:=DefSubclassProc(h, msg, wp, lp);
end;

procedure RageFlatTabs(control: TWinControl);
begin
  if not control.HandleAllocated then exit;
  if (control is TPageControl) and (TPageControl(control).TabPosition<>tpTop) then exit;
  SetWindowSubclass(control.Handle, @TabsProc, TABS_ID, DWORD_PTR(pointer(control)));
  InvalidateRect(control.Handle, nil, false);
end;

initialization
  TabsProcAddress:=@TabsProc;

end.
