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
 * libcinterop.so: a C library for a Pascal program to load
 * (userland/tests/clibtest.pas), built by the C toolchain as a port's
 * library would be. Each function exercises one thing a C library
 * expects of the process it runs in: errno and thread-local variables
 * per thread, malloc and free, stdio reaching the process's standard
 * streams, pthread locks, keys and threads, calls into the program
 * (callbacks, qsort), getenv, and the dynamic linker's interface
 * (dlopen, dlsym, dladdr, dl_iterate_phdr).
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <link.h>
#include <pthread.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* --- errno and thread-local storage ------------------------------------ */

/* close(-1) fails: the errno it leaves (EBADF). */
int cinterop_failing_call_errno(void) {
	errno = 0;
	if (close(-1) == 0)
		return 0;
	return errno;
}

/* Sets this thread's errno, lets other threads run, and returns what
   errno is then: each thread keeps its own. */
int cinterop_errno_survives(int value) {
	errno = value;
	for (int i = 0; i < 20; i++)
		sched_yield();
	return errno;
}

__thread int cinterop_thread_value = 42;

/* This thread's copy, first as the image has it (42), plus Amount. */
int cinterop_thread_add(int amount) {
	cinterop_thread_value += amount;
	return cinterop_thread_value;
}

int *cinterop_thread_value_address(void) {
	return &cinterop_thread_value;
}

/* --- Memory across the boundary ----------------------------------------- */

/* A copy of Text the caller gives back with cinterop_release. */
char *cinterop_duplicate(const char *text) {
	size_t length = strlen(text);
	char *copy = malloc(length + 1);
	if (copy)
		memcpy(copy, text, length + 1);
	return copy;
}

void *cinterop_allocate(size_t size) {
	return malloc(size);
}

void cinterop_release(void *block) {
	free(block);
}

/* Fills a block the caller allocated with cinterop_allocate (or C's
   malloc) with 1, 2, 3 ... and frees it; returns the sum. */
unsigned long cinterop_fill_sum_and_free(unsigned char *block, size_t size) {
	unsigned long sum = 0;
	for (size_t i = 0; i < size; i++) {
		block[i] = (unsigned char)(i + 1);
		sum += block[i];
	}
	free(block);
	return sum;
}

/* --- Standard streams ---------------------------------------------------- */

/* Writes a line to stderr (unbuffered): fprintf's result. */
int cinterop_write_stderr(const char *text) {
	return fprintf(stderr, "%s\n", text);
}

/* Puts a line into stdout's buffer and does not flush it: it reaches
   the output only if libc.so's destructor flushes when the program ends. */
int cinterop_buffer_stdout(const char *text) {
	return fputs(text, stdout) >= 0 && fputc('\n', stdout) != EOF;
}

const char *cinterop_getenv(const char *name) {
	return getenv(name);
}

/* --- Locks and keys ------------------------------------------------------ */

static pthread_mutex_t counter_lock = PTHREAD_MUTEX_INITIALIZER;
static long counter;

/* Adds 1 to a shared counter Times times under a mutex. */
long cinterop_locked_increments(int times) {
	for (int i = 0; i < times; i++) {
		pthread_mutex_lock(&counter_lock);
		counter++;
		if (i % 64 == 0)
			sched_yield();
		pthread_mutex_unlock(&counter_lock);
	}
	pthread_mutex_lock(&counter_lock);
	long value = counter;
	pthread_mutex_unlock(&counter_lock);
	return value;
}

/* A recursive mutex locked twice and unlocked twice by this thread: its
   owner is the thread id in this thread's control block. 1 if all four
   steps worked and another thread could not take it in between. */
static pthread_mutex_t recursive_lock;
static pthread_once_t recursive_once = PTHREAD_ONCE_INIT;

static void make_recursive_lock(void) {
	pthread_mutexattr_t attributes;
	pthread_mutexattr_init(&attributes);
	pthread_mutexattr_settype(&attributes, PTHREAD_MUTEX_RECURSIVE);
	pthread_mutex_init(&recursive_lock, &attributes);
	pthread_mutexattr_destroy(&attributes);
}

int cinterop_recursive_lock_works(void) {
	pthread_once(&recursive_once, make_recursive_lock);
	if (pthread_mutex_lock(&recursive_lock) != 0)
		return 0;
	int ok = pthread_mutex_lock(&recursive_lock) == 0;
	ok = (pthread_mutex_unlock(&recursive_lock) == 0) && ok;
	ok = (pthread_mutex_unlock(&recursive_lock) == 0) && ok;
	return ok;
}

