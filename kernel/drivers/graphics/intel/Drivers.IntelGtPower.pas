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

  RC6 and RPS follow Linux's drivers/gpu/drm/i915/gt/intel_rc6.c
  (gen11_rc6_enable, intel_rc6_park/unpark, __intel_rc6_disable),
  intel_rps.c (gen9_rps_enable, rps_reset, rps_set, rps_set_power,
  intel_rps_set, intel_rps_park/unpark, rps_work,
  gen11_rps_irq_handler), intel_gt_pm_irq.c (the GPM registers' upper
  half) and intel_gt_pm.c (the GT parked when idle):

  Copyright 2019 Intel Corporation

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
  The GT's power (docs/architecture/intel-graphics.md, "Power"):

  - Awake and parked. A submission wakes the GT (MarkIntelGtBusy: every
    forcewake domain held, RC6's hardware timers on, RPS back to its busy
    frequency with its interrupts); once every engine has been idle for
    ParkDelay the GT worker parks it (RPS down to RPn, RC6 asked for
    directly, forcewake let go), so the GT sleeps in RC6 between bursts.
    What touches GT registers outside a busy time holds forcewake for
    the register's domains (Drivers.IntelForcewakeRanges).
  - RC6 (render standby), as gen11_rc6_enable programs it for a GT
    without the GuC: wake rate limits, evaluation interval, idle
    hysteresis, power gating of render, media and the video boxes.
  - RPS (host-driven frequencies): the fuses' RP0/RP1/RPn, the
    up/down threshold interrupts of the GT's PM source stepping the
    frequency (Drivers.IntelRpsPolicy) in the worker, the soft limits
    from the system's power profile (Power saver caps the GT at RP1).

  intel.rc6=off and intel.rps=off leave each out; intel.forcewake=hold
  keeps every domain awake for good (the first version's behaviour).
}
unit Drivers.IntelGtPower;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ After the engines started (the boot's forcewake held): RC6 and RPS set
  up and logged. }
