# Device classes (kernel)

<!-- summary: what migration phase 3b built: one class device registry tied to device nodes and the ledger (holds across a restart, claim back and replay, rundown, events, /dev/devices' list, describe and set), and the classes on it with Linux's names and units: power supplies, thermal zones, cooling devices, hardware monitors, lights with triggers and multicolor lights (cros-ec LEDs), sensors, radio switches, Type-C connectors (UCSI over ACPI, cros-ec), the SCSI command layer, card hosts and memory cards over the mmc core, entropy sources; the programs that read them, the tests -->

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

Class devices are registered under the node of the device they belong
to, so holds apply across that driver's restart: a USB keyboard's lock
lights under its HID interface's node (registered once when the
keyboard comes, taken away when it stops), the Wi-Fi radio switch under
its adapter's node, Bluetooth's under its USB interface's, the SCSI
devices under their AHCI controller's or USB interface's. Only the
processor's random generator has no node: it is the system's.

A restarted driver's records come back whole: a Type-C port's record is
freed when its driver takes it away (the class keeps a copy of each
held part's last state), and a SCSI host asks for its number by its
node and key (`AllocateScsiHostFor`: the AHCI port number, the USB
interface number), so an AHCI or usb-storage restart keeps each logical
unit's `H:C:T:L`.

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
`NAME::function` names, `brightness` and `max_brightness`, `trigger`
(the current one only, not Linux's bracketed list of all; writing one
selects it, writing a brightness of 0 turns the trigger off),
`brightness_hw_changed` where the hardware changes it. Multicolor lights
(`Io.LightColors`, led-class-multicolor) have `multi_index` and
`multi_intensity` (each part's level is brightness times intensity over
max_brightness, rounded to the closest); a light can have a hardware
trigger of its own (led_hw_trigger_type), activated once and then left
to the hardware. The
triggers, run by one thread: `none`, `kbd-capslock`, `kbd-numlock`,
`kbd-scrolllock`, `audio-mute`, `audio-micmute`, `rfkill-any`,
`rfkill-none`, `mmc0`, `panic`, `disk-activity`, `disk-read` and
`disk-write` (ledtrig-disk's one-shot 30 ms blink) and each power
supply's `-charging-or-full`, `-charging`, `-full`,
`-charging-blink-full-solid` and `-online`. On it: the keyboard
backlights (`chromeos::kbd_backlight`, the QMK keyboards'), and every
USB keyboard's lock lights (`KEYBOARD::numlock`, `::capslock`,
`::scrolllock` with input-leds' default triggers), and cros-ec's lights
(`Drivers.ChromeEcLeds`, leds-cros_ec, the `cros-ec.led` cell with
EC_FEATURE_LED): each LED id EC_CMD_LED_CONTROL answers becomes
`chromeos:<colour or multicolor>:<function>` (charging, power, adapter,
left, right, ...) with the `chromeos-auto` hardware trigger as its
default.

## Sensors

`Io.Sensors`: IIO devices as `iio:deviceN` (`name`, `in_<channel>_raw`,
`in_<channel>_scale`, `sampling_frequency`, and this kernel's
`readings` and `reading_age_ms`), held across a driver's restart. On
it: the HID ambient light sensor (`als`, channel `illuminance`, scale
0.001 lux), through `Io.AmbientLight` for the display's automatic
brightness; and the HID 3D accelerometers and gravity vectors
(`accel_3d`: channels `accel_x`, `accel_y`, `accel_z`, one shared
`in_accel_scale` as Linux's `shared_by_type`, in m/s^2 per raw unit,
e.g. `0.009806650` for thousandths of g; `gravity`: `gravity_x` to
`gravity_z` and `in_gravity_scale`, IIO_GRAVITY's names). An
accelerometer also has `in_accel_mount_matrix` (`in_gravity_mount_matrix`
for a gravity vector; IIO's text, `1, 0, 0; 0, 1, 0; 0, 0, 1`),
this kernel's `mount_matrix_source` (`hwdb`, `mount-matrix`, `ROTM` or
`default`) and, when the machine's hwdb entry says `ACCEL_LOCATION=base`,
`label` `accel-base` (none: the display's, as Linux's readers take it).
I2C accelerometers (`Drivers.I2cAccelerometers`: bmc150's, kxcjk-1013's
and mxc4005's ACPI IDs) register with Linux's IIO names (the bmc150
chip's, `mxc4005`, else `i2c-<HID>:00`), `accel_x` to `accel_z` and
their chip's scale, the sampling frequency, `ROTM` (`ROMS`/`ROMK` for a
BOSC0200 pair) or `mount-matrix`, and Linux's labels; acer-wmi's BST0001
is `Acer BMA150 accelerometer`. See laptop-platform.md, "Motion
sensors". A user-mode driver may publish
up to four sensors through one relay (`Relay.SensorClass`): each
reading carries the name it was published with (a second of a type as
`accel_3d-2`, registered as `accel_3d`). Two sensors of one name on one
node are two devices; only a held one is claimed back by its name.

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
`portN-partner.M` (`svid`, `mode`, `active`, `description`).
`power_operation_mode` has Linux's `1.5A` and `3.0A` too. On it:

- **UCSI over ACPI** (`Drivers.UcsiAcpi`, ucsi_acpi.c, with the
  protocol in `Io.UcsiProtocol`, ucsi.c): a present PNP0CA0 device
  (USBC000) with a `_DSM`. Its mailbox is its memory range, mapped
  write-back (`MapPlatformMemoryWriteBack`, Linux's
  `memremap(MEMREMAP_WB)`): it is RAM shared with the firmware, not
  registers; uncached mappings stay for real MMIO. (The AML maps the
  same page uncached; the processors' self-snoop keeps the two
  coherent.) `_DSM` revision 1, function 1 after CONTROL is written,
  function 2 before VERSION is read and in PPM_RESET's polling; a failed
  `_DSM` fails the operation. Commands complete by notification, as
  ucsi_sync_control_common: the device's Notify reads CCI as the
  mailbox has it, notes the connector it names and wakes the waiting
  `ucsi` thread, which then reads CCI (no refresh) and MESSAGE_IN, ten
  seconds at most. There is no polling otherwise, as on Linux. The
  thread resets the PPM, reads GET_CAPABILITY and each connector's
  capability, status and alternate modes, enables the supported
  notifications, then on each connector change reads
  GET_CONNECTOR_STATUS (acknowledging the change), the partner's
  source PDOs (GET_PDOS) and alternate modes with the current one
  (GET_ALTERNATE_MODES, GET_CURRENT_CAM). Each connector is a port
  (roles from the partner type as ucsi.c, the contract from the RDO
  and the PDO it names, the revisions from the capability, orientation
  unknown as on Linux) and a `ucsi-source-psy-USBC000:00N` power
  supply with ucsi/psy.c's values. Linux's DMI quirk table lists only
  the LG gram (another set of operations); nothing for the Framework
  or the MSI GE76.
- **cros-ec** (`Drivers.ChromeEcTypec`, the usbpd cell: the EC's power
  info, PD control version 2 and the mux state), only when the firmware
  has the GOOG0014 device Linux's cros_ec_typec binds to. The Framework
  laptops have none: as on Linux their ports are UCSI's.

The MSI GE76's `\_SB.UBTC` (USBC000) has `_STA` 0, so it is not
enumerated and nothing binds, as on Linux.

The ports' and partners' alternate modes are registered from UCSI
(GET_ALTERNATE_MODES, GET_CURRENT_CAM, and SET_NEW_CAM when the PPM
allows overrides). They sit on the alternate mode bus, where the
DisplayPort alternate mode driver binds by SVID. That is described in
[usb-typec-displayport.md](usb-typec-displayport.md).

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
ATAPI drives (a failed packet recovers the port, then REQUEST SENSE),
and uas (the SENSE IU's sense data, the same disposition; transport
`uas`: driver-framework-status.md, "As built: the remaining items").

## Card hosts and memory cards

`Io.MemoryCards` with `Io.MmcCardRegisters`: `mmcN` hosts (`driver`,
`clock`, `bus_width`, `timing`, `signal_voltage`) and their cards as
`mmcN:RRRR` with sd.c's attributes (`type`, `name`, `manfid`, `oemid`,
`serial`, `date`, `hwrev`, `fwrev`, `cid`, `csd`, `scr`, `size`)
decoded from the CID. On it: SDHCI's PCI, platform and `sdhci-brcmstb`
slots, through the mmc core (`kernel/drivers/mmc`, see
[io.md](io.md)): each slot is an mmc host with SDHCI's operations, the
core brings the card up (`Drivers.Mmc.SdCard`) and the block driver
(`Drivers.Mmc.Block`) makes its disk and adds it to the classes.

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
the tests read them back. While a device of the Sensors group is chosen
(a sensor class device: an accelerometer's `in_accel_*_raw`, a thermal
zone) the Device Manager reads them again every 3 seconds, so its
readings show live.

## Tests

`make device-classes-test` (host) checks the table's claim back,
parking and settling, attribute paging, power supply names, words and
summary, hwmon channel names, the light triggers, sense decoding and
dispositions, the SD registers, the multicolor lights' reading and
components, and UCSI against a model PPM (the reset, a command and its
acknowledgement, not supported, a connector change seen during a
command, the capability and status decoding, a 20 V 3.25 A PD contract
in DisplayPort mode as port state and power supply values).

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
- **Some devices had no node.** USB keyboards' lights, Wi-Fi and
  Bluetooth radios and usb-storage's logical units were registered by
  code that had no device node of its own; each now finds the node of
  the device it belongs to (the interface's, the adapter's), which is
  what makes holds work for them.
