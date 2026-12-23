# Driver framework: user-mode drivers, U1 as built

<!-- summary: user-mode drivers stage U1 as built: USB interface grants with bus rings, the transfer policy, keyboard light and game controller classes through the relay, the driver index from package manifests, dual mode and its switching, qmk-backlight and gamepad-vendor in user mode, the usbtest driver, unplug and crash handling, interrupt to event latency in both modes, tests, what to try on real hardware, corrections to the design -->

Status: **built** (stage U1 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section), on top of [U0](driver-framework-user-mode-u0.md).
This note says what exists, how it was tested, what it measured, and
where building it changed the design.

| Stage | State | Where |
|---|---|---|
| U0 | built | [U0 as built](driver-framework-user-mode-u0.md) |
| **U1** | built: host test and QEMU test pass; real QMK keyboard and real pads untested; input latency over budget in QEMU (below) | `kernel/relay` (`Relay.UsbDevices`, `Relay.BusRing`, `Relay.UsbPolicy`, `Relay.Classes`, `Relay.LightClass`, `Relay.GamepadClass`, `Relay.Index`, `Relay.Latency`, `Relay.VirtualUsb`), `kernel/io/Io.EventLatency.pas`, `userland/lib/driver` (`Driver.UsbBus`, `Driver.GrantUsbBus`, `Driver.UsbClass`, `Driver.UsbReplay`, `Driver.Manifest`), `userland/lib/drivers/{qmk-backlight,gamepad-vendor,usbtest}` |
| U2 to U6 | not started | |

## What exists

- **USB interface grants** (`DriverBusUsbInterface`). A user-mode
  driver bound to a USB interface node gets a grant whose description
  (`ControlGrantUsbDescribe`, `TAbiGrantUsbDescription`) has the
  device's ids and release, the interface's number, class and
  endpoints, the HID report descriptor's length and the location. The
  host opens the grant's **bus ring** (`ControlGrantUsbOpenRing`,
  `Relay.BusRing`): a section of U0's layout and two events, the host
  submitting `DriverUsb*` transfers (control with the setup packet in
  `Code`, interrupt IN and OUT, bulk IN and OUT, clear halt), the
  kernel completing them. Every submission is checked first by
  `Relay.UsbPolicy` (below), then:
  - **interrupt IN** reads wait for the interface's report handler
    (`UsbStartInterruptIn`, started once for the endpoint), which
    completes the oldest waiting read at dispatch level, with the
    report's arrival time (microseconds since boot) in the completion's
    `Offset`; with no read waiting it keeps up to 16 reports, dropping
    the oldest (counted, `ReportsDropped`);
  - control, interrupt OUT, bulk and clear halt run on the ring's own
    kernel thread (`RelayBus`), one at a time, through the xHCI
    driver's synchronous calls;
  - a cancel entry (`DriverRequestCancel`) completes a waiting read
    with `ErrorInterrupted`; a transfer past its deadline fails with
    `ErrorTimedOut`; after an unplug every waiting and new transfer
    fails with `ErrorNoDevice`.
- **The transfer policy** (`Relay.UsbPolicy`): control transfers to
  the interface (class, vendor, and the standard requests that read),
  to one of its endpoints (`GET_STATUS` only), or to the device for
  `GET_STATUS`, `GET_DESCRIPTOR` and `GET_CONFIGURATION`; everything
  that changes shared state is refused (`SET_ADDRESS`,
  `SET_CONFIGURATION`, `SET_FEATURE`/`CLEAR_FEATURE` on the device,
  `SET_INTERFACE`, `SET_DESCRIPTOR`, requests to "other", vendor and
  class requests to the device). Interrupt and bulk transfers go only
  to the interface's own endpoints, of the right type and direction.
  A data stage is at most 4 KiB (one pool page) and its length is the
  setup packet's `wLength`.
- **Classes through the relay** (`Relay.Classes`). A user-mode driver
  of a class that is not the test class does not get a class device
  of its own: the relay posts four `DriverControlClassEvent` reads and
  the driver completes them with `TAbiDriverClassEvent`s, which the
  relay turns into the kernel's class calls; the kernel's side of the
  class is the relay's.
  - **Keyboard light** (`Relay.LightClass`): `LightPublished` registers
    a light with `Io.KeyboardBacklight` (`RegisterKeyboardLight`) whose
    set and get routines send `DriverControlLightSet` and
    `DriverControlLightGet` to the driver; `LightLostLevel` is
    `KeyboardLightLostLevel`. The routines don't wait for the driver:
    a set is noted and sent by the relay's worker, a get answers the
    last level the driver reported. After a restart the relay sends the
    level wanted again.
  - **Game controller** (`Relay.GamepadClass`): `GamepadConnected`
    connects a pad (`ConnectGamepad`) with the driver's description,
    `GamepadState` updates it and records the latency from the
    report's arrival, `GamepadDisconnected` disconnects it. Rumble and
    lights from `Io.Gamepads` (called with its lock held) are noted
    and written to the driver (`DriverControlGamepadRumble`,
    `DriverControlGamepadLights`) by the worker. A pad keeps its slot
    across a restart: it is unconfirmed until the new instance connects
    it again (within 3 s, else it is disconnected); its player lights
    are set again on connect.
