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

  Submitting follows Linux's drivers/gpu/drm/i915/gt/
  intel_execlists_submission.c (execlists_submit_ports, write_desc,
  process_csb, csb_read with wa_csb_read, ring_set_paused, the timeslice
  and preemption timeout timers) and intel_lrc.c (the descriptor's
  FORCE_RESTORE on a context's first submission, the WaIdleLiteRestore
  padding):

  Copyright 2014 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  Execlists submission (docs/architecture/intel-graphics.md, "Submission"). A request is a
  job's commands and a breadcrumb appended to its context's ring; the
  breadcrumb writes the request's seqno (on the context's own timeline)
  into the context's breadcrumb page and raises a user interrupt. A
  context with unfinished requests is runnable; Drivers.IntelExeclistPlanner
  decides which two go into the ports (priority, then waiting time; a
  higher priority preempts, equal priorities share by timeslices), the
  ports are written as a pair of descriptors, and the context status
  buffer (Drivers.IntelContextStatus) says when the engine took them and
  when each finished.

  Everything runs under the engine's spin lock: from a submission, from
  the interrupt's deferred call (CSB events, breadcrumbs), from the
  timeslice timer (the active context moved behind its equals) and the
  preemption timer (the engine did not take a preempting submission in
  640 ms: a reset is asked of the GT worker, which blames the context
  the engine runs). While a preemption is under way the engine's
  preemption dword is set, so a context reaching the end of a request
  waits there (the breadcrumb's busy-wait) instead of going on.

  The engine holds a reference to each context that is runnable or in a
  port, so its image outlives the hardware's last save; contexts let go
  are dereferenced by the GT worker at passive level. The engine-lock
  machinery (runnable list, retiring, CSB, ports, planning) is in
  Drivers.IntelExeclistPorts; here are submitting, the timers, waiting
  and resets.
}
unit Drivers.IntelExeclists;

{$mode objfpc}

interface

uses
  Graphics.Fences,
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

