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
  Locale negotiation (ECMA-402 9.2): CanonicalizeLocaleList, the lookup
  matcher (best fit is the same), ResolveLocale with the Unicode
  extension keys of the services, and SupportedLocales.

  The available locales are those of Js.IntlData.Locales (every CLDR
  locale of the languages whose data is compiled in); the default
  locale is en-US. The values a locale supports for each key:
    ca  the calendars DateTimeFormat computes, gregory first;
    co  the collations Collator knows for the language (none first);
    hc  none first, then h11, h12, h23, h24;
    kf  false, lower, upper;
    kn  false, true;
    nu  the locale's default numbering system first, then latn and
        every numbering system with digits of its own.
}
unit Js.Intl.Locales;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Js.Values,
  Js.Objects;

const
  DefaultLocale = 'en-US';

type
  TRelevantKey = (rkCalendar, rkCollation, rkHourCycle, rkCaseFirst, rkNumeric, rkNumberingSystem);
  TRelevantKeys = set of TRelevantKey;
  { A value per key; '' for none (undefined, null). }
  TKeyValues = array[TRelevantKey] of string;

  TResolvedLocale = record
    Locale: string;
    DataLocale: string;
    Values: TKeyValues;
  end;

const
  RelevantKeyNames: array[TRelevantKey] of string = ('ca', 'co', 'hc', 'kf', 'kn', 'nu');
  { An option given as null (DateTimeFormat's hourCycle when hour12 is
    given): the keyword's value is dropped for the locale's default. }
  NullKeyValue = #0;

{ CanonicalizeLocaleList; False when it threw. }
function CanonicalizeLocaleList(R: TJsRealm; Locales: TJsValue; out List: TStringArray): Boolean;
{ ResolveLocale: Matcher is ignored (best fit is the lookup); Options the
  values the options asked for. }
function ResolveLocale(const Requested: TStringArray; const Options: TKeyValues; Keys: TRelevantKeys): TResolvedLocale;
{ The values a data locale supports for a key, the default first. }
function KeyLocaleData(Key: TRelevantKey; const DataLocale: string): TStringArray;
{ The collations some locale has (Intl.supportedValuesOf). }
function AvailableCollations: TStringArray;
{ SupportedLocales (the supportedLocalesOf of every service). }
function SupportedLocalesOf(R: TJsRealm; Locales, OptionsValue: TJsValue): TJsValue;
{ The localeMatcher option, read and checked. }
function ReadLocaleMatcher(R: TJsRealm; Options: TJsObject): Boolean;
{ The tag without its -u- extension. }
function RemoveUnicodeExtension(const Tag: string): string;
{ BestAvailableLocale ('' when none). }
function BestAvailableLocale(const Candidate: string): string;
{ Whether Value is a "type" of a Unicode extension (3 to 8 alphanumerics,
  in hyphenated parts). }
function IsUnicodeType(const Value: string): Boolean;
{ The canonical form of a value given as an option for a key (lower case,
  the aliases of CLDR). }
function CanonicalizeKeyValue(Key: TRelevantKey; const Value: string): string;
{ Whether a numbering system has simple digits (or is latn). }
function IsKnownNumberingSystem(const Name: string): Boolean;

implementation

uses
  Js.Strings,
  Js.Conversions,
  Js.Operations,
  Js.Intl.Tables,
  Js.Intl.LanguageTags,
  Js.Intl.LocaleData,
  Js.Intl.Options,
  Js.Intl.Objects,
  Js.IntlData.Tags,
  Js.IntlData.Values;

function IsUnicodeType(const Value: string): Boolean;
begin
  Result := IsUnicodeTypeSequence(Value);
end;

function CanonicalizeKeyValue(Key: TRelevantKey; const Value: string): string;
var
  Replacement: string;
begin
  Result := LowerCase(Value);
  if FindTableValue(KeywordValueAliases, RelevantKeyNames[Key] + ':' + Result, Replacement) then
    Result := Replacement;
end;

function IsKnownNumberingSystem(const Name: string): Boolean;
var
  Digits: string;
begin
  Result := (Name = 'latn') or FindTableValue(NumberingSystems, Name, Digits);
end;

function CanonicalizeLocaleList(R: TJsRealm; Locales: TJsValue; out List: TStringArray): Boolean;
var
  Source: TJsObject;
  Count, Index: Int64;
  Key, Item: TJsValue;
  Present: Integer;
  Tag, Canonical: string;
  Seen: Boolean;
  Other: Integer;
