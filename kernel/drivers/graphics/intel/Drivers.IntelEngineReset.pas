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
  (RING_RESET_CTL, 700 us), reset through its GDRST domain (twice, each
  acknowledged within 2 ms), started again with its workarounds, and the
  context it was running (the active port, as the CSB said; else the
  pending one; else the context waiting longest) is guilty: its requests
  fail with ECANCELED. The other contexts keep their work: their images
  were saved when they left the engine, and they go back into the ports.
  An engine that will not reset is marked not started: its jobs fail
  from then on.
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

implementation

uses
  Abi.SystemCalls,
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

procedure LogRegister(Gpu: PIntelGpu; Engine: PIntelEngine; Name: PChar; Offset: LongWord);
begin
  DebugWrite(' ');
  DebugWrite(Name);
  DebugWrite('=0x');
  DebugWriteHex(IntelRead32(Gpu^.Mmio, Engine^.Base + Offset), 8);
end;

procedure LogIntelEngineState(Gpu: PIntelGpu; Engine: PIntelEngine; Why: PChar);
begin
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
  DebugWrite('      ');
  LogRegister(Gpu, Engine, 'HEAD', RingHead);
  LogRegister(Gpu, Engine, 'TAIL', RingTail);
  LogRegister(Gpu, Engine, 'START', RingStart);
  LogRegister(Gpu, Engine, 'CTL', RingControl);
  LogRegister(Gpu, Engine, 'ACTHD', RingActiveHead);
  LogRegister(Gpu, Engine, 'MI_MODE', RingMiMode);
  LogRegister(Gpu, Engine, 'MODE', RingModeGen7);
  DebugWriteLine('');
  DebugWrite('      ');
  LogRegister(Gpu, Engine, 'EXECLIST_STATUS', RingExeclistStatusLow);
  LogRegister(Gpu, Engine, 'EXECLIST_STATUS_HI', RingExeclistStatusHigh);
  LogRegister(Gpu, Engine, 'ESR', RingErrorStatus);
  LogRegister(Gpu, Engine, 'EIR', RingErrorIdentity);
  LogRegister(Gpu, Engine, 'IPEHR', RingInstructionParser);
  LogRegister(Gpu, Engine, 'INSTDONE', RingInstructionDone);
  LogRegister(Gpu, Engine, 'BBADDR', RingBatchAddress);
  LogRegister(Gpu, Engine, 'CSB_PTR', RingContextStatusPointer);
  DebugWriteLine('');
  DebugEndMessage;
end;

function ResetIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
var
  Control: LongWord;
  Repeats: LongInt;
  Guilty: PIntelHardwareContext;
begin
  LogIntelEngineState(Gpu, Engine, 'hung, resetting');
  AcquireMutex(Engine^.SubmitLock);
  Guilty := BeginIntelEngineReset(Engine);
  Control := Engine^.Base + RingResetControl;
  if (IntelRead32(Gpu^.Mmio, Control) and ResetControlReady) = 0 then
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
end;

end.
