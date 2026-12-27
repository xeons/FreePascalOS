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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}


{
  USB descriptors decoded, for the Device Manager: the device
  descriptor's fields, and a configuration descriptor walked into its
  interfaces (each alternate setting folded into the first: number,
  class, subclass, protocol, endpoints) and described line by line as
  the Details tab shows it (configuration, interface association,
  interface, endpoint, HID and class-specific descriptors).

  The bytes come from the device: every length is checked, and a
  descriptor cut short ends the walk.
}
unit Devices.UsbDescriptors;

{$mode objfpc}{$H+}

interface

uses
  Classes,
  SysUtils;

type
  TUsbDeviceFields = record
    UsbVersion: Word;
    DeviceClass: Byte;
    DeviceSubclass: Byte;
    DeviceProtocol: Byte;
    ControlPacketSize: Byte;
    VendorId: Word;
    ProductId: Word;
    DeviceRelease: Word;
    HasSerialNumber: Boolean;
    ConfigurationCount: Byte;
  end;

  TUsbInterfaceSummary = record
    Number: Byte;
    InterfaceClass: Byte;
    Subclass: Byte;
    Protocol: Byte;
    SettingCount: Integer;
    { "81 interrupt IN 8 bytes" each (the first setting's). }
    Endpoints: array of string;
  end;
  TUsbInterfaceSummaries = array of TUsbInterfaceSummary;

{ False if Descriptor is not 18 bytes of a device descriptor. }
function DecodeDeviceDescriptor(const Descriptor: array of Byte; out Fields: TUsbDeviceFields): Boolean;
{ The interfaces of a configuration descriptor, in their order. }
function ConfigurationInterfaces(const Configuration: TBytes): TUsbInterfaceSummaries;
{ The configuration descriptor as text, a line a descriptor. }
procedure DescribeConfiguration(const Configuration: TBytes; Lines: TStrings);
{ "2.00" of a BCD version. }
function BcdText(Value: Word): string;
function EndpointText(Address, Attributes: Byte; MaximumPacket: Word): string;

implementation

uses
  Devices.Names;

const
  DescriptorDevice = 1;
  DescriptorConfiguration = 2;
  DescriptorInterface = 4;
  DescriptorEndpoint = 5;
  DescriptorInterfaceAssociation = 11;
  DescriptorHid = $21;
  DescriptorClassInterface = $24;
  DescriptorClassEndpoint = $25;
  DescriptorSuperSpeedCompanion = $30;

function BcdText(Value: Word): string;
begin
  Result := Format('%x.%.2x', [Value shr 8, Value and $FF]);
end;

function DecodeDeviceDescriptor(const Descriptor: array of Byte; out Fields: TUsbDeviceFields): Boolean;
begin
  Fields := Default(TUsbDeviceFields);
  Result := (Length(Descriptor) >= 18) and (Descriptor[0] >= 18) and (Descriptor[1] = DescriptorDevice);
  if not Result then
    Exit;
  Fields.UsbVersion := Descriptor[2] or (Word(Descriptor[3]) shl 8);
  Fields.DeviceClass := Descriptor[4];
  Fields.DeviceSubclass := Descriptor[5];
  Fields.DeviceProtocol := Descriptor[6];
  Fields.ControlPacketSize := Descriptor[7];
  Fields.VendorId := Descriptor[8] or (Word(Descriptor[9]) shl 8);
  Fields.ProductId := Descriptor[10] or (Word(Descriptor[11]) shl 8);
  Fields.DeviceRelease := Descriptor[12] or (Word(Descriptor[13]) shl 8);
  Fields.HasSerialNumber := Descriptor[16] <> 0;
  Fields.ConfigurationCount := Descriptor[17];
end;

function TransferTypeName(Attributes: Byte): string;
begin
  case Attributes and 3 of
    0: Result := 'control';
    1: Result := 'isochronous';
    2: Result := 'bulk';
  else
    Result := 'interrupt';
  end;
end;

function EndpointText(Address, Attributes: Byte; MaximumPacket: Word): string;
var
  Direction: string;
begin
  if (Address and $80) <> 0 then
    Direction := 'IN'
  else
    Direction := 'OUT';
  Result := Format('%.2x %s %s %d bytes', [Address, TransferTypeName(Attributes), Direction, MaximumPacket and $7FF]);
end;

{ The descriptor at Offset: its length and type; False if it does not
  fit (or claims less than two bytes). }
function DescriptorAt(const Data: TBytes; Offset: Integer; out Size, Kind: Byte): Boolean;
begin
  Size := 0;
  Kind := 0;
  if Offset + 2 > Length(Data) then
    Exit(False);
  Size := Data[Offset];
  Kind := Data[Offset + 1];
  Result := (Size >= 2) and (Offset + Size <= Length(Data));
end;

function ConfigurationInterfaces(const Configuration: TBytes): TUsbInterfaceSummaries;
var
  Offset: Integer;
  Size, Kind: Byte;
  Current: Integer;
  Index: Integer;
  Found: Integer;
  InFirstSetting: Boolean;
begin
  Result := nil;
  Current := -1;
  InFirstSetting := False;
  Offset := 0;
  while DescriptorAt(Configuration, Offset, Size, Kind) do
  begin
    if (Kind = DescriptorInterface) and (Size >= 9) then
    begin
      Found := -1;
      for Index := 0 to High(Result) do
        if Result[Index].Number = Configuration[Offset + 2] then
          Found := Index;
      if Found >= 0 then
      begin
        Inc(Result[Found].SettingCount);
        Current := Found;
        InFirstSetting := False;
      end
      else
      begin
        SetLength(Result, Length(Result) + 1);
        Current := High(Result);
        Result[Current].Number := Configuration[Offset + 2];
        Result[Current].InterfaceClass := Configuration[Offset + 5];
        Result[Current].Subclass := Configuration[Offset + 6];
        Result[Current].Protocol := Configuration[Offset + 7];
        Result[Current].SettingCount := 1;
        InFirstSetting := True;
      end;
    end
    else if (Kind = DescriptorEndpoint) and (Size >= 7) and (Current >= 0) and InFirstSetting then
    begin
      SetLength(Result[Current].Endpoints, Length(Result[Current].Endpoints) + 1);
      Result[Current].Endpoints[High(Result[Current].Endpoints)] := EndpointText(Configuration[Offset + 2],
        Configuration[Offset + 3], Configuration[Offset + 4] or (Word(Configuration[Offset + 5]) shl 8));
    end;
    Inc(Offset, Size);
  end;
end;

procedure DescribeConfiguration(const Configuration: TBytes; Lines: TStrings);
var
  Offset: Integer;
  Size, Kind: Byte;
  Attributes: Byte;
  Power: string;
begin
  Offset := 0;
  while DescriptorAt(Configuration, Offset, Size, Kind) do
  begin
    case Kind of
      DescriptorConfiguration:
        if Size >= 9 then
        begin
          Attributes := Configuration[Offset + 7];
          Power := '';
          if (Attributes and $40) <> 0 then
            Power := ', self powered';
          if (Attributes and $20) <> 0 then
            Power := Power + ', remote wakeup';
          Lines.Add(Format('Configuration %d: %d interfaces, %d bytes, at most %d mA%s', [Configuration[Offset + 5],
            Configuration[Offset + 4], Configuration[Offset + 2] or (Word(Configuration[Offset + 3]) shl 8),
            Configuration[Offset + 8] * 2, Power]));
        end;
      DescriptorInterfaceAssociation:
        if Size >= 8 then
          Lines.Add(Format('  Function: interfaces %d to %d, class %.2x/%.2x/%.2x (%s)', [Configuration[Offset + 2],
            Configuration[Offset + 2] + Configuration[Offset + 3] - 1, Configuration[Offset + 4],
            Configuration[Offset + 5], Configuration[Offset + 6], UsbClassName(Configuration[Offset + 4],
            Configuration[Offset + 5], Configuration[Offset + 6])]));
      DescriptorInterface:
        if Size >= 9 then
          Lines.Add(Format('  Interface %d setting %d: class %.2x/%.2x/%.2x (%s), %d endpoints',
            [Configuration[Offset + 2], Configuration[Offset + 3], Configuration[Offset + 5],
            Configuration[Offset + 6], Configuration[Offset + 7], UsbClassName(Configuration[Offset + 5],
            Configuration[Offset + 6], Configuration[Offset + 7]), Configuration[Offset + 4]]));
      DescriptorEndpoint:
        if Size >= 7 then
          Lines.Add(Format('    Endpoint %s, interval %d', [EndpointText(Configuration[Offset + 2],
            Configuration[Offset + 3], Configuration[Offset + 4] or (Word(Configuration[Offset + 5]) shl 8)),
            Configuration[Offset + 6]]));
      DescriptorHid:
        if Size >= 9 then
          Lines.Add(Format('    HID %s, country %d, report descriptor %d bytes',
            [BcdText(Configuration[Offset + 2] or (Word(Configuration[Offset + 3]) shl 8)), Configuration[Offset + 4],
            Configuration[Offset + 7] or (Word(Configuration[Offset + 8]) shl 8)]));
      DescriptorClassInterface, DescriptorClassEndpoint:
        Lines.Add(Format('    Class-specific descriptor %.2xh, %d bytes', [Kind, Size]));
      DescriptorSuperSpeedCompanion:
        if Size >= 6 then
          Lines.Add(Format('    SuperSpeed companion: bursts of %d', [Configuration[Offset + 2] + 1]));
    else
      Lines.Add(Format('  Descriptor %.2xh, %d bytes', [Kind, Size]));
    end;
    Inc(Offset, Size);
  end;
  if Offset < Length(Configuration) then
    Lines.Add(Format('  (%d bytes at the end that are not a whole descriptor)', [Length(Configuration) - Offset]));
end;

end.
