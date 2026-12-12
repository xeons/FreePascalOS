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
  Grid layout (CSS Grid Layout 1).

  The explicit grid comes from grid-template-columns/rows (lengths,
  percentages, fr, auto, min-content, max-content, minmax(), fit-content(),
  repeat() with a count or auto-fill/auto-fit, line names) and
  grid-template-areas; items are placed by Web.Layout.GridPlacement
  (named lines, leading and trailing implicit tracks taking
  grid-auto-rows/columns, sparse or dense auto placement). Empty
  repeat(auto-fit) tracks collapse.

  Track sizing, simplified from the specification's algorithm: fixed
  tracks take their size; intrinsic tracks their items' min-content
  contributions (an item spanning several tracks spreads what it needs
  beyond them), then grow towards their max-content limits while there
  is free space; fr tracks share what is left (none smaller than its
  items' minimum); auto tracks are stretched by what remains. Columns
  are sized first, rows with the items laid out at their column widths.
  The grid's own min-content and max-content widths come from its
  columns sized under those constraints.
  Items are stretched to their areas or aligned (justify-self,
  align-self), the tracks distributed by justify-content and
  align-content, gaps between.
}
unit Web.Layout.Grid;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes, Web.Layout.Context;

procedure LayoutGridContainer(Box: TLayoutBox; const Input: TLayoutInput);
{ The grid's min-content and max-content content widths (without its
  border and padding): its columns sized under a min-content and a
  max-content constraint (CSS Grid 1 section 12: no free space to grow
  into and an fr of zero under the first; tracks at their growth limits
  and the fr from the items under the second). }
procedure GridIntrinsicWidths(Box: TLayoutBox; out MinWidth, MaxWidth: Single);

implementation

uses
  Math, SysUtils, Css.Calc, Css.ComputedStyle, Css.ComputedValues, Css.Values, Css.Units, Css.Keywords, Css.PropertyIds,
  Web.Layout.Values, Web.Layout.Sizing, Web.Layout.Dispatch, Web.Layout.GridPlacement, Web.Layout.GridTracks,
  Web.Layout.Subgrid;

