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
  The system library's time zone database (Sys.ZoneRules,
  Sys.ZoneTransitions, Sys.ZoneFallback) against the build machine's
  compiled zones, on the host.

    TimeZoneTest ZONEINFO-DIRECTORY

  Reads ZONEINFO-DIRECTORY/tzdata.zi and, for every zone and link in
  it, compares the moments the clocks change, their offsets, daylight
  saving flags and abbreviations from 1800 to 2037 with what zic made
  of the same data (ZONEINFO-DIRECTORY/NAME, a TZif file). Then checks
  moments past the table (the rules that run on for ever), finding
  changes forwards and backwards, local times that come twice or never,
  and the built-in fallback table. Both the database and the fallback
  table then check a battery backed clock that keeps local time
  (Sys.HardwareClockZone): its offset from a reading and at a moment,
  a reading taken at start corrected once the offset is known, readings
  turned back into moments across daylight saving's changes (the hour
  that comes twice read as the first) in Chicago, Sydney (the southern
  hemisphere's summer) and Tokyo (no daylight saving). Every failure prints a line; the
  exit code is 1 if any check failed.

  This is a host tool, built with the normal Free Pascal runtime library.
}
program TimeZoneTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Classes,
  Runtime.Time,
  Sys.ZoneRules,
  Sys.ZoneTransitions,
  Sys.ZoneFallback,
  Sys.HardwareClockZone;

const
  { 1800-01-01 and 2038-01-01. }
  FirstCompared = -5364662400;
  LastCompared = 2145916800;

type
  TReferenceType = record
    Offset: LongInt;
    IsDaylight: Boolean;
    Abbreviation: string;
  end;

  TReferenceZone = record
    Times: array of Int64;
    Types: array of Integer;
    TypeList: array of TReferenceType;
  end;

var
  Checks, Failures: Integer;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    if Failures <= 60 then
      WriteLn('FAIL ', What);
  end;
end;

function ReadFileText(const Path: string; out Text: RawByteString): Boolean;
var
  Stream: TFileStream;
begin
  Text := '';
  Result := FileExists(Path);
  if not Result then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead or fmShareDenyNone);
  try
    SetLength(Text, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Text[1], Stream.Size);
  finally
    Stream.Free;
  end;
end;

function BigEndian32(const Data: RawByteString; Position: Integer): LongInt;
begin
  Result := LongInt((LongWord(Ord(Data[Position])) shl 24) or (LongWord(Ord(Data[Position + 1])) shl 16) or
    (LongWord(Ord(Data[Position + 2])) shl 8) or LongWord(Ord(Data[Position + 3])));
end;

function BigEndian64(const Data: RawByteString; Position: Integer): Int64;
begin
  Result := Int64((QWord(LongWord(BigEndian32(Data, Position))) shl 32) or
    QWord(LongWord(BigEndian32(Data, Position + 4))));
end;

{ The version 2 (64-bit) part of a TZif file. }
function ReadReference(const Data: RawByteString; out Zone: TReferenceZone): Boolean;
var
  Position, Index, Count, TypeCount, CharCount, LeapCount, StandardCount, UtCount: Integer;
  Characters: string;
  AbbreviationIndex, Ending: Integer;

  procedure ReadCounts;
  begin
    UtCount := BigEndian32(Data, Position + 20);
    StandardCount := BigEndian32(Data, Position + 24);
    LeapCount := BigEndian32(Data, Position + 28);
    Count := BigEndian32(Data, Position + 32);
    TypeCount := BigEndian32(Data, Position + 36);
    CharCount := BigEndian32(Data, Position + 40);
    Inc(Position, 44);
  end;

