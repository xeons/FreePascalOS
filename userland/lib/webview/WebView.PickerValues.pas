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
  The values of the inputs that have pickers ("2026-12-11", "2026-12",
  "2026-W50", "13:45", "2026-12-11T13:45", "#3366cc") and the parts a
  picker shows, ISO weeks, and an accept attribute as a file dialog's
  filter (WebView.FormPickers, WebView.PickerWindows). Plain logic, on
  the host too (make web-ipc-test).
}
unit WebView.PickerValues;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

type
  TFormPickerKind = (FormPickerNone, FormPickerDate, FormPickerMonth, FormPickerWeek, FormPickerTime,
    FormPickerDateTime, FormPickerColor, FormPickerFile);

  TDateParts = record
    Year, Month, Day: LongInt;
  end;

  TTimeParts = record
    Hour, Minute, Second: LongInt;
  end;

{ The picker an input type has (FormPickerNone: none). }
function FormPickerKindOf(const InputTypeName: string): TFormPickerKind;
{ The pickers for text-like fields, which open on a click or Alt+Down
  while the field still takes typing. }
function IsFieldPicker(Kind: TFormPickerKind): Boolean;

function ParseDateValue(const Value: string; out Parts: TDateParts): Boolean;
function DateValueText(constref Parts: TDateParts): string;
function ParseMonthValue(const Value: string; out Year, Month: LongInt): Boolean;
function MonthValueText(Year, Month: LongInt): string;
function ParseWeekValue(const Value: string; out Year, Week: LongInt): Boolean;
function WeekValueText(Year, Week: LongInt): string;
{ The ISO 8601 week of a date (its week-numbering year may differ). }
procedure IsoWeekOfDate(constref Parts: TDateParts; out Year, Week: LongInt);
{ The Monday of an ISO week. }
function MondayOfIsoWeek(Year, Week: LongInt): TDateParts;
function ParseTimeValue(const Value: string; out Parts: TTimeParts): Boolean;
{ Seconds only when they are not 0 or WithSeconds. }
function TimeValueText(constref Parts: TTimeParts; WithSeconds: Boolean): string;
function ParseDateTimeValue(const Value: string; out Date: TDateParts; out Time: TTimeParts): Boolean;
function DateTimeValueText(constref Date: TDateParts; constref Time: TTimeParts; WithSeconds: Boolean): string;
{ A step (seconds) under a minute asks the time picker for seconds. }
function StepWantsSeconds(const Step: string): Boolean;
{ "#rrggbb" as $00RRGGBB and back (False: not a simple colour). }
function ParseColorValue(const Value: string; out Rgb: LongWord): Boolean;
function ColorValueText(Rgb: LongWord): string;

{ An accept attribute ("image/*,.pdf,video/mp4") as a file dialog's
  filter list ("Accepted files|*.png;*.jpg;*.pdf|All files|*"); '' when
  it accepts anything. }
function AcceptFilterList(const Accept: string): string;
{ The media type a file name suggests ('' unknown). }
function MediaTypeOfFileName(const Name: string): string;

implementation

function FormPickerKindOf(const InputTypeName: string): TFormPickerKind;
begin
  case LowerCase(InputTypeName) of
    'date': Result := FormPickerDate;
    'month': Result := FormPickerMonth;
    'week': Result := FormPickerWeek;
    'time': Result := FormPickerTime;
    'datetime-local': Result := FormPickerDateTime;
    'color': Result := FormPickerColor;
    'file': Result := FormPickerFile;
  else
    Result := FormPickerNone;
  end;
end;

function IsFieldPicker(Kind: TFormPickerKind): Boolean;
begin
  Result := Kind in [FormPickerDate, FormPickerMonth, FormPickerWeek, FormPickerTime, FormPickerDateTime];
end;

function DigitsAt(const Text: string; Start, Count: Integer; out Value: LongInt): Boolean;
var
  Index: Integer;
begin
  Value := 0;
  Result := (Start >= 1) and (Start + Count - 1 <= Length(Text));
  if not Result then
    Exit;
  for Index := Start to Start + Count - 1 do
  begin
    if not (Text[Index] in ['0'..'9']) then
      Exit(False);
    Value := Value * 10 + Ord(Text[Index]) - Ord('0');
  end;
