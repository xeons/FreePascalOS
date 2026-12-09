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
  Decoded video frames to pixels at the size they are shown: YUV to
  B, G, R, A bytes and scaling in one pass, for a player that converts
  every frame.

  Prepare works out, once per source size, layout, colour matrix and
  target size, lookup tables for the matrix (a 16.16 fixed point
  contribution of each 8-bit luma and chroma value to red, green and
  blue) and, per target column and row, the source columns and rows and
  their weights. ConvertRows then makes each target pixel from its luma
  (bilinear: four samples, or the nearest one) and the nearest chroma,
  with table lookups and no division. Rows can be given out to several
  threads (each its own range; the tables are only read). Only part of
  the target may be made (Visible: a picture larger than the window,
  zoomed in), its columns and rows those of the whole target.

  Samples above 8 bits are brought down to 8 a row at a time; the
  identity matrix (RGB in YUV planes) goes through ConvertFrameToBgra
  and a nearest scale. At the frame's own size, the result equals
  ConvertFrameToBgra's within one step (make media-test).
}
unit Media.VideoScaling;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Media.Frames;

type
  TVideoScaleFilter = (ScaleNearest, ScaleBilinear);

  TVideoScaler = class
  private
    { What the tables were made for. }
    FSourceWidth, FSourceHeight, FTargetWidth, FTargetHeight: LongInt;
    FVisibleLeft, FVisibleTop, FVisibleWidth, FVisibleHeight: LongInt;
    FLayout: TPixelLayout;
    FBitDepth, FMatrix: Integer;
    FFullRange: Boolean;
    FFilter: TVideoScaleFilter;
    FPrepared: Boolean;
    FIdentity: Boolean;
    FChromaShiftX, FChromaShiftY: Integer;
    FLumaTable, FRedFromCr, FGreenFromCb, FGreenFromCr, FBlueFromCb: array[0..255] of LongInt;
    { Per target column: luma columns, the second one's weight (0-256)
      and the chroma column. }
    FColumn0, FColumn1, FColumnWeight, FChromaColumn: array of LongInt;
    { Per target row: luma rows, weight, chroma row. }
    FRow0, FRow1, FRowWeight, FChromaRow: array of LongInt;
    { The identity matrix: the frame converted at its own size. }
    FIdentityPixels: array of LongWord;
    procedure BuildTables(const Frame: TVideoFrame);
    procedure BuildMaps;
    procedure ConvertIdentityRows(const Frame: TVideoFrame; Target: PByte; TargetStride, FirstRow, RowCount: LongInt);
  public
    { Makes the tables for Frame shown at TargetWidth x TargetHeight
      (kept while these stay the same). }
    procedure Prepare(const Frame: TVideoFrame; TargetWidth, TargetHeight: LongInt; Filter: TVideoScaleFilter);
      overload;
    { The same, making only VisibleWidth x VisibleHeight pixels of the
      target from (VisibleLeft, VisibleTop) on. }
    procedure Prepare(const Frame: TVideoFrame; TargetWidth, TargetHeight: LongInt; Filter: TVideoScaleFilter;
      VisibleLeft, VisibleTop, VisibleWidth, VisibleHeight: LongInt); overload;
    { Rows FirstRow..FirstRow + RowCount - 1 of the part prepared (0 is
      its top), TargetStride bytes apart (Target is the first row's
      start). }
    procedure ConvertRows(const Frame: TVideoFrame; Target: PByte; TargetStride, FirstRow, RowCount: LongInt);
    { Prepare and every row. }
    procedure Convert(const Frame: TVideoFrame; Target: PByte; TargetStride, TargetWidth, TargetHeight: LongInt;
      Filter: TVideoScaleFilter);
    property TargetWidth: LongInt read FTargetWidth;
    property TargetHeight: LongInt read FTargetHeight;
    property VisibleWidth: LongInt read FVisibleWidth;
    property VisibleHeight: LongInt read FVisibleHeight;
    { ConvertRows must not be given to several threads: the identity
      matrix, converted whole by the call for row 0. }
    property ConvertsWhole: Boolean read FIdentity;
  end;

implementation

uses
  SysUtils,
  Media.ColorConversion;

const
  FractionBits = 16;
  RoundingHalf = 1 shl (FractionBits - 1);
  { Results of the matrix lie well within -1024..1279 before clamping. }
  ClampOffset = 1024;

var
  ClampTable: array[0..3 * 1024 - 1] of Byte;

procedure FillClampTable;
var
  Index: LongInt;
begin
  for Index := 0 to High(ClampTable) do
    if Index < ClampOffset then
      ClampTable[Index] := 0
    else if Index > ClampOffset + 255 then
      ClampTable[Index] := 255
    else
      ClampTable[Index] := Index - ClampOffset;
