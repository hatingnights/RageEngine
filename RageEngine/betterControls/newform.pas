unit newForm;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, forms, controls, messages, lmessages,
  Win32Extra, LCLClasses,LCLProc;

type
  TNewForm=class(TForm)
  private
    procedure RageSeparator(Sender: TObject);
    procedure RageFlatten(c: TComponent);
  protected
    procedure CreateWnd; override;
    procedure DoShow; override;
  public
    constructor Create(TheOwner: TComponent); override;
    constructor CreateNew(AOwner: TComponent; Num: Integer=0); override;
  published
  end;

// dark title bar, where Windows offers one
procedure RageDarkTitleBar(h: HWND);


implementation

uses graphics, Menus, Win32WSMenus, ExtCtrls, ComCtrls, betterControls, ragetheme, ragetrack, ragenc, ragemono, DwmApi;

type
  TRageSplitter = class(TSplitter);
  TRagePanel = class(TCustomPanel);

// Windows draws a light line between the menu bar and the client area: the row above the client
procedure PaintMenuBarEdge(h: HWND);
var
  wr, client, r: TRect;
  origin: TPoint;
  dc: HDC;
  b: HBRUSH;
begin
  if (windows.GetMenu(h)=0) or IsIconic(h) then exit;
  origin.x:=0;
  origin.y:=0;
  windows.ClientToScreen(h, origin);
  windows.GetClientRect(h, client);
  windows.GetWindowRect(h, wr);
  r.Left:=origin.x-wr.Left;
  r.Right:=r.Left+client.Right;
  r.Bottom:=origin.y-wr.Top;
  r.Top:=r.Bottom-1;
  dc:=GetWindowDC(h);
  if dc=0 then exit;
  b:=CreateSolidBrush(ColorToRGB(rtBgRaised));
  windows.FillRect(dc, r, b);
  DeleteObject(b);
  ReleaseDC(h, dc);
end;

const
  MENU_EDGE_ID = $52414745+1;

var
  MenuEdgeAddress: TRageSubclassProc;

// the LCL does not hand non-client painting to the form, so the window is subclassed
function MenuEdge(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
begin
  if msg=WM_NCDESTROY then
  begin
    RemoveWindowSubclass(h, MenuEdgeAddress, id);
    exit(DefSubclassProc(h, msg, wp, lp));
  end;
  result:=DefSubclassProc(h, msg, wp, lp);
  if (msg=WM_NCPAINT) or (msg=WM_NCACTIVATE) then
    PaintMenuBarEdge(h);
end;

procedure RageDarkTitleBar(h: HWND);
var ldark: dword;
begin
  if InitDwmLibrary then
  begin
    ldark:=1;
    // 20 is the documented attribute; Windows 10 1809 to 1909 know it as 19
    if DwmSetWindowAttribute(h, 20, @ldark, sizeof(ldark))<>S_OK then
      DwmSetWindowAttribute(h, 19, @ldark, sizeof(ldark));
  end;
end;

constructor TNewForm.Create(TheOwner: TComponent);
begin
  inherited create(TheOwner);

  // before the form's own code runs: some of it copies pictures out of the image lists
  if ClassName<>'TCEForm' then
    RageMonoIcons(self);

  if ShouldAppsUseDarkMode() then
  begin
    // the window exists before it gets its colour, as it always did: otherwise a child
    // can paint its first frame with the system's background
    HandleNeeded;
    color:=rtBgBase;
    if font.color=clDefault then
      font.color:=rtText;
  end;
end;

constructor TNewForm.CreateNew(AOwner: TComponent; Num: Integer=0);
begin
  inherited CreateNew(AOwner, num);
  if ShouldAppsUseDarkMode() then
  begin
    HandleNeeded;
    color:=rtBgBase;
    font.color:=rtText;
  end;
end;

procedure TNewForm.CreateWnd;
begin
  inherited CreateWnd;
  // here, so that it survives the handle being made again
  if ShouldAppsUseDarkMode() then
  begin
    AllowDarkModeForWindow(handle,1);
    RageDarkTitleBar(handle);
    SetWindowSubclass(handle, MenuEdgeAddress, MENU_EDGE_ID, 0);
  end;
end;

procedure TNewForm.RageSeparator(Sender: TObject);
var
  s: TSplitter;
  c: TCanvas;
  cx, cy, i, d: integer;
begin
  s:=TSplitter(Sender);
  c:=TRageSplitter(s).Canvas;
  c.Brush.Style:=bsSolid;
  c.Brush.Color:=rtBgBase;
  c.FillRect(0,0,s.Width,s.Height);
  // a hairline with a short grip in its middle
  cx:=s.Width div 2;
  cy:=s.Height div 2;
  d:=RageScale(18);
  c.Brush.Color:=rtBorder;
  if s.Width>=s.Height then
  begin
    c.FillRect(0,cy,s.Width,cy+1);
    c.Brush.Color:=rtBorderStrong;
    c.FillRect(cx-d, cy-1, cx+d, cy+2);
  end
  else
  begin
    c.FillRect(cx,0,cx+1,s.Height);
    i:=d;
    c.Brush.Color:=rtBorderStrong;
    c.FillRect(cx-1, cy-i, cx+2, cy+i);
  end;
end;

// flat frames and flat dividers for everything the form holds
procedure TNewForm.RageFlatten(c: TComponent);
var
  i: integer;
  p: TRagePanel;
begin
  if c is TCustomPanel then
  begin
    p:=TRagePanel(c);
    // custom panels too (the hex view is one): a raised edge is white and grey by default
    if (p.BevelColor=clDefault) and ((p.BevelOuter<>bvNone) or (p.BevelInner<>bvNone)) then
      p.BevelColor:=rtBorder;
    // a single-line border is drawn by Windows as a sunken light edge
    // one that is hidden for now (advanced options) gets its window early for this
    if p.BorderStyle=bsSingle then
    begin
      p.HandleNeeded;
      RageFlatFrame(p.Handle, rfList);
    end;
  end
  else
  if (c is TSplitter) and not Assigned(TRageSplitter(c).OnPaint) then
    TRageSplitter(c).OnPaint:=@RageSeparator
  else
  if c is TToolBar then
    TToolBar(c).EdgeBorders:=[]
  else
  if c is TTrackBar then
    RageThemeTrackBar(TTrackBar(c));

  for i:=0 to c.ComponentCount-1 do
    RageFlatten(c.Components[i]);
  // controls created at run time without this form as their owner
  if c is TWinControl then
    for i:=0 to TWinControl(c).ControlCount-1 do
      if TWinControl(c).Controls[i].Owner<>c then
        RageFlatten(TWinControl(c).Controls[i]);
end;

// the one part of a form that needs help however it was made: a track bar is white by default
procedure RageTrackBars(c: TComponent);
var
  i: integer;
begin
  if c is TTrackBar then
    RageThemeTrackBar(TTrackBar(c));
  for i:=0 to c.ComponentCount-1 do
    RageTrackBars(c.Components[i]);
end;

procedure TNewForm.DoShow;
begin
  // forms made by cheat tables and scripts keep the look their author gave them
  if ShouldAppsUseDarkMode() then
  begin
    if ClassName<>'TCEForm' then
      RageFlatten(self)
    else
      RageTrackBars(self);
  end;
  inherited DoShow;
end;

initialization
  MenuEdgeAddress:=@MenuEdge;

end.
