# FreePascalOS
# Copyright (C) 2026 Brandon Scott
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.


#
# Supervisor protection keys (Intel PKS; Kernel.Arch.ProtectionKeys,
# docs/architecture/driver-framework-recovery.md, "Protection keys"):
# the switch of IA32_PKRS at the boundary between a module's code and
# the kernel's.
#
# The processor block's ProtectionKeyRights (GS:40) always says what
# IA32_PKRS holds while the processor runs that code; it is written
# first and the MSR after, so an interrupt between the two finds the
# value the code is about to have (the interrupt entry saves it, gives
# the kernel all rights and puts it back on the way out).
#
# A call from a module into the kernel goes through a thunk per symbol
# the loader made (MOVABS R11, target; JMP ArchKernelCallThunk): the
# kernel's rights for the call, the caller's back when it returns. The
# arguments may be on the stack, so the thunk adds no frame: it keeps
# the return address and the caller's rights in the running thread's
# KernelCalls stack (TThreadControlBlock, at ArchThreadKernelCallsOffset)
# and puts ArchKernelCallReturn in the return address's place. A thread
# without room left (32 nested calls) or no thread keeps the kernel's
# rights until its recovery point gives the caller's back.
#
# KernelCalls: 0 Depth, then entries of 16 bytes: the return address,
# the rights.

    .set    MsrProtectionKeyRights, 0x6E1
    .set    ProcessorRunningThread, 8
    .set    ProcessorProtectionKeyRights, 40
    .set    KernelCallDepthLimit, 32

    .text

# ArchSetProtectionKeyRights(Rights = RDI): the block's value, then
# the MSR.
    .global ArchSetProtectionKeyRights
    .type ArchSetProtectionKeyRights, @function
ArchSetProtectionKeyRights:
    movq    %rdi, %gs:ProcessorProtectionKeyRights
    movl    %edi, %eax
    xorl    %edx, %edx
    movl    $MsrProtectionKeyRights, %ecx
    wrmsr
    ret

# QWord ArchProtectionKeyRights: what the running code holds.
    .global ArchProtectionKeyRights
    .type ArchProtectionKeyRights, @function
ArchProtectionKeyRights:
    movq    %gs:ProcessorProtectionKeyRights, %rax
    ret

# Entered by JMP from a thunk with the kernel routine in R11, every
# argument register and the stack as the module's call left them.
    .global ArchKernelCallThunk
    .type ArchKernelCallThunk, @function
ArchKernelCallThunk:
    pushq   %rax
    pushq   %rcx
    pushq   %rdx
    # Stack: RDX, RCX, RAX, the return address (+24).
    movq    %gs:ProcessorRunningThread, %rax
    testq   %rax, %rax
    jz      2f
    addq    ArchThreadKernelCallsOffset(%rip), %rax
    movq    (%rax), %rcx
    cmpq    $KernelCallDepthLimit, %rcx
    jae     2f
    leaq    1(%rcx), %rdx
    movq    %rdx, (%rax)
    shlq    $4, %rcx
    leaq    8(%rax,%rcx), %rax
    movq    24(%rsp), %rdx
    movq    %rdx, (%rax)
    movq    %gs:ProcessorProtectionKeyRights, %rdx
    movq    %rdx, 8(%rax)
    leaq    ArchKernelCallReturn(%rip), %rcx
    movq    %rcx, 24(%rsp)
2:
    # The kernel's rights (all), unless it has them already.
    cmpq    $0, %gs:ProcessorProtectionKeyRights
    je      3f
    movq    $0, %gs:ProcessorProtectionKeyRights
    xorl    %eax, %eax
    xorl    %edx, %edx
    movl    $MsrProtectionKeyRights, %ecx
    wrmsr
3:
    popq    %rdx
    popq    %rcx
    popq    %rax
    jmpq    *%r11

# Where a thunked kernel routine returns: the caller's rights back, then
# to the caller, with RAX and RDX (the results) as the routine left them.
    .global ArchKernelCallReturn
    .type ArchKernelCallReturn, @function
ArchKernelCallReturn:
    # A place for the caller's return address, then RAX, RCX, RDX.
    pushq   %rax
    pushq   %rax
    pushq   %rcx
    pushq   %rdx
    movq    %gs:ProcessorRunningThread, %rax
    addq    ArchThreadKernelCallsOffset(%rip), %rax
    # The entry is read before the depth is lowered: an interrupt
    # handler's own thunked calls (a module's) use the entries above.
    movq    (%rax), %rcx
    decq    %rcx
    movq    %rcx, %rdx
    shlq    $4, %rdx
    pushq   8(%rax,%rdx)
    pushq   16(%rax,%rdx)
    movq    %rcx, (%rax)
    popq    %rax
    popq    %rdx
    # Stack: RDX, RCX, RAX, the place (+24); RAX the rights, RDX the
    # return address.
    movq    %rdx, 24(%rsp)
    cmpq    %gs:ProcessorProtectionKeyRights, %rax
    je      4f
    movq    %rax, %gs:ProcessorProtectionKeyRights
    xorl    %edx, %edx
    movl    $MsrProtectionKeyRights, %ecx
    wrmsr
4:
    popq    %rdx
    popq    %rcx
    popq    %rax
    ret
    .global ArchKernelCallReturnEnd
ArchKernelCallReturnEnd:

    .data
    .global ArchProtectionKeysOn
ArchProtectionKeysOn:
    .byte   0
    .balign 8
    .global ArchThreadKernelCallsOffset
ArchThreadKernelCallsOffset:
    .quad   0
