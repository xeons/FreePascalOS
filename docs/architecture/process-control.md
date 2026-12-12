# Process control, users and IPC

<!-- summary: Debuggers, ending programs, notifications, file attributes, users and permissions, pipes, shared objects -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Process control (debuggers)

A debugger controls other programs through a **debug port**
(`Processes.DebugPorts`, calls 280-292, wrapped by `Sys.Debugging`): an
object (`HandleKindDebugPort`) that processes are attached to and where
they report what happens to them as **debug events**. Holding the port
is the right to everything else: a process's memory and its threads'
registers are reached through a port it is attached to, so access is
checked once, when it is attached. The shape is NT's debug object; the
names are the system's own.

| Call | What |
|---|---|
| `CallCreateDebugPort` (280) | a port; `DebugPortEndOnClose` ends the processes still attached when its last handle closes (otherwise they are let go) |
| `CallAttachDebugPort` (281) | attaches a running process: made-up (`DebugEventSynthetic`) start, library and thread events follow |
| `CallDetachDebugPort` (282) | lets it go: pending events continued, held threads no longer stepping, its debug registers off |
| `CallWaitForDebugEvent` (283) | takes the next `TAbiDebugEvent`; the port is also waitable (`CallWaitForHandles`) |
| `CallContinueDebugEvent` (284) | answers the event taken for a thread: `DebugContinueHandled` or `DebugContinueNotHandled` |
| `CallReadProcessMemory`, `CallWriteProcessMemory` (285, 286) | another process's memory, page by page (a partial count at the first page that cannot be reached) |
| `CallGetThreadContext`, `CallSetThreadContext` (287, 288) | a held thread's `TAbiDebugContext`: general registers, thread pointer, debug registers, FXSAVE area; `Parts` says what a set changes |
| `CallBreakProcess` (289) | an asynchronous break (`DebugEventBreakRequested`) |
| `CallSuspendDebuggedThread`, `CallResumeDebuggedThread` (290, 291) | suspension counts, as for a process's own threads |
| `CallWriteDebugOutput` (292) | the program's own text for its debugger (`DebugEventOutput`) |

**Attaching and access.** A process starts attached when its creator
passes `ProcessUnderDebugger` and a port in `TAbiProcessCreation`
(`StartProgramUnderDebugger`), or is attached later. The caller must be
allowed to control it (its parent or a process of its user,
`MayControlProcess`); a program its user may not read
(`ImageUnreadable`) or one running with other ids than its user's
(`CredentialsAreSecure`) is root's alone to debug, a process cannot debug
itself, and a process has one debugger (`ErrorBusy`). A restricted
process (`RestrictProcessControl`) debugs nobody.

**Events.** Each thread reports its own events, from a point where its
user registers are saved in a trap frame (`Processes.DebugEvents`):

- its start, before it runs any code: its first entry into user mode is
  made from a frame built for the purpose (`PrepareInitialUserFrame`),
  which the debugger may read and change, rather than straight from the
  start routine; the first thread of a process started under a debugger
  reports `DebugEventProcessStarted` (the program's image, load bias,
  entry point and file) and then `DebugEventModuleLoaded` for each
  library loaded with it; later threads report
  `DebugEventThreadStarted`;
- libraries loaded later (`CallLoadLibrary`, with those they need), by
  the thread that loaded them; a thread's end, unless its process is
  ending; the process's end (`DebugEventProcessExited`), queued by its
  last thread with nobody waiting, after which it leaves the port;
- breakpoints (INT3; BRK on AArch64), single steps (RFLAGS.TF, which the
  kernel clears as it reports the step; a stepped `syscall` instruction
  ends its step as the call returns, not one instruction later) and
  debug register matches, through a debug trap hook of the exception
  code (`SetUserDebugTrapHandler`);
- processor exceptions, first before the program's exception dispatcher
  sees them (`DebugEventFirstChance`; handled: the thread goes on with
  its registers as the debugger left them, not handled: dispatched as
  usual) and again when nothing would take them and the process would
  end;
- a requested break, taken by the first thread that comes to a safe
  point, and the program's debug output.

