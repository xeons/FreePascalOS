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
}

{
  ControlsTest: libcontrols' layout arithmetic, on the host.

    ControlsTest

  Anchors, docking with margins and padding, size constraints and
  placing in a cell (Controls.LayoutRules), flowing with and without
  wrapping in every direction (Controls.FlowArrangement), table tracks
  sized absolutely, automatically and by percent, with spans, and free
  cells found as the table grows (Controls.TableArrangement), and split
  containers' minimum sizes and fixed panels, scrolling panels' bars
  and scroll boxes' content (Controls.SplitRules), pages anchored in a
  design size shown larger, and list views' spring columns
  (Controls.ListViewLayout). Then what the controls give a toolkit laid
  over them: the Tab order (Controls.TabOrdering), scroll ranges and
  actions (Controls.ScrollInfo), what edit boxes let through
  (Controls.TextFilters), and from libwindowing frames, title buttons,
  border styles, size limits and displays (Windowing.WindowGeometry)
  and click counting and the caret's blink (Windowing.InputMetrics);
  turned and mirrored controls and tabs at a side
  (Controls.Orientation), right-to-left text in visual order
  (Controls.BidiText), MDI children tiled, cascaded and lined up
  (Controls.MdiArrangement), file dialogs' filter lists and quoted
  names (Controls.FileNames), where menus go on the screen and how far a
  long one scrolls (Controls.MenuPlacement), and fades' levels
  (Controls.FadeLevels).
  Every check prints a line; the exit code is 1 if any failed.

  This is a host tool, built with the normal Free Pascal runtime library.
}
program ControlsTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Drawing.Rectangles,
  Windowing.Protocol,
  Windowing.WindowGeometry,
  Windowing.InputMetrics,
  Controls.TabOrdering,
  Controls.ScrollInfo,
  Controls.TextFilters,
  Controls.Orientation,
  Controls.BidiText,
  Controls.MdiArrangement,
  Controls.FileNames,
  Controls.MenuPlacement,
  Controls.FadeLevels,
  Controls.LayoutRules,
  Controls.FlowArrangement,
  Controls.TableArrangement,
  Controls.SplitRules,
  Controls.ListViewLayout;

var
  Checks: LongInt = 0;
  Failures: LongInt = 0;

procedure Check(const Name: string; Passed: Boolean);
begin
  Inc(Checks);
  if Passed then
    WriteLn('[controls] pass: ', Name)
  else
  begin
    WriteLn('[controls] FAIL: ', Name);
    Inc(Failures);
  end;
end;

function RectangleText(const Rectangle: TRectangle): string;
begin
  Result := Format('(%d,%d %dx%d)', [Rectangle.Left, Rectangle.Top, RectangleWidth(Rectangle),
    RectangleHeight(Rectangle)]);
end;

procedure CheckRectangle(const Name: string; const Got: TRectangle; Left, Top, Width, Height: LongInt);
var
  Expected: TRectangle;
begin
  Expected := MakeRectangle(Left, Top, Width, Height);
  if not RectanglesAreEqual(Got, Expected) then
    WriteLn('[controls]   got ', RectangleText(Got), ', expected ', RectangleText(Expected));
  Check(Name, RectanglesAreEqual(Got, Expected));
end;

procedure CheckNumber(const Name: string; Got, Expected: LongInt);
begin
  if Got <> Expected then
    WriteLn('[controls]   got ', Got, ', expected ', Expected);
  Check(Name, Got = Expected);
end;

function NoConstraints: TSizeConstraints;
begin
  Result := MakeConstraints(0, 0, 0, 0);
end;

procedure TestAnchors;
var
  Placed: TRectangle;
begin
  { Placed 10,10 50x20 when the client area was 200x100; now 300x150. }
  Placed := MakeRectangle(10, 10, 50, 20);
  CheckRectangle('anchors: left and top keep the place', AnchoredRectangle([akLeft, akTop], Placed, 200, 100, 300, 150,
    NoConstraints), 10, 10, 50, 20);
  CheckRectangle('anchors: right and bottom keep the distances to those edges',
    AnchoredRectangle([akRight, akBottom], Placed, 200, 100, 300, 150, NoConstraints), 110, 60, 50, 20);
  CheckRectangle('anchors: left and right stretch', AnchoredRectangle([akLeft, akTop, akRight], Placed, 200, 100, 300,
    150, NoConstraints), 10, 10, 150, 20);
  CheckRectangle('anchors: all four stretch both ways', AnchoredRectangle([akLeft, akTop, akRight, akBottom], Placed,
    200, 100, 300, 150, NoConstraints), 10, 10, 150, 70);
  CheckRectangle('anchors: neither left nor right keeps the middle at its share',
    AnchoredRectangle([akTop], MakeRectangle(75, 10, 50, 20), 200, 100, 300, 150, NoConstraints), 125, 10, 50, 20);
  CheckRectangle('anchors: neither, at the same size, stays put',
    AnchoredRectangle([], MakeRectangle(33, 17, 51, 21), 200, 100, 200, 100, NoConstraints), 33, 17, 51, 21);
  CheckRectangle('anchors: stretching stops at the maximum width',
    AnchoredRectangle([akLeft, akTop, akRight], Placed, 200, 100, 300, 150, MakeConstraints(0, 0, 80, 0)),
    10, 10, 80, 20);
  CheckRectangle('anchors: a minimum width grows a right-anchored control to the left',
    AnchoredRectangle([akRight, akTop], Placed, 200, 100, 300, 150, MakeConstraints(60, 0, 0, 0)), 100, 10, 60, 20);
  CheckRectangle('anchors: shrinking past nothing leaves an empty control',
    AnchoredRectangle([akLeft, akTop, akRight], Placed, 200, 100, 100, 100, NoConstraints), 10, 10, 0, 20);
  CheckRectangle('anchors: shrinking stops at the minimum width',
    AnchoredRectangle([akLeft, akTop, akRight], Placed, 200, 100, 100, 100, MakeConstraints(30, 0, 0, 0)),
    10, 10, 30, 20);
end;

procedure TestConstraints;
begin
  CheckNumber('constraints: below the minimum', ConstrainExtent(5, 10, 0), 10);
  CheckNumber('constraints: above the maximum', ConstrainExtent(500, 0, 100), 100);
  CheckNumber('constraints: a maximum of 0 is none', ConstrainExtent(500, 0, 0), 500);
  CheckNumber('constraints: never below nothing', ConstrainExtent(-3, 0, 0), 0);
  CheckNumber('constraints: the minimum wins over a smaller maximum', ConstrainExtent(50, 40, 30), 40);
end;

procedure TestDocking;
var
  Remaining: TRectangle;
  Placed: TRectangle;
