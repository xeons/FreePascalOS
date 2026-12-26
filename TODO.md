# TODO

Roughly in the order they unblock each other. See `docs/Architecture.md` for
how the existing pieces fit together.

## Hardware discovery

- [x] Parse ACPI tables (RSDP from the loader → XSDT/RSDT → table lookup)
- [x] Use the MADT for I/O APICs and interrupt source overrides
- [x] Use the MADT processor list (starting the other processors)
- [x] FADT: power off, reset, sleep states (S3, S5)
- [x] HPET: driver (ACPI table, 32/64-bit counter, one-shot and periodic
      comparators, FSB / I/O APIC / legacy replacement routes checked by test
      interrupts, suspend to RAM), calibration order (hypervisor leaf, kvmclock,
      CPUID 15h/16h, HPET, ACPI PM timer, PIT), HPET clock source and TSC
      watchdog, HPET broadcast timer for deep idle states, call 236
- [ ] HPET follow-ups: a comparator per processor where enough have FSB
      delivery (no wake-up IPI); FSB messages under interrupt remapping (an IRTE
      with the HPET's source id from the DMAR/IVRS device scope); /dev/hpet or
      comparators for programs; the PNP0103 device's _STA (firmware that hides
      the HPET); the watchdog per processor (counters out of step between
      processors); verify CPUID 15h crystal figures and the PIT probe on real
      hardware that gates the PIT off
- [x] I/O APIC driver; route legacy IRQs onto the device vectors (0x30-0x3F)
- [x] Map MMIO with proper caching attributes (`Memory.DeviceMapping`)
- [x] PCI / PCI Express configuration space enumeration (ECAM from MCFG)
- [ ] Legacy configuration access (ports 0xCF8/0xCFC) for machines without MCFG
- [x] MSI interrupts for PCI devices (AHCI)
- [x] MSI-X (one vector per device, through table entry 0)

## Multiprocessor support

- [x] Per-processor data block (current thread, idle thread, scheduler state),
      reached through GS with SWAPGS on every user/kernel transition
- [x] Start application processors (INIT/SIPI trampoline below 1 MiB)
- [x] Per-processor GDT, TSS and interrupt stacks
- [x] Inter-processor interrupts: TLB shootdown, reschedule, panic halt (NMI)
- [x] Record the owning processor in the debug output lock
- [x] Save and restore floating point / SSE registers at thread switches
- [x] Per-processor run queues; placement by last processor, idle processors
      take work from busy ones
- [x] Split the dispatcher lock (per-processor scheduling locks; the dispatcher
      lock keeps only wait queues; work stealing by try-lock, idle pull)
- [x] Device interrupts spread over the processors (round robin, not the boot one)
- [x] Batched TLB shootdowns for large unmaps (one interrupt per 32-page run)
- [x] Processor affinity for threads and processes (taskset)
- [x] Processor layout (Kernel.ProcessorTopology, Kernel.CpuidTopology:
      packages, cores, SMT siblings, L2/L3 groups from CPUID 1Fh/0Bh, 4,
      8000_001Dh, or the MPIDR and the device tree's cpu-map; NUMA nodes and
      distances from the SRAT/SLIT, Firmware.AcpiNuma); placement prefers an
      idle core over a busy core's sibling, then cache-hot and near
      processors (Kernel.PlacementPolicy); up to 256 processors (processor
      sets, calls 295-299); lscpu, wide taskset and nproc; make topology-test
- [x] Hybrid processors: kind of core and capacity from CPUID 1Ah and Intel's
      hardware feedback interface (Hal.HardwareFeedback) or
      capacity-dmips-mhz; real-time, boosted and Interactive threads on fast
      cores, Idle and Background on efficient ones, a thread moved when its
      kind of core frees
- [x] A processor given a thread is not taken as idle for the next one
      until it runs it (threads woken together spread out; a self test)
- [x] Processor isolation (isolcpus=LIST, Kernel.ProcessorIsolation: no
      default-affinity threads or device interrupts there, a longer
      deferred tick) and taking processors offline at run time
      (CallSetProcessorOnline 312, chcpu; its threads, timed waits and
      timers moved)
- [ ] Offlining: retarget the message interrupts already routed to the
      processor (needs the drivers or the remapping tables), then park it
      through the freeze path (PSCI CPU_OFF on AArch64)
- [ ] NUMA: node-local page allocation (a free list per node, first touch
      from the running processor's node; Memory.PhysicalPages has one free
      list); ACPI PPTT and CPPC capacities on arm64 servers booted through
      ACPI

## Kernel core

- [ ] Boot self tests that can fail on a heavily loaded host under TCG
      (seen with ~24 busy loops plus several QEMUs): shared lock readers
      holding it together, the clock page's uptime and
      wall clock against the kernel's, unmounting the memory volume, the
      HPET broadcast ending late, "sleep took far too long", an idle
      processor refusing a steal; make each deterministic or tolerant of
      vCPU stalls without losing what it catches; also "a physical page
      stayed in the quarantine" (`TestPhysicalPageQuarantine`) on arm64
      el2/max with several QEMUs at once, likely racing other processors'
      allocations; and multi-threaded TCG on arm64 GICv2 sometimes
      delivers a correctly set generic timer up to 0.75 s late (QEMU, not
      the kernel; the el2 boot runs `thread=single` to avoid it, el1/max
      cannot because their scheduler stress test needs parallel vCPUs;
      the dynamic tick's waker check now fails only when most of its
      rounds are late, as a left-deferred tick makes them, so one such
      late timer no longer fails the el1 boot)
- [ ] arm64 coretest: `timetest` failed once under the KVM run's arm64 (TCG) coretest
      (463 of 464) and passed in the next run; its output was lost: the arm64 test
      prints only the failing command, not the expected and received output, and the
      next run overwrites build/arm64/test-arm64-coretest.log — print both and keep
      the log of a failed run
- [x] Self test and clock races fixed: the heap test runs before the drivers
      and system threads (RunEarlyKernelSelfTests) and counts the heap's own
      pages (KernelHeapPagesOwned); thread exit counts kernel stacks
      (KernelStackCount); a failing timers test says whether the timer was
      late or lost; the scheduler stress starts its ring after the meddler;
      lost timers fixed (a timer added on a processor whose timer stopped
      in idle rearms it in full, a due clock interrupt is not moved later,
      no timer-stopping idle state while one is due)
- [x] Timeouts on waits, and alertable waits (`WaitForEventWithOptions`)
- [x] Mutexes (owner tracking, recursion)
- [x] Semaphores and reader/writer locks (kernel; semaphore objects for programs,
      calls 140-142, waitable with wait-for-all)
- [x] Named objects (events, semaphores, mutexes, sections and timers named
      and opened by name, create-or-open in libsystem; calls 200-205) and
      mutex objects for programs (calls 206-207: owner, recursion, waits for
      all, abandonment reported as WaitAbandoned)
- [x] Use shared locks for more read-mostly lookups (handle table reads without
      the process lock, the process registry, the mount list)
- [ ] Node cache lookups without the volume's operation lock (every file
      operation holds the volume lock throughout; needs that lock split)
- [x] Wait on multiple objects
- [x] Deferred calls that run at dispatch level (for device drivers)
- [x] Priority boosting for threads woken from waits (by wake reason, decay per
      time slice, starvation boost; never the real-time class)
- [x] Priority classes (Idle 4, Background 6, Normal 8, Interactive 10, System 12;
      CallSetPriorityClass): display server System, session manager, desktop and
      task manager Interactive, content processes Background/Idle
- [x] Fair share between processes (Kernel.FairShare: decayed run time per process,
      up to two levels below the base while over its share of the processors)
- [x] Priority inheritance for kernel mutexes; the memory pressure thread in the
      real-time class
- [x] Priority inheritance across several mutexes (the highest owed priority
      kept, recomputed on each release), handed to the next owner at once,
      along chains of owners (8 steps), following waiters' priority changes;
      decay, fair share and starvation boosts stop at it
      (Kernel.PriorityInheritance)
- [x] Priority-inheriting user locks (CallLockAddress 293, CallUnlockAddress
      294: owner's thread id in the lock word, owner-died hand-over);
      Sys.Locks and the runtime's critical sections use them
- [ ] Priority inheritance for shared locks' exclusive holders
- [ ] Foreground boost: the display server telling the kernel the process of the
      focused window, for a longer time slice or a level above its class
- [x] Processor limits per group: named scheduling groups, nested (at most 64,
      eight deep), each with a weight and a hard cap per period like cgroup
      cpu.max (Kernel.GroupRegistry, Kernel.GroupLimits; calls 307-311);
      children join their parent's group; cpulimit; the service manager's
      cpu-weight and cpu-max
- [ ] Scheduling groups per session and per user made by the session
      manager; groups kept across boots; a service's group made before it
      starts (a process it starts in its first moments escapes the group)
- [x] Time slices by measured time (20 ms of clock time to SliceEndTime, the
      clock interrupt set for it) and, within a priority, an earliest-eligible
      virtual run time order (Kernel.VirtualTime, EEVDF-like)
- [x] Per-thread quality of service (Kernel.ThreadQos: Interactive ..
      Maintenance as a priority offset, the kind of core, the clock range
      and the timer slack; calls 302, 303); the display server and audio
      Interactive, hidden web content Background
- [x] Real-time policies (Kernel.RealTimePolicy): FIFO and round robin in
      16-30, deadline (runtime, deadline, period) with admission control;
      realtimelimit= (95 % by default); calls 304-306 with a per-process
      allowance granted by root; the audio mixer FIFO at 24
- [x] Timer slack (Kernel.TimerSlack): soft and hard due times, waits ended
      together; per quality of service, none for kernel and real-time threads
- [x] Scheduling seen and changed from user mode: CallListThreadScheduling
      (313: policy, QoS, priorities, inheritance, throttling, processor,
      utilisation, user/kernel time, context switches),
      CallSetProcessThreadQos and CallSetProcessThreadScheduling (314, 315)
- [x] Deferred-tick processor time split between user mode and the kernel
      by the thread's crossings, not charged whole to the last sample
- [ ] An I/O scheduler, so a thread's quality of service also gives its
      disk requests a priority
- [x] responsivetest (scripts/test-responsiveness.sh) runs in the suite and
      passes under TCG and KVM (37 checks)
- [x] Stack back trace in the panic screen (frame pointer walk, kernel
      symbol table made at build time, also over netlog; testpanic option)
- [x] Kernel stack traces of any thread (kshell `trace`, the hang watch)
- [x] Crash reports with module names and load bases
      (CallGetProcessModules, symbolize.py --report)
- [x] Back traces of user programs from the kernel's own crash report
      (call frame information: loaded .eh_frame through .eh_frame_hdr,
      Free Pascal's .debug_frame from the module file; frame pointers
      elsewhere; named from .symtab or the dynamic symbols)
- [ ] User back traces through libraries a C program's dynamic linker
      maps itself (not in the kernel's module list: bare addresses)
- [x] Tickless idle: an idle processor's tick stops until its next due
      time (per-processor clock interrupt counters; coretest checks under
      5 a second per idle processor)
- [x] Idle states: MWAIT C-states (CPUID 5, ACPI _CST functional fixed
      hardware), PSCI CPU_SUSPEND standby states from the device tree
- [x] Nanosecond wall clock (CallGetPreciseTime), stepped or slewed
      (CallAdjustWallClock); invariant TSC check, kvmclock under KVM
- [x] SNTP client service (timesync, on by default; a hardware clock in local time for dual boot)
- [x] Dynamic tick for busy processors (no tick while one thread runs
      alone on a processor: a residual tick a second; a thread queued
      there, a switch or an alert brings it back; dynamictick=off;
      powerstat --check-busy in coretest; a switch to a thread left
      alone defers it at once, so wake-ups beside it cost no tick)
- [x] A shared read-only page with the clock's parameters (vDSO-style) so
      the runtime reads the time without a system call (TAbiClockPage,
      AuxiliaryClockPage; RDTSC / CNTVCT_EL0; Sys.Time, Now,
      GetTickCount64; ClockPageTest, timetest)
- [ ] The clock page under KVM's paravirtual clock (per-processor
      pvclock records mapped for programs; they make the system call
      for now)
- [x] Power-down idle states (PSCI CPU_SUSPEND power-down through the
      start-up entry, idle=powerdown-test on QEMU; deep and port C-states
      without ARAT) with a broadcast timer (boot processor; self test,
      idlebroadcast=force); _PDC/_OSC before _CST; ACPI P-states
      (_PSS/_PCT/_PPC, governor thread) or HWP for frequency scaling on PCs
- [x] Processor clocks driven by the scheduler (Kernel.ProcessorPerformance,
      Kernel.PerformancePolicy: per-processor and per-thread utilisation,
      the profile's headroom, the thermal ceiling): Intel HWP, AMD CPPC
      through MSRs, ACPI P-states per processor through the MSR, the Pi's
      governor following the profile; power profiles (Performance,
      Balanced, Power saver; calls 300, 301, powerstat --profile);
      CallGetPerformanceControl, CallListProcessorPerformance and
      CallSetPerformanceLimits (316-318)
- [ ] Clock drivers not done: AMD shared-memory CPPC (ACPI _CPC, older Zen 2),
      the HWP package request, arm64 ACPI CPPC and SCMI; the real clock
      read from APERF/MPERF (only the applied level is shown)
- [ ] Power: display blanking after idle (the display server has no
      blanking, the drivers no DPMS), lid actions (the lid is only a wake
      device), configurable power and sleep buttons (the power button
      always shuts down), sleep after idle, an AC adapter (ACPI0003) driver
- [x] Raspberry Pi 5: the fan through RP1's PWM (with RP1's clock
      generator) for speeds between off and full (built only; falls back
      to on/off when the PWM does not read back as set)
- [ ] Raspberry Pi 5: check the fan PWM, the clock governor, the fan pin
      and the thermal limit on the board (Drivers.Rp1Pwm and Rp1Fan now
      checked against Linux's clk-rp1, pwm-rp1 and pinctrl-rp1: the
      crystal's mux index and the pin's overrides were wrong, now fixed)
- [ ] Raspberry Pi 5: the fan's speed in RPM (the device tree's
      rpm-regmap/rpm-offset: a tachometer count at PWM1 + 3Ch)
- [ ] Uptime step back after resume under KVM (seen once in a suspend
      stress run; kvmclock guard added, cause not confirmed)
- [x] Core audit fixes: AArch64 suspend keeps FP/SIMD registers; freeze
      handshake (no processor left frozen); clock paused last; x86 user
      copy recovery bound to the copy routines, CLAC at interrupt entry,
      NMI/MC GS check; atomic idle check-and-wait; thread reaper thread;
      priority lowering reschedules; GIC/I/O APIC locks; ITS pending
      tables kept; release/acquire processor table; per-processor panic
      trace; strict UTF-8 decoding; bounded wall clock adjustments
- [x] A regression test for the idle lost wakeup and for priority lowering
      latency (Kernel.SchedulerLatencySelfTest: the idle window hook holds
      a processor between check and wait for a wake-up and a refused
      steal; an endless time slice for the priority lowering)
- [x] Interrupt remapping (VT-d / AMD-Vi) so device interrupts can reach
      x2APIC ids above 255 (on where an id is above 255, or intremap=on;
      make interrupt-remapping-test behind QEMU's intel-iommu and
      amd-iommu)

## Memory management

- [x] Reclaim the loader's boot data pages once the kernel no longer needs them
      (all but the boot stack and the device tree, after phase 1's self tests)
- [x] Map .text/.rodata/.data by their permissions with no-execute (EFER.NXE
      in the loader; the window, heap, stacks and devices no-execute; the
      window's view of the code and read-only data read-only), verified by a
      page table walk at every start (W^X) and by deliberate violations
      (`selftest=nx|textwrite|userexec|useraccess|pagepoison`)
- [x] SMEP and UMIP on x86-64, PAN on AArch64 (with SMAP and PXN: the kernel
      never runs user code and reaches user memory only through the copy
      routines)
- [x] Object reference counts saturate (with a warning) instead of wrapping
- [x] Contiguous physical allocations (for DMA buffers): a free-frame
      bitmap next to the doubly linked free list, searched a word at a
      time for runs with an alignment, a boundary and an address range
      (Memory.FrameRuns, AllocatePhysicalRun); Io.Dma takes its buffers
      from them (AllocateAlignedDmaBuffer, LimitDmaBoundary; xHCI 64 KiB);
      tools/FrameRunTest and kernel self tests
- [x] Per-process address spaces (copy the kernel half of the top level table)
- [x] Page fault handling for demand-zero memory
- [x] Growable region table: an address space's regions in a balanced tree
      (logarithmic fault lookup, overlap check and first-fit search) instead
      of a fixed 1024-entry table, bounded by a per-process region limit
- [x] Every region released with its owner: thread stacks, guards and thread
      data however a thread ends, threadvar blocks of threads ended from
      outside (AllocateForThread), heap chunks of ended threads kept by the
      heap check quarantine; checked by limittest
- [x] Demand paging from files (map executables instead of copying them in):
      program and library pages come from the file's mapped pages
      (Processes.MappedFiles) on first touch, shared between processes;
      image sections keep only headers and the few built pages
- [x] Reserve / commit / decommit / protect / query (CallReserveMemory 160 ..
      CallSetMemoryPolicy 165), user W^X with a dynamic code opt-in, one-shot
      guard pages, commit charge per process (ProcessLimitCommit) and system
      wide (Memory.CommitCharge)
- [x] File mappings (CallMapHandle on regular files): read-only shared and
      private copy on write, coherent with write() for shared mappings,
      private ones keeping what they saw; maptest
- [x] A removed or replaced file is freed once nothing maps it: the image
      section cache drops a file's sections when it loses a name
      (AddFileRemovedHook), so a removed library or a program replaced
      while running no longer leaves an orphan inode at unmount; coretest
      checks the system disk's used space around it (and e2fsck after)
- [x] Shared writable file mappings (through a handle open for writing):
      pages marked dirty on the first write, write access taken from every
      mapping before a write-back, written back on CallSyncMemory (214),
      unmap and process end, sync, after 5 s on the background writer and
      when the mapped file goes; write() copies only the changed bytes into
      resident pages; filemaptest, mapped file self test
- [x] Evicting mapped file pages under memory pressure: the "mapped files"
      shrinker drops clean pages nobody maps, and (hard) unmaps clean mapped
      ones through the mapped file's list of mapping regions to read them
      again on the next touch; preserved snapshot pages and dirty pages stay;
      CallTrimMappedFiles (217), CallQueryMemoryResidency (215),
      CallGetMappedFileStatistics (216)
- [x] read() is served from a mapped file's resident pages (it also sees
      what a shared writable mapping wrote before it is written back)
- [ ] Mapped file pages could be the block cache's line pages themselves
      (PinCachedPage, needs a file-page-to-disk-block query from each file
      system and care when blocks move, e.g. after a truncate): a page read
      for a mapping is still in the cache too until the cache drops it
- [ ] A mapped file's page table does not grow: a file that grew after it was
      first mapped can be mapped only up to its old size until every mapping
      of it is gone
- [x] Copy-on-write sharing of program and library pages between processes
      (image sections, reference counted physical pages)
- [x] Keep relocated copies of image pages per load address, so loading a
      library needs no relocation work at all (Processes.RelocatedCopies:
      keyed by the bias and every symbol resolution, kept with the image
      section, dropped under memory pressure; libraries keep the place
      their section was given first, aslr=process for per-process
      places; CallGetImageCacheStatistics 208; latelibtest)
- [x] Heap checking in the kernel heap and every program's heap (kernel option
      `heapchecks`, `HEAP_CHECKS`): fill patterns that make freed pointers
      non-canonical, guards after blocks, double free detection, a quarantine
      checked when blocks leave it; on in every test boot
- [x] Page heap (HEAP_CHECKS=pages): every block on pages of its own,
      end-aligned against a reserved page, freed pages decommitted and their
      reservations kept back (the last 1024) from reuse
- [x] Heap checking for the physical page allocator (fill freed pages, keep
      them from reuse for a while, check them when they leave the quarantine)

## Objects and processes

- [x] Hierarchical object namespace (directories `\Device`, `\Storage`,
      `\Kernel`, `\Ports`, `\Shared`; owners, modes and the sticky bit on
      names and directories; objls)
- [x] Per-process handle tables
- [x] Growable handle tables (two levels, lowest free number first) up to a
      per-process handle limit; limits for regions and handles
      (CallGetProcessResources, CallSetProcessLimit), inherited by children
- [x] Passing more handles than the standard three to a new process
      (ProcessPassHandles)
- [x] Out-of-memory policy: the largest process by resident and committed pages ends
      with 137 (OOM score adjustment, the initial program and adjustment -1000 spared
      unless asking, kernel log and NotificationProcessEndedForMemory); per-user process
      limit (ProcessLimitProcesses); CallGetMemoryPressure, free
- [x] Commitments feed the OOM policy (Processes.MemoryCharges.SetCommitCounters, from
      the reserve/commit work): the footprint counts commitments not
      resident yet; CallGetProcessMemoryCharge (209) shows any process's
      charge and score; memorytest charge
- [x] System commit limit enforced (RAM less the kernel's own, commitlimit=PERCENT,
      1/32 kept for essential processes; stacks charged their first 64 KiB)
- [x] Memory reserve below the critical watermark for the kernel and essential
      processes; thrash guard on evicting mapped pages (Memory.ThrashGuard)
- [x] Jobs: processes charged together against one commit limit (CallCreateJob ..
      CallGetJobInformation 271-274); the browser's content processes in one
- [x] OOM policy prefers sandboxed and background processes, protects the System
      class, spares the Interactive class longer
- [ ] Jobs: ending every member when the last handle closes, notifications when a
      job's limit refuses, working-set (resident) limits beside commit limits
- [ ] Stack commit charged page by page as a stack grows (now a fixed first 64 KiB),
      so a deep recursion is refused by the commit limit, not ended by the policy
- [ ] Accessed bits for mapped file eviction (the thrash guard only limits the rate;
      eviction itself still rotates without regard to use)
- [x] Commit policy for a system without a paging file: commitments backed by RAM less
      the kernel's pages, the caches' kept pages (block cache minimum, mapped file
      pages) and the critical watermark; committed pages claim the reserve down to
      half the watermark (never refused while caches or the reserve back them); commit
      pressure (room under the limit below the low watermark) reported as memory short,
      counted as a pressure event and shrinking the caches for untouched promises;
      refusals logged; simulated in ResponsivenessPolicyTest (CommitSimulation)
- [x] Heuristic overcommitment by default (Mesa's softpipe was refused at 437 MiB
      committed of 451 MiB with 227 MiB untouched and 235 MiB free): only one
      commitment larger than the backable pages or a total beyond 4 times them is
      refused; commitlimit=PERCENT is strict accounting (100: every commitment
      backed), commitlimit=off none; job and process limits strict under every policy;
      the policy and the largest commitment in TAbiMemoryPressure, free and the boot log
- [x] mlibc: malloc returns null with ENOMEM when the kernel refuses memory instead
      of panicking (toolchain/patches/mlibc/0005); ctest "allocation failure", cxxtest
      std::bad_alloc
- [ ] Run the whole suite on the overcommit default (coretest's gltest on softpipe,
      ctest, memorytest cache on amd64 512 MiB and arm64 1 GiB, responsivetest,
      test-memory-pressure.sh now without commitlimit=off) and tune the ceiling
      (OvercommitCeilingPercent) from the kernel's "commit limit refused" lines
- [ ] Offer upstream mlibc the allocation failure patch (map() returning 0; the
      sharded slab allocator on master asserts the same way)
- [ ] Charge the copies writable images and private file mappings may need when a
      page is first written rather than when mapped (what is charged now is the whole
      writable part, touched or not)
- [x] Process creation and teardown
- [x] Waiting on process objects (exit notification)
- [x] Multiple threads per user process (CreateThread, ExitThread, WaitForThread,
      thread handles; an uncaught exception in one thread ends the whole process)
- [x] User-mode locks: atomic fast path, CallWaitOnAddress / CallWakeAddress
- [x] Exception fixups for kernel accesses to user memory (fault-tolerant copy
      routines, transfer buffers for reads and writes, SMAP when available)
- [x] Libraries loaded with LoadLibrary that have thread-local storage or
      initializers: dynamic TLS (per-thread blocks made on first touch, for
      ELF TLS and the threadvars of Free Pascal libraries), DT_INIT /
      DT_INIT_ARRAY before LoadLibrary returns, DT_FINI_ARRAY / DT_FINI at
      the end, Free Pascal libraries' own unit initialization (si_dll)
- [x] Resource strings of Free Pascal libraries loaded at run time (their
      tables merged into the program's, so SetResourceStrings reaches
      them); initial and local exec TLS accesses into libraries loaded
      late (a 2 KiB static TLS surplus, filled into every thread when
      the load succeeds); latelibtest with libstatictls
