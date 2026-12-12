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
  The options of Temporal's methods: GetOptionsObject and the option
  readers of the specification (overflow, disambiguation, offset,
  roundingMode, roundingIncrement, fractionalSecondDigits, the units,
  the "show" options), and GetDifferenceSettings. Each option is read
  and converted at once, in the order the specification reads them.
}
unit Js.Builtins.Temporal.Options;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Values,
  Js.Objects,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.Formatting;

type
  TUnitChoiceKind = (ukUnset, ukAuto, ukUnit);

  TUnitChoice = record
    Kind: TUnitChoiceKind;
    Value: TTemporalUnit;
  end;

  TUnitGroup = (ugDate, ugTime, ugDateTime);
  TTemporalUnits = set of TTemporalUnit;
  TDifferenceOperation = (doUntil, doSince);

  TDifferenceSettings = record
    LargestUnit, SmallestUnit: TTemporalUnit;
    RoundingIncrement: Int64;
    RoundingMode: TRoundingMode;
  end;

  { The argument of round(): an options object, or a string naming
    the smallestUnit. }
  TRoundTo = record
    Options: TJsObject;
    HasUnitText: Boolean;
    UnitText: string;
  end;

  TSecondsPrecision = record
    { A digit count, PrecisionAuto or PrecisionMinute. }
    Precision: Integer;
    AUnit: TTemporalUnit;
    Increment: Int64;
  end;

{ nil for undefined; TypeError for anything but an object. }
function GetOptionsObject(R: TJsRealm; Value: TJsValue): TJsObject;
{ The option's string value; False when undefined. }
function GetStringOption(R: TJsRealm; Options: TJsObject; const Name: string; out Text: string): Boolean;
function GetTemporalOverflowOption(R: TJsRealm; Options: TJsObject): TOverflow;
function GetTemporalDisambiguationOption(R: TJsRealm; Options: TJsObject): TDisambiguation;
function GetTemporalOffsetOption(R: TJsRealm; Options: TJsObject; Fallback: TOffsetOption): TOffsetOption;
function GetRoundingModeOption(R: TJsRealm; Options: TJsObject; Fallback: TRoundingMode): TRoundingMode;
function GetRoundingIncrementOption(R: TJsRealm; Options: TJsObject): Int64;
function GetTemporalFractionalSecondDigitsOption(R: TJsRealm; Options: TJsObject): Integer;
function GetTemporalShowCalendarNameOption(R: TJsRealm; Options: TJsObject): TShowCalendar;
function GetTemporalShowTimeZoneNameOption(R: TJsRealm; Options: TJsObject): TShowTimeZone;
function GetTemporalShowOffsetOption(R: TJsRealm; Options: TJsObject): TShowOffset;
{ True for "next", False for "previous". }
function GetDirectionOption(R: TJsRealm; Options: TJsObject): Boolean;
function GetTemporalUnitValuedOption(R: TJsRealm; Options: TJsObject; const Key: string;
  Required: Boolean = False): TUnitChoice;
procedure ValidateTemporalUnitValue(const Choice: TUnitChoice; Group: TUnitGroup; AllowAuto: Boolean;
  Extra: TTemporalUnits = []);
procedure ValidateTemporalRoundingIncrement(Increment, Dividend: Int64; Inclusive: Boolean);
function ToSecondsStringPrecisionRecord(const SmallestUnit: TUnitChoice; Precision: Integer): TSecondsPrecision;
function GetDifferenceSettings(R: TJsRealm; Operation: TDifferenceOperation; Options: TJsObject;
  Group: TUnitGroup; Disallowed: TTemporalUnits; FallbackSmallest, SmallestLargestDefault: TTemporalUnit):
  TDifferenceSettings;
function UnitChoice(AUnit: TTemporalUnit): TUnitChoice;
{ The unit a string names (singular, plural or "auto"); RangeError
  otherwise. }
function UnitChoiceFromText(const Text, Key: string): TUnitChoice;
{ round()'s argument: TypeError for undefined. }
function GetRoundToOptions(R: TJsRealm; Value: TJsValue): TRoundTo;
{ A unit option of round(): smallestUnit may be the string argument. }
function GetRoundToUnit(R: TJsRealm; const RoundTo: TRoundTo; const Key: string; Required: Boolean): TUnitChoice;
function MaximumIncrementOf(AUnit: TTemporalUnit; out Maximum: Int64): Boolean;

implementation

uses
  Math,
  Js.Builtins.Temporal.Objects;

function GetOptionsObject(R: TJsRealm; Value: TJsValue): TJsObject;
begin
  if Value = JsUndefined then
    Exit(nil);
  if not JsIsObject(Value) then
    ThrowTypeError('The options must be an object');
  Result := JsAsObject(Value);
end;

function GetStringOption(R: TJsRealm; Options: TJsObject; const Name: string; out Text: string): Boolean;
var
  Value: TJsValue;
begin
  Text := '';
  if Options = nil then
    Exit(False);
  Value := GetField(R, Options, Name);
  if Value = JsUndefined then
    Exit(False);
  Text := ValueToText(R, Value);
  Result := True;
end;

function ChooseValue(const Name, Text: string; const Allowed: array of string): Integer;
var
  Index: Integer;
begin
  for Index := 0 to High(Allowed) do
    if Allowed[Index] = Text then
      Exit(Index);
  ThrowRangeError('Invalid value "' + Text + '" for the option ' + Name);
  Result := -1;
end;

function GetTemporalOverflowOption(R: TJsRealm; Options: TJsObject): TOverflow;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'overflow', Text) then
    Exit(ofConstrain);
  Result := TOverflow(ChooseValue('overflow', Text, ['constrain', 'reject']));
end;

function GetTemporalDisambiguationOption(R: TJsRealm; Options: TJsObject): TDisambiguation;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'disambiguation', Text) then
    Exit(dbCompatible);
  Result := TDisambiguation(ChooseValue('disambiguation', Text, ['compatible', 'earlier', 'later', 'reject']));
