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
  UEFI boot entries as bytes: the load options of Boot#### variables
  (EFI_LOAD_OPTION: attributes, the length of the device path list, a
  UTF-16 description, the device paths, optional data), the device
  paths they hold, and the BootOrder list. Nothing here calls the
  firmware (Sys.FirmwareVariables does), so it is checked on the host
  (make boot-entries-test).

  A new entry for a file on an EFI system partition is a hard drive
  media path (partition number, its first sector and sector count on
  the disk, its GPT partition GUID) followed by the file's path
  (\EFI\...\X.EFI) and the end node: the firmware finds the partition
  by its GUID on whichever disk holds it.
}
unit Sys.LoadOptions;

{$mode objfpc}{$H+}

interface

uses
  Sys.FirmwareGuids;

const
  LoadOptionActive = $00000001;
  LoadOptionForceReconnect = $00000002;
  LoadOptionHidden = $00000008;
  LoadOptionCategoryApplication = $00000100;

  DevicePathHardware = $01;
  DevicePathAcpi = $02;
  DevicePathMessaging = $03;
  DevicePathMedia = $04;
  DevicePathBios = $05;
  DevicePathEnd = $7F;
  DevicePathEndEntire = $FF;
  MediaHardDrive = $01;
  MediaFilePath = $04;

