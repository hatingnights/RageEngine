unit psresumeconfig;

{ Layout of <scan>.resume.config: written when a pointer scan is stopped with "save state",
  read to resume it. Writer and reader live together so they cannot drift apart. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils;

type
  TPSResumeRescanFile = record
    filename: string;
    address: QWord;
  end;

  TPSResumeConfig = record
    maxlevel: DWord;
    structsize: DWord;
    totalpathsevaluated: QWord;
    compressedptr: Boolean;
    unalligned: Boolean;
    staticonly: Boolean;
    noloop: Boolean;
    mustStartWithBase: Boolean;
    limitToMaxOffsetsPerNode: Boolean;
    onlyOneStaticInPath: Boolean;
    instantrescan: Boolean;
    mustEndWithSpecificOffset: Boolean;
    mustEndWithSpecificOffsetMaxDeviation: DWord;
    maxOffsetsPerNode: DWord;
    basestart: QWord;
    basestop: QWord;
    mustEndWithOffsetList: array of DWord;
    rescanfiles: array of TPSResumeRescanFile;
  end;

procedure WriteResumeConfig(s: TStream; const c: TPSResumeConfig);
procedure ReadResumeConfig(s: TStream; out c: TPSResumeConfig);

implementation

const
  MAX_LIST = 65536;   // far above anything the scanner writes; refuses damaged files

procedure WriteResumeConfig(s: TStream; const c: TPSResumeConfig);
var
  i: Integer;

  procedure Flag(v: Boolean);
  begin
    s.WriteByte(Ord(v));
  end;

begin
  s.WriteDWord(c.maxlevel);
  s.WriteDWord(c.structsize);
  s.WriteQWord(c.totalpathsevaluated);
  Flag(c.compressedptr);
  Flag(c.unalligned);
  Flag(c.staticonly);
  Flag(c.noloop);
  Flag(c.mustStartWithBase);
  Flag(c.limitToMaxOffsetsPerNode);
  Flag(c.onlyOneStaticInPath);
  Flag(c.instantrescan);
  Flag(c.mustEndWithSpecificOffset);
  s.WriteDWord(c.mustEndWithSpecificOffsetMaxDeviation);
  s.WriteDWord(c.maxOffsetsPerNode);
  s.WriteQWord(c.basestart);
  s.WriteQWord(c.basestop);

  s.WriteDWord(Length(c.mustEndWithOffsetList));
  for i := 0 to High(c.mustEndWithOffsetList) do
    s.WriteDWord(c.mustEndWithOffsetList[i]);

  s.WriteDWord(Length(c.rescanfiles));
  for i := 0 to High(c.rescanfiles) do
  begin
    s.WriteAnsiString(c.rescanfiles[i].filename);
    s.WriteQWord(c.rescanfiles[i].address);
  end;
end;

procedure ReadResumeConfig(s: TStream; out c: TPSResumeConfig);
var
  i: Integer;

  function Flag: Boolean;
  begin
    Result := s.ReadByte = 1;
  end;

  function Count: Integer;
  var
    n: DWord;
  begin
    n := s.ReadDWord;
    if n > MAX_LIST then
      raise EStreamError.Create('The pointer scan resume file is damaged');
    Result := n;
  end;

begin
  c := Default(TPSResumeConfig);
  c.maxlevel := s.ReadDWord;
  c.structsize := s.ReadDWord;
  c.totalpathsevaluated := s.ReadQWord;
  c.compressedptr := Flag;
  c.unalligned := Flag;
  c.staticonly := Flag;
  c.noloop := Flag;
  c.mustStartWithBase := Flag;
  c.limitToMaxOffsetsPerNode := Flag;
  c.onlyOneStaticInPath := Flag;
  c.instantrescan := Flag;
  c.mustEndWithSpecificOffset := Flag;
  c.mustEndWithSpecificOffsetMaxDeviation := s.ReadDWord;
  c.maxOffsetsPerNode := s.ReadDWord;
  c.basestart := s.ReadQWord;
  c.basestop := s.ReadQWord;

  SetLength(c.mustEndWithOffsetList, Count);
  for i := 0 to High(c.mustEndWithOffsetList) do
    c.mustEndWithOffsetList[i] := s.ReadDWord;

  SetLength(c.rescanfiles, Count);
  for i := 0 to High(c.rescanfiles) do
  begin
    c.rescanfiles[i].filename := s.ReadAnsiString;
    c.rescanfiles[i].address := s.ReadQWord;
  end;
end;

end.
