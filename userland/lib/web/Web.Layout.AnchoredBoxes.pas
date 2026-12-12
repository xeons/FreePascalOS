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
  Laying out an anchored box (CSS Anchor Positioning 1): an absolutely
  positioned box using anchor(), anchor-size(), position-anchor,
  position-area, anchor-center or position-try-fallbacks.

  Each position option (the box's own style, then each fallback; 4.3)
  is a style derived from the element's (Web.Layout.AnchorStyles). With
  a position-area and a default anchor the box is placed in the area of
  the 3x3 grid the anchor's edges and the containing block's make
  (3.1), aligned toward the anchor when its self-alignment is normal
  (3.1.3). The first option whose margin box fits its inset-modified
  containing block is kept (with position-try-order, the fitting one
  with the most room); when none fits, the box's own style. The kept
  style stays the box's Style until its next layout (Box.AnchorBase
  holds the element's). position-visibility (4.5) hides the box when it
  overflows (no-overflow) or its default anchor is clipped away
  (anchors-visible).
}
unit Web.Layout.AnchoredBoxes;

{$mode objfpc}
{$H+}

interface

uses
  Css.ComputedStyle, Web.Layout.Boxes, Web.Layout.Context, Web.Layout.Anchors;

type
  { The element's style with a @position-try rule's declarations, a new
    reference, nil when no rule has the name. }
  TPositionTryStyleQuery = function(Box: TLayoutBox; const Name: string): TCssComputedStyle of object;

var
  { Set by the document layout. }
  PositionTryStyleQuery: TPositionTryStyleQuery = nil;

