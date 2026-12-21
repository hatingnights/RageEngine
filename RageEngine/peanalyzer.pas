unit peanalyzer;

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, Math, fpjson;

type
  TPESectionInfo = record
    Name: string;
    VirtualAddress: QWord;
    VirtualSize: DWord;
    RawSize: DWord;
    Characteristics: DWord;
    Entropy: Double;
  end;

  TPEAnalysisResult = record
    Valid: Boolean;
    ErrorMsg: string;
    FilePath: string;
    FileSize: Int64;
    Is64Bit: Boolean;
    Machine: Word;
    Architecture: string;
    NumberOfSections: Word;
    TimeDateStamp: DWord;
    EntryPointRVA: DWord;
    ImageBase: QWord;
    Subsystem: Word;
    Sections: array of TPESectionInfo;
  end;

function AnalyzePEFile(const AFilePath: string): TPEAnalysisResult;
function PEAnalysisToJSON(const Res: TPEAnalysisResult): TJSONObject;

implementation

type
  TImageDosHeader = packed record
    e_magic: Word;
    e_cblp, e_cp, e_crlc, e_cparhdr, e_minalloc, e_maxalloc: Word;
    e_ss, e_sp, e_csum, e_ip, e_cs, e_lfarlc, e_ovno: Word;
    e_res: array[0..3] of Word;
    e_oemid, e_oeminfo: Word;
    e_res2: array[0..9] of Word;
    e_lfanew: LongInt;
  end;

  TImageFileHeader = packed record
    Machine: Word;
    NumberOfSections: Word;
    TimeDateStamp: DWord;
    PointerToSymbolTable: DWord;
    NumberOfSymbols: DWord;
    SizeOfOptionalHeader: Word;
    Characteristics: Word;
  end;

  TImageSectionHeader = packed record
    Name: array[0..7] of AnsiChar;
    VirtualSize: DWord;
    VirtualAddress: DWord;
    SizeOfRawData: DWord;
    PointerToRawData: DWord;
    PointerToRelocations: DWord;
    PointerToLinenumbers: DWord;
    NumberOfRelocations: Word;
    NumberOfLinenumbers: Word;
    Characteristics: DWord;
  end;

function ComputeEntropy(const Data: array of Byte; Len: Integer): Double;
var
  Freq: array[0..255] of Integer;
  i: Integer;
  p, ent: Double;
begin
  Result := 0.0;
  if Len <= 0 then Exit;
  FillChar(Freq, SizeOf(Freq), 0);
  for i := 0 to Len - 1 do
    Inc(Freq[Data[i]]);
  ent := 0.0;
  for i := 0 to 255 do
  begin
    if Freq[i] > 0 then
    begin
      p := Freq[i] / Len;
      ent := ent - p * Log2(p);
    end;
  end;
  Result := ent;
end;

function MachineToArch(M: Word): string;
begin
  case M of
    $014C: Result := 'x86 (32-bit)';
    $8664: Result := 'x64 (AMD64)';
    $AA64: Result := 'ARM64';
    $01C4: Result := 'ARMv7';
  else
    Result := 'Unknown (0x' + IntToHex(M, 4) + ')';
  end;
end;

function AnalyzePEFile(const AFilePath: string): TPEAnalysisResult;
var
  FS: TFileStream;
  Dos: TImageDosHeader;
  Sig: DWord;
  FileHdr: TImageFileHeader;
  OptMagic: Word;
  SecHdr: TImageSectionHeader;
  OptStart: Int64;
  i, ReadLen: Integer;
  SecBuf: array of Byte;
  SecName: string;
  EP: DWord;
  ImgBase32: DWord;
  ImgBase64: QWord;
  Subsys: Word;
