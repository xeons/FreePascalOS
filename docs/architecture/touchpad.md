# Touchpads

<!-- summary: laptop touchpads on I2C: ACPI GpioInt/I2cSerialBus resources, the AMD and Intel GPIO controllers, DesignWare I2C masters (AMD ACPI ones, Intel LPSS PCI ones and their ACPI companions), HID over I2C, precision touchpad reports into touch frames (Abi.Touchpads.inc), the display server's gesture engine (taps, clicks, scrolling, pinch, swipes, palms), the touchpad settings and their Control Panel page -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

A laptop's touchpad is rarely on USB. On the Framework Laptop 16 (AMD
Ryzen 7040, "Phoenix") it is a PixArt precision touchpad (HID 093A:0274,
ACPI `PIXA3854`, compatible `PNP0C50`) on one of the chipset's
DesignWare I2C controllers (`AMDI0010`), and it says it has input by
pulling a GPIO pin of the AMD GPIO controller (`AMDI0030`) low. On an
Intel laptop (the MSI Raider GE76 12UE, Alder Lake-P) it is an ELAN
touchpad (HID 04F3:30AA, ACPI `MSNB0001`, compatible `PNP0C50`, at
`\_SB.PC00.I2C0.TPD0`) on the PCH's LPSS I2C controller #0 (PCI 00:15.0,
8086:51E8), its line GPIO 332 of the Intel GPIO controller (`INTC1055`,
`\_SB.GPI0`, interrupt 14). Each of those pieces is a driver of its
own, and the kernel stops at *touch frames*: where every finger is, in hundredths of a millimetre. What the
fingers mean - pointer motion, clicks, scrolling, gestures - is the
display server's, by the user's settings.

```
ACPI namespace           _CRS: I2cSerialBus (bus path, address, speed), GpioInt (controller path, pin)
  Io.PlatformDevices     binds drivers by _HID/_CID
  Drivers.AmdGpio        AMDI0030: pins, trigger, debounce, the shared interrupt
  Drivers.IntelGpio      INT34C5, INTC1055, INTC105E, INTC1083, and INT3452, INT34D1, INT3453 by _UID:
                         communities, pads, the shared interrupt
  Drivers.DesignWareI2c  AMDI0010: the bus (timing, FIFOs, transfers)
  Drivers.IntelLpssI2c   Intel LPSS PCI functions: reset, clock, ACPI companion, then DesignWare
  Drivers.I2cHid         PNP0C50: a thread per device
    Drivers.HidDigitizer, Drivers.TouchpadFrames   reports into frames
    Drivers.Touchpad     frames as input events (InputEventTouchContact/Frame)
/dev/events
  Server.Touchpad        frames back together, settings, on/off
  Server.TouchpadEngine  taps, clicks, motion, scrolling, pinch, swipes, palms
  Server.Input           the actions carried out (pointer, buttons, wheel, shell keys)
```

## Connections in ACPI

