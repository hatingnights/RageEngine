unit mcpdispatch;

{ The way from an HTTP thread to the main thread, and the table of long running jobs.
  HTTP threads never touch the engine: they queue a procedure and wait for it, with a time limit
  and without blocking Stop. TThread.Synchronize is not used: it has neither.
  A queued procedure never runs inside another one (engine calls can pump messages). One that is
  given up while still queued never runs; one that started is always waited for, because it works
  on data of the waiting thread. No LCL, testable standalone. }

{$mode objfpc}{$H+}

interface

uses
  Windows, Classes, SysUtils, syncobjs, fpjson, mcpcore;

const
  MAX_RUNNING_JOBS = 8;
  JOB_RETENTION_MS = 10 * 60 * 1000;

type
  TMainProc = procedure of object;

  TMCPJobState = (jsRunning, jsDone, jsFailed, jsCancelled);

  { A long operation started on the main thread and advanced by the engine's own threads.
    The owner gives Poll (finished?) and Cancel, both called on the main thread only. }
  TMCPJob = class
  private
    FRefs: LongInt;
    FState: TMCPJobState;
    FProgress: Double;
    FMessage: string;
    FResult: TJSONObject;
    FErrorCode, FError: string;
    FCreated, FFinished: QWord;
    FDone: TEvent;
    procedure Finish(AState: TMCPJobState);
  public
    Id, Kind, Target: string;
    Epoch: Integer;                 // grant it belongs to
    constructor Create(const AKind: string);
    destructor Destroy; override;
    procedure AddRef;
    procedure Release;
    procedure SetProgress(Value: Double; const Msg: string);
    procedure Succeed(AResult: TJSONObject);     // takes ownership
    procedure Fail(const ACode, AMessage: string);
    function State: TMCPJobState;
    function Progress: Double;
    function ProgressMessage: string;
    function Wait(Ms: Cardinal): Boolean;        // True when finished
    { A copy of the outcome: job_id, kind, state, progress, result or error. }
    function ToJson: TJSONObject;
  end;

  { Base of whatever drives a job; the job frees it when it ends. }
  TMCPJobDriver = class
  public
    Job: TMCPJob;
    { Main thread. True when the work ended and Job was told. }
    function Poll: Boolean; virtual; abstract;
    { Main thread. Stops the work; the job is marked cancelled by the caller. }
    procedure Cancel; virtual; abstract;
  end;

{ Runs Proc on the main thread and waits. Raises what Proc raised (always an EToolError), or
  EToolError timeout / cancelled / busy_ui when Proc did not start. TimeoutMs is the time allowed
  for the main thread to take it. Called from the main thread it runs at once. }
procedure RunOnMain(const Proc: TMainProc; TimeoutMs: Cardinal = 15000; Ctx: TMCPCallContext = nil);

procedure DispatchStart;
procedure DispatchStop;          // main thread: refuses new work, releases every waiter
function DispatchStopping: Boolean;
{ True on the main thread while a queued procedure is running: the server must not be stopped
  from inside it (Stop would wait for the thread that waits for this procedure). }
function DispatchInJob: Boolean;

{ Jobs. AddJob and PollJobs / CancelJobs run on the main thread. }
function AddJob(const Kind: string; Driver: TMCPJobDriver): TMCPJob;   // raises when too many run
function FindJob(const Id: string): TMCPJob;    // nil when unknown; caller must Release
procedure PollJobs;
procedure CancelJob(const Id: string; const Why: string = 'cancelled');
procedure CancelAllJobs(const Why: string);
function RunningJobs: Integer;

{ HTTP thread: waits for a job up to WaitMs, forwarding its progress, and returns its outcome
  (still "running" when the time is up). A cancelled request cancels the job. }
function WaitForJob(Ctx: TMCPCallContext; Job: TMCPJob; WaitMs: Integer): TJSONObject;

var
  { Main thread: a non-empty reason when engine work must wait (a modal dialog is open). }
  DispatchBusyReason: function: string = nil;

implementation

type
  TItemState = (isQueued, isRunning, isDone, isAbandoned);

  TDispatchItem = class
    Proc: TMainProc;
    State: TItemState;
    Done: TEvent;
    Refs: LongInt;
    Failed: Boolean;
    Code, Msg, Hint: string;
    constructor Create(const AProc: TMainProc);
    destructor Destroy; override;
    procedure Release;
  end;

  TDispatcher = class
    procedure Pump;
  end;

  TJobEntry = record
    Job: TMCPJob;
    Driver: TMCPJobDriver;
  end;

