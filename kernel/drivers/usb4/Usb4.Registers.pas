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
  The configuration spaces of USB4 routers (USB4 specification chapter
  8): DWORD offsets and fields.

  - Router configuration space (ROUTER_CS_0 to 26) and its capabilities
    (TMU 03h, vendor specific 05h).
  - Adapter configuration space: the basic registers (ADP_CS_0 to 7),
    then capabilities: lane (01h), USB4 port (06h), adapter (04h: the
    PCIe, USB3 and DP registers).
  - Path configuration space: two DWORDs per HopID (the path entry).

  Plain constants and helpers, host tested (make usb4-test).
}
unit Usb4.Registers;

{$mode objfpc}

interface

const
  { --- Router configuration space --- }
  RouterCs0 = $00;            { vendor (15:0), device (31:16) }
  RouterCs1 = $01;            { next capability, upstream adapter, max adapter, depth, revision }
  RouterCs2 = $02;            { topology id low }
  RouterCs3 = $03;            { topology id high, valid (31) }
  RouterCs4 = $04;            { notification timeout, CM USB4 version, USB4 version }
  RouterCs5 = $05;
  RouterCs6 = $06;
  RouterCs7 = $07;            { UUID }
  RouterCs9 = $09;            { router operation data (16 DWORDs) }
  RouterCs25 = $19;           { router operation metadata }
  RouterCs26 = $1A;           { router operation opcode and status }

  RouterCs1NextCapabilityMask = $FF;
  RouterCs1UpstreamShift = 8;
  RouterCs1MaxAdapterShift = 14;
  RouterCs1DepthShift = 20;
  RouterCs1RevisionShift = 24;
  RouterCs3Valid = LongWord($80000000);
  RouterCs4NotificationTimeoutMask = $FF;
  RouterCs4CmVersionShift = 8;
  RouterCs4CmVersionUsb4Version1 = $10;
  RouterCs4CmVersionUsb4Version2 = $20;
  RouterCs4Usb4VersionShift = 24;
  RouterCs4Usb4VersionMajorMask = $E0;

  RouterCs5Sleep = $00000001;
  RouterCs5WakeOnPcie = $00000002;
  RouterCs5WakeOnUsb3 = $00000004;
  RouterCs5WakeOnDp = $00000008;
  { Thunderbolt 3 not supported by the CM. }
  RouterCs5ThunderboltNotSupported = $00800000;
  RouterCs5PcieTunnelingOn = $01000000;
  RouterCs5Usb3TunnelingOn = $02000000;
  RouterCs5InternalHostControllerOn = $04000000;
  RouterCs5ConfigurationValid = LongWord($80000000);

  RouterCs6SleepReady = $00000001;
  RouterCs6ThunderboltNotSupported = $00000002;
  RouterCs6InternalHostController = $00040000;
  RouterCs6RouterReady = $01000000;
  RouterCs6ConfigurationReady = $02000000;

  RouterCs26OpcodeMask = $FFFF;
  RouterCs26StatusShift = 24;
  RouterCs26StatusMask = $3F;
  RouterCs26NotSupported = $40000000;
  RouterCs26Valid = LongWord($80000000);

  { Router operations. }
  RouterOperationQueryDpResource = $10;
  RouterOperationAllocateDpResource = $11;
  RouterOperationDeallocateDpResource = $12;
  RouterOperationDromRead = $24;
  RouterOperationBufferAllocation = $33;
  { DROM read metadata: byte address (14:2), DWORD count (19:15). }
  DromReadAddressShift = 2;
  DromReadAddressMask = $7FFC;
  DromReadSizeShift = 15;
  DromReadSizeMask = $F8000;
  RouterOperationDataDwords = 16;

  { Buffer allocation parameters (index 15:0, value 31:16). }
  BufferAllocationMaximumUsb3 = 1;
  BufferAllocationMinimumDpAux = 2;
  BufferAllocationMinimumDpMain = 3;
  BufferAllocationMaximumPcie = 4;
  BufferAllocationMaximumHostInterface = 5;

  { Router capability ids. }
  RouterCapabilityTmu = $03;
  RouterCapabilityVendorSpecific = $05;
  VendorCapabilityPlugEvents = $01;
  VendorCapabilityLinkController = $06;

  { --- Adapter configuration space (basic registers) --- }
  AdapterCs0 = $00;
  AdapterCs1 = $01;            { next capability (7:0), max counters, revision }
  AdapterCs2 = $02;            { adapter type (23:0) }
  AdapterCs3 = $03;            { adapter number (25:20) }
  AdapterCs4 = $04;            { NFC buffers (9:0), total buffers (29:20), lock (31) }
  AdapterCs5 = $05;            { max input HopID (10:0), max output HopID (21:11) ... disable hot plug (31) }
  AdapterBasicDwords = 8;

  AdapterCs1NextCapabilityMask = $FF;
  AdapterCs2TypeMask = $FFFFFF;
  AdapterCs3NumberShift = 20;
  AdapterCs3NumberMask = $3F;
  AdapterCs4NfcBuffersMask = $3FF;
  AdapterCs4TotalBuffersShift = 20;
  AdapterCs4TotalBuffersMask = $3FF;
  AdapterCs4Lock = LongWord($80000000);
  AdapterCs5MaxInputHopMask = $7FF;
  AdapterCs5MaxOutputHopShift = 11;
  AdapterCs5MaxOutputHopMask = $7FF;
  AdapterCs5DisableHotPlug = LongWord($80000000);

  { Adapter types. }
  AdapterTypeUnused = $000000;
  AdapterTypeLane = $000001;
  AdapterTypeHostInterface = $000002;
  AdapterTypeDpIn = $0E0101;
  AdapterTypeDpOut = $0E0102;
  AdapterTypePcieDown = $100101;
  AdapterTypePcieUp = $100102;
  AdapterTypeUsb3Down = $200101;
  AdapterTypeUsb3Up = $200102;

  { Adapter capability ids. }
  AdapterCapabilityLane = $01;
  AdapterCapabilityTime = $03;
  AdapterCapabilityAdapter = $04;
  AdapterCapabilityVendorSpecific = $05;
  AdapterCapabilityUsb4Port = $06;

  { --- Lane adapter capability (from its offset) --- }
  LaneCs0 = $00;               { supported speeds (19:16), widths (25:20) }
  LaneCs1 = $01;               { target speed/width, bonding, current speed/width, state }
  LaneCs0SupportedWidthShift = 20;
  LaneCs0SupportedWidthMask = $3F;
  LaneWidthSingle = $1;
  LaneWidthDual = $2;
  LaneCs1TargetWidthShift = 4;
  LaneCs1TargetWidthMask = $30;
  LaneCs1TargetWidthSingle = $1;
  LaneCs1TargetWidthDual = $3;
  LaneCs1Disable = $4000;
  LaneCs1Bonding = $8000;
  LaneCs1CurrentSpeedShift = 16;
  LaneCs1CurrentSpeedMask = $F;
  LaneCs1CurrentWidthShift = 20;
  LaneCs1CurrentWidthMask = $3F;
  LaneCs1StateShift = 26;
  LaneCs1StateMask = $F;
  LaneSpeedGen2 = $8;
  LaneSpeedGen3 = $4;
  LaneSpeedGen4 = $2;

  { Lane adapter states. }
  LaneStateDisabled = 0;
  LaneStateTraining = 1;
  LaneStateCl0 = 2;
  LaneStateTransmitCl0s = 3;
  LaneStateReceiveCl0s = 4;
  LaneStateCl1 = 5;
  LaneStateCl2 = 6;
  LaneStateDisconnected = 7;

  { --- USB4 port capability --- }
  PortCs18 = $12;
  PortCs19 = $13;
  PortCs18BondingEnabled = $00000100;
  PortCs18ThunderboltConnection = $00000200;
  PortCs19DownstreamPortReset = $00000001;
  PortCs19PortConfigured = $00000008;
  PortCs19InterDomainConfigured = $00000010;

  { --- PCIe adapter (adapter capability) --- }
  PcieCs0 = $00;
  PcieCs0LtssmShift = 25;
  PcieCs0LtssmMask = $F;
  PcieCs0PathEnable = LongWord($80000000);
  PcieLtssmDetect = 0;

  { --- USB3 adapter --- }
  Usb3Cs0 = $00;
  Usb3Cs1 = $01;
  Usb3Cs2 = $02;
  Usb3Cs3 = $03;
  Usb3Cs4 = $04;
  Usb3Cs0Valid = $40000000;
  Usb3Cs0PathEnable = LongWord($80000000);
  Usb3Cs1ConsumedUpMask = $FFF;
  Usb3Cs1ConsumedDownShift = 12;
  Usb3Cs1HostControllerAck = LongWord($80000000);
  Usb3Cs2AllocatedUpMask = $FFF;
  Usb3Cs2AllocatedDownShift = 12;
  Usb3Cs2ConnectionManagerRequest = LongWord($80000000);
  Usb3Cs3ScaleMask = $3F;
  Usb3Cs4MaximumLinkRateShift = 12;
  Usb3Cs4MaximumLinkRateMask = $7F;
  Usb3LinkRate20G = $1;

  { --- DisplayPort adapter --- }
  DpCs0 = $00;
  DpCs1 = $01;
  DpCs2 = $02;
  DpCs3 = $03;
  DpLocalCapability = $04;
  DpRemoteCapability = $05;
  DpStatus = $06;
  DpCommonCapability = $07;
  DpCs0AuxEnable = $40000000;
  DpCs0VideoEnable = LongWord($80000000);
  DpCs2HotPlug = $00000040;
  DpCs3HotPlugClear = $00000200;
  DpStatusControlConnectionManagerHandshake = $02000000;
  DpStatusControlUsb4Flag = $04000000;
  DpCapabilityRateShift = 8;
  DpCapabilityRateMask = $F;
  DpCapabilityLanesShift = 12;
  DpCapabilityLanesMask = $7;
  DpCapabilityBandwidthMode = $10000000;
  DpCapabilityDprxDone = LongWord($80000000);
  DpRateRbr = 0;
  DpRateHbr = 1;
  DpRateHbr2 = 2;
  DpRateHbr3 = 3;
  DpLanes1 = 0;
  DpLanes2 = 1;
  DpLanes4 = 2;

  { --- Path configuration space: HopID h is at DWORD 2 * h --- }
  PathMinimumHopId = 8;

