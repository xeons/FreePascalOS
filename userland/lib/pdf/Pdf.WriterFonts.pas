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
  Fonts in a written PDF. TPdfWriterFont is what a page's text needs of
  one: the font resource and the code that show a glyph, and the
  glyph's advance; the font writes its objects when the document is
  saved, knowing by then every glyph shown.

  TPdfEmbeddedFont embeds a TrueType or OpenType font file as a Type0
  font with Identity-H encoding, so a code is the glyph id (two bytes):
  TrueType outlines as a CIDFontType2 whose FontFile2 is subset to the
  glyphs shown (Pdf.WriterFontFiles, glyph ids kept: CIDToGIDMap
  Identity), CFF outlines as a CIDFontType0 whose FontFile3 is the
  whole OpenType file (not subset). A CFF2 (variable) font is refused:
  TPdfOutlineFont draws it instead. The widths (W) list only the glyphs shown, and a
  ToUnicode CMap maps each glyph to the text it was first shown for, so
  the text can be selected, searched and copied.
}
unit Pdf.WriterFonts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.FontData,
  Font.TrueType,
  Pdf.WriterFile,
  Pdf.WriterFontFiles;

type
  TPdfWriterFont = class
  public
    { The font dictionary's object (Resource) and the bytes (Code) that
      show Glyph, which stands for Text (UTF-8, '' when it is part of a
      character shown by another glyph), and its advance in ems; False
      when the font cannot show it. }
    function Encode(Glyph: LongWord; const Text: string; out Resource: LongInt; out Code: RawByteString;
      out Advance: Double): Boolean; virtual; abstract;
    { Writes the font's objects (once, when the document is saved). }
    procedure Finish(Builder: TPdfFileBuilder); virtual; abstract;
  end;

  TPdfEmbeddedFont = class(TPdfWriterFont)
  private
    FFace: TSfntFace;
    FFont: TTrueTypeFont;
    FFontObject: LongInt;
    FUsed: array of Boolean;
    FTexts: array of string;
    FIsCff: Boolean;
    function SubsetTag: string;
    function WidthsArray: string;
  public
    { The face FaceIndex of the font file in Data; nil when it is not a
      font with outlines that can be embedded. }
    class function Load(Builder: TPdfFileBuilder; const Data: TBytes; FaceIndex: LongInt = 0): TPdfEmbeddedFont;
    destructor Destroy; override;
    function Encode(Glyph: LongWord; const Text: string; out Resource: LongInt; out Code: RawByteString;
      out Advance: Double): Boolean; override;
    procedure Finish(Builder: TPdfFileBuilder); override;
    property FontObject: LongInt read FFontObject;
  end;

{ A ToUnicode CMap (ISO 32000-1, 9.10.3) mapping each code of CodeBytes
  bytes to its text (UTF-8); codes with no text are left out. }
function BuildToUnicodeCMap(CodeBytes: LongInt; const Codes: array of LongWord; const Texts: array of string): string;

implementation

uses
  Pdf.WriterSyntax;

function CodeHex(Code: LongWord; CodeBytes: LongInt): string;
begin
  if CodeBytes = 1 then
    Result := '<' + IntToHex(Code and $FF, 2) + '>'
  else
    Result := '<' + Hex4(Code) + '>';
end;

function BuildToUnicodeCMap(CodeBytes: LongInt; const Codes: array of LongWord; const Texts: array of string): string;
var
  Index, InBlock, Mapped: LongInt;
  Block, Range: string;
begin
  if CodeBytes = 1 then
    Range := '<00> <FF>'
  else
    Range := '<0000> <FFFF>';
  Result := '/CIDInit /ProcSet findresource begin'#10'12 dict begin'#10'begincmap'#10 +
    '/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def'#10 +
    '/CMapName /Adobe-Identity-UCS def'#10'/CMapType 2 def'#10 +
    '1 begincodespacerange'#10 + Range + #10'endcodespacerange'#10;
  Block := '';
  InBlock := 0;
  Mapped := 0;
  for Index := 0 to High(Codes) do
  begin
    if Texts[Index] = '' then
      Continue;
    Block := Block + CodeHex(Codes[Index], CodeBytes) + ' ' + PdfHexString(Utf8ToUtf16BigEndian(Texts[Index])) + #10;
    Inc(InBlock);
    Inc(Mapped);
    { At most 100 entries a block. }
    if InBlock = 100 then
    begin
      Result := Result + '100 beginbfchar'#10 + Block + 'endbfchar'#10;
      Block := '';
      InBlock := 0;
    end;
  end;
  if InBlock > 0 then
    Result := Result + IntToStr(InBlock) + ' beginbfchar'#10 + Block + 'endbfchar'#10;
  Result := Result + 'endcmap'#10'CMapName currentdict /CMap defineresource pop'#10'end'#10'end'#10;
end;

class function TPdfEmbeddedFont.Load(Builder: TPdfFileBuilder; const Data: TBytes;
  FaceIndex: LongInt): TPdfEmbeddedFont;
var
  Face: TSfntFace;
  Font: TTrueTypeFont;
  Table: TFontTable;
begin
  Result := nil;
  { CFF2 (variable CFF) has no place in a PDF 1.7 font file. }
  if not ReadSfntFace(Data, FaceIndex, Face) or FindSfntTable(Face, 'CFF2', Table) then
    Exit;
  Font := LoadTrueTypeFont(Data, FaceIndex);
  if Font = nil then
    Exit;
  { A CFF font is embedded whole, which a collection's face cannot be. }
  if (Font.Kind = BitmapsOnly) or (Font.UnitsPerEm <= 0) or
     ((Font.Kind = CffOutlines) and (FontFaceCount(Data) <> 1)) then
  begin
    Font.Free;
    Exit;
  end;
  Result := TPdfEmbeddedFont.Create;
  Result.FFace := Face;
  Result.FFont := Font;
  Result.FIsCff := Font.Kind = CffOutlines;
  SetLength(Result.FUsed, Font.GlyphCount);
  SetLength(Result.FTexts, Font.GlyphCount);
  Result.FFontObject := Builder.ReserveObject;
end;

destructor TPdfEmbeddedFont.Destroy;
begin
  FFont.Free;
  inherited Destroy;
end;

function TPdfEmbeddedFont.Encode(Glyph: LongWord; const Text: string; out Resource: LongInt;
  out Code: RawByteString; out Advance: Double): Boolean;
begin
  if Glyph >= LongWord(Length(FUsed)) then
    Glyph := 0;
  if not FUsed[Glyph] then
  begin
    FUsed[Glyph] := True;
    FTexts[Glyph] := Text;
  end
  else if (FTexts[Glyph] = '') and (Text <> '') then
    FTexts[Glyph] := Text;
  Resource := FFontObject;
  Code := Chr(Glyph shr 8) + Chr(Glyph and $FF);
  Advance := FFont.AdvanceUnits(Glyph) / FFont.UnitsPerEm;
  Result := True;
end;

function TPdfEmbeddedFont.SubsetTag: string;
var
  Hash: LongWord;
  Index: LongInt;
begin
  { Six capitals that differ between subsets (ISO 32000-1, 9.6.4). }
  Hash := 2166136261 xor LongWord(FFontObject);
  for Index := 0 to High(FUsed) do
    if FUsed[Index] then
    begin
      {$push}{$q-}{$r-}
      Hash := (Hash xor LongWord(Index)) * 16777619;
      {$pop}
    end;
  Result := '';
  for Index := 1 to 6 do
  begin
    Result := Result + Chr(Ord('A') + Hash mod 26);
    Hash := Hash div 26 + LongWord(Index) * 7919;
  end;
end;

function TPdfEmbeddedFont.WidthsArray: string;
var
  Glyph, RunStart: LongInt;
  Run: string;
begin
  Result := '[';
  Glyph := 0;
  while Glyph <= High(FUsed) do
  begin
    if not FUsed[Glyph] then
    begin
      Inc(Glyph);
      Continue;
    end;
    RunStart := Glyph;
    Run := '';
    while (Glyph <= High(FUsed)) and FUsed[Glyph] do
    begin
      Run := Run + PdfNumber(FFont.AdvanceUnits(Glyph) * 1000 / FFont.UnitsPerEm) + ' ';
      Inc(Glyph);
    end;
    Result := Result + IntToStr(RunStart) + ' [' + Trim(Run) + '] ';
  end;
  Result := Trim(Result) + ']';
end;

procedure TPdfEmbeddedFont.Finish(Builder: TPdfFileBuilder);
var
  Name, FontFile, Descendant, GlyphMap: string;
  XMin, YMin, XMax, YMax, Flags: LongInt;
  Codes: array of LongWord;
  Texts: array of string;
  Program_: TBytes;
  Bytes: RawByteString;
  Glyph, Count, FileObject, DescriptorObject, DescendantObject, UnicodeObject: LongInt;
  PerUnit: Double;
begin
  Name := SfntPostScriptName(FFace);
  if Name = '' then
    Name := 'Font' + IntToStr(FFontObject);
  { Only a subset carries a tag. }
  if not FIsCff then
    Name := SubsetTag + '+' + Name;
  PerUnit := 1000 / FFont.UnitsPerEm;

  if FIsCff then
  begin
    Program_ := FFace.Data;
    FontFile := '/FontFile3';
  end
  else
  begin
    Program_ := SubsetTrueTypeFont(FFace, FUsed);
    if Program_ = nil then
      Program_ := FFace.Data;
    FontFile := '/FontFile2';
  end;
  Bytes := '';
  SetLength(Bytes, Length(Program_));
  if Length(Program_) > 0 then
    Move(Program_[0], Bytes[1], Length(Program_));
  if FIsCff then
    FileObject := Builder.AddStream('/Subtype /OpenType', Bytes)
  else
    FileObject := Builder.AddStream('/Length1 ' + IntToStr(Length(Bytes)), Bytes);

  SfntBoundingBox(FFace, XMin, YMin, XMax, YMax);
  { Nonsymbolic, and italic when the font says so. }
  Flags := 32;
  if FFont.Italic then
    Flags := Flags or 64;
  DescriptorObject := Builder.AddObject('<< /Type /FontDescriptor /FontName ' + PdfName(Name) +
    ' /Flags ' + IntToStr(Flags) + ' /FontBBox [' + PdfNumber(XMin * PerUnit) + ' ' + PdfNumber(YMin * PerUnit) +
    ' ' + PdfNumber(XMax * PerUnit) + ' ' + PdfNumber(YMax * PerUnit) + '] /ItalicAngle 0 /Ascent ' +
    PdfNumber(FFont.Ascender * PerUnit) + ' /Descent ' + PdfNumber(-FFont.Descender * PerUnit) +
    ' /CapHeight ' + PdfNumber(FFont.Ascender * PerUnit) + ' /StemV 80 ' + FontFile + ' ' +
    PdfReference(FileObject) + ' >>');

  if FIsCff then
    Descendant := '/CIDFontType0'
  else
    Descendant := '/CIDFontType2';
  GlyphMap := '';
  if not FIsCff then
    GlyphMap := ' /CIDToGIDMap /Identity';
  DescendantObject := Builder.AddObject('<< /Type /Font /Subtype ' + Descendant + ' /BaseFont ' + PdfName(Name) +
    ' /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor ' +
    PdfReference(DescriptorObject) + ' /DW 1000 /W ' + WidthsArray + GlyphMap + ' >>');

  Codes := nil;
  Texts := nil;
  Count := 0;
  for Glyph := 0 to High(FUsed) do
    if FUsed[Glyph] and (FTexts[Glyph] <> '') then
    begin
      SetLength(Codes, Count + 1);
      SetLength(Texts, Count + 1);
      Codes[Count] := Glyph;
      Texts[Count] := FTexts[Glyph];
      Inc(Count);
    end;
  UnicodeObject := Builder.AddStream('', BuildToUnicodeCMap(2, Codes, Texts));

  Builder.SetObject(FFontObject, '<< /Type /Font /Subtype /Type0 /BaseFont ' + PdfName(Name) +
    ' /Encoding /Identity-H /DescendantFonts [' + PdfReference(DescendantObject) + '] /ToUnicode ' +
    PdfReference(UnicodeObject) + ' >>');
end;

end.
