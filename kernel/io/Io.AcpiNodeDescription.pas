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
  A device node's identity, properties and resources from what the
  namespace walk recorded of an ACPI device (Io.PlatformDevices): for
  the ACPI bus's nodes (Io.AcpiBus) and the I2C devices it places
  (Io.I2cBusNodes).

  Identity (Io.AcpiMatching): the _HID, the _CIDs, the _CLS, the _DSD
  "compatible" strings, _STA's present bit.

  Properties: acpi.path, acpi.hid, acpi.uid, acpi.status, acpi.adr (with
  an _ADR), acpi.class (with a _CLS), acpi.power-resources (_PR0's, for
  runtime power), acpi.wake-gpe (_PRW), then the _DSD device properties
  under their own names (integers, strings, the first string of a list
  of them), as Linux's unified device properties name them
  ("wakeup-source", "compatible"), while there is room; the graph's
  endpoints from its data nodes (Io.FirmwareGraph). Nothing else here
  evaluates AML: the walk did.

  Resources: memory ranges, I/O ports, interrupts, GPIO lines and I2C
  places, with their flags.
}
unit Io.AcpiNodeDescription;

{$mode objfpc}

interface

uses
  Io.DeviceNodes,
  Io.PlatformDevices,
  Io.AcpiMatching;

