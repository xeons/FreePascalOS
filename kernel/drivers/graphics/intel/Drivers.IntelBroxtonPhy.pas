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

  The PHY and PLL programming follows Linux's drivers/gpu/drm/i915/
  display/intel_dpio_phy.c (bxt_dpio_phy_init, _bxt_dpio_phy_init,
  bxt_dpio_phy_uninit, bxt_dpio_phy_is_enabled, bxt_dpio_phy_verify_state,
  bxt_dpio_phy_set_signal_levels, bxt_dpio_phy_set_lane_optim_mask,
  bxt_dpio_phy_calc_lane_lat_optim_mask) and intel_dpll_mgr.c
  (bxt_ddi_pll_enable, bxt_ddi_pll_disable, bxt_ddi_pll_get_hw_state):

  Copyright 2006-2016 Intel Corporation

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
  Powering the DDI PHYs of Broxton and Gemini Lake, their voltage swing,
  and their port PLLs (docs/architecture/intel-graphics-gen9.md, "Mode
  setting"; the layout and the arithmetic are
  Drivers.IntelBroxtonPhyTables' and Drivers.IntelGen9Dpll's). A PHY is
  powered by the punit (BXT_P_CR_GT_DISP_PWRON), its registers answer
  once CL1CM_DW0's reserved bit reads 0, then the resistor offsets, the
  power gating and, on the PHYs without the resistor, PHY1's GRC are
  written, and COMMON_RESET_DIS takes it out of reset. A PHY already on
  with the expected state is left alone, as Linux does. Passive level
  (the waits sleep); the caller holds the display's power.
}
unit Drivers.IntelBroxtonPhy;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelGen9Dpll,
  Drivers.IntelBroxtonPhyTables;

type
  TBroxtonLaneLevels = array[0..3] of LongInt;

function BroxtonPhyEnabled(Gpu: PIntelGpu; Phy: LongInt): Boolean;
{ bxt_dpio_phy_init: Phy on (with its resistor's PHY on while the GRC is
  copied); False if a wait timed out. }
function InitBroxtonPhy(Gpu: PIntelGpu; Phy: LongInt): Boolean;
procedure UninitBroxtonPhy(Gpu: PIntelGpu; Phy: LongInt);
{ bxt_dpio_phy_set_signal_levels: Lanes lanes of Port at Levels' entries
  of Table. }
procedure SetBroxtonSignalLevels(Gpu: PIntelGpu; Port: LongInt; Table: PBroxtonSwingTable; Lanes: LongInt;
  const Levels: TBroxtonLaneLevels);
{ bxt_dpio_phy_calc_lane_lat_optim_mask and _set_lane_optim_mask. }
function BroxtonLaneOptimizationMask(Lanes: LongInt): LongWord;
procedure SetBroxtonLaneOptimization(Gpu: PIntelGpu; Port: LongInt; Mask: LongWord);
{ bxt_ddi_pll_enable: False if the PLL did not lock (or, on Gemini Lake,
  power up). }
