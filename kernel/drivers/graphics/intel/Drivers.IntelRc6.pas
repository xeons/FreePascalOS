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

  RC6 follows Linux's drivers/gpu/drm/i915/gt/intel_rc6.c
  (gen11_rc6_enable, gen9_rc6_enable, bxt_check_bios_rc6_setup,
  rc6_supported, pctx_corrupted, intel_rc6_enable, intel_rc6_park,
  intel_rc6_unpark, __intel_rc6_disable) and gem/i915_gem_stolen.c
  (chv_get_stolen_reserved, init_reserved_stolen), with the values of
  gt/intel_gt_regs.h and i915_reg.h:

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
  RC6, render standby (docs/architecture/intel-graphics.md, "Power";
  intel-graphics-gen9.md, "The GT"): the GT's power context saved and the
  GT powered down when idle. Gen12 programs gen11_rc6_enable's timers and
  keeps the hardware timers on while busy. Gen9 LP first checks that the
  firmware set RC6 up (its context in the reserved part of stolen memory,
  the engines' idle wait, push bus, GFX pause and GPM control); then
  gen9_rc6_enable's timers; and, for the RC6 context corruption
  workaround, enters RC6 only when the GT parks (the busy control is 0),
  and gives RC6 up for good if the power context reads lost
  (GEN8_RC6_CTX_INFO 0). Called with the GT awake.
}
unit Drivers.IntelRc6;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

type
  TIntelRc6 = record
    Enabled: Boolean;
    { RC6 asked for directly when parked (the control includes
      RC6_ENABLE). }
    Manual: Boolean;
    { Gen9 (NEEDS_RC6_CTX_CORRUPTION_WA): the power context checked. }
    CheckContext: Boolean;
    { GEN6_RC_CONTROL while busy. }
    BusyControl: LongWord;
  end;

{ chv_get_stolen_reserved: the reserved part of stolen memory from
  GEN6_STOLEN_RESERVED (False: none). }
function DecodeGen9StolenReserved(Value: LongWord; out Base, Size: QWord): Boolean;
{ bxt_check_bios_rc6_setup's context check: the context base (a page
  assumed) inside the reserved range. }
function Gen9Rc6ContextPlaced(ContextBase: LongWord; ReservedBase, ReservedSize: QWord): Boolean;

{ RC6 programmed and on (with its log lines); Rc6.Enabled says whether. }
procedure EnableIntelRc6(Gpu: PIntelGpu; var Rc6: TIntelRc6);
procedure ParkIntelRc6(Gpu: PIntelGpu; var Rc6: TIntelRc6);
procedure UnparkIntelRc6(Gpu: PIntelGpu; const Rc6: TIntelRc6);

implementation

uses
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelEngineTypes,
  Drivers.IntelEngineRegisters;

const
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
  { bxt_check_bios_rc6_setup. }
  Rc6Location = $D40;
  Rc6ContextInDram = 1 shl 0;
  Rc6ContextBase = $D48;
  Rc6ContextBaseMask = $FFFFFFF0;
  IdleTimeMask = $FFFFF;
  Gen8PushbusControl = $A248;
  Gen8PushbusEnable = $A250;
  Gen8PushbusShift = $A25C;
  Gen6GfxPause = $A000;
  Gen8MiscControl0 = $A180;
  Gen8Rc6ContextInfo = $8504;
  Gen6StolenReserved = $1082C0;
  StolenReservedEnable = 1 shl 0;
  StolenReservedAddressMask = LongWord($FFF) shl 20;
  StolenReservedSizeShift = 7;
  StolenReservedSizeMask = $3;
  PageBytes = 4096;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

function DecodeGen9StolenReserved(Value: LongWord; out Base, Size: QWord): Boolean;
begin
  Base := 0;
  Size := 0;
  Result := (Value and StolenReservedEnable) <> 0;
  if not Result then
    Exit;
  Base := Value and StolenReservedAddressMask;
  Size := QWord(1024 * 1024) shl ((Value shr StolenReservedSizeShift) and StolenReservedSizeMask);
end;

function Gen9Rc6ContextPlaced(ContextBase: LongWord; ReservedBase, ReservedSize: QWord): Boolean;
begin
  { resource end is start + size - 1. }
  Result := (ReservedSize <> 0) and (ContextBase >= ReservedBase) and
    (QWord(ContextBase) + PageBytes < ReservedBase + ReservedSize - 1);
end;

{ bxt_check_bios_rc6_setup, the reads first and the log after. }
function FirmwareSetRc6Up(Gpu: PIntelGpu): Boolean;
var
  Location: LongWord;
  ContextBase: LongWord;
  Reserved: LongWord;
  ReservedBase: QWord;
  ReservedSize: QWord;
  IdleWaits: Boolean;
  Pushbus: Boolean;
  Pause: LongWord;
  GpmControl: LongWord;
  Placed: Boolean;
