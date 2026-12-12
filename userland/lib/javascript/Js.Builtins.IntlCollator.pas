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
  Intl.Collator (ECMA-402 10): usage, sensitivity, punctuation, numeric
  and case-first options with the co, kn and kf extension keys; compare
  (Js.Intl.Collation), resolvedOptions; and String.prototype.localeCompare.
}
unit Js.Builtins.IntlCollator;

{$mode objfpc}{$H+}

interface

uses
  Js.Values,
  Js.Objects;

procedure InstallIntlCollator(R: TJsRealm; Intl: TJsObject);

implementation

uses
  SysUtils,
  Js.Heap,
  Js.Strings,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Intl.Collation,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.Objects;

type
  TIntlCollator = class(TIntlService)
  public
    Usage: string;
    Collation: string;
    Options: TCollationOptions;
  end;

function InitializeCollator(R: TJsRealm; Collator: TIntlCollator; Locales, OptionsValue: TJsValue): Boolean;
var
  Requested: TStringArray;
  Options: TJsObject;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  Collation, Numeric, CaseFirst, Sensitivity, Punctuation, Language: string;
  HasCollation, HasSensitivity: Boolean;
begin
  Result := False;
  if not CanonicalizeLocaleList(R, Locales, Requested) then
    Exit;
  if not CoerceOptionsToObject(R, OptionsValue, Options) then
    Exit;
  if not GetStringOption(R, Options, 'usage', ['sort', 'search'], 'sort', Collator.Usage) then
    Exit;
  if not ReadLocaleMatcher(R, Options) then
    Exit;
  if not ReadStringOption(R, Options, 'collation', [], Collation, HasCollation) then
    Exit;
  if HasCollation and not IsUnicodeType(Collation) then
  begin
    R.ThrowRangeError('Invalid collation: ' + Collation);
    Exit;
  end;
  if not GetBooleanOption(R, Options, 'numeric', '', Numeric) then
    Exit;
  if not GetStringOption(R, Options, 'caseFirst', ['upper', 'lower', 'false'], '', CaseFirst) then
    Exit;
  Wanted := Default(TKeyValues);
  if HasCollation then
    Wanted[rkCollation] := Collation;
  Wanted[rkNumeric] := Numeric;
  Wanted[rkCaseFirst] := CaseFirst;
  Resolved := ResolveLocale(Requested, Wanted, [rkCollation, rkNumeric, rkCaseFirst]);
  Collator.Locale := Resolved.Locale;
  Collator.DataLocale := Resolved.DataLocale;
  Collator.Collation := Resolved.Values[rkCollation];
  if Collator.Collation = '' then
    Collator.Collation := 'default';
  DefaultCollationOptions(Collator.Options);
  Collator.Options.Numeric := Resolved.Values[rkNumeric] = 'true';
  Collator.Options.CaseFirst := Resolved.Values[rkCaseFirst];
  if Collator.Options.CaseFirst = '' then
    Collator.Options.CaseFirst := 'false';
  if not ReadStringOption(R, Options, 'sensitivity', ['base', 'accent', 'case', 'variant'], Sensitivity,
    HasSensitivity) then
    Exit;
  if not HasSensitivity then
    Sensitivity := 'variant';
  Collator.Options.Sensitivity := Sensitivity;
  Language := Copy(Collator.DataLocale, 1, Pos('-', Collator.DataLocale + '-') - 1);
  { Thai ignores punctuation by default. }
  if Language = 'th' then
    Punctuation := 'true'
  else
    Punctuation := 'false';
  if not GetBooleanOption(R, Options, 'ignorePunctuation', Punctuation, Punctuation) then
    Exit;
  Collator.Options.IgnorePunctuation := Punctuation = 'true';
  Collator.Options.ExpandUmlauts := (Collator.Collation = 'phonebk') or
    ((Language = 'de') and (Collator.Usage = 'search'));
  Collator.Options.TraditionalSpanish := Collator.Collation = 'trad';
  Result := True;
end;

function CollatorConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Collator: TIntlCollator;
  Target: TJsValue;
  Mark: Integer;
