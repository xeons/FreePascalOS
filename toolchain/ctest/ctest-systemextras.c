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
/* System extras: calls glibc programs take for granted that are not
   POSIX - sendfile, copy_file_range, getifaddrs, membarrier - and the
   socket options SO_LINGER and IP_TOS really doing what they say. */

#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <fcntl.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <string.h>
#include <sys/membarrier.h>
#include <sys/sendfile.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "ctest.h"

static int make_file(const char *path, size_t size) {
	int fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0644);
	if (fd < 0)
		return -1;
	char *data = malloc(size);
	for (size_t i = 0; i < size; i++)
		data[i] = (char)(i * 7 + 3);
	write(fd, data, size);
	free(data);
	return fd;
}

static int same_as_source(int fd, off_t from, size_t length) {
	char *data = malloc(length);
	ssize_t got = pread(fd, data, length, 0);
	int same = got == (ssize_t)length;
	for (size_t i = 0; same && i < length; i++)
		same = data[i] == (char)((from + i) * 7 + 3);
	free(data);
	return same;
}

static void test_file_copies(void) {
	const char *source_path = "/tmp/ctest-copy-source";
	const char *target_path = "/tmp/ctest-copy-target";
	size_t size = 200000;
	int source = make_file(source_path, size);
	CHECK(source >= 0, "source file");
	int target = open(target_path, O_RDWR | O_CREAT | O_TRUNC, 0644);

	/* sendfile with an offset: the source's position stays. */
	lseek(source, 5, SEEK_SET);
	off_t offset = 1000;
	ssize_t sent = sendfile(target, source, &offset, 150000);
	CHECK(sent == 150000 && offset == 151000, "sendfile sent %zd, offset %lld", sent, (long long)offset);
	CHECK(lseek(source, 0, SEEK_CUR) == 5, "the source position stays");
	CHECK(same_as_source(target, 1000, 150000), "sendfile's bytes");

	/* Without one: the position moves, and the end of the file ends it. */
	ftruncate(target, 0);
	lseek(target, 0, SEEK_SET);
	lseek(source, size - 100, SEEK_SET);
	sent = sendfile(target, source, NULL, 5000);
	CHECK(sent == 100 && lseek(source, 0, SEEK_CUR) == (off_t)size, "sendfile to the end: %zd", sent);

	/* Into a pipe. */
	int pipe_ends[2];
	pipe(pipe_ends);
	offset = 0;
	sent = sendfile(pipe_ends[1], source, &offset, 1000);
	char buffer[1000];
	CHECK(sent == 1000 && read(pipe_ends[0], buffer, sizeof(buffer)) == 1000 && buffer[1] == (char)10,
		"sendfile into a pipe");
	close(pipe_ends[0]);
	close(pipe_ends[1]);

	/* copy_file_range at offsets. */
	ftruncate(target, 0);
	off_t in_offset = 4096, out_offset = 0;
	ssize_t copied = copy_file_range(source, &in_offset, target, &out_offset, 100000, 0);
	CHECK(copied == 100000 && in_offset == 104096 && out_offset == 100000, "copy_file_range %zd", copied);
	CHECK(same_as_source(target, 4096, 100000), "copy_file_range's bytes");
	errno = 0;
	CHECK(copy_file_range(source, NULL, target, NULL, 10, 1) < 0 && errno == EINVAL, "flags are refused");
	int pipe_again[2];
	pipe(pipe_again);
	errno = 0;
	CHECK(copy_file_range(source, NULL, pipe_again[1], NULL, 10, 0) < 0 && errno == EINVAL, "only files");
	close(pipe_again[0]);
	close(pipe_again[1]);
	close(source);
	close(target);
	unlink(source_path);
	unlink(target_path);
}

static void test_interface_addresses(void) {
	struct ifaddrs *list = NULL;
	CHECK(getifaddrs(&list) == 0 && list != NULL, "getifaddrs: %s", strerror(errno));
	int loopback_seen = 0;
	for (struct ifaddrs *item = list; item; item = item->ifa_next) {
		if (!item->ifa_addr || item->ifa_addr->sa_family != AF_INET)
			continue;
		struct sockaddr_in *in = (struct sockaddr_in *)item->ifa_addr;
		struct sockaddr_in *mask = (struct sockaddr_in *)item->ifa_netmask;
		if (in->sin_addr.s_addr == htonl(INADDR_LOOPBACK)) {
			loopback_seen = 1;
			CHECK((item->ifa_flags & (IFF_UP | IFF_LOOPBACK)) == (IFF_UP | IFF_LOOPBACK),
				"loopback flags %#x", item->ifa_flags);
			CHECK(mask && mask->sin_addr.s_addr == htonl(0xFF000000), "loopback netmask %#x",
				mask ? ntohl(mask->sin_addr.s_addr) : 0);
		}
	}
	CHECK(loopback_seen, "127.0.0.1 is listed");
	freeifaddrs(list);
}

