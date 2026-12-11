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
  Drawing the native media controls (Web.Media.Controls) in the
  system's look: a dark translucent rounded bar with a crisp light
  outline, white glyphs, the hovered button a rounded square with an
  accent gradient, the seek and volume tracks filled in the accent
  colour (the element's accent-color) with a round thumb. Everything
  in device pixels from a content box at (Left, Top) and a scale; the
  time text is left to the caller (it draws glyphs its own way) at
  the geometry's time part.
}
unit Web.Paint.MediaControls;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Drawing.Colors,
  Web.Media.Controls;

const
  MediaControlsTextColor: TColor = $FFFFFFFF;

{ Draws the controls of a content box Width x Height CSS px whose top
  left is at device (Left, Top); returns the geometry used. }
function DrawMediaControls(const Canvas: TCanvas; Left, Top, Scale, Width, Height: Double; IsVideo: Boolean;
  const State: TMediaControlsState; Accent: TColor): TMediaControlsGeometry;

implementation

uses
  Math,
  Drawing.Rectangles,
  Drawing.Rasterizer,
  Drawing.SmoothShapes,
  Drawing.SmoothLines,
  Drawing.SmoothRoundedRectangles;

type
  TPainter = record
    Canvas: TCanvas;
    Left, Top, Scale: Double;
    Accent: TColor;
  end;

function BarColor: TColor; inline;
begin
  Result := ArgbColor($D0, $1B, $1F, $27);
end;

function OutlineColor: TColor; inline;
begin
  Result := ArgbColor($50, $FF, $FF, $FF);
end;

function GlyphColor: TColor; inline;
begin
  Result := ColorWhite;
end;

{ Lighter toward white by Amount (0 to 255). }
function Lighten(Color: TColor; Amount: Byte): TColor;
  function Channel(Value: LongWord): LongWord;
  begin
    Result := Value + (255 - Value) * Amount div 255;
  end;
begin
  Result := (Color and $FF000000) or (Channel((Color shr 16) and $FF) shl 16) or
    (Channel((Color shr 8) and $FF) shl 8) or Channel(Color and $FF);
end;

function DeviceRect(const Painter: TPainter; const Part: TMediaControlRectangle): TRectangle;
begin
  Result.Left := Round(Painter.Left + Part.Left * Painter.Scale);
  Result.Top := Round(Painter.Top + Part.Top * Painter.Scale);
  Result.Right := Round(Painter.Left + (Part.Left + Part.Width) * Painter.Scale);
  Result.Bottom := Round(Painter.Top + (Part.Top + Part.Height) * Painter.Scale);
end;

function Point(const Painter: TPainter; const Part: TMediaControlRectangle; X, Y: Double): TPrecisePoint;
begin
  { X and Y in 0..1 of the part. }
  Result := PrecisePoint(Painter.Left + (Part.Left + X * Part.Width) * Painter.Scale,
    Painter.Top + (Part.Top + Y * Part.Height) * Painter.Scale);
end;