{ The identity of Device; the client name (I2C) is the caller's. }
procedure MakeAcpiIdentity(Device: PPlatformDevice; out Identity: TAcpiIdentity);
{ Node^.Acpi, its identifiers, properties and resources, from Device. }
procedure DescribeAcpiNode(Node: PDeviceNode; Device: PPlatformDevice);

implementation

uses
  Abi.SystemCalls,
  Runtime.Text,
  Io.TextBuffers,
  Firmware.AmlValues,
  Io.FirmwareGraph,
  Firmware.AcpiConnections,
  Firmware.AcpiResourceList,
  Firmware.AcpiDeviceWalk,
  Firmware.AcpiProperties,
  Runtime.Memory;

const
  DeviceTreeId = 'PRP0001';

procedure AddCompatibles(Device: PPlatformDevice; var Identity: TAcpiIdentity);
var
  Value: TAmlValue;
  Index: LongWord;
  Text: TAcpiCompatible;
  Length: LongWord;
begin
  if not FindDeviceProperty(Device^.Properties, 'compatible', Value) then
    Exit;
  if Value.Kind = AmlString then
  begin
    if DevicePropertyText(Device^.Properties, 'compatible', @Text[0], SizeOf(Text)) then
      AddAcpiCompatible(Identity, @Text[0]);
    Exit;
  end;
  if (Value.Kind <> AmlPackage) or (Value.Package = nil) then
    Exit;
  for Index := 1 to Value.Package^.Count do
    if Value.Package^.Elements[Index - 1].Kind = AmlString then
    begin
      Length := ValueLength(Value.Package^.Elements[Index - 1]);
      if Length > SizeOf(Text) - 1 then
        Length := SizeOf(Text) - 1;
      CopyMemory(@Text[0], ValueData(Value.Package^.Elements[Index - 1]), Length);
      Text[Length] := #0;
      AddAcpiCompatible(Identity, @Text[0]);
    end;
end;

procedure MakeAcpiIdentity(Device: PPlatformDevice; out Identity: TAcpiIdentity);
var
  Index: Integer;
begin
  ClearAcpiIdentity(Identity);
  Identity.Present := (Device^.Status and DeviceStatusPresent) <> 0;
  AddAcpiIdentityId(Identity, @Device^.HardwareId[0]);
  for Index := 0 to Device^.CompatibleIdCount - 1 do
    AddAcpiIdentityId(Identity, @Device^.CompatibleIds[Index][0]);
  if Device^.ClassCode <> AcpiNoClass then
    Identity.ClassCode := Device^.ClassCode;
  if AcpiIdentityHasId(Identity, DeviceTreeId) then
    AddCompatibles(Device, Identity);
end;

procedure DescribeDsdProperties(Node: PDeviceNode; Device: PPlatformDevice);
var
  Index: LongWord;
  Name: array[0..DevicePropertyNameLength - 1] of Char;
  Value: TAmlValue;
  Text: array[0..DevicePropertyTextLength - 1] of Char;
  Length: LongWord;
  First: TAmlValue;
begin
  Index := 0;
  while (Node^.PropertyCount < MaximumNodeProperties) and
     DevicePropertyAt(Device^.Properties, Index, @Name[0], SizeOf(Name), Value) do
  begin
    Inc(Index);
    case Value.Kind of
      AmlInteger:
        SetNodeIntegerProperty(Node, @Name[0], Int64(Value.Integer));
      AmlString:
        begin
          Length := ValueLength(Value);
          if Length > SizeOf(Text) - 1 then
            Length := SizeOf(Text) - 1;
          CopyMemory(@Text[0], ValueData(Value), Length);
          Text[Length] := #0;
          SetNodeTextProperty(Node, @Name[0], @Text[0]);
        end;
      AmlPackage:
        if (Value.Package <> nil) and (Value.Package^.Count > 0) then
        begin
          First := Value.Package^.Elements[0];
          if First.Kind = AmlString then
          begin
            Length := ValueLength(First);
            if Length > SizeOf(Text) - 1 then
              Length := SizeOf(Text) - 1;
            CopyMemory(@Text[0], ValueData(First), Length);
            Text[Length] := #0;
            SetNodeTextProperty(Node, @Name[0], @Text[0]);
          end
          else if First.Kind = AmlInteger then
            SetNodeIntegerProperty(Node, @Name[0], Int64(First.Integer));
        end;
    end;
  end;
end;

procedure DescribeProperties(Node: PDeviceNode; Device: PPlatformDevice);
var
  Index: Integer;
  Text: array[0..DevicePropertyTextLength - 1] of Char;
begin
  SetNodeTextProperty(Node, 'acpi.path', @Device^.Path[0]);
  SetNodeTextProperty(Node, 'acpi.hid', @Device^.HardwareId[0]);
  SetNodeIntegerProperty(Node, 'acpi.uid', Int64(Device^.UniqueId));
  SetNodeIntegerProperty(Node, 'acpi.status', Device^.Status);
  if Device^.HasAddress then
    SetNodeIntegerProperty(Node, 'acpi.adr', Int64(Device^.Address));
  if Device^.ClassCode <> AcpiNoClass then
    SetNodeIntegerProperty(Node, 'acpi.class', Device^.ClassCode);
  if Device^.PowerResourceCount > 0 then
  begin
    Text[0] := #0;
    for Index := 0 to Device^.PowerResourceCount - 1 do
    begin
      if Index > 0 then
        AppendText(@Text[0], SizeOf(Text), ' ');
      AppendText(@Text[0], SizeOf(Text), @Device^.PowerResources[Index][0]);
    end;
    SetNodeTextProperty(Node, 'acpi.power-resources', @Text[0]);
  end;
  if Device^.WakeGpe <> AcpiNoWakeGpe then
    SetNodeIntegerProperty(Node, 'acpi.wake-gpe', Device^.WakeGpe);
  DescribeDsdProperties(Node, Device);
end;

function InterruptFlags(constref Interrupt: TAcpiInterrupt): LongWord;
begin
  Result := 0;
  if Interrupt.LevelTriggered then
    Result := Result or DeviceResourceLevelTriggered;
  if Interrupt.ActiveLow then
    Result := Result or DeviceResourceActiveLow;
  if Interrupt.Shared then
    Result := Result or DeviceResourceShared;
  if Interrupt.IsIsaIrq then
    Result := Result or DeviceResourceIsaIrq;
end;

function GpioFlags(constref Gpio: TAcpiGpioConnection): LongWord;
begin
  Result := 0;
  if Gpio.IsInterrupt then
    Result := Result or DeviceResourceGpioInterrupt;
  if Gpio.LevelTriggered then
    Result := Result or DeviceResourceLevelTriggered;
  { Polarity: 0 active high, 1 active low, 2 both. }
  if Gpio.Polarity = 1 then
    Result := Result or DeviceResourceActiveLow;
  if Gpio.Shared then
    Result := Result or DeviceResourceShared;
  if Gpio.WakeCapable then
    Result := Result or DeviceResourceWakeCapable;
end;

procedure DescribeResources(Node: PDeviceNode; Device: PPlatformDevice);
var
  Index: Integer;
  Resources: ^TAcpiResourceList;
  Flags: LongWord;
begin
  Resources := @Device^.Resources;
  for Index := 0 to Resources^.MemoryCount - 1 do
    if not Resources^.Memory[Index].IsProducer then
      AddNodeResource(Node, DeviceResourceMemory, Index, 0, Resources^.Memory[Index].Start,
        Resources^.Memory[Index].Length);
  for Index := 0 to Resources^.IoCount - 1 do
    if not Resources^.Io[Index].IsProducer then
      AddNodeResource(Node, DeviceResourcePorts, Index, 0, Resources^.Io[Index].Start, Resources^.Io[Index].Length);
  for Index := 0 to Resources^.InterruptCount - 1 do
    AddNodeResource(Node, DeviceResourceInterrupt, Index, InterruptFlags(Resources^.Interrupts[Index]),
      Resources^.Interrupts[Index].Number, 1);
  for Index := 0 to Resources^.GpioCount - 1 do
    if Resources^.Gpios[Index].PinCount > 0 then
      AddNodeResource(Node, DeviceResourceGpio, Index, GpioFlags(Resources^.Gpios[Index]),
        Resources^.Gpios[Index].Pins[0], LongWord(Resources^.Gpios[Index].PinCount));
  for Index := 0 to Resources^.SerialBusCount - 1 do
    if Resources^.SerialBuses[Index].BusType = SerialBusI2c then
    begin
      Flags := 0;
      if Resources^.SerialBuses[Index].TenBitAddressing then
        Flags := DeviceResourceTenBitAddress;
      AddNodeResource(Node, DeviceResourceSerialBus, Index, Flags, Resources^.SerialBuses[Index].Address,
        Resources^.SerialBuses[Index].Speed);
    end;
end;

procedure DescribeAcpiNode(Node: PDeviceNode; Device: PPlatformDevice);
begin
  MakeAcpiIdentity(Device, Node^.Acpi);
  Node^.IdentifierCount := FormatAcpiIdentifiers(Node^.Acpi, @Node^.Identifiers[0][0], DeviceMaximumIdentifiers);
  Node^.BusDevice := Device;
  Node^.FirmwareCompanion := Device^.Node;
  CopyText(@Node^.FirmwarePath[0], @Device^.Path[0], SizeOf(Node^.FirmwarePath));
  Node^.Flags := Node^.Flags or DeviceNodeFlagCompanion;
  DescribeProperties(Node, Device);
  DescribeResources(Node, Device);
  { A graph hangs from the _DSD's data nodes. }
  if Device^.Properties.Kind = AmlPackage then
    DescribeFirmwareGraph(Node);
end;

end.
