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
  The control decoding procedure of JBIG2 (ITU-T T.88, clause 8): the
  segments of a stream read one after another (embedded, as PDF has
  them, or after a file header, sequential or random-access, Annex D),
  each decoded in turn, and the page they build: its information
  segment gives the size (or an unknown height, which grows with the
  regions and end of stripe segments), the default pixel value, and
  each immediate region is combined into it.

  One page is decoded: the one asked for, or the first one met;
  segments of other pages are passed over. A segment that fails to
  decode is passed over too, keeping what the others draw.
}
unit Pdf.Jbig2.Document;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.Jbig2.Bitmaps,
  Pdf.Jbig2.Readers,
  Pdf.Jbig2.Segments;

const
  MostSegments = 1 shl 16;
  MostPageWidth = 65535;
  MostPageHeight = 1 shl 20;

type
  TJbig2Document = class
  private
    FSegments: array of TJbig2Segment;
    FSegmentCount: LongInt;
    FSorted: Boolean;
    FFinished: Boolean;
    procedure AddSegment(constref Segment: TJbig2Segment);
    procedure DecodeSegment(Index: LongInt);
    procedure ReadSequential(Data: PByte; var Reader: TJbig2Reader);
    procedure ReadRandomAccess(Data: PByte; var Reader: TJbig2Reader);
    function Wanted(constref Segment: TJbig2Segment): Boolean;
    procedure DecodePageInformation(Index: LongInt);
    procedure DecodeEndOfStripe(Index: LongInt);
  public
    { The page to decode (0: the first met). }
    PageNumber: LongWord;
    HasPage: Boolean;
    Page: TJbig2Bitmap;
    HeightUnknown: Boolean;
    DefaultPixel: LongInt;
    { How many segments failed to decode. }
    FailedSegments: LongInt;
    { Reads and decodes the segments of Data (the globals first). }
    procedure Decode(constref Data: TBytes);
    function SegmentAt(Index: LongInt): PJbig2Segment;
    { The decoded segment numbered Number; nil if there is none. }
    function FindSegment(Number: LongWord): PJbig2Segment;
    { Combines a region into the page at its place, growing a page of
      unknown height as needed. }
    procedure ComposeRegion(constref Info: TJbig2RegionInfo; constref Region: TJbig2Bitmap);
    { The page's pixels where Info places a region (the reference of a
      refinement that refers to no region). }
    function PageArea(constref Info: TJbig2RegionInfo): TJbig2Bitmap;
  end;

implementation

uses
  Pdf.Jbig2.Regions,
  Pdf.Jbig2.TextSegments;

const
  FileSignature: array[0..7] of Byte = ($97, $4A, $42, $32, $0D, $0A, $1A, $0A);

function TJbig2Document.SegmentAt(Index: LongInt): PJbig2Segment;
begin
  Result := @FSegments[Index];
end;

procedure TJbig2Document.AddSegment(constref Segment: TJbig2Segment);
begin
  if FSegmentCount >= MostSegments then
    Jbig2Fail('too many segments');
  if FSegmentCount >= Length(FSegments) then
    SetLength(FSegments, FSegmentCount * 2 + 16);
  if (FSegmentCount > 0) and (Segment.Number <= FSegments[FSegmentCount - 1].Number) then
    FSorted := False;
  FSegments[FSegmentCount] := Segment;
  Inc(FSegmentCount);
end;

function TJbig2Document.FindSegment(Number: LongWord): PJbig2Segment;
var
  Low, High_, Middle, Index: LongInt;
begin
  Result := nil;
  if FSorted then
  begin
    Low := 0;
    High_ := FSegmentCount - 1;
    while Low <= High_ do
    begin
      Middle := (Low + High_) div 2;
      if FSegments[Middle].Number = Number then
        Exit(@FSegments[Middle]);
      if FSegments[Middle].Number < Number then
        Low := Middle + 1
      else
        High_ := Middle - 1;
    end;
  end
  else
    for Index := FSegmentCount - 1 downto 0 do
      if FSegments[Index].Number = Number then
        Exit(@FSegments[Index]);
