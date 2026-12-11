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
}

{
  The PDF writer (Pdf.Writer), read back with libpdf itself: a document
  of shapes (fills, translucency, strokes, clips, even-odd, a bottom-up
  page), an image with alpha drawn twice and written once, text in a
  subset TrueType font, a CFF font and an outline (Type 3) font, the
  document information and a link. Each opens without repair (the
  cross-reference table is right), has its pages at their sizes, renders
  with the expected pixels and gives back its text. The documents are
  left in build/tools/pdf-writer-*.pdf for outside tools.
}
unit PdfTest.Writer;

{$mode objfpc}
{$H+}

interface

procedure RunWriterChecks(const FontFolder: string);

implementation

uses
  Classes,
  SysUtils,
  TestChecks,
  Drawing.Colors,
  Drawing.Surfaces,
  Font.TrueType,
  Pdf.Objects,
  Pdf.Document,
  Pdf.Raster,
  Pdf.Renderer,
  Pdf.TextExtraction,
  Pdf.TextStrings,
  Pdf.FontSubstitution,
  Pdf.WriterSyntax,
  Pdf.WriterCanvas,
  Pdf.WriterImages,
  Pdf.WriterFonts,
  Pdf.Writer;

const
  OutputFolder = 'build/tools/';

function ReadBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  if not FileExists(Path) then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Result, Stream.Size);
    if Length(Result) > 0 then
      Stream.ReadBuffer(Result[0], Length(Result));
  finally
    Stream.Free;
  end;
end;

procedure SaveBytes(const Path: string; const Data: TBytes);
var
  Stream: TFileStream;
begin
  try
    Stream := TFileStream.Create(Path, fmCreate);
    try
      if Length(Data) > 0 then
        Stream.WriteBuffer(Data[0], Length(Data));
    finally
      Stream.Free;
    end;
  except
    on Exception do ;
  end;
end;

function PixelAt(Raster: TPdfRaster; X, Y: LongInt): LongWord;
begin
  Result := Raster.Pixels[Y * Raster.Width + X] and $FFFFFF;
end;

function Near(Color, Expected: LongWord; Tolerance: LongInt): Boolean;
var
  Shift: LongInt;
begin
  Result := True;
  Shift := 0;
  while Shift <= 16 do
  begin
    if Abs(LongInt((Color shr Shift) and $FF) - LongInt((Expected shr Shift) and $FF)) > Tolerance then
      Exit(False);
    Inc(Shift, 8);
  end;
end;

procedure CheckPixel(Raster: TPdfRaster; X, Y: LongInt; Expected: LongWord; const Name: string);
var
  Color: LongWord;
begin
  Color := PixelAt(Raster, X, Y);
  Check(Near(Color, Expected, 8), Name);
  if not Near(Color, Expected, 8) then
    WriteLn('  ', Name, ': pixel at ', X, ',', Y, ' is ', IntToHex(Color, 6), ', expected ', IntToHex(Expected, 6));
end;