begin
  Location := IntelRead32(Gpu^.Mmio, Rc6Location);
  ContextBase := IntelRead32(Gpu^.Mmio, Rc6ContextBase) and Rc6ContextBaseMask;
  Reserved := IntelRead32(Gpu^.Mmio, Gen6StolenReserved);
  IdleWaits := ((IntelRead32(Gpu^.Mmio, RenderEngineBase + RingMaxIdle) and IdleTimeMask) > 1) and
    ((IntelRead32(Gpu^.Mmio, Gen9Video0EngineBase + RingMaxIdle) and IdleTimeMask) > 1) and
    ((IntelRead32(Gpu^.Mmio, CopyEngineBase + RingMaxIdle) and IdleTimeMask) > 1) and
    ((IntelRead32(Gpu^.Mmio, Gen9VideoEnhancement0EngineBase + RingMaxIdle) and IdleTimeMask) > 1);
  Pushbus := (IntelRead32(Gpu^.Mmio, Gen8PushbusControl) <> 0) and (IntelRead32(Gpu^.Mmio, Gen8PushbusEnable) <> 0) and
    (IntelRead32(Gpu^.Mmio, Gen8PushbusShift) <> 0);
  Pause := IntelRead32(Gpu^.Mmio, Gen6GfxPause);
  GpmControl := IntelRead32(Gpu^.Mmio, Gen8MiscControl0);
  { init_reserved_stolen: the reserved range must lie inside stolen
    memory (otherwise it is taken as empty). }
  Placed := DecodeGen9StolenReserved(Reserved, ReservedBase, ReservedSize) and
    (ReservedBase >= Gpu^.Stolen.Base) and (ReservedBase + ReservedSize <= Gpu^.Stolen.Base + Gpu^.Stolen.Size);
  Placed := Placed and Gen9Rc6ContextPlaced(ContextBase, ReservedBase, ReservedSize);
  Result := ((Location and Rc6ContextInDram) <> 0) and Placed and IdleWaits and Pushbus and (Pause <> 0) and
    (GpmControl <> 0);
  if Result then
    Exit;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('RC6 and powersaving disabled by BIOS:');
  if (Location and Rc6ContextInDram) = 0 then
    DebugWrite(' RC6 base location not set');
  if not Placed then
  begin
    DebugWrite(' RC6 base 0x');
    DebugWriteHex(ContextBase, 8);
    DebugWrite(' not in reserved stolen (0x');
    DebugWriteHex(Reserved, 8);
    DebugWrite(')');
  end;
  if not IdleWaits then
    DebugWrite(' engine idle waits not set');
  if not Pushbus then
    DebugWrite(' pushbus not set');
  if Pause = 0 then
    DebugWrite(' GFX pause not set');
  if GpmControl = 0 then
    DebugWrite(' GPM control not set');
  DebugWriteLine('');
  DebugEndMessage;
end;

{ __intel_rc6_disable. }
procedure DisableRc6(Gpu: PIntelGpu);
begin
  IntelWrite32(Gpu^.Mmio, Gen9PgEnable, 0);
  IntelWrite32(Gpu^.Mmio, Gen6RcControl, 0);
  IntelWrite32(Gpu^.Mmio, Gen6RcState, 0);
end;

procedure WriteMaxIdle(Gpu: PIntelGpu);
var
  Index: LongInt;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
    if Gpu^.Engines[Index].Present then
      IntelWrite32(Gpu^.Mmio, Gpu^.Engines[Index].Base + RingMaxIdle, 10);
end;

procedure EnableGen11Rc6(Gpu: PIntelGpu; var Rc6: TIntelRc6);
var
  PowerGating: LongWord;
