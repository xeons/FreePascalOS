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
  Where the pips of a number card go: for an ace one large pip in the
  middle, for two to ten the usual arrangement in three columns, as
  fractions of the pip field (0 to 1 across and down). Pips in the lower
  half are printed upside down, as on real cards, so the card reads the
  same either way up.
}
unit Cards.PipLayout;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Deck;

type
  TPipPlace = record
    X: Double;
    Y: Double;
    UpsideDown: Boolean;
  end;
  TPipPlaces = array of TPipPlace;

{ The pips of a card of Rank (none for a jack, queen or king). }
function PipPlaces(Rank: TRank): TPipPlaces;

implementation

procedure AddPip(var Places: TPipPlaces; X, Y: Double);
begin
  SetLength(Places, Length(Places) + 1);
  Places[High(Places)].X := X;
  Places[High(Places)].Y := Y;
  Places[High(Places)].UpsideDown := Y > 0.5;
end;

{ A pip in each side column at Y. }
procedure AddPair(var Places: TPipPlaces; Y: Double);
begin
  AddPip(Places, 0, Y);
  AddPip(Places, 1, Y);
end;

function PipPlaces(Rank: TRank): TPipPlaces;
begin
  Result := nil;
  case Rank of
    1:
      AddPip(Result, 0.5, 0.5);
    2, 3:
      begin
        AddPip(Result, 0.5, 0);
        AddPip(Result, 0.5, 1);
        if Rank = 3 then
          AddPip(Result, 0.5, 0.5);
      end;
    4, 5:
      begin
        AddPair(Result, 0);
        AddPair(Result, 1);
        if Rank = 5 then
          AddPip(Result, 0.5, 0.5);
      end;
    6, 7, 8:
      begin
        AddPair(Result, 0);
        AddPair(Result, 0.5);
        AddPair(Result, 1);
        if Rank >= 7 then
          AddPip(Result, 0.5, 0.25);
        if Rank = 8 then
          AddPip(Result, 0.5, 0.75);
      end;
    9, 10:
      begin
        AddPair(Result, 0);
        AddPair(Result, 1 / 3);
        AddPair(Result, 2 / 3);
        AddPair(Result, 1);
        if Rank = 9 then
          AddPip(Result, 0.5, 0.5)
        else
        begin
          AddPip(Result, 0.5, 1 / 6);
          AddPip(Result, 0.5, 5 / 6);
        end;
      end;
  end;
end;

end.
