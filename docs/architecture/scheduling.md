# Scheduling and synchronization

<!-- summary: Scheduler, processor layout, hybrid CPUs, QoS, real-time, groups, isolation, boosts, priority inheritance, locks -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Scheduling

- 32 priorities. Every processor has a run queue per priority
  (`Kernel.ReadyQueues`); the idle thread (priority 0) runs only when
  nothing else is ready and is never queued.
- A thread that becomes ready goes to the idle processor it may use that
  the processors' layout makes best (`Kernel.PlacementPolicy`, see
  "Processor layout"): the kind of core it wants on a hybrid processor,
  then a wholly idle core over an idle SMT sibling of a busy core, then
  the processor it last ran on (more so while cache hot: it ran there
  within `CacheHotNanoseconds`, 1 ms), then one sharing the level 2 or
  level 3 cache or the memory node with that one. A processor just
  given a thread is not idle for the next (its queue holds one) until
  it runs it. With none idle, the thread goes to the processor running
  the least important thread if that is less important (among equals
  the best placed), else back to its last processor; that processor is
  sent its dispatch interrupt if the thread should run there now. A
  processor choosing its next thread takes from another processor's
  queues a more important thread than its own best (among equals from
  the nearest processor), or, with its own queues empty, any thread -
  so no processor idles or runs something less important while a
  thread it may run waits elsewhere.
- **Affinity.** A thread's `AffinityMask` (a `TProcessorSet`,
  `Kernel.ProcessorSets`: one bit per processor, `MaximumProcessors`
  256) limits where it is queued and run; `SetThreadAffinitySet` moves
  a thread that is queued or running where it may no longer be
  (`SetThreadAffinity` takes a QWord of the first 64 processors, every
  bit meaning every processor). A process has a mask in its
  credentials, inherited by the processes it starts and applied to all
  its threads. Two tiers of system calls: `CallGetAffinity` and
  `CallSetAffinity` pass a QWord (the first 63 processors; what older
  programs use), `CallGetAffinitySet` (295) and `CallSetAffinitySet`
  (296) a byte array as wide as the kernel's sets (`Sys.Processors`).
  `taskset` takes masks and lists of any width, and `nproc` counts only
  the processors the process may use.
- **Time slices** are measured time (`Kernel.VirtualTime`, 20 ms,
  `DefaultSliceNanoseconds`), not counted in 100 Hz ticks: a switch sets
  the processor's `SliceEndTime`, and while threads wait behind the
  running one the processor's clock interrupt is set for that moment
  (`SchedulerSliceDeadline`, part of `NextClockDeadline`; armed at the
  switch, or by the dispatch interrupt when a thread arrives behind a
  thread that ran alone). Any clock interrupt that finds the end passed
  ends the slice. A thread alone keeps its tick deferred and its slice
  ends at the next interrupt that comes anyway (the residual tick), as
  before; the load averages and the starvation scan are unchanged.
