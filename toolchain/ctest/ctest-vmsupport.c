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

/* What a virtual machine with a compiler (a Java VM) asks of the system
   (docs/architecture/openjdk.md): fault handlers that read and change
   the interrupted registers and resume elsewhere, with the fault's real
   si_code and address; floating point state kept across a handler that
   interrupts; signals to one thread (pthread_kill); reserving address
   space and committing it with mprotect; madvise MADV_DONTNEED;
   writable and executable code memory once asked for; mmap address
   hints below the allocation area; resource limits and usage; the main
   thread's stack; processor sets. */

#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <fenv.h>
#include <pthread.h>
#include <pthread_np.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/times.h>
#include <sys/wait.h>
#include <time.h>
#include <ucontext.h>
#include <unistd.h>
#include <freepascalos/memory-policy.h>
#include <freepascalos/syscall.h>

#include "ctest.h"

#define PAGE 4096

/* --- Fault handlers that resume elsewhere ------------------------------- */

/* Where the handler sends the faulting code, and what it saw. */
static volatile uintptr_t resume_address;
static volatile int fault_code;
static volatile uintptr_t fault_address;
static volatile int fault_signal;
static volatile long fault_trap_number;

static void on_fault_resume(int signal, siginfo_t *info, void *context) {
	ucontext_t *uc = context;
	fault_signal = signal;
	fault_code = info->si_code;
	fault_address = (uintptr_t)info->si_addr;
#if defined(__x86_64__)
	fault_trap_number = uc->uc_mcontext.gregs[REG_TRAPNO];
	uc->uc_mcontext.gregs[REG_RIP] = (long)resume_address;
	uc->uc_mcontext.gregs[REG_RAX] = 42;
#else
	fault_trap_number = -1;
	uc->uc_mcontext.pc = resume_address;
	uc->uc_mcontext.regs[0] = 42;
#endif
}

/* Loads from Address; the fault handler resumes after the load with 42
   in the result register. */
static long load_resuming(const volatile long *address) {
	long value;
#if defined(__x86_64__)
	__asm__ volatile(
		"leaq 1f(%%rip), %%rcx\n\t"
		"movq %%rcx, %[resume]\n\t"
		"movq (%[address]), %%rax\n\t"
		"movq $1, %%rax\n"
		"1:\n\t"
		: "=a"(value), [resume] "=m"(resume_address)
		: [address] "r"(address)
		: "rcx", "memory");
#else
	register long result __asm__("x0");
	__asm__ volatile(
		"adr x9, 1f\n\t"
		"str x9, %[resume]\n\t"
		"ldr x0, [%[address]]\n\t"
		"mov x0, #1\n"
		"1:\n\t"
		: "=r"(result), [resume] "=m"(resume_address)
		: [address] "r"(address)
		: "x9", "memory");
	value = result;
#endif
	return value;
}

#if defined(__x86_64__)
/* Divides by Divisor (0: the fault); resumes after the division with 42. */
static long divide_resuming(long dividend, long divisor) {
	long value;
	__asm__ volatile(
		"leaq 1f(%%rip), %%rcx\n\t"
		"movq %%rcx, %[resume]\n\t"
		"cqto\n\t"
		"idivq %[divisor]\n\t"
		"movq $1, %%rax\n"
		"1:\n\t"
		: "=a"(value), [resume] "=m"(resume_address)
		: "a"(dividend), [divisor] "r"(divisor)
		: "rcx", "rdx", "memory");
	return value;
}
#endif

