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
  Starting the Intel GT (docs/Graphics.md, "Bring-up order", step 8), on a
  thread of its own so nothing here holds the boot up: the GT is held
  awake (forcewake, for as long as it runs: RC6 waits for power
  management), its workarounds and MOCS tables written, the render and
  copy engines started with execlists, and each proven by a self test -
  a kernel context whose ring stores a value through the GGTT and
  writes a breadcrumb, waited for one second - before its scheduler
  starts. An engine whose test fails is logged with its registers, reset
  and left unused; execbuffer refuses its jobs. intel.engines=off stops
  before any engine is touched.
}
unit Drivers.IntelGtStart;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Starts the GT's thread (Gpu identified, interrupts connected). }
procedure StartIntelGt(Gpu: PIntelGpu);

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Processes.Thread,
  Io.BootLogFile,
  Debug.Output,
  Graphics.Fences,
  Drivers.IntelInterrupts,
  Drivers.IntelRegisters,
  Drivers.IntelForcewake,
  Drivers.IntelEngineRegisters,
  Drivers.IntelEngineTypes,
  Drivers.IntelRingCommands,
  Drivers.IntelPpgtt,
  Drivers.IntelEngines,
  Drivers.IntelEngineReset,
  Drivers.IntelGgttObjects,
  Drivers.IntelHardwareContexts,
  Drivers.IntelSubmission,
  Drivers.IntelWorkarounds;

const
  SelfTestValue = LongWord($C0FFEE01);
  SelfTestWaitMilliseconds = 1000;
  GtThreadPriority = 12;
  BootLogFlushMilliseconds = 3000;

procedure Log(Engine: PIntelEngine; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  if Engine <> nil then
  begin
    DebugWrite(Engine^.Name);
    DebugWrite(': ');
  end;
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ The engine's self test: True if the value and the breadcrumb arrived. }
function TestEngine(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): Boolean;
var
  Commands: array[0..15] of LongWord;
  Writer: TRingWriter;
  Fence: PGraphicsFence;
  Status: LongInt;
  Started: QWord;
begin
  Result := False;
  Engine^.KernelContext := CreateHardwareContext(Gpu, Engine, Ppgtt);
  if Engine^.KernelContext = nil then
    Exit;
  BeginRingWriter(Writer, @Commands[0], Length(Commands));
  EmitStoreDword(Writer, Engine^.StatusPage.Address + StatusPageSelfTestOffset, SelfTestValue);
  Started := ClockNanoseconds;
  Fence := SubmitToIntelEngine(Gpu, Engine^.KernelContext, @Commands[0], Writer.Count);
  if Fence = nil then
  begin
    LogIntelEngineState(Gpu, Engine, 'the self test could not be submitted');
    Exit;
  end;
  Status := WaitForFence(Fence, ClockNanoseconds + QWord(SelfTestWaitMilliseconds) * 1000000, False);
  if (Status <> ErrorNone) and (CompletedSeqno(Engine) = Engine^.Seqno) then
  begin
    { The breadcrumb is there but no interrupt came: say so, and retire
      the job by hand. }
    Log(Engine, 'the self test finished but its user interrupt never came');
    HandleIntelEngineEvents(Gpu, LongWord(1) shl Engine^.InterruptBit);
    Status := WaitForFence(Fence, ClockNanoseconds, False);
  end;
  DereferenceFence(Fence);
  Result := (Status = ErrorNone) and
    (GgttObjectAddress(Engine^.StatusPage)[StatusPageSelfTestOffset div 4] = SelfTestValue);
  if not Result then
  begin
    LogIntelEngineState(Gpu, Engine, 'the self test did not finish in a second');
    ResetIntelEngine(Gpu, Engine);
    Exit;
  end;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite(Engine^.Name);
  DebugWrite(': started with execlists, self test passed in ');
  DebugWriteDecimal((ClockNanoseconds - Started) div 1000);
  DebugWriteLine(' us');
  DebugEndMessage;
end;

procedure RunGtStart(Context: Pointer);
var
  Gpu: PIntelGpu;
  Ppgtt: PIntelPpgtt;
  Index: LongInt;
  Engine: PIntelEngine;
begin
  Gpu := PIntelGpu(Context);
  if not AcquireIntelForcewake(Gpu) then
  begin
    Log(nil, 'the GT would not wake: no engines');
    Exit;
  end;
  ApplyGtWorkarounds(Gpu);
  ProgramMocs(Gpu);
  Ppgtt := CreatePpgtt;
  if Ppgtt = nil then
  begin
    Log(nil, 'no memory for the kernel''s address space: no engines');
    Exit;
  end;
  DescribeIntelEngines(Gpu);
  FlushBootLogFile(BootLogFlushMilliseconds);
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not StartIntelEngine(Gpu, Engine) then
      Continue;
    ApplyEngineWorkarounds(Gpu, Engine);
  end;
  EnableIntelRenderInterrupts(Gpu, GtRenderUserInterrupt or GtContextSwitchInterrupt);
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    if TestEngine(Gpu, Engine, Ppgtt) and StartIntelScheduler(Gpu, Engine) then
      Gpu^.GtStarted := True
    else
      Engine^.Started := False;
  end;
  DereferencePpgtt(Ppgtt);
  if Gpu^.GtStarted then
    Log(nil, 'GT running: execbuffer takes jobs')
  else
    Log(nil, 'no engine passed its self test: execbuffer stays refused');
end;

procedure StartIntelGt(Gpu: PIntelGpu);
begin
  if CreateSystemThread(@RunGtStart, Gpu, GtThreadPriority, 'IntelGt', False) = nil then
    Log(nil, 'no thread to start the GT');
end;

end.