procedure StartIntelGtPower(Gpu: PIntelGpu);
{ The boot's hold given back: from now on the GT parks when idle. }
procedure FinishIntelGtBoot(Gpu: PIntelGpu);
{ A submission is about to touch an engine: the GT is woken if parked.
  Passive level. }
procedure MarkIntelGtBusy(Gpu: PIntelGpu);
{ The GT worker's round: PM interrupts (frequency steps), the power
  profile, parking an idle GT. }
procedure RunIntelGtPowerHousekeeping(Gpu: PIntelGpu);
{ Suspend to RAM: the GT parked whatever it holds; and after waking,
  RC6 and RPS programmed again (the caller holds forcewake, which becomes
  the awake GT's). }
procedure SuspendIntelGtPower(Gpu: PIntelGpu);
procedure ResumeIntelGtPower(Gpu: PIntelGpu);
{ A GT register read with its forcewake domains held for the read. }
function ReadIntelGtRegister(Gpu: PIntelGpu; Offset: LongWord): LongWord;
{ The GT's frequencies in MHz (actual, requested, soft limits, RP0, RPn)
  and RC6 residency in milliseconds, for GETPARAM. }
function IntelGtFrequency(Gpu: PIntelGpu; Which: LongWord): LongWord;

const
  GtFrequencyActual = 0;
  GtFrequencyRequested = 1;
  GtFrequencyMinimum = 2;
  GtFrequencyMaximum = 3;
  GtFrequencyRp0 = 4;
  GtFrequencyRpn = 5;
  GtFrequencyRp1 = 6;
  GtRc6ResidencyMilliseconds = 7;

implementation

uses
  Runtime.Atomic,
  Kernel.Clock,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.PerformancePolicy,
  Kernel.ProcessorPerformance,
  Debug.Output,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelForcewake,
  Drivers.IntelForcewakeRanges,
  Drivers.IntelEngineTypes,
  Drivers.IntelContextStatus,
  Drivers.IntelInterrupts,
  Drivers.IntelRpsPolicy;

const
  ParkDelayNanoseconds = 100 * 1000000;
  { RC6 (intel_gt_regs.h). }
  Gen6RcControl = $A090;
  Gen6RcState = $A094;
  Gen6Rc6WakeRateLimit = $A09C;
  Gen10MediaWakeRateLimit = $A0A0;
  Gen6RcEvaluationInterval = $A0A8;
  Gen6RcIdleHysteresis = $A0AC;
  Gen6RcSleep = $A0B0;
  Gen6Rc6Threshold = $A0B8;
  Gen9MediaPgIdleHysteresis = $A0C4;
  Gen9RenderPgIdleHysteresis = $A0C8;
  Gen9PgEnable = $A210;
  RingMaxIdle = $54;
  GucMaxIdleCount = $C3E4;
  RcControlRc6Enable = 1 shl 18;
  RcControlEiMode1 = 1 shl 27;
  RcControlHwEnable = LongWord(1) shl 31;
  PgRenderEnable = 1 shl 0;
  PgMediaEnable = 1 shl 1;
  PgMediaSamplerEnable = 1 shl 2;
  RcSoftwareTargetShift = 16;
  Rc6Target = 4;
  Gen6GtCoreStatus = $138060;
  Gen6GtGfxRc6 = $138108;
  { RPS. }
  Gen6RpnSwRequest = $A008;
  Gen6RpInterruptLimits = $A014;
  Gen6RpControl = $A024;
  Gen6RpUpThreshold = $A02C;
  Gen6RpDownThreshold = $A030;
  Gen6RpUpEi = $A068;
  Gen6RpDownEi = $A06C;
  Gen6RpIdleHysteresis = $A070;
  Gen6PmInterruptMask = $A168;
  RpControlValue = (2 shl 9) or (1 shl 8) or (1 shl 7) or (2 shl 3) or (2 shl 0);
  Gen6RpStateCap = $145998;
  Gen10FrequencyInfo = $145EF0;
  Gen12RpStat1CagfShift = 11;
  Gen12RpStat1CagfMask = $1FF;

var
  PowerLock: TMutex;
  Rps: TIntelRps;
  RpsEnabled: Boolean;
  Rc6Enabled: Boolean;
  Rc6ControlBusy: LongWord;
  HoldForever: Boolean;
  Awake: Boolean;
  BootHeld: Boolean;
  LastBusy: QWord;
  AppliedProfile: LongWord = $FFFFFFFF;
  PmInterruptsMasked: LongWord;
  GtPowerReady: Boolean;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

procedure Write32(Gpu: PIntelGpu; Offset, Value: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Offset, Value);
end;

function ReadIntelGtRegister(Gpu: PIntelGpu; Offset: LongWord): LongWord;
var
  Domains: TIntelForcewakeDomains;
  Mask: LongWord;
  Domain: TIntelForcewakeDomain;
begin
  if Gpu^.Facts.GraphicsVersion < 11 then
    Mask := Gen9ForcewakeMaskOf(Offset)
  else
    Mask := ForcewakeMaskOf(Offset);
  Domains := [];
  for Domain := Low(TIntelForcewakeDomain) to High(TIntelForcewakeDomain) do
    if (Mask and (LongWord(1) shl Ord(Domain))) <> 0 then
      Include(Domains, Domain);
  if (Domains <> []) and not AcquireIntelForcewakeDomains(Gpu, Domains) then
    Exit(0);
  Result := IntelRead32(Gpu^.Mmio, Offset);
  if Domains <> [] then
    ReleaseIntelForcewakeDomains(Gpu, Domains);
end;

{ --- RC6 ------------------------------------------------------------------------- }

procedure EnableRc6(Gpu: PIntelGpu);
var
  Index: LongInt;
  PowerGating: LongWord;
begin
  Write32(Gpu, Gen6Rc6WakeRateLimit, (54 shl 16) or 85);
  Write32(Gpu, Gen10MediaWakeRateLimit, 150);
  { 125000 x 1280 ns = 160 ms; 25 x 1280 ns. }
  Write32(Gpu, Gen6RcEvaluationInterval, 125000);
  Write32(Gpu, Gen6RcIdleHysteresis, 25);
  for Index := 0 to MaximumIntelEngines - 1 do
    if Gpu^.Engines[Index].Present then
      Write32(Gpu, Gpu^.Engines[Index].Base + RingMaxIdle, 10);
  Write32(Gpu, GucMaxIdleCount, $A);
  Write32(Gpu, Gen6RcSleep, 0);
  Write32(Gpu, Gen6Rc6Threshold, 50000);
  Write32(Gpu, Gen9MediaPgIdleHysteresis, 60);
  Write32(Gpu, Gen9RenderPgIdleHysteresis, 60);
  PowerGating := PgRenderEnable or PgMediaEnable or PgMediaSamplerEnable;
  { VDN_HCP/MFX_POWERGATE_ENABLE(n) for the video boxes present. }
  if Gpu^.Engines[IntelEngineVideo0Index].Present then
    PowerGating := PowerGating or (1 shl 3) or (1 shl 4);
  if Gpu^.Engines[IntelEngineVideo2Index].Present then
    PowerGating := PowerGating or (1 shl 7) or (1 shl 8);
  Write32(Gpu, Gen9PgEnable, PowerGating);
  Rc6ControlBusy := RcControlHwEnable or RcControlRc6Enable or RcControlEiMode1;
  Write32(Gpu, Gen6RcControl, Rc6ControlBusy);
  Rc6Enabled := True;
end;

procedure ParkRc6(Gpu: PIntelGpu);
begin
  if not Rc6Enabled then
    Exit;
  { The hardware timers off; straight to RC6. }
  Write32(Gpu, Gen6RcControl, RcControlRc6Enable);
  Write32(Gpu, Gen6RcState, Rc6Target shl RcSoftwareTargetShift);
end;

procedure UnparkRc6(Gpu: PIntelGpu);
begin
  if Rc6Enabled then
    Write32(Gpu, Gen6RcControl, Rc6ControlBusy);
end;

{ --- RPS ------------------------------------------------------------------------- }

procedure SetPowerMode(Gpu: PIntelGpu; Mode: LongInt);
var
  Up: LongWord;
  Down: LongWord;
  Clock: LongWord;
begin
  if Mode = Rps.PowerMode then
    Exit;
  RpsEvaluationIntervals(Mode, Up, Down);
  Clock := Gpu^.TimestampFrequency;
  Write32(Gpu, Gen6RpUpEi, RpsPmInterval(QWord(Up) * 1000, Clock));
  Write32(Gpu, Gen6RpUpThreshold, RpsPmInterval(QWord(Up) * RpsUpThresholdPercent * 10, Clock));
  Write32(Gpu, Gen6RpDownEi, RpsPmInterval(QWord(Down) * 1000, Clock));
  Write32(Gpu, Gen6RpDownThreshold, RpsPmInterval(QWord(Down) * RpsDownThresholdPercent * 10, Clock));
  Write32(Gpu, Gen6RpControl, RpControlValue);
  Rps.PowerMode := Mode;
end;

{ rps_set: the request written, the thresholds for it. }
procedure WriteFrequency(Gpu: PIntelGpu; Value: LongInt; Update: Boolean);
begin
  if Value = Rps.Last then
    Exit;
  Write32(Gpu, Gen6RpnSwRequest, RpsRequest(Value));
  if Update then
    SetPowerMode(Gpu, NextRpsPowerMode(Rps, Value));
  Rps.Last := Value;
end;

procedure WritePmMask(Gpu: PIntelGpu; Masked: LongWord);
begin
  PmInterruptsMasked := Masked;
  SetIntelPmInterruptMask(Gpu, PmRpsEvents and not Masked);
end;

{ intel_rps_set while awake: the frequency, the limits and the mask that
  keep interrupts coming until a limit is reached. }
procedure SetFrequency(Gpu: PIntelGpu; Value: LongInt);
begin
  WriteFrequency(Gpu, Value, True);
  Write32(Gpu, Gen6RpInterruptLimits, RpsInterruptLimits(Rps, Value));
  Write32(Gpu, Gen6PmInterruptMask, RpsInterruptMask(Rps, Value));
  Rps.Current := Value;
end;

procedure EnableRps(Gpu: PIntelGpu);
begin
  DecodeRpsCaps(IntelRead32(Gpu^.Mmio, Gen6RpStateCap), IntelRead32(Gpu^.Mmio, Gen10FrequencyInfo), Rps);
  if (Rps.Rp0 = 0) or (Rps.Rpn = 0) then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite('RPS: the frequency fuses read 0x');
    DebugWriteHex(IntelRead32(Gpu^.Mmio, Gen6RpStateCap), 8);
    DebugWriteLine('; the GT stays at the firmware''s frequency');
    DebugEndMessage;
    Exit;
  end;
  ApplyRpsProfile(Rps, CurrentPowerProfile);
  AppliedProfile := CurrentPowerProfile;
  Write32(Gpu, Gen6RpIdleHysteresis, $A);
  { rps_reset: from RPn, the power mode forced. }
  Rps.PowerMode := -1;
  Rps.Last := -1;
  WriteFrequency(Gpu, Rps.MinimumSoft, True);
  Rps.Current := Rps.MinimumSoft;
  { The PM source on, its events masked until the GT is busy. }
  SetIntelPmInterrupts(Gpu, PmRpsEvents);
  WritePmMask(Gpu, PmRpsEvents);
  Write32(Gpu, Gen6PmInterruptMask, $FFFFFFFF);
  RpsEnabled := True;
end;

procedure UnparkRps(Gpu: PIntelGpu);
begin
  if not RpsEnabled then
    Exit;
  SetFrequency(Gpu, ClampRpsFrequency(Rps, Rps.Current));
  WritePmMask(Gpu, 0);
end;

procedure ParkRps(Gpu: PIntelGpu);
begin
  if not RpsEnabled then
    Exit;
  WritePmMask(Gpu, PmRpsEvents);
  Write32(Gpu, Gen6PmInterruptMask, $FFFFFFFF);
  if Rps.Last > Rps.Rpn then
    WriteFrequency(Gpu, Rps.Rpn, False);
  NoteRpsPark(Rps);
end;

{ rps_work: the PM events since the last round. }
procedure ServeRpsEvents(Gpu: PIntelGpu; Events: LongWord);
begin
  if not RpsEnabled or not Awake then
    Exit;
  Events := Events and PmRpsEvents;
  if Events <> 0 then
    SetFrequency(Gpu, NextRpsFrequency(Rps, Events));
  { gen6_gt_pm_unmask_irq: the handler masked them. }
  WritePmMask(Gpu, 0);
end;

procedure ApplyProfileIfChanged(Gpu: PIntelGpu);
var
  Profile: LongWord;
begin
  Profile := CurrentPowerProfile;
  if not RpsEnabled or (Profile = AppliedProfile) then
    Exit;
  AppliedProfile := Profile;
  ApplyRpsProfile(Rps, Profile);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('GT frequency range for the power profile: ');
  DebugWriteDecimal(RpsMegahertz(Rps.MinimumSoft));
  DebugWrite('-');
  DebugWriteDecimal(RpsMegahertz(Rps.MaximumSoft));
  DebugWriteLine(' MHz');
  DebugEndMessage;
  if Awake then
    SetFrequency(Gpu, ClampRpsFrequency(Rps, Rps.Current));
end;

{ --- Awake and parked -------------------------------------------------------------- }

function ActualMegahertz(Gpu: PIntelGpu): LongWord;
begin
  Result := RpsMegahertz(LongInt((IntelRead32(Gpu^.Mmio, Gen12RpStatus1) shr Gen12RpStat1CagfShift) and
    Gen12RpStat1CagfMask));
end;

procedure StartIntelGtPower(Gpu: PIntelGpu);
begin
  InitializeMutex(PowerLock);
  HoldForever := Gpu^.ForcewakeHeldForGood;
  if Gpu^.Rc6Allowed then
    EnableRc6(Gpu)
  else
    Log('intel.rc6=off: no render standby');
  if Gpu^.RpsAllowed then
    EnableRps(Gpu)
  else
    Log('intel.rps=off: the GT stays at the firmware''s frequency');
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('GT power: RC6 ');
  if Rc6Enabled then
    DebugWrite('on')
  else
    DebugWrite('off');
  if RpsEnabled then
  begin
    DebugWrite(', RPS host-driven: RP0 ');
    DebugWriteDecimal(RpsMegahertz(Rps.Rp0));
    DebugWrite(' MHz, RP1 ');
    DebugWriteDecimal(RpsMegahertz(Rps.Rp1));
    DebugWrite(' MHz, RPn ');
    DebugWriteDecimal(RpsMegahertz(Rps.Rpn));
    DebugWrite(' MHz, profile range ');
    DebugWriteDecimal(RpsMegahertz(Rps.MinimumSoft));
    DebugWrite('-');
    DebugWriteDecimal(RpsMegahertz(Rps.MaximumSoft));
    DebugWrite(' MHz');
  end
  else
    DebugWrite(', RPS off');
  DebugWrite('; now ');
  DebugWriteDecimal(ActualMegahertz(Gpu));
  DebugWrite(' MHz');
  if HoldForever then
    DebugWrite(' (intel.forcewake=hold: the GT never sleeps)');
  DebugWriteLine('');
  DebugEndMessage;
  { The boot holds forcewake (Drivers.IntelGtStart): awake until it
    gives that back. }
  Awake := True;
  BootHeld := True;
  LastBusy := ClockNanoseconds;
  UnparkRc6(Gpu);
  UnparkRps(Gpu);
  GtPowerReady := True;
end;

procedure FinishIntelGtBoot(Gpu: PIntelGpu);
begin
  if not GtPowerReady then
    Exit;
  AcquireMutex(PowerLock);
  { The boot's hold becomes the awake GT's; the worker parks it. }
  BootHeld := False;
  LastBusy := ClockNanoseconds;
  ReleaseMutex(PowerLock);
end;

procedure MarkIntelGtBusy(Gpu: PIntelGpu);
begin
  if not GtPowerReady then
    Exit;
  AcquireMutex(PowerLock);
  LastBusy := ClockNanoseconds;
  if not Awake then
  begin
    if AcquireIntelForcewake(Gpu) then
    begin
      Awake := True;
      UnparkRc6(Gpu);
      UnparkRps(Gpu);
    end
    else
      Log('the GT would not wake for a submission (forcewake): the job may fail');
  end;
  ReleaseMutex(PowerLock);
end;

function EnginesIdle(Gpu: PIntelGpu): Boolean;
var
  Index: LongInt;
  Engine: PIntelEngine;
  PreviousLevel: TPriorityLevel;
  Idle: Boolean;
begin
  Result := True;
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    PreviousLevel := AcquireSpinLock(Engine^.Lock);
    Idle := (Engine^.RunnableCount = 0) and ExeclistPortsIdle(Engine^.Ports);
    ReleaseSpinLock(Engine^.Lock, PreviousLevel);
    if not Idle then
      Exit(False);
  end;
end;

procedure RunIntelGtPowerHousekeeping(Gpu: PIntelGpu);
var
  Events: LongWord;
begin
  if not GtPowerReady then
    Exit;
  AcquireMutex(PowerLock);
  Events := LongWord(AtomicExchange(Gpu^.PendingPmEvents, 0));
  if Events <> 0 then
    ServeRpsEvents(Gpu, Events);
  if Awake then
    ApplyProfileIfChanged(Gpu)
  else if RpsEnabled and (CurrentPowerProfile <> AppliedProfile) then
  begin
    AppliedProfile := CurrentPowerProfile;
    ApplyRpsProfile(Rps, AppliedProfile);
  end;
  if Awake and not BootHeld and not HoldForever and (ClockNanoseconds - LastBusy > ParkDelayNanoseconds) and
     EnginesIdle(Gpu) then
  begin
    ParkRps(Gpu);
    ParkRc6(Gpu);
    ReleaseIntelForcewake(Gpu);
    Awake := False;
  end;
  ReleaseMutex(PowerLock);
end;

procedure SuspendIntelGtPower(Gpu: PIntelGpu);
begin
  if not GtPowerReady then
    Exit;
  AcquireMutex(PowerLock);
  if Awake then
  begin
    ParkRps(Gpu);
    ParkRc6(Gpu);
    ReleaseIntelForcewake(Gpu);
    Awake := False;
  end;
  BootHeld := False;
  ReleaseMutex(PowerLock);
end;

procedure ResumeIntelGtPower(Gpu: PIntelGpu);
begin
  if not GtPowerReady then
  begin
    ReleaseIntelForcewake(Gpu);
    Exit;
  end;
  AcquireMutex(PowerLock);
  if Rc6Enabled then
    EnableRc6(Gpu);
  if RpsEnabled then
  begin
    RpsEnabled := False;
    EnableRps(Gpu);
  end;
  Awake := True;
  LastBusy := ClockNanoseconds;
  UnparkRc6(Gpu);
  UnparkRps(Gpu);
  ReleaseMutex(PowerLock);
end;

function IntelGtFrequency(Gpu: PIntelGpu; Which: LongWord): LongWord;
begin
  Result := 0;
  case Which of
    GtFrequencyActual: Result := ActualMegahertz(Gpu);
    GtFrequencyRequested: Result := RpsMegahertz(Rps.Last);
    GtFrequencyMinimum: Result := RpsMegahertz(Rps.MinimumSoft);
    GtFrequencyMaximum: Result := RpsMegahertz(Rps.MaximumSoft);
    GtFrequencyRp0: Result := RpsMegahertz(Rps.Rp0);
    GtFrequencyRpn: Result := RpsMegahertz(Rps.Rpn);
    GtFrequencyRp1: Result := RpsMegahertz(Rps.Rp1);
    GtRc6ResidencyMilliseconds:
      { 1.28 us units. }
      Result := LongWord((QWord(IntelRead32(Gpu^.Mmio, Gen6GtGfxRc6)) * 128) div 100000);
  end;
end;

end.
