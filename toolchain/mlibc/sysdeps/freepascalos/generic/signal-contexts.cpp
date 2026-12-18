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

// Signal handlers' contexts in the layout Linux gives them (mlibc's
// <ucontext.h> is Linux's): on x86-64 the general registers in
// uc_mcontext.gregs at the REG_* indices and the FXSAVE image in
// __fpregs_mem, which uc_mcontext.fpregs points at; on AArch64 regs, sp,
// pc and pstate, and in __reserved an fpsimd_context record (FPSR, FPCR,
// V0-V31) and, for an exception, an esr_context, closed by an empty
// record.

#include "signal-contexts.hpp"

#include <string.h>

// mlibc names the trap codes for x86-64 only; the value is the same.
#ifndef TRAP_BRKPT
#define TRAP_BRKPT 1
#endif

namespace fpos {

#if defined(__x86_64__)

namespace {

constexpr uint64_t user_code_selector = 0x33;
constexpr uint64_t vector_page_fault = 14;
constexpr uint64_t page_fault_present = 1;

} // namespace

void make_signal_context(ucontext_t *context, const struct fpos_context &registers,
		uint64_t floating_point_state, uint64_t previous_mask, uint64_t trap_number,
		uint64_t trap_error_code, uint64_t fault_address) {
	memset(context, 0, sizeof(*context));
	auto gregs = context->uc_mcontext.gregs;
	gregs[REG_R8] = registers.r8;
	gregs[REG_R9] = registers.r9;
	gregs[REG_R10] = registers.r10;
	gregs[REG_R11] = registers.r11;
	gregs[REG_R12] = registers.r12;
	gregs[REG_R13] = registers.r13;
	gregs[REG_R14] = registers.r14;
	gregs[REG_R15] = registers.r15;
	gregs[REG_RDI] = registers.rdi;
	gregs[REG_RSI] = registers.rsi;
	gregs[REG_RBP] = registers.rbp;
	gregs[REG_RBX] = registers.rbx;
	gregs[REG_RDX] = registers.rdx;
	gregs[REG_RAX] = registers.rax;
	gregs[REG_RCX] = registers.rcx;
	gregs[REG_RSP] = registers.rsp;
	gregs[REG_RIP] = registers.rip;
	gregs[REG_EFL] = registers.rflags;
	gregs[REG_CSGSFS] = user_code_selector;
	gregs[REG_ERR] = trap_error_code;
	gregs[REG_TRAPNO] = trap_number;
	gregs[REG_OLDMASK] = previous_mask;
	gregs[REG_CR2] = trap_number == vector_page_fault ? fault_address : 0;
	context->uc_sigmask.__sig[0] = previous_mask;
	if (floating_point_state) {
		memcpy(&context->__fpregs_mem, reinterpret_cast<const void *>(floating_point_state),
			sizeof(context->__fpregs_mem));
		context->uc_mcontext.fpregs = &context->__fpregs_mem;
	}
}

void take_signal_context(const ucontext_t *context, struct fpos_context *registers,
		uint64_t floating_point_state) {
	auto gregs = context->uc_mcontext.gregs;
	registers->r8 = gregs[REG_R8];
	registers->r9 = gregs[REG_R9];
	registers->r10 = gregs[REG_R10];
	registers->r11 = gregs[REG_R11];
	registers->r12 = gregs[REG_R12];
	registers->r13 = gregs[REG_R13];
	registers->r14 = gregs[REG_R14];
	registers->r15 = gregs[REG_R15];
	registers->rdi = gregs[REG_RDI];
	registers->rsi = gregs[REG_RSI];
	registers->rbp = gregs[REG_RBP];
	registers->rbx = gregs[REG_RBX];
	registers->rdx = gregs[REG_RDX];
	registers->rax = gregs[REG_RAX];
	registers->rcx = gregs[REG_RCX];
	registers->rsp = gregs[REG_RSP];
	registers->rip = gregs[REG_RIP];
	registers->rflags = gregs[REG_EFL];
	if (floating_point_state && context->uc_mcontext.fpregs)
		memcpy(reinterpret_cast<void *>(floating_point_state), context->uc_mcontext.fpregs,
			sizeof(context->__fpregs_mem));
}

namespace {

// The unmasked floating point exceptions raised (bits 0-5: invalid,
// denormal, divide by zero, overflow, underflow, precision), from x87's
// status and control words or MXCSR.
int floating_point_code(unsigned raised) {
	if (raised & 0x01)
		return FPE_FLTINV;
	if (raised & 0x04)
		return FPE_FLTDIV;
	if (raised & 0x08)
		return FPE_FLTOVF;
	if (raised & 0x12)
		return FPE_FLTUND;
	if (raised & 0x20)
		return FPE_FLTRES;
	return 0;
}

int floating_point_code_of(const struct fpos_exception_record &record) {
	if (!record.floating_point_state)
		return 0;
	auto image = reinterpret_cast<const struct _fpstate *>(record.floating_point_state);
	if (record.code == FPOS_EXCEPTION_SIMD_FLOATING_POINT)
		return floating_point_code(image->mxcsr & ~(image->mxcsr >> 7) & 0x3F);
	return floating_point_code(image->swd & ~image->cwd & 0x3F);
}

int access_code_of(const struct fpos_exception_record &record) {
	switch (record.trap_number) {
		case vector_page_fault:
			return (record.trap_error_code & page_fault_present) ? SEGV_ACCERR : SEGV_MAPERR;
		case 0:
			// Raised by the kernel itself (a stack overflow in a call).
			return SEGV_MAPERR;
		default:
			// A general protection fault (an address outside the user
			// half, a bad segment): Linux's SI_KERNEL, no address.
			return SI_KERNEL;
	}
}

} // namespace

#elif defined(__aarch64__)

namespace {

constexpr size_t vector_bytes = 512;
constexpr size_t control_offset = 512;
constexpr size_t status_offset = 520;

struct fpsimd_context *fpsimd_record(ucontext_t *context) {
	return reinterpret_cast<struct fpsimd_context *>(context->uc_mcontext.__reserved);
}

} // namespace

void make_signal_context(ucontext_t *context, const struct fpos_context &registers,
		uint64_t floating_point_state, uint64_t previous_mask, uint64_t trap_number,
		uint64_t trap_error_code, uint64_t fault_address) {
	memset(context, 0, sizeof(*context));
	auto &machine = context->uc_mcontext;
	for (int i = 0; i < 31; i++)
		machine.regs[i] = registers.x[i];
	machine.sp = registers.sp;
	machine.pc = registers.pc;
	machine.pstate = registers.pstate;
	machine.fault_address = fault_address;
	context->uc_sigmask.__sig[0] = previous_mask;
	auto place = machine.__reserved;
	if (floating_point_state) {
		auto image = reinterpret_cast<const uint8_t *>(floating_point_state);
		auto record = reinterpret_cast<struct fpsimd_context *>(place);
		record->head.magic = FPSIMD_MAGIC;
		record->head.size = sizeof(*record);
		memcpy(record->vregs, image, vector_bytes);
		record->fpcr = (uint32_t)*reinterpret_cast<const uint64_t *>(image + control_offset);
		record->fpsr = (uint32_t)*reinterpret_cast<const uint64_t *>(image + status_offset);
		place += sizeof(*record);
	}
	if (trap_number) {
		auto record = reinterpret_cast<struct esr_context *>(place);
		record->head.magic = ESR_MAGIC;
		record->head.size = sizeof(*record);
		record->esr = trap_error_code;
		place += sizeof(*record);
	}
	// The empty record that ends the list is already zero.
}

void take_signal_context(const ucontext_t *context, struct fpos_context *registers,
		uint64_t floating_point_state) {
	auto &machine = context->uc_mcontext;
	for (int i = 0; i < 31; i++)
		registers->x[i] = machine.regs[i];
	registers->sp = machine.sp;
	registers->pc = machine.pc;
	registers->pstate = machine.pstate;
	if (!floating_point_state)
		return;
	auto record = fpsimd_record(const_cast<ucontext_t *>(context));
	if (record->head.magic != FPSIMD_MAGIC)
		return;
	auto image = reinterpret_cast<uint8_t *>(floating_point_state);
	memcpy(image, record->vregs, vector_bytes);
	*reinterpret_cast<uint64_t *>(image + control_offset) = record->fpcr;
	*reinterpret_cast<uint64_t *>(image + status_offset) = record->fpsr;
}

namespace {

constexpr uint64_t class_floating_point = 0x2C;

int floating_point_code_of(const struct fpos_exception_record &record) {
	if (record.trap_number != class_floating_point)
		return 0;
	// ISS: IOF, DZF, OFF, UFF, IXF, IDF (bit 7).
	uint64_t iss = record.trap_error_code;
	if (iss & 0x01)
		return FPE_FLTINV;
	if (iss & 0x02)
		return FPE_FLTDIV;
	if (iss & 0x04)
		return FPE_FLTOVF;
	if (iss & 0x08)
		return FPE_FLTUND;
	if (iss & 0x10)
		return FPE_FLTRES;
	if (iss & 0x80)
		return FPE_FLTINV;
	return 0;
}

int access_code_of(const struct fpos_exception_record &record) {
	if (!record.trap_number)
		return SEGV_MAPERR;
	// The fault status code of a data or instruction abort: translation
	// faults (no page) are 0b0001xx, access flag and permission faults
	// 0b0010xx and 0b0011xx.
	uint64_t status = record.trap_error_code & 0x3F;
	if ((status & 0x3C) == 0x08 || (status & 0x3C) == 0x0C)
		return SEGV_ACCERR;
	return SEGV_MAPERR;
}

} // namespace

#endif

int fault_code_of(const struct fpos_exception_record &record, int signal) {
	switch (signal) {
		case SIGSEGV:
			if (record.code == FPOS_EXCEPTION_GUARD_PAGE)
				return SEGV_ACCERR;
			return access_code_of(record);
		case SIGBUS:
			return BUS_ADRALN;
		case SIGILL:
			return record.code == FPOS_EXCEPTION_PRIVILEGED_OPERATION ? ILL_PRVOPC : ILL_ILLOPC;
		case SIGTRAP:
			return TRAP_BRKPT;
		case SIGFPE:
			if (record.code == FPOS_EXCEPTION_INTEGER_DIVIDE)
				return FPE_INTDIV;
			if (record.code == FPOS_EXCEPTION_INTEGER_OVERFLOW)
				return FPE_INTOVF;
			if (int code = floating_point_code_of(record))
				return code;
			return FPE_FLTINV;
		default:
			return SI_KERNEL;
	}
}

} // namespace fpos
