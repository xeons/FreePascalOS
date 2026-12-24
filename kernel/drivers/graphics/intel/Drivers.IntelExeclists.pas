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
  are dereferenced by the GT worker at passive level.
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
  Drivers.IntelPlatforms;

const
  TimesliceMilliseconds = 1;
  PreemptTimeoutMilliseconds = 640;
  StaleEntryWaitMicroseconds = 10;
  MaximumSignals = 64;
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
  UnexpectedLogged: LongInt;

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

type
  TSignalList = record
    Fences: array[0..MaximumSignals - 1] of PGraphicsFence;
    Count: LongInt;
  end;

procedure AddSignal(var List: TSignalList; Fence: PGraphicsFence);
begin
  if List.Count < MaximumSignals then
  begin
    List.Fences[List.Count] := Fence;
    Inc(List.Count);
  end
  else
  begin
    { Never expected (a context holds fewer requests): signal at once. }
    SignalFence(Fence, ErrorNone);
    DereferenceFence(Fence);
  end;
end;

procedure SignalList(var List: TSignalList; Error: LongInt);
var
  Index: LongInt;
begin
  for Index := 0 to List.Count - 1 do
  begin
    SignalFence(List.Fences[Index], Error);
    DereferenceFence(List.Fences[Index]);
  end;
  List.Count := 0;
end;

function GpuOf(Engine: PIntelEngine): PIntelGpu;
begin
  Result := PIntelGpu(Engine^.Gpu);
end;

function ContextCompletedSeqno(Context: PIntelHardwareContext): LongWord;
begin
  Result := GgttObjectAddress(Context^.State)[(QWord(Context^.Engine^.ContextPages) * 4096) div 4];
end;

{ --- The runnable list (engine lock held) ------------------------------------ }

procedure HoldContext(Engine: PIntelEngine; Context: PIntelHardwareContext);
begin
  if Context^.EngineHolds or (Engine^.HeldCount > High(Engine^.Held)) then
    Exit;
  ReferenceHardwareContext(Context);
  Context^.EngineHolds := True;
  Engine^.Held[Engine^.HeldCount] := Context;
  Inc(Engine^.HeldCount);
end;

procedure DropHeld(Engine: PIntelEngine; Context: PIntelHardwareContext);
var
  Index: LongInt;
begin
  for Index := 0 to Engine^.HeldCount - 1 do
    if Engine^.Held[Index] = Context then
    begin
      Engine^.Held[Index] := Engine^.Held[Engine^.HeldCount - 1];
      Dec(Engine^.HeldCount);
      Exit;
    end;
end;

{ Lets a context go when it is neither runnable nor in a port. }
procedure MaybeReleaseContext(Engine: PIntelEngine; Context: PIntelHardwareContext);
begin
  if not Context^.EngineHolds or Context^.Runnable or ExeclistContextInflight(Engine^.Ports, Context^.Id) or
     (Engine^.Ports.PendingValid and ((Engine^.Ports.Pending[0] = Context^.Id) or
     (Engine^.Ports.Pending[1] = Context^.Id))) then
    Exit;
  if Engine^.ReleasedCount > High(Engine^.Released) then
    Exit;
  Context^.EngineHolds := False;
  DropHeld(Engine, Context);
  Engine^.Released[Engine^.ReleasedCount] := Context;
  Inc(Engine^.ReleasedCount);
  SignalEvent(GpuOf(Engine)^.WorkerWakeup);
end;

procedure MakeRunnable(Engine: PIntelEngine; Context: PIntelHardwareContext);
begin
  if Context^.Runnable then
    Exit;
  HoldContext(Engine, Context);
  Context^.Runnable := True;
  Context^.Order := Engine^.NextOrder;
  Inc(Engine^.NextOrder);
  Engine^.Runnable[Engine^.RunnableCount] := Context;
  Inc(Engine^.RunnableCount);
end;

procedure RemoveRunnable(Engine: PIntelEngine; Index: LongInt);
var
  Context: PIntelHardwareContext;
begin
  Context := Engine^.Runnable[Index];
  Engine^.Runnable[Index] := Engine^.Runnable[Engine^.RunnableCount - 1];
  Dec(Engine^.RunnableCount);
  Context^.Runnable := False;
  MaybeReleaseContext(Engine, Context);
end;

function FindRunnableById(Engine: PIntelEngine; Id: LongWord): PIntelHardwareContext;
var
  Index: LongInt;
begin
  for Index := 0 to Engine^.RunnableCount - 1 do
    if Engine^.Runnable[Index]^.Id = Id then
      Exit(Engine^.Runnable[Index]);
  Result := nil;
end;

{ --- Retiring (engine lock held) ---------------------------------------------- }

procedure RetireContext(Context: PIntelHardwareContext; var Signals: TSignalList);
var
  Done: LongWord;
  Request: ^TIntelRequest;
begin
  Done := ContextCompletedSeqno(Context);
  while Context^.RequestCount > 0 do
  begin
    Request := @Context^.Requests[Context^.RequestHead];
    if LongInt(Done - Request^.Seqno) < 0 then
      Break;
    Context^.RingHead := Request^.RingEnd;
    AddSignal(Signals, Request^.Fence);
    Request^.Fence := nil;
    Context^.RequestHead := (Context^.RequestHead + 1) mod ContextRequestCapacity;
    Dec(Context^.RequestCount);
  end;
end;

procedure RetireEngine(Engine: PIntelEngine; var Signals: TSignalList);
var
  Index: LongInt;
begin
  for Index := Engine^.RunnableCount - 1 downto 0 do
  begin
    RetireContext(Engine^.Runnable[Index], Signals);
    if Engine^.Runnable[Index]^.RequestCount = 0 then
      RemoveRunnable(Engine, Index);
  end;
end;

{ --- The context status buffer (engine lock held) ----------------------------- }

procedure RequestReset(Engine: PIntelEngine; Reason: PChar);
begin
  if Engine^.ResetRequested then
    Exit;
  Engine^.ResetRequested := True;
  Engine^.ResetReason := Reason;
  SignalEvent(GpuOf(Engine)^.WorkerWakeup);
end;

procedure SetPaused(Engine: PIntelEngine; Paused: Boolean);
begin
  Engine^.Paused := Paused;
  EngineStatusPage(Engine)[StatusPagePreemptOffset div 4] := LongWord(Ord(Paused));
end;

{ csb_read: an entry still marked consumed was read before the GPU's
  write became visible; wait a little, then take the register copy. }
function ReadCsbEntry(Engine: PIntelEngine; Index: LongWord): QWord;
var
  Entry: PQWord;
  Waited: LongWord;
  Status: LongWord;
begin
  Entry := PQWord(EngineStatusPage(Engine) + StatusPageCsbFirst + Index * 2);
  Result := Entry^;
  Waited := 0;
  while (Result = ConsumedCsbEntry) and (Waited < StaleEntryWaitMicroseconds) do
  begin
    IntelDelayMicroseconds(1);
    Inc(Waited);
    Result := Entry^;
  end;
  if Result = ConsumedCsbEntry then
  begin
    { wa_csb_read: entries 6 and on are in the second buffer. }
    Status := RingContextStatusBuffer + Index * 8;
    if Index >= 6 then
      Status := RingContextStatusBuffer2 + (Index - 6) * 8;
    Result := QWord(IntelRead32(GpuOf(Engine)^.Mmio, Engine^.Base + Status)) or
      (QWord(IntelRead32(GpuOf(Engine)^.Mmio, Engine^.Base + Status + 4)) shl 32);
  end;
  Entry^ := ConsumedCsbEntry;
end;

procedure LogUnexpected(Engine: PIntelEngine; Entry: QWord);
begin
  if UnexpectedLogged >= 8 then
    Exit;
  Inc(UnexpectedLogged);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  DebugWrite(': a CSB event that does not fit the ports: 0x');
  DebugWriteHex(Entry, 16);
  DebugWrite(' (pending ');
  DebugWriteDecimal(Ord(Engine^.Ports.PendingValid));
  DebugWrite(', active ');
  DebugWriteDecimal(ActiveExeclistContext(Engine^.Ports));
  DebugWriteLine('); the engine will be reset');
  DebugEndMessage;
end;

procedure ProcessCsb(Engine: PIntelEngine);
var
  Write: LongWord;
  Entry: QWord;
begin
  Write := EngineStatusPage(Engine)[Engine^.CsbWriteIndex] and $FF;
  if Write >= Engine^.CsbEntries then
    Exit;
  while Engine^.CsbHead <> Write do
  begin
    Engine^.CsbHead := (Engine^.CsbHead + 1) mod Engine^.CsbEntries;
    Entry := ReadCsbEntry(Engine, Engine^.CsbHead);
    case ApplyCsbEntry(Engine^.Ports, Entry, Engine^.Gen9) of
      CsbPromoted:
        begin
          if Engine^.Paused then
            SetPaused(Engine, False);
          if Engine^.PreemptArmed then
          begin
            CancelTimer(Engine^.PreemptTimer);
            Engine^.PreemptArmed := False;
          end;
          { A new pair runs: its timeslice starts afresh. }
          if Engine^.TimesliceArmed then
          begin
            CancelTimer(Engine^.TimesliceTimer);
            Engine^.TimesliceArmed := False;
          end;
        end;
      CsbCompleted: ;
      CsbUnexpected:
        begin
          LogUnexpected(Engine, Entry);
          RequestReset(Engine, 'a CSB event that does not fit');
        end;
    end;
  end;
end;

{ Contexts that are neither runnable nor in a port any more are let go. }
procedure ReleaseIdleContexts(Engine: PIntelEngine);
var
  Index: LongInt;
begin
  for Index := Engine^.HeldCount - 1 downto 0 do
    if Index < Engine^.HeldCount then
      MaybeReleaseContext(Engine, Engine^.Held[Index]);
end;

{ --- Writing the ports (engine lock held) ------------------------------------- }

procedure PadRing(Context: PIntelHardwareContext);
var
  Ring: PLongWord;
begin
  { WaIdleLiteRestore: a context given again must have its tail moved. }
  Ring := GgttObjectAddress(Context^.Ring);
  if Context^.Tail + 8 > IntelRingBytes then
    Exit;
  Ring[Context^.Tail div 4] := MiArbCheck;
  Ring[Context^.Tail div 4 + 1] := MiNoop;
  Context^.Tail := (Context^.Tail + 8) mod IntelRingBytes;
end;

function PrepareDescriptor(Engine: PIntelEngine; Context: PIntelHardwareContext): QWord;
var
  State: PRegisterState;
begin
  if (Context^.SubmittedTail >= 0) and (Context^.SubmittedTail = Context^.Tail) then
    PadRing(Context);
  State := PRegisterState(ContextRegisterState(Context));
  State^[ContextRingTail] := Context^.Tail;
  if Engine^.Gen9 then
    Result := Gen9ContextDescriptor(Context^.State.Address, Context^.Id)
  else
    Result := ContextDescriptor(Context^.State.Address, Context^.Id, Engine^.EngineClass, Engine^.Instance);
  { The first time, the image is read whole (intel_lrc.c's lrc_update_regs). }
  if Context^.SubmittedTail < 0 then
    Result := Result or ContextDescriptorForceRestore;
  Context^.SubmittedTail := Context^.Tail;
end;

procedure WritePorts(Engine: PIntelEngine; const Contexts: array of PIntelHardwareContext; Count: LongInt);
var
  Gpu: PIntelGpu;
  Descriptors: array[0..ExeclistPortCount - 1] of QWord;
  Ids: array[0..ExeclistPortCount - 1] of LongWord;
  Port: LongInt;
begin
  Gpu := GpuOf(Engine);
  for Port := 0 to ExeclistPortCount - 1 do
  begin
    Descriptors[Port] := 0;
    Ids[Port] := 0;
    if Port < Count then
    begin
      HoldContext(Engine, Contexts[Port]);
      Descriptors[Port] := PrepareDescriptor(Engine, Contexts[Port]);
      Ids[Port] := Contexts[Port]^.Id;
    end;
  end;
  if Engine^.Gen9 then
  begin
    { write_desc to the ELSP: upper then lower dword, the last port
      first; the lower dword of port 0 submits. }
    NoteExeclistSubmission(Engine^.Ports, Ids, Count);
    for Port := ExeclistPortCount - 1 downto 0 do
    begin
      IntelWrite32(Gpu^.Mmio, Engine^.Base + RingExeclistSubmitPort, LongWord(Descriptors[Port] shr 32));
      IntelWrite32(Gpu^.Mmio, Engine^.Base + RingExeclistSubmitPort, LongWord(Descriptors[Port]));
    end;
    Inc(Engine^.Submissions);
    Exit;
  end;
  { write_desc, the last port first; then load. }
  for Port := ExeclistPortCount - 1 downto 0 do
  begin
    IntelWrite32(Gpu^.Mmio, Engine^.Base + RingExeclistSubmitQueue + LongWord(Port) * 8, LongWord(Descriptors[Port]));
    IntelWrite32(Gpu^.Mmio, Engine^.Base + RingExeclistSubmitQueue + LongWord(Port) * 8 + 4,
      LongWord(Descriptors[Port] shr 32));
  end;
  NoteExeclistSubmission(Engine^.Ports, Ids, Count);
  IntelWrite32(Gpu^.Mmio, Engine^.Base + RingExeclistControl, ExeclistControlLoad);
  Inc(Engine^.Submissions);
end;

{ --- Planning (engine lock held) ---------------------------------------------- }

procedure Dequeue(Engine: PIntelEngine);
var
  Input: TExeclistPlanInput;
  Plan: TExeclistPlan;
  Index: LongInt;
  Context: PIntelHardwareContext;
  Chosen: array[0..ExeclistPortCount - 1] of PIntelHardwareContext;
begin
  if Engine^.Resetting or Engine^.ResetRequested then
    Exit;
  Input.Count := 0;
  for Index := 0 to Engine^.RunnableCount - 1 do
  begin
    Context := Engine^.Runnable[Index];
    if Context^.Guilty then
      Continue;
    Input.Contexts[Input.Count].Id := Context^.Id;
    Input.Contexts[Input.Count].Priority := Context^.Priority;
    Input.Contexts[Input.Count].Order := Context^.Order;
    Input.Contexts[Input.Count].Tail := Context^.Tail;
    Input.Contexts[Input.Count].SubmittedTail := Context^.SubmittedTail;
    Inc(Input.Count);
  end;
  Input.PendingSubmission := Engine^.Ports.PendingValid;
  Input.ActiveId := ActiveExeclistContext(Engine^.Ports);
  Input.NextId := 0;
  if Engine^.Ports.ActiveIndex + 1 < Engine^.Ports.InflightCount then
    Input.NextId := Engine^.Ports.Inflight[Engine^.Ports.ActiveIndex + 1];
  Input.PairsAllowed := Engine^.PairsAllowed;
  Input.PreemptionAllowed := Engine^.PreemptionAllowed;
  PlanExeclists(Input, Plan);
  if Plan.WantsTimeslice and Engine^.TimeslicingAllowed and not Engine^.TimesliceArmed and
     not Input.PendingSubmission and (Input.ActiveId <> 0) then
  begin
    Engine^.TimesliceArmed := True;
    SetTimer(Engine^.TimesliceTimer, TimesliceMilliseconds, Engine^.TimesliceCall);
  end;
  if Plan.Action <> PlanSubmit then
    Exit;
  for Index := 0 to Plan.PortCount - 1 do
    Chosen[Index] := FindRunnableById(Engine, Input.Contexts[Plan.Ports[Index]].Id);
  if Plan.Preempts then
  begin
    Inc(Engine^.Preemptions);
    SetPaused(Engine, True);
  end;
  WritePorts(Engine, Chosen, Plan.PortCount);
  if not Engine^.PreemptArmed then
  begin
    Engine^.PreemptArmed := True;
    SetTimer(Engine^.PreemptTimer, PreemptTimeoutMilliseconds, Engine^.PreemptCall);
  end;
end;

{ Everything the engine says, then the next submission. }
procedure ProcessEngineLocked(Engine: PIntelEngine; var Signals: TSignalList);
begin
  ProcessCsb(Engine);
  RetireEngine(Engine, Signals);
  ReleaseIdleContexts(Engine);
  Dequeue(Engine);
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
