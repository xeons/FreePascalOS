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
  Deflate decoding (RFC 1951, with the zlib wrapper of RFC 1950) from
  one buffer into another, for the kernel: compressed files of HFS+ and
  APFS (decmpfs) hold their data in zlib streams of at most 64 KiB of
  output each.

  The whole output must fit the buffer given; nothing is kept between
  calls. Codes are decoded canonically one bit at a time per length (as
  RFC 1951 describes them: counts of codes of each length and the
  symbols in order), which is slow but small and needs no tables beyond
  the code lengths. Every length, distance and code is checked: damaged
  input fails, it never reads or writes outside the buffers.
}
unit Runtime.Inflate;

{$mode objfpc}
{$pointermath on}

interface

{ Decodes the raw deflate data at Source (SourceLength bytes) into
  Destination (up to Capacity bytes). False if the data is damaged or
  its output does not fit. }
function InflateRaw(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  out OutputLength: PtrUInt): Boolean;

{ The same for a zlib stream (a two-byte header, deflate data and an
  Adler-32 checksum, which is checked when present). }
function InflateZlib(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  out OutputLength: PtrUInt): Boolean;

implementation


uses
  Runtime.Memory;
const
  MaximumCodeBits = 15;
  LiteralLengthSymbols = 288;
  DistanceSymbols = 30;
  CodeLengthSymbols = 19;

  LengthBase: array[0..28] of Word = (3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51,
    59, 67, 83, 99, 115, 131, 163, 195, 227, 258);
  LengthExtra: array[0..28] of Byte = (0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4,
    4, 4, 5, 5, 5, 5, 0);
  DistanceBase: array[0..29] of Word = (1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385,
    513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577);
  DistanceExtra: array[0..29] of Byte = (0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9,
    10, 10, 11, 11, 12, 12, 13, 13);
  CodeLengthOrder: array[0..18] of Byte = (16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15);

type
  THuffman = record
    Counts: array[0..MaximumCodeBits] of Word;
    Symbols: array[0..LiteralLengthSymbols - 1] of Word;
  end;

  TInflater = record
    Source: PByte;
    SourceLength: PtrUInt;
    SourcePosition: PtrUInt;
    BitBuffer: LongWord;
    BitCount: LongWord;
    Destination: PByte;
    Capacity: PtrUInt;
    OutputPosition: PtrUInt;
    Failed: Boolean;
  end;

function TakeBits(var State: TInflater; Count: LongWord): LongWord;
begin
  while State.BitCount < Count do
  begin
    if State.SourcePosition >= State.SourceLength then
    begin
      State.Failed := True;
      Exit(0);
    end;
    State.BitBuffer := State.BitBuffer or (LongWord(State.Source[State.SourcePosition]) shl State.BitCount);
    Inc(State.SourcePosition);
    Inc(State.BitCount, 8);
  end;
  Result := State.BitBuffer and ((LongWord(1) shl Count) - 1);
  State.BitBuffer := State.BitBuffer shr Count;
  Dec(State.BitCount, Count);
end;

{ Builds a canonical code from the code lengths; False if a length
  set is oversubscribed (an incomplete code is allowed, as zlib allows
  it for a single distance code). }
function BuildHuffman(out Code: THuffman; Lengths: PByte; Count: LongWord): Boolean;
var
  Offsets: array[0..MaximumCodeBits + 1] of Word;
  Symbol: LongInt;
  Bits: LongWord;
  Left: LongInt;
begin
  ZeroMemory(@Code, SizeOf(Code));
  for Symbol := 0 to LongInt(Count) - 1 do
    Inc(Code.Counts[Lengths[Symbol]]);
  Code.Counts[0] := 0;
  Left := 1;
  for Bits := 1 to MaximumCodeBits do
  begin
    Left := Left * 2 - Code.Counts[Bits];
    if Left < 0 then
      Exit(False);
  end;
  Offsets[1] := 0;
  for Bits := 1 to MaximumCodeBits - 1 do
    Offsets[Bits + 1] := Offsets[Bits] + Code.Counts[Bits];
  for Symbol := 0 to LongInt(Count) - 1 do
    if Lengths[Symbol] <> 0 then
    begin
      Code.Symbols[Offsets[Lengths[Symbol]]] := Symbol;
      Inc(Offsets[Lengths[Symbol]]);
    end;
  Result := True;
end;

function DecodeSymbol(var State: TInflater; constref Code: THuffman): LongInt;
var
  Value, First, Index: LongInt;
  Bits: LongWord;
  Count: LongInt;
begin
  Value := 0;
  First := 0;
  Index := 0;
  for Bits := 1 to MaximumCodeBits do
  begin
    Value := Value or LongInt(TakeBits(State, 1));
    if State.Failed then
      Exit(-1);
    Count := Code.Counts[Bits];
    if Value - Count < First then
      Exit(Code.Symbols[Index + (Value - First)]);
    Inc(Index, Count);
    Inc(First, Count);
    First := First shl 1;
    Value := Value shl 1;
  end;
  Result := -1;
end;

function PutByte(var State: TInflater; Value: Byte): Boolean; inline;
begin
  if State.OutputPosition >= State.Capacity then
    Exit(False);
  State.Destination[State.OutputPosition] := Value;
  Inc(State.OutputPosition);
  Result := True;
end;

function InflateStored(var State: TInflater): Boolean;
var
  Length, Complement: LongWord;
begin
  State.BitBuffer := 0;
  State.BitCount := 0;
  if State.SourcePosition + 4 > State.SourceLength then
    Exit(False);
  Length := State.Source[State.SourcePosition] or (LongWord(State.Source[State.SourcePosition + 1]) shl 8);
  Complement := State.Source[State.SourcePosition + 2] or (LongWord(State.Source[State.SourcePosition + 3]) shl 8);
  Inc(State.SourcePosition, 4);
  if Length <> (not Complement and $FFFF) then
    Exit(False);
  if (State.SourcePosition + Length > State.SourceLength) or (State.OutputPosition + Length > State.Capacity) then
    Exit(False);
  MoveMemory(@State.Destination[State.OutputPosition], @State.Source[State.SourcePosition], Length);
  Inc(State.SourcePosition, Length);
  Inc(State.OutputPosition, Length);
  Result := True;
end;

function InflateCodes(var State: TInflater; constref Literals: THuffman; constref Distances: THuffman): Boolean;
var
  Symbol: LongInt;
  Length, Distance: LongWord;
  Index: LongWord;
begin
  repeat
    Symbol := DecodeSymbol(State, Literals);
    if Symbol < 0 then
      Exit(False);
    if Symbol < 256 then
    begin
      if not PutByte(State, Byte(Symbol)) then
        Exit(False);
    end
    else if Symbol > 256 then
    begin
      Dec(Symbol, 257);
      if Symbol >= 29 then
        Exit(False);
      Length := LengthBase[Symbol] + TakeBits(State, LengthExtra[Symbol]);
      Symbol := DecodeSymbol(State, Distances);
      if (Symbol < 0) or (Symbol >= DistanceSymbols) then
        Exit(False);
      Distance := DistanceBase[Symbol] + TakeBits(State, DistanceExtra[Symbol]);
      if State.Failed or (Distance > State.OutputPosition) or (State.OutputPosition + Length > State.Capacity) then
        Exit(False);
      for Index := 1 to Length do
      begin
        State.Destination[State.OutputPosition] := State.Destination[State.OutputPosition - Distance];
        Inc(State.OutputPosition);
      end;
    end;
  until Symbol = 256;
  Result := not State.Failed;
end;

function InflateFixed(var State: TInflater): Boolean;
var
  Lengths: array[0..LiteralLengthSymbols - 1] of Byte;
  Literals, Distances: THuffman;
  Symbol: LongWord;
begin
  for Symbol := 0 to 143 do
    Lengths[Symbol] := 8;
  for Symbol := 144 to 255 do
    Lengths[Symbol] := 9;
  for Symbol := 256 to 279 do
    Lengths[Symbol] := 7;
  for Symbol := 280 to 287 do
    Lengths[Symbol] := 8;
  BuildHuffman(Literals, @Lengths[0], LiteralLengthSymbols);
  for Symbol := 0 to DistanceSymbols - 1 do
    Lengths[Symbol] := 5;
  BuildHuffman(Distances, @Lengths[0], DistanceSymbols);
  Result := InflateCodes(State, Literals, Distances);
end;

function InflateDynamic(var State: TInflater): Boolean;
var
  Lengths: array[0..LiteralLengthSymbols + DistanceSymbols - 1] of Byte;
  LengthCode, Literals, Distances: THuffman;
  LiteralCount, DistanceCount, CodeLengthCount: LongWord;
  Index: LongWord;
  Symbol: LongInt;
  Repeated: Byte;
  RepeatCount: LongWord;
