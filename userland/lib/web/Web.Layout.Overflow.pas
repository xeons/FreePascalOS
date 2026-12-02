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
  Scrollable overflow, kept on the boxes.

  A box's scrollable overflow is the union of its padding box, its
  descendants' border boxes and line fragments, and its in-flow content
  (its children's margin boxes and its line fragments) with its end
  padding added, so that the content can be scrolled to that padding
  (CSS Overflow 3, section 2.2; a descendant further down is not given
  the padding, as in browsers); the viewport's makes the document's
  size. Each box keeps the right and bottom edges its descendants reach
  (DescendantRight, DescendantBottom) and those of its in-flow content
  (ContentRight, ContentBottom), relative to its border box, so after a
  layout only the boxes that were laid out (bfOverflowDirty) and their
  ancestors (bfChildOverflowDirty) find theirs again, from their
  children's - as Gecko stores overflow areas on each frame and updates
  them bottom-up for the frames reflowed.

  What a child adds: its border box (moved by position: relative and
  translation; not a text box's or line break's, their fragments count
  instead; nothing for an empty box, one without width and height) and,
  unless it clips its overflow, its descendants' extent. Its margin box,
  moved the same, adds to the in-flow content unless it is absolutely
  positioned or empty, with the right margin its style sets. A margin
  reserves room to scroll to only in a scroll container (CSS Overflow 4:
  a flex item's end margin); elsewhere a negative one still draws the
  content in. In a block container that scrolls the children's bottom
  margins are collapsed as its layout collapsed them (a self-collapsing
  last child's with the one before); another box takes a child's bottom
  margin only where it cannot collapse through its own bottom. Fixed
  boxes add nothing (they scroll with the viewport, not in it). An
  inline box's descendants are placed relative to its containing block,
  so it passes their extent up unmoved. Inline boxes and table row
  groups, rows and column groups are placed by their parent's layout
  without one of their own, so they are looked at again whenever their
  parent is.
}
unit Web.Layout.Overflow;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes;

{ Brings the descendant extents of the boxes marked since the last time
  up to date, and the scroll sizes of the scroll containers below Root
  (the viewport's own is its owner's to set from Root's extent). }
procedure UpdateScrollableOverflow(Root: TLayoutBox);
{ The size of a box's scrolling area (CSSOM View's scrollWidth and
  scrollHeight): its scrollable overflow from its padding box's origin.
  A scroll container keeps it in its ScrollWidth and ScrollHeight;
  another box's is found from its extents when asked. }
procedure ScrollingAreaSize(Box: TLayoutBox; out Width, Height: Single);

implementation

uses
  Math, Css.PropertyIds, Web.Layout.Values;

const
  { Placed by their parent's layout, which does not lay them out. }
  PlacedWithParentKinds = [bkInline, bkTableRowGroup, bkTableRow, bkTableColumnGroup];

procedure Reach(var Right, Bottom: Single; ToRight, ToBottom: Single); inline;
begin
  if ToRight > Right then
    Right := ToRight;
  if ToBottom > Bottom then
    Bottom := ToBottom;
end;

function NeedsUpdate(Child: TLayoutBox): Boolean; inline;
begin
  Result := ([bfOverflowDirty, bfChildOverflowDirty] * Child.Flags <> []) or (Child.Kind in PlacedWithParentKinds);
end;

procedure ScrollingAreaSize(Box: TLayoutBox; out Width, Height: Single);
var
  InnerRight, InnerBottom: Single;
begin
  InnerRight := Max(Box.DescendantRight, Box.ContentRight + Box.Padding[sideRight]) - Box.Border[sideLeft];
  InnerBottom := Max(Box.DescendantBottom, Box.ContentBottom + Box.Padding[sideBottom]) - Box.Border[sideTop];
  Width := Max(InnerRight, Box.Width - Box.Border[sideLeft] - Box.Border[sideRight]);
  Height := Max(InnerBottom, Box.Height - Box.Border[sideTop] - Box.Border[sideBottom]);
end;

procedure SetScrollSize(Box: TLayoutBox);
begin
  ScrollingAreaSize(Box, Box.ScrollWidth, Box.ScrollHeight);
end;

{ Whether a child's bottom margin is inside Box: a box that is a
  formatting context of its own, or has bottom padding or border, keeps
  its children's margins from collapsing through its bottom. }
function KeepsBottomMargins(Box: TLayoutBox): Boolean; inline;
begin
  Result := (bfNewFormattingContext in Box.Flags) or (Box.Kind in [bkFlex, bkGrid]) or
    (Box.Padding[sideBottom] > 0) or (Box.Border[sideBottom] > 0);
end;

{ The right margin a child sets aside after itself in Box: the length
  its style gives, not the used margin an over-constrained width makes
  negative to fill the line (CSS 2.2 section 10.3.3: the box is no
  narrower for it); an auto margin's share, never below zero. }
function SetAsideRightMargin(Box, Child: TLayoutBox): Single;
begin
  if Child.Style = nil then
    Exit(Max(0, Child.Margin[sideRight]));
  if IsAutoValue(Child.Style, cpMarginRight) then
    Result := Max(0, Child.Margin[sideRight])
  else
    Result := LengthOf(Child.Style, cpMarginRight, Max(0, Box.ContentWidth));
end;

procedure UpdateBox(Box: TLayoutBox);
var
  Child: TLayoutBox;
  Right, Bottom, ContentRight, ContentBottom, ChildX, ChildY, MarginRight, MarginBottom: Single;
  ChainEnd, ChainPositive, ChainNegative: Single;
  Index: Integer;
  Fragment: PLineFragment;
  Scrolls, ChainsMargins, KeepsMargins, Empty: Boolean;
begin
  Right := NoDescendantExtent;
  Bottom := NoDescendantExtent;
  ContentRight := NoDescendantExtent;
  ContentBottom := NoDescendantExtent;
  Scrolls := bfScrollContainer in Box.Flags;
  { A scrolling block container's block children: their bottom margins
    collapse along the chain of them, ending at the last one's border
    box (ChainEnd) with the margins collapsed since (ChainPositive and
    ChainNegative), as its layout collapsed them. }
  ChainsMargins := Scrolls and (Box.Kind in [bkBlock, bkTableCell]) and not (bfChildrenInline in Box.Flags);
  ChainEnd := Box.ContentTop;
  ChainPositive := 0;
  ChainNegative := 0;
  KeepsMargins := KeepsBottomMargins(Box);
  Child := Box.FirstChild;
  while Child <> nil do
  begin
    if NeedsUpdate(Child) then
      UpdateBox(Child);
    if Child.Kind = bkInline then
    begin
      Reach(Right, Bottom, Child.DescendantRight, Child.DescendantBottom);
      Reach(ContentRight, ContentBottom, Child.ContentRight, Child.ContentBottom);
    end
    else if not (bfFixed in Child.Flags) then
    begin
      ChildX := Child.X + Child.RelativeX;
      ChildY := Child.Y + Child.RelativeY;
      Empty := (Child.Width <= 0) and (Child.Height <= 0);
      { A text box's or line break's fragments count instead (a line
        break box has no position of its own). }
      if not (Child.Kind in [bkText, bkLineBreak]) and not Child.IsAbsolutelyPositioned then
      begin
        MarginRight := SetAsideRightMargin(Box, Child);
        if ChainsMargins and not Child.IsFloating then
        begin
          if Child.CollapsesThrough then
          begin
            ChainPositive := Max(ChainPositive, Child.BottomPositive);
            ChainNegative := Min(ChainNegative, Child.BottomNegative);
          end
          else
          begin
            ChainEnd := ChildY + Child.Height;
            ChainPositive := Child.BottomPositive;
            ChainNegative := Child.BottomNegative;
          end;
          if not Empty then
            Reach(ContentRight, ContentBottom, ChildX + Child.Width + MarginRight,
              ChainEnd + ChainPositive + ChainNegative);
        end
        else if not Empty then
        begin
          MarginBottom := 0;
          if KeepsMargins then
            MarginBottom := Child.Margin[sideBottom];
          if not Scrolls then
          begin
            MarginRight := Min(0, MarginRight);
            MarginBottom := Min(0, MarginBottom);
          end;
          Reach(ContentRight, ContentBottom, ChildX + Child.Width + MarginRight, ChildY + Child.Height + MarginBottom);
        end;
      end;
      if not (Child.Kind in [bkText, bkLineBreak]) and not Empty then
        Reach(Right, Bottom, ChildX + Child.Width, ChildY + Child.Height);
      if not (bfClipsOverflow in Child.Flags) then
        Reach(Right, Bottom, ChildX + Child.DescendantRight, ChildY + Child.DescendantBottom);
    end;
    if bfScrollContainer in Child.Flags then
      SetScrollSize(Child);
    Child := Child.NextSibling;
  end;
  if Box.Inline <> nil then
    for Index := 0 to Box.Inline.FragmentCount - 1 do
    begin
      Fragment := @Box.Inline.Fragments[Index];
      Reach(Right, Bottom, Fragment^.X + Fragment^.Width, Fragment^.Y + Fragment^.Height);
      Reach(ContentRight, ContentBottom, Fragment^.X + Fragment^.Width, Fragment^.Y + Fragment^.Height);
    end;
  Box.DescendantRight := Right;
  Box.DescendantBottom := Bottom;
  Box.ContentRight := ContentRight;
  Box.ContentBottom := ContentBottom;
  Box.Flags := Box.Flags - [bfOverflowDirty, bfChildOverflowDirty];
end;

procedure UpdateScrollableOverflow(Root: TLayoutBox);
begin
  if NeedsUpdate(Root) then
    UpdateBox(Root);
end;

end.