{ Gives Box the element's style back when the layout had derived one. }
procedure RestoreElementStyle(Box: TLayoutBox);
{ Lays out a box UsesAnchorPositioning says is anchored. }
procedure LayoutAnchoredBox(const Containing: TContainingRectangle; Box: TLayoutBox; const Input: TLayoutInput);

implementation

uses
  Math, Css.Keywords, Css.PropertyIds, Css.Values, Css.ComputedValues, Css.AnchorParsers,
  Web.Layout.AnchorStyles, Web.Layout.PositionedPlacement;

type
  { The @position-try styles a box used, kept while the element's style
    stays the same. }
  TAnchorState = class
  public
    BaseSerial: LongWord;
    Names: array of string;
    Styles: array of TCssComputedStyle;
    destructor Destroy; override;
    procedure Clear;
    function TryStyle(Box: TLayoutBox; Base: TCssComputedStyle; const Name: string): TCssComputedStyle;
  end;

  TTrackRange = record
    First, Last: Integer;
  end;

  TPositionOption = record
    Style: TCssComputedStyle;
    Tactics: TTryTactics;
  end;

destructor TAnchorState.Destroy;
begin
  Clear;
  inherited Destroy;
end;

procedure TAnchorState.Clear;
var
  Index: Integer;
begin
  for Index := 0 to High(Styles) do
    Styles[Index].Release;
  Styles := nil;
  Names := nil;
end;

function TAnchorState.TryStyle(Box: TLayoutBox; Base: TCssComputedStyle; const Name: string): TCssComputedStyle;
var
  Index: Integer;
begin
  if BaseSerial <> Base.Serial then
  begin
    Clear;
    BaseSerial := Base.Serial;
  end;
  for Index := 0 to High(Names) do
    if Names[Index] = Name then
      Exit(Styles[Index]);
  Result := nil;
  if Assigned(PositionTryStyleQuery) then
    Result := PositionTryStyleQuery(Box, Name);
  SetLength(Names, Length(Names) + 1);
  SetLength(Styles, Length(Styles) + 1);
  Names[High(Names)] := Name;
  Styles[High(Styles)] := Result;
end;

procedure RestoreElementStyle(Box: TLayoutBox);
begin
  if Box.AnchorBase = nil then
    Exit;
  { A style change in between gave the box the element's new style. }
  if Box.Style.Serial = Box.AnchorDerivedSerial then
  begin
    Box.Style.Release;
    Box.Style := Box.AnchorBase;
  end
  else
    Box.AnchorBase.Release;
  Box.AnchorBase := nil;
end;

{ ---- position-area ---- }

function IsPhysicalAreaName(const Name: string): Boolean;
begin
  Result := (Name = 'left') or (Name = 'right') or (Name = 'span-left') or (Name = 'span-right') or
    (Name = 'top') or (Name = 'bottom') or (Name = 'span-top') or (Name = 'span-bottom') or (Name = 'center') or
    (Name = 'span-all');
end;

function RangeOf(const Keyword: TPositionAreaKeyword; Mirror: Boolean): TTrackRange;
begin
  Result.First := Keyword.FirstTrack;
  Result.Last := Keyword.LastTrack;
  if Mirror then
  begin
    Result.First := 2 - Keyword.LastTrack;
    Result.Last := 2 - Keyword.FirstTrack;
  end;
end;

{ The tracks a position-area value spans in each axis. }
function AreaTracks(Area: TCssValue; RightToLeft: Boolean; out Columns, Rows: TTrackRange): Boolean;
var
  Names: array[0..1] of string;
  Keywords: array[0..1] of TPositionAreaKeyword;
  Count, Index: Integer;
  ColumnSet, RowSet: Boolean;

  procedure SetColumns(Which: Integer);
  begin
    Columns := RangeOf(Keywords[Which], RightToLeft and not IsPhysicalAreaName(Names[Which]));
    ColumnSet := True;
  end;

  procedure SetRows(Which: Integer);
  begin
    Rows := RangeOf(Keywords[Which], False);
    RowSet := True;
  end;

begin
  Result := False;
  Columns.First := 0;
  Columns.Last := 2;
  Rows := Columns;
  if Area.Kind = vkCustomIdent then
  begin
    Count := 1;
    Names[0] := Area.Text;
  end
  else if (Area.Kind = vkList) and (Area.Count = 2) then
  begin
    Count := 2;
    Names[0] := Area.Items[0].Text;
    Names[1] := Area.Items[1].Text;
  end
  else
    Exit;
  for Index := 0 to Count - 1 do
  begin
    Keywords[Index] := PositionAreaKeyword(Names[Index]);
    if Keywords[Index].Axis = paNone then
      Exit;
  end;
  ColumnSet := False;
  RowSet := False;
  if Count = 1 then
  begin
    case Keywords[0].Axis of
      paX, paInline, paSelfInline: SetColumns(0);
      paY, paBlock, paSelfBlock: SetRows(0);
    else
      begin
        SetRows(0);
        SetColumns(0);
      end;
    end;
    Exit(True);
  end;
  { Two keywords: one per axis; generic ones are block then inline. }
  for Index := 0 to 1 do
    case Keywords[Index].Axis of
      paX, paInline, paSelfInline: SetColumns(Index);
      paY, paBlock, paSelfBlock: SetRows(Index);
    end;
  for Index := 0 to 1 do
    if Keywords[Index].Axis in [paGeneric, paSelfGeneric, paBoth] then
    begin
      if not RowSet and ((Index = 0) or ColumnSet) then
        SetRows(Index)
      else
        SetColumns(Index);
    end;
  Result := True;
end;

procedure ApplyTactics(const Tactics: TTryTactics; var Columns, Rows: TTrackRange);
var
  Index, Swap: Integer;
  Range: TTrackRange;
begin
  for Index := 0 to High(Tactics) do
    case Tactics[Index] of
      ttFlipBlock:
        begin
          Swap := Rows.First;
          Rows.First := 2 - Rows.Last;
          Rows.Last := 2 - Swap;
        end;
      ttFlipInline:
        begin
          Swap := Columns.First;
          Columns.First := 2 - Columns.Last;
          Columns.Last := 2 - Swap;
        end;
      ttFlipStart:
        begin
          Range := Columns;
          Columns := Rows;
          Rows := Range;
        end;
    end;
end;

{ The start and end of a track range: the grid lines are the containing
  block's edges and the anchor's (the containing block reaching out to
  an anchor outside it). }
procedure RangeEdges(const Range: TTrackRange; AnchorStart, AnchorSize, Extent: Double; out Start, Finish: Double);
var
  Lines: array[0..3] of Double;
begin
  Lines[0] := Min(0, AnchorStart);
  Lines[1] := AnchorStart;
  Lines[2] := AnchorStart + AnchorSize;
  Lines[3] := Max(Extent, AnchorStart + AnchorSize);
  Start := Lines[Range.First];
  Finish := Max(Start, Lines[Range.Last + 1]);
end;

{ normal self-alignment in an area: toward the anchor. }
function AreaAlignment(const Range: TTrackRange): TSelfAlignment;
begin
  if (Range.First = 0) and (Range.Last = 2) then
    Result := saAnchorCenter
  else if Range.First = 0 then
    Result := saEnd
  else if Range.Last = 2 then
    Result := saStart
  else
    Result := saCenter;
end;

{ ---- options ---- }

function TacticOf(const Name: string; out Tactic: TTryTactic): Boolean;
begin
  Result := True;
  if (Name = 'flip-block') or (Name = 'flip-y') then
    Tactic := ttFlipBlock
  else if (Name = 'flip-inline') or (Name = 'flip-x') then
    Tactic := ttFlipInline
  else if Name = 'flip-start' then
    Tactic := ttFlipStart
  else
    Result := False;
end;

{ The option a position-try-fallbacks entry makes, False when it names
  no rule. }
function MakeOption(Box: TLayoutBox; Base: TCssComputedStyle; State: TAnchorState; Entry: TCssValue;
  out Option: TPositionOption): Boolean;
var
  Words: array of string;
  Index: Integer;
  TryStyle, Next: TCssComputedStyle;
  Tactic: TTryTactic;
begin
  Result := False;
  Option.Style := nil;
  Option.Tactics := nil;
  Words := nil;
  if Entry.Kind = vkCustomIdent then
  begin
    SetLength(Words, 1);
    Words[0] := Entry.Text;
  end
  else if Entry.Kind = vkList then
  begin
    SetLength(Words, Entry.Count);
    for Index := 0 to Entry.Count - 1 do
      Words[Index] := Entry.Items[Index].Text;
  end;
  if Words = nil then
    Exit;
  if PositionAreaKeyword(Words[0]).Axis <> paNone then
  begin
    Option.Style := WithPositionArea(Base, Entry);
    Exit(True);
  end;
  Option.Style := Base.AddRef;
  for Index := 0 to High(Words) do
    if Copy(Words[Index], 1, 2) = '--' then
    begin
      TryStyle := State.TryStyle(Box, Base, Words[Index]);
      if TryStyle = nil then
      begin
        Option.Style.Release;
        Option.Style := nil;
        Exit;
      end;
      Next := MergeTryStyle(Option.Style, TryStyle);
      Option.Style.Release;
      Option.Style := Next;
    end
    else if TacticOf(Words[Index], Tactic) then
    begin
      Next := FlipStyle(Option.Style, Tactic);
      Option.Style.Release;
      Option.Style := Next;
      SetLength(Option.Tactics, Length(Option.Tactics) + 1);
      Option.Tactics[High(Option.Tactics)] := Tactic;
    end;
  Result := True;
end;

type
  TPlacedOption = record
    Style: TCssComputedStyle;
    Fits: Boolean;
    RoomWidth, RoomHeight: Double;
    DefaultAnchor: TLayoutBox;
  end;

{ Places Box with an option; Placed.Style is the style it was placed
  with (a new reference). }
procedure PlaceOption(const Containing: TContainingRectangle; Box: TLayoutBox; const Input: TLayoutInput;
  const Option: TPositionOption; out Placed: TPlacedOption);
var
  Rectangle: TContainingRectangle;
  Anchor: TLayoutBox;
  AnchorPlace: TAnchorRectangle;
  Area: PCssComputedValue;
  Columns, Rows: TTrackRange;
  HasArea: Boolean;
  Start, Finish, Top, Bottom: Double;
  Alignment: TPlacementAlignment;
  Insets: TPlacedInsets;
  Resolved: TCssComputedStyle;
begin
  Rectangle := Containing;
  Anchor := FindDefaultAnchor(Box, Option.Style, Containing);
  HasArea := False;
  Area := Option.Style.Value(cpPositionArea);
  if (Anchor <> nil) and (Area^.Kind = cvValue) and (Area^.Data <> nil) and
    AreaTracks(Area^.Data, (Containing.Container <> nil) and (Containing.Container.Style.Keyword(cpDirection) = kwRtl),
      Columns, Rows) then
  begin
    HasArea := True;
    ApplyTactics(Option.Tactics, Columns, Rows);
    AnchorPlace := AnchorRectangle(Box, Anchor, Containing);
    RangeEdges(Columns, AnchorPlace.Left, AnchorPlace.Width, Containing.Width, Start, Finish);
    RangeEdges(Rows, AnchorPlace.Top, AnchorPlace.Height, Containing.Height, Top, Bottom);
    Rectangle.OriginX := Containing.OriginX + Start;
    Rectangle.OriginY := Containing.OriginY + Top;
    Rectangle.Width := Finish - Start;
    Rectangle.Height := Bottom - Top;
  end;
  Resolved := ResolveAnchorFunctions(Option.Style, Box, Anchor, Rectangle, HasArea);
  Alignment := StyleAlignment(Resolved);
  if HasArea then
  begin
    if Alignment.Horizontal = saNormal then
      Alignment.Horizontal := AreaAlignment(Columns);
    if Alignment.Vertical = saNormal then
      Alignment.Vertical := AreaAlignment(Rows);
  end;
  if Anchor <> nil then
  begin
    AnchorPlace := AnchorRectangle(Box, Anchor, Rectangle);
    Alignment.HasAnchor := True;
    Alignment.AnchorCenterX := AnchorPlace.Left + AnchorPlace.Width / 2;
    Alignment.AnchorCenterY := AnchorPlace.Top + AnchorPlace.Height / 2;
  end
  else
  begin
    { anchor-center without an anchor is center. }
    if Alignment.Horizontal = saAnchorCenter then
      Alignment.Horizontal := saCenter;
    if Alignment.Vertical = saAnchorCenter then
      Alignment.Vertical := saCenter;
  end;
  Box.Style.Release;
  Box.Style := Resolved;
  PlaceBox(Rectangle.Container, Rectangle.OriginX, Rectangle.OriginY, Rectangle.Width, Rectangle.Height, Box, Input,
    Alignment, Insets);
  Placed.Style := Resolved.AddRef;
  Placed.DefaultAnchor := Anchor;
  Placed.RoomWidth := Rectangle.Width - Insets.Left - Insets.Right;
  Placed.RoomHeight := Rectangle.Height - Insets.Top - Insets.Bottom;
  Placed.Fits := (Box.Width + Box.Margin[sideLeft] + Box.Margin[sideRight] <= Placed.RoomWidth + 0.01) and
    (Box.Height + Box.Margin[sideTop] + Box.Margin[sideBottom] <= Placed.RoomHeight + 0.01);
end;

procedure SetHidden(Box: TLayoutBox; Hidden: Boolean);
begin
  if Hidden then
    Include(Box.Flags, bfAnchorHidden)
  else
    Exclude(Box.Flags, bfAnchorHidden);
end;

procedure LayoutAnchoredBox(const Containing: TContainingRectangle; Box: TLayoutBox; const Input: TLayoutInput);
var
  Base: TCssComputedStyle;
  State: TAnchorState;
  Fallbacks: PCssComputedValue;
  Options: array of TPositionOption;
  Option: TPositionOption;
  Placed, Best: TPlacedOption;
  Index, BestIndex, Chosen: Integer;
  Order: TCssKeyword;
  Room, BestRoom: Double;
  Visibility: TCssKeyword;
begin
  Base := Box.Style.AddRef;
  if Box.AnchorState = nil then
    Box.AnchorState := TAnchorState.Create;
  State := TAnchorState(Box.AnchorState);
  { The options: the box's own style, then its fallbacks. }
  SetLength(Options, 1);
  Options[0].Style := Base.AddRef;
  Options[0].Tactics := nil;
  Fallbacks := Base.Value(cpPositionTryFallbacks);
  if (Fallbacks^.Kind = cvValue) and (Fallbacks^.Data <> nil) and (Fallbacks^.Data.Kind = vkList) then
    for Index := 0 to Fallbacks^.Data.Count - 1 do
      if MakeOption(Box, Base, State, Fallbacks^.Data.Items[Index], Option) then
      begin
        SetLength(Options, Length(Options) + 1);
        Options[High(Options)] := Option;
      end;
  Order := Base.Keyword(cpPositionTryOrder);
  Chosen := -1;
  BestIndex := -1;
  BestRoom := -1;
  Best := Default(TPlacedOption);
  Placed := Default(TPlacedOption);
  for Index := 0 to High(Options) do
  begin
    PlaceOption(Containing, Box, Input, Options[Index], Placed);
    if Placed.Fits then
    begin
      if (Order = kwNormal) or (Length(Options) = 1) then
      begin
        Chosen := Index;
        Break;
      end;
      if (Order = kwMostWidth) or (Order = kwMostInlineSize) then
        Room := Placed.RoomWidth
      else
        Room := Placed.RoomHeight;
      if Room > BestRoom then
      begin
        BestRoom := Room;
        BestIndex := Index;
      end;
    end;
    Placed.Style.Release;
    Placed.Style := nil;
    if Length(Options) = 1 then
      Chosen := 0;
  end;
  if Chosen < 0 then
  begin
    { The roomiest fitting option, or the box's own style when none fits. }
    if BestIndex >= 0 then
      Chosen := BestIndex
    else
      Chosen := 0;
    Placed.Style.Release;
    PlaceOption(Containing, Box, Input, Options[Chosen], Placed);
  end;
  { position-visibility. }
  Visibility := Base.Keyword(cpPositionVisibility);
  SetHidden(Box, ((Visibility = kwNoOverflow) and not Placed.Fits) or
    ((Visibility = kwAnchorsVisible) and (Placed.DefaultAnchor <> nil) and
     AnchorClippedOut(Box, Placed.DefaultAnchor)));
  Placed.Style.Release;
  for Index := 0 to High(Options) do
    Options[Index].Style.Release;
  { The box keeps the style it was placed with. }
  if Box.Style <> Base then
  begin
    Box.AnchorBase := Base;
    Box.AnchorDerivedSerial := Box.Style.Serial;
  end
  else
    Base.Release;
end;

end.
