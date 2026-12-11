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

{ loading=lazy images of the top-level document load when they come
  within LazyImageMargin of the viewport (where they are drawn: inner
  scroll containers' offsets and transforms count, as for
  getBoundingClientRect), checked each frame and after scrolls. One
  without a box (display: none) waits. A frame's document loads its
  lazy images at its load event (Web.Loading.Images). }

const
  { CSS px around the viewport (Chrome's margin on a fast network). }
  LazyImageMargin = 1250;

function TWebEngineView.LazyImageLoader: TImageLoader;
begin
  Result := nil;
  if (FPage = nil) or (FPage.Navigable = nil) or (FPage.Navigable.Loader = nil) then
    Exit;
  Result := FPage.Navigable.Loader.Images;
end;

procedure TWebEngineView.LoadLazyImagesNearViewport;
var
  Images: TImageLoader;
  Lazy: TLazyImageArray;
  Rectangles: TScriptRectArray;
  Index, Part: Integer;
  Width, Height: Double;
  ScrollX, ScrollY: Single;
  Near: Boolean;
begin
  Images := LazyImageLoader;
  if Images = nil then
    Exit;
  if not Images.ViewportDriven then
    Exit;
  if (FLayout = nil) or FLayout.NeedsUpdate or not Images.HasLazyImages then
    Exit;
  { The rectangles are in document coordinates (getBoundingClientRect
    takes the scroll off in script). }
  FLayout.GetScrollOffset(nil, ScrollX, ScrollY);
  Width := ViewportCssWidth;
  Height := ViewportCssHeight;
  Lazy := Images.LazyImages;
  for Index := 0 to High(Lazy) do
  begin
    if Lazy[Index].NodeDocument <> FDocument then
      Continue;
    Rectangles := TDocumentScriptLayout(FScriptLayout).ClientRects(Lazy[Index]);
    Near := False;
    for Part := 0 to High(Rectangles) do
      if (Rectangles[Part].X - ScrollX + Rectangles[Part].Width >= -LazyImageMargin) and
        (Rectangles[Part].X - ScrollX <= Width + LazyImageMargin) and
        (Rectangles[Part].Y - ScrollY + Rectangles[Part].Height >= -LazyImageMargin) and
        (Rectangles[Part].Y - ScrollY <= Height + LazyImageMargin) then
        Near := True;
    if Near then
      FPage.Navigable.Loader.LoadLazyImage(Lazy[Index]);
  end;
end;

{ A scroll may bring lazy images near: a frame checks them. }
procedure TWebEngineView.ScrolledNearLazyImages;
var
  Images: TImageLoader;
begin
  Images := LazyImageLoader;
  if (Images <> nil) and Images.HasLazyImages then
    RequestFrame;
end;
