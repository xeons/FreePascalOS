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
  What the touchpad engine (Server.TouchpadEngine) works on and what it
  answers with. In: a frame of the touchpad's contacts, as the kernel
  sends them (Abi.Touchpads.inc: positions in hundredths of a
  millimetre, slots that keep a finger's identity while it touches).
  Out: actions - pointer motion, buttons, scrolling, zooming and
  swipes - that Server.Touchpad carries out.

  The engine is pure (no calls, no clock of its own: every frame and
  tick brings the time), so the host test (tools/TouchpadGestureTest)
  plays timed finger sequences through it.
}
unit Server.TouchpadTypes;

{$mode objfpc}

interface

const
  TouchpadSlots = 10;
  MaximumTouchpadActions = 32;

  { TTouchpadAction.Button }
  TouchpadButtonLeft = 1;
  TouchpadButtonRight = 2;
  TouchpadButtonMiddle = 3;

  { Scroll amounts are in 1/WheelUnit of a wheel step. }
  WheelUnit = 120;

type
  TTouchContact = record
    Slot: Integer;
    Touching: Boolean;
    Confident: Boolean;
    { Hundredths of a millimetre from the pad's top left. }
    X: LongInt;
    Y: LongInt;
    Width: LongInt;
    Height: LongInt;
    Pressure: LongInt;
  end;

  TTouchFrame = record
    { Milliseconds. }
    Time: QWord;
    ContactCount: Integer;
    Contacts: array[0..TouchpadSlots - 1] of TTouchContact;
    { The pad's buttons: bit 0 left (a clickpad's click), 1 right, 2
      middle. }
    Buttons: LongWord;
    PadWidth: LongInt;
    PadHeight: LongInt;
    { Touchpad* flags (Abi.Touchpads.inc). }
    Kind: LongWord;
  end;

  TTouchpadActionKind = (
    { DeltaX, DeltaY: pixels in 1/256. }
    ActionMove,
    { Button, Pressed. }
    ActionButton,
    { Vertical (or not), Amount: 1/WheelUnit wheel steps, positive away
      from the user (or to the right), as a wheel's. }
    ActionScroll,
    { Amount: steps, positive zooming in. }
    ActionZoom,
    { A swipe of Fingers began going Direction. }
    ActionSwipeBegin,
    { It went a further step Direction (sideways ones only). }
    ActionSwipeStep,
    { The fingers left. }
    ActionSwipeEnd);

  TSwipeDirection = (SwipeLeft, SwipeRight, SwipeUp, SwipeDown);

  TTouchpadAction = record
    Kind: TTouchpadActionKind;
    DeltaX: LongInt;
    DeltaY: LongInt;
    Button: LongWord;
    Pressed: Boolean;
    Vertical: Boolean;
    Amount: LongInt;
    Fingers: Integer;
    Direction: TSwipeDirection;
  end;

  TTouchpadActions = record
    Count: Integer;
    Items: array[0..MaximumTouchpadActions - 1] of TTouchpadAction;
  end;

  { A finger as the engine follows it. }
  TFingerTrack = record
    Active: Boolean;
    { Ignored for its whole touch (a palm, a thumb resting, a touch
      begun while typing). }
    Ignored: Boolean;
    { It began in a side zone and is ignored unless it leaves the zone
      soon (Server.TouchpadPalms). }
    AtEdge: Boolean;
    { Where it touched down and when. }
    DownX: LongInt;
    DownY: LongInt;
    DownTime: QWord;
    { Where it is (after the jitter filter) and was in the frame
      before. }
    X: LongInt;
    Y: LongInt;
    LastX: LongInt;
    LastY: LongInt;
    { The jitter filter's centre. }
    CentreX: LongInt;
    CentreY: LongInt;
    { The furthest it got from where it touched down. }
    Travel: LongInt;
    Width: LongInt;
    Height: LongInt;
    Confident: Boolean;
  end;

  TFingerTracks = array[0..TouchpadSlots - 1] of TFingerTrack;

procedure ClearActions(out Actions: TTouchpadActions);
procedure AddMove(var Actions: TTouchpadActions; DeltaX, DeltaY: LongInt);
procedure AddButton(var Actions: TTouchpadActions; Button: LongWord; Pressed: Boolean);
procedure AddScroll(var Actions: TTouchpadActions; Vertical: Boolean; Amount: LongInt);
procedure AddZoom(var Actions: TTouchpadActions; Amount: LongInt);
procedure AddSwipe(var Actions: TTouchpadActions; Kind: TTouchpadActionKind; Fingers: Integer;
  Direction: TSwipeDirection);
{ The distance between two points (hundredths of a millimetre). }
function Distance(DeltaX, DeltaY: LongInt): LongInt;

implementation

procedure ClearActions(out Actions: TTouchpadActions);
begin
  Actions.Count := 0;
end;

function NextAction(var Actions: TTouchpadActions; Kind: TTouchpadActionKind): Integer;
begin
  Result := -1;
  if Actions.Count >= MaximumTouchpadActions then
    Exit;
  Result := Actions.Count;
  FillChar(Actions.Items[Result], SizeOf(TTouchpadAction), 0);
  Actions.Items[Result].Kind := Kind;
  Inc(Actions.Count);
end;

procedure AddMove(var Actions: TTouchpadActions; DeltaX, DeltaY: LongInt);
var
  Index: Integer;
begin
  if (DeltaX = 0) and (DeltaY = 0) then
    Exit;
  Index := NextAction(Actions, ActionMove);
  if Index < 0 then
    Exit;
  Actions.Items[Index].DeltaX := DeltaX;
  Actions.Items[Index].DeltaY := DeltaY;
end;

procedure AddButton(var Actions: TTouchpadActions; Button: LongWord; Pressed: Boolean);
var
  Index: Integer;
begin
  Index := NextAction(Actions, ActionButton);
  if Index < 0 then
    Exit;
  Actions.Items[Index].Button := Button;
  Actions.Items[Index].Pressed := Pressed;
end;

procedure AddScroll(var Actions: TTouchpadActions; Vertical: Boolean; Amount: LongInt);
var
  Index: Integer;
begin
  if Amount = 0 then
    Exit;
  Index := NextAction(Actions, ActionScroll);
  if Index < 0 then
    Exit;
  Actions.Items[Index].Vertical := Vertical;
  Actions.Items[Index].Amount := Amount;
end;

procedure AddZoom(var Actions: TTouchpadActions; Amount: LongInt);
var
  Index: Integer;
begin
  if Amount = 0 then
    Exit;
  Index := NextAction(Actions, ActionZoom);
  if Index < 0 then
    Exit;
  Actions.Items[Index].Amount := Amount;
end;

procedure AddSwipe(var Actions: TTouchpadActions; Kind: TTouchpadActionKind; Fingers: Integer;
  Direction: TSwipeDirection);
var
  Index: Integer;
begin
  Index := NextAction(Actions, Kind);
  if Index < 0 then
    Exit;
  Actions.Items[Index].Fingers := Fingers;
  Actions.Items[Index].Direction := Direction;
end;

function Distance(DeltaX, DeltaY: LongInt): LongInt;
begin
  Result := Round(Sqrt(Sqr(Double(DeltaX)) + Sqr(Double(DeltaY))));
end;

end.
