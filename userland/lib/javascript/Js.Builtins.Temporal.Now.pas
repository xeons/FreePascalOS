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
  Temporal.Now: the current time from Js.Platform's clock, in the
  system's time zone or one given.
}
unit Js.Builtins.Temporal.Now;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  Js.Objects;

procedure InstallTemporalNow(R: TJsRealm; Temporal: TJsObject);

implementation

uses
  Js.Values,
  Js.Shapes,
  Js.Operations,
  Js.Platform,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Objects,
  Js.Builtins.Temporal.Conversions;

function SystemUTCEpochNanoseconds: TTemporalInteger;
var
  Milliseconds: Double;
begin
  Milliseconds := Int(JsCurrentTime());
  Result := WideFromDouble(Milliseconds) * 1000000;
end;

function TimeZoneArgument(R: TJsRealm; Args: PJsValueArray; ArgCount: Integer): TTimeZone;
var
  Value: TJsValue;
begin
  Value := Arg(Args, ArgCount, 0);
  if Value = JsUndefined then
    Result := SystemTimeZone
  else
    Result := ToTemporalTimeZoneIdentifier(R, Value);
end;

function NowInstant(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := CreateInstant(R, SystemUTCEpochNanoseconds);
end;

function NowTimeZoneId(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  Result := TextValue(R, SystemTimeZone.Identifier);
end;

function NowZonedDateTimeISO(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  TimeZone: TTimeZone;
begin
  TimeZone := TimeZoneArgument(R, Args, ArgCount);
  Result := CreateZonedDateTime(R, SystemUTCEpochNanoseconds, TimeZone, IsoCalendarName);
end;

function NowPlainDateTimeISO(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  TimeZone: TTimeZone;
begin
  TimeZone := TimeZoneArgument(R, Args, ArgCount);
  Result := CreatePlainDateTime(R, GetISODateTimeFor(TimeZone, SystemUTCEpochNanoseconds), IsoCalendarName);
end;

function NowPlainDateISO(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  TimeZone: TTimeZone;
begin
  TimeZone := TimeZoneArgument(R, Args, ArgCount);
  Result := CreatePlainDate(R, GetISODateTimeFor(TimeZone, SystemUTCEpochNanoseconds).Date, IsoCalendarName);
end;

function NowPlainTimeISO(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
var
  TimeZone: TTimeZone;
begin
  TimeZone := TimeZoneArgument(R, Args, ArgCount);
  Result := CreatePlainTime(R, GetISODateTimeFor(TimeZone, SystemUTCEpochNanoseconds).Time);
end;

procedure InstallTemporalNow(R: TJsRealm; Temporal: TJsObject);
var
  Now: TJsObject;
begin
  Now := R.NewObject(R.Intrinsics[inObjectPrototype]);
  Temporal.DefineData(R, R.Intern('Now'), JsObjectValue(Now), PropertyHidden);
  DefineTemporalMethod(R, Now, 'instant', @NowInstant, 0);
  DefineTemporalMethod(R, Now, 'plainDateTimeISO', @NowPlainDateTimeISO, 0);
  DefineTemporalMethod(R, Now, 'plainDateISO', @NowPlainDateISO, 0);
  DefineTemporalMethod(R, Now, 'plainTimeISO', @NowPlainTimeISO, 0);
  DefineTemporalMethod(R, Now, 'timeZoneId', @NowTimeZoneId, 0);
  DefineTemporalMethod(R, Now, 'zonedDateTimeISO', @NowZonedDateTimeISO, 0);
  DefineToStringTag(R, Now, 'Temporal.Now');
end;

end.
