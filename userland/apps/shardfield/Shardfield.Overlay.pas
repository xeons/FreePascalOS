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
  What Shardfield shows over the field: the score at the top left, the
  wave in the middle, the spare ships at the top right as small darts,
  the shield's energy as a bar at the bottom left and the powers running
  at the bottom right; a banner for a new wave; the cards for a game
  not started, paused or over.
}
unit Shardfield.Overlay;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Canvas,
  Shardfield.World,
  Shardfield.Scene;

type
  TOverlayCard = (OverlayNone, OverlayWelcome, OverlayPaused, OverlayOver);

{ Everything over the field; World nil before the first game; Best:
  the table's best score. }
procedure PaintOverlay(const Canvas: TCanvas; const View: TFieldView; World: TShardWorld; Card: TOverlayCard;
  Best: Int64);

implementation

uses
  SysUtils,
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Rasterizer,
  Drawing.SmoothRoundedRectangles,
  Drawing.SmoothShapes,
  Font.Faces,
  Controls.Text,
  Shardfield.Vectors,
  Shardfield.Entities,
  Shardfield.Shapes,
  Arcade.Faces;

const
  FigureColor = $FFE8FBFF;
  DimColor = $FF7F93C8;
  CardGround = $E0080B1E;

function Units(const View: TFieldView; Amount: Double): LongInt;
begin
  Result := Round(Amount * View.Scale);
end;

procedure PaintSpareShips(const Canvas: TCanvas; const View: TFieldView; Count: LongInt);
var
  Index: LongInt;
  Point: LongInt;
  Points: array[0..ShipPointCount - 1] of TPrecisePoint;
  Centre: TVector;
  Small: TFieldView;
begin
  if Count > 8 then
    Count := 8;
  Small := View;
  Small.Scale := View.Scale * 0.6;
  for Index := 0 to Count - 1 do
  begin
    Centre := Vector(FieldWidth - 24 - Index * 22, 26);
    for Point := 0 to ShipPointCount - 1 do
    begin
      Points[Point].X := View.Left + Centre.X * View.Scale + ShipOutline[Point].X * Small.Scale;
      Points[Point].Y := View.Top + Centre.Y * View.Scale + ShipOutline[Point].Y * Small.Scale;
    end;
    GlowPolygon(Canvas, Small, Points, ShipColor, 0.9);
  end;
end;

procedure PaintEnergy(const Canvas: TCanvas; const View: TFieldView; World: TShardWorld);
var
  Frame: TRectangle;
  Filled: TRectangle;
  Color: TColor;
  Energy: Double;
begin
  Energy := World.Ship.Energy;
  Frame := MakeRectangle(View.Area.Left + Units(View, 18), View.Area.Bottom - Units(View, 30), Units(View, 170),
    Units(View, 12));
  DrawTextInBox(Canvas, FaceOfHeight(Units(View, 14), True), 'SHIELD', MakeRectangle(Frame.Left,
    Frame.Top - Units(View, 20), Units(View, 170), Units(View, 18)), AlignTextLeft, DimColor);
  FillSmoothRoundedRectangle(Canvas, Frame, Units(View, 6), $60101838);
  Color := ShieldColor;
  if Energy < 0.25 then
    Color := HostileShotColor;
  Filled := Frame;
  Filled.Right := Frame.Left + Round(RectangleWidth(Frame) * Energy);
  if RectangleWidth(Filled) > 2 then
    FillSmoothRoundedRectangleGradient(Canvas, Filled, Units(View, 6), MixColors(Color, $FFFFFFFF, 90), Color);
  DrawSmoothRoundedRectangleOutline(Canvas, Frame, Units(View, 6), 1, WithAlpha(ShieldColor, 160));
end;

procedure PaintPowers(const Canvas: TCanvas; const View: TFieldView; World: TShardWorld);
var
  Text: string;
begin
  Text := '';
  if World.Ship.SpreadLeft > 0 then
    Text := Format('SPREAD %d', [Trunc(World.Ship.SpreadLeft) + 1]);
  if World.Ship.RapidLeft > 0 then
  begin
    if Text <> '' then
      Text := Text + '   ';
    Text := Text + Format('RAPID %d', [Trunc(World.Ship.RapidLeft) + 1]);
  end;
  if Text = '' then
    Exit;
  DrawGlowingText(Canvas, FaceOfHeight(Units(View, 18), True), Text, MakeRectangle(View.Area.Right - Units(View, 330),
    View.Area.Bottom - Units(View, 36), Units(View, 310), Units(View, 24)), AlignTextRight, $FFFFF3B0, $FFFFE45C);
end;

procedure PaintCard(const Canvas: TCanvas; const View: TFieldView; World: TShardWorld; Card: TOverlayCard;
  Best: Int64);
var
  Box: TRectangle;
  Title: string;
  Line1: string;
  Line2: string;
begin
  case Card of
    OverlayWelcome:
      begin
        Title := 'SHARDFIELD';
        Line1 := 'Break the rocks. Mind the hunters.';
        Line2 := 'Enter or F2 to launch   -   F1 for the controls';
      end;
    OverlayPaused:
      begin
        Title := 'PAUSED';
        Line1 := 'P or Esc to fly on';
        Line2 := '';
      end;
  else
    begin
      Title := 'FIELD LOST';
      Line1 := Format('Score %d   -   wave %d', [World.Score, World.Wave.Number]);
      Line2 := 'Enter or F2 to launch again';
    end;
  end;
  Box := MakeRectangle(View.Area.Left + Units(View, 232), View.Area.Top + Units(View, 250), Units(View, 560),
    Units(View, 230));
  FillSmoothRoundedRectangle(Canvas, Box, Units(View, 14), CardGround);
  DrawSmoothRoundedRectangleOutline(Canvas, Box, Units(View, 14), 1.5, WithAlpha(ShipColor, 200));
  DrawGlowingText(Canvas, FaceOfHeight(Units(View, 52), True), Title, MakeRectangle(Box.Left, Box.Top + Units(View, 26),
    RectangleWidth(Box), Units(View, 64)), AlignTextCenter, $FFFFFFFF, ShipColor);
  DrawTextInBox(Canvas, FaceOfHeight(Units(View, 20), False), Line1, MakeRectangle(Box.Left, Box.Top + Units(View, 108),
    RectangleWidth(Box), Units(View, 28)), AlignTextCenter, FigureColor);
  DrawTextInBox(Canvas, FaceOfHeight(Units(View, 17), False), Line2, MakeRectangle(Box.Left, Box.Top + Units(View, 146),
    RectangleWidth(Box), Units(View, 26)), AlignTextCenter, DimColor);
  if Best > 0 then
    DrawTextInBox(Canvas, FaceOfHeight(Units(View, 15), True), Format('BEST %d', [Best]), MakeRectangle(Box.Left,
      Box.Top + Units(View, 186), RectangleWidth(Box), Units(View, 24)), AlignTextCenter, $FFFFE45C);
end;

procedure PaintOverlay(const Canvas: TCanvas; const View: TFieldView; World: TShardWorld; Card: TOverlayCard;
  Best: Int64);
var
  Banner: string;
  Alpha: Double;
  Spare: LongInt;
begin
  if World <> nil then
  begin
    DrawGlowingText(Canvas, FaceOfHeight(Units(View, 30), True), IntToStr(World.Score),
      MakeRectangle(View.Area.Left + Units(View, 18), View.Area.Top + Units(View, 10), Units(View, 300),
      Units(View, 36)), AlignTextLeft, FigureColor, ShipColor);
    DrawTextInBox(Canvas, FaceOfHeight(Units(View, 16), True), Format('WAVE %d', [World.Wave.Number]),
      MakeRectangle(View.Area.Left, View.Area.Top + Units(View, 14), RectangleWidth(View.Area), Units(View, 22)),
      AlignTextCenter, DimColor);
    Spare := World.Ships;
    if World.Ship.Alive then
      Dec(Spare);
    PaintSpareShips(Canvas, View, Spare);
    PaintEnergy(Canvas, View, World);
    PaintPowers(Canvas, View, World);
    { The wave's banner while the field takes a breath, and a moment
      into the new wave. }
    Banner := '';
    if World.Breath > 0 then
    begin
      Banner := Format('WAVE %d', [World.Wave.Number + 1]);
      if (World.Wave.Number + 1) mod 5 = 0 then
        Banner := Banner + ' - STORM';
      Alpha := 1;
      if World.Breath > WaveBreathSeconds - 0.4 then
        Alpha := (WaveBreathSeconds - World.Breath) / 0.4;
      if (Card = OverlayNone) and not World.Over then
        DrawGlowingText(Canvas, FaceOfHeight(Units(View, 44), True), Banner, MakeRectangle(View.Area.Left,
          View.Area.Top + Units(View, 300), RectangleWidth(View.Area), Units(View, 60)), AlignTextCenter,
          FadeColor($FFFFFFFF, Round(255 * Alpha)), FadeColor(ShipColor, Round(255 * Alpha)));
    end;
  end;
  if Card <> OverlayNone then
    PaintCard(Canvas, View, World, Card, Best);
end;

end.
