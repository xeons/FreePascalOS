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
  Temporal objects in Intl.DateTimeFormat (ECMA-402's HandleDateTimeValue
  and GetDateTimeFormat for the Temporal kinds) and their toLocaleString:
  the formatter's options narrowed to the fields the kind has (a plain
  date shows no hour, a plain time no year), the kind's own defaults when
  none is left, and the time zone it is read in (UTC for the wall-clock
  readings of plain dates and times, the object's own for a
  ZonedDateTime). Also lends Temporal's ISO 8601 duration parser to
  Intl.DurationFormat.
}
unit Js.Builtins.Temporal.LocaleFormat;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Values,
  Js.Objects,
  Js.Intl.DateFormatting,
  Js.Builtins.IntlDateTimeFormat,
  Js.Builtins.Temporal.Durations,
  Js.Builtins.Temporal.LocaleValues;

{ The settings and time value a Temporal object is formatted with by
  Format; False when it threw (a RangeError for another calendar, a
  TypeError when the options leave none of the kind's fields). }
function TemporalFormatSettings(R: TJsRealm; Format: TIntlDateTimeFormat; const Info: TTemporalLocaleValue;
  out Settings: TDateFormatSettings): Boolean;
{ The toLocaleString of the Temporal date and time objects. }
function TemporalToLocaleString(R: TJsRealm; Value: TJsValue; Locales, Options: TJsValue): TJsValue;
{ Temporal.Duration's toLocaleString, by Intl.DurationFormat. }
function DurationToLocaleString(R: TJsRealm; const Duration: TDurationFields; Locales, Options: TJsValue): TJsValue;

implementation

uses
  SysUtils,
  Js.Interpreter,
  Js.Intl.DatePatterns,
  Js.Intl.NumberFormatting,
  Js.Intl.TimeZones,
  Js.Intl.Objects,
  Js.Builtins.IntlDurationFormat,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Parser,
  Js.Builtins.Temporal.Conversions;

const
  DateKinds = [tvPlainDate, tvPlainYearMonth, tvPlainMonthDay];

function HasDateFields(const Components: TDateComponents): Boolean;
begin
  Result := (Components.Weekday <> '') or (Components.Year <> '') or (Components.Month <> '') or
    (Components.Day <> '');
end;

function HasTimeFields(const Components: TDateComponents): Boolean;
begin
  Result := (Components.DayPeriod <> '') or (Components.Hour <> '') or (Components.Minute <> '') or
    (Components.Second <> '') or (Components.FractionalSecondDigits > 0);
end;

{ The fields of the kind among the formatter's options. }
procedure KeepKindFields(Kind: TTemporalValueKind; var Components: TDateComponents);
begin
  if Kind in [tvPlainYearMonth, tvPlainMonthDay, tvPlainTime] then
    Components.Weekday := '';
  if Kind in [tvPlainMonthDay, tvPlainTime] then
  begin
    Components.Era := '';
    Components.Year := '';
  end;
  if Kind in [tvPlainYearMonth, tvPlainTime] then
    Components.Day := '';
  if Kind = tvPlainTime then
    Components.Month := '';
  if Kind in DateKinds then
  begin
    Components.DayPeriod := '';
    Components.Hour := '';
    Components.Minute := '';
    Components.Second := '';
    Components.FractionalSecondDigits := 0;
  end;
  if not (Kind in [tvInstant, tvZonedDateTime]) then
    Components.TimeZoneName := '';
end;

{ The fields a kind shows when the options name none of its own. }
procedure AddKindDefaults(Kind: TTemporalValueKind; var Components: TDateComponents);
begin
  if Kind in [tvPlainDate, tvPlainDateTime, tvInstant, tvZonedDateTime, tvPlainYearMonth] then
    Components.Year := 'numeric';
  if Kind <> tvPlainTime then
    Components.Month := 'numeric';
  if Kind in [tvPlainDate, tvPlainDateTime, tvInstant, tvZonedDateTime, tvPlainMonthDay] then
    Components.Day := 'numeric';
  if Kind in [tvPlainTime, tvPlainDateTime, tvInstant, tvZonedDateTime] then
  begin
    Components.Hour := 'numeric';
    Components.Minute := 'numeric';
    Components.Second := 'numeric';
  end;
  if (Kind = tvZonedDateTime) and (Components.TimeZoneName = '') then
    Components.TimeZoneName := 'short';
end;

{ The zone a ZonedDateTime's identifier names, as DateTimeFormat spells
  zones. }
function FormatZoneOf(const Identifier: string): string;
begin
  Result := OffsetTimeZoneText(Identifier);
  if (Result = '') and not ResolveTimeZoneName(Identifier, Result) then
    Result := Identifier;
end;

function PatternHasHour(const Pattern: string): Boolean;
var
  Items: TPatternItems;
  Index: Integer;
begin
  Items := ParsePattern(Pattern);
  for Index := 0 to High(Items) do
    if Items[Index].Kind in ['h', 'H'] then
      Exit(True);
  Result := False;
end;

function TemporalFormatSettings(R: TJsRealm; Format: TIntlDateTimeFormat; const Info: TTemporalLocaleValue;
  out Settings: TDateFormatSettings): Boolean;
var
  Components: TDateComponents;
  Pattern, Skeleton: string;
  AnyField, KindField: Boolean;
begin
  Result := False;
  Settings := Format.Settings;
  { A date in another calendar than the formatter's (an ISO date takes
    the formatter's). }
  if ((Info.Kind in [tvPlainDate, tvPlainDateTime, tvZonedDateTime]) and (Info.Calendar <> 'iso8601') and
    (Info.Calendar <> Settings.Calendar)) or ((Info.Kind in [tvPlainYearMonth, tvPlainMonthDay]) and
    (Info.Calendar <> Settings.Calendar)) then
  begin
    R.ThrowRangeError('The calendar ' + Info.Calendar + ' is not the formatter''s calendar (' +
      Settings.Calendar + ')');
    Exit;
  end;
  case Info.Kind of
    tvInstant: ;
    tvZonedDateTime: Settings.TimeZone := FormatZoneOf(Info.ZoneIdentifier);
  else
    Settings.TimeZone := 'UTC';
  end;
  if (Format.DateStyle <> '') or (Format.TimeStyle <> '') then
  begin
    if ((Info.Kind in DateKinds) and (Format.TimeStyle <> '')) or ((Info.Kind = tvPlainTime) and
      (Format.DateStyle <> '')) then
    begin
      R.ThrowTypeError('The dateStyle and timeStyle options do not fit a Temporal object of this kind');
      Exit;
    end;
    if Info.Kind in [tvPlainYearMonth, tvPlainMonthDay] then
    begin
      { The style's month width, without the field the kind lacks. }
      Components := Default(TDateComponents);
      if Info.Kind = tvPlainYearMonth then
        Components.Year := 'numeric'
      else
        Components.Day := 'numeric';
      if (Format.DateStyle = 'full') or (Format.DateStyle = 'long') then
        Components.Month := 'long'
      else if Format.DateStyle = 'medium' then
        Components.Month := 'short'
      else
        Components.Month := 'numeric';
      Pattern := ComponentsPattern(Settings.DataLocale, Settings.Prefix, Components, Format.RequestedHourCycle,
        NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'dec'), Skeleton);
    end
    else
      Pattern := StylesPattern(Settings.DataLocale, Settings.Prefix, Format.DateStyle, Format.TimeStyle,
        Format.RequestedHourCycle, Skeleton);
  end
  else
  begin
    Components := Format.Components;
    AnyField := HasDateFields(Components) or HasTimeFields(Components);
    KeepKindFields(Info.Kind, Components);
    KindField := HasDateFields(Components) or HasTimeFields(Components);
    if not KindField then
    begin
      if AnyField then
      begin
        R.ThrowTypeError('The options name no field a Temporal object of this kind has');
        Exit;
      end;
      AddKindDefaults(Info.Kind, Components);
    end;
    Pattern := ComponentsPattern(Settings.DataLocale, Settings.Prefix, Components, Format.RequestedHourCycle,
      NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'dec'), Skeleton);
  end;
  Settings.Pattern := Pattern;
  Settings.Skeleton := Skeleton;
  if PatternHasHour(Pattern) then
    Settings.HourCycle := Format.RequestedHourCycle
  else
    Settings.HourCycle := '';
  Result := True;
end;

function TemporalToLocaleString(R: TJsRealm; Value: TJsValue; Locales, Options: TJsValue): TJsValue;
var
  Format: TIntlDateTimeFormat;
  Info: TTemporalLocaleValue;
  Settings: TDateFormatSettings;
  Mark: Integer;
begin
  if not TemporalLocaleValueOf(Value, Info) then
    Exit(R.ThrowTypeError('Not a Temporal date or time'));
  Format := TIntlDateTimeFormat(R.NewObjectOfClass(TIntlDateTimeFormat,
    R.Intrinsics[inIntlDateTimeFormatPrototype], ocObject));
  Format.BoundFunction := JsUndefined;
  { A ZonedDateTime is written in its own time zone. }
  if Info.Kind = tvZonedDateTime then
    Format.OwnTimeZone := FormatZoneOf(Info.ZoneIdentifier);
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not InitializeDateTimeFormat(R, Format, Locales, Options, drAny, ddAll) then
      Exit(JsException);
    if not TemporalFormatSettings(R, Format, Info, Settings) then
      Exit(JsException);
    Result := R.NewString(PartsText(FormatDateParts(Settings, Info.Milliseconds)));
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function IntlFieldsOf(const Duration: Js.Builtins.Temporal.Durations.TDurationFields): Js.Builtins.IntlDurationFormat.TDurationFields;
begin
  Result[0] := Duration.Years;
  Result[1] := Duration.Months;
  Result[2] := Duration.Weeks;
  Result[3] := Duration.Days;
  Result[4] := Duration.Hours;
  Result[5] := Duration.Minutes;
  Result[6] := Duration.Seconds;
  Result[7] := Duration.Milliseconds;
  Result[8] := Duration.Microseconds;
  Result[9] := Duration.Nanoseconds;
end;

function DurationToLocaleString(R: TJsRealm; const Duration: Js.Builtins.Temporal.Durations.TDurationFields;
  Locales, Options: TJsValue): TJsValue;
begin
  Result := FormatDurationLocaleString(R, IntlFieldsOf(Duration), Locales, Options);
end;

{ Intl.DurationFormat's strings: ParseTemporalDurationString, then the
  checks of CreateTemporalDuration. }
function ParseDurationText(R: TJsRealm; const Text: string;
  out Fields: Js.Builtins.IntlDurationFormat.TDurationFields): Boolean;
var
  Duration: Js.Builtins.Temporal.Durations.TDurationFields;
begin
  Fields := Default(Js.Builtins.IntlDurationFormat.TDurationFields);
  try
    Duration := DurationFromParse(ParseTemporalDurationString(Text));
    if not IsValidDuration(Duration) then
      ThrowRangeError('The duration is outside the range Temporal supports');
  except
    on E: ETemporalError do
    begin
      R.ThrowError(E.Kind, E.Message);
      Exit(False);
    end;
  end;
  Fields := IntlFieldsOf(Duration);
  Result := True;
end;

initialization
  DurationStringParser := @ParseDurationText;
end.