begin
  Remaining := MakeRectangle(0, 0, 200, 100);
  Placed := DockRectangle(AlignTop, Remaining, MakeSpacing(2, 3, 4, 5), MakeSize(0, 20), NoConstraints);
  CheckRectangle('docking: top, its margins kept clear', Placed, 2, 3, 194, 20);
  CheckRectangle('docking: top takes its strip and margins', Remaining, 0, 28, 200, 72);
  Placed := DockRectangle(AlignBottom, Remaining, UniformSpacing(1), MakeSize(0, 10), NoConstraints);
  CheckRectangle('docking: bottom', Placed, 1, 89, 198, 10);
  CheckRectangle('docking: bottom takes its strip', Remaining, 0, 28, 200, 60);
  Placed := DockRectangle(AlignLeft, Remaining, MakeSpacing(0, 0, 3, 0), MakeSize(40, 0), NoConstraints);
  CheckRectangle('docking: left', Placed, 0, 28, 40, 60);
  Placed := DockRectangle(AlignRight, Remaining, UniformSpacing(0), MakeSize(30, 0), MakeConstraints(50, 0, 0, 20));
  CheckRectangle('docking: right, its minimum width and maximum height kept', Placed, 150, 28, 50, 20);
  CheckRectangle('docking: what is left after the sides', Remaining, 43, 28, 107, 60);
  Placed := DockRectangle(AlignClient, Remaining, UniformSpacing(4), MakeSize(0, 0), NoConstraints);
  CheckRectangle('docking: the client area, inside its margins', Placed, 47, 32, 99, 52);
  CheckRectangle('docking: the client area leaves what is left', Remaining, 43, 28, 107, 60);
  Remaining := MakeRectangle(0, 0, 100, 30);
  DockRectangle(AlignTop, Remaining, UniformSpacing(0), MakeSize(0, 50), NoConstraints);
  CheckRectangle('docking: a strip larger than what is left leaves nothing', Remaining, 0, 30, 100, 0);
  CheckRectangle('padding: the client area inside it', DeflateBySpacing(MakeRectangle(10, 10, 100, 50),
    MakeSpacing(5, 6, 7, 8)), 15, 16, 88, 36);
  CheckRectangle('padding: more than the size leaves nothing', DeflateBySpacing(MakeRectangle(0, 0, 10, 10),
    UniformSpacing(8)), 8, 8, 0, 0);
end;

procedure TestCells;
var
  Cell: TRectangle;
begin
  Cell := MakeRectangle(0, 0, 100, 40);
  CheckRectangle('cell: no anchors centre it', PlaceInCell(Cell, MakeSize(30, 20), UniformSpacing(2), [], False,
    NoConstraints), 35, 10, 30, 20);
  CheckRectangle('cell: left and top', PlaceInCell(Cell, MakeSize(30, 20), UniformSpacing(2), [akLeft, akTop], False,
    NoConstraints), 2, 2, 30, 20);
  CheckRectangle('cell: right and bottom', PlaceInCell(Cell, MakeSize(30, 20), UniformSpacing(2), [akRight, akBottom],
    False, NoConstraints), 68, 18, 30, 20);
  CheckRectangle('cell: left and right stretch across', PlaceInCell(Cell, MakeSize(30, 20), UniformSpacing(2),
    [akLeft, akRight], False, NoConstraints), 2, 10, 96, 20);
  CheckRectangle('cell: filled, inside its margins', PlaceInCell(Cell, MakeSize(30, 20), UniformSpacing(2), [], True,
    NoConstraints), 2, 2, 96, 36);
  CheckRectangle('cell: filled, up to its maximum size', PlaceInCell(Cell, MakeSize(30, 20), UniformSpacing(2), [],
    True, MakeConstraints(0, 0, 50, 0)), 2, 2, 50, 36);
end;

function ThreeItems(Width, Height, Margin: LongInt): TFlowItems;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, 3);
  for Index := 0 to 2 do
    Result[Index] := MakeFlowItem(Width, Height, UniformSpacing(Margin));
end;

procedure TestFlow;
var
  Places: TRectangles;
  Size: TSize;
begin
  Places := ArrangeFlow(ThreeItems(40, 20, 0), MakeRectangle(0, 0, 100, 100), FlowLeftToRight, True);
  CheckRectangle('flow: left to right, first', Places[0], 0, 0, 40, 20);
  CheckRectangle('flow: left to right, second beside it', Places[1], 40, 0, 40, 20);
  CheckRectangle('flow: left to right, third wraps to a new row', Places[2], 0, 20, 40, 20);
  Places := ArrangeFlow(ThreeItems(40, 20, 0), MakeRectangle(10, 5, 100, 100), FlowLeftToRight, False);
  CheckRectangle('flow: without wrapping, past the edge', Places[2], 90, 5, 40, 20);
  Places := ArrangeFlow(ThreeItems(40, 20, 5), MakeRectangle(0, 0, 100, 100), FlowLeftToRight, True);
  CheckRectangle('flow: margins, first', Places[0], 5, 5, 40, 20);
  CheckRectangle('flow: margins, second', Places[1], 55, 5, 40, 20);
  CheckRectangle('flow: margins, wrapped below the row and its margins', Places[2], 5, 35, 40, 20);
  Places := ArrangeFlow(ThreeItems(40, 20, 0), MakeRectangle(0, 0, 100, 100), FlowRightToLeft, True);
  CheckRectangle('flow: right to left, first at the right', Places[0], 60, 0, 40, 20);
  CheckRectangle('flow: right to left, second', Places[1], 20, 0, 40, 20);
  CheckRectangle('flow: right to left, wrapped', Places[2], 60, 20, 40, 20);
  Places := ArrangeFlow(ThreeItems(40, 20, 0), MakeRectangle(0, 0, 100, 50), FlowTopDown, True);
  CheckRectangle('flow: top down, second below', Places[1], 0, 20, 40, 20);
  CheckRectangle('flow: top down, wraps to a new column', Places[2], 40, 0, 40, 20);
  Places := ArrangeFlow(ThreeItems(40, 20, 0), MakeRectangle(0, 0, 100, 50), FlowBottomUp, True);
  CheckRectangle('flow: bottom up, first at the bottom', Places[0], 0, 30, 40, 20);
  CheckRectangle('flow: bottom up, wrapped', Places[2], 40, 30, 40, 20);
  Size := FlowContentSize(ThreeItems(40, 20, 0), FlowLeftToRight, True, 100);
  CheckRectangle('flow: content size, wrapped', MakeRectangle(0, 0, Size.cx, Size.cy), 0, 0, 80, 40);
  Size := FlowContentSize(ThreeItems(40, 20, 0), FlowLeftToRight, False, 100);
  CheckRectangle('flow: content size, one row', MakeRectangle(0, 0, Size.cx, Size.cy), 0, 0, 120, 20);
  Size := FlowContentSize(ThreeItems(40, 20, 2), FlowTopDown, False, 0);
  CheckRectangle('flow: content size, one column with margins', MakeRectangle(0, 0, Size.cx, Size.cy), 0, 0, 44, 72);
end;

