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
# Reading and writing model specific registers that may not exist
# (Kernel.Arch.ModelSpecificAccess), as Linux's rdmsrq_safe and
# wrmsrq_safe: RDMSR and WRMSR raise #GP for a register the processor
# (or a hypervisor) does not have, or a value it refuses. The routines
# push nothing, so a #GP inside one is recovered by continuing at
# ArchModelSpecificFault with the stack pointer still at the return
# address: it returns -1 to their caller. Only a #GP whose instruction
# pointer lies between a routine's start and end label is recovered
# (RecoverFromModelSpecificFault).
#
# ArchClearDividerOnUserReturn is 1 on AMD Zen 1 (Linux's X86_BUG_DIV0):
# the ways back to user mode then divide 0 by 1 first, so a program's
# division by zero cannot see the quotient of the kernel's last division.

    .text

# Int64 ArchReadModelSpecificSafely(Register = EDI, Destination = RSI): 0, or -1
    .global ArchReadModelSpecificSafely
    .global ArchReadModelSpecificSafelyEnd
    .type ArchReadModelSpecificSafely, @function
ArchReadModelSpecificSafely:
    movl    %edi, %ecx
    rdmsr
    shlq    $32, %rdx
    orq     %rdx, %rax
    movq    %rax, (%rsi)
    xorl    %eax, %eax
    ret
ArchReadModelSpecificSafelyEnd:

# Int64 ArchWriteModelSpecificSafely(Register = EDI, Value = RSI): 0, or -1
    .global ArchWriteModelSpecificSafely
    .global ArchWriteModelSpecificSafelyEnd
    .type ArchWriteModelSpecificSafely, @function
ArchWriteModelSpecificSafely:
    movl    %edi, %ecx
    movl    %esi, %eax
    movq    %rsi, %rdx
    shrq    $32, %rdx
    wrmsr
    xorl    %eax, %eax
    ret
ArchWriteModelSpecificSafelyEnd:

# A #GP inside one of the routines continues here.
    .global ArchModelSpecificFault
    .type ArchModelSpecificFault, @function
ArchModelSpecificFault:
    movq    $-1, %rax
    ret

    .data
    .global ArchClearDividerOnUserReturn
ArchClearDividerOnUserReturn:
    .byte   0
