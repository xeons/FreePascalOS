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
  Suspend to RAM on the Intel GPU (docs/architecture/intel-graphics.md, "Power";
  docs/Architecture.md, "Suspend to RAM"): S3 turns the GPU off, only
  memory keeps its contents.

  Suspending: the engines are waited idle (a second), the GT parked, the
  GGTT's entries kept (they are rewritten after waking, as i915's
  ggtt resume does), the display's registers of every lit pipe saved,
  the interrupts quieted.

  Waking, the GT is brought back as at boot: forcewake, the workarounds,
  the PAT and MOCS, every started engine restarted with its workarounds
  (contexts keep their saved images), the interrupts, RC6 and RPS. The
  display is brought back by replaying what was saved, in the enable
  order - power wells, CDCLK's PLL and CDCLK_CTL, the DPLLs, the clock
  routing, the DDI buffer, the transcoder's timings and M/N, the link
  (fast link training for an eDP panel that allows training without AUX
  handshakes; otherwise the pattern sequence without the sink's
  adjustments), the transcoder, the plane - then the KMS core recommits.
  This is a best effort until full modesetting is written: the combo
  PHY's calibration and the sink-guided link training are not done, so
  the log says what was replayed and whether the transcoder came back.

  Gen9 LP replays nothing: its display goes dark through the mode set,
  the display core is uninitialized and put in DC9
  (Drivers.IntelGen9Suspend), and waking it is initialized again, the
  GT reset and restarted in Linux's order (Drivers.IntelGtResume), and
  the KMS core's recommit lights the pipes through the mode set
  (docs/architecture/intel-graphics-gen9.md, "Display power wells, DC
  states and suspend").
}
unit Drivers.IntelSuspend;

{$mode objfpc}

interface

uses
  Graphics.Types;

{ The driver operations. }
procedure SuspendIntelGpu(Device: PGraphicsDevice);
procedure ResumeIntelGpu(Device: PGraphicsDevice);

implementation

uses
  Drivers.IntelTypecDisplay,
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Scheduler,
  Debug.Output,
  Drivers.IntelGpuState,
  Drivers.IntelMmio,
  Drivers.IntelRegisters,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelGgtt,
  Drivers.IntelForcewake,
  Drivers.IntelInterrupts,
  Drivers.IntelPowerWells,
  Drivers.IntelEngineTypes,
  Drivers.IntelEngines,
  Drivers.IntelExeclists,
  Drivers.IntelWorkarounds,
  Drivers.IntelGtPower,
  Drivers.IntelAux,
  Drivers.IntelGtStart,
  Drivers.IntelGtResume,
  Drivers.IntelGen9Suspend,
  Drivers.IntelVbt;

const
  IdleWaitMilliseconds = 1000;
  CdclkControl = $46000;
  CdclkPllEnable = $46070;
  CdclkPllEnableBit = LongWord(1) shl 31;
  CdclkPllLock = 1 shl 30;
  CdclkRatioMask = $FF;
  DpllEnable: array[0..1] of LongWord = ($46010, $46014);
  DpllConfiguration0: array[0..1] of LongWord = ($164284, $16428C);
  DpllConfiguration1: array[0..1] of LongWord = ($164288, $164290);
  PllEnableBit = LongWord(1) shl 31;
  PllLock = 1 shl 30;
  PllPowerEnable = 1 shl 27;
  PllPowerState = 1 shl 26;
  DpclkaConfiguration = $164280;
  DpTransportControl = $60540;
  DpTransportPatternMask = 7 shl 8;
  DpTransportPattern1 = 0 shl 8;
  DpTransportPattern2 = 1 shl 8;
  DpTransportNormal = 3 shl 8;
  PanelPowerControl = $C7204;
  PanelPowerStatus = $C7200;
  PanelPowerOn = LongWord(1) shl 31;
  PanelPowerUnlock = LongWord($ABCD) shl 16;
  WaitMicroseconds = 50000;
  DpcdNoAuxHandshake = $40;

