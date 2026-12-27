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
  The display's Type-C ports (Linux 7.3.7's i915 intel_tc.c, display
  versions 11 to 13: Ice Lake, Tiger Lake, Alder Lake-P): a Type-C
  port's PHY is shared with USB and Thunderbolt, and the display must
  take it over through the FIA (Flexible IO Adapter) and the TCSS before
  using it. A port is in one of four modes:

    disconnected  nothing;
    TBT-alt       the PHY is the Thunderbolt controller's (DP tunnelled
                  from a DP-IN adapter), not owned by the display;
    DP-alt        a DisplayPort alternate mode sink: the display owns
                  the PHY, its lanes as the IOM assigned them (the FIA's
                  lane assignment or pin assignment);
    legacy        a fixed DP or HDMI connector wired to the PHY (the
                  VBT's legacy flag; the live state can correct it).

  The live state (which mode a sink is in) is the FIA's
  PORT_TX_DFLEXDPSP live bits and the PCH's SDEISR on ICL and TGL, the
  north display's GEN11_DE_HPD_ISR TC/TBT bits and SDEISR on ADL-P. The
  PHY is ready when the FIA's DFLEXDPPMS (ADL-P: TCSS_DDI_STATUS) says
  so, owned when DFLEXDPCSSS's NOT_SAFE bit (ADL-P: DDI_BUF_CTL's
  TC_PHY_OWNERSHIP) is set. Connect takes ownership, reads the pin
  configuration (max lanes) and checks the live state and lanes again;
  disconnect gives it back. TC-cold is blocked while the port is used
  (a power domain reference: TC_COLD_OFF, or the port's legacy AUX power
  on ADL-P outside TBT-alt).

  Plain Pascal over register and power callbacks (TIntelTcAccess): the
  host test (make intel-gpu-test) replays the flows against a model FIA,
  the driver (Drivers.IntelTypecPortSetup) gives it the MMIO.
}
unit Drivers.IntelTypecPorts;

{$mode objfpc}

interface

const
  { enum tc_port_mode. }
  TcModeDisconnected = 0;
  TcModeTbtAlt = 1;
  TcModeDpAlt = 2;
  TcModeLegacy = 3;
  { enum intel_tc_pin_assignment. }
  TcPinAssignmentNone = 0;
  TcPinAssignmentA = 1;
  TcPinAssignmentB = 2;
  TcPinAssignmentC = 3;
  TcPinAssignmentD = 4;
  TcPinAssignmentE = 5;
  TcPinAssignmentF = 6;

  { The registers (intel_display_regs.h, intel_mg_phy_regs.h). }
  Fia1Base = $163000;
  Fia2Base = $16E000;
  Fia3Base = $16F000;
  PortTxDflexPa1 = $00880;
  PortTxDflexDpPms = $00890;
  PortTxDflexDpCsss = $00894;
  PortTxDflexDpSp = $008A0;
  PortTxDflexDpMle1 = $008C0;
  ModularFiaMask = LongWord(1) shl 4;
  TcssDdiStatus1 = $161500;
  TcssDdiStatusReady = LongWord(1) shl 2;
  TcssDdiStatusHpdLiveTbt = LongWord(1) shl 1;
  TcssDdiStatusHpdLiveAlt = LongWord(1) shl 0;
  Gen11DeHpdIsr = $44470;
  SouthDisplayEngineIsr = $C4000;
  DdiBufCtlA = $64000;
  DdiBufCtlStride = $100;
  DdiBufCtlEnable = LongWord(1) shl 31;
  DdiBufCtlTcPhyOwnership = LongWord(1) shl 6;
  { The first Type-C port: PORT_TC1 = PORT_D from display 12, port C on
  Ice Lake (intel_port_to_tc). }
  FirstTypecDdiPort = 3;
  IceLakeFirstTypecDdiPort = 2;

