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
  How fast a processor should run, from what the scheduler sees: the
  rules, pure, so the host checks them (tools/SchedulerPolicyTest).

  * Utilisation: how busy a processor - or a thread - has been lately,
    0 to PerformanceScale, from the exact times of its runs and pauses,
    decayed by half every UtilisationHalfLifeNanoseconds (32 ms): a run
    pulls it toward the top, a pause toward 0. A thread carries its own,
    so a busy thread arriving on a processor that idled lifts it at once
    rather than over the next tens of milliseconds.
  * The level asked for (DesiredPerformance): the higher of the
    processor's and the running thread's utilisation, with headroom by
    the power profile (Performance: half again, never under half the
    range; Balanced: a quarter again; Power saver: none, and at most
    three quarters of the range); the whole range for an urgent thread
    (real-time, or boosted by input or sound); 0 while the processor
    idles. Never above the ceiling (a thermal limit).
  * The energy-performance preference the profile gives processors
    that choose their own clock within the range (HWP, AMD CPPC).
}
unit Kernel.PerformancePolicy;

{$mode objfpc}

interface

const
  PerformanceScale = 1024;
  UtilisationHalfLifeNanoseconds = QWord(32) * 1000 * 1000;

  { Power profiles (as the ABI's PowerProfile*). }
  ProfilePerformance = 0;
  ProfileBalanced = 1;
  ProfilePowerSaver = 2;

  { Requests are applied only when they move into another of this many
    steps, so a processor's clock control is written rarely. }
  PerformanceSteps = 16;

{ Utilisation after running for Nanoseconds, or after pausing. }
function UtilisationAfterRun(Utilisation: LongWord; Nanoseconds: QWord): LongWord;
function UtilisationAfterPause(Utilisation: LongWord; Nanoseconds: QWord): LongWord;

{ The level (0 .. PerformanceScale) a processor whose utilisation is
  ProcessorUtilisation, running a thread of utilisation
  ThreadUtilisation (Urgent: real-time or boosted), should be asked to
  run at under Profile, at most Ceiling. }
function DesiredPerformance(ProcessorUtilisation, ThreadUtilisation: LongWord; Urgent: Boolean;
  Profile, Ceiling: LongWord): LongWord;

{ The energy-performance preference (0: all performance, 255: all
  energy saving) of Profile. }
function EnergyPreferenceFor(Profile: LongWord): Byte;

{ Which of PerformanceSteps steps Level falls in. }
function PerformanceStep(Level: LongWord): LongWord;

{ Whether a thread of base priority Base running at Current is urgent:
  real-time, or boosted two levels or more (input, sound). }
function ThreadIsUrgent(Base, Current: LongWord): Boolean;

implementation

const
  { 2^(-i/16), i = 0..15, in 16.16 fixed point. }
  FractionalHalving: array[0..15] of QWord = (
    65536, 62757, 60097, 57548, 55109, 52773, 50535, 48393,
    46341, 44376, 42495, 40693, 38968, 37316, 35734, 34219);

{ Value x 2^(-Nanoseconds / half-life). }
function Decayed(Value: QWord; Nanoseconds: QWord): QWord;
var
  Steps: QWord;
begin
  Steps := Nanoseconds * 16 div UtilisationHalfLifeNanoseconds;
  if Steps >= 64 * 16 then
    Exit(0);
  Result := Value shr (Steps div 16);
  Result := (Result * FractionalHalving[Steps mod 16]) shr 16;
end;

function UtilisationAfterRun(Utilisation: LongWord; Nanoseconds: QWord): LongWord;
begin
  if Utilisation > PerformanceScale then
    Utilisation := PerformanceScale;
  { The distance to the top shrinks as a pause's would to 0. }
  Result := PerformanceScale - LongWord(Decayed(PerformanceScale - Utilisation, Nanoseconds));
end;

function UtilisationAfterPause(Utilisation: LongWord; Nanoseconds: QWord): LongWord;
begin
  if Utilisation > PerformanceScale then
    Utilisation := PerformanceScale;
  Result := LongWord(Decayed(Utilisation, Nanoseconds));
end;

function DesiredPerformance(ProcessorUtilisation, ThreadUtilisation: LongWord; Urgent: Boolean;
  Profile, Ceiling: LongWord): LongWord;
var
  Utilisation: QWord;
begin
  if Ceiling > PerformanceScale then
    Ceiling := PerformanceScale;
  if Urgent then
    Exit(Ceiling);
  Utilisation := ProcessorUtilisation;
  if ThreadUtilisation > Utilisation then
    Utilisation := ThreadUtilisation;
  case Profile of
    ProfilePerformance:
      begin
        Utilisation := Utilisation * 3 div 2;
        if Utilisation < PerformanceScale div 2 then
          Utilisation := PerformanceScale div 2;
      end;
    ProfilePowerSaver:
      if Utilisation > PerformanceScale * 3 div 4 then
        Utilisation := PerformanceScale * 3 div 4;
  else
    Utilisation := Utilisation * 5 div 4;
  end;
  if Utilisation > Ceiling then
    Utilisation := Ceiling;
  Result := LongWord(Utilisation);
end;

function EnergyPreferenceFor(Profile: LongWord): Byte;
begin
  case Profile of
    ProfilePerformance: Result := 0;
    ProfilePowerSaver: Result := 192;
  else
    Result := 128;
  end;
end;

function PerformanceStep(Level: LongWord): LongWord;
begin
  if Level >= PerformanceScale then
    Exit(PerformanceSteps - 1);
  Result := Level * PerformanceSteps div PerformanceScale;
end;

function ThreadIsUrgent(Base, Current: LongWord): Boolean;
const
  LowestRealTime = 16;
  UrgentBoost = 2;
begin
  Result := (Current >= LowestRealTime) or (Current >= Base + UrgentBoost);
end;

end.
