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
  Decoded pixels kept only where they may soon be painted, as browsers
  discard the decoded images of a page far from the viewport.

  An element image whose loader kept its file (a still raster image of
  at least 64 kB of pixels: TDocumentResources.KeepElementImageSource)
  may lose its pixels: the TImage stays, 0 x 0, so nothing that holds
  it is left dangling, and the layout does not change (its natural
  size was given explicitly). A sweep after a layout update decodes
  again, at once, the images within NearViewports viewport heights of
  the viewport, and drops those farther than FarViewports once they
  stayed that far for DiscardDelay ms. An image without a box (display:
  none) counts as far. A box inside a scroll container is judged by the
  outermost such container (its own scrolling is not followed), one
  that is fixed or sticky (or inside one) as near. A frame that does not
  show drops all its images at once (DiscardElementImages); a frame
  whose box is farther than FarViewports from its parent's viewport
  does not show either until it comes within NearViewports
  (TDocumentLayout.UpdateFrames), as other engines throttle the
  rendering of frames out of view.

  Animated images and SVG keep their pixels: the loader keeps no file
  for them.
}
unit Web.Layout.ImageMemory;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Boxes,
  Web.Layout.Resources,
  Web.Layout.Document;

const
  NearViewports = 1.0;
  FarViewports = 2.5;
  DiscardDelay = 2000;

{ CSS px between a box (or the scroll container it is in) and the
  layout's viewport; 0 when it overlaps it or stays in view (fixed,
  sticky), MaxSingle for no box. }
function BoxDistanceFromViewport(Layout: TDocumentLayout; Box: TLayoutBox): Single;
{ Drops the pixels of every image that can lose them (the document's
  frame does not show). }
procedure DiscardElementImages(Resources: TDocumentResources);
{ Decodes again the images near the viewport, drops those far from it
  for long enough; True while some far image waits for its turn. }
function SweepElementImages(Layout: TDocumentLayout; Resources: TDocumentResources): Boolean;

implementation

uses
  SysUtils,
  Math,
  Css.Keywords,
  Css.PropertyIds;

procedure DiscardElementImages(Resources: TDocumentResources);
var
  Index: Integer;
begin
  for Index := 0 to Resources.ElementImageCount - 1 do
    Resources.DiscardElementImageAt(Index);
end;

function StaysInView(Box: TLayoutBox): Boolean;
begin
  Result := (Box.Style <> nil) and KeywordIn(Box.Style.Keyword(cpPosition), [kwFixed, kwSticky]);
end;

{ CSS px between the box (or the scroll container it is in) and the
  viewport's band from Top to Bottom; 0 when it overlaps or stays in
  view, MaxSingle without a box. }
function DistanceFromView(Layout: TDocumentLayout; Box: TLayoutBox; Top, Bottom: Single): Single;
var
  Anchor, Ancestor: TLayoutBox;
  X, Y: Single;
begin
  if Box = nil then
    Exit(MaxSingle);
  if StaysInView(Box) then
    Exit(0);
  Anchor := Box;
  Ancestor := Box.Parent;
  while (Ancestor <> nil) and (Ancestor.Parent <> nil) do
  begin
    if StaysInView(Ancestor) then
      Exit(0);
    if bfScrollContainer in Ancestor.Flags then
      Anchor := Ancestor;
    Ancestor := Ancestor.Parent;
  end;
  Anchor.AbsolutePosition(X, Y);
  if Y + Anchor.Height < Top then
    Result := Top - (Y + Anchor.Height)
  else if Y > Bottom then
    Result := Y - Bottom
  else
    Result := 0;
end;

function BoxDistanceFromViewport(Layout: TDocumentLayout; Box: TLayoutBox): Single;
var
  ScrollX, ScrollY: Single;
begin
  Layout.GetScrollOffset(nil, ScrollX, ScrollY);
  Result := DistanceFromView(Layout, Box, ScrollY, ScrollY + Layout.ViewportHeight);
end;

function SweepElementImages(Layout: TDocumentLayout; Resources: TDocumentResources): Boolean;
var
  Index: Integer;
  Entry: PElementImage;
  Now: QWord;
  ScrollX, ScrollY, Distance, Near, Far: Single;
begin
  Result := False;
  if Resources.ElementImageCount = 0 then
    Exit;
  Now := GetTickCount64;
  Layout.GetScrollOffset(nil, ScrollX, ScrollY);
  Near := Layout.ViewportHeight * NearViewports;
  Far := Layout.ViewportHeight * FarViewports;
  for Index := 0 to Resources.ElementImageCount - 1 do
  begin
    Entry := Resources.ElementImageAt(Index);
    if Entry^.Encoded = nil then
      Continue;
    Distance := DistanceFromView(Layout, Layout.BoxOf(Entry^.Element), ScrollY, ScrollY + Layout.ViewportHeight);
    if Distance <= Near then
    begin
      Entry^.UnwantedSince := 0;
      if Entry^.Discarded then
        Resources.RestoreElementImageAt(Index);
    end
    else if (Distance > Far) and not Entry^.Discarded then
    begin
      if Entry^.UnwantedSince = 0 then
        Entry^.UnwantedSince := Now;
      if Now - Entry^.UnwantedSince >= DiscardDelay then
        Resources.DiscardElementImageAt(Index)
      else
        Result := True;
    end;
  end;
end;

end.
