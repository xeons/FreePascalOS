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
  Intl.NumberFormat (ECMA-402 15): the constructor (with the legacy
  behaviour of a call on a NumberFormat instance), format, formatToParts,
  formatRange, formatRangeToParts and resolvedOptions, and the
  toLocaleString of Number and BigInt.
}
unit Js.Builtins.IntlNumberFormat;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects,
  Js.Intl.Decimals,
  Js.Intl.NumberFormatting,
  Js.Intl.Objects;

type
  TIntlNumberFormat = class(TIntlService)
  public
    Settings: TNumberFormatSettings;
  end;

{ Installs Intl.NumberFormat; FallbackSymbol is the realm's
  [[FallbackSymbol]]. }
procedure InstallIntlNumberFormat(R: TJsRealm; Intl: TJsObject; FallbackSymbol: TJsValue);
{ Number.prototype.toLocaleString and BigInt's: Value a Number or BigInt. }
function NumberToLocaleString(R: TJsRealm; Value: TJsValue; Locales, Options: TJsValue): TJsValue;

implementation

uses
  SysUtils,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.NumberOptions;

function NumberFormatConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Format: TIntlNumberFormat;
  Target: TJsValue;
  Mark: Integer;
  Locale: string;
begin
  Target := NewTarget;
  if Target = JsUndefined then
    Target := JsObjectValue(Callee);
  Format := TIntlNumberFormat(NewService(R, Target, inIntlNumberFormatPrototype, TIntlNumberFormat));
  if Format = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not ReadNumberFormat(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1), Format.Settings, Locale) then
      Exit(JsException);
    Format.Locale := Locale;
    Format.DataLocale := Format.Settings.DataLocale;
    Result := ChainLegacyService(R, This, NewTarget, JsObjectValue(Callee), Callee.Data2, Format);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function FormatOf(Service: TIntlService): TIntlNumberFormat; inline;
begin
  Result := TIntlNumberFormat(Service);
end;

