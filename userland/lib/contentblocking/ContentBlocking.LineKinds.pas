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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  What a list line is: a comment ("!", "# ", "####", "[Adblock..."),
  an extended filter (cosmetic, scriptlet, HTML: "##", "#@#", "#?#",
  "#$#", "#%#" and their exceptions, with one or two characters after
  the anchor), or else a network filter.
}
unit ContentBlocking.LineKinds;

{$mode objfpc}
{$H+}

interface

type
  TLineKind = (LineComment, LineExtended, LineNetwork);

{ AnchorStart and AnchorLength place an extended filter's "#...#". }
function ClassifyLine(const Line: string; out AnchorStart, AnchorLength: Integer): TLineKind;

implementation

function IsCommentLine(const Line: string): Boolean;
begin
  if Line = '' then
    Exit(True);
  case Line[1] of
    '!': Exit(True);
    '#':
      Exit((Length(Line) >= 2) and (Line[2] in [' ', #9]) or (Copy(Line, 1, 4) = '####'));
    '[':
      Exit((Length(Line) >= 8) and (LowerCase(Copy(Line, 2, 7)) = 'adblock'));
  end;
  Result := False;
end;

function ClassifyLine(const Line: string; out AnchorStart, AnchorLength: Integer): TLineKind;
var
  Index, Cursor: Integer;
begin
  AnchorStart := 0;
  AnchorLength := 0;
  if IsCommentLine(Line) then
    Exit(LineComment);
  for Index := 1 to Length(Line) - 2 do
  begin
    if Line[Index] <> '#' then
      Continue;
    Cursor := Index + 1;
    if Line[Cursor] = '@' then
      Inc(Cursor);
    if Cursor <= Length(Line) then
      case Line[Cursor] of
        '$':
          begin
            Inc(Cursor);
            if (Cursor <= Length(Line)) and (Line[Cursor] = '?') then
              Inc(Cursor);
          end;
        '%', '?': Inc(Cursor);
      end;
    if (Cursor < Length(Line)) and (Line[Cursor] = '#') then
    begin
      AnchorStart := Index;
      AnchorLength := Cursor - Index + 1;
      Exit(LineExtended);
    end;
  end;
  if Line[1] = '#' then
    Exit(LineComment);
  Result := LineNetwork;
end;

end.