end;

function IsLeap(Year: LongInt): Boolean;
begin
  Result := ((Year mod 4 = 0) and (Year mod 100 <> 0)) or (Year mod 400 = 0);
end;

function DaysIn(Year, Month: LongInt): LongInt;
const
  Days: array[1..12] of LongInt = (31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31);
begin
  Result := Days[Month];
  if (Month = 2) and IsLeap(Year) then
    Result := 29;
end;

function Padded(Value, Width: LongInt): string;
begin
  Result := IntToStr(Value);
  while Length(Result) < Width do
    Result := '0' + Result;
end;

function ParseDateValue(const Value: string; out Parts: TDateParts): Boolean;
begin
  Parts := Default(TDateParts);
  Result := (Length(Value) = 10) and (Value[5] = '-') and (Value[8] = '-') and DigitsAt(Value, 1, 4, Parts.Year) and
    DigitsAt(Value, 6, 2, Parts.Month) and DigitsAt(Value, 9, 2, Parts.Day) and (Parts.Year > 0) and
    (Parts.Month in [1..12]) and (Parts.Day >= 1) and (Parts.Day <= DaysIn(Parts.Year, Parts.Month));
end;

function DateValueText(constref Parts: TDateParts): string;
begin
  Result := Padded(Parts.Year, 4) + '-' + Padded(Parts.Month, 2) + '-' + Padded(Parts.Day, 2);
end;

function ParseMonthValue(const Value: string; out Year, Month: LongInt): Boolean;
begin
  Result := (Length(Value) = 7) and (Value[5] = '-') and DigitsAt(Value, 1, 4, Year) and DigitsAt(Value, 6, 2, Month)
    and (Year > 0) and (Month in [1..12]);
end;

function MonthValueText(Year, Month: LongInt): string;
begin
  Result := Padded(Year, 4) + '-' + Padded(Month, 2);
end;

{ Days since 1970-01-01 (proleptic Gregorian). }
function DayNumber(Year, Month, Day: LongInt): LongInt;
var
  Era, YearOfEra, DayOfYear, DayOfEra: LongInt;
begin
  if Month <= 2 then
    Dec(Year);
  if Year >= 0 then
    Era := Year div 400
  else
    Era := (Year - 399) div 400;
  YearOfEra := Year - Era * 400;
  if Month > 2 then
    DayOfYear := (153 * (Month - 3) + 2) div 5 + Day - 1
  else
    DayOfYear := (153 * (Month + 9) + 2) div 5 + Day - 1;
  DayOfEra := YearOfEra * 365 + YearOfEra div 4 - YearOfEra div 100 + DayOfYear;
  Result := Era * 146097 + DayOfEra - 719468;
end;

function DateOfDayNumber(Days: LongInt): TDateParts;
var
  Era, DayOfEra, YearOfEra, DayOfYear, MonthPart: LongInt;
begin
  Days := Days + 719468;
  if Days >= 0 then
    Era := Days div 146097
  else
    Era := (Days - 146096) div 146097;
  DayOfEra := Days - Era * 146097;
  YearOfEra := (DayOfEra - DayOfEra div 1460 + DayOfEra div 36524 - DayOfEra div 146096) div 365;
  DayOfYear := DayOfEra - (365 * YearOfEra + YearOfEra div 4 - YearOfEra div 100);
  MonthPart := (5 * DayOfYear + 2) div 153;
  Result.Day := DayOfYear - (153 * MonthPart + 2) div 5 + 1;
  if MonthPart < 10 then
    Result.Month := MonthPart + 3
  else
    Result.Month := MonthPart - 9;
  Result.Year := YearOfEra + Era * 400;
  if Result.Month <= 2 then
    Inc(Result.Year);
end;

{ 0 Monday .. 6 Sunday (1970-01-01 was a Thursday). }
function IsoWeekday(Days: LongInt): LongInt;
begin
  Result := (Days + 3) mod 7;
  if Result < 0 then
    Inc(Result, 7);
end;

