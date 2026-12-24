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
  The outputs' equalizers: kept in the system's settings by the
  output's identity and route (Audio.OutputEqualizers), given to the
  kernel at start, for every output there is, and again for an output
  that comes later (a Bluetooth controller or a USB headset that
  appears while the system runs, found by FollowAudioOutputs, which
  the service runs every few seconds), and changed by
  SystemRequestSetEqualizer (anyone, as the volume). A route with
  nothing kept gets its default preset (Audio.EqualizerPresets). Logged:
    [systemsettings] sound output 0 speaker equalizer: Framework 16 speakers
}
unit SystemSettings.Equalizers;

{$mode objfpc}
{$H+}

interface

uses
  Sys.SystemSettings;

const
  { How often outputs that came are looked for. }
  OutputCheckMilliseconds = 3000;

{ Gives every output's kept (or default) equalizers to the kernel. }
procedure ApplyEqualizers;
{ The same for outputs that came, or came again, since. }
procedure FollowAudioOutputs;
function SetEqualizerRequest(const Request: TSystemSettingsRequest): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Configuration.Settings,
  Configuration.Locations,
  Audio.Outputs,
  Audio.EqualizerDesign,
  Audio.EqualizerPresets,
  Audio.OutputEqualizers,
  SystemSettings.Report;

const
  TextKey = 'Text';
  PresetKey = 'Preset';

var
  { What each output was when its equalizers were given ('' none). }
  AppliedIdentities: array[0..MaximumAudioOutputs - 1] of string;

{ The routes an output can have: the HD Audio codec's three, or the
  main one. }
function RoutesOf(const Identity: string): TStringArray;
begin
  if Copy(Identity, 1, 7) = 'hdaudio' then
    Result := ['speaker', 'headphones', 'lineout']
  else
    Result := ['main'];
end;

procedure ApplyOutput(Store: TSettings; Number: Integer);
var
  Identity, Section, Text, Preset: string;
  RouteText: string;
  Route: LongWord;
  Settings: TEqualizerSettings;
  Error: LongInt;
begin
  Identity := OutputEqualizerIdentity(Number);
  AppliedIdentities[Number] := Identity;
  if Identity = '' then
    Exit;
  for RouteText in RoutesOf(Identity) do
  begin
    RouteFromKey(RouteText, Route);
    Section := EqualizerSettingSection(Identity, Route);
    Text := Store.ReadString(Section + '/' + TextKey, '');
    Preset := Store.ReadString(Section + '/' + PresetKey, '');
    if Text = '' then
    begin
      Preset := DefaultPresetName(AudioOutputHardwareId(Number), Route);
      FindBuiltInPreset(Preset, Settings);
      Text := EqualizerText(Settings);
    end;
    if Preset = '' then
      Preset := 'made by hand';
    { Flat everywhere is the kernel's own: nothing to say. }
    if Text = EqualizerText(FlatEqualizer) then
      Continue;
    Error := ApplyOutputEqualizerText(Number, Route, Text);
    if Error = ErrorNone then
      Say(Format('sound output %d %s equalizer: %s', [Number, RouteText, Preset]))
    else
      Say(Format('sound output %d %s: the kept equalizer was refused (error %d)', [Number, RouteText, Error]));
  end;
end;

procedure ApplyEqualizers;
var
  Store: TSettings;
  Number: Integer;
begin
  Store := OpenSystemSettings;
  for Number := 0 to MaximumAudioOutputs - 1 do
    ApplyOutput(Store, Number);
  Store.Free;
end;

procedure FollowAudioOutputs;
var
  Number: Integer;
  Present: Boolean;
  Store: TSettings;
begin
  Store := nil;
  for Number := 0 to MaximumAudioOutputs - 1 do
  begin
    { Only the device file's presence is looked at each time: opening
      it is a stream in the mixer. }
    Present := FileExists(AudioOutputPath(Number));
    if not Present then
      AppliedIdentities[Number] := ''
    else if AppliedIdentities[Number] = '' then
    begin
      if Store = nil then
        Store := OpenSystemSettings;
      ApplyOutput(Store, Number);
    end;
  end;
  Store.Free;
end;

function SetEqualizerRequest(const Request: TSystemSettingsRequest): LongInt;
var
  Store: TSettings;
  Identity, Section, Text, Preset: string;
  Settings: TEqualizerSettings;
  Number: Integer;
begin
  Number := Integer(Request.Output);
  if (Request.Output >= MaximumAudioOutputs) or (Request.PlatformValue >= AudioRouteCount) then
    Exit(ErrorInvalidArgument);
  Text := string(PChar(@Request.Text[0]));
  Preset := string(PChar(@Request.FullName[0]));
  if not ParseEqualizerText(Text, Settings) then
    Exit(ErrorInvalidArgument);
  Identity := OutputEqualizerIdentity(Number);
  if Identity = '' then
    Exit(ErrorNotFound);
  Result := ApplyOutputEqualizer(Number, Request.PlatformValue, Settings);
  if Result <> ErrorNone then
    Exit;
  Section := EqualizerSettingSection(Identity, Request.PlatformValue);
  Store := OpenSystemSettings;
  Store.WriteString(Section + '/' + TextKey, EqualizerText(Settings), ScopeSystem);
  Store.WriteString(Section + '/' + PresetKey, Preset, ScopeSystem);
  Result := Store.Flush;
  Store.Free;
  if Preset = '' then
    Preset := EqualizerText(Settings);
  if Result = ErrorNone then
    Say(Format('sound output %d %s equalizer %s kept', [Number, RouteKey(Request.PlatformValue), Preset]));
end;

end.
