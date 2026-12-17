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
  Painting Shardfield: the field fitted into the control (its shape
  kept, dark bands beside or above it), everything on it drawn as
  glowing lines - each outline three times, wide and faint, narrower,
  then a thin bright core - over a backdrop of deep blue with a faint
  survey grid, a haze of colour and stars, which is drawn once for a
  size and copied each frame. A thing near an edge is drawn on the
  other side too, so it slides off one edge and onto the other. The
  view shakes when something big blows up. The figures and cards over
  the field are Shardfield.Overlay's.
}
unit Shardfield.Scene;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors,
  Drawing.Rectangles,
  Drawing.Canvas,
  Drawing.Surfaces,
  Drawing.Rasterizer,
  Shardfield.Vectors,
  Shardfield.Entities,
  Shardfield.World;

type
  { Field units to pixels. }
  TFieldView = record
    Scale: Double;
    Left: Double;
    Top: Double;
    Area: TRectangle;
  end;

  TShardScene = class
  private
    FBackdrop: TSurface;
    FHasBackdrop: Boolean;
    FWidth: LongInt;
    FHeight: LongInt;
    FView: TFieldView;
    procedure Prepare(Width, Height: LongInt);
    procedure PaintBackdrop(const Canvas: TCanvas);
    procedure PaintRocks(const Canvas: TCanvas; World: TShardWorld);
    procedure PaintShip(const Canvas: TCanvas; World: TShardWorld);
    procedure PaintHunters(const Canvas: TCanvas; World: TShardWorld);
    procedure PaintShots(const Canvas: TCanvas; World: TShardWorld);
    procedure PaintPickups(const Canvas: TCanvas; World: TShardWorld);
    procedure PaintParticles(const Canvas: TCanvas; World: TShardWorld);
  public
    destructor Destroy; override;
    { The backdrop and, with World, what is on the field. }
    procedure Paint(const Canvas: TCanvas; Width, Height: LongInt; World: TShardWorld);
    procedure Invalidate;
    property View: TFieldView read FView;
  end;

function ViewPoint(const View: TFieldView; const Point: TVector): TPrecisePoint;
{ An outline glowing: drawn wide and faint, narrower, then a thin bright
  core (Strength, 0 to 1, fades all of it). }
procedure GlowPolygon(const Canvas: TCanvas; const View: TFieldView; const Points: array of TPrecisePoint;
  Color: TColor; Strength: Double);
{ A line Width pixels wide glowing the same way. }
procedure GlowLine(const Canvas: TCanvas; const From, Towards: TPrecisePoint; Width: Double; Color: TColor;
  Strength: Double);

implementation

uses
  Math,
  Drawing.Regions,
  Drawing.SmoothShapes,
  Drawing.SmoothLines,
  Drawing.SmoothStrokes,
  Shardfield.Shapes,
  Shardfield.Particles;

const
  SpaceTop = $FF070A1C;
  SpaceBottom = $FF0D1236;
  MarginColor = $FF03040A;
  GridColor = $10A0B8FF;
  StarCount = 260;

function ViewPoint(const View: TFieldView; const Point: TVector): TPrecisePoint;
begin
  Result.X := View.Left + Point.X * View.Scale;
  Result.Y := View.Top + Point.Y * View.Scale;
end;

function Whiter(Color: TColor): TColor;
begin
  Result := MixColors(Color, $FFFFFFFF, 110);
end;

function Faded(Color: TColor; Alpha: Double): TColor;
begin
  if Alpha < 0 then
    Alpha := 0;
  if Alpha > 1 then
    Alpha := 1;
  Result := FadeColor(Color, Round(255 * Alpha));
end;

procedure GlowPolygon(const Canvas: TCanvas; const View: TFieldView; const Points: array of TPrecisePoint;
  Color: TColor; Strength: Double);
var
  Width: Double;
begin
  Width := View.Scale;
  if Width < 0.6 then
    Width := 0.6;
  DrawSmoothPolygonOutline(Canvas, Points, 7 * Width, Faded(Color, 0.13 * Strength));
  DrawSmoothPolygonOutline(Canvas, Points, 3.2 * Width, Faded(Color, 0.35 * Strength));
  DrawSmoothPolygonOutline(Canvas, Points, 1.3 * Width, Faded(Whiter(Color), Strength));
