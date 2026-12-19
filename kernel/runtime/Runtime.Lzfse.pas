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

  Translated from lzfse_decode_base.c, lzfse_fse.c and lzfse_fse.h of
  Apple's reference LZFSE (https://github.com/lzfse/lzfse), under this
  licence:

  Copyright (c) 2015-2016, Apple Inc. All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions are
  met:

  1.  Redistributions of source code must retain the above copyright
      notice, this list of conditions and the following disclaimer.

  2.  Redistributions in binary form must reproduce the above copyright
      notice, this list of conditions and the following disclaimer in the
      documentation and/or other materials provided with the distribution.

  3.  Neither the name of the copyright holder(s) nor the names of any
      contributors may be used to endorse or promote products derived
      from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A
  PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  LZFSE decoding, from one buffer into another: the compression of APFS
  and HFS+ files compressed with decmpfs types 11 and 12.

  A stream is a series of blocks, each starting with a four-byte magic:
  "bvx-" (stored), "bvxn" (LZVN, Runtime.Lzvn), "bvx1" and "bvx2" (LZFSE
  proper: literals and literal/match/distance triples, each entropy
  coded with finite state entropy, the tables of "bvx2" packed) and
  "bvx$" (the end). The whole output must fit the buffer; the decoder's
  tables (about 48 KiB) are taken from the kernel heap for each call.
}
unit Runtime.Lzfse;

{$mode objfpc}
{$pointermath on}

interface

{ Decodes the LZFSE stream at Source (SourceLength bytes) into
  Destination (Capacity bytes). False on damage, a missing end or
  output that does not fit. }
function DecodeLzfse(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  out OutputLength: PtrUInt): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Runtime.Lzvn;

const
  EndOfStreamMagic = $24787662;
  UncompressedMagic = $2D787662;
  CompressedV1Magic = $31787662;
  CompressedV2Magic = $32787662;
  CompressedLzvnMagic = $6E787662;

  LSymbols = 20;
  MSymbols = 20;
  DSymbols = 64;
  LiteralSymbols = 256;
  LStates = 64;
  MStates = 64;
  DStates = 256;
  LiteralStates = 1024;
  MatchesPerBlock = 10000;
  LiteralsPerBlock = 4 * MatchesPerBlock;
  FrequencyCount = LSymbols + MSymbols + DSymbols + LiteralSymbols;
  V1HeaderSize = 50 + 2 * FrequencyCount;
  V2FixedSize = 32;

  LExtraBits: array[0..LSymbols - 1] of Byte = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 3, 5, 8);
  LBaseValue: array[0..LSymbols - 1] of LongInt = (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
    20, 28, 60);
  MExtraBits: array[0..MSymbols - 1] of Byte = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 5, 8, 11);
  MBaseValue: array[0..MSymbols - 1] of LongInt = (0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
    24, 56, 312);
  DExtraBits: array[0..DSymbols - 1] of Byte = (
    0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3,
    4, 4, 4, 4, 5, 5, 5, 5, 6, 6, 6, 6, 7, 7, 7, 7,
    8, 8, 8, 8, 9, 9, 9, 9, 10, 10, 10, 10, 11, 11, 11, 11,
    12, 12, 12, 12, 13, 13, 13, 13, 14, 14, 14, 14, 15, 15, 15, 15);
  DBaseValue: array[0..DSymbols - 1] of LongInt = (
    0, 1, 2, 3, 4, 6, 8, 10, 12, 16,
    20, 24, 28, 36, 44, 52, 60, 76, 92, 108,
    124, 156, 188, 220, 252, 316, 380, 444, 508, 636,
    764, 892, 1020, 1276, 1532, 1788, 2044, 2556, 3068, 3580,
    4092, 5116, 6140, 7164, 8188, 10236, 12284, 14332, 16380, 20476,
    24572, 28668, 32764, 40956, 49148, 57340, 65532, 81916, 98300, 114684,
    131068, 163836, 196604, 229372);

  FrequencyBitsTable: array[0..31] of Byte = (
    2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14,
    2, 3, 2, 5, 2, 3, 2, 8, 2, 3, 2, 5, 2, 3, 2, 14);
  FrequencyValueTable: array[0..31] of ShortInt = (
    0, 2, 1, 4, 0, 3, 1, -1, 0, 2, 1, 5, 0, 3, 1, -1,
    0, 2, 1, 6, 0, 3, 1, -1, 0, 2, 1, 7, 0, 3, 1, -1);

