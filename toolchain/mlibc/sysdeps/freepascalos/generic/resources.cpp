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

// Resource limits and usage: getrlimit/setrlimit over the kernel's
// process limits (CallGetProcessResources, CallSetProcessLimit), and
// getrusage/times over CallGetResourceUsage.
//
// The kernel keeps one value per limit, enforced as it is, which only
// root may raise: it is the soft limit, and the hard limit too, except
// for root, whose hard limit is the kernel's ceiling. So a process that
// is not root lowers both at once (setrlimit takes a soft limit below
// the hard one, and sets both to it: the kernel could not let the value
// rise again).
//
// Limits the kernel has:
//   RLIMIT_NOFILE      the handle limit
//   RLIMIT_NPROC       the processes its real user may run
//   RLIMIT_DATA        the commit limit (private memory it may use)
//   RLIMIT_STACK       the main thread's stack, fixed in size
//   RLIMIT_SIGPENDING  the queued signals, fixed
//   RLIMIT_CORE        0: the system writes no core files
// The others are not limited: getrlimit gives RLIM_INFINITY, and
// setrlimit takes only that (anything else is EINVAL, not a limit
// silently ignored).

#include "kernel.hpp"

#include <errno.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/times.h>
#include <time.h>
#include <mlibc/all-sysdeps.hpp>

namespace fpos {

namespace {

constexpr long page_size = 4096;
constexpr long clock_ticks_per_second = 100;
constexpr long nanoseconds_per_tick = 1000000000L / clock_ticks_per_second;

int read_resources(struct fpos_process_resources *resources) {
	return call_checked(FPOS_CALL_GET_PROCESS_RESOURCES, 0, resources);
}

bool caller_is_root() {
	return mlibc::sysdep<GetEuid>() == 0;
}

// A counted limit: its value now and the kernel's ceiling.
void describe_counted(struct rlimit *limit, unsigned long value, unsigned long ceiling) {
	limit->rlim_cur = value;
	limit->rlim_max = caller_is_root() ? ceiling : value;
}

void describe_fixed(struct rlimit *limit, rlim_t value) {
	limit->rlim_cur = value;
	limit->rlim_max = value;
}

// The commit limit, in bytes (RLIM_INFINITY for none).
int describe_commit(struct rlimit *limit) {
	struct fpos_process_resources resources;
	if (int e = read_resources(&resources))
		return e;
	if (resources.commit_limit_pages == 0) {
		describe_fixed(limit, RLIM_INFINITY);
		return 0;
	}
	limit->rlim_cur = (rlim_t)resources.commit_limit_pages * page_size;
	// Once there is one, only root may raise it or take it away.
	limit->rlim_max = caller_is_root() ? RLIM_INFINITY : limit->rlim_cur;
	return 0;
}

int set_counted(long which, const struct rlimit *wanted, const struct rlimit *now) {
	if (wanted->rlim_max > now->rlim_max && !caller_is_root())
		return EPERM;
	if (wanted->rlim_cur > now->rlim_max)
		return caller_is_root() ? EINVAL : EPERM;
	return call_checked(FPOS_CALL_SET_PROCESS_LIMIT, which, (long)wanted->rlim_cur);
}

int set_commit(const struct rlimit *wanted, const struct rlimit *now) {
	if (wanted->rlim_max > now->rlim_max || wanted->rlim_cur > now->rlim_max)
		return EPERM;
	long pages = 0;
	if (wanted->rlim_cur != RLIM_INFINITY) {
		pages = (long)(wanted->rlim_cur / page_size);
		// 0 pages would mean no limit at all.
		if (pages == 0)
			pages = 1;
	}
	return call_checked(FPOS_CALL_SET_PROCESS_LIMIT, FPOS_PROCESS_LIMIT_COMMIT, pages);
}

// A limit that cannot change: only its own value is taken.
int set_fixed(const struct rlimit *wanted, const struct rlimit *now) {
	if (wanted->rlim_cur == now->rlim_cur && wanted->rlim_max == now->rlim_max)
		return 0;
	if (wanted->rlim_max > now->rlim_max)
		return EPERM;
	return EINVAL;
}

struct timeval timeval_of(uint64_t nanoseconds) {
	struct timeval value;
	value.tv_sec = (time_t)(nanoseconds / 1000000000ULL);
	value.tv_usec = (suseconds_t)(nanoseconds % 1000000000ULL / 1000);
	return value;
}

clock_t ticks_of(uint64_t nanoseconds) {
	return (clock_t)(nanoseconds / nanoseconds_per_tick);
}

} // namespace

} // namespace fpos

