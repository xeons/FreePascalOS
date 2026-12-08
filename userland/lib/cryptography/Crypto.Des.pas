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
  Single DES encryption of one block (FIPS 46-3), written from the
  standard, bit by bit through its tables. Broken as a cipher; it is
  here only for MS-CHAPv2's challenge response (RFC 2759), which splits
  the NT password hash into three 7-byte DES keys.
}
unit Crypto.Des;

{$mode objfpc}
{$pointermath on}

interface

{ Encrypts the 8-byte block Input with the 8-byte key (parity bits
  ignored). }
procedure DesEncryptBlock(Key, Input, Output: PByte);
{ The same with a 7-byte key, spread over 8 bytes as MS-CHAP does. }
procedure DesEncryptWith7ByteKey(Key, Input, Output: PByte);

implementation

const
  InitialPermutation: array[0..63] of Byte = (
    58, 50, 42, 34, 26, 18, 10, 2, 60, 52, 44, 36, 28, 20, 12, 4,
    62, 54, 46, 38, 30, 22, 14, 6, 64, 56, 48, 40, 32, 24, 16, 8,
    57, 49, 41, 33, 25, 17, 9, 1, 59, 51, 43, 35, 27, 19, 11, 3,
    61, 53, 45, 37, 29, 21, 13, 5, 63, 55, 47, 39, 31, 23, 15, 7);
  FinalPermutation: array[0..63] of Byte = (
    40, 8, 48, 16, 56, 24, 64, 32, 39, 7, 47, 15, 55, 23, 63, 31,
    38, 6, 46, 14, 54, 22, 62, 30, 37, 5, 45, 13, 53, 21, 61, 29,
    36, 4, 44, 12, 52, 20, 60, 28, 35, 3, 43, 11, 51, 19, 59, 27,
    34, 2, 42, 10, 50, 18, 58, 26, 33, 1, 41, 9, 49, 17, 57, 25);
  Expansion: array[0..47] of Byte = (
    32, 1, 2, 3, 4, 5, 4, 5, 6, 7, 8, 9, 8, 9, 10, 11, 12, 13, 12, 13, 14, 15, 16, 17,
    16, 17, 18, 19, 20, 21, 20, 21, 22, 23, 24, 25, 24, 25, 26, 27, 28, 29, 28, 29, 30, 31, 32, 1);
  Permutation: array[0..31] of Byte = (
    16, 7, 20, 21, 29, 12, 28, 17, 1, 15, 23, 26, 5, 18, 31, 10,
    2, 8, 24, 14, 32, 27, 3, 9, 19, 13, 30, 6, 22, 11, 4, 25);
  PermutedChoice1: array[0..55] of Byte = (
    57, 49, 41, 33, 25, 17, 9, 1, 58, 50, 42, 34, 26, 18,
    10, 2, 59, 51, 43, 35, 27, 19, 11, 3, 60, 52, 44, 36,
    63, 55, 47, 39, 31, 23, 15, 7, 62, 54, 46, 38, 30, 22,
    14, 6, 61, 53, 45, 37, 29, 21, 13, 5, 28, 20, 12, 4);
  PermutedChoice2: array[0..47] of Byte = (
    14, 17, 11, 24, 1, 5, 3, 28, 15, 6, 21, 10, 23, 19, 12, 4, 26, 8, 16, 7, 27, 20, 13, 2,
    41, 52, 31, 37, 47, 55, 30, 40, 51, 45, 33, 48, 44, 49, 39, 56, 34, 53, 46, 42, 50, 36, 29, 32);
  Rotations: array[0..15] of Byte = (1, 1, 2, 2, 2, 2, 2, 2, 1, 2, 2, 2, 2, 2, 2, 1);
  SBoxes: array[0..7, 0..63] of Byte = (
    (14, 4, 13, 1, 2, 15, 11, 8, 3, 10, 6, 12, 5, 9, 0, 7, 0, 15, 7, 4, 14, 2, 13, 1, 10, 6, 12, 11, 9, 5, 3, 8,
     4, 1, 14, 8, 13, 6, 2, 11, 15, 12, 9, 7, 3, 10, 5, 0, 15, 12, 8, 2, 4, 9, 1, 7, 5, 11, 3, 14, 10, 0, 6, 13),
    (15, 1, 8, 14, 6, 11, 3, 4, 9, 7, 2, 13, 12, 0, 5, 10, 3, 13, 4, 7, 15, 2, 8, 14, 12, 0, 1, 10, 6, 9, 11, 5,
     0, 14, 7, 11, 10, 4, 13, 1, 5, 8, 12, 6, 9, 3, 2, 15, 13, 8, 10, 1, 3, 15, 4, 2, 11, 6, 7, 12, 0, 5, 14, 9),
    (10, 0, 9, 14, 6, 3, 15, 5, 1, 13, 12, 7, 11, 4, 2, 8, 13, 7, 0, 9, 3, 4, 6, 10, 2, 8, 5, 14, 12, 11, 15, 1,
     13, 6, 4, 9, 8, 15, 3, 0, 11, 1, 2, 12, 5, 10, 14, 7, 1, 10, 13, 0, 6, 9, 8, 7, 4, 15, 14, 3, 11, 5, 2, 12),
    (7, 13, 14, 3, 0, 6, 9, 10, 1, 2, 8, 5, 11, 12, 4, 15, 13, 8, 11, 5, 6, 15, 0, 3, 4, 7, 2, 12, 1, 10, 14, 9,
     10, 6, 9, 0, 12, 11, 7, 13, 15, 1, 3, 14, 5, 2, 8, 4, 3, 15, 0, 6, 10, 1, 13, 8, 9, 4, 5, 11, 12, 7, 2, 14),
    (2, 12, 4, 1, 7, 10, 11, 6, 8, 5, 3, 15, 13, 0, 14, 9, 14, 11, 2, 12, 4, 7, 13, 1, 5, 0, 15, 10, 3, 9, 8, 6,
     4, 2, 1, 11, 10, 13, 7, 8, 15, 9, 12, 5, 6, 3, 0, 14, 11, 8, 12, 7, 1, 14, 2, 13, 6, 15, 0, 9, 10, 4, 5, 3),
    (12, 1, 10, 15, 9, 2, 6, 8, 0, 13, 3, 4, 14, 7, 5, 11, 10, 15, 4, 2, 7, 12, 9, 5, 6, 1, 13, 14, 0, 11, 3, 8,
     9, 14, 15, 5, 2, 8, 12, 3, 7, 0, 4, 10, 1, 13, 11, 6, 4, 3, 2, 12, 9, 5, 15, 10, 11, 14, 1, 7, 6, 0, 8, 13),
    (4, 11, 2, 14, 15, 0, 8, 13, 3, 12, 9, 7, 5, 10, 6, 1, 13, 0, 11, 7, 4, 9, 1, 10, 14, 3, 5, 12, 2, 15, 8, 6,
     1, 4, 11, 13, 12, 3, 7, 14, 10, 15, 6, 8, 0, 5, 9, 2, 6, 11, 13, 8, 1, 4, 10, 7, 9, 5, 0, 15, 14, 2, 3, 12),
    (13, 2, 8, 4, 6, 15, 11, 1, 10, 9, 3, 14, 5, 0, 12, 7, 1, 15, 13, 8, 10, 3, 7, 4, 12, 5, 6, 11, 0, 14, 9, 2,
     7, 11, 4, 1, 9, 12, 14, 2, 0, 6, 10, 13, 15, 3, 5, 8, 2, 1, 14, 7, 4, 10, 8, 13, 15, 12, 9, 0, 3, 5, 6, 11));

