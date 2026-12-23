unit newListBox;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, stdctrls, controls, messages, lmessages,
  Win32Extra, LCLClasses,LCLProc, LCLType, Types;

type
  TNewListBox=class(TListbox)
  private
    fThemedItems: boolean;
  protected
    procedure ChildHandlesCreated; override;
    procedure CreateWnd; override;
    procedure DrawItem(Index: Integer; ARect: TRect; State: TOwnerDrawState); override;
  public
  end;


implementation

uses graphics, Menus, Win32WSMenus, betterControls, ragetheme, ragenc;

procedure TNewListBox.CreateWnd;
begin
  // drawn here, so that the selection uses the theme's colour. Lists with their own drawing keep it
  if ShouldAppsUseDarkMode() and (Style=lbStandard) and (not Assigned(OnDrawItem)) then
  begin
    fThemedItems:=true;
    Style:=lbOwnerDrawFixed;
  end;
  inherited CreateWnd;
end;

procedure TNewListBox.DrawItem(Index: Integer; ARect: TRect; State: TOwnerDrawState);
var
  ts: TTextStyle;
  r: TRect;
begin
  if (not fThemedItems) or Assigned(OnDrawItem) then
  begin
    inherited DrawItem(Index, ARect, State);
    exit;
  end;

  Canvas.Brush.Style:=bsSolid;
  if odSelected in State then
    Canvas.Brush.Color:=rtBgSelected
  else
    Canvas.Brush.Color:=rtBgInput;
  Canvas.FillRect(ARect);

  if (Index<0) or (Index>=Items.Count) then exit;

  if not Enabled then
    Canvas.Font.Color:=rtTextDisabled
  else
    Canvas.Font.Color:=rtText;
  ts:=Canvas.TextStyle;
  ts.Layout:=tlCenter;
  ts.Opaque:=false;
  ts.SingleLine:=true;
  ts.ShowPrefix:=false;
  r:=ARect;
  inc(r.Left, RageScale(4));
  Canvas.Brush.Style:=bsClear;
  Canvas.TextRect(r, r.Left, r.Top, Items[Index], ts);
  Canvas.Brush.Style:=bsSolid;
end;

procedure TNewListBox.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;

  if ShouldAppsUseDarkMode() then
  begin
    AllowDarkModeForWindow(handle,1);
    SetWindowTheme(Handle, 'explorer', nil);

    Color:=rtBgInput;
    RageFlatFrame(handle, rfList);
  end;
end;


end.