end;

function TJbig2Document.Wanted(constref Segment: TJbig2Segment): Boolean;
begin
  if Segment.Page = 0 then
    Exit(True);
  if PageNumber = 0 then
    PageNumber := Segment.Page;
  Result := Segment.Page = PageNumber;
end;

procedure TJbig2Document.DecodePageInformation(Index: LongInt);
var
  Reader: TJbig2Reader;
  Segment: PJbig2Segment;
  Width, Height: LongWord;
  Flags: Byte;
begin
  if HasPage then
    Exit;
  Segment := @FSegments[Index];
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  Width := ReadLongWord(Reader);
  Height := ReadLongWord(Reader);
  ReadLongWord(Reader);
  ReadLongWord(Reader);
  Flags := ReadByte(Reader);
  if (Width > MostPageWidth) or ((Height <> UnknownLength) and (Height > MostPageHeight)) then
    Jbig2Fail('page too large');
  DefaultPixel := (Flags shr 2) and 1;
  HeightUnknown := Height = UnknownLength;
  if HeightUnknown then
    Height := 0;
  Page := NewBitmap(Width, Height, DefaultPixel);
  HasPage := True;
end;

procedure TJbig2Document.DecodeEndOfStripe(Index: LongInt);
var
  Reader: TJbig2Reader;
  Segment: PJbig2Segment;
  EndRow: LongWord;
begin
  Segment := @FSegments[Index];
  StartReader(Reader, Segment^.Data, Segment^.DataStart, Segment^.DataFinish);
  EndRow := ReadLongWord(Reader);
  if HasPage and HeightUnknown and (EndRow < MostPageHeight) and (EndRow + 1 > LongWord(Page.Height)) then
    ResizeBitmapHeight(Page, EndRow + 1, DefaultPixel);
end;

procedure TJbig2Document.ComposeRegion(constref Info: TJbig2RegionInfo; constref Region: TJbig2Bitmap);
var
  Bottom: Int64;
begin
  if not HasPage then
    Exit;
  Bottom := Int64(Info.Y) + Region.Height;
  if HeightUnknown and (Bottom > Page.Height) then
  begin
    if Bottom > MostPageHeight then
      Bottom := MostPageHeight;
    ResizeBitmapHeight(Page, Bottom, DefaultPixel);
  end;
  ComposeBitmap(Page, Region, Info.X, Info.Y, Info.Combination);
end;

function TJbig2Document.PageArea(constref Info: TJbig2RegionInfo): TJbig2Bitmap;
begin
  if HasPage then
    Result := ExtractBitmap(Page, Info.X, Info.Y, Info.Width, Info.Height)
  else
    Result := NewBitmap(Info.Width, Info.Height);
end;

procedure TJbig2Document.DecodeSegment(Index: LongInt);
var
  Segment: PJbig2Segment;
begin
  Segment := @FSegments[Index];
  case Segment^.Kind of
    SegmentSymbolDictionary:
      DecodeSymbolDictionarySegment(Self, Index);
    SegmentIntermediateText, SegmentImmediateText, SegmentImmediateLosslessText:
      DecodeTextRegionSegment(Self, Index);
    SegmentPatternDictionary:
      DecodePatternDictionarySegment(Self, Index);
    SegmentIntermediateHalftone, SegmentImmediateHalftone, SegmentImmediateLosslessHalftone:
      DecodeHalftoneRegionSegment(Self, Index);
    SegmentIntermediateGeneric, SegmentImmediateGeneric, SegmentImmediateLosslessGeneric:
      DecodeGenericRegionSegment(Self, Index);
    SegmentIntermediateRefinement, SegmentImmediateRefinement, SegmentImmediateLosslessRefinement:
      DecodeRefinementRegionSegment(Self, Index);
    SegmentPageInformation:
      DecodePageInformation(Index);
    SegmentEndOfPage:
      if Segment^.Page <> 0 then
        FFinished := True;
    SegmentEndOfStripe:
      DecodeEndOfStripe(Index);
    SegmentEndOfFile:
      FFinished := True;
    SegmentTables:
      DecodeTableSegment(Self, Index);
  end;
