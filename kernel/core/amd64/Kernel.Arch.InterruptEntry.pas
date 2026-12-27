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
  Common interrupt and exception entry path for x86-64.

  Each vector has a tiny stub (see Kernel.Arch.ExceptionStubs and
  Kernel.Arch.DeviceInterruptStubs) that pushes an error code placeholder
  if needed plus the vector number, then jumps here. This code saves the
  remaining registers to complete a TTrapFrame, calls the architecture
  independent dispatcher, restores the registers and returns from the
  interrupt.

  An interrupt from user mode swaps in the kernel's GS base on the way in
  and the user's on the way out (Kernel.Arch.ProcessorBlock); the saved
  code selector says where the interrupt came from.

  An NMI or machine check can arrive anywhere, also between SYSCALL and
  its SWAPGS (or between the SWAPGS and IRETQ on the way back): there the
  saved code selector says kernel while GS still holds the user's base.
  For those two vectors the entry looks at the GS base itself (its
  MSR): a user base (the kernel's has bit 63 set; a program cannot set
  one in the kernel half) is swapped, which the vector's (unused) error
  code slot remembers for the way out.

  With SMAP on, an interrupt in the middle of a user copy arrives with
  RFLAGS.AC set (the copy's window to user memory); the entry clears it
  (CLAC), so the handler runs with user memory protected. IRETQ gives
  the copy its flags back.

  With supervisor protection keys on (Kernel.Arch.ProtectionKeys), a
  quadword below the frame keeps the IA32_PKRS rights the interrupted
  code had (the processor block's copy, ProtectionKeyRights) and the
  handler runs with the kernel's (0); the way out puts them back. A
  second quadword keeps the stack 16-byte aligned.
}
unit Kernel.Arch.InterruptEntry;

{$mode objfpc}
{$asmmode intel}

interface

procedure CommonInterruptEntry;

implementation

uses
  Kernel.Arch.ProcessorBlock,
  Kernel.Interrupts;

const
  VectorNonMaskableInterrupt = 2;
  VectorMachineCheck = 18;
  MsrGsBase = $C0000101;
  MsrProtectionKeyRights = $6E1;

var
  SmapEnabled: Byte; external name 'ArchSmapEnabled';
  { 1 on AMD Zen 1 (X86_BUG_DIV0, Kernel.Arch.AmdZenFixes): a division
    of 0 by 1 before returning to user mode, so a program's division by
    zero cannot see the kernel's last quotient. }
  ClearDividerOnUserReturn: Byte; external name 'ArchClearDividerOnUserReturn';
  ProtectionKeysOn: Byte; external name 'ArchProtectionKeysOn';

procedure CommonInterruptEntry; assembler; nostackframe;
asm
  { Stack: vector, error code, RIP, CS (+24), ... }
  cmp qword ptr [rsp], VectorNonMaskableInterrupt
  je @CheckGsBase
  cmp qword ptr [rsp], VectorMachineCheck
  je @CheckGsBase
  test byte ptr [rsp + 24], 3
  jz @FromKernel
  db $0F, $01, $F8 { swapgs }
  jmp @FromKernel
@CheckGsBase:
  push rax
  push rcx
  push rdx
  mov ecx, MsrGsBase
  rdmsr
  { Stack: rdx, rcx, rax, vector, error code (+32). }
  mov qword ptr [rsp + 32], 0
  test edx, edx
  js @GsBaseChecked
  db $0F, $01, $F8 { swapgs }
  mov qword ptr [rsp + 32], 1
@GsBaseChecked:
  pop rdx
  pop rcx
  pop rax
  { A machine check from a program leaves its own stack for the thread's
    kernel stack (empty while the thread runs the program), as any other
    exception from a program would be on, so its handler may end the
    thread (Kernel.Arch.MachineCheckException); Linux does the same. }
  cmp qword ptr [rsp], VectorMachineCheck
  jne @FromKernel
  test byte ptr [rsp + 24], 3
  jz @FromKernel
  push rax
  push rcx
  push rsi
  { Stack: rsi, rcx, rax, vector (+24), error code, RIP, CS, RFLAGS,
    RSP, SS (+72). }
  mov rsi, rsp
  mov rax, qword ptr gs:[ProcessorSystemCallStackOffset]
  sub rax, 56
  mov rcx, qword ptr [rsi + 24]
  mov qword ptr [rax], rcx
  mov rcx, qword ptr [rsi + 32]
  mov qword ptr [rax + 8], rcx
  mov rcx, qword ptr [rsi + 40]
  mov qword ptr [rax + 16], rcx
  mov rcx, qword ptr [rsi + 48]
  mov qword ptr [rax + 24], rcx
  mov rcx, qword ptr [rsi + 56]
  mov qword ptr [rax + 32], rcx
  mov rcx, qword ptr [rsi + 64]
  mov qword ptr [rax + 40], rcx
  mov rcx, qword ptr [rsi + 72]
  mov qword ptr [rax + 48], rcx
  mov rsp, rax
  push qword ptr [rsi + 16]
  push qword ptr [rsi + 8]
  push qword ptr [rsi]
  pop rsi
  pop rcx
  pop rax
@FromKernel:
  push rax
  push rbx
  push rcx
  push rdx
  push rsi
  push rdi
  push rbp
  push r8
  push r9
  push r10
  push r11
  push r12
  push r13
  push r14
  push r15

  { The interrupted code's protection key rights, and the kernel's for
    the handler. }
  sub rsp, 16
  mov qword ptr [rsp], 0
  cmp byte ptr [rip + ProtectionKeysOn], 0
  je @KernelRights
  mov rax, qword ptr gs:[ProcessorProtectionKeyRightsOffset]
  test rax, rax
  jz @KernelRights
  mov qword ptr [rsp], rax
  mov qword ptr gs:[ProcessorProtectionKeyRightsOffset], 0
  xor eax, eax
  xor edx, edx
  mov ecx, MsrProtectionKeyRights
  wrmsr
@KernelRights:

  { The processor aligns the stack to 16 bytes before pushing its frame.
    Five processor values, two stub values, fifteen registers and the
    two rights quadwords are 24 quadwords, so the stack is still 16-byte
    aligned for the call. }
  lea rdi, [rsp + 16]
  cld
  cmp byte ptr [rip + SmapEnabled], 0
  je @UserMemoryClosed
  db $0F, $01, $CA { clac }
@UserMemoryClosed:
  call DispatchInterrupt

  { The rights back, unless the processor holds them already (the
    handler may have switched threads: these are this frame's). }
  cmp byte ptr [rip + ProtectionKeysOn], 0
  je @RightsRestored
  mov rax, qword ptr [rsp]
  cmp rax, qword ptr gs:[ProcessorProtectionKeyRightsOffset]
  je @RightsRestored
  mov qword ptr gs:[ProcessorProtectionKeyRightsOffset], rax
  xor edx, edx
  mov ecx, MsrProtectionKeyRights
  wrmsr
@RightsRestored:
  add rsp, 16

  { Stack: fifteen registers, vector, error code, RIP, CS (+144). }
  cmp byte ptr [rip + ClearDividerOnUserReturn], 0
  je @DividerCleared
  test byte ptr [rsp + 144], 3
  jz @DividerCleared
  xor eax, eax
  xor edx, edx
  mov ecx, 1
  div ecx
@DividerCleared:

  pop r15
  pop r14
  pop r13
  pop r12
  pop r11
  pop r10
  pop r9
  pop r8
  pop rbp
  pop rdi
  pop rsi
  pop rdx
  pop rcx
  pop rbx
  pop rax

  { An NMI or machine check swapped GS if its error code slot says so. }
  cmp qword ptr [rsp], VectorNonMaskableInterrupt
  je @RestoreCheckedGsBase
  cmp qword ptr [rsp], VectorMachineCheck
  je @RestoreCheckedGsBase
  { Discard the vector number and error code. }
  add rsp, 16
  { Stack: RIP, CS (+8), ... }
  test byte ptr [rsp + 8], 3
  jz @ToKernel
  db $0F, $01, $F8 { swapgs }
@ToKernel:
  iretq
@RestoreCheckedGsBase:
  cmp qword ptr [rsp + 8], 0
  lea rsp, [rsp + 16]
  je @ToKernel
  db $0F, $01, $F8 { swapgs }
  iretq
end;

end.
