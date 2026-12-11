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
  Walks a JPEG 2000 codestream (T.800 Annex A): the main header (SIZ and
  the parameter markers, PPM packet headers; TLM, PLM, CRG and COM are
  skipped), then every tile-part (SOT, its header markers, SOD and the
  packet data). Nothing is decoded here: each tile gets the list of its
  header marker segments, the places of its packet data and any packet
  headers moved out to PPM or PPT. A stream cut short keeps the tile-parts
  read so far.
}
unit Pdf.Jpx.Codestream;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils, Pdf.Jpx.Types, Pdf.Jpx.Parameters;

{ False if the main header cannot be read (no SOC and SIZ). Tiles whose
  coding parameters are missing are left out when they are decoded. }
function ReadCodestream(Data: PByte; DataLength: SizeInt; out Codestream: TJpxCodestream): Boolean;

implementation

const
  MarkerStartOfCodestream = $FF4F;
  MarkerImageSize = $FF51;
  MarkerStartOfTile = $FF90;
  MarkerStartOfData = $FF93;
  MarkerPackedMainHeaders = $FF60;
  MarkerPackedTileHeaders = $FF61;

procedure ReadImageSize(var Codestream: TJpxCodestream; var Reader: TJpxReader);
var
  Values: array[0..7] of LongWord;
  Index, Count, Value: LongInt;
  Width, Height: Int64;
begin
  ReadWord(Reader); { capabilities }
  for Index := 0 to 7 do
  begin
    Values[Index] := ReadLong(Reader);
    if Values[Index] > $7FFFFFFF then
      JpxFail('JPEG 2000 image size out of range');
  end;
  Codestream.ImageX1 := Values[0];
  Codestream.ImageY1 := Values[1];
  Codestream.ImageX0 := Values[2];
  Codestream.ImageY0 := Values[3];
  Codestream.TileWidth := Values[4];
  Codestream.TileHeight := Values[5];
  Codestream.TileX0 := Values[6];
  Codestream.TileY0 := Values[7];
  Width := Int64(Codestream.ImageX1) - Codestream.ImageX0;
  Height := Int64(Codestream.ImageY1) - Codestream.ImageY0;
  if (Width <= 0) or (Height <= 0) or (Width > JpxMaxDimension) or (Height > JpxMaxDimension) then
    JpxFail('JPEG 2000 image dimensions out of range');
  if (Codestream.TileWidth <= 0) or (Codestream.TileHeight <= 0) or
    (Codestream.TileX0 > Codestream.ImageX0) or (Codestream.TileY0 > Codestream.ImageY0) or
    (Int64(Codestream.TileX0) + Codestream.TileWidth <= Codestream.ImageX0) or
    (Int64(Codestream.TileY0) + Codestream.TileHeight <= Codestream.ImageY0) then
    JpxFail('JPEG 2000 tile grid out of range');
  Codestream.TilesAcross := CeilDivide(Int64(Codestream.ImageX1) - Codestream.TileX0, Codestream.TileWidth);
  Codestream.TilesDown := CeilDivide(Int64(Codestream.ImageY1) - Codestream.TileY0, Codestream.TileHeight);
  if Int64(Codestream.TilesAcross) * Codestream.TilesDown > JpxMaxTiles then
    JpxFail('JPEG 2000 has too many tiles');
  Count := ReadWord(Reader);
  if (Count = 0) or (Width * Height * Count > JpxMaxSamples) then
    JpxFail('JPEG 2000 image too large');
  Codestream.ComponentCount := Count;
  SetLength(Codestream.Components, Count);
  for Index := 0 to Count - 1 do
  begin
    Value := ReadByte(Reader);
    Codestream.Components[Index].Precision := (Value and $7F) + 1;
    Codestream.Components[Index].Signed := (Value and $80) <> 0;
    if Codestream.Components[Index].Precision > 38 then
      JpxFail('JPEG 2000 component precision out of range');
    Codestream.Components[Index].HorizontalSeparation := ReadByte(Reader);
    Codestream.Components[Index].VerticalSeparation := ReadByte(Reader);
    if (Codestream.Components[Index].HorizontalSeparation = 0) or
      (Codestream.Components[Index].VerticalSeparation = 0) then
      JpxFail('JPEG 2000 component subsampling out of range');
  end;
  InitParameters(Codestream.Main, Count);
  SetLength(Codestream.Tiles, Codestream.TilesAcross * Codestream.TilesDown);
