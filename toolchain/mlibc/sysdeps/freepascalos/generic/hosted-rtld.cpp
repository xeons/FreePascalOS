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

// ld.so hosted by the kernel's loader.
//
// A Pascal program's libraries are loaded by the kernel
// (Processes.ImageLoader), which is its dynamic linker; the Pascal
// runtime (libsystem) runs their initializers and makes their dynamic
// thread-local storage. When such a program loads a C library, the
// library's needs bring libc.so from /usr/lib, and libc.so's bring
// ld.so: the kernel maps and relocates ld.so like any library (it
// needs nothing and has only relative relocations) and the runtime
// calls its initializer - start_hosting below - while interpreterMain,
// which sets ld.so up when it starts a C program, never runs. From then
// on the rtld entry points libc.so calls (patched in main.cpp, see
// include/mlibc/hosted-rtld.hpp) come here and are answered over the
// kernel and the Pascal runtime:
//
//   __dlapi_entrystack   the program's initial stack (argc, argv, the
//                        environment, the auxiliary vector), from the
//                        arguments the runtime gives initializers: libc
//                        takes environ, the clock page and getauxval
//                        from it
//   __dlapi_open         dlopen: the runtime's own LoadLibrary
//                        (__fpos_load_library in libsystem: its lock,
//                        initializers and finalizers)
//   __dlapi_resolve      dlsym: CallFindSymbol (RTLD_DEFAULT: every
//                        module in load order)
//   __dlapi_reverse      dladdr: the module from CallGetModuleDetails,
//                        the symbol from its dynamic symbol table
//   __dlapi_iterate_phdr dl_iterate_phdr, _dl_find_object: every module's
//   __dlapi_find_object  program headers (C++ exceptions unwind with them)
//   __dlapi_get_tls      libsystem's __tls_get_addr (module ids are the
//                        kernel's)
//   __rtld_allocateTcb   pthread_create: a thread data region from the
//                        kernel (CallCreateThreadStorage), laid out as
//                        every thread of the program is, so the new
//                        thread has the program's static TLS and the
//                        Pascal runtime can run on it too
//   __dlapi_exit         nothing: the runtime runs the finalizers
//
// Every thread of a Pascal program already has a thread control block
// with mlibc's layout (the kernel makes it, Abi.SystemCalls ThreadBlock*,
// checked below), so libc.so works on the threads the program made.

#include "kernel.hpp"

#include <elf.h>
#include <errno.h>
#include <string.h>
#include <bits/ensure.h>
#include <frg/allocation.hpp>
#include <mlibc/allocator.hpp>
#include <mlibc/hosted-rtld.hpp>
#include <mlibc/thread.hpp>

// main.cpp's: what __dlapi_entrystack and __dlapi_error return.
extern uintptr_t *entryStack;
extern const char *lastError;

