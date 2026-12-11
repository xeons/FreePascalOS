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
  How often programs are started, for the Start menu's frequent list:
  each program has a score that grows by one (UseWeight) when it starts
  and fades by a tenth (UseDecayPercent) whenever any program starts,
  so a program used much once but not lately drops below one used a
  little every day. A score faded below ForgetScore is forgotten. The
  ranking is by score, the latest started first among equals.

  Kept as lines of the settings (StartMenu/ProgramUses: command, a tab,
  the score in thousandths, a tab, a sequence number of its last start).
  Plain values, checked on the host (tools/ShellTest).
}
unit Desktop.ProgramUsage;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

const
  { Thousandths: one start. }
  UseWeight = 1000;
  UseDecayPercent = 10;
  ForgetScore = 20;
  MostRememberedPrograms = 60;

type
  TProgramUse = record
    Command: string;
    { Thousandths of a start. }
    Score: LongInt;
    { When it last started, in starts counted (higher is later). }
    LastUse: Int64;
  end;
  TProgramUses = array of TProgramUse;

{ Command was started: every score fades, its own grows. }
procedure NoteProgramUse(var History: TProgramUses; const Command: string);
{ Forgets Command (Remove from this list). }
procedure ForgetProgramUse(var History: TProgramUses; const Command: string);
function IndexOfProgramUse(const History: TProgramUses; const Command: string): LongInt;
{ The commands in rank, those of Excluded (the pinned ones) left out,
  at most Most. }
function RankedPrograms(const History: TProgramUses; const Excluded: array of string; Most: LongInt): TStringArray;

function EncodeProgramUses(const History: TProgramUses): TStringArray;
function DecodeProgramUses(const Lines: TStringArray): TProgramUses;

implementation

function IndexOfProgramUse(const History: TProgramUses; const Command: string): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to High(History) do
    if History[Index].Command = Command then
      Exit(Index);
  Result := -1;
end;

function LatestUse(const History: TProgramUses): Int64;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to High(History) do
    if History[Index].LastUse > Result then
      Result := History[Index].LastUse;
end;

{ Whether First ranks before Second. }
function RanksBefore(const First, Second: TProgramUse): Boolean;
begin
  if First.Score <> Second.Score then
    Result := First.Score > Second.Score
  else
    Result := First.LastUse > Second.LastUse;
end;

procedure SortByRank(var History: TProgramUses);
var
  Index: LongInt;
  Place: LongInt;
  Moved: TProgramUse;
begin
  for Index := 1 to High(History) do
  begin
    Moved := History[Index];
    Place := Index;
    while (Place > 0) and RanksBefore(Moved, History[Place - 1]) do
    begin
      History[Place] := History[Place - 1];
      Dec(Place);
    end;
    History[Place] := Moved;
  end;
end;

procedure NoteProgramUse(var History: TProgramUses; const Command: string);
var
  Index: LongInt;
  Sequence: Int64;
  Use: TProgramUse;
begin
  if Command = '' then
    Exit;
  Sequence := LatestUse(History) + 1;
  for Index := High(History) downto 0 do
  begin
    History[Index].Score := History[Index].Score - History[Index].Score * UseDecayPercent div 100;
    if (History[Index].Score < ForgetScore) and (History[Index].Command <> Command) then
      Delete(History, Index, 1);
  end;
  Index := IndexOfProgramUse(History, Command);
  if Index < 0 then
  begin
    Use.Command := Command;
    Use.Score := 0;
    Use.LastUse := 0;
    Insert(Use, History, Length(History));
    Index := High(History);
  end;
  History[Index].Score := History[Index].Score + UseWeight;
  History[Index].LastUse := Sequence;
  SortByRank(History);
  if Length(History) > MostRememberedPrograms then
    SetLength(History, MostRememberedPrograms);
end;

procedure ForgetProgramUse(var History: TProgramUses; const Command: string);
var
  Index: LongInt;
begin
  Index := IndexOfProgramUse(History, Command);
  if Index >= 0 then
    Delete(History, Index, 1);
end;

function IsExcluded(const Command: string; const Excluded: array of string): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Excluded) do
    if Excluded[Index] = Command then
      Exit(True);
  Result := False;
end;

function RankedPrograms(const History: TProgramUses; const Excluded: array of string; Most: LongInt): TStringArray;
var
  Sorted: TProgramUses;
  Index: LongInt;
begin
  Result := nil;
  Sorted := Copy(History);
  SortByRank(Sorted);
  for Index := 0 to High(Sorted) do
  begin
    if Length(Result) >= Most then
      Break;
    if not IsExcluded(Sorted[Index].Command, Excluded) then
      Insert(Sorted[Index].Command, Result, Length(Result));
  end;
end;

function EncodeProgramUses(const History: TProgramUses): TStringArray;
var
  Index: LongInt;
begin
  Result := nil;
  SetLength(Result, Length(History));
  for Index := 0 to High(History) do
    Result[Index] := History[Index].Command + #9 + IntToStr(History[Index].Score) + #9 + IntToStr(History[Index].LastUse);
end;

function DecodeProgramUses(const Lines: TStringArray): TProgramUses;
var
  Index: LongInt;
  Parts: TStringArray;
  Use: TProgramUse;
begin
  Result := nil;
  for Index := 0 to High(Lines) do
  begin
    Parts := Lines[Index].Split([#9]);
    if (Length(Parts) < 1) or (Parts[0] = '') then
      Continue;
    Use.Command := Parts[0];
    Use.Score := UseWeight;
    Use.LastUse := 0;
    if Length(Parts) >= 2 then
      Use.Score := StrToIntDef(Parts[1], UseWeight);
    if Length(Parts) >= 3 then
      Use.LastUse := StrToInt64Def(Parts[2], 0);
    if IndexOfProgramUse(Result, Use.Command) < 0 then
      Insert(Use, Result, Length(Result));
  end;
  SortByRank(Result);
end;

end.
