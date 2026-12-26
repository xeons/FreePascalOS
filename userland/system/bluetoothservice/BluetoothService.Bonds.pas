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
  The bonds the Bluetooth service keeps (/etc/bluetooth/devices, root
  only, the folder rwx------): every TAbiBluetoothKey the kernel gave
  (BluetoothEventKeyCreated), one line each ("bond" and the record in
  hexadecimal), and whether Bluetooth was left on ("power on/off").
  They go back to the kernel (ControlBluetoothLoadKey) each time a
  controller comes up. A classic HID device's report descriptor (its
  SDP record's, as bluetoothd keeps it in the device's cache) is kept
  beside its bond ("hid", the TAbiBluetoothHidDescriptor's header
  fields and the descriptor in hexadecimal) and given after the bonds
  (ControlBluetoothLoadHidDescriptor), so the kernel's HID host takes
  the keyboard at boot without asking.
}
unit BluetoothService.Bonds;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

type
  THidRecord = record
    Address: TAbiBluetoothAddress;
    AddressType: Byte;
    Vendor, Product, Version, Country: Word;
    Descriptor: TBytes;
  end;

var
  Bonds: array of TAbiBluetoothKey;
  HidRecords: array of THidRecord;
  PowerWanted: Boolean = True;

procedure LoadBonds;
procedure SaveBonds;
{ Adds the key, or merges it into the device's bond (a link key and an
  LE long term key of the same device stay together). }
