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
  The pieces the desktop's pop-ups are painted from (a program's menu,
  the thumbnails, the window switcher, the overview, the hidden icons,
  notifications), in the theme's look: in the outlined look a flat face
  in the menu colour with a rounded outline (the display server rounds
  the corners and casts the shadow of a window made with
  WindowPopupShape), rounded rows and cells in the accent, separator
  lines and headings in the accent's link colour; otherwise a raised
  bevel, square highlights and etched lines as before.
}
unit Desktop.FlyoutPainting;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Controls.OutlinedParts;

{ A pop-up's face filling Box (its whole window). A TPopupWindow draws
  its own rounded outline over it; another window calls
  DrawFlyoutOutline after its content. }
procedure PaintFlyoutFace(const Canvas: TCanvas; const Box: TRectangle);
procedure DrawFlyoutOutline(const Canvas: TCanvas; const Box: TRectangle);
{ The row under the pointer in a menu-like list (its text is drawn in
  Theme.MenuSelectionText). }
procedure PaintHotRow(const Canvas: TCanvas; const Row: TRectangle);
{ A cell (a thumbnail, a window in the switcher or the overview): Hot
  under the pointer, Chosen when it is the one picked. }
procedure PaintFlyoutCell(const Canvas: TCanvas; const Cell: TRectangle; Hot, Chosen: Boolean);
{ A heading's text colour (Recent, Pinned, Tasks). }
function FlyoutHeadingColor: TColor;
{ A separator across from Left to Right in the middle of a row at
  Middle. }
procedure DrawFlyoutSeparator(const Canvas: TCanvas; Left, Right, Middle: LongInt);
{ The frame round a window's picture. }
procedure DrawPictureFrame(const Canvas: TCanvas; const Box: TRectangle);
{ A small close button's face (Hot: under the pointer). }
procedure PaintCloseFace(const Canvas: TCanvas; const Box: TRectangle; Hot: Boolean);
{ A small push button's face (a thumbnail button). }
procedure PaintSmallButton(const Canvas: TCanvas; const Box: TRectangle; State: TPartState);

implementation

uses
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Painting;

procedure PaintFlyoutFace(const Canvas: TCanvas; const Box: TRectangle);
begin
  FillRectangle(Canvas, Box, Theme.Menu);
  if not Theme.OutlinedLook then
    DrawBevel(Canvas, Box, RaisedThemeBevel);
end;

procedure DrawFlyoutOutline(const Canvas: TCanvas; const Box: TRectangle);
begin
  if Theme.OutlinedLook then
    DrawRoundedOutline(Canvas, Box, MenuRadius, OutlineWidth, Theme.Outline);
end;

procedure PaintHotRow(const Canvas: TCanvas; const Row: TRectangle);
begin
  if Theme.OutlinedLook then
    FillRoundedBox(Canvas, Row, Scaled(4), Theme.MenuSelection)
  else
    FillRectangle(Canvas, Row, Theme.MenuSelection);
end;

procedure PaintFlyoutCell(const Canvas: TCanvas; const Cell: TRectangle; Hot, Chosen: Boolean);
begin
  if not (Hot or Chosen) then
    Exit;
  if Theme.OutlinedLook then
  begin
    if Chosen then
      DrawOutlinedBox(Canvas, Cell, ControlRadius, Theme.AccentSoft, Theme.Accent)
    else
      DrawOutlinedBox(Canvas, Cell, ControlRadius, MixColors(Theme.Menu, Theme.AccentSoft, 160),
        MixColors(Theme.Outline, Theme.Accent, 120));
    Exit;
  end;
  FillRectangle(Canvas, Cell, MixColors(Theme.Menu, Theme.MenuSelection, 64));
  DrawRectangleOutline(Canvas, Cell, Theme.MenuSelection);
  if Chosen then
    DrawRectangleOutline(Canvas, InflateRectangle(Cell, -1), Theme.MenuSelection);
end;

function FlyoutHeadingColor: TColor;
begin
  if Theme.OutlinedLook then
    Result := Theme.Link
  else
    Result := Theme.Shadow;
end;

procedure DrawFlyoutSeparator(const Canvas: TCanvas; Left, Right, Middle: LongInt);
begin
  DrawEtchedHorizontalLine(Canvas, Left, Right, Middle - BevelLine);
end;

procedure DrawPictureFrame(const Canvas: TCanvas; const Box: TRectangle);
begin
  if Theme.OutlinedLook then
    DrawRectangleOutline(Canvas, Box, Theme.Separator)
  else
    DrawRectangleOutline(Canvas, Box, Theme.Shadow);
end;

procedure PaintCloseFace(const Canvas: TCanvas; const Box: TRectangle; Hot: Boolean);
begin
  if not Hot then
    Exit;
  if Theme.OutlinedLook then
    FillRoundedBox(Canvas, Box, ControlRadius, Theme.CloseButtonHot)
  else
    FillRectangle(Canvas, Box, Theme.Error);
end;

procedure PaintSmallButton(const Canvas: TCanvas; const Box: TRectangle; State: TPartState);
begin
  if Theme.OutlinedLook then
  begin
    DrawOutlinedButton(Canvas, Box, State, EmphasisPlain);
    Exit;
  end;
  { Bevelled, it is pressed in under the pointer. }
  FillRectangle(Canvas, Box, Theme.Face);
  if State in [PartStateHot, PartStatePressed] then
    DrawBevel(Canvas, Box, SunkenThemeBevel)
  else
    DrawBevel(Canvas, Box, RaisedThemeBevel);
end;

end.
