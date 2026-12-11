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
  The automatic table layout's columns (CSS 2.2 17.5.2.2, CSS Tables 3,
  and what browsers agree on beyond them).

  Each column gathers from its column element and its single-column
  cells a minimum width (the cells' min-content), a preferred width
  (their max-content, or a fixed width they give, no less than the
  minimum), whether a fixed width was given (then cells without one
  add only their minimum to the preferred width), and a percentage
  (the largest given). Cells spanning columns come after, the narrow
  spans first, each sharing what it needs beyond its columns the way a
  table shares its width, and percentages add up to 100% at most, the
  first columns keeping theirs.

  A width is shared between the columns in stages, each a set of
  widths: every column its minimum; percentage columns their share of
  the width; columns of a fixed width their preferred width too; every
  column its preferred width. A width between two stages moves the
  columns that change from one to the next in proportion to what they
  gain. Past the last, the extra goes to the auto columns with a
  preferred width (in proportion to it), else to the empty-handed auto
  columns that have cells, else to the fixed columns, else to the
  percentage columns, else to every column alike.
}
unit Web.Layout.TableColumns;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.TableGrid;

{ Grid.ColumnMin, ColumnMax (preferred), ColumnSpecified, ColumnPercent
  and ColumnHasCells from the column elements and cells. }
procedure MeasureColumns(var Grid: TTableGrid);
{ Grid.ColumnSpaced for the automatic layout. }
procedure MarkSpacedColumns(var Grid: TTableGrid);
{ The column widths' sums: minimum, preferred, and the preferred width
  percentage columns make the table need (Indefinite for as wide as it
  can be), without border spacing. }
procedure SumColumnWidths(const Grid: TTableGrid; out SumMin, SumPreferred, PercentPreferred: Single);
{ Grid.ColumnWidth for the table's content width less its border
  spacing, Available. }
procedure ShareTableWidth(var Grid: TTableGrid; Available: Single);

implementation

uses
  Math, Css.ComputedStyle, Css.ComputedValues, Css.PropertyIds, Css.Keywords, Web.Layout.Boxes, Web.Layout.Values,
  Web.Layout.Sizing;

