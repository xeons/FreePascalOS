# Device classes (kernel)

<!-- summary: what migration phase 3b built: one class device registry tied to device nodes and the ledger (holds across a restart, claim back and replay, rundown, events, /dev/devices' list, describe and set), and the classes on it with Linux's names and units: power supplies, thermal zones, cooling devices, hardware monitors, lights with triggers, sensors, radio switches, Type-C connectors, the SCSI command layer, card hosts and memory cards, entropy sources; the programs that read them, the tests -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

The design is [driver-framework.md](driver-framework.md) (phase 3b in
[driver-framework-status.md](driver-framework-status.md)); the survey
of what each class needs is
[driver-framework-classes.md](driver-framework-classes.md). This note
describes what exists. Each class shows what Linux's class of the same
name shows in sysfs: the same attribute names, units and words, so a
reader of Linux's ABI documentation reads these too.

## The class device registry

`Io.ClassDevices` keeps one table (`Io.ClassDeviceTable`, 192 slots) of
every class device of the newer classes, by class, device node and
name. A class registers a device with `RegisterClassDevice(Node,
ClassKind, Name, KindText, Routines, ClassData, Claimed)`; its routines
are `Describe` (its attributes into a `TClassAttributeList`), `Store`
(one writable attribute), `Replay` and `Release`. What every class gets
from it:

- **Ownership.** The registration is a `DeviceLedgerClass` entry in its
  node's ledger, given back when the device is taken away, so a driver
  that forgets to unregister shows in the ledger check.
- **Holds** (`Io.DeviceClassHolds`, the same hold as disks and network
  adapters). A node whose driver stops for a restart or a rebind keeps
  its class devices: flagged `ClassDeviceHeld`, their last state served,
  what clients set kept. The driver started again registers the same
  class and name and gets the device back (`Claimed`; the same
  identifier and number), and the class replays what was set (the
  charge end threshold, a light's trigger and brightness, a radio's soft
  block). An unbind marks them failing; whatever no driver claimed when
  the node settles goes.
- **Rundown.** Describing a device or setting one of its attributes
  counts as busy; a hold or a removal waits for those calls.
- **Names and events.** Names are the class's own (`BAT1`,
  `thermal_zone0`, `hwmon2`, `rfkill1`, `iio:device0`, `port0-partner`,
  `0:0:0:0`, `mmc0:aaaa`); `NextClassDeviceNumber` gives Linux's lowest
  free number. Arrival, removal and changes are device events 26 to 28
  (`DeviceEventClassDevice*`) with the class device's identifier.
- **The user interface.** `/dev/devices` (ABI 6) lists class devices
  (`ControlDevicesListClassDevices`, by class or node, paged by
  identifier), describes one (`ControlDevicesDescribeClassDevice`,
  attributes paged, each an integer or a text with its flags), and sets
  a writable attribute (`ControlDevicesSetClassAttribute`). Writable
  attributes need root unless the class marks them
  `ClassAttributeAnyoneWrites` (rfkill's, as uaccess gives the seat's
  user `/dev/rfkill`). Userland reads them through `Sys.ClassDevices`.

