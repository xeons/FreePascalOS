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
  Web.Layout.Values, Web.Layout.Sizing, Web.Layout.Dispatch, Web.Layout.GridPlacement;

type
  TTrackKind = (tkFixed, tkPercent, tkFlex, tkAuto, tkMinContent, tkMaxContent, tkFitContent);

  TTrackSize = record
    MinKind, MaxKind: TTrackKind;
    MinValue, MaxValue: Single;
  end;

  TTrack = record
    Size: TTrackSize;
    Base, Limit: Single;
    Position: Single;
    { Made by repeat(auto-fit, ...), and collapsed for holding no item
      (its size and the gaps beside it are zero). }
    AutoFit, Collapsed: Boolean;
  end;
  TTrackArray = array of TTrack;

  TGridState = record
    Box: TLayoutBox;
    Input: TLayoutInput;
    Columns, Rows: TTrackArray;
    Placement: TGridPlacement;
    Items: TGridItemArray;
    ColumnGap, RowGap: Single;
  end;

function SizeFromValue(Value: TCssValue; Basis: Single): TTrackSize;

  procedure One(Item: TCssValue; out Kind: TTrackKind; out Amount: Single);
  begin
    Kind := tkAuto;
    Amount := 0;
    if Item = nil then
      Exit;
    case Item.Kind of
      vkDimension:
        if Item.UnitValue = cuFr then
        begin
          Kind := tkFlex;
          Amount := Item.Number;
        end
        else
        begin
          Kind := tkFixed;
          Amount := Item.Number;
        end;
      vkNumber, vkInteger:
        begin
          Kind := tkFixed;
          Amount := Item.Number;
        end;
      vkPercentage:
        if Basis >= 0 then
        begin
          Kind := tkFixed;
          Amount := Item.Number * Basis / 100;
        end;
      { calc(), min(), max() and clamp() left with a percentage when
        computed: a length once the basis is known (auto before, as a
        plain percentage). }
      vkCalc:
        if (Basis >= 0) or not Item.Calc.HasPercentage then
        begin
          Kind := tkFixed;
          Amount := Max(0, ResolveComputed(ComputedCalc(Item), Max(Basis, 0)));
        end;
      vkKeyword:
        case Item.Keyword of
          kwMinContent: Kind := tkMinContent;
          kwMaxContent: Kind := tkMaxContent;
        end;
    end;
  end;

