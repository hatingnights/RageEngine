unit newComboBox;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, stdctrls, controls, messages, lmessages,
  Win32Extra, LCLClasses,LCLProc, graphics, LCLType, Types;

type
  TNewComboBox=class(TComboBox)
  private
    creatingBrush: boolean;
    fThemedItems: boolean;
  protected
    procedure SetStyle(Val: TComboBoxStyle); override;
    procedure CreateBrush; override;
    procedure CreateWnd; override;
    procedure DrawItem(Index: Integer; ARect: TRect; State: TOwnerDrawState); override;

  public
  end;

var
  OriginalComboboxListHandler: ptruint;
  comboBoxdefaultBrush: TBrush;

function ComboboxListSubClass(wnd:HWND; msg:UINT; _wparam:WPARAM; _lparam:LPARAM):LRESULT; stdcall;

implementation

uses Menus, Win32WSMenus, betterControls, ragetheme, ragenc;

procedure TNewComboBox.CreateWnd;
begin
  // the items are drawn here, so that the selection uses the theme's colour. The LCL only
  // asks for that when Style says owner draw; each style keeps the behaviour it had
  if ShouldAppsUseDarkMode() and (not Assigned(OnDrawItem)) then
    case Style of
      csDropDown: begin fThemedItems:=true; Style:=csOwnerDrawEditableFixed; end;
      csDropDownList: begin fThemedItems:=true; Style:=csOwnerDrawFixed; end;
    end;
  inherited CreateWnd;
end;

procedure TNewComboBox.DrawItem(Index: Integer; ARect: TRect; State: TOwnerDrawState);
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
  // the closed box is a field, a selected row of the open list is a selection
  if (odSelected in State) and (not (odComboBoxEdit in State)) then
    Canvas.Brush.Color:=rtBgSelected
  else
    Canvas.Brush.Color:=rtBgInput;
  Canvas.FillRect(ARect);

  if (Index<0) or (Index>=Items.Count) then exit;

  if (not Enabled) or (odDisabled in State) then
    Canvas.Font.Color:=rtTextDisabled
  else
    Canvas.Font.Color:=rtText;
  ts:=Canvas.TextStyle;
  ts.Layout:=tlCenter;
  ts.Opaque:=false;
  ts.SingleLine:=true;
  ts.ShowPrefix:=false;
  r:=ARect;
  inc(r.Left, RageScale(3));
  Canvas.Brush.Style:=bsClear;
  Canvas.TextRect(r, r.Left, r.Top, Items[Index], ts);
  Canvas.Brush.Style:=bsSolid;
end;


function ComboboxListSubClass(wnd:HWND; msg:UINT; _wparam:WPARAM; _lparam:LPARAM):LRESULT; stdcall;
var f: HWND;
begin
  if msg=WM_CTLCOLORLISTBOX then
  begin
    SetTextColor(_wparam, ColorToRGB(rtText));
    SetBkColor(_wparam, ColorToRGB(rtBgInput));
    exit(comboBoxdefaultBrush.handle);
  end;

  result:=CallWindowProc(WNDPROC(OriginalComboboxListHandler), wnd, msg, _wparam, _lparam);

  // the flat frame goes on top of what the visual style drew
  case msg of
    WM_PAINT, WM_MOUSEMOVE, $2A3 {WM_MOUSELEAVE}:
    begin
      f:=windows.GetFocus;
      RagePaintClientFrame(wnd, (f=wnd) or ((f<>0) and IsChild(wnd, f)));
    end;
    WM_SETFOCUS, WM_KILLFOCUS:
      InvalidateRect(wnd, nil, false);
  end;
end;

procedure TNewComboBox.SetStyle(Val: TComboBoxStyle);
var
  cbi: TCOMBOBOXINFO;
begin
  inherited SetStyle(val);

  if ShouldAppsUseDarkMode then
  begin
    if BrushCreated and HandleAllocated then
    begin
      cbi.cbSize:=sizeof(cbi);
      if GetComboBoxInfo(handle, @cbi) then
      begin

        AllowDarkModeForWindow(cbi.hwndCombo,1);
        AllowDarkModeForWindow(cbi.hwndItem,1);
        AllowDarkModeForWindow(cbi.hwndList,1);

        SetWindowTheme(cbi.hwndCombo, 'cfd', nil);
        SetWindowTheme(cbi.hwndItem, 'cfd', nil);
        SetWindowTheme(cbi.hwndList, 'explorer', nil);

        if OriginalComboboxListHandler=0 then
          OriginalComboboxListHandler:=SetWindowLongPtr(cbi.hwndCombo, GWLP_WNDPROC, UINT_PTR(@ComboboxListSubClass))
        else
          SetWindowLongPtr(cbi.hwndCombo, GWLP_WNDPROC, UINT_PTR(@ComboboxListSubClass));

      end;
    end;
  end;
end;

procedure TNewComboBox.CreateBrush;
var
  cbi: TCOMBOBOXINFO;
begin
  if ShouldAppsUseDarkMode then
  begin
    if creatingBrush then
      exit;

    inherited CreateBrush;

    creatingBrush:=true;
    cbi.cbSize:=sizeof(cbi);
    if GetComboBoxInfo(handle, @cbi) then
    begin

      AllowDarkModeForWindow(cbi.hwndCombo,1);
      AllowDarkModeForWindow(cbi.hwndItem,1);
      AllowDarkModeForWindow(cbi.hwndList,1);

      SetWindowTheme(cbi.hwndCombo, 'cfd', nil);
      SetWindowTheme(cbi.hwndItem, 'cfd', nil);
      SetWindowTheme(cbi.hwndList, 'explorer', nil);

      if OriginalComboboxListHandler=0 then
        OriginalComboboxListHandler:=SetWindowLongPtr(cbi.hwndCombo, GWLP_WNDPROC, UINT_PTR(@ComboboxListSubClass))
      else
        SetWindowLongPtr(cbi.hwndCombo, GWLP_WNDPROC, UINT_PTR(@ComboboxListSubClass));

    end;




    brush.color:=ColorSet.EditBackground;
    font.color:=colorset.FontColor;

    if comboboxdefaultBrush=nil then
    begin
      comboboxdefaultBrush:=TBrush.Create;
      comboboxdefaultBrush.Assign(brush);
    end;
    creatingbrush:=false;

  end
  else
    inherited createbrush;
end;



end.