end;

procedure TJbig2Document.ReadSequential(Data: PByte; var Reader: TJbig2Reader);
var
  Segment: TJbig2Segment;
  DataLength: LongWord;
  Length_: SizeInt;
begin
  while not FFinished do
  begin
    try
      if not ReadSegmentHeader(Reader, Segment, DataLength) then
        Exit;
    except
      on EJbig2Error do
        Exit;
    end;
    Segment.Data := Data;
    Segment.DataStart := Reader.Position;
    if DataLength = UnknownLength then
    begin
      if Segment.Kind <> SegmentImmediateGeneric then
        Exit;
      Length_ := FindUnknownLength(Data, Reader.Position, Reader.Finish);
      Segment.UnknownDataLength := True;
    end
    else
      Length_ := DataLength;
    if Length_ > BytesLeft(Reader) then
      Length_ := BytesLeft(Reader);
    Segment.DataFinish := Reader.Position + Length_;
    Inc(Reader.Position, Length_);
    if not Wanted(Segment) then
      Continue;
    AddSegment(Segment);
    try
      DecodeSegment(FSegmentCount - 1);
    except
      on Failure: Exception do
      begin
        Inc(FailedSegments);
        NoteFailure(Failure);
      end;
    end;
  end;
end;

procedure TJbig2Document.ReadRandomAccess(Data: PByte; var Reader: TJbig2Reader);
var
  Headers: array of TJbig2Segment;
  Lengths: array of LongWord;
  Count, Index: LongInt;
  Segment: TJbig2Segment;
  DataLength: LongWord;
  Length_: SizeInt;
begin
  Headers := nil;
  Lengths := nil;
  Count := 0;
  try
    while ReadSegmentHeader(Reader, Segment, DataLength) do
    begin
      if Count >= MostSegments then
        Break;
      if Count >= Length(Headers) then
      begin
        SetLength(Headers, Count * 2 + 16);
        SetLength(Lengths, Count * 2 + 16);
      end;
      Headers[Count] := Segment;
      Lengths[Count] := DataLength;
      Inc(Count);
      if Segment.Kind = SegmentEndOfFile then
        Break;
    end;
  except
    on EJbig2Error do;
  end;
  for Index := 0 to Count - 1 do
  begin
    if FFinished or (Lengths[Index] = UnknownLength) then
      Exit;
    Segment := Headers[Index];
    Length_ := Lengths[Index];
    if Length_ > BytesLeft(Reader) then
      Length_ := BytesLeft(Reader);
    Segment.Data := Data;
    Segment.DataStart := Reader.Position;
    Segment.DataFinish := Reader.Position + Length_;
    Inc(Reader.Position, Length_);
    if not Wanted(Segment) then
      Continue;
    AddSegment(Segment);
    try
      DecodeSegment(FSegmentCount - 1);
    except
      on Failure: Exception do
      begin
        Inc(FailedSegments);
        NoteFailure(Failure);
      end;
    end;
  end;
end;

procedure TJbig2Document.Decode(constref Data: TBytes);
var
  Reader: TJbig2Reader;
  Flags: Byte;
  Index: LongInt;
  HasSignature: Boolean;
begin
  if FSegmentCount = 0 then
    FSorted := True;
  FFinished := False;
  if Length(Data) = 0 then
    Exit;
  StartReader(Reader, @Data[0], 0, Length(Data));
  HasSignature := Length(Data) >= 13;
  for Index := 0 to 7 do
    if HasSignature and (Data[Index] <> FileSignature[Index]) then
      HasSignature := False;
  if not HasSignature then
  begin
    ReadSequential(@Data[0], Reader);
    Exit;
  end;
  Reader.Position := 8;
  Flags := ReadByte(Reader);
  if (Flags and 2) = 0 then
    SkipBytes(Reader, 4);
  if (Flags and 1) <> 0 then
    ReadSequential(@Data[0], Reader)
  else
    ReadRandomAccess(@Data[0], Reader);
end;

end.