var
  Lock: TCriticalSection;
  Queue: TFPList;
  Dispatcher: TDispatcher;
  Pumping: Boolean = False;
  Stopping: Boolean = False;
  Jobs: array of TJobEntry;
  NextJob: Integer = 0;

constructor TDispatchItem.Create(const AProc: TMainProc);
begin
  inherited Create;
  Proc := AProc;
  Done := TEvent.Create(nil, True, False, '');
  Refs := 2;   // the waiter and the queue
end;

destructor TDispatchItem.Destroy;
begin
  Done.Free;
  inherited Destroy;
end;

procedure TDispatchItem.Release;
begin
  if InterlockedDecrement(Refs) = 0 then Free;
end;

procedure RunItem(Item: TDispatchItem);
var
  Reason: string;
begin
  try
    Reason := '';
    if Assigned(DispatchBusyReason) then Reason := DispatchBusyReason();
    if Reason <> '' then
      raise EToolError.CreateTool('busy_ui', Reason, 'Ask the person to close the dialog, then retry');
    Item.Proc();
  except
    on E: EToolError do
    begin
      Item.Failed := True;
      Item.Code := E.Code; Item.Msg := E.Message; Item.Hint := E.Hint;
    end;
    on E: Exception do
    begin
      Item.Failed := True;
      Item.Code := 'engine_error'; Item.Msg := E.Message; Item.Hint := '';
    end;
  end;
end;

procedure TDispatcher.Pump;
var
  Item: TDispatchItem;
begin
  // a job that processes messages must not start the next one inside itself
  if Pumping then Exit;
  Pumping := True;
  try
    repeat
      Item := nil;
      Lock.Enter;
      try
        if Queue.Count > 0 then
        begin
          Item := TDispatchItem(Queue[0]);
          Queue.Delete(0);
          if Item.State = isQueued then
          begin
            if Stopping then Item.State := isAbandoned else Item.State := isRunning;
          end;
        end;
      finally
        Lock.Leave;
      end;
      if Item = nil then Break;
      if Item.State = isRunning then
      begin
        RunItem(Item);
        Lock.Enter;
        try Item.State := isDone; finally Lock.Leave; end;
      end;
      Item.Done.SetEvent;
      Item.Release;
    until False;
  finally
    Pumping := False;
  end;
end;

procedure RunOnMain(const Proc: TMainProc; TimeoutMs: Cardinal; Ctx: TMCPCallContext);
var
  Item: TDispatchItem;
  T0: QWord;
  Code, Msg, Hint: string;

  // only a procedure that has not started can be given up
  function Abandon(const ACode, AMessage: string): Boolean;
  begin
    Lock.Enter;
    try
      Result := Item.State = isQueued;
      if Result then Item.State := isAbandoned;
    finally
      Lock.Leave;
    end;
    if not Result then Exit;
    Code := ACode;
    Msg := AMessage + '; nothing was done';
    Hint := '';
  end;

begin
  if GetCurrentThreadId = MainThreadID then
  begin
    Proc();
    Exit;
  end;
  if Stopping then raise EToolError.CreateTool('cancelled', 'The server is stopping');
  Item := TDispatchItem.Create(Proc);
  Code := '';
  try
    Lock.Enter;
    try Queue.Add(Item); finally Lock.Leave; end;
    TThread.Queue(nil, @Dispatcher.Pump);
    T0 := GetTickCount64;
    while Item.Done.WaitFor(20) <> wrSignaled do
    begin
      if Stopping and Abandon('cancelled', 'The server is stopping') then Break;
      if (Ctx <> nil) and Ctx.Cancelled and Abandon('cancelled', 'The client cancelled the request') then Break;
      if (GetTickCount64 - T0 > TimeoutMs) and Abandon('timeout',
        'RageEngine did not answer in ' + IntToStr(TimeoutMs) + ' ms (a dialog may be open)') then Break;
    end;
    if (Code = '') and Item.Failed then
    begin
      Code := Item.Code; Msg := Item.Msg; Hint := Item.Hint;
    end;
    if (Code = '') and (Item.State = isAbandoned) then
    begin
      Code := 'cancelled'; Msg := 'The server is stopping; nothing was done'; Hint := '';
    end;
  finally
    Item.Release;
  end;
  if Code <> '' then raise EToolError.CreateTool(Code, Msg, Hint);
end;

procedure DispatchStart;
begin
  Stopping := False;
end;

procedure DispatchStop;
begin
  Stopping := True;
  CancelAllJobs('server stopped');
  // release the queued items now; their waiters see Stopping
  if (GetCurrentThreadId = MainThreadID) and not Pumping then Dispatcher.Pump;
end;

function DispatchStopping: Boolean;
begin
  Result := Stopping;
end;

function DispatchInJob: Boolean;
begin
  Result := Pumping and (GetCurrentThreadId = MainThreadID);
end;

{ TMCPJob }

constructor TMCPJob.Create(const AKind: string);
begin
  inherited Create;
  Kind := AKind;
  FRefs := 1;
  FState := jsRunning;
  FCreated := GetTickCount64;
  FDone := TEvent.Create(nil, True, False, '');
end;

destructor TMCPJob.Destroy;
begin
  FResult.Free;
  FDone.Free;
  inherited Destroy;
end;

procedure TMCPJob.AddRef;
begin
  InterlockedIncrement(FRefs);
end;

procedure TMCPJob.Release;
begin
  if InterlockedDecrement(FRefs) = 0 then Free;
end;

procedure TMCPJob.SetProgress(Value: Double; const Msg: string);
begin
  Lock.Enter;
  try
    if Value > FProgress then FProgress := Value;
    FMessage := Msg;
  finally
    Lock.Leave;
  end;
end;

procedure TMCPJob.Finish(AState: TMCPJobState);
begin
  FState := AState;
  FFinished := GetTickCount64;
  FDone.SetEvent;
end;

procedure TMCPJob.Succeed(AResult: TJSONObject);
begin
  Lock.Enter;
  try
    if FState <> jsRunning then
    begin
      AResult.Free;
      Exit;
    end;
    FResult := AResult;
    FProgress := 1;
    Finish(jsDone);
  finally
    Lock.Leave;
  end;
end;

procedure TMCPJob.Fail(const ACode, AMessage: string);
begin
  Lock.Enter;
  try
    if FState <> jsRunning then Exit;
    FErrorCode := ACode;
    FError := AMessage;
    if ACode = 'cancelled' then Finish(jsCancelled) else Finish(jsFailed);
  finally
    Lock.Leave;
  end;
end;

function TMCPJob.State: TMCPJobState;
begin
  Lock.Enter;
  try Result := FState; finally Lock.Leave; end;
end;

function TMCPJob.Progress: Double;
begin
  Lock.Enter;
  try Result := FProgress; finally Lock.Leave; end;
end;

function TMCPJob.ProgressMessage: string;
begin
  Lock.Enter;
  try Result := FMessage; finally Lock.Leave; end;
end;

function TMCPJob.Wait(Ms: Cardinal): Boolean;
begin
  Result := FDone.WaitFor(Ms) = wrSignaled;
end;

function TMCPJob.ToJson: TJSONObject;
const
  Names: array[TMCPJobState] of string = ('running', 'done', 'failed', 'cancelled');
begin
  Result := TJSONObject.Create;
  Lock.Enter;
  try
    Result.Add('job_id', Id);
    Result.Add('kind', Kind);
    Result.Add('state', Names[FState]);
    Result.Add('progress', Round(FProgress * 1000) / 1000);
    if (FState = jsRunning) and (FMessage <> '') then Result.Add('message', FMessage);
    if FResult <> nil then Result.Add('result', FResult.Clone);
    if FError <> '' then
      Result.Add('error', TJSONObject.Create(['code', FErrorCode, 'message', FError]));
  finally
    Lock.Leave;
  end;
end;

{ job table }

procedure RemoveJob(Index: Integer);
var
  I: Integer;
begin
  Jobs[Index].Driver.Free;
  Jobs[Index].Job.Release;
  for I := Index to High(Jobs) - 1 do Jobs[I] := Jobs[I + 1];
  SetLength(Jobs, Length(Jobs) - 1);
end;

function RunningJobs: Integer;
var
  I: Integer;
begin
  Result := 0;
  Lock.Enter;
  try
    for I := 0 to High(Jobs) do
      if Jobs[I].Job.State = jsRunning then Inc(Result);
  finally
    Lock.Leave;
  end;
