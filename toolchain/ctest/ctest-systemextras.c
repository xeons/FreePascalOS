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
#include <iconv.h>
#include <ifaddrs.h>
#include <malloc.h>
#include <mntent.h>
#include <net/if.h>
#include <net/if_arp.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <string.h>
#include <sys/membarrier.h>
#include <sys/sendfile.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/sysinfo.h>
#include <sys/xattr.h>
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

/* The mount table from the kernel: the system volume is at /, and the
   entries read back through getmntent_r. */
static void test_mount_entries(void) {
	FILE *table = setmntent("/proc/mounts", "r");
	CHECK(table != NULL, "setmntent /proc/mounts: %s", strerror(errno));
	if (!table)
		return;
	struct mntent entry;
	char line[1024];
	int count = 0, root_seen = 0;
	while (getmntent_r(table, &entry, line, sizeof(line))) {
		count++;
		if (strcmp(entry.mnt_dir, "/") == 0) {
			root_seen = 1;
			CHECK(entry.mnt_type[0] != 0 && entry.mnt_fsname[0] != 0, "the root's type and source");
			CHECK(hasmntopt(&entry, "rw") || hasmntopt(&entry, "ro"), "the root's options: %s", entry.mnt_opts);
		}
	}
	/* Read again after rewind, as the JDK does. */
	rewind(table);
	int again = 0;
	while (getmntent_r(table, &entry, line, sizeof(line)))
		again++;
	endmntent(table);
	CHECK(count > 0 && root_seen, "%d mounts, / listed: %d", count, root_seen);
	CHECK(again == count, "rewind reads the table again (%d of %d)", again, count);
	FILE *mtab = setmntent(MOUNTED, "r");
	CHECK(mtab != NULL && getmntent(mtab) != NULL, "/etc/mtab lists the mounts too");
	if (mtab)
		endmntent(mtab);
}

/* Linux's interface requests on a socket, as getifaddrs sees them. */
static void test_interface_requests(void) {
	int sock = socket(AF_INET, SOCK_DGRAM, 0);
	CHECK(sock >= 0, "a socket for the requests");
	if (sock < 0)
		return;
	struct ifconf configuration;
	memset(&configuration, 0, sizeof(configuration));
	CHECK(ioctl(sock, SIOCGIFCONF, &configuration) == 0 && configuration.ifc_len >= (int)sizeof(struct ifreq),
		"SIOCGIFCONF's length %d", configuration.ifc_len);
	struct ifreq entries[8];
	configuration.ifc_len = sizeof(entries);
	configuration.ifc_req = entries;
	int loopback_found = 0;
	if (ioctl(sock, SIOCGIFCONF, &configuration) == 0) {
		for (int i = 0; i < configuration.ifc_len / (int)sizeof(struct ifreq); i++) {
			struct sockaddr_in *in = (struct sockaddr_in *)&entries[i].ifr_addr;
			if (in->sin_addr.s_addr == htonl(0x7F000001))
				loopback_found = 1;
		}
	}
	CHECK(loopback_found, "SIOCGIFCONF lists 127.0.0.1");
	struct ifreq request;
	memset(&request, 0, sizeof(request));
	strcpy(request.ifr_name, "lo");
	CHECK(ioctl(sock, SIOCGIFFLAGS, &request) == 0 && (request.ifr_flags & IFF_LOOPBACK) && (request.ifr_flags & IFF_UP),
		"SIOCGIFFLAGS lo %#x", request.ifr_flags);
	CHECK(ioctl(sock, SIOCGIFINDEX, &request) == 0 && request.ifr_ifindex > 0, "SIOCGIFINDEX lo");
	int index = request.ifr_ifindex;
	memset(&request, 0, sizeof(request));
	request.ifr_ifindex = index;
	CHECK(ioctl(sock, SIOCGIFNAME, &request) == 0 && strcmp(request.ifr_name, "lo") == 0, "SIOCGIFNAME %d", index);
	CHECK(ioctl(sock, SIOCGIFMTU, &request) == 0 && request.ifr_mtu > 0, "SIOCGIFMTU %d", request.ifr_mtu);
	strcpy(request.ifr_name, "lo");
	CHECK(ioctl(sock, SIOCGIFNETMASK, &request) == 0 &&
		((struct sockaddr_in *)&request.ifr_netmask)->sin_addr.s_addr == htonl(0xFF000000), "SIOCGIFNETMASK lo");
	CHECK(ioctl(sock, SIOCGIFHWADDR, &request) == 0 && request.ifr_hwaddr.sa_family == ARPHRD_LOOPBACK,
		"SIOCGIFHWADDR lo family %d", request.ifr_hwaddr.sa_family);
	strcpy(request.ifr_name, "nosuch9");
	CHECK(ioctl(sock, SIOCGIFFLAGS, &request) < 0 && errno == ENODEV, "an unknown interface: %s", strerror(errno));
	close(sock);
}