function Styles(const Sizings: array of TTrackSizing; const Values: array of LongInt): TTrackStyles;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Sizings));
  for Index := 0 to High(Sizings) do
    Result[Index] := MakeTrackStyle(Sizings[Index], Values[Index]);
end;

procedure AddSpan(var Spans: TTrackSpans; First, Count, Extent: LongInt);
begin
  SetLength(Spans, Length(Spans) + 1);
  Spans[High(Spans)] := MakeTrackSpan(First, Count, Extent);
end;

procedure TestTableTracks;
var
  Columns: TTrackStyles;
  Spans: TTrackSpans;
  Sizes: TTrackSizes;
  Offsets: TTrackSizes;
  RowOffsets: TTrackSizes;
begin
  Columns := Styles([TrackAbsolute, TrackAutoSize, TrackPercent, TrackPercent], [50, 0, 1, 3]);
  Spans := nil;
  AddSpan(Spans, 1, 1, 30);
  AddSpan(Spans, 1, 1, 45);
  AddSpan(Spans, 2, 1, 30);
  AddSpan(Spans, 3, 1, 30);
  Sizes := MeasureTracks(Columns, Spans, 300);
  CheckNumber('table: an absolute column', Sizes[0], 50);
  CheckNumber('table: an automatic column takes its largest item', Sizes[1], 45);
  CheckNumber('table: a percent column takes its share of the rest', Sizes[2], 51);
  CheckNumber('table: the last percent column takes what rounding left', Sizes[3], 154);
  CheckNumber('table: content extent keeps every share large enough', TracksContentExtent(Columns, Spans), 215);
  Sizes := MeasureTracks(Columns, Spans, 60);
  CheckNumber('table: no room left, percent columns get nothing', Sizes[2] + Sizes[3], 0);
  Columns := Styles([TrackAutoSize, TrackAutoSize, TrackAbsolute], [0, 0, 10]);
  Spans := nil;
  AddSpan(Spans, 0, 1, 20);
  AddSpan(Spans, 1, 1, 10);
  AddSpan(Spans, 0, 3, 70);
  Sizes := MeasureTracks(Columns, Spans, 0);
  CheckNumber('table: a spanning item widens the automatic columns, first', Sizes[0], 35);
  CheckNumber('table: a spanning item widens the automatic columns, last', Sizes[1], 25);
  CheckNumber('table: a spanning item leaves absolute columns alone', Sizes[2], 10);
  Spans := nil;
  AddSpan(Spans, 0, 1, 40);
  AddSpan(Spans, 0, 2, 150);
  CheckNumber('table: a spanning item over a percent column leaves the automatic one alone',
    MeasureTracks(Styles([TrackAutoSize, TrackPercent], [0, 100]), Spans, 300)[0], 40);
  CheckNumber('table: ... but counts in the content extent',
    TracksContentExtent(Styles([TrackAutoSize, TrackPercent], [0, 100]), Spans), 150);
  Offsets := TrackOffsets(5, Sizes);
  CheckNumber('table: offsets end after the last column', Offsets[3], 75);
  RowOffsets := TrackOffsets(0, MeasureTracks(Styles([TrackAbsolute, TrackAbsolute], [20, 30]), nil, 0));
  CheckRectangle('table: a cell spanning two columns and two rows', CellRectangle(Offsets, RowOffsets, 1, 0, 2, 2),
    40, 0, 35, 50);
  CheckRectangle('table: a span past the table is clipped', CellRectangle(Offsets, RowOffsets, 2, 1, 5, 5),
    65, 20, 10, 30);
end;

function Placement(Column, Row, ColumnSpan, RowSpan: LongInt; Fixed: Boolean): TCellPlacement;
begin
  Result.Column := Column;
  Result.Row := Row;
  Result.ColumnSpan := ColumnSpan;
  Result.RowSpan := RowSpan;
  Result.Fixed := Fixed;
end;

procedure TestTableCells;
var
  Cells: TCellPlacements;
  Index: LongInt;
  Columns: LongInt;
  Rows: LongInt;
begin
  Cells := nil;
  SetLength(Cells, 5);
  for Index := 0 to 4 do
    Cells[Index] := Placement(-1, -1, 1, 1, False);
  Columns := 2;
  Rows := 0;
  AssignFreeCells(Cells, Columns, Rows, GrowAddRows);
  CheckNumber('table cells: rows added as needed', Rows, 3);
  Check('table cells: row by row', (Cells[1].Column = 1) and (Cells[1].Row = 0) and (Cells[2].Column = 0) and
    (Cells[2].Row = 1) and (Cells[4].Column = 0) and (Cells[4].Row = 2));
  SetLength(Cells, 3);
  Cells[0] := Placement(-1, -1, 1, 1, False);
  Cells[1] := Placement(0, 0, 2, 1, True);
  Cells[2] := Placement(-1, -1, 1, 1, False);
  Columns := 2;
  Rows := 2;
  AssignFreeCells(Cells, Columns, Rows, GrowAddRows);
  Check('table cells: a fixed spanning cell is left to its owner',
    (Cells[0].Row = 1) and (Cells[0].Column = 0) and (Cells[2].Row = 1) and (Cells[2].Column = 1) and (Rows = 2));
  Cells[0] := Placement(-1, -1, 1, 1, False);
  Cells[1] := Placement(-1, -1, 1, 1, False);
  Cells[2] := Placement(-1, -1, 1, 1, False);
  Columns := 2;
  Rows := 1;
  AssignFreeCells(Cells, Columns, Rows, GrowFixedSize);
  Check('table cells: a full table of fixed size leaves the item out', (Cells[2].Column = -1) and (Rows = 1));
  Cells[2] := Placement(-1, -1, 1, 1, False);
  Columns := 2;
  Rows := 1;
  AssignFreeCells(Cells, Columns, Rows, GrowAddColumns);
  Check('table cells: columns added as needed', (Columns = 3) and (Cells[2].Column = 2) and (Cells[2].Row = 0));
  Cells[0] := Placement(-1, -1, 2, 1, False);
  Cells[1] := Placement(-1, -1, 1, 1, False);
  Cells[2] := Placement(-1, -1, 2, 1, False);
  Columns := 2;
  Rows := 0;
  AssignFreeCells(Cells, Columns, Rows, GrowAddRows);
  Check('table cells: spans take whole rows', (Cells[0].Row = 0) and (Cells[1].Row = 1) and (Cells[2].Row = 2) and
    (Rows = 3));
end;

function ReflowItem(Top, Bottom, Grow: LongInt; AnchoredTop, AnchoredBottom: Boolean): TReflowItem;
begin
  Result.Top := Top;
  Result.Bottom := Bottom;
  Result.Grow := Grow;
  Result.AnchoredTop := AnchoredTop;
  Result.AnchoredBottom := AnchoredBottom;
end;

function MoveIs(const Move: TReflowMove; Top, Bottom: LongInt): Boolean;
begin
  Result := (Move.Top = Top) and (Move.Bottom = Bottom);