type
  TLoadOption = record
    Attributes: LongWord;
    Description: UnicodeString;
    { The device path list, with its end node. }
    FilePath: TFirmwareData;
    OptionalData: TFirmwareData;
  end;

  THardDrivePath = record
    PartitionNumber: LongWord;
    { In the disk's logical blocks. }
    PartitionStart: QWord;
    PartitionSize: QWord;
    PartitionGuid: TFirmwareGuid;
  end;

  TBootOrder = array of Word;

{ False when Data is not a well formed load option. }
function ParseLoadOption(const Data: TFirmwareData; out Option: TLoadOption): Boolean;
function BuildLoadOption(const Option: TLoadOption): TFirmwareData;
{ HD(...)/\FilePath/End; FilePath with backslashes. }
function BuildHardDriveFilePath(const Drive: THardDrivePath; const FilePath: UnicodeString): TFirmwareData;
{ The first hard drive node and the first file path node of Path. }
function FindHardDriveFile(const Path: TFirmwareData; out Drive: THardDrivePath;
  out FilePath: UnicodeString): Boolean;
{ The firmware's usual text: HD(1,GPT,<guid>,0x800,0x100000)/\EFI\X.EFI,
  PciRoot(0x0)/Pci(0x1,0x0)/..., unknown nodes as Path(type,subtype,hex). }
function DevicePathToText(const Path: TFirmwareData): string;
{ False when the length is odd. }
function ParseBootOrder(const Data: TFirmwareData; out Order: TBootOrder): Boolean;
function BuildBootOrder(const Order: TBootOrder): TFirmwareData;
{ Boot0001 }
function BootOptionName(Number: Word): UnicodeString;
{ True for Boot followed by four hexadecimal digits (the firmware writes
  them in capitals; small letters are taken too). }
function ParseBootOptionName(const Name: UnicodeString; out Number: Word): Boolean;

implementation

const
  HexDigits: array[0..15] of Char = '0123456789ABCDEF';
  NodeHeaderSize = 4;
  HardDriveNodeSize = 42;

function Get16(const Data: TFirmwareData; Offset: SizeInt): Word;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
end;

function Get32(const Data: TFirmwareData; Offset: SizeInt): LongWord;
begin
  Result := LongWord(Get16(Data, Offset)) or (LongWord(Get16(Data, Offset + 2)) shl 16);
end;

function Get64(const Data: TFirmwareData; Offset: SizeInt): QWord;
begin
  Result := QWord(Get32(Data, Offset)) or (QWord(Get32(Data, Offset + 4)) shl 32);
end;

procedure Put16(var Data: TFirmwareData; Offset: SizeInt; Value: Word);
begin
  Data[Offset] := Byte(Value);
  Data[Offset + 1] := Byte(Value shr 8);
end;

procedure Put32(var Data: TFirmwareData; Offset: SizeInt; Value: LongWord);
begin
  Put16(Data, Offset, Word(Value));
  Put16(Data, Offset + 2, Word(Value shr 16));
end;

procedure Put64(var Data: TFirmwareData; Offset: SizeInt; Value: QWord);
begin
  Put32(Data, Offset, LongWord(Value));
  Put32(Data, Offset + 4, LongWord(Value shr 32));
end;

procedure Append(var Data: TFirmwareData; const More: TFirmwareData);
var
  Start: SizeInt;
begin
  if Length(More) = 0 then
    Exit;
  Start := Length(Data);
  SetLength(Data, Start + Length(More));
  Move(More[0], Data[Start], Length(More));
end;

function Hex(Value: QWord): string;
begin
  Result := '';
  repeat
    Result := HexDigits[Value and 15] + Result;
    Value := Value shr 4;
  until Value = 0;
  Result := '0x' + Result;
end;

function Decimal(Value: QWord): string;
begin
  Str(Value, Result);
end;

{ The UTF-16 string at Offset up to its zero or Limit; Finish is past
  the zero. False without a zero. }
function ReadUtf16(const Data: TFirmwareData; Offset, Limit: SizeInt; out Text: UnicodeString;
  out Finish: SizeInt): Boolean;
var
  Position: SizeInt;
begin
  Text := '';
  Position := Offset;
  while Position + 1 < Limit do
  begin
    if Get16(Data, Position) = 0 then
    begin
      SetLength(Text, (Position - Offset) div 2);
      if Length(Text) > 0 then
        Move(Data[Offset], Text[1], Position - Offset);
      Finish := Position + 2;
      Exit(True);
    end;
    Inc(Position, 2);
  end;
  Finish := Limit;
  Result := False;
end;

{ Whether the nodes of Path are well formed and end with the end node. }
{ One or more device paths, packed: nodes that fill the list exactly,
  the last one an end-entire node. }
function PathIsWellFormed(const Path: TFirmwareData): Boolean;
var
  Offset, NodeLength: SizeInt;
  EndsEntire: Boolean;
begin
  Offset := 0;
  EndsEntire := False;
  while Offset < Length(Path) do
  begin
    if Offset + NodeHeaderSize > Length(Path) then
      Exit(False);
    NodeLength := Get16(Path, Offset + 2);
    if (NodeLength < NodeHeaderSize) or (Offset + NodeLength > Length(Path)) then
      Exit(False);
    EndsEntire := (Path[Offset] = DevicePathEnd) and (Path[Offset + 1] = DevicePathEndEntire);
    Inc(Offset, NodeLength);
  end;
  Result := EndsEntire;
end;

function ParseLoadOption(const Data: TFirmwareData; out Option: TLoadOption): Boolean;
var
  PathLength, PathStart, PathFinish: SizeInt;
begin
  Option := Default(TLoadOption);
  if Length(Data) < 8 then
    Exit(False);
  Option.Attributes := Get32(Data, 0);
  PathLength := Get16(Data, 4);
  if not ReadUtf16(Data, 6, Length(Data), Option.Description, PathStart) then
    Exit(False);
  PathFinish := PathStart + PathLength;
  if PathFinish > Length(Data) then
    Exit(False);
  Option.FilePath := Copy(Data, PathStart, PathLength);
  Option.OptionalData := Copy(Data, PathFinish, Length(Data) - PathFinish);
  Result := PathIsWellFormed(Option.FilePath);
end;

function BuildLoadOption(const Option: TLoadOption): TFirmwareData;
var
  Header: TFirmwareData;
  Description: TFirmwareData;
begin
  Header := nil;
  SetLength(Header, 6);
  Put32(Header, 0, Option.Attributes);
  Put16(Header, 4, Word(Length(Option.FilePath)));
  Description := nil;
  SetLength(Description, 2 * Length(Option.Description) + 2);
  if Length(Option.Description) > 0 then
    Move(Option.Description[1], Description[0], 2 * Length(Option.Description));
  Put16(Description, 2 * Length(Option.Description), 0);
  Result := Header;
  Append(Result, Description);
  Append(Result, Option.FilePath);
  Append(Result, Option.OptionalData);
end;

function BuildHardDriveFilePath(const Drive: THardDrivePath; const FilePath: UnicodeString): TFirmwareData;
var
  Node: TFirmwareData;
  NodeLength: SizeInt;
begin
  Result := nil;
  Node := nil;
  SetLength(Node, HardDriveNodeSize);
  FillChar(Node[0], HardDriveNodeSize, 0);
  Node[0] := DevicePathMedia;
  Node[1] := MediaHardDrive;
  Put16(Node, 2, HardDriveNodeSize);
  Put32(Node, 4, Drive.PartitionNumber);
  Put64(Node, 8, Drive.PartitionStart);
  Put64(Node, 16, Drive.PartitionSize);
  Move(Drive.PartitionGuid[0], Node[24], 16);
  Node[40] := 2;                             { partition format: GPT }
  Node[41] := 2;                             { signature: a GUID }
  Append(Result, Node);

  NodeLength := NodeHeaderSize + 2 * Length(FilePath) + 2;
  SetLength(Node, NodeLength);
  FillChar(Node[0], NodeLength, 0);
  Node[0] := DevicePathMedia;
  Node[1] := MediaFilePath;
  Put16(Node, 2, Word(NodeLength));
  if Length(FilePath) > 0 then
    Move(FilePath[1], Node[NodeHeaderSize], 2 * Length(FilePath));
  Append(Result, Node);

  SetLength(Node, NodeHeaderSize);
  Node[0] := DevicePathEnd;
  Node[1] := DevicePathEndEntire;
  Put16(Node, 2, NodeHeaderSize);
  Append(Result, Node);
end;

function FindHardDriveFile(const Path: TFirmwareData; out Drive: THardDrivePath;
  out FilePath: UnicodeString): Boolean;
var
  Offset, NodeLength, Finish: SizeInt;
  FoundDrive, FoundFile: Boolean;
begin
  Drive := Default(THardDrivePath);
  FilePath := '';
  FoundDrive := False;
  FoundFile := False;
  if not PathIsWellFormed(Path) then
    Exit(False);
  Offset := 0;
  while Offset + NodeHeaderSize <= Length(Path) do
  begin
    NodeLength := Get16(Path, Offset + 2);
    if Path[Offset] = DevicePathEnd then
      Break;
    if (Path[Offset] = DevicePathMedia) and (Path[Offset + 1] = MediaHardDrive) and
      (NodeLength >= HardDriveNodeSize) and not FoundDrive then
    begin
      Drive.PartitionNumber := Get32(Path, Offset + 4);
      Drive.PartitionStart := Get64(Path, Offset + 8);
      Drive.PartitionSize := Get64(Path, Offset + 16);
      Move(Path[Offset + 24], Drive.PartitionGuid[0], 16);
      FoundDrive := True;
    end
    else if (Path[Offset] = DevicePathMedia) and (Path[Offset + 1] = MediaFilePath) and not FoundFile then
      FoundFile := ReadUtf16(Path, Offset + NodeHeaderSize, Offset + NodeLength, FilePath, Finish);
    Inc(Offset, NodeLength);
  end;
  Result := FoundDrive and FoundFile;
end;

function NodeToText(const Path: TFirmwareData; Offset, NodeLength: SizeInt): string;
var
  NodeType, SubType: Byte;
  Index, Finish: SizeInt;
  Guid: TFirmwareGuid;
  Text: UnicodeString;
begin
  NodeType := Path[Offset];
  SubType := Path[Offset + 1];
  if (NodeType = DevicePathMedia) and (SubType = MediaHardDrive) and (NodeLength >= HardDriveNodeSize) then
  begin
    Move(Path[Offset + 24], Guid[0], 16);
    if Path[Offset + 41] = 2 then
      Result := 'HD(' + Decimal(Get32(Path, Offset + 4)) + ',GPT,' + FirmwareGuidToText(Guid)
    else
      Result := 'HD(' + Decimal(Get32(Path, Offset + 4)) + ',MBR,' + Hex(Get32(Path, Offset + 24));
    Exit(Result + ',' + Hex(Get64(Path, Offset + 8)) + ',' + Hex(Get64(Path, Offset + 16)) + ')');
  end;
  if (NodeType = DevicePathMedia) and (SubType = MediaFilePath) then
  begin
    ReadUtf16(Path, Offset + NodeHeaderSize, Offset + NodeLength, Text, Finish);
    Exit(UTF8Encode(Text));
  end;
  if (NodeType = DevicePathAcpi) and (SubType = 1) and (NodeLength >= 12) and
    (Get32(Path, Offset + 4) = $0A0341D0) then
    Exit('PciRoot(' + Hex(Get32(Path, Offset + 8)) + ')');
  if (NodeType = DevicePathHardware) and (SubType = 1) and (NodeLength >= 6) then
    Exit('Pci(' + Hex(Path[Offset + 5]) + ',' + Hex(Path[Offset + 4]) + ')');
  if (NodeType = DevicePathMessaging) and (SubType = 23) and (NodeLength >= 16) then
    Exit('NVMe(' + Hex(Get32(Path, Offset + 4)) + ')');
  if (NodeType = DevicePathMessaging) and (SubType = 18) and (NodeLength >= 10) then
    Exit('Sata(' + Hex(Get16(Path, Offset + 4)) + ',' + Hex(Get16(Path, Offset + 6)) + ',' +
      Hex(Get16(Path, Offset + 8)) + ')');
  if (NodeType = DevicePathMessaging) and (SubType = 5) and (NodeLength >= 6) then
    Exit('USB(' + Hex(Path[Offset + 4]) + ',' + Hex(Path[Offset + 5]) + ')');
  if (NodeType = DevicePathMessaging) and (SubType = 11) and (NodeLength >= 37) then
  begin
    { The address takes 6 of its 32 bytes for Ethernet (interface type 0
      or 1). }
    Result := 'MAC(';
    for Index := Offset + 4 to Offset + 9 do
      Result := Result + HexDigits[Path[Index] shr 4] + HexDigits[Path[Index] and 15];
    Exit(Result + ',' + Hex(Path[Offset + 36]) + ')');
  end;
  if (NodeType = DevicePathMessaging) and (SubType = 12) and (NodeLength >= 8) then
    Exit('IPv4(' + Decimal(Path[Offset + 8]) + '.' + Decimal(Path[Offset + 9]) + '.' + Decimal(Path[Offset + 10]) +
      '.' + Decimal(Path[Offset + 11]) + ')');
  if (NodeType = DevicePathMessaging) and (SubType = 13) then
    Exit('IPv6()');
  if (NodeType = DevicePathMessaging) and (SubType = 24) then
  begin
    Result := 'Uri(';
    for Index := Offset + NodeHeaderSize to Offset + NodeLength - 1 do
      Result := Result + Char(Path[Index]);
    Exit(Result + ')');
  end;
  { Firmware volumes and their files (the firmware's built-in programs:
    its setup, its shell). }
  if (NodeType = DevicePathMedia) and ((SubType = 6) or (SubType = 7)) and (NodeLength >= 20) then
  begin
    Move(Path[Offset + 4], Guid[0], 16);
    if SubType = 7 then
      Exit('Fv(' + FirmwareGuidToText(Guid) + ')');
    Exit('FvFile(' + FirmwareGuidToText(Guid) + ')');
  end;
  Result := 'Path(' + Decimal(NodeType) + ',' + Decimal(SubType) + ',';
  for Index := Offset + NodeHeaderSize to Offset + NodeLength - 1 do
    Result := Result + HexDigits[Path[Index] shr 4] + HexDigits[Path[Index] and 15];
  Result := Result + ')';
end;

function DevicePathToText(const Path: TFirmwareData): string;
var
  Offset, NodeLength: SizeInt;
begin
  Result := '';
  if not PathIsWellFormed(Path) then
    Exit('(malformed device path)');
  Offset := 0;
  while Offset + NodeHeaderSize <= Length(Path) do
  begin
    NodeLength := Get16(Path, Offset + 2);
    if Path[Offset] = DevicePathEnd then
    begin
      { An end of one instance: more paths follow. }
      if Path[Offset + 1] = DevicePathEndEntire then
        Break;
      Result := Result + ',';
    end
    else
    begin
      if (Result <> '') and (Result[Length(Result)] <> ',') then
        Result := Result + '/';
      Result := Result + NodeToText(Path, Offset, NodeLength);
    end;
    Inc(Offset, NodeLength);
  end;
end;

function ParseBootOrder(const Data: TFirmwareData; out Order: TBootOrder): Boolean;
var
  Index: SizeInt;
begin
  Order := nil;
  if Odd(Length(Data)) then
    Exit(False);
  SetLength(Order, Length(Data) div 2);
  for Index := 0 to High(Order) do
    Order[Index] := Get16(Data, 2 * Index);
  Result := True;
end;

function BuildBootOrder(const Order: TBootOrder): TFirmwareData;
var
  Index: SizeInt;
begin
  Result := nil;
  SetLength(Result, 2 * Length(Order));
  for Index := 0 to High(Order) do
    Put16(Result, 2 * Index, Order[Index]);
end;

function BootOptionName(Number: Word): UnicodeString;
begin
  Result := 'Boot' + UnicodeString(HexDigits[(Number shr 12) and 15] + HexDigits[(Number shr 8) and 15] +
    HexDigits[(Number shr 4) and 15] + HexDigits[Number and 15]);
end;

function ParseBootOptionName(const Name: UnicodeString; out Number: Word): Boolean;
var
  Index: Integer;
  Digit: WideChar;
begin
  Number := 0;
  if (Length(Name) <> 8) or (Copy(Name, 1, 4) <> 'Boot') then
    Exit(False);
  for Index := 5 to 8 do
  begin
    Digit := Name[Index];
    case Digit of
      '0'..'9': Number := Number * 16 + Ord(Digit) - Ord('0');
      'A'..'F': Number := Number * 16 + Ord(Digit) - Ord('A') + 10;
      'a'..'f': Number := Number * 16 + Ord(Digit) - Ord('a') + 10;
    else
      Exit(False);
    end;
  end;
  Result := True;
end;

end.
