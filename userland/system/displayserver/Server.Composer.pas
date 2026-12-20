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
  Composing: putting the desktop, the windows and the pointer together.

  What needs drawing again is collected as a region (AddDamage: a window
  moved, a program drew). Compose draws only that, in the back buffer:
  the desktop, then each visible window from the bottom up (its shadow
  over what is behind it, its frame, its surface, its outline, and its
  rounded corners mixed with what is behind: Server.WindowShadows,
  Server.WindowCorners), all clipped to the damage, so what lies under a
  window is covered by it. Only when every screen's back buffer is
  complete do the damaged parts go to the screens, each in one pass
  (Server.Presentation): the screen never shows a stage of composing.
  A window's surface is read as it is; programs show a surface of a
  pair whole (Windowing.SurfacePairs), so what is read is never half
  drawn. The pointer is not composed: the device draws
  it, or it is blended over the picture as it is presented
  (Server.PointerPresenting), so moving it composes nothing. Each screen is composed in its own back
  buffer, as much of the damage as is on it: the canvas's origin puts
  desktop pixels where they fall in that buffer, so a window across the
  edge between two screens is drawn on both. Pixels put right in a back
  buffer some other way (a moved window's, copied: Server.WindowMoves)
  go to the screen with them (AddPresentOnly), in the same pass. While
  the screen is locked (Server.ScreenLock) only the lock screen's
  windows are drawn, over a plain dark background.
}
unit Server.Composer;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Regions,
  Server.Windows;

var
  { The window with the keyboard (its title bar is drawn active). }
  ActiveWindow: TServerWindow;
  { While a frame is dragged to a new size: the outline of where it
    will be. }
  OutlineVisible: Boolean;
  Outline: TRectangle;

procedure AddDamage(const Rectangle: TRectangle);
procedure DamageWindow(Window: TServerWindow);
function HasDamage: Boolean;
{ What needs drawing again now (a copy of it). }
procedure CopyDamage(out Region: TRegion);
{ Pixels already right in the back buffer that the screen does not show
  yet: Compose puts them on it. }
procedure AddPresentOnly(const Region: TRegion);
{ Draws what is damaged, then puts everything changed (the pointer's
  places too) on the screens. }
procedure Compose;

implementation

uses
  Windowing.Theme,
  Drawing.Canvas,
  Drawing.Surfaces,
  Server.Theme,
  Server.Screen,
  Server.Frames,
  Server.Presentation,
  Server.DragFeedback,
  Server.Peek,
  Server.ScreenLock,
  Server.WindowShapes,
  Server.WindowShadows,
  Server.WindowCorners;

var
  Damage: TRegion;

procedure AddDamage(const Rectangle: TRectangle);
var
  Visible: TRectangle;
begin
  if IntersectRectangles(Rectangle, DesktopBounds, Visible) then
    AddRectangleToRegion(Damage, Visible);
end;

procedure DamageWindow(Window: TServerWindow);
begin
  AddDamage(VisualRectangle(Window));
end;

function HasDamage: Boolean;
begin
  Result := not RegionIsEmpty(Damage);
end;

procedure CopyDamage(out Region: TRegion);
begin
  CopyRegion(Damage, Region);
end;

procedure AddPresentOnly(const Region: TRegion);
begin
  MarkForPresenting(Region);
end;