end;

{ Rows whose wrapped values make room. }
procedure TestReflow;
var
  Moves: TReflowMoves;
  Extra: LongInt;
begin
  { A caption and its value on one row (the value wraps onto one more
    row), the next row, a list stretched to the bottom and a button kept
    to the bottom. }
  Moves := ReflowMoves([ReflowItem(10, 27, 0, True, False), ReflowItem(10, 27, 17, True, False),
    ReflowItem(30, 47, 0, True, False), ReflowItem(50, 280, 0, True, True), ReflowItem(300, 324, 0, False, True)],
    Extra);
  Check('reflow: the caption beside a wrapped value stays', MoveIs(Moves[0], 0, 0));
  Check('reflow: the wrapped value grows downwards', MoveIs(Moves[1], 0, 17));
  Check('reflow: the row below moves down', MoveIs(Moves[2], 17, 17));
  Check('reflow: a list stretched to the bottom gives up the height', MoveIs(Moves[3], 17, 0));
  Check('reflow: what keeps to the bottom stays', MoveIs(Moves[4], 0, 0));
  CheckNumber('reflow: the whole is taller by the growth', Extra, 17);
  { Two that grow: what is below both moves by both. }
  Moves := ReflowMoves([ReflowItem(10, 27, 17, True, False), ReflowItem(30, 47, 34, True, False),
    ReflowItem(50, 67, 0, True, False)], Extra);
  Check('reflow: one under a grown one moves, and grows itself', MoveIs(Moves[1], 17, 51));
  Check('reflow: below both, moved by both', MoveIs(Moves[2], 51, 51));
  CheckNumber('reflow: taller by both', Extra, 51);
  { A status line kept to the bottom grows upwards: the row kept to the
    bottom above it moves up, the list stretched above gives up height. }
  Moves := ReflowMoves([ReflowItem(28, 200, 0, True, True), ReflowItem(206, 230, 0, False, True),
    ReflowItem(240, 257, 17, False, True)], Extra);
  Check('reflow: kept to the bottom, grown upwards', MoveIs(Moves[2], -17, 0));
  Check('reflow: the row above it moves up', MoveIs(Moves[1], -17, -17));
  Check('reflow: the stretched list above gives up height at its foot', MoveIs(Moves[0], 0, -17));
  CheckNumber('reflow: upward growth leaves the whole as tall', Extra, 0);
  Moves := ReflowMoves([ReflowItem(10, 27, 0, True, False), ReflowItem(30, 47, 0, True, False)], Extra);
  Check('reflow: nothing grown, nothing moves', MoveIs(Moves[0], 0, 0) and MoveIs(Moves[1], 0, 0) and (Extra = 0));
end;

{ A list view's spring column. }
procedure TestSpringColumns;
var
  Widths: TColumnWidths;
begin
  Widths := SpringColumnWidths([50, 100, 40], 1, 300);
  Check('spring column: takes the width left over', (Widths[0] = 50) and (Widths[1] = 210) and (Widths[2] = 40));
  Widths := SpringColumnWidths([50, 100, 40], 1, 120);
  Check('spring column: never narrower than its own width', (Widths[0] = 50) and (Widths[1] = 100) and
    (Widths[2] = 40));
  Widths := SpringColumnWidths([50, 100, 40], 2, 190);
  Check('spring column: exactly filled, unchanged', Widths[2] = 40);
  Widths := SpringColumnWidths([50, 100, 40], -1, 500);
  Check('spring column: none, the widths as they are', (Widths[0] = 50) and (Widths[1] = 100) and (Widths[2] = 40));
  Widths := SpringColumnWidths([50, 100], 5, 500);
  Check('spring column: one past the columns is none', (Length(Widths) = 2) and (Widths[1] = 100));
end;

{ A scroll box (only up and down) and a page made for a design size. }
procedure TestVerticalScrolling;
var
  Vertical: Boolean;
  ViewWidth: LongInt;
  LaidOutHeight: LongInt;
  Page: TRectangle;
begin
  VerticalScrollLayout(300, 400, 500, 16, Vertical, ViewWidth, LaidOutHeight);
  Check('scroll box: content that fits needs no bar', not Vertical);
  CheckNumber('scroll box: content that fits takes the whole width', ViewWidth, 400);
  CheckNumber('scroll box: content shorter than the box is laid out as tall as it', LaidOutHeight, 500);
  VerticalScrollLayout(700, 400, 500, 16, Vertical, ViewWidth, LaidOutHeight);
  Check('scroll box: taller content needs the bar', Vertical);
  CheckNumber('scroll box: the bar takes the width', ViewWidth, 384);
  CheckNumber('scroll box: taller content is laid out as tall as it needs', LaidOutHeight, 700);
  VerticalScrollLayout(500, 400, 500, 16, Vertical, ViewWidth, LaidOutHeight);
  Check('scroll box: content exactly as tall needs no bar', not Vertical and (ViewWidth = 400));
  VerticalScrollLayout(100, 10, -5, 16, Vertical, ViewWidth, LaidOutHeight);
  Check('scroll box: a box narrower than the bar leaves no width', Vertical and (ViewWidth = 0));
  { A page made for 456 x 352, shown at 900 x 600: a list stretched to
    the right and the bottom, a button under it at the right. }
  Page := AnchoredRectangle([akLeft, akTop, akRight, akBottom], MakeRectangle(14, 40, 428, 200), 456, 352, 900, 600,
    NoConstraints);
  CheckRectangle('design size: a stretched list fills the larger page', Page, 14, 40, 872, 448);
  Page := AnchoredRectangle([akRight, akBottom], MakeRectangle(362, 300, 80, 24), 456, 352, 900, 600, NoConstraints);
  CheckRectangle('design size: a button anchored to the bottom right stays there', Page, 806, 548, 80, 24);
  Page := AnchoredRectangle([akLeft, akTop, akRight], MakeRectangle(14, 10, 428, 22), 456, 352, 456, 352,
    NoConstraints);
  CheckRectangle('design size: at the design size it is where it was made', Page, 14, 10, 428, 22);
end;

procedure TestSplitAndScroll;
var
  Horizontal: Boolean;
  Vertical: Boolean;
begin
  CheckNumber('split: the first panel keeps its minimum', ClampSplitDistance(10, 200, 5, 25, 25), 25);
  CheckNumber('split: the second panel keeps its minimum', ClampSplitDistance(190, 200, 5, 25, 25), 170);
  CheckNumber('split: without room for both, the first minimum wins', ClampSplitDistance(100, 40, 5, 25, 25), 25);
  CheckNumber('split: never past the container', ClampSplitDistance(100, 20, 5, 25, 25), 15);
  CheckNumber('split: the first panel fixed keeps its extent', ResizedSplitDistance(FixedPanel1, 100, 200, 300, 5), 100);
  CheckNumber('split: the second panel fixed keeps its extent', ResizedSplitDistance(FixedPanel2, 100, 200, 300, 5),
    200);
  CheckNumber('split: none fixed keeps the share', ResizedSplitDistance(FixedNone, 100, 200, 300, 5), 150);
  NeededScrollBars(150, 80, 100, 100, 16, Horizontal, Vertical);
  Check('scrolling: wider content needs the horizontal bar only', Horizontal and not Vertical);
  NeededScrollBars(150, 90, 100, 100, 16, Horizontal, Vertical);
  Check('scrolling: the horizontal bar takes room, so the vertical one is needed too', Horizontal and Vertical);
  NeededScrollBars(100, 100, 100, 100, 16, Horizontal, Vertical);
  Check('scrolling: content that fits needs no bars', not Horizontal and not Vertical);
  CheckNumber('scrolling: kept within the content', ClampScrollPosition(500, 300, 100), 200);
  CheckNumber('scrolling: none when the content fits', ClampScrollPosition(50, 80, 100), 0);
  CheckNumber('scrolling: a control below the view scrolls into it', ScrollPositionToShow(0, 100, 120, 20), 40);
  CheckNumber('scrolling: a control above the view scrolls into it', ScrollPositionToShow(50, 100, 10, 20), 10);
  CheckNumber('scrolling: a control in view stays', ScrollPositionToShow(50, 100, 60, 20), 50);
  TestVerticalScrolling;
  TestSpringColumns;
  TestReflow;
end;

function SequenceText(const Sequence: TChildIndexes): string;
var
  Index: LongInt;
begin
  Result := '';
  for Index := 0 to High(Sequence) do
  begin
    if Index > 0 then
      Result := Result + ',';
    Result := Result + IntToStr(Sequence[Index]);
  end;
end;

function Orders(const Values: array of LongInt): TTabOrders;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Values));
  for Index := 0 to High(Values) do
    Result[Index] := Values[Index];
