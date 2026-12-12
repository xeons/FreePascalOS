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
  Intl.RelativeTimeFormat (ECMA-402 17): "in 3 days", "yesterday" from
  CLDR's relative time patterns (r.<unit>.<width>: -1, 0 and 1 for the
  numeric "auto" names, f.<category> and p.<category> for the future and
  past patterns), the number formatted by Js.Intl.NumberFormatting with
  the locale's numbering system; format, formatToParts (the number's
  parts carry the unit) and resolvedOptions.
}
unit Js.Builtins.IntlRelativeTimeFormat;

{$mode objfpc}{$H+}

interface

uses
  Js.Objects;

procedure InstallIntlRelativeTimeFormat(R: TJsRealm; Intl: TJsObject);

implementation

uses
  SysUtils,
  Math,
  Js.Values,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Intl.Decimals,
  Js.Intl.LocaleData,
  Js.Intl.NumberFormatting,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.Objects;

type
  TIntlRelativeTimeFormat = class(TIntlService)
  public
    Style, Numeric: string;
    Number: TNumberFormatSettings;
  end;

function RelativeTimeFormatConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Format: TIntlRelativeTimeFormat;
  Requested: TStringArray;
  Options: TJsObject;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  System: string;
  HasSystem: Boolean;
  Mark: Integer;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor Intl.RelativeTimeFormat requires ''new'''));
  Format := TIntlRelativeTimeFormat(NewService(R, NewTarget, inIntlRelativeTimeFormatPrototype,
    TIntlRelativeTimeFormat));
  if Format = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not CanonicalizeLocaleList(R, Arg(Args, ArgCount, 0), Requested) then
      Exit(JsException);
    if not CoerceOptionsToObject(R, Arg(Args, ArgCount, 1), Options) then
      Exit(JsException);
    if not ReadLocaleMatcher(R, Options) then
      Exit(JsException);
    if not ReadStringOption(R, Options, 'numberingSystem', [], System, HasSystem) then
      Exit(JsException);
    if HasSystem and not IsUnicodeType(System) then
      Exit(R.ThrowRangeError('Invalid numberingSystem: ' + System));
    Wanted := Default(TKeyValues);
    Wanted[rkNumberingSystem] := System;
    Resolved := ResolveLocale(Requested, Wanted, [rkNumberingSystem]);
    Format.Locale := Resolved.Locale;
    Format.DataLocale := Resolved.DataLocale;
    DefaultNumberSettings(Format.Number, Resolved.DataLocale);
    Format.Number.NumberingSystem := Resolved.Values[rkNumberingSystem];
    if not GetStringOption(R, Options, 'style', ['long', 'short', 'narrow'], 'long', Format.Style) then
      Exit(JsException);
    if not GetStringOption(R, Options, 'numeric', ['always', 'auto'], 'always', Format.Numeric) then
      Exit(JsException);
    Result := JsObjectValue(Format);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ SingularRelativeTimeUnit: '' for none. }
function SingularUnit(const Name: string): string;
begin
  case Name of
    'second', 'seconds': Result := 'second';
    'minute', 'minutes': Result := 'minute';
    'hour', 'hours': Result := 'hour';
    'day', 'days': Result := 'day';
    'week', 'weeks': Result := 'week';
    'month', 'months': Result := 'month';
    'quarter', 'quarters': Result := 'quarter';
    'year', 'years': Result := 'year';
  else
    Result := '';
  end;
end;

{ A relative time pattern of the style, the wider styles' when the
  locale has none. }
function RelativeText(Format: TIntlRelativeTimeFormat; const UnitName, Path: string; out Text: string): Boolean;
begin
  Result := True;
  if (Format.Style = 'narrow') and FindLocaleText(Format.DataLocale, 'r.' + UnitName + '.n.' + Path, Text) then
    Exit;
  if (Format.Style <> 'long') and FindLocaleText(Format.DataLocale, 'r.' + UnitName + '.s.' + Path, Text) then
    Exit;
  Result := FindLocaleText(Format.DataLocale, 'r.' + UnitName + '.l.' + Path, Text);
end;

{ PartitionRelativeTimePattern; False when it threw. }
function RelativeTimeParts(R: TJsRealm; Format: TIntlRelativeTimeFormat; ValueArgument, UnitArgument: TJsValue;
  out Parts: TIntlParts): Boolean;
var
  Value: Double;
  UnitValue: TJsValue;
  UnitName, Text, Pattern, Category, Direction: string;
  Formatted: TFormattedNumber;
  NumberParts: TIntlParts;
  Index, Position: Integer;
begin
  Result := False;
  Parts := nil;
  if not ToDouble(R, ValueArgument, Value) then
    Exit;
  UnitValue := ToStringValue(R, UnitArgument);
  if UnitValue = JsException then
    Exit;
  UnitName := SingularUnit(ValueText(R, UnitValue));
  if UnitName = '' then
  begin
    R.ThrowRangeError('Invalid unit argument: ' + ValueText(R, UnitValue));
    Exit;
  end;
  if IsNaN(Value) or IsInfinite(Value) then
  begin
    R.ThrowRangeError('Invalid value: must be finite');
    Exit;
  end;
  if Format.Numeric = 'auto' then
  begin
    if Value = 0 then
      Text := '0'
    else if Value = 1 then
      Text := '1'
    else if Value = -1 then
      Text := '-1'
    else
      Text := '';
    if (Text <> '') and RelativeText(Format, UnitName, Text, Pattern) then
    begin
      AddPart(Parts, 'literal', Pattern);
      Exit(True);
    end;
  end;
  { -0 is in the past. }
  if (Value < 0) or ((Value = 0) and (PInt64(@Value)^ < 0)) then
  begin
    Direction := 'p';
    Value := -Value;
  end
  else
    Direction := 'f';
  Formatted := FormatNumber(Format.Number, DecimalFromDouble(Value));
  Category := FormattedPluralCategory(Format.Number, Formatted);
  if not RelativeText(Format, UnitName, Direction + '.' + Category, Pattern) and
    not RelativeText(Format, UnitName, Direction + '.other', Pattern) then
    Pattern := '{0}';
  NumberParts := FormattedNumberParts(Formatted);
  for Index := 0 to High(NumberParts) do
    NumberParts[Index].UnitName := UnitName;
  Position := Pos('{0}', Pattern);
  AddPart(Parts, 'literal', Copy(Pattern, 1, Position - 1));
  AppendParts(Parts, NumberParts);
  AddPart(Parts, 'literal', Copy(Pattern, Position + 3, MaxInt));
  Result := True;
end;

{ format (Magic 0) and formatToParts (1). }
function RelativeTimeFormatFormat(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Parts: TIntlParts;
begin
  if not ThisService(R, This, TIntlRelativeTimeFormat, 'Intl.RelativeTimeFormat.prototype.format', Service) then
    Exit(JsException);
  if not RelativeTimeParts(R, TIntlRelativeTimeFormat(Service), Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1),
    Parts) then
    Exit(JsException);
  if Callee.Magic = 0 then
    Result := R.NewString(PartsText(Parts))
  else
    Result := PartsArray(R, Parts);
end;

function RelativeTimeFormatResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Format: TIntlRelativeTimeFormat;
  Options: TJsObject;
begin
  if not ThisService(R, This, TIntlRelativeTimeFormat, 'Intl.RelativeTimeFormat.prototype.resolvedOptions',
    Service) then
    Exit(JsException);
  Format := TIntlRelativeTimeFormat(Service);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Format.Locale);
  PutOption(R, Options, 'style', Format.Style);
  PutOption(R, Options, 'numeric', Format.Numeric);
  PutOption(R, Options, 'numberingSystem', Format.Number.NumberingSystem);
  Result := JsObjectValue(Options);
end;

function RelativeTimeFormatSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray;
  ArgCount: Integer; Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

procedure InstallIntlRelativeTimeFormat(R: TJsRealm; Intl: TJsObject);
var
  Prototype: TJsObject;
  Constructor_: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlRelativeTimeFormatPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'RelativeTimeFormat', @RelativeTimeFormatConstructor, 0, Prototype);
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @RelativeTimeFormatSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.RelativeTimeFormat'),
    PropertyConfigurable);
  DefineMethod(R, Prototype, 'format', @RelativeTimeFormatFormat, 2, 0);
  DefineMethod(R, Prototype, 'formatToParts', @RelativeTimeFormatFormat, 2, 1);
  DefineMethod(R, Prototype, 'resolvedOptions', @RelativeTimeFormatResolvedOptions, 0);
end;

end.