begin
  List := nil;
  if Locales = JsUndefined then
    Exit(True);
  if JsIsString(Locales) or (JsIsObject(Locales) and (JsAsObject(Locales) is TIntlLocale)) then
  begin
    Source := R.NewArray(0);
    TJsArray(Source).CreateDataProperty(R, JsInteger(0), Locales);
  end
  else
  begin
    Item := ToObject(R, Locales);
    if Item = JsException then
      Exit(False);
    Source := JsAsObject(Item);
  end;
  if not LengthOfArrayLike(R, Source, Count) then
    Exit(False);
  Index := 0;
  while Index < Count do
  begin
    Key := IndexKey(R, Index);
    Present := Source.HasProperty(R, Key);
    if Present < 0 then
      Exit(False);
    if Present > 0 then
    begin
      Item := Source.Get(R, Key, JsObjectValue(Source));
      if Item = JsException then
        Exit(False);
      if not JsIsString(Item) and not JsIsObject(Item) then
      begin
        R.ThrowTypeError('Language ID should be string or object.');
        Exit(False);
      end;
      if JsIsObject(Item) and (JsAsObject(Item) is TIntlLocale) then
        Tag := TIntlLocale(JsAsObject(Item)).Text
      else
      begin
        Item := ToStringValue(R, Item);
        if Item = JsException then
          Exit(False);
        Tag := ValueText(R, Item);
      end;
      if not CanonicalizeTagText(Tag, Canonical) then
      begin
        R.ThrowRangeError('Incorrect locale information provided');
        Exit(False);
      end;
      Seen := False;
      for Other := 0 to High(List) do
        if List[Other] = Canonical then
          Seen := True;
      if not Seen then
      begin
        SetLength(List, Length(List) + 1);
        List[High(List)] := Canonical;
      end;
    end;
    Inc(Index);
  end;
  Result := True;
end;

function RemoveUnicodeExtension(const Tag: string): string;
var
  Parsed: TLanguageTag;
begin
  if Pos('-u-', Tag) = 0 then
    Exit(Tag);
  if not ParseLanguageTag(Tag, Parsed) then
    Exit(Tag);
  Parsed.HasUnicodeExtension := False;
  Parsed.Attributes := nil;
  Parsed.Keywords := nil;
  Result := LanguageTagText(Parsed);
end;

function BestAvailableLocale(const Candidate: string): string;
var
  Text: string;
  Position: Integer;
begin
  Text := Candidate;
  while True do
  begin
    if IsAvailableLocale(Text) then
      Exit(Text);
    Position := Length(Text);
    while (Position > 0) and (Text[Position] <> '-') do
      Dec(Position);
    if Position = 0 then
      Exit('');
    if (Position >= 3) and (Text[Position - 2] = '-') then
      Dec(Position, 2);
    Text := Copy(Text, 1, Position - 1);
  end;
end;

procedure AddValue(var List: TStringArray; const Value: string);
begin
  SetLength(List, Length(List) + 1);
  List[High(List)] := Value;
end;

function LanguageOf(const DataLocale: string): string;
var
  Split: Integer;
begin
  Split := Pos('-', DataLocale);
  if Split = 0 then
    Result := DataLocale
  else
    Result := Copy(DataLocale, 1, Split - 1);
end;

function AvailableCollations: TStringArray;
begin
  Result := nil;
  AddValue(Result, 'emoji');
  AddValue(Result, 'eor');
  AddValue(Result, 'phonebk');
  AddValue(Result, 'pinyin');
  AddValue(Result, 'stroke');
  AddValue(Result, 'trad');
  AddValue(Result, 'unihan');
  AddValue(Result, 'zhuyin');
end;

function KeyLocaleData(Key: TRelevantKey; const DataLocale: string): TStringArray;
var
  Index: Integer;
  Name, Digits, Native, Language: string;
begin
  Result := nil;
  case Key of
    rkCalendar:
      begin
        AddValue(Result, 'gregory');
        for Index := 0 to High(SupportedCalendars) do
          if SupportedCalendars[Index] <> 'gregory' then
            AddValue(Result, SupportedCalendars[Index]);
      end;
    rkCollation:
      begin
        AddValue(Result, '');
        AddValue(Result, 'emoji');
        AddValue(Result, 'eor');
        Language := LanguageOf(DataLocale);
        if Language = 'de' then
          AddValue(Result, 'phonebk')
        else if Language = 'es' then
          AddValue(Result, 'trad')
        else if Language = 'zh' then
        begin
          AddValue(Result, 'pinyin');
          AddValue(Result, 'stroke');
          AddValue(Result, 'unihan');
          AddValue(Result, 'zhuyin');
        end;
      end;
    rkHourCycle:
      begin
        AddValue(Result, '');
        AddValue(Result, 'h11');
        AddValue(Result, 'h12');
        AddValue(Result, 'h23');
        AddValue(Result, 'h24');
      end;
    rkCaseFirst:
      begin
        AddValue(Result, 'false');
        AddValue(Result, 'lower');
        AddValue(Result, 'upper');
      end;
    rkNumeric:
      begin
        AddValue(Result, 'false');
        AddValue(Result, 'true');
      end;
    rkNumberingSystem:
      begin
        Native := LocaleText(DataLocale, 'n.ns');
        if (Native = '') or not IsKnownNumberingSystem(Native) then
          Native := 'latn';
        AddValue(Result, Native);
        if Native <> 'latn' then
          AddValue(Result, 'latn');
        for Index := 0 to High(NumberingSystems) do
        begin
          SplitEntry(NumberingSystems[Index], Name, Digits);
          if (Name <> Native) and (Name <> 'latn') then
            AddValue(Result, Name);
        end;
      end;
  end;
