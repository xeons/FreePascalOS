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
  Starting the Intel GT (docs/architecture/intel-graphics.md, "Bring-up order", step 8), on a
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
{ The engine interrupt bits the GT's banks enable. }
function IntelEngineInterruptBits(Gpu: PIntelGpu): LongWord;

implementation

uses
  Runtime.Atomic,
  Kernel.LedgerOwners,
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
  Drivers.IntelSelfTests,
  Drivers.IntelExeclists,
  Drivers.IntelDefaultImage,
  Drivers.IntelGtWorker,
  Drivers.IntelGtPower,
  Drivers.IntelWorkarounds;

const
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

{ The engine interrupts the GT's banks enable: Gen9's are
  gen8_gt_irq_postinstall's (the master error and semaphore wait
  besides the user interrupt and the context switch). }
function IntelEngineInterruptBits(Gpu: PIntelGpu): LongWord;
begin
  Result := GtRenderUserInterrupt or GtContextSwitchInterrupt;
  if Gpu^.Facts.GraphicsVersion < 11 then
    Result := Result or GtCsMasterErrorInterrupt or GtWaitOnSemaphoreInterrupt;
end;

procedure LogSubmissionOptions(Gpu: PIntelGpu);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('execlists: ');
  if Gpu^.ExeclistPairsAllowed then
    DebugWrite('two ports')
  else
    DebugWrite('one port (intel.execlists=single)');
  if Gpu^.PreemptionAllowed and Gpu^.ExeclistPairsAllowed then
    DebugWrite(', preemption')
  else
    DebugWrite(', no preemption');
  if Gpu^.TimeslicingAllowed and Gpu^.PreemptionAllowed and Gpu^.ExeclistPairsAllowed then
    DebugWriteLine(', 1 ms timeslices')
  else
    DebugWriteLine(', no timeslices');
  DebugEndMessage;
end;

{ The blit and render batch tests of the engines that passed their
  store-dword test (reported, not gating). }
procedure RunFurtherSelfTests(Gpu: PIntelGpu; Ppgtt: PIntelPpgtt);
var
  Engine: PIntelEngine;
begin
  if not Gpu^.SelfTestsAllowed then
  begin
    Log(nil, 'intel.selftest=off: no blit and render batch self tests');
    Exit;
  end;
  Engine := @Gpu^.Engines[IntelEngineCopyIndex];
  if Engine^.Started then
    TestIntelBlit(Gpu, Engine, Ppgtt);
  Engine := @Gpu^.Engines[IntelEngineRenderIndex];
  if Engine^.Started then
    TestIntelRenderBatch(Gpu, Engine, Ppgtt);
end;

procedure RunGtStages(Gpu: PIntelGpu);
var
  Ppgtt: PIntelPpgtt;
  Index: LongInt;
  Engine: PIntelEngine;
begin
  StartIntelGtWorker(Gpu, @RunIntelGtPowerHousekeeping);
  RegisterIntelEngineReporter(Gpu);
  LogSubmissionOptions(Gpu);
  if not AcquireIntelForcewake(Gpu) then
  begin
    Log(nil, 'the GT would not wake: no engines');
    Exit;
  end;
  CheckIntelGtFaults(Gpu, 'left by the firmware');
  DescribeIntelEngines(Gpu);
  ApplyGtWorkarounds(Gpu);
  ProgramPrivatePat(Gpu);
  ProgramMocs(Gpu);
  Ppgtt := CreatePpgtt(Gpu^.CachePlatform);
  if Ppgtt = nil then
  begin
    Log(nil, 'no memory for the kernel''s address space: no engines');
    Exit;
  end;
  FlushBootLogFile(BootLogFlushMilliseconds);
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not StartIntelEngine(Gpu, Engine) then
      Continue;
    PrepareIntelExeclists(Engine);
    ApplyEngineWorkarounds(Gpu, Engine);
  end;
  EnableIntelRenderInterrupts(Gpu, IntelEngineInterruptBits(Gpu));
  if Gpu^.VideoEnginesAllowed then
    EnableIntelVideoInterrupts(Gpu, IntelEngineInterruptBits(Gpu),
      Gpu^.Engines[IntelEngineVideo0Index].Started, Gpu^.Engines[IntelEngineVideo2Index].Started,
      Gpu^.Engines[IntelEngineVideoEnhancementIndex].Started)
  else
    Log(nil, 'intel.video=off: the video engines are not started');
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    if not TestIntelEngineStoreDword(Gpu, Engine, Ppgtt) then
    begin
      Engine^.Started := False;
      Engine^.Failed := True;
    end
    else if Gpu^.DefaultImageAllowed then
      RecordIntelDefaultImage(Gpu, Engine);
  end;
  if not Gpu^.DefaultImageAllowed then
    Log(nil, 'intel.defaultimage=off: new contexts start with restore inhibited');
  RunFurtherSelfTests(Gpu, Ppgtt);
  FlushBootLogFile(BootLogFlushMilliseconds);
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    if StartIntelScheduler(Gpu, Engine) then
      Gpu^.GtStarted := True
    else
    begin
      Engine^.Started := False;
      Engine^.Failed := True;
    end;
  end;
  DereferencePpgtt(Ppgtt);
  StartIntelGtPower(Gpu);
  FinishIntelGtBoot(Gpu);
  if Gpu^.GtStarted then
    Log(nil, 'GT running: execbuffer takes jobs')
  else
    Log(nil, 'no engine passed its self test: execbuffer stays refused');
end;

{ The GT start's thread; once it is done the driver may stop. Its end
  is the kernel's, not the node's. }
procedure RunGtStart(Context: Pointer);
var
  Gpu: PIntelGpu;
begin
  Gpu := PIntelGpu(Context);
  RunGtStages(Gpu);
  EnterLedgerOwner(LedgerOwnerKernel);
  FullMemoryBarrier;
  Gpu^.GtStartRunning := False;
end;

procedure StartIntelGt(Gpu: PIntelGpu);
begin
  Gpu^.GtStartRunning := True;
  FullMemoryBarrier;
  if CreateSystemThread(@RunGtStart, Gpu, GtThreadPriority, 'IntelGt', False) = nil then
  begin
    Gpu^.GtStartRunning := False;
    Log(nil, 'no thread to start the GT');
  end;
end;

end.
