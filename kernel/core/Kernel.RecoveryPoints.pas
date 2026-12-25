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
  Recovery points (migration phase 9; docs/architecture/driver-
  framework-recovery.md, "Faults in kernel-mode code: when they can be
  survived"): every entry into a driver from the device manager or a
  framework records one, like a setjmp (CallWithRecoveryPoint, in
  assembly per architecture: RecoveryPoints.s), and a fault in the
  driver unwinds the thread to it: the call returns False, "device
  failed", and the device goes to the recovery ladder. Entries: the
  device manager's start, stop and remove, device queues' starts, class
  devices' describe and store, health reporters' routines, deferred
  calls a driver queued, and the routines of threads drivers made.

  A fault is survived (the exception handler asks RecoverFaultAtPoint,
  which takes no lock) when:
  - the thread runs under a point and the fault came at the priority
    level the point was entered at, interrupts as they were then (a
    passive-level point: a driver's call; dispatch level: its deferred
    call), not in an interrupt handler that came in meanwhile;
  - the thread holds no more kernel mutexes and shared locks (counted
    per thread by Kernel.Mutex and Kernel.SharedLocks) and no more spin
    locks (the raising forms, counted per thread by Kernel.SpinLock) than at
    the point: a lock the driver took would stay held (Linux's oops
    leaves it so too, and the next taker hangs); then the fault is not
    survived;
  - the faulting instruction is in a module's code, or the frame
    pointer chain from it reaches a module's code before the point (a
    KPI routine the module called: a fault in kernel code called from
    the kernel's own is not the driver's).
  Otherwise it is the panic it always was. Linux's exception fixup
  tables (arch/x86/mm/extable.c) do the same for single instructions;
  its oops ends the thread instead and goes on tainted.

  What the driver took before the fault is its node's in the resource
  ledger and reclaimed when the ladder removes the driver.
}
unit Kernel.RecoveryPoints;

{$mode objfpc}

interface

uses
  Kernel.Arch.TrapFrame;

