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
  Hubs and the tree of devices behind them, in memory: route strings
  down to depth 5 and the ports a route string cannot name; which
  transaction translator a device is reached through (a high speed
  hub's, with its port and multiple TTs, inherited through full speed
  hubs, none on root ports and for high and SuperSpeed devices); which
  speeds a hub can have behind it; each speed's default control packet
  size and interval units (SuperSpeedPlus as SuperSpeed); USB 2 and USB 3 hub descriptors
  (power switching, think time, power-on time, non-removable ports, a
  hub declaring more ports than a route string names, and broken ones
  read from guarded buffers at every length); port status words (speed,
  power, the change features to clear, warm reset); and an xHCI
  controller's supported protocol capabilities (USB 2 and USB 3 port
  ranges, default and listed protocol speed IDs, a capability list
  that never ends).
}
unit UsbHubTests;

{$mode objfpc}
{$pointermath on}

interface

procedure TestUsbHubs;

implementation

uses
  SysUtils,
  Drivers.UsbTopology,
  Drivers.UsbHubDescriptors,
  Drivers.XhciProtocols,
  UsbTestChecks;

procedure TestRouteStrings;
var
  Route: LongWord;
begin
  Check(UsbChildRouteString(0, 0, 3, Route), 'port 3 of a hub on a root port');
  CheckNumber(Route, $3, 'its route string');
  Check(UsbChildRouteString($3, 1, 2, Route), 'port 2 of the hub behind it');
  CheckNumber(Route, $23, 'its route string');
  Check(UsbChildRouteString($4321, 4, 15, Route), 'port 15 of the fifth hub');
  CheckNumber(Route, $F4321, 'its route string');
  Check(not UsbChildRouteString($54321, 5, 1, Route), 'a sixth hub has no devices');
  CheckNumber(Route, 0, 'no route string for it');
  Check(not UsbChildRouteString(0, 0, 0, Route), 'there is no port 0');
  Check(not UsbChildRouteString(0, 0, 16, Route), 'port 16 cannot be named');
  Check(not UsbChildRouteString($30, 1, 1, Route), 'a hub route string longer than its depth is refused');
end;

procedure TestTranslators;
var
  None: TUsbTranslator;
  Translator: TUsbTranslator;
  HubTranslator: TUsbTranslator;
begin
  FillChar(None, SizeOf(None), 0);
  UsbChildTranslator(UsbSpeedFull, UsbSpeedHigh, 7, 3, True, None, Translator);
  CheckNumber(Translator.HubSlot, 7, 'a full speed device on a high speed hub: the hub''s slot');
  CheckNumber(Translator.PortNumber, 3, 'and its port');
  Check(Translator.IsMultiple, 'with multiple TTs');
  UsbChildTranslator(UsbSpeedLow, UsbSpeedHigh, 9, 1, False, None, Translator);
  Check((Translator.HubSlot = 9) and (Translator.PortNumber = 1) and not Translator.IsMultiple,
    'a low speed device on a single TT hub');
  HubTranslator.HubSlot := 5;
  HubTranslator.PortNumber := 2;
  HubTranslator.IsMultiple := False;
  UsbChildTranslator(UsbSpeedLow, UsbSpeedFull, 11, 4, False, HubTranslator, Translator);
  Check((Translator.HubSlot = 5) and (Translator.PortNumber = 2),
    'behind a full speed hub: the translator the full speed hub is reached through');
  UsbChildTranslator(UsbSpeedFull, UsbSpeedFull, 11, 4, False, None, Translator);
  CheckNumber(Translator.HubSlot, 0, 'behind full speed hubs only: none');
  UsbChildTranslator(UsbSpeedHigh, UsbSpeedHigh, 7, 3, True, None, Translator);
  CheckNumber(Translator.HubSlot, 0, 'a high speed device needs none');
  UsbChildTranslator(UsbSpeedSuper, UsbSpeedSuper, 7, 3, False, None, Translator);
  CheckNumber(Translator.HubSlot, 0, 'a SuperSpeed device needs none');
  UsbChildTranslator(UsbSpeedFull, 0, 0, 2, False, None, Translator);
  CheckNumber(Translator.HubSlot, 0, 'on a root port: none');
end;

