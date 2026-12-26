# Laptop platform

<!-- summary: system keys, backlight, lid and AC adapter, the Framework embedded controller, keyboard backlight, ambient light, USB-C ports, the Laptop page -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

What a laptop has besides its processor, disks and display: the keys for
volume and brightness, the panel's backlight, the lid and the power
adapter, an embedded controller that keeps the battery, the fans, the
temperatures and the USB-C ports, the keyboard's backlight and an
ambient light sensor. Suspend to idle, the Framework Laptop 16's only
sleep, is in [interrupts-acpi.md](interrupts-acpi.md#suspend-to-idle). The first machine it was written for is the Framework
Laptop 16 (AMD Ryzen 7040, Phoenix); nothing here needs it, and on a
machine without these parts every piece finds nothing and stays quiet.

## System keys

**Where they come from.** A keyboard's volume, media, brightness, sleep
and airplane mode keys are not in its boot keyboard report: they come in
HID reports of the Consumer page (0Ch: volume, mute, play/pause, stop,
previous, next, brightness 6Fh/70h, calculator 192h, browser keys 22xh)
and of the Generic Desktop page's System Control collection (81h power
down, 82h sleep, 83h wake, C6h the wireless radio button). The Framework
Laptop 16's keyboard and numpad modules (QMK, 32AC:0012 and 0014) send
them on interface 2 as reports 3 (system control: an 8-bit array
81h-83h), 4 (consumer control: a 16-bit array 1-2A0h) and 5 (the radio
button: one bit, Generic Desktop C6h); their Fn layer turns F1-F12 into
them (F1 mute, F2/F3 volume, F4-F6 media, F7/F8 brightness, F10 airplane
mode).

**Parsing** (`Drivers.HidControlReports`, plain, kept apart from the
keyboard and pointer parser `Drivers.HidReports`). Its own walk of the
report descriptor keeps every Input main item whose usages are on those
two pages: arrays (a usage range, or a list of usages), and bitmaps (one
bit per usage, variable items). `ReadHeldControls` gives the usages held
in one report; `ControlKeyCode` maps a usage to a key code. Descriptors
longer than the parser takes, reports shorter than their fields, array
indices outside the logical range and usages without a key all give
nothing; the host test fuzzes it (`make usb-descriptor-test`).

**Key codes.** The keys travel as ordinary key events (Abi
`TAbiInputEvent`, `InputEventKey`), with the codes a PS/2 keyboard's
set 1 extended (E0) scan codes give them, so a PS/2 laptop keyboard's
media keys would be the same keys: `KeyCodeMute` 120h, `KeyCodeVolumeDown`
12Eh, `KeyCodeVolumeUp` 130h, `KeyCodePlayPause` 122h, `KeyCodeStopMedia`
124h, `KeyCodePreviousTrack` 110h, `KeyCodeNextTrack` 119h,
`KeyCodeCalculator` 121h, the browser keys 132h and 165h-16Ah,
`KeyCodeMyComputer` 16Bh, `KeyCodeMail` 16Ch, `KeyCodePower` 15Eh,
`KeyCodeSleep` 15Fh, `KeyCodeWake` 163h. Those set 1 has no code for
come after `KeyCodeNoScanCode` (200h): `KeyCodeBrightnessDown` 201h,
`KeyCodeBrightnessUp` 202h, `KeyCodeAirplaneMode` 203h. They carry no
modifiers and no character.

**The driver** (`Drivers.UsbControlKeys`). The USB HID driver
(`Drivers.UsbHid`) parses a report descriptor's control fields when it
reads it; an interface with only control keys (the QMK modules'
interface 2 has a mouse and a programmable button collection too, but no
keyboard) is driven for its reports and gets an input source of its own.
Each report id's held usages are kept; a report sends a press for each
usage newly held and a release for each one let go. A resumed or removed
device releases what it held. Each press is logged:
`[input] control key Volume Up (usage 0C:00E9)`, and the HID summary line
names the reports (`..., control keys report 3 4 5`).

**On the desktop** (`Desktop.ShellKeys`, `Desktop.SystemKeyActions`).
The shell takes Volume Up/Down, Mute, Brightness Up/Down, the airplane
mode key, Sleep, Power, Calculator, Browser Home and My Computer as
hotkeys (with no modifiers), whatever window is active:

- volume: the default output by 5% (unmuting it), Mute toggles;
- brightness: `StepBacklightLevel` (below), through `CallSetBacklight`;
- airplane mode: the wireless service's radio (`WirelessRequestSetRadio`)
  off, or back on if it was off;
- Sleep: `SuspendComputer` (the session manager locks first if the user
  asked); Power: the Shut down question (`CarryOutPowerAction`);
- Calculator, Browser Home, My Computer: those programs.

Volume and brightness show a card above the middle of the taskbar for
1.5 s (`Desktop.LevelIndicator`: the name, the level as a bar and in
percent, or Muted; airplane mode shows On or Off). When it goes the
last level is kept (`SystemRequestSetVolume`, `SystemRequestSetBrightness`)
so a held key writes the settings once. The media keys are not taken:
they go to the active window, and the media player's key map always
maps them (`MediaPlayer.KeyMap.CommandFor`). The shell says `key volume
N`, `key brightness N`, `key airplane mode on|off`, `level NAME N`.

## The backlight

**Backends** (`Io.Backlight`). The system has one backlight level, 0 to
`BacklightLevelScale` (1000). Drivers that can set a panel's brightness
offer themselves with `RegisterBacklight(Name, Priority, Steps, Level,
SetLevel, Context)`: a native driver (`BacklightPriorityNative`, 20)
replaces the firmware's (`BacklightPriorityFirmware`, 10) whenever it
comes; an equal or lower one is logged and not used. The chosen one is
logged: `[backlight] using acpi-video (11 levels, now 60%)`.
`SetBacklightLevel` only notes the level wanted and wakes the Backlight
thread, which calls the backend at passive level with a 256 KiB stack
(ACPI's backend runs AML); so a caller at any level, the lid's handler
included, can set it. `SetBacklightBlanked` turns the light off without
forgetting the level (the lid); a failed set is logged the first three
times.

**ACPI video** (`Firmware.AcpiLaptopDevices`, `Power.Platform`). Every
device with `_BCL` and `_BCM` is a backlight output (the ACPI spec's
video extensions, appendix B). `_BCL` lists the AC level, the battery
level, then every level `_BCM` takes; `FirmwareLevelsFromList`
(`shared/BacklightLevels`) skips the first two, sorts and dedupes. The
system's scale is spread evenly over the levels (level N of K is
N * 1000 / (K - 1)), as Linux's acpi_video spreads its brightness
indices, so a key press always moves at least one firmware level.
`_BQC` (if there) gives the level at start; the first output with levels
is the one used (`[backlight] ACPI video output \_SB_.PCI0.GP17.VGA_.LCD_:
101 levels, 0-100`).

**AMD's panel** (`AmdGpu.Backlight`). When the AMD driver's display
stage has found the eDP panel (`amdgpu.stage` at the display stage or
higher; not the default), it offers `amd-dpcd` if the panel takes its
brightness over the DPCD (eDP's `EDP_GENERAL_CAPABILITY_2`, AUX
brightness), else `amd-abm` (DMCUB's ABM on the PWM pin) if DMCUB was
left running by the firmware; both through `SetAmdPanelBrightness` with
the level as 16 bits. Otherwise it logs that ACPI's backlight is left.

**Keys and the scale** (`StepBacklightLevel`). Up goes to the next
multiple of 100 (a tenth), down to the previous one; down stops at
`BacklightLowestKeyLevel` (1%), so the keys never leave the panel black.
The Display page's slider stops at 1% too. Host-tested in
`make laptop-platform-test`.

**Kept** (`SystemSettings.Platform`). The system settings service keeps
the level as `Display/Brightness` (0-1000) and sets it again at start.

## The lid and the AC adapter

**Found**: the lid switch (`PNP0C0D`, the node the `button` driver
has), up to two AC adapters (`ACPI0003`, the `ac` driver's), whether
the Framework controller's device (`FRMWC004`, or ChromeOS's
`GOOG0004`) is bound to `cros-ec-lpc` (`Io.AcpiCoreDrivers`,
[device-nodes.md](device-nodes.md), "ACPI"), and the backlight outputs
(still by walking the namespace for `_BCL`:
`Firmware.AcpiLaptopDevices.FindAcpiLaptopDevices`). `_LID` and `_PSR` are read at
start (`[lid] open at start`, `[ac] adapter online`) and again on their
Notify 0x80 (`Io.AcpiEvents.RegisterNotifyHandler`: the handler only
notes which and signals the Platform thread, since it runs while AML
does). On a machine with neither, the Framework controller's memory map
switch (`EC_SWITCH_LID_OPEN`) gives the lid, and its battery flags the
adapter.

**Events.** Each change is an input event of kind `InputEventSwitch`
(16): `Code` `InputSwitchLid` (`Value` 1 closed) or `InputSwitchAdapter`
(`Value` 1 online), from the platform's own input source; the display
server passes over kinds it does not know.

**The lid's action** (`CallSetPlatformControl`,
`PlatformControlLidAction`): `LidActionSuspend` (the default) suspends
the way the machine prefers (`Processes.Suspend.PreferredSuspendWay`: to
RAM when the firmware has S3 and does not ask for modern standby, to
idle otherwise, as on the Framework Laptop 16), and turns the backlight
off if that fails; `LidActionBlank` turns the backlight off;
`LidActionNothing` does nothing. Opening the lid turns the backlight
back on. Each closing is logged with what it did (`[lid] closed:
suspending to idle (lid action: suspend)`). The setting is kept as
`Power/LidAction` (nothing, blank, suspend). Suspended to idle, the
lid's Notify asks to wake (`Io.IdleWake`), and the wake counts only if
`_LID` then reads open (`SetIdleWakeCheck`): the controller's other
chatter sends the machine back to sleep.

**The power button** stays the kernel's (`Kernel.Startup.HandlePowerEvent`:
the ACPI fixed event or `PNP0C0C`'s Notify shuts the system down; while
suspended to idle it only wakes the machine); a keyboard's Power key
(System Control 81h) is the desktop's, which asks.

## The Framework embedded controller

**Which controller.** The Framework Laptop 16 and the AMD Framework
Laptop 13 have a Nuvoton NPCX controller running ChromeOS EC firmware
(Framework's fork, `lotus` on the 16); it speaks the ChromeOS EC host
command protocol over LPC. Linux's cros_ec_lpc drives it with the quirk
`CROS_EC_LPC_QUIRK_REMAP_MEMORY`: its memory map is at I/O E00h, not the
usual 900h. The Intel Framework Laptop 13s have a Microchip MEC
controller instead, reached through its EMI ports and an AML mutex
(`ECMT`) shared with the firmware; that one is not driven.

**Found safely** (`Drivers.FrameworkEc.StartFrameworkEc`). No port is
touched unless SMBIOS's system manufacturer (type 1) is "Framework".
Then the memory map is read (reads only) at E00h, else 900h, and must
hold the "EC" signature at 20h and the host command protocol 3 flag
(27h); then `EC_CMD_HELLO` (01h) must answer its input plus 01020304h.
Only then is anything else sent. Each step that fails is logged and
leaves the controller alone: `[ec] Framework machine (Laptop 16 (AMD
Ryzen 7040 Series)): ChromeOS EC memory map at 0xE00, ACPI device
present`.

**The protocol** (`Drivers.ChromeEcCommands`, plain; `Drivers.ChromeEcLpc`,
the transport). A version 3 request is an 8-byte header (struct
version 3, a checksum byte making the whole packet sum to zero, the
command, its version, the parameter length) and the parameters, written
at 800h; `EC_COMMAND_PROTOCOL_3` (DAh) is written at 204h; the status
port 204h is polled until its busy bits (06h) clear, 250 us first, then
every millisecond up to a second; the result is read at 200h, then the
answer's header and data at 800h, checked (version 3, length within
what the caller has room for, checksum). The constants and layouts
come from ChromeOS's `ec_commands.h` (BSD-3-Clause), Framework's
additions from their EC sources; Linux's driver only for behaviour. The
transport takes its port, sleep and clock routines as procedure
variables (`TEcPorts`), so the host test plays a controller.

**What it gives** (`PollFrameworkEc`, every 5 s on the Platform thread):

- `EC_CMD_GET_VERSION` (02h): both images' versions and which runs
  (`[ec] firmware: read-only lotus_v3.0.3-..., read-write ...`);
- the battery from the memory map (40h-7Fh): voltage, rate, remaining,
  design and last full capacity, cycle count, flags (AC present,
  charging, discharging), model and chemistry. When ACPI lists no
  battery, `CallListBatteries` lists this one (`embedded controller`,
  mAh); otherwise ACPI's is listed and the controller's figures add the
  health (last full against design) and the cycles;
