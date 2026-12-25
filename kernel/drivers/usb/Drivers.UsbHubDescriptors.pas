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
  The USB hub class's descriptors, requests and port status words
  (USB 2.0 chapter 11, USB 3.2 chapter 10), kept apart from the driver
  (Drivers.UsbHubs) so the host test can check them.

  The hub descriptor: a USB 2 hub's (type 29h) has its port count, its
  characteristics (power switching, compound device, over-current
  protection, the TT think time, port indicators), the time from
  switching a port's power on until it is good (in 2 ms units), and a
  bitmap of the ports whose devices cannot be removed (bit N for port
  N), as long as the ports need. A USB 3 hub's (type 2Ah) is 12 bytes,
  the bitmap two bytes (at most 15 ports).

  A port's status (GET_PORT_STATUS) is two words, its state and what
  changed. The state bits differ: a USB 2 port's power is bit 8 and its
  speed bits 9 (low) and 10 (high), full otherwise; a USB 3 port's power
  is bit 9, its link state bits 5-8, and its device SuperSpeed. Each
  change bit is cleared by its own feature (CLEAR_PORT_FEATURE).

  The descriptor comes from the device, which may be broken: one too
  short, of the wrong type or with no ports is refused, and the port
  count is cut to what a route string can name.

  Plain Pascal with no kernel dependencies past the runtime.
}
unit Drivers.UsbHubDescriptors;

{$mode objfpc}
{$pointermath on}

interface

const
  UsbDescriptorHub = $29;
  UsbDescriptorSuperSpeedHub = $2A;
  UsbHubDescriptorMinimum = 7;
  UsbSuperSpeedHubDescriptorLength = 12;
  { What is asked for: the longest USB 2 hub descriptor (255 ports). }
  UsbHubDescriptorMaximum = 7 + 2 * 32;

  { Class requests (bmRequestType: A0h/20h the hub, A3h/23h a port). }
  HubRequestGetStatus = 0;
  HubRequestClearFeature = 1;
  HubRequestSetFeature = 3;
  HubRequestGetDescriptor = 6;
  HubRequestSetHubDepth = 12;
  HubRequestTypeHubIn = $A0;
  HubRequestTypeHubOut = $20;
  HubRequestTypePortIn = $A3;
  HubRequestTypePortOut = $23;

  { Hub features. }
  HubFeatureLocalPowerChange = 0;
  HubFeatureOverCurrentChange = 1;

  { Port features. }
  PortFeatureEnable = 1;
  PortFeatureReset = 4;
  PortFeaturePower = 8;
  PortFeatureConnectionChange = 16;
  PortFeatureEnableChange = 17;
  PortFeatureSuspendChange = 18;
  PortFeatureOverCurrentChange = 19;
  PortFeatureResetChange = 20;
  { USB 3 only. }
  PortFeatureLinkStateChange = 25;
  PortFeatureConfigErrorChange = 26;
  PortFeatureWarmReset = 28;
  PortFeatureWarmResetChange = 29;
  { ch11.h: USB_PORT_FEAT_SUSPEND (a USB 2 port), USB_PORT_FEAT_LINK_STATE
    (a USB 3 port's link state, the state in wIndex's high byte:
    USB_SS_PORT_LS_U0, U3 shifted by 3), USB_PORT_FEAT_REMOTE_WAKE_MASK
    with its connect, disconnect and over-current wake bits (wIndex's
    high byte). }
  PortFeatureSuspend = 2;
  PortFeatureLinkState = 5;
  PortFeatureRemoteWakeMask = 27;
  PortRemoteWakeOnConnect = $0100;
  PortRemoteWakeOnDisconnect = $0200;
  PortRemoteWakeOnOverCurrent = $0400;
  SuperSpeedLinkStateU0Index = $0000;
  SuperSpeedLinkStateU3Index = $0060 shl 3;

  { Port status bits (wPortStatus). }
  HubPortConnection = $0001;
  HubPortEnable = $0002;
  { USB_PORT_STAT_SUSPEND (a USB 2 port). }
  HubPortSuspend = $0004;
  HubPortOverCurrent = $0008;
  HubPortReset = $0010;
  HubPortPower = $0100;
  HubPortLowSpeed = $0200;
  HubPortHighSpeed = $0400;
  SuperSpeedHubPortPower = $0200;
  SuperSpeedHubPortLinkStateShift = 5;
  SuperSpeedHubPortLinkStateMask = $F;

  { Port change bits (wPortChange). }
  HubPortConnectionChange = $0001;
  HubPortEnableChange = $0002;
  HubPortSuspendChange = $0004;
  HubPortOverCurrentChange = $0008;
  HubPortResetChange = $0010;
  SuperSpeedHubPortWarmResetChange = $0020;
  SuperSpeedHubPortLinkStateChange = $0040;
  SuperSpeedHubPortConfigErrorChange = $0080;

  { USB 3 link states a port is stuck in until a warm reset. }
  SuperSpeedLinkU0 = 0;
  SuperSpeedLinkU3 = 3;
  SuperSpeedLinkInactive = 6;
  SuperSpeedLinkCompliance = 10;

  { The most ports a hub here uses (what a route string can name). }
  MaximumHubPorts = 15;

  HubPowerSwitchingGanged = 0;
  HubPowerSwitchingIndividual = 1;
  HubPowerSwitchingNone = 2;

