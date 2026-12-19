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
  What a touchpad's fingers mean, frame by frame: the engine follows each
  finger (Server.TouchpadTypes' TFingerTrack), leaves out palms
  (Server.TouchpadPalms), and by how many fingers count decides:

    one finger         moves the pointer (Server.TouchpadPointer), or
                       scrolls along an edge with edge scrolling on;
    two fingers        scroll or pinch (Server.TouchpadGestures,
                       Server.TouchpadScrolling);
    three or four      swipe;
    the pad's button   a click: on a clickpad the left button, the right
                       with two fingers or in the bottom right corner (as
                       set), the middle with three; while it is held one
                       finger drags.

  Taps go alongside (Server.TouchpadTaps). After a gesture of several
  fingers nothing moves the pointer until every finger has lifted, so
  the last finger lifting does not jerk it.

  The engine only answers frames and ticks with actions; it has no clock
  and calls nothing (tools/TouchpadGestureTest plays it timed fingers).
}
unit Server.TouchpadEngine;

{$mode objfpc}

interface

uses
  Server.TouchpadTypes,
  Server.TouchpadPalms,
  Server.TouchpadTaps,
  Server.TouchpadScrolling,
  Server.TouchpadGestures,
  Windowing.TouchpadOptions;

type
  TTouchpadMode = (ModeIdle, ModePointer, ModeTwoFingers, ModeScroll, ModePinch, ModeSwipe, ModeEdgeScroll,
    ModeDone);

  TTouchpadEngine = class
  private
    FSettings: TTouchpadSettings;
    FTracks: TFingerTracks;
    FTapper: TTapper;
    FScroller: TScroller;
    FSwipe: TSwipe;
    FPinch: TPinch;
    FPalms: TPalmRules;
    FMode: TTouchpadMode;
    FCount: Integer;
    FSequenceTravel: LongInt;
    FScrolled: Boolean;
    FLastTime: QWord;
    FHasLastTime: Boolean;
    FPadWidth: LongInt;
    FPadHeight: LongInt;
    FClickpad: Boolean;
    FButtonHeld: Boolean;
    FButtonActing: LongWord;
    FSeparateButtons: LongWord;
    FTwoStartX: LongInt;
    FTwoStartY: LongInt;
    FTwoStartSpread: LongInt;
    FEdgeVertical: Boolean;
    function Setting(Which: TTouchpadSetting): Boolean;
    function TapOptions: TTapOptions;
    function ScrollOptions: TScrollOptions;
    procedure FollowContact(constref Contact: TTouchContact; Time: QWord);
    function CountedFingers: Integer;
    function Counts(Slot: Integer): Boolean;
    procedure Centre(out X, Y: LongInt);
    procedure CentreDelta(out DeltaX, DeltaY: LongInt);
    function Spread: LongInt;
    function MostMoved: Integer;
    procedure TakeButtons(Buttons: LongWord; var Actions: TTouchpadActions);
    function ClickButton: LongWord;
    procedure FingersChanged(Previous: Integer; Time: QWord; var Actions: TTouchpadActions);
    procedure FingersMoved(Elapsed: QWord; Time: QWord; var Actions: TTouchpadActions);
    procedure StartOneFinger;
  public
    constructor Create;
    procedure ChangeSettings(const Settings: TTouchpadSettings);
    { A key (not a modifier) was pressed: typing. }
    procedure KeyTyped(Time: QWord);
    procedure TakeFrame(constref Frame: TTouchFrame; var Actions: TTouchpadActions);
    procedure Tick(Time: QWord; var Actions: TTouchpadActions);
    { When Tick is next needed (0: not). }
    function NextDeadline: QWord;
    { Everything let go (the touchpad was turned off). }
    procedure Reset(var Actions: TTouchpadActions);
    property Mode: TTouchpadMode read FMode;
  end;

implementation

uses
  Server.TouchpadPointer;

