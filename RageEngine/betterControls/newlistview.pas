unit newListView;

{$mode objfpc}{$H+}

{
For people wondering WHY the first subitem has a black background when
highlighted and not the CE version released on the website:
lazarus 2.0.6(and 2.2.2): win32wscustomlistview.inc subfunction HandleListViewCustomDraw of
ListViewParentMsgHandler

originalcode:
if DrawInfo^.iSubItem = 0 then Exit;
DrawResult := ALV.IntfCustomDraw(dtSubItem, Stage,
  DrawInfo^.nmcd.dwItemSpec, DrawInfo^.iSubItem,
  ConvState(DrawInfo^.nmcd.uItemState), nil);


new code:
DrawResult := ALV.IntfCustomDraw(dtSubItem, Stage,
  DrawInfo^.nmcd.dwItemSpec, DrawInfo^.iSubItem,
  ConvState(DrawInfo^.nmcd.uItemState), nil);

if DrawInfo^.iSubItem = 0 then Exit;


}

interface

uses
  jwawindows, windows, Classes, SysUtils, ComCtrls, Controls, messages, lmessages, graphics,
  CommCtrl;

type
  TNewListView=class(ComCtrls.TListView)
  private
    fSubclassedParent: HWND;
    procedure setViewStyle(style: TViewStyle);
    function getViewStyle: TViewStyle;
    procedure pp(var msg: TMessage); message WM_NOTIFY;
    procedure themeHeader;
    procedure drawHeader(var msg: TMessage; p: LPNMCUSTOMDRAW);
    procedure watchParent;
  protected
    procedure ChildHandlesCreated; override;
    function CustomDraw(const ARect: TRect; AStage: TCustomDrawStage): Boolean;  override;
    function CustomDrawItem(AItem: TListItem; AState: TCustomDrawState; AStage: TCustomDrawStage): Boolean; override;
    function CustomDrawSubItem(AItem: TListItem; ASubItem: Integer; AState: TCustomDrawState; AStage: TCustomDrawStage): Boolean; override;

    procedure SetParent(NewParent: TWinControl); override;
  public
  published
    property ViewStyle: TViewStyle read getViewStyle write setViewStyle;
  end;


implementation

uses betterControls, ragetheme, ragenc, StdCtrls;

// A selected row of a report list, painted whole: the visual style would use the system's blue.
procedure PaintSelectedRow(list: HWND; dc: HDC; item: integer);
var
  bounds, r, icon: TRect;
  i, columns, fmt: integer;
  header: HWND;
  images: THandle;
  b: HBRUSH;
  exstyle, flags: DWORD;
  lvi: TLVItemW;
  col: TLVColumnW;
  buf: array[0..1023] of WideChar;

  procedure fill(const area: TRect; color: TColor);
  begin
    b:=CreateSolidBrush(ColorToRGB(color));
    windows.FillRect(dc, area, b);
    DeleteObject(b);
  end;

