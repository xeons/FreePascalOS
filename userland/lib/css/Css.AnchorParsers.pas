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
  Values of position-area and position-try-fallbacks (CSS Anchor
  Positioning 1, sections 3.1 and 4.1).

  A position-area is kept as its keywords (custom identifiers, so the
  many area keywords stay out of the keyword table) in their canonical
  order: the horizontal or block one first, an axis' span-all dropped
  beside a keyword of the other axis, a repeated keyword written once.
  A fallback is a position-area, or a @position-try name and try
  tactics, each kept as identifiers.
}
unit Css.AnchorParsers;

{$mode objfpc}
{$H+}

interface

uses
  Css.Tokens, Css.Values;

type
  { What a position-area keyword says: the axis it belongs to (paBoth:
    center and span-all, either axis), and the tracks it spans (0 the
    start track, 1 the anchor's, 2 the end track). }
  TPositionAreaAxis = (paNone, paX, paY, paBlock, paInline, paSelfBlock, paSelfInline, paGeneric,
    paSelfGeneric, paBoth);
  TPositionAreaKeyword = record
    Axis: TPositionAreaAxis;
    FirstTrack, LastTrack: Integer;
  end;

{ none | <position-area> }
function ParsePositionArea(var Cursor: TCssTokenCursor): TCssValue;
{ none | [ [<dashed-ident> || <try-tactic>] | <position-area> ]# }
function ParsePositionTryFallbacks(var Cursor: TCssTokenCursor): TCssValue;
{ What a position-area keyword (lowercase) says; Axis paNone if it is none. }
function PositionAreaKeyword(const Name: string): TPositionAreaKeyword;
{ The computed form of a position-area (5.? of the spec): a block and an
  inline keyword (or center) become start, end, span-start and span-end
  (self- ones self-start...), block first, written once when the same.
  A new reference. }
function ComputedPositionArea(Value: TCssValue): TCssValue;
{ Whether Name is a try tactic (flip-block, flip-inline, flip-start, flip-x, flip-y). }
function IsTryTactic(const Name: string): Boolean;

implementation

uses
  Css.Atoms, Css.Keywords, Css.ValueParser;

function KeywordOf(Axis: TPositionAreaAxis; First, Last: Integer): TPositionAreaKeyword;
begin
  Result.Axis := Axis;
  Result.FirstTrack := First;
  Result.LastTrack := Last;
end;

{ A keyword of one axis: start, end, span-start, span-end with the
  axis' prefix (StartWord and EndWord name its edges). }
function AxisKeyword(const Name, StartWord, EndWord: string; Axis: TPositionAreaAxis;
  out Keyword: TPositionAreaKeyword): Boolean;
begin
  Result := True;
  if Name = StartWord then
    Keyword := KeywordOf(Axis, 0, 0)
  else if Name = EndWord then
    Keyword := KeywordOf(Axis, 2, 2)
  else if Name = 'span-' + StartWord then
    Keyword := KeywordOf(Axis, 0, 1)
  else if Name = 'span-' + EndWord then
    Keyword := KeywordOf(Axis, 1, 2)
  else
    Result := False;
end;

function PositionAreaKeyword(const Name: string): TPositionAreaKeyword;
begin
  if Name = 'center' then
    Exit(KeywordOf(paBoth, 1, 1));
  if Name = 'span-all' then
    Exit(KeywordOf(paBoth, 0, 2));
  if AxisKeyword(Name, 'left', 'right', paX, Result) or AxisKeyword(Name, 'top', 'bottom', paY, Result) or
    AxisKeyword(Name, 'x-start', 'x-end', paX, Result) or AxisKeyword(Name, 'y-start', 'y-end', paY, Result) or
    AxisKeyword(Name, 'self-x-start', 'self-x-end', paX, Result) or
    AxisKeyword(Name, 'self-y-start', 'self-y-end', paY, Result) or
    AxisKeyword(Name, 'block-start', 'block-end', paBlock, Result) or
    AxisKeyword(Name, 'inline-start', 'inline-end', paInline, Result) or
    AxisKeyword(Name, 'self-block-start', 'self-block-end', paSelfBlock, Result) or
    AxisKeyword(Name, 'self-inline-start', 'self-inline-end', paSelfInline, Result) or
    AxisKeyword(Name, 'start', 'end', paGeneric, Result) or
    AxisKeyword(Name, 'self-start', 'self-end', paSelfGeneric, Result) then
    Exit;
  Result := KeywordOf(paNone, 0, 0);
end;

function IsTryTactic(const Name: string): Boolean;
begin
  Result := (Name = 'flip-block') or (Name = 'flip-inline') or (Name = 'flip-start') or (Name = 'flip-x') or
    (Name = 'flip-y');
end;

{ The axis a keyword pairs with to make a valid two-keyword area. }
function PartnerAxis(Axis: TPositionAreaAxis): TPositionAreaAxis;
begin
  case Axis of
    paX: Result := paY;
    paY: Result := paX;
    paBlock: Result := paInline;
    paInline: Result := paBlock;
    paSelfBlock: Result := paSelfInline;
    paSelfInline: Result := paSelfBlock;
  else
    Result := Axis;
  end;
end;

{ The area keywords at the cursor in canonical order, or nil. }
function ParseAreaKeywords(var Cursor: TCssTokenCursor): TCssValue;
var
  Saved: Integer;
  Token: PCssToken;
  Names: array[0..1] of string;
  Keywords: array[0..1] of TPositionAreaKeyword;
  Count: Integer;
  First, Second: string;
  FirstAxis, SecondAxis: TPositionAreaAxis;
begin
  Result := nil;
  Saved := Cursor.Position;
  Count := 0;
  while Count < 2 do
  begin
    Cursor.SkipWhitespace;
    Token := Cursor.Peek;
    if Token^.Kind <> tkIdent then
      Break;
    Names[Count] := AsciiLowercase(Token^.Text);
    Keywords[Count] := PositionAreaKeyword(Names[Count]);
    if Keywords[Count].Axis = paNone then
      Break;
    Inc(Cursor.Position);
    Inc(Count);
  end;
  if Count = 0 then
  begin
    Cursor.Position := Saved;
    Exit;
  end;
  if Count = 1 then
    Exit(NewCustomIdent(Names[0]));
  FirstAxis := Keywords[0].Axis;
  SecondAxis := Keywords[1].Axis;
  { Generic keywords pair with generic ones (or center and span-all). }
  if FirstAxis = paBoth then
    FirstAxis := PartnerAxis(SecondAxis);
  if SecondAxis = paBoth then
    SecondAxis := PartnerAxis(FirstAxis);
  First := Names[0];
  Second := Names[1];
  if (FirstAxis = paBoth) and (SecondAxis = paBoth) then
  begin
    { center, span-all in any pairing. }
    if First = Second then
      Exit(NewCustomIdent(First));
    Exit(NewListOf(lsSpace, [NewCustomIdent(First), NewCustomIdent(Second)]));
  end;
  if FirstAxis in [paGeneric, paSelfGeneric] then
  begin
    if SecondAxis <> FirstAxis then
    begin
      Cursor.Position := Saved;
      Exit;
    end;
    if First = Second then
      Exit(NewCustomIdent(First));
    Exit(NewListOf(lsSpace, [NewCustomIdent(First), NewCustomIdent(Second)]));
  end;
  if (SecondAxis <> PartnerAxis(FirstAxis)) or (FirstAxis = SecondAxis) then
  begin
    Cursor.Position := Saved;
    Exit;
  end;
  { The horizontal (or block) keyword first. }
  if FirstAxis in [paY, paInline, paSelfInline] then
  begin
    First := Names[1];
    Second := Names[0];
  end;
  { span-all beside a keyword of the other axis says nothing more. }
  if Second = 'span-all' then
    Exit(NewCustomIdent(First));
  if First = 'span-all' then
    Exit(NewCustomIdent(Second));
  Result := NewListOf(lsSpace, [NewCustomIdent(First), NewCustomIdent(Second)]);
end;

function ShortAreaName(const Name: string): string;
var
  At: Integer;
begin
  Result := Name;
  At := Pos('block-', Result);
  if At = 0 then
    At := Pos('inline-', Result);
  if At > 0 then
    Delete(Result, At, Pos('-', Copy(Result, At, Length(Result))));
end;

function ComputedPositionArea(Value: TCssValue): TCssValue;
var
  First, Second: TPositionAreaAxis;
  FirstName, SecondName: string;
begin
  Result := Value.AddRef;
  if (Value.Kind <> vkList) or (Value.Count <> 2) then
    Exit;
  FirstName := Value.Items[0].Text;
  SecondName := Value.Items[1].Text;
  First := PositionAreaKeyword(FirstName).Axis;
  Second := PositionAreaKeyword(SecondName).Axis;
  if not (First in [paBlock, paInline, paSelfBlock, paSelfInline, paBoth]) or
    not (Second in [paBlock, paInline, paSelfBlock, paSelfInline, paBoth]) or ((First = paBoth) and (Second = paBoth)) then
    Exit;
  FirstName := ShortAreaName(FirstName);
  SecondName := ShortAreaName(SecondName);
  Result.Release;
  if FirstName = SecondName then
    Result := NewCustomIdent(FirstName)
  else
    Result := NewListOf(lsSpace, [NewCustomIdent(FirstName), NewCustomIdent(SecondName)]);
end;

function ParsePositionArea(var Cursor: TCssTokenCursor): TCssValue;
begin
  Result := ParseKeyword(Cursor, [kwNone]);
  if Result = nil then
    Result := ParseAreaKeywords(Cursor);
end;

{ [<dashed-ident> || <try-tactic>+]: the name first, then the tactics. }
function ParseTryOption(var Cursor: TCssTokenCursor): TCssValue;
var
  Saved: Integer;
  Token: PCssToken;
  Name, Lower: string;
  Tactics: array of string;
  Index: Integer;
begin
  Result := nil;
  Saved := Cursor.Position;
  Name := '';
  Tactics := nil;
  repeat
    Cursor.SkipWhitespace;
    Token := Cursor.Peek;
    if Token^.Kind <> tkIdent then
      Break;
    if Copy(Token^.Text, 1, 2) = '--' then
    begin
      if Name <> '' then
        Break;
      Name := Token^.Text;
    end
    else
    begin
      Lower := AsciiLowercase(Token^.Text);
      if not IsTryTactic(Lower) then
        Break;
      for Index := 0 to High(Tactics) do
        if Tactics[Index] = Lower then
        begin
          Cursor.Position := Saved;
          Exit;
        end;
      SetLength(Tactics, Length(Tactics) + 1);
      Tactics[High(Tactics)] := Lower;
    end;
    Inc(Cursor.Position);
  until False;
  if (Name = '') and (Tactics = nil) then
  begin
    Cursor.Position := Saved;
    Exit;
  end;
  Result := NewList(lsSpace);
  if Name <> '' then
    Result.Add(NewCustomIdent(Name));
  for Index := 0 to High(Tactics) do
    Result.Add(NewCustomIdent(Tactics[Index]));
end;

function ParsePositionTryFallbacks(var Cursor: TCssTokenCursor): TCssValue;
var
  Item: TCssValue;
begin
  Result := ParseKeyword(Cursor, [kwNone]);
  if Result <> nil then
    Exit;
  Result := NewList(lsComma);
  repeat
    Item := ParseAreaKeywords(Cursor);
    if Item = nil then
      Item := ParseTryOption(Cursor);
    if Item = nil then
    begin
      ReleaseValue(Result);
      Exit;
    end;
    Result.Add(Item);
  until not SkipComma(Cursor);
end;

end.