end;

function GetTemporalOffsetOption(R: TJsRealm; Options: TJsObject; Fallback: TOffsetOption): TOffsetOption;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'offset', Text) then
    Exit(Fallback);
  Result := TOffsetOption(ChooseValue('offset', Text, ['prefer', 'use', 'ignore', 'reject']));
end;

function GetRoundingModeOption(R: TJsRealm; Options: TJsObject; Fallback: TRoundingMode): TRoundingMode;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'roundingMode', Text) then
    Exit(Fallback);
  Result := TRoundingMode(ChooseValue('roundingMode', Text, ['ceil', 'floor', 'expand', 'trunc', 'halfCeil',
    'halfFloor', 'halfExpand', 'halfTrunc', 'halfEven']));
end;

function GetRoundingIncrementOption(R: TJsRealm; Options: TJsObject): Int64;
var
  Value: TJsValue;
  Number: Double;
begin
  if Options = nil then
    Exit(1);
  Value := GetField(R, Options, 'roundingIncrement');
  if Value = JsUndefined then
    Exit(1);
  Number := ToIntegerWithTruncation(R, Value, 'roundingIncrement');
  if (Number < 1) or (Number > 1e9) then
    ThrowRangeError('roundingIncrement must be from 1 to 1e9');
  Result := Trunc(Number);
end;

function GetTemporalFractionalSecondDigitsOption(R: TJsRealm; Options: TJsObject): Integer;
var
  Value: TJsValue;
  Number: Double;
  Text: string;
begin
  if Options = nil then
    Exit(PrecisionAuto);
  Value := GetField(R, Options, 'fractionalSecondDigits');
  if Value = JsUndefined then
    Exit(PrecisionAuto);
  if not JsIsNumber(Value) then
  begin
    Text := ValueToText(R, Value);
    if Text <> 'auto' then
      ThrowRangeError('fractionalSecondDigits must be "auto" or from 0 to 9');
    Exit(PrecisionAuto);
  end;
  Number := JsNumberValue(Value);
  if IsNan(Number) or IsInfinite(Number) then
    ThrowRangeError('fractionalSecondDigits must be "auto" or from 0 to 9');
  Number := Floor(Number);
  if (Number < 0) or (Number > 9) then
    ThrowRangeError('fractionalSecondDigits must be "auto" or from 0 to 9');
  Result := Trunc(Number);
end;

