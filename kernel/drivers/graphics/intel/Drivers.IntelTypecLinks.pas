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
  A Type-C port in the modeset and in hotplug (Linux 7.3.7's i915,
  display 11 to 13), over Drivers.IntelTypecPorts:

  - the encoder hooks around a stream (intel_ddi.c): pre_pll_enable
    takes a link reference at the stream's lane count, the main link's
    AUX domain and the FIA lane count (not in TBT-alt);
    tgl_ddi_pre_enable_dp takes the DDI IO domain (not in TBT-alt) and
    programs the PHY's DP mode lanes (icl_program_mg_dp_mode: MG_DP_MODE
    on Ice Lake, the Dekel PHY's DKL_DP_MODE through HIP_INDEX on display
    12 and 13, with WA_14018221282's read back and rewrite);
    post_disable_dp gives the IO domain back and post_pll_disable the
    AUX domain and the link. An MST stream calls the primary's hooks
    for the first stream on and the last one off (intel_dp_mst.c).
    The steps that are not Type-C's (PLL, clocks, transcoder, signal
    levels, link training) are the modeset's, as callbacks in Linux's
    order;
  - HPD for Type-C pins (intel_hotplug_irq.c): GEN11_DE_HPD_IIR's TC and
    TBT bits with GEN11_TC_HOTPLUG_CTL / GEN11_TBT_HOTPLUG_CTL's long
    detect, the PCH's SDE TC bits with SHOTPLUG_CTL_TC, and the setup
    values (IMR, the CTL enables, SHPD_FILTER_CNT);
  - the out-of-band hotplug a Type-C port's alternate mode sends
    (intel_dp_oob_hotplug_event) and intel_ddi_hotplug's Type-C rules:
    the link reset when a DP-alt sink left a lit link, and up to five
    retries of an unchanged detection.

  Plain Pascal: make intel-gpu-test runs it against the model FIA and
  DKL PHY.
}
unit Drivers.IntelTypecLinks;

{$mode objfpc}

interface

uses
  Drivers.IntelTypecPorts;

