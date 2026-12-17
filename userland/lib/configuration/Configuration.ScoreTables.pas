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
  Score tables: a game's best scores, highest first, as kept in the
  settings (Configuration.HighScores).

  An entry is a score, the level reached, the player's name and the
  date (YYYY-MM-DD). A table holds at most its capacity; a score enters
  if it beats the lowest kept (or there is room), after any equal score
  already there. Each entry is kept in the settings as one string,
  "score|level|date|name" (the name last, so it may hold "|"), and a
  string that does not read back is left out.

  Plain arithmetic and strings, tried on the host (tools/ArcadeTest).
}
unit Configuration.ScoreTables;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  DefaultScoreTableCapacity = 10;
  MaximumScoreNameLength = 24;

type
  TScoreEntry = record
    Score: Int64;
    Level: LongInt;
    Name: string;
    Date: string;
  end;

  TScoreEntries = array of TScoreEntry;

  TScoreTable = record
    Entries: TScoreEntries;
    Capacity: LongInt;
  end;

function MakeScoreEntry(Score: Int64; Level: LongInt; const Name, Date: string): TScoreEntry;
procedure ClearScoreTable(out Table: TScoreTable; Capacity: LongInt = DefaultScoreTableCapacity);
{ The place (0 first) Score would take, or -1 if it would not enter. }
function ScoreRank(const Table: TScoreTable; Score: Int64): LongInt;
{ Enters Entry where it ranks (the lowest falls off a full table);
  returns its place, or -1 if it did not enter. }
function InsertScore(var Table: TScoreTable; const Entry: TScoreEntry): LongInt;
{ The name trimmed, without control characters, at most
  MaximumScoreNameLength characters (bytes of UTF-8 cut at a
  character's start). }
function CleanScoreName(const Name: string): string;
function EncodeScoreEntry(const Entry: TScoreEntry): string;
function DecodeScoreEntry(const Text: string; out Entry: TScoreEntry): Boolean;
{ The table as the settings keep it, and back (sorted, unreadable
  strings left out, no more than the capacity). }
function EncodeScoreTable(const Table: TScoreTable): TStringArray;
procedure DecodeScoreTable(const Texts: TStringArray; out Table: TScoreTable;
  Capacity: LongInt = DefaultScoreTableCapacity);

implementation

function MakeScoreEntry(Score: Int64; Level: LongInt; const Name, Date: string): TScoreEntry;
begin
  Result.Score := Score;
  Result.Level := Level;
  Result.Name := CleanScoreName(Name);
  Result.Date := Date;
end;

procedure ClearScoreTable(out Table: TScoreTable; Capacity: LongInt);
begin
  if Capacity < 1 then
    Capacity := 1;
  Table.Entries := nil;
  Table.Capacity := Capacity;
end;

function ScoreRank(const Table: TScoreTable; Score: Int64): LongInt;
var
  Index: LongInt;
begin
  if Score <= 0 then
    Exit(-1);
  for Index := 0 to High(Table.Entries) do
    if Score > Table.Entries[Index].Score then
      Exit(Index);
  if Length(Table.Entries) < Table.Capacity then
    Result := Length(Table.Entries)
  else
    Result := -1;
end;

function InsertScore(var Table: TScoreTable; const Entry: TScoreEntry): LongInt;
var
  Count: LongInt;
  Index: LongInt;
begin
  Result := ScoreRank(Table, Entry.Score);
  if Result < 0 then
    Exit;
  Count := Length(Table.Entries);
  if Count < Table.Capacity then
    SetLength(Table.Entries, Count + 1)
  else
    Count := Table.Capacity - 1;
  Index := Count;
  while Index > Result do
  begin
    Table.Entries[Index] := Table.Entries[Index - 1];
    Dec(Index);
  end;
  Table.Entries[Result] := Entry;
end;

function CleanScoreName(const Name: string): string;
var
  Index: LongInt;
  Characters: LongInt;
begin
  Result := '';
  for Index := 1 to Length(Name) do
    if Ord(Name[Index]) >= 32 then
      Result := Result + Name[Index];
  Result := Trim(Result);
  Characters := 0;
  for Index := 1 to Length(Result) do
    { A byte that is not a UTF-8 continuation starts a character. }
    if (Ord(Result[Index]) and $C0) <> $80 then
    begin
      Inc(Characters);
      if Characters > MaximumScoreNameLength then
      begin
        Result := TrimRight(Copy(Result, 1, Index - 1));
        Exit;
      end;
    end;
end;

function EncodeScoreEntry(const Entry: TScoreEntry): string;
begin
  Result := IntToStr(Entry.Score) + '|' + IntToStr(Entry.Level) + '|' + Entry.Date + '|' + Entry.Name;
end;

{ The text up to the next "|" (taken off Text); False if there is none. }
function TakeField(var Text: string; out Field: string): Boolean;
var
  Bar: LongInt;
begin
  Bar := Pos('|', Text);
  if Bar = 0 then
    Exit(False);
  Field := Copy(Text, 1, Bar - 1);
  Delete(Text, 1, Bar);
  Result := True;
end;

function DecodeScoreEntry(const Text: string; out Entry: TScoreEntry): Boolean;
var
  Rest: string;
  Field: string;
begin
  Entry := MakeScoreEntry(0, 0, '', '');
  Rest := Text;
  if not TakeField(Rest, Field) or not TryStrToInt64(Field, Entry.Score) or (Entry.Score <= 0) then
    Exit(False);
  if not TakeField(Rest, Field) or not TryStrToInt(Field, Entry.Level) then
    Exit(False);
  if not TakeField(Rest, Field) then
    Exit(False);
  Entry.Date := Field;
  Entry.Name := CleanScoreName(Rest);
  Result := True;
end;

function EncodeScoreTable(const Table: TScoreTable): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(Table.Entries));
  for Index := 0 to High(Table.Entries) do
    Result[Index] := EncodeScoreEntry(Table.Entries[Index]);
end;

procedure DecodeScoreTable(const Texts: TStringArray; out Table: TScoreTable; Capacity: LongInt);
var
  Index: LongInt;
  Entry: TScoreEntry;
begin
  ClearScoreTable(Table, Capacity);
  for Index := 0 to High(Texts) do
    if DecodeScoreEntry(Texts[Index], Entry) then
      InsertScore(Table, Entry);
end;

end.