**Connection resources** (`kernel/firmware/Firmware.AcpiConnections.pas`).
ACPI 5 describes what a device is wired to with large resource
descriptors in its `_CRS`: `GpioInt` and `GpioIo` (0x8C) name a GPIO
controller by its namespace path and the pins, with the trigger
(level or edge), polarity, sharing, wake capability, pin configuration
and debounce (hundredths of a millisecond); `I2cSerialBus` (0x8E, type 1)
names the I2C controller, the device's 7- or 10-bit address and the bus
speed. `Firmware.AcpiResourceList` decodes up to four GPIO and two
serial-bus connections per device next to its memory, I/O and
interrupts; `Io.PlatformDevices` writes them in the device summary at
boot (`bus \_SB.I2CA address 0x2c at 400000 Hz`, `gpioint \_SB.GPIO pin
8`). The GPIO descriptor's layout is ACPI 6.5 table 6.56 (ACPICA's
`AML_RESOURCE_GPIO`): revision at 3, a one-byte connection type at 4,
general flags 5-6, interrupt flags 7-8, pin configuration 9, drive
strength 10-11, debounce 12-13, then the offsets (from the tag) of the
pin table (14-15), the source name (17-18) and the vendor data (19-22);
iasl puts the pin table at byte 23. Until December 2026 the decoder
read the connection type as a word, every later field a byte late: a
real GpioInt (whose general flags say "consumer") was taken for an I/O
line with its offsets out of range and dropped, so the Framework Laptop
16's touchpad had no attention line (`no attention line taken
(resources: bus \_SB.I2CD address 0x2C at 400000 Hz)`) and was polled.
The host test's table generator had the same mistake, so it passed; the
test now also decodes GpioInt and GpioIo bytes as iasl writes them.

**Controllers by path.** `Io.PlatformConnections.FindConnectedPlatformDevice`
resolves a resource's source path (`\_SB.GPIO`, relative ones from the
device) through the namespace and finds the platform device on that
node; `Io.GpioControllers` and `Io.I2cBuses` keep the registered
controllers and buses and find the one a device names.

**Device functions** (`Firmware.AcpiDeviceFunctions.pas`). `_DSM` with a
UUID, a revision and a function index; function 0 answers which
functions there are. HID over I2C's UUID
`3CDFF6F7-4267-4555-AD05-B30A3D8938DE`, revision 1, function 1 answers
the register of the HID descriptor (`HidDescriptorRegister`; some
firmware has `hid-descr-addr` in `_DSD` instead, which is tried next).

The ACPI device test (`tools/AcpiDeviceTest`, `make acpi-device-test`)
builds a table with an AMD laptop's GPIO controller, an I2C controller
and a touchpad under it (`_CRS` with both connections, `_DSM`) and checks
the decoding and the descriptor register; a second controller with a
legacy `IRQ` descriptor and a touchpad whose `_CRS` is a serialized
method building its template with `ConcatenateResTemplate` under an `If`
on a namespace variable (AMD reference firmware's form) checks the
interpreter's side. `AcpiDeviceTest table.aml --list` lists another
machine's devices from its DSDT.

## AMD GPIO

`kernel/drivers/gpio/Drivers.AmdGpio.pas` (ids `AMDI0030`, `AMD0030`),
the register bits in `Drivers.AmdGpioPins.pas` (host-tested). The
controller has a 32-bit register per pin (pin × 4): debounce count and
unit (61 µs, 244 µs, 15.6 ms, 62.5 ms steps; "remove glitch" control),
level or edge trigger, active level (high, low, both edges), interrupt
enable and mask, wake bits, the pin's level, and the interrupt and wake
status. All pins share one interrupt; the status registers at 0x2F8
summarise them (four pins a bit), and writing the end-of-interrupt bit
of the wake/interrupt master register (0xFC) lets the next one come.

**Connecting a pin** (`ConnectGpioInterrupt` in `Io.GpioControllers`)
sets its trigger and polarity from the GpioInt, the debounce
(`DebounceTimeout` × 10 µs), enables and unmasks it (waiting for the
enable bit to read back, as the hardware needs), and logs the register
before and after (`[gpio] pin 8: level, active low, debounce 0 us,
register 0x... -> 0x...`). The value written is
`ConnectedPinValue` (host-tested). The controller's own line is logged
at bind with its interrupt controller state (`[gpio] AMD GPIO controller
... interrupt 7 connected, master 0x...; GSI 7 vector 0x36 ... I/O APIC
entry ...`).

**The interrupt.** The handler walks the pending pins, clears each one's
status by writing it back, and calls the pin's handler after letting go
of the lock. A level-triggered pin is masked before its handler runs
(the device holds the line until it is served, which takes I2C
transfers no interrupt handler can make): the driver's thread unmasks it
(`UnmaskGpioLine`) once it has read the device. A pending pin nobody
connected is masked (and counted) so it cannot storm. `GpioLineIsAsserted`
reads a pin's level, so a driver can tell whether its device still
wants attention.

## Intel GPIO

`kernel/drivers/gpio/Drivers.IntelGpio.pas` (ids `INT34C5`, `INTC1055`:
Tiger Lake-LP, Alder Lake-P, Raptor Lake-P; `INTC105E`, `INTC1083`:
Meteor Lake-P), the layout in `Drivers.IntelGpioLayout.pas`, the pad
configuration bits in `Drivers.IntelGpioPads.pas` (both host-tested),
the boot log's lines in `Drivers.IntelGpioReports.pas`. Behaviour after
Linux's pinctrl-intel; the layout tables are the hardware facts
pinctrl-tigerlake and pinctrl-meteorlake list (Linux binds `INTC1055`
to Tiger Lake-LP's data: Alder Lake-P's pads are laid out the same).
Also the Broxton class SoCs' (`INT3452` Apollo Lake, `INT34D1`
Broxton, `INT3453` Gemini Lake: Linux's pinctrl-broxton and
pinctrl-geminilake), below.

**Broxton class SoCs.** Each community is an ACPI device of its own,
all with one `_HID` and told apart by `_UID` (Linux's
`intel_pinctrl_probe_by_uid`; a `_UID` string of digits counts as its
number, `Firmware.AcpiDeviceWalk`), with one memory range and its
interrupt (on the ASUS VivoBook E210MA three of the four share GSI 14,
the fourth has 15). Each is a controller of its own here. Their groups
are 32 pads each (the last what is left; Linux's
`intel_pinctrl_add_padgroups_by_size`), group N's registers the Nth,
four `PAD_OWN` registers a group, and a GpioInt's pin is the pad's
number in the community. `_UID` 1-4 of `INT3452` are Apollo Lake's
north (78 pads), northwest (77), west (47) and southwest (43); 1-5 of
`INT34D1` Broxton's north (83), northwest (72), west (42), southwest
(31) and south (20); 1-4 of `INT3453` Gemini Lake's northwest (80),
north (80), audio (20) and SCC (35). Apollo Lake and Broxton have
`PAD_OWN` 0x20, `PADCFGLOCK` 0x60, `HOSTSW_OWN` 0x80, `GPI_IS` 0x100,
`GPI_IE` 0x110; Gemini Lake has `PADCFGLOCK` 0x80 and `HOSTSW_OWN`
0xB0. Binding clears every group's status with all ones (Linux writes
0xFFFF, the low 16 bits only).

**Communities and groups.** The controller is a few communities, one
`_CRS` memory range each, in order (four on Alder Lake-P, five on Meteor
Lake-P). A community has pad groups of up to 32 pads (`GPP_B`, `GPP_E`,
...); per group a host software ownership register (`HOSTSW_OWN`: set,
the GPIO driver owns the pad; clear, ACPI does and the pad's interrupt
status never sets), interrupt status (`GPI_IS`, write 1 to clear) and
enable (`GPI_IE`), two lock registers (`PADCFGLOCK`, `PADCFGLOCKTX`), and
pad ownership registers of four bits a pad (`PAD_OWN`, 0 the host). A
pad's `PADCFG0` and `PADCFG1` are at the community's `PADBAR` (register
0x0C) plus its number in the community times 16 (revision 0x92 and on:
four registers a pad) or 8.

**ACPI numbers.** A GpioInt's pin is a GPIO number: every numbered group
starts at its own multiple of 32, whatever its size (JTAG, SPI and
HVCMOS have none). The GE76's touchpad line, 332, is `GPP_E` (base 320)
pad 12: pad 238 of the controller, pad 67 of its third community;
`PAD_OWN` 0x44 (nibble 4), `HOSTSW_OWN` 0xBC, `PADCFGLOCK` 0x98,
`GPI_IS` 0x10C, `GPI_IE` 0x12C, bit 12.

**Binding** maps the communities (all ones: not there), reads each one's
revision and `PADBAR`, disables every group's interrupts and clears
their status (as Linux does), and connects the controller's interrupt.
**Connecting a pad** refuses one another agent owns or in ACPI mode (as
Linux refuses it), makes `PADCFG0` an interrupt line - GPIO mode, input
on, output off, no direct I/O APIC/SCI/SMI/NMI routes, level or edge
(both edges if asked), `RXINV` for an active-low line - unless the
firmware locked the pad (then it is used as it is and the log says
whether it matches), clears its status and sets its enable bit. The
log line says the pad (`GPIO 332 = GPP_E12 (pad 238, community 2 pad
67)`), the trigger, the owner, driver or ACPI mode, the locks, and
`PADCFG0` before and after decoded (mode, event, inverted, routed,
level), with `PADCFG1`. Debounce (`PADCFG2`) is not set.

**The interrupt** reads every group's status and enable; a pending
enabled pad of a connected line has its status cleared and, if level
triggered, its enable cleared until the driver has served the device
(`UnmaskGpioLine`: status cleared, then enabled, as Linux unmasks); a
pending pad nobody connected is disabled and counted. Handlers run
after the lock. A pad's level is `PADCFG0`'s RX state (before `RXINV`).

## DesignWare I2C

`kernel/drivers/i2c/Drivers.DesignWareI2c.pas` (ids `AMDI0010`,
`AMD0010`; `AMDI0019`, the bus the platform security processor shares,
is left alone), transfers in `Drivers.DesignWareI2cTransfers.pas`, the
register map in `Drivers.DesignWareI2cRegisters.pas`, timing in
`Drivers.DesignWareI2cTiming.pas` (host-tested).

**Set up when first used.** The probe maps the registers and registers
the bus; nothing touches the controller until a device on it is used
(`PrepareI2cBus`, from the device's thread): power (`_PS0`), the
component type check (`0x44570140`), the FIFO depths (`COMP_PARAM_1`),
the timing, master mode with restart, the thresholds, the interrupt.

**Timing.** The input clock is 150 MHz on `AMDI0010` and 133 MHz on
`AMD0010` (what Linux's ACPI platform data says for those ids). The SCL
high and low counts come from the firmware's `SSCN`, `FMCN` and `FPCN`
methods when it has them, else are computed for the bus speed (standard
100 kHz: 4.0/4.7 µs; fast 400 kHz: 0.6/1.3 µs; fast-plus 1 MHz:
0.26/0.5 µs; 300 ns fall time): at 150 MHz 642/749, 132/239 and 81/119.
The SDA hold is the firmware's, else 300 ns (the receive hold made at
least 1, as Linux does).

**Intel LPSS** (`kernel/drivers/i2c/Drivers.IntelLpssI2c.pas`, the ids
and platform facts in `Drivers.IntelLpssPlatforms.pas`, host-tested).
Intel's I2C controllers are PCI functions ("Serial IO": Broxton, Apollo
Lake, Gemini Lake, Tiger Lake,
Ice Lake, Comet/Cannon Lake, Jasper and Elkhart Lake, Alder Lake P/M/S,
Raptor Lake-S, Meteor Lake-P, Arrow Lake-H, Lunar and Panther Lake);
BAR0 holds the DesignWare registers at 0 and the LPSS private registers
at 0x200 (`RESETS` 0x204, LTR 0x210/0x214, `REMAP_ADDR` 0x240, `CAPS`
0x2FC). The input clock and line timings are Linux's intel-lpss-pci
platform data: Alder Lake-P and the other Broxton-class PCHs 133 MHz,
SDA hold 42 ns, SDA fall 171 ns, SCL fall 208 ns (HCNT takes the SDA
fall, LCNT the SCL fall: fast mode 100/200); Tiger Lake-LP 120 MHz,
hold 230 ns; Cannon/Comet Lake 216 MHz; Elkhart, Lunar and Panther Lake
100 MHz. Broxton has the Broxton values (42 / 171 / 208 ns); Apollo Lake
133 MHz with SDA hold 207 ns (171 / 208); Gemini Lake 133 MHz with SDA
hold 313 ns, SDA fall 171 and SCL fall 290 ns (Linux's `bxt_i2c_info`,
`apl_i2c_info`, `glk_i2c_info`). Those three number their functions
alike from a base (0x0AAC Broxton A, 0x1AAC Broxton B, 0x5AAC Apollo
Lake, 0x31AC Gemini Lake): I2C 0-7 at +0 to +0x0E, HS-UART 0-2 at +0x10
to +0x14, SPI 0-2 at +0x16 to +0x1A, HS-UART 3 at +0x42. Their UART and
SPI functions are matched only to be declined with a reason the device
manager shows (`an LPSS HS-UART 0 function of Gemini Lake: no driver
drives LPSS UARTs yet`): no driver here drives them (Linux: 8250_dw and
spi-pxa2xx through intel-lpss, 100 MHz behind the private clock
register's M/N divider). The firmware's `SSCN`/`FMCN`/`FPCN` on the
companion come first, as on AMD, but only a package of exactly three
(HCNT, LCNT, SDA hold), as Linux's `i2c_dw_acpi_params` takes them: the
VivoBook E210MA's `FMCN` has two and is ignored, its counts computed.
The SDA hold is the firmware's, else the platform's, else the
controller's (receive hold at least 1, as Linux).

*The ACPI companion.* A device's I2cSerialBus names the controller's
ACPI node (`\_SB.PC00.I2C0`), which has no `_HID`: it is the device
under the root bridge whose `_ADR` is the function's device and
function (0x00150000 for 00:15.0; `Firmware.AcpiPciAddress`,
`Io.AcpiPciDevices`). The driver adds a platform device for it whose
interrupt is the PCI function's (MSI-X or MSI if it has them, else its
line through `_PRT`: pin B, GSI 27 on the GE76) through the platform
device's interrupt connect routine, and registers the controller on it
(`RegisterDesignWareController`).

*Set up when first used*: after the companion's `_PS0`, the prepare hook
puts the function in D0, turns memory decoding and bus mastering on,
holds it and its DMA engine in reset and lets them out (`RESETS` 0 then
7), and writes the BAR's address to `REMAP_ADDR` (as intel-lpss does);
the I2C function's clock divider is left alone. Then the DesignWare
setup proper. Logged:

    [i2c] Intel LPSS I2C 00:15.0 (8086:51e8, Alder Lake-P) at 0x4017200000: clock 133 MHz, SDA hold 42 ns,
      falls SDA 171 SCL 208 ns, D0, capabilities 0x..., interrupt pin 2, ACPI companion \_SB_.PC00.I2C0: registered ...
    [i2c] Intel LPSS \_SB_.PC00.I2C0: D0 -> D0, resets 0x7 -> 0x7, remap 0x4017200000, clock register 0x..., LTR ...
    [i2c] DesignWare controller \_SB_.PC00.I2C0 at 0x4017200000: version 0x..., clock 133 MHz, FIFOs 64/64, ...

**A transfer** (`TransferOnDesignWare`) is a write, a read, or a write
then a read with a repeated start: the controller is disabled, given
the target address and enabled; commands are fed as the transmit FIFO
has room (never more reads outstanding than the receive FIFO holds),
the first read with RESTART and the last command with STOP; received
bytes are drained as they come. An abort (`TX_ABRT_SOURCE`: no
acknowledge of the address or of data, arbitration lost, ...) ends it
with an `I2cNoAnswer`/`I2cDataRefused`/`I2cArbitrationLost` result; 250
ms without the stop is `I2cTimedOut` (the controller is disabled, which
ends the transfer on the bus). Transfers on a bus are taken in turn
(`Io.I2cBuses`' mutex).

**Waiting** (`Drivers.DesignWareI2cWaiting`, host-tested). A transfer's
bus time is known beforehand (nine clocks a byte, the address of each
part and a byte of framing: a touchpad's 35-byte input at 400 kHz is
0.83 ms). With the controller's interrupt (the handler masks the
controller's interrupts, notes the time and queues a deferred call that
wakes the thread) each wait lasts that time plus 2 ms (2 to 20 ms). An
interrupt counts as missed only if it was due (an awaited raw status bit
set) and the handler did not run during the wait; a handler that ran
but whose wake-up came late is a slow wake-up (the old check, raw status
alone, could not tell them apart). Three misses and the controller is
polled from then on, which is logged with the handler's calls and
takes, the raw status and mask, and the line's I/O APIC entry
(`Io.InterruptRouting.GetGlobalInterruptState`: vector, trigger,
polarity, mask, Remote IRR, destination, how often the vector fired).
Polled, the thread spins (`CpuRelax`) through twice the bus time plus
half a millisecond (20 ms at most) before it sleeps a millisecond at a
time; disabling the controller after the stop is spun for (up to a
millisecond) too. On the Framework Laptop 16 a millisecond's sleep took
ten, and a polled touchpad read took 10-11 ms for 0.9 ms of bus time.

**The controller's interrupt.** Its `_CRS` carries a legacy `IRQ`
descriptor (6 for `I2CD`, 10 for `I2CA` on Phoenix). Such an interrupt is
programmed with the MADT's trigger and polarity (its override, else the
ISA bus's edge, active high) whatever the descriptor says, as Linux does
(`Firmware.LegacyIrqOverrides`; the PS/2 keyboard's IRQ 1 keeps its
descriptor's, as on Linux). The start-up line says both: `interrupt 6
(IRQ descriptor edge, active high; GSI 6 vector 0x37 processor 8 edge
active high, fired 0 times, I/O APIC entry ...)`, with "the MADT's flags
used instead" when they differed.

**Statistics.** Each transfer's time, the polled sleeps (and how long
the longest really took), the interrupts taken and missed and the
slowest wake-up after one go into the bus's `TI2cBusStatistics`
(`TakeI2cBusStatistics` reads and restarts them); the HID driver's
ten-second line ends with them.

## HID over I2C

`kernel/drivers/hid/Drivers.I2cHid.pas` (ids `PNP0C50`, `ACPI0C50`), the
device's operations in `Drivers.I2cHidDevice.pas`, the bring-up and the
dispatch in `Drivers.I2cHidSetup.pas`, the protocol's bytes in
`Drivers.I2cHidProtocol.pas` (host-tested), after the HID over I2C
specification 1.0.

**The device's thread.** Each device gets a thread with a 256 KiB stack
(the bring-up waits, and evaluates AML): it finds its bus and readies it
at the device's speed, powers the device (`_PS0`), finds the HID
descriptor's register (`_DSM`), reads the 30-byte descriptor (version
1.00, the report descriptor's length and register, the input, output,
command and data registers, vendor, product and version), connects the
attention line, then SET_POWER on (tried twice, 60 ms to settle), RESET
(its end is an input of length 0, waited for up to a second; 100 ms
when polled), SET_POWER on again, and reads the report descriptor.

**Attention.** The device's `GpioInt` (through the GPIO controller), else
an edge interrupt of the interrupt controller's, else a level one the
device has to itself, else polling every 10 ms. A level interrupt (the
VivoBook E210MA's touchpad: `Interrupt (Level, ActiveLow, Exclusive)
{60}`, a Gemini Lake pad routed straight to the I/O APIC) is Linux's
threaded one-shot interrupt: connected with
`ConnectPlatformExclusiveInterrupt` (no sharer let on; refused where
lines cannot be masked, arm64), its handler masks the line at the I/O
APIC and wakes the thread, which reads one input and unmasks it (still
asserted, it fires again). The reset's end is waited for on it; if it
never fires, the device is polled instead (logged). The choice is logged (`attention on GPIO pin 8 (level, active low,
not asserted now)`, or `no attention line taken (resources: ...)`). With a GPIO line the thread reads inputs while the line stays
asserted (at most 16 a turn), then unmasks it; it also looks every 8 ms,
so a lost interrupt only slows it down. A polled device is read every
10 ms until it answers that it has nothing (at most 16 reads a turn; an
input the same as the one before it ends the turn too, against a device
that repeats its last report): one read a period would leave a device
that reports faster than 100 times a second (a precision touchpad with
two fingers) with a queue that only grows, the pointer ever further
behind the finger and jumping when the device drops what it cannot keep.

**How it keeps up** (`Drivers.I2cHidStatistics`). Every ten seconds in
which the device sent reports, one line in the kernel's log:

    [i2c-hid] \_SB_.I2CD.TPAD: 10 s: 99 polls/s, 130 reports/s, 0 failed,
      longest gap 14 ms, slowest read 2 ms, most reads in a poll 3, processor 5;
      attention 118/s; bus: 1210 transfers, 912 us average, longest 1904 us,
      interrupts 2420 (0 missed, slowest wake 85 us)

(polls: the thread's turns; the longest gap between two turns: a thread
starved or woken late; the slowest read: a transfer that waited, a polled
controller sleeping between looks; the most reads in a turn: a device
with a queue; attention: the GpioInt's interrupts a second; then the
bus: its transfers' average and longest time and either the controller's
interrupts, misses and slowest wake-up, or, polled, `polled: N sleeps (1
ms asked, longest took X us)`). The first attention interrupt is logged
once (`the first attention interrupt came: the line works`). A gap over 100 ms or a read over 50 ms is logged at once
(`[i2c-hid] PATH: slow: ...`, at most once a second, with how many more
were not). With the display server's lines (display.md, "How the server
keeps up") a slow or jumpy pointer on a laptop can be placed: the device
and its thread, the server's loop, or presenting.

**Commands.** The command register gets the opcode with the report type
and id (an id of 15 or more goes in a third byte), then the data
register for GET_REPORT and SET_REPORT; a SET_REPORT's data is its
length (counting itself) and the report, id first. An input read is
the maximum input length, length-prefixed: 0 is a reset the device did
by itself (it is set up again, its fingers released), 0xFFFF or a
length of 2 is nothing.

**What the device is.** The report descriptor is read into a field table
(`Drivers.HidFieldTable`: every field's report, bit offset and size,
usage, logical and physical range, unit, collection; a buffer of many
elements with one usage, like the 256-byte certification blob, is one
field). A precision touchpad (`Drivers.HidDigitizer`): a Touch Pad
application collection (digitizer page 0x0D usage 0x05) whose input
report has fingers (logical collections with Tip Switch, Contact
Identifier, X and Y; optionally Confidence, Width, Height, Pressure),
Contact Count, Scan Time and buttons; its features Contact Count
Maximum, Pad Type, and, in the Device Configuration collection, Input
Mode, Surface Switch and Button Switch, and Latency Mode (the first
Input Mode only: some ELAN pads declare two and ignore the second, which
Linux's hid-multitouch skips too). The pad's size
is the X and Y physical ranges (centimetres or inches with the unit
exponent), else 10 units a millimetre is assumed (and logged). Anything
else with a pointer collection goes to the USB pointer driver
(`Drivers.UsbPointer`: it is HID either way).

**Switching it on.** A precision touchpad starts as a mouse. Its Contact
Count Maximum and Pad Type are read (GET_REPORT feature), then Input
Mode is set to 3 (multi-touch) and Surface and Button switches to 1, as
Windows does. Linux's hid-multitouch knows the Framework's touchpad as
an ordinary precision touchpad ("Win8" class); i2c-hid has no quirk for
it. ELAN devices (vendor 04F3, every product: the GE76's 30AA) have
i2c-hid's quirks: no SET_POWER on after the reset (it breaks them;
`HidI2cPowerOnAfterReset`), and a line that fires with nothing to read
(an all-ones length, already nothing here); hid-multitouch has no class
of its own for 30AA (an ordinary "Win8" pad).

**Frames** (`Drivers.TouchpadFrames`, host-tested). A report carries
some fingers; Contact Count says how many the whole frame has. *Parallel*
pads send every finger in one report; *hybrid* ones (two fingers a
report) send the rest in further reports whose Contact Count is 0. The
assembler collects reports until the frame's count has arrived, keeps
each contact in a slot by its Contact Identifier for as long as it
touches, sends a contact that lifts once more as not touching, and
releases one the device stopped reporting. Positions are scaled to
hundredths of a millimetre of the pad.

**Logging.** `[i2c]`, `[gpio]`, `[i2c-hid]` and `[touchpad]` lines say
the controller and its timing, the pin's configuration, the device's
address and speed, its HID descriptor, its report descriptor (in
hexadecimal), the touchpad's layout (size, ranges, fingers a report,
contact maximum, hybrid, clickpad, confidence, size) and the input mode
set, and the first three inputs in hexadecimal; every failure says which
step and the I2C result.

## Touch events

`shared/Abi.Touchpads.inc` (part of `Abi.SystemCalls`; `abi.h` for C)
adds three input event kinds to `/dev/events` (`Drivers.Touchpad` sends
them):

- `InputEventTouchContact` (17): Code the slot, Value
  `TouchContactTouching` and `TouchContactConfident`, X and Y the
  position in hundredths of a millimetre, Character and Modifiers the
  contact's width and height (0 if unknown), Reserved its pressure
  (0-255);
- `InputEventTouchFrame` (18), after a frame's contacts: Code the pad's
  buttons (`TouchButtonLeft` - a clickpad's click -, `Right`, `Middle`),
  Value the fingers touching, X and Y the pad's size, Character the scan
  time (100 µs units), Modifiers what the pad is (`TouchpadClickpad`,
  `TouchpadSeparateButtons`, `TouchpadReportsConfidence`, `...ContactSize`,
  `...Pressure`);
- `InputEventPointerDevices` (19): Code how many mice (and other external
  pointing devices: USB ones; a PS/2 mouse is a laptop's own) are
  connected, sent when that changes and when `/dev/events` is opened
  (`Io.PointerDevices`).

## The gesture engine

In the display server, pure units with no clock or calls of their own
(`tools/TouchpadGestureTest`, `make touchpad-gesture-test`, plays them
timed finger sequences):

- `Server.TouchpadTypes`: frames in, actions out (move in 1/256 pixel,
  button, scroll in 1/120 wheel step, zoom steps, swipe begin, step and
  end), each finger's track;
- `Server.TouchpadPointer`: the jitter filter (a finger's centre only
  moves when pushed beyond 0.25 mm) and the acceleration curve (on the
  finger's speed: 60% below 7 mm/s for precision, 5 pixels a millimetre
  to 25 mm/s (at 100% scale: `TouchpadMove` multiplies by the scale of
  the screen the pointer is on), faster ones gaining up to 1 + 0.35 × the acceleration
  setting; the speed setting doubles everything every 6 steps);
- `Server.TouchpadPalms`: unconfident contacts, contacts larger than 25
  mm, touches starting at the left or right side (an eighth of the pad,
  at most 8 mm) that do not leave it within 200 ms, touches starting
  within the typing delay after a key;
- `Server.TouchpadTaps`: libinput's timings - fingers lifting within 180
  ms having moved under 2 mm are a tap (1 left, 2 right, 3 middle); a
  one-finger tap holds left 300 ms for tap-and-drag (touch again and
  move) or a double click (touch again and lift); drag lock keeps a drag
  through a lift of up to a second;
- `Server.TouchpadScrolling`: 7 mm a wheel step at normal speed, natural
  or not, mostly-one-axis movements locked to it; a flick (over 30 mm/s
  in the last 80 ms) goes on, halving every 250 ms, until under 6 mm/s
  or a touch;
- `Server.TouchpadGestures`: two fingers scroll (their centre moves 1.5
  mm) or pinch (their distance changes 4 mm and over twice the centre's
  movement; a zoom step every 10%); three or four swipe after 10 mm, a
  further sideways step every 25 mm;
- `Server.TouchpadEngine`: follows the fingers and decides by how many
  count: one moves the pointer (or edge-scrolls), two scroll or pinch,
  three or four swipe; after a gesture of several fingers nothing moves
  the pointer until all have lifted. A clickpad's click is the left
  button, the right with two fingers or in the bottom right corner (each
  as set), the middle with three; while it is held the finger that moves
  drags.

`Server.Touchpad` puts the kernel's events back into frames, keeps the
settings and the timers (`TouchpadWaitTime` joins the main loop's wait),
and turns the touchpad off (releasing what it held) by its setting or
while a mouse is connected if asked. `Server.Input` carries out the
actions: motion (into a pointer lock too), buttons (left-handed swaps
apply), the wheel - whole steps, the rest kept -, a pinch as Ctrl and
the wheel, and swipes as the shell's own keys (`Server.TouchpadShortcuts`)
sent down the keyboard path, so the hotkeys take them: up Super+Tab (the
overview), down Super+D, sideways either Alt+Tab with Alt held while the
fingers stay (each step another Tab, lifting picks) or Ctrl+Super+Left
and Right (virtual desktops). Keys other than modifiers note typing.

## Settings

`userland/lib/windowing/Windowing.TouchpadOptions.pas` lists every
setting with its key, range and default (Windows' precision touchpad
defaults): `On`, `OffWithMouse`, `Speed` (1-20), `Acceleration` (0-10),
`TapToClick`, `TapAndDrag`, `DragLock`, `FingerCountClick`,
`RightClickArea`, `TwoFingerScroll`, `EdgeScroll`, `NaturalScroll`,
`HorizontalScroll`, `KineticScroll`, `ScrollSpeed`, `PinchZoom`,
`ThreeFingerSwipes` and `FourFingerSwipes` (0 nothing, 1 windows, 2
desktops), `PalmRejection`, `OffWhileTyping`, `TypingDelay` (ms).
They travel packed in a message's text (two bytes each):
`RequestGetTouchpadSettings` (70), `RequestSetTouchpadSettings` (71),
answered by `EventTouchpadSettings` (161, with how many touchpads the
server has heard from and how many mice are connected).
`Windowing.TouchpadSettings` asks and changes them and keeps them in the
settings group `Touchpad`, as the mouse's: the server starts from the
system's (`Server.RememberedSettings`) and follows their changes
(`Server.LiveSettings`); the session manager hands it the user's at login
(`Session.UserSettings`). The Control Panel's Touchpad page
(`ControlPanel.TouchpadPage`) shows them on four tabs, built from the
table.

## Testing

- `make touchpad-test`: HID over I2C's descriptor and commands byte for
  byte, a five-finger parallel precision touchpad descriptor and a
  PixArt-like hybrid one read into layouts and features, their reports
  into frames (lifts, vanished contacts, hybrid frames, a frame cut
  short), the AMD pin bits and a connected pin's register, the
  DesignWare counts, its transfers' spin and wait times and the missed
  interrupt rule, and the legacy IRQ programming;
- `make intel-touchpad-test`: the LPSS platforms (51E8: 133 MHz, 42 /
  171 / 208 ns; Gemini Lake 31B4: 313 / 171 / 290; Apollo Lake 5AB4:
  207 / 171 / 208; Broxton; the UART and SPI ids) and their DesignWare
  counts, FMCN-style packages (two elements ignored) and the SDA hold
  register; the Alder Lake-P and Meteor Lake-P layouts (GPIO 332 to
  `GPP_E12`, pad 238, every register offset and bit) and the Broxton
  class communities by `_UID`; interrupt `PADCFG0` values; the
  companion's `_ADR`; ELAN's quirk;
- `make touchpad-gesture-test`: the engine (above);
- `make acpi-device-test`: the connection resources (also as iasl writes
  them, and from a method `_CRS` that concatenates templates) and `_DSM`.

QEMU has no DesignWare I2C, LPSS, AMD or Intel GPIO; the drivers only
find nothing there. On a real laptop the boot log is the feedback: see
[Trying drivers on a real PC](real-hardware.md).