- **Order within a priority.** Each thread has a virtual run time (the
  nanoseconds it ran); a processor's queue of a priority keeps its
  threads in that order (an earliest-eligible order, as Linux's EEVDF
  and FreeBSD's ULE favour threads that use little of their share), so
  among equals the one that ran least goes first instead of strict
  arrival order. Each queue has a floor (the most of the threads it gave
  out), and a thread entering it is held within one slice of the floor:
  a long sleeper gets at most a slice's head start, and one from another
  processor lands among the others. Priorities, wake boosts preempting at
  once, starvation boosts, fair-share penalties and priority classes all
  stay on top: this orders threads of one priority only. Timeouts and
  sleeps end when due, to well under a millisecond (see The clock and
  timers).
- The clock interrupt never switches threads itself. It requests the dispatch
  software interrupt (a self-IPI on the dispatch vector), which the APIC
  delivers as soon as the processor drops below `DispatchLevel`. The same
  mechanism handles a thread becoming ready at a higher priority.
- **Locks.** Two kinds, both spin locks at DispatchLevel, always taken
  in this order:
  1. the *dispatcher lock*: every wait queue (events, mutexes, shared
     locks, semaphores), the per-processor sleep queues of timed waits,
     alerts, the list of exited threads, and a thread's change into or
     out of the waiting state;
  2. each processor's *scheduling lock* (`Kernel.ReadyQueues`): its run
     queues, the thread it runs and at what priority, its time slice and
     its processor time. A processor holding its own takes another's
     only if it is free at that moment (`TryLockProcessor`), so no two
     processors ever wait for each other.

  Time slices, preemption by a more important thread and yields take
  only the processor's own lock; waits and wake-ups take the dispatcher
  lock and then the lock of the processor the woken thread goes to.
  The processor's lock is held across a context switch, and so is the
  dispatcher lock when the old thread blocks or exits; the thread that
  runs next releases them (`FinishThreadSwitch`). So a thread never runs
  elsewhere before its registers are saved: it sits in a queue that is
  locked, or is blocked and cannot be woken while the dispatcher lock
  is held, or - preempted while it should go to another processor (its
  affinity changed, or one it may run on is idle) - is in no queue
  until the next thread places it once the switch is over.
- **Work stealing.** Taking a thread from another processor's queues
  (more important than its own best, or any when its own are empty; the
  nearest first among equals) is done only if that queue's lock is free; when it was taken and might
  have held something, the processor remembers it, and its idle loop
  pulls the thread over (waiting for that lock, holding no other)
  instead of halting.
- Exited threads are put on a list and cleaned up by the idle thread
  (stack freed, object dereferenced).
- Processor time is taken at every switch (`Kernel.ProcessorTime`): each
  processor remembers since when its running thread runs, and the switch
  charges the time since then (in clock nanoseconds) to the thread it
  leaves and to the processor's busy time, or its idle time when it
  leaves its idle thread. So a thread's time is exact to the clock, not
  counted in ticks; reading it adds the run going on now. Where the
  clock tick finds the thread (user mode or the kernel) is counted per
  tick, and the exact time is split between the two in that proportion,
  rather than timing every system call and interrupt (see "Processor
  time and memory").
- Every 5 seconds the boot processor's clock interrupt (which comes for
  it even while that processor idles with its tick stopped) samples the
  number of threads running or ready and folds it into three
  exponentially decayed averages (1, 5 and 15 minutes, fixed point with
  11 fraction bits, as in Unix load averages). The run queues keep a count of their threads for this.
- User threads run at the base priority of their process's *priority
  class* (see below: 8 for an ordinary program) for nice 0; every 4
  nice steps move one priority within the variable class (in the Normal
  class nice -20 is 13, nice 19 is 4). `SetThreadPriority` sets a
  thread's base priority (ending any boost) and moves a ready thread to
  the run queue of its new priority.
- Floating point and SSE registers belong to threads: the switch saves the
  old thread's (FXSAVE) and loads the new one's (FXRSTOR). The kernel
  itself uses no such registers (the build checks), so interrupts and
  system calls need not save them.

### Processor layout

`Kernel.ProcessorTopology` knows which processors share a package, a core
(SMT siblings), a level 2 or level 3 cache and a memory node, and each
one's kind of core and capacity on hybrid processors.

- **Discovery.** Each processor describes itself as it starts
  (`DescribeThisProcessor`, from `SecondaryProcessorEntry`; the boot
  processor before the others start), with the hardware's own numbers
  as keys (`Kernel.TopologyDefinitions`), which become small ids (0, 1,
  ... in processor order) and per-processor sets of the processors
  sharing each thing (`TProcessorPlace`: `CoreSiblings`,
  `Level2Sharers`, `Level3Sharers`, `NodeMembers`). Written only as
  processors arrive, read without locks.
  - x86-64 (`Kernel.CpuidTopology`, pure, fed by CPUID on that
    processor): the extended topology leaf 1Fh or 0Bh (the SMT level's
    shift splits the x2APIC id into core and sibling, the last level's
    gives the package); without it leaf 1 and leaf 4 (Intel) or
    8000_0008h / 8000_001Eh (AMD). Caches from the deterministic cache
    leaf (4 on Intel, 8000_001Dh on AMD with topology extensions): the
    sharers of a level are the processors whose APIC ids agree above
    the bits its sharing count needs. Hybrid core types from leaf 1Ah
    (see "Hybrid processors").
  - AArch64 (`Kernel.Arch.ProcessorTopology`): the MPIDR; with a device
    tree, the `/cpus/cpu-map` (socket, cluster, core, thread nodes), the
    caches the cpu node's `next-level-cache` chain leads to,
    `capacity-dmips-mhz` and `numa-node-id`. ACPI's PPTT is not read
    (machines booted through ACPI get the MPIDR's layout).
  - Memory nodes (`Firmware.AcpiNuma`): the SRAT's processor (local
    APIC and x2APIC) and memory affinity entries, proximity domains
    numbered as they appear, and the SLIT's distances (10 within a
    node, 20 assumed between nodes without one); one node without an
    SRAT.
- **Use.** Placement and stealing (see "Scheduling" and
  `Kernel.PlacementPolicy`); fair share counts each core's first
  hardware thread as a whole processor and each further sibling as half
  (`EffectiveCapacityThousandths`, `FairSharePenaltyForCapacity`); an
  idle processor whose SMT sibling runs takes only a light idle state
  (no deep state the core cannot enter while its sibling runs, and no
  broadcast timer for it).
- **Seen from user mode.** `CallGetProcessorTopology` (297) gives a
  `TAbiProcessorTopology` per processor (hardware id, package, core,
  thread in core, node, level 2 and 3 groups and sizes, kind of core,
  capacity, online), `CallGetNumaNodes` (298) a `TAbiNumaNode` per node
  (processors, memory, distances), `CallListProcessorUsage` (299) every
  processor's times (`TAbiSystemUsage` and `TAbiProcessorPower` keep
  their 32 slots, `AbiRecordProcessorSlots`, so older programs read
  them unchanged; `AbiMaximumProcessors` is now 256). `lscpu` prints
  the summary, `lscpu -e` a line per processor, `lscpu -n` the nodes.
- **Boot log.** `[topology] P packages, C cores, T threads, N memory
  nodes (from ...)`, a hybrid line when there are core types, and a line
  per processor (id, package, core, thread, node, caches, kind,
  capacity).
- **Tests.** `tools/SchedulerPolicyTest` decodes the CPUID tables of an
  Alder Lake-P laptop processor (6 performance cores with SMT, 8
  efficient cores in two clusters) and a Zen 3 desktop processor (two
  core complexes with their own level 3) and checks the placement rules;
  `scripts/test-topology.sh` (`make topology-test`, part of `make test`)
  boots `-smp 16,sockets=2,cores=4,threads=2` with two `-numa` nodes 20
  apart and checks the boot log's layout against the command line.
