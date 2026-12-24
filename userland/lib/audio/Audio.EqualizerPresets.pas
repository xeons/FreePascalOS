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
  The equalizer's built-in presets, and which one an output starts with.

  Flat is every output's, except the Framework Laptop 16's built-in
  speakers: their codec (Realtek ALC295, subsystem f111:0006, the
  hardware id the kernel gives) starts with "Framework 16 speakers".
  That preset is Framework's own EasyEffects preset for the laptop
  (github.com/FrameworkComputer/linux-docs, easy-effects/
  fw16-easy-effects.json) as far as a static equalizer can carry it:
  its high-pass at 100 Hz (RLC, slope x1: second order), its
  multiband compressor's makeup gains as the bands' levels below their
  thresholds (+5 dB under 250 Hz, 0 dB to 1250 Hz, +1.5 dB to 5 kHz,
  +5 dB above), its -3 dB input gain as the preamp, and its limiter.
  The compressor itself, the bass enhancer's harmonics and the stereo
  widening are not equalizing and are left out.

  The others are general: "Laptop speakers" (small drivers: no deep
  bass to strain them, less boxiness, more presence and air), bass and
  treble boosts, "Voice" (speech forward), "Loudness" (both ends lifted,
  as quiet listening needs). Each boosting preset lowers the preamp so
  the loudest band stays at about 0 dB and turns the limiter on.
}
unit Audio.EqualizerPresets;

{$mode objfpc}{$H+}

interface

uses
  Abi.SystemCalls,
  Audio.EqualizerDesign;

const
  FlatPresetName = 'Flat';
  FrameworkPresetName = 'Framework 16 speakers';
  { The Framework Laptop 16's codec: Realtek ALC295, subsystem f111:0006. }
  FrameworkLaptop16HardwareId = QWord($10EC0295F1110006);

{ How many built-in presets there are, and each one's name. }
function BuiltInPresetCount: Integer;
function BuiltInPresetName(Index: Integer): string;
{ The built-in preset of that name (case matters); False if none. }
function FindBuiltInPreset(const Name: string; out Settings: TEqualizerSettings): Boolean;
{ The preset an output starts with on Route, by its hardware id
  (ControlAudioGetHardwareId). }
function DefaultPresetName(HardwareId: QWord; Route: LongWord): string;

implementation

const
  PresetTexts: array[0..6] of record
    Name: string;
    Text: string;
  end = (
    (Name: FlatPresetName; Text: 'off 0'),
    (Name: 'Laptop speakers';
     Text: 'on -4 limit hp:120:0:0.71 pk:300:-2:1 pk:3000:2.5:1 hs:8000:3:0.71'),
    (Name: FrameworkPresetName;
     Text: 'on -3 limit hp:100:0:0.71 ls:250:5:0.71 pk:2500:1.5:0.67 hs:5000:5:0.71'),
    (Name: 'Bass boost'; Text: 'on -6 limit ls:100:6:0.71'),
    (Name: 'Treble boost'; Text: 'on -6 limit hs:6000:6:0.71'),
    (Name: 'Voice'; Text: 'on -4 limit hp:100:0:0.71 pk:300:-2:1 pk:2500:4:1 pk:5000:2:1.4'),
    (Name: 'Loudness'; Text: 'on -6 limit ls:100:6:0.71 hs:8000:4:0.71'));

function BuiltInPresetCount: Integer;
begin
  Result := Length(PresetTexts);
end;

function BuiltInPresetName(Index: Integer): string;
begin
  if (Index < 0) or (Index >= Length(PresetTexts)) then
    Exit('');
  Result := PresetTexts[Index].Name;
end;

function FindBuiltInPreset(const Name: string; out Settings: TEqualizerSettings): Boolean;
var
  Index: Integer;
begin
  Settings := FlatEqualizer;
  for Index := 0 to High(PresetTexts) do
    if PresetTexts[Index].Name = Name then
      Exit(ParseEqualizerText(PresetTexts[Index].Text, Settings));
  Result := False;
end;

function DefaultPresetName(HardwareId: QWord; Route: LongWord): string;
begin
  if (HardwareId = FrameworkLaptop16HardwareId) and (Route = AudioRouteSpeaker) then
    Result := FrameworkPresetName
  else
    Result := FlatPresetName;
end;

end.
