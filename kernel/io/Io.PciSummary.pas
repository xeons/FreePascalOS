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
  A PCI function as anyone may see it, for the Device Manager
  (HardwareDataPciDevice, TAbiPciDevice): its IDs and class, the bridge's
  bus range, the capability lists, the PCI Express link, the BARs as
  measured at start (Io.PciSizes) and the driver its device node is
  bound to and started (Io.PciBus, Io.DeviceNodes: the node is the one
  record of which driver has a function). The BARs' addresses only for
  root.

  Only reads configuration space; never a register of the device.
}
unit Io.PciSummary;

{$mode objfpc}

interface

uses
  Abi.SystemCalls;

{ False if there is no function Index. }
function DescribePciDevice(Index: Integer; WithAddresses: Boolean; out Item: TAbiPciDevice): Boolean;

implementation

uses
  Runtime.Memory,
  Io.Pci,
  Io.PciSizes,
  Io.DeviceNodes,
  Io.PciBus;

const
  ConfigurationSubsystemVendor = $2C;
  ConfigurationSubsystem = $2E;
  ConfigurationCommand = $04;
  ConfigurationStatus = $06;
  ConfigurationCapabilities = $34;
  ConfigurationInterruptPin = $3D;
  ConfigurationSecondaryBus = $19;
  ConfigurationSubordinateBus = $1A;
  StatusHasCapabilities = $0010;
  CommandInterruptDisable = $0400;
  HeaderTypeBridge = 1;
  BarIoSpace = $1;
  BarTypeMask = $6;
  BarType64Bit = $4;
  BarPrefetchable = $8;
  { Loops in a damaged list stop here. }
  MaximumListSteps = 48;
  ExtendedSpaceStart = $100;
  CapabilityMessage = $05;
  CapabilityExtendedMessage = $11;
  MessageControlEnable = $0001;
  ExtendedControlEnable = $8000;
  ExpressCapabilities = $02;
  ExpressLinkCapabilities = $0C;
  ExpressLinkStatus = $12;

procedure ReadBars(Device: PPciDevice; Index: Integer; WithAddresses: Boolean; var Item: TAbiPciDevice);
var
  BarCount: Integer;
  BarIndex: Integer;
  Low: LongWord;
  Bar: TPciBar;
begin
  if Device^.HeaderType = HeaderTypeBridge then
    BarCount := 2
  else if Device^.HeaderType = 0 then
    BarCount := PciBarCount
  else
    BarCount := 0;
  BarIndex := 0;
  while BarIndex < BarCount do
  begin
    Item.BarSizes[BarIndex] := RecordedPciBarSize(Index, BarIndex);
    Low := PciRead32(Device, PciConfigurationBar0 + Word(BarIndex) * 4);
    if Item.BarSizes[BarIndex] <> 0 then
    begin
      Item.BarFlags[BarIndex] := PciBarPresent;
      if (Low and BarIoSpace) <> 0 then
        Item.BarFlags[BarIndex] := Item.BarFlags[BarIndex] or PciBarIsIoPort
      else
      begin
        if (Low and BarTypeMask) = BarType64Bit then
          Item.BarFlags[BarIndex] := Item.BarFlags[BarIndex] or PciBarIs64Bit;
        if (Low and BarPrefetchable) <> 0 then
          Item.BarFlags[BarIndex] := Item.BarFlags[BarIndex] or PciBarPrefetchable;
      end;
      if WithAddresses and ReadRecordedPciBar(Index, BarIndex, Bar) then
        Item.BarAddresses[BarIndex] := Bar.PhysicalAddress;
    end;
    { A 64-bit memory BAR takes the next one too. }
    if ((Low and BarIoSpace) = 0) and ((Low and BarTypeMask) = BarType64Bit) then
      Inc(BarIndex);
    Inc(BarIndex);
  end;
  Item.ExpansionRomSize := RecordedPciRomSize(Index);
end;

procedure ReadExpress(Device: PPciDevice; Offset: Word; var Item: TAbiPciDevice);
var
  LinkCapabilities: LongWord;
  LinkStatus: Word;
begin
  Item.Flags := Item.Flags or PciDeviceExpress;
  Item.ExpressType := Byte((PciRead16(Device, Offset + ExpressCapabilities) shr 4) and $F);
  LinkCapabilities := PciRead32(Device, Offset + ExpressLinkCapabilities);
  LinkStatus := PciRead16(Device, Offset + ExpressLinkStatus);
  Item.MaximumLinkSpeed := Byte(LinkCapabilities and $F);
  Item.MaximumLinkWidth := Byte((LinkCapabilities shr 4) and $3F);
  Item.LinkSpeed := Byte(LinkStatus and $F);
  Item.LinkWidth := Byte((LinkStatus shr 4) and $3F);
end;

procedure ReadCapabilities(Device: PPciDevice; var Item: TAbiPciDevice);
var
  Offset: Word;
  Id: Byte;
  Steps: Integer;
  Header: LongWord;
  ExtendedOffset: Word;