type
  TSavedPipe = record
    Lit: Boolean;
    Port: LongInt;
    FastTraining: Boolean;
    Timings: array[0..6] of LongWord;
    DataM: LongWord;
    DataN: LongWord;
    LinkM: LongWord;
    LinkN: LongWord;
    DdiFunction: LongWord;
    TransportControl: LongWord;
    DdiBuffer: LongWord;
    PipeMisc: LongWord;
    TranscoderConfiguration: LongWord;
    PlaneControl: LongWord;
    PlaneStride: LongWord;
    PlaneSize: LongWord;
    PlaneSurface: LongWord;
    PlaneBuffer: LongWord;
    PlaneWatermarks: array[0..7] of LongWord;
  end;

var
  SavedGgtt: PQWord;
  SavedGgttCount: QWord;
  SavedPipes: array[0..MaximumIntelPipes - 1] of TSavedPipe;
  SavedCdclk: LongWord;
  SavedCdclkPll: LongWord;
  SavedDpll: array[0..1] of record
    Enable: LongWord;
    Configuration0: LongWord;
    Configuration1: LongWord;
  end;
  SavedDpclka: LongWord;
  SavedPanelPower: LongWord;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function Read32(Gpu: PIntelGpu; Offset: LongWord): LongWord;
begin
  Result := IntelRead32(Gpu^.Mmio, Offset);
end;

procedure Write32(Gpu: PIntelGpu; Offset, Value: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Offset, Value);
end;

const
  TimingRegisters: array[0..6] of LongWord = (TranscoderHtotal, TranscoderHblank, TranscoderHsync, TranscoderVtotal,
    TranscoderVblank, TranscoderVsync, PipeSourceSize);

procedure SavePipe(Gpu: PIntelGpu; Pipe: LongInt);
var
  Saved: ^TSavedPipe;
  Index: LongInt;
  Child: PIntelVbtChild;
  Caps: array[0..3] of Byte;
begin
  Saved := @SavedPipes[Pipe];
  Saved^.Lit := (Read32(Gpu, PipeRegister(TranscoderConfiguration, Pipe)) and TranscoderEnable) <> 0;
  if not Saved^.Lit then
    Exit;
  Saved^.Port := Gpu^.Pipes[Pipe].Readout.Port;
  for Index := 0 to High(TimingRegisters) do
    Saved^.Timings[Index] := Read32(Gpu, TranscoderRegister(TimingRegisters[Index], Pipe));
  Saved^.DataM := Read32(Gpu, TranscoderRegister(TranscoderDataM1, Pipe));
  Saved^.DataN := Read32(Gpu, TranscoderRegister(TranscoderDataN1, Pipe));
  Saved^.LinkM := Read32(Gpu, TranscoderRegister(TranscoderLinkM1, Pipe));
  Saved^.LinkN := Read32(Gpu, TranscoderRegister(TranscoderLinkN1, Pipe));
  Saved^.DdiFunction := Read32(Gpu, TranscoderRegister(TranscoderDdiFunctionControl, Pipe));
  Saved^.TransportControl := Read32(Gpu, TranscoderRegister(DpTransportControl, Pipe));
  Saved^.DdiBuffer := Read32(Gpu, PortRegister(DdiBufferControl, Saved^.Port));
  Saved^.PipeMisc := Read32(Gpu, PipeRegister(PipeMiscellaneous, Pipe));
  Saved^.TranscoderConfiguration := Read32(Gpu, PipeRegister(TranscoderConfiguration, Pipe));
  Saved^.PlaneControl := Read32(Gpu, PlaneRegister(PlaneControl, Pipe, 0));
  Saved^.PlaneStride := Read32(Gpu, PlaneRegister(PlaneStride, Pipe, 0));
  Saved^.PlaneSize := Read32(Gpu, PlaneRegister(PlaneSize, Pipe, 0));
  Saved^.PlaneSurface := Read32(Gpu, PlaneRegister(PlaneSurface, Pipe, 0));
  Saved^.PlaneBuffer := Read32(Gpu, PlaneRegister(PlaneBufferConfiguration, Pipe, 0));
  for Index := 0 to 7 do
    Saved^.PlaneWatermarks[Index] := Read32(Gpu, PlaneRegister(PlaneWatermark0, Pipe, 0) + LongWord(Index) * 4);
  { An eDP panel that trains without AUX handshakes (DPCD 003h bit 6). }
  Saved^.FastTraining := False;
  Child := FindVbtChildOfPort(Gpu^.Vbt, Saved^.Port);
  if (Child <> nil) and Child^.IsEdp and (Child^.AuxChannel = $40) and ReadIntelDpcd(Gpu, 0, 0, @Caps[0], 4) then
    Saved^.FastTraining := (Caps[3] and DpcdNoAuxHandshake) <> 0;
