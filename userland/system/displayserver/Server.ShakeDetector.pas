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
}

{
  Telling a shake from a drag: a window dragged quickly from side to
  side (checked on the host, tools/ShellTest).

  The pointer's horizontal motion is followed while a title bar is
  dragged: each stroke is a run in one direction at least MinimumTravel
  pixels long, and a turn starts the next. Three turns (four strokes)
  within ShakeMilliseconds make a shake; smaller wobbles change nothing.
}
unit Server.ShakeDetector;

{$mode objfpc}

interface

const
  ShakeMilliseconds = 800;
  TurnsInShake = 3;

type
  TShakeDetector = record
    LastX: LongInt;
    { The direction of the stroke going on: -1, 1, or 0 before the
      first motion. }
    Direction: LongInt;
    { How far it has gone. }
    Travel: LongInt;
    { When the latest turns were, the newest last. }
    TurnTimes: array[0..TurnsInShake - 1] of QWord;
    Turns: LongInt;
  end;

{ A drag starts with the pointer at X. }
procedure StartShakeDetector(out Detector: TShakeDetector; X: LongInt);
{ The pointer is at X at Time (milliseconds): True if that makes a
  shake (the detector starts over). }
function NoteShakeMotion(var Detector: TShakeDetector; X: LongInt; Time: QWord; MinimumTravel: LongInt): Boolean;

implementation

procedure StartShakeDetector(out Detector: TShakeDetector; X: LongInt);
begin
  FillChar(Detector, SizeOf(Detector), 0);
  Detector.LastX := X;
end;

function NoteShakeMotion(var Detector: TShakeDetector; X: LongInt; Time: QWord; MinimumTravel: LongInt): Boolean;
var
  Delta: LongInt;
  Direction: LongInt;
  Index: LongInt;
begin
  Result := False;
  Delta := X - Detector.LastX;
  Detector.LastX := X;
  if Delta = 0 then
    Exit;
  if Delta > 0 then
    Direction := 1
  else
    Direction := -1;
  if (Direction = Detector.Direction) or (Detector.Direction = 0) then
  begin
    Detector.Direction := Direction;
    Inc(Detector.Travel, Abs(Delta));
    Exit;
  end;
  { A turn: it counts if the stroke before it was long enough. }
  if Detector.Travel >= MinimumTravel then
  begin
    if Detector.Turns = TurnsInShake then
    begin
      for Index := 0 to TurnsInShake - 2 do
        Detector.TurnTimes[Index] := Detector.TurnTimes[Index + 1];
      Dec(Detector.Turns);
    end;
    Detector.TurnTimes[Detector.Turns] := Time;
    Inc(Detector.Turns);
    if (Detector.Turns = TurnsInShake) and (Time - Detector.TurnTimes[0] <= ShakeMilliseconds) then
    begin
      StartShakeDetector(Detector, X);
      Exit(True);
    end;
  end;
  Detector.Direction := Direction;
  Detector.Travel := Abs(Delta);
end;

end.
