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

// Names glibc exports that programs built for it call: __xpg_strerror_r,
// the XSI strerror_r (int result) for code compiled with _GNU_SOURCE,
// where strerror_r is the GNU one, which they declare themselves; and
// <malloc.h>'s memalign, valloc and pvalloc (page aligned).

#include <errno.h>
#include <malloc.h>
#include <stdlib.h>
#include <string.h>

extern "C" int __xpg_strerror_r(int number, char *buffer, size_t size) {
	const char *text = strerror(number);
	size_t length = strlen(text);
	if (size == 0)
		return ERANGE;
	if (length >= size) {
		memcpy(buffer, text, size - 1);
		buffer[size - 1] = 0;
		return ERANGE;
	}
	memcpy(buffer, text, length + 1);
	return 0;
}

extern "C" void *memalign(size_t alignment, size_t size) {
	// posix_memalign wants a power of two no smaller than a pointer.
	if (alignment < sizeof(void *))
		alignment = sizeof(void *);
	if (alignment & (alignment - 1)) {
		errno = EINVAL;
		return nullptr;
	}
	void *memory;
	int e = posix_memalign(&memory, alignment, size);
	if (e) {
		errno = e;
		return nullptr;
	}
	return memory;
}

extern "C" void *valloc(size_t size) {
	return memalign(4096, size);
}

extern "C" void *pvalloc(size_t size) {
	return memalign(4096, (size + 4095) & ~(size_t)4095);
}
