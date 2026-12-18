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
 * The mount table (generic/mount-entries.cpp): /proc/mounts,
 * /proc/self/mounts and /etc/mtab come from the kernel's list of the
 * caller's mounts; other files (/etc/fstab) are read as they are. mlibc
 * keeps these in the linux option.
 */

#ifndef _MNTENT_H
#define _MNTENT_H

#include <stdio.h>

#define MOUNTED "/etc/mtab"
#define _PATH_MOUNTED MOUNTED

#define MNTOPT_DEFAULTS "defaults"
#define MNTOPT_RO "ro"
#define MNTOPT_RW "rw"
#define MNTOPT_SUID "suid"
#define MNTOPT_NOSUID "nosuid"
#define MNTOPT_NOAUTO "noauto"

#ifdef __cplusplus
extern "C" {
#endif

struct mntent {
	char *mnt_fsname;
	char *mnt_dir;
	char *mnt_type;
	char *mnt_opts;
	int mnt_freq;
	int mnt_passno;
};

FILE *setmntent(const char *__path, const char *__mode);
struct mntent *getmntent(FILE *__stream);
struct mntent *getmntent_r(FILE *__stream, struct mntent *__entry, char *__line, int __capacity);
int addmntent(FILE *__stream, const struct mntent *__entry);
int endmntent(FILE *__stream);
char *hasmntopt(const struct mntent *__entry, const char *__option);

#ifdef __cplusplus
}
#endif

#endif /* _MNTENT_H */