/* sysinfo and getloadavg, the extended attribute calls (none kept: ENOTSUP) and
   glibc's XSI strerror_r. */
extern int __xpg_strerror_r(int, char *, size_t);

static void test_system_information(void) {
	struct sysinfo info;
	CHECK(sysinfo(&info) == 0 && info.totalram > 0 && info.freeram <= info.totalram && info.mem_unit == 1
		&& info.procs > 0, "sysinfo: %lu of %lu bytes free, %u processes", info.freeram, info.totalram, info.procs);
	CHECK(get_nprocs() >= 1 && get_nprocs_conf() >= get_nprocs(), "get_nprocs %d", get_nprocs());
	double loads[3] = {-1, -1, -1};
	CHECK(getloadavg(loads, 3) == 3 && loads[0] >= 0 && loads[1] >= 0 && loads[2] >= 0
		&& loads[0] < 100000 && loads[2] < 100000,
		"getloadavg %.2f %.2f %.2f", loads[0], loads[1], loads[2]);
	char value[16];
	CHECK(getxattr("/", "user.test", value, sizeof(value)) < 0 && errno == ENOTSUP, "getxattr: ENOTSUP");
	CHECK(getxattr("/no/such/file", "user.test", value, sizeof(value)) < 0 && errno == ENOENT, "getxattr: ENOENT");
	char text[64];
	CHECK(__xpg_strerror_r(ENOENT, text, sizeof(text)) == 0 && text[0], "__xpg_strerror_r: %s", text);
	CHECK(__xpg_strerror_r(ENOENT, text, 3) == ERANGE, "__xpg_strerror_r: short buffer");
}