end;

procedure TVideoScaler.BuildTables(const Frame: TVideoFrame);
var
  Eight: TVideoFrame;
  Coefficients: TYuvCoefficients;
  Value: LongInt;
begin
  { The coefficients for 8-bit samples (deeper ones are brought down
    before the lookup). }
  Eight := Default(TVideoFrame);
  Eight.Width := Frame.Width;
  Eight.Height := Frame.Height;
  Eight.BitDepth := 8;
  Eight.MatrixCoefficients := Frame.MatrixCoefficients;
  Eight.FullRange := Frame.FullRange;
  Coefficients := YuvCoefficientsOf(Eight);
  FIdentity := Coefficients.Identity;
  for Value := 0 to 255 do
  begin
    FLumaTable[Value] := (Value - Coefficients.LumaOffset) * Coefficients.LumaScale + RoundingHalf +
      (ClampOffset shl FractionBits);
    FRedFromCr[Value] := (Value - Coefficients.ChromaOffset) * Coefficients.RedFromCr;
    FGreenFromCb[Value] := -(Value - Coefficients.ChromaOffset) * Coefficients.GreenFromCb;
    FGreenFromCr[Value] := -(Value - Coefficients.ChromaOffset) * Coefficients.GreenFromCr;
    FBlueFromCb[Value] := (Value - Coefficients.ChromaOffset) * Coefficients.BlueFromCb;
  end;
end;

{ Where target position Index (of TargetCount) samples a source of
  SourceCount: the centres line up. Source position in 1/256ths. }
function SourcePosition(Index, SourceCount, TargetCount: LongInt): LongInt;
begin
  Result := LongInt(((2 * Int64(Index) + 1) * SourceCount * 256) div (2 * Int64(TargetCount))) - 128;
end;

procedure TVideoScaler.BuildMaps;
var
  Index, Position, Whole, Center: LongInt;
  ChromaWidth, ChromaHeight: Integer;
begin
  ChromaSize(FLayout, FSourceWidth, FSourceHeight, ChromaWidth, ChromaHeight);
  SetLength(FColumn0, FVisibleWidth);
  SetLength(FColumn1, FVisibleWidth);
  SetLength(FColumnWeight, FVisibleWidth);
  SetLength(FChromaColumn, FVisibleWidth);
  for Index := 0 to FVisibleWidth - 1 do
  begin
    Position := SourcePosition(Index + FVisibleLeft, FSourceWidth, FTargetWidth);
    Center := (Position + 128) div 256;
    if Center >= FSourceWidth then
      Center := FSourceWidth - 1;
    if FFilter = ScaleNearest then
    begin
      FColumn0[Index] := Center;
      FColumn1[Index] := Center;
      FColumnWeight[Index] := 0;
    end
    else
    begin
      if Position < 0 then
        Position := 0;
      Whole := Position div 256;
      if Whole >= FSourceWidth - 1 then
      begin
        FColumn0[Index] := FSourceWidth - 1;
        FColumn1[Index] := FSourceWidth - 1;
        FColumnWeight[Index] := 0;
      end
      else
      begin
        FColumn0[Index] := Whole;
        FColumn1[Index] := Whole + 1;
        FColumnWeight[Index] := Position and 255;
      end;
    end;
    FChromaColumn[Index] := Center shr FChromaShiftX;
    if FChromaColumn[Index] >= ChromaWidth then
      FChromaColumn[Index] := ChromaWidth - 1;
    if FChromaColumn[Index] < 0 then
      FChromaColumn[Index] := 0;
  end;
  SetLength(FRow0, FVisibleHeight);
  SetLength(FRow1, FVisibleHeight);
  SetLength(FRowWeight, FVisibleHeight);
  SetLength(FChromaRow, FVisibleHeight);
  for Index := 0 to FVisibleHeight - 1 do
  begin
    Position := SourcePosition(Index + FVisibleTop, FSourceHeight, FTargetHeight);
    Center := (Position + 128) div 256;
    if Center >= FSourceHeight then
      Center := FSourceHeight - 1;
    if FFilter = ScaleNearest then
    begin
      FRow0[Index] := Center;
      FRow1[Index] := Center;
      FRowWeight[Index] := 0;
    end
    else
    begin
      if Position < 0 then
        Position := 0;
      Whole := Position div 256;
      if Whole >= FSourceHeight - 1 then
      begin
        FRow0[Index] := FSourceHeight - 1;
        FRow1[Index] := FSourceHeight - 1;
        FRowWeight[Index] := 0;
      end
      else
      begin
        FRow0[Index] := Whole;
        FRow1[Index] := Whole + 1;
        FRowWeight[Index] := Position and 255;
      end;
    end;
    FChromaRow[Index] := Center shr FChromaShiftY;
    if FChromaRow[Index] >= ChromaHeight then
      FChromaRow[Index] := ChromaHeight - 1;
    if FChromaRow[Index] < 0 then
      FChromaRow[Index] := 0;
  end;
