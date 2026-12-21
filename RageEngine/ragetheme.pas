unit ragetheme;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Graphics, Controls, Forms, StdCtrls, ExtCtrls,
  ComCtrls;

const
  RAGE_BG_DARK      = $00161212; // #121216 (BGR)
  RAGE_BG_PANEL     = $00221A1A; // #1A1A22
  RAGE_BG_INPUT     = $002D2322; // #22232D
  RAGE_BORDER       = $003C302E; // #2E303C
  RAGE_ACCENT       = $00006EF8; // #F86E00 (Rage Studios primary orange)
  RAGE_TEXT_PRIMARY = $00F0EAE6; // #E6EAF0
  RAGE_TEXT_MUTED   = $00AF9C96; // #969CAF

procedure ApplyRageTheme(Root: TWinControl);

implementation

procedure StyleControl(C: TControl);
var
  i: Integer;
begin
  if C is TForm then
  begin
    TForm(C).Color := RAGE_BG_DARK;
    TForm(C).Font.Color := RAGE_TEXT_PRIMARY;
    TForm(C).Font.Name := 'Segoe UI';
  end
  else if C is TPanel then
  begin
    TPanel(C).Color := RAGE_BG_PANEL;
    TPanel(C).Font.Color := RAGE_TEXT_PRIMARY;
  end
  else if C is TLabel then
  begin
    TLabel(C).Font.Color := RAGE_TEXT_PRIMARY;
  end
  else if C is TEdit then
  begin
    TEdit(C).Color := RAGE_BG_INPUT;
    TEdit(C).Font.Color := RAGE_TEXT_PRIMARY;
    TEdit(C).Font.Name := 'Consolas';
  end
  else if C is TMemo then
  begin
    TMemo(C).Color := RAGE_BG_INPUT;
    TMemo(C).Font.Color := RAGE_TEXT_PRIMARY;
    TMemo(C).Font.Name := 'Consolas';
  end
  else if C is TListView then
  begin
    TListView(C).Color := RAGE_BG_INPUT;
    TListView(C).Font.Color := RAGE_TEXT_PRIMARY;
    TListView(C).Font.Name := 'Consolas';
  end
  else if C is TCheckBox then
  begin
    TCheckBox(C).Font.Color := RAGE_TEXT_PRIMARY;
  end;

  if C is TWinControl then
  begin
    for i := 0 to TWinControl(C).ControlCount - 1 do
      StyleControl(TWinControl(C).Controls[i]);
  end;
end;

procedure ApplyRageTheme(Root: TWinControl);
begin
  if Root <> nil then
    StyleControl(Root);
end;

end.
