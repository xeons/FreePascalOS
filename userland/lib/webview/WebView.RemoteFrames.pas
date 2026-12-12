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
  The browser's side of a content process's frames, apart from the
  control (so a host test can play the renderer): the surface the
  renderer paints into (a shared section, replaced with every new size),
  the view's own copy of the last frame, and the async scrolling that
  moves that copy while the renderer is busy (showing the display port
  the renderer painted around the viewport where the picture moved, and
  the sticky boxes' layers over it where their offsets for the scroll
  shown put them, and the fixed boxes' layer over it in place). Nothing
  the renderer says
  is trusted: a frame of a surface that was replaced, a frame larger
  than its surface, damage outside it, a viewport or document of any
  size are refused or clipped, so a hostile or confused renderer can
  make the view show nonsense but never read or write outside a
  surface.
}
unit WebView.RemoteFrames;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Surfaces,
  Drawing.Rectangles,
  Drawing.Canvas,
  WebIpc.ViewMessages;

type
  TRemoteFrames = class
  private
    FSource: TSurface;
    FSourceOwner: TObject;
    FSourceId: LongWord;
    FFrame: TSurface;
    FHasFrame: Boolean;
    FInfo: TIpcFrameInfo;
    { While the renderer is busy: where the wheel has taken the
      viewport (device pixels, absolute), shown by moving the last
      frame by its distance from that frame's own scroll position. }
    FScrolling: Boolean;
    FScrollTarget: Double;
    FShiftUntilInput: LongWord;
    { Whether the last frame came with a display port (and fixed layer)
      that fit the surface. }
    FHasPort, FHasFixedLayer: Boolean;
    { Which of the last frame's sticky layers fit the surface. }
    FStickyValid: array of Boolean;
    procedure CheckStickyLayers(constref Info: TIpcFrameInfo);
    procedure PaintStickyLayers(var Canvas: TCanvas; Moved: LongInt);
    function GetScrollShift: Double;
    function ShiftPixels: LongInt;
    function FillColor: TColor;
    procedure CheckPort(constref Info: TIpcFrameInfo);
    procedure TakePortRows(constref Info: TIpcFrameInfo; Resized: Boolean);
    procedure PaintMoved(var Canvas: TCanvas; Moved: LongInt);
  public
    destructor Destroy; override;
    { A new surface from the renderer (Owner, which keeps Surface's
      pixels, is the frames' to free; nil Owner: no surface). }
    procedure TakeSurface(SurfaceId: LongWord; Owner: TObject; constref Surface: TSurface);
    { A frame presented: what changed copied into the view's own picture.
      False when it was not taken (not of the current surface, larger
      than it, no memory); the renderer is told either way. Damage is
      what to show again, in view pixels. }
    function TakeFrame(constref Info: TIpcFrameInfo; out Damage: TRectangle): Boolean;
    { The renderer handled input up to Sequence. }
    procedure InputHandled(Sequence: LongWord);
    { The viewport taken Pixels further (down the page for positive)
      than the last frame shows, by the input InputSequence, while the
      renderer is busy; within the document as the last frame measured
      it. Shown by moving the last frame until a frame of the renderer
      that handled that input comes; a frame that handled only some of
      the steps is moved by what it still lacks. True when the picture
      moved. }
    function Shift(Pixels: Double; InputSequence: LongWord): Boolean;
    { A new renderer: the old one's frame stays shown until it paints. }
    procedure Restart;
    { The last frame on Canvas, Width x Height view pixels, moved by the
      shift (the scroll bars stay); where nothing is known yet, the
      page's background colour (the renderer's canvas colour), as other
      browsers show what their async scrolling has not painted. }
    procedure Paint(var Canvas: TCanvas; Width, Height: LongInt);
    property HasFrame: Boolean read FHasFrame;
    property Info: TIpcFrameInfo read FInfo;
    { How far the shown picture is moved from the last frame (device
      pixels, down the page for positive). }
    property ScrollShift: Double read GetScrollShift;
    property SourceId: LongWord read FSourceId;
  end;

implementation

uses
  Math, Drawing.Regions, Web.Paint.StickyAxis;

const
  { Farther than any document goes (device pixels): a renderer's sizes
    are kept within it before they are used in arithmetic. }
  LargestDistance = 1.0e9;

function Bounded(Value: Double): Double;
begin
  if IsNan(Value) then
    Exit(0);
  Result := EnsureRange(Value, -LargestDistance, LargestDistance);
end;

destructor TRemoteFrames.Destroy;
begin
  FSourceOwner.Free;
  FreeSurface(FFrame);
  inherited Destroy;
end;

procedure TRemoteFrames.TakeSurface(SurfaceId: LongWord; Owner: TObject; constref Surface: TSurface);
begin
  FSourceOwner.Free;
  FSourceOwner := Owner;
  if Owner <> nil then
  begin
    FSource := Surface;
    FSourceId := SurfaceId;
  end
  else
  begin
    FSource := Default(TSurface);
    FSourceId := 0;
  end;
end;

{ The port and fixed layer only within the surface, below the picture,
  and as wide as the viewport. }
procedure TRemoteFrames.CheckPort(constref Info: TIpcFrameInfo);
var
  ViewportHeight: LongInt;
begin
  ViewportHeight := EnsureRange(Info.ViewportHeight, 0, Info.Height);
  FHasPort := (Info.PortTop >= Info.Height) and (Info.PortRows > 0) and (Info.PortMargin >= 0) and
    (Int64(Info.PortMargin) + ViewportHeight <= Info.PortRows) and
    (Int64(Info.PortTop) + Info.PortRows <= FFrame.Height);
  FHasFixedLayer := FHasPort and (Info.FixedTop >= Info.PortTop + Info.PortRows) and
    (Int64(Info.FixedTop) + ViewportHeight <= FFrame.Height);
end;

procedure TRemoteFrames.TakePortRows(constref Info: TIpcFrameInfo; Resized: Boolean);
var
  Canvas: TCanvas;
  Top, Bottom, ViewportHeight: LongInt;
  Index: Integer;
begin
  CheckPort(Info);
  if not FHasPort then
    Exit;
  BeginCanvas(Canvas, FFrame);
  if Resized then
  begin
    Top := 0;
    Bottom := Info.PortRows;
  end
  else
  begin
    Top := EnsureRange(Info.PortDamageTop, 0, Info.PortRows);
    Bottom := EnsureRange(Info.PortDamageBottom, Top, Info.PortRows);
  end;
  if Bottom > Top then
    DrawSurface(Canvas, FSource, MakeRectangle(0, Info.PortTop + Top, FFrame.Width, Bottom - Top), 0,
      Info.PortTop + Top, False, 255);
  ViewportHeight := EnsureRange(Info.ViewportHeight, 0, Info.Height);
  if FHasFixedLayer and (Resized or Info.FixedChanged) then
    DrawSurface(Canvas, FSource, MakeRectangle(0, Info.FixedTop, FFrame.Width, ViewportHeight), 0, Info.FixedTop,
      False, 255);
  CheckStickyLayers(Info);
  if Resized or Info.StickyChanged then
    for Index := 0 to High(Info.StickyLayers) do
      if FStickyValid[Index] then
        with Info.StickyLayers[Index] do
          DrawSurface(Canvas, FSource, MakeRectangle(0, SourceTop, Width, Height), 0, SourceTop, False, 255);
end;

{ A sticky layer is shown only when its pixels are within the surface,
  below the port. }
procedure TRemoteFrames.CheckStickyLayers(constref Info: TIpcFrameInfo);
var
  Index: Integer;
begin
  FStickyValid := nil;
  SetLength(FStickyValid, Length(Info.StickyLayers));
  for Index := 0 to High(Info.StickyLayers) do
    with Info.StickyLayers[Index] do
      FStickyValid[Index] := FHasPort and (Width > 0) and (Height > 0) and (Width <= FFrame.Width) and
        (Int64(SourceTop) >= Int64(Info.PortTop) + Info.PortRows) and
        (Int64(SourceTop) + Height <= FFrame.Height);
end;

function TRemoteFrames.TakeFrame(constref Info: TIpcFrameInfo; out Damage: TRectangle): Boolean;
var
  Canvas: TCanvas;
  Resized: Boolean;
begin
  Damage := MakeRectangle(0, 0, 0, 0);
  if (FSourceOwner = nil) or (FSource.Pixels = nil) or (Info.SurfaceId <> FSourceId) or (Info.Width <= 0) or
     (Info.Height <= 0) or (Info.Width > FSource.Width) or (Info.Height > FSource.Height) then
    Exit(False);
  { The frame copy holds the whole surface (picture, port, fixed layer). }
  Resized := (FFrame.Pixels = nil) or (FFrame.Width <> Info.Width) or (FFrame.Height <> FSource.Height);
  if Resized then
  begin
    FreeSurface(FFrame);
    if not CreateSurface(FFrame, Info.Width, FSource.Height, ColorWhite) then
    begin
      FFrame := Default(TSurface);
      FHasFrame := False;
      Exit(False);
    end;
    Damage := MakeRectangle(0, 0, Info.Width, Info.Height);
  end
  else
    Damage := MakeRectangle(Max(0, Info.DamageLeft), Max(0, Info.DamageTop),
      Min(Info.Width, Info.DamageRight) - Max(0, Info.DamageLeft),
      Min(Info.Height, Info.DamageBottom) - Max(0, Info.DamageTop));
  if (RectangleWidth(Damage) > 0) and (RectangleHeight(Damage) > 0) then
  begin
    BeginCanvas(Canvas, FFrame);
    DrawSurface(Canvas, FSource, Damage, Damage.Left, Damage.Top, False, 255);
  end
  else
    Damage := MakeRectangle(0, 0, 0, 0);
  FInfo := Info;
  FInfo.ScrollX := Bounded(Info.ScrollX);
  FInfo.ScrollY := Bounded(Info.ScrollY);
  FInfo.DocumentWidth := Bounded(Info.DocumentWidth);
  FInfo.DocumentHeight := Bounded(Info.DocumentHeight);
  FInfo.ViewportWidth := EnsureRange(Info.ViewportWidth, 0, Info.Width);
  FInfo.ViewportHeight := EnsureRange(Info.ViewportHeight, 0, Info.Height);
  TakePortRows(Info, Resized);
  FHasFrame := True;
  if FScrolling then
  begin
    { The renderer caught up with the scrolling shown meanwhile, or not
      yet: then the new frame is moved by what it still lacks (it may
      have handled some of the steps). Either way all of it is shown
      again. }
    Damage := MakeRectangle(0, 0, Info.Width, Info.Height);
    if (FShiftUntilInput = 0) or (Info.InputHandled >= FShiftUntilInput) then
    begin
      FScrolling := False;
      FShiftUntilInput := 0;
    end;
  end;
  Result := True;
end;

procedure TRemoteFrames.InputHandled(Sequence: LongWord);
begin
  FInfo.InputHandled := Sequence;
end;

function TRemoteFrames.Shift(Pixels: Double; InputSequence: LongWord): Boolean;
var
  Before, Lowest, Highest: Double;
begin
  Result := False;
  if not FHasFrame then
    Exit;
  Before := GetScrollShift;
  if not FScrolling then
    FScrollTarget := FInfo.ScrollY;
  Lowest := Min(0, FInfo.ScrollY);
  Highest := Max(FInfo.ScrollY, FInfo.DocumentHeight - FInfo.ViewportHeight);
  FScrollTarget := EnsureRange(FScrollTarget + Bounded(Pixels), Lowest, Highest);
  FScrolling := True;
  FShiftUntilInput := InputSequence;
  Result := GetScrollShift <> Before;
end;

procedure TRemoteFrames.Restart;
begin
  FInfo := Default(TIpcFrameInfo);
  FScrolling := False;
  FScrollTarget := 0;
  FShiftUntilInput := 0;
end;

function TRemoteFrames.GetScrollShift: Double;
begin
  if FScrolling then
    Result := FScrollTarget - FInfo.ScrollY
  else
    Result := 0;
end;

{ The shift in whole pixels, no more than the viewport and the port
  beyond it (past that the whole viewport is unknown anyway). }
function TRemoteFrames.ShiftPixels: LongInt;
var
  Reach: Double;
begin
  Reach := FInfo.ViewportHeight;
  if FHasPort then
    Reach := Reach + FInfo.PortRows;
  Result := Round(EnsureRange(GetScrollShift, -Reach, Reach));
end;

{ Opaque: a page's translucent canvas is shown over white. }
function TRemoteFrames.FillColor: TColor;
begin
  if not FHasFrame or (AlphaOf(FInfo.BackgroundColor) <> 255) then
    Result := ColorWhite
  else
    Result := FInfo.BackgroundColor;
end;

procedure TRemoteFrames.Paint(var Canvas: TCanvas; Width, Height: LongInt);
var
  Moved, Shown: LongInt;
  Source: TRectangle;
begin
  if not FHasFrame or (FFrame.Pixels = nil) then
  begin
    FillRectangle(Canvas, MakeRectangle(0, 0, Width, Height), ColorWhite);
    Exit;
  end;
  Moved := ShiftPixels;
  if Moved = 0 then
    DrawSurface(Canvas, FFrame, MakeRectangle(0, 0, FFrame.Width, FInfo.Height), 0, 0, False, 255)
  else if FHasPort then
    PaintMoved(Canvas, Moved)
  else
  begin
    { The viewport part moved by the shift; the scroll bars stay. }
    Shown := Min(FInfo.ViewportWidth, FFrame.Width);
    if Moved > 0 then
    begin
      Source := MakeRectangle(0, Moved, Shown, Max(0, FInfo.ViewportHeight - Moved));
      DrawSurface(Canvas, FFrame, Source, 0, 0, False, 255);
      FillRectangle(Canvas, MakeRectangle(0, RectangleHeight(Source), Shown, Moved), FillColor);
    end
    else
    begin
      Source := MakeRectangle(0, 0, Shown, Max(0, FInfo.ViewportHeight + Moved));
      DrawSurface(Canvas, FFrame, Source, 0, -Moved, False, 255);
      FillRectangle(Canvas, MakeRectangle(0, 0, Shown, -Moved), FillColor);
    end;
    if FFrame.Width > Shown then
      DrawSurface(Canvas, FFrame, MakeRectangle(Shown, 0, FFrame.Width - Shown, FInfo.Height), Shown, 0,
        False, 255);
  end;
  if FFrame.Width < Width then
    FillRectangle(Canvas, MakeRectangle(FFrame.Width, 0, Width - FFrame.Width, Height), ColorWhite);
  if FInfo.Height < Height then
    FillRectangle(Canvas, MakeRectangle(0, FInfo.Height, Width, Height - FInfo.Height), ColorWhite);
end;

{ The sticky layers where their offsets for the scroll shown (the
  frame's moved by Moved rows) put them. }
procedure TRemoteFrames.PaintStickyLayers(var Canvas: TCanvas; Moved: LongInt);
var
  Index: Integer;
  Before, After, Row: Double;
  Clipped: TCanvas;
begin
  Clipped := Canvas;
  CopyRegion(Canvas.Clip, Clipped.Clip);
  NarrowCanvasClip(Clipped, MakeRectangle(0, 0, Min(FInfo.ViewportWidth, FFrame.Width), FInfo.ViewportHeight));
  for Index := 0 to Min(High(FInfo.StickyLayers), High(FStickyValid)) do
    if FStickyValid[Index] then
      with FInfo.StickyLayers[Index] do
      begin
        Before := StickyAxisOffset(Bounded(BoxTop), Bounded(BoxHeight), Bounded(LimitTop), Bounded(LimitBottom),
          HasTop, HasBottom, Bounded(InsetTop), Bounded(InsetBottom), FInfo.ScrollY, FInfo.ViewportHeight);
        After := StickyAxisOffset(Bounded(BoxTop), Bounded(BoxHeight), Bounded(LimitTop), Bounded(LimitBottom),
          HasTop, HasBottom, Bounded(InsetTop), Bounded(InsetBottom), FInfo.ScrollY + Moved, FInfo.ViewportHeight);
        Row := Bounded(Top - Moved + Round(Bounded(After - Before)));
        DrawSurface(Clipped, FFrame, MakeRectangle(0, SourceTop, Width, Height), EnsureRange(Left, -Width,
          FFrame.Width), Round(EnsureRange(Row, -Height - 1.0, FInfo.ViewportHeight + 1.0)), True, 255);
      end;
end;

{ The viewport moved by Moved rows from the display port (the page's
  background past it), the fixed layer over it where it was, and the
  rest of the picture (the scroll bars) as it is. }
procedure TRemoteFrames.PaintMoved(var Canvas: TCanvas; Moved: LongInt);
var
  Shown, ViewportHeight, First, Last, Row: LongInt;
begin
  Shown := Min(FInfo.ViewportWidth, FFrame.Width);
  ViewportHeight := FInfo.ViewportHeight;
  { Viewport row R shows port row PortMargin + R + Moved. }
  First := EnsureRange(-(FInfo.PortMargin + Moved), 0, ViewportHeight);
  Last := EnsureRange(FInfo.PortRows - FInfo.PortMargin - Moved, First, ViewportHeight);
  if First > 0 then
    FillRectangle(Canvas, MakeRectangle(0, 0, Shown, First), FillColor);
  if Last > First then
  begin
    Row := FInfo.PortTop + FInfo.PortMargin + First + Moved;
    DrawSurface(Canvas, FFrame, MakeRectangle(0, Row, Shown, Last - First), 0, First, False, 255);
  end;
  if Last < ViewportHeight then
    FillRectangle(Canvas, MakeRectangle(0, Last, Shown, ViewportHeight - Last), FillColor);
  PaintStickyLayers(Canvas, Moved);
  if FHasFixedLayer then
    DrawSurface(Canvas, FFrame, MakeRectangle(0, FInfo.FixedTop, Shown, ViewportHeight), 0, 0, True, 255);
  if FFrame.Width > Shown then
    DrawSurface(Canvas, FFrame, MakeRectangle(Shown, 0, FFrame.Width - Shown, FInfo.Height), Shown, 0, False, 255);
  if FInfo.Height > ViewportHeight then
    DrawSurface(Canvas, FFrame, MakeRectangle(0, ViewportHeight, Shown, FInfo.Height - ViewportHeight), 0,
      ViewportHeight, False, 255);
end;

end.
