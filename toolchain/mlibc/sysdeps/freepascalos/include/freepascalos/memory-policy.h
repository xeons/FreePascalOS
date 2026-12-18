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
 * The process's memory policy (FPOS_CALL_SET_MEMORY_POLICY) for compilers
 * that run inside a program - a JIT, an emulator's recompiler. Without
 * asking, a process's memory is never writable and executable at once,
 * and anonymous memory never becomes executable:
 *
 *   fpos_allow_dynamic_code()   code may be written into read-write pages
 *                               and those made read-execute (mprotect)
 *   fpos_allow_writable_code()  memory may also be writable and executable
 *                               at once (mmap or mprotect with PROT_WRITE |
 *                               PROT_EXEC), for code patched while it runs
 *
 * Each adds to the policy the process has (it is not inherited by
 * children) and returns 0, or a negative errno.
 */
#ifndef _FREEPASCALOS_MEMORY_POLICY_H
#define _FREEPASCALOS_MEMORY_POLICY_H

#include <freepascalos/syscall.h>

#ifdef __cplusplus
extern "C" {
#endif

static inline long fpos_add_memory_policy(long flags) {
	long previous = fpos_syscall1(FPOS_CALL_SET_MEMORY_POLICY, flags);
	if (previous < 0)
		return previous;
	if ((previous | flags) != flags) {
		long result = fpos_syscall1(FPOS_CALL_SET_MEMORY_POLICY, previous | flags);
		if (result < 0)
			return result;
	}
	return 0;
}

static inline long fpos_allow_dynamic_code(void) {
	return fpos_add_memory_policy(FPOS_MEMORY_POLICY_ALLOW_DYNAMIC_CODE);
}

static inline long fpos_allow_writable_code(void) {
	return fpos_add_memory_policy(FPOS_MEMORY_POLICY_ALLOW_WRITABLE_CODE);
}

#ifdef __cplusplus
}
#endif

#endif