Class devices without a node (a USB keyboard's lights, the radio
switches of Wi-Fi and Bluetooth, the SCSI devices of usb-storage, the
processor's random generator) are the system's: no holds apply, their
driver registers them again after a restart.

## Power supplies

`Io.PowerSupplies` with `Io.PowerSupplyProperties`: Linux's
`power_supply` class. A supply has a type (`Battery`, `Mains`, `USB`,
...), its properties in Linux's names and units (µV, µA, µWh, µAh,
seconds, tenths of a degree; `status`, `capacity_level`,
`charge_behaviour` in Linux's words), extensions a second driver adds
(cros-charge-control's `charge_control_end_threshold` on the
Framework's battery), and the settings kept across a restart. A change
is an event when Linux's `power_supply_changed` would matter to a
program (status, presence, online, capacity), not on every voltage
reading. `SummarizeSystemPower` is `power_supply_is_system_supplied`
(no system supply at all: a desktop, supplied).

On it: the ACPI batteries and AC adapters (`Power.AcpiSupplies`; `_BIX`
or `_BIF` and `_BST`, the technology from the battery type), the
Framework's USB-C ports (`cros-usbpd-charger`, `CROS_USBPD_CHARGERn`
with `usb_type` from the PD contract). Programs read power through the
class (`Sys.PowerSupplies`): the battery tray and its pop-up, the
Settings power page (the charge threshold) and `powerstat`.

## Thermal zones, cooling devices and hardware monitors

`Io.ThermalClass`: `thermal_zoneN` (type, temperature, policy, the trip
points `trip_point_N_type`, `_temp`, `_hyst` as Linux's
`thermal_sysfs`) and `cooling_deviceN` (type, `max_state`,
`cur_state`) for the ACPI thermal zones and fans (`Power.ThermalZones`,
`Power.Cooling`).

`Io.HardwareMonitors` with `Io.HardwareMonitorChannels`: `hwmonN` with
a name and channels in Linux's names (`temp1_input` in millidegrees,
`fanN_input` in RPM, `inN_input` in mV, `currN`, `powerN`, `pwmN`;
`_label`, `_max`, `_crit`), voltages counted from 0 and the rest from
1. On it: `k10temp` (AMD Zen: Tctl from SMN 0x59800 with the Tctl
offset, the Tccd sensors), `coretemp` (Intel: the package sensor from
`IA32_PACKAGE_THERM_STATUS` against TjMax), `cros_ec` (the Framework
EC's fans and temperatures) and `nvme` (the health log's composite and
sensor temperatures).

## Lights

`Io.Lights` with `Io.LightTriggerRules`: Linux's `leds` class.
`NAME::function` names, `brightness` and `max_brightness`, `trigger` in
Linux's form (every trigger listed, the current one in brackets;
writing one selects it, writing a brightness of 0 turns the trigger
off), `brightness_hw_changed` where the hardware changes it. The
triggers, run by one thread: `none`, `kbd-capslock`, `kbd-numlock`,
`kbd-scrolllock`, `audio-mute`, `audio-micmute`, `rfkill-any`,
`rfkill-none`, `mmc0`, `panic`, `disk-activity`, `disk-read` and
`disk-write` (ledtrig-disk's one-shot 30 ms blink) and each power
supply's `-charging-or-full`, `-charging`, `-full`,
`-charging-blink-full-solid` and `-online`. On it: the keyboard
backlights (`chromeos::kbd_backlight`, the QMK keyboards'), and every
USB keyboard's lock lights (`KEYBOARD::numlock`, `::capslock`,
`::scrolllock` with input-leds' default triggers).

## Sensors

`Io.Sensors`: IIO devices as `iio:deviceN` (`name`, `in_<channel>_raw`,
`in_<channel>_scale`, `sampling_frequency`, and this kernel's
`readings` and `reading_age_ms`), held across a driver's restart. On
it: the HID ambient light sensor (`als`, channel `illuminance`, scale
0.001 lux), through `Io.AmbientLight` for the display's automatic
brightness.

## Radio switches

`Io.RadioSwitches`: rfkill. Each switch is `rfkillN` with Linux's
`name`, `type` (`wlan`, `bluetooth`, `wwan`, ...), `index`, `soft`,
`hard`, `state`, `hard_block_reasons` and `persistent`. Blocks per type
and for `all` are kept for radios that come later, as rfkill's global
state; the `rfkill` control device has one `<type>_soft` attribute
each. The `rfkill-any` and `rfkill-none` light triggers follow them. On
it: every Wi-Fi adapter (`phyN`; its hardware switch is the hard block)
and the Bluetooth controller (`hci0`; blocked, it powers off and
refuses to power on). Airplane mode blocks `all`; the `rfkill` command
lists, blocks and unblocks.

## Type-C connectors

`Io.TypecConnectors`: Linux's `typec` class. Ports `portN` with
`data_role` and `power_role` in the bracket form, `port_type`,
`vconn_source`, `power_operation_mode`, `orientation`,
`preferred_role`, the USB Type-C and PD revisions; a partner
`portN-partner` (`accessory_mode`, `supports_usb_power_delivery`,
`usb_mode`, the contract's voltage, current and power), a cable
`portN-cable` (`type`, `plug_type`) and alternate modes
`portN-partner.M` (`svid`, `mode`, `active`, `description`). On it: the
Framework's ports from cros-ec (the usbpd cell, from the EC's power
info, PD control version 2 and the mux state). No UCSI driver exists.

## The SCSI command layer

`Io.ScsiSense` decodes sense data in the fixed and descriptor formats
(deferred errors included) and decides as Linux's midlayer does
(`scsi_check_sense` and `scsi_io_completion_action`): succeed, retry,
retry after a delay, fail, or recover. `Io.ScsiDevices` shows each
logical unit as `H:C:T:L` with Linux's attributes (`type`, `vendor`,
`model`, `rev`, `scsi_level`, `removable`, `state`,
`iorequest_cnt`, `iodone_cnt`, `ioerr_cnt`) and the last sense. On it:
usb-storage's Bulk-Only transport (REQUEST SENSE after a failed
command, the disposition instead of its own retry rule) and AHCI's
ATAPI drives (a failed packet recovers the port, then REQUEST SENSE).
No UAS driver exists.

## Card hosts and memory cards

`Io.MemoryCards` with `Io.MmcCardRegisters`: `mmcN` hosts (`driver`,
`clock`, `bus_width`, `timing`, `signal_voltage`) and their cards as
`mmcN:RRRR` with sd.c's attributes (`type`, `name`, `manfid`, `oemid`,
`serial`, `date`, `hwrev`, `fwrev`, `cid`, `csd`, `scr`, `size`)
decoded from the CID. On it: SDHCI's PCI, platform and `sdhci-brcmstb`
slots. The SD protocol itself is still in `Drivers.Sdhci.Card`; it is
not yet an mmc core behind host operations.

## Entropy sources

`Io.EntropySources`: hw_random. Each source has a quality (0 to 1024,
Linux's `quality`); the `hwrng` thread reads the current one and
credits `bytes * 8 * quality / 1024` bits to the pool
(`Kernel.Random.AddHardwareRandomness`), every 100 ms until the pool is
ready and every 60 s after. The best source is current unless one is
chosen (`rng_current`); the `hwrng` control device shows
`rng_available`, `rng_selected`, `rng_quality`, `entropy_avail`,
`poolsize` and `crng_ready`. The pool counts its entropy: the
processor's generator at boot credits it all (Linux's `trust_cpu`), the
firmware's `rng-seed` its length (`trust_bootloader`). On it: the
processor's generator (`rdseed` or `rdrand`, `rndrrs` or `rndr`),
`virtio-rng` and the Pi's `iproc-rng200`.

## Device Manager and devices

`Devices.ClassDeviceNodes` puts each class device under the node that
published it (or under "Device files and interfaces" without one), in
its class's group of the By type view, with its attributes as
properties; a held one says so. Recordings keep them (`classes.bin`,
`class-N.bin` in the device manager folder), so `devices --from` and
the tests read them back.

## Tests

`make device-classes-test` (host) checks the table's claim back,
parking and settling, attribute paging, power supply names, words and
summary, hwmon channel names, the light triggers, sense decoding and
dispositions, and the SD registers.

`make device-classes-qemu-test` boots QEMU with tools/AcpiPowerTest's
batteries and thermal zones, a USB stick, an empty CD drive on AHCI, an
SD card on sdhci-pci and virtio-rng, and checks through `devices` that
each is a class device with its attributes: the supplies and zones in
Linux's units, the stick's and the CD's INQUIRY (the CD's empty tray
read through REQUEST SENSE: Not Ready, Medium not present), both SCSI
devices under their controller's or interface's node, `mmc0` and its
card's CID fields, virtio-rng's bytes credited next to the processor's
generator. The battery tray test reads the supplies through the class
(the level rounded as Linux's ACPI battery driver rounds it), and the
driver rebind test restarts the drivers on the classes (ACPI batteries,
thermal, SDHCI, AHCI, usb-storage) with nothing left in the ledger.

## What phase 3b found

- **One registry, not one per class.** Every class needs the same
  things from the node (holds, ledger, rundown, events, the user
  interface); a table by class, node and name gives them once, and a
  class is its attributes and its setters.
- **Drivers push readings.** A class device that asked its driver on
  every read would call into a stopped driver while held; drivers
  report values and the class serves the last ones.
- **Some devices have no node.** USB keyboards' lights, Wi-Fi and
  Bluetooth radios and usb-storage's logical units are registered by
  code that has no device node of its own; they are the system's
  until those drivers' nodes reach them.
