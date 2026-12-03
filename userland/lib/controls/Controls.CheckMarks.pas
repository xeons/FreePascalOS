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
  Check marks: the sunken box of a check box, empty, ticked or (for a
  check box with a third state) partly filled, drawn wherever one is
  wanted: check boxes, the items of a checked list box, the date picker.
  In the outlined look the box is rounded: outlined and white when
  unchecked (the outline tinted with the accent under the pointer),
  filled with the accent and a smooth tick (or bar) in the accent's
  text colour when checked.
}
unit Controls.CheckMarks;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas;

type
  { Mixed: some of what it stands for is checked, some not. }
  TCheckState = (CheckUnchecked, CheckChecked, CheckMixed);

{ The size of the box, pixels. }
function CheckMarkSize: LongInt;
{ The box in Box (square, CheckMarkSize), its mark for State; greyed
  when not Enabled. }
procedure DrawCheckMark(const Canvas: TCanvas; const Box: TRectangle; State: TCheckState; Enabled: Boolean);
{ The same, lit when Hot (under the pointer). }
procedure DrawCheckMarkHot(const Canvas: TCanvas; const Box: TRectangle; State: TCheckState; Enabled, Hot: Boolean);
{ The tick alone, anti-aliased, in Box (a menu item's check). }
procedure DrawSmoothTick(const Canvas: TCanvas; const Box: TRectangle; Color: TColor);

implementation

uses
  Drawing.Bevels,
  Drawing.Shapes,
  Drawing.Rasterizer,
  Drawing.SmoothLines,
  Windowing.Theme,
  Windowing.Connection,
  Controls.Painting,
  Controls.OutlinedParts;

function CheckMarkSize: LongInt;
begin
  Result := Scaled(13);
end;

procedure DrawTick(const Canvas: TCanvas; const Box: TRectangle; Color: TColor);
var
  Tick: TRectangle;
  Thickness: LongInt;
  Offset: LongInt;
begin
  { From the left middle down to a third across, then up to the top
    right; Thickness pixels thick. }
  Tick := InflateRectangle(Box, -Scaled(3));
  Thickness := Scaled(2);
  for Offset := 0 to Thickness - 1 do
  begin
    DrawLine(Canvas, Tick.Left, Tick.Top + RectangleHeight(Tick) div 2 + Offset,
      Tick.Left + RectangleWidth(Tick) div 3, Tick.Bottom - Thickness + Offset, Color);
    DrawLine(Canvas, Tick.Left + RectangleWidth(Tick) div 3, Tick.Bottom - Thickness + Offset,
      Tick.Right - 1, Tick.Top + Offset, Color);
  end;
end;

{ A smooth tick in Box: from the left middle down to two fifths across,
  then up to the top right. }
procedure DrawSmoothTick(const Canvas: TCanvas; const Box: TRectangle; Color: TColor);
var
  Points: array[0..2] of TPrecisePoint;
  Width: Double;
  Height: Double;
begin
  Width := RectangleWidth(Box);
  Height := RectangleHeight(Box);
  Points[0] := PrecisePoint(Box.Left + Width * 0.22, Box.Top + Height * 0.52);
  Points[1] := PrecisePoint(Box.Left + Width * 0.42, Box.Top + Height * 0.72);
  Points[2] := PrecisePoint(Box.Left + Width * 0.78, Box.Top + Height * 0.30);
  DrawSmoothPolyline(Canvas, Points, Scaled(100) / 100 * 1.8, Color);
end;

procedure DrawOutlinedCheckMark(const Canvas: TCanvas; const Box: TRectangle; State: TCheckState;
  Enabled, Hot: Boolean);
var
  MarkColor: TColor;
  Bar: LongInt;
begin
  MarkColor := DrawOutlinedCheckBox(Canvas, Box, State <> CheckUnchecked, Hot, Enabled);
  case State of
    CheckChecked: DrawSmoothTick(Canvas, Box, MarkColor);
    CheckMixed:
      begin
        Bar := Scaled(2);
        FillRectangle(Canvas, MakeRectangle(Box.Left + Scaled(3), Box.Top + (RectangleHeight(Box) - Bar) div 2,
          RectangleWidth(Box) - 2 * Scaled(3), Bar), MarkColor);
      end;
  end;
end;

procedure DrawCheckMark(const Canvas: TCanvas; const Box: TRectangle; State: TCheckState; Enabled: Boolean);
begin
  DrawCheckMarkHot(Canvas, Box, State, Enabled, False);
end;

procedure DrawCheckMarkHot(const Canvas: TCanvas; const Box: TRectangle; State: TCheckState; Enabled, Hot: Boolean);
var
  MarkColor: TColor;
begin
  if Theme.OutlinedLook then
  begin
    DrawOutlinedCheckMark(Canvas, Box, State, Enabled, Hot);
    Exit;
  end;
  if Enabled then
  begin
    FillRectangle(Canvas, Box, Theme.Field);
    MarkColor := Theme.FieldText;
  end
  else
  begin
    FillRectangle(Canvas, Box, Theme.Face);
    MarkColor := Theme.DisabledText;
  end;
  DrawSunkenBevel(Canvas, Box);
  case State of
    CheckChecked: DrawTick(Canvas, Box, MarkColor);
    CheckMixed: FillRectangle(Canvas, InflateRectangle(Box, -Scaled(4)), MarkColor);
  end;
end;

end.
