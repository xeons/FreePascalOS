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
  x86-64 processor primitives: interrupt flag control, control registers,
  model specific registers, CPUID and TLB maintenance.

  System V calling convention: arguments in RDI, RSI, RDX, RCX; results in
  RAX. Procedures are declared "assembler; nostackframe" so the compiler
  adds nothing around the instructions.
}
unit Kernel.Arch.Cpu;

{$mode objfpc}
{$asmmode intel}

interface

type
  TCpuidResult = record
    Eax: LongWord;
    Ebx: LongWord;
    Ecx: LongWord;
    Edx: LongWord;
  end;

const
  RflagsInterruptEnable = QWord(1) shl 9;

  Cr0WriteProtect = QWord(1) shl 16;
  Cr4PageGlobalEnable = QWord(1) shl 7;

  MsrExtendedFeatureEnable = $C0000080;
  EferNoExecuteEnable = QWord(1) shl 11;

  CpuidExtendedFeatures = $80000001;
  CpuidExtendedEdxNoExecute = LongWord(1) shl 20;

procedure DisableInterrupts;
procedure EnableInterrupts;
function InterruptsAreEnabled: Boolean;

{ Disables interrupts and reports whether they were enabled before, so
  the caller can put things back with RestoreInterrupts. }
function SaveAndDisableInterrupts: Boolean;
procedure RestoreInterrupts(WereEnabled: Boolean);

procedure HaltProcessor;

{ Enables interrupts and halts in one step, so an interrupt arriving
  between the two cannot be missed. }
procedure EnableInterruptsAndHalt;

{ Hint to the processor that the caller is in a spin-wait loop. }
procedure CpuRelax;

{ Zeroes the dead part of the running stack below the caller: from the
  stack pointer down by at most MaximumBytes, not below Base, when the
  stack pointer is inside [Base, Top) (else nothing). Interrupts off
  (an interrupt would push its frame into the bytes being cleared).
  What an interrupt handler or a driver's routine left there would
  otherwise lie in the uninitialized slots of the frames built over it
  next, and the module unloader's stack scan would take them for a
  reference (as Linux's stack erasing, KSTACK_ERASE, clears what a
  system call left). x86-64 only; nothing elsewhere. }
procedure EraseDeadStack(Base, Top, MaximumBytes: QWord);

{ AArch64 opens a window for asynchronous aborts (SError) with these;
  x86-64 reports machine checks by itself, so they do nothing. }
procedure EnableAsynchronousAborts;
procedure DisableAsynchronousAborts;

function ReadControlRegister0: QWord;
procedure WriteControlRegister0(Value: QWord);
function ReadControlRegister2: QWord;
function ReadControlRegister3: QWord;
procedure WriteControlRegister3(Value: QWord);
function ReadControlRegister4: QWord;
procedure WriteControlRegister4(Value: QWord);

