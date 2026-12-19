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
  GUIDs as GPT stores them: 16 bytes whose first three fields are
  little-endian, so "C12A7328-F81F-11D2-BA4B-00A0C93EC93B" begins with
  the bytes 28 73 2A C1. Text is upper case, as sfdisk and sgdisk print
  it; parsing takes either case.

  New GUIDs are random (version 4, RFC 9562) from RandomBytesSource,
  which starts as the runtime's Random and which a program sets to the
  system's random numbers (Partitions.DiskSectors does) or, in tests,
  to something repeatable.
}
unit Partitions.Guids;

{$mode objfpc}
{$H+}

interface

type
  TPartitionGuid = array[0..15] of Byte;
  TRandomBytesSource = procedure(Destination: PByte; Count: QWord);

var
  RandomBytesSource: TRandomBytesSource;

function GuidToText(constref Guid: TPartitionGuid): string;
function TextToGuid(const Text: string; out Guid: TPartitionGuid): Boolean;
function GuidIsZero(constref Guid: TPartitionGuid): Boolean;
function GuidsAreEqual(constref Left, Right: TPartitionGuid): Boolean;
function NewRandomGuid: TPartitionGuid;
{ The GUID of Text, which must be valid (the built-in tables). }
function GuidOf(const Text: string): TPartitionGuid;

implementation

uses
  SysUtils;

const
  { Where each byte's two digits go in the text, in the order of the
    bytes as stored. }
  TextPositions: array[0..15] of Integer = (7, 5, 3, 1, 12, 10, 17, 15, 20, 22, 25, 27, 29, 31, 33, 35);
  GuidTextLength = 36;

procedure RuntimeRandomBytes(Destination: PByte; Count: QWord);
var
  Index: QWord;
begin
  if Count = 0 then
    Exit;
  for Index := 0 to Count - 1 do
    Destination[Index] := Byte(Random(256));
end;

function GuidToText(constref Guid: TPartitionGuid): string;
var
  Index: Integer;
  Digits: string;
begin
  Result := StringOfChar('-', GuidTextLength);
  for Index := 0 to 15 do
  begin
    Digits := IntToHex(Guid[Index], 2);
    Result[TextPositions[Index]] := Digits[1];
    Result[TextPositions[Index] + 1] := Digits[2];
  end;
end;

function HexValue(Digit: Char; out Value: Byte): Boolean;
begin
  Result := True;
  case Digit of
    '0'..'9': Value := Ord(Digit) - Ord('0');
    'a'..'f': Value := Ord(Digit) - Ord('a') + 10;
    'A'..'F': Value := Ord(Digit) - Ord('A') + 10;
  else
    Result := False;
  end;
end;

function TextToGuid(const Text: string; out Guid: TPartitionGuid): Boolean;
var
  Index: Integer;
  UpperDigit, LowerDigit: Byte;
begin
  FillChar(Guid, SizeOf(Guid), 0);
  if (Length(Text) <> GuidTextLength) or (Text[9] <> '-') or (Text[14] <> '-') or (Text[19] <> '-') or
     (Text[24] <> '-') then
    Exit(False);
  for Index := 0 to 15 do
  begin
    if not HexValue(Text[TextPositions[Index]], UpperDigit) or
       not HexValue(Text[TextPositions[Index] + 1], LowerDigit) then
      Exit(False);
    Guid[Index] := UpperDigit shl 4 or LowerDigit;
  end;
  Result := True;
end;

function GuidIsZero(constref Guid: TPartitionGuid): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    if Guid[Index] <> 0 then
      Exit(False);
  Result := True;
end;

function GuidsAreEqual(constref Left, Right: TPartitionGuid): Boolean;
begin
  Result := CompareByte(Left, Right, SizeOf(TPartitionGuid)) = 0;
end;

function NewRandomGuid: TPartitionGuid;
begin
  repeat
    RandomBytesSource(@Result[0], SizeOf(Result));
    { Version 4 in the high half of the third field (stored little-
      endian: byte 7), the RFC variant in byte 8. }
    Result[7] := (Result[7] and $0F) or $40;
    Result[8] := (Result[8] and $3F) or $80;
  until not GuidIsZero(Result);
end;

function GuidOf(const Text: string): TPartitionGuid;
begin
  if not TextToGuid(Text, Result) then
    raise EConvertError.Create('not a GUID: ' + Text);
end;

initialization
  Randomize;
  RandomBytesSource := @RuntimeRandomBytes;
end.