{ The bound format function: Data is the NumberFormat. }
function BoundFormat(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Value: TDecimal;
begin
  if not IntlMathematicalValue(R, Arg(Args, ArgCount, 0), Value) then
    Exit(JsException);
  Result := R.NewString(FormatNumberToText(TIntlNumberFormat(JsAsObject(Callee.Data)).Settings, Value));
end;

{ get format: Data is %NumberFormat%, Data2 the fallback symbol. }
function NumberFormatFormatGetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Bound: TJsNativeFunction;
begin
  if not UnwrapService(R, This, Callee.Data, Callee.Data2, TIntlNumberFormat, 'Intl.NumberFormat.prototype.format',
    Service) then
    Exit(JsException);
  if Service.BoundFunction = JsUndefined then
  begin
    Bound := NewNativeFunction(R, '', @BoundFormat, 1);
    Bound.Data := JsObjectValue(Service);
    Service.BoundFunction := JsObjectValue(Bound);
  end;
  Result := Service.BoundFunction;
end;

function NumberFormatToParts(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Value: TDecimal;
begin
  if not ThisService(R, This, TIntlNumberFormat, 'Intl.NumberFormat.prototype.formatToParts', Service) then
    Exit(JsException);
  if not IntlMathematicalValue(R, Arg(Args, ArgCount, 0), Value) then
    Exit(JsException);
  Result := PartsArray(R, FormatNumberToParts(FormatOf(Service).Settings, Value));
end;

{ formatRange (Magic 0) and formatRangeToParts (1). }
function NumberFormatRange(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  First, Second: TDecimal;
  Parts: TIntlParts;
begin
  if not ThisService(R, This, TIntlNumberFormat, 'Intl.NumberFormat.prototype.formatRange', Service) then
    Exit(JsException);
  if (Arg(Args, ArgCount, 0) = JsUndefined) or (Arg(Args, ArgCount, 1) = JsUndefined) then
    Exit(R.ThrowTypeError('start and end are required'));
  if not IntlMathematicalValue(R, Arg(Args, ArgCount, 0), First) then
    Exit(JsException);
  if not IntlMathematicalValue(R, Arg(Args, ArgCount, 1), Second) then
    Exit(JsException);
  if (First.Kind = dkNaN) or (Second.Kind = dkNaN) then
    Exit(R.ThrowRangeError('A range cannot have NaN as an end'));
  Parts := FormatNumberRangeToParts(FormatOf(Service).Settings, First, Second);
  if Callee.Magic = 0 then
    Result := R.NewString(PartsText(Parts))
  else
    Result := PartsArray(R, Parts);
end;

function NumberFormatResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Settings: TNumberFormatSettings;
  Options: TJsObject;
begin
  if not UnwrapService(R, This, Callee.Data, Callee.Data2, TIntlNumberFormat,
    'Intl.NumberFormat.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Settings := FormatOf(Service).Settings;
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Service.Locale);
  PutOption(R, Options, 'numberingSystem', Settings.NumberingSystem);
  PutOption(R, Options, 'style', Settings.Style);
  if Settings.Style = 'currency' then
  begin
    PutOption(R, Options, 'currency', Settings.Currency);
    PutOption(R, Options, 'currencyDisplay', Settings.CurrencyDisplay);
    PutOption(R, Options, 'currencySign', Settings.CurrencySign);
  end;
  if Settings.Style = 'unit' then
  begin
    PutOption(R, Options, 'unit', Settings.UnitName);
    PutOption(R, Options, 'unitDisplay', Settings.UnitDisplay);
  end;
  PutDigitOptions(R, Options, Settings.Digits);
  if Settings.UseGrouping = 'false' then
    PutBooleanOption(R, Options, 'useGrouping', False)
  else
    PutOption(R, Options, 'useGrouping', Settings.UseGrouping);
  PutOption(R, Options, 'notation', Settings.Notation);
  if Settings.Notation = 'compact' then
    PutOption(R, Options, 'compactDisplay', Settings.CompactDisplay);
  PutOption(R, Options, 'signDisplay', Settings.SignDisplay);
  PutRoundingOptions(R, Options, Settings.Digits);
  Result := JsObjectValue(Options);
end;

function NumberFormatSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

function NumberToLocaleString(R: TJsRealm; Value: TJsValue; Locales, Options: TJsValue): TJsValue;
var
  Settings: TNumberFormatSettings;
  Locale: string;
  Number: TDecimal;
begin
  if not ReadNumberFormat(R, Locales, Options, Settings, Locale) then
    Exit(JsException);
  if not IntlMathematicalValue(R, Value, Number) then
    Exit(JsException);
  Result := R.NewString(FormatNumberToText(Settings, Number));
end;

procedure InstallIntlNumberFormat(R: TJsRealm; Intl: TJsObject; FallbackSymbol: TJsValue);
var
  Prototype: TJsObject;
  Constructor_, Getter, Method: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlNumberFormatPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'NumberFormat', @NumberFormatConstructor, 0, Prototype);
  Constructor_.Data2 := FallbackSymbol;
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @NumberFormatSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.NumberFormat'),
    PropertyConfigurable);
  Getter := NewNativeFunction(R, 'get format', @NumberFormatFormatGetter, 0);
  Getter.Data := JsObjectValue(Constructor_);
  Getter.Data2 := FallbackSymbol;
  Prototype.DefineAccessor(R, R.Intern('format'), JsObjectValue(Getter), JsUndefined, PropertyConfigurable);
  DefineMethod(R, Prototype, 'formatToParts', @NumberFormatToParts, 1);
  DefineMethod(R, Prototype, 'formatRange', @NumberFormatRange, 2, 0);
  DefineMethod(R, Prototype, 'formatRangeToParts', @NumberFormatRange, 2, 1);
  Method := NewNativeFunction(R, 'resolvedOptions', @NumberFormatResolvedOptions, 0);
  Method.Data := JsObjectValue(Constructor_);
  Method.Data2 := FallbackSymbol;
  Prototype.DefineData(R, R.Intern('resolvedOptions'), JsObjectValue(Method), PropertyHidden);
end;

end.
