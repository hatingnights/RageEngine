unit ragemainlayout;

{ Arrangement of the main window: a toolbar, the result list beside the scan
  options, one row of actions under them, the address table and a status bar.

  Only positions, anchors and looks change here. Every component keeps its name
  and its place in the object tree: scripts, tables and trainers look for them. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Controls, ComCtrls, MainUnit, betterControls;

// called once, while the main window is being shown
procedure RageArrangeMainForm(f: TMainForm);
// keeps the value field on the same right edge as the rest, with or without the second value
procedure RageValueRightEdge(f: TMainForm);
// the progress bar is only there while a scan runs
procedure RageScanning(f: TMainForm; scanning: boolean);
// segment widths in proportion, the last one always wide enough for its text
procedure RageSizeStatusBar(bar: betterControls.TStatusBar);
// draws one segment in the accent colour, or back to the muted text
procedure RageStatusAccent(bar: betterControls.TStatusBar; panel: integer; accent: boolean);

// call when the smallest height of the scan area is known or changes
procedure RageSizeMinHeight(f: TMainForm);

implementation

uses
  Math, Forms, StdCtrls, ExtCtrls, Buttons, Graphics, IntfGraphics, FPImage, GraphType,
  ragetheme, ragetoolicons, newStatusBar;

type
  TMainLayout = class(TComponent)
  private
    FForm: TMainForm;
    procedure ScanButtonsChanged(Sender: TObject);
    procedure StatusResized(Sender: TObject);
  end;

// the filled button is the next step: First Scan until a scan exists, then Next Scan
procedure TMainLayout.ScanButtonsChanged(Sender: TObject);
begin
  FForm.btnNewScan.Primary := not FForm.btnNextScan.Enabled;
  FForm.btnNewScan.Invalidate;
end;

procedure TMainLayout.StatusResized(Sender: TObject);
begin
  RageSizeStatusBar(betterControls.TStatusBar(Sender));
end;

function S(px: integer): integer;
begin
  Result := RageScale(px);
end;

// forget how a control was placed before
procedure Loose(c: TControl);
var
  k: TAnchorKind;
begin
  c.Anchors := [];
  for k := Low(TAnchorKind) to High(TAnchorKind) do
    c.AnchorSide[k].Control := nil;
  c.BorderSpacing.Around := 0;
  c.BorderSpacing.Left := 0;
  c.BorderSpacing.Top := 0;
  c.BorderSpacing.Right := 0;
  c.BorderSpacing.Bottom := 0;
end;

// one of the monochrome icons, in the colour of the text
procedure SetIcon(b: TSpeedButton; icon: TRageIcon);
var
  size, x, y, i, wanted: integer;
  img: TLazIntfImage;
  bmp: TBitmap;
  c: TFPColor;
  alpha: byte;
  tint: TColor;
begin
  // the drawn size closest to 20 pixels at 96 dpi
  wanted := S(20);
  size := RageIconSizes[0];
  for i := 1 to High(RageIconSizes) do
    if abs(RageIconSizes[i] - wanted) < abs(size - wanted) then
      size := RageIconSizes[i];
  tint := ColorToRGB(rtText);

  img := TLazIntfImage.Create(size, size, [riqfRGB, riqfAlpha]);
  bmp := TBitmap.Create;
  try
    img.CreateData;
    for y := 0 to size - 1 do
      for x := 0 to size - 1 do
      begin
        i := y * size + x;
        case size of
          20: alpha := RageIcons20[icon, i];
          30: alpha := RageIcons30[icon, i];
        else
          alpha := RageIcons40[icon, i];
        end;
        c.Red := (tint and $FF) * 257;
        c.Green := ((tint shr 8) and $FF) * 257;
        c.Blue := ((tint shr 16) and $FF) * 257;
        c.Alpha := alpha * 257;
        img.Colors[x, y] := c;
      end;
    bmp.LoadFromIntfImage(img);
    b.Images := nil;
    b.ImageIndex := -1;
    b.Glyph.Assign(bmp);
  finally
    bmp.Free;
    img.Free;
  end;
end;

function TextW(f: TMainForm; const text: string): integer;
var
  b: TBitmap;
begin
  b := TBitmap.Create;
  try
    b.Canvas.Font := f.Font;
    Result := b.Canvas.TextWidth(text);
  finally
    b.Free;
  end;
end;

procedure SizeButton(f: TMainForm; b: TControl; height, minwidth: integer);
var
  w: integer;
begin
  w := Max(minwidth, TextW(f, b.Caption) + S(28));
  b.AutoSize := False;
  b.Constraints.MinWidth := 0;
  b.Width := w;
  b.Height := height;
end;

procedure Muted(const labels: array of TControl);
var
  i: integer;
begin
  for i := 0 to High(labels) do
    labels[i].Font.Color := rtTextMuted;
end;

procedure RageArrangeMainForm(f: TMainForm);
var
  layout: TMainLayout;
  line: TShape;
  column, labels, margin: integer;
begin
  layout := TMainLayout.Create(f);
  layout.FForm := f;
  margin := S(12);

  SetIcon(f.sbOpenProcess, riProcess);
  SetIcon(f.LoadButton, riFolder);
  SetIcon(f.SaveButton, riDisk);
  SetIcon(f.SpeedButton3, riAdd);
  SetIcon(f.SpeedButton2, riTrash);
  SetIcon(f.sbClearActiveMemory, riCross); // empties the working set: nothing to warn about
  f.sbClearActiveMemory.AutoSize := False; // sized from a drawn glyph it comes out 10 pixels
  f.sbClearActiveMemory.Width := S(24);
  f.sbClearActiveMemory.Height := S(20);

  f.Panel5.DisableAutoSizing;
  try
    // ---- toolbar ---------------------------------------------------------------------------
    f.sbOpenProcess.Flat := True;
    f.LoadButton.Flat := True;
    f.SaveButton.Flat := True;

    Loose(f.Panel7);   // the panel around "Open process": it pulses until one is open
    f.Panel7.AnchorParallel(akLeft, margin - f.sbOpenProcess.BorderSpacing.Around, f.Panel5);
    f.Panel7.AnchorParallel(akTop, S(2), f.Panel5);

    Loose(f.LoadButton);
    f.LoadButton.AnchorToNeighbour(akLeft, S(2), f.Panel7);
    f.LoadButton.AnchorVerticalCenterTo(f.Panel7);
    Loose(f.SaveButton);
    f.SaveButton.AnchorToNeighbour(akLeft, S(2), f.LoadButton);
    f.SaveButton.AnchorVerticalCenterTo(f.Panel7);

    // no large logo: the window already has its icon
    f.Logo.Visible := False;
    f.LogoPanel.Align := alNone;
    Loose(f.LogoPanel);
    f.LogoPanel.AnchorParallel(akRight, margin, f.Panel5);
    f.LogoPanel.AnchorVerticalCenterTo(f.Panel7);
    Loose(f.SettingsButton);
    f.SettingsButton.AnchorParallel(akLeft, 0, f.LogoPanel);
    f.SettingsButton.AnchorParallel(akTop, 0, f.LogoPanel);
    SizeButton(f, f.SettingsButton, S(28), S(80));
    f.SettingsButton.Flat := False;

    Loose(f.ProcessLabel);
    f.ProcessLabel.Font.Style := [fsBold];
    f.ProcessLabel.AnchorToNeighbour(akLeft, margin, f.SaveButton);
    f.ProcessLabel.AnchorToNeighbour(akRight, margin, f.LogoPanel);
    f.ProcessLabel.AnchorVerticalCenterTo(f.Panel7);

    line := TShape.Create(f);
    line.Name := 'RageToolbarLine';
    line.Parent := f.Panel5;
    line.Height := 1;
    line.Pen.Color := rtBorder;
    line.Brush.Color := rtBorder;
    line.AnchorParallel(akLeft, 0, f.Panel5);
    line.AnchorParallel(akRight, 0, f.Panel5);
    line.AnchorToNeighbour(akTop, S(2), f.Panel7);

    // a thin bar on that line, only during a scan
    Loose(f.ProgressBar);
    f.ProgressBar.Height := S(3);
    f.ProgressBar.AnchorParallel(akLeft, 0, f.Panel5);
    f.ProgressBar.AnchorParallel(akRight, 0, f.Panel5);
    f.ProgressBar.AnchorToNeighbour(akTop, S(1), f.Panel7);
    f.ProgressBar.BringToFront;
    f.ProgressBar.Visible := False;

    // ---- right column: scan actions, value, types, options ----------------------------------
    // the labels of the value and type fields sit inside the column, left of them
    labels := Max(Max(f.lblValueType.Width, f.lblScanType.Width), f.pnlScanValueOptions.Width);
    column := Max(S(232), f.cbPauseWhileScanning.Width + S(24));
    column := Max(column, labels + S(8) + f.VarType.Constraints.MinWidth);

    Loose(f.Panel9);
    f.Panel9.AnchorParallel(akRight, margin, f.Panel5);
    f.Panel9.AnchorParallel(akTop, 0, f.ScanType);

    Loose(f.gbScanOptions);
    f.gbScanOptions.AnchorToNeighbour(akRight, S(8), f.Panel9);
    f.gbScanOptions.AnchorToNeighbour(akTop, S(8), f.lblcompareToSavedScan);
    f.gbScanOptions.Constraints.MinWidth := column;
    f.gbScanOptions.Width := column;

    // a fixed width, not a left margin: LCL would give the label beside it the same margin
    f.VarType.AnchorParallel(akRight, 0, f.gbScanOptions);
    f.VarType.Anchors := [akTop, akRight];
    f.VarType.Width := column - labels - S(8);
    f.VarType.BorderSpacing.Top := S(6);
    f.VarType.BorderSpacing.Right := 0;
    f.ScanType.AnchorParallel(akLeft, 0, f.VarType);
    f.ScanType.AnchorParallel(akRight, 0, f.VarType);
    f.ScanType.BorderSpacing.Right := 0;
    f.ScanType.BorderSpacing.Top := S(4);
    f.scanvalue2.BorderSpacing.Right := margin;
    RageValueRightEdge(f);

    SizeButton(f, f.btnNewScan, S(28), S(96));
    SizeButton(f, f.btnNextScan, S(28), S(96));
    f.btnNewScan.Width := Max(f.btnNewScan.Width, f.btnNextScan.Width);
    f.btnNextScan.Width := f.btnNewScan.Width;
    SizeButton(f, f.UndoScan, S(28), S(84));

    Loose(f.btnNewScan);
    f.btnNewScan.AnchorParallel(akLeft, 0, f.gbScanOptions);
    f.btnNewScan.AnchorToNeighbour(akTop, S(8), line);
    Loose(f.btnNextScan);
    f.btnNextScan.AnchorToNeighbour(akLeft, S(8), f.btnNewScan);
    f.btnNextScan.AnchorParallel(akTop, 0, f.btnNewScan);
    Loose(f.UndoScan);
    f.UndoScan.AnchorParallel(akRight, margin, f.Panel5);
    f.UndoScan.AnchorParallel(akTop, 0, f.btnNewScan);
    f.ScanText.BorderSpacing.Top := S(8);

    f.btnNextScan.Primary := True;
    f.btnNextScan.OnStateChanged := @layout.ScanButtonsChanged;
    layout.ScanButtonsChanged(nil);

    // ---- left column: the results ------------------------------------------------------------
    f.lblScanType.BorderSpacing.Right := S(8);
    f.lblValueType.BorderSpacing.Right := S(8);
    f.pnlScanValueOptions.BorderSpacing.Right := S(8);
    Loose(f.Label6);
    f.Label6.AnchorParallel(akLeft, margin, f.Panel5);
    f.Label6.AnchorVerticalCenterTo(f.btnNewScan);
    f.foundcountlabel.BorderSpacing.Left := S(4);

    Loose(f.Foundlist3);
    f.Foundlist3.AnchorParallel(akLeft, margin, f.Panel5);
    f.Foundlist3.AnchorToNeighbour(akTop, S(8), f.btnNewScan);
    f.Foundlist3.AnchorToNeighbour(akBottom, S(8), f.btnMemoryView);
    f.Foundlist3.AnchorToNeighbour(akRight, f.SpeedButton3.Width + S(14), f.gbScanOptions);

    // right of the list, at its foot. Not anchored to the list itself: LCL would keep the list's
    // wide right spacing between them
    Loose(f.SpeedButton3);
    f.SpeedButton3.AnchorToNeighbour(akRight, S(8), f.gbScanOptions);
    f.SpeedButton3.AnchorParallel(akBottom, 0, f.Foundlist3);

    // ---- actions under the list --------------------------------------------------------------
    SizeButton(f, f.btnMemoryView, S(26), S(110));
    SizeButton(f, f.btnAddAddressManually, S(26), S(110));
    Loose(f.btnMemoryView);
    f.btnMemoryView.AnchorParallel(akLeft, margin, f.Panel5);
    f.btnMemoryView.AnchorParallel(akBottom, S(6), f.Panel5);
    Loose(f.btnAddAddressManually);
    f.btnAddAddressManually.AnchorParallel(akRight, margin, f.Panel5);
    f.btnAddAddressManually.AnchorParallel(akBottom, S(6), f.Panel5);
    // "delete all" sits beside "Add address manually", clear of the divider's grip
    SizeButton(f, f.SpeedButton2, S(26), S(26));
    f.SpeedButton2.Width := S(30);
    Loose(f.SpeedButton2);
    f.SpeedButton2.AnchorToNeighbour(akRight, S(8), f.btnAddAddressManually);
    f.SpeedButton2.AnchorParallel(akBottom, S(6), f.Panel5);

    Muted([f.Label6, f.lblScanType, f.lblValueType, f.ScanText, f.ScanText2, f.andlabel, f.Label1, f.Label2,
      f.Label54, f.lblSH0, f.lblSH20]);
  finally
    f.Panel5.EnableAutoSizing;
  end;

  // ---- address table and the row under it ----------------------------------------------------
  f.Panel1.BorderWidth := 0;
  f.Panel1.BorderSpacing.Left := margin;
  f.Panel1.BorderSpacing.Right := margin;
  f.Panel4.BevelOuter := bvNone;
  f.advancedbutton.BorderSpacing.Left := S(8);
  f.CommentButton.BorderSpacing.Right := S(8);

  if f.RageStatus <> nil then
  begin
    // the status bar is the last thing in the window, under the row of table actions
    f.RageStatus.Top := f.ClientHeight + f.Panel4.Height + f.RageStatus.Height;
    f.RageStatus.OnResize := @layout.StatusResized;
    RageSizeStatusBar(f.RageStatus);
  end;

  // narrower than this the two columns would run into each other
  f.Constraints.MinWidth := margin + S(170) + S(6) + f.SpeedButton3.Width + S(8) + column + S(8) + f.Panel9.Width + margin;
  if f.ClientWidth < f.Constraints.MinWidth then
  begin
    f.ClientWidth := f.Constraints.MinWidth;
    f.Invalidate;   // the strip that appeared must get the background too
  end;
end;

// shorter than this the bottom of the scan area, the table and the status bar get cut off
procedure RageSizeMinHeight(f: TMainForm);
var
  need, limit: integer;
begin
  if f.Panel5.Constraints.MinHeight <= 0 then exit;
  // the scan area, the divider, the head of the table and a row, what is under the table
  need := f.Panel5.Constraints.MinHeight + f.Splitter1.Height + S(40) + f.Panel4.Height;
  if f.RageStatus <> nil then inc(need, f.RageStatus.Height);
  // never more than the screen can show
  limit := Screen.WorkAreaHeight - S(60);
  if need > limit then need := limit;
  f.Constraints.MinHeight := need;
  if f.ClientHeight < need then
  begin
    f.ClientHeight := need;
    f.Invalidate;
  end;
end;

procedure RageStatusAccent(bar: betterControls.TStatusBar; panel: integer; accent: boolean);
begin
  if (bar.Panels.Count > panel) and (bar.Panels[panel] is TNewStatusPanel) then
    if accent then
      TNewStatusPanel(bar.Panels[panel]).TextColor := rtAccent
    else
      TNewStatusPanel(bar.Panels[panel]).TextColor := clDefault;
end;

procedure RageValueRightEdge(f: TMainForm);
begin
  if f.scanvalue2.Visible then
    f.scanvalue.BorderSpacing.Right := S(8)
  else
    f.scanvalue.BorderSpacing.Right := S(12);
end;

procedure RageScanning(f: TMainForm; scanning: boolean);
begin
  f.ProgressBar.Visible := scanning;
end;

procedure RageSizeStatusBar(bar: betterControls.TStatusBar);
var
  b: TBitmap;
  total, first, last: integer;
begin
  if bar.Panels.Count < 3 then exit;
  total := bar.ClientWidth;
  b := TBitmap.Create;
  try
    b.Canvas.Font := bar.Font;
    last := b.Canvas.TextWidth(bar.Panels[2].Text) + S(24);
    first := b.Canvas.TextWidth(bar.Panels[0].Text) + S(24);
  finally
    b.Free;
  end;
  last := Min(last, total);
  first := Max(Min(first, (total - last) * 2 div 5), (total - last) div 4);
  if bar.Panels[0].Width <> first then bar.Panels[0].Width := first;
  if bar.Panels[1].Width <> total - last - first then bar.Panels[1].Width := Max(0, total - last - first);
  if bar.Panels[2].Width <> last then bar.Panels[2].Width := last;
end;

end.
