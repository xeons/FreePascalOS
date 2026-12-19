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
  The new system's own settings, written into its /etc/settings
  (libconfiguration's system scope, Configuration.Locations.
  OpenSystemSettingsOf) where the services and programs that use them
  read them:

    Time/Zone            the system settings service gives the kernel
                         this zone at every start (timezone, Control
                         Panel)
    Network/HostName     the network service sets the node name from it
    Keyboard/Layout,     the layouts, the first typed with
    Keyboard/Layouts     (Configuration.KeyboardSettings.
                         RememberKeyboardSettings, as
                         WriteKeyboardSettingsToRoot): the system settings
                         service gives them to the kernel at every start
                         (the console), the display server takes them
                         for the login window
    Regional/Language,   the language and country chosen; nothing reads
    Regional/Region      them yet but these notes and the first-boot
                         setup
    Regional/Measurement metric, or us for the countries that measure so
                         (Configuration.PageSetup reads it)
    Network/Interfaces/eth0/Method, .../Up
                         with the network "none": the first interface
                         is left down (the default is DHCP on every one)

  and /etc/hosts gets the new name for 127.0.1.1, as other systems keep
  it, so the machine's own name resolves without DNS.
}
unit Installation.SystemSettings;

{$mode objfpc}
{$H+}

interface

uses
  Sys.Keyboard,
  Installation.Plan,
  Installation.Progress;

const
  TimeZoneSetting = 'Time/Zone';
  HostNameSetting = 'Network/HostName';
  FirstInterfaceMethodSetting = 'Network/Interfaces/eth0/Method';
  FirstInterfaceUpSetting = 'Network/Interfaces/eth0/Up';
  LanguageSetting = 'Regional/Language';
  RegionSetting = 'Regional/Region';
  MeasurementSetting = 'Regional/Measurement';
  HostsFilePath = '/etc/hosts';

function WriteSystemSettings(constref Plan: TInstallationPlan; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;
{ The keyboard settings the plan's layouts make ("de,us": de typed
  with, both switched between). }
function KeyboardSettingsOfPlan(constref Plan: TInstallationPlan): TKeyboardSettings;
{ "us" for the countries that measure in inches (US, Liberia, Myanmar),
  else "metric". }
function MeasurementOfRegion(const Region: string): string;

implementation

uses
  SysUtils,
  Classes,
  Abi.SystemCalls,
  Configuration.Settings,
  Configuration.Locations,
  Configuration.KeyboardSettings,
  Installation.Files;

function KeyboardSettingsOfPlan(constref Plan: TInstallationPlan): TKeyboardSettings;
var
  Names: TStringArray;
begin
  Names := SplitLayoutNames(Plan.Settings.KeyboardLayout);
  if Length(Names) = 0 then
    Exit(DefaultKeyboardSettings);
  Result := NewKeyboardSettings(Names[0]);
  Result.Layouts := Names;
end;

function MeasurementOfRegion(const Region: string): string;
begin
  if (Region = 'US') or (Region = 'LR') or (Region = 'MM') then
    Result := 'us'
  else
    Result := 'metric';
end;

function WriteHostsFile(const TargetRoot, HostName: string; Reporter: TInstallationReporter): Boolean;
const
  OwnAddress = '127.0.1.1';
var
  Lines: TStringList;
  Index: Integer;
  Problem: string;
begin
  Lines := TStringList.Create;
  try
    if FileExists(TargetRoot + HostsFilePath) then
      Lines.LoadFromFile(TargetRoot + HostsFilePath);
    for Index := Lines.Count - 1 downto 0 do
      if Copy(Trim(Lines[Index]), 1, Length(OwnAddress)) = OwnAddress then
        Lines.Delete(Index);
    Lines.Add(OwnAddress + #9 + HostName);
    Result := WriteTextFile(TargetRoot + HostsFilePath, Lines.Text, Problem);
    if not Result then
      Reporter.Fail('cannot write ' + HostsFilePath + ': ' + Problem);
  finally
    Lines.Free;
  end;
end;

function WriteSystemSettings(constref Plan: TInstallationPlan; const TargetRoot: string;
  Reporter: TInstallationReporter): Boolean;
var
  Store: TSettings;
  Error: LongInt;
begin
  Result := False;
  Store := OpenSystemSettingsOf(TargetRoot);
  try
    Store.WriteString(TimeZoneSetting, Plan.Settings.TimeZone, ScopeSystem);
    Store.WriteString(HostNameSetting, Plan.Settings.HostName, ScopeSystem);
    RememberKeyboardSettings(Store, KeyboardSettingsOfPlan(Plan), ScopeSystem);
    Store.WriteString(LanguageSetting, Plan.Settings.Language, ScopeSystem);
    Store.WriteString(RegionSetting, Plan.Settings.Region, ScopeSystem);
    Store.WriteString(MeasurementSetting, MeasurementOfRegion(Plan.Settings.Region), ScopeSystem);
    if Plan.Settings.Network = NetworkNone then
    begin
      Store.WriteString(FirstInterfaceMethodSetting, NetworkNone, ScopeSystem);
      Store.WriteBoolean(FirstInterfaceUpSetting, False, ScopeSystem);
    end;
    Error := Store.Flush;
  finally
    Store.Free;
  end;
  if Error <> ErrorNone then
  begin
    Reporter.Fail('cannot write the new system''s settings (error ' + IntToStr(Error) + ')');
    Exit;
  end;
  Reporter.LogFormat('time zone %s, computer name %s, keyboard %s, language %s, region %s, network %s',
    [Plan.Settings.TimeZone, Plan.Settings.HostName, Plan.Settings.KeyboardLayout, Plan.Settings.Language,
    Plan.Settings.Region, Plan.Settings.Network]);
  Result := WriteHostsFile(TargetRoot, Plan.Settings.HostName, Reporter);
end;

end.
