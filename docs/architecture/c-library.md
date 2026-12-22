# C library and toolchain

<!-- summary: mlibc, clang, C startup, sysdeps, C headers from Pascal, POSIX system calls, Mesa -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## C library and toolchain

C and C++ programs run beside the Pascal ones: a GCC cross toolchain for
the targets `x86_64-freepascalos` and `aarch64-freepascalos`, the C
library **mlibc** (managarm's, MIT licensed) with a FreePascalOS sysdeps
layer, libgcc and libstdc++, so POSIX software can be ported (the ports
system builds with it). Pascal programs keep their own runtime, and can
load the C libraries this toolchain builds (sqlite3, zlib, ...) the way
Free Pascal programs do on Linux (see "C libraries in Pascal
programs").

### Building it

`make c-toolchain ARCH=amd64` (or `arm64`) runs
`toolchain/build-toolchain.sh`, which downloads the official releases
into `~/Downloads/sources` (`FPOS_SOURCES` overrides it) - binutils
2.47, GCC 16.2.0 with GMP 6.3.0, MPFR 4.2.2 and MPC 1.3.1 (checked
against their GNU signatures when the sums in the script were taken),
mlibc 7.0.0 and the commits of frigg, libsmarter and freestnd-cxx-hdrs
its meson files pin - checks each against the SHA-256 in the script,
applies `toolchain/patches/{binutils,gcc,mlibc}/*.patch`, copies
`toolchain/mlibc/sysdeps/freepascalos` into mlibc and builds, each step
remembered by a stamp (`build/toolchain/work/<triplet>/stamps`; name
steps on the command line to run only those). mlibc's steps run again
when its patches or sysdeps change, GCC's (gcc, libgcc-static, libgcc,
libstdcxx) when GCC's patches do:

| Step | What |
|---|---|
| fetch, unpack | the archives, unpacked and patched under `build/toolchain/src` |
| binutils | as, ld, objdump, ... |
| mlibc-headers | mlibc's headers into the sysroot (`-Dheaders_only`) |
| gcc | the compilers alone (stage 1), and `unwind.h` for mlibc |
| libgcc-static | `libgcc.a` alone, which mlibc links with |
| mlibc | `ld.so`, `libc.so`, `libc.a`, `crt1.o`/`crti.o`/`crtn.o`, the empty `libm`, `libpthread`, `libdl`, ... |
| libgcc | all of libgcc (`libgcc_s.so.1`, `libgcc_eh.a`, crtbegin/crtend) |
| libstdcxx | libstdc++ (stage 2: C++ against mlibc), shared and static |

The paths are stable (the ports system and anyone else rely on them):

    build/toolchain/<triplet>/bin/<triplet>-gcc, -g++, -ld, -ar, -strip ...
    build/sysroot/<arch>/usr/include     mlibc's headers (and <freepascalos/syscall.h>, <freepascalos/abi.h>)
    build/sysroot/<arch>/usr/lib         crt files, libc, ld.so, libgcc_s, libstdc++

The compiler is configured `--with-sysroot` (so `-I`/`-L` need nothing
for the C library), `--enable-default-pie`, `--enable-threads=posix`,
`--enable-shared`. The patches are small: the OS name in `config.sub`;
the targets in bfd, gas and ld (the stock `elf_x86_64` and `aarch64linux`
emulations, whose linker scripts keep the ELF header loaded for
`__ehdr_start`); in GCC a `config.gcc` entry, `gcc/config/freepascalos.h`
(`__freepascalos__` and `unix`, `_GNU_SOURCE` for C++ as on GNU/Linux,
the start files `crt1.o crti.o crtbegin*.o ... crtend*.o crtn.o`, `-lc`,
`-dynamic-linker /usr/lib/ld.so`, `--hash-style=both`,
`--eh-frame-hdr`, 4 KiB pages; `-pthread` and `-rdynamic` from
`gnu-user.opt`; `libgcc.a` and, as needed, `libgcc_s` linked into
shared libraries too, as on GNU/Linux - patch 0002), the libgcc entries
(shared libgcc, DWARF unwinding through `dl_iterate_phdr`; on x86-64
`libgcc_s` exports `__cpu_model` and `__cpu_indicator_init`, which
`__builtin_cpu_supports` reads), and libtool's knowledge of the OS (in
libstdc++'s configure: shared libraries named and versioned as on
Linux). A port's own libtool needs the same: `freepascalos*` added to
the `linux* | k*bsd*-gnu | kopensolaris*-gnu` cases of its configure.
Clang can compile for the system too (next section).

`make c-runtime` (part of `make system-disk` when the toolchain is
there; nothing otherwise) strips the runtime into the userland build's
`usr/lib` - `ld.so`, `libc.so`, `libm.so`, `libpthread.so`, `libdl.so`,
`librt.so`, `libutil.so`, `libresolv.so`, `libgcc_s.so.1`,
`libstdc++.so.6` (about 4.5 MiB together, libstdc++ 2.7 of them) - and
builds the test programs into `usr/bin`; `make-system-disk.sh` copies
`usr` to the system disk's `/usr`.

### Clang

`make clang-toolchain` (optional and long, not part of `make
c-toolchain`; CMake, Ninja and Python 3 on the host) runs
`toolchain/build-clang.sh`: it downloads the official llvm-project
23.1.6 source release into `~/Downloads/sources` (SHA-256 pinned in the
script), applies `toolchain/patches/llvm-23.1.6` and builds a release
Clang and lld with the X86 and AArch64 back ends - one build for both
architectures - into `build/toolchain/llvm` (steps fetch, unpack,
configure, build, targets with stamps in `build/toolchain/work/llvm`, as
in the GCC script; `JOBS` and `LINK_JOBS` limit the parallelism). The
patches, one concern each:

| Patch | What |
|---|---|
| 0001-triple-freepascalos-os | `Triple::FreePascalOS` (OS name `freepascalos`, `isOSFreePascalOS()`) in LLVM's target triple, with a unit test |
| 0002-clang-freepascalos-target-info | `FreePascalOSTargetInfo` for x86-64 and AArch64: `__freepascalos__`, `unix`, `_REENTRANT` with `-pthread`, `_GNU_SOURCE` for C++, `__float128` on x86-64 - what GCC's `freepascalos.h` defines; the default include paths left to the driver |
| 0003-clang-freepascalos-driver | the toolchain class `toolchains::FreePascalOS` and its linker (`clang/lib/Driver/ToolChains/FreePascalOS.cpp`) |

The driver does what the GCC specs do. Headers: Clang's resource
directory, then `<sysroot>/usr/include`; for C++ libstdc++'s headers
from the GCC installation (`<gcc>/<triple>/include/c++/16.2.0` and its
target directory). Programs are PIE by default (`-fPIE`, `-pie`).
Linking (GNU ld from the binutils beside the GCC by default, `ld.lld`
with `-fuse-ld=lld`): `-m elf_x86_64` / `aarch64linux`, `-z
max-page-size=4096 --hash-style=both --eh-frame-hdr`, `-dynamic-linker
/usr/lib/ld.so`; `crt1.o` (for PIE too - mlibc has no `Scrt1.o`),
`crti.o`, `crtbegin.o`/`crtbeginS.o`/`crtbeginT.o` (normal, PIE or
shared, static) from the GCC installation, ..., `-lgcc --as-needed
-lgcc_s --no-as-needed -lc`, `crtend*.o`, `crtn.o`; `-static` takes
`--start-group -lgcc -lgcc_eh -lc --end-group`, `-static-pie` and
`-shared` as with GCC, C++ adds `-lstdc++ -lm`. The runtime defaults are
libgcc and libstdc++ from the GCC build; `-rtlib=compiler-rt`,
`--unwindlib=libunwind` and `-stdlib=libc++` select LLVM's runtimes
(their crtbegin/crtend and `<sysroot>/usr/include/c++/v1`), which are
not built here.

Where the system root and the GCC are comes from configuration files
beside the binary, which Clang reads for the target:
`build/toolchain/llvm/bin/x86_64-freepascalos.cfg` (and `aarch64-...`)
hold `--sysroot=<CFGDIR>/../../../sysroot/<arch>` and
`--gcc-toolchain=<CFGDIR>/../../<triple>`, with the normalized names
(`x86_64-unknown-freepascalos.cfg`, what `--target=x86_64-freepascalos`
looks for) linked to them; `x86_64-freepascalos-clang` and `-clang++`
are links to `clang` that pick the target from their name. So:

    build/toolchain/llvm/bin/clang --target=x86_64-freepascalos -O2 -o hello hello.c
    build/toolchain/llvm/bin/aarch64-freepascalos-clang++ -o test test.cpp -fuse-ld=lld

When Clang is there, `make c-runtime` also builds `ctest-clang` (the C
suite, GNU ld), `cxxtest-clang` (libstdc++) and `hello-clang-static`
(static, `ld.lld`) into `/usr/bin`, which `ctest` runs (next sections).
`make clang-driver-test` (part of `make test`; skipped without Clang,
`scripts/test-clang-driver.sh`) checks the driver on the host for both
targets: the predefined macros, the compiler's and the linker's command
lines with `-###` for the default PIE, `-no-pie`, `-static`,
`-static-pie`, `-shared`, C++, `-pthread`, `-fuse-ld=lld` and the
prefixed name, and - where the system root is built - real programs
linked by ld.bfd and ld.lld whose interpreter is `/usr/lib/ld.so`.

### How a C program starts

