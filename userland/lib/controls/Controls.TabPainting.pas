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
  The outlined look's tabs (Theme.OutlinedLook, Contour), for every tab
  strip that draws them (tab controls, document tab strips): real tab
  shapes, their corners away from the pages rounded and the side
  towards them open, outlined in Theme.TabOutline.

  The chosen tab is the pages' face (TabSelectedFace) and runs an
  outline's width into the pages' frame, covering its line there, so it
  joins its page with no line between them and stands in front of the
  others; the accent's bar (TabAccentBarHeight) runs along its outer
  edge. The others sit on a slightly recessed surface (TabFace) and are
  inset a little from the pages and from each other; under the pointer
  they fade towards TabHotFace (HotLevel, 0 to 255, Controls.Fades). A
  disabled tab is flat and quiet, its accent muted.

  Every colour and size comes from the theme; the bevelled themes
  (Sunrise, Classic) draw their own tabs and never come here.
}
unit Controls.TabPainting;

{$mode objfpc}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.Orientation;

type
  TTabLook = record
    Selected: Boolean;
    Enabled: Boolean;
    { How far towards its hover look (0: not at all, 255: all the way). }
    HotLevel: Byte;
  end;

function MakeTabLook(Selected, Enabled: Boolean; HotLevel: Byte): TTabLook;
{ Where a tab that is not chosen is drawn within its place Tab (pixels):
  a little away from the pages (Side: where the tabs are, relative to
  the pages) and from its neighbours, so the chosen one stands out. }
function OutlinedTabShape(const Tab: TRectangle; Side: TTabSide; Selected: Boolean): TRectangle;
{ Tab (its place, pixels) on the edge Side of the pages whose frame's
  outline it stands on. }
