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
  Drawing one title button (minimize, maximize, restore or close) in a
  box, in the theme's way:

    plain (Classic)   a face button: the face (lighter when hot), a
                      raised bevel, sunken while pressed, a thin glyph
    tinted (Sunrise)  a small square in the title buttons' own colours:
                      a dark frame, a face shading down from a lighter
                      top, a one-line bevel of its own, and a heavy
                      black glyph; pale on an inactive window

    outlined          a rounded square (Contour): a soft gradient
                      with a quiet outline, the button family's hot
                      gradient and accent-tinted edge under the pointer
                      (the close button red with a white glyph), darker
                      when held; thin anti-aliased glyphs; on an
                      inactive window only the glyph, pale, until the
                      pointer comes

    glass             grouped rounded rectangles (Contour's
                      GlassTitleButtons), the group's ends rounded and
                      its joins straight lines: minimize amber,
                      maximize and restore green, close red and wider;
                      each a glossy upper half with a bright sheen, a
                      deeper lower half lit by a glow along its foot, a
                      crisp dark outline and a faint light edge inside
                      it, and a white glyph with a soft shadow. Under
                      the pointer it brightens and its glow grows as
                      the server fades it in (Glow); held, it is darker,
                      its sheen dimmer and its glyph pushed in; on an
                      inactive window it is muted towards grey until
                      the pointer lights it in colour

  Either way a pressed button's glyph moves down and right as if pushed
  in. Pixel is a logical unit in pixels (at least 1): lines and glyphs
  grow with the scale.
}
unit Server.TitleButtonPainting;

{$mode objfpc}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas;

