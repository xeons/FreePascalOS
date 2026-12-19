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
  Host test of the display server's touchpad engine
  (Server.TouchpadEngine and the units under it): timed finger
  sequences on a 110 x 70 mm clickpad - taps of one, two and three
  fingers, tap-and-drag, double taps and drag lock, pointer motion and
  its acceleration, the jitter filter, two-finger scrolling (natural or
  not) and its kinetic tail, pinches, three- and four-finger swipes and
  the shell keys they make, clickpad clicks by finger count and in the
  corner, palms (unconfident, large, at the sides) and typing - and
  the settings' packing.
}
program TouchpadGestureTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Windowing.TouchpadOptions,
  Server.TouchpadTypes,
  Server.TouchpadShortcuts,
  Server.TouchpadEngine;

const
  PadWidth = 11000;
  PadHeight = 7000;
  PadKind = $1 or $4 or $8;

type
  TContacts = array of TTouchContact;

var
  Failures: Integer = 0;
  Checks: Integer = 0;
  Engine: TTouchpadEngine;
  Settings: TTouchpadSettings;
  Got: array of TTouchpadAction;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAILED: ', What);
  end;
end;

function Finger(Slot, X, Y: LongInt; Touching: Boolean = True; Confident: Boolean = True;
  Size: LongInt = 800): TTouchContact;
begin
  Result.Slot := Slot;
  Result.Touching := Touching;
  Result.Confident := Confident;
  Result.X := X;
  Result.Y := Y;
  Result.Width := Size;
  Result.Height := Size;
  Result.Pressure := 0;
end;

function Lift(Slot: LongInt): TTouchContact;
begin
  Result := Finger(Slot, 0, 0, False);
end;

procedure Keep(const Actions: TTouchpadActions);
var
  Index: Integer;
begin
  for Index := 0 to Actions.Count - 1 do
  begin
    SetLength(Got, Length(Got) + 1);
    Got[High(Got)] := Actions.Items[Index];
  end;
end;

procedure Play(Time: QWord; const Contacts: array of TTouchContact; Buttons: LongWord = 0);
var
  Frame: TTouchFrame;
  Actions: TTouchpadActions;
  Index: Integer;
begin
  FillChar(Frame, SizeOf(Frame), 0);
  Frame.Time := Time;
  Frame.PadWidth := PadWidth;
  Frame.PadHeight := PadHeight;
  Frame.Kind := PadKind;
  Frame.Buttons := Buttons;
  for Index := 0 to High(Contacts) do
    Frame.Contacts[Index] := Contacts[Index];
  Frame.ContactCount := Length(Contacts);
  ClearActions(Actions);
  Engine.TakeFrame(Frame, Actions);
  Keep(Actions);
end;

{ Ticks until Time, as the server's loop would. }
procedure RunUntil(Time: QWord);
var
  Actions: TTouchpadActions;
  Deadline: QWord;
  Turns: Integer;
begin
  Turns := 0;
  repeat
    Deadline := Engine.NextDeadline;
    if (Deadline = 0) or (Deadline > Time) then
      Break;
    ClearActions(Actions);
    Engine.Tick(Deadline, Actions);
    Keep(Actions);
    Inc(Turns);
  until Turns > 1000;
end;

procedure Fresh;
var
  Actions: TTouchpadActions;
begin
  Engine.Free;
  Engine := TTouchpadEngine.Create;
  Engine.ChangeSettings(Settings);
  ClearActions(Actions);
  Got := nil;
end;

procedure Restore;
begin
  Settings := DefaultTouchpadSettings;
  Fresh;
end;

function Describe: string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Got) do
    case Got[Index].Kind of
      ActionMove: Result := Result + Format('move(%d,%d) ', [Got[Index].DeltaX, Got[Index].DeltaY]);
      ActionButton: Result := Result + Format('button%d(%d) ', [Got[Index].Button, Ord(Got[Index].Pressed)]);
      ActionScroll: Result := Result + Format('scroll(%s%d) ', [BoolToStr(Got[Index].Vertical, 'v', 'h'),
        Got[Index].Amount]);
      ActionZoom: Result := Result + Format('zoom(%d) ', [Got[Index].Amount]);
      ActionSwipeBegin: Result := Result + Format('swipe%d(%d) ', [Got[Index].Fingers, Ord(Got[Index].Direction)]);
      ActionSwipeStep: Result := Result + Format('step(%d) ', [Ord(Got[Index].Direction)]);
      ActionSwipeEnd: Result := Result + 'end ';
    end;
