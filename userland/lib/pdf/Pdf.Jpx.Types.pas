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
  The records the JPEG 2000 (ITU-T T.800) decoder units share: what the
  codestream markers say (image and tile sizes, coding styles,
  quantization, progression changes), where each tile's data lies, the
  structures a tile is cut into while it is decoded (resolutions, bands,
  precincts, code-blocks, tag trees) and the decoded component planes.
  Also the limits that keep a hostile file from asking for too much
  memory or work, and small integer helpers.
}
unit Pdf.Jpx.Types;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  JpxMaxDecompositionLevels = 32;
  JpxMaxQuantizationSteps = 3 * JpxMaxDecompositionLevels + 1;
  JpxMaxDimension = 65535;
  JpxMaxSamples = 1 shl 28;
  JpxMaxTiles = 65535;
  JpxMaxProgressionChanges = 256;
  { Per tile: precincts, code-blocks, tag tree nodes, codeword segments. }
  JpxMaxPrecincts = 1 shl 22;
  JpxMaxCodeBlocks = 1 shl 22;
  JpxMaxTagNodes = 1 shl 23;
  JpxMaxSegments = 1 shl 23;
  { Magnitude bit-planes a code-block may have and still fit a LongInt. }
  JpxMaxBitplanes = 30;
  JpxMaxPasses = 3 * JpxMaxBitplanes - 2;

  { Code-block style bits (COD/COC SPcod). }
  JpxStyleBypass = $01;
  JpxStyleReset = $02;
  JpxStyleTerminateAll = $04;
  JpxStyleVerticallyCausal = $08;
  JpxStylePredictable = $10;
  JpxStyleSegmentationSymbols = $20;

  { Progression orders. }
  JpxOrderLayerResolutionComponentPosition = 0;
  JpxOrderResolutionLayerComponentPosition = 1;
  JpxOrderResolutionPositionComponentLayer = 2;
  JpxOrderPositionComponentResolutionLayer = 3;
  JpxOrderComponentPositionResolutionLayer = 4;

  { Band orientations. }
  JpxBandLowLow = 0;
  JpxBandHighLow = 1;
  JpxBandLowHigh = 2;
  JpxBandHighHigh = 3;

