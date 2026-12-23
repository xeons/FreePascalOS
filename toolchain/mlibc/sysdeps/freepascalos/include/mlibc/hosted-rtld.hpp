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

// ld.so hosted by the kernel's loader (generic/hosted-rtld.cpp): what
// mlibc's rtld entry points hand over (options/rtld/generic/main.cpp,
// toolchain/patches/mlibc/0006-rtld-hosted-by-kernel-loader.patch)
// when ld.so was loaded into a Pascal program instead of starting a C
// program. Only ld.so includes this.

#pragma once

#include <stddef.h>
#include <dlfcn.h>
#include <link.h>
#include <mlibc/dlapi.hpp>
#include <mlibc/rtld-abi.hpp>
#include <mlibc/tcb.hpp>

namespace fpos::hosted {

// True when the kernel loaded ld.so into a program whose runtime is not
// mlibc's (its initializer saw no interpreterMain before it).
bool active();

// What the rtld entry points of the same names do, over the kernel's
// loader and the Pascal runtime.
void *get_tls(__abi_tls_entry *entry);
void exit();
void *open(const char *file, int flags, void *return_address);
void *resolve(void *handle, const char *name, void *return_address);
int reverse(const void *address, __dlapi_symbol *info);
// dlinfo's link_map: none (the kernel's loader keeps no link maps).
void *link_map(void *handle);
int iterate_phdr(int (*callback)(struct dl_phdr_info *, size_t, void *), void *data);
int find_object(void *address, struct dl_find_object *result);
Tcb *allocate_tcb();

} // namespace fpos::hosted
