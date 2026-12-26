# Diagnostics

<!-- summary: Heap checking, library fuzzing, logging, back traces and crash reports, hangs, network diagnostics, kernel debug shell -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Heap checking

Freed memory that keeps its old contents hides bugs: an object used after
it was freed goes on working until its memory is reused, often far from the
cause, and a test that repeats the same steps in another program may pass
by luck. Heap checking (in the spirit of the Windows debug heap, glibc's
`MALLOC_PERTURB_`, Linux's `slub_debug` and `init_on_free`, macOS's
`MallocScribble` and OpenBSD's junking and delayed reuse) makes such bugs
show where they happen, in the kernel heap and in every program's heap.
`make test` boots every test machine with it.

**Switching it on.** The kernel option `heapchecks` (or `heapchecks=all`)
turns on everything, `heapchecks=fill` only the fill patterns, guards and
double free detection (no quarantine), `heapchecks=off` nothing. The kernel
heap reads it before its first allocation. User programs take the
environment variable `HEAP_CHECKS` (same values; `1` also means all) and,
when it is not set, the kernel option - the environment does not reach
every program (login starts sessions with a fresh environment), the option
does. So one option checks the kernel and every program, and
`HEAP_CHECKS=off program` (or `HEAP_CHECKS=all program` on a system booted
without the option) changes it for one program. The level is decided before
anything is allocated (right after `InitHeap` in System's initialization,
reading the environment in place and the options into a stack buffer), so
every block of a program carries the checking header, and no block from
before the checks can be taken for a bad one.

**The page heap** (`HEAP_CHECKS=pages`, user programs only, from the
environment only: `rtl/fpc/syspageheap.inc`) puts every block on pages
of its own: a reservation (`CallReserveMemory`) of the pages for a
16-byte header and the block, committed read-write, and one more page
left reserved after them. The block ends where its last page does (after
rounding to the heap's 16-byte alignment; those few bytes hold `$FD` and
are checked when the block is freed), so a read or write past the end
touches the reserved page and faults at once, at the instruction that
did it and the byte it touched: `EAccessViolation` with the program's
own back trace, not a report much later. A freed block's pages are
decommitted at once, so a use after free faults the same way, and its
reservation waits among the 1024 most recently freed before it is
released, so its addresses are not reused soon. A double free or a stray
pointer finds no committed header (`CallQueryMemory`) and is reported
like the checking heap's mistakes. `ReAllocMem` always moves. Every
block costs two pages of address space, a page of memory and a few
system calls: it is for finding a bug. `heaptest --pages` and
`--overrun-page` check it (coretest).

**Patterns** (the same in the kernel and in user mode; each repeated over
eight bytes is a non-canonical address, so a pointer read from such memory
faults when it is followed):

| Byte  | Where | Catches |
|-------|-------|---------|
| `$A5` | new blocks (`GetMem`, `New`, the part `ReAllocMem` adds, `AllocateKernelMemory`) | reads of memory that was never set |
| `$DF` | freed blocks | use after free: a method call through a freed object reads the method table `$DFDFDFDFDFDFDFDF` and faults at once |
| `$FD` | the guard after the requested bytes | writes past the end, found when the block is freed |

`AllocMem`, `AllocateZeroedMemory` and `AllocateZeroedKernelMemory` still
return zeroed memory, `ReAllocMem` keeps the contents, and objects still
start with zeroed fields (`InitInstance`).

**Quarantine.** Freed blocks wait in a first in, first out queue before
their memory can be reused, so a stale pointer keeps finding `$DF` for a
while, and a write through it is found when the block leaves the queue: its
fill is checked, and a changed byte stops the program (or the system) with
the block, its size, the offset of the first changed byte, what it holds,
and where the block was freed. Freeing a block that is in the quarantine is
a double free. Sizes: the kernel keeps up to 1024 small blocks or 512 KiB
(`Memory.KernelHeapChecks`), a program up to 1024 blocks or 512 KiB
(`rtl/fpc/sysheapquarantine.inc`); blocks over 64 KiB in user mode are
filled and freed at once rather than pushing out everything else.

**heaptrc** (`rtl/fpc/heaptrc.pp`, `-gh`) is the system's own: Free
Pascal's must be the first memory manager, and libsystem's heap is in
use before any program unit starts. It sits in front of the memory
manager, keeps a table of the blocks allocated after it started (never
touching others), and at exit prints heaptrc's summary with a call
trace for each block not freed. It is staged as a unit a program links
in, outside libsystem.so. Damaged and doubly freed memory stays
`HEAP_CHECKS`' job.

**User mode** (`rtl/fpc/sysheapcheck.inc` and the include files named in
`system.pp`): a memory manager in front of Free Pascal's heap. Every block
gets a 16-byte header (a state - allocated, quarantined, given back - and
the size asked for) and at least 8 guard bytes. `FreeMem`, `ReAllocMem` and
`MemSize` check the header: a freed block or a pointer that is not a heap
block is reported (with where it was freed before, if it is still in the
quarantine). `MemSize` returns the size asked for. `ReAllocMem` grows a
block in place while it fits and otherwise moves it (keeping room to grow,
so growing step by step stays cheap) - so a pointer kept into the old block
finds the free fill too. The quarantine has its own lock (the word lock of
`systhrd.inc`) and is never held while the heap's lock is taken; blocks
leaving it are checked and freed outside it. A failed check writes a report
to standard error and, when that is not the console, to the console (which
is the kernel log on the serial line), and ends the process at once with
exit status 204 (Free Pascal's "invalid pointer operation"); exit
procedures and finalizers do not run on a damaged heap:

```
heap check in /bin/heaptest (process 3070): memory was written after it was freed
  block:     $0000100000002050, 136 bytes
  offset:    10 holds $00 instead of $DF
  freed at: $00007F00001B425A $0000000000402A92 $0000000000402B79 ...
  found at: $00007F00001C0C73 ...
```

The code addresses come from the frame chain, which user code keeps for
this (`-OoNOSTACKFRAME` in `userland.mk`; it also gives the backtrace after
a runtime error). Program addresses can be looked up with
`addr2line -f -e build/amd64/user/bin/PROGRAM`; library addresses
(`$00007F...`) are relative to the library's load address (libraries are
placed one after another from `$00007F0000000000` in load order, libsystem
first).

A use after free usually needs no report: the program faults at once. The
processor raises a general protection fault, not a page fault, for a
non-canonical address, so the kernel looks at the faulting instruction
(`Kernel.Arch.PrivilegedInstructions`): only a privileged instruction is
reported as one (runtime error 218); anything else is an access violation
(runtime error 216, `EAccessViolation`), like any other bad pointer.

**Kernel** (`Memory.HeapChecks` for the setting, patterns and reports,
`Memory.KernelHeapChecks` for the checks of the kernel heap,
`Memory.HeapQuarantine` for the queue):

- Small blocks (up to 2 KiB) get the full treatment. The header's
  `RequestedBytes` marks where the guard starts. A free block always holds
  `$DF`: pages carved into blocks are filled, freed blocks are filled, and a
  block is checked again when it is handed out, so even a write long after
  the block left the quarantine is found at the next allocation. The
  header's magic tells allocated, quarantined and free blocks apart; freeing
  a quarantined or free block is a double free.
- Large blocks (their own mapped pages) are filled with `$A5` when
  allocated. Their pages are unmapped when they are freed, so a stale
  pointer faults; with the quarantine their address range waits too (up to
  256 ranges, 4 GiB of the 1 TiB dynamic region), so nothing is mapped there
  again soon. They have no guard.
- Reports are panics (`PanicHeapCorruption`) naming the problem, the block,
  its size, the offset and byte found, and the code that freed the block
  (`FreeKernelMemory` keeps a frame to find its return address; look it up
  with `addr2line -f -e build/amd64/kernel.elf`).
- The heap may be used at dispatch level, so the quarantine is a fixed
  table under a spin lock of its own (no memory of its own, no sleeping);
  the heap lock and the quarantine lock are never held together.
- Physical pages (`Memory.PhysicalPages`, `Memory.PageQuarantine`; with
  the quarantine level): a page whose last holder frees it - a page
  table, a DMA buffer, a user page, a kernel stack - is filled with `$F7`
  and held back in a ring of the last 256 freed pages (1 MiB) with the use
  `PageUsageQuarantined`, so freeing it again is a double free. When it
  leaves the ring, just before it can be handed out again, its fill is
  checked: a changed byte stops the system with the page and the offset
  (`physical page written after it was freed`) - a device still writing
  into a buffer its driver gave back, a stale translation. Held back
  pages count as free memory, and when the free list runs dry the oldest
  one is let go early, so the checks never make memory run out. A page
  leaves the ring, is checked and goes to the free list in one hold of
  the database lock (it used to be checked after the lock was let go,
  out of the ring yet still marked held back while other processors
  freed and took pages). The ring counts the frames that went in and
  came out; being first in, first out, the Nth in is the Nth out, so the
  self test (`Kernel.PageQuarantineSelfTest`) watches its page's entry
  number and knows when it left - even if, pushed out early by the
  other processors' frees, it was handed out again (the free list is
  last in, first out: the test's own next allocation took it) and freed
  back into the ring, which made the old check of its use fail now and
  then. Threads on up to three other processors take and free pages
  throughout the test.
- Not covered: device mappings. DMA buffers come from the page allocator,
  so filling heap blocks never changes memory a device is using; a device
  that writes into a freed heap block is caught as a write after free.

**Tests.** `heaptest` checks the promises (fills, zeroed memory,
`ReAllocMem`, `MemSize`, threads allocating at once) and makes each mistake
on purpose in a child process: coretest checks that a use after free ends
with runtime error 216 and that a write after free, a double free and a
write past the end end with status 204 and the right report. With the
quarantine on, the kernel self test `Kernel.HeapCheckTest` damages blocks
on purpose and checks that the functions the heap uses before it panics
find the damage at the right offset (then repairs it). The test scripts
fail when the log shows a heap check report from any other program, and
`Kernel.SelfTest`'s heap test empties the quarantine before it counts
pages.

In user programs a quarantined block remembers which thread allocated
it (the header's `Owner`, from the thread's threadvar block address),
and a thread about to end releases its own blocks from the quarantine
before the heap gives up its chunks: otherwise one small block waiting
there keeps a whole heap chunk of an ended thread, and a region, for
every thread a program ever ran (2000 threads left about 470 regions
behind before; now 2).

**Not done:** a page heap (each block on its own pages, end-aligned against
an unmapped guard page, freed pages unmapped). The region tree would hold
a region per block, but first-fit reuse would not keep freed addresses
unused; it needs a reserve / commit / decommit system call first (see
TODO.md).

## Fuzzing the libraries on the host

`make library-fuzz` (`tools/LibraryFuzz`, not part of `make test`) runs
the parsers of the libraries that read untrusted input over mutated
copies of their host tests' fixtures and of suites downloaded into
`~/Downloads/sources`: image, compression (inflate, Brotli, zstd in
uneven pieces), json, xml (with validation, canonical form, XPath),
svg, pdf (opened, drawn, searched as the PDF test does), font, archive
(zip and tar, extracted to nowhere), wasm (compiled, instantiated, its
exports called under a watchdog), media (demuxers, decoders, seeking)
and protocols (TLS handshake messages and certificates, HPACK, QPACK,
QUIC frames and transport parameters, HTTP/1 heads and chunks,
WebSocket and HTTP/3 frames, SSH keys and certificates, URLs, PEM; its
seeds come from `make-protocol-seeds.py`). The libraries are compiled
with range, overflow and stack checks, and the fuzzer's memory manager
(`Fuzz.GuardedHeap`) puts every block of 128 bytes or more at the end
of its own pages before an unmapped guard page and keeps freed blocks
unmapped for a while, so pointer overruns and use after free fault
where they happen. A finding is an exception the library does not
raise on purpose, a hang (10 seconds), or heap growth that repeats when
the input is read twice; each is saved under
`build/tools/fuzz/<target>` and replayed with a back trace by
`LibraryFuzz --replay <target> <file>`. Each run is capped by
`ulimit -v` (FUZZ_MEMORY_KIB) and a time limit (FUZZ_SECONDS).

## Logging

The system keeps one log: structured records in channels, kept on the
disk by the log service and read through it. What logged on its own
before stays as it was (the tests read those files); the log service
takes all of it in as well.

**What there was, and where it goes now.**

| Before | What it is | In the log |
|---|---|---|
| The kernel's log (`Debug.LogRing`) | every line the kernel writes and everything programs write to the console, in memory from the boot's first line (the first 1024 lines for good, the rest in a ring of 3072); read with `CallReadHardwareData` (`HardwareDataKernelLogLine`) by hwreport, sent to `netlog.py` (`netlog=`), echoed on the serial port and the screen | the kernel's own lines as records of source `kernel` (System) from line 1 of the boot; a line now says where it came from (`Origin`: the kernel, or a program writing to the console, which `Io.Console` marks), and the console's lines are left out |
| The boot log (`Io.BootLogFile`) | the kernel log of each boot in `/var/log/boot-N.log`, written by the kernel before any program runs; hwreport copies the earlier ones | unchanged (it also holds a panic's last second, which no program can); the log's records go back beside it as `user-N.log` (below) |
| Crash reports | the kernel's report of a program it ended, with its symbolized back trace (`Processes.UserBackTrace`), under `[process]` in the kernel log | one record each: error, event 1, the back trace's lines in its message, fields `Program` and `ProcessId` |
| The services' logs | each service's standard output and error in `/var/log/NAME.log`, written by the service into a file the manager opened; `test-session.py` and `test-ssh.py` read the session manager's (with the desktop's) and sshd's | the manager gives a service two pipes and carries what comes into `NAME.log` (byte for byte, but for level markers), and each line into the log as a record of the service's name, System (`Services.OutputRelays`): at the level a `<N>` marker at the line's start gives (a syslog priority, `Sys.OutputLevels`; taken off the record and the file), else guessed from its words (error, failed, cannot; warning, refused, denied). The manager sets `OUTPUT_LEVELS=1` for a service whose output it carries (the session manager passes it to the desktop); a program marks lines only then and when its output is a pipe (the terminal clears it): the browser and the desktop mark the lines quoting titles, addresses and file names as information |
| The service manager's messages | the console and `/var/log/servicemanager.log` | also records of source `servicemanager` |
| Log-ons and refusals | `login`'s "Login incorrect"; the session manager's and sshd's log lines; the system settings service's refusals in its log | records of the Security channel: `login` and `session` (a log-on, a refused one; the screen unlocked, an unlock refused), `sshd` (a log-on; a refused key, password or certificate), `su` (a user becoming another, a refused password), `systemsettings` (a wrong password, a request not permitted), `log` (a refused read of Security, clear or limit change; a channel cleared) |
| Packages | pkg's messages on the terminal | records of the Setup channel: installed, upgraded, removed (fields `Package`, `Version`) |

There was no audit log; the Security channel is the first.

**Records** (`Sys.LogRecords`, libsystem) carry the time twice - the
wall clock and the time since the machine started, in nanoseconds -
with the boot's number, a severity (debug, info, notice, warning,
error, critical), the channel, the source (a registered name), an event
id the source numbers its kinds of event with, the process, its
program, the user (number and name) and the session that wrote it, the
message (up to 8 KiB) and up to 32 fields (a name and a value each). A
record's binary form, the same on the way to the service and in the
journals, is a version byte, the fixed numbers little endian, then the
texts as a variable-length length and their UTF-8 bytes; a whole record
is at most 15 KiB (fields past it are left out), so it always fits a
message (`Sys.LogEncoding` reads and writes the parts).

