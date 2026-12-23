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
  USB match rules (docs/architecture/device-nodes.md, "USB").

  A USB entry of a match table is Linux's usb_device_id: each field it
  names must be equal (MatchAny leaves one out), and Linux's
  usb_match_one_id decides as here:

  - the device's fields: vendor, product, the release (bcdDevice) in
    an inclusive range, the device's class, subclass and protocol;
  - the interface's: class, subclass, protocol and number, tested
    only on an interface's node. An entry that names an interface field
    never matches a device whose own class is vendor specific (FFh)
    unless it names the vendor as well: such a device's interface
    classes mean what its vendor says.

  A driver's candidate rule is the first entry of its table that
  applies, in table order (usb_match_id), whatever its rank: tables put
  their special cases (a product with quirks) before their general
  entries, as Linux's do. Its rank is the framework's: vendor and
  product name a device (DeviceRankVendorDevice), anything else a kind
  of device (DeviceRankClass), unless the entry gives one
  (DeviceRankGenericFallback for the generic device driver).

  A device's identifiers are Linux's modalias cut to what rules name,
  most specific first: "usb:v8087p0026d0002", "usb:v8087p0026",
  then an interface's "usb:icE0isc01ip01", "usb:icE0isc01", "usb:icE0",
  then the device class's "usb:dcE0dsc01dp01", "usb:dcE0". Rules print
  the same way ("usb:v045EicFFisc5Dip01": one vendor's Xbox 360
  controller interfaces).

  Plain Pascal: make device-nodes-test runs it on the build machine.
}
unit Io.UsbMatching;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.DeviceMatching;

const
  UsbClassVendorSpecific = $FF;

type
  { What a USB device or one of its interfaces is: the device
    descriptor's fields, and on an interface's node the interface
    descriptor's (its setting 0). }
  TUsbIdentity = record
    VendorId: Word;
    ProductId: Word;
    BcdDevice: Word;
    DeviceClass: Byte;
    DeviceSubclass: Byte;
    DeviceProtocol: Byte;
    IsInterface: Boolean;
    InterfaceClass: Byte;
    InterfaceSubclass: Byte;
    InterfaceProtocol: Byte;
    InterfaceNumber: Byte;
  end;

{ USB_DEVICE: a vendor and product. }
function UsbDeviceMatch(VendorId, ProductId: Word; Data: Pointer): TDeviceMatch;
{ USB_DEVICE_VER: a vendor and product of releases First to Last. }
function UsbDeviceVersionMatch(VendorId, ProductId, FirstBcd, LastBcd: Word; Data: Pointer): TDeviceMatch;
{ USB_DEVICE_INFO: the device's class triple (MatchAny for a field
  left out). }
