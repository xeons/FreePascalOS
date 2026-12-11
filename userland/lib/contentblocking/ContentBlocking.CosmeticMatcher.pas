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

  The filter semantics are translated from uBlock Origin
  (https://github.com/gorhill/uBlock), Copyright (C) 2014-present
  Raymond Hill, under the GNU General Public License version 3.
}

{
  The extended filters for a page: what the image files under the page's
  hostname, each of its parent domains, its entities ("example.*") and
  "*" (every site), less the exceptions filed there ("#@#" with the same
  body; an exception under "*" cancels the filter everywhere).

  Generic hiding filters ("##.ad" with no site) are not here: the
  generic selectors serve every page alike (GenericHidingCss), except the
  ones a page's exceptions name (GenericExceptions).
}
unit ContentBlocking.CosmeticMatcher;

{$mode objfpc}
{$H+}

interface

uses
  ContentBlocking.Images;

type
  TCosmeticStrings = array of string;

  TPageFilters = record
    { CSS selectors to hide. }
    Hide: TCosmeticStrings;
    { "selector:style(declarations)" bodies. }
    Styles: TCosmeticStrings;
    { Procedural selectors (":has-text()", ":upward()"...). }
    Procedural: TCosmeticStrings;
    { Scriptlet calls: "name, argument, ...". }
    Scriptlets: TCosmeticStrings;
    { Whether each scriptlet call came from a trusted list. }
    ScriptletsTrusted: array of Boolean;
    { HTML filter selectors ("##^"), applied before the parser builds. }
    HtmlFilters: TCosmeticStrings;
    { Response headers to remove ("##^responseheader(name)"). }
    ResponseHeaders: TCosmeticStrings;
    { Generic selectors this page excepts ("site#@#.ad"). }
    GenericExceptions: TCosmeticStrings;
  end;