{ Bit Position (1-based, from the most significant) of a big-endian
  bit string. }
function GetBit(Bits: PByte; Position: Integer): Byte; inline;
begin
  Result := (Bits[(Position - 1) div 8] shr (7 - (Position - 1) mod 8)) and 1;
end;

procedure SetBit(Bits: PByte; Position: Integer; Value: Byte); inline;
var
  Mask: Byte;
begin
  Mask := $80 shr ((Position - 1) mod 8);
  if Value <> 0 then
    Bits[(Position - 1) div 8] := Bits[(Position - 1) div 8] or Mask
  else
    Bits[(Position - 1) div 8] := Bits[(Position - 1) div 8] and not Mask;
end;

procedure Permute(Source: PByte; Destination: PByte; const Table: array of Byte);
var
  Index: Integer;
begin
  FillChar(Destination^, (Length(Table) + 7) div 8, 0);
  for Index := 0 to High(Table) do
    SetBit(Destination, Index + 1, GetBit(Source, Table[Index]));
end;

procedure DesEncryptBlock(Key, Input, Output: PByte);
var
  CD: array[0..6] of Byte;
  Subkeys: array[0..15, 0..5] of Byte;
  Block, Swapped: array[0..7] of Byte;
  Expanded: array[0..5] of Byte;
  SOutput, FOutput: array[0..3] of Byte;
  C, D, Mask: LongWord;
  Round, Box, Index, Row, Column, Value, Bit: Integer;
  Left, Right: array[0..3] of Byte;