- **Memory.** Page allocation does not yet prefer the running
  processor's node: the physical page allocator (`Memory.PhysicalPages`)
  has one free list for all memory. Node-local allocation needs a free
  list per node (split by `NumaNodeOfAddress` as the frame database is
  built), allocation from the running processor's node first with a
  fallback in distance order, and the page cache and kernel heap taught
  to pass a node; until then a NUMA machine works, with memory spread
  as the firmware's map orders it.

### Hybrid processors

Processors with fast and efficient cores (Intel's hybrid parts,
big.LITTLE): each processor has a kind of core and a capacity (1024 for
the fastest) in `Kernel.ProcessorTopology`.

- **Detection.** Intel: CPUID leaf 7 EDX bit 15 says hybrid, leaf 1Ah
  gives each processor's core type (20h efficient, 40h performance).
  Where the processor has the hardware feedback interface (HFI, CPUID 6
  EAX bit 19; Thread Director, bit 23, adds classes),
  `Hal.HardwareFeedback` gives each package a table (allocated by the
  package's first processor, `IA32_HW_FEEDBACK_PTR` and `_CONFIG`) the
  processor keeps current with each processor's performance and
  efficiency capability; capacities are then performance x 1024 /
  the highest (a 0 keeps a sliver), and `Power.HardwareFeedback` looks
  twice a second for updates (bit 26 of `IA32_PACKAGE_THERM_STATUS`,
  cleared to let the processor write again) and reads the table again;
  the package thermal interrupt is not wired, and only class 0 is used.
  AArch64: `capacity-dmips-mhz` in the device tree, scaled to the
  highest. Without either, an efficient core counts 3/5. ACPI CPPC's
  highest-performance values (an arm64 server's way) are not read.
- **Policy** (`Kernel.PlacementPolicy`, pure): `CorePreferenceFor` -
  real-time and boosted threads and the Interactive class and above
  (base 10 or more) want fast cores, the Idle and Background classes
  (base 6 or less) efficient ones, a thread's quality of service level
  (see "Thread quality of service") can say either, the rest want
  either. Placement weighs the wanted kind above everything else among
  the idle processors; with no idle processor of that kind, any idle
  one takes the thread rather than leave it queued (an idle processor
  of either kind also steals as before). When a thread uses up its slice
  on a kind of core that does not suit it - a busy thread not wanting
  efficiency on an efficient core, a background thread on a fast core -
  and an idle core of the other kind exists, it moves there
  (`CoreTypeToMoveTo`, `MoveToBetterCoreLocked`: left to be placed with
  that processor as the hint once the switch is over).
- **Checking it.** QEMU cannot emulate a hybrid processor:
  `tools/SchedulerPolicyTest` checks the rules and placements on 6+8 and
  2+8 Alder Lake layouts and decodes an Alder Lake-P CPUID table. On the
  machine itself the boot log says `[topology] ... (from CPUID extended
  topology)`, then `hybrid: P performance threads, E efficient threads;
  capacities from the hardware feedback table (HFI)` (or the core
  types), and a line per processor with `performance` or `efficient`,
  its capacity and `feedback P/E`; `[topology] hardware feedback update
  N` lines when the table changes. `lscpu` and `lscpu -e` show the same.

### Processor performance (clock requests)

The scheduler drives the processors' clocks, as Linux's schedutil does
(`Kernel.ProcessorPerformance`, rules in `Kernel.PerformancePolicy`).

- **Utilisation.** Every switch (`NoteSwitchLocked`, under the
  processor's lock) updates the processor's and the two threads'
  utilisation (0-1024) from the exact run and pause times, decayed by
  half every 32 ms: a run pulls it toward the top, a pause toward 0. A
  thread carries its own (`TThreadControlBlock.Utilisation`), so a busy
  thread arriving on a processor that idled lifts it at once. A thread
  that runs on is updated at each used up slice (`NoteTick`).
- **The level asked for** (`DesiredPerformance`): the higher of the
  processor's and the running thread's utilisation with the power
  profile's headroom (Performance: half again, never under half the
  range; Balanced: a quarter again; Power saver: none, at most three
  quarters); the whole range for an urgent thread (real-time, or
  boosted two levels or more: input, sound, the display); 0 when the
  processor goes idle; never above the ceiling a thermal limit sets
  (`SetPerformanceCeiling`, from Power.Performance's limiter). A level
  in another of 16 steps than the one applied (or a new profile or
  ceiling) is applied by the processor itself as the switch finishes
  (`ApplyPendingPerformance`, no locks held), through the registered
  driver.
- **Drivers** (`Power.PerformanceStates`, `Hal.PerformanceControl`):
  Intel HWP (`IA32_PM_ENABLE`, `HWP_CAPABILITIES`, `HWP_REQUEST`) or,
  without it, AMD CPPC through MSRs (CPUID 8000_0008h EBX bit 27;
  `CPPC_ENABLE`, `CPPC_CAP1`, `CPPC_REQ`): the level becomes the floor
  of the range, from the bottom to the top the thermal limit allows,
  with the profile's energy-performance preference (0, 128, 192) and
  desired 0, so the processor still picks its clock in that range itself.
  ACPI `_PSS` through the performance control MSR: each processor the
  slowest state at least as fast as asked (no faster than `_PPC` and the
  thermal limit allow); through an I/O port (one setting for all) the
  older governor thread stays. The Raspberry Pi's clock (firmware
  mailbox, `Power.BoardClocks`) keeps its own governor, whose
  thresholds follow the profile. Not driven: AMD's shared-memory CPPC
  (ACPI `_CPC`, older Zen 2 parts without the MSRs), the HWP package
  request, arm64 ACPI CPPC and SCMI (the Pi 5's firmware offers only the
  mailbox). `cpufreq=off|max|min` still fix it; QEMU has none of these,
  so nothing is applied there.
- **Power profile.** `CallGetPowerProfile` (300), `CallSetPowerProfile`
  (301, root): `PowerProfilePerformance`, `Balanced` (the default) or
  `PowerSaver`. `powerstat --profile [performance|balanced|power-saver]`
  shows or sets it and keeps it in the system settings (`Power/Profile`),
  which the settings service gives the kernel at start
  (`SystemSettings.Remembered`). The Control Panel's Power page sets it
  through the system settings service (`SystemRequestSetPowerProfile`,
  anyone may, as with the sound).
- **Seen from user mode** (`Processes.PerformanceCalls`).
  `CallGetPerformanceControl` (316) gives a `TAbiPerformanceControl`:
  the driver's name ("Intel hardware P-states", "AMD CPPC (MSR)", "ACPI
  performance states (MSR)", "firmware mailbox" for the Raspberry Pi's
  governor, "none"), the profile, the thermal ceiling, the
  administrator's range below, the processor's rated base and highest
  clock (CPUID leaf 16h, `GetRatedFrequencies` in
  `Kernel.Arch.ProcessorIdentity`; AArch64 processors do not say) and the
  platform's clock range. `CallListProcessorPerformance` (317) gives each
  processor's `TAbiProcessorPerformance`: the level its work asks for
  now, the level last given to the driver (`AppliedPerformance`, the top
  of its step), its utilisation and the applied level as megahertz where
  the top is known. QEMU has no driver: the levels asked for still show,
  nothing is applied.
- **Limits.** `CallSetPerformanceLimits` (318, root) holds every
  processor's request within a range of levels (`SetPerformanceLimits`,
  `WithinLimits` after `DesiredPerformance`; the thermal ceiling still
  wins, an idle processor asks for the range's floor), for this boot;
  the system settings service keeps it (`Power/MinimumLevel`,
  `Power/MaximumLevel`) and gives it to the kernel at start. The
  Raspberry Pi's governor follows the profile only, not this range.
- **Boot log.** The `[cpufreq]` line names the driver ("Intel hardware
  P-states", "AMD CPPC (MSR)", "ACPI performance states (MSR)" or
  "none"), its levels and the ceiling.
- **Tests.** `tools/SchedulerPolicyTest` (`PerformanceChecks`) checks
  the rules and simulates a busy stretch, idling and a light
  interactive thread; a coretest line sets, reads, keeps and restores
  the profile.

### Thread quality of service

Each thread says what kind of work it does (`Kernel.ThreadQos`,
`TThreadControlBlock.Qos`), and the scheduler maps the level onto the
rest:

| Level | Priority | Core | Clock | Timer slack |
|---|---|---|---|---|
| Interactive (input, a frame, sound) | +2 | fast | whole range | 0 |
| Responsive (asked for, waited on) | +1 | fast | by use | 20 us |
| Default | 0 | any | by use | 50 us |
| Utility (long, expected) | -1 | any | by use | 1 ms |
| Background (nobody waits) | -2 | efficient | by use | 10 ms |
| Maintenance (housekeeping) | -3 | efficient | by use | 50 ms |

- The priority moves within the process's class, never out of the
  variable class; the raises count only in the Interactive class and
  above or for root (`QosOffset` in the thread object, added to its
  nice offset wherever the class's base is applied). The core is the
  hybrid placement preference (see "Hybrid processors"), the clock
  Interactive's urgency (see "Processor performance"), the slack the
  timer batching (see "Timer slack").
- `CallSetThreadQos` (302: a thread handle, `CurrentThreadHandle`, or
  `EveryThreadHandle` for every thread of the process, collected and
  changed a batch at a time outside the thread list lock) and
  `CallGetThreadQos` (303); libsystem's `SetThreadQos` / `GetThreadQos`.
  A new thread takes its creator's level (its start record carries it).
- Wired: the display server's threads are Interactive (with the System
  class: 14), the audio engine's thread Interactive, a web content
  process Background while none of its views is shown (Default again
  when one is), the log service Utility, timesync Maintenance. There is
  no I/O scheduler yet for the level to give a disk priority to.
- `CallSetProcessThreadQos` (314) does the same for a thread of another
  process, or all its threads (`AllThreadsOfProcess`): root, or a
  caller of the process's user, the raises counted by the target's
  class (`Processes.ThreadSchedulingCalls`); the task manager uses it.
- Tests: the mapping on the host; `schedtest` sets, reads back,
  inherits and spreads levels.

### Real-time policies

`Kernel.RealTimePolicy` (rules, pure) and the scheduler give threads of
the real-time class a policy (`TThreadControlBlock.SchedulingPolicy`):

- **First in, first out**: runs until it waits, yields or a more
  important thread comes - no time slice (`SliceEndFor` gives none).
- **Round robin**: the time slice, so threads of one real-time priority
  take turns (what the real-time class always did).
- **Deadline**: Runtime nanoseconds of every Period, by Deadline after
  each period starts (Linux's SCHED_DEADLINE). Admission
  (`AdmitDeadline`): the deadline threads' shares (runtime / period, in
  millionths, `AdmittedShares` under `DeadlineLock`) must stay within the
  real-time limit of the online processors, else `ErrorBusy`. Such a
  thread runs at 31, above every other, the nearest deadline first (its
  absolute deadline is its place in the queue, instead of a virtual run
  time). Its budget is charged with the safety net's accounting
  (`AccountRunLocked`) and its slice ends when the budget does (its
  clock interrupt is set for that moment even alone); spent, the
  dispatch interrupt makes it wait in the sleep queue for its next
  period with that period's budget and deadline (`ThrottleDeadlineThread`;
  its run up to then is charged to the period that ends). Waking from a
  pause, it gets a fresh budget and deadline when the old ones would let
  it run above its share (constant bandwidth, `CbsNeedsRefresh`). Its
  share goes back when it leaves the policy or ends. Priority 31 is the
  deadline threads' own: first in first out and round robin take 16-30.
