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
  Frame pacing: how many fixed steps of a simulation are due, on a clock
  in nanoseconds.

  A game or an animation that moves in fixed steps (1/60 s each, say)
  stays steady however its ticks arrive: each tick counts the steps whose
  time has come since the last one and keeps the remainder for the next,
  so 60 steps run each second even when the ticks come every 16 or 17
  milliseconds. After a stall (the program busy, the machine suspended)
  no more than MaximumSteps are run at once and the rest is dropped,
  rather than the simulation racing to catch up.

  Plain arithmetic, tried on the host (tools/ArcadeTest).
}
unit Controls.FramePacing;

{$mode objfpc}

interface

const
  DefaultFramesPerSecond = 60;
  DefaultMaximumSteps = 5;

type
  TFramePacer = record
    { Nanoseconds a step lasts. }
    StepNanoseconds: QWord;
    { When the next step is due. }
    NextStep: QWord;
    MaximumSteps: LongInt;
    { Steps counted since Reset. }
    StepCount: QWord;
  end;

{ A pacer at FramesPerSecond (1 to 1000) whose first step is due a step
  after Now. }
procedure ResetFramePacer(out Pacer: TFramePacer; FramesPerSecond: LongWord; Now: QWord);
{ The steps due at Now (0 to MaximumSteps); the next is then due after
  Now. }
function TakeDueSteps(var Pacer: TFramePacer; Now: QWord): LongInt;
{ Whole milliseconds from Now until the next step is due (at least 1),
  for a timer to wait. }
function MillisecondsToNextStep(const Pacer: TFramePacer; Now: QWord): LongWord;
{ Seconds a step lasts. }
function StepSeconds(const Pacer: TFramePacer): Double;

implementation

const
  NanosecondsPerSecond = 1000000000;
  NanosecondsPerMillisecond = 1000000;

procedure ResetFramePacer(out Pacer: TFramePacer; FramesPerSecond: LongWord; Now: QWord);
begin
  if FramesPerSecond < 1 then
    FramesPerSecond := 1;
  if FramesPerSecond > 1000 then
    FramesPerSecond := 1000;
  Pacer.StepNanoseconds := NanosecondsPerSecond div FramesPerSecond;
  Pacer.NextStep := Now + Pacer.StepNanoseconds;
  Pacer.MaximumSteps := DefaultMaximumSteps;
  Pacer.StepCount := 0;
end;

function TakeDueSteps(var Pacer: TFramePacer; Now: QWord): LongInt;
var
  Due: QWord;
begin
  if Now < Pacer.NextStep then
    Exit(0);
  Due := (Now - Pacer.NextStep) div Pacer.StepNanoseconds + 1;
  if Due > QWord(Pacer.MaximumSteps) then
  begin
    { Too far behind: run the most allowed and start counting afresh. }
    Result := Pacer.MaximumSteps;
    Pacer.NextStep := Now + Pacer.StepNanoseconds;
  end
  else
  begin
    Result := LongInt(Due);
    Pacer.NextStep := Pacer.NextStep + Due * Pacer.StepNanoseconds;
  end;
  Inc(Pacer.StepCount, Result);
end;

function MillisecondsToNextStep(const Pacer: TFramePacer; Now: QWord): LongWord;
begin
  if Now >= Pacer.NextStep then
    Exit(1);
  Result := LongWord((Pacer.NextStep - Now + NanosecondsPerMillisecond - 1) div NanosecondsPerMillisecond);
  if Result < 1 then
    Result := 1;
end;

function StepSeconds(const Pacer: TFramePacer): Double;
begin
  Result := Pacer.StepNanoseconds / NanosecondsPerSecond;
end;

end.