procedure TestSpeedsBehindHubs;
begin
  Check(UsbChildSpeedFitsHub(UsbSpeedSuper, UsbSpeedSuper), 'SuperSpeed on a USB 3 hub');
  Check(not UsbChildSpeedFitsHub(UsbSpeedHigh, UsbSpeedSuper), 'no high speed device on a USB 3 hub');
  Check(not UsbChildSpeedFitsHub(UsbSpeedSuper, UsbSpeedHigh), 'no SuperSpeed device on a USB 2 hub');
  Check(UsbChildSpeedFitsHub(UsbSpeedLow, UsbSpeedHigh), 'low speed on a high speed hub');
  Check(UsbChildSpeedFitsHub(UsbSpeedFull, UsbSpeedFull), 'full speed on a full speed hub');
  Check(not UsbChildSpeedFitsHub(UsbSpeedHigh, UsbSpeedFull), 'no high speed device on a full speed hub');
  Check(UsbSpeedIsSuper(UsbSpeedSuperPlus), 'super plus is SuperSpeed');
  Check(StrComp(UsbSpeedName(UsbSpeedHigh), 'high') = 0, 'the name of high speed');
end;

const
  { A USB 2 hub, 4 ports: power per port, TT think time 3 (32 bit
    times), port indicators; 100 ms power-on; port 3 non-removable. }
  Usb2HubDescriptor: array[0..8] of Byte = ($09, $29, $04, $E9, $00, $32, $64, $08, $FF);
  { A USB 3 hub, 4 ports: ganged power, 20 ms; port 2 non-removable. }
  Usb3HubDescriptor: array[0..11] of Byte = ($0C, $2A, $04, $08, $00, $0A, $00, $00, $00, $00, $04, $00);
  { A USB 2 hub declaring 20 ports (more than a route string names). }
  WideHubDescriptor: array[0..10] of Byte = ($0B, $29, $14, $02, $00, $01, $00, $00, $00, $00, $00);

{ What each speed's default control endpoint and intervals are: every
  USB 3 speed (SuperSpeedPlus too: a USB 3.2 Gen 2 stick on a laptop's
  port, refused by the controller with an 8-byte packet) as SuperSpeed. }
procedure TestSpeedRules;
begin
  CheckNumber(UsbDefaultControlPacketSize(UsbSpeedSuperPlus), 512, 'SuperSpeedPlus control packets');
  CheckNumber(UsbDefaultControlPacketSize(UsbSpeedSuper), 512, 'SuperSpeed control packets');
  CheckNumber(UsbDefaultControlPacketSize(UsbSpeedHigh), 64, 'high speed control packets');
  CheckNumber(UsbDefaultControlPacketSize(UsbSpeedFull), 8, 'full speed control packets (first read)');
  CheckNumber(UsbDefaultControlPacketSize(UsbSpeedLow), 8, 'low speed control packets');
  Check(UsbIntervalIsExponent(UsbSpeedSuperPlus) and UsbIntervalIsExponent(UsbSpeedSuper) and
    UsbIntervalIsExponent(UsbSpeedHigh), 'high speed and USB 3 intervals are exponents');
  Check(not UsbIntervalIsExponent(UsbSpeedFull) and not UsbIntervalIsExponent(UsbSpeedLow),
    'full and low speed intervals are milliseconds');
end;

procedure TestHubDescriptors;
var
  Hub: TUsbHubDescription;
  Length: LongWord;
begin
  Check(ParseUsbHubDescriptor(GuardedCopy(@Usb2HubDescriptor[0], SizeOf(Usb2HubDescriptor)),
    SizeOf(Usb2HubDescriptor), False, Hub), 'a USB 2 hub descriptor');
  CheckNumber(Hub.PortCount, 4, 'its ports');
  CheckNumber(Hub.PowerSwitching, HubPowerSwitchingIndividual, 'its power switching');
  Check(not Hub.IsCompound, 'not compound');
  CheckNumber(Hub.ThinkTime, 3, 'its TT think time');
  CheckNumber(Hub.PowerOnMilliseconds, 100, 'its power-on time');
  CheckNumber(Hub.NonRemovablePorts, 1 shl 3, 'its non-removable ports');
  Check(not ParseUsbHubDescriptor(GuardedCopy(@Usb2HubDescriptor[0], SizeOf(Usb2HubDescriptor)),
    SizeOf(Usb2HubDescriptor), True, Hub), 'a USB 2 hub descriptor is not a USB 3 one');

  Check(ParseUsbHubDescriptor(GuardedCopy(@Usb3HubDescriptor[0], SizeOf(Usb3HubDescriptor)),
    SizeOf(Usb3HubDescriptor), True, Hub), 'a USB 3 hub descriptor');
  CheckNumber(Hub.PortCount, 4, 'its ports');
  CheckNumber(Hub.PowerSwitching, HubPowerSwitchingGanged, 'its power switching');
  CheckNumber(Hub.ThinkTime, 0, 'no think time on USB 3');
  CheckNumber(Hub.PowerOnMilliseconds, 20, 'its power-on time');
  CheckNumber(Hub.NonRemovablePorts, 1 shl 2, 'its non-removable ports');
  Check(not ParseUsbHubDescriptor(GuardedCopy(@Usb3HubDescriptor[0], 11), 11, True, Hub),
    'a USB 3 hub descriptor cut short');

  Check(ParseUsbHubDescriptor(GuardedCopy(@WideHubDescriptor[0], SizeOf(WideHubDescriptor)),
    SizeOf(WideHubDescriptor), False, Hub), 'a hub declaring 20 ports');
  CheckNumber(Hub.PortCount, MaximumHubPorts, 'the ports used');
  CheckNumber(Hub.DeclaredPortCount, 20, 'the ports declared');
  CheckNumber(Hub.PowerSwitching, HubPowerSwitchingNone, 'no power switching');

  { Cut short at every length, and with its length byte saying more
    than there is. }
  for Length := 0 to SizeOf(Usb2HubDescriptor) do
    Check(ParseUsbHubDescriptor(GuardedCopy(@Usb2HubDescriptor[0], Length), Length, False, Hub) =
      (Length >= UsbHubDescriptorMinimum), 'a USB 2 hub descriptor of ' + IntToStr(Length) + ' bytes');
  for Length := 0 to SizeOf(Usb3HubDescriptor) do
    ParseUsbHubDescriptor(GuardedCopy(@Usb3HubDescriptor[0], Length), Length, True, Hub);
  Check(not ParseUsbHubDescriptor(nil, 0, False, Hub), 'no descriptor');
  Check(not ParseUsbHubDescriptor(GuardedCopy(nil, 9), 9, False, Hub), 'zeros');
