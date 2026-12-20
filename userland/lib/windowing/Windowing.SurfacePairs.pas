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
  A window's pair of surfaces: drawn in one while the server shows the
  other.

  The server composes from a window's surface whenever anything on the
  screen near it changes, which may be while the program draws; with
  one surface it could show a picture half drawn (a background filled
  and nothing on it yet), seen as flicker. So a window has two surfaces
  in one section (SurfaceBufferPair). The server shows one; the program
  draws in the other and shows it (ShowDrawnSurface: RequestDamage
  naming it), whole and at once. The one shown before is drawn in next,
  once the server says it no longer reads it (EventSurfaceReleased,
  waited for by PrepareForDrawing) and after what it lacks - what was
  drawn in the other since (Behind) - is copied over from the one shown.

  Until the server has the section (SurfacePairGiven, when the window
  is made or given a new surface) the program draws in the first, which
  the server shows from then on.
}
unit Windowing.SurfacePairs;

{$mode objfpc}

interface

uses
  Drawing.Rectangles,
  Drawing.Regions,
  Drawing.Surfaces;

type
  TSurfacePair = record
    Section: Int64;
    Mapping: Pointer;
    Buffers: array[0..1] of TSurface;
    { The one drawn in; the other is the one the server shows, once it
      has the section (Given). }
    Drawing: LongInt;
    Given: Boolean;
    { What the one drawn in lacks of the one shown. }
    Behind: TRegion;
    { The number of the last request that showed one of them (0: none
      since the section was given). }
    LastShown: LongWord;
  end;

{ A pair of Width x Height surfaces in a new section; False if there is
  no memory for it. }
function CreateSurfacePair(Width, Height: LongInt; out Pair: TSurfacePair): Boolean;
procedure ReleaseSurfacePair(var Pair: TSurfacePair);
{ The surface drawn in. }
function DrawingSurface(const Pair: TSurfacePair): TSurface;
{ The server has been given the section: it shows the first surface,
  which holds the whole picture. }
procedure SurfacePairGiven(var Pair: TSurfacePair);
{ Before drawing: waits until the server no longer reads the surface to
  be drawn in, and brings it up to date. }
procedure PrepareForDrawing(var Pair: TSurfacePair);
{ Shows the surface drawn in (Changed: what was drawn, in its pixels) as
  window WindowId's; the other is drawn in next. }
procedure ShowDrawnSurface(var Pair: TSurfacePair; WindowId: LongWord; const Changed: TRectangle);

implementation

uses
  Abi.SystemCalls,
  Sys.Objects,
  Windowing.Protocol,
  Windowing.Connection;

const
  { How long the server may take to answer before the program draws
    anyway (a server that is that slow shows nothing new either). }
  ReleaseTimeout = 250;

var
  { Numbers the requests showing a surface, for every window alike: the
    server carries out a program's requests in order. }
  LastShowingNumber: LongWord;

function CreateSurfacePair(Width, Height: LongInt; out Pair: TSurfacePair): Boolean;
var
  BufferBytes: QWord;
begin
  Result := False;
  FillChar(Pair, SizeOf(Pair), 0);
  Pair.Section := -1;
  ClearRegion(Pair.Behind);
  if Width < 1 then
    Width := 1;
  if Height < 1 then
    Height := 1;
  BufferBytes := QWord(Width) * QWord(Height) * 4;
  Pair.Section := CreateSection(2 * BufferBytes);
  if Pair.Section < 0 then
    Exit;
  Pair.Mapping := MapSection(Pair.Section, 0, 2 * BufferBytes);
  if Pair.Mapping = nil then
  begin
    CloseHandle(Pair.Section);
    Pair.Section := -1;
    Exit;
  end;
  Pair.Buffers[0] := SurfaceOnPixels(Pair.Mapping, Width, Height, Width * 4);
  Pair.Buffers[1] := SurfaceOnPixels(PByte(Pair.Mapping) + BufferBytes, Width, Height, Width * 4);
  Result := True;
end;

procedure ReleaseSurfacePair(var Pair: TSurfacePair);
begin
  if Pair.Mapping <> nil then
    UnmapSection(Pair.Mapping);
  Pair.Mapping := nil;
  Pair.Buffers[0].Pixels := nil;
  Pair.Buffers[1].Pixels := nil;
  if Pair.Section >= 0 then
    CloseHandle(Pair.Section);
  Pair.Section := -1;
  Pair.Given := False;
  ClearRegion(Pair.Behind);
end;

function DrawingSurface(const Pair: TSurfacePair): TSurface;
begin
  Result := Pair.Buffers[Pair.Drawing];
end;

procedure SurfacePairGiven(var Pair: TSurfacePair);
begin
  Pair.Given := True;
  Pair.Drawing := 1;
  Pair.LastShown := 0;
  SetRegionToRectangle(Pair.Behind, SurfaceBounds(Pair.Buffers[0]));
end;

{ Copies Region's pixels from Source to Target (surfaces of one size). }
procedure CopyRegionPixels(const Source, Target: TSurface; const Region: TRegion);
var
  Index: LongInt;
  Rectangle: TRectangle;
  Y: LongInt;
begin
  for Index := 0 to Region.Count - 1 do
  begin
    if not IntersectRectangles(Region.Rectangles[Index], SurfaceBounds(Target), Rectangle) then
      Continue;
    for Y := Rectangle.Top to Rectangle.Bottom - 1 do
      Move(SurfaceLine(Source, Y)[Rectangle.Left], SurfaceLine(Target, Y)[Rectangle.Left],
        RectangleWidth(Rectangle) * SizeOf(LongWord));
  end;
end;

procedure PrepareForDrawing(var Pair: TSurfacePair);
begin
  if not Pair.Given then
    Exit;
  if Pair.LastShown <> 0 then
  begin
    { Not answered in time: drawn in anyway, and not waited for again. }
    WaitForSurfaceRelease(Pair.LastShown, ReleaseTimeout);
    Pair.LastShown := 0;
  end;
  if RegionIsEmpty(Pair.Behind) then
    Exit;
  CopyRegionPixels(Pair.Buffers[1 - Pair.Drawing], Pair.Buffers[Pair.Drawing], Pair.Behind);
  ClearRegion(Pair.Behind);
end;

procedure ShowDrawnSurface(var Pair: TSurfacePair; WindowId: LongWord; const Changed: TRectangle);
var
  Message: TWindowMessage;
begin
  Inc(LastShowingNumber);
  if LastShowingNumber = 0 then
    LastShowingNumber := 1;
  Message := NewMessage(RequestDamage, WindowId);
  Message.Left := Changed.Left;
  Message.Top := Changed.Top;
  Message.Width := RectangleWidth(Changed);
  Message.Height := RectangleHeight(Changed);
  Message.Value := Pair.Drawing;
  Message.Code := LastShowingNumber;
  SendRequest(Message, -1);
  Pair.LastShown := LastShowingNumber;
  Pair.Drawing := 1 - Pair.Drawing;
  SetRegionToRectangle(Pair.Behind, Changed);
end;

end.
