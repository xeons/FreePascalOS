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
  Font programs: the glyph shapes a PDF font draws with, whatever file
  format holds them (an embedded Type 1, CFF or TrueType program, or a
  system font standing in for one that is not embedded).

  A program numbers its glyphs from 0 and gives each one's outline in
  its own units, which FontMatrix maps to text space (1/1000 for most
  Type 1 and CFF programs, 1/unitsPerEm for TrueType). The PDF font
  (Pdf.Fonts) decides which glyph a character code shows, through the
  lookups here: by glyph name (Type 1, CFF, TrueType's post table), by
  the program's built-in encoding, by CID (CID-keyed CFF), or by a
  character map (TrueType's cmap). Each lookup gives -1 when the
  program cannot answer.
}
unit Pdf.FontPrograms;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Font.Outlines;

type
  TFontMatrix = array[0..5] of Double;

  { Which character map a TrueType lookup uses. }
  TCharacterMapKind = (CharacterMapUnicode, CharacterMapSymbol, CharacterMapMacRoman);

  TPdfFontProgram = class
  protected
    FFontMatrix: TFontMatrix;
  public
    constructor Create;
    function GlyphCount: LongInt; virtual; abstract;
    { The outline of Glyph in program units; False if it is missing or
      broken (drawn as nothing). An empty glyph is True with no points. }
    function GlyphOutline(Glyph: LongInt; out Outline: TGlyphOutline): Boolean; virtual; abstract;
    { The advance the program gives Glyph, in program units (0 if none). }
    function GlyphAdvance(Glyph: LongInt): Double; virtual;
    function GlyphForName(const Name: string): LongInt; virtual;
    { The name the program gives Glyph (Type 1, bare CFF), '' if none. }
    function GlyphName(Glyph: LongInt): string; virtual;
    { The glyph the program's own encoding gives Code (0-255). }
    function GlyphForBuiltInCode(Code: LongInt): LongInt; virtual;
    { The glyph name the program's own encoding gives Code, '' if none. }
    function BuiltInCodeName(Code: LongInt): string; virtual;
    { CID-keyed programs: the glyph for CID; others give -1. }
    function GlyphForCid(Cid: LongInt): LongInt; virtual;
    function IsCidKeyed: Boolean; virtual;
    { TrueType: the glyph a character map gives Code. }
    function GlyphForCharacter(Kind: TCharacterMapKind; Code: LongWord): LongInt; virtual;
    function HasCharacterMap(Kind: TCharacterMapKind): Boolean; virtual;
    property FontMatrix: TFontMatrix read FFontMatrix;
  end;

function IdentityFontMatrix(Scale: Double): TFontMatrix;

implementation

function IdentityFontMatrix(Scale: Double): TFontMatrix;
begin
  Result[0] := Scale;
  Result[1] := 0;
  Result[2] := 0;
  Result[3] := Scale;
  Result[4] := 0;
  Result[5] := 0;
end;

constructor TPdfFontProgram.Create;
begin
  inherited Create;
  FFontMatrix := IdentityFontMatrix(0.001);
end;

function TPdfFontProgram.GlyphAdvance(Glyph: LongInt): Double;
begin
  Result := 0;
end;

function TPdfFontProgram.GlyphForName(const Name: string): LongInt;
begin
  Result := -1;
end;

function TPdfFontProgram.GlyphName(Glyph: LongInt): string;
begin
  Result := '';
end;

function TPdfFontProgram.GlyphForBuiltInCode(Code: LongInt): LongInt;
begin
  Result := -1;
end;

function TPdfFontProgram.BuiltInCodeName(Code: LongInt): string;
begin
  Result := '';
end;

function TPdfFontProgram.GlyphForCid(Cid: LongInt): LongInt;
begin
  Result := -1;
end;

function TPdfFontProgram.IsCidKeyed: Boolean;
begin
  Result := False;
end;

function TPdfFontProgram.GlyphForCharacter(Kind: TCharacterMapKind; Code: LongWord): LongInt;
begin
  Result := -1;
end;

function TPdfFontProgram.HasCharacterMap(Kind: TCharacterMapKind): Boolean;
begin
  Result := False;
end;

end.