namespace mlibc {

int Sysdeps<GetRlimit>::operator()(int resource, struct rlimit *limit) {
	switch (resource) {
		case RLIMIT_NOFILE:
		case RLIMIT_NPROC: {
			struct fpos_process_resources resources;
			if (int e = fpos::read_resources(&resources))
				return e;
			if (resource == RLIMIT_NOFILE)
				fpos::describe_counted(limit, resources.handle_limit, FPOS_PROCESS_HANDLE_LIMIT_CEILING);
			else
				fpos::describe_counted(limit, resources.process_count_limit, FPOS_PROCESS_COUNT_LIMIT_CEILING);
			return 0;
		}
		case RLIMIT_DATA:
			return fpos::describe_commit(limit);
		case RLIMIT_STACK:
			fpos::describe_fixed(limit, FPOS_MAIN_THREAD_STACK_SIZE);
			return 0;
		case RLIMIT_SIGPENDING:
			fpos::describe_fixed(limit, FPOS_MAXIMUM_QUEUED_SIGNALS);
			return 0;
		case RLIMIT_CORE:
			fpos::describe_fixed(limit, 0);
			return 0;
		case RLIMIT_CPU:
		case RLIMIT_FSIZE:
		case RLIMIT_RSS:
		case RLIMIT_MEMLOCK:
		case RLIMIT_AS:
		case RLIMIT_LOCKS:
		case RLIMIT_MSGQUEUE:
		case RLIMIT_NICE:
		case RLIMIT_RTPRIO:
		case RLIMIT_RTTIME:
			fpos::describe_fixed(limit, RLIM_INFINITY);
			return 0;
		default:
			return EINVAL;
	}
}

int Sysdeps<SetRlimit>::operator()(int resource, const struct rlimit *limit) {
	if (limit->rlim_cur > limit->rlim_max)
		return EINVAL;
	struct rlimit now;
	if (int e = sysdep<GetRlimit>(resource, &now))
		return e;
	switch (resource) {
		case RLIMIT_NOFILE:
			return fpos::set_counted(FPOS_PROCESS_LIMIT_HANDLES, limit, &now);
		case RLIMIT_NPROC:
			return fpos::set_counted(FPOS_PROCESS_LIMIT_PROCESSES, limit, &now);
		case RLIMIT_DATA:
			return fpos::set_commit(limit, &now);
		default:
			return fpos::set_fixed(limit, &now);
	}
}

int Sysdeps<GetRusage>::operator()(int scope, struct rusage *usage) {
	long who;
	switch (scope) {
		case RUSAGE_SELF: who = FPOS_RESOURCE_USAGE_SELF; break;
		case RUSAGE_CHILDREN: who = FPOS_RESOURCE_USAGE_CHILDREN; break;
		case RUSAGE_THREAD: who = FPOS_RESOURCE_USAGE_THREAD; break;
		default: return EINVAL;
	}
	struct fpos_resource_usage kernel_usage;
	if (int e = fpos::call_checked(FPOS_CALL_GET_RESOURCE_USAGE, who, &kernel_usage))
		return e;
	memset(usage, 0, sizeof(*usage));
	usage->ru_utime = fpos::timeval_of(kernel_usage.user_nanoseconds);
	usage->ru_stime = fpos::timeval_of(kernel_usage.kernel_nanoseconds);
	usage->ru_maxrss = (long)(kernel_usage.peak_resident_bytes / 1024);
	usage->ru_nvcsw = (long)kernel_usage.voluntary_switches;
	usage->ru_nivcsw = (long)kernel_usage.involuntary_switches;
	return 0;
}

int Sysdeps<Times>::operator()(struct tms *tms, clock_t *out) {
	if (tms) {
		struct fpos_resource_usage own, children;
		if (int e = fpos::call_checked(FPOS_CALL_GET_RESOURCE_USAGE, FPOS_RESOURCE_USAGE_SELF, &own))
			return e;
		if (int e = fpos::call_checked(FPOS_CALL_GET_RESOURCE_USAGE, FPOS_RESOURCE_USAGE_CHILDREN, &children))
			return e;
		tms->tms_utime = fpos::ticks_of(own.user_nanoseconds);
		tms->tms_stime = fpos::ticks_of(own.kernel_nanoseconds);
		tms->tms_cutime = fpos::ticks_of(children.user_nanoseconds);
		tms->tms_cstime = fpos::ticks_of(children.kernel_nanoseconds);
	}
	// The real time passed, from an arbitrary point: the system's start.
	time_t seconds;
	long nanoseconds;
	if (int e = sysdep<ClockGet>(CLOCK_MONOTONIC, &seconds, &nanoseconds))
		return e;
	*out = (clock_t)(seconds * fpos::clock_ticks_per_second + nanoseconds / fpos::nanoseconds_per_tick);
	return 0;
}

} // namespace mlibc
