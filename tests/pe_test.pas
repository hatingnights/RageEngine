program pe_test;
{$mode objfpc}{$H+}
uses SysUtils, peanalyzer;
var R: TPEAnalysisResult;
begin
  if ParamCount <> 2 then Halt(2);
  R := AnalyzePEFile(ParamStr(1));
  if R.Valid <> (ParamStr(2) = 'valid') then
  begin
    WriteLn('Unexpected validity: ', R.ErrorMsg);
    Halt(1);
  end;
  if R.Valid then
  begin
    if Length(R.Sections) = 0 then Halt(1);
    WriteLn(R.Architecture, ' sections=', Length(R.Sections));
  end
  else WriteLn(R.ErrorMsg);
end.
