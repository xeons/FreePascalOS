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
  Fences: one-shot signals that some GPU work is done (docs/Graphics.md,
  "Fences, timelines and sync objects"). Written for this kernel; Linux's
  dma-fence.c (GPL-2.0-only) was not used.

  A fence belongs to a timeline (a context number from
  AllocateFenceContexts) and has a sequence number on it; fences of one
  timeline signal in order. It is reference counted, signals once (with
  an error for work a reset dropped), records when, and runs the
  callbacks attached to it then - at up to dispatch level, so a callback
  may signal a kernel event or queue a deferred call but not sleep. The
  first callback or waiter asks the driver to turn its interrupt on
  (EnableSignaling). Waiting attaches a callback that signals an event
  and sleeps on it, alertably.

  A fence is made by CreateFence (heap) or kept inside another record
  (a job's) with InitializeFence and a Release routine that frees the
  record when the last reference goes.
}
unit Graphics.Fences;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock;

const
  { WaitForFence's deadline for not waiting at all, and for waiting as
    long as it takes. }
  FenceDeadlineNow = QWord(0);
  FenceDeadlineNever = High(QWord);

type
  PGraphicsFence = ^TGraphicsFence;
  PFenceCallback = ^TFenceCallback;
  TFenceCallbackRoutine = procedure(Fence: PGraphicsFence; Callback: PFenceCallback);

  { Kept by whoever attaches it (inside its own record). }
  TFenceCallback = record
    Next: PFenceCallback;
    Routine: TFenceCallbackRoutine;
    Context: Pointer;
    Attached: Boolean;
  end;

  TFenceOperations = record
    { The driver's name for the timeline's kind (for the log). }
    Name: PChar;
    { A waiter came: make sure the fence will signal (turn the
      interrupt on). nil: nothing to do. }
    EnableSignaling: procedure(Fence: PGraphicsFence);
    { The last reference went: free the record holding the fence. nil:
      the fence was made by CreateFence and is freed here. }
    Release: procedure(Fence: PGraphicsFence);
  end;
  PFenceOperations = ^TFenceOperations;

  TGraphicsFence = record
    References: Int64;
    Lock: TSpinLock;
    Context: QWord;
    Sequence: QWord;
    Signaled: Boolean;
    { An Abi error for work that did not complete (ErrorCanceled after a
      reset); 0. }
    Error: LongInt;
    { ClockNanoseconds when it signalled. }
    SignaledAt: QWord;
    Callbacks: PFenceCallback;
    SignalingEnabled: Boolean;
    Operations: PFenceOperations;
    { The driver's. }
    Owner: Pointer;
  end;

{ Count new timelines; returns the first one's context number. }
function AllocateFenceContexts(Count: LongWord): QWord;
{ A fence on the heap with one reference; nil if memory is short. }
function CreateFence(Context, Sequence: QWord; Operations: PFenceOperations): PGraphicsFence;
{ A fence that has signalled already (sync objects signalled from user
  mode, empty dependencies). }
function CreateSignaledFence: PGraphicsFence;
{ A fence inside another record, with one reference. }
procedure InitializeFence(out Fence: TGraphicsFence; Context, Sequence: QWord; Operations: PFenceOperations);
procedure ReferenceFence(Fence: PGraphicsFence);
procedure DereferenceFence(Fence: PGraphicsFence);

{ Signals it (once; later calls do nothing), with Error (0: done well),
  and runs its callbacks. Up to dispatch level. }
procedure SignalFence(Fence: PGraphicsFence; Error: LongInt);
function FenceIsSignaled(Fence: PGraphicsFence): Boolean;
{ Attaches Callback to run when the fence signals; False (not attached)
  if it has already. }
function AddFenceCallback(Fence: PGraphicsFence; Callback: PFenceCallback; Routine: TFenceCallbackRoutine;
  Context: Pointer): Boolean;
{ Takes it off again; False if it ran or was not attached. }
function RemoveFenceCallback(Fence: PGraphicsFence; Callback: PFenceCallback): Boolean;

{ Waits until the fence signals or the time (absolute ClockNanoseconds)
  comes: ErrorNone, ErrorTimedOut, or ErrorInterrupted when an
  alertable wait is cut short. Passive level. }
function WaitForFence(Fence: PGraphicsFence; Deadline: QWord; Alertable: Boolean): LongInt;
{ The same for Count fences: all of them, or any (First: the index of
  one that signalled). }
function WaitForFences(Fences: PPointer; Count: LongWord; WaitAll: Boolean; Deadline: QWord;
  Alertable: Boolean; out First: LongWord): LongInt;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Abi.SystemCalls,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.Clock,
  Memory.KernelHeap;

var
  NextFenceContext: QWord = 1;
  SignaledStubOperations: TFenceOperations;

function AllocateFenceContexts(Count: LongWord): QWord;
begin
  Result := QWord(AtomicFetchAndAdd(Int64(NextFenceContext), Count));
end;

procedure InitializeFence(out Fence: TGraphicsFence; Context, Sequence: QWord; Operations: PFenceOperations);
begin
  ZeroMemory(@Fence, SizeOf(Fence));
  Fence.References := 1;
  InitializeSpinLock(Fence.Lock);
  Fence.Context := Context;
  Fence.Sequence := Sequence;
  Fence.Operations := Operations;
end;

function CreateFence(Context, Sequence: QWord; Operations: PFenceOperations): PGraphicsFence;
begin
  Result := PGraphicsFence(AllocateKernelMemory(SizeOf(TGraphicsFence)));
  if Result <> nil then
    InitializeFence(Result^, Context, Sequence, Operations);
end;

function CreateSignaledFence: PGraphicsFence;
begin
  Result := CreateFence(0, 0, @SignaledStubOperations);
  if Result <> nil then
  begin
    Result^.Signaled := True;
    Result^.SignaledAt := ClockNanoseconds;
  end;
end;

procedure ReferenceFence(Fence: PGraphicsFence);
begin
  if Fence <> nil then
    AtomicIncrement(Fence^.References);
end;

procedure DereferenceFence(Fence: PGraphicsFence);
begin
  if (Fence = nil) or (AtomicDecrement(Fence^.References) <> 0) then
    Exit;
  if (Fence^.Operations <> nil) and Assigned(Fence^.Operations^.Release) then
    Fence^.Operations^.Release(Fence)
  else
    FreeKernelMemory(Fence);
end;

procedure SignalFence(Fence: PGraphicsFence; Error: LongInt);
var
  PreviousLevel: TPriorityLevel;
  Callbacks: PFenceCallback;
  Callback: PFenceCallback;
begin
  { The callbacks may drop the last reference others hold. }
  ReferenceFence(Fence);
  PreviousLevel := AcquireSpinLock(Fence^.Lock);
  if Fence^.Signaled then
  begin
    ReleaseSpinLock(Fence^.Lock, PreviousLevel);
    DereferenceFence(Fence);
    Exit;
  end;
  Fence^.Error := Error;
  Fence^.SignaledAt := ClockNanoseconds;
  Fence^.Signaled := True;
  Callbacks := Fence^.Callbacks;
  Fence^.Callbacks := nil;
  Callback := Callbacks;
  while Callback <> nil do
  begin
    Callback^.Attached := False;
    Callback := Callback^.Next;
  end;
  ReleaseSpinLock(Fence^.Lock, PreviousLevel);
  { Outside the lock: a callback may look at the fence again. }
  while Callbacks <> nil do
  begin
    Callback := Callbacks;
    Callbacks := Callbacks^.Next;
    Callback^.Routine(Fence, Callback);
  end;
  DereferenceFence(Fence);
end;

function FenceIsSignaled(Fence: PGraphicsFence): Boolean;
begin
  Result := (Fence = nil) or Fence^.Signaled;
end;

procedure EnableSignalingOnce(Fence: PGraphicsFence);
var
  PreviousLevel: TPriorityLevel;
  Enable: Boolean;
begin
  PreviousLevel := AcquireSpinLock(Fence^.Lock);
  Enable := not Fence^.SignalingEnabled and not Fence^.Signaled;
  Fence^.SignalingEnabled := True;
  ReleaseSpinLock(Fence^.Lock, PreviousLevel);
  if Enable and (Fence^.Operations <> nil) and Assigned(Fence^.Operations^.EnableSignaling) then
    Fence^.Operations^.EnableSignaling(Fence);
end;

function AddFenceCallback(Fence: PGraphicsFence; Callback: PFenceCallback; Routine: TFenceCallbackRoutine;
  Context: Pointer): Boolean;
var
  PreviousLevel: TPriorityLevel;
begin
  Callback^.Routine := Routine;
  Callback^.Context := Context;
  Callback^.Attached := False;
  if Fence = nil then
    Exit(False);
  EnableSignalingOnce(Fence);
  PreviousLevel := AcquireSpinLock(Fence^.Lock);
  Result := not Fence^.Signaled;
  if Result then
  begin
    Callback^.Next := Fence^.Callbacks;
    Fence^.Callbacks := Callback;
    Callback^.Attached := True;
  end;
  ReleaseSpinLock(Fence^.Lock, PreviousLevel);
end;

function RemoveFenceCallback(Fence: PGraphicsFence; Callback: PFenceCallback): Boolean;
var
  PreviousLevel: TPriorityLevel;
  Link: ^PFenceCallback;
begin
  Result := False;
  if Fence = nil then
    Exit;
  PreviousLevel := AcquireSpinLock(Fence^.Lock);
  if Callback^.Attached then
  begin
    Link := @Fence^.Callbacks;
    while (Link^ <> nil) and (Link^ <> Callback) do
      Link := @Link^^.Next;
    if Link^ = Callback then
    begin
      Link^ := Callback^.Next;
      Callback^.Attached := False;
      Result := True;
    end;
  end;
  ReleaseSpinLock(Fence^.Lock, PreviousLevel);
end;

{ --- Waiting ----------------------------------------------------------------- }

const
  MaximumWaitedFences = 256;

type
  PFenceWaiter = ^TFenceWaiter;
  TFenceWaiter = record
    Wakeup: TEvent;
  end;

procedure WakeWaiter(Fence: PGraphicsFence; Callback: PFenceCallback);
begin
  SignalEvent(PFenceWaiter(Callback^.Context)^.Wakeup);
end;

{ Milliseconds from now to Deadline, rounded up (InfiniteTimeout for
  none); 0 once it has passed. }
function MillisecondsUntil(Deadline: QWord): QWord;
var
  Now: QWord;
begin
  if Deadline = FenceDeadlineNever then
    Exit(InfiniteTimeout);
  Now := ClockNanoseconds;
  if Deadline <= Now then
    Exit(0);
  Result := (Deadline - Now + 999999) div 1000000;
end;

function WaitForFence(Fence: PGraphicsFence; Deadline: QWord; Alertable: Boolean): LongInt;
var
  First: LongWord;
begin
  Result := WaitForFences(@Fence, 1, True, Deadline, Alertable, First);
end;

{ Whether the wait is over: all signalled, or any (First its index). }
function WaitSatisfied(Fences: PPointer; Count: LongWord; WaitAll: Boolean; out First: LongWord): Boolean;
var
  Index: LongWord;
begin
  Result := WaitAll;
  First := 0;
  for Index := 0 to Count - 1 do
    if FenceIsSignaled(PGraphicsFence(Fences[Index])) then
    begin
      if not WaitAll then
      begin
        First := Index;
        Exit(True);
      end;
    end
    else if WaitAll then
      Exit(False);
end;

function WaitForFences(Fences: PPointer; Count: LongWord; WaitAll: Boolean; Deadline: QWord;
  Alertable: Boolean; out First: LongWord): LongInt;
var
  Waiter: TFenceWaiter;
  Callbacks: PFenceCallback;
  Index: LongWord;
  Timeout: QWord;
begin
  First := 0;
  if Count = 0 then
    Exit(ErrorNone);
  if Count > MaximumWaitedFences then
    Exit(ErrorInvalidArgument);
  if WaitSatisfied(Fences, Count, WaitAll, First) then
    Exit(ErrorNone);
  if Deadline = FenceDeadlineNow then
    Exit(ErrorTimedOut);
  Callbacks := PFenceCallback(AllocateZeroedKernelMemory(QWord(Count) * SizeOf(TFenceCallback)));
  if Callbacks = nil then
    Exit(ErrorOutOfMemory);
  InitializeEvent(Waiter.Wakeup, EventKindSynchronization, False);
  for Index := 0 to Count - 1 do
    AddFenceCallback(PGraphicsFence(Fences[Index]), @Callbacks[Index], @WakeWaiter, @Waiter);
  Result := ErrorNone;
  while not WaitSatisfied(Fences, Count, WaitAll, First) do
  begin
    Timeout := MillisecondsUntil(Deadline);
    if Timeout = 0 then
    begin
      Result := ErrorTimedOut;
      Break;
    end;
    case WaitForEventWithOptions(Waiter.Wakeup, Timeout, Alertable) of
      WaitAlerted:
        begin
          Result := ErrorInterrupted;
          Break;
        end;
    end;
  end;
  for Index := 0 to Count - 1 do
    RemoveFenceCallback(PGraphicsFence(Fences[Index]), @Callbacks[Index]);
  FreeKernelMemory(Callbacks);
end;

end.