end;

procedure GlowLine(const Canvas: TCanvas; const From, Towards: TPrecisePoint; Width: Double; Color: TColor;
  Strength: Double);
begin
  DrawSmoothRoundLine(Canvas, From.X, From.Y, Towards.X, Towards.Y, Width * 4, Faded(Color, 0.18 * Strength));
  DrawSmoothRoundLine(Canvas, From.X, From.Y, Towards.X, Towards.Y, Width, Faded(Whiter(Color), Strength));
end;

destructor TShardScene.Destroy;
begin
  Invalidate;
  inherited Destroy;
end;

procedure TShardScene.Invalidate;
begin
  if FHasBackdrop then
    FreeSurface(FBackdrop);
  FHasBackdrop := False;
  FWidth := 0;
end;

procedure TShardScene.PaintBackdrop(const Canvas: TCanvas);
var
  Random: TRandom;
  Index: LongInt;
  X: Double;
  Y: Double;
  Point: TPrecisePoint;
  Size: Double;
  Brightness: Byte;
  Haze: TRectangle;
  Line: Double;
  Tint: TColor;
begin
  FillRectangle(Canvas, MakeRectangle(0, 0, FWidth, FHeight), MarginColor);
  FillVerticalGradient(Canvas, FView.Area, SpaceTop, SpaceBottom);
  SeedRandom(Random, 20261216);
  { Haze: a few soft clouds of colour, ring over ring. }
  for Index := 0 to 4 do
  begin
    X := RandomBetween(Random, 0, FieldWidth);
    Y := RandomBetween(Random, 0, FieldHeight);
    Size := RandomBetween(Random, 120, 260) * FView.Scale;
    if Odd(Index) then
      Tint := $FF6A3FD0
    else
      Tint := $FF2A6FD8;
    Point := ViewPoint(FView, Vector(X, Y));
    while Size > 8 do
    begin
      Haze := MakeRectangle(Round(Point.X - Size), Round(Point.Y - Size * 0.7), Round(2 * Size), Round(1.4 * Size));
      FillSmoothEllipse(Canvas, Haze, WithAlpha(Tint, 5));
      Size := Size * 0.8;
    end;
  end;
  { The survey grid. }
  Line := 0;
  while Line <= FieldWidth do
  begin
    DrawVerticalLine(Canvas, Round(FView.Left + Line * FView.Scale), FView.Area.Top, FView.Area.Bottom, GridColor);
    Line := Line + 64;
  end;
  Line := 0;
  while Line <= FieldHeight do
  begin
    DrawHorizontalLine(Canvas, FView.Area.Left, FView.Area.Right, Round(FView.Top + Line * FView.Scale), GridColor);
    Line := Line + 64;
  end;
  for Index := 1 to StarCount do
  begin
    Point := ViewPoint(FView, Vector(RandomBetween(Random, 0, FieldWidth), RandomBetween(Random, 0, FieldHeight)));
    Brightness := 60 + RandomBelow(Random, 170);
    Size := RandomBetween(Random, 0.6, 1.8) * FView.Scale;
    if Size < 1 then
      DrawPixel(Canvas, Round(Point.X), Round(Point.Y), ArgbColor(Brightness, 220, 230, 255))
    else
      DrawSmoothDot(Canvas, Point.X, Point.Y, Size, ArgbColor(Brightness, 220, 230, 255));
  end;
end;

procedure TShardScene.Prepare(Width, Height: LongInt);
var
  Canvas: TCanvas;
  FieldPixelsWide: LongInt;
  FieldPixelsHigh: LongInt;
