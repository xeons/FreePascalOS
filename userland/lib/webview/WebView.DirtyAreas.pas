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
  The parts of a backing surface still to paint: a few rectangles
  (device pixels), so that a fixed header at the top and the strip
  scrolled in at the bottom stay two small areas rather than becoming
  the whole view. Two are joined when the rectangle around both covers
  little more than they do (so the four edges of a resized border stay
  four strips, not all they enclose); past MaximumAreas the two that
  waste least are joined. Areas may overlap: painting is the same done
  twice, and the painter paints them all in one pass.

  Also how the web view (and webbrowse, which paints as it does) turns
  the layout's damage, in document CSS pixels, into such areas.
}
unit WebView.DirtyAreas;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles, Web.Layout.Damage, Web.Paint.ScrollDamage;

type
  TDirtyAreas = record
    Areas: array of TRectangle;
    Count: Integer;
  end;

procedure ClearDirtyAreas(var Dirty: TDirtyAreas);
{ Adds Area clipped to Bounds. }
procedure AddDirtyArea(var Dirty: TDirtyAreas; const Area, Bounds: TRectangle);
function DirtyAreasEmpty(const Dirty: TDirtyAreas): Boolean;
{ The areas moved up by Delta rows (down when negative), kept within
  Bounds, as the pixels under them were. }
procedure ShiftDirtyAreas(var Dirty: TDirtyAreas; Delta: LongInt; const Bounds: TRectangle);
{ The device pixels covering a rectangle in document CSS pixels with the
  view scrolled to (ScrollX, ScrollY), a pixel more each way for
  anti-aliased edges. }
function DeviceArea(Left, Top, Right, Bottom, ScrollX, ScrollY, Scale: Double): TRectangle;
procedure AddDamageAreas(var Dirty: TDirtyAreas; const Rectangles: TDamageRectangleArray;
  ScrollX, ScrollY, Scale: Double; const Bounds: TRectangle);
{ Areas in viewport CSS pixels. }
procedure AddScrollDamageAreas(var Dirty: TDirtyAreas; const Areas: TScrollDamageAreas; Scale: Double;
  const Bounds: TRectangle);
{ How many device pixels the areas cover (overlaps counted twice). }
function DirtyPixelCount(const Dirty: TDirtyAreas): Int64;

implementation

uses
  Math;

const
  MaximumAreas = 24;
  { Joined when the rectangle around two covers at most this much more
    than the two do, or little anyway (a few small areas cost more in
    passes than in pixels). }
  JoinSlack = 1.25;
  SmallWaste = 64 * 64;

procedure ClearDirtyAreas(var Dirty: TDirtyAreas);
begin
  Dirty.Count := 0;
end;

function DirtyAreasEmpty(const Dirty: TDirtyAreas): Boolean;
begin
  Result := Dirty.Count = 0;
end;

function AreaOf(const Rectangle: TRectangle): Int64;
begin
  Result := Int64(RectangleWidth(Rectangle)) * RectangleHeight(Rectangle);
end;

{ How many pixels the rectangle around both covers that neither does
  (counting their overlap as covered once is not needed: an upper bound
  on what joining adds). }
function JoinWaste(const First, Second: TRectangle): Int64;
begin
  Result := AreaOf(BoundingRectangle(First, Second)) - AreaOf(First) - AreaOf(Second);
end;

function WorthJoining(const First, Second: TRectangle): Boolean;
var
  Around: Int64;
begin
  Around := AreaOf(BoundingRectangle(First, Second));
  Result := (Around <= (AreaOf(First) + AreaOf(Second)) * JoinSlack) or
    (Around - AreaOf(First) - AreaOf(Second) <= SmallWaste);
end;

function Contains(const Outer, Inner: TRectangle): Boolean;
begin
  Result := (Outer.Left <= Inner.Left) and (Outer.Top <= Inner.Top) and (Outer.Right >= Inner.Right) and
    (Outer.Bottom >= Inner.Bottom);
end;

