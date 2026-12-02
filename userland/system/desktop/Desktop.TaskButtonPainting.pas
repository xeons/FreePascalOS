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
  in the theme's colours: the progress bar along its bottom (the
  selection colour going on, the disabled text's when paused, the
  error colour when stopped; a band moving to and fro when its length
  is unknown), the edges of the buttons behind it when it holds
  several windows, and an overlay picture over the icon's corner.
}
unit Desktop.TaskButtonPainting;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Rectangles,
  Drawing.Canvas;

{ The bar in Box (the button's bottom strip): State and Value as
  RequestSetTaskbarProgress has them; Phase moves an unknown length's
  band (0 to 99). }
procedure DrawProgressBar(const Canvas: TCanvas; const Box: TRectangle; State: LongWord; Value: LongInt;
  Phase: LongInt);
{ Edges of further buttons behind Box, to its right, for a button
  holding Count windows (one edge for two, two for more). }
procedure DrawStackEdges(const Canvas: TCanvas; const Box: TRectangle; Count: LongInt);
{ Overlay picture Name over the bottom right of the icon in IconBox. }
procedure DrawOverlay(const Canvas: TCanvas; const IconBox: TRectangle; const Name: string);

implementation

uses
  Drawing.Colors,
  Windowing.Protocol,
  Windowing.Theme,
  Windowing.Connection,
  Controls.IconTheme;

procedure DrawProgressBar(const Canvas: TCanvas; const Box: TRectangle; State: LongWord; Value: LongInt;
  Phase: LongInt);
var
  Bar: TRectangle;
  Color: TColor;
  Width: LongInt;
  BandWidth: LongInt;
begin
  if (State = TaskbarProgressNone) or (RectangleWidth(Box) <= 2) then
    Exit;
  FillRectangle(Canvas, Box, Theme.Field);
  DrawRectangleOutline(Canvas, Box, Theme.Shadow);
  Bar := InflateRectangle(Box, -1);
  case State of
    TaskbarProgressPaused:
      Color := Theme.DisabledText;
    TaskbarProgressError:
      Color := Theme.Error;
  else
    Color := Theme.Selection;
  end;
  if State = TaskbarProgressIndeterminate then
  begin
    { A band a third of the bar wide, going to and fro. }
    BandWidth := RectangleWidth(Bar) div 3;
    if Phase < 50 then
      Bar.Left := Bar.Left + (RectangleWidth(Bar) - BandWidth) * Phase div 50
    else
      Bar.Left := Bar.Left + (RectangleWidth(Bar) - BandWidth) * (100 - Phase) div 50;
    Bar.Right := Bar.Left + BandWidth;
  end
  else
  begin
    Width := Int64(RectangleWidth(Bar)) * Value div TaskbarProgressMaximum;
    Bar.Right := Bar.Left + Width;
  end;
  if RectangleWidth(Bar) > 0 then
    FillRectangle(Canvas, Bar, Color);
end;

procedure DrawStackEdges(const Canvas: TCanvas; const Box: TRectangle; Count: LongInt);
var
  Step: LongInt;
  Edge: TRectangle;
  Index: LongInt;
  Edges: LongInt;
begin
  if Count < 2 then
    Exit;
  Edges := 1;
  if Count > 2 then
    Edges := 2;
  Step := Scaled(2);
  if Step < 1 then
    Step := 1;
  for Index := Edges downto 1 do
  begin
    Edge := MakeRectangle(Box.Right - Index * Step, Box.Top + Index * Step, Step,
      RectangleHeight(Box) - 2 * Index * Step);
    FillRectangle(Canvas, Edge, Theme.Shadow);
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
