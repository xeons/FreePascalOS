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
  Intel jobs on the framework's scheduler (docs/architecture/intel-graphics.md, "The
  scheduler"): one scheduler per started engine, one job on the hardware
  at a time, 10 seconds before a job counts as hung. A job is a hardware
  context and the commands to put in its ring (the caches invalidated,
  the batch started) and holds references to the buffers it uses until
  it is done. RunJob submits it (a guilty context's job is not run: it
  fails with ECANCELED); TimedOutJob resets the engine.
}
unit Drivers.IntelSubmission;

{$mode objfpc}

interface

uses
  Graphics.Types,
  Graphics.Scheduler,
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes,
  Drivers.IntelRingCommands,
  Drivers.IntelVmBindings;

const
  MaximumJobBuffers = 512;

type
  PIntelJob = ^TIntelJob;
  TIntelJob = record
    { Referenced for the job, as its address space is. }
    Context: PIntelHardwareContext;
    Vm: PIntelVm;
    Commands: array[0..MaximumJobDwords - 1] of LongWord;
    CommandCount: LongWord;
    { BufferCount referenced buffers (kernel memory, freed with the job). }
    Buffers: ^PGraphicsBufferObject;
    BufferCount: LongWord;
  end;

{ Starts an engine's scheduler; False (logged) if its thread could not. }
function StartIntelScheduler(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;

implementation

uses
  Memory.KernelHeap,
  Debug.Output,
  Graphics.Fences,
  Graphics.BufferObjects,
  Drivers.IntelExeclists,
  Drivers.IntelEngineReset,
  Drivers.IntelHardwareContexts;

const
  JobTimeoutMilliseconds = 10000;
  { Jobs given to an engine at once: with two ports and preemption the
    driver orders them itself (Drivers.IntelExeclists); one port keeps
    the old one-at-a-time behaviour. Below a context's request capacity
    and the engine's runnable contexts. }
  PairedQueueDepth = 16;
  SingleQueueDepth = 1;

var
  Operations: TSchedulerOperations;

function RunIntelJob(Scheduler: PGraphicsScheduler; Job: PGraphicsJob): PGraphicsFence;
var
  Engine: PIntelEngine;
  Data: PIntelJob;
begin
  Result := nil;
  Engine := PIntelEngine(Scheduler^.Context);
  Data := PIntelJob(Job^.DriverData);
  if (Data = nil) or Data^.Context^.Guilty or not Engine^.Started then
    Exit;
  Result := SubmitToIntelEngine(PIntelGpu(Engine^.Gpu), Data^.Context, @Data^.Commands[0], Data^.CommandCount);
end;

procedure TimedOutIntelJob(Scheduler: PGraphicsScheduler; Job: PGraphicsJob);
var
  Engine: PIntelEngine;
begin
  { The context the engine runs is blamed, which need not be the late
    job's (it may wait behind it). }
  Engine := PIntelEngine(Scheduler^.Context);
  ResetIntelEngine(PIntelGpu(Engine^.Gpu), Engine);
end;

procedure FreeIntelJob(Scheduler: PGraphicsScheduler; Job: PGraphicsJob);
var
  Data: PIntelJob;
  Index: LongWord;
begin
  Data := PIntelJob(Job^.DriverData);
  if Data = nil then
    Exit;
  for Index := 1 to Data^.BufferCount do
    DereferenceBufferObject(Data^.Buffers[Index - 1]);
  if Data^.Buffers <> nil then
    FreeKernelMemory(Data^.Buffers);
  DereferenceHardwareContext(PIntelGpu(PIntelEngine(Scheduler^.Context)^.Gpu), Data^.Context);
  DereferenceIntelVm(Data^.Vm);
  FreeKernelMemory(Data);
  Job^.DriverData := nil;
end;

function StartIntelScheduler(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
var
  QueueDepth: LongWord;
begin
  QueueDepth := SingleQueueDepth;
  if Engine^.PairsAllowed then
    QueueDepth := PairedQueueDepth;
  Operations.RunJob := @RunIntelJob;
  Operations.TimedOutJob := @TimedOutIntelJob;
  Operations.FreeJob := @FreeIntelJob;
  Result := StartGraphicsScheduler(@Engine^.Scheduler, Engine^.Name, @Operations, QueueDepth, JobTimeoutMilliseconds,
    Engine);
  Engine^.SchedulerStarted := Result;
  if not Result then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite(Engine^.Name);
    DebugWriteLine(': no scheduler thread');
    DebugEndMessage;
  end;
end;

end.
