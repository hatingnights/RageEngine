unit newCheckListBox;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, CheckLst, controls, messages, lmessages,
  Win32Extra, LCLClasses,LCLProc, LCLType, stdctrls;

type
  TNewCheckListBox=class(TCheckListbox)
  private
  protected
    procedure ChildHandlesCreated; override;
    procedure RageDrawItem(var msg: TLMDrawItems); message LM_DRAWITEM;

  public
  end;


implementation

uses graphics, Menus, Win32WSMenus, betterControls, ragetheme, ragenc;

// the LCL draws the box with the Windows style and the selection in the system colour
procedure TNewCheckListBox.RageDrawItem(var msg: TLMDrawItems);
var
  item: PDrawItemStruct;
  index, size, x, y: integer;
  area, textarea: Windows.TRect;
  background, textcolor: TColor;
  fill: HBRUSH;
  w: UnicodeString;
begin
  item:=msg.DrawItemStruct;
  if (not ShouldAppsUseDarkMode()) or (Style<>lbStandard) or (item=nil) then
  begin
    inherited;
    exit;
  end;
  if item^.itemID=DWORD($FFFFFFFF) then exit;
  index:=item^.itemID;
  if Header[index] then
  begin
    inherited;
    exit;
  end;

  area:=item^.rcItem;
  if (item^.itemState and ODS_SELECTED)<>0 then background:=rtBgSelected else background:=rtBgInput;
  fill:=CreateSolidBrush(ColorToRGB(background));
  Windows.FillRect(item^._hDC, area, fill);
  DeleteObject(fill);

  size:=RageScale(14);
  if size>area.Bottom-area.Top then size:=area.Bottom-area.Top;
  x:=area.Left+RageScale(2);
  y:=(area.Top+area.Bottom-size) div 2;
  RageDrawListCheck(item^._hDC, x, y, size, State[index]<>cbUnchecked, background);

  if Enabled and ItemEnabled[index] then textcolor:=rtText else textcolor:=rtTextDisabled;
  textarea:=area;
  textarea.Left:=x+size+RageScale(6);
  SetBkMode(item^._hDC, TRANSPARENT);
  SetTextColor(item^._hDC, ColorToRGB(textcolor));
  w:=UTF8Decode(Items[index]);
  DrawTextW(item^._hDC, PWideChar(w), Length(w), textarea, DT_SINGLELINE or DT_VCENTER or DT_NOPREFIX);
end;

procedure TNewCheckListBox.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;



  if ShouldAppsUseDarkMode() then
  begin
    AllowDarkModeForWindow(handle,1);
    SetWindowTheme(Handle, 'explorer', nil);

    //font.color:=colorset.FontColor;
    Color:=rtBgInput;
    RageFlatFrame(handle, rfList);
  end;
end;


end.

