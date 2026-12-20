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
  The checksums of USB4 and Thunderbolt.

  - CRC-32C (Castagnoli, reflected polynomial 82F63B78h, starting at
    all ones and inverted at the end): the checksum that ends every
    control packet (USB4 specification 6.4.1, sent big-endian after the
    packet's last DWORD) and the one over a router's DROM data (from
    byte 13 on, stored little-endian at bytes 9-12).
  - CRC-8 (polynomial 07h, not reflected, starting at FFh): the check of
    the DROM's 8-byte UID (byte 0).

  Plain Pascal, host tested (make usb4-test).
}
unit Usb4.Checksums;

{$mode objfpc}
{$pointermath on}

interface

{ CRC-32C of ByteCount bytes at Data. }
function Crc32c(Data: PByte; ByteCount: PtrUInt): LongWord;
{ Continues a CRC-32C: State starts at $FFFFFFFF, the result is the
  final State inverted. }
function Crc32cUpdate(State: LongWord; Data: PByte; ByteCount: PtrUInt): LongWord;
{ The DROM UID's CRC-8. }
function DromCrc8(Data: PByte; ByteCount: PtrUInt): Byte;

implementation

const
  Crc32cPolynomial = $82F63B78;

var
  Crc32cTable: array[0..255] of LongWord;
  TableReady: Boolean = False;

procedure BuildTable;
var
  Index: LongWord;
  Bit: Integer;
  Value: LongWord;
begin
  for Index := 0 to 255 do
  begin
    Value := Index;
    for Bit := 0 to 7 do
      if (Value and 1) <> 0 then
        Value := (Value shr 1) xor Crc32cPolynomial
      else
        Value := Value shr 1;
    Crc32cTable[Index] := Value;
  end;
  TableReady := True;
end;

function Crc32cUpdate(State: LongWord; Data: PByte; ByteCount: PtrUInt): LongWord;
var
  Position: PtrUInt;
begin
  if not TableReady then
    BuildTable;
  Result := State;
  Position := 0;
  while Position < ByteCount do
  begin
    Result := Crc32cTable[(Result xor Data[Position]) and $FF] xor (Result shr 8);
    Inc(Position);
  end;
end;

function Crc32c(Data: PByte; ByteCount: PtrUInt): LongWord;
begin
  Result := not Crc32cUpdate($FFFFFFFF, Data, ByteCount);
end;

function DromCrc8(Data: PByte; ByteCount: PtrUInt): Byte;
var
  Position: PtrUInt;
  Bit: Integer;
  Value: Byte;
begin
  Value := $FF;
  Position := 0;
  while Position < ByteCount do
  begin
    Value := Value xor Data[Position];
    for Bit := 0 to 7 do
      if (Value and $80) <> 0 then
        Value := Byte((Value shl 1) xor $07)
      else
        Value := Byte(Value shl 1);
    Inc(Position);
  end;
  Result := Value;
end;

end.
