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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The sound effect player: short sounds (Audio.SoundEffects, or any
  mono float samples at SoundEffectRate) fired and forgotten, several at
  once, each at a volume and a place between the speakers.

  It runs a voice engine (Audio.Engine) of its own on the default
  output, with a pool of source voices: Play takes a voice that has
  finished and queues the sound on it; when every voice is busy the
  sound is left out. The engine keeps little sound waiting in the device
  (SetEngineLatency), so a sound is heard close to when it was asked
  for. Without a sound device the player is silent and Available is
  False; nothing else changes for the program.

  Suspend stops the engine (a paused game wakes nothing); Resume starts
  it again. Calls are made from one thread, the program's.
}
unit Audio.EffectPlayer;

{$mode objfpc}

interface

uses
  Audio.SoundEffects,
  Audio.Voices,
  Audio.Engine;

const
  EffectVoiceCount = 16;
  EffectLatencyMilliseconds = 40;

type
  TSoundEffectPlayer = class
  private
    FEngine: PAudioEngine;
    FMaster: PAudioVoice;
    FVoices: array[0..EffectVoiceCount - 1] of PAudioVoice;
    FSounds: array of TSoundSamples;
    FMuted: Boolean;
    FVolume: Single;
    FSuspended: Boolean;
    function IdleVoice: PAudioVoice;
  public
    { Opens the default output (silent if there is none). }
    constructor Create;
    destructor Destroy; override;
    { Keeps Samples and returns the number Play knows them by. }
    function AddSound(const Samples: TSoundSamples): LongInt;
    { Renders the layers (Audio.SoundEffects) and adds them. }
    function AddRecipes(const Layers: array of TSoundRecipe): LongInt;
    { Volume 0 to 1 (times the player's); Pan -1 (left) to 1 (right). }
    procedure Play(Sound: LongInt; Volume: Single = 1; Pan: Single = 0);
    procedure Suspend;
    procedure Resume;
    function Available: Boolean;
    property Muted: Boolean read FMuted write FMuted;
    property Volume: Single read FVolume write FVolume;
  end;

implementation

uses
  Audio.Device,
  Audio.Formats;

constructor TSoundEffectPlayer.Create;
var
  Format: TAudioFormat;
  Callbacks: TVoiceCallbacks;
  Index: LongInt;
begin
  inherited Create;
  FVolume := 1;
  if CreateAudioEngine('', False, FEngine) <> 0 then
  begin
    FEngine := nil;
    Exit;
  end;
  if CreateMasteringVoice(FEngine, 2, SoundEffectRate, FMaster) <> 0 then
  begin
    DestroyAudioEngine(FEngine);
    FEngine := nil;
    Exit;
  end;
  Format.Rate := SoundEffectRate;
  Format.Channels := 1;
  Format.Kind := SampleFloat32;
  FillChar(Callbacks, SizeOf(Callbacks), 0);
  for Index := 0 to EffectVoiceCount - 1 do
    if CreateSourceVoice(FEngine, Format, 1, Callbacks, [], FVoices[Index]) <> 0 then
      FVoices[Index] := nil;
  SetEngineLatency(FEngine, EffectLatencyMilliseconds);
  StartAudioEngine(FEngine);
end;

destructor TSoundEffectPlayer.Destroy;
begin
  if FEngine <> nil then
    DestroyAudioEngine(FEngine);
  inherited Destroy;
end;

function TSoundEffectPlayer.Available: Boolean;
begin
  Result := FEngine <> nil;
end;

function TSoundEffectPlayer.AddSound(const Samples: TSoundSamples): LongInt;
begin
  Result := Length(FSounds);
  SetLength(FSounds, Result + 1);
  FSounds[Result] := Copy(Samples);
end;

function TSoundEffectPlayer.AddRecipes(const Layers: array of TSoundRecipe): LongInt;
begin
  { Rendering costs time; without a device there is nothing to render
    for, but the numbers still count up. }
  if FEngine = nil then
  begin
    Result := Length(FSounds);
    SetLength(FSounds, Result + 1);
    Exit;
  end;
  Result := AddSound(RenderSoundLayers(Layers, SoundEffectRate));
end;

function TSoundEffectPlayer.IdleVoice: PAudioVoice;
var
  Index: LongInt;
  State: TVoiceState;
begin
  for Index := 0 to EffectVoiceCount - 1 do
    if FVoices[Index] <> nil then
    begin
      GetVoiceState(FVoices[Index], State);
      if State.BuffersQueued = 0 then
        Exit(FVoices[Index]);
    end;
  Result := nil;
end;

procedure TSoundEffectPlayer.Play(Sound: LongInt; Volume: Single; Pan: Single);
var
  Voice: PAudioVoice;
  Buffer: TAudioBuffer;
  Left: Single;
  Right: Single;
begin
  if (FEngine = nil) or FMuted or FSuspended or (Sound < 0) or (Sound > High(FSounds)) or
    (Length(FSounds[Sound]) = 0) then
    Exit;
  Voice := IdleVoice;
  if Voice = nil then
    Exit;
  if Pan < -1 then
    Pan := -1;
  if Pan > 1 then
    Pan := 1;
  { Equal power across the speakers, near enough. }
  Left := Sqrt((1 - Pan) / 2);
  Right := Sqrt((1 + Pan) / 2);
  SetOutputMatrix(Voice, nil, [Left, Right], CommitNow);
  SetVolume(Voice, Volume * FVolume, CommitNow);
  FillChar(Buffer, SizeOf(Buffer), 0);
  Buffer.Data := @FSounds[Sound][0];
  Buffer.ByteCount := Length(FSounds[Sound]) * SizeOf(Single);
  Buffer.Flags := BufferEndOfStream;
  SubmitSourceBuffer(Voice, Buffer);
  StartVoice(Voice, CommitNow);
end;

procedure TSoundEffectPlayer.Suspend;
begin
  if (FEngine = nil) or FSuspended then
    Exit;
  FSuspended := True;
  StopAudioEngine(FEngine);
end;

procedure TSoundEffectPlayer.Resume;
begin
  if (FEngine = nil) or not FSuspended then
    Exit;
  FSuspended := False;
  StartAudioEngine(FEngine);
end;

end.
