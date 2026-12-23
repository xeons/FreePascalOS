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
  window is covered by it, and each only where no opaque window above
  hides it (DivideDamage): nothing is drawn only to be covered. Only when every screen's back buffer is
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
  Abi.SystemCalls,
  Sys.Kernel,
  Windowing.Theme,
  Drawing.Canvas,
  Drawing.Surfaces,
  Server.Theme,
  Server.Screen,
  Server.Frames,
  Server.Presentation,
  Server.FrameStatistics,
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

{ Whether Canvas's clip reaches what lies around the window's client
  area, and with Corners also the squares of the frame's corners (where
  the outline's arcs pass over the client area's corners). A program
  drawing every frame (a game in a window) damages its client area
  alone, and its frame need not be drawn again for that: drawing it
  costs however little of it is clipped in (its title, its buttons). }
function ClipReachesFrame(const Canvas: TCanvas; Window: TServerWindow; Corners: Boolean): Boolean;
var
  Frame: TRectangle;
  Corner: LongInt;
  Reached: TRegion;
begin
  Frame := FrameRectangle(Window);
  SetRegionToRectangle(Reached, Frame);
  SubtractRectangleFromRegion(Reached, ClientRectangle(Window));
  if Corners then
  begin
    { Past the radius by the outline's width, at least a border's. }
    Corner := WindowCornerRadius(Window) + WindowMetric(Window, Theme.BorderWidth) + 2;
    AddRectangleToRegion(Reached, MakeRectangle(Frame.Left, Frame.Top, Corner, Corner));
    AddRectangleToRegion(Reached, MakeRectangle(Frame.Right - Corner, Frame.Top, Corner, Corner));
    AddRectangleToRegion(Reached, MakeRectangle(Frame.Left, Frame.Bottom - Corner, Corner, Corner));
    AddRectangleToRegion(Reached, MakeRectangle(Frame.Right - Corner, Frame.Bottom - Corner, Corner, Corner));
  end;
  OffsetRegion(Reached, Canvas.OriginX, Canvas.OriginY);
  IntersectRegions(Reached, Canvas.Clip);
  Result := not RegionIsEmpty(Reached);
end;

{ A window's shadow, frame and surface on Canvas. }
procedure DrawWindowParts(const Canvas: TCanvas; Window: TServerWindow);
var
  Corners: TKeptCorners;
begin
  DrawWindowShadow(Canvas, Window);
  KeepWindowCorners(Canvas, Window, Corners);
  if IsFramed(Window) and ClipReachesFrame(Canvas, Window, False) then
    DrawFrame(Canvas, Window, Window = ActiveWindow);
  if Window.Surface.Pixels <> nil then
    DrawSurface(Canvas, Window.Surface, MakeRectangle(0, 0, Window.Surface.Width, Window.Surface.Height),
      Window.ClientLeft, Window.ClientTop, HasSurfaceAlpha(Window), 255);
  if IsFramed(Window) and ClipReachesFrame(Canvas, Window, True) then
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

{ Adds to Covered what Window hides of everything below it as it is
  drawn now (desktop pixels): its frame less the corners cut round, if it
  is shown, opaque (no opacity of its own, no shape, a surface without
  alpha) and drawn here (on this virtual desktop, not hidden by the
  screen lock). }
procedure AddOpaqueCover(Window: TServerWindow; var Covered: TRegion);
var
  Opaque: TRegion;
begin
  if not Window.Visible or not WindowUsable(Window) or (Window.Surface.Pixels = nil) or HasSurfaceAlpha(Window) then
    Exit;
  OpaqueRegionOf(Window, FrameRectangle(Window), Opaque);
  AddRegionToRegion(Covered, Opaque);
end;

{ What of ScreenDamage each window has to draw (Clips, by its place in
  the stacking order) and what the desktop's background has to fill
  (Background): what no opaque window above covers. Nothing is drawn
  that a window above hides anyway, so a full screen game's frame costs
  the copy of its own surface rather than the background, the desktop
  and every window under it too. While a peek draws the windows its own
  way (outlines, one window whole) every window and the background get
  the whole damage, as before. }
procedure DivideDamage(const ScreenDamage: TRegion; var Clips: array of TRegion; out Background: TRegion);
var
  Index: LongInt;
  Covered: TRegion;
begin
  ClearRegion(Covered);
  for Index := WindowCount - 1 downto 0 do
  begin
    CopyRegion(ScreenDamage, Clips[Index]);
    if PeekActive then
      Continue;
    if not RegionIsEmpty(Covered) then
      SubtractRegionFromRegion(Clips[Index], Covered);
    AddOpaqueCover(Windows[Index], Covered);
  end;
  CopyRegion(ScreenDamage, Background);
  if not RegionIsEmpty(Covered) then
    SubtractRegionFromRegion(Background, Covered);
end;

procedure ComposeScreen(Screen: PScreen);
var
  Canvas: TCanvas;
  Index: LongInt;
  Window: TServerWindow;
  ScreenDamage: TRegion;
  Clips: array of TRegion;
  Background: TRegion;
begin
  CopyRegion(Damage, ScreenDamage);
  IntersectRegionWithRectangle(ScreenDamage, Screen^.Bounds);
  if RegionIsEmpty(ScreenDamage) then
    Exit;
  Clips := nil;
  SetLength(Clips, WindowCount);
  DivideDamage(ScreenDamage, Clips, Background);
  BeginCanvas(Canvas, Screen^.BackBuffer);
  SetCanvasOrigin(Canvas, -Screen^.Bounds.Left, -Screen^.Bounds.Top);
  if not RegionIsEmpty(Background) then
  begin
    SetCanvasClip(Canvas, Background);
    if ScreenLocked then
      FillRectangle(Canvas, Screen^.Bounds, Theme.LockedBackground)
    else
      FillRectangle(Canvas, Screen^.Bounds, Theme.Desktop);
  end;
  for Index := 0 to WindowCount - 1 do
  begin
    if RegionIsEmpty(Clips[Index]) then
      Continue;
    SetCanvasClip(Canvas, Clips[Index]);
    Window := Windows[Index];
    { A peek draws the windows its way (Server.Peek). }
    if DrawPeekedWindow(Canvas, Window) then
      Continue;
    if not Window.Visible or not WindowUsable(Window) then
      Continue;
    ComposeWindow(Canvas, Window);
  end;
  SetCanvasClip(Canvas, ScreenDamage);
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
  Started: Int64;
begin
  if not RegionIsEmpty(Damage) then
  begin
    Started := KernelGetTime(TimeUptimeNanoseconds);
    for Index := 0 to ScreenCount - 1 do
      ComposeScreen(@Screens[Index]);
    NoteCompose(KernelGetTime(TimeUptimeNanoseconds) - Started);
    MarkForPresenting(Damage);
    ClearRegion(Damage);
  end;
  PresentScreens;
end;

end.