procedure StoreBond(const Key: TAbiBluetoothKey);
function ForgetBond(const Address: TAbiBluetoothAddress): Boolean;
function FindBond(const Address: TAbiBluetoothAddress): Integer;
function FindHidRecord(const Address: TAbiBluetoothAddress): Integer;
{ Keeps (or replaces) a device's report descriptor; saved with the bonds. }
procedure StoreHidRecord(const HidRecord: THidRecord);

implementation

uses
  Classes,
  Sys.Files,
  Sys.BluetoothService;

const
  BondsFolder = '/etc/bluetooth';
  BondsPath = '/etc/bluetooth/devices';

function RecordToHex(const Key: TAbiBluetoothKey): string;
var
  Bytes: PByte;
  Index: Integer;
begin
  Bytes := PByte(@Key);
  Result := '';
  for Index := 0 to SizeOf(Key) - 1 do
    Result := Result + LowerCase(IntToHex(Bytes[Index], 2));
end;

function HexToRecord(const Hex: string; out Key: TAbiBluetoothKey): Boolean;
var
  Bytes: PByte;
  Index, Value: Integer;
begin
  FillChar(Key, SizeOf(Key), 0);
  Result := Length(Hex) = 2 * SizeOf(Key);
  if not Result then
    Exit;
  Bytes := PByte(@Key);
  for Index := 0 to SizeOf(Key) - 1 do
  begin
    if not TryStrToInt('$' + Copy(Hex, 2 * Index + 1, 2), Value) then
      Exit(False);
    Bytes[Index] := Value;
  end;
end;

function HexToBytes(const Hex: string; out Bytes: TBytes): Boolean;
var
  Index, Value: Integer;
begin
  Bytes := nil;
  Result := (Length(Hex) mod 2 = 0) and (Length(Hex) > 0);
  if not Result then
    Exit;
  SetLength(Bytes, Length(Hex) div 2);
  for Index := 0 to High(Bytes) do
  begin
    if not TryStrToInt('$' + Copy(Hex, 2 * Index + 1, 2), Value) then
      Exit(False);
    Bytes[Index] := Value;
  end;
end;

{ "hid <address bytes as hex> <type> <vendor> <product> <version>
  <country> <descriptor hex>". }
procedure TakeHidLine(const Text: string);
var
  Parts: TStringArray;
  HidRecord: THidRecord;
  AddressBytes: TBytes;
  Values: array[0..4] of Integer;
  Index: Integer;
begin
  Parts := Text.Split([' ']);
  if Length(Parts) <> 7 then
    Exit;
  if not HexToBytes(Parts[0], AddressBytes) or (Length(AddressBytes) <> SizeOf(TAbiBluetoothAddress)) then
    Exit;
  for Index := 0 to 4 do
    if not TryStrToInt('$' + Parts[1 + Index], Values[Index]) then
      Exit;
  if not HexToBytes(Parts[6], HidRecord.Descriptor) or (Length(HidRecord.Descriptor) > 4096) then
    Exit;
  Move(AddressBytes[0], HidRecord.Address, SizeOf(HidRecord.Address));
  HidRecord.AddressType := Values[0];
  HidRecord.Vendor := Values[1];
  HidRecord.Product := Values[2];
  HidRecord.Version := Values[3];
  HidRecord.Country := Values[4];
  SetLength(HidRecords, Length(HidRecords) + 1);
  HidRecords[High(HidRecords)] := HidRecord;
end;

function HidLine(const HidRecord: THidRecord): string;
var
  Index: Integer;
begin
  Result := 'hid ';
  for Index := 0 to SizeOf(HidRecord.Address) - 1 do
    Result := Result + IntToHex(HidRecord.Address[Index], 2);
  Result := Result + Format(' %.2x %.4x %.4x %.4x %.2x ', [HidRecord.AddressType, HidRecord.Vendor,
    HidRecord.Product, HidRecord.Version, HidRecord.Country]);
  for Index := 0 to High(HidRecord.Descriptor) do
    Result := Result + IntToHex(HidRecord.Descriptor[Index], 2);
end;

procedure LoadBonds;
var
  Lines: TStringList;
  Line: string;
  Key: TAbiBluetoothKey;
begin
  SetLength(Bonds, 0);
  SetLength(HidRecords, 0);
  if not FileExists(BondsPath) then
    Exit;
  Lines := TStringList.Create;
  try
    try
      Lines.LoadFromFile(BondsPath);
    except
      Exit;
    end;
    for Line in Lines do
      if Line = 'power off' then
        PowerWanted := False
      else if Line = 'power on' then
        PowerWanted := True
      else if (Copy(Line, 1, 5) = 'bond ') and HexToRecord(Trim(Copy(Line, 6, MaxInt)), Key) then
      begin
        SetLength(Bonds, Length(Bonds) + 1);
        Bonds[High(Bonds)] := Key;
      end
      else if Copy(Line, 1, 4) = 'hid ' then
        TakeHidLine(Trim(Copy(Line, 5, MaxInt)));
  finally
    Lines.Free;
  end;
end;

procedure SaveBonds;
var
  Lines: TStringList;
  Key: TAbiBluetoothKey;
  HidRecord: THidRecord;
  Temporary: string;
begin
  CreateDirectory(BondsFolder);
  ChangeMode(BondsFolder, &700);
  Lines := TStringList.Create;
  try
    if PowerWanted then
      Lines.Add('power on')
    else
      Lines.Add('power off');
    for Key in Bonds do
      Lines.Add('bond ' + RecordToHex(Key));
    for HidRecord in HidRecords do
      if FindBond(HidRecord.Address) >= 0 then
        Lines.Add(HidLine(HidRecord));
    Temporary := BondsPath + '.new';
    try
      Lines.SaveToFile(Temporary);
      ChangeMode(PChar(Temporary), &600);
      RenameFile(Temporary, BondsPath);
    except
      on Error: Exception do
        WriteLn('bluetoothservice: could not write ', BondsPath, ': ', Error.Message);
    end;
  finally
    Lines.Free;
  end;
end;

function FindBond(const Address: TAbiBluetoothAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Bonds) do
    if SameAddress(Bonds[Index].Address, Address) then
      Exit(Index);
  Result := -1;
end;

procedure StoreBond(const Key: TAbiBluetoothKey);
var
  Index: Integer;
  Merged: TAbiBluetoothKey;
begin
  Index := FindBond(Key.Address);
  if Index < 0 then
  begin
    SetLength(Bonds, Length(Bonds) + 1);
    Bonds[High(Bonds)] := Key;
  end
  else
  begin
    Merged := Bonds[Index];
    if (Key.Kinds and BluetoothKeyLink) <> 0 then
    begin
      Merged.LinkKey := Key.LinkKey;
      Merged.LinkKeyType := Key.LinkKeyType;
    end;
    if (Key.Kinds and BluetoothKeyLongTerm) <> 0 then
    begin
      Merged.LongTermKey := Key.LongTermKey;
      Merged.Rand := Key.Rand;
      Merged.Ediv := Key.Ediv;
      Merged.KeySize := Key.KeySize;
      Merged.LongTermFlags := Key.LongTermFlags;
    end;
    if (Key.Kinds and BluetoothKeyIdentity) <> 0 then
      Merged.IdentityKey := Key.IdentityKey;
    Merged.Kinds := Merged.Kinds or Key.Kinds;
    Merged.AddressType := Key.AddressType;
    if Key.Name[0] <> #0 then
      Merged.Name := Key.Name;
    if Key.ClassOfDevice <> 0 then
      Merged.ClassOfDevice := Key.ClassOfDevice;
    if Key.Appearance <> 0 then
      Merged.Appearance := Key.Appearance;
    Bonds[Index] := Merged;
  end;
  SaveBonds;
end;

function ForgetBond(const Address: TAbiBluetoothAddress): Boolean;
var
  Index, Position: Integer;
begin
  Index := FindBond(Address);
  Result := Index >= 0;
  if not Result then
    Exit;
  FillChar(Bonds[Index], SizeOf(Bonds[Index]), 0);
  for Position := Index to High(Bonds) - 1 do
    Bonds[Position] := Bonds[Position + 1];
  SetLength(Bonds, Length(Bonds) - 1);
  Index := FindHidRecord(Address);
  if Index >= 0 then
  begin
    for Position := Index to High(HidRecords) - 1 do
      HidRecords[Position] := HidRecords[Position + 1];
    SetLength(HidRecords, Length(HidRecords) - 1);
  end;
  SaveBonds;
end;

function FindHidRecord(const Address: TAbiBluetoothAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(HidRecords) do
    if CompareMem(@HidRecords[Index].Address, @Address, SizeOf(Address)) then
      Exit(Index);
  Result := -1;
end;

procedure StoreHidRecord(const HidRecord: THidRecord);
var
  Index: Integer;
begin
  Index := FindHidRecord(HidRecord.Address);
  if Index < 0 then
  begin
    SetLength(HidRecords, Length(HidRecords) + 1);
    Index := High(HidRecords);
  end;
  HidRecords[Index] := HidRecord;
  HidRecords[Index].Descriptor := Copy(HidRecord.Descriptor);
  SaveBonds;
end;

end.
