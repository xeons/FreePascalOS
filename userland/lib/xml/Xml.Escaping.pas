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
  Escaping text for markup: character data (&, <, > and carriage
  returns as references, so that a parser gives back the same text)
  and attribute values (also the quote, tab and line breaks, which a
  parser would otherwise normalize to spaces). The checks the writer
  makes before it writes: that every character is one XML allows.
}
unit Xml.Escaping;

{$mode objfpc}
{$H+}

interface

function EscapeXmlText(const Text: string): string;
function EscapeXmlAttribute(const Value: string; Quote: Char = '"'): string;
{ True when Text is well-formed UTF-8 and every character an XML Char;
  Bad is the first that is not ($FFFFFFFF for bytes that are not
  UTF-8). }
function HasOnlyXmlCharacters(const Text: string; out Bad: LongWord): Boolean;

implementation

uses
  Xml.Characters;

function EscapeXmlText(const Text: string): string;
var
  Buffer: TXmlTextBuffer;
  Index, Start: Integer;
begin
  Start := 1;
  Buffer.Clear;
  for Index := 1 to Length(Text) do
    if Text[Index] in ['&', '<', '>', #13] then
    begin
      if Index > Start then
        Buffer.Append(@Text[Start], Index - Start);
      case Text[Index] of
        '&': Buffer.Append('&amp;');
        '<': Buffer.Append('&lt;');
        '>': Buffer.Append('&gt;');
        #13: Buffer.Append('&#13;');
      end;
      Start := Index + 1;
    end;
  if Start = 1 then
    Exit(Text);
  if Start <= Length(Text) then
    Buffer.Append(@Text[Start], Length(Text) - Start + 1);
  Result := Buffer.ToString;
end;

function EscapeXmlAttribute(const Value: string; Quote: Char): string;
var
  Buffer: TXmlTextBuffer;
  Index, Start: Integer;
begin
  Start := 1;
  Buffer.Clear;
  for Index := 1 to Length(Value) do
    if (Value[Index] in ['&', '<', #9, #10, #13]) or (Value[Index] = Quote) then
    begin
      if Index > Start then
        Buffer.Append(@Value[Start], Index - Start);
      case Value[Index] of
        '&': Buffer.Append('&amp;');
        '<': Buffer.Append('&lt;');
        '"': Buffer.Append('&quot;');
        '''': Buffer.Append('&apos;');
        #9: Buffer.Append('&#9;');
        #10: Buffer.Append('&#10;');
        #13: Buffer.Append('&#13;');
      end;
      Start := Index + 1;
    end;
  if Start = 1 then
    Exit(Value);
  if Start <= Length(Value) then
    Buffer.Append(@Value[Start], Length(Value) - Start + 1);
  Result := Buffer.ToString;
end;

function HasOnlyXmlCharacters(const Text: string; out Bad: LongWord): Boolean;
var
  Index, Count, Step: Integer;
  CodePoint, Minimum: LongWord;
begin
  Bad := 0;
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := Ord(Text[Index]);
    if CodePoint < $80 then
      Inc(Index)
    else
    begin
      case CodePoint of
        $C2..$DF: begin Count := 2; CodePoint := CodePoint and $1F; Minimum := $80; end;
        $E0..$EF: begin Count := 3; CodePoint := CodePoint and $0F; Minimum := $800; end;
        $F0..$F4: begin Count := 4; CodePoint := CodePoint and $07; Minimum := $10000; end;
      else
        Bad := $FFFFFFFF;
        Exit(False);
      end;
      if Index + Count - 1 > Length(Text) then
      begin
        Bad := $FFFFFFFF;
        Exit(False);
      end;
      for Step := 1 to Count - 1 do
      begin
        if (Ord(Text[Index + Step]) and $C0) <> $80 then
        begin
          Bad := $FFFFFFFF;
          Exit(False);
        end;
        CodePoint := (CodePoint shl 6) or (Ord(Text[Index + Step]) and $3F);
      end;
      if CodePoint < Minimum then
      begin
        Bad := $FFFFFFFF;
        Exit(False);
      end;
      Inc(Index, Count);
    end;
    if not IsXmlCharacter(CodePoint) then
    begin
      Bad := CodePoint;
      Exit(False);
    end;
  end;
  Result := True;
end;

end.
