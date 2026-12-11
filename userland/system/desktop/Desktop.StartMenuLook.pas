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
  How the Start menu is painted in each theme.

  The outlined look (Contour): a frame of glass - the taskbar's face
  tinted with the accent, translucent (the window carries alpha,
  WindowSurfaceAlpha, so the desktop shows through), with a sheen over
  its top and a light rim - round a rounded program pane in the field
  colour; rows under the pointer are rounded boxes in the soft accent,
  places on the glass light up white.

  Sunrise: an opaque frame in the Start menu band's navy gradient with
  white places; Classic: the plain face with a raised bevel. Both
  highlight with the menu selection colours.

  A newly installed program's row is tinted amber, as is All Programs
  and a folder while they hold one.
}
unit Desktop.StartMenuLook;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas;

{ Whether the frame is glass (translucent): the outlined look. }
function GlassFrame: Boolean;
{ The frame over the whole window, Box. }
procedure PaintStartFrame(const Canvas: TCanvas; const Box: TRectangle);
{ The program pane's face and edge. }
procedure PaintProgramPane(const Canvas: TCanvas; const Box: TRectangle);
{ A program row under the pointer (or chosen by the keyboard); the text
  colour to write on it. }
function PaintProgramHot(const Canvas: TCanvas; const Row: TRectangle): TColor;
{ The tint of a new program's row. }
procedure PaintNewProgram(const Canvas: TCanvas; const Row: TRectangle);
{ A place on the frame under the pointer; the text colour on it. }
function PaintPlaceHot(const Canvas: TCanvas; const Row: TRectangle): TColor;
{ A line across the frame (between groups of places). }
procedure DrawFrameSeparator(const Canvas: TCanvas; Left, Right, Y: LongInt);
{ A line across the program pane. }
procedure DrawPaneSeparator(const Canvas: TCanvas; Left, Right, Y: LongInt);
{ The frame round the account picture. }
procedure PaintPictureFrame(const Canvas: TCanvas; const Box: TRectangle);

{ Text colours: on the program pane, quieter (headings, subtitles), and
  on the frame. }
function PaneTextColor: TColor;
function PaneQuietTextColor: TColor;
function FrameTextColor: TColor;

implementation

uses
  Drawing.Bevels,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Painting,
  Controls.OutlinedParts;

const
  { How opaque the glass is. }
  GlassAlpha = $D8;
  NewProgramTint = $FFFFE7A6;
  NewProgramEdge = $FFE5A93B;

function GlassFrame: Boolean;
begin
  Result := Theme.OutlinedLook;
end;

procedure PaintStartFrame(const Canvas: TCanvas; const Box: TRectangle);
var
  Glass: TColor;
  Sheen: TRectangle;
begin
  if GlassFrame then
  begin
    Glass := MixColors(Theme.TaskbarFace, Theme.Accent, 48);
    ReplaceRectangle(Canvas, Box, WithAlpha(Glass, GlassAlpha));
    Sheen := MakeRectangle(Box.Left, Box.Top, RectangleWidth(Box), RectangleHeight(Box) * 2 div 5);
    FillVerticalGradient(Canvas, Sheen, WithAlpha($FFFFFFFF, 56), WithAlpha($FFFFFFFF, 0));
    DrawRoundedOutline(Canvas, InflateRectangle(Box, -OutlineWidth), MenuRadius, OutlineWidth,
      WithAlpha($FFFFFFFF, 72));
    DrawRoundedOutline(Canvas, Box, MenuRadius, OutlineWidth, Theme.Outline);
    Exit;
  end;
  if Theme.StartMenuBand then
  begin
    FillVerticalGradient(Canvas, Box, Theme.StartMenuBandStart, Theme.StartMenuBandEnd);
    DrawBevel(Canvas, Box, RaisedThemeBevel);
    Exit;
  end;
  FillRectangle(Canvas, Box, Theme.Face);
  DrawBevel(Canvas, Box, RaisedThemeBevel);
end;

procedure PaintProgramPane(const Canvas: TCanvas; const Box: TRectangle);
begin
  if GlassFrame then
  begin
    DrawOutlinedBox(Canvas, Box, ControlRadius, Theme.Field, Theme.Outline);
    Exit;
  end;
  FillRectangle(Canvas, Box, Theme.Field);
  DrawBevel(Canvas, Box, SunkenThemeBevel);
end;

function PaintProgramHot(const Canvas: TCanvas; const Row: TRectangle): TColor;
begin
  if GlassFrame then
  begin
    DrawOutlinedBox(Canvas, Row, ControlRadius, Theme.AccentSoft, MixColors(Theme.Outline, Theme.Accent, 150));
    Exit(Theme.FieldText);
  end;
  FillRectangle(Canvas, Row, Theme.MenuSelection);
  Result := Theme.MenuSelectionText;
end;

procedure PaintNewProgram(const Canvas: TCanvas; const Row: TRectangle);
begin
  if GlassFrame then
    DrawOutlinedBox(Canvas, Row, ControlRadius, NewProgramTint, NewProgramEdge)
  else
  begin
    FillRectangle(Canvas, Row, NewProgramTint);
    DrawRectangleOutline(Canvas, Row, NewProgramEdge);
  end;
end;

function PaintPlaceHot(const Canvas: TCanvas; const Row: TRectangle): TColor;
begin
  if GlassFrame then
  begin
    DrawOutlinedBox(Canvas, Row, ControlRadius, WithAlpha($FFFFFFFF, 64), WithAlpha($FFFFFFFF, 140));
    Exit(FrameTextColor);
  end;
  FillRectangle(Canvas, Row, Theme.MenuSelection);
  Result := Theme.MenuSelectionText;
end;

procedure DrawFrameSeparator(const Canvas: TCanvas; Left, Right, Y: LongInt);
begin
  if GlassFrame then
  begin
    FillRectangle(Canvas, MakeRectangle(Left, Y, Right - Left, OutlineWidth), WithAlpha(FrameTextColor, 48));
    FillRectangle(Canvas, MakeRectangle(Left, Y + OutlineWidth, Right - Left, OutlineWidth),
      WithAlpha($FFFFFFFF, 48));
  end
  else
    DrawEtchedHorizontalLine(Canvas, Left, Right, Y);
end;

procedure DrawPaneSeparator(const Canvas: TCanvas; Left, Right, Y: LongInt);
begin
  if GlassFrame then
    DrawSeparatorHorizontal(Canvas, Left, Right, Y)
  else
    DrawEtchedHorizontalLine(Canvas, Left, Right, Y);
end;

procedure PaintPictureFrame(const Canvas: TCanvas; const Box: TRectangle);
begin
  if GlassFrame then
  begin
    DrawOutlinedBox(Canvas, Box, ControlRadius, WithAlpha($FFFFFFFF, 210), WithAlpha($FFFFFFFF, 240));
    Exit;
  end;
  FillRectangle(Canvas, Box, Theme.Field);
  DrawBevel(Canvas, Box, RaisedThemeBevel);
end;

function PaneTextColor: TColor;
begin
  Result := Theme.FieldText;
end;

function PaneQuietTextColor: TColor;
begin
  if GlassFrame then
    Result := Theme.Link
  else
    Result := Theme.Shadow;
end;

function FrameTextColor: TColor;
begin
  if GlassFrame then
    Result := Theme.TaskbarText
  else if Theme.StartMenuBand then
    Result := Theme.StartMenuBandText
  else
    Result := Theme.FaceText;
end;

end.
