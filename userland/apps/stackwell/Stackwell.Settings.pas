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
  Stackwell's settings, in the user's settings (group Stackwell):

    Sound = true | false        the sound effects
    Ghost = true | false        the falling piece's landing place shown
    StartLevel = 1 to 15        the level a new game starts at
    HighScores, PlayerName      the best scores (Configuration.HighScores)

  Each is written as soon as it is chosen.
}
unit Stackwell.Settings;

{$mode objfpc}
{$H+}

interface

const
  StackwellSettingsGroup = 'Stackwell';
  HighestStartLevel = 15;

type
  TStackwellSettings = record
    Sound: Boolean;
    Ghost: Boolean;
    StartLevel: LongInt;
  end;

function RememberedSettings: TStackwellSettings;
procedure RememberSound(Value: Boolean);
procedure RememberGhost(Value: Boolean);
procedure RememberStartLevel(Value: LongInt);

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

const
  SoundSetting = 'Stackwell/Sound';
  GhostSetting = 'Stackwell/Ghost';
  StartLevelSetting = 'Stackwell/StartLevel';

function RememberedSettings: TStackwellSettings;
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Result.Sound := Store.ReadBoolean(SoundSetting, True);
    Result.Ghost := Store.ReadBoolean(GhostSetting, True);
    Result.StartLevel := Store.ReadIntegerWithin(StartLevelSetting, 1, 1, HighestStartLevel);
  finally
    Store.Free;
  end;
end;

procedure RememberBoolean(const Key: string; Value: Boolean);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteBoolean(Key, Value);
  finally
    Store.Free;
  end;
end;

procedure RememberSound(Value: Boolean);
begin
  RememberBoolean(SoundSetting, Value);
end;

procedure RememberGhost(Value: Boolean);
begin
  RememberBoolean(GhostSetting, Value);
end;

procedure RememberStartLevel(Value: LongInt);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger(StartLevelSetting, Value);
  finally
    Store.Free;
  end;
end;

end.