const
  { intel_dkl_phy_regs.h. }
  DklPhy1Base = $168000;
  DklPhyStride = $1000;
  DklBankShift = 12;
  DklDpModeLane0 = $00A0;
  DklDpModeLane1 = $10A0;
  HipIndexRegister0 = $1010A0;
  HipIndexRegister1 = $1010A4;
  { intel_mg_phy_regs.h (Ice Lake). }
  MgDpModeLane0Port1 = $1683A0;
  MgDpModeLane0Port2 = $1693A0;
  MgDpModeLane1Port1 = $1687A0;
  MgDpModeX2Mode = LongWord(1) shl 7;
  MgDpModeX1Mode = LongWord(1) shl 6;

  { intel_display_regs.h. }
  Gen11DisplayInterruptControl = $44200;
  Gen11DisplayPchInterrupt = LongWord(1) shl 23;
  Gen11DisplayHpdInterrupt = LongWord(1) shl 21;
  Gen11DeHpdImr = $44474;
  Gen11DeHpdIir = $44478;
  Gen11DeHpdIer = $4447C;
  Gen11TbtHotplugControl = $44030;
  Gen11TcHotplugControl = $44038;
  SouthInterruptMask = $C4004;
  SouthInterruptIdentity = $C4008;
  SouthInterruptEnable = $C400C;
  SouthTcHotplugControl = $C4034;
  SouthHotplugFilterCount = $C4038;
  SouthHotplugFilterCount250 = $F8;
  MaximumTcPorts = 6;

  { enum intel_hotplug_state. }
  IntelHotplugUnchanged = 0;
  IntelHotplugChanged = 1;
  IntelHotplugRetry = 2;
  { intel_ddi_hotplug: retries of an unchanged Type-C detection. }
  TcHotplugRetries = 5;
  { The delayed works' delays. }
  TcDisconnectDelayMilliseconds = 1000;
  TcLinkResetDelayMilliseconds = 2000;

type
  { The modeset's steps around the Type-C ones (intel_ddi.c,
    intel_display.c's hsw_crtc_enable / hsw_crtc_disable). }
  TIntelTcDdiStep = procedure(Context: Pointer);

  TIntelTcDdiAccess = record
    Context: Pointer;
    { intel_ddi_update_active_dpll. }
    UpdateActiveDpll: TIntelTcDdiStep;
    EnablePll: TIntelTcDdiStep;
    DisablePll: TIntelTcDdiStep;
    { intel_dp_set_link_params, intel_ddi_init_dp_buf_reg. }
    SetLinkParameters: TIntelTcDdiStep;
    EnableClock: TIntelTcDdiStep;
    DisableClock: TIntelTcDdiStep;
    EnableTranscoderClock: TIntelTcDdiStep;
    DisableTranscoderClock: TIntelTcDdiStep;
    ConfigureTranscoderFunction: TIntelTcDdiStep;
    SetSignalLevels: TIntelTcDdiStep;
    PowerUpLanes: TIntelTcDdiStep;
    { DP_SET_POWER D0 (True) or D3. }
    SetSinkPower: procedure(Context: Pointer; On: Boolean);
    { The protocol converter, decompression and FEC ready in the sink. }
    ConfigureSink: TIntelTcDdiStep;
    StartLinkTraining: function(Context: Pointer): Boolean;
    StopLinkTraining: TIntelTcDdiStep;
    EnableFec: TIntelTcDdiStep;
    { TRANS_DDI_FUNC_CTL's port and mode cleared (display 12 and later,
      MST or UHBR). }
    ClearTranscoderPortMode: TIntelTcDdiStep;
    DisableBuffer: TIntelTcDdiStep;
    { FEC ready cleared, the DP2 configuration off. }
    UnconfigureSink: TIntelTcDdiStep;
  end;

{ A Dekel PHY register: its MMIO address and HIP bank. }
function IntelDklAddress(TcPort: LongInt; PhyOffset: LongWord): LongWord;
function IntelDklBank(PhyOffset: LongWord): LongWord;
function IntelHipIndexRegister(TcPort: LongInt): LongWord;
function IntelHipIndexValue(TcPort: LongInt; Bank: LongWord): LongWord;
function IntelDklRead(Port: PIntelTcPort; PhyOffset: LongWord): LongWord;
procedure IntelDklWrite(Port: PIntelTcPort; PhyOffset, Value: LongWord);
function IntelMgDpModeAddress(TcPort, Lane: LongInt): LongWord;
{ icl_program_mg_dp_mode's DPPATC: lane 0's and lane 1's X1/X2 bits. }
procedure IntelTcDpModeBits(PinAssignment: LongWord; Lanes: LongInt; var Lane0, Lane1: LongWord);
{ icl_program_mg_dp_mode. }
procedure IntelTcProgramDpMode(Port: PIntelTcPort; Lanes: LongInt);

{ The encoder hooks (intel_ddi.c). }
procedure IntelTcDdiPrePllEnable(Port: PIntelTcPort; Lanes: LongInt; constref Access: TIntelTcDdiAccess);
function IntelTcDdiPreEnableDp(Port: PIntelTcPort; Lanes: LongInt; Mst: Boolean;
  constref Access: TIntelTcDdiAccess): Boolean;
procedure IntelTcDdiPostDisableDp(Port: PIntelTcPort; Mst, Uhbr: Boolean; constref Access: TIntelTcDdiAccess);
procedure IntelTcDdiPostPllDisable(Port: PIntelTcPort; constref Access: TIntelTcDdiAccess);
{ hsw_crtc_enable's and hsw_crtc_disable's encoder and PLL steps for an
  SST stream. }
function IntelTcDdiEnable(Port: PIntelTcPort; Lanes: LongInt; constref Access: TIntelTcDdiAccess): Boolean;
procedure IntelTcDdiDisable(Port: PIntelTcPort; Uhbr: Boolean; constref Access: TIntelTcDdiAccess);
{ mst_stream_pre_pll_enable / mst_stream_post_pll_disable: the primary's
  hook for the first stream on (ActiveStreams before it 0) and the last
  off (ActiveStreams after it 0). }
procedure IntelTcMstPrePllEnable(Port: PIntelTcPort; Lanes, ActiveStreams: LongInt;
  constref Access: TIntelTcDdiAccess);
procedure IntelTcMstPostPllDisable(Port: PIntelTcPort; ActiveStreams: LongInt; constref Access: TIntelTcDdiAccess);

{ HPD (intel_hotplug_irq.c); pins are Type-C port bits (bit 0 TC1). }
function Gen11TcHotplugEnable(TcPort: LongInt): LongWord;
function Gen11TcHotplugLongDetect(TcPort: LongInt): LongWord;
function Gen11TcHotplugShortDetect(TcPort: LongInt): LongWord;
{ gen11_hpd_irq_handler: IIR with the CTL registers read (and written
  back) for the TC and TBT bits. }
procedure DecodeGen11TcHotplug(Iir, TcControl, TbtControl: LongWord; var Pins, LongPins: LongWord);
{ icp_irq_handler's TC half: SDEIIR with SHOTPLUG_CTL_TC. }
procedure DecodeIcpTcHotplug(SouthIir, SouthTcControl: LongWord; var Pins, LongPins: LongWord);
{ The IIR bits of the ports (hpd_gen11) and the PCH's (hpd_icp). }
function Gen11TcHotplugIrqBits(Ports: LongWord): LongWord;
function IcpTcHotplugIrqBits(Ports: LongWord): LongWord;
{ gen11_hpd_irq_setup's IMR: the hotplug bits of AllPorts, those of
  Enabled unmasked. }
function Gen11HotplugMaskValue(OldMask, AllPorts, Enabled: LongWord): LongWord;
{ gen11_tc_hpd_detection_setup / tbt / icp_tc: every pin's enable
  cleared, the ports' set. }
function TcHotplugControlValue(OldControl, Ports: LongWord): LongWord;

{ intel_dp_oob_hotplug_event: True when the detection work is due
  (the pin's last out-of-band state changed). }
function IntelDpOobHotplugEvent(var LastState, EventBits: LongWord; Pin: LongInt; HpdHigh: Boolean): Boolean;
{ intel_ddi_hotplug's Type-C rules after intel_encoder_hotplug's State:
  the link reset scheduled (else the link's state to check), and an
  unchanged state retried while Retries < 5 on a port not in MST. }
function IntelTcDdiHotplug(Port: PIntelTcPort; State, Retries: LongInt; Mst: Boolean;
  out LinkResetScheduled: Boolean): LongInt;

implementation

function IntelDklAddress(TcPort: LongInt; PhyOffset: LongWord): LongWord;
begin
  Result := DklPhy1Base + LongWord(TcPort) * DklPhyStride + (PhyOffset and ((LongWord(1) shl DklBankShift) - 1));
end;

function IntelDklBank(PhyOffset: LongWord): LongWord;
begin
  Result := (PhyOffset shr DklBankShift) and $F;
end;

function IntelHipIndexRegister(TcPort: LongInt): LongWord;
begin
  if TcPort < 4 then
    Result := HipIndexRegister0
  else
    Result := HipIndexRegister1;
end;

function IntelHipIndexValue(TcPort: LongInt; Bank: LongWord): LongWord;
begin
  Result := Bank shl (8 * LongWord(TcPort mod 4));
end;

{ dkl_phy_set_hip_idx: the whole register written with the port's
  field, as Linux does. The owner serializes (dkl.phy_lock). }
procedure SetHipIndex(Port: PIntelTcPort; PhyOffset: LongWord);
begin
  Port^.Access.Write(Port^.Access.Context, IntelHipIndexRegister(Port^.TcPort),
    IntelHipIndexValue(Port^.TcPort, IntelDklBank(PhyOffset)));
end;

function IntelDklRead(Port: PIntelTcPort; PhyOffset: LongWord): LongWord;
begin
  SetHipIndex(Port, PhyOffset);
  Result := Port^.Access.Read(Port^.Access.Context, IntelDklAddress(Port^.TcPort, PhyOffset));
end;

procedure IntelDklWrite(Port: PIntelTcPort; PhyOffset, Value: LongWord);
begin
  SetHipIndex(Port, PhyOffset);
  Port^.Access.Write(Port^.Access.Context, IntelDklAddress(Port^.TcPort, PhyOffset), Value);
end;

function IntelMgDpModeAddress(TcPort, Lane: LongInt): LongWord;
begin
  Result := MgDpModeLane0Port1 + LongWord(TcPort) * (MgDpModeLane0Port2 - MgDpModeLane0Port1) +
    LongWord(Lane) * (MgDpModeLane1Port1 - MgDpModeLane0Port1);
end;

procedure IntelTcDpModeBits(PinAssignment: LongWord; Lanes: LongInt; var Lane0, Lane1: LongWord);
begin
  Lane0 := Lane0 and not (MgDpModeX1Mode or MgDpModeX2Mode);
  Lane1 := Lane1 and not (MgDpModeX1Mode or MgDpModeX2Mode);
  case PinAssignment of
    TcPinAssignmentNone:
      if Lanes = 1 then
        Lane1 := Lane1 or MgDpModeX1Mode
      else
      begin
        Lane0 := Lane0 or MgDpModeX2Mode;
        Lane1 := Lane1 or MgDpModeX2Mode;
      end;
    TcPinAssignmentA:
      if Lanes = 4 then
      begin
        Lane0 := Lane0 or MgDpModeX2Mode;
        Lane1 := Lane1 or MgDpModeX2Mode;
      end;
    TcPinAssignmentB:
      if Lanes = 2 then
      begin
        Lane0 := Lane0 or MgDpModeX2Mode;
        Lane1 := Lane1 or MgDpModeX2Mode;
      end;
    TcPinAssignmentC, TcPinAssignmentE, TcPinAssignmentD, TcPinAssignmentF:
      if Lanes = 1 then
      begin
        Lane0 := Lane0 or MgDpModeX1Mode;
        Lane1 := Lane1 or MgDpModeX1Mode;
      end
      else
      begin
        Lane0 := Lane0 or MgDpModeX2Mode;
        Lane1 := Lane1 or MgDpModeX2Mode;
      end;
  end;
end;

{ intel_tc_port_get_pin_assignment: none in legacy mode or disconnected. }
function PinAssignmentOf(Port: PIntelTcPort): LongWord;
begin
  if (Port^.Mode = TcModeLegacy) or (Port^.Mode = TcModeDisconnected) then
    Result := TcPinAssignmentNone
  else
    Result := Port^.PinAssignment;
end;

procedure IntelTcProgramDpMode(Port: PIntelTcPort; Lanes: LongInt);
var
  Lane0: LongWord;
  Lane1: LongWord;
begin
  if (Port^.DisplayVersion >= 14) or IntelTcPortInTbtAltMode(Port) then
    Exit;
  if Port^.DisplayVersion >= 12 then
  begin
    Lane0 := IntelDklRead(Port, DklDpModeLane0);
    Lane1 := IntelDklRead(Port, DklDpModeLane1);
  end
  else
  begin
    Lane0 := Port^.Access.Read(Port^.Access.Context, IntelMgDpModeAddress(Port^.TcPort, 0));
    Lane1 := Port^.Access.Read(Port^.Access.Context, IntelMgDpModeAddress(Port^.TcPort, 1));
  end;
  IntelTcDpModeBits(PinAssignmentOf(Port), Lanes, Lane0, Lane1);
  if Port^.DisplayVersion >= 12 then
  begin
    IntelDklWrite(Port, DklDpModeLane0, Lane0);
    IntelDklWrite(Port, DklDpModeLane1, Lane1);
    { WA_14018221282 (display 12 and 13): read back, written again if it
      did not take. }
    if IntelDklRead(Port, DklDpModeLane0) <> Lane0 then
      IntelDklWrite(Port, DklDpModeLane0, Lane0);
    if IntelDklRead(Port, DklDpModeLane1) <> Lane1 then
      IntelDklWrite(Port, DklDpModeLane1, Lane1);
  end
  else
  begin
    Port^.Access.Write(Port^.Access.Context, IntelMgDpModeAddress(Port^.TcPort, 0), Lane0);
    Port^.Access.Write(Port^.Access.Context, IntelMgDpModeAddress(Port^.TcPort, 1), Lane1);
  end;
end;

procedure Call(Step: TIntelTcDdiStep; constref Access: TIntelTcDdiAccess);
begin
  if Assigned(Step) then
    Step(Access.Context);
end;

procedure PowerGet(Port: PIntelTcPort; Power: TIntelTcPower);
begin
  if Assigned(Port^.Access.PowerGet) then
    Port^.Access.PowerGet(Port^.Access.Context, Power, Port^.TcPort);
end;

procedure PowerPut(Port: PIntelTcPort; Power: TIntelTcPower);
begin
  if Assigned(Port^.Access.PowerPut) then
    Port^.Access.PowerPut(Port^.Access.Context, Power, Port^.TcPort);
end;

{ main_link_aux_power_domain_get: below display 14 a Type-C port's
  intel_aux_power_domain, TBT's AUX in TBT-alt, the legacy AUX else. }
procedure MainLinkAuxGet(Port: PIntelTcPort);
begin
  if (Port^.DisplayVersion >= 14) or Port^.MainLinkAuxHeld then
    Exit;
  if IntelTcPortInTbtAltMode(Port) then
    Port^.MainLinkAuxDomain := TcPowerTbtAux
  else
    Port^.MainLinkAuxDomain := TcPowerLegacyAux;
  PowerGet(Port, Port^.MainLinkAuxDomain);
  Port^.MainLinkAuxHeld := True;
end;

procedure MainLinkAuxPut(Port: PIntelTcPort);
begin
  if not Port^.MainLinkAuxHeld then
    Exit;
  Port^.MainLinkAuxHeld := False;
  PowerPut(Port, Port^.MainLinkAuxDomain);
end;

procedure IntelTcDdiPrePllEnable(Port: PIntelTcPort; Lanes: LongInt; constref Access: TIntelTcDdiAccess);
begin
  IntelTcPortGetLink(Port, Lanes);
  Call(Access.UpdateActiveDpll, Access);
  MainLinkAuxGet(Port);
  { The lane count for static and dynamic connections; not for TBT. }
  if not IntelTcPortInTbtAltMode(Port) then
    IntelTcPortSetFiaLaneCount(Port, Lanes);
end;

function IntelTcDdiPreEnableDp(Port: PIntelTcPort; Lanes: LongInt; Mst: Boolean;
  constref Access: TIntelTcDdiAccess): Boolean;
begin
  { tgl_ddi_pre_enable_dp (a Type-C port has no panel power). }
  Call(Access.SetLinkParameters, Access);
  Call(Access.EnableClock, Access);
  if not IntelTcPortInTbtAltMode(Port) and not Port^.DdiIoHeld then
  begin
    PowerGet(Port, TcPowerDdiIo);
    Port^.DdiIoHeld := True;
  end;
  IntelTcProgramDpMode(Port, Lanes);
  Call(Access.EnableTranscoderClock, Access);
  Call(Access.ConfigureTranscoderFunction, Access);
  Call(Access.SetSignalLevels, Access);
  Call(Access.PowerUpLanes, Access);
  if not Mst and Assigned(Access.SetSinkPower) then
    Access.SetSinkPower(Access.Context, True);
  Call(Access.ConfigureSink, Access);
  Result := True;
  if Assigned(Access.StartLinkTraining) then
    Result := Access.StartLinkTraining(Access.Context);
  Call(Access.StopLinkTraining, Access);
  Call(Access.EnableFec, Access);
end;

procedure IntelTcDdiPostDisableDp(Port: PIntelTcPort; Mst, Uhbr: Boolean; constref Access: TIntelTcDdiAccess);
begin
  { intel_ddi_post_disable_dp, display 12 and 13. }
  if Assigned(Access.SetSinkPower) then
    Access.SetSinkPower(Access.Context, False);
  if Port^.DisplayVersion >= 12 then
  begin
    if Mst or Uhbr then
      Call(Access.ClearTranscoderPortMode, Access);
  end
  else if not Mst then
    Call(Access.DisableTranscoderClock, Access);
  Call(Access.DisableBuffer, Access);
  Call(Access.UnconfigureSink, Access);
  if Port^.DisplayVersion >= 12 then
    Call(Access.DisableTranscoderClock, Access);
  if Port^.DdiIoHeld then
  begin
    Port^.DdiIoHeld := False;
    PowerPut(Port, TcPowerDdiIo);
  end;
  Call(Access.DisableClock, Access);
end;

procedure IntelTcDdiPostPllDisable(Port: PIntelTcPort; constref Access: TIntelTcDdiAccess);
begin
  MainLinkAuxPut(Port);
  IntelTcPortPutLink(Port);
end;

function IntelTcDdiEnable(Port: PIntelTcPort; Lanes: LongInt; constref Access: TIntelTcDdiAccess): Boolean;
begin
  IntelTcDdiPrePllEnable(Port, Lanes, Access);
  Call(Access.EnablePll, Access);
  Result := IntelTcDdiPreEnableDp(Port, Lanes, False, Access);
end;

procedure IntelTcDdiDisable(Port: PIntelTcPort; Uhbr: Boolean; constref Access: TIntelTcDdiAccess);
begin
  IntelTcDdiPostDisableDp(Port, False, Uhbr, Access);
  Call(Access.DisablePll, Access);
  IntelTcDdiPostPllDisable(Port, Access);
end;

procedure IntelTcMstPrePllEnable(Port: PIntelTcPort; Lanes, ActiveStreams: LongInt;
  constref Access: TIntelTcDdiAccess);
begin
  if ActiveStreams = 0 then
    IntelTcDdiPrePllEnable(Port, Lanes, Access)
  else
    { The port PLL's state for a later stream, as for the first. }
    Call(Access.UpdateActiveDpll, Access);
end;

procedure IntelTcMstPostPllDisable(Port: PIntelTcPort; ActiveStreams: LongInt; constref Access: TIntelTcDdiAccess);
begin
  if ActiveStreams = 0 then
    IntelTcDdiPostPllDisable(Port, Access);
end;

function Gen11TcHotplugEnable(TcPort: LongInt): LongWord;
begin
  Result := LongWord(8) shl (LongWord(TcPort) * 4);
end;

function Gen11TcHotplugLongDetect(TcPort: LongInt): LongWord;
begin
  Result := LongWord(2) shl (LongWord(TcPort) * 4);
end;

function Gen11TcHotplugShortDetect(TcPort: LongInt): LongWord;
begin
  Result := LongWord(1) shl (LongWord(TcPort) * 4);
end;

{ intel_get_hpd_pins over the Type-C pins. }
procedure GetPins(Trigger, Control: LongWord; South: Boolean; var Pins, LongPins: LongWord);
var
  TcPort: LongInt;
  Bits: LongWord;
begin
  for TcPort := 0 to MaximumTcPorts - 1 do
  begin
    if South then
      Bits := SouthTcHotplugBit(TcPort)
    else
      Bits := TcHotplugBit(TcPort) or TbtHotplugBit(TcPort);
    if (Bits and Trigger) = 0 then
      Continue;
    Pins := Pins or (LongWord(1) shl TcPort);
    { gen11_port_hotplug_long_detect and icp_tc_port_hotplug_long_detect
      read the same field layout. }
    if (Control and Gen11TcHotplugLongDetect(TcPort)) <> 0 then
      LongPins := LongPins or (LongWord(1) shl TcPort);
  end;
end;

procedure DecodeGen11TcHotplug(Iir, TcControl, TbtControl: LongWord; var Pins, LongPins: LongWord);
var
  TcMask: LongWord;
  TbtMask: LongWord;
begin
  TcMask := Gen11TcHotplugIrqBits((LongWord(1) shl MaximumTcPorts) - 1) and $FFFF0000;
  TbtMask := Gen11TcHotplugIrqBits((LongWord(1) shl MaximumTcPorts) - 1) and $FFFF;
  if (Iir and TcMask) <> 0 then
    GetPins(Iir and TcMask, TcControl, False, Pins, LongPins);
  if (Iir and TbtMask) <> 0 then
    GetPins(Iir and TbtMask, TbtControl, False, Pins, LongPins);
end;

procedure DecodeIcpTcHotplug(SouthIir, SouthTcControl: LongWord; var Pins, LongPins: LongWord);
var
  Trigger: LongWord;
begin
  Trigger := SouthIir and IcpTcHotplugIrqBits((LongWord(1) shl MaximumTcPorts) - 1);
  if Trigger <> 0 then
    GetPins(Trigger, SouthTcControl, True, Pins, LongPins);
end;

function Gen11TcHotplugIrqBits(Ports: LongWord): LongWord;
var
  TcPort: LongInt;
begin
  Result := 0;
  for TcPort := 0 to MaximumTcPorts - 1 do
    if (Ports and (LongWord(1) shl TcPort)) <> 0 then
      Result := Result or TcHotplugBit(TcPort) or TbtHotplugBit(TcPort);
end;

function IcpTcHotplugIrqBits(Ports: LongWord): LongWord;
var
  TcPort: LongInt;
begin
  Result := 0;
  for TcPort := 0 to MaximumTcPorts - 1 do
    if (Ports and (LongWord(1) shl TcPort)) <> 0 then
      Result := Result or SouthTcHotplugBit(TcPort);
end;

function Gen11HotplugMaskValue(OldMask, AllPorts, Enabled: LongWord): LongWord;
var
  Hotplug: LongWord;
begin
  { intel_de_rmw(IMR, hotplug_irqs, ~enabled_irqs & hotplug_irqs). }
  Hotplug := Gen11TcHotplugIrqBits(AllPorts);
  Result := (OldMask and not Hotplug) or (not Gen11TcHotplugIrqBits(Enabled) and Hotplug);
end;

function TcHotplugControlValue(OldControl, Ports: LongWord): LongWord;
var
  TcPort: LongInt;
  Clear: LongWord;
  SetBits: LongWord;
begin
  Clear := 0;
  SetBits := 0;
  for TcPort := 0 to MaximumTcPorts - 1 do
  begin
    Clear := Clear or Gen11TcHotplugEnable(TcPort);
    if (Ports and (LongWord(1) shl TcPort)) <> 0 then
      SetBits := SetBits or Gen11TcHotplugEnable(TcPort);
  end;
  Result := (OldControl and not Clear) or SetBits;
end;

function IntelDpOobHotplugEvent(var LastState, EventBits: LongWord; Pin: LongInt; HpdHigh: Boolean): Boolean;
var
  Bit: LongWord;
begin
  Bit := LongWord(1) shl Pin;
  Result := HpdHigh <> ((LastState and Bit) <> 0);
  if not Result then
    Exit;
  EventBits := EventBits or Bit;
  if HpdHigh then
    LastState := LastState or Bit
  else
    LastState := LastState and not Bit;
end;

function IntelTcDdiHotplug(Port: PIntelTcPort; State, Retries: LongInt; Mst: Boolean;
  out LinkResetScheduled: Boolean): LongInt;
begin
  Result := State;
  LinkResetScheduled := IntelTcPortLinkReset(Port);
  if (Result = IntelHotplugUnchanged) and (Retries < TcHotplugRetries) and not Mst then
    Result := IntelHotplugRetry;
end;

end.
