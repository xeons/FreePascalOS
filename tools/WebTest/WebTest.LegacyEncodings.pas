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
  Checks of the multi-byte decoders and of the encoders (form
  submission and URL queries in legacy-encoded documents): known
  sequences, the error cases where the standard restores bytes, the
  same input in one byte pieces, and a round trip of every pointer of
  each index through its encoder.
}
unit WebTest.LegacyEncodings;

{$mode objfpc}
{$H+}

interface

procedure RunLegacyEncodingTests;

implementation

uses
  SysUtils,
  TestChecks,
  Url.PercentEncoding,
  Web.TextBuffers,
  Web.Encoding.Labels,
  Web.Encoding.Decoders,
  Web.Encoding.DecoderFactory,
  Web.Encoding.Encoders,
  Web.Encoding.MultiByteIndexes,
  Web.Forms.Submission,
  Web.Encoding.Utf8;

const
  Replacement = #$EF#$BF#$BD;

function Hex(const Bytes: string): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 1 to Length(Bytes) do
    Result := Result + IntToHex(Ord(Bytes[Index]), 2);
end;

function U(CodePoint: LongWord): string;
begin
  Result := EncodeCodePoint(CodePoint);
end;

procedure CheckDecode(Encoding: TTextEncoding; const Bytes, Expected, Name: string);
var
  Decoder: TTextDecoder;
  Output: TTextBuffer;
  Index: Integer;
  Actual: string;
begin
  Actual := DecodeBytes(Bytes, Encoding);
  Check(Actual = Expected, Name + ' (' + Hex(Actual) + ')');
  Decoder := CreateDecoder(Encoding);
  Output := TTextBuffer.Create;
  try
    for Index := 1 to Length(Bytes) do
      Decoder.Decode(PByte(@Bytes[Index]), 1, Output, False);
    Decoder.Decode(nil, 0, Output, True);
    Check(Output.Text = Expected, Name + ' in one byte pieces (' + Hex(Output.Text) + ')');
  finally
    Output.Free;
    Decoder.Free;
  end;
end;

procedure CheckEncode(Encoding: TTextEncoding; const Text, Expected, Name: string);
var
  Actual: string;
begin
  Actual := EncodeText(Text, Encoding);
  Check(Actual = Expected, Name + ' (' + Hex(Actual) + ')');
end;

