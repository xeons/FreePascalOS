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
  Intl.DateTimeFormat (ECMA-402 11): CreateDateTimeFormat (calendar,
  numbering system, hour cycle, time zone, the component options and the
  styles), format, formatToParts, formatRange, formatRangeToParts and
  resolvedOptions, the legacy behaviour of a call on an instance, and
  Date.prototype.toLocaleString, toLocaleDateString and
  toLocaleTimeString. The formatting is Js.Intl.DateFormatting's.
}
unit Js.Builtins.IntlDateTimeFormat;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects,
  Js.Intl.DateFormatting,
  Js.Intl.DatePatterns,
  Js.Intl.Objects;

type
  TIntlDateTimeFormat = class(TIntlService)
  public
    Settings: TDateFormatSettings;
    DateStyle, TimeStyle: string;
    { The component options as given and the hour cycle asked for (the
      patterns of Temporal objects are made from them). }
    Components: TDateComponents;
    RequestedHourCycle: string;
    { Set before InitializeDateTimeFormat by a ZonedDateTime's
      toLocaleString: the zone it is written in, which no timeZone
      option may change. }
    OwnTimeZone: string;
  end;

  { The fields a toLocaleString variant needs: any, date or time; and the
    ones it shows by default: date, time or all. }
  TDateRequired = (drAny, drDate, drTime);
  TDateDefaults = (ddDate, ddTime, ddAll);

procedure InstallIntlDateTimeFormat(R: TJsRealm; Intl: TJsObject; FallbackSymbol: TJsValue);
{ CreateDateTimeFormat into Format. }
function InitializeDateTimeFormat(R: TJsRealm; Format: TIntlDateTimeFormat; Locales, OptionsValue: TJsValue;
  Required: TDateRequired; Defaults: TDateDefaults): Boolean;
{ Date.prototype.toLocaleString (Kind 0), toLocaleDateString (1),
  toLocaleTimeString (2). }
function DateToLocaleString(R: TJsRealm; Time: Double; Kind: Integer; Locales, Options: TJsValue): TJsValue;

implementation

uses
  SysUtils,
  Math,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Platform,
  Js.Intl.Calendars,
  Js.Intl.TimeZones,
  Js.Intl.NumberFormatting,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Builtins.Temporal.LocaleValues,
  Js.Builtins.Temporal.LocaleFormat;

const
  ComponentNames: array[0..10] of string = ('weekday', 'era', 'year', 'month', 'day', 'dayPeriod', 'hour', 'minute',
    'second', 'fractionalSecondDigits', 'timeZoneName');

function ReadComponents(R: TJsRealm; Options: TJsObject; out Components: TDateComponents): Boolean;
begin
  Result := False;
  Components := Default(TDateComponents);
  if not GetStringOption(R, Options, 'weekday', ['narrow', 'short', 'long'], '', Components.Weekday) then
    Exit;
  if not GetStringOption(R, Options, 'era', ['narrow', 'short', 'long'], '', Components.Era) then
    Exit;
  if not GetStringOption(R, Options, 'year', ['2-digit', 'numeric'], '', Components.Year) then
    Exit;
  if not GetStringOption(R, Options, 'month', ['2-digit', 'numeric', 'narrow', 'short', 'long'], '',
    Components.Month) then
    Exit;
  if not GetStringOption(R, Options, 'day', ['2-digit', 'numeric'], '', Components.Day) then
    Exit;
  if not GetStringOption(R, Options, 'dayPeriod', ['narrow', 'short', 'long'], '', Components.DayPeriod) then
    Exit;
  if not GetStringOption(R, Options, 'hour', ['2-digit', 'numeric'], '', Components.Hour) then
    Exit;
  if not GetStringOption(R, Options, 'minute', ['2-digit', 'numeric'], '', Components.Minute) then
    Exit;
  if not GetStringOption(R, Options, 'second', ['2-digit', 'numeric'], '', Components.Second) then
    Exit;
  if not GetNumberOption(R, Options, 'fractionalSecondDigits', 1, 3, 0, Components.FractionalSecondDigits) then
    Exit;
  if not GetStringOption(R, Options, 'timeZoneName', ['short', 'long', 'shortOffset', 'longOffset',
    'shortGeneric', 'longGeneric'], '', Components.TimeZoneName) then
    Exit;
  Result := True;
