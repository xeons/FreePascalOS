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
  What Solitaire remembers from one game to the next, in the user's
  settings (libconfiguration), group Solitaire:

    DrawCount = 1 | 3
    Scoring = standard | vegas | none
    Timed = true | false            standard scoring counts the time
    CumulativeVegas = true | false  Vegas winnings carry over
    VegasBank = N                   the carried-over Vegas total
    AutoFinish = true | false
    StatusBar = true | false
    CardBack = lattice | scales | stars | harlequin | sunburst | dots
    GamesPlayed = N, GamesWon = N

  Each is written as soon as it changes.
}
unit Solitaire.Settings;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Backs,
  Solitaire.Game;

const
  SolitaireSettingsGroup = 'Solitaire';
  ScoringKeys: array[TScoring] of string = ('standard', 'vegas', 'none');

type
  TSolitaireSettings = record
    Rules: TSolitaireRules;
    CumulativeVegas: Boolean;
    VegasBank: LongInt;
    AutoFinish: Boolean;
    StatusBarShown: Boolean;
    Back: TCardBack;
    GamesPlayed: LongInt;
    GamesWon: LongInt;
  end;

function RememberedSettings: TSolitaireSettings;
procedure RememberSettings(const Settings: TSolitaireSettings);

implementation

uses
  Configuration.Settings,
  Configuration.Locations;

function RememberedSettings: TSolitaireSettings;
var
  Store: TSettings;
  Name: string;
  Scoring: TScoring;
begin
  Store := OpenSettings;
  try
    Result.Rules.DrawCount := Store.ReadIntegerWithin('Solitaire/DrawCount', 1, 1, 3);
    if Result.Rules.DrawCount <> 3 then
      Result.Rules.DrawCount := 1;
    Name := Store.ReadString('Solitaire/Scoring', ScoringKeys[ScoringStandard]);
    Result.Rules.Scoring := ScoringStandard;
    for Scoring := Low(TScoring) to High(TScoring) do
      if ScoringKeys[Scoring] = Name then
        Result.Rules.Scoring := Scoring;
    Result.Rules.Timed := Store.ReadBoolean('Solitaire/Timed', True);
    Result.CumulativeVegas := Store.ReadBoolean('Solitaire/CumulativeVegas', False);
    Result.VegasBank := Store.ReadIntegerWithin('Solitaire/VegasBank', 0, -1000000000, 1000000000);
    Result.AutoFinish := Store.ReadBoolean('Solitaire/AutoFinish', True);
    Result.StatusBarShown := Store.ReadBoolean('Solitaire/StatusBar', True);
    Result.Back := CardBackFromKey(Store.ReadString('Solitaire/CardBack', ''), BackLattice);
    Result.GamesPlayed := Store.ReadIntegerWithin('Solitaire/GamesPlayed', 0, 0, MaxLongInt);
    Result.GamesWon := Store.ReadIntegerWithin('Solitaire/GamesWon', 0, 0, MaxLongInt);
  finally
    Store.Free;
  end;
end;

procedure RememberSettings(const Settings: TSolitaireSettings);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteInteger('Solitaire/DrawCount', Settings.Rules.DrawCount);
    Store.WriteString('Solitaire/Scoring', ScoringKeys[Settings.Rules.Scoring]);
    Store.WriteBoolean('Solitaire/Timed', Settings.Rules.Timed);
    Store.WriteBoolean('Solitaire/CumulativeVegas', Settings.CumulativeVegas);
    Store.WriteInteger('Solitaire/VegasBank', Settings.VegasBank);
    Store.WriteBoolean('Solitaire/AutoFinish', Settings.AutoFinish);
    Store.WriteBoolean('Solitaire/StatusBar', Settings.StatusBarShown);
    Store.WriteString('Solitaire/CardBack', CardBackKeys[Settings.Back]);
    Store.WriteInteger('Solitaire/GamesPlayed', Settings.GamesPlayed);
    Store.WriteInteger('Solitaire/GamesWon', Settings.GamesWon);
  finally
    Store.Free;
  end;
end;

end.
