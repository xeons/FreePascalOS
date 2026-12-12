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
  Pattern text written out: RegExp.escape (a string as a pattern that
  matches it literally) and the source getter's escaping of a pattern
  (the solidus and line terminators, so that "/" + source + "/" is a
  literal giving the same pattern).
}
unit Js.Builtins.RegExpEscape;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Strings,
  Js.Objects,
  Js.Runtime,
  Js.Functions;

{ RegExp.escape(string). }
function RegExpEscape(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;

{ The source getter's text of a pattern: "(?:)" when empty, a solidus
  outside a class and the line terminators escaped. }
function EscapedPatternSource(const Pattern: UnicodeString): UnicodeString;

implementation

uses
  SysUtils,
  Js.Operations;

function IsLineTerminatorUnit(Code: Word): Boolean; inline;
begin
  Result := (Code = 10) or (Code = 13) or (Code = $2028) or (Code = $2029);
end;

{ A line terminator as an escape: \n, \r,   or  . }
function LineTerminatorEscape(Code: Word): UnicodeString;
begin
  case Code of
    10: Result := '\n';
    13: Result := '\r';
  else
    Result := UnicodeString('\u' + LowerCase(IntToHex(Code, 4)));
  end;
end;

function EscapedPatternSource(const Pattern: UnicodeString): UnicodeString;
var
  Index: Integer;
  InClass: Boolean;
  Code: Word;
begin
  if Pattern = '' then
    Exit('(?:)');
  Result := '';
  InClass := False;
  Index := 1;
  while Index <= Length(Pattern) do
  begin
    Code := Ord(Pattern[Index]);
    if (Code = Ord('\')) and (Index < Length(Pattern)) then
    begin
      Inc(Index);
      Code := Ord(Pattern[Index]);
      { An escaped line terminator is the terminator itself. }
      if IsLineTerminatorUnit(Code) then
        Result := Result + LineTerminatorEscape(Code)
      else
        Result := Result + '\' + Pattern[Index];
    end
    else if IsLineTerminatorUnit(Code) then
      Result := Result + LineTerminatorEscape(Code)
    else
    begin
      case Code of
        Ord('/'):
          if not InClass then
            Result := Result + '\';
        Ord('['):
          InClass := True;
        Ord(']'):
          InClass := False;
      end;
      Result := Result + Pattern[Index];
    end;
    Inc(Index);
  end;
end;

{ RegExp.escape }

function IsAsciiLetterOrDigit(Code: LongWord): Boolean; inline;
begin
  Result := ((Code >= Ord('0')) and (Code <= Ord('9'))) or ((Code >= Ord('a')) and (Code <= Ord('z'))) or
    ((Code >= Ord('A')) and (Code <= Ord('Z')));
end;

{ WhiteSpace and LineTerminator of the ECMAScript grammar. }
function IsWhiteSpaceOrLineTerminator(Code: LongWord): Boolean;
begin
  case Code of
    9, 10, 11, 12, 13, $20, $A0, $1680, $2000..$200A, $2028, $2029, $202F, $205F, $3000, $FEFF:
      Result := True;
  else
    Result := False;
  end;
end;

function HexEscape(Code: LongWord): UnicodeString;
begin
  Result := UnicodeString('\x' + LowerCase(IntToHex(Code, 2)));
end;

function UnicodeEscape(CodeUnit: LongWord): UnicodeString;
begin
  Result := UnicodeString('\u' + LowerCase(IntToHex(CodeUnit, 4)));
end;

function CodePointText(Code: LongWord): UnicodeString;
begin
  if Code > $FFFF then
    Result := WideChar($D800 + ((Code - $10000) shr 10)) + WideChar($DC00 + ((Code - $10000) and $3FF))
  else
    Result := WideChar(Code);
end;

{ EncodeForRegExpEscape: one code point (a lone surrogate standing for
  itself). }
function EncodeForEscape(Code: LongWord): UnicodeString;
const
  SyntaxCharacters = '^$\.*+?()[]{}|/';
  OtherPunctuators = ',-=<>#&!%:;@~''`"';
begin
  if (Code < 128) and (Pos(WideChar(Code), SyntaxCharacters) > 0) then
    Exit('\' + WideChar(Code));
  case Code of
    9: Exit('\t');
    10: Exit('\n');
    11: Exit('\v');
    12: Exit('\f');
    13: Exit('\r');
  end;
  if ((Code < 128) and (Pos(WideChar(Code), OtherPunctuators) > 0)) or IsWhiteSpaceOrLineTerminator(Code) or
    ((Code >= $D800) and (Code <= $DFFF)) then
  begin
    if Code <= $FF then
      Exit(HexEscape(Code));
    Exit(UnicodeEscape(Code));
  end;
  Result := CodePointText(Code);
end;

function RegExpEscape(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Text, Escaped: UnicodeString;
  Index: Integer;
  Code, Second: LongWord;
begin
  if not JsIsString(Arg(Args, ArgCount, 0)) then
    Exit(R.ThrowTypeError('RegExp.escape requires a string'));
  Text := StringToUnicode(R.Heap, JsAsString(Args^[0]));
  Escaped := '';
  Index := 1;
  while Index <= Length(Text) do
  begin
    Code := Ord(Text[Index]);
    if (Code >= $D800) and (Code <= $DBFF) and (Index < Length(Text)) then
    begin
      Second := Ord(Text[Index + 1]);
      if (Second >= $DC00) and (Second <= $DFFF) then
      begin
        Code := $10000 + ((Code - $D800) shl 10) + (Second - $DC00);
        Inc(Index);
      end;
    end;
    Inc(Index);
    if (Escaped = '') and IsAsciiLetterOrDigit(Code) then
      Escaped := HexEscape(Code)
    else
      Escaped := Escaped + EncodeForEscape(Code);
  end;
  Result := JsStringValue(NewStringFromUnicode(R.Heap, Escaped));
end;

end.
