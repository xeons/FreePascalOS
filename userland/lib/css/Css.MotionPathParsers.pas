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
  Values of the motion path properties (CSS Motion Path 1): offset-path,
  offset-position, offset-anchor and offset-rotate, and of the SVG d
  property. They are parsed and computed; nothing moves along a path yet.
}
unit Css.MotionPathParsers;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens, Css.Values;

{ none | <url> | path(<string>) | ray() | a basic shape, with a box }
function ParseOffsetPath(var Cursor: TCssTokenCursor): TCssValue;
{ normal | auto | <position> }
function ParseOffsetPosition(var Cursor: TCssTokenCursor): TCssValue;
{ auto | <position> }
function ParseOffsetAnchor(var Cursor: TCssTokenCursor): TCssValue;
{ [auto | reverse] || <angle> }
function ParseOffsetRotate(var Cursor: TCssTokenCursor): TCssValue;
{ none | path(<string>) }
function ParseSvgPathData(var Cursor: TCssTokenCursor): TCssValue;

implementation

uses
  Css.Atoms, Css.Keywords, Css.ValueParser, Css.Images, Css.BoxParsers;

function ParseOffsetPath(var Cursor: TCssTokenCursor): TCssValue;
var
  Token: PCssToken;
  Saved: Integer;
  Lower: string;
begin
  Cursor.SkipWhitespace;
  Token := Cursor.Peek;
  if Token^.Kind = tkFunction then
  begin
    Lower := AsciiLowercase(Token^.Text);
    if (Lower = 'path') or (Lower = 'ray') then
    begin
      Saved := Cursor.Position;
      Result := ParseGenericValue(Cursor);
      if Result = nil then
        Cursor.Position := Saved;
      Exit;
    end;
  end;
  { none, url() and the basic shapes with their box, as clip-path. }
  Result := ParseClipPath(Cursor);
end;

function ParseOffsetPosition(var Cursor: TCssTokenCursor): TCssValue;
begin
  Result := ParseKeyword(Cursor, [kwNormal, kwAuto]);
  if Result = nil then
    Result := ParsePosition(Cursor);
end;

function ParseOffsetAnchor(var Cursor: TCssTokenCursor): TCssValue;
begin
  Result := ParseKeyword(Cursor, [kwAuto]);
  if Result = nil then
    Result := ParsePosition(Cursor);
end;

function ParseOffsetRotate(var Cursor: TCssTokenCursor): TCssValue;
var
  Keyword, Angle: TCssValue;
begin
  Result := nil;
  Keyword := ParseKeyword(Cursor, [kwAuto, kwReverse]);
  Angle := ParseAngle(Cursor, True);
  if (Keyword = nil) and (Angle <> nil) then
    Keyword := ParseKeyword(Cursor, [kwAuto, kwReverse]);
  if (Keyword <> nil) and (Angle <> nil) then
    Result := NewListOf(lsSpace, [Keyword, Angle])
  else if Keyword <> nil then
    Result := Keyword
  else
    Result := Angle;
end;

function ParseSvgPathData(var Cursor: TCssTokenCursor): TCssValue;
var
  Token: PCssToken;
  Saved: Integer;
begin
  Result := ParseKeyword(Cursor, [kwNone]);
  if Result <> nil then
    Exit;
  Cursor.SkipWhitespace;
  Token := Cursor.Peek;
  if (Token^.Kind <> tkFunction) or not AsciiSameText(Token^.Text, 'path') then
    Exit;
  Saved := Cursor.Position;
  Result := ParseGenericValue(Cursor);
  if Result = nil then
    Cursor.Position := Saved;
end;

end.