- **The safety net**: real-time threads (of any policy) may take at most
  95 % of each second of a processor (`realtimelimit=` in percent; 100
  or 0 turn it off). Each processor counts their time in the current
  second; past the share it is throttled until the second ends: the
  running real-time thread gives way to any thread of the variable
  class in its queues, and those come before queued real-time ones
  (real-time threads still run when nothing else is ready). A
  first-in-first-out thread's slice ends where the share does, so the
  check comes even without a time slice.
- **Who may.** `CallSetThreadScheduling` (304: policy, priority,
  `TAbiDeadlineParameters`), `CallGetThreadScheduling` (305),
  libsystem's `SetThreadScheduling` / `GetThreadScheduling`. Root may
  set any; other processes up to their real-time allowance
  (`Credentials.RealTimeAllowance`, inherited by the processes they
  start; the deadline policy needs 31), which root grants with
  `CallSetRealTimeAllowance` (306) - as Linux's RLIMIT_RTPRIO granted by
  rtkit. A priority class change leaves a thread under a real-time
  policy at its own priority. `CallSetProcessThreadScheduling` (315)
  sets the policy of a thread of another process (or all of them): root
  any, a caller of the process's user up to the target's allowance
  (`SetThreadSchedulingAs`, which the caller's own call uses too); the
  task manager's real-time dialog asks it, and, refused, the system
  settings service as an administrator (`SystemRequestSetThreadScheduling`).
- **Used by** the kernel's audio mixer and capture threads: first in,
  first out at 24.
- **Tests**: the rules on the host; `schedtest` checks the policies' use
  and refusals, that an ordinary thread on the processor of a spinning
  first-in-first-out thread still runs within the second (the safety
  net), and that a 2 ms / 10 ms deadline thread spinning takes about
  200 ms of a second.

### Timer slack

A thread's timed wait (a sleep, a wait with a timeout) has a soft due
time and a hard one, soft + the thread's slack (`Kernel.TimerSlack`,
`TThreadControlBlock.WakeUpSlack`, set as it enters the sleep queue).
The processor's `NextWakeUpTime` is the earliest hard due time of its
sleepers (the queue stays in soft order; the look stops at the first
soft time past the earliest hard one), so its clock interrupt comes
then and ends every wait whose soft time has come: waits that could be
late go along with the one that could not, and an idle processor wakes
once instead of once per sleeper, as Linux's timer slack and other
systems' coalescing do. The slack: none for kernel threads (the
kernel's own timing and the precision its clock self tests require)
and real-time threads; otherwise the quality of service's (see "Thread
quality of service": 50 us by default, none for Interactive, 10 ms for
Background, 50 ms for Maintenance). Timer objects (`Kernel.Timers`, the
timers programs create) keep exact due times. `schedtest` sees 1 ms
sleeps end about on time for an Interactive thread and some 10 ms late
for a Background one on an idle machine.