begin
  if (PciRead16(Device, ConfigurationStatus) and StatusHasCapabilities) = 0 then
    Exit;
  Offset := PciRead8(Device, ConfigurationCapabilities) and $FC;
  Steps := 0;
  while (Offset >= $40) and (Steps < MaximumListSteps) do
  begin
    Id := PciRead8(Device, Offset);
    if Item.CapabilityCount < PciSummaryCapabilities then
    begin
      Item.CapabilityIds[Item.CapabilityCount] := Id;
      Inc(Item.CapabilityCount);
    end;
    case Id of
      PciCapabilityExpress: ReadExpress(Device, Offset, Item);
      CapabilityMessage:
        if (PciRead16(Device, Offset + 2) and MessageControlEnable) <> 0 then
          Item.InterruptFlags := Item.InterruptFlags or PciInterruptMessageEnabled;
      CapabilityExtendedMessage:
        if (PciRead16(Device, Offset + 2) and ExtendedControlEnable) <> 0 then
          Item.InterruptFlags := Item.InterruptFlags or PciInterruptExtendedMessageEnabled;
    end;
    Offset := PciRead8(Device, Offset + 1) and $FC;
    Inc(Steps);
  end;
  if (Item.Flags and PciDeviceExpress) = 0 then
    Exit;
  { The extended capabilities: a header of 32 bits each (ID, version,
    next offset), from 100h. }
  ExtendedOffset := ExtendedSpaceStart;
  Steps := 0;
  while (ExtendedOffset >= ExtendedSpaceStart) and (Steps < MaximumListSteps) do
  begin
    Header := PciRead32(Device, ExtendedOffset);
    if (Header = 0) or (Header = $FFFFFFFF) then
      Break;
    if Item.ExtendedCapabilityCount < PciSummaryCapabilities then
    begin
      Item.ExtendedCapabilityIds[Item.ExtendedCapabilityCount] := Word(Header and $FFFF);
      Inc(Item.ExtendedCapabilityCount);
    end;
    ExtendedOffset := Word((Header shr 20) and $FFC);
    Inc(Steps);
  end;
end;

{ The driver started on Device's node, nil if none (no node yet, no
  driver, or not started). Nodes are never freed and descriptions are
  static, so this reads them without the tree lock. }
function StartedDriverName(Device: PPciDevice): PChar;
var
  Node: PDeviceNode;
begin
  Result := nil;
  Node := FindPciNode(Device);
  if (Node <> nil) and (Node^.State = DeviceStateStarted) and (Node^.Driver <> nil) then
    Result := Node^.Driver^.Name;
end;

procedure CopyName(Name: PChar; var Destination: array of Char);
var
  Index: Integer;
begin
  if Name = nil then
    Exit;
  Index := 0;
  while (Name[Index] <> #0) and (Index < High(Destination)) do
  begin
    Destination[Index] := Name[Index];
    Inc(Index);
  end;
  Destination[Index] := #0;
end;

function DescribePciDevice(Index: Integer; WithAddresses: Boolean; out Item: TAbiPciDevice): Boolean;
var
  Device: PPciDevice;
  Command: Word;
begin
  ZeroMemory(@Item, SizeOf(Item));
  if (Index < 0) or (Index >= PciDeviceCount) then
    Exit(False);
  Device := PciDeviceAt(Index);
  Item.Segment := Device^.Segment;
  Item.Bus := Device^.Bus;
  Item.Device := Device^.Device;
  Item.FunctionNumber := Device^.FunctionNumber;
  Item.HeaderType := Device^.HeaderType;
  Item.VendorId := Device^.VendorId;
  Item.DeviceId := Device^.DeviceId;
  Item.ClassCode := Device^.ClassCode;
  Item.Subclass := Device^.Subclass;
  Item.ProgrammingInterface := Device^.ProgrammingInterface;
  Item.Revision := Device^.Revision;
  CopyName(StartedDriverName(Device), Item.Driver);
  Result := True;
  if Device^.Removed then
  begin
    { Its configuration space went with it. }
    Item.Flags := PciDeviceRemoved;
    Exit;
  end;
  Command := PciRead16(Device, ConfigurationCommand);
  Item.Command := Command;
  Item.Status := PciRead16(Device, ConfigurationStatus);
  if (Command and CommandInterruptDisable) <> 0 then
    Item.InterruptFlags := PciInterruptLineDisabled;
  Item.InterruptPin := PciRead8(Device, ConfigurationInterruptPin);
  if Device^.HeaderType = HeaderTypeBridge then
  begin
    Item.SecondaryBus := PciRead8(Device, ConfigurationSecondaryBus);
    Item.SubordinateBus := PciRead8(Device, ConfigurationSubordinateBus);
  end
  else if Device^.HeaderType = 0 then
  begin
    Item.SubsystemVendorId := PciRead16(Device, ConfigurationSubsystemVendor);
    Item.SubsystemId := PciRead16(Device, ConfigurationSubsystem);
  end;
  ReadBars(Device, Index, WithAddresses, Item);
  ReadCapabilities(Device, Item);
end;

end.
