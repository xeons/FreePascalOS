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
  The language-sensitive case mappings of Unicode's SpecialCasing.txt
  for toLocaleLowerCase and toLocaleUpperCase: Turkish and Azeri (dotted
  and dotless i) and Lithuanian (the dot kept above i and j under other
  accents). The rest is the full case mapping of Js.CaseMapping.
}
unit Js.Intl.CaseMapping;

{$mode objfpc}{$H+}

interface

{ Text in lower (Upper False) or upper case for a language (tr, az, lt
  or any other). }
function LocaleCaseText(const Text: UnicodeString; const Language: string; Upper: Boolean): UnicodeString;

implementation

uses
  Js.CaseMapping,
  Js.Normalization;

function CodePointAt(const Text: UnicodeString; Index: Integer; out Size: Integer): LongWord;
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

{ The code point before Index (0 at the start); Start is where it begins. }
function CodePointBefore(const Text: UnicodeString; Index: Integer; out Start: Integer): LongWord;
var
  Size: Integer;
begin
  Start := Index - 1;
  if Start < 1 then
    Exit(0);
  if (Start > 1) and (Ord(Text[Start]) >= $DC00) and (Ord(Text[Start]) <= $DFFF) and (Ord(Text[Start - 1]) >= $D800)
    and (Ord(Text[Start - 1]) <= $DBFF) then
    Dec(Start);
  Result := CodePointAt(Text, Start, Size);
end;

function IsSoftDotted(CodePoint: LongWord): Boolean;
begin
  case CodePoint of
    $0069, $006A, $012F, $0249, $0268, $029D, $02B2, $03F3, $0456, $0458, $1D62, $1D96, $1DA4, $1DA8, $1E2D, $1ECB,
    $2071, $2148, $2149, $2C7C, $1D422, $1D423, $1D456, $1D457, $1D48A, $1D48B, $1D4BE, $1D4BF, $1D4F2, $1D4F3,
    $1D526, $1D527, $1D55A, $1D55B, $1D58E, $1D58F, $1D5C2, $1D5C3, $1D5F6, $1D5F7, $1D62A, $1D62B, $1D65E, $1D65F,
    $1D692, $1D693, $1DF1A, $1E04C, $1E04D, $1E068:
      Result := True;
  else
    Result := False;
  end;
end;

{ After_Soft_Dotted (Wanted 0) or After_I (Wanted $49): the nearest code
  point before Index with combining class 0 or 230 is that one. }
function AfterBase(const Text: UnicodeString; Index: Integer; SoftDotted: Boolean): Boolean;
var
  Position, Start: Integer;
  CodePoint: LongWord;
  CombiningClass_: Byte;
begin
  Position := Index;
  while Position > 1 do
  begin
    CodePoint := CodePointBefore(Text, Position, Start);
    CombiningClass_ := CombiningClass(CodePoint);
    if CombiningClass_ = 230 then
      Exit(False);
    if CombiningClass_ = 0 then
    begin
      if SoftDotted then
        Exit(IsSoftDotted(CodePoint));
      Exit(CodePoint = $49);
    end;
    Position := Start;
  end;
  Result := False;
end;

{ More_Above (Wanted 230) or Before_Dot (the next class 0 or 230 code
  point is U+0307): looks after the code point at Index. }
function MoreAbove(const Text: UnicodeString; Index: Integer): Boolean;
var
  Position, Size: Integer;
  CodePoint: LongWord;
  CombiningClass_: Byte;
begin
  CodePointAt(Text, Index, Size);
  Position := Index + Size;
  while Position <= Length(Text) do
  begin
    CodePoint := CodePointAt(Text, Position, Size);
    CombiningClass_ := CombiningClass(CodePoint);
    if CombiningClass_ = 230 then
      Exit(True);
    if CombiningClass_ = 0 then
      Exit(False);
    Inc(Position, Size);
  end;
  Result := False;
end;

function BeforeDot(const Text: UnicodeString; Index: Integer): Boolean;
var
  Position, Size: Integer;
  CodePoint: LongWord;
  CombiningClass_: Byte;
begin
  CodePointAt(Text, Index, Size);
  Position := Index + Size;
  while Position <= Length(Text) do
  begin
    CodePoint := CodePointAt(Text, Position, Size);
    if CodePoint = $0307 then
      Exit(True);
    CombiningClass_ := CombiningClass(CodePoint);
    if (CombiningClass_ = 0) or (CombiningClass_ = 230) then
      Exit(False);
    Inc(Position, Size);
  end;
  Result := False;
end;

function LocaleCaseText(const Text: UnicodeString; const Language: string; Upper: Boolean): UnicodeString;
var
  Index, Size: Integer;
  CodePoint: LongWord;
  Pending, Special: UnicodeString;
  Handled: Boolean;

  procedure Flush;
  begin
    if Pending = '' then
      Exit;
    if Upper then
      Result := Result + JsUpperCase(Pending)
    else
      Result := Result + JsLowerCase(Pending);
    Pending := '';
  end;

begin
  if (Language <> 'tr') and (Language <> 'az') and (Language <> 'lt') then
  begin
    if Upper then
      Exit(JsUpperCase(Text));
    Exit(JsLowerCase(Text));
  end;
  Result := '';
  Pending := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    CodePoint := CodePointAt(Text, Index, Size);
    Handled := True;
    Special := '';
    if Language = 'lt' then
    begin
      if Upper then
      begin
        if (CodePoint = $0307) and AfterBase(Text, Index, True) then
          Special := ''
        else
          Handled := False;
      end
      else
        case CodePoint of
          $0049:
            if MoreAbove(Text, Index) then Special := 'i'#$0307 else Handled := False;
          $004A:
            if MoreAbove(Text, Index) then Special := 'j'#$0307 else Handled := False;
          $012E:
            if MoreAbove(Text, Index) then Special := #$012F#$0307 else Handled := False;
          $00CC: Special := 'i'#$0307#$0300;
          $00CD: Special := 'i'#$0307#$0301;
          $0128: Special := 'i'#$0307#$0303;
        else
          Handled := False;
        end;
    end
    else if Upper then
    begin
      if CodePoint = $0069 then
        Special := #$0130
      else
        Handled := False;
    end
    else
      case CodePoint of
        $0130: Special := 'i';
        $0307:
          if AfterBase(Text, Index, False) then Special := '' else Handled := False;
        $0049:
          if BeforeDot(Text, Index) then Special := 'i' else Special := #$0131;
      else
        Handled := False;
      end;
    if Handled then
    begin
      Flush;
      Result := Result + Special;
    end
    else
      Pending := Pending + Copy(Text, Index, Size);
    Inc(Index, Size);
  end;
  Flush;
end;

end.
