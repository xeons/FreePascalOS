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

  On a real interrupt controller the test's own interrupt (sent to this
  processor) may come a moment after interrupts are enabled, so the test
  waits for it to be held (a bounded spin), and leaves out of the log's
  report only what it held itself.

  The path it tests is a hypervisor's (a stale CR8 cannot happen on a
  real machine), and real controllers still deliver the forged case in
  ways QEMU does not, so its checks are CheckStrictOnly: failures stop
  the automated runs (test-exit, selftest.strict) and are warnings on a
  real machine, which the test then leaves as it found it.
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
  { How long to spin for the interrupt to come in (far more than any
    controller takes to send one to its own processor). }
  ArrivalSpins = 10000000;
  { Tries before an interrupt that came first every time fails the test. }
  HeldAttempts = 5;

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

{ One try: True if the interrupt was held (the path under test). If
  another interrupt came first, its exit put the real level back in the
  register, and the test's interrupt waited in the controller instead:
  correct too, so long as it runs once the level drops; False then, to
  try again. }
function TryHeldInterrupt(Vector: Byte): Boolean;
var
  Previous: TPriorityLevel;
  WereEnabled: Boolean;
  HeldBefore: Int64;
  Spins: LongWord;
begin
  HandlerRuns := 0;
  HeldBefore := HeldInterruptCount;
  Previous := RaisePriorityLevel(RaisedLevel);
  WereEnabled := SaveAndDisableInterrupts;
  ArchMakePriorityRegisterStale(PassiveLevel);
  HalRaiseInterruptAgain(Vector);
  { The register lets it in here, below the level: it must be held. }
  RestoreInterrupts(WereEnabled);
  Spins := 0;
  while (HeldInterruptCount = HeldBefore) and (Spins < ArrivalSpins) do
  begin
    CpuRelax;
    Inc(Spins);
  end;
  CheckStrictOnly(HandlerRuns = 0, 'an interrupt below the priority level ran');
  Result := HeldInterruptCount > HeldBefore;
  DiscountHeldInterrupts(HeldInterruptCount - HeldBefore);
  LowerPriorityLevel(Previous);
  if Result then
    CheckStrictOnly(HandlerRuns = 1, 'a held interrupt did not run once the level dropped')
  else
    CheckStrictOnly(HandlerRuns = 1, 'the held interrupt test''s interrupt never came in (neither held nor run after)');
end;

procedure RunHeldInterruptSelfTest;
var
  Vector: Byte;
  Attempt: Integer;
  Held: Boolean;
begin
  { A per-architecture constant: the test is compiled in or out. }
  {$if ArchPriorityRegisterMayBeStale}
  Vector := ClaimTestVector;
  CheckStrictOnly(Vector <> 0, 'no free vector for the held interrupt test');
  if Vector = 0 then
    Exit;
  CheckStrictOnly(ArchPriorityLevelOfVector(Vector) < RaisedLevel, 'the held interrupt test''s vector is not below its level');
  Held := False;
  Attempt := 0;
  while not Held and (Attempt < HeldAttempts) do
  begin
    Held := TryHeldInterrupt(Vector);
    Inc(Attempt);
  end;
  CheckStrictOnly(Held, 'the held interrupt test''s interrupt was never held (another interrupt came first every time)');
  { Its handler stays when the interrupt may still be on its way (only
    counting, harmless); otherwise the vector is given back. }
  if HandlerRuns <> 1 then
    Exit;
  UnregisterInterruptHandler(Vector);
  if Held then
    ReportPassed('held interrupts (an interrupt the masking register let in below the level runs once the level drops)');
  {$endif}
end;

end.
