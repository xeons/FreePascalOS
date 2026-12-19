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
  Tapping, as libinput's tap state machine does it (its timings):

    - fingers touching and lifting within 180 ms, none moving more than
      2 mm, are a tap: one finger the left button, two the right, three
      the middle one (pressed and let go);
    - a one-finger tap holds the left button down for 300 ms: touching
      again then and moving drags (tap-and-drag) until the finger lifts;
      touching again and lifting at once is a double click; nothing
      lets the button go;
    - with drag lock, lifting the finger in a drag keeps the button down
      for a second more: touching again goes on dragging, a tap ends it.

  A press of the pad's button, a finger moving or one touching too long
  ends a tap's chance until every finger has lifted.
}
unit Server.TouchpadTaps;

{$mode objfpc}

interface

uses
  Server.TouchpadTypes;

const
  TapMilliseconds = 180;
  TapTravel = 200;
  DragWaitMilliseconds = 300;
  DragLockMilliseconds = 1000;

type
  TTapState = (TapIdle, TapTouching, TapDead, TapClicked, TapSecondTouch, TapDragging, TapDragLocked);

  TTapOptions = record
    TapToClick: Boolean;
    TapAndDrag: Boolean;
    DragLock: Boolean;
  end;

  TTapper = record
    State: TTapState;
    Fingers: Integer;
    Start: QWord;
    Deadline: QWord;
    { The second touch follows a drag lock (a tap ends the drag), not a
      tap (a tap makes a double click). }
    Resumed: Boolean;
  end;

{ A frame: Count fingers count (touching, not ignored), the most any
  of them travelled since touching down, the pad's button held. }
procedure TapFrame(var Tapper: TTapper; constref Options: TTapOptions; Count: Integer; Travel: LongInt;
  ButtonHeld: Boolean; Time: QWord; var Actions: TTouchpadActions);
{ Time passed with no frame. }
procedure TapTick(var Tapper: TTapper; Time: QWord; var Actions: TTouchpadActions);
{ When TapTick is next needed (0: not). }
function TapDeadline(constref Tapper: TTapper): QWord;
{ The left button is held by a tap (a drag, or waiting for one). }
function TapHoldsButton(constref Tapper: TTapper): Boolean;
{ Lets go of anything held; back to idle. }
procedure ResetTaps(var Tapper: TTapper; var Actions: TTouchpadActions);

implementation

procedure Click(var Actions: TTouchpadActions; Button: LongWord);
begin
  AddButton(Actions, Button, True);
  AddButton(Actions, Button, False);
end;

procedure LetGo(var Tapper: TTapper; var Actions: TTouchpadActions; Next: TTapState);
begin
  AddButton(Actions, TouchpadButtonLeft, False);
  Tapper.State := Next;
  Tapper.Deadline := 0;
end;

procedure StartTouch(var Tapper: TTapper; constref Options: TTapOptions; Count: Integer; Time: QWord);
begin
  Tapper.Start := Time;
  Tapper.Fingers := Count;
  if Options.TapToClick then
    Tapper.State := TapTouching
  else
    Tapper.State := TapDead;
end;

procedure Tapped(var Tapper: TTapper; constref Options: TTapOptions; Time: QWord; var Actions: TTouchpadActions);
begin
  Tapper.State := TapIdle;
  case Tapper.Fingers of
    1:
      begin
        AddButton(Actions, TouchpadButtonLeft, True);
        if Options.TapAndDrag then
        begin
          Tapper.State := TapClicked;
          Tapper.Deadline := Time + DragWaitMilliseconds;
        end
        else
          AddButton(Actions, TouchpadButtonLeft, False);
      end;
    2: Click(Actions, TouchpadButtonRight);
    3: Click(Actions, TouchpadButtonMiddle);
  end;
end;

function TooLate(constref Tapper: TTapper; Time: QWord): Boolean;
begin
  Result := Time > Tapper.Start + TapMilliseconds;
end;

procedure TapFrame(var Tapper: TTapper; constref Options: TTapOptions; Count: Integer; Travel: LongInt;
  ButtonHeld: Boolean; Time: QWord; var Actions: TTouchpadActions);
begin
  case Tapper.State of
    TapIdle:
      if Count > 0 then
        StartTouch(Tapper, Options, Count, Time);
    TapTouching:
      if ButtonHeld or (Travel > TapTravel) or TooLate(Tapper, Time) then
      begin
        { The frame of the lift may be the first to say so. }
        if Count = 0 then
          Tapper.State := TapIdle
        else
          Tapper.State := TapDead;
      end
      else if Count = 0 then
        Tapped(Tapper, Options, Time, Actions)
      else if Count > Tapper.Fingers then
        Tapper.Fingers := Count;
    TapDead:
      if Count = 0 then
        Tapper.State := TapIdle;
    TapClicked:
      if ButtonHeld then
        LetGo(Tapper, Actions, TapDead)
      else if Count = 1 then
      begin
        Tapper.State := TapSecondTouch;
        Tapper.Start := Time;
        Tapper.Resumed := False;
      end
      else if Count > 1 then
      begin
        LetGo(Tapper, Actions, TapIdle);
        StartTouch(Tapper, Options, Count, Time);
      end;
    TapSecondTouch:
      if ButtonHeld then
        LetGo(Tapper, Actions, TapDead)
      else if Count = 0 then
      begin
        LetGo(Tapper, Actions, TapIdle);
        { Touched and lifted at once: a double click (after a tap). }
        if not Tapper.Resumed and not TooLate(Tapper, Time) then
          Click(Actions, TouchpadButtonLeft);
      end
      else if (Travel > TapTravel) or TooLate(Tapper, Time) then
        Tapper.State := TapDragging;
    TapDragging:
      if ButtonHeld then
        LetGo(Tapper, Actions, TapDead)
      else if Count = 0 then
      begin
        if Options.DragLock then
        begin
          Tapper.State := TapDragLocked;
          Tapper.Deadline := Time + DragLockMilliseconds;
        end
        else
          LetGo(Tapper, Actions, TapIdle);
      end;
    TapDragLocked:
      if ButtonHeld then
        LetGo(Tapper, Actions, TapDead)
      else if Count > 0 then
      begin
        Tapper.State := TapSecondTouch;
        Tapper.Start := Time;
        Tapper.Resumed := True;
        Tapper.Deadline := 0;
      end;
  end;
end;

procedure TapTick(var Tapper: TTapper; Time: QWord; var Actions: TTouchpadActions);
begin
  if (Tapper.Deadline = 0) or (Time < Tapper.Deadline) then
    Exit;
  if Tapper.State in [TapClicked, TapDragLocked] then
    LetGo(Tapper, Actions, TapIdle)
  else
    Tapper.Deadline := 0;
end;

function TapDeadline(constref Tapper: TTapper): QWord;
begin
  if Tapper.State in [TapClicked, TapDragLocked] then
    Result := Tapper.Deadline
  else
    Result := 0;
end;

function TapHoldsButton(constref Tapper: TTapper): Boolean;
begin
  Result := Tapper.State in [TapClicked, TapSecondTouch, TapDragging, TapDragLocked];
end;

procedure ResetTaps(var Tapper: TTapper; var Actions: TTouchpadActions);
begin
  if TapHoldsButton(Tapper) then
    AddButton(Actions, TouchpadButtonLeft, False);
  Tapper.State := TapIdle;
  Tapper.Deadline := 0;
  Tapper.Fingers := 0;
end;

end.
