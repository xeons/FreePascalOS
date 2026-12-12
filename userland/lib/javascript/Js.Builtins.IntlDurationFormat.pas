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
  Intl.DurationFormat (ECMA-402 13): a duration record (any object with
  years ... nanoseconds, a Temporal.Duration among them) as its units
  ("1 hr, 5 min") or as a clock ("1:05:07.25"), each unit's style
  (long, short, narrow, numeric, 2-digit, and fractional for the
  sub-second units after a numeric one) and display (auto hides zeros);
  the units formatted by Js.Intl.NumberFormatting as unit numbers, joined
  by the locale's unit list pattern. The sub-second amounts join the
  seconds exactly (decimal digits, not doubles).
}
unit Js.Builtins.IntlDurationFormat;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects;

type
  { Years to nanoseconds. }
  TDurationFields = array[0..9] of Double;
  { Temporal's ParseTemporalDurationString: the fields of an ISO 8601
    duration string; False when it threw (a RangeError). }
  TDurationStringParser = function(R: TJsRealm; const Text: string; out Fields: TDurationFields): Boolean;

var
  { Set by Temporal; without it a string is a RangeError. }
  DurationStringParser: TDurationStringParser = nil;

procedure InstallIntlDurationFormat(R: TJsRealm; Intl: TJsObject);
{ Temporal.Duration.prototype.toLocaleString: a duration's fields
  formatted as by new Intl.DurationFormat(Locales, Options). }
function FormatDurationLocaleString(R: TJsRealm; const Fields: TDurationFields; Locales, Options: TJsValue): TJsValue;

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
  Js.Intl.Decimals,
  Js.Intl.NumberFormatting,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.Objects,
  Js.Builtins.IntlListFormat;

type
  TDurationUnit = (duYears, duMonths, duWeeks, duDays, duHours, duMinutes, duSeconds, duMilliseconds,
    duMicroseconds, duNanoseconds);

  TDurationValues = array[TDurationUnit] of Double;

  TIntlDurationFormat = class(TIntlService)
  public
    NumberingSystem: string;
    Style: string;
    UnitStyles: array[TDurationUnit] of string;
    UnitDisplays: array[TDurationUnit] of string;
    { -1 when not given. }
    FractionalDigits: Integer;
  end;

const
  UnitNames: array[TDurationUnit] of string = ('years', 'months', 'weeks', 'days', 'hours', 'minutes', 'seconds',
    'milliseconds', 'microseconds', 'nanoseconds');
  SingularNames: array[TDurationUnit] of string = ('year', 'month', 'week', 'day', 'hour', 'minute', 'second',
    'millisecond', 'microsecond', 'nanosecond');
  { The fields of a duration record in the order ToDurationRecord reads
    them (alphabetical). }
  ReadOrder: array[0..9] of TDurationUnit = (duDays, duHours, duMicroseconds, duMilliseconds, duMinutes, duMonths,
    duNanoseconds, duSeconds, duWeeks, duYears);

{ GetDurationUnitOptions; False when it threw. }
function ReadUnitOptions(R: TJsRealm; Format: TIntlDurationFormat; Options: TJsObject; UnitKind: TDurationUnit;
  const PreviousStyle: string): Boolean;
var
  Style, Display, DisplayDefault, DigitalBase: string;
  Present: Boolean;