begin
  Permute(Key, @CD[0], PermutedChoice1);
  C := 0;
  D := 0;
  for Index := 1 to 28 do
  begin
    C := (C shl 1) or GetBit(@CD[0], Index);
    D := (D shl 1) or GetBit(@CD[0], Index + 28);
  end;
  Mask := (1 shl 28) - 1;
  for Round := 0 to 15 do
  begin
    for Index := 1 to Rotations[Round] do
    begin
      C := ((C shl 1) or (C shr 27)) and Mask;
      D := ((D shl 1) or (D shr 27)) and Mask;
    end;
    for Index := 1 to 28 do
    begin
      SetBit(@CD[0], Index, (C shr (28 - Index)) and 1);
      SetBit(@CD[0], Index + 28, (D shr (28 - Index)) and 1);
    end;
    Permute(@CD[0], @Subkeys[Round, 0], PermutedChoice2);
  end;
  Permute(Input, @Block[0], InitialPermutation);
  Move(Block[0], Left[0], 4);
  Move(Block[4], Right[0], 4);
  for Round := 0 to 15 do
  begin
    Permute(@Right[0], @Expanded[0], Expansion);
    for Index := 0 to 5 do
      Expanded[Index] := Expanded[Index] xor Subkeys[Round, Index];
    FillChar(SOutput, SizeOf(SOutput), 0);
    for Box := 0 to 7 do
    begin
      Value := 0;
      for Bit := 1 to 6 do
        Value := (Value shl 1) or GetBit(@Expanded[0], 6 * Box + Bit);
      Row := ((Value shr 4) and 2) or (Value and 1);
      Column := (Value shr 1) and $F;
      Value := SBoxes[Box, 16 * Row + Column];
      for Bit := 1 to 4 do
        SetBit(@SOutput[0], 4 * Box + Bit, (Value shr (4 - Bit)) and 1);
    end;
    Permute(@SOutput[0], @FOutput[0], Permutation);
    for Index := 0 to 3 do
    begin
      Value := Left[Index] xor FOutput[Index];
      Left[Index] := Right[Index];
      Right[Index] := Value;
    end;
  end;
  { The halves swap once more before the final permutation. }
  Move(Right[0], Swapped[0], 4);
  Move(Left[0], Swapped[4], 4);
  Permute(@Swapped[0], Output, FinalPermutation);
end;

procedure DesEncryptWith7ByteKey(Key, Input, Output: PByte);
var
  Expanded: array[0..7] of Byte;
  Index: Integer;
  Bits: QWord;
begin
  Bits := 0;
  for Index := 0 to 6 do
    Bits := (Bits shl 8) or Key[Index];
  for Index := 0 to 7 do
    Expanded[Index] := Byte(((Bits shr (49 - 7 * Index)) and $7F) shl 1);
  DesEncryptBlock(@Expanded[0], Input, Output);
end;

end.