A C program is a PIE (ET_DYN) linked against `libc.so` with
`PT_INTERP` = `/usr/lib/ld.so`. The kernel's loader
(`Processes.ImageLoader`), seeing PT_INTERP, maps the program and the
interpreter and nothing else: it neither relocates them, nor loads
`DT_NEEDED` libraries, nor lays out TLS, nor collects initializers (it
does all of that for Pascal programs, which have no PT_INTERP). The
first thread starts at the interpreter's entry with the usual initial
stack plus `AT_BASE`, `AT_RANDOM` (16 random bytes), `AT_EXECFN` (the
path it was started by, made absolute by spawn and exec, as Linux gives
the path passed to execve; the kernel's own starts give their first
argument), `AT_SECURE` and the user and group ids. The dynamic linker
follows the symbolic links of `AT_EXECFN` for the program's `$ORIGIN`
(patch 0023), as glibc takes it from `/proc/self/exe`: a program
started through a link elsewhere (`/usr/local/bin/java` to the JDK's
`bin/java`) finds `$ORIGIN/../lib` beside its real file. ctest's dlopen
group runs `/usr/lib/ctest-origin/bin/ctest-origin` (its library only on
`RUNPATH $ORIGIN/../lib`) by its path, through an absolute link and
through a relative one. mlibc's `ld.so` relocates
itself, maps `libc.so` and the other libraries from `/usr/lib` (and
`LD_LIBRARY_PATH`) with `mmap` - reserving each library's span, then
mapping its segments into it with `MAP_FIXED` - makes the static TLS
area and the main thread's TCB (its own layout: `%fs:0x28` is the stack
protector's canary), sets the thread pointer (`CallSetThreadPointer`),
runs the initializers and jumps to `_start` (`crt1.o`), which calls
`__mlibc_entry` and `main`. `dlopen` is the same `ld.so` at work (no
`CallLoadLibrary`), and `dl_iterate_phdr` - what C++ exceptions unwind
with - knows every object. The static TLS area keeps 2 KiB spare (mlibc
patch 0021; upstream kept 64 bytes) for libraries opened later that
want static TLS (`DF_STATIC_TLS`, initial-exec accesses: Mesa's drivers,
MAME 2003-Plus); threads already running get the library's TLS image
copied into their own area, and a new thread gets every such library's
image, not only those of the global scope (upstream left an `RTLD_LOCAL`
library's block zeroed). ctest's dlopen group checks both. A static program (`-static`) is an
ordinary ET_EXEC at 0x400000 the kernel starts directly; mlibc's static
startup does the same work for itself.

Libraries for C programs live in `/usr/lib` (the C runtime) and
`/usr/local/lib` (ported software, see `ports/README.md`): mlibc's
`ld.so` looks in `LD_LIBRARY_PATH`, then in those two (its default
paths, `-Ddefault_library_paths` in `toolchain/build-toolchain.sh`), and
an rpath a port links with is honoured too. The kernel's loader, for
Pascal programs, looks in a module's run path, then `/lib`,
`/usr/local/lib` and `/usr/lib`; it never loads a library for a C
program.

### C libraries in Pascal programs

A Pascal program loads a C library - one linked against mlibc's
`libc.so`, such as the sqlite3 port's `libsqlite3.so`, or anything
`-shared` from this toolchain - with the ordinary `LoadLibrary` and
`GetProcedureAddress` (dynlibs, Free Pascal's sqlite3dyn and the like)
or `Sys.Libraries`; the library calls back into the program through
function pointers (sqlite's custom SQL functions, `qsort`). One process
then hosts both runtimes. Who does what:

- **Loading: the kernel's loader**, the program's dynamic linker, for C
  libraries as for Pascal ones. The library's `DT_NEEDED` entries bring
  `libgcc_s.so.1` and `libc.so` from `/usr/lib`, and `libc.so`'s brings
  mlibc's `ld.so`; the loader binds every symbol in one global scope,
  the program and its libraries first, so the C libraries' references
  to `__tls_get_addr` reach libsystem's and the program's callbacks are
  plain addresses. libsystem exports no C names a C library could take
  for its own (`malloc`, `free`, `write`, ...: those are libc's).
- **`ld.so`, hosted.** mlibc's `libc.so` calls into its dynamic linker
  for `dlopen`, `dlsym`, `dladdr`, `dl_iterate_phdr`, `_dl_find_object`,
  the initial stack, TLS and new threads' control blocks
  (`__dlapi_*`, `__rtld_allocateTcb`). Here `ld.so` was mapped by the
  kernel like any library (it needs nothing and has only relative
  relocations) and its `interpreterMain` never ran. Its one initializer
  (`start_hosting` in `toolchain/mlibc/sysdeps/freepascalos/generic/hosted-rtld.cpp`)
  sees that - `interpreterMain` sets the entry stack before it runs
  `ld.so`'s initializers - and takes the program's initial stack from
  the arguments the Pascal runtime gives every initializer (argv - 1 is
  argc on the stack); from then on the entry points
  (`toolchain/patches/mlibc/0006-rtld-hosted-by-kernel-loader.patch`)
  hand their calls to hosted-rtld.cpp: `dlopen` goes through the Pascal
  runtime's own `LoadLibrary` (`__fpos_load_library`, exported by
  libsystem: the same lock, initializers and finalizers as a Pascal
  `LoadLibrary`), `dlsym` through `CallFindSymbol` (`RTLD_DEFAULT`
  walks every module in load order), `dladdr`, `dl_iterate_phdr` and
  `_dl_find_object` through `CallGetModuleDetails` (276: a module's
  span, program headers and TLS module id; `CallGetModulePath`, 279,
  gives its file) and the module's own dynamic
  symbol table, `__dlapi_get_tls` through libsystem's `__tls_get_addr`.
  C programs, where `ld.so` is the interpreter, are untouched.
- **Initialization.** The kernel collects the new libraries'
  initializers, dependencies first (`ld.so`, `libc.so`, `libgcc_s`, the
  library), and `LoadLibrary` runs them before it returns: `libc.so`'s
  take `environ` (mlibc's own copy of the program's environment),
  `program_invocation_name` and the standard streams from the entry
  stack, the clock page and `getauxval` from its auxiliary vector. Their
  finalizers run when the program ends, newest library first, before
  the Pascal units are finalized; `libc.so`'s flushes every stream
  (`0008-flush-streams-in-libc-destructor.patch`), as nothing calls
  `exit()`.
- **Threads.** Every thread's control block has mlibc's `Tcb` layout
  (see "Thread-local storage and initialization"; static asserts in
  hosted-rtld.cpp check it against `Abi.SystemCalls`), with the thread
  id where mlibc's mutexes, recursive locks and `pthread_self` look, so
  C code runs on the threads the Pascal runtime makes. mlibc's fields
  start zero there: cancellation off, no key array until
  `pthread_setspecific` makes one
  (`0007-thread-keys-for-foreign-threads.patch`). A thread the C
  library starts (`pthread_create`) gets its control block from
  `CallCreateThreadStorage` (197): a thread data region laid out as the
  kernel lays out every thread's, the program's static TLS in it, which
  the thread loads itself (`CallCreateThreadOnStack`, as in a C
  program); mlibc keeps control blocks after `pthread_join`, so the
  region stays until the process ends. Pascal code called on such a
  thread gets its threadvar block and dynamic TLS when it first needs
  them, as on any thread the runtime did not start.
- **Thread-local storage.** `libc.so` and the C library are loaded
  after the program started, so their TLS is dynamic: `errno`
  (`__mlibc_errno`) and a library's `__thread` variables are each
  thread's own, made from the image when a thread first touches them
  (`rtl/fpc/sysdyntls.inc`; TLS descriptors on AArch64 get libsystem's
  `__tlsdesc_dynamic`). A library with initial exec accesses gets a
  block in the static surplus.
- **Memory.** mlibc's `malloc` takes its pages from the kernel
  (`CallMapMemory`), the Pascal heap its own (`CallAllocateMemory`):
  two heaps over one page allocator, each with its own lock. Memory goes
  back to the allocator it came from: what the C library allocates is
  freed with its function (`sqlite3_free`, `free`), what Pascal
  allocates with `FreeMem`.
- **Files and standard streams.** mlibc's descriptors are the kernel's
  handles, the Pascal runtime's too, so `stdin`, `stdout` and `stderr`
  are handles 0, 1 and 2 of the process: a C library's `fprintf(stderr,
  ...)` reaches the program's standard error. Each runtime buffers its
  own streams (Pascal's `FlushStandardStreams`, C's `fflush`), so
  output written by both is ordered only at flushes.
- **Floating point.** The Pascal runtime unmasks the invalid operation,
  division by zero and overflow exceptions (x86-64 traps; on AArch64
  `-CE` code checks FPSR after floating point operations, which also
  sees flags C code left there). C code expects them masked: a program
  masks them while it calls C (`SetExceptionMask` from Math), as Free
  Pascal programs do on other systems.

The alternative was to let mlibc's `ld.so` load C libraries into a
Pascal process: it would have found them itself and given C code its own
`dlopen`, but there would be two dynamic linkers with two views of the
process - C code could not see the program's symbols, each would keep
its own TLS scheme and module list, and `ld.so` would have had to be
taught to adopt threads it did not make and a thread pointer it does
not own, which is most of what is done here anyway. One loader, one
module list and one TLS scheme for both runtimes keeps symbol lookup,
initialization order, crash reports (the modules are the kernel's) and
`dl_iterate_phdr` consistent, and leaves `ld.so` a thin interface.

What does not work (yet): C signal handlers (`signal`, `sigaction`) in
a Pascal program, as the process's signal and exception dispatchers are
the Pascal runtime's (mlibc's are installed only when a C program
starts); `exit()` from C ends the process without the Pascal
finalization (and `atexit` handlers run only then); thread-local
destructors and key destructors of C code do not run when a Pascal
thread ends, and its key array is not freed; `pthread_join` or
`pthread_detach` on a Pascal thread; the C runtime's `environ` is its
own copy (`setenv` in one runtime is not seen by the other); `RTLD_NEXT`
searches the modules loaded after the caller's with their needs;
versioned symbols are bound by name alone (C++ libraries with several
versions of one symbol); and a process holds at most 32 modules. The
x86-64 C side is built and checked; the AArch64 layout is the same
Tcb (its offsets are checked when mlibc is built for AArch64).

`clibtest` (a coretest line, when `/usr/lib/libcinterop.so` is there)
loads `libcinterop.so` (`toolchain/ctest/cinterop.c`, built by `make
c-runtime`) by its bare name with dynlibs and checks `errno`, a
`__thread` variable, `malloc` and `free` across the boundary, `stderr`
and a `stdout` buffer flushed at exit, `getenv`, mutexes (a recursive
one) and keys on Pascal threads, callbacks into Pascal (`qsort`, and a
Pascal function on a thread the library started with
`pthread_create`, using threadvars and strings), `dladdr`,
`dl_iterate_phdr`, `dlopen` and `dlsym`. `sqlitetest` (when the sqlite3
port is on the disk) opens an in-memory database through dynlibs and
again through Free Pascal's sqlite3dyn unit (built from the compiler's
package sources), creates and fills a table, queries it with a prepared
statement and with `sqlite3_exec` and a Pascal row callback, registers
Pascal functions as SQL functions (a number, and a string sqlite
copies) and frees sqlite's error message with `sqlite3_free`.

### Ports

The ports tool (`scripts/portstool`) builds a port with `toolchain = "c"`
with this toolchain and a sysroot of its own (a copy of
`build/sysroot/<arch>` with the build dependencies' packages unpacked
into it). Before an autotools port is configured
(`autotools_target.py`), every `config.sub` of its tree (and autosetup's
`autosetup-config.sub`) is replaced by `toolchain/config.sub` (from the
patched binutils), and its libtool learns the target: `freepascalos*`
joins libtool's Linux cases in `configure`, `libtool.m4`, `ltmain.sh`
and `aclocal.m4`, so shared libraries are built and named as on Linux.
zlib, lua, sqlite3, bash and binutils are built this way and tried on the system
(their `[test]` commands through `pkg test`, and a few uses of each);
`C_TEST_INIT=/usr/bin/PROGRAM scripts/test-c-runtime.sh` boots a disk with
another first program for such tries.

### The sysdeps

`toolchain/mlibc/sysdeps/freepascalos` is mlibc's view of the kernel,
one file per concern in `generic/` (`core.cpp`: logging, exit, the
thread pointer, futexes over `WaitOnAddress`/`WakeAddress`, clocks over
`CallGetPreciseTime`, or for `CLOCK_REALTIME` and `CLOCK_MONOTONIC` the
clock page with no system call, `clockpage.cpp`; `memory.cpp`; `files-core.cpp` and `files.cpp`;
`directories.cpp`; `threads.cpp`; `process.cpp`; `signals.cpp`;
`sockets.cpp`; `polling.cpp`; `terminal.cpp`; `system.cpp`;
`hosted-rtld.cpp`, `ld.so`'s side in a Pascal program, see "C libraries
in Pascal programs"), the start
files and the thread entry in `arch/<cpu>/`, and the ABI headers:
mlibc's Linux ABI (errno values, `struct stat`, `O_*`, signal numbers,
`termios`, socket constants) - the kernel's error codes already are the
Linux errno numbers - with the calls in `include/freepascalos/syscall.h`
and the call numbers, flags and records in `<freepascalos/abi.h>`, which
is generated from the Pascal declarations (both installed, for programs
that want the native calls; next section). mlibc's "linux" option is off (it needs Linux's kernel
headers); posix, glibc and bsd are on (`madvise` and `mincore` are
built for the bsd option too, `toolchain/patches/mlibc`), and so are its separate
linux-epoll, linux-eventfd, linux-timerfd and linux-signalfd options
(their headers need nothing of Linux's), over the kernel's event
descriptors (`event-descriptors.cpp`, `event-polls.cpp`); inotify, which
mlibc keeps in the linux option, is the sysdeps' own (`inotify.cpp` and
an installed `<sys/inotify.h>` with Linux's values). See "Event
descriptors (260-269)".

When the kernel refuses memory (the commit limit, `ENOMEM` from
`mmap`), `malloc` returns null: upstream mlibc (7.0.0, and master in
November 2026) asserts that its allocator's anonymous mapping succeeds
and panics instead ("`__ensure(!mlibc::sysdep<AnonAllocate>(...))`
failed"). `toolchain/patches/mlibc/0005-allocation-failure-returns-null.patch`
has `VirtualAllocator::map()` return 0 on failure, which frigg's slab
pool already turns into a null result (`ld.so`, which cannot go on
without its memory, still stops there); `malloc` and `realloc` set
`errno` to `ENOMEM` when they return null (upstream only `calloc` and
`posix_memalign` reported it), and `malloc`, `realloc` and
`posix_memalign` refuse sizes above `PTRDIFF_MAX` before the slab
pool's rounding to pages can wrap. C++ `operator new` throws
`std::bad_alloc` from that null. ctest's "allocation failure" group and
`cxxtest` check it.

- **Descriptors** are the kernel's handles, same numbers. What POSIX
  keeps per descriptor and the kernel does not - close-on-exec,
  `O_NONBLOCK`, the path a directory was opened with (for `openat` and
  the other `*at` calls, `fchdir`) - lives in a table in the process
  (`descriptors.cpp`), so fork copies it and exec drops it.
  `O_NONBLOCK` on pipes and terminals is a zero-timeout
  `CallWaitForHandles` before the read; on sockets the kernel's own
  non-blocking option. `O_CREAT` opens first and creates exclusively
  only if the file is missing, then sets the mode less the umask.
  `pread`/`pwrite` are `CallReadAt`/`CallWriteAt` (the descriptor's
  offset untouched, so threads sharing it do not race), `preadv` and
  `pwritev` gather into one of them (an mlibc patch; mlibc had none).
  `fsync`/`fdatasync` are `CallSyncHandle`: only that file's blocks. `flock` is the kernel's
  whole-file locks; `fcntl` record locks (`F_SETLK`, `F_SETLKW`, `F_GETLK`)
  are its POSIX byte-range locks (`ControlSetRecordLock`,
  `FileSystem.RecordLocks`), with the range made absolute here.
  `sendfile` and `copy_file_range` copy through a buffer
  (`file-copies.cpp`).
- **Memory**: `mmap`, `munmap` and `mprotect` pass the Linux `PROT_*`
  and `MAP_*` values to `CallMapMemory`, `CallUnmapMemory` and
  `CallProtectMapping` (Linux's semantics: across mappings, committing
  `PROT_NONE` reservations); mlibc's allocator takes its pages the same
  way. `madvise` `MADV_DONTNEED`/`MADV_FREE` drop pages
  (`CallDiscardMemory`); `posix_madvise` is advice only. The names the
  system honours (`MAP_NORESERVE`, `MAP_STACK`, `MAP_FIXED_NOREPLACE`,
  `MADV_*`) are the sysdeps' own `abi-bits/vm-flags.h`.
  `msync` and `mincore` are `CallSyncMemory` and
  `CallQueryMemoryResidency` (ENOMEM for memory not mapped; `mincore`
  gives bit 0, resident).
  W^X holds: anonymous memory never becomes executable without
  `CallSetMemoryPolicy`, nor writable and executable at once without
  its `MemoryPolicyAllowWritableCode` (a JIT's code cache); a file
  mapped executable needs no permission. `mprotect` reaches a program's
  or library's own pages too (its data, its zero-filled bss, its code
  copied on write), as on Linux, by the same rules - an emulator that
  keeps its recompiler's code cache in a static array makes that
  executable (Mupen64Plus); an image's shared pages stay as loaded.
  `<freepascalos/memory-policy.h>` adds to the policy; a library that
  set `CallSetMemoryPolicy` outright would take away what the program
  asked for (Mesa's llvmpipe did, until its patch used the header).
- **Limits and usage** (`resources.cpp`): `getrlimit`/`setrlimit` over
  the kernel's limits, `getrusage` (`RUSAGE_SELF`, `RUSAGE_THREAD`,
  `RUSAGE_CHILDREN`) and `times` over `CallGetResourceUsage`;
  `sched_getaffinity`/`sched_setaffinity` over a thread's or the
  process's affinity, `pthread_{get,set}affinity_np` and `sched_getcpu`
  (`affinity.cpp`); `membarrier` (`memory-barrier.cpp`) and `getifaddrs`
  (`interface-addresses.cpp`). See docs/architecture/openjdk.md.
- **What OpenJDK asked for**: the mount table (`mount-entries.cpp`:
  `setmntent` of `/proc/mounts`, `/proc/self/mounts` or `/etc/mtab`
  gives a seekable stream of the kernel's mounts in Linux's format;
  `getmntent_r`, `addmntent`, `hasmntopt`); Linux's `SIOCGIF*` requests
  on a socket (`interface-addresses.cpp`, the numbers in patch 0011);
  `sysinfo`, `get_nprocs`, `get_phys_pages` (`system.cpp`); `iconv`
  (`iconv.cpp`: UTF-8, ASCII, Latin-1, Windows-1252, UTF-16, UCS-2,
  UTF-32, UCS-4, `WCHAR_T`; `//TRANSLIT`, `//IGNORE`); `<malloc.h>`,
  `__xpg_strerror_r` (`glibc-names.cpp`); `<sys/xattr.h>`
  (`extended-attributes.cpp`: ENOTSUP for a file that exists, as on a
  file system without them); sysconf's `_SC_LEVEL*_CACHE_*`
  (`processor-caches.cpp`, CPUID leaf 4 or 0x8000001D; the names in
  patch 0014); `FIONREAD` on a pipe (`ControlGetReadableBytes`). The
  dynamic linker takes `DF_1_ORIGIN` (patch 0013).
- **What RetroArch asked for**: `<string.h>`'s GNU `basename` declared
  as a function (with an assembler name) instead of mlibc's macro, which
  renamed every struct member called `basename`; `<libgen.h>`'s XPG
  `basename` is the one that is a macro, as in glibc (patch 0015). The
  large file interfaces (`fopen64`, `fseeko64`, `ftello64`, `lseek64`,
  `pread64`, `fstat64`, `open64`, `mmap64`, `readdir64`, ...) declared
  and exported without mlibc's Linux option, with `_LARGEFILE64_SOURCE`
  (which `_GNU_SOURCE` brings): the same functions, `off_t` being 64
  bits (patch 0016). ctest's "strings" and "system extras" groups check
  both.
- **NULL and large file leftovers**: `NULL` is GCC's `__null` in C++ as
  with glibc's headers, so code that passes it where an integer goes
  compiles as on Linux (patch 0018). `struct statvfs64`, `fpos64_t`,
  `tmpfile64`, `freopen64`, `fgetpos64`, `fsetpos64`, `openat64` and
  `fstatat64` complete patch 0016's set (patch 0017).
- **cfsetspeed**: BSD's and glibc's call setting both terminal speeds
  (asio's serial ports, in Flycast; patch 0022); ctest's terminals
  group checks it.
- **Locales**: C programs get UTF-8. mlibc's `setlocale` reads glibc's
  compiled locale files - `/usr/lib/locale/NAME/LC_CTYPE` and the other
  categories, `LC_MESSAGES/SYS_LC_MESSAGES` (or a glibc
  `locale-archive`; `LOCPATH` names other folders) - trying the name's
  spellings as glibc does (`C.UTF-8`, then `C.utf8`, then `C`); with
  them it decodes UTF-8 (any codeset but `ANSI_X3.4-1968` is UTF-8 to
  it) and takes the wide character classes and case mappings from
  LC_CTYPE's tables, while `wcwidth` is a table of its own. The system
  disk has one locale, **C.UTF-8** (`/usr/lib/locale/C.utf8`, 0.4 MiB,
  most of it LC_CTYPE), made by `make c-runtime` with the build
  machine's `localedef --no-archive -i C -f UTF-8` from glibc's own C
  locale source (or copied from the build machine's own C.utf8;
  x86-64 and AArch64 read the same little-endian files). Every
  environment the system makes has **`LANG=C.UTF-8`** (the kernel's
  first process, `Processes.Init`; logins, `Util.Logins`, which keeps
  the caller's LANG as it keeps TERM; services, `Services.Launch`; sshd
  sessions start from the login environment, and a client's LANG
  replaces it), so `setlocale(LC_ALL, "")` gives `C.utf8`: `mbrtowc`
  decodes, `nl_langinfo(CODESET)` is `UTF-8`, `wcwidth` of a CJK
  ideograph is 2, and curses programs (nano, vim) show UTF-8 text as
  characters. A program that never calls `setlocale` stays in the "C"
  locale, single bytes. Any other UTF-8 name (`en_US.UTF-8`, a client's
  LANG over ssh) gets C.UTF-8's data under the name asked for, as musl
  gives every name UTF-8 (patch 0024); other codesets are refused.
  Pascal programs are not affected: the system's runtime library does
  not read LANG (its text is UTF-8 whatever the environment). ctest's
  "locale" group checks it all.
- **sysconf**: the sysdeps answer `_SC_PAGESIZE`, the processors, the
  open-file and child limits, the memory, the name and line limits, the
  processor caches and the alternate signal stack's sizes
  (`_SC_MINSIGSTKSZ`, `_SC_SIGSTKSZ`: `<signal.h>`'s `MINSIGSTKSZ` and
  `SIGSTKSZ`; Vim asks at every start); mlibc's own table the rest.
- **Aligned allocations**: `posix_memalign`, `aligned_alloc` and
  `memalign` honour any power-of-two alignment. mlibc's slab allocator
  (frigg's) aligns a slab object to its bucket's size but a large object
  only to a page, and posix_memalign hoped for the best (it panicked
  when Mupen64Plus-Next asked for its 512 MiB memory map aligned to
  64 KiB);
  `toolchain/patches/frigg/0001` gives the pool `allocate_aligned`,
  which places a large object's header on the superblock below an
  aligned address, and patch 0020 calls it. ctest's "aligned allocation"
  group checks alignments from 16 bytes to 4 MiB with sizes up to
  3 MiB.
- **Programs that make code** (JITs, emulators' recompilers): a process
  may not write and run the same memory unless it asks
  (`FPOS_CALL_SET_MEMORY_POLICY`); `<freepascalos/memory-policy.h>` has
  `fpos_allow_dynamic_code()` (anonymous memory may become executable)
  and `fpos_allow_writable_code()` (writable and executable at once),
  each adding to the process's policy.
- **Threads**: mlibc makes the TCB and TLS; `PrepareStack` maps the
  stack with a guard page below and leaves the start routine, the TCB
  and the argument on it; `Clone` starts a kernel thread there with
  `CallCreateThreadOnStack`, which loads its thread pointer and runs the
  routine.
- **Processes**: `fork`, `execve` and `waitpid` are the kernel's
  (`CallForkProcess`, `CallExecuteProgram` with the close-on-exec list,
  `CallWaitForChild`), and so `posix_spawn`, `system` and `popen`
  work; process groups and sessions too. `execve` of a script with a
  `#!` line runs its interpreter (the kernel's, docs/architecture/processes.md,
  "Scripts as programs"), as git's hooks and `curl-config` need.
- **Signals**: `sigaction` keeps the handlers here and tells the kernel
  the disposition and the handler's mask (`CallSetSignalDisposition`);
  the kernel continues a thread in `signal_dispatcher` with a
  `fpos_signal_record`, which calls the handler (with a `siginfo_t`:
  the sender, or the faulting address) and returns through
  `CallReturnFromSignal`. Processor exceptions come to the exception
  dispatcher (`CallSetExceptionDispatcher`) and become SIGSEGV, SIGFPE,
  SIGILL, SIGBUS or SIGTRAP: a handler runs with the real `si_code` and
  address and a Linux-shaped `ucontext_t` (`signal-contexts.cpp`), and
  the thread continues from the context as the handler left it
  (`CallContinueWithState`: the instruction again, or wherever the
  handler moved the pc) or the handler `siglongjmp`s out; floating
  point state is kept across every handler; without one the
  program says where it faulted and ends as killed by the signal.
  Writing to a pipe nobody reads raises SIGPIPE. `SA_RESTART`,
  `SA_ONSTACK` and `SA_RESETHAND` go to the kernel as disposition
  flags; `sigaltstack`, `sigqueue`, `sigtimedwait`/`sigwaitinfo`/
  `sigwait` are the kernel's (calls 242, 240, 241), and `siginfo_t`
  carries `SI_USER`, `SI_QUEUE`, `SI_TIMER` or `SI_KERNEL`, the sender,
  the value and a timer's id and overrun. `pthread_kill` reaches the
  thread named (`CallSendThreadSignal`, `SI_TKILL`).
- **Timers and clocks** (`timers.cpp`, `clocks.cpp`): `setitimer`,
  `getitimer` and `alarm` (all three interval timers) and
  `timer_create`/`timer_settime`/`timer_gettime`/`timer_delete`/
  `timer_getoverrun` are the kernel's (calls 243-248). `SIGEV_SIGNAL`
  and `SIGEV_NONE` are the kernel's own; `SIGEV_THREAD` is made here:
  the kernel timer signals an event (`TimerNotifyEvent`), and a thread
  of the timer's (all signals blocked, `sigev_notify_attributes` if
  given, detached) waits for it, takes the overrun and calls the
  function; `timer_delete` marks it and wakes it to end. A child of
  fork closes what SIGEV_THREAD timers left in it. `clock_gettime` and
  `clock_getres` of `CLOCK_PROCESS_CPUTIME_ID`, `CLOCK_THREAD_CPUTIME_ID`
  and the clocks `clock_getcpuclockid`/`pthread_getcpuclockid` make
  (Linux's encoding, negative; mlibc patched with two sysdeps for them,
  `toolchain/patches/mlibc/0004-processor-time-clock-ids.patch`) read
  the kernel's real per-thread times (call 249), not the uptime.
- **Sockets** are the kernel's IPv4 and IPv6 sockets: addresses
  translated from `sockaddr_in`/`sockaddr_in6` (ports in host order in
  the kernel's record), the common `SO_*`, `TCP_*`, `IP_TTL`,
  `IPV6_V6ONLY` options mapped (unknown ones are accepted and do
  nothing). `AF_UNIX` sockets are the kernel's local sockets
  (`localsockets.cpp`, see "Local sockets"): `sockaddr_un` paths and
  abstract names, `socketpair`, `SCM_RIGHTS`, `SCM_CREDENTIALS` with
  `SO_PASSCRED`, `SO_PEERCRED`, `SO_ACCEPTCONN`, `SOCK_SEQPACKET`;
  listen, accept, shutdown, the common options and send/recv without
  names are the same kernel calls for both kinds.
- **poll/select** look at every descriptor without waiting (files are
  always ready, sockets through `CallWaitForSocket`, event descriptors
  through `CallQueryHandleReadiness`), then wait in
  `CallWaitForHandles` on those it can wait for (at most 64), checking
  every 10 ms for what it cannot (a socket's room to write, a full
  eventfd's). epoll has no such limit (the kernel's event polls).
- **Device control**: an `ioctl` the C library does not answer itself
  goes to the device (`device-control.cpp`): with the record its
  request number describes (Linux's encoding: the size and direction)
  through `CallControlHandleWithData`, or with the argument itself
  through `CallControlHandle` when the number carries no size. That is
  how libdrm and Mesa reach the graphics devices. The graphics headers
  `<freepascalos/drm/*.h>` (generated, docs/Graphics.md) and
  `<sys/sysmacros.h>` (`major`, `minor`, `makedev` in glibc's encoding)
  are installed beside the C library's.
- **Terminals**: `termios` maps `ECHO`, `ICANON`, `ISIG` and `ICRNL`
  (cleared: `ConsoleModeKeepReturn`, Enter read as a carriage return)
  onto the console's modes, `VMIN` and `VTIME` without `ICANON` onto its
  read limits, and keeps the rest of the structure, as the Pascal
  runtime's `termio` does; `TCSAFLUSH`, `TCSETSF` and `tcflush`
  (`TCFLSH`) throw typed input away;
  `TIOCGWINSZ`/`TIOCSWINSZ`, `TIOCGPGRP`/`TIOCSPGRP`, `FIONREAD` and
  `FIONBIO` are there, and `TIOCGPTN`/`TIOCSPTLCK`. `posix_openpt` opens
  `/dev/ptmx` (one descriptor for the master), `ptsname` asks it for N
  (`/dev/pts/N`), `unlockpt` checks it is one (`pseudoterminals.cpp`),
  so `openpty` and `forkpty` work through mlibc's own code.
- **The rest**: `uname` and `gethostname` from `CallGetSystemInformation`,
  `sysconf`, `getentropy` from `/dev/urandom`, users and groups from
  `CallGetCredentials`/`CallSetUserIds`/`CallSetGroupIds` (and
  `getpwnam` from `/etc/passwd`, which mlibc reads itself), resource
  limits as constants.

### C headers from Pascal declarations

C code uses FreePascalOS's interfaces as the Pascal side declares them,
never through hand-made copies that drift: `scripts/make-c-headers.py`
(Python 3, nothing else) writes C headers from the Pascal source. The
first is `<freepascalos/abi.h>`, every call number, flag, error code and
record of `shared/Abi.SystemCalls.inc` (with `Abi.Networking.inc` and
`Abi.EventDescriptors.inc`, which it includes); `<freepascalos/syscall.h>`
keeps only what is genuinely C - the `fpos_syscall0` to `fpos_syscall6`
wrappers in inline assembly and `fpos_error_of` - and includes it.

**What is translated.** A header is made from one Pascal file: an
include file whole, a unit's interface up to `implementation`. There
are no markers in the Pascal source; a declaration is in the header by
being in the file, and the Pascal files stay as they are read. The
parser (`scripts/c_headers/`) understands

- constants: integers in any base, string literals, expressions of
  other constants with `+ - * div mod or and xor not shl shr`, casts to
  the fixed-size integer types (`LongWord(1) shl 28`) and `Low`/`High`
  of them; the C side keeps the expression over the C names, widened
  where C's `int` would overflow what Free Pascal computes in 64 bits;
- records, `packed` (`__attribute__((packed))`) or under
  `{$packrecords N}` (`#pragma pack`), their fields of `Byte`,
  `ShortInt`, `Word`, `SmallInt`, `LongWord`, `LongInt`, `QWord`,
  `Int64`, `Char`, `Boolean` (`bool`), `Single`, `Double`, `Pointer`,
  `PtrUInt`, `PtrInt`, `SizeUInt`, `PChar`, `PPChar`, `^T`, pointer
  types, arrays from 0 (several dimensions too; `array[0..Capacity - 1]`
  becomes `[FPOS_CAPACITY]`) and other records; `Integer` and the like,
  whose size depends on the mode, are refused;
- `PName = ^TName` is not written (C says `struct x *`), `TName = type
  Pointer` is an opaque handle (`typedef struct x_object *x;`), other
  aliases are typedefs;
- `cdecl` routines and procedural types, for libraries' C interfaces: a
  prototype with C types, `var`/`out` parameters as pointers, `constref`
  as pointers to const, `varargs` as `...`; a `const` record parameter
  (Free Pascal may pass it by reference) and records passed or returned
  by value are refused;
- `{$ifdef CPUAARCH64}`/`{$else}`/`{$endif}` (and `CPUX86_64`) become
  `#if defined(__aarch64__)` blocks;
- the comments, carried over in the source's order, the Pascal names in
  them of two words or more replaced by the C ones. A file's leading
  comments (its license notice and what it says of itself) are left out.

Anything else - an enumeration, a set, a variant record, a typed
constant, a variable, a routine that is not `cdecl`, an unknown type or
directive - stops the generator with its file and line. What should not
reach C is named, with the reason, in the header's `skipped` table, and
nothing is left out otherwise; a skipped or renamed name that is no
longer declared is an error too.

**Names.** Constants are the prefix and the words of the Pascal name in
capitals (`CallGetTime`: `FPOS_CALL_GET_TIME`), records `struct` and
the words in small letters without the `T` (`TAbiFileInformation`:
`struct fpos_file_information`), fields and parameters the words in
small letters (`SizeInBytes`: `size_in_bytes`); an interface may drop a
prefix (`Abi`: `AbiTextCapacity` is `FPOS_TEXT_CAPACITY`). Where a C
name differs - the names the C library had before the header was
generated (`ChangeFieldMode` is `FPOS_CHANGE_MODE`), `IPv4` written
with two capitals - and where a field needs a C type of its own (an
address the Pascal side keeps as a `QWord`, `const char *` for a string
the kernel only reads; allowed only for pointer-sized fields), the one
place is the interface's entry in `scripts/c_headers/interfaces.py`.
Two declarations that would take one C name are an error, unless they
are in the two branches of an `{$ifdef}`.

**Headers that build on others.** An interface may name others it uses
(`uses` in `interfaces.py`): its header includes theirs, and their
constants and records may appear in its declarations (the Pascal unit
includes their files first; so does the layout test's Pascal program).
The graphics devices' headers work so (docs/Graphics.md):
`<freepascalos/drm/drm.h>`, `drm_mode.h` and `virtgpu_drm.h` from
`shared/Abi.Graphics*.inc`, whose Pascal names are Linux's words
(`DrmIoctlModeAtomic`, `TDrmModeAtomic.CountProps`) with no prefix added,
so the C names are Linux's own (`DRM_IOCTL_MODE_ATOMIC`, `struct
drm_mode_atomic`, `count_props`), and `<freepascalos/drm/fpos_drm.h>`
(this system's additions). `make c-abi-layout-test` lays the first three
out a second time over the build machine's Linux headers
(`/usr/include/drm`, through the stand-ins in
`toolchain/linux-drm-headers` that name the parts of an ioctl number
Linux spells as `<asm/ioctl.h>` macros): sizes, offsets, ioctl numbers
and constants must be Linux's.

**The build.** The generated headers are not committed. `unpack` in
`toolchain/build-toolchain.sh` writes `abi.h` into mlibc's copy of the
sysdeps, and `mlibc-headers` and `mlibc` write it again before they
build; both run again (in a run naming no steps) whenever mlibc's
patches, the sysdeps or the header changed, a checksum in their stamps
telling. The sysdeps' `meson.build` installs it beside `syscall.h`.

**The checks**, all on the host and in `make test`:

- `make c-abi-check` generates `abi.h` into `build/c-headers`, compiles
  it through `syscall.h` as C11 and C++20 with `-Wall -Wextra -Werror
  -pedantic` (and for AArch64 with Clang, when there is one), and checks
  that every `FPOS_`/`fpos_` name in mlibc's sysdeps, the ports and the C
  tests is declared by the generated header, the hand-written ones or
  the file itself: a Pascal constant renamed or removed fails here
  rather than in the C library's build.
- `make c-abi-layout-test` has the generator write two programs: one in
  C over the header and one in Pascal over the include file itself,
  printing the size and every field's offset and size of each record
  and each constant's value under the Pascal names. Built for the host
  (the same layout as the target's for these fixed-size types) and
  compared line by line.
- `make c-header-example-test` runs `tools/CHeaderTest/test-generator.py`
  (each refusal above, skipping, stale table entries, shared C names,
  64-bit constant values, records and prototypes), then does the
  layout comparison for
  `tools/CHeaderTest/ExampleInterface.pas`, a small library interface
  (an opaque handle, a record passed by reference and filled in, a
  callback, a string buffer), builds `ExampleLibrary` from it as a
  shared library and calls it from C through the generated `example.h`.

### The POSIX block of system calls (180-199)

What the C library needs that the kernel did not have, added in the
kernel (`Processes.PosixMemoryCalls`, `Processes.MemoryMapping`,
`Processes.Fork`, `Processes.AddressSpaceCopy`, `Processes.Execution`,
`Processes.ChildWaits`, `Processes.Signals`, state in
`Processes.PosixState`):

| Number | Call | |
|---|---|---|
| 180 | `CallMapMemory` (Address, Length, Protection, Flags, Handle, Offset) | mmap: anonymous or a file's pages (shared read-only or private copy on write); `MAP_FIXED` replaces run time allocations and mappings in the range (inside a reservation the mapping becomes a piece of it); never images, stacks or devices |
| 181 | `CallUnmapMemory` (Address, Length) | munmap of allocations and mappings, splitting them |
| 182 | `CallForkProcess` () | a copy of the caller (see below); the child gets 0 |
| 183 | `CallExecuteProgram` (TAbiExecution) | execve in place: the new program is loaded into a new address space first, so a failure leaves the caller as it was; then the calling thread moves into it, the old space goes, the close-on-exec handles are closed, handled signals become default (ignored ones and the mask stay), set-user-ID applies; the same process id; the process's other threads end first (once the program is known to be there) |
| 184 | `CallWaitForChild` (ProcessId, StatusAddress, Flags) | waitpid with the Linux status word, `WNOHANG`, `WUNTRACED` |
| 185 | `CallCreateThreadOnStack` (Entry, Argument, StackPointer) | a thread on the caller's stack |
| 186 | `CallSetSignalDispatcher` (Address) | where handled signals are taken |
| 187 | `CallSendSignal` (Target, Signal) | kill (a process, a group, the caller's group, everyone it may) |
| 188 | `CallSetSignalMask` (How, Mask, OldMask) | sigprocmask (per thread) |
| 189 | `CallSetSignalDisposition` (Signal, Disposition, HandlerMask, Flags) | default, ignore or handle; `SA_RESETHAND` |
| 190 | `CallReturnFromSignal` (Record) | back from a handler: registers and mask |
| 191 | `CallSuspendForSignal` (Mask) | sigsuspend |
| 192 | `CallPendingSignals` () | sigpending |
| 193-195 | `CallSetProcessGroup`, `CallCreateSession`, `CallGetProcessGroupOf` | setpgid, setsid, getpgid/getsid (setpgid, and `CallCreateProcess` with a group id, join only a group of the caller's session: `ErrorNotPermitted` for another session's group, a number no process has, or a new session) |
| 196 | `CallGetParentProcessId` () | getppid |
| 197 | `CallCreateThreadStorage` () | a thread data region (static TLS and control block) for a thread `pthread_create` starts in a Pascal program; returns its thread pointer |

**fork** makes a process object with the caller's credentials,
directories, group, session, terminal, limits, restrictions, exception
dispatcher and signal dispositions, every handle under the same number
(thread handles left out; open files are shared, offsets and all), and
a copy of the address space (`Processes.AddressSpaceCopy`): the same
layout and regions, each page the caller may write privately mapped
copy on write in both (the first write of either side copies it,
`BreakCopyOnWriteLocked`), read-only and shared pages mapped again with
a reference more, untouched pages left for both to fault in; device
memory is not copied. Its one thread is a copy of the calling thread:
it starts in the kernel and enters user mode with the caller's
registers at the system call (`ArchEnterUserModeWithContext`, an
`iretq` or `eret` with every register), the result register 0, the
caller's thread pointer and signal mask. The kernel's module list is
not copied (a C program's `ld.so` keeps its own). The parent keeps a
reference to each child (`Posix.Children`) until it waits for it: an
ended child is a zombie until then.

**Signals** (`Processes.Signals`): a process says per signal what
happens; a signal sent to it is then ended (status 128 plus the
signal; waitpid sees the signal), stopped or continued (`SIGSTOP`,
`SIGTSTP`, `SIGTTIN`, `SIGTTOU`, `SIGCONT`, through job control),
dropped (`SIGCHLD`, `SIGURG`, `SIGWINCH` by default - unless every
thread blocks it: then it waits, for a signal descriptor or sigwait -
and ignored ones),
or - handled, or blocked by every thread - left pending, and one thread
that does not block it (or waits for it in `sigtimedwait`, preferred)
is alerted (its wait ends with `ErrorInterrupted`, which becomes
`EINTR`, or the call is made again: below), unless the sending thread
takes it itself (`raise`). A new thread starts with its creator's mask. The alert is given
up when that thread is back in user mode, whoever took the signal.
At the thread's next return to user mode (`DeliverPendingSignals`, at
the end of every system call and in the interrupt return hook) the
kernel writes a `TAbiSignalRecord` below the red zone, adds the
handler's mask and enters the dispatcher; a pending signal that is not
handled takes its default action then. `SIGKILL` and `SIGSTOP` cannot
be caught or blocked. The system's own mechanisms meet signals where
they overlap: an end request (kill's TERM, a terminal's hang-up,
Ctrl-C) to a process that handles or ignores SIGTERM, SIGHUP or SIGINT
becomes that signal (`EndRequestTakenAsSignalLocked`, in
`Processes.EndRequests`), otherwise the process ends as before and its
parent's waitpid sees the signal; a child that ends sends SIGCHLD to a
parent that handles it; a process ended by a processor exception
nobody took counts as killed by SIGSEGV.

**Signals and timers (calls 240-249)**:

| Call | (Arguments) | C |
|---|---|---|
| 240 | `CallQueueSignal` (Pid, Signal, Value) | sigqueue |
| 241 | `CallWaitForSignal` (MaskAddress, InformationAddress, TimeoutNanoseconds or -1) | sigtimedwait, sigwaitinfo |
| 242 | `CallSetAlternateSignalStack` (NewAddress, OldAddress) | sigaltstack |
| 243 | `CallCreatePosixTimer` (ClockId, EventAddress) | timer_create |
| 244 | `CallSetPosixTimer` (TimerId, Flags, NewAddress, OldAddress) | timer_settime |
| 245 | `CallGetPosixTimer` (TimerId, SpecAddress) | timer_gettime |
| 246 | `CallDeletePosixTimer` (TimerId) | timer_delete |
| 247 | `CallGetTimerOverrun` (TimerId) | timer_getoverrun |
| 248 | `CallSetIntervalTimer` (Which, NewAddress, OldAddress) | setitimer, getitimer |
| 249 | `CallGetProcessorClock` (ClockId, TimeAddress, ResolutionAddress) | clock_gettime/getres of CPU clocks |

*Queued signals* (`Processes.SignalQueue`): a signal that does not
queue waits as a bit with the information of its first sending
(`PendingInformation`; later ones merge into it). Real-time signals
(32-64; mlibc's `SIGRTMIN` is 35) queue once per sending, from `kill`
too: an entry from the kernel heap with the sender, its user id, the
code and the value, at most `MaximumQueuedSignals` (1024) per process
(then `EAGAIN`). Of the signals a thread may take the lowest goes
first, and within a signal the oldest entry, so values arrive in the
order sent. A timer's entry is part of the timer: it waits at most once,
and expiries while it waits add to its overrun (`DELAYTIMER_MAX` at
most), handed over with the signal and kept for `timer_getoverrun`.
Ignoring a signal drops its entries; deleting a timer drops its entry;
the end of the process frees the rest.

*sigtimedwait* (`Processes.SignalWaits`): the thread names a set it
blocks; while it waits the set is its `WaitedSignals`, so a sending of
one alerts it although it blocks it. It takes the lowest of the set
(blocked ones too) with its information; a signal outside the set it
does not block, a stop or the end of the process end the wait with
`EINTR` (the handler runs as the call returns), the timeout with
`EAGAIN`.

*Alternate signal stacks* (`Processes.AlternateSignalStacks`): per
thread, kept by a forked child's thread, forgotten by exec. A signal
whose disposition has `SignalFlagOnStack` gets its record at the top of
that stack unless the thread is on it already; processor exceptions of
a C program (it has a signal dispatcher) go there when the signal the
C library makes of them (`SignalOfException`) has the flag, so a stack
overflow - the main thread's reserve or a pthread's guard page - still
reaches a SIGSEGV handler. Changing the stack while on it is
`EPERM`, one below `MinimumSignalStackSize` `ENOMEM`; `ss_flags` reads
`SS_ONSTACK` from the system call's stack pointer.

*SA_RESTART* (`Processes.SystemCallRestart`): a call that failed with
`ErrorInterrupted` because a signal alerted the thread, and is one that
may be made again (read, write, open, the console and file-lock
controls, waitpid, waits for processes and threads, channel messages,
socket accept/send/receive), is noted at the end of the call. Entering
a handler with `SignalFlagRestart` rewinds the frame to the system
call instruction (`RewindSystemCall`: `Rip - 2` and the number in RAX;
`Elr - 4` and the first argument back in X0), so the call starts over
when the handler returns; a handler without the flag sees `EINTR`; if
no handler runs at all (another thread took the signal) the call is
made again at once. The waits for signals, sleeps, `poll`/`select`
(`CallWaitForHandles`, `CallWaitForSocket`) and address waits are never
made again, as POSIX lists. A call made again starts over, timeout and
all.

*POSIX and interval timers* (`Processes.PosixTimers`,
`Processes.TimerSchedules`): a table per process, `MaximumPosixTimers`
(64) POSIX timers (their ids are their places) and the three interval
timers after them, made when first set. A timer counts on the uptime
(`CLOCK_MONOTONIC`, `CLOCK_BOOTTIME`, `CLOCK_REALTIME` - whose absolute
times are wall times turned into uptime when set and moved with every
step of the wall clock (`AddWallClockStepRoutine`, the period too);
`ITIMER_REAL`): a
kernel timer (`Kernel.Timers`) whose deferred call re-arms it on its
schedule and queues the signal (`PostTimerSignal`, at `DispatchLevel`
under the process's signal lock alone, waking a taker with an alert;
a signal whose default action ends the process ends it when a thread
takes it); or on processor time: the process's
(`CLOCK_PROCESS_CPUTIME_ID`, `ITIMER_PROF`), its user-mode part
(`ITIMER_VIRTUAL`, from the ticks' split of the exact run time) or one
thread's (`CLOCK_THREAD_CPUTIME_ID`, also of another thread of the
process). Processor time grows only while a thread runs, so those
timers are looked at by the process's threads as they go back to user
mode (`CheckProcessorTimers` in `DeliverPendingSignals`, once per clock
tick per thread); while one is armed the process's threads keep their
tick when they run alone (`NeedsClockTick`,
`SetThreadNeedsClockTick`: the dynamic tick would defer it for a
second), so such a timer is at most a tick late. Periods keep to their
schedule (the next due time from the last), and periods that passed
unseen are overrun. Notification: the signal and value
(`TimerNotifySignal`; no sigevent: SIGALRM with the timer's id), an
event handle (`TimerNotifyEvent`, for SIGEV_THREAD; expiries while it
is still signaled count as overrun, taken by `CallGetTimerOverrun`), or
nothing (`TimerNotifyNone`). Setting and deleting take one mutex;
deleting stops the kernel timer and its call (twice, as
`Objects.Timers` does) and waits for processor-time checks holding the
timer. exec deletes the POSIX timers and keeps the interval timers; a
forked child has none; the end of the process deletes them all before
it is marked as ended.

*Processor-time clocks* (`Processes.ProcessorClocks`): a thread's
exact run time, a process's sum over its threads (ended ones included);
the clock of a given process (any running one) or thread (of the
caller's process) has Linux's encoding, `not (Id shl 3)` plus 2, plus 4
for a thread. The resolution is a nanosecond.

`Kernel.SignalSelfTest` checks the queue (order, a timer's entry once
and not counted, the limit, a removed timer entry taking its pending
bit), the schedule arithmetic, the clock ids and the exception signals.
### Files and local sockets (250-259)

| Number | Call | |
|---|---|---|
| 250 | `CallReadAt` (Handle, Buffer, Count, Offset) | pread of a file or block device, the position untouched; each 16 KiB piece one VFS call under the volume's lock; `ErrorIllegalSeek` for pipes, sockets, terminals |
| 251 | `CallWriteAt` (Handle, Buffer, Count, Offset) | pwrite (the file grows as needed; an appending handle writes at Offset too) |
| 252 | `CallSyncHandle` (Handle, Flags) | fsync/fdatasync of one file (`SyncHandleDataOnly`), see "The block cache"; `ErrorInvalidArgument` for pipes and sockets |
| 253 | `CallCreateLocalSocket` (Kind, Flags, PairAddress) | a local socket (`LocalSocketStream`, `LocalSocketDatagram`, `LocalSocketPackets`; `LocalSocketNonBlocking`), or with PairAddress a connected pair (socketpair) |
| 254 | `CallBindLocalSocket` (Handle, NameAddress) | to a `TAbiLocalSocketName`: a path (a socket node is made there), an abstract name (first byte 0), or with Length 0 one picked by the kernel |
| 255 | `CallConnectLocalSocket` (Handle, NameAddress) | to a listener (waits while its backlog is full) or a datagram socket's destination; a path needs write permission on its node |
| 256 | `CallSendLocalMessage` (Handle, MessageAddress, Flags) | a `TAbiLocalMessage`: bytes, handles to pass, for datagrams the name to send to |
| 257 | `CallReceiveLocalMessage` (Handle, MessageAddress, Flags) | bytes, passed handles installed as the receiver's, the sender's name and credentials; `LocalMessageTruncated`, `LocalMessageHandlesCut` |
| 258 | `CallQueryLocalSocket` (Handle, Which, Buffer) | the name, the peer's name, the peer's credentials, the kind |

**Local sockets** (`Processes.LocalSockets`, the names in
`Processes.LocalSocketNames`, the calls in `Processes.LocalSocketCalls`)
are a handle kind of their own (`HandleKindLocalSocket`), told to
programs as `HandleKindSocket`; listen, accept, shutdown, the options,
`CallWaitForSocket`, `CallRead` and `CallWrite`, and send and receive
without names take them through the network socket calls (the
dispatcher sends them on, `PerformSocketCallOnLocalSocket`), and
`CallWaitForHandles` waits for them to be readable. Each socket queues
the messages sent to it: one send is one message - its bytes, the
objects it passes (each held as an open handle while in flight, as a
channel message's are) and who sent it (credentials and, for
datagrams, the sender's name). A datagram or packet socket receives
messages whole (cut to the buffer, `MSG_TRUNC`); a stream joins them
but never reads past a message that passes objects, so they come with
their bytes. connect makes the server's end at once and queues it in
the listener's backlog; accept takes it. Senders wait for room in the
receiver's queue (256 KiB, or 128 messages; `SO_RCVBUF` changes it);
readers for the `Readable` event. One mutex guards every local socket
and is never held while waiting. A socket's open handles are counted
(`NoteHandleOpened`): when the last closes, its peer sees the end of
the stream (reads 0, writes `ErrorBrokenPipe`, which the C library
turns into SIGPIPE), its backlog's connections are released, its name
is given up and what was queued is dropped, closing what it passed. A
socket passed in a message queued on itself is never collected (Linux
has a collector for such cycles). Names: a path is a socket node
(`NodeKindSocket`, `KindSocket`; ext and memory volumes have them, FAT
and exFAT do not) known by its volume and node number, so any path to
it connects; it stays after the socket closes (programs remove it
before binding again); abstract names go with their socket. Credentials
(`SO_PEERCRED`) are those of whoever made the peer: the connecting
process for a server's end, the listener's maker for the client, each
other's for a pair.

Pascal programs reach them through `Sys.LocalSockets` (libsystem):
`CreateLocalSocket`, `CreateLocalSocketPair`, `BindLocalSocket` and
`ConnectLocalSocket` with a `TAbiLocalSocketName` (`MakeLocalSocketName`
for a path or, with `Abstract`, a name in the abstract namespace),
`SendLocalMessage` and `ReceiveLocalMessage`, the name, the peer's name
and credentials, and the kind; listening, accepting and waiting are
Sys.Sockets' as for network sockets. Free Pascal's sockets unit
(`AF_UNIX`) and simpleipc are built on it ("Free Pascal's packages").
### Event descriptors (260-269)

eventfd, timerfd, signalfd, epoll and inotify are kernel objects behind
handles of their own kinds (`Processes.EventDescriptorCalls`), each
ready for `CallWaitForHandles` (so for poll and select) and for event
polls like every other waitable object, and read with `CallRead`; their
records are Linux's, so the C library passes them through. Their
constants and records are in `shared/Abi.EventDescriptors.inc`. A
handle made non-blocking (`EventDescriptorNonBlocking` when made, or
`CallControlHandle`'s `ControlSetNonBlocking`, which fcntl's `O_NONBLOCK`
sets) fails with `ErrorWouldBlock` instead of waiting.

| Number | Call | |
|---|---|---|
| 260 | `CallCreateEventCounter` (InitialValue, Flags) | eventfd (`Objects.EventCounters`): a 64-bit count; a read of 8 bytes takes it all (or one, `EventCounterSemaphore`) and waits at zero; a write adds, waiting while the sum would pass 2^64-2 |
| 261 | `CallCreateTimerDescriptor` (Clock, Flags) | timerfd (`Objects.TimerDescriptors`) on the real time, monotonic or boot clock (Linux's ids; the last two are the uptime) |
| 262 | `CallSetTimerDescriptor` (Handle, Flags, New, Old) | timerfd_settime and (New 0) timerfd_gettime: `TAbiTimerSpecification` (struct itimerspec), `TimerAbsolute`, `TimerCancelOnSet` |
| 263 | `CallQueryHandleReadiness` (Handle) | what poll says of any handle now (`PollReadable`, `PollWritable`, `PollError`, `PollHangUp`; `Processes.HandleReadiness`) |
| 264 | `CallSetSignalDescriptor` (Handle or -1, Mask, Flags) | signalfd (`Processes.SignalDescriptors`), or a new mask |
| 265-267 | `CallCreateEventPoll`, `CallControlEventPoll`, `CallWaitEventPoll` | epoll (`Processes.EventPolls`) |
| 268-269 | `CallCreateWatchGroup`, `CallChangeGroupWatch` | inotify (`FileSystem.WatchGroups`) |

**Readiness without looking at everything.** Kernel events can have
observers (`Kernel.Events`): routines told of every signal of the event
(and of a semaphore's release) under the dispatcher lock, before its
waiters are released; they wait for nothing and consume nothing. Each
object kind names at most two readiness events (`HandleReadinessEvents`:
a pipe end's Readable or Writable, a socket's Readable and Writable, a
device's ReadyEvent and WritableEvent, an event counter's Readable and
Writable, the single event of the others) and says what it is ready for
from its state (`HandleReadiness`), without its locks.

**Event polls** (epoll). An entry per handle number and object added
holds a reference to the object and an observer on each of its
readiness events; a signal puts the entry on the poll's ready list and
signals the poll's Ready event, from any level. A wait takes entries off
the list, asks each object what it is ready for and reports what was
asked for (`PollError` and `PollHangUp` always): a level triggered entry
still ready goes back on the list, an edge triggered one waits for the
next signal (every write to an eventfd or a pipe signals again, as on
Linux), a one shot one is disabled until modified; a wait finding
nothing resets Ready (only while the list is empty, under the event
lock) and waits on it, alertable. Entries are found by number in 64
buckets; any number of them, unlike `CallWaitForHandles`' 64 handles.
Files are refused (`ErrorNotPermitted`: always ready), a poll inside
itself or in a loop too, and polls nest at most four deep.
`PollExclusive` is accepted (every waiter wakes). A registration lasts
until removed, until the poll goes, or until the object's last handle
is closed in any process: object headers count the handles that name
them (`NoteObjectHandleOpened`/`Closed`, kept by `Processes.Handles`),
and the last close takes the object's entries out of every poll
(`ForgetObjectInEventPolls`, before the handle's reference goes), so
closing a socket's last descriptor closes it even while it is in a poll.
The entries on an object are listed in its header too. One mutex guards
the entries; the ready lists are the event lock's.

**Timer descriptors.** Armed with a first time (relative, or a time of
its clock) and a period, in nanoseconds; each time it goes off (a
deferred call at DispatchLevel, under the timer's spin lock) the count
of expirations grows by every period gone by, and Ready is signaled; a
read takes the count. An absolute real time timer follows the wall
clock: `Kernel.WallClock` calls its step routines after every step (not
a gradual adjustment, and not on resume, when the other processors are
still frozen), and its uptime deadline is worked out again - or, armed
with `TimerCancelOnSet`, it is stopped and reads fail with
`ErrorCanceled` (and it is ready) until it is armed again.

**Signal descriptors.** A program blocks the signals and reads them: a
read takes the lowest waiting signal of the mask - the process's or the
reading thread's - as a `TAbiSignalDescriptorRecord` (struct
signalfd_siginfo: the signal, the sender and its user, `SignalCodeUser`,
`SignalCodeKernel`, `SignalCodeQueue` or `SignalCodeTimer`, the value, a
timer's id and overrun), as many as fit, through
`Processes.Signals.TakeSignal`: real-time signals come from their queue
in order, a timer's with its overrun. A descriptor reports the signals
of the process that made it: `Processes.Signals` tells it of every
signal made to wait (`NoteSignalWaiting` signals its Ready), and Ready
is brought up to date before every wait on it and after every read, so
a signal taken some other way leaves nothing stale. For it (and
sigwait) a signal ignored by default that every thread blocks (SIGCHLD,
SIGWINCH, SIGURG) now waits instead of being dropped, as on Linux; once
unblocked it is dropped.

**Watch groups** (inotify). Members are ordinary watches
(`FileSystem.Watches`) whose records go to the group's queue instead of
their own, translated into Linux's events: names created and removed
(`GroupWatchMovedTo`/`MovedFrom` when moved in or out - native watch
records carry `WatchRecordMoved` for that now), renamed in a folder (both
halves with one cookie, the same for every watch that sees the rename),
written, attributes changed, the item itself removed (then
`GroupWatchIgnored`), moved, or its volume gone (`GroupWatchUnmount`,
then ignored); `GroupWatchIsDirectory` for folders. The file systems
report no opening, closing or reading, so those events are accepted
and never come. Adding a path watched already (same volume and node)
changes that member's mask (`GroupWatchMaskAdd`, `GroupWatchMaskCreate`
as Linux's); `GroupWatchOnlyDirectory`, `GroupWatchDontFollow`,
`GroupWatchOneShot` as Linux's. Up to 4096 records wait, then one
overflow record. The group's state is guarded by the watch lock.

**In the C library.** `epoll_create1`, `epoll_ctl`, `epoll_wait` and
`epoll_pwait` (the mask set around the wait, as ppoll's; at most 64
events per call; `struct epoll_event` is packed on x86-64 and copied
over), `eventfd`, `eventfd_read`/`eventfd_write`, `timerfd_create`/
`settime`/`gettime` (`CLOCK_REALTIME`, `CLOCK_MONOTONIC`,
`CLOCK_BOOTTIME`), `signalfd`, `inotify_init`/`init1`/`add_watch`/
`rm_watch`, with `*_CLOEXEC` and `*_NONBLOCK`.

The kernel self tests (`Kernel.EventDescriptorSelfTest`, every boot)
check observers, event counters, event polls (level and edge triggered,
one shot, modifying, a wait woken by another thread, nesting and loops,
entries forgotten with the last handle) and timer descriptors (periods
counted, stopping, a past absolute time, cancel on set and a timer that
follows a step of the clock, stepped by nothing); ctest's "event
descriptors", "epoll" and "inotify" groups check them from C, and a
coretest line runs the last two as an ordinary user.

### OpenGL, OpenGL ES, EGL and Vulkan (Mesa)

Mesa 26.3.1 is a port (`ports/graphics/mesa`, meson): the software
renderers llvmpipe (the default: shaders compiled to machine code by
LLVM at run time), softpipe (`GALLIUM_DRIVER=softpipe`, no LLVM) and the
Vulkan 1.4 driver lavapipe, behind `libEGL.so.1`, `libGLESv1_CM.so.1`,
`libGLESv2.so.2`, `libGL.so.1` and `libOpenGL.so.0` (desktop OpenGL 4.x
compatibility and core contexts through EGL; below) and
`libvulkan_lvp.so` with its ICD file, all in `/usr/local/lib`, with
`libgallium-26.3.1.so` holding the drivers. LLVM's libraries are the
port `devel/llvm` (23.1.6, the host's code generator only, static and
position independent and also as one shared library, `libLLVM.so`;
cross-compiled with CMake: LLVM builds its TableGen programs natively
first), Mesa's build dependency; Mesa links the shared library, which
the port `devel/llvm-runtime` puts on the system alone (copied from the
llvm package's build; llvm provides llvm-runtime and the two conflict,
so a system with llvm installed needs nothing more). Mako and MarkupSafe,
which Mesa's build needs in Python, are sources of the port found
through `PYTHONPATH`, never installed. The ports tool's CMake toolchain
files put `scripts/portstool/cmake` on `CMAKE_MODULE_PATH`:
`Platform/FreePascalOS.cmake` tells CMake the system is a Unix with ELF
shared libraries named and linked as on Linux.

The patches, one concern each where they can be: Mesa learns the system
(`DETECT_OS_FREEPASCALOS` beside managarm's, the other mlibc system;
`_GNU_SOURCE`; non-executable stacks for its assembly), uses its DRI
frontend without DRM (the "pseudo-drm" platform GNU Hurd uses: no
libdrm, no kernel graphics interface yet), finds LLVM through its CMake
package, and gallivm asks for `CallSetMemoryPolicy`
(`MemoryPolicyAllowDynamicCode`) before compiling anything, as the
kernel's W^X demands of a JIT (code written into read-write pages, then
protected read-execute). LLVM's own patches: the `freepascalos` OS in
target triples (the Clang toolchain's 0001) and its Support library on
the system (`endian.h`, `statvfs`'s `f_flag`).

**Desktop OpenGL without GLX.** There is no X server, so no GLX: a
desktop OpenGL context comes from EGL (`eglBindAPI(EGL_OPENGL_API)`,
compatibility or core profile, on the display server's windows or the
surfaceless platform's pbuffers). Programs and libretro cores still link
OpenGL's functions by name (`-lGL`, CMake's `OpenGL::GL` and
`OpenGL::OpenGL`, pkg-config `gl` and `opengl`), so Mesa's port builds two
libraries in `src/mesa/glapi/openglapi` (only with `-Dglx=disabled
-Dglvnd=disabled`) that are nothing but entry points into Mesa's
dispatch, as `libGLESv2` is:

- `libGL.so.1` (pkg-config `gl`): every GL function Mesa's own libGL
  exports (its `libglapi_bridge`, `src/glx/libgl-symbols.txt`), the glX
  ones left out - what programs built for GNU/Linux's `-lGL` need, the
  extension functions included;
- `libOpenGL.so.0` (pkg-config `opengl`): OpenGL 1.0 to 4.5, the set
  GLVND's libOpenGL exports, for programs linked the GLVND way
  (`-lOpenGL -lEGL`).

GLVND itself was the other choice: its dispatching libraries in front of
Mesa's EGL as a vendor library. Without GLX it builds no `libGL` (only
`libOpenGL`, whose set lacks the extension functions programs and cores
call by name), it would add a second dispatch layer and vendor loading
for the one implementation the system has, and Mesa's own entry points
already reach the context EGL made current. Should a second driver
stack come (a vendor's), GLVND can replace these two libraries without
changing a program: the names, sonames and pkg-config files are the
same. `gldesktop-libgl` and `gldesktop-libopengl` (the `gldemos` port)
check both: a desktop context from EGL's surfaceless platform,
fixed-function drawing, vertex arrays, a framebuffer object on a texture
and a GLSL program, all called by name, read back and compared.

**Windows for EGL.** EGL's native platform is the display server
(`platform_freepascalos.c` in Mesa's `src/egl/drivers/dri2`,
`_EGL_PLATFORM_FREEPASCALOS`, `-Dplatforms=freepascalos`, which is also
`egl-native-platform`): `EGLNativeWindowType` is a `struct fpos_window *`
and `EGLNativeDisplayType` a `struct fpos_display *` (ignored:
`EGL_DEFAULT_DISPLAY` does as well), from `<freepascalos/windowing.h>`
(below). The renderers draw into buffers of their own (the "swrast"
loader); at `eglSwapBuffers` the loader's putImage copies the finished
frame into the window's surface section, a line at a time, and sends
`RequestDamage` for it. The drawable's size is read from the window at
each frame, so after the program gives the window a new surface
(`EventResized` → `fpos_window_set_surface`) the next frame has the new
size. Configurations: 32-bit BGRA and BGRX (the surface's $AARRGGBB),
window and pbuffer, with depth and stencil, buffer age and swap with
damage. The swap interval (0 to 10, 1 by default) paces
`eglSwapBuffers`: the display server tells no refresh yet, so a frame
of interval N may be shown N sixtieths of a second after the last one
(`fpos_pace_frame`, CLOCK_MONOTONIC; a frame late by a whole period
starts the count again), and interval 0 does not wait - what GLFW's
`glfwSwapInterval` and games' VSync setting ask for. EGL's surfaceless platform
(`EGL_PLATFORM_SURFACELESS_MESA`) gives pbuffers and framebuffer objects
without a display server.

**Windows for Vulkan.** An instance extension of the system's own,
`VK_FPOS_window_surface` (added to Mesa's copy of the registry, `vk.xml`:
platform `freepascalos`, `VK_USE_PLATFORM_FREEPASCALOS_FPOS`, author tag
`FPOS`, extension number 1999, so
`VK_STRUCTURE_TYPE_WINDOW_SURFACE_CREATE_INFO_FPOS` is 1001998000;
`include/vulkan/vulkan_freepascalos.h`): `vkCreateWindowSurfaceFPOS` with a
`VkWindowSurfaceCreateInfoFPOS` naming a `struct fpos_window`, and
`vkGetPhysicalDeviceWindowPresentationSupportFPOS`. Mesa's window system
integration has a backend for it (`wsi_common_freepascalos.c`,
`VK_ICD_WSI_PLATFORM_FREEPASCALOS`): the surface's current extent is the
window's surface size, formats B8G8R8A8 UNORM and sRGB, present modes
FIFO, mailbox and immediate (alike: no vsync); swapchain images are
processor images (lavapipe is a software device), and presenting copies
the image into the window's surface and names it damaged, then returns
`VK_SUBOPTIMAL_KHR` while the window's size differs from the swapchain's
(the program makes a new one). The Vulkan headers (Mesa's copy, with the
extension) are installed with the port. There is no Vulkan loader yet: a
program opens `libvulkan_lvp.so` and takes its functions from
`vk_icdGetInstanceProcAddr` (`vkcube` does).

**`<freepascalos/windowing.h>`** (installed with the C library's
headers, beside `<freepascalos/syscall.h>`, which gained the port,
channel and section calls 79-85) is the display server's protocol for C:
`struct fpos_window_message` (the same 152 bytes as
`TWindowMessage`), the request and event numbers C programs need, and
header-only calls - `fpos_display_connect` (the port `display`,
`RequestHello` answering pings, `EventWelcome`), `fpos_display_next_event`
and `fpos_display_wait_for` (events that come while waiting for a reply
are kept, `EventPing` is answered as it comes), `fpos_window_create`
(a section of width x height pixels mapped, `RequestCreateWindow`),
`fpos_window_show`, `fpos_window_set_title`, `fpos_window_set_surface`
(a new section, `RequestSetSurface`), `fpos_window_damage` and
`fpos_window_destroy`. Keep it in step with `Windowing.Protocol`.

`ports/graphics/gldemos` (from the port's `files/`, on the system disk)
has the programs: `gltest` (no window: OpenGL ES 2, OpenGL ES 1.1 and
desktop OpenGL contexts on EGL's surfaceless platform; clears, a GLSL
program and a triangle, pixels read back; "gltest: all N checks
passed"), `glgears` (three turning gears in a window with OpenGL ES 2;
arrow keys turn the view; `glgears -n FRAMES` draws that many frames,
checks the picture and prints the rate) and `vkcube` (a turning cube in
a window with Vulkan through a swapchain, its shaders compiled to SPIR-V
by the build machine's glslangValidator; `vkcube -n FRAMES` checks the
window's surface shows the cube). The C library's `<sys/ioccom.h>`
(ioctl request macros in Linux's encoding, which mlibc keeps in its
Linux option) came with the port: Mesa's DRM and sync file headers use
it.

`ports/image.list` puts gldemos (and so mesa) on the system disk, and a
coretest line runs `gltest` on llvmpipe and on softpipe when the disk
has it; `glgears -n` and `vkcube -n` need the display server: another
coretest line starts one and runs `glgears` drawing freely, then
`glgears -n 30` and `vkcube -n 30` beside it (both must get their windows
and draw), and the programs are tried in a session
(`scripts/take-screenshots.py` plans).

`ports/games/doomgeneric` is Doom on the same header: doomgeneric (id
Software's Doom source, as Chocolate Doom keeps it, behind six platform
functions) with a platform layer of the port's own
(`files/doomgeneric_freepascalos.c`). Its window starts at the largest
whole multiple of 320x240 logical units (up to three) that fits the
screen, in pixels at the display's scale, and is resizable; each frame
the engine's 320x200 picture is scaled (nearest pixel, a column table
and repeated rows copied) to the largest 4:3 rectangle of the surface,
with black bars around it, the surface made again after `EventResized`
and `EventScaleChanged`. Keys are translated from scan codes to Doom's
key codes (Ctrl fires, Space uses, Shift runs, Alt strafes), every key
held is released when the window loses the keyboard, and closing the
window quits as the menu does (`I_Quit`: the configuration saved).
Ticks come from `CLOCK_MONOTONIC`; `DG_SleepMs` waits on the display's
channel with a timeout (a key ends the wait).

Sound and music share one stream of `/dev/audio`, the default output
(which the stream follows when another is chosen;
`files/doomgeneric_freepascalos_audio.c`: 16-bit stereo at
`snd_samplerate`, set with `ControlAudioSetFormat`) with two sources,
each a function that adds its next frames to a 32-bit mix: the sound
effects (`files/doomgeneric_freepascalos_sound.c`, a `sound_module_t`:
DMX lumps, unsigned 8-bit, stepped in 32.32 fixed point with linear
interpolation and Doom's volume and separation) and the music. The
stream is topped up to 85 ms ahead by asking `ControlAudioGetQueued`,
the sources mixed, clipped and written, so a write never waits; that
happens every tic (the sound module's Update and the music module's
Poll) and in `DG_SleepMs`, since Doom's screen wipe loops on `I_Sleep`
without updating the sound. Without an audio output Doom plays
silently.

The music is Doom's OPL music, as an AdLib or Sound Blaster played it,
from Chocolate Doom 3.1.1 (kept with the port in
`files/chocolate-doom`, with its licence and a README naming the
release and the FreePascalOS changes): `src/i_oplmusic.c` (MUS converted to MIDI by
doomgeneric's own `mus2mid.c`, read by `src/midifile.c`, played with the
WAD's GENMIDI instruments with DMX's voice allocation for the game's
version) on its `opl/` library (`opl.c`, `opl_queue.c` and the Nuked
OPL3 emulator `opl3.c`). Chocolate Doom's SDL driver is replaced by
`files/opl_freepascalos.c`: the chip is the stream's music source, and
the clock the player's `OPL_SetCallback` events wait for is the frames
it has made. Asked for frames, it makes them up to the next event's
frame, runs the event (registers written, the next one scheduled), and
goes on, all in Doom's thread, so nothing locks and the timing is exact
to the frame whatever the tic rate; the chip's two timers (read by the
detection) run on the same clock, and `OPL_Delay` runs it forward by
making frames that are dropped. The DMX music module the engine asks
for (`DG_music_module`, `files/doomgeneric_freepascalos_music.c`) wraps
`music_opl_module`. `snd_musicdevice` 3 or 2 turns it on (the default,
0 off), `snd_dmxoption` (`-opl3`, the default, or empty for an OPL2)
picks the chip. The Nuked OPL3 emulator takes about 2% of a core at
48 kHz (measured on the build machine; `tools/DoomMusicCheck/run.sh`
plays a Freedoom song through the same files into a WAV and checks it
is not silent). Patches make doomgeneric's headers Chocolate Doom 3.1's
where the music needs it (`PACKED_STRUCT`, `opl_driver_ver_t`), bind
and save `snd_dmxoption`, and give `opl.c` the FreePascalOS driver and
its `OPL_Delay` in place of SDL's; `files/chocolate_doom_compat.h`
supplies the few helpers (`SDL_SwapBE32`, `I_Realloc`, ...) the music
files expect.

Four further patches: IWADs searched in the current folder, `DOOMWADDIR`,
`DOOMWADPATH`, `/usr/local/share/games/doom` and
`/usr/share/games/doom`, Freedoom Phase 1 preferred to Phase 2;
settings and saves in `~/.doom/` (saves per IWAD); `I_Quit` exits; no
zenity. `ports/games/freedoom` installs Freedoom's IWADs in
`/usr/local/share/games/doom`; `ports/image.list` puts both on the disk
(`freedoom with doomgeneric`: the data only with the game).

### Tests

`toolchain/ctest`: `ctest` (C: stdio, malloc and mmap, strings, math,
time, files and directories with `*at` calls, the environment, pthreads
with mutexes, condition variables, `__thread` and once, fork/exec/waitpid,
`posix_spawn`, several children, process groups, pipes with `dup2` and
`popen`, Unix domain sockets of all three kinds (paths, abstract names,
autobind, `SCM_RIGHTS` across fork, `SCM_CREDENTIALS`, `SO_PEERCRED`,
shutdown, poll, non-blocking), pseudo-terminals through `/dev/ptmx` and
`openpty`, pread/pwrite from four threads on one descriptor, preadv and
pwritev, fsync and fdatasync, nanosecond times, msync and mincore, the
clock page against the system call, signal handlers, masks and pending signals, SIGCHLD, SIGPIPE,
SIGSEGV caught with `siglongjmp`, signals between processes, TCP over
loopback between threads with `poll`, UDP with `select`, `dlopen`, exec from a process with a thread running, exec of a Free Pascal program (`/bin/echo`), `alarm` and a periodic `setitimer`; real-time signal order with `sigqueue`, `kill` and handlers, `sigtimedwait` timeouts and sendings from a thread and a child, `sigaltstack` with `SS_ONSTACK` and stack overflows handled on it in the main thread and a pthread, `SA_RESTART` and the never-restarted `nanosleep`; POSIX timers with values and overruns, the default notification, `SIGEV_NONE`, `SIGEV_THREAD`, absolute real-time expiries, processor-time timers of the process and a thread, `ITIMER_VIRTUAL` and `ITIMER_PROF`, the processor-time clocks and `clock_getcpuclockid`/`pthread_getcpuclockid`;
eventfd, timerfd, signalfd, epoll (a hundred pipes, a TCP server,
nesting, fork) and inotify; the C.UTF-8 locale (LANG, `setlocale`,
multibyte conversions, wide character classes and case, `wcwidth`, a
stand-in for other UTF-8 names); allocation failure: `malloc` of `SIZE_MAX`,
of half the address space and of 1 TiB, `calloc`, `realloc` (the old
block intact) and `posix_memalign` of 1 TiB fail with `ENOMEM` and the
heap works on; 798 checks), then `hello-static` and `cxxtest` (iostreams, containers,
exceptions through ten frames and across threads, `std::thread`,
mutexes, atomics, chrono, `new` of 1 TiB throwing `std::bad_alloc`) as programs of their own; with Clang (`make
clang-toolchain`) also `ctest-clang --groups-only` (every group again,
compiled by Clang), `cxxtest-clang` and `hello-clang-static` (printed as
skipped when the disk lacks them). `make c-test` boots
(QEMU, `ACCEL=kvm` for speed; with `ARCH=arm64` QEMU's virt machine) with
`init=/usr/bin/ctest` and passes when
every check did (`scripts/test-c-runtime.sh`, log in
`build/amd64/c-test-serial.log`); a coretest line runs `ctest` when the
system disk has it, and two more its `realtime-signals` and `timers` groups alone.
