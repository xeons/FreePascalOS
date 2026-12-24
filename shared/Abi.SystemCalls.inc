{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  The system call interface: call numbers, flags, error codes and record
  layouts (see Abi.SystemCalls for the calling convention).

  Included by the unit Abi.SystemCalls, and directly by the user System
  unit (rtl/fpc), which cannot use other units.
}
const
  { --- Call numbers ---------------------------------------------------- }

  CallExit = 0;
  CallWrite = 1;
  CallRead = 2;
  CallOpen = 3;
  CallClose = 4;
  CallSeek = 5;
  CallGetHandleInformation = 6;
  CallGetPathInformation = 7;
  CallReadDirectory = 8;
  CallCreateDirectory = 9;
  CallRemove = 10;
  CallRename = 11;
  CallCreateSymbolicLink = 12;
  CallReadSymbolicLink = 13;
  CallSetFileSize = 14;
  CallGetCurrentDirectory = 15;
  CallSetCurrentDirectory = 16;
  { (Length, Flags): Length bytes of fresh zeroed memory (whole pages);
    returns its address. Flags: 0, or AllocateForThread. }
  CallAllocateMemory = 17;
  { (Address): frees memory from CallAllocateMemory, CallReserveMemory
    (the whole reservation, committed or not) or CallMapHandle; Address
    is the start the call returned. }
  CallFreeMemory = 18;
  CallCreateProcess = 19;
  CallWaitForProcess = 20;
  CallGetProcessId = 21;
  CallCreatePipe = 22;
  CallDuplicateHandle = 23;
  CallSleep = 24;
  { (Which): TimeWallClock (Unix time), TimeUptimeMilliseconds or
    TimeUptimeNanoseconds (timing ping replies). }
  CallGetTime = 25;
  CallLoadLibrary = 26;
  CallFindSymbol = 27;
  CallGetSystemInformation = 28;
  { (Path, InformationAddress): the volume Path is on
    (TAbiVolumeInformation). }
  CallGetVolumeInformation = 29;
  CallSync = 30;
  CallGetHandleKind = 31;
  CallListVolumes = 32;
  CallSetPathAttributes = 33;
  CallCreateHardLink = 34;
  CallTerminateProcess = 35;
  CallSetRootDirectory = 36;
  CallControlHandle = 37;
  CallSetInterruptIgnored = 38;
  CallGetProcessGroup = 39;

  { Threads and thread synchronization (40-49). }
  { (Entry, Argument, StackSize): starts a thread of the calling process
    at Entry with Argument in the first argument register and a stack of
    StackSize bytes (0 = default). Returns a thread handle. }
  CallCreateThread = 40;
  { (ExitCode): ends the calling thread; the last thread to end ends the
    process. Never returns. }
  CallExitThread = 41;
  { (Handle, TimeoutMilliseconds or InfiniteWait, ExitCodeAddress): waits
    for the thread to end and stores its exit code (a LongInt). }
  CallWaitForThread = 42;
  { (Address): sets the calling thread's thread pointer (%fs base). }
  CallSetThreadPointer = 43;
  { (Handle): the id of the thread behind a thread handle, or of the
    calling thread for CurrentThreadHandle. }
  CallGetThreadId = 44;
  { (Address, ExpectedValue, TimeoutMilliseconds or InfiniteWait): if the
    32-bit value at Address still equals ExpectedValue, sleeps until
    CallWakeAddress wakes it, the timeout passes (ErrorTimedOut) or the
    process is asked to end (ErrorInterrupted). Returns ErrorBusy at once
    if the value differs. }
  CallWaitOnAddress = 45;
  { (Address, Count): wakes up to Count threads waiting on Address;
    returns how many were woken. }
  CallWakeAddress = 46;
  { (Handle or CurrentThreadHandle): suspends the thread at its next safe
    point (a system call or interrupt returning to it) until it is
    resumed as often as it was suspended; returns the previous suspend
    count. A system call it was waiting in runs again afterwards. }
  CallSuspendThread = 47;
  { (Handle): undoes one suspension; returns the previous count. }
  CallResumeThread = 48;
  { (Handle, ExitCode): ends another thread of the process at its next
    safe point, as if it had called CallExitThread. }
  CallTerminateThread = 49;

  { Users, permissions, process information and priorities. }
  CallListProcesses = 50;
  CallGetCredentials = 51;
  CallSetUserIds = 52;
  CallSetGroupIds = 53;
  CallSetGroups = 54;
  CallSetUmask = 55;
  CallGetPriority = 56;
  CallSetPriority = 57;
  CallCreateFifo = 58;

  { Job control. A target is a process id (> 0), a process group (its
    negation) or the caller's own group (0); the calls return how many
    processes they stopped or continued. }
  CallStopProcesses = 59;
  CallContinueProcesses = 60;
  { (Handle, TimeoutMilliseconds or InfiniteWait): like CallWaitForProcess,
    but also returns WaitStatusStopped, once, when the process stops. }
  CallWaitForProcessChange = 61;

  { Processor affinity of a process (0 means the caller): the mask of the
    processors its threads may run on, bit N for processor N, limited to
    the processors that run. Setting needs the same right as
    CallSetPriority, and a mask with no running processor is refused. }
  CallGetAffinity = 62;
  CallSetAffinity = 63;

  { Thread priorities: an offset (-15 .. 15) from the priority the
    process's nice value gives. (Handle or CurrentThreadHandle, Offset);
    only root may raise a thread above its process. CallGetThreadPriority
    returns the offset plus ThreadPriorityOffsetBias, so it is never
    negative. }
  CallSetThreadPriority = 64;
  CallGetThreadPriority = 65;

  { (Handle, ChangesAddress): like CallSetPathAttributes, for the file
    behind a handle (TAbiAttributeChanges). }
  CallSetHandleAttributes = 66;

  { Processor exceptions in user mode (an access violation, a division by
    zero, ...). (Address): the process's exception dispatcher, 0 for
    none. With one, a thread that raises an exception continues at
    Address with RDI pointing at a TAbiExceptionRecord on its stack
    (below the 128 byte red zone), as if called; the dispatcher must not
    return. Without one, or if the record does not fit on the stack, the
    process ends with status ExitStatusException. A stack overflow is
    passed on like the others, as long as the stack's reserve is armed. }
  CallSetExceptionDispatcher = 67;
  { (): the dispatcher has taken over the record. A thread raising an
    exception again before this ends the process: its dispatcher failed. }
  CallExceptionDispatched = 68;
  { (ContextAddress): continues the calling thread with the registers of
    a TAbiContext (an exception's, possibly changed), like NtContinue.
    Does not return; fails with ErrorInvalidArgument if the context does
    not lead back into user memory. Of RFLAGS only the arithmetic flags
    and the direction flag are taken. The floating point and vector
    registers are left as they are (CallContinueWithState puts them back
    too). }
  CallContinue = 69;
  { (Action): shuts the system down: ShutdownPowerOff, ShutdownReboot or
    ShutdownHalt. Root only (ErrorNotPermitted). Every process is asked
    to end, the file systems are written out, then the machine powers
    off (ACPI S5), resets or halts. Returns 0 once it has started. }
  CallShutdown = 70;
  { (Way, WakeAfterMilliseconds): suspends and returns once the machine
    woke: 0, or
    ErrorUnsupported (no S3 when asked for RAM), ErrorBusy,
    ErrorInvalidArgument. Way: SuspendWayAbiAutomatic (0: suspend to
    idle when the firmware asks for modern standby or has no S3, to RAM
    otherwise), SuspendWayAbiRam (ACPI S3) or SuspendWayAbiIdle
    (suspend to idle). WakeAfterMilliseconds (suspend to idle only; 0:
    none) wakes it by a timer, for tests. Root only. }
  CallSuspend = 71;
  SuspendWayAbiAutomatic = 0;
  SuspendWayAbiRam = 1;
  SuspendWayAbiIdle = 2;
  { (Handle, Offset, Length, Flags): maps Length bytes at Offset (page
    aligned) of what Handle stands for into the program: a device
    offering memory (/dev/display: the framebuffer; writable if the
    handle was opened for writing, Flags ignored), a section, or a
    regular file opened for reading (Length 0: to its end; Flags Map*:
    read-only shared by default, MapPrivate for copy on write, which
    MapWritable makes writable; MapExecutable). The file's pages are
    read when first touched and shared with every other mapping of it
    and with read(). A shared mapping is writable (MapWritable without
    MapPrivate) only through a handle opened for writing
    (ErrorAccessDenied otherwise): what is written reaches the file
    (CallSyncMemory, unmapping, sync, or within seconds). Returns the
    address. Unmapped with CallFreeMemory. ErrorUnsupported if the
    handle has no memory to map. }
  CallMapHandle = 72;

  { --- Objects for programs that work together ---------------------------
    Events, timers, sections, ports and channels are objects behind
    handles, like files: closed with CallClose, passed to children and in
    messages. }

  { (Flags: EventManualReset, EventSignaled): a new event. A manual reset
    event stays signaled until reset and releases every waiter; an
    automatic reset one releases one waiter and resets itself. }
  CallCreateEvent = 73;
  { (Handle): signals or resets an event. }
  CallSetEvent = 74;
  CallResetEvent = 75;
  { (Flags: TimerManualReset): a new timer, not armed. }
  CallCreateTimer = 76;
  { (Handle, DueMilliseconds, PeriodMilliseconds): arms the timer: its
    event is signaled once due, then every Period (0: once), each time
    counted from the last due time. Due 0 stops it. Timers keep to well
    under a millisecond. }
  CallSetTimer = 77;
  { (HandlesAddress, Count, TimeoutMilliseconds or InfiniteWait, Flags):
    waits until one of Count handles (Int64s) is signaled and returns its
    place in the list. Signaled means: an event or timer signaled (an
    automatic reset one is consumed), a process or thread ended, a pipe's
    read end or a channel has something to read (or its other end is
    gone), a pipe's write end has room (or no reader is left), a port
    has a connection waiting, a device has input (/dev/events, and the
    console when a read would not wait). With WaitForAll in Flags, waits
    until all of them are signaled at the same time and returns 0; the
    automatic reset ones are consumed only then, all together.
    ErrorTimedOut, ErrorInterrupted, ErrorUnsupported (a handle that
    cannot be waited on). At most MaximumWaitHandles. }
  CallWaitForHandles = 78;
  { (Length): a new section: Length bytes of zeroed memory to share,
    mapped with CallMapHandle (offset and length within it, page
    aligned) into every process holding a handle to it. }
  CallCreateSection = 79;
  { (NameAddress): a port others connect to by its name (up to
    MaximumPortNameLength characters). ErrorExists if the name is taken. }
  CallCreatePort = 80;
  { (NameAddress): connects to a port: one end of a new channel, whose
    other end waits at the port to be accepted. ErrorNotFound;
    ErrorBusy when MaximumPendingConnections wait there already. }
  CallConnectPort = 81;
  { (PortHandle): the end of the oldest connection waiting at the port,
    or ErrorWouldBlock. }
  CallAcceptConnection = 82;
  { (HandlesAddress): two connected channel ends, as two Int64s. }
  CallCreateChannel = 83;
  { (Channel, MessageAddress): sends a TAbiMessage: Length bytes at Data
    and HandleCount handles at Handles (they stay the sender's too).
    ErrorWouldBlock if the other end has MaximumQueuedMessages waiting,
    ErrorBrokenPipe if it is gone. }
  CallSendMessage = 84;
  { (Channel, MessageAddress): receives the oldest message into a
    TAbiMessage's buffers (Length and HandleCount are their capacities on
    the way in, what arrived on the way out; the handles are new handles
    of the receiver). Returns the length. ErrorWouldBlock if there is
    none, ErrorBrokenPipe if none will come, ErrorMessageTooLong if it
    does not fit (Length and HandleCount then say what it needs). }
  CallReceiveMessage = 85;

  { (TerminalAddress, Size): a new pseudo-terminal: a terminal like the
    console (/dev/ptsN) for programs, and its master side for the
    program that shows it (a terminal window). Fills a
    TAbiPseudoTerminal with two handles to the master side - one to read
    what programs write to the terminal, one to write what is typed -
    a handle to the terminal itself (to give a child as its standard
    handles) and N. Size is the window size, rows shl 16 or columns (0
    for 25 by 80). Closing every handle to the master side hangs the
    terminal up: its readers get end of file and the processes it
    controls are ended (status 129). ErrorBusy when every
    pseudo-terminal is taken. }
  CallCreatePseudoTerminal = 86;

  { --- Startup, services and sessions ------------------------------------ }

  { (BufferAddress, Capacity): copies the kernel's command line (the
    options the loader read from options.txt) into the buffer, at most
    Capacity - 1 characters ended by a zero, and returns the whole
    line's length (more than was copied when it did not fit). Anyone
    may read it. }
  CallGetKernelOptions = 87;
  { (Channel, PeerAddress): who holds the other end of a channel: fills
    a TAbiChannelPeer with the process (and its user, group, session and
    name, as they were) that connected to the caller's port, or that accepted the
    caller's connection, or that made the pair. ErrorNotFound while a
    connection waits to be accepted. }
  CallGetChannelPeer = 88;
  { (SessionId, ExitCode): asks every process of a session (see
    ProcessNewSession) but the caller to end, as CallTerminateProcess
    would each; returns how many were asked. A process the caller may
    not end is skipped. }
  CallTerminateSession = 89;
  { (): makes the caller the process a shutdown waits for (the service
    manager): returns an event handle signaled when a shutdown starts
    (the power button, CallShutdown, the debug shell). The shutdown then
    waits up to ShutdownCoordinatorSeconds for the caller to end before
    it asks every other process to end. Root only; ErrorBusy while
    another living process has taken it. }
  CallWatchShutdown = 90;

  { --- Notifications -------------------------------------------------------
    The system tells a process things through its notification queue,
    which it waits on with the pseudo-handle NotificationsHandle among
    its other handles (CallWaitForHandles: ready while a notification
    waits) and reads with CallReceiveNotification. A process takes only
    the notifications it selects; for the others the system acts for it
    (see CallRequestEnd). }

  { (Mask): the notifications the process takes itself (Notify*), in
    place of the ones it took; returns the previous mask. A new program
    starts with none. }
  CallSelectNotifications = 91;
  { (NotificationAddress, Flags): takes the oldest notification into a
    TAbiNotification. ErrorWouldBlock if none waits. Taking an end
    request answers it (see CallAnswerEndRequest), unless Flags has
    ReceiveHoldsEndRequest. }
  CallReceiveNotification = 92;
  { (TargetKind, TargetId, Reason): asks a process (EndTargetProcess,
    TargetId 0: the caller), every process of a group (EndTargetGroup)
    or of a session (EndTargetSession) to end, for Reason (EndReason*).
    A process that selected the reason's Notify* bit is sent an
    end-requested notification and decides itself what to do (the
    sender may end it outright later, as the service manager does after
    a service's stop timeout); any other is ended at once with the
    reason's status (EndStatusOf: 143, 129 for a hang-up, 130 for an
    interrupt), as it always was. Groups and sessions leave the caller
    out. Returns how many were asked; ErrorNoSuchProcess for none,
    ErrorNotPermitted if all of them belong to another user (root may
    ask anyone). A process that took the reason but has left an earlier
    end request unanswered for EndRequestGraceMilliseconds or more (a
    program that never reads its queue, a handler that hangs) is not
    asked again: it is ended at once, with the reason's status, as if
    it had not taken it. }
  CallRequestEnd = 93;
  { (): the end requests the caller has taken are answered: it heard them
    and lives on, so the next one is a new request with a grace period of
    its own. Taking a request with CallReceiveNotification answers it;
    a thread that runs handlers takes it with ReceiveHoldsEndRequest and
    answers once they returned, so that a handler that hangs leaves the
    request unanswered. Returns ErrorNone. (Numbered after the rest.) }
  CallAnswerEndRequest = 275;

  { The pseudo-handle of the calling process's notification queue, for
    CallWaitForHandles. }
  NotificationsHandle = -2;

  { Flags of CallReceiveNotification: an end request taken stays
    unanswered until CallAnswerEndRequest. }
  ReceiveHoldsEndRequest = $01;
  { How long an end request a process took may stay unanswered before
    the next request for it ends it at once (a second Ctrl-C, a second
    kill). }
  EndRequestGraceMilliseconds = 3000;

  { TAbiNotification.Kind }
  { Something asks the process to end: Reason says who or why. }
  NotificationEndRequested = 1;
  { The size of the process's controlling terminal changed while the
    process was in its foreground group: Value is rows shl 16 or
    columns. Nothing happens for processes that do not select it. }
  NotificationTerminalResized = 2;
  { A process was ended because memory ran out: Value is its id, the
    sender 0 (the system). Sent to every process that selected it (a
    desktop shows it). }
  NotificationProcessEndedForMemory = 3;

  { Reasons of an end request (TAbiNotification.Reason). }
  { Someone asked (kill, the default). }
  EndReasonAsked = 1;
  { The service manager stops the service the process belongs to. }
  EndReasonServiceStop = 2;
  { The system is shutting down. }
  EndReasonShutdown = 3;
  { The user logs off: the process's session ends. }
  EndReasonLogOff = 4;
  { The process's controlling terminal hung up. }
  EndReasonHangUp = 5;
  { Ctrl-C on the process's controlling terminal (the foreground group). }
  EndReasonInterrupt = 6;
  HighestEndReason = 6;

  { Bits of CallSelectNotifications: an end request for each reason
    (1 shl the reason), and the terminal's size. }
  NotifyEndAsked = $0002;
  NotifyEndServiceStop = $0004;
  NotifyEndShutdown = $0008;
  NotifyEndLogOff = $0010;
  NotifyEndHangUp = $0020;
  NotifyEndInterrupt = $0040;
  { The requests that come from people and the system rather than from
    a terminal: what a program with windows takes. }
  NotifyEndRequests = NotifyEndAsked or NotifyEndServiceStop or NotifyEndShutdown or NotifyEndLogOff;
  NotifyTerminalResized = $10000;
  NotifyProcessEndedForMemory = $20000;
  NotifyEverything = NotifyEndRequests or NotifyEndHangUp or NotifyEndInterrupt or NotifyTerminalResized;

  { Targets of CallRequestEnd. }
  EndTargetProcess = 0;
  EndTargetGroup = 1;
  EndTargetSession = 2;

  { The status of a process ended because it did not take an end
    request: 128 plus the Unix signal's number (TERM, HUP, INT). }
  EndStatusRequested = 143;
  EndStatusHangUp = 129;
  EndStatusInterrupted = 130;

  { --- Watching files and folders for changes ------------------------------ }

  { (PathAddress, Flags): a watch on the folder or file at Path: a handle
    that is ready (CallWaitForHandles) while change records wait in it.
    Flags choose what is reported (WatchNames, WatchContents,
    WatchAttributes; at least one) and WatchSubtree, which also reports
    changes in every folder below a watched folder. Records about the
    watched item itself (removed, moved, its volume gone) and the
    overflow record always come. Watching needs read permission on the
    item. "/volumes" is the list of volumes: a watch on it reports a
    volume arriving (WatchChangeCreated) and going away
    (WatchChangeRemoved). ErrorNotFound, ErrorAccessDenied,
    ErrorUnsupported (/dev). }
  CallCreateWatch = 94;
  { (Handle, BufferAddress, Capacity): moves the oldest change records
    that fit into the buffer, one TAbiWatchRecord after another, and
    returns how many bytes they take. Never waits: ErrorWouldBlock if
    there is none; ErrorMessageTooLong if the first does not fit. }
  CallReadWatch = 95;

  { --- Processor time and memory: what a task manager shows ----------------- }

  { (BufferAddress, Capacity): describes the running processes, one
    TAbiProcessDetails each, as many as fit in Capacity records; returns
    how many processes there are (more than Capacity: call again with
    room for them). Anyone may list every process; the command line of
    another user's process is shown only to root (the others get it
    empty, with ProcessDetailsCommandLineHidden). }
  CallListProcessDetails = 96;
  { (UsageAddress): the system's processor time and memory, as a
    TAbiSystemUsage. }
  CallGetSystemUsage = 97;

  { --- The clock, the time zone and the keyboard ----------------------------
    Settings of the machine that the kernel keeps for everyone: anyone
    may read them, only root may change them (ErrorNotPermitted). The
    system settings service (userland/system/systemsettings) gives the kernel
    the remembered ones at start. }

  { (UnixTime): sets the wall clock to UnixTime (seconds since
    1970-01-01 00:00:00 UTC) and writes it to the battery backed clock,
    which holds UTC. Root only. }
  CallSetWallClock = 98;
  { (BufferAddress, Capacity): copies the name of the system's time zone
    (TimeZoneNameCapacity at most, with its #0; "UTC" until one is set):
    the zone local times are shown in, by the time zone database of
    libsystem (Sys.TimeZones). Returns the name's length. }
  CallGetTimeZone = 99;
  { (NameAddress): the system's time zone from now on. The kernel does
    not know the zones; it keeps the name for programs to read. Root
    only; ErrorInvalidArgument for an empty or too long name. }
  CallSetTimeZone = 100;
  { (SettingsAddress): the keyboards' layout and key repeat, as a
    TAbiKeyboardSettings. }
  CallGetKeyboardSettings = 101;
  { (SettingsAddress): a new layout, switching keys and key repeat for
    every keyboard (the console's and the display server's input alike).
    Root only; ErrorNotFound for a layout no slot holds
    (CallLoadKeyboardLayout loads them), ErrorInvalidArgument for
    switching keys out of range; the repeat is kept within its range. }
  CallSetKeyboardSettings = 102;
  { (Index, LayoutAddress): the layout in slot Index (from 0) as a
    TAbiKeyboardLayout; ErrorNotFound for an empty slot or past the last
    (MaximumKeyboardLayoutSlots). With no slot loaded, slot 0 is the
    kernel's own US layout. }
  CallDescribeKeyboardLayout = 103;

  { 104-124: networking (sockets, interfaces, routes, statistics), in
    Abi.Networking.inc. }

  { (NameAddress): the machine's node name (its host name, which
    CallGetSystemInformation reports) from now on: 1 to 63 letters,
    digits, hyphens and dots, starting with a letter or digit. Root
    only; ErrorInvalidArgument for another name. }
  CallSetNodeName = 124;

  { 125: CallWatchNetworkChanges, 126: CallGetNetworkStatistics and 127:
    CallListNeighbors, in Abi.Networking.inc. }

  { (DescriptionAddress): what the processor is, as a
    TAbiProcessorDescription: its maker and model as the processor tells
    them (CPUID on x86-64, MIDR_EL1 on AArch64, which user mode cannot
    read there). }
  CallGetProcessorDescription = 128;

  { (BufferAddress, Capacity): what machine this is, as its maker names
    it ("Raspberry Pi 5 Model B Rev 1.0": the device tree's model, or the
    Raspberry Pi firmware's board), into the buffer, at most Capacity - 1
    characters ended by a zero; returns the whole model's length (0 when
    it is not known, as on PCs for now). Anyone may read it. }
  CallGetMachineModel = 129;

  { --- Limits of a process ---------------------------------------------- }

  { (ProcessId, ResourcesAddress): what the process (0: the caller)
    holds against its limits, as a TAbiProcessResources: its regions
    (ranges of its address space: program and library segments, stacks,
    allocations, mappings), handles, threads and memory. Anyone may ask
    about any process; ErrorNotFound if none has that id. }
  CallGetProcessResources = 130;
  { (Limit, Value): sets one of the caller's limits (ProcessLimit*),
    which the processes it starts inherit. Lowering is always allowed
    (what is already there stays); raising above the default needs root
    (ErrorNotPermitted). ErrorInvalidArgument above the limit's ceiling
    or for an unknown limit. Returns the previous value. }
  CallSetProcessLimit = 131;

  { --- Semaphores (140-147) ---------------------------------------------- }

  { (InitialCount, Limit): a new semaphore, a handle like an event's: a
    count between 0 and Limit (1 to MaximumSemaphoreLimit). It is
    signaled while the count is above zero, and a wait it ends
    (CallWaitForHandles, alone, among others or with WaitForAll) takes
    one. ErrorInvalidArgument for a count or limit out of range. }
  CallCreateSemaphore = 140;
  { (Handle, ReleaseCount): gives back ReleaseCount (at least 1),
    releasing waiters in the order they came. Returns the count before;
    ErrorOverflow (and no change) if the count would pass the limit. }
  CallReleaseSemaphore = 141;
  { (Handle): the semaphore's count now. }
  CallGetSemaphoreCount = 142;
  { 143-147: reserved for more synchronization objects. }

  { --- Crash reports ---------------------------------------------------- }

  { (BufferAddress, Capacity): the caller's loaded modules - the program
    and its libraries, in load order - as up to Capacity
    TAbiModuleInformation records; returns how many there are (which may
    be more than Capacity). The runtime's crash reports name them, so the
    addresses in a report can be symbolized wherever the modules were
    loaded (scripts/symbolize.py). }
  CallGetProcessModules = 136;

  { --- Thread names and libraries loaded at run time (148-151) ------------ }

  { (ThreadId or CurrentThreadHandle, NameAddress): names a thread of the
    calling process (by its id, as CallGetThreadId gives it), as hang
    reports, the debug shell, ps and the task manager show it. At most
    ThreadNameCapacity - 1 characters are kept; an empty name gives the
    thread its process's name again. ErrorNotFound if the process has
    no thread with that id. }
  CallSetThreadName = 148;
  { (ProcessId (0: the caller), BufferAddress, Capacity): describes the
    threads of a process, one TAbiThreadDetails each, as many as fit in
    Capacity records; returns how many there are. Anyone may list any
    process's threads; ErrorNotFound if no process has that id. }
  CallListThreads = 149;
  { (ModuleHandle, AddressOfTAbiModuleTls): the thread-local storage of
    a library loaded with CallLoadLibrary after the program started (a
    module whose TLS module id carries TlsDynamicModuleTag): where its
    initialization image is and how large and aligned each thread's
    block must be. The user runtime makes a thread's block the first
    time the thread touches the library's thread-local variables.
    ErrorNotFound for a module without thread-local storage. }
  CallGetModuleTls = 150;
  { (ModuleHandle, AddressOfTAbiModuleInitializers): the initializers
    (DT_INIT, then DT_INIT_ARRAY, dependencies first) and finalizers
    (DT_FINI_ARRAY backwards, then DT_FINI, in the reverse order) of the
    libraries that CallLoadLibrary loaded for ModuleHandle, given once:
    they are copied into the record's arrays and forgotten, so a second
    call gets none. The user runtime calls the initializers before
    LoadLibrary returns and the finalizers when the program exits.
    ErrorMessageTooLong (with the counts filled in, nothing given) if an
    array is too small. }
  CallTakeModuleInitializers = 151;

  { --- Power, idle and time (152-159) ------------------------------------- }

  { (Which, TimeAddress): the time to the nanosecond, as a
    TAbiPreciseTime: TimeWallClock (since 1970-01-01 00:00:00 UTC) or
    TimeUptimeNanoseconds (since start, never going back, not counting
    suspend to RAM). ErrorInvalidArgument for another Which. }
  CallGetPreciseTime = 152;
  { (OffsetNanoseconds, Flags, RemainingAddress): moves the wall clock
    by OffsetNanoseconds (signed): at once (written to the battery
    backed clock too), or with AdjustGradually by running it 0.05 %
    fast or slow until it has moved that far (never jumping or going
    back), replacing what was left of an earlier adjustment. With
    AdjustQueryOnly nothing changes. If RemainingAddress is not 0, the
    Int64 there gets what a gradual adjustment still has to move.
    Root only, except for a query (ErrorNotPermitted). }
  CallAdjustWallClock = 153;
  { (InformationAddress): the processors' power: idle states, clock
    interrupts, clock rate and limits, as a TAbiProcessorPower. }
  CallGetProcessorPower = 154;
  { (BufferAddress, Capacity): the thermal zones (ACPI's, the Raspberry
    Pi's processor temperature) as up to Capacity TAbiThermalZone
    records; returns how many there are (more than Capacity: only
    Capacity were written). }
  CallListThermalZones = 155;
  { (BufferAddress, Capacity): the batteries (ACPI control method
    batteries) as up to Capacity TAbiBattery records; returns how many
    there are. }
  CallListBatteries = 156;
  { (InformationAddress): a laptop's platform as a TAbiPlatformState:
    the lid, the AC adapter, the backlight, and what its embedded
    controller reports (battery health, the charge limit, fans and
    temperatures). Anyone may read it. }
  CallGetPlatformState = 157;
  { (Level): the backlight's level, 0 to BacklightLevelScale, set by the
    backlight's thread soon after (the level read back is the one
    wanted). Anyone may, as anyone at the machine could press its
    brightness keys. ErrorNotFound without a backlight that can be set. }
  CallSetBacklight = 158;
  { (Control, Value): one of the platform's controls (PlatformControl*).
    Root only (ErrorNotPermitted); ErrorNotFound where the machine has
    no such control, ErrorInvalidArgument for a value out of range. }
  CallSetPlatformControl = 159;

  { --- Virtual memory (160-167) --------------------------------------------- }

  { (Length, Flags): reserves Length bytes (whole pages) of address space
    without memory; returns its address. Nothing there may be touched
    until committed. Flags: 0. Freed, all of it, with CallFreeMemory. }
  CallReserveMemory = 160;
  { (Address, Length, Protection): commits the pages of [Address,
    Address + Length), which must lie in one reservation or allocation,
    with a Memory* protection: they are counted against the commit
    limit (ErrorOutOfMemory past it) and filled with zeros when first
    touched. Committed pages only get the new protection. }
  CallCommitMemory = 161;
  { (Address, Length): decommits those pages: their memory goes, they
    stay reserved and may not be touched until committed again. }
  CallDecommitMemory = 162;
  { (Address, Length, Protection): changes the protection of committed
    pages (of reservations, allocations and file mappings) and returns
    the previous protection of the first. Writable and executable at
    once is refused (ErrorAccessDenied), and so is executable without
    MemoryPolicyAllowDynamicCode. }
  CallProtectMemory = 163;
  { (Address, InformationAddress): describes the address as a
    TAbiMemoryInformation: the run of pages around it that are alike. }
  CallQueryMemory = 164;
  { (Flags): MemoryPolicy* for the calling process (not inherited);
    returns the previous flags. }
  CallSetMemoryPolicy = 165;
  { (Address, Length): madvise MADV_DONTNEED: the pages of
    [Address, Address + Length) (allocations and file mappings) give up
    what they hold, keeping their protection and commitment: anonymous
    and private copy on write pages read zeros, or the file again, when
    next touched; a shared file mapping's pages are dropped from this
    mapping only (the file keeps what was written). ErrorOutOfMemory
    where nothing is mapped (Linux's ENOMEM); images, the main stack and
    device memory: ErrorInvalidArgument. }
  CallDiscardMemory = 166;
  { 167 is kept for this group. }

  { --- Memory pressure and storage -------------------------------------- }

  { (PathAddress): discards all the free space of the volume holding the
    path (fstrim): the disk is told that its free blocks hold nothing.
    Root only (ErrorNotPermitted). Returns the bytes discarded;
    ErrorUnsupported if the volume is read-only, its disk cannot discard
    or its file system cannot walk its free space. }
  CallTrimVolume = 168;
  { (StatisticsAddress): the block cache as a TAbiBlockCacheStatistics.
    Anyone may ask. }
  CallGetBlockCacheStatistics = 169;
  { (PressureAddress): free memory against its watermarks, what the
    caches gave back and the processes ended for want of memory, as a
    TAbiMemoryPressure. Anyone may ask. }
  CallGetMemoryPressure = 170;
  { 171 is kept for this group. }

  { --- Mounting volumes and file times (172-175) -------------------------- }

  { (RequestAddress, Flags): with Flags 0, mounts a volume as a
    TAbiMountRequest says: a
    disk partition (Source "/dev/disk1p2" or "disk1p2"), a volume on the
    list (Source "/volumes/NAME") or a new memory volume (FileSystemType
    "tmpfs"), at the directory Target, with the mount options of Options
    ("ro,noexec,uid=1000,umask=022,size=64m", see FileSystem.MountOptions
    in the kernel). A volume already on the list takes the new options
    (a read-only one stays read-only) and is mounted at Target; an empty
    Target only mounts it (at /volumes/NAME). Root only
    (ErrorNotPermitted). ErrorInvalidArgument for an option it does not
    know, ErrorNotFound for no such device or folder, ErrorBusy if the
    volume is mounted at a directory already, Target is the root of the
    namespace or the device's last volume still has open files (on the
    root of a mount, the new mount is stacked on it and covers it),
    ErrorUnsupported if no file system on the device is known.
    Mounts belong to the caller's mount namespace (ProcessNewMountNamespace).
    Flags (Mount*) ask for something else instead:
      MountBind: shows the folder Source at the directory Target too (a
        bind mount; with MountRecursive the mounts inside come along);
        ErrorInvalidArgument for an unbindable Source. Of Options, ro,
        noexec and nosuid apply to this mount alone.
      MountRemount: the volume whose root Target is takes Options,
        read-only switched either way: ErrorBusy making it read-only
        while files are open for writing, ErrorReadOnly (or
        ErrorUnsupported) where it cannot be made writable.
      MountRemount and MountBind: the mount whose root Target is (a
        volume's own or a bind mount) takes ro, noexec and nosuid of
        Options as flags of its own, the volume left alone; ErrorBusy
        making it read-only while files of the volume are open for
        writing.
      MountMove: the mount whose root Source is moves to the directory
        Target, with what is mounted inside it; ErrorInvalidArgument
        if Target is inside it, or either side lies in a shared mount.
      MountMakeShared, MountMakeSlave, MountMakePrivate,
        MountMakeUnbindable (one of them): the propagation of the mount
        whose root Target is (with MountRecursive of the mounts inside
        too), as on Linux.
      MountNewNamespace: the caller gets a copy of its mount namespace
        (Source and Target unused); ErrorInvalidArgument while the
        caller has other threads (they would go on in the old one; as
        Linux refuses unshare(CLONE_NEWNS) to a process sharing its
        file system information).
      MountWritePolicy: whether the format named by FileSystemType
        ("ntfs"), one read-only by default, may be written: Options
        "rw" allows it (the volumes held read-only for it become
        writable, as far as each is safe to write), "ro" stops it
        again for volumes mounted later (FileSystem.WritePolicy in the
        kernel; the settings service applies FileSystems/NAME/AllowWrite
        at start). ErrorNotFound for a format not read-only by default.
    Asking for writing ("rw") on a format the write policy keeps
    read-only fails with ErrorReadOnly; without "rw" it is mounted
    read-only. }
  CallMountVolume = 172;
  { (PathAddress, Flags): unmounts what is mounted at Path (the root of
    a mount, or /volumes/NAME). A bind mount, or a volume mounted
    elsewhere too (another namespace, a bind mount of it), only leaves
    Path. Otherwise the volume goes: written back, taken off /volumes
    and from its directory; ErrorBusy while one of its files or folders
    is open, a program works in it, or a volume is mounted on it, unless
    Flags has UnmountForce (its open files then fail with ErrorNoDevice).
    ErrorBusy too while something is mounted inside the mount. The
    system volume is never unmounted (ErrorBusy). With UnmountLazy the
    mount and everything mounted inside it go at once, busy or not; a
    volume left mounted nowhere stays usable through what is open on it
    and goes when that is closed (umount -l). Root only. }
  CallUnmountVolume = 173;
  { (Index, InformationAddress): the Index-th mount (from 0) as a
    TAbiMountInformation: first every volume (the order of /volumes,
    where the caller's namespace mounts it), then the bind mounts of the
    caller's namespace (IsBindMount); returns 1, or 0 after the last.
    Anyone may list them. }
  CallListMounts = 174;
  { (PathAddress or 0, Handle, Flags, TimesAddress): the four times of
    the file at Path (or, with PathAddress 0, behind Handle) to the
    nanosecond, as a TAbiFileTimes: what CallGetPathInformation gives in
    whole seconds, and the time it was made (birth) where the file
    system keeps it. Flags: FileTimesFollowLinks for Path. }
  CallGetFileTimes = 175;

  { --- The POSIX block (180-199): what the C library (mlibc) needs ------- }

  { (Address, Length, Protection, Flags, Handle, Offset): mmap, with the
    Linux PROT_* and MAP_* values (MAP_SHARED, MAP_PRIVATE, MAP_FIXED,
    MAP_ANONYMOUS, MAP_FIXED_NOREPLACE): anonymous memory or a file's
    pages, where there is room (at Address if it is free) or with
    MAP_FIXED exactly at Address, replacing run time allocations and
    mappings there (see Processes.MemoryMapping). Returns the address. }
  CallMapMemory = 180;
  { (Address, Length): munmap. }
  CallUnmapMemory = 181;
  { (): fork: a copy of the calling process (its memory copy on write,
    its handles, the calling thread). Returns the child's id, and 0 in
    the child. }
  CallForkProcess = 182;
  { (ExecutionAddress): execve (a TAbiExecution): the calling process
    runs another program, keeping its id, handles (less those listed to
    close) and signal mask; its other threads end. Returns only on
    failure. }
  CallExecuteProgram = 183;
  { (ProcessId, StatusAddress, Flags): waitpid: waits for a child
    (ProcessId > 0), any child (-1), any child of the caller's group (0)
    or of group -ProcessId, to end (or stop, with WaitUntraced), stores
    the Linux status word (exit code shl 8, or the signal) and returns
    its id; 0 with WaitNoHang if none has. ErrorNoChildProcess. }
  CallWaitForChild = 184;
  { (Entry, Argument, StackPointer): a thread of the calling process on
    a stack the caller made (16-byte aligned). Returns a thread handle. }
  CallCreateThreadOnStack = 185;
  { (Dispatcher): where the process's threads continue to take a
    signal it handles: with the address of a TAbiSignalRecord (on the
    thread's stack) as the argument, as if called. }
  CallSetSignalDispatcher = 186;
  { (Target, Signal): kill: a process (> 0), the caller's group (0),
    every process the caller may signal (-1) or group -Target. Signal 0
    only checks. ErrorNoSuchProcess, ErrorNotPermitted. }
  CallSendSignal = 187;
  { (How, MaskAddress or 0, OldMaskAddress or 0): sigprocmask of the
    calling thread (SignalBlock, SignalUnblock, SignalSetMask; masks are
    QWords, bit N - 1 for signal N). }
  CallSetSignalMask = 188;
  { (Signal, Disposition, HandlerMask, Flags): what happens to a signal
    (SignalDispositionDefault, -Ignore, -Handle), the mask added while
    its handler runs, SignalFlagResetHandler. }
  CallSetSignalDisposition = 189;
  { (RecordAddress): ends a handler: the thread goes on with the
    record's context, floating point state and mask. Does not return. }
  CallReturnFromSignal = 190;
  { (MaskAddress): sigsuspend: waits with that mask until a signal is
    taken; returns ErrorInterrupted. }
  CallSuspendForSignal = 191;
  { (): the signals waiting for the calling thread, as a mask. }
  CallPendingSignals = 192;
  { (ProcessId (0: the caller), GroupId (0: its own id)): setpgid. }
  CallSetProcessGroup = 193;
  { (): setsid: the caller leads a new session and group, without a
    controlling terminal; returns the session's id. }
  CallCreateSession = 194;
  { (ProcessId (0: the caller), Which): its group (0) or session (1). }
  CallGetProcessGroupOf = 195;
  { (): the parent's id. }
  CallGetParentProcessId = 196;
  { (): the data of a thread to come: a region like the one every thread
    of the process gets, its static thread-local storage blocks fresh
    copies of the modules' images and its thread control block (the
    C library's, ThreadBlock*) zero but for the self pointer. Returns
    the thread pointer to give the thread. The region is the caller's
    until the process ends: the C library of a Pascal program makes the
    control blocks of the threads it starts this way (a thread made
    with CallCreateThreadOnStack then loads it). }
  CallCreateThreadStorage = 197;
  { (Address, Length, Protection): mprotect: the protection of every
    page of [Address, Address + Length) - of any mappings and
    allocations, one after another without a gap (ErrorOutOfMemory where
    nothing is mapped, as Linux's ENOMEM). Pages of anonymous memory
    that had no access (PROT_NONE, address space alone) become memory,
    counted against the commit limit, filled with zeros when touched;
    pages made inaccessible keep what they hold. Writable and executable
    at once only with MemoryPolicyAllowWritableCode, executable
    anonymous memory only with MemoryPolicyAllowDynamicCode (or that
    flag); ErrorAccessDenied otherwise. }
  CallProtectMapping = 198;
  { (ProcessId (0: the caller), ThreadId, Signal): tgkill: sends Signal
    to one thread of the process (pthread_kill). The thread takes it
    unless it blocks it - then it waits for that thread alone; a signal
    whose action is to end or stop the process does so. Signal 0 only
    checks. ErrorNoSuchProcess if the process has no such thread,
    ErrorNotPermitted as for CallSendSignal. }
  CallSendThreadSignal = 199;

  { --- Named objects and the object namespace (200-207) -----------------
    Objects have names in a tree of directories, written with
    backslashes from the root: \Shared\editor\lock. The kernel's own
    directories are \Device (the devices under /dev), \Storage (disks
    and partitions), \Ports (the ports of CallCreatePort), \Kernel and
    \Shared, where programs name their events, semaphores, mutexes,
    sections and timers (mode 1777, like /tmp). Each name has an owner,
    a group and permission bits as files do: looking a name up needs
    search (x) permission on every directory on the way, naming or
    removing something in a directory write (w) permission on it (in a
    sticky directory only the name's owner, the directory's owner or
    root may remove it), listing it read (r) permission, and opening an
    object read and write permission on the object. A name lasts as long
    as its object (the last handle closed, it goes) or until removed; a
    directory a program makes lasts until removed. Names are up to
    ObjectNameCapacity - 1 characters, no backslash; paths up to
    MaximumObjectPathLength. Restricted from port connections
    (RestrictPortConnections), a process can do none of this
    (ErrorAccessDenied). }

  { (PathAddress, Mode): a new directory (Mode: its permission bits and
    ObjectModeSticky; the caller's umask applies), owned by the caller.
    ErrorExists, ErrorNotFound (a directory on the way is missing),
    ErrorNotDirectory, ErrorAccessDenied, ErrorNoSpace (programs have
    made MaximumObjectDirectories). }
  CallCreateObjectDirectory = 200;
  { (Handle, PathAddress, Mode): gives the object behind Handle (an
    event, semaphore, mutex, section or timer without a name) the name
    Path, owned by the caller with Mode (umask applied). ErrorExists if
    the name is taken (the library's create-or-open then opens it),
    ErrorBusy if the object has a name already, ErrorUnsupported for
    another kind of handle. }
  CallNameObject = 201;
  { (PathAddress, Kind): a new handle to the object named Path, which
    must be of handle kind Kind (HandleKindEvent, ...; 0: any kind that
    can be opened). ErrorNotFound, ErrorAccessDenied, ErrorInvalidArgument
    (another kind), ErrorUnsupported (a directory, device or port: not
    opened by name). }
  CallOpenNamedObject = 202;
  { (PathAddress, BufferAddress, Capacity, FirstIndex): the entries of a
    directory from FirstIndex on, as up to Capacity
    TAbiObjectDirectoryEntry records; returns how many entries the
    directory has (which may be more than FirstIndex + Capacity). }
  CallListObjectDirectory = 203;
  { (PathAddress): removes a name: the object goes on without one until
    its last handle is closed. A directory must be empty
    (ErrorDirectoryNotEmpty) and one a program made (the kernel's stay:
    ErrorNotPermitted). }
  CallRemoveObjectName = 204;
  { (PathAddress, Mode, OwnerId, GroupId; -1 for each to leave alone):
    chmod and chown for a name. The mode by its owner or root, the owner
    by root, the group by its owner (to a group of theirs) or root.
    ErrorNotPermitted. }
  CallSetObjectSecurity = 205;
  { (Flags: MutexInitiallyOwned): a new mutex, a handle like a
    semaphore's: signaled while no thread owns it. A wait it ends
    (CallWaitForHandles, alone, among others or with WaitForAll) makes
    the waiting thread its owner; its owner may take it again (each take
    a hold). A thread that ends owning it abandons it: the next wait to
    take it returns its index plus WaitAbandoned. }
  CallCreateMutex = 206;
  { (Handle): gives up one hold of the calling thread; returns the holds
    left (0: free). ErrorNotPermitted if the thread does not own it. }
  CallReleaseMutex = 207;


  { The namespace (calls 200-205). }
  { One name of a path, its terminating zero included. }
  ObjectNameCapacity = 64;
  MaximumObjectPathLength = 256;
  { The directories programs may make, all together. }
  MaximumObjectDirectories = 1024;
  { A directory's sticky bit (Mode). }
  ObjectModeSticky = $200;
  { TAbiObjectDirectoryEntry.Flags. }
  ObjectEntryDirectory = $01;
  { It stays until its name is removed (a directory). }
  ObjectEntryPermanent = $02;
  { CallCreateMutex. }
  MutexInitiallyOwned = $01;
  { Added to the result of CallWaitForHandles when the wait took a mutex
    its previous owner abandoned. }
  WaitAbandoned = $100;

  { --- Memory and the loader (208-213) ------------------------------------ }

  { (StatisticsAddress): the program loader's caches as a
    TAbiImageCacheStatistics: the image sections kept, the relocated
    copies of their pages kept per load address, and how often a load
    used one instead of relocating. Anyone may read them. }
  CallGetImageCacheStatistics = 208;
  { (ProcessId (0: the caller), ChargeAddress): what the out-of-memory
    policy charges the process with, as a TAbiProcessMemoryCharge: its
    resident pages, its commitments not resident yet, the sections it
    made, and the score that orders the processes it would end. Anyone
    may ask about any process; ErrorNotFound if none has that id. }
  CallGetProcessMemoryCharge = 209;
  { 210-213 are kept for this block. }

  { TAbiProcessMemoryCharge. }
  ProcessMemoryNotEligible = Low(Int64);
  ProcessMemoryProtected = 1;

  { --- File mappings (214-219) ----------------------------------------- }

  { (Address, Length, Flags): msync: the pages of shared file mappings in
    [Address, Address + Length) (Address page aligned) written by the
    program are written back to their files; with SyncMemoryWait their
    volumes are flushed too, so the data is on the disk when it returns.
    Flags: SyncMemoryAsync, SyncMemoryInvalidate (nothing to do: mapped
    pages always show the file), SyncMemoryWait (the Linux MS_* values).
    ErrorBadAddress if part of the range is not mapped. }
  CallSyncMemory = 214;
  { (Address, Length, VectorAddress): mincore: one byte per page of
    [Address, Address + Length) (Address page aligned) at VectorAddress,
    PageResidency* bits: in memory (mapped here, or a file page the
    file's mapped file holds), mapped in this process, waiting to be
    written back to its file. ErrorBadAddress if part of the range is
    not mapped. }
  CallQueryMemoryResidency = 215;
  { (StatisticsAddress): the mapped files' figures as a
    TAbiMappedFileStatistics. }
  CallGetMappedFileStatistics = 216;
  { (PagesWanted, Flags): drops up to PagesWanted pages of mapped files
    now, as memory pressure would: clean pages nobody maps, and with
    TrimMappedPagesToo mapped ones as well (their mappings read them
    again when touched). Returns the pages freed. Root only. }
  CallTrimMappedFiles = 217;
  { 218-219 are kept for this block. }

  { --- Power: wake sources, cooling, performance states (228-235) ------------- }

  { (Seconds): the machine wakes from suspend to RAM by the battery
    backed clock's alarm Seconds from now (at most a day on a PC); 0
    cancels it. Root only (ErrorNotPermitted). ErrorUnsupported without
    an alarm that can wake the machine; ErrorInvalidArgument when too
    far. }
  CallSetWakeAlarm = 228;
  { (BufferAddress, Capacity): what may wake the machine from suspend
    to RAM (devices with ACPI _PRW, the clock's alarm) as up to Capacity
    TAbiWakeSource records; returns how many there are. }
  CallListWakeSources = 229;
  { (Index, Enabled): lets wake source Index (CallListWakeSources'
    order) wake the machine, or not. Root only. }
  CallSetWakeSource = 230;
  { (BufferAddress, Capacity): the cooling devices (ACPI fans of the
    thermal zones' active trip points, the board's fan) as up to Capacity
    TAbiCoolingDevice records; returns how many there are. }
  CallListCoolingDevices = 231;
  { (BufferAddress, Capacity): the processors' performance states (ACPI
    _PSS) as up to Capacity TAbiPerformanceState records, fastest first;
    returns how many there are (0: none, or hardware P-states, which
    CallGetProcessorPower's clock range shows). }
  CallListPerformanceStates = 232;
  { 233-235 are kept for this group. }

  { --- Files, local sockets (250-259) ------------------------------------ }

  { (Handle, BufferAddress, Count, Offset): pread: reads at Offset of a
    file (or block device) without touching the handle's position;
    each piece the kernel reads (TransferChunkSize) is read under the
    volume's lock, so another thread's write is either all in it or not
    at all. ErrorIllegalSeek for a pipe, socket or terminal. }
  CallReadAt = 250;
  { (Handle, BufferAddress, Count, Offset): pwrite: the same for writing
    (the file grows if Offset + Count lies past its end; a handle opened
    for appending writes at Offset too). }
  CallWriteAt = 251;
  { (Handle, Flags): fsync/fdatasync: what was written to the file
    behind Handle (its data and its metadata: the inode, the allocation
    it needed; the pages shared writable mappings of it changed) reaches
    the disk, and the disk's own cache is flushed; other files' dirty
    blocks are left to the background writer. A directory: the changes
    to its entries. Flags: SyncHandleDataOnly (fdatasync; the same work
    at present). A block device: all its blocks. ErrorInvalidArgument
    for a pipe, socket or terminal. }
  CallSyncHandle = 252;
  { (Kind, Flags, PairAddress): a local (Unix domain) socket of Kind
    (LocalSocketStream, LocalSocketDatagram, LocalSocketPackets);
    Flags: LocalSocketNonBlocking. With PairAddress 0 it returns the
    handle; otherwise it makes two sockets connected to each other
    (socketpair), stores their handles (two Int64) at PairAddress and
    returns 0. Handles to local sockets are HandleKindSocket; listen,
    accept, shutdown, the options, CallWaitForSocket, CallRead and
    CallWrite take them like network sockets. }
  CallCreateLocalSocket = 253;
  { (Handle, NameAddress): binds the socket to a TAbiLocalSocketName: a
    path (a socket node is made there, rw for everyone less the umask;
    ErrorAddressInUse if the path exists), a name in the abstract
    namespace (Bytes[0] = 0: no node, gone with the socket), or, with
    Length 0, an abstract name the kernel picks. }
  CallBindLocalSocket = 254;
  { (Handle, NameAddress): connects to the socket bound to the name: a
    stream or packet socket to a listening one (the connection waits in
    its backlog until accepted; a full backlog waits unless the socket
    does not wait: ErrorWouldBlock), a datagram socket sets where its
    datagrams go. A path needs write permission on the socket node.
    ErrorConnectionRefused if nobody listens there (or the name is
    gone). }
  CallConnectLocalSocket = 255;
  { (Handle, MessageAddress, Flags): sends a TAbiLocalMessage: its bytes
    (a stream in pieces, a datagram or packet whole), handles to pass
    along (SCM_RIGHTS: the receiver gets handles of its own to the same
    objects) and, for datagram sockets, the name to send to. The
    receiver also learns who sent it (SCM_CREDENTIALS, SO_PEERCRED).
    Flags: LocalMessage*. Returns the bytes sent. ErrorBrokenPipe once
    the peer is gone or shut down (the C library raises SIGPIPE),
    ErrorMessageTooLong for a datagram over LocalDatagramLimit. }
  CallSendLocalMessage = 256;
  { (Handle, MessageAddress, Flags): receives into a TAbiLocalMessage:
    the bytes (a stream stops before a message that carries handles), up
    to HandleCount passed handles (installed in the caller's table,
    their numbers stored at HandlesAddress; the rest are closed and
    LocalMessageHandlesCut set), the sender's name and credentials.
    Returns the bytes received (0: the peer is gone or shut down). }
  CallReceiveLocalMessage = 257;
  { (Handle, Which, BufferAddress): LocalQueryName and LocalQueryPeerName
    write a TAbiLocalSocketName, LocalQueryPeerCredentials a
    TAbiLocalCredentials (who made the connected peer). LocalQueryKind
    returns the socket's LocalSocket* kind (ErrorUnsupported for a
    network socket, ErrorBadHandle for no socket). }
  CallQueryLocalSocket = 258;
  { 259 is kept for this block. }


  { CallSyncHandle flags. }
  SyncHandleDataOnly = $01;

  { CallCreateLocalSocket kinds (the Linux SOCK_* values) and flags. }
  LocalSocketStream = 1;
  LocalSocketDatagram = 2;
  LocalSocketPackets = 5;
  LocalSocketNonBlocking = $100;
  { The longest name (sun_path). }
  LocalSocketNameCapacity = 108;
  { The most handles one message passes. }
  MaximumLocalMessageHandles = 64;
  { The largest datagram or packet. }
  LocalDatagramLimit = 212992;
  { CallSendLocalMessage and CallReceiveLocalMessage flags. }
  LocalMessagePeek = $01;
  LocalMessageDontWait = $02;
  { Receive on a stream: wait until the whole buffer is filled (or the
    stream ends). }
  LocalMessageWaitAll = $04;
  { Set on return: the datagram was longer than the buffer (the rest is
    dropped); passed handles did not all fit. }
  LocalMessageTruncated = $10;
  LocalMessageHandlesCut = $20;
  { CallQueryLocalSocket. }
  LocalQueryName = 0;
  LocalQueryPeerName = 1;
  LocalQueryPeerCredentials = 2;
  LocalQueryKind = 3;

  { --- Clocks and timers (236-239) -------------------------------------------- }

  { (InformationAddress): the kernel's clock and timers as a
    TAbiClockInformation: which counter the clock reads, how the rates
    were found, the HPET's figures, the broadcast timer of deep idle
    states and the clock watchdog's. }
  CallGetClockInformation = 236;
  { 237-239 are kept for this group. }

  { --- Signals and timers (240-249) ---------------------------------------
    Real-time signals (FirstRealTimeSignal .. HighestSignal) queue: each
    one sent waits with its own TAbiSignalInformation, and they are
    taken lowest signal first, in the order sent within a signal; the
    others are one pending instance each. A process has at most
    MaximumQueuedSignals queued (sigqueue then fails with
    ErrorWouldBlock). POSIX timers (MaximumPosixTimers per process, ids
    from 0) and the interval timers count on the real-time clock, the
    uptime, or the processor time of the process or of one thread (the
    time is exact, Kernel.ProcessorTime; a processor-time timer is
    looked at on every clock tick of the threads it counts). A timer's
    signal waits at most once: expiries while it waits add to its
    overrun. }

  { (Target, Signal, Value): sigqueue: Signal to process Target with
    Value (SignalFromQueue). ErrorWouldBlock if the process has
    MaximumQueuedSignals queued; otherwise as CallSendSignal. }
  CallQueueSignal = 240;
  { (MaskAddress, InformationAddress or 0, TimeoutNanoseconds (-1:
    none)): sigtimedwait: takes a signal of the set (a QWord mask) that
    waits for the thread or the process - blocked ones too - and returns
    it, with its TAbiSignalInformation; waits for one at most the
    timeout. ErrorWouldBlock once the timeout passed, ErrorInterrupted if
    a signal outside the set was taken by a handler meanwhile. }
  CallWaitForSignal = 241;
  { (NewAddress or 0, OldAddress or 0): sigaltstack with
    TAbiSignalStack records: handlers of signals set up with
    SignalFlagOnStack (and processor exceptions of such signals, a stack
    overflow among them) run on that stack. ErrorNotPermitted while the
    thread runs on it, ErrorOutOfMemory below MinimumSignalStackSize. }
  CallSetAlternateSignalStack = 242;
  { (ClockId, EventAddress or 0): timer_create on clock ClockId
    (PosixClock*, or a processor-time clock of the process or one of its
    threads as clock_getcpuclockid makes them) with what it does when it
    expires (a TAbiTimerEvent; none: SIGALRM with the timer's id as its
    value). Returns its id. ErrorWouldBlock with MaximumPosixTimers;
    ErrorInvalidArgument for an unknown clock or notification,
    ErrorUnsupported for another process's clock. }
  CallCreatePosixTimer = 243;
  { (TimerId, Flags, NewAddress, OldAddress or 0): timer_settime with
    TAbiTimerSpec records (the first expiry, 0 to disarm; the period).
    TimerAbsolute: the first expiry is a time of the clock. }
  CallSetPosixTimer = 244;
  { (TimerId, SpecAddress): timer_gettime: the time left and the
    period. }
  CallGetPosixTimer = 245;
  { (TimerId): timer_delete (a signal of it that waits goes too). }
  CallDeletePosixTimer = 246;
  { (TimerId): timer_getoverrun: the expiries its last notification
    stood for less one (TimerNotifyEvent: taken now, since the last
    call). }
  CallGetTimerOverrun = 247;
  { (Which, NewAddress or 0, OldAddress or 0): setitimer/getitimer with
    TAbiTimerSpec records: IntervalTimerReal (SIGALRM, the uptime),
    IntervalTimerVirtual (SIGVTALRM, the process's time in user mode),
    IntervalTimerProfile (SIGPROF, all of its processor time). They stay
    across exec; a forked child has none. }
  CallSetIntervalTimer = 248;
  { (ClockId, TimeAddress or 0, ResolutionAddress or 0): clock_gettime
    and clock_getres of a processor-time clock (PosixClockProcessTime,
    PosixClockThreadTime, or one made by clock_getcpuclockid /
    pthread_getcpuclockid) as TAbiPreciseTime records. ErrorNotFound if
    the process or thread is gone. }
  CallGetProcessorClock = 249;


  { --- Event descriptors: eventfd, timerfd, signalfd, epoll, inotify (260-269) -- }
  { The objects behind these handles are ready for CallWaitForHandles
    (and poll) and can be watched by an event poll; their Event*,
    Timer*, Signal*, Poll* and GroupWatch* constants and records are in
    Abi.EventDescriptors.inc. Read and written with CallRead and
    CallWrite; CallControlHandle's ControlSetNonBlocking makes reads and
    writes fail with ErrorWouldBlock instead of waiting. }

  { (InitialValue, Flags): an event counter (eventfd): a 64-bit count a
    read (of 8 bytes at least) takes whole and leaves at zero, or with
    EventCounterSemaphore takes one from; a read of a zero count waits.
    A write of 8 bytes adds its value (not $FFFFFFFFFFFFFFFF), waiting
    while the sum would pass $FFFFFFFFFFFFFFFE. Ready to read while the
    count is above zero. Flags: EventCounterSemaphore,
    EventDescriptorNonBlocking. Returns the handle. }
  CallCreateEventCounter = 260;
  { (Clock, Flags): a timer descriptor (timerfd) on TimerClockRealTime,
    TimerClockMonotonic or TimerClockBoot (the Linux clock ids; the
    monotonic and boot clocks are the uptime). A read of 8 bytes takes
    how many times it went off since the last read (waiting while
    none); ErrorCanceled once an absolute real time timer set with
    TimerCancelOnSet saw the clock set. Flags:
    EventDescriptorNonBlocking. }
  CallCreateTimerDescriptor = 261;
  { (Handle, Flags, NewAddress, OldAddress): timerfd_settime: arms or
    (a zero first time) stops it with the TAbiTimerSpecification at
    NewAddress (0: changes nothing, timerfd_gettime), its first time
    relative or with TimerAbsolute a time of its clock; first writes
    what was left of the old setting at OldAddress (if not 0). Flags:
    TimerAbsolute, TimerCancelOnSet (with TimerAbsolute on the real time
    clock). Setting it again forgets the times it went off. }
  CallSetTimerDescriptor = 262;
  { (Handle): what poll says of the handle now, as PollReadable,
    PollWritable, PollError, PollHangUp bits (the Linux POLL* values);
    files are always readable and writable. }
  CallQueryHandleReadiness = 263;
  { (Handle, Mask, Flags): a signal descriptor (signalfd) for the signals
    in Mask (bit N - 1 for signal N; SIGKILL and SIGSTOP left out), or
    with Handle not -1 a new mask for that one. A read (of
    SizeOf(TAbiSignalDescriptorRecord) bytes at least) takes the waiting
    signals of the mask (sent to the process, or to the reading thread)
    as records, waiting while none; signals meant for it are blocked by
    the program, so they wait instead of being delivered. Ready while
    one of its signals waits for the process that made it. Flags:
    EventDescriptorNonBlocking. Returns the handle. }
  CallSetSignalDescriptor = 264;
  { (Flags): an event poll (epoll). Flags: none yet (0). }
  CallCreateEventPoll = 265;
  { (Poll, Operation, Handle, EventAddress): epoll_ctl: PollAdd,
    PollModify (with a TAbiPollEvent at EventAddress) or PollRemove the
    object Handle names. Events: PollReadable, PollWritable (PollError
    and PollHangUp are always reported), PollEdgeTriggered,
    PollOneShot, PollExclusive (accepted on PollAdd). ErrorExists,
    ErrorNotFound, ErrorNotPermitted for files (always ready),
    ErrorInvalidArgument for the poll itself, ErrorTooManyLinks for
    polls nested in a loop or more than PollMaximumNesting deep. A
    registration lasts until removed or until the object's last handle
    is closed (in any process). }
  CallControlEventPoll = 266;
  { (Poll, EventsAddress, Capacity, TimeoutMilliseconds): epoll_wait:
    up to Capacity (at most PollMaximumEvents per call) TAbiPollEvent
    records of objects ready for what they were registered for, waiting
    up to the timeout (-1: no limit, 0: only looks) while none is.
    Level triggered registrations stay reported while the object is
    ready; edge triggered ones once per change; one shot ones once
    until modified. Returns how many; ErrorInterrupted. }
  CallWaitEventPoll = 267;
  { (Flags): a watch group (inotify): watches on folders and files whose
    changes are read from the one handle as TAbiGroupWatchRecord records
    (the Linux inotify_event layout), waiting while none is queued.
    Flags: EventDescriptorNonBlocking. }
  CallCreateWatchGroup = 268;
  { (Group, Operation, PathOrDescriptor, Mask): GroupWatchAdd: watches the
    path (an address) for the GroupWatch* events in Mask (with
    GroupWatchOnlyDirectory, GroupWatchDontFollow, GroupWatchMaskAdd,
    GroupWatchMaskCreate, GroupWatchOneShot), returning its watch
    descriptor (the same one again for something watched already, or
    ErrorExists with GroupWatchMaskCreate); GroupWatchRemove: removes
    watch descriptor PathOrDescriptor (a GroupWatchIgnored record
    follows). Needs read permission on what is watched. }
  CallChangeGroupWatch = 269;

  { --- Priority classes and jobs (270-274) ------------------------------ }

  { (ProcessId, Class): the priority class (PriorityClass*) of a process
    (0: the caller), which places all its threads: what a display server,
    a desktop, a program and a browser's content process run at relative
    to each other. PriorityClassQuery changes nothing. Any process may
    put itself, or a process of its user, in a class up to Normal, or up
    to its own class if that is higher; root any class. Returns the
    previous class. ErrorNoSuchProcess, ErrorNotPermitted,
    ErrorInvalidArgument. }
  CallSetPriorityClass = 270;
  { (Flags): a new job, a handle: a group of processes whose memory is
    charged together against one limit (CallSetJobLimit). Flags: 0. }
  CallCreateJob = 271;
  { (Job, Process): puts the process (a process handle, or
    CurrentProcessHandle for the caller) in the job, its commit charge
    moving into the job's; the processes it starts from then on are in
    the job too. A process is in at most one job, for good:
    ErrorExists if it is in one already. ErrorNotPermitted for another
    user's process (unless root). }
  CallAssignProcessToJob = 272;
  { (Job, Limit, Value): JobLimitCommit: the most pages all processes
    of the job together may have committed (0: none); a commitment
    beyond it fails with ErrorOutOfMemory. Returns the previous value. }
  CallSetJobLimit = 273;
  { (Job, InformationAddress): a TAbiJobInformation. }
  CallGetJobInformation = 274;

  { --- Loaded modules (276) ---------------------------------------------- }

  { (ModuleHandle, AddressOfTAbiModuleDetails): where a module of the
    calling process (by handle: its index in load order, the program
    0) lies and what a dynamic linker's interface tells of it - its
    program headers, its thread-local storage module id - as the C
    library's dl_iterate_phdr, dladdr and _dl_find_object need them in
    a Pascal program, whose dynamic linker is the kernel.
    ErrorBadHandle past the last module. }
  CallGetModuleDetails = 276;

  { --- Hardware data (277) ------------------------------------------------ }

  { (Kind, Index, BufferAddress, Capacity, Offset): one item of what the
    machine is made of (HardwareData*: the kernel log, the PCI
    functions, the ACPI tables, the memory map, the displays...), from
    Offset, at most Capacity bytes; returns the item's whole size. See
    Abi.HardwareData.inc. }
  CallReadHardwareData = 277;

  { --- Device control with a record (278) ------------------------------- }

  { (Handle, Code, DataAddress, DataBytes, Direction): a control request
    with a record, as an ioctl with an argument structure is: the kernel
    copies DataBytes (at most MaximumControlDataBytes) from DataAddress
    when Direction has ControlDataIn, sends the request with that copy,
    and copies it back when Direction has ControlDataOut. Returns the
    request's result. The graphics devices take Linux's ioctl numbers as
    codes (docs/Graphics.md); the C library's ioctl uses this call for
    every request whose number carries a size. }
  CallControlHandleWithData = 278;

  { --- Loaded modules, continued (279) ------------------------------------ }

  { (ModuleHandle, BufferAddress, Capacity): the file a module of the
    calling process was loaded from, as the process names it (from the
    root of the system volume, /volumes/... for another, relative to its
    root directory), with a terminating zero; returns its length.
    ErrorNameTooLong when it does not fit in Capacity, ErrorBadHandle
    past the last module, ErrorNotFound outside the root directory. The
    runtime's line information (lnfodwrf) reads the module's debug
    information from it. }
  CallGetModulePath = 279;

  { --- Process control for debuggers (280-292) ------------------------- }

  { A debugger works through a debug port (HandleKindDebugPort): the
    processes attached to it report what happens to them there as debug
    events, and holding the port is the right to read and write their
    memory and their threads' registers. While an event of a process is
    pending (reported and not yet continued) every thread of that
    process is held; continuing the event lets them all go on. See
    "Process control" in docs/Architecture.md. }

  { (Flags): a new debug port, a handle; waiting on it waits for an
    event to take. Flags: 0, or DebugPortEndOnClose (the processes still
    attached when its last handle closes are ended; without it they are
    let go and run on). }
  CallCreateDebugPort = 280;
  { (Port, ProcessId): attaches a running process to the port. It is
    held at once, and the port gets a DebugEventProcessStarted for it, a
    DebugEventModuleLoaded for each library and a DebugEventThreadStarted
    for each thread other than its first, all marked
    DebugEventSynthetic. The caller must be its parent or be allowed to
    control it (its user, or root), and a program its user may not read
    or one running with other ids than its user's is root's alone
    (ErrorNotPermitted). ErrorBusy if it has a debugger already,
    ErrorInvalidArgument for the caller itself. A process can also be
    started attached (ProcessUnderDebugger in TAbiProcessCreation): its
    first thread then reports the start before it runs any code. }
  CallAttachDebugPort = 281;
  { (Port, ProcessId): lets the process go: its pending events are
    continued (exceptions as not handled), its threads stop single
    stepping and run on. }
  CallDetachDebugPort = 282;
  { (Port, EventAddress, TimeoutMilliseconds or InfiniteWait): takes the
    next event (a TAbiDebugEvent). ErrorTimedOut when none came. }
  CallWaitForDebugEvent = 283;
  { (Port, ThreadId, Disposition): continues the event taken for that
    thread: DebugContinueHandled, or DebugContinueNotHandled (an
    exception goes on to the program's exception dispatcher, or ends it
    as without a debugger). The process runs on once it has no other
    pending event. }
  CallContinueDebugEvent = 284;
  { (Port, ProcessId, Address, BufferAddress, Length): reads from the
    memory of an attached process; returns how many bytes were read
    (fewer at the first page it cannot read; ErrorBadAddress for none). }
  CallReadProcessMemory = 285;
  { (Port, ProcessId, Address, BufferAddress, Length): writes into the
    memory of an attached process, code included: a page of a program
    or library is made the process's own copy first (copy on write) and
    the processors' instruction caches see the change. Returns how many
    bytes were written. }
  CallWriteProcessMemory = 286;
  { (Port, ThreadId, ContextAddress): the registers of a thread of an
    attached process (a TAbiDebugContext): its general registers, its
    thread pointer, its debug registers and its floating point state.
    The thread must be held (by an event, or suspended), or waiting in a
    system call; ErrorBusy if it does not come to one within a second. }
  CallGetThreadContext = 287;
  { (Port, ThreadId, ContextAddress): changes the parts of a held
    thread's registers that TAbiDebugContext.Parts names. The trace
    flag (single step) may be set; ErrorInvalidArgument for addresses
    outside user memory or debug registers that would watch the
    kernel. }
  CallSetThreadContext = 288;
  { (Port, ProcessId): an asynchronous break: one of its threads (the
    first that comes to a safe point) reports DebugEventBreakRequested,
    which holds the process as any event does. }
  CallBreakProcess = 289;
  { (Port, ThreadId): suspends or resumes a thread of an attached
    process as CallSuspendThread does its own (a suspended thread stays
    held when the process goes on); returns the previous count. }
  CallSuspendDebuggedThread = 290;
  CallResumeDebuggedThread = 291;
  { (TextAddress, Length): text for the calling process's debugger
    (DebugEventOutput, which holds the caller until it is continued).
    ErrorNotFound when it has none. }
  CallWriteDebugOutput = 292;
  { (Address, TimeoutMilliseconds or InfiniteWait): takes the
    priority-inheriting lock whose 32-bit word is at Address (see
    AddressLockOwnerMask): free, it becomes the caller's; held, the
    caller waits, and the owner runs at least at the caller's priority
    meanwhile (and so on along a chain of owners waiting themselves),
    until it hands the lock over - to the most important waiter, with
    the word changed to name it. A lock whose owner ended is taken over
    with AddressLockOwnerDied set. ErrorNone once the caller owns it,
    ErrorTimedOut, ErrorInterrupted (alerted), ErrorDeadlock if the
    caller owns it already, ErrorUnsupported for a thread id that does
    not fit the word. }
  CallLockAddress = 293;
  { (Address): gives up the priority-inheriting lock at Address, which
    the caller owns: handed to its most important waiter, or freed (0).
    ErrorNotPermitted if another thread of the process owns it. }
  CallUnlockAddress = 294;
  { (ProcessId or 0, BufferAddress, ByteCount): the processors the
    process may run on, as a set of AbiMaximumProcessors bits (bit N of
    byte N div 8: processor N), limited to those online; fewer bytes
    get the first processors, more are zeroed. Returns the size of the
    kernel's sets in bytes. CallGetAffinity gives only the first 63. }
  CallGetAffinitySet = 295;
  { (ProcessId or 0, BufferAddress, ByteCount): sets it from such a
    set (missing bytes count as zero). ErrorInvalidArgument if it
    names no online processor. }
  CallSetAffinitySet = 296;
  { (BufferAddress, Capacity): the processors' layout, one
    TAbiProcessorTopology each, as many as fit in Capacity records;
    returns how many processors there are. }
  CallGetProcessorTopology = 297;
  { (BufferAddress, Capacity): the memory nodes (NUMA), one TAbiNumaNode
    each; returns how many there are (1 on a machine without nodes). }
  CallGetNumaNodes = 298;
  { (BufferAddress, Capacity): every processor's times, one
    TAbiProcessorUsage each (TAbiSystemUsage holds only the first
    AbiRecordProcessorSlots); returns how many processors there are. }
  CallListProcessorUsage = 299;
  { (): the power profile (PowerProfile*): how the processors' clocks
    trade speed for energy (Kernel.ProcessorPerformance). }
  CallGetPowerProfile = 300;
  { (Profile): sets it; root only. }
  CallSetPowerProfile = 301;
  { (ThreadHandle or CurrentThreadHandle, Qos): a thread of the calling
    process does work of this kind (ThreadQos*): its priority within the
    process's class (+2 .. -3; the raises only in the Interactive class
    and above, or for root), the kind of core and clock it wants, how
    long its timers may wait to expire with others. New threads take
    their creator's. EveryThreadHandle: every thread of the process. }
  CallSetThreadQos = 302;
  { (ThreadHandle or CurrentThreadHandle): its ThreadQos*. }
  CallGetThreadQos = 303;
  { (ThreadHandle or CurrentThreadHandle, Policy, Priority,
    ParametersAddress): a thread of the calling process gets a
    scheduling policy (SchedulingPolicy*): Normal (back to its class's
    priority; Priority ignored), FirstInFirstOut or RoundRobin at
    Priority 16-30 of the real-time class, or Deadline with the
    TAbiDeadlineParameters at ParametersAddress (it runs above every
    other thread, at most Runtime of every Period). Root may set any;
    others up to their process's real-time allowance
    (CallSetRealTimeAllowance; Deadline needs 31). ErrorBusy when the
    deadline threads would not fit in the processors' real-time share. }
  CallSetThreadScheduling = 304;
  { (ThreadHandle or CurrentThreadHandle, Address): its policy, priority
    and deadline parameters, as a TAbiThreadScheduling. }
  CallGetThreadScheduling = 305;
  { (ProcessId or 0, HighestPriority): the highest real-time priority
    the process's threads may take without root (0: none; 31 allows the
    deadline policy), inherited by the processes it starts, as Linux's
    RLIMIT_RTPRIO granted by an rtkit-like service; root only. }
  CallSetRealTimeAllowance = 306;
  { (NameAddress, ParentId or 0): a named scheduling group in group
    ParentId (0: the top); returns its id. Root only. ErrorExists for a
    name in use, ErrorTooManyHandles when there are 64. }
  CallCreateSchedulingGroup = 307;
  { (GroupId): removes an empty group (ErrorBusy if anything is in it). }
  CallDeleteSchedulingGroup = 308;
  { (GroupId, Weight, QuotaNanoseconds, PeriodNanoseconds): its weight
    among its siblings (1-10000, 100 each by default) and its hard cap
    (Quota of every Period, 0: none; the period 1 ms - 1 s). Root only. }
  CallSetSchedulingGroupLimits = 309;
  { (ProcessId or 0, GroupId or 0): puts a process in a named group (0:
    the top); the processes it starts are put there too. Root only. }
  CallMoveToSchedulingGroup = 310;
  { (BufferAddress, Capacity): the named groups, one TAbiSchedulingGroup
    each; returns how many there are. }
  CallListSchedulingGroups = 311;
  { (ProcessorIndex, Online): takes a processor out of scheduling (0) or
    puts it back (1): its threads, timed waits and timers move to the
    others, no new device interrupt goes there; it idles until brought
    back. Root only. ErrorInvalidArgument for the boot processor or the
    last one taking threads, ErrorBusy while another change runs. }
  CallSetProcessorOnline = 312;
  { (ProcessId or 0, BufferAddress, Capacity): how the threads of a
    process are scheduled, one TAbiThreadSchedulingDetails each, as many
    as fit in Capacity records; returns how many threads there are.
    Anyone may list any process's; ErrorNotFound if none has that id. }
  CallListThreadScheduling = 313;
  { (ProcessId, ThreadId or AllThreadsOfProcess, Qos): CallSetThreadQos
    for a thread of another process (or every thread of it). Root, or a
    caller of the process's user (as for its nice value); the raises of
    Interactive and Responsive count as in CallSetThreadQos, by the
    target's class. ErrorNotFound for a thread the process does not
    have. }
  CallSetProcessThreadQos = 314;
  { (ProcessId, ThreadId or AllThreadsOfProcess, Policy, Priority,
    ParametersAddress): CallSetThreadScheduling for a thread of another
    process (or every thread of it). Root may set any; a caller of the
    process's user up to the target's real-time allowance. ErrorBusy
    when the deadline threads would not fit (admission). }
  CallSetProcessThreadScheduling = 315;
  { (InformationAddress): how the processors' clocks are driven, as a
    TAbiPerformanceControl: the driver, the power profile, the thermal
    ceiling, the limits CallSetPerformanceLimits set, the rated
    frequencies. }
  CallGetPerformanceControl = 316;
  { (BufferAddress, Capacity): every processor's clock request, one
    TAbiProcessorPerformance each; returns how many processors there
    are. }
  CallListProcessorPerformance = 317;
  { (MinimumLevel, MaximumLevel): the range of levels (0 ..
    PerformanceLevelScale) every processor's request is held within,
    under any thermal ceiling (0 and PerformanceLevelScale: no limit).
    Root only; ErrorInvalidArgument if Minimum is above Maximum. Kept
    until the next boot. }
  CallSetPerformanceLimits = 318;
  { (Operation, AdapterIndex, Address, Length, Argument): a request to
    the wireless (802.11) layer, Wireless* in Abi.Wireless.inc: the
    adapters, their status, the networks found and the regulatory rules
    for anyone; joining, keys, the radio and the simulator for root. }
  CallWirelessRequest = 319;
  { (AdapterIndex, BufferAddress, Capacity, TimeoutMilliseconds): takes
    the adapter's next event (a TAbiWirelessEvent, copied up to Capacity
    bytes; AdapterIndex WirelessSimulatorQueue for the simulator's),
    waiting at most TimeoutMilliseconds; returns the bytes copied.
    ErrorTimedOut when none came. Root only. }
  CallReadWirelessEvent = 320;
  { (Operation, PathAddress, Address): encrypted folders and their keys,
    Encryption* in Abi.Encryption.inc: adding and removing keys for
    root, a folder's policy for its owner. }
  CallEncryptionRequest = 321;
  { (Code, Level): the character key Code (scan code set 1, below
    KeyCodeExtended) types in the keyboards' layout at Level
    (KeyLevelPlain, KeyLevelShifted, KeyLevelAltGr,
    KeyLevelShiftedAltGr): its code point,
    with KeyDeadFlag added for a dead key (an accent typed with the next
    key); 0 if it types nothing there (a modifier, a function key, an
    extended key). What a program shows as a key's name (a game's
    controls), the same table the keyboards type through. }
  CallDescribeKeyCharacter = 322;

  { --- Processor state (323-) ------------------------------------------ }

  { (ContextAddress, FloatingPointStateAddress or 0): CallContinue that
    also loads the floating point and vector registers from the image
    at FloatingPointStateAddress (an exception's or a signal's record
    names one: AbiFloatingPointStateSize bytes, x86-64 XSAVE's layout,
    AArch64 V0-V31, FPCR, FPSR). The control and status values are
    taken as far as the processor allows them (MXCSR's reserved bits
    cleared). Does not return. }
  CallContinueWithState = 323;
  { (Who, UsageAddress): getrusage: the processor time and the most
    memory of the calling process (ResourceUsageSelf: its threads, the
    ended ones too), of the calling thread (ResourceUsageThread) or of
    the children it has waited for and theirs (ResourceUsageChildren),
    as a TAbiResourceUsage. }
  CallGetResourceUsage = 324;
  { (Address, ExpectedValue, Nanoseconds or -1): CallWaitOnAddress with
    the timeout in nanoseconds (-1: none), to the clock's precision. }
  CallWaitOnAddressFor = 325;
  { (Nanoseconds, RemainingAddress or 0): sleeps that long, to the
    clock's precision; ErrorInterrupted when a signal or the end of the
    process cuts it short, and then the nanoseconds left (a QWord) at
    RemainingAddress. }
  CallSleepFor = 326;
  { (ThreadId or 0, BufferAddress, ByteCount): the processors one thread
    of the calling process may run on, as CallGetAffinitySet gives a
    process's (0: the calling thread). ErrorNoSuchProcess for an id that
    is no thread of the process. Returns the size of the kernel's sets. }
  CallGetThreadAffinitySet = 327;
  { (ThreadId or 0, BufferAddress, ByteCount): sets it, for that thread
    alone (setting the process's affinity sets every thread's again).
    ErrorInvalidArgument if it names no online processor. }
  CallSetThreadAffinitySet = 328;
  { (): the index of the processor the calling thread runs on (it may
    be moved right after). }
  CallGetCurrentProcessor = 329;
  { (Scope): a memory barrier on every processor running a thread of
    the calling process (MemoryBarrierProcess) or on all of them
    (MemoryBarrierAllProcessors): each was interrupted and answered
    before the call returns (membarrier). }
  CallMemoryBarrier = 330;
  { (Request): reads, writes or lists a UEFI variable (a
    TAbiFirmwareVariableRequest, Abi.FirmwareVariables.inc). Root only. }
  CallFirmwareVariable = 331;
  { 332: CallLoadKeyboardLayout (Abi.KeyboardLayouts.inc). }
  { (Operation, OffsetSeconds, StateAddress): the battery backed clock's
    offset from UTC, in seconds (0: it keeps UTC; a zone's offset when
    it keeps local time, as Windows keeps it), within
    -HardwareClockMaximumOffset..HardwareClockMaximumOffset
    (ErrorInvalidArgument). HardwareClockQuery (anyone) changes
    nothing. The others are root's (ErrorNotPermitted):
    HardwareClockReinterpret gives the offset the battery backed
    clock's reading was in: while the wall clock is still that reading
    (taken at start as UTC, or with the offset given before; not set
    since) it moves by the old offset less the new one, else the
    battery backed clock is written in the new one. HardwareClockSet
    gives the offset from now on (daylight saving began or ended):
    the battery backed clock is written in it. If StateAddress is not
    0, the TAbiHardwareClockState there gets the state after the
    call. }
  CallHardwareClockOffset = 333;

  CallCount = 334;

  { CallSetProcessThreadQos, CallSetProcessThreadScheduling: every
    thread of the process. }
  AllThreadsOfProcess = 0;
  { Performance levels: 0 (the slowest) .. PerformanceLevelScale (the
    fastest the processor offers). }
  PerformanceLevelScale = 1024;
  { TAbiPerformanceControl.Flags. }
  PerformanceControlDriven = $01;
  PerformanceControlLimited = $02;
  PerformanceControlThermalCeiling = $04;
  { TAbiThreadSchedulingDetails.Flags. }
  ThreadSchedulingBoosted = $01;
  ThreadSchedulingPriorityInherited = $02;
  ThreadSchedulingDeadlineThrottled = $04;
  ThreadSchedulingDefaultAffinity = $08;

  SchedulingPolicyNormal = 0;
  SchedulingPolicyFirstInFirstOut = 1;
  SchedulingPolicyRoundRobin = 2;
  SchedulingPolicyDeadline = 3;

  ThreadQosInteractive = 0;
  ThreadQosResponsive = 1;
  ThreadQosDefault = 2;
  ThreadQosUtility = 3;
  ThreadQosBackground = 4;
  ThreadQosMaintenance = 5;

  PowerProfilePerformance = 0;
  PowerProfileBalanced = 1;
  PowerProfilePowerSaver = 2;

  { The word of a priority-inheriting lock (CallLockAddress): 0 when
    free, else the owner's thread id in the low 30 bits, with
    AddressLockWaiters set while threads wait in the kernel. User mode
    takes a free lock by compare and exchange of 0 with its thread id
    and gives it up by exchanging its id back to 0; when either fails
    it calls the kernel. }
  AddressLockOwnerMask = $3FFFFFFF;
  AddressLockOwnerDied = $40000000;
  AddressLockWaiters = $80000000;

  { The Direction of CallControlHandleWithData. }
  ControlDataIn = 1;
  ControlDataOut = 2;
  MaximumControlDataBytes = 16383;

  { CallSyncMemory flags (the Linux MS_* values). }
  SyncMemoryAsync = 1;
  SyncMemoryInvalidate = 2;
  SyncMemoryWait = 4;

  { CallQueryMemoryResidency bits. }
  PageResidencyResident = $01;
  PageResidencyMapped = $02;
  PageResidencyDirty = $04;

  { CallTrimMappedFiles flags. }
  TrimMappedPagesToo = $01;

  { CallWaitForChild flags (the Linux values). }
  WaitNoHang = 1;
  WaitUntraced = 2;
  WaitContinued = 8;

  { CallSetSignalMask. }
  SignalBlock = 0;
  SignalUnblock = 1;
  SignalSetMask = 2;
  { CallSetSignalDisposition. }
  SignalDispositionDefault = 0;
  SignalDispositionIgnore = 1;
  SignalDispositionHandle = 2;
  SignalFlagResetHandler = $01;
  { The signals (the Linux numbers). }
  HighestSignal = 64;
  SignalHangUp = 1;
  SignalInterrupt = 2;
  SignalQuit = 3;
  SignalIllegalInstruction = 4;
  SignalTrap = 5;
  SignalAbort = 6;
  SignalBus = 7;
  SignalFloatingPoint = 8;
  SignalKill = 9;
  SignalUser1 = 10;
  SignalSegmentation = 11;
  SignalUser2 = 12;
  SignalPipe = 13;
  SignalAlarm = 14;
  SignalTerminate = 15;
  SignalChild = 17;
  SignalContinue = 18;
  SignalStop = 19;
  SignalTerminalStop = 20;
  SignalTerminalInput = 21;
  SignalTerminalOutput = 22;
  SignalUrgent = 23;
  SignalWindowChanged = 28;
  { TAbiSignalRecord.Code. }
  SignalFromProcess = 0;
  SignalFromKernel = 1;
  { sigqueue (CallQueueSignal). }
  SignalFromQueue = 2;
  { A POSIX timer's expiry. }
  SignalFromTimer = 3;
  { Sent to one thread (CallSendThreadSignal: tgkill, pthread_kill). }
  SignalFromThreadKill = 4;
  { CallSetSignalDisposition flags: a system call the handler cut short
    is made again (SA_RESTART; not the calls POSIX never restarts: the
    waits for signals, sleeps, poll and select), the handler runs on the
    alternate signal stack (SA_ONSTACK). }
  SignalFlagRestart = $02;
  SignalFlagOnStack = $04;
  SignalVirtualAlarm = 26;
  SignalProfile = 27;
  { The real-time signals (they queue). }
  FirstRealTimeSignal = 32;
  { CallQueueSignal. }
  MaximumQueuedSignals = 1024;
  { TAbiSignalStack.Flags (the Linux SS_* values). }
  SignalStackOnStack = 1;
  SignalStackDisable = 2;
  MinimumSignalStackSize = 2048;
  { The POSIX timers (CallCreatePosixTimer). }
  MaximumPosixTimers = 64;
  { Clock ids (the Linux values). A processor-time clock of a given
    process or thread is negative: not (Id shl 3), plus
    PosixClockCpuScheduled, plus PosixClockCpuPerThread for a thread. }
  PosixClockRealTime = 0;
  PosixClockMonotonic = 1;
  PosixClockProcessTime = 2;
  PosixClockThreadTime = 3;
  PosixClockMonotonicRaw = 4;
  PosixClockRealTimeCoarse = 5;
  PosixClockMonotonicCoarse = 6;
  PosixClockBootTime = 7;
  PosixClockCpuScheduled = 2;
  PosixClockCpuPerThread = 4;
  { TAbiTimerEvent.Notify (the Linux SIGEV_* values, but for the event:
    TimerNotifyEvent signals an event handle, and the C library runs
    SIGEV_THREAD's function on a thread that waits for it). }
  TimerNotifySignal = 0;
  TimerNotifyNone = 1;
  TimerNotifyEvent = 2;
  { CallSetPosixTimer flags: TimerAbsolute (with the timer descriptors',
    Abi.EventDescriptors.inc). }
  { CallSetIntervalTimer. }
  IntervalTimerReal = 0;
  IntervalTimerVirtual = 1;
  IntervalTimerProfile = 2;

  { CallUnmountVolume flags. }
  UnmountForce = $01;
  UnmountLazy = $02;
  { CallMountVolume flags (see there). }
  MountBind = $01;
  MountRecursive = $02;
  MountRemount = $04;
  MountMakeShared = $08;
  MountMakeSlave = $10;
  MountMakePrivate = $20;
  MountMakeUnbindable = $40;
  MountNewNamespace = $80;
  MountMove = $100;
  MountWritePolicy = $200;
  { CallGetFileTimes flags. }
  FileTimesFollowLinks = $01;
  { TAbiFileTimes.Flags: the birth time is known. }
  FileTimesHasBirthTime = $01;

  AbiMountTextCapacity = 256;

  AbiModuleNameCapacity = 64;

  TimeWallClock = 0;
  TimeUptimeMilliseconds = 1;
  TimeUptimeNanoseconds = 2;

  TimeZoneNameCapacity = 48;

  { CallAdjustWallClock flags. }
  AdjustGradually = $01;
  AdjustQueryOnly = $02;

  { CallHardwareClockOffset operations. }
  HardwareClockQuery = 0;
  HardwareClockSet = 1;
  HardwareClockReinterpret = 2;
  HardwareClockMaximumOffset = 86400;
  { TAbiHardwareClockState.Flags. }
  { An offset was given since start (else 0 is assumed). }
  HardwareClockOffsetGiven = $01;
  { The wall clock is still the battery backed clock's last reading
    (at start or resume), not set since: HardwareClockReinterpret moves
    it. }
  HardwareClockIsReading = $02;
  { This call moved the wall clock (MovedSeconds). }
  HardwareClockReadingCorrected = $04;
  { This call wrote the battery backed clock with the new offset. }
  HardwareClockRewritten = $08;

  { Power information. }
  AbiIdleStateCapacity = 8;
  AbiIdleStateNameCapacity = 16;
  AbiThermalZoneNameCapacity = 32;
  AbiBatteryTextCapacity = 32;
  { TAbiProcessorPower.Flags. }
  ProcessorPowerTickless = $01;
  { The clock rate can be changed (the Raspberry Pi's firmware). }
  ProcessorPowerClockScaling = $02;
  { A thermal limit holds the processors back now. }
  ProcessorPowerThrottled = $04;
  { A fan is driven, and it runs now. }
  ProcessorPowerFanControlled = $08;
  ProcessorPowerFanRunning = $10;
  AbiClockNameCapacity = 48;
  { TAbiClockInformation.Flags. }
  ClockInformationCounterInvariant = $0001;
  ClockInformationHpetPresent = $0002;
  ClockInformationHpet64Bit = $0004;
  ClockInformationHpetLegacyCapable = $0008;
  { Legacy replacement is on (the HPET drives IRQ 0 and 8). }
  ClockInformationHpetLegacyInUse = $0010;
  { The clock was chosen by the clocksource kernel option. }
  ClockInformationClockForced = $0020;
  { The time stamp counter is compared with the HPET once a second. }
  ClockInformationClockWatched = $0040;
  { The watchdog found the counter drifting and moved the clock to the
    HPET. }
  ClockInformationClockFellBack = $0080;
  { The platform's timer wakes processors in deep idle states (not the
    boot processor's clock). }
  ClockInformationBroadcastDevice = $0100;
  { Programs read the time from the clock page (else they make the
    system call). }
  ClockInformationClockPageCounter = $0200;
  { TAbiThermalZone.Kind. }
  ThermalZoneAcpi = 1;
  ThermalZoneFirmware = 2;
  { A trip point that is not there. }
  ThermalTripNone = Low(LongInt);
  { TAbiBattery.State bits (ACPI _BST). }
  BatteryDischarging = $01;
  BatteryCharging = $02;
  BatteryCritical = $04;
  { TAbiBattery.PowerUnit: milliwatts and milliwatt-hours, or
    milliamperes and milliampere-hours. }
  BatteryUnitPower = 0;
  BatteryUnitCurrent = 1;
  { A battery value that is not known. }
  BatteryValueUnknown = High(LongWord);
  { TAbiWakeSource.Kind. }
  WakeSourceOther = 0;
  WakeSourcePowerButton = 1;
  WakeSourceSleepButton = 2;
  WakeSourceLid = 3;
  WakeSourceUsb = 4;
  WakeSourceNetwork = 5;
  WakeSourceAlarm = 6;
  AbiWakeSourceNameCapacity = 48;
  { The backlight's levels (CallSetBacklight, TAbiPlatformState). }
  BacklightLevelScale = 1000;
  { TAbiPlatformState.LidState and AdapterState. }
  PlatformStateUnknown = 0;
  LidOpen = 1;
  LidClosed = 2;
  AdapterOnline = 1;
  AdapterOffline = 2;
  { What closing the lid does (PlatformControlLidAction). }
  LidActionNothing = 0;
  { The backlight goes off until the lid opens. }
  LidActionBlank = 1;
  { Suspend (to RAM, or to idle where the firmware asks for modern
    standby or has no S3; the backlight off where it fails). }
  LidActionSuspend = 2;
  LidActionLast = LidActionSuspend;
  { CallSetPlatformControl's controls. }
  { Value: the battery's charge limit in percent (PlatformChargeLimitMinimum
    to 100; 100: none). The embedded controller keeps it until power is
    lost; the system settings service gives it again at every boot. }
  PlatformControlChargeLimit = 1;
  { Value: (fan shl 8) or the duty in percent (0-100); or (fan shl 8) or
    PlatformFanAutomatic to give the fan back to the embedded
    controller. Fan 255: every fan. }
  PlatformControlFanDuty = 2;
  { Value: LidAction*. }
  PlatformControlLidAction = 3;
  { Value: the keyboard backlight in percent (0-100), every keyboard
    light (the keyboard modules', the embedded controller's). Not kept
    by the lights: the system settings service gives it at every boot. }
  PlatformControlKeyboardBacklight = 4;
  { Value: 1 to let the ambient light sensor set the backlight, 0 not to
    (the default). }
  PlatformControlAutoBrightness = 5;
  { Value: Usb4TunnelPolicy*: which tunnels the USB4 connection manager
    sets up for devices on its own. The system settings service gives
    it again at every boot; the kernel option usb4tunnels= overrides
    it. }
  PlatformControlUsb4Policy = 6;
  { Value: a USB4 device router's UID (TAbiUsb4Router.Uid), or 0 for
    every connected device: its PCIe tunnel is allowed now (policy Ask)
    and until it is unplugged. ErrorNotFound if no such device. }
  PlatformControlUsb4Approve = 7;
  { No tunnels; devices are only listed. }
  Usb4TunnelPolicyNever = 0;
  { USB3 and DisplayPort tunnels at once, PCIe once approved. }
  Usb4TunnelPolicyAsk = 1;
  { Every tunnel at once. }
  Usb4TunnelPolicyAlways = 2;
  PlatformChargeLimitMinimum = 50;
  PlatformFanAutomatic = $FF;
  PlatformAllFans = $FF;
  { TAbiPlatformState.Flags. }
  PlatformHasLid = $0001;
  PlatformHasAdapter = $0002;
  PlatformHasBacklight = $0004;
  { The embedded controller answers (TAbiPlatformState.ControllerName). }
  PlatformHasController = $0008;
  PlatformHasChargeLimit = $0010;
  { The embedded controller's battery fields are read. }
  PlatformHasControllerBattery = $0020;
  { A fan runs at a duty set by hand. }
  PlatformFanManual = $0040;
  { The backlight is off because the lid is closed. }
  PlatformBacklightBlanked = $0080;
  { Suspending is possible (the lid's suspend action can work). }
  PlatformCanSuspend = $0100;
  { TAbiPlatformState.KeyboardBacklight* are read. }
  PlatformHasKeyboardBacklight = $0200;
  { TAbiPlatformState.Ambient* are read. }
  PlatformHasAmbientLight = $0400;
  { The ambient light sets the backlight (PlatformControlAutoBrightness). }
  PlatformAutoBrightness = $0800;
  { TAbiPlatformState.UsbCPorts are read (the embedded controller's). }
  PlatformHasUsbCPorts = $1000;
  { Suspending suspends to idle (TAbiPlatformState.IdleSleep*). }
  PlatformSuspendsToIdle = $2000;
  AbiPlatformNameCapacity = 32;
  AbiPlatformLongNameCapacity = 48;
  AbiPlatformUsbCPortCapacity = 8;
  { TAbiUsbCPort.Flags. }
  UsbCPortConnected = $0001;
  { The machine gives power on it. }
  UsbCPortPowerSource = $0002;
  { The machine takes power from it (a charger). }
  UsbCPortPowerSink = $0004;
  { It takes power and charges the battery from it. }
  UsbCPortCharging = $0008;
  { The machine is the USB host on it. }
  UsbCPortDataHost = $0010;
  UsbCPortPdCapable = $0020;
  UsbCPortUsb = $0040;
  UsbCPortDisplayPort = $0080;
  UsbCPortUsb4 = $0100;
  UsbCPortThunderbolt = $0200;
  { TAbiUsbCPort.ChargerType (the ChromeOS EC's numbers). }
  UsbCChargerNone = 0;
  UsbCChargerPd = 1;
  UsbCChargerTypeC = 2;
  UsbCChargerProprietary = 3;
  UsbCChargerBc12Dcp = 4;
  UsbCChargerBc12Cdp = 5;
  UsbCChargerBc12Sdp = 6;
  UsbCChargerOther = 7;
  UsbCChargerVbus = 8;
  UsbCChargerUnknown = 9;
  UsbCChargerDedicated = 10;
  { TAbiPlatformState.IdleSleepWakeReasons. }
  SleepWokeByPowerButton = $01;
  SleepWokeBySleepButton = $02;
  SleepWokeByLid = $04;
  SleepWokeByAlarm = $08;
  { A wake device's event (a USB controller's). }
  SleepWokeByDevice = $10;
  SleepWokeByKeyboard = $20;
  { A timer or a request with no better name. }
  SleepWokeByOther = $40;
  { TAbiPlatformState.IdleSleepS0i3. }
  S0i3NotKnown = 0;
  S0i3Reached = 1;
  S0i3NotReached = 2;
  AbiPlatformFanCapacity = 4;
  AbiPlatformSensorCapacity = 16;
  { A temperature not known. }
  PlatformTemperatureUnknown = Low(LongInt);

  { TAbiCoolingDevice.Kind. }
  CoolingAcpiFan = 1;
  CoolingBoardFan = 2;
  { An ACPI device's own cooling (a fan's driver, a DPTF charger's
    performance states): driven by the zones whose _ALx lists it, if any. }
  CoolingAcpiDevice = 3;
  AbiCoolingNameCapacity = 48;
  { TAbiPerformanceState.Flags. }
  PerformanceStateCurrent = $01;
  { Above the firmware's limit (_PPC) or the thermal limit. }
  PerformanceStateNotAllowed = $02;
  KeyboardLayoutNameCapacity = 16;
  KeyboardLayoutDescriptionCapacity = 48;
  { The key repeat: the delay before a held key repeats, and the rate it
    then repeats at (what PS/2 keyboards can do). }
  MinimumKeyRepeatDelay = 250;
  MaximumKeyRepeatDelay = 1000;
  MinimumKeyRepeatRate = 2;
  MaximumKeyRepeatRate = 30;

  { How long a shutdown waits for the process watching it. }
  ShutdownCoordinatorSeconds = 30;

  EventManualReset = $01;
  EventSignaled = $02;
  TimerManualReset = $01;
  MaximumWaitHandles = 64;
  { The highest limit a semaphore may have. }
  MaximumSemaphoreLimit = $7FFFFFFF;
  { CallWaitForHandles: every handle at once. }
  WaitForAll = $01;
  MaximumPortNameLength = 24;
  { TAbiChannelPeer.ProcessName, ended by a zero. }
  ChannelPeerNameCapacity = 32;
  MaximumMessageBytes = 16 * 1024;
  MaximumMessageHandles = 8;
  MaximumQueuedMessages = 64;
  { Connections waiting at a port to be accepted (CallConnectPort is
    refused with ErrorBusy past it): a server of programs that connect
    for each request, as the log service's writers do, sees bursts. }
  MaximumPendingConnections = 64;

  ShutdownPowerOff = 0;
  ShutdownReboot = 1;
  ShutdownHalt = 2;

  { Exit status of a process ended by an exception nobody dispatched. }
  ExitStatusException = 139;
  { Exit status of a process ended because memory ran out (as by
    SIGKILL). }
  ExitStatusOutOfMemory = 137;

  { TAbiExceptionRecord.Code }
  ExceptionAccessViolation = 1;
  ExceptionIntegerDivide = 2;
  ExceptionIntegerOverflow = 3;
  ExceptionBoundRange = 4;
  ExceptionIllegalInstruction = 5;
  ExceptionBreakpoint = 6;
  ExceptionFloatingPoint = 7;
  ExceptionSimdFloatingPoint = 8;
  ExceptionAlignment = 9;
  ExceptionPrivilegedOperation = 10;
  { The stack ran into its reserve; the reserve now holds the record and
    is armed again once the stack is well clear of it. }
  ExceptionStackOverflow = 11;
  { The first touch of a guard page (MemoryGuard); the guard is gone
    from that page now. The runtime raises it as an access violation. }
  ExceptionGuardPage = 12;
  { TAbiExceptionRecord.Access for access violations }
  AccessKindRead = 0;
  AccessKindWrite = 1;
  AccessKindExecute = 8;

  { CallWaitForProcessChange: the process stopped instead of exiting. }
  WaitStatusStopped = 256;

  { --- Debug ports (CallCreateDebugPort and the calls after it) -------- }

  { CallCreateDebugPort flags. }
  DebugPortEndOnClose = $01;

  { TAbiDebugEvent.Kind }
  { The process started (its first thread, before it runs) or was
    attached: Address and Size its program's image (the pages its
    segments cover), LoadBias what was added to its link addresses,
    EntryPoint where the program starts, Path its file. }
  DebugEventProcessStarted = 1;
  { A thread started (before it runs): Address its start routine. }
  DebugEventThreadStarted = 2;
  DebugEventThreadExited = 3;
  { The process ended (ExitCode). Nothing is held; it is continued only
    to take it off the port, and it is the last event of the process. }
  DebugEventProcessExited = 4;
  { A library was loaded (its initializers have not run yet): Address,
    Size, LoadBias and Path as for the program. }
  DebugEventModuleLoaded = 5;
  { A breakpoint instruction: Address is the instruction; the thread's
    registers are as the processor left them (on x86-64 the instruction
    pointer is after the INT3, on AArch64 it is at the BRK). }
  DebugEventBreakpoint = 6;
  { A single step ended (the trace flag, which the kernel clears now) or
    a debug register matched (DebugStatus: DR6). Address: where the
    thread is. }
  DebugEventSingleStep = 7;
  { A processor exception (ExceptionCode: Exception*, ExceptionAccess,
    Address the instruction, FaultAddress for access violations), first
    reported before the program's dispatcher sees it
    (DebugEventFirstChance), and again, without the flag, when nothing
    would take it and the process would end. }
  DebugEventException = 8;
  { CallBreakProcess: Address is where the thread is. }
  DebugEventBreakRequested = 9;
  { CallWriteDebugOutput: Address and Size the text in the process. }
  DebugEventOutput = 10;

  { TAbiDebugEvent.Flags }
  DebugEventFirstChance = $01;
  { Made up when a running process was attached (CallAttachDebugPort):
    nobody waits for it, and its thread may be anywhere. }
  DebugEventSynthetic = $02;

  { CallContinueDebugEvent dispositions. }
  DebugContinueHandled = 0;
  DebugContinueNotHandled = 1;

  { TAbiDebugContext.Parts: what CallSetThreadContext changes. }
  DebugContextRegisters = $01;
  DebugContextFloatingPoint = $02;
  DebugContextDebugRegisters = $04;
  DebugContextThreadPointer = $08;

  AbiDebugPathCapacity = 1024;
{$ifdef CPUAARCH64}
  { V0-V31, then FPCR and FPSR. }
  AbiFloatingPointStateSize = 528;
{$else}
  { The XSAVE area in its standard layout: FXSAVE's 512 bytes (all a
    processor without XSAVE fills), the XSAVE header, then AVX's upper
    halves of YMM0-15 at 576. }
  AbiFloatingPointStateSize = 1024;
{$endif}

  { "Leave unchanged" for CallSetUserIds and CallSetGroupIds. }
  IdUnchanged = -1;
  { Nice values: -20 (most favoured) .. 19 (least). }
  NiceLowest = -20;
  NiceHighest = 19;
  MaximumSupplementaryGroups = 32;
  { Process states in TAbiProcessInformation and TAbiProcessDetails:
    running (a thread runs or is ready to), waiting for something,
    ending, stopped (job control). }
  ProcessStateRunning = 0;
  ProcessStateSleeping = 1;
  ProcessStateExiting = 2;
  ProcessStateStopped = 3;
  { TAbiProcessDetails.Flags: its command line is another user's, kept
    from the caller; Ctrl-C does not end it (an interactive shell). }
  ProcessDetailsCommandLineHidden = $01;
  ProcessDetailsIgnoresInterrupt = $02;
  { It is in a job (CallAssignProcessToJob). }
  ProcessDetailsInJob = $04;

  { --- Arguments ------------------------------------------------------- }

  { Timeout of CallWaitForProcess meaning "wait as long as it takes". }
  InfiniteWait = -1;

  { Handle of the thread calls meaning "the calling thread". }
  CurrentThreadHandle = -1;
  { Every thread of the calling process (CallSetThreadQos). }
  EveryThreadHandle = -3;
  { Process handle of CallAssignProcessToJob meaning "the caller". }
  CurrentProcessHandle = -1;

  { Priority classes (CallSetPriorityClass), lowest first: the base
    priority of every thread of a process, which nice moves within its
    class. Idle: runs only when nothing else wants to (a hidden tab's
    renderer); Background: below ordinary programs (a browser's content
    processes); Normal: ordinary programs (the default, and what a
    process started by one in a higher class gets); Interactive: what
    the user drives the system with (the desktop, the task manager, the
    session manager); System: the display server and input. A process
    in the Idle or Background class passes it on to what it starts. }
  PriorityClassIdle = 0;
  PriorityClassBackground = 1;
  PriorityClassNormal = 2;
  PriorityClassInteractive = 3;
  PriorityClassSystem = 4;
  PriorityClassHighest = 4;
  PriorityClassQuery = $FF;

  { CallSetJobLimit's limits. }
  JobLimitCommit = 1;
  ThreadPriorityOffsetLowest = -15;
  ThreadPriorityOffsetHighest = 15;
  ThreadPriorityOffsetBias = 15;
  { CallGetResourceUsage (the Linux RUSAGE_* values). }
  ResourceUsageSelf = 0;
  ResourceUsageThread = 1;
  ResourceUsageChildren = -1;

  { The main thread's stack (with its reserve at the bottom): the C
    library's RLIMIT_STACK. }
  MainThreadStackSize = 8 * 1024 * 1024;
  { Stack size CallCreateThread uses when given 0, and its limit. }
  DefaultThreadStackSize = 1024 * 1024;
  MaximumThreadStackSize = 64 * 1024 * 1024;

{$ifdef CPUAARCH64}
  { The thread control block of every user thread. Its layout is the C
    library's (mlibc's Tcb; toolchain/mlibc/sysdeps/freepascalos checks
    that the two agree), so that C libraries loaded into a Pascal
    program run on the program's threads. AArch64 TLS variant I: the
    thread pointer (TPIDR_EL0) points at the ABI's 16 bytes, static
    thread-local storage follows them, and the C library's block ends
    with them: the rest of it lies below the thread pointer, in
    ThreadBlockBelowSize bytes that are zero when a thread starts. There
    the two words mlibc's dynamic linker keeps for its thread-local
    storage vector are the user runtime's (in a Pascal program the
    dynamic linker is the kernel with libsystem): the runtime word
    (libsystem keeps the thread's threadvar block there) and the dynamic
    thread-local storage vector (Sys.DynamicTls in rtl/fpc); then comes
    the thread id (32 bits), which the kernel fills in and the C
    library's locks use. }
  ThreadBlockSize = 16;
  ThreadBlockBelowSize = 240;
  ThreadBlockRuntimeOffset = -120;
  ThreadBlockDynamicVectorOffset = -112;
  ThreadBlockIdOffset = -104;
{$else}
  { The thread control block the thread pointer (%fs base) of every user
    thread points at (x86-64 TLS variant II: static thread-local storage
    lies just below it). Its layout is the C library's (mlibc's Tcb;
    toolchain/mlibc/sysdeps/freepascalos checks that the two agree), so
    that C libraries loaded into a Pascal program run on the program's
    threads: the self pointer (%fs:0), which the kernel fills in; the
    two words mlibc's dynamic linker keeps for its thread-local storage
    vector, which are the user runtime's (in a Pascal program the
    dynamic linker is the kernel with libsystem): the runtime word
    (libsystem keeps the thread's threadvar block there) and the dynamic
    thread-local storage vector (Sys.DynamicTls in rtl/fpc); the thread
    id (32 bits), which the kernel fills in and the C library's locks
    use; the stack protector's guard at %fs:0x28, where the compilers
    look for it. The rest is zero when a thread starts and belongs to
    the C library. }
  ThreadBlockSelfOffset = 0;
  ThreadBlockRuntimeOffset = 8;
  ThreadBlockDynamicVectorOffset = 16;
  ThreadBlockIdOffset = 24;
  ThreadBlockSize = 256;
{$endif}

  { Auxiliary vector entries the kernel adds to the initial stack for
    the user runtime: the initializers (DT_INIT, DT_INIT_ARRAY) and
    finalizers (DT_FINI_ARRAY, DT_FINI) of the program and its libraries,
    as arrays of code addresses in the order they must be called. }
  AuxiliaryInitializers = $1000;
  AuxiliaryInitializerCount = $1001;
  AuxiliaryFinalizers = $1002;
  AuxiliaryFinalizerCount = $1003;
  { The address of the clock page (a read-only TAbiClockPage the kernel
    keeps up to date), so the runtime reads the time without a system
    call. }
  AuxiliaryClockPage = $1004;

  { TAbiClockPage.Mode: how the time is read from the page. }
  { The page cannot give the time (the kernel's clock is not a counter
    the program may read, such as KVM's paravirtual clock): use
    CallGetPreciseTime. }
  ClockPageModeSystemCall = 0;
  { The processor's counter (RDTSC on x86-64, CNTVCT_EL0 on AArch64)
    with CounterOrigin, OriginNanoseconds and CounterFrequency. }
  ClockPageModeCounter = 1;

  { Fields of TAbiAttributeChanges that apply. }
  ChangeFieldMode = $01;
  ChangeFieldOwner = $02;
  ChangeFieldGroup = $04;
  ChangeFieldModificationTime = $08;
  ChangeFieldAccessTime = $10;
  { The given times are "now": the kernel fills them in, and someone with
    write permission may do this to a file they do not own. }
  ChangeFieldTimesAreNow = $20;
  { TAbiAttributeChanges has ModificationNanoseconds and
    AccessNanoseconds for the times given (utimensat); without it the
    record may end before them and the times are whole seconds. }
  ChangeFieldNanoseconds = $40;
  { One time is "now" (utimensat's UTIME_NOW for that time alone): the
    kernel fills it in to the nanosecond and the given value is not
    read; it implies the time's own field. When every time changed is
    "now" this counts as ChangeFieldTimesAreNow. }
  ChangeFieldAccessTimeIsNow = $80;
  ChangeFieldModificationTimeIsNow = $100;

  { Requests of CallControlHandle (on a console handle). }
  ControlGetConsoleMode = 1;
  ControlSetConsoleMode = 2;
  { Returns rows shl 16 or columns. }
  ControlGetConsoleSize = 3;
  { The process group that Ctrl-C ends. }
  ControlSetForegroundGroup = 4;
  ControlGetForegroundGroup = 5;
  { Sets the size (rows shl 16 or columns): what the terminal's window
    shows. Programs are not told; they ask with ControlGetConsoleSize
    when they lay something out. }
  ControlSetConsoleSize = 6;
  { N for the pseudo-terminal /dev/ptsN (either side); ErrorUnsupported
    for the console. }
  ControlGetTerminalNumber = 7;
  { Returns 1 (and forgets it) if Ctrl-C was passed to the reader since
    the last call, else 0. }
  ControlTakePendingInterrupt = 10;
  { How a read waits without line editing (termios' VMIN and VTIME, in
    milliseconds): the argument is the fewest characters a read waits
    for (ConsoleReadMinimumMask) or (the timeout in milliseconds shl
    ConsoleReadTimeoutShift). Minimum 1 and no timeout is the default:
    a read waits for one character and takes whatever else is there.
    With a timeout and minimum 0, a read waits at most that long for
    the first character (0 bytes if none came); with both, the timeout
    runs between characters once the first came; with neither, a read
    never waits (0 bytes when nothing was typed). A read never waits
    for more than it asked for. Setting the mode (ControlSetConsoleMode)
    puts the default back, so a program that changes the mode sets
    these after it, and one that never heard of them is not left with
    another program's. }
  ControlSetConsoleReadLimits = 11;
  ControlGetConsoleReadLimits = 12;
  { Throws away what was typed and not yet read. }
  ControlFlushConsoleInput = 13;
  ConsoleReadMinimumMask = $FFFF;
  ConsoleReadTimeoutShift = 16;
  { The longest read timeout: about 18 minutes. }
  ConsoleReadTimeoutLimit = $FFFFF;
  { Requests of CallControlHandle on an audio output (/dev/audio0,
    /dev/audio1...: each output's own file; /dev/audio: the default
    output's alias, whose streams follow the default when it changes).
    Each open of the device is a stream of its own, mixed with the
    others; requests about the output act on the one the stream plays
    on now. A
    format is the sample rate shl 16 or the channels shl 8 or the sample
    kind (AudioSample*): rates 8000 to 192000, 1 to 8 channels (in the
    WAVE order: front left, front right, centre, LFE, back left, back
    right, side left, side right). }
  ControlAudioGetFormat = 100;
  ControlAudioSetFormat = 101;
  { The stream's volume in percent (0-100). }
  ControlAudioGetVolume = 102;
  ControlAudioSetVolume = 103;
  { Waits until everything written to the stream has been played. }
  ControlAudioDrain = 104;
  { The output's volume (for every stream), percent. }
  ControlAudioGetMasterVolume = 105;
  ControlAudioSetMasterVolume = 106;
  { Bytes written to the stream and not yet mixed. }
  ControlAudioGetQueued = 107;
  { Frames of the stream mixed so far. }
  ControlAudioGetPosition = 108;
  { Audio inputs: frames dropped because the reader fell behind. }
  ControlAudioGetDropped = 109;
  { The output is muted (1) or not (0): it plays silence, its volume
    kept for when it is unmuted. }
  ControlAudioGetMute = 110;
  ControlAudioSetMute = 111;
  { The default output's number (0 for /dev/audio0, 1 for
    /dev/audio1...): where streams opened on /dev/audio play (moved there
    when it changes). Asked of, or set on, any output's file. }
  ControlAudioGetDefaultOutput = 112;
  ControlAudioSetDefaultOutput = 113;
  { What the output is: AudioOutputKind*. }
  ControlAudioGetKind = 114;
  { Drops what was written to the stream and not yet mixed (a player
    seeking or stopping); Information: the bytes dropped. }
  ControlAudioDiscard = 115;
  { The stream is paused (1: the mixer passes it by, keeping what it
    holds, and writing waits while its queue is full) or plays (0). }
  ControlAudioSetPaused = 116;
  { Microseconds from a frame being mixed (ControlAudioGetPosition) to
    its being heard: the periods mixed ahead of the hardware. }
  ControlAudioGetLatency = 117;
  { The number of the output the stream plays on now (N of /dev/audioN;
    for a stream of /dev/audio, the default it followed last). }
  ControlAudioGetOutputNumber = 118;
  { (CallControlHandleWithData, in and out) The output's equalizer for
    the route TAbiAudioEqualizer.Route names: what it holds now. }
  ControlAudioGetEqualizer = 119;
  { (CallControlHandleWithData, in) The output's equalizer for a route
    (AudioRoute*), used while the output sounds there: a preamp, up to
    AudioEqualizerMaximumBands biquads and a limiter, run by the mixer
    on the sum of the streams before the output's volume. Without
    AudioEqualizerEnabled the samples pass unchanged.
    ErrorInvalidArgument for a band that is not stable or a gain out of
    range. }
  ControlAudioSetEqualizer = 120;
  { Where the output sounds now (AudioRoute*): an HD Audio codec's
    speakers, or its headphones while they are plugged in. }
  ControlAudioGetRoute = 121;
  { What the hardware is, for defaults made for a machine: for HD Audio
    the codec's vendor and device id shl 32 or its subsystem id
    (10EC0295h shl 32 or F1110006h); 0 when it says nothing. }
  ControlAudioGetHardwareId = 122;

  { Routes of an output: the one an output without several has; an HD
    Audio codec's built-in speakers, headphone jack and line out. }
  AudioRouteMain = 0;
  AudioRouteSpeaker = 1;
  AudioRouteHeadphones = 2;
  AudioRouteLineOut = 3;
  AudioRouteCount = 4;

  { The equalizer's bands and fixed point (TAbiAudioEqualizer): each
    band's coefficients are Q28 (1 shl 28 is 1.0) of the difference
    equation y = B0 x + B1 x1 + B2 x2 - A1 y1 - A2 y2 (A0 divided out);
    the preamp and the limiter's ceiling are Q24 amplitudes (1 shl 24 is
    0 dB, the ceiling a fraction of full scale). }
  AudioEqualizerMaximumBands = 10;
  AudioEqualizerCoefficientShift = 28;
  AudioEqualizerGainShift = 24;
  { TAbiAudioEqualizer.Flags. }
  AudioEqualizerEnabled = $01;
  AudioEqualizerLimiter = $02;

  AudioOutputKindHdAudio = 1;
  AudioOutputKindAc97 = 2;
  AudioOutputKindUsb = 3;
  AudioOutputKindHdmi = 4;
  { Bluetooth headphones and speakers (A2DP). }
  AudioOutputKindBluetooth = 5;

  { The displays (/dev/display, then /dev/display1, /dev/display2...: the
    first is the one the firmware showed the boot on). Opening one takes
    it for the program (the first from the text console, which gets it
    back on closing); its framebuffer is mapped with CallMapHandle at
    offset 0 (pitch times height bytes). }
  { Width or (height shl 32), in pixels. }
  ControlDisplayGetSize = 200;
  { Bytes from one line of the framebuffer to the next. }
  ControlDisplayGetPitch = 201;
  { DisplayFormat*: how a pixel's four bytes hold its colour. }
  ControlDisplayGetFormat = 202;
  { Dots per inch (from the display's EDID, the dpi kernel option, else
    96), and the scale it gives in percent: 100, 125, 150, 175, 200... }
  ControlDisplayGetDpi = 203;
  ControlDisplayGetScale = 204;
  { Width or (height shl 32) in millimetres; 0 if not known. }
  ControlDisplayGetPhysicalSize = 205;
  { The modes the display can be set to: how many, and the one the
    argument numbers (from 0, largest last) as width or (height shl 32)
    in pixels. Every mode has 4 bytes a pixel. }
  ControlDisplayGetModeCount = 206;
  ControlDisplayGetMode = 207;
  { Sets the mode the argument gives (width or (height shl 32)), one of
    the list. The size, pitch, DPI and scale follow; the framebuffer must
    be mapped again. Closing the display gives back the mode it had when
    it was opened. ErrorUnsupported if the display's mode cannot be
    changed (a firmware framebuffer without a driver). }
  ControlDisplaySetMode = 208;
  { DisplayCapability*: what the display does beyond a plain framebuffer. }
  ControlDisplayGetCapabilities = 209;
  { The rectangle the argument gives (X or (Y shl 16) or (Width shl 32)
    or (Height shl 48), pixels of the mode) was drawn in the framebuffer:
    a display with DisplayCapabilityNeedsFlush shows it only now (its
    framebuffer is memory the device copies from). Nothing to do, and
    ErrorNone, on any other display. }
  ControlDisplayFlush = 210;
  { Displays with DisplayCapabilityHardwareCursor: the pointer drawn by
    the device over the picture, moved without drawing anything. Its
    image is DisplayCursorSize x DisplayCursorSize pixels ($AARRGGBB,
    straight alpha, lines from the top, no gap between them), written
    into the cursor area, mapped with CallMapHandle at
    DisplayCursorImageOffset (DisplayCursorImageBytes long); this request
    makes the device take it, the argument the hotspot (X or (Y shl
    16)). }
  ControlDisplaySetCursorImage = 211;
  { Where the hotspot is (pixels of the mode, X or (Y shl 32), each a
    signed 32-bit number: the image may hang off the edge). }
  ControlDisplayMoveCursor = 212;
  { Shows the cursor (argument 1) or hides it (0); it starts hidden, and
    closing the display hides it. }
  ControlDisplayShowCursor = 213;
  { Where the cursor is and whether it shows: X or (Y shl 16) (each
    clamped to 0..65535) or (1 shl 32 when shown), and the moves the
    device was told of since the display was opened from bit 33 up. }
  ControlDisplayGetCursorState = 214;
  { The graphics output a display device shows (a KMS device's connector
    the kernel drives as a display, docs/Graphics.md): the card's minor
    or (the connector's id shl 32); ErrorUnsupported for a display that
    is not one. }
  ControlDisplayGetGraphicsOutput = 215;
  { Requests of CallControlHandle on a file or directory handle: an
    advisory lock on the whole file, as flock does it. The lock belongs
    to the open file (shared by handles duplicated from it, passed to
    children or sent in messages) and lasts until ControlUnlockFile or
    until the open file's last handle is closed (a program that ends
    gives its locks up). Locks only hold back other lock requests, not
    reads or writes. The argument is FileLockShared or FileLockExclusive,
    with FileLockNoWait to fail with ErrorWouldBlock instead of waiting.
    Any number of shared locks or one exclusive lock may be held; asking
    again with the other kind first gives up the one held. A shared lock
    needs read permission on the file, an exclusive one write permission
    (so readers cannot hold up writers); ErrorAccessDenied otherwise.
    ErrorInterrupted if the wait is interrupted (Ctrl-C, the program
    being ended). }
  ControlLockFile = 300;
  ControlUnlockFile = 301;
  FileLockShared = 1;
  FileLockExclusive = 2;
  FileLockNoWait = $100;
  { POSIX record locks (fcntl F_SETLK/F_SETLKW and F_GETLK) on a file
    handle: the argument is the address of a TAbiRecordLock. They belong
    to the process, cover the bytes [Start, Start + Length) (Length
    RecordLockToEnd: to the end, however far the file grows), and are
    given up when the process closes any handle of the file or ends.
    ControlSetRecordLock sets the process's lock on the range to Kind
    (RecordLockUnlock takes it away), waiting while another process's
    lock is in the way unless Flags has RecordLockNoWait
    (ErrorWouldBlock then); ErrorDeadlock when waiting would never end
    (processes waiting for each other's locks), ErrorInterrupted when a
    signal cuts the wait short. A read lock needs a handle opened for
    reading, a write lock one opened for writing (ErrorBadHandle).
    ControlGetRecordLock fills in the first lock of another process in
    the way of the one described (its kind, range and ProcessId), or
    sets Kind to RecordLockUnlock if there is none. }
  ControlSetRecordLock = 302;
  ControlGetRecordLock = 303;
  { The number of bytes a read of the handle would return at once
    (FIONREAD): on the read end of a pipe, what is buffered in it. The
    argument is not used. ErrorUnsupported on other kinds of handles. }
  ControlGetReadableBytes = 304;
  RecordLockUnlock = 0;
  RecordLockRead = 1;
  RecordLockWrite = 2;
  RecordLockNoWait = 1;

  { CallMemoryBarrier's scopes. }
  MemoryBarrierProcess = 0;
  MemoryBarrierAllProcessors = 1;
  RecordLockToEnd = High(QWord);
  { Request of CallControlHandle on an event descriptor (event counter,
    timer, signal descriptor, watch group): Argument 1 makes its reads and
    writes fail with ErrorWouldBlock instead of waiting, 0 wait again. }
  ControlSetNonBlocking = 320;
  { Blue, green, red, unused (a little-endian LongWord $00RRGGBB). }
  DisplayFormatBlueGreenRed = 1;
  { Red, green, blue, unused ($00BBGGRR). }
  DisplayFormatRedGreenBlue = 2;
  { The DPI that is scale 100%. }
  DisplayBaseDpi = 96;
  { Capabilities of a display (ControlDisplayGetCapabilities). }
  { What is drawn in the framebuffer shows only after ControlDisplayFlush
    names it (virtio-gpu). }
  DisplayCapabilityNeedsFlush = $01;
  { A cursor the device draws (ControlDisplaySetCursorImage...). }
  DisplayCapabilityHardwareCursor = $02;
  { The framebuffer is ordinary memory (cheap to read), not video
    memory. }
  DisplayCapabilityMemoryFramebuffer = $04;
  DisplayCursorSize = 64;
  DisplayCursorImageBytes = DisplayCursorSize * DisplayCursorSize * 4;
  { Far past any framebuffer: the cursor's area, not the picture's. }
  DisplayCursorImageOffset = QWord($10000000000);
  AudioSampleUnsigned8 = 1;
  AudioSampleSigned16 = 2;
  AudioSampleSigned24 = 3;
  AudioSampleSigned32 = 4;
  AudioSampleFloat32 = 5;
  ConsoleModeEcho = $01;
  ConsoleModeLineEditing = $02;
  { Ctrl-C asks the foreground process group to end (and Ctrl-Z stops
    it) instead of being read. }
  ConsoleModeInterruptKey = $04;
  { Without line editing, Enter reads as a carriage return (13), as a
    terminal sends it, instead of a line feed (termios without ICRNL). }
  ConsoleModeKeepReturn = $08;
  { Every mode bit; the default is all of them but ConsoleModeKeepReturn. }
  ConsoleModeAll = ConsoleModeEcho or ConsoleModeLineEditing or ConsoleModeInterruptKey or ConsoleModeKeepReturn;

  { GroupId of TAbiProcessCreation. }
  GroupInherit = 0;
  GroupNew = -1;
  { A new group led by the new process, which is the foreground group of
    its controlling terminal from the start (so it never reads it from
    the background, as it could if the group were handed over after it
    started): if its standard input is a terminal, that terminal becomes
    its controlling terminal (and its children's: a terminal window's
    shell); otherwise it keeps the caller's. The controlling terminal is
    the one /dev/tty opens, whose hang-up ends the process, and whose
    foreground group decides whether reading it stops the process. }
  GroupNewInForeground = -2;

  { Flags of CallAllocateMemory. }
  { The memory belongs to the calling thread (a threadvar block, a
    dynamic thread-local storage block): if the thread ends without
    freeing it (ended by another thread, say), the kernel frees it. }
  AllocateForThread = $01;

  { The TLS module id (R_*_DTPMOD64) of a library loaded after the
    program started is this tag plus its module handle, and a TLS
    descriptor's argument (R_AARCH64_TLSDESC) the tag plus the handle
    shifted left by TlsDynamicHandleShift plus the variable's offset:
    such libraries' blocks are made per thread when first touched
    (CallGetModuleTls). The other ids are offsets from the thread
    pointer (static TLS), which never carry the tag. }
  TlsDynamicModuleTag = QWord($4000000000000000);
  TlsDynamicHandleShift = 32;
  TlsDynamicHandleMask = QWord($FFFFFF);

  { The longest thread name, with its zero (CallSetThreadName). }
  ThreadNameCapacity = 32;

  { States of TAbiThreadDetails. }
  ThreadDetailsRunning = 0;
  ThreadDetailsReady = 1;
  ThreadDetailsWaiting = 2;
  ThreadDetailsSuspended = 3;
  ThreadDetailsExiting = 4;

  { CallSetProcessLimit: the most regions and the most handles a process
    may have, by default and at most. }
  ProcessLimitRegions = 1;
  ProcessLimitHandles = 2;
  { The most processes the caller's real user may run at once while
    this process starts one (root's are not counted). Starting one more
    fails with ErrorWouldBlock. }
  ProcessLimitProcesses = 4;
  { How willingly the process is ended when memory runs out, as the
    adjustment plus OomScoreAdjustOffset (0 to 2000): the adjustment
    (-1000 to 1000) is added to its share of memory in thousandths, so
    1000 makes it the first chosen and -1000 never chosen unless it is
    the one asking. Raising it is always allowed, lowering below the
    default needs root. Inherited like the other limits. }
  ProcessLimitOomScoreAdjust = 5;
  OomScoreAdjustOffset = 1000;
  OomScoreAdjustNever = -1000;
  DefaultProcessCountLimit = 4096;
  ProcessCountLimitCeiling = 65536;
  DefaultProcessRegionLimit = 65536;
  ProcessRegionLimitCeiling = 1048576;
  DefaultProcessHandleLimit = 16384;
  ProcessHandleLimitCeiling = 65536;
  { The most pages a process may have committed (heap, stacks, thread
    data, committed reservations, writable images and copy on write file
    mappings); 0, the default, is no limit. Once there is a limit, only
    root may raise it or take it away. }
  ProcessLimitCommit = 3;
  { Restrictions the process puts on itself (Value: Restrict* flags to
    add; the call returns the flags before). They are only ever added,
    never taken away - not even by root - and the processes it starts
    inherit them: what a browser's content process (a renderer) runs
    under, so a page that takes it over still cannot reach the network,
    the user's files or other programs. Refused calls fail with
    ErrorAccessDenied (process control with ErrorNotPermitted). }
  ProcessLimitRestrictions = 6;
  { No sockets. }
  RestrictNetwork = $01;
  { Nothing opened for writing, created, removed, renamed, linked or
    changed in the file system. }
  RestrictFileWrites = $02;
  { Files opened or looked at only under /lib and /etc (libraries,
    fonts, the system's settings), and of the devices only /dev/null,
    /dev/random and /dev/urandom. }
  RestrictFileReads = $04;
  { No processes started. }
  RestrictProcessCreation = $08;
  { No named ports made or connected to (the display server, services),
    and nothing named, opened by name or listed in the object namespace. }
  RestrictPortConnections = $10;
  { No other process ended, stopped, continued or asked to end. }
  RestrictProcessControl = $20;
  { Nothing opened, looked at or loaded by path at all (not /lib and
    /etc either, no device, no library loaded); implies RestrictFileReads
    and RestrictFileWrites. What a driver host runs under once its
    driver library is loaded. }
  RestrictAllFiles = $40;
  { Every restriction a sandboxed program can still run under (a
    browser's content process): all but RestrictAllFiles. }
  RestrictionsAll = $3F;
  { Every flag there is (a driver host's, checked by its relay). }
  RestrictionsKnown = $7F;

  { Protections (CallCommitMemory, CallProtectMemory, TAbiMemoryInformation). }
  MemoryNoAccess = 0;
  MemoryRead = 1;
  MemoryWrite = 2;
  MemoryExecute = 4;
  MemoryReadWrite = MemoryRead or MemoryWrite;
  MemoryReadExecute = MemoryRead or MemoryExecute;
  { With another protection: the first touch raises ExceptionGuardPage
    and takes the guard off the page. }
  MemoryGuard = $100;

  { CallSetMemoryPolicy: memory may be made executable (CallProtectMemory
    after writing code into it, as a compiler at run time does). }
  MemoryPolicyAllowDynamicCode = $01;
  { And writable and executable at once (CallProtectMapping, mmap): for
    compilers at run time that change their code while it runs (a Java
    virtual machine patches calls and inline caches in place). Implies
    MemoryPolicyAllowDynamicCode. }
  MemoryPolicyAllowWritableCode = $02;

  { CallMapHandle's flags for files. }
  MapPrivate = $01;
  MapWritable = $02;
  MapExecutable = $04;

  { TAbiMemoryInformation.State. }
  MemoryStateFree = 0;
  MemoryStateReserved = 1;
  MemoryStateCommitted = 2;

  { TAbiMemoryInformation.Kind. }
  MemoryKindNone = 0;
  MemoryKindPrivate = 1;
  MemoryKindImage = 2;
  MemoryKindFileMapping = 3;
  MemoryKindStack = 4;
  MemoryKindThreadData = 5;
  MemoryKindDevice = 6;
  MemoryKindSection = 7;
  MemoryKindStackGuard = 8;

  { Flags of TAbiProcessCreation. }
  { The new process leads a new session: it and the processes it starts
    (unless they start sessions of their own) can be ended together with
    CallTerminateSession (a service and its helpers, a user's logon).
    Without it a process belongs to its parent's session. }
  ProcessNewSession = $01;
  { The record goes on with PassedHandles and PassedHandleCount: the
    new process gets those handles of the caller too, with the same
    numbers (after the three standard ones, which a passed handle with
    the number 0, 1 or 2 replaces). ErrorBadHandle if one is not open,
    ErrorInvalidArgument for a thread handle (those belong to the
    caller) or more than the handle limit. }
  ProcessPassHandles = $02;
  { The record goes on with DebugPort after PassedHandleCount (and has
    those, even without ProcessPassHandles): the new process starts
    attached to that debug port (CallAttachDebugPort), its first thread
    reporting DebugEventProcessStarted before it runs. }
  ProcessUnderDebugger = $04;
  { The new process gets a copy of the caller's mount namespace: mounts
    made or taken away in it from then on stay its own (and its
    children's), except as shared mounts pass them on (CallMountVolume).
    Root only (ErrorNotPermitted). }
  ProcessNewMountNamespace = $08;

  { Flags of CallCreateWatch: what to report. }
  { Names created, removed and renamed (files, folders, links). }
  WatchNames = $01;
  { A file's contents or size changed. }
  WatchContents = $02;
  { Permissions, owner, group or times changed. }
  WatchAttributes = $04;
  { Changes in every folder below the watched one too; their names are
    paths relative to the watched folder ("sub/file"). }
  WatchSubtree = $08;

  { TAbiWatchRecord.Kind. Names are relative to the watched folder; a
    record about the watched item itself has an empty name. }
  WatchChangeCreated = 1;
  WatchChangeRemoved = 2;
  { Name is the new name, OldName the old one (both inside the watched
    folder; moving out of it is reported as removed, into it as
    created). }
  WatchChangeRenamed = 3;
  WatchChangeWritten = 4;
  WatchChangeAttributes = 5;
  { The watched item was removed: the watch reports nothing more. }
  WatchChangeWatchedItemRemoved = 6;
  { The watched item was renamed or moved (Name: its new name); the
    watch follows it. }
  WatchChangeWatchedItemMoved = 7;
  { The watched item's volume went away (unplugged): nothing more
    comes. }
  WatchChangeVolumeGone = 8;
  { Records were lost because nobody read them: look at the folder
    again. }
  WatchChangeOverflow = 9;
  { Something mounted on a folder below a subtree watch's folder (Name:
    the mount point's path) was unmounted. The watch goes on. }
  WatchChangeUnmounted = 10;

  { TAbiWatchRecord.Flags: the item is a folder. }
  WatchRecordDirectory = $01;
  { A name created or removed by a rename (moved in from or out to
    somewhere not watched by this watch). }
  WatchRecordMoved = $02;
  { At most this many records wait in a watch; then comes the overflow
    record. }
  MaximumQueuedWatchRecords = 64;

  { --- Error codes (returned negated) ---------------------------------- }

  ErrorNone = 0;
  ErrorInterrupted = 4;
  ErrorTimedOut = 110;
  ErrorNoSuchProcess = 3;
  ErrorNotPermitted = 1;
  ErrorAccessDenied = 13;
  ErrorNotFound = 2;
  ErrorIo = 5;
  ErrorBadHandle = 9;
  ErrorNoChildProcess = 10;
  ErrorOutOfMemory = 12;
  ErrorBadAddress = 14;
  ErrorBusy = 16;
  ErrorExists = 17;
  ErrorCrossVolume = 18;
  ErrorNotDirectory = 20;
  ErrorIsDirectory = 21;
  ErrorInvalidArgument = 22;
  ErrorTooManyHandles = 24;
  ErrorNoSpace = 28;
  ErrorIllegalSeek = 29;
  ErrorReadOnly = 30;
  ErrorBrokenPipe = 32;
  ErrorNameTooLong = 36;
  ErrorNotImplemented = 38;
  ErrorDirectoryNotEmpty = 39;
  ErrorTooManyLinks = 40;
  ErrorBadExecutable = 8;
  ErrorCorrupted = 117;
  ErrorUnsupported = 95;
  { Nothing to take now (an empty channel, no pending connection), or no
    room (a full channel). }
  ErrorWouldBlock = 11;
  { A message larger than the buffer given for it. }
  ErrorMessageTooLong = 90;
  { The volume (or the device) went away: a USB disk was unplugged. }
  ErrorNoDevice = 19;
  { Nobody answered at the address (an I2C device's, Linux's ENXIO). }
  ErrorNoSuchAddress = 6;
  { Too much for one request (a TPM command over 4096 bytes, Linux's
    E2BIG). }
  ErrorArgumentListTooLong = 7;
  { A device answered against its protocol (an SMBus block count out of
    range, Linux's EPROTO). }
  ErrorProtocol = 71;
  { Networking (the numbers Linux gives them). }
  ErrorDestinationRequired = 89;
  ErrorProtocolNotSupported = 93;
  ErrorAddressFamilyNotSupported = 97;
  ErrorAddressInUse = 98;
  ErrorAddressNotAvailable = 99;
  ErrorNetworkUnreachable = 101;
  ErrorConnectionAborted = 103;
  ErrorConnectionReset = 104;
  ErrorAlreadyConnected = 106;
  ErrorNotConnected = 107;
  ErrorConnectionRefused = 111;
  ErrorHostUnreachable = 113;
  ErrorAlreadyInProgress = 114;
  ErrorInProgress = 115;
  { A semaphore released past its limit. }
  ErrorOverflow = 75;
  { A timer descriptor's timer was canceled by the clock being set; GPU
    work a reset dropped (docs/Graphics.md). }
  ErrorCanceled = 125;
  { A wait for a graphics sync object ran out of time (Linux's ETIME,
    which libdrm and Mesa look for). }
  ErrorTimerExpired = 62;
  { Taking a lock the caller owns already (CallLockAddress). }
  ErrorDeadlock = 35;

  { --- Standard handles ------------------------------------------------ }

  StandardInputHandle = 0;
  StandardOutputHandle = 1;
  StandardErrorHandle = 2;
  NoHandle = -1;

  { --- Open flags ------------------------------------------------------ }

  OpenRead = $01;
  OpenWrite = $02;
  OpenCreate = $04;
  OpenExclusive = $08;
  OpenTruncate = $10;
  OpenAppend = $20;

  { --- Seek origins ---------------------------------------------------- }

  SeekFromStart = 0;
  SeekFromCurrent = 1;
  SeekFromEnd = 2;

  { --- Node kinds ------------------------------------------------------ }

  KindFile = 0;
  KindDirectory = 1;
  KindSymbolicLink = 2;
  KindOther = 3;
  KindFifo = 4;
  KindCharacterDevice = 5;
  KindBlockDevice = 6;
  { The name a local socket is bound to (bind). }
  KindSocket = 7;

  { --- Handle kinds ---------------------------------------------------- }

  HandleKindFile = 1;
  HandleKindConsole = 2;
  HandleKindPipe = 3;
  HandleKindProcess = 4;
  HandleKindNullDevice = 5;
  HandleKindThread = 6;
  { Any other device under /dev (and the /dev directory). }
  HandleKindDevice = 7;
  HandleKindEvent = 8;
  HandleKindTimer = 9;
  HandleKindSection = 10;
  HandleKindPort = 11;
  HandleKindChannel = 12;
  HandleKindWatch = 13;
  { A network socket (Abi.Networking.inc). }
  HandleKindSocket = 14;
  HandleKindSemaphore = 15;
  HandleKindMutex = 16;
  { Event descriptors (calls 260-269). }
  HandleKindEventCounter = 20;
  HandleKindTimerDescriptor = 21;
  HandleKindSignalDescriptor = 22;
  HandleKindEventPoll = 23;
  HandleKindWatchGroup = 24;
  { A job (CallCreateJob). }
  HandleKindJob = 25;
  { A debug port (CallCreateDebugPort). }
  HandleKindDebugPort = 26;
  { A user-mode driver's device grant and its interrupt objects
    (Abi.Drivers.inc). Neither can be passed to another process. }
  HandleKindDeviceGrant = 27;
  HandleKindInterrupt = 28;

  AbiNameCapacity = 256;
  AbiTextCapacity = 64;
  AbiTerminalNameCapacity = 16;
  AbiCommandLineCapacity = 256;
  { How many processors the kernel may run, and how many the fixed
    records (TAbiSystemUsage, TAbiProcessorPower) describe: programs
    built when the system ran at most 32 still read those; the rest
    come from CallListProcessorUsage and CallGetProcessorTopology. }
  AbiMaximumProcessors = 256;
  AbiRecordProcessorSlots = 32;
  AbiMaximumNumaNodes = 64;
  { TAbiProcessorTopology.CoreType. }
  ProcessorCoreTypeUnknown = 0;
  ProcessorCoreTypePerformance = 1;
  ProcessorCoreTypeEfficient = 2;
  { TAbiProcessorTopology: not known. }
  TopologyUnknown = $FFFFFFFF;
  MaximumArguments = 256;

type
  TAbiFileInformation = record
    Kind: LongWord;
    Mode: LongWord;
    SizeInBytes: QWord;
    NodeNumber: QWord;
    LinkCount: LongWord;
    OwnerId: LongWord;
    GroupId: LongWord;
    { The volume it is on: a number given to each volume as it is
      mounted and never to another until the system starts again, so
      two paths are on one volume (a rename can move between them)
      exactly when their numbers are equal. 0 for /volumes itself and
      for devices. }
    VolumeNumber: LongWord;
    ModificationTime: Int64;
    AccessTime: Int64;
    ChangeTime: Int64;
    { Space taken on the volume. }
    AllocatedBytes: QWord;
  end;
  PAbiFileInformation = ^TAbiFileInformation;

  TAbiCredentials = record
    RealUserId: LongWord;
    EffectiveUserId: LongWord;
    SavedUserId: LongWord;
    RealGroupId: LongWord;
    EffectiveGroupId: LongWord;
    SavedGroupId: LongWord;
    Umask: LongWord;
    Nice: LongInt;
    GroupCount: LongWord;
    Reserved: LongWord;
    Groups: array[0..MaximumSupplementaryGroups - 1] of LongWord;
  end;
  PAbiCredentials = ^TAbiCredentials;

  { A POSIX record lock (ControlSetRecordLock, ControlGetRecordLock). }
  TAbiRecordLock = record
    { RecordLock*. }
    Kind: LongWord;
    { RecordLockNoWait. }
    Flags: LongWord;
    Start: QWord;
    Length: QWord;
    { ControlGetRecordLock: the process holding the lock in the way. }
    ProcessId: QWord;
  end;
  PAbiRecordLock = ^TAbiRecordLock;

  { What CallGetResourceUsage gives. Times in nanoseconds. }
  TAbiResourceUsage = record
    UserNanoseconds: QWord;
    KernelNanoseconds: QWord;
    { The most memory it had resident at once (for the children: the
      largest of them). }
    PeakResidentBytes: QWord;
    { Switches away from its threads because they waited, and because
      another thread took the processor. }
    VoluntarySwitches: QWord;
    InvoluntarySwitches: QWord;
  end;
  PAbiResourceUsage = ^TAbiResourceUsage;

  { One process, as CallListProcessDetails describes it. Times are in
    nanoseconds of processor time; memory in bytes. }
  TAbiProcessDetails = record
    ProcessId: QWord;
    ParentProcessId: QWord;
    GroupId: QWord;
    SessionId: QWord;
    RealUserId: LongWord;
    EffectiveUserId: LongWord;
    { ProcessState*. }
    State: LongWord;
    ThreadCount: LongWord;
    HandleCount: LongWord;
    Nice: LongInt;
    { The thread priority its class and nice value give (1 .. 31; 8 for
      nice 0 in the Normal class). }
    Priority: LongWord;
    { ProcessDetails*. }
    Flags: LongWord;
    { Seconds since 1970, and milliseconds since the system started, at
      the same moment: when it started. }
    StartTime: Int64;
    StartUptimeMilliseconds: QWord;
    { The processor time of all its threads, those that ended included,
      and how it divides between user mode and the kernel (sampled by
      the clock: the two add up to the total). }
    ProcessorNanoseconds: QWord;
    UserNanoseconds: QWord;
    KernelNanoseconds: QWord;
    { The size of what it may touch (its regions), the memory it has
      (resident), the part of that shared with other processes
      (program and library pages, sections) and its own (private), and
      the most it ever had. }
    VirtualBytes: QWord;
    ResidentBytes: QWord;
    SharedBytes: QWord;
    PrivateBytes: QWord;
    PeakResidentBytes: QWord;
    Name: array[0..AbiTextCapacity - 1] of Char;
    { Its controlling terminal ("console", "pts2"), empty if none. }
    Terminal: array[0..AbiTerminalNameCapacity - 1] of Char;
    { The arguments it was started with, joined by spaces. }
    CommandLine: array[0..AbiCommandLineCapacity - 1] of Char;
    { PriorityClass*. }
    PriorityClass: LongWord;
    { The named scheduling group it is in (0: none). }
    SchedulingGroupId: LongWord;
  end;
  PAbiProcessDetails = ^TAbiProcessDetails;

  TAbiProcessorUsage = record
    { How long it has run threads, and its idle thread, since it
      started, in nanoseconds. }
    BusyNanoseconds: QWord;
    IdleNanoseconds: QWord;
    { 1 if it runs. }
    Online: LongWord;
    Reserved: LongWord;
  end;
  PAbiProcessorUsage = ^TAbiProcessorUsage;

  { What CallGetSystemUsage gives. Memory in bytes. }
  TAbiSystemUsage = record
    UptimeNanoseconds: QWord;
    { Processors started; Processors[0 .. ProcessorCount - 1] hold
      their times. }
    ProcessorCount: LongWord;
    ProcessCount: LongWord;
    { Every thread, the kernel's included. }
    ThreadCount: LongWord;
    Reserved: LongWord;
    ContextSwitches: QWord;
    { The RAM the system has, and what is free. }
    TotalMemory: QWord;
    FreeMemory: QWord;
    { What the rest is used for: processes' own memory, program and
      library files, memory shared between processes, disk blocks kept
      in memory, the kernel's heap, its threads' stacks, page tables,
      the kernel itself (its image, the loader's data, the page
      database) and drivers' buffers. }
    UserMemory: QWord;
    ProgramImageMemory: QWord;
    SectionMemory: QWord;
    BlockCacheMemory: QWord;
    KernelHeapMemory: QWord;
    KernelStackMemory: QWord;
    PageTableMemory: QWord;
    KernelImageMemory: QWord;
    DriverMemory: QWord;
    Processors: array[0..AbiRecordProcessorSlots - 1] of TAbiProcessorUsage;
  end;
  PAbiSystemUsage = ^TAbiSystemUsage;

  { Where a processor sits (CallGetProcessorTopology). Ids are small
    numbers the kernel gives (0, 1, ...), the same for processors that
    share the thing; TopologyUnknown where the machine does not say. }
  TAbiProcessorTopology = record
    ProcessorIndex: LongWord;
    { The interrupt controller's id (APIC id; MPIDR affinity on arm64). }
    HardwareId: LongWord;
    PackageId: LongWord;
    { Unique across packages. }
    CoreId: LongWord;
    { Which hardware thread of its core (SMT sibling) it is. }
    ThreadInCore: LongWord;
    NumaNode: LongWord;
    { The processors sharing its level 2 and level 3 caches. }
    Level2Group: LongWord;
    Level3Group: LongWord;
    Level2KiB: LongWord;
    Level3KiB: LongWord;
    { ProcessorCoreType*. }
    CoreType: LongWord;
    { Its speed against the fastest processor, which has 1024. }
    Capacity: LongWord;
    { 1 if it runs threads (0: not started, or taken offline). }
    Online: LongWord;
    { How many hardware threads its core has. }
    ThreadsInCore: LongWord;
    { 1 if isolated (isolcpus=): only threads that name it run there. }
    Isolated: LongWord;
    Reserved: LongWord;
  end;
  PAbiProcessorTopology = ^TAbiProcessorTopology;

  TAbiSchedulingGroup = record
    Id: LongWord;
    ParentId: LongWord;
    Weight: LongWord;
    { Processes and groups directly in it. }
    Members: LongWord;
    Children: LongWord;
    { 1 while its cap holds it back. }
    Throttled: LongWord;
    QuotaNanoseconds: QWord;
    PeriodNanoseconds: QWord;
    ThrottleCount: QWord;
    { The processors it used lately, in thousandths. }
    UsedThousandths: QWord;
    Name: array[0..31] of Char;
  end;
  PAbiSchedulingGroup = ^TAbiSchedulingGroup;

  TAbiDeadlineParameters = record
    RuntimeNanoseconds: QWord;
    DeadlineNanoseconds: QWord;
    PeriodNanoseconds: QWord;
  end;
  PAbiDeadlineParameters = ^TAbiDeadlineParameters;

  TAbiThreadScheduling = record
    Policy: LongWord;
    Priority: LongWord;
    Deadline: TAbiDeadlineParameters;
  end;
  PAbiThreadScheduling = ^TAbiThreadScheduling;

  TAbiNumaNode = record
    NodeId: LongWord;
    ProcessorCount: LongWord;
    MemoryBytes: QWord;
    { The firmware's relative distance to each node (10: itself). }
    Distances: array[0..AbiMaximumNumaNodes - 1] of Byte;
  end;
  PAbiNumaNode = ^TAbiNumaNode;

  { How a thread is scheduled (CallListThreadScheduling). Times in
    nanoseconds. }
  TAbiThreadSchedulingDetails = record
    ThreadId: QWord;
    { Its processor time, and how it divides between user mode and the
      kernel (sampled by the clock: the two add up to the total). }
    ProcessorNanoseconds: QWord;
    UserNanoseconds: QWord;
    KernelNanoseconds: QWord;
    { Switches away from it because it waited (or ended), and because
      another thread took the processor (its slice ended, a more
      important one came, it yielded). }
    VoluntarySwitches: QWord;
    InvoluntarySwitches: QWord;
    { The deadline policy's runtime, relative deadline and period (0 for
      other policies). }
    Deadline: TAbiDeadlineParameters;
    { ThreadDetails*. }
    State: LongWord;
    { SchedulingPolicy*, ThreadQos*. }
    Policy: LongWord;
    Qos: LongWord;
    { What it is queued and run at now (a boost or an inherited
      priority above the base), and the base its class, nice value,
      quality of service or real-time policy give. }
    CurrentPriority: LongWord;
    BasePriority: LongWord;
    { The processor it runs on or last ran on. }
    LastProcessor: LongWord;
    { How many processors its affinity allows. }
    AllowedProcessors: LongWord;
    { How busy it keeps a processor lately (0 .. 1024). }
    Utilisation: LongWord;
    { ThreadScheduling* flags. }
    Flags: LongWord;
    Reserved: LongWord;
  end;
  PAbiThreadSchedulingDetails = ^TAbiThreadSchedulingDetails;

  { How the processors' clocks are driven (CallGetPerformanceControl).
    Levels are 0 .. PerformanceLevelScale. }
  TAbiPerformanceControl = record
    { "Intel hardware P-states", "AMD CPPC (MSR)", "ACPI performance
      states (MSR)", "firmware mailbox", "none". }
    Driver: array[0..AbiClockNameCapacity - 1] of Char;
    { PowerProfile*. }
    Profile: LongWord;
    { PerformanceControl* flags. }
    Flags: LongWord;
    { The highest level a thermal limit lets any processor ask for. }
    CeilingLevel: LongWord;
    { The range CallSetPerformanceLimits holds requests within. }
    MinimumLevel: LongWord;
    MaximumLevel: LongWord;
    ProcessorCount: LongWord;
    { What the processor is rated for (CPUID 16h; 0 where it does not
      say), and the clock's range where the platform reports it (the
      Raspberry Pi's firmware). }
    BaseMegahertz: LongWord;
    MaximumMegahertz: LongWord;
    ClockMinimumMegahertz: LongWord;
    ClockMaximumMegahertz: LongWord;
    Reserved: array[0..3] of LongWord;
  end;
  PAbiPerformanceControl = ^TAbiPerformanceControl;

  { One processor's clock request (CallListProcessorPerformance). }
  TAbiProcessorPerformance = record
    { The level its work asks for now, the level last given to the
      driver (the top of its step), and its utilisation (0 .. 1024). }
    RequestedLevel: LongWord;
    AppliedLevel: LongWord;
    Utilisation: LongWord;
    { 1 if it runs threads. }
    Online: LongWord;
    { The applied level as a clock rate, where the top is known (0:
      not known, or no driver applies levels). }
    EstimatedMegahertz: LongWord;
    Reserved: LongWord;
  end;
  PAbiProcessorPerformance = ^TAbiProcessorPerformance;

  TAbiProcessInformation = record
    ProcessId: QWord;
    ParentProcessId: QWord;
    GroupId: QWord;
    { The session it belongs to: the id of the process that leads it. }
    SessionId: QWord;
    RealUserId: LongWord;
    EffectiveUserId: LongWord;
    State: LongWord;
    ThreadCount: LongWord;
    Nice: LongInt;
    Reserved: LongWord;
    { Committed user memory, in pages. }
    MemoryPages: QWord;
    CpuMilliseconds: QWord;
    { Seconds since 1970. }
    StartTime: Int64;
    Name: array[0..AbiTextCapacity - 1] of Char;
  end;
  PAbiProcessInformation = ^TAbiProcessInformation;

  { Arguments of CallSetPathAttributes, passed by address. }
  TAbiAttributeChanges = record
    Fields: LongWord;
    Mode: LongWord;
    OwnerId: LongWord;
    GroupId: LongWord;
    ModificationTime: Int64;
    AccessTime: Int64;
    { Read only with ChangeFieldNanoseconds (0-999999999). }
    ModificationNanoseconds: LongWord;
    AccessNanoseconds: LongWord;
  end;
  PAbiAttributeChanges = ^TAbiAttributeChanges;

  TAbiDirectoryEntry = record
    Kind: LongWord;
    Reserved: LongWord;
    NodeNumber: QWord;
    Name: array[0..AbiNameCapacity - 1] of Char;
  end;
  PAbiDirectoryEntry = ^TAbiDirectoryEntry;

  { One biquad of an output's equalizer (Q28, ControlAudioSetEqualizer). }
  TAbiAudioEqualizerBand = record
    B0: LongInt;
    B1: LongInt;
    B2: LongInt;
    A1: LongInt;
    A2: LongInt;
  end;

  { An output's equalizer for one of its routes. }
  TAbiAudioEqualizer = record
    { AudioRoute*. }
    Route: LongWord;
    { AudioEqualizer*. }
    Flags: LongWord;
    BandCount: LongWord;
    { Q24 amplitude before the bands (at most 4.0, +12 dB). }
    Preamp: LongWord;
    { Q24 fraction of full scale the limiter holds the peaks under (at
      most 1.0). }
    LimiterCeiling: LongWord;
    Reserved: LongWord;
    Bands: array[0..AudioEqualizerMaximumBands - 1] of TAbiAudioEqualizerBand;
  end;
  PAbiAudioEqualizer = ^TAbiAudioEqualizer;

  TAbiProcessorDescription = record
    { "GenuineIntel", "AuthenticAMD", "ARM", "Broadcom", ... }
    Vendor: array[0..AbiTextCapacity - 1] of Char;
    { "AMD Ryzen 7 5800X 8-Core Processor", "Cortex-A72", ...; empty if
      the processor does not tell it. }
    Model: array[0..AbiTextCapacity - 1] of Char;
    { The processor's own identification: CPUID leaf 1 EAX (family,
      model, stepping) on x86-64, MIDR_EL1 on AArch64. }
    Identification: QWord;
  end;
  PAbiProcessorDescription = ^TAbiProcessorDescription;

  TAbiModuleInformation = record
    { The load bias: a symbol's address in the process is Base plus its
      value in the module's file (for a position independent module,
      where its first page was put). }
    Base: QWord;
    { The end of the module's mapped pages: an address belongs to the
      module if it lies from Base up to Limit. }
    Limit: QWord;
    { The file's name ("files", "libsystem.so"). }
    Name: array[0..AbiModuleNameCapacity - 1] of Char;
  end;
  PAbiModuleInformation = ^TAbiModuleInformation;

  TAbiPreciseTime = record
    { Whole seconds, and nanoseconds past them (0-999999999). }
    Seconds: Int64;
    Nanoseconds: LongWord;
    Reserved: LongWord;
  end;
  PAbiPreciseTime = ^TAbiPreciseTime;

  { CallHardwareClockOffset's state. }
  TAbiHardwareClockState = record
    { The battery backed clock's reading less UTC. }
    OffsetSeconds: Int64;
    { How far this call moved the wall clock (HardwareClockReadingCorrected). }
    MovedSeconds: Int64;
    { HardwareClock* flags. }
    Flags: LongWord;
    Reserved: LongWord;
  end;
  PAbiHardwareClockState = ^TAbiHardwareClockState;

  { The clock page (AuxiliaryClockPage): the parameters of the kernel's
    clock, read without a lock. Sequence is odd while the kernel changes
    the page; a reader copies what it needs and reads again if Sequence
    was odd or changed meanwhile. With ClockPageModeCounter, for a
    counter value C:
      uptime = OriginNanoseconds                       if C <= CounterOrigin
      uptime = OriginNanoseconds + (C - CounterOrigin) * 10^9 / CounterFrequency
    (whole seconds and the rest computed apart, so nothing overflows;
    shared/ClockPageMath.inc), and the wall clock is the uptime plus
    WallBaseOffset plus the progress of a gradual adjustment: SlewTotal
    moved at SlewPartsPerMillion of the uptime passed since SlewStart,
    never past SlewTotal. }
  TAbiClockPage = record
    Sequence: LongWord;
    Mode: LongWord;
    CounterOrigin: QWord;
    OriginNanoseconds: QWord;
    CounterFrequency: QWord;
    WallBaseOffset: Int64;
    SlewTotal: Int64;
    SlewStart: QWord;
    SlewPartsPerMillion: LongWord;
    Reserved: LongWord;
  end;
  PAbiClockPage = ^TAbiClockPage;

  TAbiIdleState = record
    { "C1 (HLT)", "C6 (MWAIT)", "WFI", "PSCI standby 1"... }
    Name: array[0..AbiIdleStateNameCapacity - 1] of Char;
    ExitLatencyNanoseconds: QWord;
  end;

  TAbiProcessorPowerUsage = record
    { Clock interrupts it took, and its busy and idle time, since it
      started (nanoseconds). }
    ClockInterrupts: QWord;
    { Of those, the ones that found a tick, a timer or a thread's
      wake-up due (several may be due at once). }
    TickInterrupts: QWord;
    TimerInterrupts: QWord;
    WakeUpInterrupts: QWord;
    BusyNanoseconds: QWord;
    IdleNanoseconds: QWord;
    { How often it entered each idle state. }
    IdleStateEntries: array[0..AbiIdleStateCapacity - 1] of QWord;
    { 1 if it runs. }
    Online: LongWord;
    { Clock interrupts that came before the time they were set for (one
      already waiting when the time was moved on, or a timer running a
      little fast), modulo 2^32. }
    EarlyInterrupts: LongWord;
  end;

  { What CallGetProcessorPower gives. }
  { What CallGetBlockCacheStatistics gives. }
  TAbiBlockCacheStatistics = record
    LineBytes: QWord;
    { Lines now, the bounds it moves between, and the dirty ones. }
    LineCount: QWord;
    MinimumLines: QWord;
    MaximumLines: QWord;
    DirtyLines: QWord;
    Hits: QWord;
    Misses: QWord;
    ReadAhead: QWord;
    WrittenBack: QWord;
    { Lines added as it grew, given back under memory pressure, and
      forgotten because their blocks were discarded. }
    LinesGrown: QWord;
    LinesShrunk: QWord;
    LinesDiscarded: QWord;
    { What file systems freed and queued for discarding, and what the
      disks were told to discard (fstrim included). }
    BytesQueuedForDiscard: QWord;
    BytesDiscarded: QWord;
  end;
  PAbiBlockCacheStatistics = ^TAbiBlockCacheStatistics;

  { CallGetMemoryPressure: TAbiMemoryPressure.Level }
const
  AbiMemoryPressureNone = 0;
  AbiMemoryPressureLow = 1;
  AbiMemoryPressureCritical = 2;

  { TAbiMemoryPressure.CommitPolicy: the kernel option commitlimit. }
  { commitlimit=off: no system commit limit. }
  AbiCommitPolicyNone = 0;
  { commitlimit=PERCENT: strict accounting. }
  AbiCommitPolicyStrict = 1;
  { The default: heuristic overcommitment (LargestCommitPages). }
  AbiCommitPolicyOvercommit = 2;

type
  TAbiMemoryPressure = record
    TotalPages: QWord;
    FreePages: QWord;
    { Fewer free pages than these: memory is short, very short. }
    LowWatermarkPages: QWord;
    CriticalWatermarkPages: QWord;
    { AbiMemoryPressure*: the higher of what the free pages say and what
      the commitments do (low with less than LowWatermarkPages of room
      left under CommitLimitPages, critical with less than
      CriticalWatermarkPages). }
    Level: LongWord;
    { AbiCommitPolicy*. }
    CommitPolicy: LongWord;
    { Times memory was found short, calls asking the caches for memory
      and the pages they gave back, page allocations that failed. }
    PressureEvents: QWord;
    ReclaimCalls: QWord;
    ReclaimedPages: QWord;
    FailedAllocations: QWord;
    { Pages promised to processes (resident plus committed, as far as
      the kernel counts commitments). }
    CommittedPages: QWord;
    { Processes ended because memory ran out, and the last of them. }
    ProcessesEnded: QWord;
    LastEndedProcessId: QWord;
    LastEndedName: array[0..AbiModuleNameCapacity - 1] of Char;
    { The most pages all processes may have committed (from the RAM they
      may use, less the kernel's own, what the caches keep whatever
      happens and the reserve: that, scaled by commitlimit=PERCENT, under
      strict accounting; four times it when overcommitting; 0 with no
      limit), and commitments refused (for it, or for LargestCommitPages). }
    CommitLimitPages: QWord;
    CommitFailures: QWord;
    { Page allocations of ordinary programs refused because only the
      reserve (kept for the kernel and the system's own processes) was
      left; pages of running programs the thrash guard kept from being
      evicted (Memory.ThrashGuard). }
    ReserveRefusals: QWord;
    ThrashGuardRefusals: QWord;
    { The most one commitment may be (0: no bound of its own; when
      overcommitting, the RAM processes may use - more could never be
      backed). }
    LargestCommitPages: QWord;
  end;
  PAbiMemoryPressure = ^TAbiMemoryPressure;

  { The pages of files that processes map (CallGetMappedFileStatistics). }
  TAbiMappedFileStatistics = record
    { Mapped files, and snapshots kept for copy on write mappings of
      files that changed since. }
    MappedFiles: QWord;
    SnapshotFiles: QWord;
    { Their pages in memory, and those waiting to be written back. }
    ResidentPages: QWord;
    DirtyPages: QWord;
    { Since start: pages written back to files, pages dropped under
      memory pressure, mappings of them taken away for that, pages read
      by snapshots before a change, and bytes read() copied from
      mapped pages instead of reading the file. }
    PagesWrittenBack: QWord;
    PagesEvicted: QWord;
    MappingsDropped: QWord;
    SnapshotPagesRead: QWord;
    BytesReadFromPages: QWord;
  end;
  PAbiMappedFileStatistics = ^TAbiMappedFileStatistics;

  { What CallGetClockInformation gives. }
  TAbiClockInformation = record
    { ClockInformation* flags. }
    Flags: LongWord;
    HpetComparators: LongWord;
    { The clock's counter (time stamp counter, generic timer): its rate,
      and what it measured against the reference (0: not measured). }
    CounterHertz: QWord;
    CounterMeasuredHertz: QWord;
    { The per-processor clock interrupt's timer (local APIC timer after
      its divider, generic timer). }
    LocalTimerHertz: QWord;
    { The HPET (0 where there is none): its period, the smallest
      periodic tick the firmware vouches for, its vendor, registers,
      counter width, the comparator the kernel uses (-1: none) and its
      interrupts so far. }
    HpetPeriodFemtoseconds: QWord;
    HpetMinimumTick: LongWord;
    HpetVendorId: LongWord;
    HpetBaseAddress: QWord;
    HpetEventComparator: LongInt;
    HpetCounterBits: LongWord;
    HpetInterrupts: QWord;
    { Processors woken by the broadcast timer so far. }
    BroadcastWakes: QWord;
    { The watchdog's checks, the failed ones and the largest drift seen
      in one interval. }
    WatchdogChecks: QWord;
    WatchdogFailures: QWord;
    WatchdogLargestDriftNanoseconds: QWord;
    { "time stamp counter", "HPET", "KVM paravirtual clock", "generic
      timer". }
    ClockSource: array[0..AbiClockNameCapacity - 1] of Char;
    { Where the counter's and the local timer's rates came from: "CPUID
      15h crystal ratio", "measured against the HPET", ... }
    CounterCalibration: array[0..AbiClockNameCapacity - 1] of Char;
    LocalTimerCalibration: array[0..AbiClockNameCapacity - 1] of Char;
    { How the HPET's comparator interrupts: "I/O APIC input 2",
      "message (FSB delivery)", "legacy replacement (IRQ 0, input 2)",
      "none". }
    HpetRoute: array[0..AbiClockNameCapacity - 1] of Char;
    { What wakes processors whose timer stops in deep idle states: "boot
      processor", "HPET comparator 0 (I/O APIC input 2)". }
    BroadcastTimer: array[0..AbiClockNameCapacity * 2 - 1] of Char;
  end;
  PAbiClockInformation = ^TAbiClockInformation;

  TAbiProcessorPower = record
    UptimeNanoseconds: QWord;
    ProcessorCount: LongWord;
    IdleStateCount: LongWord;
    { ProcessorPower* flags. }
    Flags: LongWord;
    { The highest clock rate the processors may run at now, in percent
      of their maximum (100 unless a thermal limit holds them back). }
    PerformanceLimitPercent: LongWord;
    { The processors' clock rate now and its range, in hertz (0 where
      the machine does not say: on PCs). }
    ClockHertz: QWord;
    MinimumClockHertz: QWord;
    MaximumClockHertz: QWord;
    { The kernel's clock: "time stamp counter", "KVM paravirtual clock",
      "generic timer". }
    ClockSource: array[0..AbiIdleStateNameCapacity * 2 - 1] of Char;
    IdleStates: array[0..AbiIdleStateCapacity - 1] of TAbiIdleState;
    Processors: array[0..AbiRecordProcessorSlots - 1] of TAbiProcessorPowerUsage;
  end;
  PAbiProcessorPower = ^TAbiProcessorPower;

  TAbiThermalZone = record
    { "\_TZ_.TZ00", "soc" }
    Name: array[0..AbiThermalZoneNameCapacity - 1] of Char;
    { ThermalZoneAcpi or ThermalZoneFirmware. }
    Kind: LongWord;
    { Thousandths of a degree Celsius; ThermalTripNone where not known
      or not there. }
    TemperatureMilliCelsius: LongInt;
    { Above this the processors are slowed (passive cooling). }
    PassiveMilliCelsius: LongInt;
    { Above this the machine shuts down. }
    CriticalMilliCelsius: LongInt;
    { How fast the zone lets the processors run now, in percent. }
    LimitPercent: LongWord;
    { How often it is read, in milliseconds. }
    PollMilliseconds: LongWord;
  end;
  PAbiThermalZone = ^TAbiThermalZone;

  TAbiBattery = record
    Name: array[0..AbiBatteryTextCapacity - 1] of Char;
    Model: array[0..AbiBatteryTextCapacity - 1] of Char;
    Serial: array[0..AbiBatteryTextCapacity - 1] of Char;
    Technology: array[0..AbiBatteryTextCapacity - 1] of Char;
    { BatteryUnitPower or BatteryUnitCurrent: what the capacities and
      the rate are in (mWh and mW, or mAh and mA). Values not known are
      BatteryValueUnknown. }
    PowerUnit: LongWord;
    { Battery* state bits. }
    State: LongWord;
    DesignCapacity: LongWord;
    FullChargeCapacity: LongWord;
    RemainingCapacity: LongWord;
    PresentRate: LongWord;
    { Millivolts. }
    PresentVoltage: LongWord;
    DesignVoltage: LongWord;
    { Remaining of full, in percent (BatteryValueUnknown if not known). }
    Percent: LongWord;
    { 1 if a battery is in the slot. }
    Present: LongWord;
    { Charge cycles so far (ACPI _BIX, or the embedded controller's;
      BatteryValueUnknown where neither counts them). }
    CycleCount: LongWord;
  end;
  PAbiBattery = ^TAbiBattery;

  TAbiPlatformSensor = record
    { The embedded controller's name ("Battery", "F75303_Local"). }
    Name: array[0..AbiPlatformNameCapacity - 1] of Char;
    { Thousandths of a degree Celsius, or PlatformTemperatureUnknown. }
    TemperatureMilliCelsius: LongInt;
    Reserved: LongWord;
  end;

  TAbiUsbCPort = record
    { UsbCPort* flags. }
    Flags: LongWord;
    { The charger's kind on a port that gives power (UsbCCharger*). }
    ChargerType: LongWord;
    { Now: millivolts, the current limit (mA), the power (mW); and the
      most the source offers (mW). }
    VoltageMillivolts: LongWord;
    CurrentMilliamps: LongWord;
    PowerMilliwatts: LongWord;
    MaximumPowerMilliwatts: LongWord;
    { The power delivery state machine's state ("SNK_READY"), when the
      controller names it. }
    StateName: array[0..AbiPlatformNameCapacity - 1] of Char;
  end;
  PAbiUsbCPort = ^TAbiUsbCPort;

  TAbiPlatformState = record
    { Platform* flags. }
    Flags: LongWord;
    { PlatformStateUnknown, LidOpen or LidClosed. }
    LidState: LongWord;
    { LidAction*. }
    LidAction: LongWord;
    { PlatformStateUnknown, AdapterOnline or AdapterOffline. }
    AdapterState: LongWord;
    { 0 to BacklightLevelScale. }
    BacklightLevel: LongWord;
    { How many distinct levels the backlight has (0 when not known). }
    BacklightSteps: LongWord;
    { Who sets it: "amd-dpcd", "amd-abm", "acpi-video". }
    BacklightName: array[0..AbiPlatformNameCapacity - 1] of Char;
    { The embedded controller: "Framework (ChromeOS EC)", and its
      running firmware's version. }
    ControllerName: array[0..AbiPlatformNameCapacity - 1] of Char;
    ControllerVersion: array[0..AbiPlatformNameCapacity - 1] of Char;
    { Percent (100: none; 0 when it cannot be set). }
    ChargeLimitPercent: LongWord;
    { The battery as the embedded controller reads it (BatteryValueUnknown
      where not known): charge cycles, mAh, mV, mA (positive charging). }
    BatteryCycleCount: LongWord;
    BatteryDesignCapacity: LongWord;
    BatteryFullCapacity: LongWord;
    BatteryRemainingCapacity: LongWord;
    BatteryVoltage: LongWord;
    BatteryCurrent: LongInt;
    { Battery* state bits. }
    BatteryState: LongWord;
    FanCount: LongWord;
    FanRpm: array[0..AbiPlatformFanCapacity - 1] of LongWord;
    { The duty set by hand (percent), or PlatformFanAutomatic. }
    FanDuty: array[0..AbiPlatformFanCapacity - 1] of LongWord;
    SensorCount: LongWord;
    Reserved: LongWord;
    Sensors: array[0..AbiPlatformSensorCapacity - 1] of TAbiPlatformSensor;
    { The keyboard backlight (PlatformHasKeyboardBacklight): the first
      light's level in percent, how many lights there are, its name. }
    KeyboardBacklightPercent: LongWord;
    KeyboardBacklightCount: LongWord;
    KeyboardBacklightName: array[0..AbiPlatformLongNameCapacity - 1] of Char;
    { The ambient light (PlatformHasAmbientLight): thousandths of a lux,
      how old the reading is (ms), the sensor. }
    AmbientMilliLux: LongWord;
    AmbientAgeMilliseconds: LongWord;
    AmbientLightName: array[0..AbiPlatformLongNameCapacity - 1] of Char;
    { The USB-C ports (PlatformHasUsbCPorts), and the power the charger
      ports give now (mW). }
    UsbCPortCount: LongWord;
    ChargerInputMilliwatts: LongWord;
    UsbCPorts: array[0..AbiPlatformUsbCPortCapacity - 1] of TAbiUsbCPort;
    { Suspend to idle (PlatformSuspendsToIdle: the way suspending goes):
      how many times since boot, and the last time: how long (ms), what
      woke it (SleepWokeBy* bits), whether S0i3 was reached (S0i3*) and how
      long (ms, AMD only). }
    IdleSleepCount: LongWord;
    IdleSleepMilliseconds: LongWord;
    IdleSleepWakeReasons: LongWord;
    IdleSleepS0i3: LongWord;
    IdleSleepS0i3Milliseconds: LongWord;
    Reserved2: LongWord;
  end;
  PAbiPlatformState = ^TAbiPlatformState;

  TAbiWakeSource = record
    { The ACPI device's path ("\_SB_.PCI0.XHC_"), or "alarm". }
    Name: array[0..AbiWakeSourceNameCapacity - 1] of Char;
    { WakeSource* kind. }
    Kind: LongWord;
    { 1 if it may wake the machine. }
    Enabled: LongWord;
    { Its general purpose event (High(LongWord) for none). }
    GpeNumber: LongWord;
    { The deepest sleep state it wakes from (3: suspend to RAM). }
    DeepestSleepState: LongWord;
    { 1 if it woke the machine the last time. }
    WokeLast: LongWord;
    { The alarm: seconds until it goes off (0 when not set). }
    AlarmSeconds: LongWord;
  end;
  PAbiWakeSource = ^TAbiWakeSource;

  TAbiCoolingDevice = record
    { The fan's ACPI path, or "fan" for the board's. }
    Name: array[0..AbiCoolingNameCapacity - 1] of Char;
    { Cooling* kind. }
    Kind: LongWord;
    { 1 while it runs. }
    Running: LongWord;
    { Its speed in percent of full (0 off, 100 full on). }
    SpeedPercent: LongWord;
    { The thermal zone (CallListThermalZones' index) it cools, and the
      active trip point (0 the hottest) that runs it; High(LongWord)
      when not known. }
    ThermalZone: LongWord;
    ActiveLevel: LongWord;
    Reserved: LongWord;
  end;
  PAbiCoolingDevice = ^TAbiCoolingDevice;

  TAbiPerformanceState = record
    FrequencyMegahertz: LongWord;
    PowerMilliwatts: LongWord;
    LatencyMicroseconds: LongWord;
    { PerformanceState* flags. }
    Flags: LongWord;
  end;
  PAbiPerformanceState = ^TAbiPerformanceState;

  TAbiSystemInformation = record
    SystemName: array[0..AbiTextCapacity - 1] of Char;
    Release: array[0..AbiTextCapacity - 1] of Char;
    Version: array[0..AbiTextCapacity - 1] of Char;
    Machine: array[0..AbiTextCapacity - 1] of Char;
    NodeName: array[0..AbiTextCapacity - 1] of Char;
    TotalMemory: QWord;
    FreeMemory: QWord;
    UptimeMilliseconds: QWord;
    ProcessorCount: LongWord;
    Reserved: LongWord;
    { Average number of runnable threads over 1, 5 and 15 minutes, in
      hundredths. }
    LoadAverages: array[0..2] of LongWord;
    RunnableThreads: LongWord;
  end;
  PAbiSystemInformation = ^TAbiSystemInformation;

  TAbiVolumeInformation = record
    Name: array[0..AbiTextCapacity - 1] of Char;
    FileSystemType: array[0..AbiTextCapacity - 1] of Char;
    VolumeLabel: array[0..AbiTextCapacity - 1] of Char;
    TotalBytes: QWord;
    { Valid when HasFreeSpace is not zero. }
    FreeBytes: QWord;
    IsReadOnly: LongWord;
    IsSystemVolume: LongWord;
    HasFreeSpace: LongWord;
    { On a disk that can be unplugged (a USB disk). }
    IsRemovable: LongWord;
  end;
  PAbiVolumeInformation = ^TAbiVolumeInformation;

  { Arguments of CallMountVolume. }
  TAbiMountRequest = record
    { A device ("/dev/disk1p2", "disk1p2"), a volume ("/volumes/NAME") or
      "tmpfs" (with that FileSystemType). }
    Source: array[0..AbiMountTextCapacity - 1] of Char;
    { The directory to mount at; empty: on /volumes only. }
    Target: array[0..AbiMountTextCapacity - 1] of Char;
    { Empty, or the type the volume must have ("tmpfs" makes one). }
    FileSystemType: array[0..AbiTextCapacity - 1] of Char;
    { Comma separated mount options. }
    Options: array[0..AbiMountTextCapacity - 1] of Char;
  end;
  PAbiMountRequest = ^TAbiMountRequest;

  { One mounted volume (CallListMounts). }
  TAbiMountInformation = record
    { The volume's name in /volumes ("disk1p2", "tmpfs1"). }
    Name: array[0..AbiTextCapacity - 1] of Char;
    { Its device ("/dev/disk1p2"), or the type for a memory volume. }
    Source: array[0..AbiTextCapacity - 1] of Char;
    FileSystemType: array[0..AbiTextCapacity - 1] of Char;
    { Where the caller sees it: the mount point ("/tmp"), else
      "/volumes/NAME" ("/" for the system volume). }
    MountPoint: array[0..AbiMountTextCapacity - 1] of Char;
    { Its options as mount lists them ("rw,nosuid,uid=1000,..."). }
    Options: array[0..AbiMountTextCapacity - 1] of Char;
    VolumeNumber: LongWord;
    { Mounted at a directory (not only at /volumes). }
    IsAtDirectory: LongWord;
    { A bind mount: Root is the folder of the volume shown. }
    IsBindMount: LongWord;
    { Propagation (as Linux's mountinfo): the peer group it shares
      mounts with (0: not shared), the group it receives them from (0:
      not a slave), and whether it is unbindable. }
    PeerGroup: LongWord;
    MasterGroup: LongWord;
    IsUnbindable: LongWord;
    { The folder of the volume shown there ("/" for its root). }
    Root: array[0..AbiMountTextCapacity - 1] of Char;
  end;
  PAbiMountInformation = ^TAbiMountInformation;

  { CallGetFileTimes. }
  TAbiFileTimes = record
    Access: TAbiPreciseTime;
    Modification: TAbiPreciseTime;
    Change: TAbiPreciseTime;
    Birth: TAbiPreciseTime;
    { FileTimesHasBirthTime. }
    Flags: LongWord;
    Reserved: LongWord;
  end;
  PAbiFileTimes = ^TAbiFileTimes;

  { One change record of a watch (CallReadWatch). The name follows the
    record, then (renames) the old name, each ended by a zero. }
  TAbiWatchRecord = record
    { Bytes from the start of this record to the next one (a multiple
      of 8). }
    Size: LongWord;
    { WatchChange*. }
    Kind: Word;
    { WatchRecord*. }
    Flags: Word;
    { Bytes of the name and of the old name, without their zeros. }
    NameLength: LongWord;
    OldNameLength: LongWord;
  end;
  PAbiWatchRecord = ^TAbiWatchRecord;

  { A user to start a program as (TAbiProcessCreation.Identity). }
  TAbiProcessIdentity = record
    UserId: LongWord;
    GroupId: LongWord;
    GroupCount: LongWord;
    Reserved: LongWord;
    Groups: array[0..MaximumSupplementaryGroups - 1] of LongWord;
  end;
  PAbiProcessIdentity = ^TAbiProcessIdentity;

  { An entry of an object directory (CallListObjectDirectory). }
  TAbiObjectDirectoryEntry = record
    Name: array[0..ObjectNameCapacity - 1] of Char;
    { What the object is: Directory, Event, Semaphore, Mutex, Section,
      Timer, Port, Device, BlockDevice, Process, Console... }
    TypeName: array[0..31] of Char;
    { The handle kind it opens as (CallOpenNamedObject); 0 if it is not
      opened by name. }
    Kind: LongWord;
    { ObjectEntry*. }
    Flags: LongWord;
    OwnerId: LongWord;
    GroupId: LongWord;
    Mode: LongWord;
    { For a directory: how many entries it has. }
    EntryCount: LongWord;
    { References the kernel holds to the object (handles among them). }
    ReferenceCount: QWord;
  end;
  PAbiObjectDirectoryEntry = ^TAbiObjectDirectoryEntry;

  { Arguments of CallCreateProcess, passed by address. }
  TAbiProcessCreation = record
    Path: PChar;
    Arguments: PPChar;          { nil terminated }
    Environment: PPChar;        { nil terminated }
    WorkingDirectory: PChar;    { nil = inherit }
    InputHandle: Int64;         { handles of the caller to pass on }
    OutputHandle: Int64;
    ErrorHandle: Int64;
    { GroupInherit, GroupNew (a group led by the new process) or the id
      of an existing group of the caller's session to join (as setpgid:
      ErrorNotPermitted for another session's group, a number no
      process has, or with ProcessNewSession). A group whose leader has
      ended counts while the caller still holds the leader (a handle to
      it, or a child not waited for): the later commands of a pipeline
      join the first one's group even when it ended first. }
    GroupId: Int64;
    { nil: the caller's user and groups. Otherwise who the new process
      runs as (its real, effective and saved ids and its supplementary
      groups); root only (ErrorNotPermitted), for starting a user's
      programs (login, the session manager, services). }
    Identity: ^TAbiProcessIdentity;
    { ProcessNewSession, ProcessPassHandles, or 0. }
    Flags: QWord;
    { Read only with ProcessPassHandles (older programs end the record
      above): the address of PassedHandleCount Int64 handles. }
    PassedHandles: ^Int64;
    PassedHandleCount: QWord;
    { Read only with ProcessUnderDebugger: a debug port handle. }
    DebugPort: Int64;
  end;
  PAbiProcessCreation = ^TAbiProcessCreation;

  { What CallGetProcessResources gives. }
  TAbiProcessResources = record
    RegionCount: LongWord;
    RegionLimit: LongWord;
    HandleCount: LongWord;
    HandleLimit: LongWord;
    ThreadCount: LongWord;
    { The most processes its real user may run at once while it starts
      one (ProcessLimitProcesses; the default when it set none). }
    ProcessCountLimit: LongWord;
    { The regions' sizes (stack guards left out), in bytes; the pages
      mapped now (resident), the most there ever were, and those of them
      shared with other processes. }
    VirtualBytes: QWord;
    CommittedPages: QWord;
    PeakCommittedPages: QWord;
    SharedPages: QWord;
    { The commit charge (pages it may come to use: see
      ProcessLimitCommit) and its limit (0: none); the resident pages
      of mapped files (programs, libraries, file mappings) that another
      mapping maps too; the system's commit charge. }
    CommitChargePages: QWord;
    CommitLimitPages: QWord;
    PagesMappedElsewhere: QWord;
    SystemCommitChargePages: QWord;
  end;
  PAbiProcessResources = ^TAbiProcessResources;

  { What CallGetJobInformation gives. }
  TAbiJobInformation = record
    { The processes in the job now, and ever. }
    ActiveProcesses: LongWord;
    TotalProcesses: LongWord;
    { The pages its processes have committed together, the most there
      ever were, and its limit (0: none). }
    CommitChargePages: QWord;
    PeakCommitChargePages: QWord;
    CommitLimitPages: QWord;
    { Commitments refused for the limit. }
    CommitFailures: QWord;
  end;
  PAbiJobInformation = ^TAbiJobInformation;

  { What CallGetImageCacheStatistics gives. }
  TAbiImageCacheStatistics = record
    { Image sections kept (programs and libraries between loads), the
      relocated copies kept with them and the pages those hold. }
    CachedSections: QWord;
    RelocatedCopies: QWord;
    RelocatedPages: QWord;
    { Modules whose relocated pages came from a kept copy (no relocation
      work), modules relocated and their copy kept, modules relocated
      without keeping one (copy relocations, or no room). }
    RelocationsReused: QWord;
    RelocationsKept: QWord;
    RelocationsNotKept: QWord;
    { Libraries placed at the address their section had before (shared
      by every process: ImagePlacementShared), and copies dropped to
      give memory back. }
    SharedPlacements: QWord;
    CopiesDropped: QWord;
  end;
  PAbiImageCacheStatistics = ^TAbiImageCacheStatistics;

  { What CallGetProcessMemoryCharge gives (pages). }
  TAbiProcessMemoryCharge = record
    { Pages mapped, and those of them shared with other processes. }
    ResidentPages: QWord;
    SharedPages: QWord;
    { The commit charge, and the part of it not resident yet. }
    CommitChargePages: QWord;
    CommittedNotResidentPages: QWord;
    { Sections (shared memory) it made, mapped or not. }
    SectionPages: QWord;
    { What the policy weighs: resident + sections + committed not resident. }
    FootprintPages: QWord;
    { Its score (per mille of RAM plus the adjustment), or
      ProcessMemoryNotEligible if it would not be chosen. }
    OomScore: Int64;
    OomScoreAdjust: LongInt;
    { ProcessMemoryProtected: never ended for memory unless it asks. }
    Flags: LongWord;
  end;
  PAbiProcessMemoryCharge = ^TAbiProcessMemoryCharge;

  { What CallQueryMemory gives: the run of alike pages from BaseAddress
    for Length bytes, in the allocation (reservation, mapping, image
    segment run) starting at AllocationBase (0 when free). }
  TAbiMemoryInformation = record
    BaseAddress: QWord;
    Length: QWord;
    AllocationBase: QWord;
    State: LongWord;
    Protection: LongWord;
    Kind: LongWord;
    Reserved: LongWord;
  end;
  PAbiMemoryInformation = ^TAbiMemoryInformation;

  { One thread, as CallListThreads describes it. }
  TAbiThreadDetails = record
    ThreadId: QWord;
    { Its processor time, in nanoseconds. }
    ProcessorNanoseconds: QWord;
    { ThreadDetails*. }
    State: LongWord;
    { Its scheduling priority now (1 .. 31). }
    Priority: LongWord;
    { The processor it last ran on. }
    LastProcessor: LongWord;
    Reserved: LongWord;
    Name: array[0..ThreadNameCapacity - 1] of Char;
  end;
  PAbiThreadDetails = ^TAbiThreadDetails;

  { What CallGetModuleTls gives: each thread's block is BlockSize bytes
    aligned to Alignment, starting as a copy of the ImageSize bytes at
    ImageAddress followed by zeros. }
  TAbiModuleTls = record
    ImageAddress: QWord;
    ImageSize: QWord;
    BlockSize: QWord;
    Alignment: QWord;
  end;
  PAbiModuleTls = ^TAbiModuleTls;

  { What CallGetModuleDetails gives. Base and Limit as in
    TAbiModuleInformation; ImageStart and ImageEnd: the pages its
    loadable segments cover; its program headers as mapped in the
    process (ProgramHeaderCount entries at ProgramHeaderAddress); the
    module id its TLS relocations (R_*_DTPMOD64) get (0 for a module
    without thread-local storage: a static block's id is its distance
    from the thread pointer, a dynamic one's carries
    TlsDynamicModuleTag). }
  TAbiModuleDetails = record
    Base: QWord;
    Limit: QWord;
    ImageStart: QWord;
    ImageEnd: QWord;
    ProgramHeaderAddress: QWord;
    ProgramHeaderCount: QWord;
    TlsModuleId: QWord;
    Name: array[0..AbiModuleNameCapacity - 1] of Char;
  end;
  PAbiModuleDetails = ^TAbiModuleDetails;

  { CallTakeModuleInitializers: arrays of code addresses the caller
    provides (address and capacity) and the kernel fills (count). }
  TAbiModuleInitializers = record
    Initializers: QWord;
    InitializerCapacity: QWord;
    InitializerCount: QWord;
    Finalizers: QWord;
    FinalizerCapacity: QWord;
    FinalizerCount: QWord;
  end;
  PAbiModuleInitializers = ^TAbiModuleInitializers;

  { Who the other end of a channel is (CallGetChannelPeer). }
  { What CallReceiveNotification gives. }
  TAbiNotification = record
    { Notification* }
    Kind: LongWord;
    { EndReason* for NotificationEndRequested; 0 otherwise. }
    Reason: LongWord;
    { The process that sent it; 0 for the system (a terminal, the
      shutdown). }
    SenderProcessId: QWord;
    { What goes with it (NotificationTerminalResized: the size). }
    Value: QWord;
  end;
  PAbiNotification = ^TAbiNotification;

  { CallGetKeyboardSettings and CallSetKeyboardSettings. }
  TAbiKeyboardSettings = record
    { The active layout's name (us, de, ...): one of the loaded slots,
      see CallDescribeKeyboardLayout. }
    Layout: array[0..KeyboardLayoutNameCapacity - 1] of Char;
    { Milliseconds before a held key repeats (MinimumKeyRepeatDelay to
      MaximumKeyRepeatDelay). }
    RepeatDelay: LongWord;
    { Characters a second while it repeats (MinimumKeyRepeatRate to
      MaximumKeyRepeatRate). }
    RepeatRate: LongWord;
    { What moves to the next loaded layout: KeyboardSwitch*. }
    SwitchKeys: LongWord;
    { Get only: the active layout's slot. }
    ActiveSlot: LongWord;
  end;
  PAbiKeyboardSettings = ^TAbiKeyboardSettings;

const
  { CallDescribeKeyCharacter's levels and its dead keys' flag. }
  KeyLevelPlain = 0;
  KeyLevelShifted = 1;
  KeyLevelAltGr = 2;
  KeyDeadFlag = LongWord($80000000);

type
  { CallDescribeKeyboardLayout. }
  TAbiKeyboardLayout = record
    Name: array[0..KeyboardLayoutNameCapacity - 1] of Char;
    { In English: "German (QWERTZ)". }
    Description: array[0..KeyboardLayoutDescriptionCapacity - 1] of Char;
  end;
  PAbiKeyboardLayout = ^TAbiKeyboardLayout;

  TAbiChannelPeer = record
    ProcessId: QWord;
    { The effective ids when it connected or accepted. }
    UserId: LongWord;
    GroupId: LongWord;
    { Its session (see ProcessNewSession) and its name (the program's
      file name, as the process list gives it), as they were then: what
      the log service writes into a record as its writer's. }
    SessionId: QWord;
    ProcessName: array[0..ChannelPeerNameCapacity - 1] of Char;
  end;
  PAbiChannelPeer = ^TAbiChannelPeer;

  { A local socket's name (CallBindLocalSocket, CallConnectLocalSocket):
    Length bytes of Bytes, a path, or a name in the abstract namespace
    when Bytes[0] is 0 (then every byte of Length counts). }
  TAbiLocalSocketName = record
    Length: LongWord;
    Reserved: LongWord;
    Bytes: array[0..LocalSocketNameCapacity - 1] of Char;
  end;
  PAbiLocalSocketName = ^TAbiLocalSocketName;

  { Who sent a message, or made a connected socket. }
  TAbiLocalCredentials = record
    ProcessId: LongWord;
    UserId: LongWord;
    GroupId: LongWord;
    Reserved: LongWord;
  end;
  PAbiLocalCredentials = ^TAbiLocalCredentials;

  { CallSendLocalMessage and CallReceiveLocalMessage. }
  TAbiLocalMessage = record
    BufferAddress: QWord;
    Length: QWord;
    { Int64 handle numbers: to pass, or room for those received. }
    HandlesAddress: QWord;
    { Sending: how many to pass; receiving: room in, received out. }
    HandleCount: LongWord;
    { Set on return: LocalMessageTruncated, LocalMessageHandlesCut. }
    Flags: LongWord;
    { A TAbiLocalSocketName (0: none): where a datagram goes, or who sent
      what was received (Length 0 if the sender has no name). }
    NameAddress: QWord;
    { Receiving: the sender. }
    Credentials: TAbiLocalCredentials;
  end;
  PAbiLocalMessage = ^TAbiLocalMessage;

  { What CallCreatePseudoTerminal gives. }
  TAbiPseudoTerminal = record
    { The master side: reading gives what programs wrote to the
      terminal (ready to wait on when there is some); writing types into
      the terminal (ready when there is room). }
    OutputHandle: Int64;
    InputHandle: Int64;
    { The terminal itself, read and write: a console for programs. }
    TerminalHandle: Int64;
    { The terminal is /dev/ptsN. }
    Number: Int64;
  end;
  PAbiPseudoTerminal = ^TAbiPseudoTerminal;

  { The registers of a thread when it raised an exception. }
{$ifdef CPUAARCH64}
  TAbiContext = record
    { X0-X28, the frame pointer (X29) and the link register (X30). }
    X: array[0..30] of QWord;
    Sp: QWord;
    Pc: QWord;
    { PSTATE as SPSR holds it; a context may change only the condition
      flags (N, Z, C, V: bits 31-28). }
    Pstate: QWord;
  end;
{$else}
  TAbiContext = record
    Rax, Rbx, Rcx, Rdx, Rsi, Rdi, Rbp, Rsp: QWord;
    R8, R9, R10, R11, R12, R13, R14, R15: QWord;
    Rip: QWord;
    Rflags: QWord;
  end;
{$endif}
  PAbiContext = ^TAbiContext;

  { What the exception dispatcher gets (CallSetExceptionDispatcher). }
  { CallExecuteProgram's argument. }
  TAbiExecution = record
    Path: PChar;
    Arguments: PPChar;          { nil terminated }
    Environment: PPChar;        { nil terminated }
    { Handles closed once the new program is loaded (close-on-exec). }
    CloseOnExec: ^LongInt;
    CloseOnExecCount: QWord;
  end;
  PAbiExecution = ^TAbiExecution;

  TAbiExceptionRecord = record
    Code: LongWord;
    { Access violations: AccessKind*. }
    Access: LongWord;
    { The instruction that raised it (for a breakpoint, the one after). }
    Address: QWord;
    { Access violations: the address that could not be accessed. }
    FaultAddress: QWord;
    Context: TAbiContext;
    { Where the kernel left the floating point and vector registers as
      they were (AbiFloatingPointStateSize bytes on the stack, 64-byte
      aligned, above the record), for CallContinueWithState. }
    FloatingPointState: QWord;
    { The processor's own account of it (0 for an exception the kernel
      raised itself, as a stack overflow found in a system call): on
      x86-64 the vector (14 a page fault, 13 a general protection fault)
      and its error code (a page fault's: 1 the page was present, 2 a
      write, 16 an instruction fetch); on AArch64 the exception class
      (ESR_EL1 bits 31-26) and ESR_EL1 itself. }
    TrapNumber: QWord;
    TrapErrorCode: QWord;
  end;
  PAbiExceptionRecord = ^TAbiExceptionRecord;

  { What CallWaitForDebugEvent gives (the fields a kind does not use are
    zero). }
  TAbiDebugEvent = record
    Kind: LongWord;
    { DebugEvent* flags. }
    Flags: LongWord;
    ProcessId: QWord;
    ThreadId: QWord;
    Address: QWord;
    Size: QWord;
    { Modules: what was added to its link addresses (its load base). }
    LoadBias: QWord;
    EntryPoint: QWord;
    ExitCode: Int64;
    ExceptionCode: LongWord;
    ExceptionAccess: LongWord;
    FaultAddress: QWord;
    DebugStatus: QWord;
    Path: array[0..AbiDebugPathCapacity - 1] of Char;
  end;
  PAbiDebugEvent = ^TAbiDebugEvent;

  { A thread's registers for a debugger (CallGetThreadContext,
    CallSetThreadContext). }
  TAbiDebugContext = record
    { DebugContext*: the parts CallSetThreadContext changes. }
    Parts: QWord;
    Registers: TAbiContext;
    { The thread pointer (FS base; TPIDR_EL0). }
    ThreadPointer: QWord;
    { x86-64: DR0-DR3, DR6 and DR7 at their numbers (4 and 5 unused).
      Only local enables, and addresses in user memory, are taken.
      Zero on AArch64. }
    DebugRegisters: array[0..7] of QWord;
    FloatingPoint: array[0..AbiFloatingPointStateSize - 1] of Byte;
  end;
  PAbiDebugContext = ^TAbiDebugContext;

  { What a thread taking a signal finds on its stack (CallSetSignalDispatcher;
    struct fpos_signal_record in the C library). }
  TAbiSignalRecord = record
    Signal: LongWord;
    { SignalFromProcess (kill) or SignalFromKernel. }
    Code: LongWord;
    { The thread's mask before the handler; CallReturnFromSignal puts it
      back. }
    PreviousMask: QWord;
    FaultAddress: QWord;
    SenderProcessId: Int64;
    SenderUserId: QWord;
    Value: Int64;
    { The interrupted registers. }
    Context: TAbiContext;
    { SignalFromTimer: the timer and its overrun. }
    TimerId: LongWord;
    Overrun: LongWord;
    { The interrupted floating point and vector registers, as for an
      exception: CallReturnFromSignal puts them back from there. }
    FloatingPointState: QWord;
  end;
  PAbiSignalRecord = ^TAbiSignalRecord;

  { What CallWaitForSignal gives for the signal it took. }
  TAbiSignalInformation = record
    Signal: LongWord;
    { SignalFrom*. }
    Code: LongWord;
    SenderProcessId: Int64;
    SenderUserId: QWord;
    Value: Int64;
    TimerId: LongWord;
    Overrun: LongWord;
  end;
  PAbiSignalInformation = ^TAbiSignalInformation;

  { An alternate signal stack (CallSetAlternateSignalStack). }
  TAbiSignalStack = record
    Base: QWord;
    Size: QWord;
    { SignalStack*. }
    Flags: LongWord;
    Reserved: LongWord;
  end;
  PAbiSignalStack = ^TAbiSignalStack;

  { What a POSIX timer does when it expires (CallCreatePosixTimer). }
  TAbiTimerEvent = record
    { TimerNotify*. }
    Notify: LongWord;
    Signal: LongWord;
    { Given with the signal (si_value). }
    Value: Int64;
    { TimerNotifyEvent: an event handle of the caller's. }
    EventHandle: Int64;
  end;
  PAbiTimerEvent = ^TAbiTimerEvent;

  { A timer's setting (CallSetPosixTimer, CallSetIntervalTimer). }
  TAbiTimerSpec = record
    { Until the first expiry (or, with TimerAbsolute, its time); 0: not
      armed. }
    ValueNanoseconds: QWord;
    { Between expiries after that; 0: once. }
    IntervalNanoseconds: QWord;
  end;
  PAbiTimerSpec = ^TAbiTimerSpec;

  { Input events (/dev/events): what keyboards and pointing devices do,
    for programs that take the input (a display server). Reads return
    whole events. }
  TAbiInputEvent = record
    { Milliseconds since the system started. }
    Time: QWord;
    { InputEvent*. }
    Kind: Word;
    { Which device (a number per keyboard or pointing device). }
    Source: Word;
    { Keys: the key code (scan code set 1, KeyCodeExtended added for the
      keys after an E0 prefix). Buttons: Button*. }
    Code: LongWord;
    { Keys and buttons: 1 pressed, 0 released. Wheels: steps, positive
      away from the user. }
    Value: LongInt;
    { Motion: how far it moved (device units, right and down positive).
      Position: where it is, 0 to InputPositionMaximum across the whole
      screen (not pixels: the screen may be any size or scale). }
    X: LongInt;
    Y: LongInt;
    { Key presses: the character typed (Unicode), 0 if none (dead keys,
      modifiers, keys that send sequences). }
    Character: LongWord;
    { Modifier* held or on when it happened. }
    Modifiers: LongWord;
    Reserved: LongWord;
  end;
  PAbiInputEvent = ^TAbiInputEvent;

  { A message on a channel (CallSendMessage, CallReceiveMessage). }
  TAbiMessage = record
    Data: QWord;
    Length: QWord;
    { The address of HandleCount Int64 handles. }
    Handles: QWord;
    HandleCount: QWord;
  end;
  PAbiMessage = ^TAbiMessage;

const
  InputEventKey = 1;
  InputEventMotion = 2;
  InputEventPosition = 3;
  InputEventButton = 4;
  { Value: steps, positive away from the user (or to the right); Code:
    InputWheelVertical, or InputWheelHorizontal for a tilt or a sideways
    scroll. }
  InputEventWheel = 5;
  InputWheelVertical = 0;
  InputWheelHorizontal = 1;
  { A switch changed (Code: InputSwitch*; Value: 1 closed or online, 0
    open or offline): the lid, the AC adapter. }
  InputEventSwitch = 16;
  InputSwitchLid = 0;
  InputSwitchAdapter = 1;
  { Value 1: a convertible folded into a tablet (Linux's SW_TABLET_MODE). }
  InputSwitchTabletMode = 2;
  { Value 1: docked (Linux's SW_DOCK). }
  InputSwitchDock = 3;

  KeyCodeExtended = $100;
  { A keyboard's media and system keys (USB HID consumer and system
    controls, Drivers.HidControlReports), as the set 1 codes a PS/2
    keyboard's multimedia keys send after E0. }
  KeyCodeMute = $20 or KeyCodeExtended;
  KeyCodeVolumeDown = $2E or KeyCodeExtended;
  KeyCodeVolumeUp = $30 or KeyCodeExtended;
  KeyCodePlayPause = $22 or KeyCodeExtended;
  KeyCodeStopMedia = $24 or KeyCodeExtended;
  KeyCodePreviousTrack = $10 or KeyCodeExtended;
  KeyCodeNextTrack = $19 or KeyCodeExtended;
  KeyCodeCalculator = $21 or KeyCodeExtended;
  KeyCodeBrowserHome = $32 or KeyCodeExtended;
  KeyCodeBrowserSearch = $65 or KeyCodeExtended;
  KeyCodeBrowserFavorites = $66 or KeyCodeExtended;
  KeyCodeBrowserRefresh = $67 or KeyCodeExtended;
  KeyCodeBrowserStop = $68 or KeyCodeExtended;
  KeyCodeBrowserForward = $69 or KeyCodeExtended;
  KeyCodeBrowserBack = $6A or KeyCodeExtended;
  KeyCodeMyComputer = $6B or KeyCodeExtended;
  KeyCodeMail = $6C or KeyCodeExtended;
  KeyCodeMediaSelect = $6D or KeyCodeExtended;
  KeyCodePower = $5E or KeyCodeExtended;
  KeyCodeSleep = $5F or KeyCodeExtended;
  KeyCodeWake = $63 or KeyCodeExtended;
  { Keys set 1 has no code for: past every scan code. }
  KeyCodeNoScanCode = $200;
  KeyCodeBrightnessDown = KeyCodeNoScanCode + 1;
  KeyCodeBrightnessUp = KeyCodeNoScanCode + 2;
  { The wireless radio button (airplane mode). }
  KeyCodeAirplaneMode = KeyCodeNoScanCode + 3;
  { Keys this ABI names by their Linux input code (input-event-codes.h:
    KEY_*), the platform drivers' keymaps' (Io.SparseKeymaps): a key
    without a set 1 code is KeyCodeLinuxInput plus its Linux code. }
  KeyCodeLinuxInput = $400;
  KeyCodeDisplaySwitch = KeyCodeLinuxInput + 227;
  KeyCodeKeyboardLightToggle = KeyCodeLinuxInput + 228;
  KeyCodeKeyboardLightDown = KeyCodeLinuxInput + 229;
  KeyCodeKeyboardLightUp = KeyCodeLinuxInput + 230;
  KeyCodeCamera = KeyCodeLinuxInput + 212;
  KeyCodeScreenLock = KeyCodeLinuxInput + 152;
  KeyCodeBluetooth = KeyCodeLinuxInput + 237;
  KeyCodeWirelessLan = KeyCodeLinuxInput + 238;
  KeyCodeMicrophoneMute = KeyCodeLinuxInput + 248;
  KeyCodeTouchpadToggle = KeyCodeLinuxInput + $212;
  KeyCodeTouchpadOn = KeyCodeLinuxInput + $213;
  KeyCodeTouchpadOff = KeyCodeLinuxInput + $214;
  KeyCodeRotateLock = KeyCodeLinuxInput + $231;
  ButtonLeft = 1;
  ButtonRight = 2;
  ButtonMiddle = 3;
  ButtonFourth = 4;
  ButtonFifth = 5;

  InputPositionMaximum = 65535;

  ModifierShift = $01;
  ModifierControl = $02;
  ModifierAlt = $04;
  ModifierAltGr = $08;
  ModifierCapsLock = $10;
  ModifierNumLock = $20;
  ModifierScrollLock = $40;
  { The Super (Windows logo) key, left or right. }
  ModifierSuper = $80;

{$include Abi.Networking.inc}
{$include Abi.EventDescriptors.inc}
{$include Abi.SerialPorts.inc}
{$include Abi.HardwareData.inc}
{$include Abi.Wireless.inc}
{$include Abi.ConnectionSharing.inc}
{$include Abi.Encryption.inc}
{$include Abi.Gamepads.inc}
{$include Abi.FirmwareVariables.inc}
{$include Abi.Disks.inc}
{$include Abi.KeyboardLayouts.inc}
{$include Abi.Touchpads.inc}
{$include Abi.Bluetooth.inc}
{$include Abi.Cameras.inc}
{$include Abi.Devices.inc}
{$include Abi.Drivers.inc}
{$include Abi.HardwareErrors.inc}
