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
  Frame timers: a steady rhythm for games and animations.

  OnFrame comes about FramesPerSecond times a second with the number of
  fixed steps (StepSeconds long each) due since the last one, counted on
  the monotonic clock in nanoseconds (Controls.FramePacing): the program
  advances its simulation that many steps and invalidates what it
  draws, and its motion keeps the same speed whatever the timer's
  granularity or the load. A tick that finds no step due is not passed
  on. After a stall at most MaximumSteps are passed at once.

  It runs on a TTimer (one kernel timer shared by all, waited on by the
  message loop), set again after each tick for the next step's time, so
  60 frames a second really are 60 rather than 62.5 (16 ms ticks).
  Stop it while the game is paused or its window is hidden, so an idle
  program does not wake.
}
unit Controls.FrameTimer;

{$mode objfpc}

interface

uses
  Windowing.Messages,
  Controls.FramePacing,
  Controls.Timers;

type
  TFrameTimer = class;
  TFrameEvent = procedure(Sender: TFrameTimer; Steps: LongInt) of object;

  TFrameTimer = class
  private
    FTimer: TTimer;
    FPacer: TFramePacer;
    FFramesPerSecond: LongWord;
    FRunning: Boolean;
    FOnFrame: TFrameEvent;
    procedure Tick(Sender: TTimer);
    procedure SetFramesPerSecond(Value: LongWord);
    function GetStepSeconds: Double;
    function GetStepCount: QWord;
    function GetMaximumSteps: LongInt;
    procedure SetMaximumSteps(Value: LongInt);
  public
    { Stopped; AOwner as a TTimer's (its display scale selected before
      OnFrame). }
    constructor Create(AOwner: TMessageReceiver = nil; AFramesPerSecond: LongWord = DefaultFramesPerSecond);
    destructor Destroy; override;
    { Runs from now: the first frame a step from now. }
    procedure Start;
    procedure Stop;
    property Running: Boolean read FRunning;
    property FramesPerSecond: LongWord read FFramesPerSecond write SetFramesPerSecond;
    property StepSeconds: Double read GetStepSeconds;
    { Steps passed to OnFrame since Start. }
    property StepCount: QWord read GetStepCount;
    property MaximumSteps: LongInt read GetMaximumSteps write SetMaximumSteps;
    property OnFrame: TFrameEvent read FOnFrame write FOnFrame;
  end;

{ The clock frame timers count on: nanoseconds since the system started. }
function FrameClock: QWord;

implementation

uses
  Sys.Time;

function FrameClock: QWord;
begin
  Result := MonotonicNanoseconds;
end;

constructor TFrameTimer.Create(AOwner: TMessageReceiver; AFramesPerSecond: LongWord);
begin
  inherited Create;
  FTimer := TTimer.Create(AOwner);
  FTimer.Enabled := False;
  FTimer.OnTimer := @Tick;
  FFramesPerSecond := AFramesPerSecond;
  ResetFramePacer(FPacer, FFramesPerSecond, FrameClock);
end;

destructor TFrameTimer.Destroy;
begin
  FTimer.Free;
  inherited Destroy;
end;

procedure TFrameTimer.Start;
var
  Steps: LongInt;
begin
  Steps := FPacer.MaximumSteps;
  ResetFramePacer(FPacer, FFramesPerSecond, FrameClock);
  FPacer.MaximumSteps := Steps;
  FRunning := True;
  FTimer.Interval := MillisecondsToNextStep(FPacer, FrameClock);
  FTimer.Start;
end;

procedure TFrameTimer.Stop;
begin
  FRunning := False;
  FTimer.Stop;
end;

procedure TFrameTimer.Tick(Sender: TTimer);
var
  Steps: LongInt;
begin
  if not FRunning then
    Exit;
  Steps := TakeDueSteps(FPacer, FrameClock);
  if (Steps > 0) and Assigned(FOnFrame) then
    FOnFrame(Self, Steps);
  { OnFrame may have stopped it. }
  if FRunning then
    FTimer.Interval := MillisecondsToNextStep(FPacer, FrameClock);
end;

procedure TFrameTimer.SetFramesPerSecond(Value: LongWord);
begin
  if Value = FFramesPerSecond then
    Exit;
  FFramesPerSecond := Value;
  if FRunning then
    Start
  else
    ResetFramePacer(FPacer, FFramesPerSecond, FrameClock);
end;

function TFrameTimer.GetStepSeconds: Double;
begin
  Result := Controls.FramePacing.StepSeconds(FPacer);
end;

function TFrameTimer.GetStepCount: QWord;
begin
  Result := FPacer.StepCount;
end;

function TFrameTimer.GetMaximumSteps: LongInt;
begin
  Result := FPacer.MaximumSteps;
end;

procedure TFrameTimer.SetMaximumSteps(Value: LongInt);
begin
  if Value < 1 then
    Value := 1;
  FPacer.MaximumSteps := Value;
end;

end.
