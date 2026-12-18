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
  Self test of held interrupts (Kernel.Interrupts): with the masking
  register made to say less than the level, as a hypervisor that brings
  back an old CR8 does, an interrupt between the two is held rather than
  run, and runs once the level drops below it.
}
unit Kernel.HeldInterruptSelfTest;

{$mode objfpc}

interface

procedure RunHeldInterruptSelfTest;

implementation

uses
  Runtime.Atomic,
  Hal.InterruptVectors,
  Hal.Platform,
  Kernel.Arch.Cpu,
  Kernel.Arch.TrapFrame,
  Kernel.Arch.PriorityLevel,
  Kernel.PriorityLevel,
  Kernel.Interrupts,
  Kernel.SelfTest;

const
  { The level the test's interrupt (a free device vector, level 3) is held
    at. }
  RaisedLevel = 4;

var
  HandlerRuns: Int64;

procedure CountRun(Frame: PTrapFrame; Context: Pointer);
begin
  AtomicIncrement(HandlerRuns);
end;

{ A free device vector (one with a gate), with the handler installed; 0
  if none. }
function ClaimTestVector: Byte;
var
  Candidate: Integer;
begin
  for Candidate := DeviceInterruptVectorFirst to DeviceInterruptVectorFirst + DeviceInterruptVectorCount - 1 do
    if RegisterInterruptHandler(Byte(Candidate), @CountRun, nil) then
      Exit(Byte(Candidate));
  Result := 0;
end;

procedure RunHeldInterruptSelfTest;
var
  Vector: Byte;
  Previous: TPriorityLevel;
  WereEnabled: Boolean;
begin
  if not ArchPriorityRegisterMayBeStale then
    Exit;
  Vector := ClaimTestVector;
  Check(Vector <> 0, 'no free vector for the held interrupt test');
  Check(ArchPriorityLevelOfVector(Vector) < RaisedLevel, 'the held interrupt test''s vector is not below its level');
  HandlerRuns := 0;

  Previous := RaisePriorityLevel(RaisedLevel);
  WereEnabled := SaveAndDisableInterrupts;
  ArchMakePriorityRegisterStale(PassiveLevel);
  HalRaiseInterruptAgain(Vector);
  { The register lets it in here, below the level: it must be held. }
  RestoreInterrupts(WereEnabled);
  Check(HandlerRuns = 0, 'an interrupt below the priority level ran');
  DiscountHeldInterrupts(1);
  LowerPriorityLevel(Previous);
  Check(HandlerRuns = 1, 'a held interrupt did not run once the level dropped');

  UnregisterInterruptHandler(Vector);
  ReportPassed('held interrupts (an interrupt the masking register let in below the level runs once the level drops)');
end;

end.