begin
  if FHasBackdrop and (Width = FWidth) and (Height = FHeight) then
    Exit;
  Invalidate;
  FWidth := Width;
  FHeight := Height;
  FView.Scale := Min(Width / FieldWidth, Height / FieldHeight);
  FieldPixelsWide := Round(FieldWidth * FView.Scale);
  FieldPixelsHigh := Round(FieldHeight * FView.Scale);
  FView.Left := (Width - FieldPixelsWide) div 2;
  FView.Top := (Height - FieldPixelsHigh) div 2;
  FView.Area := MakeRectangle(Round(FView.Left), Round(FView.Top), FieldPixelsWide, FieldPixelsHigh);
  FHasBackdrop := CreateSurface(FBackdrop, Width, Height, MarginColor);
  if FHasBackdrop then
  begin
    BeginCanvas(Canvas, FBackdrop);
    PaintBackdrop(Canvas);
  end;
end;

{ The copies of something Reach across at Position that show: itself,
  and its images across each edge it is near. }
function Copies(const Position: TVector; Reach: Double; out Offsets: array of TVector): LongInt;
var
  Across: array[0..2] of Double;
  Down: array[0..2] of Double;
  AcrossCount: LongInt;
  DownCount: LongInt;
  I: LongInt;
  J: LongInt;
begin
  Across[0] := 0;
  AcrossCount := 1;
  if Position.X < Reach then
  begin
    Across[AcrossCount] := FieldWidth;
    Inc(AcrossCount);
  end
  else if Position.X > FieldWidth - Reach then
  begin
    Across[AcrossCount] := -FieldWidth;
    Inc(AcrossCount);
  end;
  Down[0] := 0;
  DownCount := 1;
  if Position.Y < Reach then
  begin
    Down[DownCount] := FieldHeight;
    Inc(DownCount);
  end
  else if Position.Y > FieldHeight - Reach then
  begin
    Down[DownCount] := -FieldHeight;
    Inc(DownCount);
  end;
  Result := 0;
  for I := 0 to AcrossCount - 1 do
    for J := 0 to DownCount - 1 do
    begin
      Offsets[Result] := Vector(Across[I], Down[J]);
      Inc(Result);
    end;
end;

procedure TShardScene.PaintRocks(const Canvas: TCanvas; World: TShardWorld);
var
  Index: LongInt;
  Copy: LongInt;
  CopyCount: LongInt;
  Offsets: array[0..3] of TVector;
  Rock: TRock;
  Points: array[0..MaximumRockPoints - 1] of TPrecisePoint;
  Point: LongInt;
  Color: TColor;
  Moved: TRock;
  Centre: TPrecisePoint;
  Bolt: LongInt;
begin
  for Index := 0 to World.RockCount - 1 do
  begin
    Rock := World.Rocks[Index];
    Color := RockColors[Rock.Kind];
    if Rock.Flash > 0 then
      Color := $FFFFFFFF;
    CopyCount := Copies(Rock.Position, Rock.Radius * 1.2, Offsets);
    for Copy := 0 to CopyCount - 1 do
    begin
      Moved := Rock;
      Moved.Position := AddVectors(Rock.Position, Offsets[Copy]);
      for Point := 0 to Rock.PointCount - 1 do
        Points[Point] := ViewPoint(FView, RockPoint(Moved, Point));
      FillSmoothPolygon(Canvas, Slice(Points, Rock.PointCount), WithAlpha(Color, 22));
      GlowPolygon(Canvas, FView, Slice(Points, Rock.PointCount), Color, 1);
      if Rock.Kind = RockIron then
      begin
        { Iron: rivets, one fewer for each hit taken. }
        for Bolt := 0 to Rock.Hits - 1 do
        begin
          Centre := ViewPoint(FView, AddVectors(Moved.Position,
            ScaleVector(Heading(Rock.Angle + Bolt * 2 * Pi / 3), Rock.Radius * 0.45)));
          DrawSmoothDot(Canvas, Centre.X, Centre.Y, 3.2 * FView.Scale, Faded(Whiter(Color), 0.9));
        end;
      end
      else if Rock.Kind = RockCrystal then
      begin
        { Crystal: facets from the heart to every other spike. }
        Centre := ViewPoint(FView, Moved.Position);
        Point := 0;
        while Point < Rock.PointCount do
        begin
          DrawSmoothLine(Canvas, Centre.X, Centre.Y, Points[Point].X, Points[Point].Y, 0.8 * FView.Scale,
            WithAlpha(Color, 70));
          Inc(Point, 2);
        end;
      end;
    end;
  end;