function UsbDeviceClassMatch(DeviceClass, Subclass, Protocol: LongWord; Data: Pointer): TDeviceMatch;
{ USB_INTERFACE_INFO: an interface's class triple. }
function UsbInterfaceClassMatch(InterfaceClass, Subclass, Protocol: LongWord; Data: Pointer): TDeviceMatch;
{ USB_VENDOR_AND_INTERFACE_INFO: a vendor's interfaces of a class. }
function UsbVendorInterfaceMatch(VendorId: Word; InterfaceClass, Subclass, Protocol: LongWord;
  Data: Pointer): TDeviceMatch;
{ USB_DEVICE_AND_INTERFACE_INFO: a product's interfaces of a class. }
function UsbDeviceInterfaceMatch(VendorId, ProductId: Word; InterfaceClass, Subclass, Protocol: LongWord;
  Data: Pointer): TDeviceMatch;
{ USB_DEVICE_INTERFACE_NUMBER: a product's interface Number. }
function UsbDeviceInterfaceNumberMatch(VendorId, ProductId: Word; Number: Byte; Data: Pointer): TDeviceMatch;

{ usb_match_one_id (a device's node: usb_match_device alone). }
function UsbMatchApplies(constref Match: TDeviceMatch; constref Identity: TUsbIdentity): Boolean;
{ The first entry of Table that applies (usb_match_id), nil if none. }
function FirstUsbMatch(Table: PDeviceMatch; constref Identity: TUsbIdentity): PDeviceMatch;

procedure FormatUsbMatchRule(constref Match: TDeviceMatch; out Text: TMatchText);
{ The identifiers of Identity, most specific first; returns how many
  (at most Capacity). }
function FormatUsbIdentifiers(constref Identity: TUsbIdentity; Identifiers: PChar; Capacity: Integer): Integer;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Io.TextBuffers;

function UsbBlankMatch(Data: Pointer): TDeviceMatch;
begin
  Result := BlankDeviceMatch;
  Result.Bus := DeviceBusUsb;
  Result.Data := Data;
end;

function UsbDeviceMatch(VendorId, ProductId: Word; Data: Pointer): TDeviceMatch;
begin
  Result := UsbBlankMatch(Data);
  Result.VendorId := VendorId;
  Result.DeviceId := ProductId;
end;

function UsbDeviceVersionMatch(VendorId, ProductId, FirstBcd, LastBcd: Word; Data: Pointer): TDeviceMatch;
begin
  Result := UsbDeviceMatch(VendorId, ProductId, Data);
  Result.BcdDeviceLow := FirstBcd;
  Result.BcdDeviceHigh := LastBcd;
end;

function UsbDeviceClassMatch(DeviceClass, Subclass, Protocol: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := UsbBlankMatch(Data);
  Result.DeviceClass := DeviceClass;
  Result.DeviceSubclass := Subclass;
  Result.DeviceProtocol := Protocol;
end;

function UsbInterfaceClassMatch(InterfaceClass, Subclass, Protocol: LongWord; Data: Pointer): TDeviceMatch;
begin
  Result := UsbBlankMatch(Data);
  Result.InterfaceClass := InterfaceClass;
  Result.InterfaceSubclass := Subclass;
  Result.InterfaceProtocol := Protocol;
end;

function UsbVendorInterfaceMatch(VendorId: Word; InterfaceClass, Subclass, Protocol: LongWord;
  Data: Pointer): TDeviceMatch;
begin
  Result := UsbInterfaceClassMatch(InterfaceClass, Subclass, Protocol, Data);
  Result.VendorId := VendorId;
end;

function UsbDeviceInterfaceMatch(VendorId, ProductId: Word; InterfaceClass, Subclass, Protocol: LongWord;
  Data: Pointer): TDeviceMatch;
begin
  Result := UsbVendorInterfaceMatch(VendorId, InterfaceClass, Subclass, Protocol, Data);
  Result.DeviceId := ProductId;
end;

function UsbDeviceInterfaceNumberMatch(VendorId, ProductId: Word; Number: Byte; Data: Pointer): TDeviceMatch;
begin
  Result := UsbDeviceMatch(VendorId, ProductId, Data);
  Result.InterfaceNumber := Number;
end;

function Wants(Field: LongWord): Boolean;
begin
  Result := Field <> MatchAny;
end;

function FieldDiffers(Field: LongWord; Actual: Word): Boolean;
begin
  Result := Wants(Field) and (Field <> Actual);
end;

function NamesInterfaceField(constref Match: TDeviceMatch): Boolean;
begin
  Result := Wants(Match.InterfaceClass) or Wants(Match.InterfaceSubclass) or Wants(Match.InterfaceProtocol) or
    Wants(Match.InterfaceNumber);
end;

{ usb_match_device. }
function DeviceFieldsApply(constref Match: TDeviceMatch; constref Identity: TUsbIdentity): Boolean;
begin
  Result := not FieldDiffers(Match.VendorId, Identity.VendorId) and
    not FieldDiffers(Match.DeviceId, Identity.ProductId) and
    not (Wants(Match.BcdDeviceLow) and (Match.BcdDeviceLow > Identity.BcdDevice)) and
    not (Wants(Match.BcdDeviceHigh) and (Match.BcdDeviceHigh < Identity.BcdDevice)) and
    not FieldDiffers(Match.DeviceClass, Identity.DeviceClass) and
    not FieldDiffers(Match.DeviceSubclass, Identity.DeviceSubclass) and
    not FieldDiffers(Match.DeviceProtocol, Identity.DeviceProtocol);
end;

{ usb_match_one_id_intf. }
function InterfaceFieldsApply(constref Match: TDeviceMatch; constref Identity: TUsbIdentity): Boolean;
begin
  if (Identity.DeviceClass = UsbClassVendorSpecific) and not Wants(Match.VendorId) and
     NamesInterfaceField(Match) then
    Exit(False);
  Result := not FieldDiffers(Match.InterfaceClass, Identity.InterfaceClass) and
    not FieldDiffers(Match.InterfaceSubclass, Identity.InterfaceSubclass) and
    not FieldDiffers(Match.InterfaceProtocol, Identity.InterfaceProtocol) and
    not FieldDiffers(Match.InterfaceNumber, Identity.InterfaceNumber);
end;

function UsbMatchApplies(constref Match: TDeviceMatch; constref Identity: TUsbIdentity): Boolean;
begin
  Result := False;
  if Match.Bus <> DeviceBusUsb then
    Exit;
  if not DeviceFieldsApply(Match, Identity) then
    Exit;
  { A device's node is matched by device fields alone: an entry naming
    an interface is for its interfaces' nodes. }
  if not Identity.IsInterface then
    Exit(not NamesInterfaceField(Match));
  Result := InterfaceFieldsApply(Match, Identity);
end;

function FirstUsbMatch(Table: PDeviceMatch; constref Identity: TUsbIdentity): PDeviceMatch;
var
  Entry: PDeviceMatch;
begin
  Result := nil;
  if Table = nil then
    Exit;
  Entry := Table;
  while Entry^.Bus <> 0 do
  begin
    if UsbMatchApplies(Entry^, Identity) then
      Exit(Entry);
    Inc(Entry);
  end;
end;

procedure AppendField(var Text: TMatchText; Prefix: PChar; Value: LongWord; Digits: LongWord);
begin
  if not Wants(Value) then
    Exit;
  AppendText(@Text[0], SizeOf(Text), Prefix);
  AppendHexText(@Text[0], SizeOf(Text), Value, Digits);
end;

procedure FormatUsbMatchRule(constref Match: TDeviceMatch; out Text: TMatchText);
begin
  Text[0] := #0;
  if Match.Bus <> DeviceBusUsb then
    Exit;
  AppendText(@Text[0], SizeOf(Text), 'usb:');
  AppendField(Text, 'v', Match.VendorId, 4);
  AppendField(Text, 'p', Match.DeviceId, 4);
  if Wants(Match.BcdDeviceLow) or Wants(Match.BcdDeviceHigh) then
  begin
    AppendText(@Text[0], SizeOf(Text), 'd');
    if Wants(Match.BcdDeviceLow) then
      AppendHexText(@Text[0], SizeOf(Text), Match.BcdDeviceLow, 4);
    if Match.BcdDeviceHigh <> Match.BcdDeviceLow then
    begin
      AppendText(@Text[0], SizeOf(Text), '-');
      if Wants(Match.BcdDeviceHigh) then
        AppendHexText(@Text[0], SizeOf(Text), Match.BcdDeviceHigh, 4);
    end;
  end;
  AppendField(Text, 'dc', Match.DeviceClass, 2);
  AppendField(Text, 'dsc', Match.DeviceSubclass, 2);
  AppendField(Text, 'dp', Match.DeviceProtocol, 2);
  AppendField(Text, 'ic', Match.InterfaceClass, 2);
  AppendField(Text, 'isc', Match.InterfaceSubclass, 2);
  AppendField(Text, 'ip', Match.InterfaceProtocol, 2);
  AppendField(Text, 'in', Match.InterfaceNumber, 2);
end;

procedure AddIdentifier(Identifiers: PChar; Capacity: Integer; var Count: Integer; constref Match: TDeviceMatch);
var
  Text: TMatchText;
begin
  if Count >= Capacity then
    Exit;
  FormatUsbMatchRule(Match, Text);
  CopyMemory(Identifiers + Count * MatchTextLength, @Text[0], MatchTextLength);
  Inc(Count);
end;

function FormatUsbIdentifiers(constref Identity: TUsbIdentity; Identifiers: PChar; Capacity: Integer): Integer;
begin
  Result := 0;
  AddIdentifier(Identifiers, Capacity, Result,
    UsbDeviceVersionMatch(Identity.VendorId, Identity.ProductId, Identity.BcdDevice, Identity.BcdDevice, nil));
  AddIdentifier(Identifiers, Capacity, Result, UsbDeviceMatch(Identity.VendorId, Identity.ProductId, nil));
  if Identity.IsInterface then
  begin
    AddIdentifier(Identifiers, Capacity, Result, UsbInterfaceClassMatch(Identity.InterfaceClass,
      Identity.InterfaceSubclass, Identity.InterfaceProtocol, nil));
    AddIdentifier(Identifiers, Capacity, Result, UsbInterfaceClassMatch(Identity.InterfaceClass,
      Identity.InterfaceSubclass, MatchAny, nil));
    AddIdentifier(Identifiers, Capacity, Result, UsbInterfaceClassMatch(Identity.InterfaceClass, MatchAny,
      MatchAny, nil));
  end;
  AddIdentifier(Identifiers, Capacity, Result, UsbDeviceClassMatch(Identity.DeviceClass, Identity.DeviceSubclass,
    Identity.DeviceProtocol, nil));
  AddIdentifier(Identifiers, Capacity, Result, UsbDeviceClassMatch(Identity.DeviceClass, MatchAny, MatchAny, nil));
end;

end.
