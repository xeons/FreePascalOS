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
  The outputs' equalizers as they are kept: by what the output is, not
  by its number (a Bluetooth or USB output's number depends on when it
  came), and by route.

  An output's identity is its kind with the hardware id the kernel
  gives, if there is one: hdaudio-10ec0295f1110006 for the Framework
  Laptop 16's codec, bluetooth, hdmi, usb. The system settings service
  keeps each route's equalizer as

    Sound/Equalizer/IDENTITY/ROUTE/Text     the text form (Audio.EqualizerDesign)
    Sound/Equalizer/IDENTITY/ROUTE/Preset   the preset's name, "" if made by hand

  and gives them to the kernel at start and when an output comes; a
  route with nothing kept gets its default preset (Flat, but for the
  Framework 16's speakers: Audio.EqualizerPresets).
}
unit Audio.OutputEqualizers;

{$mode objfpc}{$H+}

interface

uses
  Audio.EqualizerDesign;

const
  EqualizerSettingsSection = 'Sound/Equalizer';

{ What output Number is, for its kept equalizers ('' if there is no
  such output). }
function OutputEqualizerIdentity(Number: Integer): string;
{ Sound/Equalizer/IDENTITY/ROUTE. }
function EqualizerSettingSection(const Identity: string; Route: LongWord): string;
{ Gives output Number's route Route the equalizer Settings. ErrorNone,
  ErrorInvalidArgument if it cannot be made, or the kernel's error. }
function ApplyOutputEqualizer(Number: Integer; Route: LongWord; const Settings: TEqualizerSettings): LongInt;
{ The same from the text form. }
function ApplyOutputEqualizerText(Number: Integer; Route: LongWord; const Text: string): LongInt;

implementation

uses
  Abi.SystemCalls,
  Audio.Outputs;

function HexDigits(Value: QWord): string;
const
  Digits: array[0..15] of Char = '0123456789abcdef';
var
  Index: Integer;
begin
  SetLength(Result, 16);
  for Index := 16 downto 1 do
  begin
    Result[Index] := Digits[Value and $F];
    Value := Value shr 4;
  end;
end;

function KindKey(Kind: LongWord): string;
begin
  case Kind of
    AudioOutputKindHdAudio: Result := 'hdaudio';
    AudioOutputKindAc97: Result := 'ac97';
    AudioOutputKindUsb: Result := 'usb';
    AudioOutputKindHdmi: Result := 'hdmi';
    AudioOutputKindBluetooth: Result := 'bluetooth';
  else
    Result := 'output';
  end;
end;

function OutputEqualizerIdentity(Number: Integer): string;
var
  State: TAudioOutputState;
  HardwareId: QWord;
begin
  if not DescribeAudioOutput(Number, State) then
    Exit('');
  Result := KindKey(State.Kind);
  HardwareId := AudioOutputHardwareId(Number);
  if HardwareId <> 0 then
    Result := Result + '-' + HexDigits(HardwareId);
end;

function EqualizerSettingSection(const Identity: string; Route: LongWord): string;
begin
  Result := EqualizerSettingsSection + '/' + Identity + '/' + RouteKey(Route);
end;

function ApplyOutputEqualizer(Number: Integer; Route: LongWord; const Settings: TEqualizerSettings): LongInt;
var
  Kernel: TAbiAudioEqualizer;
begin
  if not KernelEqualizer(Settings, Route, Kernel) then
    Exit(ErrorInvalidArgument);
  Result := SetAudioOutputEqualizer(Number, Kernel);
end;

function ApplyOutputEqualizerText(Number: Integer; Route: LongWord; const Text: string): LongInt;
var
  Settings: TEqualizerSettings;
begin
  if not ParseEqualizerText(Text, Settings) then
    Exit(ErrorInvalidArgument);
  Result := ApplyOutputEqualizer(Number, Route, Settings);
end;

end.
