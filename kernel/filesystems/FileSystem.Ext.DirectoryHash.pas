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
  The name hashes of ext3/ext4 indexed (htree) directories.

  An indexed directory sorts its names by a 32-bit hash; the index maps
  hash ranges to the blocks holding those names. The hash is one of:

    legacy     a simple multiply-and-add over the bytes
    half MD4   three rounds of MD4 over 32-byte pieces of the name
    TEA        16 rounds of the Tiny Encryption Algorithm per 16 bytes
    SipHash    SipHash-2-4 with a per-directory key (encrypted and
               case-folded directories)

  Each of the first three comes in a "signed" and an "unsigned" form:
  the bytes of the name are taken as signed or unsigned chars (the
  superblock's flags say which the volume was made with). The volume's
  hash seed (four words, all zero meaning the MD4 starting values)
  starts half MD4 and TEA. The lowest bit of every hash is cleared: the
  index uses it to mark a block that continues the hash of the one
  before it.
}
unit FileSystem.Ext.DirectoryHash;

{$mode objfpc}
{$pointermath on}

interface

const
  DirectoryHashLegacy = 0;
  DirectoryHashHalfMd4 = 1;
  DirectoryHashTea = 2;
  DirectoryHashLegacyUnsigned = 3;
  DirectoryHashHalfMd4Unsigned = 4;
  DirectoryHashTeaUnsigned = 5;
  DirectoryHashSip = 6;
  { Unsigned forms are the signed ones plus this. }
  DirectoryHashUnsignedOffset = 3;

type
  TDirectoryHashSeed = array[0..3] of LongWord;

  { The SipHash key of an encrypted, case-folded directory. }
  TDirectorySipKey = array[0..15] of Byte;

{ The hash of Name (Length bytes) with hash Version; False for an
  unknown version, or SipHash without a key (SipKey nil). }
function ComputeDirectoryHash(Version: Byte; constref Seed: TDirectoryHashSeed; SipKey: PByte;
  Name: PByte; Length: LongWord; out Hash, MinorHash: LongWord): Boolean;

{ SipHash-2-4 of Data with a 16-byte key. }
function SipHash24(Key: PByte; Data: PByte; Length: LongWord): QWord;

implementation

