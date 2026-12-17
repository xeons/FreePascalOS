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
  Shardfield's particles: sparks (points with a short tail), shards
  (turning bits of a broken outline) and rings (a shock wave growing
  and fading), each with a colour, a life and a drag that slows it.
  They are only for the eye: nothing collides with them. A fixed pool;
  when it is full, new particles take the places of the oldest.
}
unit Shardfield.Particles;

{$mode objfpc}
{$H+}

interface

uses
  Shardfield.Vectors;

const
  MaximumParticles = 700;

type
  TParticleKind = (ParticleSpark, ParticleShard, ParticleRing);

  TParticle = record
    Kind: TParticleKind;
    Position: TVector;
    Velocity: TVector;
    Angle: Double;
    Spin: Double;
    { Size: a shard's half length, a ring's radius when it ends. }
    Size: Double;
    Life: Double;
    FullLife: Double;
    Drag: Double;
    Color: LongWord;
  end;

  TParticlePool = record
    Items: array[0..MaximumParticles - 1] of TParticle;
    Count: LongInt;
    Next: LongInt;
  end;

procedure ClearParticles(out Pool: TParticlePool);
procedure AddParticle(var Pool: TParticlePool; const Particle: TParticle);
procedure StepParticles(var Pool: TParticlePool; Seconds: Double);
{ Count sparks flying out from Centre at Speed (spread round it) in
  Color, carried along by Drift. }
procedure BurstSparks(var Pool: TParticlePool; var Random: TRandom; const Centre, Drift: TVector; Count: LongInt;
  Speed, Life: Double; Color: LongWord);
{ Count shards of an outline Size across. }
procedure BurstShards(var Pool: TParticlePool; var Random: TRandom; const Centre, Drift: TVector; Count: LongInt;
  Size, Speed: Double; Color: LongWord);
procedure AddRing(var Pool: TParticlePool; const Centre: TVector; Radius, Life: Double; Color: LongWord);
{ 1 at birth to 0 at the end. }
function ParticleStrength(const Particle: TParticle): Double;

implementation

procedure ClearParticles(out Pool: TParticlePool);
begin
  Pool.Count := 0;
  Pool.Next := 0;
end;

procedure AddParticle(var Pool: TParticlePool; const Particle: TParticle);
begin
  if Pool.Count < MaximumParticles then
  begin
    Pool.Items[Pool.Count] := Particle;
    Inc(Pool.Count);
    Exit;
  end;
  Pool.Items[Pool.Next] := Particle;
  Pool.Next := (Pool.Next + 1) mod MaximumParticles;
end;

procedure StepParticles(var Pool: TParticlePool; Seconds: Double);
var
  Index: LongInt;
  Slow: Double;
begin
  Index := 0;
  while Index < Pool.Count do
    with Pool.Items[Index] do
    begin
      Life := Life - Seconds;
      if Life <= 0 then
      begin
        Pool.Items[Index] := Pool.Items[Pool.Count - 1];
        Dec(Pool.Count);
        Continue;
      end;
      Slow := 1 - Drag * Seconds;
      if Slow < 0 then
        Slow := 0;
      Velocity := ScaleVector(Velocity, Slow);
      Position := WrapPosition(AddVectors(Position, ScaleVector(Velocity, Seconds)));
      Angle := Angle + Spin * Seconds;
      Inc(Index);
    end;
  if Pool.Next >= Pool.Count then
    Pool.Next := 0;
end;

function NewParticle(Kind: TParticleKind; const Position, Velocity: TVector; Life: Double;
  Color: LongWord): TParticle;
begin
  Result.Kind := Kind;
  Result.Position := Position;
  Result.Velocity := Velocity;
  Result.Angle := 0;
  Result.Spin := 0;
  Result.Size := 0;
  Result.Life := Life;
  Result.FullLife := Life;
  Result.Drag := 1.2;
  Result.Color := Color;
end;

procedure BurstSparks(var Pool: TParticlePool; var Random: TRandom; const Centre, Drift: TVector; Count: LongInt;
  Speed, Life: Double; Color: LongWord);
var
  Index: LongInt;
  Motion: TVector;
begin
  for Index := 1 to Count do
  begin
    Motion := ScaleVector(Heading(RandomBetween(Random, 0, 2 * Pi)), Speed * RandomBetween(Random, 0.25, 1));
    AddParticle(Pool, NewParticle(ParticleSpark, Centre, AddVectors(Motion, ScaleVector(Drift, 0.5)),
      Life * RandomBetween(Random, 0.5, 1), Color));
  end;
end;

procedure BurstShards(var Pool: TParticlePool; var Random: TRandom; const Centre, Drift: TVector; Count: LongInt;
  Size, Speed: Double; Color: LongWord);
var
  Index: LongInt;
  Particle: TParticle;
  Direction: TVector;
begin
  for Index := 1 to Count do
  begin
    Direction := Heading(RandomBetween(Random, 0, 2 * Pi));
    Particle := NewParticle(ParticleShard, AddVectors(Centre, ScaleVector(Direction, Size * 0.4)),
      AddVectors(ScaleVector(Direction, Speed * RandomBetween(Random, 0.3, 1)), ScaleVector(Drift, 0.6)),
      RandomBetween(Random, 0.6, 1.3), Color);
    Particle.Size := Size * RandomBetween(Random, 0.12, 0.3);
    Particle.Angle := RandomBetween(Random, 0, 2 * Pi);
    Particle.Spin := RandomBetween(Random, -6, 6);
    Particle.Drag := 0.6;
    AddParticle(Pool, Particle);
  end;
end;

procedure AddRing(var Pool: TParticlePool; const Centre: TVector; Radius, Life: Double; Color: LongWord);
var
  Particle: TParticle;
begin
  Particle := NewParticle(ParticleRing, Centre, Vector(0, 0), Life, Color);
  Particle.Size := Radius;
  Particle.Drag := 0;
  AddParticle(Pool, Particle);
end;

function ParticleStrength(const Particle: TParticle): Double;
begin
  if Particle.FullLife <= 0 then
    Exit(0);
  Result := Particle.Life / Particle.FullLife;
end;

end.