end;

function HasDateComponents(const Components: TDateComponents): Boolean;
begin
  Result := (Components.Weekday <> '') or (Components.Year <> '') or (Components.Month <> '') or
    (Components.Day <> '');
end;

function HasTimeComponents(const Components: TDateComponents): Boolean;
begin
  Result := (Components.DayPeriod <> '') or (Components.Hour <> '') or (Components.Minute <> '') or
    (Components.Second <> '') or (Components.FractionalSecondDigits > 0);
end;

function HasExplicitComponents(const Components: TDateComponents): Boolean;
begin
  Result := HasDateComponents(Components) or HasTimeComponents(Components) or (Components.Era <> '') or
    (Components.TimeZoneName <> '');
end;

function InitializeDateTimeFormat(R: TJsRealm; Format: TIntlDateTimeFormat; Locales, OptionsValue: TJsValue;
  Required: TDateRequired; Defaults: TDateDefaults): Boolean;
var
  Requested: TStringArray;
  Options: TJsObject;
  Calendar, NumberingSystem, Hour12, HourCycle, Zone, FormatMatcher, Pattern, Skeleton: string;
  HasCalendar, HasSystem, HasHourCycle, NeedDefaults: Boolean;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  ZoneValue: TJsValue;
  Components, PatternComponents: TDateComponents;
  Settings: TDateFormatSettings;
  Items: TPatternItems;
  Index: Integer;
  HasHour: Boolean;
