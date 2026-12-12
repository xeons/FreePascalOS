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
  Intl.ListFormat (ECMA-402 14): the CLDR list patterns (start, middle,
  end and two-element) of the locale for conjunctions, disjunctions and
  unit lists in their three widths; format, formatToParts and
  resolvedOptions. Spanish "y" and "o" become "e" and "u" before the
  sounds that ask for it, as CLDR's list rules say.
}
unit Js.Builtins.IntlListFormat;

{$mode objfpc}{$H+}

interface

uses
  Js.Objects,
  Js.Intl.Objects;

type
  TIntlPartsList = array of TIntlParts;

procedure InstallIntlListFormat(R: TJsRealm; Intl: TJsObject);
{ The parts of a list of formatted elements in a data locale (ListType
  conjunction, disjunction or unit; Style long, short or narrow). }
function JoinListParts(const DataLocale, ListType, Style: string; const Elements: TIntlPartsList): TIntlParts;

implementation

uses
  SysUtils,
  Js.Values,
  Js.Strings,
  Js.Symbols,
  Js.Shapes,
  Js.Runtime,
  Js.Functions,
  Js.Conversions,
  Js.Operations,
  Js.Intl.LocaleData,
  Js.Intl.Locales,
  Js.Intl.Options;

type
  TIntlListFormat = class(TIntlService)
  public
    ListType: string;
    Style: string;
  end;

function WidthKey(const Style: string): string;
begin
  if Style = 'short' then
    Result := 's'
  else if Style = 'narrow' then
    Result := 'n'
  else
    Result := 'l';
end;

function KindKey(const ListType: string): string;
begin
  if ListType = 'disjunction' then
    Result := 'disj'
  else if ListType = 'unit' then
    Result := 'unit'
  else
    Result := 'conj';
end;

{ The pattern for a position, falling back to wider styles. }
function ListPattern(const DataLocale, Kind, Width, Position: string): string;
begin
  if FindLocaleText(DataLocale, 'l.' + Kind + '.' + Width + '.' + Position, Result) then
    Exit;
  if (Width = 'n') and FindLocaleText(DataLocale, 'l.' + Kind + '.s.' + Position, Result) then
    Exit;
  if FindLocaleText(DataLocale, 'l.' + Kind + '.l.' + Position, Result) then
    Exit;
  Result := '{0}, {1}';
end;

{ Spanish: "y" before an "i" sound is "e", "o" before an "o" sound "u". }
function SpanishConjunction(const Literal, Following: string): string;
var
  Lower: string;
begin
  Result := Literal;
  Lower := LowerCase(Following);
  if Pos(' y ', Literal) > 0 then
  begin
    if ((Copy(Lower, 1, 1) = 'i') or (Copy(Lower, 1, 2) = 'hi')) and (Copy(Lower, 1, 3) <> 'hia') and
      (Copy(Lower, 1, 3) <> 'hie') and (Copy(Lower, 1, 3) <> 'hio') and (Copy(Lower, 1, 3) <> 'hiu') then
      Result := StringReplace(Literal, ' y ', ' e ', []);
  end
  else if Pos(' o ', Literal) > 0 then
  begin
    if (Copy(Lower, 1, 1) = 'o') or (Copy(Lower, 1, 2) = 'ho') or (Copy(Lower, 1, 1) = '8') or
      (Copy(Lower, 1, 2) = '11') then
      Result := StringReplace(Literal, ' o ', ' u ', []);
  end;
end;

{ A pattern with its two placeholders applied to two lists of parts. }
function ApplyListPattern(const DataLocale, Pattern: string; const First, Second: TIntlParts;
  const SecondText: string): TIntlParts;
var
  FirstAt, SecondAt: Integer;
  Before, Between, After: string;
begin
  Result := nil;
  FirstAt := Pos('{0}', Pattern);
  SecondAt := Pos('{1}', Pattern);
  Before := Copy(Pattern, 1, FirstAt - 1);
  Between := Copy(Pattern, FirstAt + 3, SecondAt - FirstAt - 3);
  After := Copy(Pattern, SecondAt + 3, MaxInt);
  if Copy(DataLocale, 1, 2) = 'es' then
    Between := SpanishConjunction(Between, SecondText);
  AddPart(Result, 'literal', Before);
  AppendParts(Result, First);
  AddPart(Result, 'literal', Between);
  AppendParts(Result, Second);
  AddPart(Result, 'literal', After);
end;

function ElementParts(const Text: string): TIntlParts;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].PartType := 'element';
  Result[0].Value := Text;
end;

function JoinListParts(const DataLocale, ListType, Style: string; const Elements: TIntlPartsList): TIntlParts;
var
  Index, Count: Integer;
  Kind, Width: string;
begin
  Result := nil;
  Kind := KindKey(ListType);
  Width := WidthKey(Style);
  Count := Length(Elements);
  if Count = 0 then
    Exit;
  if Count = 1 then
    Exit(Elements[0]);
  if Count = 2 then
    Exit(ApplyListPattern(DataLocale, ListPattern(DataLocale, Kind, Width, '2'), Elements[0], Elements[1],
      PartsText(Elements[1])));
  Result := ApplyListPattern(DataLocale, ListPattern(DataLocale, Kind, Width, 'end'), Elements[Count - 2],
    Elements[Count - 1], PartsText(Elements[Count - 1]));
  for Index := Count - 3 downto 1 do
    Result := ApplyListPattern(DataLocale, ListPattern(DataLocale, Kind, Width, 'middle'), Elements[Index], Result,
      PartsText(Elements[Index + 1]));
  Result := ApplyListPattern(DataLocale, ListPattern(DataLocale, Kind, Width, 'start'), Elements[0], Result,
    PartsText(Elements[1]));
