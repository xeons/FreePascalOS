# Terminals and job control

<!-- summary: Ctrl-C, job control, pseudo-terminals -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Ctrl-C

Processes belong to process groups (inherited, or a new group led by the
new process). Every terminal - the console and each pseudo-terminal -
has a foreground group. When a terminal's interrupt key mode is on (the
default; `stty -isig` turns it off), Ctrl-C does not reach the input
buffer: the terminal notes it (`Io.LineDiscipline`) and a deferred call
wakes the `terminal-signals` system thread (`Io.TerminalSignals`,
`Processes.TerminalSignals`), which asks every process of that
terminal's foreground group to end with the reason "interrupt", except
processes that asked to ignore it: a process that takes that request
(see "Notifications and requests to end") is told and decides itself,
any other ends with exit status 130. If it asked none (an interactive shell waiting at its prompt
is the foreground), Ctrl-C is passed to the reader as a character, and
the shell's line editor clears the line. The interactive shell runs each
foreground pipeline in a new group and makes it the foreground group
while it waits. While the shell itself is busy (a loop made only of
builtins) nobody reads the character; the terminal also remembers that an
interrupt is pending, and the shell asks for it between commands with
the console control request `ControlTakePendingInterrupt`, which answers
once per key press and removes the Ctrl-C from the input.

## Job control

Ctrl-Z goes the same way as Ctrl-C and stops the foreground group
(sparing the same processes). Stopping works like ending a program
(Processes.Stopping): `StopProcesses` marks the process and alerts its
threads, and each user thread waits on the process's continue event at
its next safe point (the same points as for termination). A stopped
thread clears its alert first (`ClearCurrentThreadAlert`), so its wait
blocks; a request to end the process sets its flag before alerting, so
it still gets through. When the last active thread has stopped the
process counts as stopped and `WaitForProcessChange` reports it once
(`WaitStatusStopped`); `ContinueProcesses` signals the continue event.
Targets are a process id, a process group (negated) or the caller's own
group.

A system call cut short by the stop's alert returns ErrorInterrupted;
the dispatcher then waits at the safe point and runs the call again once
the process is continued, so programs never see the stop (a timed wait
starts its timeout again). Terminal and pipe transfers therefore report an
alert as "interrupted", not as end of file or a broken pipe. A process
outside the foreground group of its controlling terminal that reads that
terminal stops its own group instead (like SIGTTIN); the restarted read
succeeds once a shell has made it the foreground. The interactive shell
starts each foreground pipeline with `GroupNewInForeground`, so the new
group is the terminal's foreground group before its first program runs
(handing it over afterwards would let a quick reader stop itself).

The shell keeps a job table (`Shell.Jobs`): every background pipeline,
and every foreground pipeline stopped by Ctrl-Z, with the process handles
of its programs. `jobs`, `fg`, `bg`, `wait` and `kill` with `%N` are in
`Shell.JobBuiltins`; `fg` hands the terminal's foreground group to the job
while it waits. Finished jobs are reported before the next prompt, and
stopped jobs are ended (status 129) when an interactive shell exits.
`ps` shows stopped processes as `T`.

## Pseudo-terminals

A pseudo-terminal is a terminal that a program shows (a terminal window)
instead of the screen. What makes a device a terminal is its **line
discipline** (`Io.LineDiscipline`), shared by the console and every
pseudo-terminal: the input ring (filled from any level, dropping what
does not fit, or from a thread that waits while there is no room), line
editing with echo (Backspace takes back a whole UTF-8 character),
character-at-a-time reading with its read limits, Ctrl-D as end of
file, the interrupt key mode (Ctrl-C and Ctrl-Z noted for the signal thread, see "Ctrl-C"), the
pending interrupt, the modes, the window size and the foreground group,
readiness events for waiting (`Readable`: a read would not wait;
`InputRoom`: typing would not wait) and the hang-up. Echo goes to the
terminal's output routine: the kernel log's outputs for the console
(`Io.Console`), the master's output buffer for a pseudo-terminal.
`Io.TerminalRequests` handles reads and the console control requests
for any terminal device (`ControlGetConsoleMode` to
`ControlSetConsoleSize`, `ControlGetTerminalNumber`, the read limits and
`ControlFlushConsoleInput`); every terminal device points at its line
discipline (`TDeviceObject.Terminal`).

**Reading keys.** A full-screen program (an editor, a pager, a text
user interface) reads without line editing, and needs what Unix
terminals give it through termios:

- *Enter as it is.* Without line editing Enter reads as a line feed;
  with `ConsoleModeKeepReturn` (termios without `ICRNL`, which
  `CFMakeRaw` clears) it reads as the carriage return (13) a terminal
  sends, so a program can tell Enter from Ctrl-J.
- *Read limits* (termios' `VMIN` and `VTIME`, in milliseconds):
  `ControlSetConsoleReadLimits` with the fewest characters a read waits
  for and a timeout. The default, 1 and none, is what reads always did:
  wait for one character and take whatever else is there. Minimum 0 and
  a timeout waits at most that long for the first character (a read of
  0 bytes when nothing came); minimum 0 and no timeout never waits (a
  poll for keys); a minimum and a timeout let the timeout run between
  characters once the first came, which is how a program tells Escape
  alone from the start of an escape sequence (an arrow key sends
  `ESC [ A` in one go; a lone ESC is followed by nothing within 0.1 s).
  The line discipline waits for the next character with a deadline
  (`WaitForCharacterWithin`, polling the serial console as before) and
  stops early when the program is alerted (a read that took nothing
  then reports "interrupted", one that took some returns them).
  Setting the mode puts the default limits back: a program that never
  heard of them (the shell's line editor, which sets its mode before
  every line) is never left with the limits of a program that ended
  without restoring them, so a program sets its limits after its mode.
- *Throwing typed input away*: `ControlFlushConsoleInput` (`TCSAFLUSH`,
  `tcflush`).
- *The window size* and its changes: `ControlGetConsoleSize`, and the
  terminal-resized notification (below; `Sys.TerminalResizes`).

`Sys.Console` has them as `SetConsoleReadLimits`,
`GetConsoleReadLimits` and `FlushConsoleInput`; Pascal programs
written for Unix use them through the `termio` unit (see "The runtime
library").

`CallCreatePseudoTerminal(TerminalAddress, Size)` takes a pair from the
pool (`Io.PseudoTerminals`: up to 16, made as first needed, reused once
both sides are closed; devices are never removed) and fills a
`TAbiPseudoTerminal`:

- `OutputHandle` and `InputHandle`: the master side (an unnamed device
  of the `ptmaster` driver) opened for reading and for writing, so each
  can be waited on for what it is for. Reading gives what programs
  wrote to the terminal, echo included, as written (a line feed stays a
  line feed: the program showing it goes to the start of the next line,
  as the console does); it waits for some, and gives end of file once
  every handle to the terminal side is closed. Writing types into the
  terminal through its line discipline, so Ctrl-C written there
  interrupts its foreground group; a write waits only while nothing
  fits, then stops where the ring is full, so a writer that waits for
  the handle to be ready never blocks. (A device handle opened only for
  writing is ready when its device's `WritableEvent` is signaled.)
- `TerminalHandle`: the terminal side, `/dev/ptsN` (rw-rw-rw-), told to
  programs as a console (`HandleKindConsole`), so the shell, its line
  editor, `stty`, `less` and the rest treat it exactly like the console.
  Programs' writes wait while the master's 16 KiB buffer is full (a
  window that stops reading holds its programs up, as a slow screen
  would); echo that does not fit is dropped.
- `Number`: N.

`Size` is the window size (rows shl 16 or columns; 0 for 25 by 80). The
program showing the terminal sets the size with `ControlSetConsoleSize`
on either side when its window changes; programs ask with
`ControlGetConsoleSize` (`stty size`), and a change is told to the
processes of the terminal's foreground group that selected
`NotifyTerminalResized` (through the signal thread), and sent to each
of them as SIGWINCH (`TellGroupTerminalResized`; dropped by a process
that neither handles nor blocks it, its default), which C programs
(curses: nano) take. The shell's line editor simply asks before every
line.

Closing the last master handle hangs the terminal up: readers of the
terminal get end of file, writers `ErrorIo`, it cannot be opened again,
and the signal thread asks every process whose controlling terminal it
is to end with the reason "hang-up": those that do not take it
(interactive shells included) end with status 129 (128 + SIGHUP).

**Controlling terminals.** A process has one (`TProcess.ControllingTerminal`,
a terminal device), inherited from its parent; the first program's is
the console. `CreateProcess` with `GroupNewInForeground` starts the
child in a new group that is the foreground group of its controlling
terminal from the start: if the child's standard input is a terminal,
that terminal becomes its controlling terminal (and its children's).
That is how a terminal window starts its shell (`StartOnTerminal` in
`Sys.PseudoTerminals`), and how the interactive shell starts its
foreground pipelines. The controlling terminal is what `/dev/tty`
opens, whose foreground group decides whether reading it stops a
process (reading another terminal never does), and whose hang-up ends
the process. Userland never assumed the console: the shell and job
control use the terminal on standard input; `tty` prints `/dev/ptsN`
there (`ControlGetTerminalNumber`), and `stty rows N cols N` sets the
size.

`ptytest` (run by coretest) checks the two sides (a console and not,
the number, the size set on the master and seen on the terminal,
readiness for reading and for typing, a program writing through
`/dev/ptsN`, an edited line read in line editing mode with its echo),
then an interactive shell on the terminal typed into through the
master: the echo and output of a command, `tty` and `stty size`,
`/dev/tty`, `cat` in line editing mode ended by Ctrl-D, Ctrl-C ending a
`sleep` (status 130), the hang-up ending the shell (129), and a second
pseudo-terminal reusing the first whose master reads end of file once
its program is gone.

**`/dev/ptmx`** (rw-rw-rw-) is the other way to get one, the one C
programs use (`posix_openpt`, `openpty`, `forkpty`): the device has no
driver of its own (`TDeviceObject.OpenInstead`, which
`Io.DeviceFiles.OpenDevice` follows), and opening it takes a new pair
(25 by 80) and opens its master side as asked - for reading and writing
one handle that both reads the output and types into the terminal; its
`ReadyEvent` (output to read) and `WritableEvent` (room to type) make
poll and select see both directions. `ControlGetTerminalNumber` on the
master gives N (`ptsname`, `TIOCGPTN`); the terminal side opens as
`/dev/pts/N` as well as `/dev/ptsN` (the path is mapped onto the device
name, `ClassifyDevicePath`). `grantpt` and `unlockpt` have nothing to
do (the terminal side is rw for everyone and never locked). The ctest
group `terminals` checks the master as one descriptor, the name, the
window size set on the master and seen on the terminal, both
directions, poll, the end of file once the terminal side is closed, and
`openpty` with a line edited and echoed.

**Full-screen programs** (nano, vim and the rest of ncurses' programs,
ports/devel/ncurses) learn what the terminal can do from `TERM` and
the terminfo database. Every program the system starts is told
`TERM=console` (the kernel's first process, logins, services; the
terminal window's shell inherits it), whose description
(`ports/devel/ncurses/files/console.terminfo`) is what both the
framebuffer console and the terminal window carry out: cursor
addressing and movement, erasing, eight colours, reverse video (SGR 7
and 27, which the framebuffer console draws by swapping the pen's
colours), the alternate screen and the cursor's visibility (the window's;
the framebuffer console ignores them), and the keys both send; no
scrolling, scrolling region or insert and delete line (the framebuffer
console scrolls a quarter of the screen at once), so curses redraws. A
line feed also goes to the first column on every terminal here (the
consoles, the window, sshd's output), and curses never moves down with
one. Over ssh the client's own type (xterm-256color ...) comes with
the session. A full-screen program clears `ICRNL` so that Enter reads
as the carriage return (`ConsoleModeKeepReturn`; a line feed is
Ctrl+J), sets its read limits, and takes SIGWINCH when the window
changes size; the system's ssh client passes Enter on as a carriage
return too (its raw mode keeps `ConsoleModeKeepReturn`). The terminal window also has the cursor keys'
application mode (`CSI ? 1 h`: the arrows, Home and End send `ESC O`
instead of `ESC [`) and bracketed paste (`CSI ? 2004 h`, which nano
asks for: pasted text comes between `ESC [ 200 ~` and `ESC [ 201 ~`,
without its escapes, so an editor takes it as text rather than typed
keys). Every terminal speaks UTF-8, and C programs are told so with
`LANG=C.UTF-8` beside `TERM` (docs/architecture/c-library.md,
"Locales"), so curses programs write characters beyond ASCII as UTF-8.
Both the framebuffer console and the terminal window give a character
the columns the C library's `wcwidth` does (`shared/CharacterColumns`,
mlibc's ranges): a wide one (CJK, full-width forms, most emoji) takes
two cells - the terminal window marks the second one
(`WideCharacterRightHalf`; a selection copies the character once, and a
character written over that half blanks the first) - and goes to the
next line whole rather than split at the margin; one that takes no room
(a combining accent, a zero-width space) is left out, so the cursor
stays where curses put it. The console's font has no CJK glyphs, so
there such a character draws as its stand-in, in the first of its two
cells; the terminal window draws what its monospaced font has.
`make git-test` types into nano on the serial console and over ssh with
a pseudo-terminal resized while it runs; `make editors-test` does the
same with vim, and checks UTF-8 text in vim and nano.

The keyboard (Drivers.Ps2Keyboard, IRQ 1) and the serial port
(Drivers.SerialDevice, IRQ 4) are input devices (Io.InputDevice): their
interrupt handlers put characters in a ring, and a deferred call hands
them to waiting read requests. The console opens both devices and always
keeps one read outstanding on each (Io.ConsoleInput); the completion
routine passes the characters to the console's input ring
(DeliverConsoleInput) and a deferred call sends the next read. Without an
I/O APIC there is no serial device and the console polls the serial
port.

Every keyboard turns keys into characters the same way
(Drivers.KeyboardTranslation, one TKeyboardState per keyboard): keys are
numbered as PS/2 scan codes (set 1, with E0 for the extended keys), and
the characters come from a layout (Drivers.KeyboardLayouts: four
levels, plain, Shift, AltGr and Shift+AltGr, dead keys and their
compositions). The layouts are text files read in userland and loaded
into the kernel's slots; the kernel has only US of its own
([Keyboard layouts](keyboard-layouts.md)). A dead key's accent goes on
the next letter (é, è, ê, ë, upper case too); space, or the dead key
again, gives the accent alone, and any other key gives the accent
followed by it.
Characters beyond ASCII are sent in UTF-8; with Num Lock off the keypad
sends cursor and editing keys. The PS/2 driver sets the Caps, Num and
Scroll Lock lights (keyboard command 0xED, answered by interrupts).

**Keyboard layouts and the key repeat.** These tables are the system's
only ones: the console and the display server's input both type through
them, so a layout is chosen in one place, the kernel. The boot's comes
from the system's settings (or `keymap=`), which the system settings
service loads at start; while the system runs, `CallLoadKeyboardLayout`
and `CallSetKeyboardSettings` (root only; `CallGetKeyboardSettings` and
`CallDescribeKeyboardLayout` for anyone, `Sys.Keyboard` in libsystem)
load others, choose the active one, the switching keys and the key
repeat. A new layout is built in a spare table and then made the active
one, so a key typed meanwhile sees one whole layout or the other. The
repeat (`Drivers.KeyboardRepeat`: a delay of 250 to 1000 ms and 2 to
30 repeats a second) is the PS/2 keyboard's own typematic setting
(command 0xF3, the nearest it can do), sent with the lights through
one little command machine: one command of two bytes at a time, each
byte answered by an interrupt, a change that comes meanwhile waiting for
it (`Ps2RunInTurnWithInterrupts` starts a command from a system call in
turn with the interrupt). USB keyboards send no repeats: their driver
repeats the held key with a timer, from the same settings (below). On the
screen the layout is the user's: the display server (root) changes it
for any program (`RequestSetKeyboardSettings`, see below), as it does
the mouse's settings; `keyboardsettings [-r] [-d DELAY] [-s RATE]
[LAYOUT]` (`-l` lists the layouts) goes through the server when one
runs, and otherwise to the kernel, as root only.

The PS/2 keyboard and mouse share the controller's one output byte:
whichever interrupt comes takes every waiting byte and hands each to its
device by the status bit (Ps2ServiceController, under a lock), as an
interrupt that finds the other device's byte first cannot count on the
other interrupt coming (the line may stay raised, and both can run on
two processors at once). While a driver sets the controller or the
mouse up by polling (Ps2BeginPolling .. Ps2EndPolling: the keyboard's
controller configuration, the mouse's setup, at start-up and after
waking), the interrupts leave every byte for the poller: the
controller's own answers come marked as the keyboard's and raise its
interrupt, which, on another processor, could take the answer first and
make the setup fail. Ending, the bytes that came meanwhile are handed
on, as their interrupt has come and gone.

The keyboard's own commands (its lights and its repeat, two bytes each)
are answered through that byte too, one interrupt at a time, so they
must not overlap polling either: at start-up the keyboard sends its
first commands just before the mouse is set up, and an acknowledgement
(FAh) still to come would be read as the controller's configuration
byte, whose write-back then turns the keyboard's port and interrupt off
for good (under TCG the interrupt on another processor can easily lag
that far behind). So Ps2BeginPolling first lets a keyboard command under
way finish (taking its answers itself if no interrupt does, so it works
with interrupts off after waking; it gives up if the keyboard never
answers), keeps the keyboard from starting another
(`Ps2PollingIsRequested`), and throws away whatever is still waiting;
reading the configuration byte also empties the output byte first.
Ps2EndPolling has the keyboard send what it held back (a command cut
off without its answers starts over).

USB HID interfaces (Drivers.UsbHid, the class driver "hid") feed a
keyboard (Drivers.UsbKeyboard) and a pointer (Drivers.UsbPointer). The
driver takes any HID interface with an interrupt IN endpoint, reads its
report descriptor and picks how to drive it (`ChooseHidMode` in
Drivers.HidReports): a boot keyboard interface (03/01/01) in the boot
protocol, unless its descriptor puts a pointer beside the keyboard by
report id; anything whose descriptor has a keyboard or a pointer report
in the report protocol (SET_PROTOCOL on boot interfaces, since the
firmware may have left them in the boot one); a boot mouse whose
descriptor is of no use in the boot mouse protocol (3-byte reports).
In the report protocol each report goes by its id to the keyboard, the
pointer, or nowhere: a receiver's mouse interface typically has report
1 the mouse, 2 consumer control and 3 system control, and only report 1
is used. Keyboard reports in the report protocol (a key array or a
bitmap of keys, and the modifier bits) are turned into the boot form
(`ReadKeyboardAsBoot`), so the keyboard code is the same for both.
Before the report descriptor is read (up to three times, 4096 bytes at
most) the interface gets SET_IDLE 0, as Linux does. An NKRO bitmap that
runs on past E0h (QMK's goes to EFh) does not take the modifiers' place:
the first field of a modifier usage is its. Keyboards and pointers (16
of each) are kept when their device goes: the next device to need one
takes it again, with its name (`usbkeyboardN`), so devices set up again
and again never use them up. A HID interface with neither (raw HID,
a QMK console, vendor pages) is logged as not taken; Linux's hid-generic
binds those too, for hidraw. `make usb-descriptor-test` checks the
configuration walking, report routing and both keyboard forms on the
host, over a two-interface receiver's descriptors written from the HID
specification's examples and a QMK keyboard's four interfaces (the
Framework Laptop 16's keyboard and numpad modules: boot keyboard, raw
HID, the shared endpoint's system, consumer, airplane mode and NKRO
reports, the console). QEMU has no composite HID device.

USB keyboards' interrupt IN endpoint is read over and over (a report
handler called from the xHCI event processing, which queues the next
read). Each 8-byte report is compared with the one before: modifier bits
and the usage codes of up to six held keys give the keys pressed and
released, which are mapped onto the PS/2 scan codes. Each keyboard is an
input device `usbkeyboardN` that the console reads.
- **Key repeat.** A USB keyboard reports only changes (SET_IDLE 0), so
  `Drivers.UsbKeyboard` repeats the newest key pressed itself (not a
  modifier nor a lock key): a kernel timer presses it again after the
  key repeat delay and then at the repeat rate (`Drivers.KeyboardRepeat`,
  read at each repeat, so `keyboardsettings` takes effect at once) until
  it is released, another key is pressed, the keyboard sleeps or is
  unplugged (a removal handler stops it). Reports and the timer's call
  both run at dispatch level, perhaps on two processors: a spin lock per
  keyboard keeps them apart, and the call checks the timer was not set
  again meanwhile (cancelling cannot take back a queued call).
- **Lock lights.** A lock key that changes the locks notes the lights
  wanted (`Drivers.UsbKeyboardLights`) and wakes the "UsbLights" thread,
  which sends them with SET_REPORT (output report) through the HID
  driver's routine: the boot protocol's byte (Num, Caps, Scroll Lock in
  bits 0-2) or, in the report protocol, the output report holding the
  LED page's usages (`Drivers.HidReports` lays output items out like
  input ones; `BuildLightsReport`); a keyboard without one gets none.
  Each change is a log line (`[input] usbkeyboard0 lights: Num Lock Caps
  Lock`); after waking from suspend the lights are sent again.

The input test types on a QEMU USB keyboard (a key held 1.5 s must
repeat 5 to 20 times; Caps Lock capitalizes and lights up), then
unplugs it and types on the PS/2 keyboard; the kernel logs how many
keys each kind delivered (and the USB repeats and lights reports), and
the test checks both. `make usb-descriptor-test` checks the lights
reports of the boot keyboard, a keyboard with report ids, one without
lights, and the boot protocol's.

Input events (Io.InputEvents) are the input for a graphical program:
every keyboard and pointing device as one stream of `TAbiInputEvent`
records (shared/Abi.SystemCalls.inc) read from `/dev/events`. An event
has a time (milliseconds of uptime), a kind, the device it came from (a
source number each driver takes with NewInputSource) and its values:

| Kind | Values |
|---|---|
| key | Code: the set 1 scan code (plus KeyCodeExtended for E0 keys); Value 1 pressed, 0 released; Character: the character typed (0 for none or an escape sequence); Modifiers: Shift, Control, Alt, AltGr and the locks |
| motion | X, Y: relative motion, right and down positive |
| position | X, Y: an absolute position, 0 to 65535 across the screen whatever its resolution (InputPositionMaximum), so it scales to any display and DPI |
| button | Code: 1 left, 2 right, 3 middle, 4 and 5 the side buttons; Value 1 pressed, 0 released |
| wheel | Value: steps, positive away from the user |

Drivers call AddInputEvent from any level (the ring of 256 events is
under a spinlock with interrupts off; a deferred call completes waiting
reads with whole events). One program opens the device at a time;
events are only kept while it is open, and while it is, the keyboards'
characters do not go to their input devices (the console): keyboards
report key events from Drivers.KeyboardTranslation, which also tracks
the left Alt key for the modifiers. The serial port still feeds the
console.

The PS/2 controller's code shared by the keyboard and the mouse is in
Drivers.Ps2Controller. The PS/2 mouse (Drivers.Ps2Mouse, IRQ 12) is set
up by polling with its interrupt off: the second port enabled, the mouse
reset and given its defaults, then the IntelliMouse sample rate knock
(200, 100, 80): id 3 means a wheel and four-byte packets. The first
byte of every packet has bit 3 set, which keeps the packets in step.
Waking from S3 sets it up again.

USB pointing devices (Drivers.UsbPointer) are the pointer report of a
HID interface (Drivers.UsbHid, above) whose report descriptor has X and
Y. The descriptor (GET_DESCRIPTOR 22h on the interface) is parsed by
Drivers.HidReports: global items (usage page, logical range, report
size, count and id, push and pop), local items (usages and usage
ranges, reset by each main item), and Input main items laying out their
fields bit by bit, report by report. The report holding X and Y gives
where X, Y, the wheel and buttons 1-5 are; the report holding keyboard
page usages gives the modifiers and the key array or bitmap. Relative X
and Y (a mouse) give motion events; absolute ones (a tablet, like
QEMU's usb-tablet) give position events scaled from the logical range
to 0-65535. Boot interfaces are put in the protocol chosen again after
waking.

`events [-n COUNT]` prints the events as text. The input test runs it
and moves QEMU's PS/2 mouse (HMP mouse_move and mouse_button, a wheel
step), places the USB tablet (QMP input-send-event: HMP's moves are
relative) and presses a key, checking each event and that the key did
not reach the shell; after waking from S3 it checks the mouse and the
tablet again. The test's xHCI controller has eight ports of each kind:
with four, QEMU would put the USB devices behind a hub, which the
kernel does not drive yet.

The framebuffer console (Debug.FramebufferConsole) decodes UTF-8 and
draws from a font with ASCII, Latin-1, Œ œ Ÿ and € (generated from
Terminus by `tools/PsfToPascal`; other characters show as `?`). It
carries out the escape sequences programs use (cursor movement and
positioning, erasing in a line or the screen, colours). Once the kernel
heap is up it keeps a copy of the screen in memory: every pixel goes to
both, and scrolling moves the copy and writes the framebuffer, never
reading video memory. At the same point the framebuffer is mapped again
write-combined (Memory.DeviceMapping.MapDeviceMemoryWriteCombined): the
physical memory window has the firmware's memory type, uncached for a
graphics card's memory (the Framework Laptop 16's framebuffer is in its
discrete GPU), where a scroll of a 2560x1600 screen took 52 ms. When
the text reaches the bottom it scrolls up a quarter of the screen at
once, so a full rewrite of the framebuffer comes every quarter screen
of lines rather than with each (the log lock is held at the highest
level while a line is drawn). The input test checks UTF-8 text and a colour,
pixel by pixel against the font, in a screen dump taken after
scrolling.