**Channels.** System (the kernel, drivers, services), Security
(log-ons, refused ones, privilege changes, access refusals),
Application (programs), Setup (packages), and the channels sources
register. A record goes to the channel it asks for, else its source's,
else Application.

**Writing** (`Sys.Logging`, libsystem, so every program has it):

    LogInfo('backup', 'copied 120 files');
    LogWarning('backup', 'disk nearly full', ['Volume', '/home', 'Free', '3%']);
    LogEvent('backup', SeverityError, 12, 'could not copy', ['File', Name]);
    LogToChannel(ChannelSecurity, 'su', SeverityNotice, 1, 'user became root', []);

Writing never waits. A record goes into the process's queue (a thousand
records or 512 KiB; past that the oldest go, and a record saying how
many is sent first) and is sent at once, in one message with whatever
else waits, over a connection made for that delivery and closed after
it: the service holds no connection for programs that log now and then,
and each batch is attested as the process is when it is sent (su writes
before it gives up root). When the service does not run yet or cannot
take more, the records wait for the next record written,
`DeliverQueuedLog` (the service manager calls it each turn) or
`FlushLog`. A program ending with records left writes them to the spool
folder (`/var/log/spool`, root's alone, so only root's programs can)
with its process id, user and program, and the service takes them when
it starts; so nothing written at boot is lost. A failed connection
costs a system call at most once a second, and FlushLog does not wait
for a service that does not run. Debug records are dropped by the
service unless their source's debug switch is on.

