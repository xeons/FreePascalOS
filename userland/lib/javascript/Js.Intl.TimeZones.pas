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
  Time zones for DateTimeFormat (ECMA-402 6.5): the IANA names CLDR
  knows (case-insensitive, given back in their own case), UTC offsets
  ("+05:30"), the default zone (the platform's, Js.Platform), the offset
  of a zone at a moment (offset zones and the Etc/GMT zones are fixed;
  named zones come from the time zone database files Temporal reads,
  else from the platform when it knows them, else UTC), and
  the names shown for timeZoneName.
}
unit Js.Intl.TimeZones;

{$mode objfpc}{$H+}

interface

{ An offset time zone in the form "+HH:MM" ('' when Text is not one of
  the offsets ECMA-402 takes: ±HH, ±HHMM or ±HH:MM). }
function OffsetTimeZoneText(const Text: string): string;
{ The time zone named by Text, in its own case; False when not known. }
function ResolveTimeZoneName(const Text: string; out Identifier: string): Boolean;
{ The primary identifier of a zone (UTC for its links). }
function PrimaryTimeZone(const Identifier: string): string;
function DefaultTimeZone: string;
{ The offset of the zone at a UTC moment, in minutes. }
function TimeZoneOffsetMinutes(const Identifier: string; UtcMilliseconds: Double): Integer;
{ The text of an offset in a locale (GMT-5, GMT-05:00, UTC). Style is the
  timeZoneName option. }
function TimeZoneDisplayName(const DataLocale, Identifier, Style: string; OffsetMinutes: Integer): string;

implementation

uses
  SysUtils,
  Math,
  Js.Platform,
  Js.Intl.Tables,
  Js.Intl.LocaleData,
  Js.IntlData.Values,
  Js.Builtins.Temporal.ZoneInfo;

function IsDigits(const Text: string): Boolean;
var
  Index: Integer;
begin
  for Index := 1 to Length(Text) do
    if not (Text[Index] in ['0'..'9']) then
      Exit(False);
  Result := Text <> '';
end;

function OffsetTimeZoneText(const Text: string): string;
var
  Hours, Minutes: string;
  Body: string;
begin
  Result := '';
  if (Length(Text) < 3) or not (Text[1] in ['+', '-']) then
    Exit;
  Body := Copy(Text, 2, MaxInt);
  case Length(Body) of
    2:
      begin
        Hours := Body;
        Minutes := '00';
      end;
    4:
      begin
        Hours := Copy(Body, 1, 2);
        Minutes := Copy(Body, 3, 2);
      end;
    5:
      begin
        if Body[3] <> ':' then
          Exit;
        Hours := Copy(Body, 1, 2);
        Minutes := Copy(Body, 4, 2);
      end;
  else
    Exit;
  end;
  if not IsDigits(Hours) or not IsDigits(Minutes) or (StrToInt(Hours) > 23) or (StrToInt(Minutes) > 59) then
    Exit;
  if (Hours = '00') and (Minutes = '00') then
    Exit('+00:00');
  Result := Text[1] + Hours + ':' + Minutes;
end;

function ResolveTimeZoneName(const Text: string; out Identifier: string): Boolean;
var
  Primary: string;
begin
  Result := FindTableValueIgnoringCase(TimeZoneIdentifiers, Text, Identifier, Primary);
end;

function PrimaryTimeZone(const Identifier: string): string;
var
  Name: string;
begin
  if not FindTableValueIgnoringCase(TimeZoneIdentifiers, Identifier, Name, Result) then
    Result := Identifier;
end;

function DefaultTimeZone: string;
var
  Name: string;
begin
  Result := 'UTC';
  if Assigned(JsZoneIdentifier) then
  begin
    Name := JsZoneIdentifier();
    if (Name <> '') and ResolveTimeZoneName(Name, Result) then
      Exit;
    Result := 'UTC';
  end;
end;

function TimeZoneOffsetMinutes(const Identifier: string; UtcMilliseconds: Double): Integer;
var
  Primary, Spelled: string;
  Zone: TZoneInfo;
  Offset: Double;
  Sign: Integer;
