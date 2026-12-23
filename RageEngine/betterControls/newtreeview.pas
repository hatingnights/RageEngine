unit newTreeView; //for some reason parentfont does not work

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, Controls, StdCtrls,  ComCtrls, CommCtrl;

type
  TNewTreeView=class(TTreeView)
  private
  protected
    procedure ChildHandlesCreated; override;
  public
  end;


implementation

uses betterControls, ragetheme, ragenc, Graphics;

procedure TNewTreeView.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;

  if ShouldAppsUseDarkMode and (parent<>nil) then
  begin
    ToolTips:=false;
    AllowDarkModeForWindow(handle, 1);
    SetWindowTheme(Handle, 'explorer', nil);

    font.color:=rtText;
    color:=rtBgInput;
    BackgroundColor:=rtBgInput;
    SelectionColor:=rtBgSelected;
    SelectionFontColor:=rtText;
    SelectionFontColorUsed:=true;

    TreeLineColor:=rtBorder;
    ExpandSignColor:=rtTextMuted;

    options:=options-[tvoThemedDraw];

    RageFlatFrame(handle, rfList);

  end;
end;


end.

