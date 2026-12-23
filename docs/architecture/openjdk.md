# OpenJDK

<!-- summary: what a Java VM asks of the system, the audit against the kernel and C library, the OpenJDK port -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## OpenJDK on FreePascalOS

The goal is OpenJDK 25 (the newest LTS) with the HotSpot server VM (C1
and C2) running Java programs - Minecraft Java Edition among them - with
everything it needs from the system done properly in the kernel and the
C library, not faked in the port. This file holds the audit of what the
JDK uses against what the system has, what was added for it, and the
state of the port (`ports/lang/openjdk`). Open items are in TODO.md,
"OpenJDK and Minecraft".

### What a Java VM asks of the system

HotSpot and the JDK's native libraries were read for the interfaces they
use (`src/hotspot/os/{linux,bsd,posix}`, `os_cpu/*_x86`,
`src/java.base/{unix,linux}/native`, the configure checks):

- **Signals as part of execution.** Implicit null checks, division by
  zero, stack banging and safepoint polls are loads, divisions and
  touches of guard pages that fault on purpose; the SIGSEGV/SIGFPE/SIGBUS
  handler reads the faulting pc, `si_addr` and `si_code` from the
  `ucontext`, decides, and continues at a stub by writing the pc (and
  other registers) back. A fault it does not expect must reach the
  default action. Thread suspension for safepoints and async stack
  walks uses `pthread_kill` to a given thread, with a handler that saves
  and restores the context. Floating point and SSE state must survive
  any handler.
- **Memory.** The heap, metaspace and code cache are reserved as
  `PROT_NONE` (`MAP_NORESERVE`) and committed piecewise by `mprotect` or
  `mmap(MAP_FIXED)`, uncommitted by `mmap(MAP_FIXED, PROT_NONE)` or
  `madvise(MADV_DONTNEED)`; partial `munmap`; address hints below 32 GiB
  for compressed object references and the class-data archive; a code
  cache that is written while executable (patching call sites) unless
  the VM is told to use W^X; `membarrier` or a fallback (a page
  mprotect round trip) for the serialization of thread states.
- **Threads.** pthreads with explicit stack sizes and guard pages; the
  main thread's stack bounds (`pthread_getattr_np` / `pthread_attr_get_np`);
  thread CPU time (`pthread_getcpuclockid`, `CLOCK_THREAD_CPUTIME_ID`);
  futex-based or condition-variable parking with nanosecond timeouts;
  `sched_yield`, `sched_getaffinity` for the processor count.
- **Process facts.** `getrlimit` (`RLIMIT_NOFILE` raised to the hard
  limit at start, `RLIMIT_STACK`, `RLIMIT_AS`), `getrusage`, `times`,
  `sysconf`, physical memory, and on Linux a lot of `/proc` (self/maps,
  status, stat, cgroups).
