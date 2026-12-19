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
  The keyboard's settings (group Keyboard), a user's over the system's:

    Keyboard/Layout       the layout typed with first ("de")
    Keyboard/Layouts      the layouts to switch between (["de", "us"]),
                          Layout among them
    Keyboard/SwitchKeys   alt-shift, ctrl-shift, super-space or none
    Keyboard/RepeatDelay  milliseconds before a held key repeats
    Keyboard/RepeatRate   repeats a second

  Missing ones are the machine's own: the layout the kernel option
  keymap= names at boot (if there is such a layout file), else US; the
  kernel's repeat; Alt+Shift.

  The system's are what the console types with and what the login window
  has: the system settings service gives them to the kernel at start
  (ApplySystemKeyboardSettings) and the display server at its own start.
  A user's are given by the session manager when they log in
  (Windowing.KeyboardSettings asks the display server).

  The installer sets the new system's with WriteKeyboardSettingsToRoot,
  and the live system's at once with ApplyKeyboardSettingsNow (root).
}
unit Configuration.KeyboardSettings;

{$mode objfpc}
{$H+}

interface

uses
  Sys.Keyboard,
  Configuration.Settings;

const
  KeyboardSettingsGroup = 'Keyboard';
  KeyboardLayoutSetting = 'Keyboard/Layout';
  KeyboardLayoutsSetting = 'Keyboard/Layouts';
  KeyboardSwitchKeysSetting = 'Keyboard/SwitchKeys';
  KeyRepeatDelaySetting = 'Keyboard/RepeatDelay';
  KeyRepeatRateSetting = 'Keyboard/RepeatRate';
  BootLayoutOption = 'keymap';

{ The machine's own: the boot's layout (keymap=, else us), Alt+Shift and
  the kernel's default repeat. }
function DefaultKeyboardSettings: TKeyboardSettings;
{ The settings Store holds (each one missing, unknown or out of its
  range is the machine's own). }
function RememberedKeyboardSettings(Store: TSettings): TKeyboardSettings;
{ Keeps Settings in one of Store's scopes (flushed by the caller). }
procedure RememberKeyboardSettings(Store: TSettings; const Settings: TKeyboardSettings;
  Scope: TSettingsScopeKind = ScopeUser);
{ True if there is a layout file named Name. }
function IsKnownLayout(const Name: string): Boolean;

{ For the installer: keeps Settings as the system's of the system whose
  root folder is Root (ROOT/etc/settings/Keyboard.settings). An error
  code. }
function WriteKeyboardSettingsToRoot(const Root: string; const Settings: TKeyboardSettings): LongInt;
{ Gives the kernel Settings now (root only); Problem says what was left
  out or went wrong. An error code. }
function ApplyKeyboardSettingsNow(const Settings: TKeyboardSettings; out Problem: string): LongInt;
{ Gives the kernel the system's settings (the system settings service at
  start). }
function ApplySystemKeyboardSettings(out Problem: string): LongInt;

implementation

uses
  SysUtils,
  Abi.SystemCalls,
  Sys.KernelOptions,
  Sys.KeyboardLayoutFiles,
  Configuration.Locations;

function IsKnownLayout(const Name: string): Boolean;
begin
  Result := KeyboardLayoutFileExists(Name);
end;

function BootLayout: string;
begin
  if not GetKernelOption(BootLayoutOption, Result) then
    Result := '';
end;

function DefaultKeyboardSettings: TKeyboardSettings;
var
  Layout: string;
begin
  Result := NewKeyboardSettings(DefaultKeyboardLayout);
  Layout := BootLayout;
  if (Layout <> '') and IsKnownLayout(Layout) then
    Result := NewKeyboardSettings(Layout);
end;

function KnownLayoutsOf(const Names: TStringArray): TStringArray;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to High(Names) do
    if IsKnownLayout(Names[Index]) then
    begin
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)] := Names[Index];
    end;
end;

function RememberedKeyboardSettings(Store: TSettings): TKeyboardSettings;
var
  Layout: string;
  Layouts: TStringArray;
  SwitchKeys: LongWord;
begin
  Result := DefaultKeyboardSettings;
  Layout := Store.ReadString(KeyboardLayoutSetting, '');
  Layouts := KnownLayoutsOf(Store.ReadList(KeyboardLayoutsSetting, nil));
  if (Layout = '') or not IsKnownLayout(Layout) then
  begin
    if Length(Layouts) > 0 then
      Layout := Layouts[0]
    else
      Layout := Result.Layout;
  end;
  Result.Layout := Layout;
  Result.Layouts := Layouts;
  Result.Layouts := SwitchListOf(Result);
  if ParseSwitchKeys(Store.ReadString(KeyboardSwitchKeysSetting, ''), SwitchKeys) then
    Result.SwitchKeys := SwitchKeys;
  Result.RepeatDelay := Store.ReadIntegerWithin(KeyRepeatDelaySetting, Result.RepeatDelay,
    MinimumKeyRepeatDelay, MaximumKeyRepeatDelay);
  Result.RepeatRate := Store.ReadIntegerWithin(KeyRepeatRateSetting, Result.RepeatRate,
    MinimumKeyRepeatRate, MaximumKeyRepeatRate);
end;

procedure RememberKeyboardSettings(Store: TSettings; const Settings: TKeyboardSettings; Scope: TSettingsScopeKind);
begin
  Store.WriteString(KeyboardLayoutSetting, Settings.Layout, Scope);
  Store.WriteList(KeyboardLayoutsSetting, SwitchListOf(Settings), Scope);
  Store.WriteString(KeyboardSwitchKeysSetting, SwitchKeysName(Settings.SwitchKeys), Scope);
  Store.WriteInteger(KeyRepeatDelaySetting, Settings.RepeatDelay, Scope);
  Store.WriteInteger(KeyRepeatRateSetting, Settings.RepeatRate, Scope);
end;

function WriteKeyboardSettingsToRoot(const Root: string; const Settings: TKeyboardSettings): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettingsOfRoot(Root);
  try
    RememberKeyboardSettings(Store, Settings, ScopeSystem);
    Result := Store.Flush;
  finally
    Store.Free;
  end;
end;

function ApplyKeyboardSettingsNow(const Settings: TKeyboardSettings; out Problem: string): LongInt;
begin
  Result := SetKeyboardSettings(Settings, Problem);
end;

function ApplySystemKeyboardSettings(out Problem: string): LongInt;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  try
    Result := SetKeyboardSettings(RememberedKeyboardSettings(Store), Problem);
  finally
    Store.Free;
  end;
end;

end.