procedure TestChineseDecoders;
begin
  CheckDecode(TextEncodingGbk, 'a'#$C4#$E3'b', 'a' + U($4F60) + 'b', 'GBK: a two-byte character');
  CheckDecode(TextEncodingGbk, #$80, U($20AC), 'GBK: 0x80 is the euro sign');
  CheckDecode(TextEncodingGb18030, #$81#$30#$81#$30, U($80), 'gb18030: four bytes, U+0080');
  CheckDecode(TextEncodingGb18030, #$90#$30#$81#$30, U($10000), 'gb18030: four bytes, U+10000');
  CheckDecode(TextEncodingGb18030, #$84#$31#$A4#$39, U($FFFF), 'gb18030: four bytes, U+FFFF');
  CheckDecode(TextEncodingGb18030, #$81#$30#$81'A', Replacement + '0' + U($4E04),
    'gb18030: a broken four-byte sequence restores its bytes');
  CheckDecode(TextEncodingGb18030, #$81#$30'x', Replacement + '0x', 'gb18030: two bytes of four, then ASCII');
  CheckDecode(TextEncodingGb18030, #$81' ', Replacement + ' ', 'gb18030: a lead, then ASCII restored');
  CheckDecode(TextEncodingGb18030, #$FF, Replacement, 'gb18030: 0xFF');
  CheckDecode(TextEncodingGb18030, 'x'#$81, 'x' + Replacement, 'gb18030: a lead at the end');
  CheckDecode(TextEncodingBig5, #$A4#$40, U($4E00), 'Big5: one');
  CheckDecode(TextEncodingBig5, #$88#$62#$88#$64, U($CA) + U($304) + U($CA) + U($30C),
    'Big5: pointers with two code points');
  CheckDecode(TextEncodingBig5, #$87#$40, U($43F0), 'Big5: an HKSCS pointer');
  CheckDecode(TextEncodingBig5, #$A1' ', Replacement + ' ', 'Big5: a lead, then ASCII restored');
  CheckDecode(TextEncodingBig5, #$80, Replacement, 'Big5: 0x80');
end;

procedure TestJapaneseDecoders;
begin
  CheckDecode(TextEncodingShiftJis, #$82#$A0, U($3042), 'Shift_JIS: hiragana a');
  CheckDecode(TextEncodingShiftJis, #$B1#$5C#$80, U($FF71) + '\' + U($80), 'Shift_JIS: katakana, backslash, 0x80');
  CheckDecode(TextEncodingShiftJis, #$F0#$40, U($E000), 'Shift_JIS: the user-defined area');
  CheckDecode(TextEncodingShiftJis, #$81' ', Replacement + ' ', 'Shift_JIS: a lead, then ASCII restored');
  CheckDecode(TextEncodingShiftJis, #$82#$A0#$82, U($3042) + Replacement, 'Shift_JIS: a lead at the end');
  CheckDecode(TextEncodingShiftJis, #$A0, Replacement, 'Shift_JIS: 0xA0');
  CheckDecode(TextEncodingEucJp, #$A4#$A2, U($3042), 'EUC-JP: hiragana a');
  CheckDecode(TextEncodingEucJp, #$8E#$B1, U($FF71), 'EUC-JP: half-width katakana');
  CheckDecode(TextEncodingEucJp, #$8F#$B0#$A1, U($4E02), 'EUC-JP: JIS X 0212');
  CheckDecode(TextEncodingEucJp, #$A4'x', Replacement + 'x', 'EUC-JP: a lead, then ASCII restored');
  CheckDecode(TextEncodingIso2022Jp, 'a'#$1B'$B'#$24#$22#$1B'(Bb', 'a' + U($3042) + 'b', 'ISO-2022-JP: JIS X 0208');
  CheckDecode(TextEncodingIso2022Jp, #$1B'(J\~'#$1B'(B\', U($A5) + U($203E) + '\', 'ISO-2022-JP: Roman');
  CheckDecode(TextEncodingIso2022Jp, #$1B'(I1'#$1B'(B', U($FF71), 'ISO-2022-JP: katakana');
  CheckDecode(TextEncodingIso2022Jp, #$1B'(B'#$1B'(Ba', Replacement + 'a', 'ISO-2022-JP: two escapes in a row');
  CheckDecode(TextEncodingIso2022Jp, #$1B'x', Replacement + 'x', 'ISO-2022-JP: a broken escape');
  CheckDecode(TextEncodingIso2022Jp, #$1B'(', Replacement + '(', 'ISO-2022-JP: an escape cut short');
  CheckDecode(TextEncodingIso2022Jp, #$1B'$B'#$24, Replacement, 'ISO-2022-JP: a lead at the end');
  CheckDecode(TextEncodingIso2022Jp, #$0E#$80, Replacement + Replacement, 'ISO-2022-JP: shift out and 0x80');
end;

procedure TestKoreanDecoder;
begin
  CheckDecode(TextEncodingEucKr, #$B0#$A1, U($AC00), 'EUC-KR: ga');
  CheckDecode(TextEncodingEucKr, #$81#$41, U($AC02), 'EUC-KR: the windows-949 extension');
  CheckDecode(TextEncodingEucKr, #$B0' ', Replacement + ' ', 'EUC-KR: a lead, then ASCII restored');
  CheckDecode(TextEncodingEucKr, #$80, Replacement, 'EUC-KR: 0x80');
end;

procedure TestEncoders;
begin
  CheckEncode(TextEncodingShiftJis, U($3042) + U($A5) + U($FF71), #$82#$A0#$5C#$B1, 'Shift_JIS encoder');
  CheckEncode(TextEncodingShiftJis, U($20AC), '&#8364;', 'Shift_JIS encoder: the euro sign is an error');
  CheckEncode(TextEncodingShiftJis, U($2212), #$81#$7C, 'Shift_JIS encoder: minus sign as full-width hyphen');
  CheckEncode(TextEncodingEucJp, U($3042) + U($FF71), #$A4#$A2#$8E#$B1, 'EUC-JP encoder');
  CheckEncode(TextEncodingIso2022Jp, 'a' + U($3042) + 'b', 'a'#$1B'$B'#$24#$22#$1B'(Bb', 'ISO-2022-JP encoder');
  CheckEncode(TextEncodingIso2022Jp, U($A5) + 'a', #$1B'(J'#$5C'a'#$1B'(B', 'ISO-2022-JP encoder: Roman');
  CheckEncode(TextEncodingIso2022Jp, U($3042) + U($E9), #$1B'$B'#$24#$22#$1B'(B&#233;',
    'ISO-2022-JP encoder: an error after JIS X 0208');
  CheckEncode(TextEncodingIso2022Jp, U($FF71), #$1B'$B'#$25#$22#$1B'(B', 'ISO-2022-JP encoder: katakana');
  CheckEncode(TextEncodingIso2022Jp, #$0E, '&#65533;', 'ISO-2022-JP encoder: shift out');
  CheckEncode(TextEncodingGb18030, U($10000) + U($20AC), #$90#$30#$81#$30#$A2#$E3, 'gb18030 encoder');
  CheckEncode(TextEncodingGbk, U($10000) + U($20AC), '&#65536;'#$80, 'GBK encoder');
  CheckEncode(TextEncodingGb18030, U($E5E5), '&#58853;', 'gb18030 encoder: U+E5E5');
  CheckEncode(TextEncodingGb18030, U($E7C7), #$81#$35#$F4#$37, 'gb18030 encoder: U+E7C7');
  CheckEncode(TextEncodingBig5, U($4E00) + U($5341) + U($2550), #$A4#$40#$A4#$51#$F9#$F9,
    'Big5 encoder: the last pointer of six code points');
  CheckEncode(TextEncodingBig5, U($43F0), '&#17392;', 'Big5 encoder: no HKSCS pointers');
  CheckEncode(TextEncodingEucKr, U($AC00) + U($AC02), #$B0#$A1#$81#$41, 'EUC-KR encoder');
  CheckEncode(TextEncodingWindows1252, U($20AC) + U($E9) + U($3042), #$80#$E9'&#12354;', 'windows-1252 encoder');
  CheckEncode(TextEncodingXUserDefined, U($F780) + 'a', #$80'a', 'x-user-defined encoder');
  CheckEncode(TextEncodingUtf16Le, U($E9), U($E9), 'UTF-16LE encodes as UTF-8');
  Check(PercentEncodeAfterEncoding(TextEncodingEucKr, U($AC00) + ' x' + U($E01), EncodeSpecialQuery) =
    '%B0%A1%20x%26%233585%3B', 'percent-encode after encoding, EUC-KR');
  Check(PercentEncodeAfterEncoding(TextEncodingShiftJis, 'a b' + U($3042), EncodeForm, True) = 'a+b%82%A0',
    'percent-encode after encoding, form, Shift_JIS');
end;

procedure TestFormBodies;
var
  Entries: TFormEntryList;
  Body: TFormBody;
  Boundary: string;
begin
  Entries := nil;
  AddFormEntry(Entries, 'a b', U($3042) + #10'x');
  AddFormFileEntry(Entries, 'f"', '', '', '');
  Body := EncodeFormEntries(Entries, FormEnctypeUrlEncoded, TextEncodingShiftJis);
  Check(Body.Bytes = 'a+b=%82%A0%0D%0Ax&f%22=', 'urlencoded form body in Shift_JIS (' + Body.Bytes + ')');
  Body := EncodeFormEntries(Entries, FormEnctypeMultipart, TextEncodingShiftJis);
  Boundary := Copy(Body.ContentType, Pos('boundary=', Body.ContentType) + 9, MaxInt);
  Check(Body.Bytes = '--' + Boundary + #13#10'Content-Disposition: form-data; name="a b"'#13#10#13#10#$82#$A0#13#10'x'#13#10 +
    '--' + Boundary + #13#10'Content-Disposition: form-data; name="f%22"; filename=""'#13#10 +
    'Content-Type: application/octet-stream'#13#10#13#10#13#10'--' + Boundary + '--'#13#10,
    'multipart form body: names escaped, values encoded, an empty file');
  Body := EncodeFormEntries(Entries, FormEnctypeTextPlain, TextEncodingUtf8);
  Check((Body.Bytes = 'a b=' + U($3042) + #13#10'x'#13#10'f"='#13#10) and (Body.ContentType = 'text/plain'),
    'text/plain form body');
end;

{ Every pointer an encoder picks decodes back to its code point. }
procedure CheckRoundTrips(Encoding: TTextEncoding; Kind: TReverseIndexKind; IndexLength: LongWord);
var
  Pointer: Integer;
  CodePoint, Failures: LongWord;
  Text: string;
begin
  Failures := 0;
  for Pointer := 0 to IndexLength - 1 do
  begin
    case Kind of
      ReverseJis0208, ReverseJis0208ShiftJis: CodePoint := Jis0208CodePoint(Pointer);
      ReverseEucKr: CodePoint := EucKrCodePoint(Pointer);
      ReverseGb18030: CodePoint := Gb18030CodePoint(Pointer);
    else
      CodePoint := Big5CodePoint(Pointer);
    end;
    if (CodePoint = 0) or (IndexPointer(Kind, CodePoint) = NoPointer) then
      Continue;
    if (Encoding = TextEncodingGb18030) and (CodePoint = $E5E5) then
      Continue;
    Text := U(CodePoint);
    if DecodeBytes(EncodeText(Text, Encoding), Encoding) <> Text then
      Inc(Failures);
  end;
  Check(Failures = 0, EncodingName(Encoding) + ': every encoded code point decodes back (' +
    IntToStr(Failures) + ' failures)');
end;

procedure TestRoundTrips;
begin
  CheckRoundTrips(TextEncodingShiftJis, ReverseJis0208ShiftJis, IndexJis0208Length);
  CheckRoundTrips(TextEncodingEucJp, ReverseJis0208, IndexJis0208Length);
  CheckRoundTrips(TextEncodingIso2022Jp, ReverseJis0208, IndexJis0208Length);
  CheckRoundTrips(TextEncodingEucKr, ReverseEucKr, IndexEucKrLength);
  CheckRoundTrips(TextEncodingGb18030, ReverseGb18030, IndexGb18030Length);
  CheckRoundTrips(TextEncodingBig5, ReverseBig5, IndexBig5Length);
  Check(DecodeBytes(EncodeText(U($10FFFF) + U($E000), TextEncodingGb18030), TextEncodingGb18030) =
    U($10FFFF) + U($E000), 'gb18030: four-byte round trips');
end;

procedure RunLegacyEncodingTests;
begin
  TestChineseDecoders;
  TestJapaneseDecoders;
  TestKoreanDecoder;
  TestEncoders;
  TestFormBodies;
  TestRoundTrips;
end;

end.