static pthread_key_t value_key;
static pthread_once_t value_key_once = PTHREAD_ONCE_INIT;

static void make_value_key(void) {
	pthread_key_create(&value_key, NULL);
}

/* A thread-specific value: unset at first (null), then what was set. */
int cinterop_key_round_trip(int value) {
	pthread_once(&value_key_once, make_value_key);
	if (pthread_getspecific(value_key) != NULL)
		return -1;
	if (pthread_setspecific(value_key, (void *)(intptr_t)value) != 0)
		return -2;
	sched_yield();
	return (int)(intptr_t)pthread_getspecific(value_key);
}

/* --- Calls into the program ---------------------------------------------- */

typedef int (*cinterop_callback)(int value, void *context);

/* Callback(Value * 2, Context) + 1. */
int cinterop_call_back(cinterop_callback callback, int value, void *context) {
	return callback(value * 2, context) + 1;
}

/* qsort with the program's comparison. */
void cinterop_sort(int *values, size_t count, int (*compare)(const void *, const void *)) {
	qsort(values, count, sizeof(int), compare);
}

/* --- Threads the library starts ----------------------------------------- */

struct thread_work {
	int (*callback)(int value);
	int value;
	int result;
	int thread_value_seen;
	int errno_kept;
};

static void *run_work(void *argument) {
	struct thread_work *work = argument;
	work->thread_value_seen = cinterop_thread_value;
	errno = 0;
	work->errno_kept = cinterop_errno_survives(ERANGE) == ERANGE;
	work->result = work->callback(work->value);
	return work;
}

/* Starts a thread with pthread_create that calls Callback(Value) and
   joins it. Returns the callback's result, or -1000 - the step that
   failed; *ThreadValueSeen gets the thread's first view of
   cinterop_thread_value (42), *ErrnoKept whether errno was its own. */
int cinterop_run_in_new_thread(int (*callback)(int value), int value, int *thread_value_seen,
		int *errno_kept) {
	struct thread_work work = {callback, value, 0, 0, 0};
	pthread_t thread;
	void *returned = NULL;
	if (pthread_create(&thread, NULL, run_work, &work) != 0)
		return -1001;
	if (pthread_join(thread, &returned) != 0)
		return -1002;
	if (returned != &work)
		return -1003;
	*thread_value_seen = work.thread_value_seen;
	*errno_kept = work.errno_kept;
	return work.result;
}

/* --- The dynamic linker's interface --------------------------------------- */

/* dladdr of one of the library's own functions: 1 if it names this
   library's file and the function. */
int cinterop_dladdr_finds_itself(void) {
	Dl_info info;
	if (!dladdr((void *)&cinterop_dladdr_finds_itself, &info))
		return 0;
	if (!info.dli_fname || !strstr(info.dli_fname, "libcinterop.so"))
		return 0;
	return info.dli_sname && strcmp(info.dli_sname, "cinterop_dladdr_finds_itself") == 0 &&
		info.dli_saddr == (void *)&cinterop_dladdr_finds_itself;
}

static int note_module(struct dl_phdr_info *info, size_t size, void *data) {
	int *found = data;
	(void)size;
	if (info->dlpi_name && strstr(info->dlpi_name, "libcinterop.so") && info->dlpi_phnum > 0) {
		for (int i = 0; i < info->dlpi_phnum; i++) {
			if (info->dlpi_phdr[i].p_type == PT_LOAD)
				found[0] = 1;
		}
	}
	if (info->dlpi_name && strstr(info->dlpi_name, "libc.so"))
		found[1] = 1;
	found[2]++;
	return 0;
}

/* dl_iterate_phdr: 1 if it lists this library (with a loadable segment)
   and libc.so among at least three modules. */
int cinterop_iterate_finds_modules(void) {
	int found[3] = {0, 0, 0};
	dl_iterate_phdr(note_module, found);
	return found[0] && found[1] && found[2] >= 3;
}

/* dlopen of this library and dlsym in it and in the whole program: 1 if
   every step gives what it should. */
int cinterop_dlsym_works(void) {
	void *self = dlopen("libcinterop.so", RTLD_NOW);
	if (!self)
		return 0;
	if (dlsym(self, "cinterop_call_back") != (void *)&cinterop_call_back)
		return 0;
	if (dlsym(RTLD_DEFAULT, "malloc") == NULL)
		return 0;
	if (dlsym(self, "cinterop_no_such_function") != NULL || dlerror() == NULL)
		return 0;
	return dlclose(self) == 0;
}