{ The extended filters of the page whose hostname is Hostname. }
procedure FiltersForPage(Image: TFilterImage; const Hostname: string; out Filters: TPageFilters);
{ The same for a frame inside pages of Ancestors (hostnames, nearest
  first): it also gets the scriptlets filed as "ancestor>>##+js(...)"
  (uBO's scriptletDB retrieve with request.ancestors). }
procedure FiltersForPage(Image: TFilterImage; const Hostname: string; const Ancestors: array of string;
  out Filters: TPageFilters);
{ Every generic selector as a rule hiding it (one rule each: a selector
  the engine rejects drops its rule only), less Excepted. }
function GenericHidingCss(Image: TFilterImage; const Excepted: TCosmeticStrings): string;
{ CSS hiding Selectors, and applying the ":style()" Styles. }
function SpecificCss(const Selectors, Styles: TCosmeticStrings): string;

implementation

uses
  SysUtils,
  ContentBlocking.Hashing,
  ContentBlocking.ImageFormat,
  ContentBlocking.Hostnames,
  ContentBlocking.StringSets,
  ContentBlocking.CosmeticCompiler;

procedure AddString(var List: TCosmeticStrings; const Text: string);
begin
  SetLength(List, Length(List) + 1);
  List[High(List)] := Text;
end;

{ The keys the page's records are filed under: its hostname and parent
  domains, its entities, and "*". }
procedure PageKeys(const Hostname: string; out Keys: TCosmeticStrings);
var
  Index: Integer;
  Domain, Entity: string;
begin
  Keys := nil;
  AddString(Keys, '*');
  if Hostname = '' then
    Exit;
  Index := 1;
  while Index <= Length(Hostname) do
  begin
    AddString(Keys, Copy(Hostname, Index, MaxInt));
    while (Index <= Length(Hostname)) and (Hostname[Index] <> '.') do
      Inc(Index);
    Inc(Index);
  end;
  Domain := DomainOfHostname(Hostname);
  Entity := EntityOfHostname(Hostname, Domain);
  Index := 1;
  while (Entity <> '') and (Index <= Length(Entity)) do
  begin
    AddString(Keys, Copy(Entity, Index, MaxInt));
    while (Index <= Length(Entity)) and (Entity[Index] <> '.') do
      Inc(Index);
    Inc(Index);
    { Up to the registrable domain's entity ("example.*"), not "*". }
    if Copy(Entity, Index, MaxInt) = '*' then
      Break;
  end;
end;

{ An ancestor's keys: its hostname and parent domains and its entity,
  each followed by ">>". }
procedure AddAncestorKeys(const Hostname: string; var Keys: TCosmeticStrings);
var
  Own: TCosmeticStrings;
  Index: Integer;
begin
  PageKeys(LowerAscii(Hostname), Own);
  for Index := 0 to High(Own) do
    if Own[Index] <> '*' then
      AddString(Keys, Own[Index] + '>>');
end;

procedure FiltersForPage(Image: TFilterImage; const Hostname: string; out Filters: TPageFilters);
begin
  FiltersForPage(Image, Hostname, [], Filters);
end;

procedure FiltersForPage(Image: TFilterImage; const Hostname: string; const Ancestors: array of string;
  out Filters: TPageFilters);
var
  Keys: TCosmeticStrings;
  FirstAncestorKey: Integer;
  Exceptions, Seen: TStringSet;
  Pass, KeyIndex: Integer;
  Item: Int64;
  Items: TSlotItems;
  Rec: PImageCosmetic;
  Body, Tag: string;
begin
  Filters := Default(TPageFilters);
  if (Image = nil) or (Image.Header^.CosmeticSlotCount = 0) then
    Exit;
  PageKeys(LowerAscii(Hostname), Keys);
  FirstAncestorKey := Length(Keys);
  for KeyIndex := 0 to High(Ancestors) do
    if Ancestors[KeyIndex] <> '' then
      AddAncestorKeys(Ancestors[KeyIndex], Keys);
  Exceptions := TStringSet.Create;
  Seen := TStringSet.Create;
  try
    { The exceptions first, then the filters they do not cancel. }
    for Pass := 0 to 1 do
      for KeyIndex := 0 to High(Keys) do
      begin
        if not Image.FindItems(SectionCosmeticTable, CosmeticKey(Keys[KeyIndex]), Items) then
          Continue;
        for Item := 0 to Int64(Items.Count) - 1 do
        begin
          Rec := Image.Cosmetic(Items.Get(Item));
          { Only scriptlets are filed under an ancestor. }
          if (KeyIndex >= FirstAncestorKey) and (Rec^.Kind <> CosmeticScriptlet) then
            Continue;
          Body := Image.Text(Rec^.Body);
          Tag := IntToStr(Rec^.Kind) + ':' + Body;
          if (Rec^.Flags and CosmeticFlagException) <> 0 then
          begin
            if Pass = 0 then
            begin
              Exceptions.Add(Tag);
              { A page's exception of a generic selector. }
              if (Rec^.Kind = CosmeticHide) and (Keys[KeyIndex] <> '*') then
                AddString(Filters.GenericExceptions, Body);
            end;
            Continue;
          end;
          if (Pass = 0) or Exceptions.Contains(Tag) or not Seen.Add(Tag) then
            Continue;
          case Rec^.Kind of
            CosmeticHide: AddString(Filters.Hide, Body);
            CosmeticStyle: AddString(Filters.Styles, Body);
            CosmeticProcedural: AddString(Filters.Procedural, Body);
            CosmeticScriptlet:
              begin
                AddString(Filters.Scriptlets, Body);
                SetLength(Filters.ScriptletsTrusted, Length(Filters.Scriptlets));
                Filters.ScriptletsTrusted[High(Filters.ScriptletsTrusted)] := (Rec^.Flags and CosmeticFlagTrusted) <> 0;
              end;
            CosmeticHtml: AddString(Filters.HtmlFilters, Body);
            CosmeticResponseHeader: AddString(Filters.ResponseHeaders, Body);
          end;
        end;
      end;
    { "#@#+js()" with no arguments cancels every scriptlet of the page. }
    if Exceptions.Contains(IntToStr(CosmeticScriptlet) + ':') then
    begin
      Filters.Scriptlets := nil;
      Filters.ScriptletsTrusted := nil;
    end;
  finally
    Seen.Free;
    Exceptions.Free;
  end;
end;

{ A selector is put in a rule of its own only when it cannot close the
  rule early or open another one. }
function IsSafeSelector(const Selector: string): Boolean;
begin
  Result := (Selector <> '') and (Pos('{', Selector) = 0) and (Pos('}', Selector) = 0) and
    (Pos('/*', Selector) = 0) and (Pos('@', Selector) <> 1) and (Pos(';', Selector) = 0);
end;

function GenericHidingCss(Image: TFilterImage; const Excepted: TCosmeticStrings): string;
var
  Builder: TStringBuilder;
  Skip: TStringSet;
  Index: Int64;
  Selector: string;
begin
  Result := '';
  if Image = nil then
    Exit;
  Skip := TStringSet.Create;
  Builder := TStringBuilder.Create;
  try
    for Index := 0 to High(Excepted) do
      Skip.Add(Excepted[Index]);
    for Index := 0 to Int64(Image.GenericSelectorCount) - 1 do
    begin
      Selector := Image.Text(Image.Cosmetic(Image.GenericSelector(Index))^.Body);
      if not IsSafeSelector(Selector) or ((Skip.Count > 0) and Skip.Contains(Selector)) then
        Continue;
      Builder.Append(Selector);
      Builder.Append('{display:none!important}'#10);
    end;
    Result := Builder.ToString;
  finally
    Builder.Free;
    Skip.Free;
  end;
end;

function SpecificCss(const Selectors, Styles: TCosmeticStrings): string;
var
  Index, Place: Integer;
  Body, Declarations: string;
begin
  Result := '';
  for Index := 0 to High(Selectors) do
    if IsSafeSelector(Selectors[Index]) then
      Result := Result + Selectors[Index] + '{display:none!important}'#10;
  for Index := 0 to High(Styles) do
  begin
    Body := Styles[Index];
    Place := Pos(':style(', Body);
    if (Place <= 1) or (Body[Length(Body)] <> ')') then
      Continue;
    Declarations := Copy(Body, Place + 7, Length(Body) - Place - 7);
    if (Pos('{', Declarations) > 0) or (Pos('}', Declarations) > 0) or (Pos('url(', LowerCase(Declarations)) > 0) or
       not IsSafeSelector(Copy(Body, 1, Place - 1)) then
      Continue;
    Result := Result + Copy(Body, 1, Place - 1) + '{' + Declarations + '}'#10;
  end;
end;

end.
