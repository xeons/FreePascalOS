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
  Decodes one JPEG 2000 tile into the component planes: the tile's own
  parameter markers over the main header's, its geometry, its packets,
  then for every code-block tier-1 decoding, the region of interest
  shift (max-shift, T.800 H.1) and dequantization (E.1) into the
  tile-component, then the inverse wavelet transform, the inverse
  multiple component transform (reversible RCT or irreversible ICT,
  Annex G), the DC level shift and clamping to the component precision.
}
unit Pdf.Jpx.Tiles;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils, Pdf.Jpx.Types;

{ Creates one plane per component, all zero. }
procedure CreatePlanes(const Codestream: TJpxCodestream; out Planes: TJpxPlanes);
{ Decodes tile TileIndex into Planes. True if the multiple component
  transform was applied. }
function DecodeTile(const Codestream: TJpxCodestream; TileIndex: LongInt; var Planes: TJpxPlanes): Boolean;

implementation

uses
  Pdf.Jpx.Parameters, Pdf.Jpx.Geometry, Pdf.Jpx.Progression, Pdf.Jpx.CodeBlocks, Pdf.Jpx.Wavelet;

procedure CreatePlanes(const Codestream: TJpxCodestream; out Planes: TJpxPlanes);
var
  Index: LongInt;
begin
  SetLength(Planes, Codestream.ComponentCount);
  for Index := 0 to Codestream.ComponentCount - 1 do
    with Planes[Index], Codestream.Components[Index] do
    begin
      X0 := CeilDivide(Codestream.ImageX0, HorizontalSeparation);
      Y0 := CeilDivide(Codestream.ImageY0, VerticalSeparation);
      Width := CeilDivide(Codestream.ImageX1, HorizontalSeparation) - X0;
      Height := CeilDivide(Codestream.ImageY1, VerticalSeparation) - Y0;
      Planes[Index].Precision := Codestream.Components[Index].Precision;
      if Planes[Index].Precision > 16 then
        Planes[Index].Precision := 16;
      SetLength(Samples, Int64(Width) * Height);
      if Length(Samples) > 0 then
        FillChar(Samples[0], Length(Samples) * SizeOf(Word), 0);
    end;
end;

{ Gathers a code-block's chunks into the decoder's bytes and segments. }
procedure GatherCodeBlock(const Tile: TJpxTile; const Block: TJpxCodeBlock; var Decoder: TJpxBlockDecoder;
  out SegmentCount: LongInt);
var
  Total: SizeInt;
  Chunk, Segment: LongInt;
begin
  Total := 0;
  Chunk := Block.FirstChunk;
  while Chunk >= 0 do
  begin
    Inc(Total, Tile.Chunks[Chunk].Length);
    Chunk := Tile.Chunks[Chunk].Next;
  end;
  if Length(Decoder.Bytes) <> Total then
    SetLength(Decoder.Bytes, Total);
  Total := 0;
  Chunk := Block.FirstChunk;
  while Chunk >= 0 do
  begin
    Move(Tile.Body[Tile.Chunks[Chunk].Offset], Decoder.Bytes[Total], Tile.Chunks[Chunk].Length);
    Inc(Total, Tile.Chunks[Chunk].Length);
    Chunk := Tile.Chunks[Chunk].Next;
  end;
  if Length(Decoder.Segments) < Block.SegmentCount then
    SetLength(Decoder.Segments, Block.SegmentCount);
  SegmentCount := 0;
  Segment := Block.FirstSegment;
  while (Segment >= 0) and (SegmentCount < Block.SegmentCount) do
  begin
    Decoder.Segments[SegmentCount].Passes := Tile.Segments[Segment].Passes;
    Decoder.Segments[SegmentCount].Length := Tile.Segments[Segment].Length;
    Inc(SegmentCount);
    Segment := Tile.Segments[Segment].Next;
  end;
end;

{ Tier 1, region of interest and dequantization for every code-block of
  one tile-component. False if no code-block had any data. }
function DecodeComponentBlocks(var Tile: TJpxTile; Component: LongInt; RegionShift: LongInt;
  var Decoder: TJpxBlockDecoder): Boolean;
var
  ResolutionIndex, BandIndex, PrecinctIndex, PrecinctBandIndex, BlockIndex, Leaf: LongInt;
  Width, Height, Stride, Row, Column, Value, Magnitude, SegmentCount, Bitplanes, Style: LongInt;
  OriginX, OriginY: LongInt;
  Threshold: Int64;
  Reversible: Boolean;
  Scale: Single;
  Source: PLongInt;
  IntegerTarget: PLongInt;
  FloatTarget: PSingle;
