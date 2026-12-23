unit newHeaderControl; //for some reason parentfont does not work

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, Controls, StdCtrls,  ComCtrls, CommCtrl;

type
  TNewHeaderControl=class(THeaderControl)
  private
    darkmode: boolean;
  protected
    procedure ChildHandlesCreated; override;

  public
    procedure Paint; override;
    procedure PaintSection(Index: Integer); override;
  end;


implementation

uses betterControls, ragetheme, Graphics;

procedure TNewHeaderControl.Paint;
var r: trect;
begin
  inherited paint;

  if ShouldAppsUseDarkMode and darkmode then
  begin

    r:=Self.GetClientRect;

    if sections.count>0 then
      r.left:=sections[sections.count-1].Right;

    if r.left>clientwidth-1 then r.left:=clientwidth-1;   //for the last border

    canvas.brush.color:=rtBgRaised;
    canvas.FillRect(r);
    canvas.brush.color:=rtBorder;
    canvas.FillRect(r.left, r.bottom-1, r.right, r.bottom);
  end;

end;

procedure TNewHeaderControl.PaintSection(Index: Integer);
var
  ARect, r2: TRect;
  Section: THeaderSection;
  ts: TTextStyle;
begin
  if ShouldAppsUseDarkMode and darkmode then
  begin
    //draw it myself
    Section := Sections[Index];
    if not Section.Visible then Exit;

    if section.Right <= section.Left then
      exit;

    arect.Left:=section.left;
    arect.top:=0;
    arect.Bottom:=height;
    arect.Right:=section.Right;

    case section.State of
      hsNormal: canvas.brush.color:=rtBgRaised;
      hsHot: canvas.brush.color:=rtBgHover;
      hsPressed: canvas.brush.color:=rtBgInput;
    end;
    canvas.FillRect(arect);

    canvas.brush.color:=rtBorder;
    canvas.FillRect(arect.right-1, arect.top+RageScale(4), arect.right, arect.bottom-RageScale(4));
    canvas.FillRect(arect.left, arect.bottom-1, arect.right, arect.bottom);

    canvas.brush.style:=bsClear;
    canvas.font.color:=rtTextMuted;
    ts:=canvas.TextStyle;
    ts.Alignment:=section.Alignment;
    ts.Layout:=tlCenter;
    ts.Opaque:=false;
    ts.EndEllipsis:=true;
    r2:=arect;
    inc(r2.left, RageScale(4));
    dec(r2.right, RageScale(1));
    canvas.TextRect(r2,r2.left,0,section.Text,ts);
    canvas.brush.style:=bsSolid;


  end
  else
    inherited PaintSection(index);

end;

procedure TNewHeaderControl.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;
  if ShouldAppsUseDarkMode and (Parent<>nil) then
  begin
    if ShouldAppsUseDarkMode() then
      darkmode:=true;
  end;
end;

end.

