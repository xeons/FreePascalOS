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
  attr() in any property (CSS Values 5, 7.7): replaced, like var(), at
  computed-value time by the element's attribute.

    attr(<name> <type>?, <fallback>?)

  Without a type (or with raw-string) the attribute becomes a string; with
  type(<syntax>) its value is parsed as CSS and must match the syntax; with
  a unit (px, em, % ...) it must be a number and gets that unit. A missing
  or unparsable attribute takes the fallback; with none, an untyped attr()
  is the empty string and a typed one makes the declaration invalid at
  computed-value time.
}
unit Css.AttrSubstitution;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens;

type
  { The value of an attribute of the element being styled; False when it
    has none. }
  TCssAttributeLookup = function(const Name: string; out Value: string): Boolean of object;

{ Whether a token range has attr() in it. }
function HasAttrFunction(const Tokens: TCssTokenArray): Boolean;
{ Replaces every attr() in Tokens; False when one cannot be (no attribute,
  no fallback, a typed attr()). }
function SubstituteAttributes(const Tokens: TCssTokenArray; Attributes: TCssAttributeLookup;
  out Output: TCssTokenArray): Boolean;
{ Whether Text is one value of Syntax, a single type name such as <length>
  or '*'. }
function MatchesSyntax(const Syntax, Text: string; out Tokens: TCssTokenArray): Boolean;
{ Whether Syntax is '*' or a single type name MatchesSyntax knows. }
function IsSimpleSyntax(const Syntax: string): Boolean;

implementation

uses
  SysUtils, Css.Atoms, Css.Tokenizer, Css.Units, Css.Values, Css.ValueParser, Css.ColorParser;

type
  TOutput = record
    Tokens: TCssTokenArray;
    Count: Integer;
  end;

procedure Append(var Output: TOutput; const Token: TCssToken);
begin
  if Output.Count >= Length(Output.Tokens) then
    SetLength(Output.Tokens, Output.Count * 2 + 16);
  Output.Tokens[Output.Count] := Token;
  Inc(Output.Count);
end;

function HasAttrFunction(const Tokens: TCssTokenArray): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Tokens) do
    if (Tokens[Index].Kind = tkFunction) and AsciiSameText(Tokens[Index].Text, 'attr') then
      Exit(True);
  Result := False;
end;

function MakeToken(Kind: TCssTokenKind; const Text: string; Number: Double): TCssToken;
begin
  Result := Default(TCssToken);
  Result.Kind := Kind;
  Result.Text := Text;
  Result.Number := Number;
  Result.Match := -1;
end;

const
  SimpleSyntaxes: array[0..11] of string = ('*', '<length>', '<percentage>', '<length-percentage>', '<number>',
    '<integer>', '<angle>', '<time>', '<color>', '<custom-ident>', '<string>', '<url>');

function IsSimpleSyntax(const Syntax: string): Boolean;
var
  Name: string;
  Index: Integer;
begin
  Name := AsciiLowercase(Trim(Syntax));
  for Index := 0 to High(SimpleSyntaxes) do
    if SimpleSyntaxes[Index] = Name then
      Exit(True);
  Result := False;
end;

{ Whether Text, parsed as CSS, is one value of Syntax (a type name such as
  <length>, or '*' for anything). }
function MatchesSyntax(const Syntax, Text: string; out Tokens: TCssTokenArray): Boolean;
var
  Cursor: TCssTokenCursor;
  Value: TCssValue;
  Name: string;
begin
  Tokens := TokenizeCss(Text);
  Cursor := TCssTokenCursor.Create(Tokens);
  Cursor.SkipWhitespace;
  if Cursor.AtEnd then
    Exit(False);
  Name := AsciiLowercase(Trim(Syntax));
  if Name = '*' then
    Exit(True);
  if Name = '<length>' then Value := ParseLength(Cursor)
  else if Name = '<percentage>' then Value := ParsePercentage(Cursor)
  else if Name = '<length-percentage>' then Value := ParseLengthPercentage(Cursor)
  else if Name = '<number>' then Value := ParseNumber(Cursor)
  else if Name = '<integer>' then Value := ParseInteger(Cursor)
  else if Name = '<angle>' then Value := ParseAngle(Cursor)
  else if Name = '<time>' then Value := ParseTime(Cursor)
  else if Name = '<color>' then Value := ParseColor(Cursor)
  else if Name = '<custom-ident>' then Value := ParseCustomIdent(Cursor, [])
  else if Name = '<string>' then Value := ParseStringValue(Cursor)
  else if Name = '<url>' then Value := ParseUrlValue(Cursor)
  else
    Exit(False);
  Result := (Value <> nil) and Cursor.AtEndIgnoringWhitespace;
  ReleaseValue(Value);
end;

function SubstituteRange(const Tokens: TCssTokenArray; First, Stop: Integer; Attributes: TCssAttributeLookup;
  var Output: TOutput; Depth: Integer): Boolean; forward;

{ attr() at Index. }
function SubstituteAttr(const Tokens: TCssTokenArray; Index: Integer; Attributes: TCssAttributeLookup;
  var Output: TOutput; Depth: Integer): Boolean;
var
  Position, Stop, TypeStop, TokenIndex: Integer;
  Name, Value, Syntax, UnitName: string;
  Typed, Found, HasFallback: Boolean;
  Parsed: TCssTokenArray;
  Number: Double;
  UnitValue: TCssUnit;
  PointSettings: TFormatSettings;

  procedure SkipSpace;
  begin
    while (Position < Stop) and (Tokens[Position].Kind = tkWhitespace) do
      Inc(Position);
  end;

