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
  Decoding the JBIG2 segments that make bitmaps without symbols (ITU-T
  T.88, 7.4.4 to 7.4.7 and 7.4.13): generic regions, generic refinement
  regions, pattern dictionaries, halftone regions and code tables. Each
  reads its data header, calls the decoding procedure, and either keeps
  the result for later segments (intermediate regions, dictionaries,
  tables) or combines it into the page (immediate regions).
}
unit Pdf.Jbig2.Regions;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Readers,
  Pdf.Jbig2.Segments,
  Pdf.Jbig2.Document;

procedure DecodeGenericRegionSegment(Document: TJbig2Document; Index: LongInt);
procedure DecodeRefinementRegionSegment(Document: TJbig2Document; Index: LongInt);
procedure DecodePatternDictionarySegment(Document: TJbig2Document; Index: LongInt);
procedure DecodeHalftoneRegionSegment(Document: TJbig2Document; Index: LongInt);
procedure DecodeTableSegment(Document: TJbig2Document; Index: LongInt);

{ Reads the region information field and checks the size is one a
  bitmap may have. }
function ReadCheckedRegionInfo(var Reader: TJbig2Reader): TJbig2RegionInfo;
{ Keeps Region in an intermediate region segment, or combines it into
  the page for an immediate one. }
procedure FinishRegion(Document: TJbig2Document; Index: LongInt; Intermediate: Boolean; constref Region: TJbig2Bitmap);
{ How many of the Height rows of a region at Info can show: all of an
  intermediate region, or of one on a page that grows; of an immediate
  one, those on the page. Rows are decoded top to bottom, so leaving off
  the rest changes nothing that shows, and spares decoding a region that
  lies (mostly) off the page. }
function VisibleHeight(Document: TJbig2Document; Intermediate: Boolean; constref Info: TJbig2RegionInfo;
  Height: LongWord): LongWord;

implementation

uses
  Pdf.ArithmeticDecoder,
  Pdf.Jbig2.Huffman,
  Pdf.Jbig2.GenericRegions,
  Pdf.Jbig2.Refinement,
  Pdf.Jbig2.Halftones,
  Pdf.Jbig2.Mmr;

function ReadCheckedRegionInfo(var Reader: TJbig2Reader): TJbig2RegionInfo;
begin
  Result := ReadRegionInfo(Reader);
  if (Result.Width > MostBitmapSide) or ((Result.Height > MostBitmapSide) and (Result.Height <> UnknownLength)) then
    Jbig2Fail('region too large');
end;

function VisibleHeight(Document: TJbig2Document; Intermediate: Boolean; constref Info: TJbig2RegionInfo;
  Height: LongWord): LongWord;
begin
  Result := Height;
  if Intermediate then
    Exit;
  if not Document.HasPage or (Info.X >= LongWord(Document.Page.Width)) then
    Exit(0);
  if Document.HeightUnknown then
    Exit;
  if Info.Y >= LongWord(Document.Page.Height) then
    Exit(0);
  if Height > LongWord(Document.Page.Height) - Info.Y then
    Result := LongWord(Document.Page.Height) - Info.Y;
end;

procedure FinishRegion(Document: TJbig2Document; Index: LongInt; Intermediate: Boolean; constref Region: TJbig2Bitmap);
var
  Segment: PJbig2Segment;
begin
  Segment := Document.SegmentAt(Index);
  if Intermediate then
  begin
    Segment^.Region := Region;
    Segment^.HasRegion := True;
  end
  else
    Document.ComposeRegion(Segment^.RegionInfo, Region);
end;

procedure DecodeGenericRegionSegment(Document: TJbig2Document; Index: LongInt);
var
  Segment: PJbig2Segment;
  Reader: TJbig2Reader;
  Info: TJbig2RegionInfo;
  Flags: Byte;
  Mmr: Boolean;
  Parameters: TJbig2GenericParameters;
  Pair, Height: LongInt;
  Finish: SizeInt;
  Used: SizeInt;
  RowCount: LongWord;
  Region: TJbig2Bitmap;
  Decoder: TArithmeticDecoder;
  Contexts: TBytes;