end;

{ The button actions in order, as "L+ L- R+ ...". }
function Buttons: string;
const
  Names: array[1..3] of string = ('L', 'R', 'M');
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to High(Got) do
    if Got[Index].Kind = ActionButton then
      Result := Result + Names[Got[Index].Button] + BoolToStr(Got[Index].Pressed, '+', '-') + ' ';
  Result := Trim(Result);
end;

procedure Sum(Kind: TTouchpadActionKind; out X, Y: LongInt);
var
  Index: Integer;
begin
  X := 0;
  Y := 0;
  for Index := 0 to High(Got) do
    if Got[Index].Kind = Kind then
      case Kind of
        ActionMove:
          begin
            Inc(X, Got[Index].DeltaX);
            Inc(Y, Got[Index].DeltaY);
          end;
        ActionScroll:
          if Got[Index].Vertical then
            Inc(Y, Got[Index].Amount)
          else
            Inc(X, Got[Index].Amount);
        ActionZoom:
          Inc(Y, Got[Index].Amount);
      end;
end;

function CountOf(Kind: TTouchpadActionKind): Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Got) do
    if Got[Index].Kind = Kind then
      Inc(Result);
end;

{ One finger from (X, Y) moving by (DeltaX, DeltaY) in Steps frames of
  8 ms from Time. }
procedure Slide(Slot: LongInt; Time: QWord; X, Y, DeltaX, DeltaY, Steps: LongInt);
var
  Step: LongInt;
begin
  for Step := 0 to Steps do
    Play(Time + QWord(Step) * 8, [Finger(Slot, X + DeltaX * Step div Steps, Y + DeltaY * Step div Steps)]);
end;

{ --- Taps ------------------------------------------------------------------------- }

procedure TestTaps;
begin
  Restore;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1060, [Finger(0, 5010, 3005)]);
  Play(1100, [Lift(0)]);
  Check(Buttons = 'L+', 'one-finger tap presses left at once: ' + Buttons);
  Check(Engine.NextDeadline = 1100 + 300, 'tap waits 300 ms for a drag');
  RunUntil(1500);
  Check(Buttons = 'L+ L-', 'tap lets left go after the wait: ' + Buttons);

  Restore;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1010, [Finger(0, 5000, 3000), Finger(1, 6500, 3100)]);
  Play(1090, [Lift(0), Finger(1, 6500, 3100)]);
  Play(1100, [Lift(1)]);
  Check(Buttons = 'R+ R-', 'two-finger tap is a right click: ' + Buttons);

  Restore;
  Play(1000, [Finger(0, 4000, 3000), Finger(1, 5500, 3000), Finger(2, 7000, 3000)]);
  Play(1080, [Lift(0), Lift(1), Lift(2)]);
  Check(Buttons = 'M+ M-', 'three-finger tap is a middle click: ' + Buttons);

  Restore;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1300, [Lift(0)]);
  Check(Buttons = '', 'a long touch is no tap: ' + Buttons);

  Restore;
  Slide(0, 1000, 5000, 3000, 600, 0, 10);
  Play(1090, [Lift(0)]);
  Check(Buttons = '', 'a moving finger is no tap: ' + Buttons);

  Settings[TouchpadTapToClick] := 0;
  Fresh;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1080, [Lift(0)]);
  Check(Buttons = '', 'tapping off: ' + Buttons);

  Restore;
  Settings[TouchpadTapAndDrag] := 0;
  Fresh;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1080, [Lift(0)]);
  Check((Buttons = 'L+ L-') and (Engine.NextDeadline = 0), 'without tap-and-drag a tap clicks at once: ' + Buttons);
end;

procedure TestDragging;
var
  X: LongInt;
  Y: LongInt;
