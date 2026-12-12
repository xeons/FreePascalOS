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
  Intl.DisplayNames (ECMA-402 12): the names of languages (dialect names
  such as "American English", or the language with its script, region
  and variants in parentheses), regions, scripts, currencies, calendars
  and date-time fields from CLDR, the code itself when there is no name
  (or undefined with fallback "none"); of and resolvedOptions. The names
  are CLDR's English ones (the other locales fall back to them).
}
unit Js.Builtins.IntlDisplayNames;

{$mode objfpc}{$H+}

interface

uses
  Js.Objects;

procedure InstallIntlDisplayNames(R: TJsRealm; Intl: TJsObject);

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
  Js.Intl.LocaleData,
  Js.Intl.Locales,
  Js.Intl.NumberOptions,
  Js.Intl.Options,
  Js.Intl.Objects;

type
  TIntlDisplayNames = class(TIntlService)
  public
    Style, NameType, Fallback, LanguageDisplay: string;
  end;

function DisplayNamesConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Names: TIntlDisplayNames;
  Requested: TStringArray;
  Options: TJsObject;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  Present: Boolean;
  Mark: Integer;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor Intl.DisplayNames requires ''new'''));
  Names := TIntlDisplayNames(NewService(R, NewTarget, inIntlDisplayNamesPrototype, TIntlDisplayNames));
  if Names = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Names));
  try
    if not CanonicalizeLocaleList(R, Arg(Args, ArgCount, 0), Requested) then
      Exit(JsException);
    if Arg(Args, ArgCount, 1) = JsUndefined then
      Exit(R.ThrowTypeError('Intl.DisplayNames requires options'));
    if not GetOptionsObject(R, Arg(Args, ArgCount, 1), Options) then
      Exit(JsException);
    if not ReadLocaleMatcher(R, Options) then
      Exit(JsException);
    Wanted := Default(TKeyValues);
    Resolved := ResolveLocale(Requested, Wanted, []);
    Names.Locale := Resolved.Locale;
    Names.DataLocale := Resolved.DataLocale;
    if not GetStringOption(R, Options, 'style', ['narrow', 'short', 'long'], 'long', Names.Style) then
      Exit(JsException);
    if not ReadStringOption(R, Options, 'type', ['language', 'region', 'script', 'currency', 'calendar',
      'dateTimeField'], Names.NameType, Present) then
      Exit(JsException);
    if not Present then
      Exit(R.ThrowTypeError('Intl.DisplayNames requires a type'));
    if not GetStringOption(R, Options, 'fallback', ['code', 'none'], 'code', Names.Fallback) then
      Exit(JsException);
    if not GetStringOption(R, Options, 'languageDisplay', ['dialect', 'standard'], 'dialect',
      Names.LanguageDisplay) then
      Exit(JsException);
    Result := JsObjectValue(Names);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ A name of the locale's data, else the English one. }
function FindName(Names: TIntlDisplayNames; const Path: string; out Name: string): Boolean;
begin
  if Names.Style <> 'long' then
    if FindLocaleText(Names.DataLocale, Path + '@short', Name) or FindLocaleText('en', Path + '@short', Name) then
      Exit(True);
  Result := FindLocaleText(Names.DataLocale, Path, Name) or FindLocaleText('en', Path, Name);
end;

function NameText(Names: TIntlDisplayNames; const Path: string): string;
begin
  if not FindName(Names, Path, Result) then
    Result := '';
end;

function Pattern(Names: TIntlDisplayNames; const Path, Default: string): string;
begin
  Result := LocaleText(Names.DataLocale, Path);
  if Result = '' then
    Result := Default;
end;

{ The name of a language id: a dialect name for the longest prefix that
  has one, the remaining subtags in parentheses. }
function LanguageName(Names: TIntlDisplayNames; const Tag: TLanguageTag): string;
var
  Base, Qualifiers: string;
  Parts: TStringArray;
  UsedScript, UsedRegion: Boolean;
  Index: Integer;

  procedure AddQualifier(const Text: string);
  begin
    if Text = '' then
      Exit;
    if Qualifiers = '' then
      Qualifiers := Text
    else
      Qualifiers := StringReplace(StringReplace(Pattern(Names, 'dn.sep', '{0}, {1}'), '{0}', Qualifiers, []), '{1}',
        Text, []);
  end;

  function SubtagName(const Kind, Code: string): string;
  begin
    if not FindName(Names, 'dn.' + Kind + '.' + Code, Result) then
      Result := Code;
  end;

begin
  Base := '';
  UsedScript := False;
  UsedRegion := False;
  if Names.LanguageDisplay = 'dialect' then
  begin
    if (Tag.Script <> '') and (Tag.Region <> '') and
      FindName(Names, 'dn.lang.' + Tag.Language + '-' + Tag.Script + '-' + Tag.Region, Base) then
    begin
      UsedScript := True;
      UsedRegion := True;
    end
    else if (Tag.Script <> '') and FindName(Names, 'dn.lang.' + Tag.Language + '-' + Tag.Script, Base) then
      UsedScript := True
    else if (Tag.Region <> '') and FindName(Names, 'dn.lang.' + Tag.Language + '-' + Tag.Region, Base) then
      UsedRegion := True
    else
      Base := '';
  end;
  if Base = '' then
    if not FindName(Names, 'dn.lang.' + Tag.Language, Base) then
      Base := Tag.Language;
  Qualifiers := '';
  if (Tag.Script <> '') and not UsedScript then
    AddQualifier(SubtagName('scr', Tag.Script));
  if (Tag.Region <> '') and not UsedRegion then
    AddQualifier(SubtagName('reg', Tag.Region));
  Parts := Tag.Variants;
  for Index := 0 to High(Parts) do
    AddQualifier(SubtagName('var', UpperCase(Parts[Index])));
  if Qualifiers = '' then
    Exit(Base);
  Result := StringReplace(StringReplace(Pattern(Names, 'dn.pat', '{0} ({1})'), '{0}', Base, []), '{1}', Qualifiers,
    []);
end;

function IsAlpha(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if not (Text[Index] in ['a'..'z', 'A'..'Z']) then
      Exit(False);
  Result := Text <> '';
end;

function DisplayNamesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Names: TIntlDisplayNames;
  CodeValue: TJsValue;
  Code, Name, Width: string;
  Tag: TLanguageTag;
begin
  if not ThisService(R, This, TIntlDisplayNames, 'Intl.DisplayNames.prototype.of', Service) then
    Exit(JsException);
  Names := TIntlDisplayNames(Service);
  CodeValue := ToStringValue(R, Arg(Args, ArgCount, 0));
  if CodeValue = JsException then
    Exit(JsException);
  Code := ValueText(R, CodeValue);
  Name := '';
  case Names.NameType of
    'language':
      begin
        if not ParseLanguageTag(Code, Tag) or Tag.HasUnicodeExtension or Tag.HasTransformedExtension or
          (Length(Tag.OtherExtensions) > 0) or (Tag.PrivateUse <> '') or (Pos('_', Code) > 0) or
          (Pos('root', LowerCase(Code)) = 1) and (Length(Code) = 4) then
          Exit(R.ThrowRangeError('invalid language tag: ' + Code));
        CanonicalizeLanguageTag(Tag);
        Code := LanguageTagText(Tag);
        Name := LanguageName(Names, Tag);
        if not FindName(Names, 'dn.lang.' + Tag.Language, Width) and (Name = LanguageTagText(Tag)) then
          Name := '';
        if not FindName(Names, 'dn.lang.' + Tag.Language, Width) then
          Name := '';
      end;
    'region':
      begin
        if not IsRegionSubtag(Code) then
          Exit(R.ThrowRangeError('invalid region: ' + Code));
        Code := UpperCase(Code);
        FindName(Names, 'dn.reg.' + Code, Name);
      end;
    'script':
      begin
        if not IsScriptSubtag(Code) then
          Exit(R.ThrowRangeError('invalid script: ' + Code));
        Code := TitleCase(Code);
        FindName(Names, 'dn.scr.' + Code, Name);
      end;
    'currency':
      begin
        if not IsWellFormedCurrencyCode(Code) then
          Exit(R.ThrowRangeError('invalid currency: ' + Code));
        Code := UpperCase(Code);
        if Names.Style = 'long' then
          FindLocaleText(Names.DataLocale, 'cur.' + Code + '.name', Name)
        else if Names.Style = 'narrow' then
          FindLocaleText(Names.DataLocale, 'cur.' + Code + '.nar', Name);
        if Name = '' then
          FindLocaleText(Names.DataLocale, 'cur.' + Code + '.sym', Name);
        if (Name = '') and FindLocaleText('en', 'cur.' + Code + '.name', Name) and (Names.Style <> 'long') then
          Name := '';
        if Name = '' then
          FindLocaleText('en', 'cur.' + Code + '.name', Name);
      end;
    'calendar':
      begin
        if not IsUnicodeType(Code) or (Pos('_', Code) > 0) then
          Exit(R.ThrowRangeError('invalid calendar: ' + Code));
        Code := LowerCase(Code);
        { The calendars' aliases. }
        if Code = 'gregorian' then
          Code := 'gregory'
        else if Code = 'ethiopic-amete-alem' then
          Code := 'ethioaa'
        else if Code = 'islamicc' then
          Code := 'islamic-civil';
        FindName(Names, 'dn.cal.' + Code, Name);
      end;
    'dateTimeField':
      begin
        case Code of
          'era', 'year', 'quarter', 'month', 'weekOfYear', 'weekday', 'day', 'dayPeriod', 'hour', 'minute',
          'second', 'timeZoneName': ;
        else
          Exit(R.ThrowRangeError('invalid dateTimeField: ' + Code));
        end;
        case Names.Style of
          'short': Width := 's';
          'narrow': Width := 'n';
        else
          Width := 'l';
        end;
        case Code of
          'weekOfYear': Name := 'week';
          'timeZoneName': Name := 'zone';
          'dayPeriod': Name := 'dayperiod';
        else
          Name := Code;
        end;
        if not FindLocaleText(Names.DataLocale, 'f.' + Name + '.' + Width, Name) and
          not FindLocaleText('en', 'f.' + Name + '.' + Width, Name) then
          Name := '';
      end;
  end;
  if Name <> '' then
    Exit(R.NewString(Name));
  if Names.Fallback = 'none' then
    Exit(JsUndefined);
  Result := R.NewString(Code);
end;

function DisplayNamesResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Names: TIntlDisplayNames;
  Options: TJsObject;
begin
  if not ThisService(R, This, TIntlDisplayNames, 'Intl.DisplayNames.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Names := TIntlDisplayNames(Service);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Names.Locale);
  PutOption(R, Options, 'style', Names.Style);
  PutOption(R, Options, 'type', Names.NameType);
  PutOption(R, Options, 'fallback', Names.Fallback);
  if Names.NameType = 'language' then
    PutOption(R, Options, 'languageDisplay', Names.LanguageDisplay);
  Result := JsObjectValue(Options);
end;

function DisplayNamesSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

procedure InstallIntlDisplayNames(R: TJsRealm; Intl: TJsObject);
var
  Prototype: TJsObject;
  Constructor_: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlDisplayNamesPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'DisplayNames', @DisplayNamesConstructor, 2, Prototype);
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @DisplayNamesSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.DisplayNames'),
    PropertyConfigurable);
  DefineMethod(R, Prototype, 'of', @DisplayNamesOf, 1);
  DefineMethod(R, Prototype, 'resolvedOptions', @DisplayNamesResolvedOptions, 0);
end;

end.