procedure DrawOutlinedTab(const Canvas: TCanvas; const Tab: TRectangle; Side: TTabSide; const Look: TTabLook);
{ The pages' frame under such tabs: their face, outlined in TabOutline. }
procedure DrawOutlinedTabPages(const Canvas: TCanvas; const Pages: TRectangle);
{ The colour of a tab's caption (and glyphs). }
function OutlinedTabTextColor(const Look: TTabLook): TColor;
{ Pixels: how far a tab's content keeps from its outer edge, past the
  accent's bar. }
function OutlinedTabBarDepth: LongInt;

implementation

uses
  Windowing.Theme,
  Windowing.Connection,
  Controls.OutlinedParts;

function MakeTabLook(Selected, Enabled: Boolean; HotLevel: Byte): TTabLook;
begin
  Result.Selected := Selected;
  Result.Enabled := Enabled;
  Result.HotLevel := HotLevel;
end;

function OutlinedTabBarDepth: LongInt;
begin
  Result := Scaled(Theme.TabAccentBarHeight);
end;

function OutlinedTabShape(const Tab: TRectangle; Side: TTabSide; Selected: Boolean): TRectangle;
var
  Gap: LongInt;
  Drop: LongInt;
begin
  Result := Tab;
  if Selected then
    Exit;
  Gap := Scaled(1);
  Drop := Scaled(2);
  case Side of
    TabSideTop:
      Result := MakeRectangle(Tab.Left + Gap, Tab.Top + Drop, RectangleWidth(Tab) - 2 * Gap,
        RectangleHeight(Tab) - Drop);
    TabSideBottom:
      Result := MakeRectangle(Tab.Left + Gap, Tab.Top, RectangleWidth(Tab) - 2 * Gap, RectangleHeight(Tab) - Drop);
    TabSideLeft:
      Result := MakeRectangle(Tab.Left + Drop, Tab.Top + Gap, RectangleWidth(Tab) - Drop,
        RectangleHeight(Tab) - 2 * Gap);
    TabSideRight:
      Result := MakeRectangle(Tab.Left, Tab.Top + Gap, RectangleWidth(Tab) - Drop, RectangleHeight(Tab) - 2 * Gap);
  end;
end;

function OutlinedTabTextColor(const Look: TTabLook): TColor;
begin
  if not Look.Enabled then
    Result := Theme.DisabledText
  else if Look.Selected then
    Result := Theme.FaceText
  else
    { Quieter, coming up to the full text under the pointer. }
    Result := MixColors(MixColors(Theme.FaceText, Theme.TabFace, 70), Theme.FaceText, Look.HotLevel);
end;

procedure DrawOutlinedTabPages(const Canvas: TCanvas; const Pages: TRectangle);
begin
  DrawOutlinedBox(Canvas, Pages, ControlRadius + Scaled(1), Theme.TabSelectedFace, Theme.TabOutline);
end;

{ Box grown by Amount on Side (the side towards the pages). }
function GrownTowardPages(const Box: TRectangle; Side: TTabSide; Amount: LongInt): TRectangle;
begin
  Result := Box;
  case Side of
    TabSideTop: Result.Bottom := Result.Bottom + Amount;
    TabSideBottom: Result.Top := Result.Top - Amount;
    TabSideLeft: Result.Right := Result.Right + Amount;
    TabSideRight: Result.Left := Result.Left - Amount;
  end;
end;

{ The strip Depth pixels deep along Box's outer edge (away from the
  pages). }
function OuterEdgeOf(const Box: TRectangle; Side: TTabSide; Depth: LongInt): TRectangle;
begin
  case Side of
    TabSideBottom: Result := MakeRectangle(Box.Left, Box.Bottom - Depth, RectangleWidth(Box), Depth);
    TabSideLeft: Result := MakeRectangle(Box.Left, Box.Top, Depth, RectangleHeight(Box));
    TabSideRight: Result := MakeRectangle(Box.Right - Depth, Box.Top, Depth, RectangleHeight(Box));
  else
    Result := MakeRectangle(Box.Left, Box.Top, RectangleWidth(Box), Depth);
  end;
end;

procedure DrawOutlinedTab(const Canvas: TCanvas; const Tab: TRectangle; Side: TTabSide; const Look: TTabLook);
var
  Shape: TRectangle;
  Whole: TRectangle;
  Clipped: TCanvas;
  Capped: TCanvas;
  Radius: LongInt;
  Line: LongInt;
  Fill: TColor;
  Edge: TColor;
  Bar: TColor;
begin
  Radius := ControlRadius;
  Line := OutlineWidth;
  Shape := OutlinedTabShape(Tab, Side, Look.Selected);
  if not Look.Enabled then
  begin
    Fill := Theme.DisabledFace;
    if Look.Selected then
      Fill := Theme.TabSelectedFace;
    Edge := Theme.OutlineDisabled;
  end
  else if Look.Selected then
  begin
    Fill := Theme.TabSelectedFace;
    Edge := Theme.TabOutline;
  end
  else
  begin
    Fill := MixColors(Theme.TabFace, Theme.TabHotFace, Look.HotLevel);
    Edge := MixColors(Theme.TabOutline, Theme.OutlineHot, Look.HotLevel);
  end;
  { The rounded box runs on past the side towards the pages, where the
    clip cuts it: its corners there are cut off and that side is open.
    The chosen tab goes on over the pages' outline (its face covering
    it between its own sides). }
  Whole := GrownTowardPages(Shape, Side, Radius + 2 * Line);
  Clipped := Canvas;
  if Look.Selected then
    NarrowCanvasClip(Clipped, GrownTowardPages(Shape, Side, Line))
  else
    NarrowCanvasClip(Clipped, Shape);
  DrawOutlinedBox(Clipped, Whole, Radius, Fill, Edge);
  if not Look.Selected then
    Exit;
  { The accent's bar along the outer edge, following its rounded
    corners, over the outline there. }
  if Look.Enabled then
    Bar := Theme.Accent
  else
    Bar := MixColors(Theme.OutlineDisabled, Theme.Accent, 60);
  Capped := Clipped;
  NarrowCanvasClip(Capped, OuterEdgeOf(Shape, Side, OutlinedTabBarDepth));
  FillRoundedBox(Capped, Whole, Radius, Bar);
end;

end.
