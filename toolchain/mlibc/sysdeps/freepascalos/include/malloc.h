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
 * <malloc.h> as glibc's programs know it: the C allocation functions,
 * memalign, valloc, pvalloc (generic/glibc-names.cpp) and
 * malloc_usable_size. mlibc keeps the header in the linux option.
 */

#ifndef _MALLOC_H
#define _MALLOC_H

#include <bits/size_t.h>
#include <mlibc-config.h>

#ifdef __cplusplus
extern "C" {
#endif

void *calloc(size_t __count, size_t __size);
void free(void *__pointer);
void *malloc(size_t __size);
void *realloc(void *__pointer, size_t __size);
void *memalign(size_t __alignment, size_t __size);
void *valloc(size_t __size);
void *pvalloc(size_t __size);

#if __MLIBC_GLIBC_OPTION
#include <bits/glibc/glibc_malloc.h>
#endif

#ifdef __cplusplus
}
#endif

#endif /* _MALLOC_H */
