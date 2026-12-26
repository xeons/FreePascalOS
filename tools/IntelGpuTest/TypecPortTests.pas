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
  The Type-C ports (Drivers.IntelTypecPorts) against a model FIA and
  TCSS, as Linux 7.3.7's intel_tc.c drives them: the register addresses,
  the live status, the mode readout tables, connect with its fallback,
  the lane count and pin assignment, ownership, the TC-cold domains and
  the link references.
}
unit TypecPortTests;

{$mode objfpc}

interface

procedure RunTypecPortTests;

implementation

uses
  Drivers.IntelTypecPorts,
  IntelTestSupport;

type
  TModelTcss = record
    { The registers the model knows; the rest read 0. }
    Addresses: array[0..31] of LongWord;
    Values: array[0..31] of LongWord;
    Count: LongInt;
    { Whether the IOM grants ownership: the ready bit follows NOT_SAFE
      (ICL/TGL) or the ownership bit (ADL-P) when set. }
    ReadyOnOwnership: Boolean;
    PowerHeld: array[TIntelTcPower] of LongInt;
    Writes: LongInt;
  end;
  PModelTcss = ^TModelTcss;

var
  Tcss: TModelTcss;

function Slot(Address: LongWord): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to Tcss.Count - 1 do
    if Tcss.Addresses[Index] = Address then
      Exit(Index);
  Result := Tcss.Count;
  Tcss.Addresses[Result] := Address;
  Tcss.Values[Result] := 0;
  Inc(Tcss.Count);
end;

procedure SetRegister(Address, Value: LongWord);
begin
  Tcss.Values[Slot(Address)] := Value;
end;

function GetRegister(Address: LongWord): LongWord;
begin
  Result := Tcss.Values[Slot(Address)];
end;

function ModelRead(Context: Pointer; Address: LongWord): LongWord;
begin
  Result := GetRegister(Address);
end;

procedure ModelWrite(Context: Pointer; Address, Value: LongWord);
begin
  Inc(Tcss.Writes);
  SetRegister(Address, Value);
end;