static void test_memory_barrier(void) {
	int supported = membarrier(MEMBARRIER_CMD_QUERY, 0, 0);
	CHECK(supported > 0 && (supported & MEMBARRIER_CMD_PRIVATE_EXPEDITED), "query %#x", supported);
	CHECK(membarrier(MEMBARRIER_CMD_REGISTER_PRIVATE_EXPEDITED, 0, 0) == 0, "register");
	CHECK(membarrier(MEMBARRIER_CMD_PRIVATE_EXPEDITED, 0, 0) == 0, "private expedited");
	CHECK(membarrier(MEMBARRIER_CMD_GLOBAL, 0, 0) == 0, "global");
	errno = 0;
	CHECK(membarrier(12345, 0, 0) < 0 && errno == EINVAL, "an unknown command");
}

/* A listening TCP socket on 127.0.0.1 and its port. */
static int listen_locally(int *port) {
	int listener = socket(AF_INET, SOCK_STREAM, 0);
	struct sockaddr_in address;
	memset(&address, 0, sizeof(address));
	address.sin_family = AF_INET;
	address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	if (bind(listener, (struct sockaddr *)&address, sizeof(address)) != 0 || listen(listener, 4) != 0)
		return -1;
	socklen_t length = sizeof(address);
	getsockname(listener, (struct sockaddr *)&address, &length);
	*port = ntohs(address.sin_port);
	return listener;
}

static int connect_locally(int port) {
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	struct sockaddr_in address;
	memset(&address, 0, sizeof(address));
	address.sin_family = AF_INET;
	address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	address.sin_port = htons(port);
	if (connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0) {
		close(fd);
		return -1;
	}
	return fd;
}

static void test_socket_options(void) {
	/* IP_TOS and IPV6_TCLASS are kept and read back. */
	int udp = socket(AF_INET, SOCK_DGRAM, 0);
	int tos = 0x28;
	CHECK(setsockopt(udp, IPPROTO_IP, IP_TOS, &tos, sizeof(tos)) == 0, "IP_TOS set");
	int seen = 0;
	socklen_t length = sizeof(seen);
	CHECK(getsockopt(udp, IPPROTO_IP, IP_TOS, &seen, &length) == 0 && seen == 0x28, "IP_TOS %#x", seen);
	tos = 300;
	errno = 0;
	CHECK(setsockopt(udp, IPPROTO_IP, IP_TOS, &tos, sizeof(tos)) < 0 && errno == EINVAL, "IP_TOS out of range");
	/* What is sent with it still arrives. */
	struct sockaddr_in self;
	memset(&self, 0, sizeof(self));
	self.sin_family = AF_INET;
	self.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
	bind(udp, (struct sockaddr *)&self, sizeof(self));
	length = sizeof(self);
	getsockname(udp, (struct sockaddr *)&self, &length);
	sendto(udp, "tos", 3, 0, (struct sockaddr *)&self, sizeof(self));
	char received[8];
	CHECK(recv(udp, received, sizeof(received), 0) == 3, "a datagram with a type of service");
	close(udp);
	int udp6 = socket(AF_INET6, SOCK_DGRAM, 0);
	int traffic_class = 0xB8;
	CHECK(setsockopt(udp6, IPPROTO_IPV6, IPV6_TCLASS, &traffic_class, sizeof(traffic_class)) == 0,
		"IPV6_TCLASS set");
	seen = 0;
	length = sizeof(seen);
	CHECK(getsockopt(udp6, IPPROTO_IPV6, IPV6_TCLASS, &seen, &length) == 0 && seen == 0xB8, "IPV6_TCLASS %#x", seen);
	close(udp6);

	/* SO_LINGER is kept and read back. */
	int port = 0;
	int listener = listen_locally(&port);
	CHECK(listener >= 0, "listen");
	int client = connect_locally(port);
	int server = accept(listener, NULL, NULL);
	CHECK(client >= 0 && server >= 0, "connected");
	struct linger linger = {1, 0};
	length = sizeof(linger);
	struct linger read_back;
	CHECK(getsockopt(client, SOL_SOCKET, SO_LINGER, &read_back, &length) == 0 && read_back.l_onoff == 0,
		"SO_LINGER off at first");
	CHECK(setsockopt(client, SOL_SOCKET, SO_LINGER, &linger, sizeof(linger)) == 0, "SO_LINGER set");
	length = sizeof(read_back);
	CHECK(getsockopt(client, SOL_SOCKET, SO_LINGER, &read_back, &length) == 0 && read_back.l_onoff == 1 &&
		read_back.l_linger == 0, "SO_LINGER {1, 0} read back");
	/* With no time, closing resets: the peer reads ECONNRESET, not an end. */
	write(client, "unsent", 6);
	close(client);
	usleep(50000);
	char buffer[16];
	ssize_t got;
	int resets = 0;
	while ((got = read(server, buffer, sizeof(buffer))) > 0)
		;
	resets = got < 0 && errno == ECONNRESET;
	CHECK(resets, "a reset reached the peer (read %zd, %s)", got, strerror(errno));
	close(server);

	/* With time, closing waits until what was sent is acknowledged, and
	   the peer gets all of it and then an orderly end. */
	client = connect_locally(port);
	server = accept(listener, NULL, NULL);
	linger.l_onoff = 1;
	linger.l_linger = 5;
	setsockopt(client, SOL_SOCKET, SO_LINGER, &linger, sizeof(linger));
	static char block[100000];
	memset(block, 'x', sizeof(block));
	pid_t reader = fork();
	if (reader == 0) {
		close(client);
		size_t total = 0;
		while ((got = read(server, buffer, sizeof(buffer))) > 0)
			total += got;
		_exit(total == sizeof(block) && got == 0 ? 0 : 1);
	}
	close(server);
	size_t written = 0;
	while (written < sizeof(block)) {
		ssize_t put = write(client, block + written, sizeof(block) - written);
		if (put <= 0)
			break;
		written += put;
	}
	CHECK(close(client) == 0, "lingering close");
	int status = -1;
	waitpid(reader, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "the peer read everything and the end (%#x)", status);
	close(listener);
}

