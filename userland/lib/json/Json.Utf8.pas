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
  UTF-8 as JSON needs it: sequences checked against the Unicode
  Standard's table of well-formed bytes (no overlong forms, no
  surrogates, nothing past U+10FFFF), and code points encoded.
}
unit Json.Utf8;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

const
  ReplacementCharacter = $FFFD;

  { DecodeUtf8Sequence's answers besides a length. }
  Utf8Malformed = 0;
  Utf8CutShort = -1;

{ The length (1 to 4) of the well-formed sequence at Text, of which
  Available bytes are there, and its code point; Utf8Malformed when the
  bytes are not UTF-8, Utf8CutShort when every byte there is a good
  beginning but the sequence needs more. }
function DecodeUtf8Sequence(Text: PByte; Available: SizeInt; out CodePoint: LongWord): Integer;
{ The UTF-8 bytes of CodePoint (a scalar value: not a surrogate). }
function EncodeUtf8(CodePoint: LongWord): string;
function IsValidUtf8(const Text: string): Boolean;

implementation

function DecodeUtf8Sequence(Text: PByte; Available: SizeInt; out CodePoint: LongWord): Integer;
var
  Lead: Byte;
  Needed, Index: Integer;
  Low, High: Byte;
begin
  CodePoint := 0;
  if Available <= 0 then
    Exit(Utf8CutShort);
  Lead := Text[0];
  if Lead < $80 then
  begin
    CodePoint := Lead;
    Exit(1);
  end;
  { The second byte's range depends on the first; the rest are 80..BF. }
  Low := $80;
  High := $BF;
  case Lead of
    $C2..$DF:
      begin
        Needed := 2;
        CodePoint := Lead and $1F;
      end;
    $E0..$EF:
      begin
        Needed := 3;
        CodePoint := Lead and $0F;
        if Lead = $E0 then
          Low := $A0
        else if Lead = $ED then
          High := $9F;
      end;
    $F0..$F4:
      begin
        Needed := 4;
        CodePoint := Lead and $07;
        if Lead = $F0 then
          Low := $90
        else if Lead = $F4 then
          High := $8F;
      end;
  else
    Exit(Utf8Malformed);
  end;
  for Index := 1 to Needed - 1 do
  begin
    if Index >= Available then
      Exit(Utf8CutShort);
    if Index = 1 then
    begin
      if (Text[1] < Low) or (Text[1] > High) then
        Exit(Utf8Malformed);
    end
    else if (Text[Index] and $C0) <> $80 then
      Exit(Utf8Malformed);
    CodePoint := (CodePoint shl 6) or (Text[Index] and $3F);
  end;
  Result := Needed;
end;

function EncodeUtf8(CodePoint: LongWord): string;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) +
      Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

function IsValidUtf8(const Text: string): Boolean;
var
  Position, Count: SizeInt;
  Step: Integer;
  CodePoint: LongWord;
  Bytes: PByte;
begin
  Bytes := PByte(PChar(Text));
  Count := Length(Text);
  Position := 0;
  while Position < Count do
  begin
    if Bytes[Position] < $80 then
    begin
      Inc(Position);
      Continue;
    end;
    Step := DecodeUtf8Sequence(@Bytes[Position], Count - Position, CodePoint);
    if Step <= 0 then
      Exit(False);
    Inc(Position, Step);
  end;
  Result := True;
end;

end.
