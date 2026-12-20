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
  controller comes up.
}
unit BluetoothService.Bonds;

{$mode objfpc}
{$H+}

interface

uses
  Abi.SystemCalls;

var
  Bonds: array of TAbiBluetoothKey;
  PowerWanted: Boolean = True;

procedure LoadBonds;
procedure SaveBonds;
{ Adds the key, or merges it into the device's bond (a link key and an
  LE long term key of the same device stay together). }
procedure StoreBond(const Key: TAbiBluetoothKey);
function ForgetBond(const Address: TAbiBluetoothAddress): Boolean;
function FindBond(const Address: TAbiBluetoothAddress): Integer;

implementation

uses
  SysUtils,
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

procedure LoadBonds;
var
  Lines: TStringList;
  Line: string;
  Key: TAbiBluetoothKey;
begin
  SetLength(Bonds, 0);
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
      end;
  finally
    Lines.Free;
  end;
end;

procedure SaveBonds;
var
  Lines: TStringList;
  Key: TAbiBluetoothKey;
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
  SaveBonds;
end;

end.
