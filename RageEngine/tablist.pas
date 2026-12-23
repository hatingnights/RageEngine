unit tablist;

{$mode delphi}

interface

uses
  Classes, SysUtils,controls,ExtCtrls,graphics, math;

type
  TTabChangeEvent=procedure(sender: TObject; oldselection: integer) of object;
  TTabCreateDestroyEvent=procedure(sender: TObject; tabIndex: integer) of object;

  TTablist=class;

  TControlWithArrows=class(TCustomControl)
  private
    tablist: TTablist;
  protected
    procedure MouseDown(Button: TMouseButton; Shift:TShiftState; X,Y:Integer); override;
  public
    leftArrowActive: boolean;
    rightArrowActive: boolean;
    arrowWidth: integer;
    procedure Paint; override;
  end;

  TTablist=class(TCustomControl)
  private
    fTabs: tstringlist;
    fmintabWidth: integer;
    fselectedTab: integer;
    fOnTabChange: TTabChangeEvent;
    fOnTabCreate: TTabCreateDestroyEvent;
    fOnTabDestroy: TTabCreateDestroyEvent;

    offset: integer; //defines how many tabs must be shifted to the left
    controlWithArrows: TControlWithArrows;

    function getTabWidth(i: integer): integer;
    function getTabXPos(i: integer): integer;

    procedure setSelectedTab(i: integer);
    function getTabData(i: integer):pointer;
    procedure setTabData(i: integer; p: pointer);
    function getCount: integer;
    function getTabText(i: integer): string;
    procedure setTabText(i: integer; s: string);

    procedure setCurrentTabData(data: pointer);
    function getCurrentTabData: pointer;

  protected
    procedure MouseDown(Button: TMouseButton; Shift:TShiftState; X,Y:Integer); override;
  public
    function AddTab(t: string):integer;
    function GetTabIndexAt(x,y: integer): integer;
    procedure RemoveTab(i: integer);
    procedure MoveTabLeft(i: integer);
    procedure MoveTabRight(i: integer);
    procedure goLeft();
    procedure goRight();
    procedure Paint; override;
    constructor Create(AOwner: TComponent); override;
    destructor Destroy; override;

    property TabData[Index: Integer]: pointer read getTabData write setTabData;
    property CurrentTabData: pointer read getCurrentTabData write setCurrentTabData;
  published
    property MinTabWidth: integer read fMinTabWidth write fMinTabWidth;
    property SelectedTab: integer read fSelectedTab write setSelectedTab;
    property TabText[Index: Integer]: string read getTabText write setTabText;
    property Count: integer read getCount;
    property OnTabChange: TTabChangeEvent read fOnTabChange write fOnTabChange;
    property OnTabCreate: TTabCreateDestroyEvent read fOnTabCreate write fOnTabCreate;
    property OnTabDestroy: TTabCreateDestroyEvent read fOnTabDestroy write fOnTabDestroy;
end;

implementation

uses betterControls, ragetheme;

function TTablist.getTabText(i: integer): string;
begin
  result:=fTabs[i];
end;

procedure TTablist.setTabText(i: integer; s: string);
begin
  fTabs[i]:=s;
  invalidate;
  repaint;
end;

function TTablist.getCount: integer;
begin
  result:=fTabs.count;
end;

function TTablist.getTabData(i: integer):pointer;
begin
  result:=nil;
  if (i<0) or (i>=fTabs.count) then
  begin
    exit;
  end;

  result:=ftabs.Objects[i];
end;

procedure TTablist.setTabData(i: integer; p: pointer);
begin
  if (i<0) or (i>=fTabs.count) then
  begin
    exit;
  end;

  ftabs.Objects[i]:=p;
end;

procedure TTablist.setCurrentTabData(data: pointer);
begin
  setTabData(fselectedTab, data);
end;

function TTablist.getCurrentTabData: pointer;
begin
  result:=getTabData(fselectedTab);
end;

procedure TTablist.setSelectedTab(i: integer);
var old: integer;
begin
  if fselectedTab>=Count then raise exception.create('Tablist: Invalid tab selected');

  old:=fSelectedTab;
  fSelectedTab:=i;

  invalidate;
  repaint;

  if (old<>fSelectedTab) and (assigned(fOnTabChange)) then
    fOnTabChange(self,old);
