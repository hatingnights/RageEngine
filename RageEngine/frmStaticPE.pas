unit frmStaticPE;

{$mode objfpc}{$H+}

interface

procedure ShowStaticPEAnalyzer;

implementation

uses Classes, SysUtils, Forms, Controls, StdCtrls, ExtCtrls, Dialogs,
  fpjson, peanalyzer, ragetheme;

type
  TStaticPEForm = class(TForm)
  private
    Report: TMemo;
    procedure OpenFile(Sender: TObject);
    procedure ExportReport(Sender: TObject);
  public
    constructor Create(AOwner: TComponent); override;
  end;

constructor TStaticPEForm.Create(AOwner: TComponent);
var
  Bar: TPanel;
  OpenButton, ExportButton: TButton;
begin
  inherited CreateNew(AOwner);
  Caption := 'RageEngine | PE Analyzer';
  Position := poScreenCenter;
  Width := 850;
  Height := 620;
  Constraints.MinWidth := 420;
  Constraints.MinHeight := 320;
  Bar := TPanel.Create(Self);
  Bar.Parent := Self;
  Bar.Align := alTop;
  Bar.Height := 56;
  Bar.BevelOuter := bvNone;
  OpenButton := TButton.Create(Self);
  OpenButton.Parent := Bar;
  OpenButton.SetBounds(12, 12, 132, 32);
  OpenButton.Caption := 'Open PE file';
  OpenButton.OnClick := @OpenFile;
  ExportButton := TButton.Create(Self);
  ExportButton.Parent := Bar;
  ExportButton.SetBounds(156, 12, 132, 32);
  ExportButton.Caption := 'Export JSON';
  ExportButton.OnClick := @ExportReport;
  Report := TMemo.Create(Self);
  Report.Parent := Self;
  Report.Align := alClient;
  Report.ReadOnly := True;
  Report.ScrollBars := ssBoth;
  Report.WordWrap := False;
  ApplyRageTheme(Self);
end;

procedure TStaticPEForm.OpenFile(Sender: TObject);
var
  Picker: TOpenDialog;
  Data: TJSONObject;
begin
  Picker := TOpenDialog.Create(Self);
  try
    Picker.Filter := 'Windows PE files|*.exe;*.dll;*.sys|All files|*.*';
    if Picker.Execute then
    begin
      Data := PEAnalysisToJSON(AnalyzePEFile(Picker.FileName));
      try
        Report.Text := Data.FormatJSON;
      finally
        Data.Free;
      end;
    end;
  finally
    Picker.Free;
  end;
end;

procedure TStaticPEForm.ExportReport(Sender: TObject);
var
  Picker: TSaveDialog;
begin
  if Report.Text = '' then Exit;
  Picker := TSaveDialog.Create(Self);
  try
    Picker.Filter := 'JSON document|*.json';
    Picker.DefaultExt := 'json';
    Picker.Options := Picker.Options + [ofOverwritePrompt];
    if Picker.Execute then Report.Lines.SaveToFile(Picker.FileName);
  finally
    Picker.Free;
  end;
end;

procedure ShowStaticPEAnalyzer;
var
  Dialog: TStaticPEForm;
begin
  Dialog := TStaticPEForm.Create(nil);
  try
    Dialog.ShowModal;
  finally
    Dialog.Free;
  end;
end;

end.