- **Libraries.** `dlopen`/`dlsym`/`dladdr` (JNI, LWJGL's natives),
  `dl_iterate_phdr`, the C++ runtime.
- **I/O.** epoll, poll, non-blocking sockets (IPv4/IPv6, connect in
  progress, `SO_ERROR`, `TCP_NODELAY`, `SO_LINGER`, `IP_TOS`, keepalive
  options), Unix sockets, `sendfile`/`copy_file_range`, `fcntl` record
  locks (FileChannel.lock), inotify (WatchService), `statvfs`,
  `realpath`, `getpwuid_r`, `posix_spawn` or `vfork` with
  `jspawnhelper` (ProcessBuilder), pipes, `waitpid`, locale and
  `nl_langinfo(CODESET)`, time zones.

### The audit, and what was done

Found missing or wrong, and now implemented in the kernel and the C
library (tests: the C suite's "vm support" group, `toolchain/ctest/ctest-vmsupport.c`):

- **ucontext.** The handler got a zeroed context. Now the sysdeps build
  a Linux-shaped `ucontext_t` from the kernel's record
  (`generic/signal-contexts.cpp`: general registers, `REG_TRAPNO`,
  `REG_ERR`, `REG_CR2`; on AArch64 the registers, pc, pstate,
  `fault_address`, and `fpsimd_context`/`esr_context` records) and
  continue from it as the handler left it: `CallContinueWithState`
  (exceptions) and `CallReturnFromSignal` load the registers and the
  floating point state back.
- **Floating point state.** It was not kept across handlers. The kernel
  now writes the FXSAVE image (AArch64: V0-V31, FPCR, FPSR) with every
  signal and exception record (`Processes.FloatingPointRecords`, the
  `FloatingPointState` field of `TAbiSignalRecord`/`TAbiExceptionRecord`)
  and restores it, sanitized (MXCSR to the processor's mask, FPCR/FPSR
  to their defined bits), on return.
- **si_code and si_addr.** Every fault was `SI_KERNEL`, which HotSpot
  treats as fatal for a SIGSEGV at address 0 (an implicit null check).
  The exception record carries the trap number and error code
  (`TrapNumber`, `TrapErrorCode`); the C library gives `SEGV_MAPERR` or
  `SEGV_ACCERR` from the page fault's present bit (AArch64: the fault
  status code), `FPE_INTDIV`/`FPE_INTOVF`/`FPE_FLT*`, `ILL_ILLOPC`,
  `BUS_ADRALN`, `TRAP_BRKPT`, and the address.
- **Signals to one thread.** `pthread_kill` sent to the whole process.
  `CallSendThreadSignal` (tgkill) posts to the thread named
  (`PostThreadSignalLocked`; `si_code` `SI_TKILL` with the sender).
- **mprotect.** It worked only inside one committed allocation, so
  committing a `PROT_NONE` reservation failed. `CallProtectMapping`
  (`Processes.MappingProtection`) has Linux's semantics: across
  mappings and allocations without a gap (`ENOMEM` at a hole), reserved
  pages committed (against the commit limit) when given access, pages
  made inaccessible keeping their contents.
- **madvise.** It was a no-op. `MADV_DONTNEED` and `MADV_FREE` drop the
  pages (`CallDiscardMemory`: anonymous pages read zeros again, private
  file pages the file); the other advice the system has no use for is
  accepted; `posix_madvise` is advice only, as POSIX wants.
- **Writable code.** User memory was never writable and executable at
  once. A process may now ask for it (`MemoryPolicyAllowWritableCode`
  through `CallSetMemoryPolicy`); without asking, W^X stays.
- **Address hints.** Hints were taken only inside the allocation area
  (from 16 TiB), so the heap could never sit below 32 GiB. A hint is
  now taken wherever the range is free from 64 KiB up.
- **Header names.** `MAP_NORESERVE`, `MAP_STACK`, `MAP_FIXED_NOREPLACE`,
  `MADV_*` and `RUSAGE_THREAD` were hidden behind mlibc's linux option;
  the sysdeps now declare the ones the system honours
  (`include/abi-bits/vm-flags.h`, `resource.h`).
- **Limits.** `getrlimit` returned constants and `setrlimit` did
  nothing. They now map to the kernel's limits (`generic/resources.cpp`):
  `RLIMIT_NOFILE` to the handle limit, `RLIMIT_NPROC` to the process
  limit (`TAbiProcessResources.ProcessCountLimit`), `RLIMIT_DATA` to the
  commit limit, `RLIMIT_STACK` the main stack's fixed size
  (`MainThreadStackSize`), `RLIMIT_SIGPENDING` the queue's size,
  `RLIMIT_CORE` 0; limits the system does not keep read as infinite and
  setting them is `EINVAL`. `_SC_OPEN_MAX` and `_SC_CHILD_MAX` follow.
- **Usage.** `getrusage` gave only the total time as user time;
  `times()` gave the uptime as user time. `CallGetResourceUsage`
  (`Processes.ResourceUsage`) gives user and kernel time, peak resident
  memory and voluntary/involuntary switches for the process, the
  calling thread, and the children waited for (added up at `waitpid`,
  with their own children's).
- **Main thread's stack.** `pthread_attr_get_np` failed for the main
  thread (`ENOSYS`); the sysdeps now find the stack region the kernel
  made (`CallQueryMemory`).
- **Processor sets.** `sched_getaffinity`/`sched_setaffinity` and
  `CPU_*` were missing (linux option); they now work over the process
  affinity (`generic/affinity.cpp`, mlibc patch 0009).

Already present and adequate: threads with guard pages and names,
`CLOCK_THREAD_CPUTIME_ID` and `pthread_getcpuclockid`, futexes,
`sigaltstack`, `SA_SIGINFO`/`SA_ONSTACK`/`SA_NODEFER`/`SA_RESTART`,
epoll, eventfd, inotify, `poll`, IPv4/IPv6 and Unix sockets with
non-blocking connect and `SO_ERROR`, `statvfs`, `realpath`,
`getpwuid_r`, `posix_spawn`, `fork`/`execve`/`waitpid`, pipes,
`dlopen`/`dladdr`/`dl_iterate_phdr`, `nl_langinfo`, libstdc++.

The second round closed the rest (tests: "vm support" and the new
"system extras" group, `toolchain/ctest/ctest-systemextras.c`):

- **Record locks.** `fcntl` `F_SETLK`/`F_SETLKW`/`F_GETLK` are POSIX
  record locks (`FileSystem.RecordLocks`): per process and byte range
  (to the end with length 0), on the file's node so every open file of
  it sees them, split and merged as ranges are taken and given back,
  released when any descriptor of the file is closed
  (`Processes.Handles`, the table's `OwnerProcessId`) and at exit.
  A wait that would close a cycle of processes waiting for each other
  fails with `EDEADLK`, as on Linux; `F_GETLK` reports the holder's
  range and pid. ABI: `ControlSetRecordLock`/`ControlGetRecordLock`,
  `TAbiRecordLock`. The flock-style whole-file locks are unchanged.
- **Nanosecond timeouts.** The scheduler's sleep queue already kept
  nanosecond deadlines; the waits now take them
  (`WaitCurrentThreadUntilLocked`, `WaitForEventUntil`,
  `WaitOnAddressUntil`) and two calls pass them through:
  `CallWaitOnAddressFor` (futex waits, so condition variable timeouts and
  `LockSupport.parkNanos`) and `CallSleepFor` (`nanosleep`, which
  reports the time left when a signal cuts it short). poll and epoll
  timeouts are milliseconds by definition.
- **Thread affinity.** `CallGetThreadAffinitySet`/`CallSetThreadAffinitySet`
  for one thread of the process: `sched_setaffinity` with a thread id
  (0: the caller) and `pthread_{get,set}affinity_np` (mlibc patch 0009
  declares them without the linux option); a process id still sets the
  whole process. `sched_getcpu` is `CallGetCurrentProcessor`.
- **Shared anonymous memory.** `MAP_SHARED | MAP_ANONYMOUS` makes an
  anonymous mapped file (`CreateAnonymousMappedFile`): zero-filled pages
  on first touch, never written back nor evicted, charged to the
  system's commitment, mapped shared by the children `fork` makes.
- **membarrier.** `CallMemoryBarrier` interrupts every processor running
  the process (or all of them) and waits for each to answer - the
  translation shootdown request with no pages - which is
  `MEMBARRIER_CMD_PRIVATE_EXPEDITED`'s promise; `membarrier()` in
  `<sys/membarrier.h>` with Linux's command numbers.
- **sendfile, copy_file_range, getifaddrs** are in the C library
  (`generic/file-copies.cpp`, `generic/interface-addresses.cpp`), the
  copies through a buffer with Linux's offset semantics, `getifaddrs`
  over `CallListNetworkInterfaces` with glibc's `struct ifaddrs`
  (IPv4/IPv6 entries, netmasks, broadcast, `IFF_*` flags).
- **SO_LINGER, IP_TOS, IPV6_TCLASS.** The kernel keeps them
  (`SocketOptionLinger`, `SocketOptionTrafficClass`): the traffic class
  is written into the IPv4 type of service byte and the IPv6 traffic
  class of everything the socket sends (UDP, TCP, ICMP); linger with no
  time resets the connection on close, with time the last close waits
  until what was sent and the FIN are acknowledged.
- **AVX.** The kernel turns XSAVE on (CR4.OSXSAVE, XCR0 = x87, SSE and
  AVX where the processor has them, on every processor at start and
  resume) and saves and restores the XSAVE image at thread switches;
  signal and exception records carry it (`AbiFloatingPointStateSize`
  is 1024 on x86-64, XSAVE's standard layout; the C library's
  `ucontext` shows its first 512 bytes, FXSAVE's), so a handler's use
  of the YMM registers does not reach the interrupted code. AVX-512's
  components are not turned on: their image would not fit.

No `/proc`: the port asks the kernel directly.

### Porting OpenJDK

`ports/lang/openjdk` builds jdk25u (tag `jdk-25.0.5.1-ga`) with
OpenJDK's configure and make, cross with the system's GCC
(`--openjdk-target=x86_64-freepascalos`, the C sysroot) and a boot JDK
of the same feature release (Temurin 25.0.5.1+2 for Linux x64, a
checksummed source of the port unpacked into its work folder; `BOOT_JDK`
names another). Headless
(`--enable-headless-only`); freetype, zlib, libjpeg, giflib, libpng,
lcms and harfbuzz bundled; CUPS and fontconfig give headers only.
`files/host-tools` has Python `zip` and `unzip` with the options the
JDK's build uses, for build machines without Info-ZIP.

The platform is its own OS to the build: `OPENJDK_TARGET_OS=freepascalos`,
`OPENJDK_TARGET_OS_TYPE=unix` (`make/autoconf/platform.m4`; the JDK's
`config.sub` wrapper makes `x86_64-pc-freepascalos` of the triplet).
The port's tree is `files/src` (HotSpot's two new directories, copied
in before configure) and one patch per changed file
(`patches/patch-PATH.patch`). JFR, JVMCI and ZGC are configured out;
the build JDK is the boot JDK (no host HotSpot is compiled).

**HotSpot.** `src/hotspot/os/freepascalos` started as `os/bsd` (POSIX,
no `/proc`) and asks the system directly: memory sizes from `sysconf`
and `sysinfo`, the processor count from `sched_getaffinity`, loaded
modules from `dl_iterate_phdr`, thread CPU time from
`pthread_getcpuclockid`, the current processor from `sched_getcpu`,
thread names by `pthread_setname_np`, a thread's stack from
`pthread_attr_get_np`, the system memory barrier by `membarrier`
(`systemMemoryBarrier_freepascalos`), and at start
`MemoryPolicyAllowWritableCode` for the code cache. Signals are
`os/posix`'s (`JVM_handle_freepascalos_signal`), with
`os_cpu/freepascalos_x86` from `linux_x86` (the same `gregs` layout):
implicit null checks, stack banging with the yellow, red and reserved
zones, safepoint polls. The shared code knows `FREEPASCALOS`
(`-DFREEPASCALOS`; `FREEPASCALOS_ONLY`/`NOT_FREEPASCALOS` in
`macros.hpp`) wherever it chose between Linux, BSD and AIX (semaphores,
`globalDefinitions_gcc.hpp`, park, the attach listener's `SO_PEERCRED`).

**The class library takes Linux's sources.** The system offers the
interfaces java.base's Linux code uses - epoll, inotify, the mount table
(`setmntent` of `/proc/mounts`, which the C library makes from the
kernel's list), `sendfile`, `getifaddrs` and `SIOCGIF*` - so the
module sources are searched `freepascalos`, then `linux`, then `unix`
(`make/common/Modules.gmk`, `JdkNativeCompilation.gmk`), and the C
guards `__linux__` also accept `__freepascalos__` where the system has
the interface (about thirty files; Linux-only headers such as
`linux/fs.h` and `/proc` paths stay Linux's: IPv6 is found with
`getifaddrs`, not `/proc/net/if_inet6`). Inside the JDK,
`jdk.internal.util.OperatingSystem` is `LINUX` and the module platform
is `linux-amd64` (so jlink and the selector, file system and process
classes pick Linux's); `os.name` is the system's own (`uname`:
`FreePascalOS`) - games that look for Linux are started with
`-Dos.name=Linux` (the Minecraft launcher does). Left out:
`jdk.hotspot.agent` and `libjsound` (ALSA).

**What the JDK found missing, added to the system** (not worked around
in the port):

- C library: `<mntent.h>` (`generic/mount-entries.cpp`), the `SIOCGIF*`
  interface requests (`interface-addresses.cpp`, patch 0011),
  `sysinfo`/`get_nprocs`/`get_phys_pages`, `iconv` (UTF-8, Latin-1,
  Windows-1252, UTF-16/32 and UCS-2/4 with `//TRANSLIT` and `//IGNORE`),
  `<malloc.h>` with `memalign`/`valloc`/`pvalloc`, `<sys/xattr.h>`
  (ENOTSUP: no kernel extended attributes yet), `__xpg_strerror_r`,
  `<netdb.h>` bringing `<netinet/in.h>` (patch 0012), the dynamic
  linker accepting `DF_1_ORIGIN` (patch 0013), and sysconf's
  `_SC_LEVEL*_CACHE_*` from CPUID's cache parameters
  (`processor-caches.cpp`, patch 0014; LWJGL asks for the line size).
- Kernel: `ControlGetReadableBytes` on a pipe's read end, which is
  `FIONREAD`. The JDK's process reaper drains a finished child's output
  by `available()`; with 0 the output of a quickly ending child was lost.
- Launchers get `$ORIGIN/../lib` as on Linux (`LauncherCommon.gmk`).

**Verification.** `make openjdk-test` (`scripts/test-openjdk.py`, KVM,
not part of `make test`: the JDK is a long build) puts a JDK image and
`tools/OpenJdkTest` (JdkCheck, a JNI library) on a second ext4 disk and
runs java -version and the checks: threads (monitors, atomics, parking,
virtual threads), the epoll selector, java.net.http against a server
on the build machine, WatchService, ProcessBuilder (exit codes, pipes,
merged error, quickly ending children), JNI with direct buffers and
Unsafe, the file system provider (file stores, mapped files, locks),
NetworkInterface with an IPv6 socket on `::1`, Serial, Parallel and G1
under allocation, the interpreter, C1 alone and C2 alone giving the
same results, implicit null checks and StackOverflowError (in
interpreted and compiled code, and on a small thread). `OPENJDK_IMAGE`
names the image (default: the port's stage); `OPENJDK_TEST_ONLY`
picks checks. With `LWJGL_JAR` (LWJGL's core jar) and optionally
`LWJGL_NATIVES`, LwjglCheck runs LWJGL's Java side as the launcher
starts games: native memory, a C function by `dlsym`, and a Java
closure called from C (LWJGL 3.4.3 on Java 25 goes through the JDK's
foreign function interface for both).

`OPENJDK_PACKAGE` (the port's
`build/amd64/ports/packages/openjdk-25.0.5.1-x86_64.pkg.tar.zst`) tests
the package as `pkg` installs it: the file goes on the second disk, the
guest runs `pkg -r <disk>/root install` (the system disk has no room
for the JDK), checks `pkg info` and the links in `usr/local/bin`, and
every check runs `java` through its link, as a user would; the first
run of it found `$ORIGIN` taken from the link's folder (see
c-library.md, "the dynamic linker follows the symbolic links").

The package (about 130 MB, 270 MB installed) stays out of
`ports/image.list`, far more than the system disk's other ports; it is
meant as its own package (`pkg install openjdk`).

### Java 8 (openjdk8)

Minecraft 1.16.5 and older were made for Java 8 (their version files
say `javaVersion.majorVersion` 8, or nothing), and those on LWJGL 2
(1.12.2 and older) do not run on a newer Java. `ports/lang/openjdk8`
builds jdk8u (tag `jdk8u514-ga`, headless, the HotSpot server VM with
C1 and C2) cross with the system's GCC and Temurin 8u514b01 as the boot
JDK. Unlike 25 it is built **as Linux**: JDK 8's build has no place for
a new OS, so `*freepascalos*` maps to `OPENJDK_TARGET_OS=linux`, the
JDK's C is compiled with `-D__linux__` (and `-std=gnu11
-Wno-incompatible-pointer-types` for GCC 16), and `FREEPASCALOS_TARGET`
in spec.gmk marks the few places that differ. HotSpot's Linux layer is
patched under `__freepascalos__` where Linux's own means are missing
(no `/proc`: memory and processors from `sysinfo` and
`sched_getaffinity`, no raw system calls); the class library's
differences are small (no ALSA, SCTP, serviceability agent or libjawt;
X.org's protocol headers from `files/x11-headers.sh` for the headless
AWT). The make runs with `CFLAGS`, `CXXFLAGS` and `LDFLAGS` unset (the
JDK's own flags only). 37 patches, one per changed file.

What Java 8 found, fixed where it belonged:

- C library: `pthread_getattr_np` (over `pthread_attr_get_np`; HotSpot
  reads the main thread's stack with it), `readdir64_r` and
  `sendfile64` (the large file names JDK 8's library uses), and
  `getloadavg` over the kernel's load averages (HotSpot's error report
  called it; the missing system call stopped the process). Each is
  checked in ctest.
- HotSpot asks for writable code (`fpos_allow_writable_code()`,
  `<freepascalos/memory-policy.h>`) in `os::init`: the kernel keeps
  pages writable or executable, and the code cache is both.
- The class library chooses by `os.name`, which is `FreePascalOS`: its
  providers take Linux's for it (the file system, the epoll selector
  and asynchronous channels, `UNIXProcess` launching as on Linux, the
  port configuration, `OSInfo`, fonts, `GraphicsEnvironment`, the
  extended charsets, fontconfig and the print service lookup).
- IPv6 is found with `getifaddrs` (an `AF_INET6` address), and
  NetworkInterface enumerates IPv6 addresses from `getifaddrs`, not
  `/proc/net/if_inet6`.

**Verification.** `make openjdk8-test` (`JAVA_RELEASE=8
scripts/test-openjdk.py`) runs `tools/OpenJdkTest/java8/JdkCheck.java`
(the same checks in Java 8's language: no virtual threads or
java.net.http, `HttpURLConnection` instead; CMS and ParNew beside
Serial, Parallel and G1; the headless AWT drawing a BufferedImage and
round-tripping a PNG through ImageIO), `java -version` reporting
`1.8.0_514`, and the interpreter, C1 and C2 runs. LWJGL 2 and 3.2 on
Java 8 are checked by `scripts/test-game-libraries.py` (java-games.md).

### Several JDKs: the layout

Each JDK is a folder of `/usr/local/lib/jvm` named by its feature
release, with its `release` file:

    /usr/local/lib/jvm/openjdk-25    ports/lang/openjdk
    /usr/local/lib/jvm/openjdk-8     ports/lang/openjdk8

The plain names in `/usr/local/bin` (`java`, `javac`, `jar`, ...) are
Java 25's; versioned links name one release: `java25` (openjdk),
`java8` and `javac8` (openjdk8). No `JAVA_HOME` is set system wide. A
program that needs a release finds it by the folders' release files
(`JAVA_VERSION="1.8.0_514"` is 8, `"25.0.5"` is 25), as the Minecraft
launcher does (`McLauncher.Runtimes`; java-games.md, "The Minecraft
launcher"), and a later JDK port adds its own folder and versioned
links without moving the others.
