unit newButton;

{$mode objfpc}{$H+}

interface

uses
  windows, UxTheme, Classes, SysUtils, StdCtrls, LCLType, Graphics, LMessages, Controls;

type
  TNewButton=class(StdCtrls.TButton)
  private
    painted: boolean;
    MouseIsDown: boolean;
    fCanvas: TCanvas;
    fCustomDraw: boolean;
    fOnPaint: TNotifyEvent;

    fFaceColorDisabled: TColor;
    fFaceColorUp: TColor;
    fFaceColorDown: TColor;
    fFaceColorHover: TColor;
    fBorderColor: TColor;
    fInactiveBorderColor: TColor;
    fInactiveFontColor: TColor;
    fPenColorHover: TColor;

    fDarkMode: boolean;
    fPrimary: boolean;
    fHot: boolean;
    fOnStateChanged: TNotifyEvent;
    function getColor: TColor;
    procedure setPrimary(state: boolean);
    function isPrimary: boolean;
  protected
    procedure SetColor(c: TColor); override;
    procedure DefaultCustomPaint;
    procedure CreateParams(var Params: TCreateParams); override;
    procedure WMPaint(var Msg: TLMPaint); message LM_PAINT;
    procedure WndProc(var TheMessage: TLMessage); override;
    procedure PaintWindow(DC: HDC); override;
    procedure FontChanged(Sender: TObject); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer); override;
    procedure ChildHandlesCreated; override;
    procedure MouseEnter; override;
    procedure MouseLeave; override;
  public
    // the one button of a window that is filled with the accent. A default button is one too
    property Primary: boolean read fPrimary write setPrimary;
    // the button was enabled or disabled
    property OnStateChanged: TNotifyEvent read fOnStateChanged write fOnStateChanged;
  published
  {  property CustomDraw: boolean read fCustomDraw write fCustomDraw;
    property OnPaint: TNotifyEvent read fOnPaint write fOnPaint;
    property Canvas: TCanvas read fCanvas;
    property Color: TColor read getColor write setColor;
    property FaceColorUp: TColor read fFaceColorUp write fFaceColorDown;
    property FaceColorDown: TColor read fFaceColorDown write fFaceColorDown;
    property FaceColorHover: TColor read fFaceColorHover write fFaceColorHover;
    property FaceColorDisabled: TColor read fFaceColorDisabled write fFaceColorDisabled;
    property BorderColor: TColor read fBorderColor write fBorderColor;
    property InactiveBorderColor: TColor read fInactiveBorderColor write fInactiveBorderColor;
    property InactiveFontColor: TColor read fInactiveFontColor write fInactiveFontColor;   }
  end;



implementation

uses betterControls, ragetheme;

procedure TNewButton.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;
  if ShouldAppsUseDarkMode and (Parent<>nil) then
  begin
    AllowDarkModeForWindow(handle, 1);
    // without a visual style: its hover animation would paint over ours
    SetWindowTheme(handle, '', '');
  end;
end;

function TNewButton.getColor: Tcolor;
begin
  result:=inherited color;
end;

procedure TNewButton.setColor(c: TColor);
begin
  inherited setColor(c);
  // a colour given to the button replaces the theme's face colour
  if ShouldAppsUseDarkMode then
  begin
    if (c=clDefault) or (c=0) then
      fFaceColorUp:=clDefault
    else
      fFaceColorUp:=c;
    invalidate;
  end;
end;

procedure TNewButton.setPrimary(state: boolean);
begin
  if fPrimary=state then exit;
  fPrimary:=state;
  invalidate;
end;

function TNewButton.isPrimary: boolean;
begin
  result:=fPrimary or Default;
end;

procedure TNewButton.MouseEnter;
begin
  fHot:=true;
  inherited MouseEnter;
  if ShouldAppsUseDarkMode then invalidate;
end;

procedure TNewButton.MouseLeave;
begin
  fHot:=false;
  inherited MouseLeave;
  if ShouldAppsUseDarkMode then invalidate;
end;


procedure TNewButton.MouseMove(Shift: TShiftState; X, Y: Integer);
begin
  painted:=false;

  inherited MouseMove(shift, x,y);
  if ShouldAppsUseDarkMode and (not painted) then
    repaint;
end;

