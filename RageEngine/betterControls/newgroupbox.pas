unit newGroupBox; //for some reason parentfont does not work

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, Controls, StdCtrls, LCLType,
  lmessages,graphics, ExtCtrls;

type
  TNewGroupBox=class(TGroupBox)
  private
  protected
    //procedure PaintControls(DC: HDC; First: TControl);
    procedure ChildHandlesCreated; override;
  public


  end;



function GroupBoxSubClass(wnd:HWND; msg:UINT; _wparam:WPARAM; _lparam:LPARAM):LRESULT; stdcall;
 
var
  OriginalGroupBoxHandler: ptruint;

//function GroupBoxSubClass(wnd:HWND; msg:UINT; _wparam:WPARAM; _lparam:LPARAM):LRESULT; stdcall;

implementation

uses betterControls, ragetheme, WSLCLClasses, WSStdCtrls, Win32Proc, Win32Int;

type
  TCustomGroupBoxHelper = class helper for TCustomGroupBox
  public
    procedure PaintControlsHelper(DC: HDC; First: TControl);
    function GetParentColor: boolean;
  end;

procedure TCustomGroupBoxHelper.PaintControlsHelper(DC: HDC; First: TControl);
begin
  PaintControls(dc,first);
end;

function TCustomGroupBoxHelper.GetParentColor: boolean;
begin
  result:=ParentColor;
end;


function GroupBoxSubClass(wnd:HWND; msg:UINT; _wparam:WPARAM; _lparam:LPARAM):LRESULT; stdcall;
var
  Info: PWin32WindowInfo;
  ps: windows.TPaintStruct;
  dc: hdc;

  c: TCanvas;

  gb: TCustomGroupBox;
  r:trect;
  h: LPNMHDR;
  i: integer;
  p: tpoint;
begin

  if msg=WM_PAINT then
  begin
    Info := GetWin32WindowInfo(wnd);
    if (info<>nil) and (info^.WinControl is TCustomGroupBox) then
    begin
      gb:=TCustomGroupBox(info^.WinControl);

      dc:=BeginPaint(wnd, ps);
      if dc<>0 then
      begin
        c:=tcanvas.create;
        c.handle:=dc;
        c.brush.style:=bsSolid;

        if (gb.color=clDefault) and gb.getParentColor then
          c.brush.color:=gb.GetRGBColorResolvingParent
        else
          c.brush.color:=gb.color;

        c.FillRect(ps.rcPaint);

        // a hairline frame, with the caption sitting on its top edge
        c.font:=gb.font;
        r:=rect(0,c.TextHeight('Qg') div 2,gb.width,gb.height);
        c.brush.Style:=bsClear;
        c.Pen.color:=rtBorder;
        c.Rectangle(r);

        if not gb.Enabled then
          c.font.color:=rtTextDisabled
        else
        if (gb.font.color=clDefault) or (gb.font.color=rtText) then
          c.font.color:=rtTextMuted
        else
          c.font.color:=gb.font.color;

        if gb.Caption<>'' then
        begin
          c.brush.Style:=bsSolid;
          c.FillRect(RageScale(8),0,RageScale(8)+c.TextWidth(gb.Caption)+RageScale(8),c.TextHeight('Qg'));
          c.TextOut(RageScale(12),0,gb.Caption);
        end;
        c.free;


        if gb.ControlCount>0 then
        begin
          p:=gb.ScreenToControl(gb.ClientToScreen(point(0,0)));
          MoveWindowOrg(dc,p.x, p.y);
          gb.PaintControlsHelper(dc,gb.controls[0]);
        end;

        EndPaint(wnd,ps);
        exit(0);
      end;


    end;

  end;



  result:=CallWindowProc(windows.WNDPROC(OriginalGroupBoxHandler), wnd, msg, _wparam, _lparam);
end;

  {
procedure TNewGroupBox.PaintControls(DC: HDC; First: TControl);
begin
  inherited PaintControls(DC, First);
end;}

procedure TNewGroupBox.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;
  if ShouldAppsUseDarkMode then
  begin
    if OriginalGroupBoxHandler=0 then
      OriginalGroupBoxHandler:=SetWindowLongPtr(handle, GWLP_WNDPROC, UINT_PTR(@GroupBoxSubClass))
    else
      SetWindowLongPtr(handle, GWLP_WNDPROC, UINT_PTR(@GroupBoxSubClass));
  end;

end;


end.