function EnableBroxtonPortPll(Gpu: PIntelGpu; Port: LongInt; constref State: TBroxtonPllState): Boolean;
procedure DisableBroxtonPortPll(Gpu: PIntelGpu; Port: LongInt);
{ bxt_ddi_pll_get_hw_state: False if the port's PLL is off. }
function ReadBroxtonPortPll(Gpu: PIntelGpu; Port: LongInt; out State: TBroxtonPllState): Boolean;
{ The takeover's check of a lit port: its PHY's state and its PLL's port
  clock, logged ("port B: PHY0 on, PLL at 297000 kHz"). }
procedure LogBroxtonPort(Gpu: PIntelGpu; Port: LongInt);

implementation

uses
  Runtime.Memory,
  Debug.Output,
  Drivers.IntelPlatforms,
  Drivers.IntelMmio;

const
  PhyPowerGood = LongWord(1) shl 16;
  PhyReserved = LongWord(1) shl 7;
  IrefOffsetMask = LongWord($FF) shl 8;
  IrefOffsetValue = LongWord($E4) shl 8;
  Ocl1PowerDownEnable = LongWord(1) shl 23;
  Dw28OldoDynamicPowerDown = LongWord(1) shl 22;
  SuspendClockConfig = LongWord($3);
  Dw6OldoDynamicPowerDown = LongWord(1) shl 28;
  GrcDone = LongWord(1) shl 22;
  GrcCodeShift = 24;
  GrcCodeFastShift = 16;
  GrcCodeSlowShift = 8;
  GrcCodeMasks = LongWord($FFFFFF);
  GrcDisable = LongWord(1) shl 15;
  GrcReadyOverride = LongWord(1) shl 1;
  Tx2SwingCalculationInit = LongWord(1) shl 31;
  Tx1SwingCalculationInit = LongWord(1) shl 30;
  MarginMask = LongWord($FF) shl 16;
  MarginShift = 16;
  UniqueScaleMask = LongWord($FF) shl 8;
  UniqueScaleShift = 8;
  ScaleDcompMethod = LongWord(1) shl 26;
  DeEmphasisMask = LongWord($FF) shl 24;
  DeEmphasisShift = 24;
  LatencyOptimization = LongWord(1) shl 30;
  DccDelayRange2 = LongWord(1) shl 8;
  PortPllEnableBit = LongWord(1) shl 31;
  PortPllLock = LongWord(1) shl 30;
  PortPllReferenceSelect = LongWord(1) shl 27;
  PortPllPowerEnable = LongWord(1) shl 26;
  PortPllPowerState = LongWord(1) shl 25;
  PhyPowerOnWaitMilliseconds = 1;
  GrcWaitMilliseconds = 10;
  PllWaitMicroseconds = 200;

function IsGeminiLake(Gpu: PIntelGpu): Boolean;
begin
  Result := Gpu^.Facts.Platform = IntelPlatformGeminiLake;
end;

function Read(Gpu: PIntelGpu; Offset: LongWord): LongWord;
begin
  Result := IntelRead32(Gpu^.Mmio, Offset);
end;

procedure Write(Gpu: PIntelGpu; Offset, Value: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Offset, Value);
end;

procedure SetBits(Gpu: PIntelGpu; Offset, Bits: LongWord);
begin
  IntelModify32(Gpu^.Mmio, Offset, Bits, Bits);
end;

procedure ClearBits(Gpu: PIntelGpu; Offset, Bits: LongWord);
begin
  IntelModify32(Gpu^.Mmio, Offset, Bits, 0);
end;

function BroxtonPhyEnabled(Gpu: PIntelGpu; Phy: LongInt): Boolean;
var
  Info: TBroxtonPhyInfo;
begin
  Info := BroxtonPhyInfo(IsGeminiLake(Gpu), Phy);
  Result := ((Read(Gpu, BroxtonPhyPowerOn) and Info.PowerOnMask) <> 0) and
    ((Read(Gpu, BroxtonPhyRegister(Phy, PhyCl1cmDw0)) and (PhyPowerGood or PhyReserved)) = PhyPowerGood) and
    ((Read(Gpu, BroxtonPhyFamilyControl(Phy)) and BroxtonPhyCommonResetDisable) <> 0);
end;

function ReadGrc(Gpu: PIntelGpu; Phy: LongInt): LongWord;
begin
  Result := Read(Gpu, BroxtonPhyRegister(Phy, PhyRefDw6)) shr GrcCodeShift;
end;

function GrcCode(Grc: LongWord): LongWord;
begin
  Result := (Grc shl GrcCodeFastShift) or (Grc shl GrcCodeSlowShift) or Grc;
end;

function StateMatches(Gpu: PIntelGpu; Phy: LongInt): Boolean;
var
  Info: TBroxtonPhyInfo;
  Mask: LongWord;
begin
  Info := BroxtonPhyInfo(IsGeminiLake(Gpu), Phy);
  Mask := Ocl1PowerDownEnable or Dw28OldoDynamicPowerDown or SuspendClockConfig;
  Result := ((Read(Gpu, BroxtonPhyRegister(Phy, PhyCl1cmDw9)) and IrefOffsetMask) = IrefOffsetValue) and
    ((Read(Gpu, BroxtonPhyRegister(Phy, PhyCl1cmDw10)) and IrefOffsetMask) = IrefOffsetValue) and
    ((Read(Gpu, BroxtonPhyRegister(Phy, PhyCl1cmDw28)) and Mask) = Mask);
  if Info.DualChannel then
    Result := Result and
      ((Read(Gpu, BroxtonPhyRegister(Phy, PhyCl2cmDw6)) and Dw6OldoDynamicPowerDown) = Dw6OldoDynamicPowerDown);
  if Info.RcompPhy <> NoBroxtonRcompPhy then
  begin
    Result := Result and
      ((Read(Gpu, BroxtonPhyRegister(Phy, PhyRefDw6)) and GrcCodeMasks) = GrcCode(Gpu^.BroxtonPhyGrc)) and
      ((Read(Gpu, BroxtonPhyRegister(Phy, PhyRefDw8)) and (GrcDisable or GrcReadyOverride)) =
        (GrcDisable or GrcReadyOverride));
  end;
end;

function InitOnePhy(Gpu: PIntelGpu; Phy: LongInt): Boolean;
var
  Info: TBroxtonPhyInfo;
  Grc: LongWord;
begin
  Result := True;
  Info := BroxtonPhyInfo(IsGeminiLake(Gpu), Phy);
  if BroxtonPhyEnabled(Gpu, Phy) then
  begin
    if Info.RcompPhy <> NoBroxtonRcompPhy then
      Gpu^.BroxtonPhyGrc := ReadGrc(Gpu, Phy);
    if StateMatches(Gpu, Phy) then
      Exit;
  end;
  SetBits(Gpu, BroxtonPhyPowerOn, Info.PowerOnMask);
  if not IntelSleepFor(Gpu^.Mmio, BroxtonPhyRegister(Phy, PhyCl1cmDw0), PhyReserved or PhyPowerGood, PhyPowerGood,
     PhyPowerOnWaitMilliseconds + 1) then
    Result := False;
  IntelModify32(Gpu^.Mmio, BroxtonPhyRegister(Phy, PhyCl1cmDw9), IrefOffsetMask, IrefOffsetValue);
  IntelModify32(Gpu^.Mmio, BroxtonPhyRegister(Phy, PhyCl1cmDw10), IrefOffsetMask, IrefOffsetValue);
  SetBits(Gpu, BroxtonPhyRegister(Phy, PhyCl1cmDw28), Ocl1PowerDownEnable or Dw28OldoDynamicPowerDown or
    SuspendClockConfig);
  if Info.DualChannel then
    SetBits(Gpu, BroxtonPhyRegister(Phy, PhyCl2cmDw6), Dw6OldoDynamicPowerDown);
  if Info.RcompPhy <> NoBroxtonRcompPhy then
  begin
    if not IntelSleepFor(Gpu^.Mmio, BroxtonPhyRegister(Info.RcompPhy, PhyRefDw3), GrcDone, GrcDone,
       GrcWaitMilliseconds) then
      Result := False;
    { PHY0 (and Gemini Lake's PHY2) has no resistor: PHY1's calibrated
      value, automatic calibration off. }
    Grc := ReadGrc(Gpu, Info.RcompPhy);
    Gpu^.BroxtonPhyGrc := Grc;
    Write(Gpu, BroxtonPhyRegister(Phy, PhyRefDw6), GrcCode(Grc));
    SetBits(Gpu, BroxtonPhyRegister(Phy, PhyRefDw8), GrcDisable or GrcReadyOverride);
  end;
  if Info.ResetDelay <> 0 then
    IntelDelayMicroseconds(Info.ResetDelay);
  SetBits(Gpu, BroxtonPhyFamilyControl(Phy), BroxtonPhyCommonResetDisable);
end;

procedure UninitBroxtonPhy(Gpu: PIntelGpu; Phy: LongInt);
begin
  ClearBits(Gpu, BroxtonPhyFamilyControl(Phy), BroxtonPhyCommonResetDisable);
  ClearBits(Gpu, BroxtonPhyPowerOn, BroxtonPhyInfo(IsGeminiLake(Gpu), Phy).PowerOnMask);
end;

function InitBroxtonPhy(Gpu: PIntelGpu; Phy: LongInt): Boolean;
var
  Rcomp: LongInt;
  WasEnabled: Boolean;
begin
  Rcomp := BroxtonPhyInfo(IsGeminiLake(Gpu), Phy).RcompPhy;
  WasEnabled := True;
  if Rcomp <> NoBroxtonRcompPhy then
    WasEnabled := BroxtonPhyEnabled(Gpu, Rcomp);
  Result := True;
  if not WasEnabled then
    Result := InitOnePhy(Gpu, Rcomp);
  Result := InitOnePhy(Gpu, Phy) and Result;
  if not WasEnabled then
    UninitBroxtonPhy(Gpu, Rcomp);
end;

{ bxt_dpio_phy_rmw_grp: read lanes 0/1's copy, write the group's. }
procedure ModifyGroup(Gpu: PIntelGpu; Single, Group, Clear, Set_: LongWord);
begin
  Write(Gpu, Group, (Read(Gpu, Single) and not Clear) or Set_);
end;

procedure SetBroxtonSignalLevels(Gpu: PIntelGpu; Port: LongInt; Table: PBroxtonSwingTable; Lanes: LongInt;
  const Levels: TBroxtonLaneLevels);
var
  Phy: LongInt;
  Channel: LongInt;
  Lane: LongInt;
  Entry: TBroxtonSwingEntry;
  Value: LongWord;
begin
  BroxtonPortPhy(IsGeminiLake(Gpu), Port, Phy, Channel);
  ModifyGroup(Gpu, BroxtonChannelRegister(Phy, Channel, PhyPcsDw10Lanes01),
    BroxtonChannelRegister(Phy, Channel, PhyPcsDw10Group), Tx2SwingCalculationInit or Tx1SwingCalculationInit, 0);
  for Lane := 0 to Lanes - 1 do
  begin
    Entry := Table^[Levels[Lane]];
    IntelModify32(Gpu^.Mmio, BroxtonLaneRegister(Phy, Channel, Lane, PhyTxDw2Lane0), MarginMask or UniqueScaleMask,
      (LongWord(Entry.Margin) shl MarginShift) or (LongWord(Entry.Scale) shl UniqueScaleShift));
  end;
  for Lane := 0 to Lanes - 1 do
  begin
    Entry := Table^[Levels[Lane]];
    Value := 0;
    if Entry.ScaleEnable <> 0 then
      Value := ScaleDcompMethod;
    IntelModify32(Gpu^.Mmio, BroxtonLaneRegister(Phy, Channel, Lane, PhyTxDw3Lane0), ScaleDcompMethod, Value);
  end;
  for Lane := 0 to Lanes - 1 do
  begin
    Entry := Table^[Levels[Lane]];
    IntelModify32(Gpu^.Mmio, BroxtonLaneRegister(Phy, Channel, Lane, PhyTxDw4Lane0), DeEmphasisMask,
      LongWord(Entry.DeEmphasis) shl DeEmphasisShift);
  end;
  ModifyGroup(Gpu, BroxtonChannelRegister(Phy, Channel, PhyPcsDw10Lanes01),
    BroxtonChannelRegister(Phy, Channel, PhyPcsDw10Group), 0, Tx2SwingCalculationInit or Tx1SwingCalculationInit);
end;

function BroxtonLaneOptimizationMask(Lanes: LongInt): LongWord;
begin
  case Lanes of
    2: Result := (1 shl 2) or (1 shl 0);
    4: Result := (1 shl 3) or (1 shl 2) or (1 shl 0);
  else
    Result := 0;
  end;
end;

procedure SetBroxtonLaneOptimization(Gpu: PIntelGpu; Port: LongInt; Mask: LongWord);
var
  Phy: LongInt;
  Channel: LongInt;
  Lane: LongInt;
  Value: LongWord;
begin
  BroxtonPortPhy(IsGeminiLake(Gpu), Port, Phy, Channel);
  for Lane := 0 to 3 do
  begin
    Value := 0;
    if (Mask and (LongWord(1) shl Lane)) <> 0 then
      Value := LatencyOptimization;
    IntelModify32(Gpu^.Mmio, BroxtonLaneRegister(Phy, Channel, Lane, PhyTxDw14Lane0), LatencyOptimization, Value);
  end;
end;

function EnableBroxtonPortPll(Gpu: PIntelGpu; Port: LongInt; constref State: TBroxtonPllState): Boolean;
var
  Phy: LongInt;
  Channel: LongInt;
  Enable: LongWord;
  Ebb4: LongWord;
  Value: LongWord;
begin
  Result := True;
  BroxtonPortPhy(IsGeminiLake(Gpu), Port, Phy, Channel);
  Enable := BroxtonPortPllEnable(Port);
  { The non-SSC reference. }
  SetBits(Gpu, Enable, PortPllReferenceSelect);
  if IsGeminiLake(Gpu) then
  begin
    SetBits(Gpu, Enable, PortPllPowerEnable);
    if not IntelSpinFor(Gpu^.Mmio, Enable, PortPllPowerState, PortPllPowerState, PllWaitMicroseconds) then
      Result := False;
  end;
  Ebb4 := BroxtonChannelRegister(Phy, Channel, PhyPllEbb4);
  ClearBits(Gpu, Ebb4, PortPll10BitClockEnable);
  IntelModify32(Gpu^.Mmio, BroxtonChannelRegister(Phy, Channel, PhyPllEbb0), PortPllP1Mask or PortPllP2Mask,
    State.Ebb0);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 0), PortPllM2IntegerMask, State.Pll0);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 1), PortPllNMask, State.Pll1);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 2), PortPllM2FractionMask, State.Pll2);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 3), PortPllM2FractionEnable, State.Pll3);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 6), PortPllProportionalCoefficientMask or
    PortPllIntegralCoefficientMask or PortPllGainControlMask, State.Pll6);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 8), PortPllTargetCountMask, State.Pll8);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 9), PortPllLockThresholdMask, State.Pll9);
  IntelModify32(Gpu^.Mmio, BroxtonPllRegister(Phy, Channel, 10), PortPllDcoAmplitudeOverride or
    PortPllDcoAmplitudeMask, State.Pll10);
  { Recalibrate with the new settings, then the 10-bit clock as set. }
  Value := Read(Gpu, Ebb4) or PortPllRecalibrate;
  Write(Gpu, Ebb4, Value);
  Write(Gpu, Ebb4, (Value and not PortPll10BitClockEnable) or State.Ebb4);
  SetBits(Gpu, Enable, PortPllEnableBit);
  Read(Gpu, Enable);
  if not IntelSpinFor(Gpu^.Mmio, Enable, PortPllLock, PortPllLock, PllWaitMicroseconds) then
    Result := False;
  if IsGeminiLake(Gpu) then
    Write(Gpu, BroxtonChannelRegister(Phy, Channel, PhyTxDw5Group),
      Read(Gpu, BroxtonLaneRegister(Phy, Channel, 0, PhyTxDw5Lane0)) or DccDelayRange2);
  ModifyGroup(Gpu, BroxtonChannelRegister(Phy, Channel, PhyPcsDw12Lanes01),
    BroxtonChannelRegister(Phy, Channel, PhyPcsDw12Group), LaneStaggerMask or LaneStaggerStrapOverride,
    State.PcsDw12);
