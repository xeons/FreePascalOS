# Hardware errors

<!-- summary: hardware error records: x86 machine checks (banks, CMCI, AMD SMCA threshold and deferred interrupts, the poll, the #MC handler), ACPI APEI (HEST's generic sources, BERT, ERST, EINJ), CPER decoding, PCIe AER and DPC with driver error routines, the record stream, hwreport and Device Manager, arm64, the tests -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

Hardware reports its own faults through several channels: the
processor's machine check banks, PCI Express Advanced Error Reporting,
and the firmware, which on many machines sees errors first and hands
the kernel CPER records. Migration phase 9a of the driver framework
([driver-framework-recovery.md](driver-framework-recovery.md), "Hardware error records")
gathers them all into one stream of decoded **hardware error records**,
modeled on Linux's RAS code (`arch/x86/kernel/cpu/mce/`,
`drivers/acpi/apei/`, `drivers/pci/pcie/aer.c`, `dpc.c`, `err.c`,
`drivers/firmware/efi/cper*.c`). That code is GPL-2.0-only, so it was
read for its behaviour only; register layouts are from Intel's SDM
(volume 3, chapter 16), AMD's PPRs and the public SMCA documentation,
UEFI 2.10 appendix N, ACPI 6.5 chapter 18 and PCIe 6.0.

## The record stream

A record (`TAbiHardwareErrorRecord`, `shared/Abi.HardwareErrors.inc`)
has a sequence number, the time since start and the wall time, the
source (machine check, PCIe AER, PCIe DPC, firmware GHES, boot error
region, error record store), a severity (**corrected**,
**recoverable**, **fatal**, **informational**), the component
(processor, cache, memory, PCI device, platform), the device node it
belongs to where one is found (a PCI function's node, through its
segment/bus/device/function), the physical address where valid, flags
(previous boot, deferred, overflow, a program ended, a storm, the page
retired, the device recovered, the kernel panicked, not logged), a
location ("CPU 2 bank 4 (ls)", "0000:00:1c.0", "DIMM_A1"), a
summary line, the decoded fields one per line, and up to 256 raw bytes.

- **The ring** (`Io.HardwareErrorRecords`): the last 128 records under a
  spin lock, with counts per source and severity, per device node (64
  nodes: counts by severity, the last record, and a warning when ten
  corrected errors came within an hour, `Io.HardwareErrorRates`), and the
  previous boot's count. Submitting a record posts a
  `DeviceEventHardwareError` on its node.