const
  ClickAreaMaximumHeight = 1200;
  EdgeScrollMaximum = 800;

  { TTouchFrame.Kind (Abi.Touchpads.inc's flags). }
  KindClickpad = $1;
  KindReportsConfidence = $4;
  KindReportsContactSize = $8;

constructor TTouchpadEngine.Create;
begin
  inherited Create;
  FSettings := DefaultTouchpadSettings;
  FPadWidth := 10000;
  FPadHeight := 6000;
  FClickpad := True;
end;

procedure TTouchpadEngine.ChangeSettings(const Settings: TTouchpadSettings);
begin
  FSettings := Settings;
  FPalms.Rejecting := Setting(TouchpadPalmRejection);
  FPalms.OffWhileTyping := Setting(TouchpadOffWhileTyping);
  FPalms.TypingDelay := FSettings[TouchpadTypingDelay];
  FPalms.RightEdgeScrolls := Setting(TouchpadEdgeScroll);
end;

function TTouchpadEngine.Setting(Which: TTouchpadSetting): Boolean;
begin
  Result := FSettings[Which] <> 0;
end;

function TTouchpadEngine.TapOptions: TTapOptions;
begin
  Result.TapToClick := Setting(TouchpadTapToClick);
  Result.TapAndDrag := Setting(TouchpadTapAndDrag);
  Result.DragLock := Setting(TouchpadDragLock);
end;

function TTouchpadEngine.ScrollOptions: TScrollOptions;
begin
  Result.Natural := Setting(TouchpadNaturalScroll);
  Result.Horizontal := Setting(TouchpadHorizontalScroll) or ((FMode = ModeEdgeScroll) and not FEdgeVertical);
  Result.Kinetic := Setting(TouchpadKineticScroll);
  Result.Speed := FSettings[TouchpadScrollSpeed];
end;

procedure TTouchpadEngine.KeyTyped(Time: QWord);
begin
  FPalms.LastKeyTime := Time;
  FPalms.HasTyped := True;
end;

{ --- Fingers ------------------------------------------------------------------------- }

procedure TTouchpadEngine.FollowContact(constref Contact: TTouchContact; Time: QWord);
var
  Track: ^TFingerTrack;
  Travel: LongInt;
begin
  if (Contact.Slot < 0) or (Contact.Slot >= TouchpadSlots) then
    Exit;
  Track := @FTracks[Contact.Slot];
  if not Contact.Touching then
  begin
    Track^.Active := False;
    Exit;
  end;
  Track^.Width := Contact.Width;
  Track^.Height := Contact.Height;
  Track^.Confident := Contact.Confident;
  if not Track^.Active then
  begin
    Track^.Active := True;
    Track^.DownX := Contact.X;
    Track^.DownY := Contact.Y;
    Track^.DownTime := Time;
    Track^.CentreX := Contact.X;
    Track^.CentreY := Contact.Y;
    Track^.X := Contact.X;
    Track^.Y := Contact.Y;
    Track^.LastX := Contact.X;
    Track^.LastY := Contact.Y;
    Track^.Travel := 0;
    Track^.Ignored := IgnoredAtStart(FPalms, Track^, Time);
    Track^.AtEdge := not Track^.Ignored and FPalms.Rejecting and InSideZone(FPalms, Contact.X);
    { A finger touching stops a flick's scrolling. }
    StopKinetic(FScroller);
    Exit;
  end;
  Track^.LastX := Track^.X;
  Track^.LastY := Track^.Y;
  FilterJitter(Track^, Contact.X, Contact.Y);
  Travel := Distance(Contact.X - Track^.DownX, Contact.Y - Track^.DownY);
  if Travel > Track^.Travel then
    Track^.Travel := Travel;
  if not Track^.Ignored and BecomesIgnored(FPalms, Track^) then
    Track^.Ignored := True;
  if Track^.AtEdge then
  begin
    if EscapedEdge(FPalms, Track^, Time) then
    begin
      Track^.AtEdge := False;
      { It counts from here: no jump. }
      Track^.LastX := Track^.X;
      Track^.LastY := Track^.Y;
    end
    else if Time > Track^.DownTime + EdgeEscapeMilliseconds then
    begin
      Track^.AtEdge := False;
      Track^.Ignored := True;
    end;
  end;
end;

function TTouchpadEngine.Counts(Slot: Integer): Boolean;
begin
  Result := FTracks[Slot].Active and not FTracks[Slot].Ignored and not FTracks[Slot].AtEdge;
end;

function TTouchpadEngine.CountedFingers: Integer;
var
  Slot: Integer;
begin
  Result := 0;
  for Slot := 0 to TouchpadSlots - 1 do
    if Counts(Slot) then
      Inc(Result);
end;

procedure TTouchpadEngine.Centre(out X, Y: LongInt);
var
  Slot: Integer;
  Count: Integer;
  SumX: Int64;
  SumY: Int64;
begin
  Count := 0;
  SumX := 0;
  SumY := 0;
  for Slot := 0 to TouchpadSlots - 1 do
    if Counts(Slot) then
    begin
      Inc(SumX, FTracks[Slot].X);
      Inc(SumY, FTracks[Slot].Y);
      Inc(Count);
    end;
  if Count = 0 then
    Count := 1;
  X := LongInt(SumX div Count);
  Y := LongInt(SumY div Count);
end;

procedure TTouchpadEngine.CentreDelta(out DeltaX, DeltaY: LongInt);
var
  Slot: Integer;
  Count: Integer;
  SumX: LongInt;
  SumY: LongInt;
begin
  Count := 0;
  SumX := 0;
  SumY := 0;
  for Slot := 0 to TouchpadSlots - 1 do
    if Counts(Slot) then
    begin
      Inc(SumX, FTracks[Slot].X - FTracks[Slot].LastX);
      Inc(SumY, FTracks[Slot].Y - FTracks[Slot].LastY);
      Inc(Count);
    end;
  if Count = 0 then
    Count := 1;
  DeltaX := SumX div Count;
  DeltaY := SumY div Count;
end;

{ The distance between the first two counted fingers. }
function TTouchpadEngine.Spread: LongInt;
var
  Slot: Integer;
  First: Integer;
begin
  First := -1;
  for Slot := 0 to TouchpadSlots - 1 do
    if Counts(Slot) then
    begin
      if First < 0 then
        First := Slot
      else
        Exit(Distance(FTracks[Slot].X - FTracks[First].X, FTracks[Slot].Y - FTracks[First].Y));
    end;
  Result := 0;
end;

function TTouchpadEngine.MostMoved: Integer;
var
  Slot: Integer;
  Best: LongInt;
  Moved: LongInt;
begin
  Result := -1;
  Best := -1;
  for Slot := 0 to TouchpadSlots - 1 do
    if Counts(Slot) then
    begin
      Moved := Distance(FTracks[Slot].X - FTracks[Slot].LastX, FTracks[Slot].Y - FTracks[Slot].LastY);
      if Moved > Best then
      begin
        Best := Moved;
        Result := Slot;
      end;
    end;
end;

{ --- Buttons ------------------------------------------------------------------------- }

function TTouchpadEngine.ClickButton: LongWord;
var
  Slot: Integer;
  Lowest: Integer;
  AreaHeight: LongInt;
  Fingers: Integer;
begin
  if Setting(TouchpadRightClickArea) then
  begin
    { The finger lowest on the pad is the one pressing. }
    Lowest := -1;
    for Slot := 0 to TouchpadSlots - 1 do
      if FTracks[Slot].Active and ((Lowest < 0) or (FTracks[Slot].Y > FTracks[Lowest].Y)) then
        Lowest := Slot;
    AreaHeight := FPadHeight div 6;
    if AreaHeight > ClickAreaMaximumHeight then
      AreaHeight := ClickAreaMaximumHeight;
    if (Lowest >= 0) and (FTracks[Lowest].Y >= FPadHeight - AreaHeight) and (FTracks[Lowest].X >= FPadWidth div 2) then
      Exit(TouchpadButtonRight);
  end;
  if Setting(TouchpadFingerCountClick) then
  begin
    Fingers := CountedFingers;
    if Fingers = 2 then
      Exit(TouchpadButtonRight);
    if Fingers >= 3 then
      Exit(TouchpadButtonMiddle);
  end;
  Result := TouchpadButtonLeft;
end;

procedure TTouchpadEngine.TakeButtons(Buttons: LongWord; var Actions: TTouchpadActions);
const
  BitButtons: array[0..2] of LongWord = (TouchpadButtonLeft, TouchpadButtonRight, TouchpadButtonMiddle);
var
  Held: Boolean;
  Bit: Integer;
begin
  if FClickpad then
  begin
    Held := (Buttons and 1) <> 0;
    if Held and not FButtonHeld then
    begin
      FButtonActing := ClickButton;
      AddButton(Actions, FButtonActing, True);
    end
    else if FButtonHeld and not Held then
      AddButton(Actions, FButtonActing, False);
    FButtonHeld := Held;
    Exit;
  end;
  for Bit := 0 to 2 do
    if ((Buttons xor FSeparateButtons) and (LongWord(1) shl Bit)) <> 0 then
      AddButton(Actions, BitButtons[Bit], (Buttons and (LongWord(1) shl Bit)) <> 0);
  FSeparateButtons := Buttons and 7;
  FButtonHeld := FSeparateButtons <> 0;
end;

{ --- Fingers counted ------------------------------------------------------------------- }

procedure TTouchpadEngine.StartOneFinger;
var
  Slot: Integer;
  Zone: LongInt;
begin
  FMode := ModePointer;
  if not Setting(TouchpadEdgeScroll) then
    Exit;
  for Slot := 0 to TouchpadSlots - 1 do
    if Counts(Slot) then
    begin
      Zone := EdgeZoneWidth(FPadWidth);
      if Zone > EdgeScrollMaximum then
        Zone := EdgeScrollMaximum;
      if FTracks[Slot].DownX >= FPadWidth - Zone then
      begin
        FMode := ModeEdgeScroll;
        FEdgeVertical := True;
      end
      else if FTracks[Slot].DownY >= FPadHeight - EdgeZoneWidth(FPadHeight) then
      begin
        FMode := ModeEdgeScroll;
        FEdgeVertical := False;
      end;
      Exit;
    end;
end;

procedure TTouchpadEngine.FingersChanged(Previous: Integer; Time: QWord; var Actions: TTouchpadActions);
var
  X: LongInt;
  Y: LongInt;
begin
  if FMode = ModeSwipe then
    EndSwipe(FSwipe, Actions);
  if FCount = 0 then
  begin
    if FScrolled then
      EndScroll(FScroller, ScrollOptions, Time);
    FScrolled := False;
    FMode := ModeIdle;
    Exit;
  end;
  case FCount of
    1:
      if Previous = 0 then
        StartOneFinger
      else
        FMode := ModeDone;
    2:
      if FMode in [ModeIdle, ModePointer, ModeEdgeScroll] then
      begin
        FMode := ModeTwoFingers;
        Centre(FTwoStartX, FTwoStartY);
        FTwoStartSpread := Spread;
      end
      else
        FMode := ModeDone;
  else
    if (FMode in [ModeIdle, ModePointer, ModeTwoFingers, ModeEdgeScroll]) or
       ((FMode = ModeSwipe) and not FSwipe.Active) then
    begin
      Centre(X, Y);
      StartSwipe(FSwipe, FCount, X, Y);
      FMode := ModeSwipe;
    end
    else
      FMode := ModeDone;
  end;
end;

function SwipeSetting(Fingers: Integer): TTouchpadSetting;
begin
  if Fingers = 3 then
    Result := TouchpadThreeFingerSwipes
  else
    Result := TouchpadFourFingerSwipes;
end;

procedure TTouchpadEngine.FingersMoved(Elapsed: QWord; Time: QWord; var Actions: TTouchpadActions);
var
  Slot: Integer;
  DeltaX: LongInt;
  DeltaY: LongInt;
  MoveX: LongInt;
  MoveY: LongInt;
  X: LongInt;
  Y: LongInt;
  Kind: TTwoFingerKind;
begin
  { A finger drags while the pad's button is held, however many rest. }
  if FButtonHeld and FClickpad and (FCount >= 1) then
  begin
    Slot := MostMoved;
    if Slot < 0 then
      Exit;
    DeltaX := FTracks[Slot].X - FTracks[Slot].LastX;
    DeltaY := FTracks[Slot].Y - FTracks[Slot].LastY;
    PointerDelta(DeltaX, DeltaY, Elapsed, FSettings[TouchpadSpeed], FSettings[TouchpadAcceleration], MoveX, MoveY);
    AddMove(Actions, MoveX, MoveY);
    Exit;
  end;
  case FMode of
    ModePointer:
      begin
        CentreDelta(DeltaX, DeltaY);
        PointerDelta(DeltaX, DeltaY, Elapsed, FSettings[TouchpadSpeed], FSettings[TouchpadAcceleration],
          MoveX, MoveY);
        AddMove(Actions, MoveX, MoveY);
      end;
    ModeEdgeScroll:
      begin
        CentreDelta(DeltaX, DeltaY);
        if FEdgeVertical then
          ScrollBy(FScroller, ScrollOptions, 0, DeltaY, Time, Actions)
        else
          ScrollBy(FScroller, ScrollOptions, DeltaX, 0, Time, Actions);
        FScrolled := True;
      end;
    ModeTwoFingers:
      begin
        Centre(X, Y);
        Kind := ClassifyTwoFingers(Distance(X - FTwoStartX, Y - FTwoStartY), Spread - FTwoStartSpread,
          Setting(TouchpadPinchZoom), Setting(TouchpadTwoFingerScroll));
        if Kind = TwoFingersScroll then
        begin
          FMode := ModeScroll;
          FScrolled := True;
        end
        else if Kind = TwoFingersPinch then
        begin
          FMode := ModePinch;
          StartPinch(FPinch, FTwoStartSpread);
          PinchTo(FPinch, Spread, Actions);
        end;
      end;
    ModeScroll:
      begin
        CentreDelta(DeltaX, DeltaY);
        ScrollBy(FScroller, ScrollOptions, DeltaX, DeltaY, Time, Actions);
      end;
    ModePinch:
      PinchTo(FPinch, Spread, Actions);
    ModeSwipe:
      if FSettings[SwipeSetting(FSwipe.Fingers)] <> TouchpadSwipeNothing then
      begin
        Centre(X, Y);
        SwipeTo(FSwipe, X, Y, Actions);
      end;
  end;
end;

{ --- Frames and time ------------------------------------------------------------------- }

procedure TTouchpadEngine.TakeFrame(constref Frame: TTouchFrame; var Actions: TTouchpadActions);
var
  Index: Integer;
  Elapsed: QWord;
  Previous: Integer;
  Slot: Integer;
begin
  Elapsed := 0;
  if FHasLastTime and (Frame.Time > FLastTime) then
    Elapsed := Frame.Time - FLastTime;
  FLastTime := Frame.Time;
  FHasLastTime := True;
  if Frame.PadWidth > 0 then
    FPadWidth := Frame.PadWidth;
  if Frame.PadHeight > 0 then
    FPadHeight := Frame.PadHeight;
  FClickpad := (Frame.Kind and KindClickpad) <> 0;
  FPalms.PadWidth := FPadWidth;
  FPalms.HasConfidence := (Frame.Kind and KindReportsConfidence) <> 0;
  FPalms.HasSize := (Frame.Kind and KindReportsContactSize) <> 0;

  for Index := 0 to Frame.ContactCount - 1 do
    FollowContact(Frame.Contacts[Index], Frame.Time);
  Previous := FCount;
  FCount := CountedFingers;
  for Slot := 0 to TouchpadSlots - 1 do
    if Counts(Slot) and (FTracks[Slot].Travel > FSequenceTravel) then
      FSequenceTravel := FTracks[Slot].Travel;

  TakeButtons(Frame.Buttons, Actions);
  TapFrame(FTapper, TapOptions, FCount, FSequenceTravel, FButtonHeld, Frame.Time, Actions);
  if FCount <> Previous then
    FingersChanged(Previous, Frame.Time, Actions)
  else if FCount > 0 then
    FingersMoved(Elapsed, Frame.Time, Actions);
  if FCount = 0 then
    FSequenceTravel := 0;
end;

procedure TTouchpadEngine.Tick(Time: QWord; var Actions: TTouchpadActions);
begin
  TapTick(FTapper, Time, Actions);
  KineticTick(FScroller, ScrollOptions, Time, Actions);
end;

function TTouchpadEngine.NextDeadline: QWord;
var
  Kinetic: QWord;
begin
  Result := TapDeadline(FTapper);
  Kinetic := KineticDeadline(FScroller);
  if (Kinetic <> 0) and ((Result = 0) or (Kinetic < Result)) then
    Result := Kinetic;
end;

procedure TTouchpadEngine.Reset(var Actions: TTouchpadActions);
var
  Slot: Integer;
begin
  ResetTaps(FTapper, Actions);
  if FButtonHeld then
  begin
    if FClickpad then
      AddButton(Actions, FButtonActing, False)
    else
      TakeButtons(0, Actions);
  end;
  FButtonHeld := False;
  FSeparateButtons := 0;
  if FMode = ModeSwipe then
    EndSwipe(FSwipe, Actions);
  StopKinetic(FScroller);
  for Slot := 0 to TouchpadSlots - 1 do
    FTracks[Slot].Active := False;
  FCount := 0;
  FMode := ModeIdle;
  FScrolled := False;
  FSequenceTravel := 0;
end;

end.