begin
  Result.MinKind := tkAuto;
  Result.MaxKind := tkAuto;
  Result.MinValue := 0;
  Result.MaxValue := 0;
  if Value = nil then
    Exit;
  if (Value.Kind = vkFunction) and (Value.Text = 'minmax') and (Value.Count >= 2) then
  begin
    One(Value.Items[0], Result.MinKind, Result.MinValue);
    One(Value.Items[1], Result.MaxKind, Result.MaxValue);
    if Result.MinKind = tkFlex then
      Result.MinKind := tkAuto;
  end
  else if (Value.Kind = vkFunction) and (Value.Text = 'fit-content') and (Value.Count >= 1) then
  begin
    Result.MinKind := tkAuto;
    Result.MaxKind := tkFitContent;
    One(Value.Items[0], Result.MinKind, Result.MaxValue);
    Result.MinKind := tkAuto;
  end
  else
  begin
    One(Value, Result.MinKind, Result.MinValue);
    Result.MaxKind := Result.MinKind;
    Result.MaxValue := Result.MinValue;
    { A flexible track's minimum is auto. }
    if Result.MinKind = tkFlex then
    begin
      Result.MinKind := tkAuto;
      Result.MinValue := 0;
    end;
  end;
end;

function IsLineNames(Value: TCssValue): Boolean;
begin
  Result := (Value.Kind = vkList) and (Value.Text = '[');
end;

procedure AddTrack(var Tracks: TTrackArray; const Size: TTrackSize);
begin
  SetLength(Tracks, Length(Tracks) + 1);
  Tracks[High(Tracks)].Size := Size;
end;

{ A repeated track's size for counting auto repetitions: its maximum
  when definite, else its minimum (CSS Grid 1 7.2.3.2). }
function RepetitionSize(const Size: TTrackSize): Single;
begin
  if Size.MaxKind = tkFixed then
    Result := Size.MaxValue
  else if Size.MinKind = tkFixed then
    Result := Size.MinValue
  else
    Result := 0;
  if (Size.MinKind = tkFixed) and (Size.MinValue > Result) then
    Result := Size.MinValue;
end;

{ The gaps between the tracks that are not collapsed. }
function GapCount(const Tracks: TTrackArray): Integer;
var
  Index: Integer;
begin
  Result := -1;
  for Index := 0 to High(Tracks) do
    if not Tracks[Index].Collapsed then
      Inc(Result);
  Result := Max(0, Result);
end;

{ The names in a [line names] list, given to line Line. }
procedure AddNames(var Names: TGridLineNames; Line: Integer; Value: TCssValue);
var
  Index: Integer;
begin
  for Index := 0 to Value.Count - 1 do
    if Value.Items[Index].Kind = vkCustomIdent then
      AddLineName(Names, Line, Value.Items[Index].Text);
end;

{ What the tracks of a template other than its auto repetition take,
  with a gap after each. }
function OtherTracksSize(List: TCssValue; Available, Gap: Single): Single;
var
  Index, Part, Times: Integer;
  Item, Inner: TCssValue;
begin
  Result := 0;
  for Index := 0 to List.Count - 1 do
  begin
    Item := List.Items[Index];
    if IsLineNames(Item) then
      Continue;
    if (Item.Kind = vkFunction) and (Item.Text = 'repeat') and (Item.Count >= 2) then
    begin
      if Item.Items[0].Kind = vkKeyword then
        Continue;
      Times := Max(1, Round(Item.Items[0].Number));
      Inner := Item.Items[1];
      if Inner.Kind = vkList then
      begin
        for Part := 0 to Inner.Count - 1 do
          if not IsLineNames(Inner.Items[Part]) then
            Result := Result + Times * (RepetitionSize(SizeFromValue(Inner.Items[Part], Available)) + Gap);
      end
      else
        Result := Result + Times * (RepetitionSize(SizeFromValue(Inner, Available)) + Gap);
    end
    else
      Result := Result + RepetitionSize(SizeFromValue(Item, Available)) + Gap;
  end;
end;

procedure ExpandTracks(Template: PCssComputedValue; Available, Gap: Single; var Tracks: TTrackArray;
  var Names: TGridLineNames);
var
  List, Item, Inner: TCssValue;
  Index, Repeat_, Count, Part, First: Integer;
  Pattern: array of TTrackSize;
  Used: Single;
  AutoRepeat: Boolean;
begin
  Tracks := nil;
  Names := nil;
  if Template^.Kind in [cvLength, cvPercentage, cvLengthPercentage, cvCalc] then
  begin
    { One track given as a plain length. }
    SetLength(Tracks, 1);
    Tracks[0].Size := SizeFromValue(nil, Available);
    if (Template^.Kind = cvLength) or (Available >= 0) then
    begin
      Tracks[0].Size.MinKind := tkFixed;
      Tracks[0].Size.MaxKind := tkFixed;
      Tracks[0].Size.MinValue := ResolveComputed(Template^, Max(Available, 0));
      Tracks[0].Size.MaxValue := Tracks[0].Size.MinValue;
    end;
    Exit;
  end;
  if (Template^.Kind <> cvValue) or (Template^.Data = nil) then
    Exit;
  List := Template^.Data;
  if List.Kind <> vkList then
  begin
    AddTrack(Tracks, SizeFromValue(List, Available));
    Exit;
  end;
  for Index := 0 to List.Count - 1 do
  begin
    Item := List.Items[Index];
    if IsLineNames(Item) then
    begin
      AddNames(Names, Length(Tracks), Item);
      Continue;
    end;
    if (Item.Kind = vkFunction) and (Item.Text = 'repeat') and (Item.Count >= 2) then
    begin
      Pattern := nil;
      Inner := Item.Items[1];
      if Inner.Kind = vkList then
      begin
        for Part := 0 to Inner.Count - 1 do
          if not IsLineNames(Inner.Items[Part]) then
          begin
            SetLength(Pattern, Length(Pattern) + 1);
            Pattern[High(Pattern)] := SizeFromValue(Inner.Items[Part], Available);
          end;
      end
      else
      begin
        SetLength(Pattern, 1);
        Pattern[0] := SizeFromValue(Inner, Available);
      end;
      if Length(Pattern) = 0 then
        Continue;
      AutoRepeat := Item.Items[0].Kind = vkKeyword;
      if AutoRepeat then
      begin
        { As many as fit in the available size beside the other tracks
          (at least one). }
        Used := 0;
        for Part := 0 to High(Pattern) do
          Used := Used + Max(RepetitionSize(Pattern[Part]), 1) + Gap;
        if (Available > 0) and (Used > 0) then
          Count := Max(1, Floor((Available - OtherTracksSize(List, Available, Gap) + Gap) / Used))
        else
          Count := 1;
      end
      else
        Count := Max(1, Round(Item.Items[0].Number));
      First := Length(Tracks);
      for Repeat_ := 1 to Count do
      begin
        Part := 0;
        if Inner.Kind = vkList then
        begin
          for Part := 0 to Inner.Count - 1 do
            if IsLineNames(Inner.Items[Part]) then
              AddNames(Names, Length(Tracks), Inner.Items[Part])
            else
              AddTrack(Tracks, SizeFromValue(Inner.Items[Part], Available));
        end
        else
          AddTrack(Tracks, Pattern[0]);
      end;
      if AutoRepeat and Item.Items[0].IsKeyword(kwAutoFit) then
        for Part := First to High(Tracks) do
          Tracks[Part].AutoFit := True;
    end
    else
      AddTrack(Tracks, SizeFromValue(Item, Available));
  end;
end;

function AutoSizes(Value: PCssComputedValue; Available: Single): TTrackArray;
var
  Names: TGridLineNames;
begin
  Result := nil;
  if Value^.Kind = cvKeyword then
  begin
    SetLength(Result, 1);
    Result[0].Size := SizeFromValue(nil, Available);
    Exit;
  end;
  ExpandTracks(Value, Available, 0, Result, Names);
  if Length(Result) = 0 then
  begin
    SetLength(Result, 1);
    Result[0].Size := SizeFromValue(nil, Available);
  end;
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

{ The tracks of the whole grid: Leading implicit tracks, the explicit
  ones, then implicit ones up to Count, the implicit ones repeating the
  grid-auto-rows/columns pattern from the explicit grid outwards. }
procedure AddImplicitTracks(var Tracks: TTrackArray; Leading, Count: Integer; const Pattern: TTrackArray);
var
  Explicit: TTrackArray;
  Index, Length_, Distance: Integer;
begin
  Explicit := Tracks;
  Length_ := Length(Pattern);
  SetLength(Tracks, Max(Count, Leading + Length(Explicit)));
  for Index := 0 to Leading - 1 do
  begin
    Distance := Leading - Index;
    Tracks[Index] := Default(TTrack);
    Tracks[Index].Size := Pattern[(Length_ - Distance mod Length_) mod Length_].Size;
  end;
  for Index := 0 to High(Explicit) do
    Tracks[Leading + Index] := Explicit[Index];
  for Index := Leading + Length(Explicit) to High(Tracks) do
  begin
    Tracks[Index] := Default(TTrack);
    Tracks[Index].Size := Pattern[(Index - Leading - Length(Explicit)) mod Length_].Size;
  end;
end;

{ repeat(auto-fit) tracks no item is in collapse. }
procedure CollapseEmptyTracks(var Tracks: TTrackArray; const Items: TGridItemArray; IsRow: Boolean);
var
  Track, Index: Integer;
  Used: Boolean;
begin
  for Track := 0 to High(Tracks) do
  begin
    if not Tracks[Track].AutoFit then
      Continue;
    Used := False;
    for Index := 0 to High(Items) do
      if IsRow then
        Used := Used or ((Items[Index].RowStart <= Track) and (Track < Items[Index].RowEnd))
      else
        Used := Used or ((Items[Index].ColumnStart <= Track) and (Track < Items[Index].ColumnEnd));
    if Used then
      Continue;
    Tracks[Track].Collapsed := True;
    Tracks[Track].Size.MinKind := tkFixed;
    Tracks[Track].Size.MaxKind := tkFixed;
    Tracks[Track].Size.MinValue := 0;
    Tracks[Track].Size.MaxValue := 0;
  end;
end;

{ The explicit grid, the items placed in it and the implicit tracks;
  ColumnWidth and RowHeight the grid's content size (Indefinite when not
  known). }
