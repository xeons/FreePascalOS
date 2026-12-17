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
  Text for the arcade games' own drawing: faces picked by the height in
  pixels the text should have (the games size their figures to the
  board), and text with a soft glow round it.
}
unit Arcade.Faces;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Font.Faces,
  Controls.Text;

{ A face about Pixels high (at the display's DPI). }
function FaceOfHeight(Pixels: LongInt; Bold: Boolean): PFontFace;
{ Text in Box (as DrawTextInBox) with a halo of Glow behind it. }
procedure DrawGlowingText(const Canvas: TCanvas; Face: PFontFace; const Text: string; const Box: TRectangle;
  Alignment: THorizontalAlignment; Color, Glow: TColor);

implementation

uses
  Windowing.Connection,
  Windowing.Fonts;

function FaceOfHeight(Pixels: LongInt; Bold: Boolean): PFontFace;
var
  PointTenths: LongInt;
begin
  { A face's height is about 1.2 times its size. }
  PointTenths := Round(Pixels / 1.2 * 72 / DisplayDpi * 10);
  if PointTenths < 60 then
    PointTenths := 60;
  Result := FontFace(PointTenths, Bold);
  if Result = nil then
    Result := ControlFace;
end;

procedure DrawGlowingText(const Canvas: TCanvas; Face: PFontFace; const Text: string; const Box: TRectangle;
  Alignment: THorizontalAlignment; Color, Glow: TColor);
const
  Offsets: array[0..7, 0..1] of LongInt = ((-2, 0), (2, 0), (0, -2), (0, 2), (-1, -1), (1, -1), (-1, 1), (1, 1));
var
  Index: LongInt;
  Halo: TColor;
begin
  Halo := FadeColor(Glow, 40);
  for Index := 0 to High(Offsets) do
    DrawTextInBox(Canvas, Face, Text, OffsetRectangle(Box, Offsets[Index][0], Offsets[Index][1]), Alignment, Halo);
  DrawTextInBox(Canvas, Face, Text, Box, Alignment, Color);
end;

end.
