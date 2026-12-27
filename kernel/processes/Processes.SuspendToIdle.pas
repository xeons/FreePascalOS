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
  Suspend to idle (s2idle, "modern standby"): the machine stays in S0,
  with every program frozen, every device in its low power state and
  every processor in its deepest idle state, until a wake source fires.
  Machines without S3 (the Framework Laptop 16) sleep only this way.

  On the suspend thread (Processes.Suspend makes it), in this order
  (the order Linux's s2idle uses, from its behaviour):
  1. driver hosts told to suspend their devices (Relay.SystemPower),
     then user threads frozen (Processes.ThreadControl), the volumes
     synced and the backlight turned off (the panel keeps its power in
     S0);
  2. every power handler suspends, told it is suspend to idle
     (Io.PowerManagement): NVMe shuts down, the xHCI controller halts
     with its ports' wake bits set, Wi-Fi stops its firmware, I2C-HID
     devices sleep, and those that allow it go to D3hot (Io.Pci);
  3. the wake sources armed for S0 (Io.AcpiWake: _DSW, PME) and only
     their GPEs, the embedded controller's and the power button left
     enabled (Io.AcpiEvents);
  4. the firmware told (the LPS0 device's _DSM calls, Io.LowPowerStandby)
     and, on AMD, the PMC's OS hint (the low-power idle device,
     Power.PlatformProviders: Drivers.AmdPmc);
  5. every processor idles in its deepest state (Kernel.IdleStates) and
     this thread waits for a wake request (Io.IdleWake); a request its
     check says no to (the lid's Notify with the lid still closed) sends
     it back to sleep;
  6. coming out the same in reverse, and the residency logged.

  An optional timer (WakeAfterMilliseconds) wakes it too: the debug
  shell's "suspend idle 3000" and the QEMU test use it.

  Logged:
    [power] suspending to idle: programs frozen (3 threads stopped at
    once, the rest stop on leaving the kernel)
    [power] woke from suspend to idle after 1902 ms: the power button
}
unit Processes.SuspendToIdle;

{$mode objfpc}

interface

type
  TIdleSleepReport = record
    Count: LongWord;
    LastMilliseconds: QWord;
    LastReasons: LongWord;
    { Whether the AMD PMC said S0i3 was reached, and for how long. }
    S0i3Known: Boolean;
    S0i3Reached: Boolean;
    S0i3Milliseconds: QWord;
  end;

{ The whole way down and back, on the calling thread (a system thread
  of its own, Processes.Suspend). 0 when it slept and woke. }
function RunSuspendToIdle(WakeAfterMilliseconds: LongWord): LongInt;
procedure GetIdleSleepReport(out Report: TIdleSleepReport);

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Kernel.IdleStates,
  FileSystem.Files,
  Io.PowerManagement,
  Io.DeviceSleep,
  Io.AcpiHardware,
  Io.AcpiNamespace,
  Io.AcpiEvents,
  Io.AcpiWake,
  Io.IdleWake,
  Io.LowPowerStandby,
  Io.Backlight,
  Power.PlatformProviders,
  Processes.ThreadControl,
  Debug.Output;

const
  FreezeMilliseconds = 100;
  { A wake source that keeps firing with nothing to wake for would keep
    the machine half awake: after this many it wakes for good. }
  MaximumSpuriousWakes = 1000;

var
  Report: TIdleSleepReport;
  WakeTimer: TTimer;
  WakeTimerCall: TDeferredCall;
  TimerReady: Boolean = False;

procedure Say(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWriteLine(Text);
  DebugEndMessage;
end;

procedure TimerFired(Context: Pointer);
begin
  RequestIdleWake(IdleWakeOther, 0);
end;

procedure WriteReasons(Reasons: LongWord);
var
  Bit: LongWord;
  First: Boolean;
begin
  First := True;
  Bit := 1;
  while Bit <= IdleWakeOther do
  begin
    if (Reasons and Bit) <> 0 then
    begin
      if not First then
        DebugWrite(', ');
      DebugWrite(IdleWakeReasonName(Bit));
      First := False;
    end;
    Bit := Bit shl 1;
  end;
  if First then
    DebugWrite('nothing');
end;

{ Waits for a wake that counts; the reasons and the GPE (when a device's
  woke it). }
function SleepUntilWoken(out Detail: LongWord): LongWord;
var
  Spurious: LongWord;
begin
  Spurious := 0;
  repeat
    Result := WaitForIdleWake(Detail);
    if not IdleWakeIsSpurious(Result) or (Spurious >= MaximumSpuriousWakes) then
      Break;
    Inc(Spurious);
    if Spurious <= 3 then
    begin
      DebugBeginMessage;
      DebugWriteTag('power');
      DebugWrite('woken by ');
      WriteReasons(Result);
      DebugWriteLine(', but there is nothing to wake for: sleeping again');
      DebugEndMessage;
    end;
  until False;
end;

function RunSuspendToIdle(WakeAfterMilliseconds: LongWord): LongInt;
var
  UsesAcpi: Boolean;
  Frozen: LongInt;
  Start: QWord;
  Slept: QWord;
  Reasons: LongWord;
  Detail: LongWord;
  Pmc: TLowPowerIdleReport;
  IdleDevice: TLowPowerIdleOperations;
  Blanked: Boolean;
begin
  UsesAcpi := AcpiNamespaceIsLoaded and AcpiHardware.Present;
  { Driver hosts quiet their devices while programs still run. }
  SuspendDriverHosts;
  Frozen := FreezeUserThreads(FreezeMilliseconds);
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWrite('suspending to idle: programs frozen (');
  DebugWriteDecimal(LongWord(Frozen));
  DebugWrite(' threads stopped at once, the rest stop on leaving the kernel)');
  if not UsesAcpi then
    DebugWrite(' (no ACPI: wakes by a key or the timer only)');
  DebugWriteLine('');
  DebugEndMessage;
  SyncAllVolumes;
  { The panel keeps its power in S0: its backlight goes off (back on
    after, unless it was off already). }
  Blanked := BacklightIsPresent and not BacklightIsBlanked;
  if Blanked then
    SetBacklightBlanked(True);
  { Requests from here on count: a key pressed while the devices go
    down wakes the machine as soon as it is asleep. }
  ArmIdleWake;
  SetSuspendKind(SuspendKindIdle);
  if not SuspendDevices then
  begin
    DisarmIdleWake;
    SetSuspendKind(SuspendKindRam);
    if Blanked then
      SetBacklightBlanked(False);
    ThawUserThreads;
    ResumeDriverHosts;
    Say('a driver refused or failed to suspend; not suspending');
    Exit(ErrorBusy);
  end;
  ArmIdleWakeSources(UsesAcpi);
  if UsesAcpi then
    EnterIdleWakeEnables;
  RunStandbyCalls(True);
  IdleDevice := LowPowerIdleDevice;
  if Assigned(IdleDevice.Enter) then
    IdleDevice.Enter();
  if WakeAfterMilliseconds > 0 then
  begin
    if not TimerReady then
    begin
      InitializeTimer(WakeTimer);
      InitializeDeferredCall(WakeTimerCall, @TimerFired, nil);
      TimerReady := True;
    end;
    SetTimer(WakeTimer, WakeAfterMilliseconds, WakeTimerCall);
  end;
  Say('asleep (suspend to idle)');

  Start := UptimeMilliseconds;
  SetDeepestIdleRequested(True);
  Reasons := SleepUntilWoken(Detail);
  SetDeepestIdleRequested(False);
  Slept := UptimeMilliseconds - Start;

  if WakeAfterMilliseconds > 0 then
    CancelTimer(WakeTimer);
  DisarmIdleWake;
  if Assigned(IdleDevice.Leave) then
    IdleDevice.Leave(Slept);
  RunStandbyCalls(False);
  if UsesAcpi then
    LeaveIdleWakeEnables;
  DisarmIdleWakeSources(UsesAcpi, Reasons, Detail);
  ResumeDevices;
  SetSuspendKind(SuspendKindRam);
  if Blanked then
    SetBacklightBlanked(False);
  ThawUserThreads;
  ResumeDriverHosts;

  Inc(Report.Count);
  Report.LastMilliseconds := Slept;
  Report.LastReasons := Reasons;
  if Assigned(IdleDevice.GetReport) then
    IdleDevice.GetReport(Pmc)
  else
  begin
    Pmc.Known := False;
    Pmc.ReachedS0i3 := False;
    Pmc.S0i3Microseconds := 0;
  end;
  Report.S0i3Known := Pmc.Known;
  Report.S0i3Reached := Pmc.ReachedS0i3;
  Report.S0i3Milliseconds := Pmc.S0i3Microseconds div 1000;
  DebugBeginMessage;
  DebugWriteTag('power');
  DebugWrite('woke from suspend to idle after ');
  DebugWriteDecimal(Slept);
  DebugWrite(' ms: ');
  WriteReasons(Reasons);
  if (Reasons and IdleWakeDevice) <> 0 then
  begin
    DebugWrite(' (GPE 0x');
    DebugWriteHex(Detail, 2);
    DebugWrite(')');
  end;
  DebugWriteLine('');
  DebugEndMessage;
  Result := ErrorNone;
end;

procedure GetIdleSleepReport(out Report: TIdleSleepReport);
begin
  Report := Processes.SuspendToIdle.Report;
end;

end.