namespace fpos::hosted {

namespace {

// The Pascal runtime's words lie in the two words mlibc's dynamic linker
// keeps in the Tcb, and the kernel stores the thread id where mlibc
// keeps it.
#if defined(__x86_64__)
constexpr ptrdiff_t tcb_offset_from_thread_pointer = 0;
static_assert(sizeof(Tcb) <= FPOS_THREAD_BLOCK_SIZE);
#elif defined(__aarch64__)
constexpr ptrdiff_t tcb_offset_from_thread_pointer = 16 - static_cast<ptrdiff_t>(sizeof(Tcb));
static_assert(sizeof(Tcb) - 16 <= FPOS_THREAD_BLOCK_BELOW_SIZE);
#endif
static_assert(tcb_offset_from_thread_pointer + static_cast<ptrdiff_t>(offsetof(Tcb, dtvSize))
	== FPOS_THREAD_BLOCK_RUNTIME_OFFSET);
static_assert(tcb_offset_from_thread_pointer + static_cast<ptrdiff_t>(offsetof(Tcb, dtvPointers))
	== FPOS_THREAD_BLOCK_DYNAMIC_VECTOR_OFFSET);
static_assert(tcb_offset_from_thread_pointer + static_cast<ptrdiff_t>(offsetof(Tcb, tid))
	== FPOS_THREAD_BLOCK_ID_OFFSET);

bool hosted = false;

using initializer_function = void (*)(int, char **, char **);
using load_library_function = long (*)(const char *);
using tls_address_function = void *(*)(__abi_tls_entry *);

// Handles given to C are module handles plus one: module 0 (the
// program) must not be RTLD_DEFAULT (null).
void *handle_of(long module) {
	return reinterpret_cast<void *>(module + 1);
}

long module_of(void *handle) {
	return reinterpret_cast<long>(handle) - 1;
}

bool module_details(long module, struct fpos_module_details *details) {
	return call(FPOS_CALL_GET_MODULE_DETAILS, module, details) >= 0;
}

// A symbol of a module and the modules it needs, 0 if none has it.
uintptr_t find_symbol(long module, const char *name) {
	long result = call(FPOS_CALL_FIND_SYMBOL, module, name);
	return result > 0 ? static_cast<uintptr_t>(result) : 0;
}

// A symbol of the Pascal runtime (libsystem, which the program needs).
uintptr_t runtime_symbol(const char *name) {
	return find_symbol(0, name);
}

// The module an address lies in, -1 if none.
long module_containing(uintptr_t address, struct fpos_module_details *details) {
	for (long module = 0; module_details(module, details); module++) {
		if (address >= details->image_start && address < details->image_end)
			return module;
	}
	return -1;
}

// Module names for dl_iterate_phdr and dladdr, which hand out pointers
// that must stay valid: modules are never unloaded, so a module's name
// never changes.
constexpr long name_slots = 64;
char module_names[name_slots][FPOS_MODULE_NAME_CAPACITY];

const char *lasting_name(long module, const struct fpos_module_details &details) {
	if (module < 0 || module >= name_slots)
		return "";
	if (!module_names[module][0])
		memcpy(module_names[module], details.name, FPOS_MODULE_NAME_CAPACITY);
	module_names[module][FPOS_MODULE_NAME_CAPACITY - 1] = 0;
	return module_names[module];
}

const ElfW(Phdr) *find_segment(const struct fpos_module_details &details, ElfW(Word) type) {
	auto headers = reinterpret_cast<const ElfW(Phdr) *>(details.program_header_address);
	for (uint64_t i = 0; i < details.program_header_count; i++) {
		if (headers[i].p_type == type)
			return &headers[i];
	}
	return nullptr;
}

// The argument count, arguments and environment initializers are
// called with.
void entry_arguments(int *count, char ***arguments, char ***environment) {
	*count = static_cast<int>(entryStack[0]);
	*arguments = reinterpret_cast<char **>(entryStack + 1);
	*environment = *arguments + *count + 1;
}

// A library loaded without the runtime (a program whose runtime does
// not export __fpos_load_library): its initializers run here; its
// finalizers are not run.
long load_without_runtime(const char *file) {
	long module = call(FPOS_CALL_LOAD_LIBRARY, file);
	if (module < 0)
		return module;
	constexpr uint64_t batch = 64;
	uint64_t initializers[batch];
	uint64_t finalizers[batch];
	struct fpos_module_initializers lists;
	memset(&lists, 0, sizeof(lists));
	lists.initializers = reinterpret_cast<uint64_t>(initializers);
	lists.initializer_capacity = batch;
	lists.finalizers = reinterpret_cast<uint64_t>(finalizers);
	lists.finalizer_capacity = batch;
	if (call(FPOS_CALL_TAKE_MODULE_INITIALIZERS, module, &lists) < 0)
		return module;
	int count;
	char **arguments;
	char **environment;
	entry_arguments(&count, &arguments, &environment);
	for (uint64_t i = 0; i < lists.initializer_count; i++)
		reinterpret_cast<initializer_function>(initializers[i])(count, arguments, environment);
	return module;
}

// ld.so has no C library: the little string work it needs.
const char *file_name_of(const char *path) {
	const char *name = path;
	for (const char *p = path; *p; p++) {
		if (*p == '/')
			name = p + 1;
	}
	return name;
}

bool same_text(const char *first, const char *second) {
	while (*first && *first == *second) {
		first++;
		second++;
	}
	return *first == *second;
}

// A loaded module whose file is called like the end of File, -1 if
// none (RTLD_NOLOAD).
long loaded_module_named(const char *file) {
	const char *name = file_name_of(file);
	struct fpos_module_details details;
	for (long module = 0; module_details(module, &details); module++) {
		details.name[FPOS_MODULE_NAME_CAPACITY - 1] = 0;
		if (same_text(details.name, name))
			return module;
	}
	return -1;
}

// The dynamic symbol of a module that holds Address best: the one it
// lies in, else the nearest below it. The dynamic section's pointers
// are link addresses (the kernel does not change them).
bool nearest_symbol(const struct fpos_module_details &details, uintptr_t address,
		const char **name, uintptr_t *symbol_address) {
	const ElfW(Phdr) *dynamic_segment = find_segment(details, PT_DYNAMIC);
	if (!dynamic_segment)
		return false;
	auto dynamic = reinterpret_cast<const ElfW(Dyn) *>(details.base + dynamic_segment->p_vaddr);
	const ElfW(Sym) *symbols = nullptr;
	const char *strings = nullptr;
	const ElfW(Word) *hash = nullptr;
	for (; dynamic->d_tag != DT_NULL; dynamic++) {
		if (dynamic->d_tag == DT_SYMTAB)
			symbols = reinterpret_cast<const ElfW(Sym) *>(details.base + dynamic->d_un.d_ptr);
		else if (dynamic->d_tag == DT_STRTAB)
			strings = reinterpret_cast<const char *>(details.base + dynamic->d_un.d_ptr);
		else if (dynamic->d_tag == DT_HASH)
			hash = reinterpret_cast<const ElfW(Word) *>(details.base + dynamic->d_un.d_ptr);
	}
	// The SysV hash table's second word is the number of symbols.
	if (!symbols || !strings || !hash)
		return false;
	const ElfW(Sym) *best = nullptr;
	uintptr_t best_start = 0;
	for (ElfW(Word) i = 1; i < hash[1]; i++) {
		const ElfW(Sym) &symbol = symbols[i];
		unsigned type = ELF64_ST_TYPE(symbol.st_info);
		if (symbol.st_shndx == SHN_UNDEF || (type != STT_FUNC && type != STT_OBJECT))
			continue;
		uintptr_t start = details.base + symbol.st_value;
		if (start > address)
			continue;
		if (address < start + symbol.st_size) {
			best = &symbol;
			best_start = start;
			break;
		}
		if (!best || start > best_start) {
			best = &symbol;
			best_start = start;
		}
	}
	if (!best)
		return false;
	*name = strings + best->st_name;
	*symbol_address = best_start;
	return true;
}

} // namespace

// The runtime calls ld.so's initializers with the program's arguments.
// When ld.so starts a C program, interpreterMain has set entryStack by
// the time it calls them (without arguments): nothing to do then.
[[gnu::constructor]] void start_hosting(int count, char **arguments, char **environment) {
	(void)environment;
	if (entryStack)
		return;
	auto stack = reinterpret_cast<uintptr_t *>(arguments) - 1;
	if (!arguments || stack[0] != static_cast<uintptr_t>(count))
		return;
	entryStack = stack;
	hosted = true;
}

bool active() {
	return hosted;
}

void *get_tls(__abi_tls_entry *entry) {
	static tls_address_function runtime_tls_address = nullptr;
	if (!runtime_tls_address)
		runtime_tls_address = reinterpret_cast<tls_address_function>(runtime_symbol("__tls_get_addr"));
	__ensure(runtime_tls_address);
	return runtime_tls_address(entry);
}

void exit() {
}

void *open(const char *file, int flags, void *return_address) {
	(void)return_address;
	if (!file)
		return handle_of(0);
	long module;
	if (flags & RTLD_NOLOAD) {
		module = loaded_module_named(file);
		if (module < 0) {
			lastError = "Library is not loaded";
			return nullptr;
		}
		return handle_of(module);
	}
	auto load_library = reinterpret_cast<load_library_function>(runtime_symbol("__fpos_load_library"));
	module = load_library ? load_library(file) : load_without_runtime(file);
	if (module < 0) {
		lastError = error_of(module) == ENOENT ? "Cannot locate requested DSO" : "Cannot load requested DSO";
		return nullptr;
	}
	return handle_of(module);
}

void *resolve(void *handle, const char *name, void *return_address) {
	uintptr_t address = 0;
	struct fpos_module_details details;
	if (handle == RTLD_DEFAULT) {
		for (long module = 0; !address && module_details(module, &details); module++)
			address = find_symbol(module, name);
	} else if (handle == RTLD_NEXT) {
		long caller = module_containing(reinterpret_cast<uintptr_t>(return_address), &details);
		for (long module = caller + 1; caller >= 0 && !address && module_details(module, &details); module++)
			address = find_symbol(module, name);
	} else {
		address = find_symbol(module_of(handle), name);
	}
	if (!address) {
		lastError = "Cannot resolve symbol";
		return nullptr;
	}
	return reinterpret_cast<void *>(address);
}

void *link_map(void *handle) {
	(void)handle;
	lastError = "dlinfo is not available in programs the kernel's loader hosts";
	return nullptr;
}

int reverse(const void *address, __dlapi_symbol *info) {
	struct fpos_module_details details;
	long module = module_containing(reinterpret_cast<uintptr_t>(address), &details);
	if (module < 0)
		return -1;
	info->file = lasting_name(module, details);
	info->base = reinterpret_cast<void *>(details.base);
	info->symbol = nullptr;
	info->address = nullptr;
	info->elf_symbol = nullptr;
	info->link_map = nullptr;
	const char *name;
	uintptr_t symbol_address;
	if (nearest_symbol(details, reinterpret_cast<uintptr_t>(address), &name, &symbol_address)) {
		info->symbol = name;
		info->address = reinterpret_cast<void *>(symbol_address);
	}
	return 0;
}

int iterate_phdr(int (*callback)(struct dl_phdr_info *, size_t, void *), void *data) {
	struct fpos_module_details details;
	long count = 0;
	while (module_details(count, &details))
		count++;
	int last_return = 0;
	for (long module = 0; module < count && module_details(module, &details); module++) {
		struct dl_phdr_info info;
		info.dlpi_addr = details.base;
		info.dlpi_name = module == 0 ? "" : lasting_name(module, details);
		info.dlpi_phdr = reinterpret_cast<const ElfW(Phdr) *>(details.program_header_address);
		info.dlpi_phnum = static_cast<ElfW(Half)>(details.program_header_count);
		info.dlpi_adds = count;
		info.dlpi_subs = 0;
		info.dlpi_tls_modid = details.tls_module_id;
		info.dlpi_tls_data = nullptr;
		if (details.tls_module_id) {
			__abi_tls_entry entry{reinterpret_cast<SharedObject *>(details.tls_module_id), 0};
			info.dlpi_tls_data = get_tls(&entry);
		}
		last_return = callback(&info, sizeof(info), data);
		if (last_return)
			return last_return;
	}
	return last_return;
}

int find_object(void *address, struct dl_find_object *result) {
	struct fpos_module_details details;
	if (module_containing(reinterpret_cast<uintptr_t>(address), &details) < 0)
		return -1;
	memset(result, 0, sizeof(*result));
	result->dlfo_map_start = reinterpret_cast<void *>(details.image_start);
	result->dlfo_map_end = reinterpret_cast<void *>(details.image_end);
	if (const ElfW(Phdr) *frames = find_segment(details, PT_GNU_EH_FRAME))
		result->dlfo_eh_frame = reinterpret_cast<void *>(details.base + frames->p_vaddr);
	return 0;
}

Tcb *allocate_tcb() {
	// As ld.so's own allocateTcb, which cannot fail either: pthread_create
	// has no way to report it.
	long thread_pointer = call(FPOS_CALL_CREATE_THREAD_STORAGE);
	__ensure(!error_of(thread_pointer) && "no thread storage for a new thread");
	auto tcb = reinterpret_cast<Tcb *>(thread_pointer + tcb_offset_from_thread_pointer);
	// The kernel zeroed it (the Pascal runtime's words too: it makes its
	// blocks when the thread first needs them) and wrote the self pointer
	// where there is one; the rest as __rtld_allocateTcb sets it.
	new (tcb) Tcb;
	tcb->selfPointer = tcb;
	tcb->stackCanary = mlibc::get_current_tcb()->stackCanary;
	tcb->cancelBits = tcbCancelEnableBit;
	tcb->didExit = 0;
	tcb->isJoinable = 1;
	memset(&tcb->returnValue, 0, sizeof(tcb->returnValue));
	tcb->cxaThreadExitHandlers = nullptr;
	tcb->localKeys = frg::construct<frg::array<Tcb::LocalKey, PTHREAD_KEYS_MAX>>(getAllocator());
	return tcb;
}

} // namespace fpos::hosted