- [x] Thread priorities set by programs (offsets from the process's)
- [x] Thread names (CallSetThreadName, CallListThreads; TThread, hang
      reports, the debug shell's threads command, ps -L/-T, the task
      manager's properties)
- [x] Address space layout randomization: the program, each library, the
      allocation area, thread stacks and data, the main stack (aslr=off for
      the old fixed layout); Kernel.Random (ChaCha20, hardware and boot
      entropy)
- [x] Ending another program (TerminateProcess; kill, timeout)
- [x] Ending a stuck program always works: checked for spinning threads,
      every kind of kernel wait, deadlocks, sockets and windows that stop
      being served (hangtest --check); a thread started during the ending
      never runs; kill -9 of a group; a process still there 10 s after it
      was told to end is reported with its threads ([ending])
- [x] Bound the kernel's remaining non-alertable waits a user thread can
      reach (device open and close, block I/O, the wait after cancelling a
      request), so a driver that never completes cannot keep a process
      from ending (Io.BoundedRequests: given up 5 s after a cancel or
      once the thread must end; audio drain stops on a stalled device)
- [x] A stale kernel translation after a TLB shootdown: the unmapping
      thread could move to another processor between its local
      invalidation and InvalidateRemoteTranslations, which skipped that
      processor (a freed heap block with a zeroed header in the TCG clock
      test). The sender invalidates on its own processor too; a request
      completed twice, a bounded request released once too often and a
      kernel address range freed while free now panic where they happen;
      Kernel.BoundedRequestStressTest (boundedstress for 30 s) and
      stress-suspend.py's DISKLOAD=1 exercise the paths
- [x] Ctrl-C on the console: process groups, a foreground group, programs may ignore it
- [x] Stopping and continuing programs (job control: kill -STOP/-CONT, Ctrl-Z)
- [x] Asynchronous notifications a program can handle: a notification queue
      waited on like a handle (requests to end with a reason - asked,
      service stop, shutdown, log off, hang-up, Ctrl-C - and the terminal's
      size); the kernel ends a program for a request it does not take, as
      before (timers are waitable objects; processor exceptions are catchable)
- [x] Termination handlers for programs without a loop of their own (Sys.Termination:
      interrupt, terminate, hang-up, run on the runtime's notification thread;
      Sys.TerminalResizes), and a grace period: an end request taken but not
      answered for 3 s lets the next one end the program at once (CallAnswerEndRequest)
- [x] Terminal programs: the termio unit (TTermios, TCGetAttr/TCSetAttr, CFMakeRaw,
      IsATTY, TCGetWinSize), read limits (VMIN/VTIME), Enter as a carriage return,
      flushing typed input
- [ ] The C library's termios onto the read limits, ConsoleModeKeepReturn and
      ControlFlushConsoleInput (it maps only ECHO, ICANON and ISIG today)
- [x] Users, groups and permission checks: real/effective/saved ids, supplementary
      groups, umask, set-user-ID programs; open, create, remove, rename, search,
      chmod, chown, times and execute are checked
- [x] Sticky directories (/tmp: only the owner may remove or replace a name)
- [x] Permission checks on FAT and exFAT beyond their read-only attribute (uid=, gid=, umask=,
      fmask=, dmask= mount options; the read-only attribute kept)
- [x] Process list (ps, pgrep, pkill), per-thread CPU time
- [x] Audit of memory, processes and objects fixed (loadertest, ctest security):
      crafted ELF files confined to their module and user space, the kernel's
      window into a process limited to its own private writable pages, fork
      copy on write whatever the protection, exec/spawn/LoadLibrary check and
      load one open file, AT_SECURE, reference counted address spaces, fork
      limits, signals per process, pending signals kept across exec, hard
      process limits, sections charged to their creator, handle reserved
      before a thread starts, mapped files joined under the volume lock
- [x] A private mapping of a large file another program writes: the file
      system reports the range before each change (TFileChangingHook), and a
      private mapped file becomes a snapshot that reads only the pages a
      change touches (marked preserved), not the whole file; filemaptest
      checks one page read for a 1 MiB file
- [x] Executing a program the caller may run but not read (mode 0711): opened
      on the kernel's authority after the execute check, AT_SECURE set and the
      process marked (TProcess.ImageUnreadable)
- [x] Spawn joins only a group of the caller's session (CallCreateProcess
      GroupId), as setpgid does
- [x] A pipeline's later command joins the first one's group even when that
      one has ended (a group counts while the caller still holds its
      leader); notifytest
- [x] Process control for debuggers (calls 280-292, Sys.Debugging): debug
      ports, attaching at start or later, debug events (process, library
      and thread events, INT3, single steps, debug registers, first and
      last chance exceptions, breaks, debug output) with the process held,
      another process's memory and registers; debugtest; races fixed
      (ContinueDebugEvent after the waiter freed its entry, a hold's alert
      and reason given up together)
- [ ] Process control on AArch64: single steps and debug registers
      (watchpoints); only BRK breakpoints, registers and memory now

## I/O

- [x] I/O manager: driver objects, device objects, request packets; devices
      under /dev (memory devices, console, disks and partitions)
- [x] Keyboard, serial and AHCI drivers as driver objects; asynchronous requests
      with completion routines and cancellation; AHCI completes by MSI
- [x] Kernel timers (a deferred call after a delay)
- [x] AHCI: a timeout for every command; port reset after a failed or hung
      command (tested with a QEMU blkdebug disk that fails one sector)
- [x] Layered devices (filter drivers attached on top of a device); disk
      statistics filter
- [x] Programs report write errors on standard output at exit (echo > /dev/full)
- [x] PS/2 keyboard driver (interrupt driven, US layout, escape sequences for arrows)
- [x] Keyboard layouts us/uk/de/fr (keymap= option), AltGr, lock lights, Num Lock keypad
- [x] Dead keys for de/fr accents; Latin-1 and the euro sign in the framebuffer
      font, UTF-8 and escape sequences in the framebuffer console
- [x] USB keyboards (HID boot protocol on the xHCI driver)
- [x] USB keyboards: key repeat (a timer, the kernel's repeat settings), lock
      lights (SET_REPORT output reports, the "UsbLights" thread)
- [x] Sound: audio framework (/dev/audio, periods ring, formats, volume, drain),
      Intel HD Audio driver, libaudio, tone, play and mixer
- [x] Sound: streams mixed in the kernel (any number of programs), per-stream and
      master volume, 8-32 bit integer and float samples, 1-8 channels, 8-192 kHz
- [x] Sound: voice engine in libaudio (source, submix and mastering voices, buffer
      loops and callbacks, pitch, matrices, filters, sends, operation sets,
      effect chains, offline rendering)
- [x] Sound: built-in effects (reverb, echo, equalizer, volume meter, limiter) and
      3D audio (panning, distance curves, cones, Doppler)
- [x] Sound: AC'97 output (polled)
- [x] Sound: recording (HD Audio input, capture streams in any format, monitor
      inputs for what is played)
- [x] Sound: USB audio output (audio class 1.0, xHCI isochronous transfers)
- [x] Sound: HDMI audio on the Raspberry Pi 5 (untested on the board; see
      the Raspberry Pi section), outputs without a hardware volume (the
      mixer scales)
- [x] ACPI AML interpreter (namespace, methods, fields over memory, I/O and PCI
      configuration space), PCI interrupt routing from _PRT, shared level
      triggered lines; AC'97 on its line
- [x] AML hardening: field and buffer field bounds, 128 KiB stack budget, reference,
      package and field nesting limits, calls on the loop budget, table length caps,
      malformed-table host test (AmlTest --malformed); PCI decoding left off for a BAR
      that found no window
- [x] ACPI events: SCI, power and sleep buttons (fixed and control method), GPEs
      with their _Lxx/_Exx methods, Notify; S5 power off; reset; orderly
      shutdown (poweroff, reboot, halt)
- [x] Suspend to RAM (S3): processors frozen and restarted through the start-up
      trampoline, interrupt controllers, PCI configuration and MSI-X restored,
      every driver brought back (AHCI, NVMe, virtio, xHCI and its USB devices,
      HD Audio, AC'97, serial, PS/2, display)
- [x] Wake sources beyond the power button (RTC alarm, USB, network: _PRW,
      _DSW/_PSW, PME; calls 228-230, suspend -t, powerstat --wake); MTRRs
      on secondary processors after waking (and at start)
- [x] ACPI thermal zones (_TMP, _PSV, _CRT, _TZP: passive throttling by
      clock modulation, clean shutdown at critical) and batteries (_BIF,
      _BIX, _BST), CallListThermalZones, CallListBatteries, powerstat
- [x] More from the ACPI namespace: embedded controller regions (batteries
      and zones whose methods read them; ECDT, _REG, queries), active
      cooling (_ACx/_ALx, fans; CallListCoolingDevices), thermal
      notifications (Notify 0x80/0x81/0x82), processor hotplug (bringing a
      plugged processor online)
- [ ] Processor hot removal (ACPI eject); QEMU test of interrupts to an
      x2APIC id above 255 (needs a guest with that many processors)
- [ ] Wake from USB and network on real hardware (QEMU's xHCI and e1000
      never wake the machine; only the host test checks the arming)
- [x] Laptop touchpads on I2C (docs/architecture/touchpad.md): ACPI GpioInt and
      I2cSerialBus resources and _DSM, the AMD GPIO controller (AMDI0030),
      DesignWare I2C masters (AMDI0010/AMD0010), HID over I2C (PNP0C50),
      precision touchpads (parallel and hybrid reports, input mode, surface and
      button switches) as touch frames; the display server's gesture engine
      (taps, tap-and-drag, drag lock, clickpad clicks, acceleration, two-finger,
      edge and kinetic scrolling, pinch, three- and four-finger swipes, palms,
      typing, off with a mouse) and the Control Panel's Touchpad page
- [ ] Touchpads: try on the Framework Laptop 16 (boot log: [gpio], [i2c],
      [i2c-hid], [touchpad]); its report descriptor into tools/TouchpadTest
- [ ] Touchpads: pixel-smooth scrolling (a wheel event with fractions of a step
      and controls that scroll by pixels); today the engine's 1/120 steps are
      gathered into whole wheel steps
- [ ] Touchpads: precision touchpads on USB (the same digitizer parsing over
      Drivers.UsbHid; today a USB touchpad is a mouse)
- [ ] Touchpads: pressure pads (Pad Type 1) and force clicks; thumb detection
      in the click area; a pointer-speed curve tuned on real hardware
- [ ] I2C: bus recovery (nine clocks on SCL when SDA is held low; the AMD
      controller's SDA stuck recovery), ten-bit addresses, I2C on other chipsets
      (Intel LPSS DesignWare at its own clocks, the Raspberry Pi's)
- [ ] GPIO: wake from a GPIO (the pins' wake bits), GpioIo for other drivers,
      Intel GPIO controllers; GPIO interrupts for other devices (lid, buttons)
- [ ] HID over I2C: suspend and resume (SET_POWER sleep, re-initialise after S3),
      touch screens and pens (digitizer application collections other than Touch
      Pad), keyboards on I2C
- [x] Interactive kernel debug console (kernel option kshell: ls, cat, volumes, disks,
      ps, mem, cache, uptime)
- [x] Shadow buffer for the framebuffer console so scrolling never reads
      video memory

## Storage

- [x] Block device layer and partition devices
- [x] GPT and MBR partition tables (with logical partitions)
- [x] AHCI SATA driver (interrupts by MSI, timeouts and port recovery)
- [x] AHCI: all command slots, NCQ, direct DMA into the request's pages
- [x] ATAPI (optical drives) on AHCI: read-only disks of the medium's block size
- [x] NVMe driver (admin and one I/O queue pair, MSI-X/MSI, PRP lists, namespaces)
- [x] virtio-blk driver (virtio 1.0 PCI, MSI-X, flushes)
- [x] xHCI (enumeration at start, control and bulk transfers, MSI-X/MSI) and USB mass
      storage (Bulk-Only Transport, SCSI)
- [ ] Full USB 1.x-3.x support:
  - [ ] A USB core independent of the host controller (devices, configurations,
        interfaces, endpoints, transfers; class drivers registered there, not
        with the xHCI driver)
  - [x] Hubs: USB 2 hubs (transaction translators for low and full speed
        devices behind them) and USB 3 hubs, nested to the five tiers allowed
        (Drivers.UsbHubs; QEMU only has full speed hubs: TTs, MTT and
        SET_HUB_DEPTH are tried on real hardware only)
  - [x] Hot plugging and removal (port status change events), on root ports and
        hubs; class drivers told when their device goes; a hub taken away with
        what is behind it
  - [ ] Hubs: SuperSpeedPlus devices behind USB 3.1/3.2 hubs (the port's extended
        status, the hub's SuperSpeedPlus capability), suspending idle ports,
        USB 3 link power management (U1/U2 timeouts), a hub's own over-current
        acted on (ports powered again)
  - [ ] xHCI on real AMD laptops (Framework Laptop 16: 1022:15B9/15BA/15C0/15C1):
        firmware handoff with SMIs off, port power, USB 3 link training waits,
        warm reset and per-protocol port ranges are in; checked against Linux:
        every device reset before setup (hot reset on USB 3), five resets and
        four setup attempts (descriptor first for USB 2, as Windows), debounce,
        endpoint contexts from the companion descriptor, soft retry, halted
        interrupt pipes recovered, replug while busy, dead controllers; still to
        try on the machine and fix what it shows (the boot screen's storage
        summary and the setup failure lines)
  - [ ] xHCI: CLEAR_TT_BUFFER to a hub after a control or bulk endpoint of a
        low or full speed device behind its TT halted (Linux's
        xhci_clear_hub_tt_buffer); power-cycling a root port halfway through
        the setup attempts on controllers with port power switches; Reset
        Device after a port reset of a set-up device (bulk streams for UAS:
        done)
  - [ ] USB4 host routers (AMD 1022:1668/1669, Intel Thunderbolt 4): a
        connection manager (router discovery over the host interface's rings,
        lane bonding, USB 3 / PCIe / DisplayPort tunnels through USB4 hubs and
        docks). Without one a USB 3 device on a USB-C port still works in plain
        USB 3.2 mode (the port's mux, set by the PD controller and EC, takes the
        xHCI's USB 3 lanes), but nothing behind a USB4 dock or hub tunnels
  - [ ] More than one interrupter/event ring segment on xHCI (IMOD is 40 us)
  - [x] Composite devices: a class driver per interface, several per device
        (Drivers.UsbInterfaces; interrupt IN endpoints on several interfaces;
        a driver may claim more interfaces of its function: audio)
  - [ ] Interface association descriptors (IAD) for binding a function's
        interfaces, instead of each driver claiming its own
  - [ ] EHCI (USB 2.0) host controllers, with their companion controllers
  - [ ] UHCI and OHCI (USB 1.x) host controllers
  - [ ] Interrupt, bulk, control and isochronous transfers on every controller
  - [x] USB Attached SCSI (UAS) for USB 3 disks, with xHCI bulk streams
        (driver uas; one command in flight, as the block class sends them)
  - [ ] USB storage: logical units past 0 (GET MAX LUN; card readers with
        several slots), subclasses other than SCSI (02h, 05h SFF-8070i), an
        unusual-devices quirk table (Linux's unusual_devs.h behaviour)
  - [x] USB HID: consumer control and system control reports (volume, brightness,
        media keys, sleep; the Framework keyboard's airplane mode key, Generic
        Desktop C6h) as key events (Drivers.HidControlReports,
        Drivers.UsbControlKeys; docs/architecture/laptop-platform.md)
  - [ ] USB HID: a raw HID device node (hidraw: the Framework modules' VIA and
        console interfaces, fingerprint and expansion card firmware tools); the
        keyboard modules' backlight through QMK VIA's raw HID (interface 1,
        usage page FF60h: id_custom_set_value for the RGB matrix / backlight
        brightness), then the brightness keys' Fn+Space counterpart on the
        desktop
  - [ ] USB core: a configuration chosen as Linux's usb_choose_configuration
        (the first one whose first interface is not vendor specific, within
        the port's power budget) instead of always the first; BOS and string
        descriptors read; a quirks table (Linux's drivers/usb/core/quirks.c);
        root port devices retried like hub port ones (reset and enumerate up
        to three times)
  - [ ] Framework Laptop 16 keyboard and numpad modules (QMK, 32AC:0012/0014
        behind a Genesys 05E3:0610 hub): check on the machine that they get the
        hid driver (the first test showed every interface without one; slots
        now reused, connections debounced, hub slot fields by Configure
        Endpoint) and type
- [x] Block cache: write-back with flush and a background writer, a lock per line
      (no lock held across I/O, devices work in parallel), read-ahead
- [x] Block cache sized from RAM (blockcache=, blockcachemin=, blockcacheshare=): grows
      on misses while memory is plentiful, gives lines back under memory pressure;
      dirty list, page lookup for file mappings (PinCachedPage)
- [x] Memory pressure: low and critical watermarks in the page allocator, shrinkers
      (block cache, heap check quarantine), the MemoryPressure thread; the kernel heap
      reclaims before failing
- [x] Discard: NVMe Dataset Management, AHCI TRIM, virtio-blk DISCARD, the RAM disk
      frees pages; ext/FAT/exFAT discard what they free (batched, after the metadata is
      durable, ext after its commit; discard=off); fstrim (CallTrimVolume)
- [x] Hostile or faulty devices fail only themselves (driver audit): HID report
      offsets in 64 bits, reports over 1 KiB refused (report descriptors up to 4 KiB), key arrays cut at 256; endpoint
      0, reserved bits and repeated endpoints refused; xHCI gives up timed out
      transfers (Stop Endpoint, Set TR Dequeue Pointer, else the slot disabled),
      recovers halted bulk endpoints, aborts timed out commands, frees the slot and
      memory of failed enumerations, takes away devices that do not resume; USB storage
      Bulk-Only reset recovery; NVMe matches completion identifiers and resets the
      controller on a timeout; AHCI port recovery in a thread; ACPI table lengths
      checked; usb-descriptor-test (crafted and fuzzed descriptors on guarded
      pages), nvme-queue-test, acpi-table-test
- [ ] USB class probes run in the port watcher thread with its port lock held: a
      slow probe (a disk getting ready) delays unplug handling and suspend (bounded
      now: a probe stops at the first timeout); bind in a thread of the device's own,
      with removal racing the probe handled
- [ ] A coretest that unplugs and replugs a USB disk mid-transfer through QEMU's
      monitor (test-qemu.sh has no monitor socket yet); a fault-injecting xHCI or
      NVMe model for the timeout paths
- [ ] Discard on USB disks (SCSI UNMAP) and SD cards (ERASE); a nodiscard mount option
      once mount options exist; shrinking the image section cache under pressure

## Network cards

- [x] Intel e1000/e1000e (8254x, 8257x, I217/I218/I219): legacy descriptor rings,
      MSI or line interrupts, link changes, statistics, suspend to RAM
- [x] Realtek RTL8139
- [x] Realtek RTL8168/8111 and RTL8125/8126 (untested: QEMU has no model), with the
      RTL8125/8126 PHY firmware patches from /lib/firmware
- [ ] I217/I218/I219 quirks: PHY ultra low power exit and LANPHYPC toggle, the I219
      descriptor ring flush before a reset, K1/EEE workarounds, reading the flash NVM
- [ ] RTL8168 per-version PHY tuning and firmware patches; RTL8125/8126 PHY tuning
      tables and EPHY values; RTL8169 (PCI)
- [ ] Multicast filter lists (cards accept every multicast now), checksum and
      segmentation offload, several queues, MSI-X on the 82574L, jumbo frames
- [ ] Network cards plugged in while the system runs (USB, Thunderbolt)

## Wireless

- [x] The kernel's 802.11 layer (kernel/wireless): adapter interface, wlanN network
      adapters, data framing (SNAP, A-MSDU), BSS table and choice, open system and
      SAE carried for the service, (re)association, deauth/disassoc (PMF aware),
      SA query answers, beacon loss, roaming on signal and beacon loss, scans by NVM
      and regulatory rules with 6 GHz neighbours, events and system calls 319/320
- [x] Regulatory rules from wireless-regdb compiled into a table (user's country,
      access point's, world)
- [x] libwireless: RSN keys, EAPOL-Key frames, 4-way and group handshakes (station
      and access point), SAE group 19 (H2E and hunting and pecking), OWE; PBKDF2,
      AES key wrap and AES-CMAC in libcryptography
- [x] The wireless service: WPA2-Personal, WPA3-Personal, transition, OWE, open,
      hidden networks, stored networks (root only) with priority and autoconnect,
      PMKSA caching for SAE, retries, wrong password detection, Security channel
- [x] The simulated radio (simradio) and wifisim; scripts/test-wireless.py
- [x] wifi command; Control Panel Wi-Fi tab; taskbar Wi-Fi icon and popup
- [x] Intel AX210/AX211 driver (see "Intel Wi-Fi" in docs/Architecture.md); untested
      on hardware
- [ ] First boots on the laptop (8086:51F0) and the AX210 machine: fix what the logs
      show (docs/Architecture.md, "Wi-Fi on real hardware")
- [x] WPA2/WPA3-Enterprise: EAP (PEAP-MSCHAPv2, EAP-TTLS/PAP and /MSCHAPv2, EAP-TLS
      over libtls, which gained a TLS 1.2 server, client certificates and the exporter),
      the 802.1X exchange, certificates in the profile, AKM 1/5/12; wifisim's integrated
      EAP server; Control Panel and taskbar ask for identity and password
- [ ] EAP over TLS 1.3 (RFC 9190, 9427), PEAP crypto binding, EAP-FAST/TEAP
- [x] SAE groups 20/21 and SAE-EXT-KEY (AKM 24, longer PMKs and EAPOL MICs),
      anti-clogging tokens (station and wifisim), rejected groups
- [ ] SAE-PK
- [x] Fast transition (802.11r) over the air: FT key hierarchy, FT-PSK, FT-SAE,
      FT-802.1X, roaming with FT authentication and reassociation (wifisim mobility domain)
- [ ] FT over the DS (action frames), FT with SAE-EXT-KEY and the SHA-384 FT AKMs
- [x] Beacon protection (BIGTK, beacon MME checks)
- [x] Constant-time big number arithmetic for SAE (Crypto.SecretCurves); software
      replay (PN) checks, BIP verification (BIP-CMAC-128/256, BIP-GMAC-128/256) and
      BIP signing where the hardware does not (capability flags)
- [x] Several Wi-Fi adapters in the taskbar and Control Panel; country from the
      firmware's location-aware regulatory (MCC, WirelessRegulatoryHint) shown with its
      source; simradio=N radios on one medium
- [x] Access point mode (hotspot): kernel AP (beacons, probes, auth, association,
      stations, data path), the service's WPA2/WPA3 AP side and DHCP server, wifi
      hotspot, Control Panel switch
- [ ] Hotspot: power-save buffering, HT/VHT/HE operation, WPA2/WPA3 transition and 802.1X hotspots
- [x] Mesh (802.11s): mesh beacons, open Mesh Peering Management, mesh data frames to
      peers, group frames forwarded with TTL and duplicate detection, wifi mesh
- [ ] Mesh: AMPE/SAE (secure mesh), HWMP path selection (multi-hop unicast), power save
- [ ] Wi-Fi Direct (P2P): device discovery (P2P IE, listen/search), GO negotiation,
      invitation, WPS provisioning (M1-M8, PBC/PIN), GO on access point mode
- [x] Hotspot shares the default route's connection (WirelessService.Sharing through
      Sys.ConnectionSharing: forwarding, NAT, the network service's DNS forwarder; the
      hotspot's DHCP offers name its address as router and DNS server)
- [x] Intel: ACPI power tables (SAR, GEO, PPAG, TAS, _DSM/LARI), LAR regulatory to the
      layer, block-ack (RX BA sessions, reorder buffer), iwlwifi's 6 GHz scan, the
      pre-MLD firmware path (API 59-74), Wake-on-WLAN, scans waiting for the NVM,
      encoders checked against iwlwifi's layouts on the host
- [ ] Intel: multiple receive queues (RSS) once interrupts are spread over processors;
      HE on the pre-MLD path; connection kept across Wake-on-WLAN (GTK rekey offload,
      ARP/NS offload); UEFI platform tables
- [x] Realtek rtw89 and MediaTek mt76 first stage: recognition, RTL8852BE power-on and efuse,
      MT7921-family ownership and chip id, firmware files and the rtw89 register tables
      from the firmware elements, host tested
- [x] Realtek rtw89 to the PHY tables on the RTL8852BE/AE (untested on hardware): DLE/HFC
      quotas, PCIe rings and interrupts, H2C firmware download, MAC/TRX init, H2C/C2H
      channel, BB/RF/NCTL tables from the firmware file, RTL8852AE power sequence; stages
      logged, rtw89.stage=N; descriptors host tested against rtw89's headers
- [x] Realtek rtw89 RTL8852BE registers wlan (untested on hardware): channel set-up
      (set_channel mac/bb/rf, gain tables, RSSI from PPDU status), TX power from the firmware
      file's elements, BT grant to WLAN, RFK (rtw8852b_rfk.c), station role and address CAM,
      firmware scans, join (CMAC table, RA), data path with security CAM keys; host tested
      (TX power words, H2C encoders, rate masks)
- [ ] Realtek rtw89: protected management frames under MFP (no hardware mgmt encryption: needs
      software CCMP), DIG/CFO/EDCCA, TX power domain from the user's country (efuse's used), A-MPDU
      TX, LPS power save, secure-boot (MSS) key choice; RTL8852AE channel set-up/TX power/RFK;
      RTL8852CE (power-on functions, AXI DMA, v1 rings/WD), RTL8922AE; AP mode
- [x] MediaTek mt76 (MT7921/MT7922): WFDMA rings, MCU channel, patch and RAM download,
      NIC capabilities, MAC init, hw scan, join with ROC, BSS/STA records (HT/VHT), keys,
      power save, data path (TXD/TXP tokens, RXD with the CCMP header rebuilt),
      mt7921.stage bisecting; host tested against mt76's layouts (untested on hardware)
- [x] MediaTek mt76 (MT7921/MT7922): HE records and capabilities, CLC and rate power tables
      with the country in force, receive block-ack with mt76's reorder buffer, runtime
      power management, suspend and Wake-on-WLAN, AP/P2P through the driver extensions
      (beacon offload); diagnostics for the event rings and the join's ROC around SAE;
      MT7925 address map and probe; host tested (untested on hardware)
- [ ] MediaTek mt76: transmit block-ack sessions, hardware A-MSDU de-aggregation and header
      translation, ACPI SAR and SET_REGD_CH, GTK rekey/ARP offload for WoWLAN, HE and
      U-APSD for the AP, GO notice of absence; MT7925 WFDMA layout, connac3 commands
      (mt7925/mcu.c) and TXD/RXD
- [x] Intel AX210: access point and P2P (GO, client, remain-on-channel) on the MLD
      interface through TWirelessDriverExtensions; host tested against iwlwifi's layouts
- [ ] Intel AP/P2P: P2P device MAC, GO notice of absence and CTWindow, HE AP, AP on the
      pre-MLD firmware path, client power-save buffering beyond the firmware's own; mesh
- [ ] Mesh in the drivers (no driver offers CapabilityMesh yet)

## File systems

- [x] VFS: volumes, path resolution, symbolic links, open files, directory listing
- [x] FAT12 / FAT16 / FAT32 with long file names (read)
- [x] exFAT (read)
- [x] ext2 / ext3 / ext4 (read): block maps, extents, 64-bit, flex_bg, META_BG, htree
- [x] Write support: FAT family (create, write, truncate, remove, rename, mkdir)
- [x] Write support: exFAT
- [x] Write support: ext2/ext3/ext4 with metadata checksums
- [x] Shared node cache, per-volume locking, open flags (create, exclusive, truncate, append)
- [x] Host side verification of written volumes in `make test`
- [x] ext3/ext4: write through the journal (ordered mode, revoke records, v3
      checksums) and replay it on mount; disk flushes (AHCI FLUSH CACHE EXT)
- [x] ext3/ext4: journals with v1/v2 checksums (replayed and written), fast
      commits (replayed; only full commits written, the area cleared), journals
      on their own device (found by UUID among the block devices, replayed and
      written; read-only when absent)
- [x] ext3/ext4 orphan list: files removed while open, freed at mount after a crash
- [x] ext4: the orphan file feature (orphan slots, orphan_present, replayed at mount;
      the classic list when the file is full or damaged)
- [x] ext4: modify htree indexed directories (add, remove, rename, leaf and index
      splits, a second index level; checked with e2fsck)
- [x] ext4: extent trees of any depth when writing (grow, split, shrink on truncate)
- [x] ext4: allocate from block groups still marked BLOCK_UNINIT (their
      bitmap made first as ext4 makes it; FileSystemImageTest fills ext4
      and ext2 images to NoSpace)
- [x] ext4: case folding (casefold folders, utf8-12.1 with strict mode; folded
      lookups and htree hashes, checked against e2fsprogs; read and written)
- [x] ext4: bigalloc (cluster bitmaps, files' blocks placed in their clusters,
      clusters freed with their last block; checked with e2fsck)
- [x] ext4: quotas (user, group and project use kept in the quota files on every
      allocation and free; hard limits, soft limits with grace times; project
      inheritance)
- [x] ext4: encryption (fscrypt v2: AES-256-XTS contents, AES-256-CTS-CBC names and
      link targets, HKDF-SHA512 per-file keys; keys added and removed by root through
      CallEncryptionRequest, policies on empty folders, the `encryption` command;
      no-key names without the key; new files take the folder's policy)
- [ ] ext4 encryption: the remaining fscrypt options (DIRECT_KEY, IV_INO_LBLK_64/32,
      Adiantum and AES-128-CBC modes, data units smaller than a block, version 1
      policies), encrypted + case-folded folders (SipHash of the plain name), a
      context in an attribute block (128-byte inodes), per-user key claims and
      per-volume key stores as Linux has; open files losing access when the key
      is removed (Linux keeps them working until closed)
- [ ] ext4: fast commit replay on volumes with bigalloc, quotas or encryption
      (they mount read-only when fast commits are pending)
- [x] Hard links (ext), attributes (mode, owner, group, times) on all formats
- [x] Replacing an existing file on rename (one journal transaction on ext3/ext4)
- [x] Delete-on-last-close for files removed while open (FAT and exFAT lose the
      clusters if the system goes down before the close; fsck reclaims them)
- [x] ext4: inline data larger than the inode (the system.data attribute), inline
      folders; moved to blocks when changed
- [x] ext4: metadata checksum verification on read (superblock, group descriptors,
      inodes, bitmaps, extent, directory and attribute blocks)
- [x] ext4: encrypted directories (read and written, with the key; no-key names
      without it). Case-folded directories are done
- [x] exFAT / FAT: verify and use the backup boot sector when the main one is damaged
      (FAT32 copy, exFAT backup region with its checksum; logged, repaired when writable;
      FAT12/16 refused; make file-system-image-test has damaged-main cases)
- [x] Hierarchical mount points (mount a volume at any directory) and a boot volume alias
      (/volumes/system); mount, umount, /etc/fstab read by the service manager
- [x] tmpfs (FileSystem.Memory) on /tmp, pages from the page allocator, size= limit
- [x] Mount namespaces (ProcessNewMountNamespace, MountNewNamespace, unshare -m), bind
      mounts (--bind, --rbind), propagation (shared/slave/private/unbindable), remounting
      ro <-> rw (refused while files are open for writing); mount/umount and /etc/fstab
      options; kernel fstest and mounttest check them
- [x] ext: TFileSystemDriver.PrepareForWriting, so a volume mounted read-only on request can
      be remounted writable (journal and fast commits replayed, checks, orphans settled);
      the image test remounts every kind of image (remount-EXPECTATION)
- [x] Mounts: per-mount ro/noexec/nosuid (mount --bind -o ro, -o remount,bind,ro), mounts
      stacked on a mount's root, lazy unmount (umount -l), move mounts (--move); a mount
      namespace refused to a process with other threads (they would stay in the old one);
      kernel fstest, MountTest and mounttest check them
- [ ] Mounts: moves into or out of shared mounts (propagated as Linux does; refused now)
- [x] Watches across mount points: a subtree watch sees volumes mounted below it (also
      later, and through bind mounts) and gets WatchChangeUnmounted when one goes
- [x] Setting times with nanoseconds (utimensat): per-time now/omit/given, path or handle,
      follow or not; FAT 2 s, exFAT 10 ms, tmpfs and ext whole; touch, cp -p, tar, the file
      manager
- [x] ext nanoseconds kept when stamping (FileSystem.Ext.Times; times past 2038 keep their epoch bits)
- [x] File timestamps beyond modification time; ext4 nanosecond timestamps (access, change,
      birth; CallGetFileTimes, stat, ls --time=)
- [x] Damaged and hostile disks (file system audit): ext, FAT and exFAT refuse, mount
      read-only or report StatusCorrupted instead of overrunning buffers or looping
      (geometry, names, extent headers, orphan list, cluster chains, journal recovery
      limits); host test with crafted and fuzzed images (make file-system-image-test)
- [x] VFS: an open root survives a forced unmount; chmod/chown/utimes checked on the node
      under its volume's lock; exec checks the file it loads; unmount and rename checks
      under the lock; tmpfs files capped
- [x] ext: verify metadata checksums when reading (a damaged inode is only caught where
      its fields are used)
- [x] Discards: a gone volume's batch record leaves the registry and is freed with its
      driver data; an unmount sends what is pending first
- [x] Mount records keep node trails, not text: renaming above a mount point (or a bound
      folder) is followed, and listings show the current path
- [x] NTFS 3.1 (FileSystem.Ntfs): read (attribute lists, sparse and LZNT1 streams,
      $UpCase-collated indexes, DOS names hidden, reparse points as links, EFS refused)
      and write (create, write, extend, truncate, rename, remove; MFT and cluster
      allocation, index splits; only volumes Windows left clean, $LogFile reset)
- [x] Formats read-only by default (FileSystem.WritePolicy): NTFS written only with
      fswrite=ntfs or FileSystems/NTFS/AllowWrite; explicit rw refused otherwise;
      mount --allow-write/--deny-write
- [ ] NTFS: named data streams ($DATA with a name) are read by nothing; the VFS has no
      way to name them yet (Windows "file:stream", Linux ntfs-3g "file:stream" or xattrs)
- [ ] NTFS: hidden and system attributes are not shown (the VFS has no such flags); the
      file manager could use them to hide files as Windows does
- [ ] NTFS writing: compressed and sparse streams, streams spread over several extents or
      records (attribute lists made or extended), so files in fragmented volumes or
      with many runs can be written (StatusUnsupported now)
- [ ] NTFS writing: symbolic links (reparse points, indexed in $Extend\$Reparse) and hard
      links (another $FILE_NAME), creating and removing them
- [ ] NTFS writing: security ids from $Secure for new files (now the volume's default id,
      or a resident "everyone" descriptor), $ObjId and $Quota kept up to date, the
      USN journal ($Extend\$UsnJrnl) stamped as changed
- [ ] NTFS: use $MFTMirr when $MFT's first records are damaged (now: read-only, or not
      mounted), and replay $LogFile instead of refusing to write after an unclean stop
- [ ] NTFS: WOF-compressed (XPRESS, LZX) and deduplicated files read (NodeKindOther now)
- [ ] Write policy: a switch in the Control Panel or the file manager's volume properties
      for FileSystems/NAME/AllowWrite (now the settings command or mount --allow-write)
- [x] HFS+ and HFSX (FileSystem.HfsPlus): read (catalog, extents overflow and attributes
      B-trees, decomposed and case-folded names, hard links, symbolic links, owners,
      decmpfs zlib/LZVN/LZFSE/stored, HFS-wrapped volumes) and write when allowed
      (fswrite=hfsplus: create, write, resize, rename, remove, hard links, attributes;
      B-tree splits, allocation bitmap, extents overflow, journal transactions)
- [ ] HFS+: resource forks and extended attributes are read only for decmpfs; the VFS
      has no way to name them (macOS "file/..namedfork/rsrc", xattrs)
- [ ] HFS+ writing: compressed (decmpfs) files are not written (StatusUnsupported); a
      write could decompress them first, as macOS does
- [ ] HFS+ writing: a B-tree that outgrows its header node's map (a few thousand nodes)
      needs map nodes, not made yet (the tree stops growing there)
- [ ] HFS+ writing: removing a directory hard link (Time Machine backups) is refused
      (StatusUnsupported); catalog ids are not reused after 2^32 - 1 (the volume's
      kHFSCatalogNodeIDsReused bit), external journals and HFS-wrapped volumes stay
      read-only
- [x] APFS (FileSystem.Apfs): read-only: newest checkpoint, object maps, one volume per
      device (data volume first, FileVault volumes passed over), hashed and plain names,
      sparse, cloned and compressed files, links, sealed volumes' extents
- [ ] APFS writing (refused now: the driver has no write routines, so writable mounts and
      remounts are refused even with fswrite=apfs): copy-on-write B-tree nodes and
      object map entries per transaction, the space manager (chunk bitmaps, free queues,
      internal pool), new checkpoints (descriptor and data areas, ephemeral objects),
      the reaper, extent reference counts for clones, keeping snapshots' blocks
- [ ] APFS: show the container's other volumes (now only the one chosen is mounted;
      the others are logged), and snapshots (read-only views by name)
- [ ] APFS: unlock FileVault volumes (keybags, the volume key unwrapped with the user's
      password, AES-XTS per block), and software-encrypted extents (crypto ids)
- [ ] APFS: checkpoint descriptor areas kept as B-trees (nx_xp_desc_blocks top bit),
      Fusion containers (two devices), extended attributes and resource forks named
      through the VFS
- [x] Stress test (make fs-stress-test, fsstress): every writable format under threads and
      processes on AHCI, virtio-blk and NVMe, the limits, remount, reboot and a hard crash
      on ext4, host fsck afterwards
- [ ] Names longer than 255 bytes of UTF-8: FAT, exFAT and NTFS allow 255 UTF-16 units (up
      to 765 bytes), but the VFS takes at most 255 bytes and TAbiDirectoryEntry.Name holds
      256, so such a name written by another system is listed cut short (maybe in the
      middle of a character) and cannot be opened by it; needs a longer directory entry in
      the ABI (a new call, or a length and a second buffer)
- [x] ext journals: every driver call committed its own transaction (two device flushes,
      about 25 ms a file created or removed under fsstress); now group commit as jbd2 does:
      one running transaction for many calls, committed after the commit interval
      (`commit=`, 5 s; the cache writer's round on idle volumes), near its size limit, on
      fsync/fdatasync of a file it holds, and on sync, unmount, remount read-only, shutdown
      and suspend, with two flushes a commit; blocks it frees are not used again before it
      commits
- [ ] ext2: metadata is written in place as each call makes it (no journal to gather it);
      check whether fsstress on ext2 is still bound by it
- [ ] FAT and exFAT: making a name still reads the whole folder (a free run of records,
      the short names for a clash; exFAT one 32-byte entry per cache access), so filling a
      folder is quadratic; keep a free-record hint and a folder's names in memory. A cluster
      taken for a file is zeroed and then written (twice the writes)
- [ ] Block cache: one lock for every device; under fsstress on four FAT-family volumes at
      once its mutex and the thread switches around it were among the hottest kernel code
      while half the processors sat idle - measure, then per-device or hashed locks
- [ ] NTFS writing: $MFT cannot grow past what its one record's run list holds, so a 256 MiB
      volume refused new files after about 1850 (no space, cleanly), and a fill file in a
      fragmented volume ends early (see "streams spread over several records")
- [ ] fsstress: a crash run on the other journaled or ordered formats once they have one
      (NTFS's $LogFile), and on FAT/exFAT for what fsck repairs; power loss inside QEMU
      (killing it leaves the host's page cache with everything written: the disk's own
      cache is not dropped)

## User mode

- [x] Ring 3 transition and system call entry (`syscall`, return with `iretq`)
- [x] System call table and argument validation
- [x] ELF loader for position independent programs and shared libraries
      (DT_NEEDED, eager binding, run time LoadLibrary / FindSymbol)
- [x] First user mode program (`init=`; by default the service manager)
- [x] Pipes, console, /dev/null, handle duplication
- [x] User runtime and startup code; libsystem.so; libcoreutils.so
- [x] Shell: pipes, redirections, && ||, if/while/until/for, variables,
      $( ), $(( )), globbing, quoting, scripts, builtins
- [x] Core utilities: all of GNU coreutils (104 commands) except chcon and runcon
- [x] libcryptography: MD5, SHA-1/2, BLAKE2b, HMAC, CRCs, AES, ChaCha20, random
- [x] libcryptography for TLS: Poly1305, ChaCha20-Poly1305, AES-GCM (AES-NI,
      constant-time GHASH), HKDF, X25519, big numbers, RSA PKCS #1 / PSS and
      ECDSA P-256 / P-384 signature checks
- [x] Regular expressions (POSIX BRE and ERE) in libcoreutils
- [x] libjson: strict RFC 8259 parser with options (JSONC, NaN, duplicate
      keys, newline-delimited), limits, a resumable non-recursive scanner, a
      document model with JSON Pointer access, pull reader and push parser;
      jsonformat; make json-test
- [x] libxml (Xml.*, in the spirit of libxml2): XML 1.0 and namespaces,
      validating on request, pull reader, SAX and DOM over one push core,
      encodings, entity limits, a streaming writer, Canonical XML and
      Exclusive C14N, XPath 1.0; xmltool; make xml-test
- [x] Named pipes in the file systems (mkfifo, mknod; ext only)
- [x] Scheduling priorities for programs (nice, renice), load averages (uptime)
- [x] Allocated block counts in file information (du, ls -s, stat %b)
- [x] su and passwd (salted SHA-256 hashes in /etc/shadow), user "user"
- [x] login, and initializing supplementary groups (from /etc/group) for every
      program started as a user (login, the session manager, services)
- [x] `coretest`: user mode tests run by `make test`
- [ ] Lazy binding (PLT resolution on first call) and symbol versioning;
      binding stays eager, which is simpler and costs little with few libraries
- [x] Thread local storage (PT_TLS, static model) and FPC threadvars in user mode
- [x] Unit initialization and finalization sections; DT_INIT / DT_INIT_ARRAY /
      DT_FINI_ARRAY run in dependency order by the user runtime
- [x] The Free Pascal runtime library for user programs (System, SysUtils,
      Classes, StrUtils, DateUtils, Math, Variants, fgl, Contnrs, SyncObjs, ...;
      threads, Unicode string manager with the root collation); one heap
- [x] Kernel calls the runtime needed: volume information by path, setting
      attributes by handle, thread priorities, suspending, resuming and
      ending other threads
- [x] Hang watch (hangdump=SECONDS): dumps every user thread when no
      process starts or ends for that long
- [ ] TThread.Suspend from another thread (the kernel supports it; Classes
      still uses the Unix TThread, which refuses)
- [x] Time zones: a database of zones with their daylight saving rules, the
      system's zone, local times everywhere, TZ= per program
- [x] Processor exceptions passed to the program (exception record on the
      user stack, runtime dispatcher); catchable EAccessViolation,
      EDivByZero, EZeroDivide, ...; x87 and SIMD exceptions enabled
- [x] Continuing after an exception at a changed context (CallContinue, like
      NtContinue); exception filters (Sys.Exceptions)
- [x] Stack overflow as a catchable exception (a reserve at the bottom of each
      stack, armed again once the stack is clear)
- [x] A system call whose buffer lies in the stack's reserve completes, and the
      stack overflow is raised as it returns
- [x] Frames larger than the stack reserve: a stack access below the stack is
      taken for a stack overflow (record at the top of the opened reserve)
- [x] A 256 MiB guard below every stack, so a huge frame never reaches other
      memory (frames beyond that would need compiler emitted stack probes)
- [ ] Synchronized buffered output (Sys.Streams) for multi-threaded programs
- [x] Shell line editing (cursor keys, Ctrl-A/E/K/U/W), history file, Tab completion
- [x] Shell: case, functions (local, return), here documents, ${...} forms,
      eval, exec, command, type, wait, arithmetic assignment
- [x] Ctrl-C for loops made only of builtins (pending-interrupt console request)
- [x] Line editor: lines longer than the screen scroll sideways
- [x] Job control: stopping and continuing processes (kill -STOP/-CONT), Ctrl-Z,
      background readers of the console stop; shell jobs, fg, bg, wait, $!, kill %N
- [ ] Shell: background compound commands ("( ... ) &", "while ...; done &") still
      run in the foreground; job text is rebuilt from the expanded words
- [ ] Line editor: characters beyond ASCII (UTF-8) count as one column
- [x] More programs outside coreutils: grep (egrep, fgrep), find, xargs, sed, diff, less (more)
- [x] ps, pgrep, pkill
- [x] Interrupt driven console input (keyboard and serial)

## Logging

- [x] Records (Sys.LogRecords) and a writer in libsystem that never waits
      (Sys.Logging; records left wait in a thread until the service runs);
      the kernel log keeps each line's origin; liblogging's journals
      (segments with indexes, rotated by size and age, torn frames
      skipped), filters and export; make logging-test
- [x] logservice: the System, Security, Application and Setup channels and
      registered sources in /var/log/journal, who wrote a record the
      kernel's word, readers by user and the logreaders group; services'
      output carried by the service manager; the `log` command (show,
      follow, export, channels); logtest; make logging-reboot-test
- [x] Security and Setup records: log-ons and refusals (login, su, the
      session manager, sshd, the screen lock, the system settings service),
      pkg's installs, upgrades and removals
- [x] Log Viewer: channels and custom views, a virtual list of records,
      details, filters, live updates, export as text, JSON or CSV, clearing
      and limits for administrators
- [ ] A service's child processes' output attributed to the child (it has
      the service's identity; the desktop's lines are the session manager's)
- [ ] The kernel's own access refusals audited in Security; a panic taken
      into the log (it reaches only the next boot's boot-N.log); kernel
      lines with a severity of their own (guessed from their words now)
- [ ] Journals signed or sealed; forwarding records to another machine
- [ ] Try the volatile fallback (/tmp/.log-journal) and logging on arm64

## Graphical user interface

A desktop in the spirit of Windows 2000 (an original look, not a copy),
built in this order; each step unblocks the next.

DPI aware throughout: drawing is in device pixels, but sizes the user sees
are not. Fonts are sized in points; window sizes, metrics and layout are in
logical units (1/96 inch) that the display's scale turns into pixels;
icons and cursors come in several sizes; absolute pointer positions are
normalized (0-65535), not pixels.

### 1. Pointing devices and input events
- [x] PS/2 mouse (8042 second port, IntelliMouse wheel)
- [x] USB HID mouse and USB tablet (report descriptor parsed; absolute
      coordinates: QEMU's usb-tablet, for testing)
- [x] USB keyboard and mouse receivers (composite HID: a boot keyboard interface
      and a mouse interface with report ids; reports routed by id; report
      protocol keyboards, key arrays and bitmaps, turned into boot reports)
- [ ] USB consumer and system control reports (volume, play, sleep keys of
      receivers and keyboards: parsed but ignored)
- [x] Input event device (/dev/events): timestamped key and pointer events
      (press/release, key code, character, relative motion, absolute position
      normalized to 0-65535, buttons, wheel)
- [x] The text console keeps the keyboards until a program takes them
- [x] Mouse settings: acceleration, sensitivity and left-handed buttons (in the
      display server, step 4)
- [x] The horizontal wheel: IntelliMouse Explorer (id 4) tilts and USB AC Pan
      as sideways steps (InputWheelHorizontal), up to controls' OnWheel

### 2. Drawing and fonts
- [x] Display device (/dev/display): framebuffer information, mapping the
      framebuffer into a process, taking the screen from the text console and
      giving it back
- [x] Display DPI: from EDID (physical size) where it can be read, else a
      configured value, else 96; a scale factor (1.0, 1.25, 1.5, 2.0...)
- [x] Mapping device memory into user processes (write-combining)
- [x] Display modes: changing the resolution (Bochs DISPI, later native
      drivers), EDID's list of modes, and the DPI following the mode
- [x] libdrawing: pixel buffers, rectangles, lines, shapes, blits, clipping
      regions, alpha blending, gradients, 3D bevels
- [x] libfont: bitmap fonts (Terminus PSF, 12 to 32 pixels, regular and bold),
      picked by point size and DPI; text measuring and drawing, UTF-8
- [x] Host-side tests for libdrawing and libfont (pixel-exact)
- [x] Proportional fonts for the interface (bitmap, or TrueType in step 8); kerning
- [x] Anti-aliased lines and shapes; scaling surfaces (for icons at other sizes)

### 3. Kernel infrastructure for a display server
- [x] Shared memory sections (create, map into several processes, handle-based)
- [x] Wait on multiple objects (handles: events, processes, threads, pipes,
      input devices, channels) with a timeout
- [x] Event objects for user mode (create, set, reset, wait)
- [x] Local message channels: request/reply messages that can carry handles
- [x] Waitable timers (in milliseconds)
- [x] Finer timers: one-shot local APIC timer interrupts for the first timer
      or timeout due, timed by the time stamp counter (the 100 Hz tick stays
      for time slices and CPU time)
- [x] Waiting on the console and pipe write ends (room to write) through handles
- [x] Waiting for all of several handles at once

### 4. Display server
- [x] One process owns the screen and input; clients connect through a channel
- [x] Windows: create, destroy, move, resize, show, hide, z-order, focus,
      activation, input routing, capture
- [x] Client surfaces in shared memory; damage tracking; compositing with
      clipping; the mouse cursor
- [x] Window frames: title bar, borders, minimize/maximize/close, move and resize
      by dragging
- [x] System colours and metrics (the theme), metrics in logical units
- [x] Scale per display: logical units to pixels, the cursor at that scale
- [x] Several displays, each with its own scale; moving a window between them
- [x] Pressed and hot looks for the title buttons; double-click on the title bar
- [x] Pointer shapes per window area (resize arrows, text beam), from files
- [x] Copying only what moved when a window is dragged (instead of redrawing)
- [x] What a toolkit's forms need: window flags changed after creation, size
      limits, state events, frame extents, opacity and shapes, the pointer
      moved and described, program-made pointer pictures, registered data
      formats, the primary selection, the window at a point
      (RequestDescribeWindowAt 69)
- [x] Contour's glass title buttons (rounded, glossy, glowing under the
      pointer with fades) and the active title bar a deeper tint of the
      accent; a double click on a top or bottom border stretches a window
      to the work area's height

### 5. Windowing and controls
- [x] libwindowing: connecting, windows, the message loop (paint, keys, mouse,
      resize, close, activate, timers), surfaces and invalidation; windows and
      positions in logical units, told the scale
- [x] Messages between a program's parts: delivered at once or posted to the
      message loop (from any thread), program-defined codes
- [x] Told when the scale changes (a window moved to another display)
- [x] libcontrols base: controls in a tree, docking, painting with clipping,
      pointer capture, focus and Tab order, default and cancel buttons; new
      controls by subclassing, On... events, notifications to the parent
- [x] libcontrols: button, check box, radio button, label, edit box (one line),
      scroll bar, status bar, progress bar, panel, group box
- [x] libcontrols: multi-line edit box, list box, combo box, menu bar and pop-up
      menus, toolbar, tab control, tree view, list view (details)
- [x] List view: icon views, several selected, sorting helpers; tree view lines
- [x] Clipboard for the edit boxes (step 8 has the system clipboard)
- [x] Dialogs: layout, keyboard focus, tab order, default and cancel buttons,
      accelerators; message boxes; layout in logical units, scaled
- [x] Mnemonics (Alt+underlined letter) for menus, buttons and labels; F10 and Alt
      for the menu bar
- [x] Owned windows: a dialog stays above its owner; the owner disabled for real
      (the server refuses to activate it)
- [x] Common dialogs: open and save a file, choose a colour, choose a font
- [x] Layout without hand-computed positions:
  - [x] Anchors (any of left, top, right, bottom: kept at their distance
        from the parent's edges when it resizes; left and right together
        stretch the control)
  - [x] Docking with margins and padding (Align exists: top, bottom, left,
        right, client; add Margin and Padding, and a dock order)
  - [x] AutoSize (a control sized to its content: labels, buttons, check
        boxes; containers to their children) and minimum and maximum sizes
  - [x] FlowLayoutPanel (children in a row or column, wrapping)
  - [x] TableLayoutPanel (rows and columns: fixed, automatic or a share of
        what is left; spanning cells)
  - [x] SplitContainer (two panels with a splitter between them, either
        orientation, minimum sizes, one panel fixed when resizing; builds
        on TSplitter)
  - [x] Panel improvements: scrolling when the content is larger (AutoScroll)
- [ ] More controls:
  - [x] Checked list box (a check box per item, Space toggles, check events)
  - [x] Numeric up/down (an edit box with up and down buttons; minimum,
        maximum, step, decimal places; arrow keys and the wheel)
  - [x] Calendar (a month grid: today, a selected date or range, first day
        of the week, moving by month and year, keyboard navigation)
  - [x] Date and time picker (an edit box with fields for each part, a drop
        down calendar; date, time, or both; formats; uses the time zone)
  - [x] Picture box (shows an image: normal, stretched, zoomed to fit,
        centred; needs libimage from step 8 for files, surfaces before then)
  - [x] Paint box (a control the program draws in OnPaint: no focus, no
        background of its own, repainted when resized; every control has
        OnPaint already, this packages it like the picture box)
  - [x] Tooltip component (a Hint text on any control, shown after the
        pointer rests and hidden when it leaves or a key is pressed; the
        tooltip window exists, the timing is left to each program now)
  - [x] Image list (images of one size, several sizes for DPI, shared by
        list views, tree views, toolbars, tabs and menus)
  - [x] Timer component (OnTimer at an interval, Enabled; over the message
        loop's window timers)
  - [x] Chart control (line, bar, area and pie; axes, legends, scaling;
        Task Manager's graphs could move to it)
- [x] What a toolkit laid over the controls needs (for the LCL, see
      docs/Lazarus.md): own colours and fonts, every pointer event, click
      counts, capture, Tab order, scroll information, canvas controls,
      pixel placement, edit/list/combo/list view/menu/tab/status bar
      additions, owner drawing, variable item heights, upright and
      reversed sliders and progress bars, tabs on any side, MDI
      (Controls.MdiArea), right to left (Controls.BidiText), modeless
      dialogs, font and file dialog choices, ChildRemoved; make
      controls-test
- [x] The caret blinks in every text box and in the window caret
      (Keyboard/CaretBlinkTime, Windowing.CaretSettings)
- [x] Contour's tabs are tab shapes (Controls.TabPainting) that fade under the
      pointer (Controls.Fades, Controls.FadeLevels); menus kept inside the
      display's work area and scrolled when too long (Controls.MenuPlacement);
      a default menu item in bold (IsDefault)
- [ ] The browser's own tab strip (Browser.TabStrip) in Contour's tab shapes
      and fades; a blinking caret in web form fields
- [ ] Accessibility (no accessibility service; the LCL's
      TLazAccessibleObject maps to nothing)

### 6. Desktop shell
- [x] Pseudo-terminals (for terminal windows)
- [x] Taskbar: Start menu, buttons for open windows, clock, notification area
- [x] Desktop: wallpaper, icons
- [x] Terminal window running the shell
- [x] Notepad
- [x] Program folders: graphical programs installed in /app/NAME with a
      program.info (name, description, category, icon, executable,
      keywords, version, hidden) and their own icons; the desktop's icons
      and the Start menu (a submenu per category) built from them; still
      started by name (FindProgramPath falls back to /app)
- [x] Start menu like Windows 7's: pinned and frequent programs, recent
      item lists, All Programs inline, search (programs, Control Panel,
      files), places as links or menus, split power button, context
      menus, dragging to pin, keyboard, Customize, classic style
- [ ] Start menu: descriptions as tooltips, programs installed while the
      desktop runs (it reads /app once), a real file index for the
      search (it walks the home folder), Run as another user, switch
      user and hibernate (the system has neither)
- [x] Taskbar dimensions (Desktop.TaskbarMetrics: large and small buttons,
      "Use small taskbar buttons"); window icons asked for at both sizes
- [x] Desktop background: the drawn design, a picture to fill, fit, stretch,
      tile or centre, a solid colour or a slideshow of a folder
      (Configuration.DesktopBackground, the Control Panel's Desktop
      background page)
- [x] Desktop icons: the user's Desktop folder (watched), the system's icons
      and programs, on a grid or free and kept, sorted, auto arranged, three
      sizes; selection, rubber band, keyboard, renaming in place; the
      desktop's and items' menus (View, Sort by, Paste, Undo/Redo through
      Util.FileUndo, New with a shortcut wizard, Open with, Send to, Run as
      administrator, Properties...); drag and drop to and from it; Files'
      --open, --open-with, --properties and --compress for it
- [ ] Desktop: dragging icons with Auto arrange on reorders them (it does
      nothing now); the Network icon opens a real page (a placeholder);
      graphical elevation (Run as administrator runs su in a terminal)

### 7. Applications and session
- [x] Service manager (the first user process): service definitions in
      /etc/services (program, arguments, user, dependencies, restart policy),
      started in dependency order, restarted when they fail (with a limit),
      their output logged; a `service` command (start, stop, restart, status)
- [x] Boot modes: text (shells on the console) and graphical (the display
      server, then the session); chosen by a kernel option, graphical by default
      once it works; shutdown and reboot stop services in reverse order first
- [x] The graphical session starts by itself: login, then the desktop shell for
      that user; a text console stays available for debugging
- [x] Asking a service to stop before ending it (its session asked to end,
      ended after its stop-timeout); log off and shutdown ask first too
- [x] File manager: folders, icon and list views, copy, move, delete, rename,
      properties
- [x] Controls for a tabbed file manager in libcontrols: a tab strip
      (reordered by dragging, dragged out into a window), a breadcrumb
      address bar (chevron menus, overflow, editing with suggestions), a
      command bar (drop-downs, an overflow menu), a progress dialog (pause,
      cancel, a speed graph; transfer rates checked on the host) and their
      icons
- [x] File manager as a tabbed browser: tabs, breadcrumbs with chevrons and
      completion, search with a query syntax streaming results, a command bar
      and context menus (the classic menu behind "Show more options"), a
      navigation pane (Home, Gallery, pinned folders, Computer with volumes
      and free space, Network, the recycle bin), eight views with groups,
      chooseable columns, thumbnails and check boxes (libcontrols' item view),
      details and preview panes (web pages, pictures, text), Home (pinned,
      favourites, recent) and Gallery pages, the recycle bin with restore
      (Util.Trash), ZIP and tar archives browsed, made and extracted
      (libarchive), undo and redo, batch rename, Open with by program.info
      Extensions/MimeTypes and a default per type, options, properties with
      General, Security and Details pages, view settings per folder
- [ ] File manager: Network places (only a placeholder page), MP3 and other
      sound lengths (only WAV is read), video thumbnails, dragging column
      headers to reorder them, a real share sheet behind Share
- [x] Control Panel: display, mouse, keyboard layout, sound, date and time,
      network, users
- [x] Task Manager: processes, CPU and memory (programs with windows, every
      process with End / End now / Stop / Continue / Priority / Properties,
      processor and memory graphs; processor time timed at every switch,
      per-process and system memory figures, Ctrl+Shift+Escape)
- [x] Control Panel Power page (profile, batteries, the clock driver and
      levels, an administrator's speed range) and Processors page (the
      layout diagram by kind of core, offlining, memory nodes, scheduling
      groups, isolcpus and realtimelimit of the next boots written to the
      boot volume's options.txt or cmdline.txt: Util.BootOptions,
      Util.KernelOptionText); the system settings service's processor and
      scheduler requests (SystemSettings.Processors); make
      system-panels-test, make processors-test (KVM)
- [x] Task Manager scheduling: per-processor graphs grouped by package and
      core (P/E, clock, offline, isolated) for every processor, a processor
      summary; chosen columns (priority class, QoS, policy, priorities,
      affinity, group, processor, times, switches), threads shown, priority
      class, QoS, affinity, real-time policy and group from the menu; a
      Groups tab; libsystempanels (the diagram, affinity, real-time and
      group dialogs, the administrator's requests) shared with the Control
      Panel
- [x] Programs that stop responding: the display server pings each
      program's message loop and marks one that stops answering ("(Not
      responding)" after its titles, a flag in window lists); the task
      manager shows it and ends such a program outright (asked), and offers
      the same for any process still there when its wait after End is over
- [x] The taskbar marking a program that is not responding ("(Not responding)"
      on its task buttons)
- [x] Closing a window of a program that does not respond offers End task / Wait
      (EventShellEndTaskOffered from the display server, Desktop.EndTask)
- [ ] A not responding window's contents faded; the display server opening the task
      manager itself when the desktop is the program that hangs
- [x] Graphical login, locking, log off, shut down and suspend from the desktop
      (the lock enforced by the display server; Super+L, Ctrl+Alt+L, the
      Start menu, after idle minutes and before suspending)
- [x] File change notifications (folders refresh), volume arrival
- [x] Per-user settings store (libconfiguration): typed settings in text
      files, the user's over the system's over defaults, fixed values, safe
      writes under an advisory file lock (new kernel feature); the display
      server, the session manager (mouse), Notepad, the terminal and the
      desktop use it; the `settings` tool
- [x] Settings changed notifications (on top of folder watches): per
      group, the keys that changed (snapshots compared, so a rewrite
      that changes nothing is silent), bursts and safe writes' renames
      coalesced (`Configuration.Watcher`, `Windowing.SettingsChanges`,
      `settings watch`); the display server, session manager, desktop
      (clock format, wallpaper, time zone), terminal (font size,
      colours), Notepad, Control Panel pages and the network service
      apply changes live

### 8. Richer graphics
- [x] libcompression: deflate (inflate: stored, fixed and dynamic blocks,
      streaming, strict checks; deflate at levels 0-9 with hash chains and
      lazy matching), zlib and gzip wrappers (several members), Adler-32 and
      CRC-32; TInflater/TDeflater, stream adapters, one-call functions;
      `gzip`; checked on the host against zlib (`make compression-test`)
- [x] libcompression: preset dictionaries (zlib FDICT and raw, both
      ways), flushing mid-stream (sync and full flush points);
      `zcat`/`gunzip` names for gzip; checked against Python's zlib
- [x] libarchive: zip reading (ZIP64, stored/deflated, CRC checks, UTF-8
      and CP437 names, Unix modes, links, data descriptors; encrypted
      members reported and refused) and writing (deflate or stored,
      ZIP64 when needed or forced), tar/ustar/GNU/pax and tar.gz reading,
      ExtractAll with safe names, folder browsing (`make archive-test`)
- [x] libarchive: tar.zst (streaming, libcompression's Zstandard decoder)
      and tar.xz (the whole-buffer xz decoder, into memory) reading, told by
      content (`make archive-test`)
- [ ] libarchive: tar.xz streaming (the xz decoder works on whole buffers,
      so a .tar.xz is unpacked into memory, at most 512 MiB)
- [ ] libarchive: 7z reading
- [ ] libimage: one image model (pixels, frames with delays, colour
      profile, metadata) and a decoder/encoder per format, chosen by content
      (magic bytes) rather than file name:
  - [x] The model (`TImage`, `TAnimatedImage` with frames, delays, disposal,
        blend and loop count; resolution, orientation, ICC profile,
        metadata), surfaces shared without copying, a frame compositor for
        playing animations, the codec registry, `LoadImage`/`SaveImage`
        with `EImageError` reasons, `imageinfo`; `make image-test`
  - [x] BMP and DIB (all bit depths, RLE, bitfields; reading and writing)
  - [x] ICO and CUR (several sizes in one file, the nearest to the scale,
        hotspots; reading and writing; PNG entries through the PNG decoder)
  - [x] PNG (all colour types and depths, interlacing, transparency, text,
        profile, resolution, EXIF orientation; reading, and writing in the
        smallest colour type with adaptive filtering) and APNG frames
        (reading and writing)
  - [x] GIF, including animation (frames, delays, disposal, transparency,
        loop count; LZW; writing one frame) — the picture box plays it
        (`TFrameCompositor`; the picture box itself still to do)
  - [x] JPEG (baseline and progressive, chroma subsampling, EXIF orientation;
        reading, then writing baseline)
  - [x] TIFF (strips and tiles, several pages, BigTIFF; none, PackBits, LZW,
        deflate and JPEG compression; reading, and writing RGB/RGBA)
  - [x] TIFF: CCITT RLE, Group 3 (1D/2D) and Group 4, the floating point
        predictor and 16/32-bit float samples (tone mapped to 8 bits),
        old-style JPEG (interchange-format streams and a stream a strip)
  - [x] WebP (lossy VP8, lossless VP8L, alpha, animation; ICC, EXIF
        orientation, XMP; writing lossless, animations included)
  - [ ] WebP: lossy writing (VP8 encoder)
  - [x] JPEG XL (VarDCT and modular modes, animation; decoding only,
        splines refused)
  - Not planned: HEIC (its HEVC compression is patent-encumbered and licensed
    through pools; AVIF, the same HEIF container with royalty-free AV1, can
    be added instead if wanted)
  - [ ] AVIF (HEIF container, AV1 intra frames: libav1 decodes the frames,
        the HEIF container is left; until then the browser neither
        advertises nor accepts image/avif)
  - [x] Scalable images (`Image.Scalable`): drawn again at any size, the
        last renderings kept
  - [x] Colour management basics: ICC v2/v4 matrix/TRC, grey and LUT
        (mft1, mft2, mAB) profiles to sRGB with tables, wtpt/chad,
        PNG gAMA/cHRM, CMYK naive (`Image.ColorProfiles`,
        `TImage.ConvertToSrgb`, `ImageLoadConvertToSrgb`); checked
        against LittleCMS
  - [x] Scaling with good filtering: `Image.Resampling` (Lanczos-3,
        Mitchell, bilinear, box; separable, premultiplied alpha) beside
        `Image.Scaling`'s area averaging; checked against Pillow
- [x] libfont: TrueType outlines, hinting, antialiasing, glyph cache (any size,
      so any DPI): DejaVu Sans (the interface's) and DejaVu Sans Mono at every
      size, light vertical autohinting, gamma-correct blending; the fonts' own
      bytecode hinting not done
- [x] libfont: CFF and CFF2 outlines (OpenType .otf, CID-keyed Noto CJK,
      variable fonts' default instance), TrueType collections (.ttc, a face by
      index), CBDT/CBLC colour emoji scaled from the nearest strike (PNG through
      libimage's decoder hook), cmap format 14 and symbol maps
- [x] Freely licensed fonts in /lib/fonts with their licences and a MANIFEST
      (scripts/fonts.list; full set on amd64, core set for the Pi's RAM disk):
      Liberation (Arial/Times New Roman/Courier New metrics), DejaVu, Noto
      with 34 scripts, CJK and colour emoji, Source Sans 3, Cantarell, Roboto,
      Open Sans, Hack, Inconsolata, the URW base 35, Droid Sans Fallback
- [x] The fonts kept in the repository (userland/data/fonts/<family>/ with LICENSE
      and SOURCE, MANIFEST); the build installs them from there
      (scripts/install-fonts.py, FONT_SET full/core/base), never from the
      host; make update-fonts (scripts/update-fonts.py) refreshes them from
      the host packages with the licence checks; font-test and
      web-layout-test take their fonts from the repository
- [x] Font configuration (/etc/fonts.conf, Font.Configuration): generic
      families and common names to installed faces, per-script fallback
      chains; per-character fallback in libweb and in the toolkit's text
      (Font.Text's FallbackFaceFinder); the interface stays DejaVu Sans
- [ ] COLR/CPAL colour glyphs (v0 and v1), sbix and SVG-in-OpenType; full
      variable-font instances (fvar/gvar/HVAR, CFF2 blends at other axes)
- [ ] Choosing a collection's face by language (Noto CJK's JP face is used
      for Chinese and Korean too) and by the lang attribute
- [ ] Emoji ZWJ sequences, flags and keycaps as single glyphs (needs GSUB)
- [x] Icons and cursors in several sizes (16, 24, 32, 48 px...); the nearest to
      the scale is used, scaled when none fits: an isometric icon set and
      the pointer's pictures drawn by code at build time (16 to 96 px),
      read through the icon theme (`Controls.IconFiles`,
      `Controls.IconTheme`) and the display server; window icons (a theme
      name or pictures, `RequestSetWindowIcon`) in title bars, on taskbar
      buttons and in the task manager, dialogs showing their owner's
- [x] Clipboard (text and images) and drag and drop
- [x] Themes: the theme as data (Contour, the default, and Contour Dark;
      Sunrise and Classic), chosen by Appearance/Theme and followed live;
      Control Panel Appearance page; the `appearance` command sets the theme
      and accent
  - [x] Controls painted in the new look (scaled bevels, header bands, hot,
        flat, split and drop-down buttons, green and marquee progress bars),
        the earlier look kept as the classic control look
- [x] Paint (raster editing: tools, selection and the clipboard, undo, zoom,
      files in every format libimage writes)
- [x] Image viewer (zoom, pan, turns, animations, the folder's images,
      properties, colour management, copy, save as), calculator
      (standard, scientific, programmer; exact display; history) and
      volume control (outputs, mutes, peak meters, the default output),
      laid out by docking, tables, flows and split containers;
      `make apps-test`
- [x] Accelerated 2D: a virtio-gpu driver (2D resources on memory
      framebuffers, damaged rectangles flushed, scanouts and EDID modes,
      the host's cursor), only damage presented and the pointer never
      composed (the device's cursor, or blended while presenting);
      `displaybench`; `scripts/test-virtio-gpu.py` (skipped without
      QEMU's virtio-gpu module)

## Networking

### Phase 1: the stack, sockets, the first tools
- [x] Network adapters (`Io.NetworkAdapters`): the interface drivers
      register through; frames handed to the network thread, never
      handled in a driver's interrupt
- [x] Packet buffers, the network thread and its timers, one network lock
- [x] Ethernet II, ARP (cache with timeouts, pending datagrams), IPv4
      (checksums, fragment reassembly, no fragments sent, broadcasts),
      routing table with a default gateway, ICMP (echo, unreachable)
- [x] UDP; TCP: state machine, retransmission with RTT estimation,
      sliding windows, MSS, congestion control, fast retransmit, FIN/RST,
      TIME_WAIT, listen backlog, out-of-order segments kept
- [x] Loopback interface (lo, 127.0.0.1/8)
- [x] Sockets as handles (system calls 104-115): TCP, UDP, ICMP echo for
      everyone, raw ICMP for root; options, non-blocking, waits
- [x] Configuration calls (116-123): interfaces, routes, ARP cache,
      socket listing, DNS servers (changes root only)
- [x] libsystem: `Sys.Sockets`, `Sys.NetworkInterfaces`,
      `Sys.InternetAddresses`, `Sys.HostNames`
- [x] virtio-net driver (MSI-X, suspend and resume)
- [x] `ping`, `ifconfig`, `route`, `arp`
- [x] Static configuration at start from `/etc/settings/Network.settings`
      (the network service)
- [x] Tests: `networktest` (loopback, QEMU's gateway, a TCP echo through
      QEMU), coretest command lines, a kernel self test

### Phase 2
- [x] The network service runs for good (`/bin/network`): settings
      applied per interface (`static`, `dhcp`, `none`), changes to
      Network.settings applied as they are written (a folder watch),
      links and adapters that appear later followed (a kernel event,
      `CallWatchNetworkChanges`), state files in `/var/lib/network`
- [x] DHCP client (RFC 2131/2132): discover, offer, request, ack, nak,
      INIT-REBOOT, renewing (T1, unicast) and rebinding (T2, broadcast),
      expiry, randomised exponential retransmission, an ARP probe of the
      offered address and DECLINE, RELEASE when stopped or taken down
- [x] Sockets on one port bound to different interfaces do not conflict
- [x] The node name kept by the kernel and set by root
      (`CallSetNodeName`), `hostname`
- [x] DNS resolver in libsystem (`Sys.HostNames` over `Sys.DnsQueries`,
      `Sys.DnsMessages`, `Sys.DnsNames`, `Sys.HostsFile`): `/etc/hosts`,
      the kernel's server list, the search domain, retries across
      servers, TCP for truncated answers, CNAME chains, A, AAAA, PTR,
      name compression with loop protection, random ids and ports
- [x] `host` and `nslookup`; `ping` takes names
- [x] Tests: DHCP from QEMU and the state file, a settings change
      applied live, the lease given back (networktest); the resolver
      against a DNS server of its own (dnstest); host, nslookup and
      hostname command lines
- [x] A small per-process cache of DNS answers (TTLs, RFC 2308 negative
      caching, 64 answers); EDNS(0) for answers larger than 512 bytes
      over UDP (1232 advertised, FORMERR asked again without it)
- [x] DHCP: option overload (52), several offers compared (a second's
      window, the previous address preferred), the random 1-10 s wait
      before a cold start's first DISCOVER (`DhcpStartWait`, off in the
      shipped settings to start quickly)
- [x] `netstat` (`-tuwlanp`, `-r`, `-i`, `-s`; the socket listing gives
      the owner process, protocol counters in the kernel)
- [x] `nc` (OpenBSD options: `-l -k -u -z -v -w -n -N -q -p -d`)
- [x] `ss` (on top of netstat's pieces: -t -u -w -x -l -a -n -r -p -e -H
      -4/-6 -s, state filters and sport/dport/src/dst expressions)
- [ ] `ss -i` (TCP internals: the kernel keeps no window or round trip
      time to show yet); `ss -x` once there are local sockets
- [x] Reverse lookups and a services list for `netstat` without `-n`
      (`Netstat.Names`: /etc/hosts, PTR with a short timeout, /etc/ports)
- [x] `wget` (HTTP/1.1 and HTTPS: -O, -q, -S, -c, -T, -t, -U, redirects,
      chunked bodies, --no-check-certificate, --ca-certificate, --ciphers,
      a progress line); `wgettest` in QEMU against test servers on the host
- [x] TLS: libtls, a TLS 1.3 client (x25519; AES-GCM and ChaCha20-Poly1305;
      HelloRetryRequest, KeyUpdate, alerts) with X.509 chain, signature,
      validity and host name checks against the Mozilla CA list in
      /etc/ssl/certs; host tests with RFC 8448's handshake and OpenSSL
- [x] TLS: name constraints (certificates with them are refused for now),
      P-256 key exchange (only x25519 is offered), session resumption,
      OCSP / revocation, TLS 1.2 for servers without 1.3, Ed25519 and P-521
      certificates (also secp384r1/secp521r1 and X25519MLKEM768 with
      ML-KEM-768 and SHA-3 in libcryptography; OCSP is stapling only)
- [ ] TLS: CRLs and OCSP fetching (only stapled responses are checked),
      0-RTT early data, TLS 1.2 session resumption
- [x] wget: keep-alive, cookies (RFC 6265, Netscape cookie files),
      Basic and Digest authentication (RFC 7616) and .netrc, recursion
      (-r -l -np -k -p -A -R -P -nH -nd, robots.txt), --trust-server-names,
      gzip (--compression)
- [ ] wget later: -N (timestamps), -nc, --spider, -H with -D, CSS url()
      links for -p, --ask-password, SHA-512-256 and auth-int Digest
- [x] libhttp (userland/lib/http): the URL Standard (parser, setters,
      hosts with IPv4/IPv6/Punycode, URLSearchParams, origins); HTTP/1.1
      and HTTP/2 (HPACK, flow control, RFC 9218 priorities, GOAWAY,
      several threads sharing a connection); cookies after RFC 6265bis
      (SameSite, prefixes, public suffixes); a memory and disk cache;
      Basic/Digest; gzip/deflate; Alt-Svc with connection factories;
      fetch tasks on threads; wget moved onto it (HTTP/2 by ALPN,
      --no-http2); host tests (RFC 7541 appendix C, libnghttp2, curl
      against the test server) and HTTP/2 checks in wgettest
- [x] libhttp: HTTP/3 through libquic (libquic's Http3.HttpConnections
      and the "h3" factory EnableHttp3 registers; threads sharing a
      connection, cancel, trailers, GOAWAY, PRIORITY_UPDATE; new requests
      move to an advertised alternative, a failing one is broken for five
      minutes and TCP used); Alt-Svc with persist, bounds and a file
      (wget --alt-svc-file); one Huffman code and field record for HPACK
      and QPACK; wget --http3/--no-http3; QuicTest end to end with the
      TCP fallbacks
- [ ] libhttp HTTP/3 next: race QUIC against TCP (happy eyeballs) instead
      of waiting AltServiceTimeoutMilliseconds (3 s) on a silently blocked
      UDP path; HTTPS DNS records (RFC 9460: libsystem's resolver keeps
      no data of unknown record types, so it needs raw RDATA and an SVCB
      parser first); drop non-persist Alt-Svc entries when the network
      changes (needs a notification); an HTTP/3 check in wgettest (guestfwd
      is TCP only, but slirp passes UDP to 10.0.2.2 to the host's
      loopback: needs a host HTTP/3 server for many connections with a
      certificate under the test root); libquic's own waits (a full send
      buffer, MAX_STREAMS) to wait in slices too, so a large upload does
      not hold the connection's lock
- [x] libhttp: Brotli and zstd content codings, decoded in pieces as
      the body arrives (libcompression's streaming decoders)
- [x] libhttp: WebSocket connections (RFC 6455: handshake, frames,
      masking, ping/pong, the closing handshake, the failures with their
      close codes) with permessage-deflate (RFC 7692), on threads of
      their own (Http.WebSockets)
- [ ] libhttp: WebSockets over HTTP/2 (RFC 8441) and HTTP/3 (RFC 9220),
      and through proxies
- [ ] libhttp: proxies (http_proxy, CONNECT), 100-continue, a PING keep-alive and idle timeout for
      HTTP/2, the full UTS #46 mapping and NFC for IDNA, the full public
      suffix list on the system disk, a persistent cookie store for the
      browser, HSTS, CORS and the rest of Fetch's request modes (libweb)
- [x] wgettest's HTTP/2 server address (10.0.2.107) in the test
      certificate (server.pem reissued), so those checks verify
- [x] Control Panel network page (DHCP or a static address per interface,
      DNS servers, live status; changes through the system settings service)
- [x] Taskbar network icon (connected, connecting, no address, no cable, no
      adapter; a pop-up listing the interfaces); balloons when the link goes
      down or up wait for notification balloons on the desktop
- [x] IPv6: input and output over Ethernet and lo, extension headers,
      reassembly, ICMPv6, Neighbor Discovery (neighbour cache, DAD), router
      solicitation and advertisements (SLAAC, default route, MTU, RDNSS),
      MLDv2 reports, IPv6 routes, TCP/UDP/ICMP sockets of both families;
      resolver ordering (IPv6 first when reachable) and DNS over IPv6; ping
      -6, ifconfig inet6, route -6, ndp, netstat tcp6/udp6, nc -6, wget
      [v6] URLs; per interface Ipv6Method in Network.settings, the Control
      Panel and the network pop-up
- [x] DHCPv6 (RFC 8415) in the network service: the routers' M and O
      flags (kernel `Ipv6RouterFlags`), stateful addresses (IA_NA:
      Solicit/Advertise/Request/Reply, Renew/Rebind/Release) with their
      lifetimes in the kernel, information-request for DNS servers and
      the search list, a DUID-LLT kept in /var/lib/network; Ipv6Method
      dhcpv6; ifconfig, the state files and the Control Panel; host tests
- [ ] DHCPv6 later: Confirm after the link comes back, Reconfigure,
      prefix delegation (IA_PD), Decline of a duplicate, an in-QEMU test
      against a DHCPv6 server of the test script's own
- [x] IPv6 later: privacy addresses (RFC 8981), sending fragments and
      path MTU discovery (Packet Too Big, a destination cache, TCP's MSS),
      redirects, MLD and IGMP reports for groups programs join with
      multicast sockets, source address selection's full RFC 6724 policy
      table (and the resolver's destination order), v4-mapped addresses
      on IPv6 sockets, a stable-privacy identifier (RFC 7217) instead of
      EUI-64
- [x] Network stack hardening (an audit's findings): 127.0.0.0/8 and
      ::1 only from lo, and other martian sources and destinations
      dropped (Network.InputFilter); RFC 6528 initial sequence numbers,
      RFC 6056 ports, RFC 7739 IPv4 identifications and per-connection
      timestamp offsets from SipHash keys; RFC 5961 challenge ACKs (SYN,
      in-window RST, old and new ACKs), rate limited; half-open children
      without buffers, bounded in all and pushing out their own; zero
      windows probed while closing, orphans given up; ICMP errors checked
      against the quoted sequence and source, ICMP and ICMPv6 errors and
      echo replies rate limited; RFC 5722 overlapping fragments and RFC
      7112 header chains; router advertisements leave static routes
      alone; learned path MTUs kept; per-user shares of change watchers,
      multicast memberships and shared UDP ports; one TCP listener per
      shared port; netshell timeouts; the kernel DHCP client's sanity
      checks (TcpTest, Ipv6Test, Kernel.NetworkHardeningSelfTest)
- [ ] Network hardening later: SYN cookies (a backlog full of children
      not yet accepted still drops new SYNs), IPv4 reassembly limits per
      source like IPv6's, rate limits per destination as well as overall
- [ ] IPv6 and multicast later: drivers programming their multicast
      filters (the hook is there), the IPv6 options kept in
      Network.settings, IPv4 fragments sent and IPv4 path MTU for UDP,
      delayed (random) answers to MLD and IGMP queries, ping -s over
      fragments
- [x] Wi-Fi (now its own section, "Wireless"): the Intel CNVi driver
      (Alder Lake-P, 8086:51f0) with its firmware from linux-firmware
      (iwlwifi licence, in firmware/ beside the Realtek files), scanning,
      WPA2/WPA3 (802.11 frames, the 4-way handshake, CCMP), and choosing
      a network from the desktop
- [x] TCP window scaling and SACK; keep-alives: window scaling,
      timestamps (PAWS, RTTM), SACK with RFC 6675 recovery and NewReno
      without, receive/send buffers that grow to 4 MiB, keep-alives
      (SocketOptionKeepAlive/KeepIdle/KeepInterval/KeepCount; sshd's
      TCPKeepAlive), TcpPathMtuChanged for path MTU discovery
  - [ ] D-SACK; CUBIC; limited transmit (RFC 3042)
- [x] SSH server: libssh (transport with rekeying, curve25519-sha256
      and its libssh.org name, strict key exchange, ext-info with
      server-sig-algs; chacha20-poly1305@openssh.com, aes256-gcm and
      aes128-gcm; ssh-ed25519 and ecdsa-sha2-nistp256 host keys made on
      the first start, in OpenSSH's key file format; publickey with
      ed25519, ecdsa and rsa-sha2-256/512 keys from
      ~/.ssh/authorized_keys, and password; session channels with
      pty-req, shell, exec, env, window-change, signal, flow control and
      exit-status, several per connection), `sshd` (a process per
      connection, the `sshd` service, /etc/ssh/sshd_config) and
      `sftp-server` (SFTP 3 with posix-rename, expand-path, fsync and
      limits); Ed25519 and deterministic ECDSA signing in
      libcryptography; host tests (RFC 8032, RFC 6979, packets, the kex
      hash, an in-memory client) and scripts/test-ssh.py with OpenSSH's
      ssh, scp and sftp
- [x] SSH later: post-quantum key exchange (mlkem768x25519-sha256 with
      ML-KEM-768 in libcryptography, offered first), port forwarding
      (direct-tcpip, tcpip-forward, AllowTcpForwarding, GatewayPorts,
      PermitOpen), agent forwarding (a named port per session:
      SSH_AUTH_SOCK=port:NAME), the authorized_keys options, user
      certificates (TrustedUserCAKeys, cert-authority) and a host
      certificate, keyboard-interactive, publickey-hostbound, server
      keep-alives (ClientAliveInterval/CountMax), sshd_config Match
      blocks, constant time P-256 signing, an ssh client with
      ssh-keygen and ssh-add
- [ ] SSH after that: sntrup761x25519-sha512 (only ML-KEM is there),
      scp in the system (an SFTP client), encrypted private key files
      (ssh-keygen -N, bcrypt-pbkdf and aes256-ctr), ssh_config files,
      a local ssh-agent, X11 forwarding
- [x] libquic (web platform phase 1): QUIC v1 client (RFC 9000/9001/9002:
      packets, coalescing, Initial keys, AES-GCM and ChaCha20-Poly1305
      protection, header protection, key updates, Retry and Version
      Negotiation, transport parameters, streams with flow control,
      ACK ranges, loss detection, PTO, NewReno, pacing, idle timeout,
      stateless reset, NEW_TOKEN, a 1452-byte path MTU probe), libtls's
      QUIC mode (Tls.Quic), QPACK (static table, Huffman, dynamic table
      decoder with blocked sections, static+literal encoder) and an
      HTTP/3 client (control and QPACK streams, SETTINGS, GOAWAY,
      streaming requests and responses, trailers); libquic.so, h3get;
      host tests (RFC 9001 and RFC 9204 vectors, loopback connections
      against a test server, curl's HTTP/3 against that server)
- [x] libquic: HTTP/3 in libhttp behind its protocol-independent
      interface with Alt-Svc discovery (phase 2); QPACK on libhttp's
      Huffman code (one copy)
- [ ] libquic next: h3get and coretest
      against real servers (not tried yet: no outside network in the
      tests); 0-RTT and session resumption over QUIC (libtls's QUIC
      mode turns tickets off); connection migration and NEW_CONNECTION_ID
      issued by the client (only the handshake's ID is used); CUBIC;
      ECN; DPLPMTUD beyond the single 1452-byte probe; a QPACK encoder
      that uses the dynamic table; server push (refused now); libtls
      matching IPv6 literals against the certificate
      (h3get to [::1] needs a name)

### Forwarding and connection sharing
- [x] IPv4 and IPv6 forwarding, off at first, switched per interface or
      for every one: TTL and hop limit, ICMP time exceeded, unreachable,
      fragmentation needed and packet too big, IPv4 fragmented for the
      next link, nothing link-local, broadcast or multicast forwarded
- [x] Source NAT of a shared network to an uplink: connection tracking
      (TCP states with RFC 5382's times, UDP, ICMP echo by identifier),
      endpoint-independent outside ports, incremental checksums, ICMP
      errors translated with what they quote, expiry; inbound only for
      answers (`ShareFlagAllowInbound` to route instead)
- [x] `CallConnectionSharingRequest` (340), `Sys.ConnectionSharing`,
      Network.settings `[Sharing]` and the forwarding switches, the
      network service's DHCP server and DNS forwarder on shared
      interfaces, `netshare`; host tests (`make sharing-test`, the DHCP
      server in `make network-protocol-test`) and a two-system QEMU test
      (`make sharing-qemu-test`)
- [x] The hotspot (wireless service) shares through
      `Sys.ConnectionSharing.ShareConnection` (`WirelessService.Sharing`),
      and its DHCP offers the hotspot as DNS server
- [ ] IPv6 for shared networks: router advertisements with a prefix
      from DHCPv6 prefix delegation (IA_PD) or a ULA prefix with NPTv6
      (RFC 6296); now IPv4 only
- [ ] NAT of other protocols (GRE, ESP: address only), hairpinning,
      port forwarding (static inbound mappings), application helpers
      (FTP, SIP: none planned), UPnP-IGD/PCP for programs inside
- [ ] ICMP host unreachable for a forwarded datagram whose next hop
      never answers ARP or Neighbor Discovery; ICMP redirects sent
- [ ] The DNS forwarder over TCP; DHCP leases kept across restarts;
      static DHCP leases; a firewall with rules beyond the share's
      implicit one

## ARM64 port

Target: Raspberry Pi 4 / 400 / CM4 with the EDK2 RPi4 UEFI firmware (ACPI
mode); developed on `qemu-system-aarch64 -machine virt,gic-version=2 -cpu
cortex-a72` (see "The AArch64 port" in docs/Architecture.md).

- [x] Toolchain: AArch64 cross compiler built from the FPC 3.2.2 sources
      (`make toolchain ARCH=arm64`), binutils for AArch64; the loader linked
      as a self-relocating PIE and converted to PE by `objcopy`
- [x] `ARCH=arm64` build (`build/arm64`), `make run ARCH=arm64`
- [x] `boot/uefi/arm64`: translation tables (RAM-only window, framebuffer
      write-combining, SPCR UART), EL2 to EL1 drop, hand-off
- [x] `kernel/core/arm64`: exception vectors, trap frames, context switch,
      priority levels (GIC priority mask), FP/SIMD state, user copies,
      SVC system call entry, cache and TLB maintenance
- [x] `kernel/memory/arm64`: translation tables (4 KiB granule, 48-bit,
      TTBR0 user / TTBR1 kernel, MAIR normal / device / non-cacheable)
- [x] `hal/arm64`: GICv2 (MADT), generic timer (GTDT), PL011 and mini UART
      (SPCR), PSCI (FADT): secondary processors, power off, reset
- [x] Device interrupts: GIC SPIs, message interrupts through GICv2m
- [x] Boots to the end of the kernel self tests under QEMU virt, with the
      firmware at EL1 and at EL2 (`make arm64-test`, not in `make test`)
- [x] The AArch64 boot tests, coretest and panic trace test in `make test`
      when qemu-system-aarch64, edk2-aarch64, the cross compiler and
      binutils are there (`scripts/arm64-test-requirements.sh` says what
      is missing otherwise); `make arm64-test` adds the GICv3 coretest
      and the session test
- [x] User mode: an AArch64 exception context in the ABI (X0-X30, SP, PC,
      PSTATE; CallContinue), the user runtime library and programs built for
      AArch64, the ELF loader accepting AArch64 programs (TLS variant I,
      TLS descriptors), the system disk; text shells, coretest, the
      graphical session with a USB keyboard and tablet
      (`scripts/test-qemu-arm64-user.sh`, `scripts/test-arm64-session.py`)
- [x] Address space identifiers (no TLB flush on every address space switch)
- [x] Instruction cache synchronized for user code pages
- [x] The time of day from the firmware's GetTime (passed by the loader)
- [x] 16-bit ASIDs where the processor has them (TCR_EL1.AS), `asidbits=`
      for rollover tests
- [x] AHCI finds no drives on QEMU's virt machine (the port signature was
      read before FIS receive was on); AC'97 never worked there (its I/O
      ports had no window, not its line interrupt): coretest has the
      optical drive on AHCI and AC'97 on AArch64 too
- [ ] The AES instructions (ARMv8 Crypto Extension, where present: not on
      the Pi 4) and a hardware random seed (RNDR on ARMv8.5, or a kernel
      entropy call) for libcryptography on AArch64
- [x] Floating point exceptions on AArch64: user code compiled with `-CE`
      (the compiler checks FPSR, the RTL raises unmasked ones), so
      division by zero raises EZeroDivide
- [x] Suspend to RAM through PSCI SYSTEM_SUSPEND (where PSCI_FEATURES
      offers it) and the PL031 real-time clock (read, and set when the
      wall clock is stepped)
- [ ] Suspend to RAM on a machine whose PSCI really has SYSTEM_SUSPEND
      (QEMU's has not: only the refused path is tested, with
      `suspendtest psci-suspend=force`); the Pi 5's RTC (on its PMIC)
- [x] GICv3 (system register CPU interface, redistributors, affinity
      routing, LPIs through the ITS) for machines that have it
- [ ] GICv3: device ids through the IORT's ID mappings (the requester id
      is taken as the device id, as on QEMU virt), more than one ITS,
      ITS indirect device tables (device ids above 8191), GICv4
- [x] PCIe I/O space window (`Hal.PortIo`) from the root bridge's `_CRS`
      or the device tree host's `ranges` (`Io.PciPortWindow`)
- [ ] Boot test on a real Raspberry Pi 4
- Raspberry Pi 4 drivers (its PCIe and these devices are not cache
  coherent, and some reach only the low 1 GiB; none of this has run on a
  Pi yet, see "Trying it on a Raspberry Pi 4" in docs/Architecture.md):
  - [x] ACPI platform devices: the namespace walk (_HID, _CID, _UID, _STA,
        _CRS, inherited _CCA and _DMA, _DSD properties), drivers bound by
        id, `devices` in the kernel debug shell, `make acpi-device-test`
  - [x] DMA attributes and cache maintenance (`Io.Dma`,
        `Hal.DmaCoherency`): uncached shared buffers, cleaned/invalidated
        streaming buffers, _DMA bus address translation; the
        `noncoherentdma` option exercises them under QEMU
  - [x] xHCI as an ACPI platform device (the VL805 as the firmware set it
        up), sharing the core with the PCI attachment
  - [ ] BCM2711 PCIe host bridge (its own configuration access and MSI
        controller), for firmware that does not describe the xHCI and
        for the Compute Module 4's PCIe slot
  - [x] GENET v5 Gigabit Ethernet: written, untested
  - [ ] GENET on hardware: check the register offsets, reset sequence and
        RGMII delays; suspend to RAM
  - [x] EMMC2 and Arasan SD controllers (SDHCI, PIO and ADMA2, SDSC and
        SDHC/SDXC, 4-bit high speed, card detect, quirks), tested on
        QEMU's sdhci-pci in `make test` and `make arm64-test`
  - [ ] SD: UHS-I (1.8 V through the firmware's regulator), eMMC
        (Compute Module 4: MMC initialisation, 8-bit bus), SDIO (Wi-Fi)
  - [x] VideoCore mailbox: firmware properties (board, serial, Ethernet
        address, clocks, temperature, power domains), `board` in the
        kernel debug shell
  - [ ] VideoCore mailbox: display (framebuffer modes), and the "notify
        xHCI reset" tag should the VL805 ever be reset through PCIe
  - [x] The other PCI drivers (AHCI, NVMe, virtio, e1000, Realtek, HD
        Audio, AC'97) through `Io.Dma`, for non-coherent PCIe, and
        `GetPciDmaAttributes` taking a BrcmPcie host's dma-ranges (untested on
        the Pi 5; 32-bit-only cards cannot reach its RAM above 4 GiB)
  - [ ] GPIO and the PWM audio jack; HDMI audio on the Pi 4 (the Pi 5's
        driver would carry over: BCM2711 HDMI, legacy DMA channels)
  - [x] Debugging without a serial cable: the kernel log over UDP
        (`netlog=`, `scripts/netlog.py`, replayed from the first line,
        sent on after a panic), the debug shell over TCP (`netshell=`),
        an address of the kernel's own (`netaddr=`, `netdhcp=`)
  - [x] The PM watchdog (armed by default for 15 s, petted by a kernel
        timer, `watchdog=`, `panicreset=`), behind a generic watchdog
        interface (`Io.Watchdog`; the i6300ESB driver tests it in QEMU);
        reset falls back to it after PSCI
  - [ ] Reset and power off through the UEFI runtime services (needs the
        runtime regions mapped: SetVirtualAddressMap or an identity map
        at the call); the Pi's firmware does them through PSCI anyway
  - [ ] Service output (standard error) to the network log; the service
        manager's own messages already reach it through the console
  - [x] Network boot: the loader fetches options.txt, the kernel and the
        system image (a RAM disk, `ramdisk0`) from `netboot=http://` or
        `tftp://`, or after a firmware PXE/HTTP boot
        (`scripts/netboot-serve.py`, `make pi-netboot-serve`,
        `make arm64-netboot-test`); `make pi-sd-image` builds the card
  - [ ] Network boot on the Pi: check the firmware's HTTP and PXE
        clients on GENET; the firmware's own PXE/HTTP boot of the loader
        is untested (QEMU's edk2 offers no network boot option)
  - [x] Network boot: a compressed system image (xz, 4.9 MB for the
        64 MiB image; the kernel unpacks xz and gzip,
        `Drivers.RamDiskDecompression`, `make decompression-test`)
  - [ ] Network boot over HTTPS (the firmware has TLS)
- [x] The ext4 write test leaves a damaged orphan list on AArch64 (e2fsck:
      "Inodes that were part of a corrupted orphan linked list found"):
      deletion times came from a wall clock starting at zero (no RTC),
      which e2fsck takes for orphan links; they are now kept above the
      inode count and the volume's last write time
- Raspberry Pi 5 (later): RP1 south bridge drivers (UART, Ethernet, USB),
  its UEFI port's tables, PAN and LSE atomics, its real-time clock
- Raspberry Pi 5, native boot (EEPROM bootloader, device tree, no UEFI;
  see "Trying it on a Raspberry Pi 5" in docs/Architecture.md):
  - [x] Boot media: `make pi5-sd-image` (config.txt, cmdline.txt, the
        device trees, fpos.img, system.img as the RAM disk),
        `make pi5-eeprom-image` (a recovery card setting BOOT_ORDER=0xf12
        and TFTP_IP; the bootconf.txt embedding in
        `scripts/pi5_eeprom_image.py`, `make pi5-eeprom-test`),
        `make pi5-netboot-serve` (TFTP with the serial number prefix)
  - [ ] First boot on the board: check that the firmware passes a
        simple-framebuffer node with `dtoverlay=vc4-kms-v3d-pi5`, and
        without it; which pixel format (framebuffer_depth=32 honoured?)
  - [ ] Network boot on the board: the bootloader's TFTP requests (the
        prefix probe, block size, whether the 64 MiB system image fits
        in TFTP_FILE_TIMEOUT with the Python server), the SD fallback
        time with the PC off
  - [ ] HTTP boot instead of TFTP (no root on the PC): boot.img/boot.sig
        signed with a key of our own written into the EEPROM (pubkey.bin:
        the RSA-2048 modulus and exponent, little endian)
  - [x] A compressed system image: system.img is
        build/arm64/system-disk.img.xz (4.9 MB, about 21 s at the
        firmware's 230 KB/s TFTP, where the plain 64 MiB image was cut
        off at 14 MB by TFTP_FILE_TIMEOUT); the kernel unpacks it
        (`SYSTEM_IMAGE_COMPRESSION=gzip|none` for the others)
  - [ ] A compressed kernel (the firmware unpacks a gzip kernel=); fpos.img
        is under 1 MiB, so not needed yet
  - [ ] Smaller system image content: the 24 MiB that is not free space
        is the files themselves (libsystem.so 4.3 MiB, the icon theme
        4.5 MiB of .ico, unstripped programs); ext4 leaves its free
        blocks zero, so they cost nothing compressed
  - [x] Native boot image and device tree foundation: `make ARCH=arm64
        native` (build/arm64/native/fpos.img: Linux arm64 Image header, a
        self-relocating stub carrying kernel.elf, boot information 6 with
        the tree), the device tree reader shared by stub and kernel
        (`shared/DeviceTree.*`, `make device-tree-test`), discovery
        without ACPI (GIC, timer, PSCI, processors, console UART,
        simple-framebuffer incl. r5g6b5, ECAM PCI hosts with BAR
        assignment and interrupt-map), DT platform devices bound by
        compatible (`Io.DeviceTreeDevices`, `Io.PlatformProperties`),
        `make arm64-native-test` (QEMU -kernel/-initrd, EL1 and EL2,
        netlog and the TCP shell over virtio-net)
  - [x] Pi 5 drivers, written from Linux's and NOT yet tested on the
        board (QEMU has no Pi 5): the BCM2712 PCIe root complex
        (`Drivers.BrcmPcie`: the firmware's link kept or a cold start,
        windows from ranges/dma-ranges, config space through the
        index/data window, BARs placed as the tree expects), the MIP
        (`Drivers.Bcm2712Mip`) as pcie2's message controller, RP1
        (`Drivers.Rp1`, `Drivers.Rp1Interrupts`: BARs, chip id, MSI-X
        through MSIX_CFG, its DT peripherals as platform devices with
        working memory and interrupts), the Cadence GEM Ethernet
        (`Drivers.CadenceGem`, `Drivers.EthernetPhy`), the DWC3 USB
        controllers as xHCI hosts (`Drivers.Dwc3`), the SD slot
        (`Drivers.Sdhci.Bcm2712`), the PM watchdog by its DT node; the
        kernel DHCP says "no network card" once
  - [x] Pi 5 PCIe cold start must not hang: no root complex access while
        the bridge reset line is asserted (PERST# was written then), resets
        through the tree's reset controllers (`Drivers.BrcmResets`), every
        wait timed out, `FAILED at step N` plus registers and the boot goes
        on; the watchdog armed before PCIe with its timer pets suspended
        during the probe; SErrors unmasked during the probe
  - [ ] Pi 5, first boot with the drivers: read the `[pcie]`, `[mip]`,
        `[rp1]`, `[gem]`, `[dwc3]` lines (docs/Architecture.md, "What the
        Pi 5 drivers log"); then netlog, SSH
  - [x] Pi 5 HDMI audio, written from Linux's vc4_hdmi.c and NOT yet
        tested on the board: the mailbox by its DT node, the BCM2712 DMA's
        40-bit channels with cyclic control blocks (`Drivers.Bcm2712Dma`),
        `Drivers.HdmiAudio` on the firmware's HDMI link (clocks checked
        through the mailbox, TMDS clock measured, N/CTS from the HDMI
        table, MAI, audio packets and InfoFrame, IEC 60958 slots played
        round by DMA, silence while idle), volume by the mixer;
        `make hdmi-audio-test`
  - [ ] Pi 5 HDMI audio on the board: `tone 440 2` over SSH and read the
        `[mailbox]`, `[dma]`, `[hdmi-audio]` lines (docs/Architecture.md,
        "What the Pi 5 drivers log")
  - [ ] HDMI audio: the EDID over DDC (a `brcm,brcmstb-i2c` driver) for
        the sink's audio formats and speakers; the hot plug interrupts
        (a display plugged in after boot); DMA interrupts instead of the
        10 ms timer; more than two channels and rates other than 48 kHz
        (the mixer's rate is fixed; N/CTS, MAI and channel status already
        take 32 to 192 kHz); the audio InfoFrame's speaker allocation from
        the EDID
  - [ ] Pi 5: the PHY reset line (RP1 GPIO 32, "phy-reset-gpios") if the
        PHY does not answer; an RP1 GPIO driver
  - [ ] Pi 5: UHS-I on the SD slot (1.8 V through the SD_IOVDD_SEL GPIO,
        tuning); RP1's UARTs (`arm,pl011-axi`), I2C, SPI; pcie1's INTx
        and devices behind a switch (only 01:00.0 is used)
  - [ ] Framebuffer fallback through the VideoCore mailbox (allocate a
        framebuffer as Circle does) when the firmware gives no
        simple-framebuffer
  - [x] GICv3 driver (with its ITS, from the tree too)
  - [ ] Spin-table processors, virtio-mmio devices (listed as platform
        devices, no transport driver)
  - [ ] PCI bridges below an ECAM root bus get no windows assigned (QEMU
        virt has none); the port window is set from the host's ranges

## Web platform: style engine (libcss)

- [x] CSS Syntax Level 3 tokenizer and parser with error recovery; CSS Nesting
- [x] Style sheet object model with CSSOM serialization; cssdump
- [x] Selectors Level 4 (:is/:where/:not/:has, nth-child of S, attribute flags,
      pseudo-elements), right-to-left matching, ancestor bloom filter, rule
      buckets by id, class and type
- [x] Values: units of Values 4, math functions, colors (Color 4/5 with
      color-mix), gradients, transforms, var() and env()
- [x] Property table (about 220 longhands, logical properties, 55 shorthands)
- [x] Media queries 4/5 with the range syntax; @supports; @layer; @import;
      @font-face, @keyframes, @page and @property parsed
- [x] Cascade 5 (origins, importance, layers, style attribute, revert,
      revert-layer) and computed values in shared, interned style structs;
      style sharing cache
- [x] HTML user agent style sheet and quirks mode additions
- [x] Host test (make css-test) and coretest lines for cssdump
- [x] Container queries: @container evaluated against the query container's
      laid-out size and custom properties, cq units; libweb styles again
      after layout when container sizes change
- [x] Relative color syntax (any origin), light-dark(), vendor property
      aliases, white-space/text-wrap as shorthands of their longhands
- [ ] :visited privacy (two styles per link, only color differences shown)
- [ ] Firefox comparison gaps, ranked by real-site impact (counts and method in
      docs/architecture/document-formats.md, "libcss compared with Firefox"):
  - [x] 1. Shorthand serialization
  - [x] 2. Specified colors keep their spelling; numbers to 6 significant digits
  - [x] 3. -webkit-text-fill-color, -webkit-text-stroke, background-clip: text (painted)
  - [x] 4. scroll-margin*, scroll-padding*, scroll-snap-* (snapping in the web
        view), overscroll-behavior* (stops scroll chaining)
  - [x] 5. @starting-style, @scope, @counter-style (list markers use it),
        @font-palette-values, @font-feature-values
  - [x] 6. attr() in any property
  - [x] 6b. Anchor positioning: anchor(), anchor-size(), position-area,
        position-try-fallbacks, @position-try, position-try-order and
        position-visibility (docs/architecture/web-layout.md)
  - [ ] 6c. Anchor positioning left: anchors inside scrollers following
        the scroll, implicit anchors (popover, ::before/::after), anchor-scope,
        vertical writing modes, the CSSPositionTryRule CSSOM, a stricter
        position-try-fallbacks grammar
  - [x] 7. Legacy -webkit- gradients
  - [x] 8. Relative colors from currentcolor or a relative color
  - [x] 9. Missing pseudo-elements and classes (parsed; ::highlight(),
        ::target-text, ::details-content, ::cue, ::view-transition* never
        match until they are drawn; the media states never match until media
        elements report them)
  - [x] 10. Keyframe timeline offsets, @page size and margin boxes, @property
        initial-value rule
  - [x] 11. The remaining longhands, parsed and computed
  - [x] 12a. Ruby layout and emphasis marks (docs/architecture/web-layout.md;
        left: ruby-align, line breaks inside ruby, annotation spans,
        inlinized blocks, vertical writing modes)
  - [ ] 12. Use what is only parsed: zoom, break-*
        in printing and columns, shape-outside around floats, offset-* motion
        paths, SVG geometry properties (cx, r, d...) and markers from CSS
  - [ ] 13. Remaining Firefox gaps (docs/architecture/document-formats.md):
        gradient serialization details, steps() spellings, -moz-box-*,
        animation-range, text-box, font-variant-alternates, overflow-block/
        inline, contain-intrinsic-block/inline-size, shape-rendering's
        crispEdges spelling (only crisp-edges is accepted)
- [x] SVG painting properties (fill, stroke and its parts, stop-color,
      stop-opacity, text-anchor, paint-order, vector-effect, clip-rule)
- [ ] SVG's other properties (marker-*, mask as a property, filters'
      flood/lighting colours, dominant-baseline, geometry properties)
- [x] Run transitions and animations (libweb's Web.Style.Animations)
- [ ] Gamut mapping in OKLCh instead of clipping
- [ ] Incremental restyle (invalidation by changed class, id, attribute or state
      instead of restyling the subtree)

## SVG (libsvg)

- [x] XML parser (namespaces, entities from the internal subset, CDATA),
      styling with libcss (<style>, presentation attributes, style attribute)
- [x] Shapes, path data with arcs, fill rules, strokes (width, caps, joins,
      miter limit, dashes, non-scaling), transforms, viewBox and
      preserveAspectRatio, nested svg, use and symbol (restyled under the use)
- [x] Paint servers: linear and radial gradients (units, transforms, spread,
      href inheritance), patterns; opacity groups, clip paths, masks
- [x] Text (text, tspan, x/y/dx/dy/rotate, text-anchor, kerning, spacing),
      <image> with data: URLs (SVG included)
- [x] SVG as a scalable image in libimage's registry (img, CSS url(),
      favicons), inline SVG in libweb, drawn at the device size
- [x] Host test (make svg-test) and a webrender reference page
- [ ] Markers; textPath along its path; text decorations, vertical and
      bidirectional text
- [x] Filters (Svg.FilterBuilder/Svg.FilterGraphs: flood, offset, blur,
      colour matrix, component transfer, composite, blend, merge,
      morphology, tile, drop shadow, displacement map, convolve matrix;
      tainting) on SVG elements and as CSS filter: url()
- [ ] Filters: feImage, feTurbulence, the lighting primitives,
      kernelUnitLength; the bounding box of a CSS box's url() filter is its
      border box, not its pre-effects ink overflow (transformed children);
      filter lists of several url()s on SVG elements; a frame's content in a
      url() filter group is drawn about 3 px up and left; frames inside
      same-origin frames are not checked for other origins
- [ ] SMIL animation; CSS transforms and animations on SVG elements
- [ ] External references (use and image of other URLs, through the loader),
      foreignObject's HTML, .svgz without Content-Encoding
- [ ] Hit testing inside inline SVG (pointer events per element)

## PDF (libpdf)

- [x] Objects, lexer, parser; cross-reference tables and streams, object
      streams, incremental updates, repair by scanning; linearized files
- [x] Filters: Flate, LZW with predictors, ASCIIHex, ASCII85, RunLength,
      CCITT fax, JBIG2, DCT, JPX; the standard security handler R2-R6
- [x] Fonts: Type 1, CFF, TrueType, OpenType, Type 3, Type 0 with CMaps,
      ToUnicode, the standard 14 from the URW fonts
- [x] Rendering: paths, clipping, colour spaces, images and masks,
      shadings 1-7, tiling patterns, groups, soft masks, blend modes,
      optional content, annotation appearances; text extraction; outline,
      links, destinations, page labels
- [x] The PDF Viewer
- [x] The predefined CJK CMaps in /lib/pdf/cmaps: Adobe's cmap-resources
      (make pdf-cmaps) compiled into compact CMaps at build time (1 MB for
      7 MB of text), with the collections' CID to Unicode maps
- [ ] CID to Unicode for the 6846 Adobe-Japan1 CIDs (rotated, italic and
      other glyph variants) cid2code.txt gives no code point; poppler-data
      maps them to their base characters
- [ ] Appearances for annotations and form fields without one
      (NeedAppearances, highlight and ink without /AP); filling forms
- [ ] Knockout groups; non-isolated groups are drawn as isolated
- [ ] ICC profiles (ICCBased uses its alternate space); overprint
- [ ] CCITT EncodedByteAlign; JBIG2 extended templates and colour extension
- [ ] Hinting or stem darkening for small text; sub-pixel glyph positioning
      is exact but unhinted
- [ ] Reading order for multi-column text (extraction keeps content order)

## JavaScript engine

- [x] libjavascript: NaN-boxed values, Latin-1/UTF-16 strings with ropes, atoms
- [x] Shapes with weak transitions, dictionary mode, dense elements, inline caches
- [x] Lexer, parser, scope analysis, register bytecode, interpreter without Pascal recursion for JS calls
- [x] Precise mark-and-sweep collector at safe points; weak maps, WeakRef, FinalizationRegistry
- [x] ES5 and ES2015+ language: let/const/TDZ, classes (fields, static blocks, private names, accessors),
      destructuring, default/rest/spread, template and tagged literals, generators, async/await,
      async generators and for await, optional chaining, nullish operators, exponent, BigInt
- [x] Built-ins: Object, Function, Array, String, Number, Boolean, Symbol, Math, JSON, errors,
      Map/Set (with the set methods), weak collections, Promise, iterator helpers, Reflect, Proxy, Date, RegExp
- [x] RegExp engine: named groups, lookbehind, unicode and sticky flags, indices
- [x] Embedding API (Js.Engine): host functions and classes with native data, jobs, memory limit, interrupts
- [x] js shell with REPL, timers, print/load; host test with scripts, API checks and benchmarks
- [x] Modules (all import/export forms, live bindings, cycles, top-level await, import.meta, import(),
      JSON modules) with host resolve/fetch hooks; direct eval with the caller's scope; with
- [x] Typed arrays (all kinds, Float16Array), ArrayBuffer (resizable, transfer), SharedArrayBuffer,
      DataView, Atomics (one agent), Uint8Array base64/hex; buffers without copies in the embedding API
- [ ] structuredClone (with libweb: it is an HTML algorithm)
- [x] Intl (en-US: NumberFormat, DateTimeFormat, Collator, PluralRules, Segmenter, ListFormat),
      String.prototype.normalize, Annex B escape/unescape, HTML methods, RegExp legacy statics
- [ ] Unicode tables generated from the UCD for normalize and RegExp scripts (hand-written subsets now);
      more Intl locales
- [x] Sloppy mode mapped arguments
- [x] Incremental sweeping with pause statistics; lazy compilation of function bodies
- [x] Big bundles (YouTube's 11 MB): scope lookups by hash, lazy functions' scope chains shared
      per scope and restored by name, their syntax trees freed once parsed, functions in
      parentheses compiled at once, identifier names kept once, a lighter lexer and parser
      (19 s of script and 1 GB down to 3 s and 570 MB on the host)
- [x] [[IsHTMLDDA]] (document.all; test262's $262.IsHTMLDDA)
- [x] Big external scripts parsed off the page thread (Js.PreparedScripts, Web.Script.Preparations):
      YouTube playback about 1.4 s earlier
- [x] Code cache (Js.CodeSerialization, Web.Script.CodeCache): compiled code with lazy stubs kept by
      URL and text digest, refused for another build; a memory store in the content process,
      `webbrowse --script-cache DIR`: YouTube's script time 4.0 to 3.3 s warm
- [x] Code cache across browser runs: the content process asks the browser process, which keeps
      entries per site in the profile (none while private browsing, cleared with the HTTP cache)
- [ ] Code cache for inline and small scripts
- [x] Property caches for keys absent from the whole chain, getters on the direct prototype, `length`
      of objects that are not arrays, and methods of primitive strings
- [ ] Fewer chain cache refills: the prototype shape epoch is global and moves whenever any
      prototype changes (300 000 refills on YouTube); per-prototype validity cells as V8 has
- [ ] Smaller syntax tree nodes (144 bytes each; the eager part of a bundle is a million of them)
- [x] Source text kept in one byte per unit when mostly Latin-1 (the rare wider units apart; a lazy
      function lexed from a window of its own text): the shop page's sources 38.2 to 19.5 MB
- [x] A growth factor below 2 for big heaps (one and a half past 128 MiB): the shop page's script
      heap peak 358 to 237 MB, the process's 995 to 805 MB
- [x] Property caches made when a function first runs (half of them were never-called functions'):
      the shop page's TJsCode 39.6 to 35.1 MB
- [ ] TJsCode is still about 560 bytes a function on big pages (britannica.com: 104 MB in 151 000):
      the 160-byte instance (rarely used fields apart), instruction words, 12-byte line entries.
      The shop page (webbrowse -m -v, `CodeCensus`): 62 400 functions, 16 300 not compiled yet and
      only 11 500 ever run; instances 10.2 MB, instructions 12.9, caches 6.9, lines 3.1, constants
      1.5 (and a heap block with its header per dynamic array, not counted): the 35 000 compiled and
      never run are the larger part
- [ ] Incremental or generational marking (needs a write barrier on reference stores)
- [x] Polymorphic inline caches (four shapes per site)
- [ ] Fused instructions for more cases; deeper prototype chains in the inline caches
- [x] test262 host runner (`make test262`, tools/Test262) with expectations and skipped proposals
- [ ] test262: 81.1% of the 51,174 tests run pass (language 94.1%, built-ins 73.0%, annexB 61.3%,
      intl402 26.5%, staging 83.5%; 2,627 skipped). The main missing pieces, by failures: Temporal
      (about 6,700 with its intl402 tests), Intl beyond en-US (Locale, DisplayNames, DurationFormat,
      RelativeTimeFormat, most NumberFormat and DateTimeFormat options), RegExp Unicode properties
      from the UCD (binary properties, scripts, property of strings) and the v flag's set notation,
      explicit resource management (using, DisposableStack, SuppressedError), Annex B function
      declarations in blocks under direct eval, the newer iterator methods (Iterator.zip, concat,
      chunks, windows), Atomics.waitAsync and Map/WeakMap getOrInsert, the parameters' dead zone
      (`(a = b, b) => ...`), completion values of loops, proper tail calls, and the Unicode data
      for identifiers (the RTL's tables predate Unicode 10). The backtracking matcher runs out of
      memory on million-character subjects (23 tests at the runner's 512 MB cap).

## WebAssembly engine (libwasm)

- [x] Binary decoder: all sections, the eight element encodings, data count, the name section
      (function names for stack traces), LEB128 and UTF-8 rules for malformed modules
- [x] Validator per the spec's algorithm, with the reference interpreter's messages; implementation limits
- [x] WebAssembly 2.0 features: mutable globals, sign extension, non-trapping conversions, multiple
      values, bulk memory, reference types (multiple tables, typed select), fixed-width SIMD
- [x] Compiler to slot code (operands as frame slots, lazy local.get and constants, results stored
      straight into locals, compare-and-branch and immediate fusions) and an interpreter without Pascal
      recursion for WebAssembly calls; traps with kind, message and stack trace
- [x] Exact IEEE semantics on amd64 and arm64 (f32 in single precision, bit exact rounding, min/max and
      NaN rules); exceptions masked around execution
- [x] Store, instances, instantiation in the spec's order with bulk memory semantics for segments
- [x] Embedding API (Wasm.Api): compile, validate, descriptors, instantiate, call, host functions, globals,
      tables, memories; memory growth notifications; externref enumeration for a collector; interrupt hook
- [x] make wasm-test (host test, sample module, speed) and make wasm-spec-test (the 2.0 spec suite: all
      148 core and SIMD files pass)
- [x] The JavaScript WebAssembly object on Wasm.Api (platform/57-webassembly.js, Web.Script.NativeWasm,
      WasmObjects, WasmValues, WasmAgents): validate, compile, instantiate (both overloads),
      compileStreaming and instantiateStreaming (MIME type, CORS-same-origin, status, body), Module
      (exports, imports, customSections), Instance, Memory (buffer detached on growth from either side and
      not detachable by script, grow, toFixedLengthBuffer, toResizableBuffer), Table, Global (i64 as
      BigInt), CompileError / LinkError / RuntimeError (with the WebAssembly frames in the stack), RangeError
      for stack exhaustion and memory; Exported Functions cached per function, JS callables as imports
      (re-entrant, exceptions unchanged through WebAssembly), externrefs as JS values marked through
      EnumerateReferences and EnumerateHostData; a store per agent; the watchdog through OnInterrupt;
      CSP 'wasm-unsafe-eval'; Modules structured-cloneable within the agent (frames, dedicated workers)
- [x] WPT wasm/jsapi (2.0 API and resizable buffers) and wasm/webapi pass on the host
- [x] hCaptcha's hsw.js module (about 1 MB, 198 imports) compiles and is instantiated in its frame
- [x] 3.0: extended constant expressions, tail calls (constant stack), multiple memories, memory64 and
      table64, exception handling (try_table, throw, throw_ref, exnref; legacy try/catch/delegate/rethrow),
      typed function references (non-nullable locals), GC (structs, arrays, i31, rec groups, subtyping,
      casts, canonical type equivalence across modules), relaxed SIMD (deterministic profile); features can
      be turned off (2.0 suite runs with 2.0's alone)
- [x] Tracing collector for GC objects (safepoint maps, globals, tables, segments, pins, exposed objects)
      with the embedder protocol (EnumerateReferences, or BeginHostTrace / TraceFromHost / EndHostTrace);
      exceptions across host functions (EWasmException, WasmThrow, tags and payloads in Wasm.Api)
- [x] make wasm-spec-test-3: the 3.0 spec suite (core, feature directories, legacy exceptions): all 262
      files pass, also with --gc-stress
- [x] JS API of the 3.0 features: WebAssembly.Tag, WebAssembly.Exception (getArg, is, stack with traceStack)
      and JSTag (JavaScript exceptions caught by catch_all and catch $JSTag and rethrown unchanged,
      exceptions out of WebAssembly the same Exception object each time, exported and imported tags);
      memory64 and table64 address types ("address": "i64", BigInt sizes and indices); GC values at the
      boundary (Exported GC Objects, the type checks of every reference type, i31 numbers, odd values as
      boxed host words) with the two collectors tracing each other (cross-heap cycles collected); the JS
      string builtins and imported string constants (compile options); all of it in workers too
- [x] WPT wasm/jsapi on the host: 1002 of 1061 (the rest: type reflection, shared memories, ESM
      integration's module source, getArg's index conversion); the 3.0 spec's js-api copy 1058 of 1062
- [ ] Type reflection (tentative): the type() methods of Memory, Table, Global and Tag, the "minimum"
      descriptor member, WebAssembly.Function (Exported Functions would become its instances)
- [ ] Exported GC objects and Exceptions of a store object shared by a window and its dedicated worker
      take the prototype of the realm that wrapped them first (Tags, Memories and the like have a cache per
      worker realm now)
- [ ] Shared memories (threads: a SharedArrayBuffer over the memory, atomics) - now a TypeError
- [ ] Instances, memories and their JavaScript objects freed when unreachable (they live as long as the
      agent's store; the caches are strong)
- [ ] Compile off the page thread (compile and compileStreaming compile in a task on it now) and cache
      compiled modules; ESM integration (import of .wasm modules)
- [ ] Watch hCaptcha's proof of work after a click on the OS (webbrowse cannot click into frames): its
      speed under the interpreter, and that a long one does not hit the 10 s slow script limit
- [ ] Free instances, functions and tags when nothing refers to them (now they live as long as their store;
      only GC heap objects are collected)
- [ ] Faster memory64 and non-zero memory accesses (generic operations now) and inline struct/array
      field accesses in the interpreter loop
- [ ] Shared memories and threads, stack switching and the other post-3.0 proposals
- [ ] Faster SIMD (whole-vector operations instead of lane loops); caching compiled modules

- [ ] sh's line editor scrolls a line longer than the terminal sideways instead of wrapping it, and the
      line stays scrolled after Enter (only its tail is left on the screen)
- [ ] Terminal: box drawing joins (sqlite3 -box): the double rule under a header runs through the vertical
      lines instead of meeting them

## Tooling

- [x] `make test`: boot headless in QEMU, fail on panic or missing self-test results
- [x] Test disk with one partition per supported file system
- [x] System disk (ext4, FPOSROOT) built from the userland without root rights
- [ ] Continuous integration running `make test`
- [ ] GDB helper script (load symbols, break on panic)
- [ ] Suspend: a cancel handshake when a processor fails to freeze (the
      "not suspending" path leaves its FreezeRequested set, so it would
      freeze later and never be woken)
- [ ] Rare hang under TCG (about 1 run in 10, seen twice): during the sound tests
      two threads (sh creating a process, tone writing to /dev/audio) spin in
      CpuRelax with the other processors idle. The hang dump now prints the
      kernel return addresses on the spinning stack: catch it again and follow
      them
- [ ] Rare boot hang under KVM: the SSH test once saw no shell prompt within
      180 s (it then passed 11 runs in a row); the serial log was lost, so
      catch it again
- [x] Self test "exited threads did not release their stacks"
      (TestThreadExitAndCleanup) under load: it counts kernel stacks
      (KernelStackCount) and waits up to two seconds for the cleanup
- [x] Incremental kernel builds no longer keep units compiled against an old
      interface (scripts/invalidate-stale-units.py removes the users,
      direct or not, of a unit whose interface or inline code changed)
- [x] Input test: a look at a program's log waits for its own command's
      marker (type_and_wait_for_marker), not an earlier identical one
- [ ] LCL test: test_debugger once did not reach its breakpoint in the IDE
      under heavy host load; catch it again

## Native Free Pascal

- [x] FPC targets of our own, x86_64-freepascalos and aarch64-freepascalos,
      as patches against 3.2.2 (toolchain/fpc); the userland compiled for
      them (code identical to the borrowed linux target)
- [x] The internal ELF linker writes position independent executables (no
      binutils needed on x86-64)
- [x] ppcx64 / ppca64 and the fpc driver as FreePascalOS programs, with
      fpc.cfg and the units on the system disk (units in libraries marked by
      ppumove, linked shared with -XD)
- [x] In the guest: hello, several units, a library (linked and loaded at
      run time), userland tools against libcoreutils/libcryptography, and the
      compiler compiling itself
- [x] fcl-process (TProcess, pipe streams) for FreePascalOS
- [x] Tests: a coretest line (compile and run in the guest), native-fpc-test
      on the host
- [x] AArch64 in the guest: GNU as and ld for *-freepascalos from the
      binutils port (ports/devel/binutils, on the system disk with the C
      toolchain; also on x86-64 for C work); the coretest line compiles and
      runs a program there, and skips without /usr/local/bin/as
- [ ] An `as`/`ld`-free AArch64 (an internal assembler and ELF linker for
      AArch64 are only in FPC trunk)
- [ ] Express it as a port once the ports framework lands (ports/, pkg)
- [x] Free Pascal's packages for Lazarus (toolchain/fpc/packages): fcl-base,
      fcl-xml, fcl-json, fcl-image, fcl-res, fcl-registry, fcl-extra,
      fcl-net, fcl-db's and fcl-web's base, fcl-passrc, fcl-js, fcl-process
      with simpleipc on local sockets, paszlib, hash, regexpr, chm,
      fcl-fpcunit, rtl-extra (sockets, serial), rtl-generics, rtl-console
      (crt, keyboard, video on the terminals), fpmkunit and fppkg knowing
      the target; make fpc-packages-test
- [x] Lazarus taught the target, lazbuild built for and running on the
      system (ports/devel/lazarus, docs/Lazarus.md); a coretest line builds
      a LazUtils project with it
- [x] Smart linking (-XX) with units in libraries; GetEnvPChar of an empty
      variable (compiler patches 0006, 0007)
- [ ] fpcmake knowing the OS (Lazarus is built with lazbuild instead of its
      Makefiles, so nothing needs it yet)
- [x] lnfodwrf and exeinfo for FreePascalOS (CallGetModulePath), so projects
      built with -gl (new Lazarus projects' debug modes) compile and show
      line numbers
- [ ] The mouse in terminals (xterm mouse reports) for rtl-console's mouse
- [ ] TDbf (fcl-db's dBase files) on the system's file locks; rtl-extra's
      printer once there is printing
- [x] The LCL widget set over libwindowing/libcontrols
      (lcl/interfaces/freepascalos, lpFreePascalOS, the target's default;
      docs/Lazarus.md): the loop, handles as native controls, device
      contexts on libdrawing, a TWS* class for every LCL class; samples
      lclcontrols, lclpaint, lclpages, lclmenus, lclmdi, lcllists,
      lclsynedit; make lcl-test with HEAP_CHECKS=all
- [x] fpcres on the system (lazbuild links programs with forms); heaptrc
      (-gh) of the system's own; ParamStr(0) from CallGetModulePath;
      GetTempDir, GetAppConfigDir and GetUserDir as on Unix
- [x] The Lazarus IDE (lazarus, startlazarus) built (build-ide.sh) and running:
      designer, editor, inspector, build and run, code tools on the units'
      sources in /usr/share/fpcsrc/3.2.2 (stage-sources.sh), AnchorDocking
      installed (off); in the Start menu (Development) and on the desktop;
      test_ide
- [x] A debugger for the IDE: FpDebug's FreePascalOS classes on the process
      control calls, LazDebuggerFp the IDE's default (breakpoints, locals,
      watches, Evaluate/Modify, call stack, stepping, exceptions, Pause,
      Stop, attach); FpDebug fixes (DWARF 2 ref_addr in position
      independent programs, the console thread's end, thread-safe AVL
      nodes); test_debugger
- [ ] Lazarus IDE: docking polish (empty dock headers, small first window;
      DockedFormEditor), Build Lazarus (needs make and the IDE's sources),
      a precompiled LCL instead of compiling it into ~/.lazarus on the first
      build
- [ ] LCL widget set: input methods, drag and drop between programs
      (LM_DROPFILES), ScrollWindowEx moving pixels, bottom-up DIB sections,
      GetDIBits and raster operations other than inverting, MDI children's
      icons and taskbar entries, variable-height items in list box columns,
      TOpenGLControl
- [ ] FpDebug on AArch64 (needs its classes and the kernel's single steps and
      watchpoints there); DWARF for libsystem (its frames show as addresses)
- [ ] Compiler sources on the system or a package, so `make cycle` can run in
      the guest without an extra disk

## Ports and packages

- [x] Ports tree (`ports/CATEGORY/NAME/port.toml`, patches, files),
      port.schema.json, a licence allowlist (SPDX), ports/README.md
- [x] `scripts/ports.py`: fetch (mirrors, DISTDIR cache), verify (SHA-256,
      size, gpg or Ed25519 signatures), extract, patch, configure, build,
      stage, package, clean, test, info, deps (graph, order, dot), list,
      search, outdated, makepatch, makesum, lint, repo, keygen,
      install-to-image; options and flavours; a build log per port;
      reproducible packages; cookies and rebuilds when a port changes
- [x] Build systems: autotools, meson (cross file), cmake (toolchain file;
      skipped on a build machine without cmake), make, fpc (the
      build's compiler and runtime, as userland.mk), custom, none
- [x] C ports skipped (not failed) while the C toolchain is missing;
      a sysroot per port with its build dependencies' packages
- [x] Packages: tar.zst with +MANIFEST (every file's mode, size and
      SHA-256), +DESC, scripts, licences in share/licenses
- [x] Repositories: INDEX with sizes and SHA-256s, Ed25519-signed
- [x] pkg: install (files or repositories, with dependencies), remove,
      info, list, which, verify, search, update, upgrade, test; /var/db/pkg;
      every check before anything changes, staged files renamed into
      place, everything undone on failure; a lock
- [x] The system disk carries ports/image.list's packages installed
- [x] /usr/local/bin on every default PATH
- [x] Host tests (`make ports-test`, `make pkg-test`), coretest installs,
      verifies and removes a package
- [x] Pascal ports: hello, pkg-selftest, ptop (from the Free Pascal source
      release, with a patch for standard input and output)
- [x] Build and test the C ports once `make c-toolchain` exists: zlib, lua,
      sqlite3 and bash (all status "tested")
- [x] The program loader finds shared libraries in /usr/local/lib after /lib
      (needed libraries and LoadLibrary by a bare name; coretest checks it)
- [x] Ported graphical programs: a package installs a program folder
      (/usr/local/app/NAME/program.info) the desktop and Files list beside
      /app's
- [x] image.list: "PORT with OTHER" (data only with its program) and "PORT on
      PROCESSOR" (lazarus on x86-64's disk only)
- [x] A Pascal port is built again when any of the system's libraries
      changes, not only libsystem (the fingerprint takes every library;
      the ports image made again)
- [x] Doom: games/doomgeneric (window, scaling, keys, sound effects through
      /dev/audio) and games/freedoom (Phase 1 and 2 IWADs in
      /usr/local/share/games/doom); built for x86-64 and AArch64
- [x] Doom: tried on the system (docs/screenshots/doom.png); both ports' status is "tested"
- [x] Doom: music (Chocolate Doom 3.1.1's OPL player and Nuked OPL3,
      GPL-2.0-or-later there, on a driver of our own that mixes the chip into
      the effects' /dev/audio stream, timed by its frames; OPL3 by default,
      OPL2 with snd_dmxoption ""; tools/DoomMusicCheck renders it on the host)
- [ ] Doom: General MIDI music (a soft synthesizer with a SoundFont, or
      native MIDI output) and the Gravis UltraSound's patches (GUS)
- [ ] Doom: the mouse (pointer lock, RequestSetPointerLock, posted as
      ev_mouse events), and an error box when no IWAD is found (I_Error
      only writes to stderr, unseen from the Start menu)
- [ ] Doom: Chocolate Doom (also Heretic, Hexen, Strife, network play)
      or another SDL-based engine once there is an SDL2 port on the display
      server (video, events, audio)
- [ ] pkg: autoremove (packages installed as dependencies nothing needs
      any more), pkg fetch, a progress line while downloading
- [ ] A public package repository with a signing key the system disk carries

## Web engine (libweb)

Part 1 (encodings, HTML parsing, DOM):
- [x] Atoms with the well-known HTML/SVG/MathML names as constants; 16 bit
      namespace ids
- [x] Encoding Standard: labels, streaming UTF-8 / UTF-16LE/BE / single-byte /
      x-user-defined / replacement decoders, BOM sniff, meta prescan, HTML
      encoding sniffing, UTF-8 encoder, UTF-16 offset helpers
- [x] Decoders and encoders for the multi-byte CJK encodings (GBK, gb18030,
      Big5, EUC-JP, ISO-2022-JP, Shift_JIS, EUC-KR) and single-byte
      encoders: form submission and URL queries in the document's encoding
- [x] HTML tokenizer (all states, all 2231 named references, error codes),
      streaming in any pieces
- [x] Tree construction: all insertion modes, adoption agency, foster
      parenting, templates, foreign content, quirks, fragment parsing
- [x] Script hooks: script host at script end tags, insertion point,
      document.write, pause/resume; meta charset changes and restarts
- [ ] The 2025 customizable `<select>` parser changes (the classic "in select"
      modes are implemented)
- [x] Declarative shadow roots (`<template shadowrootmode>`) and shadow trees
      in the DOM (slots, retargeting, composed events)
- [x] Form owners of form-associated elements (the parser's form pointer, the form attribute)
- [x] DOM core: nodes, mutation algorithms with validity checks, Attr nodes,
      ids, live NodeList/HTMLCollection, DOMTokenList, NamedNodeMap, cloning,
      comparison, namespaces, observer hooks, lifetime (references and
      collection)
- [x] Events: EventTarget, capture/bubble dispatch, once/passive, stop flags
- [x] Ranges and StaticRange (live ranges adjusted by the mutation
      algorithms), the document's selection
- [x] NodeIterator/TreeWalker (platform/71-traversal.js)
- [x] MutationObserver on the observer hook (the script bindings)
- [x] HTML fragment serialization, innerHTML/outerHTML/insertAdjacentHTML
- [x] `htmldump`; host test (`make web-test`) with html5lib-format cases
- [ ] Text kept in a document arena instead of one string per node (about
      150 bytes per node today, text included)

Part 2 (style, layout, painting):
- [x] libcss adapter over the DOM (atom map, no per-element allocation),
      document sheets (UA + engine additions, <style>, <link> from the
      resources, user sheets), style attributes, presentational hints,
      top-down styling with the bloom filter, incremental restyle through
      the document observer, change kinds (boxes / layout / paint)
- [x] Resources hook for the loader (`TDocumentResources`: element sheets,
      element images, url() images with `OnImageNeeded`, imports)
- [x] Fonts from /lib/fonts, family matching with generics, weight and
      slant, per-character fallback, measurement cache, DPI-independent
      layout in CSS px
- [x] Box tree: display types, anonymous boxes, ::before/::after/::marker,
      counters and quotes, display contents/none, box reuse on rebuild
- [x] Block layout with margin collapsing, floats and clear, inline layout
      (white space, breaking, alignment, vertical-align, spacing,
      transform), positioning (relative, absolute, fixed; sticky as
      relative), overflow and scroll containers, replaced elements with
      object-fit, flexbox (full algorithm), tables (auto layout, spans,
      captions, vertical-align), incremental relayout of dirty subtrees
- [x] Display list in Appendix E order, raster with damage rectangles
      (backgrounds, gradients, images, borders with radii, shadows, text,
      opacity, rounded clips), hit testing
- [x] `webrender` (/bin and host), `make web-layout-test` with reference
      pages and layout dumps
- [x] Grid layout, basic: templates with repeat()/minmax()/fr/auto-fill,
      areas, line and span placement, auto placement (row/column, sparse),
      implicit tracks, simplified track sizing, alignment, gaps
- [x] Grid: dense packing, first-baseline alignment in rows, named lines
      (repeat(), area -start/-end, "N name", span name), placement before
      the explicit grid, auto-fit collapsing, grid min/max-content widths,
      spanning items raising growth limits
- [x] Grid: subgrid (`Web.Layout.Subgrid`; css-grid/subgrid WPT 42 to
      64 of 128 tests)
- [ ] Grid: last-baseline and column baseline alignment, the full
      intrinsic track sizing algorithm, subgrids in vertical writing
      modes
- [ ] Fixed table layout, collapsing borders, `visibility: collapse`
- [x] Synthetic bold and oblique for faces the system lacks; paint-only
      restyle without relayout
- [x] @font-face loading: TrueType, OpenType (CFF too), collections, WOFF 1
      and WOFF2 (Web.Text.Woff2: Brotli, the glyf/loca and hmtx transforms)
      faces join the font library (Web.Loading.LayoutSink, Web.Text.Woff);
      fonts re-bound in place
- [ ] Bidi and writing modes, shaping beyond kerning (Arabic draws
      unjoined), web fonts per document rather than process-wide,
      ::first-line/::first-letter
- [x] position: sticky (offsets at painting and hit testing time under
      the viewport, when the list is built in inner scroll containers)
- [x] CSS masks (mask-image and friends, -webkit- names, the shorthand),
      composited through the layers' alpha
- [x] :hover/:focus changes restyle only what selectors reading them reach
      (Css.StateInvalidation); the parser nests at most 512 deep
- [x] Transforms beyond translation (scale, rotate, skew, matrix, 3D
      flattened, transform-origin) painted as transform groups, hit
      tested and measured through them
- [x] CSS animations and transitions (keyframes, easing, fill modes,
      iterations, directions, play state; numbers, lengths, colors,
      transforms) run each frame with an injectable clock; animation and
      transition events
- [x] Web Animations (element.animate, KeyframeEffect, Animation's timing
      model, getAnimations, CSSAnimation and CSSTransition) applied in
      styling; shadow trees in styling (:host, ::slotted, ::part, :state,
      scoped sheets, the cascade's context) and the flat tree in boxes
- [ ] Web Animations: composite add and accumulate, replaced animations
      removed automatically; @keyframes and @font-face in shadow tree
      sheets
- [x] Inline boxes split around blocks: positioned inline boxes are
      containing blocks, blocks inside them take their relative offsets
      and are their client rects
- [x] backdrop-filter; filter and backdrop-filter interpolation
- [ ] perspective and preserve-3d, filters, blend modes, clip-path,
      border-image, conic gradients, blurred text shadows
- [x] Scrollbars (the web view's: theme bars for the viewport, thin bars in
      scroll containers)
- [x] Incremental display list updates: a build copies the items of
      boxes not marked changed from the last list (`TLayoutBox.PaintRanges`,
      paint stamps), as Gecko's retained display lists
- [x] Paint damage: paint-only style changes and frames repaint their
      boxes' ink bounds, scrolling moves pixels past fixed and sticky
      boxes (`Web.Layout.Damage`, `Web.Paint.ScrollDamage`); nested flex
      boxes laid out once per level; document.styleSheets kept between
      reads; animations of elements that are not displayed cancelled
- [x] Paint damage after a layout: display lists compared
      (`Web.Paint.ListSignatures`, as Gecko's display-list-based
      invalidation); the backing shared by the web view and webbrowse
      (`WebView.ViewportBacking`); painting never lays out (layout once
      per frame); images that arrive repaint their box
- [x] White gaps scrolling fast while a page loads: the browser's async
      scroll moved a partly caught-up frame by every queued step again;
      it now keeps the target offset and fills with the page background
- [x] Render-blocking style sheets / first paint suppression: head
      sheets (and `blocking=render`) and a body not yet parsed hold the
      first paint, at most 3 s (`Web.Layout.FrameSchedule`)
- [x] Parser insertions batched by time: a layout only the parser made
      due waits up to 120 ms after the last while the document loads
      (Firefox's content.notify.interval); scripts see the DOM at once
- [x] Display list built in full on every change: unchanged boxes'
      items are copied (77% of Amazon's items); the signature is still
      made over the whole list
- [x] The renderer paints only the viewport: it now paints a display
      port of half the view's height above and below, without the fixed
      boxes (a layer of their own that stays put while the browser moves
      the port)
- [x] Sticky boxes drawn apart as layers the browser moves while it
      scrolls the display port (`Web.Paint.StickyLayers`, at most 8;
      sticky boxes overlapped by later content stay in the port)
- [ ] Selections and the caret are missing from a moved port
- [x] Dirty areas merge borders' edge strips into their bounding box:
      areas join only when little is wasted (up to 24, painted in one
      pass over the list)
- [x] The paint image cache checksums every source image on every
      display list rebuild: images carry a serial and a pixel generation
      that canvases and video frames bump
- [x] CSSRule.cssText serialized afresh on every read: a style rule
      keeps it until its declarations or selectors change, a selector
      list its text (serializing 6% of the shop page's samples to 1%)
- [ ] The shop's product page still runs its content process out of
      memory in the 2 GB guest (commit limit 510 MiB): new frames start
      without scripts at 279 MiB (script heap 232), frames stop
      navigating at 371, then EOutOfMemory in a script and status 217.
      On the host the process peaks at 770 MB (995 before the script
      heap work), about 250 MB of it outside the script heap (93
      frames' documents, styles, layout, images)
- [ ] A saved copy of the shop page with its external scripts removed is
      still restyled about 200 times in its first five seconds (1.6 s of
      style, up to 130 ms a time): find what keeps marking it
- [ ] The shop's product page (compare-sites `amazon-product`, 2.1 at
      1280, 2.4 at 400): the search field's placeholder starts 8 px left
      of Firefox's (its padding); capitals at line starts look heavier
      (the fallback for its web font?); the countdown's numbers run 28
      px wider (font metrics); the page never goes quiet under its
      obfuscated script (render times out at 45 s)

Later phases: loading through libhttp, JavaScript bindings (wrappers in
the node's rare data, `TScriptHost`, element interface classes via
`ElementClassFor`).

Part 2, loading side (event loop, fetch, loading, navigation):
- [x] Event loop: task queues by source, microtasks with an engine hook,
      delayed tasks, timers with nesting clamps, animation frame callbacks,
      rendering opportunities, thread-safe posting, WaitForWork
- [x] Fetch layer over libhttp: modes, credentials, destinations, referrer
      policy, CORS with preflight cache, mixed content, HSTS, data:,
      about:blank, file:, MIME sniffing, nosniff, CSP parsed and stored,
      redirects decided per hop, Sec-Fetch-* fields
- [x] Document loading: streaming parse, encoding restarts, text and image
      documents, readyState, DOMContentLoaded/load/pageshow timing, error
      pages, downloads
- [x] Subresources: link style sheets with @import chains, img with
      srcset/sizes/picture (decoded on threads, downscaled), @font-face,
      favicon, link preload, preload scanner, RFC 9218 priorities
- [x] Script scheduling (parser-blocking, defer, async, in-order, modules)
      for a `TScriptExecutor` (Web.Script.PageScripting runs them)
- [x] The layout's resource sink (Web.Loading.LayoutSink): sheets, imports
      of <style> sheets, images with natural sizes, url() images, web fonts;
      host test renders a fetched page
- [x] Navigable with session history: navigate, fragments, back/forward,
      reload, stop, meta refresh, unload events, observer notifications;
      `TWebPage` for embedders
- [x] Host test (`make web-load-test`) with an in-process HTTP server
- [x] CSP Level 3 enforcement: requests by destination with fallback
      lists (frame-src against the embedder), nonces, hashes,
      'strict-dynamic', 'unsafe-hashes', inline scripts, style blocks and
      attributes, event handler attributes, eval/Function/string timers
      (libjavascript's compile-strings hook), form-action, base-uri,
      report-only, securitypolicyviolation events, report-uri and
      report-to with Reporting-Endpoints
- [x] CSP nonce hiding (the element's nonce slot) and nonces passed to
      module imports
- [x] CSP Trusted Types (require-trusted-types-for, trusted-types;
      Web.Fetch.CspTrustedTypes, platform/87-trusted-types.js)
- [ ] CSP: the sandbox directive, workers' own policies
- [x] WebSocket and CloseEvent (the page's channels: libhttp's
      connections in the process, the browser's network service in a
      browser; mixed content, HSTS and CSP connect-src applied)
- [x] WebSocket in workers; WebSocketStream (no network backpressure:
      received messages queue without limit)
- [x] Subresource Integrity: scripts, style sheets and fetch() (bodies
      held until checked; opaque responses fail)
- [x] history.pushState/replaceState (TNavigable.ChangeUrlFromScript)
- [ ] bfcache; popstate's state object across documents
- [x] Form submission from the web view (GET and POST, urlencoded)
- [x] iframes and nested navigables (child navigables, joint session history)
- [x] multipart/form-data and text/plain form submission, POST from
      form.submit(), the form's encoding (accept-charset), Body.formData()
      of multipart bodies
- [x] Animated images decoded as whole frames for the sink, with
      AnimationFrameAt for painters (the web view draws them)
- [ ] Decoding images progressively as they arrive
- [x] blob: URLs for every fetch (the process's blob URL store)
- [x] ORB for no-cors responses, by MIME type and nosniff
- [ ] ORB's body sniffing (JSON and HTML served as other types)
- [x] Lazy @font-face loading driven by layout (Web.Text.LazyFaces:
      faces start when text is first laid out with them, by weight,
      slant and unicode-range)
- [x] The preload scanner scans the parser's unparsed input each time it
      pauses (written text included), then the bytes arriving meanwhile

Script bindings (`Web.Bindings*`, `Web.Script*`):
- [x] WebIDL files and `make-bindings.py`: interfaces, mixins, partials,
      dictionaries, enums, callbacks, typedefs, overloads, constants,
      reflection by extended attributes; tables plus declared routines
- [x] Dispatcher with WebIDL conversions (integers with EnforceRange/Clamp,
      strings, nullable, unions, sequences, records, dictionaries, enums,
      callbacks), brand checks, [SameObject], [PutForwards], [Replaceable],
      [LegacyUnforgeable] on the window, legacy platform objects
- [x] Wrappers: one per node, kept by tree groups through a weak processor;
      events, owned and node-owned objects; bytes per wrapper reported
- [x] Interfaces: EventTarget, Event and the UI events, Node and its kinds,
      Document, DOMImplementation, Element, the HTML element interfaces with
      reflection, collections, DOMTokenList, NamedNodeMap, DOMStringMap,
      DOMException, CSSStyleDeclaration (inline style), Window, Location
      (read only), History and Navigator, TextEncoder/TextDecoder, URL,
      URLSearchParams, MutationObserver, atob/btoa, structuredClone, timers
- [x] Scripts: inline at the parser's script end tags, document.write,
      dynamically inserted scripts, external scripts through
      `TScriptEnvironment.FetchClassicScript`, event handler attributes and
      properties, errors to the console with file and line
- [x] Host test (`make web-script-test`, `JS_GC_STRESS=1` collects often)
- [x] Selectors through the style system's element adapter (hover, focus
      states shared)
- [x] Module scripts through the loader (resolver and fetcher per context)
- [x] Import maps (imports, scopes, prefixes; HTMLScriptElement.supports)
- [x] Import maps in documents written by document.open, inline
      modules at the document's base URL, a module script's load and
      error events after its graph ran, the resolved module set, the
      integrity section, external and whitespace-typed maps, module MIME
      type checks (WPT import-maps 385/399, from 84/168 when the
      data-driven tests could not run)
- [ ] Import maps left: a map that arrives while a module graph loads
      applying to the rest of that graph, CSP for the URL before mapping,
      import map nonces, modulepreload ignoring the integrity section,
      a resolved URL spelled differently in a later map; a module that
      throws is reported in a promise reaction, not during its run
- [x] The event loop's side of `TScriptEnvironment` (Web.Script.PageScripting:
      timers, navigation, history, prompts, cookies, viewport) and the
      loader's `TScriptExecutor`; host test with a scripted page
- [x] ErrorEvent and window.onerror for reported exceptions;
      unhandledrejection (PromiseRejectionEvent)
- [x] rejectionhandled; unhandledrejection skipping a promise handled
      before its task runs (TJsEngine.TakeLateHandledRejections,
      PromiseIsHandled)
- [ ] document.open of a document without its own window
      (createHTMLDocument, DOMParser) and while the document still loads
      (both refused with NotSupportedError); a loaded document is opened
      anew, also when another window writes it
- [x] Event handler scope: the element, its form owner and the document in
      the scope chain (with statements, Web.Bindings.EventHandlers)
- [ ] onerror's five arguments, body/frameset handlers forwarding to the
      window (check what is left)
- [ ] A form element's named access (form.q for <input name=q>, also seen
      through a handler's scope)
- [x] getComputedStyle from the style system; layout answers (offset*,
      client*, scroll*, getBoundingClientRect, elementFromPoint) through
      `TScriptLayout`
- [x] Focus tracking (document.activeElement, Web.Dom.Focus's focusing
      steps from script and the input code)
- [x] AbortSignal for addEventListener's signal option (platform/50-fetch.js)
- [x] The user's wheel and keys do not scroll a viewport whose overflow is
      hidden (body { position: fixed; overflow: hidden } under a consent
      dialog)
- [x] Scroll events: arrows, Page Up/Down, Space and Home/End fire
      `scroll` as the wheel does (done: nothing fired it before, wheel and
      scripts included; every offset change notes its scroller and the
      frame's rendering steps fire one event per scroller,
      Web.Layout.ScrollEvents; WebLoadTest.BrowserFeatures)
- [x] The page's text index never read with a stale display list (done:
      it is current only for the painter's display list version and the
      layout's tree generation, and EnsurePlaces lost its guard against
      a box text shorter than its runs; WebLoadTest.BrowserFeatures)
- [x] docs/architecture/web-engine.md under 1500 lines (done: the script
      bindings are in web-script-bindings.md)
- [ ] CNN's consent dialog: its dim overlay stopped partway down the
      viewport (not reproduced with a page of its own; check on cnn.com in
      QEMU now that the page underneath no longer scrolls). Not checkable
      yet (2026-12-11, KVM, qemu-browser-smoke.py cnn): with 2 GB the
      content process ran out of its 510 MiB (script heap 353 MiB; the
      last allocation a FillShape in painting), and with MEMORY=3G the
      out-of-memory handler ended the browser process itself at 2614 MiB
      resident and committed. Since the frame, image and script heap
      limits the smoke passes in 2 GB and 3 GB guests (2026-12-11). The
      browser-process growth was not reproduced: with scrolls and
      click/Back cycles in a 3 GB guest the browser stayed at 135-157 MB
      resident (by the kernel's policy a browser holding most of memory is
      the right victim, so the growth itself is the bug if it comes back)
- [x] Navigating cnn.com's home to /world and back leaks the first home
      document (3 subtree references, 14 871 nodes; 25-57 MB of heap a
      navigation on the host, webbrowse -m -v lists the live documents);
      not frame views, ranges or the selection. In a 3 GB guest the content
      process grew 490 to 701 MB over click/Back cycles before ending (217)
      (done: a removed subtree moved its references off the old ancestors
      only after the removing steps, and the image loader releasing a
      loaded image in them left a count behind on the page for good; seen
      after a scroll, when the page's script removes cards with loaded images; on
      the host the old home documents are now freed after scroll, click
      and Back cycles; web load test "navigated away")
- [x] Typed arrays: TextEncoder.encode gives a Uint8Array (checked in the
      browser)
- [x] Platform scripts (built-in JavaScript over natives): Performance,
      Storage, fetch/Request/Response/Headers, AbortController,
      XMLHttpRequest, Blob/File/FileReader/FormData, streams, crypto,
      matchMedia, screen, animation frames, idle callbacks, postMessage,
      MessageChannel, BroadcastChannel, IntersectionObserver,
      ResizeObserver, FontFace, CSS.supports/escape, Image/Option
- [x] iframes: about:blank and srcdoc windows in a realm of the parent's
      engine (libjavascript: several realms per runtime)
- [x] iframes with src documents: loading (sandbox, X-Frame-Options,
      frame-ancestors, lazy), layout, painting, input, cross-origin views,
      postMessage across origins; dedicated workers
- [ ] `<object>`/`<embed>` documents; frameset layout; a WindowProxy for
      sandboxed frames without scripts; Permissions Policy (allow)
- [x] reCAPTCHA: MessagePorts between realms (frames of any origin,
      workers), frames by name; the anchor, worker and challenge frame
      handshakes complete (they timed out on the host too: webbrowse
      quit before the 5 and 15 s timeouts); the demo and Google's
      /sorry/ page show the widget without script errors
- [ ] reCAPTCHA under TCG (no KVM): its 860 KB script runs three times
      (page, anchor, challenge frame) and can miss its 15 s handshake
      timeout before the anchor retries; faster script start-up
- [x] Cloudflare Turnstile: events the user agent fires from the
      platform scripts (postMessage, ports, channels, workers, sockets,
      EventSource, XHR, IndexedDB) are trusted (`internal.fire`, the
      dispatchTrusted native); Turnstile drops untrusted messages, so its
      init/extraParams handshake never finished. The demo now completes
- [x] britannica.com painted nothing: script-made scripts were not force
      async, so an ad loader's gpt.js saw `currentScript.async` false and
      document.write wiped the parsed article; external scripts may no
      longer reopen a parsed document (ignore-destructive-writes);
      parsing-blocking external scripts write at their insertion point;
      script-made parsers fetch the scripts written into them;
      document.open takes the opener's URL; a removed iframe's nodes stay
      usable (clarity.js "Illegal invocation"); structuredClone and
      postMessage clone ArrayBuffers, views, Blob and DOMException and
      transfer ports the message refers to (the DataCloneError); TLS
      P-521 shared secrets overran their buffer (c.bing.com); every realm
      shares the platform scripts' text; a frame freed before its parent
      left a dangling pointer behind. compare-sites: 25.6/32.5 -> 17.7/14.7
- [x] britannica.com under the OS ran out of the content process's
      memory limit (status 217): built-ins compiled once per runtime and
      shared by its realms; register stacks pooled per runtime; a removed
      frame's realm freed; past three eighths of the process's committed
      limit new frames start without scripts, past half they navigate no
      more; the script heap collects a quarter of the way to its limit.
      Works in the 2 GB and 6 GB guests (120 s, no crash)
- [x] Binding members made per property on first use (`Js.LazyMembers`: a
      prototype or the global object resolves a missing key from its
      interface's member table; the interface names likewise): a frame
      realm's script heap 808 to 545 kB (native functions 1938 to 782,
      accessor pairs 1310 to 567); britannica.com's script heap peak
      372 to 271 MB in one run (its ads vary)
- [ ] Platform scripts still make about 1430 closures per frame realm
      (224 kB, now the largest part of an about:blank frame): their
      classes' methods could be made lazily the same way (a class member
      table per class site of shared code, kept in the code's constants;
      the prototype keeps the class environment; finishInterface's
      enumerable flag as a table option: `TJsLazyMemberSet.Enumerable`
      and `MakeMembersEnumerable` are there for it). Also the 585 native
      functions of the base JavaScript realm, and a smaller
      TJsNativeFunction (176 bytes; Method, Data2 and HostData rarely
      used)
- [x] Amazon's product page in the 2 GB guest: images without width or
      height decoded at most 2048 CSS pixels a side, font files mapped,
      getComputedStyle's unstyled styles kept; then frames that do not show
      (no box, zero size, hidden, or 2.5 viewports away) are not styled or
      laid out and drop their images, off-screen images over 64 kB drop
      their pixels after 2 s and decode again from the kept file when
      near, web fonts added once a process (family, weight, ranges, FNV
      hash of the file), a site's hiding sheet parsed once a process,
      functions of 64 characters or more compiled lazily, and script heaps
      collect before growing by a third of what is left under the process
      limit. The smoke passes (2026-12-11, KVM, 2 GB): frames start
      without scripts at 214-227 MiB (heap 155-169), navigate no more at
      304-351 MiB. Host -t 90 VmHWM: amazon 733 to 696 MB, britannica
      1415 to 1264, cnn 616 to 598, youtube 470 to 433, wikipedia 117 to 114
- [ ] Content blocking: every document still builds its own rule index of
      the generic and site sheets (about 290 kB a document; 9.4 MB on a
      page of 32 frames)
- [ ] Images dropped off screen decode again synchronously on the main
      thread when they come near; url() background images are never dropped
- [ ] Bytecode of functions that never run is kept (only the lazy
      compilation threshold was lowered, 160 to 64 characters)
- [ ] Compiled code and sources dominate a big page's script heap
      (britannica.com's main page: TJsCode 37 MB, sources 20 MB): compile
      function bodies lazily more often, keep Latin-1 sources in one byte
      per character
- [ ] britannica.com: the load event often never fires (hundreds of ad
      fetches still open after 40 s; one task of DoubleVerify's script
      took ten seconds sorting the frames for each lookup by name, fixed:
      the load event now comes at about 47 s, after 27 s of script, the
      page thread busy so long that fetch heads are handled seconds late); the document is 1568 px wide at a
      1280 px viewport (`.global-nav-top-bar`'s scrollable overflow; the
      nav categories inside overflow: hidden sliders reach the header's
      scrollWidth); an Amazon ad frame shows its markup's script text
- [ ] Cloudflare challenge loop reported on britannica.com in Tuxcat: not
      reproduced (from this network Cloudflare serves the article, with
      its precursor script, to webbrowse and Tuxcat alike; the Turnstile
      test sitekey passes on the host). Candidates for when a challenge
      can be observed. Done meanwhile: cross-site frames get partitioned
      cookies through the network service, Partitioned (CHIPS) and state
      partitioning, frames with a cross-site ancestor are cross-site for
      SameSite, and an Alt-Svc switch keeps the address family
- [ ] Cookies: a compromised renderer can still claim a cross-site
      request is a top-level navigation (Lax cookies sent, not shown);
      the network service should check navigations against the frame
      tree it is told about. WebSockets from the network service count a
      cross-site frame's socket to the top site as same-site
- [x] Turnstile: the widget's success mark (inside its nested frame) was
      not painted: inline SVG kept the picture of its first layout after
      any change in its subtree (attributes, styles, animations of the
      svg or its shapes; a replaced box was only laid out again), and
      drew the svg element's opacity twice (its box and libsvg);
      WebLayoutTest's CheckInlineSvgChanges
- [x] reCAPTCHA image grid showed three identical rows: atomic inlines
      and floats got an indefinite containing height, so a tile's
      `top: -100%` was dropped (block flow passes its definite content
      height to inline content now)
- [x] WebAssembly (decoder, validator, interpreter, the JS API):
      hCaptcha's proof of work (hsw.js) is instantiated and its checkbox
      completes (its getcaptcha requests carry the proof; see libwasm)
- [ ] hCaptcha froze the browser on the OS after clicking the checkbox
      (not reproduced on the host: webbrowse does not route the pointer
      into src frames)
- [x] webbrowse: pointer input into src frames (hit tested through
      frames as the web view does; events in the frame's coordinates)
- [x] hCaptcha's demo (2026-12): the challenge never showed and the widget
      asked getcaptcha again about every second. Followed with --preload
      (postMessage, JSON.parse and caught rejections in the challenge
      frame) and compared with Firefox: image tasks (image_label_binary)
      show and work; tasks with `vlas` in their request config
      (image_label_area_select) load each tile as a video (canPlayType
      for WebM VP9/VP8, else MP4, then loadedmetadata), and the media
      element's every source fails as unsupported, so the frame reports
      challenge-error and asks for another task until it gets an image
      task or gives up ("Failed to setup task: 0 / 2"). Not a message,
      origin, geometry or observer difference
- [ ] Media elements that play: hCaptcha's video tasks need a video
      element that fetches a WebM (VP8/VP9) or MP4 resource, reports its
      metadata (videoWidth, videoHeight, duration, loadedmetadata,
      canPlayType from the registered decoders), plays muted and can be
      drawn into a canvas (drawImage with the current frame); libmedia's
      demuxers and libvideo's decoders exist, the web engine's media
      element (platform/79-media-elements.js) fails every source
- [x] webbrowse: `location` read before a realm's document is attached
      raised an access violation (seen from `--preload`): the location
      readers take a missing document or navigable as about:blank (not
      reproduced since; --preload on hCaptcha's demo and on frames made,
      removed and remade reads every realm's location)
- [x] hCaptcha's challenge showed no selection on clicked tiles and
      looked translucent: CSS transitions in an iframe's document never
      moved on (only the top-level layout was advanced each frame), so
      the tile's badge fade and shrink and, on Imperva's challenge page
      (the widget in a frame), the challenge's fade-in stayed at their
      start; also its z-index 9999999999999 was rejected (integers are
      clamped now), its checkbox label sat low (inline-block baselines
      skip tables) and Imperva's widget was not centred (width:
      fit-content)
- [ ] hCaptcha on the OS: confirm by hand that a clicked tile shows its
      check mark and the challenge is opaque (verified on the host only
      with a reproduction of hCaptcha's markup and a real click into a
      local frame, not in the live widget)
- [ ] pokemon.com behind Imperva: the engine's user agent gets the
      challenge page, so the site itself was not compared with Firefox;
      compare it once a person has passed the challenge (the cookie)
- [x] Fieldset legends: render the first legend over the top border
      with a gap in the border (hCaptcha's demo form)
- [ ] Fieldset's groove border in ButtonBorder drawn darker than
      Firefox's
- [x] Range/Selection (window/document.getSelection, selectionchange,
      tied to the web view's selection), the CSSOM (document.styleSheets,
      sheets, rules, insertRule appended rules indexed at once,
      constructable sheets, adoptedStyleSheets)
- [x] Shadow DOM interfaces (ShadowRoot, attachShadow, slots, slotchange,
      composedPath, getHTML and setHTMLUnsafe), custom elements (registry,
      [HTMLConstructor], reactions, upgrades, customized built-ins,
      ElementInternals with form-associated custom elements,
      CustomStateSet), the Fullscreen API and the Pointer Lock API
- [x] Synchronous XHR (a nested pump that runs only the request's
      deliveries: TEventLoop.RunMatchingTask, TFetcher.TaskServesJob)
- [ ] Selection.modify, delegatesFocus in the focusing steps
- [x] DOMParser (text/html), SVGElement/SVGGraphicsElement/SVGSVGElement,
      document.open/write/close outside the parser, Location's setters,
      HTML's cloning steps (scripts that ran, control values), isTrusted
      kept for the engine's events, unhandled rejections on the console
- [x] Event lifetime: engine events released, not freed (the DuckDuckGo
      crash); events hold only node targets
- [x] Pascal exceptions raised inside the interpreter loop (by built-ins)
      become JavaScript errors at the faulting instruction (Run catches
      them around RunLoop; EJsError throws the original value; webcontent
      logs the back trace); JavaScriptTest's TestPascalExceptions
- [x] Brotli and zstd content codings (Accept-Encoding offers gzip,
      deflate, br and zstd)
- [ ] Google search: the challenge runs (its token equals Firefox's for
      the same inputs) but Google sends this engine to its CAPTCHA page
- [x] A cheaper interface object: members made per property on first use
      (`Js.LazyMembers`; see above)
- [x] html5test.co runs to its score (273 of 588; Firefox 547): HTML-like
      comments after white space, images outside the document (pending
      activity keeping their listeners), image natural sizes and
      complete, resolved width/height in getComputedStyle, input value
      sanitization with valueAsNumber/valueAsDate/stepUp/stepDown,
      fieldset.elements, EventSource, PointerEvent and pointer capture,
      ClipboardEvent and DataTransfer's string data, access keys, table
      colspan widths, the preload scanner's double fetches
      (docs/html5test-gaps.md)
- [x] IndexedDB 3.0 (databases and versions with upgradeneeded, blocked
      and versionchange, object stores with key paths and key generators,
      indexes with unique and multiEntry, every cursor direction,
      continuePrimaryKey and advance, key ranges, getAll/getAllKeys,
      transactions with auto-commit, commit(), abort and their events)
      on a storage service (Web.IndexedDb.*) in the browser process
      (IPC 340-342; refuses other sites' origins; private windows in
      memory; a file per origin; quota) or in the program; structured
      serialization to bytes (Blob, File, typed arrays, Map, Set, Date,
      RegExp, BigInt, errors, cycles); navigator.storage (estimate,
      persist, persisted); the Cache API on the same service; available
      to dedicated workers; html5test storage 35/35
- [ ] IndexedDB follow-ups: a storage format that writes only what
      changed (the service writes an origin's whole file), eviction of
      best-effort origins under disk pressure, the persistent-storage
      permission's state following persist(), getAllRecords() and
      IDBRecord (IndexedDB 3.0 editor's draft), structuredClone and
      postMessage moved onto the same serializer (ArrayBuffer, typed
      arrays, Blob), the OPFS (navigator.storage.getDirectory)
- [x] Canvas 2D (CanvasRenderingContext2D complete: paths and Path2D
      with SVG path data, transforms, fill rules, strokes with dashes,
      caps and joins, linear/radial/conic gradients, patterns, shadows,
      globalAlpha with every compositing operator and blend mode, clips,
      text with fillText/strokeText/measureText from libfont's outlines,
      drawImage, ImageData, the filter property), toDataURL and toBlob
      (PNG, JPEG, WebP), OffscreenCanvas (also in workers, transferable),
      ImageBitmap and createImageBitmap, bitmaprenderer, DOMMatrix;
      canvases shown through the layout's image providers
      (html5test: canvas 24 of 25, offscreen 3 of 3; 300 of 588)
- [ ] Canvas: imageSmoothingQuality (always bilinear), display-p3 and
      float16 colour spaces, the canvas element's own computed font and
      colour for relative font sizes, currentcolor and direction:
      inherit, a GPU path, hit regions (addHitRegion, dropped by the
      standard)
- [x] html5test: custom elements, shadow DOM, Web Animations, the
      Fullscreen API, Pointer Lock (364 of 588 with WebSocket and CSP)
- [ ] The html5test gaps (docs/html5test-gaps.md has them by size):
      custom elements, shadow DOM, Web Animations, media playback and
      Web Audio, the Fullscreen API, file inputs with FileList and
      multipart uploads, foreignObject, relative
      media playback and Web Audio, file inputs with FileList and
      multipart uploads, SharedWorker, foreignObject, relative
      positioning of inline boxes,
      designMode/execCommand, date and time pickers
- [x] Workers (html5test 273 -> 284; 336 merged with IndexedDB and
      Canvas): service workers (register, update,
      unregister, install/activate with waitUntil, skipWaiting,
      clients.claim, fetch interception of navigations and controlled
      clients, the Clients API, messages both ways, navigation preload),
      caches shared with the pages' storage service, SharedWorker,
      BroadcastChannel across the process,
      MessagePorts between heaps (message links), worker agents on
      satellite event loops; registrations kept by the browser
      (IpcOriginDataLoad/Save 343-344); WebLoadTest.Workers and a
      web-platform-tests subset (wpt-workers.html)
- [x] Access violation in TJsShape.Find after a frame was removed: a
      detached realm is still traced while its code runs (a frame that
      removes its own iframe), and closed frames' listeners, timers,
      handlers, messages, module results and jobs no longer enter it
      (TJsRealm.CanEnter); frames-closing.js and TestDetachedRealm
- [x] crypto.subtle.digest raised a range-check error when the web
      library was built with -Cr: the SHA compression functions now wrap
      without range checks; a -Cr -Ct WebScriptTest under JS_GC_STRESS
      passes, and platform.js checks SHA-1/384/512, empty input and views
- [ ] Workers left: module shared and service workers (dedicated
      module workers are done), push messages and notifications
      (needs a push service), Background Sync, openWindow/focus (need
      notification clicks), WindowClient.navigate resolving to the new
      client, dedicated/shared workers as service worker clients, one
      shared or service worker per site across content processes, update
      checks of imported scripts
- [x] web-platform-tests on the host: `make wpt` (tools/WptRun; WPT's own
      `wpt serve` from a checkout in ~/Downloads/sources/wpt, test domains
      mapped to 127.0.0.1 and WPT's CA trusted in the host client only,
      each test a webbrowse session of its own, several at once, results
      against tools/WptRun/expectations). The curated set
      (tools/WptRun/curated.txt, 10370 tests, about 36 minutes at -j 32)
      went from 210570 of 501210 subtests (42.0%, 3322 tests passing) to
      223986 subtests passing (3716 tests); without /encoding (whose form
      and URL tests now finish and count over a million subtests) from
      74.4% to 79.2%. Per directory, subtests passing at the baseline ->
      now: dom 87.6 -> 88.3%, html/dom 86.0 -> 89.9%, html/webappapis
      54.9 -> 74.3%, html/browsers 22.4 -> 26.4%, html/semantics/scripting-1
      56.0 -> 56.3%, url 85.5 -> 85.7%, encoding 7.6% -> 1.7% of many more
      (18387), xhr 59.6 -> 60.9%, fetch/api 60.3 -> 69.0%, FileAPI 66.9 ->
      67.0%, streams 25.3 -> 26.5%, webstorage 96.0%, IndexedDB 77.9%, workers
      49.6 -> 50.6%, webmessaging 72.3 -> 73.3%, websockets 50.6 -> 64.3%,
      eventsource 80.9%, uievents 41.7%, console 29.9 -> 91.6%, hr-time
      63.9 -> 74.8%, performance-timeline 28.4 -> 57.5%, user-timing
      58.5 -> 83.5%, css/cssom 64.9 -> 65.7%, css/cssom-view 36.7 ->
      41.2%, shadow-dom 24.1 -> 92.8%, custom-elements 73.3 -> 76.7%,
      selection 97.2%, WebCryptoAPI 2.0%, compression 0.8 -> 32.7%,
      wasm 0.8% -> 99.6% of 138458 (381 of 535 tests) with libwasm merged
- [x] WPT reftests in tools/WptRun (rendered at 800x600 by webbrowse
      children under the same caps, compared as wptrunner does: chained
      references, fuzzy allowances, reftest-wait, Ahem installed as a
      user font) and the CSS layout set `tools/WptRun/layout.txt` (15037
      tests; css-writing-modes only its 107 horizontal tests). Reftests
      passing went from 3460 to 6282 of 12139 (28.5% -> 51.8%), subtests
      from 41.6% to 46.3%. Reftests passing per directory, baseline ->
      now: CSS2 margin-padding-clear 2.2 -> 91.5%, positioning 9.2 ->
      75.2%, tables 28.7 -> 83.4%, floats-clear 12.6 -> 76.6%, floats 46.0
      -> 68.5%, linebox 12.6 -> 79.6%, normal-flow 48.3 -> 84.1%, borders
      31.2 -> 77.7%, backgrounds 42.3 -> 86.6%, box-display 36.7 ->
      78.3%, text 63.0 -> 69.5%, visudet 42.1 -> 50.0%, visuren 50.0 ->
      67.6%, zindex 22.6 -> 83.9%, abspos 44.8 -> 79.3%; css-tables 39.0
      -> 65.1%, css-position 31.0 -> 40.1%, css-sizing 22.5 -> 35.6%,
      css-display 33.3 -> 52.9%, css-flexbox 41.7 -> 59.5%, css-grid 19.3
      -> 27.0%, css-backgrounds 47.7 -> 52.3%, css-values 32.4 -> 44.6%,
      css-text 25.8 -> 27.0%, css-overflow 24.0 -> 26.0%, css-inline 21.7
      -> 21.9%, css-box 0 -> 4.8%, css-writing-modes 2.9%. The fixes:
      XHTML through the XML parser (CDATA style sheets, UTF-8), borders
      snapped to device pixels, prefixed SVG elements, the initial
      containing block, anonymous tables, table-layout: fixed,
      border-collapse, formatting contexts beside floats, aspect-ratio
      (docs/Architecture.md "Validating layout against the test suite
      and Gecko")
- [ ] Rendering against Firefox, ranked by what the December 2026 audit
      found on common sites (docs/architecture/web-layout-testing.md, "Rendering
      audit against Firefox"); done there: whole-pixel normal line
      heights, url() relative to its sheet, floats beside a line's
      content, boxes of a passing style replaced, viewBox-only SVG sizes,
      extra table width to auto columns. Left, largest first:
  - [x] Table widths between the columns' minimum and maximum in
        stages (percentage, fixed, then auto columns) as Gecko's
        guesses do, not every column interpolated at once (done:
        Web.Layout.TableColumns, with percentage columns, merged empty
        columns and empty tables; css-tables 172 to 197 passing)
  - [x] Form control intrinsic sizes as Firefox's: text inputs (20
        characters of the font), textareas (cols and rows), buttons,
        meter, progress, range, colour, checkboxes 14 px (done: see
        web-layout-testing.md, "Rendering audit against Firefox")
  - [x] Selects as wide as their widest option with Firefox's 18 px
        arrow at the right edge (done: Web.Layout.FormControls)
  - [x] List box selects (multiple, size): rows, size rows high, a
        click selects (done; selected rows highlighted with SelectedItem)
  - [x] Paint damage race: with an option:checked rule in the user
        agent sheet, a page's text is at times painted twice when an
        image arrives (line-height-006, margin-collapse-013 reftests)
        (done: the painter kept its list when an update laid boxes out
        again without moving the display list version - an image's or
        control's attribute, a text zoom - and now builds again when the
        tree generation moved; a text box whose processed text changed
        is stamped so its old items are not copied; the rule is back)
        showing their rows; file and date inputs as Firefox lays them
        out (done: list boxes, file inputs, date/time widths, control
        baselines); textareas in a monospace font below 16px
  - [x] A details element with no summary gets HTML's default
        "Details" summary
  - [x] Legacy presentational sizes: `<font size>` steps and `<hr>`
        (done: hr's size, noshade and color mapped as Firefox maps
        them; font sizes 1 to 7 and relative steps already matched)
  - [x] Generic monospace at the medium size is 13 px, as in Firefox
        and Chrome, not 16 (done in libcss: `FamilyIsMonospace`)
  - [ ] Media: a player whose video cannot play keeps the poster's
        ratio (YouTube's watch page is 16:9 here, 4:3 in Firefox)
- [ ] Layout gaps the reftests show, by failing tests: css-grid (1300
      reftests: subgrid, baseline alignment, abspos in grid, intrinsic
      track sizing, alignment); css-text (1190: text-transform,
      hyphenation, white-space and line breaking details, tab-size,
      text-indent, letter/word spacing); css-overflow (line-clamp
      standard property, scroll markers, text-overflow strings,
      overflow-clip-margin); css-inline (text-box-trim, initial-letter,
      alignment-baseline, baseline-source); css-sizing (aspect-ratio for
      replaced and flex/grid items, stretch, contain-intrinsic-size,
      intrinsic percentages of replaced elements); css-flexbox (abspos
      children, intrinsic sizes, aspect-ratio items, percentage
      heights); css-box margin-trim; collapsed borders'
      corner ownership (dashed, dotted and the 3D styles now drawn);
      vertical writing modes (css-writing-modes, CSS2 floats vertical)
- [ ] WPT gaps, by size: SubtleCrypto beyond digest
      (generateKey, importKey, sign, encrypt, CryptoKey; libcryptography
      has the primitives for TLS); worker scopes reuse the
      window's interfaces, so errors the window's natives and platform
      scripts throw are the window's TypeErrors (instanceof fails in
      .worker, .sharedworker and .serviceworker variants); streams:
      transferring streams through postMessage, TextDecoderStream and
      TextEncoderStream as their own interfaces (not TransformStream
      subclasses); in XHTML documents innerHTML and
      insertAdjacentHTML still serialize and parse as HTML (not XML),
      the XML parser does not put template contents in their fragment,
      and :link/:target differ (dom/nodes, domparsing xhtml tests);
      CharacterData with lone surrogates (DOM strings are UTF-8);
      importing a module from a blob: URL; the bfcache and
      origin-keyed agent clusters (html/browsers); window named
      properties for form, img, embed and object by name and as
      collections; ARIA enumerated reflection and element references;
      SharedArrayBuffer

## Web view and browser

- [x] libwebview: TWebView (event loop on the GUI thread, backing surface
      with scroll moves, theme scroll bars, hover/active/focus states,
      CSS cursors, links with dispositions, selection and copy, find,
      zoom with the display scale, forms, context menu, prompts, console)
- [x] Browser (/app/browser): tabs, address bar with URL detection and a
      search URL setting, back/forward/reload/stop/home, bookmarks bar and
      menu, history and about pages, downloads to ~/Downloads, find bar,
      zoom, settings (home page, search URL, HTTP/3, JavaScript); in
      test-input
- [x] Web view: KeyboardEvents to the page, a text editor in fields
      (caret, selection, word moves, clipboard, input events, implicit
      submission, change on blur); values in the DOM's control state
- [x] Editing without libcontrols (WebView.FieldEditing) and a fuzz test
      typing into a page that replaces its fields under the editor
      (WebLoadTest.Editing); elements held across click and submit events
- [x] No crash selecting text after scrolling (Wikipedia's Linux article):
      the pointer path holds what it fires events at and looks boxes and
      places up again after them (WebView.PageSelection); triple click,
      mousemove while pressed, dblclick, autoscroll, the wheel during a
      drag; sticky and transformed text selected where it is shown; a
      pointer fuzz test (WebLoadTest.Pointer) and webbrowse pointer steps
- [x] DOM: TreeWalker, NodeIterator and NodeFilter (document.createTreeWalker,
      platform/71-traversal.js)
- [x] Web view: selecting text inside frames (same-process frames: a
      selection of the frame's own, copied and drawn clipped to it)
- [x] Web view: a field's selection drawn and made with the pointer
      (press, drag, double and triple press), the bars of inner scroll
      containers dragged and pressed (WebView.Engine.InnerBars.inc)
- [x] Web view: drag and drop through the view: files onto file inputs,
      text and links in and out with the HTML drag events
      (WebView.DragEvents), composition events through SetComposition
      (WebView.Composition)
- [ ] Web view: no OS input method calls the composition API yet; only
      one drag event during a drag, no drag image, dragend's dropEffect
      always copy
- [x] Web view: lazy images load near the viewport (top-level document;
      a frame's at its load event)
- [x] Web view: lazy images of frames near the viewport
      (WebView.LazyImages), animated images drawn frame by frame with
      repaints of just their boxes, paused off screen, prefers-reduced-motion
      (ReducedMotion; no browser setting yet)
- [x] Web view: printing to PDF (print media, @page size and margins,
      pagination at forced breaks and between lines, vector output with
      subset fonts, links, headers and footers; WebView.Print*)
- [ ] Printing: break-*: avoid between boxes, orphans and widows, named
      pages, @page :first and margin boxes, fragmented borders and
      backgrounds, repeated table headers, print-color-adjust, shrink to
      fit; print settings kept only for the session
- [x] Browser network service: a renderer that ends is torn down off
      the IPC thread (`WebView.ContentTeardown`: its network part, whose
      fetch threads may sit in a lookup, connect or handshake, and the
      reaping), so a crashed renderer no longer holds up the others
- [x] Cancelling a fetch that is looking a name up, connecting or in a
      TLS handshake stops it at once (`Http.ConnectAborts`: the DNS waits
      and the connect race look at it every 50 ms, the handshake's socket
      is shut down)
- [x] TLS: the record layer has a write lock of its own (records, alerts
      and a KeyUpdate's answer with its key switch); TlsTest.Concurrency
- [x] Web view: what the Firefox 3.6 chrome needs - session history lists,
      going several entries at once and session restore across processes,
      find with wrap and match count and highlight all, Page Info, context
      menu details, images off, text-only zoom, No Style, the encoding
      override, pop-up blocking (window.open), private browsing, offline,
      the cache's size, cookies and their policy, connection security and
      the trust store's certificates (protocol version 2)
- [ ] Web view: a WindowProxy for windows window.open made (it returns
      null); text zoom, No Style and the encoding override in frames;
      connection security of HTTP/3 connections; Page Info of frames
- [x] Browser laid out and used as browsers were before they hid their
      menus: the full menu bar (File, Edit, View, History, Bookmarks,
      Tools, Help, with their access keys and shortcuts; hidden, Alt shows
      it), customizable Navigation and Bookmarks toolbars (palette, icons
      or text, small icons), Back and Forward with their history, the
      location bar (site identity and its pop-up, star and its panel,
      suggestions from history and bookmarks as you type), the search bar
      with an engine menu (none chosen until the user picks one), tabs
      under the toolbars (scroll arrows, list of tabs, drag to reorder,
      drag out to a window, context menu), status bar, find bar with
      highlight all and wrap messages; Options (Main, Tabs, Content,
      Applications, Privacy, Security, Advanced), Library, Downloads
      window (pause, resume, cancel, retry, open, show in folder), Page
      Info, Page Source, Error Console, Clear Recent History, Manage Search
      Engines, bookmark folders, tags and keywords, several windows,
      private browsing, session restore with recently closed tabs and
      windows; host test (make browser-test) and test-input checks
- [x] Browser: File > Print (Save as PDF; the system has no printers),
      Page Setup and Print Preview; window.print()
- [x] Feeds: RSS and Atom shown as a preview page (Web.Feeds.*), sniffed
      from XML types
- [ ] Browser: spelling, add-ons, update checks and forgery reports (stubs); the
      saved-passwords list is never filled (no form capture yet) and is
      not encrypted; the proxy settings, default font and the advanced
      JavaScript switches are kept but not applied; Import from HTML
- [x] Browser: a dragged-out tab moves its live page to the new window
      or onto another window's tab strip (no reload; controls move between
      windows through WindowChanged)
- [ ] Browser: Restore Session page after a
      crash (the session is restored at once); per-site pop-up and image
      exceptions
- [x] webbrowse (make webbrowse): the engine on real sites from the host
      (PNG, layout, DOM, console, network log, phase times, memory, hover
      timing, a sampling profiler, a watchdog with stacks)
- [x] Wikipedia (Main Page, articles, search, en.m redirect) loads and
      renders: grid minmax(0, 1fr), sticky contents, masked icons, no
      crash on resize or on a layout before the first bytes; bounded HTTP
      and decode threads; slow layouts throttled in the web view
- [x] Wikipedia's JavaScript gets past ResourceLoader's compatibility
      check (localStorage, IntersectionObserver)
- [x] www.wikipedia.org no longer freezes the browser: a line that did not
      fit beside its own float placed the float again each time it moved
      down, for ever (the fundraising banner); a float is placed once
- [x] The slow script watchdog: a script (or a chain of promise jobs)
      running longer than 10 s on the page thread is stopped
- [x] CSS animation frames paced by their cost (at most half the GUI
      thread)
- [x] scripts/compare-sites.py: ~27 common pages rendered by webbrowse
      and by Firefox (Marionette) at 1280x800 and 400x800, scored, with a
      smoke test (scrolling, hovering, a drag, typing, links and Back);
      scripts/qemu-browser-smoke.py does the user's part with the real
      browser under QEMU
- [x] Fixes from it: inline element geometry (getBoundingClientRect,
      getClientRects), <center> centring tables, empty lines around a
      block in a link, lazy async arrows, await in async arrows in class
      fields, import maps, module graph and module loader crashes,
      performance.measure, TreeWalker / NodeIterator, unicode-range and
      the fallback font, column flex items' min/max width, calc() in
      media queries, details/summary
- [x] Custom elements (customElements is missing: reddit, MDN's widgets,
      YouTube) and shadow DOM (attachShadow: lit components, archive.org)
- [x] WOFF2 web fonts
- [x] A metric-compatible sans-serif: sans-serif, Arial and Helvetica are
      Liberation Sans (fonts.conf), Times New Roman Liberation Serif,
      Courier New and monospace Liberation Mono
- [x] details: the summary's activation behavior in the DOM (summary.click()
      toggles its details; Web.Bindings.HtmlElements)
- [ ] details: the default summary of a details without one; the name
      attribute's exclusive groups
- [x] details: the toggle event (a ToggleEvent) comes from a task queued
      by the open attribute's changes, one per task (platform/79-details.js)
- [x] A NodeIterator moved when the node it rests on is removed (a live
      Range before the reference node, platform/71-traversal.js)
- [ ] Parse large scripts off the GUI thread (Wikipedia's 790 KB module
      bundle holds the window about 7 s under TCG, half of it parsing)
- [x] YouTube's front page renders (logged out: masthead, guide icons, "Try
      searching to get started"; search results with thumbnails): WheelEvent,
      [CEReactions] for CSS property setters and dataset (Polymer's attribute
      sync recursed endlessly), the viewport taking the body's overflow (the
      page was clipped to nothing), the media element API without playback,
      document.all (Polymer resin hid every guide icon)
- [x] A closed tab's content process is ended by force when it does not end
      within 3 s (a busy page thread); a page's script heap is limited
      (five eighths of the process's memory limit) with an out of memory error
- [x] YouTube with the content blocker: a frame's isolated world (uBO's
      isolated-world scriptlets) kept marking the listeners of the frame's
      freed window once the frame's document went, and the collector
      faulted: every script then got an InternalError (scheduler.js,
      the player) a few seconds in. The world now follows the frame's
      window and closes with it; its WebAssembly agent is its page's.
      webbrowse prints the back trace of such faults
- [x] MSE: a seek into a gap of an ended source (YouTube's player seeks
      back after it called endOfStream(), then appends there) waits for
      the appends instead of ending the reading (the seek landed at the
      end, or stalled ~9 s until the player seeked again)
- [ ] YouTube: video playback. Media Source Extensions are in and the
      watch page plays (AV1 or VP9 in MP4/WebM, Opus) on the host and in
      the system, picture and sound. Some videos (dQw4w9WgXcQ,
      jNQXAC9IVRw) play to the end; popular ones (9bZkp7q19f0,
      kJQP7kiw5Fk, dMH0bHeiRNg) stop after about 30-50 s ("Something
      went wrong"): googlevideo's SABR answers carry stream protection
      status 2 (attestation pending) from the first request and status 3
      (refused) from about 25 s on, then no media. BotGuard (google.com/
      js/th) runs to the end: its program loads in ~250 ms, the snapshot
      is made, /youtubei/v1/att/log returns an integrity token and every
      request from ~7 s carries a 96-byte minted PO token; cold and warm
      loads alike (not a timing race). The same video in a cold headless
      Firefox profile plays 70 s with no stream protection events, so the
      server trusts that client and not this one. Probes BotGuard makes
      that the engine still lacks (webbrowse --missing): CSS properties
      as CSSStyleProperties.prototype accessors (they are answered on the
      wrapper), navigator.userActivation (no user activation tracking),
      deviceMemory, gpu, keyboard, performance.memory. Implement them as
      the specs say (not to pass the check); the decision itself is the
      server's. In the system (2 GB guest) the rest of the watch page
      also stays skeletons while the video plays. Google Fonts serves
      TTF instead of WOFF2 to the engine's user agent (20 MB of YouTube
      Sans per visit)
- [x] YouTube's uBO scriptlets ran in no page: the page's scriptlet script
      did not compile, as jsonpath.fn's `JSONPath` class (no constructor
      of its own) read `function JSONPath() { [native code] }` from
      Function.prototype.toString when the image was built. A class's
      default constructor now has the class's source text; a scriptlet
      script that does not compile is reported
- [x] window.opener, the bar props (BarProp), screen.availLeft/availTop/
      left/top; webbrowse --missing and --reads (what a site probes)
- [x] Media elements play: libwebmedia players (WebM, MP4, Ogg, MP3, FLAC,
      WAV; VP8, VP9, AV1, Opus, Vorbis, FLAC, MP3, PCM) off the page thread,
      frames to the video's box, sound through libaudio with A/V sync on the
      audio clock, ranged HTTP, key frames only out of view;
      `make web-media-test`
- [x] Native media controls (`controls`): play/pause, seek bar with what
      is buffered, time, mute and volume, fullscreen, hover and keys
- [x] canvas drawImage(video) and createImageBitmap(video) (cross-origin
      tainting kept)
- [x] Media Source Extensions: MediaSource, SourceBuffer, SourceBufferList,
      ManagedMediaSource, BufferedChangeEvent; WebM and fragmented MP4
      segment parsers, track buffers, coded frame processing, remove,
      eviction; WPT media-source 428 of 702 subtests on the host
- [x] Memory pressure: `ReleaseMediaMemory` from Web.MemoryPressure, new
      players refused near the process's memory limit
- [x] The canplay/playing pair right after play() (sound priming carried
      across the output's start); a src set right after insertion loads
      once, not twice
- [ ] Media elements, still to do:
  - [ ] MSE: changeType switching between WebM and MP4 parsers,
        audioTracks/videoTracks, MediaSource in dedicated workers
        (MediaSourceHandle), config changes mid-stream (WPT config-change
        tests time out), a src change seen in the same task (media element
        src changes are delivered a task later)
  - [ ] WPT html/semantics/embedded-content/media-elements on the host:
        go through the failures
  - [ ] Amazon product videos are H.264 MP4: they stay unplayable (no
        royalty-bearing codecs); check the tile shows its poster
  - [ ] hCaptcha's video tasks (WebM VP9/VP8 tiles): check the widget
        sets up as in Firefox
  - [ ] texImage2D(video) once WebGL exists
- [x] YouTube's front and watch pages against Firefox (compare-sites.py,
      youtube and youtube-watch): censored calc() results (a NaN aspect
      ratio left the primary column NaN px tall), videoWidth/videoHeight,
      white space runs in flex containers, stretched column flex items
      measured at their width (thumbnails), form controls without a ratio
      (the search box), centred button content, -webkit-line-clamp and
      -webkit-box-orient, text-overflow: ellipsis, shadows and translucent
      text blended like other browsers, mask-composite, the filter property,
      gradients of one color with two positions, getComputedStyle under
      display: none and for pseudo-elements
- [ ] Web Audio (window.AudioContext): YouTube shows its voice search button
      only with it
- [x] Platform features YouTube's scripts look up (webbrowse --missing):
      user activation (navigator.userActivation; window.open, form
      targets, fullscreen and pointer lock gated by it, audible autoplay
      when the host blocks it), the CSS properties as accessors of
      CSSStyleProperties.prototype, navigator.deviceMemory,
      navigator.keyboard (Keyboard Map, Keyboard Lock),
      ByteLengthQueuingStrategy and CountQueuingStrategy.
      performance.memory is Chrome's alone and stays out
- [x] Trusted Types (with HostGetCodeForEval for TrustedScript in
      libjavascript), scheduler.postTask and scheduler.yield with
      TaskController and TaskSignal (yield inherits through the realm's
      continuation data), the whole Streams Standard (byte streams, BYOB
      readers, WritableStream and TransformStream with their writers and
      controllers, pipeTo/pipeThrough; platform/37- to 39-),
      navigator.clipboard over the system clipboard,
      navigator.mediaCapabilities from the media backend's decoders,
      cookieStore, SuppressedError, AbortSignal.any as dependent signals
- [x] navigator.locks (Web Locks, kept by the storage service for all
      of an origin's processes; released when a context or its process
      goes), URLPattern (with \p{ID_Start}/\p{ID_Continue} in
      libjavascript), navigator.mediaSession on the browser window's
      taskbar thumbnail buttons, CryptoKey and all of SubtleCrypto (RSA
      signing, OAEP and key generation added to libcryptography)
- [ ] More of what those scripts look up, standard and missing, by how
      often: document.hasStorageAccess, Notification; scheduler.yield
      inheriting across frames and through timers and
      requestIdleCallback
- [ ] Web Cryptography: Ed448 and X448, the modern algorithms draft
      (ML-KEM, ML-DSA, ChaCha20-Poly1305, SHA-3), CryptoKey in
      structured clone (postMessage, IndexedDB), compressed EC points
- [ ] Media Session: a tab audio indicator and media keys for the
      browser (neither exists yet); artwork on the taskbar thumbnail;
      seek actions from the thumbnail's progress
- [ ] The browser's setting for audible autoplay: plumb it to
      TPageScriptExecutor.AudibleAutoplayBlocked through the web view
      and the content process (allowed until then)
- [x] @font-face in `<style>` sheets is loaded (DocumentSheets asks for a
      sheet with @import or @font-face; the loader hears when an inline
      sheet or rule is retired: OnSheetObjectRetiring); WebLoadTest's
      render checks
- [x] getComputedStyle: display of flex and grid items is blockified in the
      computed value (Css.StyleCompute, BlockifiesChildren); WebLayoutTest
- [ ] getComputedStyle: top/left/right/bottom of positioned boxes are not
      resolved to px
- [x] filter: drop-shadow()
- [x] filter: url() references (SVG filter elements of the document)
- [ ] text-overflow: the start side value, and ellipses in right-to-left
      lines; line clamping over block children (only a clamped box's own
      lines are counted)
- [ ] A web font's TrueType face looks condensed next to the installed one
      at text sizes (the autohinter's blue zones from Google's Roboto v51
      TTF): seen on YouTube's title when the web face was matched first
- [x] Inline style serialization of colours matches browsers (keywords as
      written, lowercased; hex and hsl() as rgb()); checked in WebScriptTest.
      overflow-x/y computed values: visible becomes auto and clip hidden
      beside a scrolling axis (Css.StyleCompute)
- [x] innerText skips what is never rendered (script, style, noscript,
      template) and gives br as a line break
- [x] innerText from the layout (Web.Layout.RenderedText): author CSS's
      display: none and visibility, closed details, white space as
      rendered, text-transform, block, paragraph, cell and row separators
- [ ] Wikipedia's TOC and menus as with JS (check in the browser)
- [x] DuckDuckGo: typing in the search box (suggestions from /ac/), Enter,
      the results page (main and html.duckduckgo.com/html/, whose late
      sheet now restyles), later searches; no crash (released events,
      translations of transforms,
      z-index auto layers, computed shorthands, positioned boxes not left
      due, for-of over Map iterators, lone surrogates in case mapping)
- [x] DuckDuckGo: following a result on the main results page (its hidden
      /post3.html iframe, then /l/ to the site); html.duckduckgo.com's
      results follow too
- [x] window.getSelection (DuckDuckGo's result clicks no longer log an
      error)
- [x] Transforms beyond translation (scale, rotate, skew) in painting and
      hit testing; CSS animations and transitions in the web view's frames
- [x] Large pages in QEMU need the kernel's growable address-space region
      table (1024 regions run out on Wikipedia's Linux article): done by
      the region tree (65536 regions by default); Wikipedia's Linux article
      loads and scrolls to its end under a wheel storm in QEMU (KVM, 2 GB)
- [ ] Interruptible style and layout (a first layout of a long page is one
      piece of work on the GUI thread)
- [x] Browser process model: pages in content processes (/bin/webcontent),
      process per site (registrable domain), libwebipc (typed messages in
      pieces over channels, WebIpcTest), frames through shared sections
      with damage and acknowledgements, an IPC thread and a network
      service in the browser (cookies, storage, local files and about
      pages refused to other sites' processes, HSTS), cross-site
      navigations moving the tab, async scrolling of the last frame
- [x] Crashed tab page with Reload, "not responding" bar with Wait and
      Stop (pings, repeated watchdog stops), about:crash, about:kill,
      about:hang; dialogs modal per tab
- [x] Kernel process restrictions (ProcessLimitRestrictions: no sockets,
      no file writes, reads only under /lib and /etc, no processes, no
      ports, no control of others; inherited, never lifted); renderers
      sandboxed, memory-limited, background ones first to go when memory
      runs out
- [ ] Out-of-process iframes (cross-site frames still render in their
      embedder's process; plan in "Browser process model")
- [ ] A separate network process; storage events across processes
- [x] getComputedStyle and layout metrics from the web view's layout
- [x] 4chan's boards: for...of over HTMLCollection (indexed collections
      iterate as arrays), thumbnails no longer covered by posts once an
      icon loads (escaping floats never skipped; block-in-inline float
      edges), quote previews, catalog; initMouseEvent for DuckDuckGo
- [x] The renderer's frames on the browser's side apart from the control
      (WebView.RemoteFrames, bounded sizes) with a fake-renderer test;
      a wheel storm in the pointer fuzz
- [ ] Fast wheel on Wikipedia reported "Access violation" in QEMU: not
      reproduced (KVM and TCG wheel storms with resizes, scroll-bar drags,
      PageDown/End, hovering; host loops); webcontent prints
      "webcontent: input failed: ..." with a back trace to look for.
      Tried again 2026-12-11: webbrowse wheel storms during the load
      (lazy images, --every-frame, a resize after), with hover moves at a
      small viewport, and the KVM smoke run (wheel, hover, drag, clicks):
      no fault
- [x] Named access on the Window object (an element's id as a global;
      embed, form, img and object by name, collections for several),
      the document's (HTMLDocument's named getter, a name map in the DOM)
      and a form's (its controls by id or name, RadioNodeList, form[i])
- [ ] A form's past names map (a renamed control stays reachable by its
      old name)
- [x] Margins of blocks inside an inline box collapse with each other
- [x] Web view: range inputs as sliders (pointer and keys), meters and
      progress bars drawn at their values, pointer events with pointer
      capture before the mouse events, mouseenter and mouseleave,
      clipboard events before copy, cut and paste, Alt+Shift access keys
- [x] Web view: date, month, week, time and datetime-local pickers, a
      colour picker, a file chooser for input type=file (multiple,
      accept filters, files dropped on it), input.files, FormData and
      multipart/form-data and text/plain submission

## Content blocker

See docs/architecture/content-blocking.md.

- [x] libcontentblocking: uBO's static network filter engine (full
      EasyList/ABP syntax and uBO's extensions, every network option,
      `$badfilter` per unit, `!#if`, line continuations), filter images
      matched in place and mapped shared; uBO's request data test (4 of
      249134 requests differ, ~7 us a request)
- [x] Requests filtered in main fetch (every destination, redirects) and
      WebSocket handshakes; `$document` exceptions; default lists
      compiled at build time onto the system disk with licence notes
- [x] Element hiding: generic sheet shared per process, specific sheet per
      page, `$generichide` / `$specifichide` / `$elemhide`
- [x] Procedural cosmetic filters (`:has-text()`, `:upward()`,
      `:matches-css()`, `:remove()`, `:watch-attr()`, `:others()`...)
      applied natively, re-run in a batched task after DOM changes
- [x] `:xpath()` (libweb's XPath 1.0, Web.Dom.XPath, also
      document.evaluate) and `:matches-prop()` (the page's script
      properties)
- [x] HTML filters (`##^`) on the response before parsing;
      `##^responseheader()`
- [x] Scriptlets: uBO's scriptlet library read from its sources at build
      time, injected at realm creation before page scripts in every
      frame; trust rule and `#@#+js()` exceptions
- [x] Scriptlets with `>>` (ancestor frames in the same process)
- [x] Isolated-world scriptlets: uBO's `world: 'ISOLATED'` scriptlets run
      in the page's isolated world (Web.Script.IsolatedWorlds: a realm of
      its own over the same DOM, with its own wrappers)
- [ ] Isolated worlds: no CSSOM objects or canvas contexts there, no
      requestAnimationFrame, a frame's world sees itself as top
- [x] Redirect resources (uBO's `web_accessible_resources` in the image,
      served as data: URLs) and `$redirect` / `$redirect-rule` priorities
- [x] Response modifiers: `$csp`, `$permissions`, `$header`,
      `$removeparam`, `$urlskip`, `$uritransform`, `$replace`
- [x] `$popup` / `$popunder` at window.open and links opening a new tab
- [x] uBO's opener-tab popunder logic: a pop-up and its opener watched
      for ten seconds after each move, the blocked one closed
      (Browser.PopupWatch)
- [x] Collapse blocked images and frames (display:none)
- [x] Shrink the image (27 MB to 9.4 MB with the default lists, resources
      included; matching 5.4 us a request)
- [x] Dynamic filtering: uBO's dynamic rules and precedence, per-site
      switches (no popups, no cosmetic filtering, no remote fonts, no
      scripting), trusted sites, temporary rules with commit and revert,
      kept in the profile; the policy sent to content processes
- [x] `no-large-media` at the response (Content-Length) with uBO's
      click-to-load placeholder, and `no-csp-reports`
- [x] Browser UI: toolbar button with the blocked count and a uBO-like
      pop-up (power switch, counts, domains, switches, dynamic filtering
      grid with save and undo); element picker and zapper with a live
      preview; logger window; dashboard (settings, filter lists, My
      filters, My rules, trusted sites, backup, restore, reset); the
      switch in Options > Content
- [x] The grid scrolls when the page used more domains than fit; a zapper
      history (undo)
- [x] The pop-up's power switch clicks (it was a bare control that never
      did) and offers uBO's reload button after a change; a trusted tab's
      frames get no scriptlets or response filters (`TestSiteTurnedOff`)
- [x] Runtime list fetching and updates through libhttp following
      `! Expires:` (non-redistributable lists only this way), lists added
      by address; a user image recompiled on a thread and given to
      content processes for new pages
- [x] A QEMU run of the browser with blocking on (BBC News: the badge,
      pop-up, grid, logger, picker and dashboard)

## Media: AV1 video (libav1)

- [x] libav1 (`userland/lib/av1`): the AV1 decoding process written out
      from the specification, tables generated from its sources
      (`make-tables.py`)
  - [x] OBUs, sequence and frame headers, operating point 0, frame
        size changes and reference scaling, show_existing_frame, error
        resilience and switch frames, forward key frames
  - [x] Every coding tool: partitions to 4:1, intra (directional with
        angle deltas and edge filters, smooth, Paeth, filter intra, CfL,
        palettes, intra block copy), inter (motion vector prediction with
        temporal candidates, OBMC, local and global warp, compound
        average, distance, wedge and difference weighted, inter-intra),
        transforms of every size and type, lossless, quantizer matrices,
        segmentation, delta q and loop filter
  - [x] Deblocking, CDEF, superres, loop restoration (Wiener and
        self-guided), film grain synthesis
  - [x] 8, 10 and 12 bits; 4:2:0, 4:2:2, 4:4:4, monochrome
  - [x] Tiles on several threads, post filters by rows (`Av1.WorkerPool`)
  - [x] `make av1-test`: aomenc (each tool and format), SVT-AV1 and rav1e
        streams bit-exact against aomdec, on one thread and four, with a
        coding tool coverage report, the same streams in WebM, MP4,
        Matroska and OBU files through libmedia, damaged streams refused
        cleanly; `av1check` and `mediaplay -k` on AV1 WebM in coretest
  - [x] libmedia's AV1 `TVideoDecoder` (`Av1.MediaDecoder`)
  - [ ] Faster: SIMD (SSE2/AVX2, NEON) inline assembly for the inter
        filters, inverse transforms, CDEF and the deblocking filter, with
        the Pascal loops as the fallback; frame-parallel decoding
  - [ ] Large scale tile decoding (Annex D, tile list OBUs)
  - [ ] Streams with intra-only frames and short reference signaling
        (the code follows the specification but no test stream has them;
        the host encoders do not produce them)

## Planned: driver model (loading only the drivers the machine needs)

Today every driver is compiled into the kernel and `Io.Startup` calls each
one's initializer in turn (`InitializeAhciControllers`,
`InitializeE1000Adapters`, ...); each scans for its own hardware. Options,
in the order they would be built:

- [ ] **A. Match tables and a device manager (first step, small).** Every
      driver declares what it drives: PCI vendor/device or class/subclass,
      USB class/vendor/product, ACPI `_HID`/`_CID`, device tree
      `compatible` strings, platform names. The buses enumerate devices
      once and a device manager (an NT "Plug and Play manager"-like role)
      binds each device to the best-matching driver, calling the driver's
      `AddDevice`/start routine only for devices that exist. Removal and
      hot plug (USB, PCIe hot plug, Thunderbolt later) go through the same
      path. Drivers stay compiled in, but nothing initializes for absent
      hardware, and boot order follows device dependencies instead of a
      fixed list.
- [ ] **B. Loadable driver modules (the main step).** Drivers built as
      separate kernel modules (relocatable ELF or shared objects linked
      against an exported kernel interface with versioned symbols),
      kept in `/lib/drivers/` with a small `.info` manifest each (name,
      version, match IDs, load group: boot / system / on demand,
      dependencies). The build generates a match index; the device
      manager loads a module the first time a matching device appears and
      can unload it when its last device goes. Boot-critical drivers
      (storage and the file system holding /lib/drivers, the display)
      come from the boot image (the ESP or the RAM disk) so the root
      volume can be reached; everything else loads from disk.
      Needs: a stable kernel driver interface (versioned), a module
      loader with relocations and symbol resolution, signature checks
      (optional, Ed25519 as for packages), `driverctl list|load|unload|
      info`, and Task Manager / sysinfo showing devices and their drivers.
- [ ] **C. User-mode drivers (later, for isolation).** Selected classes
      (USB HID, audio, printers, scanners, some network cards) run as
      processes: the kernel maps the device's MMIO/ports into the
      process, forwards its interrupts as events, and restricts DMA
      (IOMMU when available). A crashing driver is restarted without
      taking the system down. The process restrictions added for the
      browser sandbox are a starting point.
- [ ] Recommendation: A now, then B with A's match tables as the
      manifests' content, then C for classes where a crash matters more
      than speed.

## Media (libmedia)

- [x] libmedia: frame records (`Media.Frames`, the contract with the video
      libraries), tracks and packets, the demuxer and decoder classes, the
      video decoder registry, `ConvertFrameToBgra` (BT.601/709/2020, SMPTE
      240M, FCC, identity; limited and full range; 10/12-bit)
- [x] Containers: WAV (RIFF, RF64, extensible), native FLAC (seek table,
      bisection), Ogg (Vorbis, Opus, FLAC; chained; granule timing;
      bisection seeking), Matroska/WebM (lacing, header stripping, unknown
      sizes, cues, DiscardPadding, CodecDelay), MP4 (sample tables, edit
      lists, fragmented MP4 read as it is appended), MP3 (ID3, Xing/LAME
      gapless, VBRI, seeking)
- [x] Audio decoders: PCM, FLAC (bit exact, MD5 checked), Vorbis (within
      2e-7 of libvorbis), Opus (SILK, CELT, hybrid, multistream; RFC 8251
      vectors with exact final ranges), MP3 (MPEG-1/2/2.5 Layer III, ISO
      11172-4 full accuracy)
- [x] Resampler (polyphase Kaiser windowed sinc), channel mixer (BS.775
      downmix), conversion to the audio devices' sample kinds
- [x] `mediaplay`: playback on the audio device, `-i` track info, `-k`
      decoding checksums (per video frame once a video library registers)
- [x] `make media-test` (host, fixtures from ffmpeg/flac/lame at build
      time) and a coretest line
- [x] libvideo: VP8 (RFC 6386) and VP9 (profiles 0-3, 8/10/12-bit,
      4:2:0/4:2:2/4:4:0/4:4:4, tiles, superframes, scaled references,
      intra-only and show-existing frames) decoders, bit exact with libvpx;
      VP8 partition rows and VP9 tile columns and loop filter rows on
      worker threads; registered with `Media.VideoDecoders` and linked into
      mediaplay (`-k` checksums WebM/MP4 VP8/VP9 video); `make video-test`
      (vpxenc streams, WebM/MP4 through libmedia, damaged streams, the
      libvpx test vectors when present) and a coretest line
- [x] Register libav1's decoder with `Media.VideoDecoders.RegisterVideoDecoder`
      and link it into mediaplay (and the Media Player)
- [ ] libvideo: frame-parallel VP9 decoding (the next frame's rows as
      their references' rows finish) and row-parallel decoding of
      single-tile VP9 streams (parsing and reconstruction apart);
      SIMD (FPC inline assembler) for the 8-tap filters, transforms and
      loop filters (now about a fifth of libvpx's speed single threaded)
- [ ] `Media.Frames`: a layout for 4:4:0 (VP9 profile 1/3); such frames
      say pl420 with full width chroma planes
- [x] libav1's decoder registered (`Av1.MediaDecoder`) and linked into
      mediaplay: `-k` gives per-frame checksums of AV1 in WebM, Matroska,
      MP4, IVF and OBU files (`Media.Ivf`, `Media.ObuStream`)
- [ ] MP3 Layers I and II; Vorbis floor 0 and MP3 intensity stereo / mixed
      blocks checked against streams that use them (no host encoder writes
      them); Theora timing in Ogg; mfra-based MP4 seeking; zlib-compressed
      Matroska frames
- [x] The Media Player (`mediaplayer`, laid out and behaving as the
      classic single-window players: menu bar, video, seek bar, controls,
      status bar, docked playlist and information panels, full screen with
      controls that hide, the classic keys, zoom and frame modes, aspect
      override, on top, recent files, favourites, folders, drag and drop,
      M3U playlists with shuffle and repeat, remembered window place and
      positions, Options (Player, Playback, Keys, Audio), Properties, audio
      and text subtitle tracks, rate); file associations and the Start menu
      (Multimedia);
      `make apps-test` and scripts/test-media-player.py
- [x] libmedia's player pipeline: demuxing and decode-ahead threads over
      packet queues, the audio-mastered playback clock, frame scheduling
      with drops and key frame skipping, a scaling YUV converter, playlists
      and M3U; the kernel's audio streams pause, discard and report their
      latency; the display server's full screen
- [x] Decoding audio ahead in a thread of its own while playing (mediaplay
      and the Media Player share Media.AudioDecodeAhead)
- [ ] The browser's HTMLMediaElement / MSE on libmedia's pipeline
- [ ] Media Player: picture subtitles (PGS, VobSub) and ASS styling,
      pitch-kept rate changes (a time stretcher), chapters and the Navigate
      menu's chapter list, a seek preview, A-B repeat, saving a frame as a
      picture, dragging panels to other sides, capture devices

## Planned: 3D graphics (OpenGL and Vulkan)

- [x] **Kernel GPU interface**: a DRM-compatible graphics framework
      (docs/Graphics.md): card and render nodes, buffer objects, fences,
      sync objects, PRIME, a job scheduler, KMS with atomic commits, flips
      and vblank, the display emulation; Linux's DRM ioctls (Abi.Graphics*);
      Sys.Graphics, Sys.Kms, the display server on KMS, the libdrm port;
      virtio-gpu (2D) on it; make graphics-logic-test, test-virtio-gpu.py
- [x] AMD driver (amdgpu, translated from Linux): Navi 2x, Navi 3x (RDNA3:
      Navi 31, 32, 33) and Navi 4x through the probe, common, PSP and a
      first KMS form over the GOP's pipes; make amdgpu-logic-test; built,
      not yet run on the cards (stages behind amdgpu.stage)
- [x] Intel driver (Iris Xe, Gen12): display takeover with flips and vblank,
      DMC, the render and copy engines with execlists, the i915 render
      node with EXECBUFFER2; make intel-gpu-test; not yet run on the laptop
- [ ] GPU drivers, what is left: results from the real cards; AMD stages 3,
      5, 6 and 8 (IH ring, SMU, GMC, GFX/SDMA with MES) and DC modesetting;
      Intel full modesetting, RC6/RPS, preemption; virgl and venus on
      virtio-gpu; Mesa's radeonsi/RADV and iris/ANV (see docs/Graphics.md)
- [ ] Laptop platform (docs/architecture/laptop-platform.md), what is left:
      check on the Framework Laptop 16 that the EC is found at E00h and
      answers (HELLO, version, charge limit 3E03h), that the charge limit
      holds, the fans' duty and auto, and the memory map's battery against
      ACPI's; the Intel Framework models' Microchip MEC controller (EMI
      ports, the ECMT AML mutex shared with the firmware); the power
      button as a system key on the desktop (now the kernel shuts down at
      once); Bluetooth in airplane mode (no Bluetooth stack yet); the media
      keys for a media player in the background (only the active window
      gets them); an ACPI video Notify (0x86/0x87: firmware's own
      brightness keys) followed; keyboard modifiers kept across keyboards
      (a control key event carries none); suspend from the lid tested on
      the machine; the backlight from the Intel display driver (BLC_PWM)
      registered as a backend; the battery's charge limit on non-Framework
      laptops (Linux's charge_control_end_threshold through ACPI WMI or
      vendor methods); hibernation on lid close
- [ ] AMD on the Framework Laptop 16 (docs/architecture/amd-laptop-graphics.md):
      the stage-1 power-off's cause from a real log (amdgpu.stage=1; the
      live image now keeps its log on the stick's ESP); posting an
      unposted discrete GPU (an ATOM interpreter for asic_init); runtime
      D3cold (ATPX/_PR3) for the idle RX 7700S
- [ ] Phoenix (Radeon 780M) display, what is left after the carve-out,
      AUX/DPCD/EDID, the eDP connector, DPCD and DMCUB-ABM backlight:
      loading DMCUB when the firmware did not (dcn_3_1_4_dmcub.bin through
      PSP 13.0.4's ring on the processor's PSP, windows 0-7 set up as
      dmub_srv_hw_init does); the display clocks through SMU 13.0.4's
      messages (DISPCLK/DPPCLK/DCFCLK, clk_mgr dcn314); DC's mode setting
      for other modes than the firmware's (OTG/OPTC timing, DPP scaler,
      MPC, OPP, DIO stream encoder, DCCG pixel clock, HUBP/DCHUBBUB
      watermarks) and eDP/DP link training (Drivers.IntelDpTraining's
      algorithm could be shared), panel power sequencing (DMCUB's
      VBIOS LVTMA commands), PSR; USB-C DisplayPort outputs the firmware
      did not light (DP alt mode through the USB-C PD controller and the
      PHY); hotplug interrupts (the IH ring on an APU); a system
      brightness path (a backlight device and the brightness keys: none
      exists yet; SetAmdPanelBrightness is ready for it)
- [ ] Phoenix (GC 11.0.1) acceleration for Mesa's radeonsi/RADV: GMC/GART
      in system memory (no VRAM beyond the carve-out), the IMU, RLC and
      MES bring-up through PSP 13.0.4 (TMR in the carve-out), power gating
      through SMU 13.0.4, then the Navi 3x GC 11 engine paths (gfx,
      compute, SDMA 6.0.1) and the amdgpu uAPI; VCN 4.0.2
- [x] Boot log on the live installer image: kept on the stick's EFI
      system partition (\FreePascalOS\logs), let past the memory overlay
- [x] **libgl / libvulkan via Mesa**, software rendering: the ports
      graphics/mesa (26.3.1: llvmpipe, softpipe, lavapipe) and devel/llvm
      (23.1.6, LLVM's libraries for the system); EGL's native platform
      and a Vulkan WSI backend (`VK_FPOS_window_surface`) for the display
      server's shared-memory windows, `<freepascalos/windowing.h>` (the
      protocol for C); gldemos (gltest, glgears, vkcube) on the system
      disk. See docs/Architecture.md "OpenGL, OpenGL ES, EGL and Vulkan
      (Mesa)".
- [ ] Mesa, what is left: a Vulkan loader (the Khronos loader, taught
      `VK_FPOS_window_surface`; programs open libvulkan_lvp.so
      themselves today); vsync'd presentation and frame pacing
      (the swap interval and FIFO are accepted and ignored); zero-copy
      presentation (a window surface per swapchain image, or the
      renderer drawing straight into the section); the shader cache
      (disabled: needs a cache folder policy); GPU buffers and
      virgl/venus on the kernel's graphics framework, then the hardware
      drivers. Pascal bindings (OpenGL and Vulkan headers for FPC) so
      Pascal programs can use them.
- [ ] Display server: GPU-composited windows (optional; keep the CPU path),
      a way for a window's content to be a GPU buffer, and vsync'd
      presentation.
- [ ] WebGL in the browser on top of libgl (later).
- [x] Demos: glxgears-like and vkcube-like programs (gldemos: glgears,
      vkcube; gltest checks EGL and three GL APIs headless, a coretest
      line runs it on llvmpipe and softpipe).
- [ ] Conformance subsets (piglit / VK-GL-CTS pieces) run in QEMU, later
      with virtio-gpu.

## Planned: installer image

- [x] The installer image (`make installer-image`, build/ARCH/installer.img):
      a UEFI USB image whose system volume (FPOSLIVE) runs a live session,
      the kernel option `live` sending every write to the medium into
      memory (Io.BlockOverlay, Io.LiveMedium) and leaving the machine's
      disks unmounted; the live user logged in by itself, the installer
      started by the desktop (Desktop/StartupPrograms, `liveinstaller`)
      and an "Install FreePascalOS" icon; a text mode whose console
      offers `setup`; the image.list packages and the ESP files kept on
      it for the installer; xz-compressed in the releases with a
      checksum; `make installer-image-test` (docs/architecture/installer-image.md)
- [ ] Installer image leftovers: a hybrid ISO (needs xorriso or a
      native El Torito writer: the build host has neither; the USB image
      boots from DVD-sized sticks), an SD image for the Raspberry Pi
      (`make pi5-sd-image`'s boot partition with an AArch64 live volume
      as its system image and `live` in cmdline.txt), an AArch64 build of the image, the
      overlay's pages given back when files are deleted (discard into
      the overlay), and copying the live medium to memory whole (`toram`)
      so the stick can be pulled.
- [x] The installation from a plan, shared by both front ends
      (libinstallation, docs/architecture/installer.md): guided "erase
      disk" (GPT, a 256 MiB ESP and an ext4 system partition, laid out
      like the shipped disks) and manual partitioning (create, delete,
      resize within the file system's bounds, format ext4 / FAT32 /
      exFAT, the ESP, the system partition, mount points by PARTUUID in
      /etc/fstab), previewed before anything is written; the copy of the
      running system (modes, owners, times, attributes, links, hard
      links), the ESP files, settings (time zone, host name, keyboard,
      language, region), the user (home, password, wheel, automatic
      login; root's password or none), packages from the live cache or
      the repositories, the UEFI boot entry (Sys.BootEntries) or the
      removable media path, a log kept on the new system
- [x] The installed system finds its own volume: `rootpartition=GUID`
      in its ESP's options.txt, matched against the GPT unique GUIDs the
      kernel keeps per partition (before the FPOSROOT label); the GUID
      reaches userland in TAbiDiskInformation (`FindPartitionByGuid`)
- [x] `setup`, the text installer: the same steps asked on the console
      (manual partitioning as a command loop over the previewed disk),
      or fully scripted with `setup -y -a ANSWERS`
- [x] `installer`, the graphical wizard (userland/apps/installer):
      welcome and language, region and time zone, keyboard with a test
      field (set live), network (state, the Control Panel's Network
      page), disk (guided or manual over a partition map), user,
      computer name, packages, summary, progress with the log on a
      worker thread, finish with Restart Now
- [ ] Installer leftovers: MBR disks in manual partitioning (only GPT
      is changed now; guided makes a new GPT); swap partitions; the Pi's
      boot partition and config.txt instead of an ESP; a locale system
      that reads Regional/Language and Region (written, read by
      nothing); the installer's own translations; choosing several
      keyboard layouts on the installer's keyboard page (setup and the
      answers take a list);
      Wi-Fi joined from the network page itself rather than the Control
      Panel; the network's time (sntp) set before installing; checking
      free space for packages before pkg runs.
- [x] ext4 group commit: the installer's copy was bound by a journal
      commit per write call (0.5 MB/s on a QEMU disk whose flushes reach
      the host's disk); transactions are now committed together, and
      `make install-test` no longer gives its target `cache=unsafe`.
- [x] Whole disks from user mode: root opens `/dev/diskN`, reads and
      writes at byte offsets, flushes, gets its size, sector size, model
      and flags (control request 600); writes into a mounted volume's
      sectors refused; the partition table read again on request (601,
      refused while the disk is in use) so new partitions appear as
      `diskNpM`; `Sys.Disks` (docs/architecture/disks-partitioning.md)
- [x] A partitioning library (libpartitions: GPT and MBR reading and
      writing, CRC-32s, the backup GPT, 1 MiB alignment, create, delete,
      resize, rename, types, free space, file system probes) with a host
      test against sfdisk (`make partition-test`), and the `partition`
      command; coretest partitions a spare disk and the host checks it
- [x] File systems made in the system: libformatting (ext4 with
      journal, extents, 64bit, flex_bg, metadata_csum; FAT12/16/32;
      exFAT) over image files and `Sys.Disks` disks and partitions, the
      `mkfs` command, `make formatting-test` (e2fsck, fsck.fat,
      fsck.exfat, debugfs, mtools, resize2fs) and
      `make formatting-qemu-test` (mounted by the system's drivers)
      (docs/architecture/file-system-creation.md)
- [x] Resize bounds: how far ext4, FAT and exFAT volumes could shrink
      (moving data, or in place) and grow (in place, or at all)
      (`Formatting.Resizing`, `mkfs --bounds`)
- [x] UEFI variables after boot: runtime services called through a 1:1
      address space of their own on x86-64 and AArch64, CallFirmwareVariable
      (root), the `bootentries` command (list, create on a GPT ESP,
      delete, order, next, activate), `make boot-entries-test` and
      `make firmware-variables-qemu-test` (an entry made, kept by OVMF
      across a reboot and booted) (docs/architecture/firmware-variables.md)
- [ ] File system resize itself: ext4 grow (new groups in the free
      descriptor room, then meta_bg or moving blocks for the
      descriptors beyond `MaximumInPlaceBytes`; resize_inode is not made)
      and shrink (move blocks and inodes out of the groups that go, fix
      extent trees and the journal's place, then cut the groups:
      `MinimumBytes` is what it may need), FAT grow and shrink (sectors
      per FAT and the cluster count within the type's range; moving
      clusters for a shrink below `MinimumInPlaceBytes`), exFAT
      likewise (FAT, bitmap, up-case table positions); then
      `partition resize` calls it.
- [ ] Formatting and firmware leftovers: ext4 with 1 KiB and 2 KiB
      blocks mounted in the system (checked by e2fsck on the host only),
      discarding the whole target before making a file system, mkfs in
      an AArch64 QEMU run, the runtime services' other calls (GetTime and
      SetTime, ResetSystem, QueryVariableInfo for the variable store's
      free space), a scripted AArch64 bootentries test (QEMU_EFI with a
      writable variable store; checked by hand with init=/bin/bootentries).
- [x] A keyboard layout system: 36 layouts as data files from
      xkeyboard-config, four levels, dead keys, a setting with a switch
      list and switching keys for the console and the display server,
      the `keyboard` command, the Control Panel page, the taskbar
      indicator, the installer's functions in Configuration.KeyboardSettings
      (docs/architecture/keyboard-layouts.md)
- [ ] Partitioning leftovers: writing MBR logical partitions (read only
      now), hybrid MBRs, freeing the partition objects a rescan drops
      (kept allocated, as for removed disks), checking against sgdisk
      (not installed on the build host; the tests run it when it is).
- [x] First-boot setup for preinstalled images: the marker
      /etc/firstboot (`make system-disk FIRST_BOOT=yes`, `MarkFirstBoot`)
      or the kernel option `firstboot`; login runs `setup --first-boot`
      on a text console, the session manager runs `installer
      --first-boot` (or a terminal with `setup --first-boot`) before the
      login window (Sys.FirstBoot, Session.FirstBoot)
- [x] The installer's own first-boot mode: `installer --first-boot` and
      `setup --first-boot` are the installation's questions without the
      disk and packages, applied to the running system through
      libinstallation (Installation.FirstBootSetup: the same settings
      and user steps, the time zone, computer name and keyboard given
      to the running system at once, the marker removed);
      `make first-boot-test` drives the graphical one on a
      FIRST_BOOT=yes disk to the new user's desktop
- [x] The installer joined to the installer image: the live medium left
      out of the disks, the live session undone on the installed system
      (Installation.LiveLeftovers: /etc/live-image, /var/cache/installer,
      the live user, the console's and the desktop's installer), the
      boot files from /var/cache/installer/esp, the packages from the
      image's offline repository, the keyboard as a setting (no
      `keymap=`), `liveinstaller --text --answers FILE` for unattended
      installations; `make installer-image-test` installs from the image
      to an empty disk and boots it
- [ ] An "upgrade an existing installation" path in the installer.
- [x] Tests: `make install-test` installs with setup onto an empty disk
      (guided) and beside a kept data partition (manual), checks the
      disks on the host (sfdisk, fsck.fat, e2fsck, debugfs), boots the
      installed system on the same OVMF variables (BootCurrent, the
      user logs in, host name, time zone, keyboard, the data partition
      mounted, the right FPOSROOT chosen with two attached), and drives
      the installer app with the tablet to its summary

## C library and toolchain

- [x] Targets `x86_64-freepascalos` and `aarch64-freepascalos` in binutils
      2.47 and GCC 16.2 (`toolchain/patches`), built by
      `toolchain/build-toolchain.sh` (`make c-toolchain`)
- [x] mlibc 7.0 with FreePascalOS sysdeps (`toolchain/mlibc/sysdeps/freepascalos`)
- [x] libgcc (shared and static), libstdc++ (shared and static)
- [x] PT_INTERP: C programs start in mlibc's `ld.so`
- [x] mmap/munmap with MAP_FIXED, threads on caller-made stacks (180, 181, 185)
- [x] fork (copy on write), exec in place (other threads end first), waitpid (182-184)
- [x] POSIX signals: dispositions, masks, handlers, SIGCHLD, SIGPIPE,
      Ctrl-C/hang-up/TERM as signals, faults as SIGSEGV/SIGFPE/SIGILL (186-192)
- [x] Process groups and sessions, getppid (193-196)
- [x] C test suite and C++ test (`toolchain/ctest`, `make c-test`, a coretest line)
- [x] Both architectures: the toolchain built and ctest passing on amd64
      (KVM) and arm64 (QEMU virt)
- [ ] The C runtime on the Raspberry Pi 5 (built, not tried on the board)
- [x] SA_RESTART (with the POSIX calls that never restart), sigaltstack (stack
      overflows handled on it), sigtimedwait/sigwaitinfo, sigqueue, real-time
      signal queues with siginfo values in order (240-242)
- [x] AF_UNIX sockets (stream, datagram, seqpacket; paths and the
      abstract namespace; socketpair; SCM_RIGHTS, SCM_CREDENTIALS,
      SO_PEERCRED; shutdown, names) (253-258); pseudo-terminal masters as
      one descriptor (/dev/ptmx, /dev/pts/N, posix_openpt/ptsname/openpty)
- [ ] Local sockets: collect sockets passed in messages queued on
      themselves (cycles stay until shutdown); /dev/pts as a directory
      to list
- [x] epoll/inotify/eventfd/timerfd/signalfd (calls 260-269: kernel event
      counters, timer descriptors, signal descriptors, event polls and
      watch groups; mlibc's linux-epoll/eventfd/timerfd/signalfd options
      and its own inotify, without Linux's headers)
- [ ] inotify: IN_OPEN, IN_ACCESS, IN_CLOSE_WRITE/NOWRITE (the VFS reports
      no opens, closes or reads); recursive watches are not wanted
- [ ] epoll: EPOLLEXCLUSIVE wakes every waiter (accepted, not one at a
      time); a nested poll is ready while its ready list is not empty
      (not checked deeper)
- [ ] signalfd reports the signals of the process that made it (after
      fork the child's reads take its own, readiness follows the
      parent's); timerfd: absolute real time timers do not follow the
      clock read again on resume (other processors frozen then)
- [x] Atomic pread/pwrite (250, 251; preadv/pwritev), per-file fsync
      through tagged block cache lines (252), nanosecond file times in
      stat, utimensat and futimens
- [ ] fdatasync skipping metadata that is not needed to read the data
      (it does what fsync does)
- [x] setitimer/getitimer/alarm: all three interval timers in the kernel (248)
- [x] timer_create and friends (REALTIME, MONOTONIC, process and thread CPU
      time; SIGEV_SIGNAL/NONE/THREAD), ITIMER_VIRTUAL/PROF; CPU-time clocks
      from real per-thread times, clock_getcpuclockid/pthread_getcpuclockid (243-249)
- [x] Absolute CLOCK_REALTIME timers follow steps of the wall clock; signalfd
      reads the real-time queues with their values
- [ ] SIGEV_THREAD_ID; thread-directed queued signals (pthread_sigqueue,
      tgkill with a value)
- [x] Clang driver support (`--target=x86_64-freepascalos`, `aarch64-freepascalos`):
      LLVM 23.1.6 patches, `make clang-toolchain`, ctest built by Clang
- [x] msync and mincore in mlibc's sysdeps (CallSyncMemory 214,
      CallQueryMemoryResidency 215); clock_gettime from the clock page
      (AuxiliaryClockPage) instead of a system call
- [x] C ports through the ports tool (config.sub and libtool taught the
      target automatically): zlib, lua, sqlite3, bash tried on the system
- [x] C libraries in Pascal programs: the kernel's loader finds libc.so and
      ld.so in /usr/lib (and a module's DT_RUNPATH), ld.so hosted serves
      libc.so over the kernel and libsystem (toolchain/patches/mlibc/0006-0008,
      hosted-rtld.cpp), every thread's control block is mlibc's Tcb,
      CallCreateThreadStorage (197) and CallGetModuleDetails (276);
      clibtest and sqlitetest (coretest lines) - not yet run on the system
- [ ] C libraries in Pascal programs, the rest: C signal handlers (the
      dispatchers are the Pascal runtime's); thread-local and key
      destructors of C code when a Pascal thread ends (and its key array);
      atexit handlers at the Pascal program's end; RTLD_NEXT precisely;
      versioned symbols (C++ libraries); the AArch64 side built and run
      (the Tcb offsets are checked when mlibc is built for AArch64)

## OpenJDK and Minecraft

What a Java VM asks of the system, and the port: docs/architecture/openjdk.md.

- [x] Fault handlers with a real ucontext (read and write registers,
      resume elsewhere), real si_code/si_addr, floating point state kept
      across handlers, pthread_kill to one thread, mprotect over
      reservations, madvise MADV_DONTNEED/MADV_FREE, writable code memory
      on request, low mmap hints, rlimits, getrusage/times, the main
      thread's stack, sched_getaffinity (ctest "vm support")
- [x] OpenJDK 25 builds: HotSpot's `os/freepascalos` (from os/bsd, no
      /proc) and `os_cpu/freepascalos_x86` (from linux_x86), the make and
      autoconf selections for OPENJDK_TARGET_OS=freepascalos, the class
      library on Linux's sources (epoll selector, inotify WatchService,
      jspawnhelper, the file system provider over the mount table,
      NetworkInterface over getifaddrs and SIOCGIF*), jdk.attach and
      jdk.management; C library: mntent, SIOCGIF* requests, sysinfo,
      iconv, malloc.h, sys/xattr.h, `__xpg_strerror_r`, sysconf's cache
      names, DF_1_ORIGIN; kernel: FIONREAD on pipes
- [x] OpenJDK verified in the guest (make openjdk-test, KVM): java -version,
      threads and virtual threads, the epoll selector, java.net.http to the
      host, WatchService, ProcessBuilder, JNI with direct buffers and
      Unsafe, the file system provider, NetworkInterface with IPv6, Serial,
      Parallel and G1 under allocation, the interpreter, C1 and C2 alone,
      implicit null checks, StackOverflowError; with LWJGL_JAR, LWJGL
      3.4.3's Java side (FFM downcalls and upcalls, native memory)
- [x] `make port-openjdk` end to end from the source archive, and the
      package installed by pkg in the guest with every check run through
      usr/local/bin/java (OPENJDK_PACKAGE=... make openjdk-test); the
      kernel's AT_EXECFN and the dynamic linker's $ORIGIN through links
      fixed for it
- [ ] The openjdk package in a published repository (`pkg install
      openjdk` from the network; about 130 MB, kept out of
      ports/image.list)
- [ ] A jtreg tier1 subset of the JDK's own tests in the guest
- [ ] OpenJDK features left out: JFR (needs per-thread CPU sampling
      signals and /proc-like queries), JVMCI, ZGC (multi-mapping of the
      heap), the serviceability agent (jdk.hotspot.agent: ptrace-style
      access to another process), javax.sound (libjsound needs ALSA: a
      backend on the system's sound instead), AWT with a display (headless
      only: a toolkit on the display server)
- [ ] Kernel extended attributes (getxattr and friends fail with ENOTSUP;
      UserDefinedFileAttributeView needs them), a block device size
      request (BLKGETSIZE64 for FileChannel.size on devices), per-interface
      byte counters (os_perf's network utilization), and the program's own
      path for a running program (readlink of /proc/self/exe; the
      launcher falls back to argv[0] and PATH; the dynamic linker has it
      from AT_EXECFN)
- [ ] FIONREAD on the console (System.in.available() on the terminal
      says 0; pipes and sockets answer)
- [x] Byte-range fcntl record locks with F_GETLK and EDEADLK, nanosecond
      futex/nanosleep timeouts, per-thread affinity and sched_getcpu,
      MAP_SHARED | MAP_ANONYMOUS across fork, sendfile, copy_file_range,
      getifaddrs, membarrier, SO_LINGER and IP_TOS/IPV6_TCLASS, XSAVE/AVX
      state in thread switches and signal records (ctest "vm support",
      "system extras")
- [ ] AVX-512 state (opmask, ZMM): XCR0 bits 5-7 and an image of about
      2.7 KiB in threads and signal records; HotSpot uses AVX2 until then
- [ ] The AArch64 C toolchain built and the ctest "vm support" group run
      there (the sysdeps' AArch64 context code was only syntax-checked)

The native side of Java games (GLFW, SDL 3, the Vulkan loader, OpenAL
Soft, libffi, FreeType, shaderc, SPIRV-Cross, LWJGL's natives) and the
Minecraft launcher: docs/architecture/java-games.md.

- [x] GLFW 3.4 with a FreePascalOS platform (windows, EGL and OSMesa
      contexts, Vulkan surfaces, keys and key names from the layout,
      pointer lock for the disabled cursor, full screen with mode changes,
      clipboard, drops); OpenAL Soft with a backend for the system's sound
      (playback, capture, output monitors); Mesa's EGL swap interval as
      60 Hz pacing; libffi with static trampolines (no writable and
      executable pages); FreeType; LWJGL 3.4.1's natives (core, OpenGL,
      stb, tinyfd); game-libraries-test
- [x] Minecraft launcher (mclauncher): Microsoft device code sign-in, Xbox
      Live, XSTS, Minecraft's services and the ownership check, the refresh
      token alone kept (0600); versions, libraries and assets from Mojang's
      servers checked by SHA-1; java started with the system's natives;
      mclauncher-test on the host
- [ ] Minecraft end to end once the OpenJDK port runs: the launcher's Play
      with an owned account, the game's window, sound, input and
      multiplayer, LWJGL's Java side through the system's natives
      (Platform with os.name=Linux, contextAPI=EGL), and an automated
      guest test of a world loading (with a test account kept outside
      the repository)
- [ ] An Azure application (client id) allowed to use Minecraft's services
      for the launcher: today the player sets one
      (`MinecraftLauncher/ClientId`), as none is built in until Mojang
      approves one for the system
- [x] Minecraft 26.3 and later: SDL 3.4.14 with FreePascalOS video
      (windows, EGL and Vulkan surfaces, keyboard with layouts and text
      input, relative mouse, cursors, clipboard, displays and modes) and
      audio (playback, capture, output monitors) drivers; the Vulkan
      loader 1.4.363 with `VK_FPOS_window_surface`; shaderc 2026.3 and
      SPIRV-Cross; libffi 3.8.3 (call plans); LWJGL 3.4.3's natives (core,
      OpenGL, stb, tinyfd, VMA) in /usr/local/lib/lwjgl/3.4.3, 3.4.1's in
      /usr/local/lib/lwjgl/3.4.1; the launcher starts each version with
      its release's natives; mlibc's scheduling sysdeps (SDL's audio
      thread); sdltest and lwjgltest -v 3.4.3 in game-libraries-test
- [ ] Minecraft 26.3+'s Vulkan renderer on real hardware: tested on
      lavapipe in the guest; the Vulkan swapchain of `VK_FPOS_window_surface`
      on the Intel and AMD drivers once they run
- [ ] Game controllers: joystick and gamepad input in the kernel and the
      display server (USB HID game controllers), then GLFW's joystick
      functions (today the null ones) and SDL's joystick and gamepad
      driver (today the dummy one)
- [ ] A pointer confined to a window without hiding it (GLFW's
      `GLFW_CURSOR_CAPTURED` captures it today); the window frame's size
      from the display server (`glfwGetWindowFrameSize`); gamma ramps
- [ ] The display's real refresh rate and a vblank event from the display
      server, for GLFW's video modes and EGL's swap interval (paced at 60 Hz
      today); the Pause key in GLFW's key table
- [ ] tinyfiledialogs through the system's common dialogs (it looks for
      zenity and the like, then asks on the console)
- [ ] LWJGL's other natives: liburing (left out), jemalloc (26.4.1 lists
      it; the launcher selects the system allocator), and the
      libraries Minecraft loads besides LWJGL (JNA's native dispatch,
      jtracy) - a JNA port, or checking that the game runs without them
- [ ] Minecraft's window under GLFW: check the platform hints it sets
      (it asks for X11 or Wayland on Linux in some versions) and that
      GLFW's platform choice still lands on FreePascalOS
- [x] Java 8 for legacy Minecraft: OpenJDK 8u514 (ports/lang/openjdk8,
      built as Linux; C library: pthread_getattr_np, readdir64_r,
      sendfile64, getloadavg; HotSpot asks for writable code; the class
      library's providers for os.name FreePascalOS; IPv6 by getifaddrs),
      make openjdk8-test; LWJGL 2.9.4 with a FreePascalOS platform
      (ports/devel/lwjgl2: Display, Keyboard, Mouse, EGL, OpenAL);
      LWJGL 3.2.2's natives on dyncall (ports/devel/lwjgl322; C library:
      dlinfo RTLD_DI_LINKMAP); the launcher chooses Java by the version's
      release among /usr/local/lib/jvm's JDKs (JavaN settings), LWJGL 2
      versions on the port's jars, old asset layouts; game-libraries-test
      lwjgl2 and lwjgl322 on Java 8
- [ ] LWJGL 3.1.6's natives (Minecraft 1.13, also dyncall) and 3.3.x's
      (Minecraft 1.19 to 1.21: 3.3.1 and 3.3.3, libffi like 3.4): a port
      each, or checking which releases' JNI functions are the same, and
      the launcher's table (`SystemLwjglReleases`)
- [ ] Legacy Minecraft end to end on Java 8 with an owned account: 1.7.10,
      1.8.9 and 1.12.2 on LWJGL 2 (Display, input, sound, full screen and
      back, the grabbed mouse in game), 1.16.5 on LWJGL 3.2; versions
      before 1.6 (pre-1.6 assets in resources/, the applet-era main
      classes through launchwrapper) are untested
- [ ] LWJGL 2's missing pieces: Controllers (jinput's natives; no game
      controller input yet), animated cursors (the first picture only),
      gamma ramps, Pbuffers, Displays in AWT canvases (AWT is headless),
      the clipboard (Sys.getClipboard); resizable set after the window
      is made takes effect on the next window
- [ ] openjdk8, lwjgl2 and lwjgl322 published as packages (`pkg install
      openjdk8 lwjgl2 lwjgl322`), as openjdk is meant to be; until then
      they are built with the ports tool and not on the system disk
- [ ] Long term: the official Minecraft Launcher. It is a closed Linux ELF
      built against glibc, GTK3 and X11 with an embedded Chromium (CEF);
      it would take a Linux binary compatibility layer (the Linux system
      call ABI for ELF programs, glibc-built binaries and their loader),
      an X11 server or a bridge from X11 onto the display server, and
      ports of GTK3 and its stack and of CEF/Chromium

## RetroArch and emulation

The port and its drivers: docs/architecture/retroarch.md; game
controllers: docs/architecture/game-controllers.md.

- [x] libretro cores as ports (`ports/emulators`, docs/architecture/libretro-cores.md):
      cores in /usr/local/lib/libretro, libretro-core-info's .info files,
      upstream's Makefiles through `ports/helpers/libretro-core.sh`; the
      headless test frontend `tools/LibretroRunner` (libretro-run) and
      `make libretro-test` on freely licensed test content
- [x] More open cores: clownmdemu, SwanStation (software and OpenGL),
      DeSmuME (interpreter, recompiler, OpenGL), Mupen64Plus-Next
      (GLideN64 through the recompiler and the interpreter), TIC-80;
      git submodules as sources (`strip_top_folder`)
- [x] ScummVM (a package: 160 MiB; its launcher tested without a game)
- [x] Flycast (a package; loaded only)
- [ ] Test content for Flycast: a Dreamcast program built in-tree (its
      HLE BIOS boots an ELF) drawing to the framebuffer
- [x] PPSSPP (a package; loaded only; FFmpeg off: no FFmpeg port, so
      no PSP video or AAC)
- [ ] Test content for PPSSPP: a PSP program built in-tree (an ELF with
      sceDisplay imports) drawing to the framebuffer
- [ ] More open cores still: DOSBox Pure's
      3dfx Voodoo through OpenGL, Dolphin and MAME (long builds;
      packages only)
- [ ] Mupen64Plus-Next's ParaLLEl-RDP (Vulkan) and Beetle PSX's Vulkan
      renderer tested: libretro-run gives OpenGL contexts only (a Vulkan
      hardware context on lavapipe next)
- [x] Cores under non-commercial licences: the `noncommercial` licence
      category in `ports/licenses.txt`, refused by install-to-image (and
      so by image.list and release images), with its ports-test
- [x] The non-commercial cores as packages: Snes9x, Genesis Plus GX,
      PicoDrive (tested on the test content), FinalBurn Neo and MAME
      2003-Plus (loaded only: no freely licensed arcade sets)
- [x] OpenGL renderers: melonDS, Beetle PSX HW, DeSmuME, SwanStation and
      Mupen64Plus-Next on Mesa's libGL.so.1 (desktop OpenGL without GLX),
      libretro-run's contexts from EGL surfaceless; the test's `opengl`
      check
- [ ] Test content for the cores that are only loaded today: a Virtual Boy
      program, and the Lynx, PlayStation and Saturn cores (firmware
      nobody may ship: a check that they start and stop at the missing
      BIOS)
- [ ] AArch64: the cores build for it in principle (the recompilers
      that are x86-64 only - BlastEm's - stay interpreters or are left
      out); not built or tested yet
- [x] Game controllers: /dev/gamepads (per-open events, descriptions,
      state, rumble and lights, motors stopped when the open that started
      them closes), USB HID pads and joysticks, Xbox 360 wired and its
      wireless receiver, Xbox One/Series (GIP), DualShock 3, DualShock 4,
      DualSense and DualSense Edge; virtual controllers for tests
      (/dev/gamepadinjector); Sys.Gamepads, the gamepads command,
      `<freepascalos/gamepads.h>`; SDL 3's and GLFW's joystick drivers
- [x] RetroArch 1.22.2 (`ports/emulators/retroarch`): EGL and Vulkan
      context drivers on display server windows, keyboard and mouse
      input, the /dev/gamepads joypad driver with a built-in profile for
      standard-layout pads, /dev/audio, the frontend's folders; assets;
      the test core and make retroarch-test; Mesa's libOpenGL.so.0 for
      programs that link desktop OpenGL
- [ ] Bluetooth game controllers (needs Bluetooth HID first): Xbox
      wireless pads over Bluetooth, the DualShock 4 and DualSense over
      Bluetooth (their reports differ: report 11h/31h with a CRC), Switch
      Pro controllers, 8BitDo pads in their Bluetooth modes
- [ ] The Xbox Wireless Adapter (its own radio protocol over USB), Switch
      Pro and Joy-Con over USB, Steam controllers, GameCube adapters
- [ ] The DualSense's adaptive trigger effects (an API for the effect
      bytes the output report carries), HID force feedback (PID) for
      wheels and joysticks, audio through a pad's headset jack
- [ ] RetroArch: a microphone driver (/dev/audio's capture), the DSP and
      video filter plugins (`gfx/video_filters`, `libretro-common/audio/dsp_filters`
      as .so files in /usr/local/share/retroarch/filters), the display's
      refresh rate (the display server reports none; 60 Hz is assumed),
      RetroArch's LED driver for the pads' player lights, autoconfig
      profiles for common raw HID pads shipped (converted from
      retroarch-joypad-autoconfig's udev profiles)
- [ ] A shader port (slang and GLSL shaders with clear licences, into
      /usr/local/share/retroarch/shaders: they appear as "system" in the
      user's shader folder)
- [ ] SDL's platform name: SDL_GetPlatform() says "Unknown"; GLFW's
      glfwWaitEvents is not woken by controller events (only window
      events), so a GLFW program that waits for input misses a pad until
      its next window event