type
  TBlockHeader = record
    RawBytes: LongWord;
    Literals: LongWord;
    Matches: LongWord;
    LiteralPayloadBytes: LongWord;
    LmdPayloadBytes: LongWord;
    LiteralBits: LongInt;
    LiteralState: array[0..3] of Word;
    LmdBits: LongInt;
    LState, MState, DState: Word;
    Frequencies: array[0..FrequencyCount - 1] of Word;
  end;

  TSymbolEntry = record
    Shift: ShortInt;
    Symbol: Byte;
    Delta: SmallInt;
  end;

  TValueEntry = record
    TotalBits: Byte;
    ValueBits: Byte;
    Delta: SmallInt;
    Base: LongInt;
  end;
  PValueEntry = ^TValueEntry;

  { Bits read backwards from the end of a payload, as fse_in_stream64. }
  TInStream = record
    Accumulator: QWord;
    BitCount: LongInt;
    Position: PtrUInt;
    Start: PtrUInt;
  end;

  PDecoderTables = ^TDecoderTables;
  TDecoderTables = record
    Header: TBlockHeader;
    LiteralDecoder: array[0..LiteralStates - 1] of TSymbolEntry;
    LDecoder: array[0..LStates - 1] of TValueEntry;
    MDecoder: array[0..MStates - 1] of TValueEntry;
    DDecoder: array[0..DStates - 1] of TValueEntry;
    Literals: array[0..LiteralsPerBlock + 63] of Byte;
  end;

function Load16(Data: PByte): Word; inline;
begin
  Result := Data[0] or (Word(Data[1]) shl 8);
end;

function Load32(Data: PByte): LongWord; inline;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

function Load64(Data: PByte): QWord; inline;
begin
  Result := QWord(Load32(Data)) or (QWord(Load32(Data + 4)) shl 32);
end;

function MaskLow(Value: QWord; Bits: LongInt): QWord; inline;
begin
  if Bits <= 0 then
    Result := 0
  else if Bits >= 64 then
    Result := Value
  else
    Result := Value and ((QWord(1) shl Bits) - 1);
end;

function Field(Value: QWord; Offset, Bits: LongInt): LongWord; inline;
begin
  Result := LongWord(MaskLow(Value shr Offset, Bits));
end;

function LeadingZeros32(Value: LongWord): LongInt;
begin
  Result := 0;
  if Value = 0 then
    Exit(32);
  while (Value and $80000000) = 0 do
  begin
    Value := Value shl 1;
    Inc(Result);
  end;
end;

{ --- Block headers ------------------------------------------------------ }

function DecodeV2Header(Source: PByte; HeaderSize: PtrUInt; out Header: TBlockHeader): Boolean;
var
  V0, V1, V2: QWord;
  Position: PtrUInt;
  Accumulator: LongWord;
  AccumulatorBits: LongInt;
  Index: Integer;
  Bits: LongInt;
  Low: LongWord;
begin
  ZeroMemory(@Header, SizeOf(Header));
  V0 := Load64(Source + 8);
  V1 := Load64(Source + 16);
  V2 := Load64(Source + 24);
  Header.RawBytes := Load32(Source + 4);
  Header.Literals := Field(V0, 0, 20);
  Header.LiteralPayloadBytes := Field(V0, 20, 20);
  Header.Matches := Field(V0, 40, 20);
  Header.LiteralBits := LongInt(Field(V0, 60, 3)) - 7;
  Header.LiteralState[0] := Field(V1, 0, 10);
  Header.LiteralState[1] := Field(V1, 10, 10);
  Header.LiteralState[2] := Field(V1, 20, 10);
  Header.LiteralState[3] := Field(V1, 30, 10);
  Header.LmdPayloadBytes := Field(V1, 40, 20);
  Header.LmdBits := LongInt(Field(V1, 60, 3)) - 7;
  Header.LState := Field(V2, 32, 10);
  Header.MState := Field(V2, 42, 10);
  Header.DState := Field(V2, 52, 10);
  Position := V2FixedSize;
  if Position = HeaderSize then
    Exit(True);
  Accumulator := 0;
  AccumulatorBits := 0;
  for Index := 0 to FrequencyCount - 1 do
  begin
    while (Position < HeaderSize) and (AccumulatorBits + 8 <= 32) do
    begin
      Accumulator := Accumulator or (LongWord(Source[Position]) shl AccumulatorBits);
      Inc(AccumulatorBits, 8);
      Inc(Position);
    end;
    Low := Accumulator and 31;
    Bits := FrequencyBitsTable[Low];
    if Bits = 8 then
      Header.Frequencies[Index] := 8 + ((Accumulator shr 4) and $F)
    else if Bits = 14 then
      Header.Frequencies[Index] := 24 + ((Accumulator shr 4) and $3FF)
    else
      Header.Frequencies[Index] := FrequencyValueTable[Low];
    if Bits > AccumulatorBits then
      Exit(False);
    Accumulator := Accumulator shr Bits;
    Dec(AccumulatorBits, Bits);
  end;
  Result := (AccumulatorBits < 8) and (Position = HeaderSize);
