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
  The Temporal objects and the bridge between their Pascal algorithms
  and the engine.

  Each Temporal type is a TJsObject subclass holding its internal slots
  as Pascal records; the brand checks are class checks. The algorithms
  raise ETemporalError for the errors the specification throws, and
  ETemporalPending when script code they called threw; TemporalEntry,
  the one native callback all Temporal functions share, turns both
  into the engine's exception protocol. A function's handler rides in
  its TJsNativeFunction.HostData.

  Values held across calls into script code are kept as Pascal records,
  never as engine objects, so a collection run by that code cannot take
  them away.
}
unit Js.Builtins.Temporal.Objects;

{$mode objfpc}{$H+}
{$R-}{$Q-}

interface

uses
  SysUtils,
  Js.Values,
  Js.Objects,
  Js.Functions,
  Js.Builtins.Temporal.Numbers,
  Js.Builtins.Temporal.Records,
  Js.Builtins.Temporal.TimeZones,
  Js.Builtins.Temporal.Calendars,
  Js.Builtins.Temporal.Durations;

type
  TTemporalInstant = class(TJsObject)
  public
    EpochNanoseconds: TTemporalInteger;
  end;

  TTemporalPlainDate = class(TJsObject)
  public
    Date: TIsoDate;
    Calendar: string;
  end;

  TTemporalPlainTime = class(TJsObject)
  public
    Time: TTimeRecord;
  end;

  TTemporalPlainDateTime = class(TJsObject)
  public
    DateTime: TIsoDateTime;
    Calendar: string;
  end;

  TTemporalPlainYearMonth = class(TJsObject)
  public
    Date: TIsoDate;
    Calendar: string;
  end;

  TTemporalPlainMonthDay = class(TJsObject)
  public
    Date: TIsoDate;
    Calendar: string;
  end;

  TTemporalZonedDateTime = class(TJsObject)
  public
    EpochNanoseconds: TTemporalInteger;
    TimeZone: TTimeZone;
    Calendar: string;
  end;

  TTemporalDuration = class(TJsObject)
  public
    Fields: TDurationFields;
  end;

  TTemporalHandler = function(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
    const NewTarget: TJsValue): TJsValue;
  { A getter of one of several properties, told apart by Selector. }
  TTemporalPropertyHandler = function(R: TJsRealm; const This: TJsValue; Selector: Integer): TJsValue;

{ Built-in functions running a handler. }
procedure DefineTemporalMethod(R: TJsRealm; Target: TJsObject; const Name: string; Handler: TTemporalHandler;
  Length: Integer);
procedure DefineTemporalGetter(R: TJsRealm; Target: TJsObject; const Name: string; Handler: TTemporalHandler);
procedure DefineTemporalPropertyGetter(R: TJsRealm; Target: TJsObject; const Name: string;
  Handler: TTemporalPropertyHandler; Selector: Integer);
function DefineTemporalConstructor(R: TJsRealm; Target: TJsObject; const Name: string; Handler: TTemporalHandler;
  Length: Integer; Prototype: TJsObject): TJsNativeFunction;
procedure DefineToStringTag(R: TJsRealm; Target: TJsObject; const Tag: string);

{ The engine protocol }

