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
  Intl.Locale (ECMA-402 14): a canonical language tag with the options
  applied (language, script, region, variants, then the calendar,
  collation, hourCycle, caseFirst, numeric and numberingSystem keywords),
  its getters, maximize, minimize and toString.
}
unit Js.Builtins.IntlLocale;

{$mode objfpc}{$H+}

interface

uses
  Js.Objects;

procedure InstallIntlLocale(R: TJsRealm; Intl: TJsObject);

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
  Js.Intl.LanguageTags,
  Js.Intl.Locales,
  Js.Intl.Options,
  Js.Intl.Objects;

function NewLocaleObject(R: TJsRealm; NewTarget: TJsValue; const Tag: TLanguageTag): TIntlLocale;
var
  Prototype: TJsObject;
begin
  Prototype := PrototypeFromConstructor(R, NewTarget, inIntlLocalePrototype);
  if Prototype = nil then
    Exit(nil);
  Result := TIntlLocale(R.NewObjectOfClass(TIntlLocale, Prototype, ocObject));
  Result.Tag := Tag;
  Result.Text := LanguageTagText(Tag);
end;

function IsVariantsOption(const Text: string; out Variants: TStringArray): Boolean;
var
  Index, Other: Integer;
begin
  Variants := nil;
  if (Text = '') or (Text[1] = '-') or (Text[Length(Text)] = '-') then
    Exit(False);
  Variants := LowerCase(Text).Split(['-']);
  for Index := 0 to High(Variants) do
  begin
    if not IsVariantSubtag(Variants[Index]) then
      Exit(False);
    for Other := 0 to Index - 1 do
      if Variants[Other] = Variants[Index] then
        Exit(False);
  end;
  Result := True;
end;

{ UpdateLanguageId and the keywords of the options. }
function ApplyLocaleOptions(R: TJsRealm; var Tag: TLanguageTag; Options: TJsObject): Boolean;
const
  KeywordOptions: array[0..5] of string = ('calendar', 'collation', 'hourCycle', 'caseFirst', 'numeric',
    'numberingSystem');
  KeywordKeys: array[0..5] of string = ('ca', 'co', 'hc', 'kf', 'kn', 'nu');
var
  Language, Script, Region, VariantText, Value: string;
  HasLanguage, HasScript, HasRegion, HasVariants, Present: Boolean;
  Variants: TStringArray;
  Values: array[0..5] of string;
  Given: array[0..5] of Boolean;
  Index: Integer;
  Raw: TJsValue;
begin
  Result := False;
  if not ReadStringOption(R, Options, 'language', [], Language, HasLanguage) then
    Exit;
  if HasLanguage and not IsLanguageSubtag(Language) then
    begin R.ThrowRangeError('Invalid language subtag: ' + Language); Exit; end;
  if not ReadStringOption(R, Options, 'script', [], Script, HasScript) then
    Exit;
  if HasScript and not IsScriptSubtag(Script) then
    begin R.ThrowRangeError('Invalid script subtag: ' + Script); Exit; end;
  if not ReadStringOption(R, Options, 'region', [], Region, HasRegion) then
    Exit;
  if HasRegion and not IsRegionSubtag(Region) then
    begin R.ThrowRangeError('Invalid region subtag: ' + Region); Exit; end;
  if not ReadStringOption(R, Options, 'variants', [], VariantText, HasVariants) then
    Exit;
  if HasVariants and not IsVariantsOption(VariantText, Variants) then
    begin R.ThrowRangeError('Invalid variants: ' + VariantText); Exit; end;
  CanonicalizeLanguageTag(Tag);
  if HasLanguage then
    Tag.Language := LowerCase(Language);
  if HasScript then
    Tag.Script := TitleCase(Script);
  if HasRegion then
    Tag.Region := UpperCase(Region);
  if HasVariants then
    Tag.Variants := Variants;
  CanonicalizeLanguageTag(Tag);

  for Index := 0 to High(KeywordOptions) do
  begin
    Given[Index] := False;
    Values[Index] := '';
    case KeywordOptions[Index] of
      'hourCycle':
        if not ReadStringOption(R, Options, 'hourCycle', ['h11', 'h12', 'h23', 'h24'], Value, Present) then
          Exit;
      'caseFirst':
        if not ReadStringOption(R, Options, 'caseFirst', ['upper', 'lower', 'false'], Value, Present) then
          Exit;
      'numeric':
        begin
          Raw := OptionValue(R, Options, 'numeric');
          if Raw = JsException then
            Exit;
          Present := Raw <> JsUndefined;
          if ToBoolean(Raw) then
            Value := 'true'
          else
            Value := 'false';
        end;
    else
      if not ReadStringOption(R, Options, KeywordOptions[Index], [], Value, Present) then
        Exit;
      if Present and not IsUnicodeType(Value) then
      begin
        R.ThrowRangeError('Invalid ' + KeywordOptions[Index] + ': ' + Value);
        Exit;
      end;
    end;
    Given[Index] := Present;
    Values[Index] := Value;
  end;
  for Index := 0 to High(KeywordOptions) do
    if Given[Index] then
      SetKeyword(Tag, KeywordKeys[Index], LowerCase(Values[Index]));
  CanonicalizeLanguageTag(Tag);
  Result := True;
