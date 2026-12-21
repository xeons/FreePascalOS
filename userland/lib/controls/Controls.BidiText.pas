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
  Right-to-left text in the order it is drawn: a line of Hebrew or
  Arabic (or of English in a right-to-left paragraph) turned from the
  order it is stored in (logical) into the order its characters go from
  left to right on the screen (visual), as the Unicode bidirectional
  algorithm does for a single paragraph without explicit embeddings.

  Characters are strong right-to-left (Hebrew, Arabic, Syriac, Thaana,
  NKo, Samaritan, Mandaic and their presentation forms), strong
  left-to-right (letters of other scripts), digits (European and
  Arabic-Indic: weak, a run of them keeps its order), or neutral
  (spaces, punctuation, symbols). Runs at level 0 (left to right) and 1
  (right to left) are found as rules W1-W7 and N1-N2 make them in this
  simplified form: digits after right-to-left text are level 2 inside
  it (kept in order), neutrals between two runs of one direction take
  it, other neutrals the paragraph's (BaseRightToLeft); then rule L2
  reverses each run of level 1 or more, from the highest level down.
  Mirrored glyphs (brackets) are swapped in right-to-left runs (L4).

  Built on nothing but the runtime, so it is checked on the host.
}
unit Controls.BidiText;

{$mode objfpc}
{$H+}

interface

type
  TBidiClass = (BidiLeftToRight, BidiRightToLeft, BidiDigit, BidiNeutral);

function BidiClassOf(CodePoint: LongWord): TBidiClass;
{ Whether Text has any right-to-left character (else it is drawn as it
  is, unless the paragraph is right to left). }
function HasRightToLeft(const Text: string): Boolean;
{ Text (UTF-8, one line) in visual order, in a paragraph whose base
  direction is right to left if BaseRightToLeft. }
function VisualOrder(const Text: string; BaseRightToLeft: Boolean): string;

implementation

type
  TCodePoints = array of LongWord;

function BidiClassOf(CodePoint: LongWord): TBidiClass;
begin
  case CodePoint of
    Ord('0')..Ord('9'), $0660..$0669, $06F0..$06F9:
      Result := BidiDigit;
    $0590..$05FF, $0600..$065F, $066A..$06EF, $06FA..$08FF, $FB1D..$FDFF, $FE70..$FEFF:
      Result := BidiRightToLeft;
    Ord('A')..Ord('Z'), Ord('a')..Ord('z'), $00C0..$02AF, $0370..$058F, $0900..$1FFF, $2C00..$2DFF, $3040..$D7FF,
    $F900..$FAFF:
      Result := BidiLeftToRight;
  else
    Result := BidiNeutral;
  end;
end;

function Decode(const Text: string): TCodePoints;
var
  Index: LongInt;
  First: Byte;
  Needed: LongInt;
  CodePoint: LongWord;
  Step: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Text));
  Index := 1;
  Step := 0;
  while Index <= Length(Text) do
  begin
    First := Ord(Text[Index]);
    Needed := 0;
    CodePoint := First;
    if (First and $E0) = $C0 then
    begin
      Needed := 1;
      CodePoint := First and $1F;
    end
    else if (First and $F0) = $E0 then
    begin
      Needed := 2;
      CodePoint := First and $0F;
    end
    else if (First and $F8) = $F0 then
    begin
      Needed := 3;
      CodePoint := First and $07;
    end;
    if Index + Needed > Length(Text) then
      Needed := 0;
    while Needed > 0 do
    begin
      Inc(Index);
      CodePoint := (CodePoint shl 6) or (Ord(Text[Index]) and $3F);
      Dec(Needed);
    end;
    Result[Step] := CodePoint;
    Inc(Step);
    Inc(Index);
  end;
  SetLength(Result, Step);
end;

function Encode(CodePoint: LongWord): string;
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

function HasRightToLeft(const Text: string): Boolean;
var
  Points: TCodePoints;
  Index: LongInt;
begin
  Points := Decode(Text);
  for Index := 0 to High(Points) do
    if BidiClassOf(Points[Index]) = BidiRightToLeft then
      Exit(True);
  Result := False;
end;

function Mirrored(CodePoint: LongWord): LongWord;
begin
  case CodePoint of
    Ord('('): Result := Ord(')');
    Ord(')'): Result := Ord('(');
    Ord('['): Result := Ord(']');
    Ord(']'): Result := Ord('[');
    Ord('{'): Result := Ord('}');
    Ord('}'): Result := Ord('{');
    Ord('<'): Result := Ord('>');
    Ord('>'): Result := Ord('<');
  else
    Result := CodePoint;
  end;
end;

