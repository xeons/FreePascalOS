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
  The IANA time zone database, read from its compiled form.

  Zone names and links come from tzdata.zi ("Z name ..." for a zone,
  "L target name" for a link) and zone.tab (whose names are primary
  identifiers even when they are links, as ECMA-402 asks). Each zone's
  offsets come from its TZif file (RFC 8536): the version 2 transition
  table with 64-bit times, and the POSIX TZ string of the footer for
  times after the table. Transitions that change only the abbreviation
  or the daylight saving flag are dropped: Temporal's transitions are
  changes of the UTC offset.

  On FreePascalOS the system library has the database already
  (Sys.TimeZones, worked out from tzdata.zi): Js.Platform's
  JsTimeZoneNames gives the names and JsFindZone, JsZoneOffsetSeconds
  and JsZoneOffsetChange a zone's offsets and changes, and no file is
  read here.

  The files are read through Js.Platform's JsReadTimeZoneFile, once,
  and kept for the life of the process; the database is shared by all
  realms and threads, guarded by a lock while it loads. Without a
  database only UTC (and its Etc/UTC, Etc/GMT and GMT spellings) is
  known.

  Times here are whole seconds since the epoch, offsets seconds east of
  UTC.
}
unit Js.Builtins.Temporal.ZoneInfo;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils;

type
  TPosixDateKind = (pdJulianNoLeap, pdJulianZero, pdMonthWeekDay);

  TPosixDateRule = record
    Kind: TPosixDateKind;
    Day, Month, Week, WeekDay: Integer;
    { Local time of day of the change, seconds (may be negative or past
      a day). }
    Time: Integer;
  end;

  { The footer's rule: a standard offset and maybe a daylight saving
    offset with its start and end. }
  TPosixZoneRule = record
    Valid, HasDaylight: Boolean;
    StandardOffset, DaylightOffset: Integer;
    StartRule, EndRule: TPosixDateRule;
  end;

  TZoneInfo = class
  private
    { A zone of the system's database (Js.Platform's JsFindZone), or
      nil for one read from its TZif file. }
    FSystemZone: Pointer;
    FTransitions: array of Int64;
    FOffsets: array of Integer;
    FInitialOffset: Integer;
    FLastRawTransition: Int64;
    FHasRawTransitions: Boolean;
    FRule: TPosixZoneRule;
    function RuleOffsetAt(Seconds: Int64): Integer;
    procedure RuleTransitionsOfYear(Year: Int64; out First, Second: Int64);
    function TableOffsetAt(Seconds: Int64): Integer;
  public
    constructor CreateForSystemZone(SystemZone: Pointer);
    { The UTC offset in effect at the instant. }
    function OffsetAt(Seconds: Int64): Integer;
    { The first offset change after Seconds (strictly). }
    function NextTransition(Seconds: Int64; out At: Int64): Boolean;
    { The last offset change before Seconds (strictly). }
    function PreviousTransition(Seconds: Int64; out At: Int64): Boolean;
  end;

{ Whether Name (in any case) names a zone or link; the identifier as the
  database spells it. }