{ Sets an engine's execlists up (after StartIntelEngine). }
procedure PrepareIntelExeclists(Engine: PIntelEngine);
{ Appends Count dwords of commands and a breadcrumb to Context's ring
  and lets the engine have them; returns the request's hardware fence
  (referenced for the caller), nil if the ring had no room (logged).
  Passive level. }
function SubmitToIntelEngine(Gpu: PIntelGpu; Context: PIntelHardwareContext; Commands: PLongWord;
  Count: LongWord): PGraphicsFence;
{ The interrupt's deferred call: engine events (bits Engine^.EventBit). }
procedure HandleIntelEngineEvents(Gpu: PIntelGpu; Events: QWord);
{ Processes an engine's events by hand (no interrupt came). }
procedure PollIntelEngine(Engine: PIntelEngine);
{ The i915 engine class (0 render, 1 copy, 2 video, 3 video enhancement)
  of the engine whose request Fence is; -1 if it is not one. }
function IntelFenceEngineClass(Fence: PGraphicsFence): LongInt;
{ The seqno a context's breadcrumb shows. }
function ContextCompletedSeqno(Context: PIntelHardwareContext): LongWord;
{ Waits (polling, passive level) until the engine has nothing runnable
  and the CSB shows it idle; False after Milliseconds. }
function WaitForIntelEngineIdle(Engine: PIntelEngine; Milliseconds: LongWord): Boolean;
{ For a reset (SubmitLock held): stops planning, says which context the
  engine was running (nil: none; it is referenced for the caller). }
function BeginIntelEngineReset(Engine: PIntelEngine): PIntelHardwareContext;
{ After the reset: Guilty's requests are canceled (their fences signal
  ErrorCanceled), its ring abandoned at its tail; the ports are cleared
  (the engine was restarted) and planning goes on. }
procedure FinishIntelEngineReset(Engine: PIntelEngine; Guilty: PIntelHardwareContext);
{ The contexts let go by the engine (GT worker, passive level): their
  references dropped. }
procedure ReleaseIntelEngineContexts(Gpu: PIntelGpu; Engine: PIntelEngine);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Clock,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.Events,
  Kernel.Scheduler,
  Debug.Output,
  Graphics.SchedulerQueues,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelContextImage,
  Drivers.IntelContextStatus,
  Drivers.IntelExeclistPlanner,
  Drivers.IntelGgttObjects,
  Drivers.IntelHardwareContexts,
  Drivers.IntelEngines,
  Drivers.IntelGtPower,
  Drivers.IntelWorkaroundCommands,
  Drivers.IntelPlatforms,
  Drivers.IntelExeclistPorts;

const
  { Room kept free in a ring (a request at most, and the padding). }
  RingReserveBytes = 8;

var
  { One record per engine class, so a fence says which class ran it
    (GEM_BUSY's engine flags). }
  FenceOperations: array[TIntelEngineClass] of TFenceOperations = (
    (Name: 'i915 render'; EnableSignaling: nil; Release: nil),
    (Name: 'i915 copy'; EnableSignaling: nil; Release: nil),
    (Name: 'i915 video'; EnableSignaling: nil; Release: nil),
    (Name: 'i915 video enhancement'; EnableSignaling: nil; Release: nil));

function IntelFenceEngineClass(Fence: PGraphicsFence): LongInt;
var
  EngineClass: TIntelEngineClass;
begin
  if Fence <> nil then
    for EngineClass := Low(TIntelEngineClass) to High(TIntelEngineClass) do
      if Fence^.Operations = @FenceOperations[EngineClass] then
        Exit(Ord(EngineClass));
  Result := -1;
end;

function ContextCompletedSeqno(Context: PIntelHardwareContext): LongWord;
begin
  Result := ExeclistCompletedSeqno(Context);
end;

procedure PollIntelEngine(Engine: PIntelEngine);
var
  Signals: TSignalList;
  PreviousLevel: TPriorityLevel;
begin
  if not Engine^.Started then
    Exit;
  Signals.Count := 0;
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  ProcessEngineLocked(Engine, Signals);
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  SignalList(Signals, ErrorNone);
end;

procedure HandleIntelEngineEvents(Gpu: PIntelGpu; Events: QWord);
var
  Index: LongInt;
  Engine: PIntelEngine;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if Engine^.Started and ((Events and (QWord(1) shl Engine^.EventBit)) <> 0) then
      PollIntelEngine(Engine);
  end;
end;

{ --- Timers (deferred calls) -------------------------------------------------- }

procedure TimesliceExpired(Context: Pointer);
var
  Engine: PIntelEngine;
  Signals: TSignalList;
  PreviousLevel: TPriorityLevel;
  Active: PIntelHardwareContext;
begin
  Engine := PIntelEngine(Context);
  Signals.Count := 0;
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  Engine^.TimesliceArmed := False;
  ProcessCsb(Engine);
  RetireEngine(Engine, Signals);
  Active := FindRunnableById(Engine, ActiveExeclistContext(Engine^.Ports));
  if (Active <> nil) and not Engine^.Ports.PendingValid then
  begin
    { Behind the others of its priority. }
    Active^.Order := Engine^.NextOrder;
    Inc(Engine^.NextOrder);
    Inc(Engine^.Timeslices);
  end;
  Dequeue(Engine);
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  SignalList(Signals, ErrorNone);
end;

procedure PreemptTimedOut(Context: Pointer);
var
  Engine: PIntelEngine;
  Signals: TSignalList;
  PreviousLevel: TPriorityLevel;
begin
  Engine := PIntelEngine(Context);
  Signals.Count := 0;
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  Engine^.PreemptArmed := False;
  ProcessEngineLocked(Engine, Signals);
  if Engine^.Ports.PendingValid and not Engine^.PreemptArmed then
    RequestReset(Engine, 'the engine did not take a submission in 640 ms (preemption timeout)');
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  SignalList(Signals, ErrorNone);
end;

procedure PrepareIntelExeclists(Engine: PIntelEngine);
begin
  InitializeDeferredCall(Engine^.TimesliceCall, @TimesliceExpired, Engine);
  InitializeDeferredCall(Engine^.PreemptCall, @PreemptTimedOut, Engine);
  Engine^.RunnableCount := 0;
  Engine^.ReleasedCount := 0;
  Engine^.HeldCount := 0;
  Engine^.NextOrder := 1;
end;

{ --- Submitting (passive level) ------------------------------------------------ }

function RingRoom(Context: PIntelHardwareContext): LongWord;
begin
  Result := (Context^.RingHead + IntelRingBytes - Context^.Tail - RingReserveBytes) mod IntelRingBytes;
  if Context^.RequestCount = 0 then
    Result := IntelRingBytes - RingReserveBytes * 2;
end;

{ Writes Count dwords at the ring's tail (wrapping with no-ops when they
  would cross its end); returns the new tail. }
function WriteRing(Context: PIntelHardwareContext; Commands: PLongWord; Count: LongWord): LongWord;
var
  Ring: PLongWord;
  Tail: LongWord;
  Index: Integer;
begin
  Ring := GgttObjectAddress(Context^.Ring);
  Tail := Context^.Tail div 4;
  if (Tail + Count) * 4 > IntelRingBytes then
  begin
    while Tail * 4 < IntelRingBytes do
    begin
      Ring[Tail] := MiNoop;
      Inc(Tail);
    end;
    Tail := 0;
  end;
  for Index := 0 to Count - 1 do
    Ring[Tail + Index] := Commands[Index];
  Result := ((Tail + Count) * 4) mod IntelRingBytes;
end;

procedure LogNoRoom(Engine: PIntelEngine; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function SubmitToIntelEngine(Gpu: PIntelGpu; Context: PIntelHardwareContext; Commands: PLongWord;
  Count: LongWord): PGraphicsFence;
var
  Engine: PIntelEngine;
  Buffer: array[0..MaximumJobDwords * 3 - 1] of LongWord;
  Writer: TRingWriter;
  Index: LongWord;
  Seqno: LongWord;
  Fence: PGraphicsFence;
  PreviousLevel: TPriorityLevel;
  Signals: TSignalList;
  NewTail: LongWord;
  Request: ^TIntelRequest;
  WrapBytes: LongWord;
begin
  Result := nil;
  Engine := Context^.Engine;
  if Count > MaximumJobDwords then
    Exit;
  { The GT woken (forcewake, RC6's timers, RPS) before an engine is
    touched. }
  MarkIntelGtBusy(Gpu);
  AcquireMutex(Engine^.SubmitLock);
  Seqno := Context^.Seqno + 1;
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  Writer.Gen9 := Engine^.Gen9;
  { A context's first job starts with its context workarounds (unless
    its image brought them). }
  if not Context^.WorkaroundsWritten then
    EmitContextWorkarounds(Writer, Engine^.EngineClass, Gpu^.Facts.Platform = IntelPlatformBroxton,
      Engine^.AuxRegister);
  for Index := 1 to Count do
    EmitDword(Writer, Commands[Index - 1]);
  EmitBreadcrumb(Writer, Engine^.EngineClass, Context^.BreadcrumbAddress, Seqno,
    Engine^.StatusPage.Address + StatusPagePreemptOffset);
  Fence := nil;
  if not Writer.Overflowed then
    Fence := CreateFence(Context^.FenceContext, Seqno, @FenceOperations[Engine^.EngineClass]);
  if Fence = nil then
  begin
    ReleaseMutex(Engine^.SubmitLock);
    Exit;
  end;
  { The ring is written under the engine's lock: the planner may pad the
    same ring (WaIdleLiteRestore) when it gives the context again. }
  Signals.Count := 0;
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  RetireContext(Context, Signals);
  WrapBytes := 0;
  if Context^.Tail + Writer.Count * 4 > IntelRingBytes then
    WrapBytes := IntelRingBytes - Context^.Tail;
  if (Context^.RequestCount >= ContextRequestCapacity) or
     (not Context^.Runnable and (Engine^.RunnableCount >= MaximumRunnableContexts)) or
     (RingRoom(Context) < Writer.Count * 4 + WrapBytes + 8) then
  begin
    ReleaseSpinLock(Engine^.Lock, PreviousLevel);
    SignalList(Signals, ErrorNone);
    ReleaseMutex(Engine^.SubmitLock);
    DereferenceFence(Fence);
    LogNoRoom(Engine, 'no room in the context''s ring: the job is refused');
    Exit;
  end;
  NewTail := WriteRing(Context, @Buffer[0], Writer.Count);
  Context^.Seqno := Seqno;
  Context^.WorkaroundsWritten := True;
  ReferenceFence(Fence);
  Request := @Context^.Requests[(Context^.RequestHead + Context^.RequestCount) mod ContextRequestCapacity];
  Request^.Seqno := Seqno;
  Request^.Fence := Fence;
  Request^.RingEnd := NewTail;
  Inc(Context^.RequestCount);
  Context^.Tail := NewTail;
  MakeRunnable(Engine, Context);
  ProcessEngineLocked(Engine, Signals);
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  SignalList(Signals, ErrorNone);
  ReleaseMutex(Engine^.SubmitLock);
  Result := Fence;
end;

function WaitForIntelEngineIdle(Engine: PIntelEngine; Milliseconds: LongWord): Boolean;
var
  Deadline: QWord;
  PreviousLevel: TPriorityLevel;
begin
  Deadline := ClockNanoseconds + QWord(Milliseconds) * 1000000;
  repeat
    PollIntelEngine(Engine);
    PreviousLevel := AcquireSpinLock(Engine^.Lock);
    Result := (Engine^.RunnableCount = 0) and ExeclistPortsIdle(Engine^.Ports);
    ReleaseSpinLock(Engine^.Lock, PreviousLevel);
    if Result then
      Exit;
    SleepMilliseconds(1);
  until ClockNanoseconds > Deadline;
end;

{ --- Resets ---------------------------------------------------------------------- }

function BeginIntelEngineReset(Engine: PIntelEngine): PIntelHardwareContext;
var
  PreviousLevel: TPriorityLevel;
  Id: LongWord;
  Index: LongInt;
begin
  Result := nil;
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  Engine^.Resetting := True;
  if Engine^.PreemptArmed then
    CancelTimer(Engine^.PreemptTimer);
  if Engine^.TimesliceArmed then
    CancelTimer(Engine^.TimesliceTimer);
  Engine^.PreemptArmed := False;
  Engine^.TimesliceArmed := False;
  Id := ActiveExeclistContext(Engine^.Ports);
  if (Id = 0) and Engine^.Ports.PendingValid then
    Id := Engine^.Ports.Pending[0];
  if Id <> 0 then
    Result := FindRunnableById(Engine, Id);
  { Nothing known to run: the runnable context waiting longest. }
  if Result = nil then
    for Index := 0 to Engine^.RunnableCount - 1 do
      if (Result = nil) or (Engine^.Runnable[Index]^.Order < Result^.Order) then
        Result := Engine^.Runnable[Index];
  if Result <> nil then
    ReferenceHardwareContext(Result);
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
end;

procedure FinishIntelEngineReset(Engine: PIntelEngine; Guilty: PIntelHardwareContext);
var
  PreviousLevel: TPriorityLevel;
  Canceled: TSignalList;
  Signals: TSignalList;
  Request: ^TIntelRequest;
  Index: LongInt;
  State: PRegisterState;
begin
  Canceled.Count := 0;
  Signals.Count := 0;
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  { Requests that did finish before the reset count as finished. }
  for Index := Engine^.RunnableCount - 1 downto 0 do
    RetireContext(Engine^.Runnable[Index], Signals);
  if Guilty <> nil then
  begin
    Guilty^.Guilty := True;
    while Guilty^.RequestCount > 0 do
    begin
      Request := @Guilty^.Requests[Guilty^.RequestHead];
      AddSignal(Canceled, Request^.Fence);
      Request^.Fence := nil;
      Guilty^.RequestHead := (Guilty^.RequestHead + 1) mod ContextRequestCapacity;
      Dec(Guilty^.RequestCount);
    end;
    { The ring abandoned where it stands: a later job starts at its tail. }
    Guilty^.RingHead := Guilty^.Tail;
    State := PRegisterState(ContextRegisterState(Guilty));
    SetRingPointers(State^, Guilty^.Tail, Guilty^.Tail);
  end;
  { The engine was restarted: its ports are empty. }
  ResetExeclistPorts(Engine^.Ports);
  Engine^.Paused := False;
  for Index := Engine^.RunnableCount - 1 downto 0 do
    if Engine^.Runnable[Index]^.RequestCount = 0 then
      RemoveRunnable(Engine, Index);
  if (Guilty <> nil) and not Guilty^.Runnable then
    MaybeReleaseContext(Engine, Guilty);
  Engine^.Resetting := False;
  Engine^.ResetRequested := False;
  Dequeue(Engine);
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  SignalList(Signals, ErrorNone);
  SignalList(Canceled, ErrorCanceled);
end;

procedure ReleaseIntelEngineContexts(Gpu: PIntelGpu; Engine: PIntelEngine);
var
  PreviousLevel: TPriorityLevel;
  Taken: array[0..MaximumRunnableContexts * 2 - 1] of PIntelHardwareContext;
  Count: LongInt;
  Index: LongInt;
begin
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  Count := Engine^.ReleasedCount;
  for Index := 0 to Count - 1 do
    Taken[Index] := Engine^.Released[Index];
  Engine^.ReleasedCount := 0;
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  for Index := 0 to Count - 1 do
    DereferenceHardwareContext(Gpu, Taken[Index]);
end;

end.