{ A window's shadow, frame and surface on Canvas. }
procedure DrawWindowParts(const Canvas: TCanvas; Window: TServerWindow);
var
  Corners: TKeptCorners;
begin
  DrawWindowShadow(Canvas, Window);
  KeepWindowCorners(Canvas, Window, Corners);
  if IsFramed(Window) then
    DrawFrame(Canvas, Window, Window = ActiveWindow);
  if Window.Surface.Pixels <> nil then
    DrawSurface(Canvas, Window.Surface, MakeRectangle(0, 0, Window.Surface.Width, Window.Surface.Height),
      Window.ClientLeft, Window.ClientTop, HasSurfaceAlpha(Window), 255);
  if IsFramed(Window) then
    DrawFrameOutline(Canvas, Window, Window = ActiveWindow);
  BlendWindowCorners(Canvas, Corners);
end;

{ One window over what is drawn below it: within its shape if it has
  one, and if it is not opaque drawn apart first, then blended over by
  its opacity. }
procedure ComposeWindow(const Canvas: TCanvas; Window: TServerWindow);
var
  Touched: TRectangle;
  Target: TCanvas;
  Shape: TRegion;
  Apart: TSurface;
  ApartCanvas: TCanvas;
  Visual: TRectangle;
begin
  if not IntersectRectangles(OffsetRectangle(VisualRectangle(Window), Canvas.OriginX, Canvas.OriginY),
    RegionBounds(Canvas.Clip), Touched) then
    Exit;
  if Window.Opacity = 0 then
    Exit;
  Target := Canvas;
  if Window.HasShape then
  begin
    CopyRegion(Window.Shape, Shape);
    OffsetRegion(Shape, Window.ClientLeft + Canvas.OriginX, Window.ClientTop + Canvas.OriginY);
    IntersectRegions(Target.Clip, Shape);
    if RegionIsEmpty(Target.Clip) then
      Exit;
  end;
  if Window.Opacity = 255 then
  begin
    DrawWindowParts(Target, Window);
    Exit;
  end;
  { Touched is in the canvas's surface: back to desktop pixels. }
  Visual := OffsetRectangle(Touched, -Canvas.OriginX, -Canvas.OriginY);
  if not CreateSurface(Apart, RectangleWidth(Visual), RectangleHeight(Visual), 0) then
    Exit;
  BeginCanvas(ApartCanvas, Apart);
  SetCanvasOrigin(ApartCanvas, -Visual.Left, -Visual.Top);
  DrawWindowParts(ApartCanvas, Window);
  DrawSurface(Target, Apart, MakeRectangle(0, 0, Apart.Width, Apart.Height), Visual.Left, Visual.Top, True,
    Window.Opacity);
  FreeSurface(Apart);
end;

procedure ComposeScreen(Screen: PScreen);
var
  Canvas: TCanvas;
  Index: LongInt;
  Window: TServerWindow;
  ScreenDamage: TRegion;
begin
  CopyRegion(Damage, ScreenDamage);
  IntersectRegionWithRectangle(ScreenDamage, Screen^.Bounds);
  if RegionIsEmpty(ScreenDamage) then
    Exit;
  BeginCanvas(Canvas, Screen^.BackBuffer);
  SetCanvasOrigin(Canvas, -Screen^.Bounds.Left, -Screen^.Bounds.Top);
  SetCanvasClip(Canvas, ScreenDamage);
  if ScreenLocked then
    FillRectangle(Canvas, Screen^.Bounds, Theme.LockedBackground)
  else
    FillRectangle(Canvas, Screen^.Bounds, Theme.Desktop);
  for Index := 0 to WindowCount - 1 do
  begin
    Window := Windows[Index];
    { A peek draws the windows its way (Server.Peek). }
    if DrawPeekedWindow(Canvas, Window) then
      Continue;
    if not Window.Visible or not WindowUsable(Window) then
      Continue;
    ComposeWindow(Canvas, Window);
  end;
  if OutlineVisible then
  begin
    DrawRectangleOutline(Canvas, Outline, Theme.DragOutlineDark);
    DrawRectangleOutline(Canvas, InflateRectangle(Outline, -1), Theme.DragOutlineLight);
  end;
  DrawDragFeedback(Canvas);
end;

procedure Compose;
var
  Index: LongInt;
begin
  if not RegionIsEmpty(Damage) then
  begin
    for Index := 0 to ScreenCount - 1 do
      ComposeScreen(@Screens[Index]);
    MarkForPresenting(Damage);
    ClearRegion(Damage);
  end;
  PresentScreens;
end;

end.