type
  { What a width shared over columns becomes: the columns' minimums,
    their preferred widths (from a spanning cell), or their final
    widths. }
  TShareTarget = (stMinimum, stPreferred, stFinal);

  TWidthStage = (wsPercent, wsSpecified, wsFlexible, wsGrowAuto, wsGrowEmptyAuto, wsGrowSpecified,
    wsGrowPercent, wsGrowAll);

  { A cell's or column element's widths. }
  TWidthInfo = record
    Minimum, Preferred, Percent: Single;
    Specified: Boolean;
  end;

  { What spanning cells of one span length add, gathered before it is
    added (so the cells of one length do not see each other's). }
  TSpanWidths = record
    Minimum, Preferred, Percent: array of Single;
  end;

{ The widths Box's style gives (a cell's content measured when
  IsCell): a length makes the preferred width, a percentage the
  percent; max-width and min-width lengths clamp both. }
function WidthInfoOf(Box: TLayoutBox; IsCell: Boolean): TWidthInfo;
var
  Value: PCssComputedValue;
  Limit: Single;
begin
  Result := Default(TWidthInfo);
  if IsCell then
  begin
    ResolveBoxEdges(Box, 0);
    ContentIntrinsicWidths(Box, Result.Minimum, Result.Preferred);
  end;
  Value := Box.Style.Value(cpWidth);
  if Value^.Kind = cvLength then
  begin
    Result.Specified := True;
    Result.Preferred := Max(SpecifiedBorderBoxWidth(Box, 0), Result.Minimum);
  end
  else if Value^.Kind = cvPercentage then
    Result.Percent := Max(0, Value^.Percent / 100)
  else if IsCell and (KeywordOfComputed(Value^) = kwMinContent) then
    Result.Preferred := Result.Minimum;
  Value := Box.Style.Value(cpMaxWidth);
  if Value^.Kind = cvLength then
  begin
    Limit := MaxBorderBoxWidth(Box, 0);
    Result.Minimum := Min(Result.Minimum, Limit);
    Result.Preferred := Min(Result.Preferred, Limit);
  end
  else if (Value^.Kind = cvPercentage) and (Value^.Percent / 100 < Result.Percent) then
    Result.Percent := Value^.Percent / 100;
  Value := Box.Style.Value(cpMinWidth);
  if Value^.Kind = cvLength then
  begin
    Limit := MinBorderBoxWidth(Box, 0);
    Result.Minimum := Max(Result.Minimum, Limit);
    Result.Preferred := Max(Result.Preferred, Limit);
  end
  else if (Value^.Kind = cvPercentage) and (Value^.Percent / 100 > Result.Percent) then
    Result.Percent := Value^.Percent / 100;
  if Result.Preferred < Result.Minimum then
    Result.Preferred := Result.Minimum;
end;

{ Adds a minimum and preferred width to Column: once a column has a
  fixed width, contributions without one add only their minimum to the
  preferred width (and the first fixed one starts it again from the
  minimum). }
procedure AddToColumn(var Grid: TTableGrid; Column: Integer; Minimum, Preferred: Single; Specified: Boolean);
begin
  if Specified and not Grid.ColumnSpecified[Column] then
  begin
    Grid.ColumnMax[Column] := Grid.ColumnMin[Column];
    Grid.ColumnSpecified[Column] := True;
  end;
  if not Specified and Grid.ColumnSpecified[Column] then
    Preferred := Minimum;
  Grid.ColumnMin[Column] := Max(Grid.ColumnMin[Column], Minimum);
  Grid.ColumnMax[Column] := Max(Grid.ColumnMax[Column], Preferred);
end;

procedure AddPercent(var Grid: TTableGrid; Column: Integer; Percent: Single);
begin
  if Percent > Grid.ColumnPercent[Column] then
    Grid.ColumnPercent[Column] := Percent;
end;

{ A column's share of Width as its percentage gives it, no less than its
  minimum. }
function PercentWidth(const Grid: TTableGrid; Column: Integer; Width: Single): Single;
begin
  Result := Max(Width * Grid.ColumnPercent[Column], Grid.ColumnMin[Column]);
end;

function IsAutoColumn(const Grid: TTableGrid; Column: Integer): Boolean;
begin
  Result := (Grid.ColumnPercent[Column] = 0) and not Grid.ColumnSpecified[Column];
end;

{ The stage Width falls in, what there is to share in it (Space) and
  what the columns' weights add up to (Basis). }
procedure ChooseStage(const Grid: TTableGrid; First, Count: Integer; Width: Single; out Stage: TWidthStage;
  out Space, Basis: Single);
var
  Column, EmptyAuto: Integer;
  GuessMin, GuessPercent, GuessSpecified, GuessPreferred, AutoPreferred, SpecifiedPreferred, PercentTotal: Single;
begin
  GuessMin := 0;
  GuessPercent := 0;
  GuessSpecified := 0;
  GuessPreferred := 0;
  AutoPreferred := 0;
  SpecifiedPreferred := 0;
  PercentTotal := 0;
  EmptyAuto := 0;
  for Column := First to First + Count - 1 do
  begin
    GuessMin := GuessMin + Grid.ColumnMin[Column];
    if Grid.ColumnPercent[Column] > 0 then
    begin
      PercentTotal := PercentTotal + Grid.ColumnPercent[Column];
      GuessPercent := GuessPercent + PercentWidth(Grid, Column, Width);
      GuessPreferred := GuessPreferred + PercentWidth(Grid, Column, Width);
    end
    else
    begin
      GuessPercent := GuessPercent + Grid.ColumnMin[Column];
      GuessPreferred := GuessPreferred + Grid.ColumnMax[Column];
      if Grid.ColumnSpecified[Column] then
      begin
        GuessSpecified := GuessSpecified + Grid.ColumnMax[Column] - Grid.ColumnMin[Column];
        SpecifiedPreferred := SpecifiedPreferred + Grid.ColumnMax[Column];
      end
      else if Grid.ColumnMax[Column] = 0 then
      begin
        if Grid.ColumnHasCells[Column] then
          Inc(EmptyAuto);
      end
      else
        AutoPreferred := AutoPreferred + Grid.ColumnMax[Column];
    end;
  end;
  GuessSpecified := GuessSpecified + GuessPercent;
  if Width < GuessPreferred then
  begin
    if Width < GuessPercent then
    begin
      Stage := wsPercent;
      Space := Width - GuessMin;
      Basis := GuessPercent - GuessMin;
    end
    else if Width < GuessSpecified then
    begin
      Stage := wsSpecified;
      Space := Width - GuessPercent;
      Basis := GuessSpecified - GuessPercent;
    end
    else
    begin
      Stage := wsFlexible;
      Space := Width - GuessSpecified;
      Basis := GuessPreferred - GuessSpecified;
    end;
    Exit;
  end;
  Space := Width - GuessPreferred;
  if AutoPreferred > 0 then
  begin
    Stage := wsGrowAuto;
    Basis := AutoPreferred;
  end
  else if EmptyAuto > 0 then
  begin
    Stage := wsGrowEmptyAuto;
    Basis := EmptyAuto;
  end
  else if SpecifiedPreferred > 0 then
  begin
    Stage := wsGrowSpecified;
    Basis := SpecifiedPreferred;
  end
  else if PercentTotal > 0 then
  begin
    Stage := wsGrowPercent;
    Basis := PercentTotal;
  end
  else
  begin
    Stage := wsGrowAll;
    Basis := Count;
  end;
end;

{ Column's width in Stage: where it starts (Base) and its weight in
  sharing Space. }
procedure ColumnInStage(const Grid: TTableGrid; Column: Integer; Width: Single; Stage: TWidthStage;
  out Base, Weight: Single);
var
  Percent: Single;
begin
  Percent := Grid.ColumnPercent[Column];
  if Percent > 0 then
    Base := PercentWidth(Grid, Column, Width)
  else
    Base := Grid.ColumnMax[Column];
  Weight := 0;
  case Stage of
    wsPercent:
      begin
        Base := Grid.ColumnMin[Column];
        if Percent > 0 then
          Weight := Max(0, Width * Percent - Base);
      end;
    wsSpecified:
      if Percent = 0 then
      begin
        Base := Grid.ColumnMin[Column];
        if Grid.ColumnSpecified[Column] then
          Weight := Grid.ColumnMax[Column] - Base;
      end;
    wsFlexible:
      if IsAutoColumn(Grid, Column) then
      begin
        Base := Grid.ColumnMin[Column];
        Weight := Max(0, Grid.ColumnMax[Column] - Base);
      end;
    wsGrowAuto:
      if IsAutoColumn(Grid, Column) then
        Weight := Grid.ColumnMax[Column];
    wsGrowEmptyAuto:
      if IsAutoColumn(Grid, Column) and Grid.ColumnHasCells[Column] then
        Weight := 1;
    wsGrowSpecified:
      if Percent = 0 then
        Weight := Grid.ColumnMax[Column];
    wsGrowPercent:
      Weight := Percent;
    wsGrowAll:
      Weight := 1;
  end;
end;

{ Shares Width over Count columns from First: into Widths (stFinal), or
  into a spanning cell's contributions Spans. }
procedure ShareWidth(var Grid: TTableGrid; First, Count: Integer; Width: Single; Target: TShareTarget;
  SpanSpecified: Boolean; var Spans: TSpanWidths);
var
  Column: Integer;
  Stage: TWidthStage;
  Space, Basis, Base, Weight, Assigned, Sum: Single;
begin
  if Target <> stFinal then
  begin
    Sum := 0;
    for Column := First to First + Count - 1 do
      Sum := Sum + Grid.ColumnMin[Column];
    if Width <= Sum then
      Exit;
  end;
  ChooseStage(Grid, First, Count, Width, Stage, Space, Basis);
  for Column := First to First + Count - 1 do
  begin
    ColumnInStage(Grid, Column, Width, Stage, Base, Weight);
    Assigned := Base;
    if (Weight > 0) and (Basis > 0) then
      Assigned := Base + Space * Weight / Basis;
    case Target of
      stMinimum:
        begin
          Spans.Minimum[Column] := Max(Spans.Minimum[Column], Assigned);
          if SpanSpecified or not Grid.ColumnSpecified[Column] then
            Spans.Preferred[Column] := Max(Spans.Preferred[Column], Assigned);
        end;
      stPreferred:
        if SpanSpecified or not Grid.ColumnSpecified[Column] then
          Spans.Preferred[Column] := Max(Spans.Preferred[Column], Assigned);
      stFinal:
        Grid.ColumnWidth[Column] := Assigned;
    end;
  end;
end;

{ What is left of a spanning cell's percentage after its columns' own
  goes to its columns without one, in proportion to their preferred
  widths (evenly over those with cells when they have none). }
procedure SharePercent(var Grid: TTableGrid; First, Count: Integer; Percent: Single; var Spans: TSpanWidths);
var
  Column, Takers: Integer;
  Preferred: Single;
begin
  Takers := 0;
  Preferred := 0;
  for Column := First to First + Count - 1 do
    if Grid.ColumnPercent[Column] = 0 then
    begin
      Preferred := Preferred + Grid.ColumnMax[Column];
      if Grid.ColumnHasCells[Column] then
        Inc(Takers);
    end
    else
      Percent := Percent - Grid.ColumnPercent[Column];
  if (Percent <= 0) or (Takers = 0) then
    Exit;
  for Column := First to First + Count - 1 do
    if Grid.ColumnPercent[Column] = 0 then
      if Preferred > 0 then
        Spans.Percent[Column] := Max(Spans.Percent[Column], Percent * Grid.ColumnMax[Column] / Preferred)
      else if Grid.ColumnHasCells[Column] then
        Spans.Percent[Column] := Max(Spans.Percent[Column], Percent / Takers);
end;

procedure MeasureSpanningCells(var Grid: TTableGrid; Span: Integer);
var
  Spans: TSpanWidths;
  Index, Column: Integer;
  Cell: PGridCell;
  Info: TWidthInfo;
  Spacing: Single;
begin
  Spans := Default(TSpanWidths);
  SetLength(Spans.Minimum, Grid.ColumnCount);
  SetLength(Spans.Preferred, Grid.ColumnCount);
  SetLength(Spans.Percent, Grid.ColumnCount);
  for Index := 0 to Grid.CellCount - 1 do
  begin
    Cell := @Grid.Cells[Index];
    if Cell^.ColumnSpan <> Span then
      Continue;
    Info := WidthInfoOf(Cell^.Cell, True);
    Spacing := ColumnSpacing(Grid, Cell^.Column, Cell^.Column + Span - 1, True);
    if Info.Percent > 0 then
      SharePercent(Grid, Cell^.Column, Span, Info.Percent, Spans);
    ShareWidth(Grid, Cell^.Column, Span, Info.Minimum - Spacing, stMinimum, Info.Specified, Spans);
    ShareWidth(Grid, Cell^.Column, Span, Info.Preferred - Spacing, stPreferred, Info.Specified, Spans);
  end;
  for Column := 0 to Grid.ColumnCount - 1 do
  begin
    AddToColumn(Grid, Column, Spans.Minimum[Column], Max(Spans.Preferred[Column], Spans.Minimum[Column]),
      Grid.ColumnSpecified[Column]);
    AddPercent(Grid, Column, Spans.Percent[Column]);
  end;
end;

procedure MeasureColumns(var Grid: TTableGrid);
var
  Index, Column, LongestSpan, Span: Integer;
  Cell: PGridCell;
  Info: TWidthInfo;
  Element: TLayoutBox;
  PercentUsed: Single;
begin
  for Column := 0 to Grid.ColumnCount - 1 do
  begin
    Grid.ColumnMin[Column] := 0;
    Grid.ColumnMax[Column] := 0;
    Grid.ColumnPercent[Column] := 0;
    Grid.ColumnSpecified[Column] := False;
    Grid.ColumnHasCells[Column] := False;
    { A col's width, else its colgroup's (which applies to each of its
      columns). }
    Element := Grid.ColumnBoxes[Column];
    if Element = nil then
      Continue;
    Info := WidthInfoOf(Element, False);
    if (Info.Preferred = 0) and (Info.Percent = 0) and (Element.Kind = bkTableColumn) and
       (Element.Parent <> nil) and (Element.Parent.Kind = bkTableColumnGroup) then
      Info := WidthInfoOf(Element.Parent, False);
    AddToColumn(Grid, Column, Info.Minimum, Info.Preferred, Info.Specified);
    AddPercent(Grid, Column, Info.Percent);
  end;
  LongestSpan := 1;
  for Index := 0 to Grid.CellCount - 1 do
  begin
    Cell := @Grid.Cells[Index];
    Grid.ColumnHasCells[Cell^.Column] := True;
    if Cell^.ColumnSpan > 1 then
    begin
      LongestSpan := Max(LongestSpan, Cell^.ColumnSpan);
      Continue;
    end;
    Info := WidthInfoOf(Cell^.Cell, True);
    AddToColumn(Grid, Cell^.Column, Info.Minimum, Info.Preferred, Info.Specified);
    AddPercent(Grid, Cell^.Column, Info.Percent);
  end;
  for Span := 2 to LongestSpan do
    MeasureSpanningCells(Grid, Span);
  { Percentages past 100% are cut back, the first columns keeping
    theirs. }
  PercentUsed := 0;
  for Column := 0 to Grid.ColumnCount - 1 do
  begin
    if Grid.ColumnPercent[Column] > 1 - PercentUsed then
      Grid.ColumnPercent[Column] := Max(0, 1 - PercentUsed);
    PercentUsed := PercentUsed + Grid.ColumnPercent[Column];
  end;
end;

{ A column element gives its column a width: a positive length (not
  held to zero by max-width) or min-width. }
function ElementGivesWidth(Element: TLayoutBox): Boolean;
var
  Value: PCssComputedValue;
begin
  Value := Element.Style.Value(cpWidth);
  if (Value^.Kind = cvLength) and (Value^.Number > 0) then
  begin
    Value := Element.Style.Value(cpMaxWidth);
    if (Value^.Kind <> cvLength) or (Value^.Number > 0) then
      Exit(True);
  end;
  Value := Element.Style.Value(cpMinWidth);
  Result := (Value^.Kind = cvLength) and (Value^.Number > 0);
end;

procedure MarkSpacedColumns(var Grid: TTableGrid);
var
  Index, Column: Integer;
begin
  for Column := 1 to Grid.ColumnCount - 1 do
    Grid.ColumnSpaced[Column] := (Grid.ColumnBoxes[Column] <> nil) and ElementGivesWidth(Grid.ColumnBoxes[Column]);
  for Index := 0 to Grid.CellCount - 1 do
    Grid.ColumnSpaced[Grid.Cells[Index].Column] := True;
end;

procedure SumColumnWidths(const Grid: TTableGrid; out SumMin, SumPreferred, PercentPreferred: Single);
var
  Column: Integer;
  PercentTotal, OtherPreferred, Needed: Single;
begin
  SumMin := 0;
  SumPreferred := 0;
  PercentTotal := 0;
  OtherPreferred := 0;
  PercentPreferred := 0;
  for Column := 0 to Grid.ColumnCount - 1 do
  begin
    SumMin := SumMin + Grid.ColumnMin[Column];
    SumPreferred := SumPreferred + Grid.ColumnMax[Column];
    if Grid.ColumnPercent[Column] > 0 then
    begin
      { A column of a small percentage makes the table as wide as its
        preferred width is that share of. }
      Needed := Grid.ColumnMax[Column] / Grid.ColumnPercent[Column];
      PercentPreferred := Max(PercentPreferred, Needed);
      PercentTotal := PercentTotal + Grid.ColumnPercent[Column];
    end
    else
      OtherPreferred := OtherPreferred + Grid.ColumnMax[Column];
  end;
  PercentPreferred := Max(PercentPreferred, SumPreferred);
  { Large percentages leave the other columns the rest of the table. }
  if PercentTotal >= 0.9999 then
  begin
    if OtherPreferred > 0 then
      PercentPreferred := Indefinite;
  end
  else if PercentTotal > 0 then
    PercentPreferred := Max(PercentPreferred, OtherPreferred / (1 - PercentTotal));
end;

procedure ShareTableWidth(var Grid: TTableGrid; Available: Single);
var
  Unused: TSpanWidths;
begin
  Unused := Default(TSpanWidths);
  if Grid.ColumnCount > 0 then
    ShareWidth(Grid, 0, Grid.ColumnCount, Available, stFinal, False, Unused);
end;

end.