end;

procedure TestPortStatus;
const
  LowSpeedPort: array[0..3] of Byte = ($03, $03, $11, $00);
  HighSpeedPort: array[0..3] of Byte = ($03, $05, $00, $00);
  InactiveLink: array[0..3] of Byte = ($C1, $02, $61, $00);
var
  PortStatus: TUsbHubPortStatus;
  Features: TUsbHubChangeFeatures;
begin
  DecodeUsbHubPortStatus(@LowSpeedPort[0], PortStatus);
  CheckNumber(PortStatus.Status, $0303, 'the status word');
  CheckNumber(PortStatus.Change, $0011, 'the change word');
  CheckNumber(UsbHubPortSpeed(PortStatus, False), UsbSpeedLow, 'a low speed device');
  Check(UsbHubPortIsPowered(PortStatus, False), 'a powered USB 2 port');
  UsbHubChangeFeaturesFor(PortStatus, False, Features);
  CheckNumber(Features.Count, 2, 'two changes to clear');
  Check((Features.Features[0] = PortFeatureConnectionChange) and (Features.Features[1] = PortFeatureResetChange),
    'the connection and reset changes');
  DecodeUsbHubPortStatus(@HighSpeedPort[0], PortStatus);
  CheckNumber(UsbHubPortSpeed(PortStatus, False), UsbSpeedHigh, 'a high speed device');
  PortStatus.Status := $0103;
  CheckNumber(UsbHubPortSpeed(PortStatus, False), UsbSpeedFull, 'a full speed device');

  DecodeUsbHubPortStatus(@InactiveLink[0], PortStatus);
  CheckNumber(UsbHubPortSpeed(PortStatus, True), UsbSpeedSuper, 'a USB 3 hub''s device');
  Check(UsbHubPortIsPowered(PortStatus, True), 'a powered USB 3 port (bit 9)');
  Check(UsbHubPortNeedsWarmReset(PortStatus), 'an inactive link needs a warm reset');
  UsbHubChangeFeaturesFor(PortStatus, True, Features);
  CheckNumber(Features.Count, 3, 'three USB 3 changes to clear');
  Check((Features.Features[0] = PortFeatureConnectionChange) and
    (Features.Features[1] = PortFeatureWarmResetChange) and (Features.Features[2] = PortFeatureLinkStateChange),
    'the connection, warm reset and link state changes');
  PortStatus.Status := $0203;
  Check(not UsbHubPortNeedsWarmReset(PortStatus), 'a link in U0 needs none');

  CheckNumber(UsbHubChangeBitmapLength(4), 1, 'a 4 port hub''s change bitmap');
  CheckNumber(UsbHubChangeBitmapLength(7), 1, 'a 7 port hub''s change bitmap');
  CheckNumber(UsbHubChangeBitmapLength(8), 2, 'an 8 port hub''s change bitmap');
  CheckNumber(UsbHubChangeBitmapLength(15), 2, 'a 15 port hub''s change bitmap');
end;

{ --- Supported protocol capabilities -------------------------------------------- }

const
  CapabilityWords = 256;

var
  Capabilities: array[0..CapabilityWords - 1] of LongWord;

