unit newRadioButton;

{$mode objfpc}{$H+}

interface

uses
  windows, Classes, SysUtils, StdCtrls, LCLType, Graphics, LMessages, UxTheme, Controls;

type
  TNewRadioButton=class(StdCtrls.TRadioButton)
  private
    painted: boolean;
    fCanvas: TCanvas;
    fCustomDraw: boolean;
    fOnPaint: TNotifyEvent;
    fHot: boolean;

  protected
    procedure DefaultCustomPaint;
    procedure CreateParams(var Params: TCreateParams); override;
    procedure WMPaint(var Msg: TLMPaint); message LM_PAINT;
    procedure WndProc(var TheMessage: TLMessage); override;
    procedure PaintWindow(DC: HDC); override;
    procedure FontChanged(Sender: TObject); override;
    procedure MouseMove(Shift: TShiftState; X, Y: Integer); override;
    procedure MouseEnter; override;
    procedure MouseLeave; override;
    procedure ChildHandlesCreated; override;
  private
    function GlyphSize(available: integer): integer;
  public
    procedure GetPreferredSize(var PreferredWidth, PreferredHeight: integer; Raw: boolean=false; WithThemeSpace: boolean=true); override;
  published
   { property CustomDraw: boolean read fCustomDraw write fCustomDraw;
    property OnPaint: TNotifyEvent read fOnPaint write fOnPaint;
    property Canvas: TCanvas read fCanvas; }
  end;


implementation

uses forms, win32proc, betterControls, ragetheme;

procedure TNewRadioButton.GetPreferredSize(var PreferredWidth, PreferredHeight: integer; Raw: boolean=false; WithThemeSpace: boolean=true);
var
  w,h: integer;
begin
  inherited GetPreferredSize(PreferredWidth, PreferredHeight, Raw, WithThemeSpace);

  if ShouldAppsUseDarkMode and (font<>nil) then
  begin
    MeasureTextForWnd(Handle, Text, w,h);
    // box, gap, caption
    PreferredWidth:=GlyphSize(PreferredHeight)+RageScale(5)+w+RageScale(2);
  end;
end;

function TNewRadioButton.GlyphSize(available: integer): integer;
begin
  result:=RageScale(14);
  if (available>0) and (result>available) then result:=available;
end;

procedure TNewRadioButton.MouseEnter;
begin
  fHot:=true;
  inherited MouseEnter;
  if ShouldAppsUseDarkMode then invalidate;
end;

procedure TNewRadioButton.MouseLeave;
begin
  fHot:=false;
  inherited MouseLeave;
  if ShouldAppsUseDarkMode then invalidate;
end;

procedure TNewRadioButton.MouseMove(Shift: TShiftState; X, Y: Integer);
begin
  painted:=false;

  inherited MouseMove(shift, x,y);

  if ShouldAppsUseDarkMode and (not painted) then
    repaint;
end;

procedure TNewRadioButton.FontChanged(Sender: TObject);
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

procedure TNewRadioButton.PaintWindow(DC: HDC);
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
  else
    inherited PaintWindow(DC);
end;

procedure TNewRadioButton.DefaultCustomPaint;
var
  ts: TTextStyle;
  bg: TColor;
  r: trect;
  size, x, y: integer;
begin
  if fcanvas.Handle<>0 then
  begin
    bg:=parent.GetRGBColorResolvingParent;

    fcanvas.brush.style:=bsSolid;
    fcanvas.brush.color:=bg;
    fcanvas.FillRect(0,0,width,height);
    fcanvas.font:=font;

    size:=GlyphSize(clientheight);
    y:=(clientheight-size) div 2;
    r:=rect(0, y, size, y+size);
    RageDrawRadio(fcanvas.Handle, r, State<>cbUnchecked, Enabled, fHot, Focused, bg);

    if not enabled then
      fcanvas.font.color:=rtTextDisabled
    else
    if (font.color=clDefault) then
      fcanvas.font.color:=rtText
    else
      fcanvas.font.color:=font.color;

    ts:=fcanvas.TextStyle;
    ts.Alignment:=taLeftJustify;
    ts.ShowPrefix:=true;
    ts.Opaque:=false;

    x:=r.right+RageScale(5);
    fcanvas.brush.style:=bsClear;
    fcanvas.TextRect(rect(x,0,width,height),x,(height - fcanvas.TextHeight(caption)) div 2,caption, ts);
    fcanvas.brush.style:=bsSolid;
  end;
end;

procedure TNewRadioButton.WMPaint(var Msg: TLMPaint);
begin
  if ShouldAppsUseDarkMode then
  begin
    if (csDestroying in ComponentState) or (not HandleAllocated) then exit;

    if fCustomDraw or globalCustomDraw then Include(FControlState, csCustomPaint);
    inherited WMPaint(msg);
    if fCustomDraw or globalCustomDraw then Exclude(FControlState, csCustomPaint);
  end
  else
    inherited WMPaint(msg);
end;

procedure TNewRadioButton.WndProc(var TheMessage: TLMessage);
begin
  inherited WndProc(TheMessage);
  // the native control draws some state changes itself: paint over them
  case TheMessage.msg of
    BM_SETSTATE, BM_SETCHECK, LM_SETFOCUS, LM_KILLFOCUS, CM_ENABLEDCHANGED:
      if ShouldAppsUseDarkMode and HandleAllocated then invalidate;
  end;
end;

procedure TNewRadioButton.CreateParams(var Params: TCreateParams);
begin
  inherited CreateParams(Params);
  if ShouldAppsUseDarkMode then
  begin
    fcanvas:=TControlCanvas.Create;
    TControlCanvas(FCanvas).Control := Self;

    if ShouldAppsUseDarkMode() then
      fCustomDraw:=true;
  end;
end;

procedure TNewRadioButton.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;
  // without a visual style: its hover animation would paint over ours
  if ShouldAppsUseDarkMode then
    SetWindowTheme(handle, '', '');
end;


end.