end;

procedure TShardScene.PaintShip(const Canvas: TCanvas; World: TShardWorld);
var
  Ship: TShip;
  Points: array[0..ShipPointCount - 1] of TPrecisePoint;
  Cockpit: array[0..2] of TPrecisePoint;
  Index: LongInt;
  Copy: LongInt;
  CopyCount: LongInt;
  Offsets: array[0..3] of TVector;
  Centre: TVector;
  Pixel: TPrecisePoint;
  Radius: Double;
  Flame: array[0..2] of TPrecisePoint;
  Flicker: Double;
begin
  Ship := World.Ship;
  if not Ship.Alive then
    Exit;
  { Safe after coming back: blinking. }
  if (Ship.Safe > 0) and (Trunc(Ship.Safe * 8) mod 2 = 1) then
    Exit;
  CopyCount := Copies(Ship.Position, ShieldRadius + 4, Offsets);
  for Copy := 0 to CopyCount - 1 do
  begin
    Centre := AddVectors(Ship.Position, Offsets[Copy]);
    for Index := 0 to ShipPointCount - 1 do
      Points[Index] := ViewPoint(FView, PlacePoint(ShipOutline[Index], Centre, Ship.Angle));
    for Index := 0 to 2 do
      Cockpit[Index] := ViewPoint(FView, PlacePoint(CockpitOutline[Index], Centre, Ship.Angle));
    if Ship.Thrusting then
    begin
      Flicker := 14 + 9 * Frac(World.Elapsed * 13.7);
      Flame[0] := ViewPoint(FView, PlacePoint(Vector(-4, 8), Centre, Ship.Angle));
      Flame[1] := ViewPoint(FView, PlacePoint(Vector(0, 8 + Flicker), Centre, Ship.Angle));
      Flame[2] := ViewPoint(FView, PlacePoint(Vector(4, 8), Centre, Ship.Angle));
      FillSmoothPolygon(Canvas, Flame, WithAlpha(FlameColor, 120));
      GlowPolygon(Canvas, FView, Flame, FlameColor, 0.8);
    end;
    FillSmoothPolygon(Canvas, Points, WithAlpha(ShipColor, 40));
    GlowPolygon(Canvas, FView, Points, ShipColor, 1);
    FillSmoothPolygon(Canvas, Cockpit, WithAlpha($FFFFFFFF, 170));
    if Ship.Shielded then
    begin
      Pixel := ViewPoint(FView, Centre);
      Radius := ShieldRadius * FView.Scale;
      FillSmoothEllipse(Canvas, MakeRectangle(Round(Pixel.X - Radius), Round(Pixel.Y - Radius), Round(2 * Radius),
        Round(2 * Radius)), Faded(ShieldColor, 0.12 + 0.1 * Ship.Energy));
      DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(Pixel.X - Radius), Round(Pixel.Y - Radius),
        Round(2 * Radius), Round(2 * Radius)), 2.2 * FView.Scale, Faded(Whiter(ShieldColor), 0.5 + 0.5 * Ship.Energy));
    end;
  end;
end;

procedure TShardScene.PaintHunters(const Canvas: TCanvas; World: TShardWorld);
var
  Index: LongInt;
  Hunter: THunter;
  Ring: array[0..5] of TPrecisePoint;
  Corner: LongInt;
  Copy: LongInt;
  CopyCount: LongInt;
  Offsets: array[0..3] of TVector;
  Centre: TVector;
  Middle: TPrecisePoint;
  Spoke: TPrecisePoint;
  Color: TColor;