begin
  Target := NewTarget;
  if Target = JsUndefined then
    Target := JsObjectValue(Callee);
  Collator := TIntlCollator(NewService(R, Target, inIntlCollatorPrototype, TIntlCollator));
  if Collator = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Collator));
  try
    if not InitializeCollator(R, Collator, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1)) then
      Exit(JsException);
    Result := JsObjectValue(Collator);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function CompareValues(R: TJsRealm; Collator: TIntlCollator; First, Second: TJsValue): TJsValue;
var
  A, B: TJsString;
  Mark: Integer;
begin
  A := ToJsString(R, First);
  if A = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsStringValue(A));
  try
    B := ToJsString(R, Second);
    if B = nil then
      Exit(JsException);
    Result := JsInteger(CompareCollated(StringToUnicode(R.Heap, A), StringToUnicode(R.Heap, B), Collator.Options));
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ The bound compare: Data is the Collator. }
function BoundCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := CompareValues(R, TIntlCollator(JsAsObject(Callee.Data)), Arg(Args, ArgCount, 0),
    Arg(Args, ArgCount, 1));
end;

function CollatorCompareGetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Bound: TJsNativeFunction;
begin
  if not ThisService(R, This, TIntlCollator, 'Intl.Collator.prototype.compare', Service) then
    Exit(JsException);
  if Service.BoundFunction = JsUndefined then
  begin
    Bound := NewNativeFunction(R, '', @BoundCompare, 2);
    Bound.Data := JsObjectValue(Service);
    Service.BoundFunction := JsObjectValue(Bound);
  end;
  Result := Service.BoundFunction;
end;

function CollatorResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Collator: TIntlCollator;
  Options: TJsObject;
begin
  if not ThisService(R, This, TIntlCollator, 'Intl.Collator.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Collator := TIntlCollator(Service);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Collator.Locale);
  PutOption(R, Options, 'usage', Collator.Usage);
  PutOption(R, Options, 'sensitivity', Collator.Options.Sensitivity);
  PutBooleanOption(R, Options, 'ignorePunctuation', Collator.Options.IgnorePunctuation);
  PutOption(R, Options, 'collation', Collator.Collation);
  PutBooleanOption(R, Options, 'numeric', Collator.Options.Numeric);
  PutOption(R, Options, 'caseFirst', Collator.Options.CaseFirst);
  Result := JsObjectValue(Options);
end;

function CollatorSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

{ String.prototype.localeCompare (ECMA-402 19.1.1). }
function StringLocaleCompare(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Text, That: TJsString;
  Collator: TIntlCollator;
  Mark: Integer;
begin
  if JsIsNullish(This) then
    Exit(R.ThrowTypeError('String.prototype.localeCompare called on null or undefined'));
  Text := ToJsString(R, This);
  if Text = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsStringValue(Text));
  try
    That := ToJsString(R, Arg(Args, ArgCount, 0));
    if That = nil then
      Exit(JsException);
    R.Runtime.PushRoot(JsStringValue(That));
    Collator := TIntlCollator(R.NewObjectOfClass(TIntlCollator, R.Intrinsics[inIntlCollatorPrototype], ocObject));
    Collator.BoundFunction := JsUndefined;
    R.Runtime.PushRoot(JsObjectValue(Collator));
    if not InitializeCollator(R, Collator, Arg(Args, ArgCount, 1), Arg(Args, ArgCount, 2)) then
      Exit(JsException);
    Result := CompareValues(R, Collator, JsStringValue(Text), JsStringValue(That));
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

procedure InstallIntlCollator(R: TJsRealm; Intl: TJsObject);
var
  Prototype: TJsObject;
  Constructor_: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlCollatorPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'Collator', @CollatorConstructor, 0, Prototype);
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @CollatorSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.Collator'), PropertyConfigurable);
  DefineGetter(R, Prototype, 'compare', @CollatorCompareGetter);
  DefineMethod(R, Prototype, 'resolvedOptions', @CollatorResolvedOptions, 0);
  DefineMethod(R, R.Intrinsics[inStringPrototype], 'localeCompare', @StringLocaleCompare, 1);
end;

end.
