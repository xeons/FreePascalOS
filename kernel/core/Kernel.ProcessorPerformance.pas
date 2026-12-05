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
  Processor performance driven by the scheduler: each processor asks
  its clock control for the level its work needs, as Linux's schedutil
  does.

  The scheduler tells this unit of every switch (NoteSwitchLocked, under
  the processor's scheduling lock) and of clock ticks of a thread that
  runs on: the processor's and the threads' utilisation follow their
  exact run and pause times (Kernel.PerformancePolicy), and the level
  the processor should run at is worked out at once - the whole range
  as an urgent thread (real-time, boosted) starts, 0 as the processor
  goes idle. A level that falls in another step than the one applied
  is applied by the processor itself as the switch finishes
  (ApplyPendingPerformance: no locks), through the driver the power
  layer registered (Power.PerformanceStates: Intel HWP, AMD CPPC, ACPI
  performance states). A thermal limit is a ceiling no request passes;
  the power profile gives the headroom and the energy-performance
  preference.

  Without a driver nothing is applied (QEMU, machines whose clock the
  firmware runs).
}
unit Kernel.ProcessorPerformance;

{$mode objfpc}

interface

uses
  Kernel.Processors,
  Kernel.Threads;

type
  { Applies Level (0 .. PerformanceScale) and an energy preference on
    the calling processor, at DispatchLevel. }
  TApplyPerformance = procedure(Level: LongWord; EnergyPreference: Byte);