begin
  IntelWrite32(Gpu^.Mmio, Gen6Rc6WakeRateLimit, (54 shl 16) or 85);
  IntelWrite32(Gpu^.Mmio, Gen10MediaWakeRateLimit, 150);
  { 125000 x 1280 ns = 160 ms; 25 x 1280 ns. }
  IntelWrite32(Gpu^.Mmio, Gen6RcEvaluationInterval, 125000);
  IntelWrite32(Gpu^.Mmio, Gen6RcIdleHysteresis, 25);
  WriteMaxIdle(Gpu);
  IntelWrite32(Gpu^.Mmio, GucMaxIdleCount, $A);
  IntelWrite32(Gpu^.Mmio, Gen6RcSleep, 0);
  IntelWrite32(Gpu^.Mmio, Gen6Rc6Threshold, 50000);
  IntelWrite32(Gpu^.Mmio, Gen9MediaPgIdleHysteresis, 60);
  IntelWrite32(Gpu^.Mmio, Gen9RenderPgIdleHysteresis, 60);
  PowerGating := PgRenderEnable or PgMediaEnable or PgMediaSamplerEnable;
  { VDN_HCP/MFX_POWERGATE_ENABLE(n) for the video boxes present. }
  if Gpu^.Engines[IntelEngineVideo0Index].Present then
    PowerGating := PowerGating or (1 shl 3) or (1 shl 4);
  if Gpu^.Engines[IntelEngineVideo2Index].Present then
    PowerGating := PowerGating or (1 shl 7) or (1 shl 8);
  IntelWrite32(Gpu^.Mmio, Gen9PgEnable, PowerGating);
  Rc6.BusyControl := RcControlHwEnable or RcControlRc6Enable or RcControlEiMode1;
end;

procedure EnableGen9Rc6(Gpu: PIntelGpu; var Rc6: TIntelRc6);
begin
  IntelWrite32(Gpu^.Mmio, Gen6Rc6WakeRateLimit, 54 shl 16);
  IntelWrite32(Gpu^.Mmio, Gen6RcEvaluationInterval, 125000);
  IntelWrite32(Gpu^.Mmio, Gen6RcIdleHysteresis, 25);
  WriteMaxIdle(Gpu);
  IntelWrite32(Gpu^.Mmio, GucMaxIdleCount, $A);
  IntelWrite32(Gpu^.Mmio, Gen6RcSleep, 0);
  { Broxton's wake-up latency is about 100 us: 250 x 1280 ns. }
  IntelWrite32(Gpu^.Mmio, Gen9MediaPgIdleHysteresis, 250);
  IntelWrite32(Gpu^.Mmio, Gen9RenderPgIdleHysteresis, 250);
  { 37.5 of each 125 ms. }
  IntelWrite32(Gpu^.Mmio, Gen6Rc6Threshold, 37500);
  Rc6.BusyControl := RcControlHwEnable or RcControlRc6Enable or RcControlEiMode1;
  IntelWrite32(Gpu^.Mmio, Gen9PgEnable, PgRenderEnable or PgMediaEnable);
end;

function ContextCorrupted(Gpu: PIntelGpu; const Rc6: TIntelRc6): Boolean;
begin
  Result := Rc6.CheckContext and (IntelRead32(Gpu^.Mmio, Gen8Rc6ContextInfo) = 0);
end;

procedure EnableIntelRc6(Gpu: PIntelGpu; var Rc6: TIntelRc6);
var
  Corrupted: Boolean;
begin
  Rc6.Enabled := False;
  Rc6.CheckContext := Gpu^.Facts.GraphicsVersion = 9;
  if Gpu^.Facts.IsGen9LowPower and not FirmwareSetRc6Up(Gpu) then
    Exit;
  { intel_rc6_init's sanitize: off before it is programmed. }
  DisableRc6(Gpu);
  if Gpu^.Facts.GraphicsVersion >= 11 then
    EnableGen11Rc6(Gpu, Rc6)
  else
    EnableGen9Rc6(Gpu, Rc6);
  Rc6.Manual := (Rc6.BusyControl and RcControlRc6Enable) <> 0;
  { NEEDS_RC6_CTX_CORRUPTION_WA: no hardware timers while busy. }
  if Rc6.CheckContext then
    Rc6.BusyControl := 0;
  Corrupted := ContextCorrupted(Gpu, Rc6);
  if Corrupted then
  begin
    Log('RC6 context corruption, disabling runtime power management');
    Exit;
  end;
  Rc6.Enabled := True;
end;

procedure ParkIntelRc6(Gpu: PIntelGpu; var Rc6: TIntelRc6);
begin
  if not Rc6.Enabled then
    Exit;
  if ContextCorrupted(Gpu, Rc6) then
  begin
    { intel_rc6_disable. }
    DisableRc6(Gpu);
    Rc6.Enabled := False;
    Log('RC6 context corruption, disabling runtime power management');
    Exit;
  end;
  if not Rc6.Manual then
    Exit;
  { The hardware timers off; straight to RC6. }
  IntelWrite32(Gpu^.Mmio, Gen6RcControl, RcControlRc6Enable);
  IntelWrite32(Gpu^.Mmio, Gen6RcState, Rc6Target shl RcSoftwareTargetShift);
end;

procedure UnparkIntelRc6(Gpu: PIntelGpu; const Rc6: TIntelRc6);
begin
  if Rc6.Enabled then
    IntelWrite32(Gpu^.Mmio, Gen6RcControl, Rc6.BusyControl);
end;

end.
