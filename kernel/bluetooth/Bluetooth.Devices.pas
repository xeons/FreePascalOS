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
  The devices the stack knows: found by a scan, paired (their bonds,
  given by the Bluetooth service from its store or made by pairing) or
  connected. Each has its address and type (BR/EDR, LE public, LE
  random), name, class of device or appearance, signal, what it is
  (HID, audio) and its keys. An LE device that bonded gave its identity
  key, so the private addresses it uses later resolve to it.

  Under the stack's lock (Bluetooth.Controller).
}
unit Bluetooth.Devices;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Bluetooth.Definitions;

const
  MaximumKnownDevices = BluetoothMaximumDevices;

type
  PKnownDevice = ^TKnownDevice;
  TKnownDevice = record
    InUse: Boolean;
    Address: TBluetoothAddress;
    { BluetoothAddress* (Abi.Bluetooth.inc). }
    AddressType: Byte;
    Name: array[0..BluetoothNameLength - 1] of Char;
    ClassOfDevice: LongWord;
    Appearance: Word;
    Rssi: LongInt;
    { BluetoothDeviceFound, ...IsHid, ...IsAudio, ...IsLowEnergy,
      ...IsBrEdr (the rest are worked out when listed). }
    Flags: LongWord;
    { From the last inquiry result (at InquiryAt; 0 if none), the clock
      offset as the event gave it. }
    PageScanRepetition: Byte;
    ClockOffset: Word;
    InquiryAt: QWord;
    LastSeen: QWord;
    Key: TAbiBluetoothKey;
    NameAsked: Boolean;
    { The HID report descriptor (from SDP or GATT), kept while the
      system runs. }
    HidDescriptor: PByte;
    HidDescriptorLength: LongWord;
  end;

var
  KnownDevices: array[0..MaximumKnownDevices - 1] of TKnownDevice;

function FindKnownDevice(const Address: TBluetoothAddress; AddressType: Byte): PKnownDevice;
{ The device, made if new (the least recently seen device that is not
  paired gives way when the table is full); nil if every one is
  paired. }
