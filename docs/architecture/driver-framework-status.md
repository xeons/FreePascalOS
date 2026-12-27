# Driver framework: status and migration plan (DRAFT design)

<!-- summary: DRAFT: which parts of the driver framework are built (phase by phase, with their findings), and the migration plan that moves today's drivers onto it -->

This is a part of the [driver framework](driver-framework.md) design:
what of it is built, and the plan for the rest. The design itself is in
the main note and its other parts (hot swap and recovery are in
[driver-framework-recovery.md](driver-framework-recovery.md)).

## Status

| Phase | State | Where |
|---|---|---|
| 1, the core | done: nodes, driver descriptions, matching and ranking, `driver.disable=`, kernel services and supplier links as the start order, the waiting state with its reason, the `[devices]` list, `/dev/devices` with events (M2's kernel side) | branch `driver-framework`; [device-nodes.md](device-nodes.md) |
| 1, PCI | done: every PCI driver registers a description (storage, network, wireless, sound, xHCI, USB4, LPSS I2C, SDHCI, graphics, RP1, the 6300ESB watchdog, the IOMMU self test, bridges); PCI hot plug binds through the device manager | branch `driver-framework` |
| 1, USB | done: device and interface nodes (the hub tree below the xHCI function), every USB driver a description with Linux's `usb_device_id` rules (the generic `usb`, hub, usb-storage, gamepad, qmk-backlight, hid, audio, bluetooth, video), removal on unplug, `driver.disable=`, hardware data kind 16 from the nodes. Platform xHCI controllers are nodes of their own bus (ACPI's `xhci-platform`, the device tree's `dwc3`) | branch `driver-framework`; [device-nodes.md](device-nodes.md), "USB" |
| 1, ACPI and I2C | done: ACPI devices as nodes (identity in Linux's order, `_DSD` properties, resources, `_DEP` and GPIO links, the fixed buttons, root bridges as the PCI root buses' companions), every ACPI driver a description with Linux's ids (`ec`, `battery`, `ac`, `button`, `thermal`, `processor`, `acpi-lps0`, `amd-pmc`, `cros-ec-lpc`, `i8042`, `rtc-cmos`, `hpet`, `serial8250`, `pl011`, `videocore-mailbox`, `amd-gpio`, `intel-gpio`, `designware-i2c`, `genet`, `xhci-platform`, `sdhci-platform`, and `pci-link`, `container`, `processor-container`, `system` for Linux's scan handlers), I2C devices as nodes below their controllers with `i2c-hid` bound through its table, hardware data kinds 18 and 19 from the nodes; the ACPI halves of the platform drivers (mailbox, UARTs, xHCI, SD hosts, GENET) registered next to their device tree halves. No WMI bus, TPM or SMBus driver exists to convert | branch `driver-framework`; [device-nodes.md](device-nodes.md), "ACPI" and "I2C" |
| 1, device tree | done: the nodes `of_platform_populate` would make (and those RP1's and the firmware's drivers populate), matched as `of_match_device` does, with fw_devlink's links; every device tree driver a description with compatible rules (the watchdog, brcm-pcie, the mailbox and firmware, the UARTs, DMA, RP1's fan, PWM and clocks, HDMI audio, the GEM, dwc3, sdhci-brcmstb, and the parts the kernel runs itself: GIC, timer, PSCI, PL031, simple buses, fixed clocks, the ECAM host, reset and MSI controllers); PCI root buses below their host bridge's node; hardware data kind 18 names a node's driver. | [device-nodes.md](device-nodes.md), "The device tree" |
| 2, the resource ledger | done but reclaiming: owners on threads, deferred calls, timers, interrupts and heap blocks; entries for DMA, device memory, firmware and class registrations with back traces; the check after removal and its leak reports; checking mode (`driver.check=`, foreign and unknown releases, use after removal); the firmware service's additions; node-owned DMA attributes; the ledger in `/dev/devices`, `devices` and Device Manager; every leak USB unplug showed fixed | [resource-ledger.md](resource-ledger.md) |
| 3, stop and start | done: the contract (`StopDevice`, `RemoveDevice`, `StopRefusal`, deadlines and the watchdog hook), device queues (sequential, parallel, manual; hold, drain, fail), class holds for disks, network adapters, audio, input devices and serial ports (filters moved to a disk's new device, a parked disk given back only to its medium), device actions (unbind, bind, rebind, restart, cycle) with their impact and the system volume only when forced, fencing (bus mastering, the IOMMU's blocking domain), the ledger check and reclaim after each removal, system sleep in tree and link order with prepare, suspend, late and noirq phases, `devices unbind/bind/rebind/restart/cycle/check`. Converted: virtio-net, virtio-blk, e1000/e1000e, rtl8139, NVMe, AHCI, HD Audio, AC'97, the i8042 keyboard and mouse ports, battery, ac, button, thermal, processor, acpi-lps0, amd-pmc, serial8250/pl011 (ACPI and device tree), SDHCI (PCI, ACPI, sdhci-brcmstb), AMD and Intel GPIO (lines disconnected, per pin in the ledger, the consumer's link marked in use), DesignWare and LPSS I2C (their devices' nodes removed and made again), i2c-hid with the touchpad (parked, gestures reset), usb4-nhi (tunnels and routers taken down in order; the PCIe ports `_DSD usb4-host-interface` names stop first), RP1 GEM, GENET, simple-pm-bus, fixed-clock, pci-bridge and isa-bridge, PCI hot plug removal (drivers stopped first, the attention button), the Pi 5's watchdog (handed over), DMA (channels released), HDMI audio, RP1 (vectors given back, peripherals' nodes made again), PCIe host (functions removed), fan, PWM, clocks, resets and MIP nodes, and the USB group: xHCI (PCI, ACPI, dwc3) with detached nodes taken back on start, per-interface unbind, hub, usb-storage, hid, USB audio, video, bluetooth, gamepad, gamepad-vendor, qmk-backlight and relay-bound user-mode drivers (no USB network or CDC driver exists). Refused with their reasons: ec, rtc-cmos, hpet, pci-link, the console's UART, usb4-nhi with a tunnel up and no port named, and the boot-set suppliers (the mailbox, the HAL's platform nodes, pci-host-generic, the firmware's interface and clocks). cros-ec-lpc stops since 3a. Device Manager: disable, enable, restart and rebind with their impact (M3). Wireless: the 802.11 layer's adapter unregister (`Wireless.AdapterRemoval`; the adapter kept, its wlanN taken back by the next start), rtw88, rtw89, ath10k, iwlwifi, mt76 and the simulated radio's node (FPOS0003); also r8168/r8125, i6300esb, the IOMMU self test, gpio-sim; TPM CRB/TIS, MEI, rtsx_usb with the Memory Stick slot and the ACPI platform drivers (WMI, asus-wmi, acer-wmi, intel-vbtn, soc-button-array, acpi-fan, int3400/int3403, proc_thermal) had stops. The displays: a display hold (displays and graphics minors the kernel's, a gate on every call, programs' framebuffer mappings redirected to a stand-in page, the console in its shadow while display 0 has no driver, `UnplugGraphicsDevice` as `drm_dev_unplug` with `drm_atomic_helper_shutdown`, the display server reconnecting), with bochs, virtio-gpu, amdgpu and intel-gpu (display 9 to 13; its pipes left lit on the firmware's framebuffer) stopping and starting; HDMI/DP audio providers and backlights can be withdrawn. Not run on hardware yet: the amdgpu and intel-gpu stops | [stop-and-start.md](stop-and-start.md) |
| 3a, composites and sub-nodes | done: function sub-nodes (`Io.SubFunctions`: made by a parent's driver, `sub:` and `hdaudio:` rules, detached across its restart and given back, removed with it) and composite nodes (`Io.DeviceComposites`: parts by role found by tests, part links in the start and stop order, waiting for parts with the reason, stopped when a required part goes), `/dev/devices` ABI 5 with `DevicePartAssembly` and the part and property events, `devices` and Device Manager showing parts, sub-nodes and what a composite waits for. Converted: HD Audio (codecs as `codecN` sub-nodes with `hda-codec-generic`, `hda-codec-realtek` with Linux's Framework and MSI fix-ups, `hda-codec-hdmi`; jacks as node properties and events), HDMI/DP audio as the `display-audio` composite of the HDMI codec and the GPU's display node, AMD ACP 6.3 (`snd-pci-ps` and `acp-pdm-dma`), the Framework EC (`cros-ec-lpc` stops now; its cells `cros-ec-hwmon`, `cros-charge-control`, `cros-keyboard-leds`, `cros-usbpd-charger` by its feature flags). The display side of HDMI audio followed (Intel's AUD sequence, AMD's azalia endpoints and DIG audio on every DCN the driver knows, DisplayPort and HDMI with the EDID over DDC, monitors' ELDs and hotplug through `Graphics.DisplayAudio`), and the Realtek codecs' automute, auto-mic and ALC225-family headset mode; the MSI EC and MSI WMI. Descriptions from firmware: `_DSD` data node graphs, device tree ports and endpoints (`Io.FirmwareGraph`), the AMD and Intel sound machine tables as `sound-machine` composites. Not yet: NVIDIA (deferred: its display driver is a project of its own after the merge) | [device-nodes.md](device-nodes.md), "Composites and sub-nodes" |
| 3b, the new classes | done: one class device registry (`Io.ClassDevices`: by class, node and name; holds across a restart with claim back and replay, the ledger entry, rundown, events 26 to 28, `/dev/devices` ABI 6 list, describe and set) and on it, in Linux's names and units: power supplies (ACPI battery and ac, `cros-usbpd-charger`, cros-charge-control's end threshold), thermal zones and cooling devices, hardware monitors (`k10temp`, `coretemp`, `cros_ec`, NVMe), lights with triggers and multicolor lights (keyboard backlights, USB keyboards' lock lights, cros-ec's LEDs with chromeos-auto), sensors (HID ambient light), radio switches (Wi-Fi, Bluetooth; airplane mode, `rfkill`), Type-C (UCSI over ACPI; cros-ec with GOOG0014, as Linux), the SCSI command layer (usb-storage BOT, AHCI ATAPI), card hosts and cards (an mmc core behind host operations; SDHCI PCI, platform, brcmstb), entropy sources (the processor's, `virtio-rng`, `iproc-rng200`, with the pool's entropy count). The tray, Settings, `powerstat`, Device Manager and `devices` read the classes. Class devices sit under their device's node (lock lights, radio switches, SCSI devices), SCSI hosts keep their numbers across a restart. With the class survey's remaining items: UAS with xHCI streams, the TPM RNG (built before), accelerometers (bmc150, kxcjk-1013, mxc4005, acer-wmi's BST0001), the MSI EC's charge thresholds | [device-classes.md](device-classes.md) |
| 4, the KPI line | done: the grouping (`kernel/programming-interface.list`: 223 KPI units in 26 subjects, the core's units with only the routines drivers may call, 9 library units' sets), `make kpi-check` over the sources and the kernel build's objects both ways (in `make test`; 684 driver units of 24 groups use only the KPI, 1036 core units no driver unit but the built-in table; 0 violations on amd64 and arm64, no exemption list), the frameworks out of `kernel/drivers/` (graphics and displays, the kernel's devices, keyboard translation, the IOMMU's domains), the HID parser to `hid/`; moved across: the watchdogs' reset wait to `Kernel.Clock`, AHCI's page table lookup to `Io.Dma` (`TranslateDmaVirtualAddress`); the core's calls into drivers inverted: start stages (`Io.DriverStartup`) registered by the built-in table, operations tables for the platform's controller, low-power idle device and USB4 controls (`Power.PlatformProviders`), the hardware report (`Io.HardwareReports`), Bluetooth's HID profile (`Bluetooth.ProfileDrivers`), the relay's USB bus (`Relay.Buses`); drivers out of the core (the Pi's clocks, Bluetooth HID, the relay's USB side), the serial class's rings and opens into it | [driver-framework.md](driver-framework.md), "The line as drawn (phase 4)" |
| 4a, runtime power | done (amdgpu BOCO built as far as the driver holds GPU state: see "As built"; nothing left): the core (Linux's runtime PM rules in `Io.RuntimePowerEngine`, one worker thread, holds for drivers and around their start and stop, leaked holds counted, a failed resume's restart, `power.runtime` in Device Manager), PCI D-states and PME (`Io.PciPower`), ACPI device power and counted power resources (`Io.AcpiDevicePower`), ports to D3 by `pci_bridge_d3_possible` (hotplug ports kept up), system sleep's direct complete, the standby constraint check (LPS0 function 1), NVMe APST as Linux sets it, USB selective suspend with remote wakeup and xHCI runtime power, LPSS, DesignWare and i801 I2C (1000 ms, held per transfer, set up again on resume; i801's ACPI claim), class holds (network up, KMS display lit, input open, audio playing), resume latency requests and the processor latency limit in the idle state choice; `make runtime-power-host-test` (85) and `make runtime-power-test` (77) | [driver-framework-runtime-power.md](driver-framework-runtime-power.md) |
| 5, the module loader | done, with libraries in the kernel: ELF relocatable `.fmod` modules from `kernel/modules.list` (roots, entries by stage, load class, rules collected from the drivers' tables), built against the kernel's units, linked with `ld -r`, stripped, signed with Ed25519 and listed in `/lib/modules/VERSION/modules.index`; the export table (the KPI's 29,954 symbols by name hash) and interface version linked into the kernel; the module area within 2 GB of the kernel, W^X after relocation; linking at load in `load_module`'s order with amd64 and arm64 relocations; `driver.require-signature`; demand loading at the boot pass and on each node offered; `/dev/modules`, `drivers modules` and `drivers load`; `BUILTIN=` (all on arm64). 50 modules on amd64: Ethernet, Wi-Fi, Bluetooth, sound, displays and GPUs (Intel's with the late takeover of the firmware's pipes), cameras, card readers, TPM, MEI, the laptop platform's WMI and ACPI drivers, thermal, SMBus, game pads, QMK, AMD's microphones, I2C, GPIO, touchpads and the sensor hub, the Framework EC, AMD's PMC, USB4, virtio-rng; ranking independent of registration order; module routines named in back traces. Built in by the design's core list: the ACPI core drivers with the EC's region handler, the serial ports with the debug port, the watchdogs. Library modules and the boot set came with phase 6. Unloaded and swapped since phase 7; module loading on arm64 hardware is untested | [module-loader.md](module-loader.md) |
| 6, the boot set | done: the boot-set file and the boot modules in `\FreePascalOS\boot` on the ESP, written by the build from `kernel/modules.list`'s class `boot` and carried by every image and the installed system; the UEFI loader reading them (or a network boot's server) into memory of their own and listing each, read or not, in the boot information (version 9; 10 with the set's kind and file); the kernel linking them through the module loader (signatures verified) before the buses make nodes, their entries at the start stages their built-in calls had; library modules (`usb-core`: xHCI, the bus and the hub driver; `i8042`) with dependencies, resolution against them and `BUILTIN=`'s closure; the classes `boot` and `system`. Boot modules: `ahci`, `virtio-blk`, `nvme`, `usb-core`, `sdhci`, `usb-storage`, `usb-hid`, `i8042` (816 KiB). A missing, damaged or refused boot module is named by the loader and the kernel, falls back to `/lib/modules` when the system volume is reachable, and is named again under the storage summary when it is not; `BUILTIN=` builds any of them in. `make boot-set-qemu-test` (60 checks: the system volume on AHCI, virtio-blk, NVMe, USB and SD; missing, the library missing, bad signature, no module, no file, `driver.builtin-only`; this machine's set, the menu's generic choice, `bootset=` naming no file). Reviewed after against UEFI, Linux and the user's laptops ([boot-set.md](boot-set.md), "Review (after)": the Pi 4 SD card's boot set, a skipped stage's module entries, the loader's ranges checked, the messages). This machine's boot set: the installer chooses it from the device list (the generic set less the storage and input modules that drive nothing here, with their dependencies; `machine` in the file), keeps the build's as `boot-set.generic` and writes a boot menu whose second entry boots it (`bootset=generic`); the driver service adds a module once it drives a device (the set grows, never shrinks), `drivers boot-set [machine\|generic]`; the loader and kernel say which set, and a machine set's left-out modules are not missing (`install-test`, `devices-test`). arm64 hardware stays as it is: everything built in (decided, [boot-set.md](boot-set.md), "Decisions") | [boot-set.md](boot-set.md) |
| 7, swap and unload | done: module copies (a slot each until freed; live, replacing, going, kept, hung; a copy number and the file's SHA-512 prefix; `try_module_get`/`module_put` references; library users), `delete_module`'s decision (not loaded, a library in use, not live, entries without a driver, the system volume's driver, a driver that cannot stop, references, during sleep it waits for the resume), unload (devices let go and waiting with MODULE-UNLOADED, the frameworks told, unit finalization in reverse, the grace period on every processor, every thread's stack and the kernel's memory scanned, the heap arena given back with its leaks reported, then the code and tables; else kept, reported and looked at again by the reaper), swap (`drivers reload`: a new copy beside the old, each device moved with its requests held, rolled back if one does not start; `drivers rollback` to the copy replaced), kept handles for disks (requests retried after a cut stop, at most 5) and sound (outputs held), recovery's fresh copy and a call that never returned, `drivers unload/reload/rollback/cycle/copies`, `/dev/modules` verbs, ControlDevicesModuleAction and ControlDevicesListModules (DevicesAbiVersion 8), Device Manager's Reload and Unload Driver Module; `make module-unload-host-test` and `make module-unload-qemu-test`. The frameworks hand a module's state back: WMI block drivers are forgotten at their module's unload (slots reused), the platform controller table is taken under a rundown and framework-platform unregisters it, and a display driver's display records are forgotten, so `wmi-bmof`, bochs and framework-platform unload and are freed (module-unload-qemu-test) | [driver-framework-recovery.md](driver-framework-recovery.md), "As built (phase 7)" |
| 7a, DMA remapping | done | [iommu.md](iommu.md) |
| 8, control | done: the boot menu's Safe mode and Disable a driver... on every boot (with menu.txt, or a key held as the loader starts; the driver list from `\FreePascalOS\boot\drivers`, written beside the boot set; marked and typed names joined to `driver.disable=`), `safemode` (the boot set and the modules marked `safe` only, DEVICE-DISABLED/SAFE-MODE), last known good (one module at a time with a synced record before each, `/var/lib/drivers/last-start`, the next boot naming it and with `driver.last-known-good=on` leaving it out, DEVICE-DISABLED/LAST-KNOWN-GOOD; the setting on Control Panel's Devices and drivers page), the desktop, login and `devices info` saying so, DevicePartPower, DevicePartCounters and DeviceActionPowerPolicy (DevicesAbiVersion 9); `make control-qemu-test`. Boot modules are not covered by last known good (the boot menu is for them) | [driver-framework.md](driver-framework.md), "As built (phase 8)" |
| M2 to M6, Device Manager | M0, M1 and M2's kernel side done earlier; with phase 8: the views By driver, By dependency, By power and Problems, the Power and Performance tabs, the idle power-down switch, `devices by-driver/by-dependency/by-power/power/top` and `show --tab`; with phase 8's rest: earlier boots' devices and the timeline across boots (boot records by the driver service), reset, rescan, eject, undo and kept actions, the device pages (Resources with the ledger, Health, History, Driver, Firmware, Dependencies, Parity), By host, module Load/Restart/Swap/Roll Back and the Developer Tools (checking, injection, tracing) in the window | [driver-framework-device-manager.md](driver-framework-device-manager.md), "M2 to M6 as built (phase 8)" |
| 9a, hardware error records | done: machine checks on x86-64 with Linux's defaults and quirks (Intel CMCI and LMCE; AMD SMCA, threshold and deferred error interrupts), the adaptive poll and storms, the #MC handler (a panic with the record kept, ending a program, failing a user copy, retiring the page); APEI's GHES sources (polled, SCI/GPIO, NMI), BERT, ERST keeping a fatal record across the reset, EINJ behind `einj=on`; CPER decoding; PCIe AER and DPC where `_OSC` grants them, with recovery through optional driver error routines; the record ring, `/dev/hardwareerrors`, `hwreport --errors`, Device Manager's errors section. Not done: other sources as records (IOMMU faults, storage, USB), arm64's RAS registers and SDEI; a restart PCI Express error recovery asks for goes to phase 9's ladder | [hardware-errors.md](hardware-errors.md) |
| 9, recovery | done: failure reports and the recovery ladder (3 in 10 minutes, 1, 2 and 4 s, the function's reset then the bus's, then disabled until reboot with its reason in `recovery.*` properties, `devices show` and Device Manager), restarts with class holds and replay, `pci_reset_function`'s methods and quirks (`Io.PciReset`), USB port reset, devlink-style health reporters (iwlwifi's and the simulated radio's `firmware`, Intel graphics' `engine`, MediaTek MT7921/MT7922's `chip`, whose recovery is `mt7921_mac_reset_work`; ath10k and rtw88 report to the ladder), the request watchdog on disks' queues and USB transfers, every `driver.inject=` rule (report, request-lose, bus-timeout, fault-in, fault-after, hang-in, alloc-fail), recovery points around drivers' start, stop and remove and in the frameworks' entries (request queues, class operations, health routines, deferred calls, drivers' threads), the fence page, fenced port ranges and failed bus calls for a driver that may still run, separated allocations (a heap arena per module, guard pages), supervisor protection keys behind `pks=on` (x86-64, PKS hardware or QEMU's TCG), the status codes, `devices reset --kind` and `devices drivers health`; `make recovery-host-test` (54), `make recovery-qemu-test` (55), `make recovery-pks-qemu-test`. with phase 7 a fresh module copy at restart and a call that never returned recovered (the device on a fresh copy, the old one hung until the call returns); dumps saved as files by the driver service (`/var/log/devices/DEVICE/`, a header each, the dump cut at its cap, the oldest let go), listed and printed by `devices drivers health ... dumps` and named in Device Manager's Health tab (devices-test, recovery-qemu-test) | [driver-framework-recovery.md](driver-framework-recovery.md), "As built (phase 9)" and "As built (phase 7)" |
| U0 to U2, user-mode drivers | done: the relay, rings, grants, driver service and `libdriver` (U0); USB interface grants, the driver index, `qmk-backlight` and `gamepad-vendor` dual mode, in user mode by default (U1); stream pools, isochronous transfers, alternate settings, the camera class relay, `usb-video` dual mode in user mode by default (U2) | [U0 as built](driver-framework-user-mode-u0.md), [U1 as built](driver-framework-user-mode-u1.md), [U2 as built](driver-framework-user-mode-u2.md) |
| U3, user-mode drivers new anyway | done: protocol 1.3 (the serial class through the relay, class service drivers); `usb-serial` (CDC ACM, FTDI, CP210x, CH34x); `usb-printer` with the print service (IPP Everywhere: PWG raster, URF, PDF; network printers by URI), `print`, the print dialog, eSCL scanning (`scan`); `goodix-fingerprint` with the fingerprint service, `fingerprint` and login by a touch; `usb-ccid` (T=0, T=1, APDU readers) with the smart card service and `smartcard`; raw access: `/dev/usb` (program relays, permissions through the driver service's `usbaccess` port), `lsusb`, the libusb port (1.0.29 with a back end over `/dev/usb`, libusb's own examples `listdevs` and `testlibusb`, `libusbtest`) | [U3 as built](driver-framework-user-mode-u3.md) |
| U4, I2C, GPIO, ACPI and HID-sensor grants | done: protocol 1.4; I2C device grants (transfers and SMBus to the device's own address through the bus ring), its GPIO lines and interrupts, its listed ACPI methods and `_DSM` functions, power and notifications; HID collection grants; SMBus on every I2C bus and Intel's SMBus host (i801); `at24` read only in user mode (`/dev/nvmemN`, seekable); the sensor hub as a sub-node with the dual-mode `hid-sensor-hub` in user mode by default and the sensors class relay; the GPIO simulator and the virtual sensor hub for the tests; then rematching on every bus (sub-nodes, I2C, PCI; `drivers mode` outlasting `driver.mode=`), the user-mode hosts told of system suspend and resume (the hub's sensors off and on, deadlines held while frozen), chips of several addresses (protocol 1.7: `ControlGrantI2cClaimAddresses`, at24's banks) | [U4 as built](driver-framework-user-mode-u4.md) |
| U5, PCI grants | done: protocol 1.5 and 1.6 (an input device's lock lights); PCI function grants (configuration space through the write policy table, BARs mapped whole pages or by call, ports by call and scripts, MSI-X/MSI and INTx with the disable bit, DMA buffers in a translated IOMMU domain of the function's own with interrupt remapping, refused without unless `driver.dma-without-iommu=unconfined`, bus mastering and decoding by call, the function reset at bind and after a host, fencing, IOMMU faults ending the instance); the random, input and block classes through the relay; libdriver's PCI bus and virtio PCI transport; `virtio-rng` dual mode (the kernel's the default), `virtio-input` user mode only, `rtl8139test` as the DMA test driver; the Realtek PCI card reader (`rtsx-pci`: the PCR, every chip, the SD host, cards as disks of the block class, with the kernel's MMC/SD core built into libdriver) replayed against Linux 7.3.7's own code, `rtsxtest` for the block class in QEMU; `virtio-input`'s lock lights through its status queue | [U5 as built](driver-framework-user-mode-u5.md) |
| U6, the "later" rows | done: measured in QEMU under KVM in both modes (`make user-mode-u6-measurements`: USB audio periods through usbisotest in user mode, 10 to 88 µs median and under 0.5 ms at the 99.9th percentile against 5 ms periods, no period missed, idle or under full load; bulk through libusb against the kernel's usb-storage); decided: USB audio, USB network dongles, Bluetooth profiles and HD Audio stay in the kernel, with why; libusb's bulk IN across the relay's read-ahead fixed (revision 2) | [driver-framework-user-mode-u6.md](driver-framework-user-mode-u6.md) |
| the others | not started | |

## Class survey: remaining items as of phase 8

Every driver or class item the class survey
([buses to networking](driver-framework-classes.md),
[graphics to guests](driver-framework-classes-devices.md), "Driver gaps
by target machine") and the rows above still named as not built when
phase 8 was merged, with the Linux 7.3.7 files each is built from. The
user-mode leftovers (U3's raw `/dev/usb` and libusb, U4's, U6), dumps
as files, the WMI and bochs/framework-platform unload leftovers and
the per-machine boot set are a separate piece of work and not listed.

**NVIDIA's display driver (the MSI's RTX 3060) is deferred to a project
of its own after driver-framework merges, by the user's decision**; it
is the one survey item this list does not build.

From the rows above (3a, 3b, 4a):

| Item | Linux 7.3.7 | State |
|---|---|---|
| UAS, with xHCI streams | `drivers/usb/storage/uas.c`, `uas-detect.h`, `unusual_uas.h`; `drivers/usb/host/xhci-mem.c` (`xhci_alloc_stream_info`), `xhci.c` (`xhci_alloc_streams`), `xhci-ring.c` (stream rings) | built: see "As built" below |
| TPM random number generator | `drivers/char/tpm/tpm-chip.c` (`tpm_add_hwrng`, `tpm_hwrng_read`), `tpm2-cmd.c` (`tpm2_get_random`) | built before phase 8 (`Drivers.TpmChips`: `tpm-rng-N` in the entropy sources, `make tpm-test`); row 3b's note was stale |
| Accelerometers beyond the HID sensor hub's | `drivers/platform/x86/acer-wmi.c` (BST0001), `drivers/iio/accel/bmc150-accel-core.c`, `bmc150-accel-i2c.c`, `kxcjk-1013.c`, `mxc4005.c` | built: see "As built" below |
| The MSI EC, MSI WMI | `drivers/platform/x86/msi-ec.c`, `msi-ec.h`, `msi-wmi.c` | built: see "As built" below |
| HDMI/DP audio on AMD's other DCNs and HDMI outputs | `drivers/gpu/drm/amd/display/dc/dce/dce_audio.c`, `dce_audio.h`, `dce_aux.c`, `dce_i2c_hw.c`, `dio/dcn10`/`dcn30` stream encoders, `dcn30_afmt.c`, `dcn31_afmt.c`, `gpio/hw_ddc.c`, `bios/bios_parser2.c`, the DCNs' `dcn*_resource.c` lists and clock managers | built: see "As built" below |
| Descriptions from firmware | `drivers/acpi/property.c` (`_DSD` data nodes, `acpi_graph_*`), `drivers/base/property.c` (`fwnode_graph_*`), `drivers/of/property.c` (`of_graph_*`), `sound/soc/amd/acp/amd-acpi-mach.c`, `sound/soc/intel/common/soc-acpi-intel-adl-match.c`, `-glk-match.c`, `-bxt-match.c` | built: see "As built" below |
| amdgpu BOCO | `drivers/gpu/drm/amd/amdgpu/atom.c`, `atom.h`, `amdgpu_device.c` (`amdgpu_device_supports_boco`, `amdgpu_device_need_post`, `amdgpu_device_suspend`/`_resume`, `amdgpu_device_ip_resume`), `amdgpu_drv.c` (`amdgpu_pmops_runtime_*`), `amdgpu_atpx_handler.c`, `amdgpu_psp.c`, `psp_v13_0.c` | built as far as the driver goes: see "As built" below |

From the survey's per-machine gaps and class entries:

| Item | Machine | Linux 7.3.7 | State |
|---|---|---|---|
| SP5100 TCO watchdog | Framework 16 | `drivers/watchdog/sp5100_tco.c`, `sp5100_tco.h` | built: see "As built" |
| Intel TCO watchdog | MSI, Acer, Asus | `drivers/watchdog/iTCO_wdt.c`, the i801's TCO cell (`drivers/i2c/busses/i2c-i801.c`) | built: versions 2 (QEMU), 4 (P2SB), 5 (the Broxton PMC: Acer, Asus), 6 (MSI); and WDAT |
| PIIX4-compatible SMBus | Framework 16 | `drivers/i2c/busses/i2c-piix4.c` | built: see "As built" |
| Intel PMC residency counters | MSI | `drivers/platform/x86/intel/pmc/core.c`, `adl.c` and every generation's file | built: [survey-drivers.md](survey-drivers.md), "Intel PMC core" (left: the PMT telemetry views) |
| AMD PMF | Framework 16 | `drivers/platform/x86/amd/pmf/` | built: [survey-drivers.md](survey-drivers.md), "AMD PMF" (left: Smart PC, which needs the PSP's TEE) |
| AMD sensor fusion hub | Framework 16, if its sensors are behind it | `drivers/hid/amd-sfh-hid/` | built: [survey-drivers.md](survey-drivers.md), "AMD sensor fusion hub" (left: the tablet mode switch device, the PMF Smart PC export) |
| SteelSeries per-key keyboard light | MSI | `drivers/hid/hid-steelseries.c`, `hid-steelseries-arctis.c` (Linux 7.3.7 has one now) | built: the MSI RGB keyboard and light bar (Linux's DMI table only), the Arctis headsets' battery, the SRW-S1 wheel ([driver-framework-usb-class-drivers.md](driver-framework-usb-class-drivers.md), "SteelSeries") |
| brcmfmac Wi-Fi over SDIO, Bluetooth over the UART | Pi 5 | `drivers/net/wireless/broadcom/brcm80211/brcmfmac/`, `drivers/bluetooth/hci_bcm.c` | partial: SDIO in the MMC core (CMD5/52/53, CIS, function interrupts) with the BCM2712's SDIO slot, WL_ON and brcmstb-gpio; brcmfmac's chip, bus, firmware files, BCDC, fwil, fweh, the preinit commands, escan, the station (connect, keys, power save, the CYW external SAE, the data path) with the wireless layer's FullMAC connect, checked against Linux's values and a modelled CYW43455 ([wireless-brcmfmac.md](wireless-brcmfmac.md)); SDIO functions as device nodes with `sdio:` rules, so brcmfmac loads only for its cards; hci_bcm with btbcm over the bcm7271 UART (the setup, patchram and speed changes against a modelled BCM4345C0, [bluetooth.md](bluetooth.md)); transmit glom left |
| VC4 display, V3D | Pi 5 | `drivers/gpu/drm/vc4/`, `drivers/gpu/drm/v3d/` | partial: the vc4 KMS driver on the BCM2712 (the HVS's lists, both HDMI ports, EDID and SCDC over brcmstb-i2c, the firmware hand-over), checked against Linux's compiled functions ([vc4.md](vc4.md)); CEC, YUV formats, untested on the board; V3D left |
| DWC2 | Pi 4, Pi 5's USB-C port, other SoCs | `drivers/usb/dwc2/` (`core.c`, `params.c`, `hcd.c`, `hcd_intr.c`, `hcd_queue.c`, `platform.c`) | built, host mode: "DWC2" in "As built" (left: FIFO (slave) mode, descriptor DMA, partial power down and hibernation, device and OTG modes) |
| EHCI | QEMU, older machines | `drivers/usb/host/ehci-hcd.c`, `ehci-q.c`, `ehci-sched.c`, `ehci-hub.c`, `ehci-pci.c`, `pci-quirks.c` | built: "The USB core and EHCI" in "As built" (isochronous, Clear-TT-Buffer, runtime power, system sleep and ehci-pci's quirks included) |
| virtio-mmio, console, balloon, sound, fs/9p, iommu | QEMU | `drivers/virtio/virtio_mmio.c`, `virtio_balloon.c`, `drivers/char/virtio_console.c`, `sound/virtio/`, `fs/fuse/virtio_fs.c`, `drivers/iommu/virtio-iommu.c` | all built ("virtio-balloon", "virtio-mmio", "virtio-console", "virtio-sound", "virtio-9p", "virtio-fs" and "virtio-iommu" in "As built") |
| Intel I225/I226 Ethernet | common | `drivers/net/ethernet/intel/igc/` | built: every device of `igc_pci_tbl`, MSI-X/MSI/line, EEE, LEDs, suspend, runtime power, PCI error recovery, a reset health reporter; replayed against Linux's own hardware layer ([network-drivers.md](network-drivers.md), "Intel I225 and I226"); PTP/TSN not built, real-card checks left |
| Qualcomm Wi-Fi beyond ath10k | common | `drivers/net/wireless/ath/ath11k/`, `ath12k/`, `drivers/bus/mhi/`, `net/qrtr/`, `drivers/soc/qcom/qmi_*.c` | partial: ath11k (QCA6390, WCN6855, QCA2066, QCA6698AQ, QCN9074) over MHI, QRTR and QMI through the firmware start, HAL, copy engines, HTC, HTT's version, WMI to the unified ready event, the data path's set-up (dp_alloc, REO, pdev rings and buffers, HTT set-up messages), the station's and the connection's WMI commands and events, hw.c's RX descriptor accessors, the data path at run time's TCL enqueue and completions, REO destination processing with the native Wi-Fi undecap, the peer list from HTT and the REO queues per TID, and a registered adapter that scans (mac.c's start, station vdev, hw_scan and its events, reg.c's channel lists applied, the SMBIOS country), layouts and tables generated from Linux's headers and checked against Linux's own hal.c, hw.c, wmi.c, dp.c, dp_rx.c and dp_tx.c (wireless-ath11k.md); the REO command, status and exception rings, the monitor status reap, connecting (sta_state, keys), the HT/VHT/HE capability elements, multiple MSI vectors, recovery, suspend and ath12k left |
| USB Ethernet | common | `drivers/net/usb/cdc_ether.c`, `cdc_ncm.c`, `r8152.c`, `ax88179_178a.c` | usbnet, cdc_ether, rndis_host, cdc_ncm, ax88179_178a and r8152 (RTL8152 to RTL8159, firmware, the configuration choice) built ([driver-framework-usb-class-drivers.md](driver-framework-usb-class-drivers.md), "USB Ethernet"); real-adapter checks left |
| USB audio class 2 | common | `sound/usb/` | UAC1, UAC2 and UAC3 (BADD too) built: formats, clocks, rates, explicit and implicit feedback, the mixer's volume and gain, quirks ([driver-framework-usb-class-drivers.md](driver-framework-usb-class-drivers.md), "USB audio class 2 and 3"); untested on a real UAC2 device |
| DisplayPort alternate mode, MST | where firmware does not | `drivers/usb/typec/altmodes/displayport.c`, `drivers/gpu/drm/display/drm_dp_mst_topology.c` | built: the alternate mode bus, the DP alternate mode driver, UCSI's alternate modes, Intel's Type-C ports, AMD DCN 3.1's USB-C paths ([usb-typec-displayport.md](usb-typec-displayport.md)); MST sideband messages, topology, payloads and Intel's stream steps ([displayport-mst.md](displayport-mst.md)); MST and Type-C in the modeset, AMD MST and real-hub checks left |
| RTC alarms, ACPI time and alarm device | all | `drivers/rtc/rtc-cmos.c`, `drivers/acpi/acpi_tad.c` | built: see "As built" |
| Firmware update | all | `drivers/firmware/efi/capsule-loader.c` | built: the kernel's side (firmware-variables.md, "Capsules and the ESRT") |

Of the second table, the two watchdogs, the clocks' alarms, the PIIX4
SMBus and the kernel's side of capsule updates are built ("Watchdogs",
"Clocks and alarms" and "The PIIX4 SMBus" in "As built" below; capsules
in [firmware-variables.md](firmware-variables.md), "Capsules and the
ESRT"), and since then Intel's PMC core, AMD's PMF and sensor fusion
hub, SteelSeries, the virtio devices, EHCI, USB Ethernet, USB audio
class 2 and 3 and igc (each in "As built" below), and DisplayPort
alternate mode and MST up to the modeset
([usb-typec-displayport.md](usb-typec-displayport.md),
[displayport-mst.md](displayport-mst.md)). The rest of its rows are
left, each a driver of its own: the Pi 5's brcmfmac (started:
[wireless-brcmfmac.md](wireless-brcmfmac.md)) and V3D (VC4's display:
[vc4.md](vc4.md)),
and ath11k and ath12k. For
DisplayPort alternate mode and MST, the modeset's use of them (MST
connectors, the TC link references at DDI enable, Intel's out-of-band
hotplug) and AMD's MST streams are left.

### As built: the remaining items

**UAS, with xHCI streams.** Linux 7.3.7's `uas.c`, `uas-detect.h`,
`unusual_uas.h`, `usb_usual.h` and `usb.c`'s `usb_stor_adjust_quirks`,
and xHCI's `xhci_alloc_streams`, `xhci_alloc_stream_info`,
`xhci_calculate_streams_entries` and the stream doorbells and Set TR
Dequeue fields, read before and compared after:

- xHCI (`Drivers.Xhci`, `Drivers.XhciStreams`): bulk streams on open
  endpoints (`UsbAllocateStreams`/`UsbFreeStreams`: stream 0 added,
  each endpoint's companion cutting the count, the context array a
  power of two capped at MaxPSASize, one Configure Endpoint for all the
  endpoints with their drop and add flags, unused entries zero), the
  stream context array refreshed with each ring's resume pointer when
  an endpoint is programmed again, `can_do_streams` (MaxPSASize of 4
  entries at least, none on xhci-pci.c's XHCI_BROKEN_STREAMS
  controllers: Fresco Logic 1000/1009, Etron 7023/7052, VIA 3432,
  ASMedia 1042), and asynchronous queued bulk transfers
  (`UsbQueueBulkTransfer`, `UsbWaitQueuedTransfer`,
  `UsbCancelQueuedTransfer`: up to 16 a device, each on its stream's
  ring with DB_VALUE's stream, completed from the event ring; a halted
  stream reset and moved past, a cancelled one stopped and moved past,
  the endpoint's other streams rung again). Stream sets are freed with
  the endpoints (interface disabled, device reset, device gone).
- The `uas` driver (`Drivers.UasProtocol`, `Drivers.UasTransport`, in
  the usb-storage module): uas_usb_ids (the 24 `unusual_uas.h` entries
  with their release ranges, then 08/06/50 and 08/06/62), the UAS
  setting and its pipes by Pipe Usage descriptors over every alternate
  setting, `uas_use_uas_driver` (the ASMedia bMaxPower, speed, ASMT135
  string and 32-stream rules, Seagate's NO_ATA_1X, the HIKSEMI MD202,
  `usb-storage.quirks=` with every letter of `usb_stor_adjust_quirks`,
  no streams on SuperSpeed), and usb-storage declining an interface uas
  takes. Commands as `uas_submit_urbs` sends them (status, data on the
  command's stream, then the COMMAND IU with the simple task attribute
  and `int_to_scsilun`'s LUN); without streams the data waits for
  READ READY or WRITE READY; the SENSE IU brings status and sense data
  (`uas_sense`'s length rules), a RESPONSE IU's code is
  `uas_evaluate_response_iu`'s host byte, a bad status takes the data
  off; NO_ATA_1X answers ATA(12)/(16) with `usb_stor_sense_invalidCDB`
  unsent. Recovery is uas's host reset alone (the device reset, its
  setting and streams set up again: `uas_post_reset`); Linux sends no
  task management function (its abort handler always fails), so none is
  sent. `uas_sdev_configure`'s settings that this disk's commands meet:
  MAX_SECTORS_64/240, NO_READ_CAPACITY_16 (and FFFFFFFFh as no medium),
  FIX_CAPACITY and CAPACITY_HEURISTICS, NO_WP_DETECT and ALWAYS_SYNC
  (no MODE SENSE), `read_before_ms` (block 0 read before MODE SENSE);
  the disk sends no FUA, WRITE SAME, REPORT LUNS, REPORT SUPPORTED
  OPERATION CODES or caching page, so those flags change nothing. The
  SCSI class's transport name is `uas`. A resume from suspend to RAM
  sets the setting and streams up again (`uas_reset_resume`); a
  driver stop frees the streams and goes back to setting 0; before a
  restart every UAS disk is put back in setting 0 and reset
  (`uas_shutdown`, through the new `Io.RestartRoutines`). uas has no
  `supports_autosuspend`, as in Linux.
- Differences: the block class sends one request at a time, so a UAS
  disk has one command in flight (tag 1, stream 1) though its queue
  depth (`can_queue`, 16 on QEMU's usb-uas, 32 at high speed less 2) is
  worked out and logged as Linux's; data goes through a 64 KiB bounce
  buffer of the controller's (no scatter-gather lists); a data
  transfer that fails (DID_ERROR, which Linux's midlayer sends again as
  it is) goes to the host reset at once, as a timeout does.
- Tests: `make usb-descriptor-test` (112 checks of streams and UAS
  against Linux's values: MaxPSASize, the allocations, MaxPStreams/LSA,
  stream context entries, DB_VALUE, Set TR Dequeue's fields, a
  Bulk-Only plus UAS bridge's descriptors, every `uas_use_uas_driver`
  rule, the table, the quirk letters, the IU layouts, sense lengths,
  response codes, the disk settings); `make uas-qemu-test` (QEMU's
  usb-uas on a SuperSpeed port with streams and on a USB 2 controller
  without, the file system read and write tests on both and the images
  checked on the host, a Bulk-Only stick left to usb-storage, a
  rebind, an unplug, the restart's reset).

**Accelerometers.** Linux 7.3.7's `bmc150-accel-core.c`,
`bmc150-accel-i2c.c`, `kxcjk-1013.c`, `mxc4005.c`,
`industrialio-acpi.c` and acer-wmi's accelerometer, read before and
compared after:

- `i2c-accelerometers` (`Drivers.I2cAccelerometers`,
  `Drivers.AccelerometerChips`): the 24 ACPI IDs of the three match
  tables on I2C nodes; each chip's `chip_init` as Linux writes it
  (bmc150: soft reset, chip ID against its five chips, normal mode, 125
  Hz, +-4 g, slope, latched interrupts; kxcjk-1013 with its five
  chipset register sets: standby, 12-bit, +-4 g, data rate kept,
  interrupt polarity, operation, KIOX010A's laptop-mode `_DSM`; mxc4005:
  reset, both masks), the axes as `read_raw` gives them, the scale
  tables, sampling rates, IIO names, Linux's mount matrix sources and
  labels; BOSC0200 and DUAL250E pairs with the base's chip from the
  second I2cSerialBus (`ROMK`, `accel-base`) and DUAL250E's angle
  `_DSM` (270 then 90 degrees, at the start and a second after resume;
  new `CheckDeviceFunctions` and `EvaluateDeviceFunctionWithBuffer` in
  `Firmware.AcpiDeviceFunctions`, `acpi_check_dsm` and a buffer
  argument); suspend and resume as the system sleep callbacks. The
  display server's auto-rotation takes any sensor with `accel_x` (as
  iio-sensor-proxy does), not only `accel_3d`.
- acer-wmi's BST0001 (`Drivers.AcerWmi`): `_INI`, `RDVL` on event 5.
- Differences: no IIO buffers, triggers or motion events (the axes are
  read every 100 ms; Linux reads them when asked, and iio-sensor-proxy
  polls without a trigger); bmc150's temperature channel is not
  registered (the sensor class has no offsets); runtime autosuspend
  (2 s in Linux) is not used, the chips stay on between reads;
  BST0001's scale is assumed (Linux reports input events without one).
- Tests: `make laptop-platform-test` (93 checks against register
  models: the ID tables, every `chip_init`'s writes in order, an
  unknown bmc150 chip ID refused, axis decoding at 8, 10, 12, 14 bits
  in either byte order, scales, rates, names, suspend and resume).
  QEMU has none of these chips; on a machine with one the log line
  `[accel] <path> (<HID>): <name>, chip id 0x.., scale ..., mount
  matrix from ...` and the auto-rotation's "the display's
  accelerometer" line are the check.

**The MSI EC and MSI WMI.** Linux 7.3.7's `msi-ec.c`, `msi-ec.h` and
`msi-wmi.c`, read before and compared after:

- `msi-ec` (`Drivers.MsiEc`, `Drivers.MsiEcConfigurations`, a module
  of its own loaded in every boot pass, as Linux's by DMI): on an
  SMBIOS system vendor containing "MICRO-STAR INT" or "Micro-Star
  International" the EC's firmware version (A0h, 12 bytes) is looked up
  in all 15 of msi-ec.c's configurations (CONF0 to CONF14, the 31
  allowed versions, every field: charge control, webcam, Fn/Win swap,
  cooler boost, shift and fan modes, super battery, the processor's
  and graphics' temperatures and fans, mute LEDs, keyboard backlight,
  FF01h where Linux has MSI_EC_ADDR_UNKNOWN or _UNSUPP). Linux 7.3.7
  uses only the charge control from them, so that is what is driven:
  `charge_control_start_threshold` and `charge_control_end_threshold`
  on every battery (a power supply extension, the battery hook's
  equivalent), shown and stored as `charge_control_threshold_show` and
  `_store` do (out of range shows the top, the u8 sum must land in
  range). A version not in the table is refused with Linux's two
  messages. The GE76 12UE's EC version is not among Linux's 31 (none
  of 17K4), so there it says "Firmware version is not supported", as
  Linux does.
- `msi-wmi` (`Drivers.MsiWmi`, `Drivers.MsiWmiKeys`): the MSI or MSI
  Wind event GUID's events as keys by `msi_wmi_keymap` (all 19
  entries), integers and buffers as `msi_wmi_notify` takes them, the
  50 ms filter on the MSI GUID; its BIOS block's backlight is Linux's
  only when ACPI video's backlight type is vendor, which it never is
  here (as in acer-wmi), so the brightness keys are left to ACPI video
  as Linux leaves them then.
- Tests: `make laptop-platform-test` (the table against msi-ec.c: all
  31 versions to their configurations, every configuration's charge
  control, shift and fan mode addresses, cooler boost, keyboard
  backlight state fields, CONF0 whole, the lookup's three answers, the
  thresholds' arithmetic at its edges); `make acpi-power-test`
  (msi-wmi's keymap, event codes, press filter, backlight levels).
  Neither EC nor WMI device exists in QEMU; on the GE76 the log line
  `[msi-ec] Firmware version is not supported: '...'` (or, on a
  listed model, `[msi-ec] firmware ...: configuration N`) is the check.

**HDMI and DisplayPort audio on AMD's DCNs.** Linux 7.3.7's
`dce_audio.c`, `dce_aux.c`, `dce_i2c_hw.c`, `dcn10_stream_encoder.c`
(`get_audio_clock_info` and its three tables), `dcn30_dio_stream_encoder.c`,
`dcn30_afmt.c`, `dcn31_afmt.c`, `hw_ddc.c`, `hw_gpio.c`,
`gpio_service.c`, `hw_translate_dcn30.c`, `bios_parser2.c`,
`link_factory.c` (`translate_encoder_to_transmitter`),
`dce110_hwseq.c` (`build_audio_output`), `link_hwss_dio.c`, the
dcn30/302/303/314/32/321/401 resource pools and the dcn30/32/401 clock
managers, read before and compared after:

- Every DCN the driver knows (3.0.0, 3.0.2, 3.0.3, 3.1.4, 3.2.0, 3.2.1,
  4.0.1) has its AUX engines, azalia endpoints, audio DTOs, DIGs,
  AFMTs, HPD pins, HDMI encoder registers and DDC lines from the
  generated register units (`AmdGpu.DisplayIoRegisters`), with the
  pools' counts (`num_ddc`, `num_audio`), I2C speeds (100 kHz; DCN 4.1
  95; HDCP 5 on DCN 3.0.2 and 3.0.3), DCN 3.1.4's I2C and AFMT memory
  power, DCN 4.1's DIG_BE_CLK_CNTL and DDC clock enable, the two-bit
  DTO select of DCN 3.0 and 4.1, and the DisplayPort reference clock
  each clock manager starts from (the boot snapshot on DCN 3.2 and 4.0.1).
- HDMI ports (`AmdGpu.AudioPorts`): the DIG back end's transmitter is
  matched to the video BIOS's display path (object table v1.4 or v1.5,
  `AmdGpu.DisplayObjects`), its I2C record's pin found in the GPIO pin
  table and its data register matched to a line's `DC_GPIO_DDCn_A`
  (offset_to_id); the EDID comes over DC's hardware I2C engine
  (`AmdGpu.DdcEngine`: the pad opened for hardware with its GPIO state
  kept and the I2C mode set, the arbiter, the 144-byte buffer,
  transactions, the timeouts, the release with the stuck-arbiter
  workaround, the pad put back) at 100 kHz, five tries, the segment
  pointer past block 1. Enable adds the HDMI stream encoder's part:
  the audio InfoFrame on line 2 and AVMUTE off (Linux writes these
  with the mode; the mode here is the firmware's, so they are written
  when audio starts), the AFMT's audio clock, `afmt3_setup_hdmi_audio`'s
  60958 channel status, the audio delay, the ACR sent automatically
  with N and CTS for 32, 44.1 and 48 kHz from `get_audio_clock_info`
  (by HDMI_CONTROL's deep colour depth), DTO0 from the timing
  generator; disable is `enc1_se_hdmi_audio_disable`.
- Differences kept: a YCbCr 4:2:0 mode's halved ACR clock is not made
  (the encoding is not known from the firmware's mode); the DP
  reference clock's spread spectrum adjustment needs the VBIOS's table
  and is not made; Linux leaves the DDC open when the engine's setup
  fails, here the pad is put back.
- Tests: `make display-audio-test` (41: the HDMI enable and disable
  sequences on DCN 3.1.4 and 3.0, 480p's rate limit, the ACR tables'
  entries and the "other" rule); `make amdgpu-logic-test` (1110: every
  DCN's I2C, GPIO pad, HDMI and AFMT fields against the engine's,
  registers against Linux's headers, an EDID read through a model of
  the engine with the arbiter held by the DMCU and the line's hardware,
  DCN 3.1.4's light sleep and DCN 4.1's clock enable, synthetic VBIOS
  object tables v1.4 and v1.5 with HPD and I2C records and the pin
  table). QEMU has no AMD display; on a laptop or desktop the log line
  `display audio: N port(s), HDMI pipe P on DIG D DDCn (ELD, F formats)`
  and sound from an HDMI monitor are the check.

**Descriptions from firmware.** Linux 7.3.7's `drivers/acpi/property.c`
(`acpi_nondev_subnode_extract`, `acpi_add_nondev_subnodes`,
`is_acpi_graph_node`, `acpi_graph_get_next_endpoint`,
`acpi_fwnode_graph_parse_endpoint`, `acpi_graph_get_remote_endpoint`,
`acpi_get_ref_args`, `acpi_parse_string_ref`), `drivers/base/property.c`
(`fwnode_graph_*`), `drivers/of/property.c` (`of_graph_get_next_port`,
`of_graph_get_next_endpoint`, `of_graph_parse_endpoint`,
`of_graph_get_port_parent`, `of_graph_get_port_by_id`),
`sound/soc/soc-acpi.c` (`snd_soc_acpi_find_machine`,
`snd_soc_acpi_codec_list`), `amd-acpi-mach.c`, `acp-pci.c`,
`acp-legacy-common.c` (`acp_machine_select`), the Intel bxt, glk and adl
match tables and `sof/intel/pci-apl.c`, `pci-tgl.c`, read before and
compared after:

- `Firmware.AcpiDataNodes`: a device's `_DSD` data nodes (UUID
  dbb8e3e6-...), links to named packages (relative to the device holding
  the object, no upward search) or embedded ones (no scope: a path below
  them is skipped), a node kept only with properties or kept children;
  ports and endpoints as `is_acpi_graph_node` takes them, numbers from
  `reg` or `port`/`endpoint`, `remote-endpoint` as a path string to the
  remote endpoint or a device reference with its port's and endpoint's
  numbers (exactly two, else no remote); the remote device's data nodes
  read when a reference reaches it.
- `Firmware.DeviceTreeGraph`: `of_graph_*`, names compared up to the
  `@`; fw_devlink's `remote-endpoint` supplier now goes above
  `in-ports` and `out-ports` too (`Firmware.DeviceTreeSuppliers` used
  only `ports`).
- `Io.FirmwareGraph` (KPI: `GetFirmwareGraphEndpoint`,
  `FirmwareGraphRemoteDevice`, as `fwnode_graph_get_remote_node`): a
  node's endpoints from either firmware with the remote's device node;
  ACPI and device tree nodes show them as `graph.endpointN` properties.
- `Drivers.SoundMachines` and `Drivers.SoundMachineNodes` (library
  `sound-machines`): the tables with each entry's id, comp_ids,
  drv_name, fw_filename, sof_tplg_filename and quirk codecs, chosen by
  the ACP's revision (01h, 6Fh, 63h, 70h to 72h) and Intel's PCI ids
  (5A98h, 3198h, Alder Lake's six); the first match as
  `snd_soc_acpi_find_machine` with `apl_quirk`'s DMI check. The match
  is a `composite:sound-machine` node (the controller, the codec, each
  quirk codec as an amplifier; `machine.driver`, `.table`, `.firmware`,
  `.topology`), registered by the HD Audio controller after it starts
  and by the ACP driver for the revisions other than 6.3 (acp-pci.c's
  machines; ACP 6.3's own machine is pci-ps.c's, the `pdm-dma`
  sub-node). Log: `[sound] machine DRIVER (ID, TABLE)`.
- Differences kept: `acpi_graph_ignore_port` (Dell machines with
  Intel's VSC only) is not made; `acpi_dev_present` also counts devices
  that are functional but not present, here only present ones; which of
  Linux's ACP drivers takes the function (`snd_amd_acp_find_config`) is
  not decided here; the I2S/TDM machine and codec drivers themselves
  (ASoC) are not built, so a sound machine composite describes the
  board and waits for a driver; the SoundWire tables (`alt_machines`)
  are not I2S machines and are not read.
- Tests: `make firmware-description-test` (66: data nodes by path and
  embedded, a dropped node, a skipped path, ports by name and reg or by
  property, both kinds of `remote-endpoint`, a reference with one
  argument, a device with no `_DSD`; each table's selection and size and
  matches with and without their quirk codecs, comp_ids, the Apollo
  Lake RVP1A quirk); `make device-tree-test` (21 new: endpoints below
  `ports` past a `portal`, numbers with and without `reg`, port parents
  above `ports` and `in-ports`, port by id). QEMU has no `_DSD` graph
  and no I2S codec: on a laptop with one, `devices show` on its codec
  or camera lists `graph.endpointN`, and a laptop whose DSP drives I2S
  codecs shows its sound machine composite.

**amdgpu BOCO.** Linux 7.3.7's `atom.c` and `atom.h` (MIT, its notice
in the unit), `amdgpu_device.c` (`amdgpu_device_asic_init`,
`amdgpu_device_need_post`, `amdgpu_device_supports_boco`,
`amdgpu_device_detect_runtime_pm_mode`), `amdgpu_atomfirmware.c`
(`amdgpu_atomfirmware_asic_init`, `amdgpu_atomfirmware_allocate_fb_
scratch`), `amdgpu_atombios.c` (`amdgpu_atom_asic_init`, the `cail_*`
callbacks), `amdgpu_psp.c` and `psp_v13_0.c`
(`psp_v13_0_wait_for_bootloader`), `amdgpu_drv.c`
(`amdgpu_pmops_runtime_idle`, `_suspend`, `_resume`,
`amdgpu_runtime_idle_check_display`), `amdgpu_kms.c`'s 5000 ms
autosuspend, read before and compared after:
`AmdGpu.AtomInterpreter` runs AtomBIOS command tables as `atom.c` does
(all 126 opcodes: the eight argument kinds with their alignments, the
destination's saved bits, `IIO` programs, the workspace, parameter
space and frame shift, the data block, frame buffer and register block
bases, `SWITCH`, the 1 s `JUMP` loop limit, `CALL_TABLE` depth, the
debug and post-card opcodes as messages), every read bounds-checked
against the image (a bad table aborts, as `atom.c`'s `abort` does).
`AmdGpu.AsicInit` posts a card: on GC 11 and later the PSP's
bootloader awaited (`C2PMSG_35` bit 31, 10 tries) and ASIC_Init 2.1
run with `asic_init_ps_allocation_v2_1` (the boot clocks from
`firmware_info` in 24 bits, `fb_reset`'s memory flag 0, 18 dwords);
before GC 11 the older 16-dword form (neither clock 0); the scratch the
tables use sized as `allocate_fb_scratch` sizes it (v2.1's driver part,
not for the SR-IOV reservation; else 20 KiB); PLL and MC accesses go
nowhere, as `cail_pll_*` and `cail_mc_*`. Stage 4 posts a discrete card
the firmware left unposted (`BIOS_SCRATCH_7` bit 9) before it starts the
PSP, and goes on only if the post took. `AmdGpu.RuntimePowerMode`
chooses the mode as `amdgpu_device_detect_runtime_pm_mode` does with
`amdgpu.runpm` (-1 and -2: ATPX's PX, else BOCO when the root port has
`_PR3`, else BACO; 1 and 2: BACO; 0: none; integrated GPUs none).
BOCO is used when the driver can bring the GPU back as Linux would:
the bring-up stopped at stage 0 or 1 (the default: no PSP ring, TMR or
SMU firmware in the GPU) and the GPU shows nothing (not the console's,
no lit pipe, no KMS device, the idle check's `num_crtc` and connector
test as far as the driver knows them); then 5000 ms autosuspend,
allowed, the PCI bus's D3 and, once every function below the root port
is down, the root port's `_PR3`; resume brings the function to D0 and,
with its registers mapped, posts the card again when
`amdgpu_device_need_post` says so. Not used, and logged: BOCO past
stage 1 (bringing the PSP, the SMU and the IP blocks back,
`amdgpu_device_ip_resume`, needs the stages 3, 5, 6 and 8 that are not
written), PX (ATPX's power control) and BACO (the SMU's BACO messages).
Differences found and kept: the GPU's HD Audio function (`hda_intel`'s
runtime power in Linux, with `quirk_gpu_hda`'s device link) has no
runtime power here, so while it is bound the root port stays up and
BOCO stops at the GPU function's D3hot; registers past the BAR, which
Linux reaches through the PCIe index pair, are dropped by the
interpreter's accesses as by the rest of the driver. Tests: `make
amdgpu-logic-test` (1155 checks, 45 new: the opcodes over a synthetic
image, argument kinds, `IIO`, shifts, calls, the loop limit, bounds
aborts, both ASIC init parameter forms, the scratch sizes). QEMU has
no AMD GPU: on the Framework 16, boot with `amdgpu.stage=4` and the
log says `ASIC init through the video BIOS: ...` with the result when
the firmware left the RX 7700S unposted; at the default stage the log
says `runtime pm: using BOCO (the root port's _PR3), powered off after
5000 ms idle`, and `devices show` on the GPU then shows
`power.runtime` suspended.

**Watchdogs.** Linux 7.3.7's `iTCO_wdt.c`, `lpc_ich.c`
(`lpc_ich_init_wdt`, `lpc_ich_enable_acpi_space`, the ICH9 family's
`lpc_chipset_info`), `i2c-i801.c` (`i801_add_tco`, `i801_add_tco_cnl`,
the `FEATURE_TCO_SPT` and `_CNL` ids) and `sp5100_tco.c` and `.h`,
read before and compared after (the register offsets and bits, the
tick conversion, the NO_REBOOT bit per version and the read-back
checks, the probe's status clears and `WDOG_HW_RUNNING`, the 30 and 60
s heartbeats, the four SP5100 layouts, `sp5100_tco_setupdevice` and
`_mmio` with their base and alternative addresses): see
diagnostics.md, "Hardware watchdogs". The cells are function sub-nodes
with node properties as Linux's platform data; the LPC bridge stays
the ISA bridge driver's (the ACPI devices below it) and gets an
`isa-bridge.lpc-ich` sub-function; the FCH SMBus function's driver,
i2c-piix4 (below), makes the SP5100's sub-function. `Io.Watchdog` now gives a watchdog
registered after its policy ran (a demand module) the policy then.
Then `acpi_watchdog.c`, `wdat_wdt.c`, `p2sb.c` and `intel_pmc_bxt.c`
(read before, compared after: the WDAT header and entry offsets, its
refusals, the actions' arithmetic, P2SBC's hide bit and the Goldmont
place, SBREG_SMBCTRL, the PMC's GCR and TCO offsets and
PMC_CFG_NO_REBOOT_EN): the WDAT watchdog (`wdat-wdt`), the P2SB library
for Sunrise Point's TCO, the Broxton PMC's TCO cell; the Intel cells
are not made while the firmware has a WDAT table, as in Linux. Kept
different: the WDAT watchdog has no node and no sleep stop; the PMC's
SCU IPC, P-unit and telemetry cells are not built. Tests: `make
tco-watchdog-qemu-test` (15 checks, with a WDAT table on the second
boot), `make acpi-table-test` (the WDAT parser).
On the MSI, the log says `[wdat] ACPI watchdog: ...` if its firmware
has a WDAT table, else `[watchdog] Found a Intel PCH TCO device
(Version=6, TCOBASE=0x...)`; on the Acer and Asus (Gemini Lake, Apollo
Lake) `[intel-pmc-bxt] TCO watchdog at ports 0x...` and `Found a Apollo
Lake SoC TCO device (Version=5, ...)` (or the WDAT line); on the Framework 16 `[watchdog] Using
0xFEB00000 for watchdog MMIO address (SB800 TCO timer)`; boot with
`watchdog=30` to arm either and see `armed for 30 s`.

**Clocks and alarms.** Linux 7.3.7's `rtc-cmos.c` (`cmos_wake_setup`'s
FADT registers, `cmos_validate_alarm`, `cmos_set_alarm_callback`),
`arch/x86/kernel/acpi/boot.c`'s `ACPI_FADT_NO_CMOS_RTC` and
`acpi_tad.c`, read before and compared after (the capability bits, the
`_GRT`/`_SRT` buffer and its checks, `_STV` on both timers with the AC
one turned off again when the DC one fails, `_GWS`/`_CWS`, the remove
path): the CMOS alarm reaches a month or a year where the FADT names
day and month alarm registers, the FADT's century register is used,
and `acpi-tad` is the clock with the wake alarm where there is no CMOS
clock (or with `wake_alarm=tad`), the wall clock set from it and
written back to it (clock-power-processors.md, "The time and alarm
device"). Kept different: the sysfs attributes and the separate RTC
class device are not built (one wake alarm, the kernel's); the HPET
alarm emulation is not needed (the kernel's alarm is the clock's own).
Test: `make time-alarm-qemu-test` (16 checks).

**The PIIX4 SMBus.** Linux 7.3.7's `i2c-piix4.c` and `i2c-piix4.h`,
read before and compared after (the PCI ids, `piix4_setup`,
`piix4_setup_sb800` and `_smba` with each FCH revision's SMB_EN
location and port selection register, the auxiliary hosts and ASF, the
transaction's timing and status bits, the SB800 semaphore, the IMC
mailbox, the companions by hardware port): `Drivers.Piix4Smbus`
(module `i2c-piix4`) drives every host in its table, one I2C bus per
port, and replaces the earlier `amd-fch-smbus` as the FCH SMBus
function's driver, making the SP5100's sub-function; `Drivers.AmdFchPm`
(library `amd-fch-pm`) is the CD6h/FED80300h turn i2c-piix4 and
sp5100-tco share, as Linux's muxed regions; `Io.AcpiNamespace`'s
`AcpiRegionConflicts` is `acpi_check_region` (operation regions
overlapping the host's ports, `acpi_enforce_resources=strict` by
default). Kept different: no `force`/`force_addr`, no SPD EEPROM
instantiation (as for the i801). The transactions and the SB800's
choices are `Drivers.Piix4SmbusHost`, pure: `make i2c-driver-replay-test`
runs them on a modelled host and FCH (each protocol, the status bits'
errors, the 500 polls, a status that will not clear, the port selected
and put back, the semaphore and its 500 tries, the IMC told and given
up on, the SMB_EN locations and decoding, the selection registers, the
port counts and companions; 157 checks with the rest). QEMU's PIIX4 is
on its pc machine, which has no ECAM (MCFG), and PCI here is ECAM only,
so there is no QEMU test. On the Framework 16 the log says
`SMBus Host Controller at 0xb00, revision 0` and `Using register 0x02
for SMBus port selection`, then two adapters (port 0 and 2) and the
auxiliary one (port 1), unless an operation region claims the ports
(`Resource conflict; ACPI support missing from driver?`).

**virtio-balloon.** Linux 7.3.7's `virtio_balloon.c`,
`uapi/linux/virtio_balloon.h` and `mm/balloon.c`, read before and
compared after: `Drivers.VirtioBalloon` (module `virtio-balloon`,
`pci:v1AF4d1045` and the transitional `d1002`) with MUST_TELL_HOST,
STATS_VQ and DEFLATE_ON_OOM: inflate and deflate requests of at most
256 frame numbers, the host's acknowledgement waited for, deflating
told before the pages are freed, `actual` written after each step
(towards_target and update_balloon_size_func's loop), "Out of puff!"
and 200 ms when the allocator has no page; the stats queue primed
with one buffer and given a fresh one each time the host takes it
(free, total and available memory and disk caches, as Linux reports
without VM event counters); 256 pages given back each time memory runs
out, before a process is ended (`RegisterOutOfMemoryNotifier`, new in
`Memory.Pressure`, Linux's `register_oom_notifier`); every page given
back at suspend to RAM and at removal. FREE_PAGE_HINT, PAGE_REPORTING
and PAGE_POISON are not accepted (the allocator reports no free
blocks and poisons no pages). Test: `make virtio-balloon-qemu-test`
(QEMU's monitor: `balloon 600` on a 1 GiB guest reaches actual 600,
`balloon 1024` gives everything back, the statistics reach the host:
10 checks).

**virtio-mmio.** Linux 7.3.7's `drivers/virtio/virtio_mmio.c` and
`uapi/linux/virtio_mmio.h`, read before and compared after. The
transport lives in `Drivers.VirtioPci` beside PCI's (one `TVirtioDevice`
for both, `OpenVirtioNodeDevice` choosing by the node): versions 1
(legacy: `GUEST_PAGE_SIZE` 4096, the ring in one 8 KiB block with the
used ring on the next page, `QUEUE_ALIGN` and `QUEUE_PFN`, which must
fit 32 bits; no `FEATURES_OK`), 2 (split addresses, `QUEUE_READY`;
`VIRTIO_F_VERSION_1` required, "New virtio-mmio devices (version >= 2)
must provide VIRTIO_F_VERSION_1 feature!") and 3 (the reset waited for
in 1 ms steps); features written high half first; a queue already in
use or with `QUEUE_NUM_MAX` 0 refused; 32-bit `QUEUE_NOTIFY`; the
interrupt status read and acknowledged in the handler, the driver's
routine called for used buffers and configuration changes. The
transports (`Drivers.VirtioMmioBus`, built in) are found three ways, as
Linux: ACPI `LNRO0005`, device tree `virtio,mmio`, and the command line
`virtio_mmio.device=<size>@<base>:<irq>[:<id>]` (lib/cmdline.c's
memparse and the "@%lli:%u%n:%d%n" form, `Drivers.VirtioMmioCommandLine`;
up to 16, each a platform device `virtio-mmio.N` with its memory and
interrupt, logged "Registering device virtio-mmio.N at 0x...-0x..., IRQ
N."). Each transport checks the magic ("Wrong magic value 0x...!") and
version ("Version N not supported!"), declines quietly when its device
id is 0 (an empty slot), sets the node's `virtio-mmio.version`,
`device-id` and `vendor-id` and makes a sub-node `virtio-mmio.<kind>`
(net, block, console, rng, balloon, 9p, gpu, input, iommu, sound, fs,
typeN) that virtio-net, virtio-blk, virtio-rng, virtio-balloon and
virtio-console bind (`sub:virtio-mmio.*` rules; virtio-net's 10-byte
legacy header for a version 1 transport). `Kernel.Options` gained
`GetKernelOptionValueAt` for repeated options. Not taken: wakeup sources,
shared memory regions, `VIRTIO_F_NOTIFICATION_DATA`; virtio-gpu stays
PCI only. Found on the way: on microvm (a PIT without port 61h) the
interval timer's probe took a stuck counter for a working one and
measured the TSC at 0.8 MHz; `Hal.IntervalTimer` now also needs port
61h's output low while it counts. microvm's hardware-reduced ACPI had
no power off: `Io.AcpiHardware.WriteExtendedSleepControl` writes the
FADT's sleep control register (SLP_TYP in bits 2-4, SLP_EN, the wake
status cleared first: `acpi_hw_extended_sleep`). The boot log's device
list now includes sub-function nodes. Tests: `make virtio-devices-test`
(the command line parser against memparse's cases: 36 checks) and
`make virtio-mmio-qemu-test` (QEMU's microvm with OVMF's MICROVM.4m.fd:
ACPI with version 1, ACPI with version 2 (`force-legacy=false`), and
`acpi=off` with eight command line transports, four empty: two disks,
the network card with DHCP, the entropy source, interrupts, the
version, a restart of the entropy source's node: 40 checks).

**virtio-console.** Linux 7.3.7's `drivers/char/virtio_console.c` and
`uapi/linux/virtio_console.h`, read before and compared after:
`Drivers.VirtioConsole` (module `virtio-console`, `pci:v1AF4d1043`, the
transitional `d1003` and `sub:virtio-mmio.console`) asks for SIZE and
MULTIPORT, as Linux's feature table. Without multiport it is one console
port on queues 0 and 1, its size from the configuration when SIZE was
agreed. With it, max_nr_ports from the configuration (0 or above 0x8000
refused, "Invalidate max_nr_ports"), queues as `init_vqs` (port 0 on 0
and 1, control on 2 and 3, port N on 2N+2 and 2N+3), the control queue
filled with page buffers and DEVICE_READY 1 said; PORT_ADD (out of
bounds refused, a present id answered with PORT_READY 1 again),
PORT_REMOVE, CONSOLE_PORT, RESIZE, PORT_OPEN and PORT_NAME (once, kept as
the node's `portN.name`) handled as `handle_control_message`, packets
for absent ports dropped, control messages out one at a time. Ports are
`/dev/vport<D>p<N>`, a console port also `/dev/hvc<K>`; one open at a
time (EBUSY), PORT_OPEN 1 and 0 at open and close, unread data dropped
at close and while nobody has the port open, a console's vport refusing
opens; reads wait (alertably) and end with 0 when the host side closed;
writes of up to 32 KiB queued while the host is connected. Deviations:
at most 32 ports (QEMU's default is 31), four 32 KiB output buffers per
port instead of one allocation per write, the interrupt waking a thread
(deferred call) that does Linux's control work and in_intr; no kernel
log or login on hvcN yet. Test: `make virtio-console-qemu-test` (q35
with virtio-serial-pci, a named virtserialport and a virtconsole on
Unix sockets: the name, data both ways, a read ending when the host
closes, the console's output, a restart; microvm with
virtio-serial-device without multiport: the console's output: 18
checks).

**virtio-9p.** Linux 7.3.7's `net/9p/client.c`, `protocol.c`,
`trans_virtio.c`, `fs/9p` (`v9fs.c`, `vfs_super.c`, `vfs_inode.c`,
`vfs_inode_dotl.c`, `vfs_file.c`, `vfs_dir.c`, `vfs_addr.c`,
`xattr.c`, `cache.c`) and `uapi/linux/virtio_9p.h`, read before and
compared after: the transport `Drivers.Virtio9p` (module `virtio-9p`)
and the 9P2000.L file system `mount -t 9p` with its options, cache
modes and extended attributes ([file-systems.md](file-systems.md),
"Shared folders (9p)"). Deviations: one attach per mount (Linux
attaches per user with `access=user`; here the VFS checks the
permissions); only 9P2000.L (a server answering 9P2000.u is refused,
where Linux would speak it); requests copied through two DMA buffers
of msize, one at a time, rather than zero-copy pages; no page cache,
so `mmap` and `loose` write through; no Tflush (a request is not
cancelled); extended attributes are kernel calls only. The compare
pass made a bogus RWRITE count -EIO, as `p9_client_write` does (it was
taken as the asked size). Test: `make virtio-9p-qemu-test` (62
checks).

**virtio-fs.** Linux 7.3.7's `fs/fuse/virtio_fs.c`, the FUSE core it
uses (`inode.c`'s INIT, `dir.c`, `file.c`, `readdir.c`, `xattr.c`,
`dev.c`'s request checks) and `uapi/linux/fuse.h` 7.46 and
`virtio_fs.h`, read before and compared after: `Drivers.VirtioFs`
(module `virtio-fs`), the FUSE client and the `virtiofs` file system
([file-systems.md](file-systems.md), "Shared folders (virtio-fs)",
with the deviations). The compare pass kept the INIT flags masked by
those offered (Linux takes any it is answered with; a server answering
more is out of protocol). Test: `make fuse-client-test` (host, 432
checks against a scripted FUSE server); no QEMU test, as QEMU's
vhost-user-fs needs virtiofsd.

**virtio-iommu.** Linux 7.3.7's `drivers/iommu/virtio-iommu.c`,
`drivers/acpi/viot.c`, `drivers/iommu/of_iommu.c` (and `of_map_id`),
`uapi/linux/virtio_iommu.h` and ACPICA's VIOT records, read before and
compared after: `Firmware.ViotTable` (the VIOT and the device tree's
`iommu-map`, `iommu-map-mask` and `iommus`) and `Iommu.VirtioDomains`
(built in, started by `Iommu.Startup` with no IVRS and no DMAR)
under `Io.DmaRemapping`, beside AMD-Vi and VT-d
([iommu.md](iommu.md), "The virtio IOMMU"): probe and its RESV_MEM
properties, attach (bypass with BYPASS_CONFIG), map and unmap, the
event queue's faults to `ReportDmaFault`. Deviations: requests are
sent and waited for one at a time (Linux queues a domain's MAPs and
waits once); a failed MAP is logged and the mapping kept (Linux fails
the map); the replay after a domain's last endpoint left sends one MAP
a page (Linux one a mapping, from its interval tree); there is no
DETACH (functions are never released here); one virtio IOMMU, PCI
only. The compare pass found nothing to change. Tests: `make
iommu-test` (VIOT and device tree cases, the mapping walk: 366 checks
in all) and `make virtio-iommu-qemu-test` (q35 with `virtio-iommu-pci`:
16 of 17 functions translated, the core boot test's disks and network
through it, 497 of 502 coretest checks, the 5 failing being the
worktree's missing packages, and the `edu` self test: DMA through
device addresses, the bad DMA reported as a page fault at its address
from the event queue, fencing, 13.8 us strict and 9.5 us lazy for a
map and unmap).

**virtio-sound.** Linux 7.3.7's `sound/virtio/` (virtio_card.c,
virtio_ctl_msg.c, virtio_pcm.c, virtio_pcm_msg.c, virtio_pcm_ops.c,
virtio_jack.c, virtio_chmap.c, virtio_kctl.c) and
`uapi/linux/virtio_snd.h`, read before and compared after:
`Drivers.VirtioSound` (module `virtio-snd`, `pci:v1AF4d1059` and
`sub:virtio-mmio.sound`; a legacy transport refused as
`virtsnd_validate` does) with VIRTIO_SND_F_CTLS; the four queues; the
configuration's jacks, streams, channel maps and controls each queried
with its INFO request and checked as Linux (channel range, formats,
rates, direction; a control's type, count and enumerated items, with
CTL_ENUM_ITEMS); control messages one at a time with the 1000 ms
timeout and Linux's status mapping; the event queue filled with 8-byte
events and enabled last (jack events set the output's route to
headphones while a headphone jack, default configuration device 2, is
connected; XRUN logged and counted; CTL_NOTIFY logged). The sound class
is 16-bit stereo at 48 kHz in 16 pages of 4 KiB: the first output and
input streams that take S16, 48000 and two channels become /dev/audioN
and /dev/audioinN with SET_PARAMS (64 KiB, 4 KiB, MSG_POLLING and
EVT_XRUNS if the stream has them), PREPARE, START, STOP, RELEASE (the
messages waited back, "failed to flush I/O queue") and PREPARE again
as Linux's hw_params, prepare, trigger and sync_stop; each period one
message (xfer, page, status), offered as the mixer writes it
(`PeriodWritten`) and played when the device gives it back; capture
offers the whole ring at start and each period again as it fills. The
output's volume is the device's writable integer VOLUME control
(scaled over its range) when there is one, else the mixer's.
Deviations: streams in other formats, rates or channel counts are
listed but not used; JACK_REMAP and the TLV requests are not sent;
xruns do not stop the stream (the mixer plays on); no ABI output kind
for virtio yet (the output is "Sound output", kind 0). QEMU 11.1
answers JACK_INFO and CHMAP_INFO with NOT_SUPP, which fails the card as
it fails Linux's probe, so jacks, channel maps and controls are
untested. Test: `make virtio-sound-qemu-test` (q35 with three cards:
1000 Hz then 440 Hz played into QEMU's wav backend and checked by
`check-audio.py`, a second recorded from the second card, again after a
restart of its node, the jacks card refused; microvm with
virtio-sound-device on a version 2 transport: 14 checks).

What phase 6 found:

- **xHCI was a library.** Every USB class driver calls its transfers
  and the xHCI driver calls the hub driver, so xHCI could not be a
  plain boot module while the class drivers are modules: library
  modules were built now rather than in a later phase (`usb-core`
  holds xHCI, the bus, the hub driver and the relay's USB side, as
  Linux's usbcore holds `hub.c`). The PS/2 ports are one too
  (`i8042`), since the laptop platform drivers call them.
- **A module's entries need their stages.** Phase 5's modules all
  loaded after every stage, so the loader called each entry at load.
  The boot set links before the first stage: its entries now wait for
  the stage their built-in call had (`Io.DriverStartup` with a
  context, a new registration stage after the built-in drivers'),
  which kept disk numbers, the platform hosts' start and the port
  watchers where they were.
- **Two test drivers used the USB stack's units** (the runtime power
  test and the isochronous test binding) and became demand modules
  depending on `usb-core`.
- **A shared unit's setup lived in one of its users.** The game
  controller hosts (`Drivers.GamepadHosts`, kernel resident) were set
  up only by the USB gamepad driver's registration, a module since
  phase 5: a virtual pad started the hosts' thread on an event never
  initialized (`make test`'s `gamepadtest` panicked). The built-in
  virtual controllers set them up now, once.

What phase 5 found:

- **Pascal's tables are code, not data.** Linux takes a module's
  aliases from its `MODULE_DEVICE_TABLE`, a static array in the
  object. Most of our match tables are filled when the driver
  registers, so the index is collected from the drivers themselves:
  `make module-rules` loads every module and records what the loader
  says the index lacks, and the same check runs at every load.
- **Compiling against the kernel's units needs care.** A unit given by
  its path makes the compiler look for the units it uses beside it
  first, which compiles the kernel's own units again into the module;
  the roots are compiled through a generated unit in a folder of its
  own. After a large invalidation, two units in a cycle
  (`Kernel.Threads`, `Kernel.Arch.ContextSwitch`) can be left
  recording each other's old checksums: the kernel links, but a
  module compiled against them compiles them again, so the kernel is
  compiled a second time then.
- **Shared driver units were more than the KPI list said.** Moving 35
  drivers into modules found five sets two modules shared (the r8169
  family, Wi-Fi helpers across vendors, the TPM core, WMI blocks,
  INT340x zones) and a virtio unit the transport used; they became
  library units.
- **Registration order was ranking.** A module registers its drivers
  when it loads, so drivers tried before another of equal rank (game
  pads before HID) could not move. Ranking now follows Linux's buses:
  a USB rule naming the vendor beats a class rule, the HID driver's
  rule is the generic fallback that yields (a node it holds is bound
  again when a module brings a better rule, as `hid-generic` does),
  and sound's inputs are named by a rule (codec, then digital
  microphones, then a headset), not by who registered first.
- **Controllers make their children as they start.** With the I2C and
  GPIO controllers in modules, the boot pass loads until nothing more
  loads, as deferred probe and coldplug settle, so the touchpad and
  the sensor hub are bound before the first program.
- **Some drivers have no node to match.** The Framework EC and AMD's
  PMC are found by DMI and ACPI aliases in Linux; here they are `boot`
  class modules that find out for themselves, and the platform thread
  starts a provider registered after its own start.
- **Intel's GPU took the pipes in the console step.** As a module it
  takes them late, as i915 does after `efifb`: the firmware's display
  held for its node (`aperture_remove_conflicting_pci_devices`), the
  lit pipe read back and taken over, the console moved onto it.
- **The console's display was decided once.** The driver of the
  device holding the firmware's framebuffer was started in a console
  step before the firmware's display was registered; a module comes
  later, so a driver registering a display on the firmware display's
  memory now takes that display over, as Linux's aperture helpers do.
- **The boot list was written too early.** The `[devices]` list is
  written before the system volume exists; the nodes a module's
  driver took get their lines again after the boot pass.
- **The review against Linux after it** ([module-loader.md](module-loader.md),
  "The review against Linux") found out of bounds reads a crafted
  file could cause in the ELF checks (which guard every file, since an
  unsigned module loads by default), a writable and executable section
  placed with the code, Ed25519 keys of small order or not canonical
  accepted, a lost queue overflow, the host test's samples never
  committed and a build from nothing failing at its first module; all
  fixed.

What phase 4 found:

- **Most of the line was already there.** Phases 1 to 3b had given
  drivers their interfaces (nodes, matching, the DMA and firmware
  services, the classes), so drawing the line moved four uses: the
  HAL's clock in two watchdogs (`Kernel.Clock` reads the same one),
  the page tables in AHCI (a DMA service routine now), and two units
  that only needed their types (`Kernel.PerformancePolicy`'s power
  profiles, `Kernel.PriorityBoosts`' boost kinds), listed as types
  only. What failed the check at first was mostly kernel code living
  in `kernel/drivers/`: the graphics framework, the disk class, the
  console's devices, the boot RAM disk, keyboard translation, the
  IOMMU's domains. They moved out.
- **A unit is too coarse for the core.** Drivers call three of the
  scheduler's forty-six routines, five of the physical page
  allocator's thirty-six, one of the thread manager's; exporting those
  units whole would export the scheduler. So the list can name a
  unit's routines and variables, as `EXPORT_SYMBOL` does, and the
  core's units are listed that way. The frameworks are exported whole:
  they exist for drivers.
- **Types are not symbols.** A partial unit's types and constants stay
  usable (records the driver fills, power profile numbers); only what
  links is restricted, which is also what the module loader will have
  to resolve.
- **The objects are the truth.** Matching names in the source cannot
  see through a driver's own routine of the same name or an inline KPI
  routine that calls an internal one; the undefined symbols of the
  kernel build's objects can, so the check reads both. Only amd64's
  objects are read here: the arm64 drivers compile on amd64 too, but
  `Kernel.Arch.Cpu`'s arm64 routines are checked by the source pass
  alone.
- **Groups are directories for now.** Until phase 5's manifests name
  each module's units, a group is a directory under `kernel/drivers/`,
  which is coarser than the modules will be (all of `usb/` is one
  group, xHCI and the class drivers together; `network/wireless` holds
  five vendors' drivers). The library sets say what crosses between
  groups.

- **The core called drivers by name in five ways, and each became a
  registration.** Start-up's direct calls (USB class drivers before
  xHCI enumerates, input devices, serial ports, the Raspberry Pi's
  firmware, devices with no node, xHCI's port watchers) became start
  stages the built-in table fills, as initcall levels; what the
  platform thread, the power calls and suspend to idle asked of the
  Framework controller, AMD's PMC and USB4 became operations tables;
  the hardware report's reads became registered readers; Bluetooth's
  HID host and HID over GATT became a profile driver the stack calls
  through a table; the relay's USB side became a bus the relay's core
  calls through `Relay.Buses`. The order of every start-up call is
  kept: within a stage the table's order is the old one.
- **Some of the core was driver code, and some driver code the
  core's.** The Pi's clock governor and fan control only drive the
  firmware's mailbox and RP1's fan (a cpufreq driver), Bluetooth's HID
  only ever fed the HID and game controller libraries, the relay's USB
  side is xHCI's backend for user-mode drivers (Linux's usbfs lives in
  `drivers/usb/core`): they moved to `kernel/drivers/`. The serial
  ring and an open's record were shared by the kernel's ports and the
  user-mode serial class, and a function's interface parsing by the
  relay's streams and the USB drivers: they moved into the core.
- **Once both directions are checked, the built-in table is the one
  place that names drivers.** It is what phase 5's module loader
  replaces: each module's registration routine is what the table calls
  now.

What phase 4 left to later phases: the USB bus interface was still
part of the xHCI driver (`usb-core` exported `Drivers.Xhci`), which a
second host controller driver would split (split with the class
survey's EHCI: `Drivers.UsbCore`, "The USB core and EHCI" in "As
built" below); the driver groups were still directories, which phase
5's manifests made exact.

What phase 3b found is in [device-classes.md](device-classes.md), "What
phase 3b found".

What phase 3a found:

- **A composite's part tests see only what is fixed.** The worker
  matches parts again only when nodes come or go, so a test may look at
  a node's identity and place, not at its driver's state; the state is
  the part link's business (the start order waits, the stop plan
  follows it).
- **A sub-node must survive its parent's restart.** Removing and making
  the codec nodes again would give them new numbers, so a restart
  would lose Device Manager's selection and the jack events' node; the
  nodes are detached and the next start claims them by identity, as
  the USB code keeps a controller's device nodes.
- **The display side of HDMI audio is a part, not a supplier.** The
  survey had display audio as a GPU's sub-node; on the laptops it is a
  separate PCI function (Intel's in the PCH's HD Audio controller,
  AMD's and NVIDIA's at function 1 of the GPU), whose codec is the HD
  Audio controller's child. Both trees are real, so the audio is a
  composite of the codec and the display node, with the display
  driver's side (ELD, port audio) behind a provider registry rather
  than a sub-node interface.
- **Cells gate functions, they do not own them.** The Framework EC's
  readings come from one memory map and one command channel; the
  cells' drivers let their function answer (a stopped `cros-ec-hwmon`
  stops fan control and the sensors), while the controller's own
  driver keeps the transport, as Linux's `cros_ec_dev` keeps the
  `cros_ec_device`.

What phase 2 found (the details are in
[resource-ledger.md](resource-ledger.md), "Design corrections"):

- **Leaks are reported, not reclaimed, until drivers can stop.**
  Freeing what a removed driver left while its threads and interrupts
  may still run is worse than the leak.
- **Objects outlive nodes.** Device objects, block devices and records
  a device file points into stay after removal by design; the ledger
  records the node's registration (its /dev entry, its place in a
  list) apart from the object, which is the kernel's.
- **Counting beats recording for the heap.** Per-owner counters in the
  heap are exact and cheap; a table entry per block (with its back
  trace) is checking mode's.
- **Shared service threads and pools are the kernel's,** not the first
  device's that started them.

What phase 3 found so far (the details are in
[stop-and-start.md](stop-and-start.md), "What phase 3 found"):

- **Class records must be the kernel's.** Interfaces, adapters, audio
  input records, received packets and class-wide power handlers were
  allocated as the starting node and showed up as its leaks after a
  restart.
- **A class device must come back as itself.** A restarted disk driver
  takes its parked disk (name, volumes, open files) back; filters
  attached below the old device object (disk statistics) are lost and
  need re-attaching through the class hold.
- **DMA buffers and threads are reported, never reclaimed,** and
  drivers must keep the record of every page they allocate (xHCI
  allocated bare pages until its conversion).
- **Interrupt vectors are parked per device** across a driver's stop,
  or a few restarts run out of the 16 device vectors.
- **Fencing is per IOMMU group:** a function sharing its group with a
  running device is fenced by bus mastering only.
- **Driver-private threads need an end** (NVMe's and AHCI's recovery
  threads had none, nor i2c-hid's device thread, the USB4 domain's or
  xHCI's port watcher, now one per controller),
  and must leave their node before they say they ended.
- **A described link is not a used one:** ACPI's GpioInt links are
  weak; the GPIO controllers mark them in use while a line is
  connected, and only then does a stop follow them (DMA channels
  likewise).
- **Thread objects outlive their threads:** made as a driver's node,
  one that ended just before the removal check was counted as a leak
  (the intermittent NVMe and AHCI rebind "4 KiB"); they are the
  kernel's.
- **Nodes made again keep their consumers:** RP1's peripherals' nodes
  are made anew with RP1, and take over the links other nodes had to
  the old ones.
- **A bus controller's stop keeps its children's nodes** (detached,
  taken back by place and identity), or their class holds are lost;
  and the USB host needed a way to close one interface's endpoints.

What phase 1's PCI step found about this design:

- **Dependency links do not replace the start order on their own.**
  Most devices have no supplier but their bridge, so the links leave
  them all free to start at once, and the order they start in is what
  names them (disk0, eth0, wlan0). The device manager keeps the
  drivers' registration order for nodes that may start together,
  after services and suppliers. Names that do not depend on start
  order (by location or by a rule a person sets) would let it go.
- **Kernel services are implicit suppliers.** A driver needs part of
  the kernel running before it may start a device (the block layer,
  the 802.11 thread, the display framework); those are not devices
  and have no node, so the device manager has a short list of them
  (`TDeviceService`) that startup marks running.
- **The console's display is chosen first.** The display that shows
  the boot has to be taken over (or left to the firmware) before the
  display framework starts the rest, so display drivers have a console
  step of their own.

What phase 1's USB step found:

- **A bus driver's children start inside its start.** Linux probes a
  device as it is added, so a hub's devices and a device's interfaces
  are bound while the controller's or hub's own probe runs, and USB's
  enumeration, hub port handling and unplug all run under the
  controller's port lock in one thread. The parent-is-a-supplier rule
  had to admit a parent that is starting, for children its own bus
  driver makes (`StartBusChildNow`), and the bus holds binding while it
  makes and starts them (`AcquireDeviceBinding`), so no other thread's
  `BindDevices` starts them without the bus's locks.
- **Device drivers and interface drivers are kinds of driver, not of
  rule.** A device class rule applies to a device and to each of its
  interfaces (a hub's `usb:dc09`), so which nodes a USB driver binds is
  a property of the driver (`DriverFlagUsbDevice`), as in Linux.
- **Within a table, the order is the driver's.** USB tables put their
  special cases first and Linux takes the first entry that applies;
  ranking entries by specificity (as PCI tables are) would change which
  entry's data a driver gets. Ranks order drivers, not entries.
- **The design's identifier form `usb:c E0 s01 p01` is Linux's
  modalias instead** (`usb:dcE0dsc01dp01`, `usb:icE0isc01ip01`), and a
  device's release (bcdDevice) is an identifier and a rule field.
- **Removed nodes accumulate.** Nodes are never freed, so every USB
  arrival adds nodes for good (the list now has room for 4096).
  Reclaiming removed nodes needs every walker of the node list under
  the tree lock first; phase 3, with stop and remove.

What phase 1's ACPI and I2C step found:

- **A parent that is a supplier needs a driver.** Linux binds no
  driver to most ACPI parents (containers, PCI interrupt links, system
  boards, the LPC bridge) and its children probe anyway; here a parent
  is a supplier, so those got drivers that only bind (`container`,
  `pci-link`, `system`, `isa-bridge`...), and an ACPI device below a
  PCI function no driver takes waits for good. Either every parent
  kind gets a driver, or a bus may say its parent is no supplier.
- **Most `_DEP` entries are not dependencies.** Linux waits only for
  the suppliers it lists (`acpi_honor_dep_ids`: camera PMICs, the IVSC,
  interrupt links); for the rest a `_DEP` only puts the device in the
  second enumeration pass, and the PEP device it leaves out. Waiting
  for all of them would hold batteries for an EC with no driver of its
  own and touchpads for the PEP device. So links gained a weak kind
  (`DeviceLinkWeak`): the consumer waits only while the supplier may
  start now. GPIO lines are weak links too. A weak link differs from
  the device tree's relaxed one (`DeviceLinkRelaxed`, never waited
  for, set once when no driver matches the supplier): a weak supplier
  that has a driver but cannot start now, or waits itself, still does
  not hold the consumer.
- **The core ACPI devices are driven by threads, not by starts.** The
  batteries, thermal zones, buttons and processors are read by the
  power and event threads with the AML interpreter's large stack; their
  drivers bind the nodes and the threads ask a driver for the devices
  it has (`Io.AcpiCoreDrivers`), so `driver.disable=battery` works.
  Starting and stopping them in the driver (phase 3) needs those
  threads to take devices as they come and go.
- **The boot embedded controller comes before the nodes.** `_INI`
  methods read the EC while the namespace loads, so it is connected
  then (from the ECDT or the namespace, as Linux's boot EC); the `ec`
  driver binds only that controller's node.
- **The ACPI nodes are made on a thread with a large stack.** `_BBN`
  and `_DEP` may be methods, and the buses' service's drivers bind as
  the nodes are offered, so the node pass runs as the namespace load
  does.
- **Registration order still names and orders.** Among ACPI drivers
  too: the GPIO and I2C controllers' drivers register first among the
  I/O system's (the touch devices' lines and buses before anything),
  GENET after the PCI network cards (eth0 stays the first card's), the
  Pi 4's mailbox with the buses' service (the I/O system's start asks
  it for clocks before the I/O system's drivers run), the platform xHCI
  and SD hosts with the PCI ones of their kind.
- **An I2C controller's start makes its children.** As with USB, the
  devices on a bus are made by the controller's driver when the bus is
  there; they are offered (not started at once): their GPIO
  controller's weak link may still hold them.

What phase 1's device tree step found:

- **Not every node with a compatible is a device.** Linux makes
  platform devices only of the root's children and of simple buses'
  children; the nodes below any other device are its driver's to make
  (a UART's Bluetooth chip, an I2C controller's devices, the
  firmware's clocks, RP1's peripherals). The kernel's platform device
  list keeps them all (drivers read the tree through it), but only
  those Linux would make are device nodes; a driver populating its node
  is the same call for a device tree parent (the firmware) and a PCI
  function the tree describes (RP1).
- **Links need every supplier's node first.** A link is to the device
  at or above the node a phandle names, so a step's links are made
  once all its nodes exist and were offered (a supplier that no driver
  matches then relaxes them: fw_devlink's "drivers done" moment is the
  end of registration, which precedes every bus here).
- **The device manager needed a service for the platform itself**
  (`DeviceServicePlatform`): the watchdog, the interrupt and PCIe
  controllers and the mailbox start before the PCI buses are brought
  up, which the others wait for.
- **The GIC's ITS and v2m frames are no devices**, nor are the clock
  outputs or pin configurations below their controllers: links to them
  are links to the controller.

#### The USB core and EHCI

Linux 7.3.7: `drivers/usb/core/hcd.c` (`usb_hcd`, `hc_driver`),
`urb.c`, `message.c`, `hub.c`'s `hub_port_init`.

- **`Drivers.UsbCore` is the host controller independent core.** A
  `TUsbHostController` (Linux's `usb_hcd`) carries a table of
  operations (`hc_driver`: control, bulk and interrupt transfers,
  endpoints, repeating reads, isochronous streams, bulk streams and
  queued transfers, hub devices, reset, take away, runtime power, and
  the controller's own visit, port summary and port watcher). The
  device record `TUsbDevice` is an object each host controller driver's
  record inherits (`TXhciDevice = object(TUsbDevice)`), with the fields
  class drivers and the hub driver read; a queued transfer has 256
  bytes the host controller driver keeps its own state in. Every class
  driver's call (`UsbControlTransfer`, `UsbBulkTransfer`,
  `UsbStartInterruptIn`, ...) keeps its name and signature and goes
  through the device's controller; an operation a controller lacks
  fails. The core keeps the controllers' list (`UsbHostControllerCount`,
  `VisitUsbDevices`, `WriteUsbPortSummary`, `StartUsbPortWatchers`) and
  what every controller driver needs of hub.c (placing a device in the
  tree, its descriptors and chosen configuration (usb_choose_configuration), its setup line, telling
  its class drivers it went).
- **xHCI is one host controller driver behind it**
  (`Drivers.Xhci`, interface: its registration only); the
  isochronous packet types every controller's streams use moved to
  `Drivers.UsbIsochronous`. The `usb-core` library exports
  `Drivers.UsbCore` and `Drivers.UsbIsochronous` where it exported
  `Drivers.Xhci` and its isochronous units. The USB tests run as they
  did (usb-descriptor, camera, usb-nodes, usb-hub, uas,
  usb-user-mode-driver, usb-camera, usb-storage-recovery, usb-ledger;
  usb-u3-driver but its raw libusb programs, which a worktree's image
  does not have).
- **EHCI** (`Drivers.Ehci`, its pure rules in `Drivers.EhciRules`;
  Linux's `ehci-hcd.c`, `ehci-q.c`, `ehci-sched.c`, `ehci-hub.c`,
  `ehci-pci.c`, `pci-quirks.c`'s `quirk_usb_disable_ehci`) is the second
  host controller driver behind the core, in `usb-core` (rule
  `pci:c0C0320`; part of the boot set, so a USB disk on an EHCI port
  holds a system volume). As Linux: the firmware's ownership taken by
  the legacy support capability's semaphore (a second, then overruled,
  SMIs off, CONFIGFLAG cleared if it owned it), `ehci_halt`,
  `ehci_reset` (250 ms), `ehci_init`'s USBCMD (interrupt threshold 1
  microframe, per-port change events, a 512-frame list where the size
  can be chosen, no park), `ehci_run` (segment 0, CONFIGFLAG, 5 ms,
  halt clear within 100 ms; Aspeed's CMD_RUN), INTR_MASK; DMA below
  4 GB (Linux never sets a 64-bit mask). Transfers as `ehci-q.c`:
  `qtd_fill`'s 16-20 KiB qTDs, `qh_urb_transaction`'s stages (the
  zero length IN status of a control transfer without data, a short
  read's alt_next at the async head's halted dummy), `qh_make`'s
  characteristics (NAK reload 4 at high speed, 0 through a TT, the
  control endpoint flag below high speed) and `qh_append_tds`' dummy
  swap. Interrupt endpoints in the periodic tree by `qh_link_periodic`'s
  order, scheduled as `qh_schedule` with `check_intr_schedule`,
  `check_period` and the TT_NEWSCHED budget (`tt_available`,
  `compute_tt_budget`, `max_tt_usecs`, 900 us a TT frame), bandwidth
  reserved and given back (`reserve_release_intr_bandwidth`). Root
  ports as `ehci-hub.c` with hub.c's waits (debounce 100/25/2000 ms,
  a 50 ms reset seen after 60, reset recovery 10 + 40 ms): a low speed
  device to the companion before the reset, a full speed one after it
  (PORT_OWNER). ehci-pci.c's quirks: AMD8111 refused, the dummy queue
  head of AMD/ATI SB700/SB800 (1022:7808, 1002:4396), NVIDIA's 2 GB
  limit (MCP04, CK804, CK8, CK8S) and MCP89's per-port change events
  off, VIA VT6212's sleep time, Genesys GL880S's port count, the serial
  bus release number at PCI 60h; then the AMD PLL quirk (`pci-quirks.c`'s
  `usb_amd_quirk_pll`, in `Drivers.UsbAmdChipset` with
  `usb_amd_find_chipset_info`'s SB600/SB700/SB800/Hudson-2/Bolton/
  Yangtze/Taishan detection from the SMBus function's revision and the
  north bridge 9601h/1510h/9600h: the A-link's power management held
  off through PM index CD6h and the AB window, and the north bridge's
  PCIe power down bits, while any isochronous transfer is linked, under
  its own spin lock), SB600/early SB700's freeze workaround (PCI 53h
  bit 3 where `usb_amd_hang_symptom_quirk`), MosChip's frame index read
  twice at microframe 0, Kunpeng920's Synopsys async pointer given again
  after each IAA (`end_iaa_cycle`), Zhaoxin's latched wakeup cleared on
  resume (`ehci_zx_wakeup_clear`), Quark X1000's I/O threshold and early
  NForce2's missing selective suspend.
- **Isochronous** (`Drivers.EhciIsochronous`, pure; `ehci-sched.c`):
  `iso_stream_init`'s shapes (HS_USECS_ISO, the TT's time with think
  time, `smask_out`, the IN C-mask of USB 2.0 11.18.4 3.c), the slot
  search of `iso_stream_schedule` from the end of the period with
  `itd_slot_ok` and `sitd_slot_ok` (`tt_available` with the TT budget
  of interrupt and isochronous endpoints alike) and
  `reserve_release_iso_bandwidth`; the start as URB_ISO_ASAP with the
  scheduling threshold (`i_thresh`: 2 + IST microframes, or a frame),
  `last_iso_frame` as the base and the schedule's end refused;
  `itd_patch`/`itd_link` (iTDs after the frame's other iTDs and siTDs,
  before its queue heads, up to seven buffer pointers, a page shared by
  consecutive packets) and `sitd_patch`/`sitd_link` (first in the
  frame; an OUT's start splits counted with ALL or BEGIN); `scan_isoc`
  from `last_iso_frame` to now, leaving descriptors still active in the
  frame now (a siTD's complete splits in the next one too) and not
  reusing a descriptor finished in this frame; `itd_complete` and
  `sitd_complete`'s statuses (missed: still active, or a siTD's missed
  microframe alone). The core's pull model feeds it: a stream takes its
  class driver's packets up to its limit, each interrupting every
  InterruptEvery'th and when the class driver ran dry; per-stream start
  and stop (stopping stops queueing; what is queued completes); a close
  finishes what is in flight as stopped, waits 2 ms and gives the
  bandwidth back. A full speed stream needs a TT (a device on a root
  port went to the companion).
- **Clear-TT-Buffer** (`ehci-q.c`'s `ehci_clear_tt_buffer`, hub.c's
  `usb_hub_clear_tt_buffer`): a split control or bulk transaction that
  failed (not a stall) or was given up makes its hub clear the TT's
  buffer (CLEAR_TT_BUFFER, a control endpoint's both directions, the TT
  number 1 or the port) before the queue head goes back on the ring.
- **Power** (`ehci-hub.c`, `ehci-hcd.c`): a root port suspended
  (SetPortFeature SUSPEND: wake on disconnect and over-current) and
  resumed (resume signaling for USB_RESUME_TIMEOUT, a remote wakeup's
  20 ms, PORT_RESUME cleared within 2 ms, TRSMRCY) for USB selective
  suspend; a remote wakeup (PORT_RESUME on a suspended device's port)
  seen by the port watcher asks the device's resume. The controller's
  runtime suspend is `ehci_bus_suspend` (schedules quiesced, every
  enabled port suspended, wake bits as the port is connected or not,
  5 ms for full speed idle, halted, IAA cleared) then `ehci_suspend`
  (interrupts off); its resume `ehci_resume` (CONFIGFLAG still set: the
  power was kept) then `ehci_bus_resume` (the registers given again,
  run, Bugzilla #8190's 8 ms, the bus-suspended ports resumed, the
  interrupts on). As `usb_hcd_pci_probe`, a controller whose function
  cannot wake at runtime (no PME) keeps its usage held and never
  suspends; power/control starts "on". System sleep (the buses' stage)
  runs the same bus suspend and resume, with remote wakeup set on the
  devices whose configuration has it for suspend to idle (cleared on
  waking); after a power loss (suspend to RAM: CONFIGFLAG clear) the
  controller is halted, reset and run on its schedules and every device
  is set up again in place, hubs first (port reset, its address and
  configuration, data toggles reset, its pipes' reads queued again, its
  class drivers' resume handlers), as hub_activate's reset-resume with
  persist; one that does not come back is taken away.
- **Where it differs from Linux:** a device does one transfer at a
  time through bounce pages of its own (the core's contract, as with
  xHCI); the async schedule stays on (Linux turns it off when idle);
  a periodic unlink waits 2 ms rather than tracking the frame; the IAA
  doorbell is waited for 10 ms then the status is read (Linux's IAA
  watchdog). Isochronous: packets come one at a time from the class
  driver, not as URBs (an interrupt every InterruptEvery'th packet and
  where the class driver ran dry, where Linux's is at each URB's end);
  the stream's slot and bandwidth are chosen when it is opened (Linux:
  at its first URB), so a stream with no room is refused at once; a
  packet in two pieces must meet at a page boundary (the core's rings
  do); the AMD PLL quirk follows the controller's linked isochronous
  descriptors going from none to some and back (Linux counts URBs:
  the same 0-1 transitions). Linux's own oddity is kept: a high speed
  stream's bandwidth phase is its phase (its bw_period is 0), so a
  stream whose phase is 8 or more reserves nothing. Clear-TT-Buffer
  runs before the endpoint goes back on the schedule, synchronously
  (Linux: through the hub's TT work, the queue head relinked when it
  completes). Power: early NForce2's missing selective suspend refuses
  a port suspend (Linux answers without suspending); no TDI PHY low
  power or Freescale errata (not on PCI); udelay(150) is a 1 ms sleep;
  a bus suspend for system sleep that finds a port resuming halts all
  the same (Linux fails the suspend and tries again); a controller is
  busy for runtime suspend while isochronous descriptors are linked;
  after a power loss every device is set up again in place without
  asking its class driver for reset_resume, and ports a companion had
  are not handed over again (`ehci_handover_companion_ports`): the port
  watcher's reset path gives them back. Left: OHCI and UHCI (the
  survey's decision: a low or full speed device on a companion port is
  said so in the log and not driven).
- **Tests:** `make usb-descriptor-test` (EHCI's rules against values
  worked out by hand from Linux's formulas: qTDs, queue heads, bus
  times, intervals, slots in the schedule with a TT, the port
  hand-off; the isochronous shapes, slots, bandwidth, iTD and siTD
  words and statuses, then a model controller walking a 256-frame list
  microframe by microframe while the driver scans and refills each
  frame: a high speed 3x1024 IN stream, full speed OUT and IN streams
  through a TT, 2000 and 400 packets around the list many times, missed
  frames, a babble, stop, restart and close, the AMD PLL hook balanced)
  and `make ehci-qemu-test` (usb-ehci with a keyboard, a tablet and a
  disk; ICH9's EHCI with three UHCI companions, a mouse and a full
  speed hub handed to a companion; a disk and a keyboard plugged in and
  out; suspend to idle with them, remote wakeup armed, nothing taken
  away, a keyboard plugged in after; the tablet's autosuspend with its
  root port suspended, its remote wakeup by QMP, its suspend again; the
  controller kept up for lack of PME as Linux keeps it, then a keyboard
  plugged in). QEMU's hub is full speed only and its isochronous
  devices (usb-audio) are full speed, which QEMU refuses on an EHCI
  port ("speed mismatch"), so isochronous transfers and devices behind
  a TT are tested by the model and the rules only; QEMU's EHCI has no
  PME, so the controller's own runtime suspend runs only on hardware
  that can wake (its bus suspend and resume are the ones suspend to
  idle runs).

#### DWC2

Linux 7.3.7 `drivers/usb/dwc2/`: `hw.h`, `params.c`, `core.c`,
`hcd.c`, `hcd_intr.c`, `hcd_queue.c`, `platform.c`; host mode only
(an OTG core is forced to host as `dwc2_force_mode`, a device-only
core is refused), no FIQ.

- **`Drivers.Dwc2Registers`** is `hw.h`'s host side: the global,
  host, port and channel registers and their fields.
- **`Drivers.Dwc2Params`** is `params.c`: the platform of each
  compatible (`brcm,bcm2835-usb`, the HiSilicon, Ingenic, Rockchip,
  Lantiq, Samsung, Amlogic, AMCC, Sophgo, STM32, Agilex and Loongson
  ones, `snps,dwc2`) and the ACPI id BCM2848, each with Linux's values
  (bcm2835: `host_rx_fifo_size` 774, `max_transfer_size` 65535,
  `max_packet_count` 511, `ahbcfg` 10h); the GHWCFG1..4 reads
  (`dwc2_get_hwparams`), the defaults, the `maximum-speed`,
  `disable-over-current` and `usb-role-switch` properties, the checks
  against the hardware (`dwc2_check_params`), the dynamic FIFO sizes
  (`dwc2_calculate_dynamic_fifo` with its fallback), HFIR's frame
  interval, the FS/LS clock and GLPMCFG's clock switch timer. The core
  must be known (GSNPSID 4F54xxxx, or the FS/HS IOT ids); big-endian
  registers are found from GSNPSID read byte swapped.
- **`Drivers.Dwc2Schedule`** is `hcd_queue.c`'s bandwidth part: the
  high speed microframe map (8 microframes of 100 us, in 25 us slices)
  and the low speed (split) map of each TT (36 slices a frame),
  `dwc2_ls_pmap_schedule`, `dwc2_uframe_schedule_split` with the 188
  byte start splits and the think time, `dwc2_uframe_schedule_hs`,
  `dwc2_pick_first_frame`, `dwc2_next_periodic_start` and
  `dwc2_next_for_periodic_split`. One deviation: when a split cannot be
  placed, only the pieces already placed are taken back (Linux's loop
  also clears the failed index's bits, which it never set). Checked in
  `usb-descriptor-test` (the Pi's parameters and FIFOs, the fallbacks,
  frame numbers, interrupt and isochronous splits through a TT, a full
  TT, high speed placement).
- **`Drivers.Dwc2`** is the controller. The probe maps the registers,
  refuses an external DMA core and a slave-only one (FIFO mode is not
  built), does `dwc2_core_reset` (the AHB idle wait, CSFTRST or
  CSFTRST_DONE from 4.20a), reads the hardware, forces host mode,
  `dwc2_core_init` (PHY selection and reset, GAHBCFG with the
  platform's burst, GUSBCFG's HNP/SRP bits) and
  `dwc2_core_host_init` (HCFG's FS/LS clock, the FIFOs, the flushes,
  the channels disabled one by one, the port powered). DMA is limited
  to 32-bit bus addresses. Its start line gives the platform, the core
  release, channels, FIFO sizes and the PHY.
- **Transfers** are Linux's queue heads and qtds as endpoint records,
  each with one transfer at a time: the non-periodic inactive, waiting
  and active lists and the periodic inactive, ready, assigned and queued
  ones, `dwc2_hcd_select_transactions` (periodic first, one channel kept
  back for non-periodic), `dwc2_hc_init`, `dwc2_hc_start_transfer`
  in buffer DMA (PING for high speed OUT, the packet count and length
  limits, split lengths, the iso PID, the even/odd frame), and the
  channel interrupts as `dwc2_hc_n_intr` does in DMA mode (only CHHLTD
  and AHBERR unmasked, ACK/NAK/DATATGLERR while an error is counted;
  `dwc2_hc_chhltd_intr_dma` decides, the error count reaches 3 then the
  transfer fails, NYET and NAK retries, the 1 ms NAK wait for
  non-periodic splits, babble, frame overrun, the data toggle saved at
  each halt). Splits: SSPLIT/CSPLIT with the hub address and port, the
  complete split's frame check, iso OUT start splits in 188 byte pieces
  (BEGIN/MID/END/ALL), and the split order (`split_order`) handled first.
  Control transfers go setup, data, status; bulk, interrupt OUT and
  control use a 64 KiB bounce buffer per device; interrupt IN and bulk
  IN pipes re-arm after each report; isochronous streams pull packets
  from the class driver and start and stop per endpoint. A periodic
  endpoint's bandwidth is reserved at its first transfer and given back
  5 ms after it goes idle (`dwc2_qh_unreserve` timer), as Linux.
- **Timers.** Linux's hrtimer for the NAK wait and the unreserve timer
  are SOF work here: the SOF interrupt is on while any periodic
  endpoint or waiting endpoint exists, and its deferred call moves
  waiting endpoints and expired reservations (the port watcher does too).
- **Interrupts.** The handler masks GINTMSK (kept in the record) and
  queues a deferred call, which handles GINTSTS (the common ones,
  SOF, the port, the channels, disconnect) and restores the mask. GINTMSK
  rather than GAHBCFG's global enable: QEMU's DWC2 keeps its line up
  when only that bit is cleared (an interrupt storm at boot).
- **The root port** (`dwc2_hcd_hub_control`): power, reset (50 ms,
  then the enable waited for and HFIR set as `dwc2_hprt0_enable`),
  connect, enable and over-current changes for the port watcher;
  suspend (PRTSUSP, then PCGCTL's STOPPCLK and GATEHCLK as
  `dwc2_host_enter_clock_gating`), resume (the clocks back, PRTRES for
  40 ms, L0). Devices are set up through the USB core as on EHCI
  (addresses, the control packet size, hubs and their TTs).
- **System sleep** stops the controller (devices' nodes kept) and starts
  it again after: the devices are set up afresh rather than kept with
  `dwc2_backup_host_registers`.
- **Left:** FIFO (slave) mode (`dwc2_hc_write_packet`, RXFLVL), the
  descriptor DMA mode (`hcd_ddma.c`; the start line says when the core
  has it), partial power down and hibernation, the `change_speed`
  quirk, the aligned bounce for split IN to an unaligned buffer
  (`dwc2_alloc_split_dma_aligned_buf`: buffers are aligned here),
  device and OTG modes, and hardware runs (Pi 4, Pi 5's USB-C port).
- **Test:** `make dwc2-qemu-test` boots QEMU's raspi4b with the Pi 4
  device tree (aarch64.md, "QEMU's raspi4b"), a hub on the root port
  and behind it a keyboard and a USB stick holding the system disk: the
  system comes up from the stick, a file is written, synced and read
  back (and found on the image after), the stick is read whole with dd,
  and keys typed on the USB keyboard reach a shell. QEMU's hub is full
  speed, so the root port runs at full speed (no splits there); splits
  are checked in the host test.

## Migration plan

Each phase leaves a working system. The order puts the parts that pay
off on their own first. Phases with a letter were added by the
survey; the user-mode phases U0 to U6 and Device Manager's stages M0
to M6 are in their own parts and are placed here by their
prerequisites.

1. **Device nodes and the device manager, still in one image.** Buses
   create nodes (PCI functions, ACPI devices with companions, USB
   devices and interfaces, I2C children from firmware, device-tree
   nodes, virtio devices) with identifiers, properties and resources;
   drivers register descriptions instead of being called from
   `Io.Startup`; matching replaces each driver's own scanning;
   **dependency links** are created from firmware and replace the
   start order. Adds `driver.disable=`, the waiting state with its
   reason, and the unbound-devices log. No loader yet. The `devices`
   device and its event stream arrive here (Device Manager M2).
   Convert bus by bus, each as its own step with the others still on
   the old path: PCI first (most drivers), then USB, then ACPI and
   I2C, then the device tree.
2. **The resource ledger.** Owners on the existing allocation and
   registration routines (interrupt sources, DMA, firmware, timers,
   threads, class registrations), checks after `RemoveDevice`, and
   leak reports. Finds driver bugs today. The firmware service's
   additions and node-owned DMA attributes come with it.
3. **Stop and start for every driver.** Each driver implements
   `StopDevice` and `RemoveDevice` properly; request queues gain
   their modes and fencing; system sleep moves to tree and link order
   with phases. Test them by unbinding and rebinding built-in drivers
   (`drivers rebind`) in QEMU, still with no modules. This is most of
   hot swap's difficulty, and it also makes unplugging and USB4
   removal correct. Device Manager's actions on built-in drivers (M3)
   and the user-mode groundwork (U0) need nothing beyond this phase.

   3a. **Composite nodes and function sub-nodes.** Needed first by
   sound (HDMI and DisplayPort audio on the GPUs, jack detection) and
   by the embedded controller's sub-functions. They can't come before
   phase 1 and are useful as soon as it is done.

   3b. **The new classes**, each when its first driver needs it:
   power supplies and thermal sensors (driver-shaped ACPI battery and
   the EC), lights, sensors, radio switches, Type-C connectors, the
   SCSI command layer, card hosts, entropy sources.
4. **The KPI line.** Group the units, add the build check, move driver
   uses of internals across the line, and split shared helpers into
   library units.

   4a. **Runtime power.** Use counts and idle delays, PCI D-states
   and PME, USB selective suspend, ACPI power resources, wake arming,
   latency constraints, the standby constraint check. Class
   frameworks hold power for their drivers. Start with the devices
   that matter most for battery life on the two laptops (the discrete
   GPU, USB controllers, I2C controllers, NVMe, Wi-Fi), each checked
   against Linux's behaviour for that device.
5. **The module loader.** ELF relocatable modules, the export table, the
   module area, signatures, `.fmod` builds, `/lib/modules` and the
   index. First a leaf driver (HDMI audio or the camera) as a demand
   module, then all demand drivers.
6. **The boot set.** Loader support, the boot-set file, and storage and
   USB as boot modules; `BUILTIN=` for development images. Done:
   [boot-set.md](boot-set.md).
7. **Swap and unload,** with rundown, the grace period, held requests,
   reload and roll back.

   7a. **DMA remapping.** IOMMU page tables and domains for VT-d and
   AMD-Vi, groups, reserved regions, the DMA service's translated and
   blocked modes. Tested in QEMU with `intel-iommu` and `amd-iommu`.
   Needed by recovery's fencing step, by user-mode DMA drivers (U5)
   and by USB4's external devices. It has no dependency on modules
   and can run in parallel with phases 4 to 7.
8. **Control:** the boot menu entries, safe mode, last known good, and
   Device Manager's remaining stages (M4 to M6) as their kernel sides
   land.
9. **Recovery:**
   - request watchdogs, health reporters, device failure reports,
     fencing with the fence page, resets (the PCI reset helpers and
     USB port reset), restarts, class hold and replay;
   - after that, recovery points for faults in module code;
   - then separated allocations, and protection keys where the hardware
     has them.

   Request watchdogs, health reporters and device resets need only
   phases 1–3, so they can come early for the drivers that fail most
   (Wi-Fi, GPU).

   9a. **Hardware error records:** machine check decoding, PCIe AER
   and port containment with the drivers' error routines, the ACPI
   error tables.
10. **User-mode drivers**, phases U0 to U6
    ([user-mode part](driver-framework-user-mode.md), "Migration").
    U0 to U4 need only phases 1 to 3 here and can start before the
    module loader exists; they are the cheaper way to get the first
    drivers out of the kernel image. U5 needs 7a.

**Checking mode and fault injection** grow with the phases rather
than being one: ledger checks with phase 2, stop and start cycling
with phase 3, request and level checks with the queues, the DMA
checker with the DMA service, power cycling with 4a.

Phases 1–3 are worth doing even if modules were never built. They fix
the startup order by hand, silent missing devices, leaks, and incomplete
removal on unplug.

**Missing drivers** found by the survey (the class survey's "Driver
gaps by target machine") are not phases of this plan: each is written
against whatever the framework is when its turn comes, and written
after phase 1 it is written once.

