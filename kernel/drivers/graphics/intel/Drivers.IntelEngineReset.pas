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
  An engine that stopped making progress (docs/Graphics.md, "Hangs"):
  its state is logged (head, tail, active head, the execlist status, the
  error status, the instruction being parsed), it is asked to get ready
  (RING_RESET_CTL, 700 us), reset through its GDRST domain (twice, each
  acknowledged within 2 ms), started again, and the job that was on it
  fails with ECANCELED, its context marked guilty. An engine that will not
  reset is marked not started: its jobs fail from then on.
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
  Drivers.IntelEngines;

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
  DebugWrite(': seqno ');
  DebugWriteDecimal(CompletedSeqno(Engine));
  DebugWrite(' of ');
  DebugWriteDecimal(Engine^.Seqno);
  DebugWriteLine('');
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
  PreviousLevel: TPriorityLevel;
  Fence: PGraphicsFence;
  Context: PIntelHardwareContext;
begin
  LogIntelEngineState(Gpu, Engine, 'hung, resetting');
  AcquireMutex(Engine^.SubmitLock);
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
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  Fence := Engine^.RunningFence;
  Context := Engine^.RunningContext;
  Engine^.RunningFence := nil;
  Engine^.RunningContext := nil;
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  if Context <> nil then
  begin
    Context^.Guilty := True;
    { The ring is abandoned where it stood: the next job starts after it. }
    Context^.Tail := 0;
  end;
  if Result then
    RestartIntelEngine(Gpu, Engine)
  else
    Engine^.Started := False;
  ReleaseMutex(Engine^.SubmitLock);
  if Fence <> nil then
  begin
    SignalFence(Fence, ErrorCanceled);
    DereferenceFence(Fence);
  end;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  if Result then
    DebugWriteLine(': reset, the hung job canceled and its context marked guilty')
  else
    DebugWriteLine(': did not reset; the engine is not used any more');
  DebugEndMessage;
end;

end.
