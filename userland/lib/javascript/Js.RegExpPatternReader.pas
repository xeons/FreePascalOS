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
  Regular expressions: reading a pattern's text. The position, the
  flags in force (the i, m and s modifiers change them inside a group),
  character escapes and group names. The class parser
  (Js.RegExpClassParser) and the compiler (Js.RegExpCompiler) build on
  it.
}
unit Js.RegExpPatternReader;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

const
  NoCharacter = $FFFFFFFF;

type
  ERegExpSyntax = class(Exception);

  TRxPatternReader = class
  protected
    FPattern: UnicodeString;
    FPosition: Integer;
    { u or v. }
    FUnicode: Boolean;
    { v: classes are set expressions. }
    FUnicodeSets: Boolean;
    { The flags in force where the reader is (modifiers change them). }
    FIgnoreCase: Boolean;
    FMultiline: Boolean;
    FDotAll: Boolean;
    procedure Fail(const Message: string);
    function AtEnd: Boolean; inline;
    { The code unit Offset ahead (NoCharacter past the end). }
    function Peek(Offset: Integer = 0): LongWord;
    function NextCodePoint: LongWord;
    function Accept(Character: WideChar): Boolean;
    function ParseDecimal(out Value: Integer): Boolean;
    function HexDigitAt(Position: Integer): Integer;
    { After \u: the escape's code point (u flag: \u with braces and a pair of
      escaped surrogates are one). False, with nothing read, when the
      text is not an escape. }
    function ParseUnicodeEscape(UnicodeMode: Boolean; out Code: LongWord): Boolean;
    { After the backslash: the code a character escape stands for. }
    procedure ParseEscapeCode(InClass: Boolean; out Code: LongWord);
    { After <: a group name up to and past >, its escapes decoded. }
    function ParseGroupName: UnicodeString;
  public
    constructor Create(const Pattern: UnicodeString; Unicode, UnicodeSets: Boolean);
  end;

{ Appends a code point to Text (as a surrogate pair above the BMP). }
procedure AppendCodePoint(var Text: UnicodeString; Code: LongWord);
function IsSurrogateCode(Code: LongWord): Boolean; inline;

implementation

uses
  Js.UnicodeRanges,
  Js.UnicodeProperties;

const
  MaximumDecimal = 1000000000;

function IsSurrogateCode(Code: LongWord): Boolean;
begin
  Result := (Code >= $D800) and (Code <= $DFFF);
end;

procedure AppendCodePoint(var Text: UnicodeString; Code: LongWord);
begin
  if Code > $FFFF then
    Text := Text + WideChar($D800 + ((Code - $10000) shr 10)) + WideChar($DC00 + ((Code - $10000) and $3FF))
  else
    Text := Text + WideChar(Code);
end;

{ Group names are identifiers: ID_Start (or $ _) then ID_Continue (or
  $, ZWNJ, ZWJ). }
function IsGroupNameCharacter(Code: LongWord; First: Boolean): Boolean;
var
  Ranges: TUnicodeRanges;
begin
  if (Code = Ord('$')) or (Code = Ord('_')) or ((Code >= Ord('a')) and (Code <= Ord('z'))) or
    ((Code >= Ord('A')) and (Code <= Ord('Z'))) then
    Exit(True);
  if (Code >= Ord('0')) and (Code <= Ord('9')) then
    Exit(not First);
  if Code < 128 then
    Exit(False);
  if not First and ((Code = $200C) or (Code = $200D)) then
    Exit(True);
  if First then
    BinaryPropertyRanges('ID_Start', Ranges)
  else
    BinaryPropertyRanges('ID_Continue', Ranges);
  Result := RangesContain(Ranges, Code);
end;

constructor TRxPatternReader.Create(const Pattern: UnicodeString; Unicode, UnicodeSets: Boolean);
begin
  inherited Create;
  FPattern := Pattern;
  FPosition := 1;
  FUnicode := Unicode or UnicodeSets;
  FUnicodeSets := UnicodeSets;
end;

procedure TRxPatternReader.Fail(const Message: string);
begin
  raise ERegExpSyntax.Create('Invalid regular expression: /' + string(FPattern) + '/: ' + Message);
end;

function TRxPatternReader.AtEnd: Boolean;
begin
  Result := FPosition > Length(FPattern);
end;

