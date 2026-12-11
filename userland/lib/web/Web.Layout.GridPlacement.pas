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
  Placing grid items (CSS Grid 1 sections 7.3, 8.3 and 8.5).

  The lines of the explicit grid carry the names grid-template-columns
  and -rows give them, and grid-template-areas names each area's lines
  "name-start" and "name-end". An item's grid-row/column-start and -end
  are resolved against those: a number (from the end when negative), a
  name (an area's line, or the first line of that name), a number with a
  name (the Nth line of that name, counted from the end when negative,
  the implicit lines beyond the explicit grid all taking the name), a
  span of lines or of named lines, or auto. Lines before the explicit
  grid make leading implicit tracks. Items left with an auto position
  go through the auto-placement algorithm, sparse (a cursor that only
  moves forward) or dense (each search from the start of the grid), in
  rows or in columns.
}
unit Web.Layout.GridPlacement;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils, Css.ComputedStyle, Web.Layout.Boxes;

type
  { The names of each line, indexed by line (0 the first). }
  TGridLineNames = array of TStringArray;

  TGridArea = record
    Name: string;
    RowStart, RowEnd, ColumnStart, ColumnEnd: Integer;
  end;

  TGridItem = record
    Box: TLayoutBox;
    Order: Integer;
    { 0 based, end exclusive, from the first track of the whole grid
      (leading implicit tracks included) once placed. }
    RowStart, RowEnd, ColumnStart, ColumnEnd: Integer;
  end;
  TGridItemArray = array of TGridItem;

  TGridPlacement = record
    Areas: array of TGridArea;
    ColumnNames, RowNames: TGridLineNames;
    ExplicitColumns, ExplicitRows: Integer;
    ColumnFlow, Dense: Boolean;
    { Set by PlaceGridItems: implicit tracks before the explicit grid and
      the tracks of the whole grid. }
    LeadingColumns, LeadingRows: Integer;
    ColumnCount, RowCount: Integer;
  end;

{ grid-template-areas into Placement.Areas. }
procedure ReadGridAreas(Style: TCssComputedStyle; var Placement: TGridPlacement);
{ grid-auto-flow into ColumnFlow and Dense. }
procedure ReadGridAutoFlow(Style: TCssComputedStyle; var Placement: TGridPlacement);
{ Adds Name to line Line of Names. }
procedure AddLineName(var Names: TGridLineNames; Line: Integer; const Name: string);
{ Resolves every item's lines and auto-places the rest; the explicit
  counts and names must be set. }
procedure PlaceGridItems(var Placement: TGridPlacement; var Items: TGridItemArray);

implementation

uses
  Math, Css.ComputedValues, Css.Values, Css.Keywords, Css.PropertyIds;

type
  { A grid-*-start or -end value taken apart. }
  TLineValue = record
    IsAuto, IsSpan: Boolean;
    Number: Integer;
    Name: string;
  end;

procedure AddLineName(var Names: TGridLineNames; Line: Integer; const Name: string);
var
  Index: Integer;
begin
  if Line < 0 then
    Exit;
  if Length(Names) <= Line then
    SetLength(Names, Line + 1);
  for Index := 0 to High(Names[Line]) do
    if Names[Line][Index] = Name then
      Exit;
  SetLength(Names[Line], Length(Names[Line]) + 1);
  Names[Line][High(Names[Line])] := Name;
end;

procedure ReadGridAreas(Style: TCssComputedStyle; var Placement: TGridPlacement);
var
  Value: PCssComputedValue;
  Rows: TCssValue;
  Row, Column, RowCount, Found, Index: Integer;
  Text, Name: string;
  Names: TStringArray;
