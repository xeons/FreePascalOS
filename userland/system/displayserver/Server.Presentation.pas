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
  Presenting: putting what changed in a back buffer on the screen.

  The framebuffer is written in one place only, PresentScreens, once a
  frame is complete: everything composed since the last frame (the
  damage, the pixels a window move copied, the pointer's old and new
  places) is collected per screen (MarkForPresenting, Unpresented) and
  copied from the back buffer in one pass. So the screen never shows a
  stage of composing (the desktop filled and the windows not yet drawn
  over it, a moved window at both places), and no pixel is written
  twice in a frame. The pass goes down the screen a line at a time,
  every rectangle's span on that line, as the display scans it out,
  which keeps a tear (the device showing a frame while it is written:
  the firmware's framebuffer has no page flipping) to one line at most;
  it never reads the framebuffer (video memory, mapped write-combined,
  is slow to read). Red and blue are swapped on the way for a display
  that keeps red in the low byte.

  The back buffer never holds the pointer: where the server draws it (a
  display without a cursor of its own, Server.PointerPresenting) its
  image is blended over the back buffer's pixels as they are copied,
  in the same pass, so it is never taken off and put back. A display
  that needs flushing (virtio-gpu) is then told the rectangles copied
  (their bounding rectangle when there are many), so the device copies
  only those to the host.

  A turned screen (Server.Screen's Rotation) is copied a panel line at
  a time too: each rectangle's place on the panel (PanelRectangle) from
  the top down, each pixel read from the back buffer where the turned
  picture has it, the pointer blended over it there; the panel's
  rectangles are flushed.

  Every pass is timed for the display server's statistics
  (Server.FrameStatistics); when checking (displayserver
  --check-presents, Server.PresentChecks) also counted on their own.
}
unit Server.Presentation;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drawing.Rectangles,
  Drawing.Regions,
  Drawing.Surfaces,
  Server.Rotation,
  Server.Screen;

{ Region (desktop pixels) is right in the back buffers and goes to the
  screens it is on with the next PresentScreens. }
procedure MarkForPresenting(const Region: TRegion);
procedure MarkRectangleForPresenting(const Rectangle: TRectangle);
{ Puts what is marked on every screen, one pass each, and flushes it. }
procedure PresentScreens;
{ Draws the pointer on Screen with Image at Place (desktop pixels), or
  takes it off when Place is empty; the old and new places are marked
  for presenting. }
procedure SetSoftwareCursor(Screen: PScreen; const Image: TSurface; const Place: TRectangle);
procedure RemoveSoftwareCursor(Screen: PScreen);

implementation

uses
  Abi.SystemCalls,
  Sys.Kernel,
  Sys.Display,
  Drawing.Colors,
  Server.PresentChecks,
  Server.FrameStatistics;

const
  { More rectangles than this are flushed as the one around them. }
  MaximumFlushedRectangles = 8;

function SwapRedAndBlue(Pixel: LongWord): LongWord; inline;
begin
  Result := (Pixel and $FF00FF00) or ((Pixel and $FF) shl 16) or ((Pixel shr 16) and $FF);
end;

function FramebufferLine(Screen: PScreen; Y: LongInt): PLongWord;
begin
  Result := PLongWord(PByte(Screen^.Device.Pixels) + PtrUInt(Y) * Screen^.Device.Pitch);
end;

{ Back buffer pixels Left to Right - 1 of a line to the framebuffer's. }
procedure CopySpan(Screen: PScreen; Source, Target: PLongWord; Left, Right: LongInt);
var
  X: LongInt;
begin
  if Right <= Left then
    Exit;
  if Screen^.Device.Format = DisplayFormatBlueGreenRed then
    Move(Source[Left], Target[Left], (Right - Left) * SizeOf(LongWord))
  else
    for X := Left to Right - 1 do
      Target[X] := SwapRedAndBlue(Source[X]);
end;

{ The same with the pointer's image line Image (whose first pixel is at
  ImageLeft) blended over them. }
procedure BlendSpan(Screen: PScreen; Source, Target, Image: PLongWord; ImageLeft, Left, Right: LongInt);
var
  X: LongInt;
  Pixel: LongWord;
begin
  for X := Left to Right - 1 do
  begin
    Pixel := BlendColors(Source[X], Image[X - ImageLeft]);
    if Screen^.Device.Format = DisplayFormatBlueGreenRed then
      Target[X] := Pixel
    else
      Target[X] := SwapRedAndBlue(Pixel);
  end;
end;

{ Line Y's pixels Left to Right - 1 (the screen's pixels), with the
  pointer (Cursor: its place on the screen, empty if it is not drawn
  there) over them. }
