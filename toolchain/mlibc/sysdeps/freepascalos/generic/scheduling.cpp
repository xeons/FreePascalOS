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

// Scheduling policies of threads: pthread_getschedparam and
// pthread_setschedparam over the kernel's per-thread policies
// (FPOS_CALL_SET_THREAD_SCHEDULING). POSIX's policies have the kernel's
// numbers: SCHED_OTHER is the normal policy, whose only priority is 0
// (the thread's class, nice value and quality of service place it);
// SCHED_FIFO and SCHED_RR take the real-time class's priorities 16 to 30,
// within the process's real-time allowance unless root.

#include "kernel.hpp"

#include <errno.h>
#include <sched.h>
#include <mlibc/all-sysdeps.hpp>
#include <mlibc/lock.hpp>
#include <mlibc/tcb.hpp>
#include <mlibc/thread.hpp>

namespace mlibc {

namespace {

constexpr int lowest_real_time_priority = 16;
constexpr int highest_real_time_priority = 30;
// Threads looked through for another thread's policy
constexpr long scheduling_list_capacity = 64;

bool policy_is_known(int policy) {
	return policy == SCHED_OTHER || policy == SCHED_FIFO || policy == SCHED_RR;
}

int check_priority(int policy, int priority) {
	if (!policy_is_known(policy))
		return EINVAL;
	if (policy == SCHED_OTHER)
		return priority == 0 ? 0 : EINVAL;
	if (priority < lowest_real_time_priority || priority > highest_real_time_priority)
		return EINVAL;
	return 0;
}

// What the kernel reports, as POSIX names it
void report(unsigned kernel_policy, unsigned kernel_priority, int *policy, struct sched_param *param) {
	if (kernel_policy == FPOS_SCHEDULING_POLICY_FIRST_IN_FIRST_OUT || kernel_policy == FPOS_SCHEDULING_POLICY_ROUND_ROBIN) {
		*policy = (int)kernel_policy;
		param->sched_priority = (int)kernel_priority;
	} else {
		// The normal policy, and the deadline policy POSIX has no name for
		*policy = SCHED_OTHER;
		param->sched_priority = 0;
	}
}

int other_thread_scheduling(int thread_id, int *policy, struct sched_param *param) {
	static struct fpos_thread_scheduling_details threads[scheduling_list_capacity];
	static FutexLock list_lock;

	list_lock.lock();
	long count = fpos::call(FPOS_CALL_LIST_THREAD_SCHEDULING, 0, threads, scheduling_list_capacity);
	if (int e = fpos::error_of(count)) {
		list_lock.unlock();
		return e;
	}
	if (count > scheduling_list_capacity)
		count = scheduling_list_capacity;
	for (long index = 0; index < count; index++) {
		if (threads[index].thread_id == (uint64_t)thread_id) {
			report(threads[index].policy, threads[index].base_priority, policy, param);
			list_lock.unlock();
			return 0;
		}
	}
	list_lock.unlock();
	return ESRCH;
}

} // namespace

int Sysdeps<GetSchedparam>::operator()(void *tcb, int *policy, struct sched_param *param) {
	auto thread = static_cast<Tcb *>(tcb);
	if (thread != get_current_tcb())
		return other_thread_scheduling(thread->tid, policy, param);

	struct fpos_thread_scheduling scheduling = {};
	if (int e = fpos::call_checked(FPOS_CALL_GET_THREAD_SCHEDULING, FPOS_CURRENT_THREAD_HANDLE, &scheduling))
		return e;
	report(scheduling.policy, scheduling.priority, policy, param);
	return 0;
}

int Sysdeps<SetSchedparam>::operator()(void *tcb, int policy, const struct sched_param *param) {
	if (int e = check_priority(policy, param->sched_priority))
		return e;
	auto thread = static_cast<Tcb *>(tcb);
	if (thread == get_current_tcb())
		return fpos::call_checked(FPOS_CALL_SET_THREAD_SCHEDULING, FPOS_CURRENT_THREAD_HANDLE, policy,
		                          param->sched_priority, nullptr);
	long process_id = fpos::call(FPOS_CALL_GET_PROCESS_ID, -1);
	return fpos::call_checked(FPOS_CALL_SET_PROCESS_THREAD_SCHEDULING, process_id, thread->tid, policy,
	                          param->sched_priority, nullptr);
}

int Sysdeps<GetMinPriority>::operator()(int policy, int *out) {
	if (!policy_is_known(policy))
		return EINVAL;
	*out = policy == SCHED_OTHER ? 0 : lowest_real_time_priority;
	return 0;
}

int Sysdeps<GetMaxPriority>::operator()(int policy, int *out) {
	if (!policy_is_known(policy))
		return EINVAL;
	*out = policy == SCHED_OTHER ? 0 : highest_real_time_priority;
	return 0;
}

} // namespace mlibc