begin
  Result := False;
  Style := Tile.Parameters.CodingStyles[Component].CodeBlockStyle;
  Reversible := Tile.Parameters.CodingStyles[Component].Reversible;
  Stride := Tile.Components[Component].X1 - Tile.Components[Component].X0;
  Threshold := PowerOfTwo(RegionShift + 1);
  for ResolutionIndex := 0 to High(Tile.Components[Component].Resolutions) do
    with Tile.Components[Component].Resolutions[ResolutionIndex] do
      for PrecinctIndex := 0 to PrecinctsAcross * PrecinctsDown - 1 do
        for BandIndex := 0 to BandCount - 1 do
        begin
          PrecinctBandIndex := Tile.Precincts[FirstPrecinct + PrecinctIndex].FirstPrecinctBand + BandIndex;
          with Tile.PrecinctBands[PrecinctBandIndex] do
            for Leaf := 0 to CodeBlocksAcross * CodeBlocksDown - 1 do
            begin
              BlockIndex := FirstCodeBlock + Leaf;
              if Tile.CodeBlocks[BlockIndex].PassCount = 0 then
                Continue;
              Result := True;
              Width := Tile.CodeBlocks[BlockIndex].X1 - Tile.CodeBlocks[BlockIndex].X0;
              Height := Tile.CodeBlocks[BlockIndex].Y1 - Tile.CodeBlocks[BlockIndex].Y0;
              Bitplanes := Bands[BandIndex].MagnitudeBitplanes + RegionShift -
                Tile.CodeBlocks[BlockIndex].ZeroBitplanes;
              GatherCodeBlock(Tile, Tile.CodeBlocks[BlockIndex], Decoder, SegmentCount);
              DecodeCodeBlock(Decoder, Width, Height, Bands[BandIndex].Orientation, Style, Bitplanes,
                Tile.CodeBlocks[BlockIndex].PassCount, SegmentCount);
              OriginX := Tile.CodeBlocks[BlockIndex].X0 - Bands[BandIndex].X0 + Bands[BandIndex].OffsetX;
              OriginY := Tile.CodeBlocks[BlockIndex].Y0 - Bands[BandIndex].Y0 + Bands[BandIndex].OffsetY;
              if (OriginX < 0) or (OriginY < 0) or (OriginX + Width > Stride) or
                (OriginY + Height > Tile.Components[Component].Y1 - Tile.Components[Component].Y0) then
                Continue;
              Scale := Bands[BandIndex].StepSize * 0.5;
              for Row := 0 to Height - 1 do
              begin
                Source := @Decoder.Coefficients[Row * Width];
                if Reversible then
                  IntegerTarget := @Tile.Components[Component].Integers[(OriginY + Row) * Stride + OriginX]
                else
                  FloatTarget := @Tile.Components[Component].Floats[(OriginY + Row) * Stride + OriginX];
                for Column := 0 to Width - 1 do
                begin
                  Value := Source[Column];
                  if (RegionShift > 0) and (Value <> 0) then
                  begin
                    Magnitude := Abs(Value);
                    if Magnitude >= Threshold then
                    begin
                      Magnitude := Magnitude shr RegionShift;
                      if Value < 0 then Value := -Magnitude else Value := Magnitude;
                    end;
                  end;
                  if Reversible then
                    IntegerTarget[Column] := Value div 2
                  else
                    FloatTarget[Column] := Value * Scale;
                end;
              end;
            end;
        end;
end;

{ Inverse multiple component transform on the first three components. }
function InverseComponentTransform(var Tile: TJpxTile): Boolean;
var
  Index, Count: LongInt;
  Y0, Y1, Y2: LongInt;
  Luma, BlueDifference, RedDifference: Single;
begin
  Result := False;
  if Length(Tile.Components) < 3 then
    Exit;
  for Index := 1 to 2 do
    if (Tile.Components[Index].X0 <> Tile.Components[0].X0) or (Tile.Components[Index].X1 <> Tile.Components[0].X1) or
      (Tile.Components[Index].Y0 <> Tile.Components[0].Y0) or (Tile.Components[Index].Y1 <> Tile.Components[0].Y1) or
      (Tile.Parameters.CodingStyles[Index].Reversible <> Tile.Parameters.CodingStyles[0].Reversible) then
      Exit;
  Count := (Tile.Components[0].X1 - Tile.Components[0].X0) * (Tile.Components[0].Y1 - Tile.Components[0].Y0);
  if Tile.Parameters.CodingStyles[0].Reversible then
    for Index := 0 to Count - 1 do
    begin
      Y0 := Tile.Components[0].Integers[Index];
      Y1 := Tile.Components[1].Integers[Index];
      Y2 := Tile.Components[2].Integers[Index];
      Tile.Components[1].Integers[Index] := Y0 - SarLongint(Y2 + Y1, 2);
      Tile.Components[0].Integers[Index] := Y2 + Tile.Components[1].Integers[Index];
      Tile.Components[2].Integers[Index] := Y1 + Tile.Components[1].Integers[Index];
    end
  else
    for Index := 0 to Count - 1 do
    begin
      Luma := Tile.Components[0].Floats[Index];
      BlueDifference := Tile.Components[1].Floats[Index];
      RedDifference := Tile.Components[2].Floats[Index];
      Tile.Components[0].Floats[Index] := Luma + 1.402 * RedDifference;
      Tile.Components[1].Floats[Index] := Luma - 0.34413 * BlueDifference - 0.71414 * RedDifference;
      Tile.Components[2].Floats[Index] := Luma + 1.772 * BlueDifference;
    end;
  Result := True;