{ Raises ETemporalPending when Value is the exception marker. }
procedure CheckPending(Value: TJsValue); inline;
function GetField(R: TJsRealm; Target: TJsObject; const Name: string): TJsValue;
{ ToString as Pascal (UTF-8) text. }
function ValueToText(R: TJsRealm; Value: TJsValue): string;
function JsText(R: TJsRealm; Value: TJsValue): string;
{ RequireString: a TypeError unless Value is a string. }
function RequireText(R: TJsRealm; Value: TJsValue; const What: string): string;
function ToNumberValue(R: TJsRealm; Value: TJsValue): Double;
function ToIntegerWithTruncation(R: TJsRealm; Value: TJsValue; const Name: string): Double;
function ToIntegerIfIntegral(R: TJsRealm; Value: TJsValue; const Name: string): Double;
function ToPositiveIntegerWithTruncation(R: TJsRealm; Value: TJsValue; const Name: string): Double;
function TextValue(R: TJsRealm; const Text: string): TJsValue;
function BigIntFromWide(R: TJsRealm; const Value: TTemporalInteger): TJsValue;
{ The BigInt's value; False when it is too large for 128 bits. }
function WideFromBigInt(Value: TJsValue; out Wide: TTemporalInteger): Boolean;
function NumberValue(Value: Double): TJsValue;

{ valueOf of every Temporal prototype: a TypeError. }
function TemporalValueOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;

{ Brand checks }

function IsInstant(Value: TJsValue): Boolean; inline;
function IsPlainDate(Value: TJsValue): Boolean; inline;
function IsPlainTime(Value: TJsValue): Boolean; inline;
function IsPlainDateTime(Value: TJsValue): Boolean; inline;
function IsPlainYearMonth(Value: TJsValue): Boolean; inline;
function IsPlainMonthDay(Value: TJsValue): Boolean; inline;
function IsZonedDateTime(Value: TJsValue): Boolean; inline;
function IsDuration(Value: TJsValue): Boolean; inline;
{ The object of This or a TypeError. }
function ThisInstant(This: TJsValue; const Method: string): TTemporalInstant;
function ThisPlainDate(This: TJsValue; const Method: string): TTemporalPlainDate;
function ThisPlainTime(This: TJsValue; const Method: string): TTemporalPlainTime;
function ThisPlainDateTime(This: TJsValue; const Method: string): TTemporalPlainDateTime;
function ThisPlainYearMonth(This: TJsValue; const Method: string): TTemporalPlainYearMonth;
function ThisPlainMonthDay(This: TJsValue; const Method: string): TTemporalPlainMonthDay;
function ThisZonedDateTime(This: TJsValue; const Method: string): TTemporalZonedDateTime;
function ThisDuration(This: TJsValue; const Method: string): TTemporalDuration;
{ Whether the object has any of the Temporal internal slots the with()
  methods refuse (a calendar or time zone). }
function HasCalendarOrTimeZoneSlot(Value: TJsValue): Boolean;

{ Creation: the range checks, then the prototype from NewTarget
  (JsUndefined: the intrinsic one). }
function CreateInstant(R: TJsRealm; const EpochNanoseconds: TTemporalInteger;
  const NewTarget: TJsValue): TJsValue; overload;
function CreateInstant(R: TJsRealm; const EpochNanoseconds: TTemporalInteger): TJsValue; overload;
function CreatePlainDate(R: TJsRealm; const Date: TIsoDate; const Calendar: string;
  const NewTarget: TJsValue): TJsValue; overload;
function CreatePlainDate(R: TJsRealm; const Date: TIsoDate; const Calendar: string): TJsValue; overload;
function CreatePlainTime(R: TJsRealm; const Time: TTimeRecord; const NewTarget: TJsValue): TJsValue; overload;
function CreatePlainTime(R: TJsRealm; const Time: TTimeRecord): TJsValue; overload;
function CreatePlainDateTime(R: TJsRealm; const DateTime: TIsoDateTime; const Calendar: string;
  const NewTarget: TJsValue): TJsValue; overload;
function CreatePlainDateTime(R: TJsRealm; const DateTime: TIsoDateTime; const Calendar: string): TJsValue; overload;
function CreatePlainYearMonth(R: TJsRealm; const Date: TIsoDate; const Calendar: string;
  const NewTarget: TJsValue): TJsValue; overload;
function CreatePlainYearMonth(R: TJsRealm; const Date: TIsoDate; const Calendar: string): TJsValue; overload;
function CreatePlainMonthDay(R: TJsRealm; const Date: TIsoDate; const Calendar: string;
  const NewTarget: TJsValue): TJsValue; overload;
function CreatePlainMonthDay(R: TJsRealm; const Date: TIsoDate; const Calendar: string): TJsValue; overload;
function CreateZonedDateTime(R: TJsRealm; const EpochNanoseconds: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; const NewTarget: TJsValue): TJsValue; overload;
function CreateZonedDateTime(R: TJsRealm; const EpochNanoseconds: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string): TJsValue; overload;
function CreateDuration(R: TJsRealm; const Fields: TDurationFields; const NewTarget: TJsValue): TJsValue; overload;
function CreateDuration(R: TJsRealm; const Fields: TDurationFields): TJsValue; overload;

implementation

uses
  Math,
  Js.Strings,
  Js.Runtime,
  Js.Symbols,
  Js.Shapes,
  Js.Conversions,
  Js.Operations,
  Js.BigIntegers;

{ Entry }

function TemporalEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  try
    Result := TTemporalHandler(Callee.HostData)(R, This, Args, ArgCount, NewTarget);
  except
    on E: ETemporalPending do
      Result := JsException;
    on E: ETemporalError do
      Result := R.ThrowError(E.Kind, E.Message);
  end;
end;

function TemporalPropertyEntry(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  try
    Result := TTemporalPropertyHandler(Callee.HostData)(R, This, Callee.Magic);
  except
    on E: ETemporalPending do
      Result := JsException;
    on E: ETemporalError do
      Result := R.ThrowError(E.Kind, E.Message);
  end;
end;

procedure DefineTemporalMethod(R: TJsRealm; Target: TJsObject; const Name: string; Handler: TTemporalHandler;
  Length: Integer);
var
  Key: TJsValue;
  Function_: TJsNativeFunction;
begin
  Key := R.Intern(Name);
  Function_ := NewNativeFunctionWithKey(R, Key, @TemporalEntry, Length);
  Function_.HostData := Pointer(Handler);
  Target.DefineData(R, Key, JsObjectValue(Function_), PropertyHidden);
end;

procedure DefineTemporalGetter(R: TJsRealm; Target: TJsObject; const Name: string; Handler: TTemporalHandler);
var
  Getter: TJsNativeFunction;
begin
  Getter := NewNativeFunction(R, 'get ' + Name, @TemporalEntry, 0);
  Getter.HostData := Pointer(Handler);
  Target.DefineAccessor(R, R.Intern(Name), JsObjectValue(Getter), JsUndefined, PropertyConfigurable);
end;

procedure DefineTemporalPropertyGetter(R: TJsRealm; Target: TJsObject; const Name: string;
  Handler: TTemporalPropertyHandler; Selector: Integer);
var
  Getter: TJsNativeFunction;
begin
  Getter := NewNativeFunction(R, 'get ' + Name, @TemporalPropertyEntry, 0);
  Getter.HostData := Pointer(Handler);
  Getter.Magic := Selector;
  Target.DefineAccessor(R, R.Intern(Name), JsObjectValue(Getter), JsUndefined, PropertyConfigurable);
end;

function DefineTemporalConstructor(R: TJsRealm; Target: TJsObject; const Name: string; Handler: TTemporalHandler;
  Length: Integer; Prototype: TJsObject): TJsNativeFunction;
begin
  Result := DefineConstructor(R, Target, Name, @TemporalEntry, Length, Prototype);
  Result.HostData := Pointer(Handler);
end;

procedure DefineToStringTag(R: TJsRealm; Target: TJsObject; const Tag: string);
begin
  Target.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString(Tag), PropertyConfigurable);
end;

{ The engine protocol }

procedure CheckPending(Value: TJsValue);
begin
  if Value = JsException then
    raise ETemporalPending.Create('');
end;

function GetField(R: TJsRealm; Target: TJsObject; const Name: string): TJsValue;
begin
  Result := Target.Get(R, R.Intern(Name), JsObjectValue(Target));
  CheckPending(Result);
end;

function JsText(R: TJsRealm; Value: TJsValue): string;
begin
  Result := StringToUtf8(R.Heap, JsAsString(Value));
end;

function ValueToText(R: TJsRealm; Value: TJsValue): string;
var
  Text: TJsString;
begin
  Text := ToJsString(R, Value);
  if Text = nil then
    raise ETemporalPending.Create('');
  Result := StringToUtf8(R.Heap, Text);
end;

function RequireText(R: TJsRealm; Value: TJsValue; const What: string): string;
begin
  if not JsIsString(Value) then
    ThrowTypeError(What + ' must be a string');
  Result := JsText(R, Value);
end;

function ToNumberValue(R: TJsRealm; Value: TJsValue): Double;
begin
  if not ToDouble(R, Value, Result) then
    raise ETemporalPending.Create('');
end;

function ToIntegerWithTruncation(R: TJsRealm; Value: TJsValue; const Name: string): Double;
begin
  Result := ToNumberValue(R, Value);
  if IsNan(Result) or IsInfinite(Result) then
    ThrowRangeError(Name + ' must be a finite number');
  Result := Int(Result) + 0;
end;

function ToIntegerIfIntegral(R: TJsRealm; Value: TJsValue; const Name: string): Double;
begin
  Result := ToNumberValue(R, Value);
  if IsNan(Result) or IsInfinite(Result) then
    ThrowRangeError(Name + ' must be a finite number');
  if Int(Result) <> Result then
    ThrowRangeError(Name + ' must be an integer');
  Result := Result + 0;
end;

function ToPositiveIntegerWithTruncation(R: TJsRealm; Value: TJsValue; const Name: string): Double;
begin
  Result := ToIntegerWithTruncation(R, Value, Name);
  if Result <= 0 then
    ThrowRangeError(Name + ' must be positive');
end;

function TextValue(R: TJsRealm; const Text: string): TJsValue;
begin
  Result := R.NewString(Text);
end;

function NumberValue(Value: Double): TJsValue;
begin
  if (Value = Int(Value)) and (Abs(Value) < 1073741824) then
    Result := JsInteger(Trunc(Value))
  else
    Result := JsNumber(Value);
end;

function BigIntFromWide(R: TJsRealm; const Value: TTemporalInteger): TJsValue;
var
  Magnitude: TTemporalInteger;
  Digits: TJsDigits;
begin
  Magnitude := WideAbs(Value);
  Digits := nil;
  SetLength(Digits, 4);
  Digits[0] := LongWord(Magnitude.Low);
  Digits[1] := LongWord(Magnitude.Low shr 32);
  Digits[2] := LongWord(QWord(Magnitude.High));
  Digits[3] := LongWord(QWord(Magnitude.High) shr 32);
  Result := JsCellValue(JsBigIntBase, NewBigInt(R.Heap, WideSign(Value) < 0, Digits));
end;

function WideFromBigInt(Value: TJsValue; out Wide: TTemporalInteger): Boolean;
var
  Big: TJsBigInt;
  Index: Integer;
begin
  Big := TJsBigInt(JsAsCell(Value));
  Wide := WideInteger(0);
  for Index := 4 to High(Big.Digits) do
    if Big.Digits[Index] <> 0 then
      Exit(False);
  if Length(Big.Digits) > 0 then
    Wide.Low := Big.Digits[0];
  if Length(Big.Digits) > 1 then
    Wide.Low := Wide.Low or (QWord(Big.Digits[1]) shl 32);
  if Length(Big.Digits) > 2 then
    Wide.High := Int64(Big.Digits[2]);
  if Length(Big.Digits) > 3 then
  begin
    if Big.Digits[3] >= $80000000 then
      Exit(False);
    Wide.High := Wide.High or Int64(QWord(Big.Digits[3]) shl 32);
  end;
  if Big.Negative then
    Wide := -Wide;
  Result := True;
end;

function TemporalValueOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  const NewTarget: TJsValue): TJsValue;
begin
  ThrowTypeError('Temporal objects cannot be converted with valueOf; use compare() or equals()');
  Result := JsUndefined;