end;

procedure DisableBroxtonPortPll(Gpu: PIntelGpu; Port: LongInt);
var
  Enable: LongWord;
begin
  Enable := BroxtonPortPllEnable(Port);
  ClearBits(Gpu, Enable, PortPllEnableBit);
  Read(Gpu, Enable);
  if IsGeminiLake(Gpu) then
  begin
    ClearBits(Gpu, Enable, PortPllPowerEnable);
    IntelSpinFor(Gpu^.Mmio, Enable, PortPllPowerState, 0, PllWaitMicroseconds);
  end;
end;

function ReadBroxtonPortPll(Gpu: PIntelGpu; Port: LongInt; out State: TBroxtonPllState): Boolean;
var
  Phy: LongInt;
  Channel: LongInt;
begin
  ZeroMemory(@State, SizeOf(State));
  if (Read(Gpu, BroxtonPortPllEnable(Port)) and PortPllEnableBit) = 0 then
    Exit(False);
  BroxtonPortPhy(IsGeminiLake(Gpu), Port, Phy, Channel);
  State.Ebb0 := Read(Gpu, BroxtonChannelRegister(Phy, Channel, PhyPllEbb0)) and (PortPllP1Mask or PortPllP2Mask);
  State.Ebb4 := Read(Gpu, BroxtonChannelRegister(Phy, Channel, PhyPllEbb4)) and PortPll10BitClockEnable;
  State.Pll0 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 0)) and PortPllM2IntegerMask;
  State.Pll1 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 1)) and PortPllNMask;
  State.Pll2 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 2)) and PortPllM2FractionMask;
  State.Pll3 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 3)) and PortPllM2FractionEnable;
  State.Pll6 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 6)) and (PortPllProportionalCoefficientMask or
    PortPllIntegralCoefficientMask or PortPllGainControlMask);
  State.Pll8 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 8)) and PortPllTargetCountMask;
  State.Pll9 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 9)) and PortPllLockThresholdMask;
  State.Pll10 := Read(Gpu, BroxtonPllRegister(Phy, Channel, 10)) and (PortPllDcoAmplitudeOverride or
    PortPllDcoAmplitudeMask);
  State.PcsDw12 := Read(Gpu, BroxtonChannelRegister(Phy, Channel, PhyPcsDw12Lanes01)) and
    (LaneStaggerMask or LaneStaggerStrapOverride);
  Result := True;
end;

procedure LogBroxtonPort(Gpu: PIntelGpu; Port: LongInt);
var
  Phy: LongInt;
  Channel: LongInt;
  PhyOn: Boolean;
  PllOn: Boolean;
  State: TBroxtonPllState;
  Known: Boolean;
begin
  Known := BroxtonPortPhy(IsGeminiLake(Gpu), Port, Phy, Channel);
  PhyOn := Known and BroxtonPhyEnabled(Gpu, Phy);
  PllOn := Known and ReadBroxtonPortPll(Gpu, Port, State);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('port ');
  DebugWriteCharacter(Char(Ord('A') + Port));
  if not Known then
  begin
    DebugWriteLine(': no DDI PHY of the platform has it');
    DebugEndMessage;
    Exit;
  end;
  DebugWrite(': PHY');
  DebugWriteDecimal(Phy);
  if PhyOn then
    DebugWrite(' on')
  else
    DebugWrite(' off');
  if PllOn then
  begin
    DebugWrite(', PLL at ');
    DebugWriteDecimal(BroxtonPllFrequency(State));
    DebugWriteLine(' kHz');
  end
  else
    DebugWriteLine(', PLL off');
  DebugEndMessage;
end;

end.