end;

procedure TVideoScaler.Prepare(const Frame: TVideoFrame; TargetWidth, TargetHeight: LongInt;
  Filter: TVideoScaleFilter);
begin
  Prepare(Frame, TargetWidth, TargetHeight, Filter, 0, 0, TargetWidth, TargetHeight);
end;

procedure TVideoScaler.Prepare(const Frame: TVideoFrame; TargetWidth, TargetHeight: LongInt;
  Filter: TVideoScaleFilter; VisibleLeft, VisibleTop, VisibleWidth, VisibleHeight: LongInt);
var
  SourceWidth, SourceHeight: LongInt;
begin
  SourceWidth := Frame.Width;
  SourceHeight := Frame.Height;
  if SourceWidth > Frame.Planes[0].Width then
    SourceWidth := Frame.Planes[0].Width;
  if SourceHeight > Frame.Planes[0].Height then
    SourceHeight := Frame.Planes[0].Height;
  if FPrepared and (SourceWidth = FSourceWidth) and (SourceHeight = FSourceHeight) and
     (TargetWidth = FTargetWidth) and (TargetHeight = FTargetHeight) and (Frame.Layout = FLayout) and
     (Frame.BitDepth = FBitDepth) and (Frame.MatrixCoefficients = FMatrix) and (Frame.FullRange = FFullRange) and
     (Filter = FFilter) and (VisibleLeft = FVisibleLeft) and (VisibleTop = FVisibleTop) and
     (VisibleWidth = FVisibleWidth) and (VisibleHeight = FVisibleHeight) then
    Exit;
  if VisibleLeft < 0 then
    VisibleLeft := 0;
  if VisibleTop < 0 then
    VisibleTop := 0;
  if VisibleLeft + VisibleWidth > TargetWidth then
    VisibleWidth := TargetWidth - VisibleLeft;
  if VisibleTop + VisibleHeight > TargetHeight then
    VisibleHeight := TargetHeight - VisibleTop;
  FVisibleLeft := VisibleLeft;
  FVisibleTop := VisibleTop;
  FVisibleWidth := VisibleWidth;
  FVisibleHeight := VisibleHeight;
  FSourceWidth := SourceWidth;
  FSourceHeight := SourceHeight;
  FTargetWidth := TargetWidth;
  FTargetHeight := TargetHeight;
  FLayout := Frame.Layout;
  FBitDepth := Frame.BitDepth;
  FMatrix := Frame.MatrixCoefficients;
  FFullRange := Frame.FullRange;
  FFilter := Filter;
  FChromaShiftX := 0;
  FChromaShiftY := 0;
  case FLayout of
    pl420:
      begin
        FChromaShiftX := 1;
        FChromaShiftY := 1;
      end;
    pl422:
      FChromaShiftX := 1;
  end;
  FPrepared := (FSourceWidth > 0) and (FSourceHeight > 0) and (FVisibleWidth > 0) and (FVisibleHeight > 0);
  if not FPrepared then
    Exit;
  BuildTables(Frame);
  BuildMaps;
end;

{ A row of samples as bytes: 8-bit rows as they are, deeper ones
  brought down into Scratch. }
function EightBitRow(const Plane: TVideoPlane; Row, BitDepth, Count: LongInt; var Scratch: TBytes): PByte;
var
  Source: PByte;
  Index, Shift: LongInt;
begin
  Source := @Plane.Data[Row * Plane.Stride];
  if BitDepth <= 8 then
    Exit(Source);
  if Length(Scratch) < Count then
    SetLength(Scratch, Count);
  Shift := BitDepth - 8;
  for Index := 0 to Count - 1 do
    Scratch[Index] := Byte((Source[Index * 2] or (Source[Index * 2 + 1] shl 8)) shr Shift);
  Result := @Scratch[0];
end;

procedure TVideoScaler.ConvertIdentityRows(const Frame: TVideoFrame; Target: PByte; TargetStride, FirstRow,
  RowCount: LongInt);
var
  Row, Column: LongInt;
  Line: PLongWord;
  Source: PLongWord;
begin
  if Length(FIdentityPixels) <> FSourceWidth * FSourceHeight then
    SetLength(FIdentityPixels, FSourceWidth * FSourceHeight);
  if FirstRow = 0 then
    ConvertFrameToBgra(Frame, @FIdentityPixels[0], FSourceWidth * 4);
  for Row := FirstRow to FirstRow + RowCount - 1 do
  begin
    Line := PLongWord(Target + PtrInt(Row - FirstRow) * TargetStride);
    Source := @FIdentityPixels[FRow0[Row] * FSourceWidth];
    for Column := 0 to FVisibleWidth - 1 do
      Line[Column] := Source[FColumn0[Column]];
  end;