function ReadCapability(Context: Pointer; Offset: LongWord): LongWord;
begin
  if (Offset mod 4 <> 0) or (Offset div 4 >= CapabilityWords) then
    Exit(0);
  Result := Capabilities[Offset div 4];
end;

procedure SetCapability(Offset: LongWord; Value: LongWord);
begin
  Capabilities[Offset div 4] := Value;
end;

{ A controller like the ones in AMD's laptops: legacy support at 100h,
  USB 2 on ports 1-2 (no PSIs) at 108h, USB 3.1 on ports 3-4 with two
  PSIs (5 and 10 Gb/s) at 120h, then a capability of ID 0 at 140h
  that ends the list. }
procedure BuildCapabilities;
begin
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  SetCapability($100, $00000201);
  SetCapability($108, $02000602);
  SetCapability($10C, $20425355);
  SetCapability($110, $00000201);
  SetCapability($120, $03100802);
  SetCapability($124, $20425355);
  SetCapability($128, $20000203);
  SetCapability($130, $00050131);
  SetCapability($134, $000A4132);
end;

procedure TestXhciProtocols;
var
  Table: TXhciProtocolTable;
  Index: LongWord;
begin
  BuildCapabilities;
  CheckNumber(FindXhciExtendedCapability(@ReadCapability, nil, $100, ExtendedCapabilityLegacySupport, 0), $100,
    'the legacy support capability');
  CheckNumber(FindXhciExtendedCapability(@ReadCapability, nil, $100, ExtendedCapabilitySupportedProtocol, 0),
    $108, 'the first supported protocol');
  CheckNumber(FindXhciExtendedCapability(@ReadCapability, nil, $100, ExtendedCapabilitySupportedProtocol, $108),
    $120, 'the second supported protocol');
  CheckNumber(FindXhciExtendedCapability(@ReadCapability, nil, $100, ExtendedCapabilitySupportedProtocol, $120),
    0, 'no third');
  ReadXhciProtocols(@ReadCapability, nil, $100, Table);
  CheckNumber(Table.Count, 2, 'two protocols');
  CheckNumber(XhciPortMajorRevision(Table, 1), 2, 'port 1 is USB 2');
  CheckNumber(XhciPortMajorRevision(Table, 2), 2, 'port 2 is USB 2');
  CheckNumber(XhciPortMajorRevision(Table, 3), 3, 'port 3 is USB 3');
  CheckNumber(XhciPortMajorRevision(Table, 5), 0, 'port 5 is no port');
  CheckNumber(XhciPortSpeed(Table, 1, 3), UsbSpeedHigh, 'speed ID 3 on a USB 2 port (default IDs)');
  CheckNumber(XhciPortSpeed(Table, 2, 2), UsbSpeedLow, 'speed ID 2 on a USB 2 port');
  CheckNumber(XhciPortSpeed(Table, 2, 1), UsbSpeedFull, 'speed ID 1 on a USB 2 port');
  CheckNumber(XhciPortSpeed(Table, 3, 1), UsbSpeedSuper, 'PSI 1 on a USB 3 port: 5 Gb/s');
  CheckNumber(XhciPortSpeed(Table, 4, 2), UsbSpeedSuperPlus, 'PSI 2 on a USB 3 port: 10 Gb/s');
  CheckNumber(XhciPortSpeed(Table, 4, 4), UsbSpeedSuper, 'an ID it does not list: the default');
  CheckNumber(XhciPortSpeed(Table, 3, 0), 0, 'speed ID 0: no device');

  { A list longer than any controller's (each capability pointing to
    the next, all the way): the walk stops. }
  for Index := 0 to CapabilityWords - 1 do
    Capabilities[Index] := $00000105;
  CheckNumber(FindXhciExtendedCapability(@ReadCapability, nil, 4, ExtendedCapabilitySupportedProtocol, 0), 0,
    'an endless list has none');
  ReadXhciProtocols(@ReadCapability, nil, 4, Table);
  CheckNumber(Table.Count, 0, 'nor protocols');
  { Protocols past the most kept. }
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  for Index := 0 to 15 do
  begin
    SetCapability($100 + Index * $10, $02000402);
    SetCapability($108 + Index * $10, (Index + 1) or ($01 shl 8));
  end;
  ReadXhciProtocols(@ReadCapability, nil, $100, Table);
  CheckNumber(Table.Count, MaximumXhciProtocols, 'protocols kept, at most');
end;

procedure TestUsbHubs;
begin
  TestRouteStrings;
  TestTranslators;
  TestSpeedsBehindHubs;
  TestSpeedRules;
  TestHubDescriptors;
  TestPortStatus;
  TestXhciProtocols;
end;

end.
