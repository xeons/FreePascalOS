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
  The time zone database: a zone's offset from UTC at any moment, past,
  present or future.

  The IANA database (public domain) is on the system disk in
  /usr/share/zoneinfo ($TZDIR when set): tzdata.zi, every zone with its
  whole history and every link (old names such as Asia/Calcutta and
  Africa/Asmera included), and zone.tab, the zones of each country,
  which are the ones offered to choose from. It is read once per
  process, when first asked for (Sys.ZoneRules), and a zone's moments of
  change are worked out the first time it is used (Sys.ZoneTransitions);
  both are kept for the life of the process and shared by its threads.
  Without the files a built-in table of the zones people use most, with
  today's daylight saving rules, stands in (Sys.ZoneFallback).

  A zone is known by its name as in the database, any of its names; the
  zone a program shows times in is Sys.LocalTime's. libjavascript's
  Temporal and Intl read their zones from here on FreePascalOS
  (Js.SystemClock), so a process parses the database once.
}
unit Sys.TimeZones;

{$mode objfpc}{$H+}

interface

uses
  Runtime.Time,
  Sys.ZoneTransitions;

type
  PTimeZone = ^TTimeZone;
  TTimeZone = record
    Name: PChar;
    { For another name of a zone (a link: Asia/Calcutta), that zone; nil
      for a zone's own name. }
    Target: PTimeZone;
    { In zone.tab: a country's zone, among those offered to choose
      from. }
    IsListed: Boolean;
    { The zone's entry in the database (the target's, for a link). }
    ZoneIndex: LongInt;
  end;

  { What a zone's clocks say at one moment. }
  TZoneOffset = record
    { Seconds east of UTC. }
    Offset: LongInt;
    Abbreviation: PChar;
    IsDaylight: Boolean;
  end;

const
  DefaultZoneInfoDirectory = '/usr/share/zoneinfo';

{ The zones to choose from (zone.tab's and UTC), from the farthest west
  to the farthest east by their standard time today; nil past the
  last. }
function TimeZoneCount: Integer;
function TimeZoneAt(Index: Integer): PTimeZone;
{ Every name the database knows, zones and links, sorted by name. }
function TimeZoneNameCount: Integer;
function TimeZoneNameAt(Index: Integer): PTimeZone;
{ The zone or link called Name (exactly, as in the database), or nil. }
function FindTimeZone(Name: PChar): PTimeZone;
function UtcTimeZone: PTimeZone;
{ The database's version ("2026f"; "" for the built-in table). }
function TimeZoneDatabaseVersion: string;
{ True when the built-in table stands in for the database. }
function UsingFallbackTimeZones: Boolean;

{ The zone's offset at the moment Time (UTC); nil is UTC. }
function ZoneOffsetAt(Zone: PTimeZone; Time: TUnixTime): TZoneOffset;
{ The moment the zone's clocks show the given local time. In the hour
  that comes twice when clocks go back, the first one; in the hour
  skipped when they go forward, as if the time before went on. }
function ZoneLocalTimeToUnixTime(Zone: PTimeZone; Year, Month, Day, Hour, Minute, Second: LongInt): TUnixTime;
{ The first change of the zone's UTC offset after Time (strictly). }
function NextZoneOffsetChange(Zone: PTimeZone; Time: TUnixTime; out At: TUnixTime): Boolean;
{ The last change of the zone's UTC offset before Time (strictly). }
function PreviousZoneOffsetChange(Zone: PTimeZone; Time: TUnixTime; out At: TUnixTime): Boolean;
{ The zone's rules (Sys.ZoneTransitions), kept for the life of the
  process; nil for UTC and a zone that cannot be read. }
function ZoneRulesOf(Zone: PTimeZone): TCompiledZone;

implementation

uses
  Abi.SystemCalls,
  Sys.Files,
  Sys.Locks,
  Sys.Environment,
  Sys.ZoneRules,
  Sys.ZoneFallback;

const
  ReadChunkBytes = 16384;
  UtcAbbreviation: PChar = 'UTC';

var
  DatabaseLock: TLock;
  Loaded: Boolean = False;
  Database: TZoneDatabase = nil;
  IsFallback: Boolean = False;
  { Every name, sorted; their texts are kept in NameTexts. }
  NameTexts: array of string;
  Names: array of TTimeZone;
  { The compiled zones, by their index in the database. }
  CompiledZones: array of TCompiledZone;
  ListLoaded: Boolean = False;
  Listed: array of PTimeZone;

function ReadWholeFile(const Path: string; out Text: string): Boolean;
var
  Handle: Int64;
  Chunk: array[0..ReadChunkBytes - 1] of Char;
  Read: Int64;
  Used: SizeInt;
begin
  Text := '';
  Handle := OpenFile(PChar(Path), OpenRead);
  if Handle < 0 then
    Exit(False);
  Used := 0;
  repeat
    Read := ReadFile(Handle, @Chunk[0], SizeOf(Chunk));
    if Read > 0 then
    begin
      if Used + Read > Length(Text) then
        SetLength(Text, (Used + Read) * 2);
      Move(Chunk[0], Text[Used + 1], Read);
      Inc(Used, Read);
    end;
  until Read <= 0;
  CloseFile(Handle);
  SetLength(Text, Used);
  Result := Read = 0;
end;

function ZoneInfoDirectory: string;
begin
  Result := GetVariable('TZDIR');
  if Result = '' then
    Result := DefaultZoneInfoDirectory;
end;

{ Name order: byte by byte. }
function CompareNames(First, Second: PChar): Integer;
begin
  while (First^ <> #0) and (First^ = Second^) do
  begin
    Inc(First);
    Inc(Second);
  end;
  Result := Ord(First^) - Ord(Second^);
end;

function FindNameIndex(Name: PChar): Integer;
var
  Low, High, Middle, Comparison: Integer;
begin
  Low := 0;
  High := Length(Names) - 1;
  while Low <= High do
  begin
    Middle := (Low + High) div 2;
    Comparison := CompareNames(Names[Middle].Name, Name);
    if Comparison = 0 then
      Exit(Middle);
    if Comparison < 0 then
      Low := Middle + 1
    else
      High := Middle - 1;
  end;
  Result := -1;
end;

procedure SortNameTexts;
var
  Index, Slot, Gap: Integer;
  Item: string;
begin
  Gap := Length(NameTexts) div 2;
  while Gap > 0 do
  begin
    for Index := Gap to High(NameTexts) do
    begin
      Item := NameTexts[Index];
      Slot := Index;
      while (Slot >= Gap) and (NameTexts[Slot - Gap] > Item) do
      begin
        NameTexts[Slot] := NameTexts[Slot - Gap];
        Dec(Slot, Gap);
      end;
      NameTexts[Slot] := Item;
    end;
    Gap := Gap div 2;
  end;
end;

{ The names, sorted, each knowing its zone. }
procedure BuildNames;
var
  Index, Count, Found, Hops: Integer;
  LinkTarget: array of string;
  Wanted: string;
begin
  Count := Length(Database.Zones) + Length(Database.Links);
  SetLength(NameTexts, Count);
  for Index := 0 to High(Database.Zones) do
    NameTexts[Index] := Database.Zones[Index].Name;
  for Index := 0 to High(Database.Links) do
    NameTexts[Length(Database.Zones) + Index] := Database.Links[Index].Name;
  SortNameTexts;
  SetLength(Names, Count);
  SetLength(LinkTarget, Count);
  for Index := 0 to Count - 1 do
  begin
    Names[Index].Name := PChar(NameTexts[Index]);
    Names[Index].Target := nil;
    Names[Index].IsListed := False;
    Names[Index].ZoneIndex := -1;
    LinkTarget[Index] := '';
  end;
  for Index := 0 to High(Database.Zones) do
  begin
    Found := FindNameIndex(PChar(Database.Zones[Index].Name));
    if Found >= 0 then
      Names[Found].ZoneIndex := Index;
  end;
  for Index := 0 to High(Database.Links) do
  begin
    Found := FindNameIndex(PChar(Database.Links[Index].Name));
    if (Found >= 0) and (Names[Found].ZoneIndex < 0) then
      LinkTarget[Found] := Database.Links[Index].Target;
  end;
  { A link names a zone, or another link (followed to its zone). }
  for Index := 0 to Count - 1 do
  begin
    if LinkTarget[Index] = '' then
      Continue;
    Wanted := LinkTarget[Index];
    for Hops := 0 to 8 do
    begin
      Found := FindNameIndex(PChar(Wanted));
      if (Found < 0) or (Names[Found].ZoneIndex >= 0) or (LinkTarget[Found] = '') then
        Break;
      Wanted := LinkTarget[Found];
    end;
    if (Found >= 0) and (Names[Found].ZoneIndex >= 0) then
    begin
      Names[Index].Target := @Names[Found];
      Names[Index].ZoneIndex := Names[Found].ZoneIndex;
    end;
  end;
  for Index := 0 to High(Database.CountryZoneNames) do
  begin
    Found := FindNameIndex(PChar(Database.CountryZoneNames[Index]));
    if (Found >= 0) and (Names[Found].ZoneIndex >= 0) then
      Names[Found].IsListed := True;
  end;
  SetLength(CompiledZones, Length(Database.Zones));
end;

procedure LoadDatabase;
var
  Directory, Text: string;
begin
  Database := TZoneDatabase.Create;
  Directory := ZoneInfoDirectory;
  IsFallback := not ReadWholeFile(Directory + '/tzdata.zi', Text) or not Database.ReadSource(Text);
  if IsFallback then
  begin
    Database.Free;
    Database := TZoneDatabase.Create;
    Database.ReadSource(FallbackZoneSource);
    Database.ReadZoneTable(FallbackZoneTable);
  end
  else if ReadWholeFile(Directory + '/zone.tab', Text) then
    Database.ReadZoneTable(Text);
  BuildNames;
end;

procedure EnsureLoaded;
begin
  if Loaded then
  begin
    ReadBarrier;
    Exit;
  end;
  AcquireLock(DatabaseLock);
  if not Loaded then
  begin
    LoadDatabase;
    WriteBarrier;
    Loaded := True;
  end;
  ReleaseLock(DatabaseLock);
end;

function CompiledZoneOf(Zone: PTimeZone): TCompiledZone;
var
  Index: LongInt;
begin
  Result := nil;
  if Zone = nil then
    Exit;
  EnsureLoaded;
  Index := Zone^.ZoneIndex;
  if (Index < 0) or (Index > High(CompiledZones)) then
    Exit;
  Result := CompiledZones[Index];
  if Result <> nil then
  begin
    ReadBarrier;
    Exit;
  end;
  AcquireLock(DatabaseLock);
  Result := CompiledZones[Index];
  if Result = nil then
  begin
    Result := TCompiledZone.Create(Database, Index);
    WriteBarrier;
    CompiledZones[Index] := Result;
  end;
  ReleaseLock(DatabaseLock);
end;

function TimeZoneNameCount: Integer;
begin
  EnsureLoaded;
  Result := Length(Names);
end;

function TimeZoneNameAt(Index: Integer): PTimeZone;
begin
  EnsureLoaded;
  if (Index < 0) or (Index >= Length(Names)) then
    Exit(nil);
  Result := @Names[Index];
end;

function FindTimeZone(Name: PChar): PTimeZone;
var
  Index: Integer;
begin
  if Name = nil then
    Exit(nil);
  EnsureLoaded;
  Index := FindNameIndex(Name);
  if (Index < 0) or (Names[Index].ZoneIndex < 0) then
    Exit(nil);
  Result := @Names[Index];
end;

function UtcTimeZone: PTimeZone;
begin
  Result := FindTimeZone('UTC');
end;

function TimeZoneDatabaseVersion: string;
begin
  EnsureLoaded;
  Result := Database.Version;
end;

function UsingFallbackTimeZones: Boolean;
begin
  EnsureLoaded;
  Result := IsFallback;
end;

{ Today's standard offset: the last era's. }
function StandardOffsetOf(Zone: PTimeZone): LongInt;
var
  Entry: TZoneEntry;
begin
  Entry := Database.Zones[Zone^.ZoneIndex];
  Result := Database.Eras[Entry.FirstEra + Entry.EraCount - 1].StandardOffset;
end;

function ListedBefore(First, Second: PTimeZone): Boolean;
var
  FirstOffset, SecondOffset: LongInt;
begin
  FirstOffset := StandardOffsetOf(First);
  SecondOffset := StandardOffsetOf(Second);
  if FirstOffset <> SecondOffset then
    Result := FirstOffset < SecondOffset
  else
    Result := CompareNames(First^.Name, Second^.Name) < 0;
end;

procedure BuildList;
var
  Index, Count, Slot: Integer;
  Utc, Item: PTimeZone;
begin
  Count := 0;
  SetLength(Listed, Length(Names) + 1);
  for Index := 0 to High(Names) do
    if Names[Index].IsListed then
    begin
      Listed[Count] := @Names[Index];
      Inc(Count);
    end;
  Utc := UtcTimeZone;
  if (Utc <> nil) and not Utc^.IsListed then
  begin
    Listed[Count] := Utc;
    Inc(Count);
  end;
  SetLength(Listed, Count);
  for Index := 1 to Count - 1 do
  begin
    Item := Listed[Index];
    Slot := Index;
    while (Slot > 0) and ListedBefore(Item, Listed[Slot - 1]) do
    begin
      Listed[Slot] := Listed[Slot - 1];
      Dec(Slot);
    end;
    Listed[Slot] := Item;
  end;
end;

procedure EnsureList;
begin
  EnsureLoaded;
  if ListLoaded then
  begin
    ReadBarrier;
    Exit;
  end;
  AcquireLock(DatabaseLock);
  if not ListLoaded then
  begin
    BuildList;
    WriteBarrier;
    ListLoaded := True;
  end;
  ReleaseLock(DatabaseLock);
end;

function TimeZoneCount: Integer;
begin
  EnsureList;
  Result := Length(Listed);
end;

function TimeZoneAt(Index: Integer): PTimeZone;
begin
  EnsureList;
  if (Index < 0) or (Index >= Length(Listed)) then
    Exit(nil);
  Result := Listed[Index];
end;

function ZoneOffsetAt(Zone: PTimeZone; Time: TUnixTime): TZoneOffset;
var
  Compiled: TCompiledZone;
  State: TZoneState;
begin
  if Zone = nil then
    Zone := UtcTimeZone;
  Compiled := CompiledZoneOf(Zone);
  if Compiled = nil then
  begin
    Result.Offset := 0;
    Result.Abbreviation := UtcAbbreviation;
    Result.IsDaylight := False;
    Exit;
  end;
  { The abbreviation's text belongs to the compiled zone, which is kept
    for the life of the process. }
  State := Compiled.StateAt(Time);
  Result.Offset := State.Offset;
  Result.IsDaylight := State.IsDaylight;
  Result.Abbreviation := PChar(State.Abbreviation);
end;

function ZoneLocalTimeToUnixTime(Zone: PTimeZone; Year, Month, Day, Hour, Minute, Second: LongInt): TUnixTime;
var
  Compiled: TCompiledZone;
  Local: TUnixTime;
begin
  if Zone = nil then
    Zone := UtcTimeZone;
  Local := CalendarToUnixTime(Year, Month, Day, Hour, Minute, Second);
  Compiled := CompiledZoneOf(Zone);
  if Compiled = nil then
    Exit(Local);
  Result := Compiled.LocalToUniversal(Local);
end;

function NextZoneOffsetChange(Zone: PTimeZone; Time: TUnixTime; out At: TUnixTime): Boolean;
var
  Compiled: TCompiledZone;
begin
  At := 0;
  Compiled := CompiledZoneOf(Zone);
  Result := (Compiled <> nil) and Compiled.NextOffsetChange(Time, At);
end;

function PreviousZoneOffsetChange(Zone: PTimeZone; Time: TUnixTime; out At: TUnixTime): Boolean;
var
  Compiled: TCompiledZone;
begin
  At := 0;
  Compiled := CompiledZoneOf(Zone);
  Result := (Compiled <> nil) and Compiled.PreviousOffsetChange(Time, At);
end;

function ZoneRulesOf(Zone: PTimeZone): TCompiledZone;
begin
  Result := CompiledZoneOf(Zone);
end;

end.