begin
  Segment := Document.SegmentAt(Index);
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Info := ReadCheckedRegionInfo(Reader);
  Segment^.RegionInfo := Info;
  Flags := ReadByte(Reader);
  Mmr := (Flags and 1) <> 0;
  Parameters := Default(TJbig2GenericParameters);
  Parameters.Template := (Flags shr 1) and 3;
  Parameters.TypicalPrediction := (Flags and 8) <> 0;
  if not Mmr then
  begin
    if (Flags and $10) <> 0 then
      Jbig2Fail('extended templates are not supported');
    SetNominalAdaptivePixels(Parameters);
    for Pair := 0 to 3 do
      if (Pair = 0) or (Parameters.Template = 0) then
      begin
        Parameters.AdaptiveX[Pair] := ReadSignedByte(Reader);
        Parameters.AdaptiveY[Pair] := ReadSignedByte(Reader);
      end;
  end;
  Finish := Segment^.DataFinish;
  if Segment^.UnknownDataLength or (Info.Height = UnknownLength) then
  begin
    { The data ends with an end marker and the row count. }
    if Finish - Reader.Position < 6 then
      Jbig2Fail('data ends early');
    RowCount := (LongWord(Segment^.Data[Finish - 4]) shl 24) or (LongWord(Segment^.Data[Finish - 3]) shl 16) or
      (LongWord(Segment^.Data[Finish - 2]) shl 8) or Segment^.Data[Finish - 1];
    Info.Height := RowCount;
    if Info.Height > MostBitmapSide then
      Jbig2Fail('region too large');
    Segment^.RegionInfo.Height := Info.Height;
    Finish := Finish - 4;
    if Mmr then
      Finish := Finish - 2;
  end;
  Height := VisibleHeight(Document, Segment^.Kind = SegmentIntermediateGeneric, Info, Info.Height);
  if Mmr then
    Region := DecodeMmrBitmap(@Segment^.Data[Reader.Position], Finish - Reader.Position, Info.Width, Height, Used)
  else
  begin
    Contexts := NewGenericContexts;
    StartArithmeticDecoder(Decoder, Segment^.Data, Reader.Position, Finish);
    Region := DecodeGenericBitmap(Decoder, Contexts, Info.Width, Height, Parameters);
  end;
  FinishRegion(Document, Index, Segment^.Kind = SegmentIntermediateGeneric, Region);
end;

procedure DecodeRefinementRegionSegment(Document: TJbig2Document; Index: LongInt);
var
  Segment, Referred: PJbig2Segment;
  Reader: TJbig2Reader;
  Info: TJbig2RegionInfo;
  Flags: Byte;
  Parameters: TJbig2RefinementParameters;
  Reference, Region: TJbig2Bitmap;
  Decoder: TArithmeticDecoder;
  Contexts: TBytes;
  Found: Boolean;
  Place: LongInt;
begin
  Segment := Document.SegmentAt(Index);
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Info := ReadCheckedRegionInfo(Reader);
  if Info.Height = UnknownLength then
    Jbig2Fail('refinement of unknown height');
  Segment^.RegionInfo := Info;
  Flags := ReadByte(Reader);
  Parameters := Default(TJbig2RefinementParameters);
  Parameters.Template := Flags and 1;
  Parameters.TypicalPrediction := (Flags and 2) <> 0;
  SetNominalRefinementPixels(Parameters);
  if Parameters.Template = 0 then
  begin
    Parameters.AdaptiveX[0] := ReadSignedByte(Reader);
    Parameters.AdaptiveY[0] := ReadSignedByte(Reader);
    Parameters.AdaptiveX[1] := ReadSignedByte(Reader);
    Parameters.AdaptiveY[1] := ReadSignedByte(Reader);
  end;
  Found := False;
  for Place := 0 to High(Segment^.ReferredTo) do
  begin
    Referred := Document.FindSegment(Segment^.ReferredTo[Place]);
    if (Referred <> nil) and Referred^.HasRegion then
    begin
      Reference := Referred^.Region;
      Found := True;
      Break;
    end;
  end;
  Info.Height := VisibleHeight(Document, Segment^.Kind = SegmentIntermediateRefinement, Info, Info.Height);
  if not Found then
    Reference := Document.PageArea(Info);
  Contexts := NewRefinementContexts;
  StartArithmeticDecoder(Decoder, Segment^.Data, Reader.Position, Segment^.DataFinish);
  Region := DecodeRefinementBitmap(Decoder, Contexts, Info.Width, Info.Height, Reference, Parameters);
  FinishRegion(Document, Index, Segment^.Kind = SegmentIntermediateRefinement, Region);
