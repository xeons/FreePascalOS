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
  Printing Notepad's text, as XP's Notepad does: the lines in the
  editor's face and size, long lines wrapped at the printable width,
  tabs every eight characters, the header and footer of the page setup
  (codes "&f" the file's name, "&p" the page, ...; Configuration.
  PageHeaders) centred in the top and bottom margins by default, and as
  many lines on a page as its margins leave room for.

  The system's printer writes PDF: TTextPrinter lays the text out
  (PageCount, for the print dialog's page range) and writes the pages
  asked for, in their order (copies and collation already in it), with
  libpdf's writer. A face drawn from a bitmap font has no outlines to
  print with: the monospaced DejaVu Sans Mono stands in for it.
}
unit Notepad.Printing;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.Faces,
  Windowing.Fonts,
  Configuration.PageSetup,
  Configuration.PageRanges;

type
  TTextPrinter = class
  private
    FSetup: TPageSetup;
    FFamily: TFontFamily;
    FPointTenths: LongWord;
    FBold: Boolean;
    FFileName: string;
    { The face the text is printed with (outlines, a file to embed). }
    FFace: PFontFace;
    FRows: array of string;
    FRowsPerPage: LongInt;
    FFontSize: Double;
    FLineHeight: Double;
    FAscent: Double;
    procedure Measure;
    procedure WrapLine(const Line: string; Width: Double);
    function TextWidth(const Text: string): Double;
  public
    { Text: its lines; FileName: what "&f" prints. }
    constructor Create(const Lines: array of string; constref Setup: TPageSetup; Family: TFontFamily;
      PointTenths: LongWord; Bold: Boolean; const FileName: string);
    function PageCount: LongInt;
    { The pages in Order (1-based numbers, repeated for copies) as a
      PDF document. }
    function WritePdf(const Order: TPageNumbers): TBytes;
  end;

implementation

uses
  Classes,
  Drawing.Colors,
  Font.Outlines,
  Font.Utf8,
  Configuration.PageHeaders,
  Pdf.Writer,
  Pdf.WriterCanvas,
  Pdf.WriterFonts;

const
  TabWidth = 8;
  TextColor = TColor($FF000000);

type
  TPdfGlyphList = array of TPdfGlyph;

function OutlineFaceFor(Family: TFontFamily; PointTenths: LongWord; Bold: Boolean): PFontFace;
begin
  Result := FamilyFontFace(Family, PointTenths, Bold);
  if (Result = nil) or (Result^.Outlines = nil) then
    Result := FamilyFontFace(FontFamilyMono, PointTenths, Bold);
  if (Result = nil) or (Result^.Outlines = nil) then
    Result := FamilyFontFace(FontFamilyText, PointTenths, Bold);
  if (Result <> nil) and (Result^.Outlines = nil) then
    Result := nil;
end;

{ Tabs as spaces up to the next stop. }
function ExpandTabs(const Line: string): string;
var
  Index, Column: LongInt;