end;

procedure DecodeV1Header(Source: PByte; out Header: TBlockHeader);
var
  Index: Integer;
begin
  ZeroMemory(@Header, SizeOf(Header));
  Header.RawBytes := Load32(Source + 4);
  Header.Literals := Load32(Source + 12);
  Header.Matches := Load32(Source + 16);
  Header.LiteralPayloadBytes := Load32(Source + 20);
  Header.LmdPayloadBytes := Load32(Source + 24);
  Header.LiteralBits := LongInt(Load32(Source + 28));
  for Index := 0 to 3 do
    Header.LiteralState[Index] := Load16(Source + 32 + 2 * Index);
  Header.LmdBits := LongInt(Load32(Source + 40));
  Header.LState := Load16(Source + 44);
  Header.MState := Load16(Source + 46);
  Header.DState := Load16(Source + 48);
  for Index := 0 to FrequencyCount - 1 do
    Header.Frequencies[Index] := Load16(Source + 50 + 2 * Index);
end;

function FrequenciesFit(const Header: TBlockHeader; First, Count, States: Integer): Boolean;
var
  Index: Integer;
  Sum: LongInt;
begin
  Sum := 0;
  for Index := First to First + Count - 1 do
    Inc(Sum, Header.Frequencies[Index]);
  Result := Sum <= States;
end;

function HeaderIsSane(const Header: TBlockHeader): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Header.Literals > LiteralsPerBlock) or (Header.Matches > MatchesPerBlock) or ((Header.Literals and 3) <> 0) then
    Exit;
  for Index := 0 to 3 do
    if Header.LiteralState[Index] >= LiteralStates then
      Exit;
  if (Header.LState >= LStates) or (Header.MState >= MStates) or (Header.DState >= DStates) then
    Exit;
  Result := FrequenciesFit(Header, 0, LSymbols, LStates) and FrequenciesFit(Header, LSymbols, MSymbols, MStates) and
    FrequenciesFit(Header, LSymbols + MSymbols, DSymbols, DStates) and
    FrequenciesFit(Header, LSymbols + MSymbols + DSymbols, LiteralSymbols, LiteralStates);
end;

{ --- Finite state entropy ------------------------------------------------ }

procedure BuildSymbolDecoder(States, Symbols: Integer; Frequencies: PWord; Table: PDecoderTables);
var
  LeadingOfStates: LongInt;
  Symbol, Index, Frequency: Integer;
  Shift, Threshold: LongInt;
  Slot: Integer;
begin
  LeadingOfStates := LeadingZeros32(States);
  Slot := 0;
  for Symbol := 0 to Symbols - 1 do
  begin
    Frequency := Frequencies[Symbol];
    if Frequency = 0 then
      Continue;
    Shift := LeadingZeros32(Frequency) - LeadingOfStates;
    Threshold := ((2 * States) shr Shift) - Frequency;
    for Index := 0 to Frequency - 1 do
    begin
      Table^.LiteralDecoder[Slot].Symbol := Symbol;
      if Index < Threshold then
      begin
        Table^.LiteralDecoder[Slot].Shift := Shift;
        Table^.LiteralDecoder[Slot].Delta := ((Frequency + Index) shl Shift) - States;
      end
      else
      begin
        Table^.LiteralDecoder[Slot].Shift := Shift - 1;
        Table^.LiteralDecoder[Slot].Delta := (Index - Threshold) shl (Shift - 1);
      end;
      Inc(Slot);
    end;
  end;
