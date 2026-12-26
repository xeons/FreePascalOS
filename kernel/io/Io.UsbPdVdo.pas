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
  USB Power Delivery's vendor defined messages as Linux 7.3.7 writes
  them (include/linux/usb/pd_vdo.h) and the DisplayPort alternate
  mode's objects (include/linux/usb/typec_dp.h): the structured VDM
  header, the commands, the DisplayPort Capabilities, Status Update and
  Configure objects, the pin assignments, and the connector states a
  mux is told (typec_altmode.h's TYPEC_STATE_*, TYPEC_DP_STATE_*).
  Plain Pascal (the host tests decode the same values).
}
unit Io.UsbPdVdo;

{$mode objfpc}

interface

const
  { The SVDM header (VDO, VDO_SVDM_TYPE, VDO_OPOS, VDO_CMDT). }
  VdoSvdmType = LongWord(1) shl 15;
  VdoMaximumObjects = 6;
  CommandTypeInitiator = 0;
  CommandTypeAck = 1;
  CommandTypeNak = 2;
  CommandTypeBusy = 3;
  CommandDiscoverIdentity = 1;
  CommandDiscoverSvids = 2;
  CommandDiscoverModes = 3;
  CommandEnterMode = 4;
  CommandExitMode = 5;
  CommandAttention = 6;
  { usb_pd_svdm_ver. }
  SvdmVersion1_0 = 0;
  SvdmVersion2_0 = 1;
  { The ID header's product types (PD_IDH_PTYPE) and the passive
    cable's speed (VDO_TYPEC_CABLE_SPEED). }
  IdHeaderPassiveCable = 3;
  IdHeaderActiveCable = 4;
  CableUsb2Only = 0;

  { DisplayPort (typec_dp.h). }
  TypecDisplayPortSvid = $FF01;
  TypecNvidiaVirtualLinkSvid = $0955;
  TypecDisplayPortMode = 1;
  DpCommandStatusUpdate = $10;
  DpCommandConfigure = $11;
  { DP Capabilities (Discover Modes' mode VDO). }
  DpCapabilityUfpD = 1;
  DpCapabilityDfpD = 2;
  DpCapabilityDfpDAndUfpD = 3;
  DpCapabilityReceptacle = LongWord(1) shl 6;
  DpCapabilityUsb = LongWord(1) shl 7;
  DpCapabilityUhbr13_5 = LongWord(1) shl 26;
  DpCapabilityDpamVersion = LongWord(1) shl 30;
  { Status Update. }
  DpStatusConnectionDisabled = 0;
  DpStatusConnectionDfpD = 1;
  DpStatusConnectionUfpD = 2;
  DpStatusConnectionBoth = 3;
  DpStatusPowerLow = LongWord(1) shl 2;
  DpStatusEnabled = LongWord(1) shl 3;
  DpStatusPreferMultiFunction = LongWord(1) shl 4;
  DpStatusSwitchToUsb = LongWord(1) shl 5;
  DpStatusExitDpMode = LongWord(1) shl 6;
  DpStatusHpdState = LongWord(1) shl 7;
  DpStatusIrqHpd = LongWord(1) shl 8;
  { Configure. }
  DpConfigurationUfpUAsDfpD = LongWord(1) shl 0;
  DpConfigurationUfpUAsUfpD = LongWord(1) shl 1;
  DpConfigurationSignallingShift = 2;
  DpConfigurationPinAssignmentMask = LongWord($FF) shl 8;
  DpConfigurationCableTypeShift = 28;
  DpConfigurationCableTypeOptical = 3;
  DpConfigurationCableTypeRetimer = 1;
  DpConfigurationCableTypeRedriver = 2;
  { DP_CONF_USB .. DP_CONF_DUAL_D (displayport.c). }
  DpConfigurationUsb = 0;
  DpConfigurationDfpD = 1;
  DpConfigurationUfpD = 2;
  DpConfigurationDualD = 3;
  { The pin assignments (DP_PIN_ASSIGN_A..F, bit numbers). }
  DpPinAssignmentA = 0;
  DpPinAssignmentB = 1;
  DpPinAssignmentC = 2;
  DpPinAssignmentD = 3;
  DpPinAssignmentE = 4;
  DpPinAssignmentF = 5;
  DpPinAssignmentCount = 6;
  DpPinAssignmentGen2Mask = (1 shl DpPinAssignmentA) or (1 shl DpPinAssignmentB);
  DpPinAssignmentDpRateMask = (1 shl DpPinAssignmentC) or (1 shl DpPinAssignmentD) or
    (1 shl DpPinAssignmentE) or (1 shl DpPinAssignmentF);
  DpPinAssignmentDpOnlyMask = (1 shl DpPinAssignmentA) or (1 shl DpPinAssignmentC) or (1 shl DpPinAssignmentE);
  DpPinAssignmentMultiFunctionMask = (1 shl DpPinAssignmentB) or (1 shl DpPinAssignmentD) or
    (1 shl DpPinAssignmentF);

  { The connector states (typec_altmode.h, typec_dp.h). }
  TypecStateSafe = 0;
  TypecStateUsb = 1;
  TypecStateModal = 2;
  TypecDpStateA = TypecStateModal;
  TypecDpStateB = TypecStateModal + 1;
  TypecDpStateC = TypecStateModal + 2;
  TypecDpStateD = TypecStateModal + 3;
  TypecDpStateE = TypecStateModal + 4;
  TypecDpStateF = TypecStateModal + 5;

{ VDO(svid, 1, version, command) | VDO_OPOS(position) | VDO_CMDT(type). }
function MakeSvdmHeader(Svid: Word; Version, Command, Position, CommandType: LongWord): LongWord;
function VdoVendorId(Vdo: LongWord): Word;
function VdoIsStructured(Vdo: LongWord): Boolean;
function VdoSvdmVersion(Vdo: LongWord): LongWord;
function VdoObjectPosition(Vdo: LongWord): LongWord;
function VdoCommand(Vdo: LongWord): LongWord;
function VdoCommandType(Vdo: LongWord): LongWord;

{ DP_CAP_CAPABILITY, DP_CAP_DP_SIGNALLING, the receptacle's pin
  assignments (DP_CAP_DFP_D_PIN_ASSIGN, DP_CAP_UFP_D_PIN_ASSIGN) and
  those taking the plug into account (DP_CAP_PIN_ASSIGN_UFP_D/DFP_D). }
function DpCapabilityRoles(Capability: LongWord): LongWord;
function DpCapabilitySignalling(Capability: LongWord): LongWord;
function DpCapabilityDfpDPins(Capability: LongWord): LongWord;
function DpCapabilityUfpDPins(Capability: LongWord): LongWord;
function DpCapabilityPinsAsUfpD(Capability: LongWord): LongWord;
function DpCapabilityPinsAsDfpD(Capability: LongWord): LongWord;
function DpStatusConnection(Status: LongWord): LongWord;
function DpConfigurationCurrently(Configuration: LongWord): LongWord;
function DpConfigurationPins(Configuration: LongWord): LongWord;
function DpConfigurationSetPins(Pins: LongWord): LongWord;
{ get_count_order: the bit of the lowest power of two not below Value
  (0 for 0 and 1). }
function CountOrder(Value: LongWord): LongWord;
{ The mux state a configuration asks for (dp_altmode_notify):
  TYPEC_MODAL_STATE(get_count_order(pins)), or USB with none. }
function DpConfigurationMuxState(Configuration: LongWord): LongWord;
function DpPinAssignmentLetter(Pin: LongWord): Char;

implementation

function MakeSvdmHeader(Svid: Word; Version, Command, Position, CommandType: LongWord): LongWord;
begin
  Result := (LongWord(Svid) shl 16) or VdoSvdmType or ((Version and 3) shl 13) or (Command and $7FFF) or
    ((Position and 7) shl 8) or ((CommandType and 3) shl 6);
end;

function VdoVendorId(Vdo: LongWord): Word;
begin
  Result := Word(Vdo shr 16);
end;

function VdoIsStructured(Vdo: LongWord): Boolean;
begin
  Result := ((Vdo shr 15) and 1) <> 0;
end;

function VdoSvdmVersion(Vdo: LongWord): LongWord;
begin
  Result := (Vdo shr 13) and 3;
end;

function VdoObjectPosition(Vdo: LongWord): LongWord;
begin
  Result := (Vdo shr 8) and 7;
end;

function VdoCommand(Vdo: LongWord): LongWord;
begin
  Result := Vdo and $1F;
end;

function VdoCommandType(Vdo: LongWord): LongWord;
begin
  Result := (Vdo shr 6) and 3;
end;

function DpCapabilityRoles(Capability: LongWord): LongWord;
begin
  Result := Capability and 3;
end;

function DpCapabilitySignalling(Capability: LongWord): LongWord;
begin
  Result := (Capability shr 2) and $F;
end;

function DpCapabilityDfpDPins(Capability: LongWord): LongWord;
begin
  Result := (Capability shr 8) and $FF;
end;

function DpCapabilityUfpDPins(Capability: LongWord): LongWord;
begin
  Result := (Capability shr 16) and $FF;
end;

function DpCapabilityPinsAsUfpD(Capability: LongWord): LongWord;
begin
  if (Capability and DpCapabilityReceptacle) <> 0 then
    Result := DpCapabilityUfpDPins(Capability)
  else
    Result := DpCapabilityDfpDPins(Capability);
end;

function DpCapabilityPinsAsDfpD(Capability: LongWord): LongWord;
begin
  if (Capability and DpCapabilityReceptacle) <> 0 then
    Result := DpCapabilityDfpDPins(Capability)
  else
    Result := DpCapabilityUfpDPins(Capability);
end;

function DpStatusConnection(Status: LongWord): LongWord;
begin
  Result := Status and 3;
end;

function DpConfigurationCurrently(Configuration: LongWord): LongWord;
begin
  Result := Configuration and 3;
end;

function DpConfigurationPins(Configuration: LongWord): LongWord;
begin
  Result := (Configuration shr 8) and $FF;
end;

function DpConfigurationSetPins(Pins: LongWord): LongWord;
begin
  Result := Pins shl 8;
end;

function CountOrder(Value: LongWord): LongWord;
begin
  Result := 0;
  if Value = 0 then
    Exit;
  Value := Value - 1;
  while Value <> 0 do
  begin
    Inc(Result);
    Value := Value shr 1;
  end;
end;

function DpConfigurationMuxState(Configuration: LongWord): LongWord;
begin
  if Configuration <> 0 then
    Result := TypecStateModal + CountOrder(DpConfigurationPins(Configuration))
  else
    Result := TypecStateUsb;
end;

function DpPinAssignmentLetter(Pin: LongWord): Char;
begin
  if Pin < DpPinAssignmentCount then
    Result := Char(Ord('A') + Pin)
  else
    Result := '-';
end;

end.