begin
  Restore;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1080, [Lift(0)]);
  Play(1200, [Finger(0, 5000, 3000)]);
  Slide(0, 1208, 5000, 3000, 1500, 0, 12);
  Check(Buttons = 'L+', 'tap and drag holds left: ' + Buttons);
  Sum(ActionMove, X, Y);
  Check(X > 0, 'the drag moves the pointer');
  RunUntil(3000);
  Check(Buttons = 'L+', 'a drag is not let go by time: ' + Buttons);
  Play(3010, [Lift(0)]);
  Check(Buttons = 'L+ L-', 'lifting ends the drag: ' + Buttons);

  Restore;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1080, [Lift(0)]);
  Play(1200, [Finger(0, 5000, 3000)]);
  Play(1260, [Lift(0)]);
  Check(Buttons = 'L+ L- L+ L-', 'double tap is a double click: ' + Buttons);

  Restore;
  Settings[TouchpadDragLock] := 1;
  Fresh;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1080, [Lift(0)]);
  Play(1200, [Finger(0, 5000, 3000)]);
  Slide(0, 1208, 5000, 3000, 1500, 0, 12);
  Play(1400, [Lift(0)]);
  Check(Buttons = 'L+', 'drag lock keeps the button after lifting: ' + Buttons);
  Play(1700, [Finger(0, 6500, 3000)]);
  Slide(0, 1708, 6500, 3000, 1000, 0, 10);
  Play(1900, [Lift(0)]);
  Check(Buttons = 'L+', 'the drag goes on after touching again: ' + Buttons);
  RunUntil(3000);
  Check(Buttons = 'L+ L-', 'drag lock lets go after a second: ' + Buttons);
end;

{ --- Motion ----------------------------------------------------------------------- }

procedure TestMotion;
var
  X: LongInt;
  Y: LongInt;
  Slow: LongInt;
