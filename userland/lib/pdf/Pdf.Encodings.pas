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
  Character encodings of simple fonts (ISO 32000-1, 9.6.6 and Annex D)
  and glyph names.

  An encoding gives each of the 256 codes a glyph name ('' for none):
  StandardEncoding (Adobe's, the default of Type 1 fonts), WinAnsi,
  MacRoman, MacExpert, and the built-in encodings of Symbol and
  ZapfDingbats (Pdf.EncodingData.inc).

  Glyph names become Unicode through the Adobe Glyph List
  (Pdf.GlyphListData.inc, BSD-3-Clause, Copyright Adobe; both files are
  written by make-pdf-tables.py) and its naming conventions: uniXXXX,
  uXXXX to uXXXXXX, a name's part before a period (A.sc is A) and the
  first of several joined by underscores.
}
unit Pdf.Encodings;

{$mode objfpc}
{$H+}

interface

type
  TEncodingNames = array[0..255] of string;
  PEncodingNames = ^TEncodingNames;

{$i Pdf.EncodingData.inc}

{ The encoding called Name (StandardEncoding, WinAnsiEncoding,
  MacRomanEncoding, MacExpertEncoding); nil if none. }
function EncodingNamed(const Name: string): PEncodingNames;
{ The Unicode character a glyph name stands for; 0 if unknown. }
function GlyphNameToUnicode(const Name: string): LongWord;
{ The code a name has in an encoding, -1 if none. }
function CodeOfName(const Encoding: TEncodingNames; const Name: string): LongInt;

implementation

uses
  SysUtils;

{$i Pdf.GlyphListData.inc}

function EncodingNamed(const Name: string): PEncodingNames;
begin
  if Name = 'StandardEncoding' then
    Result := @StandardEncodingNames
  else if Name = 'WinAnsiEncoding' then
    Result := @WinAnsiEncodingNames
  else if Name = 'MacRomanEncoding' then
    Result := @MacRomanEncodingNames
  else if Name = 'MacExpertEncoding' then
    Result := @MacExpertEncodingNames
  else
    Result := nil;
end;

function SearchGlyphList(const Name: string): LongWord;
var
  Low, High, Middle, Comparison: LongInt;
begin
  Low := 0;
  High := GlyphListCount - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    Comparison := CompareStr(GlyphListNames[Middle], Name);
    if Comparison = 0 then
      Exit(GlyphListCodes[Middle]);
    if Comparison < 0 then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Result := 0;
end;

function HexadecimalValue(const Text: string; out Value: LongWord): Boolean;
var
  Index: LongInt;
  Digit: LongInt;
begin
  Value := 0;
  Result := (Length(Text) > 0) and (Length(Text) <= 6);
  if not Result then
    Exit;
  for Index := 1 to Length(Text) do
  begin
    case Text[Index] of
      '0'..'9': Digit := Ord(Text[Index]) - Ord('0');
      'A'..'F': Digit := Ord(Text[Index]) - Ord('A') + 10;
      'a'..'f': Digit := Ord(Text[Index]) - Ord('a') + 10;
    else
      Exit(False);
    end;
    Value := Value * 16 + LongWord(Digit);
  end;
end;

function GlyphNameToUnicode(const Name: string): LongWord;
var
  Base: string;
  Separator: LongInt;
  Value: LongWord;
begin
  Result := 0;
  if Name = '' then
    Exit;
  Result := SearchGlyphList(Name);
  if Result <> 0 then
    Exit;
  Base := Name;
  Separator := Pos('.', Base);
  if Separator > 1 then
    Base := Copy(Base, 1, Separator - 1);
  Separator := Pos('_', Base);
  if Separator > 1 then
    Base := Copy(Base, 1, Separator - 1);
  if Base <> Name then
  begin
    Result := SearchGlyphList(Base);
    if Result <> 0 then
      Exit;
  end;
  if (Length(Base) >= 7) and (Copy(Base, 1, 3) = 'uni') and HexadecimalValue(Copy(Base, 4, 4), Value) then
    Exit(Value);
  if (Length(Base) >= 5) and (Length(Base) <= 7) and (Base[1] = 'u') and
    HexadecimalValue(Copy(Base, 2, 6), Value) and (Value <= $10FFFF) then
    Exit(Value);
end;

function CodeOfName(const Encoding: TEncodingNames; const Name: string): LongInt;
var
  Code: LongInt;
begin
  for Code := 0 to 255 do
    if Encoding[Code] = Name then
      Exit(Code);
  Result := -1;
end;

end.
