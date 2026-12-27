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
  The GUID blocks of an ACPI-WMI device (PNP0C14): its _WDG buffer, a
  run of 20-byte entries (Linux's drivers/platform/wmi/core.c, struct
  guid_block):
    0   the GUID (16 bytes, the first three fields little endian);
    16  two characters of the object id (method and data blocks: WMxx,
        WQxx, WSxx, WCxx), or the notify id and a reserved byte (event
        blocks: the Notify value, _WED's argument, WExx);
    18  the instance count (0: the block is left out);
    19  flags: 1 expensive (WCxx starts and stops collection), 2 method,
        4 string (the method takes and gives a string), 8 event.
  A trailing part shorter than an entry is ignored (the length divided
  by 20). GUIDs are shown and matched as Linux's %pUL prints them:
  upper case, 8-4-4-4-12.

  Plain Pascal (the ACPI device host test runs it).
}
unit Firmware.WmiGuidBlocks;

{$mode objfpc}
{$pointermath on}

interface

const
  WmiGuidBlockBytes = 20;
  WmiGuidTextLength = 36;

  WmiFlagExpensive = $01;
  WmiFlagMethod = $02;
  WmiFlagString = $04;
  WmiFlagEvent = $08;

type
  TWmiGuid = array[0..15] of Byte;
  TWmiGuidText = array[0..WmiGuidTextLength] of Char;
  { An ACPI method name of a block: four characters and a zero. }
  TWmiMethodName = array[0..4] of Char;

  TWmiGuidBlock = record
    Guid: TWmiGuid;
    ObjectId: array[0..1] of Char;
    NotifyId: Byte;
    InstanceCount: Byte;
    Flags: Byte;
  end;
  PWmiGuidBlock = ^TWmiGuidBlock;

{ The blocks of a _WDG buffer (at most Capacity); returns how many the
  buffer has (it may be more than Capacity). }
function ParseWmiGuidBlocks(Data: PByte; Length: LongWord; Blocks: PWmiGuidBlock; Capacity: LongInt): LongInt;
{ "97845ED0-4E6D-11DE-8A39-0800200C9A66" from the 16 bytes. }
procedure FormatWmiGuid(constref Guid: TWmiGuid; out Text: TWmiGuidText);
{ The 16 bytes from GUID text (either case); False if it is not one. }
function ParseWmiGuid(Text: PChar; out Guid: TWmiGuid): Boolean;
function WmiGuidsEqual(constref First, Second: TWmiGuid): Boolean;
{ Whether Text names Guid (guid_parse_and_compare). }
function WmiGuidMatchesText(constref Guid: TWmiGuid; Text: PChar): Boolean;
{ W<Letter><object id>: WMxx for a method, WQxx a query, WSxx a set,
  WCxx collection control (get_acpi_method_name). }
procedure WmiBlockMethodName(constref Block: TWmiGuidBlock; Letter: Char; out Name: TWmiMethodName);
{ WE<notify id in two hex digits> for an event (wmi_device_enable). }
procedure WmiEventEnableName(constref Block: TWmiGuidBlock; out Name: TWmiMethodName);

implementation

const
  HexDigits: array[0..15] of Char = '0123456789ABCDEF';
  { The byte of the GUID each pair of hex digits of the text stands for:
    the first three fields are little endian. }
  TextByteOrder: array[0..15] of Byte = (3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15);

function ParseWmiGuidBlocks(Data: PByte; Length: LongWord; Blocks: PWmiGuidBlock; Capacity: LongInt): LongInt;
var
  Index: LongInt;
  Entry: PByte;
  Count: LongInt;
begin
  Result := 0;
  if Data = nil then
    Exit;
  Count := LongInt(Length div WmiGuidBlockBytes);
  for Index := 0 to Count - 1 do
  begin
    if Index >= Capacity then
      Break;
    Entry := Data + Index * WmiGuidBlockBytes;
    Move(Entry^, Blocks[Index].Guid[0], 16);
    Blocks[Index].ObjectId[0] := Char(Entry[16]);
    Blocks[Index].ObjectId[1] := Char(Entry[17]);
    Blocks[Index].NotifyId := Entry[16];
    Blocks[Index].InstanceCount := Entry[18];
    Blocks[Index].Flags := Entry[19];
  end;
  Result := Count;
end;

procedure FormatWmiGuid(constref Guid: TWmiGuid; out Text: TWmiGuidText);
var
  Position: Integer;
  Index: Integer;
  Value: Byte;
begin
  Position := 0;
  for Index := 0 to 15 do
  begin
    if (Index = 4) or (Index = 6) or (Index = 8) or (Index = 10) then
    begin
      Text[Position] := '-';
      Inc(Position);
    end;
    Value := Guid[TextByteOrder[Index]];
    Text[Position] := HexDigits[Value shr 4];
    Text[Position + 1] := HexDigits[Value and $F];
    Inc(Position, 2);
  end;
  Text[Position] := #0;
end;

function HexValue(Character: Char; out Value: Byte): Boolean;
begin
  Result := True;
  case Character of
    '0'..'9': Value := Ord(Character) - Ord('0');
    'A'..'F': Value := Ord(Character) - Ord('A') + 10;
    'a'..'f': Value := Ord(Character) - Ord('a') + 10;
  else
    Result := False;
  end;
end;

function ParseWmiGuid(Text: PChar; out Guid: TWmiGuid): Boolean;
var
  Position: Integer;
  Index: Integer;
  High_, Low_: Byte;
begin
  Result := False;
  for Index := 0 to 15 do
    Guid[Index] := 0;
  if Text = nil then
    Exit;
  Position := 0;
  for Index := 0 to 15 do
  begin
    if (Index = 4) or (Index = 6) or (Index = 8) or (Index = 10) then
    begin
      if Text[Position] <> '-' then
        Exit;
      Inc(Position);
    end;
    if not HexValue(Text[Position], High_) or not HexValue(Text[Position + 1], Low_) then
      Exit;
    Guid[TextByteOrder[Index]] := (High_ shl 4) or Low_;
    Inc(Position, 2);
  end;
  Result := Text[Position] = #0;
end;

function WmiGuidsEqual(constref First, Second: TWmiGuid): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

function WmiGuidMatchesText(constref Guid: TWmiGuid; Text: PChar): Boolean;
var
  Parsed: TWmiGuid;
begin
  Result := ParseWmiGuid(Text, Parsed) and WmiGuidsEqual(Guid, Parsed);
end;

procedure WmiBlockMethodName(constref Block: TWmiGuidBlock; Letter: Char; out Name: TWmiMethodName);
begin
  Name[0] := 'W';
  Name[1] := Letter;
  Name[2] := Block.ObjectId[0];
  Name[3] := Block.ObjectId[1];
  Name[4] := #0;
end;

procedure WmiEventEnableName(constref Block: TWmiGuidBlock; out Name: TWmiMethodName);
begin
  Name[0] := 'W';
  Name[1] := 'E';
  Name[2] := HexDigits[Block.NotifyId shr 4];
  Name[3] := HexDigits[Block.NotifyId and $F];
  Name[4] := #0;
end;

end.
