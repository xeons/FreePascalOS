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
# Recovery points (Kernel.RecoveryPoints, docs/architecture/driver-
# framework-recovery.md, "Faults in kernel-mode code"): a setjmp for the
# calls into drivers. ArchCallWithRecoveryPoint keeps what the System V
# ABI says a called routine preserves (RBX, RBP, R12-R15), the stack
# pointer its caller returns with and the return address in the point,
# then calls the routine; a fault the kernel survives is resumed at
# ArchResumeAtRecoveryPoint (the exception's return sends it there with
# the point in RDI), which puts them back and returns 0 to the caller of
# ArchCallWithRecoveryPoint as if the routine had returned.
#
# The point's first 64 bytes:
#   0 RBX, 8 RBP, 16 R12, 24 R13, 32 R14, 40 R15, 48 RSP, 56 return address

    .text

# QWord ArchCallWithRecoveryPoint(Routine = RDI, Argument = RSI, Point =
# RDX): 1 when the routine returned, 0 when it faulted.
    .global ArchCallWithRecoveryPoint
    .type ArchCallWithRecoveryPoint, @function
ArchCallWithRecoveryPoint:
    movq    %rbx, 0(%rdx)
    movq    %rbp, 8(%rdx)
    movq    %r12, 16(%rdx)
    movq    %r13, 24(%rdx)
    movq    %r14, 32(%rdx)
    movq    %r15, 40(%rdx)
    leaq    8(%rsp), %rax
    movq    %rax, 48(%rdx)
    movq    (%rsp), %rax
    movq    %rax, 56(%rdx)
    movq    %rdi, %rax
    movq    %rsi, %rdi
    # Kept across the call; the stack 16-byte aligned for it.
    pushq   %rdx
    callq   *%rax
    popq    %rdx
    movl    $1, %eax
    ret

# ArchResumeAtRecoveryPoint(Point = RDI): never returns to its caller.
    .global ArchResumeAtRecoveryPoint
    .type ArchResumeAtRecoveryPoint, @function
ArchResumeAtRecoveryPoint:
    movq    0(%rdi), %rbx
    movq    8(%rdi), %rbp
    movq    16(%rdi), %r12
    movq    24(%rdi), %r13
    movq    32(%rdi), %r14
    movq    40(%rdi), %r15
    movq    48(%rdi), %rsp
    cld
    xorl    %eax, %eax
    jmpq    *56(%rdi)


# ArchFaultOnPurpose(Argument = RDI): fault injection's deliberate fault
# (driver.inject=...:fault-in=, fault-after=): a write through a null
# pointer. Its addresses count as a driver's for the recovery points.
    .global ArchFaultOnPurpose
    .global ArchFaultOnPurposeEnd
    .type ArchFaultOnPurpose, @function
ArchFaultOnPurpose:
    xorl    %eax, %eax
    movl    $0xdead, (%rax)
    ret
ArchFaultOnPurposeEnd:
