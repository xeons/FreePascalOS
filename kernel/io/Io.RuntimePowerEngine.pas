{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  Runtime power's state machine (migration phase 4a;
  docs/architecture/driver-framework-runtime-power.md), the part of
  Linux's drivers/base/power/runtime.c that decides: each device's use
  count, status, active children, idle delay and pending request, and
  the idle, suspend and resume steps over them (rpm_idle, rpm_suspend,
  rpm_resume, pm_runtime_work, pm_suspend_timer_fn), with the parent
  and supplier rules.

  Plain Pascal, no kernel unit: the kernel side (Io.RuntimePower) gives
  an environment (the time, its lock, the driver's and bus's routines,
  the work queue) and the host test (tools/RuntimePowerTest) gives a
  simulated one. Every routine here is called with the environment's
  lock held; the ones that run a device's routine let go of it around
  the call (Unlock, Lock), as Linux's __rpm_callback lets go of
  dev->power.lock.

  Where this differs from Linux:
  - one thread (the kernel's runtime power thread) carries every
    synchronous step out, so a step never waits for another one running
    on the same device: a resume asked while a suspend runs (only the
    device's own routines can ask it then) is deferred
    (deferred_resume), a second suspend or resume answers "in
    progress", as Linux's RPM_NOWAIT does, which is how pm_runtime_work
    calls them too. Threads that must wait for a resume wait outside,
    on the kernel side;
  - the timer is a time in the record (TimerExpires), which the kernel
    side's thread waits for, rather than an hrtimer per device; its
    slack is the thread's;
  - irq_safe devices and memalloc_noio do not exist;
  - the resume latency constraint is a number in the record
    (ResumeLatencyMicroseconds, Io.RuntimePower's resume latency
    requests set it); 0
    forbids a suspend as __dev_pm_qos_resume_latency(dev) == 0 does;
  - device links count once per link (SupplierHeld), where Linux's
    rpm_active may count more; a consumer never holds a link twice
    here, since it resumes once per suspend.
}
unit Io.RuntimePowerEngine;

{$mode objfpc}

interface

const
  { The deepest links a record follows to its suppliers (a node's
    links, Io.DeviceNodes). }
  RuntimePowerMaximumSuppliers = 16;
  { pm_runtime_init: no delay, an autosuspend "used" only once a delay
    is set; Linux's own default delay is 0 too. }
  RuntimePowerNoDelay = 0;

  { Steps' flags, Linux's RPM_*. }
  RuntimePowerAsync = $01;
  RuntimePowerNoWait = $02;
  RuntimePowerGetPut = $04;
  RuntimePowerAuto = $08;

type
  TRuntimePowerStatus = (
    RuntimePowerActive,
    RuntimePowerResuming,
    RuntimePowerSuspended,
    RuntimePowerSuspending);

  { What a device's (driver's then bus's) routine answers. }
  TRuntimePowerAnswer = (
    RuntimePowerDone,
    { Not now (Linux's -EBUSY, -EAGAIN): tried again when the idle
      delay passes once more. }
    RuntimePowerBusy,
    { The device could not: the record keeps the error (runtime_error)
      and no step is taken again until it is cleared. }
    RuntimePowerFailed);

  TRuntimePowerRequest = (
    RuntimePowerNoRequest,
    RuntimePowerIdleRequest,
    RuntimePowerSuspendRequest,
    RuntimePowerAutosuspendRequest,
    RuntimePowerResumeRequest);

  { rpm_check_suspend_allowed's answers, by name. }
  TRuntimePowerCheck = (
    RuntimePowerCheckAllowed,
    RuntimePowerCheckAlreadySuspended,
    RuntimePowerCheckError,
    RuntimePowerCheckDisabled,
    RuntimePowerCheckInUse,
    RuntimePowerCheckChildrenActive,
    RuntimePowerCheckResumePending,
    RuntimePowerCheckLatency);

  { What a step tells the environment (logs, events, the bus's
    reference to the device's state). }
  TRuntimePowerNote = (
    RuntimePowerNoteSuspended,
    RuntimePowerNoteResumed,
    RuntimePowerNoteSuspendFailed,
    RuntimePowerNoteResumeFailed,
    RuntimePowerNoteUnderflow);

  PRuntimePowerRecord = ^TRuntimePowerRecord;

  TRuntimePowerRecord = record
    { The parent's record (nil at the root) and the environment's own
      (the device node). }
    Parent: PRuntimePowerRecord;
    Context: Pointer;
    Status: TRuntimePowerStatus;
    { pm_runtime_init's disable_depth 1: a device takes part once it is
      enabled. }
    DisableDepth: LongInt;
    UsageCount: LongInt;
    ActiveChildren: LongInt;
    IgnoreChildren: Boolean;
    { runtime_auto (power/control "auto"): False is "on". }
    Allowed: Boolean;
    NoCallbacks: Boolean;
    { runtime_error: set by a failed step, cleared by SetStatus. }
    Failed: Boolean;
    UseDelay: Boolean;
    { Milliseconds; negative: never suspended (use_autosuspend with a
      negative delay). }
    DelayMilliseconds: LongInt;
    LastBusy: QWord;
    { When the delay ends (environment milliseconds), 0 when no timer
      runs, and whether that timer's suspend is an autosuspend. }
    TimerExpires: QWord;
    TimerAutosuspends: Boolean;
    Request: TRuntimePowerRequest;
    RequestPending: Boolean;
    DeferredResume: Boolean;
    IdleNotification: Boolean;
    { The tightest resume latency asked for (microseconds), negative for
      none. }
    ResumeLatencyMicroseconds: LongInt;
    { Which of the device's suppliers it holds (bit per link). }
    SupplierHeld: LongWord;
    { Counted for Device Manager and the tests. }
    SuspendCount: LongWord;
    ResumeCount: LongWord;
    FailureCount: LongWord;
    StatusSince: QWord;
    SuspendedMilliseconds: QWord;
  end;

  { The settings a bus gives a device before its driver starts, which
    the device gets back after the driver's removal (a driver's own
    changes go with it; Linux's drivers undo theirs in remove, and
    pm_runtime_reinit). }
  TRuntimePowerBaseline = record
    Taken: Boolean;
    Allowed: Boolean;
    UseDelay: Boolean;
    IgnoreChildren: Boolean;
    NoCallbacks: Boolean;
    DelayMilliseconds: LongInt;
    UsageCount: LongInt;
    DisableDepth: LongInt;
  end;

  TRuntimePowerEnvironment = record
    Context: Pointer;
    { Milliseconds, never going back. }
    Now: function(Context: Pointer): QWord;
    Lock: procedure(Context: Pointer);
    Unlock: procedure(Context: Pointer);
    { The driver's idle routine: False keeps the device up. }
    RunIdle: function(Context: Pointer; Rec: PRuntimePowerRecord): Boolean;
    RunSuspend: function(Context: Pointer; Rec: PRuntimePowerRecord): TRuntimePowerAnswer;
    RunResume: function(Context: Pointer; Rec: PRuntimePowerRecord): TRuntimePowerAnswer;
    { Rec^.Request is set and RequestPending was False: the thread is to
      take it (pm_wq). }
    QueueRequest: procedure(Context: Pointer; Rec: PRuntimePowerRecord);
    { The timer's time changed: the thread is to look again. }
    TimerChanged: procedure(Context: Pointer; Rec: PRuntimePowerRecord);
    SupplierCount: function(Context: Pointer; Rec: PRuntimePowerRecord): LongInt;
    SupplierAt: function(Context: Pointer; Rec: PRuntimePowerRecord; Index: LongInt): PRuntimePowerRecord;
    Note: procedure(Context: Pointer; Rec: PRuntimePowerRecord; What: TRuntimePowerNote);
  end;
  PRuntimePowerEnvironment = ^TRuntimePowerEnvironment;

{ pm_runtime_init. }
procedure InitializeRuntimePowerRecord(out Rec: TRuntimePowerRecord; Parent: PRuntimePowerRecord; Context: Pointer);

{ rpm_check_suspend_allowed. }
function CheckRuntimeSuspend(constref Rec: TRuntimePowerRecord): TRuntimePowerCheck;
{ pm_runtime_autosuspend_expiration: 0 when the delay has passed, is
  negative or not used. }
function RuntimePowerExpiration(Env: PRuntimePowerEnvironment; constref Rec: TRuntimePowerRecord): QWord;

{ The steps (rpm_idle, rpm_suspend, rpm_resume): negative an error, 0
  done or queued, 1 nothing to do (already in that state). }
function RuntimeIdle(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
function RuntimeSuspend(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
function RuntimeResume(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;

{ The entry points (__pm_runtime_idle, __pm_runtime_suspend,
  __pm_runtime_resume): RuntimePowerGetPut changes the use count. }
function RuntimeIdleEntry(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
function RuntimeSuspendEntry(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
function RuntimeResumeEntry(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;

{ pm_runtime_work: the thread takes Rec's pending request. }
procedure RunRuntimePowerRequest(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
{ pm_suspend_timer_fn: the thread found Rec's timer due. }
procedure RuntimePowerTimerDue(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);

{ __pm_runtime_set_status (active or suspended; the parent's count of
  active children follows, and the suppliers' holds). False if it may
  not change now (enabled, or a parent that is not active). }
function SetRuntimePowerStatus(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord;
  Status: TRuntimePowerStatus): Boolean;
{ pm_runtime_enable, __pm_runtime_disable (a resume pending is carried
  out first when CheckResume, as Linux's). }
procedure EnableRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
procedure DisableRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; CheckResume: Boolean);
{ pm_runtime_allow and pm_runtime_forbid (power/control). }
procedure AllowRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
procedure ForbidRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
{ pm_runtime_set_autosuspend_delay and __pm_runtime_use_autosuspend. }
procedure SetRuntimePowerDelay(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Milliseconds: LongInt);
procedure UseRuntimePowerDelay(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Use: Boolean);
{ pm_runtime_get_noresume, pm_runtime_put_noidle. }
procedure TakeRuntimePowerNoResume(Rec: PRuntimePowerRecord);
procedure DropRuntimePowerNoIdle(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
{ pm_runtime_get_if_active (IgnoreUsage) and pm_runtime_get_if_in_use:
  -1 disabled, 1 taken, 0 not. }
function TakeRuntimePowerIfActive(Rec: PRuntimePowerRecord; IgnoreUsage: Boolean): LongInt;
{ pm_runtime_mark_last_busy. }
procedure MarkRuntimePowerBusy(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
{ The supplier holds a consumer takes on resume and drops after a
  suspend (rpm_get_suppliers, __rpm_put_suppliers). }
function HoldRuntimePowerSuppliers(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord): Boolean;
procedure ReleaseRuntimePowerSuppliers(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; TryToSuspend: Boolean);

function RuntimePowerStatusName(Status: TRuntimePowerStatus): PChar;
function RuntimePowerCheckName(Check: TRuntimePowerCheck): PChar;

implementation

uses
  Runtime.Memory;

{ Linux's error numbers, as the steps return them. }
const
  ErrorInvalid = -22;      { -EINVAL }
  ErrorAccess = -13;       { -EACCES }
  ErrorAgain = -11;        { -EAGAIN }
  ErrorBusy = -16;         { -EBUSY }
  ErrorPermission = -1;    { -EPERM }
  ErrorInProgress = -115;  { -EINPROGRESS }
  ErrorIo = -5;            { -EIO: a device's routine failed }

function RuntimePowerStatusName(Status: TRuntimePowerStatus): PChar;
begin
  case Status of
    RuntimePowerActive: Result := 'active';
    RuntimePowerResuming: Result := 'resuming';
    RuntimePowerSuspended: Result := 'suspended';
  else
    Result := 'suspending';
  end;
end;

function RuntimePowerCheckName(Check: TRuntimePowerCheck): PChar;
begin
  case Check of
    RuntimePowerCheckAllowed: Result := 'may suspend';
    RuntimePowerCheckAlreadySuspended: Result := 'suspended';
    RuntimePowerCheckError: Result := 'failed';
    RuntimePowerCheckDisabled: Result := 'runtime power off';
    RuntimePowerCheckInUse: Result := 'in use';
    RuntimePowerCheckChildrenActive: Result := 'children active';
    RuntimePowerCheckResumePending: Result := 'resume pending';
  else
    Result := 'a latency constraint';
  end;
end;

procedure InitializeRuntimePowerRecord(out Rec: TRuntimePowerRecord; Parent: PRuntimePowerRecord; Context: Pointer);
begin
  ZeroMemory(@Rec, SizeOf(Rec));
  Rec.Parent := Parent;
  Rec.Context := Context;
  Rec.Status := RuntimePowerSuspended;
  Rec.DisableDepth := 1;
  Rec.Allowed := True;
  Rec.DelayMilliseconds := RuntimePowerNoDelay;
  Rec.ResumeLatencyMicroseconds := -1;
  Rec.Request := RuntimePowerNoRequest;
end;

procedure UpdateStatus(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Status: TRuntimePowerStatus);
var
  Now: QWord;
begin
  Now := Env^.Now(Env^.Context);
  if (Rec^.Status = RuntimePowerSuspended) and (Rec^.StatusSince <> 0) and (Now >= Rec^.StatusSince) then
    Inc(Rec^.SuspendedMilliseconds, Now - Rec^.StatusSince);
  Rec^.Status := Status;
  Rec^.StatusSince := Now;
  if Rec^.StatusSince = 0 then
    Rec^.StatusSince := 1;
end;

function CheckRuntimeSuspend(constref Rec: TRuntimePowerRecord): TRuntimePowerCheck;
begin
  if Rec.Failed then
    Result := RuntimePowerCheckError
  else if Rec.DisableDepth > 0 then
    Result := RuntimePowerCheckDisabled
  else if Rec.UsageCount <> 0 then
    Result := RuntimePowerCheckInUse
  else if not Rec.IgnoreChildren and (Rec.ActiveChildren <> 0) then
    Result := RuntimePowerCheckChildrenActive
  { Pending resume requests take precedence over suspends. }
  else if (Rec.DeferredResume and (Rec.Status = RuntimePowerSuspending)) or
          (Rec.RequestPending and (Rec.Request = RuntimePowerResumeRequest)) then
    Result := RuntimePowerCheckResumePending
  else if Rec.ResumeLatencyMicroseconds = 0 then
    Result := RuntimePowerCheckLatency
  else if Rec.Status = RuntimePowerSuspended then
    Result := RuntimePowerCheckAlreadySuspended
  else
    Result := RuntimePowerCheckAllowed;
end;

function CheckAsNumber(Check: TRuntimePowerCheck): LongInt;
begin
  case Check of
    RuntimePowerCheckAllowed: Result := 0;
    RuntimePowerCheckAlreadySuspended: Result := 1;
    RuntimePowerCheckError: Result := ErrorInvalid;
    RuntimePowerCheckDisabled: Result := ErrorAccess;
    RuntimePowerCheckInUse: Result := ErrorAgain;
    RuntimePowerCheckChildrenActive: Result := ErrorBusy;
    RuntimePowerCheckResumePending: Result := ErrorAgain;
  else
    Result := ErrorPermission;
  end;
end;

function RuntimePowerExpiration(Env: PRuntimePowerEnvironment; constref Rec: TRuntimePowerRecord): QWord;
begin
  Result := 0;
  if not Rec.UseDelay or (Rec.DelayMilliseconds < 0) then
    Exit;
  Result := Rec.LastBusy + QWord(Rec.DelayMilliseconds);
  if Result <= Env^.Now(Env^.Context) then
    Result := 0
  else if Result = 0 then
    Result := 1;
end;

procedure DeactivateTimer(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
begin
  if Rec^.TimerExpires > 0 then
  begin
    Rec^.TimerExpires := 0;
    Env^.TimerChanged(Env^.Context, Rec);
  end;
end;

{ pm_runtime_cancel_pending. }
procedure CancelPending(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
begin
  DeactivateTimer(Env, Rec);
  Rec^.Request := RuntimePowerNoRequest;
end;

procedure Queue(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Request: TRuntimePowerRequest);
begin
  Rec^.Request := Request;
  if not Rec^.RequestPending then
  begin
    Rec^.RequestPending := True;
    Env^.QueueRequest(Env^.Context, Rec);
  end;
end;

procedure MarkRuntimePowerBusy(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
begin
  Rec^.LastBusy := Env^.Now(Env^.Context);
end;

{ --- Suppliers --------------------------------------------------------------- }

function HoldRuntimePowerSuppliers(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord): Boolean;
var
  Index: LongInt;
  Count: LongInt;
  Supplier: PRuntimePowerRecord;
  Answer: LongInt;
begin
  Result := True;
  Count := Env^.SupplierCount(Env^.Context, Rec);
  if Count > RuntimePowerMaximumSuppliers then
    Count := RuntimePowerMaximumSuppliers;
  for Index := 0 to Count - 1 do
  begin
    if (Rec^.SupplierHeld and (LongWord(1) shl Index)) <> 0 then
      Continue;
    Supplier := Env^.SupplierAt(Env^.Context, Rec, Index);
    if Supplier = nil then
      Continue;
    { pm_runtime_get_sync(link->supplier). }
    Answer := RuntimeResumeEntry(Env, Supplier, RuntimePowerGetPut);
    { Suppliers with runtime power off are left out. }
    if (Answer < 0) and (Answer <> ErrorAccess) then
    begin
      DropRuntimePowerNoIdle(Env, Supplier);
      Exit(False);
    end;
    Rec^.SupplierHeld := Rec^.SupplierHeld or (LongWord(1) shl Index);
  end;
end;

procedure ReleaseRuntimePowerSuppliers(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; TryToSuspend: Boolean);
var
  Index: LongInt;
  Supplier: PRuntimePowerRecord;
begin
  for Index := 0 to RuntimePowerMaximumSuppliers - 1 do
  begin
    if (Rec^.SupplierHeld and (LongWord(1) shl Index)) = 0 then
      Continue;
    Rec^.SupplierHeld := Rec^.SupplierHeld and not (LongWord(1) shl Index);
    Supplier := Env^.SupplierAt(Env^.Context, Rec, Index);
    if Supplier = nil then
      Continue;
    if Supplier^.UsageCount > 0 then
      Dec(Supplier^.UsageCount);
    if TryToSuspend then
      RuntimeIdle(Env, Supplier, RuntimePowerAsync);
  end;
end;

{ SetRuntimePowerStatus's holds: counted now, a suspended supplier's
  resume asked of the thread. }
procedure HoldSuppliersNoResume(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
var
  Index: LongInt;
  Count: LongInt;
  Supplier: PRuntimePowerRecord;
begin
  Count := Env^.SupplierCount(Env^.Context, Rec);
  if Count > RuntimePowerMaximumSuppliers then
    Count := RuntimePowerMaximumSuppliers;
  for Index := 0 to Count - 1 do
  begin
    if (Rec^.SupplierHeld and (LongWord(1) shl Index)) <> 0 then
      Continue;
    Supplier := Env^.SupplierAt(Env^.Context, Rec, Index);
    if Supplier = nil then
      Continue;
    Inc(Supplier^.UsageCount);
    if Supplier^.Status <> RuntimePowerActive then
      RuntimeResume(Env, Supplier, RuntimePowerAsync);
    Rec^.SupplierHeld := Rec^.SupplierHeld or (LongWord(1) shl Index);
  end;
end;

{ rpm_suspend_suppliers. }
procedure IdleSuppliers(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
var
  Index: LongInt;
  Count: LongInt;
  Supplier: PRuntimePowerRecord;
begin
  Count := Env^.SupplierCount(Env^.Context, Rec);
  if Count > RuntimePowerMaximumSuppliers then
    Count := RuntimePowerMaximumSuppliers;
  for Index := 0 to Count - 1 do
  begin
    Supplier := Env^.SupplierAt(Env^.Context, Rec, Index);
    if Supplier <> nil then
      RuntimeIdle(Env, Supplier, RuntimePowerAsync);
  end;
end;

{ __rpm_callback: the device's routine with the lock let go, suppliers
  held before a resume and let go after a suspend (or a failed
  resume). }
function RunCallback(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Suspending: Boolean): TRuntimePowerAnswer;
begin
  if not Suspending then
    if not HoldRuntimePowerSuppliers(Env, Rec) then
    begin
      ReleaseRuntimePowerSuppliers(Env, Rec, True);
      Exit(RuntimePowerBusy);
    end;
  Env^.Unlock(Env^.Context);
  if Suspending then
    Result := Env^.RunSuspend(Env^.Context, Rec)
  else
    Result := Env^.RunResume(Env^.Context, Rec);
  Env^.Lock(Env^.Context);
  if (Suspending and (Result = RuntimePowerDone)) or (not Suspending and (Result <> RuntimePowerDone)) then
    ReleaseRuntimePowerSuppliers(Env, Rec, False);
end;

{ --- Idle --------------------------------------------------------------------- }

function RuntimeIdle(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
var
  MaySuspend: Boolean;
begin
  Result := CheckAsNumber(CheckRuntimeSuspend(Rec^));
  if Result < 0 then
    { Conditions are wrong. }
  else if ((Flags and RuntimePowerGetPut) <> 0) and (Result = 1) then
    { A put is allowed while suspended. }
  else if Rec^.Status <> RuntimePowerActive then
    Result := ErrorAgain
  { Any pending request other than an idle notification takes
    precedence (the timer may be running). }
  else if Rec^.RequestPending and (Rec^.Request > RuntimePowerIdleRequest) then
    Result := ErrorAgain
  else if Rec^.IdleNotification then
    Result := ErrorInProgress;
  if Result <> 0 then
  begin
    if Result > 0 then
      Exit(Result);
    Exit;
  end;

  { Pending requests are cancelled. }
  Rec^.Request := RuntimePowerNoRequest;
  if not Rec^.NoCallbacks then
  begin
    if (Flags and RuntimePowerAsync) <> 0 then
    begin
      Queue(Env, Rec, RuntimePowerIdleRequest);
      Exit(0);
    end;
    Rec^.IdleNotification := True;
    Env^.Unlock(Env^.Context);
    MaySuspend := Env^.RunIdle(Env^.Context, Rec);
    Env^.Lock(Env^.Context);
    Rec^.IdleNotification := False;
    if not MaySuspend then
      Exit(ErrorBusy);
  end;
  Result := RuntimeSuspend(Env, Rec, Flags or RuntimePowerAuto);
end;

{ --- Suspend ------------------------------------------------------------------ }

function RuntimeSuspend(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
var
  Expires: QWord;
  Parent: PRuntimePowerRecord;
  Answer: TRuntimePowerAnswer;
begin
  repeat
    Result := CheckAsNumber(CheckRuntimeSuspend(Rec^));
    if Result < 0 then
      Exit;
    { Synchronous suspends are not allowed while resuming. }
    if (Rec^.Status = RuntimePowerResuming) and ((Flags and RuntimePowerAsync) = 0) then
      Exit(ErrorAgain);
    if Result <> 0 then
      Exit;

    { The idle delay has not passed yet: the timer is set again. }
    if ((Flags and RuntimePowerAuto) <> 0) and (Rec^.Status <> RuntimePowerSuspending) then
    begin
      Expires := RuntimePowerExpiration(Env, Rec^);
      if Expires <> 0 then
      begin
        Rec^.Request := RuntimePowerNoRequest;
        if not ((Rec^.TimerExpires <> 0) and (Rec^.TimerExpires <= Expires)) then
        begin
          Rec^.TimerExpires := Expires;
          Env^.TimerChanged(Env^.Context, Rec);
        end;
        Rec^.TimerAutosuspends := True;
        Exit(0);
      end;
    end;

    CancelPending(Env, Rec);

    if Rec^.Status = RuntimePowerSuspending then
      { Another suspend runs (this device's routine asked for one). }
      Exit(ErrorInProgress);

    if not Rec^.NoCallbacks then
    begin
      if (Flags and RuntimePowerAsync) <> 0 then
      begin
        if (Flags and RuntimePowerAuto) <> 0 then
          Queue(Env, Rec, RuntimePowerAutosuspendRequest)
        else
          Queue(Env, Rec, RuntimePowerSuspendRequest);
        Exit(0);
      end;

      UpdateStatus(Env, Rec, RuntimePowerSuspending);
      Answer := RunCallback(Env, Rec, True);
      if Answer <> RuntimePowerDone then
      begin
        { fail: }
        UpdateStatus(Env, Rec, RuntimePowerActive);
        Rec^.DeferredResume := False;
        if Answer = RuntimePowerFailed then
        begin
          Rec^.Failed := True;
          Inc(Rec^.FailureCount);
          Env^.Note(Env^.Context, Rec, RuntimePowerNoteSuspendFailed);
        end;
        { A transient failure of an autosuspend whose delay was renewed
          meanwhile is tried again. }
        if not Rec^.Failed and ((Flags and RuntimePowerAuto) <> 0) and
           (RuntimePowerExpiration(Env, Rec^) <> 0) then
          Continue;
        CancelPending(Env, Rec);
        if Answer = RuntimePowerFailed then
          Exit(ErrorIo);
        Exit(ErrorBusy);
      end;
    end;

    { no_callback: }
    UpdateStatus(Env, Rec, RuntimePowerSuspended);
    Inc(Rec^.SuspendCount);
    DeactivateTimer(Env, Rec);
    Parent := Rec^.Parent;
    if (Parent <> nil) and (Parent^.ActiveChildren > 0) then
      Dec(Parent^.ActiveChildren);
    Env^.Note(Env^.Context, Rec, RuntimePowerNoteSuspended);

    if Rec^.DeferredResume then
    begin
      Rec^.DeferredResume := False;
      RuntimeResume(Env, Rec, 0);
      Exit(ErrorAgain);
    end;

    { Maybe the parent can suspend now. }
    if (Parent <> nil) and not Parent^.IgnoreChildren then
      RuntimeIdle(Env, Parent, RuntimePowerAsync);
    { Maybe the suppliers can. }
    IdleSuppliers(Env, Rec);
    Exit(0);
  until False;
end;

{ --- Resume ------------------------------------------------------------------- }

function RuntimeResume(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
var
  Parent: PRuntimePowerRecord;
  Answer: TRuntimePowerAnswer;
begin
  Parent := nil;
  Result := 0;
  repeat
    if Rec^.Failed then
      Result := ErrorInvalid
    else if Rec^.DisableDepth > 0 then
    begin
      if Rec^.Status = RuntimePowerActive then
        Result := 1
      else
        Result := ErrorAccess;
    end;
    if Result <> 0 then
      Break;

    { Other requests are cancelled; a running autosuspend timer is left
      to run rather than cancelled only to start it again soon. }
    Rec^.Request := RuntimePowerNoRequest;
    if not Rec^.TimerAutosuspends then
      DeactivateTimer(Env, Rec);

    if Rec^.Status = RuntimePowerActive then
    begin
      { Asked to resume: it is needed, so it counts as busy. }
      MarkRuntimePowerBusy(Env, Rec);
      Result := 1;
      Break;
    end;

    if (Rec^.Status = RuntimePowerResuming) or (Rec^.Status = RuntimePowerSuspending) then
    begin
      { One thread runs the steps: whatever runs now is this device's
        own routine asking, so the resume is deferred or in progress,
        as with RPM_NOWAIT. }
      if Rec^.Status = RuntimePowerSuspending then
      begin
        Rec^.DeferredResume := True;
        if (Flags and RuntimePowerNoWait) <> 0 then
          Result := ErrorInProgress;
      end
      else
        Result := ErrorInProgress;
      Break;
    end;

    { The parent need not be woken for a device without routines of its
      own when it is up or does not care. }
    if Rec^.NoCallbacks and (Parent = nil) and (Rec^.Parent <> nil) then
      if (Rec^.Parent^.DisableDepth > 0) or Rec^.Parent^.IgnoreChildren or
         (Rec^.Parent^.Status = RuntimePowerActive) then
      begin
        Inc(Rec^.Parent^.ActiveChildren);
        Result := 1;
        UpdateStatus(Env, Rec, RuntimePowerActive);
        Inc(Rec^.ResumeCount);
        MarkRuntimePowerBusy(Env, Rec);
        Env^.Note(Env^.Context, Rec, RuntimePowerNoteResumed);
        RuntimeIdle(Env, Rec, RuntimePowerAsync);
        Break;
      end;

    if (Flags and RuntimePowerAsync) <> 0 then
    begin
      Queue(Env, Rec, RuntimePowerResumeRequest);
      Result := 0;
      Break;
    end;

    if (Parent = nil) and (Rec^.Parent <> nil) then
    begin
      { The parent's count goes up and it is resumed first, unless its
        runtime power is off or it ignores its children. }
      Parent := Rec^.Parent;
      TakeRuntimePowerNoResume(Parent);
      if (Parent^.DisableDepth = 0) and not Parent^.IgnoreChildren then
      begin
        RuntimeResume(Env, Parent, 0);
        if Parent^.Status <> RuntimePowerActive then
          Result := ErrorBusy;
      end;
      if Result <> 0 then
        Break;
      Continue;
    end;

    if Rec^.NoCallbacks then
    begin
      UpdateStatus(Env, Rec, RuntimePowerActive);
      Inc(Rec^.ResumeCount);
      MarkRuntimePowerBusy(Env, Rec);
      if Parent <> nil then
        Inc(Parent^.ActiveChildren);
      Env^.Note(Env^.Context, Rec, RuntimePowerNoteResumed);
      RuntimeIdle(Env, Rec, RuntimePowerAsync);
      Break;
    end;

    UpdateStatus(Env, Rec, RuntimePowerResuming);
    Answer := RunCallback(Env, Rec, False);
    if Answer <> RuntimePowerDone then
    begin
      UpdateStatus(Env, Rec, RuntimePowerSuspended);
      CancelPending(Env, Rec);
      if Answer = RuntimePowerFailed then
      begin
        Rec^.Failed := True;
        Inc(Rec^.FailureCount);
        Env^.Note(Env^.Context, Rec, RuntimePowerNoteResumeFailed);
        Result := ErrorIo;
      end
      else
        Result := ErrorBusy;
    end
    else
    begin
      UpdateStatus(Env, Rec, RuntimePowerActive);
      Inc(Rec^.ResumeCount);
      MarkRuntimePowerBusy(Env, Rec);
      if Parent <> nil then
        Inc(Parent^.ActiveChildren);
      Env^.Note(Env^.Context, Rec, RuntimePowerNoteResumed);
    end;
    if Result >= 0 then
      RuntimeIdle(Env, Rec, RuntimePowerAsync);
    Break;
  until False;

  { out: the parent's extra count is given back (pm_runtime_put). }
  if Parent <> nil then
    RuntimeIdleEntry(Env, Parent, RuntimePowerGetPut or RuntimePowerAsync);
end;

{ --- Entry points ------------------------------------------------------------- }

{ rpm_drop_usage_count: the count after, or -1 for an underflow (put
  back and noted). }
function DropUsage(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord): LongInt;
begin
  Dec(Rec^.UsageCount);
  Result := Rec^.UsageCount;
  if Result >= 0 then
    Exit;
  Inc(Rec^.UsageCount);
  Env^.Note(Env^.Context, Rec, RuntimePowerNoteUnderflow);
  Result := -1;
end;

function RuntimeIdleEntry(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
var
  Count: LongInt;
begin
  if (Flags and RuntimePowerGetPut) <> 0 then
  begin
    Count := DropUsage(Env, Rec);
    if Count < 0 then
      Exit(ErrorInvalid);
    if Count > 0 then
      Exit(0);
  end;
  Result := RuntimeIdle(Env, Rec, Flags);
end;

function RuntimeSuspendEntry(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
var
  Count: LongInt;
begin
  if (Flags and RuntimePowerGetPut) <> 0 then
  begin
    Count := DropUsage(Env, Rec);
    if Count < 0 then
      Exit(ErrorInvalid);
    if Count > 0 then
      Exit(0);
  end;
  Result := RuntimeSuspend(Env, Rec, Flags);
end;

function RuntimeResumeEntry(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Flags: LongWord): LongInt;
begin
  if (Flags and RuntimePowerGetPut) <> 0 then
    Inc(Rec^.UsageCount);
  Result := RuntimeResume(Env, Rec, Flags);
end;

procedure RunRuntimePowerRequest(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
var
  Request: TRuntimePowerRequest;
begin
  if not Rec^.RequestPending then
    Exit;
  Request := Rec^.Request;
  Rec^.Request := RuntimePowerNoRequest;
  Rec^.RequestPending := False;
  case Request of
    RuntimePowerIdleRequest: RuntimeIdle(Env, Rec, RuntimePowerNoWait);
    RuntimePowerSuspendRequest: RuntimeSuspend(Env, Rec, RuntimePowerNoWait);
    RuntimePowerAutosuspendRequest: RuntimeSuspend(Env, Rec, RuntimePowerNoWait or RuntimePowerAuto);
    RuntimePowerResumeRequest: RuntimeResume(Env, Rec, RuntimePowerNoWait);
  else
  end;
end;

procedure RuntimePowerTimerDue(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
var
  Expires: QWord;
begin
  Expires := Rec^.TimerExpires;
  { Called too early: nothing. }
  if (Expires > 0) and (Expires <= Env^.Now(Env^.Context)) then
  begin
    Rec^.TimerExpires := 0;
    if Rec^.TimerAutosuspends then
      RuntimeSuspend(Env, Rec, RuntimePowerAsync or RuntimePowerAuto)
    else
      RuntimeSuspend(Env, Rec, RuntimePowerAsync);
  end;
end;

{ --- Settings ----------------------------------------------------------------- }

function SetRuntimePowerStatus(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord;
  Status: TRuntimePowerStatus): Boolean;
var
  Parent: PRuntimePowerRecord;
begin
  Result := False;
  if (Status <> RuntimePowerActive) and (Status <> RuntimePowerSuspended) then
    Exit;
  { Only while runtime power is off (Linux refuses an enabled device's). }
  if Rec^.DisableDepth = 0 then
    Exit;
  if Rec^.Status = Status then
  begin
    Rec^.Failed := False;
    Exit(True);
  end;
  Parent := Rec^.Parent;
  if Status = RuntimePowerSuspended then
  begin
    if Parent <> nil then
    begin
      if Parent^.ActiveChildren > 0 then
        Dec(Parent^.ActiveChildren);
      if not Parent^.IgnoreChildren then
        RuntimeIdle(Env, Parent, RuntimePowerAsync);
    end;
    ReleaseRuntimePowerSuppliers(Env, Rec, True);
  end
  else
  begin
    { It is wrong to resume a device whose parent is not active, unless
      the parent's runtime power is off or it ignores its children. }
    if Parent <> nil then
    begin
      if (Parent^.DisableDepth = 0) and not Parent^.IgnoreChildren and
         (Parent^.Status <> RuntimePowerActive) then
        Exit;
      Inc(Parent^.ActiveChildren);
    end;
    { The suppliers are held as a resume would (a suspended one is
      resumed by the thread: this may not be it). }
    HoldSuppliersNoResume(Env, Rec);
  end;
  UpdateStatus(Env, Rec, Status);
  Rec^.Failed := False;
  Result := True;
end;

procedure EnableRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
begin
  { Unbalanced: nothing. }
  if Rec^.DisableDepth = 0 then
    Exit;
  Dec(Rec^.DisableDepth);
end;

procedure DisableRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; CheckResume: Boolean);
begin
  if Rec^.DisableDepth > 0 then
  begin
    Inc(Rec^.DisableDepth);
    Exit;
  end;
  { A resume pending means work for the device: it is carried out. }
  if CheckResume and Rec^.RequestPending and (Rec^.Request = RuntimePowerResumeRequest) then
  begin
    TakeRuntimePowerNoResume(Rec);
    RuntimeResume(Env, Rec, 0);
    DropRuntimePowerNoIdle(Env, Rec);
  end;
  Inc(Rec^.DisableDepth);
  { __pm_runtime_barrier: what is pending is dropped (one thread runs
    the steps, so none runs now). }
  CancelPending(Env, Rec);
  Rec^.RequestPending := False;
end;

procedure AllowRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
begin
  if Rec^.Allowed then
    Exit;
  Rec^.Allowed := True;
  if DropUsage(Env, Rec) = 0 then
    RuntimeIdle(Env, Rec, RuntimePowerAuto or RuntimePowerAsync);
end;

procedure ForbidRuntimePowerRecord(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
begin
  if not Rec^.Allowed then
    Exit;
  Rec^.Allowed := False;
  Inc(Rec^.UsageCount);
  { Woken now: the thread does it (one thread runs the steps). }
  RuntimeResume(Env, Rec, RuntimePowerAsync);
end;

{ update_autosuspend. }
procedure UpdateDelay(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; OldDelay: LongInt; OldUse: Boolean);
begin
  if Rec^.UseDelay and (Rec^.DelayMilliseconds < 0) then
  begin
    { Prevented now; if it was allowed before, a count holds it. }
    if not OldUse or (OldDelay >= 0) then
    begin
      Inc(Rec^.UsageCount);
      RuntimeResume(Env, Rec, RuntimePowerAsync);
    end;
  end
  else
  begin
    if OldUse and (OldDelay < 0) then
      Dec(Rec^.UsageCount);
    { Maybe it can suspend now: asked of the thread. }
    RuntimeIdle(Env, Rec, RuntimePowerAuto or RuntimePowerAsync);
  end;
end;

procedure SetRuntimePowerDelay(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Milliseconds: LongInt);
var
  OldDelay: LongInt;
  OldUse: Boolean;
begin
  OldDelay := Rec^.DelayMilliseconds;
  OldUse := Rec^.UseDelay;
  Rec^.DelayMilliseconds := Milliseconds;
  UpdateDelay(Env, Rec, OldDelay, OldUse);
end;

procedure UseRuntimePowerDelay(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord; Use: Boolean);
var
  OldDelay: LongInt;
  OldUse: Boolean;
begin
  OldDelay := Rec^.DelayMilliseconds;
  OldUse := Rec^.UseDelay;
  Rec^.UseDelay := Use;
  UpdateDelay(Env, Rec, OldDelay, OldUse);
end;

procedure TakeRuntimePowerNoResume(Rec: PRuntimePowerRecord);
begin
  Inc(Rec^.UsageCount);
end;

procedure DropRuntimePowerNoIdle(Env: PRuntimePowerEnvironment; Rec: PRuntimePowerRecord);
begin
  if Rec^.UsageCount > 0 then
    Dec(Rec^.UsageCount)
  else
    Env^.Note(Env^.Context, Rec, RuntimePowerNoteUnderflow);
end;

function TakeRuntimePowerIfActive(Rec: PRuntimePowerRecord; IgnoreUsage: Boolean): LongInt;
begin
  if Rec^.DisableDepth > 0 then
    Exit(-1);
  Result := 0;
  if (Rec^.Status = RuntimePowerActive) and
     (IgnoreUsage or (Rec^.UsageCount > 0) or (not Rec^.IgnoreChildren and (Rec^.ActiveChildren > 0))) then
  begin
    Inc(Rec^.UsageCount);
    Result := 1;
  end;
end;

end.