function FindOrAddKnownDevice(const Address: TBluetoothAddress; AddressType: Byte): PKnownDevice;
{ An LE device by an address that may be a resolvable private one. }
function ResolveLeDevice(const Address: TBluetoothAddress; AddressType: Byte): PKnownDevice;
function IsPaired(Device: PKnownDevice): Boolean;
procedure SetDeviceName(Device: PKnownDevice; Name: PByte; Length: LongWord);
{ Takes a stored bond (from the service). }
function LoadDeviceKey(const Key: TAbiBluetoothKey): Boolean;
{ Forgets a device's bond (and the device, unless a scan just saw it). }
procedure ForgetDevice(Device: PKnownDevice);
{ What the device is, from its class of device (major class peripheral
  or audio/video). }
procedure ClassifyByClassOfDevice(Device: PKnownDevice);
{ The key record as the service stores it, filled with the device's
  identity. }
procedure PrepareDeviceKey(Device: PKnownDevice);
{ A scan starts: nothing counts as found any more. }
procedure ClearFoundDevices;
{ HCI LE address types (0 public, 1 random) and ours. }
function AbiLeAddressType(HciType: Byte): Byte;
function HciLeAddressType(AbiType: Byte): Byte;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  Bluetooth.SmpCrypto;

function FindKnownDevice(const Address: TBluetoothAddress; AddressType: Byte): PKnownDevice;
var
  Index: Integer;
begin
  for Index := 0 to MaximumKnownDevices - 1 do
    if KnownDevices[Index].InUse and (KnownDevices[Index].AddressType = AddressType) and
       SameBluetoothAddress(KnownDevices[Index].Address, Address) then
      Exit(@KnownDevices[Index]);
  Result := nil;
end;

function IsPaired(Device: PKnownDevice): Boolean;
begin
  Result := (Device <> nil) and ((Device^.Key.Kinds and (BluetoothKeyLink or BluetoothKeyLongTerm)) <> 0);
end;

procedure ClearDevice(Device: PKnownDevice);
begin
  if Device^.HidDescriptor <> nil then
    FreeKernelMemory(Device^.HidDescriptor);
  ZeroMemory(@Device^, SizeOf(TKnownDevice));
end;

function FindOrAddKnownDevice(const Address: TBluetoothAddress; AddressType: Byte): PKnownDevice;
var
  Index: Integer;
  Oldest: PKnownDevice;
begin
  Result := FindKnownDevice(Address, AddressType);
  if Result <> nil then
    Exit;
  Oldest := nil;
  for Index := 0 to MaximumKnownDevices - 1 do
  begin
    if not KnownDevices[Index].InUse then
    begin
      Oldest := @KnownDevices[Index];
      Break;
    end;
    if not IsPaired(@KnownDevices[Index]) and ((Oldest = nil) or (KnownDevices[Index].LastSeen < Oldest^.LastSeen)) then
      Oldest := @KnownDevices[Index];
  end;
  if Oldest = nil then
    Exit;
  ClearDevice(Oldest);
  Oldest^.InUse := True;
  Oldest^.Address := Address;
  Oldest^.AddressType := AddressType;
  Oldest^.LastSeen := UptimeMilliseconds;
  if AddressType = BluetoothAddressBrEdr then
    Oldest^.Flags := BluetoothDeviceIsBrEdr
  else
    Oldest^.Flags := BluetoothDeviceIsLowEnergy;
  Result := Oldest;
end;

function ResolveLeDevice(const Address: TBluetoothAddress; AddressType: Byte): PKnownDevice;
var
  Index: Integer;
  IdentityKey: TSmpBlock;
begin
  Result := FindKnownDevice(Address, AddressType);
  if (Result <> nil) or (AddressType <> BluetoothAddressLeRandom) then
    Exit;
  for Index := 0 to MaximumKnownDevices - 1 do
    if KnownDevices[Index].InUse and ((KnownDevices[Index].Key.Kinds and BluetoothKeyIdentity) <> 0) then
    begin
      Move(KnownDevices[Index].Key.IdentityKey[0], IdentityKey[0], 16);
      if ResolvesPrivateAddress(IdentityKey, @Address[0]) then
        Exit(@KnownDevices[Index]);
    end;
end;

procedure SetDeviceName(Device: PKnownDevice; Name: PByte; Length: LongWord);
var
  Index: LongWord;
begin
  if Length >= BluetoothNameLength then
    Length := BluetoothNameLength - 1;
  Index := 0;
  while (Index < Length) and (Name[Index] <> 0) do
  begin
    Device^.Name[Index] := Char(Name[Index]);
    Inc(Index);
  end;
  if Index = 0 then
    Exit;
  Device^.Name[Index] := #0;
  Move(Device^.Name[0], Device^.Key.Name[0], BluetoothNameLength);
end;

procedure ClassifyByClassOfDevice(Device: PKnownDevice);
var
  Major: LongWord;
begin
  Major := (Device^.ClassOfDevice shr 8) and $1F;
  if Major = $05 then
    Device^.Flags := Device^.Flags or BluetoothDeviceIsHid
  else if Major = $04 then
    Device^.Flags := Device^.Flags or BluetoothDeviceIsAudio;
  { The audio service class bit (21). }
  if (Device^.ClassOfDevice and (LongWord(1) shl 21)) <> 0 then
    Device^.Flags := Device^.Flags or BluetoothDeviceIsAudio;
end;

function LoadDeviceKey(const Key: TAbiBluetoothKey): Boolean;
var
  Address: TBluetoothAddress;
  Device: PKnownDevice;
begin
  Move(Key.Address[0], Address[0], 6);
  Device := FindOrAddKnownDevice(Address, Key.AddressType);
  Result := Device <> nil;
  if not Result then
    Exit;
  Device^.Key := Key;
  Device^.ClassOfDevice := Key.ClassOfDevice;
  Device^.Appearance := Key.Appearance;
  if Key.Name[0] <> #0 then
    Move(Key.Name[0], Device^.Name[0], BluetoothNameLength);
  Device^.Name[BluetoothNameLength - 1] := #0;
  ClassifyByClassOfDevice(Device);
  { The appearance's category (bits 6-15): 0Fh is HID. }
  if (Key.Appearance shr 6) = $0F then
    Device^.Flags := Device^.Flags or BluetoothDeviceIsHid;
end;

procedure ForgetDevice(Device: PKnownDevice);
begin
  ZeroMemory(@Device^.Key, SizeOf(Device^.Key));
  if (Device^.Flags and BluetoothDeviceFound) = 0 then
    ClearDevice(Device);
end;

procedure PrepareDeviceKey(Device: PKnownDevice);
begin
  Move(Device^.Address[0], Device^.Key.Address[0], 6);
  Device^.Key.AddressType := Device^.AddressType;
  Device^.Key.ClassOfDevice := Device^.ClassOfDevice;
  Device^.Key.Appearance := Device^.Appearance;
  Move(Device^.Name[0], Device^.Key.Name[0], BluetoothNameLength);
end;

procedure ClearFoundDevices;
var
  Index: Integer;
begin
  for Index := 0 to MaximumKnownDevices - 1 do
    KnownDevices[Index].Flags := KnownDevices[Index].Flags and not BluetoothDeviceFound;
end;

function AbiLeAddressType(HciType: Byte): Byte;
begin
  if (HciType and 1) <> 0 then
    Result := BluetoothAddressLeRandom
  else
    Result := BluetoothAddressLePublic;
end;

function HciLeAddressType(AbiType: Byte): Byte;
begin
  if AbiType = BluetoothAddressLeRandom then
    Result := 1
  else
    Result := 0;
end;

end.
