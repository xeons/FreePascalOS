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

/* sendfile and sendfile64 (generic/file-copies.cpp); mlibc keeps them in the
   linux option. */

#ifndef _SYS_SENDFILE_H
#define _SYS_SENDFILE_H

#include <sys/types.h>

#ifdef __cplusplus
extern "C" {
#endif

#ifndef __MLIBC_ABI_ONLY
ssize_t sendfile(int __out_fd, int __in_fd, off_t *__offset, size_t __count);
#if defined(_LARGEFILE64_SOURCE)
/* The large file interface's name: off_t is 64 bits wide already. */
ssize_t sendfile64(int __out_fd, int __in_fd, off64_t *__offset, size_t __count);
#endif
#endif /* !__MLIBC_ABI_ONLY */

#ifdef __cplusplus
}
#endif

#endif /* _SYS_SENDFILE_H */