procedure TNewButton.MouseDown(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited mousedown(button, shift, x,y);
  MouseIsDown:=true;
end;

procedure TNewButton.MouseUp(Button: TMouseButton; Shift: TShiftState; X, Y: Integer);
begin
  inherited MouseUp(Button, shift, x,y);
  MouseIsDown:=false;
end;

procedure TNewButton.FontChanged(Sender: TObject);
begin
  if ShouldAppsUseDarkMode then
  begin
    if self=nil then exit;

    if fcanvas<>nil then
    begin
      fCanvas.Font.BeginUpdate;
      try
        fCanvas.Font.PixelsPerInch := Font.PixelsPerInch;
        fCanvas.Font := Font;
      finally
        fCanvas.Font.EndUpdate;
      end;
    end;

  end;
  inherited FontChanged(Sender);
end;

procedure TNewButton.PaintWindow(DC: HDC);
var
  DCChanged: boolean;
begin
  if ShouldAppsUseDarkMode then
  begin
    DCChanged := (not FCanvas.HandleAllocated) or (FCanvas.Handle <> DC);

    if DCChanged then
      FCanvas.Handle := DC;
    try
      DefaultCustomPaint;
    finally
      if DCChanged then FCanvas.Handle := 0;
    end;

    painted:=true;
  end
  else inherited paintwindow(dc);
end;

procedure TNewButton.DefaultCustomPaint;
var
  ts: TTextStyle;
  face, border, textcolor: TColor;
  r: TRect;
  th: integer;
begin
  if fcanvas.Handle<>0 then
  begin
    if not enabled then
    begin
      face:=rtBgSurface;
      border:=rtBorder;
      textcolor:=rtTextDisabled;
    end
    else
    if isPrimary and (fFaceColorUp=clDefault) then
    begin
      if MouseIsDown and fHot then face:=rtAccentPressed
      else if fHot then face:=rtAccentHover
      else face:=rtAccent;
      border:=face;
      textcolor:=rtOnAccent;
    end
    else
    begin
      if fFaceColorUp<>clDefault then face:=fFaceColorUp else face:=rtBgRaised;
      if MouseIsDown and fHot then face:=rtBgInput
      else if fHot then face:=RageBlend(face, rtText, 18);
      if fHot then border:=rtTextDisabled else border:=rtBorderStrong;
      if Focused then border:=rtAccent;
      if (font.color=clDefault) then textcolor:=rtText else textcolor:=font.color;
    end;

    fcanvas.brush.style:=bsSolid;
    fcanvas.brush.color:=border;
    fcanvas.FillRect(0,0,clientwidth,clientheight);
    fcanvas.brush.color:=face;
    fcanvas.FillRect(1,1,clientwidth-1,clientheight-1);

    // the keyboard focus of a filled button: a second line inside
    if enabled and Focused and isPrimary then
    begin
      fcanvas.brush.style:=bsClear;
      fcanvas.pen.color:=rtOnAccent;
      fcanvas.pen.width:=1;
      fcanvas.Rectangle(2,2,clientwidth-2,clientheight-2);
    end;

    fcanvas.brush.style:=bsClear;
    fcanvas.font.color:=textcolor;

    ts:=fcanvas.TextStyle;
    ts.Alignment:=taCenter;
    ts.Layout:=tlTop;
    ts.ShowPrefix:=true;
    ts.Opaque:=false;
    ts.Clipping:=true;
    ts.EndEllipsis:=false;

    if pos(#10, caption)>0 then
    begin
      ts.SingleLine:=false;
      ts.Wordbreak:=true;
      r:=rect(2,0,clientwidth-2,clientheight);
      th:=fcanvas.TextHeight('Qg')*(1+Length(caption)-Length(StringReplace(caption,#10,'',[rfReplaceAll])));
    end
    else
    begin
      r:=rect(2,0,clientwidth-2,clientheight);
      th:=fcanvas.TextHeight('Qg');
    end;
    r.Top:=(clientheight-th) div 2;
    fcanvas.TextRect(r, r.Left, r.Top, caption, ts);
    fcanvas.brush.style:=bsSolid;
  end;
end;

procedure TNewButton.WMPaint(var Msg: TLMPaint);
begin
  if ShouldAppsUseDarkMode then
  begin
    if (csDestroying in ComponentState) or (not HandleAllocated) then exit;

    if (not fdarkmode) and (fCustomDraw or globalCustomDraw) then Include(FControlState, csCustomPaint);
    inherited WMPaint(msg);
    if (not fdarkmode) and (fCustomDraw or globalCustomDraw) then Exclude(FControlState, csCustomPaint);

  end
  else
    inherited WMPaint(msg);

end;

procedure TNewButton.WndProc(var TheMessage: TLMessage);
begin
  inherited WndProc(TheMessage);
  // the native button draws some state changes itself: paint over them
  case TheMessage.msg of
    BM_SETSTATE, BM_SETSTYLE, LM_SETFOCUS, LM_KILLFOCUS, CM_ENABLEDCHANGED, CM_TEXTCHANGED:
      if ShouldAppsUseDarkMode and HandleAllocated then invalidate;
  end;
  if (TheMessage.msg=CM_ENABLEDCHANGED) and Assigned(fOnStateChanged) then
    fOnStateChanged(self);
end;

procedure TNewButton.CreateParams(var Params: TCreateParams);
begin
  inherited CreateParams(Params);
  if ShouldAppsUseDarkMode then
  begin
    fcanvas:=TControlCanvas.Create;
    TControlCanvas(FCanvas).Control := Self;

    FDoubleBuffered:=true;
    fFaceColorUp:=clDefault;
    fCustomDraw:=true;
  end;

end;


end.

