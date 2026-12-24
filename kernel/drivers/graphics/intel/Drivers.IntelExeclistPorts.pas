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

  The ports follow Linux's drivers/gpu/drm/i915/gt/
  intel_execlists_submission.c (execlists_submit_ports, write_desc,
  process_csb, csb_read with wa_csb_read, ring_set_paused, the timeslice
  and preemption timeout timers' arming) and intel_lrc.c (the
  descriptor's FORCE_RESTORE on a context's first submission, the
  WaIdleLiteRestore padding):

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
  The engine-lock side of execlists submission (Drivers.IntelExeclists,
  docs/architecture/intel-graphics.md, "Submission"): the runnable list
  and the references the engine holds, retiring finished requests, the
  context status buffer, writing the ports and planning what goes in
  them. Everything here runs with the engine's spin lock held; fences to
  signal are gathered in a TSignalList and signalled after it is let go.
}
unit Drivers.IntelExeclistPorts;

{$mode objfpc}

interface

uses
  Graphics.Fences,
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

const
  MaximumSignals = 64;

type
  TSignalList = record
    Fences: array[0..MaximumSignals - 1] of PGraphicsFence;
    Count: LongInt;
  end;

procedure AddSignal(var List: TSignalList; Fence: PGraphicsFence);
procedure SignalList(var List: TSignalList; Error: LongInt);
{ The seqno a context's breadcrumb shows. }
function ExeclistCompletedSeqno(Context: PIntelHardwareContext): LongWord;
procedure MaybeReleaseContext(Engine: PIntelEngine; Context: PIntelHardwareContext);
procedure MakeRunnable(Engine: PIntelEngine; Context: PIntelHardwareContext);
procedure RemoveRunnable(Engine: PIntelEngine; Index: LongInt);
function FindRunnableById(Engine: PIntelEngine; Id: LongWord): PIntelHardwareContext;
procedure RetireContext(Context: PIntelHardwareContext; var Signals: TSignalList);
procedure RetireEngine(Engine: PIntelEngine; var Signals: TSignalList);
procedure RequestReset(Engine: PIntelEngine; Reason: PChar);
procedure ProcessCsb(Engine: PIntelEngine);
procedure Dequeue(Engine: PIntelEngine);
procedure ProcessEngineLocked(Engine: PIntelEngine; var Signals: TSignalList);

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
  Drivers.IntelCacheFlush,
  Drivers.IntelPlatforms;

const
  TimesliceMilliseconds = 1;
  PreemptTimeoutMilliseconds = 640;
  StaleEntryWaitMicroseconds = 10;

var
  UnexpectedLogged: LongInt;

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

function ExeclistCompletedSeqno(Context: PIntelHardwareContext): LongWord;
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
  Done := ExeclistCompletedSeqno(Context);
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
  if (Write >= Engine^.CsbEntries) or (Engine^.CsbHead = Write) then
    Exit;
  { process_csb's rmb(): the entries are read after the write pointer. }
  LoadFence;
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
  { The entries are evicted, so the next update is read fresh from
    memory (process_csb's drm_clflush_virt_range). }
  FlushCacheRange(EngineStatusPage(Engine) + StatusPageCsbFirst, Engine^.CsbEntries * 8);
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

{ WaIdleLiteRestore: a context given again must have its tail moved.
  False when the padding does not fit before the ring's end. }
function PadRing(Context: PIntelHardwareContext): Boolean;
var
  Ring: PLongWord;
begin
  Ring := GgttObjectAddress(Context^.Ring);
  if Context^.Tail + 8 > IntelRingBytes then
    Exit(False);
  Ring[Context^.Tail div 4] := MiArbCheck;
  Ring[Context^.Tail div 4 + 1] := MiNoop;
  Context^.Tail := (Context^.Tail + 8) mod IntelRingBytes;
  Result := True;
end;

function PrepareDescriptor(Engine: PIntelEngine; Context: PIntelHardwareContext): QWord;
var
  State: PRegisterState;
  ForceRestore: Boolean;
begin
  { execlists_update_context: a tail that does not move forward is
    restored from the image (CTX_DESC_FORCE_RESTORE). }
  ForceRestore := False;
  if (Context^.SubmittedTail >= 0) and (Context^.SubmittedTail = Context^.Tail) then
    ForceRestore := not PadRing(Context);
  State := PRegisterState(ContextRegisterState(Context));
  State^[ContextRingTail] := Context^.Tail;
  if Engine^.Gen9 then
    Result := Gen9ContextDescriptor(Context^.State.Address, Context^.Id)
  else
    Result := ContextDescriptor(Context^.State.Address, Context^.Id, Engine^.EngineClass, Engine^.Instance);
  { The first time, the image is read whole (intel_lrc.c's lrc_update_regs). }
  if (Context^.SubmittedTail < 0) or ForceRestore then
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
  { execlists_update_context's wmb(): the images and rings are complete
    before the ELSP write. }
  StoreFence;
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

end.