### Group processor limits

Beyond the per-process fair share, processes can be put in named
scheduling groups, and groups in groups (`Kernel.GroupRegistry`: at
most 64, eight deep, each with an id, a name and a parent; rules in
`Kernel.GroupLimits`):

- **Weight** (1-10000, 100 by default): among the groups of one parent a
  group's allowance is its weight's part of the processors (counted as
  for fair share). Every switch charges the time run to the process's
  group and every group above it (`ChargeSchedulingGroup`); a thread
  that uses up its slice is placed lower by the largest penalty along
  its chain - its process against half the processors, as before, and
  each named group against its allowance (`SchedulingGroupPenalty`).
  Work-conserving: a group alone still gets every idle processor.
- **Hard cap** (cgroup cpu.max): Quota nanoseconds of every Period (1 ms
  - 1 s; the quota may exceed the period for several processors). The
  run in the current period is counted up the chain; once a group
  reaches its quota it is throttled until the period ends
  (`ThrottledUntil`): queues skip its threads (`FirstRunnableAt`), a
  running one leaves at once, its slice ends where the quota does
  (armed even alone, `ThreadIsCapped`), and a processor left with only
  throttled threads sets its clock for the period's end
  (`ThrottleEndHint`) and looks again then.
- **Managing them** (root): `CallCreateSchedulingGroup` (307),
  `CallDeleteSchedulingGroup` (308, empty groups only),
  `CallSetSchedulingGroupLimits` (309), `CallMoveToSchedulingGroup` (310);
  `CallListSchedulingGroups` (311, anyone) gives each group's weight,
  cap, members, use and throttling. A process's group is in
  `TAbiProcessDetails.SchedulingGroupId` (the former reserved field);
  the processes it starts (and forks) join its group; a group is left
  when the process goes. libsystem's `Sys.SchedulingGroups`; the
  `cpulimit` command (list, create, set -w/-m, move, run, delete); the
  service manager's `cpu-weight` and `cpu-max` settings put a service in
  its own group `service.NAME` (just after it starts: a process it
  starts in its first moments escapes the group).