procedure PresentSpan(Screen: PScreen; const Cursor: TRectangle; Y, Left, Right: LongInt);
var
  Source: PLongWord;
  Target: PLongWord;
  CursorLeft: LongInt;
  CursorRight: LongInt;
begin
  Source := SurfaceLine(Screen^.BackBuffer, Y);
  Target := FramebufferLine(Screen, Y);
  if (Y < Cursor.Top) or (Y >= Cursor.Bottom) or (Cursor.Right <= Left) or (Cursor.Left >= Right) then
  begin
    CopySpan(Screen, Source, Target, Left, Right);
    Exit;
  end;
  if Cursor.Left > Left then
    CursorLeft := Cursor.Left
  else
    CursorLeft := Left;
  if Cursor.Right < Right then
    CursorRight := Cursor.Right
  else
    CursorRight := Right;
  CopySpan(Screen, Source, Target, Left, CursorLeft);
  BlendSpan(Screen, Source, Target, SurfaceLine(Screen^.SoftwareCursorImage, Y - Cursor.Top), Cursor.Left,
    CursorLeft, CursorRight);
  CopySpan(Screen, Source, Target, CursorRight, Right);
end;

{ The pointer's place on Screen in its pixels; empty if it is not drawn
  there. }
function CursorOnScreen(Screen: PScreen): TRectangle;
begin
  if RectangleIsEmpty(Screen^.SoftwareCursorPlace) or (Screen^.SoftwareCursorImage.Pixels = nil) then
    Exit(MakeRectangle(0, 0, 0, 0));
  Result := OffsetRectangle(Screen^.SoftwareCursorPlace, -Screen^.Bounds.Left, -Screen^.Bounds.Top);
end;

