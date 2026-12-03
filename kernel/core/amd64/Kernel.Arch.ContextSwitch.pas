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
  Thread context switching for x86-64.

  A switch only needs to preserve what the System V calling convention
  says a called function must preserve (RBX, RBP, R12-R15), plus the
  flags register so the interrupt flag travels with the thread. Everything
  else was either already saved by the caller or lives in the interrupt
  frame on the thread's own stack.

  The saved state sits on top of the thread's stack, in this order from
  the lowest address up:

    RFLAGS, R15, R14, R13, R12, RBX, RBP, return address
}
unit Kernel.Arch.ContextSwitch;

{$mode objfpc}
{$pointermath on}
{$asmmode intel}

interface

const
  { The FXSAVE area. }
  ArchFpuStateSize = 512;
  { DR7's local enables of DR0-DR3. }
  DebugControlLocalEnables = $55;

type
  { A thread's debug registers (a debugger's watchpoints,
    Processes.Arch.DebugContext): loaded while it runs. }
  TArchDebugRegisters = record
    Address: array[0..3] of QWord;
    { DR6 as the thread's last debug exception left it. }
    Status: QWord;
    { DR7; nothing is loaded while it enables none. }
    Control: QWord;
  end;
  PArchDebugRegisters = ^TArchDebugRegisters;

{ Saves the current thread's state on its stack, stores its stack pointer
  in SavedStackPointer, then resumes the thread whose state is on top of
  NewStackPointer. Returns when the original thread is resumed again. }
procedure ArchSwitchContext(SavedStackPointer: PQWord; NewStackPointer: QWord);

{ Lays out a fresh stack so that switching to it starts EntryPoint with
  interrupts disabled. Returns the initial saved stack pointer. EntryPoint
  must never return. }
function ArchPrepareInitialStack(StackTop: QWord; EntryPoint: Pointer): QWord;

{ Tells the processor which stack to use for interrupts that arrive while
  the given thread is running in user mode. }
procedure ArchSetThreadInterruptStack(StackTop: QWord);

{ Where a thread that is not running stopped, from the state the switch
  saved on its stack (SavedStackPointer): the address it resumes at and
  its frame pointer, so its back trace can be walked. }
procedure ArchSwitchFramePointers(SavedStackPointer: QWord; out ProgramCounter, FramePointer: QWord);

{ Loads the user thread pointer: the FS base, which user code reaches as
  %fs:0 (thread-local storage). The kernel itself never uses FS. }
procedure ArchSetUserThreadPointer(ThreadPointer: QWord);

{ True if the thread's debug registers enable a breakpoint. }
function ArchDebugRegistersActive(const Registers: TArchDebugRegisters): Boolean;
{ At a switch from a thread whose debug registers were active, or to one
  whose are: loads Next's, or turns them all off. }
procedure ArchSwitchDebugRegisters(const Next: TArchDebugRegisters);

{ Floating point and SSE registers. The kernel itself uses none, so they
  only change hands at a thread switch: the scheduler saves the old
  thread's and loads the new thread's (FXSAVE / FXRSTOR, 512 bytes,
  16-byte aligned). }
procedure ArchInitializeFpuState(Area: Pointer);
procedure ArchSaveFpuState(Area: Pointer);
procedure ArchRestoreFpuState(Area: Pointer);

implementation

uses
  Runtime.Memory,
  Kernel.Arch.Cpu,
  Kernel.Arch.DescriptorTables,
  Kernel.Arch.SystemCallEntry;

const
  InitialFlags = QWord($2); { bit 1 is always set; interrupts disabled }
  MsrFsBase = $C0000100;

procedure ArchSwitchContext(SavedStackPointer: PQWord; NewStackPointer: QWord); assembler; nostackframe;
asm
  push rbp
  push rbx
  push r12
  push r13
  push r14
  push r15
  pushfq

  mov [rdi], rsp
  mov rsp, rsi

  popfq
  pop r15
  pop r14
  pop r13
  pop r12
  pop rbx
  pop rbp
end;

procedure ArchSwitchFramePointers(SavedStackPointer: QWord; out ProgramCounter, FramePointer: QWord);
const
  SavedRbpSlot = 6;
  ReturnAddressSlot = 7;
begin
  FramePointer := PQWord(SavedStackPointer)[SavedRbpSlot];
  ProgramCounter := PQWord(SavedStackPointer)[ReturnAddressSlot];
end;

function ArchPrepareInitialStack(StackTop: QWord; EntryPoint: Pointer): QWord;
var
  Slot: PQWord;
begin
  { The stack top is 16-byte aligned. After the switch "returns" into
    EntryPoint the stack pointer sits on the fake return address below,
    which is the alignment a function expects right after a call. }
  Slot := PQWord(StackTop);

  Dec(Slot);
  Slot^ := 0;                  { fake return address of EntryPoint }
  Dec(Slot);
  Slot^ := QWord(EntryPoint);  { where the switch returns to }
  Dec(Slot);
  Slot^ := 0;                  { RBP }
  Dec(Slot);
  Slot^ := 0;                  { RBX }
  Dec(Slot);
  Slot^ := 0;                  { R12 }
  Dec(Slot);
  Slot^ := 0;                  { R13 }
  Dec(Slot);
  Slot^ := 0;                  { R14 }
  Dec(Slot);
  Slot^ := 0;                  { R15 }
  Dec(Slot);
  Slot^ := InitialFlags;       { RFLAGS }

  Result := QWord(Slot);
end;

procedure ArchInitializeFpuState(Area: Pointer);
const
  { All exceptions masked, 64-bit precision, round to nearest. }
  DefaultControlWord = $037F;
  { All SSE exceptions masked, round to nearest. }
  DefaultMxcsr = $1F80;
  ControlWordOffset = 0;
  MxcsrOffset = 24;
begin
  ZeroMemory(Area, 512);
  PWord(PByte(Area) + ControlWordOffset)^ := DefaultControlWord;
  PLongWord(PByte(Area) + MxcsrOffset)^ := DefaultMxcsr;
end;

procedure ArchSaveFpuState(Area: Pointer); assembler; nostackframe;
asm
  fxsave [rdi]
end;

procedure ArchRestoreFpuState(Area: Pointer); assembler; nostackframe;
asm
  fxrstor [rdi]
end;

procedure ArchSetUserThreadPointer(ThreadPointer: QWord);
begin
  WriteModelSpecificRegister(MsrFsBase, ThreadPointer);
end;

function ArchDebugRegistersActive(const Registers: TArchDebugRegisters): Boolean;
begin
  Result := (Registers.Control and DebugControlLocalEnables) <> 0;
end;

procedure ArchSwitchDebugRegisters(const Next: TArchDebugRegisters);
var
  Index: Integer;
begin
  if not ArchDebugRegistersActive(Next) then
  begin
    WriteDebugRegister(7, 0);
    Exit;
  end;
  { Off while the addresses change, so no half-loaded set matches. }
  WriteDebugRegister(7, 0);
  for Index := 0 to 3 do
    WriteDebugRegister(Index, Next.Address[Index]);
  WriteDebugRegister(7, Next.Control);
end;

procedure ArchSetThreadInterruptStack(StackTop: QWord);
begin
  SetInterruptKernelStack(StackTop);
  SetSystemCallKernelStack(StackTop);
end;

end.
