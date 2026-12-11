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
  JPEG 2000 packets (T.800 B.9, B.10): the bit-stuffed packet header with
  its tag trees (inclusion and zero bit-planes), pass counts, length
  indicators and codeword segments, then the packet body, whose bytes are
  handed to each code-block as chunks of its segments. SOP and EPH
  markers are skipped; headers may come from PPM or PPT instead of the
  tile data. The order packets come in lives in Pdf.Jpx.Progression.
}
unit Pdf.Jpx.Packets;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils, Pdf.Jpx.Types;

type
  TJpxContribution = record
    CodeBlock: LongInt;
    Segment: LongInt;
    Length: LongInt;
  end;

  TJpxPacketReader = record
    { Where packet headers are read: the tile body, or the PPM/PPT bytes. }
    HeaderData: PByte;
    HeaderPosition: SizeInt;
    HeaderFinish: SizeInt;
    Separate: Boolean;
    BodyPosition: SizeInt;
    BodyFinish: SizeInt;
    { Header bit reader. }
    Current: LongWord;
    BitsLeft: LongInt;
    Overrun: Boolean;
    Contributions: array of TJpxContribution;
  end;

procedure StartPacketReader(out Reader: TJpxPacketReader; var Tile: TJpxTile; const Headers: TBytes;
  HeaderLength: SizeInt; Separate: Boolean);
{ Reads the packet of one precinct of one resolution of one component.
  False when the data has run out (the tile stops there). }
function ReadPacket(var Reader: TJpxPacketReader; var Tile: TJpxTile; Component, Resolution,
  Precinct, Layer: LongInt): Boolean;

implementation

procedure StartPacketReader(out Reader: TJpxPacketReader; var Tile: TJpxTile; const Headers: TBytes;
  HeaderLength: SizeInt; Separate: Boolean);
begin
  Reader := Default(TJpxPacketReader);
  Reader.Separate := Separate;
  Reader.BodyPosition := 0;
  Reader.BodyFinish := Length(Tile.Body);
  if Separate then
  begin
    Reader.HeaderData := PByte(Headers);
    Reader.HeaderPosition := 0;
    Reader.HeaderFinish := HeaderLength;
  end;
end;

function ReadBit(var Reader: TJpxPacketReader): LongInt; inline;
begin
  if Reader.BitsLeft = 0 then
  begin
    if Reader.Current = $FF then
      Reader.BitsLeft := 7
    else
      Reader.BitsLeft := 8;
    if Reader.HeaderPosition < Reader.HeaderFinish then
      Reader.Current := Reader.HeaderData[Reader.HeaderPosition]
    else
    begin
      Reader.Current := 0;
      Reader.Overrun := True;
    end;
    Inc(Reader.HeaderPosition);
  end;
  Dec(Reader.BitsLeft);
  Result := (Reader.Current shr Reader.BitsLeft) and 1;
end;

function ReadBits(var Reader: TJpxPacketReader; Count: LongInt): LongInt;
begin
  Result := 0;
  while Count > 0 do
  begin
    Result := (Result shl 1) or ReadBit(Reader);
    Dec(Count);
  end;
end;

