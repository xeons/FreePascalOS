# Driver framework: Device Manager (DRAFT design)

<!-- summary: DRAFT: the graphical Device Manager and its command-line twin (devices, drivers): views by type, connection, resource, driver and hidden devices; per-device and per-driver detail; status at a glance; actions with impact preview, permissions and undo; the event timeline; the hardware report; the kernel and service interfaces behind both; what can be built before the overhaul -->

Status: **DRAFT. A design under discussion; stages M0 and M1 are
built (see "Built so far" below), the rest is not decided yet.** This is a part of the
[driver framework](driver-framework.md) design: the program through
which a person sees and controls devices and drivers. The other parts
are the [class survey](driver-framework-classes.md),
[user-mode drivers](driver-framework-user-mode.md) and the
[comparison with other systems](driver-framework-comparison.md).

The main note's "Commands and the Device Manager" section is the
summary of this part. Windows' Device Manager is the starting point;
the aim is to go past it.

## Goals

1. **Everything the kernel knows about a device is one click away:**
   what it is, what drives it and why, whether it works and if not
   why not, what it uses, what it has been doing.
2. **Status is readable at a glance.** A person looking for "what is
   wrong with this machine" finds it without opening anything.
3. **Every action the framework can take is offered,** and each says
   what it will affect before it is done.
4. **The graphical program and the command line are two front ends on
   one interface.** Whatever one can show or do, the other can. No
   screen-scraping, no private calls.
5. **A bug report is one button:** the full hardware and driver state
   as a file.
6. **It works when things are broken:** in safe mode, with the driver
   service down, with the display on the firmware framebuffer, over
   SSH.

## How it compares

| | Windows Device Manager | Linux tools | macOS System Information | Ours |
|---|---|---|---|---|
| Devices by type and by connection | yes | `lspci -t`, `lsusb -t`, `lshw`, KDE Info Center and GNOME's panels show parts of it, each bus its own tool | by bus, read-only | yes, one tree across PCI, USB, I2C, ACPI, device tree, HID, virtio |
| Resources by type and by connection | yes (memory, ports, IRQs, DMA channels) | `/proc/iomem`, `/proc/ioports`, `/proc/interrupts`, `lspci -v` | no | yes, plus message interrupt vectors, DMA domains and IOMMU groups, GPIO lines, clocks and power resources |
| Devices by driver | yes (newer versions) | `lsmod`, `/sys/bus/*/drivers` | extensions list, separate | yes, with what each driver holds from the ledger |
| Hidden and disconnected devices | "show hidden devices" | none (udev database aside) | no | yes, with when each was last seen |
| Why this driver was chosen; the other candidates | driver ranking is in a setup log file | `modinfo`, `udevadm test`, by hand | no | shown: the match rule, the rank, user overrides, and each candidate that lost and why |
| Status | a code (for example code 10, code 43) and a sentence | `dmesg`, by hand | none | a state, a reason in words, a code, and the log lines and health report behind it |
| Waiting on a dependency | not shown as such | `/sys/kernel/debug/devices_deferred` | no | shown, naming what is waited for |
| Power state | a power tab with wake options | `/sys/.../power/`, `powertop` | no | current state, runtime power counts and who holds the device awake, wake arming, standby constraints |
| The device's own log lines | an events tab with setup events | `dmesg \| grep`, `journalctl` | no | every log line of that node, live |
| Restart and crash history, health dumps | no (reliability history is elsewhere) | `devlink health` for network devices only | no | per device and per driver |
| Live counters | no | per subsystem tools | no | interrupt rate, request queue depth and latency, errors, DMA and IOMMU faults, per device |
| Load, unload, restart a driver | disable and enable a device; update, roll back | `modprobe`, `rmmod`, bind and unbind files in sysfs | no | all of it, with impact shown first |
| Reset a device | no | `echo 1 > reset` in sysfs for PCI | no | yes (function-level, bus, port, power cycle) |
| What an action will break | "you may need to restart" | nothing | n/a | the dependents, the open handles, the volumes, before confirming |
| Checking mode and fault injection | a separate tool (Driver Verifier) | debugfs fault injection, by hand | no | a switch on the driver's page |
| Parity with a reference driver | n/a | n/a | n/a | which Linux driver ours follows and what is not yet implemented |
| Export | print, or a separate tool for a system report | `lshw`, `hwinfo`, `sosreport` | save as a report file | one report, text and machine-readable, the successor of `hwreport` |
| Command-line twin | `pnputil`, `devcon`, separate programs with their own output | the tools are the interface | `system_profiler`, `ioreg` | the same library, the same data, the same actions |

What goes beyond all three: the explanation of a binding (winner and
losers), dependencies and what a device waits for, the ledger
(everything a driver holds), restart history and health dumps for
every class, live counters per device, impact preview before actions,
and the parity notes.

## One interface, two front ends

```
 Device Manager (GUI)      devices / drivers (CLI)      hwreport      desktop notices
        └──────────────┬──────────────┘                    │                 │
                  libdevices (userland library) ───────────┴─────────────────┘
                   │                    │
     queries and events            actions, policy, history, packages
                   │                    │
        kernel: device manager     driver service (port "drivers")
        (device "devices")          │        │
                                    │        └─ system settings service
                                    │            (administrator check)
                                    └─ kernel: control requests on "devices"
```

- **`libdevices`** is the only code that knows the kernel's records
  and the driver service's protocol. It offers an object model
  (nodes, drivers, resources, events) with the full runtime
  (AnsiString, classes), change notification, and the actions. The
  graphical program, the commands and `hwreport` are thin layers over
  it. Tests drive the library directly.
- **Reading** comes from the kernel (the device `devices`, below), so
  it works without any service: in safe mode, from `init=/bin/sh`,
  from the kernel debug shell's own listing.
- **Changing** goes through the driver service, which checks who is
  asking, works out the impact, records the action in the timeline,
  and only then asks the kernel. When the driver service is down,
  root (and only root) may send the kernel's control requests
  directly with `drivers --direct`; the impact check then runs in
  the library, and the action is still recorded by the kernel's own
  event stream.

## The graphical program