begin
  exstyle:=SendMessage(list, LVM_GETEXTENDEDLISTVIEWSTYLE, 0, 0);
  bounds:=Rect(LVIR_BOUNDS, 0, 0, 0);
  if SendMessage(list, LVM_GETITEMRECT, item, LPARAM(@bounds))=0 then exit;
  if (exstyle and LVS_EX_FULLROWSELECT)<>0 then
    fill(bounds, rtBgSelected)
  else
  begin
    fill(bounds, rtBgInput);
    r:=Rect(LVIR_LABEL, 0, 0, 0);
    SendMessage(list, LVM_GETITEMRECT, item, LPARAM(@r));
    fill(r, rtBgSelected);
  end;

  header:=ListView_GetHeader(list);
  columns:=SendMessage(header, HDM_GETITEMCOUNT, 0, 0);
  if columns<1 then columns:=1;
  SetBkMode(dc, TRANSPARENT);
  SetTextColor(dc, ColorToRGB(rtText));

  for i:=0 to columns-1 do
  begin
    if i=0 then
    begin
      r:=Rect(LVIR_LABEL, 0, 0, 0);
      SendMessage(list, LVM_GETITEMRECT, item, LPARAM(@r));
      inc(r.Left, 2);
    end
    else
    begin
      r:=Rect(LVIR_LABEL, i, 0, 0);
      SendMessage(list, LVM_GETSUBITEMRECT, item, LPARAM(@r));
      inc(r.Left, 6);
      dec(r.Right, 6);
    end;

    FillChar(lvi, sizeof(lvi), 0);
    lvi.iSubItem:=i;
    lvi.pszText:=@buf[0];
    lvi.cchTextMax:=Length(buf);
    buf[0]:=#0;
    SendMessage(list, LVM_GETITEMTEXTW, item, LPARAM(@lvi));

    FillChar(col, sizeof(col), 0);
    col.mask:=LVCF_FMT;
    fmt:=0;
    if SendMessage(list, LVM_GETCOLUMNW, i, LPARAM(@col))<>0 then
      fmt:=col.fmt and LVCFMT_JUSTIFYMASK;
    flags:=DT_SINGLELINE or DT_VCENTER or DT_END_ELLIPSIS or DT_NOPREFIX;
    if fmt=LVCFMT_RIGHT then flags:=flags or DT_RIGHT;
    if fmt=LVCFMT_CENTER then flags:=flags or DT_CENTER;
    DrawTextW(dc, @buf[0], -1, r, flags);
  end;

  // the icon and the check box of the row
  icon:=Rect(LVIR_ICON, 0, 0, 0);
  SendMessage(list, LVM_GETITEMRECT, item, LPARAM(@icon));
  images:=SendMessage(list, LVM_GETIMAGELIST, LVSIL_SMALL, 0);
  if images<>0 then
  begin
    FillChar(lvi, sizeof(lvi), 0);
    lvi.mask:=LVIF_IMAGE;
    lvi.iItem:=item;
    if (SendMessage(list, LVM_GETITEMW, 0, LPARAM(@lvi))<>0) and (lvi.iImage>=0) then
      ImageList_Draw(images, lvi.iImage, dc, icon.Left, icon.Top, ILD_TRANSPARENT);
  end;
  if (exstyle and LVS_EX_CHECKBOXES)<>0 then
  begin
    i:=RageScale(14);
    r.Left:=icon.Left-i-RageScale(2);
    r.Top:=(bounds.Top+bounds.Bottom-i) div 2;
    r.Right:=r.Left+i;
    r.Bottom:=r.Top+i;
    if (SendMessage(list, LVM_GETITEMSTATE, item, LVIS_STATEIMAGEMASK) shr 12)=2 then
      RageDrawCheck(dc, r, cbChecked, true, false, false, rtBgSelected)
    else
      RageDrawCheck(dc, r, cbUnchecked, true, false, false, rtBgSelected);
  end;
end;

// The list view asks its parent how to draw each row. The answer of the LCL is taken first,
// then a selected row gets the theme's selection colour instead of the system's.
var
  ParentProcAddress: TRageSubclassProc;

function ParentProc(h: HWND; msg: UINT; wp: WPARAM; lp: LPARAM; id: UINT_PTR; data: DWORD_PTR): LRESULT; stdcall;
var
  cd: LPNMLVCUSTOMDRAW;
  list: HWND;
  style: DWORD;
