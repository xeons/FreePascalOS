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
  Subgrids (CSS Grid Layout 2, section 9): a grid item that is a grid
  container with grid-template-columns or -rows `subgrid` takes its
  parent's tracks for the span it covers in that axis instead of making
  its own.

  This unit reads what a subgrid says in its style (whether an axis is
  subgridded, its line names; an automatic span is one track, as in
  Firefox)
  and keeps the tracks a parent grid hands a subgrid before laying it
  out (TGivenTracks, in the subgrid's content box coordinates). The
  sizing itself is Web.Layout.Grid's: a parent sizes its tracks with
  the subgrid's items in them.
}
unit Web.Layout.Subgrid;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils, Web.Layout.Boxes;

type
  { Names per line, from the first. }
  TLineNameLists = array of TStringArray;

  { The tracks a parent grid gives a subgrid in one axis: each track's
    start and size relative to the subgrid's content box (before the
    subgrid's own gap and edges adjust them), the parent's gap, and the
    parent's line names on those lines. }
  TGivenTracks = record
    Count: Integer;
    Starts, Sizes: array of Single;
    Gap: Single;
    Names: TLineNameLists;
  end;

{ Whether Box is a subgrid in the columns (IsRow False) or rows: a grid
  container whose parent is a grid and whose template in that axis is
  `subgrid`. }
function IsSubgridAxis(Box: TLayoutBox; IsRow: Boolean): Boolean;
{ The line name lists after `subgrid` (one per line from the first). }
function SubgridLineNames(Box: TLayoutBox; IsRow: Boolean): TLineNameLists;
{ The tracks given to Box in an axis (replacing any given before). }
procedure GiveTracks(Box: TLayoutBox; IsRow: Boolean; const Tracks: TGivenTracks);
{ The tracks given to Box in an axis, if any. }
function FindGivenTracks(Box: TLayoutBox; IsRow: Boolean; out Tracks: TGivenTracks): Boolean;
{ Forgets what was given to Box. }
procedure ForgetGivenTracks(Box: TLayoutBox);

implementation

uses
  Css.ComputedStyle, Css.ComputedValues, Css.Values, Css.Keywords, Css.PropertyIds;

type
  TGivenEntry = record
    Box: TLayoutBox;
    IsRow: Boolean;
    Tracks: TGivenTracks;
  end;

var
  Given: array of TGivenEntry;
  GivenCount: Integer = 0;

function TemplateOf(Box: TLayoutBox; IsRow: Boolean): PCssComputedValue;
begin
  if IsRow then
    Result := Box.Style.Value(cpGridTemplateRows)
  else
    Result := Box.Style.Value(cpGridTemplateColumns);
end;

{ The template's value list when it starts with `subgrid` (nil
  otherwise; a lone keyword: an empty list is not made, Lone is set). }
function SubgridTemplate(Box: TLayoutBox; IsRow: Boolean; out Lone: Boolean): TCssValue;
var
  Value: PCssComputedValue;
begin
  Result := nil;
  Lone := False;
  if (Box = nil) or (Box.Style = nil) then
    Exit;
  Value := TemplateOf(Box, IsRow);
  if (Value^.Kind = cvKeyword) and (TCssKeyword(Value^.Keyword) = kwSubgrid) then
  begin
    Lone := True;
    Exit;
  end;
  if (Value^.Kind <> cvValue) or (Value^.Data = nil) then
    Exit;
  if Value^.Data.IsKeyword(kwSubgrid) then
    Lone := True
  else if (Value^.Data.Kind = vkList) and (Value^.Data.Count > 0) and Value^.Data.Items[0].IsKeyword(kwSubgrid) then
    Result := Value^.Data;
end;

function IsSubgridAxis(Box: TLayoutBox; IsRow: Boolean): Boolean;
var
  Lone: Boolean;
begin
  { Vertical writing modes are laid out as horizontal ones: their
    columns would not be the parent's, so they make no subgrid. }
  Result := (Box <> nil) and (Box.Kind = bkGrid) and (Box.Parent <> nil) and (Box.Parent.Kind = bkGrid) and
    not Box.IsAbsolutelyPositioned and (Box.Style.Keyword(cpWritingMode) = kwHorizontalTb) and
    (Box.Parent.Style.Keyword(cpWritingMode) = kwHorizontalTb) and ((SubgridTemplate(Box, IsRow, Lone) <> nil) or Lone);
end;

function SubgridLineNames(Box: TLayoutBox; IsRow: Boolean): TLineNameLists;
var
  List, Names: TCssValue;
  Index, Part, Count: Integer;
  Lone: Boolean;
begin
  Result := nil;
  List := SubgridTemplate(Box, IsRow, Lone);
  if List = nil then
    Exit;
  Count := 0;
  for Index := 1 to List.Count - 1 do
  begin
    Names := List.Items[Index];
    if (Names.Kind <> vkList) or (Names.Text <> '[') then
      Continue;
    SetLength(Result, Count + 1);
    Result[Count] := nil;
    for Part := 0 to Names.Count - 1 do
      if Names.Items[Part].Kind = vkCustomIdent then
      begin
        SetLength(Result[Count], Length(Result[Count]) + 1);
        Result[Count][High(Result[Count])] := Names.Items[Part].Text;
      end;
    Inc(Count);
  end;
end;

function FindEntry(Box: TLayoutBox; IsRow: Boolean): Integer;
var
  Index: Integer;
begin
  for Index := 0 to GivenCount - 1 do
    if (Given[Index].Box = Box) and (Given[Index].IsRow = IsRow) then
      Exit(Index);
  Result := -1;
end;

procedure GiveTracks(Box: TLayoutBox; IsRow: Boolean; const Tracks: TGivenTracks);
var
  Index: Integer;
begin
  Index := FindEntry(Box, IsRow);
  if Index < 0 then
  begin
    if GivenCount >= Length(Given) then
      SetLength(Given, GivenCount * 2 + 4);
    Index := GivenCount;
    Inc(GivenCount);
  end;
  Given[Index].Box := Box;
  Given[Index].IsRow := IsRow;
  Given[Index].Tracks := Tracks;
end;

function FindGivenTracks(Box: TLayoutBox; IsRow: Boolean; out Tracks: TGivenTracks): Boolean;
var
  Index: Integer;
begin
  Index := FindEntry(Box, IsRow);
  Result := Index >= 0;
  if Result then
    Tracks := Given[Index].Tracks
  else
    Tracks := Default(TGivenTracks);
end;

procedure ForgetGivenTracks(Box: TLayoutBox);
var
  Index: Integer;
begin
  Index := 0;
  while Index < GivenCount do
    if Given[Index].Box = Box then
    begin
      Given[Index] := Given[GivenCount - 1];
      Given[GivenCount - 1] := Default(TGivenEntry);
      Dec(GivenCount);
    end
    else
      Inc(Index);
end;

end.
