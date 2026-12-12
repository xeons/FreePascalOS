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
  The locale data of Js.IntlData.Locales: a text per locale and path,
  looked up in the locale and then in its parents up to the root.

  The paths (CLDR's names in brackets):
    n.dec n.grp n.pct n.plus n.minus n.exp n.nan n.inf n.approx n.tsep
        number symbols (latn), n.<system>.dec... those of the native
        digits; n.ns the default numbering system, n.mingrp the
        minimum grouping digits;
    p.dec p.pct p.sci p.cur p.acc p.cur.alpha p.acc.alpha p.cur.none
        number patterns (standard, accounting, alphaNextToNumber,
        noCurrency), p.cur.ins the currency spacing, p.curunit.<count>
        the pattern of a currency name;
    c.s|c.l|c.c.<exponent>.<count>  compact patterns (short, long,
        currency short);
    cur.<code>.sym|nar|name|<count>  currency symbols and names;
    u.l|s|n.<unit>.<count>|per  unit patterns, u.l|s|n.per the compound
        pattern, u.d.hm|hms|ms duration patterns;
    l.conj|disj|unit.l|s|n.start|middle|end|2  list patterns;
    r.<unit>.l|s|n.<offset>|f.<count>|p.<count>  relative times;
    f.<field>.l|s|n  date field names;
    g.M|E.f|s.a|w|n|s.<item>  month and weekday names (format and
        stand-alone contexts; stand-alone falls back to format),
        g.B.f.<width>.<period> day periods, g.G.w|a|n.<era> eras,
        g.df|tf|dtf|dta.<style> date, time, date-time and "at" patterns,
        g.af.<skeleton> the available formats, g.if.<skeleton>.<field>
        interval formats, g.iff the interval fallback; x. the same for
        the generic (era) calendar, k<calendar>. month and era names of
        the other calendars;
    tz.gmt tz.gmt0 tz.hour tz.utc.l tz.utc.s  time zone names;
    dn.lang|reg|scr|var|cal.<code>  display names, dn.pat dn.sep
        dn.key the locale display patterns.
}
unit Js.Intl.LocaleData;

{$mode objfpc}{$H+}

interface

uses
  SysUtils;

{ The data locale of an available locale ('' when it is not one). }
function AvailableLocaleData(const Locale: string): string;
function IsAvailableLocale(const Locale: string): Boolean;
{ The data locale of any language id: the available one it resolves
  to, by removing subtags; "root" at the end. }
function DataLocaleOf(const Locale: string): string;
{ The text at Path for a data locale, inherited from its parents; ''
  (and False) when none has it. }
function LocaleText(const DataLocale, Path: string): string;
function FindLocaleText(const DataLocale, Path: string; out Text: string): Boolean;
function ParentDataLocale(const DataLocale: string): string;
{ The paths under Prefix that a data locale or its parents have, without
  the prefix. }
function LocaleKeys(const DataLocale, Prefix: string): TStringArray;

implementation

uses
  Js.Intl.Tables,
  Js.IntlData.Locales;

function AvailableLocaleData(const Locale: string): string;
begin
  if not FindTableValue(AvailableLocales, Locale, Result) then
    Result := '';
end;

function IsAvailableLocale(const Locale: string): Boolean;
begin
  Result := TableHolds(AvailableLocales, Locale);
end;

function DataLocaleOf(const Locale: string): string;
var
  Candidate: string;
  Position: Integer;
begin
  Candidate := Locale;
  while Candidate <> '' do
  begin
    Result := AvailableLocaleData(Candidate);
    if Result <> '' then
      Exit;
    Position := Length(Candidate);
    while (Position > 0) and (Candidate[Position] <> '-') do
      Dec(Position);
    if Position = 0 then
      Break;
    Candidate := Copy(Candidate, 1, Position - 1);
  end;
  Result := 'root';
end;

function ParentDataLocale(const DataLocale: string): string;
begin
  if (DataLocale = 'root') or not FindTableValue(LocaleParents, DataLocale, Result) then
    Result := '';
end;

function FindLocaleText(const DataLocale, Path: string; out Text: string): Boolean;
var
  Chain: string;
begin
  Chain := DataLocale;
  if Chain = '' then
    Chain := 'root';
  while Chain <> '' do
  begin
    if FindTableValue(LocaleData, Chain + ':' + Path, Text) then
      Exit(True);
    Chain := ParentDataLocale(Chain);
  end;
  Text := '';
  Result := False;
end;

function LocaleText(const DataLocale, Path: string): string;
begin
  FindLocaleText(DataLocale, Path, Result);
end;

function LocaleKeys(const DataLocale, Prefix: string): TStringArray;
var
  Chain: string;
  Keys: TStringArray;
  Index, Other: Integer;
  Seen: Boolean;
begin
  Result := nil;
  Chain := DataLocale;
  if Chain = '' then
    Chain := 'root';
  while Chain <> '' do
  begin
    Keys := TableKeysWithPrefix(LocaleData, Chain + ':' + Prefix);
    for Index := 0 to High(Keys) do
    begin
      Seen := False;
      for Other := 0 to High(Result) do
        if Result[Other] = Keys[Index] then
        begin
          Seen := True;
          Break;
        end;
      if not Seen then
      begin
        SetLength(Result, Length(Result) + 1);
        Result[High(Result)] := Keys[Index];
      end;
    end;
    Chain := ParentDataLocale(Chain);
  end;
end;

end.