end;

function LocaleConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  TagValue, Text: TJsValue;
  TagText: string;
  Tag: TLanguageTag;
  Options: TJsObject;
  Prototype: TJsObject;
  Locale: TIntlLocale;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor Intl.Locale requires ''new'''));
  Prototype := PrototypeFromConstructor(R, NewTarget, inIntlLocalePrototype);
  if Prototype = nil then
    Exit(JsException);
  TagValue := Arg(Args, ArgCount, 0);
  if not JsIsString(TagValue) and not JsIsObject(TagValue) then
    Exit(R.ThrowTypeError('First argument to Intl.Locale constructor can''t be empty or missing'));
  if JsIsObject(TagValue) and (JsAsObject(TagValue) is TIntlLocale) then
    TagText := TIntlLocale(JsAsObject(TagValue)).Text
  else
  begin
    Text := ToStringValue(R, TagValue);
    if Text = JsException then
      Exit(JsException);
    TagText := ValueText(R, Text);
  end;
  if not CoerceOptionsToObject(R, Arg(Args, ArgCount, 1), Options) then
    Exit(JsException);
  if not ParseLanguageTag(TagText, Tag) then
    Exit(R.ThrowRangeError('Incorrect locale information provided'));
  if not ApplyLocaleOptions(R, Tag, Options) then
    Exit(JsException);
  Locale := TIntlLocale(R.NewObjectOfClass(TIntlLocale, Prototype, ocObject));
  Locale.Tag := Tag;
  Locale.Text := LanguageTagText(Tag);
  Result := JsObjectValue(Locale);
end;

function ThisLocale(R: TJsRealm; Value: TJsValue; const Method: string; out Locale: TIntlLocale): Boolean;
begin
  Locale := nil;
  if JsIsObject(Value) and (JsAsObject(Value) is TIntlLocale) then
  begin
    Locale := TIntlLocale(JsAsObject(Value));
    Exit(True);
  end;
  R.ThrowTypeError('Intl.Locale.prototype.' + Method + ' called on incompatible receiver');
  Result := False;
end;

const
  GetterNames: array[0..10] of string = ('baseName', 'calendar', 'caseFirst', 'collation', 'hourCycle', 'numeric',
    'numberingSystem', 'language', 'script', 'region', 'variants');

function LocaleGetter(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
const
  Keys: array[1..6] of string = ('ca', 'kf', 'co', 'hc', 'kn', 'nu');
var
  Locale: TIntlLocale;
  Value: string;
  Index: Integer;
begin
  if not ThisLocale(R, This, GetterNames[Callee.Magic], Locale) then
    Exit(JsException);
  case Callee.Magic of
    0: Result := R.NewString(LanguageIdText(Locale.Tag));
    1..6:
      begin
        if not FindKeyword(Locale.Tag, Keys[Callee.Magic], Value) then
        begin
          if Callee.Magic = 5 then
            Exit(JsFalse);
          Exit(JsUndefined);
        end;
        if Callee.Magic = 5 then
          Exit(JsBoolean((Value = '') or (Value = 'true')));
        Result := R.NewString(Value);
      end;
    7: Result := R.NewString(Locale.Tag.Language);
    8:
      if Locale.Tag.Script = '' then
        Result := JsUndefined
      else
        Result := R.NewString(Locale.Tag.Script);
    9:
      if Locale.Tag.Region = '' then
        Result := JsUndefined
      else
        Result := R.NewString(Locale.Tag.Region);
  else
    if Length(Locale.Tag.Variants) = 0 then
      Exit(JsUndefined);
    Value := Locale.Tag.Variants[0];
    for Index := 1 to High(Locale.Tag.Variants) do
      Value := Value + '-' + Locale.Tag.Variants[Index];
    Result := R.NewString(Value);
  end;
end;

function LocaleToString(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Locale: TIntlLocale;
begin
  if not ThisLocale(R, This, 'toString', Locale) then
    Exit(JsException);
  Result := R.NewString(Locale.Text);
end;

{ maximize (Magic 0) and minimize (1). }
function LocaleLikely(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Locale, Made: TIntlLocale;
  Tag: TLanguageTag;
begin
  if not ThisLocale(R, This, 'maximize', Locale) then
    Exit(JsException);
  Tag := Locale.Tag;
  if Callee.Magic = 0 then
    MaximizeTag(Tag)
  else
    MinimizeTag(Tag);
  Made := NewLocaleObject(R, JsUndefined, Tag);
  Result := JsObjectValue(Made);
end;

procedure InstallIntlLocale(R: TJsRealm; Intl: TJsObject);
var
  Prototype: TJsObject;
  Index: Integer;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlLocalePrototype] := Prototype;
  DefineConstructor(R, Intl, 'Locale', @LocaleConstructor, 1, Prototype);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.Locale'), PropertyConfigurable);
  for Index := 0 to High(GetterNames) do
    DefineGetter(R, Prototype, GetterNames[Index], @LocaleGetter, Index);
  DefineMethod(R, Prototype, 'maximize', @LocaleLikely, 0, 0);
  DefineMethod(R, Prototype, 'minimize', @LocaleLikely, 0, 1);
  DefineMethod(R, Prototype, 'toString', @LocaleToString, 0);
end;

end.
