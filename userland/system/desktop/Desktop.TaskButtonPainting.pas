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
  The parts of a taskbar button besides its face, icon and caption, all
  in the theme's colours: the progress behind its content (the share
  done tinted, with a line of the full colour along the bottom: the
  selection colour going on, the disabled text's when paused, the error
  colour when stopped; a band moving to and fro when its length is
  unknown), the edges of further buttons behind it when it holds
  several windows, and an overlay picture over the icon's corner.

  In the outlined look the progress is a rounded tint in the accent
  (amber when paused, the error colour when stopped), further windows
  are rounded cards peeking out behind the button's right side, and an
  overlay sits on a small badge of the taskbar's face so it reads over
  any icon.
}
unit Desktop.TaskButtonPainting;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas;

const
  { The outlined look's colour for what waits on the user: a button
    asking for attention, a paused progress. }
  AttentionAmber = $FFF0A30A;

{ The progress in Box (the button inside its edge), over Face: State and
  Value as RequestSetTaskbarProgress has them; Phase moves an unknown
  length's band (0 to 99). }
procedure DrawProgress(const Canvas: TCanvas; const Box: TRectangle; Face: TColor; State: LongWord; Value: LongInt;
  Phase: LongInt);
{ Edges of further buttons behind Box, along its right side, for a
  button holding Count windows (one edge for two, two for more). }
procedure DrawStackEdges(const Canvas: TCanvas; const Box: TRectangle; Count: LongInt);
{ The outlined look's stack: the button's own face in Box, narrowed to
  leave room on the right for the cards of further windows behind it
  (Box itself for a single window). }
function StackedFaceBox(const Box: TRectangle; Count: LongInt): TRectangle;
{ The cards of further windows behind the face StackedFaceBox gives,
  Fill their face. }
procedure DrawStackCards(const Canvas: TCanvas; const Box: TRectangle; Count: LongInt; Fill: TColor);
{ Overlay picture Name over the bottom right of the icon in IconBox. }
procedure DrawOverlay(const Canvas: TCanvas; const IconBox: TRectangle; const Name: string);

implementation

uses
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Controls.IconTheme,
  Controls.OutlinedParts;

function ProgressColor(State: LongWord): TColor;
begin
  case State of
    TaskbarProgressPaused:
      if Theme.OutlinedLook then
        Result := AttentionAmber
      else
        Result := Theme.DisabledText;
    TaskbarProgressError:
      Result := Theme.Error;
  else
    if Theme.OutlinedLook then
      Result := Theme.Accent
    else
      Result := Theme.Selection;
  end;
end;

procedure DrawProgress(const Canvas: TCanvas; const Box: TRectangle; Face: TColor; State: LongWord; Value: LongInt;
  Phase: LongInt);
var
  Done: TRectangle;
  Line: TRectangle;
  Color: TColor;
  BandWidth: LongInt;
  Thickness: LongInt;
  Radius: LongInt;
begin
  if (State = TaskbarProgressNone) or (RectangleWidth(Box) <= 2) then
    Exit;
  Color := ProgressColor(State);
  Done := Box;
  if State = TaskbarProgressIndeterminate then
  begin
    { A band a third of the button wide, going to and fro. }
    BandWidth := RectangleWidth(Box) div 3;
    if Phase < 50 then
      Done.Left := Box.Left + (RectangleWidth(Box) - BandWidth) * Phase div 50
    else
      Done.Left := Box.Left + (RectangleWidth(Box) - BandWidth) * (100 - Phase) div 50;
    Done.Right := Done.Left + BandWidth;
  end
  else
    Done.Right := Box.Left + Int64(RectangleWidth(Box)) * Value div TaskbarProgressMaximum;
  if RectangleWidth(Done) <= 0 then
    Exit;
  Thickness := Scaled(2);
  if Thickness < 1 then
    Thickness := 1;
  if Theme.OutlinedLook then
  begin
    { A rounded tint, its line kept off the rounded ends. }
    Radius := ControlRadius - OutlineWidth;
    if Radius > RectangleWidth(Done) div 2 then
      Radius := RectangleWidth(Done) div 2;
    FillRoundedBox(Canvas, Done, Radius, MixColors(Face, Color, 64));
    Line := MakeRectangle(Done.Left + Radius div 2, Done.Bottom - Thickness, RectangleWidth(Done) - Radius,
      Thickness);
    if RectangleWidth(Line) > 0 then
      FillRoundedBox(Canvas, Line, Thickness div 2, Color);
    Exit;
  end;
  FillRectangle(Canvas, Done, MixColors(Face, Color, 72));
  Line := MakeRectangle(Done.Left, Done.Bottom - Thickness, RectangleWidth(Done), Thickness);
  FillRectangle(Canvas, Line, Color);
end;

procedure DrawStackEdges(const Canvas: TCanvas; const Box: TRectangle; Count: LongInt);
var
  Step: LongInt;
  Index: LongInt;
  Edges: LongInt;
  X: LongInt;
begin
  if Count < 2 then
    Exit;
  Edges := 1;
  if Count > 2 then
    Edges := 2;
  Step := Scaled(3);
  if Step < 2 then
    Step := 2;
  for Index := 1 to Edges do
  begin
    { A dark line and a light one, like the edge of a button. }
    X := Box.Right - 1 - Index * Step;
    FillRectangle(Canvas, MakeRectangle(X, Box.Top + Index * Step, 1, RectangleHeight(Box) - 2 * Index * Step),
      Theme.Shadow);
    FillRectangle(Canvas, MakeRectangle(X + 1, Box.Top + Index * Step, 1, RectangleHeight(Box) - 2 * Index * Step),
      Theme.Highlight);
  end;
end;

{ How many cards show behind a button of Count windows, and how far
  apart (pixels). }
function StackCards(Count: LongInt): LongInt;
begin
  if Count < 2 then
    Result := 0
  else if Count = 2 then
    Result := 1
  else
    Result := 2;
end;

function StackStep: LongInt;
begin
  Result := Scaled(3);
  if Result < 2 then
    Result := 2;
end;

function StackedFaceBox(const Box: TRectangle; Count: LongInt): TRectangle;
begin
  Result := Box;
  Result.Right := Result.Right - StackCards(Count) * StackStep;
end;

procedure DrawStackCards(const Canvas: TCanvas; const Box: TRectangle; Count: LongInt; Fill: TColor);
var
  Face: TRectangle;
  Card: TRectangle;
  Index: LongInt;
  Step: LongInt;
begin
  Face := StackedFaceBox(Box, Count);
  Step := StackStep;
  { The farthest first, each a step to the right and a little shorter. }
  for Index := StackCards(Count) downto 1 do
  begin
    Card := OffsetRectangle(Face, Index * Step, 0);
    Card.Top := Card.Top + Index * Step;
    Card.Bottom := Card.Bottom - Index * Step;
    DrawOutlinedBox(Canvas, Card, ControlRadius, Fill, Theme.Outline);
  end;
end;

procedure DrawOverlay(const Canvas: TCanvas; const IconBox: TRectangle; const Name: string);
var
  Side: LongInt;
  Box: TRectangle;
begin
  if Name = '' then
    Exit;
  Side := RectangleWidth(IconBox) * 5 div 8;
  if Side < 6 then
    Side := 6;
  Box := MakeRectangle(IconBox.Right - Side + Side div 4, IconBox.Bottom - Side + Side div 4, Side, Side);
  if Theme.OutlinedLook then
    FillRoundedBox(Canvas, InflateRectangle(Box, Scaled(1)), Side div 3, Theme.TaskbarFace);
  DrawThemeIcon(Canvas, Name, Box);
end;

end.