end;

procedure DecodePatternDictionarySegment(Document: TJbig2Document; Index: LongInt);
var
  Segment: PJbig2Segment;
  Reader: TJbig2Reader;
  Flags: Byte;
  PatternWidth, PatternHeight: LongInt;
  GrayMax: LongWord;
begin
  Segment := Document.SegmentAt(Index);
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Flags := ReadByte(Reader);
  PatternWidth := ReadByte(Reader);
  PatternHeight := ReadByte(Reader);
  GrayMax := ReadLongWord(Reader);
  Segment^.Patterns := DecodePatternDictionary(Segment^.Data, Reader.Position, Segment^.DataFinish, (Flags and 1) <> 0,
    (Flags shr 1) and 3, PatternWidth, PatternHeight, GrayMax);
  Segment^.HasPatterns := True;
end;

procedure DecodeHalftoneRegionSegment(Document: TJbig2Document; Index: LongInt);
var
  Segment, Referred: PJbig2Segment;
  Reader: TJbig2Reader;
  Info: TJbig2RegionInfo;
  Flags: Byte;
  Parameters: TJbig2HalftoneParameters;
  Place: LongInt;
  Region: TJbig2Bitmap;
begin
  Segment := Document.SegmentAt(Index);
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Info := ReadCheckedRegionInfo(Reader);
  if Info.Height = UnknownLength then
    Jbig2Fail('halftone of unknown height');
  Segment^.RegionInfo := Info;
  Flags := ReadByte(Reader);
  Parameters := Default(TJbig2HalftoneParameters);
  Parameters.Width := Info.Width;
  Parameters.Height := VisibleHeight(Document, Segment^.Kind = SegmentIntermediateHalftone, Info, Info.Height);
  Parameters.Mmr := (Flags and 1) <> 0;
  Parameters.Template := (Flags shr 1) and 3;
  Parameters.EnableSkip := (Flags and 8) <> 0;
  Parameters.Combination := CombinationOf((Flags shr 4) and 7);
  Parameters.DefaultPixel := (Flags shr 7) and 1;
  Parameters.GridWidth := ReadLongWord(Reader);
  Parameters.GridHeight := ReadLongWord(Reader);
  Parameters.GridX := ReadLongInt(Reader);
  Parameters.GridY := ReadLongInt(Reader);
  Parameters.VectorX := ReadWord(Reader);
  Parameters.VectorY := ReadWord(Reader);
  for Place := 0 to High(Segment^.ReferredTo) do
  begin
    Referred := Document.FindSegment(Segment^.ReferredTo[Place]);
    if (Referred <> nil) and Referred^.HasPatterns then
    begin
      Parameters.Patterns := Referred^.Patterns;
      Break;
    end;
  end;
  Region := DecodeHalftoneRegion(Parameters, Segment^.Data, Reader.Position, Segment^.DataFinish);
  FinishRegion(Document, Index, Segment^.Kind = SegmentIntermediateHalftone, Region);
end;

procedure DecodeTableSegment(Document: TJbig2Document; Index: LongInt);
var
  Segment: PJbig2Segment;
begin
  Segment := Document.SegmentAt(Index);
  Segment^.Table := ParseHuffmanTable(Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Segment^.HasTable := True;
end;

end.