begin
  Result := False;
  if not CanonicalizeLocaleList(R, Locales, Requested) then
    Exit;
  if not CoerceOptionsToObject(R, OptionsValue, Options) then
    Exit;
  if not ReadLocaleMatcher(R, Options) then
    Exit;
  if not ReadStringOption(R, Options, 'calendar', [], Calendar, HasCalendar) then
    Exit;
  if HasCalendar and not IsUnicodeType(Calendar) then
  begin
    R.ThrowRangeError('Invalid calendar : ' + Calendar);
    Exit;
  end;
  if not ReadStringOption(R, Options, 'numberingSystem', [], NumberingSystem, HasSystem) then
    Exit;
  if HasSystem and not IsUnicodeType(NumberingSystem) then
  begin
    R.ThrowRangeError('Invalid numberingSystem : ' + NumberingSystem);
    Exit;
  end;
  if not GetBooleanOption(R, Options, 'hour12', '', Hour12) then
    Exit;
  if not ReadStringOption(R, Options, 'hourCycle', ['h11', 'h12', 'h23', 'h24'], HourCycle, HasHourCycle) then
    Exit;
  Wanted := Default(TKeyValues);
  if HasCalendar then
    Wanted[rkCalendar] := Calendar;
  if HasSystem then
    Wanted[rkNumberingSystem] := NumberingSystem;
  if Hour12 <> '' then
    Wanted[rkHourCycle] := NullKeyValue
  else if HasHourCycle then
    Wanted[rkHourCycle] := HourCycle;
  Resolved := ResolveLocale(Requested, Wanted, [rkCalendar, rkHourCycle, rkNumberingSystem]);
  Format.Locale := Resolved.Locale;
  Format.DataLocale := Resolved.DataLocale;
  Settings := Default(TDateFormatSettings);
  Settings.DataLocale := Resolved.DataLocale;
  Settings.Calendar := Resolved.Values[rkCalendar];
  Settings.NumberingSystem := Resolved.Values[rkNumberingSystem];
  { The time zone. }
  if Options = nil then
    ZoneValue := JsUndefined
  else
    ZoneValue := Options.GetValue(R, R.Intern('timeZone'));
  if ZoneValue = JsException then
    Exit;
  if (ZoneValue <> JsUndefined) and (Format.OwnTimeZone <> '') then
  begin
    R.ThrowTypeError('A ZonedDateTime is written in its own time zone; the timeZone option is not allowed');
    Exit;
  end;
  if Format.OwnTimeZone <> '' then
    Settings.TimeZone := Format.OwnTimeZone
  else if ZoneValue = JsUndefined then
    Settings.TimeZone := DefaultTimeZone
  else
  begin
    Zone := ValueText(R, ToStringValue(R, ZoneValue));
    if R.Runtime.HasException then
      Exit;
    Settings.TimeZone := OffsetTimeZoneText(Zone);
    if (Settings.TimeZone = '') and not ResolveTimeZoneName(Zone, Settings.TimeZone) then
    begin
      R.ThrowRangeError('Invalid time zone specified: ' + Zone);
      Exit;
    end;
  end;
  if not ReadComponents(R, Options, Components) then
    Exit;
  Format.Components := Components;
  if not GetStringOption(R, Options, 'formatMatcher', ['basic', 'best fit'], 'best fit', FormatMatcher) then
    Exit;
  if not GetStringOption(R, Options, 'dateStyle', ['full', 'long', 'medium', 'short'], '', Format.DateStyle) then
    Exit;
  if not GetStringOption(R, Options, 'timeStyle', ['full', 'long', 'medium', 'short'], '', Format.TimeStyle) then
    Exit;
  Settings.Prefix := DatePatternPrefix(Settings.DataLocale, Settings.Calendar);
  { The hour cycle the pattern would have: hour12 picks the locale's 12
    or 24-hour cycle, else hourCycle or the hc keyword, else the
    locale's. }
  if Hour12 = 'true' then
    Settings.HourCycle := LocaleHourCycle(Format.Locale, False, True)
  else if Hour12 = 'false' then
    Settings.HourCycle := 'h23'
  else
  begin
    Settings.HourCycle := Resolved.Values[rkHourCycle];
    if Settings.HourCycle = '' then
      Settings.HourCycle := LocaleHourCycle(Format.Locale, True, False);
  end;
  Format.RequestedHourCycle := Settings.HourCycle;
  if (Format.DateStyle <> '') or (Format.TimeStyle <> '') then
  begin
    if HasExplicitComponents(Components) then
    begin
      R.ThrowTypeError('Can''t set option ' + 'dateStyle or timeStyle with component options');
      Exit;
    end;
    if (Required = drDate) and (Format.TimeStyle <> '') then
    begin
      R.ThrowTypeError('Invalid option : timeStyle');
      Exit;
    end;
    if (Required = drTime) and (Format.DateStyle <> '') then
    begin
      R.ThrowTypeError('Invalid option : dateStyle');
      Exit;
    end;
    Pattern := StylesPattern(Settings.DataLocale, Settings.Prefix, Format.DateStyle, Format.TimeStyle,
      Settings.HourCycle, Skeleton);
  end
  else
  begin
    NeedDefaults := True;
    if (Required in [drDate, drAny]) and HasDateComponents(Components) then
      NeedDefaults := False;
    if (Required in [drTime, drAny]) and HasTimeComponents(Components) then
      NeedDefaults := False;
    if NeedDefaults and (Defaults in [ddDate, ddAll]) then
    begin
      Components.Year := 'numeric';
      Components.Month := 'numeric';
      Components.Day := 'numeric';
    end;
    if NeedDefaults and (Defaults in [ddTime, ddAll]) then
    begin
      Components.Hour := 'numeric';
      Components.Minute := 'numeric';
      Components.Second := 'numeric';
    end;
    { The Chinese and Korean calendars have no eras (their years are in
      cycles): the pattern has none, as ICU's. }
    PatternComponents := Components;
    if (Settings.Calendar = 'chinese') or (Settings.Calendar = 'dangi') then
      PatternComponents.Era := '';
    Pattern := ComponentsPattern(Settings.DataLocale, Settings.Prefix, PatternComponents, Settings.HourCycle,
      NumberSymbol(Settings.DataLocale, Settings.NumberingSystem, 'dec'), Skeleton);
  end;
  Settings.Pattern := Pattern;
  Settings.Skeleton := Skeleton;
  HasHour := False;
  Items := ParsePattern(Pattern);
  for Index := 0 to High(Items) do
    if Items[Index].Kind in ['h', 'H'] then
      HasHour := True;
  if not HasHour then
    Settings.HourCycle := '';
  Format.Settings := Settings;
  Result := True;
end;

function DateTimeFormatConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Format: TIntlDateTimeFormat;
  Target: TJsValue;
  Mark: Integer;
begin
  Target := NewTarget;
  if Target = JsUndefined then
    Target := JsObjectValue(Callee);
  Format := TIntlDateTimeFormat(NewService(R, Target, inIntlDateTimeFormatPrototype, TIntlDateTimeFormat));
  if Format = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not InitializeDateTimeFormat(R, Format, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1), drAny, ddDate) then
      Exit(JsException);
    Result := ChainLegacyService(R, This, NewTarget, JsObjectValue(Callee), Callee.Data2, Format);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ The time value of a date argument (undefined: now), TimeClip'd; False
  when it threw (a RangeError for one out of range). }
