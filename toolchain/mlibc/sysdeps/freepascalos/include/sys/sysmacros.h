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
 *
 * As an additional permission under section 7 of the GNU General Public
 * License, version 3, this file is covered by the FreePascalOS Platform
 * Linking Exception, version 1.0: independent applications targeting
 * FreePascalOS may link with it under terms of their choice. See the
 * LICENSE.exception file for the exact terms.
 */

/*
 * major, minor and makedev: a device number's parts, in glibc's encoding
 * of a 64-bit dev_t (the major in bits 8-19 and 32-43, the minor in bits
 * 0-7 and 20-31). mlibc has them only in its linux option; software
 * written for Linux and the BSDs (libdrm) finds them here.
 */
#ifndef _SYS_SYSMACROS_H
#define _SYS_SYSMACROS_H

#include <sys/types.h>

static inline unsigned int __fpos_major(dev_t dev) {
	return (unsigned int)(((dev >> 32) & 0xfffff000u) | ((dev >> 8) & 0xfffu));
}

static inline unsigned int __fpos_minor(dev_t dev) {
	return (unsigned int)(((dev >> 12) & 0xffffff00u) | (dev & 0xffu));
}

static inline dev_t __fpos_makedev(unsigned int major, unsigned int minor) {
	return ((dev_t)(major & 0xfffff000u) << 32) | ((dev_t)(major & 0xfffu) << 8) |
	       ((dev_t)(minor & 0xffffff00u) << 12) | (dev_t)(minor & 0xffu);
}

#define major(dev) __fpos_major(dev)
#define minor(dev) __fpos_minor(dev)
#define makedev(major, minor) __fpos_makedev(major, minor)

#endif /* _SYS_SYSMACROS_H */
