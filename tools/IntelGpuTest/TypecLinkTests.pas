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
  The Type-C port in the modeset and hotplug (Drivers.IntelTypecLinks)
  against Linux 7.3.7's intel_ddi.c, intel_dp_mst.c, intel_tc.c and
  intel_hotplug_irq.c: the Dekel PHY's addressing, the DP mode lanes,
  the order of the encoder hooks with the link references and the FIA
  lane count, TBT-alt's skips, the MST first and last stream, the HPD
  decoding and setup values, the out-of-band hotplug and the delayed
  works.
}
unit TypecLinkTests;

{$mode objfpc}

interface

procedure RunTypecLinkTests;

implementation

uses
  Drivers.IntelTypecPorts,
  Drivers.IntelTypecLinks,
  IntelTestSupport;

const
  PowerNames: array[TIntelTcPower] of string = ('core', 'lanes', 'aux', 'cold', 'tbt-aux', 'io');

var
  Addresses: array[0..63] of LongWord;
  Values: array[0..63] of LongWord;
  Count: LongInt;
  HipIndex: array[0..1] of LongWord;
  Held: array[TIntelTcPower] of LongInt;
  Steps: string;
  { WA_14018221282: the first DKL_DP_MODE lane 0 write is lost. }
  LoseFirstDpModeWrite: Boolean;
  DpModeWrites: LongInt;

