unit newvirtualstringtree;

{$mode ObjFPC}{$H+}

interface

uses
  Classes, SysUtils, graphics, laz.VirtualTrees,JwaUxTheme;

type
  TNewLazVirtualStringTree=class(TLazVirtualStringTree)
  private
    procedure ohdqe(Sender: TVTHeader; var PaintInfo: THeaderPaintInfo; var Elements: THeaderPaintElements);
    procedure oahd(Sender: TVTHeader; var PaintInfo: THeaderPaintInfo; const Elements: THeaderPaintElements);
  protected
    procedure ChildHandlesCreated; override;
  end;

implementation

uses betterControls, ragetheme, ragenc;

procedure TNewLazVirtualStringTree.ohdqe(Sender: TVTHeader; var PaintInfo: THeaderPaintInfo; var Elements: THeaderPaintElements);
begin
  Elements:=Elements+[hpeBackground];
end;

procedure TNewLazVirtualStringTree.oahd(Sender: TVTHeader; var PaintInfo: THeaderPaintInfo; const Elements: THeaderPaintElements);
begin
  if hpeBackground in elements then
  begin
    //drawing background
    paintinfo.TargetCanvas.brush.color:=rtBgRaised;
    paintinfo.TargetCanvas.FillRect(PaintInfo.PaintRectangle);
    paintinfo.TargetCanvas.brush.color:=rtBorder;
    with PaintInfo.PaintRectangle do
    begin
      paintinfo.TargetCanvas.FillRect(Left, Bottom-1, Right, Bottom);
      if PaintInfo.Column<>nil then
        paintinfo.TargetCanvas.FillRect(Right-1, Top+RageScale(4), Right, Bottom-RageScale(4));
    end;
  end;
end;

procedure TNewLazVirtualStringTree.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;

  if ShouldAppsUseDarkMode and (parent<>nil) then
  begin
    AllowDarkModeForWindow(handle, 1);
    SetWindowTheme(Handle, 'explorer', nil);

    color:=rtBgInput;
    font.color:=rtText;

    Header.Background:=rtBgRaised;
    Header.Font.color:=rtTextMuted;
    header.style:=hsPlates;

    header.Options:=header.Options+[hoOwnerDraw];
    OnHeaderDrawQueryElements:=@ohdqe;
    OnAdvancedHeaderDraw:=@oahd;

    colors.FocusedSelectionColor:=rtBgSelected;
    colors.FocusedSelectionBorderColor:=rtBgSelected;
    colors.UnfocusedSelectionColor:=rtBgHover;
    colors.UnfocusedSelectionBorderColor:=rtBgHover;
    colors.SelectionTextColor:=rtText;
    colors.TreeLineColor:=rtBorder;
    colors.GridLineColor:=rtBorder;

    RageFlatFrame(handle, rfList);
  end;
end;

end.