end;

{ Brand checks }

function ObjectOf(Value: TJsValue): TJsObject; inline;
begin
  if JsIsObject(Value) then
    Result := JsAsObject(Value)
  else
    Result := nil;
end;

function IsInstant(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalInstant;
end;

function IsPlainDate(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalPlainDate;
end;

function IsPlainTime(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalPlainTime;
end;

function IsPlainDateTime(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalPlainDateTime;
end;

function IsPlainYearMonth(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalPlainYearMonth;
end;

function IsPlainMonthDay(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalPlainMonthDay;
end;

function IsZonedDateTime(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalZonedDateTime;
end;

function IsDuration(Value: TJsValue): Boolean;
begin
  Result := ObjectOf(Value) is TTemporalDuration;
end;

procedure WrongReceiver(const Method: string);
begin
  ThrowTypeError(Method + ' called on an incompatible receiver');
end;

function ThisInstant(This: TJsValue; const Method: string): TTemporalInstant;
begin
  if not IsInstant(This) then
    WrongReceiver('Temporal.Instant.prototype.' + Method);
  Result := TTemporalInstant(JsAsObject(This));
end;

function ThisPlainDate(This: TJsValue; const Method: string): TTemporalPlainDate;
begin
  if not IsPlainDate(This) then
    WrongReceiver('Temporal.PlainDate.prototype.' + Method);
  Result := TTemporalPlainDate(JsAsObject(This));
end;

function ThisPlainTime(This: TJsValue; const Method: string): TTemporalPlainTime;
begin
  if not IsPlainTime(This) then
    WrongReceiver('Temporal.PlainTime.prototype.' + Method);
  Result := TTemporalPlainTime(JsAsObject(This));
end;

function ThisPlainDateTime(This: TJsValue; const Method: string): TTemporalPlainDateTime;
begin
  if not IsPlainDateTime(This) then
    WrongReceiver('Temporal.PlainDateTime.prototype.' + Method);
  Result := TTemporalPlainDateTime(JsAsObject(This));
end;

function ThisPlainYearMonth(This: TJsValue; const Method: string): TTemporalPlainYearMonth;
begin
  if not IsPlainYearMonth(This) then
    WrongReceiver('Temporal.PlainYearMonth.prototype.' + Method);
  Result := TTemporalPlainYearMonth(JsAsObject(This));
end;

function ThisPlainMonthDay(This: TJsValue; const Method: string): TTemporalPlainMonthDay;
begin
  if not IsPlainMonthDay(This) then
    WrongReceiver('Temporal.PlainMonthDay.prototype.' + Method);
  Result := TTemporalPlainMonthDay(JsAsObject(This));
end;

function ThisZonedDateTime(This: TJsValue; const Method: string): TTemporalZonedDateTime;
begin
  if not IsZonedDateTime(This) then
    WrongReceiver('Temporal.ZonedDateTime.prototype.' + Method);
  Result := TTemporalZonedDateTime(JsAsObject(This));
end;

function ThisDuration(This: TJsValue; const Method: string): TTemporalDuration;
begin
  if not IsDuration(This) then
    WrongReceiver('Temporal.Duration.prototype.' + Method);
  Result := TTemporalDuration(JsAsObject(This));
end;

function HasCalendarOrTimeZoneSlot(Value: TJsValue): Boolean;
var
  Target: TJsObject;
begin
  Target := ObjectOf(Value);
  Result := (Target is TTemporalPlainDate) or (Target is TTemporalPlainDateTime) or
    (Target is TTemporalPlainYearMonth) or (Target is TTemporalPlainMonthDay) or (Target is TTemporalZonedDateTime);
end;

{ Creation }

function PrototypeFor(R: TJsRealm; const NewTarget: TJsValue; Fallback: TJsIntrinsic): TJsObject;
begin
  if NewTarget = JsUndefined then
    Exit(R.Intrinsics[Fallback]);
  Result := PrototypeFromConstructor(R, NewTarget, Fallback);
  if Result = nil then
    raise ETemporalPending.Create('');
end;

function CreateInstant(R: TJsRealm; const EpochNanoseconds: TTemporalInteger; const NewTarget: TJsValue): TJsValue;
var
  Instant: TTemporalInstant;
  Prototype: TJsObject;
begin
  CheckEpochNanoseconds(EpochNanoseconds);
  Prototype := PrototypeFor(R, NewTarget, inTemporalInstantPrototype);
  Instant := TTemporalInstant(R.NewObjectOfClass(TTemporalInstant, Prototype, ocObject));
  Instant.EpochNanoseconds := EpochNanoseconds;
  Result := JsObjectValue(Instant);
end;

function CreateInstant(R: TJsRealm; const EpochNanoseconds: TTemporalInteger): TJsValue;
begin
  Result := CreateInstant(R, EpochNanoseconds, JsUndefined);
end;

function CreatePlainDate(R: TJsRealm; const Date: TIsoDate; const Calendar: string;
  const NewTarget: TJsValue): TJsValue;
var
  Created: TTemporalPlainDate;
  Prototype: TJsObject;
begin
  CheckISODateLimits(Date);
  Prototype := PrototypeFor(R, NewTarget, inTemporalPlainDatePrototype);
  Created := TTemporalPlainDate(R.NewObjectOfClass(TTemporalPlainDate, Prototype, ocObject));
  Created.Date := Date;
  Created.Calendar := Calendar;
  Result := JsObjectValue(Created);
end;

function CreatePlainDate(R: TJsRealm; const Date: TIsoDate; const Calendar: string): TJsValue;
begin
  Result := CreatePlainDate(R, Date, Calendar, JsUndefined);
end;

function CreatePlainTime(R: TJsRealm; const Time: TTimeRecord; const NewTarget: TJsValue): TJsValue;
var
  Created: TTemporalPlainTime;
  Prototype: TJsObject;
begin
  Prototype := PrototypeFor(R, NewTarget, inTemporalPlainTimePrototype);
  Created := TTemporalPlainTime(R.NewObjectOfClass(TTemporalPlainTime, Prototype, ocObject));
  Created.Time := Time;
  Created.Time.Days := 0;
  Result := JsObjectValue(Created);
end;

function CreatePlainTime(R: TJsRealm; const Time: TTimeRecord): TJsValue;
begin
  Result := CreatePlainTime(R, Time, JsUndefined);
end;

function CreatePlainDateTime(R: TJsRealm; const DateTime: TIsoDateTime; const Calendar: string;
  const NewTarget: TJsValue): TJsValue;
var
  Created: TTemporalPlainDateTime;
  Prototype: TJsObject;
begin
  CheckISODateTimeLimits(DateTime);
  Prototype := PrototypeFor(R, NewTarget, inTemporalPlainDateTimePrototype);
  Created := TTemporalPlainDateTime(R.NewObjectOfClass(TTemporalPlainDateTime, Prototype, ocObject));
  Created.DateTime := DateTime;
  Created.DateTime.Time.Days := 0;
  Created.Calendar := Calendar;
  Result := JsObjectValue(Created);
end;

function CreatePlainDateTime(R: TJsRealm; const DateTime: TIsoDateTime; const Calendar: string): TJsValue;
begin
  Result := CreatePlainDateTime(R, DateTime, Calendar, JsUndefined);
end;

function CreatePlainYearMonth(R: TJsRealm; const Date: TIsoDate; const Calendar: string;
  const NewTarget: TJsValue): TJsValue;
var
  Created: TTemporalPlainYearMonth;
  Prototype: TJsObject;
begin
  CheckISOYearMonthLimits(Date);
  Prototype := PrototypeFor(R, NewTarget, inTemporalPlainYearMonthPrototype);
  Created := TTemporalPlainYearMonth(R.NewObjectOfClass(TTemporalPlainYearMonth, Prototype, ocObject));
  Created.Date := Date;
  Created.Calendar := Calendar;
  Result := JsObjectValue(Created);
end;

function CreatePlainYearMonth(R: TJsRealm; const Date: TIsoDate; const Calendar: string): TJsValue;
begin
  Result := CreatePlainYearMonth(R, Date, Calendar, JsUndefined);
end;

function CreatePlainMonthDay(R: TJsRealm; const Date: TIsoDate; const Calendar: string;
  const NewTarget: TJsValue): TJsValue;
var
  Created: TTemporalPlainMonthDay;
  Prototype: TJsObject;
begin
  CheckISODateLimits(Date);
  Prototype := PrototypeFor(R, NewTarget, inTemporalPlainMonthDayPrototype);
  Created := TTemporalPlainMonthDay(R.NewObjectOfClass(TTemporalPlainMonthDay, Prototype, ocObject));
  Created.Date := Date;
  Created.Calendar := Calendar;
  Result := JsObjectValue(Created);
end;

function CreatePlainMonthDay(R: TJsRealm; const Date: TIsoDate; const Calendar: string): TJsValue;
begin
  Result := CreatePlainMonthDay(R, Date, Calendar, JsUndefined);
end;

function CreateZonedDateTime(R: TJsRealm; const EpochNanoseconds: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string; const NewTarget: TJsValue): TJsValue;
var
  Created: TTemporalZonedDateTime;
  Prototype: TJsObject;
begin
  CheckEpochNanoseconds(EpochNanoseconds);
  Prototype := PrototypeFor(R, NewTarget, inTemporalZonedDateTimePrototype);
  Created := TTemporalZonedDateTime(R.NewObjectOfClass(TTemporalZonedDateTime, Prototype, ocObject));
  Created.EpochNanoseconds := EpochNanoseconds;
  Created.TimeZone := TimeZone;
  Created.Calendar := Calendar;
  Result := JsObjectValue(Created);
end;

function CreateZonedDateTime(R: TJsRealm; const EpochNanoseconds: TTemporalInteger; const TimeZone: TTimeZone;
  const Calendar: string): TJsValue;
begin
  Result := CreateZonedDateTime(R, EpochNanoseconds, TimeZone, Calendar, JsUndefined);
end;

function CreateDuration(R: TJsRealm; const Fields: TDurationFields; const NewTarget: TJsValue): TJsValue;
var
  Created: TTemporalDuration;
  Prototype: TJsObject;
begin
  RejectDuration(Fields);
  Prototype := PrototypeFor(R, NewTarget, inTemporalDurationPrototype);
  Created := TTemporalDuration(R.NewObjectOfClass(TTemporalDuration, Prototype, ocObject));
  Created.Fields := Fields;
  Result := JsObjectValue(Created);
end;

function CreateDuration(R: TJsRealm; const Fields: TDurationFields): TJsValue;
begin
  Result := CreateDuration(R, Fields, JsUndefined);
end;

end.
