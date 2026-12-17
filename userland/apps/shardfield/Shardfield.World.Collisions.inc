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
  Shardfield's collisions, part of Shardfield.World: everything is a
  circle on the wrapping field (a rock a little smaller than its
  outline's points, so a shot that grazes a dent misses). A shot hits
  the first rock it is inside; the ship's shield is a larger circle that
  pushes rocks away along the line between them (they bounce off it,
  the ship gives a little) and swallows hostile shots, each for some
  energy.
}

{ The ship's circle: the shield's while it is up. }
function ShipReach(const Ship: TShip): Double;
begin
  if Ship.Shielded then
    Result := ShieldRadius
  else
    Result := ShipRadius;
end;

procedure TShardWorld.CheckShotsAgainstRocks;
var
  ShotIndex: LongInt;
  RockIndex: LongInt;
  Hit: Boolean;
  Impact: TVector;
begin
  ShotIndex := 0;
  while ShotIndex < FShotCount do
  begin
    Hit := False;
    if not FShots[ShotIndex].Hostile then
      for RockIndex := 0 to FRockCount - 1 do
        if WrappedDistance(FShots[ShotIndex].Position, FRocks[RockIndex].Position) <
          FRocks[RockIndex].Radius * 0.9 + ShotRadius then
        begin
          Impact := FShots[ShotIndex].Velocity;
          RemoveShot(ShotIndex);
          HitRock(RockIndex, Impact);
          Hit := True;
          Break;
        end;
    if not Hit then
      Inc(ShotIndex);
  end;
end;

procedure TShardWorld.CheckShotsAgainstHunters;
var
  ShotIndex: LongInt;
  HunterIndex: LongInt;
  Hit: Boolean;
begin
  ShotIndex := 0;
  while ShotIndex < FShotCount do
  begin
    Hit := False;
    if not FShots[ShotIndex].Hostile then
      for HunterIndex := 0 to FHunterCount - 1 do
        if WrappedDistance(FShots[ShotIndex].Position, FHunters[HunterIndex].Position) <
          HunterRadius + ShotRadius then
        begin
          RemoveShot(ShotIndex);
          Dec(FHunters[HunterIndex].Hits);
          if FHunters[HunterIndex].Hits <= 0 then
            DestroyHunter(HunterIndex)
          else
          begin
            FHunters[HunterIndex].Flash := 0.12;
            Note(ShardHunterHit, FHunters[HunterIndex].Position);
          end;
          Hit := True;
          Break;
        end;
    if not Hit then
      Inc(ShotIndex);
  end;
end;

{ The shield took a blow: energy spent, sparks where it struck. }
procedure ShieldStruck(var Ship: TShip; const Place: TVector; var Particles: TParticlePool;
  var Random: TRandom);
begin
  Ship.Energy := Ship.Energy - ShieldHitCost;
  if Ship.Energy < 0 then
    Ship.Energy := 0;
  BurstSparks(Particles, Random, Place, Ship.Velocity, 10, 140, 0.4, ShieldColor);
end;

procedure TShardWorld.CheckHostileShots;
var
  Index: LongInt;
begin
  if not FShip.Alive then
    Exit;
  Index := 0;
  while Index < FShotCount do
  begin
    if FShots[Index].Hostile and
      (WrappedDistance(FShots[Index].Position, FShip.Position) < ShipReach(FShip) + ShotRadius) then
    begin
      if FShip.Shielded then
      begin
        ShieldStruck(FShip, FShots[Index].Position, FParticles, FRandom);
        Note(ShardShieldHit, FShip.Position);
        RemoveShot(Index);
        Continue;
      end;
      if FShip.Safe <= 0 then
      begin
        RemoveShot(Index);
        LoseShip;
        Exit;
      end;
    end;
    Inc(Index);
  end;
end;

procedure TShardWorld.CheckShipAgainstRocks;
var
  Index: LongInt;
  Delta: TVector;
  Distance: Double;
  Reach: Double;
  Normal: TVector;
  Closing: Double;
  Relative: TVector;
begin
  if not FShip.Alive then
    Exit;
  Index := 0;
  while Index < FRockCount do
  begin
    Delta := WrappedDelta(FShip.Position, FRocks[Index].Position);
    Distance := VectorLength(Delta);
    Reach := FRocks[Index].Radius * 0.85 + ShipReach(FShip) * 0.8;
    if FShip.Shielded then
      Reach := FRocks[Index].Radius * 0.85 + ShieldRadius;
    if Distance >= Reach then
    begin
      Inc(Index);
      Continue;
    end;
    if FShip.Shielded then
    begin
      { Bounce: the rock's motion towards the ship turned back. }
      if Distance > 0 then
        Normal := ScaleVector(Delta, 1 / Distance)
      else
        Normal := Vector(0, 1);
      Relative := SubtractVectors(FRocks[Index].Velocity, FShip.Velocity);
      Closing := Relative.X * Normal.X + Relative.Y * Normal.Y;
      if Closing < 0 then
      begin
        FRocks[Index].Velocity := SubtractVectors(FRocks[Index].Velocity, ScaleVector(Normal, 1.8 * Closing));
        FShip.Velocity := AddVectors(FShip.Velocity, ScaleVector(Normal, 0.5 * Closing / FRocks[Index].Size));
        ShieldStruck(FShip, AddVectors(FShip.Position, ScaleVector(Normal, ShieldRadius)), FParticles,
          FRandom);
        Note(ShardShieldHit, FShip.Position);
      end;
      { Out of the shield, so it does not strike again next step. }
      FRocks[Index].Position := WrapPosition(AddVectors(FShip.Position, ScaleVector(Normal, Reach + 0.5)));
      Inc(Index);
      Continue;
    end;
    if FShip.Safe > 0 then
    begin
      Inc(Index);
      Continue;
    end;
    { The ship is lost, and the rock it struck breaks. }
    HitRock(Index, FShip.Velocity);
    LoseShip;
    Exit;
  end;
end;

procedure TShardWorld.CheckShipAgainstHunters;
var
  Index: LongInt;
begin
  if not FShip.Alive then
    Exit;
  for Index := 0 to FHunterCount - 1 do
    if WrappedDistance(FShip.Position, FHunters[Index].Position) < HunterRadius + ShipReach(FShip) * 0.8 then
    begin
      if FShip.Shielded then
      begin
        { Rammed with the shield up: the hunter breaks on it. }
        ShieldStruck(FShip, FHunters[Index].Position, FParticles, FRandom);
        DestroyHunter(Index);
        Exit;
      end;
      if FShip.Safe > 0 then
        Continue;
      DestroyHunter(Index);
      LoseShip;
      Exit;
    end;
end;

procedure TShardWorld.CheckPickups;
var
  Index: LongInt;
begin
  if not FShip.Alive then
    Exit;
  Index := 0;
  while Index < FPickupCount do
    if WrappedDistance(FShip.Position, FPickups[Index].Position) < PickupRadius + ShipReach(FShip) then
      TakePickup(Index)
    else
      Inc(Index);
end;
