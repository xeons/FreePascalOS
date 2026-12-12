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
  Intl.PluralRules (ECMA-402 17): the cardinal and ordinal rules of
  CLDR for the locale, of a number rounded as NumberFormat rounds it (in
  the notation asked for), select, selectRange and resolvedOptions.
}
unit Js.Builtins.IntlPluralRules;

{$mode objfpc}{$H+}

interface

uses
  Js.Objects;

procedure InstallIntlPluralRules(R: TJsRealm; Intl: TJsObject);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Intl.Decimals,
  Js.Intl.NumberFormatting,
  Js.Intl.NumberOptions,
  Js.Intl.PluralRules,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.Objects;

type
  TIntlPluralRules = class(TIntlService)
  public
    PluralType: string;
    Settings: TNumberFormatSettings;
  end;

function PluralRulesConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Rules: TIntlPluralRules;
  Requested: TStringArray;
  Options: TJsObject;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  Mark: Integer;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor Intl.PluralRules requires ''new'''));
  Rules := TIntlPluralRules(NewService(R, NewTarget, inIntlPluralRulesPrototype, TIntlPluralRules));
  if Rules = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Rules));
  try
    if not CanonicalizeLocaleList(R, Arg(Args, ArgCount, 0), Requested) then
      Exit(JsException);
    if not CoerceOptionsToObject(R, Arg(Args, ArgCount, 1), Options) then
      Exit(JsException);
    if not ReadLocaleMatcher(R, Options) then
      Exit(JsException);
    Wanted := Default(TKeyValues);
    Resolved := ResolveLocale(Requested, Wanted, []);
    Rules.Locale := Resolved.Locale;
    Rules.DataLocale := Resolved.DataLocale;
    DefaultNumberSettings(Rules.Settings, Resolved.DataLocale);
    if not GetStringOption(R, Options, 'type', ['cardinal', 'ordinal'], 'cardinal', Rules.PluralType) then
      Exit(JsException);
    if not GetStringOption(R, Options, 'notation', ['standard', 'scientific', 'engineering', 'compact'],
      'standard', Rules.Settings.Notation) then
      Exit(JsException);
    if not GetStringOption(R, Options, 'compactDisplay', ['short', 'long'], 'short',
      Rules.Settings.CompactDisplay) then
      Exit(JsException);
    if not ReadDigitOptions(R, Options, 0, 3, Rules.Settings.Notation, Rules.Settings.Digits) then
      Exit(JsException);
    Rules.Settings.UseGrouping := 'false';
    Result := JsObjectValue(Rules);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ ResolvePlural. }
function PluralOf(Rules: TIntlPluralRules; Value: Double): string;
var
  Formatted: TFormattedNumber;
begin
  if IsNaNDouble(Value) or not IsFiniteDouble(Value) then
    Exit('other');
  Formatted := FormatNumber(Rules.Settings, DecimalFromDouble(Abs(Value)));
  Result := PluralCategory(Rules.DataLocale, Rules.PluralType = 'ordinal',
    PluralOperandsOf(Formatted.Raw.IntegerDigits, Formatted.Raw.FractionDigits, Formatted.Exponent));
end;

function PluralRulesSelect(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Number: Double;
begin
  if not ThisService(R, This, TIntlPluralRules, 'Intl.PluralRules.prototype.select', Service) then
    Exit(JsException);
  if not ToDouble(R, Arg(Args, ArgCount, 0), Number) then
    Exit(JsException);
  Result := R.NewString(PluralOf(TIntlPluralRules(Service), Number));
end;

function PluralRulesSelectRange(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Rules: TIntlPluralRules;
  First, Second: Double;
begin
  if not ThisService(R, This, TIntlPluralRules, 'Intl.PluralRules.prototype.selectRange', Service) then
    Exit(JsException);
  Rules := TIntlPluralRules(Service);
  if (Arg(Args, ArgCount, 0) = JsUndefined) or (Arg(Args, ArgCount, 1) = JsUndefined) then
    Exit(R.ThrowTypeError('start and end are required'));
  if not ToDouble(R, Arg(Args, ArgCount, 0), First) then
    Exit(JsException);
  if not ToDouble(R, Arg(Args, ArgCount, 1), Second) then
    Exit(JsException);
  if IsNaNDouble(First) or IsNaNDouble(Second) then
    Exit(R.ThrowRangeError('A range cannot have NaN as an end'));
  Result := R.NewString(PluralRangeCategory(Rules.DataLocale, PluralOf(Rules, First), PluralOf(Rules, Second)));
end;

function PluralRulesResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Rules: TIntlPluralRules;
  Options: TJsObject;
  Categories: TStringArray;
  List: TJsArray;
  Index: Integer;
begin
  if not ThisService(R, This, TIntlPluralRules, 'Intl.PluralRules.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Rules := TIntlPluralRules(Service);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Rules.Locale);
  PutOption(R, Options, 'type', Rules.PluralType);
  PutOption(R, Options, 'notation', Rules.Settings.Notation);
  if Rules.Settings.Notation = 'compact' then
    PutOption(R, Options, 'compactDisplay', Rules.Settings.CompactDisplay);
  PutDigitOptions(R, Options, Rules.Settings.Digits);
  Categories := PluralCategories(Rules.DataLocale, Rules.PluralType = 'ordinal');
  List := R.NewArray(0);
  for Index := 0 to High(Categories) do
    List.CreateDataProperty(R, JsInteger(Index), R.NewString(Categories[Index]));
  Options.CreateDataProperty(R, R.Intern('pluralCategories'), JsObjectValue(List));
  PutRoundingOptions(R, Options, Rules.Settings.Digits);
  Result := JsObjectValue(Options);
end;

function PluralRulesSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

procedure InstallIntlPluralRules(R: TJsRealm; Intl: TJsObject);
var
  Prototype: TJsObject;
  Constructor_: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlPluralRulesPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'PluralRules', @PluralRulesConstructor, 0, Prototype);
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @PluralRulesSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.PluralRules'),
    PropertyConfigurable);
  DefineMethod(R, Prototype, 'select', @PluralRulesSelect, 1);
  DefineMethod(R, Prototype, 'selectRange', @PluralRulesSelectRange, 2);
  DefineMethod(R, Prototype, 'resolvedOptions', @PluralRulesResolvedOptions, 0);
end;

end.
