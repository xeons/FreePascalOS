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
 * getrlimit's limits and getrusage's scopes with the Linux values
 * (generic/resources.cpp), RUSAGE_THREAD among them.
 */
#ifndef _ABIBITS_RESOURCE_H
#define _ABIBITS_RESOURCE_H

#ifdef __cplusplus
extern "C" {
#endif

#include <mlibc-config.h>
#include <bits/timeval.h>

#if defined(_GNU_SOURCE)
#define PRIO_MIN (-20)
#define PRIO_MAX 20
/* The calling thread alone. */
#define RUSAGE_THREAD 1
#endif /* defined(_GNU_SOURCE) */

#if defined(_DEFAULT_SOURCE) || __MLIBC_XOPEN
#define PRIO_PROCESS 0
#define PRIO_PGRP 1
#define PRIO_USER 2

#define RUSAGE_SELF 0
#define RUSAGE_CHILDREN -1

#define RLIMIT_CPU 0
#endif /* defined(_DEFAULT_SOURCE) || __MLIBC_XOPEN */

#define RLIMIT_FSIZE 1
#define RLIMIT_DATA 2
#define RLIMIT_STACK 3
#define RLIMIT_CORE 4
#define RLIMIT_NOFILE 7
#define RLIMIT_AS 9

#if defined(_DEFAULT_SOURCE)
#define RLIMIT_RSS 5
#define RLIMIT_NPROC 6
#define RLIMIT_MEMLOCK 8
#define RLIMIT_LOCKS 10
#define RLIMIT_SIGPENDING 11
#define RLIMIT_MSGQUEUE 12
#define RLIMIT_NICE 13
#define RLIMIT_RTPRIO 14
#define RLIMIT_RTTIME 15
#define RLIMIT_NLIMITS 16
#endif

#if defined(_DEFAULT_SOURCE) || __MLIBC_XOPEN
struct rusage {
	struct timeval ru_utime;
	struct timeval ru_stime;
	long ru_maxrss;
	long ru_ixrss;
	long ru_idrss;
	long ru_isrss;
	long ru_minflt;
	long ru_majflt;
	long ru_nswap;
	long ru_inblock;
	long ru_oublock;
	long ru_msgsnd;
	long ru_msgrcv;
	long ru_nsignals;
	long ru_nvcsw;
	long ru_nivcsw;
};
#endif /* defined(_DEFAULT_SOURCE) || __MLIBC_XOPEN */

#ifdef __cplusplus
}
#endif

#endif /* _ABIBITS_RESOURCE_H */
