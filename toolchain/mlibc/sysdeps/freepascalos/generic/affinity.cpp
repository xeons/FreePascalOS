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

// Processor sets: sched_getaffinity and sched_setaffinity over the
// kernel's process affinity (CallGetAffinitySet, CallSetAffinitySet),
// defined here as mlibc keeps them in the linux option (sched.h declares
// them for the bsd option too: toolchain/patches/mlibc/0009-*; the
// CPU_* helpers are mlibc's options/linux/generic/cpuset.cpp).
//
// As on Linux, Pid is a thread or a process: 0 is the calling thread, a
// thread id of the calling process that thread alone (the kernel keeps
// a set per thread: CallGetThreadAffinitySet), the id of a process the
// whole process (all its threads; CallGetAffinitySet). A set larger
// than the kernel's gets zeros after the kernel's AbiMaximumProcessors
// bits; a smaller one the first processors only, and EINVAL if that
// leaves out one it may run on (Linux's set must hold them all).
// pthread_getaffinity_np, pthread_setaffinity_np and sched_getcpu are
// here too (mlibc keeps them in the linux option).

#include "kernel.hpp"

#include <errno.h>
#include <sched.h>
#include <string.h>
#include <pthread.h>
#include <mlibc/tcb.hpp>

namespace {

constexpr size_t kernel_set_bytes = FPOS_MAXIMUM_PROCESSORS / 8;

int error_for(int e) {
	// The kernel's "no such process" for an id it does not know.
	return e == ENOENT ? ESRCH : e;
}

// The set of Pid (see above) into Full.
int read_set(pid_t pid, unsigned char *full) {
	if (pid == 0)
		return fpos::call_checked(FPOS_CALL_GET_THREAD_AFFINITY_SET, 0, full, kernel_set_bytes);
	int e = fpos::call_checked(FPOS_CALL_GET_THREAD_AFFINITY_SET, (long)pid, full, kernel_set_bytes);
	if (e != ESRCH)
		return e;
	return error_for(fpos::call_checked(FPOS_CALL_GET_AFFINITY_SET, (long)pid, full, kernel_set_bytes));
}

int write_set(pid_t pid, const unsigned char *full) {
	if (pid == 0)
		return fpos::call_checked(FPOS_CALL_SET_THREAD_AFFINITY_SET, 0, full, kernel_set_bytes);
	int e = fpos::call_checked(FPOS_CALL_SET_THREAD_AFFINITY_SET, (long)pid, full, kernel_set_bytes);
	if (e != ESRCH)
		return e;
	return error_for(fpos::call_checked(FPOS_CALL_SET_AFFINITY_SET, (long)pid, full, kernel_set_bytes));
}

int get_affinity(pid_t pid, size_t cpusetsize, cpu_set_t *mask) {
	unsigned char full[kernel_set_bytes];
	if (int e = read_set(pid, full))
		return e;
	if (cpusetsize < sizeof(full)) {
		for (size_t i = cpusetsize; i < sizeof(full); i++) {
			if (full[i])
				return EINVAL;
		}
		memcpy(mask, full, cpusetsize);
	} else {
		memcpy(mask, full, sizeof(full));
		memset(reinterpret_cast<unsigned char *>(mask) + sizeof(full), 0, cpusetsize - sizeof(full));
	}
	return 0;
}

int set_affinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask) {
	unsigned char full[kernel_set_bytes];
	memset(full, 0, sizeof(full));
	memcpy(full, mask, cpusetsize < sizeof(full) ? cpusetsize : sizeof(full));
	return write_set(pid, full);
}

} // namespace

extern "C" int sched_getaffinity(pid_t pid, size_t cpusetsize, cpu_set_t *mask) {
	if (int e = get_affinity(pid, cpusetsize, mask)) {
		errno = e;
		return -1;
	}
	return 0;
}

extern "C" int sched_setaffinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask) {
	if (int e = set_affinity(pid, cpusetsize, mask)) {
		errno = e;
		return -1;
	}
	return 0;
}

extern "C" int pthread_getaffinity_np(pthread_t thread, size_t cpusetsize, cpu_set_t *mask) {
	return get_affinity(reinterpret_cast<Tcb *>(thread)->tid, cpusetsize, mask);
}

extern "C" int pthread_setaffinity_np(pthread_t thread, size_t cpusetsize, const cpu_set_t *mask) {
	return set_affinity(reinterpret_cast<Tcb *>(thread)->tid, cpusetsize, mask);
}

extern "C" int sched_getcpu(void) {
	return (int)fpos::call(FPOS_CALL_GET_CURRENT_PROCESSOR);
}
