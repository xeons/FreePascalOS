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
  A thread's registers as a debugger sees them, on AArch64
  (Processes.DebugEvents, Processes.DebugCalls): X0-X30, SP, PC and
  PSTATE of its user frame, TPIDR_EL0 and its V registers with FPSR and
  FPCR.

  A BRK traps with the PC at the instruction, which a debugger steps
  past or replaces. Single stepping (MDSCR_EL1.SS with SPSR.SS) and the
  hardware breakpoint and watchpoint registers are not given to
  debuggers yet: no trap is a single step, and a context's debug
  registers must be zero.
}
unit Processes.Arch.DebugContext;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Kernel.Threads,
  Kernel.Arch.TrapFrame;

type
  TDebugTrapKind = (DebugTrapNone, DebugTrapBreakpoint, DebugTrapSingleStep);

{ What a debug trap of user mode code was: a breakpoint (BRK), Address
  the instruction. }
function ClassifyDebugTrap(Thread: PThreadControlBlock; Frame: PTrapFrame;
  out Address, Status: QWord): TDebugTrapKind;
{ Never: single steps are not given to debuggers on AArch64. }
function FrameIsSingleStepping(Frame: PTrapFrame): Boolean;
procedure ClearSingleStep(Frame: PTrapFrame);

{ Frame filled as a thread's first entry into user mode would leave it:
  at EntryPoint with StackPointer and Argument in X0, the rest zero. }
procedure PrepareInitialUserFrame(Frame: PTrapFrame; EntryPoint, StackPointer, Argument: QWord);

procedure CaptureDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame; out Context: TAbiDebugContext);
{ Changes the parts Context.Parts names. ErrorInvalidArgument (nothing
  changed) for a PC or SP outside user memory, ErrorUnsupported for
  debug registers. }
function ApplyDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame;
  const Context: TAbiDebugContext): LongInt;
procedure ForgetDebugRegisters(Thread: PThreadControlBlock);

implementation

uses
  Runtime.Memory,
  Memory.Arch.PageTables,
  Kernel.Arch.Exceptions,
  Processes.Arch.UserContext;

function ClassifyDebugTrap(Thread: PThreadControlBlock; Frame: PTrapFrame;
  out Address, Status: QWord): TDebugTrapKind;
begin
  Status := 0;
  Address := Frame^.Elr;
  if TrapFrameVector(Frame) = VectorBreakpoint then
    Result := DebugTrapBreakpoint
  else
    Result := DebugTrapNone;
end;

function FrameIsSingleStepping(Frame: PTrapFrame): Boolean;
begin
  Result := False;
end;

procedure ClearSingleStep(Frame: PTrapFrame);
begin
end;

procedure PrepareInitialUserFrame(Frame: PTrapFrame; EntryPoint, StackPointer, Argument: QWord);
begin
  ZeroMemory(Frame, SizeOf(TTrapFrame));
  Frame^.Elr := EntryPoint;
  Frame^.Sp := StackPointer;
  Frame^.X[0] := Argument;
  { EL0 with SP_EL0, nothing masked. }
  Frame^.Spsr := 0;
end;

procedure CaptureDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame; out Context: TAbiDebugContext);
begin
  ZeroMemory(@Context, SizeOf(Context));
  Context.Parts := DebugContextRegisters or DebugContextFloatingPoint or DebugContextThreadPointer;
  CaptureUserContext(Frame, Context.Registers);
  Context.ThreadPointer := Thread^.UserThreadPointer;
  CopyMemory(@Context.FloatingPoint[0], FpuStateArea(Thread), AbiFloatingPointStateSize);
end;

function ApplyDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame;
  const Context: TAbiDebugContext): LongInt;
var
  Index: Integer;
begin
  if (Context.Parts and DebugContextDebugRegisters) <> 0 then
    for Index := 0 to 7 do
      if Context.DebugRegisters[Index] <> 0 then
        Exit(ErrorUnsupported);
  if ((Context.Parts and DebugContextThreadPointer) <> 0) and (Context.ThreadPointer >= UserSpaceLimit) then
    Exit(ErrorInvalidArgument);
  if (Context.Parts and DebugContextRegisters) <> 0 then
  begin
    Result := RestoreUserContext(Frame, Context.Registers);
    if Result <> ErrorNone then
      Exit;
  end;
  if (Context.Parts and DebugContextThreadPointer) <> 0 then
    Thread^.UserThreadPointer := Context.ThreadPointer;
  if (Context.Parts and DebugContextFloatingPoint) <> 0 then
    CopyMemory(FpuStateArea(Thread), @Context.FloatingPoint[0], AbiFloatingPointStateSize);
  Result := ErrorNone;
end;

procedure ForgetDebugRegisters(Thread: PThreadControlBlock);
begin
end;

end.
