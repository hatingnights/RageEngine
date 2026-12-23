unit newMainMenu;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, Controls, StdCtrls, Menus, Graphics;

type
  TNewMenuItem=class(TMenuItem)
  private
    fCustomFontColor: TColor;
  protected
    function DoDrawItem(ACanvas: TCanvas; ARect: TRect; AState: TOwnerDrawState): Boolean; override;
    procedure setCustomFontColor(newcolor: TColor); virtual;
  public
    constructor Create(TheOwner: TComponent); override;
  published
    property FontColor: TColor read fCustomFontColor write setCustomFontColor;
  end;


  TNewMainMenu=class(TMainMenu)
  private
    procedure firstshow(sender: TObject);
  protected
    procedure SetParentComponent(Value: TComponent); override;
  public
  end;


implementation

uses betterControls, ragetheme, forms, LCLType;

// the brushes live as long as the program: Windows keeps using them
var
  barBrush, menuBrush: HBRUSH;

procedure TNewMainMenu.firstshow(sender: TObject);
var m: Hmenu;
  mi: windows.MENUINFO;
  mia: windows.LPCMENUINFO;
begin
  if ShouldAppsUseDarkMode then
  begin
    m:=GetMenu(TCustomForm(sender).handle);

    if barBrush=0 then
    begin
      barBrush:=CreateSolidBrush(ColorToRGB(rtBgRaised));
      menuBrush:=CreateSolidBrush(ColorToRGB(rtBgMenu));
    end;

    // the drop-down menus have the grey Windows draws them with, the bar the theme's own:
    // first both, then the bar alone
    FillChar(mi, sizeof(mi), 0);
    mi.cbSize:=sizeof(mi);
    mi.fMask := MIM_BACKGROUND or MIM_APPLYTOSUBMENUS;
    mi.hbrBack:=menuBrush;
    mia:=@mi;
    if windows.SetMenuInfo(m,mia) then
    begin
      mi.fMask := MIM_BACKGROUND;
      mi.hbrBack:=barBrush;
      windows.SetMenuInfo(m,mia);

      AllowDarkModeForWindow(m,1);

      SetWindowTheme(m,'',nil);
      DrawMenuBar(TCustomForm(sender).handle);
    end;

  end;
end;

procedure TNewMainMenu.SetParentComponent(Value: TComponent);
begin
  inherited SetParentComponent(value);


  if ShouldAppsUseDarkMode and (value is tcustomform) then
    tcustomform(value).AddHandlerFirstShow(@firstshow);
end;

function TNewMenuItem.DoDrawItem(ACanvas: TCanvas; ARect: TRect; AState: TOwnerDrawState): Boolean;
var oldc: tcolor;

  bmp: Tbitmap;
  ts: TTextStyle;

  i: integer;
  lastvisible: integer;
begin
  result:=inherited DoDrawItem(ACanvas, ARect, AState);

  if acanvas=nil then exit;
  if parent=nil then exit;
  if parent.menu=nil then exit;

  if ShouldAppsUseDarkMode() and (result=false) then
  begin
    result:=Parent.Menu is TMainMenu;
    oldc:=acanvas.Brush.color;

    if result then
    begin
      // the item under the mouse or with its menu open is lifted
      if (odSelected in AState) or (odHotLight in AState) then
        acanvas.Brush.color:=rtBgHover
      else
        acanvas.Brush.color:=rtBgRaised;

      lastvisible:=-1;
      for i:=parent.count-1 downto 0 do
        if parent[i].Visible then
        begin
          lastvisible:=i;
          break;
        end;

      if MenuIndex=lastvisible then //name='MenuItem3' then
      begin
        if owner is TCustomForm then
          ARect.Width:=tcustomform(owner).width
        else
        begin
          ARect.Width:=acanvas.width-arect.Left;
        end;
      end;
      acanvas.FillRect(arect);


      if (odDisabled in AState) or (odGrayed in AState) then
        acanvas.font.color:=rtTextDisabled
      else
      if fCustomFontColor=clDefault then
        acanvas.font.color:=rtText
      else
        acanvas.font.color:=fCustomFontColor;

      ts:=acanvas.TextStyle;
      ts.ShowPrefix:=true;
      acanvas.Brush.Style:=bsSolid;
      acanvas.TextRect(arect,arect.left,arect.top,caption, ts);
      acanvas.Brush.color:=oldc;
    end;

    if (not result) and (caption='-') then
    begin
      acanvas.Brush.color:=rtBgMenu;
      acanvas.FillRect(arect);
      ts:=acanvas.TextStyle;
      ts.ShowPrefix:=true;
      acanvas.Brush.Style:=bsSolid;
      acanvas.pen.color:=rtBorder;
      acanvas.pen.Width:=1;
      acanvas.Line(arect.left+acanvas.TextWidth(' '), arect.CenterPoint.Y,arect.right-acanvas.TextWidth(' '), arect.CenterPoint.Y);
      acanvas.Brush.color:=oldc;
      result:=true;
    end;

  end;
end;

procedure TNewMenuItem.setCustomFontColor(newcolor: TColor);
begin
  fCustomFontColor:=newcolor;
  enabled:=not enabled; //repaints it
  enabled:=not enabled;
end;

constructor TNewMenuItem.Create(TheOwner: TComponent);
begin
  inherited Create(TheOwner);
  fCustomFontColor:=clDefault;
end;

end.

