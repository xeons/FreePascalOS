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
  SHA-512 (FIPS 180-4) for the kernel: the hash under HMAC and HKDF
  (Cryptography.Hkdf), which derive the keys of encrypted files.
}
unit Cryptography.Sha512;

{$mode objfpc}
{$pointermath on}
{ The word arithmetic wraps by design. }
{$rangechecks off}
{$overflowchecks off}

interface

const
  Sha512DigestSize = 64;
  Sha512BlockSize = 128;

type
  TSha512Context = record
    State: array[0..7] of QWord;
    Block: array[0..Sha512BlockSize - 1] of Byte;
    Filled: LongWord;
    TotalBytes: QWord;
  end;

procedure StartSha512(out Context: TSha512Context);
procedure AddSha512(var Context: TSha512Context; Data: PByte; Count: PtrUInt);
{ The digest (64 bytes); the context is wiped. }
procedure FinishSha512(var Context: TSha512Context; Digest: PByte);

implementation

uses
  Runtime.Memory;

const
  InitialState: array[0..7] of QWord = (
    QWord($6a09e667f3bcc908), QWord($bb67ae8584caa73b), QWord($3c6ef372fe94f82b), QWord($a54ff53a5f1d36f1),
    QWord($510e527fade682d1), QWord($9b05688c2b3e6c1f), QWord($1f83d9abfb41bd6b), QWord($5be0cd19137e2179));

  RoundConstants: array[0..79] of QWord = (
    QWord($428a2f98d728ae22), QWord($7137449123ef65cd), QWord($b5c0fbcfec4d3b2f), QWord($e9b5dba58189dbbc),
    QWord($3956c25bf348b538), QWord($59f111f1b605d019), QWord($923f82a4af194f9b), QWord($ab1c5ed5da6d8118),
    QWord($d807aa98a3030242), QWord($12835b0145706fbe), QWord($243185be4ee4b28c), QWord($550c7dc3d5ffb4e2),
    QWord($72be5d74f27b896f), QWord($80deb1fe3b1696b1), QWord($9bdc06a725c71235), QWord($c19bf174cf692694),
    QWord($e49b69c19ef14ad2), QWord($efbe4786384f25e3), QWord($0fc19dc68b8cd5b5), QWord($240ca1cc77ac9c65),
    QWord($2de92c6f592b0275), QWord($4a7484aa6ea6e483), QWord($5cb0a9dcbd41fbd4), QWord($76f988da831153b5),
    QWord($983e5152ee66dfab), QWord($a831c66d2db43210), QWord($b00327c898fb213f), QWord($bf597fc7beef0ee4),
    QWord($c6e00bf33da88fc2), QWord($d5a79147930aa725), QWord($06ca6351e003826f), QWord($142929670a0e6e70),
    QWord($27b70a8546d22ffc), QWord($2e1b21385c26c926), QWord($4d2c6dfc5ac42aed), QWord($53380d139d95b3df),
    QWord($650a73548baf63de), QWord($766a0abb3c77b2a8), QWord($81c2c92e47edaee6), QWord($92722c851482353b),
    QWord($a2bfe8a14cf10364), QWord($a81a664bbc423001), QWord($c24b8b70d0f89791), QWord($c76c51a30654be30),
    QWord($d192e819d6ef5218), QWord($d69906245565a910), QWord($f40e35855771202a), QWord($106aa07032bbd1b8),
    QWord($19a4c116b8d2d0c8), QWord($1e376c085141ab53), QWord($2748774cdf8eeb99), QWord($34b0bcb5e19b48a8),
    QWord($391c0cb3c5c95a63), QWord($4ed8aa4ae3418acb), QWord($5b9cca4f7763e373), QWord($682e6ff3d6b2b8a3),
    QWord($748f82ee5defb2fc), QWord($78a5636f43172f60), QWord($84c87814a1f0ab72), QWord($8cc702081a6439ec),
    QWord($90befffa23631e28), QWord($a4506cebde82bde9), QWord($bef9a3f7b2c67915), QWord($c67178f2e372532b),
    QWord($ca273eceea26619c), QWord($d186b8c721c0c207), QWord($eada7dd6cde0eb1e), QWord($f57d4f7fee6ed178),
    QWord($06f067aa72176fba), QWord($0a637dc5a2c898a6), QWord($113f9804bef90dae), QWord($1b710b35131c471b),
    QWord($28db77f523047d84), QWord($32caab7b40c72493), QWord($3c9ebe0a15c9bebc), QWord($431d67c49c100d4c),
    QWord($4cc5d4becb3e42b6), QWord($597f299cfc657e2a), QWord($5fcb6fab3ad6faec), QWord($6c44198c4a475817));