end;

procedure AppendBytes(var Buffer: TBytes; var Used: SizeInt; Source: PByte; Count: SizeInt);
var
  Capacity: SizeInt;
begin
  if Count <= 0 then
    Exit;
  if Used + Count > Length(Buffer) then
  begin
    Capacity := Length(Buffer) * 2;
    if Capacity < Used + Count then
      Capacity := Used + Count + 256;
    SetLength(Buffer, Capacity);
  end;
  Move(Source^, Buffer[Used], Count);
  Inc(Used, Count);
end;

procedure AddHeaderMarker(var Tile: TJpxTileRecord; Marker: Word; Offset, Length: SizeInt);
begin
  if Tile.HeaderMarkerCount >= 4096 then
    Exit;
  if Tile.HeaderMarkerCount >= System.Length(Tile.HeaderMarkers) then
    SetLength(Tile.HeaderMarkers, Tile.HeaderMarkerCount * 2 + 4);
  Tile.HeaderMarkers[Tile.HeaderMarkerCount].Marker := Marker;
  Tile.HeaderMarkers[Tile.HeaderMarkerCount].Offset := Offset;
  Tile.HeaderMarkers[Tile.HeaderMarkerCount].Length := Length;
  Inc(Tile.HeaderMarkerCount);
end;

procedure AddBody(var Tile: TJpxTileRecord; Offset, Length: SizeInt);
begin
  if Length <= 0 then
    Exit;
  if Tile.BodyCount >= System.Length(Tile.Bodies) then
    SetLength(Tile.Bodies, Tile.BodyCount * 2 + 2);
  Tile.Bodies[Tile.BodyCount].Offset := Offset;
  Tile.Bodies[Tile.BodyCount].Length := Length;
  Inc(Tile.BodyCount);
end;

{ The next PPM chunk (Nppm then Nppm bytes) belongs to this tile-part. }
procedure TakePackedMainHeaders(var Tile: TJpxTileRecord; const PackedHeaders: TBytes; PackedLength: SizeInt;
  var PackedPosition: SizeInt);
var
  Count: Int64;
  Index: LongInt;
begin
  Tile.SeparatePacketHeaders := True;
  if PackedPosition + 4 > PackedLength then
    Exit;
  Count := 0;
  for Index := 0 to 3 do
  begin
    Count := (Count shl 8) or PackedHeaders[PackedPosition];
    Inc(PackedPosition);
  end;
  if Count > PackedLength - PackedPosition then
    Count := PackedLength - PackedPosition;
  AppendBytes(Tile.PacketHeaders, Tile.PacketHeaderLength, @PackedHeaders[PackedPosition], Count);
  Inc(PackedPosition, Count);
end;

function ReadCodestream(Data: PByte; DataLength: SizeInt; out Codestream: TJpxCodestream): Boolean;
var
  Reader: TJpxReader;
  Marker, SegmentLength: LongWord;
  SegmentStart, PartStart, PartEnd, BodyStart: SizeInt;
  TileIndex: LongInt;
  PartLength: LongWord;
  PackedHeaders: TBytes;
  PackedLength, PackedPosition: SizeInt;
  SawImageSize: Boolean;
