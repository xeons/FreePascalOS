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
  equalizer - show or set the sound outputs' equalizers

  equalizer list
  equalizer show [-o N] [-R ROUTE]
  equalizer preset [-o N] [-R ROUTE] NAME
  equalizer set [-o N] [-R ROUTE] on|off PREAMP [limit] [BAND...]
  equalizer response [-o N] [-R ROUTE]

  list      the presets: the built-in ones, then the user's own (kept by
            the Control Panel's Sound page)
  show      the equalizer an output has on a route: the preset's name and
            the text form
  preset    gives the route a preset
  set       gives it an equalizer by hand, in the text form: on or off,
            the preamp in dB, "limit" for the limiter, and up to ten
            bands KIND:HZ:DB:Q, KIND one of pk (peaking), ls and hs
            (low and high shelf), lp and hp (low and high pass)
  response  the designed response from 20 Hz to 20 kHz, a line a third
            of an octave

  The output is the default one unless -o names another; the route is
  where it sounds now unless -R names one (speaker, headphones, lineout,
  main). Changes go through the system settings service, which gives
  them to the kernel and keeps them (Sound/Equalizer/...).

    equalizer preset "Framework 16 speakers"
    equalizer set -R headphones on -4 limit ls:100:4:0.71
}
program equalizer;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.SystemSettings,
  Util.CommandLine,
  Util.Messages,
  Util.Numbers,
  Sys.Streams,
  Util.SystemRequests,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.EqualizerPresets,
  Audio.Outputs,
  Audio.EqualizerDesign,
  Audio.EqualizerPresets,
  Audio.OutputEqualizers;

const
  Usage = 'Usage: equalizer list'#10 +
    '       equalizer show [-o N] [-R ROUTE]'#10 +
    '       equalizer preset [-o N] [-R ROUTE] NAME'#10 +
    '       equalizer set [-o N] [-R ROUTE] on|off PREAMP [limit] [KIND:HZ:DB:Q...]'#10 +
    '       equalizer response [-o N] [-R ROUTE]'#10 +
    'Show or set a sound output''s equalizer (KIND: pk, ls, hs, lp, hp).'#10;

  OptionOutput = 1;
  OptionRoute = 2;

var
  Output: Integer;
  Route: LongWord;

procedure Check(Error: LongInt; const What: string);
begin
  if Error <> ErrorNone then
    FailWithError(1, Error, What);
end;

procedure ListPresets;
var
  Index: Integer;
  Preset: TUserEqualizerPreset;
begin
  for Index := 0 to BuiltInPresetCount - 1 do
    PrintString(BuiltInPresetName(Index) + #10);
  for Preset in LoadUserEqualizerPresets do
    PrintString(Preset.Name + ' (yours)'#10);
end;

{ What is kept for the output's route, or its default. }
procedure KeptEqualizer(out Text, Preset: string);
var
  Store: TSettings;
  Section: string;
  Settings: TEqualizerSettings;
begin
  Section := EqualizerSettingSection(OutputEqualizerIdentity(Output), Route);
  Store := OpenSystemSettings;
  Text := Store.ReadString(Section + '/Text', '');
  Preset := Store.ReadString(Section + '/Preset', '');
  Store.Free;
  if Text = '' then
  begin
    Preset := DefaultPresetName(AudioOutputHardwareId(Output), Route);
    FindBuiltInPreset(Preset, Settings);
    Text := EqualizerText(Settings);
  end;
end;

procedure Show;
var
  Text, Preset: string;
begin
  KeptEqualizer(Text, Preset);
  if Preset = '' then
    Preset := 'made by hand';
  PrintString(Format('output %d %s (%s): %s'#10'%s'#10, [Output, RouteKey(Route),
    OutputEqualizerIdentity(Output), Preset, Text]));
end;

procedure Response;
var
  Text, Preset: string;
  Settings: TEqualizerSettings;
  Step: Integer;
  Frequency: Double;
begin
  KeptEqualizer(Text, Preset);
  ParseEqualizerText(Text, Settings);
  for Step := 0 to 30 do
  begin
    Frequency := 20 * Exp(Step * Ln(1000) / 30);
    PrintString(Format('%6.0f Hz %6.2f dB'#10, [Frequency, EqualizerResponse(Settings, Frequency)]));
  end;
end;

procedure Send(const Settings: TEqualizerSettings; const Preset: string);
var
  Request: TSystemSettingsRequest;
begin
  Request := NewSystemSettingsRequest(SystemRequestSetEqualizer);
  Request.Output := LongWord(Output);
  Request.PlatformValue := Route;
  SetRequestText(Request.Text, EqualizerText(Settings));
  SetRequestText(Request.FullName, Preset);
  Check(SendSystemRequest(Request, False), 'setting the equalizer');
end;

procedure UsePreset(const Name: string);
var
  Settings: TEqualizerSettings;
  Text: string;
begin
  if not FindBuiltInPreset(Name, Settings) and
     not (FindUserEqualizerPresetText(Name, Text) and ParseEqualizerText(Text, Settings)) then
    Fail(1, 'there is no preset ' + Name + ' (equalizer list shows them)');
  Send(Settings, Name);
end;

procedure SetByHand(CommandLine: TCommandLine);
var
  Text: string;
  Index: Integer;
  Settings: TEqualizerSettings;
begin
  Text := '';
  for Index := 1 to CommandLine.OperandCount - 1 do
    Text := Text + ' ' + CommandLine.Operands[Index];
  if not ParseEqualizerText(Trim(Text), Settings) then
    FailWithUsageHint('not an equalizer: ' + Trim(Text));
  Send(Settings, '');
end;

var
  CommandLine: TCommandLine;
  Code: Integer;
  Value: string;
  Number: Int64;
  RouteGiven: Boolean;
  Action: string;
  State: TAudioOutputState;
begin
  Output := -1;
  RouteGiven := False;
  Route := AudioRouteMain;
  CommandLine := TCommandLine.Create([CommandOption('o', 'output', True, OptionOutput),
    CommandOption('R', 'route', True, OptionRoute)], Usage);
  while CommandLine.NextOption(Code, Value) do
    case Code of
      OptionOutput:
        begin
          if not ParseDecimal(Value, Number) or (Number < 0) or (Number >= MaximumAudioOutputs) then
            FailWithUsageHint(Format('the output must be a number from 0 to %d', [MaximumAudioOutputs - 1]));
          Output := Integer(Number);
        end;
      OptionRoute:
        begin
          if not RouteFromKey(Value, Route) then
            FailWithUsageHint('the route is speaker, headphones, lineout or main');
          RouteGiven := True;
        end;
    end;
  if CommandLine.OperandCount = 0 then
    FailWithUsageHint('say what to do');
  Action := CommandLine.Operands[0];
  if Action = 'list' then
  begin
    ListPresets;
    Halt(0);
  end;
  if Output < 0 then
    Output := DefaultAudioOutput;
  if not DescribeAudioOutput(Output, State) then
    Fail(1, Format('there is no sound output %d', [Output]));
  if not RouteGiven then
    Route := AudioOutputRoute(Output);
  if Action = 'show' then
    Show
  else if Action = 'response' then
    Response
  else if Action = 'preset' then
  begin
    if CommandLine.OperandCount <> 2 then
      FailWithUsageHint('preset takes one name (in quotes if it has spaces)');
    UsePreset(CommandLine.Operands[1]);
  end
  else if Action = 'set' then
    SetByHand(CommandLine)
  else
    FailWithUsageHint('unknown action ' + Action);
end.
