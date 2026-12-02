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
}
unit Desktop.TaskButtonPainting;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas;

{ The progress in Box (the button inside its edge), over Face: State and
  Value as RequestSetTaskbarProgress has them; Phase moves an unknown
  length's band (0 to 99). }
procedure DrawProgress(const Canvas: TCanvas; const Box: TRectangle; Face: TColor; State: LongWord; Value: LongInt;
  Phase: LongInt);
{ Edges of further buttons behind Box, along its right side, for a
  button holding Count windows (one edge for two, two for more). }
procedure DrawStackEdges(const Canvas: TCanvas; const Box: TRectangle; Count: LongInt);
{ Overlay picture Name over the bottom right of the icon in IconBox. }
procedure DrawOverlay(const Canvas: TCanvas; const IconBox: TRectangle; const Name: string);

implementation

uses
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Controls.IconTheme;

procedure DrawProgress(const Canvas: TCanvas; const Box: TRectangle; Face: TColor; State: LongWord; Value: LongInt;
  Phase: LongInt);
var
  Done: TRectangle;
  Line: TRectangle;
  Color: TColor;
  BandWidth: LongInt;
  Thickness: LongInt;
begin
  if (State = TaskbarProgressNone) or (RectangleWidth(Box) <= 2) then
    Exit;
  case State of
    TaskbarProgressPaused:
      Color := Theme.DisabledText;
    TaskbarProgressError:
      Color := Theme.Error;
  else
    Color := Theme.Selection;
  end;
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
  FillRectangle(Canvas, Done, MixColors(Face, Color, 72));
  Thickness := Scaled(2);
  if Thickness < 1 then
    Thickness := 1;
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
  DrawThemeIcon(Canvas, Name, Box);
end;

end.