begin
  Result := False;
  Codestream := Default(TJpxCodestream);
  Codestream.Data := Data;
  Codestream.DataLength := DataLength;
  PackedHeaders := nil;
  PackedLength := 0;
  PackedPosition := 0;
  SawImageSize := False;
  StartReader(Reader, Data, 0, DataLength);
  try
    if ReadWord(Reader) <> MarkerStartOfCodestream then
      Exit;
    { Main header. }
    repeat
      Marker := ReadWord(Reader);
      if Marker = MarkerStartOfTile then
        Break;
      if (Marker shr 8) <> $FF then
        Exit;
      SegmentLength := ReadWord(Reader);
      if SegmentLength < 2 then
        Exit;
      SegmentStart := Reader.Position;
      Reader.Position := SegmentStart + SegmentLength - 2;
      if Reader.Position > DataLength then
        Exit;
      if Marker = MarkerImageSize then
      begin
        if SawImageSize then
          Exit;
        StartReader(Reader, Data, SegmentStart, SegmentStart + SegmentLength - 2);
        ReadImageSize(Codestream, Reader);
        StartReader(Reader, Data, SegmentStart + SegmentLength - 2, DataLength);
        SawImageSize := True;
      end
      else if not SawImageSize then
        Exit
      else if Marker = MarkerPackedMainHeaders then
      begin
        if SegmentLength > 3 then
          AppendBytes(PackedHeaders, PackedLength, @Data[SegmentStart + 1], SegmentLength - 3);
      end
      else
        ApplyParameterMarker(Codestream.Main, Codestream, Marker, SegmentStart, SegmentLength - 2, False);
    until False;
    if not SawImageSize then
      Exit;
    Result := True;
    { Tile-parts. Reader stands just past an SOT marker. }
    repeat
      PartStart := Reader.Position - 2;
      if ReadWord(Reader) <> 10 then
        Break;
      TileIndex := ReadWord(Reader);
      PartLength := ReadLong(Reader);
      ReadWord(Reader); { tile-part index and count }
      if TileIndex >= Length(Codestream.Tiles) then
        Break;
      if PartLength = 0 then
      begin
        PartEnd := DataLength;
        if (DataLength >= 2) and (Data[DataLength - 2] = $FF) and (Data[DataLength - 1] = $D9) then
          PartEnd := DataLength - 2;
      end
      else
      begin
        if PartLength < 14 then
          Break;
        PartEnd := PartStart + SizeInt(PartLength);
        if PartEnd > DataLength then
          PartEnd := DataLength;
      end;
      Inc(Codestream.TilePartCount);
      if PackedLength > 0 then
        TakePackedMainHeaders(Codestream.Tiles[TileIndex], PackedHeaders, PackedLength, PackedPosition);
      { Tile-part header. }
      Reader.Finish := PartEnd;
      repeat
        Marker := ReadWord(Reader);
        if Marker = MarkerStartOfData then
          Break;
        if (Marker shr 8) <> $FF then
          JpxFail('JPEG 2000 tile-part header broken');
        SegmentLength := ReadWord(Reader);
        if SegmentLength < 2 then
          JpxFail('JPEG 2000 tile-part header broken');
        SegmentStart := Reader.Position;
        Reader.Position := SegmentStart + SegmentLength - 2;
        if Reader.Position > PartEnd then
          JpxFail('JPEG 2000 tile-part header broken');
        if Marker = MarkerPackedTileHeaders then
        begin
          Codestream.Tiles[TileIndex].SeparatePacketHeaders := True;
          if SegmentLength > 3 then
            AppendBytes(Codestream.Tiles[TileIndex].PacketHeaders,
              Codestream.Tiles[TileIndex].PacketHeaderLength, @Data[SegmentStart + 1], SegmentLength - 3);
        end
        else if (Marker = MarkerCodingStyle) or (Marker = MarkerComponentCodingStyle) or
          (Marker = MarkerQuantization) or (Marker = MarkerComponentQuantization) or
          (Marker = MarkerRegionOfInterest) or (Marker = MarkerProgressionChange) then
          AddHeaderMarker(Codestream.Tiles[TileIndex], Marker, SegmentStart, SegmentLength - 2);
      until False;
      BodyStart := Reader.Position;
      AddBody(Codestream.Tiles[TileIndex], BodyStart, PartEnd - BodyStart);
      { The next tile-part. }
      StartReader(Reader, Data, PartEnd, DataLength);
      if BytesLeft(Reader) < 2 then
        Break;
      if ReadWord(Reader) <> MarkerStartOfTile then
        Break;
    until False;
  except
    on EJpxError do
      { A broken main header fails; a broken tile-part ends the stream. }
      ;
  end;
end;

end.
