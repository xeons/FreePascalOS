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

// The ucontext_t a signal handler gets (SA_SIGINFO's third argument),
// made from what the kernel wrote on the stack (the interrupted
// registers and the image of the floating point and vector registers),
// and put back after the handler: a handler may change the context - a
// Java virtual machine moves the program counter to a stub after a
// fault, a debugger's breakpoint handler steps over an instruction - and
// the thread goes on with what the handler left there.

#pragma once

#include <signal.h>
#include <stdint.h>
#include <ucontext.h>

#include <freepascalos/syscall.h>

namespace fpos {

// Fills *context from the kernel's registers and floating point image
// (FPOS_FLOATING_POINT_STATE_SIZE bytes at floating_point_state; none if
// 0), the mask the handler's caller had and, for a processor exception,
// the trap's details and the fault address.
void make_signal_context(ucontext_t *context, const struct fpos_context &registers,
		uint64_t floating_point_state, uint64_t previous_mask, uint64_t trap_number,
		uint64_t trap_error_code, uint64_t fault_address);

// Takes back what the handler may have changed: the registers into
// *registers, the floating point and vector registers into the image.
void take_signal_context(const ucontext_t *context, struct fpos_context *registers,
		uint64_t floating_point_state);

// siginfo_t's si_code for a processor exception that became signal.
int fault_code_of(const struct fpos_exception_record &record, int signal);

} // namespace fpos