/* --- AVX state across thread switches and signal handlers ------------- */

#if defined(__x86_64__)
#include <cpuid.h>
#include <pthread.h>
#include <signal.h>
#include <freepascalos/syscall.h>

static int avx_usable(void) {
	unsigned int eax, ebx, ecx, edx;
	if (!__get_cpuid(1, &eax, &ebx, &ecx, &edx))
		return 0;
	/* AVX and OSXSAVE, and the system enabled the YMM state in XCR0. */
	if (!(ecx & (1u << 28)) || !(ecx & (1u << 27)))
		return 0;
	unsigned int low, high;
	__asm__ volatile("xgetbv" : "=a"(low), "=d"(high) : "c"(0));
	return (low & 6) == 6;
}

/* YMM7 filled with Pattern, then read back after Rounds of short
   sleeps - system calls straight from here, as any call into the C
   library may use the vector registers itself. */
static int ymm_survives(unsigned int pattern, int rounds) {
	unsigned int in[8], out[8];
	for (int i = 0; i < 8; i++)
		in[i] = pattern + i;
	__asm__ volatile("vmovdqu %0, %%ymm7" : : "m"(in) : "xmm7");
	for (int i = 0; i < rounds; i++)
		fpos_syscall2(FPOS_CALL_SLEEP_FOR, 20000, 0);
	__asm__ volatile("vmovdqu %%ymm7, %0" : "=m"(out));
	return memcmp(in, out, sizeof(in)) == 0;
}

static void *ymm_thread(void *argument) {
	unsigned int pattern = (unsigned int)(uintptr_t)argument;
	int good = 1;
	for (int i = 0; i < 20; i++)
		good &= ymm_survives(pattern + i * 16, 20);
	return (void *)(uintptr_t)good;
}

static void clobber_ymm(int signal_number) {
	(void)signal_number;
	unsigned int junk[8] = {1, 2, 3, 4, 5, 6, 7, 8};
	__asm__ volatile("vmovdqu %0, %%ymm7" : : "m"(junk) : "xmm7");
}

static void test_avx_state(void) {
	if (!avx_usable()) {
		printf("ctest: system extras: no AVX here, its checks skipped\n");
		return;
	}
	pthread_t threads[4];
	for (int i = 0; i < 4; i++)
		pthread_create(&threads[i], NULL, ymm_thread, (void *)(uintptr_t)(0x10000000u * (i + 1)));
	int good = 1;
	for (int i = 0; i < 4; i++) {
		void *result = NULL;
		pthread_join(threads[i], &result);
		good &= result == (void *)1;
	}
	CHECK(good, "YMM registers survive thread switches");

	/* A handler that uses YMM7 leaves the interrupted code's alone. */
	struct sigaction action;
	memset(&action, 0, sizeof(action));
	action.sa_handler = clobber_ymm;
	sigaction(SIGUSR1, &action, NULL);
	unsigned int in[8], out[8];
	for (int i = 0; i < 8; i++)
		in[i] = 0xA5A50000u + i;
	long thread_id = fpos_syscall0(FPOS_CALL_GET_THREAD_ID);
	__asm__ volatile("vmovdqu %0, %%ymm7" : : "m"(in) : "xmm7");
	/* The handler runs on the way back from this call. */
	fpos_syscall3(FPOS_CALL_SEND_THREAD_SIGNAL, 0, thread_id, SIGUSR1);
	__asm__ volatile("vmovdqu %%ymm7, %0" : "=m"(out));
	CHECK(memcmp(in, out, sizeof(in)) == 0, "YMM7 kept across a signal handler (%#x %#x)", out[0], out[7]);
	signal(SIGUSR1, SIG_DFL);
}
#else
static void test_avx_state(void) {
}
#endif

void test_system_extras(void) {
	test_avx_state();
	test_socket_options();
	test_file_copies();
	test_interface_addresses();
	test_memory_barrier();
}
