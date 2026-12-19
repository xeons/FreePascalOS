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
  GPT partition GUIDs as text: 8-4-4-4-12 hexadecimal digits
  (0FC63DAF-8483-4772-8E79-3D69D8477DE4, either case), the form sfdisk,
  blkid and the UEFI shell print. The first three fields are stored
  little endian, the last two as written, which is how a GPT entry holds
  them (TBlockDevice.PartitionGuid).

  The kernel option rootpartition=GUID names the system volume by its
  partition's unique GUID (Processes.Paths): an installed system's boot
  volume says which partition is its own, so the installer's medium, or
  another installation, plugged in at the same time is never taken for
  it.
}
unit Io.PartitionGuids;

{$mode objfpc}

interface

uses
  Io.BlockDevice;

type
  TPartitionGuidBytes = array[0..15] of Byte;

{ False when Text is not a GUID of that form. }
function ParsePartitionGuidText(Text: PChar; out Guid: TPartitionGuidBytes): Boolean;
{ True when Device is a GPT partition whose unique GUID is Guid. }
function DeviceHasPartitionGuid(Device: PBlockDevice; constref Guid: TPartitionGuidBytes): Boolean;

implementation

uses
  Runtime.Memory;

const
  GuidTextLength = 36;
  { Where each byte's two digits start in the text, in the order the
    bytes are stored: the first three fields reversed (little endian). }
  DigitPositions: array[0..15] of Byte = (6, 4, 2, 0, 11, 9, 16, 14, 19, 21, 24, 26, 28, 30, 32, 34);

function HexadecimalValue(Character: Char; out Value: Byte): Boolean;
begin
  Result := True;
  case Character of
    '0'..'9': Value := Ord(Character) - Ord('0');
    'a'..'f': Value := Ord(Character) - Ord('a') + 10;
    'A'..'F': Value := Ord(Character) - Ord('A') + 10;
  else
    Result := False;
  end;
end;

function ParsePartitionGuidText(Text: PChar; out Guid: TPartitionGuidBytes): Boolean;
var
  Index: Integer;
  High, Low: Byte;
begin
  ZeroMemory(@Guid[0], SizeOf(Guid));
  Result := False;
  if Text = nil then
    Exit;
  for Index := 0 to GuidTextLength - 1 do
  begin
    if Text[Index] = #0 then
      Exit;
    if (Index in [8, 13, 18, 23]) and (Text[Index] <> '-') then
      Exit;
  end;
  if Text[GuidTextLength] <> #0 then
    Exit;
  for Index := 0 to 15 do
  begin
    if not HexadecimalValue(Text[DigitPositions[Index]], High) or
       not HexadecimalValue(Text[DigitPositions[Index] + 1], Low) then
      Exit;
    Guid[Index] := High * 16 + Low;
  end;
  Result := True;
end;

function DeviceHasPartitionGuid(Device: PBlockDevice; constref Guid: TPartitionGuidBytes): Boolean;
begin
  Result := (Device <> nil) and Device^.HasPartitionGuid and
    MemoryIsEqual(@Device^.PartitionGuid[0], @Guid[0], SizeOf(Guid));
end;

end.
