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
  TrueType glyph names: the "post" table (OpenType specification,
  post), which a TrueType font in a PDF file is looked up by when the
  PDF names glyphs (a simple font's /Differences).

  Version 1 names the first 258 glyphs with the standard Macintosh
  names, in their order. Version 2 gives each glyph an index: below 258
  a standard name, else a name of its own from the Pascal strings that
  follow. Version 2.5 (deprecated, still found) gives each glyph an
  offset from its own number into the standard names. Version 3 has no
  names. Anything that reaches past the table ends the names there.
}
unit Pdf.TrueTypeGlyphNames;

{$mode objfpc}
{$H+}

interface

uses
  Contnrs,
  Font.FontData;

const
  StandardMacintoshNameCount = 258;
  StandardMacintoshNames: array[0..StandardMacintoshNameCount - 1] of string = (
    '.notdef', '.null', 'nonmarkingreturn', 'space', 'exclam', 'quotedbl', 'numbersign', 'dollar', 'percent',
    'ampersand', 'quotesingle', 'parenleft', 'parenright', 'asterisk', 'plus', 'comma', 'hyphen', 'period',
    'slash', 'zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'colon',
    'semicolon', 'less', 'equal', 'greater', 'question', 'at', 'A', 'B', 'C', 'D', 'E', 'F', 'G', 'H', 'I',
    'J', 'K', 'L', 'M', 'N', 'O', 'P', 'Q', 'R', 'S', 'T', 'U', 'V', 'W', 'X', 'Y', 'Z', 'bracketleft',
    'backslash', 'bracketright', 'asciicircum', 'underscore', 'grave', 'a', 'b', 'c', 'd', 'e', 'f', 'g',
    'h', 'i', 'j', 'k', 'l', 'm', 'n', 'o', 'p', 'q', 'r', 's', 't', 'u', 'v', 'w', 'x', 'y', 'z',
    'braceleft', 'bar', 'braceright', 'asciitilde', 'Adieresis', 'Aring', 'Ccedilla', 'Eacute', 'Ntilde',
    'Odieresis', 'Udieresis', 'aacute', 'agrave', 'acircumflex', 'adieresis', 'atilde', 'aring', 'ccedilla',
    'eacute', 'egrave', 'ecircumflex', 'edieresis', 'iacute', 'igrave', 'icircumflex', 'idieresis', 'ntilde',
    'oacute', 'ograve', 'ocircumflex', 'odieresis', 'otilde', 'uacute', 'ugrave', 'ucircumflex', 'udieresis',
    'dagger', 'degree', 'cent', 'sterling', 'section', 'bullet', 'paragraph', 'germandbls', 'registered',
    'copyright', 'trademark', 'acute', 'dieresis', 'notequal', 'AE', 'Oslash', 'infinity', 'plusminus',
    'lessequal', 'greaterequal', 'yen', 'mu', 'partialdiff', 'summation', 'product', 'pi', 'integral',
    'ordfeminine', 'ordmasculine', 'Omega', 'ae', 'oslash', 'questiondown', 'exclamdown', 'logicalnot',
    'radical', 'florin', 'approxequal', 'Delta', 'guillemotleft', 'guillemotright', 'ellipsis',
    'nonbreakingspace', 'Agrave', 'Atilde', 'Otilde', 'OE', 'oe', 'endash', 'emdash', 'quotedblleft',
    'quotedblright', 'quoteleft', 'quoteright', 'divide', 'lozenge', 'ydieresis', 'Ydieresis', 'fraction',
    'currency', 'guilsinglleft', 'guilsinglright', 'fi', 'fl', 'daggerdbl', 'periodcentered',
    'quotesinglbase', 'quotedblbase', 'perthousand', 'Acircumflex', 'Ecircumflex', 'Aacute', 'Edieresis',
    'Egrave', 'Iacute', 'Icircumflex', 'Idieresis', 'Igrave', 'Oacute', 'Ocircumflex', 'apple', 'Ograve',
    'Uacute', 'Ucircumflex', 'Ugrave', 'dotlessi', 'circumflex', 'tilde', 'macron', 'breve', 'dotaccent',
    'ring', 'cedilla', 'hungarumlaut', 'ogonek', 'caron', 'Lslash', 'lslash', 'Scaron', 'scaron', 'Zcaron',
    'zcaron', 'brokenbar', 'Eth', 'eth', 'Yacute', 'yacute', 'Thorn', 'thorn', 'minus', 'multiply',
    'onesuperior', 'twosuperior', 'threesuperior', 'onehalf', 'onequarter', 'threequarters', 'franc',
    'Gbreve', 'gbreve', 'Idotaccent', 'Scedilla', 'scedilla', 'Cacute', 'cacute', 'Ccaron', 'ccaron',
    'dcroat'
  );

