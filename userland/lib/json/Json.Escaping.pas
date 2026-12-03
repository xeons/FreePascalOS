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
  Strings written as JSON: quoted, with the quote, the backslash and the
  control characters escaped (the short escapes where JSON has them,
  \u00XX for the rest, as libjavascript's JSON.stringify writes them),
  and, as the options ask, everything past ASCII or the characters that
  matter inside HTML. The text must be UTF-8: the writer never puts out
  JSON that is not.
}
unit Json.Escaping;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  Json.Options,
  Json.TextBuffers;

{ Text quoted and escaped onto Output; EJsonWriteError when Text is not
  UTF-8. }
procedure AppendJsonString(var Output: TJsonTextBuffer; const Text: string; const Options: TJsonWriterOptions);
function QuoteJsonString(const Text: string; const Options: TJsonWriterOptions): string; overload;
function QuoteJsonString(const Text: string): string; overload;

implementation

uses
  SysUtils,
  Json.Errors,
  Json.Utf8;

const
  HexDigits: array[0..15] of Char = '0123456789abcdef';

procedure AppendUnicodeEscape(var Output: TJsonTextBuffer; Code: LongWord);
begin
  Output.AppendChar('\');
  Output.AppendChar('u');
  Output.AppendChar(HexDigits[(Code shr 12) and 15]);
  Output.AppendChar(HexDigits[(Code shr 8) and 15]);
  Output.AppendChar(HexDigits[(Code shr 4) and 15]);
  Output.AppendChar(HexDigits[Code and 15]);
end;

{ An ASCII byte that needs an escape, escaped. }
procedure AppendEscapedAscii(var Output: TJsonTextBuffer; Code: Byte);
begin
  case Code of
    Ord('"'): Output.Append('\"');
    Ord('\'): Output.Append('\\');
    Ord('/'): Output.Append('\/');
    8: Output.Append('\b');
    12: Output.Append('\f');
    10: Output.Append('\n');
    13: Output.Append('\r');
    9: Output.Append('\t');
  else
    AppendUnicodeEscape(Output, Code);
  end;
end;

procedure AppendJsonString(var Output: TJsonTextBuffer; const Text: string; const Options: TJsonWriterOptions);
var
  Bytes: PByte;
  Count, Position, PlainStart: SizeInt;
  Code: Byte;
  Step: Integer;
  CodePoint: LongWord;
  Escape: Boolean;
  HtmlSafe: Boolean;
begin
  Bytes := PByte(PChar(Text));
  Count := Length(Text);
  HtmlSafe := Options.EscapeForHtml;
  Output.AppendChar('"');
  Position := 0;
  PlainStart := 0;
  while Position < Count do
  begin
    Code := Bytes[Position];
    if Code < $80 then
    begin
      Escape := (Code < $20) or (Code = Ord('"')) or (Code = Ord('\')) or
        (HtmlSafe and (Code in [Ord('/'), Ord('<'), Ord('>'), Ord('&'), Ord('''')]));
      if Escape then
      begin
        Output.AppendBytes(@Bytes[PlainStart], Position - PlainStart);
        if HtmlSafe and (Code in [Ord('<'), Ord('>'), Ord('&'), Ord('''')]) then
          AppendUnicodeEscape(Output, Code)
        else
          AppendEscapedAscii(Output, Code);
        PlainStart := Position + 1;
      end;
      Inc(Position);
      Continue;
    end;
    Step := DecodeUtf8Sequence(@Bytes[Position], Count - Position, CodePoint);
    if Step <= 0 then
      raise EJsonWriteError.CreateFmt('a string is not UTF-8 (byte %d)', [Position]);
    if Options.EscapeNonAscii or (HtmlSafe and ((CodePoint = $2028) or (CodePoint = $2029))) then
    begin
      Output.AppendBytes(@Bytes[PlainStart], Position - PlainStart);
      if CodePoint >= $10000 then
      begin
        Dec(CodePoint, $10000);
        AppendUnicodeEscape(Output, $D800 + (CodePoint shr 10));
        AppendUnicodeEscape(Output, $DC00 + (CodePoint and $3FF));
      end
      else
        AppendUnicodeEscape(Output, CodePoint);
      PlainStart := Position + Step;
    end;
    Inc(Position, Step);
  end;
  Output.AppendBytes(@Bytes[PlainStart], Count - PlainStart);
  Output.AppendChar('"');
end;

function QuoteJsonString(const Text: string; const Options: TJsonWriterOptions): string;
var
  Output: TJsonTextBuffer;
begin
  Output.Clear;
  AppendJsonString(Output, Text, Options);
  Result := Output.Text;
end;

function QuoteJsonString(const Text: string): string;
begin
  Result := QuoteJsonString(Text, DefaultJsonWriterOptions);
end;

end.
