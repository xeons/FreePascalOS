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
  A window's shape on the screen, when the theme has rounded corners
  and shadows (Contour): a framed window's corners are cut round at the
  theme's window radius, a pop-up's (WindowPopupShape) at its menu
  radius, each with a soft shadow below it; a maximized window, and
  every window of a theme without them, is a plain rectangle. What is
  cut away shows what is behind (Server.WindowCorners), and the pointer
  goes through it to what is behind as well.

  A window's visual rectangle is its frame and its shadow: what must be
  drawn again when it appears, goes or moves. A sizable window can also
  be grabbed a little outside its frame (the theme's ResizeMargin), so
  a one-line frame is still easy to take hold of.
}
unit Server.WindowShapes;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Regions,
  Server.Windows;

{ The corner radius in pixels (0: square corners). }
function WindowCornerRadius(Window: TServerWindow): LongInt;
{ The shadow's blur and how far it falls down, pixels (Size 0: none). }
procedure WindowShadowExtent(Window: TServerWindow; out Size, Offset: LongInt);
{ The frame (as given) with its shadow around it. }
function VisualRectangleOf(Window: TServerWindow; const Frame: TRectangle): TRectangle;
function VisualRectangle(Window: TServerWindow): TRectangle;
{ Where the pointer takes hold of the window: its frame and, if it can
  be sized, the band around it. }
function GrabRectangle(Window: TServerWindow): TRectangle;
{ True if (X, Y) is on the window's own rounded shape (its frame less
  the cut corners). }
function InWindowShape(Window: TServerWindow; X, Y: LongInt): Boolean;
{ True if the pointer at (X, Y) is on the window: on its shape, or in
  the band where its edges are grabbed. }
function WindowTakesPointer(Window: TServerWindow; X, Y: LongInt): Boolean;
{ The part of the frame (as given) the window covers fully: all of it
  less a square of the radius at each corner. }
procedure OpaqueRegionOf(Window: TServerWindow; const Frame: TRectangle; out Region: TRegion);

implementation

uses
  Drawing.Colors,
  Windowing.Protocol,
  Windowing.Theme;

function IsPopupShaped(Window: TServerWindow): Boolean;
begin
  Result := not IsFramed(Window) and ((Window.Flags and WindowPopupShape) <> 0);
end;

function WindowCornerRadius(Window: TServerWindow): LongInt;
begin
  Result := 0;
  { A shape of its own is its outline (RequestSetWindowShape). }
  if Window.HasShape then
    Exit;
  if IsFramed(Window) and not Window.Maximized then
    Result := WindowMetric(Window, Theme.WindowRadius)
  else if IsPopupShaped(Window) then
    Result := WindowMetric(Window, Theme.MenuRadius);
  { Never more than half the shorter side. }
  if Result > Window.Surface.Width div 2 then
    Result := Window.Surface.Width div 2;
  if Result > Window.Surface.Height div 2 then
    Result := Window.Surface.Height div 2;
  if Result < 0 then
    Result := 0;
end;

procedure WindowShadowExtent(Window: TServerWindow; out Size, Offset: LongInt);
begin
  Size := 0;
  Offset := 0;
  if (AlphaOf(Theme.ShadowColor) = 0) or Window.HasShape then
    Exit;
  if IsFramed(Window) and not Window.Maximized then
  begin
    Size := WindowMetric(Window, Theme.WindowShadowSize);
    Offset := WindowMetric(Window, Theme.WindowShadowOffset);
  end
  else if IsPopupShaped(Window) then
  begin
    Size := WindowMetric(Window, Theme.PopupShadowSize);
    Offset := WindowMetric(Window, Theme.PopupShadowOffset);
  end;
  if Size <= 0 then
  begin
    Size := 0;
    Offset := 0;
  end;
end;

function VisualRectangleOf(Window: TServerWindow; const Frame: TRectangle): TRectangle;
var
  Size: LongInt;
  Offset: LongInt;