type
  TTrueTypeGlyphNames = class
  private
    FNames: array of string;
    { Glyph + 1 by name, the first glyph of a name. }
    FGlyphs: TFPHashList;
    procedure ReadVersion2(const Post: TFontTable; GlyphCount: LongInt);
    procedure ReadVersion25(const Post: TFontTable; GlyphCount: LongInt);
    procedure IndexNames;
  public
    constructor Create(const Post: TFontTable; GlyphCount: LongInt);
    destructor Destroy; override;
    { The glyph called Name, -1 if none. }
    function GlyphForName(const Name: string): LongInt;
    { Glyph's name, '' if none. }
    function GlyphName(Glyph: LongInt): string;
    function HasNames: Boolean;
  end;

implementation

const
  Version1 = $00010000;
  Version2 = $00020000;
  Version25 = $00025000;
  PostHeaderSize = 32;
  MaximumGlyphs = 65536;
  MaximumNameLength = 255;

constructor TTrueTypeGlyphNames.Create(const Post: TFontTable; GlyphCount: LongInt);
var
  Version: LongWord;
  Glyph: LongInt;
begin
  inherited Create;
  FGlyphs := TFPHashList.Create;
  if (GlyphCount <= 0) or not Has(Post, 0, 4) then
    Exit;
  if GlyphCount > MaximumGlyphs then
    GlyphCount := MaximumGlyphs;
  Version := ReadUnsigned32(Post, 0);
  case Version of
    Version1:
      begin
        if GlyphCount > StandardMacintoshNameCount then
          GlyphCount := StandardMacintoshNameCount;
        SetLength(FNames, GlyphCount);
        for Glyph := 0 to GlyphCount - 1 do
          FNames[Glyph] := StandardMacintoshNames[Glyph];
      end;
    Version2:
      ReadVersion2(Post, GlyphCount);
    Version25:
      ReadVersion25(Post, GlyphCount);
  end;
  IndexNames;
end;

destructor TTrueTypeGlyphNames.Destroy;
begin
  FGlyphs.Free;
  inherited Destroy;
end;

procedure TTrueTypeGlyphNames.ReadVersion2(const Post: TFontTable; GlyphCount: LongInt);
var
  Count: LongInt;
  Glyph: LongInt;
  Position: QWord;
  Strings: array of string;
  StringCount: LongInt;
  Size: LongWord;
  Index: LongWord;
  NameIndex: LongWord;
  Name: string;
begin
  if not Has(Post, PostHeaderSize, 2) then
    Exit;
  Count := ReadUnsigned16(Post, PostHeaderSize);
  { The Pascal strings after the indices, as many as there are. }
  Position := PostHeaderSize + 2 + 2 * QWord(Count);
  if Count > GlyphCount then
    Count := GlyphCount;
  Strings := nil;
  StringCount := 0;
  while Has(Post, Position, 1) and (StringCount < MaximumGlyphs) do
  begin
    Size := ReadByte(Post, Position);
    if not Has(Post, Position + 1, Size) then
      Break;
    SetLength(Name, Size);
    for Index := 1 to Size do
      Name[Index] := Chr(ReadByte(Post, Position + Index));
    if StringCount = Length(Strings) then
      SetLength(Strings, 2 * StringCount + 64);
    Strings[StringCount] := Name;
    Inc(StringCount);
    Position := Position + 1 + Size;
  end;
  SetLength(FNames, Count);
  for Glyph := 0 to Count - 1 do
  begin
    if not Has(Post, PostHeaderSize + 2 + 2 * QWord(Glyph), 2) then
      Break;
    NameIndex := ReadUnsigned16(Post, PostHeaderSize + 2 + 2 * QWord(Glyph));
    if NameIndex < StandardMacintoshNameCount then
      FNames[Glyph] := StandardMacintoshNames[NameIndex]
    else if NameIndex - StandardMacintoshNameCount < LongWord(StringCount) then
      FNames[Glyph] := Strings[NameIndex - StandardMacintoshNameCount];
  end;
end;

procedure TTrueTypeGlyphNames.ReadVersion25(const Post: TFontTable; GlyphCount: LongInt);
var
  Count: LongInt;
  Glyph: LongInt;
  Offset: LongInt;
  NameIndex: LongInt;
begin
  if not Has(Post, PostHeaderSize, 2) then
    Exit;
  Count := ReadUnsigned16(Post, PostHeaderSize);
  if Count > GlyphCount then
    Count := GlyphCount;
  SetLength(FNames, Count);
  for Glyph := 0 to Count - 1 do
  begin
    if not Has(Post, PostHeaderSize + 2 + QWord(Glyph), 1) then
      Break;
    Offset := ShortInt(Byte(ReadByte(Post, PostHeaderSize + 2 + QWord(Glyph))));
    NameIndex := Glyph + Offset;
    if (NameIndex >= 0) and (NameIndex < StandardMacintoshNameCount) then
      FNames[Glyph] := StandardMacintoshNames[NameIndex];
  end;
end;

procedure TTrueTypeGlyphNames.IndexNames;
var
  Glyph: LongInt;
begin
  for Glyph := 0 to High(FNames) do
    if (FNames[Glyph] <> '') and (FGlyphs.FindIndexOf(FNames[Glyph]) < 0) then
      FGlyphs.Add(FNames[Glyph], Pointer(PtrUInt(Glyph + 1)));
end;

function TTrueTypeGlyphNames.GlyphForName(const Name: string): LongInt;
var
  Index: LongInt;
begin
  Result := -1;
  if (Name = '') or (Length(Name) > MaximumNameLength) then
    Exit;
  Index := FGlyphs.FindIndexOf(Name);
  if Index >= 0 then
    Result := LongInt(PtrUInt(FGlyphs[Index])) - 1;
end;

function TTrueTypeGlyphNames.GlyphName(Glyph: LongInt): string;
begin
  if (Glyph >= 0) and (Glyph <= High(FNames)) then
    Result := FNames[Glyph]
  else
    Result := '';
end;

function TTrueTypeGlyphNames.HasNames: Boolean;
begin
  Result := FGlyphs.Count > 0;
end;

end.
