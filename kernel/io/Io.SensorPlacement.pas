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
  A HID sensor hub's accelerometer: its mount matrix and its place for
  the sensors class (Io.Sensors), chosen as Io.SensorMountMatrix
  says: the hwdb entry for the machine (its SMBIOS system vendor,
  product name, board name and SKU), else what the hub's firmware said
  (THidFunction's FirmwareMountMatrix), else the identity. The place is
  the hwdb's (ACCEL_LOCATION=base), else none: IIO's label stays unset
  and its readers take the display, as on Linux.

  Both builds of hid-sensor-hub use it: the kernel's for the sensor it
  registers, the relay's for the one a user-mode driver publishes.
}
unit Io.SensorPlacement;

{$mode objfpc}

interface

uses
  Io.HidFunctions,
  Io.Sensors;

{ Sets Sensor's mount matrix, its source and its label (when known) for
  the sensor of HID usage Usage on the hub Fn (nil: no firmware data). }
procedure PlaceHidAccelerometer(Sensor: PSensor; Fn: PHidFunction; Usage: Word);

implementation

uses
  Abi.SystemCalls,
  Firmware.SmbiosStrings,
  Firmware.ReportTables,
  Io.SensorMountMatrix;

const
  SmbiosSkuField = $19;
  SmbiosBoardProductField = 5;

procedure PlaceHidAccelerometer(Sensor: PSensor; Fn: PHidFunction; Usage: Word);
var
  Header: TAbiSmbiosTables;
  Table: PByte;
  Vendor: array[0..63] of Char;
  Product: array[0..63] of Char;
  Board: array[0..63] of Char;
  Sku: array[0..63] of Char;
  Entry: PSensorHwdbEntry;
begin
  if Sensor = nil then
    Exit;
  Entry := nil;
  Vendor[0] := #0;
  Product[0] := #0;
  Board[0] := #0;
  Sku[0] := #0;
  Table := ReportedSmbiosTable(Header);
  if Table <> nil then
  begin
    FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosManufacturerField, @Vendor[0],
      SizeOf(Vendor));
    FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosProductNameField, @Product[0],
      SizeOf(Product));
    FindSmbiosString(Table, Header.TableLength, SmbiosTypeBoard, SmbiosBoardProductField, @Board[0],
      SizeOf(Board));
    FindSmbiosString(Table, Header.TableLength, SmbiosTypeSystem, SmbiosSkuField, @Sku[0], SizeOf(Sku));
    Entry := FindSensorHwdbEntry(Usage, @Vendor[0], @Product[0], @Board[0], @Sku[0]);
  end;
  if (Entry <> nil) and (Entry^.Matrix[0] <> #0) then
    SetSensorMountMatrix(Sensor, Entry^.Matrix, 'hwdb')
  else if (Fn <> nil) and (Fn^.FirmwareMountMatrix[0] <> #0) and
          MountMatrixTextIsValid(@Fn^.FirmwareMountMatrix[0]) then
    SetSensorMountMatrix(Sensor, @Fn^.FirmwareMountMatrix[0], @Fn^.FirmwareMountMatrixSource[0])
  else
    SetSensorMountMatrix(Sensor, IdentityMountMatrixText, 'default');
  if (Entry <> nil) and Entry^.Base then
    SetSensorLabel(Sensor, 'accel-base');
end;

end.
