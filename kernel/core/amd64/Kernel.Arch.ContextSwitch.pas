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
  { The XSAVE area in its standard layout: FXSAVE's 512 bytes, the
    64-byte XSAVE header, and AVX's upper halves of YMM0-15 at 576 (832
    bytes in use; the rest is room). Processors without XSAVE use the
    first 512 alone. Needs 64-byte alignment. }
  ArchFpuStateSize = 1024;
  { Where the XSAVE header starts, and the parts of it: the components
    the image holds (XSTATE_BV), and the compaction word and reserved
    bytes, which must be zero for the standard layout. }
  ExtendedHeaderOffset = 512;
  ExtendedHeaderBytes = 64;
  { The state components the kernel saves when the processor has them:
    x87, SSE, AVX. AVX-512's (opmask, ZMM) are not turned on, their
    image would not fit (TODO.md). }
  WantedExtendedComponents = QWord($7);

var
  { The components XCR0 enables (ArchEnableExtendedState); 0 when the
    processor has no XSAVE and FXSAVE / FXRSTOR are used. }
  ArchExtendedStateMask: QWord = 0;

const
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
{ Turns XSAVE on for this processor (CR4.OSXSAVE and XCR0) with the
  components the boot processor chose; the boot processor, on its first
  call, chooses them (those of WantedExtendedComponents it has, if their
  image fits ArchFpuStateSize). Every processor, at start and resume. }
procedure ArchEnableExtendedState;
{ Makes the XSAVE header of an image from a program (a signal handler's,
  a debugger's) one XRSTOR takes: components only those enabled, the
  compaction word and reserved bytes zero. }
procedure ArchSanitizeExtendedHeader(Area: Pointer);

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
  { x87 and SSE come from the image (the control words above); AVX
    starts in its initial state (zero). }
  LegacyComponents = QWord($3);
begin
  ZeroMemory(Area, ArchFpuStateSize);
  PWord(PByte(Area) + ControlWordOffset)^ := DefaultControlWord;
  PLongWord(PByte(Area) + MxcsrOffset)^ := DefaultMxcsr;
  if ArchExtendedStateMask <> 0 then
    PQWord(PByte(Area) + ExtendedHeaderOffset)^ := LegacyComponents;
end;

procedure SaveLegacyState(Area: Pointer); assembler; nostackframe;
asm
  fxsave [rdi]
end;

procedure RestoreLegacyState(Area: Pointer); assembler; nostackframe;
asm
  fxrstor [rdi]
end;

{ XSAVE64 [rdi] / XRSTOR64 [rdi] of the components in Mask (rsi). }
procedure SaveExtendedState(Area: Pointer; Mask: QWord); assembler; nostackframe;
asm
  mov eax, esi
  mov rdx, rsi
  shr rdx, 32
  db $48, $0F, $AE, $27
end;

procedure RestoreExtendedState(Area: Pointer; Mask: QWord); assembler; nostackframe;
asm
  mov eax, esi
  mov rdx, rsi
  shr rdx, 32
  db $48, $0F, $AE, $2F
end;

{ XSETBV: XCR0 := Value. }
procedure WriteExtendedControlRegister0(Value: QWord); assembler; nostackframe;
asm
  xor ecx, ecx
  mov eax, edi
  mov rdx, rdi
  shr rdx, 32
  db $0F, $01, $D1
end;

procedure ArchSaveFpuState(Area: Pointer);
begin
  if ArchExtendedStateMask <> 0 then
    SaveExtendedState(Area, ArchExtendedStateMask)
  else
    SaveLegacyState(Area);
end;

procedure ArchRestoreFpuState(Area: Pointer);
begin
  if ArchExtendedStateMask <> 0 then
    RestoreExtendedState(Area, ArchExtendedStateMask)
  else
    RestoreLegacyState(Area);
end;

const
  Cr4OsXsave = QWord(1) shl 18;
  CpuidXsaveBit = LongWord(1) shl 26;
  CpuidAvxBit = LongWord(1) shl 28;
  ExtendedStateLeaf = $D;

var
  ExtendedStateChosen: Boolean = False;

procedure ChooseExtendedComponents;
var
  Registers: TCpuidResult;
  Wanted: QWord;
begin
  ExtendedStateChosen := True;
  ExecuteCpuid(0, 0, Registers);
  if Registers.Eax < ExtendedStateLeaf then
    Exit;
  ExecuteCpuid(1, 0, Registers);
  if (Registers.Ecx and CpuidXsaveBit) = 0 then
    Exit;
  Wanted := $3;
  if (Registers.Ecx and CpuidAvxBit) <> 0 then
    Wanted := Wanted or $4;
  { What the processor supports at all (EDX:EAX of leaf 0Dh). }
  ExecuteCpuid(ExtendedStateLeaf, 0, Registers);
  Wanted := Wanted and WantedExtendedComponents and (QWord(Registers.Edx) shl 32 or Registers.Eax);
  WriteControlRegister4(ReadControlRegister4 or Cr4OsXsave);
  WriteExtendedControlRegister0(Wanted);
  { EBX: the image's size with what XCR0 now enables. }
  ExecuteCpuid(ExtendedStateLeaf, 0, Registers);
  if Registers.Ebx > ArchFpuStateSize then
  begin
    WriteExtendedControlRegister0($3);
    Wanted := $3;
  end;
  ArchExtendedStateMask := Wanted;
end;

procedure ArchEnableExtendedState;
begin
  if not ExtendedStateChosen then
  begin
    ChooseExtendedComponents;
    Exit;
  end;
  if ArchExtendedStateMask = 0 then
    Exit;
  WriteControlRegister4(ReadControlRegister4 or Cr4OsXsave);
  WriteExtendedControlRegister0(ArchExtendedStateMask);
end;

procedure ArchSanitizeExtendedHeader(Area: Pointer);
var
  Header: PByte;
begin
  if ArchExtendedStateMask = 0 then
    Exit;
  Header := PByte(Area) + ExtendedHeaderOffset;
  PQWord(Header)^ := PQWord(Header)^ and ArchExtendedStateMask;
  ZeroMemory(Header + 8, ExtendedHeaderBytes - 8);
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
