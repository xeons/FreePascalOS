# Driver framework: runtime power (phase 4a, as built)

<!-- summary: Phase 4a as built: the runtime power core (Linux's runtime PM rules, one worker thread), PCI D-states and PME, ACPI device power and power resources, PCI ports, system sleep's direct complete, the standby constraint check, NVMe APST; policy defaults against Linux, the differences kept on purpose, the tests, and what is left of 4a -->

This is a part of the [driver framework](driver-framework.md) design
(its "Power management" section is the plan); the phase's row is in
[the status note](driver-framework-status.md). Every rule here was read
from Linux 7.3.7 first and compared with it again after it was written;
the differences kept are listed with each part.

## The core

**The state machine** (`kernel/io/Io.RuntimePowerEngine.pas`) is Linux's
`drivers/base/power/runtime.c` without the kernel around it: a record per
node (`TDeviceNode.Power`) with the status (active, resuming, suspended,
suspending), the use count, the active children count, ignore-children,
the disable depth, the policy (allowed: Linux's `power/control`),
no-callbacks, the failure flag (`runtime_error`), the idle delay with
the last busy time (autosuspend), one pending request, the deferred
resume, the resume latency limit, and counters. It decides; the caller
locks, runs routines and keeps time. The checks are Linux's, in
Linux's order (`rpm_check_suspend_allowed`: failure, disabled, not
suspended-yet-busy, use count, active children, latency 0; then the
autosuspend expiration). New records start as `pm_runtime_init` makes
them: suspended, disabled once, allowed.

**The kernel side** (`kernel/io/Io.RuntimePower.pas`):

- one spin lock over every record; one thread, `RuntimePower` (priority
  18, a 256 KiB stack because a PCI device's companion runs AML), runs
  every request, timer and routine at passive level. Holds and releases
  from other threads only ask it; `HoldDevicePower` (Linux's
  `pm_runtime_get_sync`) waits for its answer (30 s at most);
- buses register their side (`RegisterRuntimePowerBus`): what to do
  before a driver starts and after it is removed, the suspend, resume
  and idle routines that call the driver's (`CallDriverRuntimeSuspend`
  and so on), and the state in words for Device Manager;
- the device manager calls in where Linux's driver core does: the
  parent is held while a driver starts (`driver_probe_device`), the bus
  holds the device for its driver (`local_pci_probe`) until the driver
  says it takes part (`DeviceSupportsRuntimePower`), the device is held
  for its stop (`pci_device_remove`), its settings are put back after
  the removal (`pm_runtime_reinit`) and the holds the driver left are
  counted as leaks (said, given back, and added to the removal check);
- suppliers are held through the node's links (Linux's
  `DL_FLAG_PM_RUNTIME` links): every link but parent, ordering,
  composite part and partner links, and not dropped cycles or
  unresolved ones;
- a device whose resume fails is logged and its driver restarted in a
  thread of its own (`PowerRecovery`, the stop-and-start restart with
  force), not left dead;
- Device Manager shows `power.runtime` among a node's properties:
  `suspended D3hot, 0 holds, auto, 200 ms` (status, bus state, holds,
  active children, policy, delay, failed).

**Driver routines** are three fields of the driver description:
`RuntimeSuspend`, `RuntimeResume` (answering done, busy or failed) and
`RuntimeIdle`. The KPI routines are listed under the device manager in
`kernel/programming-interface.list`.

Differences kept on purpose:

- One thread runs everything, so an asynchronous request that finds
  another in progress is deferred, as Linux's `RPM_NOWAIT` callers are,
  and nothing runs in interrupt context: Linux's `irq_safe` devices do
  not exist. Holds are asked up to dispatch level, never in an
  interrupt handler.
- The resume latency is a number in the record (0 forbids suspending),
  not a PM QoS list; nothing requests it yet.
- A link is counted once per consumer, as Linux's `rpm_active` is, but
  without its separate reference.

**Options**: `power.runtime=off` (no record is ever enabled: every device
stays up), `power.runtime.on=DRIVER[,DRIVER]` (those drivers' devices
stay up, Linux's `power/control` "on"), `power.runtime.auto=...` (they
may suspend whatever the driver chose), `power.runtime.log` (each
suspend and resume logged).

## PCI

`kernel/io/Io.PciPower.pas`, from `drivers/pci/pci.c`, `pci-driver.c`
and `pci-acpi.c`:

- every function's node is set up as `pci_pm_init` does: PME off,
  runtime power forbidden (Linux's default for PCI devices), active and
  enabled; the bus holds a device for its driver while it starts, up in
  D0 first (`pci_power_up`);
- suspend (`pci_pm_runtime_suspend`): the driver's routine, the
  configuration space saved, wake armed if the device can wake
  (`__pci_enable_wake`: PME and the companion's `_DSW`), the target
  state chosen (`pci_target_state`: the companion's deepest allowed for
  S0, else D3hot, the deepest the PME support allows when waking), then
  `__pci_set_power_state` (D3hot by the capability with its 10 ms wait,
  D3cold through the companion after D3hot, the children marked D3cold
  with it);
- resume: `pci_power_up` (the companion to D0, the capability to D0
  with the waits and the ready poll of up to 60 s), the configuration
  restored when the device lost it (no `No_Soft_Reset`), wake disarmed,
  the driver's routine;
- PME: the status checked and cleared, devices without a working PME
  interrupt polled every 1000 ms (`pci_pme_list_scan`'s `PME_TIMEOUT`),
  and the companion's device-wake notification (0x2) resumes the device
  through a deferred path;
- ports (`kernel/drivers/bus/Drivers.PciBridge.pas`) suspend only when
  `pci_bridge_d3_possible` says so: PCI Express root and downstream
  ports, not hotplug ones, platform support or a BIOS of 2015 or later
  on x86, not on the three boards Linux lists, and only while every
  device below allows D3 (`pci_dev_check_d3cold`). Then Linux's port
  driver policy: 100 ms delay, allowed.

Differences kept on purpose:

- **Hotplug ports always stay up** (Linux lets some go to D3 with
  pciehp's own runtime power, which this kernel's hot plug does not
  have): less aggressive than Linux.
- Functions found in a low power state at boot are brought to D0 when
  their driver starts, not at enumeration.
- Only the first 256 bytes of configuration space are saved and
  restored (no extended capabilities: no LTR, L1 substates or resizable
  BAR state yet); ASPM is not touched, and `_REG` is not run on
  transitions.

## ACPI devices and power resources

`kernel/io/Io.AcpiDevicePower.pas`, from `drivers/acpi/device_pm.c`,
`power.c` and `scan.c`:

- power flags as `acpi_bus_get_power_flags` reads them: manageable with
  `_PS0` or `_PR0`, `_PSC` read explicitly, each state valid with its
  `_PRx` or `_PSx`, D0 and D3hot always, D3cold only with `_PR3`;
- every PCI function's companion initialized as it is attached
  (`acpi_bus_init_power`: its state read, the resources of that state
  counted), so a resource shared with a port is not turned off under
  another device when the port suspends;
- power resources counted per user: `_ON` when the first takes it,
  `_OFF` after the last lets go, a list turned on in order and off in
  reverse, a failure undone;
- `acpi_device_set_power`'s order (resources on before `_PS0`, `_PS3`
  before resources off; D3cold as D3hot plus the resources off);
- the S0 state for a device (`acpi_pm_device_sleep_state`: `_S0W` when
  it wakes the system through `_PRW`), and wake arming counted per
  user: `_PRW`'s resources on, then `_DSW(1, 0, 3)` or else `_PSW(1)`;
  disarmed with `_DSW(0, 0, 0)` or `_PSW(0)`.

Differences kept on purpose: no check of the parent's ACPI state
(Linux refuses a child's D0 under a parent not in D0; here the PCI
parent is resumed first anyway), unused power resources are never
turned off at boot, the fan and system wake paths still use their own
calls, and wake GPEs are left enabled as before.

## System sleep

Suspend to idle and to RAM (`kernel/io/Io.DeviceSleep.pas`) now leave a
device suspended at runtime where it is when every child with a driver
stays down too: its sleep routines and power handlers are skipped, its
runtime power disabled until the system is back, as Linux's
`direct_complete`. Every other device that takes part is resumed and
held from the start of the sleep to its end, since its driver's sleep
routines expect it up. The log says how many stayed down:
`[power] system sleep: 2 devices stay suspended (runtime), 6 held up`.

Difference kept: Linux also resumes a direct-complete device whose
wake settings would differ for system sleep (`pci_dev_need_resume`);
here the runtime wake setting is kept as it is.

## The standby constraint check

`kernel/io/Io.LowPowerStandby.pas`: LPS0's `_DSM` function 1 lists the
devices that must be in a given D-state for the deepest idle state; it
is read once, in Intel's format (revision 1) or AMD's (revision 0), as
`lpi_device_get_constraints` and `lpi_device_get_constraints_amd` read
them. Going into suspend to idle, each is compared with its ACPI power
state and the ones not met are logged with the runtime power of the
device that holds them up:

    [standby] constraint not met: \_SB_.PCI0.RP01 needs D3hot, is D0 (pci-bridge 00:1c.0: runtime power active, 1 hold, in use)
    [standby] 1 of 12 device constraints not met going in

Linux checks only with `acpi.check_lps0_constraints=1`; here it runs on
every suspend to idle, since it only logs, unless
`standby.constraints=off`.

## Drivers

| Driver | What it does now | Linux | Compared |
|---|---|---|---|
| `pci-bridge` (ports) | suspends when `pci_bridge_d3_possible`, 100 ms, allowed; refuses while not | `pcie_portdrv_probe`, `pcie_port_runtime_idle`/`_suspend` | the same but hotplug ports stay up |
| `nvme` | no runtime suspend; APST set up from Identify after the I/O queues and after every reset (`Drivers.NvmeApst`) | `nvme_configure_apst`: no runtime PM for NVMe | the same table: 100 ms to the deepest state within 15000 us, 2000 ms to the deepest within 100000 us, nothing past `default_ps_max_latency_us` (100000); Linux's NO_APST and NO_DEEPEST_PS quirks by PCI ID, model and DMI. Found in the after-pass: the model must match whole (the rest spaces), as `string_matches` does, not as a prefix |
| `runtime-power-test` | the QEMU test's driver | | |

NVMe's option: `nvme.ps-max-latency-us=N` (Linux's
`nvme_core.default_ps_max_latency_us`; 0 turns APST off). Linux's
`force_apst` is not offered.

### Policy defaults against Linux

| Device | Linux | Here |
|---|---|---|
| PCI functions without a driver that takes part | forbidden (`pci_pm_init`), user space may allow | forbidden; `power.runtime.auto=` allows |
| PCI Express ports | allowed, 100 ms, when `bridge_d3` | the same, hotplug ports never |
| NVMe | no runtime PM, APST | the same |
| Wi-Fi (iwlwifi, rtw88, rtw89, ath10k) | no runtime PM in these drivers' PCI paths (power save is the firmware's, through mac80211); mt76's low power is its own firmware handshake, not runtime PM | none |
| xHCI, LPSS I2C, DesignWare I2C, amdgpu BOCO | runtime PM | not yet (below) |
| NVIDIA GPU | nouveau's runtime PM | no driver |

