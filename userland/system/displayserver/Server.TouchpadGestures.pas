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
  Gestures of several fingers:

    - two fingers either scroll (they move together: their centre goes
      1.5 mm) or pinch (the distance between them changes by 4 mm, and
      by more than twice what their centre moved). A pinch zooms a step
      each time the distance grows or shrinks by a tenth;
    - three or four fingers swipe once their centre has gone 10 mm,
      in the direction it mostly went; going on sideways makes a further
      step every 25 mm (the next window in the switcher).

  What a swipe does is the settings' (Server.Touchpad maps it).
}
unit Server.TouchpadGestures;

{$mode objfpc}

interface

uses
  Server.TouchpadTypes;

const
  ScrollStartTravel = 150;
  PinchStartChange = 400;
  SwipeStartTravel = 1000;
  SwipeStepTravel = 2500;

type
  TTwoFingerKind = (TwoFingersUndecided, TwoFingersScroll, TwoFingersPinch);

  TSwipe = record
    Active: Boolean;
    Fingers: Integer;
    Direction: TSwipeDirection;
    StartX: LongInt;
    StartY: LongInt;
    { Where along the sideways axis the last step was. }
    StepOrigin: LongInt;
  end;

  TPinch = record
    LastDistance: LongInt;
  end;

{ What two fingers are doing, from how their centre and their distance
  changed since they touched. }
function ClassifyTwoFingers(CentreTravel, DistanceChange: LongInt; PinchAllowed, ScrollAllowed: Boolean): TTwoFingerKind;

procedure StartPinch(var Pinch: TPinch; Spread: LongInt);
procedure PinchTo(var Pinch: TPinch; Spread: LongInt; var Actions: TTouchpadActions);

{ Fingers' centre where they all touched. }
procedure StartSwipe(var Swipe: TSwipe; Fingers: Integer; CentreX, CentreY: LongInt);
{ The centre moved: the swipe begins, or steps. }
procedure SwipeTo(var Swipe: TSwipe; CentreX, CentreY: LongInt; var Actions: TTouchpadActions);
procedure EndSwipe(var Swipe: TSwipe; var Actions: TTouchpadActions);

implementation

function ClassifyTwoFingers(CentreTravel, DistanceChange: LongInt; PinchAllowed, ScrollAllowed: Boolean): TTwoFingerKind;
begin
  Result := TwoFingersUndecided;
  if PinchAllowed and (Abs(DistanceChange) >= PinchStartChange) and (Abs(DistanceChange) > 2 * CentreTravel) then
    Exit(TwoFingersPinch);
  if ScrollAllowed and (CentreTravel >= ScrollStartTravel) and (Abs(DistanceChange) <= 2 * CentreTravel) then
    Exit(TwoFingersScroll);
end;

procedure StartPinch(var Pinch: TPinch; Spread: LongInt);
begin
  Pinch.LastDistance := Spread;
end;

procedure PinchTo(var Pinch: TPinch; Spread: LongInt; var Actions: TTouchpadActions);
begin
  if Pinch.LastDistance <= 0 then
  begin
    Pinch.LastDistance := Spread;
    Exit;
  end;
  while Spread * 10 >= Pinch.LastDistance * 11 do
  begin
    AddZoom(Actions, 1);
    Pinch.LastDistance := Pinch.LastDistance * 11 div 10;
  end;
  while Spread * 11 <= Pinch.LastDistance * 10 do
  begin
    AddZoom(Actions, -1);
    Pinch.LastDistance := Pinch.LastDistance * 10 div 11;
    if Pinch.LastDistance <= 0 then
      Break;
  end;
end;

procedure StartSwipe(var Swipe: TSwipe; Fingers: Integer; CentreX, CentreY: LongInt);
begin
  Swipe.Active := False;
  Swipe.Fingers := Fingers;
  Swipe.StartX := CentreX;
  Swipe.StartY := CentreY;
end;

function Sideways(Direction: TSwipeDirection): Boolean;
begin
  Result := Direction in [SwipeLeft, SwipeRight];
end;

procedure SwipeTo(var Swipe: TSwipe; CentreX, CentreY: LongInt; var Actions: TTouchpadActions);
var
  DeltaX: LongInt;
  DeltaY: LongInt;
begin
  DeltaX := CentreX - Swipe.StartX;
  DeltaY := CentreY - Swipe.StartY;
  if not Swipe.Active then
  begin
    if Distance(DeltaX, DeltaY) < SwipeStartTravel then
      Exit;
    if Abs(DeltaX) >= Abs(DeltaY) then
    begin
      if DeltaX < 0 then
        Swipe.Direction := SwipeLeft
      else
        Swipe.Direction := SwipeRight;
    end
    else if DeltaY < 0 then
      Swipe.Direction := SwipeUp
    else
      Swipe.Direction := SwipeDown;
    Swipe.Active := True;
    Swipe.StepOrigin := CentreX;
    AddSwipe(Actions, ActionSwipeBegin, Swipe.Fingers, Swipe.Direction);
    Exit;
  end;
  if not Sideways(Swipe.Direction) then
    Exit;
  while CentreX - Swipe.StepOrigin >= SwipeStepTravel do
  begin
    AddSwipe(Actions, ActionSwipeStep, Swipe.Fingers, SwipeRight);
    Inc(Swipe.StepOrigin, SwipeStepTravel);
  end;
  while Swipe.StepOrigin - CentreX >= SwipeStepTravel do
  begin
    AddSwipe(Actions, ActionSwipeStep, Swipe.Fingers, SwipeLeft);
    Dec(Swipe.StepOrigin, SwipeStepTravel);
  end;
end;

procedure EndSwipe(var Swipe: TSwipe; var Actions: TTouchpadActions);
begin
  if Swipe.Active then
    AddSwipe(Actions, ActionSwipeEnd, Swipe.Fingers, Swipe.Direction);
  Swipe.Active := False;
end;

end.
