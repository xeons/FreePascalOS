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
  Animated images on screen. An animated image the loader flattened
  (Web.Loading.ImageAnimations: a TAnimatedImage whose frames are each
  the whole picture) is shown by copying the frame due into the image's
  own pixels, which is what the display list draws; the image's pixel
  generation moves (TImage.PixelsChanged), so the display list
  comparison paints just where the image is drawn and the scaled copy
  a painter keeps is made again.

  The time an animation has played only runs while it is seen: the
  raster says which animated images it drew (NoteImageDrawn). After a
  frame change the image waits for a paint that draws it; one that is
  not drawn by its next frame (off screen, under a hidden view, a
  window not painted) is paused there and costs nothing until a paint
  draws it again (TakeAnimationResumed tells the owner to ask for a
  frame). With reduced motion an animation shows its first frame.

  The states live on the painting thread, by image serial; one no
  longer asked about for half a minute (its image went) is forgotten.
}
unit Web.Paint.AnimatedImages;

{$mode objfpc}
{$H+}

interface

uses
  Image.Model;

{ Whether Image is an animation of whole frames the painter can play. }
function IsPlayableAnimation(Image: TImage): Boolean;
{ The raster drew some of Image (it was inside the area painted). }
procedure NoteImageDrawn(Image: TImage);
{ Brings Image's pixels to the frame due at Now (milliseconds, any
  steady clock): True when they changed. NextDue is lowered to the
  milliseconds until its next frame (left alone when there is none: a
  finished, paused or still animation). }
function AdvanceAnimatedImage(Image: TImage; Now: QWord; ReducedMotion: Boolean; var NextDue: Int64): Boolean;
{ True once after a paused animation was drawn again. }
function TakeAnimationResumed: Boolean;
{ The frame Image shows now (-1: not an animation being played). }
function ShownAnimationFrame(Image: TImage): Integer;

implementation

uses
  Image.Frames,
  Web.Loading.ImageAnimations;

const
  { An image not asked about for this long went. }
  ForgetAfterMilliseconds = 30000;

type
  TImageAnimationState = record
    Serial: Int64;
    { Milliseconds of animation shown so far. }
    Played: Int64;
    { When Played was last brought up to date. }
    LastTick: QWord;
    { When the image was last asked about. }
    LastSeen: QWord;
    Frame: Integer;
    { The frame changed and no paint has drawn it yet. }
    AwaitingPaint: Boolean;
    Paused: Boolean;
    { Drawn again after a pause: the clock starts at the next advance. }
    Restarting: Boolean;
  end;

var
  States: array of TImageAnimationState;
  StateCount: Integer;
  Resumed: Boolean;
  LastPrune: QWord;

function IsPlayableAnimation(Image: TImage): Boolean;
var
  Animation: TAnimatedImage;
  Index: Integer;
begin
  Result := False;
  if not (Image is TAnimatedImage) then
    Exit;
  Animation := TAnimatedImage(Image);
  if (Animation.FrameCount < 2) or (Animation.Pixels = nil) then
    Exit;
  for Index := 0 to Animation.FrameCount - 1 do
    if (Animation.Frames[Index].Image = nil) or (Animation.Frames[Index].Image.Width <> Animation.Width) or
      (Animation.Frames[Index].Image.Height <> Animation.Height) or
      (Animation.Frames[Index].Image.Pixels = nil) then
      Exit;
  Result := True;
end;

function FindState(Serial: Int64): Integer;
var
  Index: Integer;
begin
  for Index := 0 to StateCount - 1 do
    if States[Index].Serial = Serial then
      Exit(Index);
  Result := -1;
end;

function AddState(Serial: Int64; Now: QWord): Integer;
begin
  if StateCount >= Length(States) then
    SetLength(States, StateCount * 2 + 8);
  States[StateCount] := Default(TImageAnimationState);
  States[StateCount].Serial := Serial;
  States[StateCount].LastTick := Now;
  States[StateCount].LastSeen := Now;
  Result := StateCount;
  Inc(StateCount);
end;

procedure PruneStates(Now: QWord);
var
  Index: Integer;
begin
  if Now - LastPrune < 1000 then
    Exit;
  LastPrune := Now;
  Index := 0;
  while Index < StateCount do
    if (States[Index].LastSeen <> 0) and (Now - States[Index].LastSeen > ForgetAfterMilliseconds) then
    begin
      States[Index] := States[StateCount - 1];
      Dec(StateCount);
    end
    else
      Inc(Index);
end;

procedure NoteImageDrawn(Image: TImage);
var
  Index: Integer;
begin
  if not (Image is TAnimatedImage) or (TAnimatedImage(Image).FrameCount < 2) then
    Exit;
  Index := FindState(Image.Serial);
  if Index < 0 then
  begin
    { Drawn before the first advance: the animation starts with it. }
    Index := AddState(Image.Serial, 0);
    States[Index].Restarting := True;
    Resumed := True;
    Exit;
  end;
  States[Index].AwaitingPaint := False;
  if States[Index].Paused then
  begin
    States[Index].Paused := False;
    States[Index].Restarting := True;
    Resumed := True;
  end;
end;

procedure ShowFrame(Animation: TAnimatedImage; Frame: Integer);
begin
  Move(Animation.Frames[Frame].Image.Pixels^, Animation.Pixels^,
    PtrUInt(Animation.Width) * PtrUInt(Animation.Height) * SizeOf(LongWord));
  Animation.PixelsChanged;
end;

function AdvanceAnimatedImage(Image: TImage; Now: QWord; ReducedMotion: Boolean; var NextDue: Int64): Boolean;
var
  Index, Frame: Integer;
  ToNext: Int64;
begin
  Result := False;
  PruneStates(Now);
  if not IsPlayableAnimation(Image) then
    Exit;
  Index := FindState(Image.Serial);
  if Index < 0 then
  begin
    { Not drawn yet: it starts when a paint draws it. }
    Index := AddState(Image.Serial, Now);
    States[Index].Paused := True;
    Exit;
  end;
  States[Index].LastSeen := Now;
  if States[Index].Restarting then
  begin
    States[Index].Restarting := False;
    States[Index].LastTick := Now;
  end;
  if ReducedMotion then
  begin
    States[Index].LastTick := Now;
    if States[Index].Frame <> 0 then
    begin
      States[Index].Frame := 0;
      States[Index].Played := 0;
      ShowFrame(TAnimatedImage(Image), 0);
      Result := True;
    end;
    Exit;
  end;
  if States[Index].Paused then
    Exit;
  if States[Index].AwaitingPaint then
  begin
    { Its last frame was not drawn: out of sight, it waits there. }
    States[Index].Paused := True;
    Exit;
  end;
  if Now > States[Index].LastTick then
    Inc(States[Index].Played, Now - States[Index].LastTick);
  States[Index].LastTick := Now;
  Frame := AnimationFrameAt(TAnimatedImage(Image), States[Index].Played, ToNext);
  if (ToNext >= 0) and ((NextDue < 0) or (ToNext < NextDue)) then
    NextDue := ToNext;
  if Frame = States[Index].Frame then
    Exit;
  States[Index].Frame := Frame;
  States[Index].AwaitingPaint := True;
  ShowFrame(TAnimatedImage(Image), Frame);
  Result := True;
end;

function TakeAnimationResumed: Boolean;
begin
  Result := Resumed;
  Resumed := False;
end;

function ShownAnimationFrame(Image: TImage): Integer;
var
  Index: Integer;
begin
  Result := -1;
  if Image = nil then
    Exit;
  Index := FindState(Image.Serial);
  if Index >= 0 then
    Result := States[Index].Frame;
end;

end.