begin
  if msg=WM_NCDESTROY then
  begin
    RemoveWindowSubclass(h, ParentProcAddress, id);
    exit(DefSubclassProc(h, msg, wp, lp));
  end;

  result:=DefSubclassProc(h, msg, wp, lp);

  if (msg=WM_NOTIFY) and (LPNMHDR(lp)^.hwndFrom=HWND(data)) and (LPNMHDR(lp)^.code=UINT(NM_CUSTOMDRAW)) then
  begin
    list:=HWND(data);
    cd:=LPNMLVCUSTOMDRAW(lp);
    style:=GetWindowLong(list, GWL_STYLE);
    // other views and lists that draw themselves are left alone
    if ((style and LVS_TYPEMASK)<>LVS_REPORT) or ((style and LVS_OWNERDRAWFIXED)<>0) then exit;
    case cd^.nmcd.dwDrawStage of
      CDDS_PREPAINT: result:=result or CDRF_NOTIFYITEMDRAW;
      CDDS_ITEMPREPAINT:
        if (SendMessage(list, LVM_GETITEMSTATE, cd^.nmcd.dwItemSpec, LVIS_SELECTED) and LVIS_SELECTED)<>0 then
        begin
          PaintSelectedRow(list, cd^.nmcd.hdc, cd^.nmcd.dwItemSpec);
          result:=CDRF_SKIPDEFAULT;
        end;
    end;
  end;
end;

procedure TNewListView.watchParent;
var p: HWND;
begin
  if not HandleAllocated then exit;
  p:=windows.GetParent(Handle);
  if p=0 then exit;
  SetWindowSubclass(p, @ParentProc, UINT_PTR(Handle), DWORD_PTR(Handle));
  fSubclassedParent:=p;
end;

procedure TNewListView.themeHeader;
var h: THandle;
begin
  h:=ListView_GetHeader(handle);
  if (h<>0) and (h<>INVALID_HANDLE_VALUE) then
  begin
    AllowDarkModeForWindow(h, 1);
    SetWindowTheme(h, 'ItemsView',nil);
  end;
end;

procedure TNewListView.SetParent(NewParent: TWinControl);
begin
  inherited SetParent(newparent);

  if ShouldAppsUseDarkMode and (parent<>nil) and (viewstyle=vsReport) and (not (csReadingState in ControlState)) then
    themeHeader;
end;

procedure TNewListView.setViewStyle(style: TViewStyle);
var
  olds: TViewstyle;

  cs: Tcontrolstate;
begin
  olds:=viewstyle;
  inherited ViewStyle:=style;

  if ShouldAppsUseDarkMode() then
  begin
    cs:=ControlState;

    if (parent<>nil) and (olds<>style) and (style=vsReport) and (not (csReadingState in cs)) then
      themeHeader;
  end;
end;

function TNewListView.getViewStyle: TViewStyle;
begin
  result:=inherited ViewStyle;
end;

function TNewListView.CustomDraw(const ARect: TRect; AStage: TCustomDrawStage): Boolean;
begin
  if ShouldAppsUseDarkMode then Canvas.Brush.style:=bsClear;
  result:=inherited customdraw(ARect, AStage);
end;

function TNewListView.CustomDrawItem(AItem: TListItem; AState: TCustomDrawState; AStage: TCustomDrawStage): Boolean;
begin
  if ShouldAppsUseDarkMode then Canvas.Brush.style:=bsClear;
  result:=inherited CustomDrawItem(AItem, AState, AStage);
end;

function TNewListView.CustomDrawSubItem(AItem: TListItem; ASubItem: Integer; AState: TCustomDrawState; AStage: TCustomDrawStage): Boolean;
begin
  if ShouldAppsUseDarkMode then Canvas.Brush.style:=bsClear;
  result:=inherited CustomDrawSubItem(AItem, ASubItem, AState, AStage);
end;


procedure TNewListView.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;

  if ShouldAppsUseDarkMode then
  begin
    if parent<>nil then
    begin
      AllowDarkModeForWindow(handle, 1);
      SetWindowTheme(handle, 'Explorer', nil);

      Font.color:=rtText;
      Color:=rtBgInput;
      GridLines:=false;   // the system draws them almost white

      themeHeader;
      watchParent;
      RageFlatFrame(handle, rfList);
    end;

  end;
end;

