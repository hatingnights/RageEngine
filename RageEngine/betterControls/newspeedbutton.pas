unit newSpeedButton; //for some reason parentfont does not work

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, Controls, StdCtrls, Buttons;

type
  TNewSpeedButton=class(TSpeedButton)
  private
    darkmode: boolean;
  protected
    procedure PaintBackground(var PaintRect: TRect); override;
    procedure SetParent(NewParent: TWinControl); override;
  public
  end;


implementation

uses betterControls, ragetheme, themes, Graphics;

procedure TNewSpeedButton.PaintBackground(var PaintRect: TRect);
var
  face, border: TColor;
begin
  if ShouldAppsUseDarkMode and darkmode then
  begin
    border:=clNone;
    case FState of
      bsHot:
      begin
        face:=rtBgHover;
        border:=rtBorderStrong;
      end;
      bsDown, bsExclusive:
      begin
        face:=rtBgSelected;
        border:=rtAccent;
      end;
      else
      begin
        if Flat then
          face:=Parent.GetRGBColorResolvingParent
        else
        begin
          face:=color;
          if FState=bsDisabled then border:=rtBorder else border:=rtBorderStrong;
        end;
      end;
    end;

    Canvas.Brush.Style:=bsSolid;
    Canvas.Brush.Color:=face;
    Canvas.FillRect(PaintRect);
    if border<>clNone then
    begin
      Canvas.Brush.Color:=border;
      Canvas.FrameRect(PaintRect);
    end;
    Canvas.Brush.Color:=face;
    Canvas.Font.Color:=rtText;
  end
  else
    inherited PaintBackground(paintrect);
end;

procedure TNewSpeedButton.SetParent(NewParent: TWinControl);
begin
  inherited SetParent(newparent);

  if (NewParent<>nil) and ShouldAppsUseDarkMode then
  begin
    darkmode:=true;
    color:=rtBgRaised;
  end;
end;

end.
