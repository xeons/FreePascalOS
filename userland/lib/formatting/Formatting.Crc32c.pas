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
  CRC-32C (Castagnoli, reflected polynomial $82F63B78) as ext4's
  metadata checksums and its journal use it: the register is seeded
  with a value (often $FFFFFFFF) and handed on without the final
  inversion, so one checksum can carry on from another.
}
unit Formatting.Crc32c;

{$mode objfpc}{$H+}
{$pointermath on}

interface

{ The register after Data[0 .. Count - 1], starting from Seed. }
function Crc32cContinue(Seed: LongWord; Data: PByte; Count: SizeUInt): LongWord;
{ The same over the four little endian bytes of Value. }
function Crc32cContinueLittle32(Seed: LongWord; Value: LongWord): LongWord;

implementation

var
  Table: array[0..255] of LongWord;
  TableIsReady: Boolean;

procedure PrepareTable;
var
  Index, Bit: Integer;
  Value: LongWord;
begin
  for Index := 0 to 255 do
  begin
    Value := LongWord(Index);
    for Bit := 1 to 8 do
      if (Value and 1) <> 0 then
        Value := (Value shr 1) xor $82F63B78
      else
        Value := Value shr 1;
    Table[Index] := Value;
  end;
  TableIsReady := True;
end;

function Crc32cContinue(Seed: LongWord; Data: PByte; Count: SizeUInt): LongWord;
var
  Index: SizeUInt;
begin
  if not TableIsReady then
    PrepareTable;
  Result := Seed;
  Index := 0;
  while Index < Count do
  begin
    Result := Table[(Result xor Data[Index]) and $FF] xor (Result shr 8);
    Inc(Index);
  end;
end;

function Crc32cContinueLittle32(Seed: LongWord; Value: LongWord): LongWord;
var
  Bytes: array[0..3] of Byte;
begin
  Bytes[0] := Byte(Value);
  Bytes[1] := Byte(Value shr 8);
  Bytes[2] := Byte(Value shr 16);
  Bytes[3] := Byte(Value shr 24);
  Result := Crc32cContinue(Seed, @Bytes[0], 4);
end;

end.
