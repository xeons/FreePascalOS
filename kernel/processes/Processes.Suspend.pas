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
  Suspend to RAM: the machine sleeps with memory kept, and wakes where
  it was.

  A thread of its own, on the boot processor (the one the firmware
  wakes), with a large stack (it runs AML):
  1. \_PTS(3) and the S3 types (Io.AcpiSleep); the volumes are synced,
     in case the machine does not come back;
  2. the devices suspend in the tree's order, by phases (Io.DeviceSleep):
     block I/O and the audio framework stop taking work, the drivers
     quiet their hardware;
  3. every other processor freezes (Kernel.ProcessorPower), and the boot
     processor saves its state and writes the sleep registers;
  4. waking, the processors are set up and run again, the wall clock is
     read again, and every power handler resumes, first stage first:
     PCI configuration and MSI-X tables, ACPI (\_WAK), USB, drivers,
     frameworks.

  Programs go on where they were; the time asleep does not count in the
  uptime.

  Machines whose firmware asks for modern standby (the FADT's low power
  S0 idle flag) or has no S3 suspend to idle instead
  (Processes.SuspendToIdle), as Linux chooses; SuspendSystem takes the
  way asked (CallSuspend's argument: automatic, RAM or idle).
}
unit Processes.Suspend;

{$mode objfpc}

interface

{ Suspends to RAM and returns after waking: 0, or an error code (the
  firmware has no S3, a suspend or shutdown is under way). }
function SuspendToRam: LongInt;

type
  TSuspendWay = (SuspendWayAutomatic, SuspendWayRam, SuspendWayIdle);

{ Suspends the way asked (automatic: the one the machine prefers) and
  returns after waking. WakeAfterMilliseconds (suspend to idle only, 0
  for none) wakes it by a timer. }
function SuspendSystem(Way: TSuspendWay; WakeAfterMilliseconds: LongWord): LongInt;
{ The way automatic takes: idle when the firmware asks for modern
  standby or has no S3, RAM otherwise. }
function PreferredSuspendWay: TSuspendWay;
{ Whether the machine can suspend at all (to RAM, or to idle: always,
  with ACPI or without). }
function SuspendToRamIsOffered: Boolean;
{ CallSuspend: root only. Way: Abi's SuspendWay values. }
function PerformSuspend(Way: Int64; WakeAfterMilliseconds: QWord): Int64;

implementation

uses
  Abi.SystemCalls,
  Runtime.Atomic,
  Kernel.Arch.Cpu,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Scheduler,
  Kernel.Threads,
  Kernel.ProcessorPower,
  FileSystem.Files,
  Io.PowerManagement,
  Io.DeviceSleep,
  Io.AcpiSleep,
  Io.AcpiHardware,
  Io.AcpiNamespace,
  Hal.Platform,
  Processes.Process,
  Processes.SuspendToIdle,
  Processes.Thread,
  Processes.Shutdown,
  Debug.Output;

const
  SuspendStackSize = 256 * 1024;
  SuspendThreadPriority = 20;
  BootProcessorMask = 1;

var
  Busy: PtrUInt;
  Finished: TEvent;
  Outcome: LongInt;

procedure Report(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure RunSuspend(Context: Pointer);
var
  Slept: Boolean;
begin
  { Where the firmware will wake the machine. }
  SetThreadAffinity(CurrentThread, BootProcessorMask);
  Outcome := ErrorUnsupported;
  if PrepareSuspendToRam then
  begin
    Report('suspending to RAM');
    { Driver hosts quiet their devices first (Relay.SystemPower). }
    SuspendDriverHosts;
    SyncAllVolumes;
    if not SuspendDevices then
    begin
      Report('a driver refused or failed to suspend; not suspending');
      Outcome := ErrorBusy;
    end
    else if FreezeOtherProcessors then
    begin
      Slept := SleepAndWake(@EnterSuspendToRam);
      EnableInterrupts;
      if Slept then
      begin
        ResynchronizeWallClock;
        Report('woke from suspend to RAM');
        Outcome := ErrorNone;
      end
      else
        Report('the machine did not go to sleep');
    end
    else
    begin
      Report('a processor did not freeze; not suspending');
      WakeOtherProcessors;
    end;
    if Outcome <> ErrorBusy then
      ResumeDevices;
    ResumeDriverHosts;
    if Outcome = ErrorNone then
      Report('resumed');
  end;
  SignalEvent(Finished);
end;

var
  IdleWakeAfter: LongWord;

procedure RunIdleSuspend(Context: Pointer);
begin
  Outcome := RunSuspendToIdle(IdleWakeAfter);
  SignalEvent(Finished);
end;

function RunOnSuspendThread(Routine: TThreadStartRoutine): LongInt;
begin
  if ShutdownIsInProgress or (AtomicCompareExchange(Busy, 1, 0) <> 0) then
    Exit(ErrorBusy);
  InitializeEvent(Finished, EventKindNotification, False);
  if CreateSystemThread(Routine, nil, SuspendThreadPriority, 'Suspend', False, SuspendStackSize) = nil then
    Result := ErrorOutOfMemory
  else
  begin
    WaitForEvent(Finished);
    Result := Outcome;
  end;
  AtomicExchange(Busy, 0);
end;

function SuspendToRam: LongInt;
begin
  Result := RunOnSuspendThread(@RunSuspend);
end;

function SuspendToRamIsOffered: Boolean;
begin
  if AcpiNamespaceIsLoaded and AcpiHardware.Present then
    Result := SleepStateIsSupported(3)
  else
    Result := HalOffersSuspendToRam;
end;

function PreferredSuspendWay: TSuspendWay;
begin
  if (AcpiHardware.Present and AcpiHardware.LowPowerIdle) or not SuspendToRamIsOffered then
    Result := SuspendWayIdle
  else
    Result := SuspendWayRam;
end;

function SuspendSystem(Way: TSuspendWay; WakeAfterMilliseconds: LongWord): LongInt;
begin
  if Way = SuspendWayAutomatic then
    Way := PreferredSuspendWay;
  if Way = SuspendWayRam then
    Exit(SuspendToRam);
  IdleWakeAfter := WakeAfterMilliseconds;
  Result := RunOnSuspendThread(@RunIdleSuspend);
end;

function PerformSuspend(Way: Int64; WakeAfterMilliseconds: QWord): Int64;
var
  Status: LongInt;
begin
  if CurrentProcess^.Credentials.EffectiveUserId <> RootUserId then
    Exit(-Int64(ErrorNotPermitted));
  case Way of
    SuspendWayAbiAutomatic: Status := SuspendSystem(SuspendWayAutomatic, 0);
    SuspendWayAbiRam: Status := SuspendSystem(SuspendWayRam, 0);
    SuspendWayAbiIdle:
      begin
        if WakeAfterMilliseconds > High(LongWord) then
          Exit(-Int64(ErrorInvalidArgument));
        Status := SuspendSystem(SuspendWayIdle, LongWord(WakeAfterMilliseconds));
      end;
  else
    Exit(-Int64(ErrorInvalidArgument));
  end;
  if Status <> ErrorNone then
    Exit(-Int64(Status));
  Result := 0;
end;

end.
