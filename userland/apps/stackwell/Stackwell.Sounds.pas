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
  Stackwell's sounds: the recipes (Stackwell.SoundRecipes) rendered when
  the game starts and played through Audio.EffectPlayer for what
  happened in each step. Silent without a sound device.
}
unit Stackwell.Sounds;

{$mode objfpc}
{$H+}

interface

uses
  Audio.SoundEffects,
  Audio.EffectPlayer,
  Stackwell.SoundRecipes,
  Stackwell.Game;

type
  TStackwellSounds = class
  private
    FPlayer: TSoundEffectPlayer;
    FIds: array[TStackwellSound] of LongInt;
    function GetEnabled: Boolean;
    procedure SetEnabled(Value: Boolean);
  public
    constructor Create;
    destructor Destroy; override;
    procedure Play(Sound: TStackwellSound; Volume: Single = 1);
    { The sounds for what happened in a step (Rows: rows cleared). }
    procedure PlayEvents(Events: TGameEvents; Rows: LongInt);
    procedure Suspend;
    procedure Resume;
    property Enabled: Boolean read GetEnabled write SetEnabled;
  end;

implementation

constructor TStackwellSounds.Create;
var
  Sound: TStackwellSound;
begin
  inherited Create;
  FPlayer := TSoundEffectPlayer.Create;
  for Sound := Low(TStackwellSound) to High(TStackwellSound) do
    FIds[Sound] := FPlayer.AddRecipes(StackwellSoundLayers(Sound));
end;

destructor TStackwellSounds.Destroy;
begin
  FPlayer.Free;
  inherited Destroy;
end;

function TStackwellSounds.GetEnabled: Boolean;
begin
  Result := not FPlayer.Muted;
end;

procedure TStackwellSounds.SetEnabled(Value: Boolean);
begin
  FPlayer.Muted := not Value;
end;

procedure TStackwellSounds.Play(Sound: TStackwellSound; Volume: Single);
begin
  FPlayer.Play(FIds[Sound], Volume);
end;

procedure TStackwellSounds.PlayEvents(Events: TGameEvents; Rows: LongInt);
const
  ClearSounds: array[1..4] of TStackwellSound = (SoundClear1, SoundClear2, SoundClear3, SoundClear4);
begin
  if EventGameOver in Events then
  begin
    Play(SoundOver);
    Exit;
  end;
  if EventHold in Events then
    Play(SoundHold);
  if EventTurn in Events then
    Play(SoundTurn)
  else if EventTurnRefused in Events then
    Play(SoundRefused, 0.6);
  if EventMove in Events then
    Play(SoundMove);
  if EventHardDrop in Events then
    Play(SoundDrop)
  else if EventLock in Events then
    Play(SoundLock);
  if (EventClear in Events) and (Rows >= 1) and (Rows <= 4) then
    Play(ClearSounds[Rows]);
  if EventCleanWell in Events then
    Play(SoundCleanWell)
  else if EventLevelUp in Events then
    Play(SoundLevel);
end;

procedure TStackwellSounds.Suspend;
begin
  FPlayer.Suspend;
end;

procedure TStackwellSounds.Resume;
begin
  FPlayer.Resume;
end;

end.