{ T.800 B.10.2: is the leaf's value below Threshold? Learns as it reads. }
function DecodeTagTree(var Reader: TJpxPacketReader; var Tile: TJpxTile; FirstNode, Leaf,
  Threshold: LongInt): Boolean;
var
  Path: array[0..39] of LongInt;
  Depth, Node, Low: LongInt;
begin
  Depth := 0;
  Node := FirstNode + Leaf;
  while (Node >= 0) and (Depth <= High(Path)) do
  begin
    Path[Depth] := Node;
    Inc(Depth);
    Node := Tile.TagNodes[Node].Parent;
  end;
  Low := 0;
  while Depth > 0 do
  begin
    Dec(Depth);
    Node := Path[Depth];
    if Low > Tile.TagNodes[Node].Low then
      Tile.TagNodes[Node].Low := Low
    else
      Low := Tile.TagNodes[Node].Low;
    while (Low < Threshold) and (Low < Tile.TagNodes[Node].Value) do
      if ReadBit(Reader) <> 0 then
        Tile.TagNodes[Node].Value := Low
      else
        Inc(Low);
    Tile.TagNodes[Node].Low := Low;
  end;
  Result := Tile.TagNodes[FirstNode + Leaf].Value < Threshold;
end;

{ T.800 Table B.4. }
function ReadPassCount(var Reader: TJpxPacketReader): LongInt;
begin
  if ReadBit(Reader) = 0 then
    Exit(1);
  if ReadBit(Reader) = 0 then
    Exit(2);
  Result := ReadBits(Reader, 2);
  if Result < 3 then
    Exit(3 + Result);
  Result := ReadBits(Reader, 5);
  if Result < 31 then
    Exit(6 + Result);
  Result := 37 + ReadBits(Reader, 7);
end;

function AddSegment(var Tile: TJpxTile; var Block: TJpxCodeBlock; Style: LongInt): LongInt;
var
  MaxPasses, Previous: LongInt;
begin
  if Tile.SegmentCount >= JpxMaxSegments then
    JpxFail('JPEG 2000 tile has too many codeword segments');
  if Tile.SegmentCount >= Length(Tile.Segments) then
    SetLength(Tile.Segments, Tile.SegmentCount * 2 + 64);
  { T.800 D.4: where the codeword segments end. }
  if (Style and JpxStyleTerminateAll) <> 0 then
    MaxPasses := 1
  else if (Style and JpxStyleBypass) <> 0 then
  begin
    if Block.LastSegment < 0 then
      MaxPasses := 10
    else
    begin
      Previous := Tile.Segments[Block.LastSegment].MaxPasses;
      if (Previous = 1) or (Previous = 10) then
        MaxPasses := 2
      else
        MaxPasses := 1;
    end;
  end
  else
    MaxPasses := JpxMaxPasses + 1;
  Result := Tile.SegmentCount;
  Inc(Tile.SegmentCount);
  Tile.Segments[Result].MaxPasses := MaxPasses;
  Tile.Segments[Result].Passes := 0;
  Tile.Segments[Result].Length := 0;
  Tile.Segments[Result].Next := -1;
  if Block.LastSegment >= 0 then
    Tile.Segments[Block.LastSegment].Next := Result
  else
    Block.FirstSegment := Result;
  Block.LastSegment := Result;
  Inc(Block.SegmentCount);
end;

procedure AddContribution(var Reader: TJpxPacketReader; var Count: LongInt; CodeBlock, Segment,
  Length: LongInt);
begin
  if Count >= System.Length(Reader.Contributions) then
    SetLength(Reader.Contributions, Count * 2 + 32);
  Reader.Contributions[Count].CodeBlock := CodeBlock;
  Reader.Contributions[Count].Segment := Segment;
  Reader.Contributions[Count].Length := Length;
  Inc(Count);
end;

procedure AddChunk(var Tile: TJpxTile; var Block: TJpxCodeBlock; Offset, Length: LongInt);
begin
  if Tile.ChunkCount >= JpxMaxSegments then
    JpxFail('JPEG 2000 tile has too many chunks');
  if Tile.ChunkCount >= System.Length(Tile.Chunks) then
    SetLength(Tile.Chunks, Tile.ChunkCount * 2 + 64);
  Tile.Chunks[Tile.ChunkCount].Offset := Offset;
  Tile.Chunks[Tile.ChunkCount].Length := Length;
  Tile.Chunks[Tile.ChunkCount].Next := -1;
  if Block.LastChunk >= 0 then
    Tile.Chunks[Block.LastChunk].Next := Tile.ChunkCount
  else
    Block.FirstChunk := Tile.ChunkCount;
  Block.LastChunk := Tile.ChunkCount;
  Inc(Tile.ChunkCount);
end;

{ Reads one code-block's part of the packet header. }
function ReadCodeBlockHeader(var Reader: TJpxPacketReader; var Tile: TJpxTile;
  const PrecinctBand: TJpxPrecinctBand; Leaf, Layer, Style: LongInt; var Count: LongInt): Boolean;
var
  BlockIndex, NewPasses, Threshold, Segment, SegmentPasses, Bits, Increment: LongInt;
  SegmentLength: Int64;
begin
  Result := False;
  BlockIndex := PrecinctBand.FirstCodeBlock + Leaf;
  with Tile.CodeBlocks[BlockIndex] do
  begin
    if not Included then
    begin
      if not DecodeTagTree(Reader, Tile, PrecinctBand.InclusionTree, Leaf, Layer + 1) then
        Exit(True);
      Threshold := 1;
      while not DecodeTagTree(Reader, Tile, PrecinctBand.ZeroBitplaneTree, Leaf, Threshold) do
      begin
        Inc(Threshold);
        if Threshold > 80 then
          Exit;
      end;
      ZeroBitplanes := Threshold - 1;
      LengthBits := 3;
      Included := True;
    end
    else if ReadBit(Reader) = 0 then
      Exit(True);
    NewPasses := ReadPassCount(Reader);
    if PassCount + NewPasses > JpxMaxPasses + 1 then
      Exit;
    Increment := 0;
    while ReadBit(Reader) <> 0 do
    begin
      Inc(Increment);
      if Increment > 32 then
        Exit;
    end;
    Inc(LengthBits, Increment);
    if LengthBits > 32 then
      Exit;
    Segment := LastSegment;
    if (Segment < 0) or (Tile.Segments[Segment].Passes >= Tile.Segments[Segment].MaxPasses) then
      Segment := AddSegment(Tile, Tile.CodeBlocks[BlockIndex], Style);
    repeat
      SegmentPasses := Tile.Segments[Segment].MaxPasses - Tile.Segments[Segment].Passes;
      if SegmentPasses > NewPasses then
        SegmentPasses := NewPasses;
      Bits := LengthBits + FloorLog2(SegmentPasses);
      if Bits > 31 then
        Exit;
      SegmentLength := ReadBits(Reader, Bits);
      Inc(Tile.Segments[Segment].Passes, SegmentPasses);
      Inc(PassCount, SegmentPasses);
      AddContribution(Reader, Count, BlockIndex, Segment, SegmentLength);
      Dec(NewPasses, SegmentPasses);
      if NewPasses > 0 then
        Segment := AddSegment(Tile, Tile.CodeBlocks[BlockIndex], Style);
    until NewPasses <= 0;
  end;
  Result := True;
end;

function ReadPacket(var Reader: TJpxPacketReader; var Tile: TJpxTile; Component, Resolution,
  Precinct, Layer: LongInt): Boolean;
var
  Count, BandIndex, Leaf, Index, Style, Available: LongInt;
  PrecinctBandIndex: LongInt;
  Body: PByte;
begin
  Result := False;
  Body := PByte(Tile.Body);
  { SOP marker segment before the packet. }
  if Tile.Parameters.UseStartOfPacketMarkers and (Reader.BodyPosition + 6 <= Reader.BodyFinish) and
    (Body[Reader.BodyPosition] = $FF) and (Body[Reader.BodyPosition + 1] = $91) then
    Inc(Reader.BodyPosition, 6);
  if not Reader.Separate then
  begin
    Reader.HeaderData := Body;
    Reader.HeaderPosition := Reader.BodyPosition;
    Reader.HeaderFinish := Reader.BodyFinish;
  end;
  if Reader.HeaderPosition >= Reader.HeaderFinish then
    Exit;
  Reader.Current := 0;
  Reader.BitsLeft := 0;
  Reader.Overrun := False;
  Count := 0;
  Style := Tile.Parameters.CodingStyles[Component].CodeBlockStyle;
  if ReadBit(Reader) <> 0 then
    with Tile.Components[Component].Resolutions[Resolution] do
      for BandIndex := 0 to BandCount - 1 do
      begin
        PrecinctBandIndex := Tile.Precincts[FirstPrecinct + Precinct].FirstPrecinctBand + BandIndex;
        with Tile.PrecinctBands[PrecinctBandIndex] do
          for Leaf := 0 to CodeBlocksAcross * CodeBlocksDown - 1 do
          begin
            if not ReadCodeBlockHeader(Reader, Tile, Tile.PrecinctBands[PrecinctBandIndex], Leaf, Layer,
              Style, Count) then
              Exit;
            if Reader.Overrun then
              Exit;
          end;
      end;
  if Reader.Overrun then
    Exit;
  { The header ends on a byte boundary; a final 0xFF takes a stuffed byte. }
  if Reader.Current = $FF then
    Inc(Reader.HeaderPosition);
  if Reader.HeaderPosition > Reader.HeaderFinish then
    Exit;
  if Tile.Parameters.UseEndOfPacketHeaderMarkers and (Reader.HeaderPosition + 2 <= Reader.HeaderFinish) and
    (Reader.HeaderData[Reader.HeaderPosition] = $FF) and (Reader.HeaderData[Reader.HeaderPosition + 1] = $92) then
    Inc(Reader.HeaderPosition, 2);
  if not Reader.Separate then
    Reader.BodyPosition := Reader.HeaderPosition;
  { The body: each contribution's bytes, in header order. }
  Result := True;
  for Index := 0 to Count - 1 do
    with Reader.Contributions[Index] do
    begin
      Available := Reader.BodyFinish - Reader.BodyPosition;
      if Length > Available then
      begin
        Length := Available;
        Result := False;
      end;
      if Length > 0 then
      begin
        AddChunk(Tile, Tile.CodeBlocks[CodeBlock], Reader.BodyPosition, Length);
        Inc(Tile.Segments[Segment].Length, Length);
        Inc(Reader.BodyPosition, Length);
      end;
    end;
end;

end.