function GetTemporalShowCalendarNameOption(R: TJsRealm; Options: TJsObject): TShowCalendar;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'calendarName', Text) then
    Exit(scAuto);
  Result := TShowCalendar(ChooseValue('calendarName', Text, ['auto', 'always', 'never', 'critical']));
end;

function GetTemporalShowTimeZoneNameOption(R: TJsRealm; Options: TJsObject): TShowTimeZone;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'timeZoneName', Text) then
    Exit(stAuto);
  Result := TShowTimeZone(ChooseValue('timeZoneName', Text, ['auto', 'never', 'critical']));
end;

function GetTemporalShowOffsetOption(R: TJsRealm; Options: TJsObject): TShowOffset;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'offset', Text) then
    Exit(soAuto);
  Result := TShowOffset(ChooseValue('offset', Text, ['auto', 'never']));
end;

function GetDirectionOption(R: TJsRealm; Options: TJsObject): Boolean;
var
  Text: string;
begin
  if not GetStringOption(R, Options, 'direction', Text) then
    ThrowRangeError('The direction option is required');
  Result := ChooseValue('direction', Text, ['next', 'previous']) = 0;
end;

function UnitChoice(AUnit: TTemporalUnit): TUnitChoice;
begin
  Result.Kind := ukUnit;
  Result.Value := AUnit;
end;

function UnitChoiceFromText(const Text, Key: string): TUnitChoice;
var
  AUnit: TTemporalUnit;
begin
  Result.Kind := ukAuto;
  Result.Value := tuNanosecond;
  if Text = 'auto' then
    Exit;
  for AUnit := Low(TTemporalUnit) to High(TTemporalUnit) do
    if (Text = UnitSingular[AUnit]) or (Text = UnitPlural[AUnit]) then
      Exit(UnitChoice(AUnit));
  ThrowRangeError('Invalid unit "' + Text + '" for the option ' + Key);
end;

function GetTemporalUnitValuedOption(R: TJsRealm; Options: TJsObject; const Key: string;
  Required: Boolean): TUnitChoice;
var
  Text: string;
begin
  Result.Kind := ukUnset;
  Result.Value := tuNanosecond;
  if not GetStringOption(R, Options, Key, Text) then
  begin
    if Required then
      ThrowRangeError('The ' + Key + ' option is required');
    Exit;
  end;
  Result := UnitChoiceFromText(Text, Key);
end;

function GetRoundToOptions(R: TJsRealm; Value: TJsValue): TRoundTo;
begin
  Result.Options := nil;
  Result.HasUnitText := False;
  Result.UnitText := '';
  if Value = JsUndefined then
    ThrowTypeError('round() needs options or a unit');
  if JsIsString(Value) then
  begin
    Result.HasUnitText := True;
    Result.UnitText := JsText(R, Value);
    Exit;
  end;
  Result.Options := GetOptionsObject(R, Value);
end;

function GetRoundToUnit(R: TJsRealm; const RoundTo: TRoundTo; const Key: string; Required: Boolean): TUnitChoice;
begin
  if RoundTo.HasUnitText and (Key = 'smallestUnit') then
    Exit(UnitChoiceFromText(RoundTo.UnitText, Key));
  Result := GetTemporalUnitValuedOption(R, RoundTo.Options, Key, Required);
end;

procedure ValidateTemporalUnitValue(const Choice: TUnitChoice; Group: TUnitGroup; AllowAuto: Boolean;
  Extra: TTemporalUnits);
begin
  case Choice.Kind of
    ukUnset:
      Exit;
    ukAuto:
      if AllowAuto then
        Exit;
    ukUnit:
      begin
        if Choice.Value in Extra then
          Exit;
        if IsDateUnit(Choice.Value) and (Group in [ugDate, ugDateTime]) then
          Exit;
        if (not IsDateUnit(Choice.Value)) and (Group in [ugTime, ugDateTime]) then
          Exit;
      end;
  end;
  if Choice.Kind = ukAuto then
    ThrowRangeError('"auto" is not allowed as this unit')
  else
    ThrowRangeError(UnitSingular[Choice.Value] + ' is not allowed as this unit');
end;

procedure ValidateTemporalRoundingIncrement(Increment, Dividend: Int64; Inclusive: Boolean);
var
  Maximum: Int64;