function DateArgument(R: TJsRealm; Value: TJsValue; AllowUndefined: Boolean; out Time: Double): Boolean;
begin
  Result := False;
  if (Value = JsUndefined) and AllowUndefined then
  begin
    Time := Int(JsCurrentTime());
    Exit(True);
  end;
  if not ToDouble(R, Value, Time) then
    Exit;
  if IsNaN(Time) or IsInfinite(Time) or (Abs(Time) > 8.64e15) then
  begin
    R.ThrowRangeError('Invalid time value');
    Exit;
  end;
  { TimeClip; -0 becomes +0. }
  Time := Int(Time);
  if Time = 0 then
    Time := 0;
  Result := True;
end;

{ The parts of a format() or formatToParts() argument: a Temporal
  object by the pattern of its kind, anything else as a time value
  (undefined: now). }
function ValueParts(R: TJsRealm; Format: TIntlDateTimeFormat; Value: TJsValue; out Parts: TIntlParts): Boolean;
var
  Info: TTemporalLocaleValue;
  Settings: TDateFormatSettings;
  Time: Double;
begin
  Result := False;
  Parts := nil;
  if TemporalLocaleValueOf(Value, Info) then
  begin
    if Info.Kind = tvZonedDateTime then
    begin
      R.ThrowTypeError('Format a ZonedDateTime with its toLocaleString(), or format its Instant');
      Exit;
    end;
    if not TemporalFormatSettings(R, Format, Info, Settings) then
      Exit;
    Parts := FormatDateParts(Settings, Info.Milliseconds);
    Exit(True);
  end;
  if not DateArgument(R, Value, True, Time) then
    Exit;
  Parts := FormatDateParts(Format.Settings, Time);
  Result := True;
end;