type
  TGridState = record
    Box: TLayoutBox;
    Input: TLayoutInput;
    Columns, Rows: TTrackArray;
    Placement: TGridPlacement;
    Items: TGridItemArray;
    ColumnGap, RowGap: Single;
    { A subgrid (CSS Grid 2 section 9): the tracks its parent spans in
      that axis (0: a grid of its own there). }
    SubgridColumnSpan, SubgridRowSpan: Integer;
    { Its parent's line names on those lines. }
    ParentColumnNames, ParentRowNames: TLineNameLists;
    { Its content box's width (Indefinite when not known). }
    ContentWidth: Single;
    { Built only to measure (a parent sizing its tracks with a subgrid's
      items): absolutely positioned children are not handed on. }
    Measuring: Boolean;
  end;

  { What items need of the tracks along one axis (as SizeTracks takes
    them). }
  TContributions = record
    Starts, Ends: array of Integer;
    MinSizes, MaxSizes: array of Single;
    Count: Integer;
  end;

procedure CollectItems(var State: TGridState);
var
  Child: TLayoutBox;
  Count, Index, Other: Integer;
  Item: TGridItem;
begin
  Count := 0;
  State.Items := nil;
  Child := State.Box.FirstChild;
  while Child <> nil do
  begin
    if Child.IsAbsolutelyPositioned then
    begin
      if State.Measuring then
      begin
        Child := Child.NextSibling;
        Continue;
      end;
      Child.StaticX := State.Box.ContentLeft;
      Child.StaticY := State.Box.ContentTop;
      if (bfFixed in Child.Flags) and (State.Input.FixedBoxes <> nil) then
        State.Input.FixedBoxes.Add(Child)
      else if State.Input.Positioned <> nil then
        State.Input.Positioned.Add(Child);
    end
    else
    begin
      SetLength(State.Items, Count + 1);
      State.Items[Count].Box := Child;
      State.Items[Count].Order := IntegerOfComputed(Child.Style.Value(cpOrder)^);
      State.Items[Count].RowStart := 0;
      State.Items[Count].RowEnd := 1;
      State.Items[Count].ColumnStart := 0;
      State.Items[Count].ColumnEnd := 1;
      Inc(Count);
    end;
    Child := Child.NextSibling;
  end;
  for Index := 1 to Count - 1 do
  begin
    Item := State.Items[Index];
    Other := Index - 1;
    while (Other >= 0) and (State.Items[Other].Order > Item.Order) do
    begin
      State.Items[Other + 1] := State.Items[Other];
      Dec(Other);
    end;
    State.Items[Other + 1] := Item;
  end;
end;

{ The explicit grid, the items placed in it and the implicit tracks;
  ColumnWidth and RowHeight the grid's content size (Indefinite when not
  known). }
{ A subgridded axis: as many tracks as the parent spans (auto: sized by
  the parent), the line names the subgrid gives and its parent's. }
procedure SubgridTracks(Box: TLayoutBox; IsRow: Boolean; Span: Integer; const ParentNames: TLineNameLists;
  out Tracks: TTrackArray; var Names: TGridLineNames);
var
  Own: TLineNameLists;
  Line, Part: Integer;
begin
  Tracks := nil;
  for Line := 1 to Span do
    AddTrack(Tracks, SizeFromValue(nil, -1));
  Names := nil;
  Own := SubgridLineNames(Box, IsRow);
  for Line := 0 to Min(High(Own), Span) do
    for Part := 0 to High(Own[Line]) do
      AddLineName(Names, Line, Own[Line][Part]);
  for Line := 0 to Min(High(ParentNames), Span) do
    for Part := 0 to High(ParentNames[Line]) do
      AddLineName(Names, Line, ParentNames[Line][Part]);
end;

{ A subgrid has no implicit tracks in a subgridded axis: items placed
  past its lines are brought back in (CSS Grid 2 9.2). }
procedure ClampToSubgrid(var Items: TGridItemArray; IsRow: Boolean; Leading, Span: Integer);
var
  Index, Start, Finish, Length_: Integer;
begin
  for Index := 0 to High(Items) do
  begin
    if IsRow then
    begin
      Start := Items[Index].RowStart;
      Finish := Items[Index].RowEnd;
    end
    else
    begin
      Start := Items[Index].ColumnStart;
      Finish := Items[Index].ColumnEnd;
    end;
    Length_ := EnsureRange(Finish - Start, 1, Span);
    Start := EnsureRange(Start - Leading, 0, Span - Length_);
    Finish := Start + Length_;
    if IsRow then
    begin
      Items[Index].RowStart := Start;
      Items[Index].RowEnd := Finish;
    end
    else
    begin
      Items[Index].ColumnStart := Start;
      Items[Index].ColumnEnd := Finish;
    end;
  end;
end;

procedure BuildGrid(var State: TGridState; ColumnWidth, RowHeight: Single);
var
  Style: TCssComputedStyle;
  AutoColumnSizes, AutoRowSizes: TTrackArray;
  Index: Integer;
begin
  Style := State.Box.Style;
  ReadGridAutoFlow(Style, State.Placement);
  ReadGridAreas(Style, State.Placement);
  if State.SubgridColumnSpan > 0 then
    SubgridTracks(State.Box, False, State.SubgridColumnSpan, State.ParentColumnNames, State.Columns,
      State.Placement.ColumnNames)
  else
    ExpandTracks(Style.Value(cpGridTemplateColumns), ColumnWidth, State.ColumnGap, State.Columns,
      State.Placement.ColumnNames);
  if State.SubgridRowSpan > 0 then
    SubgridTracks(State.Box, True, State.SubgridRowSpan, State.ParentRowNames, State.Rows, State.Placement.RowNames)
  else
    ExpandTracks(Style.Value(cpGridTemplateRows), RowHeight, State.RowGap, State.Rows, State.Placement.RowNames);
  for Index := 0 to High(State.Placement.Areas) do
    with State.Placement.Areas[Index] do
    begin
      while (State.SubgridColumnSpan = 0) and (Length(State.Columns) < ColumnEnd) do
        AddTrack(State.Columns, SizeFromValue(nil, -1));
      while (State.SubgridRowSpan = 0) and (Length(State.Rows) < RowEnd) do
        AddTrack(State.Rows, SizeFromValue(nil, -1));
      AddLineName(State.Placement.ColumnNames, ColumnStart, Name + '-start');
      AddLineName(State.Placement.ColumnNames, ColumnEnd, Name + '-end');
      AddLineName(State.Placement.RowNames, RowStart, Name + '-start');
      AddLineName(State.Placement.RowNames, RowEnd, Name + '-end');
    end;
  State.Placement.ExplicitColumns := Length(State.Columns);
  State.Placement.ExplicitRows := Length(State.Rows);
  AutoColumnSizes := AutoSizes(Style.Value(cpGridAutoColumns), ColumnWidth);
  AutoRowSizes := AutoSizes(Style.Value(cpGridAutoRows), RowHeight);
  CollectItems(State);
  PlaceGridItems(State.Placement, State.Items);
  if State.SubgridColumnSpan > 0 then
  begin
    ClampToSubgrid(State.Items, False, State.Placement.LeadingColumns, State.SubgridColumnSpan);
    State.Placement.LeadingColumns := 0;
    State.Placement.ColumnCount := State.SubgridColumnSpan;
  end
  else
    AddImplicitTracks(State.Columns, State.Placement.LeadingColumns, State.Placement.ColumnCount, AutoColumnSizes);
  if State.SubgridRowSpan > 0 then
  begin
    ClampToSubgrid(State.Items, True, State.Placement.LeadingRows, State.SubgridRowSpan);
    State.Placement.LeadingRows := 0;
    State.Placement.RowCount := State.SubgridRowSpan;
  end
  else
    AddImplicitTracks(State.Rows, State.Placement.LeadingRows, State.Placement.RowCount, AutoRowSizes);
  CollapseEmptyTracks(State.Columns, State.Items, False);
  CollapseEmptyTracks(State.Rows, State.Items, True);
end;

function KeywordOf(Style: TCssComputedStyle; Id: TCssPropertyId): TCssKeyword;
var
  Value: PCssComputedValue;
  Index: Integer;
begin
  Value := Style.Value(Id);
  if Value^.Kind = cvKeyword then
    Exit(TCssKeyword(Value^.Keyword));
  Result := kwNormal;
  if (Value^.Kind = cvValue) and (Value^.Data <> nil) then
    for Index := 0 to Value^.Data.Count - 1 do
      if not KeywordIn(Value^.Data.Items[Index].Keyword, [kwSafe, kwUnsafe, kwFirst, kwLast, kwLegacy]) then
        Exit(Value^.Data.Items[Index].Keyword);
end;

{ The input an item is laid out with: its width (or shrink-to-fit in
  it) and height (-1: its content's). }
function ItemInput(const State: TGridState; Width, Height: Single; Shrink: Boolean;
  ContainingHeight: Single): TLayoutInput;
begin
  Result := MakeChildInput(State.Input, Width, ContainingHeight, wmFixed);
  Result.Floats := nil;
  Result.BfcX := 0;
  Result.BfcY := 0;
  if Shrink then
  begin
    Result.WidthMode := wmShrinkToFit;
    Result.AvailableWidth := Width;
  end
  else
    Result.FixedWidth := Width;
  Result.FixedHeight := Height;
end;

{ Whether an item takes part in its row's baseline alignment
  (align-self: baseline or first baseline). }
function AlignsToBaseline(Grid, Item: TLayoutBox): Boolean;
var
  Value: PCssComputedValue;
  Keyword: TCssKeyword;
  Index: Integer;
begin
  Value := Item.Style.Value(cpAlignSelf);
  Keyword := KeywordOf(Item.Style, cpAlignSelf);
  if KeywordIn(Keyword, [kwAuto, kwNormal]) then
  begin
    Value := Grid.Style.Value(cpAlignItems);
    Keyword := KeywordOf(Grid.Style, cpAlignItems);
  end;
  Result := Keyword = kwBaseline;
  { "first baseline" is read as first + baseline; "last baseline" is
    not aligned here. }
  if (Value^.Kind = cvValue) and (Value^.Data <> nil) then
    for Index := 0 to Value^.Data.Count - 1 do
      if Value^.Data.Items[Index].IsKeyword(kwLast) then
        Exit(False)
      else if Value^.Data.Items[Index].IsKeyword(kwBaseline) then
        Result := True;
end;

{ The space above each baseline-aligned item that lines its baseline up
  with the others starting in the same row (CSS Box Alignment 3 9.3, a
  baseline-sharing group per row); 0 for the rest. }
procedure BaselineShims(const State: TGridState; const Baselines: array of Single; var Shims: array of Single);
var
  Index, Other: Integer;
  Highest: Single;
begin
  for Index := 0 to High(Shims) do
  begin
    Shims[Index] := 0;
    if Baselines[Index] < 0 then
      Continue;
    Highest := Baselines[Index];
    for Other := 0 to High(Baselines) do
      if (Baselines[Other] >= 0) and (State.Items[Other].RowStart = State.Items[Index].RowStart) then
        Highest := Max(Highest, Baselines[Other]);
    Shims[Index] := Highest - Baselines[Index];
  end;
end;

const
  { Subgrids nested deeper than this are sized as grids of their own. }
  SubgridDepthLimit = 16;

procedure AddContribution(var List: TContributions; Start, Finish: Integer; MinSize, MaxSize: Single);
begin
  if List.Count >= Length(List.Starts) then
  begin
    SetLength(List.Starts, List.Count * 2 + 8);
    SetLength(List.Ends, Length(List.Starts));
    SetLength(List.MinSizes, Length(List.Starts));
    SetLength(List.MaxSizes, Length(List.Starts));
  end;
  List.Starts[List.Count] := Start;
  List.Ends[List.Count] := Finish;
  List.MinSizes[List.Count] := Max(0, MinSize);
  List.MaxSizes[List.Count] := Max(0, MaxSize);
  Inc(List.Count);
end;

procedure SizeTracksFor(var Tracks: TTrackArray; const List: TContributions; Available, Gap: Single;
  Stretch: Boolean; MinContent: Boolean = False);
begin
  SizeTracks(Tracks, Copy(List.Starts, 0, List.Count), Copy(List.Ends, 0, List.Count), Copy(List.MinSizes, 0,
    List.Count), Copy(List.MaxSizes, 0, List.Count), Available, Gap, Stretch, MinContent);
end;

{ A gap: the property's length; normal is the parent's gap in a
  subgridded axis (CSS Grid 2 9.4) and 0 otherwise. }
function GapOf(Box: TLayoutBox; Id: TCssPropertyId; Basis: Single; Subgridded: Boolean; ParentGap: Single): Single;
begin
  if not IsAutoValue(Box.Style, Id) then
    Result := LengthOf(Box.Style, Id, Basis)
  else if Subgridded then
    Result := ParentGap
  else
    Result := 0;
end;

{ A box's margin, border and padding at the start or end of an axis. }
function StartEdge(Box: TLayoutBox; IsRow: Boolean): Single;
begin
  if IsRow then
    Result := Box.Margin[sideTop] + Box.Border[sideTop] + Box.Padding[sideTop]
  else
    Result := Box.Margin[sideLeft] + Box.Border[sideLeft] + Box.Padding[sideLeft];
end;

function EndEdge(Box: TLayoutBox; IsRow: Boolean): Single;
begin
  if IsRow then
    Result := Box.Margin[sideBottom] + Box.Border[sideBottom] + Box.Padding[sideBottom]
  else
    Result := Box.Margin[sideRight] + Box.Border[sideRight] + Box.Padding[sideRight];
end;

{ The names of lines First to Last of a grid's explicit lines. }
function NamesOfLines(const Names: TGridLineNames; First, Last: Integer): TLineNameLists;
var
  Line: Integer;
begin
  Result := nil;
  if Last < First then
    Exit;
  SetLength(Result, Last - First + 1);
  for Line := First to Last do
    if (Line >= 0) and (Line <= High(Names)) then
      Result[Line - First] := Copy(Names[Line]);
end;

{ The tracks Parent gives a subgrid item along one axis: its tracks
  from the subgrid's content box, which starts after the subgrid's
  margin, border and padding. }
function TracksForSubgrid(const Parent: TGridState; const Item: TGridItem; IsRow: Boolean): TGivenTracks;
var
  Index, Start, Finish: Integer;
  Origin: Single;
begin
  Result := Default(TGivenTracks);
  if IsRow then
  begin
    Start := Item.RowStart;
    Finish := Min(Item.RowEnd, Length(Parent.Rows));
    Result.Gap := Parent.RowGap;
    Result.Names := NamesOfLines(Parent.Placement.RowNames, Start - Parent.Placement.LeadingRows,
      Finish - Parent.Placement.LeadingRows);
  end
  else
  begin
    Start := Item.ColumnStart;
    Finish := Min(Item.ColumnEnd, Length(Parent.Columns));
    Result.Gap := Parent.ColumnGap;
    Result.Names := NamesOfLines(Parent.Placement.ColumnNames, Start - Parent.Placement.LeadingColumns,
      Finish - Parent.Placement.LeadingColumns);
  end;
  if Finish <= Start then
    Exit;
  Result.Count := Finish - Start;
  SetLength(Result.Starts, Result.Count);
  SetLength(Result.Sizes, Result.Count);
  for Index := 0 to Result.Count - 1 do
    if IsRow then
    begin
      Origin := Parent.Rows[Start].Position + StartEdge(Item.Box, True);
      Result.Starts[Index] := Parent.Rows[Start + Index].Position - Origin;
      Result.Sizes[Index] := Parent.Rows[Start + Index].Base;
    end
    else
    begin
      Origin := Parent.Columns[Start].Position + StartEdge(Item.Box, False);
      Result.Starts[Index] := Parent.Columns[Start + Index].Position - Origin;
      Result.Sizes[Index] := Parent.Columns[Start + Index].Base;
    end;
end;

{ A subgrid's tracks from those its parent gave: a gap of its own
  moves the inner lines' edges by half the difference, and the first
  and last tracks end at its content box (its margin, border and padding
  come off them). ContentSize: the content box's size (negative: not
  known). }
procedure ApplyGivenTracks(var Tracks: TTrackArray; const Given: TGivenTracks; OwnGap, ContentSize: Single);
var
  Index: Integer;
  Start, Finish, Adjust: Single;
begin
  if Length(Tracks) <> Given.Count then
    SetLength(Tracks, Given.Count);
  Adjust := (OwnGap - Given.Gap) / 2;
  for Index := 0 to Given.Count - 1 do
  begin
    Start := Given.Starts[Index];
    Finish := Start + Given.Sizes[Index];
    if Index > 0 then
      Start := Start + Adjust
    else
      Start := Max(Start, 0);
    if Index < Given.Count - 1 then
      Finish := Finish - Adjust;
    { A gap wider than the track leaves nothing of it, in its middle. }
    if Finish < Start then
    begin
      Start := (Start + Finish) / 2;
      Finish := Start;
    end;
    if ContentSize >= 0 then
    begin
      Start := EnsureRange(Start, 0, ContentSize);
      Finish := EnsureRange(Finish, Start, ContentSize);
    end;
    Tracks[Index].Position := Start;
    Tracks[Index].Base := Finish - Start;
  end;
end;

{ A subgrid item's grid, built to measure: its spans from where Parent
  placed it, its gaps its own or Parent's, ContentWidth its content box's
  width (Indefinite when not known). }
procedure PrepareSubgrid(var Sub: TGridState; const Parent: TGridState; const Item: TGridItem; ContentWidth: Single);
begin
  Sub := Default(TGridState);
  Sub.Box := Item.Box;
  Sub.Input := Parent.Input;
  Sub.Measuring := True;
  Sub.ContentWidth := ContentWidth;
  if IsSubgridAxis(Item.Box, False) then
  begin
    Sub.SubgridColumnSpan := Item.ColumnEnd - Item.ColumnStart;
    Sub.ParentColumnNames := NamesOfLines(Parent.Placement.ColumnNames, Item.ColumnStart -
      Parent.Placement.LeadingColumns, Item.ColumnEnd - Parent.Placement.LeadingColumns);
  end;
  if IsSubgridAxis(Item.Box, True) then
  begin
    Sub.SubgridRowSpan := Item.RowEnd - Item.RowStart;
    Sub.ParentRowNames := NamesOfLines(Parent.Placement.RowNames, Item.RowStart - Parent.Placement.LeadingRows,
      Item.RowEnd - Parent.Placement.LeadingRows);
  end;
  Sub.ColumnGap := GapOf(Item.Box, cpColumnGap, ContentWidth, Sub.SubgridColumnSpan > 0, Parent.ColumnGap);
  Sub.RowGap := GapOf(Item.Box, cpRowGap, Indefinite, Sub.SubgridRowSpan > 0, Parent.RowGap);
  BuildGrid(Sub, ContentWidth, Indefinite);
end;

{ The column contributions of State's items, their lines moved by
  Offset. Inside a subgrid (LastLine its last line, else -1) an item at
  its first or last line adds the subgrid's margin, border and padding
  there (StartExtra, EndExtra, with those of the subgrids around it),
  one beside an inner line half the difference between the subgrid's gap
  and its parent's (GapExtra), as CSS Grid 2 9.3 has them. A subgrid
  item's own items take its place. Basis: what percentages of the
  items' edges are of (negative: intrinsic sizing, fixed margins only). }
procedure CollectColumnContributions(const State: TGridState; Offset, LastLine: Integer; StartExtra, EndExtra,
  GapExtra, Basis: Single; var List: TContributions; Depth: Integer);
var
  Index: Integer;
  Item: TGridItem;
  ItemBox: TLayoutBox;
  Before, After, MinWidth, MaxWidth, Margins: Single;
  Sub: TGridState;
begin
  for Index := 0 to High(State.Items) do
  begin
    Item := State.Items[Index];
    ItemBox := Item.Box;
    if Item.ColumnStart = 0 then
      Before := StartExtra
    else
      Before := GapExtra;
    if Item.ColumnEnd = LastLine then
      After := EndExtra
    else
      After := GapExtra;
    if (Depth < SubgridDepthLimit) and IsSubgridAxis(ItemBox, False) then
    begin
      ResolveBoxEdges(ItemBox, Max(Basis, 0));
      PrepareSubgrid(Sub, State, Item, Indefinite);
      CollectColumnContributions(Sub, Offset + Item.ColumnStart, Item.ColumnEnd - Item.ColumnStart,
        Before + StartEdge(ItemBox, False), After + EndEdge(ItemBox, False), (Sub.ColumnGap - State.ColumnGap) / 2,
        Basis, List, Depth + 1);
      { Its own edges, as an item there would need them (an empty
        subgrid too). }
      Margins := Before + After + StartEdge(ItemBox, False) + EndEdge(ItemBox, False);
      AddContribution(List, Offset + Item.ColumnStart, Offset + Item.ColumnEnd, Margins, Margins);
      Continue;
    end;
    if Basis >= 0 then
    begin
      ResolveBoxEdges(ItemBox, Basis);
      Margins := ItemBox.Margin[sideLeft] + ItemBox.Margin[sideRight];
    end
    else
      Margins := FixedHorizontalMargins(ItemBox);
    IntrinsicWidths(ItemBox, MinWidth, MaxWidth);
    AddContribution(List, Offset + Item.ColumnStart, Offset + Item.ColumnEnd, MinWidth + Margins + Before + After,
      MaxWidth + Margins + Before + After);
  end;
end;

{ State's own columns sized for its items in ContentWidth and placed. }
procedure SizeOwnColumns(var State: TGridState; ContentWidth: Single; Depth: Integer);
var
  List: TContributions;
begin
  List := Default(TContributions);
  CollectColumnContributions(State, 0, -1, 0, 0, 0, ContentWidth, List, Depth);
  SizeTracksFor(State.Columns, List, ContentWidth, State.ColumnGap,
    KeywordIn(KeywordOf(State.Box.Style, cpJustifyContent), [kwNormal, kwStretch]));
  PositionTracks(State.Columns, State.ColumnGap, ContentWidth, KeywordOf(State.Box.Style, cpJustifyContent));
end;

{ Whether an item is stretched to its area's width: justify-self
  stretch (or normal) and an auto width; a subgrid always is in a
  subgridded axis. }
function StretchesWidth(Grid, ItemBox: TLayoutBox): Boolean;
var
  JustifySelf: TCssKeyword;
begin
  if IsSubgridAxis(ItemBox, False) then
    Exit(True);
  JustifySelf := KeywordOf(ItemBox.Style, cpJustifySelf);
  if KeywordIn(JustifySelf, [kwAuto, kwNormal]) then
    JustifySelf := KeywordOf(Grid.Style, cpJustifyItems);
  Result := KeywordIn(JustifySelf, [kwNormal, kwStretch, kwAuto, kwLegacy]) and IsAutoValue(ItemBox.Style, cpWidth) and
    (ItemBox.Kind <> bkReplaced);
end;

{ A subgrid item's grid built to measure its rows: its columns its
  parent's (a column subgrid) or its own, sized in the width of its
  area. }
procedure PrepareMeasuredSubgrid(var Sub: TGridState; const Parent: TGridState; const Item: TGridItem;
  AreaWidth: Single; Depth: Integer);
var
  ItemBox: TLayoutBox;
  Width, ContentWidth: Single;
begin
  ItemBox := Item.Box;
  Width := Max(0, AreaWidth - ItemBox.Margin[sideLeft] - ItemBox.Margin[sideRight]);
  ContentWidth := Max(0, Width - HorizontalBorderPadding(ItemBox));
  PrepareSubgrid(Sub, Parent, Item, ContentWidth);
  Sub.Input := ItemInput(Parent, Width, -1, False, Indefinite);
  if Sub.SubgridColumnSpan > 0 then
    ApplyGivenTracks(Sub.Columns, TracksForSubgrid(Parent, Item, False), Sub.ColumnGap, ContentWidth)
  else
    SizeOwnColumns(Sub, ContentWidth, Depth);
end;

{ A column subgrid item is given its parent's columns before it is
  measured or laid out (and laid out again whatever it was given last). }
procedure GiveSubgridTracks(const State: TGridState; const Item: TGridItem; IsRow: Boolean);
begin
  if not IsSubgridAxis(Item.Box, IsRow) then
    Exit;
  GiveTracks(Item.Box, IsRow, TracksForSubgrid(State, Item, IsRow));
  Include(Item.Box.Flags, bfNeedsLayout);
end;

{ The row contributions of State's items (its columns sized and placed):
  each measured at its columns' width; the rest as
  CollectColumnContributions. }
procedure CollectRowContributions(const State: TGridState; Offset, LastLine: Integer; StartExtra, EndExtra,
  GapExtra: Single; var List: TContributions; Depth: Integer);
var
  Index: Integer;
  Item: TGridItem;
  ItemBox: TLayoutBox;
  Before, After, AreaWidth, Width, Height, Baseline, Margins: Single;
  Sub: TGridState;
  Stretch: Boolean;
begin
  for Index := 0 to High(State.Items) do
  begin
    Item := State.Items[Index];
    ItemBox := Item.Box;
    if Item.RowStart = 0 then
      Before := StartExtra
    else
      Before := GapExtra;
    if Item.RowEnd = LastLine then
      After := EndExtra
    else
      After := GapExtra;
    AreaWidth := TrackSpan(State.Columns, Item.ColumnStart, Item.ColumnEnd);
    ResolveBoxEdges(ItemBox, Max(State.ContentWidth, 0));
    if (Depth < SubgridDepthLimit) and IsSubgridAxis(ItemBox, True) then
    begin
      PrepareMeasuredSubgrid(Sub, State, Item, AreaWidth, Depth + 1);
      CollectRowContributions(Sub, Offset + Item.RowStart, Item.RowEnd - Item.RowStart,
        Before + StartEdge(ItemBox, True), After + EndEdge(ItemBox, True), (Sub.RowGap - State.RowGap) / 2, List,
        Depth + 1);
      Margins := Before + After + StartEdge(ItemBox, True) + EndEdge(ItemBox, True);
      AddContribution(List, Offset + Item.RowStart, Offset + Item.RowEnd, Margins, Margins);
      Continue;
    end;
    GiveSubgridTracks(State, Item, False);
    Stretch := StretchesWidth(State.Box, ItemBox);
    MeasureBox(ItemBox, ItemInput(State, Max(0, AreaWidth - ItemBox.Margin[sideLeft] - ItemBox.Margin[sideRight]),
      -1, not Stretch, Indefinite), Width, Height, Baseline);
    Margins := ItemBox.Margin[sideTop] + ItemBox.Margin[sideBottom] + Before + After;
    AddContribution(List, Offset + Item.RowStart, Offset + Item.RowEnd, Height + Margins, Height + Margins);
  end;
end;

procedure LayoutGridContainer(Box: TLayoutBox; const Input: TLayoutInput);
var
  State, Sub: TGridState;
  Count, Index: Integer;
  MinSizes: array of Single;
  ContentHeight, AreaWidth, AreaHeight, ItemWidth, ItemHeight, OffsetX, OffsetY, Free: Single;
  Item: ^TGridItem;
  ItemBox: TLayoutBox;
  JustifySelf, AlignSelf: TCssKeyword;
  StretchWidth, StretchHeight: Boolean;
  MeasuredWidth, MeasuredBaseline: Single;
  Baselines, Shims: array of Single;
  MeasuredHeights: array of Single;
  ItemInputs: array of TLayoutInput;
  RowSubgrid: array of Boolean;
  RowContributions: TContributions;
  GivenColumns, GivenRows: TGivenTracks;
  HasGivenColumns, HasGivenRows: Boolean;
begin
  ComputeUsedWidth(Box, Input);
  Box.FirstBaseline := -1;
  Box.LastBaseline := -1;
  State := Default(TGridState);
  State.Box := Box;
  State.Input := Input;
  State.ContentWidth := Box.ContentWidth;
  ContentHeight := DefiniteContentHeight(Box, Input);
  { A subgrid takes the tracks its parent gave it. }
  HasGivenColumns := IsSubgridAxis(Box, False) and FindGivenTracks(Box, False, GivenColumns) and
    (GivenColumns.Count > 0);
  HasGivenRows := IsSubgridAxis(Box, True) and FindGivenTracks(Box, True, GivenRows) and (GivenRows.Count > 0);
  if HasGivenColumns then
  begin
    State.SubgridColumnSpan := GivenColumns.Count;
    State.ParentColumnNames := GivenColumns.Names;
  end;
  if HasGivenRows then
  begin
    State.SubgridRowSpan := GivenRows.Count;
    State.ParentRowNames := GivenRows.Names;
  end;
  State.ColumnGap := GapOf(Box, cpColumnGap, Box.ContentWidth, HasGivenColumns, GivenColumns.Gap);
  State.RowGap := GapOf(Box, cpRowGap, Max(ContentHeight, 0), HasGivenRows, GivenRows.Gap);
  BuildGrid(State, Box.ContentWidth, ContentHeight);
  Count := Length(State.Items);
  SetLength(MinSizes, Count);
  SetLength(MeasuredHeights, Count);
  SetLength(ItemInputs, Count);
  SetLength(Baselines, Count);
  SetLength(Shims, Count);
  SetLength(RowSubgrid, Count);
  { Columns: the parent's, else from the items' min/max-content widths
    (a subgrid item's own items among them). }
  if HasGivenColumns then
    ApplyGivenTracks(State.Columns, GivenColumns, State.ColumnGap, Box.ContentWidth)
  else
    SizeOwnColumns(State, Box.ContentWidth, 0);
  { Rows from the items laid out at their column widths (a row subgrid's
    own items in its place). }
  RowContributions := Default(TContributions);
  for Index := 0 to Count - 1 do
  begin
    Item := @State.Items[Index];
    AreaWidth := TrackSpan(State.Columns, Item^.ColumnStart, Item^.ColumnEnd);
    ItemBox := Item^.Box;
    Baselines[Index] := -1;
    MeasuredHeights[Index] := -1;
    ResolveBoxEdges(ItemBox, Box.ContentWidth);
    RowSubgrid[Index] := IsSubgridAxis(ItemBox, True);
    if RowSubgrid[Index] then
    begin
      PrepareMeasuredSubgrid(Sub, State, Item^, AreaWidth, 1);
      CollectRowContributions(Sub, Item^.RowStart, Item^.RowEnd - Item^.RowStart, StartEdge(ItemBox, True),
        EndEdge(ItemBox, True), (Sub.RowGap - State.RowGap) / 2, RowContributions, 1);
      Free := StartEdge(ItemBox, True) + EndEdge(ItemBox, True);
      AddContribution(RowContributions, Item^.RowStart, Item^.RowEnd, Free, Free);
      Continue;
    end;
    GiveSubgridTracks(State, Item^, False);
    StretchWidth := StretchesWidth(Box, ItemBox);
    ItemInputs[Index] := ItemInput(State, Max(0, AreaWidth - ItemBox.Margin[sideLeft] - ItemBox.Margin[sideRight]),
      -1, not StretchWidth, ContentHeight);
    MeasureBox(ItemBox, ItemInputs[Index], MeasuredWidth, MeasuredHeights[Index], MeasuredBaseline);
    MinSizes[Index] := MeasuredHeights[Index] + ItemBox.Margin[sideTop] + ItemBox.Margin[sideBottom];
    if AlignsToBaseline(Box, ItemBox) then
    begin
      { No baseline: the bottom of its border box (synthesized). }
      if MeasuredBaseline < 0 then
        MeasuredBaseline := MeasuredHeights[Index];
      Baselines[Index] := ItemBox.Margin[sideTop] + MeasuredBaseline;
    end;
  end;
  BaselineShims(State, Baselines, Shims);
  for Index := 0 to Count - 1 do
    if not RowSubgrid[Index] then
      AddContribution(RowContributions, State.Items[Index].RowStart, State.Items[Index].RowEnd,
        MinSizes[Index] + Shims[Index], MinSizes[Index] + Shims[Index]);
  if HasGivenRows then
  begin
    { The parent's rows; the height it gave (a subgrid is stretched). }
    Free := GivenRows.Starts[GivenRows.Count - 1] + GivenRows.Sizes[GivenRows.Count - 1] - EndEdge(Box, True);
    ComputeUsedHeight(Box, Input, Max(0, Free));
    ApplyGivenTracks(State.Rows, GivenRows, State.RowGap, Box.ContentHeight);
  end
  else
  begin
    SizeTracksFor(State.Rows, RowContributions, ContentHeight, State.RowGap,
      KeywordIn(KeywordOf(Box.Style, cpAlignContent), [kwNormal, kwStretch]));
    { The container's height, then the rows' positions in it. }
    ComputeUsedHeight(Box, Input, TracksTotal(State.Rows, State.RowGap));
    PositionTracks(State.Rows, State.RowGap, Box.ContentHeight, KeywordOf(Box.Style, cpAlignContent));
  end;
  { Items in their areas. }
  for Index := 0 to Count - 1 do
  begin
    Item := @State.Items[Index];
    ItemBox := Item^.Box;
    AreaWidth := TrackSpan(State.Columns, Item^.ColumnStart, Item^.ColumnEnd);
    AreaHeight := TrackSpan(State.Rows, Item^.RowStart, Item^.RowEnd);
    JustifySelf := KeywordOf(ItemBox.Style, cpJustifySelf);
    if KeywordIn(JustifySelf, [kwAuto, kwNormal]) then
      JustifySelf := KeywordOf(Box.Style, cpJustifyItems);
    AlignSelf := KeywordOf(ItemBox.Style, cpAlignSelf);
    if KeywordIn(AlignSelf, [kwAuto, kwNormal]) then
      AlignSelf := KeywordOf(Box.Style, cpAlignItems);
    StretchWidth := StretchesWidth(Box, ItemBox);
    StretchHeight := (KeywordIn(AlignSelf, [kwNormal, kwStretch, kwAuto]) and IsAutoValue(ItemBox.Style, cpHeight) and
      (ItemBox.Kind <> bkReplaced)) or RowSubgrid[Index];
    ItemWidth := Max(0, AreaWidth - ItemBox.Margin[sideLeft] - ItemBox.Margin[sideRight]);
    ItemHeight := -1;
    if StretchHeight then
      ItemHeight := Max(0, AreaHeight - ItemBox.Margin[sideTop] - ItemBox.Margin[sideBottom]);
    GiveSubgridTracks(State, Item^, False);
    GiveSubgridTracks(State, Item^, True);
    { Laid out at its stretched height, else as measured (skipped when
      it was laid out so last). }
    if RowSubgrid[Index] or (StretchHeight and (Abs(ItemHeight - MeasuredHeights[Index]) > 0.01)) then
      LayoutBox(ItemBox, ItemInput(State, ItemWidth, ItemHeight, not StretchWidth, ContentHeight))
    else
      LayoutBox(ItemBox, ItemInputs[Index]);
    if IsSubgridAxis(ItemBox, False) or RowSubgrid[Index] then
      ForgetGivenTracks(ItemBox);
    OffsetX := 0;
    Free := AreaWidth - ItemBox.MarginBoxWidth;
    if (Free > 0) and not IsSubgridAxis(ItemBox, False) then
      case JustifySelf of
        kwCenter: OffsetX := Free / 2;
        kwEnd, kwFlexEnd, kwSelfEnd, kwRight: OffsetX := Free;
      end;
    OffsetY := 0;
    Free := AreaHeight - ItemBox.MarginBoxHeight;
    if (Free > 0) and not RowSubgrid[Index] then
      if Baselines[Index] >= 0 then
        OffsetY := Shims[Index]
      else
      case AlignSelf of
        kwCenter: OffsetY := Free / 2;
        kwEnd, kwFlexEnd, kwSelfEnd: OffsetY := Free;
      end;
    ItemBox.X := Box.ContentLeft + State.Columns[Item^.ColumnStart].Position + OffsetX + ItemBox.Margin[sideLeft];
    ItemBox.Y := Box.ContentTop + State.Rows[Item^.RowStart].Position + OffsetY + ItemBox.Margin[sideTop];
    { A subgrid's area starts at its parent's line, before its margin,
      border and padding (ApplyGivenTracks keeps its first track off
      them). }
    if IsSubgridAxis(ItemBox, False) and (Item^.ColumnStart < Length(State.Columns)) then
      ItemBox.X := Box.ContentLeft + State.Columns[Item^.ColumnStart].Position + ItemBox.Margin[sideLeft];
    if RowSubgrid[Index] and (Item^.RowStart < Length(State.Rows)) then
      ItemBox.Y := Box.ContentTop + State.Rows[Item^.RowStart].Position + ItemBox.Margin[sideTop];
    if (Box.FirstBaseline < 0) and (ItemBox.FirstBaseline >= 0) and (Item^.RowStart = 0) then
      Box.FirstBaseline := ItemBox.Y + ItemBox.FirstBaseline;
  end;
  if (Box.FirstBaseline < 0) and (Count > 0) then
    Box.FirstBaseline := State.Items[0].Box.Y + State.Items[0].Box.Height;
  Box.LastBaseline := Box.FirstBaseline;
  Box.TopPositive := Max(Box.Margin[sideTop], 0);
  Box.TopNegative := Min(Box.Margin[sideTop], 0);
  Box.BottomPositive := Max(Box.Margin[sideBottom], 0);
  Box.BottomNegative := Min(Box.Margin[sideBottom], 0);
  Box.CollapsesThrough := False;
end;

procedure GridIntrinsicWidths(Box: TLayoutBox; out MinWidth, MaxWidth: Single);
var
  State: TGridState;
  MaxColumns: TTrackArray;
  List: TContributions;
begin
  State := Default(TGridState);
  State.Box := Box;
  State.Measuring := True;
  State.ContentWidth := Indefinite;
  if IsAutoValue(Box.Style, cpColumnGap) then
    State.ColumnGap := 0
  else
    State.ColumnGap := LengthOf(Box.Style, cpColumnGap, Indefinite);
  BuildGrid(State, Indefinite, Indefinite);
  List := Default(TContributions);
  CollectColumnContributions(State, 0, -1, 0, 0, 0, Indefinite, List, 0);
  MaxColumns := Copy(State.Columns);
  SizeTracksFor(State.Columns, List, Indefinite, State.ColumnGap, False, True);
  SizeTracksFor(MaxColumns, List, Indefinite, State.ColumnGap, False, False);
  MinWidth := TracksTotal(State.Columns, State.ColumnGap);
  MaxWidth := Max(MinWidth, TracksTotal(MaxColumns, State.ColumnGap));
end;

end.