end;

function TTablist.getTabXPos(i: integer): integer;
var j: integer;
begin
  result:=0;
  for j:=0 to i-1 do
    inc(result, getTabWidth(j));
end;

function TTablist.GetTabIndexAt(x,y: integer): integer;
{
Returns the index of the tab at position x,y
If no tab, return -1
}
var
  i: integer;
  startx, stopx: integer;
begin
  result:=-1;

  startx:=0;

  for i:=offset to fTabs.Count-1 do
  begin
    stopx:=startx+getTabWidth(i);

    if InRange(x, startx, stopx) then exit(i);

    startx:=stopx;
  end;
end;

procedure TTablist.MouseDown(Button: TMouseButton; Shift:TShiftState; X,Y:Integer);
var i: integer;
begin
  if not enabled then exit;

  i:=GetTabIndexAt(x,y);
  if i<>-1 then
    selectedTab:=i;

  inherited MouseDown(button,shift,x,y);
end;

procedure TTablist.MoveTabLeft(i: integer);
var currenttab: pointer;
begin
  if i>0 then
  begin
    if fselectedTab=i then
      fselectedTab:=i-1
    else
    if fselectedTab=i-1 then
      fselectedTab:=i;

    fTabs.Move(i,i-1);

    invalidate;
    repaint;
  end;

end;

procedure TTablist.MoveTabRight(i: integer);
begin
  if i<ftabs.count-1 then
  begin
    if fselectedTab=i then
      fselectedTab:=i+1
    else
    if fselectedTab=i+1 then
      fselectedTab:=i;

    fTabs.Move(i,i+1);

    invalidate;
    repaint;
  end;


end;


procedure TTablist.RemoveTab(i: integer);
{
Assuming that the tabdata is already freed
}
var j: integer;
begin
  if assigned(fOnTabDestroy) then
    fOnTabDestroy(self, i);

  ftabs.Delete(i);

  //do a tabswitch without calling the onchange
  if fselectedTab=i then //if for some reason the current tab was deleted
    fselectedtab:=-1
  else
  begin
    if fselectedtab>i then
      fselectedtab:=fselectedtab-1;
  end;

  invalidate;
  repaint;
end;

function TTablist.AddTab(t: string): integer;
begin
  fTabs.Add(t.QuotedString(' '));
  result:=ftabs.count-1;

  if assigned(fOnTabCreate) then
    fOnTabCreate(self, result);

  invalidate;
  repaint;
end;

function TTabList.GetTabWidth(i: integer): integer;
begin
  result:=max(fmintabWidth, canvas.GetTextWidth(fTabs[i])+8);
end;

procedure TTablist.Paint;
var
  i,j: integer;
  lastx: integer;
  tabwidth: integer;
  selectedx: integer;
  oldstyle: TBrushStyle;