{ The power layer's driver; nil for none. Name is for the log. }
procedure RegisterPerformanceDriver(Apply: TApplyPerformance; Name: PChar);
function PerformanceDriverName: PChar;
{ The highest level any processor may be asked for (a thermal limit),
  0 .. PerformanceScale. }
procedure SetPerformanceCeiling(Level: LongWord);
function PerformanceCeiling: LongWord;
{ ProfilePerformance, ProfileBalanced or ProfilePowerSaver; every
  processor applies it at its next switch. }
procedure SetPowerProfile(Profile: LongWord);
function CurrentPowerProfile: LongWord;

{ From the scheduler: the processor switches from Previous to Next at
  Now (its lock held). }
procedure NoteSwitchLocked(Processor: PProcessor; Previous, Next: PThreadControlBlock; Now: QWord);
{ A clock tick finds Running still running (its lock not needed: only
  this processor changes its own state). }
procedure NoteTick(Processor: PProcessor; Running: PThreadControlBlock; Now: QWord);
{ On the processor itself, no lock held, at DispatchLevel: applies a
  level that moved to another step. }
procedure ApplyPendingPerformance(Processor: PProcessor);
{ The level processor Index asks for, and its utilisation. }
function RequestedPerformance(Index: LongWord): LongWord;
function ProcessorUtilisation(Index: LongWord): LongWord;
{ The level last given to the driver for processor Index (the top of
  its step; 0 while it idles or before any). }
function AppliedPerformance(Index: LongWord): LongWord;
{ The range every request is held within, below any ceiling (an
  administrator's limits: CallSetPerformanceLimits); False if Minimum
  is above Maximum. }
function SetPerformanceLimits(Minimum, Maximum: LongWord): Boolean;
procedure GetPerformanceLimits(out Minimum, Maximum: LongWord);

implementation

uses
  Runtime.Atomic,
  Kernel.ThreadQos,
  Kernel.PerformancePolicy;

type
  TProcessorDemand = record
    Utilisation: LongWord;
    { Since when the utilisation counts the current run or pause. }
    Stamp: QWord;
    Desired: LongWord;
    { The step and the preference applied; High(LongWord): none yet. }
    AppliedStep: LongWord;
    AppliedPreference: LongWord;
  end;

var
  Demands: array[0..MaximumProcessors - 1] of TProcessorDemand;
  Driver: TApplyPerformance = nil;
  DriverName: PChar = 'none';
  Ceiling: LongWord = PerformanceScale;
  { An administrator's range (SetPerformanceLimits). }
  LimitMinimum: LongWord = 0;
  LimitMaximum: LongWord = PerformanceScale;
  Profile: LongWord = ProfileBalanced;
  { Raised on every profile or ceiling change: a processor that applied
    an older one applies again. }
  Generation: PtrUInt = 1;
  AppliedGenerations: array[0..MaximumProcessors - 1] of PtrUInt;

procedure RegisterPerformanceDriver(Apply: TApplyPerformance; Name: PChar);
begin
  DriverName := Name;
  Driver := Apply;
  AtomicIncrement(Int64(Generation));
end;

function PerformanceDriverName: PChar;
begin
  Result := DriverName;
end;

procedure SetPerformanceCeiling(Level: LongWord);
begin
  if Level > PerformanceScale then
    Level := PerformanceScale;
  Ceiling := Level;
  AtomicIncrement(Int64(Generation));
end;

function PerformanceCeiling: LongWord;
begin
  Result := Ceiling;
end;

function SetPerformanceLimits(Minimum, Maximum: LongWord): Boolean;
begin
  if Maximum > PerformanceScale then
    Maximum := PerformanceScale;
  if Minimum > Maximum then
    Exit(False);
  LimitMinimum := Minimum;
  LimitMaximum := Maximum;
  AtomicIncrement(Int64(Generation));
  Result := True;
end;

procedure GetPerformanceLimits(out Minimum, Maximum: LongWord);
begin
  Minimum := LimitMinimum;
  Maximum := LimitMaximum;
end;

{ Desired held within the administrator's range, the ceiling over all;
  an idle processor (0) asks for the range's floor only. }
function WithinLimits(Desired: LongWord): LongWord;
begin
  Result := Desired;
  if Result < LimitMinimum then
    Result := LimitMinimum;
  if Result > LimitMaximum then
    Result := LimitMaximum;
  if Result > Ceiling then
    Result := Ceiling;
end;

procedure SetPowerProfile(Profile: LongWord);
begin
  if Profile > ProfilePowerSaver then
    Profile := ProfileBalanced;
  Kernel.ProcessorPerformance.Profile := Profile;
  AtomicIncrement(Int64(Generation));
end;

function CurrentPowerProfile: LongWord;
begin
  Result := Profile;
end;

procedure UpdateThreadOnSwitchIn(Thread: PThreadControlBlock; Now: QWord);
begin
  if Now > Thread^.UtilisationStamp then
    Thread^.Utilisation := UtilisationAfterPause(Thread^.Utilisation, Now - Thread^.UtilisationStamp);
  Thread^.UtilisationStamp := Now;
end;

procedure UpdateThreadOnSwitchOut(Thread: PThreadControlBlock; Now: QWord);
begin
  if Now > Thread^.UtilisationStamp then
    Thread^.Utilisation := UtilisationAfterRun(Thread^.Utilisation, Now - Thread^.UtilisationStamp);
  Thread^.UtilisationStamp := Now;
end;

procedure WorkOutDesired(Processor: PProcessor; Running: PThreadControlBlock);
var
  Demand: ^TProcessorDemand;
begin
  Demand := @Demands[Processor^.Index];
  if Running = Processor^.IdleThread then
    Demand^.Desired := WithinLimits(0)
  else
    Demand^.Desired := WithinLimits(DesiredPerformance(Demand^.Utilisation, Running^.Utilisation,
      ThreadIsUrgent(Running^.BasePriority, Running^.Priority) or QosIsUrgent(Running^.Qos), Profile, Ceiling));
end;

procedure NoteSwitchLocked(Processor: PProcessor; Previous, Next: PThreadControlBlock; Now: QWord);
var
  Demand: ^TProcessorDemand;
begin
  if Processor^.Index >= MaximumProcessors then
    Exit;
  Demand := @Demands[Processor^.Index];
  { The processor ran (a thread) or paused (its idle thread) since the
    stamp. }
  if Now > Demand^.Stamp then
  begin
    if Previous = Processor^.IdleThread then
      Demand^.Utilisation := UtilisationAfterPause(Demand^.Utilisation, Now - Demand^.Stamp)
    else
      Demand^.Utilisation := UtilisationAfterRun(Demand^.Utilisation, Now - Demand^.Stamp);
  end;
  Demand^.Stamp := Now;
  if Previous <> Processor^.IdleThread then
    UpdateThreadOnSwitchOut(Previous, Now);
  if Next <> Processor^.IdleThread then
    UpdateThreadOnSwitchIn(Next, Now);
  WorkOutDesired(Processor, Next);
end;

procedure NoteTick(Processor: PProcessor; Running: PThreadControlBlock; Now: QWord);
var
  Demand: ^TProcessorDemand;
begin
  if (Processor^.Index >= MaximumProcessors) or (Running = Processor^.IdleThread) then
    Exit;
  Demand := @Demands[Processor^.Index];
  if Now > Demand^.Stamp then
    Demand^.Utilisation := UtilisationAfterRun(Demand^.Utilisation, Now - Demand^.Stamp);
  Demand^.Stamp := Now;
  UpdateThreadOnSwitchOut(Running, Now);
  WorkOutDesired(Processor, Running);
end;

procedure ApplyPendingPerformance(Processor: PProcessor);
var
  Demand: ^TProcessorDemand;
  Step: LongWord;
  Preference: Byte;
  Current: PtrUInt;
  Index: LongWord;
begin
  Index := Processor^.Index;
  if (Driver = nil) or (Index >= MaximumProcessors) then
    Exit;
  Demand := @Demands[Index];
  Step := PerformanceStep(Demand^.Desired);
  Preference := EnergyPreferenceFor(Profile);
  Current := AtomicLoad(Generation);
  if (Step = Demand^.AppliedStep) and (Preference = Demand^.AppliedPreference) and
     (AppliedGenerations[Index] = Current) then
    Exit;
  Demand^.AppliedStep := Step;
  Demand^.AppliedPreference := Preference;
  AppliedGenerations[Index] := Current;
  { The step's top, so a request in a step is never below what asked. }
  if Demand^.Desired = 0 then
    Driver(0, Preference)
  else
    Driver((Step + 1) * PerformanceScale div PerformanceSteps, Preference);
end;

function RequestedPerformance(Index: LongWord): LongWord;
begin
  if Index >= MaximumProcessors then
    Exit(0);
  Result := Demands[Index].Desired;
end;

function ProcessorUtilisation(Index: LongWord): LongWord;
begin
  if Index >= MaximumProcessors then
    Exit(0);
  Result := Demands[Index].Utilisation;
end;

function AppliedPerformance(Index: LongWord): LongWord;
var
  Step: LongWord;
begin
  if (Index >= MaximumProcessors) or (Driver = nil) then
    Exit(0);
  Step := Demands[Index].AppliedStep;
  if (Step = High(LongWord)) or (Demands[Index].Desired = 0) then
    Exit(0);
  Result := (Step + 1) * PerformanceScale div PerformanceSteps;
  if Result > PerformanceScale then
    Result := PerformanceScale;
end;

end.