type
  { The power domains intel_tc.c takes. }
  TIntelTcPower = (TcPowerDisplayCore, TcPowerPortLanes, TcPowerLegacyAux, TcPowerTcColdOff,
    { The modeset's: the main link's AUX in TBT-alt (intel_aux_power_domain)
      and the port's DDI IO (ddi_io_power_domain). }
    TcPowerTbtAux, TcPowerDdiIo);

  TIntelTcAccess = record
    Context: Pointer;
    Read: function(Context: Pointer; Address: LongWord): LongWord;
    Write: procedure(Context: Pointer; Address, Value: LongWord);
    { intel_display_power_get / _put on the port's domain. }
    PowerGet: procedure(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
    PowerPut: procedure(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
    Delay: procedure(Context: Pointer; Microseconds: LongWord);
  end;

  PIntelTcPort = ^TIntelTcPort;
  TIntelTcPort = record
    Access: TIntelTcAccess;
    { DISPLAY_VER: 11 ICL, 12 TGL, 13 ADL-P. }
    DisplayVersion: LongWord;
    { tc_port: 0 for TC1. }
    TcPort: LongInt;
    LegacyPort: Boolean;
    LaneReversal: Boolean;
    Mode: LongWord;
    InitMode: LongWord;
    Fia: LongInt;
    FiaIndex: LongInt;
    PinAssignment: LongWord;
    MaximumLanes: LongWord;
    LinkReferences: LongInt;
    { The TC-cold block held while connected (lock_wakeref), on which
      domain. }
    ColdBlocked: Boolean;
    ColdDomain: TIntelTcPower;
    { For the log: "D/TC#1". }
    Name: array[0..15] of Char;
    { What the last connect said, for the log. }
    LastProblem: PChar;
    { The delayed works the owner runs: disconnect_phy_work (1 s after
      an unlock with no link) and link_reset_work (2 s after a DP-alt
      sink left a lit link). }
    DisconnectPending: Boolean;
    LinkResetPending: Boolean;
    { The modeset's references (Drivers.IntelTypecLinks): aux_wakeref
      on its domain, ddi_io_wakeref. }
    MainLinkAuxHeld: Boolean;
    MainLinkAuxDomain: TIntelTcPower;
    DdiIoHeld: Boolean;
  end;

function TcModeName(Mode: LongWord): PChar;
function TcPinAssignmentLetter(Pin: LongWord): Char;
function FiaBase(Fia: LongInt): LongWord;
function DdiBufCtl(DdiPort: LongInt): LongWord;
{ The DDI port of a Type-C port. }
function IntelTcDdiPort(DisplayVersion: LongWord; TcPort: LongInt): LongInt;
{ intel_ddi_init's is_legacy: neither Type-C USB nor Thunderbolt in the
  VBT (version 195 and 209 bits), or HDMI without DP on a Type-C port. }
function IntelTcIsLegacy(SupportsTypecUsb, SupportsThunderbolt, HasHdmi, HasDp: Boolean): Boolean;
{ The HPD bits of a Type-C port (hpd_gen11's, hpd_icp's). }
function TcHotplugBit(TcPort: LongInt): LongWord;
function TbtHotplugBit(TcPort: LongInt): LongWord;
function SouthTcHotplugBit(TcPort: LongInt): LongWord;

{ intel_tc_port_init: the FIA found (tc_phy_init), the mode read out
  (intel_tc_port_init_mode, which connects a disabled port's PHY at one
  lane and keeps a link reference until sanitize). }
procedure IntelTcPortInit(Port: PIntelTcPort; constref Access: TIntelTcAccess; DisplayVersion: LongWord;
  TcPort: LongInt; Legacy: Boolean);
{ The mode as the hardware has it, nothing changed (no ownership taken,
  no power domain held: the Access needs no power callbacks): for the
  log and the takeover, which keeps the firmware's state. }
procedure IntelTcPortReadOut(Port: PIntelTcPort; constref Access: TIntelTcAccess; DisplayVersion: LongWord;
  TcPort: LongInt; Legacy: Boolean);
{ intel_tc_port_sanitize_mode: Active the port drives a stream now. }
procedure IntelTcPortSanitizeMode(Port: PIntelTcPort; Active: Boolean);
{ The live mode mask (BIT(TcMode*)). }
function IntelTcLiveStatus(Port: PIntelTcPort): LongWord;
{ intel_tc_port_connected (with a link or lock held). }
function IntelTcPortConnected(Port: PIntelTcPort): Boolean;
{ __intel_tc_port_lock's mode update and intel_tc_port_get_link /
  _put_link (the PHY disconnected right away when the last link goes,
  as the flush of the disconnect work does). }
procedure IntelTcPortLock(Port: PIntelTcPort; RequiredLanes: LongInt);
procedure IntelTcPortUnlock(Port: PIntelTcPort);
procedure IntelTcPortGetLink(Port: PIntelTcPort; RequiredLanes: LongInt);
procedure IntelTcPortPutLink(Port: PIntelTcPort);
{ The disconnect work: an idle connected PHY handed back. }
procedure IntelTcPortDisconnectIdle(Port: PIntelTcPort);
{ intel_tc_port_flush_work: a pending disconnect run now. }
procedure IntelTcPortFlushWork(Port: PIntelTcPort);
{ intel_tc_port_link_reset: True (and the reset work pending) when the
  link needs a reset. The work (IntelTcPortLinkResetWork) answers
  whether the reset commit is still needed. }
function IntelTcPortLinkReset(Port: PIntelTcPort): Boolean;
function IntelTcPortLinkResetWork(Port: PIntelTcPort): Boolean;
procedure IntelTcPortCancelLinkReset(Port: PIntelTcPort);
{ intel_tc_port_suspend: the reset work cancelled, the disconnect run. }
procedure IntelTcPortSuspend(Port: PIntelTcPort);
function IntelTcPortInTbtAltMode(Port: PIntelTcPort): Boolean;
function IntelTcPortInLegacyMode(Port: PIntelTcPort): Boolean;
{ intel_tc_port_link_needs_reset: a DP-alt link whose sink left. }
function IntelTcPortLinkNeedsReset(Port: PIntelTcPort): Boolean;
function IntelTcPortMaximumLanes(Port: PIntelTcPort): LongWord;
{ intel_tc_port_set_fia_lane_count: DFLEXDPMLE1 for the lanes used. }
procedure IntelTcPortSetFiaLaneCount(Port: PIntelTcPort; RequiredLanes: LongInt);
{ tc_phy_is_connected with the port PLL's kind (MG PHY: True, the TBT
  PLL: False). }
function IntelTcPhyIsConnected(Port: PIntelTcPort; MgPhyPll: Boolean): Boolean;

implementation

uses
  Runtime.Memory;

const
  BitDisconnected = LongWord(1) shl TcModeDisconnected;
  BitTbtAlt = LongWord(1) shl TcModeTbtAlt;
  BitDpAlt = LongWord(1) shl TcModeDpAlt;
  BitLegacy = LongWord(1) shl TcModeLegacy;
  { GEN11_DE_TC_HOTPLUG_MASK and GEN11_DE_TBT_HOTPLUG_MASK (TC1..TC6). }
  Gen11TcHotplugMask = LongWord($3F) shl 16;
  Gen11TbtHotplugMask = LongWord($3F);

function TcModeName(Mode: LongWord): PChar;
begin
  case Mode of
    TcModeDisconnected: Result := 'disconnected';
    TcModeTbtAlt: Result := 'tbt-alt';
    TcModeDpAlt: Result := 'dp-alt';
    TcModeLegacy: Result := 'legacy';
  else
    Result := 'invalid';
  end;
end;

function TcPinAssignmentLetter(Pin: LongWord): Char;
begin
  if (Pin = TcPinAssignmentNone) or (Pin > TcPinAssignmentF) then
    Result := '-'
  else
    Result := Char(Ord('A') + Pin - TcPinAssignmentA);
end;

function FiaBase(Fia: LongInt): LongWord;
begin
  { _PICK_EVEN_2RANGES(fia, 1, FIA1, FIA1, FIA2, FIA3). }
  if Fia < 1 then
    Result := Fia1Base
  else
    Result := Fia2Base + LongWord(Fia - 1) * (Fia3Base - Fia2Base);
end;

function DdiBufCtl(DdiPort: LongInt): LongWord;
begin
  Result := DdiBufCtlA + LongWord(DdiPort) * DdiBufCtlStride;
end;

function TcHotplugBit(TcPort: LongInt): LongWord;
begin
  Result := LongWord(1) shl (16 + TcPort);
end;

function TbtHotplugBit(TcPort: LongInt): LongWord;
begin
  Result := LongWord(1) shl TcPort;
end;

function SouthTcHotplugBit(TcPort: LongInt): LongWord;
begin
  Result := LongWord(1) shl (24 + TcPort);
end;

function BitCount(Value: LongWord): LongInt;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, LongInt(Value and 1));
    Value := Value shr 1;
  end;
end;

function ReadRegister(Port: PIntelTcPort; Address: LongWord): LongWord;
begin
  Result := Port^.Access.Read(Port^.Access.Context, Address);
end;

procedure WriteRegister(Port: PIntelTcPort; Address, Value: LongWord);
begin
  Port^.Access.Write(Port^.Access.Context, Address, Value);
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

function DdiPort(Port: PIntelTcPort): LongInt;
begin
  Result := IntelTcDdiPort(Port^.DisplayVersion, Port^.TcPort);
end;

function IntelTcDdiPort(DisplayVersion: LongWord; TcPort: LongInt): LongInt;
begin
  if DisplayVersion >= 12 then
    Result := FirstTypecDdiPort + TcPort
  else
    Result := IceLakeFirstTypecDdiPort + TcPort;
end;

function IntelTcIsLegacy(SupportsTypecUsb, SupportsThunderbolt, HasHdmi, HasDp: Boolean): Boolean;
begin
  Result := not SupportsTypecUsb and not SupportsThunderbolt;
  if not Result and HasHdmi then
    Result := not HasDp;
end;

{ cold_off_domain. }
function ColdOffDomain(Port: PIntelTcPort): TIntelTcPower;
begin
  case Port^.DisplayVersion of
    11:
      if Port^.LegacyPort then
        Result := TcPowerLegacyAux
      else
        Result := TcPowerTcColdOff;
    12:
      Result := TcPowerTcColdOff;
  else
    if Port^.Mode <> TcModeTbtAlt then
      Result := TcPowerLegacyAux
    else
      Result := TcPowerTcColdOff;
  end;
end;

procedure ColdBlock(Port: PIntelTcPort);
begin
  Port^.ColdDomain := ColdOffDomain(Port);
  PowerGet(Port, Port^.ColdDomain);
  Port^.ColdBlocked := True;
end;

procedure ColdUnblock(Port: PIntelTcPort);
begin
  if not Port^.ColdBlocked then
    Exit;
  PowerPut(Port, Port^.ColdDomain);
  Port^.ColdBlocked := False;
end;

{ hpd_live_status. }
function LiveStatus(Port: PIntelTcPort): LongWord;
var
  Fia: LongWord;
  Pch: LongWord;
  Cpu: LongWord;
  Domain: TIntelTcPower;
begin
  Result := 0;
  if Port^.DisplayVersion >= 13 then
  begin
    PowerGet(Port, TcPowerDisplayCore);
    Cpu := ReadRegister(Port, Gen11DeHpdIsr);
    Pch := ReadRegister(Port, SouthDisplayEngineIsr);
    PowerPut(Port, TcPowerDisplayCore);
    if (Cpu and (TcHotplugBit(Port^.TcPort) and Gen11TcHotplugMask)) <> 0 then
      Result := Result or BitDpAlt;
    if (Cpu and (TbtHotplugBit(Port^.TcPort) and Gen11TbtHotplugMask)) <> 0 then
      Result := Result or BitTbtAlt;
    if (Pch and SouthTcHotplugBit(Port^.TcPort)) <> 0 then
      Result := Result or BitLegacy;
    Exit;
  end;
  Domain := ColdOffDomain(Port);
  PowerGet(Port, Domain);
  Fia := ReadRegister(Port, FiaBase(Port^.Fia) + PortTxDflexDpSp);
  Pch := ReadRegister(Port, SouthDisplayEngineIsr);
  PowerPut(Port, Domain);
  { TC-cold: nothing connected. }
  if Fia = $FFFFFFFF then
    Exit;
  if (Fia and (LongWord(1) shl (Port^.FiaIndex * 8 + 6))) <> 0 then
    Result := Result or BitTbtAlt;
  if (Fia and (LongWord(1) shl (Port^.FiaIndex * 8 + 5))) <> 0 then
    Result := Result or BitDpAlt;
  if (Pch and SouthTcHotplugBit(Port^.TcPort)) <> 0 then
    Result := Result or BitLegacy;
end;

function IntelTcLiveStatus(Port: PIntelTcPort): LongWord;
begin
  Result := LiveStatus(Port);
end;

{ is_ready. }
function PhyIsReady(Port: PIntelTcPort): Boolean;
var
  Value: LongWord;
begin
  if Port^.DisplayVersion >= 13 then
    Value := ReadRegister(Port, TcssDdiStatus1 + LongWord(Port^.TcPort) * 4)
  else
    Value := ReadRegister(Port, FiaBase(Port^.Fia) + PortTxDflexDpPms);
  if Value = $FFFFFFFF then
    Exit(False);
  if Port^.DisplayVersion >= 13 then
    Result := (Value and TcssDdiStatusReady) <> 0
  else
    Result := (Value and (LongWord(1) shl Port^.FiaIndex)) <> 0;
end;

{ take_ownership. }
function TakeOwnership(Port: PIntelTcPort; Take: Boolean): Boolean;
var
  Address: LongWord;
  Value: LongWord;
begin
  if Port^.DisplayVersion >= 13 then
  begin
    Address := DdiBufCtl(DdiPort(Port));
    Value := ReadRegister(Port, Address) and not DdiBufCtlTcPhyOwnership;
    if Take then
      Value := Value or DdiBufCtlTcPhyOwnership;
    WriteRegister(Port, Address, Value);
    Exit(True);
  end;
  Address := FiaBase(Port^.Fia) + PortTxDflexDpCsss;
  Value := ReadRegister(Port, Address);
  if Value = $FFFFFFFF then
    Exit(False);
  Value := Value and not (LongWord(1) shl Port^.FiaIndex);
  if Take then
    Value := Value or (LongWord(1) shl Port^.FiaIndex);
  WriteRegister(Port, Address, Value);
  Result := True;
end;

{ is_owned. }
function PhyIsOwned(Port: PIntelTcPort): Boolean;
var
  Value: LongWord;
begin
  if Port^.DisplayVersion >= 13 then
    Exit((ReadRegister(Port, DdiBufCtl(DdiPort(Port))) and DdiBufCtlTcPhyOwnership) <> 0);
  Value := ReadRegister(Port, FiaBase(Port^.Fia) + PortTxDflexDpCsss);
  if Value = $FFFFFFFF then
    Exit(False);
  Result := (Value and (LongWord(1) shl Port^.FiaIndex)) <> 0;
end;

{ get_pin_assignment (display 11 to 13: DFLEXPA1). }
function ReadPinAssignment(Port: PIntelTcPort): LongWord;
var
  Value: LongWord;
begin
  if Port^.Mode = TcModeTbtAlt then
    Exit(TcPinAssignmentNone);
  PowerGet(Port, TcPowerDisplayCore);
  Value := ReadRegister(Port, FiaBase(Port^.Fia) + PortTxDflexPa1);
  PowerPut(Port, TcPowerDisplayCore);
  Result := (Value shr (Port^.FiaIndex * 4)) and $F;
end;

{ icl_get_max_lane_count: the FIA's lane assignment. }
function MaximumLaneCount(Port: PIntelTcPort): LongWord;
var
  Mask: LongWord;
begin
  if Port^.Mode <> TcModeDpAlt then
    Exit(4);
  PowerGet(Port, TcPowerDisplayCore);
  Mask := ReadRegister(Port, FiaBase(Port^.Fia) + PortTxDflexDpSp);
  PowerPut(Port, TcPowerDisplayCore);
  Mask := (Mask shr (Port^.FiaIndex * 8)) and $F;
  case Mask of
    $3, $C: Result := 2;
    $F: Result := 4;
  else
    { 1, 2, 4, 8, and anything unexpected (MISSING_CASE falls through). }
    Result := 1;
  end;
end;

procedure ReadPinConfiguration(Port: PIntelTcPort);
begin
  Port^.PinAssignment := ReadPinAssignment(Port);
  Port^.MaximumLanes := MaximumLaneCount(Port);
end;

function IntelTcPortMaximumLanes(Port: PIntelTcPort): LongWord;
begin
  Result := Port^.MaximumLanes;
end;

{ tc_port_fixup_legacy_flag. }
procedure FixupLegacyFlag(Port: PIntelTcPort; LiveMask: LongWord);
var
  Valid: LongWord;
begin
  if BitCount(LiveMask) <> 1 then
    Exit;
  if Port^.LegacyPort then
    Valid := BitLegacy
  else
    Valid := BitDpAlt or BitTbtAlt;
  if (LiveMask and not Valid) = 0 then
    Exit;
  { The live status wins over the VBT. }
  Port^.LegacyPort := not Port^.LegacyPort;
end;

{ hpd_mask_to_tc_mode: the highest bit. }
function MaskToMode(Mask: LongWord): LongWord;
begin
  if Mask = 0 then
    Exit(TcModeDisconnected);
  Result := 31;
  while (Mask and (LongWord(1) shl Result)) = 0 do
    Dec(Result);
end;

function DefaultMode(Port: PIntelTcPort): LongWord;
begin
  if Port^.LegacyPort then
    Result := TcModeLegacy
  else
    Result := TcModeTbtAlt;
end;

function TargetModeOf(Port: PIntelTcPort; Mask: LongWord): LongWord;
begin
  Result := MaskToMode(Mask);
  if Result = TcModeDisconnected then
    Result := DefaultMode(Port);
end;

function PhyOwnedByDisplay(IsReady, IsOwned: Boolean): Boolean;
begin
  { Display versions below 20. }
  Result := IsReady and IsOwned;
end;

function WaitForReady(Port: PIntelTcPort): Boolean;
var
  Waited: LongWord;
begin
  if not Assigned(Port^.Access.Delay) then
    Exit(PhyIsReady(Port));
  Waited := 0;
  repeat
    if PhyIsReady(Port) then
      Exit(True);
    if Assigned(Port^.Access.Delay) then
      Port^.Access.Delay(Port^.Access.Context, 1000);
    Inc(Waited, 1000);
  until Waited >= 500000;
  Port^.LastProblem := 'timeout waiting for PHY ready';
  Result := False;
end;

{ tc_phy_get_current_mode. }
function CurrentMode(Port: PIntelTcPort): LongWord;
var
  LiveMode: LongWord;
  IsReady: Boolean;
  IsOwned: Boolean;
begin
  LiveMode := MaskToMode(LiveStatus(Port));
  { The IOM brings a legacy port's PHY up at boot and resume. }
  if Port^.LegacyPort then
    WaitForReady(Port);
  IsReady := PhyIsReady(Port);
  IsOwned := PhyIsOwned(Port);
  if not PhyOwnedByDisplay(IsReady, IsOwned) then
  begin
    { get_tc_mode_in_phy_not_owned_state. }
    case LiveMode of
      TcModeLegacy: Result := TcModeDisconnected;
      TcModeDpAlt, TcModeTbtAlt: Result := TcModeTbtAlt;
    else
      if Port^.LegacyPort then
        Result := TcModeDisconnected
      else
        Result := TcModeTbtAlt;
    end;
  end
  else
  begin
    { get_tc_mode_in_phy_owned_state. }
    case LiveMode of
      TcModeLegacy, TcModeDpAlt: Result := LiveMode;
    else
      if Port^.LegacyPort then
        Result := TcModeLegacy
      else
        Result := TcModeDpAlt;
    end;
  end;
end;

{ tc_phy_verify_legacy_or_dp_alt_mode. }
function VerifyLegacyOrDpAlt(Port: PIntelTcPort; RequiredLanes: LongInt): Boolean;
begin
  if Port^.Mode = TcModeLegacy then
    Exit(True);
  { The sink may have just gone. }
  if (LiveStatus(Port) and BitDpAlt) = 0 then
  begin
    Port^.LastProblem := 'PHY sudden disconnect';
    Exit(False);
  end;
  if LongInt(Port^.MaximumLanes) < RequiredLanes then
  begin
    Port^.LastProblem := 'PHY max lanes below the required lanes';
    Exit(False);
  end;
  Result := True;
end;

{ icl_tc_phy_connect (ICL, TGL). }
function IclConnect(Port: PIntelTcPort; RequiredLanes: LongInt): Boolean;
begin
  ColdBlock(Port);
  if Port^.Mode = TcModeTbtAlt then
  begin
    ReadPinConfiguration(Port);
    Exit(True);
  end;
  if (not PhyIsReady(Port) or not TakeOwnership(Port, True)) and (Port^.Mode <> TcModeLegacy) then
  begin
    Port^.LastProblem := 'can''t take PHY ownership';
    ColdUnblock(Port);
    Exit(False);
  end;
  ReadPinConfiguration(Port);
  if not VerifyLegacyOrDpAlt(Port, RequiredLanes) then
  begin
    TakeOwnership(Port, False);
    ColdUnblock(Port);
    Exit(False);
  end;
  Result := True;
end;

{ adlp_tc_phy_connect. }
function AdlpConnect(Port: PIntelTcPort; RequiredLanes: LongInt): Boolean;
begin
  if Port^.Mode = TcModeTbtAlt then
  begin
    ColdBlock(Port);
    ReadPinConfiguration(Port);
    Exit(True);
  end;
  PowerGet(Port, TcPowerPortLanes);
  Result := False;
  if not TakeOwnership(Port, True) and (Port^.Mode <> TcModeLegacy) then
    Port^.LastProblem := 'can''t take PHY ownership'
  else if not PhyIsReady(Port) and (Port^.Mode <> TcModeLegacy) then
  begin
    Port^.LastProblem := 'PHY not ready';
    TakeOwnership(Port, False);
  end
  else
  begin
    ColdBlock(Port);
    ReadPinConfiguration(Port);
    if VerifyLegacyOrDpAlt(Port, RequiredLanes) then
      Result := True
    else
    begin
      ColdUnblock(Port);
      TakeOwnership(Port, False);
    end;
  end;
  PowerPut(Port, TcPowerPortLanes);
end;

function PhyConnect(Port: PIntelTcPort; RequiredLanes: LongInt): Boolean;
begin
  if Port^.DisplayVersion >= 13 then
    Result := AdlpConnect(Port, RequiredLanes)
  else
    Result := IclConnect(Port, RequiredLanes);
end;

procedure PhyDisconnectOps(Port: PIntelTcPort);
begin
  if Port^.DisplayVersion >= 13 then
  begin
    PowerGet(Port, TcPowerPortLanes);
    ColdUnblock(Port);
    if Port^.Mode in [TcModeLegacy, TcModeDpAlt] then
      TakeOwnership(Port, False);
    PowerPut(Port, TcPowerPortLanes);
    Exit;
  end;
  if Port^.Mode in [TcModeLegacy, TcModeDpAlt] then
    TakeOwnership(Port, False);
  ColdUnblock(Port);
end;

{ tc_phy_connect: the target mode, then the default if that fails. }
procedure TcPhyConnect(Port: PIntelTcPort; RequiredLanes: LongInt);
var
  Mask: LongWord;
  Connected: Boolean;
begin
  Mask := LiveStatus(Port);
  FixupLegacyFlag(Port, Mask);
  Port^.Mode := TargetModeOf(Port, Mask);
  Connected := PhyConnect(Port, RequiredLanes);
  if not Connected and (Port^.Mode <> DefaultMode(Port)) then
  begin
    Port^.Mode := DefaultMode(Port);
    PhyConnect(Port, RequiredLanes);
  end;
end;

procedure TcPhyDisconnect(Port: PIntelTcPort);
begin
  if Port^.Mode <> TcModeDisconnected then
  begin
    PhyDisconnectOps(Port);
    Port^.Mode := TcModeDisconnected;
  end;
end;

procedure ResetMode(Port: PIntelTcPort; RequiredLanes: LongInt; ForceDisconnect: Boolean);
begin
  TcPhyDisconnect(Port);
  if not ForceDisconnect then
    TcPhyConnect(Port, RequiredLanes);
end;

function NeedsReset(Port: PIntelTcPort): Boolean;
begin
  Result := TargetModeOf(Port, LiveStatus(Port)) <> Port^.Mode;
end;

procedure UpdateMode(Port: PIntelTcPort; RequiredLanes: LongInt; ForceDisconnect: Boolean);
begin
  if ForceDisconnect or NeedsReset(Port) then
    ResetMode(Port, RequiredLanes, ForceDisconnect);
end;

function PortIsEnabled(Port: PIntelTcPort): Boolean;
begin
  PowerGet(Port, TcPowerPortLanes);
  Result := (ReadRegister(Port, DdiBufCtl(DdiPort(Port))) and DdiBufCtlEnable) <> 0;
  PowerPut(Port, TcPowerPortLanes);
end;

procedure WriteName(Port: PIntelTcPort);
begin
  ZeroMemory(@Port^.Name[0], SizeOf(Port^.Name));
  Port^.Name[0] := Char(Ord('A') + DdiPort(Port));
  Port^.Name[1] := '/';
  Port^.Name[2] := 'T';
  Port^.Name[3] := 'C';
  Port^.Name[4] := '#';
  Port^.Name[5] := Char(Ord('1') + Port^.TcPort);
end;

{ get_hw_state. }
procedure GetHardwareState(Port: PIntelTcPort);
var
  Domain: TIntelTcPower;
begin
  Domain := TcPowerTcColdOff;
  if Port^.DisplayVersion >= 13 then
    PowerGet(Port, TcPowerPortLanes)
  else
  begin
    Domain := ColdOffDomain(Port);
    PowerGet(Port, Domain);
  end;
  Port^.Mode := CurrentMode(Port);
  if Port^.Mode <> TcModeDisconnected then
  begin
    ColdBlock(Port);
    ReadPinConfiguration(Port);
  end;
  if Port^.DisplayVersion >= 13 then
    PowerPut(Port, TcPowerPortLanes)
  else
    PowerPut(Port, Domain);
end;

procedure LoadFiaParameters(Port: PIntelTcPort);
var
  Value: LongWord;
  Modular: Boolean;
begin
  { tc_phy_load_fia_params: ICL one FIA, TGL as FIA1 says, ADL-P modular. }
  Modular := False;
  case Port^.DisplayVersion of
    12:
      begin
        PowerGet(Port, TcPowerTcColdOff);
        Value := ReadRegister(Port, Fia1Base + PortTxDflexDpSp);
        PowerPut(Port, TcPowerTcColdOff);
        Modular := (Value <> $FFFFFFFF) and ((Value and ModularFiaMask) <> 0);
      end;
    13:
      Modular := True;
  end;
  if Modular then
  begin
    Port^.Fia := Port^.TcPort div 2;
    Port^.FiaIndex := Port^.TcPort mod 2;
  end
  else
  begin
    Port^.Fia := 0;
    Port^.FiaIndex := Port^.TcPort;
  end;
end;

procedure IntelTcPortReadOut(Port: PIntelTcPort; constref Access: TIntelTcAccess; DisplayVersion: LongWord;
  TcPort: LongInt; Legacy: Boolean);
begin
  ZeroMemory(Port, SizeOf(Port^));
  Port^.Access := Access;
  Port^.Access.PowerGet := nil;
  Port^.Access.PowerPut := nil;
  Port^.Access.Delay := nil;
  Port^.DisplayVersion := DisplayVersion;
  Port^.TcPort := TcPort;
  Port^.LegacyPort := Legacy;
  WriteName(Port);
  LoadFiaParameters(Port);
  { tc_phy_get_current_mode (with no Delay, no wait for a legacy PHY). }
  Port^.Mode := CurrentMode(Port);
  if Port^.Mode <> TcModeDisconnected then
    ReadPinConfiguration(Port);
  Port^.InitMode := Port^.Mode;
  Port^.ColdBlocked := False;
end;

procedure IntelTcPortInit(Port: PIntelTcPort; constref Access: TIntelTcAccess; DisplayVersion: LongWord;
  TcPort: LongInt; Legacy: Boolean);
begin
  ZeroMemory(Port, SizeOf(Port^));
  Port^.Access := Access;
  Port^.DisplayVersion := DisplayVersion;
  Port^.TcPort := TcPort;
  Port^.LegacyPort := Legacy;
  Port^.Mode := TcModeDisconnected;
  WriteName(Port);
  LoadFiaParameters(Port);
  { intel_tc_port_init_mode. }
  GetHardwareState(Port);
  Port^.InitMode := Port^.Mode;
  { AUX needs the PHY during the readout; the mode may only change on a
    disabled port (or a legacy port the firmware left disconnected). }
  if not PortIsEnabled(Port) then
    UpdateMode(Port, 1, False)
  else if Port^.Mode = TcModeDisconnected then
  begin
    Port^.LastProblem := 'PHY disconnected on enabled port, connecting it';
    UpdateMode(Port, 1, False);
  end;
  Inc(Port^.LinkReferences);
end;

procedure IntelTcPortSanitizeMode(Port: PIntelTcPort; Active: Boolean);
begin
  if not Active then
  begin
    TcPhyDisconnect(Port);
    Dec(Port^.LinkReferences);
  end;
end;

function IntelTcPhyIsConnected(Port: PIntelTcPort; MgPhyPll: Boolean): Boolean;
begin
  if PhyOwnedByDisplay(PhyIsReady(Port), PhyIsOwned(Port)) then
    Result := MgPhyPll
  else
    Result := not MgPhyPll;
end;

function IntelTcPortConnected(Port: PIntelTcPort): Boolean;
var
  Mask: LongWord;
begin
  Mask := $FFFFFFFF;
  if Port^.Mode <> TcModeDisconnected then
    Mask := LongWord(1) shl Port^.Mode;
  Result := (LiveStatus(Port) and Mask) <> 0;
end;

procedure IntelTcPortLock(Port: PIntelTcPort; RequiredLanes: LongInt);
begin
  { __intel_tc_port_lock: the disconnect work cancelled. }
  Port^.DisconnectPending := False;
  if Port^.LinkReferences = 0 then
    UpdateMode(Port, RequiredLanes, False);
end;

procedure IntelTcPortUnlock(Port: PIntelTcPort);
begin
  { The disconnect work queued for 1 s (the owner's timer). }
  if (Port^.LinkReferences = 0) and (Port^.Mode <> TcModeDisconnected) then
    Port^.DisconnectPending := True;
end;

procedure IntelTcPortGetLink(Port: PIntelTcPort; RequiredLanes: LongInt);
begin
  IntelTcPortLock(Port, RequiredLanes);
  Inc(Port^.LinkReferences);
  IntelTcPortUnlock(Port);
end;

procedure IntelTcPortPutLink(Port: PIntelTcPort);
begin
  IntelTcPortLock(Port, 1);
  Dec(Port^.LinkReferences);
  IntelTcPortUnlock(Port);
  { The firmware updates other ports' HPD only once this one's PHY is
    disconnected: the work flushed at once. }
  IntelTcPortFlushWork(Port);
end;

procedure IntelTcPortDisconnectIdle(Port: PIntelTcPort);
begin
  Port^.DisconnectPending := False;
  if Port^.LinkReferences = 0 then
    UpdateMode(Port, 1, True);
end;

procedure IntelTcPortFlushWork(Port: PIntelTcPort);
begin
  if Port^.DisconnectPending then
    IntelTcPortDisconnectIdle(Port);
end;

function IntelTcPortLinkNeedsReset(Port: PIntelTcPort): Boolean;
begin
  Result := (Port^.LinkReferences <> 0) and (Port^.Mode = TcModeDpAlt) and NeedsReset(Port);
end;

function IntelTcPortLinkReset(Port: PIntelTcPort): Boolean;
begin
  Result := IntelTcPortLinkNeedsReset(Port);
  if Result then
    Port^.LinkResetPending := True;
end;

function IntelTcPortLinkResetWork(Port: PIntelTcPort): Boolean;
begin
  Port^.LinkResetPending := False;
  Result := IntelTcPortLinkNeedsReset(Port);
end;

procedure IntelTcPortCancelLinkReset(Port: PIntelTcPort);
begin
  Port^.LinkResetPending := False;
end;

procedure IntelTcPortSuspend(Port: PIntelTcPort);
begin
  IntelTcPortCancelLinkReset(Port);
  IntelTcPortFlushWork(Port);
end;

function IntelTcPortInTbtAltMode(Port: PIntelTcPort): Boolean;
begin
  Result := Port^.Mode = TcModeTbtAlt;
end;

function IntelTcPortInLegacyMode(Port: PIntelTcPort): Boolean;
begin
  Result := Port^.Mode = TcModeLegacy;
end;

procedure IntelTcPortSetFiaLaneCount(Port: PIntelTcPort; RequiredLanes: LongInt);
var
  Address: LongWord;
  Value: LongWord;
  Shift: LongWord;
begin
  if Port^.DisplayVersion >= 14 then
    Exit;
  Address := FiaBase(Port^.Fia) + PortTxDflexDpMle1;
  Shift := 4 * LongWord(Port^.FiaIndex);
  Value := ReadRegister(Port, Address) and not (LongWord($F) shl Shift);
  case RequiredLanes of
    1:
      if Port^.LaneReversal then
        Value := Value or (LongWord(8) shl Shift)
      else
        Value := Value or (LongWord(1) shl Shift);
    2:
      if Port^.LaneReversal then
        Value := Value or (LongWord(12) shl Shift)
      else
        Value := Value or (LongWord(3) shl Shift);
    4:
      Value := Value or (LongWord(15) shl Shift);
  end;
  WriteRegister(Port, Address, Value);
end;

end.
