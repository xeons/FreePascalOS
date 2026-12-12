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
  Unicode case mapping of JavaScript strings (UTF-16 that may hold lone
  surrogates): the run-time library's mapping refuses a lone surrogate
  (an exception), while String.prototype.toLowerCase and the rest leave
  it as it is. Text is mapped a run of well-formed characters at a time.
}
unit Js.CaseMapping;

{$mode objfpc}
{$H+}

interface

function JsLowerCase(const Text: UnicodeString): UnicodeString;
function JsUpperCase(const Text: UnicodeString): UnicodeString;
{ Whether the code unit is a surrogate (half of a pair, or alone). }
function IsSurrogateUnit(Code: LongWord): Boolean; inline;

implementation

uses
  Character;

function IsSurrogateUnit(Code: LongWord): Boolean;
begin
  Result := (Code >= $D800) and (Code <= $DFFF);
end;

function MapRuns(const Text: UnicodeString; Upper: Boolean): UnicodeString;
var
  Index, RunStart, Length_: Integer;
  Code, Next: Word;

  procedure FlushRun(Finish: Integer);
  var
    Run: UnicodeString;
  begin
    if Finish <= RunStart then
      Exit;
    Run := Copy(Text, RunStart, Finish - RunStart);
    if Upper then
      Result := Result + TCharacter.ToUpper(Run)
    else
      Result := Result + TCharacter.ToLower(Run);
  end;

begin
  Result := '';
  Length_ := System.Length(Text);
  RunStart := 1;
  Index := 1;
  while Index <= Length_ do
  begin
    Code := Ord(Text[Index]);
    if (Code >= $D800) and (Code <= $DBFF) and (Index < Length_) then
    begin
      Next := Ord(Text[Index + 1]);
      if (Next >= $DC00) and (Next <= $DFFF) then
      begin
        Inc(Index, 2);
        Continue;
      end;
    end;
    if IsSurrogateUnit(Code) then
    begin
      { A lone surrogate stays as it is. }
      FlushRun(Index);
      Result := Result + Text[Index];
      RunStart := Index + 1;
    end;
    Inc(Index);
  end;
  FlushRun(Length_ + 1);
end;

function CodePointAt(const Text: UnicodeString; Index: Integer; out Size: Integer): UCS4Char;
begin
  Result := Ord(Text[Index]);
  Size := 1;
  if (Result >= $D800) and (Result <= $DBFF) and (Index < Length(Text)) and (Ord(Text[Index + 1]) >= $DC00) and
    (Ord(Text[Index + 1]) <= $DFFF) then
  begin
    Result := $10000 + ((Result - $D800) shl 10) + (Ord(Text[Index + 1]) - $DC00);
    Size := 2;
  end;
end;

function CategoryOf(CodePoint: UCS4Char): TUnicodeCategory;
begin
  if IsSurrogateUnit(CodePoint) then
    Exit(TUnicodeCategory.ucSurrogate);
  Result := TCharacter.GetUnicodeCategory(TCharacter.ConvertFromUtf32(CodePoint), 1);
end;

{ Unicode's Case_Ignorable: marks, format characters, modifiers and the
  word-internal punctuation (Word_Break MidLetter, MidNumLet and
  Single_Quote). }
function IsCaseIgnorable(CodePoint: UCS4Char): Boolean;
begin
  case CodePoint of
    $0027, $002E, $003A, $00B7, $0387, $055F, $05F4, $2018, $2019, $2024, $2027, $FE13, $FE52, $FE55, $FF07, $FF0E,
    $FF1A:
      Exit(True);
  end;
  Result := CategoryOf(CodePoint) in [TUnicodeCategory.ucNonSpacingMark, TUnicodeCategory.ucEnclosingMark,
    TUnicodeCategory.ucFormat, TUnicodeCategory.ucModifierLetter, TUnicodeCategory.ucModifierSymbol];
end;

{ Unicode's Cased (approximately: the letters with case). }
function IsCased(CodePoint: UCS4Char): Boolean;
begin
  Result := CategoryOf(CodePoint) in [TUnicodeCategory.ucUppercaseLetter, TUnicodeCategory.ucLowercaseLetter,
    TUnicodeCategory.ucTitlecaseLetter];
end;

{ The Final_Sigma condition of the capital sigma at Index. }
function IsFinalSigma(const Text: UnicodeString; Index: Integer): Boolean;
var
  Position, Size: Integer;
  CodePoint: UCS4Char;
  Before: Boolean;
begin
  Before := False;
  Position := Index - 1;
  while Position >= 1 do
  begin
    if (Position > 1) and (Ord(Text[Position]) >= $DC00) and (Ord(Text[Position]) <= $DFFF) and
      (Ord(Text[Position - 1]) >= $D800) and (Ord(Text[Position - 1]) <= $DBFF) then
      Dec(Position);
    CodePoint := CodePointAt(Text, Position, Size);
    if not IsCaseIgnorable(CodePoint) then
    begin
      Before := IsCased(CodePoint);
      Break;
    end;
    Dec(Position);
  end;
  if not Before then
    Exit(False);
  Position := Index + 1;
  while Position <= Length(Text) do
  begin
    CodePoint := CodePointAt(Text, Position, Size);
    if not IsCaseIgnorable(CodePoint) then
      Exit(not IsCased(CodePoint));
    Inc(Position, Size);
  end;
  Result := True;
end;

{ The full lower case mapping: the run-time library's, with the special
  casings it leaves out (U+0130 to i and a dot; the final sigma). }
function JsLowerCase(const Text: UnicodeString): UnicodeString;
var
  Index, RunStart: Integer;
begin
  Result := '';
  RunStart := 1;
  for Index := 1 to Length(Text) do
    if (Text[Index] = #$0130) or (Text[Index] = #$03A3) then
    begin
      Result := Result + MapRuns(Copy(Text, RunStart, Index - RunStart), False);
      if Text[Index] = #$0130 then
        Result := Result + 'i'#$0307
      else if IsFinalSigma(Text, Index) then
        Result := Result + #$03C2
      else
        Result := Result + #$03C3;
      RunStart := Index + 1;
    end;
  Result := Result + MapRuns(Copy(Text, RunStart, MaxInt), False);
end;

function JsUpperCase(const Text: UnicodeString): UnicodeString;
begin
  Result := MapRuns(Text, True);
end;

end.
