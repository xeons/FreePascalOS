# Driver framework: runtime power (phase 4a, as built)

<!-- summary: Phase 4a as built: the runtime power core (Linux's runtime PM rules, one worker thread), PCI D-states and PME, ACPI device power and power resources, PCI ports, system sleep's direct complete, the standby constraint check, NVMe APST, USB selective suspend and xHCI, LPSS, DesignWare and i801 I2C, amdgpu (BOCO up to stage 1), class holds, resume latency requests and the processor latency limit; policy defaults against Linux, the differences kept on purpose, the tests -->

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
  set from the node's requests (below, "Latency constraints").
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
  counted), and every ACPI platform device whose `_PR0` names
  resources once the namespace is loaded, so a resource shared with a
  port or a controller is not turned off under another device when
  that one suspends;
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

## USB

`kernel/drivers/usb/Drivers.UsbPower.pas` is the USB bus's side, after
Linux's `drivers/usb/core/driver.c`, `hub.c` and `quirks.c`
(`Drivers.UsbQuirks`, generated from `quirks.c`):

- a device node is set active, held without a resume, given the usb
  core's delay (`usb.autosuspend=`, 2 s; -1 never), enabled and
  forbidden while it is set up, then let go of; `usb_autosuspend_check`
  (`Drivers.UsbPowerRules`, pure) decides: every interface's driver
  supports autosuspend (`DriverFlagUsbSupportsAutosuspend`: HID, hub,
  mass storage), remote wakeup where an interface needs it and the
  device can, no `RESET_RESUME` quirk;
- a device's suspend calls its interfaces' drivers last to first, arms
  remote wakeup, pauses its pipes (Stop Endpoint, the dequeue pointer
  set back), and suspends its port: a root port to U3 (USB 3: then
  polled 16 x 6 ms; USB 2: enabled, not resetting, below U3, then 10
  ms), a hub port by `SET_FEATURE(PORT_SUSPEND)` or the USB 3 link
  state; resume is `usb_port_resume`: U0 (USB 2 through Resume and 40
  ms), the changes cleared, 10 ms, the status checked; a device that
  does not come back is enumerated again;
- remote wakeup: a root port's link change with the device suspended
  and the link in Resume or U0 asks the device's resume (logged
  `remote wakeup`); a hub's in its port watcher;
- transfers hold the device (and so the controller), interrupt reports
  mark it busy; HID refuses a suspend while a light is on or a key held;
- hubs: delay 0, autosuspend allowed, needs remote wakeup, the hub
  quirks (`HUB_QUIRK_DISABLE_AUTOSUSPEND`, the Genesys port check);
  ports to look at hold the hub's interface up until the watcher's pass
  over them (`kick_hub_wq`'s hold, let go of after `hub_event`), and a
  suspended hub with ports to look at is asked to resume (not waited
  for: the watcher holds the port lock);
- the xHCI (`Drivers.Xhci`): `xhci_bus_suspend` and
  `xhci_disable_hub_port_wake`, then `xhci_suspend` (halt, the command
  ring, Save State, the registers saved) and `xhci_resume` (Restore
  State, a reset if the controller lost its state: every suspended
  device then resumed through a reset); allowed by default only on the
  controllers Linux's `XHCI_DEFAULT_PM_RUNTIME_ALLOW` names (interface
  version 1.2 or later, and the Intel Thunderbolt, Ice Lake and Tiger
  Lake and AMD ids of `xhci-pci.c`).

Differences kept (all on the safe side):

- devices with `RESET_RESUME` are never autosuspended (Linux suspends
  them when their driver has `reset_resume`; here a device that does not
  resume is enumerated again instead);
- the AMD resume quirk list (Yangtze, Taishan) is not applied, so those
  hosts are not special;
- no LPM, LTM, port power-off or `XHCI_U2_DISABLE_WAKE`;
- video (UVC), card readers, Bluetooth, audio and CDC ACM do not opt in
  (Linux's UVC and rtsx do): their devices stay up;
- HID always needs remote wakeup (its input is always open here);
- a pipe is paused before the port suspends, not flushed after;
- every driver's transfers hold the device, not only those that ask;
- an xHCI that does not halt or save is run again (Linux leaves it
  halted with `-ETIMEDOUT`); the `SUSPEND_DELAY` wait is 2 ms (Linux
  1 to 1.5);
- QEMU's xHCI has no PM capability and answers Restore State with an
  error, so the test's resumes take the reset path; PME (hotplug into
  a suspended controller) needs real hardware.

## I2C

Each transfer and setup holds the controller's node (`Io.I2cBuses`,
`TI2cBus.PowerNode`), taken before the bus's turn:
`i2c_dw_xfer_common`'s `PM_RUNTIME_ACQUIRE_AUTOSUSPEND` and
`i801_access`'s get and put. The controllers:

- **Intel LPSS** (`Drivers.IntelLpssI2c`): Linux has two devices, the
  LPSS PCI function (`intel-lpss-pci`: allowed) and the DesignWare
  platform device below it (1000 ms); here one node, the PCI
  function's: 1000 ms, allowed. Its suspend is
  `i2c_dw_runtime_suspend` (disabled, interrupts masked and cleared)
  then `intel_lpss_suspend` (the 64 private registers at 200h saved,
  the function held in reset); its resume `intel_lpss_resume` (out of
  reset, the registers written back) then `i2c_dw_init` (the counts,
  SDA hold, control, FIFO thresholds, the SMBus interrupt mask); a
  controller that lost power meanwhile is set up again whole. The PCI
  bus does D3hot and the configuration. Never left suspended through a
  system sleep (`intel_lpss_prepare`: `DriverFlagNoDirectComplete`).
- **AMD DesignWare** (`Drivers.DesignWareI2c`, AMDI0010): 1000 ms,
  allowed as every platform device is; around the driver's routines
  the ACPI PM domain's companion to its deepest S0 state (`_PS3`,
  power resources) and back to D0.
- Both: the interrupt handler answers "not mine" while the controller
  is suspended or its status reads all ones (`i2c_dw_isr_master`).
- **i801** (`Drivers.I801Smbus`): 1000 ms, allowed, no routines of its
  own (the PCI bus saves the configuration, D3hot with a PM
  capability), `DPM_FLAG_NO_DIRECT_COMPLETE`. ACPI's claim
  (`i801_acpi_io_handler`) is now done: once AML touches the SMBus I/O
  range (`Io.AcpiNamespace`'s port watch) the host is the firmware's,
  the driver's transactions fail and the function is held up.

Differences kept: the claim counts every AML access to the range, not
only regions in the companion's scope, and asks the resume without
waiting for it (the interpreter's lock may be needed by the resume's
`_PS0`); Linux's AMD platform driver's `DPM_FLAG_SMART_PREPARE` is not
modelled (the controller is resumed for system sleep like the others).

## amdgpu

`AmdGpu.RuntimePowerMode` chooses as Linux's
`amdgpu_device_detect_runtime_pm_mode` (ATPX's PX; BOCO when the root
port has `_PR3`; else BACO; `amdgpu.runpm`). BOCO is used while the
driver holds no state in the GPU (bring-up stopped at stage 0 or 1, the
default) and the GPU shows nothing (not the console's, no lit pipe, no
KMS device): 5000 ms, allowed, the bus's D3 and the root port's `_PR3`.
Resume posts the card again through the AtomBIOS interpreter
(`AmdGpu.AsicInit`) when its registers are mapped and
`amdgpu_device_need_post` says so. Past stage 1 BOCO stays off (the
PSP's, SMU's and IP blocks' resume is not built), and PX and BACO are
only logged. The GPU's HD Audio function has no runtime power, so
while it is bound the root port stays up (the GPU function reaches
D3hot only). See driver-framework-status.md, "amdgpu BOCO".

## Class holds

`HoldDeviceForClass` and `ReleaseDeviceForClass` (by node id, up to
dispatch level; a hold is `pm_runtime_get`, a release
`pm_runtime_put_autosuspend`): a network interface up
(`Network.InterfaceConfiguration`), a KMS device with a lit CRTC
(`Graphics.KmsAtomic`, from its registration and each commit to its
unplug), an input device file open (`Io.DeviceFiles`, for the devices
`RegisterInputClassDevice` names with a /dev entry) and an audio output
playing (`Io.AudioOutput`). The holds are the node's: a driver's
removal takes them off the record, its next start puts them back.

Linux leaves these to the drivers (a network driver's `ndo_open`, a DRM
driver's CRTC enable, ALSA's trigger) and many hold less: an interface
that is up with its link down may suspend there (r8169, e1000e).
Holding while up is the safe side. Input devices without a /dev entry
(USB and I2C HID, PS/2 mice) are read through the event stream, always:
they are not held, as Linux's `usbhid_open` asks for remote wakeup
instead of holding its interface. Capture streams do not hold yet.

## Latency constraints

**Resume latency requests** (Linux's `dev_pm_qos` of type
`DEV_PM_QOS_RESUME_LATENCY`): `AddDeviceLatencyRequest`,
`UpdateDeviceLatencyRequest`, `RemoveDeviceLatencyRequest` on a node,
records of their owner's, in the resource ledger (as handlers) while
added; a negative value counts as 0 (`apply_constraint`), the smallest
request is the node's constraint (`PM_QOS_MIN`, no constraint without
one) and goes into the record, where 0 keeps the device from
suspending; a node's removal drops its requests
(`dev_pm_qos_constraints_destroy`).

**The processor latency limit** (`Kernel.LatencyLimits`, Linux's
`cpu_latency_qos`): requests in microseconds, the smallest the limit,
2000 s without one (`PM_QOS_CPU_LATENCY_DEFAULT_VALUE`), invalid
negatives refused; a change wakes the other processors
(`wake_up_all_idle_cpus`). `Kernel.IdleStates` chooses no state whose
exit latency is past it, stopping at the first, as menu and teo do (so
0 means the halt only); suspend to idle's deepest state ignores it.
Not done: `/dev/cpu_dma_latency` for programs, a processor device's own
resume latency, the system wakeup latency QoS.

## Drivers

| Driver | What it does now | Linux | Compared |
|---|---|---|---|
| `pci-bridge` (ports) | suspends when `pci_bridge_d3_possible`, 100 ms, allowed; refuses while not | `pcie_portdrv_probe`, `pcie_port_runtime_idle`/`_suspend` | the same but hotplug ports stay up |
| `nvme` | no runtime suspend; APST set up from Identify after the I/O queues and after every reset (`Drivers.NvmeApst`) | `nvme_configure_apst`: no runtime PM for NVMe | the same table: 100 ms to the deepest state within 15000 us, 2000 ms to the deepest within 100000 us, nothing past `default_ps_max_latency_us` (100000); Linux's NO_APST and NO_DEEPEST_PS quirks by PCI ID, model and DMI. Found in the after-pass: the model must match whole (the rest spaces), as `string_matches` does, not as a prefix |
| `usb` devices, hubs, `xhci` | above ("USB") | `driver.c`, `hub.c`, `xhci.c`, `xhci-pci.c` | above |
| `intel-lpss-i2c`, `designware-i2c`, `i801-smbus` | above ("I2C") | `intel-lpss(-pci).c`, `i2c-designware-*.c`, `i2c-i801.c` | above |
| `amdgpu` | BOCO while it holds no GPU state | `amdgpu_drv.c`, `amdgpu_device.c` | above |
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
| xHCI | allowed on `XHCI_DEFAULT_PM_RUNTIME_ALLOW` controllers | the same |
| USB devices | 2 s autosuspend where every interface driver supports it | the same; fewer drivers opt in |
| LPSS I2C, DesignWare I2C, i801 | 1000 ms, allowed | the same |
| amdgpu | BOCO, BACO or PX by the platform | BOCO up to stage 1; PX, BACO off (above) |
| NVIDIA GPU | nouveau's runtime PM | no driver |

## Tests

- `make runtime-power-host-test`: the state machine on a simulated tree
  and clock (idle delays, parents, disabled children, policy,
  suppliers, deferred resumes, busy and failing routines with recovery,
  latency, underflow): 53 checks; the USB rules (`usb_autosuspend_check`,
  the remote wakeup request, the delays, the quirk tables, the xHCI
  defaults and suspend quirks): 32 more, 85 in all.
- `make runtime-power-test` (QEMU, `scripts/test-runtime-power.py`): a
  test driver on QEMU's virtio balloon behind a root port without
  hotplug, a 2024 BIOS date and the test SSDT
  (`tools/RuntimePowerTest/runtime-power.asl`: the port's companion with
  a power resource for D0 and D3hot, an LPS0 device with one
  constraint). The idle device goes to D3hot after its 200 ms, the
  port after it to D3hot through its companion (QEMU's port has no
  power management capability, so `d3cold_allowed` is off as in Linux,
  and `_PR3`'s resource stays on; a port with the capability goes to
  D3cold with the resource off); a hold brings
  both back with the command register and BARs restored; a release
  waits the delay; a failed resume is reported and the driver
  restarted; Device Manager shows both; a restart leaves no hold;
  suspend to idle leaves both down and finds the first constraint met
  and a second (`\_SB.RPDZ`, kept in D0) not met, with its log line.
  Then a class hold (resumes the device, keeps it past its delay, lets
  it go), resume latency requests (0 keeps it up, 500 us lets it
  suspend) and the processor limit; QEMU's tablet on a qemu-xhci
  (`power.runtime.auto=usb,xhci`): autosuspended with its port in U3 and
  remote wakeup armed, the xHCI suspended (Save State), a transfer
  resuming both, a remote wakeup (the tablet moved through QMP) resuming
  it, both down again; and q35's i801 suspending between transactions
  1000 ms after the last. 77 checks.

## The independent after-pass (second reviewer)

Each area was read again against Linux 7.3.7 by a reviewer who had not
written it. What was changed, and why:

- **PCI `d3cold_allowed`**: it was set for every function; Linux's
  `pci_pm_init` sets it only when the function has the power management
  capability. A function without one let the port above it go to D3
  (`pci_dev_check_d3cold` refuses) and reached D3cold through its
  companion (`acpi_pci_choose_state` caps it at D3hot). Now as Linux.
  QEMU's `pcie-root-port` has no capability, so the test's port now
  goes to D3hot through its companion; the D3cold checks stay for a port
  with the capability (real root ports have it).
- **A bridge out of D3cold** slept a fixed 100 ms and then asked what is
  below to resume. Linux's `pci_bridge_wait_for_secondary_bus`: nothing
  without functions below (or none with a `d3cold_delay`), 100 ms and
  then `pci_dev_wait` for the first function at up to 5 GT/s (Data Link
  Layer Link Active checked before the long wait), the link up first
  (`pcie_wait_for_link_delay`) above 5 GT/s, 1100 ms on conventional
  PCI; a link that does not come back leaves what is below unresumed
  (Linux marks it disconnected). A Gen3 or Gen4 link slower than 100 ms
  to train would have had its functions read all ones and be restarted.
  Not reached by the QEMU test (its port has no D3cold).
- **ACPI power resources of platform devices**: only PCI companions
  were initialized from boot; Linux's `acpi_bus_attach` runs
  `acpi_bus_init_power` for every present device. A power resource that
  an I2C controller's companion shared with the touchpad's (or any
  platform device's) `_PR0` had only the controller's count, so the
  controller's D3 turned it off under the touchpad. Now every ACPI
  platform device whose `_PR0` names resources is initialized once the
  namespace is loaded (`InitializeAcpiPlatformDevicePower`).

Compared and found to match: the state machine (`rpm_idle`,
`rpm_suspend`, `rpm_resume`, the checks' order, autosuspend and the
timer, deferred resumes, parents, no-callback devices, supplier holds,
allow, forbid, `update_autosuspend`, `get_if_active`/`get_if_in_use`);
`pci_power_up`, `pci_set_low_power_state`, `__pci_set_power_state`,
`pci_target_state`, `__pci_enable_wake`, `pci_pme_active`,
`pci_pme_restore`, `pci_check_pme_status`, the PME scan,
`pci_pm_runtime_suspend`/`_resume`/`_idle`, `pci_bridge_d3_possible`
and the port driver's policy; `acpi_device_set_power`,
`acpi_power_transition`, the power resource counting,
`acpi_device_init_power` (no `_PS0` without `_PSC` or resources),
`acpi_dev_pm_get_state` and `acpi_pm_device_sleep_state` for S0, wake
arming; the LPS0 constraint parsing; `usb_new_device`'s forbid and the
hub's allow, `autosuspend_check`, the `XHCI_DEFAULT_PM_RUNTIME_ALLOW`
ids, `xhci_suspend`'s order; `intel_lpss_suspend`/`_resume` (64
registers at 200h, reset 0 then 7), `i2c_dw_runtime_suspend`,
`i2c_dw_init` (the SMBus mask at CCh), the `i2c_dw_isr_master` check;
i801's claim; `nvme_configure_apst` and its quirks (PCI ids, models,
the DMI checks are exact matches as `dmi_match`); the latency limits
and the idle choice (`menu_select`'s break at the first state too slow);
amdgpu (BOCO only while no GPU state is held; PX and BACO a log line).

Further differences found and kept (safe, or documented above):

- a failed runtime resume sets the failure flag here (Linux 7.3.7's
  `rpm_resume` does not set `runtime_error`; only a failed suspend
  does) because the driver is restarted, which clears it;
- `__pm_runtime_set_status` is refused here while runtime power is on
  even with the failure flag set (Linux allows it then); the stop path
  disables first;
- a disabled device's resume answers "active" when its status is active
  (Linux also wants `last_status` active);
- `pci_pm_runtime_resume` goes on to the driver when the function does
  not come to D0; here the resume fails and the driver is restarted;
- `pci_target_state`'s D1/D2 `pci_no_d1d2` fallback and
  `pci_dev_check_d3cold`'s `device_may_wakeup` test are not modelled
  (no device here asks for D1 or D2 from `_S0W`, and no system wakeup
  setting exists per device);
- `__pm_runtime_disable` waits for a step in progress (the barrier);
  here a disable while the thread runs a device's routine does not wait
  for it;
- with a processor latency limit of 0 the halt is chosen (Linux polls).

## What is left of 4a

Nothing of the phase's plan. Left by choice, with the reasons above:
amdgpu BOCO past stage 1, PX and BACO (the IP blocks' resume is not built),
the USB drivers that do not opt in to autosuspend yet (video, card
readers, Bluetooth, audio, CDC ACM), audio capture's class hold,
`/dev/cpu_dma_latency`. Not yet run on the laptops: the LPSS and
DesignWare runtime suspend under the touchpads, and xHCI Save and
Restore State on real controllers.