begin
  if Inclusive then
    Maximum := Dividend
  else
    Maximum := Dividend - 1;
  if Increment > Maximum then
    ThrowRangeError('roundingIncrement is too large for the unit');
  if Dividend mod Increment <> 0 then
    ThrowRangeError('roundingIncrement must divide the next larger unit evenly');
end;

function ToSecondsStringPrecisionRecord(const SmallestUnit: TUnitChoice; Precision: Integer): TSecondsPrecision;
const
  Powers: array[0..3] of Int64 = (1, 10, 100, 1000);
begin
  Result.Increment := 1;
  if SmallestUnit.Kind = ukUnit then
  begin
    Result.AUnit := SmallestUnit.Value;
    case SmallestUnit.Value of
      tuMinute: Result.Precision := PrecisionMinute;
      tuSecond: Result.Precision := 0;
      tuMillisecond: Result.Precision := 3;
      tuMicrosecond: Result.Precision := 6;
    else
      Result.Precision := 9;
    end;
    Exit;
  end;
  Result.Precision := Precision;
  case Precision of
    PrecisionAuto:
      Result.AUnit := tuNanosecond;
    0:
      Result.AUnit := tuSecond;
    1..3:
      begin
        Result.AUnit := tuMillisecond;
        Result.Increment := Powers[3 - Precision];
      end;
    4..6:
      begin
        Result.AUnit := tuMicrosecond;
        Result.Increment := Powers[6 - Precision];
      end;
  else
    begin
      Result.AUnit := tuNanosecond;
      Result.Increment := Powers[9 - Precision];
    end;
  end;
end;

function MaximumIncrementOf(AUnit: TTemporalUnit; out Maximum: Int64): Boolean;
begin
  Result := True;
  case AUnit of
    tuHour: Maximum := 24;
    tuMinute, tuSecond: Maximum := 60;
    tuMillisecond, tuMicrosecond, tuNanosecond: Maximum := 1000;
  else
    begin
      Maximum := 0;
      Result := False;
    end;
  end;
end;

function GetDifferenceSettings(R: TJsRealm; Operation: TDifferenceOperation; Options: TJsObject;
  Group: TUnitGroup; Disallowed: TTemporalUnits; FallbackSmallest, SmallestLargestDefault: TTemporalUnit):
  TDifferenceSettings;
var
  Largest, Smallest: TUnitChoice;
  Increment, Maximum: Int64;
  Mode: TRoundingMode;
  DefaultLargest: TTemporalUnit;
begin
  Largest := GetTemporalUnitValuedOption(R, Options, 'largestUnit');
  Increment := GetRoundingIncrementOption(R, Options);
  Mode := GetRoundingModeOption(R, Options, rmTrunc);
  Smallest := GetTemporalUnitValuedOption(R, Options, 'smallestUnit');
  ValidateTemporalUnitValue(Largest, Group, True);
  if Largest.Kind = ukUnset then
    Largest.Kind := ukAuto;
  if (Largest.Kind = ukUnit) and (Largest.Value in Disallowed) then
    ThrowRangeError('largestUnit ' + UnitSingular[Largest.Value] + ' is not allowed here');
  if Operation = doSince then
    Mode := NegateRoundingMode(Mode);
  ValidateTemporalUnitValue(Smallest, Group, False);
  if Smallest.Kind = ukUnset then
    Smallest := UnitChoice(FallbackSmallest);
  if Smallest.Value in Disallowed then
    ThrowRangeError('smallestUnit ' + UnitSingular[Smallest.Value] + ' is not allowed here');
  DefaultLargest := LargerUnit(SmallestLargestDefault, Smallest.Value);
  if Largest.Kind = ukAuto then
    Largest := UnitChoice(DefaultLargest);
  if LargerUnit(Largest.Value, Smallest.Value) <> Largest.Value then
    ThrowRangeError('largestUnit cannot be smaller than smallestUnit');
  if MaximumIncrementOf(Smallest.Value, Maximum) then
    ValidateTemporalRoundingIncrement(Increment, Maximum, False);
  Result.LargestUnit := Largest.Value;
  Result.SmallestUnit := Smallest.Value;
  Result.RoundingIncrement := Increment;
  Result.RoundingMode := Mode;
end;

end.
