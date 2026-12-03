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
  What an edit box lets through of what is typed or pasted into it,
  and how it shows it: letters made upper or lower case
  (TCharacterCase, ApplyCharacterCase: ASCII, Latin-1, Latin
  Extended-A, Greek and Cyrillic, the scripts a case-folding table is
  needed for; others pass as they are), only the digits of a number
  kept (KeepDigits), text cut to a number of characters (KeepCharacters)
  and every character shown as one other (MaskText: a password's
  dots or stars). Text is UTF-8 and counted in characters (code
  points); malformed bytes pass through as they are.

  Built on nothing but the runtime, so it is checked on the host.
}
unit Controls.TextFilters;

{$mode objfpc}
{$H+}

interface

type
  TCharacterCase = (CaseAsTyped, CaseUpper, CaseLower);

function UpperCaseCodePoint(CodePoint: LongWord): LongWord;
function LowerCaseCodePoint(CodePoint: LongWord): LongWord;
function ApplyCharacterCase(const Text: string; CharacterCase: TCharacterCase): string;
{ Only the ASCII digits of Text. }
function KeepDigits(const Text: string): string;
{ The first Count characters of Text (all of it if Count < 0). }
function KeepCharacters(const Text: string; Count: LongInt): string;
{ Mask (a UTF-8 character) once for every character of Text. }
function MaskText(const Text, Mask: string): string;
{ A code point in UTF-8. }
function EncodeCodePoint(CodePoint: LongWord): string;

implementation

{ The code point at Text[Index] and the bytes it takes (one for a byte
  that starts no well-formed sequence, which stands for itself). }
function DecodeAt(const Text: string; Index: LongInt; out Length_: LongInt): LongWord;
var
  First: Byte;
  Needed: LongInt;
  Position: LongInt;
begin
  First := Ord(Text[Index]);
  Length_ := 1;
  Result := First;
  if First < $80 then
    Exit;
  if (First and $E0) = $C0 then
  begin
    Needed := 1;
    Result := First and $1F;
  end
  else if (First and $F0) = $E0 then
  begin
    Needed := 2;
    Result := First and $0F;
  end
  else if (First and $F8) = $F0 then
  begin
    Needed := 3;
    Result := First and $07;
  end
  else
    Exit(First);
  if Index + Needed > Length(Text) then
    Exit(First);
  for Position := Index + 1 to Index + Needed do
  begin
    if (Ord(Text[Position]) and $C0) <> $80 then
      Exit(First);
    Result := (Result shl 6) or (Ord(Text[Position]) and $3F);
  end;
  Length_ := Needed + 1;
end;

function EncodeCodePoint(CodePoint: LongWord): string;
begin
  if CodePoint < $80 then
    Result := Chr(CodePoint)
  else if CodePoint < $800 then
    Result := Chr($C0 or (CodePoint shr 6)) + Chr($80 or (CodePoint and $3F))
  else if CodePoint < $10000 then
    Result := Chr($E0 or (CodePoint shr 12)) + Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F))
  else
    Result := Chr($F0 or (CodePoint shr 18)) + Chr($80 or ((CodePoint shr 12) and $3F)) +
      Chr($80 or ((CodePoint shr 6) and $3F)) + Chr($80 or (CodePoint and $3F));
end;

function UpperCaseCodePoint(CodePoint: LongWord): LongWord;
begin
  Result := CodePoint;
  case CodePoint of
    Ord('a')..Ord('z'):
      Result := CodePoint - 32;
    $E0..$F6, $F8..$FE:
      Result := CodePoint - 32;
    $FF:
      Result := $178;
    { Latin Extended-A: pairs, the capital first. }
    $100..$137, $14A..$177:
      if Odd(CodePoint) then
        Result := CodePoint - 1;
    $139..$148, $179..$17E:
      if not Odd(CodePoint) then
        Result := CodePoint - 1;
    $3B1..$3C1, $3C3..$3CB:
      Result := CodePoint - 32;
    $3C2:
      Result := $3A3;
    $430..$44F:
      Result := CodePoint - 32;
    $450..$45F:
      Result := CodePoint - 80;
  end;
end;

function LowerCaseCodePoint(CodePoint: LongWord): LongWord;
begin
  Result := CodePoint;
  case CodePoint of
    Ord('A')..Ord('Z'):
      Result := CodePoint + 32;
    $C0..$D6, $D8..$DE:
      Result := CodePoint + 32;
    $178:
      Result := $FF;
    $100..$137, $14A..$177:
      if not Odd(CodePoint) then
        Result := CodePoint + 1;
    $139..$148, $179..$17E:
      if Odd(CodePoint) then
        Result := CodePoint + 1;
    $391..$3A1, $3A3..$3AB:
      Result := CodePoint + 32;
    $410..$42F:
      Result := CodePoint + 32;
    $400..$40F:
      Result := CodePoint + 80;
  end;
end;

function ApplyCharacterCase(const Text: string; CharacterCase: TCharacterCase): string;
var
  Index: LongInt;
  Taken: LongInt;
  CodePoint: LongWord;
begin
  if CharacterCase = CaseAsTyped then
    Exit(Text);
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := DecodeAt(Text, Index, Taken);
    if (Taken = 1) and (CodePoint >= $80) then
      { A stray byte stays as it was. }
      Result := Result + Text[Index]
    else if CharacterCase = CaseUpper then
      Result := Result + EncodeCodePoint(UpperCaseCodePoint(CodePoint))
    else
      Result := Result + EncodeCodePoint(LowerCaseCodePoint(CodePoint));
    Inc(Index, Taken);
  end;
end;

function KeepDigits(const Text: string): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 1 to Length(Text) do
    if Text[Index] in ['0'..'9'] then
      Result := Result + Text[Index];
end;

function KeepCharacters(const Text: string; Count: LongInt): string;
var
  Index: LongInt;
  Taken: LongInt;
  Kept: LongInt;
begin
  if Count < 0 then
    Exit(Text);
  Index := 1;
  Kept := 0;
  while (Index <= Length(Text)) and (Kept < Count) do
  begin
    DecodeAt(Text, Index, Taken);
    Inc(Index, Taken);
    Inc(Kept);
  end;
  Result := Copy(Text, 1, Index - 1);
end;

function MaskText(const Text, Mask: string): string;
var
  Index: LongInt;
  Taken: LongInt;
begin
  Result := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    DecodeAt(Text, Index, Taken);
    Result := Result + Mask;
    Inc(Index, Taken);
  end;
end;

end.
