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
  loading=lazy images a view loads as they come near what it shows (no
  controls: host tests drive the same code). An image loads when it
  comes within LazyImageMargin of the viewport, where it is drawn (inner
  scroll containers' offsets and transforms count, as for
  getBoundingClientRect); one without a box (display: none) waits. A
  frame's document (same process: its navigable inherits the view's
  LazyImagesByView) loads its own when they come near the frame's
  viewport and near the top-level viewport too, so a frame scrolled out
  of sight loads nothing; nor does a frame not yet laid out because it
  is far from the viewport (Web.Layout.Document's UpdateFrames) until it
  comes near enough to be.
}
unit WebView.LazyImages;

{$mode objfpc}
{$H+}

interface

uses
  Web.Layout.Document,
  Web.Script.Layout,
  Web.Navigation.Navigables;

const
  { CSS px around the viewport (Chrome's margin on a fast network). }
  LazyImageMargin = 1250;

{ Starts the lazy images of Navigable's document and its frames' that
  are near the viewport (ViewportWidth x ViewportHeight CSS px) of
  TopLayout, the layout of Navigable's document, whose script layout
  is TopScriptLayout; how many were started. Nothing while a layout is
  out of date. }
function LoadLazyImagesNear(Navigable: TNavigable; TopLayout: TDocumentLayout;
  TopScriptLayout: TDocumentScriptLayout; ViewportWidth, ViewportHeight: Double): Integer;
{ Whether Navigable's document or one of its frames' waits for lazy
  images a view loads. }
function WaitsForLazyImages(Navigable: TNavigable): Boolean;

implementation

uses
  Web.Dom,
  Web.ScriptEnvironment,
  Web.Loading.Images,
  Web.Frames.Views;

const
  MaximumFrameDepth = 16;

{ Whether a rectangle reaches within the margin of an area at (0, 0)
  (both in CSS px of the same viewport). }
function NearArea(X, Y, Width, Height, AreaWidth, AreaHeight: Double): Boolean;
begin
  Result := (X + Width >= -LazyImageMargin) and (X <= AreaWidth + LazyImageMargin) and
    (Y + Height >= -LazyImageMargin) and (Y <= AreaHeight + LazyImageMargin);
end;

function LoadDocumentLazyImages(Navigable: TNavigable; TopLayout: TDocumentLayout;
  TopScriptLayout: TDocumentScriptLayout; ViewportWidth, ViewportHeight: Double): Integer;
var
  Images: TImageLoader;
  Lazy: TLazyImageArray;
  Rectangles: TScriptRectArray;
  Document: TDocument;
  DocumentLayout: TDocumentLayout;
  ScriptLayout: TDocumentScriptLayout;
  Index, Part: Integer;
  OriginX, OriginY, ScrollX, ScrollY: Single;
  Width, Height, X, Y: Double;
  Near, IsTop: Boolean;
begin
  Result := 0;
  if Navigable.Loader = nil then
    Exit;
  Images := Navigable.Loader.Images;
  if (Images = nil) or not Images.ViewportDriven or not Images.HasLazyImages then
    Exit;
  Document := Navigable.ActiveDocument;
  if (Document = nil) or not DocumentViewportOrigin(TopLayout, Document, OriginX, OriginY, DocumentLayout) or
    DocumentLayout.NeedsUpdate then
    Exit;
  IsTop := DocumentLayout = TopLayout;
  if IsTop then
  begin
    ScriptLayout := TopScriptLayout;
    Width := ViewportWidth;
    Height := ViewportHeight;
  end
  else
  begin
    ScriptLayout := TFrameScriptLayout.Create(Document);
    Width := DocumentLayout.ViewportWidth;
    Height := DocumentLayout.ViewportHeight;
  end;
  try
    { The rectangles are in document coordinates (getBoundingClientRect
      takes the scroll off in script). }
    DocumentLayout.GetScrollOffset(nil, ScrollX, ScrollY);
    Lazy := Images.LazyImages;
    for Index := 0 to High(Lazy) do
    begin
      if Lazy[Index].NodeDocument <> Document then
        Continue;
      Rectangles := ScriptLayout.ClientRects(Lazy[Index]);
      Near := False;
      for Part := 0 to High(Rectangles) do
      begin
        X := Rectangles[Part].X - ScrollX;
        Y := Rectangles[Part].Y - ScrollY;
        if NearArea(X, Y, Rectangles[Part].Width, Rectangles[Part].Height, Width, Height) and
          (IsTop or NearArea(OriginX + X, OriginY + Y, Rectangles[Part].Width, Rectangles[Part].Height,
          ViewportWidth, ViewportHeight)) then
          Near := True;
      end;
      if Near then
      begin
        Navigable.Loader.LoadLazyImage(Lazy[Index]);
        Inc(Result);
      end;
    end;
  finally
    if not IsTop then
      ScriptLayout.Free;
  end;
end;

function LoadNavigableLazyImages(Navigable: TNavigable; TopLayout: TDocumentLayout;
  TopScriptLayout: TDocumentScriptLayout; ViewportWidth, ViewportHeight: Double; Depth: Integer): Integer;
var
  Index: Integer;
begin
  Result := 0;
  if (Navigable = nil) or (Depth > MaximumFrameDepth) then
    Exit;
  for Index := 0 to Navigable.ChildCount - 1 do
    Inc(Result, LoadNavigableLazyImages(Navigable.Child(Index), TopLayout, TopScriptLayout, ViewportWidth,
      ViewportHeight, Depth + 1));
  Inc(Result, LoadDocumentLazyImages(Navigable, TopLayout, TopScriptLayout, ViewportWidth, ViewportHeight));
end;

function LoadLazyImagesNear(Navigable: TNavigable; TopLayout: TDocumentLayout;
  TopScriptLayout: TDocumentScriptLayout; ViewportWidth, ViewportHeight: Double): Integer;
begin
  Result := 0;
  if (TopLayout = nil) or TopLayout.NeedsUpdate then
    Exit;
  Result := LoadNavigableLazyImages(Navigable, TopLayout, TopScriptLayout, ViewportWidth, ViewportHeight, 0);
end;

function NavigableWaits(Navigable: TNavigable; Depth: Integer): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Navigable = nil) or (Depth > MaximumFrameDepth) then
    Exit;
  if (Navigable.Loader <> nil) and (Navigable.Loader.Images <> nil) and Navigable.Loader.Images.ViewportDriven and
    Navigable.Loader.Images.HasLazyImages then
    Exit(True);
  for Index := 0 to Navigable.ChildCount - 1 do
    if NavigableWaits(Navigable.Child(Index), Depth + 1) then
      Exit(True);
end;

function WaitsForLazyImages(Navigable: TNavigable): Boolean;
begin
  Result := NavigableWaits(Navigable, 0);
end;

end.
