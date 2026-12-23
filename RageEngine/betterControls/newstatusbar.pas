unit newStatusBar;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, Controls, StdCtrls,ComCtrls, LCLType, lmessages, Graphics;

type
  TNewStatusPanel=class(TStatusPanel)
  private
    fTextColor: TColor;
    procedure setTextColor(c: TColor);
  public
    constructor Create(ACollection: TCollection); override;
    // clDefault: the muted text of the theme
    property TextColor: TColor read fTextColor write setTextColor;
  end;

  TNewStatusBar=class(TStatusBar)
  private
    procedure PaintThemed(dc: HDC);
  protected
   procedure CreateHandle; override;
   function GetPanelClass: TStatusPanelClass; override;
   procedure DrawPanel(Panel: TStatusPanel; const Rect: TRect); override;
  public
   constructor Create(TheOwner: TComponent); override;


  end;


implementation

uses betterControls, ragetheme, ragenc, LazUTF8;

const
  STATUS_ID = $52414753;
  SB_GETRECT_MSG = $400+10;

constructor TNewStatusPanel.Create(ACollection: TCollection);
begin
  inherited create(ACollection);

  fTextColor:=clDefault;
  style:=psOwnerDraw;
end;

procedure TNewStatusPanel.setTextColor(c: TColor);
begin
  if fTextColor=c then exit;
  fTextColor:=c;
  Changed(false);
  if (Collection<>nil) and (TStatusPanels(Collection).StatusBar<>nil) then
    TStatusPanels(Collection).StatusBar.Invalidate;
end;

// A flat bar: the system draws raised boxes around every panel, so all of it is painted here.
var
  StatusProcAddress: TRageSubclassProc;

function StatusProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
var
  ps: windows.TPaintStruct;
  dc: HDC;
begin
  case msg of
    WM_NCDESTROY:
      begin
        RemoveWindowSubclass(h, StatusProcAddress, id);
        exit(DefSubclassProc(h, msg, wp, lp));
      end;
    WM_PAINT:
      // a program that draws its own panels keeps doing so
      if not Assigned(TNewStatusBar(data).OnDrawPanel) then
      begin
        dc:=windows.BeginPaint(h, @ps);
        TNewStatusBar(data).PaintThemed(dc);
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
    WM_SIZE, $400+1 {SB_SETTEXTA}, $400+11 {SB_SETTEXTW}, $400+4 {SB_SETPARTS}:
      InvalidateRect(h, nil, false);
  end;
end;

procedure TNewStatusBar.PaintThemed(dc: HDC);
var
  full, r, line: TRect;
  i: integer;
  b: HBRUSH;
  old: HGDIOBJ;
  p: TStatusPanel;
  c: TColor;
  flags: UINT;

  procedure fill(const area: TRect; color: TColor);
  begin
    b:=CreateSolidBrush(ColorToRGB(color));
    windows.FillRect(dc, area, b);
    DeleteObject(b);
  end;

  procedure text(const s: string; area: TRect; color: TColor; alignment: TAlignment);
  var w: UnicodeString;
  begin
    if s='' then exit;
    SetTextColor(dc, ColorToRGB(color));
    w:=UTF8Decode(s);
    flags:=DT_SINGLELINE or DT_VCENTER or DT_END_ELLIPSIS or DT_NOPREFIX;
    case alignment of
      taRightJustify: flags:=flags or DT_RIGHT;
      taCenter: flags:=flags or DT_CENTER;
    end;
    inc(area.Left, RageScale(10));
    dec(area.Right, RageScale(8));
    DrawTextW(dc, PWideChar(w), length(w), area, flags);
  end;

begin
  windows.GetClientRect(handle, full);
  fill(full, rtBgRaised);
  line:=full;
  line.Bottom:=line.Top+1;
  fill(line, rtBorder);

  old:=SelectObject(dc, Font.Reference.Handle);
  SetBkMode(dc, TRANSPARENT);
  if SimplePanel then
    text(SimpleText, full, rtTextMuted, taLeftJustify)
  else
    for i:=0 to Panels.Count-1 do
    begin
      if SendMessage(handle, SB_GETRECT_MSG, i, LPARAM(@r))=0 then continue;
      r.Top:=full.Top+1;
      r.Bottom:=full.Bottom;
      if i=Panels.Count-1 then r.Right:=full.Right
      else
      begin
        line:=rect(r.Right-1, r.Top+RageScale(4), r.Right, r.Bottom-RageScale(4));
        fill(line, rtBorderStrong);
      end;
      p:=Panels[i];
      c:=rtTextMuted;
      if (p is TNewStatusPanel) and (TNewStatusPanel(p).TextColor<>clDefault) then
        c:=TNewStatusPanel(p).TextColor;
      text(p.Text, r, c, p.Alignment);
    end;
  SelectObject(dc, old);
end;

function TNewStatusBar.GetPanelClass: TStatusPanelClass;
begin
  if ShouldAppsUseDarkMode() then
    result:=TNewStatusPanel
  else
    result:=TStatusPanel;
end;

procedure TNewStatusBar.DrawPanel(Panel: TStatusPanel; const Rect: TRect);
var ts: TTextStyle;
begin
  if ShouldAppsUseDarkMode then
  begin
    if Assigned(OnDrawPanel) then
      OnDrawPanel(self, panel, rect)
    else
    begin
      ts:=canvas.TextStyle;
      ts.Alignment:=taLeftJustify;
      ts.Layout:=tlCenter;
      canvas.brush.style:=bsSolid;
      canvas.brush.color:=rtBgRaised;
      canvas.fillrect(rect);
      canvas.font.color:=rtTextMuted;
      canvas.brush.style:=bsClear;
      canvas.TextRect(rect,rect.left,0,panel.Text,ts);
    end;

  end
  else
    inherited DrawPanel(panel, rect);
end;

procedure TNewStatusBar.CreateHandle;
begin
  inherited CreateHandle;
  if ShouldAppsUseDarkMode() then
  begin
    SetWindowTheme(Handle, '', '');
    SetWindowSubclass(Handle, @StatusProc, STATUS_ID, DWORD_PTR(pointer(self)));
  end;
end;

constructor TNewStatusBar.Create(TheOwner: TComponent);
begin
  inherited create(theowner);
  if ShouldAppsUseDarkMode() then
    SizeGrip:=false;
end;

initialization
  StatusProcAddress:=@StatusProc;

end.
