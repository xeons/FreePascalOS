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
  The machine's settings the service keeps for the next boot, in the
  system's settings (libconfiguration, /etc/settings):

    Time/Zone             the time zone's name (Europe/Berlin)
    Time/HardwareClockLocalTime
                          true: the battery backed clock keeps local
                          time (SystemSettings.Clock)
    Sound/N/Volume        output N's volume, 0-100
    Sound/N/Muted         whether output N is muted
    Sound/DefaultOutput   the default output's number
    Sound/Equalizer/IDENTITY/ROUTE/Text, .../Preset
                          an output's equalizer on a route, by what the
                          output is (SystemSettings.Equalizers)
    Appearance/Theme      the theme's key (contour, contour-dark, sunrise, classic)
    Appearance/Accent     the accent: a preset's name (blue) or #rrggbb
    Power/Profile         the power profile: performance, balanced or
                          power-saver (powerstat --profile keeps it)
    Power/MinimumLevel    the range the processors' clock requests are
    Power/MaximumLevel    held within (0-1024; Control Panel, Power)
    FileSystems/NAME/AllowWrite
                          true: volumes of the format NAME (NTFS), one
                          the kernel keeps read-only by default, may be
                          written (FileSystem.WritePolicy); only read,
                          set with "settings" as root
    Display/Brightness    the backlight's level (0-1000), Power/ChargeLimit
    Power/LidAction       the battery's charge limit (50-100) and what
                          closing the lid does (SystemSettings.Platform)
    Keyboard/...          the console's (and the login window's)
                          keyboard layouts, switching keys and repeat
                          (Configuration.KeyboardSettings; keymap=LAYOUT
                          on the kernel's command line when none are
                          kept)

  At start the service gives the kernel what is kept (the kernel starts
  in UTC, every output at its driver's volume, the first output the
  default), and every change it makes is kept here as it is made.
}
unit SystemSettings.Remembered;

{$mode objfpc}
{$H+}

interface

{ Gives the kernel the kept zone, the battery backed clock's offset, volumes, mutes, default output, power
  settings, file system write policy and keyboard layouts. }
procedure ApplyRememberedSettings;

