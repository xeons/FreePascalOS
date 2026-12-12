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
  The options of the number formatters read from JavaScript:
  InitializeNumberFormat (locale, numbering system, the unit options,
  notation, the digit options, grouping, sign display), the digit options
  alone (SetNumberFormatDigitOptions, which PluralRules shares), the
  resolvedOptions of either, and ToIntlMathematicalValue.
}
unit Js.Intl.NumberOptions;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects,
  Js.Intl.Decimals,
  Js.Intl.NumberFormatting;

{ SetNumberFormatDigitOptions. }
function ReadDigitOptions(R: TJsRealm; Options: TJsObject; MinimumFractionDefault, MaximumFractionDefault: Integer;
  const Notation: string; out Digits: TNumberDigitOptions): Boolean;
{ InitializeNumberFormat from the constructor's arguments: Locale is the
  resolved locale. }
function ReadNumberFormat(R: TJsRealm; Locales, OptionsValue: TJsValue; out Settings: TNumberFormatSettings;
  out Locale: string): Boolean;
{ The digit options' properties of resolvedOptions. }
procedure PutDigitOptions(R: TJsRealm; Target: TJsObject; const Digits: TNumberDigitOptions);
procedure PutRoundingOptions(R: TJsRealm; Target: TJsObject; const Digits: TNumberDigitOptions);
{ ToIntlMathematicalValue; False when it threw. }
function IntlMathematicalValue(R: TJsRealm; Value: TJsValue; out Number: TDecimal): Boolean;
function IsWellFormedUnitIdentifier(const UnitName: string): Boolean;
function IsWellFormedCurrencyCode(const Code: string): Boolean;

implementation

uses
  SysUtils,
  Js.Strings,
  Js.BigIntegers,
  Js.Conversions,
  Js.Operations,
  Js.Intl.Tables,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.Objects,
  Js.IntlData.Values;

function IsWellFormedCurrencyCode(const Code: string): Boolean;
var
  Index: Integer;
begin
  if Length(Code) <> 3 then
    Exit(False);
  for Index := 1 to 3 do
    if not (Code[Index] in ['a'..'z', 'A'..'Z']) then
      Exit(False);
  Result := True;
end;

function IsSanctionedUnit(const Name: string): Boolean;
begin
  Result := TableHolds(SupportedUnits, Name);
end;

function IsWellFormedUnitIdentifier(const UnitName: string): Boolean;
var
  Split: Integer;
begin
  if IsSanctionedUnit(UnitName) then
    Exit(True);
  Split := Pos('-per-', UnitName);
  if Split = 0 then
    Exit(False);
  Result := IsSanctionedUnit(Copy(UnitName, 1, Split - 1)) and IsSanctionedUnit(Copy(UnitName, Split + 5, MaxInt));
end;

function ReadDigitOptions(R: TJsRealm; Options: TJsObject; MinimumFractionDefault, MaximumFractionDefault: Integer;
  const Notation: string; out Digits: TNumberDigitOptions): Boolean;
const
  Increments: array[0..14] of Integer = (1, 2, 5, 10, 20, 25, 50, 100, 200, 250, 500, 1000, 2000, 2500, 5000);
var
  MinimumFraction, MaximumFraction, MinimumSignificant, MaximumSignificant: TJsValue;
  Increment, Index, Value, MinimumValue, MaximumValue: Integer;
  ModeText, Priority, TrailingZeros: string;
  Valid, HasSignificant, HasFraction, NeedSignificant, NeedFraction: Boolean;
  Mode: TRoundingMode;
begin
  Result := False;
  DefaultDigitOptions(Digits, MinimumFractionDefault, MaximumFractionDefault);
  if not GetNumberOption(R, Options, 'minimumIntegerDigits', 1, 21, 1, Digits.MinimumIntegerDigits) then
    Exit;
  MinimumFraction := OptionValue(R, Options, 'minimumFractionDigits');
  if MinimumFraction = JsException then
    Exit;
  MaximumFraction := OptionValue(R, Options, 'maximumFractionDigits');
  if MaximumFraction = JsException then
    Exit;
  MinimumSignificant := OptionValue(R, Options, 'minimumSignificantDigits');
  if MinimumSignificant = JsException then
    Exit;
  MaximumSignificant := OptionValue(R, Options, 'maximumSignificantDigits');
  if MaximumSignificant = JsException then
    Exit;
  if not GetNumberOption(R, Options, 'roundingIncrement', 1, 5000, 1, Increment) then
    Exit;
  Valid := False;
  for Index := 0 to High(Increments) do
    if Increments[Index] = Increment then
      Valid := True;
  if not Valid then
  begin
    R.ThrowRangeError('roundingIncrement value is out of range.');
    Exit;
  end;
  if not GetStringOption(R, Options, 'roundingMode', ['ceil', 'floor', 'expand', 'trunc', 'halfCeil', 'halfFloor',
    'halfExpand', 'halfTrunc', 'halfEven'], 'halfExpand', ModeText) then
    Exit;
  if not GetStringOption(R, Options, 'roundingPriority', ['auto', 'morePrecision', 'lessPrecision'], 'auto',
    Priority) then
    Exit;
  if not GetStringOption(R, Options, 'trailingZeroDisplay', ['auto', 'stripIfInteger'], 'auto', TrailingZeros) then
    Exit;
  if Increment <> 1 then
    MaximumFractionDefault := MinimumFractionDefault;
  Digits.RoundingIncrement := Increment;
  for Mode := Low(TRoundingMode) to High(TRoundingMode) do
    if RoundingModeNames[Mode] = ModeText then
      Digits.RoundingMode := Mode;
  Digits.TrailingZeroDisplay := TrailingZeros;
  HasSignificant := (MinimumSignificant <> JsUndefined) or (MaximumSignificant <> JsUndefined);
  HasFraction := (MinimumFraction <> JsUndefined) or (MaximumFraction <> JsUndefined);
  NeedSignificant := True;
  NeedFraction := True;
  if Priority = 'auto' then
  begin
    NeedSignificant := HasSignificant;
    if NeedSignificant or (not HasFraction and (Notation = 'compact')) then
      NeedFraction := False;
  end;
  if NeedSignificant then
  begin
    if HasSignificant then
    begin
      if not DefaultNumberOption(R, MinimumSignificant, 'minimumSignificantDigits', 1, 21, 1, Value) then
        Exit;
      Digits.MinimumSignificantDigits := Value;
      if not DefaultNumberOption(R, MaximumSignificant, 'maximumSignificantDigits', Value, 21, 21, Value) then
        Exit;
      Digits.MaximumSignificantDigits := Value;
    end
    else
    begin
      Digits.MinimumSignificantDigits := 1;
      Digits.MaximumSignificantDigits := 21;
    end;
  end;
  if NeedFraction then
  begin
    if HasFraction then
    begin
      if not DefaultNumberOption(R, MinimumFraction, 'minimumFractionDigits', 0, 100, -1, MinimumValue) then
        Exit;
      if not DefaultNumberOption(R, MaximumFraction, 'maximumFractionDigits', 0, 100, -1, MaximumValue) then
        Exit;
      if MinimumValue < 0 then
      begin
        if MinimumFractionDefault < MaximumValue then
          MinimumValue := MinimumFractionDefault
        else
          MinimumValue := MaximumValue;
      end
      else if MaximumValue < 0 then
      begin
        if MaximumFractionDefault > MinimumValue then
          MaximumValue := MaximumFractionDefault
        else
          MaximumValue := MinimumValue;
      end
      else if MinimumValue > MaximumValue then
      begin
        R.ThrowRangeError('maximumFractionDigits value is out of range.');
        Exit;
      end;
      Digits.MinimumFractionDigits := MinimumValue;
      Digits.MaximumFractionDigits := MaximumValue;
    end
    else
    begin
      Digits.MinimumFractionDigits := MinimumFractionDefault;
      Digits.MaximumFractionDigits := MaximumFractionDefault;
    end;
  end;
  if not NeedSignificant and not NeedFraction then
  begin
    Digits.MinimumFractionDigits := 0;
    Digits.MaximumFractionDigits := 0;
    Digits.MinimumSignificantDigits := 1;
    Digits.MaximumSignificantDigits := 2;
    Digits.RoundingType := rtMorePrecision;
    Digits.ComputedRoundingPriority := 'morePrecision';
  end
  else if Priority = 'auto' then
  begin
    if NeedSignificant then
      Digits.RoundingType := rtSignificantDigits
    else
      Digits.RoundingType := rtFractionDigits;
    Digits.ComputedRoundingPriority := 'auto';
  end
  else
  begin
    if Priority = 'morePrecision' then
      Digits.RoundingType := rtMorePrecision
    else
      Digits.RoundingType := rtLessPrecision;
    Digits.ComputedRoundingPriority := Priority;
  end;
  if Increment <> 1 then
  begin
    if Digits.RoundingType <> rtFractionDigits then
    begin
      R.ThrowTypeError('roundingIncrement is only allowed with fraction digit rounding');
      Exit;
    end;
    if Digits.MaximumFractionDigits <> Digits.MinimumFractionDigits then
    begin
      R.ThrowRangeError('maximumFractionDigits must equal minimumFractionDigits with a rounding increment');
      Exit;
    end;
  end;
  Result := True;
end;

function ReadNumberFormat(R: TJsRealm; Locales, OptionsValue: TJsValue; out Settings: TNumberFormatSettings;
  out Locale: string): Boolean;
var
  Requested: TStringArray;
  Options: TJsObject;
  System, Style, Currency, CurrencyDisplay, CurrencySign, UnitName, UnitDisplay, Notation: string;
  HasSystem, HasCurrency, HasUnit: Boolean;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  MinimumDefault, MaximumDefault: Integer;
  GroupingDefault: string;
begin
  Result := False;
  Locale := '';
  DefaultNumberSettings(Settings, 'root');
  if not CanonicalizeLocaleList(R, Locales, Requested) then
    Exit;
  if not CoerceOptionsToObject(R, OptionsValue, Options) then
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
  Locale := Resolved.Locale;
  Settings.DataLocale := Resolved.DataLocale;
  Settings.NumberingSystem := Resolved.Values[rkNumberingSystem];
  { SetNumberFormatUnitOptions. }
  if not GetStringOption(R, Options, 'style', ['decimal', 'percent', 'currency', 'unit'], 'decimal', Style) then
    Exit;
  if not ReadStringOption(R, Options, 'currency', [], Currency, HasCurrency) then
    Exit;
  if not HasCurrency then
  begin
    if Style = 'currency' then
    begin
      R.ThrowTypeError('Currency code is required with currency style.');
      Exit;
    end;
  end
  else if not IsWellFormedCurrencyCode(Currency) then
  begin
    R.ThrowRangeError('Invalid currency code : ' + Currency);
    Exit;
  end;
  if not GetStringOption(R, Options, 'currencyDisplay', ['code', 'symbol', 'narrowSymbol', 'name'], 'symbol',
    CurrencyDisplay) then
    Exit;
  if not GetStringOption(R, Options, 'currencySign', ['standard', 'accounting'], 'standard', CurrencySign) then
    Exit;
  if not ReadStringOption(R, Options, 'unit', [], UnitName, HasUnit) then
    Exit;
  if not HasUnit then
  begin
    if Style = 'unit' then
    begin
      R.ThrowTypeError('Unit is required with unit style.');
      Exit;
    end;
  end
  else if not IsWellFormedUnitIdentifier(UnitName) then
  begin
    R.ThrowRangeError('Invalid unit argument for Intl.NumberFormat() ''' + UnitName + '''');
    Exit;
  end;
  if not GetStringOption(R, Options, 'unitDisplay', ['short', 'narrow', 'long'], 'short', UnitDisplay) then
    Exit;
  Settings.Style := Style;
  if Style = 'currency' then
  begin
    Settings.Currency := UpperCase(Currency);
    Settings.CurrencyDisplay := CurrencyDisplay;
    Settings.CurrencySign := CurrencySign;
  end;
  if Style = 'unit' then
  begin
    Settings.UnitName := UnitName;
    Settings.UnitDisplay := UnitDisplay;
  end;
  if not GetStringOption(R, Options, 'notation', ['standard', 'scientific', 'engineering', 'compact'], 'standard',
    Notation) then
    Exit;
  Settings.Notation := Notation;
  if (Style = 'currency') and (Notation = 'standard') then
  begin
    MinimumDefault := Js.Intl.NumberFormatting.CurrencyDigits(Settings.Currency);
    MaximumDefault := MinimumDefault;
  end
  else
  begin
    MinimumDefault := 0;
    if Style = 'percent' then
      MaximumDefault := 0
    else
      MaximumDefault := 3;
  end;
  if not ReadDigitOptions(R, Options, MinimumDefault, MaximumDefault, Notation, Settings.Digits) then
    Exit;
  if not GetStringOption(R, Options, 'compactDisplay', ['short', 'long'], 'short', Settings.CompactDisplay) then
    Exit;
  if Notation = 'compact' then
    Settings.UseGrouping := 'min2'
  else
    Settings.UseGrouping := 'auto';
  GroupingDefault := Settings.UseGrouping;
  if not GetBooleanOrStringOption(R, Options, 'useGrouping', ['min2', 'auto', 'always'], 'always', 'false',
    GroupingDefault, Settings.UseGrouping) then
    Exit;
  if not GetStringOption(R, Options, 'signDisplay', ['auto', 'never', 'always', 'exceptZero', 'negative'], 'auto',
    Settings.SignDisplay) then
    Exit;
  Result := True;
end;

procedure PutDigitOptions(R: TJsRealm; Target: TJsObject; const Digits: TNumberDigitOptions);
begin
  PutNumberOption(R, Target, 'minimumIntegerDigits', Digits.MinimumIntegerDigits);
  if Digits.RoundingType <> rtSignificantDigits then
  begin
    PutNumberOption(R, Target, 'minimumFractionDigits', Digits.MinimumFractionDigits);
    PutNumberOption(R, Target, 'maximumFractionDigits', Digits.MaximumFractionDigits);
  end;
  if Digits.RoundingType <> rtFractionDigits then
  begin
    PutNumberOption(R, Target, 'minimumSignificantDigits', Digits.MinimumSignificantDigits);
    PutNumberOption(R, Target, 'maximumSignificantDigits', Digits.MaximumSignificantDigits);
  end;
end;

procedure PutRoundingOptions(R: TJsRealm; Target: TJsObject; const Digits: TNumberDigitOptions);
begin
  PutNumberOption(R, Target, 'roundingIncrement', Digits.RoundingIncrement);
  PutOption(R, Target, 'roundingMode', RoundingModeNames[Digits.RoundingMode]);
  PutOption(R, Target, 'roundingPriority', Digits.ComputedRoundingPriority);
  PutOption(R, Target, 'trailingZeroDisplay', Digits.TrailingZeroDisplay);
end;

function IntlMathematicalValue(R: TJsRealm; Value: TJsValue; out Number: TDecimal): Boolean;
var
  Primitive: TJsValue;
  Text: string;
begin
  Number := Default(TDecimal);
  Primitive := ToPrimitive(R, Value, ptNumber);
  if Primitive = JsException then
    Exit(False);
  if JsIsBigInt(Primitive) then
  begin
    Number := DecimalFromIntegerText(BigIntToText(TJsBigInt(JsAsCell(Primitive)), 10));
    Exit(True);
  end;
  if JsIsString(Primitive) then
  begin
    Text := ValueText(R, Primitive);
    Number := DecimalFromString(Text);
    Exit(True);
  end;
  Primitive := ToNumber(R, Primitive);
  if Primitive = JsException then
    Exit(False);
  Number := DecimalFromDouble(JsNumberValue(Primitive));
  Result := True;
end;

end.
