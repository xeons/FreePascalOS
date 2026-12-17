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
  A game of Shardfield: the field and everything on it, advanced a fixed
  step at a time.

  Each step is given the controls as they are (TShardControls: turning,
  thrust, fire and shield held). The ship turns, pushes along its nose
  and drifts on, slowed a little by a drag so it can be brought round;
  fire held shoots at the gun's pace, a few shots at a time. The shield
  is held up with energy, which runs down while it is up and when
  something strikes it, and comes back slowly once it has been down a
  moment: while it is up rocks and shots glance off but the gun is
  silent. A ship lost comes back at the centre when it is clear there,
  safe for a moment; the game ends when none is left.

  Rocks break as Shardfield.Entities says; a wave cleared brings the next
  (Shardfield.Waves) after a short breath. Points, spare ships (one per
  ExtraShipEvery points) and what happened in a step for the sounds and
  the eye (Events, with where across the field each happened, for
  panning) are kept here. Collisions are circles on the wrapping field
  (Shardfield.World.Collisions.inc). Plain logic, tried on the host
  (tools/ArcadeTest).
}
unit Shardfield.World;

{$mode objfpc}
{$H+}

interface

uses
  Shardfield.Vectors,
  Shardfield.Entities,
  Shardfield.Waves,
  Shardfield.Particles;

const
  WaveBreathSeconds = 2.6;
  MaximumHunters = 2;
  PickupChanceCrystal = 0.15;
  PickupChanceHunter = 0.5;

  { Colours of the glow (ARGB), for the particles; Shardfield.Scene
    draws with the same. }
  ShipColor = $FF5CF2FF;
  ShieldColor = $FF6FA8FF;
  FlameColor = $FFFFB347;
  HunterColor = $FFB6FF4D;
  HostileShotColor = $FFFF6B6B;
  RockColors: array[TRockKind] of LongWord = ($FFFFB547, $FFFF4FD8, $FF8FB4D9);
  PickupColors: array[TPickupKind] of LongWord = ($FF5CF2FF, $FFFFE45C, $FF7CFF8A, $FFFF7AA8);

