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
  Which theme is in use: the system's setting Appearance/Theme (a
  theme's key, Windowing.Theme), the same for every user and for the
  display server, so frames and controls always match. Missing or
  naming no theme: the default (Contour). A theme that follows the
  accent (TTheme.AccentFollowsSetting) takes it from Appearance/Accent
  (Windowing.Accents: a preset's name or "#rrggbb"; missing or wrong:
  the default blue), the same for everyone too.

  It is the machine's look, so anyone may change it: the Control Panel
  asks the system settings service (SystemRequestSetTheme), root may
  also write it with "settings set -s Appearance/Theme classic". The
  display server follows it (Server.LiveSettings) and so does every
  window program: Windowing.Connection applies it when the program
  connects, Windowing.Windows follows it and tells every window
  (ThemeChanged), which repaints.
}
unit Windowing.ThemeSettings;

{$mode objfpc}
{$H+}

interface

uses
  Drawing.Colors;

const
  AppearanceGroup = 'Appearance';
  ThemeSetting = 'Appearance/Theme';
  { The key of ThemeSetting within its group (what a change names). }
  ThemeSettingKey = 'Theme';

{ The theme's key the system's settings name ('' when none). }
function SystemThemeKey: string;
{ The accent the system's settings name (the setting's text, '' when
  none; and the colour, the default when none or not one). }
function SystemAccentText: string;
function SystemAccent: TColor;
{ Puts the theme the system's settings name in Theme; True if that
  changed which theme Theme is. }
function ApplySystemTheme: Boolean;

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  Windowing.Theme,
  Windowing.Accents;

function SystemThemeKey: string;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  try
    Result := Store.ReadString(ThemeSetting, '');
  finally
    Store.Free;
  end;
end;

function SystemAccentText: string;
var
  Store: TSettings;
begin
  Store := OpenSystemSettings;
  try
    Result := Store.ReadString(AccentSetting, '');
  finally
    Store.Free;
  end;
end;

function SystemAccent: TColor;
begin
  ParseAccent(SystemAccentText, Result);
end;

function ApplySystemTheme: Boolean;
var
  Before: string;
  AccentBefore: TColor;
begin
  Before := Theme.Key;
  AccentBefore := Theme.Accent;
  LoadThemeByKey(SystemThemeKey);
  if Theme.AccentFollowsSetting then
    ApplyAccent(Theme, SystemAccent);
  Result := (Theme.Key <> Before) or (Theme.Accent <> AccentBefore);
end;

end.
