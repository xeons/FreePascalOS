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
  The Intl object (ECMA-402 8): getCanonicalLocales, supportedValuesOf,
  the services (each in a unit of its own: Js.Builtins.Intl<Service>),
  and the locale-sensitive methods of the other built-ins (String's
  localeCompare, toLocaleLowerCase and toLocaleUpperCase; Number's,
  BigInt's and Date's toLocaleString).

  The locales are CLDR's (Js.Intl.LocaleData, the tables made by
  scripts/intl-data.py); en-US is the default.
}
unit Js.Builtins.Intl;

{$mode objfpc}{$H+}

interface

uses
  Js.Interpreter;

procedure InstallIntl(R: TJsInterpreterRealm);

implementation

uses
  SysUtils,
  Js.Values,
  Js.Heap,
  Js.Strings,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Objects,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Builtins.Number,
  Js.Builtins.Date,
  Js.Intl.LanguageTags,
  Js.Intl.LocaleData,
  Js.Intl.Locales,
  Js.Intl.CaseMapping,
  Js.IntlData.Values,
  Js.Builtins.IntlLocale,
  Js.Builtins.IntlNumberFormat,
  Js.Builtins.IntlDateTimeFormat,
  Js.Builtins.IntlCollator,
  Js.Builtins.IntlPluralRules,
  Js.Builtins.IntlSegmenter,
  Js.Builtins.IntlListFormat,
  Js.Builtins.IntlDisplayNames,
  Js.Builtins.IntlRelativeTimeFormat,
  Js.Builtins.IntlDurationFormat;

function StringArray(R: TJsRealm; const Items: TStringArray): TJsValue;
var
  Output: TJsArray;
  Index: Integer;
begin
  Output := R.NewArray(0);
  for Index := 0 to High(Items) do
    Output.CreateDataProperty(R, JsInteger(Index), R.NewString(Items[Index]));
  Result := JsObjectValue(Output);
end;