begin
  Result := False;
  if UnitKind <= duDays then
  begin
    if not ReadStringOption(R, Options, UnitNames[UnitKind], ['long', 'short', 'narrow'], Style, Present) then
      Exit;
    DigitalBase := 'short';
  end
  else if UnitKind <= duSeconds then
  begin
    if not ReadStringOption(R, Options, UnitNames[UnitKind], ['long', 'short', 'narrow', 'numeric', '2-digit'],
      Style, Present) then
      Exit;
    DigitalBase := 'numeric';
  end
  else
  begin
    if not ReadStringOption(R, Options, UnitNames[UnitKind], ['long', 'short', 'narrow', 'numeric'], Style,
      Present) then
      Exit;
    DigitalBase := 'numeric';
  end;
  DisplayDefault := 'always';
  if not Present then
  begin
    if Format.Style = 'digital' then
    begin
      if not (UnitKind in [duHours, duMinutes, duSeconds]) then
        DisplayDefault := 'auto';
      Style := DigitalBase;
    end
    else if (PreviousStyle = 'fractional') or (PreviousStyle = 'numeric') or (PreviousStyle = '2-digit') then
    begin
      if not (UnitKind in [duMinutes, duSeconds]) then
        DisplayDefault := 'auto';
      Style := 'numeric';
    end
    else
    begin
      DisplayDefault := 'auto';
      Style := Format.Style;
    end;
  end;
  if (Style = 'numeric') and (UnitKind in [duMilliseconds, duMicroseconds, duNanoseconds]) then
  begin
    Style := 'fractional';
    DisplayDefault := 'auto';
  end;
  if not GetStringOption(R, Options, UnitNames[UnitKind] + 'Display', ['auto', 'always'], DisplayDefault,
    Display) then
    Exit;
  if (Display = 'always') and (Style = 'fractional') then
  begin
    R.ThrowRangeError(UnitNames[UnitKind] + 'Display "always" cannot be used with a fractional style');
    Exit;
  end;
  if (PreviousStyle = 'fractional') and (Style <> 'fractional') then
  begin
    R.ThrowRangeError('Invalid style for ' + UnitNames[UnitKind]);
    Exit;
  end;
  if (PreviousStyle = 'numeric') or (PreviousStyle = '2-digit') then
  begin
    if (Style <> 'fractional') and (Style <> 'numeric') and (Style <> '2-digit') then
    begin
      R.ThrowRangeError('Invalid style for ' + UnitNames[UnitKind]);
      Exit;
    end;
    if UnitKind in [duMinutes, duSeconds] then
      Style := '2-digit';
  end;
  Format.UnitStyles[UnitKind] := Style;
  Format.UnitDisplays[UnitKind] := Display;
  Result := True;
end;

function InitializeDurationFormat(R: TJsRealm; Format: TIntlDurationFormat; Locales, OptionsValue: TJsValue): Boolean;
var
  Requested: TStringArray;
  Options: TJsObject;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  System, PreviousStyle: string;
  HasSystem: Boolean;
  UnitKind: TDurationUnit;
begin
  Result := False;
  if not CanonicalizeLocaleList(R, Locales, Requested) then
    Exit;
  if not GetOptionsObject(R, OptionsValue, Options) then
    Exit;
  if not ReadLocaleMatcher(R, Options) then
    Exit;
  if not ReadStringOption(R, Options, 'numberingSystem', [], System, HasSystem) then
    Exit;
  if HasSystem and not IsUnicodeType(System) then
  begin
    R.ThrowRangeError('Invalid numberingSystem: ' + System);
    Exit;
  end;
  Wanted := Default(TKeyValues);
  Wanted[rkNumberingSystem] := System;
  Resolved := ResolveLocale(Requested, Wanted, [rkNumberingSystem]);
  Format.Locale := Resolved.Locale;
  Format.DataLocale := Resolved.DataLocale;
  Format.NumberingSystem := Resolved.Values[rkNumberingSystem];
  if not GetStringOption(R, Options, 'style', ['long', 'short', 'narrow', 'digital'], 'short', Format.Style) then
    Exit;
  PreviousStyle := '';
  for UnitKind := Low(TDurationUnit) to High(TDurationUnit) do
  begin
    if not ReadUnitOptions(R, Format, Options, UnitKind, PreviousStyle) then
      Exit;
    if UnitKind >= duHours then
      PreviousStyle := Format.UnitStyles[UnitKind];
  end;
  Result := GetNumberOption(R, Options, 'fractionalDigits', 0, 9, -1, Format.FractionalDigits);
end;

function DurationFormatConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Format: TIntlDurationFormat;
  Mark: Integer;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor Intl.DurationFormat requires ''new'''));
  Format := TIntlDurationFormat(NewService(R, NewTarget, inIntlDurationFormatPrototype, TIntlDurationFormat));
  if Format = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not InitializeDurationFormat(R, Format, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1)) then
      Exit(JsException);
    Result := JsObjectValue(Format);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ Decimal digits }

{ (Built a digit at a time from the right: writing into a string made by
  StringOfChar in a downto loop miscompiles at -O2 with FPC 3.2.2.) }
function AddDigits(const First, Second: string): string;
var
  Index, Carry, Sum, Length_, DigitA, DigitB: Integer;
  Sums: string;
begin
  Length_ := Max(Length(First), Length(Second));
  Sums := '';
  Carry := 0;
  for Index := 0 to Length_ - 1 do
  begin
    DigitA := 0;
    DigitB := 0;
    if Index < Length(First) then
      DigitA := Ord(First[Length(First) - Index]) - Ord('0');
    if Index < Length(Second) then
      DigitB := Ord(Second[Length(Second) - Index]) - Ord('0');
    Sum := DigitA + DigitB + Carry;
    Sums := Chr(Ord('0') + Sum mod 10) + Sums;
    Carry := Sum div 10;
  end;
  if Carry > 0 then
    Sums := '1' + Sums;
  Result := Sums;
end;

function MultiplyDigits(const Digits: string; Factor: Integer): string;
var
  Index: Integer;
  Carry, Product: Int64;
  Products: string;
begin
  Products := '';
  Carry := 0;
  for Index := 0 to Length(Digits) - 1 do
  begin
    Product := Int64(Ord(Digits[Length(Digits) - Index]) - Ord('0')) * Factor + Carry;
    Products := Chr(Ord('0') + Product mod 10) + Products;
    Carry := Product div 10;
  end;
  while Carry > 0 do
  begin
    Products := Chr(Ord('0') + Carry mod 10) + Products;
    Carry := Carry div 10;
  end;
  Result := Products;
end;

{ The exact digits of the magnitude of an integral double. }
function IntegerDigitsOf(Value: Double): string;
var
  Mantissa: Extended;
  Exponent, Index: Integer;
begin
  Value := Abs(Value);
  if Value < 9.0E18 then
    Exit(IntToStr(Trunc(Value)));
  { Value = Mantissa * 2^Exponent with a 53-bit integral mantissa. }
  Frexp(Value, Mantissa, Exponent);
  Result := IntToStr(Trunc(Mantissa * 9007199254740992.0));
  for Index := 1 to Exponent - 53 do
    Result := MultiplyDigits(Result, 2);
end;

function CompareDigits(const First, Second: string): Integer;
var
  A, B: string;
begin
  A := First;
  B := Second;
  while (Length(A) > 1) and (A[1] = '0') do
    Delete(A, 1, 1);
  while (Length(B) > 1) and (B[1] = '0') do
    Delete(B, 1, 1);
  if Length(A) <> Length(B) then
    Exit(Sign(Length(A) - Length(B)));
  Result := Sign(CompareStr(A, B));
end;

{ The magnitude of the time units from days down, in nanoseconds. }
function TimeNanoseconds(const Values: TDurationValues; From: TDurationUnit): string;
const
  Factors: array[duDays..duNanoseconds] of Int64 = (86400000000000, 3600000000000, 60000000000, 1000000000,
    1000000, 1000, 1);
var
  UnitKind: TDurationUnit;
  Factor: Int64;
  Term, Total: string;
begin
  Total := '0';
  for UnitKind := From to duNanoseconds do
  begin
    Term := IntegerDigitsOf(Values[UnitKind]);
    Factor := Factors[UnitKind];
    while (Factor >= 1000) and (Factor mod 1000 = 0) do
    begin
      Term := Term + '000';
      Factor := Factor div 1000;
    end;
    Total := AddDigits(Total, MultiplyDigits(Term, Factor));
  end;
  Result := Total;
end;

{ Duration records }

function DurationSign(const Values: TDurationValues): Integer;
var
  UnitKind: TDurationUnit;
begin
  for UnitKind := Low(TDurationUnit) to High(TDurationUnit) do
    if Values[UnitKind] < 0 then
      Exit(-1)
    else if Values[UnitKind] > 0 then
      Exit(1);
  Result := 0;
end;

function IsValidDuration(const Values: TDurationValues): Boolean;
const
  { 2^53 seconds in nanoseconds. }
  Limit = '9007199254740992000000000';
var
  UnitKind: TDurationUnit;
  Direction: Integer;
begin
  Direction := DurationSign(Values);
  for UnitKind := Low(TDurationUnit) to High(TDurationUnit) do
  begin
    if IsInfinite(Values[UnitKind]) or IsNaN(Values[UnitKind]) then
      Exit(False);
    if ((Values[UnitKind] < 0) and (Direction > 0)) or ((Values[UnitKind] > 0) and (Direction < 0)) then
      Exit(False);
  end;
  for UnitKind := duYears to duWeeks do
    if Abs(Values[UnitKind]) >= 4294967296.0 then
      Exit(False);
  Result := CompareDigits(TimeNanoseconds(Values, duDays), Limit) < 0;
end;

{ ToDurationRecord; False when it threw. }
function ToDurationRecord(R: TJsRealm; Input: TJsValue; out Values: TDurationValues): Boolean;
var
  Index: Integer;
  Field: TJsValue;
  Number: Double;
  Any: Boolean;
  Fields: TDurationFields;
  UnitKind: TDurationUnit;
begin
  Result := False;
  Values := Default(TDurationValues);
  if not JsIsObject(Input) then
  begin
    if JsIsString(Input) and Assigned(DurationStringParser) then
    begin
      if not DurationStringParser(R, ValueText(R, Input), Fields) then
        Exit;
      for UnitKind := Low(TDurationUnit) to High(TDurationUnit) do
        Values[UnitKind] := Fields[Ord(UnitKind)];
      Exit(True);
    end;
    if JsIsString(Input) then
      R.ThrowRangeError('Invalid duration string')
    else
      R.ThrowTypeError('Duration must be an object');
    Exit;
  end;
  Any := False;
  for Index := 0 to High(ReadOrder) do
  begin
    Field := JsAsObject(Input).GetValue(R, R.Intern(UnitNames[ReadOrder[Index]]));
    if Field = JsException then
      Exit;
    if Field = JsUndefined then
      Continue;
    Any := True;
    if not ToDouble(R, Field, Number) then
      Exit;
    if IsNaN(Number) or IsInfinite(Number) or (Frac(Number) <> 0) then
    begin
      R.ThrowRangeError('Duration field ' + UnitNames[ReadOrder[Index]] + ' must be an integer');
      Exit;
    end;
    { Mathematical values: -0 is 0. }
    if Number = 0 then
      Number := 0;
    Values[ReadOrder[Index]] := Number;
  end;
  if not Any then
  begin
    R.ThrowTypeError('Duration must have at least one unit');
    Exit;
  end;
  if not IsValidDuration(Values) then
  begin
    R.ThrowRangeError('Invalid duration');
    Exit;
  end;
  Result := True;
end;

{ Formatting }

{ A unit's amount with the fractional units after it: seconds and their
  sub-second units in one decimal. }
function FractionalValue(const Values: TDurationValues; UnitKind: TDurationUnit; Negative: Boolean): TDecimal;
var
  Digits: string;
  Scale: Integer;
begin
  Digits := TimeNanoseconds(Values, UnitKind);
  case UnitKind of
    duSeconds: Scale := 9;
    duMilliseconds: Scale := 6;
  else
    Scale := 3;
  end;
  if Negative then
    Digits := '-' + Digits;
  Result := ScaleDecimal(DecimalFromString(Digits), -Scale);
end;

{ PartitionDurationFormatPattern. }
function DurationParts(Format: TIntlDurationFormat; const Values: TDurationValues): TIntlParts;
var
  Elements: TIntlPartsList;
  UnitKind: TDurationUnit;
  Settings: TNumberFormatSettings;
  Value: TDecimal;
  Style, Display, ListStyle: string;
  NumberParts: TIntlParts;
  Done, SignShown, NeedSeparator, DisplayRequired, Negative: Boolean;
  Index: Integer;
begin
  Elements := nil;
  SignShown := False;
  NeedSeparator := False;
  Negative := DurationSign(Values) < 0;
  for UnitKind := Low(TDurationUnit) to High(TDurationUnit) do
  begin
    Style := Format.UnitStyles[UnitKind];
    Display := Format.UnitDisplays[UnitKind];
    DefaultNumberSettings(Settings, Format.DataLocale);
    Settings.NumberingSystem := Format.NumberingSystem;
    Value := DecimalFromDouble(Values[UnitKind]);
    Done := False;
    if (UnitKind in [duSeconds, duMilliseconds, duMicroseconds]) and
      (Format.UnitStyles[Succ(UnitKind)] = 'fractional') then
    begin
      Value := FractionalValue(Values, UnitKind, Negative);
      if Format.FractionalDigits >= 0 then
      begin
        Settings.Digits.MinimumFractionDigits := Format.FractionalDigits;
        Settings.Digits.MaximumFractionDigits := Format.FractionalDigits;
      end
      else
      begin
        Settings.Digits.MinimumFractionDigits := 0;
        Settings.Digits.MaximumFractionDigits := 9;
      end;
      Settings.Digits.RoundingMode := rmTrunc;
      Done := True;
    end;
    { Zero numeric minutes show between the hours and the seconds. }
    DisplayRequired := False;
    if (UnitKind = duMinutes) and NeedSeparator then
      DisplayRequired := (Format.UnitDisplays[duSeconds] = 'always') or (Values[duSeconds] <> 0) or
        (Values[duMilliseconds] <> 0) or (Values[duMicroseconds] <> 0) or (Values[duNanoseconds] <> 0);
    if not DecimalIsZero(Value) or (Display <> 'auto') or DisplayRequired then
    begin
      if not SignShown then
      begin
        SignShown := True;
        if DecimalIsZero(Value) and Negative then
          Value.Negative := True;
      end
      else
        Settings.SignDisplay := 'never';
      if Style = '2-digit' then
        Settings.Digits.MinimumIntegerDigits := 2;
      if (Style <> 'numeric') and (Style <> '2-digit') then
      begin
        Settings.Style := 'unit';
        Settings.UnitName := SingularNames[UnitKind];
        Settings.UnitDisplay := Style;
      end
      else
        Settings.UseGrouping := 'false';
      NumberParts := FormatNumberToParts(Settings, Value);
      for Index := 0 to High(NumberParts) do
        NumberParts[Index].UnitName := SingularNames[UnitKind];
      if NeedSeparator then
      begin
        AddPart(Elements[High(Elements)], 'literal', NumberSymbol(Format.DataLocale, Format.NumberingSystem, 'tsep'));
        AppendParts(Elements[High(Elements)], NumberParts);
      end
      else
      begin
        if (Style = '2-digit') or (Style = 'numeric') then
          NeedSeparator := True;
        SetLength(Elements, Length(Elements) + 1);
        Elements[High(Elements)] := NumberParts;
      end;
    end;
    if Done then
      Break;
  end;
  ListStyle := Format.Style;
  if ListStyle = 'digital' then
    ListStyle := 'short';
  Result := JoinListParts(Format.DataLocale, 'unit', ListStyle, Elements);
end;

{ format (Magic 0) and formatToParts (1). }
function DurationFormatFormat(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Values: TDurationValues;
  Parts: TIntlParts;
begin
  if not ThisService(R, This, TIntlDurationFormat, 'Intl.DurationFormat.prototype.format', Service) then
    Exit(JsException);
  if not ToDurationRecord(R, Arg(Args, ArgCount, 0), Values) then
    Exit(JsException);
  Parts := DurationParts(TIntlDurationFormat(Service), Values);
  if Callee.Magic = 0 then
    Result := R.NewString(PartsText(Parts))
  else
    Result := PartsArray(R, Parts);
end;

function DurationFormatResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Format: TIntlDurationFormat;
  Options: TJsObject;
  UnitKind: TDurationUnit;
  Style: string;
begin
  if not ThisService(R, This, TIntlDurationFormat, 'Intl.DurationFormat.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Format := TIntlDurationFormat(Service);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Format.Locale);
  PutOption(R, Options, 'numberingSystem', Format.NumberingSystem);
  PutOption(R, Options, 'style', Format.Style);
  for UnitKind := Low(TDurationUnit) to High(TDurationUnit) do
  begin
    Style := Format.UnitStyles[UnitKind];
    if Style = 'fractional' then
      Style := 'numeric';
    PutOption(R, Options, UnitNames[UnitKind], Style);
    PutOption(R, Options, UnitNames[UnitKind] + 'Display', Format.UnitDisplays[UnitKind]);
  end;
  if Format.FractionalDigits >= 0 then
    PutNumberOption(R, Options, 'fractionalDigits', Format.FractionalDigits);
  Result := JsObjectValue(Options);
end;

function DurationFormatSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

function FormatDurationLocaleString(R: TJsRealm; const Fields: TDurationFields; Locales, Options: TJsValue): TJsValue;
var
  Format: TIntlDurationFormat;
  Values: TDurationValues;
  UnitKind: TDurationUnit;
  Mark: Integer;
begin
  Format := TIntlDurationFormat(R.NewObjectOfClass(TIntlDurationFormat,
    R.Intrinsics[inIntlDurationFormatPrototype], ocObject));
  Format.BoundFunction := JsUndefined;
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not InitializeDurationFormat(R, Format, Locales, Options) then
      Exit(JsException);
    for UnitKind := Low(TDurationUnit) to High(TDurationUnit) do
      Values[UnitKind] := Fields[Ord(UnitKind)];
    Result := R.NewString(PartsText(DurationParts(Format, Values)));
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

procedure InstallIntlDurationFormat(R: TJsRealm; Intl: TJsObject);
var
  Prototype: TJsObject;
  Constructor_: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlDurationFormatPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'DurationFormat', @DurationFormatConstructor, 0, Prototype);
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @DurationFormatSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.DurationFormat'),
    PropertyConfigurable);
  DefineMethod(R, Prototype, 'format', @DurationFormatFormat, 1, 0);
  DefineMethod(R, Prototype, 'formatToParts', @DurationFormatFormat, 1, 1);
  DefineMethod(R, Prototype, 'resolvedOptions', @DurationFormatResolvedOptions, 0);
end;

end.
