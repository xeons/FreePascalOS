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
  An accelerometer's mount matrix and place (in the base or the
  display), from where Linux and its userland find them:
  - the firmware: the "mount-matrix" device property (nine strings,
    iio_read_mount_matrix) or the ROTM method (three strings of three
    numbers, -1, 0 or 1, spaces or commas between: Microsoft's format,
    iio_read_acpi_mount_matrix), read by the transport from the
    device's ACPI node and given here as text;
  - systemd's 60-sensor.hwdb, whose ACCEL_MOUNT_MATRIX and
    ACCEL_LOCATION udev gives iio-sensor-proxy, over the firmware's
    (with no udev here, the kernel keeps the entries that can match a
    HID sensor hub's accelerometer, platform:HID-SENSOR-200073, and
    matches them against the SMBIOS strings as dmi-id's modalias has
    them: spaces and colons left out);
  - the identity otherwise, as IIO shows it.
  Linux's hid-sensor-accel-3d itself registers no mount matrix: with no
  hwdb entry its userland takes the identity and the display.

  The text is IIO's ("1, 0, 0; 0, 1, 0; 0, 0, 1"). Plain Pascal (host
  tested by tools/LaptopPlatformTest).
}
unit Io.SensorMountMatrix;

{$mode objfpc}

interface

const
  IdentityMountMatrixText = '1, 0, 0; 0, 1, 0; 0, 0, 1';
  MountMatrixTextLength = 48;

