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
  The wallpaper's drawn design (Desktop.Wallpaper's style "design").

  A sky darkening upwards, a faint glow high on the right, and three
  bands of rolling hills (or water) along the bottom, each a translucent
  shape over the ones behind it, all anti-aliased. The colours are the
  theme's (WallpaperTop, WallpaperBottom, WallpaperGlow and the three
  WallpaperWave colours): Classic's is a night sea under a pale moon,
  Sunrise's soft blue-violet hills under a golden dawn.
}
unit Desktop.WallpaperDesign;

{$mode objfpc}

interface

uses
  Drawing.Canvas;

{ Draws the design over Width x Height pixels of Canvas. }
procedure DrawWallpaperDesign(const Canvas: TCanvas; Width, Height: LongInt);

implementation

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Rasterizer,
  Drawing.SmoothShapes,
  Windowing.Theme;

const
  { The halo around the glow: this fraction of the glow's alpha. }
  HaloShare = 12;
  HaloShareOf = 56;
  { Points along each wave's crest. }
  WaveSteps = 96;

type
  TWave = record
    { Where its crest runs, as fractions of the height, how far it rises
      and falls, how many crests fit across, and where they start. }
    Level: Double;
    Swell: Double;
    Crests: Double;
    Phase: Double;
  end;

const
  { Far to near. }
  Waves: array[0..2] of TWave = (
    (Level: 0.70; Swell: 0.035; Crests: 1.3; Phase: 0.6),
    (Level: 0.79; Swell: 0.030; Crests: 2.1; Phase: 2.2),
    (Level: 0.88; Swell: 0.022; Crests: 2.9; Phase: 4.0));

function WaveColor(Index: LongInt): TColor;
begin
  case Index of
    0: Result := Theme.WallpaperWaveFar;
    1: Result := Theme.WallpaperWaveMiddle;
  else
    Result := Theme.WallpaperWaveNear;
  end;
end;

procedure DrawWave(const Canvas: TCanvas; const Wave: TWave; Color: TColor; Width, Height: LongInt);
var
  Points: array[0..WaveSteps + 2] of TPrecisePoint;
  Step: LongInt;
  X: Double;
  Angle: Double;
begin
  for Step := 0 to WaveSteps do
  begin
    X := Width * Step / WaveSteps;
    Angle := Wave.Phase + 2 * Pi * Wave.Crests * Step / WaveSteps;
    Points[Step] := PrecisePoint(X, Height * (Wave.Level + Wave.Swell * Sin(Angle)));
  end;
  Points[WaveSteps + 1] := PrecisePoint(Width, Height);
  Points[WaveSteps + 2] := PrecisePoint(0, Height);
  FillSmoothPolygon(Canvas, Points, Color);
end;

procedure DrawMoon(const Canvas: TCanvas; Width, Height: LongInt);
var
  Diameter: LongInt;
  CenterX: LongInt;
  CenterY: LongInt;
begin
  Diameter := Height div 6;
  CenterX := Width - Width div 5;
  CenterY := Height div 8 + Diameter div 2;
  { A soft halo, then the moon over it. }
  FillSmoothEllipse(Canvas, MakeRectangle(CenterX - Diameter, CenterY - Diameter, 2 * Diameter, 2 * Diameter),
    WithAlpha(Theme.WallpaperGlow, AlphaOf(Theme.WallpaperGlow) * HaloShare div HaloShareOf));
  FillSmoothEllipse(Canvas, MakeRectangle(CenterX - Diameter div 2, CenterY - Diameter div 2, Diameter, Diameter),
    Theme.WallpaperGlow);
end;

procedure DrawWallpaperDesign(const Canvas: TCanvas; Width, Height: LongInt);
var
  Index: LongInt;
begin
  FillVerticalGradient(Canvas, MakeRectangle(0, 0, Width, Height), Theme.WallpaperTop, Theme.WallpaperBottom);
  DrawMoon(Canvas, Width, Height);
  for Index := 0 to High(Waves) do
    DrawWave(Canvas, Waves[Index], WaveColor(Index), Width, Height);
end;

end.