type
  TShardControls = record
    TurnLeft: Boolean;
    TurnRight: Boolean;
    Thrust: Boolean;
    Fire: Boolean;
    Shield: Boolean;
  end;

  TShardEvent = (ShardFire, ShardRockHit, ShardBreakSmall, ShardBreakMedium, ShardBreakLarge, ShardHunterArrives,
    ShardHunterFire, ShardHunterHit, ShardHunterDown, ShardShipLost, ShardShipBack, ShardPickup, ShardExtraShip,
    ShardWaveStart, ShardShieldUp, ShardShieldHit, ShardGameOver);
  TShardEvents = set of TShardEvent;

  TShardWorld = class
  private
    FRandom: TRandom;
    FShip: TShip;
    FRocks: array of TRock;
    FRockCount: LongInt;
    FShots: array of TShot;
    FShotCount: LongInt;
    FHunters: array[0..MaximumHunters - 1] of THunter;
    FHunterCount: LongInt;
    FPickups: array of TPickup;
    FPickupCount: LongInt;
    FParticles: TParticlePool;
    FScore: Int64;
    FShips: LongInt;
    FNextExtraShip: Int64;
    FWave: TWavePlan;
    FBreath: Double;
    FWavesHeld: Boolean;
    FHunterTimer: Double;
    FOver: Boolean;
    FShake: Double;
    FElapsed: Double;
    FEvents: TShardEvents;
    FEventPlaces: array[TShardEvent] of Double;
    procedure Note(Event: TShardEvent; const Place: TVector);
    procedure StartWave(Number: LongInt);
    procedure AddRock(Kind: TRockKind; Size: TRockSize; const Position, Velocity: TVector);
    procedure RemoveRock(Index: LongInt);
    procedure BreakRock(Index: LongInt; const Impact: TVector);
    procedure HitRock(Index: LongInt; const Impact: TVector);
    procedure AddShot(const Position, Velocity: TVector; Life: Double; Hostile: Boolean);
    procedure RemoveShot(Index: LongInt);
    procedure MaybeDropPickup(const Position: TVector; Chance: Double);
    procedure RemovePickup(Index: LongInt);
    procedure TakePickup(Index: LongInt);
    procedure SpawnHunter;
    procedure RemoveHunter(Index: LongInt);
    procedure DestroyHunter(Index: LongInt);
    procedure LoseShip;
    procedure PlaceShip;
    function EdgePosition: TVector;
    procedure StepShip(const Controls: TShardControls; Seconds: Double);
    procedure FireGun;
    procedure StepRocks(Seconds: Double);
    procedure StepShots(Seconds: Double);
    procedure StepHunters(Seconds: Double);
    procedure StepPickups(Seconds: Double);
    procedure CheckShotsAgainstRocks;
    procedure CheckShotsAgainstHunters;
    procedure CheckHostileShots;
    procedure CheckShipAgainstRocks;
    procedure CheckShipAgainstHunters;
    procedure CheckPickups;
    procedure CheckProgress;
    procedure AddScore(Points: Int64);
    function GetRock(Index: LongInt): TRock;
    function GetShot(Index: LongInt): TShot;
    function GetHunter(Index: LongInt): THunter;
    function GetPickup(Index: LongInt): TPickup;
    function GetEventPlace(Event: TShardEvent): Double;
  public
    constructor Create(Seed: LongWord);
    procedure Step(const Controls: TShardControls; Seconds: Double);
    function TakeEvents: TShardEvents;
    { For tests: rocks put down and taken away by hand. }
    procedure PlaceRock(Kind: TRockKind; Size: TRockSize; const Position, Velocity: TVector);
    procedure ClearRocks;
    procedure PlaceShot(const Position, Velocity: TVector; Hostile: Boolean);
    procedure SetShipPlace(const Position, Velocity: TVector; Angle: Double);
    procedure SetShipSafety(Seconds: Double);
    { For tests: no next wave (and no hunters) while True. }
    property WavesHeld: Boolean read FWavesHeld write FWavesHeld;
    property Ship: TShip read FShip;
    property RockCount: LongInt read FRockCount;
    property Rocks[Index: LongInt]: TRock read GetRock;
    property ShotCount: LongInt read FShotCount;
    property Shots[Index: LongInt]: TShot read GetShot;
    property HunterCount: LongInt read FHunterCount;
    property Hunters[Index: LongInt]: THunter read GetHunter;
    property PickupCount: LongInt read FPickupCount;
    property Pickups[Index: LongInt]: TPickup read GetPickup;
    property Particles: TParticlePool read FParticles;
    property Score: Int64 read FScore;
    { Ships left, the one flying included. }
    property Ships: LongInt read FShips;
    property Wave: TWavePlan read FWave;
    { Seconds of the pause before the next wave (0: a wave is on). }
    property Breath: Double read FBreath;
    property Over: Boolean read FOver;
    { How much the view shakes (0 to 1). }
    property Shake: Double read FShake;
    property Elapsed: Double read FElapsed;
    { Where across the field (-1 left to 1 right) Event last happened. }
    property EventPlace[Event: TShardEvent]: Double read GetEventPlace;
  end;

function NoShardControls: TShardControls;

implementation

uses
  Math,
  Shardfield.Shapes;

function NoShardControls: TShardControls;
begin
  FillChar(Result, SizeOf(Result), 0);
end;

constructor TShardWorld.Create(Seed: LongWord);
begin
  inherited Create;
  SeedRandom(FRandom, Seed);
  ClearParticles(FParticles);
  FShips := StartingShips;
  FNextExtraShip := ExtraShipEvery;
  FShip.Energy := 1;
  PlaceShip;
  FShip.Safe := 0;
  { A breath before the first wave too (wave 0: none yet). }
  FWave := PlanWave(1);
  FWave.Number := 0;
  FWave.HunterInterval := 0;
  FBreath := WaveBreathSeconds;
end;