function RotateRight(Value: QWord; Count: Integer): QWord; inline;
begin
  Result := (Value shr Count) or (Value shl (64 - Count));
end;

function LoadBigEndian(Bytes: PByte): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to 7 do
    Result := (Result shl 8) or Bytes[Index];
end;

procedure StoreBigEndian(Bytes: PByte; Value: QWord);
var
  Index: Integer;
begin
  for Index := 7 downto 0 do
  begin
    Bytes[Index] := Byte(Value);
    Value := Value shr 8;
  end;
end;

procedure Compress(var Context: TSha512Context; Block: PByte);
var
  Words: array[0..79] of QWord;
  A, B, C, D, E, F, G, H: QWord;
  First, Second: QWord;
  Round: Integer;
begin
  for Round := 0 to 15 do
    Words[Round] := LoadBigEndian(Block + Round * 8);
  for Round := 16 to 79 do
    Words[Round] := Words[Round - 16] + Words[Round - 7] +
      (RotateRight(Words[Round - 15], 1) xor RotateRight(Words[Round - 15], 8) xor (Words[Round - 15] shr 7)) +
      (RotateRight(Words[Round - 2], 19) xor RotateRight(Words[Round - 2], 61) xor (Words[Round - 2] shr 6));
  A := Context.State[0];
  B := Context.State[1];
  C := Context.State[2];
  D := Context.State[3];
  E := Context.State[4];
  F := Context.State[5];
  G := Context.State[6];
  H := Context.State[7];
  for Round := 0 to 79 do
  begin
    First := H + (RotateRight(E, 14) xor RotateRight(E, 18) xor RotateRight(E, 41)) +
      ((E and F) xor ((not E) and G)) + RoundConstants[Round] + Words[Round];
    Second := (RotateRight(A, 28) xor RotateRight(A, 34) xor RotateRight(A, 39)) +
      ((A and B) xor (A and C) xor (B and C));
    H := G;
    G := F;
    F := E;
    E := D + First;
    D := C;
    C := B;
    B := A;
    A := First + Second;
  end;
  Inc(Context.State[0], A);
  Inc(Context.State[1], B);
  Inc(Context.State[2], C);
  Inc(Context.State[3], D);
  Inc(Context.State[4], E);
  Inc(Context.State[5], F);
  Inc(Context.State[6], G);
  Inc(Context.State[7], H);
  FillMemory(@Words[0], SizeOf(Words), 0);
end;

procedure StartSha512(out Context: TSha512Context);
var
  Index: Integer;
begin
  FillMemory(@Context, SizeOf(Context), 0);
  for Index := 0 to 7 do
    Context.State[Index] := InitialState[Index];
end;

procedure AddSha512(var Context: TSha512Context; Data: PByte; Count: PtrUInt);
var
  Taken: PtrUInt;
begin
  Inc(Context.TotalBytes, Count);
  while Count > 0 do
  begin
    Taken := Sha512BlockSize - Context.Filled;
    if Taken > Count then
      Taken := Count;
    CopyMemory(@Context.Block[Context.Filled], Data, Taken);
    Inc(Context.Filled, Taken);
    Inc(Data, Taken);
    Dec(Count, Taken);
    if Context.Filled = Sha512BlockSize then
    begin
      Compress(Context, @Context.Block[0]);
      Context.Filled := 0;
    end;
  end;
end;

procedure FinishSha512(var Context: TSha512Context; Digest: PByte);
var
  BitCount: QWord;
  Index: Integer;
begin
  BitCount := Context.TotalBytes * 8;
  Context.Block[Context.Filled] := $80;
  Inc(Context.Filled);
  if Context.Filled > Sha512BlockSize - 16 then
  begin
    FillMemory(@Context.Block[Context.Filled], Sha512BlockSize - Context.Filled, 0);
    Compress(Context, @Context.Block[0]);
    Context.Filled := 0;
  end;
  FillMemory(@Context.Block[Context.Filled], Sha512BlockSize - Context.Filled, 0);
  { The length in bits, 128 bits big endian (the high half is zero). }
  StoreBigEndian(@Context.Block[Sha512BlockSize - 8], BitCount);
  StoreBigEndian(@Context.Block[Sha512BlockSize - 16], Context.TotalBytes shr 61);
  Compress(Context, @Context.Block[0]);
  for Index := 0 to 7 do
    StoreBigEndian(Digest + Index * 8, Context.State[Index]);
  FillMemory(@Context, SizeOf(Context), 0);
end;

end.
