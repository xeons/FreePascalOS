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
  Text fields of the SMBIOS structure table (DMTF DSP0134): a structure
  is its formatted part (type, length, handle, fields) followed by its
  strings, each ended by a zero, the set ended by one more zero; a
  string field holds the string's number (1 for the first, 0 for none).
  Drivers ask for the system's and the board's maker (type 1 offset 4,
  type 2 offset 4) where Linux uses DMI_SYS_VENDOR and DMI_BOARD_VENDOR.

  Pure: the table is given (Firmware.ReportTables finds it).
}
unit Firmware.SmbiosStrings;

{$mode objfpc}
{$pointermath on}

interface

const
  SmbiosTypeSystem = 1;
  SmbiosTypeBoard = 2;
  SmbiosManufacturerField = 4;
  { Type 1's product name (DMI_PRODUCT_NAME). }
  SmbiosProductNameField = 5;
  { Type 1's version string. }
  SmbiosProductVersionField = 6;
  { Type 3, the enclosure: its type byte (DMI_CHASSIS_TYPE, the low 7
    bits; 31 convertible, 32 detachable). }
  SmbiosTypeChassis = 3;
  SmbiosChassisTypeField = 5;

{ The string field FieldOffset of the first structure of StructureType,
  copied into Text (Capacity bytes, zero-terminated); False if there is
  none. }
function FindSmbiosString(Table: PByte; Length: LongWord; StructureType: Byte; FieldOffset: Integer; Text: PChar;
  Capacity: Integer): Boolean;

{ The byte field FieldOffset of the first structure of StructureType;
  False if there is none. }
function FindSmbiosByte(Table: PByte; Length: LongWord; StructureType: Byte; FieldOffset: Integer;
  out Value: Byte): Boolean;

implementation

const
  EndOfTable = 127;

{ The position after Position's structure (its strings and their double
  zero), or Length. }
function NextStructure(Table: PByte; Length, Position: LongWord): LongWord;
var
  Strings: LongWord;
begin
  Strings := Position + Table[Position + 1];
  while (Strings + 1 < Length) and not ((Table[Strings] = 0) and (Table[Strings + 1] = 0)) do
    Inc(Strings);
  Result := Strings + 2;
end;

function FindSmbiosByte(Table: PByte; Length: LongWord; StructureType: Byte; FieldOffset: Integer;
  out Value: Byte): Boolean;
var
  Position: LongWord;
begin
  Result := False;
  Value := 0;
  if Table = nil then
    Exit;
  Position := 0;
  while Position + 4 <= Length do
  begin
    if (Table[Position + 1] < 4) or (Position + Table[Position + 1] > Length) then
      Exit;
    if (Table[Position] = StructureType) and (FieldOffset < Table[Position + 1]) then
    begin
      Value := Table[Position + LongWord(FieldOffset)];
      Exit(True);
    end;
    if Table[Position] = EndOfTable then
      Exit;
    Position := NextStructure(Table, Length, Position);
  end;
end;

function FindSmbiosString(Table: PByte; Length: LongWord; StructureType: Byte; FieldOffset: Integer; Text: PChar;
  Capacity: Integer): Boolean;
var
  Position, Strings, Number, Copied: LongWord;
  FormattedLength: Byte;
begin
  Result := False;
  if Capacity > 0 then
    Text[0] := #0;
  if (Table = nil) or (Capacity <= 0) then
    Exit;
  Position := 0;
  while Position + 4 <= Length do
  begin
    FormattedLength := Table[Position + 1];
    if FormattedLength < 4 then
      Exit;
    { Its strings start after the formatted part. }
    Strings := Position + FormattedLength;
    if Strings > Length then
      Exit;
    if (Table[Position] = StructureType) and (FieldOffset < FormattedLength) then
    begin
      Number := Table[Position + LongWord(FieldOffset)];
      if Number = 0 then
        Exit;
      while (Number > 1) and (Strings < Length) do
      begin
        while (Strings < Length) and (Table[Strings] <> 0) do
          Inc(Strings);
        Inc(Strings);
        Dec(Number);
        if (Strings < Length) and (Table[Strings] = 0) then
          Exit;
      end;
      Copied := 0;
      while (Strings < Length) and (Table[Strings] <> 0) and (Integer(Copied) < Capacity - 1) do
      begin
        Text[Copied] := Char(Table[Strings]);
        Inc(Copied);
        Inc(Strings);
      end;
      Text[Copied] := #0;
      { Makers' names often end in spaces. }
      while (Copied > 0) and (Text[Copied - 1] = ' ') do
      begin
        Dec(Copied);
        Text[Copied] := #0;
      end;
      Exit(Copied > 0);
    end;
    if Table[Position] = EndOfTable then
      Exit;
    { Past the strings: the double zero. }
    if (Strings + 1 < Length) and (Table[Strings] = 0) and (Table[Strings + 1] = 0) then
      Position := Strings + 2
    else
    begin
      while (Strings + 1 < Length) and not ((Table[Strings] = 0) and (Table[Strings + 1] = 0)) do
        Inc(Strings);
      Position := Strings + 2;
    end;
  end;
end;

end.