{ The hovered button: a rounded square in the accent's gradient. }
procedure DrawButtonFace(const Painter: TPainter; const Part: TMediaControlRectangle; Hovered: Boolean);
var
  Bounds: TRectangle;
begin
  if not Hovered then
    Exit;
  Bounds := DeviceRect(Painter, Part);
  FillSmoothRoundedRectangleGradient(Painter.Canvas, Bounds, 6 * Painter.Scale, Lighten(Painter.Accent, 60),
    Painter.Accent);
  DrawSmoothRoundedRectangleOutline(Painter.Canvas, Bounds, 6 * Painter.Scale, Painter.Scale,
    ArgbColor($70, $FF, $FF, $FF));
end;

procedure DrawPlayGlyph(const Painter: TPainter; const Part: TMediaControlRectangle; Playing: Boolean);
var
  Triangle: array[0..2] of TPrecisePoint;
  Bar: TMediaControlRectangle;
begin
  if Playing then
  begin
    Bar := Part;
    Bar.Left := Part.Left + Part.Width * 0.34;
    Bar.Width := Part.Width * 0.11;
    Bar.Top := Part.Top + Part.Height * 0.3;
    Bar.Height := Part.Height * 0.4;
    FillSmoothRoundedRectangle(Painter.Canvas, DeviceRect(Painter, Bar), Painter.Scale, GlyphColor);
    Bar.Left := Part.Left + Part.Width * 0.55;
    FillSmoothRoundedRectangle(Painter.Canvas, DeviceRect(Painter, Bar), Painter.Scale, GlyphColor);
    Exit;
  end;
  Triangle[0] := Point(Painter, Part, 0.38, 0.29);
  Triangle[1] := Point(Painter, Part, 0.72, 0.5);
  Triangle[2] := Point(Painter, Part, 0.38, 0.71);
  FillSmoothPolygon(Painter.Canvas, Triangle, GlyphColor);
end;

procedure DrawMuteGlyph(const Painter: TPainter; const Part: TMediaControlRectangle; Muted: Boolean;
  Volume: Double);
var
  Speaker: array[0..5] of TPrecisePoint;
  Width: Double;
  From, Till: TPrecisePoint;
begin
  Speaker[0] := Point(Painter, Part, 0.25, 0.41);
  Speaker[1] := Point(Painter, Part, 0.36, 0.41);
  Speaker[2] := Point(Painter, Part, 0.5, 0.28);
  Speaker[3] := Point(Painter, Part, 0.5, 0.72);
  Speaker[4] := Point(Painter, Part, 0.36, 0.59);
  Speaker[5] := Point(Painter, Part, 0.25, 0.59);
  FillSmoothPolygon(Painter.Canvas, Speaker, GlyphColor);
  Width := 1.6 * Painter.Scale;
  if Muted or (Volume <= 0) then
  begin
    From := Point(Painter, Part, 0.58, 0.4);
    Till := Point(Painter, Part, 0.76, 0.6);
    DrawSmoothLine(Painter.Canvas, From.X, From.Y, Till.X, Till.Y, Width, GlyphColor);
    From := Point(Painter, Part, 0.76, 0.4);
    Till := Point(Painter, Part, 0.58, 0.6);
    DrawSmoothLine(Painter.Canvas, From.X, From.Y, Till.X, Till.Y, Width, GlyphColor);
    Exit;
  end;
  { One wave, two from half volume. }
  Speaker[0] := Point(Painter, Part, 0.58, 0.4);
  Speaker[1] := Point(Painter, Part, 0.62, 0.5);
  Speaker[2] := Point(Painter, Part, 0.58, 0.6);
  DrawSmoothPolyline(Painter.Canvas, Slice(Speaker, 3), Width, GlyphColor);
  if Volume >= 0.5 then
  begin
    Speaker[0] := Point(Painter, Part, 0.66, 0.32);
    Speaker[1] := Point(Painter, Part, 0.73, 0.5);
    Speaker[2] := Point(Painter, Part, 0.66, 0.68);
    DrawSmoothPolyline(Painter.Canvas, Slice(Speaker, 3), Width, GlyphColor);
  end;
end;

{ Four corners: pointing out to enter fullscreen, in to leave it. }
procedure DrawFullscreenGlyph(const Painter: TPainter; const Part: TMediaControlRectangle; Fullscreen: Boolean);
const
  Low_ = 0.3;
  High_ = 0.7;
  Arm = 0.12;
var
  Corner: array[0..2] of TPrecisePoint;
  Width, Inward: Double;
  CornerIndex: Integer;
  X, Y, SignX, SignY: Double;
begin
  Width := 1.6 * Painter.Scale;
  for CornerIndex := 0 to 3 do
  begin
    if CornerIndex in [0, 3] then
      X := Low_
    else
      X := High_;
    if CornerIndex in [0, 1] then
      Y := Low_
    else
      Y := High_;
    { Out: the arms run toward the middle from the corner; in: from a
      point inside toward the outside. }
    if X < 0.5 then
      SignX := 1
    else
      SignX := -1;
    if Y < 0.5 then
      SignY := 1
    else
      SignY := -1;
    Inward := 0;
    if Fullscreen then
      Inward := Arm;
    if Fullscreen then
    begin
      Corner[0] := Point(Painter, Part, X + SignX * Inward, Y);
      Corner[1] := Point(Painter, Part, X + SignX * Inward, Y + SignY * Inward);
      Corner[2] := Point(Painter, Part, X, Y + SignY * Inward);
    end
    else
    begin
      Corner[0] := Point(Painter, Part, X + SignX * Arm, Y);
      Corner[1] := Point(Painter, Part, X, Y);
      Corner[2] := Point(Painter, Part, X, Y + SignY * Arm);
    end;
    DrawSmoothPolyline(Painter.Canvas, Corner, Width, GlyphColor);
  end;
end;

{ A track across Part: unfilled, then Buffered (a lighter tone) and
  Filled (the accent) from its start; a thumb at Filled when Thumb. }
procedure DrawTrack(const Painter: TPainter; const Part: TMediaControlRectangle; Filled, Buffered: Double;
  Thumb, Big: Boolean);
var
  Track, Piece: TMediaControlRectangle;
  ThumbBounds: TRectangle;
  ThumbRadius, CenterX, CenterY: Double;
begin
  Track := Part;
  Track.Left := Part.Left + MediaTrackInset;
  Track.Width := Part.Width - 2 * MediaTrackInset;
  Track.Height := 4;
  Track.Top := Part.Top + (Part.Height - Track.Height) / 2;
  if Track.Width <= 0 then
    Exit;
  FillSmoothRoundedRectangle(Painter.Canvas, DeviceRect(Painter, Track), 2 * Painter.Scale,
    ArgbColor($48, $FF, $FF, $FF));
  Piece := Track;
  if Buffered > 0 then
  begin
    Piece.Width := Track.Width * EnsureRange(Buffered, 0, 1);
    FillSmoothRoundedRectangle(Painter.Canvas, DeviceRect(Painter, Piece), 2 * Painter.Scale,
      ArgbColor($90, $FF, $FF, $FF));
  end;
  Piece.Width := Track.Width * EnsureRange(Filled, 0, 1);
  if Piece.Width > 0.5 then
    FillSmoothRoundedRectangle(Painter.Canvas, DeviceRect(Painter, Piece), 2 * Painter.Scale, Painter.Accent);
  if not Thumb then
    Exit;
  ThumbRadius := 5;
  if Big then
    ThumbRadius := 7;
  CenterX := Painter.Left + (Track.Left + Piece.Width) * Painter.Scale;
  CenterY := Painter.Top + (Track.Top + Track.Height / 2) * Painter.Scale;
  ThumbRadius := ThumbRadius * Painter.Scale;
  ThumbBounds.Left := Round(CenterX - ThumbRadius);
  ThumbBounds.Top := Round(CenterY - ThumbRadius);
  ThumbBounds.Right := Round(CenterX + ThumbRadius);
  ThumbBounds.Bottom := Round(CenterY + ThumbRadius);
  FillSmoothEllipse(Painter.Canvas, ThumbBounds, ColorWhite);
  DrawSmoothEllipseOutline(Painter.Canvas, ThumbBounds, 1.5 * Painter.Scale, Painter.Accent);
end;

procedure DrawCenterPlay(const Painter: TPainter; const Part: TMediaControlRectangle; Hovered: Boolean);
var
  Bounds: TRectangle;
  Fill: TColor;
  Triangle: array[0..2] of TPrecisePoint;
begin
  Bounds := DeviceRect(Painter, Part);
  Fill := BarColor;
  if Hovered then
    Fill := Painter.Accent;
  FillSmoothEllipse(Painter.Canvas, Bounds, Fill);
  DrawSmoothEllipseOutline(Painter.Canvas, Bounds, 1.5 * Painter.Scale, ArgbColor($90, $FF, $FF, $FF));
  Triangle[0] := Point(Painter, Part, 0.4, 0.3);
  Triangle[1] := Point(Painter, Part, 0.72, 0.5);
  Triangle[2] := Point(Painter, Part, 0.4, 0.7);
  FillSmoothPolygon(Painter.Canvas, Triangle, GlyphColor);
end;

function DrawMediaControls(const Canvas: TCanvas; Left, Top, Scale, Width, Height: Double; IsVideo: Boolean;
  const State: TMediaControlsState; Accent: TColor): TMediaControlsGeometry;
var
  Painter: TPainter;
  Geometry: TMediaControlsGeometry;
  Bounds: TRectangle;
  Hover: TMediaControlPart;
  Played, Buffered: Double;
  Known: Boolean;
begin
  Painter.Canvas := Canvas;
  Painter.Left := Left;
  Painter.Top := Top;
  Painter.Scale := Scale;
  Painter.Accent := Accent or $FF000000;
  Geometry := MediaControlsGeometry(Width, Height, IsVideo, State);
  Result := Geometry;
  Hover := PartNone;
  if (State.HoverPart >= Ord(Low(TMediaControlPart))) and (State.HoverPart <= Ord(High(TMediaControlPart))) then
    Hover := TMediaControlPart(State.HoverPart);
  if Geometry.Parts[PartCenterPlay].Shown then
    DrawCenterPlay(Painter, Geometry.Parts[PartCenterPlay], Hover = PartCenterPlay);
  if not Geometry.Parts[PartBar].Shown then
    Exit;
  Bounds := DeviceRect(Painter, Geometry.Parts[PartBar]);
  FillSmoothRoundedRectangle(Canvas, Bounds, 8 * Scale, BarColor);
  DrawSmoothRoundedRectangleOutline(Canvas, Bounds, 8 * Scale, Scale, OutlineColor);
  if Geometry.Parts[PartPlay].Shown then
  begin
    DrawButtonFace(Painter, Geometry.Parts[PartPlay], Hover = PartPlay);
    DrawPlayGlyph(Painter, Geometry.Parts[PartPlay], State.Playing);
  end;
  if Geometry.Parts[PartSeek].Shown then
  begin
    Known := not IsNan(State.Duration) and not IsInfinite(State.Duration) and (State.Duration > 0);
    Played := 0;
    Buffered := 0;
    if Known then
    begin
      Played := State.Position / State.Duration;
      Buffered := State.BufferedEnd / State.Duration;
    end;
    DrawTrack(Painter, Geometry.Parts[PartSeek], Played, Buffered, Known,
      (Hover = PartSeek) or (State.DragPart = Ord(PartSeek)));
  end;
  if Geometry.Parts[PartMute].Shown then
  begin
    DrawButtonFace(Painter, Geometry.Parts[PartMute], Hover = PartMute);
    DrawMuteGlyph(Painter, Geometry.Parts[PartMute], State.Muted, State.Volume);
  end;
  if Geometry.Parts[PartVolume].Shown then
  begin
    Played := State.Volume;
    if State.Muted then
      Played := 0;
    DrawTrack(Painter, Geometry.Parts[PartVolume], Played, 0, True,
      (Hover = PartVolume) or (State.DragPart = Ord(PartVolume)));
  end;
  if Geometry.Parts[PartFullscreen].Shown then
  begin
    DrawButtonFace(Painter, Geometry.Parts[PartFullscreen], Hover = PartFullscreen);
    DrawFullscreenGlyph(Painter, Geometry.Parts[PartFullscreen], State.Fullscreen);
  end;
end;

end.
