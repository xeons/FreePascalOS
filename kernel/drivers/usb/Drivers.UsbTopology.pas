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
  Where a USB device sits in the tree of hubs, and what the xHCI slot
  context needs to know about it.

  Speeds are the xHCI's default protocol speed IDs (Drivers.XhciProtocols
  maps a controller's own IDs to them): full 1, low 2, high 3, super 4
  (5 Gb/s), super plus 5 (10 Gb/s and up).

  A device on a root port is at depth 0. Behind hubs, its route string
  says the way down: four bits per hub, the hub's port number (1-15),
  the first hub's in the lowest four bits. USB allows five hubs in a
  chain (seven tiers with the root and the device), so a route string
  has at most five ports, a hub at depth 5 can take no devices, and a
  hub port numbered above 15 cannot be named (USB 3 hubs have at most
  15; USB 2 hubs may say more, and those ports are left unused).

  A low or full speed device behind a high speed hub is reached through
  that hub's transaction translator (TT): the slot context names the
  hub's slot, the hub port the device is reached by, and whether the
  hub has a TT per port (multiple TTs, MTT). The TT is the nearest high
  speed hub's: a full speed hub behind it shares it with the devices
  behind that hub. On a root port (or behind full speed hubs only) the
  controller itself talks low and full speed, and there is none.

  Plain Pascal with no kernel dependencies: the host test
  (tools/UsbDescriptorTest) checks it.
}
unit Drivers.UsbTopology;

{$mode objfpc}

interface

const
  UsbSpeedFull = 1;
  UsbSpeedLow = 2;
  UsbSpeedHigh = 3;
  UsbSpeedSuper = 4;
  UsbSpeedSuperPlus = 5;

  { Hubs in a chain, at most (USB 2.0 section 4.1.1, USB 3.2 section
    10.1.3). }
  MaximumHubDepth = 5;
  { The highest hub port a route string can name. }
  MaximumRoutedPort = 15;

type
  { The transaction translator of a low or full speed device behind a
    high speed hub (all zero: none). }
  TUsbTranslator = record
    HubSlot: LongWord;
    PortNumber: LongWord;
    IsMultiple: Boolean;
  end;

{ True for SuperSpeed and faster: the USB 3 side of the bus. }
function UsbSpeedIsSuper(Speed: LongWord): Boolean;
{ "low", "full", "high", "super", "super plus" (or "unknown"). }
function UsbSpeedName(Speed: LongWord): PChar;
{ The default control endpoint's packet size before the device
  descriptor says: 512 on every USB 3 speed (SuperSpeed and
  SuperSpeedPlus alike: a controller refuses Address Device for a USB 3
  device with less), 64 on high speed, 8 on full and low speed (a full
  speed device's own size is read after). }
function UsbDefaultControlPacketSize(Speed: LongWord): Word;
{ True if an endpoint's bInterval is an exponent (2^(bInterval-1)
  microframes): on high speed and every USB 3 speed. On full and low
  speed it counts milliseconds. }
function UsbIntervalIsExponent(Speed: LongWord): Boolean;

{ The route string of a device on port Port of a hub whose route string
  is HubRoute, at depth HubDepth. False if it cannot have one: the hub
  is too deep, or Port is 0 or above MaximumRoutedPort. }
function UsbChildRouteString(HubRoute, HubDepth, Port: LongWord; out Route: LongWord): Boolean;

{ The translator of a device of speed ChildSpeed on port Port of a hub
  of speed HubSpeed in slot HubSlot (with multiple TTs in use or not),
  whose own translator is HubTranslator. }
procedure UsbChildTranslator(ChildSpeed, HubSpeed, HubSlot, Port: LongWord; HubIsMultipleTranslator: Boolean;
  const HubTranslator: TUsbTranslator; out Translator: TUsbTranslator);

{ Whether a device of speed ChildSpeed can be on a hub of speed HubSpeed:
  USB 3 hubs have SuperSpeed devices only, USB 2 hubs none, and no high
  speed device is behind a full speed hub. }
function UsbChildSpeedFitsHub(ChildSpeed, HubSpeed: LongWord): Boolean;

implementation

function UsbSpeedIsSuper(Speed: LongWord): Boolean;
begin
  Result := Speed >= UsbSpeedSuper;
end;

function UsbDefaultControlPacketSize(Speed: LongWord): Word;
begin
  if UsbSpeedIsSuper(Speed) then
    Result := 512
  else if Speed = UsbSpeedHigh then
    Result := 64
  else
    Result := 8;
end;

function UsbIntervalIsExponent(Speed: LongWord): Boolean;
begin
  Result := (Speed = UsbSpeedHigh) or UsbSpeedIsSuper(Speed);
end;

function UsbSpeedName(Speed: LongWord): PChar;
begin
  case Speed of
    UsbSpeedLow: Result := 'low';
    UsbSpeedFull: Result := 'full';
    UsbSpeedHigh: Result := 'high';
    UsbSpeedSuper: Result := 'super';
    UsbSpeedSuperPlus: Result := 'super plus';
  else
    Result := 'unknown';
  end;
end;

function UsbChildRouteString(HubRoute, HubDepth, Port: LongWord; out Route: LongWord): Boolean;
begin
  Route := 0;
  Result := (HubDepth < MaximumHubDepth) and (Port >= 1) and (Port <= MaximumRoutedPort) and
    ((HubRoute shr (4 * HubDepth)) = 0);
  if Result then
    Route := HubRoute or (Port shl (4 * HubDepth));
end;

procedure UsbChildTranslator(ChildSpeed, HubSpeed, HubSlot, Port: LongWord; HubIsMultipleTranslator: Boolean;
  const HubTranslator: TUsbTranslator; out Translator: TUsbTranslator);
begin
  Translator.HubSlot := 0;
  Translator.PortNumber := 0;
  Translator.IsMultiple := False;
  if (ChildSpeed <> UsbSpeedLow) and (ChildSpeed <> UsbSpeedFull) then
    Exit;
  if HubSpeed = UsbSpeedHigh then
  begin
    Translator.HubSlot := HubSlot;
    Translator.PortNumber := Port;
    Translator.IsMultiple := HubIsMultipleTranslator;
  end
  else if (HubSpeed = UsbSpeedFull) or (HubSpeed = UsbSpeedLow) then
    Translator := HubTranslator;
end;

function UsbChildSpeedFitsHub(ChildSpeed, HubSpeed: LongWord): Boolean;
begin
  if UsbSpeedIsSuper(HubSpeed) then
    Exit(UsbSpeedIsSuper(ChildSpeed));
  case ChildSpeed of
    UsbSpeedLow, UsbSpeedFull: Result := HubSpeed in [UsbSpeedFull, UsbSpeedHigh];
    UsbSpeedHigh: Result := HubSpeed = UsbSpeedHigh;
  else
    Result := False;
  end;
end;

end.