{ The debug registers: DR0-DR3 (breakpoint addresses), DR6 (status) and
  DR7 (control). Index is the register's number; 4 and 5 read as 0. }
function ReadDebugRegister(Index: Integer): QWord;
procedure WriteDebugRegister(Index: Integer; Value: QWord);
{ Makes code just written to memory visible to instruction fetches:
  nothing to do on x86-64, whose instruction caches follow stores (a
  thread changed by another runs it only after a serializing return to
  user mode). }
procedure SynchronizeInstructionCache(Address: Pointer; SizeInBytes: QWord);

{ CR8 holds the task priority: interrupts in priority classes at or below
  it are held off by the local APIC. }
function ReadTaskPriority: QWord;
procedure WriteTaskPriority(Value: QWord);

function ReadModelSpecificRegister(Register: LongWord): QWord;
procedure WriteModelSpecificRegister(Register: LongWord; Value: QWord);

procedure ExecuteCpuid(Leaf: LongWord; Subleaf: LongWord; out Registers: TCpuidResult);

procedure InvalidateTlbEntry(VirtualAddress: QWord);
procedure FlushEntireTlb;

{ The time stamp counter (cycles since reset). }
function ReadTimeStampCounter: QWord;
{ True if the processor has a hardware random number generator (RDRAND). }
function HardwareRandomIsAvailable: Boolean;
{ A random number from RDRAND; False if it failed (or is not there). }
function ReadHardwareRandom(out Value: QWord): Boolean;
{ A number straight from the entropy source (RDSEED), for seeding a
  generator; False if it failed or is not there. }
function ReadHardwareSeed(out Value: QWord): Boolean;
{ Stops the kernel using RDRAND, or RDSEED, for good (on every
  processor): a processor's errata or a failed sanity check said it
  cannot be trusted (Kernel.Arch.ProcessorFixes). Takes no lock. }
procedure WithdrawHardwareRandom;
procedure WithdrawHardwareSeed;

function ReadStackPointer: QWord;
function ReadFramePointer: QWord;

implementation

procedure DisableInterrupts; assembler; nostackframe;
asm
  cli
end;

procedure EnableInterrupts; assembler; nostackframe;
asm
  sti
end;

function ReadFlagsRegister: QWord; assembler; nostackframe;
asm
  pushfq
  pop rax
end;

function InterruptsAreEnabled: Boolean;
begin
  Result := (ReadFlagsRegister and RflagsInterruptEnable) <> 0;
end;

function SaveAndDisableInterrupts: Boolean;
begin
  Result := InterruptsAreEnabled;
  DisableInterrupts;
end;

procedure RestoreInterrupts(WereEnabled: Boolean);
begin
  if WereEnabled then
    EnableInterrupts;
end;

procedure HaltProcessor; assembler; nostackframe;
asm
  hlt
end;

procedure EraseDeadStack(Base, Top, MaximumBytes: QWord); assembler; nostackframe;
asm
  { RSP names this routine's return address: below it nothing is live. }
  mov rax, rsp
  cmp rax, rdi
  jbe @Done
  cmp rax, rsi
  jae @Done
  { The start: RSP - MaximumBytes, or Base if that is lower. }
  mov rcx, rax
  sub rcx, rdx
  jb @FromBase
  cmp rcx, rdi
  jae @Aligned
@FromBase:
  mov rcx, rdi
@Aligned:
  add rcx, 7
  and rcx, -8
  cmp rcx, rax
  jae @Done
  mov rdi, rcx
  mov rcx, rax
  sub rcx, rdi
  shr rcx, 3
  xor eax, eax
  cld
  rep stosq
@Done:
end;

procedure EnableInterruptsAndHalt; assembler; nostackframe;
asm
  { sti only takes effect after the following instruction, so no interrupt
    can be delivered between the two. }
  sti
  hlt
end;

procedure CpuRelax; assembler; nostackframe;
asm
  pause
end;

procedure EnableAsynchronousAborts;
begin
end;

procedure DisableAsynchronousAborts;
begin
end;

function ReadControlRegister0: QWord; assembler; nostackframe;
asm
  mov rax, cr0
end;

procedure WriteControlRegister0(Value: QWord); assembler; nostackframe;
asm
  mov cr0, rdi
end;

function ReadControlRegister2: QWord; assembler; nostackframe;
asm
  mov rax, cr2
end;

function ReadDebugRegister0: QWord; assembler; nostackframe;
asm
  mov rax, dr0
end;

function ReadDebugRegister1: QWord; assembler; nostackframe;
asm
  mov rax, dr1
end;

function ReadDebugRegister2: QWord; assembler; nostackframe;
asm
  mov rax, dr2
end;

function ReadDebugRegister3: QWord; assembler; nostackframe;
asm
  mov rax, dr3
end;

function ReadDebugRegister6: QWord; assembler; nostackframe;
asm
  mov rax, dr6
end;

function ReadDebugRegister7: QWord; assembler; nostackframe;
asm
  mov rax, dr7
end;

procedure WriteDebugRegister0(Value: QWord); assembler; nostackframe;
asm
  mov dr0, rdi
end;

procedure WriteDebugRegister1(Value: QWord); assembler; nostackframe;
asm
  mov dr1, rdi
end;

procedure WriteDebugRegister2(Value: QWord); assembler; nostackframe;
asm
  mov dr2, rdi
end;

procedure WriteDebugRegister3(Value: QWord); assembler; nostackframe;
asm
  mov dr3, rdi
end;

procedure WriteDebugRegister6(Value: QWord); assembler; nostackframe;
asm
  mov dr6, rdi
end;

procedure WriteDebugRegister7(Value: QWord); assembler; nostackframe;
asm
  mov dr7, rdi
end;

function ReadDebugRegister(Index: Integer): QWord;
begin
  case Index of
    0: Result := ReadDebugRegister0;
    1: Result := ReadDebugRegister1;
    2: Result := ReadDebugRegister2;
    3: Result := ReadDebugRegister3;
    6: Result := ReadDebugRegister6;
    7: Result := ReadDebugRegister7;
  else
    Result := 0;
  end;
end;

procedure WriteDebugRegister(Index: Integer; Value: QWord);
begin
  case Index of
    0: WriteDebugRegister0(Value);
    1: WriteDebugRegister1(Value);
    2: WriteDebugRegister2(Value);
    3: WriteDebugRegister3(Value);
    6: WriteDebugRegister6(Value);
    7: WriteDebugRegister7(Value);
  end;
end;

procedure SynchronizeInstructionCache(Address: Pointer; SizeInBytes: QWord);
begin
end;

function ReadControlRegister3: QWord; assembler; nostackframe;
asm
  mov rax, cr3
end;

procedure WriteControlRegister3(Value: QWord); assembler; nostackframe;
asm
  mov cr3, rdi
end;

function ReadControlRegister4: QWord; assembler; nostackframe;
asm
  mov rax, cr4
end;

procedure WriteControlRegister4(Value: QWord); assembler; nostackframe;
asm
  mov cr4, rdi
end;

function ReadTaskPriority: QWord; assembler; nostackframe;
asm
  { mov rax, cr8 (the inline assembler does not know CR8) }
  db $44, $0F, $20, $C0
end;

procedure WriteTaskPriority(Value: QWord); assembler; nostackframe;
asm
  mov rax, rdi
  { mov cr8, rax }
  db $44, $0F, $22, $C0
end;

function ReadModelSpecificRegister(Register: LongWord): QWord; assembler; nostackframe;
asm
  mov ecx, edi
  rdmsr
  shl rdx, 32
  or rax, rdx
end;

procedure WriteModelSpecificRegister(Register: LongWord; Value: QWord); assembler; nostackframe;
asm
  mov ecx, edi
  mov rax, rsi
  mov rdx, rsi
  shr rdx, 32
  wrmsr
end;

procedure ExecuteCpuid(Leaf: LongWord; Subleaf: LongWord; out Registers: TCpuidResult); assembler; nostackframe;
asm
  { RBX is callee saved in the System V convention. }
  push rbx
  mov r8, rdx
  mov eax, edi
  mov ecx, esi
  cpuid
  mov [r8], eax
  mov [r8 + 4], ebx
  mov [r8 + 8], ecx
  mov [r8 + 12], edx
  pop rbx
end;

function ReadTimeStampCounter: QWord; assembler; nostackframe;
asm
  rdtsc
  shl rdx, 32
  or rax, rdx
end;

type
  TFeatureAnswer = (FeatureNotAsked, FeaturePresent, FeatureAbsent);

var
  { CPUID is slow (in a virtual machine it leaves the guest), so its
    answers about the generators are kept. }
  RdrandAnswer: TFeatureAnswer = FeatureNotAsked;
  RdseedAnswer: TFeatureAnswer = FeatureNotAsked;

function HardwareRandomIsAvailable: Boolean;
const
  CpuidRdrandBit = LongWord(1) shl 30;
var
  Registers: TCpuidResult;
begin
  if RdrandAnswer = FeatureNotAsked then
  begin
    ExecuteCpuid(1, 0, Registers);
    if (Registers.Ecx and CpuidRdrandBit) <> 0 then
      RdrandAnswer := FeaturePresent
    else
      RdrandAnswer := FeatureAbsent;
  end;
  Result := RdrandAnswer = FeaturePresent;
end;

{ RDI = where to store the value. RDRAND may fail for a moment when the
  generator is drained, so it is tried a few times. }
function RandomInstruction(Destination: PQWord): Boolean; assembler; nostackframe;
asm
  mov ecx, 10
@Retry:
  db $48, $0F, $C7, $F0 { rdrand rax }
  jc @Got
  dec ecx
  jnz @Retry
  xor eax, eax
  ret
@Got:
  mov [rdi], rax
  mov eax, 1
end;

function ReadHardwareRandom(out Value: QWord): Boolean;
begin
  Value := 0;
  Result := HardwareRandomIsAvailable and RandomInstruction(@Value);
end;

function HardwareSeedIsAvailable: Boolean;
const
  CpuidRdseedBit = LongWord(1) shl 18;
var
  Registers: TCpuidResult;
begin
  if RdseedAnswer = FeatureNotAsked then
  begin
    RdseedAnswer := FeatureAbsent;
    ExecuteCpuid(0, 0, Registers);
    if Registers.Eax >= 7 then
    begin
      ExecuteCpuid(7, 0, Registers);
      if (Registers.Ebx and CpuidRdseedBit) <> 0 then
        RdseedAnswer := FeaturePresent;
    end;
  end;
  Result := RdseedAnswer = FeaturePresent;
end;

{ RDI = where to store the value. RDSEED fails more often than RDRAND
  while the entropy source refills, so it is tried longer. }
function SeedInstruction(Destination: PQWord): Boolean; assembler; nostackframe;
asm
  mov ecx, 100
@Retry:
  db $48, $0F, $C7, $F8 { rdseed rax }
  jc @Got
  pause
  dec ecx
  jnz @Retry
  xor eax, eax
  ret
@Got:
  mov [rdi], rax
  mov eax, 1
end;

function ReadHardwareSeed(out Value: QWord): Boolean;
begin
  Value := 0;
  Result := HardwareSeedIsAvailable and SeedInstruction(@Value);
end;

procedure WithdrawHardwareRandom;
begin
  RdrandAnswer := FeatureAbsent;
end;

procedure WithdrawHardwareSeed;
begin
  RdseedAnswer := FeatureAbsent;
end;

procedure InvalidateTlbEntry(VirtualAddress: QWord); assembler; nostackframe;
asm
  invlpg [rdi]
end;

procedure FlushEntireTlb; assembler; nostackframe;
asm
  mov rax, cr3
  mov cr3, rax
end;

function ReadStackPointer: QWord; assembler; nostackframe;
asm
  mov rax, rsp
end;

function ReadFramePointer: QWord; assembler; nostackframe;
asm
  mov rax, rbp
end;

end.