type
  EJpxError = class(Exception);

  TJpxCodingStyle = record
    DecompositionLevels: LongInt;
    CodeBlockWidthExponent: LongInt;
    CodeBlockHeightExponent: LongInt;
    CodeBlockStyle: LongInt;
    Reversible: Boolean;
    PrecinctWidthExponents: array[0..JpxMaxDecompositionLevels] of Byte;
    PrecinctHeightExponents: array[0..JpxMaxDecompositionLevels] of Byte;
    { Set by a COC at the current level, so a COD there leaves it alone. }
    FromComponentMarker: Boolean;
    Defined: Boolean;
  end;

  TJpxQuantization = record
    { 0 none (reversible), 1 scalar derived, 2 scalar expounded. }
    Style: LongInt;
    GuardBits: LongInt;
    StepCount: LongInt;
    Exponents: array[0..JpxMaxQuantizationSteps - 1] of Byte;
    Mantissas: array[0..JpxMaxQuantizationSteps - 1] of Word;
    FromComponentMarker: Boolean;
    Defined: Boolean;
  end;

  TJpxProgressionChange = record
    ResolutionStart: LongInt;
    ComponentStart: LongInt;
    LayerEnd: LongInt;
    ResolutionEnd: LongInt;
    ComponentEnd: LongInt;
    Order: LongInt;
  end;

  { What COD, COC, QCD, QCC, RGN and POC say, for the main header or one
    tile. }
  TJpxParameters = record
    ProgressionOrder: LongInt;
    LayerCount: LongInt;
    MultipleComponentTransform: Boolean;
    UseStartOfPacketMarkers: Boolean;
    UseEndOfPacketHeaderMarkers: Boolean;
    CodingStyleDefined: Boolean;
    CodingStyles: array of TJpxCodingStyle;
    Quantizations: array of TJpxQuantization;
    RegionShifts: array of LongInt;
    ProgressionChanges: array of TJpxProgressionChange;
    ProgressionChangesFromTile: Boolean;
  end;

  TJpxComponentSize = record
    Precision: LongInt;
    Signed: Boolean;
    HorizontalSeparation: LongInt;
    VerticalSeparation: LongInt;
  end;

  TJpxMarkerSegment = record
    Marker: Word;
    { The segment's body, after its length field. }
    Offset: SizeInt;
    Length: SizeInt;
  end;

  TJpxByteRange = record
    Offset: SizeInt;
    Length: SizeInt;
  end;

  TJpxTileRecord = record
    HeaderMarkers: array of TJpxMarkerSegment;
    HeaderMarkerCount: LongInt;
    Bodies: array of TJpxByteRange;
    BodyCount: LongInt;
    { Packet headers carried by PPM or PPT, in order. }
    PacketHeaders: TBytes;
    PacketHeaderLength: SizeInt;
    SeparatePacketHeaders: Boolean;
  end;

  TJpxCodestream = record
    Data: PByte;
    DataLength: SizeInt;
    ImageX0, ImageY0, ImageX1, ImageY1: LongInt;
    TileX0, TileY0, TileWidth, TileHeight: LongInt;
    TilesAcross, TilesDown: LongInt;
    ComponentCount: LongInt;
    Components: array of TJpxComponentSize;
    Main: TJpxParameters;
    Tiles: array of TJpxTileRecord;
    TilePartCount: LongInt;
  end;

  { One decoded component at its own resolution: values brought to
    unsigned, at most 16 bits (Precision). }
  TJpxPlane = record
    X0, Y0: LongInt;
    Width, Height: LongInt;
    Precision: LongInt;
    Samples: array of Word;
  end;
  TJpxPlanes = array of TJpxPlane;

  { Tile decoding structures. }

  TJpxBand = record
    Orientation: LongInt;
    X0, Y0, X1, Y1: LongInt;
    { Where the band sits in the tile-component's coefficient array. }
    OffsetX, OffsetY: LongInt;
    MagnitudeBitplanes: LongInt;
    StepSize: Single;
    CodeBlockWidthExponent, CodeBlockHeightExponent: LongInt;
  end;

  TJpxResolution = record
    X0, Y0, X1, Y1: LongInt;
    PrecinctWidthExponent, PrecinctHeightExponent: LongInt;
    PrecinctsAcross, PrecinctsDown: LongInt;
    BandCount: LongInt;
    Bands: array[0..2] of TJpxBand;
    FirstPrecinct: LongInt;
  end;

  TJpxTileComponent = record
    X0, Y0, X1, Y1: LongInt;
    DecompositionLevels: LongInt;
    Resolutions: array of TJpxResolution;
    Integers: array of LongInt;
    Floats: array of Single;
  end;

  { One band's share of one precinct. }
  TJpxPrecinctBand = record
    CodeBlocksAcross, CodeBlocksDown: LongInt;
    FirstCodeBlock: LongInt;
    InclusionTree: LongInt;
    ZeroBitplaneTree: LongInt;
  end;

  TJpxPrecinct = record
    LayersDone: LongInt;
    FirstPrecinctBand: LongInt;
    { Where the progression orders that walk positions visit it. }
    PositionX, PositionY: Int64;
  end;

  TJpxCodeBlock = record
    X0, Y0, X1, Y1: LongInt;
    Included: Boolean;
    LengthBits: LongInt;
    ZeroBitplanes: LongInt;
    PassCount: LongInt;
    SegmentCount: LongInt;
    FirstSegment, LastSegment: LongInt;
    FirstChunk, LastChunk: LongInt;
  end;

  TJpxSegment = record
    MaxPasses: LongInt;
    Passes: LongInt;
    Length: LongInt;
    Next: LongInt;
  end;

  TJpxChunk = record
    Offset: LongInt;
    Length: LongInt;
    Next: LongInt;
  end;

  TJpxTagNode = record
    Value: LongInt;
    Low: LongInt;
    Parent: LongInt;
  end;

  TJpxTile = record
    Index: LongInt;
    X0, Y0, X1, Y1: LongInt;
    Parameters: TJpxParameters;
    Components: array of TJpxTileComponent;
    Precincts: array of TJpxPrecinct;
    PrecinctBands: array of TJpxPrecinctBand;
    CodeBlocks: array of TJpxCodeBlock;
    TagNodes: array of TJpxTagNode;
    Segments: array of TJpxSegment;
    SegmentCount: LongInt;
    Chunks: array of TJpxChunk;
    ChunkCount: LongInt;
    Body: TBytes;
  end;

function CeilDivide(A, B: Int64): Int64; inline;
function FloorDivide(A, B: Int64): Int64; inline;
function PowerOfTwo(Exponent: LongInt): Int64; inline;
function FloorLog2(Value: LongInt): LongInt;
function MinInt64(A, B: Int64): Int64; inline;
function MaxInt64(A, B: Int64): Int64; inline;
procedure JpxFail(const Message: string);

implementation

function CeilDivide(A, B: Int64): Int64;
begin
  if A >= 0 then
    Result := (A + B - 1) div B
  else
    Result := -((-A) div B);
end;

function FloorDivide(A, B: Int64): Int64;
begin
  if A >= 0 then
    Result := A div B
  else
    Result := -((-A + B - 1) div B);
end;

function PowerOfTwo(Exponent: LongInt): Int64;
begin
  if Exponent > 62 then
    Exponent := 62;
  if Exponent < 0 then
    Exponent := 0;
  Result := Int64(1) shl Exponent;
end;

function FloorLog2(Value: LongInt): LongInt;
begin
  Result := 0;
  while Value > 1 do
  begin
    Value := Value shr 1;
    Inc(Result);
  end;
end;

function MinInt64(A, B: Int64): Int64;
begin
  if A < B then
    Result := A
  else
    Result := B;
end;

function MaxInt64(A, B: Int64): Int64;
begin
  if A > B then
    Result := A
  else
    Result := B;
end;

procedure JpxFail(const Message: string);
begin
  raise EJpxError.Create(Message);
end;

end.
