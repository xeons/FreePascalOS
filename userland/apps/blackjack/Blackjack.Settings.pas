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
  What Blackjack remembers, in the user's settings (libconfiguration),
  group Blackjack:

    Bankroll = cents           what the player has, between sessions
    Decks = 1 | 2 | 4 | 6 | 8   in the shoe
    DealerHitsSoft17 = true | false
    Bet = cents                 the last bet, offered again
    CardBack = lattice | ...    (Cards.Backs)
    RoundsPlayed = N, BestBankroll = cents

  The bankroll is written after every round, so it survives the window
  being closed in the middle of one (the bet then is lost, as it would
  be at a real table).
}
unit Blackjack.Settings;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Backs;

const
  StartingBankroll = 100000;
  DeckChoices: array[0..4] of LongInt = (1, 2, 4, 6, 8);

type
  TBlackjackSettings = record
    Bankroll: Int64;
    Decks: LongInt;
    DealerHitsSoft17: Boolean;
    Bet: Int64;
    Back: TCardBack;
    RoundsPlayed: LongInt;
    BestBankroll: Int64;
  end;

function RememberedSettings: TBlackjackSettings;
procedure RememberSettings(const Settings: TBlackjackSettings);

implementation

uses
  SysUtils,
  Configuration.Settings,
  Configuration.Locations;

function ReadCents(Store: TSettings; const Key: string; Default: Int64): Int64;
begin
  Result := StrToInt64Def(Store.ReadString(Key, ''), Default);
  if (Result < 0) or (Result > 100000000000) then
    Result := Default;
end;

function RememberedSettings: TBlackjackSettings;
var
  Store: TSettings;
  Index: LongInt;
  Decks: LongInt;
begin
  Store := OpenSettings;
  try
    Result.Bankroll := ReadCents(Store, 'Blackjack/Bankroll', StartingBankroll);
    Decks := Store.ReadIntegerWithin('Blackjack/Decks', 6, 1, 8);
    Result.Decks := 6;
    for Index := 0 to High(DeckChoices) do
      if DeckChoices[Index] = Decks then
        Result.Decks := Decks;
    Result.DealerHitsSoft17 := Store.ReadBoolean('Blackjack/DealerHitsSoft17', False);
    Result.Bet := ReadCents(Store, 'Blackjack/Bet', 1000);
    Result.Back := CardBackFromKey(Store.ReadString('Blackjack/CardBack', ''), BackScales);
    Result.RoundsPlayed := Store.ReadIntegerWithin('Blackjack/RoundsPlayed', 0, 0, MaxLongInt);
    Result.BestBankroll := ReadCents(Store, 'Blackjack/BestBankroll', Result.Bankroll);
  finally
    Store.Free;
  end;
end;

procedure RememberSettings(const Settings: TBlackjackSettings);
var
  Store: TSettings;
begin
  Store := OpenSettings;
  try
    Store.WriteString('Blackjack/Bankroll', IntToStr(Settings.Bankroll));
    Store.WriteInteger('Blackjack/Decks', Settings.Decks);
    Store.WriteBoolean('Blackjack/DealerHitsSoft17', Settings.DealerHitsSoft17);
    Store.WriteString('Blackjack/Bet', IntToStr(Settings.Bet));
    Store.WriteString('Blackjack/CardBack', CardBackKeys[Settings.Back]);
    Store.WriteInteger('Blackjack/RoundsPlayed', Settings.RoundsPlayed);
    Store.WriteString('Blackjack/BestBankroll', IntToStr(Settings.BestBankroll));
  finally
    Store.Free;
  end;
end;

end.