begin
  WindowShadowExtent(Window, Size, Offset);
  Result := Frame;
  if Size = 0 then
    Exit;
  Result.Left := Frame.Left - Size;
  Result.Right := Frame.Right + Size;
  Result.Top := Frame.Top - Size + Offset;
  Result.Bottom := Frame.Bottom + Size + Offset;
  { The shadow never shows above the frame's top more than below it. }
  if Result.Top > Frame.Top then
    Result.Top := Frame.Top;
end;

function VisualRectangle(Window: TServerWindow): TRectangle;
begin
  Result := VisualRectangleOf(Window, FrameRectangle(Window));
end;

function Sizable(Window: TServerWindow): Boolean;
begin
  Result := IsFramed(Window) and ((Window.Flags and WindowResizable) <> 0) and not Window.Maximized;
end;

function GrabRectangle(Window: TServerWindow): TRectangle;
begin
  Result := FrameRectangle(Window);
  if Sizable(Window) and (Theme.ResizeMargin > 0) then
    Result := InflateRectangle(Result, WindowMetric(Window, Theme.ResizeMargin));
end;

{ True if (X, Y) is in a corner's square but outside its quarter circle
  (the pixel's middle further than Radius from the circle's middle). }
function InCutCorner(const Frame: TRectangle; Radius, X, Y: LongInt): Boolean;
var
  CentreX: LongInt;
  CentreY: LongInt;
  DeltaX: LongInt;
  DeltaY: LongInt;
begin
  Result := False;
  if Radius <= 0 then
    Exit;
  if X < Frame.Left + Radius then
    CentreX := Frame.Left + Radius
  else if X >= Frame.Right - Radius then
    CentreX := Frame.Right - Radius
  else
    Exit;
  if Y < Frame.Top + Radius then
    CentreY := Frame.Top + Radius
  else if Y >= Frame.Bottom - Radius then
    CentreY := Frame.Bottom - Radius
  else
    Exit;
  { In doubled units, so the pixel's middle is a whole number. }
  DeltaX := 2 * X + 1 - 2 * CentreX;
  DeltaY := 2 * Y + 1 - 2 * CentreY;
  Result := DeltaX * DeltaX + DeltaY * DeltaY > 4 * Radius * Radius;
end;

function InWindowShape(Window: TServerWindow; X, Y: LongInt): Boolean;
var
  Frame: TRectangle;
begin
  Frame := FrameRectangle(Window);
  Result := RectangleContainsPoint(Frame, X, Y) and not InCutCorner(Frame, WindowCornerRadius(Window), X, Y);
  if Result and Window.HasShape then
    Result := RegionContainsPoint(Window.Shape, X - Window.ClientLeft, Y - Window.ClientTop);
end;

function WindowTakesPointer(Window: TServerWindow; X, Y: LongInt): Boolean;
begin
  if InWindowShape(Window, X, Y) then
    Exit(True);
  Result := Sizable(Window) and RectangleContainsPoint(GrabRectangle(Window), X, Y);
end;

procedure OpaqueRegionOf(Window: TServerWindow; const Frame: TRectangle; out Region: TRegion);
var
  Radius: LongInt;
begin
  { Seen through (RequestSetWindowOpacity) or shaped: nothing of it can
    be copied as it moves. }
  if Window.HasShape or (Window.Opacity < 255) then
  begin
    ClearRegion(Region);
    Exit;
  end;
  SetRegionToRectangle(Region, Frame);
  Radius := WindowCornerRadius(Window);
  if Radius <= 0 then
    Exit;
  SubtractRectangleFromRegion(Region, MakeRectangle(Frame.Left, Frame.Top, Radius, Radius));
  SubtractRectangleFromRegion(Region, MakeRectangle(Frame.Right - Radius, Frame.Top, Radius, Radius));
  SubtractRectangleFromRegion(Region, MakeRectangle(Frame.Left, Frame.Bottom - Radius, Radius, Radius));
  SubtractRectangleFromRegion(Region, MakeRectangle(Frame.Right - Radius, Frame.Bottom - Radius, Radius, Radius));
end;

end.