begin
  { 10 mm in 100 ms (100 mm/s): accelerated. }
  Restore;
  Slide(0, 1000, 3000, 3000, 1000, 0, 12);
  Sum(ActionMove, X, Y);
  Check((X div 256 > 60) and (X div 256 < 160) and (Y = 0), Format('10 mm fast: %d pixels', [X div 256]));
  { The same distance slowly (10 mm in 1.2 s): less far. }
  Restore;
  Slide(0, 1000, 3000, 3000, 1000, 0, 150);
  Sum(ActionMove, X, Y);
  Slow := X div 256;
  Check((Slow > 25) and (Slow < 60), Format('10 mm slowly: %d pixels', [Slow]));
  { No acceleration: 5 pixels a millimetre, less the jitter margin. }
  Settings[TouchpadAcceleration] := 0;
  Fresh;
  Slide(0, 1000, 3000, 3000, 1000, 0, 12);
  Sum(ActionMove, X, Y);
  Check(Abs(X div 256 - 49) <= 1, Format('10 mm without acceleration: %d pixels', [X div 256]));
  { A higher speed setting goes further. }
  Restore;
  Settings[TouchpadAcceleration] := 0;
  Settings[TouchpadSpeed] := 16;
  Fresh;
  Slide(0, 1000, 3000, 3000, 1000, 0, 12);
  Sum(ActionMove, X, Y);
  Check(Abs(X div 256 - 98) <= 2, Format('speed 16 doubles: %d pixels', [X div 256]));
  { A resting finger's wandering moves nothing. }
  Restore;
  Play(1000, [Finger(0, 5000, 3000)]);
  Play(1008, [Finger(0, 5012, 2990)]);
  Play(1016, [Finger(0, 4990, 3015)]);
  Play(1024, [Finger(0, 5020, 2985)]);
  Check(CountOf(ActionMove) = 0, 'jitter moves nothing: ' + Describe);
end;

{ --- Scrolling, pinching, swiping ------------------------------------------------- }

{ Two fingers 20 mm apart moving together by (DeltaX, DeltaY) in Steps
  frames of 8 ms. }
procedure TwoFingers(Time: QWord; DeltaX, DeltaY, Steps: LongInt);
var
  Step: LongInt;
begin
  for Step := 0 to Steps do
    Play(Time + QWord(Step) * 8, [Finger(0, 4000 + DeltaX * Step div Steps, 2000 + DeltaY * Step div Steps),
      Finger(1, 6000 + DeltaX * Step div Steps, 2000 + DeltaY * Step div Steps)]);
end;

procedure TestScrolling;
var
  X: LongInt;
  Y: LongInt;
  Before: Integer;
begin
  { Slowly down 21 mm: three steps up with natural scrolling. }
  Restore;
  TwoFingers(1000, 0, 2100, 60);
  Play(1600, [Lift(0), Lift(1)]);
  Sum(ActionScroll, X, Y);
  Check((Y >= 2 * WheelUnit) and (Y <= 3 * WheelUnit) and (X = 0), Format('natural scroll: %d', [Y]));
  Check(CountOf(ActionMove) = 0, 'scrolling moves no pointer');
  Check(Buttons = '', 'scrolling is no tap');
  Check(Engine.NextDeadline = 0, 'a slow scroll does not go on');

  Settings[TouchpadNaturalScroll] := 0;
  Fresh;
  TwoFingers(1000, 0, 2100, 60);
  Sum(ActionScroll, X, Y);
  Check(Y < -WheelUnit, Format('traditional scroll: %d', [Y]));

  { Sideways. }
  Restore;
  TwoFingers(1000, 2100, 0, 60);
  Sum(ActionScroll, X, Y);
  Check((X < -WheelUnit) and (Y = 0), Format('sideways natural scroll: %d', [X]));
  Settings[TouchpadHorizontalScroll] := 0;
  Fresh;
  TwoFingers(1000, 2100, 0, 60);
  Sum(ActionScroll, X, Y);
  Check(X = 0, 'no sideways scrolling');

  { A flick: 20 mm in 80 ms, then lifted: kinetic scrolling. }
  Restore;
  TwoFingers(1000, 0, 2000, 10);
  Play(1085, [Lift(0), Lift(1)]);
  Check(Engine.NextDeadline <> 0, 'a flick goes on scrolling');
  Before := CountOf(ActionScroll);
  RunUntil(1200);
  Check(CountOf(ActionScroll) > Before, 'kinetic scrolling scrolls');
  RunUntil(10000);
  Check(Engine.NextDeadline = 0, 'kinetic scrolling stops');
  Before := CountOf(ActionScroll);
  Restore;
  TwoFingers(1000, 0, 2000, 10);
  Play(1085, [Lift(0), Lift(1)]);
  Play(1150, [Finger(0, 5000, 3000)]);
  Check(Engine.NextDeadline = 0, 'a touch stops kinetic scrolling');
  Settings[TouchpadKineticScroll] := 0;
  Fresh;
  TwoFingers(1000, 0, 2000, 10);
  Play(1085, [Lift(0), Lift(1)]);
  Check(Engine.NextDeadline = 0, 'kinetic scrolling off');

  { Edge scrolling. }
  Restore;
  Settings[TouchpadEdgeScroll] := 1;
  Fresh;
  Slide(0, 1000, PadWidth - 300, 2000, 0, 2100, 60);
  Sum(ActionScroll, X, Y);
  Check((Y > WheelUnit) and (CountOf(ActionMove) = 0), Format('edge scroll: %d', [Y]));
end;

procedure TestPinch;
var
  Step: LongInt;
  X: LongInt;
  Zoom: LongInt;
begin
  Restore;
  for Step := 0 to 30 do
    Play(1000 + QWord(Step) * 8, [Finger(0, 5000 - Step * 40, 3000), Finger(1, 6000 + Step * 40, 3000)]);
  Sum(ActionZoom, X, Zoom);
  Check((Zoom >= 5) and (CountOf(ActionScroll) = 0), Format('spreading zooms in: %d', [Zoom]));
  Got := nil;
  for Step := 30 downto 0 do
    Play(1300 + QWord(30 - Step) * 8, [Finger(0, 5000 - Step * 40, 3000), Finger(1, 6000 + Step * 40, 3000)]);
  Sum(ActionZoom, X, Zoom);
  Check(Zoom <= -5, Format('pinching zooms out: %d', [Zoom]));
  Settings[TouchpadPinchZoom] := 0;
  Fresh;
  for Step := 0 to 30 do
    Play(1000 + QWord(Step) * 8, [Finger(0, 5000 - Step * 40, 3000), Finger(1, 6000 + Step * 40, 3000)]);
  Check(CountOf(ActionZoom) = 0, 'pinch zoom off');
end;

procedure SwipeFingers(Count: Integer; Time: QWord; DeltaX, DeltaY, Steps: LongInt);
var
  Step: LongInt;
  Contacts: TContacts;
  Index: Integer;
begin
  SetLength(Contacts, Count);
  for Step := 0 to Steps do
  begin
    for Index := 0 to Count - 1 do
      Contacts[Index] := Finger(Index, 3000 + Index * 1500 + DeltaX * Step div Steps,
        3500 + DeltaY * Step div Steps);
    Play(Time + QWord(Step) * 8, Contacts);
  end;
  for Index := 0 to Count - 1 do
    Contacts[Index] := Lift(Index);
  Play(Time + QWord(Steps + 1) * 8, Contacts);
end;

function KeysOf(Setting: LongInt): string;
var
  Index: Integer;
  Key: Integer;
  State: TSwipeKeysState;
  Keys: TSyntheticKeys;
begin
  Result := '';
  State.HoldingAlt := False;
  for Index := 0 to High(Got) do
    if Got[Index].Kind in [ActionSwipeBegin, ActionSwipeStep, ActionSwipeEnd] then
    begin
      KeysForSwipe(Got[Index], Setting, State, Keys);
      for Key := 0 to Keys.Count - 1 do
        Result := Result + Format('%x%s/%x ', [Keys.Items[Key].Code, BoolToStr(Keys.Items[Key].Pressed, '+', '-'),
          Keys.Items[Key].Modifiers]);
    end;
  Result := Trim(Result);
end;

procedure TestSwipes;
begin
  Restore;
  SwipeFingers(3, 1000, 0, -2000, 20);
  Check(Describe = 'swipe3(2) end ', 'three fingers up: ' + Describe);
  Check(KeysOf(TouchpadSwipeApps) = 'F+/80 F-/80', 'up is Super+Tab: ' + KeysOf(TouchpadSwipeApps));
  Check(Buttons = '', 'a swipe is no tap');

  Restore;
  SwipeFingers(3, 1000, 0, 2000, 20);
  Check(KeysOf(TouchpadSwipeApps) = '20+/80 20-/80', 'down is Super+D: ' + KeysOf(TouchpadSwipeApps));

  Restore;
  SwipeFingers(3, 1000, -6500, 0, 40);
  Check(Describe = 'swipe3(0) step(0) step(0) end ', 'three fingers left, with steps: ' + Describe);
  Check(KeysOf(TouchpadSwipeApps) = 'F+/5 F-/5 F+/5 F-/5 F+/5 F-/5 38-/0',
    'sideways switches windows, Alt held: ' + KeysOf(TouchpadSwipeApps));

  Restore;
  SwipeFingers(4, 1000, 4000, 0, 20);
  Check(Describe = 'swipe4(1) step(1) end ', 'four fingers right: ' + Describe);
  Check(KeysOf(TouchpadSwipeDesktops) = '14D+/82 14D-/82', 'desktops: Ctrl+Super+Right: ' +
    KeysOf(TouchpadSwipeDesktops));

  Settings[TouchpadThreeFingerSwipes] := TouchpadSwipeNothing;
  Fresh;
  SwipeFingers(3, 1000, 0, -2000, 20);
  Check(CountOf(ActionSwipeBegin) = 0, 'three-finger swipes off');
end;

{ --- Clicks, palms, typing --------------------------------------------------------- }

procedure TestClicks;
begin
  Restore;
  Play(1000, [Finger(0, 5000, 5000)]);
  Play(1300, [Finger(0, 5000, 5000)], 1);
  Play(1400, [Finger(0, 5000, 5000)], 0);
  Check(Buttons = 'L+ L-', 'one finger presses left: ' + Buttons);

  Restore;
  Play(1000, [Finger(0, 4000, 5000), Finger(1, 6000, 5000)]);
  Play(1300, [Finger(0, 4000, 5000), Finger(1, 6000, 5000)], 1);
  Play(1400, [Finger(0, 4000, 5000), Finger(1, 6000, 5000)], 0);
  Check(Buttons = 'R+ R-', 'two fingers press right: ' + Buttons);

  Restore;
  Play(1000, [Finger(0, 3000, 5000), Finger(1, 5000, 5000), Finger(2, 7000, 5000)]);
  Play(1300, [Finger(0, 3000, 5000), Finger(1, 5000, 5000), Finger(2, 7000, 5000)], 1);
  Play(1400, [Finger(0, 3000, 5000), Finger(1, 5000, 5000), Finger(2, 7000, 5000)], 0);
  Check(Buttons = 'M+ M-', 'three fingers press middle: ' + Buttons);

  Restore;
  Settings[TouchpadRightClickArea] := 1;
  Fresh;
  Play(1000, [Finger(0, 9000, 6500)]);
  Play(1300, [Finger(0, 9000, 6500)], 1);
  Play(1400, [Finger(0, 9000, 6500)], 0);
  Check(Buttons = 'R+ R-', 'the bottom right corner presses right: ' + Buttons);

  { A finger drags while another holds the click. }
  Restore;
  Play(1000, [Finger(0, 5000, 6000)]);
  Play(1300, [Finger(0, 5000, 6000)], 1);
  Play(1320, [Finger(0, 5000, 6000), Finger(1, 3000, 2000)], 1);
  Play(1330, [Finger(0, 5000, 6000), Finger(1, 3000, 2000)], 1);
  Play(1340, [Finger(0, 5000, 6000), Finger(1, 3400, 2000)], 1);
  Play(1350, [Finger(0, 5000, 6000), Finger(1, 3800, 2000)], 1);
  Check(CountOf(ActionMove) > 0, 'a second finger drags while the click is held');
end;

procedure TestPalms;
begin
  Restore;
  Slide(0, 1000, 5000, 3000, 1000, 0, 10);
  Check(CountOf(ActionMove) > 0, 'a finger moves the pointer');

  Restore;
  Play(1000, [Finger(0, 5000, 3000, True, False)]);
  Play(1010, [Finger(0, 6000, 3000, True, False)]);
  Play(1020, [Finger(0, 7000, 3000, True, False)]);
  Check(CountOf(ActionMove) = 0, 'an unconfident contact is a palm');

  Restore;
  Play(1000, [Finger(0, 5000, 3000, True, True, 3000)]);
  Play(1010, [Finger(0, 6000, 3000, True, True, 3000)]);
  Check(CountOf(ActionMove) = 0, 'a large contact is a palm');

  Restore;
  Play(1000, [Finger(0, 300, 3000)]);
  Play(1100, [Finger(0, 350, 3200)]);
  Play(1300, [Finger(0, 400, 3500)]);
  Play(1310, [Finger(0, 2000, 3500)]);
  Check(CountOf(ActionMove) = 0, 'a touch staying at the side is a palm');

  Restore;
  Play(1000, [Finger(0, 300, 3000)]);
  Play(1050, [Finger(0, 1500, 3000)]);
  Play(1060, [Finger(0, 2000, 3000)]);
  Check(CountOf(ActionMove) > 0, 'a touch leaving the side at once counts');

  Settings[TouchpadPalmRejection] := 0;
  Fresh;
  Play(1000, [Finger(0, 5000, 3000, True, False)]);
  Play(1010, [Finger(0, 6000, 3000, True, False)]);
  Check(CountOf(ActionMove) > 0, 'palm rejection off');

  Restore;
  Engine.KeyTyped(1000);
  Play(1200, [Finger(0, 5000, 3000)]);
  Play(1210, [Finger(0, 6000, 3000)]);
  Play(1250, [Lift(0)]);
  Check((CountOf(ActionMove) = 0) and (Buttons = ''), 'touches while typing are ignored');
  Play(1600, [Finger(0, 5000, 3000)]);
  Play(1610, [Finger(0, 6000, 3000)]);
  Check(CountOf(ActionMove) > 0, 'after the typing delay touches count');
  Settings[TouchpadOffWhileTyping] := 0;
  Fresh;
  Engine.KeyTyped(1000);
  Play(1200, [Finger(0, 5000, 3000)]);
  Play(1210, [Finger(0, 6000, 3000)]);
  Check(CountOf(ActionMove) > 0, 'typing does not matter when set so');
end;

procedure TestSettingsPacking;
var
  Text: array[0..95] of Char;
  Back: TTouchpadSettings;
begin
  Check(PackedTouchpadSettingsBytes <= SizeOf(Text), 'the settings fit in a message');
  Settings := DefaultTouchpadSettings;
  Settings[TouchpadTypingDelay] := 1500;
  Settings[TouchpadSpeed] := 99;
  PackTouchpadSettings(Settings, @Text[0]);
  Back := UnpackTouchpadSettings(@Text[0]);
  Check(Back[TouchpadTypingDelay] = 1500, 'typing delay travels');
  Check(Back[TouchpadSpeed] = 20, 'a speed out of range is kept within it');
  Check(Back[TouchpadFourFingerSwipes] = TouchpadSwipeDesktops, 'defaults travel');
  Check(TouchpadSettingPath(TouchpadNaturalScroll) = 'Touchpad/NaturalScroll', 'setting path');
end;

begin
  Settings := DefaultTouchpadSettings;
  Engine := nil;
  TestTaps;
  TestDragging;
  TestMotion;
  TestScrolling;
  TestPinch;
  TestSwipes;
  TestClicks;
  TestPalms;
  TestSettingsPacking;
  Engine.Free;
  if Failures = 0 then
    WriteLn('TOUCHPAD GESTURE TEST PASSED (', Checks, ' checks)')
  else
  begin
    WriteLn('TOUCHPAD GESTURE TEST FAILED (', Failures, ' of ', Checks, ' checks)');
    Halt(1);
  end;
end.