begin
  for Index := 0 to World.HunterCount - 1 do
  begin
    Hunter := World.Hunters[Index];
    Color := HunterColor;
    if Hunter.Flash > 0 then
      Color := $FFFFFFFF;
    CopyCount := Copies(Hunter.Position, HunterRadius * 1.3, Offsets);
    for Copy := 0 to CopyCount - 1 do
    begin
      Centre := AddVectors(Hunter.Position, Offsets[Copy]);
      for Corner := 0 to 5 do
        Ring[Corner] := ViewPoint(FView, AddVectors(Centre, ScaleVector(Heading(-Hunter.Spin * 0.3 +
          Corner * Pi / 3), HunterRadius)));
      FillSmoothPolygon(Canvas, Ring, WithAlpha(Color, 30));
      GlowPolygon(Canvas, FView, Ring, Color, 1);
      Middle := ViewPoint(FView, Centre);
      for Corner := 0 to 2 do
      begin
        Spoke := ViewPoint(FView, AddVectors(Centre, ScaleVector(Heading(Hunter.Spin + Corner * 2 * Pi / 3),
          HunterRadius * 0.75)));
        GlowLine(Canvas, Middle, Spoke, 1.4 * FView.Scale, Color, 0.9);
      end;
      DrawSmoothDot(Canvas, Middle.X, Middle.Y, 5 * FView.Scale, HostileShotColor);
    end;
  end;
end;

procedure TShardScene.PaintShots(const Canvas: TCanvas; World: TShardWorld);
var
  Index: LongInt;
  Shot: TShot;
  Head: TPrecisePoint;
  Tail: TPrecisePoint;
  Speed: Double;
begin
  for Index := 0 to World.ShotCount - 1 do
  begin
    Shot := World.Shots[Index];
    Head := ViewPoint(FView, Shot.Position);
    if Shot.Hostile then
    begin
      DrawSmoothDot(Canvas, Head.X, Head.Y, 9 * FView.Scale, WithAlpha(HostileShotColor, 70));
      DrawSmoothDot(Canvas, Head.X, Head.Y, 4 * FView.Scale, Whiter(HostileShotColor));
      Continue;
    end;
    Speed := VectorLength(Shot.Velocity);
    if Speed <= 0 then
      Continue;
    Tail := ViewPoint(FView, SubtractVectors(Shot.Position, ScaleVector(Shot.Velocity, 11 / Speed)));
    { A shot that just wrapped would streak across the field. }
    if Abs(Tail.X - Head.X) + Abs(Tail.Y - Head.Y) > 30 * FView.Scale then
      Tail := Head;
    GlowLine(Canvas, Tail, Head, 1.8 * FView.Scale, ShipColor, 1);
  end;
end;

procedure TShardScene.PaintPickups(const Canvas: TCanvas; World: TShardWorld);
var
  Index: LongInt;
  Pickup: TPickup;
  Points: array[0..3] of TPrecisePoint;
  Corner: LongInt;
  Pulse: Double;
  Color: TColor;
  Centre: TPrecisePoint;
  Size: Double;
begin
  for Index := 0 to World.PickupCount - 1 do
  begin
    Pickup := World.Pickups[Index];
    { Blinking in its last seconds. }
    if (Pickup.Life < 3) and (Trunc(Pickup.Life * 6) mod 2 = 1) then
      Continue;
    Color := PickupColors[Pickup.Kind];
    Pulse := 1 + 0.15 * Sin(World.Elapsed * 6 + Index);
    for Corner := 0 to 3 do
      Points[Corner] := ViewPoint(FView, AddVectors(Pickup.Position, ScaleVector(Heading(Corner * Pi / 2 +
        World.Elapsed * 1.5), PickupRadius * Pulse)));
    FillSmoothPolygon(Canvas, Points, WithAlpha(Color, 50));
    GlowPolygon(Canvas, FView, Points, Color, 1);
    Centre := ViewPoint(FView, Pickup.Position);
    Size := 4 * FView.Scale;
    case Pickup.Kind of
      PickupSpread:
        for Corner := -1 to 1 do
          DrawSmoothRoundLine(Canvas, Centre.X, Centre.Y + Size, Centre.X + Corner * Size, Centre.Y - Size,
            1.2 * FView.Scale, Whiter(Color));
      PickupRapid:
        for Corner := -1 to 1 do
          DrawSmoothRoundLine(Canvas, Centre.X + Corner * Size * 0.8, Centre.Y + Size, Centre.X + Corner * Size * 0.8,
            Centre.Y - Size, 1.2 * FView.Scale, Whiter(Color));
      PickupEnergy:
        DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(Centre.X - Size), Round(Centre.Y - Size),
          Round(2 * Size), Round(2 * Size)), 1.4 * FView.Scale, Whiter(Color));
    else
      begin
        DrawSmoothRoundLine(Canvas, Centre.X - Size, Centre.Y, Centre.X + Size, Centre.Y, 1.6 * FView.Scale,
          Whiter(Color));
        DrawSmoothRoundLine(Canvas, Centre.X, Centre.Y - Size, Centre.X, Centre.Y + Size, 1.6 * FView.Scale,
          Whiter(Color));
      end;
    end;
  end;
