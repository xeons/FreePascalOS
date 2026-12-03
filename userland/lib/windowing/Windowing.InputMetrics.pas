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
  The timings and distances of input, the same for every program (the
  display server takes a double click on a title bar by the same ones),
  and counting clicks.

  Clicks: a press of the same button within DoubleClickTime of the one
  before, the pointer within DoubleClickDistance of it, continues a run
  (2: a double click, 3: a triple click, 4: a quadruple one; then it
  starts again at 1). Another button, a later press or one further away
  starts a new run (CountClick). Times are milliseconds of any clock
  that only goes forward; distances are whatever unit the caller uses
  for both (pixels scaled from logical units).

  Built on nothing but the runtime, so it is checked on the host.
}
unit Windowing.InputMetrics;

{$mode objfpc}
{$H+}

interface

const
  { Milliseconds and logical units between two presses of a double
    click. }
  DoubleClickTime = 500;
  DoubleClickDistance = 4;
  { The longest run of clicks told apart (a quadruple click). }
  LongestClickRun = 4;
  { Logical units the pointer goes with a button held before a drag
    starts. }
  DragThreshold = 4;
  { Milliseconds the caret is shown, then hidden, as it blinks. }
  CaretBlinkTime = 530;
  { Milliseconds the pointer rests before a hint or a hover shows. }
  HoverTime = 500;
  { Lines a list or text scrolls for one step of the wheel. }
  WheelScrollLines = 3;
  { The pixels a caret is wide at 100%. }
  CaretWidth = 1;

type
  TClickCounter = record
    LastButton: LongWord;
    LastX: LongInt;
    LastY: LongInt;
    LastTime: QWord;
    Count: LongInt;
  end;

{ Forgets the run (the next press is a first click). }
procedure ResetClickCounter(out Counter: TClickCounter);
{ A press of Button at (X, Y) at Time: its place in the run (1 for a
  first click, 2 for a double click, ...). MaximumDistance is
  DoubleClickDistance in the caller's unit. }
function CountClick(var Counter: TClickCounter; Button: LongWord; X, Y: LongInt; Time: QWord;
  MaximumDistance: LongInt; MaximumTime: QWord = DoubleClickTime): LongInt;
{ Whether the caret blinking since Start shows at Now. }
function CaretShownAt(Start, Now: QWord; BlinkTime: LongWord = CaretBlinkTime): Boolean;

implementation

procedure ResetClickCounter(out Counter: TClickCounter);
begin
  Counter.LastButton := 0;
  Counter.LastX := 0;
  Counter.LastY := 0;
  Counter.LastTime := 0;
  Counter.Count := 0;
end;

function CountClick(var Counter: TClickCounter; Button: LongWord; X, Y: LongInt; Time: QWord;
  MaximumDistance: LongInt; MaximumTime: QWord): LongInt;
var
  Continues: Boolean;
begin
  Continues := (Counter.Count > 0) and (Counter.Count < LongestClickRun) and (Button = Counter.LastButton) and
    (Time >= Counter.LastTime) and (Time - Counter.LastTime <= MaximumTime) and
    (Abs(X - Counter.LastX) <= MaximumDistance) and (Abs(Y - Counter.LastY) <= MaximumDistance);
  if Continues then
    Inc(Counter.Count)
  else
    Counter.Count := 1;
  Counter.LastButton := Button;
  Counter.LastX := X;
  Counter.LastY := Y;
  Counter.LastTime := Time;
  Result := Counter.Count;
end;

function CaretShownAt(Start, Now: QWord; BlinkTime: LongWord): Boolean;
begin
  if (BlinkTime = 0) or (Now < Start) then
    Exit(True);
  Result := ((Now - Start) div BlinkTime) mod 2 = 0;
end;

end.
