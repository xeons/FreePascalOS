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
  Counting a blackjack hand: number cards count their number, jacks,
  queens and kings ten, an ace one or eleven - eleven when that does not
  take the hand over 21, which makes the total soft. A blackjack is an
  ace and a ten-card as the first two cards of a hand that was not made
  by splitting. Also amounts of money, kept in cents.
}
unit Blackjack.Hands;

{$mode objfpc}
{$H+}

interface

uses
  Cards.Deck;

type
  THandValue = record
    Total: LongInt;
    Soft: Boolean;
  end;

function CardPoints(Card: TCard): LongInt;
function HandValue(const Cards: TCards): THandValue;
{ The first Count cards only (what is shown of a hand being dealt). }
function PartialHandValue(const Cards: TCards; Count: LongInt): THandValue;
function IsBust(const Cards: TCards): Boolean;
function IsNatural(const Cards: TCards): Boolean;
{ "17", "soft 17" ("7 / 17" reads worse), "Bust", "Blackjack". }
function HandText(const Cards: TCards; Count: LongInt; Split: Boolean): string;
{ Cents as "$12" or "$12.50" ("-$5" below zero), thousands grouped. }
function MoneyText(Cents: Int64): string;

implementation

uses
  SysUtils;

const
  BlackjackTotal = 21;

function CardPoints(Card: TCard): LongInt;
begin
  Result := RankOf(Card);
  if Result > 10 then
    Result := 10;
end;

function PartialHandValue(const Cards: TCards; Count: LongInt): THandValue;
var
  Index: LongInt;
  HasAce: Boolean;
begin
  Result.Total := 0;
  HasAce := False;
  if Count > Length(Cards) then
    Count := Length(Cards);
  for Index := 0 to Count - 1 do
  begin
    Inc(Result.Total, CardPoints(Cards[Index]));
    if RankOf(Cards[Index]) = RankAce then
      HasAce := True;
  end;
  { One ace may count eleven (two never could). }
  Result.Soft := HasAce and (Result.Total + 10 <= BlackjackTotal);
  if Result.Soft then
    Inc(Result.Total, 10);
end;

function HandValue(const Cards: TCards): THandValue;
begin
  Result := PartialHandValue(Cards, Length(Cards));
end;

function IsBust(const Cards: TCards): Boolean;
begin
  Result := HandValue(Cards).Total > BlackjackTotal;
end;

function IsNatural(const Cards: TCards): Boolean;
begin
  Result := (Length(Cards) = 2) and (HandValue(Cards).Total = BlackjackTotal);
end;

function HandText(const Cards: TCards; Count: LongInt; Split: Boolean): string;
var
  Value: THandValue;
begin
  if Count <= 0 then
    Exit('');
  Value := PartialHandValue(Cards, Count);
  if (Count = 2) and (Value.Total = BlackjackTotal) and not Split then
    Result := 'Blackjack'
  else if Value.Total > BlackjackTotal then
    Result := 'Bust'
  else if Value.Soft and (Value.Total < BlackjackTotal) then
    Result := 'Soft ' + IntToStr(Value.Total)
  else
    Result := IntToStr(Value.Total);
end;

function GroupedDigits(Value: Int64): string;
var
  Digits: string;
  Position: LongInt;
begin
  Digits := IntToStr(Value);
  Result := '';
  Position := Length(Digits);
  while Position > 3 do
  begin
    Result := ',' + Copy(Digits, Position - 2, 3) + Result;
    Dec(Position, 3);
  end;
  Result := Copy(Digits, 1, Position) + Result;
end;

function MoneyText(Cents: Int64): string;
var
  Amount: Int64;
begin
  Amount := Abs(Cents);
  Result := '$' + GroupedDigits(Amount div 100);
  if Amount mod 100 <> 0 then
    Result := Result + Format('.%.2d', [Amount mod 100]);
  if Cents < 0 then
    Result := '-' + Result;
end;

end.