**Transport** (`Sys.LogProtocol`): the port `log` (`LOG_SERVICE_PORT`
names another, for tests). Every message starts with a 16-byte header
(code, status, count, flags). `Submit` is not answered. `Query` sends a
filter (`Logging.Filters`) and is answered with how many records match;
the service keeps their places on the connection, and `Fetch` pages
through them (as many as fit 16 KiB a page). `Follow` turns a
connection into a follower: each new record it may read that matches
comes as a `Records` message. `Channels`, `Sources`, `Clear`,
`SetChannel`, `RegisterSource` and `SetSourceDebug` complete it.
Readers use liblogging's `Logging.Client` (`TLogClient`,
`TLogFollower`).

**Identity from the kernel.** `CallGetChannelPeer` gives the peer's
session and process name too (`TAbiChannelPeer.SessionId`,
`ProcessName`), as they were when it connected. The service writes the
process, program, user and session the kernel names into every record
and marks it attested; whatever the record said is replaced. Only root
may send a record for another process (`LogRecordFlagForwarded`: the
service manager for a service's output; spooled records), which then
names the forwarder in its field `ForwardedBy`. A source registered to
another user cannot be used: the record is kept under the writer's
program's name (or `unregistered`), marked redirected, with
`ClaimedSource`. Security takes only root's records; System, Setup and
a source's own channel take root's and those of the sources registered
for them; anything else goes to Application with `RequestedChannel`
(`LogService.Intake`).

**Storage** (liblogging's `Logging.JournalFormat`,
`Logging.JournalSegment`, `Logging.Journal`): `/var/log/journal/CHANNEL/`
holds segments, `NNNNNNNN.journal`, each with an index,
`NNNNNNNN.index`. A segment is a 64-byte header (the magic `FPOSJRNL`,
the format's version, its number, the channel, when it was made) and
frames, 8-byte aligned: a 16-byte frame header (the magic `LREC`, the
body's length, the CRC-32C of the body and of the three before) and the
record. The index has 48 bytes a record: where its frame is, its
sequence, time, severity, process, user, event id, boot and a hash of
its source, so a query picks records (a time range finds its first one
by a binary search) without reading them. Records are only added to the
newest segment, one write a frame and one an index entry; the journals
are synced a second after a record, a tenth of a second after an error
or worse (records that come together share the sync).
Opening a segment checks the index against the frames, indexes frames
written after its last entry and makes it again if it does not agree;
the newest segment is cut back to its last whole frame, so a frame torn
by a crash is skipped and written over, and a damaged frame in the
middle is passed over by looking for the next whole one. A segment is
closed at an eighth of the channel's size (between 64 KiB and 8 MiB);
then the oldest segments go while the channel is over its size or their
newest record is older than its retention (looked at hourly too). The
newest segment never goes. Defaults: System and Application 16 MiB and
30 days, Security 8 MiB and 90 days, Setup 4 MiB and 365 days, a
source's own channel 4 MiB and 30 days. The file `state` holds the
boot's number, when it started and how far the kernel's log was read
in it (a service started again in the same boot takes no line twice; a
start more than 5 seconds from the remembered one is a new boot). When
`/var/log/journal` cannot be written, the journals live on the memory
volume (`/tmp/.log-journal`) and every channel says it is volatile.

**Access.** A log reader - root, a member of `wheel` (the
administrators) or of `logreaders` (`/etc/group`) - reads every channel.
Anyone else reads Application and the sources' own channels whole, their
own records of System and Setup (the service narrows the filter to their
user), and nothing of Security; asking for Security is refused and noted
there. Only administrators clear a channel or change its limits; a
source's debug switch is its owner's or an administrator's
(`LogService.Callers`, `LogService.Queries`).

**Reading.** A filter (`Logging.Filters`) chooses channels, severities,
sources, a process, a user (number or name), an event id, a boot, a time
range and a text, looked for in any case in the message, the source, the
program and the fields' values; and the order: by time (the journals
merged), severity, source, event, user, process or channel, either way,
equal keys by time. Records export as lines, details, JSON (one object a
line, through libjson's writer) or CSV (`Logging.Export`).

**The service** (`logservice`, units in `userland/system/logservice`,
root; the `logservice` service, ready once its port takes requests;
nothing needs it). One loop waits on the port, every connection, its
notifications and what is due next: a new connection's messages are
read at once (a writer has usually sent and gone); the kernel's log is
read twice a second (`LogService.KernelFeed`: the boot's start plus a
line's uptime is its time, `[tag]` its field `Subsystem`, a panic
critical, failures errors or warnings, the colour codes gone);
followers get their new records once a turn; a request to end syncs
everything. Its own events are records of source `log`. `--directory`,
`--port`, `--settings` and `--spool` run a second one (logtest does).
The service manager starts it with the others and carries its output
like theirs; when it stops before the others at a shutdown, what they
write afterwards goes to the spool and is taken at the next start.

**Configuration** (libconfiguration, system scope, group `Logging`,
written only when something changes): `Channels.NAME.MaximumBytes` and
`RetentionDays`, `Sources.NAME.Channel`, `Owner` and `Debug`, and
`Debug` for every source. The system's sources are known without it:
`kernel`, `servicemanager`, every service of `/etc/services`, `log`,
`session` and `systemsettings` (System), `login`, `su` and `sshd`
(Security), `pkg` (Setup), all root's.

**The log command** (`log`, units in `userland/commands/log`):

    log [show] [-c CHANNEL] [-p LEVEL|LOW..HIGH] [-s SOURCE] [-k] [-P PID]
        [-u USER] [-e ID] [-S TIME] [-U TIME] [-b] [--boot N] [-g TEXT]
        [-n N] [--sort KEY] [-r] [-x] [-F text|json|csv]
    log -f | follow ...          the last ten, then each new record
    log export -F json -O FILE   the records into a file
    log channels | sources
    log clear CHANNEL            administrators
    log limits CHANNEL [-m SIZE] [-d DAYS]
    log write [-s SOURCE] [-p LEVEL] [-e ID] [-c CHANNEL] [-a NAME=VALUE]... [--count N] MESSAGE
    log register SOURCE [CHANNEL]
    log debug SOURCE on|off

Times are local (`Logging.TimeRanges`): `2026-12-03 10:00`, `10:00`,
`today`, `yesterday`, `-2h`, `@SECONDS`. The Log Viewer is described
with the desktop programs ("The Log Viewer").

**Not done yet.** Records carried from a service's output have the
service's identity, not that of the child that wrote the line (the
desktop's lines are the session manager's); the kernel's own access
refusals are not audited; a panic reaches the log only in the next
boot's `boot-N.log`, which the service does not take in; the kernel's
lines have no severity of their own (it is guessed from their words);
journals are not signed or sealed; records are not sent to another
machine.

**Tests.** `make logging-test` (part of `make test`, `tools/LoggingTest`)
builds the portable units on the host: records' binary form, limits and
damaged bytes; filters; a segment written and read, a torn last frame
skipped and cut off, garbage after the frames, an index short, torn,
lost or wrong, a damaged frame passed over; a channel rotating, keeping
its size and retention, cleared, opened again with its records and
sequence; index queries checked against a plain scan; the export.
coretest runs `logtest`: a second service; a record kept with the
process, program and user the kernel says; the kernel's log from the
boot's first lines; an ordinary user's records kept as theirs, kept out
of Security and root's sources, refused Security, clearing and limits
(each noted in Security), registering a source with a channel of its
own; a follower; queries by severity, event, text and time, in either
order; `log export` as JSON and CSV, `log write` and `log show -x`;
limits and clearing by root; the service ended and started again
keeping its records and sequence and taking a spooled record, and ended
at once with a torn record at a journal's end, starting past it.

## The user log

The journals of a live system are in memory, so what the services and
programs logged would be gone with the boot that needed it. The log
service (the system's, on the default port) therefore also hands every
record it keeps, but the kernel's own lines, to the kernel as a line of
text (`LogService.UserLogMirror`):

    SEVERITY SOURCE[PID] USER: MESSAGE {NAME=VALUE ...}

through `/dev/userlog` (`Drivers.UserLogDevice`, root's alone). The
kernel keeps the lines in a ring of 256 KiB (`Io.UserLog`), each
stamped with its uptime as the boot log's lines are, and the boot log's
thread writes them to `user-N.log` beside `boot-N.log`, the same N, every
second and at every flush (`Io.UserLogFile`; at most 32 MiB a boot,
bytes the ring lost before they were written are said; old ones are
removed with their boot logs). On a live system that is the medium's
EFI system partition (`\FreePascalOS\logs\user-N.log`), on an installed
one `/var/log`. The display server's statistics (display.md, "How the
server keeps up") reach the medium this way; the touchpad's are in the
kernel's own log (touchpad.md). The installer image test checks that
`user-1.log` holds the log service's start and the services' lines, the
display server's on the graphical boot.

## Back traces and crash reports

**Kernel back traces.** A panic ends with the chain of calls that led
to it, on the screen, the serial port and the network log (the trace is
ordinary kernel log, so `FlushNetworkLogAtPanic` sends it with the rest):

```
Back trace:
  #0 0xFFFFFFFF800779FB Kernel.PanicTest.PanicTestInnermost+0x3B
  #1 0xFFFFFFFF80077A19 Kernel.PanicTest.PanicTestMiddle+0x9
  #2 0xFFFFFFFF80077A39 Kernel.PanicTest.PanicTestOutermost+0x9
  ...
```

The kernel is compiled with `-OoNOSTACKFRAME` (and its RTL too), so
every routine keeps a frame and the frame pointer chain is complete: on
both processors a frame is the caller's frame pointer with the return
address above it (x86-64: CALL then PUSH RBP; AArch64: STP X29, X30).
`Debug.StackTrace` walks it, trusting nothing: each frame must lie in
the stack being walked (the thread's kernel stack, or up to 32 KiB
above the first frame when there is no thread yet or the frame is
elsewhere - but only as far as the pages there are mapped, so the walk
cannot fault on a guard page while panicking), above the frame before it, with a return address in the
kernel's code; it stops after 32 frames, and at a frame whose saved
frame pointer is 0 (a thread's first routine, which nobody called). A
return address is named by the call before it (address - 1). Where the
trace starts: for a processor exception at the interrupted instruction
and frame (`SetPanicTraceStart` from both architectures' exception
handlers), otherwise at the caller of `BeginKernelPanic`. Each
processor notes its own start (two may fault at once, and only the
first to panic reports), so the trace is always the panicking
processor's - so a failed
`KernelAssert` shows `Kernel.Panic.KernelAssert` and then the code that
asserted.

**The symbol table** comes from the build. The kernel is linked twice:
first with an empty table, then `scripts/make-kernel-symbols.py` reads
that image's code symbols with nm and writes the table as an assembly
file, and the second link puts it at the end of `.rodata`
(`KernelSymbolTable`, about 140 KiB for 4700 routines). The code comes
before the read-only data, so it cannot move between the links, and the
script checks that it did not. The table holds the routines' start
addresses (offsets from the image start, sorted) with their unit's and
their own names, each unit name once; Free Pascal's decorated upper
case names (`KERNEL.PANIC_$$_KERNELASSERT$BOOLEAN$PCHAR`) are written as
in the sources (`Kernel.Panic`, `KernelAssert`), the spelling taken from
the declarations in the kernel's source folders; nested routines are
`Outer.Inner`. `Debug.KernelSymbols` finds an address's routine by a
binary search, without locks or memory, so it works in a panic. The
native AArch64 image keeps the table (it is loaded data, not debug
information). Because compiler options are not part of what Free
Pascal checks to decide whether a unit is up to date, the Makefile
keeps the kernel's options in `build/ARCH/kernel/flags.stamp` and
compiles every unit again when they change.

The same traces are used elsewhere: the hang watch writes each thread's
kernel stack (see "Diagnosing hangs"), and the debug shell's `trace`
command any thread's. For a thread that is not running the walk starts
from the state its last switch saved (`ArchSwitchFramePointers`: the
saved RBP and return address on x86-64, X29 and X30 on AArch64); one
running on another processor is only named, its stack changing under
the walk.

**Testing it:** the kernel option `testpanic` (or `testpanic=fault`)
makes phase 1 fault on purpose three calls deep, `testpanic=assert`
fail an assertion there and `testpanic=range` a range check
(`Kernel.PanicTest`; the panic names the check's file and line in the
checked build, see toolchain.md); with `netlog` it first waits for the
network log to reach its listener.
`scripts/test-panic-trace.sh ARCH ESP` (`make panic-trace-test`, part
of `make test`; `make ARCH=arm64 panic-trace-test`) boots each and
checks that the trace names the chain in order, in the serial log and
in what `scripts/netlog.py` received.

**User crash reports.** A program's addresses mean something only
together with the module they lie in and where it was loaded, which
will differ between runs once modules load at random addresses. The
kernel keeps each module's load bias and the end of its pages
(`TLoadedModule.Base`, `Limit`) and hands the list to the process with
`CallGetProcessModules` (136, `TAbiModuleInformation`:
Base, Limit, Name). The runtime (`rtl/fpc/syscrash.inc`) replaces Free
Pascal's `BackTraceStrFunc`, so every back trace address - of an
unhandled exception, a runtime error, a heap check report - names its
module and offset, and a process that ends with an error after writing a
back trace lists its modules on the error output as its last words:

```
An unhandled exception occurred at $0000000000407AB6:
EAccessViolation: Access violation
  $0000000000407AB6  coretest+$7AB6
  $00007F0000204E5D  libsystem.so+$1BCE5D

Modules:
  $0000000000400000-$000000000041C000 coretest
  $00007F0000048000-$00007F0000357000 libsystem.so
```

The kernel's own report of a program it ends (no dispatcher, the
dispatcher failed) does the same in the kernel log
(`Processes.LoadedModules`), with the chain of calls that led to the
fault between the first line and the modules (`Processes.UserBackTrace`;
the log service keeps each such report as one error record of the
System channel, see "Logging"):

```
[process] coretest (44): page fault at 0x0000000000407AB6 (coretest+0x7AB6) accessing 0x0000000000000000, terminated
[process]   #0 0x0000000000407AB6 coretest+0x7AB6 CORETEST.CRASHONPURPOSE+0x6
[process]   #1 0x0000000000407B9B coretest+0x7B9B main+0xEB
[process]   #2 0x00007F00002F31A6 libsystem.so+0x1AF1A6 SYSTEM.SYSENTRY+0x26
[process]   #3 0x0000000000408C4E coretest+0x8C4E SI_PRC.ENTERPROGRAM+0x9F
[process]   #4 0x0000000000408BAB coretest+0x8BAB SI_PRC.PROGRAMENTRY+0xC
[process]   module coretest at 0x0000000000400000-0x000000000041C000
```

**User back traces.** The kernel walks the program's stack itself, in
the ending thread (passive level, its address space), trusting
nothing: user memory is read only through the copy routines, so a bad
pointer ends the trace rather than faulting; each caller's stack
pointer must lie above its callee's; the walk stops after 32 frames,
at address 0, or at a return address in no module and no executable
region (what lies above the outermost frame, `_start`'s). A frame is unwound by DWARF call frame information
where there is some for its address (`Processes.CallFrameEntries`
finds and decodes the entries, `Processes.CallFrameRules` runs their
programs: the advances, offset, register, same value and undefined
rules, remember and restore state, the CFA definitions; a rule given
as a DWARF expression makes that register unknown, a CFA given by one
ends the walk):

- C code (gcc) has its loaded `.eh_frame`, found through the binary
  search table of the `.eh_frame_hdr` its `PT_GNU_EH_FRAME` names
  (augmentations z, R, P, L, S; pointers absolute, pc- or
  data-relative, of any size);
- Free Pascal writes `.debug_frame` only, which is not loaded: it is
  read from the module's file (the file of the mapped file behind the
  module's image regions, `Processes.ModuleFiles`, which stays open
  even if its name is gone), up to 8 MiB, once per report. Free
  Pascal's internal assembler writes an FDE's CIE pointer there as 8
  bytes instead of 4; an FDE's layout is the one that puts its first
  address inside the module's code. AArch64 Free Pascal code has no
  call frame information at all.

Everything else steps by the frame pointer (the saved one and the
return address at it: every routine of the system's Pascal code keeps
a frame, `-OoNOSTACKFRAME`), which must lie at or above the stack
pointer and be aligned. Call frame information matters where frames
are not complete: C code built without frame pointers, and a fault at
a routine's first instruction or in its epilogue, where the frame
pointer still is the caller's. A return address is looked up by the
call before it (address - 1). The routines are named from the module
file's `.symtab` (one pass over it in chunks for all the trace's
addresses in that module: the function symbol with the highest value
at or below the address that covers it, a sized one before an unsized
one at the same value - main before PASCALMAIN), else from the
dynamic symbols the loader kept (a stripped library's exports), and
written as `scripts/symbolize.py` does (`Processes.SymbolNames`).
Libraries a C program's own dynamic linker maps are not in the
kernel's module list: their frames show the bare address, stepped by
the frame pointer. A program run without read permission (mode 0711)
gets no trace at all ("no back trace: the program may not be read"):
its stack, image and files stay unread (`ProcessImageIsReadable`).
`tools/CallFrameInfoTest` (`make
call-frame-info-test`, part of `make test`) runs the unwinder on the
host over `.eh_frame`, `.eh_frame_hdr` and `.debug_frame` fixtures
`make-cfi-fixtures.py` writes (x86-64 and AArch64, both `.debug_frame`
layouts, hand-made stacks) and checks the names;
`scripts/test-symbolize.py` checks that the kernel's report of
`coretest --crash-without-dispatcher` names CrashOnPurpose, the main
program and the runtime's SysEntry in that order.

`scripts/symbolize.py --report REPORT build/ARCH/user` reads either form
(or a whole serial log, report by report; the kernel's back trace lines
too), takes the bases from the
report, finds each module's file by name under the given folders and
names the routines (addr2line, the names demangled to `UNIT.ROUTINE`);
`symbolize.py PROGRAM LIBRARY_DIRECTORY ADDRESS...` still lays the
modules out at the fixed addresses for an old report.
`scripts/test-symbolize.py`, run by `test-qemu.sh`, symbolizes the
kernel's report of `coretest --crash-without-dispatcher` from the test
run's serial log, and again with every module moved elsewhere in both
report forms; a coretest line checks the runtime's report format.

## Crash records

The reports above are text for a person reading a log. Programs that
want to say something about a crash - the desktop's crash dialog, the
log service keeping a history - get a **crash record** instead: one
structured record per program that ended badly, read from the device
`/dev/crashes` (`Processes.CrashRecords`, `Processes.CrashDevice`; no
new system call and no Abi change: it is an ordinary device, opened,
read, written and waited on).

**What makes a record.**

| How it ended | Where the record is made | Kind |
| --- | --- | --- |
| a processor exception with no dispatcher, or the dispatcher failed | `HandleUserException`, after interrupts are enabled again, where the kernel report used to be written | `fault` |
| a fatal signal it sent itself (C `abort()`: SIGABRT; SIGSEGV, SIGILL, SIGBUS, SIGFPE, SIGTRAP) | noted in `TerminateBySignalLocked` (`NotePendingCrashLocked`), made at the next safe point (`CheckTerminationOnReturn`, `ExitCurrentProcess`) | `signal` |
| the out-of-memory killer chose it | noted in `EndChosenProcessLocked` with its footprint, made as it ends | `out-of-memory` |
| a Free Pascal program's unhandled exception or runtime error | the runtime writes its own report to `/dev/crashes` as it ends (`WriteCrashReport` in `rtl/fpc/syscrash.inc`, the exception's class and message noted by SysUtils' `ExceptProc`) | `exception`, `runtime-error` |
| the user ended it from the desktop's "not responding" question | `Desktop.EndTask` writes a report about it (`Subject: PID`) before ending it | `not-responding` |

A Pascal program's faults reach its own dispatcher and become
exceptions, so most crashes of the system's programs come through the
runtime; the kernel's own record is for C programs and programs
without a dispatcher. Each process gets one record at most
(`CrashRecordMade`, taken with a compare-and-swap: the runtime's report
and a later signal or fault do not make two). Nothing is made in an
interrupt or exception handler that runs with interrupts off: the
fault path makes its record after `HandleUserException` enables
interrupts, the signal and memory paths only note the kind under the
process lock and leave the record to the ending thread at passive
level.

**The record** is "Key: value" lines, at most 12 KiB:

```
Sequence: 12
CrashRecord: 1
Kind: fault
Time: 1798157175            (wall clock seconds)
Uptime: 48123               (milliseconds)
ProcessId: 164
ThreadId: 165
Name: crashtest
Program: /bin/crashtest     (the first module's path, as the process sees it)
CommandLine: crashtest --after 1500
WorkingDirectory: /home/user
ParentProcessId: 150
ParentName: sh
UserId: 1000
SessionId: 3
GroupId: 7
Exception: page fault
Vector: 14
ErrorCode: 0x4
InstructionAddress: 0x1938271D264
FaultAddress: 0x0
StackOverflow: no
ExitStatus: 139
Register: rax 0x0           (one line each: rax..r15, rip, rflags, cs, ss;
                             x0..x30, sp, pc, pstate, esr, far on AArch64)
Frame: 0 0x1938271D264 crashtest 0x4264 CRASHTEST.CRASHTESTREADNULLPOINTER 0x4
Module: 0x19382719000 0x19382721000 crashtest /bin/crashtest
```

`Frame:` lines are the kernel's back trace (`WriteUserBackTrace` hands
its frames to a sink as well as to the log: index, address, module,
offset, routine, offset in it; `-` for what is in no module).
`Module:` lines come from `VisitProcessModules`. A signal record has
`Signal: 6 abort`, a memory record `FootprintBytes:`. The runtime's
report carries `Message:` (`EAccessViolation: Access violation`),
`RuntimeError:` and `Address:` lines (the back trace it would print):
the kernel names those addresses as `Frame:` lines
(`NameUserAddresses`) and adds the identity, the registers and the
exception of the thread's last processor exception if it came in the
last ten seconds (`TThread.LastFault`, noted by `DispatchUserException`
before it passes the exception on), so an access violation's record
has the same `FaultAddress:` and `Exception:` as the kernel's own.

**Writing.** A program may report about itself (`Kind: exception`,
`runtime-error`, `abort`, `assertion`, `reported`; its own lines pass
through, the kernel's keys are its own) or about another process it may
control (`Subject: PID`: only `not-responding`, and the record says
`Reporter: PID NAME`). A self report takes the process's one record.

**Reading.** Every open of `/dev/crashes` is a reader with its own
place: it gets the records made after it opened, one per read (an
empty read is `EAGAIN`; the handle is waitable, ready while a record
waits). The kernel keeps the last 16, preallocated, so a crash under
memory pressure still has room. Root reads everything; anyone else
reads their own records whole and other users' with only Sequence,
Kind, Time, Uptime, ProcessId, Name, ParentProcessId, ParentName,
UserId, SessionId, ExitStatus and `Restricted: yes`: enough to know a
service stopped, not its registers or memory addresses. Each record is
also one "[crash] record of NAME (PID): kind" line in the kernel log.

**Userland.** `Sys.CrashReports` (libsystem) parses a record
(`TCrashReport`: the values, frames, modules, registers), puts the
reason in one plain sentence (`ReasonText`: "It tried to read memory at
0x0 (a null pointer).", "The system ran out of memory, and it was
ended to free 1900 MiB.", "It stopped itself because something went
wrong inside it (it called abort)."), formats the parts and the whole
text report (`FormatCrashReport`, what Save report writes: the
heading, the reason, the exception, the back trace, the registers, the
modules, the program's log lines and the raw record), and writes
reports (`SubmitCrashReport`). `Sys.SourceLines` finds a frame's source
file and line in the module file's DWARF `.debug_line` (versions 2 to
5), where the program has one.

**The history.** The log service reads `/dev/crashes` as root with the
kernel log (every half second) and keeps each record as
`/var/crash/SEQUENCE-NAME-PID.crash` (the raw record; mode 600, owned
by the record's user, so a user reads their own), the newest 50
(`LogService.CrashReports`), and logs one record "NAME (PID) stopped
working: REASON" (event 7 of the System channel; error, or warning for
a program the user ended) with the program, the process, the kind and
the report's path as fields. The Control Panel's Problem Reports page
lists them, newest first, and shows one as the report text
(`ControlPanel.ProblemReportsPage`). The desktop's crash dialog is in
desktop-shell.md.

**Testing it:** `make crash-dialog-test` (`scripts/test-crash-dialog.py`)
boots the graphical system and makes `crashtest` (userland/tests) go
wrong: a null pointer read through the runtime, the same with no
dispatcher (the kernel's own record), a service crashing under a second
service manager, and out of memory; it checks the dialog, the reasons,
the back trace naming `CrashTestReadNullPointer`, Save report, Restart
and `/var/crash`.

## Diagnosing hangs

With the kernel option `hangdump=SECONDS`, a system thread
(`Processes.HangWatch`) notes when processes start and end. If neither
happens for that long while user processes exist, it writes every user
thread to the kernel log - process, state, whether it waits on a list or
with a timeout, alertable, suspended, priority, last processor, run time,
where in the program it last entered the kernel (from the register frame
at the top of its kernel stack), the system call it is in and its kernel
stack trace (where in the kernel it waits; see "Back traces and crash
reports") - and what each processor runs, with the routine it was
interrupted in. The tests set `hangdump=20`, so a hung
test run leaves its explanation in the log.

Without the option the same thread still watches endings: a process
that was told to end (killed, crashed, or asked by a request it did
not take) and is still there 10 seconds later is written to the log
once, the same way, under `[ending]` - ending takes no longer than
reaching the next safe point, so such a process is stuck where the
kernel cannot reach it, and the report says where.

## Diagnostics over the network

For a board without a serial cable (the Raspberry Pi: see "Trying it on a
Raspberry Pi 4"), the kernel sends its log over the network, serves its
debug shell over TCP, and keeps a hardware watchdog that resets the board
when the kernel hangs or panics. Kernel options:

| Option | What it does |
|---|---|
| `netlog=HOST[:PORT]`, `netlog=broadcast[:PORT]` | every kernel log line as a UDP datagram to HOST (an IPv4 address) or 255.255.255.255, port 5140 by default |
| `netshell=PORT` | the kernel debug shell on TCP PORT; no authentication, off by default |
| `netaddr=A.B.C.D/PREFIX[,GATEWAY]` | a fixed address (and default route) for the first Ethernet interface |
| `netdhcp=SECONDS` | the kernel's own DHCP client, if no interface has an address that long after networking started; default 30 with netlog or netshell (and no netaddr), 0 off |
| `watchdog=SECONDS` | arm the hardware watchdog (0: never); default on the Pi: 15 s |
| `panicreset=SECONDS` | reset that long after a panic (0: never, and stop the watchdog); default: when the watchdog runs out |

**The log in memory** (`Debug.LogRing`). Everything `Debug.Output` writes
is also gathered into lines, each with a sequence number (from 1 each
boot) and the uptime when it ended; lines longer than 112 characters are
cut (the rest marked as continued). The first 1024 lines of the boot are
kept for good, the later ones go round a ring of 3072 slots (512 KiB in
all, in the kernel's BSS, so it works from the first line, before the
heap). Slots are found from the number, so a reader keeps only the
number it wants next and sees a gap when the ring overtook it. Capturing
only copies into a slot under a spin lock at high level: safe in
interrupt handlers and inside any lock.

**Sending it** (`Network.LogStreaming`). A system thread (`NetworkLog`)
opens a kernel UDP socket and, every 100 ms, checks under the network
lock that the host has a route through an interface with an address
(for broadcast: any interface with one), notes the route a panic would
take (adapter, Ethernet addresses - the next hop's from the ARP cache -
IP addresses and ports), and sends what it has not sent yet: the whole
memory log the first time ("[netlog] sending the kernel log to ... from
line N"), then new lines. While the next hop's Ethernet address is being
asked for (up to 3 s), it sends one line per round, since the ARP entry
holds only a few datagrams; then bursts of 16 with a millisecond between
them. A send that fails (no route now) is tried again later. Writers
never wait on it, so nothing changes for code that logs.

A datagram is one line: `SEQUENCE UPTIME TEXT`, `SEQUENCE+` for a
continued line, the uptime in seconds with six decimals:

    42 3.141592 [network] eth0: configured 192.168.1.50/24

**After a panic** the thread cannot run (interrupts are off, the other
processors stopped). `Kernel.Panic` calls, after the message: the reset
policy's announcement ("The machine resets in 15 seconds"), the flush
routine (`FlushNetworkLogAtPanic`), the panic hook (leaving QEMU under
test), then the reset. The flush sends the unsent lines - at most the
last 200 - through `Network.PanicTransmit`: it builds Ethernet, IPv4 and
UDP headers itself (no UDP checksum) on the route noted beforehand and
calls the driver's `Transmit` at dispatch level with interrupts still
off, waiting up to 50 ms for room per frame (the virtio-net, e1000 and
GENET drivers reclaim finished frames inside `Transmit`). Best effort: if
a stopped processor held the driver's transmit lock, the flush never
returns, and the watchdog resets the board. A panic before any interface
had an address sends nothing.

**An address without user mode** (`Network.FallbackAddress`). The network
service normally configures eth0 by DHCP, but when user mode does not
come up nobody would. With `netaddr` the first Ethernet interface gets
the fixed address as soon as it exists. Otherwise, with netlog or
netshell on and no interface addressed after `netdhcp` seconds, the
kernel runs a minimal DHCP exchange (DISCOVER, OFFER, REQUEST, ACK,
broadcast replies; address, mask, router; a random transaction
identifier; an offered address that cannot be a host's, or a router off
the subnet, is not taken) on the first Ethernet interface with a link, brings it up, sets the address and default route
(`[netaddr] eth0: kernel DHCP lease ...`), and tries again every minute
until some interface has an address. The lease is not renewed: it is a
diagnostic address, and the network service, when it starts, sets its
own lease (setting an address drops the routes through the interface).
If UDP port 68 is taken, the network service's own client is running and
the kernel leaves it to it. The test runs use `netdhcp=0`, since
networktest checks the service's DHCP from an unconfigured interface.

**The listener** (`scripts/netlog.py [--port 5140] [--bind ADDRESS]
[--output FILE]`) prints `SOURCE SEQUENCE UPTIME TEXT` for each datagram
and notes (lines starting with `#`) for the first line from a source, a
reboot (numbers starting again) and a gap; `--output` adds the same lines
to a file.

**The debug shell over TCP** (`Kernel.NetworkShell`). With `netshell=PORT`
a system thread listens on PORT and serves one connection at a time
(`nc BOARD PORT`, or telnet: its option bytes are skipped). Each line is
run by `Kernel.DebugShell` (`RunDebugShellCommand`); while it runs,
everything written to the log is copied (`SetDebugOutputCopy`) into a 64
KiB buffer that is sent afterwards, LF as CR LF - so other log lines
written meanwhile come along. `exit` closes the connection; `poweroff`
and `reboot` do what they say. It has no authentication and no
encryption: only for a trusted local network.

**Hardware watchdogs** (`Io.Watchdog`). A driver registers its watchdog
with routines to arm it for a number of seconds, pet it, stop it and
reset the machine at once; the first one registered is used. At start-up
(`StartWatchdogPolicy`, right after the drivers that find watchdogs) it
is armed if `watchdog=` says so, or by default if the driver asks for it,
and a kernel timer pets it every third of its timeout from a deferred
call - a kernel stuck with interrupts off or at a high level stops
petting it. The panic policy: with `panicreset=N` the panic path waits N
seconds (petting the watchdog, so N may exceed what it can count), then
resets through the HAL (`HalResetMachine`: PSCI SYSTEM_RESET on AArch64,
the keyboard controller and port CF9h on x86-64) and then through the
watchdog; without it an armed watchdog simply runs out (the HAL is tried
two seconds after it should have); `panicreset=0` stops the watchdog so
the message stays. `Io.AcpiSleep.ResetMachine` (reboot) also falls back
to the watchdog. Drivers:

- `Drivers.Bcm2835Watchdog`: the PM block of the BCM2837 and BCM2711 at
  peripheral base + 100000h (FE100000h on the Pi 4): PM_WDOG (24h) holds
  the count in 1/65536 s (20 bits, so at most 15 s), PM_RSTC (1Ch) the
  reset kind (full reset) or 102h to stop, every write with the password
  5Ah in the top byte. The community firmware's ACPI tables describe no
  watchdog, so it is found from the VideoCore mailbox's address (ACPI
  BCM2849, peripheral base + B880h) on a board whose revision word names
  a BCM2837 or BCM2711. Armed by default, for 15 s.
- `Drivers.I6300EsbWatchdog`: the Intel 6300ESB's (PCI 8086:25AB), which
  QEMU emulates (`-device i6300esb`): two stages at about 1 kHz, each
  given half the timeout, written after an unlock sequence; the reset
  output on, no interrupt. Not armed by default.
- `Drivers.IntelTcoWatchdog` (module `itco-wdt`, Linux's `iTCO_wdt`):
  the TCO timer of Intel's chipsets, versions 2 to 6, on a function
  sub-node whose parent gives the TCO ports, the version and (2 to 5)
  the NO_REBOOT register as node properties: `Drivers.LpcIch` (module
  `lpc-ich`, Linux's `lpc_ich`) on the ICH9 family's LPC bridges
  (version 2, GCS in the RCBA; q35's), itself on the
  `isa-bridge.lpc-ich` sub-function the ISA bridge driver gives every
  Intel LPC bridge, and `Drivers.I801Smbus` on the Cannon Lake and later
  PCHs (version 6, NO_REBOOT in TCO1_CNT) and Sunrise Point to Comet
  Lake V (version 4, NO_REBOOT in SMBCTRL at the P2SB bridge's BAR plus
  C6000h-Ch, `Drivers.IntelP2sb`, library `intel-p2sb`: the hidden
  bridge shown for a moment, as Linux's `p2sb_bar`), and
  `Drivers.IntelPmcBxt` (module `intel-pmc-bxt`, ACPI INT34D2, Linux's
  `intel_pmc_bxt`) on Broxton, Apollo Lake and Gemini Lake (version 5,
  NO_REBOOT as the PMC GCR's PMC_CFG bit 4). 0.6 s ticks, 3 to 613 s;
  a timer the firmware left running is armed for 30 s and petted
  (Linux's `WDOG_HW_RUNNING`). None is made when the firmware has a
  WDAT table (`acpi_has_watchdog`, `Io.Watchdog.AcpiHasWatchdog`).
- `Drivers.WdatWatchdog` (module `wdat-wdt`, class system; Linux's
  `acpi_watchdog.c` and `wdat_wdt.c`): the ACPI Watchdog Action Table,
  parsed and run by `Firmware.WdatTable` (the checks: enabled, no PCI
  device, no entry at the RTC's ports 70h-73h, memory and I/O only, a
  period, least count not above most; the actions' read, compare,
  countdown and preserving writes); boot status, running state,
  SET_REBOOT, 30 s, `acpi_no_watchdog` honoured. No device node of its
  own and no stop around system sleep (the table's stopped-in-sleep
  flag), unlike Linux.
- `Drivers.Sp5100Tco` (module `sp5100-tco`, Linux's `sp5100_tco`): the
  watchdog of AMD's fusion controller hubs, on the
  `i2c-piix4.sp5100-tco` sub-function of `Drivers.Piix4Smbus` (the FCH
  SMBus function's driver, made whether its SMBus host could be driven
  or not; the PM registers' turn shared with it, `Drivers.AmdFchPm`,
  as Linux's muxed regions): the four register layouts by the function's id and revision,
  the Zen FCHs' through the PM block at FED80300h, the watchdog at
  FEB00000h (or FED80B00h), seconds up to 65535, reset on expiry.

A watchdog whose module loads after the policy ran (at the watchdog
stage, before demand modules) gets the policy when it registers.

**Tests.** `scripts/test-qemu.sh` boots with `netlog=10.0.2.2:PORT
netdhcp=0` (QEMU's user networking hands 10.0.2.2 to the host's
loopback) and runs `scripts/netlog.py` on that port: the run fails unless
the first lines arrived (the replay), the `[netlog]` line and lines
written after it, with no reboot seen. It also gives the machine an
`i6300esb`: the kernel self test `Kernel.WatchdogSelfTest` arms it for 4
seconds and sleeps 9 while the timer pets it (a reset would end QEMU,
which runs with `-no-reboot`), and checks the pets were counted. It runs
only under `test-exit` or with the option `watchdogtest` (on a Pi too),
so ordinary boots do not wait for it. `make tco-watchdog-qemu-test`
boots q35 with `watchdog=4`: lpc-ich and itco-wdt load for the ICH9
LPC bridge, the TCO is armed as it registers, and the machine is still
up (started once) 25 s later; then again with a WDAT table given with
QEMU's `-acpitable` that drives the same TCO (TCO_RLD, TCOv2_TMR, the
halt bit, TCO2_STS, GCS's NO_REBOOT): wdat-wdt arms it, lpc-ich leaves
the TCO alone (15 checks). `make acpi-table-test` runs the WDAT
parser's refusals and actions over a simulated register file.

## The kernel debug shell

With the kernel option `kshell`, `Kernel.DebugShell` runs on the console
once the system is up, before the first program: `help`, `echo`, `ls`,
`cat`, `volumes`, `disks`, `ps`, `trace [THREAD]` (the kernel stack
trace of the thread with that id, or of every thread, each named with
its state and process), `mem`, `cache`, `netcards`, `interrupts`,
`devices` (the ACPI platform devices: ids, resources, DMA, driver),
`board` (the Raspberry Pi's model, revision, serial, firmware, clocks
and temperature, from the VideoCore mailbox), `uptime`, `watchdog` (the
hardware watchdog: which, armed, its timeout, how often it was petted),
and `exit` to go on with the boot. With `netshell=PORT` the same commands
are served over TCP (see "Diagnostics over the network"). It reads lines through the console like a program
(with line editing) and writes through the kernel debug output, so it
works on the serial port and the screen. The input test starts with a
few of its commands.
