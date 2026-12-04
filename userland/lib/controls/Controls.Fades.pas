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
  Fades: smooth changes of a control's parts from one look to another
  (a tab brightening under the pointer and dimming when it leaves).

  Each part has a key of the control's choosing (a page, an index) and
  a level from 0 (its plain look) to 255 (the other one, all the way),
  which FadeTo sends towards a target over a time (Controls.FadeLevels:
  quickly at first, gently at the end); Level is where it is now, which
  the control mixes its colours by as it paints. While a fade runs, a
  timer (Controls.Timers) ticks every FadeFrameInterval milliseconds
  and tells OnFrame which parts moved, for the control to paint just
  them again (InvalidatePart); with nothing fading the timer is
  stopped, so a still control costs nothing.

  The control owns its TFades and frees it before it goes.
}
unit Controls.Fades;

{$mode objfpc}

interface

uses
  Controls.Timers,
  Controls.Base;

type
  { Part Key moved: it is to be painted again. }
  TFadeFrameEvent = procedure(Key: PtrInt) of object;

  TFadeEntry = record
    Key: PtrInt;
    StartLevel: Byte;
    Target: Byte;
    Started: QWord;
    Duration: LongWord;
    { Over, and its last frame painted. }
    Settled: Boolean;
  end;

  TFades = class
  private
    FOwner: TControl;
    FEntries: array of TFadeEntry;
    FCount: LongInt;
    FTimer: TTimer;
    FOnFrame: TFadeFrameEvent;
    function IndexOf(Key: PtrInt): LongInt;
    procedure RemoveAt(Index: LongInt);
    procedure Frame(Sender: TTimer);
    procedure StopTimer;
  public
    { Owner: what the timer's ticks are delivered for, and painted again
      whole when there is no OnFrame. }
    constructor Create(Owner: TControl);
    destructor Destroy; override;
    { Part Key goes from where it is now to Target, all the way in
      FullDuration milliseconds (a part part of the way there takes its
      share of it). }
    procedure FadeTo(Key: PtrInt; Target: Byte; FullDuration: LongWord);
    { Part Key's level now (0 for a part that never faded). }
    function Level(Key: PtrInt): Byte;
    { Whether any part is still fading. }
    function Running: Boolean;
    { Every part back at 0 at once (the parts changed: tabs moved). }
    procedure Clear;
    property OnFrame: TFadeFrameEvent read FOnFrame write FOnFrame;
  end;

implementation

uses
  Controls.FadeLevels;

constructor TFades.Create(Owner: TControl);
begin
  inherited Create;
  FOwner := Owner;
end;

destructor TFades.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

function TFades.IndexOf(Key: PtrInt): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to FCount - 1 do
    if FEntries[Index].Key = Key then
      Exit(Index);
  Result := -1;
end;

procedure TFades.RemoveAt(Index: LongInt);
begin
  if Index < FCount - 1 then
    FEntries[Index] := FEntries[FCount - 1];
  Dec(FCount);
end;

function TFades.Level(Key: PtrInt): Byte;
var
  Index: LongInt;
begin
  Index := IndexOf(Key);
  if Index < 0 then
    Exit(0);
  with FEntries[Index] do
    Result := FadeLevelAt(StartLevel, Target, Started, TimerClock, Duration);
end;

procedure TFades.FadeTo(Key: PtrInt; Target: Byte; FullDuration: LongWord);
var
  Index: LongInt;
  Now: QWord;
  Current: Byte;
begin
  Current := Level(Key);
  Index := IndexOf(Key);
  if Index < 0 then
  begin
    if Target = 0 then
      Exit;
    if FCount = Length(FEntries) then
      SetLength(FEntries, 2 * FCount + 4);
    Index := FCount;
    Inc(FCount);
    FEntries[Index].Key := Key;
  end
  else if FEntries[Index].Target = Target then
    Exit;
  Now := TimerClock;
  FEntries[Index].StartLevel := Current;
  FEntries[Index].Target := Target;
  FEntries[Index].Started := Now;
  FEntries[Index].Duration := FadeDurationFor(Current, Target, FullDuration);
  FEntries[Index].Settled := False;
  if FTimer = nil then
  begin
    FTimer := TTimer.Create(FOwner);
    FTimer.OnTimer := @Frame;
    FTimer.Interval := FadeFrameInterval;
  end
  else if not FTimer.Enabled then
    FTimer.Start;
end;

function TFades.Running: Boolean;
var
  Index: LongInt;
  Now: QWord;
begin
  Now := TimerClock;
  for Index := 0 to FCount - 1 do
    if not FadeIsOver(FEntries[Index].Started, Now, FEntries[Index].Duration) then
      Exit(True);
  Result := False;
end;

procedure TFades.StopTimer;
begin
  if FTimer <> nil then
    FTimer.Stop;
end;

procedure TFades.Frame(Sender: TTimer);
var
  Index: LongInt;
  Now: QWord;
  Key: PtrInt;
  Moving: Boolean;
  Moved: Boolean;
begin
  Now := TimerClock;
  Moving := False;
  Index := 0;
  while Index < FCount do
  begin
    Key := FEntries[Index].Key;
    Moved := not FEntries[Index].Settled;
    if not FadeIsOver(FEntries[Index].Started, Now, FEntries[Index].Duration) then
    begin
      Moving := True;
      Inc(Index);
    end
    else if FEntries[Index].Target = 0 then
      { Back at its plain look: forgotten. }
      RemoveAt(Index)
    else
    begin
      FEntries[Index].Settled := True;
      Inc(Index);
    end;
    if not Moved then
      Continue;
    if Assigned(FOnFrame) then
      FOnFrame(Key)
    else
      FOwner.Invalidate;
  end;
  if not Moving then
    StopTimer;
end;

procedure TFades.Clear;
begin
  FCount := 0;
  StopTimer;
end;

end.
