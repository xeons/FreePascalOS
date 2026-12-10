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
}
unit WebView.ViewportBacking;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Surfaces, Drawing.Rectangles, Web.Layout.Document, Web.Paint.Painter, Web.Paint.ListSignatures,
  WebView.DirtyAreas;

type
  TViewportBacking = class
  private
    FSurface: TSurface;
    FDirty: TDirtyAreas;
    FValid: Boolean;
    FScale: Double;
    FScrollX, FScrollY: Single;
    FShown: TListSignature;
    FShifted: Boolean;
    procedure DirtyWhole;
    procedure TakeLayoutDamage(Layout: TDocumentLayout);
    procedure TakeListChanges(Layout: TDocumentLayout; Painter: TDocumentPainter);
    procedure FollowScroll(Layout: TDocumentLayout; Painter: TDocumentPainter);
  public
    destructor Destroy; override;
    { A surface of Width x Height device pixels; True when it is a new
      one (all of it dirty). }
    function EnsureSize(Width, Height: LongInt): Boolean;
    { Everything dirty (another document, a new scale). }
    procedure Invalidate;
    { The dirty areas brought up to date (see above), at device Scale. }
    procedure Sync(Layout: TDocumentLayout; Painter: TDocumentPainter; Scale: Double; Refresh: Boolean);
    { Paints the dirty areas from the painter's list as built (after
      Sync); the device pixels painted. }
    function PaintDirty(Painter: TDocumentPainter): Int64;
    procedure Release;
    property Surface: TSurface read FSurface;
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
  FValid := False;
  ClearDirtyAreas(FDirty);
  FShown := Default(TListSignature);
end;

function TViewportBacking.EnsureSize(Width, Height: LongInt): Boolean;
begin
  if (FSurface.Pixels <> nil) and (FSurface.Width = Width) and (FSurface.Height = Height) then
    Exit(False);
  FreeSurface(FSurface);
  if not CreateSurface(FSurface, Width, Height, ColorWhite) then
    FSurface := Default(TSurface);
  FValid := False;
  Result := True;
end;

procedure TViewportBacking.Invalidate;
begin
  FValid := False;
end;

procedure TViewportBacking.DirtyWhole;
var
  Whole: TRectangle;
begin
  Whole := MakeRectangle(0, 0, FSurface.Width, FSurface.Height);
  ClearDirtyAreas(FDirty);
  AddDirtyArea(FDirty, Whole, Whole);
end;

{ 1: what the layout says changed, at the offset the pixels show. }
procedure TViewportBacking.TakeLayoutDamage(Layout: TDocumentLayout);
var
  Rectangles: TDamageRectangleArray;
  ListChanged: Boolean;
begin
  if Layout.PaintDamage(Rectangles, ListChanged) then
    AddDamageAreas(FDirty, Rectangles, FScrollX, FScrollY, FScale, MakeRectangle(0, 0, FSurface.Width,
      FSurface.Height))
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
  if SignatureDamage(FShown, Painter.Signature, FScrollX, FScrollY, Layout.ViewportWidth, Layout.ViewportHeight,
    Rectangles) then
    AddDamageAreas(FDirty, Rectangles, FScrollX, FScrollY, FScale, MakeRectangle(0, 0, FSurface.Width,
      FSurface.Height))
  else
    DirtyWhole;
  FShown := Painter.Signature;
end;

{ 3: the viewport's scrolling since the pixels were painted. }
procedure TViewportBacking.FollowScroll(Layout: TDocumentLayout; Painter: TDocumentPainter);
var
  NewX, NewY: Single;
  Pixels: Double;
  Whole, Exposed: TRectangle;
  Areas: TScrollDamageAreas;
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
    AddScrollDamageAreas(FDirty, Areas, FScale, Whole);
    FShifted := True;
  end
  else
    DirtyWhole;
  FScrollX := NewX;
  FScrollY := NewY;
end;

procedure TViewportBacking.Sync(Layout: TDocumentLayout; Painter: TDocumentPainter; Scale: Double;
  Refresh: Boolean);
begin
  FShifted := False;
  if (FSurface.Pixels = nil) or (Layout = nil) or (Painter = nil) then
    Exit;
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
    Exit;
  end;
  TakeLayoutDamage(Layout);
  TakeListChanges(Layout, Painter);
  FollowScroll(Layout, Painter);
end;

function TViewportBacking.PaintDirty(Painter: TDocumentPainter): Int64;
var
  Index: Integer;
begin
  Result := 0;
  if (FSurface.Pixels = nil) or DirtyAreasEmpty(FDirty) then
    Exit;
  for Index := 0 to FDirty.Count - 1 do
    Painter.PaintAsBuilt(FSurface, FDirty.Areas[Index]);
  Result := DirtyPixelCount(FDirty);
  ClearDirtyAreas(FDirty);
end;

end.
