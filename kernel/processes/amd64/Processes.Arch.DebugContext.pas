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
  A thread's registers as a debugger sees them, on x86-64
  (Processes.DebugEvents, Processes.DebugCalls): what a debug trap was,
  the trace flag, a thread's first registers, and the debug context -
  the general registers of its user frame, its FS base, its debug
  registers (DR0-DR3, DR6, DR7: watchpoints, loaded while it runs,
  Kernel.Scheduler) and its FXSAVE area.

  INT3 traps with RIP after the instruction; a single step (RFLAGS.TF)
  and a debug register match are the debug exception, told apart by
  DR6, which is kept for the debugger and cleared. The kernel clears TF
  when it reports a single step, so a debugger sets it again for each
  step.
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

{ What a debug trap of user mode code was. A breakpoint: Address is the
  breakpoint instruction. A single step or debug register match:
  Address is where the thread is and Status the debug status (DR6), now
  kept in Thread's debug registers and cleared in the processor. }
function ClassifyDebugTrap(Thread: PThreadControlBlock; Frame: PTrapFrame;
  out Address, Status: QWord): TDebugTrapKind;
{ The trace flag of the frame's code. }
function FrameIsSingleStepping(Frame: PTrapFrame): Boolean;
procedure ClearSingleStep(Frame: PTrapFrame);

{ Frame filled as a thread's first entry into user mode would leave it
  (Processes.UserThread): at EntryPoint with StackPointer and Argument
  in the first argument register, the rest zero. }
procedure PrepareInitialUserFrame(Frame: PTrapFrame; EntryPoint, StackPointer, Argument: QWord);

{ Thread's registers (Frame: its user frame, the thread not running). }
procedure CaptureDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame; out Context: TAbiDebugContext);
{ Changes the parts Context.Parts names. ErrorInvalidArgument (nothing
  changed) for an instruction or stack pointer outside user memory or
  debug registers that would watch the kernel or I/O ports. }
function ApplyDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame;
  const Context: TAbiDebugContext): LongInt;
{ The thread's debug registers turned off (its debugger let it go). }
procedure ForgetDebugRegisters(Thread: PThreadControlBlock);

implementation

uses
  Runtime.Memory,
  Memory.Arch.PageTables,
  Kernel.Arch.Cpu,
  Kernel.Arch.ContextSwitch,
  Kernel.Arch.DescriptorTables,
  Processes.Arch.UserContext;

const
  VectorBreakpoint = 3;
  BreakpointInstructionLength = 1;

  RflagsTrap = QWord(1) shl 8;
  RflagsInterruptEnable = QWord(1) shl 9;
  RflagsResume = QWord(1) shl 16;
  RflagsAlwaysOne = $0002;
  { What RestoreUserContext takes, and the trace and resume flags. }
  RflagsDebuggerSettable = $0CD5 or RflagsTrap or RflagsResume;
  InitialUserFlags = RflagsInterruptEnable or RflagsAlwaysOne;

  { DR7: the local enables, and each breakpoint's condition and length
    (bits 16-31: two bits of each; condition 2 is an I/O port). }
  ControlLocalEnables = $55;
  ControlConditionsAndLengths = QWord($FFFF0000);
  ConditionIoPort = 2;
  { DR6 reads as this with nothing reported. }
  StatusClear = $FFFF0FF0;

  MxcsrOffset = 24;
  MxcsrMaskOffset = 28;
  DefaultMxcsrMask = $FFBF;

function ClassifyDebugTrap(Thread: PThreadControlBlock; Frame: PTrapFrame;
  out Address, Status: QWord): TDebugTrapKind;
begin
  Status := 0;
  if TrapFrameVector(Frame) = VectorBreakpoint then
  begin
    Address := Frame^.Rip - BreakpointInstructionLength;
    Exit(DebugTrapBreakpoint);
  end;
  Address := Frame^.Rip;
  Status := ReadDebugRegister(6);
  WriteDebugRegister(6, 0);
  Thread^.DebugRegisters.Status := Status;
  Result := DebugTrapSingleStep;
end;

function FrameIsSingleStepping(Frame: PTrapFrame): Boolean;
begin
  Result := (Frame^.Rflags and RflagsTrap) <> 0;
end;

procedure ClearSingleStep(Frame: PTrapFrame);
begin
  Frame^.Rflags := Frame^.Rflags and not RflagsTrap;
end;

procedure PrepareInitialUserFrame(Frame: PTrapFrame; EntryPoint, StackPointer, Argument: QWord);
begin
  ZeroMemory(Frame, SizeOf(TTrapFrame));
  Frame^.Rip := EntryPoint;
  Frame^.Rsp := StackPointer;
  Frame^.Rdi := Argument;
  Frame^.Rflags := InitialUserFlags;
  Frame^.Cs := UserCodeSelector;
  Frame^.Ss := UserDataSelector;
end;

procedure CaptureDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame; out Context: TAbiDebugContext);
var
  Index: Integer;
begin
  ZeroMemory(@Context, SizeOf(Context));
  Context.Parts := DebugContextRegisters or DebugContextFloatingPoint or DebugContextDebugRegisters or
    DebugContextThreadPointer;
  CaptureUserContext(Frame, Context.Registers);
  Context.ThreadPointer := Thread^.UserThreadPointer;
  for Index := 0 to 3 do
    Context.DebugRegisters[Index] := Thread^.DebugRegisters.Address[Index];
  Context.DebugRegisters[6] := Thread^.DebugRegisters.Status or StatusClear;
  Context.DebugRegisters[7] := Thread^.DebugRegisters.Control;
  CopyMemory(@Context.FloatingPoint[0], FpuStateArea(Thread), AbiFloatingPointStateSize);
end;

{ True if DR7 (Control) with these addresses watches only user memory
  and no I/O port. }
function DebugRegistersAreSafe(const Context: TAbiDebugContext): Boolean;
var
  Index: Integer;
  Control: QWord;
begin
  Control := Context.DebugRegisters[7];
  for Index := 0 to 3 do
    if (Control and (QWord(1) shl (2 * Index))) <> 0 then
    begin
      if ((Control shr (16 + 4 * Index)) and 3) = ConditionIoPort then
        Exit(False);
      { The watched bytes (at most 8) must lie in user memory. }
      if Context.DebugRegisters[Index] >= UserSpaceLimit - 8 then
        Exit(False);
    end;
  Result := True;
end;

function ApplyDebugContext(Thread: PThreadControlBlock; Frame: PTrapFrame;
  const Context: TAbiDebugContext): LongInt;
var
  Registers: TAbiContext;
  Index: Integer;
  MxcsrMask: LongWord;
  Area: PByte;
begin
  if ((Context.Parts and DebugContextRegisters) <> 0) and
     ((Context.Registers.Rip >= UserSpaceLimit) or (Context.Registers.Rsp >= UserSpaceLimit)) then
    Exit(ErrorInvalidArgument);
  if ((Context.Parts and DebugContextThreadPointer) <> 0) and (Context.ThreadPointer >= UserSpaceLimit) then
    Exit(ErrorInvalidArgument);
  if ((Context.Parts and DebugContextDebugRegisters) <> 0) and not DebugRegistersAreSafe(Context) then
    Exit(ErrorInvalidArgument);

  if (Context.Parts and DebugContextRegisters) <> 0 then
  begin
    Registers := Context.Registers;
    Frame^.Rax := Registers.Rax;
    Frame^.Rbx := Registers.Rbx;
    Frame^.Rcx := Registers.Rcx;
    Frame^.Rdx := Registers.Rdx;
    Frame^.Rsi := Registers.Rsi;
    Frame^.Rdi := Registers.Rdi;
    Frame^.Rbp := Registers.Rbp;
    Frame^.Rsp := Registers.Rsp;
    Frame^.R8 := Registers.R8;
    Frame^.R9 := Registers.R9;
    Frame^.R10 := Registers.R10;
    Frame^.R11 := Registers.R11;
    Frame^.R12 := Registers.R12;
    Frame^.R13 := Registers.R13;
    Frame^.R14 := Registers.R14;
    Frame^.R15 := Registers.R15;
    Frame^.Rip := Registers.Rip;
    Frame^.Rflags := (Registers.Rflags and RflagsDebuggerSettable) or InitialUserFlags;
  end;
  if (Context.Parts and DebugContextThreadPointer) <> 0 then
    { Loaded when the thread is next switched to. }
    Thread^.UserThreadPointer := Context.ThreadPointer;
  if (Context.Parts and DebugContextDebugRegisters) <> 0 then
  begin
    for Index := 0 to 3 do
      Thread^.DebugRegisters.Address[Index] := Context.DebugRegisters[Index];
    Thread^.DebugRegisters.Status := Context.DebugRegisters[6] and not QWord(StatusClear);
    Thread^.DebugRegisters.Control := Context.DebugRegisters[7] and
      (ControlLocalEnables or ControlConditionsAndLengths);
  end;
  if (Context.Parts and DebugContextFloatingPoint) <> 0 then
  begin
    Area := PByte(FpuStateArea(Thread));
    MxcsrMask := PLongWord(Area + MxcsrMaskOffset)^;
    if MxcsrMask = 0 then
      MxcsrMask := DefaultMxcsrMask;
    CopyMemory(Area, @Context.FloatingPoint[0], AbiFloatingPointStateSize);
    { FXRSTOR faults on reserved MXCSR bits; the mask stays the
      processor's. }
    PLongWord(Area + MxcsrOffset)^ := PLongWord(Area + MxcsrOffset)^ and MxcsrMask;
    PLongWord(Area + MxcsrMaskOffset)^ := MxcsrMask;
    ArchSanitizeExtendedHeader(Area);
  end;
  Result := ErrorNone;
end;

procedure ForgetDebugRegisters(Thread: PThreadControlBlock);
begin
  ZeroMemory(@Thread^.DebugRegisters, SizeOf(Thread^.DebugRegisters));
end;

end.