const
  { The MD4 starting values, used when the volume's seed is all zero. }
  DefaultSeed: TDirectoryHashSeed = ($67452301, $EFCDAB89, $98BADCFE, $10325476);
  { The largest hash: the index marks the end with it, so a name never
    hashes to it. }
  EndOfIndexHash = LongWord($7FFFFFFF);

{$push}{$Q-}{$R-} { the hashes compute modulo 2^32 }

function RotateLeft(Value: LongWord; Count: Byte): LongWord; inline;
begin
  Result := (Value shl Count) or (Value shr (32 - Count));
end;

{ A byte of the name as the hash sees it: sign extended in the signed
  forms. }
function NameByte(Name: PByte; Index: LongWord; IsSigned: Boolean): LongWord; inline;
begin
  if IsSigned then
    Result := LongWord(LongInt(ShortInt(Name[Index])))
  else
    Result := Name[Index];
end;

function LegacyHash(Name: PByte; Length: LongWord; IsSigned: Boolean): LongWord;
var
  Hash: LongWord;
  Previous: LongWord;
  Older: LongWord;
  Index: LongWord;
begin
  Previous := $12A3FE2D;
  Older := $37ABE8F9;
  Index := 0;
  while Index < Length do
  begin
    Hash := Older + (Previous xor (NameByte(Name, Index, IsSigned) * 7152373));
    if (Hash and $80000000) <> 0 then
      Hash := Hash - $7FFFFFFF;
    Older := Previous;
    Previous := Hash;
    Inc(Index);
  end;
  Result := Previous shl 1;
end;

{ Packs up to WordCount * 4 bytes of the name into words, four bytes a
  word with the first in the highest position; what the name does not
  fill is padding made of its length. }
procedure PackNameWords(Name: PByte; Length: LongWord; IsSigned: Boolean; Words: PLongWord;
  WordCount: LongWord);
var
  Padding: LongWord;
  Value: LongWord;
  Index: LongWord;
  Filled: LongWord;
begin
  Padding := Length or (Length shl 8);
  Padding := Padding or (Padding shl 16);
  Value := Padding;
  if Length > WordCount * 4 then
    Length := WordCount * 4;
  Filled := 0;
  Index := 0;
  while Index < Length do
  begin
    Value := NameByte(Name, Index, IsSigned) + (Value shl 8);
    if (Index mod 4) = 3 then
    begin
      Words[Filled] := Value;
      Inc(Filled);
      Value := Padding;
    end;
    Inc(Index);
  end;
  if Filled < WordCount then
  begin
    Words[Filled] := Value;
    Inc(Filled);
  end;
  while Filled < WordCount do
  begin
    Words[Filled] := Padding;
    Inc(Filled);
  end;
end;

function Md4Select(X, Y, Z: LongWord): LongWord; inline;
begin
  Result := Z xor (X and (Y xor Z));
end;

function Md4Majority(X, Y, Z: LongWord): LongWord; inline;
begin
  Result := (X and Y) + ((X xor Y) and Z);
end;

function Md4Parity(X, Y, Z: LongWord): LongWord; inline;
begin
  Result := X xor Y xor Z;
end;

{ MD4's three rounds over eight words instead of sixteen. }
procedure HalfMd4Transform(var State: TDirectoryHashSeed; const Words: array of LongWord);
const
  RoundTwo = LongWord($5A827999);
  RoundThree = LongWord($6ED9EBA1);
  FirstOrder: array[0..7] of Byte = (0, 1, 2, 3, 4, 5, 6, 7);
  FirstShifts: array[0..3] of Byte = (3, 7, 11, 19);
  SecondOrder: array[0..7] of Byte = (1, 3, 5, 7, 0, 2, 4, 6);
  SecondShifts: array[0..3] of Byte = (3, 5, 9, 13);
  ThirdOrder: array[0..7] of Byte = (3, 7, 2, 6, 1, 5, 0, 4);
  ThirdShifts: array[0..3] of Byte = (3, 9, 11, 15);
var
  Registers: array[0..3] of LongWord;
  Step: Integer;
  Target: Integer;
  B, C, D: LongWord;
begin
  Registers[0] := State[0];
  Registers[1] := State[1];
  Registers[2] := State[2];
  Registers[3] := State[3];
  { Each step updates a, d, c, b in turn, with the other three (in the
    order after it) as the function's arguments. }
  for Step := 0 to 23 do
  begin
    Target := (4 - (Step mod 4)) mod 4;
    B := Registers[(Target + 1) mod 4];
    C := Registers[(Target + 2) mod 4];
    D := Registers[(Target + 3) mod 4];
    case Step div 8 of
      0: Registers[Target] := RotateLeft(Registers[Target] + Md4Select(B, C, D) +
           Words[FirstOrder[Step mod 8]], FirstShifts[Step mod 4]);
      1: Registers[Target] := RotateLeft(Registers[Target] + Md4Majority(B, C, D) +
           Words[SecondOrder[Step mod 8]] + RoundTwo, SecondShifts[Step mod 4]);
    else
      Registers[Target] := RotateLeft(Registers[Target] + Md4Parity(B, C, D) +
        Words[ThirdOrder[Step mod 8]] + RoundThree, ThirdShifts[Step mod 4]);
    end;
  end;
  State[0] := State[0] + Registers[0];
  State[1] := State[1] + Registers[1];
  State[2] := State[2] + Registers[2];
  State[3] := State[3] + Registers[3];
end;

procedure TeaTransform(var State: TDirectoryHashSeed; const Words: array of LongWord);
const
  Delta = LongWord($9E3779B9);
var
  Sum: LongWord;
  First, Second: LongWord;
  Round: Integer;
begin
  Sum := 0;
  First := State[0];
  Second := State[1];
  for Round := 1 to 16 do
  begin
    Sum := Sum + Delta;
    First := First + (((Second shl 4) + Words[0]) xor (Second + Sum) xor ((Second shr 5) + Words[1]));
    Second := Second + (((First shl 4) + Words[2]) xor (First + Sum) xor ((First shr 5) + Words[3]));
  end;
  State[0] := State[0] + First;
  State[1] := State[1] + Second;
end;

function SeedIsZero(constref Seed: TDirectoryHashSeed): Boolean;
begin
  Result := (Seed[0] or Seed[1] or Seed[2] or Seed[3]) = 0;
end;

procedure HashHalfMd4(var State: TDirectoryHashSeed; Name: PByte; Length: LongWord; IsSigned: Boolean);
var
  Words: array[0..7] of LongWord;
begin
  repeat
    PackNameWords(Name, Length, IsSigned, @Words[0], 8);
    HalfMd4Transform(State, Words);
    if Length <= 32 then
      Break;
    Length := Length - 32;
    Name := Name + 32;
  until False;
end;

procedure HashTea(var State: TDirectoryHashSeed; Name: PByte; Length: LongWord; IsSigned: Boolean);
var
  Words: array[0..3] of LongWord;
begin
  repeat
    PackNameWords(Name, Length, IsSigned, @Words[0], 4);
    TeaTransform(State, Words);
    if Length <= 16 then
      Break;
    Length := Length - 16;
    Name := Name + 16;
  until False;
end;

function LoadLittleEndian64(Data: PByte): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 7 downto 0 do
    Result := (Result shl 8) or Data[Index];
end;

function RotateLeft64(Value: QWord; Count: Byte): QWord; inline;
begin
  Result := (Value shl Count) or (Value shr (64 - Count));
end;

procedure SipRound(var V0, V1, V2, V3: QWord);
begin
  V0 := V0 + V1; V1 := RotateLeft64(V1, 13); V1 := V1 xor V0; V0 := RotateLeft64(V0, 32);
  V2 := V2 + V3; V3 := RotateLeft64(V3, 16); V3 := V3 xor V2;
  V0 := V0 + V3; V3 := RotateLeft64(V3, 21); V3 := V3 xor V0;
  V2 := V2 + V1; V1 := RotateLeft64(V1, 17); V1 := V1 xor V2; V2 := RotateLeft64(V2, 32);
end;

function SipHash24(Key: PByte; Data: PByte; Length: LongWord): QWord;
var
  K0, K1: QWord;
  V0, V1, V2, V3: QWord;
  Word64: QWord;
  Offset: LongWord;
  Remaining: LongWord;
  Index: LongWord;
begin
  K0 := LoadLittleEndian64(Key);
  K1 := LoadLittleEndian64(Key + 8);
  V0 := K0 xor QWord($736F6D6570736575);
  V1 := K1 xor QWord($646F72616E646F6D);
  V2 := K0 xor QWord($6C7967656E657261);
  V3 := K1 xor QWord($7465646279746573);
  Offset := 0;
  while Offset + 8 <= Length do
  begin
    Word64 := LoadLittleEndian64(Data + Offset);
    V3 := V3 xor Word64;
    SipRound(V0, V1, V2, V3);
    SipRound(V0, V1, V2, V3);
    V0 := V0 xor Word64;
    Offset := Offset + 8;
  end;
  Word64 := QWord(Length and $FF) shl 56;
  Remaining := Length - Offset;
  for Index := 1 to Remaining do
    Word64 := Word64 or (QWord(Data[Offset + Index - 1]) shl (8 * (Index - 1)));
  V3 := V3 xor Word64;
  SipRound(V0, V1, V2, V3);
  SipRound(V0, V1, V2, V3);
  V0 := V0 xor Word64;
  V2 := V2 xor $FF;
  SipRound(V0, V1, V2, V3);
  SipRound(V0, V1, V2, V3);
  SipRound(V0, V1, V2, V3);
  SipRound(V0, V1, V2, V3);
  Result := V0 xor V1 xor V2 xor V3;
end;

function ComputeDirectoryHash(Version: Byte; constref Seed: TDirectoryHashSeed; SipKey: PByte;
  Name: PByte; Length: LongWord; out Hash, MinorHash: LongWord): Boolean;
var
  State: TDirectoryHashSeed;
  Sip: QWord;
begin
  Hash := 0;
  MinorHash := 0;
  if SeedIsZero(Seed) then
    State := DefaultSeed
  else
    State := Seed;
  case Version of
    DirectoryHashLegacy, DirectoryHashLegacyUnsigned:
      Hash := LegacyHash(Name, Length, Version = DirectoryHashLegacy);
    DirectoryHashHalfMd4, DirectoryHashHalfMd4Unsigned:
      begin
        HashHalfMd4(State, Name, Length, Version = DirectoryHashHalfMd4);
        Hash := State[1];
        MinorHash := State[2];
      end;
    DirectoryHashTea, DirectoryHashTeaUnsigned:
      begin
        HashTea(State, Name, Length, Version = DirectoryHashTea);
        Hash := State[0];
        MinorHash := State[1];
      end;
    DirectoryHashSip:
      begin
        if SipKey = nil then
          Exit(False);
        Sip := SipHash24(SipKey, Name, Length);
        Hash := LongWord(Sip shr 32);
        MinorHash := LongWord(Sip);
      end;
  else
    Exit(False);
  end;
  Hash := Hash and not LongWord(1);
  if Hash = EndOfIndexHash shl 1 then
    Hash := (EndOfIndexHash - 1) shl 1;
  Result := True;
end;

{$pop}

end.
