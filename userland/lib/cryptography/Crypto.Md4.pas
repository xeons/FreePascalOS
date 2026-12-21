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
  MD4 (RFC 1320), written from the RFC. Broken as a hash; it is here
  only because MS-CHAPv2 (RFC 2759, EAP-PEAP and EAP-TTLS inner
  authentication) makes the NT password hash with it.
}
unit Crypto.Md4;

{$mode objfpc}
{$pointermath on}

interface

type
  TMd4Digest = array[0..15] of Byte;

procedure ComputeMd4(Data: PByte; Length: PtrUInt; out Digest: TMd4Digest);

implementation

function RotateLeft(Value: LongWord; Count: Integer): LongWord; inline;
begin
  Result := (Value shl Count) or (Value shr (32 - Count));
end;

{$push}{$Q-}{$R-} { MD4 adds modulo 2^32 }
procedure Compress(var State: array of LongWord; Block: PByte);
const
  Order2: array[0..15] of Byte = (0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15);
  Order3: array[0..15] of Byte = (0, 8, 4, 12, 2, 10, 6, 14, 1, 9, 5, 13, 3, 11, 7, 15);
  Shift1: array[0..3] of Byte = (3, 7, 11, 19);
  Shift2: array[0..3] of Byte = (3, 5, 9, 13);
  Shift3: array[0..3] of Byte = (3, 9, 11, 15);
var
  X: array[0..15] of LongWord;
  A, B, C, D, T: LongWord;
  Index: Integer;
begin
  for Index := 0 to 15 do
    X[Index] := LongWord(Block[4 * Index]) or (LongWord(Block[4 * Index + 1]) shl 8) or
      (LongWord(Block[4 * Index + 2]) shl 16) or (LongWord(Block[4 * Index + 3]) shl 24);
  A := State[0];
  B := State[1];
  C := State[2];
  D := State[3];
  for Index := 0 to 15 do
  begin
    T := RotateLeft(A + ((B and C) or (not B and D)) + X[Index], Shift1[Index mod 4]);
    A := D; D := C; C := B; B := T;
  end;
  for Index := 0 to 15 do
  begin
    T := RotateLeft(A + ((B and C) or (B and D) or (C and D)) + X[Order2[Index]] + $5A827999, Shift2[Index mod 4]);
    A := D; D := C; C := B; B := T;
  end;
  for Index := 0 to 15 do
  begin
    T := RotateLeft(A + (B xor C xor D) + X[Order3[Index]] + $6ED9EBA1, Shift3[Index mod 4]);
    A := D; D := C; C := B; B := T;
  end;
  State[0] := State[0] + A;
  State[1] := State[1] + B;
  State[2] := State[2] + C;
  State[3] := State[3] + D;
end;
{$pop}

procedure ComputeMd4(Data: PByte; Length: PtrUInt; out Digest: TMd4Digest);
var
  State: array[0..3] of LongWord = ($67452301, $EFCDAB89, $98BADCFE, $10325476);
  Block: array[0..127] of Byte;
  Done, Remaining, Index, Count: PtrUInt;
  Bits: QWord;
begin
  State[0] := $67452301;
  State[1] := $EFCDAB89;
  State[2] := $98BADCFE;
  State[3] := $10325476;
  Done := 0;
  while Length - Done >= 64 do
  begin
    Compress(State, Data + Done);
    Inc(Done, 64);
  end;
  Remaining := Length - Done;
  FillChar(Block, SizeOf(Block), 0);
  if Remaining > 0 then
    Move(Data[Done], Block[0], Remaining);
  Block[Remaining] := $80;
  if Remaining < 56 then
    Count := 64
  else
    Count := 128;
  Bits := QWord(Length) * 8;
  for Index := 0 to 7 do
    Block[Count - 8 + Index] := Byte(Bits shr (8 * Index));
  Compress(State, @Block[0]);
  if Count = 128 then
    Compress(State, @Block[64]);
  for Index := 0 to 15 do
    Digest[Index] := Byte(State[Index div 4] shr (8 * (Index mod 4)));
end;

end.