end;

function AddJob(const Kind: string; Driver: TMCPJobDriver): TMCPJob;
begin
  if RunningJobs >= MAX_RUNNING_JOBS then
  begin
    Driver.Free;
    raise EToolError.CreateTool('conflict', 'Too many operations are running (' +
      IntToStr(MAX_RUNNING_JOBS) + ')', 'Wait for one to finish or cancel it with cancel_job');
  end;
  Result := TMCPJob.Create(Kind);
  Driver.Job := Result;
  Lock.Enter;
  try
    Inc(NextJob);
    Result.Id := 'job-' + IntToStr(NextJob);
    SetLength(Jobs, Length(Jobs) + 1);
    Jobs[High(Jobs)].Job := Result;
    Jobs[High(Jobs)].Driver := Driver;
  finally
    Lock.Leave;
  end;
end;

function FindJob(const Id: string): TMCPJob;
var
  I: Integer;
begin
  Result := nil;
  Lock.Enter;
  try
    for I := 0 to High(Jobs) do
      if Jobs[I].Job.Id = Id then
      begin
        Result := Jobs[I].Job;
        Result.AddRef;
        Break;
      end;
  finally
    Lock.Leave;
  end;
end;

{ The table is changed on the main thread only, so these can walk it and call the drivers. }
procedure PollJobs;
var
  I: Integer;
  J: TMCPJob;
begin
  I := 0;
  while I < Length(Jobs) do
  begin
    J := Jobs[I].Job;
    if J.State = jsRunning then
    try
      Jobs[I].Driver.Poll;
    except
      on E: Exception do J.Fail('engine_error', E.Message);
    end
    else if GetTickCount64 - J.FFinished > JOB_RETENTION_MS then
    begin
      Lock.Enter;
      try RemoveJob(I); finally Lock.Leave; end;
      Continue;
    end;
    Inc(I);
  end;
end;

procedure CancelIndex(I: Integer; const Why: string);
begin
  if Jobs[I].Job.State <> jsRunning then Exit;
  try
    Jobs[I].Driver.Cancel;
  except
    // the job is cancelled whatever the driver managed to do
  end;
  Jobs[I].Job.Fail('cancelled', Why);
end;

procedure CancelJob(const Id: string; const Why: string);
var
  I: Integer;
begin
  for I := 0 to High(Jobs) do
    if Jobs[I].Job.Id = Id then
    begin
      CancelIndex(I, Why);
      Exit;
    end;
end;

procedure CancelAllJobs(const Why: string);
var
  I: Integer;
begin
  for I := 0 to High(Jobs) do CancelIndex(I, Why);
end;

type
  TCancelCall = class
    Id, Why: string;
    procedure Run;
  end;

procedure TCancelCall.Run;
begin
  CancelJob(Id, Why);
end;

function WaitForJob(Ctx: TMCPCallContext; Job: TMCPJob; WaitMs: Integer): TJSONObject;
var
  T0: QWord;
  Call: TCancelCall;
begin
  T0 := GetTickCount64;
  while not Job.Wait(50) do
  begin
    if DispatchStopping then
      raise EToolError.CreateTool('cancelled', 'The server is stopping');
    if Ctx.Cancelled then
    begin
      Call := TCancelCall.Create;
      try
        Call.Id := Job.Id;
        Call.Why := 'the client cancelled the request';
        // the request is over either way: do not let the cancellation itself block
        try RunOnMain(@Call.Run, 5000); except end;
      finally
        Call.Free;
      end;
      raise EToolError.CreateTool('cancelled', 'The client cancelled the request');
    end;
    if GetTickCount64 - T0 >= QWord(WaitMs) then Break;
    Ctx.Progress(Job.Progress * 100, 100, Job.ProgressMessage);
  end;
  Result := Job.ToJson;
end;

initialization
  Lock := TCriticalSection.Create;
  Queue := TFPList.Create;
  Dispatcher := TDispatcher.Create;

finalization
  while Length(Jobs) > 0 do RemoveJob(High(Jobs));
  while Queue.Count > 0 do
  begin
    TDispatchItem(Queue[0]).Release;
    Queue.Delete(0);
  end;
  FreeAndNil(Dispatcher);
  FreeAndNil(Queue);
  FreeAndNil(Lock);

end.