type
  { A path entry, field by field. }
  TUsb4PathEntry = record
    NextHop: Word;
    OutputAdapter: Byte;
    InitialCredits: Byte;
    Enable: Boolean;
    Weight: Byte;
    Priority: Byte;
    IngressFlowControl: Boolean;
    EgressFlowControl: Boolean;
    IngressSharedBuffer: Boolean;
    EgressSharedBuffer: Boolean;
    Pending: Boolean;
  end;

{ The path entry DWORDs (Dword0, Dword1) as fields and back. Encoding
  keeps the bits it does not know from the DWORDs given. }
procedure DecodePathEntry(Dword0, Dword1: LongWord; out Entry: TUsb4PathEntry);
procedure EncodePathEntry(constref Entry: TUsb4PathEntry; var Dword0, Dword1: LongWord);

function AdapterTypeName(AdapterType: LongWord): PChar;
{ Gb/s per lane of a current speed field (10, 20, 40), 0 if unknown. }
function LaneSpeedGigabits(SpeedField: LongWord): Integer;
{ USB4 generation of a current speed field (2, 3, 4), 0 if unknown. }
function LaneGeneration(SpeedField: LongWord): Integer;
{ DP link rate (Mb/s per lane) of a capability's rate field; 0 if unknown. }
function DpRateMegabits(Capability: LongWord): Integer;
function DpLaneCount(Capability: LongWord): Integer;
function SetDpRate(Capability: LongWord; Megabits: Integer): LongWord;
function SetDpLanes(Capability: LongWord; Lanes: Integer): LongWord;
{ The bandwidth a DP stream of Rate and Lanes takes through a tunnel
  (8b/10b coding removed), Mb/s. }
function DpTunnelBandwidth(RateMegabits, Lanes: Integer): Integer;

implementation

procedure DecodePathEntry(Dword0, Dword1: LongWord; out Entry: TUsb4PathEntry);
begin
  Entry.NextHop := Dword0 and $7FF;
  Entry.OutputAdapter := (Dword0 shr 11) and $3F;
  Entry.InitialCredits := (Dword0 shr 17) and $7F;
  Entry.Enable := (Dword0 and $80000000) <> 0;
  Entry.Weight := Dword1 and $F;
  Entry.Priority := (Dword1 shr 8) and $7;
  Entry.IngressFlowControl := (Dword1 and (1 shl 24)) <> 0;
  Entry.EgressFlowControl := (Dword1 and (1 shl 25)) <> 0;
  Entry.IngressSharedBuffer := (Dword1 and (1 shl 26)) <> 0;
  Entry.EgressSharedBuffer := (Dword1 and (1 shl 27)) <> 0;
  Entry.Pending := (Dword1 and (1 shl 28)) <> 0;
end;

procedure EncodePathEntry(constref Entry: TUsb4PathEntry; var Dword0, Dword1: LongWord);
begin
  { DWORD 0: next HopID (10:0), output adapter (16:11), initial
    credits (23:17), the power management packet support bit (24) and
    bits 30:25 cleared, valid (31). }
  Dword0 := (LongWord(Entry.NextHop) and $7FF) or ((LongWord(Entry.OutputAdapter) and $3F) shl 11) or
    ((LongWord(Entry.InitialCredits) and $7F) shl 17);
  if Entry.Enable then
    Dword0 := Dword0 or $80000000;
  { DWORD 1: weight (3:0), priority (10:8), drop packets (11) cleared,
    counter (22:12) and its enable (23) cleared, the flow control and
    shared buffer bits (27:24); pending (28) is the router's. }
  Dword1 := (LongWord(Entry.Weight) and $F) or ((LongWord(Entry.Priority) and 7) shl 8);
  if Entry.IngressFlowControl then
    Dword1 := Dword1 or (1 shl 24);
  if Entry.EgressFlowControl then
    Dword1 := Dword1 or (1 shl 25);
  if Entry.IngressSharedBuffer then
    Dword1 := Dword1 or (1 shl 26);
  if Entry.EgressSharedBuffer then
    Dword1 := Dword1 or (1 shl 27);
end;

function AdapterTypeName(AdapterType: LongWord): PChar;
begin
  case AdapterType of
    AdapterTypeUnused: Result := 'unused';
    AdapterTypeLane: Result := 'lane';
    AdapterTypeHostInterface: Result := 'host interface';
    AdapterTypeDpIn: Result := 'DP IN';
    AdapterTypeDpOut: Result := 'DP OUT';
    AdapterTypePcieDown: Result := 'PCIe down';
    AdapterTypePcieUp: Result := 'PCIe up';
    AdapterTypeUsb3Down: Result := 'USB3 down';
    AdapterTypeUsb3Up: Result := 'USB3 up';
  else
    Result := 'other';
  end;
end;

function LaneSpeedGigabits(SpeedField: LongWord): Integer;
begin
  case SpeedField of
    LaneSpeedGen4: Result := 40;
    LaneSpeedGen3: Result := 20;
    LaneSpeedGen2: Result := 10;
  else
    Result := 0;
  end;
end;

function LaneGeneration(SpeedField: LongWord): Integer;
begin
  case SpeedField of
    LaneSpeedGen4: Result := 4;
    LaneSpeedGen3: Result := 3;
    LaneSpeedGen2: Result := 2;
  else
    Result := 0;
  end;
end;

function DpRateMegabits(Capability: LongWord): Integer;
begin
  case (Capability shr DpCapabilityRateShift) and DpCapabilityRateMask of
    DpRateRbr: Result := 1620;
    DpRateHbr: Result := 2700;
    DpRateHbr2: Result := 5400;
    DpRateHbr3: Result := 8100;
  else
    Result := 0;
  end;
end;

function DpLaneCount(Capability: LongWord): Integer;
begin
  case (Capability shr DpCapabilityLanesShift) and DpCapabilityLanesMask of
    DpLanes1: Result := 1;
    DpLanes2: Result := 2;
    DpLanes4: Result := 4;
  else
    Result := 0;
  end;
end;

function SetDpRate(Capability: LongWord; Megabits: Integer): LongWord;
var
  Field: LongWord;
begin
  case Megabits of
    2700: Field := DpRateHbr;
    5400: Field := DpRateHbr2;
    8100: Field := DpRateHbr3;
  else
    Field := DpRateRbr;
  end;
  Result := (Capability and not (LongWord(DpCapabilityRateMask) shl DpCapabilityRateShift)) or
    (Field shl DpCapabilityRateShift);
end;

function SetDpLanes(Capability: LongWord; Lanes: Integer): LongWord;
var
  Field: LongWord;
begin
  case Lanes of
    2: Field := DpLanes2;
    4: Field := DpLanes4;
  else
    Field := DpLanes1;
  end;
  Result := (Capability and not (LongWord(DpCapabilityLanesMask) shl DpCapabilityLanesShift)) or
    (Field shl DpCapabilityLanesShift);
end;

function DpTunnelBandwidth(RateMegabits, Lanes: Integer): Integer;
begin
  Result := RateMegabits * Lanes * 8 div 10;
end;

end.
