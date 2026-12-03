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
  What a scrolling control shows of its content, as numbers any
  scrolling control can be asked for and given (TControl.GetScrollInfo,
  SetScrollInfo): a range, a page and a position, and what the user
  did to a scroll bar.

  The range is Minimum up to Maximum, the end of the content (one past
  its last unit, as Controls.ScrollBar counts), of which PageSize units
  show; the position is the first unit shown, from Minimum to
  Maximum - PageSize (Minimum when everything shows). TrackPosition is
  where the thumb is while it is dragged (the position, otherwise).
  Toolkits that count the maximum as the last unit itself (inclusive)
  convert with ScrollInfoFromInclusive and InclusiveMaximum.

  A scroll action (TScrollAction) is what moved a scroll bar: a line or
  a page either way, the thumb dragged (tracking) or let go there, to
  either end, and the end of a run of changes (ScrollEnded, once the
  button or key is let go). NextScrollPosition says where an action
  takes the position.

  Built on nothing but the runtime, so it is checked on the host.
}
unit Controls.ScrollInfo;

{$mode objfpc}
{$H+}

interface

type
  TScrollInfo = record
    Minimum: LongInt;
    Maximum: LongInt;
    PageSize: LongInt;
    Position: LongInt;
    TrackPosition: LongInt;
  end;

  TScrollAction = (ScrollLineBack, ScrollLineForward, ScrollPageBack, ScrollPageForward, ScrollThumbTrack,
    ScrollThumbPosition, ScrollToStart, ScrollToEnd, ScrollEnded);

  { Which of a control's scroll bars (or the direction it scrolls in). }
  TScrollAxis = (AxisVertical, AxisHorizontal);

{ A range made consistent: the page at least 0, the maximum at least the
  minimum, the position (and the track position) kept in the range. }
function MakeScrollInfo(Minimum, Maximum, PageSize, Position: LongInt): TScrollInfo;
{ The highest position Info allows. }
function HighestScrollPosition(const Info: TScrollInfo): LongInt;
{ Value kept between Minimum and the highest position. }
function ClampScrollPosition(const Info: TScrollInfo; Value: LongInt): LongInt;
{ Whether everything shows (no scrolling to do). }
function ScrollIsNeeded(const Info: TScrollInfo): Boolean;
{ From and to a toolkit's numbers whose maximum is the last unit. }
function ScrollInfoFromInclusive(Minimum, InclusiveMax, PageSize, Position: LongInt): TScrollInfo;
function InclusiveMaximum(const Info: TScrollInfo): LongInt;
{ Where Action takes the position: LineStep units for a line, a page
  (at least one unit) for a page, TrackValue for the thumb, the ends;
  ScrollEnded leaves it. Always within the range. }
function NextScrollPosition(const Info: TScrollInfo; Action: TScrollAction; LineStep, TrackValue: LongInt): LongInt;

implementation

function MakeScrollInfo(Minimum, Maximum, PageSize, Position: LongInt): TScrollInfo;
begin
  if PageSize < 0 then
    PageSize := 0;
  if Maximum < Minimum then
    Maximum := Minimum;
  Result.Minimum := Minimum;
  Result.Maximum := Maximum;
  Result.PageSize := PageSize;
  Result.Position := Minimum;
  Result.Position := ClampScrollPosition(Result, Position);
  Result.TrackPosition := Result.Position;
end;

function HighestScrollPosition(const Info: TScrollInfo): LongInt;
begin
  Result := Info.Maximum - Info.PageSize;
  if Result < Info.Minimum then
    Result := Info.Minimum;
end;

function ClampScrollPosition(const Info: TScrollInfo; Value: LongInt): LongInt;
begin
  Result := Value;
  if Result > HighestScrollPosition(Info) then
    Result := HighestScrollPosition(Info);
  if Result < Info.Minimum then
    Result := Info.Minimum;
end;

function ScrollIsNeeded(const Info: TScrollInfo): Boolean;
begin
  Result := Info.Maximum - Info.Minimum > Info.PageSize;
end;

function ScrollInfoFromInclusive(Minimum, InclusiveMax, PageSize, Position: LongInt): TScrollInfo;
begin
  Result := MakeScrollInfo(Minimum, InclusiveMax + 1, PageSize, Position);
end;

function InclusiveMaximum(const Info: TScrollInfo): LongInt;
begin
  Result := Info.Maximum - 1;
end;

function NextScrollPosition(const Info: TScrollInfo; Action: TScrollAction; LineStep, TrackValue: LongInt): LongInt;
var
  Page: LongInt;
begin
  Page := Info.PageSize;
  if Page < 1 then
    Page := 1;
  case Action of
    ScrollLineBack:
      Result := Info.Position - LineStep;
    ScrollLineForward:
      Result := Info.Position + LineStep;
    ScrollPageBack:
      Result := Info.Position - Page;
    ScrollPageForward:
      Result := Info.Position + Page;
    ScrollThumbTrack, ScrollThumbPosition:
      Result := TrackValue;
    ScrollToStart:
      Result := Info.Minimum;
    ScrollToEnd:
      Result := HighestScrollPosition(Info);
  else
    Result := Info.Position;
  end;
  Result := ClampScrollPosition(Info, Result);
end;

end.