{ Region's rectangles ordered by their tops. }
procedure SortByTop(var Region: TRegion);
var
  Index: LongInt;
  Place: LongInt;
  Rectangle: TRectangle;
begin
  for Index := 1 to Region.Count - 1 do
  begin
    Rectangle := Region.Rectangles[Index];
    Place := Index;
    while (Place > 0) and (Region.Rectangles[Place - 1].Top > Rectangle.Top) do
    begin
      Region.Rectangles[Place] := Region.Rectangles[Place - 1];
      Dec(Place);
    end;
    Region.Rectangles[Place] := Rectangle;
  end;
end;

{ Every line of Region (the screen's pixels, ordered by tops) from the
  top down, each rectangle's span on it from the left. }
procedure CopyLines(Screen: PScreen; const Region: TRegion);
var
  Cursor: TRectangle;
  Bounds: TRectangle;
  Y: LongInt;
  Index: LongInt;
  Rectangle: TRectangle;
begin
  Cursor := CursorOnScreen(Screen);
  Bounds := RegionBounds(Region);
  for Y := Bounds.Top to Bounds.Bottom - 1 do
    for Index := 0 to Region.Count - 1 do
    begin
      Rectangle := Region.Rectangles[Index];
      if Rectangle.Top > Y then
        Break;
      if Rectangle.Bottom > Y then
        PresentSpan(Screen, Cursor, Y, Rectangle.Left, Rectangle.Right);
    end;
end;

{ A turned screen: Region (the screen's pixels) put on the panel, a
  panel line at a time, every rectangle's span on it. Panel: Region's
  rectangles on the panel, ordered by their tops. }
procedure CopyTurnedLines(Screen: PScreen; const Panel: TRegion);
var
  Cursor: TRectangle;
  Bounds: TRectangle;
  Rectangle: TRectangle;
  Target: PLongWord;
  Source: PLongWord;
  { How far the back buffer's pixel moves for the next panel pixel. }
  Step: PtrInt;
  PanelY: LongInt;
  PanelX: LongInt;
  X: LongInt;
  Y: LongInt;
  StepX: LongInt;
  StepY: LongInt;
  Index: LongInt;
  Pixel: LongWord;
  Swap: Boolean;
begin
  Cursor := CursorOnScreen(Screen);
  Bounds := RegionBounds(Panel);
  Swap := Screen^.Device.Format <> DisplayFormatBlueGreenRed;
  StepX := 0;
  StepY := 0;
  case Screen^.Rotation of
    RotationLeftUp: StepY := 1;
    RotationRightUp: StepY := -1;
  else
    StepX := -1;
  end;
  Step := PtrInt(StepY) * Screen^.BackBuffer.Stride + StepX;
  for PanelY := Bounds.Top to Bounds.Bottom - 1 do
  begin
    Target := FramebufferLine(Screen, PanelY);
    for Index := 0 to Panel.Count - 1 do
    begin
      Rectangle := Panel.Rectangles[Index];
      if Rectangle.Top > PanelY then
        Break;
      if Rectangle.Bottom <= PanelY then
        Continue;
      ScreenPointOfPanel(Screen, Rectangle.Left, PanelY, X, Y);
      Source := SurfaceLine(Screen^.BackBuffer, Y) + X;
      for PanelX := Rectangle.Left to Rectangle.Right - 1 do
      begin
        Pixel := Source^;
        if (X >= Cursor.Left) and (X < Cursor.Right) and (Y >= Cursor.Top) and (Y < Cursor.Bottom) then
          Pixel := BlendColors(Pixel, SurfaceLine(Screen^.SoftwareCursorImage, Y - Cursor.Top)[X - Cursor.Left]);
        if Swap then
          Pixel := SwapRedAndBlue(Pixel);
        Target[PanelX] := Pixel;
        Inc(Source, Step);
        Inc(X, StepX);
        Inc(Y, StepY);
      end;
    end;
  end;
end;

{ Region (the screen's pixels) on the panel. }
procedure TurnRegion(Screen: PScreen; const Region: TRegion; out Panel: TRegion);
var
  Index: LongInt;
begin
  ClearRegion(Panel);
  for Index := 0 to Region.Count - 1 do
    AddRectangleToRegion(Panel, PanelRectangle(Screen, Region.Rectangles[Index]));
end;

procedure Flush(Screen: PScreen; const Rectangle: TRectangle);
begin
  FlushDisplay(Screen^.Device, Rectangle.Left, Rectangle.Top, RectangleWidth(Rectangle), RectangleHeight(Rectangle));
end;

procedure FlushRegion(Screen: PScreen; const Region: TRegion);
var
  Index: LongInt;
begin
  if not DisplayNeedsFlush(Screen^.Device) then
    Exit;
  if Region.Count > MaximumFlushedRectangles then
  begin
    Flush(Screen, RegionBounds(Region));
    Exit;
  end;
  for Index := 0 to Region.Count - 1 do
    Flush(Screen, Region.Rectangles[Index]);
end;

procedure PresentScreen(Screen: PScreen);
var
  Region: TRegion;
  Panel: TRegion;
  Started: Int64;
  Elapsed: Int64;
begin
  if RegionIsEmpty(Screen^.Unpresented) then
    Exit;
  CopyRegion(Screen^.Unpresented, Region);
  ClearRegion(Screen^.Unpresented);
  IntersectRegionWithRectangle(Region, Screen^.Bounds);
  if RegionIsEmpty(Region) then
    Exit;
  OffsetRegion(Region, -Screen^.Bounds.Left, -Screen^.Bounds.Top);
  { The back buffer must be the panel (turned, when the screen is): a
    device that came back at another size (Server.ScreenPresence could
    not set its mode again) would have the copy run past its
    framebuffer's lines or the back buffer's. Nothing is shown then. }
  if (Screen^.BackBuffer.Width <> ScreenWidth(Screen)) or (Screen^.BackBuffer.Height <> ScreenHeight(Screen)) then
    Exit;
  IntersectRegionWithRectangle(Region, MakeRectangle(0, 0, Screen^.BackBuffer.Width, Screen^.BackBuffer.Height));
  if Screen^.Rotation <> RotationNormal then
  begin
    TurnRegion(Screen, Region, Panel);
    SortByTop(Panel);
    Started := KernelGetTime(TimeUptimeNanoseconds);
    CopyTurnedLines(Screen, Panel);
    Elapsed := KernelGetTime(TimeUptimeNanoseconds) - Started;
    NotePresent(RegionArea(Panel), Elapsed);
    if CheckingPresents then
      NotePresentPass(Screen^.Number, RegionArea(Panel), Elapsed);
    FlushRegion(Screen, Panel);
    Exit;
  end;
  SortByTop(Region);
  Started := KernelGetTime(TimeUptimeNanoseconds);
  CopyLines(Screen, Region);
  Elapsed := KernelGetTime(TimeUptimeNanoseconds) - Started;
  NotePresent(RegionArea(Region), Elapsed);
  if CheckingPresents then
    NotePresentPass(Screen^.Number, RegionArea(Region), Elapsed);
  FlushRegion(Screen, Region);
end;

procedure MarkForPresenting(const Region: TRegion);
var
  Index: LongInt;
  OnScreen: TRegion;
begin
  for Index := 0 to ScreenCount - 1 do
  begin
    CopyRegion(Region, OnScreen);
    IntersectRegionWithRectangle(OnScreen, Screens[Index].Bounds);
    AddRegionToRegion(Screens[Index].Unpresented, OnScreen);
  end;
end;

procedure MarkRectangleForPresenting(const Rectangle: TRectangle);
var
  Region: TRegion;
begin
  SetRegionToRectangle(Region, Rectangle);
  MarkForPresenting(Region);
end;

procedure PresentScreens;
var
  Index: LongInt;
begin
  for Index := 0 to ScreenCount - 1 do
    PresentScreen(@Screens[Index]);
end;

function SameSurface(const First, Second: TSurface): Boolean;
begin
  Result := (First.Pixels = Second.Pixels) and (First.Width = Second.Width) and (First.Height = Second.Height);
end;

function SameRectangle(const First, Second: TRectangle): Boolean;
begin
  Result := (First.Left = Second.Left) and (First.Top = Second.Top) and (First.Right = Second.Right) and
    (First.Bottom = Second.Bottom);
end;

procedure SetSoftwareCursor(Screen: PScreen; const Image: TSurface; const Place: TRectangle);
var
  Visible: TRectangle;
begin
  if SameRectangle(Place, Screen^.SoftwareCursorPlace) and
     (RectangleIsEmpty(Place) or SameSurface(Image, Screen^.SoftwareCursorImage)) then
    Exit;
  if IntersectRectangles(Screen^.SoftwareCursorPlace, Screen^.Bounds, Visible) then
    AddRectangleToRegion(Screen^.Unpresented, Visible);
  if IntersectRectangles(Place, Screen^.Bounds, Visible) then
    AddRectangleToRegion(Screen^.Unpresented, Visible);
  Screen^.SoftwareCursorImage := Image;
  Screen^.SoftwareCursorPlace := Place;
end;

procedure RemoveSoftwareCursor(Screen: PScreen);
var
  Nothing: TSurface;
begin
  FillChar(Nothing, SizeOf(Nothing), 0);
  SetSoftwareCursor(Screen, Nothing, MakeRectangle(0, 0, 0, 0));
end;

end.
