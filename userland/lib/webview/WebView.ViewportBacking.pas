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
  The picture of a document's viewport kept between paints (the web
  view's backing surface; webbrowse and the host tests paint through
  the same code), and what in it is out of date.

  The pixels outside the dirty areas always show one display list - the
  one whose signature is kept (Shown) - at the scroll offset kept. Sync
  brings the dirty areas up to date with the layout and its painter:

  1. what the layout says changed (paint-only changes: their rectangles;
     anything at all: everything);
  2. the painter's list, if it is another than the one shown, compared
     with it (Web.Paint.ListSignatures): only where they differ is
     dirty. With Refresh the list is built again first if the layout
     moved on; without (a layout waits for the next frame) the list
     stays as it is, and a scroll meanwhile paints from it;
  3. the viewport scrolled since: the pixels and the dirty areas move
     along, the strip that came into view and the fixed and sticky
     boxes that stay are dirty (Web.Paint.ScrollDamage); a step that is
     not whole device pixels, sideways, or as tall as the view makes
     everything dirty.

  PaintDirty then paints the dirty areas from that same list.

  With a display port (EnsureSize's Margin) the surface reaches Margin
  rows above and below the viewport (row Margin is the viewport's top),
  painted like the viewport, so a browser moving the picture itself
  while the renderer is busy has the page to show there, as Gecko
  paints a display port around the viewport for APZ. The fixed boxes
  then go to a layer of their own (FixedLayer, transparent elsewhere,
  the viewport's size) which stays where it is while the picture moves;
  the port holds what scrolls. Sticky boxes that can be drawn apart
  (Web.Paint.StickyLayers) are left out of it and go to layers of their
  own, drawn at offset 0 with what of them the port can show; whoever
  shows the picture puts each where its offset for the scroll of the
  moment puts it (DrawStickyLayers here, the browser from the frame's
  sticky layers), as Gecko's compositor moves sticky layers. The rest
  stay in the port and move with the page until the renderer catches
  up.
}
unit WebView.ViewportBacking;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Surfaces, Drawing.Rectangles, Web.Layout.Document, Web.Paint.Painter, Web.Paint.ListSignatures,
  Web.Paint.Raster, Web.Paint.DisplayList, Web.Paint.StickyLayers, Drawing.Canvas, WebView.DirtyAreas;

type
  { A sticky layer's pixels. }
  TBackingStickyLayer = record
    Layer: TStickyLayer;
    { The box it is for (to tell the layers of two lists apart). }
    Box: TObject;
    Surface: TSurface;
    { The document's device pixel (at offset 0) its pixel (0, 0) shows. }
    Left, Top: LongInt;
    { Only the part the port could show at the scroll it was painted
      at: painted again when the viewport scrolls. }
    Cut: Boolean;
  end;
  TBackingStickyLayerArray = array of TBackingStickyLayer;
  TViewportBacking = class
  private
    FSurface: TSurface;
    FDirty: TDirtyAreas;
    FValid: Boolean;
    FScale: Double;
    FScrollX, FScrollY: Single;
    FShown: TListSignature;
    FShifted: Boolean;
    { The display port: rows above and below the viewport. }
    FMargin: LongInt;
    FViewHeight: LongInt;
    FFixedLayer: TSurface;
    FFixedDirty, FHasFixedLayer, FFixedChanged: Boolean;
    { Rows of the surface painted or moved since TakePortDamage. }
    FPortDamage: TRectangle;
    { With a port: the sticky layers, the list revision they were found
      in, and the push items the port leaves out. }
    FStickyLayers: TBackingStickyLayerArray;
    FStickyRevision: LongWord;
    FLeftOut: TItemIndexArray;
    FStickyDirty, FStickyChanged: Boolean;
    FStickyRowLimit: LongInt;
    { The layout and painter of the last Sync. }
    FLayout: TDocumentLayout;
    FPainter: TDocumentPainter;
    procedure FindLayers(Painter: TDocumentPainter);
    procedure PaintStickyLayers(Layout: TDocumentLayout; Painter: TDocumentPainter);
    procedure ReleaseStickyLayers;
    function StickyLayersCurrent: Boolean;
    function MarginCss: Single;
    function ListHasFixedGroups(Painter: TDocumentPainter): Boolean;
    procedure DirtyWhole;
    procedure TakeLayoutDamage(Layout: TDocumentLayout);
    procedure TakeListChanges(Layout: TDocumentLayout; Painter: TDocumentPainter);
    procedure FollowScroll(Layout: TDocumentLayout; Painter: TDocumentPainter);
  public
    { Where a sticky layer goes in the viewport for the scroll the
      pixels show (device pixels). }
    procedure StickyLayerPlace(Index: Integer; out X, Y: LongInt);
    { The sticky layers over Canvas, whose row ViewTop is the viewport's
      top, where their offsets for the scroll the pixels show put them. }
    procedure DrawStickyLayers(var Canvas: TCanvas; ViewTop: LongInt);
    { A sticky layer's constraints along the page, in the document's
      device pixels (Web.Paint.StickyAxis's arguments); False when the
      layers are not the list's. }
    function StickyLayerConstraints(Index: Integer; out BoxTop, BoxHeight, LimitTop, LimitBottom, InsetTop,
      InsetBottom: Double; out HasTop, HasBottom: Boolean): Boolean;
    { Whether the sticky layers were painted or moved since the last
      call. }
    function TakeStickyLayersChange: Boolean;
    destructor Destroy; override;
    { A surface for a viewport of Width x Height device pixels, with
      Margin rows of display port above and below; True when it is a
      new one (all of it dirty). }
    function EnsureSize(Width, Height: LongInt; Margin: LongInt = 0): Boolean;
    { Everything dirty (another document, a new scale). }
    procedure Invalidate;
    { The dirty areas brought up to date (see above), at device Scale. }
    procedure Sync(Layout: TDocumentLayout; Painter: TDocumentPainter; Scale: Double; Refresh: Boolean);
    { Paints the dirty areas from the painter's list as built (after
      Sync), and the layers; the device pixels painted. }
    function PaintDirty(Painter: TDocumentPainter): Int64;
    procedure Release;
    { What of the surface was painted or moved since the last call (its
      bounding box); False when nothing. }
    function TakePortDamage(out Damage: TRectangle): Boolean;
    { Whether the fixed layer was painted since the last call. }
    function TakeFixedLayerChange: Boolean;
    { The viewport's part of the surface. }
    function ViewportArea: TRectangle;
    property Surface: TSurface read FSurface;
    property Margin: LongInt read FMargin;
    { With a display port and fixed boxes: the fixed boxes, over
      transparent pixels, drawn over the viewport's part. }
    property FixedLayer: TSurface read FFixedLayer;
    property HasFixedLayer: Boolean read FHasFixedLayer;
    { With a display port: the sticky boxes drawn apart. }
    property StickyLayers: TBackingStickyLayerArray read FStickyLayers;
    { The push items of the list the port leaves out. }
    property LeftOut: TItemIndexArray read FLeftOut;
    { The rows all sticky layers may take together (EnsureSize: the
      viewport's height). }
    property StickyRowLimit: LongInt read FStickyRowLimit;
    property Dirty: TDirtyAreas read FDirty;
    { Whether the last Sync moved the pixels for a scroll. }
    property Shifted: Boolean read FShifted;
  end;

{ Moves Surface's rows by Delta (positive: the content goes up); Exposed:
  the rows that came into view. }
procedure ShiftSurfaceRows(var Surface: TSurface; Delta: LongInt; out Exposed: TRectangle);

implementation

uses
  Math, Drawing.Colors, Web.Layout.Damage, Web.Paint.ScrollDamage;

procedure ShiftSurfaceRows(var Surface: TSurface; Delta: LongInt; out Exposed: TRectangle);
var
  Row: LongInt;
  RowBytes: PtrUInt;
begin
  Exposed := MakeRectangle(0, 0, 0, 0);
  if Delta = 0 then
    Exit;
  RowBytes := PtrUInt(Surface.Width) * SizeOf(LongWord);
  if Delta > 0 then
  begin
    for Row := 0 to Surface.Height - Delta - 1 do
      Move(SurfaceLine(Surface, Row + Delta)^, SurfaceLine(Surface, Row)^, RowBytes);
    Exposed := MakeRectangle(0, Surface.Height - Delta, Surface.Width, Delta);
  end
  else
  begin
    { Downwards from the bottom (a signed loop: Row stays above -Delta). }
    Row := Surface.Height - 1;
    while Row >= -Delta do
    begin
      Move(SurfaceLine(Surface, Row + Delta)^, SurfaceLine(Surface, Row)^, RowBytes);
      Dec(Row);
    end;
    Exposed := MakeRectangle(0, 0, Surface.Width, -Delta);
  end;
end;

destructor TViewportBacking.Destroy;
begin
  Release;
  inherited Destroy;
end;

procedure TViewportBacking.Release;
begin
  FreeSurface(FSurface);
  FSurface := Default(TSurface);
  FreeSurface(FFixedLayer);
  FFixedLayer := Default(TSurface);
  FHasFixedLayer := False;
  ReleaseStickyLayers;
  FLayout := nil;
  FPainter := nil;
  FValid := False;
  ClearDirtyAreas(FDirty);
  FShown := Default(TListSignature);
end;

function TViewportBacking.EnsureSize(Width, Height: LongInt; Margin: LongInt): Boolean;
begin
  Margin := Max(0, Margin);
  if (FSurface.Pixels <> nil) and (FSurface.Width = Width) and (FViewHeight = Height) and (FMargin = Margin) then
    Exit(False);
  Release;
  FMargin := Margin;
  FViewHeight := Height;
  FStickyRowLimit := Height;
  if not CreateSurface(FSurface, Width, Height + 2 * Margin, ColorWhite) then
    FSurface := Default(TSurface);
  if (Margin > 0) and (FSurface.Pixels <> nil) and not CreateSurface(FFixedLayer, Width, Height, 0) then
    FFixedLayer := Default(TSurface);
  FValid := False;
  Result := True;
end;

function TViewportBacking.ViewportArea: TRectangle;
begin
  Result := MakeRectangle(0, FMargin, FSurface.Width, FViewHeight);
end;

function TViewportBacking.MarginCss: Single;
begin
  if FScale > 0 then
    Result := FMargin / FScale
  else
    Result := 0;
end;

function TViewportBacking.ListHasFixedGroups(Painter: TDocumentPainter): Boolean;
var
  Index: Integer;
begin
  Result := False;
  for Index := 0 to Painter.DisplayList.Count - 1 do
    if Painter.DisplayList.Items[Index].Kind = diPushFixed then
      Exit(True);
end;

function TViewportBacking.TakePortDamage(out Damage: TRectangle): Boolean;
begin
  Damage := FPortDamage;
  Result := not RectangleIsEmpty(Damage);
  FPortDamage := MakeRectangle(0, 0, 0, 0);
end;

function TViewportBacking.TakeFixedLayerChange: Boolean;
begin
  Result := FFixedChanged;
  FFixedChanged := False;
end;

procedure TViewportBacking.Invalidate;
begin
  FValid := False;
  ReleaseStickyLayers;
  FLayout := nil;
  FPainter := nil;
end;

{ Whether the sticky layers belong to the painter's list as it is. }
function TViewportBacking.StickyLayersCurrent: Boolean;
begin
  Result := (FPainter <> nil) and (FLayout <> nil) and (Length(FStickyLayers) > 0) and
    (FPainter.DisplayList.Revision = FStickyRevision);
end;

procedure TViewportBacking.DirtyWhole;
var
  Whole: TRectangle;
begin
  Whole := MakeRectangle(0, 0, FSurface.Width, FSurface.Height);
  ClearDirtyAreas(FDirty);
  AddDirtyArea(FDirty, Whole, Whole);
  FFixedDirty := True;
  FStickyDirty := True;
end;

{ 1: what the layout says changed, at the offset the pixels show. }
procedure TViewportBacking.TakeLayoutDamage(Layout: TDocumentLayout);
var
  Rectangles: TDamageRectangleArray;
  ListChanged: Boolean;
begin
  if Layout.PaintDamage(Rectangles, ListChanged) then
  begin
    AddDamageAreas(FDirty, Rectangles, FScrollX, FScrollY - MarginCss, FScale, MakeRectangle(0, 0, FSurface.Width,
      FSurface.Height));
    if Length(Rectangles) > 0 then
    begin
      FFixedDirty := True;
      FStickyDirty := True;
    end;
  end
  else
    DirtyWhole;
  { A changed list is compared once the painter has it (2). }
  Layout.AcknowledgePaint;
end;

{ 2: the painter's list against the one the pixels show. }
procedure TViewportBacking.TakeListChanges(Layout: TDocumentLayout; Painter: TDocumentPainter);
var
  Rectangles: TDamageRectangleArray;
begin
  if Pointer(Painter.Signature.Units) = Pointer(FShown.Units) then
    Exit;
  { Fixed units are anchored to the viewport: with a port, the fixed
    layer is painted again instead. }
  if SignatureDamage(FShown, Painter.Signature, FScrollX, FScrollY - MarginCss, Layout.ViewportWidth,
    Layout.ViewportHeight + 2 * MarginCss, Rectangles) then
    AddDamageAreas(FDirty, Rectangles, FScrollX, FScrollY - MarginCss, FScale, MakeRectangle(0, 0, FSurface.Width,
      FSurface.Height))
  else
    DirtyWhole;
  FFixedDirty := True;
  FStickyDirty := True;
  FShown := Painter.Signature;
end;

{ 3: the viewport's scrolling since the pixels were painted. }
procedure TViewportBacking.FollowScroll(Layout: TDocumentLayout; Painter: TDocumentPainter);
var
  NewX, NewY: Single;
  Pixels: Double;
  Whole, Exposed: TRectangle;
  Areas: TScrollDamageAreas;
  Index: Integer;
begin
  Layout.GetScrollOffset(nil, NewX, NewY);
  if (NewX = FScrollX) and (NewY = FScrollY) then
    Exit;
  Whole := MakeRectangle(0, 0, FSurface.Width, FSurface.Height);
  Pixels := (NewY - FScrollY) * FScale;
  if (NewX = FScrollX) and (Abs(Pixels - Round(Pixels)) < 0.001) and (Abs(Round(Pixels)) < FSurface.Height) and
    ScrollDamageAreas(Painter.DisplayList, FScrollX, FScrollY, NewX, NewY, Layout.ViewportWidth,
      Layout.ViewportHeight, Areas) then
  begin
    ShiftDirtyAreas(FDirty, Round(Pixels), Whole);
    ShiftSurfaceRows(FSurface, Round(Pixels), Exposed);
    AddDirtyArea(FDirty, Exposed, Whole);
    { Viewport areas (fixed boxes, whose pixels a port leaves out, and
      sticky ones) at the viewport's rows of the port. }
    for Index := 0 to High(Areas) do
    begin
      Areas[Index].Top := Areas[Index].Top + MarginCss;
      Areas[Index].Bottom := Areas[Index].Bottom + MarginCss;
    end;
    AddScrollDamageAreas(FDirty, Areas, FScale, Whole);
    FPortDamage := Whole;
    FShifted := True;
  end
  else
    DirtyWhole;
  FScrollX := NewX;
  FScrollY := NewY;
  { Layers cut to what the port showed: what it shows now. }
  for Index := 0 to High(FStickyLayers) do
    if FStickyLayers[Index].Cut then
      FStickyDirty := True;
end;

procedure TViewportBacking.Sync(Layout: TDocumentLayout; Painter: TDocumentPainter; Scale: Double;
  Refresh: Boolean);
begin
  FShifted := False;
  if (FSurface.Pixels = nil) or (Layout = nil) or (Painter = nil) then
    Exit;
  FLayout := Layout;
  FPainter := Painter;
  { A list built before an update built or laid out boxes again reads
    boxes that may be gone: built anew, whatever the caller asked; and
    from boxes brought up to date first if the document changed again
    since (a layout a script forced between frames: the only time a
    paint lays out). }
  if not Painter.Paintable and Layout.NeedsUpdate then
    Layout.Update;
  if Refresh or not Painter.Paintable then
    Painter.Refresh;
  if not FValid or (Scale <> FScale) then
  begin
    FScale := Scale;
    DirtyWhole;
    Layout.GetScrollOffset(nil, FScrollX, FScrollY);
    Layout.AcknowledgePaint;
    FShown := Painter.Signature;
    FValid := True;
    FindLayers(Painter);
    Exit;
  end;
  TakeLayoutDamage(Layout);
  TakeListChanges(Layout, Painter);
  FollowScroll(Layout, Painter);
  FindLayers(Painter);
end;

procedure TViewportBacking.ReleaseStickyLayers;
var
  Index: Integer;
begin
  for Index := 0 to High(FStickyLayers) do
    FreeSurface(FStickyLayers[Index].Surface);
  FStickyLayers := nil;
  FLeftOut := nil;
  FStickyRevision := 0;
end;

{ The sticky groups drawn apart, found again for another list; when
  others than before are, the port is painted again whole (the list
  comparison does not see a box go into or out of it). }
procedure TViewportBacking.FindLayers(Painter: TDocumentPainter);
var
  Found: TStickyLayerArray;
  Kept: TBackingStickyLayerArray;
  Index, Count: Integer;
  Rows, Budget: LongInt;
  Same: Boolean;
begin
  if (FMargin = 0) or (FScale <= 0) then
    Exit;
  if (FStickyRevision <> 0) and (FStickyRevision = Painter.DisplayList.Revision) then
    Exit;
  Found := FindStickyLayers(Painter.DisplayList);
  { Within the rows the layers may take together (each at most what
    the port shows). }
  Kept := nil;
  Count := 0;
  Budget := FStickyRowLimit;
  for Index := 0 to High(Found) do
  begin
    Rows := Min(Ceil((Found[Index].InkBottom - Found[Index].InkTop) * FScale) + 1, FSurface.Height);
    if Rows > Budget then
      Continue;
    Dec(Budget, Rows);
    SetLength(Kept, Count + 1);
    Kept[Count] := Default(TBackingStickyLayer);
    Kept[Count].Layer := Found[Index];
    Kept[Count].Box := Painter.DisplayList.Items[Found[Index].PushIndex].Box;
    Inc(Count);
  end;
  Same := Length(Kept) = Length(FStickyLayers);
  if Same then
    for Index := 0 to High(Kept) do
      if Kept[Index].Box <> FStickyLayers[Index].Box then
        Same := False;
  ReleaseStickyLayers;
  FStickyRevision := Painter.DisplayList.Revision;
  FStickyLayers := Kept;
  SetLength(FLeftOut, Length(Kept));
  for Index := 0 to High(Kept) do
    FLeftOut[Index] := Kept[Index].Layer.PushIndex;
  if not Same then
    DirtyWhole;
  FStickyDirty := True;
end;

{ Each layer painted with what of it the port can show at the scroll
  of the moment. }
procedure TViewportBacking.PaintStickyLayers(Layout: TDocumentLayout; Painter: TDocumentPainter);
var
  Index: Integer;
  OffsetX, OffsetY: Single;
  Left, Top, Right, Bottom, WindowTop, WindowLeft: LongInt;
  Layer: ^TBackingStickyLayer;
begin
  for Index := 0 to High(FStickyLayers) do
  begin
    Layer := @FStickyLayers[Index];
    StickyLayerOffset(Painter.DisplayList, Layer^.Layer, FScrollX, FScrollY, Layout.ViewportWidth,
      Layout.ViewportHeight, OffsetX, OffsetY);
    Left := Floor(Layer^.Layer.InkLeft * FScale);
    Top := Floor(Layer^.Layer.InkTop * FScale);
    Right := Ceil(Layer^.Layer.InkRight * FScale);
    Bottom := Ceil(Layer^.Layer.InkBottom * FScale);
    { The viewport's columns and the port's rows at this scroll, in the
      layer's own (offset 0) document pixels. }
    WindowLeft := Floor((FScrollX - OffsetX) * FScale);
    WindowTop := Floor((FScrollY - OffsetY) * FScale) - FMargin;
    Layer^.Cut := (Left < WindowLeft) or (Top < WindowTop) or (Right > WindowLeft + FSurface.Width) or
      (Bottom > WindowTop + FSurface.Height);
    Left := Max(Left, WindowLeft);
    Top := Max(Top, WindowTop);
    Right := Min(Right, WindowLeft + FSurface.Width);
    Bottom := Min(Bottom, WindowTop + FSurface.Height);
    Layer^.Left := Left;
    Layer^.Top := Top;
    if (Right <= Left) or (Bottom <= Top) then
    begin
      FreeSurface(Layer^.Surface);
      Layer^.Surface := Default(TSurface);
      Continue;
    end;
    if (Layer^.Surface.Pixels = nil) or (Layer^.Surface.Width <> Right - Left) or
      (Layer^.Surface.Height <> Bottom - Top) then
    begin
      FreeSurface(Layer^.Surface);
      if not CreateSurface(Layer^.Surface, Right - Left, Bottom - Top, 0) then
      begin
        Layer^.Surface := Default(TSurface);
        Continue;
      end;
    end;
    Painter.PaintStickyLayerAsBuilt(Layer^.Surface, Layer^.Layer.PushIndex, Left / FScale, Top / FScale);
  end;
end;

procedure TViewportBacking.StickyLayerPlace(Index: Integer; out X, Y: LongInt);
var
  OffsetX, OffsetY: Single;
begin
  StickyLayerOffset(FPainter.DisplayList, FStickyLayers[Index].Layer, FScrollX, FScrollY, FLayout.ViewportWidth,
    FLayout.ViewportHeight, OffsetX, OffsetY);
  X := FStickyLayers[Index].Left + Round((OffsetX - FScrollX) * FScale);
  Y := FStickyLayers[Index].Top + Round((OffsetY - FScrollY) * FScale);
end;

procedure TViewportBacking.DrawStickyLayers(var Canvas: TCanvas; ViewTop: LongInt);
var
  Index: Integer;
  X, Y: LongInt;
begin
  if not StickyLayersCurrent then
    Exit;
  for Index := 0 to High(FStickyLayers) do
    if FStickyLayers[Index].Surface.Pixels <> nil then
    begin
      StickyLayerPlace(Index, X, Y);
      DrawSurface(Canvas, FStickyLayers[Index].Surface, MakeRectangle(0, 0, FStickyLayers[Index].Surface.Width,
        FStickyLayers[Index].Surface.Height), X, ViewTop + Y, True, 255);
    end;
end;

function TViewportBacking.StickyLayerConstraints(Index: Integer; out BoxTop, BoxHeight, LimitTop, LimitBottom,
  InsetTop, InsetBottom: Double; out HasTop, HasBottom: Boolean): Boolean;
var
  Item: PDisplayItem;
  Run: TStickyRun;
begin
  Result := StickyLayersCurrent and (Index >= 0) and (Index < Length(FStickyLayers));
  if not Result then
    Exit;
  Item := @FPainter.DisplayList.Items[FStickyLayers[Index].Layer.PushIndex];
  Run := FPainter.DisplayList.Stickies[Item^.Index];
  BoxTop := Item^.Y * FScale;
  BoxHeight := Item^.Height * FScale;
  LimitTop := Run.LimitTop * FScale;
  LimitBottom := Run.LimitBottom * FScale;
  InsetTop := Run.InsetTop * FScale;
  InsetBottom := Run.InsetBottom * FScale;
  HasTop := Run.HasTop;
  HasBottom := Run.HasBottom;
end;

function TViewportBacking.TakeStickyLayersChange: Boolean;
begin
  Result := FStickyChanged;
  FStickyChanged := False;
end;

function TViewportBacking.PaintDirty(Painter: TDocumentPainter): Int64;
var
  Index: Integer;
begin
  Result := 0;
  if FSurface.Pixels = nil then
    Exit;
  { The fixed layer, when the list or what it draws changed. }
  if FFixedDirty and (FFixedLayer.Pixels <> nil) then
  begin
    FFixedDirty := False;
    FHasFixedLayer := ListHasFixedGroups(Painter);
    if FHasFixedLayer then
      Painter.PaintLayerAreasAsBuilt(FFixedLayer, [MakeRectangle(0, 0, FFixedLayer.Width, FFixedLayer.Height)], 0,
        rlFixed);
    FFixedChanged := True;
  end;
  if FStickyDirty and (FMargin > 0) and StickyLayersCurrent then
  begin
    FStickyDirty := False;
    PaintStickyLayers(FLayout, Painter);
    FStickyChanged := True;
  end;
  if DirtyAreasEmpty(FDirty) then
    Exit;
  if FMargin = 0 then
    Painter.PaintAreasAsBuilt(FSurface, Copy(FDirty.Areas, 0, FDirty.Count))
  else
    Painter.PaintLayerAreasAsBuilt(FSurface, Copy(FDirty.Areas, 0, FDirty.Count), -FMargin, rlScrolled,
      FLeftOut);
  for Index := 0 to FDirty.Count - 1 do
    if RectangleIsEmpty(FPortDamage) then
      FPortDamage := FDirty.Areas[Index]
    else
      FPortDamage := BoundingRectangle(FPortDamage, FDirty.Areas[Index]);
  Result := DirtyPixelCount(FDirty);
  ClearDirtyAreas(FDirty);
end;

end.