end;

function ListFormatConstructor(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Format: TIntlListFormat;
  Requested: TStringArray;
  Options: TJsObject;
  Wanted: TKeyValues;
  Resolved: TResolvedLocale;
  Mark: Integer;
begin
  if NewTarget = JsUndefined then
    Exit(R.ThrowTypeError('Constructor Intl.ListFormat requires ''new'''));
  Format := TIntlListFormat(NewService(R, NewTarget, inIntlListFormatPrototype, TIntlListFormat));
  if Format = nil then
    Exit(JsException);
  Mark := R.Runtime.PushRoot(JsObjectValue(Format));
  try
    if not CanonicalizeLocaleList(R, Arg(Args, ArgCount, 0), Requested) then
      Exit(JsException);
    if not GetOptionsObject(R, Arg(Args, ArgCount, 1), Options) then
      Exit(JsException);
    if not ReadLocaleMatcher(R, Options) then
      Exit(JsException);
    Wanted := Default(TKeyValues);
    Resolved := ResolveLocale(Requested, Wanted, []);
    Format.Locale := Resolved.Locale;
    Format.DataLocale := Resolved.DataLocale;
    if not GetStringOption(R, Options, 'type', ['conjunction', 'disjunction', 'unit'], 'conjunction',
      Format.ListType) then
      Exit(JsException);
    if not GetStringOption(R, Options, 'style', ['long', 'short', 'narrow'], 'long', Format.Style) then
      Exit(JsException);
    Result := JsObjectValue(Format);
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ StringListFromIterable. }
function StringListFromIterable(R: TJsRealm; Value: TJsValue; out Items: TStringArray): Boolean;
var
  Iterator: TJsIteratorRecord;
  Item: TJsValue;
  Mark: Integer;
begin
  Items := nil;
  if Value = JsUndefined then
    Exit(True);
  if not GetIterator(R, Value, False, Iterator) then
    Exit(False);
  Mark := R.Runtime.PushRoot(Iterator.Iterator);
  try
    R.Runtime.PushRoot(Iterator.NextMethod);
    while IteratorStep(R, Iterator, Item) do
    begin
      if not JsIsString(Item) then
      begin
        R.ThrowTypeError('Iterable yielded ' + ValueToPascal(R, Item) + ' which is not a string');
        IteratorClose(R, Iterator.Iterator, True);
        Exit(False);
      end;
      SetLength(Items, Length(Items) + 1);
      Items[High(Items)] := StringToUtf8(R.Heap, JsAsString(Item));
    end;
    Result := not R.Runtime.HasException;
  finally
    R.Runtime.PopRoots(Mark);
  end;
end;

{ format (Magic 0) and formatToParts (1). }
function ListFormatFormat(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Format: TIntlListFormat;
  Items: TStringArray;
  Elements: TIntlPartsList;
  Parts: TIntlParts;
  Index: Integer;
begin
  if not ThisService(R, This, TIntlListFormat, 'Intl.ListFormat.prototype.format', Service) then
    Exit(JsException);
  Format := TIntlListFormat(Service);
  if not StringListFromIterable(R, Arg(Args, ArgCount, 0), Items) then
    Exit(JsException);
  Elements := nil;
  SetLength(Elements, Length(Items));
  for Index := 0 to High(Items) do
    Elements[Index] := ElementParts(Items[Index]);
  Parts := JoinListParts(Format.DataLocale, Format.ListType, Format.Style, Elements);
  if Callee.Magic = 0 then
    Result := R.NewString(PartsText(Parts))
  else
    Result := PartsArray(R, Parts);
end;

function ListFormatResolvedOptions(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
var
  Service: TIntlService;
  Options: TJsObject;
begin
  if not ThisService(R, This, TIntlListFormat, 'Intl.ListFormat.prototype.resolvedOptions', Service) then
    Exit(JsException);
  Options := R.NewPlainObject;
  PutOption(R, Options, 'locale', Service.Locale);
  PutOption(R, Options, 'type', TIntlListFormat(Service).ListType);
  PutOption(R, Options, 'style', TIntlListFormat(Service).Style);
  Result := JsObjectValue(Options);
end;

function ListFormatSupportedLocalesOf(R: TJsRealm; const This: TJsValue; Args: PJsValueArray; ArgCount: Integer;
  Callee: TJsNativeFunction; const NewTarget: TJsValue): TJsValue;
begin
  Result := SupportedLocalesOf(R, Arg(Args, ArgCount, 0), Arg(Args, ArgCount, 1));
end;

procedure InstallIntlListFormat(R: TJsRealm; Intl: TJsObject);
var
  Prototype: TJsObject;
  Constructor_: TJsNativeFunction;
begin
  Prototype := R.NewObject(R.Intrinsics[inObjectPrototype]);
  R.Intrinsics[inIntlListFormatPrototype] := Prototype;
  Constructor_ := DefineConstructor(R, Intl, 'ListFormat', @ListFormatConstructor, 0, Prototype);
  DefineMethod(R, Constructor_, 'supportedLocalesOf', @ListFormatSupportedLocalesOf, 1);
  Prototype.DefineData(R, R.Runtime.SymbolValue(wsToStringTag), R.NewString('Intl.ListFormat'),
    PropertyConfigurable);
  DefineMethod(R, Prototype, 'format', @ListFormatFormat, 1, 0);
  DefineMethod(R, Prototype, 'formatToParts', @ListFormatFormat, 1, 1);
  DefineMethod(R, Prototype, 'resolvedOptions', @ListFormatResolvedOptions, 0);
end;

end.