end;

{ DC level shift (or the shift of signed values to unsigned), clamping,
  and the copy into the component's plane. }
procedure StoreComponent(const Codestream: TJpxCodestream; var Tile: TJpxTile; Component: LongInt;
  var Plane: TJpxPlane);
const
  FloatLimit = 1.0e12;
var
  Width, Height, Row, Column, PlaneX, PlaneY, Shift: LongInt;
  Offset, Maximum, Value: Int64;
  FloatValue: Single;
  Reversible: Boolean;
begin
  Width := Tile.Components[Component].X1 - Tile.Components[Component].X0;
  Height := Tile.Components[Component].Y1 - Tile.Components[Component].Y0;
  Offset := PowerOfTwo(Codestream.Components[Component].Precision - 1);
  Maximum := PowerOfTwo(Codestream.Components[Component].Precision) - 1;
  Shift := Codestream.Components[Component].Precision - Plane.Precision;
  Reversible := Tile.Parameters.CodingStyles[Component].Reversible;
  for Row := 0 to Height - 1 do
  begin
    PlaneY := Tile.Components[Component].Y0 + Row - Plane.Y0;
    if (PlaneY < 0) or (PlaneY >= Plane.Height) then
      Continue;
    for Column := 0 to Width - 1 do
    begin
      PlaneX := Tile.Components[Component].X0 + Column - Plane.X0;
      if (PlaneX < 0) or (PlaneX >= Plane.Width) then
        Continue;
      if Reversible then
        Value := Tile.Components[Component].Integers[Row * Width + Column]
      else
      begin
        FloatValue := Tile.Components[Component].Floats[Row * Width + Column];
        if FloatValue > FloatLimit then
          FloatValue := FloatLimit
        else if FloatValue < -FloatLimit then
          FloatValue := -FloatLimit
        else if FloatValue <> FloatValue then
          FloatValue := 0;
        Value := Round(FloatValue);
      end;
      Value := Value + Offset;
      if Value < 0 then
        Value := 0
      else if Value > Maximum then
        Value := Maximum;
      Plane.Samples[PlaneY * Plane.Width + PlaneX] := Word(Value shr Shift);
    end;
  end;
end;

function DecodeTile(const Codestream: TJpxCodestream; TileIndex: LongInt; var Planes: TJpxPlanes): Boolean;
var
  Tile: TJpxTile;
  Index, Component: LongInt;
  Total: SizeInt;
  Decoder: TJpxBlockDecoder;
  Area: Int64;
begin
  Result := False;
  Tile := Default(TJpxTile);
  Tile.Index := TileIndex;
  CopyParameters(Codestream.Main, Tile.Parameters);
  with Codestream.Tiles[TileIndex] do
  begin
    if BodyCount = 0 then
      Exit;
    for Index := 0 to HeaderMarkerCount - 1 do
      ApplyParameterMarker(Tile.Parameters, Codestream, HeaderMarkers[Index].Marker, HeaderMarkers[Index].Offset,
        HeaderMarkers[Index].Length, True);
    for Component := 0 to Codestream.ComponentCount - 1 do
      if not Tile.Parameters.CodingStyles[Component].Defined or not Tile.Parameters.Quantizations[Component].Defined then
        Exit;
    Total := 0;
    for Index := 0 to BodyCount - 1 do
      Inc(Total, Bodies[Index].Length);
    SetLength(Tile.Body, Total);
    Total := 0;
    for Index := 0 to BodyCount - 1 do
    begin
      Move(Codestream.Data[Bodies[Index].Offset], Tile.Body[Total], Bodies[Index].Length);
      Inc(Total, Bodies[Index].Length);
    end;
    BuildTileGeometry(Codestream, Tile);
    DecodeTilePackets(Codestream, Tile, PacketHeaders, PacketHeaderLength, SeparatePacketHeaders);
  end;
  Decoder := Default(TJpxBlockDecoder);
  for Component := 0 to Codestream.ComponentCount - 1 do
    with Tile.Components[Component] do
    begin
      Area := Int64(X1 - X0) * (Y1 - Y0);
      if Tile.Parameters.CodingStyles[Component].Reversible then
        SetLength(Integers, Area)
      else
        SetLength(Floats, Area);
      { Without any coefficients the transform would only turn zeros into
        zeros. }
      if DecodeComponentBlocks(Tile, Component, Tile.Parameters.RegionShifts[Component], Decoder) and
        (Area > 0) then
        if Tile.Parameters.CodingStyles[Component].Reversible then
          InverseWaveletInteger(PLongInt(Integers), X1 - X0, Resolutions)
        else
          InverseWaveletFloat(PSingle(Floats), X1 - X0, Resolutions);
    end;
  if Tile.Parameters.MultipleComponentTransform then
    Result := InverseComponentTransform(Tile);
  for Component := 0 to Codestream.ComponentCount - 1 do
  begin
    StoreComponent(Codestream, Tile, Component, Planes[Component]);
    Tile.Components[Component].Integers := nil;
    Tile.Components[Component].Floats := nil;
  end;
end;

end.
