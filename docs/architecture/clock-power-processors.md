# Clock, power and processors

<!-- summary: Clock and timers, idle states, power and temperature, multiprocessor bring-up -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## The clock and timers

- **Time.** The kernel measures time with a fine clock from the HAL
  (`HalClockNanoseconds`): on x86-64 the time stamp counter, read on any
  processor without a lock (`Hal.TimeStampClock`), or where that cannot
  be trusted KVM's paravirtual clock or the HPET (`Hal.ClockSources`,
  below). Uptime, timers, timeouts and the tick count (`ClockTickCount`,
  in 10 ms ticks, which drivers still use for coarse deadlines) all come
  from it, in nanoseconds (`ClockNanoseconds`).
- **Calibration** (`Hal.ClockCalibration`, x86-64). The counter's rate is
  the first of: stated by the hypervisor (leaf 4000_0010h EAX, or KVM's
  paravirtual clock record's scale); stated by the processor (Intel CPUID
  15h: the core crystal times EBX/EAX, the crystal known by the model
  where ECX is 0 - 25 MHz Goldmont D, 19.2 MHz Goldmont and Goldmont
  Plus, else from CPUID 16h's base frequency and the ratio, else 24 MHz
  Skylake and Kaby Lake client; `Hal.TimerFrequencies`); measured over
  50 ms against the HPET; against the ACPI PM timer (3.579545 MHz, the
  FADT's port, 24 or 32 bits; `Hal.PowerManagementTimer`); against the
  PIT, which is probed first (channel 2's latched count must go down:
  many recent PCs gate it off, QEMU's `pit=off` leaves it out, and its
  busy wait gives up after a bound of reads); last CPUID 16h's nominal
  base frequency. A stated rate is checked against a 20 ms measurement
  where there is a reference: more than 1% apart and the measurement is
  taken. The local APIC timer (divided by 16): the hypervisor's leaf
  (EBX, the bus), on bare metal Intel the CPUID 15h crystal (the timer
  runs on it), else measured against the counter over 20 ms (so the two
  agree closely, which decides whether a clock interrupt comes early by
  the counter); a stated rate is checked the same way. The start-up busy
  waits (the processors' INIT and STARTUP delays) use the counter once
  its rate is known, else the HPET, the PM timer or the PIT. The boot
  log says which source gave each rate (`[hal] Time stamp counter
  2918.400 MHz (not invariant), rate: KVM paravirtual clock; stated ...,
  2918.410 MHz measured against the HPET`).
  Every measurement (the counter against a reference, the local APIC
  timer against the counter) is the median of five samples over its
  time (`Hal.CalibrationSamples`). A sample runs from one reference read
  to another, each bracketed by counter reads with interrupts off: the
  reference's moment is the middle of the bracket, of four attempts the
  narrowest is kept, and a sample whose two half widths add up to more
  than 0.1% of it is taken again (15 attempts at most, 60 while none was
  steady - under TCG on a busy host most PIT samples are held up 1.5 ms
  somewhere in their polls; with none steady at all, the steadiest
  counts). For the PIT the start bracket holds the count's last byte and
  the gate's rise (the 8254 counts from the gate, QEMU from the count)
  and the end lies between the last poll that saw the output low and the
  first that saw it high. Read one after the other, as before, a
  processor held up between the two reads (an SMI; under an emulator or
  a hypervisor a virtual processor that did not run) skewed the rate:
  under TCG on a busy host the boot measured 2739.6 and once 2214.8 MHz
  instead of 2918, the self test caught it and the watchdog moved the
  clock to the HPET.
- **The HPET** (`Hal.Hpet`, `Hal.HpetTable`, `Hal.HpetMath`). The ACPI
  HPET table gives the register block (mapped uncached), the comparator
  count, the counter width and legacy replacement capability; the
  capabilities register the period in femtoseconds (at most 100 ns).
  The counter is enabled at start (the HAL looks the table up before the
  rates are measured: Kernel.Startup finds the ACPI tables before
  `InitializeHal`) with every comparator quiet and legacy replacement
  off, and runs in every power state. A 64-bit counter is read high,
  low, high; a 32-bit one is extended to 64 bits by counting its wraps
  (the last value kept with a compare-and-exchange; the clock reads it
  every few seconds at most, a wrap is 42.9 s at 100 MHz). Comparators
  are used in 32-bit mode, one-shot (at least 192 ticks ahead, written
  again further on while the counter may already be past it) or
  periodic (value-set, first match then period). `hpet=off` ignores it.
  Where it stops counting in package C-state 10 it is left off, as
  Linux's `hpet_is_pc10_damaged` does: an Intel processor whose MWAIT
  lists C7 sub-states and whose package C-state limit (MSR E2h bits 0-3)
  is 8 or more (the Celeron N4020's HPET counted 11% short over a
  second); calibration then uses the ACPI PM timer and the boot
  processor wakes the others. `hpet=force` keeps it. On Bay Trail
  (host bridge 8086:0F00, Linux's early quirk `force_disable_hpet`) it
  is left off whatever the option: the CPU model (Silvermont 37h) is
  checked first, then the host bridge read through configuration
  mechanism 1 (ports CF8h/CFCh), since the PCI functions are not found
  yet when the HPET starts.
  Suspend to RAM loses its configuration: `SaveHpetState` and
  `RestoreHpetState` (before the clock continues) keep the general
  configuration, each comparator's configuration, value and FSB route.
  The PNP0103 device in the namespace is not used (it only repeats the
  table's address).
- **Clock sources and the watchdog** (`Hal.ClockSources`). The clock is
  the counter where it is invariant or in a virtual machine without
  kvmclock; kvmclock where the counter is not invariant and KVM offers
  it; the HPET on bare metal without an invariant counter
  (`Hal.HpetClock`: the counter's ticks times its period, paused and
  continued across suspend like the others). `clocksource=tsc`,
  `clocksource=hpet` or `clocksource=kvmclock` (`clock=` is the older
  spelling) chooses one that exists. While the counter is the clock and
  there is an HPET, `Kernel.ClockWatchdog` calls `HalWatchClock` once a
  second (a kernel timer's deferred call): the counter and the HPET are
  read together (again if the reads were more than 50 us apart) and the
  stretch each measured since the last check compared; more than 1%
  (at least 500 us) apart twice in a row and the clock moves to the HPET,
  continuing from the counter's time, logged (`[clock] time stamp
  counter drifts from the HPET ... the clock is the HPET from now on`),
  and the clock page is published again. With `clocksource=tsc` the
  drift is only logged. `clockdrifttest` makes the watchdog see the
  counter run 5% fast from its third check (the fallback's test). Deep
  idle states are used where the clock keeps counting in them
  (`HalClockRunsInDeepIdle`: an invariant counter, or the HPET).
- **The clock page and the HPET.** When the clock is the HPET (or
  kvmclock) the page says `ClockPageModeSystemCall` and programs make
  the system call. Mapping the HPET's register page read-only into
  programs (as Linux once did for its vDSO) would work, but the page
  also holds the comparators and the interrupt status, every read is
  an uncached device access (an exit to the hypervisor in a virtual
  machine) that is barely cheaper than the call, and the runtime and
  mlibc would need a second way of reading the page for a case that
  only old machines and `clocksource=hpet` reach: so it is not done.
- **One-shot clock interrupts.** Each processor's local APIC timer runs
  in one-shot mode (`Kernel.Clock`). Every time it interrupts, it is set
  again for the first of four things on that processor: its next 10 ms
  tick, its first timer, the first wake-up of the threads that began a
  timed wait there and, on the boot processor, the next load average
  sample. Whoever adds an earlier due time on a processor
  asks for an earlier interrupt (`RequestClockInterruptBy`, interrupts
  disabled). A late interrupt counts every tick it missed, and the ticks
  keep to their schedule (each is due 10 ms after the last was due).
- **Tickless idle.** The tick is only needed while a processor runs a
  thread: time slices (`QuantumTicks`) and the split of processor time
  between user mode and the kernel. The clock interrupt that finds a
  processor in its idle thread stops its tick (`NextTickTime` =
  `NeverDue`), so an idle processor sleeps until its next timer or
  wake-up, a device interrupt or another processor's dispatch interrupt,
  and at most 4 seconds (the longest the clock interrupt is set for at
  once). The switch to the idle thread stops it at once
  (`StopClockTick`, the clock interrupt moved to the next due time), so
  a thread that wakes, runs briefly and waits again costs no tick; the
  switch away from the idle thread starts the tick again
  (`RestartClockTick`), a whole tick later, so the thread gets a full
  time slice. Processor time stays exact (it is taken at every switch),
  the uptime and the timers come from the counter, and the load
  averages have a deadline of their own. Each processor counts its clock interrupts
  (`ClockInterruptCount`) and of those the ones that found a tick, a
  timer or a wake-up due, and the ones that came early, before the time
  the interrupt was set for (`EarlyClockInterruptCount`: one already
  waiting when the processor went idle again and moved its time on, which
  a slow, busy virtual machine such as GitHub's runners sees about once a
  wake-up, or a hypervisor's timer running a little fast), and how late
  they came in all, from the time each was set for
  (`ClockInterruptLateNanoseconds`: QEMU's multi-threaded TCG at times
  polls on through a generic timer set correctly for up to ~0.75 s, and
  the kernel self test's sleep checks allow an overrun that lateness
  explains, since a lost wake-up is a clock set too late and shows none):
  an idle QEMU guest takes about one a second
  per idle processor rather than 100; what is left is due work (in the
  test machine, netlog's 100 ms poll and the services' timers). Kernel option `tickless=off` keeps
  the tick on idle processors too.
- **Dynamic tick.** A busy processor whose running thread is alone
  (nothing in its run queues) has no time slice to end either. The
  clock interrupt that finds it so asks for the dispatch interrupt,
  which looks under the processor's scheduling lock (where the count is
  exact) and defers the tick (`DeferClockTick`, `TickDeferredUntil`) to
  a residual tick a second later. That one still charges the ticks that
  passed (the split of processor time between user mode and the kernel
  is sampled once a second then) and the next dispatch decides again.
  Whoever queues a thread on that processor sees the deferral under the
  same lock and sends it its dispatch interrupt, which starts the tick
  again a whole tick from then (`ResumeClockTick`), and so does any
  switch: the newcomer waits at most one time slice, as before. A
  switch to a thread that is then alone (the one it ran beside waited
  again, or the processor leaves its idle thread) defers the tick at
  once (`DeferOrResumeClockTickLocked` in `SwitchToThread`), so a
  thread waking now and then beside a busy one costs the busy one no
  tick (it used to cost one each time: a processor spinning beside a
  service polling every 50 ms took 20 ticks a second). The ticks a
  deferral skips are split between user mode and the kernel by time:
  while the tick is deferred, the running thread's crossings (system
  calls, interrupts and exceptions from user mode, and the returns) are
  timed on its processor (`NoteKernelEntryFromUser`, `NoteReturnToUser`,
  `ChargeDeferredTicks` in Kernel.ProcessorTime), and the residual tick,
  a resume and a reading of the times split the skipped ticks in that
  proportion; outside a deferral a crossing costs one look at a field.
  They used to go whole to the mode the last clock interrupt had found,
  and that one could be the idle loop's (a thread deferred at once as it
  was switched to was never sampled) or a moment the program was being
  loaded: usagetest's one-second busy loop was charged as kernel time
  now and then under TCG. With no crossing timed the last sample still
  decides, and a switch makes it the newcomer's (its program for a user
  thread, the kernel for a kernel thread). The kernel self
  test runs such a waker on the spinner's processor (25 sleeps and 10
  kernel timers set there, all checked for lateness) and allows at most
  10 ticks for its 35 wake-ups. An
  alerted thread (asked to end, stop or take a signal) running on
  another processor is sent a dispatch interrupt too, so it reaches its
  safe point at once rather than at a tick that may be a second away.
  `TickDeferralCount` counts the deferrals. Kernel option
  `dynamictick=off` (or `tickless=off`) keeps the 100 Hz tick on busy
  processors.
- **The clock page** (`Kernel.ClockPage`): one physical page with the
  clock's parameters (`TAbiClockPage`: the counter value at an origin,
  the uptime then and the counter's rate, from `HalDescribeUserClock`;
  the wall clock's offset and gradual adjustment, from
  `ReadWallClockState`), mapped read-only into every program (a section
  region; its address is the auxiliary vector entry
  `AuxiliaryClockPage`). The runtime reads the uptime and the wall clock
  from it with the processor's counter and no system call
  (`System.ReadClockPageTime`: a copy under the page's sequence count,
  odd while the kernel changes it, and the counter - `LFENCE; RDTSC` on
  x86-64, `ISB; MRS CNTVCT_EL0` on AArch64, where `CNTKCTL_EL1.EL0VCTEN`
  is set on every processor as its clock starts or wakes); `Sys.Time`
  (`WallClockNanoseconds`, `MonotonicNanoseconds`, `UptimeMilliseconds`),
  `Now`, `GetLocalTime` and `GetTickCount64` use it. The arithmetic is
  one include (`shared/ClockPageMath.inc`) shared by the kernel's wall
  clock, the runtime and `tools/ClockPageTest`, and the HALs convert the
  counter the same way, so the page's time is to the nanosecond what the
  system call gives. The kernel publishes the page at start, whenever
  the wall clock is set or adjusted, and when the clock continues after
  suspend to RAM. Where programs cannot read the kernel's clock (KVM's
  paravirtual clock, chosen under KVM unless the counter is invariant or
  `clock=tsc`) the page says `ClockPageModeSystemCall` and the runtime
  makes the call.
- **Timers** (`Kernel.Timers`) go on the queue of the processor that
  sets them; each queue has a lock its clock interrupt takes, and
  setting or cancelling also takes one shared lock, so that two
  processors changing the same timer cannot put it on two queues. The
  clock interrupt queues the expired timers' deferred calls.
- **Timeouts.** A thread waiting with a timeout goes on the sleep queue
  of the processor it began the wait on (under the dispatcher lock).
  That processor's clock interrupt requests the dispatch interrupt when
  the first is due, which wakes the threads due and asks for the next
  wake-up's interrupt. A wake-up already due is left out when the
  interrupt is set again, so a processor kept above dispatch level for a
  while is not interrupted over and over.
- **Never early.** A timer or timeout due at T ends at T or later by the
  counter: the APIC timer is set a little long (rounded up, plus 1/1024),
  and an interrupt that still comes early only sets itself again.
- **Suspend to RAM** turns the counter off and may restart it from zero:
  the HAL pauses the clock before sleeping (`HalPrepareForSleep`) and
  continues it from the same time after waking, before any other
  processor runs, so the uptime leaves out the time asleep and every due
  time still holds. The HPET's registers are kept before and written
  back before the clock continues; its event timer is set again from
  the broadcast's deadline, the PIT's channel 0 silenced again, and the
  watchdog starts afresh. Each processor starts its clock interrupt again as
  it wakes (`StartClockOnThisProcessor` in `WakeEntry`).
- The counters of all processors are taken to run together, as they do
  on machines with an invariant counter and in virtual machines; under
  emulation (TCG) both the counter and the APIC timer follow the host's
  real time.
- **Invariant counter and kvmclock.** `Hal.TimeStampClock` checks that
  the counter is invariant (CPUID 8000_0007h EDX bit 8: the same rate in
  every power state) and the HAL logs it. One that is not may stop in
  deep idle states, so the idle states then stay at HLT; under KVM
  (which does not say its counter is invariant unless asked) the kernel's
  clock is then KVM's paravirtual clock instead (`Hal.ParavirtualClock`,
  kvmclock: MSR 4B564D01h, one record for every processor where KVM
  says it is stable, read with a version count). `clocksource=` (or
  `clock=`) chooses. It pauses and continues across suspend to RAM like
  the counter clock.
- **What programs see.** `CallGetClockInformation` (236) gives a
  `TAbiClockInformation`: the clock source, the counter's and the local
  timer's rates and where they came from, the HPET's period, width,
  comparators, vendor, address, the comparator in use, its route and
  interrupts, the broadcast timer and its wake-ups, the watchdog's
  checks and largest drift, and whether programs read the clock page.
  `powerstat --clock` prints it (and the default listing includes it),
  timetest checks it.
- **The wall clock** (`Kernel.WallClock`) is the uptime plus an offset:
  the battery backed clock's reading at start, to the nanosecond from
  then on. It can be stepped (`CallSetWallClock`, `CallAdjustWallClock`
  at once: the offset changes and the battery backed clock is written)
  or slewed (`CallAdjustWallClock` with `AdjustGradually`: the offset
  moves towards the target at 500 parts per million of the time
  passing, so the clock runs a little fast or slow but never jumps or
  goes back; a new adjustment replaces what is left of the last). A
  step that would take the clock outside 1970 to 2200, or a gradual
  adjustment over an hour, is refused (ErrorInvalidArgument), so the
  offset cannot overflow nor reach the battery backed clock. The
  state is read without a lock under a sequence count, so any level may
  read the time. `CallGetPreciseTime` gives the wall clock or the uptime
  as seconds and nanoseconds; `CallGetTime` still gives whole seconds.
  The runtime's `Now` and `GetLocalTime` use the precise call
  (milliseconds), `Sys.Time` has `WallClockNanoseconds` and
  `MonotonicNanoseconds`. Every change of the clock is a line of the
  kernel log (`[clock] stepped the wall clock by ...`). Whoever keeps
  wall clock times as uptime deadlines registers a step routine
  (`AddWallClockStepRoutine`, at most four), called below
  DispatchLevel after every step (not a slew, and not when the time is
  read again on resume, with the other processors still frozen): the
  timer descriptors' absolute real time timers work out their
  deadlines again or are canceled (`TimerCancelOnSet`).
- **The battery backed clock's offset** (`CallHardwareClockOffset`):
  the battery backed clock holds UTC plus an offset, 0 unless the
  system settings service says it keeps local time (see "The hardware
  clock in local time" in [services-settings.md](services-settings.md)).
  The kernel knows no zones: it reads the clock at start as UTC, and
  every write (a step, setting the time) and every reading on resume
  adds the offset. `HardwareClockReinterpret` gives the offset the
  reading was in: while the wall clock is still the last reading (not
  set since: `HardwareClockIsReading`) it moves by the old offset less
  the new one, a step with the step routines called and a line in the
  kernel log (`[clock] the battery backed clock's reading is in
  UTC-21600 s: stepped the wall clock by 21600 s`); once the clock was
  set, the battery backed clock is written in the new offset instead.
  `HardwareClockSet` gives the offset from now on (daylight saving
  began or ended, another zone): the battery backed clock is written
  in it. `HardwareClockQuery` reads it (anyone); the others are
  root's, within a day either way. On AArch64 the PL031, or the
  firmware's time at start, is read and written the same way.

## Power, idle states and temperature

**Idle states** (`Kernel.IdleStates`, `Kernel.Arch.IdleStates`). The idle
thread calls `IdleProcessor`, which picks the deepest of the
processor's idle states whose target residency fits in the time to its
next clock interrupt (with the tick stopped, its next due timer), and
counts each entry (`IdleStateEntries`). Checking and waiting are one
step: interrupts go off, the processor checks again that no steal was
refused since it last looked (work left in another queue), and the
state is entered with interrupts enabled only by the waiting
instruction (STI;HLT or STI;MWAIT, whose STI takes effect after the
next instruction; on AArch64 WFI or a PSCI standby state with
interrupts masked, which still wake for a pending one), so a wake-up
cannot fall between the check and the wait and leave a processor
asleep with work to steal. The table is shared and read without a lock;
a sequence number (odd while `SetFirmwareIdleStates` changes it) makes
a reader take its copy again if it changed meanwhile.
- x86-64: state 0 is HLT. Deeper states follow Linux's intel_idle.
  Intel family 6 models it lists (`Kernel.Arch.IntelIdleModels`: Nehalem
  to Panther Lake, the Atoms from Bonnell to Crestmont, the Xeons and
  Xeon Phi; the tables in `Kernel.Arch.IntelIdleClientTables`,
  `...AtomTables`, `...ServerTables`, with Linux's hints, exit latencies,
  target residencies and flags) use their table from the start; C1
  (MWAIT 00h) is left to HLT. `Kernel.Arch.IntelIdleSelection` (pure,
  host-tested by `make intel-idle-test`) first makes the model's
  start-up update: Goldmont's IRTL MSRs give C6 to C10's latency and
  residency where set; Sky Lake S/H (5Eh) drops C8 and C9 where PC10 is
  the package limit and SGX is off; Sky Lake Xeon and Sapphire Rapids
  take core C6 figures where the package limit stops short of PC6, and
  Granite Rapids and Sierra/Clearwater Forest drop their PC6-only state
  there; Ivy Town takes the table for its package count (counted again
  when `_CST` is read). It then leaves out states marked unusable (Alder
  Lake's C1), those whose C-state CPUID leaf 5 lists no sub-states for,
  those past `maxcstate=` (by C-state number), and C3 and deeper (hint
  20h and up) where the clock stops in them; for the models that check
  against the firmware (servers, mostly: `use_acpi`), once `_CST` is read
  a state whose hint it does not list is left out unless always enabled
  (Granite Rapids and Sierra Forest match without the sub-state), and
  only where every `_CST` state is entered with MWAIT; other models
  ignore `_CST`. Models intel_idle does not list (Tiger Lake, Comet,
  Rocket and Raptor Lake, ...), Tremont (listed without a table), AMD
  and the rest have HLT only until ACPI's `_CST` gives the firmware's
  states (`Firmware.AcpiProcessorIdle`): nothing is guessed from CPUID
  leaf 5. Every processor, as it starts and as it wakes from sleep
  (`ArchPrepareIdleOnThisProcessor`), clears the model's auto-demotion
  enables (Nehalem's C1/C3, Lincroft's C6 in `MSR_PKG_CST_CONFIG_CONTROL`)
  and, where the model says so, C1E promotion (`MSR_IA32_POWER_CTL` bit
  1); Tremont does so once its `_CST` is taken (every processor then
  through `RunOnEveryProcessor`); Bay and Cherry Trail's C6 demotion
  policies (MSRs 668h, 669h) are cleared once at start. `_CST`'s
  functional fixed hardware entries are class 2, whose address is the
  hint; its I/O port entries (the read of the chipset's P_LVLx port
  enters the state, with interrupts off; the next interrupt ends it)
  are taken too. Before `_CST` every processor object is told
  what the kernel can do (`Firmware.AcpiProcessorControl`: `_OSC` with
  the processor UUID, else `_PDC`; Intel's capability bits for MWAIT
  C-states, P-states through the MSR, software coordination), since
  firmware loads its per-processor tables and answers only then. The
  firmware's deep states, and a table's C3 and deeper, are used where
  the counter is invariant (or the clock is the HPET), CPUID 5 states
  its line size and the interrupt break (MWAIT), and not under a
  hypervisor (QEMU's emulated MWAIT does not sleep with several
  processors) unless `idle=mwait` (`idle=port` for port states). Where
  the local APIC timer does not keep running in them (no ARAT) every
  state deeper than C1 is marked as stopping it, and the broadcast
  timer below wakes the processors in them. `idle=halt` keeps to HLT,
  `maxcstate=N` stops at C(N).
- AArch64: state 0 is WFI. PSCI `CPU_SUSPEND` states come from the device
  tree's `arm,idle-state` nodes (`ListDeviceTreeIdleStates`: power
  state, latencies, minimum residency) where the firmware offers
  `CPU_SUSPEND` (`PSCI_FEATURES`, which also says the power state
  format). Standby states return like WFI. **Power-down states** lose
  the processor's registers, timer and GIC interface: its state is saved
  first (`Kernel.Arch.Suspend`, as for suspend to RAM) and `CPU_SUSPEND`
  gets the start-up entry and a start-up record of the processor's own
  (`PrepareIdleWakeEntry`: power-downs come and go on many processors at
  once, so the shared record will not do; each has a small wake stack
  too); an interrupt brings it back there, it sets itself up again
  (translation, vectors, block, GIC) and resumes the saved state inside
  `ArchEnterIdleState`. Firmware may take a shallower state and return
  instead, registers kept. Power-down states and standby states marked
  `local-timer-stop` stop the timer: the broadcast timer wakes them.
  QEMU's virt machine and the Pi 5's tree have none, so WFI it is there;
  with a tree that has one (tested with QEMU and a dumped tree given
  one) the standby state is entered. `idle=wfi` keeps to WFI.
  `idle=powerdown-test` tests the way back from a lost state on QEMU
  (whose `CPU_SUSPEND` is a WFI): a made-up power-down state turns the
  processor off with `CPU_OFF`, and whatever would wake it (its due
  time, a thread made ready for it, at least every 20 ms for the device
  interrupts it takes) starts it again with `CPU_ON` through the same
  entry (`WakePoweredDownProcessor`; a wake asked for while it was on
  its way off - a flag, or an interrupt pending in `ISR_EL1` - keeps it
  on; a resumed processor asks itself for a dispatch interrupt, since
  CPU_ON brings none; a refused CPU_ON is retried by the boot
  processor's clock a millisecond later). Tested on QEMU's virt machine
  (GICv3, 4 processors): the self tests, the broadcast self test and
  timetest pass; `powerstat --check-idle` does not, by design, as the
  boot processor then starts the others every 20 ms.

**The broadcast timer** (`Kernel.BroadcastTimer`). A processor about to
enter a state whose timer stops hands its next due time (its clock
interrupt time) to a table, one slot per processor, and marks its own
timer stale (`ClockInterruptTime` = never: whatever sets it next sets it
in full, `RearmClockInterrupt`, past due times included). If that time
is earlier than the boot processor's next clock interrupt, the boot
processor is asked (a flag and its dispatch interrupt,
`ServeBroadcastRequest`) to bring its interrupt forward; its clock
interrupt (`ServeBroadcast`) sends every processor whose time has come
its dispatch interrupt, and its next one is set for the earliest time
left in the table (part of its next clock deadline). The slot is written
before the boot processor's interrupt time is read, and a dispatch
interrupt sent before the processor waits stays pending, so no wake-up
is lost. The due time handed over is the clock interrupt time, so it
covers a deferred tick's residual tick (dynamic tick) as well as timers
and wake-ups; `ResumeClockTick` and `RestartClockTick` set a stale timer
again in full. The boot processor never enters these states (it keeps time),
nor does any processor when it is the only one - unless the platform
has a timer of its own (below).

**The HPET as the broadcast timer** (`Hal.HpetEventTimer`,
`Hal.HpetInterrupts`, x86-64). One HPET comparator is the kernel's
event timer, set up once device interrupts can be routed
(`HalStartPlatformTimers`, phase one, before the other processors
start) on vector 0xD1 (the clock's level) to the boot processor. Its
route, the first that works of: an FSB message where the comparator can
and interrupt remapping is off; an I/O APIC input its route capability
allows that nothing else uses (input 2, the PIT's, with channel 0
silenced; inputs above 23); legacy replacement (comparator 0 on IRQ 0);
input 8 or a free one of 16-23. The input is kept from drivers
(`RoutePlatformTimerInterrupt`). Each way is checked before it is kept:
three matches 1 ms ahead must interrupt no more than 2 ms late, else the
next way is tried (a second round takes any that interrupts at all).
KVM's in-kernel interrupt controller has no route for input 2 (it sends
ISA IRQ 0 there instead), so under KVM the check moves on to legacy
replacement. `hpetroute=message|ioapic|legacy` forces one way.

Where the event timer runs and an idle state needs a broadcast
(`IdleStatesNeedBroadcast`: a state that stops the timer, i.e. no ARAT,
or `idlebroadcast=force`), `StartBroadcastDevice` makes it the
broadcast timer (`broadcasttimer=boot` keeps the boot processor's
clock). With ARAT nothing needs it, so it is not the broadcast device
at all and the log says `Broadcast timer: boot processor (no idle state
stops the local timer: ...)`, as Linux, which uses tick-broadcast only
for CPUs entering a `CPUIDLE_FLAG_TIMER_STOP` state and makes no HPET
clockevents with ARAT (`hpet_select_clockevents`). Apollo Lake and
Gemini Lake laptops (Pentium N4200, Celeron N4020) showed why: their
HPET misbehaves in deep package states, and the forced boot processor
broadcast check hung or panicked the boot there. The firmware's `_CST`
states, taken later by `Io.AcpiPower`, call `StartBroadcastDevice`
again, which starts the device then if one of them stops the timer
(and arms it for any processor already waiting). It is a single shared comparator rather than one per processor (that
would take as many comparators with FSB delivery as processors, which
few chipsets have, and saves only the wake-up's inter-processor
interrupt). `EnterBroadcastIdle` writes the slot, then (under a lock)
programs the comparator for the processor's due time if that is earlier
than the time it is set for (`DeviceDue`); the comparator's interrupt
sets `DeviceDue` to never under the same lock before it reads the
table, so either it sees the slot or the processor sees never and sets
the comparator itself. It wakes the processors due (`ServeBroadcast`,
from slot 0 on) and sets the comparator for the next due time. The boot
processor then may enter states whose timer stops too, and its clock no
longer takes the others' due times. Deferred ticks are covered the same
way: the due time handed over is the clock interrupt time, the residual
tick included. The HPET self test (`Kernel.Arch.TimerSelfTest`), where
the HPET is the broadcast timer, pins a thread to the boot processor
with the broadcast forced and checks ten 20 ms sleeps there, each
bounded: the processors' own timers stay set 250 ms after each due time
(`SetForcedBroadcastRescue`), so a broadcast that never comes makes a
sleep late rather than endless, the first such sleep ends the check,
and on a real machine the lateness is a warning (`CheckStrictOnly`,
`CheckTiming`); it also checks the counter against the clock over
50 ms (2%), a fresh measurement of the counter's rate against the
reference (the median of three measurements, within 2%, and the same
figure 5% too fast or too slow must not agree), a one-shot 5 ms ahead (under 40 ms late) and the
periodic mode (about one interrupt per 2 ms period). `idlebroadcast=off`
keeps to states whose timer runs; `idlebroadcast=force` treats every
state of the other processors as stopping the timer and really leaves
it at its longest (4 s), so only the broadcast wakes them on time: the
test on machines without such states. The kernel self test
(`Kernel.BroadcastSelfTest`) does that for 20 ms sleeps on the last
processor: none may end more than a second late (a missed wake takes
the stopped timer's 4 s; one 40 ms to a second late was woken, then
kept from running, as a driver's thread at start on a real machine
does, and is only logged), and it sleeps until the broadcast
woke that processor during ten of them (`BroadcastWakeCountOf`, the
wakes of that processor alone; at most 60 sleeps, at least one served).
A sleep during which something else woke the processor first - a
device interrupt, a thread the scheduler placed on it because it was
idle, a TLB shootdown, all of which a USB stick being set up during the
self tests brings - or during which a thread ran there past the
sleep's end (the processor's own timer, set again as it left the idle
loop, ends the sleep then) says nothing about the broadcast and does
not count. Counting every wake of every processor, or every device
interrupt, does not tell these apart: with a stick plugged in at that
moment the old count of ten sleeps against ten wakes failed about one
boot in five, as the test thread's processor took 28 to 40 sleeps to be
woken ten times by the broadcast.

**Performance states on PCs** (`Power.PerformanceStates`). Where the
processor has hardware P-states (HWP, `Hal.PerformanceControl`: CPUID 6
EAX bit 7) they are turned on on every processor (`IA32_PM_ENABLE`) and
given the whole range the processor reports (`IA32_HWP_CAPABILITIES`),
balanced energy preference; the processor picks its clock itself, and
the thermal limit lowers the top of the range instead of modulating the
clock. Otherwise ACPI's `_PSS` (frequencies, power, latency, control
values), `_PCT` (the performance control MSR, or an I/O port) and `_PPC`
(the fastest state allowed; read again on the processor's Notify 0x80):
a governor thread ("Performance") takes the fastest state allowed at
60 % busy or more and the slowest after three looks under 25 %, half a
second apart, as the Raspberry Pi's does; the thermal limit caps it (the
fastest state at or below that share of the top frequency), taking over
from clock modulation. The MSR is written only where CPUID says it is
there (Enhanced SpeedStep). `cpufreq=off|max|min` as on the Pi.
`CallListPerformanceStates` lists the states (the one in use, those not
allowed); the clock rate and range are in `CallGetProcessorPower`.

**Thermal zones** (`Power.ThermalZones`) are temperatures with a passive
and a critical trip point, read by a thread ("Thermal", with a large
stack for AML) as often as each says. Above the passive point the
processors are slowed a step (10 % of full speed) at every reading, to
30 % at most, and let up again a step at a time once 3 degrees below
(the lowest limit any zone asks for holds, `Power.Performance`); two
readings in a row at the critical point shut the machine down cleanly
(`RequestShutdown`). `thermal=off` only reads and shows them. The limit
is carried out by clock modulation on x86-64 (`Hal.ProcessorThrottle`,
MSR 19Ah, eighths of the time, written on each processor by the thread
moving itself from processor to processor, `Power.EveryProcessor`), or by
the Raspberry Pi's clock governor below.

- **Active cooling.** A zone's active trip points (`_AC0`, the hottest,
  to `_AC9`) each list the cooling devices that must run at or above it
  (`_ALx`: fans `PNP0C0B`, or power resources). The policy keeps the
  hottest trip point reached until the zone is 3 degrees below it, and
  the zone's routine runs the devices of that trip point and of every
  cooler one (`Io.AcpiPower`: each device once in `Power.Cooling`,
  running while any zone wants it; `Firmware.AcpiFans`: an ACPI 4.0 fan
  (`_FST`, `_FIF`, `_FPS`, `_FSL`) at its highest or lowest state, else
  its power resources' `_ON`/`_OFF` and `_PS0`/`_PS3`; its speed from
  `_FST` or the power resource's `_STA`). A cooling device a driver
  registered (`CoolingAcpiDevice`: the fan driver's, a DPTF charger's) is
  driven by the zones only if some `_ALx` lists it. `CallListCoolingDevices`
  lists them with their zone and trip point.
- **Show-only zones.** A zone with `ShowOnly` (the INT340x zones of Intel's
  DPTF, `docs/architecture/laptop-platform.md`) is read and shown with its
  trip points, and nothing acts on them: Linux binds no cooling to those
  zones and only logs their critical temperature, leaving them to the
  thermal daemon. Up to 16 zones.
- **Notifications.** A Notify on a zone reaches the policy (it only
  notes it: AML is running): 0x80 reads the zone at once, 0x81 and 0x82
  read its trip points (and fans) again first.

**ACPI** (`Io.AcpiPower`, a thread with a large stack once the namespace
is loaded): every `ThermalZone` object (`Firmware.AcpiThermal`: `_TMP`,
`_PSV`, `_CRT`, `_HOT`, `_TZP`, tenths of a kelvin; readings outside
-73 to 177 C are refused) becomes a thermal zone; batteries (`PNP0C0A`,
`Firmware.AcpiBatteries`: `_STA` bit 4, `_BIX` or `_BIF`, `_BST`) are read
then and every 10 seconds, kept for `CallListBatteries` so that no AML
runs on a caller's small stack (`TAbiBattery`: the unit, state,
capacities, rate, voltages, level, and the charge cycles - `_BIX`'s
cycle count, element 8; `_BIF` has none, and a firmware that leaves it
unknown on the one ACPI battery gets the Framework embedded controller's
count; `BatteryValueUnknown` otherwise); `_OSC`/`_PDC`, `_CST`, `_PSS` as above;
the wake devices (see Suspend to RAM). It then waits for what the
firmware's notifications bring (with no battery only for them: a wait
worked out from the last battery reading, never made, kept a processor
busy on every machine without one):
- **Processor hotplug.** A Notify 0 or 1 on a processor object (QEMU's
  `device_add` of a processor: its GPE, `\_SB.CPUS.CSCN`, the Notify):
  `_STA` says present and enabled, `_MAT` gives its local APIC or
  x2APIC entry (the id, the enabled flag); it is told the capabilities
  and brought up like the processors at start
  (`BringUpPluggedProcessor`, the start-up code prepared first if no
  processor needed it then). Removal (eject) is not done.
- **The embedded controller** (`Firmware.AcpiEmbeddedController`,
  `Io.AcpiEmbeddedController`), connected right after the tables load
  and before the devices' `_INI`: its ports from the ECDT where there is
  one, else from the `PNP0C09` device's `_CRS` (data, then command);
  the EmbeddedControl address space for AML (`RD_EC`/`WR_EC` byte by
  byte, every wait bounded so a dead controller fails the access instead
  of hanging); `_REG(3, 1)`; and its GPE taken from the method table
  (`RegisterGpeHandler`): each event's queries (`QR_EC`) run their
  `_Qnn`, which is where laptops Notify their zones, batteries and
  buttons. QEMU has neither
thermal zones nor batteries: `make acpi-power-test`
(`tools/AcpiPowerTest`) reads them from a table `make-table.py`
assembles (two zones, one with a nonsense `_TMP`; batteries with
`_BIF`, `_BIX` and an empty slot; a processor's `_CST`), and with
`--ssdt` the same zones and batteries go into QEMU through
`-acpitable file=...` (checked by hand: the zones and batteries are
listed, and a zone above its critical point powers the machine off;
`make battery-tray-test` boots with them to check powerstat's health
and cycles and the taskbar's battery icon and pop-up).

**The Raspberry Pi** (`Power.BoardClocks`, untested on the board). The
firmware (VideoCore mailbox) tells the ARM clock now, its least and its
most (`arm_freq_min`, `arm_freq`: 1.5 and 2.4 GHz on a Pi 5) and the
temperature, and sets the ARM clock (and the voltage for it) when asked
(`SetClockRate`, tag 38002h); it keeps whatever clock it started with
otherwise. A thread ("BoardClocks") looks at the busiest processor
every half second: 60 % busy or more raises the clock to the most
allowed, three looks in a row under 25 % lower it to the least, in
between it stays. The temperature is a thermal zone ("soc", read every
second, passive at 80 C - `thermallimit=` - and critical at 90 C -
`thermalcritical=`); the passive limit caps the clock (never below the
firmware's least; the firmware's own 85 C limit stays beneath).
`cpufreq=off` leaves the clock to the firmware, `cpufreq=max` and
`cpufreq=min` fix it. The SD image's `config.txt` sets no `force_turbo`,
`arm_freq` or `over_voltage` (it never did).
- **The Pi 5's fan.** The firmware does not run it for the operating
  system: Linux drives it with RP1's PWM1 channel 3 on GPIO 45
  (`cooling_fan` in the tree, inverted: high stops it). `Drivers.Rp1Pwm`
  (untested on the board: built only) sets up RP1's clock generator for
  it (CLK_PWM1 from the 50 MHz crystal, undivided, enabled; offsets and
  fields as Linux's clk-rp1) and the channel (range for the tree's
  41566 ns period, inverted, trailing-edge mark/space, latched with the
  global update bit), and `Drivers.Rp1Fan` gives GPIO 45 its first
  function (PWM1 channel 3); the governor runs the fan at 30, 50, 70 and
  100 % from `fanon=` (55 C), 5, 12 and 20 degrees above it (the tree's
  cooling levels), each level held until 5 degrees below where it
  starts. Anything that does not read back as written leaves the PWM
  unused: GPIO 45 is then a plain output (function SYS_RIO, pad
  driving, no pulls) and any speed above 0 is full speed, as before; a
  wrong clock after all would leave the pin at one level, low being
  full speed, which errs on the cool side. `fan=on` keeps it at full
  speed, `fan=off` leaves it alone. It is the cooling device "fan".

**The time and alarm device** (`Drivers.AcpiTimeAlarm`, module
`acpi-tad`, ACPI000E; `Io.TimeAlarmDevices`). The wake alarm is the
CMOS clock's (`Hal.RealTimeClock`) unless the FADT says the machine has
no CMOS clock (IAPC_BOOT_ARCH bit 5, as Linux then registers no
rtc-cmos) or `wake_alarm=tad` is given: then an ACPI time and alarm
device with the real time capability takes it, as Linux's acpi-tad
would be rtc0. Its alarm is `_STV` on the AC timer and, with DC wake,
the DC timer (seconds from now; FFFFFFFFh turns it off), its wake
device armed with it whatever its own setting and RTC_EN left off;
after waking `_GWS` says whether it fired and `_CWS` clears it. The
wall clock is set from its `_GRT` when it registers and written by
`_SRT` when the wall clock is set (a wall clock step routine), in the
hardware clock's offset as the CMOS clock is. The CMOS alarm: within a
day, or a month with the FADT's day of month alarm register, or a year
with its month alarm register too (Linux's `cmos_validate_alarm`); the
FADT's century register replaces 32h where it names one. `make
time-alarm-qemu-test` boots q35 with an SSDT's time and alarm device:
the clock read from it, `date -s` written to it, `suspend -t 6` setting
both timers, the wake read and the timers turned off (16 checks).

**Calls and tools.** `CallGetProcessorPower` (154) gives the clock
source, whether idle is tickless, the idle states and, per processor,
clock interrupts, busy and idle time and idle state entries, the clock
rate and its range, the performance limit and the fan;
`CallListThermalZones` (155) and `CallListBatteries` (156) list the rest
(`Sys.Power`), and calls 228-232 the wake sources and their alarm
(`CallSetWakeAlarm`, `CallListWakeSources`, `CallSetWakeSource`), the
cooling devices and the performance states (`Sys.BatteryFigures` puts
the batteries in words: level and state, the time left or until full,
capacities, health, cycles, voltage, rate). `powerstat` prints them (and
the performance states, fans and wake sources; `--wake INDEX on|off`
changes one), with each processor's clock
interrupts per second over a second; sysinfo shows the clock rate, the
hottest temperature and the batteries; the kernel debug shell's `power`
writes the same to the log.

**Tests.** `make acpi-power-test` also reads, from its table, four wake
devices (`_DSW` and `_PSW` told, a power resource turned on), an
embedded controller played in memory (bytes, a 16-bit field, `_REG`, a
query running `_Q42`, a dead controller timing out, a zone reading its
temperature through it), active trip points with a fan by `_FSL` and
one by its power resource, `_OSC` and `_PDC` given the capabilities,
`_PSS`/`_PCT`/`_PPC`, `_MAT` entries and a port C-state. coretest runs
`powerstat --check-wake` (the alarm listed last, an index past the end
refused, the alarm turned off and on) and checks that a user may not set
the wake alarm. The input test wakes the machine by the alarm
(`suspend -t 6`, no `system_wakeup`) and plugs a processor in.

**Tests.** The kernel self tests (`Kernel.ClockSelfTest`) check that
the clock page's time is the kernel's, and that a thread spinning
alone on a processor leaves it almost without ticks while a second
one beside it brings the tick back (both share the processor). coretest runs `powerstat --check-busy 3 20` (a thread of
its own spinning on the last processor, which must take under 20 ticks
in the quietest of three seconds - 100 with the periodic tick; about 5
are its own sampling thread's wake-up there) and `powerstat --check-idle 3 5`: the processors
that stayed idle for 3 seconds (busy under 10 %) must average under 5
clock interrupts a second that found no timer or wake-up due and did
not come early (100 with the periodic tick; the interrupts for due work
and the early ones, which depend on what else runs, are shown with the
causes but not counted), and `timetest`:
the uptime and wall clock nanoseconds never go back over 200000 reads,
agree with the seconds call, 10 sleeps of 20 ms are never early nor
more than 80 ms late, `Now` counts milliseconds, a step moves the clock
at once and back, a gradual adjustment runs it fast and a new one
replaces it.

## Several processors

- **Finding and starting them.** The MADT lists every processor by local
  APIC id. In phase 1 the boot processor gives each one a block
  (`Kernel.Processors`), an idle thread with a kernel stack, and stacks for
  double faults, NMIs and machine checks, then wakes it with INIT and two
  STARTUP interrupts (`Kernel.SecondaryProcessors`). It starts in real mode
  in a page below 1 MiB (the physical allocator keeps track of which low
  pages were free RAM and hands them out with `ClaimLowPhysicalPages`),
  running `ProcessorTrampoline.s`: protected mode, the boot processor's
  CR4, a small page table that maps that page at its own address next to
  the kernel half, EFER and CR0 (paging on), long mode, and a jump to
  `SecondaryProcessorEntry` on the idle stack. There it loads the kernel's
  page table, its own GDT and TSS, its block, the shared IDT, the boot
  processor's PAT, its system call registers and its local APIC and clock,
  and becomes its idle thread. `processors=N` limits how many start.
  A processor that does not come up within ten seconds is given up on
  (and no more are started, since they would share its start-up page);
  giving up and arriving are settled by one compare-and-exchange on the
  block's `StartClaim`, so one that arrives after it was given up on
  halts instead of joining. On AArch64, a processor that starts or
  wakes first turns on a GICv3's system register interface, since its
  priority level lives in ICC_PMR_EL1.
- **Processor errata fixes** (`Kernel.Arch.ProcessorFixes`), on every
  processor as it starts (right after its interrupt table) and again
  when it wakes from suspend to RAM, as Linux's `identify_cpu` runs
  `init_amd` and `x86_init_rdrand` per processor. AMD's
  (`Kernel.Arch.AmdZenFixes`, decided by `Kernel.Arch.AmdZenModels`
  from family, model, stepping and the boot processor's microcode
  revision, MSR 8Bh; `make amd-zen-fixes-test`), from Linux 7.3.7's
  `arch/x86/kernel/cpu/amd.c`:
  - Zen 1: MSR_AMD64_FP_CFG (C001_1028h) bit 9 (FPDSS); X86_BUG_DIV0:
    every way back to user mode (interrupt and system call return, the
    first entry of a thread, fork's child) divides 0 by 1 first
    (`ArchClearDividerOnUserReturn`), so a program's division by zero
    cannot see the kernel's last quotient (SMT stays on: Linux too only
    advises turning it off).
  - Zen 2, not under a hypervisor: MSR_ZEN2_SPECTRAL_CHICKEN
    (C001_10E3h) bit 1, MSR_ZEN4_BP_CFG (C001_102Eh) bit 33, and with
    AVX Zenbleed's chicken bit MSR_AMD64_DE_CFG (C001_1029h) bit 9 set
    while the microcode is older than `amd_zenbleed_microcode`'s entry
    for the model (an unlisted model counts as older), cleared
    otherwise. Cyan Skillfish (model 47h stepping 0): RDSEED hidden
    (MSR_AMD64_CPUID_FN_7, C001_1002h, bit 18) and not used.
  - Zen 4, not under a hypervisor: MSR_ZEN4_BP_CFG bit 5 (the shared
    BTB fix; the Framework 16's Phoenix, family 19h model 74h).
  - Zen 5 with microcode older than `zen5_rdseed_microcode`'s (or
    unlisted): RDSEED hidden and not used.
  - Families 15h and 16h (Bulldozer, Jaguar), whose firmware may not
    restore RDRAND after waking: RDRAND hidden (MSR_AMD64_CPUID_FN_1,
    C001_1004h, bit 62) on every processor, also after waking, so
    programs see none either, unless `rdrand=force`; under a hypervisor
    without the register it stays.
  Left out, as they change nothing here: erratum 1386 (XSAVES; the
  kernel saves with XSAVE), erratum 1054 and the IRPERF enable (the
  kernel does not read the instructions retired counter, C000_00E9h), erratum 1076's CPB
  bit, Zen 2's INVLPGB and Zen 5's TLBI (no INVLPGB), Zen 3's BTC_NO and
  TSA's VERW_CLEAR (no speculation mitigations chosen from them; TSA
  and `init_amd`'s LFENCE, TCE and AutoIBRS settings are outside the
  Zen functions), Zen
  4's VMSAVE/VMLOAD (no hypervisor), and Zenbleed's recheck after a
  late microcode load (none is loaded). Every register goes through the
  safe accessors (`Kernel.Arch.ModelSpecificAccess`, like Linux's
  `msr_set_bit`): a #GP inside `ModelSpecificAccess.s` is recovered by
  the exception handler as a failed access, so a hypervisor lacking one
  (KVM raises it; QEMU's emulator ignores writes) costs nothing. Then,
  on any vendor, Linux's RDRAND sanity check
  (`Kernel.Arch.HardwareRandomSamples`): eight reads, each must succeed
  and at least five must differ from the one before, or the kernel
  stops using RDRAND and RDSEED on every processor. The boot
  processor's start-up writes one `[cpu]` line with what was done; the
  wake path writes nothing. `make topology-test`, `suspend-idle-test`
  and `clock-sources-test` take `QEMU_CPU` (`EPYC`, `EPYC-Rome`,
  `EPYC-Genoa`, `EPYC-Turin`; with `ACCEL=kvm` add
  `vendor=AuthenticAMD`, and `-hypervisor` for the gated fixes) to run
  on an AMD model.
- **Publishing a block.** A new block is in the table before the count
  of started processors is raised (release store; `ProcessorTotal` is
  an acquire load), and set up before `IsOnline`: AArch64 orders
  neither by itself.
- **Per-processor data.** Each block holds the running thread, the idle
  thread, the scheduler's per-processor state, the loaded address space,
  the descriptor tables and the kernel stack for system calls. Kernel code
  reaches its own block through the GS base; user code may change GS, so
  every entry from user mode and every return to it does SWAPGS (the
  interrupt entry checks the saved code selector; the system call entry
  always swaps). An NMI or machine check may arrive between SYSCALL and
  its SWAPGS, where the saved selector says kernel but GS is the
  user's, so for those two vectors the entry reads the GS base MSR
  instead and swaps only a user base (noting it in the vector's unused
  error code slot for the way out). The running thread is read with one GS-relative load, so
  `CurrentThread` cannot be torn by a move to another processor; anything
  else in a block is only used at DispatchLevel or above.
- **Scheduling.** Each processor has its own run queues and its own
  scheduling lock (see Scheduling); the dispatcher lock, for wait queues,
  is shared. Each
  processor has its own one-shot clock interrupt for its time slices, its
  timers and its threads' timeouts (see The clock and timers). When a
  thread becomes ready, an
  idle processor (or the one running the least important thread, if that
  is less important) is sent its dispatch interrupt as an IPI. The handoff
  of the processor's lock (and of the dispatcher lock, when the old
  thread blocked or exited) across a switch also guarantees that a
  thread which just switched away is not picked up elsewhere before its
  registers are saved, and that a terminated thread's stack is not freed
  too early. Exited threads are released by the "ThreadReaper" system
  thread (`Processes.ThreadReaper`), which the idle thread wakes when
  the terminated list holds one and which also looks once a second: the
  last reference to a process deletes it (closing its handles,
  destroying its address space), which may wait on mutexes, and the
  idle thread must never wait. Lowering a running thread's priority
  asks its processor to reschedule; the time slice flag the clock
  interrupt sets is read and cleared by the dispatch interrupt in one
  atomic exchange. A deferred call never runs on two processors at
  once: one queued again while it runs waits in the queue for that run
  to end and is then run again by the same processor.
- **TLB shootdown.** After removing a mapping, the page table code
  invalidates it locally and, outside its lock, calls
  `InvalidateRemoteTranslations` (`Kernel.InterProcessor`): every other
  processor for a kernel address, only those with that address space
  loaded for a user address. It invalidates the run on the calling
  processor too, at DispatchLevel: between the page table lock and the
  call the thread may have been preempted and moved to another
  processor, which the loop over the others skips, and that one kept a
  translation to pages freed and handed out again (a bounded request's
  buffer written into a block cache write's heap memory, and a freed
  heap block found with a zeroed header, in the TCG clock test and the
  bounded request stress test). Each processor publishes the address space
  it loads before switching CR3, so a processor either receives the
  request or only ever sees the changed table. The sender waits at
  DispatchLevel with interrupts on for all acknowledgements; page faults
  are therefore resolved with interrupts on, so a processor spinning on a
  lock in the fault path can still answer. Ranges are unmapped in runs of
  up to 32 pages with one request per run; the physical pages are freed
  only after the run's request was answered. Calling it with interrupts
  disabled or above DispatchLevel is a panic, since such a sender could
  never answer a shootdown that started first. A request must also never
  get lost: in xAPIC mode an IPI is sent by writing the destination
  register and then the command register, and an interrupt in between
  that sends an IPI of its own (the clock asking for a dispatch
  interrupt) would redirect it, so `Hal.LocalApic` sends with interrupts
  disabled. Each target has a pending flag of its own, which the sender
  sets and the target clears; a target that never answers is named in
  the panic (parameter 4, its processor index). A processor frozen for
  suspend to RAM does not answer requests: before halting it clears its
  flag and stops answering, so senders skip it, and once woken (its
  local APIC set up again) it answers again and only then flushes its
  TLB. Processors woken first run and shoot down while the others are
  still frozen, and INIT would throw away a request waiting at a frozen
  one.
- **Panic.** The panicking processor stops the others with an NMI before
  printing; the debug output lock records its owner's processor number,
  so nested messages on one processor and messages from different
  processors are told apart.
- **Devices** interrupt the processors in turn: each interrupt connection
  (an I/O APIC route or an MSI address) goes to the next processor other
  than the boot processor, which keeps time. For that the processors are
  started in phase 1 right after the ACPI tables and interrupt routing
  (`InitializePlatformTables`), before any driver connects.
