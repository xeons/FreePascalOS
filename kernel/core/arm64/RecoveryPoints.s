// FreePascalOS
// Copyright (C) 2026 Brandon Scott
//
// This program is free software: you can redistribute it and/or modify
// it under the terms of the GNU General Public License as published by
// the Free Software Foundation, either version 3 of the License, or
// (at your option) any later version.
//
// This program is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License
// along with this program.  If not, see <https://www.gnu.org/licenses/>.


//
// Recovery points (Kernel.RecoveryPoints, docs/architecture/driver-
// framework-recovery.md, "Faults in kernel-mode code"): a setjmp for the
// calls into drivers. ArchCallWithRecoveryPoint keeps what AAPCS64 says a
// called routine preserves (X19-X28, the frame pointer X29, the link
// register X30) and the stack pointer (the kernel never uses the
// floating point registers, so D8-D15 are not kept) in the point, then calls
// the routine; a fault the kernel survives is resumed at
// ArchResumeAtRecoveryPoint (the exception's return sends it there with
// the point in X0: a kernel exception's return does not restore SP, so
// the point's is loaded here), which puts them back and returns 0 to the
// caller of ArchCallWithRecoveryPoint as if the routine had returned.
//
// The point's first 104 bytes:
//   0 X19 X20, 16 X21 X22, 32 X23 X24, 48 X25 X26, 64 X27 X28,
//   80 X29 X30, 96 SP

    .text

// QWord ArchCallWithRecoveryPoint(Routine = X0, Argument = X1, Point =
// X2): 1 when the routine returned, 0 when it faulted.
    .global ArchCallWithRecoveryPoint
    .type ArchCallWithRecoveryPoint, %function
ArchCallWithRecoveryPoint:
    stp     x19, x20, [x2, #0]
    stp     x21, x22, [x2, #16]
    stp     x23, x24, [x2, #32]
    stp     x25, x26, [x2, #48]
    stp     x27, x28, [x2, #64]
    stp     x29, x30, [x2, #80]
    mov     x9, sp
    str     x9, [x2, #96]
    // The link register and the point kept across the call.
    stp     x29, x30, [sp, #-16]!
    mov     x29, sp
    str     x2, [sp, #-16]!
    mov     x9, x0
    mov     x0, x1
    blr     x9
    ldr     x2, [sp], #16
    ldp     x29, x30, [sp], #16
    mov     x0, #1
    ret

// ArchResumeAtRecoveryPoint(Point = X0): never returns to its caller.
    .global ArchResumeAtRecoveryPoint
    .type ArchResumeAtRecoveryPoint, %function
ArchResumeAtRecoveryPoint:
    ldp     x19, x20, [x0, #0]
    ldp     x21, x22, [x0, #16]
    ldp     x23, x24, [x0, #32]
    ldp     x25, x26, [x0, #48]
    ldp     x27, x28, [x0, #64]
    ldp     x29, x30, [x0, #80]
    ldr     x9, [x0, #96]
    mov     sp, x9
    mov     x0, #0
    ret

// ArchFaultOnPurpose(Argument = X0): fault injection's deliberate fault
// (driver.inject=...:fault-in=, fault-after=): a write through a null
// pointer. Its addresses count as a driver's for the recovery points.
    .global ArchFaultOnPurpose
    .global ArchFaultOnPurposeEnd
    .type ArchFaultOnPurpose, %function
ArchFaultOnPurpose:
    mov     x9, #0
    mov     w10, #0xdead
    str     w10, [x9]
    ret
ArchFaultOnPurposeEnd:
