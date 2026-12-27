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

  The reset sequence follows Linux's drivers/gpu/drm/i915/gt/intel_reset.c
  (gen8_engine_reset_prepare, gen6_hw_domain_reset, gen8_engine_reset_cancel):

  Copyright 2008-2018 Intel Corporation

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
  An engine that stopped making progress (docs/architecture/intel-graphics.md, "Hangs"):
  its state is logged (head, tail, active head, the execlist status, the
  error status, the instruction being parsed), it is asked to get ready
  (RING_RESET_CTL, 700 us; after a catastrophic error the hardware clears
  that instead), reset through its GDRST domain (twice, each
  acknowledged within 2 ms, then 50 us to settle), started again with its
  workarounds, and the
  context it was running (the active port, as the CSB said; else the
  pending one; else the context waiting longest) is guilty: its requests
  fail with ECANCELED. The other contexts keep their work: their images
  were saved when they left the engine, and they go back into the ports.
  An engine that will not reset is marked not started: its jobs fail
  from then on.

  Each reset is reported to the GPU's 'engine' health reporter
  (driver-framework-recovery.md, "Health reporters"): the reset is its
  recovery, done already, so the reporter's recovery looks whether
  every engine runs. One that does not (an engine that would not reset,
  where i915 goes on to a full GT reset and wedges the GPU if that
  fails) goes on to the device's recovery: the driver restarted around
  a function level reset.
}
unit Drivers.IntelEngineReset;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