- **The driver index** (`Relay.Index`) holds the user-mode and
  dual-mode drivers the kernel knows (16): the built-in dual-mode
  drivers register themselves at boot (`RegisterDualModeDriver`), the
  driver service adds each installed package's manifest
  (`DriverServiceRegisterDriver`, `TAbiDriverServiceDriver`) and then
  says it is done (`DriverServiceIndexDone`). A user-mode-only driver
  becomes a USB interface driver description registered late
  (`RegisterLateUsbInterfaceDriver`, `Io.DeviceManager`'s
  `RegisterLateDeviceDriver`), matched and ranked as built-in ones are,
  whose probe binds the interface to a relay. Test drivers
  (`test = true`) are taken only with `driver.test=usb`.
- **Dual mode**: `qmk-backlight` and `gamepad-vendor` are built into
  the kernel and installed as packages. The kernel's build matches the
  device as before; when the driver runs in user mode
  (`DualModeDriverRunsInUserMode`) its probe binds the interface to a
  relay running the package instead of driving it (`Relay.UsbDevices`,
  `BindUsbInterfaceToRelay`). Which mode, first that says:
  `driver.mode=NAME:user|kernel` on the kernel's command line; `drivers
  mode NAME user|kernel` at run time (kept in `/etc/drivers/modes`,
  which the driver service applies when it registers the package at the
  next boot); the manifest's first `mode`; the built-in default (user
  for both). A mode change applies to devices bound after it (plugged
  in again, or the next boot); a bound device keeps its driver. A
  device of a dual-mode driver in user mode whose package is not
  installed waits for it (`RelayStateWaitingForDriver`); there is no
  fall back to the kernel's build.
- **Packages** are folders `/lib/drivers/NAME/` with `NAME.so` and
  `driver.toml` (`Driver.Manifest` reads the subset U1 uses: `name`,
  `version`, `mode`, `memory-limit`, `test`, `[publishes] classes`,
  `[[match]]` tables with `bus`, `id` lists (`usb:vVVVVpPPPP`),
  `class` (`CC/SS/PP` with `*`), `device-class`, `interface`,
  `release`, `rank`, `property.NAME`). `driverhost` loads
  `/lib/drivers/NAME/NAME.so`.
- **libdriver**: `Driver.UsbBus` (`TUsbDeviceBus`: describe, submit,
  cancel, take completions; transfer builders), `Driver.GrantUsbBus`
  (the bus over the grant and its ring; the host waits on its
  completion event too), `Driver.UsbClass` (`TUsbClassDriver`: the
  class event reads and the event queue, which drops the oldest state
  when full; requests and bus completions routed to the driver),
  `Driver.UsbReplay` (a modelled bus, a recording bus writing text
  captures, a strict replay bus), `Driver.Manifest`.
- **The drivers**:
  - `qmk-backlight` (`QmkBacklight.Driver`): two interrupt IN reads
    posted, one VIA command in flight with a 100 ms timer; asks the
    protocol version, then the brightness of the RGB matrix, LED
    matrix and backlight channels in turn; the first that answers is
    published (`QMK keyboard VVVV:PPPP`). The VIA units
    (`Drivers.QmkVia`) are the kernel build's.
  - `gamepad-vendor` (`GamepadVendor.Driver`): Xbox 360 (wired and
    the wireless receiver's pads), Xbox One and Series, DualShock 3
    and 4, DualSense on USB. The protocol units
    (`kernel/drivers/gamepads`) are the kernel build's: reports read
    into the same `TAbiGamepadState`, messages made byte for byte
    alike and sent as the kernel sends them (interrupt OUT, or
    `SET_REPORT` output and feature reports and `GET_REPORT` feature
    reports to the interface). The kernel's `gamepad-vendor` is the
    vendor half of the old `Drivers.UsbGamepads` (Microsoft's vendor
    class interfaces, Sony's products by id); generic HID game
    controllers stay with the kernel's `gamepad` driver.
  - `usbtest` (test, `driver.test=usb`): QEMU's USB keyboard (0627:0001)
    in user mode; its class device (`/dev/usbtestN`, test class) gives
    each read the next key report with its arrival time.
- **Virtual devices for the tests** (`Relay.VirtualUsb`,
  `driver.test=usb-virtual`): a QMK keyboard's raw HID interface
  (32AC:0012, VIA 12, an RGB matrix channel) and an Xbox 360 pad
  sending a report every 20 ms, behind the relay's USB back end
  (`TRelayUsbBackend`), driven by the real packages.
- **Unplug**: the interface's removal handler
  (`UsbAddRemovalHandler`) marks the bus ring gone (every transfer
  fails `ErrorNoDevice`), asks the relay's worker to remove the
  device and waits (5 s at most): the instance is told
  `SurpriseRemoved`, then fenced, ended and reclaimed, waiting class
  requests fail with `ErrorNoDevice`, the class's registrations
  (light, pad) are withdrawn, and the relay record is kept to be used
  again (`RelayStateRemoved`). The node's ledger check then finds
  nothing left: the bus ring's section, events and thread are the
  node's, opened under its ledger owner and closed at every reclaim.
- **Crash**: as U0 (fence, reclaim, restart). The bus ring closes with
  the host; transfers in flight are dropped; the interrupt IN pipe
  keeps running (it can't be stopped), and its reports wait for the
  next instance's ring.
- **Showing it**: `drivers` lists a relay's USB interface (node,
  dual mode, transfers, failed, reports dropped), `drivers index` the
  index, `drivers mode`, `drivers latency [clear]`; `devices show` and
  Device Manager's Driver page say where a node's driver runs (kernel
  or user mode), and for user mode the relay's state, the host process
  and its restarts (`TAbiDeviceBinding`'s new fields).
- **Interrupt to event latency** (`Io.EventLatency`): up to 8 named
  paths, the last 1024 samples each, percentiles on request
  (`ControlRelayLatency`, `drivers latency`). Kernel mode: `usb-keyboard`
  (the HID boot keyboard's report handler to the key event) and
  `gamepad` (`Drivers.GamepadHosts`, report to `UpdateGamepad`). User
  mode: a path per driver (`usbtest`, `gamepad-vendor`, `qmk-backlight`)
  from the report handler (the completion's `Offset`) to the class
  read completed (`usbtest`) or `UpdateGamepad` (`gamepad-vendor`).

## Tests and measurements

- `make usb-driver-replay-test` (host, 129 checks): the policy (23
  cases), every package's manifest and broken ones, `qmk-backlight`
  against modelled keyboards (VIA with each channel, no VIA, no
  lights, an answer that never comes, unplugged with a set in flight),
  `gamepad-vendor` against modelled Xbox 360, Xbox Series and
  DualSense pads (states compared field for field with the kernel's
  protocol units reading the same reports; rumble and lights as the
  kernel sends them, with and without an OUT endpoint; refused
  interfaces; unplugged), `usbtest` against a modelled QEMU keyboard
  (`SET_CONFIGURATION` refused, reads with their report time,
  cancelled, unplugged), and each driver replayed on its recorded
  capture (`tools/UsbDriverReplayTest/captures`). `make
  gamepad-report-test` and `make driver-ring-test` pass unchanged.
- `make usb-user-mode-driver-test` (QEMU, 43 checks): see the
  script's header. Among them: usbtest restarted 4 times by
  `crash-every=2` while 12 reads completed, a read waiting at the
  unplug failed `ErrorNoDevice` and the ledger found nothing left;
  `qmk-backlight` and `gamepad-vendor` each restarted 5 times, the
  light then took 70 %, the pad kept its slot.

Interrupt to event latency, QEMU under KVM (4 virtual processors, the
development machine), `drivers latency`:

| Path | Mode | Events | Median | 99 % | Max |
|---|---|---|---|---|---|
| `usb-keyboard` (QEMU usb-kbd, kernel HID) | kernel | 80 | 9 us | 12 to 60 us | 60 us |
| `usbtest` (QEMU usb-kbd, report handler to the read completed) | user | 14 | 418 us | 511 us | 511 us |
| `gamepad-vendor` (virtual Xbox 360 pad, report to `UpdateGamepad`) | user | 2713 | 317 us | 661 us | 921 us |

User mode adds about 300 to 400 us in QEMU: the completion put in the
bus ring, the host woken from its wait, the driver, a class event
completed into the request ring, the relay's completion routine. That
is **over** the design's 200 us budget for input devices; U0's echo
round trip (about 30 us median, no device) says the extra is mostly
the two wake-ups (host, then the relay's worker for the class call)
under KVM's idle exits, not the copying. To measure on the laptops:
`drivers latency clear`, use the device a minute, `drivers latency`;
then `drivers mode NAME kernel`, plug it in again, repeat. Before the
"later" drivers of U6 move, the wake path needs a look (spinning a
little before sleeping in the host, completing class events from the
host's thread without the worker).
- `make user-mode-driver-test`, `make usb-nodes-qemu-test`, `make
  usb-ledger-qemu-test` pass.

### On real hardware

Not tried yet. On the **Framework Laptop 16** (QMK keyboard module):

1. boot normally; `drivers` should list `qmk-backlight` running for
   the keyboard module's raw HID interface (and the numpad's or
   macropad's if fitted), `devices show` on that node should say
   "qmk-backlight runs in user mode";
2. `powerstat` shows the keyboard backlight; set it from Control
   Panel's laptop page or `usbdrivertest light 40`; Fn+Space changes it
   and the next refresh reads it back;
3. `drivers inject qmk-backlight crash-every=2` for a minute, then
   `clear`: the light still follows the setting, `drivers` shows the
   restarts;
4. `drivers mode qmk-backlight kernel`, unplug and replug the module
   (or reboot): the kernel's build drives it; `drivers mode
   qmk-backlight user` to go back.

With a **real game controller** (Xbox 360 or One/Series on a cable,
DualShock 4, DualSense):

1. plug it in; `drivers` lists `gamepad-vendor` running, `gamepads
   list` shows it, `gamepads watch` follows the sticks;
2. `gamepads rumble SLOT 40000 40000 500`, `gamepads player SLOT 2`,
   `gamepads color SLOT 255 0 0` (Sony);
3. `drivers latency clear`, play for a minute, `drivers latency`:
   the `gamepad-vendor user` path; then `drivers mode gamepad-vendor
   kernel`, replug, repeat: the `gamepad kernel` path;
4. `drivers inject gamepad-vendor crash-every=2` while playing: the pad
   keeps its slot and comes back within about 150 ms each time.

## Design corrections from U1

- **Dual mode shares the protocol units, not the transport.** The
  design had one driver compiled twice, `libdriver` offering the bus
  client units under the kernel's names. The two builds instead share
  the pure protocol units (`Drivers.QmkVia`, `kernel/drivers/gamepads`,
  plain Pascal, already host-tested) and each has its own transport:
  the kernel's binds and calls xHCI's routines, the user-mode one is a
  `TUsbClassDriver` over a bus ring with AnsiString and classes. The
  units are compiled into the package (`DRIVER_SHARED_UNITS`), so the
  reports read and messages made are the same code.
- **A bus ring per grant, opened by the host.** Transfers do not share
  the request ring (which is the relay's, in the other direction): the
  host opens a ring of its own with the grant, and it lives with the
  host instance.
- **Interrupt IN pipes are not per instance.** xHCI's interrupt IN
  pipes can't be stopped once started, so the relay starts each one
  once and routes its reports to whichever ring is open; between
  instances reports are kept (16) only while a ring is open, else
  dropped.
- **Classes are relayed, not registered by the driver.** A user-mode
  driver has no kernel class device of its own; it completes the
  relay's posted class event reads and the relay calls the kernel's
  class. The relay keeps the class state (the light's wanted level,
  the pad's slot, rumble and lights) and gives it to a new instance.
- **The index is the kernel's, filled by the service.** The driver
  service reads the manifests at each start and registers them (no
  stored index file); built-in dual-mode drivers register themselves.
  The mode kept by `drivers mode` is the service's file.
- **Drivers registered late don't see nodes already there.** A
  user-mode-only driver's description is registered when its manifest
  arrives; nodes bound before (to a kernel driver) or left without a
  driver are not offered to it again until they are plugged in again.
  The rank rule "more conditions outrank fewer" is not implemented:
  ranks are the main note's (vendor and product, class).
- **A mode switch waits for the next bind**, and a user-mode device
  without its package waits instead of falling back to the kernel's
  build, so a missing package is visible.
- **HID grants** (a top-level collection of a HID device) are not
  built: the QMK raw HID interface is a USB interface of its own, so a
  USB interface grant covers it.
- **Relay records are used again** after a removal (incarnation
  counted; a request for the old incarnation's class device fails).
  `RelayMaximumListed` (16) is below `RelayMaximumRelays` (32):
  `drivers` lists the first 16.
