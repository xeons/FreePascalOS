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
  Placing one absolutely positioned box in its containing block (CSS
  2.2 10.3.7 and 10.6.4, CSS Positioned Layout 3 section 4).

  Left, right and width (and top, bottom and height) solve the
  constraint: an auto side takes the static position (where the box
  would have been in flow), an auto width or height shrinks to fit or
  comes from the content, auto margins center a box whose three values
  are all given. With both insets of an axis given, the inset-modified
  containing block is what the box's margin box is aligned in by
  justify-self or align-self (CSS Box Alignment 3, 6.1): normal and
  stretch fill it (as before), start, end and center shrink the box to
  fit and place it; a box overflowing it is kept inside the containing
  block where it fits (the default overflow alignment of absolutely
  positioned boxes). anchor-center centers the box on its default
  anchor (CSS Anchor Positioning 1, 3.3). The result is stored relative
  to the box's layout parent like any other box.
}
unit Web.Layout.PositionedPlacement;

{$mode objfpc}
{$H+}

interface

uses
  Css.ComputedStyle, Web.Layout.Boxes, Web.Layout.Context;

type
  TSelfAlignment = (saNormal, saStretch, saStart, saEnd, saCenter, saAnchorCenter);

  TPlacementAlignment = record
    Horizontal, Vertical: TSelfAlignment;
    { The default anchor's center relative to the containing rectangle,
      for anchor-center (without an anchor it is center). }
    HasAnchor: Boolean;
    AnchorCenterX, AnchorCenterY: Double;
  end;

  { The insets the box was placed with (an auto one as 0 when the other
    side is given; both auto: the static position's offset and 0), for
    the inset-modified containing block a fallback position must fit. }
  TPlacedInsets = record
    Left, Right, Top, Bottom: Double;
  end;

{ The alignment justify-self and align-self give an absolutely
  positioned box. }
function StyleAlignment(Style: TCssComputedStyle): TPlacementAlignment;
{ Lays Box out in the rectangle (OriginX, OriginY, ContainingWidth,
  ContainingHeight) of Container's border box. }
procedure PlaceBox(Container: TLayoutBox; OriginX, OriginY, ContainingWidth, ContainingHeight: Single;
  Box: TLayoutBox; const Input: TLayoutInput; const Alignment: TPlacementAlignment; out Insets: TPlacedInsets);

implementation

uses
  Math, Css.Keywords, Css.PropertyIds, Web.Layout.Values, Web.Layout.Sizing, Web.Layout.Dispatch;

function AlignmentOf(Keyword: TCssKeyword; Horizontal: Boolean): TSelfAlignment;
begin
  case Keyword of
    kwStart, kwSelfStart, kwFlexStart: Result := saStart;
    kwEnd, kwSelfEnd, kwFlexEnd: Result := saEnd;
    kwCenter: Result := saCenter;
    kwAnchorCenter: Result := saAnchorCenter;
    kwStretch: Result := saStretch;
    kwLeft:
      if Horizontal then
        Result := saStart
      else
        Result := saNormal;
    kwRight:
      if Horizontal then
        Result := saEnd
      else
        Result := saNormal;
  else
    Result := saNormal;
  end;
end;

function StyleAlignment(Style: TCssComputedStyle): TPlacementAlignment;
begin
  Result := Default(TPlacementAlignment);
  Result.Horizontal := AlignmentOf(Style.Keyword(cpJustifySelf), True);
  Result.Vertical := AlignmentOf(Style.Keyword(cpAlignSelf), False);
end;

{ The offset that aligns a margin box Size long in the room between
  Start and End (positions in the containing block, which is Extent
  long), kept inside the containing block when it overflows the room. }
function AlignedStart(Alignment: TSelfAlignment; Start, Finish, Size, Extent: Double): Double;
begin
  case Alignment of
    saEnd: Result := Finish - Size;
    saCenter, saAnchorCenter: Result := Start + (Finish - Start - Size) / 2;
  else
    Result := Start;
  end;
  if (Size > Finish - Start) and (Alignment <> saAnchorCenter) then
  begin
    if Result + Size > Extent then
      Result := Extent - Size;
    if Result < 0 then
      Result := Min(Start, 0);
  end;
end;

{ anchor-center: the room narrowed to be centered on the anchor's
  center, as wide as it can be inside the room. }
procedure CenterRoomOn(Center: Double; var Start, Finish: Double);
var
  Half: Double;
begin
  Half := Max(0, Min(Center - Start, Finish - Center));
  Start := Center - Half;
  Finish := Center + Half;
end;

function Aligns(Alignment: TSelfAlignment): Boolean; inline;
begin
  Result := not (Alignment in [saNormal, saStretch]);
end;

procedure PlaceBox(Container: TLayoutBox; OriginX, OriginY, ContainingWidth, ContainingHeight: Single;
  Box: TLayoutBox; const Input: TLayoutInput; const Alignment: TPlacementAlignment; out Insets: TPlacedInsets);
var
  LeftValue, RightValue, TopValue, BottomValue: Single;
  Width, Available, SpecifiedWidth: Double;
  HasLeft, HasRight, HasTop, HasBottom, AutoWidth, AutoHeight: Boolean;
  LayoutParent: TLayoutBox;
  ParentX, ParentY, StaticX, StaticY, Remaining: Single;
  ChildInput: TLayoutInput;
  SavedMargins: TBoxEdges;
  HasRatio, AlignX, AlignY: Boolean;
  Ratio, RoomStart, RoomEnd: Double;
begin
  LayoutParent := Box.LayoutParent;
  if (bfFixed in Box.Flags) then
    Box.OffsetFrom(nil, ParentX, ParentY)
  else
    LayoutParent.OffsetFrom(Container, ParentX, ParentY);
  if bfFixed in Box.Flags then
    LayoutParent.OffsetFrom(nil, ParentX, ParentY);
  StaticX := ParentX + Box.StaticX - OriginX;
  StaticY := ParentY + Box.StaticY - OriginY;
  ResolveBoxEdges(Box, ContainingWidth);
  HasLeft := TryLength(Box.Style, cpLeft, ContainingWidth, LeftValue);
  HasRight := TryLength(Box.Style, cpRight, ContainingWidth, RightValue);
  HasTop := TryLength(Box.Style, cpTop, ContainingHeight, TopValue);
  HasBottom := TryLength(Box.Style, cpBottom, ContainingHeight, BottomValue);
  { anchor-center: the inset-modified containing block (the containing
    block when both insets are auto) narrowed around the anchor. }
  if (Alignment.Horizontal = saAnchorCenter) and Alignment.HasAnchor and (HasLeft = HasRight) then
  begin
    if not HasLeft then
    begin
      LeftValue := 0;
      RightValue := 0;
    end;
    RoomStart := LeftValue;
    RoomEnd := ContainingWidth - RightValue;
    CenterRoomOn(Alignment.AnchorCenterX, RoomStart, RoomEnd);
    LeftValue := RoomStart;
    RightValue := ContainingWidth - RoomEnd;
    HasLeft := True;
    HasRight := True;
  end;
  if (Alignment.Vertical = saAnchorCenter) and Alignment.HasAnchor and (HasTop = HasBottom) then
  begin
    if not HasTop then
    begin
      TopValue := 0;
      BottomValue := 0;
    end;
    RoomStart := TopValue;
    RoomEnd := ContainingHeight - BottomValue;
    CenterRoomOn(Alignment.AnchorCenterY, RoomStart, RoomEnd);
    TopValue := RoomStart;
    BottomValue := ContainingHeight - RoomEnd;
    HasTop := True;
    HasBottom := True;
  end;
  AlignX := HasLeft and HasRight and Aligns(Alignment.Horizontal) and
    not (IsAutoValue(Box.Style, cpMarginLeft) or IsAutoValue(Box.Style, cpMarginRight));
  AlignY := HasTop and HasBottom and Aligns(Alignment.Vertical) and
    not (IsAutoValue(Box.Style, cpMarginTop) or IsAutoValue(Box.Style, cpMarginBottom));
  SpecifiedWidth := SpecifiedBorderBoxWidth(Box, ContainingWidth);
  if SpecifiedWidth < 0 then
  begin
    { min-content, max-content or fit-content: in the room the insets
      leave (all of the containing block's when neither is set). }
    Available := ContainingWidth;
    if HasLeft then
      Available := Available - LeftValue;
    if HasRight then
      Available := Available - RightValue;
    SpecifiedWidth := ContentKeywordWidth(Box, Available - Box.Margin[sideLeft] - Box.Margin[sideRight]);
  end;
  AutoWidth := SpecifiedWidth < 0;
  AutoHeight := SpecifiedBorderBoxHeight(Box, ContainingHeight) < 0;
  HasRatio := PreferredAspectRatio(Box.Style, Ratio);
  { The width. }
  if AutoWidth and HasRatio and not AutoHeight then
    Width := ClampWidth(Box, WidthFromRatio(Box, SpecifiedBorderBoxHeight(Box, ContainingHeight), Ratio),
      ContainingWidth)
  else if AutoWidth then
  begin
    if HasLeft and HasRight and not AlignX then
      Width := ContainingWidth - LeftValue - RightValue - Box.Margin[sideLeft] - Box.Margin[sideRight]
    else
    begin
      if HasLeft and HasRight then
        Available := ContainingWidth - LeftValue - RightValue
      else if HasLeft then
        Available := ContainingWidth - LeftValue
      else if HasRight then
        Available := ContainingWidth - RightValue
      else
        Available := ContainingWidth - StaticX;
      Width := ShrinkToFitWidth(Box, Available - Box.Margin[sideLeft] - Box.Margin[sideRight]);
    end;
    Width := ClampWidth(Box, Width, ContainingWidth);
  end
  else
    Width := ClampWidth(Box, SpecifiedWidth, ContainingWidth);
  Insets.Left := LeftValue;
  Insets.Right := RightValue;
  if not HasLeft and not HasRight then
  begin
    LeftValue := StaticX;
    HasLeft := True;
    Insets.Left := StaticX;
    Insets.Right := 0;
  end
  else if not HasLeft then
    Insets.Left := 0
  else if not HasRight then
    Insets.Right := 0;
  if AlignX then
    LeftValue := AlignedStart(Alignment.Horizontal, LeftValue, ContainingWidth - RightValue,
      Width + Box.Margin[sideLeft] + Box.Margin[sideRight], ContainingWidth)
  else if HasLeft and HasRight and not AutoWidth then
  begin
    Remaining := ContainingWidth - LeftValue - RightValue - Width - Box.Margin[sideLeft] - Box.Margin[sideRight];
    if IsAutoValue(Box.Style, cpMarginLeft) and IsAutoValue(Box.Style, cpMarginRight) and (Remaining > 0) then
    begin
      Box.Margin[sideLeft] := Remaining / 2;
      Box.Margin[sideRight] := Remaining / 2;
    end
    else if IsAutoValue(Box.Style, cpMarginLeft) then
      Box.Margin[sideLeft] := Remaining;
  end;
  if not HasLeft then
    LeftValue := ContainingWidth - RightValue - Width - Box.Margin[sideLeft] - Box.Margin[sideRight];
  { Lay out with that width; a height from top and bottom. }
  ChildInput := MakeChildInput(Input, ContainingWidth, ContainingHeight, wmFixed);
  ChildInput.FixedWidth := Width;
  ChildInput.Floats := nil;
  ChildInput.BfcX := 0;
  ChildInput.BfcY := 0;
  if AutoHeight and HasTop and HasBottom and not HasRatio and not AlignY then
    ChildInput.FixedHeight := ContainingHeight - TopValue - BottomValue - Box.Margin[sideTop] -
      Box.Margin[sideBottom];
  { Laid out again whenever its containing block is (the static position
    and the containing block's size come from that layout). Only the box
    is marked: its ancestors were laid out already, and marking them
    (MarkNeedsLayout) left the tree dirty after every layout of a page
    with fixed boxes, laid out after the viewport. }
  Include(Box.Flags, bfNeedsLayout);
  SavedMargins := Box.Margin;
  LayoutBox(Box, ChildInput);
  { The layout resolved the margins again (auto as 0). }
  Box.Margin[sideLeft] := SavedMargins[sideLeft];
  Box.Margin[sideRight] := SavedMargins[sideRight];
  Insets.Top := TopValue;
  Insets.Bottom := BottomValue;
  if not HasTop and not HasBottom then
  begin
    TopValue := StaticY;
    HasTop := True;
    Insets.Top := StaticY;
    Insets.Bottom := 0;
  end
  else if not HasTop then
    Insets.Top := 0
  else if not HasBottom then
    Insets.Bottom := 0;
  if AlignY then
    TopValue := AlignedStart(Alignment.Vertical, TopValue, ContainingHeight - BottomValue,
      Box.Height + Box.Margin[sideTop] + Box.Margin[sideBottom], ContainingHeight)
  else if HasTop and HasBottom and not AutoHeight then
  begin
    Remaining := ContainingHeight - TopValue - BottomValue - Box.Height - Box.Margin[sideTop] -
      Box.Margin[sideBottom];
    if IsAutoValue(Box.Style, cpMarginTop) and IsAutoValue(Box.Style, cpMarginBottom) and (Remaining > 0) then
    begin
      Box.Margin[sideTop] := Remaining / 2;
      Box.Margin[sideBottom] := Remaining / 2;
    end;
  end;
  if not HasTop then
    TopValue := ContainingHeight - BottomValue - Box.Height - Box.Margin[sideTop] - Box.Margin[sideBottom];
  { Relative to the layout parent. }
  if bfFixed in Box.Flags then
    LayoutParent.OffsetFrom(nil, ParentX, ParentY)
  else
    LayoutParent.OffsetFrom(Container, ParentX, ParentY);
  Box.X := OriginX + LeftValue + Box.Margin[sideLeft] - ParentX;
  Box.Y := OriginY + TopValue + Box.Margin[sideTop] - ParentY;
end;

end.
