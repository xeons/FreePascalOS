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

// membarrier over CallMemoryBarrier (sys/membarrier.h). The kernel
// interrupts the processors in the scope and waits for them, which is
// what both the global and the private expedited commands promise; the
// "sync core" ones too, as an interrupt serializes the processor's
// instruction stream (x86 and AArch64 both).

#include "kernel.hpp"
#include <errno.h>
#include <sys/membarrier.h>

namespace {

constexpr int supported_commands = MEMBARRIER_CMD_GLOBAL | MEMBARRIER_CMD_GLOBAL_EXPEDITED |
	MEMBARRIER_CMD_REGISTER_GLOBAL_EXPEDITED | MEMBARRIER_CMD_PRIVATE_EXPEDITED |
	MEMBARRIER_CMD_REGISTER_PRIVATE_EXPEDITED | MEMBARRIER_CMD_PRIVATE_EXPEDITED_SYNC_CORE |
	MEMBARRIER_CMD_REGISTER_PRIVATE_EXPEDITED_SYNC_CORE;

} // namespace

extern "C" int membarrier(int command, unsigned int flags, int cpu_id) {
	(void)cpu_id;
	if (flags != 0) {
		errno = EINVAL;
		return -1;
	}
	long scope;
	switch (command) {
		case MEMBARRIER_CMD_QUERY:
			return supported_commands;
		case MEMBARRIER_CMD_REGISTER_GLOBAL_EXPEDITED:
		case MEMBARRIER_CMD_REGISTER_PRIVATE_EXPEDITED:
		case MEMBARRIER_CMD_REGISTER_PRIVATE_EXPEDITED_SYNC_CORE:
			return 0;
		case MEMBARRIER_CMD_GLOBAL:
		case MEMBARRIER_CMD_GLOBAL_EXPEDITED:
			scope = FPOS_MEMORY_BARRIER_ALL_PROCESSORS;
			break;
		case MEMBARRIER_CMD_PRIVATE_EXPEDITED:
		case MEMBARRIER_CMD_PRIVATE_EXPEDITED_SYNC_CORE:
			scope = FPOS_MEMORY_BARRIER_PROCESS;
			break;
		default:
			errno = EINVAL;
			return -1;
	}
	if (int e = fpos::call_checked(FPOS_CALL_MEMORY_BARRIER, scope)) {
		errno = e;
		return -1;
	}
	return 0;
}