begin
  inherited Paint;

  lastx:=0;
  selectedx:=0;

  canvas.brush.color:=color;
  canvas.brush.style:=bsSolid;
  canvas.FillRect(ClientRect);
  canvas.font:=font;

  // a hairline under the tabs, broken by the selected one
  canvas.brush.color:=rtBorder;
  canvas.FillRect(0,height-1,width,height);

  //create a total of 'fTabs.count' tabs
  for j:=offset to fTabs.count-1 do
  begin
    i:=j-offset;
    tabwidth:=GetTabWidth(j);

    canvas.brush.style:=bsSolid;
    if j=fselectedTab then
    begin
      selectedx:=lastx;
      canvas.brush.color:=rtBgRaised;
      canvas.FillRect(lastx,0,lastx+tabwidth,height);
      canvas.brush.color:=rtAccent;
      canvas.FillRect(lastx,0,lastx+tabwidth,RageScale(2));
      canvas.font.color:=rtText;
    end
    else
    begin
      canvas.brush.color:=rtBorder;
      canvas.FillRect(lastx+tabwidth-1,4,lastx+tabwidth,height-5);
      canvas.font.color:=rtTextMuted;
    end;

    oldstyle:=canvas.Brush.Style;

    canvas.Brush.Style:=bsClear;
    Canvas.TextRect(rect(lastx, 0, lastx+tabWidth,height),lastx+((tabwidth div 2) - (canvas.TextWidth(ftabs[j]) div 2)),(height div 2)-(canvas.TextHeight(ftabs[j]) div 2),fTabs[j]);
    canvas.Brush.Style:=OldStyle;

    inc(lastx, tabwidth);
  end;

  if (offset>0) or (lastx>width) then //if there are more tabs than visible
  begin

    if controlWithArrows.Parent<>self.Parent then // ensure parent is the same
    begin                                         // (in case user decides to move tablist control)
      controlWithArrows.Parent:=self.Parent;
      controlWithArrows.arrowWidth:=(height div 6) * 5;
      controlWithArrows.Width:=controlWithArrows.arrowWidth*2+2;
      controlWithArrows.Height:=height;

      if self.Top<height then // check if there is room for it
      begin
        controlWithArrows.AnchorSideBottom.Side:=asrBottom;
        controlWithArrows.BorderSpacing.Right:=0;
      end;

      controlWithArrows.Invalidate;
    end;

    controlWithArrows.Visible:=true;

    if lastx>width then
      controlWithArrows.rightArrowActive:=true
    else
      controlWithArrows.rightArrowActive:=false;

    if (offset>0) then //can you scroll to the left
      controlWithArrows.leftArrowActive:=true
    else
      controlWithArrows.leftArrowActive:=false;

    controlWithArrows.Repaint

  end
  else
    controlWithArrows.Visible:=false;
end;

procedure TTablist.goLeft();
var i: integer;
begin
  //check if you can go left
  i:=ftabs.count-1;

  if getTabXPos(i-offset)+getTabWidth(i)>width then
    inc(offset);

  Repaint;
end;

procedure TTablist.goRight();
begin
  if offset>0 then
    dec(offset);

  Repaint;
end;

constructor TTablist.Create(AOwner: TComponent);
begin
  Inherited create(AOwner);
  fselectedTab:=0;
  fTabs:=TStringlist.create;
  fMinTabWidth:=80;

  controlWithArrows:=TControlWithArrows.Create(self);
  controlWithArrows.Visible:=false;
  controlWithArrows.tablist:=self;
  controlWithArrows.Anchors:=[akBottom,akRight];
  controlWithArrows.AnchorSideBottom.Control:=Self;
  controlWithArrows.AnchorSideBottom.Side:=asrTop;
  controlWithArrows.AnchorSideRight.Control:=Self;
  controlWithArrows.AnchorSideRight.Side:=asrRight;
  controlWithArrows.BorderSpacing.Right:=10;


end;

destructor TTablist.Destroy;
begin
  if fTabs<>nil then
    ftabs.free;

  inherited Destroy;
end;

procedure TControlWithArrows.Paint;

  procedure arrow(active: boolean; const points: array of TPoint);
  begin
    if active then
    begin
      canvas.pen.color:=rtText;
      canvas.brush.color:=rtText;
    end
    else
    begin
      canvas.pen.color:=rtTextDisabled;
      canvas.brush.color:=rtTextDisabled;
    end;
    canvas.Polygon(points);
  end;

begin
  inherited Paint;

  canvas.brush.color:=rtBgRaised;
  canvas.pen.color:=rtBorder;
  canvas.Rectangle(0,0,width,height);

  arrow(rightArrowActive, [point(Width-arrowWidth, 4), point(Width-arrowWidth, Height-4), point(Width-3, (Height div 2))]);
  arrow(leftArrowActive, [point(Width-(arrowWidth+2), 4), point(Width-(arrowWidth+2), Height-4), point(Width-(arrowWidth*2), (Height div 2))]);
end;

procedure TControlWithArrows.MouseDown(Button: TMouseButton; Shift:TShiftState; X,Y:Integer);
begin
  //clicked on an arrow
  if x>Width-arrowWidth-1 then
    tablist.goLeft()
  else
    tablist.goRight();
end;

end.