begin
  Result := (Length(Data) > 44) and (Copy(Data, 1, 4) = 'TZif') and (Data[5] >= '2');
  if not Result then
    Exit;
  Position := 1;
  ReadCounts;
  Inc(Position, Count * 5 + TypeCount * 6 + CharCount + LeapCount * 8 + StandardCount + UtCount);
  ReadCounts;
  SetLength(Zone.Times, Count);
  SetLength(Zone.Types, Count);
  for Index := 0 to Count - 1 do
    Zone.Times[Index] := BigEndian64(Data, Position + Index * 8);
  Inc(Position, Count * 8);
  for Index := 0 to Count - 1 do
    Zone.Types[Index] := Ord(Data[Position + Index]);
  Inc(Position, Count);
  SetLength(Zone.TypeList, TypeCount);
  Characters := Copy(Data, Position + TypeCount * 6, CharCount);
  for Index := 0 to TypeCount - 1 do
  begin
    Zone.TypeList[Index].Offset := BigEndian32(Data, Position + Index * 6);
    Zone.TypeList[Index].IsDaylight := Data[Position + Index * 6 + 4] <> #0;
    AbbreviationIndex := Ord(Data[Position + Index * 6 + 5]) + 1;
    Ending := AbbreviationIndex;
    while (Ending <= Length(Characters)) and (Characters[Ending] <> #0) do
      Inc(Ending);
    Zone.TypeList[Index].Abbreviation := Copy(Characters, AbbreviationIndex, Ending - AbbreviationIndex);
  end;
end;

function ReferenceAt(const Zone: TReferenceZone; Time: Int64): TReferenceType;
var
  Index: Integer;
begin
  Result := Zone.TypeList[0];
  for Index := 0 to High(Zone.Times) do
    if Zone.Times[Index] <= Time then
      Result := Zone.TypeList[Zone.Types[Index]]
    else
      Break;
end;

procedure CompareAt(const Name: string; Compiled: TCompiledZone; const Reference: TReferenceZone; Time: Int64);
var
  Ours: TZoneState;
  Theirs: TReferenceType;
begin
  if (Time < FirstCompared) or (Time >= LastCompared) then
    Exit;
  Ours := Compiled.StateAt(Time);
  Theirs := ReferenceAt(Reference, Time);
  Check((Ours.Offset = Theirs.Offset) and (Ours.IsDaylight = Theirs.IsDaylight) and
    (Ours.Abbreviation = Theirs.Abbreviation),
    Format('%s at %d: %d %s %s, zic %d %s %s', [Name, Time, Ours.Offset, BoolToStr(Ours.IsDaylight, True),
    Ours.Abbreviation, Theirs.Offset, BoolToStr(Theirs.IsDaylight, True), Theirs.Abbreviation]));
end;

procedure CompareZone(const Directory, Name: string; Database: TZoneDatabase; ZoneIndex: Integer);
var
  Data: RawByteString;
  Reference: TReferenceZone;
  Compiled: TCompiledZone;
  Index: Integer;
  At, Time: Int64;
  Previous: LongInt;
begin
  if not ReadFileText(IncludeTrailingPathDelimiter(Directory) + Name, Data) or not ReadReference(Data, Reference) then
  begin
    Check(False, Name + ': no TZif file to compare with');
    Exit;
  end;
  Compiled := TCompiledZone.Create(Database, ZoneIndex);
  try
    for Index := 0 to High(Reference.Times) do
    begin
      CompareAt(Name, Compiled, Reference, Reference.Times[Index] - 1);
      CompareAt(Name, Compiled, Reference, Reference.Times[Index]);
    end;
    for Index := 0 to High(Compiled.Transitions) do
    begin
      CompareAt(Name, Compiled, Reference, Compiled.Transitions[Index].At - 1);
      CompareAt(Name, Compiled, Reference, Compiled.Transitions[Index].At);
    end;
    { Every offset change, found forwards, is one of zic's. }
    Time := FirstCompared;
    Previous := Compiled.OffsetAt(Time);
    while Compiled.NextOffsetChange(Time, At) and (At < LastCompared) do
    begin
      Check(At > Time, Name + ': the next change goes back');
      if At <= Time then
        Break;
      Check(ReferenceAt(Reference, At).Offset <> ReferenceAt(Reference, At - 1).Offset,
        Format('%s: a change at %d zic has not', [Name, At]));
      Check(Compiled.OffsetAt(At) <> Previous, Format('%s: the change at %d changes nothing', [Name, At]));
      Previous := Compiled.OffsetAt(At);
      Time := At;
    end;
  finally
    Compiled.Free;
  end;
end;

function FindZone(Database: TZoneDatabase; const Name: string): Integer;
var
  Index, Link, Hops: Integer;
  Wanted: string;
begin
  Wanted := Name;
  for Hops := 0 to 8 do
  begin
    for Index := 0 to High(Database.Zones) do
      if Database.Zones[Index].Name = Wanted then
        Exit(Index);
    Link := -1;
    for Index := 0 to High(Database.Links) do
      if Database.Links[Index].Name = Wanted then
        Link := Index;
    if Link < 0 then
      Break;
    Wanted := Database.Links[Link].Target;
  end;
  Result := -1;
end;

function Moment(Year, Month, Day, Hour, Minute: LongInt): Int64;
begin
  Result := CalendarToUnixTime(Year, Month, Day, Hour, Minute, 0);
end;

procedure CheckState(Database: TZoneDatabase; const Name: string; Time: Int64; Offset: LongInt;
  const Abbreviation: string);
var
  Index: Integer;
  Compiled: TCompiledZone;
  State: TZoneState;
begin
  Index := FindZone(Database, Name);
  Check(Index >= 0, Name + ' is known');
  if Index < 0 then
    Exit;
  Compiled := TCompiledZone.Create(Database, Index);
  try
    State := Compiled.StateAt(Time);
    Check((State.Offset = Offset) and (State.Abbreviation = Abbreviation),
      Format('%s at %d: %d %s, wanted %d %s', [Name, Time, State.Offset, State.Abbreviation, Offset, Abbreviation]));
  finally
    Compiled.Free;
  end;
end;

procedure CheckChanges(Database: TZoneDatabase);
var
  Compiled: TCompiledZone;
  At: Int64;
begin
  Compiled := TCompiledZone.Create(Database, FindZone(Database, 'America/New_York'));
  try
    { Far past the table: the second Sunday of March 2300 is the 11th. }
    Check(Compiled.NextOffsetChange(Moment(2300, 1, 1, 0, 0), At) and (At = Moment(2300, 3, 11, 7, 0)),
      'New York''s first change in 2300');
    Check(Compiled.PreviousOffsetChange(Moment(2300, 1, 1, 0, 0), At) and (At = Moment(2299, 11, 5, 6, 0)),
      'New York''s last change in 2299');
    Check(Compiled.NextOffsetChange(Moment(2037, 12, 31, 0, 0), At) and (At = Moment(2038, 3, 14, 7, 0)),
      'New York''s first change in 2038');
    Check(Compiled.PreviousOffsetChange(Moment(1883, 11, 18, 17, 0), At) = False, 'New York before 1883');
    { The hour skipped and the hour twice. }
    Check(Compiled.LocalToUniversal(Moment(2026, 3, 8, 2, 30)) = Moment(2026, 3, 8, 7, 30),
      'New York''s skipped hour');
    Check(Compiled.LocalToUniversal(Moment(2026, 11, 1, 1, 30)) = Moment(2026, 11, 1, 5, 30),
      'New York''s hour that comes twice');
    Check(Compiled.LocalToUniversal(Moment(2026, 7, 4, 12, 0)) = 1783180800, 'New York in July');
  finally
    Compiled.Free;
  end;
end;

{ A clock in Name's local time, as the system settings service and the
  kernel use it. Standard and Daylight are the zone's offsets in
  winter and summer of 2026 (northern hemisphere's months); the changes
  are the moments (UTC) daylight saving begins and ends in 2026, or 0
  for a zone without. }
procedure CheckHardwareClockZone(Database: TZoneDatabase; const Name: string; January, July: LongInt;
  FirstChange, SecondChange: Int64);
var
  Index: Integer;
  Zone: TCompiledZone;
  Truth, Reading, Wall, Moved, At, Time: Int64;
  Wanted: LongInt;
  Mismatches: Integer;
  Expected: Int64;
begin
  Index := FindZone(Database, Name);
  Check(Index >= 0, Name + ' is known (hardware clock)');
  if Index < 0 then
    Exit;
  Zone := TCompiledZone.Create(Database, Index);
  try
    Check(HardwareClockOffsetOfReading(Zone, Moment(2026, 1, 15, 12, 0)) = January,
      Name + ': a January reading''s offset');
    Check(HardwareClockOffsetOfReading(Zone, Moment(2026, 7, 15, 12, 0)) = July, Name + ': a July reading''s offset');
    Check(HardwareClockOffsetAt(Zone, Moment(2026, 1, 15, 12, 0)) = January, Name + ': the offset in January');
    Check(HardwareClockOffsetAt(Zone, Moment(2026, 7, 15, 12, 0)) = July, Name + ': the offset in July');
    { Start: the kernel took the reading for UTC (offset 0); the offset
      given moves the clock by 0 less it, onto the truth. }
    Truth := Moment(2026, 12, 21, 18, 0);
    Reading := HardwareClockReadingAt(Zone, Truth);
    Wall := Reading;
    Wanted := WantedHardwareClockOffset(Zone, True, True, Wall, 0);
    Moved := 0 - Wanted;
    Check(Wall + Moved = Truth, Format('%s: the start''s reading corrected (%d, wanted %d)', [Name, Wall + Moved, Truth]));
    Truth := Moment(2026, 7, 4, 9, 30);
    Wall := HardwareClockReadingAt(Zone, Truth);
    Check(Wall - WantedHardwareClockOffset(Zone, True, True, Wall, 0) = Truth, Name + ': a summer start corrected');
    { A clock already right (or the zone's offset changing): the zone's
      offset now; keeping UTC: 0. }
    Check(WantedHardwareClockOffset(Zone, True, False, Truth, 0) = July, Name + ': the offset once the clock is right');
    Check(WantedHardwareClockOffset(Zone, False, True, Truth, 0) = 0, Name + ': a clock that keeps UTC');
    { A reading taken with an offset already given (resume, the setting
      changed back and forth). }
    Check(WantedHardwareClockOffset(Zone, True, True, Truth, July) = July, Name + ': a reading with its offset');
    { Every half hour of 2026: a reading turns back into its moment,
      but in the hour that comes twice the second time reads as the
      first (an hour early) - a clock in local time cannot tell. }
    Mismatches := 0;
    Time := Moment(2026, 1, 1, 0, 15);
    while Time < Moment(2027, 1, 1, 0, 0) do
    begin
      Expected := Time;
      if (SecondChange <> 0) and (Time >= SecondChange) and (Time < SecondChange + 3600) and (January < July) then
        Expected := Time - 3600;
      if (FirstChange <> 0) and (Time >= FirstChange) and (Time < FirstChange + 3600) and (January > July) then
        Expected := Time - 3600;
      if MomentOfHardwareClockReading(Zone, HardwareClockReadingAt(Zone, Time)) <> Expected then
        Inc(Mismatches);
      Time := Time + 1800;
    end;
    Check(Mismatches = 0, Format('%s: %d readings of 2026 turned back wrong', [Name, Mismatches]));
    if FirstChange = 0 then
      Check(not NextHardwareClockOffsetChange(Zone, Moment(2026, 1, 1, 0, 0), At) or (At > Moment(2027, 1, 1, 0, 0)),
        Name + ': no change in 2026')
    else
    begin
      Check(NextHardwareClockOffsetChange(Zone, Moment(2026, 1, 1, 0, 0), At) and (At = FirstChange),
        Format('%s: the first change of 2026 (%d, wanted %d)', [Name, At, FirstChange]));
      Check(NextHardwareClockOffsetChange(Zone, FirstChange, At) and (At = SecondChange),
        Format('%s: the second change of 2026 (%d, wanted %d)', [Name, At, SecondChange]));
    end;
  finally
    Zone.Free;
  end;
  Check(HardwareClockOffsetOfReading(nil, Moment(2026, 7, 1, 0, 0)) = 0, 'UTC: a reading''s offset');
end;

procedure CheckHardwareClock(Database: TZoneDatabase);
begin
  { Chicago: CDT from 2026-03-08 02:00 CST (08:00 UTC) to 2026-11-01
    02:00 CDT (07:00 UTC). The skipped hour reads as standard time. }
  CheckHardwareClockZone(Database, 'America/Chicago', -21600, -18000, Moment(2026, 3, 8, 8, 0),
    Moment(2026, 11, 1, 7, 0));
  { Sydney: AEDT until 2026-04-05 03:00 (04-04 16:00 UTC), again from
    2026-10-04 02:00 AEST (10-03 16:00 UTC). }
  CheckHardwareClockZone(Database, 'Australia/Sydney', 39600, 36000, Moment(2026, 4, 4, 16, 0),
    Moment(2026, 10, 3, 16, 0));
  CheckHardwareClockZone(Database, 'Asia/Tokyo', 32400, 32400, 0, 0);
end;

procedure CheckFallback;
var
  Database: TZoneDatabase;
begin
  Database := TZoneDatabase.Create;
  try
    Check(Database.ReadSource(FallbackZoneSource), 'the fallback table reads');
    Database.ReadZoneTable(FallbackZoneTable);
    Check(Length(Database.CountryZoneNames) = Length(Database.Zones), 'the fallback table lists its zones');
    CheckState(Database, 'Europe/Berlin', Moment(2026, 7, 1, 12, 0), 7200, 'CEST');
    CheckState(Database, 'Europe/Berlin', Moment(2026, 1, 1, 12, 0), 3600, 'CET');
    CheckState(Database, 'America/New_York', Moment(2026, 7, 1, 12, 0), -14400, 'EDT');
    CheckState(Database, 'Australia/Sydney', Moment(2026, 1, 1, 12, 0), 39600, 'AEDT');
    CheckState(Database, 'Pacific/Auckland', Moment(2026, 7, 1, 12, 0), 43200, 'NZST');
    CheckState(Database, 'UTC', Moment(2026, 7, 1, 12, 0), 0, 'UTC');
    CheckState(Database, 'Asia/Kolkata', Moment(2026, 7, 1, 12, 0), 19800, 'IST');
    CheckHardwareClock(Database);
  finally
    Database.Free;
  end;
end;

var
  Directory: string;
  Text: RawByteString;
  Database: TZoneDatabase;
  Index, ZoneIndex: Integer;
  Compared: Integer;
begin
  if ParamCount < 1 then
  begin
    WriteLn('Usage: TimeZoneTest ZONEINFO-DIRECTORY');
    Halt(2);
  end;
  Directory := ParamStr(1);
  Checks := 0;
  Failures := 0;
  CheckFallback;
  if not ReadFileText(IncludeTrailingPathDelimiter(Directory) + 'tzdata.zi', Text) then
  begin
    WriteLn('SKIP no ', Directory, '/tzdata.zi: only the fallback table checked');
    WriteLn('TOTAL ', Checks, ' checks, ', Failures, ' failed');
    Halt(Ord(Failures > 0));
  end;
  Database := TZoneDatabase.Create;
  try
    Check(Database.ReadSource(Text), 'tzdata.zi reads');
    if ReadFileText(IncludeTrailingPathDelimiter(Directory) + 'zone.tab', Text) then
      Database.ReadZoneTable(Text);
    Check(Length(Database.CountryZoneNames) > 300, 'zone.tab reads');
    Compared := 0;
    for Index := 0 to High(Database.Zones) do
    begin
      CompareZone(Directory, Database.Zones[Index].Name, Database, Index);
      Inc(Compared);
    end;
    for Index := 0 to High(Database.Links) do
    begin
      ZoneIndex := FindZone(Database, Database.Links[Index].Name);
      Check(ZoneIndex >= 0, Database.Links[Index].Name + ' leads to a zone');
      if ZoneIndex >= 0 then
      begin
        CompareZone(Directory, Database.Links[Index].Name, Database, ZoneIndex);
        Inc(Compared);
      end;
    end;
    CheckState(Database, 'Europe/London', 0, 3600, 'BST');
    CheckState(Database, 'Africa/Asmera', 0, 10800, 'EAT');
    CheckState(Database, 'Europe/Berlin', Moment(275000, 7, 1, 0, 0), 7200, 'CEST');
    CheckState(Database, 'Australia/Sydney', Moment(2400, 1, 15, 0, 0), 39600, 'AEDT');
    CheckState(Database, 'Europe/Dublin', Moment(2100, 1, 15, 0, 0), 0, 'GMT');
    CheckState(Database, 'Europe/Dublin', Moment(2100, 7, 15, 0, 0), 3600, 'IST');
    CheckChanges(Database);
    CheckHardwareClock(Database);
    WriteLn('compared ', Compared, ' zones and links (tzdata ', Database.Version, ')');
  finally
    Database.Free;
  end;
  WriteLn('TOTAL ', Checks, ' checks, ', Failures, ' failed');
  Halt(Ord(Failures > 0));
end.