## Tests

- `make runtime-power-host-test`: the state machine on a simulated tree
  and clock (idle delays, parents, disabled children, policy,
  suppliers, deferred resumes, busy and failing routines with recovery,
  latency, underflow): 53 checks.
- `make runtime-power-test` (QEMU, `scripts/test-runtime-power.py`): a
  test driver on QEMU's virtio balloon behind a root port without
  hotplug, a 2024 BIOS date and the test SSDT
  (`tools/RuntimePowerTest/runtime-power.asl`: the port's companion with
  a power resource for D0 and D3hot, an LPS0 device with one
  constraint). The idle device goes to D3hot after its 200 ms, the
  port after it to D3cold with the power resource off; a hold brings
  both back with the command register and BARs restored; a release
  waits the delay; a failed resume is reported and the driver
  restarted; Device Manager shows both; a restart leaves no hold;
  suspend to idle leaves both down and finds the constraint met. 34
  checks.

## What is left of 4a

- **USB selective suspend** (U3 on root and hub ports, remote wake, the
  usb core's 2 s autosuspend) and with it **xHCI** runtime power
  (Linux's `XHCI_DEFAULT_PM_RUNTIME_ALLOW` list): without it an xHCI
  controller could only suspend with nothing plugged, and the laptops'
  internal USB devices are always there.
- **LPSS I2C and DesignWare I2C** (1000 ms, the controller held by
  each transfer, its registers set up again on resume), for the
  touchpads.
- **amdgpu BOCO** on the Framework 16's RX 7700S (the root port's
  `_PR3`, 5000 ms, not the console GPU).
- **Class holds**: network up, display on, input open, audio streams
  holding their devices, as Linux's class code does.
- **Latency constraints**: requests on a node (ledgered) into the
  record's resume latency, and the processor latency limit in the idle
  state choice.
- The constraint check's "not met" line is not covered by a test
  (QEMU's machine meets its one constraint).
