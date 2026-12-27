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
  The machine as SMBIOS describes it: the firmware (vendor, version,
  date), the system (maker, product, version, SKU, family) and the board
  (maker, product, version) - what driver quirks are keyed on. The entry
  point and the whole structure table are saved as smbios-entry.bin and
  smbios.bin.

  Each structure is a header (type, length, handle), its formatted part
  and a list of strings ended by an empty one; a field that is a string
  holds its number in that list (from 1, 0 for none).
}
unit HardwareReport.Smbios;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  HardwareReport.Writer;

procedure DescribeSmbios(Writer: TReportWriter);
{ The string field at FieldOffset of the first structure of type
  StructureType in Item (a HardwareDataSmbios item: header, then the
  table); '' if there is none. }
function SmbiosText(const Item: TBytes; StructureType: Byte; FieldOffset: Integer): string;

implementation

uses
  Abi.SystemCalls,
  Sys.HardwareData,
  Util.Messages;

const
  TypeFirmware = 0;
  TypeSystem = 1;
  TypeBoard = 2;
  TypeEnd = 127;
  MaximumStructures = 512;

{ String Number (from 1) of the structure starting at Start. }
function StructureString(const Table: TBytes; Start: Integer; Number: Byte): string;
var
  Position: Integer;
  Current: Integer;
begin
  Result := '';
  if Number = 0 then
    Exit;
  Position := Start + ReadByte(Table, Start + 1);
  Current := 1;
  while (Position < Length(Table)) and (Table[Position] <> 0) do
  begin
    if Current = Number then
    begin
      while (Position < Length(Table)) and (Table[Position] <> 0) do
      begin
        Result := Result + AsciiText(Table, Position, 1);
        Inc(Position);
      end;
      Exit(Trim(Result));
    end;
    while (Position < Length(Table)) and (Table[Position] <> 0) do
      Inc(Position);
    Inc(Position);
    Inc(Current);
  end;
end;

{ Where the structure after the one at Start begins (after its strings). }
function NextStructure(const Table: TBytes; Start: Integer): Integer;
begin
  Result := Start + ReadByte(Table, Start + 1);
  while (Result + 1 < Length(Table)) and ((Table[Result] <> 0) or (Table[Result + 1] <> 0)) do
    Inc(Result);
  Inc(Result, 2);
end;

procedure DescribeStructure(Writer: TReportWriter; const Table: TBytes; Start: Integer);
begin
  case ReadByte(Table, Start) of
    TypeFirmware:
      begin
        Writer.Field('Firmware vendor', StructureString(Table, Start, ReadByte(Table, Start + 4)));
        Writer.Field('Firmware version', StructureString(Table, Start, ReadByte(Table, Start + 5)));
        Writer.Field('Firmware date', StructureString(Table, Start, ReadByte(Table, Start + 8)));
      end;
    TypeSystem:
      begin
        Writer.Field('System maker', StructureString(Table, Start, ReadByte(Table, Start + 4)));
        Writer.Field('System product', StructureString(Table, Start, ReadByte(Table, Start + 5)));
        Writer.Field('System version', StructureString(Table, Start, ReadByte(Table, Start + 6)));
        if ReadByte(Table, Start + 1) >= 27 then
        begin
          Writer.Field('System SKU', StructureString(Table, Start, ReadByte(Table, Start + 25)));
          Writer.Field('System family', StructureString(Table, Start, ReadByte(Table, Start + 26)));
        end;
      end;
    TypeBoard:
      begin
        Writer.Field('Board maker', StructureString(Table, Start, ReadByte(Table, Start + 4)));
        Writer.Field('Board product', StructureString(Table, Start, ReadByte(Table, Start + 5)));
        Writer.Field('Board version', StructureString(Table, Start, ReadByte(Table, Start + 6)));
      end;
  end;
end;

procedure DescribeSmbios(Writer: TReportWriter);
var
  Item: TBytes;
  Table: TBytes;
  Error: LongInt;
  EntryLength: LongWord;
  Start: Integer;
  Count: Integer;
begin
  Writer.Section('Machine (SMBIOS)');
  Error := ReadHardwareBytes(HardwareDataSmbios, 0, Item);
  if Error = ErrorNotFound then
  begin
    Writer.Line('  The firmware has no SMBIOS tables.');
    Exit;
  end;
  if Error <> ErrorNone then
  begin
    Writer.NoteProblem('SMBIOS: ' + ErrorText(Error) + ' (hwreport must run as root)');
    Exit;
  end;
  EntryLength := ReadLong(Item, SmbiosEntryPointCapacity);
  Table := Copy(Item, SizeOf(TAbiSmbiosTables), Length(Item) - SizeOf(TAbiSmbiosTables));
  Writer.Field('Entry point', Format('"%s", SMBIOS %d.%d, table %d bytes', [AsciiText(Item, 0,
    4 + Ord(ReadByte(Item, 3) = Ord('3'))),
    ReadByte(Item, 6 + Ord(ReadByte(Item, 3) = Ord('3'))), ReadByte(Item, 7 + Ord(ReadByte(Item, 3) = Ord('3'))),
    Length(Table)]));
  Writer.SaveBinary('smbios-entry.bin', Copy(Item, 0, EntryLength));
  Writer.SaveBinary('smbios.bin', Table);
  Start := 0;
  Count := 0;
  while (Start + 4 <= Length(Table)) and (ReadByte(Table, Start) <> TypeEnd) and (Count < MaximumStructures) do
  begin
    if ReadByte(Table, Start + 1) < 4 then
      Break;
    DescribeStructure(Writer, Table, Start);
    Start := NextStructure(Table, Start);
    Inc(Count);
  end;
end;

function SmbiosText(const Item: TBytes; StructureType: Byte; FieldOffset: Integer): string;
var
  Table: TBytes;
  Start: Integer;
  Count: Integer;
begin
  Result := '';
  if Length(Item) <= SizeOf(TAbiSmbiosTables) then
    Exit;
  Table := Copy(Item, SizeOf(TAbiSmbiosTables), Length(Item) - SizeOf(TAbiSmbiosTables));
  Start := 0;
  Count := 0;
  while (Start + 4 <= Length(Table)) and (ReadByte(Table, Start) <> TypeEnd) and (Count < MaximumStructures) do
  begin
    if ReadByte(Table, Start + 1) < 4 then
      Break;
    if (ReadByte(Table, Start) = StructureType) and (FieldOffset < ReadByte(Table, Start + 1)) then
      Exit(StructureString(Table, Start, ReadByte(Table, Start + FieldOffset)));
    Start := NextStructure(Table, Start);
    Inc(Count);
  end;
end;

end.