procedure TShardWorld.Note(Event: TShardEvent; const Place: TVector);
begin
  Include(FEvents, Event);
  FEventPlaces[Event] := Place.X / FieldWidth * 2 - 1;
end;

function TShardWorld.TakeEvents: TShardEvents;
begin
  Result := FEvents;
  FEvents := [];
end;

function TShardWorld.GetEventPlace(Event: TShardEvent): Double;
begin
  Result := FEventPlaces[Event];
end;

function TShardWorld.GetRock(Index: LongInt): TRock;
begin
  Result := FRocks[Index];
end;

function TShardWorld.GetShot(Index: LongInt): TShot;
begin
  Result := FShots[Index];
end;

function TShardWorld.GetHunter(Index: LongInt): THunter;
begin
  Result := FHunters[Index];
end;

function TShardWorld.GetPickup(Index: LongInt): TPickup;
begin
  Result := FPickups[Index];
end;

procedure TShardWorld.AddScore(Points: Int64);
begin
  FScore := FScore + Points;
  while FScore >= FNextExtraShip do
  begin
    Inc(FShips);
    FNextExtraShip := FNextExtraShip + ExtraShipEvery;
    Note(ShardExtraShip, FShip.Position);
  end;
end;

{ --- Rocks --------------------------------------------------------------- }

procedure TShardWorld.AddRock(Kind: TRockKind; Size: TRockSize; const Position, Velocity: TVector);
var
  Rock: TRock;
begin
  FillChar(Rock, SizeOf(Rock), 0);
  Rock.Kind := Kind;
  Rock.Size := Size;
  Rock.Position := WrapPosition(Position);
  Rock.Velocity := Velocity;
  Rock.Angle := RandomBetween(FRandom, 0, 2 * Pi);
  Rock.Spin := RandomBetween(FRandom, -1.2, 1.2) / Size;
  Rock.Radius := RockRadii[Size];
  Rock.Hits := RockHits(Kind, Size);
  ShapeRock(Rock, FRandom);
  if FRockCount >= Length(FRocks) then
    SetLength(FRocks, FRockCount * 2 + 16);
  FRocks[FRockCount] := Rock;
  Inc(FRockCount);
end;

procedure TShardWorld.PlaceRock(Kind: TRockKind; Size: TRockSize; const Position, Velocity: TVector);
begin
  AddRock(Kind, Size, Position, Velocity);
end;

procedure TShardWorld.ClearRocks;
begin
  FRockCount := 0;
end;

procedure TShardWorld.RemoveRock(Index: LongInt);
begin
  FRocks[Index] := FRocks[FRockCount - 1];
  Dec(FRockCount);
end;

function RockSpeed(var Random: TRandom; Kind: TRockKind; Size: TRockSize; Factor: Double): Double;
begin
  Result := RandomBetween(Random, RockSlowest[Size], RockFastest[Size]) * RockSpeedFactors[Kind] * Factor;
end;

procedure TShardWorld.BreakRock(Index: LongInt; const Impact: TVector);
var
  Rock: TRock;
  Piece: LongInt;
  Direction: TVector;
  Speed: Double;
  Spread: Double;