A program of its own (`devicemanager`, under Programs > System and as
the Control Panel's "Devices and drivers" entry), not a Control Panel
page: it needs a tree, a detail pane, a timeline and several
secondary windows, which is more than a settings page carries.

### Layout

```
+- Devices and drivers ---------------------------------------------------------+
| View: [By type v]   [ Search identifiers, names, drivers, paths... ] Filters v |
| 2 problems   1 waiting   1 restarted today                 [Rescan] [Report]   |
+-------------------------------+-----------------------------------------------+
| v Display                     |  Intel AX210 Wi-Fi                   Started   |
|     [ok]   Radeon 780M        |  wifi-intel 1.8.2 - kernel - started 09:14     |
|     [wait] Radeon RX 7700S    | +Overview+Driver+Resources+Power+Firmware+...+ |
| v Network                     | | Identifiers  pci:v8086d2725sv8086sd0024    | |
|     [ok]   Intel AX210 Wi-Fi  | | Location     PCI 0000:04:00.0 (M.2 slot)   | |
|     [ok]   RTL8125 Ethernet   | | Class        Network / Wi-Fi               | |
| v Sound                       | | Status       Started                       | |
|     [FAIL] Speaker amplifier  | | Last event   09:14:02 firmware loaded      | |
| > Storage                     | | ...                                        | |
| > USB                         | +--------------------------------------------+ |
| > System                      |  [Restart driver] [Disable] [Reset device] v   |
+-------------------------------+-----------------------------------------------+
| Timeline  09:14:02 wifi-intel started 04:00.0 - 09:13:58 firmware iwlwifi-...  |
+-------------------------------------------------------------------------------+
```

- A **view selector**, a **search box** and **filters** at the top.
- A **summary strip**: counts of problems, of devices waiting, of
  restarts today. Clicking a count filters the tree to those devices.
  A healthy machine shows "All devices working".
- The **tree** on the left, with a status mark on every row.
- The **detail pane** on the right for the selected device or driver,
  with tabs.
- The **timeline** along the bottom, collapsible, filtered to the
  selection when one is made.
- Everything updates live from the event stream; nothing needs a
  refresh button. "Rescan" asks buses to look again.

### Views

| View | The tree shows | Answers |
|---|---|---|
| **By type** (default) | class groups (Display, Network, Sound, Storage, Input, Cameras, USB controllers, Bluetooth, Sensors, Power and batteries, Firmware and security, System devices, Other), then devices. A device with several class devices appears under each | "is my Wi-Fi working?" |
| **By connection** | the node tree as the kernel has it: the platform root, PCI root complexes, bridges and ports with their slots, functions; USB controllers, hubs, ports (with the physical port from `_PLD` and the Type-C connector where known), devices, interfaces; I2C, SPI and SMBus buses with their devices; the ACPI namespace devices; device-tree nodes; HID devices and their collections; virtio devices; USB4 routers and the PCI and USB devices tunnelled through them; function sub-nodes and composite nodes (shown under their primary parent, with their other parents listed) | "what is plugged into what?" |
| **By resource** | resource kinds, then ranges, then the device that owns each: physical memory ranges (registers, with bridge windows as parents), I/O ports, line interrupts (with sharing shown), message interrupt vectors per processor, GPIO lines by controller, DMA domains and IOMMU groups (which devices share a domain; which are pass-through, translated or blocked), power resources and their consumers, clocks and regulators on device-tree machines | "what shares this interrupt?", "is this device behind the IOMMU?" |
| **By driver** | drivers (kernel modules, built-in drivers, user-mode driver packages), then the devices each holds; drivers loaded with no device; installed but not loaded drivers under a collapsed group | "what is this module for?", "what would unloading it stop?" |
| **By host** | driver host processes, then driver instances and devices | "what is in this process?" |
| **By dependency** | suppliers, then their consumers (dependency links: power, GPIO, clocks, composite parts) | "why is this waiting?", "what depends on the embedded controller?" |
| **By power** | devices grouped by power state (active, idle and powered down, suspended, off), with what holds each awake | "what keeps my laptop from sleeping deeply?" |
| **Problems** | only devices that are failed, waiting, disabled, restarting or have no driver, most recent first | "what is wrong?" |
| **Hidden and disconnected** (a filter on any view) | adds: nodes hidden by default (the platform root, bridges with nothing behind them, internal sub-nodes), and **remembered devices** that are not connected now, greyed, with when they were last seen and which driver they used | "which driver did my old dongle use?", "forget this device" |

**Search and filter.** The search box matches any text of a node:
names, identifiers (`8086:2725` and `pci:v8086d2725` both work),
compatible strings, ACPI paths and `_HID`s, device-tree paths, driver
names, firmware file names, serial numbers. Filters (combinable):
status, bus, class, driver mode (kernel, user), driver origin (built
in, module, package), removable or external, has a wake source, uses
firmware, changed in the last hour. A search or filter keeps the
ancestors of what it finds so position is not lost.

### Status at a glance

Every row has one mark, and the same vocabulary is used by the tree,
the detail header, the command line and the report. The graphical
program draws an icon with a colour for each; the table gives the
text form the command line prints.

| Mark (as text) | State | Meaning | Shown with |
|---|---|---|---|
| `[ok]` | **Started** | a driver is bound and the device works | driver name and version |
| `[idle]` | **Started, powered down** | working; idle and in a low-power state | the state (D3hot, suspended, off) |
| `[wait]` | **Waiting** | the device can't start yet | *what* it waits for: a supplier by name ("waits for GPIO controller AMDI0030: no driver"), firmware ("waits for the system volume to read rtl_nic/rtl8125b-2.fw"), the driver service, user approval (an external PCIe device), a composite's missing part |
| `[restart]` | **Restarting** | recovery is in progress | the step (fenced, resetting, starting), attempt 2 of 3 |
| `[warn]` | **Started, with warnings** | working, but: recovered recently, running without DMA isolation, firmware older than the driver prefers, a standby constraint not met, correctable hardware errors above a threshold | the warning |
| `[FAIL]` | **Failed** | start failed, or recovery gave up | the reason in words, the status code, the log line that said it |
| `[off]` | **Disabled** | by the user, by `driver.disable=`, by safe mode, or by "last known good" | who disabled it and when |
| `[none]` | **No driver** | nothing matched | the identifiers, and whether a package that would match is known (installed but disabled; or available in a repository) |
| `[removing]` | **Removing** | being stopped for removal or swap | |
| `[gone]` | **Not connected** | remembered only | last seen |

A **status code** accompanies every non-working state, stable across
versions so that it can be searched for and quoted in bug reports
(`DEVICE-START-FAILED/FIRMWARE-MISSING`,
`DEVICE-WAITING/SUPPLIER-NO-DRIVER`,
`DEVICE-FAILED/RECOVERY-LIMIT`): a class and a reason, as words, not
a number to look up. The list of codes is part of the ABI
(`shared/Abi.Devices.inc`).

A parent's mark shows the worst state among its collapsed children,
dimmed, so a problem is visible however far the tree is folded.

### The device detail pane

A header (name, status mark and sentence, driver and mode, the
buttons for the commonest actions), then tabs. Each tab's content is
copyable as text.

| Tab | Shows |
|---|---|
| **Overview** | the name and how it was derived (the driver's, the firmware's, the identifier database's); class; location in words ("USB port 3, left side, rear" from `_PLD`; "M.2 slot"; "internal"); the status with its reason; removable, external-facing, hot-pluggable; the class devices it publishes (`/dev/disk0`, network interface `wifi0`, `/dev/camera0`), each a link to the program that uses it; serial number where the device has one (hidden until asked for, and left out of reports unless the user includes it) |
| **Identifiers** | everything the matcher saw, most specific first: PCI vendor, device, subsystem, revision, class code; USB vendor, product, release, class triplets per interface; ACPI `_HID`, `_CID`s, `_UID`, `_ADR`, path; device-tree `compatible` strings and path; HID bus, vendor, product, usage pages; SDIO, virtio, WMI GUID; the identifier strings exactly as the index uses them; all node properties |
| **Driver** | the bound driver: package, version, file, signer, mode and host process (a link to it in Task Manager), load time. **Why it won:** the match rule that fired (the manifest's `[[match]]` table, shown), its rank, the probe score if a probe ran, and whether a user override or a setting forced it. **Candidates that lost:** every other driver whose rule matched, with its rank and why it lost (lower rank; disabled; refused: unsigned; refused: needs DMA and no IOMMU; failed to start at 09:02, with the reason). **Filters** on the node, in order. Buttons: choose another driver, roll back, restart, open the driver's page |
| **Status and history** | the state machine's history for this node (found, bound, started, stopped, ...) with times; start duration; each failure with its reason and code; each recovery with what triggered it (request timeout, fault at an address with the symbol, the driver's own report, a bus error), the steps taken, how long clients were held, and the outcome; the count toward the limit (2 of 3 in 10 minutes) |
| **Health** | the driver's health reporters for this device: name, state, error and recovery counts, the grace period, last diagnose text; buttons to diagnose, dump and recover by hand; saved dumps (firmware crash dumps, trace rings) with open and export; hardware error records naming this device (PCIe AER by type, IOMMU faults, machine checks attributed to it) |
| **Resources** | register ranges with sizes and which BAR; ports; interrupts: line or message, vector, target processor, trigger, shared with whom, **count and rate**; GPIO lines by name; DMA: address limit, domain kind (pass-through, translated, blocked), IOMMU group and its other members, bytes mapped; bridge windows; conflicts flagged. From the ledger: what the driver holds for this device (threads, timers, deferred calls, DMA buffers, mappings, allocations by size class), which is also the leak view |
| **Power** | the current device power state and the system states it supports; runtime power: enabled or not and why not, use count and **who holds it** (by name: an open handle of a process, a child device, a driver's own hold), idle delay, time in each state and transitions per hour; wake: capable, armed, the last wake it caused; power resources and domains it draws from; latency constraints it has set; for standby: the firmware's constraint for this device and whether the last suspend met it; link power management (ASPM state, USB link state, SATA link state). Switches: allow idle power-down, allow wake |
| **Firmware** | files the driver asked for, each with: the name, where it was found, size, the version the file or the device reports, which candidates were tried before it (and failed how), when it was loaded; the device's own firmware version where it has one (an NVMe's, a dock's), and whether an update is known (links to the firmware update page) |
| **Dependencies** | suppliers (what this device needs: with kind and state) and consumers (what needs it); for a composite, its parts and which are missing; for a sub-node, its parent function |
| **Log** | the log lines of this node, live, with severity colours and the usual log filters; a button to raise this driver's log level (`driver.log`) for a while; "open in Log Viewer" |
| **Performance** | live graphs and numbers, sampled once a second while the tab is open: interrupts per second; requests in flight (queue depth), completed per second, latency (median, 99th percentile); bytes or packets or frames per second by class; errors and retries; request timeouts; DMA mapping count and bounce buffer use; for user-mode drivers the hop latency (interrupt to driver wake) and ring wake-ups per second; class-specific counters the driver publishes (link errors, dropped frames, underruns). "Record" saves a minute of samples to a file |
| **Parity** | which reference driver ours follows (for example "Linux 7.3.7 `drivers/net/wireless/intel/iwlwifi`, dual GPL-2.0/BSD, translated"), the audit document in `docs/architecture` if there is one, and the feature table from the package's parity file: implemented, partly, missing, not applicable, each with a note (for example "Wake on wireless: missing", "6 GHz: implemented", "ASPM L1.2: implemented, verified against trace") |
| **Details** | raw data for people who want it: PCI configuration space decoded and as hex; every capability; USB descriptors decoded; the HID report descriptor decoded; ACPI object dump (`_CRS`, `_PRx`, `_DSD`, methods present); the device-tree node's properties; EDID for a display |

For a **bus or controller** node the pane adds a **Children** summary
(counts by state) and bus actions (rescan; for a USB port: power
cycle; for a PCI hot-plug slot: power off for removal). For a
**class group** it shows the group's devices as a table that can be
sorted by any column.

### The driver detail pane

Selecting a driver (in the By driver view, or from a device's Driver
tab):

| Section | Shows |
|---|---|
| **Identity** | name, version, description, licence, the reference it follows; the package and its files with sizes and hashes; the signature: valid or not, signed by which key (project, repository, unsigned), checked when; kernel interface version or protocol major it was built for; load class (boot set, demand, built in) |
| **Running** | mode: built into the kernel image, kernel module, or user mode. For a module: load address and size of its code and data, load time, the library modules it depends on and which depend on it. For user mode: the host process or processes (identifier, user, memory limit and use, threads, processor time, the scheduling class), the sandbox's allowed ports, the grant's rights |
| **Memory and threads** | pool and DMA memory held (from the ledger, summed over devices plus module-wide), threads with their names and states, timers, deferred work pending |
| **Devices** | the nodes it drives with their states; the match rules it offers (so one can see what it *would* bind) |
| **Faults and restarts** | every fault attributed to the driver (time, device, kind, address and symbol, whether it was survived), every restart, leaks the ledger found at removal, protocol violations (user mode); the "last known good" flag if it was disabled after a crash |
| **Checking** | the checking mode switch with its options (main note, "Checking mode"); the fault injection rules active and a form to add one (user-mode note, "Fault injection"); the trace ring switch and a viewer. All marked as developer tools, behind an "advanced" disclosure, and all requiring an administrator |
| **Settings** | disabled or enabled; mode override (kernel or user) for dual-mode drivers; host grouping override; log level; previous version available for roll back |

Buttons: Load, Unload, Restart (reload the same version), Swap to
another installed version, Roll back, Disable, Enable.

### Actions

Every action is available from the context menu of a row, the buttons
of the detail pane, and the command line.

| Action | On | Does |
|---|---|---|
| **Load** | an installed driver | loads the module or makes the package eligible, then binds it to matching unbound nodes |
| **Unload** | a loaded driver | stops and removes its devices, then unloads (main note, "Hot swap") |
| **Restart driver** | a device or a driver | stop and start with the same version; for a module, a fresh copy |
| **Swap / update / roll back** | a driver | the swap sequence, to another installed version |
| **Disable / enable** | a device or a driver | persistent; a disabled device's node stays, unbound and powered down |
| **Choose another driver** | a device | binds a named candidate, as a persistent override for this device or for every device with these identifiers |
| **Remove override** | a device | back to the matcher's choice |
| **Reset device** | a device | the bus's reset: function-level, secondary bus, hot reset of the link, USB port reset, power cycle through its power resource; a menu when there are several, with the strongest marked |
| **Recover** | a device | run the recovery ladder now |
| **Rescan** | a bus, or everything | ask the bus driver to enumerate again |
| **Eject / safely remove** | a removable device or a hot-plug slot | stop the subtree, then tell the user it can be unplugged; for a slot with power control, power it off |
| **Forget** | a remembered device | drops its record and its per-device settings |
| **Allow / block** | an external device waiting for approval | the USB4 and external PCIe policy |
| **Power: allow idle power-down, allow wake** | a device | policy switches |
| **Diagnose / dump** | a health reporter | on demand |
| **Checking mode, fault injection, tracing** | a driver | developer tools |
| **Install a driver package** | a file or a repository package | through `pkg`; then load |

### Impact before action

No action that stops something runs without first showing what it
will stop. The driver service computes an **impact** for the
requested action and returns it without acting; the program shows it,
and the action is sent only with the impact's token, so what was shown
is what is done (if the system changed in between, the token is
stale and the impact is computed again).

An impact lists:

- **devices** that will stop: the target, everything below it in the
  tree, and every consumer through dependency links (with the link
  kind: "powered by", "interrupt through", "part of composite");
- **class devices** that will go away, and what is using them now:
  open handles by process ("Media Player has /dev/audio0 open"),
  mounted volumes on a disk, network interfaces that are up and
  whether they carry the default route or this SSH session, the
  display the desktop is on, the input devices the session is using;
- **what happens to those users** under the class's rules: held and
  resumed (a restart or swap), or failed (an unload or disable);
- a **severity**:

  | Severity | Example | The program |
  |---|---|---|
  | none | restarting an idle camera driver | acts at once |
  | notice | restarting Wi-Fi: "the network will drop for a few seconds" | one confirmation, with "don't ask again for restarts" |
  | warning | unloading the sound driver while a program plays; disabling the only keyboard; removing the driver of the display in use | confirmation listing the users; for the only input device or the display in use, the change is made with a **keep or revert** countdown, as the display settings do |
  | refused | unloading the driver under the mounted system volume or the swap device; stopping a supplier whose consumers can't be stopped; unloading a module that others import | not offered; the dialog says why and what would work instead ("reboot to replace this driver", "restart instead of unload") |
  | forced only | actions that may hang the machine but are sometimes needed for debugging (resetting the bridge above the system disk) | only from the command line with `--force`, as root, never from the graphical program |

The command line prints the same impact and asks the same question
(`--yes` to accept a notice or warning, `--dry-run` to only print).

### Permissions

| Who | May |
|---|---|
| anyone at the machine | open the program; see devices, drivers, status, power state, non-sensitive identifiers; see their own programs' use of devices |
| a log reader (root, `wheel`, the log reader group; the rule the log service already has) | see log lines, timelines, health dumps, fault addresses |
| root only | see raw configuration space, ACPI dumps, serial numbers and other unique identifiers of the machine; the same split `CallReadHardwareData` has today |
| the session's user, without a password | restart a failed device of a class the user may already control (sound, camera, a gamepad, Bluetooth, Wi-Fi), eject a removable device they could unmount, allow idle power-down. These match what "anyone may" in the system settings service |
| an administrator (root, or a member of `wheel` giving their own password, as elsewhere) | everything else: load, unload, swap, roll back, disable and enable, choose a driver, reset, rescan, approve external devices, install packages |
| an administrator, with developer tools enabled in settings | checking mode, fault injection, tracing with payload capture, forcing a mode |
| root on the console or over SSH only | `--force` actions, `--direct` when the driver service is down |

The check is made by the driver service, from the caller's identity
as the kernel reports it (`CallGetChannelPeer`) and, for
administrator actions, a password checked by the system settings
service, the one program that judges passwords today. The graphical
program asks for the password once per window and action class, in
the usual dialog. Every change, and every refusal, goes to the log's
Security channel with who asked.

### Undo

- Each action that changes persistent state (disable, override,
  swap, a power switch, approval of a device) is recorded with its
  inverse. The timeline entry has an **Undo** link, and the program
  has Edit > Undo for the last few. Undo is a new action with its own
  impact, not a rewind.
- An action that could cost the user control of the machine (the
  only input device, the display in use, the network of a remote
  session) is made **provisionally**: it reverts by itself after 15
  seconds unless confirmed. Over SSH the command line does the same
  ("press Enter within 15 s to keep").
- A driver that fails to start after a swap is swapped back by the
  framework itself (main note, "Swapping a driver"). A driver that
  crashes the machine is caught by "last known good" at the next
  boot. Both show in the timeline as automatic undo.
- What can't be undone says so before it is done: a device reset
  (state in the device is lost), forgetting a device, a firmware
  flash.

### The event timeline

A chronological list, newest first, of everything the device manager
and the driver service did or saw:

- hot plug: arrivals and departures, with the port;
- binding: which driver, which rule; unbinding and why;
- starts with their duration; start failures with reason and code;
- firmware requests: which file, found or not;
- waits beginning and ending ("TPD0 waited 1.2 s for AMDI0010");
- power transitions that matter (first idle power-down, wake events
  with their source, each suspend and resume with the slowest
  devices and any unmet standby constraint);
- failures detected, each recovery step, the outcome;
- hardware error records;
- user actions with who made them, and their undo;
- driver loads, unloads, swaps, package installs;
- configuration changes (a driver disabled, an override set).

Each entry links to its node and driver and to the log lines around
it. Filters: by device (automatic when one is selected), by driver,
by kind, by severity, by time. The kernel keeps the events of the
current boot in memory (a ring of several thousand); the driver
service writes them to the log service's System channel as
structured records, so earlier boots are in the journal, and the
timeline can show "the last time this device failed" from weeks ago.
A **boot summary** entry heads each boot: how long device bring-up
took, the slowest drivers to start, devices with no driver, devices
that failed.

### The report

**Report** (the button, `devices report`, and what `hwreport`
becomes) writes one folder, or one compressed file, holding:

- `report.txt`: readable, the whole tree by connection with every
  tab's content per device, the drivers, the timeline of this boot,
  the problems first;
- `report.json`: the same as data, with a format version, for tools
  and for comparing two reports (`devices diff A B`: what appeared,
  disappeared or changed state between two reports, which is how a
  regression between two builds is found);
- the binary attachments `hwreport` already collects (ACPI tables,
  SMBIOS, EDIDs, expansion ROMs, configuration space) and the new
  ones: health dumps, trace rings that were on, the last crash
  reports of driver hosts, the driver index;
- the kernel log and the boot logs, as now.

Privacy: serial numbers, MAC addresses, Bluetooth addresses, disk
identifiers, Wi-Fi network names and the user's name in paths are
**replaced by stable placeholders by default** ("serial-1"), since a
report is made to be sent to someone; `--include-identifiers` keeps
them. The dialog shows the report's size and where it was written and
offers to open the folder.

The existing boot mode `report` and `hwreport --power-off` keep
working, on the new data. `hwreport` already puts the driver coverage
summary at the top of `report.txt` (every node with its ids, driver and
state; the devices without a driver and the failing ones first), and
`devices.txt`/`devices.json` beside it (docs/architecture/real-hardware.md,
"Trying drivers on a real PC").

## The command line

One program with two names (`devices` is device-centred, `drivers`
driver-centred; each accepts the other's subcommands), built on
`libdevices`. Output is aligned text for people and `--json` for
scripts on every subcommand, with the same field names as
`report.json`.

```
devices                              the By type view, one line a device, with status marks
devices tree [--resources]           By connection
devices problems                     only what is not working, with reasons
devices show NODE [--tab NAME|--all] the detail pane as text
devices find TEXT                    search as the search box does
devices by-resource [memory|ports|interrupts|dma|gpio|power]
devices by-power
devices watch [NODE]                 the event stream, live (like udevadm monitor)
devices timeline [NODE] [--since T]  the timeline
devices top                          live counters for all devices, sorted (interrupt rate, queue depth)
devices why NODE                     why this driver; the losing candidates; or what it waits for
devices reset NODE [--kind flr|bus|port|power]
devices rescan [BUS]
devices disable|enable NODE
devices bind NODE DRIVER [--always]  choose a driver; unbind NODE; rebind NODE
devices eject NODE
devices forget NODE
devices allow|block NODE             external device approval
devices power NODE [idle on|off] [wake on|off]
devices report [-o DIR] [--include-identifiers]
devices diff REPORT-A REPORT-B

drivers                              loaded drivers: mode, version, devices, memory, restarts
drivers list --installed             every installed package, loaded or not
drivers show NAME                    the driver detail pane as text
drivers load|unload|restart NAME
drivers swap NAME VERSION ; drivers rollback NAME
drivers disable|enable NAME
drivers resources NAME               the ledger
drivers health [NODE] [diagnose|dump|recover REPORTER]
drivers check NAME on|off [OPTIONS]  checking mode
drivers inject NAME RULES ; drivers inject NAME clear
drivers trace NODE on|off|show|capture FILE
drivers mode NAME kernel|user        dual-mode override
drivers install FILE|PACKAGE

Common: --json  --dry-run (print the impact only)  --yes  --force  --direct
```

A **NODE** can be given the way a person would: a path in the tree
(`pci/0000:04:00.0`, `usb/1-5`, `acpi/\_SB_.I2CD.TPD0`), a class
device name (`disk0`, `wifi0`, `camera0`), an identifier
(`8086:2725`, if only one device matches), or the number `devices`
printed.

Exit codes distinguish refused, failed, needs confirmation, and not
found, so scripts and tests can tell them apart. Tab completion data
comes from the library.

The kernel debug shell (docs/architecture/diagnostics.md, "The kernel
debug shell") gets a small `devices` of its own, reading the same
kernel structures directly, for when user mode isn't running.

## The interfaces behind it

### Kernel: the `devices` device

A character device, `/dev/devices`, served by the device manager.
Reading and control requests only; the records are in
`shared/Abi.Devices.inc`, sized and versioned like the other ABI
records.

**Queries** (control requests with a record in and out; lists are
read in pages with a continuation value):

| Request | Returns | Who |
|---|---|---|
| `DevicesGetSnapshotInfo` | the tree's **generation** (a counter that goes up on every change), node and driver counts | anyone |
| `DevicesListNodes(Parent or all, AfterNode)` | node identifiers with their parent, bus, state, status code, driver, class flags: enough to draw the tree | anyone |
| `DevicesDescribeNode(Node, Part)` | one part of a node: identity and names; identifiers and properties; state history; driver binding and the match explanation (the rule, the rank, the candidates with their outcomes); resources; power; dependencies; firmware requests; class devices; counters | anyone; parts marked sensitive (raw configuration space, firmware table dumps, unique identifiers) root only |
| `DevicesListDrivers`, `DevicesDescribeDriver(Driver, Part)` | identity and signature state; mode and hosts; module memory; ledger totals and entries; devices; faults and restarts; checking and injection state | anyone; fault addresses and ledger back traces for log readers |
| `DevicesListResources(Kind, After)` | every resource of a kind with its owner: the By resource view | anyone; physical addresses root only (shown as sizes and kinds to others) |
| `DevicesListUsers(Node)` | open handles on the node's class devices by process, mounts, interfaces up: the raw material of an impact | anyone, for their own processes; an administrator, for all |
| `DevicesReadCounters(Node or all)` | the counters as of now, with a timestamp | anyone |
| `DevicesReadEvents(AfterSequence)` | timeline events of this boot from the kernel's ring | anyone; details by the log reader rule |
| `DevicesReadHealth(Node, Reporter, What)` | diagnose text, a dump's bytes | log readers |

The existing `CallReadHardwareData` kinds (PCI functions with
configuration space, ACPI tables, SMBIOS, expansion ROMs, USB4
domains) stay as they are; `DevicesDescribeNode`'s raw parts are
defined to return the same bytes, so `hwreport` moves over without
its output changing.

**Consistency.** Every answer carries the generation it was read at.
A client that pages through a list and sees the generation change
starts the list again (or, for a live view, applies the events in
between). Nodes are named by a 64-bit identifier that is never
reused within a boot, so a stale identifier is an error rather than
another device.

**Change notification.** Opening `/dev/devices` gives a per-open
event queue (as `/dev/gamepads` and the graphics nodes have); the
handle is ready when events wait, so it fits `CallWaitForHandles`
with everything else. An opener sets a filter (kinds of event, a
subtree) and reads **event records**: sequence number, time, kind
(node added, removed, state changed, driver bound, unbound, start
failed, waiting began and ended, power state changed, failure
detected, recovery step, firmware requested and answered, hardware
error, driver loaded and unloaded, configuration changed, action
requested and by whom), node, driver, status code and a short text.
A slow reader loses nothing silently: if its queue overflows it gets
one "events lost, re-read the snapshot" record. This one stream is
also what the main note calls the device event stream: the driver
service, the desktop's notices, the file manager's device list and
the sound and camera choosers are all readers of it.

**Control requests** (the actions). The kernel accepts them only from
root. The driver service is the normal caller; `--direct` is root at
a terminal.

| Request | Arguments |
|---|---|
| `DevicesBind`, `DevicesUnbind` | node, driver (or "best match") |
| `DevicesRestart`, `DevicesRecover` | node |
| `DevicesReset` | node, reset kind |
| `DevicesSetEnabled` | node or driver, on or off |
| `DevicesRescan` | bus node or all |
| `DevicesEject` | node |
| `DevicesLoadDriver`, `DevicesUnloadDriver`, `DevicesSwapDriver` | module, version |
| `DevicesSetPowerPolicy` | node, idle and wake switches |
| `DevicesAuthorize` | node, allow or block |
| `DevicesSetChecking`, `DevicesSetInjection`, `DevicesSetTracing` | driver or node, options |
| `DevicesRunHealth` | node, reporter, diagnose, dump or recover |
| `DevicesComputeImpact` | any of the above, not carried out: returns the impact and a token bound to the current generation |

Each action request may carry an impact token; with one, the kernel
refuses if the generation has moved in a way that changes the impact.
The kernel itself enforces the rules that protect the system whatever
the caller says (the system volume's driver, modules others import,
suppliers of running consumers), so a bug in the service can't make
the kernel do what the main note says can't be done.

**Counters.** The framework counts for every node, at no cost to
drivers: interrupts (in the dispatcher), requests started, completed,
failed, timed out and in flight with a latency histogram (in the
class frameworks and the relay), bytes by direction, power state
residency and transitions, recoveries. Drivers may add named counters
of their own (a small table registered at start; reading it is a
memory copy, no call into the driver, so a hung driver's counters
still read). Counters are per-processor where the path is hot.

### The driver service: port `drivers`

The service's protocol (`Sys.DriverService` in libsystem, one request
and one reply record, like the system settings service's):

- **actions**: each of the control requests above, with the caller's
  credentials checked, the impact computed and compared, the action
  logged and forwarded;
- **policy**: persistent disables, overrides, mode and host choices,
  the external-device approval list, power switches, kept in the
  system's settings under `Drivers/...` and given to the kernel at
  start and on change;
- **packages**: list installed driver packages with their manifests
  and parity files; install, remove, re-index; which repository
  package would match an unbound device;
- **history**: the timeline of earlier boots from the journal;
  remembered (disconnected) devices, which the service keeps in
  `/var/lib/drivers/devices` keyed by identifiers and location, with
  first and last seen and the driver used;
- **undo**: the list of undoable actions with their inverses;
- **names**: the identifier database for readable names (PCI and USB
  vendor and device names, shipped as data files and used only for
  display, never for matching).

### Where the Parity tab's data comes from

- The manifest's `reference` line names the reference driver and its
  licence class (user-mode note, "A driver package").
- A **parity file** (`parity.toml`) in the driver package lists
  features with a state (implemented, partial, missing, not
  applicable) and a note, optionally conditional on a node property
  (a feature only some chips have). It is maintained with the driver,
  like the existing audit documents
  (docs/architecture/wireless-intel-audit.md,
  docs/architecture/intel-wireless-commands.md), and a build check
  keeps its feature names in step with the audit tables where a
  driver has one.
- The device manager shows the entries that apply to the selected
  device. The report includes them, so a bug report says not only
  what failed but what is known not to be implemented.

## What can be built before the overhaul

The program is worth having early: it is the window through which the
overhaul's own progress is seen. Staged so each step ships something
useful.

| Stage | Needs | Delivers |
|---|---|---|
| **M0** | today's kernel only | `libdevices` with a back end over `CallReadHardwareData`: the PCI tree by connection with decoded capabilities, ACPI tables, SMBIOS, displays and EDIDs, USB4 domains; the class devices that exist under `/dev` (disks, network interfaces, sound, cameras, gamepads) under By type; the kernel log filtered by driver prefix as a first Log tab; the Report button producing today's `hwreport` output through the library; `devices` and `devices tree` on the command line. **Read-only.** No status beyond "has a device file or not", no driver attribution except by log prefix |
| **M1** | a few new hardware data kinds, no framework: the USB topology with descriptors (`Drivers.UsbTopology` has it), ACPI devices with `_HID` and status, I2C devices found, interrupt counts per line and vector, which built-in driver claimed which PCI function or USB interface (each driver records its claim in a small table) | the By connection view across buses; a Driver column; interrupt rates; By resource for memory, ports and interrupts; "no driver" for unclaimed PCI functions and USB interfaces, which is the driver audit as a view |
| **M2** | main note phase 1 (device nodes, the device manager, matching) | the real thing, read-only: `/dev/devices` with nodes, states, status codes, the match explanation and candidates, dependency waits, the event stream and the timeline, hidden and remembered devices. `driver.disable=` reflected. The driver service starts here, for history and policy |
| **M3** | phases 2 and 3 (the ledger; stop and start for every driver) | actions on built-in drivers: disable and enable, rebind, restart, reset, rescan, eject, with impact and undo; the ledger in the Resources tab and the driver page; leak reports |
| **M4** | runtime power and health reporters (main note) | the Power tab in full, By power, the Health tab, standby constraints, the performance counters complete |
| **M5** | the module loader (phase 5) and user-mode drivers (U0 onward) | load, unload, swap, roll back; hosts and By host; signatures; checking mode, fault injection and tracing switches; the Parity tab from package files (parity files can be written earlier and shown from M2 for built-in drivers) |
| **M6** | recovery (phase 9) | restart and crash history in full, recovery steps in the timeline, the warning and restarting states |

M0 and M1 are independent of the rest of the overhaul and can start
now. They also settle the library's object model and the two
programs' layout before the kernel side exists, with the back end
swapped underneath at M2.

### Built so far (M0 and M1)

- **Kernel (M1), new hardware data kinds** in `shared/Abi.HardwareData.inc`,
  readable by every user (no configuration space, no addresses):
  15 `PciDevice` (a summary of each function: identifiers, class,
  bridge buses, capabilities by identifier, link, interrupt mode, BAR
  sizes, and the driver started on the function's device node:
  `Io.PciSummary` reads it from the node, the one record of the
  binding, [device-nodes.md](device-nodes.md); the `ClaimPciDevice`
  call each driver made at M1 went with the PCI step), 16 `UsbDevice` and 17
  `UsbConfiguration` (each device behind the xHCI controllers with its
  port path, speed, device descriptor and configuration descriptor,
  and the driver of each interface: `Drivers.UsbReport`), 18
  `PlatformDevice` (ACPI namespace devices with `_HID`, `_CID`, `_UID`,
  `_STA` and their decoded `_CRS`, or device tree nodes, with the
  kernel driver that took them: `Io.PlatformReport`), 19 `I2cDevice`
  (I2C connections found in `_CRS`: controller, address, speed) and 20
  `InterruptSource` (each vector: line or message, target processor,
  count, and its owners: `Io.InterruptRouting`).
- **`libdevices`** (`userland/lib/devices`): `TDeviceTree` of
  `TDeviceNode`s (identifier, connection, bus, class groups, name and
  where the name came from, status, driver and whether it is implied,
  identifiers, properties with sensitive ones marked, resources with
  interrupt counts, decoded details, log tags). `TDeviceSource` is
  the back end; `THardwareDataSource` reads through a
  `THardwareReader` (the kernel's `CallReadHardwareData`, or a
  recording folder written by `devices record`), and falls back to
  the kernel log's `[pci]`/`[usb]`/`[i2c-hid]` lines on kernels
  without the M1 kinds. Views By type, By connection and By resource
  with a search and a needs-attention filter; JSON (format 1) both
  ways; diff; placeholders for hardware addresses, user names and
  serial numbers; the Log tab's filter by driver prefix and device
  address. The hardware report (`hwreport`) moved into the library
  (`HardwareReport.*`) and the report adds `devices.txt` and
  `devices.json`. `Devices.Contents.OpenDeviceSource` is where the M2
  `/dev/devices` back end goes in; callers do not change.
- **`devices`** command: `list`, `tree`, `resources`, `show ID`,
  `find TEXT`, `report [-o FOLDER]`, `diff A B`, `record FOLDER`;
  `--json`, `--problems`, `--all`, `--details`, `--from` (a recording,
  a devices.json or a report folder), `--include-identifiers`.
- **Device Manager** (`userland/apps/devicemanager`, Start menu
  System): the three views, search, Needs attention and Hidden devices
  filters, a summary strip, per-device pages (Overview, Identifiers,
  Resources with interrupt rates, Driver, Log, Details), Copy and
  Report (asking whether to keep identifiers). The Control Panel's
  Devices and drivers page opens it, on the devices without a driver
  or the resources.
- **Tests:** `make devices-test` (host: a recorded made-up machine
  and the Framework 16's kernel log, `tools/DevicesTest`),
  `make device-manager-test` (QEMU: `devices --json` against QEMU's
  devices, a recording read back, the report, the window and the
  Control Panel page; `scripts/test-device-manager.py`). Screenshot
  plan: `docs/screenshots/plans/device-manager.json`.

### M2, kernel side (with the PCI step)

`/dev/devices` is served ([device-nodes.md](device-nodes.md),
`shared/Abi.Devices.inc`): the snapshot and generation, the node list,
each node's identifiers, properties, resources, links, candidates with
the rule that matched and its outcome, the drivers with their match
rules, the timeline, a per-open event queue with filters, and a rescan
for root. Every node has a state and a status code (`driver.disable=`
shows `DEVICE-DISABLED/DRIVER-DISABLED`, a node waiting names the
supplier). Only the PCI bus has nodes so far.

### M2, library and programs

- **The back end** (`userland/lib/devices`): `TDeviceManagerSource`
  (`Devices.ManagerSource`) is what `OpenDeviceSource` returns when
  `/dev/devices` opens: the hardware data's tree
  (`THardwareDataSource`) with the device manager's nodes laid over it
  (`Devices.ManagerNodes`), through a `TDeviceManagerReader`
  (`Devices.ManagerKernel` over the device, or a recording:
  `Devices.ManagerReader`, the `devices` folder `devices record` now
  writes too).
- **How the two sources merge, each device once.** A node's place
  comes from its bus and location, named as the hardware data names
  them (PCI `0000:00:1f.2` is `pci/0000:00:1f.2`, the root bus
  `pci0000:00` is `pci/0000:00`; USB `usb/1-3.2` and `usb/1-3.2:1.0`
  as both name them; a device tree node `dt` and its path). An ACPI or
  I2C node's location is Linux's device name (`PNP0C0A:00`,
  `i2c-PNP0C50:00`) and the hardware data names the device by its
  namespace path, so the node's firmware path finds it
  (`acpi/\_SB_.BAT0`); else the hardware data's node of that bus whose
  identifier or location ends with the location. A merged node whose
  kernel name differs keeps it (`KernelName`: `devices show` prints it
  on the Node line, `devices show PNP0C0A:00` finds the device, as
  does its node number). Where the hardware data has the device, its
  node keeps the name (one that is only an id, `LNXCPU`, becomes the
  device manager's with the id: `Processor (LNXCPU)`), decoded details
  and BARs, adds the kernel's identifiers and properties it lacks, and
  takes the device manager's state, status code and reason, driver,
  binding (rule, rank, every candidate's outcome and text), links (by
  the other node's identifier in the tree), history, times and DMA
  domain. A USB interface's kernel identifiers repeat its device's
  (`usb:vVVVVpPPPP`, `usb:dcDD`, as Linux matches interface drivers
  against them): those stay the device's, so `0627:0001` or
  `usb:v0627p0001` names the device alone, and the interface shows
  its device's vendor and product as a property. A bridge or root bus
  no driver matches stays the PCI core's. A node the hardware data
  does not have gets one of its own from the records (identifiers,
  properties, resources, its group from the PCI class code or the USB
  class triple). A removed node is a **remembered device**: not
  connected, hidden unless Hidden devices is on, greyed, with when it
  was last seen and the driver it had; a device that came back is a
  new kernel node and takes the place, the old record beside it
  (`pci/0000:01:00.0#2`). The root, ACPI's namespace node
  (`acpi/LNXSYSTM:00`) and the fixed buttons are nodes of their own;
  the PCI root bridge's ACPI device (`acpi/\_SB_.PCI0`) stays the
  hardware data's, the root bus node being its companion.
- **States**: `TDeviceStatus` has waiting, starting, failed, disabled
  and removing besides started, no driver and gone; the marks
  (`[wait]`, `[FAIL]`, `[off]`...) and the status codes as words are
  the same in the tree, the detail, the command line and the JSON
  (`statusCode`, `binding`, `links`, `history`, `kernelId`,
  `remembered`; at the top `deviceManager`, `drivers`, `timeline`,
  `eventsLost`: `Devices.JsonManager`). Needs attention: waiting,
  failed, disabled, no driver, gone; not a remembered device.
- **Consistency and live updates**: the nodes are read in pages; a
  page at another generation than the first starts the reading again
  (four times, then a note that the tree may be torn).
  `TDeviceEventFollower` (`Devices.EventStream`) takes what the open's
  queue holds as timeline entries and says when the tree is stale (the
  generation moved) or events were lost (read it all again).
- **`devices`** has the device manager's subcommands: `problems`,
  `why DEVICE`, `info`, `timeline [DEVICE]`, `events [DEVICE] [-t S]`
  and `watch` (the stream, re-reading on a stale tree and after events
  lost), `drivers`, `driver NAME`, `rescan` (root; exit status 3 when
  refused); a device can be named by its identifier, the device
  manager's number or `8086:2725`. `devquery` is folded into it and
  gone.
- **Device Manager**: a mark over each device's picture (waiting,
  failed, disabled, no driver; a group shows the worst of its devices;
  `TTreeNode.Overlay` and `Dimmed` in libcontrols, the overlays
  `overlay-waiting`, `-failed`, `-disabled`, `-no-driver`), the state
  after each name, remembered devices greyed; the band has the reason
  and the status code; the Driver page says why this driver (rule,
  rank, every candidate and its outcome) or what it waits for; the
  Overview has the links and the history; the timeline along the
  bottom, newest first, for the device chosen and what is below it;
  the summary strip counts what needs attention by state ("all devices
  working"); the window follows the event stream every second and
  reads the devices again when they changed.
- **Tests**: `make devices-test` reads a recording of `/dev/devices`
  over the made-up machine (each device once, a disabled, a waiting, a
  failed device, a remembered one beside its return, a node of its
  own, links, history, the timeline with lost events, the queue: an
  event, a stale tree, events lost, a reading torn between two pages
  read again); `make device-nodes-qemu-test` checks through `devices`;
  `make device-manager-test` adds an RTL8139 under
  `driver.disable=rtl8139` (disabled with its code and reason in
  `devices --json`, `show`, `why` and the window) and an NVMe drive
  hot plugged while the window is open (heard, read again, one more
  device; `devices events` prints it).

**M2's remainder** (earlier boots, the other views, the timeline's
filters) came with phase 8: "M2 to M6 as built" below.

**M3 so far** (`DeviceManager.Actions`): the Action menu's Disable
Device, Enable Device, Restart Device and Rebind Driver on the device
chosen (enabled only where they fit: Enable for a device without a
driver). Each makes a dry run first and shows what it affects (the
devices below and depending on it, the class devices' users and what
happens to each); a device that cannot stop shows why and nothing is
offered, and one the device manager does only with force (the system
volume's disk) is refused outright here, since the system needs it
(`devices --force`, as root, is the only way). Root acts at once;
anyone else through the system settings service
(`SystemRequestDeviceAction`, never forced; their password asked
once). `--act KEY` does the same for the device given at start (the
tests). Reset, rescan, eject and undo came with phase 8 (below).

### M2 to M6 as built (phase 8)

Phase 8 (driver-framework.md, "As built (phase 8)") added:

- **Views** (`Devices.Views`): By driver (each driver and the devices
  it holds, then "No driver"), By dependency (each supplier but a
  parent bus, and the devices that need it with the link's kind), By
  power (active, idle and powered down, kept up, not managed by its
  bus, with what holds each up) and Problems (a flat list, the most
  recent change first). In Device Manager's View menu and as `devices
  by-driver`, `by-dependency`, `by-power`; `devices problems` keeps its
  tree form.
- **Power (M4)**: the kernel's DevicePartPower in every node
  (`TDeviceNode.Power`), the Power tab (`Devices.PowerTexts`: state,
  runtime power and why not, holds and who holds it, idle delay,
  resume latency asked for, suspends, resumes, failures, time active and
  suspended, wake capable and armed, the standby constraint and whether
  the last suspend met it), `devices power DEVICE` and `devices show
  --tab power`. The switch "allow idle power-down": Action > Allow Idle
  Power-Down and Keep Powered Up, `devices power DEVICE idle on|off`
  (DeviceActionPowerPolicy; root at once, anyone else through the
  system settings service with an administrator, as the other device
  actions). There is no wake switch: nothing arms a device for wake
  from system sleep yet, and runtime wake is the driver's; the tab says
  whether it can and is armed.
- **Performance (M4)**: DevicePartCounters read when the tab is open
  (every 3 s) or `devices show --tab performance` (two reads a second
  apart): interrupts and their rate, requests started, completed,
  failed and timed out, in flight, bytes and their rates, the median
  and 99th percentile latency from the buckets, queue holds,
  recoveries, power transitions and the driver's own counters; `devices
  top` lists every device's interrupt and request rates, busiest first.
- **Safe mode and last known good** in the views' words: the two
  status codes, DEVICE-DISABLED/SAFE-MODE and
  DEVICE-DISABLED/LAST-KNOWN-GOOD; `devices info` says how the boot
  chose its drivers.

- **Earlier boots (M2)**: the driver service keeps each boot's devices
  and events in `/var/lib/drivers/boots` (Devices.BootHistory: a folder
  a boot, the last 10, written at start and whenever the device
  manager's generation or timeline moved, in two halves so a stop while
  writing keeps the last whole one). Devices of earlier boots that are
  not here now are remembered devices (not connected, when last seen,
  their driver then), their events the earlier boots' timeline. The
  timeline filters by kind and severity (Devices.Timeline): the
  window's timeline bar with Earlier boots, `devices timeline --kind
  --severity --since --boot`; `devices boots`, `devices forget` and
  Action > Forget Device.
- **Reset, rescan and eject (M3)** in the window and on the command
  line: Reset Device (the function's own reset or, for a PCI function,
  the bus), Safely Remove (DeviceActionEject: refused for a built-in
  device and while a volume on its disks is mounted; Sys.SafeRemoval
  unmounts first, the class holds' Flush runs, the driver is stopped
  with a shutdown, DEVICE-STOPPED/EJECTED, and a hot plug slot with
  power control is powered off, as pciehp_disable_slot), Scan for
  Hardware Changes (the buses, then the devices without a driver offered
  to the index's modules again).
- **Undo and kept actions (M3)**: disable, enable, a driver override,
  idle power-down, wake, USB4 approval and a driver's disabling are kept
  in `/var/lib/drivers/settings.txt` and journalled with their inverse
  in `/var/lib/drivers/actions.txt` (the last 200: who, when, which
  boot); the driver service gives them to the device manager at each
  start. Undo is an action of its own with its own entry (`devices undo
  [N]`, `devices actions`, Edit > Undo with Ctrl+Z and the last ten);
  this boot's actions are in the timeline with their Undo. A change
  that could cost control of the machine is provisional: undone by
  itself unless kept within 15 s (Enter on the command line,
  Controls.KeepChangesDialog in the window).
- **The driver pane (M4, M5)**: Resources has the resource ledger's
  holdings; Driver has the module copy (number, state, boot set or
  demand, library), its signature (signed with the build's module key,
  or unsigned and why it was taken), image hash, size, load time,
  whether a previous copy is kept, why it cannot be unloaded now, and
  the developer tools' state (checking mode, fault injection rules, the
  trace ring); Health lists the driver's health reporters (state,
  errors, recoveries, grace period, last diagnose text) with Action >
  Health Reporter to diagnose, dump, recover or clear; History
  (Status and history) has the states with their times, failures,
  recoveries with their steps and the count toward the limit, this
  boot's and earlier boots'; Firmware the files its driver loaded and
  the timeline's firmware events; Dependencies the suppliers,
  consumers, a composite's parts and a sub-node's parent; Parity the
  driver's parity file (below). `devices show NODE --tab KEY` (or
  `--all`) prints any page, `--json` gives them by key.
- **Modules from the window (M5)**: Action > Load Driver Module (a
  module of the index not loaded), Restart Driver Module (a fresh copy
  of the same bytes), Swap Driver Module (the installed file), Roll Back
  Driver Module (the copy the last swap replaced), Unload, Disable
  Driver and Enable Driver (kept), Install Driver Package (pkg, then
  the index read again and a rescan). One version of a module is
  installed at a time (the kernel version's modules folder), so "swap
  to another version" is `drivers swap NAME FILE`: FILE is installed in
  its place and swapped in, the file before put back if the new copy
  does not start.
- **Developer tools (M5)**, under Action > Developer Tools and all an
  administrator's: checking mode for a driver at run time (Io.ResourceLedger's
  list, `/dev/modules` "check NAME on|off": its devices are checked from
  their next start), fault injection rules at run time
  (Io.FaultInjection.SetDriverInjection, `/dev/modules` "inject NAME
  RULES|clear", as driver.inject= takes them; logged when armed) and a
  kernel driver's device's trace ring (Io.DeviceTrace: 8 rings of 256
  entries, lock free, filled from the request, transfer and event
  points at any level: requests with operation, offset, length and
  status, transfers, events; no payloads, the buffers being the
  callers'). A user-mode driver's ring and injection are its relay's
  (`drivers trace` and `inject` there).
- **By host (M5)**: the kernel's drivers, each user-mode host process
  with the devices it drives, and user-mode drivers waiting for a host.
- **M6**: the states restarting (a recovery runs: "recovering: attempt N
  of M") and warning (recovered inside its recovery window, or the last
  suspend missed its standby constraint); each recovery step in the
  timeline says which step it is and how long since the recovery began.
- **Permissions**: anyone may eject, allow idle power-down and restart a
  failed device of the sound, camera, input, Bluetooth and network
  classes without a password (open question 2's proposal; the session's
  user cannot be told from another local user yet, so it is any local
  caller); everything else asks for an administrator through the
  system settings service (SystemRequestDeviceAction, with
  SystemDeviceRescan, SystemDeviceUndo and SystemDeviceDriverTools).
- **The command line** is the design's: `devices` as listed, and
  `drivers list [--installed]`, `show`, `resources`, `load`, `unload`,
  `restart`, `swap NAME [FILE]`, `rollback`, `disable`, `enable`,
  `health`, `check`, `inject`, `trace NODE on|off|clear|show|capture
  FILE`, `mode`, `install`; `devices drivers X` and `drivers X` run each
  other's subcommands (the relays' own, `index`, `latency`, `modules`,
  `copies`, `cycle`, stay with /bin/drivers). `--json` on the listings,
  the pages and `devices power`.

**Parity files.** kernel/parity/DRIVER.toml (installed as
`/lib/drivers/DRIVER/parity.toml`; Devices.Parity reads them):
`driver`, `module`, `reference`, `license`, `audit`, `checked`, then a
`[[feature]]` table each with `name`, `state` (implemented, partial,
missing, not-applicable), `note` and `when` ("bus=usb", a property's
values: the feature counts only for the devices it fits). Written for
the drivers with Linux parity notes: iwlwifi, rtw88, ath10k,
bluetooth (bluetooth-usb), intel-gpu and nvme.

**Where things are kept:** `/var/lib/drivers/boots` (the last 10 boot
records), `/var/lib/drivers/settings.txt` (the kept settings),
`/var/lib/drivers/actions.txt` (the journal, the last 200),
`driver.disable=` in the boot options (a driver disabled by an
administrator, for the boot loader's menu too).

Nothing of M2 to M6 is left.

## Tests

- **Library, on the build machine:** the object model fed from
  recorded snapshots and event sequences (a saved `report.json` is a
  snapshot): tree building for each view, search and filters, impact
  computation over synthetic dependency graphs (including the refusal
  cases), undo records and inverses, placeholder substitution in
  reports, `diff` of two reports.
- **Command line, in QEMU:** every subcommand's `--json` output
  against the kernel's own listing; `--dry-run` impacts for unloading
  virtio-net with an SSH session open (warning), the system volume's
  driver (refused), an idle device (none); exit codes; `watch` seeing
  a USB hot plug; a provisional disable of the only keyboard
  reverting after the countdown.
- **Graphical program:** the controls test harness the other
  programs use, driving the views with a recorded snapshot; a
  screenshot per view for the documentation; status marks for a
  machine with one failed, one waiting and one restarted device.
- **Permissions:** each action as an ordinary user, a `wheel` member
  with a wrong and a right password, and root; refusals logged.
- **Consistency:** a client paging through nodes while devices are
  hot-plugged in a loop never sees a torn tree.
- **Degraded:** the driver service stopped: reading still works;
  actions say why they can't; `--direct` works for root.
- **Real machines:** the report from both laptops and the Pi reviewed
  by eye once per stage; "Problems" on each compared with what is
  known to be missing ([class survey](driver-framework-classes-devices.md),
  "Driver gaps by target machine").

## Open questions

1. **A program of its own or a Control Panel page?** The design says
   its own program, opened from the Control Panel too.
2. **How much may an ordinary user do without a password?** The
   proposal: restart a failed device of the classes they already
   control, and eject. Windows requires an administrator for nearly
   everything; that sends people to an administrator password for a
   stuck webcam.
3. **Developer tools in the same program** (checking mode, fault
   injection, tracing), behind a setting, or a separate tool so the
   ordinary program stays simple?
4. **Remembered devices:** keep forever, or forget after a time (a
   year unseen)? They are also a record of what was plugged into the
   machine, which some users won't want kept; a setting to keep none.
5. **The identifier database** (vendor and device names) is a few
   megabytes of text from the public PCI and USB identifier lists.
   Ship it, ship a trimmed one, or only show names drivers supply?
6. **Report privacy defaults:** placeholders by default as proposed,
   or ask each time?
7. **M0 now?** It can be built on today's kernel as its own small
   project, ahead of the overhaul.

## Sources

- Windows: Device Manager, its views and problem codes, and the
  `pnputil` and `devcon` tools, in Microsoft's hardware developer
  documentation (`https://learn.microsoft.com/en-us/windows-hardware/drivers/`);
  not fetched while writing, cited from memory.
- Linux 7.3.7: `Documentation/ABI/testing/sysfs-bus-pci` (the
  per-device `reset`, `remove`, `rescan` and `driver_override`
  files), `Documentation/driver-api/driver-model/binding.rst`,
  `Documentation/ABI/testing/sysfs-devices-power` (runtime power
  status and control per device),
  `Documentation/networking/devlink/devlink-health.rst`,
  `Documentation/admin-guide/dynamic-debug-howto.rst`; the user-space
  tools `lspci`, `lsusb`, `udevadm`, `lshw` and the desktop
  environments' hardware panels are described from use.
- macOS: System Information and `system_profiler`, `ioreg`, described
  from use.
- This system: docs/architecture/real-hardware.md ("The hardware
  report"), docs/architecture/services-settings.md ("The system
  settings service"), docs/architecture/diagnostics.md ("Logging").
