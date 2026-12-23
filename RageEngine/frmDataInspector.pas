unit frmDataInspector;

{ Data Inspector: paste bytes as hex, choose endianness, read the same
  decoding the MCP inspect_buffer tool returns. Pure view over mcpcore. }

{$mode objfpc}{$H+}

interface

procedure ShowDataInspector;

implementation

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, fpjson, mcpcore, betterControls, ragetheme;

type
  TDataInspectorForm = class(TForm)
  private
    HexMemo, OutMemo: TMemo;
    EndianBox: TComboBox;
    StatusLabel: TLabel;
    procedure Changed(Sender: TObject);
    procedure Recompute;
  public
    constructor Create(AOwner: TComponent); override;
  end;

var
  Instance: TDataInspectorForm = nil;

constructor TDataInspectorForm.Create(AOwner: TComponent);
var
  TopBar, Bot: TPanel;
  L: TLabel;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine | Data Inspector';
  Position := poMainFormCenter;
  Width := RageScale(760);
  Height := RageScale(560);
  Constraints.MinWidth := RageScale(520);
  Constraints.MinHeight := RageScale(360);
  TopBar := TPanel.Create(Self);
  TopBar.Parent := Self;
  TopBar.Align := alTop;
  TopBar.Height := RageScale(44);
  TopBar.BevelOuter := bvNone;
  L := TLabel.Create(Self);
  L.Parent := TopBar;
  L.Caption := 'Bytes (hex, up to 64 KiB). Endianness:';
  L.AnchorParallel(akLeft, RageScale(12), TopBar);
  L.AnchorVerticalCenterTo(TopBar);
  EndianBox := TComboBox.Create(Self);
  EndianBox.Parent := TopBar;
  EndianBox.Width := RageScale(120);
  EndianBox.AnchorToNeighbour(akLeft, RageScale(8), L);
  EndianBox.AnchorVerticalCenterTo(TopBar);
  EndianBox.Style := csDropDownList;
  EndianBox.Items.Add('little');
  EndianBox.Items.Add('big');
  EndianBox.ItemIndex := 0;
  EndianBox.OnChange := @Changed;
  Bot := TPanel.Create(Self);
  Bot.Parent := Self;
  Bot.Align := alBottom;
  Bot.Height := RageScale(32);
  Bot.BevelOuter := bvNone;
  StatusLabel := TLabel.Create(Self);
  StatusLabel.Parent := Bot;
  StatusLabel.Font.Color := rtTextMuted;
  StatusLabel.AnchorParallel(akLeft, RageScale(12), Bot);
  StatusLabel.AnchorVerticalCenterTo(Bot);
  HexMemo := TMemo.Create(Self);
  HexMemo.Parent := Self;
  HexMemo.Top := TopBar.Height + 1;   // below the bar, not above it
  HexMemo.Align := alTop;
  HexMemo.Height := RageScale(150);
  HexMemo.BorderSpacing.Left := RageScale(12);
  HexMemo.BorderSpacing.Right := RageScale(12);
  HexMemo.ScrollBars := ssVertical;
  HexMemo.Font.Name := RageMonoFont;
  HexMemo.Font.Size := 10;
  HexMemo.OnChange := @Changed;
  OutMemo := TMemo.Create(Self);
  OutMemo.Parent := Self;
  OutMemo.Align := alClient;
  OutMemo.BorderSpacing.Left := RageScale(12);
  OutMemo.BorderSpacing.Right := RageScale(12);
  OutMemo.BorderSpacing.Top := RageScale(8);
  OutMemo.ReadOnly := True;
  OutMemo.ScrollBars := ssBoth;
  OutMemo.WordWrap := False;
  OutMemo.Font.Name := RageMonoFont;
  OutMemo.Font.Size := 10;
  Recompute;
end;

procedure TDataInspectorForm.Changed(Sender: TObject);
begin
  Recompute;
end;

procedure TDataInspectorForm.Recompute;
var
  B: TBytes;
  Err: string;
  R: TJSONObject;
begin
  OutMemo.Clear;
  if Trim(HexMemo.Text) = '' then
  begin
    StatusLabel.Caption := 'Paste bytes such as: DE AD BE EF 00 11 22 33';
    Exit;
  end;
  if not HexToBytes(HexMemo.Text, B, Err) then
  begin
    StatusLabel.Caption := 'Invalid input: ' + Err;
    Exit;
  end;
  R := InspectBuffer(B, EndianBox.Items[EndianBox.ItemIndex]);
  try
    OutMemo.Text := R.FormatJSON;
    StatusLabel.Caption := IntToStr(Length(B)) + ' byte(s), ' + EndianBox.Items[EndianBox.ItemIndex] + ' endian, SHA-1 ' + SHA1Hex(B);
  finally
    R.Free;
  end;
end;

procedure ShowDataInspector;
begin
  if Instance = nil then Instance := TDataInspectorForm.Create(Application);
  Instance.Show;
  Instance.BringToFront;
end;

end.
