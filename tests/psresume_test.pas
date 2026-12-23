program psresume_test;
{ Pointer scan resume file: every field comes back as written, and the byte layout stays
  the one older builds wrote (their reader skipped a field and shifted everything after it). }
{$mode objfpc}{$H+}
uses
  Classes, SysUtils, psresumeconfig;

var
  Fails: Integer = 0;

procedure Check(C: Boolean; const N: string);
begin
  if C then WriteLn('ok   ', N) else begin WriteLn('FAIL ', N); Inc(Fails); end;
end;

var
  A, B: TPSResumeConfig;
  S: TMemoryStream;
begin
  A := Default(TPSResumeConfig);
  A.maxlevel := 5;
  A.structsize := 4096;
  A.totalpathsevaluated := QWord(123456789012);
  A.compressedptr := True;
  A.staticonly := True;
  A.onlyOneStaticInPath := True;
  A.mustEndWithSpecificOffset := True;
  A.mustEndWithSpecificOffsetMaxDeviation := 16;
  A.maxOffsetsPerNode := 3;
  A.basestart := QWord($00007FF600000000);
  A.basestop := QWord($00007FF6FFFFFFFF);
  SetLength(A.mustEndWithOffsetList, 2);
  A.mustEndWithOffsetList[0] := $10;
  A.mustEndWithOffsetList[1] := $7FF8;
  SetLength(A.rescanfiles, 1);
  A.rescanfiles[0].filename := 'C:\scans\second.ptr';
  A.rescanfiles[0].address := QWord($1122334455);

  S := TMemoryStream.Create;
  WriteResumeConfig(S, A);
  // 2 dwords, qword, 9 flags, 2 dwords, 2 qwords, list (count + 2), files (count + length + text + qword)
  Check(S.Size = 8 + 8 + 9 + 8 + 16 + 12 + 4 + 4 + Length(A.rescanfiles[0].filename) + 8, 'layout size ' + IntToStr(S.Size));
  S.Position := 0;
  ReadResumeConfig(S, B);
  Check(S.Position = S.Size, 'the whole file is consumed');
  Check((B.maxlevel = 5) and (B.structsize = 4096) and (B.totalpathsevaluated = A.totalpathsevaluated), 'header');
  Check(B.compressedptr and B.staticonly and B.onlyOneStaticInPath and B.mustEndWithSpecificOffset and
    not (B.unalligned or B.noloop or B.mustStartWithBase or B.limitToMaxOffsetsPerNode or B.instantrescan), 'flags');
  Check((B.mustEndWithSpecificOffsetMaxDeviation = 16) and (B.maxOffsetsPerNode = 3), 'deviation and node limit');
  Check((B.basestart = A.basestart) and (B.basestop = A.basestop), 'base range');
  Check((Length(B.mustEndWithOffsetList) = 2) and (B.mustEndWithOffsetList[1] = $7FF8), 'end offsets');
  Check((Length(B.rescanfiles) = 1) and (B.rescanfiles[0].filename = A.rescanfiles[0].filename) and
    (B.rescanfiles[0].address = A.rescanfiles[0].address), 'rescan files');

  S.Size := 20;
  S.Position := 0;
  try
    ReadResumeConfig(S, B);
    Check(False, 'truncated file raises');
  except
    on E: EStreamError do Check(True, 'truncated file raises');
  end;
  S.Free;
  if Fails > 0 then Halt(1);
  WriteLn('ALL PASS');
end.