procedure ModelPowerGet(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
begin
  Inc(Tcss.PowerHeld[Power]);
end;

procedure ModelPowerPut(Context: Pointer; Power: TIntelTcPower; TcPort: LongInt);
begin
  Dec(Tcss.PowerHeld[Power]);
end;

procedure ModelDelay(Context: Pointer; Microseconds: LongWord);
begin
end;

function Access: TIntelTcAccess;
begin
  Result.Context := @Tcss;
  Result.Read := @ModelRead;
  Result.Write := @ModelWrite;
  Result.PowerGet := @ModelPowerGet;
  Result.PowerPut := @ModelPowerPut;
  Result.Delay := @ModelDelay;
end;

procedure ResetModel;
begin
  FillChar(Tcss, SizeOf(Tcss), 0);
end;

procedure RunAddressChecks;
begin
  CheckNumber(FiaBase(0), $163000, 'FIA1');
  CheckNumber(FiaBase(1), $16E000, 'FIA2');
  CheckNumber(FiaBase(2), $16F000, 'FIA3');
  CheckNumber(DdiBufCtl(3), $64300, 'DDI_BUF_CTL(PORT_TC1)');
  CheckNumber(TcHotplugBit(0), $10000, 'GEN11_TC_HOTPLUG(TC1)');
  CheckNumber(TbtHotplugBit(3), $8, 'GEN11_TBT_HOTPLUG(TC4)');
  CheckNumber(SouthTcHotplugBit(1), $2000000, 'SDE_TC_HOTPLUG_ICP(TC2)');
  Check(TcPinAssignmentLetter(TcPinAssignmentD) = 'D', 'pin assignment D');
  Check(TcModeName(TcModeDpAlt) = 'dp-alt', 'mode name');
end;

{ ADL-P, TC2 (FIA1 index 1): a DP-alt sink with pin assignment C, four
  lanes, and the firmware gives the PHY when the display takes it. }
procedure RunAdlpDpAltChecks;
var
  Port: TIntelTcPort;
  Status: LongWord;
begin
  ResetModel;
  SetRegister(Gen11DeHpdIsr, TcHotplugBit(1));
  SetRegister(FiaBase(0) + PortTxDflexDpSp, LongWord($F) shl 8);
  SetRegister(FiaBase(0) + PortTxDflexPa1, LongWord(TcPinAssignmentC) shl 4);
  SetRegister(TcssDdiStatus1 + 4, TcssDdiStatusReady);
  IntelTcPortInit(@Port, Access, 13, 1, False);
  CheckNumber(Port.Fia, 0, 'ADL-P TC2: FIA1');
  CheckNumber(Port.FiaIndex, 1, 'ADL-P TC2: index 1');
  CheckNumber(Port.InitMode, TcModeTbtAlt, 'ADL-P: not owned at boot reads TBT-alt (the not owned table)');
  CheckNumber(Port.Mode, TcModeDpAlt, 'ADL-P: a disabled port connected to the live mode');
  Status := GetRegister(DdiBufCtl(4));
  Check((Status and DdiBufCtlTcPhyOwnership) <> 0, 'ADL-P: ownership taken in DDI_BUF_CTL');
  CheckNumber(Port.MaximumLanes, 4, 'lane mask F: four lanes');
  CheckNumber(Port.PinAssignment, TcPinAssignmentC, 'pin assignment C from DFLEXPA1');
  Check(Port.ColdBlocked and (Port.ColdDomain = TcPowerLegacyAux), 'ADL-P DP-alt: TC-cold blocked on the AUX domain');
  CheckNumber(Port.LinkReferences, 1, 'init holds a link');
  Check(IntelTcPortConnected(@Port), 'connected');
  { Sanitize with no active stream: the PHY is handed back. }
  IntelTcPortSanitizeMode(@Port, False);
  CheckNumber(Port.Mode, TcModeDisconnected, 'sanitize of an idle port disconnects');
  Check((GetRegister(DdiBufCtl(4)) and DdiBufCtlTcPhyOwnership) = 0, 'ownership released');
  CheckNumber(Tcss.PowerHeld[TcPowerLegacyAux], 0, 'TC-cold unblocked');
  CheckNumber(Tcss.PowerHeld[TcPowerPortLanes], 0, 'lane domain balanced');
  CheckNumber(Tcss.PowerHeld[TcPowerDisplayCore], 0, 'core domain balanced');
  { A modeset takes a link at two lanes, then gives it back. }
  IntelTcPortGetLink(@Port, 2);
  CheckNumber(Port.Mode, TcModeDpAlt, 'get_link connects');
  IntelTcPortSetFiaLaneCount(@Port, 2);
  CheckNumber((GetRegister(FiaBase(0) + PortTxDflexDpMle1) shr 4) and $F, 3, 'DFLEXDPMLE1: ML0|ML1 for 2 lanes');
  Port.LaneReversal := True;
  IntelTcPortSetFiaLaneCount(@Port, 1);
  CheckNumber((GetRegister(FiaBase(0) + PortTxDflexDpMle1) shr 4) and $F, 8, 'DFLEXDPMLE1: ML3 for a reversed lane');
  { The sink leaves: the link needs a reset. }
  SetRegister(Gen11DeHpdIsr, 0);
  Check(IntelTcPortLinkNeedsReset(@Port), 'a DP-alt sink gone: the link needs a reset');
  IntelTcPortPutLink(@Port);
  CheckNumber(Port.Mode, TcModeDisconnected, 'the last link disconnects');
  CheckNumber(Tcss.PowerHeld[TcPowerLegacyAux], 0, 'and unblocks TC-cold');
end;

{ ADL-P: two lanes from the FIA (pin D: a multi-function dock), a modeset
  for four refused and falling back to TBT-alt. }
procedure RunLaneFallbackChecks;
var
  Port: TIntelTcPort;
begin
  ResetModel;
  SetRegister(Gen11DeHpdIsr, TcHotplugBit(0));
  SetRegister(FiaBase(0) + PortTxDflexDpSp, $3);
  SetRegister(FiaBase(0) + PortTxDflexPa1, TcPinAssignmentD);
  SetRegister(TcssDdiStatus1, TcssDdiStatusReady);
  IntelTcPortInit(@Port, Access, 13, 0, False);
  CheckNumber(Port.MaximumLanes, 2, 'lane mask 3: two lanes');
  CheckNumber(Port.PinAssignment, TcPinAssignmentD, 'pin D');
  IntelTcPortSanitizeMode(@Port, False);
  IntelTcPortGetLink(@Port, 4);
  CheckNumber(Port.Mode, TcModeTbtAlt, 'four lanes asked of two: the default mode (TBT-alt)');
  Check(Port.ColdBlocked and (Port.ColdDomain = TcPowerTcColdOff), 'TBT-alt: TC_COLD_OFF held');
  CheckNumber(Port.MaximumLanes, 4, 'TBT-alt: four lanes');
  Check((GetRegister(DdiBufCtl(3)) and DdiBufCtlTcPhyOwnership) = 0, 'TBT-alt: not owned');
  IntelTcPortPutLink(@Port);
  CheckNumber(Tcss.PowerHeld[TcPowerTcColdOff], 0, 'TC_COLD_OFF released');
  { Lane masks. }
  ResetModel;
  SetRegister(Gen11DeHpdIsr, TcHotplugBit(0));
  SetRegister(FiaBase(0) + PortTxDflexDpSp, $C);
  SetRegister(TcssDdiStatus1, TcssDdiStatusReady);
  IntelTcPortInit(@Port, Access, 13, 0, False);
  CheckNumber(Port.MaximumLanes, 2, 'lane mask C: two lanes');
  ResetModel;
  SetRegister(Gen11DeHpdIsr, TcHotplugBit(0));
  SetRegister(FiaBase(0) + PortTxDflexDpSp, $8);
  SetRegister(TcssDdiStatus1, TcssDdiStatusReady);
  IntelTcPortInit(@Port, Access, 13, 0, False);
  CheckNumber(Port.MaximumLanes, 1, 'lane mask 8: one lane');
end;

{ TGL: FIA live bits, a legacy (VBT) HDMI port, and the fixup when the
  live status says otherwise. }
procedure RunTglChecks;
var
  Port: TIntelTcPort;
begin
  ResetModel;
  SetRegister(Fia1Base + PortTxDflexDpSp, ModularFiaMask);
  SetRegister(SouthDisplayEngineIsr, SouthTcHotplugBit(2));
  SetRegister(FiaBase(1) + PortTxDflexDpPms, $1);
  SetRegister(FiaBase(1) + PortTxDflexDpCsss, 0);
  IntelTcPortInit(@Port, Access, 12, 2, True);
  CheckNumber(Port.Fia, 1, 'TGL modular, TC3: FIA2');
  CheckNumber(Port.FiaIndex, 0, 'TGL TC3: index 0');
  CheckNumber(Port.InitMode, TcModeDisconnected, 'legacy, not owned: disconnected at boot');
  CheckNumber(Port.Mode, TcModeLegacy, 'connected as legacy');
  CheckNumber(GetRegister(FiaBase(1) + PortTxDflexDpCsss) and 1, 1, 'DP_PHY_MODE_STATUS_NOT_SAFE set');
  Check(Port.ColdDomain = TcPowerTcColdOff, 'TGL: TC_COLD_OFF in every mode');
  IntelTcPortSanitizeMode(@Port, True);
  CheckNumber(Port.LinkReferences, 1, 'an active port keeps its link');
  { A TGL port the VBT calls legacy, live in DP-alt: the flag is fixed. }
  ResetModel;
  SetRegister(FiaBase(0) + PortTxDflexDpSp, LongWord(1) shl 5);
  SetRegister(FiaBase(0) + PortTxDflexDpPms, $1);
  IntelTcPortInit(@Port, Access, 12, 0, True);
  Check(not Port.LegacyPort, 'TGL: a legacy VBT port live in DP-alt is not legacy');
  CheckNumber(Port.Mode, TcModeDpAlt, 'and connects in DP-alt');
  CheckNumber(Port.MaximumLanes, 1, 'TGL lane mask 0: one lane');
  { TC-cold: the FIA reads all ones. }
  ResetModel;
  SetRegister(FiaBase(0) + PortTxDflexDpSp, $FFFFFFFF);
  IntelTcPortInit(@Port, Access, 12, 0, False);
  CheckNumber(IntelTcLiveStatus(@Port), 0, 'TC-cold: nothing live');
  CheckNumber(Port.Mode, TcModeTbtAlt, 'nothing live: the default mode');
end;

{ ICL: one FIA, the legacy AUX domain for legacy ports. }
procedure RunIclChecks;
var
  Port: TIntelTcPort;
begin
  ResetModel;
  SetRegister(SouthDisplayEngineIsr, SouthTcHotplugBit(3));
  SetRegister(Fia1Base + PortTxDflexDpPms, LongWord(1) shl 3);
  SetRegister(Fia1Base + PortTxDflexDpCsss, LongWord(1) shl 3);
  SetRegister(DdiBufCtl(5), DdiBufCtlEnable);
  IntelTcPortInit(@Port, Access, 11, 3, True);
  CheckNumber(Port.Fia, 0, 'ICL: FIA1');
  CheckNumber(Port.FiaIndex, 3, 'ICL: index = tc port');
  CheckNumber(Port.InitMode, TcModeLegacy, 'owned and ready, legacy live: legacy');
  CheckNumber(Port.Mode, TcModeLegacy, 'an enabled port keeps its mode');
  Check(Port.ColdDomain = TcPowerLegacyAux, 'ICL legacy: the AUX domain');
  Check(IntelTcPhyIsConnected(@Port, True), 'owned: connected with the MG PLL');
  Check(not IntelTcPhyIsConnected(@Port, False), 'owned: not with the TBT PLL');
  Check(Port.Name = 'F/TC#4', 'ICL TC4 is port F: ' + Port.Name);
  { The readout changes nothing. }
  ResetModel;
  SetRegister(Gen11DeHpdIsr, TcHotplugBit(2));
  SetRegister(FiaBase(1) + PortTxDflexDpSp, $C);
  SetRegister(FiaBase(1) + PortTxDflexPa1, TcPinAssignmentE);
  SetRegister(TcssDdiStatus1 + 8, TcssDdiStatusReady);
  SetRegister(DdiBufCtl(5), DdiBufCtlEnable or DdiBufCtlTcPhyOwnership);
  IntelTcPortReadOut(@Port, Access, 13, 2, False);
  CheckNumber(Port.Mode, TcModeDpAlt, 'ADL-P readout: owned and ready, DP-alt live: DP-alt');
  CheckNumber(Port.MaximumLanes, 2, 'readout: two lanes (mask C)');
  CheckNumber(Port.PinAssignment, TcPinAssignmentE, 'readout: pin E');
  CheckNumber(Tcss.Writes, 0, 'readout: no register written');
  Check(not Port.ColdBlocked, 'readout: no TC-cold block');
  { intel_ddi_init's legacy rule. }
  Check(IntelTcIsLegacy(False, False, False, True), 'no Type-C, no TBT in the VBT: legacy');
  Check(not IntelTcIsLegacy(True, False, True, True), 'Type-C with HDMI and DP: not legacy');
  Check(IntelTcIsLegacy(True, False, True, False), 'Type-C with HDMI only: legacy');
  CheckNumber(IntelTcDdiPort(11, 0), 2, 'ICL TC1: port C');
  CheckNumber(IntelTcDdiPort(12, 0), 3, 'TGL TC1: port D');
end;

procedure RunTypecPortTests;
begin
  RunAddressChecks;
  RunAdlpDpAltChecks;
  RunLaneFallbackChecks;
  RunTglChecks;
  RunIclChecks;
end;

end.
