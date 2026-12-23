unit mcpprotocol;

{ The MCP endpoint over mcphttp, serving two eras on one path:
    modern  2026-07-28: stateless, version and capabilities in params._meta, Mcp-* headers;
    legacy  2025-11-25 and 2025-06-18: initialize handshake, no session id.
  Also the registries of resources and prompts, schema validation, limits, audit, SSE progress and
  cancellation. Runs on the HTTP threads and never touches the engine. FCL only. }

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils, syncobjs, fpjson, fphttpserver, mcpcore;

const
  PROTOCOL_MODERN = '2026-07-28';
  SUPPORTED_VERSIONS: array[0..2] of string = ('2026-07-28', '2025-11-25', '2025-06-18');
  MAX_RESULT_BYTES = 60 * 1024;
  MAX_CONCURRENT_CALLS = 8;
  MAX_JSON_DEPTH = 64;

type
  { Returns the text of a resource; Raises EToolError. }
  TMCPResourceReader = function(Ctx: TMCPCallContext; const Uri: string; out MimeType: string): string;

procedure RegisterResource(const Uri, Name, Title, Description, MimeType: string; Tier: TMCPTier;
  Reader: TMCPResourceReader);
// UriTemplate like 'rageengine://memory/{address}{?size}'; the reader parses the uri.
procedure RegisterResourceTemplate(const UriTemplate, Name, Title, Description, MimeType: string;
  Tier: TMCPTier; Reader: TMCPResourceReader);
// Args entries are 'name|description|required' or '...|optional'; Text uses the name in braces.
procedure RegisterPrompt(const Name, Title, Description: string; const Args: array of string;
  const Text: string);

