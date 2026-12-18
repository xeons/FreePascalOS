# Game controllers

<!-- summary: /dev/gamepads (per-open event queues, descriptions, state, rumble, lights), the USB drivers for HID pads, Xbox 360, Xbox One/Series (GIP), DualShock 3/4 and DualSense, virtual controllers for tests, Sys.Gamepads and the gamepads command, gamepads.h, SDL 3's, GLFW's and RetroArch's drivers -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## /dev/gamepads

Keyboards and pointers reach programs only through the display server
(one reader of `/dev/events`, the focused window gets the keys). Game
controllers are read by the games themselves, through their libraries,
as on other systems: `/dev/gamepads` (`kernel/io/Io.Gamepads.pas`, the
ABI in `shared/Abi.Gamepads.inc`) may be opened by any program any number
of times, and each open has events of its own.

**Slots.** Every controller takes a slot, 0 to 15, kept until it goes;
its *generation* changes when a slot is reused, so a program can tell a
new controller from the one it knew. `ControlGamepadListConnected` (504)
gives the connected slots as a bit set.

**Description** (`ControlGamepadDescribe`, 500): the bus (USB, or virtual),
the USB vendor, product and version, the protocol (HID, Xbox 360, Xbox
One, DualShock 3, DualShock 4, DualSense), its name, the layout, the
numbers of buttons, axes, hats and touch points, the player number, and
its features: rumble, trigger rumble, a light bar's colour, player
lights, a touch pad, motion sensors, a battery.

**The standard layout.** Pads whose protocol is known (every Xbox and
PlayStation pad) say `GamepadLayoutStandard` and report their buttons
and axes in one order, which SDL's and GLFW's gamepads, the W3C Gamepad
API and RetroArch's profile all map at once: buttons South, East, West,
North (A, B, X, Y on an Xbox pad; Cross, Circle, Square, Triangle on a
PlayStation one), Back, Guide, Start, the stick clicks, the shoulders,
the D-pad's four directions, Misc (Share, Create, Mute), the paddles,
the touch pad's click; axes left X and Y, right X and Y (-32768 to
32767, down and right positive) and the triggers (0 to 32767). Other HID
controllers say `GamepadLayoutRaw`: their buttons in the order of their
HID usages, their axes where Linux's event devices put them (X, Y, Z,
Rx, Ry, Rz, throttle, rudder, wheel, ...), their hats; libraries map
them by vendor and product with their databases (SDL's and GLFW's carry
the Linux entries).

**Events** (`read`, `struct fpos_gamepad_event`, 32 bytes: time in
microseconds, slot, kind, code, value, x, y, z): connected,
disconnected, button, axis, hat, touch, gyroscope (millidegrees a
second), accelerometer (thousandths of a metre a second squared),
battery. Buttons, hats, connections and the battery are queued for
every open; axes, touch points and motion only mark what changed, and a
read gives their latest values, so a stream of stick motion cannot fill
a queue (no event is lost that matters). `poll` says when there is
something to read. An open starts with a connected event for every
controller already there.

**State** (`ControlGamepadGetState`, 501): the buttons as a 64-bit set,
the axes, hats, touch points, the motion sensors, the battery's level
and state, the number of reports.

**Rumble and lights** (`ControlGamepadSetRumble`, 502: the low and high
frequency motors and, on Xbox One and Series pads and the DualSense, the
trigger motors, 0 to 65535, until set again;
`ControlGamepadSetLights`, 503: the player number for the pad's player
lights, a light bar colour). The last asked of any program wins. The
motors run on behalf of the open that last started them: closing it
stops them, so a game that exits or crashes mid-rumble leaves no pad
shaking (libraries time their rumble themselves, as SDL's
`SDL_RumbleGamepad` duration).

## The drivers