- the temperatures (00h-0Fh, 18h-1Fh with thermal version 2: Kelvin -
  200; not present, error, not powered and not calibrated told apart)
  and their names (`EC_CMD_TEMP_SENSOR_GET_INFO`, 70h);
- the fans (10h-17h: rpm, FFFFh none, FFFEh stalled);
- the lid switch (30h, bit 0).

**Controls** (`CallSetPlatformControl`, root only; the settings service
asks for the others):

- the charge limit: Framework's `EC_CMD_CHARGE_LIMIT_CONTROL` (3E03h:
  mode, maximum, minimum; mode 2 sets, 8 reads, 1 disables). 50-100%;
  100 disables the limit. The controller forgets it without power, so
  the service sets `Power/ChargeLimit` again at every start
  (`[battery] charge limit (embedded controller): 80%`, and `charge
  limit set to 80% (the controller reads back 80%)` when set);
- the fans' duty: `EC_CMD_PWM_SET_FAN_DUTY` (24h, version 0: every fan)
  0-100%, or back to automatic (`EC_CMD_THERMAL_AUTO_FAN_CTRL`, 52h).
  Manual duty is never kept: each boot starts automatic.

## The keyboard backlight

`Io.KeyboardBacklight` keeps every keyboard light drivers register and
sets them together in percent; the level set is kept as the one wanted,
so a light registered later (a keyboard module put in) gets it at once,
and a light whose device was reset (after a suspend) gets it again at
the next refresh. The keyboards' own keys change their level without
telling (Fn+Space on the 16, handled in the module's firmware: no key
event reaches the system), so the Platform thread reads them back every
5 s; the first light's level is the one shown.

**The Framework Laptop 16's modules** (keyboard 32AC:0012, macropad
32AC:0014, numpad) run QMK. `Drivers.QmkKeyboardBacklight` takes a
Framework (vendor 32AC) HID interface before the HID driver does when
its report descriptor is QMK's raw HID collection (usage page FF60h,
usage 61h) with an interrupt IN and an interrupt OUT endpoint. VIA
requests (`Drivers.QmkVia`, plain, host tested; QMK's
`quantum/via.h`, GPL-2.0-or-later) are 32 bytes out, the answer 32
bytes in (100 ms at most): the protocol version (01h), then the
brightness (custom get 08h, value 1) of the RGB matrix (channel 3), the
LED matrix (5) and the backlight (1) in turn; the first that answers is
the module's light (`[kbd-light] QMK keyboard 32AC:0012: VIA protocol
12, RGB matrix brightness 39%`). Setting is custom set (07h), never
saved (no VIA save, no EEPROM writes, never the keymap or bootloader
commands).

**The embedded controller's** (`Drivers.FrameworkUsbPorts`, the
Framework Laptop 13's): only if `EC_CMD_GET_CMD_VERSIONS` lists both
`EC_CMD_PWM_GET_KEYBOARD_BACKLIGHT` (22h) and `PWM_SET` (23h) and the
get says the backlight is there; otherwise `[kbd-light] the embedded
controller has no keyboard backlight commands`.

Set by `PlatformControlKeyboardBacklight` (0-100) through the settings
service (`SystemRequestSetKeyboardBacklight`, 28, anyone's), kept as
`Keyboard/Backlight` and given again at every start; the Laptop page has
a slider.

## The ambient light sensor

The Framework Laptop 16's sensor is a HID sensor hub in its embedded
controller, on I2C: `\_SB_.I2CA.ECSH` (`FRMW0003`, 32AC:001B, polled
every 10 ms: no attention line). `Drivers.HidSensors` (plain, host
tested with the real 296-byte report descriptor) finds an ambient light
sensor (application collection 0x200041 on usage page 20h) in the field
table: the feature report's connection type, reporting state, power
state, sensor state, report interval, sensitivity, maximum and minimum,
and the input report's sensor state, event and illuminance (usage
04D1h, with its unit exponent). The power and reporting states are
written as Linux's `_hid_sensor_power_state` writes them for every
sensor: the selector's index plus 1 (`hid_sensor_parse_common_attributes`
forces `logical_minimum` to 1), so D0 2 and "all events" 2 on the
Framework's hub (minimum 0), D4 6 and no events 1 to turn it off.
Until 2026-12 this driver wrote the index plus the field's minimum (D0
1), which the Framework hub took; the Linux values need a recheck on
the Framework Laptop 16 itself.

`Drivers.HidAmbientLight`, on the I2C-HID device's thread: the feature
report read (GET_REPORT, the hub's own values kept), power D0,
reporting on, 250 ms, written (SET_REPORT), read back and logged
(`[light] \_SB_.I2CA.ECSH: ambient light sensor (report 3): on, every
250 ms, state ready`); each input is a reading in thousandths of a lux
for `Io.AmbientLight` (the first few and every change of a tenth logged:
`[light] 312 lux`). Suspending turns it off; resuming on again.

**Automatic brightness** (`PlatformControlAutoBrightness`, off by
default; the Display page's "Adjust brightness to the light", kept as
`Display/AutoBrightness`): every second the Platform thread filters the
reading (a quarter of the way each time) and maps it on a curve
(`shared/AmbientBrightness`: 0 lux 5%, 10 lux 15%, 50 lux 30%, 200 lux
50%, 500 lux 65%, 1000 lux 80%, 3000 lux and up 100%), moving the
backlight at most 5% a second and not for less than 5%; a level the
person set since (by the keys or the slider) becomes an offset from the
curve (at most 50%), so their choice is kept relative to the light.

## Motion sensors

A convertible's accelerometers come from the same HID sensor hub
driver (`hid-sensor-hub`, dual mode: the user-mode package by default,
`Drivers.HidAccelerometer` in kernel mode), after Linux's
hid-sensor-hub, hid-sensor-accel-3d and `iio/common/hid-sensors`.

**Finding them** (`Drivers.HidSensors`, host tested with synthetic
descriptors in `tools/LaptopPlatformTest/LaptopMotionTests.pas`): every
physical or application collection on the sensor page is a sensor, as
`sensor_hub_probe` makes one cell `HID-SENSOR-%x` each
(`ListHidSensorCollections`). An accelerometer (0x200073) or gravity
vector (0x20007B) has its X, Y and Z inputs (0x453 to 0x455) and the
common properties `hid_sensor_parse_common_attributes` reads: report
interval (0x30E), reporting state (0x316), power state (0x319),
sensitivity (absolute 0x30F or relative 0x311, else the data field's
`0x1000 | 0x452` modifier), report latency (0x31B), and the input's
sensor state and event. A field belongs to a sensor by its physical or
application collection, as `sensor_hub_input_get_attribute_info`
matches them. The scale is `hid_sensor_format_scale`'s: the axes' unit
(none: g, so 9.80665; 0x11E0 m/s^2: 1; 0x1A g) times ten to the unit
exponent, as `in_accel_scale` (`0.009806650` for thousandths of g).

**Turning one on**: the feature report read (GET_REPORT), power state
D0 and reporting "all events" written as Linux's
`_hid_sensor_power_state` writes them: the selector's index plus 1,
whatever the field's logical minimum (`hid_sensor_parse_common_attributes`
forces `logical_minimum` to 1: hubs made for Windows count their named
arrays from 1). On the Acer Spin's hub (minimum 0, six power states)
that is D0 2, all events 2, and D4 6 and no events 1 to turn it off;
`hid_set_field` checks no range for an unsigned field (the ambient light
sensor is written the same way). The hub's own report interval kept (Linux writes one only once a client
sets `sampling_frequency`), read back and logged:
`[accel] \_SB_.PCI0.I2C5.SHUB: accel_3d (report 1): on, every 16 ms,
sensitivity 0.050000, state ready`. The sensor stays on and each input
report is a reading, whatever its sensor state field says (Linux's
`accel_3d_capture_sample` does not look at it; a hub counting from 1
would send Ready as "not available") (Linux keeps it off under runtime PM until read and
then asks for one with a synchronous GET_REPORT). Suspending turns it
off.

A gravity vector's channels are `gravity_x` to `gravity_z`
(`in_gravity_x_raw`, `in_gravity_scale`), as hid-sensor-accel-3d's
`gravity_channels` are IIO_GRAVITY. A hub with two accelerometers has
two `accel_3d` devices, as on Linux (the user-mode driver publishes
the second as `accel_3d-2` so its readings are told apart; the relay
registers it as `accel_3d`).

**Mount matrix and place** (`Io.SensorPlacement`, for both
builds): systemd's `60-sensor.hwdb` entries for `HID-SENSOR-200073`
(`Io.SensorMountMatrix`, its table copied from the hwdb file, MIT-0)
matched against the SMBIOS system vendor, product, board and SKU as
udev's `dmi:` modalias (spaces dropped); else the hub's ACPI device: a
`mount-matrix` `_DSD` property (nine strings, `iio_read_mount_matrix`)
or a `ROTM` method (three strings of -1, 0 and 1,
`iio_read_acpi_mount_matrix`); else the identity. Linux's
hid-sensor-accel-3d registers neither: there udev puts the hwdb's
`ACCEL_MOUNT_MATRIX` in the environment for iio-sensor-proxy. Here the
kernel does it (no udev; SMBIOS is root's), as `in_accel_mount_matrix`
with `mount_matrix_source`. `ACCEL_LOCATION=base` becomes the IIO
`label` `accel-base`; none is the display's.

**The Acer Spin SP111-31** (hub `\_SB_.PCI0.I2C5.SHUB`, MSFT1234,
HID 6243:0001, 730-byte descriptor): one accelerometer, report 1, in a
physical collection with no application collection around it (16-bit
signed axes, exponent -3, no unit: thousandths of g), and a custom
sensor (0x2000E1, report 2: three signed values and three angles of 0
to 360). The custom sensor has no LUID property, so Linux binds
hid-sensor-custom (raw fields in sysfs, no IIO device) and so does
nothing here: it is named in the log (`sensor HID-SENSOR-2000e1
(application collection N): custom: Linux's hid-sensor-custom ... not
used`). The hub's ACPI device has no `_DSD`, `ROTM` or `_ONT`, and the
hwdb has no entry for the machine (board `Ironhide_AP`): the identity,
the accelerometer the display's, as on Linux. With one accelerometer
there is no hinge angle: the hinge needs a base and a display
accelerometer (worked out by the display server when both are there).

**Tablet mode** comes from intel-vbtn (`INT33D6`, `VGBS`) as the
tablet-mode switch (`InputSwitchTabletMode`). `Io.InputEvents` keeps
every switch's last value and tells it to the next program that opens
`/dev/events` before any other event (evdev gives the state at open
through `EVIOCGSW`), so a convertible folded before the display server
starts is a tablet to it. The value is kept and replayed under the
ring's lock (a switch moving while a reader opens comes after the
replay), and forgotten when the driver that set it stops
(`ForgetPlatformKeys`: intel-vbtn, soc-button-array, acer-wmi), as
Linux's switch state goes with its input device. A switch of it that
was on is then told off to the reader there is (a last event of 0,
`Io.SwitchStates`, host tested): on Linux the switch device vanishes
and GNOME and iio-sensor-proxy take tablet mode as off, so here the
display server leaves tablet mode and turns the screen back.

**Compared with Linux after the fact** (a separate reviewer, against
Linux 7.3.7's hid-sensor-hub.c, hid-sensor-attributes.c,
hid-sensor-trigger.c and hid-sensor-accel-3d.c, the host's
60-sensor.hwdb and 60-sensor.rules): the collection listing, the
field-to-sensor matching, the unit table and `adjust_exponent_nano`,
`convert_from_vtf_format`, the sensitivity's fallback to the
`0x1000 | 0x452` modifier, the scale text, the power and reporting
values and the hwdb entries (all 26 `HID-SENSOR-200073` lines, matched
as udev's `dmi:` globs) match. Fixed then: readings no longer dropped
by sensor state; a gravity vector's channels named as IIO_GRAVITY's; a
hub's second accelerometer no longer taking the first's IIO device;
the switch replay's ordering and a gone device's switches. Kept
differences: the sensor stays on (Linux powers it under runtime PM
only while read); one SET_REPORT carries both states (Linux sends one
per field, ending at the same report); the hub's ACPI `mount-matrix` or
`ROTM` is used when the hwdb has nothing (Linux's hid-sensor-accel-3d
reads neither, so there the identity); `ACCEL_LOCATION=base` becomes
the IIO label (udev gives it iio-sensor-proxy as a property); no
`in_accel_offset`, `in_accel_hysteresis` or buffer; a physical
collection's power state is not required (Linux fails the probe
without one); ROTM rows with more than three numbers are refused
(Linux's `sscanf` reads the first three). The display server turns the screen only in tablet
mode (display.md, "Screen rotation").

## USB-C ports

`Drivers.FrameworkUsbPorts` asks the Framework controller with
questions only (`Drivers.ChromeEcPowerDelivery`, plain, host tested;
ChromeOS's `ec_commands.h`, BSD-3-Clause): `EC_CMD_GET_CMD_VERSIONS`
(08h, version 1) first for every command used, so none the controller
does not list is sent; `USB_PD_PORTS` (102h); per port
`USB_PD_POWER_INFO` (103h: role, charger type, voltage now, current
limit, maximum power), `USB_PD_CONTROL` (101h) in its question form
(the port, then "no change" for role, mux and swap; the highest version
both know, up to 2: the state machine's name, data role) and
`USB_PD_MUX_INFO` (11Ah: USB, DisplayPort, USB4, Thunderbolt). At start
`[usb-c] 4 ports (embedded controller; power info yes, control v2, mux
yes): port 0 nothing; port 1 sink 20000 mV 3250 mA (65000 mW, PD
charger) SNK_READY charging; ...`, then every 5 s, a line for each port
that changed. `CallGetPlatformState` carries each port (`TAbiUsbCPort`)
and the chargers' power now; the Laptop page and `powerstat` show them.

## ACPI-WMI

**The bus** (`Drivers.AcpiWmi`, Linux's drivers/platform/wmi/core.c).
`acpi-wmi` binds every `PNP0C14` device. Its start evaluates `_WDG`, a
buffer of 20-byte GUID blocks (`Firmware.WmiGuidBlocks`: the GUID, the
object id or notify id, the instance count, the flags expensive 1,
method 2, string 4, event 8), and makes each block a function sub-node
`acpi-wmi.block` named by its GUID, with the identifier `wmi:GUID`
(Linux's modalias) and the properties `wmi.instance-count`, `wmi.flags`
and `wmi.notify-id`. As `parse_wdg` and `wmi_create_device`: a block with
no instances is left out; a method block needs `WMxx`, a data block
`WQxx` (called without an argument for instance 0 when it is not a
method or takes none; `WSxx` makes it settable); an event block without
`_WED` has no event data; a GUID listed already makes the later block
duplicated. Each block is logged:
`[wmi] \_SB_.ATKD 97845ED0-4E6D-11DE-8A39-0800200C9A66 method NB instances 1`.

**Drivers of blocks** (`Drivers.WmiBlocks`). `RegisterWmiDriver` binds
blocks by GUID (`WmiGuidMatch`, rank vendor-device); a driver that is not
`NoSingleton` declines a duplicated GUID (`wmi_dev_probe`). Starting
enables the block (`wmi_device_enable`: an event block's `WExx(1)`, an
expensive data block's `WCxx(1)`; a missing method is no error),
stopping disables it. `WmiEvaluateMethod` calls `WMxx(instance, method
id, input)` with a buffer, or a string for a string block;
`WmiQueryBlock` and `WmiSetBlock` call `WQxx` and `WSxx`; the GUID calls
(`WmiFindBlock`, `WmiHasGuid`, `WmiInstallNotifyHandler`, Linux's legacy
`wmi_*` by GUID) see only blocks that are not duplicated;
`WmiQueryBlockByGuid` and `WmiSetBlockByGuid` enable the block around the
call as `wmi_query_block` and `wmi_set_block` do ("Failed to enable
device"). A method of a block is any object of that name in the device
(`acpi_has_method`). Results are copied out (`TWmiData`: an integer or up
to 256 bytes; `WmiUnmarshalledLength` gives the length
`wmi_unmarshal_acpi_object` would: 4 for an integer, a string's UTF-16
form). `wmi-bmof` takes any object its block gives.

**Events.** A Notify of a `PNP0C14` device is only noted (AML is
running) and the `wmi` thread woken; there, as
`acpi_wmi_notify_handler`, the first event block of that device with the
notify id gets `_WED(notify id)` evaluated (always, even with no one
listening: some firmware queues its events), then its driver (once its
probe returned) and its installed handler hear of it.

**Platform keys** (`Io.SparseKeymaps`, `Io.PlatformKeys`). The WMI and
button drivers report through Linux's sparse keymaps: entries of a
firmware code and a key (`KEY_*`), an ignored code, or a switch; the first
entry with the code is the one, an unknown code is `KEY_UNKNOWN` pressed
and released. Linux keys become key codes: the set 1 codes the system has
(volume, media, power, sleep, browser, calculator, mail), brightness and
`KEY_RFKILL` (airplane mode) its own, any other `KeyCodeLinuxInput` (400h)
plus the Linux code (`KeyCodeTouchpadToggle`, `KeyCodeKeyboardLightUp`,
`KeyCodeMicrophoneMute`, `KeyCodeDisplaySwitch`, ...); `SW_TABLET_MODE` is
the switch `InputSwitchTabletMode`, `SW_DOCK` `InputSwitchDock`. Each driver has an input source, and
each press is logged: `[input] asus-nb-wmi key 0x88 KEY_RFKILL`.

**Asus notebooks** (`Drivers.AsusWmi`, `Drivers.AsusWmiKeys`; Linux's
asus-wmi.c with asus-nb-wmi.c, no DMI quirk: `quirk_asus_unknown`).
`asus-nb-wmi` binds the event GUID `0B3CBB35-E3C2-45ED-91C2-4C5A6D195D1C`
when the management GUID `97845ED0-4E6D-11DE-8A39-0800200C9A66` is there,
and calls its `WMNB` with 24 bytes of arguments: `INIT`, `SPEC(0, 9)`,
`SFUN` (logged), `DSTS` (`DCTS` when the device's `_UID` is `ASUSWMI`),
`DEVS CWAP 0`; the CPU fan when `CPU_FAN_CTRL` is present (automatic,
hardware monitor `asus` fan1 `cpu_fan`, DSTS times 100 rpm); the keyboard
light when `KBD_BACKLIGHT` answers (levels 0-3, keys C4h/C5h/C7h); radio
switches `asus-wlan`, `asus-bluetooth` (and WiMAX, WWAN, GPS, UWB) for the
radios DSTS shows, WLAN set through `WLAN_LED` when the user bit is set
(unless an ATK4001/ATK4002 device has them); `DEVS BACKLIGHT 2`; the Fn
lock on when present and not disabled by the BIOS (toggled by 4Eh); the
battery's `charge_control_end_threshold` (`RSOC`, 100 at start: "Failed to
reset battery charge threshold", "Error in battery charge threshold
reset") on the first battery only, named `BAT0`, `BAT1`, `BATC` or `BATT`
(`asus_wmi_battery_add`; a power supply extension's `Accepts` filter).
Resume sends the keyboard light's level and the Fn lock again
(`asus_hotk_resume`). Events: `_WED`'s integer masked to FFFFh, the key
filter (`asus_nb_wmi_key_filter`: the brightness keys 2Eh/2Fh are dropped
while ACPI video reports them, the volume keys 30h-32h once the PS/2
keyboard sent E0 20, E0 2E or E0 30 itself, which the i8042 filter notes
as `atkbd_reports_vol_keys`), then `asus_nb_wmi_keymap` (81 entries). The
E210MA's `ATKD` answers DSTS for WLAN and Bluetooth (`30001h`), the CPU
fan, `RSOC` and the Fn lock (its DSDT knows only the ids 00010011h,
00010013h, 00110013h, 00120057h, 00100023h, 00010003h and 00050011h); it
has no keyboard light, throttle policy or fan boost, and is in no
`asus_quirks` entry.

**ACPI video brightness keys** (`Io.AcpiVideoKeys`, acpi_video.c's
`acpi_video_device_notify`). The outputs with `_BCL` and `_BCM`
(`Firmware.AcpiLaptopDevices`) get a device notify handler when the
platform thread starts; Notify 85h-89h is `KEY_BRIGHTNESS_CYCLE`,
`KEY_BRIGHTNESSUP`, `KEY_BRIGHTNESSDOWN`, `KEY_BRIGHTNESS_ZERO`,
`KEY_DISPLAY_OFF`, pressed and released, from the input source
"Video Bus". `AcpiVideoHandlesBrightnessKeys` is
`acpi_video_handles_brightness_key_presses`. On the E210MA, `_Q0E`/`_Q0F`
notify `GFX0.DD1F` with 86h/87h, so its brightness keys come this way.

**Device notify handlers** (`Io.AcpiDeviceNotify`, Linux's
`acpi_dev_install_notify_handler`). A driver installs a routine for its
device's node; a Notify of 80h or more to that node is only queued while
AML runs and the routine runs on the `AcpiNotify` thread (as Linux's
kacpi notify workqueue), where it may log, evaluate AML and report keys.

**The Acer wireless button** (`Drivers.AcerWireless`, acer-wireless.c):
`10251229` (SMKB); its Notify 80h is `KEY_RFKILL` pressed and released,
any other value is logged as an unknown SMKB event.

**Intel virtual buttons** (`Drivers.IntelVirtualButtons`, intel/vbtn.c):
`INT33D6` has buttons with `VBDL` (evaluated once the notify handler is
in) and switches with `VGBS` on a convertible or detachable (SMBIOS
chassis 31, 32, `Firmware.SystemIdentity`) or a listed model, never on a
dual-accelerometer one. Notify codes: even pressed, odd released, through
the button map (C0h power, C2h/C3h the Windows key, C4h/C6h volume,
C8h/C9h rotate lock) and the switch map (CCh tablet, CDh laptop; the dock
codes ignored); `VGBS` bit 80h is `SW_DOCK`. Between suspend and resume it
is in wake-up mode: an event asks the idle loop to wake
(`pm_wakeup_hard_event`; the embedded controller's GPE that carries these
Notifies stays enabled in suspend to idle) and a key is not reported;
resume reads `VGBS` again.

**The tablet mode switch** (`Drivers.SocButtons`, soc_button_array.c's
`soc_button_INT33D3` with gpio-keys): `INT33D3` and `ID9001` are one
switch, `tablet_mode`, from ACPI GPIO 0 (the first `GpioInt` or `GpioIo`
resource: `gpiod_get_index` counts both; `ConnectGpioResourceEdges`),
active high on the raw level, its interrupt on both edges (gpio-keys'
`IRQF_TRIGGER_RISING | IRQF_TRIGGER_FALLING`), 50 ms debounce asked of the
controller and waited out. Its interrupt only queues a deferred call; the
`soc-buttons` thread waits out the debounce, reads the line and reports
`InputSwitchTabletMode` when it changed (and once at start). On the
`dmi_use_low_level_irq` models (Acer SW5-012, SW5-017, One S1003, Lenovo
60073 version 1051) it is not driven ("Only EV_KEY allowed for IRQ
buttons", as gpio-keys refuses there). The Apollo Lake (`INT3452`) and
Gemini Lake (`INT3453`) pads are `Drivers.IntelGpio`'s. A device without
GPIO resources is declined as `soc_button_probe` declines it
(`gpiod_count` < 0: "no GPIO attached, ignoring...", -ENODEV, no probe
deferral): the Acer Spin SP111-31's `\_SB.PCI0.LPCB.EC0.CIND` has no
`_CRS` at all, its tablet mode comes from `INT33D6` (intel-vbtn's
`VGBS`). Its `INT33D4` (`DIND`, `_CID` PNP0C70, a dock sensor) has no
Linux driver and stays without one.

**ACPI fans** (`Drivers.AcpiFan`, `Firmware.AcpiFanStates`; Linux's
fan_core.c, fan_attr.c, fan_hwmon.c): `PNP0C0B` and Intel's `INT3404`,
`INTC1044`, ... A fan with `_FST`, `_FIF`, `_FPS` and `_FSL` is an ACPI 4.0
fan: `_FIF` (fine grain control, step size 1-9) and `_FPS` (states sorted
by speed) must parse, and a speed in percent is the lowest state at or
above it given to `_FSL` (`Firmware.AcpiFans.SetAcpiFanPercent`, which the
thermal zones' `_ALx` use too: their "on" is the highest state, "off" the
lowest). Any other fan is on or off by its power resources (D0, D3cold). A
fan with `_FST` has the hardware monitor `acpi_fan` (fan1 rpm, power1 for
states that give power), Notify 80h re-reading `_FST`, the Microsoft fan
extensions' trip points when its `_DSM` has functions 1 and 2, and the
properties `fan.speed-rpm`, `fan.stateN` (Linux's
`control:trip:speed:noise:power`). Its cooling device is `Fan` (or the
node's name), unless a zone's `_ALx` registered it already; stopping the
driver unregisters it (`UnregisterCoolingDevice`). A fan that is not ACPI
4.0 has its power state brought up to date at start and resume
(`acpi_device_update_power`: with `_PR0` all on, `_PS0`); resume starts
the trip notifications again; a Notify handler that cannot be installed
fails the probe.

**Intel DPTF** (Linux's int340x_thermal). `Drivers.Int340xZones`: an
INT340x device's zone, named by its node (SEN1, TCPU), from `_TMP` in dK
(t * 100 - 273150 m°C), through `LPAT` (`Firmware.AcpiLpat`) when the
device has one, or the caller's reader. Trip points in Linux's order:
`PATC` auxiliary ones (passive, invalid until written through
`trip_point_N_temp`, which runs `PATx` in dK), `_CRT`, `_HOT`, `_PSV`,
`_AC0`..: each there when its object gives an integer, its temperature
-274000 (`THERMAL_TEMP_INVALID`) outside 2180..4480 dK; `GTSH` times 100
the hysteresis of all. A show-only zone read every 5 s and on Notify 90h
(81h/91h: trip points again, the auxiliary ones taking `_PSV`'s value as
`int340x_update_one_trip` does). The E210MA's SSDT1 has `PATC` 2 with
`PAT0`/`PAT1` on its sensors.
`Drivers.Int3403` (INT3403 and its INTC ids): a device with `_TMP`, or
`PTYP` 03h, is a sensor zone; `PTYP` 0Bh (charger) or 0Ch (battery) with
`PPSS` a cooling device set by `SPPC` (unregistered when it stops). A
sensor whose Notify handler cannot be installed is not driven.
`Drivers.Int3400` (the manager, INT3400 and its INTC ids): `IDSP`'s
policies, `_TRT`, `_ART`, `GDDV`'s size, `ODVP`, `DCFG` as properties
(`Firmware.DptfTables`), `int3400.available-uuids` and
`int3400.current-uuid` ("INVALID" until user space picks one), Notify
83h/88h/A0h; no `_OSC` (Linux runs it only when user space picks a
policy) and no made-up "INT3400 Thermal" zone. `Drivers.ProcessorThermal`
(proc_thermal, PCI 0:0.1: Gemini Lake 318Ch, Apollo Lake 5A8Ch and the
other legacy ids): its companion's `PPCC` as `ppcc.N.*` properties
(Notify 83h and resume re-read them), `tcc_offset_degree_celsius`
(`IA32_TEMPERATURE_TARGET` bits 24 up; kept over suspend and written back
unless locked) and a zone from `_TMP` or, without one, the hottest core
(TjMax minus `IA32_THERM_STATUS`'s readout on each processor; the masks of
intel_tcc.c by model). Neither 318Ch nor 5A8Ch has IOSF DTS or MMIO
features in Linux's table (IOSF DTS is Braswell's only).

**Acer notebooks** (`Drivers.AcerWmi` with `Drivers.AcerWmiQuirks`,
`Drivers.AcerWmiAmw0`, `Drivers.AcerWmiWmid`, `Drivers.AcerWmiKeys`;
acer-wmi.c's `acer_wmi_init` and all four interfaces). Every WMID call
goes through the firmware's mailbox field (`\_SB.PCI0.WMID`'s `WMIB`,
33056 bits); until December 2026 the AML interpreter refused fields over
4 KiB, so on the Acer Spin SP111-31 the RF button and Launch Manager
calls failed ("AML: store failed", "Cannot enable Launch Manager mode")
and the driver did not load, as Linux's does not when that call fails. Bound to
`WMID_GUID1` (6AF4F258-...), `WMID_GUID3` (61EF69EA-...) or `AMW0_GUID1`
(67C3371D-...). The blacklist (Aspire One AOA110/AOA150) stops it; with
`AMW0_GUID1` the vendor must be Acer, Gateway or Packard Bell or a quirk
must match. The quirk tables are Linux's (`acer_quirks`: Aspire
1360/1520 brightness -1, the mail LED models, the Predator/Nitro gaming
ones; `non_acer_quirks`: the Amilo, Medion and Lenovo wireless quirks; the
Switch 10 models' forced `ACER_CAP_KBD_DOCK`). The interface: AMW0 alone,
AMW0 v2 (with `WMID_GUID1`), WMID, WMID v2 (`WMID_GUID3`). Capabilities
come from SMBIOS type AAh (the communication button's bitmap and key
number) or `WMID_GUID2`'s block (queried with the block enabled; without
20h the brightness has 9 steps), AMW0's register calls (`wmab_execute`:
EAX 9610h with EBX A235h/0234h, the mail LED by EAX 86h) and the quirks;
the brightness is taken away again (ACPI video or the GPU drives the
panel). With `WMID_GUID3` the RF button and Launch Manager mode are
turned on (the driver does not load without the latter). AMW0 reads the
embedded controller (mail LED 0Ah bit 7, WLAN by quirk 7Bh/71h/78h or 0Ah
bit 2, Bluetooth 0Ah bit 4) and writes through EAX 9610h; AMW0 v2 sets
WLAN and Bluetooth through WMID and then AMW0. The mail LED is the light
`acer-wmi::mail` (off over suspend and on removal). Radio switches
`acer-wireless`, `acer-bluetooth`, `acer-threeg`; hotkeys of
`ACERWMID_EVENT_GUID` (an 8-byte buffer: function 1 is a key through
`acer_wmi_keymap`, the radio keys report the radios' states, the touchpad
toggle on or off; 5 the keyboard dock with that capability; 4, 7 and 8
nothing; others "Unknown function number - f - k"); failing to install
its handler fails the driver; without the event GUID the radios are read
every second (quirk 3's WLAN as a hardware block). Left out: the
Predator/Nitro gaming features, EC raw mode. The BST0001 accelerometer
(`acer_wmi_accel_setup`): its `_INI` at the start and on resume, and on
event 5 `RDVL`'s first three package elements as signed 16-bit axes, in
the sensor class as `Acer BMA150 accelerometer` (`accel_x` to `accel_z`;
Linux's input device has no scale, so 16384 is taken as 1 g).

## Calls, settings and pages

**Calls.** `CallGetPlatformState` (157) fills `TAbiPlatformState`: flags
(`PlatformHasLid`, `HasAdapter`, `HasBacklight`, `HasController`,
`HasChargeLimit`, `HasControllerBattery`, `FanManual`,
`BacklightBlanked`, `CanSuspend`), the lid and adapter states, the lid
action, the backlight's level, steps and backend name, the controller's
name and version, the charge limit, the controller battery's cycles,
capacities, voltage, current and state, up to 4 fans (rpm, duty) and 16
sensors (name, millidegrees), and (flags `HasKeyboardBacklight`,
`HasAmbientLight`, `AutoBrightness`, `HasUsbCPorts`, `SuspendsToIdle`)
the keyboard backlight's level, count and name, the ambient light and
its sensor, up to 8 USB-C ports and the chargers' power, and the last
suspend to idle (how long, what woke it as `SleepWokeBy*` bits, whether
S0i3 was reached and for how long). `CallSetBacklight` (158) is anyone's: the
desktop's keys and the Display page set it directly, as the volume is.
`CallSetPlatformControl` (159) is root's (charge limit 1, fans 2, lid
action 3, keyboard backlight 4, automatic brightness 5). `Sys.Platform`
wraps them and has the words (`UsbCPortText`, `IdleSleepText`,
`AmbientLightText`).

**System settings service.** `SystemRequestSetBrightness` (24),
`SetChargeLimit` (25), `SetLidAction` (26), `SetKeyboardBacklight` (28)
and `SetAutoBrightness` (29) are anyone's (the person at the machine, as
with the volume and the power profile) and kept; `SetFanDuty` (27)
needs an administrator and is not kept.

**Control Panel.** The Display page has a Brightness slider (live as it
moves, kept when let go; off without a backlight, naming the backend
otherwise), "Adjust brightness to the light" and the sensor's reading
(with a sensor). The taskbar's battery pop-up (docs/architecture/desktop-shell.md)
also has the charge limit, on a slider anyone may move. The Laptop page shows the battery's health and cycles, the
charge limit (slider 50-100%), what closing the lid does, the lid,
adapter and brightness, the controller and its firmware, the fans and
temperatures (every second), fans set by hand (administrator, this
boot only), the keyboard backlight (slider 0-100%), and the USB-C ports,
the chargers' power and how the machine sleeps (and the last suspend to
idle). `sysinfo` adds Battery health, Charge limit, Brightness, EC,
Keyboard light, Ambient light, Charger and Sleep lines; `powerstat`
lists the sleep, the ports, the keyboard light and the ambient light.

## Logs on a real machine

At start the Platform thread logs one summary: `[platform] lid yes, AC
adapters 1, backlight yes, embedded controller Framework` (a desktop or
QEMU: `lid no, AC adapters 0, backlight no, embedded controller none`,
which `scripts/test-input.py` checks, with no controller probed). The
lines to look for on the Framework Laptop 16:

- `[input] control key Volume Up (usage 0C:00E9)` and the HID summary's
  `control keys report 3 4 5` for each keyboard module;
- `[backlight] ACPI video output ...: N levels` and `[backlight] using
  acpi-video (...)` (or `amd-dpcd` / `amd-abm` with `amdgpu.stage`);
- `[lid] lid switch \_SB_.LID0`, `[lid] open at start`, `[ac] AC adapter
  ...`, `[ac] adapter online`;
- `[ec] Framework machine (...): ChromeOS EC memory map at 0xE00`, `[ec]
  firmware: read-only ..., read-write ...`, `[battery] embedded
  controller: MODEL (CHEMISTRY): N of M mAh (design D mAh), ... cycles`,
  `[battery] charge limit (embedded controller): N%`, the fans and
  temperatures line;
- `[kbd-light] QMK keyboard 32AC:0012: VIA protocol N, ... brightness
  N%` for each module with lights, then `[kbd-light] QMK keyboard
  32AC:0012: keyboard backlight, at N%`;
- `[light] \_SB_.I2CA.ECSH: ambient light sensor (report 3): on, every
  250 ms, state ready` and `[light] N lux` (instead of the old "neither
  a touchpad nor a pointer: not used");
- `[usb-c] N ports (embedded controller; ...)` with each port, then a
  line per change;
- `[standby] LPS0 device \_SB_.PEP_ ...: Microsoft functions 0x...`,
  `[pmc] AMD PMC (Phoenix, ...): mailbox at ..., SMU firmware ...`,
  `[lid] no suspend to RAM (S3) in the firmware: the lid action suspend
  suspends to idle`; and around each sleep `[power] suspending to idle`,
  `[standby] LPS0 calls going in: ...`, `[pmc] S0i3 reached: ...` and
  `[power] woke from suspend to idle after N ms: ...`.

## Tests

- `make usb-descriptor-test`: the QMK modules' control reports (3, 4, 5)
  parsed from their real descriptor, each key's code, presses and
  releases, short and out-of-range reports, the boot, raw and console
  interfaces having none; a bitmap and a listed array layout; fuzzing.
- `make laptop-platform-test` (`tools/LaptopPlatformTest`): requests
  byte for byte (HELLO, the charge limit) and their checksums; responses
  checked (version, length, checksum); a Framework Laptop 16's memory map
  decoded (battery, temperatures in both banks, fans, stalled fan, lid);
  the LPC transport against a played controller (the request at 800h,
  DAh at 204h, busy bits, a silent controller timing out after a second,
  a corrupted answer, an error result, an answer too long); the
  backlight levels and the keys' steps; the sensor hub (the real ECSH
  descriptor's fields and offsets, the feature report turned on and
  off, inputs to lux, a short report refused, a mouse having no
  sensor) and automatic brightness (the curve, the filter, the step
  limit, the user's offset); the power delivery requests and answers
  (command versions, ports, power info, control v0-v2, mux) and the
  keyboard backlight commands; the VIA requests and answers; the LPS0
  call order and the PMC mailbox (see interrupts-acpi.md).
- `make suspend-idle-test`: suspend to idle on QEMU (see
  interrupts-acpi.md).
- `make acpi-power-test`: the lid's `_LID`, the adapter's `_PSR`, the LCD
  output's `_BCL`/`_BCM`/`_BQC` and the controller's `FRMWC004` from a
  hand-assembled table; `LPAT` conversion both ways (interpolation,
  truncation toward zero, readings outside the table, malformed tables),
  asus-nb-wmi's key filter (ACPI video brightness, PS/2 volume keys), the
  Acer keymap entries the event handler uses, and `SW_DOCK`.
- `scripts/test-input.py`: on QEMU no platform part is found, no
  controller probed, the power button still shuts down.
