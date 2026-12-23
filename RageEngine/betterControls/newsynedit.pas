unit newSynEdit;

{$mode objfpc}{$H+}

interface

uses
  jwawindows, windows, Classes, SysUtils, Controls, StdCtrls, synedit, SynGutterChanges;

type
  TNewSynEdit=class(TSynEdit)
  private
  protected
    procedure ChildHandlesCreated; override;
  public
  end;

// the editor's background, gutter, selection and current line. Syntax colours belong to the highlighter
procedure RageStyleEditor(e: synedit.TSynEdit);


implementation

uses graphics, betterControls, ragetheme, ragenc;

procedure RageStyleEditor(e: synedit.TSynEdit);
var
  i: integer;
begin
  e.Color:=rtBgInput;
  e.Font.Color:=rtText;
  e.SelectedColor.Background:=rtBgSelected;
  // on a dark selection the syntax colours stay readable
  if RageDark then
    e.SelectedColor.Foreground:=clNone
  else
    e.SelectedColor.Foreground:=rtTextSelected;
  e.LineHighlightColor.Background:=rtBgSurface;
  e.RightEdgeColor:=rtBorder;
  e.FoldedCodeColor.Background:=clNone;
  e.FoldedCodeColor.Foreground:=rtTextMuted;
  e.FoldedCodeColor.FrameColor:=rtBorderStrong;

  e.Gutter.Color:=rtBgSurface;
  for i:=0 to e.Gutter.Parts.Count-1 do
  begin
    e.Gutter.Parts[i].MarkupInfo.Background:=rtBgSurface;
    e.Gutter.Parts[i].MarkupInfo.Foreground:=rtTextDisabled;
  end;
  e.RightGutter.Color:=rtBgSurface;
  // lines changed since the file was opened, and since it was saved
  if e.Gutter.ChangesPart<>nil then
  begin
    e.Gutter.ChangesPart.ModifiedColor:=rtWarning;
    e.Gutter.ChangesPart.SavedColor:=rtSuccess;
  end;
end;

procedure TNewSynEdit.ChildHandlesCreated;
begin
  inherited ChildHandlesCreated;
  if ShouldAppsUseDarkMode and (Parent<>nil) then
  begin
    AllowDarkModeForWindow(handle, 1);
    SetWindowTheme(handle, 'Explorer', nil);
    RageStyleEditor(self);
    RageFlatFrame(handle, rfList);
  end;
end;

end.