type
  TRecoverableRoutine = procedure(Argument: Pointer);
  { True if Address is code a fault in is survivable (a module's). No
    lock: called from the exception handler. }
  TRecoverableCodeQuery = function(Address: QWord): Boolean;

  PRecoveryPoint = ^TRecoveryPoint;
  TRecoveryPoint = record
    { The architecture's saved registers (RecoveryPoints.s). }
    Registers: array[0..23] of QWord;
    Previous: PRecoveryPoint;
    MutexDepth: LongInt;
    SpinLockDepth: LongInt;
    LedgerOwner: LongWord;
    Level: Byte;
    InterruptsEnabled: Boolean;
    Faulted: Boolean;
    { What the fault was. }
    Description: PChar;
    FaultAddress: QWord;
    InstructionAddress: QWord;
    { Supervisor protection keys (Kernel.Arch.ProtectionKeys): the
      rights at the point, given back however the call ends, and the
      thread's thunked kernel calls then (an unwound call leaves its
      own behind). }
    Rights: QWord;
    KernelCallDepth: QWord;
  end;

  { A fault survived at Point in a call for Owner (a ledger owner: the
    device node's id) told to the recovery ladder: at passive level it
    logs it; at dispatch level it only queues the report. What: the
    call ("start", "deferred call"). }
  TRecoveredFaultReport = procedure(Owner: LongWord; What: PChar; constref Point: TRecoveryPoint);
  { Fault injection's question (driver.inject=...:fault-in=): True if the
    call What for Owner should fault on purpose this time. Lock free;
    passive or dispatch level. }
  TInjectedFaultQuery = function(Owner: LongWord; What: PChar): Boolean;

{ Runs Routine(Argument) under Point: True if it returned, False if it
  faulted and was unwound here (Point says how). Passive or dispatch
  level. }
function CallWithRecoveryPoint(Routine: TRecoverableRoutine; Argument: Pointer; var Point: TRecoveryPoint): Boolean;
{ CallWithRecoveryPoint for a driver's routine run for Owner (0: the
  thread's ledger owner when it is called): a fault is reported (the
  ladder's report routine) and the call answers False. }
function CallRecoverable(Routine: TRecoverableRoutine; Argument: Pointer; Owner: LongWord; What: PChar): Boolean;
{ Fault injection's deliberate fault, under a point (fault-after=): the
  call faults instead of running Routine; always False. }
function CallFaultingOnPurpose(Owner: LongWord; What: PChar): Boolean;
procedure SetInjectedFaultQuery(Query: TInjectedFaultQuery);
{ At start: installs the exception handler's hook. }
procedure InitializeRecoveryPoints;
procedure SetRecoverableCodeQuery(Query: TRecoverableCodeQuery);
procedure SetRecoveredFaultReport(Report: TRecoveredFaultReport);
{ Owner (a ledger owner: a device node's id) is driven by a module's
  driver: with protection keys on, its recoverable calls run with the
  module's rights. Set when its driver starts (Io.DeviceManager). }
procedure SetOwnerRunsModuleCode(Owner: LongWord; Runs: Boolean);
{ The log line of a fault survived at Point (passive level, after the
  call returned False). What: the call ("start"). }
procedure SayRecoveredFault(constref Point: TRecoveryPoint; Location: PChar; What: PChar);
{ Faults survived this boot. }
function RecoveredFaultCount: LongWord;

implementation

uses
  Kernel.Threads,
  Kernel.Scheduler,
  Kernel.PriorityLevel,
  Kernel.Arch.Cpu,
  Kernel.Arch.Exceptions,
  Kernel.Arch.ProtectionKeys,
  Kernel.LedgerOwners,
  Runtime.Atomic,
  Debug.Output;

const
  { Frames looked at between the fault and the point. }
  MaximumFrameWalk = 64;
  { The point's stack pointer is at most this far above the fault's
    (a kernel stack, or the interrupt stack deferred calls run on). }
  MaximumUnwindBytes = 1024 * 1024;
  { Owners (node ids) below this can run with a module's rights. }
  ModuleOwnerLimit = 4096;

var
  CodeQuery: TRecoverableCodeQuery = nil;
  FaultReport: TRecoveredFaultReport = nil;
  Recovered: Int64;
  ModuleOwners: array[0..ModuleOwnerLimit div 64 - 1] of QWord;

function ArchCallWithRecoveryPoint(Routine: TRecoverableRoutine; Argument: Pointer; Point: PRecoveryPoint): QWord;
  external name 'ArchCallWithRecoveryPoint';
procedure ArchResumeAtRecoveryPoint; external name 'ArchResumeAtRecoveryPoint';
procedure ArchFaultOnPurpose(Argument: Pointer); external name 'ArchFaultOnPurpose';
procedure ArchFaultOnPurposeEnd; external name 'ArchFaultOnPurposeEnd';

var
  InjectionQuery: TInjectedFaultQuery = nil;

procedure SetInjectedFaultQuery(Query: TInjectedFaultQuery);
begin
  InjectionQuery := Query;
end;

{ The deliberate fault's instructions count as a driver's. }
function IsFaultOnPurpose(Address: QWord): Boolean;
begin
  Result := (Address >= QWord(@ArchFaultOnPurpose)) and (Address < QWord(@ArchFaultOnPurposeEnd));
end;

procedure SetOwnerRunsModuleCode(Owner: LongWord; Runs: Boolean);
var
  Bit: QWord;
begin
  if Owner >= ModuleOwnerLimit then
    Exit;
  Bit := QWord(1) shl (Owner mod 64);
  if Runs then
    ModuleOwners[Owner div 64] := ModuleOwners[Owner div 64] or Bit
  else
    ModuleOwners[Owner div 64] := ModuleOwners[Owner div 64] and not Bit;
end;

function OwnerRunsModuleCode(Owner: LongWord): Boolean;
begin
  Result := (Owner < ModuleOwnerLimit) and ((ModuleOwners[Owner div 64] and (QWord(1) shl (Owner mod 64))) <> 0);
end;

{ CallWithRecoveryPoint; ModuleRights: Routine runs with a module's
  protection key rights (when they are on). }
function CallAtPoint(Routine: TRecoverableRoutine; Argument: Pointer; var Point: TRecoveryPoint;
  ModuleRights: Boolean): Boolean;
var
  Thread: PThreadControlBlock;
begin
  Thread := CurrentThread;
  if Thread = nil then
  begin
    Routine(Argument);
    Exit(True);
  end;
  Point.Previous := PRecoveryPoint(Thread^.RecoveryPoint);
  Point.MutexDepth := Thread^.HeldKernelMutexes;
  Point.SpinLockDepth := Thread^.HeldSpinLocks;
  Point.LedgerOwner := Thread^.LedgerOwner;
  Point.Level := CurrentPriorityLevel;
  Point.InterruptsEnabled := InterruptsAreEnabled;
  Point.Faulted := False;
  Point.Description := nil;
  Point.FaultAddress := 0;
  Point.InstructionAddress := 0;
  Point.Rights := CurrentProtectionKeyRights;
  Point.KernelCallDepth := Thread^.KernelCalls.Depth;
  Thread^.RecoveryPoint := @Point;
  if ModuleRights and ProtectionKeysAreOn then
    SetProtectionKeyRights(ModuleProtectionKeyRights);
  Result := ArchCallWithRecoveryPoint(Routine, Argument, @Point) <> 0;
  if ProtectionKeysAreOn then
  begin
    if CurrentProtectionKeyRights <> Point.Rights then
      SetProtectionKeyRights(Point.Rights);
    Thread^.KernelCalls.Depth := Point.KernelCallDepth;
  end;
  Thread^.RecoveryPoint := Point.Previous;
  if not Result then
  begin
    { As the routine left it: the owner the caller had. }
    Thread^.LedgerOwner := Point.LedgerOwner;
    AtomicIncrement(Recovered);
  end;
end;

function CallWithRecoveryPoint(Routine: TRecoverableRoutine; Argument: Pointer; var Point: TRecoveryPoint): Boolean;
begin
  Result := CallAtPoint(Routine, Argument, Point, False);
end;

function CallRecoverable(Routine: TRecoverableRoutine; Argument: Pointer; Owner: LongWord; What: PChar): Boolean;
var
  Point: TRecoveryPoint;
  Thread: PThreadControlBlock;
begin
  if Owner = 0 then
  begin
    Thread := CurrentThread;
    if Thread <> nil then
      Owner := Thread^.LedgerOwner;
  end;
  if Assigned(InjectionQuery) and InjectionQuery(Owner, What) then
    Routine := @ArchFaultOnPurpose;
  Result := CallAtPoint(Routine, Argument, Point, OwnerRunsModuleCode(Owner));
  if Result then
    Exit;
  if Assigned(FaultReport) then
    FaultReport(Owner, What, Point);
end;

function CallFaultingOnPurpose(Owner: LongWord; What: PChar): Boolean;
var
  Point: TRecoveryPoint;
begin
  Result := CallWithRecoveryPoint(@ArchFaultOnPurpose, nil, Point);
  if not Result and Assigned(FaultReport) then
    FaultReport(Owner, What, Point);
end;

{ The stack pointer the point returns with (the architecture's slot). }
function PointStackPointer(Point: PRecoveryPoint): QWord;
begin
{$ifdef CPUX86_64}
  Result := Point^.Registers[6];
{$else}
  Result := Point^.Registers[12];
{$endif}
end;

{ The fault's instruction in survivable code, or a return address of
  the frames between it and the point. }
function FaultIsTheDrivers(Frame: PTrapFrame; Point: PRecoveryPoint): Boolean;
var
  FramePointer: QWord;
  Limit: QWord;
  Walked: LongInt;
  ReturnAddress: QWord;
begin
  if IsFaultOnPurpose(TrapFrameInstructionPointer(Frame)) then
    Exit(True);
  Result := False;
  if not Assigned(CodeQuery) then
    Exit;
  if CodeQuery(TrapFrameInstructionPointer(Frame)) then
    Exit(True);
  FramePointer := TrapFrameFramePointer(Frame);
  Limit := PointStackPointer(Point);
  Walked := 0;
  { Each frame: the caller's frame pointer, then the return address. }
  while (FramePointer <> 0) and ((FramePointer and 7) = 0) and (FramePointer >= TrapFrameStackPointer(Frame)) and
        (FramePointer + 16 <= Limit) and (Walked < MaximumFrameWalk) do
  begin
    ReturnAddress := PQWord(FramePointer + 8)^;
    { A kernel routine a module called through its protection key
      thunk returns to the thunks' code, not the module. }
    if CodeQuery(ReturnAddress) or AddressIsKernelCallReturn(ReturnAddress) then
      Exit(True);
    if PQWord(FramePointer)^ <= FramePointer then
      Break;
    FramePointer := PQWord(FramePointer)^;
    Inc(Walked);
  end;
end;

{ The exception handler's hook: interrupts disabled, no lock. }
function RecoverFaultAtPoint(Frame: PTrapFrame; Description: PChar; FaultAddress: QWord;
  out Refusal: PChar): Boolean;
var
  Thread: PThreadControlBlock;
  Point: PRecoveryPoint;
  PointStack: QWord;
begin
  Result := False;
  Refusal := nil;
  Thread := CurrentThread;
  if (Thread = nil) or (Thread^.RecoveryPoint = nil) then
    Exit;
  Point := PRecoveryPoint(Thread^.RecoveryPoint);
  { Points are entered at passive level (drivers' calls) or dispatch
    level (their deferred calls), never in an interrupt handler. }
  if (CurrentPriorityLevel <> Point^.Level) or (Point^.Level > DispatchLevel) then
  begin
    Refusal := 'another priority level than its point''s';
    Exit;
  end;
  if ArchFrameInterruptsEnabled(Frame) <> Point^.InterruptsEnabled then
  begin
    Refusal := 'interrupts not as at its point';
    Exit;
  end;
  if Thread^.HeldKernelMutexes > Point^.MutexDepth then
  begin
    Refusal := 'a kernel mutex or shared lock taken since its point is held';
    Exit;
  end;
  { At passive level no raising spin lock is held (the level says so);
    above it (a deferred call's point) the thread's count does: nothing
    blocks there, so it changes only by the call's own locks. }
  if (Point^.Level > PassiveLevel) and (Thread^.HeldSpinLocks <> Point^.SpinLockDepth) then
  begin
    Refusal := 'a spin lock taken since its point is held';
    Exit;
  end;
  { The point's stack is the fault's, above it. }
  PointStack := PointStackPointer(Point);
  if (PointStack < TrapFrameStackPointer(Frame)) or
     (PointStack - TrapFrameStackPointer(Frame) > MaximumUnwindBytes) then
  begin
    Refusal := 'its point is not on the faulting stack';
    Exit;
  end;
  if not FaultIsTheDrivers(Frame, Point) then
  begin
    Refusal := 'the fault is not in a module''s code or a routine a module called';
    Exit;
  end;
  Point^.Faulted := True;
  Point^.Description := Description;
  Point^.FaultAddress := FaultAddress;
  Point^.InstructionAddress := TrapFrameInstructionPointer(Frame);
  ArchRedirectFrame(Frame, @ArchResumeAtRecoveryPoint, Point);
  Result := True;
end;

procedure SayRecoveredFault(constref Point: TRecoveryPoint; Location: PChar; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('recovery');
  DebugWrite(Location);
  DebugWrite(': recovered from a fault in its driver''s ');
  DebugWrite(What);
  DebugWrite(': ');
  if Point.Description <> nil then
    DebugWrite(Point.Description);
  DebugWrite(' at ');
  DebugWriteAddress(Point.InstructionAddress);
  DebugWrite(', address 0x');
  DebugWriteHex(Point.FaultAddress, 1);
  DebugWriteLine('');
  DebugEndMessage;
end;

function RecoveredFaultCount: LongWord;
begin
  Result := LongWord(Recovered);
end;

procedure SetRecoverableCodeQuery(Query: TRecoverableCodeQuery);
begin
  CodeQuery := Query;
end;

procedure SetRecoveredFaultReport(Report: TRecoveredFaultReport);
begin
  FaultReport := Report;
end;

procedure InitializeRecoveryPoints;
begin
  SetKernelFaultHandler(@RecoverFaultAtPoint);
end;

end.
