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
  Values of the emphasis mark properties (CSS Text Decoration 4) and of
  contain-intrinsic-width and -height (CSS Box Sizing 4). Parsed and
  computed; emphasis marks are not drawn yet.
}
unit Css.EmphasisParsers;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens, Css.Values;

{ none | [filled | open] || [dot | circle | double-circle | triangle | sesame] | <string> }
function ParseTextEmphasisStyle(var Cursor: TCssTokenCursor): TCssValue;
{ auto | [over | under] && [right | left]? }
function ParseTextEmphasisPosition(var Cursor: TCssTokenCursor): TCssValue;
{ none | <length [0,inf]> | auto none | auto <length [0,inf]> }
function ParseContainIntrinsicSize(var Cursor: TCssTokenCursor): TCssValue;

implementation

uses
  Css.Keywords, Css.ValueParser;

function ParseTextEmphasisStyle(var Cursor: TCssTokenCursor): TCssValue;
var
  Fill, Shape: TCssValue;
begin
  Result := ParseKeyword(Cursor, [kwNone]);
  if Result = nil then
    Result := ParseStringValue(Cursor);
  if Result <> nil then
    Exit;
  Fill := ParseKeyword(Cursor, [kwFilled, kwOpen]);
  Shape := ParseKeyword(Cursor, [kwDot, kwCircle, kwDoubleCircle, kwTriangle, kwSesame]);
  if (Fill = nil) and (Shape <> nil) then
    Fill := ParseKeyword(Cursor, [kwFilled, kwOpen]);
  { The fill comes first when both are given; filled alone is kept as it
    is the default fill. }
  if (Fill <> nil) and (Shape <> nil) then
  begin
    if Fill.Keyword = kwFilled then
    begin
      Fill.Release;
      Result := Shape;
    end
    else
      Result := NewListOf(lsSpace, [Fill, Shape]);
  end
  else if Fill <> nil then
    Result := Fill
  else
    Result := Shape;
end;

function ParseTextEmphasisPosition(var Cursor: TCssTokenCursor): TCssValue;
var
  Vertical, Horizontal: TCssValue;
begin
  Result := ParseKeyword(Cursor, [kwAuto]);
  if Result <> nil then
    Exit;
  Vertical := ParseKeyword(Cursor, [kwOver, kwUnder]);
  Horizontal := ParseKeyword(Cursor, [kwRight, kwLeft]);
  if (Vertical = nil) and (Horizontal <> nil) then
    Vertical := ParseKeyword(Cursor, [kwOver, kwUnder]);
  if Vertical = nil then
  begin
    ReleaseValue(Horizontal);
    Exit(nil);
  end;
  { right is the default side and is left out. }
  if (Horizontal <> nil) and (Horizontal.Keyword = kwRight) then
    ReleaseValue(Horizontal);
  if Horizontal <> nil then
    Result := NewListOf(lsSpace, [Vertical, Horizontal])
  else
    Result := Vertical;
end;

function ParseContainIntrinsicSize(var Cursor: TCssTokenCursor): TCssValue;
var
  Auto, Size: TCssValue;
begin
  Result := ParseKeyword(Cursor, [kwNone]);
  if Result <> nil then
    Exit;
  Auto := ParseKeyword(Cursor, [kwAuto]);
  Size := ParseKeyword(Cursor, [kwNone]);
  if Size = nil then
    Size := ParseLength(Cursor, True);
  if Size = nil then
  begin
    ReleaseValue(Auto);
    Exit(nil);
  end;
  if Auto <> nil then
    Result := NewListOf(lsSpace, [Auto, Size])
  else
    Result := Size;
end;

end.