`Drivers.UsbGamepads` is the USB class driver, offered each interface
before the HID driver (so game pads are not taken for pointers). It
opens the interrupt IN endpoint, and the interrupt OUT endpoint when
there is one (xHCI's interrupt OUT transfers were added for it); HID
pads with no OUT endpoint get their output reports as SET_REPORT
requests. The protocols are plain Pascal with no kernel dependencies, in
`kernel/drivers/gamepads`, so `make gamepad-report-test`
(`tools/GamepadReportTest`) runs them on the host against recorded and
built reports:

- `Drivers.HidGamepadReports`: any HID interface whose report descriptor
  has a Joystick, Game Pad or Multi-axis Controller application
  collection: buttons, axes (scaled from their logical range) and hat
  switches from the descriptor.
- `Drivers.Xbox360Reports`: wired pads (class FFh, subclass 5Dh,
  protocol 01h) and the Xbox 360 Wireless Receiver's four pad links
  (protocol 81h: pads coming and going, the battery). Player lights
  (the ring round the Guide button) follow the slot, rumble on both
  motors.
- `Drivers.XboxOneReports`: Xbox One and Series pads and third-party
  pads that speak the Game Input Protocol (FFh/47h/D0h, found by the
  interface's class, not a list of ids): the power-on message,
  acknowledgements, the Guide button (a message of its own), the Series
  pad's Share button, rumble on all four motors (the triggers' impulse
  motors included).
- `Drivers.PlayStationReports`: the DualShock 3 (started with its
  feature reports; player lights), the DualShock 4 (both versions and
  Sony's wireless adapter), the DualSense and the DualSense Edge (its
  function buttons and paddles): sticks, triggers, the touch pad's two
  points and its click, the gyroscope and accelerometer, the battery,
  rumble, the light bar's colour and player lights.

`Drivers.GamepadHosts` is what every transport shares: the protocol
state under a spin lock, the slot, and the "Gamepads" thread that sends
what a protocol queued (reports arrive at dispatch level, programs'
rumble with `Io.Gamepads`' lock held; neither may wait).

**Virtual controllers** (`Drivers.VirtualGamepads`,
`/dev/gamepadinjector`, root's alone). QEMU emulates no game controller,
so tests make their own: a controller of any of the protocols, with the
vendor and product of the USB device it imitates (reported as a USB
device, so libraries match it as the real one), fed reports exactly as
its endpoint would give them, through the same protocol code. What the
protocol sends it (handshakes, rumble, lights) is kept for the test to
read back. Closing the injector disconnects its controllers.

## Userland and C

`Sys.Gamepads` (Pascal: `TGamepads` over `/dev/gamepads`,
`TGamepadInjector`) and the `gamepads` command: `gamepads` lists the
controllers; `watch [SECONDS]` prints events; `state SLOT`; `rumble SLOT
LOW HIGH [MS] [LT RT]`; `player SLOT N`; `color SLOT R G B`; `inject
xbox360|hid [NAME]` (root) makes a virtual controller driven by lines on
standard input (`press south`, `axis leftx 32767`, `sleep 500`,
`outputs`, `quit`). coretest's `gamepadtest` checks the device, the
events and state of virtual pads of every protocol, rumble and lights.

C programs include `<freepascalos/gamepads.h>`: the ABI's structures and
constants and inline helpers (`fpos_gamepads_open`, `_connected`,
`_describe`, `_get_state`, `_set_rumble`, `_set_player`, `_set_color`).

## The libraries' drivers

**SDL 3** (`ports/devel/sdl3`, `src/joystick/freepascalos`): every
controller is an SDL joystick; standard-layout pads get a mapping made
from the layout (so they are SDL gamepads whatever their ids), raw ones
are mapped by SDL's database (its Linux entries, which the system's
axis order matches). Rumble, trigger rumble, the LED (light bar), player
index, the touch pad, the gyroscope and accelerometer as SDL sensors,
and the battery are there. `sdltest gamepad` (root) checks them on
virtual controllers.

**GLFW** (`ports/graphics/glfw`, `src/fpos_joystick.c`): joysticks and
gamepads by the same rules; standard pads get a mapping string of their
own, raw ones GLFW's database. `glfwtest gamepad` (root).

**RetroArch** (`ports/emulators/retroarch`): the `freepascalos` joypad
driver (docs/architecture/retroarch.md); standard pads are configured by
its built-in "FreePascalOS Gamepad" profile.

**Java** (LWJGL): GLFW's and SDL's joysticks are the system's, so
Minecraft's controller mods and LWJGL games see them.

## Not yet

Bluetooth controllers (the system has no Bluetooth HID yet: Xbox
wireless pads over Bluetooth, the DualShock 4 and DualSense over
Bluetooth), the DualSense's adaptive trigger effects beyond rumble (the
report's effect bytes are there, no API asks for them), the Xbox
Wireless Adapter (its own radio protocol), force feedback on HID
joysticks (PID reports), and audio through a pad's headset jack. See
TODO.md, "RetroArch and emulation".