function VisualOrder(const Text: string; BaseRightToLeft: Boolean): string;
var
  Points: TCodePoints;
  Levels: array of Byte;
  Classes: array of TBidiClass;
  Count: LongInt;
  Index: LongInt;
  Last: TBidiClass;
  Base: Byte;
  Before: TBidiClass;
  After: TBidiClass;
  BeforeFound, AfterFound: Boolean;
  Probe: LongInt;
  Level: Byte;
  First: LongInt;
  Swap: LongWord;
  SwapLevel: Byte;
  Low: LongInt;
  High_: LongInt;
begin
  Points := Decode(Text);
  Count := Length(Points);
  if (Count = 0) or (not BaseRightToLeft and not HasRightToLeft(Text)) then
    Exit(Text);
  SetLength(Classes, Count);
  SetLength(Levels, Count);
  Base := Ord(BaseRightToLeft);
  for Index := 0 to Count - 1 do
    Classes[Index] := BidiClassOf(Points[Index]);
  { Digits take the direction of the strong text before them for the
    neutrals' sake (W2, W7 in short), but keep their own order. }
  for Index := 0 to Count - 1 do
  begin
    case Classes[Index] of
      BidiLeftToRight: Levels[Index] := 0;
      BidiRightToLeft: Levels[Index] := 1;
      BidiDigit:
        begin
          Last := BidiLeftToRight;
          if Base = 1 then
            Last := BidiRightToLeft;
          for Probe := Index - 1 downto 0 do
            if Classes[Probe] in [BidiLeftToRight, BidiRightToLeft] then
            begin
              Last := Classes[Probe];
              Break;
            end;
          if Last = BidiRightToLeft then
            Levels[Index] := 2
          else
            Levels[Index] := 0;
        end;
    else
      Levels[Index] := 255;
    end;
  end;
  { Neutrals between runs of one direction take it (N1), the others
    the paragraph's (N2). Digits count as right to left here (N1). }
  for Index := 0 to Count - 1 do
  begin
    if Levels[Index] <> 255 then
      Continue;
    Before := BidiNeutral;
    BeforeFound := False;
    for Probe := Index - 1 downto 0 do
      if Levels[Probe] <> 255 then
      begin
        if Levels[Probe] = 0 then
          Before := BidiLeftToRight
        else
          Before := BidiRightToLeft;
        BeforeFound := True;
        Break;
      end;
    if not BeforeFound then
      if Base = 1 then
        Before := BidiRightToLeft
      else
        Before := BidiLeftToRight;
    After := BidiNeutral;
    AfterFound := False;
    for Probe := Index + 1 to Count - 1 do
      if (Levels[Probe] <> 255) or (Classes[Probe] <> BidiNeutral) then
      begin
        if Levels[Probe] = 0 then
          After := BidiLeftToRight
        else if Levels[Probe] <> 255 then
          After := BidiRightToLeft;
        AfterFound := Levels[Probe] <> 255;
        Break;
      end;
    if not AfterFound then
      if Base = 1 then
        After := BidiRightToLeft
      else
        After := BidiLeftToRight;
    if Before = After then
      Levels[Index] := Ord(Before = BidiRightToLeft)
    else
      Levels[Index] := Base;
  end;
  { In a right-to-left paragraph left-to-right text is one level above
    it (I2). }
  if Base = 1 then
    for Index := 0 to Count - 1 do
      if Levels[Index] = 0 then
        Levels[Index] := 2;
  { Mirrored glyphs in right-to-left runs (L4). }
  for Index := 0 to Count - 1 do
    if Odd(Levels[Index]) then
      Points[Index] := Mirrored(Points[Index]);
  { L2: from the highest level down to 1, every run at that level or
    above is reversed. }
  Level := 0;
  for Index := 0 to Count - 1 do
    if Levels[Index] > Level then
      Level := Levels[Index];
  while Level >= 1 do
  begin
    Index := 0;
    while Index < Count do
    begin
      if Levels[Index] < Level then
      begin
        Inc(Index);
        Continue;
      end;
      First := Index;
      while (Index < Count) and (Levels[Index] >= Level) do
        Inc(Index);
      Low := First;
      High_ := Index - 1;
      while Low < High_ do
      begin
        Swap := Points[Low];
        Points[Low] := Points[High_];
        Points[High_] := Swap;
        SwapLevel := Levels[Low];
        Levels[Low] := Levels[High_];
        Levels[High_] := SwapLevel;
        Inc(Low);
        Dec(High_);
      end;
    end;
    Dec(Level);
  end;
  Result := '';
  for Index := 0 to Count - 1 do
    Result := Result + Encode(Points[Index]);
end;

end.
