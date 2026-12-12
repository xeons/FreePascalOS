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
  The tracks of a grid (CSS Grid Layout 1 sections 7 and 11): the
  explicit tracks a template makes (lengths, percentages, fr, auto,
  min-content, max-content, minmax(), fit-content(), repeat() with a
  count or auto-fill/auto-fit, line names), the implicit tracks around
  them, and their sizing and positions.

  Track sizing, simplified from the specification's algorithm: fixed
  tracks take their size; intrinsic tracks their items' min-content
  contributions (an item spanning several tracks spreads what it needs
  beyond them), then grow towards their max-content limits while there
  is free space; fr tracks share what is left (none smaller than its
  items' minimum); auto tracks are stretched by what remains.
}
unit Web.Layout.GridTracks;

{$mode objfpc}
{$H+}

interface

uses
  Css.Values, Css.ComputedValues, Css.Keywords, Web.Layout.GridPlacement;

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

function SizeFromValue(Value: TCssValue; Basis: Single): TTrackSize;
function IsLineNames(Value: TCssValue): Boolean;
procedure AddTrack(var Tracks: TTrackArray; const Size: TTrackSize);
{ The gaps between the tracks that are not collapsed. }
function GapCount(const Tracks: TTrackArray): Integer;
{ The tracks of a template (Available: the size percentages are of, -1
  indefinite) and the names of their lines. }
procedure ExpandTracks(Template: PCssComputedValue; Available, Gap: Single; var Tracks: TTrackArray;
  var Names: TGridLineNames);
{ grid-auto-rows/columns: the pattern of implicit tracks. }
function AutoSizes(Value: PCssComputedValue; Available: Single): TTrackArray;
{ The tracks of the whole grid: Leading implicit tracks, the explicit
  ones, then implicit ones up to Count. }
procedure AddImplicitTracks(var Tracks: TTrackArray; Leading, Count: Integer; const Pattern: TTrackArray);
{ repeat(auto-fit) tracks no item is in collapse. }
procedure CollapseEmptyTracks(var Tracks: TTrackArray; const Items: TGridItemArray; IsRow: Boolean);
{ Sizes Tracks for the items' contributions (MinSizes, MaxSizes per item
  along this axis) in Available (-1 indefinite). }
procedure SizeTracks(var Tracks: TTrackArray; const Starts, Ends: array of Integer; const MinSizes,
  MaxSizes: array of Single; Available, Gap: Single; Stretch: Boolean; MinContent: Boolean = False);
{ The tracks' positions, distributed in Available by Distribution
  (justify/align-content). }
procedure PositionTracks(var Tracks: TTrackArray; Gap, Available: Single; Distribution: TCssKeyword);
{ From the start of track Start to the end of track Finish - 1. }
function TrackSpan(const Tracks: TTrackArray; Start, Finish: Integer): Single;
{ The tracks' sizes and the gaps between them. }
function TracksTotal(const Tracks: TTrackArray; Gap: Single): Single;

implementation

uses
  Math, SysUtils, Css.Calc, Css.Units, Web.Layout.Values;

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

function TracksTotal(const Tracks: TTrackArray; Gap: Single): Single;
var
  Index: Integer;
begin
  Result := Gap * GapCount(Tracks);
  for Index := 0 to High(Tracks) do
    Result := Result + Tracks[Index].Base;
end;

end.
