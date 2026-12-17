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
  ArcadeTest: Shardfield's field and game - wrapping and distances
  round the edges, the ship's turning, thrust, drag and top speed, the
  gun, rocks breaking by kind and size and their points, iron's hits,
  the shield's energy and bounces, losing a ship and the game, and the
  waves' plans.
}
unit ArcadeTest.Shardfield;

{$mode objfpc}
{$H+}

interface

procedure TestShardfield;

implementation

uses
  SysUtils,
  ArcadeTest.Checks,
  Shardfield.Vectors,
  Shardfield.Entities,
  Shardfield.Waves,
  Shardfield.World;

const
  Frame = 1 / 60;

procedure TestVectors;
var
  Point: TVector;
begin
  Point := WrapPosition(Vector(-10, FieldHeight + 5));
  CheckNear('wrapped off the left', Point.X, FieldWidth - 10, 1e-9);
  CheckNear('wrapped off the bottom', Point.Y, 5, 1e-9);
  Point := WrapPosition(Vector(3 * FieldWidth + 1, -2 * FieldHeight - 1));
  CheckNear('wrapped from far right', Point.X, 1, 1e-6);
  CheckNear('wrapped from far up', Point.Y, FieldHeight - 1, 1e-6);
  CheckNear('distance across the edge', WrappedDistance(Vector(5, 100), Vector(FieldWidth - 5, 100)), 10, 1e-9);
  CheckNear('distance across a corner', WrappedDistance(Vector(3, 4), Vector(FieldWidth, FieldHeight)), 5, 1e-9);
  CheckNear('distance within', WrappedDistance(Vector(100, 100), Vector(130, 140)), 50, 1e-9);
  Point := Heading(0);
  Check('heading 0 points up', (Abs(Point.X) < 1e-9) and (Abs(Point.Y + 1) < 1e-9));
  Point := Heading(Pi / 2);
  Check('heading a quarter turn points right', (Abs(Point.X - 1) < 1e-9) and (Abs(Point.Y) < 1e-9));
  CheckNear('speed limited', VectorLength(LimitSpeed(Vector(300, 400), 100)), 100, 1e-9);
  CheckNear('slow speed kept', VectorLength(LimitSpeed(Vector(30, 40), 100)), 50, 1e-9);
end;

procedure Run(World: TShardWorld; const Controls: TShardControls; Frames: LongInt);
var
  Index: LongInt;
begin
  for Index := 1 to Frames do
    World.Step(Controls, Frame);
end;

{ A world with the first wave's rocks taken away, the ship at the centre. }
function QuietWorld: TShardWorld;
begin
  Result := TShardWorld.Create(42);
  Run(Result, NoShardControls, Round(WaveBreathSeconds * 60) + 2);
  Result.WavesHeld := True;
  Result.ClearRocks;
  Result.TakeEvents;
end;

procedure TestShip;
var
  World: TShardWorld;
  Controls: TShardControls;
  Speed: Double;
begin
  World := QuietWorld;
  try
    Controls := NoShardControls;
    Controls.TurnRight := True;
    Run(World, Controls, 30);
    CheckNear('turned for half a second', World.Ship.Angle, ShipTurnSpeed * 0.5, 1e-6);
    World.SetShipPlace(Vector(500, 400), Vector(0, 0), 0);
    Controls := NoShardControls;
    Controls.Thrust := True;
    Run(World, Controls, 60);
    Check('thrust carries it up the screen', (World.Ship.Velocity.Y < -200) and
      (Abs(World.Ship.Velocity.X) < 1e-6));
    Run(World, Controls, 60 * 10);
    CheckNear('never past top speed', VectorLength(World.Ship.Velocity), ShipTopSpeed, 1);
    Speed := VectorLength(World.Ship.Velocity);
    Run(World, NoShardControls, 120);
    Check('the ship lived through it all', World.Ship.Alive);
    Check('drag slows it when the engine stops', VectorLength(World.Ship.Velocity) < Speed * 0.5);
    Check('and it is still on the field', (World.Ship.Position.X >= 0) and (World.Ship.Position.X < FieldWidth) and
      (World.Ship.Position.Y >= 0) and (World.Ship.Position.Y < FieldHeight));
    { The gun: held, at its pace, a few shots at a time. }
    World.ClearRocks;
    Controls := NoShardControls;
    Controls.Fire := True;
    World.Step(Controls, Frame);
    CheckNumber('fire shoots one', World.ShotCount, 1);
    Check('and says so', ShardFire in World.TakeEvents);
    Run(World, Controls, 5);
    CheckNumber('not again before the gun is ready', World.ShotCount, 1);
    Run(World, Controls, 60);
    Check('held, it fires at its pace, no more than the gun holds',
      (World.ShotCount >= 4) and (World.ShotCount <= MaximumShots));
    { Shield: no firing while it is up; energy drains, then recovers. }
    Run(World, NoShardControls, 120);
    Controls := NoShardControls;
    Controls.Shield := True;
    Controls.Fire := True;
    Run(World, Controls, 60);
    CheckNumber('the gun is silent behind the shield', World.ShotCount, 0);
    Check('the shield is up', World.Ship.Shielded);
    CheckNear('a second of shield spends its energy', World.Ship.Energy, 1 - ShieldDrainPerSecond, 0.02);
    Run(World, Controls, 60 * 4);
    Check('empty, the shield drops', not World.Ship.Shielded and (World.Ship.Energy = 0));
    Run(World, NoShardControls, 60 * 3);
    Check('down a while, energy comes back', World.Ship.Energy > 0.15);
  finally
    World.Free;
  end;
end;

procedure TestRocks;
var
  World: TShardWorld;
  Kind: TRockKind;
  Size: TRockSize;
  Score: Int64;
  Count: LongInt;
  Hits: LongInt;
begin
  CheckNumber('large stone', RockScore(RockStone, 3), 20);
  CheckNumber('small stone', RockScore(RockStone, 1), 100);
  CheckNumber('medium crystal', RockScore(RockCrystal, 2), 100);
  CheckNumber('small iron', RockScore(RockIron, 1), 150);
  CheckNumber('large iron takes three hits', RockHits(RockIron, 3), 3);
  CheckNumber('stone takes one', RockHits(RockStone, 3), 1);
  for Kind := Low(TRockKind) to High(TRockKind) do
    for Size := Low(TRockSize) to High(TRockSize) do
    begin
      World := QuietWorld;
      try
        World.SetShipPlace(Vector(100, 100), Vector(0, 0), 0);
        World.SetShipSafety(100);
        World.PlaceRock(Kind, Size, Vector(600, 400), Vector(0, 0));
        Score := World.Score;
        Hits := RockHits(Kind, Size);
        Count := 0;
        while (World.RockCount = 1) and (Count < Hits + 2) do
        begin
          World.PlaceShot(Vector(600 - World.Rocks[0].Radius - 1, 400), Vector(600, 0), False);
          Run(World, NoShardControls, 2);
          Inc(Count);
        end;
        CheckNumber(Format('kind %d size %d breaks after its hits', [Ord(Kind), Size]), Count, Hits);
        if Size = 1 then
          CheckNumber(Format('kind %d small leaves nothing', [Ord(Kind)]), World.RockCount, 0)
        else
          CheckNumber(Format('kind %d size %d breaks into its pieces', [Ord(Kind), Size]), World.RockCount,
            RockPieces[Kind]);
        CheckNumber(Format('kind %d size %d scores', [Ord(Kind), Size]), World.Score - Score, RockScore(Kind, Size));
        if World.RockCount > 0 then
          Check(Format('kind %d pieces are smaller', [Ord(Kind)]), World.Rocks[0].Size = Size - 1);
      finally
        World.Free;
      end;
    end;
  { A shot across the edge hits a rock on the other side. }
  World := QuietWorld;
  try
    World.SetShipSafety(100);
    World.PlaceRock(RockStone, 1, Vector(8, 300), Vector(0, 0));
    World.PlaceShot(Vector(FieldWidth - 6, 300), Vector(600, 0), False);
    Run(World, NoShardControls, 3);
    CheckNumber('a shot wraps round and hits', World.RockCount, 0);
  finally
    World.Free;
  end;
end;

procedure TestCollisions;
var
  World: TShardWorld;
  Controls: TShardControls;
  Ships: LongInt;
  Energy: Double;
  Events: TShardEvents;
begin
  { A rock on the ship: lost. }
  World := QuietWorld;
  try
    World.SetShipSafety(0);
    Ships := World.Ships;
    World.PlaceRock(RockStone, 3, AddVectors(World.Ship.Position, Vector(30, 0)), Vector(0, 0));
    World.Step(NoShardControls, Frame);
    Check('a rock on the ship loses it', not World.Ship.Alive);
    CheckNumber('one ship fewer', World.Ships, Ships - 1);
    Events := World.TakeEvents;
    Check('ship lost said', ShardShipLost in Events);
    Check('and the rock broke', ShardBreakLarge in Events);
    { It comes back when the centre is clear, safe for a while. }
    World.ClearRocks;
    Run(World, NoShardControls, Round(RespawnSeconds * 60) + 2);
    Check('the ship comes back', World.Ship.Alive and (World.Ship.Safe > 0));
  finally
    World.Free;
  end;
  { The shield turns a rock aside for energy. }
  World := QuietWorld;
  try
    World.SetShipSafety(0);
    Controls := NoShardControls;
    Controls.Shield := True;
    World.Step(Controls, Frame);
    Energy := World.Ship.Energy;
    World.PlaceRock(RockStone, 2, AddVectors(World.Ship.Position, Vector(55, 0)), Vector(-200, 0));
    Run(World, Controls, 10);
    Check('shielded, the ship lives', World.Ship.Alive);
    Check('the rock bounced away', World.Rocks[0].Velocity.X > 0);
    Check('the blow cost energy', World.Ship.Energy < Energy - ShieldHitCost * 0.9);
    Check('shield struck said', ShardShieldHit in World.TakeEvents);
  finally
    World.Free;
  end;
  { Safe after coming back: rocks pass through. }
  World := QuietWorld;
  try
    World.SetShipSafety(1);
    World.PlaceRock(RockStone, 3, World.Ship.Position, Vector(0, 0));
    World.Step(NoShardControls, Frame);
    Check('safe, a rock does no harm', World.Ship.Alive);
  finally
    World.Free;
  end;
  { Hostile shots: lost unshielded. }
  World := QuietWorld;
  try
    World.SetShipSafety(0);
    World.PlaceShot(AddVectors(World.Ship.Position, Vector(-20, 0)), Vector(300, 0), True);
    Run(World, NoShardControls, 4);
    Check('a hunter shot loses the ship', not World.Ship.Alive);
  finally
    World.Free;
  end;
  { The last ship lost ends the game. }
  World := QuietWorld;
  try
    while not World.Over do
    begin
      World.SetShipSafety(0);
      World.PlaceRock(RockStone, 1, World.Ship.Position, Vector(0, 0));
      World.Step(NoShardControls, Frame);
      World.ClearRocks;
      Run(World, NoShardControls, Round(RespawnSeconds * 60) + 2);
      if World.Elapsed > 60 then
        Break;
    end;
    Check('out of ships, the game is over', World.Over and (World.Ships = 0));
  finally
    World.Free;
  end;
  { A cleared wave brings the next after a breath. }
  World := QuietWorld;
  try
    World.WavesHeld := False;
    World.SetShipSafety(100);
    CheckNumber('wave 1 on', World.Wave.Number, 1);
    World.Step(NoShardControls, Frame);
    Check('no rocks: a breath', World.Breath > 0);
    Run(World, NoShardControls, Round(WaveBreathSeconds * 60) + 2);
    CheckNumber('then wave 2', World.Wave.Number, 2);
    CheckNumber('with its rocks', World.RockCount, PlanWave(2).RockCount);
  finally
    World.Free;
  end;
end;

procedure TestWaves;
var
  Plan: TWavePlan;
  Number: LongInt;
  Index: LongInt;
  Crystals: LongInt;
  Irons: LongInt;
  Faster: Boolean;
begin
  Plan := PlanWave(1);
  CheckNumber('wave 1: three rocks', Plan.RockCount, 3);
  Check('wave 1: all stone', (Plan.Kinds[0] = RockStone) and (Plan.Kinds[2] = RockStone));
  Check('wave 1: no hunter', Plan.HunterDelay = 0);
  CheckNumber('wave 1: large rocks', Plan.Size, 3);
  Plan := PlanWave(4);
  Crystals := 0;
  Irons := 0;
  for Index := 0 to Plan.RockCount - 1 do
    case Plan.Kinds[Index] of
      RockCrystal: Inc(Crystals);
      RockIron: Inc(Irons);
    end;
  CheckNumber('wave 4: crystals', Crystals, 2);
  CheckNumber('wave 4: iron', Irons, 1);
  Check('wave 4: a hunter comes', Plan.HunterDelay > 0);
  Plan := PlanWave(5);
  Check('wave 5 is a storm', Plan.Storm and (Plan.Size = 2) and (Plan.HunterDelay > 0));
  CheckNumber('a storm of middle rocks', Plan.RockCount, 8);
  Faster := True;
  for Number := 2 to 30 do
    if PlanWave(Number).SpeedFactor < PlanWave(Number - 1).SpeedFactor then
      Faster := False;
  Check('waves never slow down', Faster);
  CheckNear('speed capped', PlanWave(100).SpeedFactor, 2.2, 1e-9);
  CheckNumber('rocks capped', PlanWave(41).RockCount, 9);
  CheckNumber('storms capped', PlanWave(60).RockCount, MaximumWaveRocks);
end;

procedure TestShardfield;
begin
  TestVectors;
  TestShip;
  TestRocks;
  TestCollisions;
  TestWaves;
end;

end.
