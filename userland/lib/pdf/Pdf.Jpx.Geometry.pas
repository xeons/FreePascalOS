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
  Cuts a JPEG 2000 tile into what its packets talk about (T.800 B.2 to
  B.9): for each component the tile-component, its resolutions, their
  bands (with the quantization step and bit-plane count of E.1), the
  precinct partition, each precinct's code-blocks and the two tag trees
  per precinct and band. A first pass counts, so a hostile header is
  refused before anything large is allocated.
}
unit Pdf.Jpx.Geometry;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils, Pdf.Jpx.Types;

{ Fills Tile's structures for tile Tile.Index; Tile.Parameters must be set. }
procedure BuildTileGeometry(const Codestream: TJpxCodestream; var Tile: TJpxTile);

implementation

type
  TGeometryCounts = record
    Precincts: Int64;
    PrecinctBands: Int64;
    CodeBlocks: Int64;
    TagNodes: Int64;
  end;

function TagTreeNodeCount(Across, Down: Int64): Int64;
begin
  Result := 0;
  if (Across <= 0) or (Down <= 0) then
    Exit;
  repeat
    Inc(Result, Across * Down);
    if (Across = 1) and (Down = 1) then
      Break;
    Across := (Across + 1) div 2;
    Down := (Down + 1) div 2;
  until False;
end;

{ Lays out a tag tree's nodes from FirstNode on: leaves first, then each
  level above, a node's parent covering its 2x2 square. }
procedure BuildTagTree(var Tile: TJpxTile; FirstNode, Across, Down: LongInt);
var
  LevelStart, LevelAcross, LevelDown, NextStart, NextAcross, X, Y, Node: LongInt;
begin
  LevelStart := FirstNode;
  LevelAcross := Across;
  LevelDown := Down;
  repeat
    NextStart := LevelStart + LevelAcross * LevelDown;
    NextAcross := (LevelAcross + 1) div 2;
    for Y := 0 to LevelDown - 1 do
      for X := 0 to LevelAcross - 1 do
      begin
        Node := LevelStart + Y * LevelAcross + X;
        Tile.TagNodes[Node].Value := High(LongInt);
        Tile.TagNodes[Node].Low := 0;
        if (LevelAcross = 1) and (LevelDown = 1) then
          Tile.TagNodes[Node].Parent := -1
        else
          Tile.TagNodes[Node].Parent := NextStart + (Y div 2) * NextAcross + X div 2;
      end;
    if (LevelAcross = 1) and (LevelDown = 1) then
      Break;
    LevelStart := NextStart;
    LevelAcross := NextAcross;
    LevelDown := (LevelDown + 1) div 2;
  until False;
end;

procedure SetBandQuantization(var Band: TJpxBand; const Quantization: TJpxQuantization;
  const Size: TJpxComponentSize; Resolution: LongInt);
var
  StepIndex, Exponent, Mantissa, Gain, DynamicRange: LongInt;
begin
  if Quantization.Style = 1 then
  begin
    Exponent := Quantization.Exponents[0];
    if Resolution > 0 then
      Exponent := Exponent - Resolution + 1;
    if Exponent < 0 then
      Exponent := 0;
    Mantissa := Quantization.Mantissas[0];
  end
  else
  begin
    if Resolution = 0 then
      StepIndex := 0
    else
      StepIndex := 3 * (Resolution - 1) + Band.Orientation;
    if StepIndex >= Quantization.StepCount then
      StepIndex := Quantization.StepCount - 1;
    Exponent := Quantization.Exponents[StepIndex];
    Mantissa := Quantization.Mantissas[StepIndex];
  end;
  case Band.Orientation of
    JpxBandLowLow: Gain := 0;
    JpxBandHighHigh: Gain := 2;
  else
    Gain := 1;
  end;
  DynamicRange := Size.Precision + Gain;
  Band.MagnitudeBitplanes := Quantization.GuardBits + Exponent - 1;
  Band.StepSize := (1.0 + Mantissa / 2048.0);
  if DynamicRange - Exponent >= 0 then
    Band.StepSize := Band.StepSize * PowerOfTwo(DynamicRange - Exponent)
  else
    Band.StepSize := Band.StepSize / PowerOfTwo(Exponent - DynamicRange);
end;

procedure BuildTileGeometry(const Codestream: TJpxCodestream; var Tile: TJpxTile);
var
  Counts: TGeometryCounts;
  Pass, ComponentIndex, ResolutionIndex, BandIndex, Levels, ReductionLevels: LongInt;
  TileColumn, TileRow: LongInt;
  PrecinctX, PrecinctY, BlockX, BlockY, Across, Down: LongInt;
  BlockWidthExponent, BlockHeightExponent: LongInt;
  BandShift, BandOffsetX, BandOffsetY: LongInt;
  GroupX0, GroupY0, GroupWidth, GroupHeight: Int64;
  RegionX0, RegionY0, RegionX1, RegionY1, FirstBlockX, FirstBlockY: Int64;
  PrecinctStartX, PrecinctStartY: Int64;
  Divisor: Int64;
  Filling: Boolean;
  Size: TJpxComponentSize;
  Style: TJpxCodingStyle;
  NextPrecinct, NextPrecinctBand, NextCodeBlock, NextTagNode, PrecinctIndex, PrecinctBandIndex: LongInt;
  BlockIndex: LongInt;
begin
  TileColumn := Tile.Index mod Codestream.TilesAcross;
  TileRow := Tile.Index div Codestream.TilesAcross;
  Tile.X0 := MaxInt64(Int64(Codestream.TileX0) + Int64(TileColumn) * Codestream.TileWidth, Codestream.ImageX0);
  Tile.Y0 := MaxInt64(Int64(Codestream.TileY0) + Int64(TileRow) * Codestream.TileHeight, Codestream.ImageY0);
  Tile.X1 := MinInt64(Int64(Codestream.TileX0) + Int64(TileColumn + 1) * Codestream.TileWidth, Codestream.ImageX1);
  Tile.Y1 := MinInt64(Int64(Codestream.TileY0) + Int64(TileRow + 1) * Codestream.TileHeight, Codestream.ImageY1);
  SetLength(Tile.Components, Codestream.ComponentCount);
  Counts := Default(TGeometryCounts);
  NextPrecinct := 0;
  NextPrecinctBand := 0;
  NextCodeBlock := 0;
  NextTagNode := 0;
  for Pass := 0 to 1 do
  begin
    Filling := Pass = 1;
    if Filling then
    begin
      if (Counts.Precincts > JpxMaxPrecincts) or (Counts.CodeBlocks > JpxMaxCodeBlocks) or
        (Counts.TagNodes > JpxMaxTagNodes) then
        JpxFail('JPEG 2000 tile has too many code-blocks');
      SetLength(Tile.Precincts, Counts.Precincts);
      SetLength(Tile.PrecinctBands, Counts.PrecinctBands);
      SetLength(Tile.CodeBlocks, Counts.CodeBlocks);
      SetLength(Tile.TagNodes, Counts.TagNodes);
    end;
    for ComponentIndex := 0 to Codestream.ComponentCount - 1 do
    begin
      Size := Codestream.Components[ComponentIndex];
      Style := Tile.Parameters.CodingStyles[ComponentIndex];
      Levels := Style.DecompositionLevels;
      with Tile.Components[ComponentIndex] do
      begin
        X0 := CeilDivide(Tile.X0, Size.HorizontalSeparation);
        Y0 := CeilDivide(Tile.Y0, Size.VerticalSeparation);
        X1 := CeilDivide(Tile.X1, Size.HorizontalSeparation);
        Y1 := CeilDivide(Tile.Y1, Size.VerticalSeparation);
        DecompositionLevels := Levels;
        if not Filling then
          SetLength(Resolutions, Levels + 1);
      end;
      for ResolutionIndex := 0 to Levels do
        with Tile.Components[ComponentIndex], Resolutions[ResolutionIndex] do
        begin
          ReductionLevels := Levels - ResolutionIndex;
          Divisor := PowerOfTwo(ReductionLevels);
          Resolutions[ResolutionIndex].X0 := CeilDivide(Tile.Components[ComponentIndex].X0, Divisor);
          Resolutions[ResolutionIndex].Y0 := CeilDivide(Tile.Components[ComponentIndex].Y0, Divisor);
          Resolutions[ResolutionIndex].X1 := CeilDivide(Tile.Components[ComponentIndex].X1, Divisor);
          Resolutions[ResolutionIndex].Y1 := CeilDivide(Tile.Components[ComponentIndex].Y1, Divisor);
          PrecinctWidthExponent := Style.PrecinctWidthExponents[ResolutionIndex];
          PrecinctHeightExponent := Style.PrecinctHeightExponents[ResolutionIndex];
          if (Resolutions[ResolutionIndex].X1 > Resolutions[ResolutionIndex].X0) and
            (Resolutions[ResolutionIndex].Y1 > Resolutions[ResolutionIndex].Y0) then
          begin
            PrecinctsAcross := CeilDivide(Resolutions[ResolutionIndex].X1, PowerOfTwo(PrecinctWidthExponent)) -
              FloorDivide(Resolutions[ResolutionIndex].X0, PowerOfTwo(PrecinctWidthExponent));
            PrecinctsDown := CeilDivide(Resolutions[ResolutionIndex].Y1, PowerOfTwo(PrecinctHeightExponent)) -
              FloorDivide(Resolutions[ResolutionIndex].Y0, PowerOfTwo(PrecinctHeightExponent));
          end
          else
          begin
            PrecinctsAcross := 0;
            PrecinctsDown := 0;
          end;
          PrecinctStartX := FloorDivide(Resolutions[ResolutionIndex].X0, PowerOfTwo(PrecinctWidthExponent)) *
            PowerOfTwo(PrecinctWidthExponent);
          PrecinctStartY := FloorDivide(Resolutions[ResolutionIndex].Y0, PowerOfTwo(PrecinctHeightExponent)) *
            PowerOfTwo(PrecinctHeightExponent);
          if ResolutionIndex = 0 then
          begin
            BandCount := 1;
            BlockWidthExponent := Style.CodeBlockWidthExponent;
            if BlockWidthExponent > PrecinctWidthExponent then
              BlockWidthExponent := PrecinctWidthExponent;
            BlockHeightExponent := Style.CodeBlockHeightExponent;
            if BlockHeightExponent > PrecinctHeightExponent then
              BlockHeightExponent := PrecinctHeightExponent;
            GroupWidth := PowerOfTwo(PrecinctWidthExponent);
            GroupHeight := PowerOfTwo(PrecinctHeightExponent);
          end
          else
          begin
            BandCount := 3;
            BlockWidthExponent := Style.CodeBlockWidthExponent;
            if BlockWidthExponent > PrecinctWidthExponent - 1 then
              BlockWidthExponent := PrecinctWidthExponent - 1;
            BlockHeightExponent := Style.CodeBlockHeightExponent;
            if BlockHeightExponent > PrecinctHeightExponent - 1 then
              BlockHeightExponent := PrecinctHeightExponent - 1;
            GroupWidth := PowerOfTwo(PrecinctWidthExponent - 1);
            GroupHeight := PowerOfTwo(PrecinctHeightExponent - 1);
            PrecinctStartX := PrecinctStartX div 2;
            PrecinctStartY := PrecinctStartY div 2;
          end;
          if not Filling then
          begin
            Inc(Counts.Precincts, Int64(PrecinctsAcross) * PrecinctsDown);
            Inc(Counts.PrecinctBands, Int64(PrecinctsAcross) * PrecinctsDown * BandCount);
            if Counts.Precincts > JpxMaxPrecincts then
              JpxFail('JPEG 2000 tile has too many precincts');
          end
          else
            FirstPrecinct := NextPrecinct;
          { Bands. }
          for BandIndex := 0 to BandCount - 1 do
            with Bands[BandIndex] do
            begin
              if ResolutionIndex = 0 then
              begin
                Orientation := JpxBandLowLow;
                Bands[BandIndex].X0 := Resolutions[0].X0;
                Bands[BandIndex].Y0 := Resolutions[0].Y0;
                Bands[BandIndex].X1 := Resolutions[0].X1;
                Bands[BandIndex].Y1 := Resolutions[0].Y1;
                OffsetX := 0;
                OffsetY := 0;
              end
              else
              begin
                Orientation := BandIndex + 1;
                BandShift := ReductionLevels + 1;
                if Orientation and 1 <> 0 then
                  BandOffsetX := 1
                else
                  BandOffsetX := 0;
                if Orientation and 2 <> 0 then
                  BandOffsetY := 1
                else
                  BandOffsetY := 0;
                Bands[BandIndex].X0 := CeilDivide(Tile.Components[ComponentIndex].X0 -
                  BandOffsetX * PowerOfTwo(BandShift - 1), PowerOfTwo(BandShift));
                Bands[BandIndex].Y0 := CeilDivide(Tile.Components[ComponentIndex].Y0 -
                  BandOffsetY * PowerOfTwo(BandShift - 1), PowerOfTwo(BandShift));
                Bands[BandIndex].X1 := CeilDivide(Tile.Components[ComponentIndex].X1 -
                  BandOffsetX * PowerOfTwo(BandShift - 1), PowerOfTwo(BandShift));
                Bands[BandIndex].Y1 := CeilDivide(Tile.Components[ComponentIndex].Y1 -
                  BandOffsetY * PowerOfTwo(BandShift - 1), PowerOfTwo(BandShift));
                OffsetX := BandOffsetX * (Resolutions[ResolutionIndex - 1].X1 - Resolutions[ResolutionIndex - 1].X0);
                OffsetY := BandOffsetY * (Resolutions[ResolutionIndex - 1].Y1 - Resolutions[ResolutionIndex - 1].Y0);
              end;
              CodeBlockWidthExponent := BlockWidthExponent;
              CodeBlockHeightExponent := BlockHeightExponent;
              SetBandQuantization(Bands[BandIndex], Tile.Parameters.Quantizations[ComponentIndex], Size,
                ResolutionIndex);
            end;
          { Precincts and their code-blocks. }
          for PrecinctY := 0 to PrecinctsDown - 1 do
            for PrecinctX := 0 to PrecinctsAcross - 1 do
            begin
              PrecinctIndex := NextPrecinct;
              if Filling then
              begin
                Tile.Precincts[PrecinctIndex].LayersDone := 0;
                Tile.Precincts[PrecinctIndex].FirstPrecinctBand := NextPrecinctBand;
                { T.800 B.12.1.3: where position orders reach this precinct. }
                if (PrecinctX = 0) and (Resolutions[ResolutionIndex].X0 mod PowerOfTwo(PrecinctWidthExponent) <> 0) then
                  Tile.Precincts[PrecinctIndex].PositionX := Tile.X0
                else
                  Tile.Precincts[PrecinctIndex].PositionX := (FloorDivide(Resolutions[ResolutionIndex].X0,
                    PowerOfTwo(PrecinctWidthExponent)) + PrecinctX) * PowerOfTwo(PrecinctWidthExponent) *
                    PowerOfTwo(ReductionLevels) * Size.HorizontalSeparation;
                if (PrecinctY = 0) and (Resolutions[ResolutionIndex].Y0 mod PowerOfTwo(PrecinctHeightExponent) <> 0) then
                  Tile.Precincts[PrecinctIndex].PositionY := Tile.Y0
                else
                  Tile.Precincts[PrecinctIndex].PositionY := (FloorDivide(Resolutions[ResolutionIndex].Y0,
                    PowerOfTwo(PrecinctHeightExponent)) + PrecinctY) * PowerOfTwo(PrecinctHeightExponent) *
                    PowerOfTwo(ReductionLevels) * Size.VerticalSeparation;
              end;
              Inc(NextPrecinct);
              for BandIndex := 0 to BandCount - 1 do
                with Bands[BandIndex] do
                begin
                  PrecinctBandIndex := NextPrecinctBand;
                  Inc(NextPrecinctBand);
                  GroupX0 := PrecinctStartX + PrecinctX * GroupWidth;
                  GroupY0 := PrecinctStartY + PrecinctY * GroupHeight;
                  RegionX0 := MaxInt64(GroupX0, Bands[BandIndex].X0);
                  RegionY0 := MaxInt64(GroupY0, Bands[BandIndex].Y0);
                  RegionX1 := MinInt64(GroupX0 + GroupWidth, Bands[BandIndex].X1);
                  RegionY1 := MinInt64(GroupY0 + GroupHeight, Bands[BandIndex].Y1);
                  if (RegionX1 > RegionX0) and (RegionY1 > RegionY0) then
                  begin
                    FirstBlockX := FloorDivide(RegionX0, PowerOfTwo(CodeBlockWidthExponent));
                    FirstBlockY := FloorDivide(RegionY0, PowerOfTwo(CodeBlockHeightExponent));
                    Across := CeilDivide(RegionX1, PowerOfTwo(CodeBlockWidthExponent)) - FirstBlockX;
                    Down := CeilDivide(RegionY1, PowerOfTwo(CodeBlockHeightExponent)) - FirstBlockY;
                  end
                  else
                  begin
                    FirstBlockX := 0;
                    FirstBlockY := 0;
                    Across := 0;
                    Down := 0;
                  end;
                  if not Filling then
                  begin
                    Inc(Counts.CodeBlocks, Int64(Across) * Down);
                    Inc(Counts.TagNodes, 2 * TagTreeNodeCount(Across, Down));
                    if (Counts.CodeBlocks > JpxMaxCodeBlocks) or (Counts.TagNodes > JpxMaxTagNodes) then
                      JpxFail('JPEG 2000 tile has too many code-blocks');
                    Continue;
                  end;
                  with Tile.PrecinctBands[PrecinctBandIndex] do
                  begin
                    CodeBlocksAcross := Across;
                    CodeBlocksDown := Down;
                    FirstCodeBlock := NextCodeBlock;
                    InclusionTree := NextTagNode;
                    ZeroBitplaneTree := NextTagNode + TagTreeNodeCount(Across, Down);
                  end;
                  if Across * Down > 0 then
                  begin
                    BuildTagTree(Tile, NextTagNode, Across, Down);
                    BuildTagTree(Tile, NextTagNode + TagTreeNodeCount(Across, Down), Across, Down);
                    Inc(NextTagNode, 2 * TagTreeNodeCount(Across, Down));
                  end;
                  for BlockY := 0 to Down - 1 do
                    for BlockX := 0 to Across - 1 do
                    begin
                      BlockIndex := NextCodeBlock;
                      Inc(NextCodeBlock);
                      Tile.CodeBlocks[BlockIndex] := Default(TJpxCodeBlock);
                      with Tile.CodeBlocks[BlockIndex] do
                      begin
                        X0 := MaxInt64((FirstBlockX + BlockX) * PowerOfTwo(CodeBlockWidthExponent), RegionX0);
                        Y0 := MaxInt64((FirstBlockY + BlockY) * PowerOfTwo(CodeBlockHeightExponent), RegionY0);
                        X1 := MinInt64((FirstBlockX + BlockX + 1) * PowerOfTwo(CodeBlockWidthExponent), RegionX1);
                        Y1 := MinInt64((FirstBlockY + BlockY + 1) * PowerOfTwo(CodeBlockHeightExponent), RegionY1);
                        FirstSegment := -1;
                        LastSegment := -1;
                        FirstChunk := -1;
                        LastChunk := -1;
                      end;
                    end;
                end;
            end;
        end;
    end;
    if not Filling then
    begin
      NextPrecinct := 0;
      NextPrecinctBand := 0;
      NextCodeBlock := 0;
      NextTagNode := 0;
    end;
  end;
end;

end.