procedure AddDirtyArea(var Dirty: TDirtyAreas; const Area, Bounds: TRectangle);
var
  Clipped: TRectangle;
  Index, Best: Integer;
  Joined: Boolean;
  Waste, BestWaste: Int64;
begin
  if not IntersectRectangles(Area, Bounds, Clipped) then
    Exit;
  for Index := 0 to Dirty.Count - 1 do
    if Contains(Dirty.Areas[Index], Clipped) then
      Exit;
  { Joined with one worth joining, and that one with any it now is. }
  repeat
    Joined := False;
    Index := 0;
    while Index < Dirty.Count do
    begin
      if WorthJoining(Dirty.Areas[Index], Clipped) then
      begin
        Clipped := BoundingRectangle(Clipped, Dirty.Areas[Index]);
        Dirty.Areas[Index] := Dirty.Areas[Dirty.Count - 1];
        Dec(Dirty.Count);
        Joined := True;
      end
      else
        Inc(Index);
    end;
  until not Joined;
  { Too many: joined with the one that wastes least. }
  while Dirty.Count >= MaximumAreas do
  begin
    Best := 0;
    BestWaste := High(Int64);
    for Index := 0 to Dirty.Count - 1 do
    begin
      Waste := JoinWaste(Dirty.Areas[Index], Clipped);
      if Waste < BestWaste then
      begin
        BestWaste := Waste;
        Best := Index;
      end;
    end;
    Clipped := BoundingRectangle(Clipped, Dirty.Areas[Best]);
    Dirty.Areas[Best] := Dirty.Areas[Dirty.Count - 1];
    Dec(Dirty.Count);
  end;
  if Dirty.Count >= Length(Dirty.Areas) then
    SetLength(Dirty.Areas, MaximumAreas);
  Dirty.Areas[Dirty.Count] := Clipped;
  Inc(Dirty.Count);
end;

procedure ShiftDirtyAreas(var Dirty: TDirtyAreas; Delta: LongInt; const Bounds: TRectangle);
var
  Old: TDirtyAreas;
  Index: Integer;
begin
  Old := Dirty;
  Old.Areas := Copy(Dirty.Areas, 0, Dirty.Count);
  ClearDirtyAreas(Dirty);
  for Index := 0 to Old.Count - 1 do
    AddDirtyArea(Dirty, OffsetRectangle(Old.Areas[Index], 0, -Delta), Bounds);
end;

function DeviceArea(Left, Top, Right, Bottom, ScrollX, ScrollY, Scale: Double): TRectangle;
begin
  Result.Left := Floor((Left - ScrollX) * Scale) - 1;
  Result.Top := Floor((Top - ScrollY) * Scale) - 1;
  Result.Right := Ceil((Right - ScrollX) * Scale) + 1;
  Result.Bottom := Ceil((Bottom - ScrollY) * Scale) + 1;
end;

procedure AddDamageAreas(var Dirty: TDirtyAreas; const Rectangles: TDamageRectangleArray;
  ScrollX, ScrollY, Scale: Double; const Bounds: TRectangle);
var
  Index: Integer;
begin
  for Index := 0 to High(Rectangles) do
    AddDirtyArea(Dirty, DeviceArea(Rectangles[Index].Left, Rectangles[Index].Top, Rectangles[Index].Right,
      Rectangles[Index].Bottom, ScrollX, ScrollY, Scale), Bounds);
end;

procedure AddScrollDamageAreas(var Dirty: TDirtyAreas; const Areas: TScrollDamageAreas; Scale: Double;
  const Bounds: TRectangle);
var
  Index: Integer;
begin
  for Index := 0 to High(Areas) do
    AddDirtyArea(Dirty, DeviceArea(Areas[Index].Left, Areas[Index].Top, Areas[Index].Right, Areas[Index].Bottom,
      0, 0, Scale), Bounds);
end;

function DirtyPixelCount(const Dirty: TDirtyAreas): Int64;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Dirty.Count - 1 do
    Inc(Result, Int64(RectangleWidth(Dirty.Areas[Index])) * RectangleHeight(Dirty.Areas[Index]));
end;

end.