/* iconv between UTF-8, Latin-1, UTF-16 and ASCII; memalign. */
static void test_character_sets(void) {
	iconv_t to_latin1 = iconv_open("ISO-8859-1", "UTF-8");
	CHECK(to_latin1 != (iconv_t)-1, "iconv_open UTF-8 to Latin-1");
	char source[] = "caf\xC3\xA9";
	char target[16];
	char *in = source, *out = target;
	size_t in_left = 5, out_left = sizeof(target);
	CHECK(iconv(to_latin1, &in, &in_left, &out, &out_left) == 0 && out - target == 4 &&
		(unsigned char)target[3] == 0xE9 && in_left == 0, "UTF-8 to Latin-1");
	iconv_close(to_latin1);
	iconv_t to_utf16 = iconv_open("UTF-16LE", "UTF-8");
	char pile[] = "\xF0\x9F\x98\x80";
	in = pile;
	in_left = 4;
	out = target;
	out_left = sizeof(target);
	CHECK(iconv(to_utf16, &in, &in_left, &out, &out_left) == 0 && out - target == 4 &&
		(unsigned char)target[0] == 0x3D && (unsigned char)target[1] == 0xD8, "UTF-8 to UTF-16LE (a surrogate pair)");
	iconv_close(to_utf16);
	iconv_t to_ascii = iconv_open("ASCII", "UTF-8");
	in = source;
	in_left = 5;
	out = target;
	out_left = sizeof(target);
	CHECK(iconv(to_ascii, &in, &in_left, &out, &out_left) == (size_t)-1 && errno == EILSEQ && in_left == 2,
		"ASCII cannot hold e-acute");
	iconv_close(to_ascii);
	iconv_t translit = iconv_open("ASCII//TRANSLIT", "UTF-8");
	in = source;
	in_left = 5;
	out = target;
	out_left = sizeof(target);
	CHECK(iconv(translit, &in, &in_left, &out, &out_left) == 1 && memcmp(target, "caf?", 4) == 0, "//TRANSLIT");
	iconv_close(translit);
	char cut[] = "\xC3";
	iconv_t utf8 = iconv_open("UTF-16", "UTF-8");
	in = cut;
	in_left = 1;
	out = target;
	out_left = sizeof(target);
	CHECK(iconv(utf8, &in, &in_left, &out, &out_left) == (size_t)-1 && errno == EINVAL, "an incomplete character");
	iconv_close(utf8);
	CHECK(iconv_open("NO-SUCH-SET", "UTF-8") == (iconv_t)-1 && errno == EINVAL, "an unknown character set");
	void *aligned = memalign(256, 1000);
	CHECK(aligned && ((uintptr_t)aligned & 255) == 0, "memalign 256");
	free(aligned);
	void *page = valloc(10);
	CHECK(page && ((uintptr_t)page & 4095) == 0, "valloc");
	free(page);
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

/* FIONREAD on a pipe: what is buffered (the JDK drains a finished
   child's output by it). */
static void test_pipe_readable_bytes(void) {
	int ends[2];
	CHECK(pipe(ends) == 0, "pipe: %s", strerror(errno));
	int waiting = -1;
	CHECK(ioctl(ends[0], FIONREAD, &waiting) == 0 && waiting == 0, "empty pipe: %d", waiting);
	CHECK(write(ends[1], "twelve bytes", 12) == 12, "write: %s", strerror(errno));
	close(ends[1]);
	CHECK(ioctl(ends[0], FIONREAD, &waiting) == 0 && waiting == 12, "FIONREAD after a write: %d", waiting);
	char text[8];
	CHECK(read(ends[0], text, 5) == 5, "read: %s", strerror(errno));
	CHECK(ioctl(ends[0], FIONREAD, &waiting) == 0 && waiting == 7, "FIONREAD after a read: %d", waiting);
	close(ends[0]);
}

/* The processor's caches by sysconf (LWJGL asks for the line size). */
static void test_processor_caches(void) {
	long line = sysconf(_SC_LEVEL1_DCACHE_LINESIZE);
	long size = sysconf(_SC_LEVEL1_DCACHE_SIZE);
	long level2 = sysconf(_SC_LEVEL2_CACHE_SIZE);
	/* 0 for caches the processor does not describe (some emulated ones). */
	int described = line >= 16 && (line & (line - 1)) == 0 && size >= 1024 && level2 >= size;
	int undescribed = line == 0 && size == 0;
	CHECK(described || undescribed, "L1 data line %ld, size %ld, L2 %ld", line, size, level2);
}

/* With _GNU_SOURCE, <string.h>'s basename is GNU's (the last part of a
 * path, "" for one ending in a slash) declared as a function, not a
 * macro: "basename" stays usable as a member's name (RetroArch has one). */
struct named_path {
	const char *basename;
};

static void test_gnu_basename(void) {
	struct named_path named = { "member" };
	char *(*function)(const char *) = basename;
	CHECK(strcmp(named.basename, "member") == 0, "a member named basename read '%s'", named.basename);
	CHECK(strcmp(basename("/usr/local/lib/libretro"), "libretro") == 0, "basename of a path");
	CHECK(strcmp(function("/usr/local/lib/"), "") == 0, "GNU basename of a path ending in a slash is empty");
}

/* The large file interfaces (_LARGEFILE64_SOURCE, which _GNU_SOURCE
 * brings): the same functions as without 64, off_t being 64 bits. */
static void test_large_file_interfaces(void) {
	const char *path = "/tmp/ctest-large-file";
	FILE *file = fopen64(path, "w+");
	CHECK(file != NULL, "fopen64 opened %s", path);
	if (!file)
		return;
	fputs("0123456789", file);
	CHECK(fseeko64(file, 4, SEEK_SET) == 0, "fseeko64");
	CHECK(ftello64(file) == 4, "ftello64 gave %lld", (long long)ftello64(file));
	CHECK(fgetc(file) == '4', "the byte at 4");
	CHECK(lseek64(fileno(file), 0, SEEK_END) == 10, "lseek64 to the end");
	struct stat64 information;
	CHECK(fstat64(fileno(file), &information) == 0 && information.st_size == 10, "fstat64");
	CHECK(ftruncate64(fileno(file), 5) == 0, "ftruncate64");
	CHECK(lstat64(path, &information) == 0 && information.st_size == 5, "lstat64 after ftruncate64");
	fclose(file);
	int descriptor = open64(path, O_RDONLY);
	char byte = 0;
	CHECK(descriptor >= 0 && pread64(descriptor, &byte, 1, 2) == 1 && byte == '2', "open64 and pread64");
	if (descriptor >= 0)
		close(descriptor);
	unlink(path);
}

void test_system_extras(void) {
	test_gnu_basename();
	test_large_file_interfaces();
	test_pipe_readable_bytes();
	test_processor_caches();
	test_avx_state();
	test_socket_options();
	test_file_copies();
	test_interface_addresses();
	test_memory_barrier();
	test_mount_entries();
	test_interface_requests();
	test_system_information();
	test_character_sets();
}
