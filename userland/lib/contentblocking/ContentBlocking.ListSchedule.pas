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

  The schedule is translated from uBlock Origin
  (https://github.com/gorhill/uBlock, src/js/assets.js), Copyright (C)
  2014-present Raymond Hill, under the GNU General Public License
  version 3.
}

{
  When the browser updates its filter lists, as uBO does: a list is due
  once its "! Expires:" time has passed since it was downloaded ("4
  days", "12 hours", "1 w"; hours at least 4, minutes at least 240), or
  the catalogue's days when the list gives none. The browser looks every
  hour (the first time 37 seconds after it starts), fetching the due
  lists oldest first, two minutes apart when it does so on its own.

  What the browser knows of each list (on or not, when it was written,
  its expiry, the last error) is kept in the profile as text, a list a
  line: "id | on | written | expires hours | title | error".
}
unit ContentBlocking.ListSchedule;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils,
  Classes,
  ContentBlocking.ListCatalogue;

const
  AutoUpdatePeriodSeconds = 3600;
  AutoUpdateDelayAfterLaunchSeconds = 37;
  AutoUpdateFetchDelaySeconds = 120;
  SecondsPerHour = 3600;

type
  TListState = record
    Id: string;
    Enabled: Boolean;
    { Unix time it was last downloaded (0: never). }
    WriteTime: Int64;
    { Its "! Expires:" in hours (0: it gives none). }
    ExpiresHours: LongInt;
    { Its "! Title:" ('' none). }
    Title: string;
    { Why the last download failed ('' it did not). }
    LastError: string;
  end;

  TListStates = class
  private
    FStates: array of TListState;
  public
    procedure Clear;
    function IndexOf(const Id: string): Integer;
    { The list's state (a new one, not on, when unknown). }
    function Find(const Id: string): TListState;
    procedure Store(constref State: TListState);
    procedure Remove(const Id: string);
    function Count: Integer;
    function Item(Index: Integer): TListState;
    procedure LoadText(const Text: string);
    function ToText: string;
    { Lists of the catalogue unknown so far get their default. }
    procedure AddDefaults(Catalogue: TFilterListCatalogue);
    function IsEnabled(const Id: string): Boolean;
    procedure SetEnabled(const Id: string; Value: Boolean);
  end;

{ uBO's parseExpires: hours for "4 days", "12h", "2 w"... (False when
  it is no time or zero). }
function ParseExpiresHours(const Value: string; out Hours: LongInt): Boolean;
{ A field of the list's header ("Expires", "Title", "Last modified"),
  from its first 1024 bytes ('' when it has none). }
function ListHeaderField(const Content, Field: string): string;
{ Seconds between updates of a list. }
function UpdateAfterSeconds(ExpiresHours, CatalogueDays: LongInt): Int64;
function IsUpdateDue(constref State: TListState; CatalogueDays: LongInt; Now: Int64): Boolean;
{ The enabled lists of the catalogue due at Now, oldest first; Force:
  every enabled list. }
function DueLists(Catalogue: TFilterListCatalogue; States: TListStates; Now: Int64; Force: Boolean): TStringArray;
{ When the next list falls due (Now when one is; 0 when none is on). }
function NextDueTime(Catalogue: TFilterListCatalogue; States: TListStates; Now: Int64): Int64;
{ A list's state after a download at Now of Content. }
procedure NoteDownloaded(var State: TListState; const Content: string; Now: Int64);

implementation

function ParseExpiresHours(const Value: string; out Hours: LongInt): Boolean;
var
  Index, Start: Integer;
  Number: Int64;
  UnitLetter: Char;
begin
  Result := False;
  Hours := 0;
  Index := 1;
  while (Index <= Length(Value)) and not (Value[Index] in ['0'..'9']) do
    Inc(Index);
  if Index > Length(Value) then
    Exit;
  Start := Index;
  while (Index <= Length(Value)) and (Value[Index] in ['0'..'9']) and (Index - Start < 9) do
    Inc(Index);
  Number := StrToInt64Def(Copy(Value, Start, Index - Start), 0);
  if Number = 0 then
    Exit;
  while (Index <= Length(Value)) and (Value[Index] in [' ', #9]) do
    Inc(Index);
  if Index <= Length(Value) then
    UnitLetter := LowerCase(Value[Index])
  else
    UnitLetter := 'd';
  case UnitLetter of
    { uBO multiplies weeks into 168 "days"; a week is meant. }
    'w': Hours := Number * 7 * 24;
    'h':
      if Number < 4 then
        Hours := 4
      else
        Hours := Number;
    'm':
      if Number < 240 then
        Hours := 4
      else
        Hours := (Number + 59) div 60;
  else
    Hours := Number * 24;
  end;
  Result := True;
end;

function ListHeaderField(const Content, Field: string): string;
var
  Head, Line, Lower, Name: string;
  Lines: TStringList;
  Index, Position: Integer;
begin
  Result := '';
  Head := Copy(Content, 1, 1024);
  Name := LowerCase(StringReplace(Field, '-', ' ', [rfReplaceAll]));
  Lines := TStringList.Create;
  try
    Lines.Text := Head;
    for Index := 0 to Lines.Count - 1 do
    begin
      Line := Lines[Index];
      if Copy(Line, 1, 1) = '!' then
        Line := TrimLeft(Copy(Line, 2, Length(Line)))
      else if (Copy(Line, 1, 2) = '# ') then
        Line := TrimLeft(Copy(Line, 2, Length(Line)))
      else
        Continue;
      Lower := LowerCase(StringReplace(Line, '-', ' ', [rfReplaceAll]));
      if Copy(Lower, 1, Length(Name) + 1) <> Name + ':' then
        Continue;
      Position := Length(Name) + 2;
      Result := Trim(Copy(Line, Position, Length(Line)));
      { uBO leaves out values that are template placeholders. }
      if Copy(Result, 1, 1) = '%' then
        Result := '';
      Exit;
    end;
  finally
    Lines.Free;
  end;
end;

function UpdateAfterSeconds(ExpiresHours, CatalogueDays: LongInt): Int64;
begin
  if ExpiresHours > 0 then
    Result := Int64(ExpiresHours) * SecondsPerHour
  else if CatalogueDays > 0 then
    Result := Int64(CatalogueDays) * 24 * SecondsPerHour
  else
    Result := Int64(DefaultUpdateDays) * 24 * SecondsPerHour;
end;

function IsUpdateDue(constref State: TListState; CatalogueDays: LongInt; Now: Int64): Boolean;
begin
  Result := (State.WriteTime <= 0) or (State.WriteTime + UpdateAfterSeconds(State.ExpiresHours, CatalogueDays) <= Now);
end;

function DueLists(Catalogue: TFilterListCatalogue; States: TListStates; Now: Int64; Force: Boolean): TStringArray;
var
  Index, Count, Place: Integer;
  State: TListState;
  Times: array of Int64;
begin
  Result := nil;
  Times := nil;
  Count := 0;
  for Index := 0 to Catalogue.Count - 1 do
  begin
    State := States.Find(Catalogue.Entry(Index).Id);
    if not State.Enabled then
      Continue;
    if not Force and not IsUpdateDue(State, Catalogue.Entry(Index).UpdateDays, Now) then
      Continue;
    { Insertion by write time: the most obsolete first. }
    SetLength(Result, Count + 1);
    SetLength(Times, Count + 1);
    Place := Count;
    while (Place > 0) and (Times[Place - 1] > State.WriteTime) do
    begin
      Result[Place] := Result[Place - 1];
      Times[Place] := Times[Place - 1];
      Dec(Place);
    end;
    Result[Place] := State.Id;
    Times[Place] := State.WriteTime;
    Inc(Count);
  end;
end;

function NextDueTime(Catalogue: TFilterListCatalogue; States: TListStates; Now: Int64): Int64;
var
  Index: Integer;
  State: TListState;
  Due: Int64;
begin
  Result := 0;
  for Index := 0 to Catalogue.Count - 1 do
  begin
    State := States.Find(Catalogue.Entry(Index).Id);
    if not State.Enabled then
      Continue;
    if State.WriteTime <= 0 then
      Exit(Now);
    Due := State.WriteTime + UpdateAfterSeconds(State.ExpiresHours, Catalogue.Entry(Index).UpdateDays);
    if Due < Now then
      Due := Now;
    if (Result = 0) or (Due < Result) then
      Result := Due;
  end;
end;

procedure NoteDownloaded(var State: TListState; const Content: string; Now: Int64);
var
  Hours: LongInt;
  Expires: string;
begin
  State.WriteTime := Now;
  State.LastError := '';
  Expires := ListHeaderField(Content, 'Expires');
  if (Expires <> '') and ParseExpiresHours(Expires, Hours) then
    State.ExpiresHours := Hours
  else
    State.ExpiresHours := 0;
  State.Title := ListHeaderField(Content, 'Title');
end;

procedure TListStates.Clear;
begin
  FStates := nil;
end;

function TListStates.IndexOf(const Id: string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(FStates) do
    if FStates[Index].Id = Id then
      Exit(Index);
  Result := -1;
end;

function TListStates.Find(const Id: string): TListState;
var
  Index: Integer;
begin
  Index := IndexOf(Id);
  if Index >= 0 then
    Exit(FStates[Index]);
  Result := Default(TListState);
  Result.Id := Id;
end;

procedure TListStates.Store(constref State: TListState);
var
  Index: Integer;
begin
  Index := IndexOf(State.Id);
  if Index < 0 then
  begin
    Index := Length(FStates);
    SetLength(FStates, Index + 1);
  end;
  FStates[Index] := State;
end;

procedure TListStates.Remove(const Id: string);
var
  Index: Integer;
begin
  Index := IndexOf(Id);
  if Index < 0 then
    Exit;
  while Index < High(FStates) do
  begin
    FStates[Index] := FStates[Index + 1];
    Inc(Index);
  end;
  SetLength(FStates, Length(FStates) - 1);
end;

function TListStates.Count: Integer;
begin
  Result := Length(FStates);
end;

function TListStates.Item(Index: Integer): TListState;
begin
  Result := FStates[Index];
end;

function CleanField(const Text: string): string;
begin
  Result := StringReplace(StringReplace(Text, '|', '/', [rfReplaceAll]), #10, ' ', [rfReplaceAll]);
  Result := StringReplace(Result, #13, ' ', [rfReplaceAll]);
end;

procedure TListStates.LoadText(const Text: string);
var
  Lines: TStringList;
  Index: Integer;
  Fields: TStringArray;
  State: TListState;
begin
  Clear;
  Lines := TStringList.Create;
  try
    Lines.Text := Text;
    for Index := 0 to Lines.Count - 1 do
    begin
      if (Trim(Lines[Index]) = '') or (Lines[Index][1] = '#') then
        Continue;
      Fields := Lines[Index].Split([' | ']);
      if Length(Fields) < 4 then
        Continue;
      State := Default(TListState);
      State.Id := Trim(Fields[0]);
      State.Enabled := Trim(Fields[1]) = 'on';
      State.WriteTime := StrToInt64Def(Trim(Fields[2]), 0);
      State.ExpiresHours := StrToIntDef(Trim(Fields[3]), 0);
      if Length(Fields) > 4 then
        State.Title := Trim(Fields[4]);
      if Length(Fields) > 5 then
        State.LastError := Trim(Fields[5]);
      if State.Id <> '' then
        Store(State);
    end;
  finally
    Lines.Free;
  end;
end;

function TListStates.ToText: string;
const
  OnNames: array[Boolean] of string = ('off', 'on');
var
  Index: Integer;
begin
  Result := '# id | on | written | expires hours | title | error'#10;
  for Index := 0 to High(FStates) do
    Result := Result + FStates[Index].Id + ' | ' + OnNames[FStates[Index].Enabled] + ' | ' +
      IntToStr(FStates[Index].WriteTime) + ' | ' + IntToStr(FStates[Index].ExpiresHours) + ' | ' +
      CleanField(FStates[Index].Title) + ' | ' + CleanField(FStates[Index].LastError) + #10;
end;

procedure TListStates.AddDefaults(Catalogue: TFilterListCatalogue);
var
  Index: Integer;
  State: TListState;
begin
  for Index := 0 to Catalogue.Count - 1 do
    if IndexOf(Catalogue.Entry(Index).Id) < 0 then
    begin
      State := Default(TListState);
      State.Id := Catalogue.Entry(Index).Id;
      State.Enabled := Catalogue.Entry(Index).OnByDefault;
      Store(State);
    end;
end;

function TListStates.IsEnabled(const Id: string): Boolean;
begin
  Result := Find(Id).Enabled;
end;

procedure TListStates.SetEnabled(const Id: string; Value: Boolean);
var
  State: TListState;
begin
  State := Find(Id);
  State.Enabled := Value;
  Store(State);
end;

end.