{ Logs an engine's state (a hang, a failed self test). }
procedure LogIntelEngineState(Gpu: PIntelGpu; Engine: PIntelEngine; Why: PChar);
{ Resets a hung engine; False if it would not. }
function ResetIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
{ The GPU's 'engine' health reporter, as the GT starts. Passive level. }
procedure RegisterIntelEngineReporter(Gpu: PIntelGpu);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Io.TextBuffers,
  Io.DeviceNodes,
  Io.HealthReporters,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Debug.Output,
  Graphics.Fences,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelEngineRegisters,
  Drivers.IntelContextStatus,
  Drivers.IntelEngines,
  Drivers.IntelExeclists,
  Drivers.IntelHardwareContexts,
  Drivers.IntelWorkarounds;

const
  ReadyWaitMicroseconds = 700;
  DomainWaitMicroseconds = 2000;
  ResetRepeats = 2;
  SettleMicroseconds = 50;

const
  LoggedRegisterCount = 15;
  LoggedRegisters: array[0..LoggedRegisterCount - 1] of LongWord = (RingHead, RingTail, RingStart, RingControl,
    RingActiveHead, RingMiMode, RingModeGen7, RingExeclistStatusLow, RingExeclistStatusHigh, RingErrorStatus,
    RingErrorIdentity, RingInstructionParser, RingInstructionDone, RingBatchAddress, RingContextStatusPointer);
  LoggedRegisterNames: array[0..LoggedRegisterCount - 1] of PChar = ('HEAD', 'TAIL', 'START', 'CTL', 'ACTHD',
    'MI_MODE', 'MODE', 'EXECLIST_STATUS', 'EXECLIST_STATUS_HI', 'ESR', 'EIR', 'IPEHR', 'INSTDONE', 'BBADDR',
    'CSB_PTR');
  { The registers on the first line. }
  FirstLineRegisters = 7;

procedure LogIntelEngineState(Gpu: PIntelGpu; Engine: PIntelEngine; Why: PChar);
var
  Values: array[0..LoggedRegisterCount - 1] of LongWord;
  Index: LongInt;
begin
  { Read before the message opens. }
  for Index := 0 to LoggedRegisterCount - 1 do
    Values[Index] := IntelRead32(Gpu^.Mmio, Engine^.Base + LoggedRegisters[Index]);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  DebugWrite(': ');
  DebugWrite(Why);
  DebugWrite(': active context ');
  DebugWriteDecimal(ActiveExeclistContext(Engine^.Ports));
  if Engine^.Ports.PendingValid then
  begin
    DebugWrite(', pending ');
    DebugWriteDecimal(Engine^.Ports.Pending[0]);
    DebugWrite('/');
    DebugWriteDecimal(Engine^.Ports.Pending[1]);
  end;
  DebugWrite(', ');
  DebugWriteDecimal(Engine^.RunnableCount);
  DebugWrite(' runnable, ');
  DebugWriteDecimal(Engine^.Submissions);
  DebugWrite(' submissions, ');
  DebugWriteDecimal(Engine^.Preemptions);
  DebugWrite(' preemptions, ');
  DebugWriteDecimal(Engine^.Timeslices);
  DebugWriteLine(' timeslices');
  for Index := 0 to LoggedRegisterCount - 1 do
  begin
    if (Index = 0) or (Index = FirstLineRegisters) then
      DebugWrite('      ');
    DebugWrite(' ');
    DebugWrite(LoggedRegisterNames[Index]);
    DebugWrite('=0x');
    DebugWriteHex(Values[Index], 8);
    if (Index = FirstLineRegisters - 1) or (Index = LoggedRegisterCount - 1) then
      DebugWriteLine('');
  end;
  DebugEndMessage;
end;

function ResetIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
var
  Control: LongWord;
  Status: LongWord;
  Repeats: LongInt;
  Guilty: PIntelHardwareContext;
begin
  LogIntelEngineState(Gpu, Engine, 'hung, resetting');
  AcquireMutex(Engine^.SubmitLock);
  Guilty := BeginIntelEngineReset(Engine);
  Control := Engine^.Base + RingResetControl;
  { gen8_engine_reset_prepare. }
  Status := IntelRead32(Gpu^.Mmio, Control);
  if (Status and ResetControlCatastrophicError) <> 0 then
  begin
    IntelWrite32(Gpu^.Mmio, Control, MaskedBitEnable(ResetControlCatastrophicError));
    if not IntelSpinFor(Gpu^.Mmio, Control, ResetControlCatastrophicError, 0, ReadyWaitMicroseconds) then
      LogIntelEngineState(Gpu, Engine, 'its catastrophic error would not clear (going on)');
  end
  else if (Status and ResetControlReady) = 0 then
  begin
    IntelWrite32(Gpu^.Mmio, Control, MaskedBitEnable(ResetControlRequest));
    if not IntelSpinFor(Gpu^.Mmio, Control, ResetControlReady, ResetControlReady, ReadyWaitMicroseconds) then
      LogIntelEngineState(Gpu, Engine, 'not ready for its reset (going on)');
  end;
  Result := True;
  for Repeats := 1 to ResetRepeats do
  begin
    IntelWrite32(Gpu^.Mmio, Gen6GraphicsResetDomains, Engine^.ResetBit);
    if not IntelSpinFor(Gpu^.Mmio, Gen6GraphicsResetDomains, Engine^.ResetBit, 0, DomainWaitMicroseconds) then
    begin
      Result := False;
      Break;
    end;
  end;
  { The engine's state is still volatile right after the acknowledgment. }
  IntelDelayMicroseconds(SettleMicroseconds);
  IntelWrite32(Gpu^.Mmio, Control, MaskedBitDisable(ResetControlRequest));
  Inc(Engine^.Resets);
  if Result then
  begin
    RestartIntelEngine(Gpu, Engine);
    ApplyEngineWorkarounds(Gpu, Engine);
  end
  else
  begin
    Engine^.Started := False;
    Engine^.Failed := True;
  end;
  { Guilty's requests canceled; the others go back into the ports (or,
    with the engine gone, fail as they come: RunJob refuses them). }
  FinishIntelEngineReset(Engine, Guilty);
  ReleaseMutex(Engine^.SubmitLock);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  if Result then
  begin
    DebugWrite(': reset; context ');
    if Guilty <> nil then
      DebugWriteDecimal(Guilty^.Id)
    else
      DebugWrite('(none)');
    DebugWriteLine(' guilty, its jobs canceled; the other contexts go on');
  end
  else
    DebugWriteLine(': did not reset; the engine is not used any more');
  DebugEndMessage;
  if Guilty <> nil then
    DereferenceHardwareContext(Gpu, Guilty);
  if Gpu^.EngineReporter <> nil then
    ReportHealth(PHealthReporter(Gpu^.EngineReporter), Engine^.Name);
end;

{ The reporter's recovery: the reset was done; every engine that was
  started still runs. }
function CheckEngines(Node: PDeviceNode; Context: Pointer; Why: PChar): Boolean;
var
  Gpu: PIntelGpu;
  Index: LongInt;
begin
  Gpu := PIntelGpu(Context);
  Result := True;
  for Index := 0 to MaximumIntelEngines - 1 do
    if Gpu^.Engines[Index].Failed then
      Result := False;
end;

procedure DiagnoseEngines(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
var
  Gpu: PIntelGpu;
  Index: LongInt;
  Engine: PIntelEngine;
  Number: TNumberText;
begin
  Gpu := PIntelGpu(Context);
  Text[0] := #0;
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if (Engine^.Name = nil) or not (Engine^.Started or Engine^.Failed) then
      Continue;
    if Text[0] <> #0 then
      AppendText(Text, Capacity, ', ');
    AppendText(Text, Capacity, Engine^.Name);
    if Engine^.Failed then
      AppendText(Text, Capacity, ' failed')
    else
      AppendText(Text, Capacity, ' running');
    AppendText(Text, Capacity, ' (');
    AppendText(Text, Capacity, FormatDecimal(Engine^.Resets, Number));
    AppendText(Text, Capacity, ' resets)');
  end;
end;

const
  EngineReporterDescription: THealthReporterDescription = (Name: 'engine'; Diagnose: @DiagnoseEngines; Dump: nil;
    Recover: @CheckEngines; GraceMilliseconds: 0; BurstMilliseconds: 0);

procedure RegisterIntelEngineReporter(Gpu: PIntelGpu);
var
  Node: PDeviceNode;
begin
  Node := FindDeviceNodeOfBusDevice(DeviceBusPci, Gpu^.Pci);
  if Node <> nil then
    Gpu^.EngineReporter := RegisterHealthReporter(Node, EngineReporterDescription, Gpu);
end;

end.
