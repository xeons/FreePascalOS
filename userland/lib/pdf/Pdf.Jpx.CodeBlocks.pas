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
  JPEG 2000 code-block decoding, EBCOT tier 1 (T.800 Annex D): the
  significance propagation, magnitude refinement and cleanup passes over
  each bit-plane, in stripes of four rows, with the MQ decoder's 19
  contexts, and the code-block style switches: arithmetic coding bypass
  (raw passes), context reset, termination on each pass, vertically
  causal contexts, predictable termination (decoded like any other) and
  segmentation symbols.

  Each coefficient keeps a flag word: which of its eight neighbours are
  significant and the signs of the four direct ones, so the contexts come
  from table lookups. Magnitudes are kept with one bit below the lowest
  decoded bit-plane, which holds the half step a truncated coefficient is
  reconstructed at.
}
unit Pdf.Jpx.CodeBlocks;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils, Pdf.ArithmeticDecoder;

type
  TJpxBlockSegment = record
    Passes: LongInt;
    Length: LongInt;
  end;

  TJpxBlockDecoder = record
    { Filled by the caller: the code-block's bytes and its segments. }
    Bytes: TBytes;
    Segments: array of TJpxBlockSegment;
    { The result: Width * Height values, row by row, twice the magnitude
      (the low bit is the half step), signed. }
    Coefficients: array of LongInt;
    Flags: array of Word;
    Contexts: array[0..18] of Byte;
  end;

{ Decodes PassCount passes starting at bit-plane Bitplanes - 1. }
procedure DecodeCodeBlock(var Decoder: TJpxBlockDecoder; Width, Height, Orientation, Style,
  Bitplanes, PassCount, SegmentCount: LongInt);

implementation

uses
  Pdf.Jpx.Types;

const
  FlagNorthWest = $0001;
  FlagNorth = $0002;
  FlagNorthEast = $0004;
  FlagWest = $0008;
  FlagEast = $0010;
  FlagSouthWest = $0020;
  FlagSouth = $0040;
  FlagSouthEast = $0080;
  FlagNeighbours = $00FF;
  FlagSignNorth = $0100;
  FlagSignSouth = $0200;
  FlagSignWest = $0400;
  FlagSignEast = $0800;
  FlagSignificant = $1000;
  FlagVisited = $2000;
  FlagRefined = $4000;
  CausalMask = not Word(FlagSouthWest or FlagSouth or FlagSouthEast or FlagSignSouth);

  ContextRunLength = 17;
  ContextUniform = 18;

type
  TRawDecoder = record
    Data: PByte;
    Position: SizeInt;
    Finish: SizeInt;
    Current: LongWord;
    BitsLeft: LongInt;
  end;

var
  ZeroContexts: array[0..3, 0..255] of Byte;
  SignContexts: array[0..255] of Byte;
  SignFlips: array[0..255] of Byte;

procedure BuildTables;
var
  Orientation, Index, Horizontal, Vertical, Diagonal, Context, Swap: LongInt;
  NorthContribution, SouthContribution, WestContribution, EastContribution: LongInt;

  function Contribution(Significant, Negative: LongInt): LongInt;
  begin
    if Significant = 0 then
      Result := 0
    else if Negative <> 0 then
      Result := -1
    else
      Result := 1;
  end;

begin
  for Orientation := 0 to 3 do
    for Index := 0 to 255 do
    begin
      Horizontal := Ord((Index and FlagWest) <> 0) + Ord((Index and FlagEast) <> 0);
      Vertical := Ord((Index and FlagNorth) <> 0) + Ord((Index and FlagSouth) <> 0);
      Diagonal := Ord((Index and FlagNorthWest) <> 0) + Ord((Index and FlagNorthEast) <> 0) +
        Ord((Index and FlagSouthWest) <> 0) + Ord((Index and FlagSouthEast) <> 0);
      if Orientation = 1 then
      begin
        Swap := Horizontal;
        Horizontal := Vertical;
        Vertical := Swap;
      end;
      if Orientation = 3 then
      begin
        if Diagonal >= 3 then
          Context := 8
        else if Diagonal = 2 then
        begin
          if Horizontal + Vertical >= 1 then Context := 7 else Context := 6;
        end
        else if Diagonal = 1 then
        begin
          if Horizontal + Vertical >= 2 then Context := 5
          else if Horizontal + Vertical = 1 then Context := 4
          else Context := 3;
        end
        else if Horizontal + Vertical >= 2 then Context := 2
        else if Horizontal + Vertical = 1 then Context := 1
        else Context := 0;
      end
      else if Horizontal = 2 then
        Context := 8
      else if Horizontal = 1 then
      begin
        if Vertical >= 1 then Context := 7
        else if Diagonal >= 1 then Context := 6
        else Context := 5;
      end
      else if Vertical = 2 then
        Context := 4
      else if Vertical = 1 then
        Context := 3
      else if Diagonal >= 2 then
        Context := 2
      else if Diagonal = 1 then
        Context := 1
      else
        Context := 0;
      ZeroContexts[Orientation, Index] := Context;
    end;
  { Sign index bits: 0 north, 1 south, 2 west, 3 east significant; 4 to 7
    the same neighbours negative. }
  for Index := 0 to 255 do
  begin
    NorthContribution := Contribution(Index and 1, Index and 16);
    SouthContribution := Contribution(Index and 2, Index and 32);
    WestContribution := Contribution(Index and 4, Index and 64);
    EastContribution := Contribution(Index and 8, Index and 128);
    Horizontal := WestContribution + EastContribution;
    if Horizontal > 1 then Horizontal := 1;
    if Horizontal < -1 then Horizontal := -1;
    Vertical := NorthContribution + SouthContribution;
    if Vertical > 1 then Vertical := 1;
    if Vertical < -1 then Vertical := -1;
    if Horizontal < 0 then
    begin
      Horizontal := -Horizontal;
      Vertical := -Vertical;
      SignFlips[Index] := 1;
    end
    else if (Horizontal = 0) and (Vertical < 0) then
    begin
      Vertical := -Vertical;
      SignFlips[Index] := 1;
    end
    else
      SignFlips[Index] := 0;
    if Horizontal = 0 then
      SignContexts[Index] := 9 + Vertical
    else
      SignContexts[Index] := 12 + Vertical;
  end;
end;

function SignIndex(Flags: Word): LongInt; inline;
begin
  Result := ((Flags shr 1) and 1) or ((Flags shr 5) and 2) or ((Flags shr 1) and 4) or
    ((Flags shr 1) and 8) or ((Flags shr 4) and $F0);
end;

procedure ResetContexts(var Decoder: TJpxBlockDecoder);
begin
  FillChar(Decoder.Contexts, SizeOf(Decoder.Contexts), 0);
  Decoder.Contexts[0] := 4 shl 1;
  Decoder.Contexts[ContextRunLength] := 3 shl 1;
  Decoder.Contexts[ContextUniform] := 46 shl 1;
end;

procedure StartRawDecoder(out Raw: TRawDecoder; Data: PByte; Start, Finish: SizeInt);
begin
  Raw.Data := Data;
  Raw.Position := Start;
  Raw.Finish := Finish;
  Raw.Current := 0;
  Raw.BitsLeft := 0;
end;

function DecodeRawBit(var Raw: TRawDecoder): LongInt; inline;
begin
  if Raw.BitsLeft = 0 then
  begin
    if Raw.Current = $FF then
      Raw.BitsLeft := 7
    else
      Raw.BitsLeft := 8;
    if Raw.Position < Raw.Finish then
      Raw.Current := Raw.Data[Raw.Position]
    else
      Raw.Current := $FF;
    Inc(Raw.Position);
  end;
  Dec(Raw.BitsLeft);
  Result := (Raw.Current shr Raw.BitsLeft) and 1;
end;

procedure MakeSignificant(Flags: PWord; Stride: LongInt; Negative: Boolean); inline;
begin
  Flags^ := Flags^ or FlagSignificant;
  (Flags - Stride - 1)^ := (Flags - Stride - 1)^ or FlagSouthEast;
  (Flags - Stride + 1)^ := (Flags - Stride + 1)^ or FlagSouthWest;
  (Flags + Stride - 1)^ := (Flags + Stride - 1)^ or FlagNorthEast;
  (Flags + Stride + 1)^ := (Flags + Stride + 1)^ or FlagNorthWest;
  if Negative then
  begin
    (Flags - Stride)^ := (Flags - Stride)^ or FlagSouth or FlagSignSouth;
    (Flags + Stride)^ := (Flags + Stride)^ or FlagNorth or FlagSignNorth;
    (Flags - 1)^ := (Flags - 1)^ or FlagEast or FlagSignEast;
    (Flags + 1)^ := (Flags + 1)^ or FlagWest or FlagSignWest;
  end
  else
  begin
    (Flags - Stride)^ := (Flags - Stride)^ or FlagSouth;
    (Flags + Stride)^ := (Flags + Stride)^ or FlagNorth;
    (Flags - 1)^ := (Flags - 1)^ or FlagEast;
    (Flags + 1)^ := (Flags + 1)^ or FlagWest;
  end;
end;

type
  TPassState = record
    Width, Height, Stride: LongInt;
    Orientation: LongInt;
    Causal: Boolean;
    Raw: Boolean;
    One, Half: LongInt;
    Flags: PWord;
    Coefficients: PLongInt;
  end;

{ The flags a context is formed from: in vertically causal mode the last
  row of a stripe does not see the stripe below. }
function ContextFlags(const State: TPassState; Flags: Word; Row: LongInt): Word; inline;
begin
  if State.Causal and ((Row and 3) = 3) then
    Result := Flags and CausalMask
  else
    Result := Flags;
end;

function DecodeBit(var Decoder: TJpxBlockDecoder; var Arithmetic: TArithmeticDecoder;
  var Raw: TRawDecoder; const State: TPassState; Context: LongInt): LongInt; inline;
begin
  if State.Raw then
    Result := DecodeRawBit(Raw)
  else
    Result := DecodeArithmeticBit(Arithmetic, Decoder.Contexts[Context]);
end;

{ Decodes a newly significant coefficient's sign and records it. }
procedure DecodeSign(var Decoder: TJpxBlockDecoder; var Arithmetic: TArithmeticDecoder;
  var Raw: TRawDecoder; const State: TPassState; Coefficient: PLongInt; FlagPointer: PWord; Context: Word); inline;
var
  Index, Negative: LongInt;
begin
  if State.Raw then
    Negative := DecodeRawBit(Raw)
  else
  begin
    Index := SignIndex(Context);
    Negative := DecodeArithmeticBit(Arithmetic, Decoder.Contexts[SignContexts[Index]]) xor SignFlips[Index];
  end;
  if Negative <> 0 then
    Coefficient^ := -(State.One or State.Half)
  else
    Coefficient^ := State.One or State.Half;
  MakeSignificant(FlagPointer, State.Stride, Negative <> 0);
end;

{ Coefficients are walked in stripes of four rows, column by column; the
  flag pointer of a stripe's top row steps one column at a time and each
  row below is Stride further on. }

procedure SignificancePass(var Decoder: TJpxBlockDecoder; var Arithmetic: TArithmeticDecoder;
  var Raw: TRawDecoder; const State: TPassState);
var
  StripeTop, X, Row, RowEnd, Stride: LongInt;
  ColumnFlags, FlagPointer: PWord;
  ColumnCoefficients: PLongInt;
  Context: Word;
begin
  Stride := State.Stride;
  StripeTop := 0;
  while StripeTop < State.Height do
  begin
    RowEnd := StripeTop + 4;
    if RowEnd > State.Height then
      RowEnd := State.Height;
    ColumnFlags := State.Flags + (StripeTop + 1) * Stride + 1;
    ColumnCoefficients := State.Coefficients + StripeTop * State.Width;
    for X := 0 to State.Width - 1 do
    begin
      { Nothing to do in a column of four without significant neighbours. }
      if (RowEnd - StripeTop = 4) and (((ColumnFlags[0] or ColumnFlags[Stride] or ColumnFlags[2 * Stride] or
        ColumnFlags[3 * Stride]) and FlagNeighbours) = 0) then
      begin
        Inc(ColumnFlags);
        Inc(ColumnCoefficients);
        Continue;
      end;
      FlagPointer := ColumnFlags;
      for Row := StripeTop to RowEnd - 1 do
      begin
        if (FlagPointer^ and FlagSignificant) = 0 then
        begin
          Context := ContextFlags(State, FlagPointer^, Row);
          if (Context and FlagNeighbours) <> 0 then
          begin
            if DecodeBit(Decoder, Arithmetic, Raw, State, ZeroContexts[State.Orientation, Context and $FF]) <> 0 then
              DecodeSign(Decoder, Arithmetic, Raw, State, ColumnCoefficients + (Row - StripeTop) * State.Width,
                FlagPointer, Context);
            FlagPointer^ := FlagPointer^ or FlagVisited;
          end;
        end;
        Inc(FlagPointer, Stride);
      end;
      Inc(ColumnFlags);
      Inc(ColumnCoefficients);
    end;
    Inc(StripeTop, 4);
  end;
end;

procedure RefinementPass(var Decoder: TJpxBlockDecoder; var Arithmetic: TArithmeticDecoder;
  var Raw: TRawDecoder; const State: TPassState);
var
  StripeTop, X, Row, RowEnd, Context, Value, Stride: LongInt;
  ColumnFlags, FlagPointer: PWord;
  ColumnCoefficients, Coefficient: PLongInt;
  Flags: Word;
begin
  Stride := State.Stride;
  StripeTop := 0;
  while StripeTop < State.Height do
  begin
    RowEnd := StripeTop + 4;
    if RowEnd > State.Height then
      RowEnd := State.Height;
    ColumnFlags := State.Flags + (StripeTop + 1) * Stride + 1;
    ColumnCoefficients := State.Coefficients + StripeTop * State.Width;
    for X := 0 to State.Width - 1 do
    begin
      if (RowEnd - StripeTop = 4) and (((ColumnFlags[0] or ColumnFlags[Stride] or ColumnFlags[2 * Stride] or
        ColumnFlags[3 * Stride]) and FlagSignificant) = 0) then
      begin
        Inc(ColumnFlags);
        Inc(ColumnCoefficients);
        Continue;
      end;
      FlagPointer := ColumnFlags;
      Coefficient := ColumnCoefficients;
      for Row := StripeTop to RowEnd - 1 do
      begin
        Flags := FlagPointer^;
        if (Flags and (FlagSignificant or FlagVisited)) = FlagSignificant then
        begin
          if (Flags and FlagRefined) <> 0 then
            Context := 16
          else if (ContextFlags(State, Flags, Row) and FlagNeighbours) <> 0 then
            Context := 15
          else
            Context := 14;
          Value := Coefficient^;
          if DecodeBit(Decoder, Arithmetic, Raw, State, Context) <> 0 then
          begin
            if Value < 0 then Dec(Value, State.Half) else Inc(Value, State.Half);
          end
          else if Value < 0 then
            Inc(Value, State.Half)
          else
            Dec(Value, State.Half);
          Coefficient^ := Value;
          FlagPointer^ := Flags or FlagRefined;
        end;
        Inc(FlagPointer, Stride);
        Inc(Coefficient, State.Width);
      end;
      Inc(ColumnFlags);
      Inc(ColumnCoefficients);
    end;
    Inc(StripeTop, 4);
  end;
end;

procedure CleanupPass(var Decoder: TJpxBlockDecoder; var Arithmetic: TArithmeticDecoder;
  var Raw: TRawDecoder; const State: TPassState);
var
  StripeTop, X, Row, RowEnd, FirstRow, Stride: LongInt;
  ColumnFlags, FlagPointer: PWord;
  ColumnCoefficients: PLongInt;
  Context: Word;
  RunPossible: Boolean;
begin
  Stride := State.Stride;
  StripeTop := 0;
  while StripeTop < State.Height do
  begin
    RowEnd := StripeTop + 4;
    if RowEnd > State.Height then
      RowEnd := State.Height;
    ColumnFlags := State.Flags + (StripeTop + 1) * Stride + 1;
    ColumnCoefficients := State.Coefficients + StripeTop * State.Width;
    for X := 0 to State.Width - 1 do
    begin
      FirstRow := StripeTop;
      { Run mode: four rows, none significant or visited, no significant
        neighbour (the last row's neighbours below hidden when causal). }
      RunPossible := (RowEnd - StripeTop = 4) and
        (((ColumnFlags[0] or ColumnFlags[Stride] or ColumnFlags[2 * Stride]) and
        (FlagSignificant or FlagVisited or FlagNeighbours)) = 0) and
        ((ContextFlags(State, ColumnFlags[3 * Stride], 3) and (FlagSignificant or FlagVisited or FlagNeighbours)) = 0);
      if RunPossible then
      begin
        if DecodeArithmeticBit(Arithmetic, Decoder.Contexts[ContextRunLength]) = 0 then
        begin
          Inc(ColumnFlags);
          Inc(ColumnCoefficients);
          Continue;
        end;
        FirstRow := DecodeArithmeticBit(Arithmetic, Decoder.Contexts[ContextUniform]) shl 1;
        FirstRow := FirstRow or DecodeArithmeticBit(Arithmetic, Decoder.Contexts[ContextUniform]);
        FlagPointer := ColumnFlags + FirstRow * Stride;
        DecodeSign(Decoder, Arithmetic, Raw, State, ColumnCoefficients + FirstRow * State.Width, FlagPointer,
          ContextFlags(State, FlagPointer^, FirstRow));
        FirstRow := StripeTop + FirstRow + 1;
      end;
      FlagPointer := ColumnFlags + (FirstRow - StripeTop) * Stride;
      for Row := FirstRow to RowEnd - 1 do
      begin
        if (FlagPointer^ and (FlagSignificant or FlagVisited)) = 0 then
        begin
          Context := ContextFlags(State, FlagPointer^, Row);
          if DecodeArithmeticBit(Arithmetic,
            Decoder.Contexts[ZeroContexts[State.Orientation, Context and $FF]]) <> 0 then
            DecodeSign(Decoder, Arithmetic, Raw, State, ColumnCoefficients + (Row - StripeTop) * State.Width,
              FlagPointer, Context);
        end;
        Inc(FlagPointer, Stride);
      end;
      FlagPointer := ColumnFlags;
      for Row := StripeTop to RowEnd - 1 do
      begin
        FlagPointer^ := FlagPointer^ and not Word(FlagVisited);
        Inc(FlagPointer, Stride);
      end;
      Inc(ColumnFlags);
      Inc(ColumnCoefficients);
    end;
    Inc(StripeTop, 4);
  end;
end;

procedure DecodeCodeBlock(var Decoder: TJpxBlockDecoder; Width, Height, Orientation, Style,
  Bitplanes, PassCount, SegmentCount: LongInt);
var
  State: TPassState;
  Arithmetic: TArithmeticDecoder;
  Raw: TRawDecoder;
  Area, FlagCount, PassIndex, PassType, Bitplane, SegmentIndex, SegmentPassesLeft: LongInt;
  SegmentStart, SegmentEnd, TotalBytes: SizeInt;
  Symbol: LongInt;
begin
  Area := Width * Height;
  if Length(Decoder.Coefficients) < Area then
    SetLength(Decoder.Coefficients, Area);
  if Area > 0 then
    FillChar(Decoder.Coefficients[0], Area * SizeOf(LongInt), 0);
  if (Area = 0) or (PassCount <= 0) or (Bitplanes <= 0) or (Bitplanes > JpxMaxBitplanes) then
    Exit;
  FlagCount := (Width + 2) * (Height + 2);
  if Length(Decoder.Flags) < FlagCount then
    SetLength(Decoder.Flags, FlagCount);
  FillChar(Decoder.Flags[0], FlagCount * SizeOf(Word), 0);
  State.Width := Width;
  State.Height := Height;
  State.Stride := Width + 2;
  State.Orientation := Orientation;
  State.Causal := (Style and JpxStyleVerticallyCausal) <> 0;
  State.Flags := @Decoder.Flags[0];
  State.Coefficients := @Decoder.Coefficients[0];
  ResetContexts(Decoder);
  TotalBytes := Length(Decoder.Bytes);
  SegmentIndex := -1;
  SegmentPassesLeft := 0;
  SegmentEnd := 0;
  Bitplane := Bitplanes - 1;
  for PassIndex := 0 to PassCount - 1 do
  begin
    if PassIndex = 0 then
      PassType := 2
    else
      PassType := (PassIndex - 1) mod 3;
    { Move to the next codeword segment when this one's passes are done. }
    while SegmentPassesLeft <= 0 do
    begin
      Inc(SegmentIndex);
      if SegmentIndex >= SegmentCount then
        Exit;
      SegmentStart := SegmentEnd;
      SegmentEnd := SegmentStart + Decoder.Segments[SegmentIndex].Length;
      if SegmentEnd > TotalBytes then
        SegmentEnd := TotalBytes;
      SegmentPassesLeft := Decoder.Segments[SegmentIndex].Passes;
      StartArithmeticDecoder(Arithmetic, PByte(Decoder.Bytes), SegmentStart, SegmentEnd);
      StartRawDecoder(Raw, PByte(Decoder.Bytes), SegmentStart, SegmentEnd);
    end;
    Dec(SegmentPassesLeft);
    State.Raw := ((Style and JpxStyleBypass) <> 0) and (PassIndex >= 10) and (PassType <> 2);
    State.One := 1 shl (Bitplane + 1);
    State.Half := 1 shl Bitplane;
    case PassType of
      0: SignificancePass(Decoder, Arithmetic, Raw, State);
      1: RefinementPass(Decoder, Arithmetic, Raw, State);
      2:
        begin
          CleanupPass(Decoder, Arithmetic, Raw, State);
          if (Style and JpxStyleSegmentationSymbols) <> 0 then
          begin
            Symbol := DecodeArithmeticBit(Arithmetic, Decoder.Contexts[ContextUniform]);
            Symbol := (Symbol shl 1) or DecodeArithmeticBit(Arithmetic, Decoder.Contexts[ContextUniform]);
            Symbol := (Symbol shl 1) or DecodeArithmeticBit(Arithmetic, Decoder.Contexts[ContextUniform]);
            Symbol := (Symbol shl 1) or DecodeArithmeticBit(Arithmetic, Decoder.Contexts[ContextUniform]);
            { Should be 1010; a mismatch only means later passes are junk. }
          end;
          Dec(Bitplane);
          if Bitplane < 0 then
            Exit;
        end;
    end;
    if (Style and JpxStyleReset) <> 0 then
      ResetContexts(Decoder);
  end;
end;

initialization
  BuildTables;
end.
