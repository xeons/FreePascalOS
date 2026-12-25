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
  failed", and the device goes to the recovery ladder.

  A fault is survived (the exception handler asks RecoverFaultAtPoint,
  which takes no lock) when:
  - the thread runs under a point and the fault came at passive level,
    interrupts enabled (no spin lock held, not an interrupt handler);
  - the thread holds no more kernel mutexes than when it entered the
    point (a mutex the driver took would stay held: Linux's oops leaves
    it so too, and the next taker hangs; here the fault is not survived);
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
    LedgerOwner: LongWord;
    Faulted: Boolean;
    { What the fault was. }
    Description: PChar;
    FaultAddress: QWord;
    InstructionAddress: QWord;
  end;

{ Runs Routine(Argument) under Point: True if it returned, False if it
  faulted and was unwound here (Point says how). Passive level. }
function CallWithRecoveryPoint(Routine: TRecoverableRoutine; Argument: Pointer; var Point: TRecoveryPoint): Boolean;
{ At start: installs the exception handler's hook. }
procedure InitializeRecoveryPoints;
procedure SetRecoverableCodeQuery(Query: TRecoverableCodeQuery);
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
  Kernel.Arch.Exceptions,
  Debug.Output;

const
  { Frames looked at between the fault and the point. }
  MaximumFrameWalk = 64;

var
  CodeQuery: TRecoverableCodeQuery = nil;
  Recovered: LongWord;

function ArchCallWithRecoveryPoint(Routine: TRecoverableRoutine; Argument: Pointer; Point: PRecoveryPoint): QWord;
  external name 'ArchCallWithRecoveryPoint';
procedure ArchResumeAtRecoveryPoint; external name 'ArchResumeAtRecoveryPoint';

function CallWithRecoveryPoint(Routine: TRecoverableRoutine; Argument: Pointer; var Point: TRecoveryPoint): Boolean;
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
  Point.LedgerOwner := Thread^.LedgerOwner;
  Point.Faulted := False;
  Point.Description := nil;
  Point.FaultAddress := 0;
  Point.InstructionAddress := 0;
  Thread^.RecoveryPoint := @Point;
  Result := ArchCallWithRecoveryPoint(Routine, Argument, @Point) <> 0;
  Thread^.RecoveryPoint := Point.Previous;
  if not Result then
  begin
    { As the routine left it: the owner the caller had. }
    Thread^.LedgerOwner := Point.LedgerOwner;
    Inc(Recovered);
  end;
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
    if CodeQuery(ReturnAddress) then
      Exit(True);
    if PQWord(FramePointer)^ <= FramePointer then
      Break;
    FramePointer := PQWord(FramePointer)^;
    Inc(Walked);
  end;
end;

{ The exception handler's hook: interrupts disabled, no lock. }
function RecoverFaultAtPoint(Frame: PTrapFrame; Description: PChar; FaultAddress: QWord): Boolean;
var
  Thread: PThreadControlBlock;
  Point: PRecoveryPoint;
begin
  Result := False;
  Thread := CurrentThread;
  if (Thread = nil) or (Thread^.RecoveryPoint = nil) then
    Exit;
  Point := PRecoveryPoint(Thread^.RecoveryPoint);
  if (CurrentPriorityLevel <> PassiveLevel) or not ArchFrameInterruptsEnabled(Frame) then
    Exit;
  if Thread^.HeldKernelMutexes > Point^.MutexDepth then
    Exit;
  { The point's stack is the thread's, above the fault's. }
  if (PointStackPointer(Point) < TrapFrameStackPointer(Frame)) or
     (PointStackPointer(Point) > Thread^.StackTop) then
    Exit;
  if not FaultIsTheDrivers(Frame, Point) then
    Exit;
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
  Result := Recovered;
end;

procedure SetRecoverableCodeQuery(Query: TRecoverableCodeQuery);
begin
  CodeQuery := Query;
end;

procedure InitializeRecoveryPoints;
begin
  SetKernelFaultHandler(@RecoverFaultAtPoint);
end;

end.
