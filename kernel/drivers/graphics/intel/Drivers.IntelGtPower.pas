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
  - RC6 (render standby), Drivers.IntelRc6: gen11_rc6_enable's or, on
    Gen9 LP, gen9_rc6_enable's program once the firmware's setup checks
    out.
  - RPS (host-driven frequencies): the fuses' RP0/RP1/RPn (Gen9 LP's
    from BXT_RP_STATE_CAP, already in 16.67 MHz units), the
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
{ The resume in intel_gt_resume's order (forcewake held): RC6 sanitized
  first (intel_rc6_sanitize), RPS enabled after the GT's registers
  (intel_rps_enable), RC6 enabled after the engines (intel_rc6_enable;
  the BIOS's RC6 setup is not checked again), and the GT awake. }
procedure SanitizeIntelGtPowerForResume(Gpu: PIntelGpu);
procedure EnableIntelRpsForResume(Gpu: PIntelGpu);
procedure FinishIntelGtPowerResume(Gpu: PIntelGpu);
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
  Drivers.IntelRpsPolicy,
  Drivers.IntelGen9PowerMap,
  Drivers.IntelGen9Power,
  Drivers.IntelRc6;

const
  ParkDelayNanoseconds = 100 * 1000000;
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
  { GEN6_RP_MEDIA_TURBO, up to Gen9. }
  RpControlMediaTurbo = 1 shl 11;
  Gen6RpStateCap = $145998;
  Gen10FrequencyInfo = $145EF0;
  Gen12RpStat1CagfShift = 11;
  Gen12RpStat1CagfMask = $1FF;
  { Gen9 LP: BXT_RP_STATE_CAP, GEN6_RC_VIDEO_FREQ, GEN6_RPSTAT1's
    GEN9_CAGF (bits 31:23). }
  BroxtonRpStateCap = $138170;
  Gen6RcVideoFrequency = $A00C;
  Gen6RpStatus1 = $A01C;
  Gen9RpStat1CagfShift = 23;
  Gen9RpStat1CagfMask = $1FF;

var
  PowerLock: TMutex;
  Rps: TIntelRps;
  RpsEnabled: Boolean;
  Rc6: TIntelRc6;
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
  if Gpu^.Facts.GraphicsVersion > 9 then
    Write32(Gpu, Gen6RpControl, RpControlValue)
  else
    Write32(Gpu, Gen6RpControl, RpControlValue or RpControlMediaTurbo);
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
var
  StateCap: LongWord;
begin
  if Gpu^.Facts.IsGen9LowPower then
  begin
    StateCap := IntelRead32(Gpu^.Mmio, BroxtonRpStateCap);
    DecodeGen9LowPowerRpsCaps(StateCap, Rps);
  end
  else
  begin
    StateCap := IntelRead32(Gpu^.Mmio, Gen6RpStateCap);
    DecodeRpsCaps(StateCap, IntelRead32(Gpu^.Mmio, Gen10FrequencyInfo), Rps);
  end;
  if (Rps.Rp0 = 0) or (Rps.Rpn = 0) then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite('RPS: the frequency fuses read 0x');
    DebugWriteHex(StateCap, 8);
    DebugWriteLine('; the GT stays at the firmware''s frequency');
    DebugEndMessage;
    Exit;
  end;
  ApplyRpsProfile(Rps, CurrentPowerProfile);
  AppliedProfile := CurrentPowerProfile;
  { gen9_rps_enable. }
  if Gpu^.Facts.GraphicsVersion = 9 then
    Write32(Gpu, Gen6RcVideoFrequency, RpsRequest(Rps.Rp1));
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
  if Gpu^.Facts.GraphicsVersion < 12 then
    Exit(RpsMegahertz(LongInt((IntelRead32(Gpu^.Mmio, Gen6RpStatus1) shr Gen9RpStat1CagfShift) and
      Gen9RpStat1CagfMask)));
  Result := RpsMegahertz(LongInt((IntelRead32(Gpu^.Mmio, Gen12RpStatus1) shr Gen12RpStat1CagfShift) and
    Gen12RpStat1CagfMask));
end;

{ __gt_unpark / __gt_park: the display's GT_IRQ domain (its interrupt
  path) held while awake, given back 100 ms after parking. }
procedure AcquireDisplayGtInterrupts(Gpu: PIntelGpu);
begin
  if Gpu^.Gen9.GtInterruptsHeld or not Gen9PowerReady(Gpu) then
    Exit;
  AcquireGen9Power(Gpu, Gen9DomainGtInterrupts);
  Gpu^.Gen9.GtInterruptsHeld := True;
end;

procedure ReleaseDisplayGtInterrupts(Gpu: PIntelGpu);
begin
  if not Gpu^.Gen9.GtInterruptsHeld then
    Exit;
  Gpu^.Gen9.GtInterruptsHeld := False;
  ReleaseGen9PowerLater(Gpu, Gen9DomainGtInterrupts);
end;

procedure StartIntelGtPower(Gpu: PIntelGpu);
var
  Megahertz: LongWord;
begin
  InitializeMutex(PowerLock);
  HoldForever := Gpu^.ForcewakeHeldForGood;
  if Gpu^.Rc6Allowed then
    EnableIntelRc6(Gpu, Rc6)
  else
    Log('intel.rc6=off: no render standby');
  if Gpu^.RpsAllowed then
    EnableRps(Gpu)
  else
    Log('intel.rps=off: the GT stays at the firmware''s frequency');
  Megahertz := ActualMegahertz(Gpu);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('GT power: RC6 ');
  if Rc6.Enabled and (Rc6.BusyControl = 0) then
    DebugWrite('on when parked (the RC6 context workaround)')
  else if Rc6.Enabled then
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
  DebugWriteDecimal(Megahertz);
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
  AcquireDisplayGtInterrupts(Gpu);
  UnparkIntelRc6(Gpu, Rc6);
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
      AcquireDisplayGtInterrupts(Gpu);
      UnparkIntelRc6(Gpu, Rc6);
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
    ParkIntelRc6(Gpu, Rc6);
    ReleaseIntelForcewake(Gpu);
    ReleaseDisplayGtInterrupts(Gpu);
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
    ParkIntelRc6(Gpu, Rc6);
    ReleaseDisplayGtInterrupts(Gpu);
    { intel_gt_suspend_late: RC6 and RPS off (forcewake still held). }
    if Gpu^.Facts.IsGen9LowPower then
    begin
      DisableIntelRc6(Gpu, Rc6);
      if RpsEnabled then
      begin
        { gen6_rps_disable after rps_disable_interrupts. }
        SetIntelPmInterrupts(Gpu, 0);
        Write32(Gpu, Gen6PmInterruptMask, $FFFFFFFF);
        Write32(Gpu, Gen6RpControl, 0);
        Rps.PowerMode := -1;
      end;
    end;
    ReleaseIntelForcewake(Gpu);
    Awake := False;
  end;
  BootHeld := False;
  ReleaseMutex(PowerLock);
end;

procedure SanitizeIntelGtPowerForResume(Gpu: PIntelGpu);
begin
  if not GtPowerReady then
    Exit;
  AcquireMutex(PowerLock);
  SanitizeIntelRc6(Gpu, Rc6);
  ReleaseMutex(PowerLock);
end;

procedure EnableIntelRpsForResume(Gpu: PIntelGpu);
begin
  if not GtPowerReady then
    Exit;
  AcquireMutex(PowerLock);
  if RpsEnabled then
  begin
    RpsEnabled := False;
    EnableRps(Gpu);
  end;
  ReleaseMutex(PowerLock);
end;

procedure FinishIntelGtPowerResume(Gpu: PIntelGpu);
begin
  if not GtPowerReady then
  begin
    ReleaseIntelForcewake(Gpu);
    Exit;
  end;
  AcquireMutex(PowerLock);
  if Rc6.Supported then
    EnableIntelRc6(Gpu, Rc6);
  Awake := True;
  LastBusy := ClockNanoseconds;
  AcquireDisplayGtInterrupts(Gpu);
  UnparkIntelRc6(Gpu, Rc6);
  UnparkRps(Gpu);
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
  if Rc6.Enabled then
    EnableIntelRc6(Gpu, Rc6);
  if RpsEnabled then
  begin
    RpsEnabled := False;
    EnableRps(Gpu);
  end;
  Awake := True;
  LastBusy := ClockNanoseconds;
  UnparkIntelRc6(Gpu, Rc6);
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