{ Raises EToolError unless the tier is allowed now (workspace grant or process grant). }
procedure CheckTier(Tier: TMCPTier);
{ Argument checks against a tool's input schema: types, enum, limits, required, unknown names. }
function ValidateArguments(const SchemaText: string; Args: TJSONObject; out Why: string): Boolean;

type
  TMCPProtocol = class
  private
    FToken, FServerVersion, FInstructions: string;
    FPort: Word;
    FLock: TCriticalSection;
    FLegacyClient: string;
    FRunning: Integer;          // calls holding a slot
    FTokens: Double;            // rate limit bucket
    FRefilled: QWord;
    FActive: TFPList;           // contexts of calls in progress, for notifications/cancelled
  public
    constructor Create(const AToken, AServerVersion, AInstructions: string);
    destructor Destroy; override;
    { The OnRequest handler of the HTTP server. }
    procedure HandleHttp(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
      var AResponse: TFPHTTPConnectionResponse);
    property Port: Word read FPort write FPort;   // for the Host check
    property Token: string read FToken;
  end;

implementation

uses
  jsonparser, jsonscanner, base64, mcpaccess, mcpdispatch, mcphttp;

const
  E_PARSE = -32700;
  E_REQUEST = -32600;
  E_NOMETHOD = -32601;
  E_PARAMS = -32602;
  E_INTERNAL = -32603;
  E_HEADER_MISMATCH = -32020;
  E_VERSION = -32022;
  SERVER_NAME = 'RageEngine-MCP';
  RATE_BURST = 200;
  RATE_PER_SECOND = 100;
  SLOT_WAIT_MS = 10000;
  META_VERSION = 'io.modelcontextprotocol/protocolVersion';
  META_CLIENT = 'io.modelcontextprotocol/clientInfo';
  META_CAPS = 'io.modelcontextprotocol/clientCapabilities';
  META_SERVER = 'io.modelcontextprotocol/serverInfo';

type
  TResourceEntry = record
    Uri, Name, Title, Description, MimeType: string;
    Tier: TMCPTier;
    Reader: TMCPResourceReader;
    Template: Boolean;
  end;

  TPromptEntry = record
    Name, Title, Description, Text: string;
    Args: array of record
      Name, Description: string;
      Required: Boolean;
    end;
  end;

  TCallContext = class(TMCPCallContext)
  private
    FConnection: TFPHTTPConnection;
    FModern, FCanStream: Boolean;
    FProgressToken: TJSONData;     // not owned
    FStreaming, FBroken: Boolean;
    FCancelRequested: Boolean;
    FLastCheck, FLastProgress: QWord;
    FProgressValue: Double;
    function WriteRaw(const S: AnsiString): Boolean;
  public
    IdText: string;                // JSON text of the request id
    function Cancelled: Boolean; override;
    procedure Progress(Value, Total: Double; const Msg: string); override;
  end;

var
  Resources: array of TResourceEntry;
  Prompts: array of TPromptEntry;

procedure AddResource(const Uri, Name, Title, Description, MimeType: string; Tier: TMCPTier;
  Reader: TMCPResourceReader; Template: Boolean);
var
  R: TResourceEntry;
begin
  R.Uri := Uri; R.Name := Name; R.Title := Title; R.Description := Description;
  R.MimeType := MimeType; R.Tier := Tier; R.Reader := Reader; R.Template := Template;
  SetLength(Resources, Length(Resources) + 1);
  Resources[High(Resources)] := R;
end;

procedure RegisterResource(const Uri, Name, Title, Description, MimeType: string; Tier: TMCPTier;
  Reader: TMCPResourceReader);
begin
  AddResource(Uri, Name, Title, Description, MimeType, Tier, Reader, False);
end;

procedure RegisterResourceTemplate(const UriTemplate, Name, Title, Description, MimeType: string;
  Tier: TMCPTier; Reader: TMCPResourceReader);
begin
  AddResource(UriTemplate, Name, Title, Description, MimeType, Tier, Reader, True);
end;

procedure RegisterPrompt(const Name, Title, Description: string; const Args: array of string;
  const Text: string);
var
  P: TPromptEntry;
  I: Integer;
  Parts: TStringList;
begin
  P.Name := Name; P.Title := Title; P.Description := Description; P.Text := Text;
  SetLength(P.Args, Length(Args));
  Parts := TStringList.Create;
  try
    Parts.Delimiter := '|';
    Parts.StrictDelimiter := True;
    for I := 0 to High(Args) do
    begin
      Parts.DelimitedText := Args[I];
      P.Args[I].Name := Parts[0];
      P.Args[I].Description := Parts[1];
      P.Args[I].Required := Parts[2] = 'required';
    end;
  finally
    Parts.Free;
  end;
  SetLength(Prompts, Length(Prompts) + 1);
  Prompts[High(Prompts)] := P;
end;

procedure CheckTier(Tier: TMCPTier);
begin
  if Tier in PROCESS_TIERS then
    Access.Check(Tier)
  else if not Core.WorkspaceAllowed(Tier) then
    raise EToolError.CreateTool('tier_required', 'This needs the "' + TierName(Tier) + '" level',
      'Ask the person to tick it in the MCP Manager, or call request_access with levels ["' +
      TierName(Tier) + '"]');
end;

{ ---- text and JSON helpers --------------------------------------------------------------------- }

function Utf8Length(const S: string; I: Integer): Integer;   // bytes of a valid sequence, else 0
var
  B, B1: Byte;
  N, K: Integer;
begin
  B := Ord(S[I]);
  if B < $80 then Exit(1);
  if (B >= $C2) and (B <= $DF) then N := 2
  else if (B >= $E0) and (B <= $EF) then N := 3
  else if (B >= $F0) and (B <= $F4) then N := 4
  else Exit(0);
  if I + N - 1 > Length(S) then Exit(0);
  for K := 1 to N - 1 do
    if (Ord(S[I + K]) and $C0) <> $80 then Exit(0);
  B1 := Ord(S[I + 1]);
  if ((B = $E0) and (B1 < $A0)) or ((B = $ED) and (B1 > $9F)) or ((B = $F0) and (B1 < $90))
    or ((B = $F4) and (B1 > $8F)) then Exit(0);
  Result := N;
end;

function ValidUtf8(const S: string): Boolean;
var
  I, N: Integer;
begin
  I := 1;
  while I <= Length(S) do
  begin
    N := Utf8Length(S, I);
    if N = 0 then Exit(False);
    Inc(I, N);
  end;
  Result := True;
end;

{ Text read from a process can be anything: invalid bytes become U+FFFD so the reply stays JSON.
  Bytes are written one by one: a string literal would be converted between code pages. }
function CleanUtf8(const S: string): string;
var
  I, N, L: Integer;
begin
  SetLength(Result, Length(S) * 3);
  L := 0;
  I := 1;
  while I <= Length(S) do
  begin
    N := Utf8Length(S, I);
    if N = 0 then
    begin
      Result[L + 1] := AnsiChar($EF);
      Result[L + 2] := AnsiChar($BF);
      Result[L + 3] := AnsiChar($BD);
      Inc(L, 3);
      Inc(I);
    end
    else
    begin
      Move(S[I], Result[L + 1], N);
      Inc(L, N);
      Inc(I, N);
    end;
  end;
  SetLength(Result, L);
end;

procedure SanitizeJson(D: TJSONData);
var
  I: Integer;
  S: string;
begin
  case D.JSONType of
    jtString:
      begin
        S := D.AsString;
        if not ValidUtf8(S) then D.AsString := CleanUtf8(S);
      end;
    jtArray, jtObject:
      for I := 0 to D.Count - 1 do SanitizeJson(D.Items[I]);
  end;
end;

{ The parser recurses once per level: a deeply nested body would overflow the stack. }
function JsonDepthOk(const S: string): Boolean;
var
  I, Depth: Integer;
  InString: Boolean;
begin
  Depth := 0;
  InString := False;
  I := 1;
  while I <= Length(S) do
  begin
    if InString then
    begin
      if S[I] = '\' then Inc(I)
      else if S[I] = '"' then InString := False;
    end
    else
      case S[I] of
        '"': InString := True;
        '[', '{':
          begin
            Inc(Depth);
            if Depth > MAX_JSON_DEPTH then Exit(False);
          end;
        ']', '}': Dec(Depth);
      end;
    Inc(I);
  end;
  Result := True;
end;

function ParseBody(const Body: string): TJSONData;   // nil when it is not one JSON value
var
  P: TJSONParser;
begin
  Result := nil;
  if (Trim(Body) = '') or not ValidUtf8(Body) or not JsonDepthOk(Body) then Exit;
  P := TJSONParser.Create(Body, [joUTF8, joStrict]);
  try
    try
      Result := P.Parse;
    except
      Result := nil;
    end;
  finally
    P.Free;
  end;
end;

function ConstantTimeEquals(const A, B: string): Boolean;
var
  I, Diff: Integer;
begin
  Diff := Length(A) xor Length(B);
  for I := 1 to Length(B) do
    if I <= Length(A) then Diff := Diff or (Ord(A[I]) xor Ord(B[I]))
    else Diff := Diff or Ord(B[I]);
  Result := Diff = 0;
end;

function SafeHeader(const S: string): Boolean;
var
  I: Integer;
begin
  for I := 1 to Length(S) do
    if not (S[I] in [#9, #32..#126]) then Exit(False);
  Result := True;
end;

{ "=?base64?...?=" or the value itself. }
function DecodeHeader(const S: string; out Value: string): Boolean;
var
  Inner: string;
  I: Integer;
begin
  Value := S;
  if (Copy(S, 1, 9) <> '=?base64?') or (Copy(S, Length(S) - 1, 2) <> '?=') or (Length(S) < 11) then Exit(True);
  Inner := Copy(S, 10, Length(S) - 11);
  if (Length(Inner) mod 4) <> 0 then Exit(False);
  for I := 1 to Length(Inner) do
    if not (Inner[I] in ['A'..'Z', 'a'..'z', '0'..'9', '+', '/', '=']) then Exit(False);
  try
    Value := DecodeStringBase64(Inner, True);
    Result := True;
  except
    Result := False;
  end;
end;

function ServerInfo(const Version: string): TJSONObject;
begin
  Result := TJSONObject.Create(['name', SERVER_NAME, 'title', 'RageEngine', 'version', Version]);
end;

{ ---- schema validation -------------------------------------------------------------------------- }

function ValidateValue(Schema: TJSONObject; V: TJSONData; const Path: string; out Why: string): Boolean;
var
  Kind: string;
  I, J: Integer;
  Props, Child: TJSONObject;
  Req, Enum: TJSONArray;
  D: TJSONData;
  Found: Boolean;
  Num: Double;

  function Fail(const Msg: string): Boolean;
  begin
    Why := Path + ' ' + Msg;
    Result := False;
  end;

begin
  Why := '';
  Result := True;
  Kind := Schema.Get('type', '');
  if Kind = 'string' then
  begin
    if V.JSONType <> jtString then Exit(Fail('must be a string'));
    if Length(V.AsString) > Schema.Get('maxLength', MaxInt) then Exit(Fail('is too long'));
    if Length(V.AsString) < Schema.Get('minLength', 0) then Exit(Fail('is too short'));
    D := Schema.Find('enum');
    if D is TJSONArray then
    begin
      Enum := TJSONArray(D);
      Found := False;
      for J := 0 to Enum.Count - 1 do
        if Enum.Strings[J] = V.AsString then Found := True;
      if not Found then
      begin
        Kind := '';
        for J := 0 to Enum.Count - 1 do
        begin
          if Kind <> '' then Kind := Kind + ', ';
          Kind := Kind + Enum.Strings[J];
        end;
        Exit(Fail('must be one of: ' + Kind));
      end;
    end;
  end
  else if (Kind = 'integer') or (Kind = 'number') then
  begin
    if V.JSONType <> jtNumber then Exit(Fail('must be a ' + Kind));
    Num := V.AsFloat;
    if (Kind = 'integer') and ((Frac(Num) <> 0) or (Abs(Num) > 9e15)) then Exit(Fail('must be an integer'));
    D := Schema.Find('minimum');
    if (D <> nil) and (Num < D.AsFloat) then Exit(Fail('is below the minimum ' + D.AsString));
    D := Schema.Find('maximum');
    if (D <> nil) and (Num > D.AsFloat) then Exit(Fail('is above the maximum ' + D.AsString));
  end
  else if Kind = 'boolean' then
  begin
    if V.JSONType <> jtBoolean then Exit(Fail('must be true or false'));
  end
  else if Kind = 'array' then
  begin
    if V.JSONType <> jtArray then Exit(Fail('must be an array'));
    if V.Count > Schema.Get('maxItems', MaxInt) then Exit(Fail('has too many items (max ' +
      IntToStr(Schema.Get('maxItems', 0)) + ')'));
    if V.Count < Schema.Get('minItems', 0) then Exit(Fail('has too few items'));
    D := Schema.Find('items');
    if D is TJSONObject then
      for I := 0 to V.Count - 1 do
        if not ValidateValue(TJSONObject(D), V.Items[I], Path + '[' + IntToStr(I) + ']', Why) then Exit(False);
  end
  else if Kind = 'object' then
  begin
    if V.JSONType <> jtObject then Exit(Fail('must be an object'));
    Props := nil;
    D := Schema.Find('properties');
    if D is TJSONObject then Props := TJSONObject(D);
    D := Schema.Find('required');
    if D is TJSONArray then
    begin
      Req := TJSONArray(D);
      for I := 0 to Req.Count - 1 do
        if (TJSONObject(V).Find(Req.Strings[I]) = nil) or (TJSONObject(V).Find(Req.Strings[I]).JSONType = jtNull) then
        begin
          Why := 'Missing required parameter: ' + Req.Strings[I];
          Exit(False);
        end;
    end;
    for I := 0 to V.Count - 1 do
    begin
      Child := nil;
      if (Props <> nil) and (Props.Find(TJSONObject(V).Names[I]) is TJSONObject) then
        Child := TJSONObject(Props.Find(TJSONObject(V).Names[I]));
      if Child = nil then
      begin
        if Schema.Get('additionalProperties', True) = False then
        begin
          Why := 'Unknown parameter: ' + TJSONObject(V).Names[I];
          Exit(False);
        end;
        Continue;
      end;
      // null stands for "not given"
      if V.Items[I].JSONType = jtNull then Continue;
      if not ValidateValue(Child, V.Items[I], TJSONObject(V).Names[I], Why) then Exit(False);
    end;
  end;
end;

function ValidateArguments(const SchemaText: string; Args: TJSONObject; out Why: string): Boolean;
var
  Schema: TJSONData;
begin
  Schema := GetJSON(SchemaText);
  try
    Result := ValidateValue(TJSONObject(Schema), Args, 'arguments', Why);
  finally
    Schema.Free;
  end;
end;

{ ---- call context ------------------------------------------------------------------------------- }

function TCallContext.WriteRaw(const S: AnsiString): Boolean;
begin
  Result := not FBroken;
  if not Result then Exit;
  try
    FConnection.Socket.WriteBuffer(S[1], Length(S));
  except
    FBroken := True;
    Result := False;
  end;
end;

function TCallContext.Cancelled: Boolean;
begin
  if FCancelRequested or DispatchStopping then Exit(True);
  // modern clients cancel by closing the response stream; legacy ones send a notification
  if FModern then
  begin
    if FBroken then Exit(True);
    if (FConnection <> nil) and (GetTickCount64 - FLastCheck >= 100) then
    begin
      FLastCheck := GetTickCount64;
      if ClientGone(FConnection) then
      begin
        FBroken := True;
        FCancelRequested := True;
      end;
    end;
  end;
  Result := FCancelRequested;
end;

procedure TCallContext.Progress(Value, Total: Double; const Msg: string);
var
  N, P: TJSONObject;
begin
  if (FProgressToken = nil) or not FCanStream or FBroken then Exit;
  // the value must grow; at most five events a second
  if FStreaming and ((Value <= FProgressValue) or (GetTickCount64 - FLastProgress < 200)) then Exit;
  if not FStreaming then
  begin
    if not WriteRaw('HTTP/1.1 200 OK'#13#10'Content-Type: text/event-stream'#13#10 +
      'Cache-Control: no-store'#13#10'X-Accel-Buffering: no'#13#10'Connection: close'#13#10#13#10) then Exit;
    FStreaming := True;
  end;
  FProgressValue := Value;
  FLastProgress := GetTickCount64;
  P := TJSONObject.Create;
  P.Add('progressToken', FProgressToken.Clone);
  P.Add('progress', Value);
  if Total > 0 then P.Add('total', Total);
  if Msg <> '' then P.Add('message', Msg);
  N := TJSONObject.Create(['jsonrpc', '2.0', 'method', 'notifications/progress']);
  N.Add('params', P);
  try
    SanitizeJson(N);
    WriteRaw('data: ' + N.AsJSON + #10#10);
  finally
    N.Free;
  end;
end;

{ ---- responses ---------------------------------------------------------------------------------- }

procedure SendBody(AResponse: TFPHTTPConnectionResponse; Code: Integer; const Body: AnsiString);
var
  S: TMemoryStream;
begin
  S := TMemoryStream.Create;
  if Body <> '' then S.WriteBuffer(Body[1], Length(Body));
  S.Position := 0;
  AResponse.Code := Code;
  if Code = 202 then AResponse.CodeText := 'Accepted';
  if Body <> '' then AResponse.ContentType := 'application/json' else AResponse.ContentType := 'text/plain';
  AResponse.FreeContentStream := True;
  AResponse.ContentStream := S;
  AResponse.SetCustomHeader('Cache-Control', 'no-store');
  AResponse.SetCustomHeader('Connection', 'close');
end;

procedure SendPlain(AResponse: TFPHTTPConnectionResponse; Code: Integer; const Text: string);
begin
  SendBody(AResponse, Code, TJSONObject.Create(['error', Text]).AsJSON);
end;

{ Takes ownership of Id (nil = null) and Data. }
function RpcError(Id: TJSONData; Code: Integer; const Msg: string; Data: TJSONData = nil): TJSONObject;
var
  E: TJSONObject;
begin
  Result := TJSONObject.Create(['jsonrpc', '2.0']);
  if Id = nil then Id := TJSONNull.Create;
  Result.Add('id', Id);
  E := TJSONObject.Create(['code', Code, 'message', Msg]);
  if Data <> nil then E.Add('data', Data);
  Result.Add('error', E);
end;

procedure SendJson(AResponse: TFPHTTPConnectionResponse; Code: Integer; Obj: TJSONObject);
begin
  try
    SanitizeJson(Obj);
    SendBody(AResponse, Code, Obj.AsJSON);
  finally
    Obj.Free;
  end;
end;

{ ---- the protocol ------------------------------------------------------------------------------- }

constructor TMCPProtocol.Create(const AToken, AServerVersion, AInstructions: string);
begin
  inherited Create;
  FToken := AToken;
  FServerVersion := AServerVersion;
  FInstructions := AInstructions;
  FLock := TCriticalSection.Create;
  FActive := TFPList.Create;
  FTokens := RATE_BURST;
  FRefilled := GetTickCount64;
  FLegacyClient := 'unknown';
end;

destructor TMCPProtocol.Destroy;
begin
  FActive.Free;
  FLock.Free;
  inherited Destroy;
end;

function ToolJson(const T: TMCPTool): TJSONObject;
var
  A: TJSONObject;
  Need: string;
begin
  Result := TJSONObject.Create;
  Result.Add('name', T.Name);
  Result.Add('title', T.Title);
  Need := 'Requires: ' + TierName(T.Tier) + '. ';
  Result.Add('description', StringReplace(T.Description, '{tier}', Need, []));
  Result.Add('inputSchema', GetJSON(T.InputSchema));
  A := TJSONObject.Create;
  A.Add('title', T.Title);
  A.Add('readOnlyHint', tfReadOnly in T.Flags);
  A.Add('destructiveHint', tfDestructive in T.Flags);
  A.Add('idempotentHint', tfIdempotent in T.Flags);
  A.Add('openWorldHint', tfOpenWorld in T.Flags);
  Result.Add('annotations', A);
end;

function ResourceJson(const R: TResourceEntry): TJSONObject;
begin
  Result := TJSONObject.Create;
  if R.Template then Result.Add('uriTemplate', R.Uri) else Result.Add('uri', R.Uri);
  Result.Add('name', R.Name);
  Result.Add('title', R.Title);
  Result.Add('description', R.Description);
  Result.Add('mimeType', R.MimeType);
end;

function FindResource(const Uri: string; out R: TResourceEntry): Boolean;
var
  I, P: Integer;
  Prefix: string;
begin
  for I := 0 to High(Resources) do
    if not Resources[I].Template and (Resources[I].Uri = Uri) then
    begin
      R := Resources[I];
      Exit(True);
    end;
  for I := 0 to High(Resources) do
    if Resources[I].Template then
    begin
      P := Pos('{', Resources[I].Uri);
      Prefix := Copy(Resources[I].Uri, 1, P - 1);
      if (Copy(Uri, 1, Length(Prefix)) = Prefix) and (Length(Uri) > Length(Prefix)) then
      begin
        R := Resources[I];
        Exit(True);
      end;
    end;
  Result := False;
end;

procedure TMCPProtocol.HandleHttp(Sender: TObject; var ARequest: TFPHTTPConnectionRequest;
  var AResponse: TFPHTTPConnectionResponse);
var
  Msg, Params, Meta, ResObj, Info: TJSONObject;
  Data, D: TJSONData;
  Id: TJSONData;          // inside Msg
  Method, HeaderVersion, ClientName, Version, Expected, H, Decoded: string;
  Modern, Cacheable: Boolean;
  Ttl: Integer;

  function IdCopy: TJSONData;
  begin
    if Id = nil then Result := nil else Result := Id.Clone;
  end;

  procedure Error(HttpCode, Code: Integer; const Text: string; Extra: TJSONData = nil);
  begin
    SendJson(AResponse, HttpCode, RpcError(IdCopy, Code, Text, Extra));
  end;

  function Header(const Name: string): string;
  begin
    Result := ARequest.CustomHeaders.Values[Name];
    if Result = '' then Result := ARequest.GetFieldByName(Name);
    Result := Trim(Result);
  end;

  function RateLimited: Boolean;
  var
    Now_: QWord;
  begin
    FLock.Enter;
    try
      Now_ := GetTickCount64;
      FTokens := FTokens + (Now_ - FRefilled) * RATE_PER_SECOND / 1000;
      if FTokens > RATE_BURST then FTokens := RATE_BURST;
      FRefilled := Now_;
      Result := FTokens < 1;
      if not Result then FTokens := FTokens - 1;
    finally
      FLock.Leave;
    end;
  end;

  function TakeSlot: Boolean;
  var
    T0: QWord;
  begin
    T0 := GetTickCount64;
    repeat
      FLock.Enter;
      try
        Result := FRunning < MAX_CONCURRENT_CALLS;
        if Result then Inc(FRunning);
      finally
        FLock.Leave;
      end;
      if Result then Exit;
      Sleep(20);
    until DispatchStopping or (GetTickCount64 - T0 > SLOT_WAIT_MS);
  end;

  procedure FreeSlot;
  begin
    FLock.Enter;
    try Dec(FRunning); finally FLock.Leave; end;
  end;

  { notifications/cancelled: legacy clients on this transport and the bridge }
  procedure CancelRequest(const RequestId: string);
  var
    I, Matches, Last: Integer;
  begin
    FLock.Enter;
    try
      Matches := 0;
      Last := -1;
      for I := 0 to FActive.Count - 1 do
        if TCallContext(FActive[I]).IdText = RequestId then
        begin
          Inc(Matches);
          Last := I;
        end;
      // several clients can use the same id: do not guess
      if Matches = 1 then TCallContext(FActive[Last]).FCancelRequested := True;
    finally
      FLock.Leave;
    end;
  end;

  function NewContext(Args: TJSONObject): TCallContext;
  var
    Token: TJSONData;
  begin
    Result := TCallContext.Create;
    Result.Client := ClientName;
    Result.Args := Args;
    Result.Summary := 'ok';
    Result.FConnection := ARequest.Connection;
    Result.FModern := Modern;
    Result.IdText := Id.AsJSON;
    Result.FCanStream := Pos('text/event-stream', LowerCase(Header('Accept'))) > 0;
    if Meta <> nil then
    begin
      Token := Meta.Find('progressToken');
      if (Token <> nil) and (Token.JSONType in [jtString, jtNumber]) then Result.FProgressToken := Token;
    end;
    FLock.Enter;
    try FActive.Add(Result); finally FLock.Leave; end;
  end;

  procedure DropContext(C: TCallContext);
  begin
    FLock.Enter;
    try FActive.Remove(C); finally FLock.Leave; end;
    C.Free;
  end;

  { The reply of a call, as plain JSON or as the last event of its progress stream. }
  procedure Deliver(C: TCallContext; Obj: TJSONObject);
  begin
    if C.FStreaming then
    begin
      try
        SanitizeJson(Obj);
        C.WriteRaw('data: ' + Obj.AsJSON + #10#10);
      finally
        Obj.Free;
      end;
      FreeAndNil(AResponse);
    end
    else if C.FCancelRequested then
    begin
      // no response is owed for a cancelled request: close
      Obj.Free;
      FreeAndNil(AResponse);
    end
    else
      SendJson(AResponse, 200, Obj);
  end;

  function Success(Res: TJSONObject): TJSONObject;
  var
    M: TJSONObject;
  begin
    if Modern then
    begin
      Res.Add('resultType', 'complete');
      M := TJSONObject.Create;
      M.Add(META_SERVER, ServerInfo(FServerVersion));
      Res.Add('_meta', M);
      if Cacheable then
      begin
        Res.Add('ttlMs', Ttl);
        Res.Add('cacheScope', 'private');
      end;
    end;
    Result := TJSONObject.Create(['jsonrpc', '2.0']);
    Result.Add('id', IdCopy);
    Result.Add('result', Res);
  end;

  procedure ListReply(const Key: string; Items: TJSONArray);
  var
    R: TJSONObject;
  begin
    if (Params <> nil) and (Params.Find('cursor') <> nil) then
    begin
      Items.Free;
      Error(200, E_PARAMS, 'Invalid cursor: this list has a single page');
      Exit;
    end;
    R := TJSONObject.Create;
    R.Add(Key, Items);
    Cacheable := True;
    Ttl := 300000;
    SendJson(AResponse, 200, Success(R));
  end;

  procedure CallTool;
  var
    Name, Code, Hint, Text, Outcome, AuditArgs, Why: string;
    Tool: TMCPTool;
    Args, Out_, Item: TJSONObject;
    Content: TJSONArray;
    OwnArgs, HaveSlot, Failed: Boolean;
    Seq, T0: Int64;
    C: TCallContext;
  begin
    if (Params = nil) or not (Params.Find('name') is TJSONString) then
    begin
      Error(200, E_PARAMS, 'Missing tool name');
      Exit;
    end;
    Name := Params.Strings['name'];
    D := Params.Find('arguments');
    if (D <> nil) and (D.JSONType <> jtNull) and not (D is TJSONObject) then
    begin
      Error(200, E_PARAMS, 'arguments must be an object');
      Exit;
    end;
    if not FindTool(Name, Tool) then
    begin
      Core.Log(ClientName, CleanUtf8(Copy(Name, 1, 48)), 'error', 'unknown tool', 0);
      Error(200, E_PARAMS, 'Unknown tool: ' + CleanUtf8(Copy(Name, 1, 80)));
      Exit;
    end;
    OwnArgs := not (D is TJSONObject);
    if OwnArgs then Args := TJSONObject.Create else Args := TJSONObject(D);
    HaveSlot := False;
    C := nil;
    Out_ := nil;
    try
      if not (tfControlPlane in Tool.Flags) then
      begin
        HaveSlot := TakeSlot;
        if not HaveSlot then
        begin
          AResponse.SetCustomHeader('Retry-After', '2');
          Error(429, E_INTERNAL, 'Too many requests are running');
          Exit;
        end;
      end;
      C := NewContext(Args);
      if Args.Count > 0 then AuditArgs := Args.AsJSON else AuditArgs := '';
      T0 := GetTickCount64;
      Seq := Core.BeginCall(ClientName, Name, TierName(Tool.Tier), AuditArgs);
      Failed := True;
      Outcome := 'error';
      Code := ''; Hint := ''; Text := '';
      try
        CheckTier(Tool.Tier);
        if not ValidateArguments(Tool.InputSchema, Args, Why) then
          raise EToolError.CreateTool('invalid_argument', Why, 'Check the input schema of ' + Name);
        Out_ := Tool.Handler(C);
        Failed := False;
        Outcome := 'ok';
      except
        on E: EToolError do
        begin
          Code := E.Code; Text := E.Message; Hint := E.Hint;
          if (Code = 'no_access') or (Code = 'tier_required') then Outcome := 'denied'
          else if Code = 'cancelled' then Outcome := 'cancelled';
          C.Summary := Code + ': ' + Text;
        end;
        on E: Exception do
        begin
          Code := 'engine_error'; Text := E.Message;
          C.Summary := Code + ': ' + Text;
        end;
      end;
      if Failed then
      begin
        FreeAndNil(Out_);
        Out_ := TJSONObject.Create(['code', Code, 'message', Text]);
        if Hint <> '' then Out_.Add('hint', Hint);
      end;
      SanitizeJson(Out_);
      Text := Out_.AsJSON;
      if Length(Text) > MAX_RESULT_BYTES then
      begin
        FreeAndNil(Out_);
        Out_ := TJSONObject.Create(['code', 'too_large', 'message',
          'The result is ' + IntToStr(Length(Text) div 1024) + ' KB, more than the limit',
          'hint', 'Ask for less: use limit and cursor, or a smaller size']);
        Text := Out_.AsJSON;
        Failed := True;
        Outcome := 'error';
        C.Summary := 'too_large';
      end;
      Core.EndCall(Seq, Outcome, C.Summary, Integer(GetTickCount64 - T0), C.Target, C.ChangeId);

      ResObj := TJSONObject.Create;
      Content := TJSONArray.Create;
      Item := TJSONObject.Create(['type', 'text']);
      Item.Add('text', Text);
      Content.Add(Item);
      ResObj.Add('content', Content);
      ResObj.Add('structuredContent', Out_);
      Out_ := nil;
      if Failed then ResObj.Add('isError', True);
      Cacheable := False;
      Deliver(C, Success(ResObj));
    finally
      Out_.Free;
      if C <> nil then DropContext(C);
      if HaveSlot then FreeSlot;
      if OwnArgs then Args.Free;
    end;
  end;

  procedure ReadResource;
  var
    Uri, Mime, Text, Why, Code, Hint: string;
    R: TResourceEntry;
    C: TCallContext;
    Args, Res, Item: TJSONObject;
    Contents: TJSONArray;
    Seq, T0: Int64;
    Failed: Boolean;
    Err: TJSONObject;
  begin
    if (Params = nil) or not (Params.Find('uri') is TJSONString) then
    begin
      Error(200, E_PARAMS, 'Missing uri');
      Exit;
    end;
    Uri := Params.Strings['uri'];
    if not FindResource(Uri, R) then
    begin
      Error(200, E_PARAMS, 'Resource not found', TJSONObject.Create(['uri', CleanUtf8(Uri)]));
      Exit;
    end;
    if not TakeSlot then
    begin
      AResponse.SetCustomHeader('Retry-After', '2');
      Error(429, E_INTERNAL, 'Too many requests are running');
      Exit;
    end;
    Args := TJSONObject.Create;
    C := nil;
    try
      C := NewContext(Args);
      T0 := GetTickCount64;
      Seq := Core.BeginCall(ClientName, 'resources/read', TierName(R.Tier), Uri);
      Failed := True;
      try
        CheckTier(R.Tier);
        Mime := R.MimeType;
        Text := R.Reader(C, Uri, Mime);
        if Length(Text) > MAX_RESULT_BYTES then
        begin
          Text := Copy(Text, 1, MAX_RESULT_BYTES);
          Text := Text + #10'[truncated]';
        end;
        Failed := False;
      except
        on E: EToolError do
        begin
          Code := E.Code; Why := E.Message; Hint := E.Hint;
        end;
        on E: Exception do
        begin
          Code := 'engine_error'; Why := E.Message; Hint := '';
        end;
      end;
      if Failed then
      begin
        Core.EndCall(Seq, 'error', Code + ': ' + Why, Integer(GetTickCount64 - T0), C.Target);
        Err := TJSONObject.Create(['code', Code, 'uri', CleanUtf8(Uri)]);
        if Hint <> '' then Err.Add('hint', Hint);
        if Code = 'engine_error' then Error(200, E_INTERNAL, Why, Err)
        else Error(200, E_PARAMS, Why, Err);
        Exit;
      end;
      Core.EndCall(Seq, 'ok', C.Summary, Integer(GetTickCount64 - T0), C.Target);
      Item := TJSONObject.Create(['uri', Uri, 'mimeType', Mime, 'text', Text]);
      Contents := TJSONArray.Create;
      Contents.Add(Item);
      Res := TJSONObject.Create;
      Res.Add('contents', Contents);
      Cacheable := True;
      Ttl := 0;
      Deliver(C, Success(Res));
    finally
      if C <> nil then DropContext(C);
      Args.Free;
      FreeSlot;
    end;
  end;

  procedure GetPrompt;
  var
    I, J: Integer;
    Name, Text, Value: string;
    Args, Res, Message_: TJSONObject;
    Messages: TJSONArray;
  begin
    if (Params = nil) or not (Params.Find('name') is TJSONString) then
    begin
      Error(200, E_PARAMS, 'Missing prompt name');
      Exit;
    end;
    Name := Params.Strings['name'];
    Args := nil;
    if Params.Find('arguments') is TJSONObject then Args := TJSONObject(Params.Find('arguments'));
    for I := 0 to High(Prompts) do
      if Prompts[I].Name = Name then
      begin
        Text := Prompts[I].Text;
        for J := 0 to High(Prompts[I].Args) do
        begin
          Value := '';
          if (Args <> nil) and (Args.Find(Prompts[I].Args[J].Name) is TJSONString) then
            Value := Args.Strings[Prompts[I].Args[J].Name];
          if (Value = '') and Prompts[I].Args[J].Required then
          begin
            Error(200, E_PARAMS, 'Missing required argument: ' + Prompts[I].Args[J].Name);
            Exit;
          end;
          if Value = '' then Value := '(not given)';
          if Length(Value) > 512 then Value := Copy(Value, 1, 512);
          Text := StringReplace(Text, '{' + Prompts[I].Args[J].Name + '}', Value, [rfReplaceAll]);
        end;
        Message_ := TJSONObject.Create(['role', 'user']);
        Message_.Add('content', TJSONObject.Create(['type', 'text', 'text', Text]));
        Messages := TJSONArray.Create;
        Messages.Add(Message_);
        Res := TJSONObject.Create(['description', Prompts[I].Description]);
        Res.Add('messages', Messages);
        Cacheable := False;
        SendJson(AResponse, 200, Success(Res));
        Exit;
      end;
    Error(200, E_PARAMS, 'Unknown prompt: ' + CleanUtf8(Copy(Name, 1, 80)));
  end;

  function Capabilities: TJSONObject;
  begin
    Result := TJSONObject.Create;
    Result.Add('tools', TJSONObject.Create);
    if Length(Resources) > 0 then Result.Add('resources', TJSONObject.Create);
    if Length(Prompts) > 0 then Result.Add('prompts', TJSONObject.Create);
  end;

  function PromptList: TJSONArray;
  var
    I, J: Integer;
    R: TJSONObject;
    A: TJSONArray;
  begin
    Result := TJSONArray.Create;
    for I := 0 to High(Prompts) do
    begin
      A := TJSONArray.Create;
      for J := 0 to High(Prompts[I].Args) do
        A.Add(TJSONObject.Create(['name', Prompts[I].Args[J].Name,
          'description', Prompts[I].Args[J].Description, 'required', Prompts[I].Args[J].Required]));
      R := TJSONObject.Create(['name', Prompts[I].Name, 'title', Prompts[I].Title,
        'description', Prompts[I].Description]);
      R.Add('arguments', A);
      Result.Add(R);
    end;
  end;

  procedure Dispatch;
  var
    I: Integer;
    Items: TJSONArray;
    R: TJSONObject;
  begin
    if Method = 'tools/call' then CallTool
    else if Method = 'tools/list' then
    begin
      // every tool, always, in the same order: clients cache the list
      Items := TJSONArray.Create;
      for I := 0 to ToolCount - 1 do Items.Add(ToolJson(ToolAt(I)));
      ListReply('tools', Items);
    end
    else if (Method = 'server/discover') and Modern then
    begin
      R := TJSONObject.Create;
      Items := TJSONArray.Create;
      for I := 0 to High(SUPPORTED_VERSIONS) do Items.Add(SUPPORTED_VERSIONS[I]);
      R.Add('supportedVersions', Items);
      R.Add('capabilities', Capabilities);
      R.Add('instructions', FInstructions);
      Cacheable := True;
      Ttl := 300000;
      SendJson(AResponse, 200, Success(R));
    end
    else if (Method = 'ping') and not Modern then
      SendJson(AResponse, 200, Success(TJSONObject.Create))
    else if Method = 'resources/list' then
    begin
      Items := TJSONArray.Create;
      for I := 0 to High(Resources) do
        if not Resources[I].Template then Items.Add(ResourceJson(Resources[I]));
      ListReply('resources', Items);
    end
    else if Method = 'resources/templates/list' then
    begin
      Items := TJSONArray.Create;
      for I := 0 to High(Resources) do
        if Resources[I].Template then Items.Add(ResourceJson(Resources[I]));
      ListReply('resourceTemplates', Items);
    end
    else if Method = 'resources/read' then ReadResource
    else if Method = 'prompts/list' then ListReply('prompts', PromptList)
    else if Method = 'prompts/get' then GetPrompt
    else if Modern then Error(404, E_NOMETHOD, 'Method not found: ' + CleanUtf8(Copy(Method, 1, 80)))
    else Error(200, E_NOMETHOD, 'Method not found: ' + CleanUtf8(Copy(Method, 1, 80)));
  end;

begin
  // ---- the HTTP rules, before anything is parsed ----
  if ARequest.URI <> '/mcp' then
  begin
    SendPlain(AResponse, 404, 'Endpoint not found');
    Exit;
  end;
  if (Header('Origin') <> '') then
  begin
    SendPlain(AResponse, 403, 'Browser origins are not allowed');
    Exit;
  end;
  H := LowerCase(Trim(ARequest.Host));
  if (H <> '127.0.0.1:' + IntToStr(FPort)) and (H <> 'localhost:' + IntToStr(FPort)) then
  begin
    SendPlain(AResponse, 403, 'Unexpected Host header');
    Exit;
  end;
  if not ConstantTimeEquals(ARequest.Authorization, 'Bearer ' + FToken) then
  begin
    AResponse.SetCustomHeader('WWW-Authenticate', 'Bearer');
    SendPlain(AResponse, 401, 'Authentication required');
    Exit;
  end;
  if ARequest.Method <> 'POST' then
  begin
    AResponse.SetCustomHeader('Allow', 'POST');
    SendPlain(AResponse, 405, 'Method not allowed');
    Exit;
  end;
  if Pos('chunked', LowerCase(Header('Transfer-Encoding'))) > 0 then
  begin
    SendPlain(AResponse, 411, 'Content-Length is required');
    Exit;
  end;
  if RateLimited then
  begin
    AResponse.SetCustomHeader('Retry-After', '1');
    SendPlain(AResponse, 429, 'Too many requests');
    Exit;
  end;

  Data := ParseBody(ARequest.Content);
  Id := nil;
  if Data = nil then
  begin
    Error(400, E_PARSE, 'Parse error');
    Exit;
  end;
  try
    if not (Data is TJSONObject) then
    begin
      Error(400, E_REQUEST, 'Invalid Request: one JSON-RPC object per POST');
      Exit;
    end;
    Msg := TJSONObject(Data);
    D := Msg.Find('id');
    if (D <> nil) and ((D.JSONType = jtString) or ((D.JSONType = jtNumber) and (TJSONNumber(D).NumberType in [ntInteger, ntInt64]))) then
      Id := D;
    if not (Msg.Find('method') is TJSONString) then
    begin
      if (D <> nil) and ((Msg.Find('result') <> nil) or (Msg.Find('error') <> nil)) then
        SendBody(AResponse, 202, '')     // a response: this server asks nothing, ignore it
      else
        Error(400, E_REQUEST, 'Invalid Request');
      Exit;
    end;
    Method := Msg.Strings['method'];
    if not (Msg.Find('jsonrpc') is TJSONString) or (Msg.Strings['jsonrpc'] <> '2.0') or (Method = '') then
    begin
      Error(400, E_REQUEST, 'Invalid Request');
      Exit;
    end;
    Params := nil;
    D := Msg.Find('params');
    if D is TJSONObject then Params := TJSONObject(D);
    if Msg.Find('id') = nil then
    begin
      // a notification
      if (Method = 'notifications/cancelled') and (Params <> nil) and (Params.Find('requestId') <> nil) then
        CancelRequest(Params.Find('requestId').AsJSON);
      SendBody(AResponse, 202, '');
      Exit;
    end;
    if Id = nil then
    begin
      Error(400, E_REQUEST, 'Invalid Request: id must be a string or an integer');
      Exit;
    end;
    if (D <> nil) and (Params = nil) then
    begin
      Error(400, E_PARAMS, 'params must be an object');
      Exit;
    end;
    Meta := nil;
    if (Params <> nil) and (Params.Find('_meta') is TJSONObject) then Meta := TJSONObject(Params.Find('_meta'));
    HeaderVersion := Header('MCP-Protocol-Version');
    Modern := ((Meta <> nil) and (Meta.Find(META_VERSION) <> nil))
      or ((HeaderVersion = PROTOCOL_MODERN) and (Method <> 'initialize'));
    FLock.Enter;
    try ClientName := FLegacyClient; finally FLock.Leave; end;
    Cacheable := False;
    Ttl := 0;

    if Modern then
    begin
      if (Meta = nil) or not (Meta.Find(META_VERSION) is TJSONString) then
      begin
        Error(400, E_PARAMS, 'Missing _meta.' + META_VERSION);
        Exit;
      end;
      Version := Meta.Strings[META_VERSION];
      if (HeaderVersion = '') or (HeaderVersion <> Version) then
      begin
        Error(400, E_HEADER_MISMATCH, 'Header mismatch: MCP-Protocol-Version must equal ' + META_VERSION);
        Exit;
      end;
      if Version <> PROTOCOL_MODERN then
      begin
        ResObj := TJSONObject.Create;
        ResObj.Add('supported', TJSONArray.Create([SUPPORTED_VERSIONS[0], SUPPORTED_VERSIONS[1], SUPPORTED_VERSIONS[2]]));
        ResObj.Add('requested', CleanUtf8(Copy(Version, 1, 32)));
        Error(400, E_VERSION, 'Unsupported protocol version', ResObj);
        Exit;
      end;
      if not (Meta.Find(META_CAPS) is TJSONObject) then
      begin
        Error(400, E_PARAMS, 'Missing _meta.' + META_CAPS);
        Exit;
      end;
      H := Header('Mcp-Method');
      if (H = '') or not SafeHeader(H) or (H <> Method) then
      begin
        Error(400, E_HEADER_MISMATCH, 'Header mismatch: Mcp-Method must equal the method');
        Exit;
      end;
      if (Method = 'tools/call') or (Method = 'resources/read') or (Method = 'prompts/get') then
      begin
        if Method = 'resources/read' then Expected := 'uri' else Expected := 'name';
        if (Params = nil) or not (Params.Find(Expected) is TJSONString) then
        begin
          Error(400, E_PARAMS, 'Missing params.' + Expected);
          Exit;
        end;
        H := Header('Mcp-Name');
        if (H = '') or not SafeHeader(H) or not DecodeHeader(H, Decoded) or (Decoded <> Params.Strings[Expected]) then
        begin
          Error(400, E_HEADER_MISMATCH, 'Header mismatch: Mcp-Name must equal params.' + Expected);
          Exit;
        end;
      end;
      if Meta.Find(META_CLIENT) is TJSONObject then
      begin
        Info := TJSONObject(Meta.Find(META_CLIENT));
        if Info.Find('name') is TJSONString then ClientName := Info.Strings['name'];
      end;
      ClientName := Copy(CleanUtf8(RedactSecrets(ClientName)), 1, 48);
    end
    else
    begin
      if Method = 'initialize' then
      begin
        Version := '';
        if (Params <> nil) and (Params.Find('protocolVersion') is TJSONString) then
          Version := Params.Strings['protocolVersion'];
        if (Version <> SUPPORTED_VERSIONS[1]) and (Version <> SUPPORTED_VERSIONS[2]) then
          Version := SUPPORTED_VERSIONS[1];
        ClientName := 'unknown';
        if (Params <> nil) and (Params.Find('clientInfo') is TJSONObject) then
        begin
          Info := TJSONObject(Params.Find('clientInfo'));
          if Info.Find('name') is TJSONString then ClientName := Info.Strings['name'];
        end;
        ClientName := Copy(CleanUtf8(RedactSecrets(ClientName)), 1, 48);
        FLock.Enter;
        try FLegacyClient := ClientName; finally FLock.Leave; end;
        ResObj := TJSONObject.Create;
        ResObj.Add('protocolVersion', Version);
        ResObj.Add('capabilities', Capabilities);
        ResObj.Add('serverInfo', ServerInfo(FServerVersion));
        ResObj.Add('instructions', FInstructions);
        Core.Log(ClientName, 'initialize', 'ok', 'protocol ' + Version, 0);
        SendJson(AResponse, 200, Success(ResObj));
        Exit;
      end;
      if (HeaderVersion <> '') and (HeaderVersion <> SUPPORTED_VERSIONS[1]) and (HeaderVersion <> SUPPORTED_VERSIONS[2]) then
      begin
        Error(400, E_REQUEST, 'Unsupported MCP-Protocol-Version: ' + CleanUtf8(Copy(HeaderVersion, 1, 32)) +
          '. Supported: ' + PROTOCOL_MODERN + ' (with _meta), ' + SUPPORTED_VERSIONS[1] + ', ' + SUPPORTED_VERSIONS[2]);
        Exit;
      end;
    end;
    Dispatch;
  finally
    Data.Free;
  end;
end;

end.
