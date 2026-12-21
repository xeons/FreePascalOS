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
  What a file holds, as a pure function of (file id, generation,
  offset): every write of a file uses a new generation, so a byte read
  back is checked without keeping a copy. Generation 0 is zeros (holes,
  and what extending a file adds). Bytes come in 8-byte words, each a
  hash of the three numbers, so a reader racing a writer can tell which
  generation a word belongs to.

  Also the program's random numbers (xorshift, one generator per
  thread, seeded from the run's seed so a run can be replayed).
}
unit FsStress.Content;

{$mode objfpc}{$H+}
{$pointermath on}
{$Q-}{$R-}

interface

type
  { A small, fast generator; not shared between threads. }
  TStressRandom = record
    State: QWord;
  end;

procedure SeedRandom(out Random: TStressRandom; Seed: QWord);
function NextRandom(var Random: TStressRandom): QWord;
{ 0 .. Limit - 1 (0 when Limit is 0). }
function RandomBelow(var Random: TStressRandom; Limit: QWord): QWord;
{ True with Percent per cent. }
function RandomChance(var Random: TStressRandom; Percent: LongWord): Boolean;
{ Mixes numbers into one (seeds for threads and processes). }
function MixNumbers(First, Second: QWord): QWord;

{ The 8 bytes at WordIndex * 8 of generation Generation of file FileId. }
function ContentWord(FileId, Generation, WordIndex: QWord): QWord;
function ContentByte(FileId, Generation, Offset: QWord): Byte;
{ Fills Count bytes at Buffer with what offsets Offset .. Offset +
  Count - 1 hold. }
procedure FillContent(Buffer: PByte; FileId, Generation, Offset, Count: QWord);
{ The first index at which Count bytes at Actual differ from the
  content of (FileId, Generation) at Offset; -1 when they all match. }
function FirstContentMismatch(Actual: PByte; FileId, Generation, Offset, Count: QWord): Int64;

implementation

{$push}{$Q-} { splitmix64 and xorshift64* compute modulo 2^64 }
function Finalize(Value: QWord): QWord;
begin
  { splitmix64's finalizer. }
  Value := (Value xor (Value shr 30)) * QWord($BF58476D1CE4E5B9);
  Value := (Value xor (Value shr 27)) * QWord($94D049BB133111EB);
  Result := Value xor (Value shr 31);
end;
{$pop}

{$push}{$Q-} { splitmix64 and xorshift64* compute modulo 2^64 }
function MixNumbers(First, Second: QWord): QWord;
begin
  Result := Finalize(First * QWord($9E3779B97F4A7C15) xor Finalize(Second + QWord($632BE59BD9B4E019)));
end;
{$pop}

{$push}{$Q-} { splitmix64 and xorshift64* compute modulo 2^64 }
procedure SeedRandom(out Random: TStressRandom; Seed: QWord);
begin
  Random.State := Finalize(Seed + QWord($9E3779B97F4A7C15));
  if Random.State = 0 then
    Random.State := 1;
end;
{$pop}

{$push}{$Q-} { splitmix64 and xorshift64* compute modulo 2^64 }
function NextRandom(var Random: TStressRandom): QWord;
var
  Value: QWord;
begin
  Value := Random.State;
  Value := Value xor (Value shl 13);
  Value := Value xor (Value shr 7);
  Value := Value xor (Value shl 17);
  Random.State := Value;
  Result := Value * QWord($2545F4914F6CDD1D);
end;
{$pop}

function RandomBelow(var Random: TStressRandom; Limit: QWord): QWord;
begin
  if Limit = 0 then
    Exit(0);
  Result := NextRandom(Random) mod Limit;
end;

function RandomChance(var Random: TStressRandom; Percent: LongWord): Boolean;
begin
  Result := RandomBelow(Random, 100) < Percent;
end;

function ContentWord(FileId, Generation, WordIndex: QWord): QWord;
begin
  if Generation = 0 then
    Exit(0);
  Result := Finalize(FileId * QWord($D6E8FEB86659FD93) xor Generation * QWord($A0761D6478BD642F)
    xor WordIndex * QWord($E7037ED1A0B428DB));
  { A word of zeros would look like a hole. }
  if Result = 0 then
    Result := 1;
end;

function ContentByte(FileId, Generation, Offset: QWord): Byte;
begin
  Result := Byte(ContentWord(FileId, Generation, Offset shr 3) shr ((Offset and 7) * 8));
end;

procedure FillContent(Buffer: PByte; FileId, Generation, Offset, Count: QWord);
var
  Index, Word: QWord;
begin
  if Generation = 0 then
  begin
    FillChar(Buffer^, Count, 0);
    Exit;
  end;
  Index := 0;
  { The bytes before the first whole word. }
  while (Index < Count) and ((Offset + Index) and 7 <> 0) do
  begin
    Buffer[Index] := ContentByte(FileId, Generation, Offset + Index);
    Inc(Index);
  end;
  while Index + 8 <= Count do
  begin
    Word := ContentWord(FileId, Generation, (Offset + Index) shr 3);
    Move(Word, Buffer[Index], 8);
    Inc(Index, 8);
  end;
  while Index < Count do
  begin
    Buffer[Index] := ContentByte(FileId, Generation, Offset + Index);
    Inc(Index);
  end;
end;

function FirstContentMismatch(Actual: PByte; FileId, Generation, Offset, Count: QWord): Int64;
var
  Index, Word: QWord;
begin
  Index := 0;
  while Index < Count do
  begin
    if ((Offset + Index) and 7 = 0) and (Index + 8 <= Count) then
    begin
      Word := ContentWord(FileId, Generation, (Offset + Index) shr 3);
      if CompareByte(Word, Actual[Index], 8) = 0 then
      begin
        Inc(Index, 8);
        Continue;
      end;
    end;
    if Actual[Index] <> ContentByte(FileId, Generation, Offset + Index) then
      Exit(Index);
    Inc(Index);
  end;
  Result := -1;
end;

end.