end;

procedure TShardScene.PaintParticles(const Canvas: TCanvas; World: TShardWorld);
var
  Index: LongInt;
  Particle: TParticle;
  Strength: Double;
  Head: TPrecisePoint;
  Tail: TPrecisePoint;
  Half: TVector;
  Radius: Double;
  Color: TColor;
begin
  for Index := 0 to World.Particles.Count - 1 do
  begin
    Particle := World.Particles.Items[Index];
    Strength := ParticleStrength(Particle);
    Color := Faded(Particle.Color, Strength);
    case Particle.Kind of
      ParticleSpark:
        begin
          Head := ViewPoint(FView, Particle.Position);
          Tail := ViewPoint(FView, SubtractVectors(Particle.Position, ScaleVector(Particle.Velocity, 0.025)));
          if Abs(Tail.X - Head.X) + Abs(Tail.Y - Head.Y) > 40 * FView.Scale then
            Tail := Head;
          DrawSmoothLine(Canvas, Tail.X, Tail.Y, Head.X, Head.Y, 1.4 * FView.Scale, Color);
        end;
      ParticleShard:
        begin
          Half := ScaleVector(Heading(Particle.Angle), Particle.Size);
          Head := ViewPoint(FView, AddVectors(Particle.Position, Half));
          Tail := ViewPoint(FView, SubtractVectors(Particle.Position, Half));
          GlowLine(Canvas, Tail, Head, 1.2 * FView.Scale, Particle.Color, Strength);
        end;
    else
      begin
        Head := ViewPoint(FView, Particle.Position);
        Radius := Particle.Size * (1 - Strength * Strength) * FView.Scale + 2;
        DrawSmoothEllipseOutline(Canvas, MakeRectangle(Round(Head.X - Radius), Round(Head.Y - Radius),
          Round(2 * Radius), Round(2 * Radius)), 2 * FView.Scale * Strength + 0.5, Color);
      end;
    end;
  end;
end;

procedure TShardScene.Paint(const Canvas: TCanvas; Width, Height: LongInt; World: TShardWorld);
var
  Field: TCanvas;
  Shaken: TFieldView;
  Steady: TFieldView;
begin
  if (Width < 8) or (Height < 8) then
    Exit;
  Prepare(Width, Height);
  if FHasBackdrop then
    DrawSurface(Canvas, FBackdrop, MakeRectangle(0, 0, Width, Height), 0, 0, False, 255)
  else
    FillRectangle(Canvas, MakeRectangle(0, 0, Width, Height), SpaceTop);
  if World = nil then
    Exit;
  { Clipped to the field; its own copy of the clip. }
  Field := Canvas;
  CopyRegion(Canvas.Clip, Field.Clip);
  NarrowCanvasClip(Field, FView.Area);
  Steady := FView;
  Shaken := FView;
  if World.Shake > 0 then
  begin
    Shaken.Left := Shaken.Left + Sin(World.Elapsed * 73) * World.Shake * 6 * FView.Scale;
    Shaken.Top := Shaken.Top + Cos(World.Elapsed * 61) * World.Shake * 6 * FView.Scale;
  end;
  FView := Shaken;
  try
    PaintParticles(Field, World);
    PaintRocks(Field, World);
    PaintPickups(Field, World);
    PaintHunters(Field, World);
    PaintShots(Field, World);
    PaintShip(Field, World);
  finally
    FView := Steady;
  end;
end;

end.