begin
  Placement.Areas := nil;
  Value := Style.Value(cpGridTemplateAreas);
  if (Value^.Kind <> cvValue) or (Value^.Data = nil) then
    Exit;
  Rows := Value^.Data;
  if Rows.Kind = vkList then
    RowCount := Rows.Count
  else
    RowCount := 1;
  for Row := 0 to RowCount - 1 do
  begin
    if Rows.Kind = vkList then
      Text := Rows.Items[Row].Text
    else
      Text := Rows.Text;
    Names := Text.Split([' ', #9, #10], TStringSplitOptions.ExcludeEmpty);
    for Column := 0 to High(Names) do
    begin
      Name := Names[Column];
      if (Name = '') or (Name[1] = '.') then
        Continue;
      Found := -1;
      for Index := 0 to High(Placement.Areas) do
        if Placement.Areas[Index].Name = Name then
          Found := Index;
      if Found < 0 then
      begin
        SetLength(Placement.Areas, Length(Placement.Areas) + 1);
        Found := High(Placement.Areas);
        Placement.Areas[Found].Name := Name;
        Placement.Areas[Found].RowStart := Row;
        Placement.Areas[Found].ColumnStart := Column;
        Placement.Areas[Found].RowEnd := Row + 1;
        Placement.Areas[Found].ColumnEnd := Column + 1;
      end;
      Placement.Areas[Found].RowEnd := Max(Placement.Areas[Found].RowEnd, Row + 1);
      Placement.Areas[Found].ColumnEnd := Max(Placement.Areas[Found].ColumnEnd, Column + 1);
    end;
  end;
end;

procedure ReadGridAutoFlow(Style: TCssComputedStyle; var Placement: TGridPlacement);
var
  Value: PCssComputedValue;
  Index: Integer;

  procedure Take(Keyword: Integer);
  begin
    if Keyword = Ord(kwColumn) then
      Placement.ColumnFlow := True
    else if Keyword = Ord(kwDense) then
      Placement.Dense := True;
  end;

begin
  Placement.ColumnFlow := False;
  Placement.Dense := False;
  Value := Style.Value(cpGridAutoFlow);
  if Value^.Kind = cvKeyword then
    Take(Value^.Keyword)
  else if (Value^.Kind = cvValue) and (Value^.Data <> nil) then
  begin
    if Value^.Data.Kind = vkKeyword then
      Take(Ord(Value^.Data.Keyword))
    else
      for Index := 0 to Value^.Data.Count - 1 do
        if Value^.Data.Items[Index].Kind = vkKeyword then
          Take(Ord(Value^.Data.Items[Index].Keyword));
  end;
end;

function ReadLineValue(Value: PCssComputedValue): TLineValue;
var
  Data, Item: TCssValue;
  Index: Integer;

  procedure TakePart(Part: TCssValue);
  begin
    if Part.IsKeyword(kwSpan) then
      Result.IsSpan := True
    else if Part.Kind in [vkInteger, vkNumber] then
      Result.Number := Round(Part.Number)
    else if Part.Kind = vkCustomIdent then
      Result.Name := Part.Text;
  end;

begin
  Result := Default(TLineValue);
  Result.IsAuto := True;
  case Value^.Kind of
    cvInteger, cvNumber:
      Result.Number := Round(Value^.Number);
    cvValue:
      begin
        Data := Value^.Data;
        if Data = nil then
          Exit;
        if Data.Kind = vkList then
          for Index := 0 to Data.Count - 1 do
          begin
            Item := Data.Items[Index];
            TakePart(Item);
          end
        else
          TakePart(Data);
      end;
  else
    Exit;
  end;
  if Result.IsSpan then
  begin
    Result.IsAuto := False;
    if Result.Number <= 0 then
      Result.Number := 1;
  end
  else
    Result.IsAuto := (Result.Number = 0) and (Result.Name = '');
end;

function HasName(const Names: TGridLineNames; Line: Integer; const Name: string): Boolean;
var
  Index: Integer;
begin
  if (Line < 0) or (Line > High(Names)) then
    Exit(False);
  for Index := 0 to High(Names[Line]) do
    if Names[Line][Index] = Name then
      Exit(True);
  Result := False;
end;

{ The Nth line named Name (from the end when Nth is negative), the lines
  beyond the explicit grid (0 .. ExplicitCount) all taking the name. }
function NthNamedLine(const Names: TGridLineNames; ExplicitCount: Integer; const Name: string; Nth: Integer): Integer;
var
  Line, Seen: Integer;
begin
  Seen := 0;
  if Nth > 0 then
  begin
    for Line := 0 to ExplicitCount do
      if HasName(Names, Line, Name) then
      begin
        Inc(Seen);
        if Seen = Nth then
          Exit(Line);
      end;
    Result := ExplicitCount + (Nth - Seen);
  end
  else
  begin
    for Line := ExplicitCount downto 0 do
      if HasName(Names, Line, Name) then
      begin
        Inc(Seen);
        if Seen = -Nth then
          Exit(Line);
      end;
    Result := -(-Nth - Seen);
  end;
end;

{ The line Span named lines (or lines) away from From, forwards or
  backwards, the implicit lines taking any name. }
function SpanLine(const Names: TGridLineNames; ExplicitCount: Integer; const Name: string; Span, From: Integer;
  Forwards: Boolean): Integer;
var
  Seen: Integer;
begin
  if Name = '' then
  begin
    if Forwards then
      Exit(From + Span);
    Exit(From - Span);
  end;
  Seen := 0;
  Result := From;
  repeat
    if Forwards then
      Inc(Result)
    else
      Dec(Result);
    if (Result < 0) or (Result > ExplicitCount) or HasName(Names, Result, Name) then
      Inc(Seen);
  until Seen >= Span;
end;

{ A definite line for a value that is neither auto nor a span. }
function DefiniteLine(const Placement: TGridPlacement; const Line: TLineValue; IsRow, IsStart: Boolean): Integer;
var
  Names: TGridLineNames;
  ExplicitCount, Index: Integer;
  Suffix: string;
begin
  if IsRow then
  begin
    Names := Placement.RowNames;
    ExplicitCount := Placement.ExplicitRows;
  end
  else
  begin
    Names := Placement.ColumnNames;
    ExplicitCount := Placement.ExplicitColumns;
  end;
  if Line.Name = '' then
  begin
    if Line.Number > 0 then
      Exit(Line.Number - 1);
    Exit(ExplicitCount + 1 + Line.Number);
  end;
  if Line.Number <> 0 then
    Exit(NthNamedLine(Names, ExplicitCount, Line.Name, Line.Number));
  { A name alone: name-start or name-end first (an area's lines), then
    the name itself, else as if "1 name". }
  if IsStart then
    Suffix := '-start'
  else
    Suffix := '-end';
  for Index := 0 to ExplicitCount do
    if HasName(Names, Index, Line.Name + Suffix) then
      Exit(Index);
  for Index := 0 to ExplicitCount do
    if HasName(Names, Index, Line.Name) then
      Exit(Index);
  Result := ExplicitCount + 1;
end;

{ Start and Finish of an item on one axis: lines (Finish > Start), or
  Start = Low(Integer) and Finish the span for an auto position. }
procedure ResolveAxis(const Placement: TGridPlacement; Box: TLayoutBox; IsRow: Boolean; out Start, Finish: Integer);
var
  StartValue, EndValue: TLineValue;
  Names: TGridLineNames;
  ExplicitCount, Swap: Integer;
begin
  if IsRow then
  begin
    StartValue := ReadLineValue(Box.Style.Value(cpGridRowStart));
    EndValue := ReadLineValue(Box.Style.Value(cpGridRowEnd));
    Names := Placement.RowNames;
    ExplicitCount := Placement.ExplicitRows;
  end
  else
  begin
    StartValue := ReadLineValue(Box.Style.Value(cpGridColumnStart));
    EndValue := ReadLineValue(Box.Style.Value(cpGridColumnEnd));
    Names := Placement.ColumnNames;
    ExplicitCount := Placement.ExplicitColumns;
  end;
  { Two spans: the end's goes. A named span against auto: span 1. }
  if StartValue.IsSpan and EndValue.IsSpan then
    EndValue.IsAuto := True;
  if StartValue.IsAuto or StartValue.IsSpan then
  begin
    if EndValue.IsAuto or EndValue.IsSpan then
    begin
      Start := Low(Integer);
      Finish := 1;
      if StartValue.IsSpan and (StartValue.Name = '') then
        Finish := StartValue.Number
      else if EndValue.IsSpan and (EndValue.Name = '') then
        Finish := EndValue.Number;
      Exit;
    end;
    Finish := DefiniteLine(Placement, EndValue, IsRow, False);
    if StartValue.IsSpan then
      Start := SpanLine(Names, ExplicitCount, StartValue.Name, StartValue.Number, Finish, False)
    else
      Start := Finish - 1;
    Exit;
  end;
  Start := DefiniteLine(Placement, StartValue, IsRow, True);
  if EndValue.IsAuto then
    Finish := Start + 1
  else if EndValue.IsSpan then
    Finish := SpanLine(Names, ExplicitCount, EndValue.Name, EndValue.Number, Start, True)
  else
  begin
    Finish := DefiniteLine(Placement, EndValue, IsRow, False);
    if Finish < Start then
    begin
      Swap := Start;
      Start := Finish;
      Finish := Swap;
    end
    else if Finish = Start then
      Finish := Start + 1;
  end;
end;

type
  TOccupancy = record
    Cells: array of array of Boolean;
  end;

function IsFree(const Grid: TOccupancy; Row, Column, RowSpan, ColumnSpan: Integer): Boolean;
var
  R, C: Integer;
begin
  for R := Row to Row + RowSpan - 1 do
    if R < Length(Grid.Cells) then
      for C := Column to Column + ColumnSpan - 1 do
        if (C < Length(Grid.Cells[R])) and Grid.Cells[R][C] then
          Exit(False);
  Result := True;
end;

procedure Occupy(var Grid: TOccupancy; Row, Column, RowSpan, ColumnSpan: Integer);
var
  R, C: Integer;
begin
  if Length(Grid.Cells) < Row + RowSpan then
    SetLength(Grid.Cells, Row + RowSpan);
  for R := Row to Row + RowSpan - 1 do
  begin
    if Length(Grid.Cells[R]) < Column + ColumnSpan then
      SetLength(Grid.Cells[R], Column + ColumnSpan);
    for C := Column to Column + ColumnSpan - 1 do
      Grid.Cells[R][C] := True;
  end;
end;

{ An item's lines on the major axis (rows in row flow) and the minor one. }
procedure GetAxes(const Item: TGridItem; ColumnFlow: Boolean; out MajorStart, MajorEnd, MinorStart, MinorEnd: Integer);
begin
  if ColumnFlow then
  begin
    MajorStart := Item.ColumnStart;
    MajorEnd := Item.ColumnEnd;
    MinorStart := Item.RowStart;
    MinorEnd := Item.RowEnd;
  end
  else
  begin
    MajorStart := Item.RowStart;
    MajorEnd := Item.RowEnd;
    MinorStart := Item.ColumnStart;
    MinorEnd := Item.ColumnEnd;
  end;
end;

procedure SetAxes(var Item: TGridItem; ColumnFlow: Boolean; MajorStart, MajorEnd, MinorStart, MinorEnd: Integer);
begin
  if ColumnFlow then
  begin
    Item.ColumnStart := MajorStart;
    Item.ColumnEnd := MajorEnd;
    Item.RowStart := MinorStart;
    Item.RowEnd := MinorEnd;
  end
  else
  begin
    Item.RowStart := MajorStart;
    Item.RowEnd := MajorEnd;
    Item.ColumnStart := MinorStart;
    Item.ColumnEnd := MinorEnd;
  end;
end;

{ Free in an occupancy indexed (row, column) whatever the flow. }
function AxesFree(const Grid: TOccupancy; ColumnFlow: Boolean; Major, Minor, MajorSpan, MinorSpan: Integer): Boolean;
begin
  if ColumnFlow then
    Result := IsFree(Grid, Minor, Major, MinorSpan, MajorSpan)
  else
    Result := IsFree(Grid, Major, Minor, MajorSpan, MinorSpan);
end;

procedure PlaceGridItems(var Placement: TGridPlacement; var Items: TGridItemArray);
const
  AutoLine = Low(Integer);
var
  Index, MinorCount, Major, Minor, MajorSpan, MinorSpan, MajorStart, MajorEnd, MinorStart, MinorEnd: Integer;
  CursorMajor, CursorMinor: Integer;
  RowCursors: array of Integer;
  Grid: TOccupancy;
  ColumnFlow: Boolean;
begin
  ColumnFlow := Placement.ColumnFlow;
  for Index := 0 to High(Items) do
  begin
    ResolveAxis(Placement, Items[Index].Box, True, Items[Index].RowStart, Items[Index].RowEnd);
    ResolveAxis(Placement, Items[Index].Box, False, Items[Index].ColumnStart, Items[Index].ColumnEnd);
  end;
  { Leading implicit tracks for lines before the explicit grid. }
  Placement.LeadingColumns := 0;
  Placement.LeadingRows := 0;
  for Index := 0 to High(Items) do
  begin
    if Items[Index].ColumnStart <> AutoLine then
      Placement.LeadingColumns := Max(Placement.LeadingColumns, -Items[Index].ColumnStart);
    if Items[Index].RowStart <> AutoLine then
      Placement.LeadingRows := Max(Placement.LeadingRows, -Items[Index].RowStart);
  end;
  { A grid too large to lay out sensibly is clamped (Gecko clamps lines
    to 10000). }
  Placement.LeadingColumns := Min(Placement.LeadingColumns, 1000);
  Placement.LeadingRows := Min(Placement.LeadingRows, 1000);
  for Index := 0 to High(Items) do
  begin
    if Items[Index].ColumnStart <> AutoLine then
    begin
      Inc(Items[Index].ColumnStart, Placement.LeadingColumns);
      Inc(Items[Index].ColumnEnd, Placement.LeadingColumns);
      Items[Index].ColumnStart := EnsureRange(Items[Index].ColumnStart, 0, 10000);
      Items[Index].ColumnEnd := EnsureRange(Items[Index].ColumnEnd, Items[Index].ColumnStart + 1, 10001);
    end
    else
      Items[Index].ColumnEnd := EnsureRange(Items[Index].ColumnEnd, 1, 1000);
    if Items[Index].RowStart <> AutoLine then
    begin
      Inc(Items[Index].RowStart, Placement.LeadingRows);
      Inc(Items[Index].RowEnd, Placement.LeadingRows);
      Items[Index].RowStart := EnsureRange(Items[Index].RowStart, 0, 10000);
      Items[Index].RowEnd := EnsureRange(Items[Index].RowEnd, Items[Index].RowStart + 1, 10001);
    end
    else
      Items[Index].RowEnd := EnsureRange(Items[Index].RowEnd, 1, 1000);
  end;
  Grid := Default(TOccupancy);
  { 1. Items with both positions definite. }
  for Index := 0 to High(Items) do
    with Items[Index] do
      if (RowStart <> AutoLine) and (ColumnStart <> AutoLine) then
        Occupy(Grid, RowStart, ColumnStart, RowEnd - RowStart, ColumnEnd - ColumnStart);
  { 2. Items locked to a major track (a row in row flow): along it from
    the start (dense) or past the items this step put there (sparse). }
  RowCursors := nil;
  for Index := 0 to High(Items) do
  begin
    GetAxes(Items[Index], ColumnFlow, MajorStart, MajorEnd, MinorStart, MinorEnd);
    if (MajorStart = AutoLine) or (MinorStart <> AutoLine) then
      Continue;
    MinorSpan := MinorEnd;
    if Length(RowCursors) <= MajorStart then
      SetLength(RowCursors, MajorStart + 1);
    Minor := 0;
    if not Placement.Dense then
      Minor := RowCursors[MajorStart];
    while not AxesFree(Grid, ColumnFlow, MajorStart, Minor, MajorEnd - MajorStart, MinorSpan) do
      Inc(Minor);
    RowCursors[MajorStart] := Minor + MinorSpan;
    SetAxes(Items[Index], ColumnFlow, MajorStart, MajorEnd, Minor, Minor + MinorSpan);
    with Items[Index] do
      Occupy(Grid, RowStart, ColumnStart, RowEnd - RowStart, ColumnEnd - ColumnStart);
  end;
  { 3. The minor axis' tracks: the explicit ones, those items reach,
    and the spans of the items still to place. }
  if ColumnFlow then
    MinorCount := Placement.LeadingRows + Placement.ExplicitRows
  else
    MinorCount := Placement.LeadingColumns + Placement.ExplicitColumns;
  for Index := 0 to High(Items) do
  begin
    GetAxes(Items[Index], ColumnFlow, MajorStart, MajorEnd, MinorStart, MinorEnd);
    { MinorEnd is the span of an auto position. }
    MinorCount := Max(MinorCount, MinorEnd);
  end;
  MinorCount := Max(MinorCount, 1);
  { 4. The rest, by the cursor. }
  CursorMajor := 0;
  CursorMinor := 0;
  for Index := 0 to High(Items) do
  begin
    GetAxes(Items[Index], ColumnFlow, MajorStart, MajorEnd, MinorStart, MinorEnd);
    if MajorStart <> AutoLine then
      Continue;
    MajorSpan := MajorEnd;
    if Placement.Dense then
    begin
      CursorMajor := 0;
      CursorMinor := 0;
    end;
    if MinorStart <> AutoLine then
    begin
      { A definite minor position: the next major track there that fits. }
      if not Placement.Dense and (MinorStart < CursorMinor) then
        Inc(CursorMajor);
      Major := CursorMajor;
      while not AxesFree(Grid, ColumnFlow, Major, MinorStart, MajorSpan, MinorEnd - MinorStart) do
        Inc(Major);
      SetAxes(Items[Index], ColumnFlow, Major, Major + MajorSpan, MinorStart, MinorEnd);
      CursorMajor := Major;
      CursorMinor := MinorEnd;
    end
    else
    begin
      MinorSpan := MinorEnd;
      Major := CursorMajor;
      Minor := CursorMinor;
      repeat
        if Minor + MinorSpan > MinorCount then
        begin
          Minor := 0;
          Inc(Major);
          Continue;
        end;
        if AxesFree(Grid, ColumnFlow, Major, Minor, MajorSpan, MinorSpan) then
          Break;
        Inc(Minor);
      until False;
      SetAxes(Items[Index], ColumnFlow, Major, Major + MajorSpan, Minor, Minor + MinorSpan);
      CursorMajor := Major;
      CursorMinor := Minor + MinorSpan;
    end;
    with Items[Index] do
      Occupy(Grid, RowStart, ColumnStart, RowEnd - RowStart, ColumnEnd - ColumnStart);
  end;
  Placement.ColumnCount := Placement.LeadingColumns + Placement.ExplicitColumns;
  Placement.RowCount := Placement.LeadingRows + Placement.ExplicitRows;
  for Index := 0 to High(Items) do
  begin
    Placement.ColumnCount := Max(Placement.ColumnCount, Items[Index].ColumnEnd);
    Placement.RowCount := Max(Placement.RowCount, Items[Index].RowEnd);
  end;
end;

end.
