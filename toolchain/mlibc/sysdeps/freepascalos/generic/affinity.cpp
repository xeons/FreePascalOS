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
// Affinity belongs to a process here, not to each thread: Pid is a
// process id (0: the caller). Linux also takes a thread id; this kernel
// has none of its own per thread, so a thread id is ESRCH rather than
// the whole process changed under that name. A set larger than the
// kernel's gets zeros after the kernel's AbiMaximumProcessors bits; a
// smaller one the first processors only, and EINVAL if that leaves out
// one the process may run on (as Linux, whose set must hold them all).

#include "kernel.hpp"

#include <errno.h>
#include <sched.h>
#include <string.h>

namespace {

constexpr size_t kernel_set_bytes = FPOS_MAXIMUM_PROCESSORS / 8;

int error_for(int e) {
	// The kernel's "no such process" for an id it does not know.
	return e == ENOENT ? ESRCH : e;
}

} // namespace

extern "C" int sched_getaffinity(pid_t pid, size_t cpusetsize, cpu_set_t *mask) {
	unsigned char full[kernel_set_bytes];
	if (int e = fpos::call_checked(FPOS_CALL_GET_AFFINITY_SET, (long)pid, full, sizeof(full))) {
		errno = error_for(e);
		return -1;
	}
	if (cpusetsize < sizeof(full)) {
		for (size_t i = cpusetsize; i < sizeof(full); i++) {
			if (full[i]) {
				errno = EINVAL;
				return -1;
			}
		}
		memcpy(mask, full, cpusetsize);
	} else {
		memcpy(mask, full, sizeof(full));
		memset(reinterpret_cast<unsigned char *>(mask) + sizeof(full), 0, cpusetsize - sizeof(full));
	}
	return 0;
}

extern "C" int sched_setaffinity(pid_t pid, size_t cpusetsize, const cpu_set_t *mask) {
	unsigned char full[kernel_set_bytes];
	memset(full, 0, sizeof(full));
	memcpy(full, mask, cpusetsize < sizeof(full) ? cpusetsize : sizeof(full));
	if (int e = fpos::call_checked(FPOS_CALL_SET_AFFINITY_SET, (long)pid, full, sizeof(full))) {
		errno = error_for(e);
		return -1;
	}
	return 0;
}