end;

procedure BuildValueDecoder(States, Symbols: Integer; Frequencies: PWord; const ExtraBits: array of Byte;
  const BaseValues: array of LongInt; Entries: PValueEntry);
var
  LeadingOfStates: LongInt;
  Symbol, Index, Frequency: Integer;
  Shift, Threshold: LongInt;
  Slot: Integer;
begin
  LeadingOfStates := LeadingZeros32(States);
  Slot := 0;
  for Symbol := 0 to Symbols - 1 do
  begin
    Frequency := Frequencies[Symbol];
    if Frequency = 0 then
      Continue;
    Shift := LeadingZeros32(Frequency) - LeadingOfStates;
    Threshold := ((2 * States) shr Shift) - Frequency;
    for Index := 0 to Frequency - 1 do
    begin
      Entries[Slot].ValueBits := ExtraBits[Symbol];
      Entries[Slot].Base := BaseValues[Symbol];
      if Index < Threshold then
      begin
        Entries[Slot].TotalBits := Shift + ExtraBits[Symbol];
        Entries[Slot].Delta := ((Frequency + Index) shl Shift) - States;
      end
      else
      begin
        Entries[Slot].TotalBits := Shift - 1 + ExtraBits[Symbol];
        Entries[Slot].Delta := (Index - Threshold) shl (Shift - 1);
      end;
      Inc(Slot);
    end;
  end;
end;

{ Starts reading backwards from Source[Position], keeping Start or more. }
function InitializeStream(out Stream: TInStream; Bits: LongInt; Source: PByte; Position, Start: PtrUInt): Boolean;
begin
  Result := False;
  Stream.Start := Start;
  if Bits <> 0 then
  begin
    if Position < Start + 8 then
      Exit;
    Dec(Position, 8);
    Stream.Accumulator := Load64(Source + Position);
    Stream.BitCount := Bits + 64;
  end
  else
  begin
    if Position < Start + 7 then
      Exit;
    Dec(Position, 7);
    Stream.Accumulator := QWord(Load32(Source + Position)) or (QWord(Load16(Source + Position + 4)) shl 32) or
      (QWord(Source[Position + 6]) shl 48);
    Stream.BitCount := Bits + 56;
  end;
  Stream.Position := Position;
  if (Stream.BitCount < 56) or (Stream.BitCount >= 64) or ((Stream.Accumulator shr Stream.BitCount) <> 0) then
    Exit;
  Result := True;
end;

function FlushStream(var Stream: TInStream; Source: PByte): Boolean;
var
  Bits: LongInt;
  Incoming: QWord;
begin
  Bits := (63 - Stream.BitCount) and (not 7);
  if Stream.Position < Stream.Start + PtrUInt(Bits shr 3) then
    Exit(False);
  Dec(Stream.Position, Bits shr 3);
  if Bits = 0 then
    Exit(True);
  Incoming := Load64(Source + Stream.Position);
  Stream.Accumulator := (Stream.Accumulator shl Bits) or MaskLow(Incoming, Bits);
  Inc(Stream.BitCount, Bits);
  Result := True;
end;

function Pull(var Stream: TInStream; Bits: LongInt): QWord; inline;
begin
  Dec(Stream.BitCount, Bits);
  Result := Stream.Accumulator shr Stream.BitCount;
  Stream.Accumulator := MaskLow(Stream.Accumulator, Stream.BitCount);
end;

function DecodeSymbol(var State: Word; Table: PDecoderTables; var Stream: TInStream): Byte; inline;
var
  Entry: TSymbolEntry;
begin
  Entry := Table^.LiteralDecoder[State and (LiteralStates - 1)];
  State := Word(Entry.Delta + LongInt(Pull(Stream, Entry.Shift)));
  Result := Entry.Symbol;
end;