end;

procedure CheckText(const Name, Got, Expected: string);
begin
  if Got <> Expected then
    WriteLn('[controls]   got "', Got, '", expected "', Expected, '"');
  Check(Name, Got = Expected);
end;

procedure TestTabOrder;
begin
  CheckText('tab order: none set is the order made', SequenceText(TabSequence(Orders([-1, -1, -1]))), '0,1,2');
  CheckText('tab order: numbers given put the children in that order', SequenceText(TabSequence(Orders([2, 0, 1]))),
    '1,2,0');
  CheckText('tab order: equal places keep the order made', SequenceText(TabSequence(Orders([1, 1, 0]))), '2,0,1');
  CheckText('tab order: a child without a number keeps its index as its place',
    SequenceText(TabSequence(Orders([5, -1, 0]))), '2,1,0');
  CheckText('tab order: no children', SequenceText(TabSequence(Orders([]))), '');
end;

procedure TestScrollInfo;
var
  Info: TScrollInfo;
begin
  Info := MakeScrollInfo(0, 100, 10, 95);
  CheckNumber('scroll info: the position is kept to the last page', Info.Position, 90);
  CheckNumber('scroll info: the track position follows', Info.TrackPosition, 90);
  CheckNumber('scroll info: the highest position', HighestScrollPosition(Info), 90);
  Check('scroll info: content longer than the page needs scrolling', ScrollIsNeeded(Info));
  Info := MakeScrollInfo(0, 10, 20, 5);
  CheckNumber('scroll info: everything shows, the position is the minimum', Info.Position, 0);
  Check('scroll info: content that fits needs no scrolling', not ScrollIsNeeded(Info));
  Info := MakeScrollInfo(10, 5, -3, 0);
  CheckNumber('scroll info: a maximum below the minimum is the minimum', Info.Maximum, 10);
  CheckNumber('scroll info: a negative page is none', Info.PageSize, 0);
  CheckNumber('scroll info: a position below the minimum is the minimum', Info.Position, 10);
  Info := ScrollInfoFromInclusive(0, 99, 10, 50);
  CheckNumber('scroll info: an inclusive maximum is one before the end', Info.Maximum, 100);
  CheckNumber('scroll info: and back', InclusiveMaximum(Info), 99);
  CheckNumber('scroll action: a line forward', NextScrollPosition(Info, ScrollLineForward, 3, 0), 53);
  CheckNumber('scroll action: a line back', NextScrollPosition(Info, ScrollLineBack, 3, 0), 47);
  CheckNumber('scroll action: a page forward', NextScrollPosition(Info, ScrollPageForward, 3, 0), 60);
  CheckNumber('scroll action: a page back', NextScrollPosition(Info, ScrollPageBack, 3, 0), 40);
  CheckNumber('scroll action: the thumb tracked', NextScrollPosition(Info, ScrollThumbTrack, 3, 70), 70);
  CheckNumber('scroll action: the thumb past the end stops at it', NextScrollPosition(Info, ScrollThumbPosition, 3, 500),
    90);
  CheckNumber('scroll action: to the start', NextScrollPosition(Info, ScrollToStart, 3, 0), 0);
  CheckNumber('scroll action: to the end', NextScrollPosition(Info, ScrollToEnd, 3, 0), 90);
  CheckNumber('scroll action: ended leaves the position', NextScrollPosition(Info, ScrollEnded, 3, 0), 50);
  Info := MakeScrollInfo(0, 100, 0, 50);
  CheckNumber('scroll action: a page of none still moves one', NextScrollPosition(Info, ScrollPageForward, 3, 0), 51);
end;

