unit mcptools_workspace;

{ Tools on files and on the AI workspace (bookmarks, snapshots). No engine: they run on the HTTP
  thread against mcpcore, which is thread safe. }

{$mode objfpc}{$H+}

interface

procedure RegisterWorkspaceTools;

implementation

uses
  Classes, SysUtils, fpjson, mcpcore, mcpsafety, peanalyzer;

procedure Refused(const Message: string; const Hint: string = '');
begin
  raise EToolError.CreateTool('invalid_argument', Message, Hint);
end;

function HexArg(Ctx: TMCPCallContext): TBytes;
var
  Err: string;
begin
  if not HexToBytes(Ctx.Str('hex'), Result, Err) then Refused(Err);
end;

function DoAnalyzePE(Ctx: TMCPCallContext): TJSONObject;
var
  Path: string;
  R: TPEAnalysisResult;
  Sr: TSearchRec;
  Size: Int64;
begin
  Path := Ctx.Str('path');
  if IsPathRejected(Path) then Refused('Relative traversal, UNC and device paths are not accepted');
  if not FileExists(Path) then raise EToolError.CreateTool('not_found', 'File not found');
  Size := 0;
  if SysUtils.FindFirst(Path, faAnyFile, Sr) = 0 then
  begin
    Size := Sr.Size;
    SysUtils.FindClose(Sr);
  end;
  if Size > 512 * 1024 * 1024 then raise EToolError.CreateTool('too_large', 'File exceeds 512 MiB');
  R := AnalyzePEFile(Path);
  if not R.Valid then Refused(R.ErrorMsg, 'Give a Windows PE file (exe or dll)');
  Ctx.Summary := R.Architecture;
  Result := PEAnalysisToJSON(R);
end;

function DoInspectBuffer(Ctx: TMCPCallContext): TJSONObject;
var
  B: TBytes;
begin
  B := HexArg(Ctx);
  Ctx.Summary := IntToStr(Length(B)) + ' bytes';
  Result := InspectBuffer(B, Ctx.Str('endianness', 'little'));
end;

function DoAddBookmark(Ctx: TMCPCallContext): TJSONObject;
var
  Id: Integer;
  Err: string;
begin
  Id := Core.AddBookmark(Ctx.Str('name'), Ctx.Str('address'), Ctx.Str('note'), 'ai:' + Ctx.Client,
    pvUnverified, Err);
  if Id = 0 then Refused(Err);
  Ctx.Summary := 'bookmark ' + IntToStr(Id);
  Result := TJSONObject.Create(['id', Id, 'provenance', 'unverified']);
end;

function DoListBookmarks(Ctx: TMCPCallContext): TJSONObject;
var
  Offset, Limit: Integer;
begin
  Offset := PageOffset(Ctx);
  Limit := PageLimit(Ctx, 50, 100);
  Result := Core.BookmarksJson(Offset, Limit);
  if Result.Find('next_offset') <> nil then Result.Delete('next_offset');
  Result.Delete('offset');
  AddNextCursor(Result, Offset + Limit, Result.Get('total', 0));
end;

function DoSaveSnapshot(Ctx: TMCPCallContext): TJSONObject;
var
  B: TBytes;
  Id: Integer;
  Err: string;
begin
  B := HexArg(Ctx);
  Id := Core.AddSnapshot(Ctx.Str('name'), Ctx.Str('note'), B, Err);
  if Id = 0 then Refused(Err);
  Ctx.Summary := 'snapshot ' + IntToStr(Id);
  Result := TJSONObject.Create(['id', Id, 'sha1', SHA1Hex(B)]);
end;

{ A page of an array, small enough for a reply. }
function Page(Source: TJSONArray; Offset, Limit, Budget: Integer; out Next: Integer): TJSONArray;
var
  I, Used: Integer;
  Item: TJSONData;
begin
  Result := TJSONArray.Create;
  Used := 0;
  I := Offset;
  while (I < Source.Count) and (Result.Count < Limit) do
  begin
    Item := Source.Items[I];
    Inc(Used, Length(Item.AsJSON) + 1);
    if (Used > Budget) and (Result.Count > 0) then Break;
    Result.Add(Item.Clone);
    Inc(I);
  end;
  Next := I;
end;

function DoListSnapshots(Ctx: TMCPCallContext): TJSONObject;
var
  All: TJSONObject;
  Offset, Next: Integer;
begin
  Offset := PageOffset(Ctx);
  All := Core.SnapshotsJson;
  try
    Result := TJSONObject.Create;
    Result.Add('snapshots', Page(All.Arrays['snapshots'], Offset, PageLimit(Ctx, 50, 256), 24000, Next));
    Result.Add('total', All.Arrays['snapshots'].Count);
    AddNextCursor(Result, Next, All.Arrays['snapshots'].Count);
  finally
    All.Free;
  end;
end;