function TRxPatternReader.Peek(Offset: Integer): LongWord;
begin
  if FPosition + Offset <= Length(FPattern) then
    Result := Ord(FPattern[FPosition + Offset])
  else
    Result := NoCharacter;
end;

function TRxPatternReader.NextCodePoint: LongWord;
var
  Second: LongWord;
begin
  Result := Ord(FPattern[FPosition]);
  Inc(FPosition);
  if FUnicode and (Result >= $D800) and (Result <= $DBFF) and not AtEnd then
  begin
    Second := Ord(FPattern[FPosition]);
    if (Second >= $DC00) and (Second <= $DFFF) then
    begin
      Result := $10000 + ((Result - $D800) shl 10) + (Second - $DC00);
      Inc(FPosition);
    end;
  end;
end;

function TRxPatternReader.Accept(Character: WideChar): Boolean;
begin
  Result := (not AtEnd) and (FPattern[FPosition] = Character);
  if Result then
    Inc(FPosition);
end;

function TRxPatternReader.ParseDecimal(out Value: Integer): Boolean;
var
  Start: Integer;
  Wide: Int64;
begin
  Start := FPosition;
  Wide := 0;
  while (not AtEnd) and (FPattern[FPosition] >= '0') and (FPattern[FPosition] <= '9') do
  begin
    Wide := Wide * 10 + Ord(FPattern[FPosition]) - Ord('0');
    if Wide > MaximumDecimal then
      Wide := MaximumDecimal;
    Inc(FPosition);
  end;
  Value := Wide;
  Result := FPosition > Start;
end;

function TRxPatternReader.HexDigitAt(Position: Integer): Integer;
begin
  if Position > Length(FPattern) then
    Exit(-1);
  case FPattern[Position] of
    '0'..'9': Result := Ord(FPattern[Position]) - Ord('0');
    'a'..'f': Result := Ord(FPattern[Position]) - Ord('a') + 10;
    'A'..'F': Result := Ord(FPattern[Position]) - Ord('A') + 10;
  else
    Result := -1;
  end;
end;

function TRxPatternReader.ParseUnicodeEscape(UnicodeMode: Boolean; out Code: LongWord): Boolean;
var
  Value, Trail: LongWord;
  Count, Index: Integer;
  FourDigits: Boolean;
