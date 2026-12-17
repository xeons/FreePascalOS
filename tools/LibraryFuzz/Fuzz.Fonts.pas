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
  The target for libfont: a TrueType or OpenType font (or collection)
  loaded, the character map looked up for Latin, Greek, Cyrillic, CJK
  and emoji, and the first glyphs' advances, kerning and outlines,
  rendered hinted and not, colour glyphs included.
}
unit Fuzz.Fonts;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

procedure FuzzFont(const Data: TBytes);

implementation

uses
  Font.Outlines, Font.TrueType, Font.GlyphRendering;

const
  CodePoints: array[0..11] of LongWord = ($20, $41, $61, $7A, $E9, $3A9, $416, $4E2D, $1F600, $FFFD, $10FFFF, 0);

procedure FuzzFont(const Data: TBytes);
var
  Font: TTrueTypeFont;
  Glyph, Limit: LongWord;
  CodePoint: LongWord;
  Outline: TGlyphOutline;
  Bitmap: TGlyphBitmap;
  Faces, Face: LongInt;
begin
  Faces := FontFaceCount(Data);
  if Faces > 3 then
    Faces := 3;
  if Faces < 1 then
    Faces := 1;
  for Face := 0 to Faces - 1 do
  begin
    Font := LoadTrueTypeFont(Data, Face);
    if Font = nil then
      Continue;
    try
      for CodePoint in CodePoints do
      begin
        Font.GlyphOf(CodePoint);
        Font.GlyphOfVariation(CodePoint, $FE0F);
      end;
      Limit := Font.GlyphCount;
      if Limit > 64 then
        Limit := 64;
      Glyph := 0;
      while Glyph < Limit + 2 do
      begin
        Font.AdvanceUnits(Glyph);
        Font.KerningUnits(Glyph, Glyph + 1);
        Font.LoadOutline(Glyph, Outline);
        if Font.HasColorGlyph(Glyph) then
          Font.RenderColorGlyph(Glyph, 20, Bitmap);
        RenderGlyph(Font, Glyph, 13, 0.25, Glyph mod 2 = 0, Bitmap);
        Inc(Glyph);
      end;
    finally
      Font.Free;
    end;
  end;
end;

end.
