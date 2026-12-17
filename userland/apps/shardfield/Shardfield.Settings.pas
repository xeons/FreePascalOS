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
  Shardfield's settings, in the user's settings (group Shardfield):

    Sound = true | false        the sound effects
    HighScores, PlayerName      the best scores (Configuration.HighScores)

  Each is written as soon as it is chosen.
}
unit Shardfield.Settings;

{$mode objfpc}
{$H+}

interface

const
  ShardfieldSettingsGroup = 'Shardfield';

type
  TShardfieldSettings = record
    Sound: Boolean;
  end;

function RememberedSettings: TShardfieldSettings;
procedure RememberSound(Value: Boolean);

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

const
  SoundSetting = 'Shardfield/Sound';

function RememberedSettings: TShardfieldSettings;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result.Sound := Store.ReadBoolean(SoundSetting, True);
  finally
    Store.Free;
  end;
end;

{ Freeing the settings flushes them. }
procedure RememberSound(Value: Boolean);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteBoolean(SoundSetting, Value);
  finally
    Store.Free;
  end;
end;

end.