procedure TestTextFilters;
begin
  CheckText('text filters: upper case, ASCII', ApplyCharacterCase('abc xyz 12', CaseUpper), 'ABC XYZ 12');
  CheckText('text filters: lower case, ASCII', ApplyCharacterCase('ABC Xyz', CaseLower), 'abc xyz');
  CheckText('text filters: upper case, Latin-1', ApplyCharacterCase(#$C3#$A9't'#$C3#$A9, CaseUpper),
    #$C3#$89'T'#$C3#$89);
  CheckText('text filters: lower case, Latin Extended-A', ApplyCharacterCase(#$C5#$81#$C3#$93'DZ', CaseLower),
    #$C5#$82#$C3#$B3'dz');
  CheckText('text filters: upper case, Greek and its final sigma', ApplyCharacterCase(#$CE#$BB#$CF#$82, CaseUpper),
    #$CE#$9B#$CE#$A3);
  CheckText('text filters: lower case, Cyrillic', ApplyCharacterCase(#$D0#$9F#$D0#$81, CaseLower),
    #$D0#$BF#$D1#$91);
  CheckText('text filters: y with diaeresis to upper case', ApplyCharacterCase(#$C3#$BF, CaseUpper), #$C5#$B8);
  CheckText('text filters: as typed leaves the text', ApplyCharacterCase('MiXeD', CaseAsTyped), 'MiXeD');
  CheckText('text filters: a stray byte passes', ApplyCharacterCase('a'#$FF'b', CaseUpper), 'A'#$FF'B');
  CheckText('text filters: digits kept', KeepDigits('a1b2-3.4'), '1234');
  CheckText('text filters: characters kept, not bytes', KeepCharacters('h'#$C3#$A9'llo', 2), 'h'#$C3#$A9);
  CheckText('text filters: a limit past the end keeps all', KeepCharacters('abc', 10), 'abc');
  CheckText('text filters: no limit', KeepCharacters('abc', -1), 'abc');
  CheckText('text filters: a mask per character', MaskText('a'#$C3#$A9'c', '*'), '***');
  CheckText('text filters: a code point encoded', EncodeCodePoint($2022), #$E2#$80#$A2);
end;

procedure TestWindowGeometry;
var
  Frame: TFrameExtents;
  Outer: TRectangle;
  Start: LongInt;
  Finish: LongInt;
  Displays: TDisplayRectangles;
begin
  Frame := FrameExtentsFor(WindowFramed or WindowResizable, 4, 26);
  CheckNumber('frame: the border at the left', Frame.Left, 4);
  CheckNumber('frame: the border and the title bar on top', Frame.Top, 30);
  Frame := FrameExtentsFor(WindowPopupShape, 4, 26);
  CheckNumber('frame: none without a frame', Frame.Top + Frame.Left + Frame.Right + Frame.Bottom, 0);
  Frame := FrameExtentsFor(WindowFramed, 4, 26);
  Outer := OuterRectangle(MakeRectangle(100, 100, 200, 150), Frame);
  CheckRectangle('frame: the outer edges of a client area', Outer, 96, 70, 208, 184);
  CheckRectangle('frame: and the client area back', InnerRectangle(Outer, Frame), 100, 100, 200, 150);
  CheckNumber('title buttons: a resizable window has three', TitleButtonCount(WindowFramed or WindowResizable), 3);
  CheckNumber('title buttons: a fixed one only close', TitleButtonCount(WindowFramed), 1);
  CheckNumber('title buttons: close is outermost', TitleButtonSlot(WindowFramed or WindowResizable, TitleButtonClose), 0);
  CheckNumber('title buttons: minimize after maximize',
    TitleButtonSlot(WindowFramed or WindowResizable, TitleButtonMinimize), 2);
  CheckNumber('title buttons: without maximize, minimize takes its place',
    TitleButtonSlot(WindowFramed or WindowResizable or WindowNoMaximizeButton, TitleButtonMinimize), 1);
  CheckNumber('title buttons: a fixed window that minimizes',
    TitleButtonSlot(WindowFramed or WindowMinimizable, TitleButtonMinimize), 1);
  CheckNumber('title buttons: without close the others move out',
    TitleButtonSlot(WindowFramed or WindowResizable or WindowNoCloseButton, TitleButtonMaximize), 0);
  CheckNumber('title buttons: none asked for', TitleButtonCount(WindowFramed or WindowResizable or WindowNoCloseButton or
    WindowNoMinimizeButton or WindowNoMaximizeButton), 0);
  Check('border styles: none is no frame', WindowFlagsForBorder(BorderNone, True, True, True) = 0);
  Check('border styles: sizable with every button',
    WindowFlagsForBorder(BorderSizable, True, True, True) = WindowFramed or WindowResizable);
  Check('border styles: a dialog never minimizes',
    TitleButtonCount(WindowFlagsForBorder(BorderDialog, True, True, True)) = 1);
  Check('border styles: a tool window stays off the taskbar',
    (WindowFlagsForBorder(BorderTool, False, False, True) and WindowNoTaskbar) <> 0);
  Check('border styles: a fixed frame may minimize',
    TitleButtonShown(WindowFlagsForBorder(BorderFixed, True, False, True), TitleButtonMinimize));
  Check('border styles: without close, no close button',
    not TitleButtonShown(WindowFlagsForBorder(BorderSizable, True, True, False), TitleButtonClose));
  Start := 100;
  Finish := 120;
  ConstrainSpan(Start, Finish, False, 50, 0);
  CheckNumber('size limits: the far edge moves out to the minimum', Finish, 150);
  Start := 100;
  Finish := 120;
  ConstrainSpan(Start, Finish, True, 50, 0);
  CheckNumber('size limits: the dragged near edge moves out instead', Start, 70);
  Start := 0;
  Finish := 500;
  ConstrainSpan(Start, Finish, False, 50, 300);
  CheckNumber('size limits: kept to the maximum', Finish, 300);
  Start := 0;
  Finish := 200;
  ConstrainSpan(Start, Finish, False, 50, 300);
  CheckNumber('size limits: a size within them stays', Finish, 200);
  Displays := nil;
  SetLength(Displays, 2);
  Displays[0] := MakeRectangle(0, 0, 1920, 1080);
  Displays[1] := MakeRectangle(1920, 0, 1280, 1024);
  CheckNumber('displays: a point on the second', DisplayIndexAtPoint(Displays, 2000, 500), 1);
  CheckNumber('displays: a point off them all goes to the nearest', DisplayIndexAtPoint(Displays, 5000, 100), 1);
  CheckNumber('displays: a window mostly on the first', DisplayIndexForArea(Displays,
    MakeRectangle(1500, 100, 600, 400)), 0);
  CheckNumber('displays: a window mostly on the second', DisplayIndexForArea(Displays,
    MakeRectangle(1800, 100, 600, 400)), 1);
  CheckNumber('displays: none', DisplayIndexAtPoint(nil, 0, 0), -1);
end;

procedure TestInputMetrics;
var
  Counter: TClickCounter;
begin
  ResetClickCounter(Counter);
  CheckNumber('clicks: the first is one', CountClick(Counter, 1, 10, 10, 1000, 4), 1);
  CheckNumber('clicks: soon after, near it, a double click', CountClick(Counter, 1, 12, 11, 1200, 4), 2);
  CheckNumber('clicks: then a triple click', CountClick(Counter, 1, 12, 11, 1400, 4), 3);
  CheckNumber('clicks: then a quadruple click', CountClick(Counter, 1, 12, 11, 1600, 4), 4);
  CheckNumber('clicks: after the longest run it starts again', CountClick(Counter, 1, 12, 11, 1800, 4), 1);
  CheckNumber('clicks: too late is a first click', CountClick(Counter, 1, 12, 11, 2400, 4), 1);
  CheckNumber('clicks: too far is a first click', CountClick(Counter, 1, 30, 11, 2500, 4), 1);
  CheckNumber('clicks: another button is a first click', CountClick(Counter, 2, 30, 11, 2600, 4), 1);
  CheckNumber('clicks: a clock that went back is a first click', CountClick(Counter, 2, 30, 11, 100, 4), 1);
  Check('caret: shown as it starts', CaretShownAt(1000, 1000));
  Check('caret: hidden after one blink', not CaretShownAt(1000, 1000 + CaretBlinkTime));
  Check('caret: shown again after two', CaretShownAt(1000, 1000 + 2 * CaretBlinkTime + 10));
  Check('caret: no blinking shows it always', CaretShownAt(0, 99999, 0));
end;

procedure CheckPlacement(const Name: string; const Got: TMenuPlacement; Left, Top, Height: LongInt;
  Scrolls: Boolean);
begin
  CheckNumber(Name + ' (left)', Got.Left, Left);
  CheckNumber(Name + ' (top)', Got.Top, Top);
  CheckNumber(Name + ' (height)', Got.Height, Height);
  Check(Name + ' (scrolls or not)', Got.Scrolls = Scrolls);
end;

procedure TestMenuPlacement;
var
  WorkArea: TRectangle;
  Placement: TMenuPlacement;
  Offset: LongInt;
begin
  { A 1280 x 800 screen with a 40 high taskbar along the bottom. }
  WorkArea := MakeRectangle(0, 0, 1280, 760);
  CheckPlacement('menus: a context menu with room opens at its point',
    PlaceMenuAtPoint(100, 100, 200, 300, WorkArea), 100, 100, 300, False);
  CheckPlacement('menus: no room below, it opens above its point',
    PlaceMenuAtPoint(100, 600, 200, 300, WorkArea), 100, 300, 300, False);
  CheckPlacement('menus: no room right, it opens left of its point',
    PlaceMenuAtPoint(1200, 100, 200, 300, WorkArea), 1000, 100, 300, False);
  CheckPlacement('menus: room neither way, moved up to fit above the taskbar',
    PlaceMenuAtPoint(100, 400, 200, 500, WorkArea), 100, 260, 500, False);
  { 60 items of 28: 1680 high, opened near the bottom. }
  Placement := PlaceMenuAtPoint(300, 700, 220, 1680, WorkArea);
  CheckPlacement('menus: taller than the screen, cut to the work area and scrolled', Placement, 300, 0, 760, True);
  CheckPlacement('menus: a drop-down below its heading',
    PlaceMenuFromBox(MakeRectangle(40, 30, 50, 24), 200, 300, False, WorkArea), 40, 54, 300, False);
  CheckPlacement('menus: a drop-down near the bottom opens above its heading',
    PlaceMenuFromBox(MakeRectangle(40, 600, 50, 24), 200, 300, False, WorkArea), 40, 300, 300, False);
  CheckPlacement('menus: a long drop-down takes the room below and scrolls',
    PlaceMenuFromBox(MakeRectangle(40, 30, 50, 24), 200, 1680, False, WorkArea), 40, 54, 706, True);
  CheckPlacement('menus: from a taskbar button, above it',
    PlaceMenuFromBox(MakeRectangle(0, 760, 0, 0), 300, 500, True, WorkArea), 0, 260, 500, False);
  CheckPlacement('menus: a long Start menu cut to the room above the taskbar',
    PlaceMenuFromBox(MakeRectangle(0, 760, 0, 0), 300, 1680, True, WorkArea), 0, 0, 760, True);
  CheckPlacement('menus: a drop-down at the right edge ends at its heading',
    PlaceMenuFromBox(MakeRectangle(1200, 30, 60, 24), 200, 100, False, WorkArea), 1060, 54, 100, False);
  CheckPlacement('menus: a submenu to the right of its parent',
    PlaceSubmenu(100, 300, 200, 180, 200, WorkArea), 300, 200, 200, False);
  CheckPlacement('menus: no room right, a submenu to the left',
    PlaceSubmenu(1000, 1200, 200, 180, 200, WorkArea), 820, 200, 200, False);
  CheckPlacement('menus: a submenu low down moves up',
    PlaceSubmenu(100, 300, 700, 180, 200, WorkArea), 300, 560, 200, False);
  CheckPlacement('menus: a long submenu scrolls',
    PlaceSubmenu(100, 300, 500, 180, 1000, WorkArea), 300, 0, 760, True);
  CheckPlacement('menus: on a second display to the right',
    PlaceMenuAtPoint(1500, 700, 200, 300, MakeRectangle(1280, 0, 1024, 768)), 1500, 400, 300, False);
  CheckNumber('menu scroll: not before the top', ClampMenuScroll(-5, 1680, 700), 0);
  CheckNumber('menu scroll: not past the last item', ClampMenuScroll(5000, 1680, 700), 980);
  CheckNumber('menu scroll: a short menu does not scroll', ClampMenuScroll(40, 300, 700), 0);
  Offset := ScrollToShow(0, 1652, 1680, 700);
  CheckNumber('menu scroll: End shows the last item at the bottom', Offset, 980);
  CheckNumber('menu scroll: Home shows the first at the top', ScrollToShow(Offset, 0, 28, 700), 0);
  CheckNumber('menu scroll: an item in view moves nothing', ScrollToShow(100, 200, 228, 700), 100);
end;

procedure TestFadeLevels;
begin
  CheckNumber('fades: at the start, where it was', FadeLevelAt(0, 255, 1000, 1000, 120), 0);
  CheckNumber('fades: at the end, the target', FadeLevelAt(0, 255, 1000, 1120, 120), 255);
  CheckNumber('fades: past the end, the target', FadeLevelAt(0, 255, 1000, 5000, 120), 255);
  Check('fades: half way it is more than half there (eased out)', FadeLevelAt(0, 255, 1000, 1060, 120) > 160);
  Check('fades: going back down', FadeLevelAt(255, 0, 1000, 1060, 120) < 100);
  CheckNumber('fades: no duration, at once', FadeLevelAt(10, 200, 1000, 1000, 0), 200);
  Check('fades: over at its end', FadeIsOver(1000, 1120, 120) and not FadeIsOver(1000, 1119, 120));
  CheckNumber('fades: half the way, half the time', FadeDurationFor(128, 255, 220), 110);
  CheckNumber('fades: nowhere to go, no time', FadeDurationFor(255, 255, 220), 0);
end;

procedure TestOrientation;
var
  Point: TPoint;
begin
  Point := PaintingPoint(10, 3, 100, 20, False, False);
  Check('orientation: lying left to right, a point is itself', (Point.X = 10) and (Point.Y = 3));
  Point := PaintingPoint(10, 3, 100, 20, False, True);
  CheckNumber('orientation: flipped, it runs from the right', Point.X, 89);
  Point := PaintingPoint(3, 10, 20, 100, True, False);
  Check('orientation: upright, along is down', (Point.X = 10) and (Point.Y = 3));
  Point := PaintingPoint(3, 10, 20, 100, True, True);
  CheckNumber('orientation: upright and flipped, from the bottom', Point.X, 89);
  CheckRectangle('orientation: a knob of an upright painting', ControlRectangle(MakeRectangle(30, 2, 10, 14), 20, 100,
    True, False), 2, 30, 14, 10);
  CheckRectangle('orientation: and flipped', ControlRectangle(MakeRectangle(30, 2, 10, 14), 20, 100, True, True),
    2, 60, 14, 10);
  CheckRectangle('mirror: a child at the left goes to the right', MirrorRectangle(MakeRectangle(10, 5, 30, 20),
    MakeRectangle(0, 0, 200, 100)), 160, 5, 30, 20);
  CheckRectangle('mirror: in an area that does not start at 0', MirrorRectangle(MakeRectangle(110, 5, 30, 20),
    MakeRectangle(100, 0, 200, 100)), 260, 5, 30, 20);
  CheckRectangle('tabs: a strip along the bottom', TabStripRectangle(MakeRectangle(0, 0, 300, 200), TabSideBottom, 24),
    0, 176, 300, 24);
  CheckRectangle('tabs: the pages above it', TabPageRectangle(MakeRectangle(0, 0, 300, 200), TabSideBottom, 24),
    0, 0, 300, 176);
  CheckRectangle('tabs: a strip down the left', TabStripRectangle(MakeRectangle(0, 0, 300, 200), TabSideLeft, 80),
    0, 0, 80, 200);
  CheckRectangle('tabs: the pages right of it', TabPageRectangle(MakeRectangle(0, 0, 300, 200), TabSideRight, 80),
    0, 0, 220, 200);
  Check('tabs: a side runs down', TabSideIsVertical(TabSideRight) and not TabSideIsVertical(TabSideBottom));
end;

procedure TestBidi;
const
  { Hebrew alef, bet, gimel. }
  Alef = #$D7#$90;
  Bet = #$D7#$91;
  Gimel = #$D7#$92;
begin
  CheckText('bidi: left-to-right text stays', VisualOrder('Hello', False), 'Hello');
  CheckText('bidi: Hebrew is reversed', VisualOrder(Alef + Bet + Gimel, False), Gimel + Bet + Alef);
  CheckText('bidi: English with a Hebrew word in it', VisualOrder('ab ' + Alef + Bet + ' cd', False),
    'ab ' + Bet + Alef + ' cd');
  CheckText('bidi: numbers keep their order in Hebrew', VisualOrder(Alef + ' 123 ' + Bet, False),
    Bet + ' 123 ' + Alef);
  CheckText('bidi: English in a right-to-left paragraph', VisualOrder('ab ' + Alef, True), Alef + ' ab');
  CheckText('bidi: brackets mirror in right-to-left runs', VisualOrder(Alef + '(' + Bet + ')' + Gimel, False),
    Gimel + '(' + Bet + ')' + Alef);
  Check('bidi: Hebrew is right to left', BidiClassOf($05D0) = BidiRightToLeft);
  Check('bidi: Arabic is right to left', BidiClassOf($0627) = BidiRightToLeft);
  Check('bidi: Arabic-Indic digits are digits', BidiClassOf($0662) = BidiDigit);
  Check('bidi: text without right-to-left characters', not HasRightToLeft('plain'));
end;

procedure TestMdiArrangement;
var
  Places: TMdiRectangles;
begin
  Places := TileRectangles(MakeRectangle(0, 0, 400, 300), 4, True);
  CheckRectangle('mdi: four tiled, the first', Places[0], 0, 0, 200, 150);
  CheckRectangle('mdi: four tiled, the last', Places[3], 200, 150, 200, 150);
  Places := TileRectangles(MakeRectangle(0, 0, 300, 200), 3, True);
  CheckRectangle('mdi: three tiled, the last row takes its width', Places[2], 0, 100, 300, 100);
  Places := TileRectangles(MakeRectangle(0, 0, 300, 200), 2, False);
  CheckRectangle('mdi: two tiled one under another', Places[1], 0, 100, 300, 100);
  Places := CascadeRectangles(MakeRectangle(0, 0, 400, 300), 3, 20, 100, 80);
  CheckRectangle('mdi: cascading, the first', Places[0], 0, 0, 360, 260);
  CheckRectangle('mdi: cascading, the third a step on', Places[2], 40, 40, 360, 260);
  Places := CascadeRectangles(MakeRectangle(0, 0, 200, 200), 10, 20, 150, 150);
  Check('mdi: a cascade that leaves the area starts again',
    RectangleContains(MakeRectangle(0, 0, 200, 200), Places[9]));
  Places := IconRectangles(MakeRectangle(0, 0, 400, 300), 5, 180, 30);
  CheckRectangle('mdi: minimized along the bottom', Places[0], 0, 270, 180, 30);
  CheckRectangle('mdi: a full row goes on above', Places[2], 0, 240, 180, 30);
  CheckNumber('mdi: none to arrange', Length(TileRectangles(MakeRectangle(0, 0, 10, 10), 0, True)), 0);
end;

procedure TestFileDialogNames;
var
  Filters: TFilterEntries;
  Names: TNameList;
begin
  Filters := ParseFilterList('Text files|*.txt;*.md|All files|*');
  CheckNumber('filters: two entries', Length(Filters), 2);
  CheckText('filters: a description', Filters[0].Description, 'Text files');
  CheckText('filters: its patterns', Filters[0].Patterns, '*.txt;*.md');
  CheckText('filters: the second', Filters[1].Patterns, '*');
  Filters := ParseFilterList('*.pas');
  Check('filters: one without a bar is its own description', (Length(Filters) = 1) and
    (Filters[0].Description = '*.pas') and (Filters[0].Patterns = '*.pas'));
  CheckNumber('filters: none', Length(ParseFilterList('')), 0);
  Names := SplitQuotedNames('"a.txt" "b c.txt"');
  Check('names: quoted ones', (Length(Names) = 2) and (Names[0] = 'a.txt') and (Names[1] = 'b c.txt'));
  Names := SplitQuotedNames('  notes.txt ');
  Check('names: one without quotes', (Length(Names) = 1) and (Names[0] = 'notes.txt'));
  CheckText('names: joined again', JoinQuotedNames(SplitQuotedNames('"a" "b"')), '"a" "b"');
  CheckText('extension: added', NameWithDefaultExtension('report', 'txt'), 'report.txt');
  CheckText('extension: a dot given too', NameWithDefaultExtension('report', '.txt'), 'report.txt');
  CheckText('extension: kept if it has one', NameWithDefaultExtension('report.md', 'txt'), 'report.md');
end;

begin
  TestOrientation;
  TestBidi;
  TestMdiArrangement;
  TestFileDialogNames;
  TestMenuPlacement;
  TestFadeLevels;
  TestTabOrder;
  TestScrollInfo;
  TestTextFilters;
  TestWindowGeometry;
  TestInputMetrics;
  TestAnchors;
  TestConstraints;
  TestDocking;
  TestCells;
  TestFlow;
  TestTableTracks;
  TestTableCells;
  TestSplitAndScroll;
  WriteLn('[controls] ', Checks - Failures, ' passed, ', Failures, ' failed');
  if Failures > 0 then
    Halt(1);
end.
