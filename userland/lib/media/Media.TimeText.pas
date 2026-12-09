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
  Playback times as a player shows and reads them: "01:23" or
  "1:02:03" (hours once the media is an hour long), with milliseconds
  where a precise time is wanted ("00:01:23.456"); and the times a user
  types ("90", "1:30", "0:01:30.5", "1.5"), as microseconds.
}
unit Media.TimeText;

{$mode objfpc}
{$H+}

interface

{ Whether times within Duration (microseconds) are shown with hours. }
function TimesNeedHours(Duration: Int64): Boolean;
{ "mm:ss", or "h:mm:ss" with WithHours (negative times count as 0;
  rounded down to the second). }
function FormatPlaybackTime(Microseconds: Int64; WithHours: Boolean): string;
{ "hh:mm:ss.mmm". }
function FormatPreciseTime(Microseconds: Int64): string;
{ Elapsed and total as a player's time display shows them:
  "01:23 / 04:56" (total unknown, below 0: "01:23"). }
function FormatTimeDisplay(Elapsed, Total: Int64): string;
{ Seconds, "m:ss" or "h:mm:ss", each with an optional fraction after a
  full stop; False for anything else. }
function ParsePlaybackTime(const Text: string; out Microseconds: Int64): Boolean;

implementation

uses
  SysUtils;

const
  MicrosecondsPerSecond = 1000000;

function TimesNeedHours(Duration: Int64): Boolean;
begin
  Result := Duration >= Int64(3600) * MicrosecondsPerSecond;
end;

function TwoDigits(Value: Int64): string;
begin
  Result := IntToStr(Value);
  if Length(Result) < 2 then
    Result := '0' + Result;
end;

function FormatPlaybackTime(Microseconds: Int64; WithHours: Boolean): string;
var
  Seconds: Int64;
begin
  if Microseconds < 0 then
    Microseconds := 0;
  Seconds := Microseconds div MicrosecondsPerSecond;
  if WithHours then
    Result := IntToStr(Seconds div 3600) + ':' + TwoDigits(Seconds div 60 mod 60) + ':' + TwoDigits(Seconds mod 60)
  else
    Result := TwoDigits(Seconds div 60) + ':' + TwoDigits(Seconds mod 60);
end;

function FormatPreciseTime(Microseconds: Int64): string;
var
  Milliseconds: Int64;
begin
  if Microseconds < 0 then
    Microseconds := 0;
  Milliseconds := Microseconds div 1000;
  Result := TwoDigits(Milliseconds div 3600000) + ':' + TwoDigits(Milliseconds div 60000 mod 60) + ':' +
    TwoDigits(Milliseconds div 1000 mod 60) + '.' + Format('%.3d', [Milliseconds mod 1000]);
end;

function FormatTimeDisplay(Elapsed, Total: Int64): string;
var
  WithHours: Boolean;
begin
  WithHours := TimesNeedHours(Total) or TimesNeedHours(Elapsed);
  Result := FormatPlaybackTime(Elapsed, WithHours);
  if Total >= 0 then
    Result := Result + ' / ' + FormatPlaybackTime(Total, WithHours);
end;

{ Digits only, at least one; False if too long to be a time. }
function ParseWhole(const Text: string; out Value: Int64): Boolean;
var
  Index: Integer;
begin
  Value := 0;
  Result := (Length(Text) > 0) and (Length(Text) <= 9);
  if not Result then
    Exit;
  for Index := 1 to Length(Text) do
  begin
    if not (Text[Index] in ['0'..'9']) then
      Exit(False);
    Value := Value * 10 + Ord(Text[Index]) - Ord('0');
  end;
end;

{ The digits after a full stop as microseconds (up to six count). }
function ParseFraction(const Text: string; out Value: Int64): Boolean;
var
  Index: Integer;
  Scale: Int64;
begin
  Value := 0;
  Result := Length(Text) > 0;
  Scale := 100000;
  for Index := 1 to Length(Text) do
  begin
    if not (Text[Index] in ['0'..'9']) then
      Exit(False);
    Value := Value + (Ord(Text[Index]) - Ord('0')) * Scale;
    Scale := Scale div 10;
  end;
end;

function ParsePlaybackTime(const Text: string; out Microseconds: Int64): Boolean;
var
  Trimmed, Whole, Fraction: string;
  Parts: array of string;
  Dot, Index, Start: Integer;
  Value, FractionValue, Seconds: Int64;
begin
  Microseconds := 0;
  Result := False;
  Trimmed := Trim(Text);
  if Trimmed = '' then
    Exit;
  Dot := Pos('.', Trimmed);
  FractionValue := 0;
  if Dot > 0 then
  begin
    Whole := Copy(Trimmed, 1, Dot - 1);
    Fraction := Copy(Trimmed, Dot + 1, MaxInt);
    if not ParseFraction(Fraction, FractionValue) then
      Exit;
    if Whole = '' then
      Whole := '0';
  end
  else
    Whole := Trimmed;
  Parts := nil;
  Start := 1;
  for Index := 1 to Length(Whole) + 1 do
    if (Index > Length(Whole)) or (Whole[Index] = ':') then
    begin
      SetLength(Parts, Length(Parts) + 1);
      Parts[High(Parts)] := Copy(Whole, Start, Index - Start);
      Start := Index + 1;
    end;
  if Length(Parts) > 3 then
    Exit;
  Seconds := 0;
  for Index := 0 to High(Parts) do
  begin
    if not ParseWhole(Parts[Index], Value) then
      Exit;
    { Minutes and seconds after the first part are below 60. }
    if (Index > 0) and (Value >= 60) then
      Exit;
    Seconds := Seconds * 60 + Value;
  end;
  Microseconds := Seconds * MicrosecondsPerSecond + FractionValue;
  Result := True;
end;

end.