A reporting thread first waits until no other thread of its process is
reporting (one event of a process is pending at a time), then **holds**
the process: a count of reasons (`TProcessDebugState.HoldCount`) and an
alert to every thread, which waits at its next safe point - a system
call or interrupt on its way back to the program
(`HoldThreadForDebugger`, beside the stop and suspension holds) - until
nothing holds the process. A system call the alert cut short runs again
afterwards, as after a job control stop, and the alert is given up at
the safe point, so it cuts nothing else short. The alert's reason
(`TThreadDebugState.AlertedForHold`) is what makes a call cut short run
again, so the reason and the alert are given and given up together
under the debug lock, and the reason is never dropped on its own: holds
come one after another (every event and every break alerts all the
threads), and an alert left pending after its reason was forgotten cut
the call made again short and handed `ErrorInterrupted` to the program
(a thread waiting for another to end saw it end). A thread let go from a
suspension while its process is held waits again. Made-up events of an
attach hold the process as well, each until it is continued. While a
thread waits it is **held** (`TThreadDebugState.IsHeld`), and its user
registers are in its frame (`UserFrame`, or the system call's frame),
which `CallGetThreadContext` and `CallSetThreadContext` read and change;
a thread the debugger asks about that is still running its program is
waited for up to a second (it comes to a safe point at the next
interrupt: holding alerts a running thread with an inter-processor
interrupt), and one blocked in a system call that does not end on an
alert is read from that call's frame.

A process being ended never waits for its debugger: its threads give up
waiting for answers and holds, so ending a debuggee (or the debugger
going away with `DebugPortEndOnClose`) never leaves it stuck. One spin
lock (the debug lock) guards every port's queue and process list, the
processes' ports and hold counts, and the threads' hold alerts. An
event a thread waits on is that thread's once it is continued: it may
see the answer, free the entry and go on before `CallContinueDebugEvent`
lets the lock go, so the call reads nothing of the entry after that
(reading it afterwards freed it twice or released a hold of no process,
a kernel panic in `ReleaseProcess` that stopped the IDE's debugger).

**Memory.** Reads and writes go through the target's address space page
by page (`ReadFromAddressSpacePartly`, `WriteIntoProcessCode`): a page
not yet touched is provided, one still in its file is read; a write
into a program's or library's code makes the page the process's own
copy first (copy on write, as the loader's relocations do), so the
program file and other processes keep their bytes, and then makes the
instruction caches see it (`SynchronizeInstructionCache`: data cache
cleaned to the point of unification and instruction cache invalidated
on AArch64, nothing on x86-64, whose instruction fetches follow stores).

**Registers.** `TAbiDebugContext` holds the general registers
(`TAbiContext`), the thread pointer (FS base; TPIDR_EL0), DR0-DR3, DR6
and DR7, and the thread's FXSAVE area (V0-V31, FPSR and FPCR on
AArch64), taken from the thread's control block while it does not run.
A set may change the trace flag and the resume flag besides what
`CallContinue` takes. **Debug registers** are per thread
(`TThreadControlBlock.DebugRegisters`): the scheduler loads them when it
switches to a thread whose DR7 enables a breakpoint and turns them off
when it switches away (`ArchSwitchDebugRegisters`); only local enables
are taken, and a breakpoint on kernel addresses or on I/O ports is
refused. A watchpoint on user memory that matches while the kernel
copies that memory for a system call is ignored (the program's own
accesses are the ones reported); the debug exception leaves DR6 in the
thread's state for the debugger.

**AArch64** builds and has the events, memory, registers and BRK
breakpoints (the PC stays at the BRK); it has no single steps
(MDSCR_EL1.SS) or hardware breakpoints and watchpoints yet, and FpDebug
has no AArch64 support.

**Tests**: `debugtest` (run by coretest) debugs copies of itself: a
program started under a port (its start held at its entry point, its
library, a thread, its debug output, a first chance access violation its
program then catches, a DR0 watchpoint, a breakpoint over its code with
the program file left alone, an argument register read and changed, a
single step with the trace flag gone after it, its end with the status
the changed argument gave), a break of a busy program with its thread
suspended and resumed and the program ended while attached, 25 breaks
of a program blocked in a long sleep (each taken by that thread, the
sleep going on after each), 25 breaks of a program that spins, sleeps
and writes debug output without pause, half of them asked for while an
output event is taken and not continued (each told once, the output
going on between them, and its main thread's wait for another thread
never cut short), a running
program attached (made-up events, registers) and let go, and attaching
itself refused; a coretest line checks that a user cannot attach root's
program and root can attach its own.

## Ending other programs

A program cannot be stopped at an arbitrary point in the kernel, where it
may hold locks. `TerminateProcess` (Processes.Termination) only marks the
process and alerts its threads; the process ends itself at the next safe
point:

- before a system call returns to it,
- when an interrupt (the clock at the latest) returns to it, through a hook
  in the interrupt dispatcher, which also catches programs that make no
  calls at all,
- when an alertable wait is cut short. Waits in the kernel core take a
  timeout and an "alertable" flag; whichever of the signal, the timeout or
  the alert comes first removes the thread from both the event's queue and
  the sleep queue (`WakeWaitingThreadLocked`). Pipe and console reads,
  pipe writes, sleeping and waiting for a process are alertable.

Stopping a program uses the same safe points (see "Job control").

Every wait a stuck program can be in is one of these: spinning in user
mode in any number of threads (the clock), sleeping, events, timers and
the notifications (`CallWaitForHandles`), user-mode locks and so
deadlocks (`WaitOnAddress`), threads and child processes, pipes both
ways, opening a FIFO nobody opens, file locks, channels (and so the
display server's connection), suspended and stopped threads, socket
receives, accepts and connects, and long runs of memory system calls.
`hangtest` gets stuck in each of these on purpose (and with windows
that stop being served), and `hangtest --check` (run by coretest) ends
each outright (137), by asking (143) and by asking, being ignored and
then ending outright, as the task manager does; and a group as a whole.
A thread started while its process is being ended exits before it
first runs (`UserThreadStart`): the alert pass may have gone out before
it was listed among the process's threads, and its first wait would
never have ended. What a process held goes with it: its handles are
closed (sockets, pipes, channels; the display server sees the channel
break and removes its windows), user-mode locks were in its own memory.

The waits for drivers a user thread reaches - opening and closing a
device, its reads, writes and control requests, block I/O, and the
wait for a request it cancelled - are bounded (`Io.BoundedRequests`).
Such a request is a copy on the heap that the driver owns while it
holds it: its own buffer (copied in before, and out after for reads
and control requests), a reference to the device file it names (a
close carries a copy of the device file, whose object is being
deleted) and a completion routine; the waiter and the completion each
hold a reference. Once the thread cancelled its request (alerted while
waiting for a device) or must end (its process is being ended or is
exiting, or the thread was asked to exit: `CurrentThreadMustEnd` in
`Processes.Termination`, looked at every 250 ms of a wait that is not
alertable), it waits at most 5 seconds more, then gives the request up
(`ErrorInterrupted` for a cancelled one, else `ErrorTimedOut`; a block
transfer fails as on a disk error) with a line in the log (`[io] gave
up on a read sent to ... that its driver did not complete`). The
driver completes it whenever it does, into memory nobody else uses,
and the last reference frees it (the device file's reference at
passive level). Without memory for the copy a request is sent the old
way. Closing an audio stream also stops waiting for it to drain once
the device has played nothing for three seconds. A self test
(`Kernel.BoundedRequestSelfTest`) uses a driver that loses every
request: a cancelled read and an open of a thread that must end are
given up, the late completions leave the senders' buffers alone, and a
thread that need not end still gets its late result. A stress test
(`Kernel.BoundedRequestStressTest`, 600 ms at boot, 30 s with the
`boundedstress` option) has four threads
send batches of writes sharing one give-up time (as
`WriteBlocksTogether` does), alertable reads that are cancelled, and
reads of a thread that must end, to a driver that completes from a
system thread and from a deferred call at once, some at once and some
up to 8 ms late, while another thread keeps alerting the senders: no
write may reach the driver without its bytes, requests must be
completed, cancelled and given up, and every record must be freed
afterwards (`LiveBoundedRequestCount`). Mistakes in this protocol show
where they happen, not later as a freed buffer: a record released once
too often, a request completed a second time (`CompleteRequest` panics
unless the request is pending, which `CallDriver` makes it) and a
kernel address range freed while not in use (`FreeVirtualRange`) each
panic naming the culprit's back trace. It found the stale translation after a TLB
shootdown described in clock-power-processors.md: its senders' bytes
turned up in a block cache write's heap memory. Should a process
still not end (a driver stuck inside its dispatch routine), the hang
watch says so: a process still there 10 seconds after it was told to
end is written to the log with where each of its threads is
(`[ending]`, see "Diagnosing hangs").

The exit code is chosen by the caller: 128 plus a signal number, as a Unix
shell reports a program killed by that signal. Ending a program outright
is the last resort: `kill`, the service manager, the session manager and
the shutdown first ask it to end (next section). Running processes are kept
in a registry so they can be found by id.

## Notifications and requests to end

Programs of the system's own runtime get no Unix signals (C programs
do: see "C library and toolchain"): nothing runs code in such a program behind its
back. Instead the system tells a process what concerns it through the
process's **notification queue** (`Processes.NotificationQueue`), which
the process waits on like any other handle: the pseudo-handle
`NotificationsHandle` (-2) in `CallWaitForHandles` stands for the
caller's queue, ready while a notification waits. A program's message
loop, a shell's prompt or a service's main wait simply includes it, and
reads what came with `CallReceiveNotification` (92), a
`TAbiNotification`: a kind, a reason, the sending process (0 for the
system) and a value. Three kinds exist:

| Kind | Reason / value | Sent by |
|---|---|---|
| end requested | asked, service stop, shutdown, log off, hang-up, interrupt | `CallRequestEnd`, the shutdown, a terminal's hang-up and Ctrl-C |
| terminal resized | rows shl 16 or columns | `ControlSetConsoleSize` on the process's terminal, to its foreground group |
| process ended for memory | the ended process's id | the out-of-memory policy, to every process that selected it |

A process **selects** what it takes itself (`CallSelectNotifications`
(91): a mask with a bit per end reason and one for the terminal's
size; a new program starts with none, so nothing is inherited). What it
does not select never reaches its queue: for an end request the kernel
acts for it, and ends it at once with the reason's status - 143, 129
for a hang-up, 130 for Ctrl-C - exactly what happened before
notifications existed. So old programs, programs without a loop, and
programs that are stuck all behave as they always did, and the choice
is made in the kernel (`Processes.EndRequests`) rather than by a
handler thread in every program's runtime. A notification of the same
kind and reason as one still waiting is merged into it (the newer sender
and value win), so a queue of 16 never overflows and a sender never
waits. The queue's ready event is kept in step with its contents under
its spin lock.

**Asking to end.** `CallRequestEnd(TargetKind, TargetId, Reason)` (93)
asks a process (0: the caller), every process of a group or of a
session (0: the caller's; the caller itself is left out) to end, and
returns how many were asked. The permission is the one for ending a
process: the same user, or root; other users' processes are skipped,
and a request that reached nobody for that reason fails with
`ErrorNotPermitted`. A process already being ended counts as asked. A
process that took the request decides: it may tidy up and end (with a
status of its own), ask its user, or carry on - nothing waits for it
forever, since whoever asked may still end it outright
(`CallTerminateProcess`, `CallTerminateSession`) after waiting long
enough, as the service manager, the session manager and the shutdown
do. The terminal's signal thread uses the same routine: Ctrl-C asks the
foreground group (reason interrupt; processes that ignore interrupts
are spared, and if nobody was asked the reader gets the character), a
hang-up asks every process the terminal controls (reason hang-up), and
a new size is told to the foreground group's processes that selected
it. A stopped process that took a request acts on it once continued.

**Answering, and the grace period.** Taking a request is not enough to
keep the kernel out: a program could take requests and then never read
its queue (its loop is stuck), or read them on a thread whose handler
hangs. So an end request is *outstanding* from the moment it is queued
until the process answers it, and one left outstanding for
`EndRequestGraceMilliseconds` (3 seconds) or more makes the next
request for that process end it at once with the reason's status, as
if it had not taken it: a second Ctrl-C, a second `kill`, a second
"End task" after a while. Reading the request with
`CallReceiveNotification` answers it (the program's loop is alive and
heard it), so programs with a loop of their own - windows, the shell,
the service and session managers - answer without doing anything. A
thread that runs handlers reads with `ReceiveHoldsEndRequest` and
answers with `CallAnswerEndRequest` (275) once they returned, so a
handler that hangs leaves the request unanswered. A program that
answered and carried on gets a full grace period for the next request.
Requests within the grace period are merged into the queued one as
before. The notification queue keeps the state
(`EndRequestOutstanding`, `EndRequestQueuedAt`; `PostEndRequest` refuses
an overdue request and `Processes.EndRequests` ends the process instead),
under the queue's spin lock. A forced end (`CallTerminateProcess`,
`kill -9`) never looks at any of this.

**In libsystem.** `Sys.Notifications`: `TakeNotifications` and
`LeaveNotifications` (it remembers the mask, so taking more never
leaves a moment with nothing taken), `ReceiveNotification` and
`WaitForNotification` (with `HoldAnswer`), `AnswerEndRequest`,
`AskProcessToEnd`, `AskGroupToEnd`, `AskSessionToEnd`, `EndReasonName`
and `EndStatusOf`.

**Termination handlers** (`Sys.Termination`) are for programs with no
wait of their own - a server blocked in `accept`, a tool computing, a
program written for Unix or Windows that expects a signal or console
control handler. Nothing runs code behind the program's back: a thread
of the runtime (`Sys.NotificationThread`, named "notifications")
waits for the program's notifications and runs the handlers there.

```pascal
uses Sys.Termination;

function StopGateway(const Request: TTerminationRequest): Boolean;
begin
  Gateway.Stop;                 { writes out its state }
  DeleteFile(RunFilePath);
  Halt(0);                      { finalization runs, output is flushed }
  Result := True;
end;

AddTerminationHandler(@StopGateway, [TerminationInterrupt, TerminationTerminate]);
```

- `AddTerminationHandler(Handler, Kinds)` (a plain function or a method)
  and `RemoveTerminationHandler`; kinds are `TerminationInterrupt`
  (Ctrl-C), `TerminationTerminate` (asked: `kill`, the task manager, a
  service stop, the shutdown, logging off) and `TerminationHangUp` (the
  terminal went away). `AddEndReasonHandler(Handler, Mask)` takes
  NotifyEnd* bits for finer choices. The request says its kind, its
  `EndReason*` and the sender.
- The newest handler runs first; one returning True dealt with the
  request (the program carries on, or it ended itself), False passes it
  on; if none dealt with it the program ends through `Halt` with the
  reason's status (130, 143, 129). A handler may do anything a thread
  may: take locks, write files, wait for children.
- The kinds that have a handler are taken (`TakeNotifications`), the
  others are left to the kernel, so a program without handlers - or
  with them for Ctrl-C only, asked to end - ends at once as it always
  did. Removing the last handler of a kind leaves it to the kernel
  again.
- The kernel stays in charge: a forced end ends the program whatever its
  handlers do, and a handler that has not returned within the grace
  period does not keep the next request from ending the program.

`Sys.TerminalResizes.SetTerminalResizeHandler(Handler)` runs a handler
with the terminal's new size on the same thread (`SIGWINCH`).
`Sys.EndRequests.HandleEndRequests(Handler, Mask)`, the older
single-handler form, goes through `Sys.Termination`. A program uses the
notification thread or reads its queue itself, not both.

**Coming from Unix or Windows.** The system has no signals for Pascal
programs; the usual patterns map onto handlers:

| Unix (`fpSignal`, `fpSigAction`) | Windows (`SetConsoleCtrlHandler`) | FreePascalOS |
|---|---|---|
| `SIGINT` | `CTRL_C_EVENT`, `CTRL_BREAK_EVENT` | `TerminationInterrupt` |
| `SIGTERM` | `CTRL_SHUTDOWN_EVENT`, `CTRL_LOGOFF_EVENT` | `TerminationTerminate` (the reason tells which) |
| `SIGHUP` | `CTRL_CLOSE_EVENT` | `TerminationHangUp` |
| `SIGWINCH` | (console buffer events) | `SetTerminalResizeHandler` |
| `SIGKILL` | `TerminateProcess` | cannot be caught (`kill -9`, `kill -f`) |
| `SIG_IGN` for `SIGINT` | a handler returning TRUE | a handler that returns True |

Unlike a Unix signal handler, the handler does not interrupt the main
thread (no async-signal-safety rules, no `EINTR` to retry: the main
thread's waits go on); like a Windows handler it runs on its own thread
and returns True when it handled the event. A Unix program that sets a
flag in its handler and checks it in its loop does the same here, and
wakes its loop if it waits (an event among its handles, or closing what
it blocks on). C programs keep their signals (see "C library and
toolchain").

**Who takes what.**

| Program | Takes | Does |
|---|---|---|
| any program with windows (libwindowing) | asked, service stop, shutdown, log off | closes every window no other window owns, as its close button would (`Windowing.EndRequests`; overridable with `OnEndRequested`): Notepad asks to save, a terminal window hangs its shell up |
| the desktop | the same | ends (its windows hold nothing) |
| the session manager | the same | ends the user's session as Log off does (reason shutdown or log off), then ends |
| the service manager | the same | stops every service in order, as at a shutdown, then ends |
| the interactive shell | the same | at its prompt (or once the running command is over): saves its history, ends its stopped jobs, ends with 143 |
| `notifytest --tidy-service` | the same | (a test service) writes the reason into a file and ends |

Ctrl-C and hang-ups are taken by none of these, so they behave as
before: the interactive shell ignores Ctrl-C and is ended by a hang-up
(129). `kill` (`Util.Commands.SendSignal`) asks: TERM (the default),
HUP and INT become end requests with the reasons asked, hang-up and
interrupt, so a program that takes none of them still ends with 143,
129 or 130; KILL (`kill -9`, `kill -f`) and the other ending signals
end the program at once whatever it takes; a negative PID asks a whole group
(`kill -TERM -- -PGID`), or with KILL ends every process of it
(`TerminateProcessGroup` in `Sys.ProcessList`, which looks again until
none is left). `pkill` and `timeout` send the same way.

`notifytest` (run by coretest) checks the program's own queue (empty,
an end request it sent itself waited for among other handles, a second
one merged into the first, bad reasons and processes), then children:
one that takes the request, waits for it among a timer and an event and
ends with its own status, having heard the reason and the sender;
requests it did not take ending it with 143, 129 and 130; a program
that takes nothing ending with 143; a group and a session asked as a
whole (each with its own status); a handler thread; an ordinary user
refused for root's process and its group; and, on a pseudo-terminal,
Ctrl-C taken by the foreground program and a new size told to it.
coretest also checks `kill`, `kill -9`, `-INT` and `-HUP` on programs
that take requests and programs that do not.

`terminationtest` (run by coretest) checks the handlers in copies of
itself: a handler of the terminate kind removing its run file and
ending with its own status (42); a program without handlers ending at
once (143), one asked for a kind it has no handler for (129), and one
whose handler was removed again (143); a forced end ending a program
with a handler without running it (137); a handler that hangs keeping
neither a forced end nor a second request after the grace period (130)
from ending its program, while a second request within it does
nothing; a handler that carries on, so a request after the grace
period is a new one it hears again; a handler that passes the request
on (143); a method as handler; and on a pseudo-terminal Ctrl-C and the
hang-up taken by handlers (42, 43) and a new size heard by a resize
handler. coretest also runs `kill` and `kill -f` on a program with a
handler (42, then 137 with its run file left behind).

## File attributes

Drivers may implement `SetAttributes` (mode, owner, group, modification and
access time), `CreateHardLink` and `GetFreeSpace`. ext2/3/4 and memory
volumes support all of them. FAT and exFAT map the mode onto the
read-only attribute, store times in their own resolution and refuse hard
links and owners other than the ones the mount options give (see "Owners
on FAT and exFAT").
Who may change what (the owner the mode, root the owner, the owner a group
of its own, anyone with write permission the times to now) is checked by
`FileSystem.Security.MayChangeAttributes` (a hook `Processes.Security`
installs) on the node being changed, with its volume's lock held, for
paths and handles alike: a check made apart from the change would let a
symbolic link swapped in between aim it at someone else's file. Likewise
exec, process creation and `CallLoadLibrary` open the program once
(`OpenProgramFile`, `OpenLibraryFile`), check that open file and load
from it, so a set-user-ID check cannot be spent on a different file (see
"Hardening: crafted programs and racing callers").
A per-process root directory implements `chroot`: paths are taken relative
to it and ".." never leads above it.

File information includes the volume a node is on (`VolumeNumber`: a
number each volume gets as it is mounted, never given to another until
the system starts again, so two paths are on one volume, and a rename
can move between them, exactly when their numbers are equal; `stat -c
%d`), and `AllocatedBytes`, the space a node takes on its
volume: for ext the inode's block count (512-byte units, or file system
blocks with the huge file flag), for FAT and exFAT the size rounded up to
whole clusters.

## Users and permissions

Every process has real, effective and saved user and group ids, up to 32
supplementary groups, a umask and a nice value (`TProcessCredentials`),
copied to its children. The first program runs as root (0:0, umask 022).
`SetUserIds` and `SetGroupIds` work like `setresuid`: root may set any id,
others only switch among their three current ones. `SetGroups` is for
root only. A program whose file has the set-user-ID (or set-group-ID) bit
runs with its owner (group) as effective and saved id; `su` and `passwd`
are installed that way and check passwords against salted SHA-256 hashes
in `/etc/shadow` (`Util.Passwords`).

**Account management.** `Util.AccountChanges` (libcoreutils) adds,
removes and changes accounts; `useradd [-c FULL-NAME] [-a] NAME` (the
password read twice from the terminal or standard input), `userdel [-r]
NAME`, `usermod [-c FULL-NAME] [-G GROUP,...] [-a] NAME` (root only) and
the system settings service (for the Control Panel) all use it, so the
same code changes the files however it is asked. A new user gets the
next id from 1000 free as both user and group id, a group of their own
(their primary group), `/home/NAME` (theirs, 0755), `/bin/sh` and their
password's salted hash; `-a` (or Administrator in the Control Panel)
puts them in `wheel`. A name is a small letter, then small letters,
digits, `_` and `-`, 31 at most; a full name holds no colon. Removing a
user takes their lines from the three files, their own group (unless
another user has it as theirs) and their place in other groups, and,
asked to, their home - only under `/home`. Root's account is never
removed. The files are written as settings are (`Util.AccountFiles`): all
of a file anew into `PATH.new`, its mode set before any text goes in
(0600 for `/etc/shadow`, so the hashes are never readable by others),
then renamed over the file, so a reader sees the old file or the new one
and a crash leaves one of them; whoever edits holds an exclusive lock
on `/etc` (only root can open it so), so useradd and the service take
turns. `passwd` writes the same way. `Util.Accounts` reads the files
again when their node, size or time changed (looked at once a second at
most, at once after an edit), so the session manager, which runs all
the time, logs in a user added after it started.

Root may start a program as another user: `TAbiProcessCreation.Identity`
names its user and group (real, effective and saved) and its
supplementary groups, which the kernel checks the program's execute
permission against. That is how `login`, the session manager and the
service manager start a user's programs while staying root themselves
(`Util.Logins` reads the account: the ids, the groups the user belongs
to in `/etc/group`, the home and the shell).

The VFS does not know about processes. `FileSystem.Security` holds two
hooks, installed by `Processes.Security` when the first program starts:
"may the caller have this access to a node with this owner, group and
mode" and "which owner, group and umask do nodes the caller creates get".
Kernel threads act as root and keep the driver defaults. The checks:

| Operation | Needs |
|---|---|
| each directory on a path | search (x) |
| open | read and/or write on the node (not if the open just created it) |
| create, remove, rename, link | write and search on the directory (both, for rename) |
| chmod | being the owner |
| chown | root; the owner may change the group to one of its own groups |
| set times | being the owner, or write permission when setting them to now |
| run a program | execute; root needs at least one x bit |

Root passes every check except the last. New nodes get the effective user
and group and mode 0666 (files) or 0777 (directories) less the umask; on
FAT and exFAT, which have no owners, only the mode is applied (no write
bit: the read-only attribute) and the owner comes from the mount
options. Refusals
from the mode bits are `ErrorAccessDenied` (13, "Permission denied");
refusals of chmod, chown, set-id calls and priorities are
`ErrorNotPermitted`.

## Named pipes

ext volumes can hold FIFO nodes (`NodeKindFifo`, inode type `S_IFIFO`,
directory entry type 5, no data blocks). Opening one does not give a file
handle: `Io.Pipes` keeps a registry of named pipes keyed by volume and node
number, so everyone who opens the node while an end is open shares one
pipe object, and the handle is a pipe read or write end. Opening one end
waits (alertably) until the other end is opened too, so a reader does not
see end of file before the first writer arrives.

## Objects for programs that work together

What a display server and its clients need from the kernel, as objects
behind handles (closed with `CallClose`, inherited, passed in messages):

- **Events** (`Objects.Events`): kernel events a program creates
  (`CallCreateEvent`, manual or automatic reset), sets and resets.
- **Semaphores** (`Objects.Semaphores`): kernel semaphores
  (`Kernel.Semaphores`) a program creates with a count and a limit
  (`CallCreateSemaphore`, 140), releases (`CallReleaseSemaphore`, 141:
  returns the count before, `ErrorOverflow` past the limit) and reads
  (`CallGetSemaphoreCount`, 142); a wait on the handle takes one,
  alone, among others or in a wait for all. libsystem has `CreateSemaphore`, `ReleaseSemaphore` and
  `GetSemaphoreCount` (`Sys.Objects`) and a `TSemaphore` class
  (`Sys.Semaphores`). A semaphore, like an event, mutex, section or
  timer, can be given a name and opened by it (see "The object
  namespace").
- **Mutexes** (`Objects.Mutexes`, calls 206-207): mutex events
  (`Kernel.MutexEvents`, an event kind `EventKindMutex`) a program makes
  (`CallCreateMutex`, owned at once with `MutexInitiallyOwned`) and
  takes by waiting on the handle, alone, among others or in a wait for
  all: the waiting thread becomes the owner; the owner may take it again
  (each take is a hold, `SignalCount`) and gives each back with
  `CallReleaseMutex` (returns the holds left; `ErrorNotPermitted` for a
  thread that does not own it). A mutex is available to a waiter when
  free or when it is the owner (`EventIsAvailableToLocked`), so waits for
  all work with it too. Each thread keeps a list of the mutexes it owns
  (`TThreadControlBlock.OwnedMutexes`); a user thread that ends holding
  any (`LeaveCurrentUserThread`) abandons them: each is freed and marked,
  and the wait that takes it next returns its index plus `WaitAbandoned`
  ($100), once. A mutex deleted while owned leaves its owner's list.
- **Timers** (`Objects.Timers`): an event signaled when a time comes,
  once or periodically (`CallSetTimer`), to well under a millisecond; a
  periodic timer counts each time from when the last was due, so
  lateness does not add up.
  Deleting or re-arming one stops it safely: it is marked first, so its
  call does not arm it again, taken off the timer queue, and its
  deferred call taken off its queue or waited for if a processor is
  running it (`CancelDeferredCall`), twice.
- **Sections** (`Objects.Sections`): zeroed pages to share, mapped with
  `CallMapHandle` into each process that holds a handle (each mapping
  takes a reference to every page, so the pages outlive the section's
  last handle while mapped).
- **Ports and channels** (`Processes.Channels`): a channel is a pair of
  connected ends; a message (up to 16 KiB and 8 handles) sent on one is
  queued at the other, at most 64 (then sending fails with
  `ErrorWouldBlock`: a server never waits for a slow client). The
  handles travel as references of their own (`TakeHandleReference`,
  which also counts a pipe end as open) and become handles of the
  receiver; a message never received gives them back. A server creates
  a named port (`CallCreatePort`); `CallConnectPort` makes a channel and
  leaves the other end waiting at the port for `CallAcceptConnection`.
  Receiving never waits: programs wait on the channel's handle. Each
  end knows who holds the other one (`CallGetChannelPeer`: the process,
  and its effective user and group, that connected, accepted, or made
  the pair), so a server can decide what a client may ask for.

`CallWaitForHandles` waits for the first of up to 64 handles to be ready,
with a timeout: an event or timer signaled, a semaphore's count above
zero (the wait takes one), a process or thread ended, a
pipe's read end or a channel readable (data, or the other end gone), a
pipe's write end writable (room, or no reader left), a port with a
connection waiting, a watch with change records waiting, a device with
input (a driver may keep a
`ReadyEvent`: `/dev/events` does, and a terminal's says a read would
not wait - a line read but not handed out, or typed input, in line
editing mode a whole line), or a device opened only for writing with
room (its `WritableEvent`: a pseudo-terminal's master side, with room
to type), a socket readable, an event descriptor readable (an event counter above
zero, a timer descriptor gone off, a signal descriptor with a signal
waiting, an event poll with ready entries, a watch group with records).
A file, and a device whose driver keeps no
such event, is always ready (one event signaled from the start and
never reset), as poll says of files elsewhere: a read of it waits for
no one else. Each stands for a notification event kept
in step with the object (pipes gained `Readable` and `Writable` events
for this, apart from the synchronization events their readers and
writers wait on; a terminal updates its events under a lock of its own,
so two updates at once cannot leave it set the wrong way). The wait is
alertable, so ending or stopping the process ends it.

With the `WaitForAll` flag it waits until all of the handles are ready
at the same time, with the same timeout and alerts. As in other systems
with this kind of wait, the wait is satisfied atomically: a signaled
automatic reset event or timer is not consumed while the others are not
ready (another waiter may take it meanwhile), and once all are, they are
all consumed together, in one step.

Underneath is waiting on several kernel events (`WaitForAnyEvent`,
`WaitForAllEvents`): a waiting thread is linked into each event's
waiters by a wait block (on its stack, naming its event), and the first
event to release it takes all its blocks off and records which one it
was; timeouts and alerts take them off the same way. A single wait is
the same with one block. Signaling an event releases its waiters in
order while it stays signaled: one waiting for any is released at once;
one waiting for all only if every one of its events is signaled, which
then consumes the synchronization events among them; the others stay
queued.

`Sys.Objects` in libsystem wraps all of it (`WaitForAllHandles` for
the wait for all), with `CallChannel` for a request and its reply.
`ipctest` (run by coretest) checks every object, the waits and timeouts,
the wait for all (an automatic reset event consumed only once all are
ready, two timers due at different times), timers at 5 and 15 ms
periods and short sleeps against the uptime, a pipe's write end
becoming writable once the reader drains it, waiting on the console,
and a section shared with a second process: it
starts itself as a child that connects to its port, receives the section
and an event in a message, changes the section and signals the event.