type
  TSensorHwdbField = (HwdbProductName, HwdbBoardName, HwdbSku);

  PSensorHwdbEntry = ^TSensorHwdbEntry;
  TSensorHwdbEntry = record
    { The sensor's HID usage (73h: HID-SENSOR-200073). }
    Usage: Word;
    { The system vendor (svn) and one more field, as dmi-id writes them. }
    Vendor: PChar;
    Field: TSensorHwdbField;
    Value: PChar;
    { ACCEL_MOUNT_MATRIX ('' none) and ACCEL_LOCATION=base. }
    Matrix: PChar;
    Base: Boolean;
  end;

{ The hwdb entry for the machine (its SMBIOS strings as they are), nil
  if none. }
function FindSensorHwdbEntry(Usage: Word; Vendor, Product, Board, Sku: PChar): PSensorHwdbEntry;
{ ROTM's three rows into IIO's text; False if one is not three numbers
  of -1, 0 or 1 (Linux refuses those too). }
function MountMatrixFromRows(Row0, Row1, Row2: PChar; Text: PChar; Capacity: LongWord): Boolean;
{ "mount-matrix"'s nine strings, as they are, into IIO's text. }
function MountMatrixFromStrings(constref Items: array of PChar; Text: PChar; Capacity: LongWord): Boolean;
{ Three rows of three numbers. }
function MountMatrixTextIsValid(Text: PChar): Boolean;

implementation

const
  HidSensorAccelerometer = $73;

  { systemd's hwdb.d/60-sensor.hwdb: its sensor:modalias:platform:HID-SENSOR-200073 entries. }
  HwdbEntries: array[0..25] of TSensorHwdbEntry = (
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '08A8'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0A36'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0A3E'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0B09'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0B0B'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0B0D'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0B11'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0C00'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0C02'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0C40'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0C41'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0C42'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CB2'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CB3'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CB4'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CBD'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CBF'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CC0'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CC1'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CC3'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CC4'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CC5'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CC7'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'DellInc.'; Field: HwdbSku; Value: '0CC8'; Matrix: ''; Base: True),
    (Usage: HidSensorAccelerometer; Vendor: 'HP'; Field: HwdbBoardName; Value: '8CDE';
      Matrix: '1, 0, 0; 0, 1, 0; 0, 0, -1'; Base: False),
    (Usage: HidSensorAccelerometer; Vendor: 'LENOVO'; Field: HwdbProductName; Value: '83E1';
      Matrix: '0, 1, 0; -1, 0, 0; 0, 0, 1'; Base: False));

{ Text as dmi-id's modalias has it (ascii_filter): printable characters
  past the space, colons left out; compared with Expected. }
function FilteredIs(Text, Expected: PChar): Boolean;
var
  Index: LongInt;
  Position: LongInt;
begin
  Result := False;
  if (Text = nil) or (Expected = nil) then
    Exit;
  Position := 0;
  Index := 0;
  while Text[Index] <> #0 do
  begin
    if (Text[Index] > ' ') and (Text[Index] < #127) and (Text[Index] <> ':') then
    begin
      if Expected[Position] <> Text[Index] then
        Exit;
      Inc(Position);
    end;
    Inc(Index);
  end;
  Result := Expected[Position] = #0;
end;

function FindSensorHwdbEntry(Usage: Word; Vendor, Product, Board, Sku: PChar): PSensorHwdbEntry;
var
  Index: LongInt;
  Value: PChar;
begin
  Result := nil;
  for Index := 0 to High(HwdbEntries) do
  begin
    if (HwdbEntries[Index].Usage <> Usage) or not FilteredIs(Vendor, HwdbEntries[Index].Vendor) then
      Continue;
    case HwdbEntries[Index].Field of
      HwdbProductName: Value := Product;
      HwdbBoardName: Value := Board;
    else
      Value := Sku;
    end;
    if FilteredIs(Value, HwdbEntries[Index].Value) then
      Exit(@HwdbEntries[Index]);
  end;
end;

procedure AppendText(Text: PChar; Capacity: LongWord; var Length: LongWord; Part: PChar);
var
  Index: LongInt;
begin
  Index := 0;
  while (Part[Index] <> #0) and (Length + 1 < Capacity) do
  begin
    Text[Length] := Part[Index];
    Inc(Length);
    Inc(Index);
  end;
  Text[Length] := #0;
end;

{ Row's numbers (spaces or commas between), each -1, 0 or 1. }
function ReadRow(Row: PChar; out Values: array of LongInt): Boolean;
var
  Index: LongInt;
  Count: LongInt;
  Negative: Boolean;
  Digits: LongInt;
  Value: LongInt;
begin
  Result := False;
  if Row = nil then
    Exit;
  Count := 0;
  Index := 0;
  repeat
    while (Row[Index] = ' ') or (Row[Index] = ',') or (Row[Index] = #9) do
      Inc(Index);
    if Row[Index] = #0 then
      Break;
    Negative := Row[Index] = '-';
    if (Row[Index] = '-') or (Row[Index] = '+') then
      Inc(Index);
    Digits := 0;
    Value := 0;
    while (Row[Index] >= '0') and (Row[Index] <= '9') do
    begin
      if Value < 1000 then
        Value := Value * 10 + Ord(Row[Index]) - Ord('0');
      Inc(Digits);
      Inc(Index);
    end;
    if Digits = 0 then
      Exit;
    if Negative then
      Value := -Value;
    if (Value < -1) or (Value > 1) or (Count >= 3) then
      Exit;
    Values[Count] := Value;
    Inc(Count);
  until False;
  Result := Count = 3;
end;

function MountMatrixFromRows(Row0, Row1, Row2: PChar; Text: PChar; Capacity: LongWord): Boolean;
const
  Numbers: array[-1..1] of PChar = ('-1', '0', '1');
var
  Rows: array[0..2] of PChar;
  Values: array[0..2] of LongInt;
  Row: LongInt;
  Column: LongInt;
  Length: LongWord;
begin
  Result := False;
  if Capacity = 0 then
    Exit;
  Text[0] := #0;
  Rows[0] := Row0;
  Rows[1] := Row1;
  Rows[2] := Row2;
  Length := 0;
  for Row := 0 to 2 do
  begin
    if not ReadRow(Rows[Row], Values) then
    begin
      Text[0] := #0;
      Exit;
    end;
    if Row > 0 then
      AppendText(Text, Capacity, Length, '; ');
    for Column := 0 to 2 do
    begin
      if Column > 0 then
        AppendText(Text, Capacity, Length, ', ');
      AppendText(Text, Capacity, Length, Numbers[Values[Column]]);
    end;
  end;
  Result := True;
end;

function MountMatrixFromStrings(constref Items: array of PChar; Text: PChar; Capacity: LongWord): Boolean;
var
  Index: LongInt;
  Length: LongWord;
begin
  Result := False;
  if Capacity = 0 then
    Exit;
  Text[0] := #0;
  if System.Length(Items) <> 9 then
    Exit;
  Length := 0;
  for Index := 0 to 8 do
  begin
    if Items[Index] = nil then
    begin
      Text[0] := #0;
      Exit;
    end;
    if Index > 0 then
      if Index mod 3 = 0 then
        AppendText(Text, Capacity, Length, '; ')
      else
        AppendText(Text, Capacity, Length, ', ');
    AppendText(Text, Capacity, Length, Items[Index]);
  end;
  Result := True;
end;

function MountMatrixTextIsValid(Text: PChar): Boolean;
var
  Index: LongInt;
  Numbers: LongInt;
  Rows: LongInt;
  InNumber: Boolean;
  PerRow: LongInt;
begin
  Result := False;
  if (Text = nil) or (Text[0] = #0) then
    Exit;
  Numbers := 0;
  Rows := 1;
  PerRow := 0;
  InNumber := False;
  Index := 0;
  while Text[Index] <> #0 do
  begin
    case Text[Index] of
      '0'..'9', '.', '-', '+':
        if not InNumber then
        begin
          InNumber := True;
          Inc(Numbers);
          Inc(PerRow);
        end;
      ';':
        begin
          if PerRow <> 3 then
            Exit;
          InNumber := False;
          PerRow := 0;
          Inc(Rows);
        end;
      ',', ' ':
        InNumber := False;
    else
      Exit;
    end;
    Inc(Index);
  end;
  Result := (Numbers = 9) and (Rows = 3) and (PerRow = 3);
end;

end.
