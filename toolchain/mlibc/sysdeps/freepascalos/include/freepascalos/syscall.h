/*
 * FreePascalOS
 * Copyright (C) 2026 Brandon Scott
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program.  If not, see <https://www.gnu.org/licenses/>.
 *
 * As an additional permission under section 7 of the GNU General Public
 * License, version 3, this file is covered by the FreePascalOS Platform
 * Linking Exception, version 1.0: independent applications targeting
 * FreePascalOS may link with it under terms of their choice. See the
 * LICENSE.exception file for the exact terms.
 */

/*
 * The FreePascalOS system calls for C. The kernel takes the number in RAX
 * (X8 on AArch64) and up to six arguments in RDI, RSI, RDX, R10, R8, R9
 * (X0-X5) and returns a result in RAX (X0); an error comes back as a
 * negative number whose absolute value is the Linux errno of the same
 * name.
 *
 * The call numbers, flags and records are those of the Pascal include
 * files (shared/Abi.SystemCalls.inc and the files it includes), in
 * <freepascalos/abi.h>, which scripts/make-c-headers.py generates from
 * them when the C library is built (toolchain/build-toolchain.sh).
 */
#ifndef _FREEPASCALOS_SYSCALL_H
#define _FREEPASCALOS_SYSCALL_H

#include <freepascalos/abi.h>

#ifdef __cplusplus
extern "C" {
#endif

/* --- The calls -------------------------------------------------------------- */

#if defined(__x86_64__)

static inline long fpos_syscall6(long number, long a0, long a1, long a2, long a3, long a4, long a5) {
	register long r10 __asm__("r10") = a3;
	register long r8 __asm__("r8") = a4;
	register long r9 __asm__("r9") = a5;
	long result;
	__asm__ volatile("syscall"
		: "=a"(result)
		: "a"(number), "D"(a0), "S"(a1), "d"(a2), "r"(r10), "r"(r8), "r"(r9)
		: "rcx", "r11", "memory");
	return result;
}

#elif defined(__aarch64__)

static inline long fpos_syscall6(long number, long a0, long a1, long a2, long a3, long a4, long a5) {
	register long x8 __asm__("x8") = number;
	register long x0 __asm__("x0") = a0;
	register long x1 __asm__("x1") = a1;
	register long x2 __asm__("x2") = a2;
	register long x3 __asm__("x3") = a3;
	register long x4 __asm__("x4") = a4;
	register long x5 __asm__("x5") = a5;
	__asm__ volatile("svc #0"
		: "+r"(x0)
		: "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5)
		: "memory");
	return x0;
}

#else
#error "FreePascalOS runs on x86-64 and AArch64"
#endif

static inline long fpos_syscall0(long number) {
	return fpos_syscall6(number, 0, 0, 0, 0, 0, 0);
}

static inline long fpos_syscall1(long number, long a0) {
	return fpos_syscall6(number, a0, 0, 0, 0, 0, 0);
}

static inline long fpos_syscall2(long number, long a0, long a1) {
	return fpos_syscall6(number, a0, a1, 0, 0, 0, 0);
}

static inline long fpos_syscall3(long number, long a0, long a1, long a2) {
	return fpos_syscall6(number, a0, a1, a2, 0, 0, 0);
}

static inline long fpos_syscall4(long number, long a0, long a1, long a2, long a3) {
	return fpos_syscall6(number, a0, a1, a2, a3, 0, 0);
}

static inline long fpos_syscall5(long number, long a0, long a1, long a2, long a3, long a4) {
	return fpos_syscall6(number, a0, a1, a2, a3, a4, 0);
}

/* The errno of a result: 0 for success. */
static inline int fpos_error_of(long result) {
	return (result < 0 && result > -4096) ? (int)-result : 0;
}

#ifdef __cplusplus
}
#endif

#endif /* _FREEPASCALOS_SYSCALL_H */