begin
  Rock := FRocks[Index];
  RemoveRock(Index);
  AddScore(RockScore(Rock.Kind, Rock.Size));
  case Rock.Size of
    1: Note(ShardBreakSmall, Rock.Position);
    2: Note(ShardBreakMedium, Rock.Position);
  else
    Note(ShardBreakLarge, Rock.Position);
  end;
  BurstSparks(FParticles, FRandom, Rock.Position, Rock.Velocity, 6 + 6 * Rock.Size, 90 + 40 * Rock.Size, 0.7,
    RockColors[Rock.Kind]);
  BurstShards(FParticles, FRandom, Rock.Position, Rock.Velocity, 2 + 2 * Rock.Size, Rock.Radius, 60,
    RockColors[Rock.Kind]);
  if Rock.Size = 3 then
  begin
    AddRing(FParticles, Rock.Position, Rock.Radius * 1.6, 0.45, RockColors[Rock.Kind]);
    if FShake < 0.35 then
      FShake := 0.35;
  end;
  if Rock.Kind = RockCrystal then
    MaybeDropPickup(Rock.Position, PickupChanceCrystal);
  if Rock.Size = 1 then
    Exit;
  { The pieces fly apart across the line of the hit, carried on by the
    rock's own motion. }
  Direction := Heading(RandomBetween(FRandom, 0, 2 * Pi));
  if VectorLength(Impact) > 0 then
    Direction := ScaleVector(Impact, 1 / VectorLength(Impact));
  Spread := 2 * Pi / RockPieces[Rock.Kind];
  for Piece := 0 to RockPieces[Rock.Kind] - 1 do
  begin
    Speed := RockSpeed(FRandom, Rock.Kind, Rock.Size - 1, FWave.SpeedFactor);
    if Rock.Kind = RockCrystal then
      Speed := Speed * 1.15;
    AddRock(Rock.Kind, Rock.Size - 1,
      AddVectors(Rock.Position, ScaleVector(RotateVector(Direction, Pi / 2 + Piece * Spread), Rock.Radius * 0.35)),
      AddVectors(ScaleVector(Rock.Velocity, 0.5),
        ScaleVector(RotateVector(Direction, Pi / 2 + Piece * Spread + RandomBetween(FRandom, -0.4, 0.4)), Speed)));
  end;
end;

procedure TShardWorld.HitRock(Index: LongInt; const Impact: TVector);
begin
  Dec(FRocks[Index].Hits);
  if FRocks[Index].Hits > 0 then
  begin
    FRocks[Index].Flash := 0.12;
    { A dent in its motion. }
    FRocks[Index].Velocity := AddVectors(FRocks[Index].Velocity, ScaleVector(Impact, 0.03));
    Note(ShardRockHit, FRocks[Index].Position);
    BurstSparks(FParticles, FRandom, FRocks[Index].Position, FRocks[Index].Velocity, 5, 120, 0.35, $FFFFFFFF);
    Exit;
  end;
  BreakRock(Index, Impact);
end;

function TShardWorld.EdgePosition: TVector;
begin
  if RandomBelow(FRandom, 2) = 0 then
    Result := Vector(RandomBetween(FRandom, 0, FieldWidth), RandomBetween(FRandom, -40, 40))
  else
    Result := Vector(RandomBetween(FRandom, -40, 40), RandomBetween(FRandom, 0, FieldHeight));
  Result := WrapPosition(Result);
end;

procedure TShardWorld.StartWave(Number: LongInt);
var
  Index: LongInt;
  Position: TVector;
  Tries: LongInt;
  Kind: TRockKind;
begin
  FWave := PlanWave(Number);
  FBreath := 0;
  FHunterTimer := FWave.HunterDelay;
  for Index := 0 to FWave.RockCount - 1 do
  begin
    { Away from the ship. }
    Tries := 0;
    repeat
      Position := EdgePosition;
      Inc(Tries);
    until (WrappedDistance(Position, FShip.Position) > 220) or (Tries > 20);
    Kind := FWave.Kinds[Index];
    AddRock(Kind, FWave.Size, Position, ScaleVector(Heading(RandomBetween(FRandom, 0, 2 * Pi)),
      RockSpeed(FRandom, Kind, FWave.Size, FWave.SpeedFactor)));
  end;
  Note(ShardWaveStart, Vector(FieldWidth / 2, 0));
end;

procedure TShardWorld.StepRocks(Seconds: Double);
var
  Index: LongInt;
begin
  for Index := 0 to FRockCount - 1 do
    with FRocks[Index] do
    begin
      Position := WrapPosition(AddVectors(Position, ScaleVector(Velocity, Seconds)));
      Angle := Angle + Spin * Seconds;
      if Flash > 0 then
        Flash := Flash - Seconds;
    end;
end;

{ --- Shots ---------------------------------------------------------------- }

procedure TShardWorld.AddShot(const Position, Velocity: TVector; Life: Double; Hostile: Boolean);
begin
  if FShotCount >= Length(FShots) then
    SetLength(FShots, FShotCount * 2 + 16);
  FShots[FShotCount].Position := WrapPosition(Position);
  FShots[FShotCount].Velocity := Velocity;
  FShots[FShotCount].Life := Life;
  FShots[FShotCount].Hostile := Hostile;
  Inc(FShotCount);
end;

procedure TShardWorld.PlaceShot(const Position, Velocity: TVector; Hostile: Boolean);
begin
  AddShot(Position, Velocity, ShotLife, Hostile);
end;

procedure TShardWorld.RemoveShot(Index: LongInt);
begin
  FShots[Index] := FShots[FShotCount - 1];
  Dec(FShotCount);
end;

procedure TShardWorld.StepShots(Seconds: Double);
var
  Index: LongInt;
begin
  Index := 0;
  while Index < FShotCount do
  begin
    FShots[Index].Life := FShots[Index].Life - Seconds;
    if FShots[Index].Life <= 0 then
    begin
      RemoveShot(Index);
      Continue;
    end;
    FShots[Index].Position := WrapPosition(AddVectors(FShots[Index].Position,
      ScaleVector(FShots[Index].Velocity, Seconds)));
    Inc(Index);
  end;
end;

function FriendlyShots(const Shots: array of TShot; Count: LongInt): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to Count - 1 do
    if not Shots[Index].Hostile then
      Inc(Result);
end;

procedure TShardWorld.FireGun;
var
  Limit: LongInt;
  Nose: TVector;
  Angles: array[0..2] of Double;
  Count: LongInt;
  Index: LongInt;
begin
  Limit := MaximumShots;
  if FShip.RapidLeft > 0 then
    Limit := MaximumRapidShots;
  if FShip.SpreadLeft > 0 then
    Limit := Limit * 3;
  if FriendlyShots(FShots, FShotCount) >= Limit then
    Exit;
  Nose := PlacePoint(ShipOutline[0], FShip.Position, FShip.Angle);
  Angles[0] := FShip.Angle;
  Count := 1;
  if FShip.SpreadLeft > 0 then
  begin
    Angles[1] := FShip.Angle - SpreadAngle;
    Angles[2] := FShip.Angle + SpreadAngle;
    Count := 3;
  end;
  for Index := 0 to Count - 1 do
    AddShot(Nose, AddVectors(ScaleVector(Heading(Angles[Index]), ShotSpeed), ScaleVector(FShip.Velocity, 0.6)),
      ShotLife, False);
  FShip.FireWait := FireInterval;
  if FShip.RapidLeft > 0 then
    FShip.FireWait := RapidFireInterval;
  Note(ShardFire, FShip.Position);
end;

{ --- The ship ------------------------------------------------------------- }

procedure TShardWorld.PlaceShip;
begin
  FShip.Position := Vector(FieldWidth / 2, FieldHeight / 2);
  FShip.Velocity := Vector(0, 0);
  FShip.Angle := 0;
  FShip.Alive := True;
  FShip.Thrusting := False;
  FShip.Shielded := False;
  FShip.Safe := SafeSeconds;
  FShip.FireWait := 0;
  FShip.Energy := 1;
  FShip.SinceShield := RechargeDelay;
end;

procedure TShardWorld.SetShipPlace(const Position, Velocity: TVector; Angle: Double);
begin
  FShip.Position := Position;
  FShip.Velocity := Velocity;
  FShip.Angle := Angle;
end;

procedure TShardWorld.SetShipSafety(Seconds: Double);
begin
  FShip.Safe := Seconds;
end;

procedure TShardWorld.LoseShip;
begin
  FShip.Alive := False;
  FShip.Shielded := False;
  FShip.Thrusting := False;
  FShip.SpreadLeft := 0;
  FShip.RapidLeft := 0;
  FShip.Respawn := RespawnSeconds;
  Dec(FShips);
  FShake := 1;
  BurstSparks(FParticles, FRandom, FShip.Position, FShip.Velocity, 40, 260, 1.2, ShipColor);
  BurstSparks(FParticles, FRandom, FShip.Position, FShip.Velocity, 25, 160, 0.9, FlameColor);
  BurstShards(FParticles, FRandom, FShip.Position, FShip.Velocity, 7, 40, 80, ShipColor);
  AddRing(FParticles, FShip.Position, 90, 0.6, ShipColor);
  Note(ShardShipLost, FShip.Position);
  if FShips <= 0 then
  begin
    FOver := True;
    Note(ShardGameOver, FShip.Position);
  end;
end;

procedure TShardWorld.StepShip(const Controls: TShardControls; Seconds: Double);
var
  Index: LongInt;
  Clear: Boolean;
  WasShielded: Boolean;
  Exhaust: TVector;
  Spark: TParticle;
begin
  if not FShip.Alive then
  begin
    if FOver then
      Exit;
    FShip.Respawn := FShip.Respawn - Seconds;
    if FShip.Respawn > 0 then
      Exit;
    Clear := True;
    for Index := 0 to FRockCount - 1 do
      if WrappedDistance(FRocks[Index].Position, Vector(FieldWidth / 2, FieldHeight / 2)) <
        SafeRadius + FRocks[Index].Radius then
        Clear := False;
    for Index := 0 to FHunterCount - 1 do
      if WrappedDistance(FHunters[Index].Position, Vector(FieldWidth / 2, FieldHeight / 2)) < SafeRadius then
        Clear := False;
    if Clear then
    begin
      PlaceShip;
      AddRing(FParticles, FShip.Position, 60, 0.5, ShipColor);
      Note(ShardShipBack, FShip.Position);
    end;
    Exit;
  end;
  if Controls.TurnLeft then
    FShip.Angle := FShip.Angle - ShipTurnSpeed * Seconds;
  if Controls.TurnRight then
    FShip.Angle := FShip.Angle + ShipTurnSpeed * Seconds;
  FShip.Thrusting := Controls.Thrust;
  if FShip.Thrusting then
    FShip.Velocity := AddVectors(FShip.Velocity, ScaleVector(Heading(FShip.Angle), ShipThrust * Seconds));
  FShip.Velocity := LimitSpeed(ScaleVector(FShip.Velocity, 1 - ShipDrag * Seconds), ShipTopSpeed);
  FShip.Position := WrapPosition(AddVectors(FShip.Position, ScaleVector(FShip.Velocity, Seconds)));
  { The shield. }
  WasShielded := FShip.Shielded;
  FShip.Shielded := Controls.Shield and (FShip.Energy > 0);
  if FShip.Shielded then
  begin
    FShip.Energy := FShip.Energy - ShieldDrainPerSecond * Seconds;
    if FShip.Energy < 0 then
      FShip.Energy := 0;
    FShip.SinceShield := 0;
    if not WasShielded then
      Note(ShardShieldUp, FShip.Position);
  end
  else
  begin
    FShip.SinceShield := FShip.SinceShield + Seconds;
    if FShip.SinceShield >= RechargeDelay then
      FShip.Energy := FShip.Energy + EnergyRechargePerSecond * Seconds;
    if FShip.Energy > 1 then
      FShip.Energy := 1;
  end;
  { Timers. }
  if FShip.Safe > 0 then
    FShip.Safe := FShip.Safe - Seconds;
  if FShip.SpreadLeft > 0 then
    FShip.SpreadLeft := FShip.SpreadLeft - Seconds;
  if FShip.RapidLeft > 0 then
    FShip.RapidLeft := FShip.RapidLeft - Seconds;
  if FShip.FireWait > 0 then
    FShip.FireWait := FShip.FireWait - Seconds;
  if Controls.Fire and not FShip.Shielded and (FShip.FireWait <= 0) then
    FireGun;
  { The flame: sparks streaming back from the tail. }
  if FShip.Thrusting then
  begin
    Exhaust := PlacePoint(ExhaustPoint, FShip.Position, FShip.Angle);
    FillChar(Spark, SizeOf(Spark), 0);
    Spark.Kind := ParticleSpark;
    Spark.Position := Exhaust;
    Spark.Velocity := AddVectors(FShip.Velocity, ScaleVector(Heading(FShip.Angle + Pi +
      RandomBetween(FRandom, -0.35, 0.35)), RandomBetween(FRandom, 110, 220)));
    Spark.Life := RandomBetween(FRandom, 0.15, 0.32);
    Spark.FullLife := Spark.Life;
    Spark.Drag := 2;
    Spark.Color := FlameColor;
    AddParticle(FParticles, Spark);
  end;
end;

{ --- The hunter ----------------------------------------------------------- }

procedure TShardWorld.SpawnHunter;
var
  Hunter: THunter;
begin
  if FHunterCount >= MaximumHunters then
    Exit;
  FillChar(Hunter, SizeOf(Hunter), 0);
  Hunter.Position := EdgePosition;
  Hunter.Hits := HunterHits;
  Hunter.FireWait := HunterFireInterval;
  FHunters[FHunterCount] := Hunter;
  Inc(FHunterCount);
  Note(ShardHunterArrives, Hunter.Position);
end;

procedure TShardWorld.RemoveHunter(Index: LongInt);
begin
  FHunters[Index] := FHunters[FHunterCount - 1];
  Dec(FHunterCount);
end;

procedure TShardWorld.DestroyHunter(Index: LongInt);
var
  Place: TVector;
begin
  Place := FHunters[Index].Position;
  BurstSparks(FParticles, FRandom, Place, FHunters[Index].Velocity, 30, 220, 0.9, HunterColor);
  BurstShards(FParticles, FRandom, Place, FHunters[Index].Velocity, 6, 34, 90, HunterColor);
  AddRing(FParticles, Place, 80, 0.5, HunterColor);
  RemoveHunter(Index);
  AddScore(HunterScore);
  Note(ShardHunterDown, Place);
  if FShake < 0.5 then
    FShake := 0.5;
  MaybeDropPickup(Place, PickupChanceHunter);
end;

procedure TShardWorld.StepHunters(Seconds: Double);
var
  Index: LongInt;
  Delta: TVector;
  Distance: Double;
  Desire: TVector;
  Aim: Double;
begin
  if (FBreath <= 0) and (FWave.HunterInterval > 0) and not FOver and not FWavesHeld then
  begin
    FHunterTimer := FHunterTimer - Seconds;
    if FHunterTimer <= 0 then
    begin
      FHunterTimer := FWave.HunterInterval;
      if (FHunterCount = 0) or (FWave.Storm and (FHunterCount < MaximumHunters)) then
        SpawnHunter;
    end;
  end;
  for Index := 0 to FHunterCount - 1 do
    with FHunters[Index] do
    begin
      Spin := Spin + 2.2 * Seconds;
      if Flash > 0 then
        Flash := Flash - Seconds;
      Desire := Vector(0, 0);
      Distance := 0;
      if FShip.Alive then
      begin
        Delta := WrappedDelta(Position, FShip.Position);
        Distance := VectorLength(Delta);
        if Distance > 0 then
        begin
          Desire := ScaleVector(Delta, 1 / Distance);
          if Distance < HunterKeepAway * 0.7 then
            Desire := ScaleVector(Desire, -1)
          else if Distance < HunterKeepAway then
            { Circling: across the line to the ship. }
            Desire := RotateVector(Desire, Pi / 2);
        end;
      end;
      Velocity := LimitSpeed(AddVectors(Velocity, ScaleVector(Desire, HunterAcceleration * Seconds)),
        HunterTopSpeed * (0.8 + 0.2 * FWave.SpeedFactor));
      Position := WrapPosition(AddVectors(Position, ScaleVector(Velocity, Seconds)));
      FireWait := FireWait - Seconds;
      if (FireWait <= 0) and FShip.Alive and (Distance > 0) and (Distance < 520) then
      begin
        FireWait := HunterFireInterval / Sqrt(FWave.SpeedFactor);
        Aim := ArcTan2(Delta.X, -Delta.Y) + RandomBetween(FRandom, -0.14, 0.14);
        AddShot(Position, ScaleVector(Heading(Aim), HunterShotSpeed), HunterShotLife, True);
        Note(ShardHunterFire, Position);
      end;
    end;
end;

{ --- Pickups -------------------------------------------------------------- }

procedure TShardWorld.MaybeDropPickup(const Position: TVector; Chance: Double);
var
  Pickup: TPickup;
  Roll: LongInt;
begin
  if RandomFraction(FRandom) >= Chance then
    Exit;
  Roll := RandomBelow(FRandom, 100);
  if Roll < 35 then
    Pickup.Kind := PickupSpread
  else if Roll < 70 then
    Pickup.Kind := PickupRapid
  else if Roll < 94 then
    Pickup.Kind := PickupEnergy
  else
    Pickup.Kind := PickupShip;
  Pickup.Position := Position;
  Pickup.Velocity := ScaleVector(Heading(RandomBetween(FRandom, 0, 2 * Pi)), 25);
  Pickup.Life := PickupLife;
  if FPickupCount >= Length(FPickups) then
    SetLength(FPickups, FPickupCount * 2 + 4);
  FPickups[FPickupCount] := Pickup;
  Inc(FPickupCount);
end;

procedure TShardWorld.RemovePickup(Index: LongInt);
begin
  FPickups[Index] := FPickups[FPickupCount - 1];
  Dec(FPickupCount);
end;

procedure TShardWorld.TakePickup(Index: LongInt);
begin
  case FPickups[Index].Kind of
    PickupSpread: FShip.SpreadLeft := PowerSeconds;
    PickupRapid: FShip.RapidLeft := PowerSeconds;
    PickupEnergy: FShip.Energy := 1;
    PickupShip:
      begin
        Inc(FShips);
        Note(ShardExtraShip, FShip.Position);
      end;
  end;
  AddRing(FParticles, FPickups[Index].Position, 40, 0.35, PickupColors[FPickups[Index].Kind]);
  Note(ShardPickup, FPickups[Index].Position);
  RemovePickup(Index);
end;

procedure TShardWorld.StepPickups(Seconds: Double);
var
  Index: LongInt;
begin
  Index := 0;
  while Index < FPickupCount do
  begin
    FPickups[Index].Life := FPickups[Index].Life - Seconds;
    if FPickups[Index].Life <= 0 then
    begin
      RemovePickup(Index);
      Continue;
    end;
    FPickups[Index].Position := WrapPosition(AddVectors(FPickups[Index].Position,
      ScaleVector(FPickups[Index].Velocity, Seconds)));
    Inc(Index);
  end;
end;

{$i Shardfield.World.Collisions.inc}

{ --- The step --------------------------------------------------------------- }

{ The wave cleared: a breath, then the next (Step counts it down). }
procedure TShardWorld.CheckProgress;
begin
  if not FOver and not FWavesHeld and (FBreath <= 0) and (FRockCount = 0) then
    FBreath := WaveBreathSeconds;
end;

procedure TShardWorld.Step(const Controls: TShardControls; Seconds: Double);
begin
  FElapsed := FElapsed + Seconds;
  if FShake > 0 then
  begin
    FShake := FShake - 1.8 * Seconds;
    if FShake < 0 then
      FShake := 0;
  end;
  StepParticles(FParticles, Seconds);
  if FOver then
  begin
    StepRocks(Seconds);
    StepHunters(Seconds);
    StepShots(Seconds);
    Exit;
  end;
  if FBreath > 0 then
  begin
    FBreath := FBreath - Seconds;
    if FBreath <= 0 then
      StartWave(FWave.Number + 1);
  end;
  StepShip(Controls, Seconds);
  StepRocks(Seconds);
  StepShots(Seconds);
  StepHunters(Seconds);
  StepPickups(Seconds);
  CheckShotsAgainstRocks;
  CheckShotsAgainstHunters;
  CheckHostileShots;
  CheckShipAgainstRocks;
  CheckShipAgainstHunters;
  CheckPickups;
  CheckProgress;
end;

end.