begin
  Code := 0;
  if UnicodeMode and (Peek = Ord('{')) then
  begin
    Index := FPosition + 1;
    Value := 0;
    Count := 0;
    while HexDigitAt(Index) >= 0 do
    begin
      Value := Value * 16 + LongWord(HexDigitAt(Index));
      if Value > HighestCodePoint then
        Fail('Invalid Unicode escape');
      Inc(Index);
      Inc(Count);
    end;
    if (Count = 0) or (Index > Length(FPattern)) or (FPattern[Index] <> '}') then
      Exit(False);
    FPosition := Index + 1;
    Code := Value;
    Exit(True);
  end;
  for Index := 0 to 3 do
    if HexDigitAt(FPosition + Index) < 0 then
      Exit(False);
  Value := 0;
  for Index := 0 to 3 do
    Value := Value * 16 + LongWord(HexDigitAt(FPosition + Index));
  Inc(FPosition, 4);
  Code := Value;
  { An escaped lead surrogate and an escaped trail surrogate are one
    code point. }
  if UnicodeMode and (Value >= $D800) and (Value <= $DBFF) and (Peek = Ord('\')) and (Peek(1) = Ord('u')) then
  begin
    FourDigits := True;
    for Index := 2 to 5 do
      if HexDigitAt(FPosition + Index) < 0 then
        FourDigits := False;
    if FourDigits then
    begin
      Trail := 0;
      for Index := 2 to 5 do
        Trail := Trail * 16 + LongWord(HexDigitAt(FPosition + Index));
      if (Trail >= $DC00) and (Trail <= $DFFF) then
      begin
        Inc(FPosition, 6);
        Code := $10000 + ((Value - $D800) shl 10) + (Trail - $DC00);
      end;
    end;
  end;
  Result := True;
end;

procedure TRxPatternReader.ParseEscapeCode(InClass: Boolean; out Code: LongWord);
var
  Character: WideChar;
  Count: Integer;
begin
  Character := FPattern[FPosition];
  Inc(FPosition);
  case Character of
    'f': Code := 12;
    'n': Code := 10;
    'r': Code := 13;
    't': Code := 9;
    'v': Code := 11;
    'b':
      if InClass then
        Code := 8
      else
        Code := Ord('b');
    '-':
      begin
        { ClassEscape: \- only in a class with the u flag. }
        if FUnicode and not InClass then
          Fail('Invalid escape');
        Code := Ord('-');
      end;
    'c':
      begin
        if (not AtEnd) and (FPattern[FPosition] in ['a'..'z', 'A'..'Z']) then
        begin
          Code := Ord(FPattern[FPosition]) mod 32;
          Inc(FPosition);
        end
        else if (not FUnicode) and InClass and (not AtEnd) and (FPattern[FPosition] in ['0'..'9', '_']) then
        begin
          Code := Ord(FPattern[FPosition]) mod 32;
          Inc(FPosition);
        end
        else
        begin
          if FUnicode then
            Fail('Invalid unicode escape');
          { Annex B: the backslash stands for itself. }
          Dec(FPosition);
          Code := Ord('\');
        end;
      end;
    '0':
      if AtEnd or not (FPattern[FPosition] in ['0'..'9']) then
        Code := 0
      else if FUnicode then
        Fail('Invalid decimal escape')
      else
      begin
        { Annex B: a legacy octal escape. }
        Code := 0;
        Dec(FPosition);
        Count := 0;
        while (Count < 3) and (not AtEnd) and (FPattern[FPosition] in ['0'..'7']) and (Code * 8 + 7 < 256) do
        begin
          Code := Code * 8 + LongWord(Ord(FPattern[FPosition]) - Ord('0'));
          Inc(FPosition);
          Inc(Count);
        end;
      end;
    '1'..'7':
      begin
        if FUnicode then
          Fail('Invalid escape');
        Code := Ord(Character) - Ord('0');
        Count := 1;
        while (Count < 3) and (not AtEnd) and (FPattern[FPosition] in ['0'..'7']) and (Code * 8 + 7 < 256) do
        begin
          Code := Code * 8 + LongWord(Ord(FPattern[FPosition]) - Ord('0'));
          Inc(FPosition);
          Inc(Count);
        end;
      end;
    'x':
      if (HexDigitAt(FPosition) >= 0) and (HexDigitAt(FPosition + 1) >= 0) then
      begin
        Code := LongWord(HexDigitAt(FPosition) * 16 + HexDigitAt(FPosition + 1));
        Inc(FPosition, 2);
      end
      else
      begin
        if FUnicode then
          Fail('Invalid escape');
        Code := Ord('x');
      end;
    'u':
      if not ParseUnicodeEscape(FUnicode, Code) then
      begin
        if FUnicode then
          Fail('Invalid Unicode escape');
        Code := Ord('u');
      end;
  else
    if FUnicode and not (Character in ['^', '$', '\', '.', '*', '+', '?', '(', ')', '[', ']', '{', '}', '|', '/']) then
      Fail('Invalid escape');
    Dec(FPosition);
    Code := NextCodePoint;
  end;
end;

function TRxPatternReader.ParseGroupName: UnicodeString;
var
  Code, Second: LongWord;
begin
  Result := '';
  while True do
  begin
    if AtEnd then
      Fail('Invalid capture group name');
    if FPattern[FPosition] = '>' then
      Break;
    if FPattern[FPosition] = '\' then
    begin
      Inc(FPosition);
      { Group names take \u escapes as with the u flag. }
      if not Accept('u') or not ParseUnicodeEscape(True, Code) then
        Fail('Invalid capture group name');
    end
    else
    begin
      Code := Ord(FPattern[FPosition]);
      Inc(FPosition);
      if (Code >= $D800) and (Code <= $DBFF) and not AtEnd then
      begin
        Second := Ord(FPattern[FPosition]);
        if (Second >= $DC00) and (Second <= $DFFF) then
        begin
          Code := $10000 + ((Code - $D800) shl 10) + (Second - $DC00);
          Inc(FPosition);
        end;
      end;
    end;
    if not IsGroupNameCharacter(Code, Result = '') then
      Fail('Invalid capture group name');
    AppendCodePoint(Result, Code);
  end;
  Inc(FPosition);
  if Result = '' then
    Fail('Invalid capture group name');
end;

end.
