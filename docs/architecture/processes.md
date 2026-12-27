# Objects, processes and memory

<!-- summary: Object namespace, user mode source layout, processes, ASLR, virtual memory, threads, TLS, system calls, memory pressure, exceptions -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Objects

Every object has a header (signature, reference count, type, name record)
followed by its body; callers only ever see body pointers. An object is
deleted, through its type's delete routine, when its last reference is
dropped. Thread objects embed the scheduler's thread control block.

### The object namespace

Named objects live in a tree of directories (`Objects.Namespace`),
written as paths from the root with backslashes:

| Directory | What is in it |
|---|---|
| `\Device` | every device listed under /dev (`Io.Manager` names each one it lists, with its owner and mode, and takes the name away with `UnlistDevice`) |
| `\Storage` | the disks and partitions (`TBlockDevice`) |
| `\Kernel` | the console (`Console`) and the system process (`System`) |
| `\Ports` | the ports of `CallCreatePort`, owned by their creator, mode 0666 (connecting is the server's to judge) |
| `\Shared` | what programs name: events, semaphores, mutexes, sections, timers (mode 1777, like /tmp) |

A directory is an object of type `Directory` holding a list of entries;
an entry is the name record in the header of the object named there
(`TObjectNameRecord`: the directory, the link in its list, the name of
up to 63 characters, owner, group, mode, flags). A named object holds a
reference to its directory, so a directory lives while anything is named
in it. The namespace holds none to an ordinary object: its name goes
when the object is deleted (`DetachObjectName`, called only for objects
that were ever named, so most deletions never touch the namespace) or
when removed (`RemoveObjectName`); the object goes on unnamed. Directories
are permanent: the namespace holds a reference until the name is removed,
which needs an empty directory that a program made (the kernel's stay;
programs may make 1024 in all). A lookup takes a reference only if the
object is not already being deleted (`TryReferenceObject`): a count that
reached zero still has its entry until its deletion takes it out. One
spin lock guards the tree (lookups are short walks, and names go at
DispatchLevel too). `CreateObject(Type, Path)` names a kernel object
(root, 0600); `CreateNamedObject` takes the owner and mode;
`LookupObjectByName(Path, Type)` finds one without checks.

Permissions work as for files, through the caller's `TNamespaceCaller`
(the kernel's own calls are unchecked; a program's carries its
credentials and the routines that judge them, `Processes.ObjectNameCalls`):
search (x) on every directory on the way, write (w) on a directory to
name or remove in it (in a sticky one, removing needs the name's or the
directory's owner, or root), read (r) to list one, read and write on an
object to open it; chmod by the owner, chown by root, the group by the
owner to one of its groups. Root passes every check.

System calls (200-205; `Sys.NamedObjects` in libsystem):

| Call | Does |
|---|---|
| 200 `CallCreateObjectDirectory` (Path, Mode) | a directory of the caller's (umask applied) |
| 201 `CallNameObject` (Handle, Path, Mode) | names an unnamed event, semaphore, mutex, section or timer: `ErrorExists` if taken, `ErrorBusy` if named already |
| 202 `CallOpenNamedObject` (Path, Kind) | a new handle to it (Kind 0: any that opens; directories, devices and ports do not: `ErrorUnsupported`) |
| 203 `CallListObjectDirectory` (Path, Buffer, Capacity, FirstIndex) | `TAbiObjectDirectoryEntry` records (name, type, the kind it opens as, flags, owner, group, mode, entries, references); returns how many there are |
| 204 `CallRemoveObjectName` (Path) | the name goes; the object stays while handles hold it |
| 205 `CallSetObjectSecurity` (Path, Mode, Owner, Group; -1 leaves one) | chmod and chown |

A process restricted from port connections can use none of them. The
library's `CreateNamedEvent`, `CreateNamedSemaphore`, `CreateNamedMutex`
and `CreateNamedSection` create or open: a new object is named, and if
the name is taken the existing one is opened instead (trying again if it
went away in between), so two programs agree on one object by its name
alone. `objls [-l] [-R] [PATH]` lists the namespace (mode, owner, group,
references, type, name). `objtest` (in coretest) checks it from user
mode, the self test `Kernel.ObjectNamespaceSelfTest` from the kernel
(as root and as a checked user with id 1000).

A reference count never wraps: one that reaches
`ObjectReferenceCountLimit` (2^40, which only a reference leak gets to)
stays there, the log says so (`[object] Warning: the reference count of
... saturated`), and the object is never deleted - a leak instead of a use
after free. A self test takes a count to the limit
(`SetObjectReferenceCountForTest`) and checks it stays.

## User mode

### Source layout

The user mode sources are in `userland/`, sorted by what a program is:

| Folder | What is in it | Installed as |
|---|---|---|
| `apps/NAME/` | a desktop program: `NAME.pas`, its units, `program.info`, its own `icons/` (browser, files, paint, terminal, taskmanager, logviewer, notepad, calculator, imageviewer, controlpanel, volumecontrol) | `/app/NAME/` |
| `apps/demos/NAME/` | the same for the demos (controlgallery, the Control Gallery) | `/app/NAME/` |
| `system/` | services, the session programs and the browser's content process: a folder each for those with units (servicemanager, logservice, displayserver, sessionmanager, desktop, network, timesync, systemsettings, sshd, sftp-server, webcontent), `login.pas` | `/bin/NAME` |
| `commands/` | command line tools: `coreutils/` (the standard utilities, a file each), `files/`, `networking/`, `administration/`, `display/`, `media/` and `web/` (the other single-file tools by topic), and a folder each for the tools with units of their own (sh, sed, printf, wget, ssh, pkg, log, nc, netstat, ss, js, mediaplay, sysinfo, webrender) | `/bin/NAME` |
| `tests/` | test and benchmark programs: a file each, a folder each for those with units (av1check, dnstest, hangtest, networktest, threadtest) | `/bin/NAME` |
| `lib/NAME/` | the shared libraries, `libNAME.so` | `/lib` |
| `data/` | what is not compiled: `etc/` (copied to `/etc`), `fonts/` (the outline fonts and their licences), `icons/` (`make-icons.py`, which draws the icon theme and the pointers' pictures), `pointers/` | `/etc`, `/lib/fonts`, `/usr/share/icons`, `/lib/pointers` |

A program with units of its own keeps them all in one folder named
after it, beside `NAME.pas`; the program's name is the folder's and
the file's. `userland/userland.mk` finds the programs by these rules
(`USER_PROGRAM_SOURCES`, `APP_PROGRAM_FOLDERS`): every `.pas` in
`system/`, `tests/` and the groups of `commands/`
(`SINGLE_FILE_PROGRAM_FOLDERS`), every other folder of those areas as
one program, and every folder of `apps/` and `apps/demos/` with a
`program.info`; two programs may not share a name. Where a source is
says nothing about where it is installed: everything but the apps goes
to `/bin`.

### Processes and address spaces

Each user process has its own top level page table. The kernel half is
copied from the kernel's table when the process is created, so kernel
addresses stay valid in every process; the scheduler loads a thread's
`AddressSpaceRoot` into CR3 when it switches between processes.

User memory is described by regions (`Processes.AddressSpace`):
the program image, shared libraries, heap allocations, thread stacks and
an 8 MiB main stack, each at a random place of its own (see "Address
space layout randomization" below; with `aslr=off` the program is at
0x400000, libraries from 0x7F00_0000_0000, allocations from
0x1000_0000_0000 and the stack below 0x7FFF_FFFF_F000). Pages are only
mapped when first touched: the page fault handler asks the address space
whether the address belongs to a region and, if so, maps a zeroed page. A
fault anywhere else in user mode ends just that process (exit status 139,
as a segmentation fault on Unix). The threads of a process share its
address space; region changes, page commits and the copies the kernel
makes in and out of it are serialized by a spin lock in the address space.

The regions are kept in a region tree (`Processes.RegionTree`): an AVL
tree ordered by start address, one kernel heap node per region, each
node also holding its subtree's lowest start, highest end and largest
gap between neighbouring regions. Finding the region of a faulting
address, checking that a new region overlaps none (only the region
starting last below its end can) and first-fit search for free room
above a base (subtrees whose largest gap is too small are skipped
whole) all take time logarithmic in the number of regions. Nothing
bounds the number but the address space and the process's region
limit (65536 by default, see "Process limits"); the tree code depends
on nothing else in the kernel and is tested on the host against a plain
list (`tools/RegionTreeTest`, `make region-tree-test`).

What goes with what: a thread's stack, the stack's guard and its thread
data go when the thread exits, however it ends (an exit call, the
process ending, `CallTerminateThread` while it waits); an allocation
made with `AllocateForThread` (the runtime's threadvar block, its
dynamic TLS vector and blocks) goes with its thread too unless freed
before (the region remembers its owner's id, so an address freed and
handed out again is never taken by mistake; a thread that made more
than one has all of them looked for when it ends); device mappings and
sections go with `CallFreeMemory`;
libraries are never unloaded, and everything goes with the address
space.

Each process also holds a reference to a mount namespace
(`TProcess.MountNamespace`, see "Mount points" in file-systems.md):
the one it was started or forked in, or a copy when its creator passed
`ProcessNewMountNamespace` (root only) or it asked for one itself
(`CallMountVolume` with `MountNewNamespace`; refused while the process
has more than one thread running, since its threads share the reference
and the others would go on in the old namespace). It gives the reference up
when it ends (`EndProcess`, with no lock held, as the last one takes the
namespace's mounts down); one that never ran does so when its object
goes. The VFS finds the caller's namespace through the hook
`Processes.MountCalls.InitializeMountCalls` installs; kernel threads use
the initial namespace.

A thread whose threadvar block is refused (its process at its commit
limit as the thread starts) cannot run any of the runtime: `RunError`
and `Halt` use threadvars (`ExitCode`, `InOutRes`), so reaching for them
asked for the block again, was refused again and recursed until the
stack overflowed (a content process at its limit ended with 139, its
report lost). `SysAllocateThreadVars` now writes "Runtime error 203: no
memory for a new thread's threadvars" straight to the error output and
ends the process with 203 at once, as any refused heap block would
(`memorytest charge` starts a thread at its own commit limit and wants
203).

#### Address space layout randomization

Every process gets its own layout (`Processes.AddressLayout`, chosen in
`CreateAddressSpace` and kept in the space's `Layout`), each part at a
random page of a window of its own, so the parts stay out of each
other's way and each keeps room to grow:

| Part | Where | Entropy |
|---|---|---|
| program image | [1 TiB, 2 TiB) | 28 bits |
| run time allocations (heap chunks, mappings) | first fit upwards from a random page of [16 TiB, 17 TiB) | 28 bits |
| each thread's stack and thread data | first fit from a random page of [48 TiB, 64 TiB), chosen per thread | 32 bits |
| each library | a random page of [126 TiB, 127 TiB), chosen the first time its image section is loaded and kept for every process (see below) | 28 bits |
| main stack top | a random page of the 64 GiB below 0x7FFF_FFFF_F000; the initial stack pointer a random 16 bytes into a page | 24 + 8 bits |

A range that does not fit above its random start is looked for from the
start of its window, so randomization never makes memory run out
sooner. Programs are position independent (`ld -pie`, ET_DYN) and the
loader relocates them like libraries; an ET_EXEC program would still go
to its fixed address. The kernel option `aslr=off` gives every process
the old fixed layout (for debugging: the same addresses in every run).

Libraries are placed as Windows places DLLs: the first load of a library
since its image section was made (a boot, or the file changed) puts it
at a random page of the library window, which its section remembers
(`PreferredStart`); later loads, in any process, put it there again if
that range is free in the process. So a library is at the same address
in every process, and its relocated pages are the same: they are kept
with the section and mapped by later loads instead of relocating again
(see "Relocated copies" below). The program, the heap, the stacks and
the thread data stay random per process. The kernel option
`aslr=process` gives each process random places of its own for its
libraries too (and no relocated copy is ever used for them).

The random numbers come from `Kernel.Random`: ChaCha20 (RFC 8439,
`Kernel.ChaCha20`) with fast key erasure - each block gives the next key
and 32 bytes of output - seeded at boot from RDSEED or RDRAND (RNDRRS or
RNDR on AArch64 with FEAT_RNG), cycle counter jitter, the boot
information and the device tree's `/chosen` `rng-seed` and `kaslr-seed`
(the Raspberry Pi firmware fills them from its hardware generator), with
a fresh hardware number and the counter stirred into every block.
RDRAND is used only where it passed Linux's sanity check on every
processor (eight reads, at least five changes from one to the next;
`Kernel.Arch.ProcessorFixes`, at start-up and after waking), and RDRAND
or RDSEED not where a processor erratum hides it (AMD families 15h and
16h, Zen 2's Cyan Skillfish, Zen 5 with old microcode; see Clock, power
and processors). The
network stack (temporary addresses, stable-privacy secrets, fragment
identifications, TCP initial sequence numbers), `/dev/random` and made-up
virtio MAC addresses use it too. `tools/AslrTest` (`make aslr-test`)
checks ChaCha20 against the RFC's vector and many layouts against their
windows on the host; `aslrtest` (a coretest line) runs a program twice
and checks that its code, its stack, a heap block and a thread's stack
all moved - and a library's too when booted with `aslr=process`
(booted with `aslr=off`, the same command prints "aslrtest: aslr=off,
the addresses are the same").

#### Relocated copies

Relocating a library writes into some of its pages (the GOT, data
pointers, text relocations). Those pages are made by the kernel, not in
the process (`Processes.ImageLoader`, `Processes.RelocatedCopies`):

- When a module is mapped, the loader notes which pages of its image
  its relocations write (`PlanRelocatedPages`) and leaves them out of
  the mapping: their regions get no pages until the module is relocated.
- Relocating starts by resolving every symbol the relocations name, once
  each (`BuildResolutionTable`). The resolutions - each symbol's address
  and size, the TLS placement of its module - with the load bias, the
  module's own TLS placement and the TLS descriptor resolvers are the
  key.
- If the module's image section keeps a relocated copy with that bias
  and key, its pages are mapped (copy on write, like the section's
  built pages) and nothing is relocated. Otherwise the relocations are
  applied into fresh kernel pages - each starting as what the page
  holds before relocation: the file's page, a built page or zeros - the
  pages are mapped, and they are kept as a copy of the section under the
  key (up to `MaximumRelocatedCopies` = 4 per section, the least
  recently used going first). A program is kept only when it is not at a
  random address (it would never be there again).
- A module with copy relocations (a program linked for a fixed address)
  is relocated in the process as before, after the others, so what it
  copies is relocated data.
- Copies go with their section, and a shrinker ("relocated image
  copies") drops them, oldest first, when memory is short; pages a
  process maps stay its.

Two loads with equal keys would write exactly the same bytes, so a copy
is never used where its contents would be wrong; with libraries kept at
their place (above) every process after the first gets libsystem and
the others relocated for nothing, sharing the pages until it writes
them. `CallGetImageCacheStatistics` (208) gives a
`TAbiImageCacheStatistics`: the sections kept, the copies and their
pages, the loads that reused a copy, kept a new one or kept none, the
libraries placed at their section's place, and the copies dropped.
`latelibtest` (a coretest line) runs two children loading
libdynpascal.so and checks that relocated copies were reused and that
both found it at the same address.

Where the program and its libraries went is kept in the process's module
list (`Process^.Modules`, a `TModuleList` of `TLoadedModule`): each
module's file name, its `Base` (the load bias: an address in the process
is the module's link address plus `Base`) and the span of its segments
(`ImageStart`, `ImageEnd`). The debug shell's `modules ID` lists them;
`scripts/symbolize.py` takes them (`--base NAME=HEX`, `--start
NAME=HEX`, or `--modules FILE` with lines of that listing or of a crash
report naming a module and its base) and assumes the fixed layout for
the modules it is not told about.

#### Hardening: crafted programs and racing callers

Nothing in a program or library file is trusted (`Processes.ImageLoader`):
loadable segments must lie in user space (their sizes no larger than an
image may be, so no address computed from them wraps), relocation tables
must be whole 24-byte records (`DT_RELASZ`, `DT_PLTRELSZ`), string
tables are copied with a terminating zero, and every address the file
names must lie in the module's own image `[ImageStart, ImageEnd)`: the
bytes a relocation writes, the TLS initialization image, the
initializer and finalizer arrays, and for a copy relocation the source
in the defining module's image. A needed library is a name, never a
path. Each image region carries the tag of the load that mapped it
(`TUserRegion.LoadTag`), so a load that fails takes back exactly what it
mapped (`ReleaseImageRegions`), and a library that fails to load leaves
no half relocated module behind for the next load to trip over.

The window through which the kernel reads and writes another address
space (`WriteIntoAddressSpace`, `ReadFromAddressSpace`, `WriteIntoImage`,
`WritablePageWindow`) checks on its own, whatever the loader did: user
addresses only, inside a region (no guard, no device memory); reads need
a readable region; writes a writable one - or, for the loader's
`WriteIntoImage`, a program image's read-only pages, relocated in place -
and never a shared file mapping. A write first makes the page the
process's own: a copy on write page, a file's page, an image section's
built page or any page someone else holds a reference to is copied, so
the kernel never writes a page other processes see (a set-user-ID
program's cached pages, say). `MapSharedPage` maps only into a region
that is already there. Fork marks every page of a private region copy
on write in both spaces whatever its protection, and changing a
protection never makes a page others hold writable (it is marked copy
on write instead).

The program's file is opened once (`OpenProgramFile`, for exec and
spawn; `OpenLibraryFile` for `CallLoadLibrary`): the caller's permission
(execute; for a library read and execute; a `noexec` volume refuses
both) and the set-user-ID owner are taken from that open file, and the
loader loads that same file, so a symbolic link swapped in between
cannot get another program run as the first one's owner. A program
needs no read permission: `OpenProgramFile` opens it with
`OpenForExecution`, which makes the file system check execute instead
of read permission (the path's directories still need search), and the
kernel reads it on its own authority, so a program of mode 0711 runs
while its user cannot read it. The open file never reaches the program
(programs cannot pass `OpenForExecution`: their open flags are masked
to the Abi ones). If the new program's user may not read it
(`ImageUnreadable`), it runs with `AT_SECURE` set, so a dynamic linker
ignores `LD_PRELOAD` (which could load code to read it), and the
process is marked (`TProcess.ImageUnreadable`, kept by fork, set anew
by exec): there is no ptrace or core dump, and anything added that
shows a process's memory or image to another program must refuse such
a process. Exec loads
into an address space of its own through a `TLoadTarget` (the space and
its module list), which becomes the process's only at the switch.
Address spaces are reference counted: the process's slot changes only
with `PublishAddressSpace`, under a lock readers of other processes take
too (`ReadPublishedSpaceUsage` for ps and the out-of-memory scores,
`ReferencePublishedSpace` for `CallGetProcessResources`), and the last
reference destroys the space. The auxiliary vector carries the
credentials the program runs with and `AT_SECURE` (set when the real and
effective user or group differ), so mlibc's dynamic linker ignores
`LD_PRELOAD` and `LD_LIBRARY_PATH` in a set-user-ID program.

Fork obeys `RestrictProcessCreation` and the user's process limit like
any start, copies handles even above a limit lowered since, and gives
the child's thread the forking thread's stack (with its overflow
handling), thread data and, in the kernel's thread block, its own id; a
child that cannot start gives its memory and handles back at once. A
thread's handle is reserved before the thread starts, so a full table
refuses the thread rather than leave one running nobody can wait for.
Thread handles never travel through a channel. kill applies stop
signals per process by each one's dispositions, `kill(-1, ...)` reaches
every process the caller may control (never "group 1"), and the lowest
Int64 is no target. Exec keeps pending signals. A section is charged
to its creator's commit limit and counted in its footprint for as long
as it exists. A mapped file is joined under its volume's lock, which a
change of the file holds from its first hook to the end of the write,
so a private user never joins in between; a snapshot reads the pages
each later change touches before it lands.

`loadertest` (two coretest lines) runs the crafted files of
`/usr/lib/loadertest`, written at build time by
`scripts/make-crafted-elves.py`: programs with a segment in kernel
space or wrapping, a relocation into kernel memory, TLS outside the
module, a relocation table of part records; libraries with relocations
into kernel memory, outside the module and into a gap of the module
where the test mapped `/bin/su` (shared and private: the mapped page and
the file must be unchanged), a copy relocation from kernel memory, an
unterminated string table, an initializer array in kernel memory; and a
relocation into a read-only page two processes share, which each must
see with its own value. Good files of the same make show the rest is
well formed. It also checks a forked child's thread id and stack
overflow, a thread refused for lack of a handle, a thread handle not
sent, a section over the commit limit, and a private mapping of a file
rewritten meanwhile. Run as a user (`--unprivileged`) it races spawn
against a link swapped between a set-user-ID copy of `true` and itself,
and checks a lowered limit stays lowered. ctest's `security` group does
the same for the C library: fork and `mprotect`, exec through a swapped
link to the set-user-ID helper `/usr/bin/ctest-suid`, `AT_SECURE` with
`LD_PRELOAD`, `kill(-1, SIGSTOP)`, a handled group `SIGTSTP`, pending
signals across exec, fork's restriction and process limit, and process
details read while another process execs in a loop.

#### Process limits

Every process has a region limit and a handle limit (by default 65536
regions and 16384 handles, at most 1048576 and 65536), inherited by the
processes it starts. `CallSetProcessLimit(Limit, Value)` (131) changes
the caller's (`ProcessLimitRegions`, `ProcessLimitHandles`; lowering is
always allowed, raising is root's alone: a limit a user's process lowered
stays a ceiling for it and what it starts, as a hard limit does). Two more settings
go through it, inherited the same way: `ProcessLimitProcesses` (4), the
most processes the caller's real user may run at once when this process
starts one (default 4096, at most 65536; root's are not counted; one too
many fails with `ErrorWouldBlock`), and `ProcessLimitOomScoreAdjust` (5),
how willingly the process is ended when memory runs out, passed as the
adjustment plus `OomScoreAdjustOffset` (1000) so it is never negative
(see "Memory pressure and running out"). `ProcessLimitRestrictions`
(6) is a sandbox a process puts itself in: flags only ever added,
inherited by what it starts (see "Browser process model", the sandbox).
And `CallGetProcessResources(ProcessId, Address)` (130) reports what a
process holds as a `TAbiProcessResources`: regions, handles and threads
against the limits, the regions' size and its committed, peak and
shared pages (`Processes.LimitCalls`). `ps -o regions,handles` shows the
counts. `limittest` (a coretest line) starts and joins 2000 threads,
ends 200 more from outside while they wait, holds 5000 regions and 3000
handles (pipes, events, sockets) at once, lowers both limits, passes
600 handles to a child, and checks every count comes back to its
baseline.

Run time allocations, reservations and file mappings may be split into
several regions - pieces committed, decommitted or protected apart from
the rest (`Processes.RegionEditing`), all carrying the allocation's
start as their `AllocationBase` so freeing that start frees every piece,
and joined again once alike. See "Virtual memory: reserving, committing,
protecting, mapping files" below.

Device memory is mapped into a process with `CallMapHandle(Handle,
Offset, Length)`: the handle's driver says which physical memory that is
and whether writes may be combined (the I/O function IoFunctionMap), and
the pages go into a region of their own, mapped at once, writable if the
handle was opened for writing. The program unmaps it with
`CallFreeMemory`. The page table entries of device pages carry a
software bit (MappingDevice), so neither unmapping nor destroying the
address space hands them to the page allocator, and the kernel never
reaches them through its physical memory window. Write-combining is the
page attribute table's entry 4, which the kernel sets at start (and
every processor takes on as it starts or wakes).

### Virtual memory: reserving, committing, protecting, mapping files

Programs manage their address space with six calls (160-165,
`Processes.VirtualMemoryCalls`, the work in `Processes.VirtualMemory`; libsystem's
`Sys.Memory`: `ReserveMemory`, `CommitMemory`, `DecommitMemory`,
`ReleaseMemory`, `ProtectMemory`, `QueryMemory`, `AllowDynamicCode`,
`MapFile`):

- **`CallReserveMemory` (Length, Flags)**: address space without memory,
  in the run time allocation area: a region with no access that is not
  committed. Freed whole with `CallFreeMemory`.
- **`CallCommitMemory` (Address, Length, Protection)**: pages of one
  reservation (or allocation) become ordinary on-demand pages with a
  protection (`MemoryRead`, `MemoryReadWrite`, `MemoryReadExecute`,
  `MemoryNoAccess`, any of them with `MemoryGuard`), zero when first
  touched, counted against the commit limit first (all or nothing).
- **`CallDecommitMemory` (Address, Length)**: their pages go, they are
  reserved again.
- **`CallProtectMemory` (Address, Length, Protection)**: committed pages
  of reservations, allocations and file mappings get another protection;
  returns the first page's previous one.
- **`CallQueryMemory` (Address, InformationAddress)**: a
  `TAbiMemoryInformation`: the run of alike pages around the address,
  its allocation's start, state (free, reserved, committed), protection
  and kind (private, image, file mapping, stack, thread data, device,
  section, stack guard).
- **`CallSetMemoryPolicy` (Flags)**: `MemoryPolicyAllowDynamicCode`.

Committing or protecting part of a region splits it where the change
begins and ends and joins alike neighbours again
(`Processes.RegionEditing`, tested on the host by `RegionTreeTest`
against a model of every page). Run time allocations (`CallAllocateMemory`)
are reservations committed whole, so the heap's memory may be decommitted
and protected in parts too. Protection is per region: changing it maps
the pages already there again. A page the program may not touch (no
access, a guard) stays where it is, mapped for the kernel only
(`MappingNoAccess`: no user bit on x86-64, EL1-only with UXN and PXN and
an ASID on AArch64), so making it accessible again finds its contents;
`ValidateUserRange` refuses system call buffers in such pages, as in
reserved ones.

**User W^X.** No user page is writable and executable at once
(`ErrorAccessDenied`), and anonymous memory becomes executable only in a
process that asked for it (`CallSetMemoryPolicy` with
`MemoryPolicyAllowDynamicCode`, for a compiler at run time: write the
code into read-write pages, then protect them read-execute). Program
images, and files mapped executable and read-only (`MapExecutable`), are
code from files and need no permission. The policy is not inherited.

**Guard pages.** `MemoryGuard` makes a one-shot trap: the first touch by
the program raises `ExceptionGuardPage` (the fault resolver takes the
guard off just that page and marks the thread, `GuardPageHit`, for the
exception dispatcher) and the page is an ordinary one from then on. The
runtime raises it as an access violation (runtime error 216,
`EAccessViolation`); an exception filter sees the code.

**Commit charge.** Each address space counts the pages of private memory
it may come to use, touched or not (`RegionChargePages`): committed
allocations and reservation parts, stacks, thread data, writable image
regions and writable private file mappings. It is checked against the
process's commit limit (`CallSetProcessLimit(ProcessLimitCommit,
Pages)`, 0 = none, the default; inherited by children; only root may
raise it or take it away) and added to the system's total
(`Memory.CommitCharge`). For a policy on running out of memory the
kernel API is `CommitChargeOf(Space)` (per process) and
`SystemCommittedPages` (all of them); `CallGetProcessResources` shows
both (`CommitChargePages`, `CommitLimitPages`,
`SystemCommitChargePages`). The out-of-memory policy
(`Processes.MemoryCharges`) gets them through `SetCommitCounters`
(`InitializeVirtualMemory`): a process's commitment beyond its resident
private pages, and the system's total.

**File mappings.** `CallMapHandle(Handle, Offset, Length, Flags)` on a
regular file opened for reading maps it (Length 0: to its end):
read-only shared by default, `MapWritable` for a shared writable mapping
(only through a handle opened for writing, else `ErrorAccessDenied`),
`MapPrivate` for copy on write (writable with `MapWritable`),
`MapExecutable`. `CallMapMemory` (mmap) does the same with the Linux
`MAP_SHARED`/`MAP_PRIVATE` and `PROT_*` values; a shared mapping made
through a writable handle may also be made writable later
(`CallProtectMemory`; the region's `BackingIsWritable`). The pages are a
**mapped file**'s (`Processes.MappedFiles`): it holds the pages of the
file read so far in a two-level table, each read once - `ReadFromFileAt`
through the file system and its block cache - when some process first
touches it. Reading sleeps, so the fault resolver leaves the address
space's spin lock for it (with a reference to the mapped file) and lets
the touch happen again; a fault that may not sleep (a copy at raised
level) fails instead, and `WaitOnAddress` reads the word once before its
spin lock. Every mapping, in every process, maps those same pages, each
with a reference of its own taken under the mapped file's lock
(`AcquireResidentMappedFilePage`); the region holds a reference to the
mapped file. A mapped file keeps an open file of its own
(`DuplicateOpenFileForReading`, and `DuplicateOpenFileForWriting` once a
shared writable mapping is made), so the mapping outlives the program's
handle and the file's name. Unmapping (`CallFreeMemory`, munmap) and the
end of the process give the references back; the last one writes the
dirty pages back and destroys the mapped file, deferred
(`DrainMappedFileReleases`) when it goes under a spin lock or on the
thread reclaiming memory. A node with mapped files counts them
(`TNode.MappedFileCount`).

Page table entries carry flags (`Processes.MappedPageEntries`): *dirty*
(written through a shared writable mapping, not written back yet) and
*preserved* (a snapshot's page, see below). There are two kinds of
mapped file, each found again by later mappings of the same file in a
registry (a spin-locked list, volume and node number):

- **Shared** ones, for shared mappings, always show the file. A shared
  writable mapping maps the pages read-only at first; the first write
  faults, marks the page dirty and maps it writable
  (`MarkMappedFilePageDirty`; the kernel's own writes through the
  physical window do the same). Dirty pages are written back
  (`WriteBackMappedFile`, one at a time per mapped file) through
  `WriteToFileWithinSize`, which never makes the file longer, on
  `CallSyncMemory` (msync; `SyncMemoryWait` also flushes the volume),
  when a writable mapping is unmapped or its process ends
  (`MarkMappedFileWriteBackPending`, then
  `FlushPendingMappedFileWriteBacks`), before a volume is written back
  (`sync`, `AddVolumeSyncHook`), on the block cache's background writer
  once a page has been dirty for 5 s, and when the mapped file goes.
  Before a batch is written, its pages lose write access in every
  mapping (the page protector of `Processes.MappedFileMappings`), so a
  later write marks the page dirty again and is never lost.
- **Private** ones, for copy on write mappings and program images, keep
  what the file held when they were mapped. Before the file changes for
  the first time while they have users, they become **snapshots**
  (`IsStale`: later mappings get a new mapped file), and before each
  change from then on every snapshot reads the pages the change touches
  - only those - and marks them preserved; pages no change touched are
  still read from the file when first needed. Writing a few bytes of a
  large file another program maps privately costs a page, not the file,
  and writing a running program's file does not change the program. A
  snapshot that cannot read a page it must keep (memory ran out) is
  damaged: its missing pages fail. Before a private mapped file is found
  or made, the shared one's dirty pages are written back, so a copy on
  write mapping starts from what shared mappings wrote.

The file system reports changes around the write with the range
(`Processes.MappedFileChanges`): before it (`AddFileChangingHook`, volume
lock held, Offset and Length - `WriteToFile`, `ChangeFileSize` from the
shorter size, truncation on open from 0) for the snapshots, and right
after it with the lock still held (`AddFileWrittenHook`), when the
resident pages of the mapped files that are not snapshots get only the
changed bytes read into them, so what a shared writable mapping wrote
elsewhere in the same page stays; a mapped file's own write-back is not
read back into it. A page read while the file changed is read again
(`ChangeCount`). `read()` of a file with mapped files copies what lies
in their resident pages (the shared one first) instead of going through
the file system (`SetResidentFileReader`, `ReadThroughMappedPages`): it
sees a mapping's writes before they are written back, and a page held
twice - mapped and in the block cache - is read from neither. A mapped
file's page that the block cache holds too is still two copies; what
`read()` reads from mapped pages no longer pulls lines into the cache.

Each mapped file lists the region nodes mapping it, with their address
spaces (`AttachMappedFileMapper` from `AddRegionRecordLocked` and
`SplitRegionLocked`, detached in `FreeRegionNode`; the links are in
`TRegionNode`, whose address never changes). `VisitMappings`
(`Processes.MappedFileMappings`) takes a reference to each live space on
the list (`TryReferenceAddressSpace`) and, holding one space's lock and
the mapped file's at a time, hands every region to a visitor: taking
write access before a write-back, or removing the entries that map
pages being evicted. Fork holds the child's lock as well as the parent's
while it copies, since the child's regions are on those lists already.

**Eviction.** The shrinker "mapped files"
(`Processes.MappedFileEviction`, `Memory.Pressure`) drops clean pages
that can be read again - not dirty, not preserved, not of a damaged
snapshot - from each mapped file's eviction cursor on: gently only those
nobody maps (nothing but the mapped file holds them: a library nobody
runs, pages an image section keeps), hard also mapped ones, whose
mappings are removed first so the next touch reads them again
(`TakeEvictionCandidates`, `UnmapMappedPages`, `DropEvictionCandidate`,
which frees a page only when the mapped file and the shrinker are its
last holders). It never takes a volume lock or writes anything.
`CallTrimMappedFiles` (root) runs it on demand.

**System calls 214-217.** `CallSyncMemory(Address, Length, Flags)`
(msync, `SyncMemoryAsync`/`Invalidate`/`Wait`, the Linux values),
`CallQueryMemoryResidency(Address, Length, Vector)` (mincore: a byte per
page, `PageResidencyResident`, `-Mapped`, `-Dirty`),
`CallGetMappedFileStatistics` (`TAbiMappedFileStatistics`: mapped files,
snapshots, resident and dirty pages, pages written back, evicted,
mappings dropped, snapshot pages read, bytes `read()` copied from mapped
pages) and `CallTrimMappedFiles(PagesWanted, Flags)`
(`TrimMappedPagesToo`); 218-219 are kept. In `Sys.Memory`: `SyncMemory`,
`QueryMemoryResidency`, `GetMappedFileStatistics`, `TrimMappedFiles`.

Tests: the mapped file self test (`Kernel.MappedFileSelfTest`, every
boot, on a memory volume of its own: a dirty page seen by `read()` and
not by the file system until written back, a `write()` into a dirty page
keeping the mapping's bytes, a private mapped file becoming a snapshot
that reads only the written page, eviction dropping clean unmapped pages
but not a preserved one); `filemaptest` (a coretest line: shared
writable mappings only through writable handles, seen at once by other
mappings and `read()`, dirty until msync, written back on unmap and
munmap, `write()` into a dirty page, a snapshot of a 1 MiB file reading
one page, trimming unmapping clean pages that read the same again and
leaving a dirty one); `MappedFileTest` on the host (`make
mapped-file-test`: entry flags, change spans and in-page byte ranges
against a byte model, write-back lengths, mapping overlaps). `maptest`
checks the rest: protection faults are catchable `EAccessViolation`s at
the byte touched, commit and decommit (and the charge), W^X and the
policy (a `ret` written and run), guard pages, a file seen through a
mapping and through `read()`, a `write()` seen through a shared mapping,
two private mappings keeping their writes apart and a private one
keeping the old contents, the commit limit, and that the library pages
it maps are mapped by other processes too (`PagesMappedElsewhere` in
`CallGetProcessResources`: resident file pages with more holders than
the mapped file and this mapping).

The runtime's heap still takes its chunks with `CallAllocateMemory`:
those pages are already provided only when touched, so reserving and
committing would only add system calls. The page heap uses the new calls
(see "Heap checking").

### Threads

A user process has one or more threads (`Processes.UserThread`). Each has
its own kernel stack (system calls and interrupts run on it; the scheduler
points the TSS and the system call entry at it on every switch), its own
user stack (a region with an unmapped guard page below it) and its own
thread data region (`Processes.ThreadStorage`) with the thread control
block and static thread-local storage. The thread pointer, the FS base
(MSR 0xC0000100), is part of each thread's state and is loaded by the
scheduler whenever it switches to a thread with a different one.

`CreateThread` (40) starts a thread at an entry point with one argument
and returns a thread handle; `WaitForThread` (42) waits for its exit
code; `ExitThread` (41) ends the calling thread. The process counts its
active threads, and the thread that brings the count to zero ends the
process: it closes the handles, releases the modules, frees the address
space and wakes the waiters. Exit (or a crash) in any thread instead marks
the process for termination, just as `TerminateProcess` does, so the other
threads end at their next safe point (see "Ending other programs"). Every
exiting thread first switches to the kernel's address space, so the last
one can free the process's while the others are still on their way out.

Every thread has a name (`Name` in its control block, at most 31
characters): a user thread starts with its process's name, and
`CallSetThreadName(ThreadId or CurrentThreadHandle, Name)` (148) renames
a thread of the calling process (an empty name gives back the process's).
The runtime's `SetThreadDebugName` - what `TThread.NameThreadForDebugging`
calls - and `Sys.Threads.SetThreadName` use it. `CallListThreads(ProcessId,
Buffer, Capacity)` (149) describes any process's threads, a
`TAbiThreadDetails` each (id, name, state, priority, last processor,
processor time; `Sys.Threads.ListThreads`). The names show in hang
reports, the debug shell's `threads` command, `ps -L` / `ps -T` (a line
per thread: `pid,lwp,tty,time,comm` with the thread's name and time) and
the task manager's process properties. `threadnametest` (a coretest
line) names threads both ways and reads them back through the kernel
and through `ps -L`.

Plain address waits: `WaitOnAddress` (45) sleeps while a 32-bit word
still holds a given value, comparing it under the same lock that
`WakeAddress` (46) takes, so no wake-up is lost (`Processes.AddressWait`).
The waits are alertable, so a process asked to end is never stuck in
one. The runtime's events and its internal word locks use them.

#### Priority-inheriting user locks

User-mode locks (`Sys.Locks`) and the runtime's critical sections
(`TRTLCriticalSection`, `rtl/fpc/systhrd.inc`) keep their owner in the
lock word, as Linux's priority-inheriting futexes do: 0 when free, else
the owner's thread id (`AddressLockOwnerMask`, 30 bits) with
`AddressLockWaiters` set while threads wait in the kernel. User mode
takes a free lock by compare and exchange of 0 with its id and gives it
up by exchanging its id back to 0; when either fails it calls the kernel
(`Processes.AddressLocks`):

- `CallLockAddress(Address, Timeout)` (293): a free word becomes the
  caller's; a held one gets `AddressLockWaiters`, and the caller waits
  as a waiter of the lock's `TInheritanceLock` (see "Priority
  inheritance"): the owner, found by its id among the process's
  threads, runs at least at the caller's priority, along chains of
  owners too. `ErrorDeadlock` if the caller owns it already;
  `ErrorTimedOut`; `ErrorInterrupted` when alerted (the runtime asks
  again).
- `CallUnlockAddress(Address)` (294): hands the lock to the most
  important waiter - its id written into the word (with
  `AddressLockWaiters` if others remain), made the owner, woken - or
  frees it. A waiter whose wait ended meanwhile but was picked owns it
  all the same.
- A contended lock has a record (`TAddressLock`, keyed by address space
  and address) from its first waiter to its last. `RecordLock` covers
  the records and every change of a word made by the kernel, so the
  waiters and the word agree; it comes before the address space's lock
  (each word exchange, `CompareExchangeInAddressSpace`, takes it
  briefly), the process's thread list lock and the dispatcher lock. A
  word is made ready for writing at passive level before `RecordLock`;
  if its page went meanwhile the call starts over.
- A thread that ends gives its locks to their waiters with
  `AddressLockOwnerDied` set (`ReleaseAddressLocksOfThread`, from
  `LeaveCurrentUserThread`); a word naming a thread no longer in the
  process (one that ended, or a forked child's copy of a lock its
  parent's other thread held) is taken over by the next thread asking,
  and may be given up by a thread that does not own it.

Locks must be released by the thread that took them (every `TLock` user
does). `schedtest` (a coretest line) holds a lock in a thread two
priorities down while a thread one priority down computes on the same
processor: asking for the lock, the main thread gets it at once - the
holder inherits its priority - instead of after the 4 s starvation boost.

### Thread-local storage and initialization

The loader lays out thread-local storage with the static model of x86-64
variant II: the TLS block of the program and of each library loaded with
it sits at a fixed offset below the thread pointer, and the thread pointer
points at a control block whose first word points to itself (`%fs:0`).
Every new thread gets fresh copies of the TLS images. The loader handles
the TLS relocations DTPMOD64, DTPOFF64, TPOFF64 and TPOFF32; a module's
"id" is its offset from the thread pointer, so `__tls_get_addr` in the
System unit is one addition. On AArch64 the layout is variant I instead
(see "The AArch64 port"); the processor's layout and relocation numbers
are in `kernel/processes/<arch>/Processes.Arch.ImageFormat`.

The control block (`ThreadBlock*` in `Abi.SystemCalls`) has the C
library's layout, mlibc's `Tcb`, so that C libraries a Pascal program
loads run on its threads (see "C libraries in Pascal programs"): on
x86-64 256 bytes from the thread pointer up - the self pointer at
`%fs:0`, the user runtime's two words at `%fs:8` (the runtime word,
where libsystem keeps the threadvar block) and `%fs:16` (the dynamic
TLS vector), which are the two words mlibc's dynamic linker keeps for
its own TLS vector (in a Pascal program the dynamic linker is the kernel
with libsystem), the thread id (32 bits) at `%fs:24`, where mlibc's
locks read it, and the stack protector's guard at `%fs:0x28`; on
AArch64 the block ends with the ABI's 16 bytes at the thread pointer
and lies in the 240 bytes below it, the runtime word at -120, the
vector at -112 and the thread id at -104. The kernel fills in the self
pointer and the thread id; the rest starts zero.

The static layout is fixed once the program is loaded, so a library
with a TLS segment opened later with `LoadLibrary` gets **dynamic TLS**:
its module id is `TlsDynamicModuleTag` plus its module handle (a TLS
descriptor on AArch64 gets libsystem's `__tlsdesc_dynamic` and the tag,
the handle and the offset as its argument), and the runtime makes each
thread's block of it the first time the thread touches it
(`rtl/fpc/sysdyntls.inc`), from what `CallGetModuleTls(Handle, Address)`
(150) says: where the image is, the block's size and alignment. Each
thread has one vector of block pointers (in the control block's
`ThreadBlockDynamicVectorOffset` word: `%fs:16` on x86-64, 112 bytes
below the thread pointer on AArch64), entries by module handle; libraries are
never unloaded, so a filled entry stays valid and needs no generation
check, and the AArch64 resolver finds it without a call (only the first
access saves every register and calls Pascal). Vectors and blocks are
`AllocateForThread` allocations, freed when the thread ends.

Initial and local exec accesses (TPOFF relocations) cannot reach such a
block, so the static area ends in a **surplus**: when the program is
loaded, 2048 bytes (`StaticTlsSurplusBytes`, about what glibc keeps) are
added to it and the thread pointer is aligned to at least 64 bytes. A
library loaded late whose TLS must be at a fixed distance from the
thread pointer - marked DF_STATIC_TLS, or with TPOFF relocations of its
own - gets its block in the surplus if it fits (alignment up to the
thread pointer's): its module id is then a static one, like the startup
libraries'. Once the load has succeeded the kernel writes the block's
initial contents (the TLS image, then zeros) into every thread data
region of the process - every thread there is, as the layout of those
regions has not changed since the program was loaded - and threads made
later get the block like any static one. A failed load gives the
surplus it took back. A library that needs the surplus when it is used
up fails to load as before. `latelibtest` loads libstatictls.so (initial
exec TLS, `userland/lib/statictls`, one assembly source per
architecture) after starting threads and checks every thread's block.

Free Pascal 3.2.2 does not use ELF TLS for threadvars: every access calls
`FPC_THREADVAR_RELOCATE` with an offset stored in the variable. Until the
first thread starts they are plain globals; then the runtime's thread
manager (`rtl/fpc/systhrd.inc`) hands out the offsets from the program's
`FPC_THREADVARTABLES` (which covers every unit the program uses, those in
libraries included) and gives each thread a zeroed threadvar block, kept
in the runtime word of its control block. The block is allocated with
`AllocateForThread`, so the kernel frees it when a thread is ended from
outside and never runs the runtime's own ending.

A Free Pascal library loaded with `LoadLibrary` brings units the program
does not have. Compiled from a `library` source with the startup unit
`si_dll` (`rtl/fpc/si_dll.pas`) and linked with `-init
FPC_SHARED_LIB_START -fini FPC_LIB_EXIT`, its DT_INIT hands its own unit
tables to `SysRegisterLibrary` (`rtl/fpc/syslibraries.inc`), which skips
the units the program or a library registered before already has (System,
SysUtils, ... live in libsystem and start once), gives the threadvars of
the rest a block of their own in the dynamic TLS vector (offsets with
`ThreadvarDynamicFlag`, the library's number and the offset in its
block; the loading thread keeps their values, other threads start with
zeros, as in a new thread) and initializes those units; its DT_FINI
finalizes them. The library's own `begin ... end` block is not run.
Its resource string tables (`FPC_RESOURCESTRINGTABLES`, and
`FPC_RESSTRINITTABLES` for constants initialized with resource strings)
go to `SysRegisterLibrary` too: the compiler gives every resource string
its default value, but ObjPas's `SetResourceStrings`,
`SetUnitResourceStrings` and `FinalizeResourceTables` walk only the
table System's `_FPC_ResourceStringTables` points at, the program's. So
System points it at a merged table: the program's tables followed by
those of every library's own units (a unit's table is the same records
whoever lists it, so the units the program has are not listed twice),
and the same for `_FPC_ResStrInitTables`. A translation made after a
library was loaded reaches its strings and the constants made from them
(`latelibtest` checks it with libdynpascal's); one made before does not.
`userland/lib/dynpascal` shows how such a library is built.

Initialization code runs in user mode. The kernel collects the
initializers (DT_INIT, then DT_INIT_ARRAY) of the program and its
libraries, dependencies first, and the finalizers (DT_FINI_ARRAY in
reverse, then DT_FINI) in the opposite order, and passes both lists in the
auxiliary vector (`AuxiliaryInitializers` and friends). The System unit
runs the initializers, then the unit initialization sections listed in
the program's `INITFINAL` table (the compiler orders it by unit
dependencies, across libraries), then the main block; at exit it runs the
exit procedures, the unit finalization sections in reverse (`Sys.Streams`
flushes its buffers in its own) and the finalizers. Symbols stay bound eagerly when the program is loaded; there
is no lazy PLT binding.

A library loaded later is handled the same way, for itself and the
libraries it brings in: the kernel collects their entries (each module's
only once) when `CallLoadLibrary` loads them and keeps them until
`CallTakeModuleInitializers(Handle, Address)` (151) hands them to the
runtime, which calls the initializers before `LoadLibrary` returns
(`Sys.Libraries.LoadLibrary` goes through it too) and keeps the
finalizers to run as an exit procedure - before the program's units are
finalized, newest library first. Loading is serialized by a recursive
lock, as an initializer may load a library itself. `dynlibtest` (a
coretest line) starts threads, then loads `libdyntls.so` (assembly: ELF
TLS through `__tls_get_addr` and TLS descriptors, an initializer and a
finalizer) and `libdynpascal.so` (a Free Pascal library with threadvars
and a unit initialization), and checks every thread's own values, the
initial ones, initializers run once and the finalizers' output.

### System calls

Programs enter the kernel with the `syscall` instruction. The number is in
RAX and the arguments in RDI, RSI, RDX, R10, R8 and R9, as on Linux; the
result comes back in RAX, with errors as negative values (`-ErrorNotFound`,
...). On AArch64 it is `svc #0` with the number in X8, the arguments in
X0-X5 and the result in X0, also as on Linux; every other register is
kept. The numbers, error codes and the records passed to the kernel are in
`shared/Abi.SystemCalls.pas`, which the kernel and `libsystem` both compile.

The entry code switches to the thread's kernel stack, builds a trap frame
and calls `DispatchSystemCall` with interrupts enabled; it returns with
`iretq`. Every user pointer is checked against the user half and the
process's regions before the kernel touches it (`Processes.UserAccess`).

Another thread of the process may free the memory between that check and
the copy, so the kernel touches user memory only through two small leaf
routines (`Kernel.Arch.UserCopy`: a byte copy and a string copy). While a
thread is inside one it is marked (`UserCopyActive`); a page fault on a
user address that the fault resolver cannot satisfy then does not panic:
the exception handler makes the routine return -1 (it continues at
`ArchUserCopyFault` with the stack still at the return address), and the
call fails with `ErrorBadAddress`. Only a fault whose instruction lies
between a routine's start and end label (`UserAccess.s` on both
architectures) is recovered: a fault elsewhere while the mark is set, an
interrupt handler following a bad pointer in the middle of a copy, is
reported as the kernel bug it is. The x86-64 interrupt entry clears
RFLAGS.AC (CLAC) when SMAP is on, so a handler that interrupts a copy
does not run with user memory open; IRETQ gives the copy its flags back.
Drivers and file systems never see user pointers: reads and writes go
through a kernel transfer buffer of up to 16 KiB at a time. With that in
place SMAP (x86-64) or PAN (AArch64) is switched on when the processor has
it, and the copy routines allow user accesses only for their own duration
(STAC/CLAC, clearing PSTATE.PAN), so a stray direct access anywhere else in
the kernel faults at once (see "Kernel memory protection"). A kernel self
test copies to an unmapped user address.

| Area | Calls |
|---|---|
| Files | Open, Close, Read, Write, Seek, SetFileSize, GetHandleInformation, GetHandleKind, ControlHandle (terminal modes and size) |
| Terminals | CreatePseudoTerminal (see "Pseudo-terminals") |
| Paths | GetPathInformation, ReadDirectory, CreateDirectory, Remove, Rename, CreateSymbolicLink, ReadSymbolicLink, CreateHardLink, SetPathAttributes, Get/SetCurrentDirectory, SetRootDirectory |
| Processes | CreateProcess, WaitForProcess (with a timeout), TerminateProcess, Exit, GetProcessId, CreatePipe, DuplicateHandle, Sleep |
| Threads | CreateThread, ExitThread, WaitForThread, GetThreadId, SetThreadPointer, WaitOnAddress, WakeAddress, SetThreadName (148), ListThreads (149), LockAddress (293), UnlockAddress (294) |
| Users and processes (50-69) | ListProcesses, GetCredentials, SetUserIds, SetGroupIds, SetGroups, SetUmask, GetPriority, SetPriority, CreateFifo |
| Job control | StopProcesses, ContinueProcesses, WaitForProcessChange |
| Notifications (91-93) | SelectNotifications, ReceiveNotification, RequestEnd (see "Notifications and requests to end") |
| Semaphores (140-142; 143-147 reserved) | CreateSemaphore, ReleaseSemaphore, GetSemaphoreCount (see "Objects for programs that work together") |
| Named objects and mutexes (200-207) | CreateObjectDirectory, NameObject, OpenNamedObject, ListObjectDirectory, RemoveObjectName, SetObjectSecurity (see "The object namespace"), CreateMutex, ReleaseMutex |
| Memory | AllocateMemory, FreeMemory |
| Virtual memory (160-165) | ReserveMemory, CommitMemory, DecommitMemory, ProtectMemory, QueryMemory, SetMemoryPolicy (see "Virtual memory: reserving, committing, protecting, mapping files") |
| Libraries | LoadLibrary, FindSymbol, GetModuleTls (150), TakeModuleInitializers (151) |
| System | GetTime, GetSystemInformation, ListVolumes, Sync, GetProcessorDescription (128: the processor's maker and model, from CPUID or MIDR_EL1) |
| Watches (94-95) | CreateWatch, ReadWatch (see "Watching for changes") |
| Mounts and file times (172-175) | MountVolume, UnmountVolume (root only), ListMounts, GetFileTimes (see "Mount points") |
| Processor time and memory (96-97) | ListProcessDetails, GetSystemUsage (see "Processor time and memory") |
| Clock, time zone, keyboard (98-103) | SetWallClock, GetTimeZone, SetTimeZone, GetKeyboardSettings, SetKeyboardSettings, DescribeKeyboardLayout (changes root only; see "Time zones" and the keyboard above) |
| Sockets (104-115) | CreateSocket, BindSocket, ListenSocket, AcceptSocket, ConnectSocket, SendSocket, ReceiveSocket, ShutdownSocket, Get/SetSocketOption, GetSocketAddress, WaitForSocket (see "Networking") |
| Network configuration (116-123) | ListNetworkInterfaces, ConfigureNetworkInterface, ChangeRoute, ListRoutes, ListArpEntries, ListSockets, Get/SetDnsServers (changes root only) |
| Hardware data (277) | ReadHardwareData: the kernel log, PCI functions, ACPI and SMBIOS tables, expansion ROMs, Intel's OpRegion, the memory map, the displays (see "Trying drivers on a real PC") |
| Event descriptors (260-269) | CreateEventCounter, CreateTimerDescriptor, SetTimerDescriptor, QueryHandleReadiness, SetSignalDescriptor, CreateEventPoll, ControlEventPoll, WaitEventPoll, CreateWatchGroup, ChangeGroupWatch (eventfd, timerfd, signalfd, epoll, inotify: see "Event descriptors (260-269)") |

Programs of the system's own runtime do not fork: `CreateProcess`
starts a program directly, with an argument list, an environment, a
working directory, the three handles that become the new program's
standard input, output and error, and its group (the caller's, a new
one, one to join, or a new one in the foreground of its terminal:
`GroupNewInForeground`). For C programs there are fork, exec and
waitpid too (the POSIX block, 180-199: see "C library and toolchain").

**Scripts as programs** (`Processes.InterpreterScripts`): both
`CreateProcess` and exec run a file whose first line is `#!INTERPRETER
[ARGUMENT]` as INTERPRETER, as Linux and the BSDs do (shell scripts,
`curl-config`, git's hooks and its shell helpers). The line ends at the
first line feed and must fit in 256 bytes (Linux's buffer); blanks
before the path and around the argument are left out, and the rest of
the line after the path is one argument. The interpreter gets its path
as written, the argument if any, the script's absolute path and the
caller's arguments after the first. An interpreter may be a script
itself, four deep (a fifth is `ErrorTooManyLinks`, ELOOP): the arguments
are then the innermost line's path and argument, the next one's, ...,
the script's path. After `OpenProgramFile` has checked the script
(execute permission, `noexec`), `FollowInterpreterScripts` reads its
first line, closes it and opens the interpreter the same way from the
credentials the caller would have before any set-user-ID change (a
script's set-user-ID bits do nothing; the interpreter's own do), so the
loader only ever sees an ELF file; `ApplyInterpreterChain` builds the
new argument list. The process (its name, `AT_EXECFN`, `$ORIGIN`) is
the interpreter's. A line without an interpreter is `ErrorBadExecutable`
(ENOEXEC), a missing interpreter `ErrorNotFound`. ctest's "interpreter
scripts" group checks exec and `posix_spawn` of a script, a script run
by a script, a shell script and the three refusals; coretest runs a
script from the shell.

### Controlling threads

A thread can suspend, resume and end other threads of its process and
set their priorities (`Processes.ThreadControl`; `CallSuspendThread`,
`CallResumeThread`, `CallTerminateThread`, `CallSetThreadPriority`,
`CallGetThreadPriority`). As with stopping or ending a process, a request
only marks the thread and alerts it; the thread acts at its next safe
point - a system call or interrupt returning to user mode: a suspended
thread waits until it is resumed as often as it was suspended (a system
call it was waiting in runs again), a thread asked to end exits as if it
had called `CallExitThread`. A busy loop is caught by the clock interrupt.
A thread's priority is its process's (from the nice value) plus an offset
of -15 .. 15, kept when the nice value changes; only root may raise a
thread above its process. The runtime's `SuspendThread`, `ResumeThread`,
`KillThread`, `ThreadSetPriority` and `ThreadGetPriority` use these calls.

### Processor time and memory

What a task manager, `ps` and `top` show comes from the kernel's own
accounting, read with two calls.

- **Processor time.** Each thread's run time is charged at every switch
  (`Kernel.ProcessorTime`, see "Scheduling"): exact to the clock rather
  than to a 10 ms tick, so a thread that runs in short bursts between
  ticks is charged what it ran. The clock tick only samples where it
  finds the thread (`UserTicks`, `KernelTicks`), and the exact time is
  divided in that proportion (`SplitRunTime`), so user and kernel time
  always add up to the total. A process's time is its threads' plus
  that of the threads that ended (`EndedThreadTimes`, added under its
  thread list lock as each one is reaped, so nothing is counted twice or
  lost; `GetProcessTimes`). Each processor's busy and idle time (its
  idle thread's) is charged at the same switches; they add up to the
  time it has run.
- **A process's memory** (`Processes.AddressSpace`): the pages it has
  mapped (resident, `CommittedPages`), the ones among them shared -
  program and library pages mapped from an image section until written
  to (copy on write gives the process its own), and section pages -
  (`SharedPages`), and the most it ever had (`PeakCommittedPages`);
  private is resident less shared. The size of what it may touch is the
  sum of its regions, the stack guards left out.
- **The system's memory** (`Memory.PhysicalPages`): the page allocator
  counts the pages of each use as they change hands (`TPageUsage`: a
  process's own pages, program images, sections, the block cache, the
  kernel heap, kernel stacks, page tables, the kernel image, the
  loader's data and the page database, drivers' buffers), so the figures
  add up to the RAM there is.
- **`ListProcessDetails` (96)**: (Buffer, Capacity) fills up to Capacity
  `TAbiProcessDetails` - ids, users, state (running, waiting, stopped,
  ending), threads, handles, nice and priority, start time (wall clock
  and uptime), processor time (total, user, kernel), memory (virtual,
  resident, shared, private, peak), name, controlling terminal and
  command line (the arguments it was started with, which the kernel now
  keeps, joined by spaces) - and returns how many processes there are,
  so a caller with too little room asks again (`Sys.ProcessList` does,
  keeping its buffer for the next snapshot). The list is taken under
  the registry lock, each record copied straight to the caller. Anyone
  may list every process, as with `ps` on Unix; another user's command
  line is shown only to root (`ProcessDetailsCommandLineHidden`), since
  arguments may carry what a user typed. The old `ListProcesses` (50)
  stays, its time now from the same accounting.
- **`GetSystemUsage` (97)**: a `TAbiSystemUsage` - the uptime, every
  processor's busy and idle time and whether it runs, the number of
  processes and threads (the kernel's too), context switches, and the
  memory by use (`Processes.SystemUsage`).

`Sys.ProcessList` (snapshots, a process's share of the processors
between two of them) and `Sys.SystemUsage` (a processor's busy share
between two samples, the memory in use) wrap them. `ps` shows %CPU (the
processor time over the time since the process started, 100 for one
processor kept busy), `rss`, `vsz`, `time`, the real `tty` and the
command line (`args`; another user's shows as `[name]`); `top` the
busiest processes since its last look, again every few seconds (`-b`
batch, `-d` delay, `-n` count). `sysinfo` shows the system at a glance
beside a logo (units in `userland/commands/sysinfo`: `SystemInfo.Facts` gathers,
`SystemInfo.Logo` holds the ASCII logo): user and machine, system, the
machine's model as "Host" (`CallGetMachineModel`, kernel
`Drivers.MachineModel`: the device tree's root `model`, "Raspberry Pi 5
Model B Rev 1.0", else the Raspberry Pi firmware's board revision through
the VideoCore mailbox, else nothing: left out on PCs until SMBIOS is
read), the host name, kernel, uptime, the programs in /bin, the shell, each display (only if
the display server already runs: `ConnectToDisplay(False)` tries once
rather than waiting for one), the terminal, the processor's model
(`Sys.Processor`, from CPUID: the processor tells every program), the
memory and processes from `GetSystemUsage`, each volume's use and the
time zone; then the sixteen colours as blocks (the text console now
takes bright backgrounds, 100-107, as well). Colours only on a terminal
and without `NO_COLOR` (`-c` forces them, `-C` turns them off); `-l`
leaves out the logo. `usagetest`,
run by coretest, checks that a busy loop is charged about the time it
ran (at most the wall time, at least 40% of it, most of it user time,
the processors' busy time growing with it), that a sleeping program is
charged next to nothing, that ended threads leave their time in the
process and the thread count follows them, that memory taken from the
kernel and touched shows as resident and private and goes when freed
(the peak staying), that each processor's busy and idle time add up to
its run time and the memory figures to the RAM, and that a list given
room for one says how many there are; coretest also checks `ps`'s new
columns (a `burn` busy loop above 10% CPU with its 8 MiB resident) and
who sees whose command line. `burn` (threads spinning, memory taken
and touched, `-i` to ignore requests to end) is the busy program the
tests use.

### Memory pressure and running out

**Watermarks.** The page allocator (`Memory.PhysicalPages`) has a low
and a critical watermark of free pages: 1/64 of RAM (at least 1 MiB, at
most 64 MiB) and half of that. When an allocation leaves fewer free
pages than the low one, or fails, it calls back once (until the pressure
is acknowledged); every failed allocation is counted
(`FailedPageAllocationCount`).

**Shrinkers.** Caches register a shrinker with `Memory.Pressure`: the
heap check quarantine (with `heapchecks`) and the block cache. The
allocator's callback only queues a deferred call, which wakes the
`MemoryPressure` system thread: it asks the shrinkers (gently, or hard
below the critical watermark: dirty data written back first) until free
memory is half the low watermark above it, and also looks once a second
(and when commitments come close to the commit limit: commit pressure,
below). A caller that needs a page now and may wait reclaims itself
(`ReclaimMemory`): a kernel heap allocation that failed at passive level
with interrupts on reclaims and tries once more before returning nil
(kernel allocations fail cleanly, they never end a process), and so does
a user page fault, and creating a section (its pages were charged).

**The reserve** (`Memory.Reserves`). Below the critical watermark the
free pages are a reserve, claimed by need (`TPageClaim`): a page of a
mapped file or a page nobody committed, for an ordinary program, is
refused at the watermark (counted as a failed allocation and in
`ReserveRefusalCount`; the fault then reclaims, and ends a process if
that finds nothing); a page an ordinary program committed - one of a
charged region, `AllocateCommittedPhysicalPage`, or of a section - goes
down to half the watermark, because the commit limit granted it and left
the watermark for it; an essential process (Interactive or System
class, the initial program: `Processes.PriorityClassCalls`) goes down to
a quarter, and the kernel's own allocations to the last page. Only
strict accounting at no more than 100% (`commitlimit=PERCENT`) backs
what it promises: under the default overcommitment, `commitlimit=off`
or a strict limit above 100%, committed pages are claimed like any
other. The allocator asks the process manager's
query (`SetReserveAccessQuery`) only near the watermark. So the display
server still draws, the desktop still closes windows and the task
manager still opens while a program has taken everything else, the
kernel's heap (channel messages, sockets) does not fail first - and a
page whose commitment was granted is not refused while the caches or
the reserve can back it under strict accounting. (Before, committed
pages were held to the watermark like file pages: under a commit limit
a program could be granted memory and then find no page when it touched
it.)

**The thrash guard** (`Memory.ThrashGuard`). With no swap, the only
memory the shrinkers can take from running programs is their mapped
pages (code and libraries), read again on the next touch. Taken without
bound, a program that keeps asking turns the system into a disk reader
- every program faulting its code back in turn after turn - and is ended
only once nothing at all is left. Hard eviction of mapped pages
(`Processes.MappedFileEviction`) now draws from a token bucket of 1/64
of RAM a second (at least 256 pages, holding a second's worth); once it
is empty the shrinker gives nothing more, the faulting program finds no
page and the policy below ends a process within a second. Pages nobody
maps are never limited. `TAbiMemoryPressure.ThrashGuardRefusals` counts
what it kept.

**The commit limit** (`Memory.CommitCharge`). A commitment is charged
to the process (`ProcessLimitCommit`), its job if it is in one, and the
system, and fails with `ErrorOutOfMemory` if any of them would go over
its limit: a program's allocation fails cleanly (C programs get null
from `malloc` with `ENOMEM`, see "The C toolchain") instead of the
system degrading when it touches what it was promised.

*The backable pages.* With no paging file the only place a committed
page can come from is RAM, and only what of it can really be given to
processes: all of RAM less what the kernel holds for itself (its image,
heap, stacks, page tables, page database, drivers' buffers; freed pages
held back by `heapchecks` count as free), less what the caches keep
however short memory is - the block cache's minimum and the file pages
running programs map (`RegisterKeptPagesQuery`: `Io.BlockCache`, and
`Processes.MappedFileEviction` with `MappedFilePageCount`, the file
pages held by a mapping besides their file) - less the critical
watermark. Everything else the caches hold counts as available: it is
given back when promised pages are touched. Leaving out the mapped
pages is what keeps a runaway from thrashing the system: promising them
would mean taking every program's code away when the promise was
touched, the thrash guard only limiting how fast. The memory pressure
thread recomputes the figures each second.

*The policy* (`TCommitPolicy`, `ComputeSystemCommitLimits` in
`Memory.Reserves`; the kernel option `commitlimit`, logged at boot as
"commit policy: ..."). NT charges commit against RAM plus the paging
file and backs every commitment; Linux overcommits by heuristics and
ends a process when promises are touched that cannot be met. Strict
backing was the default here first, and it refused ported Unix programs
while most of the memory was free: they map far more than they touch
(allocators' arenas, thread stacks, buffers sized for the worst case) -
Mesa's softpipe in `gltest` was refused at 437 MiB committed of a 451
MiB limit with 227 MiB of it never touched and 235 MiB free, and mlibc
then panicked inside `malloc`. So:

- **by default** (no option, or `commitlimit=overcommit`): heuristic
  overcommitment, as on Linux (`vm.overcommit_memory=0`). Only what can
  never be satisfied is refused: one commitment larger than the
  backable pages (`TAbiMemoryPressure.LargestCommitPages`; Linux's
  heuristic likewise refuses a single request beyond RAM plus swap),
  and a total beyond `OvercommitCeilingPercent` (400%) of them - four
  times is generous for untouched reservations and still stops a
  runaway that commits without end. A page touched when none is left
  is refused at the reserve's watermark like any ordinary page; the
  fault reclaims, then the out-of-memory policy ends a process (below:
  never with a kernel panic, never an essential process while another
  may go). Commit pressure (below) is measured against the ceiling and
  shrinks nothing ahead of time;
- **`commitlimit=PERCENT`**: strict accounting against PERCENT of the
  backable pages (10 to 10000). At 100 every commitment is backed - so,
  however much is committed, every committed page can be had by
  dropping clean cache down to its minimum, above the critical
  watermark, the committed page claim (above) covering what the
  accounting cannot see (stack growth beyond the charge, page tables):
  a committed page never faults for want of memory. Above 100 more is
  promised than RAM backs, and the out-of-memory policy settles it;
- **`commitlimit=off`**: no system limit.

The last 1/32 of the system's limit is only for essential processes
(`TAddressSpace.MayUseCommitReserve`). A process's and a job's own
limits are strict under every policy: they are caps someone chose (the
browser's content-process job, `ProcessLimitCommit`) and count what was
promised, touched or not, so a runaway page is refused at its cap
before it can take the system's memory - overcommitment only loosens
what the system as a whole may promise. What is
charged: committed allocations and reservation parts, thread data,
sections, writable images and private writable file mappings (the
copies they may need), and only the first 64 KiB of a stack
(`StackChargeBytes`), as committed stack is elsewhere: stacks are
reserved large (1 MiB a thread, 8 MiB the main one) and mostly never
touched, and charging them whole would refuse threads long before
memory is short; what a stack grows into beyond that is resident memory
the policy below weighs. Reservations are not charged until committed.
`TAbiMemoryPressure` reports the policy (`CommitPolicy`,
`AbiCommitPolicy*`), the limit, the largest single commitment and the
commitments refused (`CallGetMemoryPressure`; `free` prints them); the
pressure thread logs refusals with the figures ("commit limit refused N
commitments (the last of ..., one may be up to ...): ... committed (...
not touched) of ...; ... free, ... kernel, ... kept by caches").

*Commit pressure* (`Memory.CommitPressure`). When the room left under
the limit (for ordinary programs) falls below the low watermark, memory
is short as surely as when free pages are: the charge wakes the
pressure thread, which counts a pressure event when commit pressure
begins. Under strict accounting the limit counts the caches as
available, so the promises not touched yet (`OutstandingCommitPages`:
commitments less the processes' resident private and section pages)
may need the caches' pages, and the thread also shrinks the caches
gently until the outstanding promises and the low watermark are free
(`CommitReclaimTarget`); overcommitted promises are not expected to be
touched all, so they shrink nothing ahead of time and the free pages'
own pressure looks after the caches;
`TAbiMemoryPressure.Level` is the higher of the free pages' level and
the commitments' (critical with less than the critical watermark of
room). A program watching it (`memorytest hog --until-pressure`, a
browser dropping caches) stops asking before its commitments are
refused, and the caches shrink under commit pressure, not only when
free pages run short.

**Jobs** (`Processes.Jobs`, `Processes.JobCalls`, libsystem's
`Sys.Jobs`). A job (`CallCreateJob` 271, a handle of `HandleKindJob`)
groups processes whose commitments are charged together against one
limit (`CallSetJobLimit` 273 with `JobLimitCommit`); a process joins one
for good (`CallAssignProcessToJob` 272, a process handle or
`CurrentProcessHandle`; another user's needs root), its present charge
and its sections' moving into the job's pool (a `TCommitPool`, the
job's first field), and what it starts or forks is in the job from the
start. Each member and each of its address spaces references the job,
whose pool gets back what a space had when the space goes.
`CallGetJobInformation` (274) gives a `TAbiJobInformation`: the
processes in it now and ever, its charge, peak, limit and refusals. The
browser puts its content processes in one (see "Browser process
model").

**Running out** (`Processes.OutOfMemory`). A user page fault that found
no page even after reclaiming chooses a process to end
(`Processes.OutOfMemoryScores`): its score is its share of memory in
thousandths - its footprint: resident pages, the sections it made and
the pages committed to it that are not resident yet
(`Processes.MemoryCharges`; the virtual memory calls feed commitments in
through `SetCommitCounters`: its commit charge less its private resident
pages) - plus its adjustment (-1000 to 1000). So a process that
committed much and touched little is weighed by what it may come to
use. `CallGetProcessMemoryCharge` (209) gives any process's
`TAbiProcessMemoryCharge`: resident and shared pages, commit charge,
committed but not resident, sections, footprint, its score now
(`ProcessMemoryNotEligible` if it would not be chosen) and adjustment;
`memorytest charge` (a coretest line) commits 32 MiB, checks they count
as committed but not resident and raise the footprint, touches half and
checks it moved to resident, and reads a hog's charge. The highest score goes,
on equal scores the larger. Never chosen unless it is the culprit (the
process whose fault failed): the initial program (the service manager),
a process with the adjustment -1000 (the display server and the session
manager set it on themselves; lowering below 0 is root's), one in the
System class, and one already being ended; the culprit goes if nobody
else may. A process's kind moves its adjustment (`OomKindAdjust`): a
sandboxed one (a renderer) +150, one in the Idle or Background class
+150, one in the Interactive class (the desktop, the task manager) -300
- so a runaway page's renderer goes before the browser, and the browser
before the desktop. The chosen process is ended with exit
status 137 (`ExitStatusOutOfMemory`), with a kernel log line ("Out of
memory: ended NAME (PID), SIZE resident and committed, ...") and a
`NotificationProcessEndedForMemory` (Value: its id) to every process
that selected `NotifyProcessEndedForMemory`. If it is the culprit, its
failing allocation ends it right there; any other faulting thread waits
for it to end and its memory to come back, then tries again. While one
chosen process is still ending (up to 5 s), no second one is chosen. The
pressure thread calls the same policy (without a culprit) when memory
stays critical while allocations keep failing. A fault taken by the
kernel itself while copying for a system call fails instead (locks may
be held).

**Reports.** `CallGetMemoryPressure` (170) gives a `TAbiMemoryPressure`:
the pages, free pages, watermarks, level, how often memory was short,
the reclaim calls and pages they freed, failed allocations, the pages
committed, and the processes ended (the last one's id and name). `free`
shows the memory (total, used, free, cache, available), the cache and
the pressure; the kernel shell's `mem` and `cache` the watermarks and
counts. `memorytest cache` (a coretest line) reads /bin until the cache
has grown, then has a hog take memory until it is short (of free pages
or of room under the commit limit) while reading on: the hog must end
with 0, memory be found short, the caches give memory back, every read
work and nobody be ended. The hog keeps 256 KiB back and frees it when
the commit limit refuses it, so its last lines can still be printed
(once a program is refused, any allocation of it may be). `scripts/test-memory-pressure.sh` (in `make test`) boots a
256 MiB guest with `memorytest` as the first program: a hog without end
must be ended with 137 while a bystander and the system live on, and a
small process with the adjustment 1000 must be ended before a hog;
then the discards above (booted with the default commit policy: the
hogs touch what they commit and run out of pages long before the
overcommit ceiling, so the out-of-memory policy, not the commit limit,
stops them).
`scripts/test-responsiveness.sh` (in `make test`, also `make
responsiveness-test`) boots a 512 MiB guest with four processors and
`responsivetest` as the first program: the priority class rules; the
lateness of a 10 ms sleep loop alone, beside `burn -t 16` in the Normal
class (fair share) and the Interactive class, and beside a memory hog
without end, which must be refused (status 0 or 203) or ended (137 -
under the default overcommitment the out-of-memory policy ends it); the
commit limits the policy reports (overcommitting: one commitment
bounded below the RAM, all together above it; strict: below the RAM),
and a commitment larger than the RAM refused at once; afterwards a
program must still start, 32 MiB be
taken and free memory come back; and a hog in a job limited to 48 MiB
beyond the test's own charge must be refused at that limit. The rules
themselves are checked on the host by `tools/ResponsivenessPolicyTest`
(`make responsiveness-policy-test`, with a simulation of an 8-thread
busy process beside a single-thread one, and one of the commit policy,
`tools/ResponsivenessPolicyTest/CommitSimulation.pas`: a hog stopping
when memory is short on a 512 MiB machine and on a 1 GiB one with many
untouched promises - memory found short, the caches giving back, no
committed page refused; a runaway refused by the limit, after which
every promise is touched without taking the programs' code, the reserve
is still there and an essential process still gets memory; no limit
at all; and overcommitment: the `gltest` case - a ported program
refused by strict accounting with a third of the memory free, granted
in full when overcommitting with no page refused and no cache shrunk; a
runaway that touches what it commits stopped at the reserve's
watermark, the programs' code, the block cache's minimum and an
essential process's pages intact, memory back once it is ended; one
that only commits refused at the ceiling, one commitment larger than
RAM at once) and `tools/CachePolicyTest`.

### Processor exceptions

A processor exception in user mode that the kernel does not resolve
itself (demand paging and copy on write are resolved) is passed to the
program, as Windows does with its user mode exception dispatcher. The
runtime registers a dispatcher at startup (`CallSetExceptionDispatcher`).
The kernel (`Processes.UserExceptions`) writes a `TAbiExceptionRecord` -
the exception code (access violation, integer divide, invalid
instruction, x87 or SIMD floating point, alignment, ...), the faulting
instruction and address, the access kind, and every register - onto the
thread's stack below the red zone, and lets the thread continue in the
dispatcher with RDI pointing at the record, as if the faulting
instruction had called it. System's `SysDispatchException` reports with
`CallExceptionDispatched`, maps the exception to Free Pascal's runtime
error (216 access violation, 200 integer division, 208 float division,
205/206/207 float overflow, underflow and invalid operation, ...), resets
the floating point unit for floating point exceptions, and raises the
runtime error: with SysUtils an exception try/except can catch
(`EAccessViolation`, `EDivByZero`, `EZeroDivide`, ...), without it the
program ends with "Runtime error 216" and that status. TThread catches an
exception escaping a thread (`FatalException`).

A **stack overflow** is caught the same way. The bottom of every stack
(64 KiB, a quarter of small stacks) is a reserve the page fault resolver
does not provide on demand. Touching it opens the reserve (the region's
`ReserveInUse`) and passes `ExceptionStackOverflow`, runtime error 202,
`EStackOverflow`: the record and the runtime's handling fit in the
reserve, and try/except blocks further up catch it. When the kernel is
the first to touch the reserve - copying a system call's data into a
buffer on the stack - it opens the reserve, lets the call complete and
raises the overflow as the call returns, with the call's result in the
record's context. Only the thread's own stack reserve is opened this
way. A frame larger than the reserve (Free Pascal emits no stack probes)
can jump past it, so its first touch lands below the stack region; a
fault there - in the stack's guard (or in no region), at or above the
stack pointer less the red zone - is taken for a stack overflow
too. The reserve is opened and the record goes at its top, as the stack
pointer is outside the stack; a system call writing into such a frame
fails (there is no memory) and raises the overflow as it returns. So
that such a frame never reaches other memory, every stack - the main
thread's and each thread's - has a 256 MiB guard below it: address
space recorded as a region of kind `RegionKindStackGuard`, so nothing is
ever placed there, but never mapped, never valid for the kernel's
accesses to user memory and free of cost. A thread's guard goes with its
stack. Once the thread's
stack pointer is 64 KiB above the reserve again - checked at every system
call, interrupt return and exception - its pages are given back and it is
armed for the next overflow.

**Continuing**: `CallContinue` (like NtContinue) loads a complete
register context - validated to lead back into user memory; of RFLAGS
only the arithmetic and direction flags are taken - and returns to user
mode there, through the system call's `iretq`. The runtime offers an
exception filter (`ExceptionFilter`, typed in `Sys.Exceptions`): it sees
every exception record before it becomes a runtime error, and if it
returns True the thread continues at the record's context, which the
filter may have changed (skip the instruction, fix a register).

The kernel ends the process instead (status 139, logged) when no
dispatcher is registered, when the record does not fit on the stack (an
overflow while the reserve is still open, which the log names) or when a
thread raises an exception again before its dispatcher reported - the
dispatcher itself failed. CR0.NE and CR4.OSXMMEXCPT are set, so unmasked x87 and SSE
exceptions arrive as #MF and #XM; Free Pascal leaves invalid operation,
division by zero and overflow unmasked. (QEMU's emulator does not raise
SIMD floating point exceptions; under KVM they arrive.)