type
  TTitleGlyph = (GlyphMinimize, GlyphMaximize, GlyphRestore, GlyphClose);

  TTitleButtonLook = record
    Glyph: TTitleGlyph;
    Hot: Boolean;
    Pressed: Boolean;
    { On the active window's title bar. }
    Active: Boolean;
    { A logical unit in pixels, at least 1. }
    Pixel: LongInt;
    { How far the glyph's square is from the box's top and bottom. }
    GlyphMargin: LongInt;
    { The outlined look: the corner radius and an outline's width
      (pixels). }
    Radius: LongInt;
    Line: LongInt;
    { The glass look: how far it has brightened towards its hot look (0
      to 255), and which of its ends are the group's (rounded). }
    Glow: Byte;
    RoundLeft: Boolean;
    RoundRight: Boolean;
  end;

procedure PaintTitleButton(const Canvas: TCanvas; const Box: TRectangle; const Look: TTitleButtonLook);

implementation

uses
  Drawing.Colors,
  Drawing.Bevels,
  Drawing.Shapes,
  Drawing.SmoothLines,
  Drawing.SmoothRoundedRectangles,
  Windowing.Theme;

{ A diagonal line Thickness pixels wide (from left to right). }
procedure DrawThickLine(const Canvas: TCanvas; FromX, FromY, ToX, ToY, Thickness: LongInt; Color: TColor);
var
  Offset: LongInt;
begin
  for Offset := 0 to Thickness - 1 do
    DrawLine(Canvas, FromX + Offset, FromY, ToX + Offset, ToY, Color);
end;

{ The outline of Box, Side pixels wide at the sides and bottom, Top at
  the top. }
procedure DrawWindowOutline(const Canvas: TCanvas; const Box: TRectangle; Side, Top: LongInt; Color: TColor);
var
  Width: LongInt;
  Height: LongInt;
begin
  Width := RectangleWidth(Box);
  Height := RectangleHeight(Box);
  FillRectangle(Canvas, MakeRectangle(Box.Left, Box.Top, Width, Top), Color);
  FillRectangle(Canvas, MakeRectangle(Box.Left, Box.Bottom - Side, Width, Side), Color);
  FillRectangle(Canvas, MakeRectangle(Box.Left, Box.Top, Side, Height), Color);
  FillRectangle(Canvas, MakeRectangle(Box.Right - Side, Box.Top, Side, Height), Color);
end;

{ The glyph in the square Glyph: Line is a line's width (the cross's
  strokes, a window's sides), Heavy what a window's title bar and the
  minimize bar have on top of it; Fill is the face (what the front window of the
  restore glyph hides behind it). }
procedure DrawGlyph(const Canvas: TCanvas; const Glyph: TRectangle; Kind: TTitleGlyph; Line, Heavy: LongInt;
  Color, Fill: TColor);
var
  Size: LongInt;
  Back: TRectangle;
  Front: TRectangle;
  Part: LongInt;
begin
  Size := RectangleWidth(Glyph);
  case Kind of
    GlyphClose:
      begin
        DrawThickLine(Canvas, Glyph.Left, Glyph.Top, Glyph.Right - Line, Glyph.Bottom - 1, Line, Color);
        DrawThickLine(Canvas, Glyph.Right - Line, Glyph.Top, Glyph.Left, Glyph.Bottom - 1, Line, Color);
      end;
    GlyphMaximize:
      DrawWindowOutline(Canvas, Glyph, Line, Heavy + Line, Color);
    GlyphRestore:
      begin
        { Two windows: one behind at the top right, one in front at the
          bottom left. }
        Part := Size - Size div 4;
        Back := MakeRectangle(Glyph.Right - Part, Glyph.Top, Part, Part);
        Front := MakeRectangle(Glyph.Left, Glyph.Bottom - Part, Part, Part);
        DrawWindowOutline(Canvas, Back, Line, Line + Heavy, Color);
        FillRectangle(Canvas, InflateRectangle(Front, -Line), Fill);
        DrawWindowOutline(Canvas, Front, Line, Line + Heavy, Color);
      end;
    GlyphMinimize:
      FillRectangle(Canvas, MakeRectangle(Glyph.Left + Size div 8, Glyph.Bottom - Heavy - Line,
        Size - 2 * (Size div 8), Heavy + Line), Color);
  end;
end;

{ The square the glyph is drawn in: in the middle, pushed in when
  pressed. }
function GlyphSquare(const Box: TRectangle; const Look: TTitleButtonLook): TRectangle;
var
  Size: LongInt;
begin
  Size := RectangleHeight(Box) - 2 * Look.GlyphMargin;
  Result := MakeRectangle(Box.Left + (RectangleWidth(Box) - Size) div 2, Box.Top + (RectangleHeight(Box) - Size) div 2,
    Size, Size);
  if Look.Pressed then
    Result := OffsetRectangle(Result, Look.Pixel, Look.Pixel);
end;

procedure PaintPlainButton(const Canvas: TCanvas; const Box: TRectangle; const Look: TTitleButtonLook);
var
  Glyph: TRectangle;
  Size: LongInt;
  Line: LongInt;
begin
  if Look.Hot then
    FillRectangle(Canvas, Box, Theme.TitleButtonHotFace)
  else if Look.Pressed then
    FillRectangle(Canvas, Box, Theme.TitleButtonPressedFace)
  else
    FillRectangle(Canvas, Box, Theme.TitleButtonFace);
  if Look.Pressed then
    DrawBevel(Canvas, Box, SunkenThemeBevel)
  else
    DrawBevel(Canvas, Box, RaisedThemeBevel);
  Glyph := GlyphSquare(Box, Look);
  Size := RectangleWidth(Glyph);
  Line := Look.Pixel;
  case Look.Glyph of
    GlyphClose:
      DrawGlyph(Canvas, Glyph, GlyphClose, Line, Line, Theme.TitleButtonGlyph, Theme.TitleButtonFace);
    GlyphMaximize, GlyphRestore:
      { The plain look has no restore glyph of its own. }
      DrawWindowOutline(Canvas, Glyph, Line, 2 * Line, Theme.TitleButtonGlyph);
    GlyphMinimize:
      FillRectangle(Canvas, MakeRectangle(Glyph.Left, Glyph.Bottom - 2 * Line, Size - Size div 4, 2 * Line),
        Theme.TitleButtonGlyph);
  end;
end;

{ A one-line edge Width pixels wide: Light at the top and left, Shade at
  the bottom and right. }
procedure DrawWideEdge(const Canvas: TCanvas; const Box: TRectangle; Width: LongInt; Light, Shade: TColor);
begin
  FillRectangle(Canvas, MakeRectangle(Box.Left, Box.Top, RectangleWidth(Box), Width), Light);
  FillRectangle(Canvas, MakeRectangle(Box.Left, Box.Top, Width, RectangleHeight(Box)), Light);
  FillRectangle(Canvas, MakeRectangle(Box.Left, Box.Bottom - Width, RectangleWidth(Box), Width), Shade);
  FillRectangle(Canvas, MakeRectangle(Box.Right - Width, Box.Top, Width, RectangleHeight(Box)), Shade);
end;

procedure PaintTintedButton(const Canvas: TCanvas; const Box: TRectangle; const Look: TTitleButtonLook);
var
  Inner: TRectangle;
  Face: TColor;
  GlyphColor: TColor;
  FrameColor: TColor;
  HighlightColor: TColor;
  ShadowColor: TColor;
  Pixel: LongInt;
begin
  Pixel := Look.Pixel;
  if Look.Active then
  begin
    Face := Theme.TitleButtonFace;
    GlyphColor := Theme.TitleButtonGlyph;
    FrameColor := Theme.TitleButtonFrame;
    HighlightColor := Theme.TitleButtonHighlight;
    ShadowColor := Theme.TitleButtonShadow;
  end
  else
  begin
    { Pale, edged in the inactive bar's colours. }
    Face := Theme.InactiveTitleButtonFace;
    GlyphColor := Theme.InactiveTitleButtonGlyph;
    FrameColor := Theme.InactiveTitleEdge;
    HighlightColor := Theme.Highlight;
    ShadowColor := Theme.InactiveTitleEdge;
  end;
  if Look.Hot then
    Face := Theme.TitleButtonHotFace
  else if Look.Pressed then
    Face := Theme.TitleButtonPressedFace;
  Inner := Box;
  if FrameColor <> ColorTransparent then
  begin
    DrawWindowOutline(Canvas, Box, Pixel, Pixel, FrameColor);
    Inner := InflateRectangle(Box, -Pixel);
  end;
  if Look.Pressed then
  begin
    FillRectangle(Canvas, Inner, Face);
    DrawWideEdge(Canvas, Inner, Pixel, ShadowColor, Face);
  end
  else
  begin
    FillVerticalGradient(Canvas, Inner, MixColors(Face, HighlightColor, 150), Face);
    DrawWideEdge(Canvas, Inner, Pixel, HighlightColor, ShadowColor);
  end;
  { Heavy glyphs: the cross's strokes a pixel wider than a window's
    sides. }
  if Look.Glyph = GlyphClose then
    DrawGlyph(Canvas, GlyphSquare(Box, Look), GlyphClose, 3 * Pixel, Pixel, GlyphColor, Face)
  else
    DrawGlyph(Canvas, GlyphSquare(Box, Look), Look.Glyph, 2 * Pixel, Pixel, GlyphColor, Face);
end;

{ A thin glyph, drawn with anti-aliased strokes Stroke pixels wide in
  the square Glyph. }
procedure DrawThinGlyph(const Canvas: TCanvas; const Glyph: TRectangle; Kind: TTitleGlyph; Stroke: Double;
  Color: TColor);
var
  Left: Double;
  Top: Double;
  Size: Double;
  Half: Double;
  Part: LongInt;
  Back: TRectangle;
  Front: TRectangle;
  Line: LongInt;
begin
  Size := RectangleWidth(Glyph);
  Left := Glyph.Left;
  Top := Glyph.Top;
  Half := Stroke / 2;
  Line := Round(Stroke);
  if Line < 1 then
    Line := 1;
  case Kind of
    GlyphClose:
      begin
        DrawSmoothLine(Canvas, Left + Half, Top + Half, Left + Size - Half, Top + Size - Half, Stroke, Color);
        DrawSmoothLine(Canvas, Left + Size - Half, Top + Half, Left + Half, Top + Size - Half, Stroke, Color);
      end;
    GlyphMinimize:
      FillRectangle(Canvas, MakeRectangle(Glyph.Left, Glyph.Top + (RectangleHeight(Glyph) - Line) div 2,
        RectangleWidth(Glyph), Line), Color);
    GlyphMaximize:
      DrawSmoothRoundedRectangleOutline(Canvas, Glyph, Line, Line, Color);
    GlyphRestore:
      begin
        Part := RectangleWidth(Glyph) - RectangleWidth(Glyph) div 4;
        Back := MakeRectangle(Glyph.Right - Part, Glyph.Top, Part, Part);
        Front := MakeRectangle(Glyph.Left, Glyph.Bottom - Part, Part, Part);
        { Of the window behind, only what the front one leaves: its top
          and right sides and the ends of its left and bottom ones. }
        FillRectangle(Canvas, MakeRectangle(Back.Left, Back.Top, RectangleWidth(Back), Line), Color);
        FillRectangle(Canvas, MakeRectangle(Back.Right - Line, Back.Top, Line, RectangleHeight(Back)), Color);
        FillRectangle(Canvas, MakeRectangle(Back.Left, Back.Top, Line, Front.Top - Back.Top), Color);
        FillRectangle(Canvas, MakeRectangle(Front.Right, Back.Bottom - Line, Back.Right - Front.Right, Line), Color);
        DrawSmoothRoundedRectangleOutline(Canvas, Front, Line, Line, Color);
      end;
  end;
end;

procedure PaintOutlinedButton(const Canvas: TCanvas; const Box: TRectangle; const Look: TTitleButtonLook);
var
  Top: TColor;
  Bottom: TColor;
  Edge: TColor;
  GlyphColor: TColor;
  Glyph: TRectangle;
  Inset: LongInt;
  Close: Boolean;
  Shown: Boolean;
begin
  Close := Look.Glyph = GlyphClose;
  Shown := True;
  GlyphColor := Theme.TitleButtonGlyph;
  if Look.Pressed and Close then
  begin
    Top := MixColors(Theme.CloseButtonHot, $FF000000, 50);
    Bottom := Top;
    Edge := MixColors(Theme.CloseButtonHot, $FF000000, 90);
    GlyphColor := Theme.CloseButtonHotGlyph;
  end
  else if Look.Hot and Close then
  begin
    Top := MixColors(Theme.CloseButtonHot, $FFFFFFFF, 30);
    Bottom := Theme.CloseButtonHot;
    Edge := MixColors(Theme.CloseButtonHot, $FF000000, 60);
    GlyphColor := Theme.CloseButtonHotGlyph;
  end
  else if Look.Pressed then
  begin
    Top := Theme.ButtonPressedTop;
    Bottom := Theme.ButtonPressedBottom;
    Edge := Theme.OutlineHot;
  end
  else if Look.Hot then
  begin
    Top := Theme.ButtonHotTop;
    Bottom := Theme.ButtonHotBottom;
    Edge := Theme.OutlineHot;
  end
  else if Look.Active then
  begin
    { Quiet: a light face over the tinted bar, a soft edge. }
    Top := FadeColor(Theme.ButtonTop, $C0);
    Bottom := FadeColor(Theme.ButtonBottom, $A0);
    Edge := MixColors(Theme.Outline, Theme.ActiveTitleEnd, 110);
  end
  else
  begin
    Shown := False;
    Top := 0;
    Bottom := 0;
    Edge := 0;
    GlyphColor := Theme.InactiveTitleButtonGlyph;
  end;
  if Shown then
  begin
    FillSmoothRoundedRectangleGradient(Canvas, InflateRectangle(Box, -1), Look.Radius - 1, Top, Bottom);
    DrawSmoothRoundedRectangleOutline(Canvas, Box, Look.Radius, Look.Line, Edge);
  end;
  { The glyph a little smaller than the bold looks' (a margin more). }
  Inset := Look.Pixel;
  Glyph := InflateRectangle(GlyphSquare(Box, Look), -Inset);
  if RectangleWidth(Glyph) < 4 then
    Glyph := GlyphSquare(Box, Look);
  DrawThinGlyph(Canvas, Glyph, Look.Glyph, 1.25 * Look.Pixel, GlyphColor);
end;

{ The glass's own colour for the glyph's button, muted towards the
  inactive bar's grey on an inactive window unless the pointer lights
  it, brighter as it glows, darker while held. }
function GlassColor(const Look: TTitleButtonLook): TColor;
var
  Muted: TColor;
  Gray: Byte;
  Base: TColor;
begin
  case Look.Glyph of
    GlyphMinimize: Base := Theme.MinimizeGlass;
    GlyphMaximize, GlyphRestore: Base := Theme.MaximizeGlass;
  else
    Base := Theme.CloseGlass;
  end;
  if not Look.Active then
  begin
    Gray := Byte((RedOf(Base) * 30 + GreenOf(Base) * 59 + BlueOf(Base) * 11) div 100);
    Muted := MixColors(ArgbColor($FF, Gray, Gray, Gray), Theme.InactiveTitleStart, 110);
    Muted := MixColors(Muted, Base, 50);
    Base := MixColors(Muted, Base, Look.Glow);
  end;
  { Brighter, not paler: towards a warm white only a little. }
  Result := MixColors(Base, $FFFFF6E0, Look.Glow * 28 div 255);
  if Look.Pressed then
    Result := MixColors(Base, $FF000000, 70);
end;

procedure PaintGlassButton(const Canvas: TCanvas; const Box: TRectangle; const Look: TTitleButtonLook);
var
  Clipped: TCanvas;
  Half: TCanvas;
  Shape: TRectangle;
  Part: TRectangle;
  Sheen: TRectangle;
  Glyph: TRectangle;
  Shadow: TRectangle;
  Base: TColor;
  Edge: TColor;
  Glow: TColor;
  Radius: LongInt;
  Line: LongInt;
  Middle: LongInt;
  SheenAlpha: Byte;
begin
  Radius := Look.Radius;
  Line := Look.Line;
  Base := GlassColor(Look);
  Edge := MixColors(Base, $FF000000, 130);
  { The rounded shape runs on past a join, where the clip cuts it: only
    the group's ends are rounded. }
  Shape := Box;
  if not Look.RoundLeft then
    Shape.Left := Shape.Left - 2 * Radius;
  if not Look.RoundRight then
    Shape.Right := Shape.Right + 2 * Radius;
  Clipped := Canvas;
  NarrowCanvasClip(Clipped, Box);
  Middle := Box.Top + RectangleHeight(Box) div 2;
  { The upper half: light, shading down towards the middle. }
  Half := Clipped;
  NarrowCanvasClip(Half, MakeRectangle(Box.Left, Box.Top, RectangleWidth(Box), Middle - Box.Top));
  Part := MakeRectangle(Shape.Left, Shape.Top, RectangleWidth(Shape), Middle - Shape.Top + 2 * Radius);
  FillSmoothRoundedRectangleGradient(Half, InflateRectangle(Part, -1), Radius - 1, MixColors(Base, $FFFFFFFF, 120),
    MixColors(Base, $FFFFFFFF, 40));
  { The lower half: deeper at the middle, lit by a glow along the foot
    (stronger as the button glows). }
  Glow := MixColors(Base, $FFFFF2C8, 55 + Look.Glow * 75 div 255);
  if Look.Pressed then
    Glow := MixColors(Base, $FFFFFFFF, 25);
  Half := Clipped;
  NarrowCanvasClip(Half, MakeRectangle(Box.Left, Middle, RectangleWidth(Box), Box.Bottom - Middle));
  Part := MakeRectangle(Shape.Left, Middle - 2 * Radius, RectangleWidth(Shape), Shape.Bottom - Middle + 2 * Radius);
  FillSmoothRoundedRectangleGradient(Half, InflateRectangle(Part, -1), Radius - 1, MixColors(Base, $FF000000, 60),
    Glow);
  { The sheen: a bright band over the upper half, fading downwards. }
  SheenAlpha := $A0;
  if Look.Pressed then
    SheenAlpha := $50;
  Sheen := MakeRectangle(Shape.Left + 2 * Line, Box.Top + 2 * Line, RectangleWidth(Shape) - 4 * Line,
    (RectangleHeight(Box) * 9) div 20);
  FillSmoothRoundedRectangleGradient(Clipped, Sheen, Radius - 2 * Line, FadeColor($FFFFFFFF, SheenAlpha),
    FadeColor($FFFFFFFF, $18));
  { A faint light edge inside the crisp dark outline; a join is a line
    of the outline's colour. }
  DrawSmoothRoundedRectangleOutline(Clipped, InflateRectangle(Shape, -Line), Radius - Line, Line,
    FadeColor($FFFFFFFF, $58));
  DrawSmoothRoundedRectangleOutline(Clipped, Shape, Radius, Line, Edge);
  if not Look.RoundLeft then
    FillRectangle(Clipped, MakeRectangle(Box.Left, Box.Top, Line, RectangleHeight(Box)), Edge);
  { The glyph, white over a soft shadow. }
  Glyph := InflateRectangle(GlyphSquare(Box, Look), -Look.Pixel);
  if RectangleWidth(Glyph) < 4 then
    Glyph := GlyphSquare(Box, Look);
  Shadow := OffsetRectangle(Glyph, 0, Look.Pixel);
  DrawThinGlyph(Clipped, Shadow, Look.Glyph, 2 * Look.Pixel, FadeColor($FF000000, $60));
  DrawThinGlyph(Clipped, Glyph, Look.Glyph, 2 * Look.Pixel, $FFFFFFFF);
end;

procedure PaintTitleButton(const Canvas: TCanvas; const Box: TRectangle; const Look: TTitleButtonLook);
begin
  if Theme.GlassTitleButtons then
    PaintGlassButton(Canvas, Box, Look)
  else if Theme.OutlinedLook then
    PaintOutlinedButton(Canvas, Box, Look)
  else if Theme.TintedTitleButtons then
    PaintTintedButton(Canvas, Box, Look)
  else
    PaintPlainButton(Canvas, Box, Look);
end;

end.