end;

procedure TVideoScaler.ConvertRows(const Frame: TVideoFrame; Target: PByte; TargetStride, FirstRow,
  RowCount: LongInt);
var
  Row, Column, LastRow, ChromaCount: LongInt;
  LumaWidth: LongInt;
  Luma0, Luma1, Cb, Cr: PByte;
  Scratch0, Scratch1, ScratchCb, ScratchCr: TBytes;
  Monochrome, Bilinear: Boolean;
  RowWeight, InverseRowWeight, Weight, Luma, Base, ChromaB, ChromaR, Red, Green, Blue: LongInt;
  Pixel: PLongWord;
  ChromaWidth, ChromaHeight: Integer;
begin
  if not FPrepared or (RowCount <= 0) or (Length(Frame.Planes[0].Data) = 0) then
    Exit;
  LastRow := FirstRow + RowCount;
  if LastRow > FVisibleHeight then
    LastRow := FVisibleHeight;
  if FIdentity then
  begin
    ConvertIdentityRows(Frame, Target, TargetStride, FirstRow, LastRow - FirstRow);
    Exit;
  end;
  Monochrome := (Frame.Layout = plMonochrome) or (Length(Frame.Planes[1].Data) = 0) or
    (Length(Frame.Planes[2].Data) = 0);
  ChromaSize(FLayout, FSourceWidth, FSourceHeight, ChromaWidth, ChromaHeight);
  ChromaCount := ChromaWidth;
  if not Monochrome and (Frame.Planes[1].Width < ChromaCount) then
    ChromaCount := Frame.Planes[1].Width;
  LumaWidth := FSourceWidth;
  Bilinear := FFilter = ScaleBilinear;
  Scratch0 := nil;
  Scratch1 := nil;
  ScratchCb := nil;
  ScratchCr := nil;
  Cb := nil;
  Cr := nil;
  for Row := FirstRow to LastRow - 1 do
  begin
    Pixel := PLongWord(Target + PtrInt(Row - FirstRow) * TargetStride);
    Luma0 := EightBitRow(Frame.Planes[0], FRow0[Row], FBitDepth, LumaWidth, Scratch0);
    RowWeight := FRowWeight[Row];
    InverseRowWeight := 256 - RowWeight;
    if RowWeight > 0 then
      Luma1 := EightBitRow(Frame.Planes[0], FRow1[Row], FBitDepth, LumaWidth, Scratch1)
    else
      Luma1 := Luma0;
    if not Monochrome then
    begin
      Cb := EightBitRow(Frame.Planes[1], FChromaRow[Row], FBitDepth, ChromaCount, ScratchCb);
      Cr := EightBitRow(Frame.Planes[2], FChromaRow[Row], FBitDepth, ChromaCount, ScratchCr);
    end;
    for Column := 0 to FVisibleWidth - 1 do
    begin
      if Bilinear then
      begin
        Weight := FColumnWeight[Column];
        Luma := (((Luma0[FColumn0[Column]] * (256 - Weight) + Luma0[FColumn1[Column]] * Weight) * InverseRowWeight +
          (Luma1[FColumn0[Column]] * (256 - Weight) + Luma1[FColumn1[Column]] * Weight) * RowWeight) + 32768) shr 16;
      end
      else
        Luma := Luma0[FColumn0[Column]];
      Base := FLumaTable[Luma];
      if Monochrome then
      begin
        Red := Base;
        Green := Base;
        Blue := Base;
      end
      else
      begin
        ChromaB := Cb[FChromaColumn[Column]];
        ChromaR := Cr[FChromaColumn[Column]];
        Red := Base + FRedFromCr[ChromaR];
        Green := Base + FGreenFromCb[ChromaB] + FGreenFromCr[ChromaR];
        Blue := Base + FBlueFromCb[ChromaB];
      end;
      Pixel^ := LongWord(ClampTable[SarLongint(Blue, FractionBits)]) or
        (LongWord(ClampTable[SarLongint(Green, FractionBits)]) shl 8) or
        (LongWord(ClampTable[SarLongint(Red, FractionBits)]) shl 16) or $FF000000;
      Inc(Pixel);
    end;
  end;
end;

procedure TVideoScaler.Convert(const Frame: TVideoFrame; Target: PByte; TargetStride, TargetWidth,
  TargetHeight: LongInt; Filter: TVideoScaleFilter);
begin
  Prepare(Frame, TargetWidth, TargetHeight, Filter);
  ConvertRows(Frame, Target, TargetStride, 0, TargetHeight);
end;

initialization
  FillClampTable;
end.