begin
  Result := False;
  if Depth > 32 then
    Exit;
  PointSettings := DefaultFormatSettings;
  PointSettings.DecimalSeparator := '.';
  Stop := Tokens[Index].Match;
  if (Stop < 0) or (Stop > High(Tokens)) then
    Stop := High(Tokens);
  Position := Index + 1;
  SkipSpace;
  if (Position >= Stop) or (Tokens[Position].Kind <> tkIdent) then
    Exit;
  Name := Tokens[Position].Text;
  Inc(Position);
  { ns|name: the local name. }
  if (Position + 1 < Stop) and (Tokens[Position].Kind = tkDelim) and (Tokens[Position].Text = '|') and
    (Tokens[Position + 1].Kind = tkIdent) then
  begin
    Name := Tokens[Position + 1].Text;
    Inc(Position, 2);
  end;
  SkipSpace;
  Typed := False;
  Syntax := '';
  UnitName := '';
  if (Position < Stop) and (Tokens[Position].Kind = tkFunction) and AsciiSameText(Tokens[Position].Text, 'type') then
  begin
    Typed := True;
    TypeStop := Tokens[Position].Match;
    if (TypeStop < 0) or (TypeStop > Stop) then
      Exit;
    for TokenIndex := Position + 1 to TypeStop - 1 do
      case Tokens[TokenIndex].Kind of
        tkDelim: Syntax := Syntax + Tokens[TokenIndex].Text;
        tkIdent: Syntax := Syntax + Tokens[TokenIndex].Text;
        tkWhitespace: ;
      else
        Exit;
      end;
    Position := TypeStop + 1;
  end
  else if (Position < Stop) and (Tokens[Position].Kind = tkIdent) then
  begin
    if not (AsciiSameText(Tokens[Position].Text, 'raw-string') or AsciiSameText(Tokens[Position].Text, 'string')) then
    begin
      UnitName := AsciiLowercase(Tokens[Position].Text);
      if UnitByName(UnitName) = cuNone then
        Exit;
      Typed := True;
    end;
    Inc(Position);
  end
  else if (Position < Stop) and (Tokens[Position].Kind = tkDelim) and (Tokens[Position].Text = '%') then
  begin
    UnitName := '%';
    Typed := True;
    Inc(Position);
  end;
  SkipSpace;
  HasFallback := False;
  if Position < Stop then
  begin
    if Tokens[Position].Kind <> tkComma then
      Exit;
    HasFallback := True;
    Inc(Position);
  end;
  Found := Assigned(Attributes) and Attributes(AsciiLowercase(Name), Value);
  if Found then
  begin
    if not Typed then
    begin
      Append(Output, MakeToken(tkString, Value, 0));
      Exit(True);
    end;
    if Syntax <> '' then
    begin
      if MatchesSyntax(Syntax, Value, Parsed) then
      begin
        for TokenIndex := 0 to High(Parsed) do
          if Parsed[TokenIndex].Kind <> tkEof then
            Append(Output, Parsed[TokenIndex]);
        Exit(True);
      end;
    end
    else if TryStrToFloat(Trim(Value), Number, PointSettings) then
    begin
      if UnitName = '%' then
        Append(Output, MakeToken(tkPercentage, '', Number))
      else
      begin
        UnitValue := UnitByName(UnitName);
        Append(Output, MakeToken(tkDimension, CssUnitName(UnitValue), Number));
      end;
      Exit(True);
    end;
  end;
  if HasFallback then
    Exit(SubstituteRange(Tokens, Position, Stop, Attributes, Output, Depth + 1));
  if Typed then
    Exit(False);
  Append(Output, MakeToken(tkString, '', 0));
  Result := True;
end;

function SubstituteRange(const Tokens: TCssTokenArray; First, Stop: Integer; Attributes: TCssAttributeLookup;
  var Output: TOutput; Depth: Integer): Boolean;
var
  Index, Last: Integer;
begin
  Result := True;
  Index := First;
  while Index < Stop do
  begin
    if Tokens[Index].Kind = tkEof then
      Break;
    if (Tokens[Index].Kind = tkFunction) and AsciiSameText(Tokens[Index].Text, 'attr') then
    begin
      if not SubstituteAttr(Tokens, Index, Attributes, Output, Depth) then
        Exit(False);
      Last := Tokens[Index].Match;
      if (Last < 0) or (Last >= Stop) then
        Index := Stop
      else
        Index := Last + 1;
      Continue;
    end;
    Append(Output, Tokens[Index]);
    Inc(Index);
  end;
end;

function SubstituteAttributes(const Tokens: TCssTokenArray; Attributes: TCssAttributeLookup;
  out Output: TCssTokenArray): Boolean;
var
  Buffer: TOutput;
begin
  Output := nil;
  Buffer.Tokens := nil;
  Buffer.Count := 0;
  Result := SubstituteRange(Tokens, 0, Length(Tokens), Attributes, Buffer, 0);
  if not Result then
    Exit;
  Append(Buffer, EofToken);
  SetLength(Buffer.Tokens, Buffer.Count);
  MatchBlocks(Buffer.Tokens);
  Output := Buffer.Tokens;
end;

end.