function FirstMondayOf(Year: LongInt): LongInt;
var
  January4: LongInt;
begin
  January4 := DayNumber(Year, 1, 4);
  Result := January4 - IsoWeekday(January4);
end;

function WeeksIn(Year: LongInt): LongInt;
begin
  Result := (FirstMondayOf(Year + 1) - FirstMondayOf(Year)) div 7;
end;

procedure IsoWeekOfDate(constref Parts: TDateParts; out Year, Week: LongInt);
var
  Days: LongInt;
begin
  Days := DayNumber(Parts.Year, Parts.Month, Parts.Day);
  Year := Parts.Year;
  if Days >= FirstMondayOf(Year + 1) then
    Inc(Year)
  else if Days < FirstMondayOf(Year) then
    Dec(Year);
  Week := (Days - FirstMondayOf(Year)) div 7 + 1;
end;

function MondayOfIsoWeek(Year, Week: LongInt): TDateParts;
begin
  Result := DateOfDayNumber(FirstMondayOf(Year) + (Week - 1) * 7);
end;

function ParseWeekValue(const Value: string; out Year, Week: LongInt): Boolean;
begin
  Result := (Length(Value) = 8) and (Value[5] = '-') and (Value[6] in ['W', 'w']) and DigitsAt(Value, 1, 4, Year) and
    DigitsAt(Value, 7, 2, Week) and (Year > 0) and (Week >= 1) and (Week <= WeeksIn(Year));
end;

function WeekValueText(Year, Week: LongInt): string;
begin
  Result := Padded(Year, 4) + '-W' + Padded(Week, 2);
end;

function ParseTimeValue(const Value: string; out Parts: TTimeParts): Boolean;
begin
  Parts := Default(TTimeParts);
  Result := (Length(Value) >= 5) and (Value[3] = ':') and DigitsAt(Value, 1, 2, Parts.Hour) and
    DigitsAt(Value, 4, 2, Parts.Minute) and (Parts.Hour < 24) and (Parts.Minute < 60);
  if Result and (Length(Value) >= 8) and (Value[6] = ':') then
    Result := DigitsAt(Value, 7, 2, Parts.Second) and (Parts.Second < 60)
  else if Result and (Length(Value) <> 5) then
    Result := False;
end;

function TimeValueText(constref Parts: TTimeParts; WithSeconds: Boolean): string;
begin
  Result := Padded(Parts.Hour, 2) + ':' + Padded(Parts.Minute, 2);
  if WithSeconds or (Parts.Second <> 0) then
    Result := Result + ':' + Padded(Parts.Second, 2);
end;

function ParseDateTimeValue(const Value: string; out Date: TDateParts; out Time: TTimeParts): Boolean;
var
  Separator: Integer;
begin
  Separator := Pos('T', Value);
  if Separator = 0 then
    Separator := Pos(' ', Value);
  Result := (Separator = 11) and ParseDateValue(Copy(Value, 1, 10), Date) and
    ParseTimeValue(Copy(Value, 12, MaxInt), Time);
end;

function DateTimeValueText(constref Date: TDateParts; constref Time: TTimeParts; WithSeconds: Boolean): string;
begin
  Result := DateValueText(Date) + 'T' + TimeValueText(Time, WithSeconds);
end;

function StepWantsSeconds(const Step: string): Boolean;
var
  Seconds: Double;
begin
  Result := TryStrToFloat(Step, Seconds, DefaultFormatSettings) and (Seconds > 0) and (Frac(Seconds / 60) <> 0);
end;

function ParseColorValue(const Value: string; out Rgb: LongWord): Boolean;
var
  Index: Integer;
  Digit: LongWord;
begin
  Rgb := 0;
  Result := (Length(Value) = 7) and (Value[1] = '#');
  if not Result then
    Exit;
  for Index := 2 to 7 do
  begin
    case Value[Index] of
      '0'..'9': Digit := Ord(Value[Index]) - Ord('0');
      'a'..'f': Digit := Ord(Value[Index]) - Ord('a') + 10;
      'A'..'F': Digit := Ord(Value[Index]) - Ord('A') + 10;
    else
      Exit(False);
    end;
    Rgb := Rgb * 16 + Digit;
  end;