{ A DKL register's key: its address with the HIP bank above it. }
function Key(Address: LongWord): LongWord;
var
  Bank: LongWord;
  TcPort: LongInt;
begin
  Result := Address;
  if (Address >= DklPhy1Base) and (Address < DklPhy1Base + 6 * DklPhyStride) then
  begin
    TcPort := (Address - DklPhy1Base) div DklPhyStride;
    Bank := (HipIndex[TcPort div 4] shr (8 * (TcPort mod 4))) and $F;
    Result := Address or (Bank shl 28);
  end;
end;

function Slot(Address: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Count - 1 do
    if Addresses[Index] = Address then
      Exit(Index);
  Result := Count;
  Addresses[Result] := Address;
  Values[Result] := 0;
  Inc(Count);
end;

procedure SetRegister(Address, Value: LongWord);
begin
  Values[Slot(Address)] := Value;
end;

function GetRegister(Address: LongWord): LongWord;
begin
  Result := Values[Slot(Address)];
end;

function ModelRead(Context: Pointer; Address: LongWord): LongWord;
begin
  Result := GetRegister(Key(Address));
end;

procedure ModelWrite(Context: Pointer; Address, Value: LongWord);
begin
  if Address = HipIndexRegister0 then
    HipIndex[0] := Value
  else if Address = HipIndexRegister1 then
    HipIndex[1] := Value;
  if Address = FiaBase(0) + PortTxDflexDpMle1 then
    Steps := Steps + 'fia ';
  if (Address >= DklPhy1Base) and (Address < DklPhy1Base + 6 * DklPhyStride) then
  begin
    Inc(DpModeWrites);
    if LoseFirstDpModeWrite and (Key(Address) = (IntelDklAddress(1, DklDpModeLane0) or (0 shl 28))) then
    begin
      LoseFirstDpModeWrite := False;
      Exit;
    end;
    if Pos('dkl ', Steps) = 0 then
      Steps := Steps + 'dkl ';
  end;
  SetRegister(Key(Address), Value);
end;

procedure ModelPowerGet(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
begin
  Inc(Held[Power]);
  if Power in [TcPowerTbtAux, TcPowerDdiIo] then
    Steps := Steps + PowerNames[Power] + '+ ';
end;

procedure ModelPowerPut(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
begin
  Dec(Held[Power]);
  if Power in [TcPowerTbtAux, TcPowerDdiIo] then
    Steps := Steps + PowerNames[Power] + '- ';
end;

procedure ModelDelay(Context: Pointer; Microseconds: LongWord);
begin
end;

function Access: TIntelTcAccess;
begin
  Result.Context := nil;
  Result.Read := @ModelRead;
  Result.Write := @ModelWrite;
  Result.PowerGet := @ModelPowerGet;
  Result.PowerPut := @ModelPowerPut;
  Result.Delay := @ModelDelay;
end;

procedure ResetModel;
var
  Power: TIntelTcPower;
begin
  Count := 0;
  HipIndex[0] := 0;
  HipIndex[1] := 0;
  for Power := Low(TIntelTcPower) to High(TIntelTcPower) do
    Held[Power] := 0;
  Steps := '';
  LoseFirstDpModeWrite := False;
  DpModeWrites := 0;
end;

procedure Step(const Name: string);
begin
  Steps := Steps + Name + ' ';
end;

procedure StepUpdateDpll(Context: Pointer); begin Step('dpll'); end;
procedure StepEnablePll(Context: Pointer); begin Step('pll-on'); end;
procedure StepDisablePll(Context: Pointer); begin Step('pll-off'); end;
procedure StepLinkParameters(Context: Pointer); begin Step('params'); end;
procedure StepEnableClock(Context: Pointer); begin Step('clock-on'); end;
procedure StepDisableClock(Context: Pointer); begin Step('clock-off'); end;
procedure StepTranscoderClockOn(Context: Pointer); begin Step('trans-clock-on'); end;
procedure StepTranscoderClockOff(Context: Pointer); begin Step('trans-clock-off'); end;
procedure StepFunction(Context: Pointer); begin Step('func'); end;
procedure StepLevels(Context: Pointer); begin Step('levels'); end;
procedure StepLanes(Context: Pointer); begin Step('lanes'); end;
procedure StepConfigureSink(Context: Pointer); begin Step('sink'); end;
procedure StepStopTraining(Context: Pointer); begin Step('stop-train'); end;
procedure StepFec(Context: Pointer); begin Step('fec'); end;
procedure StepClearPortMode(Context: Pointer); begin Step('clear-port'); end;
procedure StepDisableBuffer(Context: Pointer); begin Step('buf-off'); end;
procedure StepUnconfigureSink(Context: Pointer); begin Step('unsink'); end;

procedure StepSinkPower(Context: Pointer; On: Boolean);
begin
  if On then
    Step('D0')
  else
    Step('D3');
end;

function StepTrain(Context: Pointer): Boolean;
begin
  Step('train');
  Result := True;
end;

function DdiAccess: TIntelTcDdiAccess;
begin
  Result.Context := nil;
  Result.UpdateActiveDpll := @StepUpdateDpll;
  Result.EnablePll := @StepEnablePll;
  Result.DisablePll := @StepDisablePll;
  Result.SetLinkParameters := @StepLinkParameters;
  Result.EnableClock := @StepEnableClock;
  Result.DisableClock := @StepDisableClock;
  Result.EnableTranscoderClock := @StepTranscoderClockOn;
  Result.DisableTranscoderClock := @StepTranscoderClockOff;
  Result.ConfigureTranscoderFunction := @StepFunction;
  Result.SetSignalLevels := @StepLevels;
  Result.PowerUpLanes := @StepLanes;
  Result.SetSinkPower := @StepSinkPower;
  Result.ConfigureSink := @StepConfigureSink;
  Result.StartLinkTraining := @StepTrain;
  Result.StopLinkTraining := @StepStopTraining;
  Result.EnableFec := @StepFec;
  Result.ClearTranscoderPortMode := @StepClearPortMode;
  Result.DisableBuffer := @StepDisableBuffer;
  Result.UnconfigureSink := @StepUnconfigureSink;
end;

{ ADL-P TC2 in DP-alt with pin assignment C, four lanes, owned on
  connect; sanitized idle. }
procedure SetUpAdlpDpAlt(var Port: TIntelTcPort);
begin
  ResetModel;
  SetRegister(Gen11DeHpdIsr, TcHotplugBit(1));
  SetRegister(FiaBase(0) + PortTxDflexDpSp, LongWord($F) shl 8);
  SetRegister(FiaBase(0) + PortTxDflexPa1, LongWord(TcPinAssignmentC) shl 4);
  SetRegister(TcssDdiStatus1 + 4, TcssDdiStatusReady);
  IntelTcPortInit(@Port, Access, 13, 1, False);
  IntelTcPortSanitizeMode(@Port, False);
  Steps := '';
end;

procedure RunAddressChecks;
var
  Lane0: LongWord;
  Lane1: LongWord;
begin
  CheckNumber(IntelDklAddress(1, DklDpModeLane1), $1690A0, 'DKL_DP_MODE(TC2, 1): PHY2 base + 0A0h');
  CheckNumber(IntelDklBank(DklDpModeLane1), 1, 'DKL_DP_MODE lane 1 in bank 1');
  CheckNumber(IntelDklAddress(0, DklDpModeLane0), $1680A0, 'DKL_DP_MODE(TC1, 0)');
  CheckNumber(IntelHipIndexRegister(3), $1010A0, 'HIP_INDEX_REG0 for TC4');
  CheckNumber(IntelHipIndexRegister(4), $1010A4, 'HIP_INDEX_REG1 for TC5');
  CheckNumber(IntelHipIndexValue(1, 1), $100, 'HIP_INDEX_VAL(TC2, 1)');
  CheckNumber(IntelHipIndexValue(5, 2), $200, 'HIP_INDEX_VAL(TC6, 2)');
  CheckNumber(IntelMgDpModeAddress(1, 1), $1697A0, 'MG_DP_MODE(1, TC2) = LN1_ACU_PORT2');
  CheckNumber(IntelMgDpModeAddress(0, 0), $1683A0, 'MG_DP_MODE(0, TC1)');
  { DPPATC. }
  Lane0 := $FF; Lane1 := $FF;
  IntelTcDpModeBits(TcPinAssignmentC, 4, Lane0, Lane1);
  Check((Lane0 = $3F or MgDpModeX2Mode) and (Lane1 = $3F or MgDpModeX2Mode), 'pin C x4: X2 on both, other bits kept');
  Lane0 := 0; Lane1 := 0;
  IntelTcDpModeBits(TcPinAssignmentC, 1, Lane0, Lane1);
  Check((Lane0 = MgDpModeX1Mode) and (Lane1 = MgDpModeX1Mode), 'pin C x1: X1 on both');
  Lane0 := 0; Lane1 := 0;
  IntelTcDpModeBits(TcPinAssignmentD, 2, Lane0, Lane1);
  Check((Lane0 = MgDpModeX2Mode) and (Lane1 = MgDpModeX2Mode), 'pin D x2: X2 on both');
  Lane0 := 0; Lane1 := 0;
  IntelTcDpModeBits(TcPinAssignmentA, 2, Lane0, Lane1);
  Check((Lane0 = 0) and (Lane1 = 0), 'pin A x2: neither');
  Lane0 := 0; Lane1 := 0;
  IntelTcDpModeBits(TcPinAssignmentA, 4, Lane0, Lane1);
  Check((Lane0 = MgDpModeX2Mode) and (Lane1 = MgDpModeX2Mode), 'pin A x4: X2 on both');
  Lane0 := 0; Lane1 := 0;
  IntelTcDpModeBits(TcPinAssignmentB, 1, Lane0, Lane1);
  Check((Lane0 = 0) and (Lane1 = 0), 'pin B x1: neither');
  Lane0 := 0; Lane1 := 0;
  IntelTcDpModeBits(TcPinAssignmentNone, 1, Lane0, Lane1);
  Check((Lane0 = 0) and (Lane1 = MgDpModeX1Mode), 'legacy x1: X1 on lane 1 only');
  Lane0 := 0; Lane1 := 0;
  IntelTcDpModeBits(TcPinAssignmentNone, 4, Lane0, Lane1);
  Check((Lane0 = MgDpModeX2Mode) and (Lane1 = MgDpModeX2Mode), 'legacy x4: X2 on both');
end;

procedure RunSstOrderChecks;
var
  Port: TIntelTcPort;
begin
  SetUpAdlpDpAlt(Port);
  LoseFirstDpModeWrite := True;
  Check(IntelTcDdiEnable(@Port, 4, DdiAccess), 'SST enable trained');
  CheckNumber(Port.LinkReferences, 1, 'pre_pll_enable holds a link');
  CheckNumber(Port.Mode, TcModeDpAlt, 'the link connected the PHY in DP-alt');
  Check(Port.MainLinkAuxHeld and (Port.MainLinkAuxDomain = TcPowerLegacyAux), 'the main link AUX: legacy AUX domain');
  Check(Port.DdiIoHeld, 'the DDI IO domain held');
  { intel_ddi_pre_pll_enable, the PLL, tgl_ddi_pre_enable_dp. }
  CheckText(Steps, 'dpll fia pll-on params clock-on io+ dkl trans-clock-on func levels lanes D0 sink train ' +
    'stop-train fec ', 'SST enable order as hsw_crtc_enable / tgl_ddi_pre_enable_dp');
  CheckNumber((GetRegister(FiaBase(0) + PortTxDflexDpMle1) shr 4) and $F, $F, 'DFLEXDPMLE1: four lanes');
  HipIndex[0] := IntelHipIndexValue(1, 0);
  CheckNumber(GetRegister(Key(IntelDklAddress(1, DklDpModeLane0))), MgDpModeX2Mode, 'DKL_DP_MODE lane 0: X2');
  HipIndex[0] := IntelHipIndexValue(1, 1);
  CheckNumber(GetRegister(Key(IntelDklAddress(1, DklDpModeLane1))), MgDpModeX2Mode, 'DKL_DP_MODE lane 1: X2');
  CheckNumber(DpModeWrites, 3, 'WA_14018221282: the lost lane 0 write written again');
  Steps := '';
  IntelTcDdiDisable(@Port, False, DdiAccess);
  CheckText(Steps, 'D3 buf-off unsink trans-clock-off io- clock-off pll-off ',
    'SST disable order as intel_ddi_post_disable_dp / post_pll_disable');
  CheckNumber(Port.LinkReferences, 0, 'post_pll_disable put the link');
  CheckNumber(Port.Mode, TcModeDisconnected, 'the last link disconnects at once (flush)');
  Check(not Port.MainLinkAuxHeld and not Port.DdiIoHeld, 'AUX and IO given back');
  CheckNumber(Held[TcPowerLegacyAux], 0, 'legacy AUX balanced');
  CheckNumber(Held[TcPowerDdiIo], 0, 'DDI IO balanced');
  Steps := '';
  IntelTcDdiEnable(@Port, 2, DdiAccess);
  Steps := '';
  IntelTcDdiDisable(@Port, True, DdiAccess);
  Check(Pos('D3 clear-port buf-off', Steps) = 1, 'a UHBR stream clears the port and mode first');
end;

procedure RunTbtChecks;
var
  Port: TIntelTcPort;
begin
  { ADL-P TC1 in TBT-alt: the TBT live bit, no ownership. }
  ResetModel;
  SetRegister(Gen11DeHpdIsr, TbtHotplugBit(0));
  IntelTcPortInit(@Port, Access, 13, 0, False);
  IntelTcPortSanitizeMode(@Port, False);
  Steps := '';
  IntelTcDdiEnable(@Port, 4, DdiAccess);
  CheckNumber(Port.Mode, TcModeTbtAlt, 'TBT-alt link');
  CheckText(Steps, 'dpll tbt-aux+ pll-on params clock-on trans-clock-on func levels lanes D0 sink train stop-train fec ',
    'TBT-alt: the TBT AUX domain, no FIA lanes, no DDI IO, no DP mode');
  Steps := '';
  IntelTcDdiDisable(@Port, False, DdiAccess);
  CheckText(Steps, 'D3 buf-off unsink trans-clock-off clock-off pll-off tbt-aux- ', 'TBT-alt disable');
end;

procedure RunMstChecks;
var
  Port: TIntelTcPort;
begin
  SetUpAdlpDpAlt(Port);
  IntelTcMstPrePllEnable(@Port, 4, 0, DdiAccess);
  CheckText(Steps, 'dpll fia ', 'the first MST stream runs the primary''s pre_pll_enable');
  CheckNumber(Port.LinkReferences, 1, 'one link for the port');
  Steps := '';
  IntelTcMstPrePllEnable(@Port, 4, 1, DdiAccess);
  CheckText(Steps, 'dpll ', 'a later stream only updates the PLL state');
  CheckNumber(Port.LinkReferences, 1, 'still one link');
  IntelTcMstPostPllDisable(@Port, 1, DdiAccess);
  CheckNumber(Port.LinkReferences, 1, 'a stream off with one left keeps the link');
  IntelTcMstPostPllDisable(@Port, 0, DdiAccess);
  CheckNumber(Port.LinkReferences, 0, 'the last stream off puts it');
  CheckNumber(Port.Mode, TcModeDisconnected, 'and the PHY is handed back');
  { The MST pre-enable: no D0 for the stream (the primary link's). }
  Steps := '';
  IntelTcDdiPreEnableDp(@Port, 4, True, DdiAccess);
  Check(Pos('D0', Steps) = 0, 'MST pre-enable sends no DP_SET_POWER');
  Steps := '';
  IntelTcDdiPostDisableDp(@Port, True, False, DdiAccess);
  Check(Pos('D3 clear-port buf-off', Steps) = 1, 'MST post-disable clears the transcoder''s port and mode');
end;

procedure RunHotplugChecks;
var
  Pins: LongWord;
  LongPins: LongWord;
  LastState: LongWord;
  EventBits: LongWord;
  Port: TIntelTcPort;
  Scheduled: Boolean;
begin
  CheckNumber(Gen11TcHotplugEnable(1), $80, 'GEN11_HOTPLUG_CTL_ENABLE(TC2)');
  CheckNumber(Gen11TcHotplugLongDetect(2), $200, 'GEN11_HOTPLUG_CTL_LONG_DETECT(TC3)');
  CheckNumber(Gen11TcHotplugShortDetect(0), 1, 'GEN11_HOTPLUG_CTL_SHORT_DETECT(TC1)');
  CheckNumber(Gen11TcHotplugIrqBits($3F), $3F003F, 'hpd_gen11: TC and TBT bits of six ports');
  CheckNumber(IcpTcHotplugIrqBits($F), $F000000, 'hpd_icp: SDE TC1-4');
  Pins := 0;
  LongPins := 0;
  DecodeGen11TcHotplug(TcHotplugBit(1) or TbtHotplugBit(0), Gen11TcHotplugLongDetect(1), Gen11TcHotplugShortDetect(0),
    Pins, LongPins);
  CheckNumber(Pins, 3, 'gen11_hpd_irq_handler: TC2 by its TC bit, TC1 by TBT');
  CheckNumber(LongPins, 2, 'TC2 long (TC_HOTPLUG_CTL), TC1 short (TBT_HOTPLUG_CTL)');
  Pins := 0;
  LongPins := 0;
  DecodeIcpTcHotplug(SouthTcHotplugBit(2) or $100, Gen11TcHotplugLongDetect(2), Pins, LongPins);
  CheckNumber(Pins, 4, 'icp_irq_handler: TC3 from SDEIIR, the other bit not a TC pin');
  CheckNumber(LongPins, 4, 'SHOTPLUG_CTL_TC long detect');
  CheckNumber(Gen11HotplugMaskValue($FFFFFFFF, $F, $5), $FFFFFFFF and not LongWord($50005),
    'GEN11_DE_HPD_IMR: TC1 and TC3 unmasked, TC2 and TC4 masked, the rest kept');
  CheckNumber(TcHotplugControlValue($800000 or $3, $3), $88 or $3, 'TC_HOTPLUG_CTL: only the ports'' enables, sticky bits kept');
  CheckNumber(SouthHotplugFilterCount250, $F8, 'SHPD_FILTER_CNT_250');
  { intel_dp_oob_hotplug_event. }
  LastState := 0;
  EventBits := 0;
  Check(IntelDpOobHotplugEvent(LastState, EventBits, 2, True), 'oob: a sink on TC3 queues detection');
  CheckNumber(EventBits, 4, 'oob: the pin''s event bit');
  Check(not IntelDpOobHotplugEvent(LastState, EventBits, 2, True), 'oob: the same state again is no event');
  Check(IntelDpOobHotplugEvent(LastState, EventBits, 2, False), 'oob: the sink gone is one');
  CheckNumber(LastState, 0, 'oob: last state cleared');
  { intel_ddi_hotplug's Type-C rules. }
  SetUpAdlpDpAlt(Port);
  IntelTcPortGetLink(@Port, 4);
  CheckNumber(IntelTcDdiHotplug(@Port, IntelHotplugUnchanged, 0, False, Scheduled), IntelHotplugRetry,
    'an unchanged Type-C detection is retried');
  Check(not Scheduled, 'no reset while the sink is there');
  CheckNumber(IntelTcDdiHotplug(@Port, IntelHotplugUnchanged, 4, False, Scheduled), IntelHotplugRetry, 'fifth retry');
  CheckNumber(IntelTcDdiHotplug(@Port, IntelHotplugUnchanged, 5, False, Scheduled), IntelHotplugUnchanged,
    'no sixth retry');
  CheckNumber(IntelTcDdiHotplug(@Port, IntelHotplugUnchanged, 0, True, Scheduled), IntelHotplugUnchanged,
    'MST: no retry');
  SetRegister(Gen11DeHpdIsr, 0);
  CheckNumber(IntelTcDdiHotplug(@Port, IntelHotplugChanged, 0, False, Scheduled), IntelHotplugChanged, 'unplug while lit');
  Check(Scheduled and Port.LinkResetPending, 'the link reset work scheduled (2 s)');
  Check(IntelTcPortLinkResetWork(@Port), 'the work still needs the reset commit');
  Check(not Port.LinkResetPending, 'the work ran');
  { Replug before the work: no commit. }
  Check(IntelTcPortLinkReset(@Port), 'scheduled again');
  SetRegister(Gen11DeHpdIsr, TcHotplugBit(1));
  Check(not IntelTcPortLinkResetWork(@Port), 'replugged within 2 s: no reset commit');
  IntelTcPortPutLink(@Port);
  { The disconnect work. }
  IntelTcPortLock(@Port, 1);
  CheckNumber(Port.Mode, TcModeDpAlt, 'the lock connects for AUX');
  IntelTcPortUnlock(@Port);
  Check(Port.DisconnectPending, 'unlock with no link queues the disconnect (1 s)');
  IntelTcPortLock(@Port, 1);
  Check(not Port.DisconnectPending, 'a lock cancels it');
  IntelTcPortUnlock(@Port);
  IntelTcPortSuspend(@Port);
  CheckNumber(Port.Mode, TcModeDisconnected, 'suspend flushes the disconnect');
  Check(not Port.DisconnectPending and not Port.LinkResetPending, 'no work left');
end;

procedure RunTypecLinkTests;
begin
  RunAddressChecks;
  RunSstOrderChecks;
  RunTbtChecks;
  RunMstChecks;
  RunHotplugChecks;
end;

end.