function FindTimeZoneName(const Name: string; out CaseNormalized: string): Boolean;
{ The primary identifier of a known name. }
function PrimaryTimeZoneName(const CaseNormalized: string): string;
{ The zone of a known name (nil when its data cannot be read). }
function GetZoneInfo(const CaseNormalized: string): TZoneInfo;
{ The primary identifiers, sorted. }
function AvailablePrimaryTimeZones: TStringArray;
{ The system's time zone as a primary identifier ("UTC" when unknown). }
function SystemTimeZoneName: string;

{ Exposed for tests: parses a POSIX TZ string. }
function ParsePosixZoneRule(const Text: string; out Rule: TPosixZoneRule): Boolean;

implementation

uses
  Js.Platform,
  Js.Builtins.Temporal.Records;

type
  TZoneName = record
    LowerName, Name, Target: string;
    InZoneTable: Boolean;
    Zone: TZoneInfo;
    Loaded: Boolean;
  end;

var
  DatabaseLock: TRTLCriticalSection;
  DatabaseLoaded: Boolean;
  Names: array of TZoneName;

{ POSIX TZ strings }

function ParsePosixZoneRule(const Text: string; out Rule: TPosixZoneRule): Boolean;
var
  Position: Integer;

  function Peek: Char;
  begin
    if Position <= Length(Text) then
      Result := Text[Position]
    else
      Result := #0;
  end;

  function ReadNumber(out Value: Integer): Boolean;
  begin
    Value := 0;
    Result := Peek in ['0'..'9'];
    while Peek in ['0'..'9'] do
    begin
      Value := Value * 10 + Ord(Peek) - Ord('0');
      Inc(Position);
    end;
  end;

  function ReadName: Boolean;
  var
    Start: Integer;
  begin
    if Peek = '<' then
    begin
      while (Peek <> '>') and (Peek <> #0) do
        Inc(Position);
      Result := Peek = '>';
      Inc(Position);
      Exit;
    end;
    Start := Position;
    while Peek in ['A'..'Z', 'a'..'z'] do
      Inc(Position);
    Result := Position - Start >= 3;
  end;

  { [+-]hh[:mm[:ss]] as seconds. }
  function ReadTime(out Seconds: Integer): Boolean;
  var
    Negative: Boolean;
    Part: Integer;
  begin
    Negative := Peek = '-';
    if Peek in ['+', '-'] then
      Inc(Position);
    if not ReadNumber(Seconds) then
      Exit(False);
    Seconds := Seconds * 3600;
    if Peek = ':' then
    begin
      Inc(Position);
      if not ReadNumber(Part) then
        Exit(False);
      Inc(Seconds, Part * 60);
      if Peek = ':' then
      begin
        Inc(Position);
        if not ReadNumber(Part) then
          Exit(False);
        Inc(Seconds, Part);
      end;
    end;
    if Negative then
      Seconds := -Seconds;
    Result := True;
  end;

  function ReadDateRule(out DateRule: TPosixDateRule): Boolean;
  begin
    DateRule.Day := 0;
    DateRule.Month := 0;
    DateRule.Week := 0;
    DateRule.WeekDay := 0;
    DateRule.Time := 2 * 3600;
    if Peek = 'J' then
    begin
      Inc(Position);
      DateRule.Kind := pdJulianNoLeap;
      Result := ReadNumber(DateRule.Day);
    end
    else if Peek = 'M' then
    begin
      Inc(Position);
      DateRule.Kind := pdMonthWeekDay;
      Result := ReadNumber(DateRule.Month);
      if Result and (Peek = '.') then
      begin
        Inc(Position);
        Result := ReadNumber(DateRule.Week);
      end
      else
        Result := False;
      if Result and (Peek = '.') then
      begin
        Inc(Position);
        Result := ReadNumber(DateRule.WeekDay);
      end
      else
        Result := False;
      Result := Result and (DateRule.Month in [1..12]) and (DateRule.Week in [1..5]) and
        (DateRule.WeekDay in [0..6]);
    end
    else
    begin
      DateRule.Kind := pdJulianZero;
      Result := ReadNumber(DateRule.Day);
    end;
    if Result and (Peek = '/') then
    begin
      Inc(Position);
      Result := ReadTime(DateRule.Time);
    end;
  end;

var
  Offset: Integer;
begin
  FillChar(Rule, SizeOf(Rule), 0);
  Position := 1;
  Result := False;
  if not ReadName or not ReadTime(Offset) then
    Exit;
  Rule.StandardOffset := -Offset;
  Rule.DaylightOffset := Rule.StandardOffset;
  if Peek <> #0 then
  begin
    if not ReadName then
      Exit;
    Rule.HasDaylight := True;
    Rule.DaylightOffset := Rule.StandardOffset + 3600;
    if Peek in ['+', '-', '0'..'9'] then
    begin
      if not ReadTime(Offset) then
        Exit;
      Rule.DaylightOffset := -Offset;
    end;
    if Peek = ',' then
    begin
      Inc(Position);
      if not ReadDateRule(Rule.StartRule) or (Peek <> ',') then
        Exit;
      Inc(Position);
      if not ReadDateRule(Rule.EndRule) then
        Exit;
    end
    else
    begin
      { The United States' rule, POSIX's default. }
      Rule.StartRule.Kind := pdMonthWeekDay;
      Rule.StartRule.Month := 3;
      Rule.StartRule.Week := 2;
      Rule.StartRule.WeekDay := 0;
      Rule.StartRule.Time := 7200;
      Rule.EndRule := Rule.StartRule;
      Rule.EndRule.Month := 11;
      Rule.EndRule.Week := 1;
    end;
    if Peek <> #0 then
      Exit;
    if Rule.DaylightOffset = Rule.StandardOffset then
      Rule.HasDaylight := False;
  end;
  Rule.Valid := True;
  Result := True;
end;

{ The epoch day a date rule falls on in the year. }
function DateRuleEpochDay(const DateRule: TPosixDateRule; Year: Int64): Int64;
var
  FirstOfMonth: Int64;
  FirstWeekDay, Day, MonthLength: Integer;
begin
  case DateRule.Kind of
    pdJulianNoLeap:
      begin
        Result := ISODateToEpochDays(Year, 1, 1) + DateRule.Day - 1;
        if IsLeapYear(Year) and (DateRule.Day >= 60) then
          Inc(Result);
      end;
    pdJulianZero:
      Result := ISODateToEpochDays(Year, 1, 1) + DateRule.Day;
  else
    begin
      FirstOfMonth := ISODateToEpochDays(Year, DateRule.Month, 1);
      FirstWeekDay := FloorModulo(FirstOfMonth + 4, 7);
      Day := 1 + (DateRule.WeekDay - FirstWeekDay + 7) mod 7 + (DateRule.Week - 1) * 7;
      MonthLength := ISODaysInMonth(Year, DateRule.Month);
      while Day > MonthLength do
        Dec(Day, 7);
      Result := FirstOfMonth + Day - 1;
    end;
  end;
end;

{ TZoneInfo }

constructor TZoneInfo.CreateForSystemZone(SystemZone: Pointer);
begin
  inherited Create;
  FSystemZone := SystemZone;
end;

procedure TZoneInfo.RuleTransitionsOfYear(Year: Int64; out First, Second: Int64);
begin
  { First: daylight saving begins; Second: it ends. }
  First := DateRuleEpochDay(FRule.StartRule, Year) * 86400 + FRule.StartRule.Time - FRule.StandardOffset;
  Second := DateRuleEpochDay(FRule.EndRule, Year) * 86400 + FRule.EndRule.Time - FRule.DaylightOffset;
end;

function TZoneInfo.RuleOffsetAt(Seconds: Int64): Integer;
var
  Year: Int64;
  DaylightStart, DaylightEnd: Int64;
  InDaylight: Boolean;
begin
  if not FRule.HasDaylight then
    Exit(FRule.StandardOffset);
  Year := EpochDaysToISODate(FloorDivide(Seconds + FRule.StandardOffset, 86400)).Year;
  RuleTransitionsOfYear(Year, DaylightStart, DaylightEnd);
  if DaylightStart < DaylightEnd then
    InDaylight := (Seconds >= DaylightStart) and (Seconds < DaylightEnd)
  else
    InDaylight := not ((Seconds >= DaylightEnd) and (Seconds < DaylightStart));
  if InDaylight then
    Result := FRule.DaylightOffset
  else
    Result := FRule.StandardOffset;
end;

function TZoneInfo.TableOffsetAt(Seconds: Int64): Integer;
var
  LowIndex, HighIndex, Middle: Integer;
begin
  { The last transition at or before Seconds. }
  LowIndex := 0;
  HighIndex := Length(FTransitions) - 1;
  if (HighIndex < 0) or (Seconds < FTransitions[0]) then
    Exit(FInitialOffset);
  while LowIndex < HighIndex do
  begin
    Middle := (LowIndex + HighIndex + 1) div 2;
    if FTransitions[Middle] <= Seconds then
      LowIndex := Middle
    else
      HighIndex := Middle - 1;
  end;
  Result := FOffsets[LowIndex];
end;

function TZoneInfo.OffsetAt(Seconds: Int64): Integer;
begin
  if FSystemZone <> nil then
    Exit(JsZoneOffsetSeconds(FSystemZone, Seconds));
  if FRule.Valid and ((not FHasRawTransitions) or (Seconds >= FLastRawTransition)) then
    Result := RuleOffsetAt(Seconds)
  else
    Result := TableOffsetAt(Seconds);
end;

function TZoneInfo.NextTransition(Seconds: Int64; out At: Int64): Boolean;
var
  LowIndex, HighIndex, Middle: Integer;
  Year, Candidate, Best, Floor: Int64;
  Pair: array[0..1] of Int64;
  YearIndex, Index: Integer;
begin
  At := 0;
  if FSystemZone <> nil then
    Exit(JsZoneOffsetChange(FSystemZone, Seconds, True, At));
  { From the table. }
  if (Length(FTransitions) > 0) and (FTransitions[High(FTransitions)] > Seconds) then
  begin
    LowIndex := 0;
    HighIndex := Length(FTransitions) - 1;
    while LowIndex < HighIndex do
    begin
      Middle := (LowIndex + HighIndex) div 2;
      if FTransitions[Middle] > Seconds then
        HighIndex := Middle
      else
        LowIndex := Middle + 1;
    end;
    At := FTransitions[LowIndex];
    Exit(True);
  end;
  if not (FRule.Valid and FRule.HasDaylight) then
    Exit(False);
  { From the footer's rule, after the table. }
  Floor := Seconds;
  if FHasRawTransitions and (FLastRawTransition - 1 > Floor) then
    Floor := FLastRawTransition - 1;
  Year := EpochDaysToISODate(FloorDivide(Floor, 86400)).Year - 1;
  for YearIndex := 0 to 3 do
  begin
    RuleTransitionsOfYear(Year + YearIndex, Pair[0], Pair[1]);
    if Pair[1] < Pair[0] then
    begin
      Candidate := Pair[0];
      Pair[0] := Pair[1];
      Pair[1] := Candidate;
    end;
    Best := High(Int64);
    for Index := 0 to 1 do
    begin
      Candidate := Pair[Index];
      if (Candidate > Floor) and (Candidate < Best) and (OffsetAt(Candidate - 1) <> OffsetAt(Candidate)) then
        Best := Candidate;
    end;
    if Best <> High(Int64) then
    begin
      At := Best;
      Exit(True);
    end;
  end;
  Result := False;
end;

function TZoneInfo.PreviousTransition(Seconds: Int64; out At: Int64): Boolean;
var
  LowIndex, HighIndex, Middle: Integer;
  Year, Candidate, Best: Int64;
  Pair: array[0..1] of Int64;
  YearIndex, Index: Integer;
begin
  At := 0;
  if FSystemZone <> nil then
    Exit(JsZoneOffsetChange(FSystemZone, Seconds, False, At));
  if FRule.Valid and FRule.HasDaylight and ((not FHasRawTransitions) or (Seconds > FLastRawTransition)) then
  begin
    Year := EpochDaysToISODate(FloorDivide(Seconds, 86400)).Year + 1;
    for YearIndex := 0 to 3 do
    begin
      RuleTransitionsOfYear(Year - YearIndex, Pair[0], Pair[1]);
      Best := Low(Int64);
      for Index := 0 to 1 do
      begin
        Candidate := Pair[Index];
        if (Candidate < Seconds) and (Candidate > Best) and
          ((not FHasRawTransitions) or (Candidate >= FLastRawTransition)) and
          (OffsetAt(Candidate - 1) <> OffsetAt(Candidate)) then
          Best := Candidate;
      end;
      if Best <> Low(Int64) then
      begin
        At := Best;
        Exit(True);
      end;
      if FHasRawTransitions and (Year - YearIndex < EpochDaysToISODate(FloorDivide(FLastRawTransition, 86400)).Year) then
        Break;
    end;
  end;
  if (Length(FTransitions) = 0) or (FTransitions[0] >= Seconds) then
    Exit(False);
  { The last table transition before Seconds. }
  LowIndex := 0;
  HighIndex := Length(FTransitions) - 1;
  while LowIndex < HighIndex do
  begin
    Middle := (LowIndex + HighIndex + 1) div 2;
    if FTransitions[Middle] < Seconds then
      LowIndex := Middle
    else
      HighIndex := Middle - 1;
  end;
  At := FTransitions[LowIndex];
  Result := True;
end;

{ TZif files }

function ReadBigEndian32(const Data: RawByteString; Position: Integer): LongInt;
begin
  Result := LongInt((LongWord(Ord(Data[Position])) shl 24) or (LongWord(Ord(Data[Position + 1])) shl 16) or
    (LongWord(Ord(Data[Position + 2])) shl 8) or LongWord(Ord(Data[Position + 3])));
end;

function ReadBigEndian64(const Data: RawByteString; Position: Integer): Int64;
begin
  Result := Int64((QWord(LongWord(ReadBigEndian32(Data, Position))) shl 32) or
    QWord(LongWord(ReadBigEndian32(Data, Position + 4))));
end;

function ParseZoneFile(const Data: RawByteString): TZoneInfo;
var
  Position, Version, TimeSize: Integer;
  UtCount, StandardCount, LeapCount, TimeCount, TypeCount, CharCount: Integer;
  RawTimes: array of Int64;
  RawTypes: array of Byte;
  TypeOffsets: array of Integer;
  Index, Count: Integer;
  Offset, Previous: Integer;
  FooterEnd: Integer;
  Footer: string;

  function ReadHeader: Boolean;
  begin
    Result := (Position + 43 <= Length(Data)) and (Copy(Data, Position, 4) = 'TZif');
    if not Result then
      Exit;
    if Data[Position + 4] = #0 then
      Version := 1
    else
      Version := Ord(Data[Position + 4]) - Ord('0');
    UtCount := ReadBigEndian32(Data, Position + 20);
    StandardCount := ReadBigEndian32(Data, Position + 24);
    LeapCount := ReadBigEndian32(Data, Position + 28);
    TimeCount := ReadBigEndian32(Data, Position + 32);
    TypeCount := ReadBigEndian32(Data, Position + 36);
    CharCount := ReadBigEndian32(Data, Position + 40);
    Inc(Position, 44);
  end;

  function BlockSize(Size: Integer): Integer;
  begin
    Result := TimeCount * Size + TimeCount + TypeCount * 6 + CharCount + LeapCount * (Size + 4) +
      StandardCount + UtCount;
  end;

begin
  Result := nil;
  Position := 1;
  if not ReadHeader then
    Exit;
  TimeSize := 4;
  if Version >= 2 then
  begin
    Inc(Position, BlockSize(4));
    if not ReadHeader then
      Exit;
    TimeSize := 8;
  end;
  if (TypeCount <= 0) or (Position + BlockSize(TimeSize) - 1 > Length(Data)) then
    Exit;
  SetLength(RawTimes, TimeCount);
  for Index := 0 to TimeCount - 1 do
    if TimeSize = 8 then
      RawTimes[Index] := ReadBigEndian64(Data, Position + Index * 8)
    else
      RawTimes[Index] := ReadBigEndian32(Data, Position + Index * 4);
  Inc(Position, TimeCount * TimeSize);
  SetLength(RawTypes, TimeCount);
  for Index := 0 to TimeCount - 1 do
    RawTypes[Index] := Ord(Data[Position + Index]);
  Inc(Position, TimeCount);
  SetLength(TypeOffsets, TypeCount);
  for Index := 0 to TypeCount - 1 do
    TypeOffsets[Index] := ReadBigEndian32(Data, Position + Index * 6);
  Inc(Position, TypeCount * 6 + CharCount + LeapCount * (TimeSize + 4) + StandardCount + UtCount);

  Result := TZoneInfo.Create;
  Result.FInitialOffset := TypeOffsets[0];
  Result.FHasRawTransitions := TimeCount > 0;
  if TimeCount > 0 then
    Result.FLastRawTransition := RawTimes[TimeCount - 1];
  SetLength(Result.FTransitions, TimeCount);
  SetLength(Result.FOffsets, TimeCount);
  Count := 0;
  Previous := Result.FInitialOffset;
  for Index := 0 to TimeCount - 1 do
  begin
    if RawTypes[Index] >= TypeCount then
      Continue;
    Offset := TypeOffsets[RawTypes[Index]];
    if Offset = Previous then
      Continue;
    Result.FTransitions[Count] := RawTimes[Index];
    Result.FOffsets[Count] := Offset;
    Inc(Count);
    Previous := Offset;
  end;
  SetLength(Result.FTransitions, Count);
  SetLength(Result.FOffsets, Count);

  if (Version >= 2) and (Position <= Length(Data)) and (Data[Position] = #10) then
  begin
    FooterEnd := Position + 1;
    while (FooterEnd <= Length(Data)) and (Data[FooterEnd] <> #10) do
      Inc(FooterEnd);
    Footer := Copy(Data, Position + 1, FooterEnd - Position - 1);
    if Footer <> '' then
      ParsePosixZoneRule(Footer, Result.FRule);
  end;
end;

{ The name database }

function IsUtcAlias(const Name: string): Boolean;
begin
  Result := (Name = 'UTC') or (Name = 'Etc/UTC') or (Name = 'Etc/GMT') or (Name = 'GMT');
end;

procedure AddName(var Count: Integer; const Name, Target: string);
begin
  if Count = Length(Names) then
    SetLength(Names, Count * 2 + 64);
  Names[Count].Name := Name;
  Names[Count].LowerName := LowerCase(Name);
  Names[Count].Target := Target;
  Names[Count].InZoneTable := False;
  Names[Count].Zone := nil;
  Names[Count].Loaded := False;
  Inc(Count);
end;

procedure SortNames(Count: Integer);
var
  Index, Inner: Integer;
  Item: TZoneName;
  Gap: Integer;
begin
  { Shell sort by the lowercase name. }
  Gap := Count div 2;
  while Gap > 0 do
  begin
    for Index := Gap to Count - 1 do
    begin
      Item := Names[Index];
      Inner := Index;
      while (Inner >= Gap) and (CompareStr(Names[Inner - Gap].LowerName, Item.LowerName) > 0) do
      begin
        Names[Inner] := Names[Inner - Gap];
        Dec(Inner, Gap);
      end;
      Names[Inner] := Item;
    end;
    Gap := Gap div 2;
  end;
end;

function FindIndex(const LowerName: string): Integer;
var
  LowIndex, HighIndex, Middle, Comparison: Integer;
begin
  LowIndex := 0;
  HighIndex := Length(Names) - 1;
  while LowIndex <= HighIndex do
  begin
    Middle := (LowIndex + HighIndex) div 2;
    Comparison := CompareStr(Names[Middle].LowerName, LowerName);
    if Comparison = 0 then
      Exit(Middle);
    if Comparison < 0 then
      LowIndex := Middle + 1
    else
      HighIndex := Middle - 1;
  end;
  Result := -1;
end;

procedure SplitWords(const Line: string; out Words: TStringArray);
var
  Index, Start: Integer;
begin
  SetLength(Words, 0);
  Index := 1;
  while Index <= Length(Line) do
  begin
    while (Index <= Length(Line)) and (Line[Index] in [' ', #9]) do
      Inc(Index);
    if Index > Length(Line) then
      Break;
    Start := Index;
    while (Index <= Length(Line)) and not (Line[Index] in [' ', #9]) do
      Inc(Index);
    SetLength(Words, Length(Words) + 1);
    Words[High(Words)] := Copy(Line, Start, Index - Start);
  end;
end;

procedure ForEachLine(const Text: RawByteString; var Lines: TStringArray);
var
  Start, Index, Count: Integer;
begin
  Count := 0;
  Start := 1;
  SetLength(Lines, 0);
  for Index := 1 to Length(Text) + 1 do
    if (Index > Length(Text)) or (Text[Index] = #10) then
    begin
      if Count = Length(Lines) then
        SetLength(Lines, Count * 2 + 256);
      Lines[Count] := Copy(Text, Start, Index - Start);
      Inc(Count);
      Start := Index + 1;
    end;
  SetLength(Lines, Count);
end;

{ The names from the system's database; False when it has none. }
function LoadSystemNames: Boolean;
var
  List: TJsTimeZoneNames;
  Count, Index, Found: Integer;
begin
  Result := Assigned(JsTimeZoneNames) and Assigned(JsFindZone) and JsTimeZoneNames(List) and (Length(List) > 0);
  if not Result then
    Exit;
  Count := 0;
  SetLength(Names, 0);
  for Index := 0 to High(List) do
    if List[Index].Name <> 'Factory' then
      AddName(Count, List[Index].Name, List[Index].Target);
  SetLength(Names, Count);
  SortNames(Count);
  for Index := 0 to High(List) do
    if List[Index].Primary then
    begin
      Found := FindIndex(LowerCase(List[Index].Name));
      if Found >= 0 then
        Names[Found].InZoneTable := True;
    end;
end;

procedure LoadDatabase;
var
  Contents: RawByteString;
  Lines, Words: TStringArray;
  Count, Index, Found: Integer;
begin
  if LoadSystemNames then
  begin
    DatabaseLoaded := True;
    Exit;
  end;
  Count := 0;
  SetLength(Names, 0);
  if Assigned(JsReadTimeZoneFile) and JsReadTimeZoneFile('tzdata.zi', Contents) then
  begin
    ForEachLine(Contents, Lines);
    for Index := 0 to High(Lines) do
    begin
      if (Length(Lines[Index]) < 3) or (Lines[Index][2] <> ' ') then
        Continue;
      if Lines[Index][1] = 'Z' then
      begin
        SplitWords(Lines[Index], Words);
        if (Length(Words) >= 2) and (Words[1] <> 'Factory') then
          AddName(Count, Words[1], '');
      end
      else if Lines[Index][1] = 'L' then
      begin
        SplitWords(Lines[Index], Words);
        if Length(Words) >= 3 then
          AddName(Count, Words[2], Words[1]);
      end;
    end;
  end;
  if Count = 0 then
  begin
    AddName(Count, 'Etc/UTC', '');
    AddName(Count, 'Etc/GMT', '');
    AddName(Count, 'UTC', 'Etc/UTC');
    AddName(Count, 'GMT', 'Etc/GMT');
  end;
  SetLength(Names, Count);
  SortNames(Count);
  if Assigned(JsReadTimeZoneFile) and JsReadTimeZoneFile('zone.tab', Contents) then
  begin
    ForEachLine(Contents, Lines);
    for Index := 0 to High(Lines) do
    begin
      if (Lines[Index] = '') or (Lines[Index][1] = '#') then
        Continue;
      SplitWords(Lines[Index], Words);
      if Length(Words) < 3 then
        Continue;
      Found := FindIndex(LowerCase(Words[2]));
      if Found >= 0 then
        Names[Found].InZoneTable := True;
    end;
  end;
  DatabaseLoaded := True;
end;

procedure EnsureDatabase;
begin
  if DatabaseLoaded then
    Exit;
  EnterCriticalSection(DatabaseLock);
  try
    if not DatabaseLoaded then
      LoadDatabase;
  finally
    LeaveCriticalSection(DatabaseLock);
  end;
end;

function FindTimeZoneName(const Name: string; out CaseNormalized: string): Boolean;
var
  Index: Integer;
begin
  EnsureDatabase;
  CaseNormalized := '';
  Index := FindIndex(LowerCase(Name));
  Result := Index >= 0;
  if Result then
    CaseNormalized := Names[Index].Name;
end;

function ResolveLink(Index: Integer): Integer;
var
  Hops: Integer;
begin
  Result := Index;
  Hops := 0;
  while (Result >= 0) and (Names[Result].Target <> '') and (Hops < 8) do
  begin
    Result := FindIndex(LowerCase(Names[Result].Target));
    Inc(Hops);
  end;
  if Result < 0 then
    Result := Index;
end;

function PrimaryTimeZoneName(const CaseNormalized: string): string;
var
  Index: Integer;
begin
  EnsureDatabase;
  Index := FindIndex(LowerCase(CaseNormalized));
  if Index < 0 then
    Exit(CaseNormalized);
  if (Names[Index].Target <> '') and not Names[Index].InZoneTable then
    Index := ResolveLink(Index);
  Result := Names[Index].Name;
  if IsUtcAlias(Result) then
    Result := 'UTC';
end;

function GetZoneInfo(const CaseNormalized: string): TZoneInfo;
var
  Index: Integer;
  Contents: RawByteString;
  SystemZone: Pointer;
begin
  EnsureDatabase;
  Index := FindIndex(LowerCase(CaseNormalized));
  if Index < 0 then
    Exit(nil);
  Index := ResolveLink(Index);
  EnterCriticalSection(DatabaseLock);
  try
    if not Names[Index].Loaded then
    begin
      Names[Index].Loaded := True;
      SystemZone := nil;
      if Assigned(JsFindZone) and Assigned(JsZoneOffsetSeconds) and Assigned(JsZoneOffsetChange) then
        SystemZone := JsFindZone(Names[Index].Name);
      if SystemZone <> nil then
        Names[Index].Zone := TZoneInfo.CreateForSystemZone(SystemZone)
      else if Assigned(JsReadTimeZoneFile) and JsReadTimeZoneFile(Names[Index].Name, Contents) then
        Names[Index].Zone := ParseZoneFile(Contents);
    end;
    Result := Names[Index].Zone;
  finally
    LeaveCriticalSection(DatabaseLock);
  end;
end;

function AvailablePrimaryTimeZones: TStringArray;
var
  Index, Count, Slot: Integer;
  Name: string;
begin
  EnsureDatabase;
  Result := nil;
  SetLength(Result, Length(Names));
  Count := 0;
  for Index := 0 to High(Names) do
  begin
    if (Names[Index].Target <> '') and not Names[Index].InZoneTable then
      Continue;
    Name := Names[Index].Name;
    if IsUtcAlias(Name) then
      Continue;
    Result[Count] := Name;
    Inc(Count);
  end;
  SetLength(Result, Count + 1);
  Result[Count] := 'UTC';
  { Sorted by code unit order. }
  for Index := 1 to High(Result) do
  begin
    Name := Result[Index];
    Slot := Index;
    while (Slot > 0) and (CompareStr(Result[Slot - 1], Name) > 0) do
    begin
      Result[Slot] := Result[Slot - 1];
      Dec(Slot);
    end;
    Result[Slot] := Name;
  end;
end;

function SystemTimeZoneName: string;
var
  Name, Normalized: string;
begin
  Name := '';
  if Assigned(JsZoneIdentifier) then
    Name := JsZoneIdentifier();
  if (Name <> '') and FindTimeZoneName(Name, Normalized) then
    Result := PrimaryTimeZoneName(Normalized)
  else
    Result := 'UTC';
end;

procedure FreeZones;
var
  Index: Integer;
begin
  for Index := 0 to High(Names) do
    FreeAndNil(Names[Index].Zone);
  SetLength(Names, 0);
end;

initialization
  InitCriticalSection(DatabaseLock);

finalization
  FreeZones;
  DoneCriticalSection(DatabaseLock);
end.
