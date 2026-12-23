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

/* dlopen and dlsym of libctestplugin.so (through mlibc's ld.so). */

#define _GNU_SOURCE

#include <dlfcn.h>
#include <link.h>
#include <errno.h>
#include <pthread.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>
#include <freepascalos/memory-policy.h>

#include "ctest.h"

/* A library's zeroed data made writable and executable, in a child (the
   memory policy is the process's). */
static void check_library_data_as_code(void *plugin) {
	unsigned char *cache = dlsym(plugin, "plugin_code_cache");
	CHECK(cache != NULL, "dlsym plugin_code_cache");
	if (!cache)
		return;
	pid_t child = fork();
	if (child == 0) {
		if (fpos_allow_writable_code() != 0)
			_exit(2);
		if (mprotect(cache, 4 * 4096, PROT_READ | PROT_WRITE | PROT_EXEC) != 0)
			_exit(10 + (errno & 0x3f));
#if defined(__x86_64__)
		static const unsigned char answer[] = {0xb8, 0x2a, 0x00, 0x00, 0x00, 0xc3}; /* mov eax, 42; ret */
		memcpy(cache + 4096, answer, sizeof(answer));
#else
		static const unsigned int answer[] = {0x52800540, 0xd65f03c0}; /* mov w0, #42; ret */
		memcpy(cache + 4096, answer, sizeof(answer));
		__builtin___clear_cache((char *)cache + 4096, (char *)cache + 4096 + sizeof(answer));
#endif
		if (((int (*)(void))(void *)(cache + 4096))() != 42)
			_exit(3);
		/* And back to data. */
		if (mprotect(cache, 4 * 4096, PROT_READ | PROT_WRITE) != 0)
			_exit(4);
		_exit(0);
	}
	int status = -1;
	waitpid(child, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0,
	      "a library's data made writable and executable: child status %#x", status);
}

/* The library's static TLS: each thread has its own copy, started from
   the library's image, in threads that ran before the dlopen as well. */
static unsigned char *(*static_tls_address)(void);

static void *static_tls_thread(void *argument) {
	(void)argument;
	unsigned char *tls = static_tls_address();
	int fresh = tls[0] == 7 && tls[511] == 0;
	tls[0] = 9;
	return (void *)(long)fresh;
}

static void check_library_static_tls(void *plugin) {
	static_tls_address = (unsigned char *(*)(void))dlsym(plugin, "plugin_static_tls_address");
	CHECK(static_tls_address != NULL, "dlsym plugin_static_tls_address");
	if (!static_tls_address)
		return;
	unsigned char *mine = static_tls_address();
	CHECK(mine[0] == 7, "static TLS starts from the library's image (%d)", mine[0]);
	mine[0] = 8;
	pthread_t thread;
	void *fresh = NULL;
	CHECK(pthread_create(&thread, NULL, static_tls_thread, NULL) == 0, "pthread_create");
	pthread_join(thread, &fresh);
	CHECK(fresh == (void *)1L, "a new thread has its own static TLS from the image");
	CHECK(mine[0] == 8, "the thread's static TLS is not this thread's");
}

/* Runs a program and gives its exit status (-1: it did not run). */
static int run_status(const char *path) {
	pid_t child = fork();
	if (child == 0) {
		execl(path, path, (char *)NULL);
		_exit(127);
	}
	int status = 0;
	if (child < 0 || waitpid(child, &status, 0) != child || !WIFEXITED(status))
		return -1;
	return WEXITSTATUS(status);
}

#define ORIGIN_PROGRAM "/usr/lib/ctest-origin/bin/ctest-origin"
#define ORIGIN_LINK "/tmp/ctest-origin-link"

/* $ORIGIN is the folder of the program's file, its start path's links
   followed: started through a link elsewhere (as /usr/local/bin/java
   starts the JDK's), ../lib is still found beside the real file. */
static void check_origin_through_links(void) {
	CHECK(run_status(ORIGIN_PROGRAM) == 0, "$ORIGIN: the program started by its own path");
	unlink(ORIGIN_LINK);
	CHECK(symlink(ORIGIN_PROGRAM, ORIGIN_LINK) == 0, "symlink: %s", strerror(errno));
	CHECK(run_status(ORIGIN_LINK) == 0, "$ORIGIN: the program started through an absolute link");
	char saved[4096];
	if (getcwd(saved, sizeof(saved)) && chdir("/tmp") == 0) {
		CHECK(run_status("./ctest-origin-link") == 0, "$ORIGIN: the program started through a relative path");
		CHECK(chdir(saved) == 0, "chdir back");
	}
	unlink(ORIGIN_LINK);
}

void test_dlopen(void) {
	void *plugin = dlopen("libctestplugin.so", RTLD_NOW);
	CHECK(plugin != NULL, "dlopen: %s", dlerror());
	if (!plugin)
		return;
	int (*add)(int, int) = (int (*)(int, int))dlsym(plugin, "plugin_add");
	int *value = (int *)dlsym(plugin, "plugin_value");
	CHECK(add != NULL && value != NULL, "dlsym");
	if (add && value) {
		CHECK(add(40, 2) == 42, "plugin_add");
		CHECK(*value == 1234, "plugin_value %d", *value);
	}
	CHECK(dlsym(plugin, "no_such_symbol") == NULL, "missing symbol");
	/* dlinfo's link map names the library's file (dyncall's dlGetLibraryPath, LWJGL 3.2). */
	struct link_map *map = NULL;
	CHECK(dlinfo(plugin, RTLD_DI_LINKMAP, &map) == 0 && map != NULL, "dlinfo RTLD_DI_LINKMAP");
	if (map)
		CHECK(map->l_name && strstr(map->l_name, "libctestplugin.so") != NULL, "dlinfo: the link map names %s",
		      map->l_name ? map->l_name : "nothing");
	check_library_data_as_code(plugin);
	check_library_static_tls(plugin);
	CHECK(dlclose(plugin) == 0, "dlclose");
	CHECK(dlopen("libnothere.so", RTLD_NOW) == NULL, "missing library");
	check_origin_through_links();
}