type
  TUsbHubDescription = record
    { The ports used (at most MaximumHubPorts), and as many as the hub
      says it has. }
    PortCount: LongWord;
    DeclaredPortCount: LongWord;
    Characteristics: Word;
    PowerSwitching: LongWord;
    IsCompound: Boolean;
    { From switching a port's power on until it is good. }
    PowerOnMilliseconds: LongWord;
    { A high speed hub's TT think time: 0-3 for 8, 16, 24 or 32 full
      speed bit times (what the xHCI slot context takes). }
    ThinkTime: LongWord;
    { Bit N: the device on port N cannot be removed. }
    NonRemovablePorts: LongWord;
  end;

  { One port's GET_PORT_STATUS answer. }
  TUsbHubPortStatus = record
    Status: Word;
    Change: Word;
  end;

  { The features that clear the change bits set in a status. }
  TUsbHubChangeFeatures = record
    Count: Integer;
    Features: array[0..7] of Byte;
  end;

{ Reads a hub descriptor (USB 3's if IsSuperSpeed) of Length bytes.
  False if it is no hub descriptor or has no ports. }
function ParseUsbHubDescriptor(Data: PByte; Length: LongWord; IsSuperSpeed: Boolean;
  out Hub: TUsbHubDescription): Boolean;
{ The 4 bytes of GET_PORT_STATUS as status and change words. }
procedure DecodeUsbHubPortStatus(Data: PByte; out PortStatus: TUsbHubPortStatus);
{ The speed (Drivers.UsbTopology) of the device on a port of a USB 3 hub
  (SuperSpeed) or a USB 2 hub (low, full or high). }
function UsbHubPortSpeed(const PortStatus: TUsbHubPortStatus; IsSuperSpeed: Boolean): LongWord;
function UsbHubPortIsPowered(const PortStatus: TUsbHubPortStatus; IsSuperSpeed: Boolean): Boolean;
{ True for a USB 3 port whose link needs a warm reset to work again
  (inactive or in compliance mode). }
function UsbHubPortNeedsWarmReset(const PortStatus: TUsbHubPortStatus): Boolean;
{ The CLEAR_PORT_FEATURE features that clear the change bits set. }
procedure UsbHubChangeFeaturesFor(const PortStatus: TUsbHubPortStatus; IsSuperSpeed: Boolean;
  out Features: TUsbHubChangeFeatures);
{ How many bytes the hub's status change endpoint sends: a bit for the
  hub, then one per port. }
function UsbHubChangeBitmapLength(PortCount: LongWord): LongWord;

implementation

uses
  Runtime.Memory,
  Drivers.UsbTopology;

function ParseUsbHubDescriptor(Data: PByte; Length: LongWord; IsSuperSpeed: Boolean;
  out Hub: TUsbHubDescription): Boolean;
var
  DescriptorLength: LongWord;
  Port: LongWord;
  ByteIndex: LongWord;
  PowerOnUnits: Byte;
begin
  FillMemory(@Hub, SizeOf(Hub), 0);
  Result := False;
  if (Data = nil) or (Length < UsbHubDescriptorMinimum) then
    Exit;
  DescriptorLength := Data[0];
  if DescriptorLength > Length then
    DescriptorLength := Length;
  if IsSuperSpeed then
  begin
    if (Data[1] <> UsbDescriptorSuperSpeedHub) or (DescriptorLength < UsbSuperSpeedHubDescriptorLength) then
      Exit;
  end
  else if (Data[1] <> UsbDescriptorHub) or (DescriptorLength < UsbHubDescriptorMinimum) then
    Exit;
  Hub.DeclaredPortCount := Data[2];
  if Hub.DeclaredPortCount = 0 then
    Exit;
  Hub.PortCount := Hub.DeclaredPortCount;
  if Hub.PortCount > MaximumHubPorts then
    Hub.PortCount := MaximumHubPorts;
  Hub.Characteristics := Data[3] or (Word(Data[4]) shl 8);
  if (Hub.Characteristics and 2) <> 0 then
    Hub.PowerSwitching := HubPowerSwitchingNone
  else
    Hub.PowerSwitching := Hub.Characteristics and 1;
  Hub.IsCompound := (Hub.Characteristics and 4) <> 0;
  if not IsSuperSpeed then
    Hub.ThinkTime := (Hub.Characteristics shr 5) and 3;
  { Byte by byte: a wider read could go past the descriptor's end. }
  PowerOnUnits := Data[5];
  Hub.PowerOnMilliseconds := LongWord(PowerOnUnits) * 2;
  { DeviceRemovable: bit 0 is reserved, bit N is port N; a USB 3 hub's
    is at byte 10 (two bytes), a USB 2 hub's at byte 7. }
  if IsSuperSpeed then
    ByteIndex := 10
  else
    ByteIndex := 7;
  for Port := 1 to Hub.PortCount do
    if (ByteIndex + Port div 8 < DescriptorLength) and
       ((Data[ByteIndex + Port div 8] and (1 shl (Port mod 8))) <> 0) then
      Hub.NonRemovablePorts := Hub.NonRemovablePorts or (LongWord(1) shl Port);
  Result := True;
end;

procedure DecodeUsbHubPortStatus(Data: PByte; out PortStatus: TUsbHubPortStatus);
begin
  PortStatus.Status := Data[0] or (Word(Data[1]) shl 8);
  PortStatus.Change := Data[2] or (Word(Data[3]) shl 8);
end;

function UsbHubPortSpeed(const PortStatus: TUsbHubPortStatus; IsSuperSpeed: Boolean): LongWord;
begin
  if IsSuperSpeed then
    Result := UsbSpeedSuper
  else if (PortStatus.Status and HubPortLowSpeed) <> 0 then
    Result := UsbSpeedLow
  else if (PortStatus.Status and HubPortHighSpeed) <> 0 then
    Result := UsbSpeedHigh
  else
    Result := UsbSpeedFull;
end;

function UsbHubPortIsPowered(const PortStatus: TUsbHubPortStatus; IsSuperSpeed: Boolean): Boolean;
begin
  if IsSuperSpeed then
    Result := (PortStatus.Status and SuperSpeedHubPortPower) <> 0
  else
    Result := (PortStatus.Status and HubPortPower) <> 0;
end;

function UsbHubPortNeedsWarmReset(const PortStatus: TUsbHubPortStatus): Boolean;
var
  LinkState: LongWord;
begin
  LinkState := (PortStatus.Status shr SuperSpeedHubPortLinkStateShift) and SuperSpeedHubPortLinkStateMask;
  Result := (LinkState = SuperSpeedLinkInactive) or (LinkState = SuperSpeedLinkCompliance);
end;

procedure UsbHubChangeFeaturesFor(const PortStatus: TUsbHubPortStatus; IsSuperSpeed: Boolean;
  out Features: TUsbHubChangeFeatures);

  procedure Add(Bit: Word; Feature: Byte);
  begin
    if (PortStatus.Change and Bit) <> 0 then
    begin
      Features.Features[Features.Count] := Feature;
      Inc(Features.Count);
    end;
  end;

begin
  Features.Count := 0;
  Add(HubPortConnectionChange, PortFeatureConnectionChange);
  Add(HubPortOverCurrentChange, PortFeatureOverCurrentChange);
  Add(HubPortResetChange, PortFeatureResetChange);
  if IsSuperSpeed then
  begin
    Add(SuperSpeedHubPortWarmResetChange, PortFeatureWarmResetChange);
    Add(SuperSpeedHubPortLinkStateChange, PortFeatureLinkStateChange);
    Add(SuperSpeedHubPortConfigErrorChange, PortFeatureConfigErrorChange);
  end
  else
  begin
    Add(HubPortEnableChange, PortFeatureEnableChange);
    Add(HubPortSuspendChange, PortFeatureSuspendChange);
  end;
end;

function UsbHubChangeBitmapLength(PortCount: LongWord): LongWord;
begin
  Result := (PortCount + 1 + 7) div 8;
end;

end.