end;

procedure SaveDisplay(Gpu: PIntelGpu);
var
  Pipe: LongInt;
  Index: LongInt;
begin
  SavedCdclk := Read32(Gpu, CdclkControl);
  SavedCdclkPll := Read32(Gpu, CdclkPllEnable);
  for Index := 0 to 1 do
  begin
    SavedDpll[Index].Enable := Read32(Gpu, DpllEnable[Index]);
    SavedDpll[Index].Configuration0 := Read32(Gpu, DpllConfiguration0[Index]);
    SavedDpll[Index].Configuration1 := Read32(Gpu, DpllConfiguration1[Index]);
  end;
  SavedDpclka := Read32(Gpu, DpclkaConfiguration);
  SavedPanelPower := Read32(Gpu, PanelPowerControl);
  for Pipe := 0 to MaximumIntelPipes - 1 do
    SavePipe(Gpu, Pipe);
end;

procedure SaveGgtt(Gpu: PIntelGpu);
var
  Index: QWord;
begin
  SavedGgttCount := Gpu^.Ggtt.EntryCount;
  SavedGgtt := AllocateKernelMemory(SavedGgttCount * SizeOf(QWord));
  if SavedGgtt = nil then
  begin
    Log('suspend: no memory to keep the GGTT''s entries (they will be lost)');
    Exit;
  end;
  for Index := 1 to SavedGgttCount do
    SavedGgtt[Index - 1] := Gpu^.Ggtt.Entries[Index - 1];
end;

procedure RestoreGgtt(Gpu: PIntelGpu);
var
  Index: QWord;
begin
  if SavedGgtt = nil then
    Exit;
  for Index := 1 to SavedGgttCount do
    Gpu^.Ggtt.Entries[Index - 1] := SavedGgtt[Index - 1];
  InvalidateIntelGgtt(Gpu);
  FreeKernelMemory(SavedGgtt);
  SavedGgtt := nil;
end;

procedure SuspendIntelGpu(Device: PGraphicsDevice);
var
  Gpu: PIntelGpu;
  Index: LongInt;
begin
  Gpu := IntelGpuOf(Device);
  if Gpu^.Facts.IsGen9LowPower then
    PrepareGen9DisplaySuspend(Gpu)
  else
    SuspendIntelTypec(Gpu);
  if Gpu^.GtStarted then
    for Index := 0 to MaximumIntelEngines - 1 do
      if Gpu^.Engines[Index].Started and not WaitForIntelEngineIdle(@Gpu^.Engines[Index], IdleWaitMilliseconds) then
        Log('suspend: an engine was still busy after a second (its work may be lost)');
  SuspendIntelGtPower(Gpu);
  SaveGgtt(Gpu);
  if not Gpu^.Facts.IsGen9LowPower then
    SaveDisplay(Gpu);
  QuietIntelInterrupts(Gpu);
  if Gpu^.Facts.IsGen9LowPower then
  begin
    FinishGen9DisplaySuspend(Gpu);
    Log('suspend: GT parked (RC6 and RPS off), GGTT kept, display core in DC9');
  end
  else
    Log('suspend: GT parked, GGTT and display state kept');
end;

procedure ResumeGt(Gpu: PIntelGpu);
var
  Index: LongInt;
  Engine: PIntelEngine;
begin
  if not Gpu^.GtStarted then
    Exit;
  if not AcquireIntelForcewake(Gpu) then
  begin
    Log('resume: the GT would not wake: the engines stay off');
    Exit;
  end;
  ApplyGtWorkarounds(Gpu);
  ProgramPrivatePat(Gpu);
  ProgramMocs(Gpu);
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    RestartIntelEngine(Gpu, Engine);
    ApplyEngineWorkarounds(Gpu, Engine);
  end;
  EnableIntelRenderInterrupts(Gpu, IntelEngineInterruptBits(Gpu));
  if Gpu^.VideoEnginesAllowed then
    EnableIntelVideoInterrupts(Gpu, IntelEngineInterruptBits(Gpu), Gpu^.Engines[IntelEngineVideo0Index].Started,
      Gpu^.Engines[IntelEngineVideo2Index].Started, Gpu^.Engines[IntelEngineVideoEnhancementIndex].Started);
  { The GT power state as at boot (this forcewake hold becomes the awake
    GT's). }
  ResumeIntelGtPower(Gpu);
  Log('resume: GT restarted (workarounds, PAT, MOCS, engines, RC6, RPS)');
end;

function EnablePll(Gpu: PIntelGpu; Index: LongInt): Boolean;
begin
  Write32(Gpu, DpllEnable[Index], PllPowerEnable);
  if not IntelSpinFor(Gpu^.Mmio, DpllEnable[Index], PllPowerState, PllPowerState, WaitMicroseconds) then
    Exit(False);
  Write32(Gpu, DpllConfiguration0[Index], SavedDpll[Index].Configuration0);
  Write32(Gpu, DpllConfiguration1[Index], SavedDpll[Index].Configuration1);
  Read32(Gpu, DpllConfiguration1[Index]);
  Write32(Gpu, DpllEnable[Index], PllPowerEnable or PllEnableBit);
  Result := IntelSpinFor(Gpu^.Mmio, DpllEnable[Index], PllLock, PllLock, WaitMicroseconds);
end;

function ReplayPipe(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
var
  Saved: ^TSavedPipe;
  Index: LongInt;
  Transport: LongWord;
begin
  Saved := @SavedPipes[Pipe];
  for Index := 0 to High(TimingRegisters) do
    Write32(Gpu, TranscoderRegister(TimingRegisters[Index], Pipe), Saved^.Timings[Index]);
  Write32(Gpu, TranscoderRegister(TranscoderDataM1, Pipe), Saved^.DataM);
  Write32(Gpu, TranscoderRegister(TranscoderDataN1, Pipe), Saved^.DataN);
  Write32(Gpu, TranscoderRegister(TranscoderLinkM1, Pipe), Saved^.LinkM);
  Write32(Gpu, TranscoderRegister(TranscoderLinkN1, Pipe), Saved^.LinkN);
  Write32(Gpu, PipeRegister(PipeMiscellaneous, Pipe), Saved^.PipeMisc);
  { The link: TPS1, the buffer on, TPS2, normal (the eDP fast link
    training timings: 500 us each). }
  Transport := Saved^.TransportControl and not LongWord(DpTransportPatternMask);
  Write32(Gpu, TranscoderRegister(DpTransportControl, Pipe), Transport or DpTransportPattern1);
  Write32(Gpu, PortRegister(DdiBufferControl, Saved^.Port), Saved^.DdiBuffer);
  IntelDelayMicroseconds(600);
  Write32(Gpu, TranscoderRegister(DpTransportControl, Pipe), Transport or DpTransportPattern2);
  IntelDelayMicroseconds(600);
  Write32(Gpu, TranscoderRegister(TranscoderDdiFunctionControl, Pipe), Saved^.DdiFunction);
  Write32(Gpu, PipeRegister(TranscoderConfiguration, Pipe), Saved^.TranscoderConfiguration);
  Result := IntelSpinFor(Gpu^.Mmio, PipeRegister(TranscoderConfiguration, Pipe), TranscoderStateEnabled,
    TranscoderStateEnabled, WaitMicroseconds);
  Write32(Gpu, TranscoderRegister(DpTransportControl, Pipe), Transport or DpTransportNormal);
  Write32(Gpu, PlaneRegister(PlaneBufferConfiguration, Pipe, 0), Saved^.PlaneBuffer);
  for Index := 0 to 7 do
    Write32(Gpu, PlaneRegister(PlaneWatermark0, Pipe, 0) + LongWord(Index) * 4, Saved^.PlaneWatermarks[Index]);
  Write32(Gpu, PlaneRegister(PlaneStride, Pipe, 0), Saved^.PlaneStride);
  Write32(Gpu, PlaneRegister(PlaneSize, Pipe, 0), Saved^.PlaneSize);
  Write32(Gpu, PlaneRegister(PlaneControl, Pipe, 0), Saved^.PlaneControl);
  Write32(Gpu, PlaneRegister(PlaneSurface, Pipe, 0), Saved^.PlaneSurface);
end;

procedure ResumeDisplay(Gpu: PIntelGpu);
var
  Index: LongInt;
  Pipe: LongInt;
begin
  if not KeepFirmwarePowerWells(Gpu) then
    Log('resume: a display power well did not come on');
  { CDCLK: its PLL at the saved ratio, then CDCLK_CTL. }
  if (SavedCdclkPll and CdclkPllEnableBit) <> 0 then
  begin
    Write32(Gpu, CdclkPllEnable, SavedCdclkPll and CdclkRatioMask);
    Write32(Gpu, CdclkPllEnable, (SavedCdclkPll and CdclkRatioMask) or CdclkPllEnableBit);
    if not IntelSpinFor(Gpu^.Mmio, CdclkPllEnable, CdclkPllLock, CdclkPllLock, WaitMicroseconds) then
      Log('resume: the CDCLK PLL did not lock');
    Write32(Gpu, CdclkControl, SavedCdclk);
  end;
  for Index := 0 to 1 do
    if ((SavedDpll[Index].Enable and PllEnableBit) <> 0) and not EnablePll(Gpu, Index) then
      Log('resume: a DPLL did not lock');
  Write32(Gpu, DpclkaConfiguration, SavedDpclka);
  { The panel's power as it was. }
  Write32(Gpu, PanelPowerControl, PanelPowerUnlock or (SavedPanelPower and $FFFF));
  IntelSleepFor(Gpu^.Mmio, PanelPowerStatus, PanelPowerOn, SavedPanelPower and PanelPowerOn, 500);
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    if not SavedPipes[Pipe].Lit then
      Continue;
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite('resume: pipe ');
    DebugWrite(PipeLetter(Pipe));
    if ReplayPipe(Gpu, Pipe) then
      DebugWrite(' replayed, the transcoder runs')
    else
      DebugWrite(' replayed, but the transcoder did not start (full modesetting is needed)');
    if SavedPipes[Pipe].FastTraining then
      DebugWriteLine(' (panel allows fast link training)')
    else
      DebugWriteLine(' (the panel wants AUX-guided training: the picture may stay dark)');
    DebugEndMessage;
  end;
end;

procedure ResumeIntelGpu(Device: PGraphicsDevice);
var
  Gpu: PIntelGpu;
begin
  Gpu := IntelGpuOf(Device);
  if Gpu^.Facts.IsGen9LowPower then
  begin
    BeginGen9DisplayResume(Gpu);
    RestoreGgtt(Gpu);
    ReenableIntelInterrupts(Gpu);
    ResumeIntelGen9Gt(Gpu);
    FinishGen9DisplayResume(Gpu);
    Exit;
  end;
  RestoreGgtt(Gpu);
  ResumeDisplay(Gpu);
  ReenableIntelInterrupts(Gpu);
  ResumeIntelTypec(Gpu);
  ResumeGt(Gpu);
end;

end.
