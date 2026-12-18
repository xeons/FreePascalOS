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
 */

/*
 * A core that crashes: the signal, where (the library and the offset in
 * it, for addr2line on the build machine) and the address it touched,
 * as the result line; for one that aborts, also where in the core the
 * abort came from. Cores that catch faults themselves (fast memory
 * through guard pages) install their handlers later and pass on the
 * faults that are not theirs, which then end here.
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <ucontext.h>
#include <unistd.h>

#include "runner.h"

static uintptr_t fault_pc(const void *context)
{
	const ucontext_t *machine = context;
#if defined(__x86_64__)
	return (uintptr_t)machine->uc_mcontext.gregs[REG_RIP];
#elif defined(__aarch64__)
	return (uintptr_t)machine->uc_mcontext.pc;
#else
	(void)machine;
	return 0;
#endif
}

static uintptr_t stack_pointer(const void *context)
{
	const ucontext_t *machine = context;
#if defined(__x86_64__)
	return (uintptr_t)machine->uc_mcontext.gregs[REG_RSP];
#elif defined(__aarch64__)
	return (uintptr_t)machine->uc_mcontext.sp;
#else
	(void)machine;
	return 0;
#endif
}

/* A core that aborts stops in the C library: the words on the stack
   that point into a core (most of them return addresses, the callers)
   tell where it gave up. Cores are built without frame pointers, so
   this is a look at the stack rather than a backtrace. */
static void report_core_addresses_on_stack(uintptr_t stack)
{
	if (!stack)
		return;
	const uintptr_t *word = (const uintptr_t *)stack;
	unsigned shown = 0;
	for (unsigned index = 0; index < 2048 && shown < 8; index++) {
		Dl_info where;
		memset(&where, 0, sizeof(where));
		if (!dladdr((void *)word[index], &where) || !where.dli_fname || !strstr(where.dli_fname, "_libretro."))
			continue;
		printf("libretro-run: on the stack: %s+%#lx%s%s\n", where.dli_fname,
			(unsigned long)(word[index] - (uintptr_t)where.dli_fbase), where.dli_sname ? " in " : "",
			where.dli_sname ? where.dli_sname : "");
		shown++;
	}
}

static void crashed(int signal_number, siginfo_t *information, void *context)
{
	uintptr_t pc = fault_pc(context);
	Dl_info where;
	memset(&where, 0, sizeof(where));
	char place[512];
	if (pc && dladdr((void *)pc, &where) && where.dli_fname)
		snprintf(place, sizeof(place), "%s+%#lx%s%s", where.dli_fname,
			(unsigned long)(pc - (uintptr_t)where.dli_fbase), where.dli_sname ? " in " : "",
			where.dli_sname ? where.dli_sname : "");
	else
		snprintf(place, sizeof(place), "%#lx", (unsigned long)pc);
	fflush(stdout);
	if (signal_number == SIGABRT)
		report_core_addresses_on_stack(stack_pointer(context));
	printf("libretro-run: result: failed: %s at %s (address %p)\n", strsignal(signal_number), place,
		information->si_addr);
	fflush(stdout);
	_exit(1);
}

void crash_reports_install(void)
{
	struct sigaction action;
	memset(&action, 0, sizeof(action));
	action.sa_sigaction = crashed;
	action.sa_flags = SA_SIGINFO | SA_RESETHAND;
	sigemptyset(&action.sa_mask);
	sigaction(SIGSEGV, &action, NULL);
	sigaction(SIGBUS, &action, NULL);
	sigaction(SIGILL, &action, NULL);
	sigaction(SIGFPE, &action, NULL);
	sigaction(SIGABRT, &action, NULL);
}