- The Control Panel's Processors page (Groups tab) and the task
  manager's Groups tab show the groups as a tree, live, and make,
  change and remove them through the system settings service
  (`SystemRequestCreateSchedulingGroup` .. `MoveToSchedulingGroup`, an
  administrator's) with the shared dialogs of libsystempanels.
- Not done: groups per session and per user made by the session
  manager, and groups kept across boots (a group made by hand lasts
  until the system stops; a service's is made again as it starts).
- **Tests**: the rules on the host; `schedtest` puts a spinning child
  process in a group capped at 20 ms of every 100 ms and sees it get
  about 20 % of a processor, the group throttled and then removed.

### Processor isolation

The kernel option `isolcpus=LIST` ("2-3,6"; never the boot processor)
keeps processors for the threads that ask for them, as Linux's
isolcpus and nohz_full (`Kernel.ProcessorIsolation`):

- Only a thread whose affinity names the processor, and is not the
  default (every processor), runs there (`ThreadMayRunOn`): ordinary
  threads are never placed there, steal nothing from there and are not
  stolen by it; a program pinned there (`taskset -c 3 ...`) has it to
  itself.
- No device interrupt is routed there (`Io.InterruptRouting`: the
  round robin of IOAPIC and MSI destinations skips it).
- A thread running alone there keeps its tick deferred ten times as
  long as elsewhere (a residual tick every 10 s): with nothing else
  queued, no clock interrupt disturbs it in between, unless it sets a
  timer.
- The boot log lists them under `[topology]`; `TAbiProcessorTopology.
  Isolated` and `lscpu` show them.
- The Control Panel's Processors page (Startup tab) writes `isolcpus=`
  and `realtimelimit=` into the boot volume's options file through the
  system settings service (`SystemRequestSetBootOption`, an
  administrator's; `Util.BootOptions` edits the words in place in
  `FreePascalOS/options.txt`, or a Raspberry Pi's `cmdline.txt`): they
  take effect after a restart. A network boot takes its options from
  the server, so there the page shows this boot's values read-only.
- Kernel self tests that need idle processors count only the others.
  `schedtest`, booted with `isolcpus=3`, checks that eight busy threads
  of the default affinity never run on processor 3 and that a process
  naming it does run there.

### Taking processors offline

`SetProcessorSchedulable` (`CallSetProcessorOnline` 312, root;
`chcpu -d LIST` / `-e LIST`) takes a processor other than the boot one
out of scheduling at run time, and puts it back:

- It leaves the scheduling set (`TProcessor.SchedulingOffline`,
  `OnlineProcessorSet`): `ThreadMayRunOn` refuses it, so no thread is
  placed there or stolen by it; a thread whose affinity names only it
  may run anywhere meanwhile (no allowed processor is online).
- The caller moves off it first; its running thread gives way at its
  next dispatch; its queued threads are placed elsewhere
  (`TakeAnyQueuedThread`); the timed waits begun there move to the
  calling processor's sleep queue and its timers to the calling
  processor's queue (`Kernel.Timers.MoveTimersHere`); no new device
  interrupt is routed there. It then runs only its idle thread, in its
  deepest idle state with its tick stopped.
- What it does not do yet: retarget the device interrupts already
  routed there (message interrupts are programmed into the devices by
  their drivers, so moving them needs each driver, or the interrupt
  remapping tables, to rewrite them) - the processor stays online for
  them, and for the others' TLB shootdowns and requests, rather than
  being parked through the suspend freeze path, which waits with
  interrupts off and would leave those interrupts unserved. Parking it
  (and powering it off with PSCI CPU_OFF on AArch64) is the next step
  once interrupts are retargeted; the ACPI hot-add path then brings it
  back as a new arrival does.
- `TAbiProcessorTopology.Online` is 0 while it is out; `lscpu` shows the
  on-line list. The Control Panel's Processors page takes a processor
  chosen in its diagram offline or back (after asking; never processor
  0 or the last one running) through the system settings service
  (`SystemRequestSetProcessorOnline`, an administrator's). `schedtest` takes the last processor offline with a
  thread asleep on it (its sleep still ends on time), sees busy threads
  keep off it, and brings it back; a coretest line drives `chcpu`.

### Every thread's scheduling, seen from user mode

`CallListThreadScheduling` (313, anyone, any process;
`Processes.ThreadSchedulingCalls`, libsystem's `ListThreadScheduling`)
gives a `TAbiThreadSchedulingDetails` per thread of a process: its
policy and deadline parameters, quality of service, current and base
priority (flags for a boost, an inherited priority, a deadline thread
waiting for its period, the default affinity), the processor it runs on
or last ran on, how many processors its affinity allows, its
utilisation, its processor time split between user mode and the kernel
(`GetThreadTimes`, `SplitRunTime`, as for a process) and its context
switches. Those are counted by the switch itself
(`TThreadControlBlock.VoluntarySwitches`, `InvoluntarySwitches`, under
the processor's lock in `SwitchToThread`): a thread still ready as it
leaves (preempted, its slice over, yielding, moved to a better core)
left involuntarily; one waiting or ending, voluntarily. The task
manager's scheduling columns and threads pane read it, and change other
processes' threads with `CallSetProcessThreadQos` and
`CallSetProcessThreadScheduling` (see "Thread quality of service" and
"Real-time policies"). The older `TAbiThreadDetails` and
`TAbiProcessDetails` keep their layouts.

### Priority boosts

Priorities 1-15 are the *variable class*, 16-31 the *real-time class*
(`Kernel.PriorityBoosts`). A thread has a base priority (what
`SetThreadPriority` set) and a current one, which it is queued and run
at; only threads of the variable class are ever boosted, and a boost
never takes a thread past 15.

- **Wake boost.** A thread whose wait ends because what it waited for
  happened is raised above its base by an amount set by what woke it,
  the sizes other systems use: keyboard or mouse input +6
  (`Io.InputEvents`, terminal input), an audio stream's room to write
  +8, data from the network +2 (sockets), the display answering +2
  (virtio-gpu), an I/O completion +1 (`CompleteRequest`; drivers may
  pass another with `CompleteRequestWithBoost`), another thread's event,
  semaphore or address wake +1 (`SignalEvent`; `SignalEventWithBoost`
  for others). A boost never lowers a higher current priority. A wait
  that ends by its timeout or an alert gets nothing; nor does a mutex
  or shared lock handed over.
- **Decay.** Each time slice the thread uses up, its current priority
  drops one level, back to its base. A thread that waits again before
  its slice ends keeps its boost, so interactive threads (that wait
  often) stay ahead of computing ones of the same base priority: woken,
  they preempt them at once instead of after their time slice.
- **Starvation boost.** About once a second the dispatch interrupt looks
  through the run queues (at most 16 threads at a time) for threads of
  the variable class that have been ready for 4 seconds without running
  (`ReadySince`), and raises each to 15 for one time slice, after which
  it drops straight back to its base (also if it waits first). So a
  thread kept off the processor by busier ones of higher priority still
  makes progress, and releases what locks it holds.

The rules are pure functions checked on the host
(`tools/SchedulerPolicyTest`); the kernel self tests check that an event
wakes a thread beside a busy one at once, and `schedtest` (in coretest)
both that and the starvation boost from user mode.

### Priority classes

Until these, every user process ran at priority 8: the display server,
the desktop, the task manager, a browser and its renderers all competed
as equals, and only wake boosts (which decay) kept the screen alive
beside a page's scripts - a busy enough page slowed the whole system
until the user could not even close its window. Now each process is in
a class (`Kernel.PriorityClasses`, `TProcess.PriorityClass`,
`CallSetPriorityClass` 270, libsystem's `Sys.PriorityClasses`) that
gives its threads' base priority, nice moving it within the variable
class:

| Class | Base | Who |
|---|---|---|
| Idle | 4 | a content process none of whose views is shown |
| Background | 6 | a content process with a view shown |
| Normal | 8 | every program (the default) |
| Interactive | 10 | the session manager, the desktop, the task manager |
| System | 12 | the display server (screens and input) |

So the display server preempts every program, the desktop and the task
manager every ordinary program, and a page's renderer never holds up
the browser's window; a lower class reaches a higher one only through a
boost, which decays. Any process may put itself or another of its own
user's in a class up to Normal, or up to its own class when that is
higher (the desktop gives the task manager it starts Interactive); root
any. Idle and Background are inherited; a process started by one in a
higher class begins Normal (what the user starts from the desktop is an
ordinary program). The display server and the session manager (root)
set their own classes; the session manager puts the desktop in
Interactive. Essential processes - Interactive and System, and the
initial program - may also use the memory reserves (see "Memory
pressure and running out"). `TAbiProcessDetails.PriorityClass` shows a
process's class.

### Fair share between processes

A process with many busy threads would otherwise get many times the
processor time of one with a single thread at the same priority. Each
process has a scheduling group (`Kernel.SchedulingGroups`, pointed at by
`TThreadControlBlock.SchedulingGroup`; kernel threads have none): every
switch charges the time its thread ran to it (`Kernel.ProcessorTime`),
decayed by half every 500 ms (`Kernel.FairShare`, in sixteenths of a
half-life, the remainder kept for the next charge). A group running on
K processors all the time settles at K * H / ln 2, so the decayed time
says how many processors it has used lately. A group using more than
its allowance - one processor, or half of them when there are more -
has its threads that use up their time slice placed below their base:
one level for going over, one more for each further quarter of the
processors, at most two, never below 1 (`DecayRunningThreadPriority`).
Only threads of the variable class, only after a used up slice (a
thread that waits goes back to its base, and wake boosts are kept),
looked at again every slice: a busy process still gets every processor
nobody else wants; it only stops crowding out the others. "The
processors" here are their capacity: a core's first hardware thread
counts whole, each further SMT sibling half (see "Processor layout"). A program
spinning 16 threads on four processors then sits at 6 beside an
ordinary program's thread at 8.

### Priority inheritance

A thread that waits for a lock whose owner the kernel knows - a kernel
mutex (`Kernel.Mutex`), or a user-mode lock naming its owner (see
"Priority-inheriting user locks") - lends the owner its priority
if the owner's is lower (`Kernel.PriorityInheritance`). So a renderer
holding a file system lock cannot keep the display server waiting while
busier programs run.

- Each such lock (`TInheritanceLock`) has an owner and its waiters;
  while it has waiters it is on the owner's list of contended locks
  (`OwnedInheritanceLocks`), and each waiter records the lock it waits
  for (`BlockingInheritanceLock`).
- A thread's `InheritedPriority` is the highest priority of the waiters
  of every lock on its list, recomputed whenever a waiter comes or
  goes, a lock changes hands or a waiter's priority changes. A thread
  holding several contended locks keeps what the remaining waiters are
  owed when it releases one; the next owner of a lock inherits at once
  from the waiters still queued.
- Its current priority never falls below the inherited one
  (`PriorityFloor`): a used up slice's decay, a fair-share penalty
  (not applied at all while it inherits) and the end of a starvation
  boost all stop there. `SetThreadPriority` changes the base but not
  what is owed, and passes a waiter's new priority on to the owner. A
  wake boost above the inherited priority is kept and decays as usual
  (`PriorityAfterInheritanceChange`).
- **Chains.** When the owner itself waits for another lock, its new
  priority passes to that lock's owner, and so on, at most
  `MaximumInheritanceChainDepth` (8) steps - which also ends the walk
  around threads deadlocked on each other.
- A thread that ends still owning a contended lock, or waiting for one,
  is a kernel panic (its waiters would wait for ever on freed memory);
  user threads give up their user locks first.

The rules are pure functions checked on the host
(`tools/SchedulerPolicyTest`); `Kernel.PriorityInheritanceSelfTest`
checks several mutexes, a chain, waiters' priority changes and the next
owner's inheritance at every boot.
The memory pressure thread runs at 17, in the real-time class, so no
program, boosted or not, keeps it from relieving the pressure it
causes; page faults, zeroing and copies for system calls run in the
faulting thread at its own priority.

### Locks and synchronization objects

All at `PassiveLevel`, all sleeping rather than spinning, and all built
on the dispatcher lock and its wait queues:

- **Events** (`Kernel.Events`): notification (stay signaled, release
  everyone) or synchronization (release one, reset). A thread may wait
  for any or all of up to 64. An event may have observers
  (`AttachEventObserver`): routines told of every signal (and of a
  semaphore's or mutex's release) under the dispatcher lock, before
  the waiters are released, which wait for nothing and consume nothing
  - how event polls hear of objects becoming ready.
- **Mutexes** (`Kernel.Mutex`): an owner, recursive, handed directly to
  the first waiter.
- **Semaphores** (`Kernel.Semaphores`): a count from 0 to a limit. A
  wait takes one; a release gives back one or more (failing, and
  changing nothing, past the limit) and releases waiters in the order
  they came. A semaphore is an event of kind `EventKindSemaphore`,
  signaled while its count is above zero, so it is waited on with the
  other events, in a wait for any or a wait for all (which takes one
  only when all are signaled); releasing works at DispatchLevel too.
- **Shared locks** (`Kernel.SharedLocks`): reader/writer locks. Any
  number of holders shared or one exclusively. Writers come first: a
  thread asking for the lock shared waits while a writer holds it or
  waits for it, so readers that keep coming cannot keep a writer out;
  and when a writer releases it, every reader waiting then gets it
  together before the next writer, so readers are not starved either.
  Ownership is handed over by the releasing thread. The exclusive
  holder may acquire the lock again either way (each counts as another
  exclusive hold); a shared holder must not acquire it again at all (a
  writer waiting in between would deadlock it, and holders are not
  recorded per thread to catch it). `TryAcquire...` versions never
  wait. The volume list (`FileSystem.Volumes`) uses one: every path
  lookup reads it shared, mounting and removing a disk change it
  exclusively. So do other tables that are read far more than changed:
  each process's handle table (`THandleTable.EntryLock`: changes hold
  the process's lock and the entry lock exclusively, only while the
  entries change, releasing the objects afterwards; lookups take only
  the entry lock shared, and `ReferenceHandleEntry` references under it,
  so the threads of a process look up handles side by side without the
  process's lock), the process registry (`LockProcessRegistryShared` for
  listing and finding processes; registering and changing groups and
  sessions exclusive) and the mount list (describing mounts and finding
  a volume's mount point shared). A volume's node cache stays under the
  volume's lock, which every file operation holds for its whole
  duration.

**Timing windows.** `Kernel.SchedulerLatencySelfTest` makes two windows
QEMU does not hit by chance happen on every boot, with test hooks. The
idle window hook (`SetIdleWindowHookForTest`) holds an idle processor
between its check for work and its wait, interrupts off: a thread
pinned there and woken inside the window must run at once, a second
one woken in the same window right after it (one queued behind the
thread the dispatch takes, as a device's thread placed on the idle
processor at that moment would be), and so must
a thread left in a busy processor's queue whose lock the test holds
while the idle processor's dispatch interrupt arrives in the window
and is refused its steal (the case the one-step check and wait was
made for; with interrupts enabled in the window it sleeps with the
work, and the test fails). And with the time slice stretched beyond
any wait (`SetTimeSliceTicksForTest`), lowering a spinning thread's
priority below a ready thread's must hand over the processor at once
(without the reschedule `SetThreadPriority` asks for, it never would).
Threads that last ran on one processor and are woken together must
spread over the idle processors at once (the waker spins above them, so
its own processor's steal cannot hide a pile-up). And with a 2 ms slice
(`SetTimeSliceNanosecondsForTest`) two threads spinning on one processor
must take turns at least 40 times in 200 ms, which slices counted in
10 ms ticks could not give.

Kernel self tests (`Kernel.SynchronizationSelfTest`) run on every boot:
semaphore counts, limits and consumers in several threads; readers and
writers of a shared lock in several threads (no reader sees a write half
done, writers are alone, readers really share, a writer gets in while
readers keep coming); the wake boost; and a stress of threads in a ring
waking each other across processors while another thread keeps moving
them between processors and changing their priorities.