begin
  if Pos(#9, Line) = 0 then
    Exit(Line);
  Result := '';
  Column := 0;
  for Index := 1 to Length(Line) do
    if Line[Index] = #9 then
      repeat
        Result := Result + ' ';
        Inc(Column);
      until Column mod TabWidth = 0
    else
    begin
      Result := Result + Line[Index];
      { Columns count characters: continuation bytes do not move on. }
      if (Ord(Line[Index]) and $C0) <> $80 then
        Inc(Column);
    end;
end;

constructor TTextPrinter.Create(const Lines: array of string; constref Setup: TPageSetup; Family: TFontFamily;
  PointTenths: LongWord; Bold: Boolean; const FileName: string);
var
  Index: LongInt;
  Geometry: TPageGeometry;
begin
  inherited Create;
  FSetup := Setup;
  FFamily := Family;
  FPointTenths := PointTenths;
  FBold := Bold;
  FFileName := FileName;
  Measure;
  Geometry := PageGeometry(FSetup);
  for Index := 0 to High(Lines) do
    WrapLine(ExpandTabs(Lines[Index]), PrintableWidth(Geometry));
  if FRows = nil then
  begin
    SetLength(FRows, 1);
    FRows[0] := '';
  end;
end;

procedure TTextPrinter.Measure;
var
  Font: TOutlineFont;
  Geometry: TPageGeometry;
begin
  FFace := OutlineFaceFor(FFamily, FPointTenths, FBold);
  FFontSize := FPointTenths / 10;
  if FFontSize < 4 then
    FFontSize := 10;
  FLineHeight := FFontSize * 1.2;
  FAscent := FFontSize * 0.8;
  if FFace <> nil then
  begin
    Font := FFace^.Outlines;
    if Font.UnitsPerEm > 0 then
    begin
      FAscent := Font.Ascender * FFontSize / Font.UnitsPerEm;
      FLineHeight := (Font.Ascender + Font.Descender + Font.LineGap) * FFontSize / Font.UnitsPerEm;
      if FLineHeight < FFontSize then
        FLineHeight := FFontSize * 1.2;
    end;
  end;
  Geometry := PageGeometry(FSetup);
  FRowsPerPage := Trunc(PrintableHeight(Geometry) / FLineHeight);
  if FRowsPerPage < 1 then
    FRowsPerPage := 1;
end;

function TTextPrinter.TextWidth(const Text: string): Double;
var
  Cursor: PChar;
  CodePoint: LongWord;
  Font: TOutlineFont;
begin
  Result := 0;
  if FFace = nil then
    Exit(Length(Text) * FFontSize * 0.6);
  Font := FFace^.Outlines;
  Cursor := PChar(Text);
  while NextCharacter(Cursor, CodePoint) do
    Result := Result + Font.AdvanceUnits(Font.GlyphOf(CodePoint)) * FFontSize / Font.UnitsPerEm;
end;

{ Line as rows no wider than Width: broken after the last space that
  fits, or where it must be in a word longer than a row. }
procedure TTextPrinter.WrapLine(const Line: string; Width: Double);
var
  Rest: string;
  Cut, LastSpace, Index: LongInt;
begin
  Rest := Line;
  repeat
    if TextWidth(Rest) <= Width then
    begin
      SetLength(FRows, Length(FRows) + 1);
      FRows[High(FRows)] := Rest;
      Exit;
    end;
    { The longest start that fits, at a character's first byte. }
    Cut := 0;
    LastSpace := 0;
    Index := 1;
    while Index <= Length(Rest) do
    begin
      Inc(Index);
      while (Index <= Length(Rest)) and ((Ord(Rest[Index]) and $C0) = $80) do
        Inc(Index);
      if TextWidth(Copy(Rest, 1, Index - 1)) > Width then
        Break;
      Cut := Index - 1;
      if Rest[Index - 1] = ' ' then
        LastSpace := Index - 1;
    end;
    if Cut < 1 then
      Cut := 1;
    if (LastSpace > 0) and (LastSpace < Length(Rest)) then
      Cut := LastSpace;
    SetLength(FRows, Length(FRows) + 1);
    FRows[High(FRows)] := TrimRight(Copy(Rest, 1, Cut));
    Rest := Copy(Rest, Cut + 1, MaxInt);
  until Rest = '';
end;

function TTextPrinter.PageCount: LongInt;
begin
  Result := (Length(FRows) + FRowsPerPage - 1) div FRowsPerPage;
  if Result < 1 then
    Result := 1;
end;

function Utf8Glyphs(Font: TOutlineFont; Size: Double; const Text: string): TPdfGlyphList;
var
  Cursor, Start: PChar;
  CodePoint: LongWord;
  Pen: Double;
  Count: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  Count := 0;
  Pen := 0;
  Cursor := PChar(Text);
  Start := Cursor;
  while NextCharacter(Cursor, CodePoint) do
  begin
    Result[Count].Glyph := Font.GlyphOf(CodePoint);
    Result[Count].X := Pen;
    SetString(Result[Count].Text, Start, Cursor - Start);
    Pen := Pen + Font.AdvanceUnits(Result[Count].Glyph) * Size / Font.UnitsPerEm;
    Start := Cursor;
    Inc(Count);
  end;
  SetLength(Result, Count);
end;

function ReadFileBytes(const Path: string): TBytes;
var
  Stream: TFileStream;
begin
  Result := nil;
  try
    Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
    try
      SetLength(Result, Stream.Size);
      if Length(Result) > 0 then
        Stream.ReadBuffer(Result[0], Length(Result));
    finally
      Stream.Free;
    end;
  except
    on EStreamError do
      Result := nil;
  end;
end;

function TTextPrinter.WritePdf(const Order: TPageNumbers): TBytes;
var
  Writer: TPdfWriter;
  Font: TPdfWriterFont;
  Canvas: TPdfCanvas;
  Geometry: TPageGeometry;
  Printed, Page, Row, First, Last: LongInt;
  Y: Double;
  Values: TPageHeaderValues;

  procedure ShowText(const Text: string; X, Baseline: Double);
  var
    Glyphs: TPdfGlyphList;
  begin
    if (Text = '') or (Font = nil) then
      Exit;
    Glyphs := Utf8Glyphs(FFace^.Outlines, FFontSize, Text);
    Canvas.ShowGlyphs(Font, FFontSize, X, Baseline, Glyphs, TextColor);
  end;

  procedure ShowPlaces(const Text: string; Baseline: Double);
  var
    Parts: TPageHeaderText;
    Width: Double;
  begin
    Parts := ExpandPageHeader(Text, Values, PlaceCentre);
    ShowText(Parts[PlaceLeft], Geometry.Margins.Left, Baseline);
    Width := TextWidth(Parts[PlaceCentre]);
    ShowText(Parts[PlaceCentre], (Geometry.Width - Width) / 2, Baseline);
    Width := TextWidth(Parts[PlaceRight]);
    ShowText(Parts[PlaceRight], Geometry.Width - Geometry.Margins.Right - Width, Baseline);
  end;

begin
  Geometry := PageGeometry(FSetup);
  Writer := TPdfWriter.Create;
  try
    Writer.Title := FFileName;
    Writer.Creator := 'Notepad';
    Font := nil;
    if FFace <> nil then
    begin
      if FFace^.Source <> '' then
        Font := Writer.AddFont(ReadFileBytes(FFace^.Source));
      if Font = nil then
        Font := Writer.AddOutlineFont(FFace^.Outlines);
    end;
    Values := MakePageHeaderValues(FFileName, FFileName, '', 1, PageCount, Now);
    for Printed := 0 to High(Order) do
    begin
      Page := Order[Printed];
      if (Page < 1) or (Page > PageCount) then
        Continue;
      Values.PageNumber := Page;
      Canvas := Writer.BeginPage(Geometry.Width, Geometry.Height);
      First := (Page - 1) * FRowsPerPage;
      Last := First + FRowsPerPage - 1;
      if Last > High(FRows) then
        Last := High(FRows);
      Y := Geometry.Margins.Top + FAscent;
      for Row := First to Last do
      begin
        ShowText(FRows[Row], Geometry.Margins.Left, Y);
        Y := Y + FLineHeight;
      end;
      { The header half way down the top margin, the footer half way up
        the bottom one. }
      ShowPlaces(FSetup.Header, Geometry.Margins.Top / 2 + FAscent / 2);
      ShowPlaces(FSetup.Footer, Geometry.Height - Geometry.Margins.Bottom / 2 + FAscent / 2);
      Writer.EndPage;
    end;
    if Writer.PageCount = 0 then
    begin
      Writer.BeginPage(Geometry.Width, Geometry.Height);
      Writer.EndPage;
    end;
    Result := Writer.SaveToBytes;
  finally
    Writer.Free;
  end;
end;

end.