begin
  if (Identifier <> '') and (Identifier[1] in ['+', '-']) then
  begin
    Sign := 1;
    if Identifier[1] = '-' then
      Sign := -1;
    Exit(Sign * (StrToInt(Copy(Identifier, 2, 2)) * 60 + StrToInt(Copy(Identifier, 5, 2))));
  end;
  Primary := PrimaryTimeZone(Identifier);
  if Primary = 'UTC' then
    Exit(0);
  { Etc/GMT+5 is five hours west. }
  if (Copy(Primary, 1, 7) = 'Etc/GMT') and (Length(Primary) > 8) then
  begin
    Sign := -1;
    if Primary[8] = '-' then
      Sign := 1;
    Exit(Sign * 60 * StrToIntDef(Copy(Primary, 9, MaxInt), 0));
  end;
  { The time zone database, when the platform has its files. }
  if FindTimeZoneName(Identifier, Spelled) then
  begin
    Zone := GetZoneInfo(Spelled);
    if Zone <> nil then
      Exit(Round(Zone.OffsetAt(Floor(UtcMilliseconds / 1000)) / 60));
  end;
  if Assigned(JsNamedZoneOffset) and JsNamedZoneOffset(Identifier, UtcMilliseconds, Offset) then
    Exit(Round(Offset / 60000));
  if Assigned(JsNamedZoneOffset) and (Primary <> Identifier) and JsNamedZoneOffset(Primary, UtcMilliseconds, Offset)
    then
    Exit(Round(Offset / 60000));
  if Assigned(JsZoneIdentifier) and (Identifier = DefaultTimeZone) and Assigned(JsLocalOffset) then
    Exit(Round(JsLocalOffset(UtcMilliseconds) / 60000));
  Result := 0;
end;

function TwoDigitText(Value: Integer): string;
begin
  Result := IntToStr(Value);
  if Length(Result) < 2 then
    Result := '0' + Result;
end;

function TimeZoneDisplayName(const DataLocale, Identifier, Style: string; OffsetMinutes: Integer): string;
var
  HourFormat, Pattern, Offset: string;
  Split, Hours, Minutes: Integer;
  Long: Boolean;
begin
  Long := (Style = 'long') or (Style = 'longOffset') or (Style = 'longGeneric');
  if ((Style = 'short') or (Style = 'long')) and (PrimaryTimeZone(Identifier) = 'UTC') then
  begin
    if Long and FindLocaleText(DataLocale, 'tz.utc.l', Result) then
      Exit;
    if FindLocaleText(DataLocale, 'tz.utc.s', Result) then
      Exit;
  end;
  if OffsetMinutes = 0 then
  begin
    Result := LocaleText(DataLocale, 'tz.gmt0');
    if Result = '' then
      Result := 'GMT';
    Exit;
  end;
  HourFormat := LocaleText(DataLocale, 'tz.hour');
  if HourFormat = '' then
    HourFormat := '+HH:mm;-HH:mm';
  Split := Pos(';', HourFormat);
  if OffsetMinutes > 0 then
    HourFormat := Copy(HourFormat, 1, Split - 1)
  else
    HourFormat := Copy(HourFormat, Split + 1, MaxInt);
  Hours := Abs(OffsetMinutes) div 60;
  Minutes := Abs(OffsetMinutes) mod 60;
  if Long then
    Offset := StringReplace(StringReplace(HourFormat, 'HH', TwoDigitText(Hours), []), 'mm', TwoDigitText(Minutes), [])
  else
  begin
    { The short form: the hour without its zero, the minutes only when
      there are some. }
    Offset := HourFormat;
    if Minutes = 0 then
    begin
      Split := Pos('mm', Offset);
      Offset := Copy(Offset, 1, Split - 2) + Copy(Offset, Split + 2, MaxInt);
    end
    else
      Offset := StringReplace(Offset, 'mm', TwoDigitText(Minutes), []);
    Offset := StringReplace(Offset, 'HH', IntToStr(Hours), []);
  end;
  Pattern := LocaleText(DataLocale, 'tz.gmt');
  if Pattern = '' then
    Pattern := 'GMT{0}';
  Result := StringReplace(Pattern, '{0}', Offset, []);
end;

end.