{ Each returns the settings' write error (ErrorNone if kept). }
function RememberTimeZone(const Name: string): LongInt;
function RememberOutput(Output: Integer; Volume: LongWord; Muted: Boolean): LongInt;
function RememberDefaultOutput(Output: Integer): LongInt;
function RememberTheme(const Key: string): LongInt;
function RememberAccent(const Accent: string): LongInt;
function RememberPowerProfile(Profile: LongWord): LongInt;
function RememberPerformanceLimits(Minimum, Maximum: LongWord): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.KeyboardSettings,
  Sys.Keyboard,
  Sys.KernelOptions,
  Sys.LocalTime,
  Sys.Mounts,
  Sys.Processors,
  Sys.TimeZones,
  Audio.Outputs,
  SystemSettings.Platform,
  SystemSettings.Clock,
  SystemSettings.Equalizers,
  SystemSettings.Report;

const
  TimeZoneSetting = 'Time/Zone';
  DefaultOutputSetting = 'Sound/DefaultOutput';
  ThemeSetting = 'Appearance/Theme';
  AccentSetting = 'Appearance/Accent';
  FileSystemsGroup = 'FileSystems';
  AllowWriteKey = 'AllowWrite';

function VolumeSetting(Output: Integer): string;
begin
  Result := Format('Sound/%d/Volume', [Output]);
end;

function MutedSetting(Output: Integer): string;
begin
  Result := Format('Sound/%d/Muted', [Output]);
end;

procedure ApplyTimeZone(Store: TSettings);
var
  Name: string;
begin
  Name := Store.ReadString(TimeZoneSetting, '');
  if Name = '' then
    Exit;
  if SetSystemTimeZone(Name) = ErrorNone then
    Say('time zone ' + Name)
  else
    Say('the kept time zone ' + Name + ' is not known: staying in UTC');
end;

procedure ApplyOutputs(Store: TSettings);
var
  Output: Integer;
  State: TAudioOutputState;
  Volume: Int64;
  Muted: Boolean;
  DefaultOutput: Int64;
begin
  Output := 0;
  while DescribeAudioOutput(Output, State) do
  begin
    { A volume not kept (or out of range) leaves the driver's. }
    Volume := Store.ReadInteger(VolumeSetting(Output), -1);
    Muted := Store.ReadBoolean(MutedSetting(Output), False);
    if (Volume >= 0) and (Volume <= 100) then
    begin
      SetAudioOutputVolume(Output, LongWord(Volume));
      SetAudioOutputMuted(Output, Muted);
      Say(Format('sound output %d volume %d%s', [Output, Volume, BoolToStr(Muted, ', muted', '')]));
    end;
    Inc(Output);
  end;
  DefaultOutput := Store.ReadInteger(DefaultOutputSetting, -1);
  if (DefaultOutput >= 0) and (DefaultOutput < MaximumAudioOutputs) and
     (SetDefaultAudioOutput(Integer(DefaultOutput)) = ErrorNone) then
    Say(Format('default sound output %d', [DefaultOutput]));
end;

procedure ApplyPowerProfile(Store: TSettings);
var
  Name: string;
  Profile: LongWord;
begin
  Name := Store.ReadString('Power/Profile', '');
  if Name = '' then
    Exit;
  if ParsePowerProfile(Name, Profile) and (SetPowerProfile(Profile) = 0) then
    Say('power profile ' + Name)
  else
    Say('the kept power profile ' + Name + ' is not known: staying balanced');
end;

procedure ApplyPerformanceLimits(Store: TSettings);
var
  Minimum, Maximum: Int64;
begin
  Minimum := Store.ReadIntegerWithin('Power/MinimumLevel', 0, 0, PerformanceLevelScale);
  Maximum := Store.ReadIntegerWithin('Power/MaximumLevel', PerformanceLevelScale, 0, PerformanceLevelScale);
  if (Minimum = 0) and (Maximum = PerformanceLevelScale) then
    Exit;
  if SetPerformanceLimits(LongWord(Minimum), LongWord(Maximum)) = 0 then
    Say(Format('performance limits %d-%d', [Minimum, Maximum]))
  else
    Say(Format('the kept performance limits %d-%d were refused', [Minimum, Maximum]));
end;

{ FileSystems/NAME/AllowWrite: only "true" changes anything (the kernel
  starts with every such format read-only, or as fswrite= says). }
procedure ApplyWritePolicies(Store: TSettings);
var
  Name: string;
  Error: LongInt;
begin
  for Name in Store.ListSections(FileSystemsGroup) do
  begin
    if not Store.ReadBoolean(FileSystemsGroup + '/' + Name + '/' + AllowWriteKey, False) then
      Continue;
    Error := SetFileSystemWritePolicy(LowerCase(Name), True);
    if Error = ErrorNone then
      Say('writing ' + Name + ' volumes allowed')
    else
      Say(Format('writing %s volumes cannot be allowed (error %d)', [Name, Error]));
  end;
end;

{ The kept keyboard settings, or the layout keymap= names: the kernel
  starts with its own US layout, which stays when neither is there. }
procedure ApplyKeyboard(Store: TSettings);
var
  Settings: TKeyboardSettings;
  Problem: string;
  BootLayout: string;
begin
  if (Store.ListKeys(KeyboardSettingsGroup) = nil) and not GetKernelOption(BootLayoutOption, BootLayout) then
    Exit;
  Settings := RememberedKeyboardSettings(Store);
  if SetKeyboardSettings(Settings, Problem) = 0 then
    Say(Format('keyboard layout %s, layouts %s, switch %s', [Settings.Layout,
      JoinLayoutNames(SwitchListOf(Settings)), SwitchKeysName(Settings.SwitchKeys)]))
  else
    Say('the kept keyboard layout ' + Settings.Layout + ' cannot be read: ' + Problem);
  if (Problem <> '') then
    Say('keyboard layouts: ' + Problem);
end;

procedure ApplyRememberedSettings;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  ApplyTimeZone(Store);
  { Right after the zone, which it may need: the clock is right from
    here on. }
  ApplyHardwareClock(Store);
  ApplyOutputs(Store);
  ApplyEqualizers;
  ApplyPowerProfile(Store);
  ApplyPerformanceLimits(Store);
  ApplyWritePolicies(Store);
  ApplyKeyboard(Store);
  ApplyPlatformSettings(Store);
  Store.Free;
end;

function Keep(Store: TSettings): LongInt;
begin
  Result := Store.Flush;
  Store.Free;
end;

function RememberTimeZone(const Name: string): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteString(TimeZoneSetting, Name, ScopeSystem);
  Result := Keep(Store);
end;

function RememberOutput(Output: Integer; Volume: LongWord; Muted: Boolean): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteInteger(VolumeSetting(Output), Volume, ScopeSystem);
  Store.WriteBoolean(MutedSetting(Output), Muted, ScopeSystem);
  Result := Keep(Store);
end;

function RememberDefaultOutput(Output: Integer): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteInteger(DefaultOutputSetting, Output, ScopeSystem);
  Result := Keep(Store);
end;

function RememberAccent(const Accent: string): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteString(AccentSetting, Accent, ScopeSystem);
  Result := Keep(Store);
end;

function RememberTheme(const Key: string): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteString(ThemeSetting, Key, ScopeSystem);
  Result := Keep(Store);
end;

function RememberPowerProfile(Profile: LongWord): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteString('Power/Profile', PowerProfileName(Profile), ScopeSystem);
  Result := Keep(Store);
end;

function RememberPerformanceLimits(Minimum, Maximum: LongWord): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  Store.WriteInteger('Power/MinimumLevel', Minimum, ScopeSystem);
  Store.WriteInteger('Power/MaximumLevel', Maximum, ScopeSystem);
  Result := Keep(Store);
end;

end.