function IntlGetCanonicalLocales(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  List: TStringArray;
begin
  if not CanonicalizeLocaleList(R, Arg(Args, ArgCount, 0), List) then
    Exit(JsException);
  Result := StringArray(R, List);
end;

{ The keys of a table's "key=value" entries. }
function TableStrings(const Table: array of PChar): TStringArray;
var
  Index: Integer;
  Text: string;
begin
  Result := nil;
  SetLength(Result, Length(Table));
  for Index := 0 to High(Table) do
  begin
    Text := Table[Index];
    if Pos('=', Text) > 0 then
      Text := Copy(Text, 1, Pos('=', Text) - 1);
    Result[Index] := Text;
  end;
end;

procedure SortStrings(var Items: TStringArray);
var
  Index, Other: Integer;
  Item: string;
begin
  for Index := 1 to High(Items) do
  begin
    Item := Items[Index];
    Other := Index - 1;
    while (Other >= 0) and (CompareStr(Items[Other], Item) > 0) do
    begin
      Items[Other + 1] := Items[Other];
      Dec(Other);
    end;
    Items[Other + 1] := Item;
  end;
end;

procedure AddString(var Items: TStringArray; const Item: string);
var
  Index: Integer;
begin
  for Index := 0 to High(Items) do
    if Items[Index] = Item then
      Exit;
  SetLength(Items, Length(Items) + 1);
  Items[High(Items)] := Item;
end;

{ The currencies: those CLDR names (the ones DisplayNames knows). }
function NamedCurrencies: TStringArray;
var
  Keys: TStringArray;
  Index: Integer;
begin
  Result := TableStrings(SupportedCurrencies);
  Keys := LocaleKeys('en', 'cur.');
  for Index := 0 to High(Keys) do
    if (Length(Keys[Index]) = 8) and (Copy(Keys[Index], 4, 5) = '.name') then
      AddString(Result, Copy(Keys[Index], 1, 3));
end;

{ Intl.supportedValuesOf (ECMA-402 8.3.2). }
function IntlSupportedValuesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  KeyValue: TJsValue;
  Key: string;
  Items: TStringArray;
begin
  KeyValue := ToStringValue(R, Arg(Args, ArgCount, 0));
  if KeyValue = JsException then
    Exit(JsException);
  Key := StringToUtf8(R.Heap, JsAsString(KeyValue));
  Items := nil;
  case Key of
    'calendar': Items := TableStrings(SupportedCalendars);
    'collation': Items := AvailableCollations;
    'currency': Items := NamedCurrencies;
    'numberingSystem':
      begin
        Items := TableStrings(NumberingSystems);
        AddString(Items, 'latn');
      end;
    'timeZone': Items := TableStrings(PrimaryTimeZones);
    'unit': Items := TableStrings(SupportedUnits);
  else
    Exit(R.ThrowRangeError('Invalid key : ' + Key));
  end;
  SortStrings(Items);
  Result := StringArray(R, Items);
end;

{ The language whose case mappings toLocaleLowerCase and
  toLocaleUpperCase use (TransformCase). }
function CaseLanguage(R: TJsRealm; Locales: TJsValue; out Language: string): Boolean;
var
  List: TStringArray;
  Tag: TLanguageTag;
begin
  Language := '';
  if not CanonicalizeLocaleList(R, Locales, List) then
    Exit(False);
  if (Length(List) > 0) and ParseLanguageTag(List[0], Tag) then
    Language := Tag.Language
  else
    Language := 'en';
  Result := True;
end;

{ toLocaleLowerCase (Magic 0) and toLocaleUpperCase (1). }
function StringLocaleCase(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Text: TJsString;
  Language: string;
  Mark: Integer;
begin
  if JsIsNullish(This) then
    Exit(R.ThrowTypeError('String.prototype.toLocaleLowerCase called on null or undefined'));
  Text := ToJsString(R, This);
  if Text = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsStringValue(Text));
  try
    if not CaseLanguage(R, Arg(Args, ArgCount, 0), Language) then
      Exit(JsException);
    Result := R.NewString(UTF8Encode(LocaleCaseText(StringToUnicode(R.Heap, Text), Language, Callee.Magic = 1)));
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

function BigIntToLocaleString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Value: TJsValue;
begin
  Value := This;
  if JsIsObject(Value) and (JsAsObject(Value).ObjectClass = ocBigInt) then
    Value := TJsPrimitiveObject(JsAsObject(Value)).PrimitiveValue;
  if not JsIsBigInt(Value) then
    Exit(R.ThrowTypeError('BigInt.prototype.toLocaleString requires a BigInt'));
  Result := NumberToLocaleString(R, Value, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

procedure InstallIntl(R: TJsInterpreterRealm);
var
  Intl: TJsObject;
  FallbackSymbol: TJsValue;
begin
  Intl := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.GlobalObject.DefineData(R, R.Intern('Intl'), JsObjectValue(Intl), PropertyHidden);
  Intl.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl'), PropertyConfigurable);
  DefineMethod(R, Intl, 'getCanonicalLocales', @IntlGetCanonicalLocales, 1);
  DefineMethod(R, Intl, 'supportedValuesOf', @IntlSupportedValuesOf, 1);
  { The realm's [[FallbackSymbol]], of the legacy constructors. }
  FallbackSymbol := JsSymbolValue(NewSymbol(R.Heap, JsAsString(R.Intern('IntlLegacyConstructedSymbol'))));
  InstallIntlCollator(R, Intl);
  InstallIntlDateTimeFormat(R, Intl, FallbackSymbol);
  InstallIntlDisplayNames(R, Intl);
  InstallIntlDurationFormat(R, Intl);
  InstallIntlListFormat(R, Intl);
  InstallIntlLocale(R, Intl);
  InstallIntlNumberFormat(R, Intl, FallbackSymbol);
  InstallIntlPluralRules(R, Intl);
  InstallIntlRelativeTimeFormat(R, Intl);
  InstallIntlSegmenter(R, Intl);
  DefineMethod(R, R.Intrinsics[inStringPrototype], 'toLocaleLowerCase', @StringLocaleCase, 0, 0);
  DefineMethod(R, R.Intrinsics[inStringPrototype], 'toLocaleUpperCase', @StringLocaleCase, 0, 1);
  DefineMethod(R, R.Intrinsics[inBigIntPrototype], 'toLocaleString', @BigIntToLocaleString, 0);
  JsNumberLocaleHook := @NumberToLocaleString;
  JsDateLocaleHook := @DateToLocaleString;
end;

end.