function DoSnapshotMetadata(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Core.SnapshotMeta(Ctx.Int('id'));
  if Result = nil then raise EToolError.CreateTool('not_found', 'Snapshot not found', 'Use list_snapshots');
end;

function DoCompareSnapshots(Ctx: TMCPCallContext): TJSONObject;
begin
  Result := Core.CompareSnapshots(Ctx.Int('a'), Ctx.Int('b'), Ctx.Int('max_runs', 50));
  if Result = nil then raise EToolError.CreateTool('not_found', 'Snapshot not found', 'Use list_snapshots');
  Ctx.Summary := IntToStr(Result.Get('changed_bytes', 0)) + ' bytes differ';
end;

function DoExportAnalysis(Ctx: TMCPCallContext): TJSONObject;
var
  Bookmarks, Snapshots: TJSONObject;
  Offset, Next: Integer;
begin
  Offset := PageOffset(Ctx);
  Bookmarks := Core.AllBookmarksJson;
  Snapshots := Core.SnapshotsJson;
  try
    Result := TJSONObject.Create;
    Result.Add('format', 'rageengine-analysis');
    Result.Add('format_version', 1);
    Result.Add('session', Core.Session);
    // half of the reply limit each: the text copy doubles it
    Result.Add('bookmarks', TJSONObject.Create(['total', Bookmarks.Get('total', 0),
      'items', Page(Bookmarks.Arrays['items'], Offset, PageLimit(Ctx, 200, 1000), 24000, Next)]));
    Result.Add('snapshots', TJSONObject.Create(['snapshots', Snapshots.Arrays['snapshots'].Clone]));
    Result.Add('note', 'AI-originated entries carry provenance "unverified" until a human confirms them.');
    AddNextCursor(Result, Next, Bookmarks.Get('total', 0));
  finally
    Bookmarks.Free;
    Snapshots.Free;
  end;
end;

procedure RegisterWorkspaceTools;
const
  Paging = '"limit":{"type":"integer","minimum":1,"maximum":1000},"cursor":{"type":"string","maxLength":16}';
  Hex = '"hex":{"type":"string","maxLength":131072,"description":"Bytes as hex pairs, spaces allowed"}';
begin
  RegisterTool('analyze_pe_file', 'Analyze a PE file', 'files', mtAnalyze, [tfReadOnly, tfIdempotent],
    'Static analysis of a Windows executable or DLL on disk (headers, sections with entropy, imports, ' +
    'hashes); the file is never run. Use it to study a binary before attaching to it. {tier}' +
    'Files up to 512 MiB; no network or relative paths.',
    Schema('"path":{"type":"string","maxLength":260,"description":"Absolute local path"}', 'path'), @DoAnalyzePE);
  RegisterTool('inspect_buffer', 'Decode a byte buffer', 'files', mtAnalyze, [tfReadOnly, tfIdempotent],
    'Hex and ASCII view of bytes you already have, with integer and float interpretations of the ' +
    'first 4 and 8 bytes. Use it on bytes from a file or a message; to read a process use read_memory. ' +
    '{tier}At most 65536 bytes.',
    Schema(Hex + ',"endianness":{"type":"string","enum":["little","big"]}', 'hex'), @DoInspectBuffer);
  RegisterTool('add_bookmark', 'Add a bookmark', 'workspace', mtWriteWorkspace, [],
    'Remembers an address with a name and a note in the RageEngine workspace, always marked ' +
    'unverified. Use it to record findings for the person. {tier}Returns the id. See list_bookmarks.',
    Schema('"name":{"type":"string","maxLength":64},"address":{"type":"string","maxLength":32,' +
      '"description":"Hex address"},"note":{"type":"string","maxLength":512}', 'name,address'), @DoAddBookmark);
  RegisterTool('list_bookmarks', 'List bookmarks', 'workspace', mtRead, [tfReadOnly, tfIdempotent],
    'Bookmarks kept in the workspace, with where each came from. {tier}100 per page.',
    Schema(Paging), @DoListBookmarks);
  RegisterTool('save_snapshot', 'Save a snapshot', 'workspace', mtWriteWorkspace, [],
    'Stores bytes under a name with a SHA-1 digest, to compare later with compare_snapshots. ' +
    '{tier}At most 65536 bytes. To capture process memory directly use snapshot_memory.',
    Schema('"name":{"type":"string","maxLength":64},' + Hex + ',"note":{"type":"string","maxLength":512}',
      'name,hex'), @DoSaveSnapshot);
  RegisterTool('list_snapshots', 'List snapshots', 'workspace', mtRead, [tfReadOnly, tfIdempotent],
    'Snapshots of this application run, with size, digest and integrity check. {tier}',
    Schema(Paging), @DoListSnapshots);
  RegisterTool('get_snapshot_metadata', 'Snapshot metadata', 'workspace', mtRead, [tfReadOnly, tfIdempotent],
    'Name, size, digest and note of one snapshot. {tier}',
    Schema('"id":{"type":"integer","minimum":1}', 'id'), @DoSnapshotMetadata);
  RegisterTool('compare_snapshots', 'Compare snapshots', 'workspace', mtAnalyze, [tfReadOnly, tfIdempotent],
    'Byte differences between two snapshots as runs of offset and length. Use it to see what changed ' +
    'between two states of a structure. {tier}At most 200 runs.',
    Schema('"a":{"type":"integer","minimum":1},"b":{"type":"integer","minimum":1},' +
      '"max_runs":{"type":"integer","minimum":1,"maximum":200}', 'a,b'), @DoCompareSnapshots);
  RegisterTool('export_analysis', 'Export the workspace', 'workspace', mtRead, [tfReadOnly, tfIdempotent],
    'Bookmarks and snapshot metadata as one document, to hand a summary to the person. {tier}' +
    'Bookmarks are paged with cursor.',
    Schema(Paging), @DoExportAnalysis);
end;

end.