// column headers: flat, muted text, a hairline below
procedure TNewListView.drawHeader(var msg: TMessage; p: LPNMCUSTOMDRAW);
var
  columnid, i, right: integer;
  c: tcolor;
  r, last: TRect;
  s: UnicodeString;
  flags: UINT;
  header: HWND;
  b: HBRUSH;

  procedure fill(const area: TRect; color: TColor);
  begin
    b:=CreateSolidBrush(ColorToRGB(color));
    windows.FillRect(p^.hdc, area, b);
    DeleteObject(b);
  end;

begin
  header:=p^.hdr.hwndFrom;
  case p^.dwDrawStage of
    CDDS_PREPAINT: msg.Result:=CDRF_NOTIFYITEMDRAW or CDRF_NOTIFYPOSTPAINT;

    CDDS_ITEMPREPAINT:
    begin
      columnid:=p^.dwItemSpec;
      if (columnid<0) or (columnid>=columncount) then
      begin
        msg.Result:=CDRF_DODEFAULT;
        exit;
      end;

      r:=p^.rc;
      if (p^.uItemState and CDIS_SELECTED)<>0 then fill(r, rtBgInput)
      else if (p^.uItemState and CDIS_HOT)<>0 then fill(r, rtBgHover)
      else fill(r, rtBgRaised);
      fill(Rect(r.Right-1, r.Top+RageScale(4), r.Right, r.Bottom-RageScale(4)), rtBorder);
      fill(Rect(r.Left, r.Bottom-1, r.Right, r.Bottom), rtBorder);

      if column[columnid].tag<>0 then
        c:=column[columnid].tag
      else
        c:=rtTextMuted;

      SetTextColor(p^.hdc, ColorToRGB(c));
      SetBkMode(p^.hdc, TRANSPARENT);
      s:=UTF8Decode(column[columnid].Caption);
      flags:=DT_SINGLELINE or DT_VCENTER or DT_END_ELLIPSIS or DT_NOPREFIX;
      case column[columnid].Alignment of
        taRightJustify: flags:=flags or DT_RIGHT;
        taCenter: flags:=flags or DT_CENTER;
        else flags:=flags or DT_LEFT;
      end;
      inc(r.Left, RageScale(4));
      dec(r.Right, RageScale(2));
      DrawTextW(p^.hdc, PWideChar(s), Length(s), r, flags);
      msg.Result:=CDRF_SKIPDEFAULT;
    end;

    CDDS_POSTPAINT:
    begin
      // the part of the header after the last column
      right:=0;
      for i:=0 to columncount-1 do
        if (SendMessage(header, HDM_GETITEMRECT, i, LPARAM(@last))<>0) and (last.Right>right) then
          right:=last.Right;
      windows.GetClientRect(header, r);
      if right<r.Right then
      begin
        r.Left:=right;
        fill(r, rtBgRaised);
        fill(Rect(r.Left, r.Bottom-1, r.Right, r.Bottom), rtBorder);
      end;
      msg.Result:=CDRF_DODEFAULT;
    end;
  end;
end;

procedure TNewListView.pp(var msg: TMessage);
var
  p1: LPNMHDR;
  p2: LPNMCUSTOMDRAW;
  columnid: integer;
  c: tcolor;
begin

    p1:=LPNMHDR(msg.lparam);
    if p1^.code=UINT(NM_CUSTOMDRAW) then
    begin
      p2:=LPNMCUSTOMDRAW(msg.lParam);

      if ShouldAppsUseDarkMode then
      begin
        drawHeader(msg, p2);
        exit;
      end;

      case p2^.dwDrawStage of
        CDDS_PREPAINT: msg.Result:=CDRF_NOTIFYITEMDRAW;
        CDDS_ITEMPREPAINT:
        begin
          msg.result:=CDRF_DODEFAULT;
          columnid:=p2^.dwItemSpec;

          if (columnid>=0) and (columnid<columncount) and (column[columnid].tag<>0) then
            c:=column[columnid].tag
          else
            c:=clWindowtext;


          SetTextColor(p2^.hdc, c);
        end;
      end;
    end;

end;


initialization
  ParentProcAddress:=@ParentProc;

end.
