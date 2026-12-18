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
  Damage for the fuzzers: a few of bit flips, bytes and 16- or 32-bit
  fields set to edge values (zero, all ones, the sign bit, large
  counts) in either byte order, cuts, deleted, repeated and inserted
  runs, and splices with another corpus file. The random numbers come
  from a seeded generator of the fuzzers' own, so a run repeats.
}
unit Fuzz.Mutations;

{$mode objfpc}
{$H+}
{$Q-}
{$R-}

interface

uses
  SysUtils;

procedure SeedMutations(Seed: LongWord);

{ A random number in 0..Limit-1 (0 when Limit is 0). }
function MutationRandom(Limit: LongInt): LongInt;

{ A damaged copy of Original; Other is a second corpus file to splice from. }
function MutateInput(const Original, Other: TBytes): TBytes;

implementation

var
  RandomState: QWord;

procedure SeedMutations(Seed: LongWord);
begin
  RandomState := QWord(Seed) * $9E3779B97F4A7C15 + 1;
end;

function NextRandom: LongWord;
begin
  { xorshift64* }
  RandomState := RandomState xor (RandomState shr 12);
  RandomState := RandomState xor (RandomState shl 25);
  RandomState := RandomState xor (RandomState shr 27);
  Result := LongWord((RandomState * QWord($2545F4914F6CDD1D)) shr 32);
end;

function MutationRandom(Limit: LongInt): LongInt;
begin
  if Limit <= 0 then
    Exit(0);
  Result := LongInt(NextRandom mod LongWord(Limit));
end;

const
  EdgeBytes: array[0..7] of Byte = ($00, $01, $7F, $80, $FF, $FE, $10, $40);
  EdgeWords: array[0..9] of LongWord = (0, 1, $7FFF, $8000, $FFFF, $7FFFFFFF, $80000000, $FFFFFFFF,
    $10000, $FFFFFFFE);

procedure PutField(var Data: TBytes; Offset, Width: LongInt; Value: LongWord; BigEndian: Boolean);
var
  Index: LongInt;
begin
  if Offset + Width > Length(Data) then
    Exit;
  for Index := 0 to Width - 1 do
    if BigEndian then
      Data[Offset + Index] := Byte(Value shr (8 * (Width - 1 - Index)))
    else
      Data[Offset + Index] := Byte(Value shr (8 * Index));
end;

{ Offsets near the start are where the headers are: half the damage goes
  into the first 256 bytes. }
function DamageOffset(Size: LongInt): LongInt;
begin
  if (MutationRandom(2) = 0) and (Size > 0) then
  begin
    if Size < 256 then
      Result := MutationRandom(Size)
    else
      Result := MutationRandom(256);
  end
  else
    Result := MutationRandom(Size);
end;

procedure MutateOnce(var Data: TBytes; const Other: TBytes);
var
  Size, Offset, Count, Index, Source: LongInt;
  Copy: TBytes;
begin
  Size := Length(Data);
  case MutationRandom(11) of
    0, 1:
      if Size > 0 then
      begin
        Offset := DamageOffset(Size);
        Data[Offset] := Data[Offset] xor Byte(1 shl MutationRandom(8));
      end;
    2:
      if Size > 0 then
        Data[DamageOffset(Size)] := EdgeBytes[MutationRandom(Length(EdgeBytes))];
    3:
      if Size > 1 then
        PutField(Data, DamageOffset(Size - 1), 2, EdgeWords[MutationRandom(Length(EdgeWords))],
          MutationRandom(2) = 0);
    4:
      if Size > 3 then
        PutField(Data, DamageOffset(Size - 3), 4, EdgeWords[MutationRandom(Length(EdgeWords))],
          MutationRandom(2) = 0);
    5:
      if Size > 1 then
        SetLength(Data, 1 + MutationRandom(Size - 1));
    6:
      if Size > 2 then
      begin
        Offset := MutationRandom(Size);
        Count := 1 + MutationRandom(Size - Offset);
        if Count > 64 then
          Count := 1 + MutationRandom(64);
        if Offset + Count <= Size then
        begin
          if Offset + Count < Size then
            Move(Data[Offset + Count], Data[Offset], Size - Offset - Count);
          SetLength(Data, Size - Count);
        end;
      end;
    7:
      if (Size > 0) and (Size < 4 shl 20) then
      begin
        { Repeat a run of the data in place. }
        Offset := MutationRandom(Size);
        Count := 1 + MutationRandom(Size - Offset);
        if Count > 256 then
          Count := 1 + MutationRandom(256);
        Copy := System.Copy(Data, Offset, Count);
        SetLength(Data, Size + Count);
        Move(Data[Offset], Data[Offset + Count], Size - Offset);
        Move(Copy[0], Data[Offset], Count);
      end;
    8:
      begin
        Offset := MutationRandom(Size + 1);
        Count := 1 + MutationRandom(16);
        SetLength(Data, Size + Count);
        if Offset < Size then
          Move(Data[Offset], Data[Offset + Count], Size - Offset);
        for Index := 0 to Count - 1 do
          Data[Offset + Index] := Byte(NextRandom);
      end;
    9:
      if (Length(Other) > 0) and (Size > 0) then
      begin
        { Overwrite a run with bytes from another file. }
        Offset := MutationRandom(Size);
        Source := MutationRandom(Length(Other));
        Count := 1 + MutationRandom(64);
        for Index := 0 to Count - 1 do
          if (Offset + Index < Size) and (Source + Index < Length(Other)) then
            Data[Offset + Index] := Other[Source + Index];
      end;
    10:
      if Size > 0 then
      begin
        { Several bytes changed at random. }
        for Index := 0 to MutationRandom(8) do
          Data[MutationRandom(Size)] := Byte(NextRandom);
      end;
  end;
end;

function MutateInput(const Original, Other: TBytes): TBytes;
var
  Count, Index: LongInt;
begin
  Result := Copy(Original, 0, Length(Original));
  { Mostly one or two changes, sometimes many. }
  Count := 1 + MutationRandom(2);
  if MutationRandom(4) = 0 then
    Inc(Count, MutationRandom(8));
  for Index := 1 to Count do
    MutateOnce(Result, Other);
end;

end.
