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
  The written form of PDF's simple objects (ISO 32000-1, 7.3) for the
  writer: numbers with at most four decimals and a point whatever the
  locale, names with #xx escapes, literal and hexadecimal strings, text
  strings (ASCII as it is, anything else UTF-16BE with its byte order
  mark) and dates (D:YYYYMMDDHHmmSSZ).
}
unit Pdf.WriterSyntax;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

{ A number as PDF writes it: an integer without a point, else up to four
  decimals with trailing zeros dropped. }
function PdfNumber(Value: Double): string;
{ /Name with the characters a name cannot hold as #xx. }
function PdfName(const Name: string): string;
{ (bytes) with backslash escapes for \, ( and ) and line breaks. }
function PdfLiteralString(const Bytes: RawByteString): string;
{ <hex digits> of the bytes. }
function PdfHexString(const Bytes: RawByteString): string;
{ A text string from UTF-8: printable ASCII as a literal string, else
  UTF-16BE with a byte order mark, in hexadecimal. }
function PdfTextString(const Utf8: string): string;
{ UTF-8 as UTF-16BE bytes (characters past U+FFFF as surrogate pairs;
  broken sequences as U+FFFD). }
function Utf8ToUtf16BigEndian(const Utf8: string): RawByteString;
{ (D:YYYYMMDDHHmmSSZ) of a time in UTC. }
function PdfDate(UniversalTime: TDateTime): string;
{ Four hexadecimal digits of a 16-bit value. }
function Hex4(Value: LongWord): string;

implementation

function PdfNumber(Value: Double): string;
var
  Scaled: Int64;
  Negative: Boolean;
  Whole, Fraction: Int64;
begin
  if (Value <> Value) or (Abs(Value) > 1e12) then
    Exit('0');
  Scaled := Round(Value * 10000);
  Negative := Scaled < 0;
  Scaled := Abs(Scaled);
  Whole := Scaled div 10000;
  Fraction := Scaled mod 10000;
  Result := IntToStr(Whole);
  if Fraction <> 0 then
  begin
    Result := Result + '.' + Format('%.4d', [Fraction]);
    while Result[Length(Result)] = '0' do
      SetLength(Result, Length(Result) - 1);
  end;
  if Negative and (Scaled <> 0) then
    Result := '-' + Result;
end;

function PdfName(const Name: string): string;
var
  Index: Integer;
  Character: Char;
begin
  Result := '/';
  for Index := 1 to Length(Name) do
  begin
    Character := Name[Index];
    if (Character <= ' ') or (Character > '~') or (Pos(Character, '#/()<>[]{}%') > 0) then
      Result := Result + '#' + IntToHex(Ord(Character), 2)
    else
      Result := Result + Character;
  end;
end;

function PdfLiteralString(const Bytes: RawByteString): string;
var
  Index: Integer;
begin
  Result := '(';
  for Index := 1 to Length(Bytes) do
    case Bytes[Index] of
      '\', '(', ')': Result := Result + '\' + Bytes[Index];
      #13: Result := Result + '\r';
      #10: Result := Result + '\n';
    else
      Result := Result + Bytes[Index];
    end;
  Result := Result + ')';
end;

function PdfHexString(const Bytes: RawByteString): string;
const
  Digits: array[0..15] of Char = '0123456789ABCDEF';
var
  Index: Integer;
begin
  SetLength(Result, Length(Bytes) * 2 + 2);
  Result[1] := '<';
  for Index := 1 to Length(Bytes) do
  begin
    Result[Index * 2] := Digits[Ord(Bytes[Index]) shr 4];
    Result[Index * 2 + 1] := Digits[Ord(Bytes[Index]) and 15];
  end;
  Result[Length(Result)] := '>';
end;

function Hex4(Value: LongWord): string;
begin
  Result := IntToHex(Value and $FFFF, 4);
end;

procedure AppendUnit(var Target: RawByteString; Value: LongWord);
begin
  Target := Target + Chr((Value shr 8) and $FF) + Chr(Value and $FF);
end;

function Utf8ToUtf16BigEndian(const Utf8: string): RawByteString;
var
  Index, Extra: Integer;
  Lead: Byte;
  CodePoint: LongWord;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Utf8) do
  begin
    Lead := Ord(Utf8[Index]);
    Extra := 0;
    if Lead < $80 then
      CodePoint := Lead
    else if (Lead and $E0) = $C0 then
    begin
      CodePoint := Lead and $1F;
      Extra := 1;
    end
    else if (Lead and $F0) = $E0 then
    begin
      CodePoint := Lead and $0F;
      Extra := 2;
    end
    else if (Lead and $F8) = $F0 then
    begin
      CodePoint := Lead and $07;
      Extra := 3;
    end
    else
      CodePoint := $FFFD;
    Inc(Index);
    while (Extra > 0) and (Index <= Length(Utf8)) and ((Ord(Utf8[Index]) and $C0) = $80) do
    begin
      CodePoint := (CodePoint shl 6) or (Ord(Utf8[Index]) and $3F);
      Inc(Index);
      Dec(Extra);
    end;
    if (Extra > 0) or (CodePoint > $10FFFF) then
      CodePoint := $FFFD;
    if CodePoint >= $10000 then
    begin
      Dec(CodePoint, $10000);
      AppendUnit(Result, $D800 + (CodePoint shr 10));
      AppendUnit(Result, $DC00 + (CodePoint and $3FF));
    end
    else
      AppendUnit(Result, CodePoint);
  end;
end;

function PdfTextString(const Utf8: string): string;
var
  Index: Integer;
  Plain: Boolean;
begin
  Plain := True;
  for Index := 1 to Length(Utf8) do
    if (Utf8[Index] < ' ') or (Utf8[Index] > '~') then
      Plain := False;
  if Plain then
    Result := PdfLiteralString(Utf8)
  else
    Result := PdfHexString(#$FE#$FF + Utf8ToUtf16BigEndian(Utf8));
end;

function PdfDate(UniversalTime: TDateTime): string;
begin
  Result := '(D:' + FormatDateTime('yyyymmddhhnnss', UniversalTime) + 'Z)';
end;

end.