{ The darkest pixel's brightness (0 to 255) in a rectangle. }
function DarkestIn(Raster: TPdfRaster; Left, Top, Right, Bottom: LongInt): LongInt;
var
  X, Y, Value: LongInt;
  Pixel: LongWord;
begin
  Result := 255;
  for Y := Top to Bottom - 1 do
    for X := Left to Right - 1 do
    begin
      Pixel := PixelAt(Raster, X, Y);
      Value := ((Pixel shr 16) and $FF + (Pixel shr 8) and $FF + Pixel and $FF) div 3;
      if Value < Result then
        Result := Value;
    end;
end;

function OpenWritten(Document: TPdfDocument; const Data: TBytes; const Name: string): Boolean;
begin
  SaveBytes(OutputFolder + 'pdf-writer-' + Name + '.pdf', Data);
  Result := Document.OpenData(Data) = OpenSucceeded;
  Check(Result, 'writer: ' + Name + ' opens');
  Check(not Document.Rebuilt, 'writer: ' + Name + ' needs no repair (cross-reference table right)');
end;

function PageText(Document: TPdfDocument; Index: LongInt): string;
var
  Text: TPdfPageText;
begin
  Text := ExtractPageText(Document, Document.Pages[Index]);
  try
    Result := Text.Text;
  finally
    Text.Free;
  end;
end;

procedure CheckSyntax;
begin
  Check(PdfNumber(1) = '1', 'writer: integer');
  Check(PdfNumber(-0.5) = '-0.5', 'writer: negative fraction');
  Check(PdfNumber(1.23456) = '1.2346', 'writer: four decimals');
  Check(PdfNumber(-0.00001) = '0', 'writer: no negative zero');
  Check(PdfName('A B/#') = '/A#20B#2F#23', 'writer: name escapes');
  Check(PdfLiteralString('a(b)\') = '(a\(b\)\\)', 'writer: literal string escapes');
  Check(PdfTextString('Caf'#$C3#$A9) = '<FEFF00430061006600E9>', 'writer: text string in UTF-16BE');
  Check(Utf8ToUtf16BigEndian(#$F0#$9F#$98#$80) = #$D8#$3D#$DE#$00, 'writer: surrogate pair');
end;

procedure CheckShapes;
var
  Writer: TPdfWriter;
  Canvas: TPdfCanvas;
  Document: TPdfDocument;
  Raster: TPdfRaster;
  Title: TPdfObject;
begin
  Writer := TPdfWriter.Create;
  try
    Writer.Title := 'Shapes '#$E2#$80#$94' test';
    Writer.Creator := 'PdfTest';
    Canvas := Writer.BeginPage(200, 200);
    Canvas.FillRectangle(10, 10, 80, 40, RgbColor(255, 0, 0));
    Canvas.FillRectangle(110, 10, 80, 40, ArgbColor(128, 0, 0, 255));
    Canvas.SetStrokeColor(RgbColor(0, 160, 0));
    Canvas.SetLineWidth(6);
    Canvas.SetLineCap(LineCapRound);
    Canvas.MoveTo(10, 80);
    Canvas.LineTo(190, 80);
    Canvas.Stroke;
    Canvas.SaveState;
    Canvas.ClipRectangle(10, 150, 40, 40);
    Canvas.FillRectangle(0, 140, 200, 60, ColorBlack);
    Canvas.RestoreState;
    { Even-odd: a square with a square hole. }
    Canvas.SetFillColor(RgbColor(128, 128, 128));
    Canvas.Rectangle(110, 110, 80, 80);
    Canvas.Rectangle(130, 130, 40, 40);
    Canvas.Fill(True);
    Canvas.AddLink(10, 10, 80, 40, 'https://example.com/');
    Writer.EndPage;
    Canvas := Writer.BeginPage(300, 100, False);
    { Bottom-up: a filled curve near the bottom left. }
    Canvas.SetFillColor(RgbColor(0, 0, 200));
    Canvas.MoveTo(10, 10);
    Canvas.CurveTo(10, 60, 60, 60, 60, 10);
    Canvas.QuadraticTo(35, 0, 10, 10);
    Canvas.ClosePath;
    Canvas.Fill;
    Canvas.SetDash([4, 2], 0);
    Canvas.SetStrokeColor(ColorBlack);
    Canvas.Rectangle(200, 20, 80, 60);
    Canvas.Stroke;
    Writer.EndPage;
    Document := TPdfDocument.Create;
    try
      if not OpenWritten(Document, Writer.SaveToBytes, 'shapes') then
        Exit;
      Check(Document.PageCount = 2, 'writer: two pages');
      if Document.PageCount <> 2 then
        Exit;
      Check((Document.Pages[1].MediaBox.Right = 300) and (Document.Pages[1].MediaBox.Top = 100),
        'writer: the second page''s size');
      Title := Document.Get(Document.Info, 'Title');
      { Compared as bytes: the decoded text is marked UTF-8. }
      Check((Title <> nil) and (RawByteString(Pdf.TextStrings.PdfTextString(Title.Text)) =
        RawByteString('Shapes '#$E2#$80#$94' test')),
        'writer: the title in the document information');
      Title := Document.Get(Document.Info, 'Producer');
      Check((Title <> nil) and (Title.Text = 'FreePascalOS'), 'writer: the producer');
      Raster := RenderPageToRaster(Document, Document.Pages[0], 1, 0);
      try
        CheckPixel(Raster, 50, 30, $FF0000, 'writer: red rectangle at the top left (top-down page)');
        CheckPixel(Raster, 150, 30, $7F7FFF, 'writer: half transparent blue');
        CheckPixel(Raster, 100, 80, $00A000, 'writer: green stroke');
        CheckPixel(Raster, 30, 170, $000000, 'writer: black inside the clip');
        CheckPixel(Raster, 100, 170, $FFFFFF, 'writer: nothing outside the clip');
        CheckPixel(Raster, 120, 120, $808080, 'writer: even-odd fill');
        CheckPixel(Raster, 150, 150, $FFFFFF, 'writer: even-odd hole');
      finally
        Raster.Free;
      end;
      Raster := RenderPageToRaster(Document, Document.Pages[1], 1, 0);
      try
        { Device y is 100 - page y. }
        CheckPixel(Raster, 35, 75, $0000C8, 'writer: curve on a bottom-up page');
        CheckPixel(Raster, 150, 50, $FFFFFF, 'writer: white beside it');
      finally
        Raster.Free;
      end;
    finally
      Document.Free;
    end;
  finally
    Writer.Free;
  end;
end;

procedure CheckImages;
var
  Writer: TPdfWriter;
  Canvas: TPdfCanvas;
  Document: TPdfDocument;
  Raster: TPdfRaster;
  Surface, Copy_: TSurface;
  X, Y: LongInt;
  First, Second: TPdfImage;
begin
  CreateSurface(Surface, 4, 4, ColorTransparent);
  CreateSurface(Copy_, 4, 4, ColorTransparent);
  for Y := 0 to 3 do
    for X := 0 to 1 do
    begin
      Surface.Pixels[Y * 4 + X] := RgbColor(255, 0, 0);
      Copy_.Pixels[Y * 4 + X] := RgbColor(255, 0, 0);
    end;
  Writer := TPdfWriter.Create;
  try
    Canvas := Writer.BeginPage(200, 100);
    First := Writer.AddImage(Surface, False);
    Second := Writer.AddImage(Copy_, False);
    Check((First <> nil) and (First = Second), 'writer: the same pixels make one image');
    Check((First <> nil) and First.HasAlpha, 'writer: the image has a soft mask');
    Canvas.DrawImage(First, 0, 0, 100, 100);
    Canvas.FillRectangle(100, 0, 100, 100, RgbColor(0, 0, 255));
    Canvas.DrawImage(Second, 100, 0, 100, 100);
    Writer.EndPage;
    Document := TPdfDocument.Create;
    try
      if not OpenWritten(Document, Writer.SaveToBytes, 'images') then
        Exit;
      Raster := RenderPageToRaster(Document, Document.Pages[0], 1, 0);
      try
        CheckPixel(Raster, 25, 50, $FF0000, 'writer: the image''s opaque half');
        CheckPixel(Raster, 75, 50, $FFFFFF, 'writer: the image''s transparent half shows the page');
        CheckPixel(Raster, 125, 50, $FF0000, 'writer: the image again over blue');
        CheckPixel(Raster, 175, 50, $0000FF, 'writer: blue through the transparent half');
      finally
        Raster.Free;
      end;
    finally
      Document.Free;
    end;
  finally
    Writer.Free;
    FreeSurface(Surface);
    FreeSurface(Copy_);
  end;
end;

function GlyphsOf(Font: TTrueTypeFont; const Text: string; Size: Double): specialize TArray<TPdfGlyph>;
var
  Index: LongInt;
  Pen: Double;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  Pen := 0;
  for Index := 1 to Length(Text) do
  begin
    Result[Index - 1].Glyph := Font.GlyphOf(Ord(Text[Index]));
    Result[Index - 1].X := Pen;
    Result[Index - 1].Text := Text[Index];
    Pen := Pen + Font.AdvanceUnits(Result[Index - 1].Glyph) * Size / Font.UnitsPerEm;
  end;
end;

procedure CheckText(const FontFolder: string);
var
  Writer: TPdfWriter;
  Canvas: TPdfCanvas;
  Document: TPdfDocument;
  Raster: TPdfRaster;
  FontData, CffData: TBytes;
  Metrics, CffMetrics, OutlineSource: TTrueTypeFont;
  Embedded, Cff, Outline: TPdfWriterFont;
  Written: TBytes;
  Glyphs: specialize TArray<TPdfGlyph>;
begin
  FontData := ReadBytes(IncludeTrailingPathDelimiter(FontFolder) + 'dejavu-sans/DejaVuSans.ttf');
  CffData := ReadBytes(IncludeTrailingPathDelimiter(FontFolder) + 'c059/C059-Roman.otf');
  Check(Length(FontData) > 0, 'writer: DejaVu Sans is there');
  if Length(FontData) = 0 then
    Exit;
  Metrics := LoadTrueTypeFont(FontData);
  OutlineSource := LoadTrueTypeFont(FontData);
  CffMetrics := nil;
  if Length(CffData) > 0 then
    CffMetrics := LoadTrueTypeFont(CffData);
  Writer := TPdfWriter.Create;
  try
    Embedded := Writer.AddFont(FontData);
    Check(Embedded <> nil, 'writer: a TrueType font embeds');
    Check(Writer.AddFont(ReadBytes(IncludeTrailingPathDelimiter(FontFolder) + 'cantarell/Cantarell-VF.otf')) = nil,
      'writer: a CFF2 font is not embedded');
    Cff := nil;
    if CffMetrics <> nil then
      Cff := Writer.AddFont(CffData);
    Check(Cff <> nil, 'writer: a CFF font embeds');
    Outline := Writer.AddOutlineFont(OutlineSource);
    Check(Outline <> nil, 'writer: an outline font');
    Canvas := Writer.BeginPage(300, 200);
    Glyphs := GlyphsOf(Metrics, 'Hello PDF', 24);
    Canvas.ShowGlyphs(Embedded, 24, 20, 50, Glyphs, ColorBlack);
    { Wider spacing than the font's: the positions are kept (TJ). }
    Glyphs := GlyphsOf(Metrics, 'Spaced', 24);
    Glyphs[3].X := Glyphs[3].X + 10;
    Glyphs[4].X := Glyphs[4].X + 10;
    Glyphs[5].X := Glyphs[5].X + 10;
    Canvas.ShowGlyphs(Embedded, 24, 20, 90, Glyphs, RgbColor(200, 0, 0));
    Canvas.ShowGlyphs(Outline, 24, 20, 130, GlyphsOf(OutlineSource, 'Type three', 24), ColorBlack);
    if Cff <> nil then
      Canvas.ShowGlyphs(Cff, 24, 20, 170, GlyphsOf(CffMetrics, 'Century', 24), ColorBlack);
    Writer.EndPage;
    Written := Writer.SaveToBytes;
    Check(Length(Written) < Length(FontData) div 4, 'writer: the TrueType font is subset (' +
      IntToStr(Length(Written)) + ' bytes)');
    Document := TPdfDocument.Create;
    try
      if not OpenWritten(Document, Written, 'text') then
        Exit;
      Check(Pos('Hello PDF', PageText(Document, 0)) > 0, 'writer: the embedded font''s text reads back');
      Check(Pos('Spa', PageText(Document, 0)) > 0, 'writer: spaced text reads back');
      Check(Pos('Type three', PageText(Document, 0)) > 0, 'writer: the outline font''s text reads back');
      if Cff <> nil then
        Check(Pos('Century', PageText(Document, 0)) > 0, 'writer: the CFF font''s text reads back');
      if Pos('Hello PDF', PageText(Document, 0)) = 0 then
        WriteLn('  extracted: "', PageText(Document, 0), '"');
      Raster := RenderPageToRaster(Document, Document.Pages[0], 1, 0);
      try
        Check(DarkestIn(Raster, 20, 30, 140, 52) < 80, 'writer: the embedded glyphs are drawn');
        Check(DarkestIn(Raster, 20, 110, 160, 132) < 80, 'writer: the outline glyphs are drawn');
        Check(DarkestIn(Raster, 200, 30, 300, 52) > 240, 'writer: nothing past the text');
        if Cff <> nil then
          Check(DarkestIn(Raster, 20, 150, 160, 172) < 80, 'writer: the CFF glyphs are drawn');
      finally
        Raster.Free;
      end;
    finally
      Document.Free;
    end;
  finally
    Writer.Free;
    Metrics.Free;
    OutlineSource.Free;
    CffMetrics.Free;
  end;
end;

procedure RunWriterChecks(const FontFolder: string);
begin
  FontDirectory := FontFolder;
  CheckSyntax;
  CheckShapes;
  CheckImages;
  CheckText(FontFolder);
end;

end.
