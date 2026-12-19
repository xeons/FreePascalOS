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
  Random identifiers for new file systems: UUIDs (version 4, RFC 9562)
  for ext4 and its journal, the 32-bit serial numbers of FAT and exFAT,
  and the seeds ext4 hashes directory names with. The bytes come from
  /dev/urandom, the kernel's random source; making a file system fails
  rather than repeat an identifier when it cannot be read.

  A UUID is kept as the 16 bytes ext4 stores (in the order it is
  written as text).
}
unit Formatting.Identifiers;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  TVolumeUuid = array[0..15] of Byte;

procedure FillRandom(var Buffer; Count: SizeUInt);
function NewVolumeUuid: TVolumeUuid;
function NewVolumeSerial: LongWord;
{ xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx }
function UuidToText(const Uuid: TVolumeUuid): string;
{ XXXX-XXXX, as FAT and exFAT serials are shown. }
function SerialToText(Serial: LongWord): string;
function ParseUuid(const Text: string; out Uuid: TVolumeUuid): Boolean;

implementation

uses
  Formatting.Targets;

const
  RandomSource = '/dev/urandom';

procedure FillRandom(var Buffer; Count: SizeUInt);
var
  Handle: THandle;
  Done: LongInt;
  Position: PByte;
begin
  if Count = 0 then
    Exit;
  Handle := FileOpen(RandomSource, fmOpenRead);
  if Handle = THandle(-1) then
    raise EFormatError.Create(RandomSource + ' cannot be read: no random identifiers');
  try
    Position := @Buffer;
    while Count > 0 do
    begin
      Done := FileRead(Handle, Position^, Count);
      if Done <= 0 then
        raise EFormatError.Create(RandomSource + ' cannot be read: no random identifiers');
      Inc(Position, Done);
      Dec(Count, Done);
    end;
  finally
    FileClose(Handle);
  end;
end;

function NewVolumeUuid: TVolumeUuid;
begin
  FillRandom(Result, SizeOf(Result));
  { Version 4, variant 10xx. }
  Result[6] := (Result[6] and $0F) or $40;
  Result[8] := (Result[8] and $3F) or $80;
end;

function NewVolumeSerial: LongWord;
begin
  repeat
    FillRandom(Result, SizeOf(Result));
  until Result <> 0;
end;

function UuidToText(const Uuid: TVolumeUuid): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 15 do
  begin
    if Index in [4, 6, 8, 10] then
      Result := Result + '-';
    Result := Result + LowerCase(IntToHex(Uuid[Index], 2));
  end;
end;

function SerialToText(Serial: LongWord): string;
begin
  Result := IntToHex(Serial shr 16, 4) + '-' + IntToHex(Serial and $FFFF, 4);
end;

function ParseUuid(const Text: string; out Uuid: TVolumeUuid): Boolean;
var
  Digits: string;
  Index, Value: Integer;
begin
  FillChar(Uuid, SizeOf(Uuid), 0);
  Digits := StringReplace(Text, '-', '', [rfReplaceAll]);
  if Length(Digits) <> 32 then
    Exit(False);
  for Index := 0 to 15 do
  begin
    if not TryStrToInt('$' + Copy(Digits, Index * 2 + 1, 2), Value) then
      Exit(False);
    Uuid[Index] := Byte(Value);
  end;
  Result := True;
end;

end.