begin
  LiteralCount := TakeBits(State, 5) + 257;
  DistanceCount := TakeBits(State, 5) + 1;
  CodeLengthCount := TakeBits(State, 4) + 4;
  if State.Failed or (LiteralCount > 286) or (DistanceCount > DistanceSymbols) then
    Exit(False);
  ZeroMemory(@Lengths, SizeOf(Lengths));
  for Index := 0 to CodeLengthCount - 1 do
    Lengths[CodeLengthOrder[Index]] := TakeBits(State, 3);
  if State.Failed or not BuildHuffman(LengthCode, @Lengths[0], CodeLengthSymbols) then
    Exit(False);
  Index := 0;
  while Index < LiteralCount + DistanceCount do
  begin
    Symbol := DecodeSymbol(State, LengthCode);
    if Symbol < 0 then
      Exit(False);
    if Symbol < 16 then
    begin
      Lengths[Index] := Symbol;
      Inc(Index);
      Continue;
    end;
    Repeated := 0;
    if Symbol = 16 then
    begin
      if Index = 0 then
        Exit(False);
      Repeated := Lengths[Index - 1];
      RepeatCount := 3 + TakeBits(State, 2);
    end
    else if Symbol = 17 then
      RepeatCount := 3 + TakeBits(State, 3)
    else
      RepeatCount := 11 + TakeBits(State, 7);
    if State.Failed or (Index + RepeatCount > LiteralCount + DistanceCount) then
      Exit(False);
    while RepeatCount > 0 do
    begin
      Lengths[Index] := Repeated;
      Inc(Index);
      Dec(RepeatCount);
    end;
  end;
  if Lengths[256] = 0 then
    Exit(False);
  if not BuildHuffman(Literals, @Lengths[0], LiteralCount) or
     not BuildHuffman(Distances, @Lengths[LiteralCount], DistanceCount) then
    Exit(False);
  Result := InflateCodes(State, Literals, Distances);
end;

function RunInflater(var State: TInflater): Boolean;
var
  IsLast: Boolean;
  BlockType: LongWord;
begin
  repeat
    IsLast := TakeBits(State, 1) = 1;
    BlockType := TakeBits(State, 2);
    if State.Failed then
      Exit(False);
    case BlockType of
      0: Result := InflateStored(State);
      1: Result := InflateFixed(State);
      2: Result := InflateDynamic(State);
    else
      Result := False;
    end;
    if not Result then
      Exit;
  until IsLast;
  Result := True;
end;

function InflateRaw(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  out OutputLength: PtrUInt): Boolean;
var
  State: TInflater;
begin
  ZeroMemory(@State, SizeOf(State));
  State.Source := Source;
  State.SourceLength := SourceLength;
  State.Destination := Destination;
  State.Capacity := Capacity;
  Result := RunInflater(State);
  OutputLength := State.OutputPosition;
end;

function Adler32(Data: PByte; Length: PtrUInt): LongWord;
var
  First, Second: LongWord;
  Index: PtrUInt;
begin
  First := 1;
  Second := 0;
  for Index := 1 to Length do
  begin
    First := (First + Data[Index - 1]) mod 65521;
    Second := (Second + First) mod 65521;
  end;
  Result := (Second shl 16) or First;
end;

function InflateZlib(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  out OutputLength: PtrUInt): Boolean;
var
  State: TInflater;
  Expected: LongWord;
begin
  OutputLength := 0;
  if (SourceLength < 2) or ((Source[0] and $0F) <> 8) or
     (((LongWord(Source[0]) shl 8) or Source[1]) mod 31 <> 0) or ((Source[1] and $20) <> 0) then
    Exit(False);
  ZeroMemory(@State, SizeOf(State));
  State.Source := Source;
  State.SourceLength := SourceLength;
  State.SourcePosition := 2;
  State.Destination := Destination;
  State.Capacity := Capacity;
  Result := RunInflater(State);
  OutputLength := State.OutputPosition;
  if not Result then
    Exit;
  { The checksum follows on a byte boundary; a stream cut short of it
    is taken (some writers leave it out). }
  if State.SourcePosition + 4 <= SourceLength then
  begin
    Expected := (LongWord(Source[State.SourcePosition]) shl 24) or (LongWord(Source[State.SourcePosition + 1]) shl 16) or
      (LongWord(Source[State.SourcePosition + 2]) shl 8) or Source[State.SourcePosition + 3];
    Result := Expected = Adler32(Destination, OutputLength);
  end;
end;

end.