procedure BuildGrid(var State: TGridState; ColumnWidth, RowHeight: Single);
var
  Style: TCssComputedStyle;
  AutoColumnSizes, AutoRowSizes: TTrackArray;
  Index: Integer;
begin
  Style := State.Box.Style;
  ReadGridAutoFlow(Style, State.Placement);
  ReadGridAreas(Style, State.Placement);
  ExpandTracks(Style.Value(cpGridTemplateColumns), ColumnWidth, State.ColumnGap, State.Columns,
    State.Placement.ColumnNames);
  ExpandTracks(Style.Value(cpGridTemplateRows), RowHeight, State.RowGap, State.Rows, State.Placement.RowNames);
  for Index := 0 to High(State.Placement.Areas) do
    with State.Placement.Areas[Index] do
    begin
      while Length(State.Columns) < ColumnEnd do
        AddTrack(State.Columns, SizeFromValue(nil, -1));
      while Length(State.Rows) < RowEnd do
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
  AddImplicitTracks(State.Columns, State.Placement.LeadingColumns, State.Placement.ColumnCount, AutoColumnSizes);
  AddImplicitTracks(State.Rows, State.Placement.LeadingRows, State.Placement.RowCount, AutoRowSizes);
  CollapseEmptyTracks(State.Columns, State.Items, False);
  CollapseEmptyTracks(State.Rows, State.Items, True);
