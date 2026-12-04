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
  How fast the caret blinks: the setting Keyboard/CaretBlinkTime of the
  user's settings (over the system's), the milliseconds the caret is
  shown and then hidden; 0 keeps it shown without blinking. Missing or
  out of its range, it is Windowing.InputMetrics' CaretBlinkTime (530).

  Read once, the first time a program asks (a program started after a
  change blinks at the new rate).
}
unit Windowing.CaretSettings;

{$mode objfpc}
{$H+}

interface

const
  CaretBlinkTimeSetting = 'Keyboard/CaretBlinkTime';
  { The range the setting is taken in (and 0: no blinking). }
  ShortestCaretBlinkTime = 100;
  LongestCaretBlinkTime = 5000;

{ Milliseconds the caret is shown, then hidden (0: it does not blink). }
function CaretBlinkInterval: LongWord;
{ What a value of the setting means: itself within the range, 0 for 0,
  the default for anything else. }
function CaretBlinkIntervalOf(Value: Int64): LongWord;

implementation

uses
  Configuration.Settings,
  Configuration.Locations,
  Windowing.InputMetrics;

var
  IntervalRead: Boolean;
  Interval: LongWord;

function CaretBlinkIntervalOf(Value: Int64): LongWord;
begin
  if Value = 0 then
    Exit(0);
  if (Value < ShortestCaretBlinkTime) or (Value > LongestCaretBlinkTime) then
    Exit(CaretBlinkTime);
  Result := LongWord(Value);
end;

function CaretBlinkInterval: LongWord;
var
  Store: TSettings;
begin
  if IntervalRead then
    Exit(Interval);
  Interval := CaretBlinkTime;
  Store := OpenSettings;
  try
    Interval := CaretBlinkIntervalOf(Store.ReadInteger(CaretBlinkTimeSetting, CaretBlinkTime));
  finally
    Store.Free;
  end;
  IntervalRead := True;
  Result := Interval;
end;

end.