static void test_resuming_faults(void) {
	struct sigaction action, old_segv, old_fpe;
	memset(&action, 0, sizeof(action));
	action.sa_sigaction = on_fault_resume;
	action.sa_flags = SA_SIGINFO;
	sigaction(SIGSEGV, &action, &old_segv);
	sigaction(SIGFPE, &action, &old_fpe);

	/* An address nothing is mapped at: SEGV_MAPERR, with its address. */
	volatile long *unmapped = (volatile long *)(uintptr_t)0x10008;
	long value = load_resuming(unmapped);
	CHECK(value == 42, "resumed with the handler's register: %ld", value);
	CHECK(fault_signal == SIGSEGV && fault_code == SEGV_MAPERR, "signal %d code %d", fault_signal, fault_code);
	CHECK(fault_address == 0x10008, "si_addr %#lx", (unsigned long)fault_address);
#if defined(__x86_64__)
	CHECK(fault_trap_number == 14, "REG_TRAPNO %ld", fault_trap_number);
#endif

	/* A null load (an implicit null check): still a fault with an
	   address, not SI_KERNEL. */
	fault_code = -1;
	value = load_resuming((volatile long *)0);
	CHECK(value == 42 && fault_code == SEGV_MAPERR && fault_address == 0, "null load: %ld code %d addr %#lx",
		value, fault_code, (unsigned long)fault_address);

	/* A page with no access: SEGV_ACCERR. */
	void *page = mmap(NULL, PAGE, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	CHECK(page != MAP_FAILED, "mmap PROT_NONE: %s", strerror(errno));
	if (page != MAP_FAILED) {
		mprotect(page, PAGE, PROT_WRITE | PROT_READ);
		*(volatile long *)page = 7;
		mprotect(page, PAGE, PROT_NONE);
		fault_code = -1;
		value = load_resuming(page);
		CHECK(value == 42 && fault_code == SEGV_ACCERR && fault_address == (uintptr_t)page,
			"protected page: %ld code %d", value, fault_code);
		mprotect(page, PAGE, PROT_READ);
		CHECK(*(volatile long *)page == 7, "kept what it held");
		munmap(page, PAGE);
	}

#if defined(__x86_64__)
	/* Division by zero (an implicit zero check): FPE_INTDIV. */
	value = divide_resuming(100, 0);
	CHECK(value == 42 && fault_signal == SIGFPE && fault_code == FPE_INTDIV, "divide: %ld signal %d code %d", value,
		fault_signal, fault_code);
	CHECK(divide_resuming(100, 5) == 1, "no fault: the code after the division ran");
#endif

	sigaction(SIGSEGV, &old_segv, NULL);
	sigaction(SIGFPE, &old_fpe, NULL);
}

/* --- Floating point state across a handler ------------------------------ */

static volatile sig_atomic_t timer_ticks;
static volatile double handler_sink;

static void on_timer_disturb(int signal) {
	(void)signal;
	/* Other values in every vector register a compiler may use, and
	   another rounding mode. */
	fesetround(FE_DOWNWARD);
	double sum = 0.0;
	for (int i = 1; i < 2000; i++)
		sum += 1.0 / (double)i * 3.25;
	handler_sink = sum;
	timer_ticks++;
}

static double harmonic(int count) {
	double sum = 0.0;
	for (int i = 1; i <= count; i++)
		sum += 1.0 / (double)i;
	return sum;
}

static void test_floating_point_kept(void) {
	struct sigaction action, old;
	memset(&action, 0, sizeof(action));
	action.sa_handler = on_timer_disturb;
	sigaction(SIGALRM, &action, &old);
	fesetround(FE_UPWARD);
	double expected = harmonic(20000);
	struct itimerval timer = {{0, 1000}, {0, 1000}};
	timer_ticks = 0;
	setitimer(ITIMER_REAL, &timer, NULL);
	int mismatches = 0;
	struct timespec start, now;
	clock_gettime(CLOCK_MONOTONIC, &start);
	do {
		if (harmonic(20000) != expected)
			mismatches++;
		clock_gettime(CLOCK_MONOTONIC, &now);
	} while ((now.tv_sec - start.tv_sec) * 1000 + (now.tv_nsec - start.tv_nsec) / 1000000 < 300);
	int rounding = fegetround();
	struct itimerval stop = {{0, 0}, {0, 0}};
	setitimer(ITIMER_REAL, &stop, NULL);
	sigaction(SIGALRM, &old, NULL);
	fesetround(FE_TONEAREST);
	CHECK(timer_ticks > 5, "the handler ran %d times", (int)timer_ticks);
	CHECK(mismatches == 0, "%d sums changed by a handler", mismatches);
	CHECK(rounding == FE_UPWARD, "rounding mode after the handlers: %d", rounding);
}

/* --- pthread_kill to one thread ----------------------------------------- */

static volatile pthread_t signalled_thread;
static volatile int thread_kill_code;
static volatile sig_atomic_t target_ready;
static volatile sig_atomic_t target_done;

static void on_thread_signal(int signal, siginfo_t *info, void *context) {
	(void)signal;
	(void)context;
	signalled_thread = pthread_self();
	thread_kill_code = info->si_code;
}

static void *signal_target(void *argument) {
	(void)argument;
	target_ready = 1;
	while (!target_done)
		sched_yield();
	return NULL;
}

static void test_thread_signals(void) {
	struct sigaction action, old;
	memset(&action, 0, sizeof(action));
	action.sa_sigaction = on_thread_signal;
	action.sa_flags = SA_SIGINFO;
	sigaction(SIGUSR2, &action, &old);
	pthread_t target;
	target_ready = 0;
	target_done = 0;
	signalled_thread = 0;
	pthread_create(&target, NULL, signal_target, NULL);
	while (!target_ready)
		sched_yield();
	CHECK(pthread_kill(target, SIGUSR2) == 0, "pthread_kill");
	for (int i = 0; i < 2000 && !signalled_thread; i++)
		usleep(1000);
	CHECK(pthread_equal(signalled_thread, target), "taken by the thread it was sent to");
	CHECK(thread_kill_code == SI_TKILL, "si_code %d", thread_kill_code);
	CHECK(pthread_kill(target, 0) == 0, "signal 0 to a live thread");
	target_done = 1;
	pthread_join(target, NULL);
	sigaction(SIGUSR2, &old, NULL);
}

/* --- Reserving and committing address space ----------------------------- */

static void test_reserve_commit(void) {
	size_t span = 64 * PAGE;
	char *base = mmap(NULL, span, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
	CHECK(base != MAP_FAILED, "reserve: %s", strerror(errno));
	if (base == MAP_FAILED)
		return;
	/* Commit a piece in the middle, as a heap grows. */
	CHECK(mprotect(base + 8 * PAGE, 16 * PAGE, PROT_READ | PROT_WRITE) == 0, "commit: %s", strerror(errno));
	memset(base + 8 * PAGE, 0x5a, 16 * PAGE);
	CHECK(base[8 * PAGE] == 0x5a && base[24 * PAGE - 1] == 0x5a, "committed pages hold what was written");
	/* Commit with MAP_FIXED over the reservation (the other way). */
	char *fixed = mmap(base + 32 * PAGE, 8 * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED,
		-1, 0);
	CHECK(fixed == base + 32 * PAGE, "MAP_FIXED commit");
	if (fixed != MAP_FAILED)
		fixed[0] = 1;
	/* One mprotect across committed and reserved pieces. */
	CHECK(mprotect(base, span, PROT_READ | PROT_WRITE) == 0, "across pieces: %s", strerror(errno));
	base[0] = 3;
	base[span - 1] = 4;
	CHECK(base[8 * PAGE] == 0x5a && base[32 * PAGE] == 1, "earlier pieces kept");
	/* Uncommit: back to no access, contents dropped (as a VM shrinks). */
	CHECK(mprotect(base + 8 * PAGE, 16 * PAGE, PROT_NONE) == 0, "uncommit");
	CHECK(madvise(base + 8 * PAGE, 16 * PAGE, MADV_DONTNEED) == 0, "madvise on no access: %s", strerror(errno));
	CHECK(mprotect(base + 8 * PAGE, 16 * PAGE, PROT_READ | PROT_WRITE) == 0, "commit again");
	CHECK(base[8 * PAGE] == 0 && base[24 * PAGE - 1] == 0, "dropped pages read zeros");
	/* Partial munmap, and mprotect over the hole: ENOMEM. */
	CHECK(munmap(base + 40 * PAGE, 4 * PAGE) == 0, "partial munmap");
	errno = 0;
	CHECK(mprotect(base + 36 * PAGE, 16 * PAGE, PROT_READ) < 0 && errno == ENOMEM, "over a hole: %s",
		strerror(errno));
	munmap(base, span);
}

static void test_discard(void) {
	char *memory = mmap(NULL, 8 * PAGE, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	CHECK(memory != MAP_FAILED, "mmap");
	if (memory == MAP_FAILED)
		return;
	memset(memory, 0x77, 8 * PAGE);
	CHECK(madvise(memory + PAGE, 2 * PAGE, MADV_DONTNEED) == 0, "MADV_DONTNEED: %s", strerror(errno));
	CHECK(memory[PAGE] == 0 && memory[3 * PAGE - 1] == 0, "dropped pages read zeros");
	CHECK(memory[0] == 0x77 && memory[3 * PAGE] == 0x77, "the pages around keep theirs");
	CHECK(madvise(memory + 4 * PAGE, PAGE, MADV_FREE) == 0 && memory[4 * PAGE] == 0, "MADV_FREE");
	memory[PAGE] = 9;
	CHECK(memory[PAGE] == 9, "still writable after");
	CHECK(posix_madvise(memory, PAGE, POSIX_MADV_DONTNEED) == 0 && memory[0] == 0x77,
		"posix_madvise keeps what the pages hold");
	CHECK(madvise(memory, PAGE, MADV_WILLNEED) == 0, "advice");
	errno = 0;
	CHECK(madvise(memory + 1, PAGE, MADV_DONTNEED) < 0 && errno == EINVAL, "unaligned");
	munmap(memory, 8 * PAGE);
	errno = 0;
	CHECK(madvise(memory, PAGE, MADV_DONTNEED) < 0 && errno == ENOMEM, "nothing mapped: %s", strerror(errno));
}

/* --- Code memory --------------------------------------------------------- */

typedef int (*answer_function)(void);

static void write_answer(unsigned char *code) {
#if defined(__x86_64__)
	static const unsigned char answer[] = {0xb8, 0x2a, 0x00, 0x00, 0x00, 0xc3}; /* mov eax, 42; ret */
	memcpy(code, answer, sizeof(answer));
#else
	static const uint32_t answer[] = {0x52800540, 0xd65f03c0}; /* mov w0, #42; ret */
	memcpy(code, answer, sizeof(answer));
	__builtin___clear_cache((char *)code, (char *)code + sizeof(answer));
#endif
}

static void test_writable_code(void) {
	pid_t child = fork();
	if (child == 0) {
		/* Without the policy: no writable and executable memory. */
		void *refused = mmap(NULL, PAGE, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
		if (refused != MAP_FAILED)
			_exit(1);
		/* Through <freepascalos/memory-policy.h>, which adds to the policy. */
		if (fpos_allow_dynamic_code() != 0 || fpos_allow_writable_code() != 0)
			_exit(2);
		long policy = fpos_syscall1(FPOS_CALL_SET_MEMORY_POLICY,
			FPOS_MEMORY_POLICY_ALLOW_DYNAMIC_CODE | FPOS_MEMORY_POLICY_ALLOW_WRITABLE_CODE);
		if (policy != (FPOS_MEMORY_POLICY_ALLOW_DYNAMIC_CODE | FPOS_MEMORY_POLICY_ALLOW_WRITABLE_CODE))
			_exit(7);
		unsigned char *code = mmap(NULL, PAGE, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
		if (code == MAP_FAILED)
			_exit(3);
		write_answer(code);
		if (((answer_function)(void *)code)() != 42)
			_exit(4);
		/* Patched in place while executable, as a JIT patches calls. */
		code[1] = 0x2b;
#if defined(__aarch64__)
		((uint32_t *)code)[0] = 0x52800560; /* mov w0, #43 */
		__builtin___clear_cache((char *)code, (char *)code + 8);
#endif
		if (((answer_function)(void *)code)() != 43)
			_exit(5);
		/* The program's own zeroed data (an emulator's recompiler that
		   keeps its code cache in a static array, as Mupen64Plus does). */
		static unsigned char static_cache[4 * PAGE] __attribute__((aligned(PAGE)));
		if (mprotect(static_cache, sizeof(static_cache), PROT_READ | PROT_WRITE | PROT_EXEC) != 0)
			_exit(8);
		write_answer(static_cache + PAGE);
		if (((answer_function)(void *)(static_cache + PAGE))() != 42)
			_exit(9);
		/* mprotect to and from RWX too. */
		if (mprotect(code, PAGE, PROT_READ | PROT_EXEC) != 0 ||
			mprotect(code, PAGE, PROT_READ | PROT_WRITE | PROT_EXEC) != 0)
			_exit(6);
		_exit(0);
	}
	int status = -1;
	waitpid(child, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "writable code: child status %#x", status);
}

/* --- Address hints -------------------------------------------------------- */

static void test_low_hint(void) {
	/* Below 32 GiB, where a Java VM wants its heap. */
	void *wanted = (void *)(uintptr_t)0x700000000ULL;
	void *got = mmap(wanted, 16 * PAGE, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS | MAP_NORESERVE, -1, 0);
	CHECK(got == wanted, "hint taken: %p", got);
	if (got != MAP_FAILED)
		munmap(got, 16 * PAGE);
	/* MAP_FIXED_NOREPLACE where something is: EEXIST. */
	void *first = mmap(wanted, PAGE, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	errno = 0;
	void *second = mmap(wanted, PAGE, PROT_READ, MAP_PRIVATE | MAP_ANONYMOUS | MAP_FIXED_NOREPLACE, -1, 0);
	CHECK(first == wanted && second == MAP_FAILED && errno == EEXIST, "MAP_FIXED_NOREPLACE: %s", strerror(errno));
	if (first != MAP_FAILED)
		munmap(first, PAGE);
}

/* --- Limits and usage ------------------------------------------------------ */

static void spin_for(long milliseconds) {
	struct timespec start, now;
	clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start);
	do
		clock_gettime(CLOCK_THREAD_CPUTIME_ID, &now);
	while ((now.tv_sec - start.tv_sec) * 1000 + (now.tv_nsec - start.tv_nsec) / 1000000 < milliseconds);
}

static long milliseconds_of(struct timeval value) {
	return value.tv_sec * 1000 + value.tv_usec / 1000;
}

static void test_limits(void) {
	struct rlimit limit;
	CHECK(getrlimit(RLIMIT_NOFILE, &limit) == 0 && limit.rlim_cur > 0 && limit.rlim_cur <= limit.rlim_max,
		"RLIMIT_NOFILE");
	CHECK(sysconf(_SC_OPEN_MAX) == (long)limit.rlim_cur, "_SC_OPEN_MAX is the limit");
	CHECK(getrlimit(RLIMIT_STACK, &limit) == 0 && limit.rlim_cur == 8 * 1024 * 1024, "RLIMIT_STACK %lu",
		(unsigned long)limit.rlim_cur);
	CHECK(getrlimit(RLIMIT_CORE, &limit) == 0 && limit.rlim_cur == 0 && limit.rlim_max == 0, "RLIMIT_CORE");
	CHECK(getrlimit(RLIMIT_AS, &limit) == 0 && limit.rlim_cur == RLIM_INFINITY, "RLIMIT_AS");
	struct rlimit cpu = {10, 10};
	errno = 0;
	CHECK(setrlimit(RLIMIT_CPU, &cpu) < 0 && errno == EINVAL, "a limit the system does not keep is refused");
	cpu.rlim_cur = cpu.rlim_max = RLIM_INFINITY;
	CHECK(setrlimit(RLIMIT_CPU, &cpu) == 0, "RLIM_INFINITY is what it is");

	pid_t child = fork();
	if (child == 0) {
		/* Lowered, it is enforced: the 33rd descriptor fails. */
		struct rlimit low = {32, 32};
		if (setrlimit(RLIMIT_NOFILE, &low) != 0)
			_exit(1);
		struct rlimit now;
		if (getrlimit(RLIMIT_NOFILE, &now) != 0 || now.rlim_cur != 32)
			_exit(2);
		int opened = 0;
		while (open("/dev/null", O_RDONLY) >= 0)
			opened++;
		if (errno != EMFILE)
			_exit(3);
		/* Three standard descriptors and what ctest had open. */
		if (opened > 32 || opened < 16)
			_exit(4);
		/* The commit limit. */
		struct rlimit data = {64 * 1024 * 1024, 64 * 1024 * 1024};
		if (setrlimit(RLIMIT_DATA, &data) != 0)
			_exit(5);
		void *big = mmap(NULL, 256 * 1024 * 1024, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
		if (big != MAP_FAILED)
			_exit(6);
		_exit(0);
	}
	int status = -1;
	waitpid(child, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "lowered limits: child status %#x", status);
}

static void test_usage(void) {
	spin_for(120);
	struct rusage usage;
	CHECK(getrusage(RUSAGE_SELF, &usage) == 0, "RUSAGE_SELF");
	CHECK(milliseconds_of(usage.ru_utime) + milliseconds_of(usage.ru_stime) >= 100, "process time %ld + %ld ms",
		milliseconds_of(usage.ru_utime), milliseconds_of(usage.ru_stime));
	CHECK(usage.ru_maxrss > 0, "ru_maxrss %ld KiB", usage.ru_maxrss);
	CHECK(usage.ru_nvcsw + usage.ru_nivcsw > 0, "switches");
	CHECK(getrusage(RUSAGE_THREAD, &usage) == 0 &&
			milliseconds_of(usage.ru_utime) + milliseconds_of(usage.ru_stime) >= 100,
		"RUSAGE_THREAD");

	struct rusage before;
	getrusage(RUSAGE_CHILDREN, &before);
	pid_t child = fork();
	if (child == 0) {
		spin_for(150);
		_exit(0);
	}
	waitpid(child, NULL, 0);
	CHECK(getrusage(RUSAGE_CHILDREN, &usage) == 0, "RUSAGE_CHILDREN");
	long child_ms = milliseconds_of(usage.ru_utime) + milliseconds_of(usage.ru_stime) -
		milliseconds_of(before.ru_utime) - milliseconds_of(before.ru_stime);
	CHECK(child_ms >= 120, "the child waited for: %ld ms", child_ms);
	CHECK(usage.ru_maxrss > 0, "the children's peak");

	struct tms times_now;
	clock_t real = times(&times_now);
	long ticks = sysconf(_SC_CLK_TCK);
	CHECK(real != (clock_t)-1 && times_now.tms_utime + times_now.tms_stime >= ticks / 10, "times() own %ld",
		(long)(times_now.tms_utime + times_now.tms_stime));
	CHECK(times_now.tms_cutime + times_now.tms_cstime >= ticks / 10, "times() children %ld",
		(long)(times_now.tms_cutime + times_now.tms_cstime));
	errno = 0;
	CHECK(getrusage(5, &usage) < 0 && errno == EINVAL, "unknown scope");
}

/* --- The main thread's stack and processor sets ----------------------------- */

static void test_main_stack(void) {
	pthread_attr_t attributes;
	void *address = NULL;
	size_t size = 0;
	int local = 0;
	pthread_attr_init(&attributes);
	CHECK(pthread_attr_get_np(pthread_self(), &attributes) == 0, "pthread_attr_get_np on the main thread");
	pthread_attr_getstack(&attributes, &address, &size);
	CHECK(size == 8 * 1024 * 1024, "main stack size %zu", size);
	CHECK((char *)address <= (char *)&local && (char *)&local < (char *)address + size, "a local lies in it");
	pthread_attr_destroy(&attributes);

	/* glibc's name for it (HotSpot 8 asks by it), which initializes the
	   attributes itself. */
	address = NULL;
	size = 0;
	CHECK(pthread_getattr_np(pthread_self(), &attributes) == 0, "pthread_getattr_np on the main thread");
	pthread_attr_getstack(&attributes, &address, &size);
	CHECK(size == 8 * 1024 * 1024, "pthread_getattr_np: main stack size %zu", size);
	CHECK((char *)address <= (char *)&local && (char *)&local < (char *)address + size,
		"pthread_getattr_np: a local lies in it");
	pthread_attr_destroy(&attributes);
}

/* A created thread's own attributes: its stack of the size asked for,
   holding its locals, and joinable. */
static void *stack_reporter(void *argument) {
	size_t *answer = argument;
	pthread_attr_t attributes;
	void *address = NULL;
	size_t size = 0;
	int state = -1;
	int local = 0;
	if (pthread_getattr_np(pthread_self(), &attributes) != 0)
		return (void *)2;
	pthread_attr_getstack(&attributes, &address, &size);
	pthread_attr_getdetachstate(&attributes, &state);
	pthread_attr_destroy(&attributes);
	if (!((char *)address <= (char *)&local && (char *)&local < (char *)address + size))
		return (void *)3;
	if (state != PTHREAD_CREATE_JOINABLE)
		return (void *)4;
	answer[0] = size;
	return (void *)1;
}

static void test_thread_attributes(void) {
	pthread_attr_t attributes;
	pthread_t thread;
	size_t answer[1] = {0};
	void *result = NULL;
	pthread_attr_init(&attributes);
	pthread_attr_setstacksize(&attributes, 512 * 1024);
	CHECK(pthread_create(&thread, &attributes, stack_reporter, answer) == 0, "thread with a 512 KiB stack");
	pthread_attr_destroy(&attributes);
	pthread_join(thread, &result);
	CHECK(result == (void *)1, "pthread_getattr_np in the thread: %ld", (long)(intptr_t)result);
	CHECK(answer[0] >= 512 * 1024, "its stack is %zu bytes", answer[0]);
}

static void *pinned_thread(void *argument) {
	(void)argument;
	int target = sysconf(_SC_NPROCESSORS_ONLN) > 1 ? 1 : 0;
	cpu_set_t one;
	CPU_ZERO(&one);
	CPU_SET(target, &one);
	if (pthread_setaffinity_np(pthread_self(), sizeof(one), &one) != 0)
		return (void *)2;
	cpu_set_t now;
	if (pthread_getaffinity_np(pthread_self(), sizeof(now), &now) != 0 || CPU_COUNT(&now) != 1)
		return (void *)3;
	for (int i = 0; i < 50; i++) {
		sched_yield();
		if (sched_getcpu() != target)
			return (void *)4;
	}
	return (void *)1;
}

static void test_processor_sets(void) {
	cpu_set_t set;
	CPU_ZERO(&set);
	CHECK(sched_getaffinity(0, sizeof(set), &set) == 0, "sched_getaffinity: %s", strerror(errno));
	long online = sysconf(_SC_NPROCESSORS_ONLN);
	CHECK(CPU_COUNT(&set) == online, "%d in the set, %ld online", CPU_COUNT(&set), online);
	pid_t child = fork();
	if (child == 0) {
		cpu_set_t one;
		CPU_ZERO(&one);
		CPU_SET(0, &one);
		if (sched_setaffinity(getpid(), sizeof(one), &one) != 0)
			_exit(1);
		cpu_set_t now;
		if (sched_getaffinity(getpid(), sizeof(now), &now) != 0 || CPU_COUNT(&now) != 1 || !CPU_ISSET(0, &now))
			_exit(2);
		_exit(0);
	}
	int status = -1;
	waitpid(child, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "narrowed in a child: status %#x", status);
	errno = 0;
	CHECK(sched_getaffinity(999999, sizeof(set), &set) < 0 && errno == ESRCH, "no such process");

	/* One thread narrowed alone runs where it was put. */
	pthread_t pinned;
	pthread_create(&pinned, NULL, pinned_thread, NULL);
	void *outcome = NULL;
	pthread_join(pinned, &outcome);
	CHECK(outcome == (void *)1, "a thread on processor %d only ran there", online > 1 ? 1 : 0);
	CPU_ZERO(&set);
	CHECK(sched_getaffinity(0, sizeof(set), &set) == 0 && CPU_COUNT(&set) == online, "the others keep theirs");
	int cpu = sched_getcpu();
	CHECK(cpu >= 0 && cpu < online, "sched_getcpu %d", cpu);
}

/* --- Timeouts below a millisecond ------------------------------------------ */

static long elapsed_microseconds(const struct timespec *start) {
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (now.tv_sec - start->tv_sec) * 1000000L + (now.tv_nsec - start->tv_nsec) / 1000;
}

static void on_alarm_cut(int signal) {
	(void)signal;
}

static void test_precise_timeouts(void) {
	struct timespec start, short_sleep = {0, 100000};
	clock_gettime(CLOCK_MONOTONIC, &start);
	for (int i = 0; i < 20; i++)
		nanosleep(&short_sleep, NULL);
	long average = elapsed_microseconds(&start) / 20;
	CHECK(average >= 100 && average < 800, "nanosleep 100 us took %ld us", average);

	pthread_mutex_t mutex = PTHREAD_MUTEX_INITIALIZER;
	pthread_cond_t condition;
	pthread_condattr_t attributes;
	pthread_condattr_init(&attributes);
	pthread_condattr_setclock(&attributes, CLOCK_MONOTONIC);
	pthread_cond_init(&condition, &attributes);
	pthread_mutex_lock(&mutex);
	int timed_out = 0;
	clock_gettime(CLOCK_MONOTONIC, &start);
	for (int i = 0; i < 20; i++) {
		struct timespec deadline;
		clock_gettime(CLOCK_MONOTONIC, &deadline);
		deadline.tv_nsec += 200000;
		if (deadline.tv_nsec >= 1000000000) {
			deadline.tv_sec++;
			deadline.tv_nsec -= 1000000000;
		}
		if (pthread_cond_timedwait(&condition, &mutex, &deadline) == ETIMEDOUT)
			timed_out++;
	}
	average = elapsed_microseconds(&start) / 20;
	pthread_mutex_unlock(&mutex);
	pthread_cond_destroy(&condition);
	CHECK(timed_out == 20 && average >= 150 && average < 900, "cond_timedwait 200 us: %d timed out, %ld us",
		timed_out, average);

	/* Cut short by a signal: what is left comes back. */
	struct sigaction action, old;
	memset(&action, 0, sizeof(action));
	action.sa_handler = on_alarm_cut;
	sigaction(SIGALRM, &action, &old);
	struct itimerval timer = {{0, 0}, {0, 20000}};
	setitimer(ITIMER_REAL, &timer, NULL);
	struct timespec long_sleep = {1, 0}, left = {0, 0};
	errno = 0;
	int result = nanosleep(&long_sleep, &left);
	CHECK(result < 0 && errno == EINTR && left.tv_sec == 0 && left.tv_nsec > 500000000,
		"interrupted: %d %s, %ld ns left", result, strerror(errno), left.tv_nsec);
	sigaction(SIGALRM, &old, NULL);
}

/* --- fcntl record locks -------------------------------------------------- */

static int set_lock(int fd, int command, short type, off_t start, off_t length) {
	struct flock lock;
	memset(&lock, 0, sizeof(lock));
	lock.l_type = type;
	lock.l_whence = SEEK_SET;
	lock.l_start = start;
	lock.l_len = length;
	return fcntl(fd, command, &lock);
}

static void test_record_locks(void) {
	const char *path = "/tmp/ctest-record-locks";
	int fd = open(path, O_RDWR | O_CREAT | O_TRUNC, 0644);
	CHECK(fd >= 0, "open: %s", strerror(errno));
	if (fd < 0)
		return;
	CHECK(set_lock(fd, F_SETLK, F_WRLCK, 0, 100) == 0, "write lock 0-99");
	CHECK(set_lock(fd, F_SETLK, F_RDLCK, 200, 0) == 0, "read lock from 200 on");
	int to_child[2], to_parent[2];
	pipe(to_child);
	pipe(to_parent);
	pid_t parent = getpid();
	pid_t child = fork();
	if (child == 0) {
		int failures = 0;
		int own = open(path, O_RDWR);
		errno = 0;
		if (!(set_lock(own, F_SETLK, F_WRLCK, 50, 10) < 0 && (errno == EAGAIN || errno == EACCES)))
			failures |= 1;
		struct flock probe;
		memset(&probe, 0, sizeof(probe));
		probe.l_type = F_WRLCK;
		probe.l_start = 90;
		probe.l_len = 20;
		if (fcntl(own, F_GETLK, &probe) != 0 || probe.l_type != F_WRLCK || probe.l_pid != parent ||
			probe.l_start != 0 || probe.l_len != 100)
			failures |= 2;
		if (set_lock(own, F_SETLK, F_WRLCK, 100, 50) != 0)
			failures |= 4;
		/* Read locks share. */
		if (set_lock(own, F_SETLK, F_RDLCK, 300, 10) != 0)
			failures |= 8;
		/* Hold 150 for the deadlock, tell the parent, then wait for 0-99. */
		if (set_lock(own, F_SETLK, F_WRLCK, 150, 1) != 0)
			failures |= 16;
		char note = 'r';
		write(to_parent[1], &note, 1);
		/* Blocks until the parent closes a descriptor of the file. */
		if (set_lock(own, F_SETLKW, F_WRLCK, 0, 10) != 0)
			failures |= 32;
		_exit(failures);
	}
	char note;
	read(to_parent[0], &note, 1);
	usleep(50000);
	/* The child waits for 0-99, which the parent holds: the parent
	   waiting for the child's 150 would never end. */
	errno = 0;
	CHECK(set_lock(fd, F_SETLKW, F_WRLCK, 150, 1) < 0 && errno == EDEADLK, "deadlock found: %s", strerror(errno));
	/* Closing another descriptor of the file gives up every lock. */
	int other = open(path, O_RDONLY);
	close(other);
	int status = -1;
	waitpid(child, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "child: status %#x", status);
	struct flock probe;
	memset(&probe, 0, sizeof(probe));
	probe.l_type = F_WRLCK;
	probe.l_len = 0;
	CHECK(fcntl(fd, F_GETLK, &probe) == 0 && probe.l_type == F_UNLCK, "the child's locks went with it");
	close(fd);
	close(to_child[0]);
	close(to_child[1]);
	close(to_parent[0]);
	close(to_parent[1]);
	unlink(path);
}

/* --- MAP_SHARED | MAP_ANONYMOUS across fork ------------------------------- */

static void test_shared_anonymous(void) {
	size_t length = 3 * 4096;
	volatile int *shared = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_ANONYMOUS, -1, 0);
	CHECK(shared != MAP_FAILED, "mmap shared anonymous: %s", strerror(errno));
	if (shared == MAP_FAILED)
		return;
	CHECK(shared[0] == 0 && shared[2048] == 0, "zero filled");
	shared[0] = 7;
	int ready[2];
	pipe(ready);
	pid_t child = fork();
	if (child == 0) {
		int failures = shared[0] == 7 ? 0 : 1;
		shared[1] = 11;
		shared[2048] = 13;
		char note;
		write(ready[1], "c", 1);
		/* The parent writes after the fork: seen here too. */
		for (int i = 0; i < 2000 && shared[3] != 17; i++)
			usleep(1000);
		if (shared[3] != 17)
			failures |= 2;
		(void)note;
		_exit(failures);
	}
	char note;
	read(ready[0], &note, 1);
	CHECK(shared[1] == 11 && shared[2048] == 13, "the child's writes are seen (%d %d)", shared[1], shared[2048]);
	shared[3] = 17;
	int status = -1;
	waitpid(child, &status, 0);
	CHECK(WIFEXITED(status) && WEXITSTATUS(status) == 0, "child status %#x", status);
	close(ready[0]);
	close(ready[1]);
	CHECK(munmap((void *)shared, length) == 0, "munmap");
}

/* POSIX shared memory: shm_open's objects are files of /dev/shm, a folder
   (a memory volume once /etc/fstab is mounted) reached through /dev
   although it is no device. Emulators map one object twice to mirror
   their RAM. */
static void test_shared_memory_objects(void) {
	struct stat information;
	CHECK(stat("/dev/shm", &information) == 0 && S_ISDIR(information.st_mode), "/dev/shm is a folder: %s",
		strerror(errno));
	shm_unlink("/ctest-shm");
	int object = shm_open("/ctest-shm", O_RDWR | O_CREAT | O_EXCL, 0600);
	CHECK(object >= 0, "shm_open: %s", strerror(errno));
	if (object < 0)
		return;
	CHECK(shm_unlink("/ctest-shm") == 0, "shm_unlink: %s", strerror(errno));
	CHECK(ftruncate(object, 2 * 4096) == 0, "ftruncate: %s", strerror(errno));
	unsigned char *views = mmap(NULL, 4 * 4096, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
	CHECK(views != MAP_FAILED, "reserve: %s", strerror(errno));
	if (views == MAP_FAILED) {
		close(object);
		return;
	}
	unsigned char *first = mmap(views, 2 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, object, 0);
	unsigned char *second = mmap(views + 2 * 4096, 2 * 4096, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_FIXED, object, 0);
	CHECK(first == views && second == views + 2 * 4096, "two views at fixed addresses (%p %p)", first, second);
	if (first == views && second == views + 2 * 4096) {
		first[5] = 42;
		second[4096 + 9] = 43;
		CHECK(second[5] == 42 && first[4096 + 9] == 43, "a write through one view is seen through the other");
	}
	munmap(views, 4 * 4096);
	close(object);
	errno = 0;
	CHECK(shm_open("/ctest-shm", O_RDWR, 0) < 0 && errno == ENOENT, "unlinked object gone (%s)", strerror(errno));
}

void test_vm_support(void) {
	test_shared_anonymous();
	test_shared_memory_objects();
	test_record_locks();
	test_precise_timeouts();
	test_resuming_faults();
	test_floating_point_kept();
	test_thread_signals();
	test_reserve_commit();
	test_discard();
	test_writable_code();
	test_low_hint();
	test_limits();
	test_usage();
	test_main_stack();
	test_thread_attributes();
	test_processor_sets();
}