{ Mask (the table's size less one) keeps a damaged state in the table. }
function DecodeValue(var State: Word; Entries: PValueEntry; Mask: Word; var Stream: TInStream): LongInt; inline;
var
  Entry: TValueEntry;
  Bits: QWord;
begin
  Entry := Entries[State and Mask];
  Bits := Pull(Stream, Entry.TotalBits);
  State := Word(Entry.Delta + LongInt(Bits shr Entry.ValueBits));
  Result := Entry.Base + LongInt(MaskLow(Bits, Entry.ValueBits));
end;

{ --- Blocks ------------------------------------------------------------- }

{ Decodes one "bvx1"/"bvx2" block whose header is in Tables^.Header and
  whose payload starts at Source[Position]. }
function DecodeCompressedBlock(Tables: PDecoderTables; Source: PByte; Position: PtrUInt; Destination: PByte;
  Capacity: PtrUInt; var Output: PtrUInt): Boolean;
var
  Header: ^TBlockHeader;
  Stream: TInStream;
  States: array[0..3] of Word;
  Index: LongWord;
  LmdStart: PtrUInt;
  LState, MState, DState: Word;
  L, M, D, NewDistance: LongInt;
  Literal: PtrUInt;
  Remaining: LongWord;
  Copy: LongInt;
  BlockEnd: PtrUInt;
begin
  Result := False;
  Header := @Tables^.Header;
  ZeroMemory(@Tables^.LiteralDecoder, SizeOf(Tables^.LiteralDecoder));
  ZeroMemory(@Tables^.LDecoder, SizeOf(Tables^.LDecoder));
  ZeroMemory(@Tables^.MDecoder, SizeOf(Tables^.MDecoder));
  ZeroMemory(@Tables^.DDecoder, SizeOf(Tables^.DDecoder));
  BuildSymbolDecoder(LiteralStates, LiteralSymbols, @Header^.Frequencies[LSymbols + MSymbols + DSymbols], Tables);
  BuildValueDecoder(LStates, LSymbols, @Header^.Frequencies[0], LExtraBits, LBaseValue, @Tables^.LDecoder[0]);
  BuildValueDecoder(MStates, MSymbols, @Header^.Frequencies[LSymbols], MExtraBits, MBaseValue, @Tables^.MDecoder[0]);
  BuildValueDecoder(DStates, DSymbols, @Header^.Frequencies[LSymbols + MSymbols], DExtraBits, DBaseValue,
    @Tables^.DDecoder[0]);

  { The literals, four interleaved streams read backwards. }
  LmdStart := Position + Header^.LiteralPayloadBytes;
  { As the reference decoder, a stream may be refilled with bytes before
    its payload (they are shifted out unused): the start of the source
    bounds it. }
  if not InitializeStream(Stream, Header^.LiteralBits, Source, LmdStart, 0) then
    Exit;
  for Index := 0 to 3 do
    States[Index] := Header^.LiteralState[Index];
  Index := 0;
  while Index < Header^.Literals do
  begin
    if not FlushStream(Stream, Source) then
      Exit;
    Tables^.Literals[Index] := DecodeSymbol(States[0], Tables, Stream);
    Tables^.Literals[Index + 1] := DecodeSymbol(States[1], Tables, Stream);
    Tables^.Literals[Index + 2] := DecodeSymbol(States[2], Tables, Stream);
    Tables^.Literals[Index + 3] := DecodeSymbol(States[3], Tables, Stream);
    Inc(Index, 4);
  end;

  { The literal, match and distance triples. }
  BlockEnd := LmdStart + Header^.LmdPayloadBytes;
  if not InitializeStream(Stream, Header^.LmdBits, Source, BlockEnd, LmdStart) then
    Exit;
  Stream.Start := 0;
  LState := Header^.LState;
  MState := Header^.MState;
  DState := Header^.DState;
  D := -1;
  Literal := 0;
  Remaining := Header^.Matches;
  while Remaining > 0 do
  begin
    if not FlushStream(Stream, Source) then
      Exit;
    L := DecodeValue(LState, @Tables^.LDecoder[0], LStates - 1, Stream);
    if Literal + PtrUInt(L) >= LiteralsPerBlock + 64 then
      Exit;
    M := DecodeValue(MState, @Tables^.MDecoder[0], MStates - 1, Stream);
    NewDistance := DecodeValue(DState, @Tables^.DDecoder[0], DStates - 1, Stream);
    if NewDistance <> 0 then
      D := NewDistance;
    Dec(Remaining);
    if (LState >= LStates) or (MState >= MStates) or (DState >= DStates) then
      Exit;
    if (D < 0) or (PtrUInt(D) > Output + PtrUInt(L)) or (Output + PtrUInt(L) + PtrUInt(M) > Capacity) or
       (Literal + PtrUInt(L) > Header^.Literals) then
      Exit;
    MoveMemory(@Destination[Output], @Tables^.Literals[Literal], L);
    Inc(Output, L);
    Inc(Literal, L);
    if (M > 0) and (D = 0) then
      Exit;
    for Copy := 1 to M do
    begin
      Destination[Output] := Destination[Output - PtrUInt(D)];
      Inc(Output);
    end;
  end;
  Result := True;
end;

function DecodeLzfse(Source: PByte; SourceLength: PtrUInt; Destination: PByte; Capacity: PtrUInt;
  out OutputLength: PtrUInt): Boolean;
var
  Tables: PDecoderTables;
  Position: PtrUInt;
  Magic: LongWord;
  RawBytes, PayloadBytes: LongWord;
  HeaderSize: PtrUInt;
  Output: PtrUInt;
  BlockOutput: PtrUInt;
  Distance: PtrUInt;
begin
  OutputLength := 0;
  Result := False;
  Tables := PDecoderTables(AllocateZeroedKernelMemory(SizeOf(TDecoderTables)));
  if Tables = nil then
    Exit;
  Position := 0;
  Output := 0;
  while Position + 4 <= SourceLength do
  begin
    Magic := Load32(Source + Position);
    if Magic = EndOfStreamMagic then
    begin
      Result := True;
      Break;
    end;
    if Magic = UncompressedMagic then
    begin
      if Position + 8 > SourceLength then
        Break;
      RawBytes := Load32(Source + Position + 4);
      Inc(Position, 8);
      if (Position + RawBytes > SourceLength) or (Output + RawBytes > Capacity) then
        Break;
      MoveMemory(@Destination[Output], @Source[Position], RawBytes);
      Inc(Position, RawBytes);
      Inc(Output, RawBytes);
    end
    else if Magic = CompressedLzvnMagic then
    begin
      if Position + 12 > SourceLength then
        Break;
      RawBytes := Load32(Source + Position + 4);
      PayloadBytes := Load32(Source + Position + 8);
      Inc(Position, 12);
      if (Position + PayloadBytes > SourceLength) or (Output + RawBytes > Capacity) then
        Break;
      Distance := 0;
      if not DecodeLzvn(Source + Position, PayloadBytes, Destination, Output + RawBytes, Output, Distance, False,
        BlockOutput) or (BlockOutput <> Output + RawBytes) then
        Break;
      Output := BlockOutput;
      Inc(Position, PayloadBytes);
    end
    else if (Magic = CompressedV1Magic) or (Magic = CompressedV2Magic) then
    begin
      if Magic = CompressedV2Magic then
      begin
        if Position + V2FixedSize > SourceLength then
          Break;
        HeaderSize := Field(Load64(Source + Position + 24), 0, 32);
        if (HeaderSize < V2FixedSize) or (HeaderSize > V2FixedSize + 2 * FrequencyCount) or
           (Position + HeaderSize > SourceLength) then
          Break;
        if not DecodeV2Header(Source + Position, HeaderSize, Tables^.Header) then
          Break;
      end
      else
      begin
        HeaderSize := V1HeaderSize;
        if Position + HeaderSize > SourceLength then
          Break;
        DecodeV1Header(Source + Position, Tables^.Header);
      end;
      if not HeaderIsSane(Tables^.Header) then
        Break;
      Inc(Position, HeaderSize);
      if Position + Tables^.Header.LiteralPayloadBytes + Tables^.Header.LmdPayloadBytes > SourceLength then
        Break;
      if Output + Tables^.Header.RawBytes > Capacity then
        Break;
      BlockOutput := Output;
      if not DecodeCompressedBlock(Tables, Source, Position, Destination, Output + Tables^.Header.RawBytes,
        BlockOutput) then
        Break;
      Output := BlockOutput;
      Inc(Position, Tables^.Header.LiteralPayloadBytes + Tables^.Header.LmdPayloadBytes);
    end
    else
      Break;
  end;
  FreeKernelMemory(Tables);
  OutputLength := Output;
end;

end.