end;

function ColorValueText(Rgb: LongWord): string;
begin
  Result := '#' + LowerCase(IntToHex(Rgb and $FFFFFF, 6));
end;

{ The extensions of a media type ("image/*": every image's). }
function ExtensionsOfMediaType(const MediaType: string): string;
begin
  case MediaType of
    'image/*': Result := 'png;jpg;jpeg;gif;bmp;webp;svg;ico;tif;tiff;jxl;avif;heic';
    'audio/*': Result := 'wav;mp3;ogg;oga;opus;flac;m4a;aac;weba';
    'video/*': Result := 'mp4;m4v;webm;mkv;ogv;mov;avi';
    'text/*': Result := 'txt;text;md;csv;html;htm;css;js;xml;log';
    'image/png': Result := 'png';
    'image/jpeg': Result := 'jpg;jpeg;jpe';
    'image/gif': Result := 'gif';
    'image/webp': Result := 'webp';
    'image/svg+xml': Result := 'svg';
    'image/bmp': Result := 'bmp';
    'image/avif': Result := 'avif';
    'application/pdf': Result := 'pdf';
    'application/json': Result := 'json';
    'application/zip': Result := 'zip';
    'text/plain': Result := 'txt;text';
    'text/csv': Result := 'csv';
    'text/html': Result := 'html;htm';
    'audio/mpeg': Result := 'mp3';
    'audio/wav': Result := 'wav';
    'audio/ogg': Result := 'ogg;oga;opus';
    'video/mp4': Result := 'mp4;m4v';
    'video/webm': Result := 'webm';
  else
    Result := '';
  end;
end;

function AcceptFilterList(const Accept: string): string;
var
  Items: TStringArray;
  Item, Extensions, Patterns, Pattern: string;
  Index: Integer;
begin
  Patterns := '';
  Items := Accept.Split([',']);
  for Index := 0 to High(Items) do
  begin
    Item := LowerCase(Trim(Items[Index]));
    if Item = '' then
      Continue;
    if Item[1] = '.' then
      Extensions := Copy(Item, 2, MaxInt)
    else
      Extensions := ExtensionsOfMediaType(Item);
    for Pattern in Extensions.Split([';']) do
      if (Pattern <> '') and (Pos('*.' + Pattern + ';', Patterns + ';') = 0) then
      begin
        if Patterns <> '' then
          Patterns := Patterns + ';';
        Patterns := Patterns + '*.' + Pattern;
      end;
  end;
  if Patterns = '' then
    Result := ''
  else
    Result := 'Accepted files|' + Patterns + '|All files|*';
end;

function MediaTypeOfFileName(const Name: string): string;
begin
  case LowerCase(ExtractFileExt(Name)) of
    '.html', '.htm': Result := 'text/html';
    '.txt', '.text', '.log', '.md': Result := 'text/plain';
    '.csv': Result := 'text/csv';
    '.css': Result := 'text/css';
    '.js', '.mjs': Result := 'text/javascript';
    '.json': Result := 'application/json';
    '.xml': Result := 'text/xml';
    '.png': Result := 'image/png';
    '.jpg', '.jpeg', '.jpe': Result := 'image/jpeg';
    '.gif': Result := 'image/gif';
    '.bmp': Result := 'image/bmp';
    '.webp': Result := 'image/webp';
    '.svg': Result := 'image/svg+xml';
    '.ico': Result := 'image/x-icon';
    '.avif': Result := 'image/avif';
    '.tif', '.tiff': Result := 'image/tiff';
    '.pdf': Result := 'application/pdf';
    '.zip': Result := 'application/zip';
    '.gz': Result := 'application/gzip';
    '.mp3': Result := 'audio/mpeg';
    '.wav': Result := 'audio/wav';
    '.ogg', '.oga', '.opus': Result := 'audio/ogg';
    '.flac': Result := 'audio/flac';
    '.mp4', '.m4v': Result := 'video/mp4';
    '.webm': Result := 'video/webm';
    '.mkv': Result := 'video/x-matroska';
  else
    Result := '';
  end;
end;

end.