end;

function IsIntrinsic(Kind: TTrackKind): Boolean; inline;
begin
  Result := Kind in [tkAuto, tkMinContent, tkMaxContent, tkFitContent];
end;

{ Sizes Tracks for the items' contributions (MinSizes, MaxSizes per item
  along this axis) in Available (-1 indefinite). }
procedure SizeTracks(var Tracks: TTrackArray; const Starts, Ends: array of Integer; const MinSizes,
  MaxSizes: array of Single; Available, Gap: Single; Stretch: Boolean; MinContent: Boolean = False);
var
  Index, Item, Track, Count, FlexibleCount: Integer;
  Need, Have, Extra, Free, FlexSum, FlexUnit, Used: Single;
  Done: Boolean;
  Guard: Integer;
begin
  for Index := 0 to High(Tracks) do
    with Tracks[Index] do
    begin
      if Size.MinKind = tkFixed then
        Base := Size.MinValue
      else
        Base := 0;
      if Size.MaxKind = tkFixed then
        Limit := Max(Size.MaxValue, Base)
      else if Size.MaxKind = tkFlex then
        Limit := Base
      else
        Limit := -1;
    end;
  { Items in one track. }
  for Item := 0 to High(Starts) do
  begin
    if Ends[Item] - Starts[Item] <> 1 then
      Continue;
    Track := Starts[Item];
    if IsIntrinsic(Tracks[Track].Size.MinKind) then
    begin
      if Tracks[Track].Size.MinKind = tkMaxContent then
        Tracks[Track].Base := Max(Tracks[Track].Base, MaxSizes[Item])
      else
        Tracks[Track].Base := Max(Tracks[Track].Base, MinSizes[Item]);
    end;
    if IsIntrinsic(Tracks[Track].Size.MaxKind) then
    begin
      if Tracks[Track].Size.MaxKind = tkMinContent then
        Tracks[Track].Limit := Max(Tracks[Track].Limit, MinSizes[Item])
      else if Tracks[Track].Size.MaxKind = tkFitContent then
        Tracks[Track].Limit := Max(Tracks[Track].Limit, Min(MaxSizes[Item], Max(MinSizes[Item],
          Tracks[Track].Size.MaxValue)))
      else
        Tracks[Track].Limit := Max(Tracks[Track].Limit, MaxSizes[Item]);
    end;
    { A flexible track's minimum came from its min sizing function above
      (auto: the content's; minmax(0, 1fr): none). }
  end;
  { Items spanning several tracks spread what they need. }
  for Item := 0 to High(Starts) do
  begin
    if Ends[Item] - Starts[Item] <= 1 then
      Continue;
    Have := Gap * (Ends[Item] - Starts[Item] - 1);
    Count := 0;
    for Track := Starts[Item] to Ends[Item] - 1 do
    begin
      Have := Have + Tracks[Track].Base;
      if IsIntrinsic(Tracks[Track].Size.MinKind) then
        Inc(Count);
    end;
    Need := MinSizes[Item];
    if (Need > Have) and (Count > 0) then
    begin
      Extra := (Need - Have) / Count;
      for Track := Starts[Item] to Ends[Item] - 1 do
        if IsIntrinsic(Tracks[Track].Size.MinKind) then
          Tracks[Track].Base := Tracks[Track].Base + Extra;
    end;
  end;
  { And their max-content contributions raise the growth limits of the
    tracks with an intrinsic maximum (an infinite limit counted as the
    base size). }
  for Item := 0 to High(Starts) do
  begin
    if Ends[Item] - Starts[Item] <= 1 then
      Continue;
    Have := Gap * (Ends[Item] - Starts[Item] - 1);
    Count := 0;
    for Track := Starts[Item] to Ends[Item] - 1 do
    begin
      if Tracks[Track].Limit >= 0 then
        Have := Have + Max(Tracks[Track].Limit, Tracks[Track].Base)
      else
        Have := Have + Tracks[Track].Base;
      if IsIntrinsic(Tracks[Track].Size.MaxKind) then
        Inc(Count);
    end;
    Need := MaxSizes[Item];
    if (Need > Have) and (Count > 0) then
    begin
      Extra := (Need - Have) / Count;
      for Track := Starts[Item] to Ends[Item] - 1 do
        if IsIntrinsic(Tracks[Track].Size.MaxKind) then
          Tracks[Track].Limit := Max(Tracks[Track].Limit, Tracks[Track].Base) + Extra;
    end;
  end;
  for Index := 0 to High(Tracks) do
    if (Tracks[Index].Limit >= 0) and (Tracks[Index].Limit < Tracks[Index].Base) then
      Tracks[Index].Limit := Tracks[Index].Base;
  { Grow intrinsic tracks towards their limits while there is room. }
  Used := Gap * GapCount(Tracks);
  for Index := 0 to High(Tracks) do
    Used := Used + Tracks[Index].Base;
  if Available >= 0 then
    Free := Available - Used
  else if MinContent then
    Free := 0
  else
    Free := 1e9;
  Guard := 0;
  while (Free > 0.01) and (Guard < 20) do
  begin
    Inc(Guard);
    Count := 0;
    for Index := 0 to High(Tracks) do
      if (Tracks[Index].Size.MaxKind <> tkFlex) and (Tracks[Index].Limit > Tracks[Index].Base + 0.01) then
        Inc(Count);
    if Count = 0 then
      Break;
    Extra := Free / Count;
    Done := True;
    for Index := 0 to High(Tracks) do
      if (Tracks[Index].Size.MaxKind <> tkFlex) and (Tracks[Index].Limit > Tracks[Index].Base + 0.01) then
      begin
        Have := Min(Extra, Tracks[Index].Limit - Tracks[Index].Base);
        Tracks[Index].Base := Tracks[Index].Base + Have;
        Free := Free - Have;
        Done := False;
      end;
    if Done then
      Break;
  end;
  { Under a min-content constraint the fr is zero: flexible tracks keep
    their base sizes. }
  if (Available < 0) and MinContent then
    Exit;
  if Available < 0 then
  begin
    { Indefinite: flexible tracks take their items' sizes in proportion. }
    FlexUnit := 0;
    for Index := 0 to High(Tracks) do
      if (Tracks[Index].Size.MaxKind = tkFlex) and (Tracks[Index].Size.MaxValue > 0) then
        FlexUnit := Max(FlexUnit, Tracks[Index].Base / Max(1, Tracks[Index].Size.MaxValue));
    { And the fr each item crossing flexible tracks needs for its
      max-content contribution (CSS Grid 1 12.7.1 with the item's
      tracks and that space to fill). }
    for Item := 0 to High(Starts) do
    begin
      FlexSum := 0;
      Need := MaxSizes[Item] - Gap * (Ends[Item] - Starts[Item] - 1);
      for Track := Starts[Item] to Ends[Item] - 1 do
        if Tracks[Track].Size.MaxKind = tkFlex then
          FlexSum := FlexSum + Tracks[Track].Size.MaxValue
        else
          Need := Need - Tracks[Track].Base;
      if FlexSum > 0 then
        FlexUnit := Max(FlexUnit, Need / Max(1, FlexSum));
    end;
    for Index := 0 to High(Tracks) do
      if Tracks[Index].Size.MaxKind = tkFlex then
        Tracks[Index].Base := Max(Tracks[Index].Base, FlexUnit * Tracks[Index].Size.MaxValue);
    Exit;
  end;
  { fr tracks share the rest; one whose minimum is larger keeps it. }
  Free := Available - Gap * GapCount(Tracks);
  FlexSum := 0;
  FlexibleCount := 0;
  for Index := 0 to High(Tracks) do
    if Tracks[Index].Size.MaxKind = tkFlex then
    begin
      FlexSum := FlexSum + Tracks[Index].Size.MaxValue;
      Inc(FlexibleCount);
    end
    else
      Free := Free - Tracks[Index].Base;
  if FlexibleCount > 0 then
  begin
    Guard := 0;
    repeat
      Inc(Guard);
      if FlexSum < 1 then
        FlexUnit := Max(0, Free)
      else
        FlexUnit := Max(0, Free) / FlexSum;
      Done := True;
      for Index := 0 to High(Tracks) do
        if (Tracks[Index].Size.MaxKind = tkFlex) and (Tracks[Index].Limit >= 0) and
           (Tracks[Index].Base > FlexUnit * Tracks[Index].Size.MaxValue + 0.01) then
        begin
          { Too big to flex: treated as fixed. }
          Free := Free - Tracks[Index].Base;
          FlexSum := FlexSum - Tracks[Index].Size.MaxValue;
          Tracks[Index].Limit := -2;
          Done := False;
        end;
    until Done or (Guard > 20);
    for Index := 0 to High(Tracks) do
      if (Tracks[Index].Size.MaxKind = tkFlex) and (Tracks[Index].Limit <> -2) then
        Tracks[Index].Base := FlexUnit * Tracks[Index].Size.MaxValue;
  end
  else if Stretch then
  begin
    { Stretch auto tracks by what is left. }
    Count := 0;
    for Index := 0 to High(Tracks) do
      if Tracks[Index].Size.MaxKind = tkAuto then
        Inc(Count);
    if (Count > 0) and (Free > 0) then
      for Index := 0 to High(Tracks) do
        if Tracks[Index].Size.MaxKind = tkAuto then
          Tracks[Index].Base := Tracks[Index].Base + Free / Count;
  end;
end;

procedure PositionTracks(var Tracks: TTrackArray; Gap, Available: Single; Distribution: TCssKeyword);
var
  Index: Integer;
  Started: Boolean;
  Shown: Integer;
  Used, Free, Position, Between: Single;
begin
  Shown := GapCount(Tracks) + 1;
  if Length(Tracks) = 0 then
    Shown := 0;
  Used := Gap * GapCount(Tracks);
  for Index := 0 to High(Tracks) do
    Used := Used + Tracks[Index].Base;
  Free := 0;
  if Available >= 0 then
    Free := Available - Used;
  Position := 0;
  Between := 0;
  if (Free > 0) and (Shown > 0) then
    case Distribution of
      kwCenter: Position := Free / 2;
      kwEnd, kwFlexEnd: Position := Free;
      kwSpaceBetween:
        if Shown > 1 then
          Between := Free / (Shown - 1);
      kwSpaceAround:
        begin
          Between := Free / Shown;
          Position := Between / 2;
        end;
      kwSpaceEvenly:
        begin
          Between := Free / (Shown + 1);
          Position := Between;
        end;
    end;
  Started := False;
  for Index := 0 to High(Tracks) do
  begin
    if Tracks[Index].Collapsed then
    begin
      { At the end of the track before it, its gaps collapsed. }
      Tracks[Index].Position := Position;
      if Started then
        Tracks[Index].Position := Position - Gap - Between;
      Continue;
    end;
    Tracks[Index].Position := Position;
    Position := Position + Tracks[Index].Base + Gap + Between;
    Started := True;
  end;
end;

function TrackSpan(const Tracks: TTrackArray; Start, Finish: Integer): Single;
begin
  if Finish <= Start then
    Exit(0);
  Result := Tracks[Finish - 1].Position + Tracks[Finish - 1].Base - Tracks[Start].Position;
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

procedure LayoutGridContainer(Box: TLayoutBox; const Input: TLayoutInput);
var
  State: TGridState;
  Count, Index: Integer;
  Starts, Ends: array of Integer;
  MinSizes, MaxSizes: array of Single;
  ContentHeight, AreaWidth, AreaHeight, ItemWidth, ItemHeight, OffsetX, OffsetY, Free: Single;
  Item: ^TGridItem;
  ItemBox: TLayoutBox;
  JustifySelf, AlignSelf: TCssKeyword;
  StretchWidth, StretchHeight: Boolean;
  MinWidth, MaxWidth: Single;
  MeasuredWidth, MeasuredBaseline: Single;
  Baselines, Shims: array of Single;
  MeasuredHeights: array of Single;
  ItemInputs: array of TLayoutInput;
begin
  ComputeUsedWidth(Box, Input);
  Box.FirstBaseline := -1;
  Box.LastBaseline := -1;
  State := Default(TGridState);
  State.Box := Box;
  State.Input := Input;
  ContentHeight := DefiniteContentHeight(Box, Input);
  if IsAutoValue(Box.Style, cpColumnGap) then
    State.ColumnGap := 0
  else
    State.ColumnGap := LengthOf(Box.Style, cpColumnGap, Box.ContentWidth);
  if IsAutoValue(Box.Style, cpRowGap) then
    State.RowGap := 0
  else
    State.RowGap := LengthOf(Box.Style, cpRowGap, Max(ContentHeight, 0));
  BuildGrid(State, Box.ContentWidth, ContentHeight);
  Count := Length(State.Items);
  SetLength(Starts, Count);
  SetLength(Ends, Count);
  SetLength(MinSizes, Count);
  SetLength(MaxSizes, Count);
  SetLength(MeasuredHeights, Count);
  SetLength(ItemInputs, Count);
  SetLength(Baselines, Count);
  SetLength(Shims, Count);
  { Columns from the items' min/max-content widths. }
  for Index := 0 to Count - 1 do
  begin
    Item := @State.Items[Index];
    ResolveBoxEdges(Item^.Box, Box.ContentWidth);
    IntrinsicWidths(Item^.Box, MinWidth, MaxWidth);
    Starts[Index] := Item^.ColumnStart;
    Ends[Index] := Item^.ColumnEnd;
    MinSizes[Index] := MinWidth + Item^.Box.Margin[sideLeft] + Item^.Box.Margin[sideRight];
    MaxSizes[Index] := MaxWidth + Item^.Box.Margin[sideLeft] + Item^.Box.Margin[sideRight];
  end;
  SizeTracks(State.Columns, Starts, Ends, MinSizes, MaxSizes, Box.ContentWidth, State.ColumnGap,
    KeywordIn(KeywordOf(Box.Style, cpJustifyContent), [kwNormal, kwStretch]));
  PositionTracks(State.Columns, State.ColumnGap, Box.ContentWidth, KeywordOf(Box.Style, cpJustifyContent));
  { Rows from the items laid out at their column widths. }
  for Index := 0 to Count - 1 do
  begin
    Item := @State.Items[Index];
    AreaWidth := TrackSpan(State.Columns, Item^.ColumnStart, Item^.ColumnEnd);
    ItemBox := Item^.Box;
    JustifySelf := KeywordOf(ItemBox.Style, cpJustifySelf);
    if KeywordIn(JustifySelf, [kwAuto, kwNormal]) then
      JustifySelf := KeywordOf(Box.Style, cpJustifyItems);
    StretchWidth := KeywordIn(JustifySelf, [kwNormal, kwStretch, kwAuto, kwLegacy]) and
      IsAutoValue(ItemBox.Style, cpWidth) and (ItemBox.Kind <> bkReplaced);
    ItemInputs[Index] := ItemInput(State, Max(0, AreaWidth - ItemBox.Margin[sideLeft] - ItemBox.Margin[sideRight]),
      -1, not StretchWidth, ContentHeight);
    MeasureBox(ItemBox, ItemInputs[Index], MeasuredWidth, MeasuredHeights[Index], MeasuredBaseline);
    Starts[Index] := Item^.RowStart;
    Ends[Index] := Item^.RowEnd;
    MinSizes[Index] := MeasuredHeights[Index] + ItemBox.Margin[sideTop] + ItemBox.Margin[sideBottom];
    Baselines[Index] := -1;
    if AlignsToBaseline(Box, ItemBox) then
    begin
      { No baseline: the bottom of its border box (synthesized). }
      if MeasuredBaseline < 0 then
        MeasuredBaseline := MeasuredHeights[Index];
      Baselines[Index] := ItemBox.Margin[sideTop] + MeasuredBaseline;
    end;
    MaxSizes[Index] := MinSizes[Index];
  end;
  BaselineShims(State, Baselines, Shims);
  for Index := 0 to Count - 1 do
  begin
    MinSizes[Index] := MinSizes[Index] + Shims[Index];
    MaxSizes[Index] := MinSizes[Index];
  end;
  SizeTracks(State.Rows, Starts, Ends, MinSizes, MaxSizes, ContentHeight, State.RowGap,
    KeywordIn(KeywordOf(Box.Style, cpAlignContent), [kwNormal, kwStretch]));
  { The container's height, then the rows' positions in it. }
  Free := State.RowGap * GapCount(State.Rows);
  for Index := 0 to High(State.Rows) do
    Free := Free + State.Rows[Index].Base;
  ComputeUsedHeight(Box, Input, Free);
  PositionTracks(State.Rows, State.RowGap, Box.ContentHeight, KeywordOf(Box.Style, cpAlignContent));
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
    StretchWidth := KeywordIn(JustifySelf, [kwNormal, kwStretch, kwAuto, kwLegacy]) and
      IsAutoValue(ItemBox.Style, cpWidth) and (ItemBox.Kind <> bkReplaced);
    StretchHeight := KeywordIn(AlignSelf, [kwNormal, kwStretch, kwAuto]) and IsAutoValue(ItemBox.Style, cpHeight) and
      (ItemBox.Kind <> bkReplaced);
    ItemWidth := Max(0, AreaWidth - ItemBox.Margin[sideLeft] - ItemBox.Margin[sideRight]);
    ItemHeight := -1;
    if StretchHeight then
      ItemHeight := Max(0, AreaHeight - ItemBox.Margin[sideTop] - ItemBox.Margin[sideBottom]);
    { Laid out at its stretched height, else as measured (skipped when
      it was laid out so last). }
    if StretchHeight and (Abs(ItemHeight - MeasuredHeights[Index]) > 0.01) then
      LayoutBox(ItemBox, ItemInput(State, ItemWidth, ItemHeight, not StretchWidth, ContentHeight))
    else
      LayoutBox(ItemBox, ItemInputs[Index]);
    OffsetX := 0;
    Free := AreaWidth - ItemBox.MarginBoxWidth;
    if Free > 0 then
      case JustifySelf of
        kwCenter: OffsetX := Free / 2;
        kwEnd, kwFlexEnd, kwSelfEnd, kwRight: OffsetX := Free;
      end;
    OffsetY := 0;
    Free := AreaHeight - ItemBox.MarginBoxHeight;
    if Free > 0 then
      if Baselines[Index] >= 0 then
        OffsetY := Shims[Index]
      else
      case AlignSelf of
        kwCenter: OffsetY := Free / 2;
        kwEnd, kwFlexEnd, kwSelfEnd: OffsetY := Free;
      end;
    ItemBox.X := Box.ContentLeft + State.Columns[Item^.ColumnStart].Position + OffsetX + ItemBox.Margin[sideLeft];
    ItemBox.Y := Box.ContentTop + State.Rows[Item^.RowStart].Position + OffsetY + ItemBox.Margin[sideTop];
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

function TracksTotal(const Tracks: TTrackArray; Gap: Single): Single;
var
  Index: Integer;
begin
  Result := Gap * GapCount(Tracks);
  for Index := 0 to High(Tracks) do
    Result := Result + Tracks[Index].Base;
end;

procedure GridIntrinsicWidths(Box: TLayoutBox; out MinWidth, MaxWidth: Single);
var
  State: TGridState;
  MaxColumns: TTrackArray;
  Count, Index: Integer;
  Starts, Ends: array of Integer;
  MinSizes, MaxSizes: array of Single;
  ItemMin, ItemMax, Margins: Single;
begin
  State := Default(TGridState);
  State.Box := Box;
  if IsAutoValue(Box.Style, cpColumnGap) then
    State.ColumnGap := 0
  else
    State.ColumnGap := LengthOf(Box.Style, cpColumnGap, Indefinite);
  BuildGrid(State, Indefinite, Indefinite);
  Count := Length(State.Items);
  SetLength(Starts, Count);
  SetLength(Ends, Count);
  SetLength(MinSizes, Count);
  SetLength(MaxSizes, Count);
  for Index := 0 to Count - 1 do
  begin
    IntrinsicWidths(State.Items[Index].Box, ItemMin, ItemMax);
    Margins := FixedHorizontalMargins(State.Items[Index].Box);
    Starts[Index] := State.Items[Index].ColumnStart;
    Ends[Index] := State.Items[Index].ColumnEnd;
    MinSizes[Index] := ItemMin + Margins;
    MaxSizes[Index] := ItemMax + Margins;
  end;
  MaxColumns := Copy(State.Columns);
  SizeTracks(State.Columns, Starts, Ends, MinSizes, MaxSizes, Indefinite, State.ColumnGap, False, True);
  SizeTracks(MaxColumns, Starts, Ends, MinSizes, MaxSizes, Indefinite, State.ColumnGap, False, False);
  MinWidth := TracksTotal(State.Columns, State.ColumnGap);
  MaxWidth := Max(MinWidth, TracksTotal(MaxColumns, State.ColumnGap));
end;

end.