- **The log**: one line per record under the tag `hardware`, at most 10
  of a kind (source, severity, location) in 5 seconds, the next line
  saying how many were left out (Linux's ratelimit defaults); fatal and
  previous-boot records always; recoverable and fatal ones with their
  details.
- **The pending slots** (`Io.HardwareErrorPending`): 64 lock-free slots
  of raw registers (claimed by compare-exchange, ordered by a ticket),
  the only thing the machine check handler, NMI handlers and interrupt
  handlers write. Dropped entries are counted.
- **The HardwareErrors thread** (`Io.HardwareErrorService`) turns
  pending entries into records (a decoder per kind) and runs the
  pollers (machine check banks, polled GHES sources, ports without an
  interrupt). It wakes when told (a deferred call from an interrupt) or
  at the next poll, at least once a second, so what an NMI or a machine
  check left is taken within a second.
- **`/dev/hardwareerrors`** (`Io.HardwareErrorsDevice`): reading returns
  the records newer than the reader's last (ErrorWouldBlock when none);
  control calls return the summary (`ControlHardwareErrorsGetSummary`),
  the first record after a sequence, optionally of one node
  (`...ReadRecord`), a node's counts (`...NodeCounts`), and inject an
  error through the firmware (`...Inject`, root only, `einj=on`).
- **hwreport** writes a "Hardware errors" section (how errors are
  watched: banks, features, AER ports, firmware tables and sources; then
  every record, previous boot's included); `hwreport --errors` prints
  only that. **Device Manager** shows a device's counts, the warning and
  its last three records on the Overview page (`Devices.HardwareErrors`
  in libdevices).

## Machine checks (x86-64)

`Kernel.Arch.MachineCheckBanks`, `...MachineCheckException`,
`...MachineCheckDecode`, `...MachineCheckStorms`, `...MachineChecks`.

**Setting up.** The boot processor reads the vendor (Intel; AMD and
Hygon), family, model and stepping, `MCG_CAP` (banks, `MCG_CTL`, CMCI,
software error recovery, LMCE) and, on AMD, CPUID 8000_0007 EBX
(overflow recovery, SUCCOR, scalable MCA). Each processor then, as
Linux's `mcheck_cpu_init`: allocates its banks, sets `MCi_CTL` to all
ones except where a quirk says otherwise (AMD family 15h bank 4's GART
walk error bit, K7's bank 0, Intel before model 1Ah never writes bank
0), sets `MCG_CTL` when present, logs what the banks held from before
the reset (Linux's bootlog: not on AMD before family 11h nor Intel
before Yonah; `mce=bootlog`/`mce=nobootlog` override), clears the
status registers, and sets CR4.MCE. `mce=off` leaves machine checks
off; `mce=no_cmci` and `mce=no_lmce` as in Linux.

- **Intel**: CMCI is claimed bank by bank (the first processor whose
  `CMCI_EN` sticks owns a shared bank), threshold 1 (Linux's
  `CMCI_THRESHOLD`), the LVT CMCI entry at `MachineCheckThresholdVector`
  (C0h); banks without it are polled. Local machine checks (LMCE) are
  turned on when `MCG_CAP` has them and the firmware locked
  `FEATURE_CONTROL` with LMCE allowed.
- **AMD with SMCA (Zen: the Framework 16's Ryzen 7040)**: `MCA_CONFIG`'s
  MCAX bit acknowledged, the deferred error interrupt type set to APIC
  where the bank supports it and it is unset, the threshold interrupt
  enabled where present; the extended LVT entries `MSR C000_0410`
  names (threshold offset bits 15:12, deferred 7:4) point at C0h and
  C1h (`MachineCheckDeferredVector`). Each bank's type comes from
  `MCA_IPID` (hardware id and MCA type: 47 types, Linux's
  `smca_hwid_mcatypes`), its threshold blocks (`MCA_MISC0` and the
  blocks it points to) count to 4095 and interrupt (Linux's
  `threshold_restart_block`). Non-SMCA AMD processors are polled.
- **The poll** (Linux's `mce_timer_fn`): every bank without an
  interrupt (all of AMD's, as Linux does), on every processor through
  `RunOnEveryProcessor`, every 5 minutes; halved after a poll that
  found something (down to 10 ms), doubled after one that did not;
  once a second while a bank is in a storm. `mce.interval=SECONDS`
  sets the longest interval (Linux's `check_interval`).
- **What is logged** from a poll or an interrupt is Linux's
  `should_log_poll_error`: valid, corrected, or with SER an uncorrected
  error that was not signaled (UCNA) or not enabled; on SMCA also
  `MCA_DESTAT`'s deferred errors. Known false reports are dropped
  (Linux's `filter_mce`: Cezanne A0's disabled errors, family 17h
  models 10h-2Fh's IF bank, Intel's HSD131 and its relatives).
- **Storms** (Linux's `mce_track_storm`): a 64-bit history per bank,
  one bit a second; five set begin a storm (Intel: the CMCI threshold
  raised to 32749; AMD: the threshold interrupt off) and the bank is
  polled each second; thirty quiet polls end it.

**The exception (#MC).** The entry runs on its own stack (IST 3); one
from user mode first moves its frame to the thread's kernel stack (as
Linux's `sync_regs`), so the program can be ended. The handler takes
no lock, signals nothing and allocates nothing (checked by
`make interrupt-handler-check`, which knows machine check and NMI
handlers and is stricter for them):

1. Each bank with a valid error is graded by Linux's rules
   (`severity.c`: Intel's table, first match wins - overflow, PCC,
   UCNA, SRAO, SRAR in a program or in a user copy; AMD's: PCC, then
   uncorrected in a program with SUCCOR, deferred, poison); corrected
   and unsignaled errors are left for the poll.
2. Intel broadcasts a machine check: unless it is local
   (`MCG_STATUS.LMCES`), all processors meet in the handler, the first
   leads, each says the worst it saw, and they wait for each other at
   most a second (Linux's `monarch_timeout`). AMD's are local.
3. A panic-level error: the leader decodes every processor's errors
   (no heap), writes them, has the worst one kept in the firmware's
   error record store, and panics (`PanicHardwareError`, 0Dh); the
   others stop.
4. Otherwise: an action required data load in a user copy makes the
   copy fail (the system call returns an error, Linux's
   `MCE_IN_KERNEL_COPYIN`); an uncorrected error in a program (or
   one without a valid restart IP) ends its thread, which the
   program's exception handling turns into ending the process; the
   banks and `MCG_STATUS` are cleared and the events queued. The
   thread then decodes them and retires the page of a memory error
   with a usable address (uncorrected or deferred: Linux's
   `memory_failure`, here `RetirePhysicalPage`: taken out of the free
   lists at once, or when its owner frees it).

**Decoding** (`DecodeMachineCheck`): the location (processor,
bank and, on SMCA, its type's short name and instance), the summary
(the bank type's long name or the error code's class: memory
controller, cache hierarchy, TLB, bus and interconnect, internal
timer and unclassified, with transaction type, memory/IO, level and
participation; `MCA_STATUS[21:16]`'s extended code on AMD), the
severity in words with Linux's rule message, and each register:
status bits by name, `MCi_ADDR` masked to `MCi_MISC`'s lowest valid
bit (or SMCA's [55:0] with its LSB field), the address mode, `MCA_SYND`
and `MCA_IPID`, `MCG_STATUS`, the IP when it is valid.

## The firmware's error interfaces (APEI)

`Firmware.ApeiTables` (the tables), `Io.ApeiRegisters` (registers and
serialization instructions), `Io.GenericErrorSources` (HEST and BERT),
`Io.ErrorRecordStore` (ERST), `Io.ErrorInjection` (EINJ),
`Firmware.CperRecords` (CPER).

- **HEST**: every generic hardware error source (types 9 and 10) with
  its error status address register, its notification and, for
  version 2, its read acknowledge register; the other entries counted,
  and whether machine checks or AER are "firmware first". Polled
  sources are read at their interval (at least a second); SCI and GPIO
  sources when the hardware error device (PNP0C33) gets a Notify (and,
  as a safety net, every second); NMI sources from an NMI handler
  (`AddNonMaskableInterruptHandler`): the block's status is looked at,
  a fatal one panics there, anything else is left for the thread.
  Other notifications (external interrupt, GSIV, CMCI and MCE-notified;
  arm64's SEA, SEI and SDEI) are read every second: Linux connects
  them to their interrupts, which the kernel does not yet.
- **Reading a block** (Linux's `ghes_proc`): the status register gives
  the block's address (mapped once, again if it moves); a block with
  status is copied out, its status cleared and, for version 2, the read
  acknowledged (`(value & preserve) | write`), and each CPER section
  becomes a record. A fatal block panics (Linux's `__ghes_panic`) with
  its records printed and kept. Uncorrected memory errors with an
  address retire the page.
- **BERT**: at start, every error status block in the boot error region
  becomes a previous boot's record.
- **ERST**: every register and the error log address range are mapped
  at start, so a record can be written as the kernel panics, with no
  lock or heap (an atomic flag keeps the panic path off a store the
  thread is using). A fatal record is written as a CPER record with
  one section of the kernel's own (`KernelRecordSection`, the whole
  `TAbiHardwareErrorRecord`). At start the store's records are read
  (GET_RECORD_ID until it says none or repeats, as Linux walks them):
  each section a previous boot's record; the kernel's own are then
  cleared, others' left. A store whose range is NVRAM is not used
  (Linux neither).
- **EINJ**: only with `einj=on`, for tests, through `/dev/hardwareerrors`
  as root: the error type (with an APIC id, a memory address and range
  or a PCIe function through SET_ERROR_TYPE_WITH_ADDRESS's parameter
  block where the table has it), EXECUTE_OPERATION until not busy, the
  command status, the trigger table's actions, END_OPERATION.
- **The instructions** (`RunApeiAction`): Linux's semantics - reads
  shift by the register's bit offset and mask, writes mask, shift and
  keep the other bits with PRESERVE_REGISTER, GOTO and
  SKIP_NEXT_IF_TRUE move the instruction pointer within the action,
  stalls are at most 50 us each, busy waits and the action give up
  after a second. MOVE_DATA maps, so it is not for the panic path.
- **CPER** (`Firmware.CperRecords`): generic error status blocks
  (entries of revision 3 with their time stamp), CPER records and
  their section descriptors, and these sections in full: processor
  generic, IA-32/x64 (local APIC id, its error information structures
  by GUID), ARM (MPIDR, MIDR, error information with virtual and
  physical addresses), platform memory and memory 2 (status, address
  and mask, node/card/module/bank/device/row/column/bit, error type,
  rank, SMBIOS handles), PCI Express (port type, command and status,
  the function and its ids, serial number, bridge registers, the AER
  capability's registers decoded as below). Others are named by GUID
  and kept raw.

The platform's own `_OSC` APEI bit (in `\_SB._OSC`) is not touched:
Linux asks for it to tell the firmware the OS handles GHES. Firmware
that only enables GHES after that bit stays silent; on the two laptops
that is to be seen in their logs ("firmware error sources: 0
generic" with a HEST present).

## PCI Express: AER and DPC

`Io.PciHostControl`, `Io.PciErrorReporting`, `Io.PciErrorDecode`,
`Io.PciErrorRecovery`.

- **Who drives them**: each PCI host bridge's `_OSC` is asked as
  Linux's `negotiate_os_control` does: support for extended
  configuration space, ASPM, clock PM, segments and MSI; control of
  native hot plug, AER, the PCI Express capability structure and DPC;
  first as a query, then for what the query granted. AER is native in
  a segment only if every bridge of it granted AER and the capability
  structure; DPC also needs DPC granted. Without ACPI (a device tree)
  the kernel drives them; with ACPI but no `_OSC`, the firmware keeps
  them. `pcie_ports=native` and `pcie_ports=compat` as in Linux.
  Power management events are not asked for (the kernel has no PME
  service yet).
- **Every bridge**, whoever drives AER (Linux's `pci_configure_serr`):
  SERR# enable in Bridge Control, without which a bridge forwards no
  ERR_ message from below.
- **Every function** of a native segment (Linux's `pci_aer_init`): AER
  status cleared, advisory non-fatal errors unmasked where it reports
  errors by role, Device Control's correctable, non-fatal, fatal and
  unsupported request reporting on; ECRC as the firmware left it
  (Linux's default policy). Functions that arrive by hot plug can be
  given the same with `EnablePciFunctionErrorReporting` (not called by
  `Io.PciHotplug` yet).
- **Root ports and event collectors** (`aer_enable_rootport`): system
  errors on error messages off in Root Control, the root status
  cleared, the interrupt connected (MSI-X - a port's table is in its
  type 1 header's BAR 0 - or MSI, else the INTx line;
  with neither, polled each second), Root Error Command on for all
  three kinds. **DPC** on root and downstream ports where native:
  status cleared, triggered by ERR_FATAL with its interrupt (Linux's
  `dpc_probe` defaults). The port's interrupt is AER's and DPC's; PME
  and hot plug interrupts would share it (hot plug is polled today).
- **The interrupt** reads and clears the root error status, with the
  error source id, or a DPC trigger's status (the trigger itself stays:
  the link stays down until recovery), into a pending slot, and wakes
  the thread by a deferred call. There (Linux's `aer_isr_one_error`):
  the function is found by its requester id, or every function below
  the port with an error of that kind when several reported; its
  status becomes a record (correctable bits; uncorrectable bits split
  into fatal and non-fatal by its severity register; the first error
  pointer; the TLP header when the error logs one; the port it was
  reported to); correctable and non-fatal status is cleared at once.
- **Recovery** (Linux's `pcie_do_recovery`) of what is below the port
  above the function (or the function itself if it is a port or an
  integrated endpoint): each bound driver's `ErrorDetected` (normal
  after a non-fatal error, frozen after a fatal one or containment)
  votes; frozen links are reset - the DPC trigger released, else a
  secondary bus reset - with every function's configuration space saved
  and written back; then `MemoryAccessEnabled` or `LinkReset`, then
  `ResumeAfterError`, and the AER status cleared. These are optional
  fields of `TDriverDescription`; a bound driver without
  `ErrorDetected` votes "no routine" and recovery fails, as in Linux.
  The record says how recovery went. **Hook for phases 3 and 9**: what
  needs a driver stopped and started (recovering a device whose driver
  has no error routines, or the frozen case) calls the restart routine
  `SetPciRecoveryRestart` installs; none is installed until drivers
  have stop paths, so such recoveries report "needs the drivers
  restarted" and leave the device as the error left it (a contained
  port stays contained).

## arm64

What applies there:

- The RAS extension (`ERR<n>*` record registers, `ERXSTATUS_EL1` and
  friends, the FHI/ERI interrupts) is the machine check banks' analogue.
  Linux drives it only through firmware (APEI, the ARM Error Source
  Table AEST is not used by mainline for kernel-first handling); the
  kernel does not read the registers either. Synchronous external
  aborts and SErrors still end in the exception path's panic.
- Firmware first is the arm64 way: HEST's GHES with SEA, SEI, SDEI or
  GSIV notifications, CPER processor sections of the ARM type. The
  generic parts - HEST, BERT, ERST, EINJ, CPER including the ARM
  processor section, GHES polling - are built for arm64 too; the
  sources are read every second, since SDEI (a firmware call
  interface with its own entry points) and SEA/SEI delivery into GHES
  are not implemented. QEMU's `virt` machine with `ras=on` has a HEST
  with a GHES source notified by GPIO (the GED device's Notify).
- PCIe AER is the same code (Io.PciErrorReporting is architecture
  independent); on a device tree machine (the Pi 5's RP1 link) it is
  native.

## Linux parity, and what differs

- Machine check severities, the logging rule, the poll's interval,
  storms, CMCI ownership, SMCA configuration, threshold blocks and the
  quirks above follow Linux 7.3's code. The correctable error collector
  (CEC: soft offlining a page after repeated corrected errors) is not
  implemented; corrected memory errors are counted and logged only.
  Linux's `mce_notify_irq`/mcelog, EDAC drivers and AMD's address
  translation to DIMMs (`amd_atl`) are not: a memory error names the
  bank (UMC instance) and the address, not the DIMM.
- Linux kills a process on SRAR by sending SIGBUS to the task after
  `memory_failure`; here the thread is handed to the user exception
  handler (the process ends with the machine check named). SRAO and
  deferred errors retire the page but do not end its users.
- GHES: Linux's NMI and SEA paths copy the block into an NMI-safe pool
  and process it in irq work; here the NMI only looks and leaves the
  copy to the thread within a second. GHES sources' error thresholds
  (`polling_threshold_*`, `error_threshold_*`) are ignored, as in Linux.
- ERST: Linux keeps records for pstore until user space erases them;
  the kernel clears only its own after reporting them.
- AER: Linux's per-device statistics in sysfs are the per-node counts
  here; ECRC policy options, the `aer_inject` software injector, CXL and
  RCEC-associated endpoints walking (`pcie_walk_rcec`) are not done;
  eDPC's RP PIO errors are not read.

## On the laptops

What to look for in the boot log (`[hardware]`, `[pci]` lines):

- **Framework 16 (Ryzen 7040, Zen 4)**: "machine checks: AMD, N banks,
  scalable MCA, ... recovery from uncorrected errors, M with the
  corrected error interrupt, K with the deferred error interrupt" - the
  threshold and deferred interrupts need the extended LVT entries the
  firmware names in `MSR C000_0410`; if either count is 0 the banks are
  only polled. The UMC banks (type `umc`) are where DRAM ECC errors show
  (the laptop's DDR5 has on-die ECC only, so few will). `_OSC granted:`
  for segment 0 should include AER (Linux on this machine gets native
  AER). The HEST, if present, lists GHES sources; a BERT region may
  hold records of a previous crash.
- **MSI Raider GE76 (Alder Lake)**: "machine checks: Intel, N banks,
  CMCI, local machine checks, software recovery" (LMCE only if the
  firmware locked FEATURE_CONTROL with it). Hybrid cores share some
  banks: each is claimed by one processor's CMCI. Root ports should
  report "error reporting (AER)" and, on Alder Lake's PCH ports, "and
  containment (DPC)" only if `_OSC` granted DPC.
- Either: `hwreport --errors` lists everything; a record that comes
  often (a corrected PCIe error from a marginal link, typically the
  dGPU or the Wi-Fi card) shows in Device Manager with the warning.
  `einj=on` only if the firmware's EINJ is enabled in its setup (and
  never on a machine whose data matters).

## Tests

- `make hardware-error-test` (host, `tools/HardwareErrorTest`): Intel
  and AMD severity rules (corrected, UCNA, SRAR in a program, a user
  copy and the kernel, SRAO, PCC, overflow; AMD deferred, PCC,
  SUCCOR), SMCA bank types, decoded records with masked addresses,
  storms, the log rate limit and the warning window, a generic error
  status block with memory and PCIe sections, the kernel's CPER record
  read back, HEST/BERT/ERST parsing, AER and DPC words.
- `make hardware-errors-qemu-test` (`scripts/test-hardware-errors.py`):
  q35 with a virtio network adapter (`aer=on`: QEMU's e1000e cannot send error messages, its Device Control reporting bits being read-only zero) behind a root port and `acpi-erst`; AER errors
  injected with `pcie_aer_inject_error` (correctable and non-fatal),
  machine checks with the monitor's `mce` (a corrected one found by
  the poll, an action required data load ending a running program, a
  fatal one panicking), the fatal record read back from the store after
  `system_reset`, and `hwreport --errors`.
