unit frmDataInspector;

{ Data Inspector: paste bytes as hex, choose endianness, read the same
  decoding the MCP inspect_buffer tool returns. Pure view over mcpcore. }

{$mode objfpc}{$H+}

interface

procedure ShowDataInspector;

implementation

uses
  Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, fpjson, mcpcore, betterControls;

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
  Width := 760;
  Height := 560;
  Constraints.MinWidth := 520;
  Constraints.MinHeight := 360;
  TopBar := TPanel.Create(Self);
  TopBar.Parent := Self;
  TopBar.Align := alTop;
  TopBar.Height := 40;
  TopBar.BevelOuter := bvNone;
  L := TLabel.Create(Self);
  L.Parent := TopBar;
  L.SetBounds(12, 12, 160, 20);
  L.Caption := 'Bytes (hex, up to 64 KiB). Endianness:';
  EndianBox := TComboBox.Create(Self);
  EndianBox.Parent := TopBar;
  EndianBox.SetBounds(260, 8, 120, 26);
  EndianBox.Style := csDropDownList;
  EndianBox.Items.Add('little');
  EndianBox.Items.Add('big');
  EndianBox.ItemIndex := 0;
  EndianBox.OnChange := @Changed;
  Bot := TPanel.Create(Self);
  Bot.Parent := Self;
  Bot.Align := alBottom;
  Bot.Height := 28;
  Bot.BevelOuter := bvNone;
  StatusLabel := TLabel.Create(Self);
  StatusLabel.Parent := Bot;
  StatusLabel.SetBounds(12, 6, 700, 18);
  HexMemo := TMemo.Create(Self);
  HexMemo.Parent := Self;
  HexMemo.Align := alTop;
  HexMemo.Height := 150;
  HexMemo.ScrollBars := ssVertical;
  HexMemo.OnChange := @Changed;
  OutMemo := TMemo.Create(Self);
  OutMemo.Parent := Self;
  OutMemo.Align := alClient;
  OutMemo.ReadOnly := True;
  OutMemo.ScrollBars := ssBoth;
  OutMemo.WordWrap := False;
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
