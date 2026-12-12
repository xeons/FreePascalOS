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
  The date-time pattern for DateTimeFormat's options, from the locale's
  CLDR patterns: dateStyle and timeStyle take the standard date and time
  formats (joined by the date-time format), the component options the
  available format whose skeleton has the same fields and the nearest
  widths (UTS #35 4.8 "Matching Skeletons", simplified), with the widths
  then made the asked-for ones, fields CLDR has no pattern for appended,
  date and time parts joined, the hour letter of the hour cycle and the
  fractional seconds after the seconds.

  Patterns are CLDR's (UTS #35 "Date Format Patterns"): letters are
  fields, text in quotes literal.
}
unit Js.Intl.DatePatterns;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

type
  { The component options of DateTimeFormat ('' when not asked for). }
  TDateComponents = record
    Weekday, Era, Year, Month, Day, DayPeriod, Hour, Minute, Second, TimeZoneName: string;
    FractionalSecondDigits: Integer;
  end;

  { A field of a pattern or skeleton: its kind (G y M E d B a h H m s S
    z, h and H standing for the 12 and 24 hour letters), letter and
    count; or literal text (Kind #0). }
  TPatternItem = record
    Kind: Char;
    Letter: Char;
    Count: Integer;
    Text: string;
  end;
  TPatternItems = array of TPatternItem;

{ The pattern of the component options; Skeleton is the skeleton of the
  available format used (for interval formats). Prefix is the calendar
  data (g or x), HourCycle h11, h12, h23 or h24. }
function ComponentsPattern(const DataLocale, Prefix: string; const Components: TDateComponents;
  const HourCycle, DecimalSeparator: string; out Skeleton: string): string;
{ The pattern of dateStyle and timeStyle ('' for none). }
function StylesPattern(const DataLocale, Prefix, DateStyle, TimeStyle, HourCycle: string; out Skeleton: string): string;
{ The interval pattern for a skeleton and the greatest field that differs
  (G y M d a h H m). }
function FindIntervalPattern(const DataLocale, Prefix, Skeleton: string; Field: Char; out Pattern: string): Boolean;
{ An interval pattern with the fields of the pattern it is for (their
  widths, the hour letter). }
function AdjustIntervalPattern(const Interval, Pattern, HourCycle: string): string;
function ParsePattern(const Pattern: string): TPatternItems;
{ The kind of a pattern letter (#0 for letters DateTimeFormat does not
  show). }
function KindOfLetter(Letter: Char): Char;
{ The hour letter of an hour cycle. }
function HourCycleLetter(const HourCycle: string): Char;

implementation

uses
  Js.Intl.LocaleData;

function KindOfLetter(Letter: Char): Char;
begin
  case Letter of
    'G': Result := 'G';
    'y', 'Y', 'u', 'r', 'U': Result := 'y';
    'M', 'L': Result := 'M';
    'E', 'c', 'e': Result := 'E';
    'd': Result := 'd';
    'B', 'b': Result := 'B';
    'a': Result := 'a';
    'h', 'K': Result := 'h';
    'H', 'k': Result := 'H';
    'm': Result := 'm';
    's': Result := 's';
    'S': Result := 'S';
    'z', 'v', 'O', 'V', 'Z', 'X', 'x': Result := 'z';
  else
    Result := #0;
  end;
end;

function HourCycleLetter(const HourCycle: string): Char;
begin
  case HourCycle of
    'h11': Result := 'K';
    'h23': Result := 'H';
    'h24': Result := 'k';
  else
    Result := 'h';
  end;
end;

function ParsePattern(const Pattern: string): TPatternItems;
var
  Index, Count: Integer;
  Letter: Char;
  Literal: string;

  procedure FlushLiteral;
  begin
    if Literal = '' then
      Exit;
    SetLength(Result, Length(Result) + 1);
    Result[High(Result)].Kind := #0;
    Result[High(Result)].Letter := #0;
    Result[High(Result)].Count := 0;
    Result[High(Result)].Text := Literal;
    Literal := '';
  end;

begin
  Result := nil;
  Literal := '';
  Index := 1;
  while Index <= Length(Pattern) do
  begin
    Letter := Pattern[Index];
    if Letter = '''' then
    begin
      Inc(Index);
      if (Index <= Length(Pattern)) and (Pattern[Index] = '''') then
      begin
        Literal := Literal + '''';
        Inc(Index);
        Continue;
      end;
      while Index <= Length(Pattern) do
      begin
        if Pattern[Index] = '''' then
        begin
          if (Index < Length(Pattern)) and (Pattern[Index + 1] = '''') then
          begin
            Literal := Literal + '''';
            Inc(Index, 2);
            Continue;
          end;
          Break;
        end;
        Literal := Literal + Pattern[Index];
        Inc(Index);
      end;
      Inc(Index);
      Continue;
    end;
    if Letter in ['a'..'z', 'A'..'Z'] then
    begin
      FlushLiteral;
      Count := 1;
      while (Index + Count <= Length(Pattern)) and (Pattern[Index + Count] = Letter) do
        Inc(Count);
      SetLength(Result, Length(Result) + 1);
      Result[High(Result)].Kind := KindOfLetter(Letter);
      Result[High(Result)].Letter := Letter;
      Result[High(Result)].Count := Count;
      Result[High(Result)].Text := '';
      Inc(Index, Count);
      Continue;
    end;
    Literal := Literal + Letter;
    Inc(Index);
  end;
  FlushLiteral;
end;

function QuoteLiteral(const Text: string): string;
var
  Index: Integer;
  NeedsQuotes: Boolean;
begin
  NeedsQuotes := False;
  for Index := 1 to Length(Text) do
    if Text[Index] in ['a'..'z', 'A'..'Z', ''''] then
      NeedsQuotes := True;
  if not NeedsQuotes then
    Exit(Text);
  Result := '''' + StringReplace(Text, '''', '''''', [rfReplaceAll]) + '''';
end;

function PatternText(const Items: TPatternItems): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Items) do
    if Items[Index].Kind = #0 then
    begin
      if Items[Index].Letter = #0 then
        Result := Result + QuoteLiteral(Items[Index].Text)
      else
        Result := Result + StringOfChar(Items[Index].Letter, Items[Index].Count);
    end
    else
      Result := Result + StringOfChar(Items[Index].Letter, Items[Index].Count);
end;

{ Requests }

type
  TRequestField = record
    Kind: Char;
    Letter: Char;
    Count: Integer;
  end;
  TRequest = array of TRequestField;

procedure AddRequest(var Request: TRequest; Kind, Letter: Char; Count: Integer);
begin
  SetLength(Request, Length(Request) + 1);
  Request[High(Request)].Kind := Kind;
  Request[High(Request)].Letter := Letter;
  Request[High(Request)].Count := Count;
end;

function WidthCount(const Width: string): Integer;
begin
  case Width of
    'numeric': Result := 1;
    '2-digit': Result := 2;
    'short': Result := 3;
    'long': Result := 4;
    'narrow': Result := 5;
  else
    Result := 1;
  end;
end;

function BuildRequest(const Components: TDateComponents; const HourCycle: string): TRequest;
var
  Count: Integer;
begin
  Result := nil;
  if Components.Era <> '' then
  begin
    Count := WidthCount(Components.Era);
    if Count = 3 then
      Count := 1;
    AddRequest(Result, 'G', 'G', Count);
  end;
  if Components.Year <> '' then
    AddRequest(Result, 'y', 'y', WidthCount(Components.Year));
  if Components.Month <> '' then
    AddRequest(Result, 'M', 'M', WidthCount(Components.Month));
  if Components.Weekday <> '' then
    AddRequest(Result, 'E', 'E', WidthCount(Components.Weekday));
  if Components.Day <> '' then
    AddRequest(Result, 'd', 'd', WidthCount(Components.Day));
  if (Components.DayPeriod <> '') and ((Components.Hour = '') or (HourCycleLetter(HourCycle) in ['h', 'K'])) then
  begin
    Count := WidthCount(Components.DayPeriod);
    if Count = 3 then
      Count := 1;
    AddRequest(Result, 'B', 'B', Count);
  end;
  if Components.Hour <> '' then
    AddRequest(Result, KindOfLetter(HourCycleLetter(HourCycle)), HourCycleLetter(HourCycle),
      WidthCount(Components.Hour));
  if Components.Minute <> '' then
    AddRequest(Result, 'm', 'm', WidthCount(Components.Minute));
  if Components.Second <> '' then
    AddRequest(Result, 's', 's', WidthCount(Components.Second));
  case Components.TimeZoneName of
    'short': AddRequest(Result, 'z', 'z', 1);
    'long': AddRequest(Result, 'z', 'z', 4);
    'shortOffset': AddRequest(Result, 'z', 'O', 1);
    'longOffset': AddRequest(Result, 'z', 'O', 4);
    'shortGeneric': AddRequest(Result, 'z', 'v', 1);
    'longGeneric': AddRequest(Result, 'z', 'v', 4);
  end;
end;

function RequestHas(const Request: TRequest; Kind: Char): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Request) do
    if Request[Index].Kind = Kind then
      Exit(True);
  Result := False;
end;

function RequestField(const Request: TRequest; Kind: Char; out Field: TRequestField): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Request) do
    if Request[Index].Kind = Kind then
    begin
      Field := Request[Index];
      Exit(True);
    end;
  Field := Default(TRequestField);
  Result := False;
end;

function RequestWithout(const Request: TRequest; Kind: Char): TRequest;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to High(Request) do
    if Request[Index].Kind <> Kind then
      AddRequest(Result, Request[Index].Kind, Request[Index].Letter, Request[Index].Count);
end;

function RequestOf(const Request: TRequest; const Kinds: string): TRequest;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to High(Request) do
    if Pos(Request[Index].Kind, Kinds) > 0 then
      AddRequest(Result, Request[Index].Kind, Request[Index].Letter, Request[Index].Count);
end;

{ The skeleton of a request in CLDR's order and letters (yMMMd, hmv). }
function RequestSkeleton(const Request: TRequest): string;
const
  Order = 'GyMEdBhHmsz';
var
  Position: Integer;
  Field: TRequestField;
begin
  Result := '';
  for Position := 1 to Length(Order) do
  begin
    if not RequestField(Request, Order[Position], Field) then
      Continue;
    case Field.Kind of
      'M':
        if Field.Count <= 2 then
          Result := Result + 'M'
        else
          Result := Result + StringOfChar('M', Field.Count);
      'E':
        if Field.Count >= 4 then
          Result := Result + 'EEEE'
        else
          Result := Result + 'E';
      'z': Result := Result + 'v';
    else
      Result := Result + Field.Kind;
    end;
  end;
end;

{ Skeleton matching }

{ The distance from a request to an available skeleton (-1: other
  fields). }
function SkeletonDistance(const Request: TRequest; const Skeleton: string): Integer;
var
  Items: TPatternItems;
  Index: Integer;
  Field: TRequestField;
  Kinds: string;
  Count, Wanted: Integer;
begin
  Items := ParsePattern(Skeleton);
  Result := 0;
  Kinds := '';
  for Index := 0 to High(Items) do
  begin
    if Items[Index].Kind = #0 then
      Exit(-1);
    if (Items[Index].Kind = 'd') and (Items[Index].Count > 2) then
      Exit(-1);
    if not RequestField(Request, Items[Index].Kind, Field) then
      Exit(-1);
    if Pos(Items[Index].Kind, Kinds) > 0 then
      Exit(-1);
    Kinds := Kinds + Items[Index].Kind;
    Count := Items[Index].Count;
    Wanted := Field.Count;
    if Items[Index].Kind = 'M' then
    begin
      if (Count <= 2) <> (Wanted <= 2) then
        Inc(Result, 100)
      else
        Inc(Result, Abs(Count - Wanted));
    end
    else if Items[Index].Kind = 'E' then
    begin
      if Count < 3 then
        Count := 3;
      Inc(Result, Abs(Count - Wanted));
    end
    else if Items[Index].Kind = 'z' then
    begin
      if Items[Index].Letter <> Field.Letter then
        Inc(Result, 10);
    end
    else
      Inc(Result, Abs(Count - Wanted));
  end;
  if Length(Kinds) <> Length(Request) then
    Result := -1;
end;

{ The available format for exactly the fields of the request ('' when
  none). }
function MatchAvailable(const DataLocale, Prefix: string; const Request: TRequest; out Skeleton: string): string;
var
  Keys: TStringArray;
  Index, Distance, Best: Integer;
begin
  Result := '';
  Skeleton := '';
  Best := MaxInt;
  Keys := LocaleKeys(DataLocale, Prefix + '.af.');
  for Index := 0 to High(Keys) do
  begin
    Distance := SkeletonDistance(Request, Keys[Index]);
    if (Distance >= 0) and (Distance < Best) then
    begin
      Best := Distance;
      Skeleton := Keys[Index];
    end;
  end;
  if Skeleton <> '' then
    Result := LocaleText(DataLocale, Prefix + '.af.' + Skeleton)
  else if (Prefix <> 'g') and (Prefix <> 'x') then
    { A calendar's own formats without the fields: the Gregorian ones. }
    Result := MatchAvailable(DataLocale, 'g', Request, Skeleton);
end;

{ A field shown alone. }
function SingleFieldPattern(const Field: TRequestField): string;
begin
  case Field.Kind of
    'E': Result := StringOfChar('E', Field.Count);
  else
    Result := StringOfChar(Field.Letter, Field.Count);
  end;
  if Field.Kind = 'h' then
    Result := Result + ' a';
end;

function MatchPart(const DataLocale, Prefix: string; const Request: TRequest; out Skeleton: string): string;
var
  Field: TRequestField;
  Rest: TRequest;
  RestSkeleton: string;
begin
  Skeleton := '';
  if Length(Request) = 0 then
    Exit('');
  Result := MatchAvailable(DataLocale, Prefix, Request, Skeleton);
  if Result <> '' then
    Exit;
  { The time zone, era and weekday appended (CLDR's appendItems). }
  if RequestField(Request, 'z', Field) and (Length(Request) > 1) then
  begin
    Result := MatchPart(DataLocale, Prefix, RequestWithout(Request, 'z'), Skeleton);
    Exit(Result + ' ' + StringOfChar(Field.Letter, Field.Count));
  end;
  if RequestField(Request, 'G', Field) and (Length(Request) > 1) then
  begin
    Result := MatchPart(DataLocale, Prefix, RequestWithout(Request, 'G'), Skeleton);
    Exit(Result + ' ' + StringOfChar('G', Field.Count));
  end;
  { A day period with the hour: the pattern with a, B in its place. }
  if RequestField(Request, 'B', Field) and RequestHas(Request, 'h') then
  begin
    Result := MatchPart(DataLocale, Prefix, RequestWithout(Request, 'B'), Skeleton);
    Result := StringReplace(Result, 'a', StringOfChar('B', Field.Count), []);
    Exit;
  end;
  if RequestField(Request, 'E', Field) and (Length(Request) > 1) then
  begin
    Result := MatchPart(DataLocale, Prefix, RequestWithout(Request, 'E'), Skeleton);
    Exit(StringOfChar('E', Field.Count) + ', ' + Result);
  end;
  if Length(Request) = 1 then
    Exit(SingleFieldPattern(Request[0]));
  { The first field, and the others after it. }
  Rest := Copy(Request, 1, MaxInt);
  Result := MatchPart(DataLocale, Prefix, Copy(Request, 0, 1), Skeleton);
  Result := Result + ' ' + MatchPart(DataLocale, Prefix, Rest, RestSkeleton);
end;

{ Widths }

{ The pattern with the request's widths and hour letter. }
function AdjustPattern(const Pattern: string; const Request: TRequest; const HourCycle: string): string;
var
  Items: TPatternItems;
  Index: Integer;
  Field: TRequestField;
  Hour: Char;
begin
  Items := ParsePattern(Pattern);
  Hour := HourCycleLetter(HourCycle);
  for Index := 0 to High(Items) do
  begin
    case Items[Index].Kind of
      'h', 'H':
        begin
          Items[Index].Letter := Hour;
          Items[Index].Kind := KindOfLetter(Hour);
          if RequestField(Request, 'h', Field) or RequestField(Request, 'H', Field) then
            if Field.Count = 2 then
              Items[Index].Count := 2;
          Continue;
        end;
    end;
    if (Items[Index].Kind = #0) or not RequestField(Request, Items[Index].Kind, Field) then
      Continue;
    case Items[Index].Kind of
      'M':
        if (Items[Index].Count <= 2) = (Field.Count <= 2) then
          Items[Index].Count := Field.Count;
      'E':
        if Field.Count >= 4 then
          Items[Index].Count := Field.Count
        else if Items[Index].Count >= 4 then
          Items[Index].Count := 3;
      'y', 'd', 'G', 'B':
        Items[Index].Count := Field.Count;
      'm', 's':
        if Field.Count = 2 then
          Items[Index].Count := 2;
      'z':
        begin
          Items[Index].Letter := Field.Letter;
          Items[Index].Count := Field.Count;
        end;
    end;
  end;
  Result := PatternText(Items);
end;

{ The pattern without its day period (a 24-hour pattern made from a
  12-hour one). }
function WithoutDayPeriod(const Pattern: string): string;
var
  Items, Kept: TPatternItems;
  Index: Integer;
begin
  Items := ParsePattern(Pattern);
  Kept := nil;
  for Index := 0 to High(Items) do
  begin
    if Items[Index].Kind in ['a', 'B'] then
    begin
      { The space before (or after) it goes too. }
      if (Length(Kept) > 0) and (Kept[High(Kept)].Kind = #0) and (Trim(Kept[High(Kept)].Text) = '') then
        SetLength(Kept, Length(Kept) - 1);
      Continue;
    end;
    SetLength(Kept, Length(Kept) + 1);
    Kept[High(Kept)] := Items[Index];
  end;
  Result := PatternText(Kept);
end;

function AddFractionalSeconds(const Pattern: string; Digits: Integer; const DecimalSeparator: string): string;
var
  Items, Made: TPatternItems;
  Index: Integer;
  Added: Boolean;
begin
  Items := ParsePattern(Pattern);
  Made := nil;
  Added := False;
  for Index := 0 to High(Items) do
  begin
    SetLength(Made, Length(Made) + 1);
    Made[High(Made)] := Items[Index];
    if (Items[Index].Kind = 's') and not Added then
    begin
      SetLength(Made, Length(Made) + 2);
      Made[High(Made) - 1].Kind := #0;
      Made[High(Made) - 1].Letter := #0;
      Made[High(Made) - 1].Text := DecimalSeparator;
      Made[High(Made)].Kind := 'S';
      Made[High(Made)].Letter := 'S';
      Made[High(Made)].Count := Digits;
      Made[High(Made)].Text := '';
      Added := True;
    end;
  end;
  Result := PatternText(Made);
  if not Added then
  begin
    if Result <> '' then
      Result := Result + ' ';
    Result := Result + StringOfChar('S', Digits);
  end;
end;

{ The date-time format joining a date and a time pattern: for the styles
  the "at time" one ("date 'at' time"), as the browsers write them. }
function JoinDateTime(const DataLocale, Prefix, Style, DatePattern, TimePattern: string; AtTime: Boolean): string;
var
  Glue: string;
begin
  if DatePattern = '' then
    Exit(TimePattern);
  if TimePattern = '' then
    Exit(DatePattern);
  Glue := '';
  if AtTime and not FindLocaleText(DataLocale, Prefix + '.dta.' + Style, Glue) then
    Glue := LocaleText(DataLocale, 'g.dta.' + Style);
  if (Glue = '') and not FindLocaleText(DataLocale, Prefix + '.dtf.' + Style, Glue) then
    Glue := LocaleText(DataLocale, 'g.dtf.' + Style);
  if Glue = '' then
    Glue := '{1} {0}';
  Result := StringReplace(StringReplace(Glue, '{1}', DatePattern, []), '{0}', TimePattern, []);
end;

function ComponentsPattern(const DataLocale, Prefix: string; const Components: TDateComponents;
  const HourCycle, DecimalSeparator: string; out Skeleton: string): string;
var
  Request, DateRequest, TimeRequest: TRequest;
  Field: TRequestField;
  DatePattern, TimePattern, DateSkeleton, TimeSkeleton, Style: string;
begin
  Request := BuildRequest(Components, HourCycle);
  Skeleton := '';
  Result := MatchAvailable(DataLocale, Prefix, Request, Skeleton);
  if Result = '' then
  begin
    DateRequest := RequestOf(Request, 'GyMEd');
    TimeRequest := RequestOf(Request, 'BhHmsz');
    DatePattern := MatchPart(DataLocale, Prefix, DateRequest, DateSkeleton);
    TimePattern := MatchPart(DataLocale, Prefix, TimeRequest, TimeSkeleton);
    Style := 'short';
    if RequestField(Request, 'M', Field) then
    begin
      if Field.Count = 4 then
      begin
        if RequestHas(Request, 'E') then
          Style := 'full'
        else
          Style := 'long';
      end
      else if Field.Count = 3 then
        Style := 'medium';
    end;
    Result := JoinDateTime(DataLocale, Prefix, Style, DatePattern, TimePattern, False);
  end;
  Skeleton := RequestSkeleton(Request);
  Result := AdjustPattern(Result, Request, HourCycle);
  if (HourCycleLetter(HourCycle) in ['H', 'k']) and (Components.Hour <> '') then
    Result := WithoutDayPeriod(Result);
  if Components.FractionalSecondDigits > 0 then
    Result := AddFractionalSeconds(Result, Components.FractionalSecondDigits, DecimalSeparator);
end;

{ The request a pattern answers (its fields and widths). }
function PatternRequest(const Pattern: string): TRequest;
var
  Items: TPatternItems;
  Index: Integer;
begin
  Result := nil;
  Items := ParsePattern(Pattern);
  for Index := 0 to High(Items) do
    if (Items[Index].Kind <> #0) and (Items[Index].Kind <> 'a') and not RequestHas(Result, Items[Index].Kind) then
      AddRequest(Result, Items[Index].Kind, Items[Index].Letter, Items[Index].Count);
end;

function StylesPattern(const DataLocale, Prefix, DateStyle, TimeStyle, HourCycle: string; out Skeleton: string): string;
var
  DatePattern, TimePattern, TimeSkeleton: string;
  Combined: TRequest;
  Request: TRequest;
  Index: Integer;
  Hour: Char;
begin
  Skeleton := '';
  DatePattern := '';
  TimePattern := '';
  if DateStyle <> '' then
  begin
    if not FindLocaleText(DataLocale, Prefix + '.df.' + DateStyle, DatePattern) then
      DatePattern := LocaleText(DataLocale, 'g.df.' + DateStyle);
  end;
  if TimeStyle <> '' then
  begin
    if not FindLocaleText(DataLocale, Prefix + '.tf.' + TimeStyle, TimePattern) then
      TimePattern := LocaleText(DataLocale, 'g.tf.' + TimeStyle);
    Hour := HourCycleLetter(HourCycle);
    Request := PatternRequest(TimePattern);
    { Another hour cycle class: the time pattern for the same fields with
      the other hour. }
    for Index := 0 to High(Request) do
      if (Request[Index].Kind in ['h', 'H']) and (Request[Index].Kind <> KindOfLetter(Hour)) then
      begin
        Request[Index].Kind := KindOfLetter(Hour);
        Request[Index].Letter := Hour;
        TimePattern := MatchPart(DataLocale, Prefix, Request, TimeSkeleton);
        TimePattern := AdjustPattern(TimePattern, Request, HourCycle);
        Break;
      end;
    TimePattern := AdjustPattern(TimePattern, nil, HourCycle);
    if Hour in ['H', 'k'] then
      TimePattern := WithoutDayPeriod(TimePattern);
  end;
  if DateStyle <> '' then
    Result := JoinDateTime(DataLocale, Prefix, DateStyle, DatePattern, TimePattern, True)
  else
    Result := TimePattern;
  Combined := PatternRequest(Result);
  Skeleton := RequestSkeleton(Combined);
end;

function FindIntervalPattern(const DataLocale, Prefix, Skeleton: string; Field: Char; out Pattern: string): Boolean;

  function Find(const Name: string): Boolean;
  begin
    Result := FindLocaleText(DataLocale, Prefix + '.if.' + Name + '.' + Field, Pattern) or
      ((Prefix <> 'g') and FindLocaleText(DataLocale, 'g.if.' + Name + '.' + Field, Pattern));
  end;

var
  Shorter: string;
begin
  Pattern := '';
  if Skeleton = '' then
    Exit(False);
  if Find(Skeleton) then
    Exit(True);
  { The nearest skeleton CLDR has: shorter month and weekday names (the
    widths are made the asked-for ones after). }
  Shorter := StringReplace(StringReplace(Skeleton, 'MMMMM', 'MMM', []), 'MMMM', 'MMM', []);
  Shorter := StringReplace(Shorter, 'EEEE', 'E', []);
  Result := (Shorter <> Skeleton) and Find(Shorter);
end;

function AdjustIntervalPattern(const Interval, Pattern, HourCycle: string): string;
begin
  Result := AdjustPattern(Interval, PatternRequest(Pattern), HourCycle);
  if HourCycleLetter(HourCycle) in ['H', 'k'] then
    Result := WithoutDayPeriod(Result);
end;

end.
