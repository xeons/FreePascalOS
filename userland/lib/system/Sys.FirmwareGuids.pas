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
  GUIDs and byte strings as UEFI keeps them, for Sys.FirmwareVariables
  and Sys.LoadOptions: a GUID is 16 bytes in the firmware's order (the
  first three fields little endian), written as text in the usual
  8-4-4-4-12 form.
}
unit Sys.FirmwareGuids;

{$mode objfpc}{$H+}

interface

type
  TFirmwareGuid = array[0..15] of Byte;
  TFirmwareData = array of Byte;

const
  { 8BE4DF61-93CA-11D2-AA0D-00E098032B8C: Boot####, BootOrder,
    BootCurrent, BootNext, Timeout, ... }
  GlobalVariableGuid: TFirmwareGuid = ($61, $DF, $E4, $8B, $CA, $93, $D2, $11,
    $AA, $0D, $00, $E0, $98, $03, $2B, $8C);

{ 8BE4DF61-93CA-11D2-AA0D-00E098032B8C }
function FirmwareGuidToText(const Guid: TFirmwareGuid): string;
function ParseFirmwareGuid(const Text: string; out Guid: TFirmwareGuid): Boolean;
function FirmwareGuidsEqual(const First, Second: TFirmwareGuid): Boolean;

implementation

const
  HexDigits: array[0..15] of Char = '0123456789ABCDEF';

function FirmwareGuidToText(const Guid: TFirmwareGuid): string;
const
  { Data1, Data2 and Data3 are little endian, Data4 is bytes. }
  Order: array[0..15] of Byte = (3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15);
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 15 do
  begin
    if Index in [4, 6, 8, 10] then
      Result := Result + '-';
    Result := Result + HexDigits[Guid[Order[Index]] shr 4] + HexDigits[Guid[Order[Index]] and 15];
  end;
end;

function ParseFirmwareGuid(const Text: string; out Guid: TFirmwareGuid): Boolean;
const
  Order: array[0..15] of Byte = (3, 2, 1, 0, 5, 4, 7, 6, 8, 9, 10, 11, 12, 13, 14, 15);
var
  Digits: string;
  Index, Digit, Value: Integer;
  Character: Char;
begin
  FillChar(Guid, SizeOf(Guid), 0);
  Digits := '';
  for Index := 1 to Length(Text) do
    if Text[Index] <> '-' then
      Digits := Digits + Text[Index];
  if (Length(Digits) <> 32) or (Length(Text) <> 36) then
    Exit(False);
  for Index := 0 to 15 do
  begin
    Value := 0;
    for Digit := 1 to 2 do
    begin
      Character := UpCase(Digits[2 * Index + Digit]);
      case Character of
        '0'..'9': Value := Value * 16 + Ord(Character) - Ord('0');
        'A'..'F': Value := Value * 16 + Ord(Character) - Ord('A') + 10;
      else
        Exit(False);
      end;
    end;
    Guid[Order[Index]] := Byte(Value);
  end;
  Result := True;
end;

function FirmwareGuidsEqual(const First, Second: TFirmwareGuid): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 15 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

end.
