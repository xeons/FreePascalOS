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
  Text strings (ISO 32000-1, 7.9.2.2; ISO 32000-2 adds UTF-8): titles,
  bookmarks, annotation contents. UTF-16BE after its byte order mark
  (language escapes, ESC ... ESC, dropped), UTF-8 after its mark, and
  otherwise PDFDocEncoding: Latin-1 except for a few accents and
  punctuation in 0x18-0x1F and 0x80-0xA0. A byte-swapped UTF-16 mark
  (FF FE), which some writers produce, is read as UTF-16LE.

  The result is UTF-8. AppendCodePointUtf8 is shared with the text
  extraction.
}
unit Pdf.TextStrings;

{$mode objfpc}
{$H+}

interface

function PdfTextString(const Bytes: RawByteString): string;
procedure AppendCodePointUtf8(var Text: string; CodePoint: LongWord);
function CodePointToUtf8(CodePoint: LongWord): string;
{ The Unicode character of a PDFDocEncoding byte. }
function PdfDocEncodingCharacter(Value: Byte): LongWord;
{ The first character of UTF-8 Text (0 if empty or broken). }
function Utf8FirstCodePoint(const Text: string): LongWord;

implementation

const
  { 0x18 - 0x1F: breve, caron, circumflex, dot above, double acute,
    ogonek, ring, small tilde. }
  LowCharacters: array[$18..$1F] of Word = ($02D8, $02C7, $02C6, $02D9, $02DD, $02DB, $02DA, $02DC);
  { 0x80 - 0xA0. }
  HighCharacters: array[$80..$A0] of Word = ($2022, $2020, $2021, $2026, $2014, $2013, $0192, $2044, $2039,
    $203A, $2212, $2030, $201E, $201C, $201D, $2018, $2019, $201A, $2122, $FB01, $FB02, $0141, $0152, $0160,
    $0178, $017D, $0131, $0142, $0153, $0161, $017E, $FFFD, $20AC);

function PdfDocEncodingCharacter(Value: Byte): LongWord;
begin
  case Value of
    $18..$1F: Result := LowCharacters[Value];
    $80..$A0: Result := HighCharacters[Value];
  else
    Result := Value;
  end;
end;

procedure AppendCodePointUtf8(var Text: string; CodePoint: LongWord);
begin
  if CodePoint < $80 then
    Text := Text + AnsiChar(CodePoint)
  else if CodePoint < $800 then
    Text := Text + AnsiChar($C0 or (CodePoint shr 6)) + AnsiChar($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
  begin
    if (CodePoint >= $D800) and (CodePoint < $E000) then
      CodePoint := $FFFD;
    Text := Text + AnsiChar($E0 or (CodePoint shr 12)) + AnsiChar($80 or ((CodePoint shr 6) and $3F)) +
      AnsiChar($80 or (CodePoint and $3F));
  end
  else if CodePoint <= $10FFFF then
    Text := Text + AnsiChar($F0 or (CodePoint shr 18)) + AnsiChar($80 or ((CodePoint shr 12) and $3F)) +
      AnsiChar($80 or ((CodePoint shr 6) and $3F)) + AnsiChar($80 or (CodePoint and $3F))
  else
    AppendCodePointUtf8(Text, $FFFD);
end;

function CodePointToUtf8(CodePoint: LongWord): string;
begin
  Result := '';
  AppendCodePointUtf8(Result, CodePoint);
end;

function Utf16Text(const Bytes: RawByteString; BigEndian: Boolean): string;
var
  Position: LongInt;
  Unit16, Low: LongWord;

  function UnitAt(Index: LongInt): LongWord;
  begin
    if BigEndian then
      Result := (Ord(Bytes[Index]) shl 8) or Ord(Bytes[Index + 1])
    else
      Result := (Ord(Bytes[Index + 1]) shl 8) or Ord(Bytes[Index]);
  end;

begin
  Result := '';
  Position := 3;
  while Position + 1 <= Length(Bytes) do
  begin
    Unit16 := UnitAt(Position);
    Inc(Position, 2);
    if Unit16 = $1B then
    begin
      { A language escape: skipped to the closing ESC. }
      while Position + 1 <= Length(Bytes) do
      begin
        Unit16 := UnitAt(Position);
        Inc(Position, 2);
        if Unit16 = $1B then
          Break;
      end;
      Continue;
    end;
    if (Unit16 >= $D800) and (Unit16 < $DC00) and (Position + 1 <= Length(Bytes)) then
    begin
      Low := UnitAt(Position);
      if (Low >= $DC00) and (Low < $E000) then
      begin
        Inc(Position, 2);
        Unit16 := $10000 + ((Unit16 - $D800) shl 10) + (Low - $DC00);
      end;
    end;
    AppendCodePointUtf8(Result, Unit16);
  end;
end;

function PdfTextString(const Bytes: RawByteString): string;
var
  Index: LongInt;
begin
  if (Length(Bytes) >= 2) and (Bytes[1] = #$FE) and (Bytes[2] = #$FF) then
    Exit(Utf16Text(Bytes, True));
  if (Length(Bytes) >= 2) and (Bytes[1] = #$FF) and (Bytes[2] = #$FE) then
    Exit(Utf16Text(Bytes, False));
  if (Length(Bytes) >= 3) and (Bytes[1] = #$EF) and (Bytes[2] = #$BB) and (Bytes[3] = #$BF) then
    Exit(Copy(Bytes, 4, Length(Bytes)));
  Result := '';
  for Index := 1 to Length(Bytes) do
    AppendCodePointUtf8(Result, PdfDocEncodingCharacter(Ord(Bytes[Index])));
end;

function Utf8FirstCodePoint(const Text: string): LongWord;
var
  Lead, Count, Index: LongInt;
begin
  Result := 0;
  if Text = '' then
    Exit;
  Lead := Ord(Text[1]);
  if Lead < $80 then
    Exit(Lead);
  if Lead and $E0 = $C0 then
  begin
    Result := Lead and $1F;
    Count := 1;
  end
  else if Lead and $F0 = $E0 then
  begin
    Result := Lead and $0F;
    Count := 2;
  end
  else if Lead and $F8 = $F0 then
  begin
    Result := Lead and $07;
    Count := 3;
  end
  else
    Exit(0);
  if Length(Text) < Count + 1 then
    Exit(0);
  for Index := 2 to Count + 1 do
    Result := (Result shl 6) or (Ord(Text[Index]) and $3F);
end;

end.
