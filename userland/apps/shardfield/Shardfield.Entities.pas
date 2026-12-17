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
  What moves on Shardfield's field, and the numbers that make each kind
  what it is.

  Rocks come in three kinds and three sizes (3 the largest):
    stone    amber, breaks in two, worth 20, 50 or 100 by size
    crystal  magenta, breaks in three faster pieces, worth twice a
             stone's, and sometimes leaves a pickup
    iron     steel blue, slow, takes as many hits as its size, breaks
             in two, worth one and a half times a stone's
  The hunter is a drone that comes after the ship in later waves,
  keeping its distance and firing at it. Pickups drift for a while:
  a spread of three shots, rapid fire, a full energy cell, a spare ship.

  A rock's outline is a ring of points at its own radii (the jagged
  edge), made from its seed when it is made (Shardfield.Shapes).
}
unit Shardfield.Entities;

{$mode objfpc}
{$H+}

interface

uses
  Shardfield.Vectors;

const
  MaximumRockPoints = 14;

  ShipRadius = 14.0;
  ShipTurnSpeed = 4.4;
  ShipThrust = 360.0;
  ShipDrag = 0.45;
  ShipTopSpeed = 520.0;
  ShotSpeed = 660.0;
  ShotLife = 0.95;
  ShotRadius = 2.5;
  FireInterval = 0.2;
  RapidFireInterval = 0.085;
  SpreadAngle = 0.17;
  MaximumShots = 6;
  MaximumRapidShots = 12;

  { Energy is 0 to 1; the shield spends it, rest brings it back. }
  ShieldDrainPerSecond = 0.32;
  ShieldHitCost = 0.12;
  EnergyRechargePerSecond = 0.085;
  RechargeDelay = 0.7;
  ShieldRadius = 24.0;

  PowerSeconds = 12.0;
  PickupLife = 10.0;
  PickupRadius = 12.0;

  HunterRadius = 17.0;
  HunterTopSpeed = 135.0;
  HunterAcceleration = 120.0;
  HunterKeepAway = 210.0;
  HunterFireInterval = 1.9;
  HunterShotSpeed = 300.0;
  HunterShotLife = 2.2;
  HunterHits = 3;
  HunterScore = 500;

  RespawnSeconds = 2.0;
  SafeSeconds = 2.5;
  SafeRadius = 150.0;
  ExtraShipEvery = 10000;
  StartingShips = 3;

type
  TRockKind = (RockStone, RockCrystal, RockIron);
  TRockSize = 1..3;
  TPickupKind = (PickupSpread, PickupRapid, PickupEnergy, PickupShip);

  TRock = record
    Kind: TRockKind;
    Size: TRockSize;
    Position: TVector;
    Velocity: TVector;
    Angle: Double;
    Spin: Double;
    Radius: Double;
    Hits: LongInt;
    { Seconds of the flash after a hit that did not break it. }
    Flash: Double;
    PointCount: LongInt;
    Radii: array[0..MaximumRockPoints - 1] of Double;
  end;

  TShot = record
    Position: TVector;
    Velocity: TVector;
    Life: Double;
    { Fired by the hunter (it hurts the ship), not the ship. }
    Hostile: Boolean;
  end;

  TShip = record
    Position: TVector;
    Velocity: TVector;
    Angle: Double;
    Alive: Boolean;
    Thrusting: Boolean;
    Shielded: Boolean;
    Energy: Double;
    { Seconds since the shield was last up (recharging waits). }
    SinceShield: Double;
    { Seconds of safety left after coming back. }
    Safe: Double;
    { Seconds until it comes back after being lost. }
    Respawn: Double;
    FireWait: Double;
    SpreadLeft: Double;
    RapidLeft: Double;
  end;

  THunter = record
    Position: TVector;
    Velocity: TVector;
    Spin: Double;
    Hits: LongInt;
    FireWait: Double;
    Flash: Double;
  end;

  TPickup = record
    Kind: TPickupKind;
    Position: TVector;
    Velocity: TVector;
    Life: Double;
  end;

const
  RockRadii: array[TRockSize] of Double = (15.0, 29.0, 50.0);
  RockBaseScores: array[TRockSize] of LongInt = (100, 50, 20);
  { Speed range by size, before the wave's factor. }
  RockSlowest: array[TRockSize] of Double = (95.0, 65.0, 38.0);
  RockFastest: array[TRockSize] of Double = (150.0, 105.0, 68.0);
  RockSpeedFactors: array[TRockKind] of Double = (1.0, 1.25, 0.65);
  RockPieces: array[TRockKind] of LongInt = (2, 3, 2);
  PickupNames: array[TPickupKind] of string = ('spread', 'rapid', 'energy', 'ship');

{ Points for breaking (not just hitting) a rock. }
function RockScore(Kind: TRockKind; Size: TRockSize): LongInt;
{ Hits a fresh rock takes. }
function RockHits(Kind: TRockKind; Size: TRockSize): LongInt;

implementation

function RockScore(Kind: TRockKind; Size: TRockSize): LongInt;
begin
  Result := RockBaseScores[Size];
  case Kind of
    RockCrystal: Result := Result * 2;
    RockIron: Result := Result * 3 div 2;
  end;
end;

function RockHits(Kind: TRockKind; Size: TRockSize): LongInt;
begin
  if Kind = RockIron then
    Result := Size
  else
    Result := 1;
end;

end.