function BoundFormat(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Parts: TIntlParts;
begin
  if not ValueParts(R, TIntlDateTimeFormat(JsAsObject(Callee.Data)), Arg(Args, ArgCount, 0), Parts) then
    Exit(JsException);
  Result := R.NewString(PartsText(Parts));
end;

function DateTimeFormatFormatGetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Bound: TJsNativeFunction;
begin
  if not UnwrapService(R, This, Callee.Data, Callee.Data2, TIntlDateTimeFormat,
    'Intl.DateTimeFormat.prototype.format', Service) then
    Exit(JsException);
  if Service.BoundFunction = JsUndefined then
  begin
    Bound := NewNativeFunction(R, '', @BoundFormat, 1);
    Bound.Data := JsObjectValue(Service);
    Service.BoundFunction := JsObjectValue(Bound);
  end;
  Result := Service.BoundFunction;
end;

function DateTimeFormatToParts(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Parts: TIntlParts;
begin
  if not ThisService(R, This, TIntlDateTimeFormat, 'Intl.DateTimeFormat.prototype.formatToParts', Service) then
    Exit(JsException);
  if not ValueParts(R, TIntlDateTimeFormat(Service), Arg(Args, ArgCount, 0), Parts) then
    Exit(JsException);
  Result := PartsArray(R, Parts);
end;

{ ToDateTimeFormattable: a Temporal object as it is, else ToNumber. }
function ToFormattable(R: TJsRealm; Value: TJsValue; out IsTemporal: Boolean; out Info: TTemporalLocaleValue;
  out Time: Double): Boolean;
begin
  Time := 0;
  IsTemporal := TemporalLocaleValueOf(Value, Info);
  Result := IsTemporal or ToDouble(R, Value, Time);
end;

{ The settings and time value of one end of a range. }
function RangeEnd(R: TJsRealm; Format: TIntlDateTimeFormat; IsTemporal: Boolean; const Info: TTemporalLocaleValue;
  var Time: Double; out Settings: TDateFormatSettings): Boolean;
begin
  Result := False;
  if not IsTemporal then
  begin
    Settings := Format.Settings;
    Exit(DateArgument(R, JsNumber(Time), False, Time));
  end;
  if Info.Kind = tvZonedDateTime then
  begin
    R.ThrowTypeError('Format a ZonedDateTime with its toLocaleString(), or format its Instant');
    Exit;
  end;
  if not TemporalFormatSettings(R, Format, Info, Settings) then
    Exit;
  Time := Info.Milliseconds;
  Result := True;
end;

{ formatRange (Magic 0) and formatRangeToParts (1). }
function DateTimeFormatRange(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Format: TIntlDateTimeFormat;
  Start, Finish: Double;
  StartTemporal, FinishTemporal: Boolean;
  StartInfo, FinishInfo: TTemporalLocaleValue;
  Settings, FinishSettings: TDateFormatSettings;
  Parts: TIntlParts;
begin
  if not ThisService(R, This, TIntlDateTimeFormat, 'Intl.DateTimeFormat.prototype.formatRange', Service) then
    Exit(JsException);
  Format := TIntlDateTimeFormat(Service);
  if (Arg(Args, ArgCount, 0) = JsUndefined) or (Arg(Args, ArgCount, 1) = JsUndefined) then
    Exit(R.ThrowTypeError('startDate and endDate are required'));
  if not ToFormattable(R, Arg(Args, ArgCount, 0), StartTemporal, StartInfo, Start) then
    Exit(JsException);
  if not ToFormattable(R, Arg(Args, ArgCount, 1), FinishTemporal, FinishInfo, Finish) then
    Exit(JsException);
  if (StartTemporal <> FinishTemporal) or (StartTemporal and (StartInfo.Kind <> FinishInfo.Kind)) then
    Exit(R.ThrowTypeError('formatRange needs two values of the same kind'));
  if not RangeEnd(R, Format, StartTemporal, StartInfo, Start, Settings) or
    not RangeEnd(R, Format, FinishTemporal, FinishInfo, Finish, FinishSettings) then
    Exit(JsException);
  Parts := FormatDateRangeParts(Settings, Start, Finish);
  if Callee.Magic = 0 then
    Result := R.NewString(PartsText(Parts))
  else
    Result := PartsArray(R, Parts);
end;

function WidthName(Kind: Char; Count: Integer): string;
begin
  case Kind of
    'y', 'd', 'h', 'H', 'm', 's':
      if Count = 2 then Result := '2-digit' else Result := 'numeric';
    'M':
      case Count of
        1: Result := 'numeric';
        2: Result := '2-digit';
        3: Result := 'short';
        4: Result := 'long';
      else
        Result := 'narrow';
      end;
  else
    case Count of
      4: Result := 'long';
      5: Result := 'narrow';
    else
      Result := 'short';
    end;
  end;
end;

function ZoneStyleName(Letter: Char; Count: Integer): string;
begin
  case Letter of
    'O':
      if Count >= 4 then Result := 'longOffset' else Result := 'shortOffset';
    'v':
      if Count >= 4 then Result := 'longGeneric' else Result := 'shortGeneric';
  else
    if Count >= 4 then Result := 'long' else Result := 'short';
  end;
end;

function DateTimeFormatResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Format: TIntlDateTimeFormat;
  Options: TJsObject;
  Items: TPatternItems;
  Values: array[0..10] of string;
  Fractional, Index, Slot: Integer;
begin
  if not UnwrapService(R, This, Callee.Data, Callee.Data2, TIntlDateTimeFormat,
    'Intl.DateTimeFormat.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Format := TIntlDateTimeFormat(Service);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Format.Locale);
  PutOption(R, Options, 'calendar', Format.Settings.Calendar);
  PutOption(R, Options, 'numberingSystem', Format.Settings.NumberingSystem);
  PutOption(R, Options, 'timeZone', Format.Settings.TimeZone);
  if Format.Settings.HourCycle <> '' then
  begin
    PutOption(R, Options, 'hourCycle', Format.Settings.HourCycle);
    PutBooleanOption(R, Options, 'hour12', (Format.Settings.HourCycle = 'h11') or
      (Format.Settings.HourCycle = 'h12'));
  end;
  if (Format.DateStyle = '') and (Format.TimeStyle = '') then
  begin
    for Index := 0 to High(Values) do
      Values[Index] := '';
    Fractional := 0;
    Items := ParsePattern(Format.Settings.Pattern);
    for Index := 0 to High(Items) do
    begin
      case Items[Index].Kind of
        'E': Slot := 0;
        'G': Slot := 1;
        'y': Slot := 2;
        'M': Slot := 3;
        'd': Slot := 4;
        'B': Slot := 5;
        'h', 'H': Slot := 6;
        'm': Slot := 7;
        's': Slot := 8;
        'S':
          begin
            Fractional := Items[Index].Count;
            Continue;
          end;
        'z':
          begin
            Values[10] := ZoneStyleName(Items[Index].Letter, Items[Index].Count);
            Continue;
          end;
      else
        Continue;
      end;
      Values[Slot] := WidthName(Items[Index].Kind, Items[Index].Count);
    end;
    for Index := 0 to High(Values) do
      if Index = 9 then
      begin
        if Fractional > 0 then
          PutNumberOption(R, Options, ComponentNames[Index], Fractional);
      end
      else
        PutOption(R, Options, ComponentNames[Index], Values[Index]);
  end;
  PutOption(R, Options, 'dateStyle', Format.DateStyle);
  PutOption(R, Options, 'timeStyle', Format.TimeStyle);
  Result := JsObjectValue(Options);
end;

function DateTimeFormatSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

function DateToLocaleString(R: TJsRealm; Time: Double; Kind: Integer; Locales, Options: TJsValue): TJsValue;
const
  Required: array[0..2] of TDateRequired = (drAny, drDate, drTime);
  Defaults: array[0..2] of TDateDefaults = (ddAll, ddDate, ddTime);
var
  Format: TIntlDateTimeFormat;
  Mark: Integer;
begin
  Format := TIntlDateTimeFormat(R.NewObjectOfClass(TIntlDateTimeFormat,
    R.Intrinsics[inIntlDateTimeFormatPrototype], ocObject));
  Format.BoundFunction := JsUndefined;
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not InitializeDateTimeFormat(R, Format, Locales, Options, Required[Kind], Defaults[Kind]) then
      Exit(JsException);
    if IsNaN(Time) then
      Exit(R.NewString('Invalid Date'));
    Result := R.NewString(PartsText(FormatDateParts(Format.Settings, Time)));
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

procedure InstallIntlDateTimeFormat(R: TJsRealm; Intl: TJsObject; FallbackSymbol: TJsValue);
var
  Prototype: TJsObject;
  Constructor_, Getter, Method: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlDateTimeFormatPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'DateTimeFormat', @DateTimeFormatConstructor, 0, Prototype);
  Constructor_.Data2 := FallbackSymbol;
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @DateTimeFormatSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.DateTimeFormat'),
    PropertyConfigurable);
  Getter := NewNativeFunction(R, 'get format', @DateTimeFormatFormatGetter, 0);
  Getter.Data := JsObjectValue(Constructor_);
  Getter.Data2 := FallbackSymbol;
  Prototype.DefineAccessor(R, R.Intern('format'), JsObjectValue(Getter), JsUndefined, PropertyConfigurable);
  DefineMethod(R, Prototype, 'formatToParts', @DateTimeFormatToParts, 1);
  DefineMethod(R, Prototype, 'formatRange', @DateTimeFormatRange, 2, 0);
  DefineMethod(R, Prototype, 'formatRangeToParts', @DateTimeFormatRange, 2, 1);
  Method := NewNativeFunction(R, 'resolvedOptions', @DateTimeFormatResolvedOptions, 0);
  Method.Data := JsObjectValue(Constructor_);
  Method.Data2 := FallbackSymbol;
  Prototype.DefineData(R, R.Intern('resolvedOptions'), JsObjectValue(Method), PropertyHidden);
end;

end.