end;

function Holds(const List: TStringArray; const Value: string): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(List) do
    if List[Index] = Value then
      Exit(True);
  Result := False;
end;

function ResolveLocale(const Requested: TStringArray; const Options: TKeyValues; Keys: TRelevantKeys): TResolvedLocale;
var
  Index: Integer;
  Found, NoExtension: string;
  Requests: TLanguageTag;
  HasRequests: Boolean;
  Key: TRelevantKey;
  Supported: TStringArray;
  Value, Requested_, OptionText: string;
  Keyword: Boolean;
  Final: TLanguageTag;
  KeywordValues: TKeyValues;
  KeywordPresent: array[TRelevantKey] of Boolean;
begin
  Found := '';
  HasRequests := False;
  for Index := 0 to High(Requested) do
  begin
    NoExtension := RemoveUnicodeExtension(Requested[Index]);
    Found := BestAvailableLocale(NoExtension);
    if Found <> '' then
    begin
      HasRequests := (NoExtension <> Requested[Index]) and ParseLanguageTag(Requested[Index], Requests);
      Break;
    end;
  end;
  if Found = '' then
    Found := DefaultLocale;
  Result.Locale := Found;
  Result.DataLocale := AvailableLocaleData(Found);
  if Result.DataLocale = '' then
    Result.DataLocale := DataLocaleOf(Found);
  for Key := Low(TRelevantKey) to High(TRelevantKey) do
  begin
    Result.Values[Key] := '';
    KeywordValues[Key] := '';
    KeywordPresent[Key] := False;
    if not (Key in Keys) then
      Continue;
    Supported := KeyLocaleData(Key, Result.DataLocale);
    Value := Supported[0];
    Keyword := False;
    if HasRequests and FindKeyword(Requests, RelevantKeyNames[Key], Requested_) then
    begin
      if Requested_ <> '' then
      begin
        if Holds(Supported, Requested_) then
        begin
          Value := Requested_;
          Keyword := True;
          KeywordValues[Key] := Value;
        end;
      end
      else if Holds(Supported, 'true') then
      begin
        Value := 'true';
        Keyword := True;
        KeywordValues[Key] := '';
      end;
    end;
    OptionText := Options[Key];
    if OptionText = NullKeyValue then
    begin
      if Value <> Supported[0] then
      begin
        Value := Supported[0];
        Keyword := False;
      end;
      { A keyword that is the null value itself is dropped too. }
      Keyword := False;
    end
    else if OptionText <> '' then
    begin
      OptionText := CanonicalizeKeyValue(Key, OptionText);
      if (OptionText <> Value) and Holds(Supported, OptionText) then
      begin
        Value := OptionText;
        Keyword := False;
      end;
    end;
    KeywordPresent[Key] := Keyword;
    Result.Values[Key] := Value;
  end;
  Final := Default(TLanguageTag);
  if ParseLanguageTag(Found, Final) then
  begin
    for Key := Low(TRelevantKey) to High(TRelevantKey) do
      if KeywordPresent[Key] then
        SetKeyword(Final, RelevantKeyNames[Key], KeywordValues[Key]);
    if Final.HasUnicodeExtension then
    begin
      CanonicalizeLanguageTag(Final);
      Result.Locale := LanguageTagText(Final);
    end;
  end;
end;

function ReadLocaleMatcher(R: TJsRealm; Options: TJsObject): Boolean;
var
  Matcher: string;
begin
  Result := GetStringOption(R, Options, 'localeMatcher', ['lookup', 'best fit'], 'best fit', Matcher);
end;

function SupportedLocalesOf(R: TJsRealm; Locales, OptionsValue: TJsValue): TJsValue;
var
  List: TStringArray;
  Options: TJsObject;
  Output: TJsArray;
  Index, Count: Integer;
begin
  if not CanonicalizeLocaleList(R, Locales, List) then
    Exit(JsException);
  if not CoerceOptionsToObject(R, OptionsValue, Options) then
    Exit(JsException);
  if not ReadLocaleMatcher(R, Options) then
    Exit(JsException);
  Output := R.NewArray(0);
  Count := 0;
  for Index := 0 to High(List) do
    if BestAvailableLocale(RemoveUnicodeExtension(List[Index])) <> '' then
    begin
      Output.CreateDataProperty(R, JsInteger(Count), R.NewString(List[Index]));
      Inc(Count);
    end;
  Result := JsObjectValue(Output);
end;

end.