begin
  Result := Default(TPEAnalysisResult);
  Result.FilePath := AFilePath;

  if not FileExists(AFilePath) then
  begin
    Result.ErrorMsg := 'File does not exist: ' + AFilePath;
    Exit;
  end;

  try
    FS := TFileStream.Create(AFilePath, fmOpenRead or fmShareDenyNone);
    try
      Result.FileSize := FS.Size;
      if FS.Size < SizeOf(TImageDosHeader) then
      begin
        Result.ErrorMsg := 'File too small to be a valid PE.';
        Exit;
      end;

      FS.ReadBuffer(Dos, SizeOf(Dos));
      if Dos.e_magic <> $5A4D then
      begin
        Result.ErrorMsg := 'Invalid DOS MZ signature.';
        Exit;
      end;

      if (Dos.e_lfanew < 0) or (Int64(Dos.e_lfanew) + 4 + SizeOf(TImageFileHeader) > FS.Size) then
      begin
        Result.ErrorMsg := 'Invalid e_lfanew offset.';
        Exit;
      end;

      FS.Position := Dos.e_lfanew;
      FS.ReadBuffer(Sig, 4);
      if Sig <> $00004550 then
      begin
        Result.ErrorMsg := 'Invalid PE00 signature.';
        Exit;
      end;

      FS.ReadBuffer(FileHdr, SizeOf(FileHdr));
      Result.Machine := FileHdr.Machine;
      Result.Architecture := MachineToArch(FileHdr.Machine);
      Result.NumberOfSections := FileHdr.NumberOfSections;
      Result.TimeDateStamp := FileHdr.TimeDateStamp;

      OptStart := FS.Position;
      if (FileHdr.SizeOfOptionalHeader < 70) or
         (OptStart + FileHdr.SizeOfOptionalHeader > FS.Size) then
        raise Exception.Create('Invalid optional header size.');
      if FileHdr.SizeOfOptionalHeader >= 2 then
      begin
        FS.ReadBuffer(OptMagic, 2);
        if (OptMagic <> $010B) and (OptMagic <> $020B) then
          raise Exception.Create('Unsupported optional header magic.');
        Result.Is64Bit := (OptMagic = $020B);
        if (OptMagic = $010B) and (FileHdr.SizeOfOptionalHeader >= 70) then
        begin
          FS.Position := OptStart + 16;
          FS.ReadBuffer(EP, 4);
          Result.EntryPointRVA := EP;
          FS.Position := OptStart + 28;
          FS.ReadBuffer(ImgBase32, 4);
          Result.ImageBase := ImgBase32;
          FS.Position := OptStart + 68;
          FS.ReadBuffer(Subsys, 2);
          Result.Subsystem := Subsys;
        end
        else if (OptMagic = $020B) and (FileHdr.SizeOfOptionalHeader >= 70) then
        begin
          FS.Position := OptStart + 16;
          FS.ReadBuffer(EP, 4);
          Result.EntryPointRVA := EP;
          FS.Position := OptStart + 24;
          FS.ReadBuffer(ImgBase64, 8);
          Result.ImageBase := ImgBase64;
          FS.Position := OptStart + 68;
          FS.ReadBuffer(Subsys, 2);
          Result.Subsystem := Subsys;
        end;
      end;

      FS.Position := OptStart + FileHdr.SizeOfOptionalHeader;
      if (FileHdr.NumberOfSections = 0) or (FileHdr.NumberOfSections > 96) then
      begin
        Result.ErrorMsg := 'Abnormal section count (> 96).';
        Exit;
      end;

      if FS.Position + Int64(FileHdr.NumberOfSections) * SizeOf(SecHdr) > FS.Size then
        raise Exception.Create('Truncated section table.');
      SetLength(Result.Sections, FileHdr.NumberOfSections);
      for i := 0 to FileHdr.NumberOfSections - 1 do
      begin
        if FS.Position + SizeOf(SecHdr) > FS.Size then
          raise Exception.Create('Truncated section header.');
        FS.ReadBuffer(SecHdr, SizeOf(SecHdr));
        SetString(SecName, PAnsiChar(@SecHdr.Name[0]), 8);
        SecName := TrimRight(StringReplace(SecName, #0, '', [rfReplaceAll]));
        Result.Sections[i].Name := SecName;
        Result.Sections[i].VirtualAddress := SecHdr.VirtualAddress;
        Result.Sections[i].VirtualSize := SecHdr.VirtualSize;
        Result.Sections[i].RawSize := SecHdr.SizeOfRawData;
        Result.Sections[i].Characteristics := SecHdr.Characteristics;

        if SecHdr.SizeOfRawData > 0 then
        begin
          if Int64(SecHdr.PointerToRawData) + Int64(SecHdr.SizeOfRawData) > FS.Size then
            raise Exception.Create('Section exceeds file bounds.');
          OptStart := FS.Position;
          ReadLen := Integer(Min(Int64(SecHdr.SizeOfRawData), Int64(4 * 1024 * 1024)));
          if ReadLen > 0 then
          begin
            SetLength(SecBuf, ReadLen);
            FS.Position := SecHdr.PointerToRawData;
            FS.ReadBuffer(SecBuf[0], ReadLen);
            Result.Sections[i].Entropy := ComputeEntropy(SecBuf, ReadLen);
          end;
          FS.Position := OptStart;
        end;
      end;

      Result.Valid := True;
    finally
      FS.Free;
    end;
  except
    on E: Exception do
    begin
      Result.Valid := False;
      Result.ErrorMsg := E.Message;
    end;
  end;
end;

function PEAnalysisToJSON(const Res: TPEAnalysisResult): TJSONObject;
var
  SecArr: TJSONArray;
  SecObj: TJSONObject;
  i: Integer;
begin
  Result := TJSONObject.Create;
  Result.Add('valid', Res.Valid);
  Result.Add('filePath', Res.FilePath);
  Result.Add('fileSize', Res.FileSize);
  if not Res.Valid then
  begin
    Result.Add('error', Res.ErrorMsg);
    Exit;
  end;

  Result.Add('is64Bit', Res.Is64Bit);
  Result.Add('architecture', Res.Architecture);
  Result.Add('numberOfSections', Res.NumberOfSections);
  Result.Add('entryPointRVA', '0x' + IntToHex(Res.EntryPointRVA, 8));
  Result.Add('imageBase', '0x' + IntToHex(Res.ImageBase, 16));
  Result.Add('subsystem', Res.Subsystem);
  Result.Add('timeDateStamp', Res.TimeDateStamp);

  SecArr := TJSONArray.Create;
  for i := 0 to High(Res.Sections) do
  begin
    SecObj := TJSONObject.Create;
    SecObj.Add('name', Res.Sections[i].Name);
    SecObj.Add('virtualAddress', '0x' + IntToHex(Res.Sections[i].VirtualAddress, 8));
    SecObj.Add('virtualSize', Res.Sections[i].VirtualSize);
    SecObj.Add('rawSize', Res.Sections[i].RawSize);
    SecObj.Add('entropy', Res.Sections[i].Entropy);
    SecObj.Add('entropySampleBytes', Int64(Min(Int64(Res.Sections[i].RawSize), Int64(4 * 1024 * 1024))));
    SecObj.Add('characteristics', '0x' + IntToHex(Res.Sections[i].Characteristics, 8));
    SecArr.Add(SecObj);
  end;
  Result.Add('sections', SecArr);
end;

end.
