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
  Shardfield's sounds: the recipes (Shardfield.SoundRecipes) rendered
  when the game starts and played through Audio.EffectPlayer, each where
  across the field it happened (panned), with the engine's rumble in
  short puffs while it pushes. Silent without a sound device.
}
unit Shardfield.Sounds;

{$mode objfpc}
{$H+}

interface

uses
  Audio.SoundEffects,
  Audio.EffectPlayer,
  Shardfield.SoundRecipes,
  Shardfield.World;

type
  TShardSounds = class
  private
    FPlayer: TSoundEffectPlayer;
    FIds: array[TShardSound] of LongInt;
    FThrustWait: Double;
    function GetEnabled: Boolean;
    procedure SetEnabled(Value: Boolean);
  public
    constructor Create;
    destructor Destroy; override;
    procedure Play(Sound: TShardSound; Volume: Single = 1; Pan: Single = 0);
    { The sounds for a step's events, and the engine's puffs while it
      pushes (Seconds: the step). }
    procedure PlayStep(World: TShardWorld; Events: TShardEvents; Seconds: Double);
    procedure Suspend;
    procedure Resume;
    property Enabled: Boolean read GetEnabled write SetEnabled;
  end;

implementation

uses
  Shardfield.Vectors;

const
  EventSounds: array[TShardEvent] of TShardSound = (SoundFire, SoundRockHit, SoundBreakSmall, SoundBreakMedium,
    SoundBreakLarge, SoundHunterArrives, SoundHunterFire, SoundHunterHit, SoundHunterDown, SoundShipLost,
    SoundShipBack, SoundPickup, SoundExtraShip, SoundWaveStart, SoundShieldUp, SoundShieldHit, SoundGameOver);
  ThrustPuffSeconds = 0.11;

constructor TShardSounds.Create;
var
  Sound: TShardSound;
begin
  inherited Create;
  FPlayer := TSoundEffectPlayer.Create;
  for Sound := Low(TShardSound) to High(TShardSound) do
    FIds[Sound] := FPlayer.AddRecipes(ShardSoundLayers(Sound));
end;

destructor TShardSounds.Destroy;
begin
  FPlayer.Free;
  inherited Destroy;
end;

function TShardSounds.GetEnabled: Boolean;
begin
  Result := not FPlayer.Muted;
end;

procedure TShardSounds.SetEnabled(Value: Boolean);
begin
  FPlayer.Muted := not Value;
end;

procedure TShardSounds.Play(Sound: TShardSound; Volume: Single; Pan: Single);
begin
  FPlayer.Play(FIds[Sound], Volume, Pan);
end;

procedure TShardSounds.PlayStep(World: TShardWorld; Events: TShardEvents; Seconds: Double);
var
  Event: TShardEvent;
begin
  for Event := Low(TShardEvent) to High(TShardEvent) do
    if Event in Events then
      Play(EventSounds[Event], 1, World.EventPlace[Event] * 0.7);
  if World.Ship.Alive and World.Ship.Thrusting then
  begin
    FThrustWait := FThrustWait - Seconds;
    if FThrustWait <= 0 then
    begin
      FThrustWait := ThrustPuffSeconds;
      Play(SoundThrust, 0.8, (World.Ship.Position.X / FieldWidth * 2 - 1) * 0.5);
    end;
  end
  else
    FThrustWait := 0;
end;

procedure TShardSounds.Suspend;
begin
  FPlayer.Suspend;
end;

procedure TShardSounds.Resume;
begin
  FPlayer.Resume;
end;

end.
