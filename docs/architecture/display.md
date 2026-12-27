# Display and the display server

<!-- summary: Display devices, DRM/KMS entry points (see Graphics.md), the display server -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## The display device

`/dev/display` (Drivers.DisplayDevice) is the screen for a graphical
program: the display the firmware showed the boot on. Other displays
are `/dev/display1`, `/dev/display2` and so on. One program opens a
display at a time. Opening the first takes the screen from the text
console, which goes on drawing into its copy of the screen only
(SuspendConsoleDrawing); closing it, however the program ends, gives
the screen back and the console draws itself again from the copy.
A kernel panic takes it back too.

Control requests give the size, the pitch (bytes per line), the pixel
format (blue-green-red or red-green-blue in a LongWord), the physical
size in millimetres, the DPI and the scale; they list the display's
modes (`ControlDisplayGetModeCount`, `ControlDisplayGetMode`, each a
width and height at 4 bytes a pixel, smallest first) and set one
(`ControlDisplaySetMode`). The framebuffer is mapped into the program
with `CallMapHandle` (offset 0), its writes combined (cached when it is
ordinary memory); after a new mode it is mapped again. `Sys.Display` in
libsystem wraps all of it (OpenDisplay with a display's number,
CloseDisplay, DisplayModeCount, DisplayModeAt, SetDisplayMode,
DisplayPixel, and the requests below).

What a display does beyond a plain framebuffer is in its capabilities
(`ControlDisplayGetCapabilities` = 209, `DisplayCapability*`):
`DisplayCapabilityNeedsFlush` (what is drawn shows only once
`ControlDisplayFlush` = 210 names the rectangle, packed as X, Y, width
and height in 16 bits each; on other displays the request does nothing,
so programs flush on any display: `FlushDisplay`),
`DisplayCapabilityHardwareCursor` (a cursor the device draws over the
picture) and `DisplayCapabilityMemoryFramebuffer` (the framebuffer is
ordinary memory). The hardware cursor's image is 64x64 pixels
(`DisplayCursorSize`, $AARRGGBB with straight alpha), written into a
cursor area mapped at `DisplayCursorImageOffset` (2^40) and taken with
`ControlDisplaySetCursorImage` = 211 (the hotspot);
`ControlDisplayMoveCursor` = 212 places its hotspot (signed 32-bit X and
Y), `ControlDisplayShowCursor` = 213 shows or hides it (hidden at first
and when the display is closed), and `ControlDisplayGetCursorState` =
214 tells where it is, whether it shows and how many moves the device
was told of since opening (`SetDisplayCursorImage`, `MoveDisplayCursor`,
`ShowDisplayCursor` in Sys.Display). A driver gives the adapter a Flush
routine, a cursor image page and an UpdateCursor routine for these.

A display driver describes each display it has (a `TDisplayAdapter`:
the framebuffer and its memory, the mode it has, its EDID, the largest
mode and a routine to set one) and `RegisterDisplay` makes a device of
it. Drivers.Displays finds them at start: the first is the firmware's
framebuffer, driven natively if a driver knows its adapter, else used
as it is in the one mode the firmware set; then every other adapter a
native driver finds. A native driver asks `Drivers.GraphicsOptions`
before it takes a device, so `gpu=safe`, `gpu.disable=` and `gpu.only=`
can keep it away (see "Trying drivers on a real PC"); each display's log
line ends with the driver that drives it.

The native driver is Drivers.BochsDisplay: QEMU's standard VGA,
secondary-vga and bochs-display (PCI 1234:1111). Each device is a
display of its own: its framebuffer is BAR 0 (the video memory), and
BAR 2 has its EDID at the start and its "DISPI" mode registers from
0x500 (reached there rather than through the old I/O ports, which
bochs-display lacks and two devices could not share). A mode is set
with the display off: 32 bits a pixel, the size, a virtual width the
same (so the pitch is the width times 4), no offsets, then on with the
linear framebuffer. The largest mode is read with the "capabilities"
bit set. The device holding the firmware's framebuffer keeps the
firmware's mode; another starts in the mode its EDID prefers (else
1024x768).

The virtio GPU (Drivers.VirtioGpu, virtio 1.x on PCI, 1AF4:1050; 2D
only) is a driver of the graphics framework (docs/Graphics.md): a KMS
device `/dev/dri/card0` whose scanouts are CRTCs with a primary and a
cursor plane and Virtual connectors (the display information gives each
scanout's preferred mode, the EDID the rest of the list and the DPI).
Its outputs are display devices too, after the Bochs devices (the first
display when the firmware left no framebuffer: its own graphics output
on a virtio GPU only blits), through the framework's display emulation
(Graphics.DisplayEmulation, Linux's fbdev emulation): each gets a
physically contiguous buffer object big enough for the largest mode
offered (2560x1600, else 1920x1200 or 1280x1024 if that much is not to
be had) as its framebuffer, shown with kernel commits; a flushed
rectangle is the framebuffer's damage, which the driver copies to the
host (transfer to host) and shows (resource flush); setting a mode is
an atomic modeset; the cursor is the CRTC's cursor plane, the host's
cursor (update and move cursor on the cursor queue). The driver logs
each scanout ("scanout 0: 1024x768, up to 2560x1600, EDID, hardware
cursor"), the cursor shown, hidden or given an image with its place,
and where it comes to rest after moving (a quarter of a second after
the last move, so the test can follow it without a line a move).
Control commands go in batches on the control queue (one page a
command, the request then the answer, a descriptor between them for
data such as a resource's memory entries) and are waited for on an
event the queue interrupt signals (MSI-X), polling without one
(Drivers.VirtioGpuQueues). A virtio GPU whose BAR 0 holds the firmware's
framebuffer (virtio-vga used as VGA) is left alone, so the console keeps
it. Waking from suspend resets the device: its queues are given again,
every resource made again on the pages it had, and the framework
commits the whole state again, cursor and all.

`ControlDisplayGetGraphicsOutput` (215) on such a display tells the
card's minor and the connector's id; `Sys.Display` then drives the
output through the card itself (Sys.DisplayKms): the program becomes
the card's master, its framebuffer is a dumb buffer of its own on the
primary plane (an atomic commit), a flush is that framebuffer's damage
(`DIRTYFB`), the cursor is the cursor plane (`CURSOR2` with its hotspot)
and a mode an atomic modeset. So `display`, `displaybench` and the
display server use KMS on virtio-gpu, and the console's display
emulation shows again when they let go of the card.

The mode list (Drivers.DisplayModes) is the EDID's modes (detailed
timing descriptors, standard timings and established timings,
Drivers.Edid), the common sizes from 640x480 to 2560x1440 and the mode
the display has, each only if the adapter can make it (within its
largest width and height and its video memory). A display without a
driver lists only its mode.

A program may set any mode of the list while it has the display;
closing the display gives back the mode it had when opened. So the
console, which draws at the boot mode's size, finds that mode again
whenever it gets the screen back: resuming the console's drawing first
asks the display driver to set the boot mode if it was changed (a
routine Drivers.DisplayDevice gives Debug.FramebufferConsole), which
covers a panic too. The console never has to cope with another size.

The DPI follows the mode: the display's physical width from its EDID
(the device's own, else the one the firmware has: the loader copies the
base block from the EDID active or discovered protocol into the boot
information) against the mode's width in pixels; else 96. Drivers.Edid
takes the physical size from the first detailed timing descriptor (in
millimetres) or, without one, from bytes 21 and 22 (centimetres). The
kernel option `dpi=N` gives the first display's DPI at its boot mode
instead (other modes have it in proportion to their width). The scale
is the DPI against 96, to the nearest quarter, at least 100%: 96 DPI is
100%, 144 is 150%. Programs size what they draw in points and logical
units with them.

`display` prints what a display is like (`-d` picks one); `-l` lists
its modes; `-m WIDTHxHEIGHT` sets one while it runs; `-f RRGGBB` fills
the screen with a colour and a frame a quarter inch in. The input test
checks the DPI QEMU's EDID gives (325x203 mm at 1280 pixels: 100 DPI),
the colour and the frame in a screen dump while it runs, and the
console's screen after it ends; the mode list, a program setting
1024x768 (the screen dump is that size, the frame 20 pixels in at 80
DPI), the boot mode and the console back after it; and a second display
(QEMU's bochs-display, which has no firmware picture) driven natively
in the mode its EDID prefers.

`displaybench [-d NUMBER] [-s SECONDS]` takes a free display and
measures the frames a second it shows the way the display server does
(drawn in memory, the changed rectangle copied and flushed): the whole
screen, then a moving 256x256 square, then cursor moves on a display
with a hardware cursor; its first line says how the display is driven.
The virtio GPU test (`scripts/test-virtio-gpu.py`, part of `make test`;
skipped when QEMU has no `virtio-gpu-pci` device, its display module not
installed) boots with the standard VGA and a virtio GPU (1024x768) and
checks the scanout and the graphics device in the kernel's log,
`graphicstest` (the graphics framework through `/dev/dri/card0`),
`drmtest` (libdrm), `kmstest`'s list of the KMS objects, a mode it sets
with a colour (in the device's screen dump) and its flips with events,
`display -d 1` (flushed, with a hardware cursor), a filled picture in
the device's screen dump, `displaybench`, and the display server: its
presentation line (through KMS), the
desktop and a window in the device's screen dump, the hardware cursor
shown and moved with the tablet (QEMU's screen dump leaves the host's
cursor out, so the driver's log says where it is and the dump must show
no pointer drawn by the server there), hidden with the server drawing
the arrow once the pointer is back on the first display, a mode set
and set back, and suspend to RAM with the cursor shown on the virtio
display (the window in the dump and the cursor shown and moving after
waking). Under KVM `displaybench -d 1` (through KMS) gives about 1300
full frames, 10000 256x256 frames and 46000 cursor moves a second.

## Graphics devices (DRM and KMS)

GPUs are driven through a DRM-compatible framework in the kernel
(`kernel/drivers/graphics`): buffer objects, a TTM-like memory manager,
fences and sync objects, a job scheduler per ring, buffer sharing as
handles and atomic modesetting, reached by programs as
`/dev/dri/cardN` and `/dev/dri/renderD128...` with Linux's ioctls (so
libdrm and Mesa's drivers run on it). Its design, the user-mode
interface and how the Intel and AMD drivers plug in are in
[docs/Graphics.md](Graphics.md); virtio-gpu is its first driver. The
Raspberry Pi 5's display is the `vc4` driver
([vc4.md](vc4.md)).

## The display server

`displayserver` is an ordinary program that owns the display and the
input devices (the text console gives them up while it runs) and draws
the windows of the programs that connect to it. Its units are in
`userland/system/displayserver`; the protocol is `Windowing.Protocol` in
libwindowing.

A program connects to the port `display` and says hello; the server
answers with the screen's size, DPI and scale. Every message either way
is one fixed record (`TWindowMessage`). A window's client area is the
program's: a section of pixels it draws into, whose handle goes with
the request that creates the window (or, after a resize, gives it a new
surface); after drawing, the program names the rectangle it changed.
Positions on the screen travel in logical units, surfaces in pixels.

The server reads a window's surface whenever it composes, which may be
while the program is drawing in it; with one surface the screen could
show a picture half drawn (the background filled and nothing on it yet:
a game drawing every frame, a window painting while another moves over
it), seen as flicker. So a `TWindow`'s section holds a pair of surfaces
one after the other (`SurfaceBufferPair` in the request's `Value`,
`Windowing.SurfacePairs`): the server shows the first; the program
paints in the other (`PaintNow`) and names it in `RequestDamage`
(`Value` the surface, `Code` a number counted up), and from then on the
server shows that one, whole. It answers `EventSurfaceReleased` with the
number: it no longer reads the surface shown before, which the program
paints in next once it has copied over what it lacks (the rectangle
painted in the other). The connection counts these answers as they
arrive, for every window of the program at once (the server carries out
a program's requests in order); before painting, a window waits for the
answer to its last request (at most a quarter of a second, then it
paints anyway). Unlike other events, an answer that does not fit in the
program's full queue is not dropped: the newest is kept and sent again
every 4 ms until it fits (`Server.SurfaceReleases`). Programs on a single surface (the C header's calls,
`wintest`) are served as before: their `Value` is 0.

**Scaled surfaces** (`RequestSetSurfaceScaling`, `Server.SurfaceScaling`;
`fpos_window_set_surface_scaling` in the C header). A program whose
picture is small - an emulator's frame of 320x224, a game drawn at a low
resolution - puts it at the top left of its surface as it is and says
its size, the rectangle of the client area it is to fill (surface
pixels), nearest or smooth, and the colour of the rest; the server
stretches it as it composes, only what the damage and the windows above
let through. Nearest takes the picture's pixel under each pixel's centre
and copies a line that takes the same picture line as the one above;
smooth (bilinear, 8 bits of weight, two channels to a 32-bit word)
scales each picture line across once and mixes the window's lines from
two of them. The picture's alpha is not used; a damage request's
rectangle (picture pixels) damages what it is stretched over, a pixel's
neighbours included. It holds for the surfaces given later; a size of 0
shows the surface as it is again. Thumbnails are made from the picture.
RetroArch's `freepascalos` video driver (retroarch.md) uses it: without
it a software core's frame went through OpenGL on llvmpipe, which filled
the whole window before the server copied it again.

The server keeps the windows in stacking order, in three layers:
desktop windows (`WindowDesktop`, the shell's) at the bottom, then
ordinary windows, then topmost ones (the taskbar, pop-ups); raising a
window brings it to the top of its layer only. It draws their frames itself (a raised
bevel, a title bar with the theme's gradient - across, or down with an
edge and a shine - the window's icon (`Server.TitleIcon`: its own,
else its owner's, else the generic picture where the theme shows one),
the title in a bold face of the
theme's text family picked by point size and DPI, minimize, maximize
(restore on a maximized window) and close buttons, plain or tinted as
the theme says (`Server.TitleButtonPainting`), pale on inactive
windows; all sizes from the theme's metrics in logical units,
`Server.Theme`), and composes in a
back buffer: what needs drawing again is collected as a region (a window
moved, a program drew), and only that is drawn, the desktop and the
windows from the bottom up, clipped to it (`Server.Composer`), each
only where no opaque window above hides it (the damage is divided from
the top down: a window's opaque part, its shape and corners counted, is
taken from what the ones below get), and a window's frame and rounded
outline are drawn only when the clip reaches them, the outline
rasterized in its corners and edges rather than over the whole window:
a full screen game no longer has the desktop and the windows under it
drawn every frame (2560x1600 under KVM: 3.7 ms to 1.5 ms a frame), nor a
windowed one its frame. Only
when every back buffer is complete does anything go to the screens
(`Server.Presentation`): what changed since the last frame - the damage,
the pixels a window move copied, the pointer's old and new places - is
collected per screen and copied from the back buffer to the framebuffer
in one pass, a line at a time from the top down (every rectangle's span
on a line before the next line, as the display scans it out), with the
pointer blended in on the way, never reading the framebuffer; then, on
a display that needs it, flushed by those rectangles (their bounding
rectangle past eight). So the screen never shows a stage of composing
(the desktop filled and the windows not yet over it, a moved window at
both places, the pointer taken off and put back) and no pixel is written
twice a frame, which matters on a firmware framebuffer with no page
flipping, where everything written shows at once. The framebuffer is
mapped write-combined (PAT entry 4, the kernel's `MappingWriteCombining`:
`MapDisplay` asks for it on every display whose framebuffer is not
ordinary memory, the firmware's included).

In a theme with rounded corners and shadows (Contour) a window has a
shape (`Server.WindowShapes`): a framed window's corners are cut round at
the theme's window radius (8 logical units) and a pop-up's - a window
created with `WindowPopupShape` (menus, drop-down lists, tooltips) - at
its menu radius (6), each over a soft shadow; a maximized window, and
every window of Sunrise or Classic, stays a plain rectangle. The
corners are composed, not painted by programs: before a window is drawn
the back buffer's pixels under its four corner squares (what is behind
it, already composed) are kept, and after its frame, surface and outline
each pixel of those squares becomes what was behind mixed with the
window by how much of the pixel the quarter circle covers
(`Server.WindowCorners`, 8x8 samples a pixel, kept per radius), so a
corner is anti-aliased over the desktop or another window. The shadow
is the frame moved down by the theme's offset and blurred by a Gaussian
of half the shadow's size, the product of two error-function profiles
(across and down), in the theme's shadow colour, drawn before the window
and only where it does not cover it (`Server.WindowShadows`). A window's
visual rectangle (frame and shadow) is what is damaged when it appears,
goes or moves; a move copies only what the window covers fully (its
frame less the corner squares) and treats the shadows of the windows
above as covering, so `--check-moves` still finds every move exact.
The pointer goes through cut corners to what is behind, and a sizable
window is grabbed up to `ResizeMargin` units outside its frame, which
in Contour is a single outline. The outlined frame is a title bar in a
deep tint of the accent (a shade of it in Contour Dark; neutral when
inactive), its title white or near-black, whichever reads better on it,
above a separator line, the face round the rest, and a crisp outline
(one line, two from 175%) drawn after the surface along the rounded
edge. Contour's title buttons are glass (`GlassTitleButtons`): a group
of rounded buttons sitting together at the right of the bar, the
group's ends rounded and its joins straight lines, minimize amber,
maximize and restore green, close red and wider
(`CloseTitleButtonWidth`); each has a glossy upper half with a bright
sheen, a deeper lower half lit by a glow along its foot, a crisp dark
outline with a faint light edge inside it, and a white glyph over a soft
shadow. Under the pointer a button brightens and its glow grows,
fading in and out (`Server.TitleButtons`, with libcontrols' fade levels,
`Controls.FadeLevels`: while a glow moves the server's loop wakes every
16 ms and damages just that button, otherwise it sleeps as before);
held, it darkens and its glyph is pushed in; on an inactive window the
buttons are muted towards grey until the pointer lights one in colour.
Their places, hit areas and the title's room follow the same widths at
every scale (`Server.Frames`' `TitleButtonRectangle`).

The pointer is never composed (`Server.PointerPresenting`): on the
screen it is on, a display with a hardware cursor draws it, given the
pointer's picture for that screen's scale when the shape or the scale
changes and the hotspot's place when it moves, so a move costs one
request and nothing is drawn; a picture larger than the device's cursor
(above 200 %) is drawn by the server instead. Elsewhere the server
draws it: its image is blended over the back buffer's pixels as they
are copied to the framebuffer (the back buffer never holds it), so a
move presents its old and new places again from the back buffer, with
the next frame's pass, and composes nothing. Where the picture hangs over onto the next screen the
server draws that part. A device's cursor is hidden while the pointer is
on another screen. At start the server prints how each display is
presented ("displayserver: display 1 presents damaged rectangles copied
and flushed to the device, hardware pointer").

Input (`Server.Input`): the pointer moves the arrow (drawn at the
display's scale rounded to a whole number) and goes to the window under
it, in its surface's pixels, or to the window that captured it.
Pressing a button activates a window; on its frame it starts a drag:
the title bar moves the window live, a border or corner shows an outline
of the new size and asks the program for it when let go (it answers
with a new surface), the title buttons act when let go over them (close
asks the program, maximize fills the display's work area below the
title bar and back, minimize minimizes: see the shell below). A window dropped on another display takes its
scale. The title button under the pointer is drawn hot (a lighter
face), and pressed (sunken, its glyph pushed a pixel in) while the
button is held over it; moving off it lets it up, and letting go there
does nothing (`Server.TitleButtons`). A double click on a title bar
maximizes the window or restores it: two presses on the same title bar
within 500 ms by the input events' own times, a few logical units apart
at the window's scale (`Server.DoubleClicks`). Keys go to the active
window; Alt+F4 asks it to close. Events for a program are sent without
waiting, so one that stops reading cannot hold up the others; a program
that ends loses its
windows. Everything waits in one place: the input device, the port and
every client's channel in one `CallWaitForHandles`. The wait names only
the first ready handle of its list, so after serving that one the server
asks again, without waiting, for the next ready one after it, until every
handle that was ready has had its turn before the screen is composed; a
client's turn carries out at most 256 of its requests. A program that
always has something to say (a renderer naming its window damaged
thousands of times a second) thus cannot hold off the programs after it
in the list: before, a program started beside a running `glgears` never
got its window, and was called not responding.

The mouse's settings (`Server.MouseSettings`): a speed (1 to 20; 10
moves the pointer as far as the mouse says) multiplies a mouse's
relative motion, and an acceleration (0 to 10) makes a fast movement go
further still (beyond 4 device units in one report every further unit
adds to the gain, up to four times the speed); what is left below a
pixel is carried to the next movement, so a slow speed still moves
smoothly. Left-handed swaps the left and right buttons of every pointing
device. A tablet's absolute positions are never changed. Any program
may read and change them (`RequestGetMouseSettings`,
`RequestSetMouseSettings`, answered with `EventMouseSettings`), as it
may the scale: they belong to whoever sits at the screen. They are a
user's settings (see "Settings" below): the server starts with the
system's, the session manager gives it a user's own when they log in and
the system's again when the session ends. `mousesettings [-r] [-s SPEED]
[-a ACCELERATION] [-l on|off]` changes them and prints them; `-r`
(`--remember`) also keeps them in the user's settings.

The keyboards' settings (`Server.KeyboardSettings`): the layout and the
key repeat are the kernel's (keys become characters there, for the
console too), and only root may change them; the server runs as root
and changes them for any program (`RequestGetKeyboardSettings`,
`RequestSetKeyboardSettings`, answered with `EventKeyboardSettings`:
"LAYOUT;LAYOUTS;SWITCH-KEYS" in Text, the delay and the rate), as it
does the mouse's: they belong to whoever sits at the screen. A layout
without a file leaves the layout as it was. They are a user's settings
too (`Keyboard/Layout`, `Keyboard/Layouts`, `Keyboard/SwitchKeys`,
`Keyboard/RepeatDelay`, `Keyboard/RepeatRate`,
`Configuration.KeyboardSettings`): the server starts with the system's
(over the machine's own: the layout `keymap=` names, else US), the
session manager gives it a user's at login and the system's after the
session. When the switching keys go on to another layout the kernel
says so (`InputEventKeyboardLayout`) and the server tells the shell
(`EventKeyboardSettings`), whose taskbar shows the layout
([Keyboard layouts](keyboard-layouts.md)).

Remembered display settings (`Server.RememberedSettings`): a request to
change a display's scale or mode with the flag `DisplayRemember`
(`displayscale -r`, `displaymode -r`) has the server keep it in the
system's settings (`Display/N/Scale`, `Display/N/Mode`; a display's mode
and scale belong to the machine, whoever logs in). At start the server
sets each display's remembered mode, then its scale (a new mode brings
the display's own scale back, so keeping a mode forgets the scale kept
for that display), printing a line for each. Without the flag a change
lasts until the server ends, so the tests' many changes leave nothing
behind.

Pointer lock (`RequestSetPointerLock` 47, `EventPointerLock` 144): the
active, shown window may ask for the pointer to be locked to it (the
Pointer Lock API in the browser, games). The pointer is hidden and stays
where it was; every motion goes to the window as `EventPointerMove`
with `PointerMoveLocked` in Flags and the motion in Width and Height
(an absolute device's motion from where it was), and buttons and the
wheel go to it as if captured. The lock ends when the window lets go,
stops being the active one, is hidden or goes, or the screen locks; the
window hears `EventPointerLock` Value 0 (also for a refused request).
Windowing has `TWindow.SetPointerLock`, `PointerMoveLocked` and
`PointerLockChanged`; controls `TControl.RequestPointerLock`, the
window routing the lock's motion to the control that asked.

Pointer shapes: the arrow, the four resize arrows (left-right, up-down
and the two diagonals), a text beam, a busy hourglass, a hand, move,
not allowed and a crosshair (`Pointer*` in the protocol, 0 to 10;
`PointerShapeCount` 11). Each is drawn from its pictures when it has
them (`Server.PointerPictures`): `/lib/pointers/NAME.cur`, cursor files
the build draws with the icons (`userland/data/icons`, white shapes with a
black outline and a soft shadow) in 24, 32, 40, 48, 64 and 96 pixels,
each entry with its hotspot. The picture for the display the pointer is
on is 32 pixels at 100 % (40 at 125 %, 48 at 150 %, 64 at 200 %): that
entry, else the nearest larger shrunk (the largest grown) to it, its
hotspot moved in proportion, made once and kept; it is blended by its
alpha. Outlines fall on whole pixels at 32 and 64, so the 100 % arrow,
text beam and resize arrows have exact black and white pixels the tests
look at. Without pictures a shape is a small pattern of black, white
and clear pixels with a hotspot (`Server.PointerShapes`), scaled by a
whole number like the arrow always was: the scale of the display the
pointer is on, rounded. The patterns are read at start from
`/lib/pointers/NAME.pointer` (`Server.PointerFiles`): text files, so a
shape can be changed without building anything:

    ; comments start with a semicolon
    hotspot 8 4
        #       #
       ##       ##
      #.#########.#
     #.............#

Every line after the hotspot is a row: `#` black, `.` white, a space or
`-` clear. A missing or malformed file leaves that shape built in (the
built-in patterns are the same as the files `make-system-disk.sh`
installs from `userland/data/pointers`); the server says how many it read
("11 of 11 pointer shapes from /lib/pointers, 11 with pictures").
Which shape shows (`Server.PointerAreas`): over a frame the server's
choice, a resize arrow on the borders and corners of a resizable window
(and while one is dragged), the arrow elsewhere; over a client area the
program's (`RequestSetPointerShape`): a shape for the whole client area
(area 0) and up to 15 rectangles with their own (a higher area wins
where they overlap). The shape is worked out again before every
compose, so it follows windows that move under a still pointer.

Moving a window (`Server.WindowMoves`) copies what stays visible instead
of drawing it again: the old place's pixels that are up to date (not in
the damage waiting to be drawn, not covered by a window above) and land
where the window shows at the new place are copied within the back
buffer (a line at a time, in the order that never reads a pixel already
written: bottom up when moving down, from the right when moving right),
and only the rest of the old and new places is damaged. Each display
has its own back buffer, so this is done display by display, and only
for pixels that stay on the same display: what crosses from one display
to the other is drawn again. A resize outline is drawn over everything,
so its place is damaged first and never copied; the pointer is never in
the back buffer.
The copied pixels go to the screen with the next compose, in the same
pass as what it draws (`AddPresentOnly`). `displayserver --check-moves`
draws every display
again after every compose that followed a move and compares it with
what the copy left, printing any difference and, after each title bar
drag, how many moves it compared.

`displayserver --check-presents` (`Server.PresentChecks`) counts every
pass that writes a framebuffer with its pixels and its time (a pass over
a whole screen timed on its own), and keeps a copy of each surface of a
pair as it is shown, compared when the program shows the other one: a
program that drew in the surface on the screen is reported
("displayserver: window N drew in the surface shown"). At most once a
second it prints "displayserver: presents: PASSES passes, PIXELS pixels;
full screen: COUNT at FASTEST-SLOWEST us; surfaces shown: SHOWN, drawn
in while shown: CHANGED". The presentation test
(`scripts/test-presentation.py`, part of `make test`;
`make presentation-test`) boots with the standard VGA at 2560x1600 (its
EDID's preferred mode, which the firmware takes: a firmware framebuffer
as on a laptop whose graphics have no driver yet), prints displaybench's
time for a full frame, then runs the server with `--check-presents` and
Shardfield playing (its whole field painted every sixtieth of a second)
while its window is dragged and the pointer moves over it: more than a
hundred surfaces shown, none drawn in while shown, and the game and the
desktop in a screen dump. Under KVM a whole 2560x1600 screen takes about
2 ms to present (QEMU's video memory is ordinary memory on the host; a
real one behind PCI takes longer), and displaybench about 2.3 ms a full
frame. Last, the tablet moves the pointer for twelve seconds over the
playing game: the server's statistics must say more than 30 moves a
second (QEMU's tablet gives about 90), none shown more than 100 ms after
its input (under KVM: 8 ms at worst).

**How the server keeps up** (`Server.FrameStatistics`, always on). Every
ten seconds in which something was presented or the pointer moved, the
server writes to the system's log (source `displayserver`; on a live
system also the medium's `user-N.log`, diagnostics.md "The user log").
Not to its output: a line every ten seconds would land in the middle of
whatever a terminal shows. `displayserver --statistics` prints them as
well, for tests that read them there (`make presentation-test`):

    displayserver: 10 s: 58 frames/s, compose 150 us average, present
      310 us average, 4200 us slowest, 9000 pixels a frame; loop 92%
      waiting, longest turn 6 ms
    displayserver: pointer 10 s: 120 touchpad frames/s, 0 mouse
      motions/s, 118 moves/s; input to screen 4 ms last, 9 ms worst

Frames are turns of the main loop that wrote a framebuffer; composing
is drawing the damage into the back buffer; a present
pass's time is the copy to the framebuffer (video memory written slowly
shows here, as a large pass does); the loop's waiting share and its
longest turn (the work between two waits: input, programs' requests,
composing, presenting); touchpad frames and mouse motions (a tablet's
positions too) are what the kernel delivered, moves those that moved the
pointer; input to screen runs from the kernel's time stamp of the input
that moved the pointer to the end of the turn that presented it. A
present over 50 ms, a turn over 100 ms or a pointer shown more than
100 ms after its input are said at once ("displayserver: slow: ..."),
at most once a second.

Owned windows: a window can be created with an owner, another window of
the same program (the request's `Code`), and given another one later
(`RequestSetOwner`; never one it owns): if that leaves it below its new
owner, or in the wrong layer, it is raised. An owned window is always
above its owner: raising a window raises the windows it owns above it,
in the order they had (`RaiseWindow`), and one owned by a topmost window
counts as topmost. Hiding a window hides the windows it owns and showing
it shows them again; destroying it leaves them without an owner. A
program hears whenever one of its windows is shown or hidden
(`EventVisibilityChanged`), whoever did it: along with its owner, or
minimized by its title button. A window
can be disabled (`RequestEnableWindow`): the server never activates it
and sends it no input, the pointer over it being over no window; a press
on it, frame included, brings it forward and activates its topmost
enabled owned window instead (the dialog), and no drag starts. Disabling
the active window gives the keyboard to that window too, or to none.

Several displays (`Server.Screen`): the server opens every display
device (`/dev/display`, then `/dev/display1`...) and lays them out side
by side, left to right in their order, tops in line (other layouts can
come later). Each is composed in its own back buffer: the canvas's
origin puts desktop pixels where they fall in it, and each display gets
the part of the damage on it, so a window across the edge is drawn on
both.

The coordinate model (`Server.Desktop`): inside the server everything
(windows, the pointer, the damage) is in desktop pixels, where each
display has its rectangle. Programs give and are told places in logical
units of one desktop, where each display has its pixel size at its own
scale, laid out the same way: display 0 at 0,0, display 1 at display
0's logical width, and so on. A point is turned from one space to the
other by the display it is on (or the nearest, for a point off every
display): its offset from that display's top left is scaled by that
display's scale. So a place means the same spot on the same display
whatever the other displays do, and on one display it is the plain
conversion. A window is on the display that holds the middle of its
frame: its frame and title font are at that display's scale and DPI,
and so is the surface its program draws, even while part of it shows on
another display. Absolute pointing devices span the whole desktop (the
rectangle around every display); the pointer stays on the displays,
going from one to the next across their shared edge, and its shape is
at the scale of the display it is on.

The scale (`Server.Scale`): each display's starts as its own. A program
can ask for another, 100% to 400%, for any display (`RequestSetScale`
with the display's number; any program may, as a display's settings
would; `displayscale [-d NUMBER] PERCENT`): as if the display were that
much denser, the DPI goes with it (the display's DPI times the new
scale over its own). The server picks that display's title font again,
ends a drag, and lays the displays out again: every window keeps its
place on its own display, its offset from the display's top left in
that display's logical units (on the changed display its pixels move;
on displays to its right it moves with its display). The whole desktop
is damaged before the windows are placed again, so none of those moves
copies pixels drawn at the old scale. Each window on the changed
display is told its new scale (`EventScaleChanged` for that window,
with the display's size, the DPI and the scale) and its program gives
it a surface of the same logical size; a maximized window is maximized
again; every program hears where its windows are (`EventMoved`), and
when display 0 changed, every program hears that too
(`EventScaleChanged` for window 0: what new windows start at). A window
dragged onto another display, or moved there by its program, takes that
display's scale: its frame at once, and its program is told the same
way.

Modes (`Server.Modes`): a program can ask for one of a display's modes
(`RequestSetDisplayMode`; `displaymode [-d NUMBER] WIDTHxHEIGHT`; the
list with `RequestDescribeDisplayMode`, `displaymode -l`). The device
sets it, the display gets a back buffer of the new size and takes the
display's own scale and DPI at it (the DPI follows the mode), and
everything is laid out again as for a new scale; windows that would
hang off the display are moved onto it as far as they fit. The device
gives back the boot mode when the server ends. `RequestDescribeDisplay`
tells a display's size, scale, DPI and place on the desktop
(`EventDisplayDescribed`, which also answers the two requests that
change a display); `displaymode` alone prints every display.
`Windowing.Displays` in libwindowing wraps these requests.

**Screen rotation** (`Server.Rotation`, `Server.AutoRotation`): the
first display of a convertible turns with the device in tablet mode,
as iio-sensor-proxy and the desktop do on Linux. The screen keeps a
`Rotation` (normal, left-up: the picture a quarter anticlockwise on the
panel, xrandr's "left"; right-up: a quarter clockwise; bottom-up); its
back buffer and its place on the desktop are the turned size (a
1366 x 768 panel held upright is 768 x 1366), so windows, the pointer
and programs see an upright screen; `EventWelcome`,
`EventScaleChanged` and `EventDisplayDescribed` give the turned size,
the modes stay the panel's. Turning goes through `ChangeRotation`
(`Server.Modes`), laid out again as for a new mode. `Server.Presentation`
copies a turned screen a panel line at a time (each damaged
rectangle's place on the panel, `PanelRectangle`; each pixel read from
the back buffer where the turned picture has it, the pointer blended
there) and flushes the panel's rectangles. A screen, turned or not, is not
presented while its back buffer is not the panel (turned): a panel
that came back at another size and whose mode could not be set again
shows nothing rather than having the copy run past its lines; the
device's own cursor is not used on a turned screen (it cannot be
turned). An absolute pointer
(the panel's touchscreen) maps across the first screen, its position
turned as the picture (`TurnPanelPosition`); a touchpad's motion is not
turned (it is in the base).

The orientation: the display's accelerometer from the sensors class
(`accel_3d`, else `gravity` through its `in_gravity_*` attributes, not
labelled `accel-base`), read every
250 ms while in tablet mode (`InputSwitchTabletMode` from `/dev/events`,
which tells the last value to a new reader) and not locked: raw axes
times `in_accel_scale`, through `in_accel_mount_matrix`, then
`shared/SensorOrientation`: iio-sensor-proxy's approach as its
documentation describes it (its source is not here), the gravity
vector's angles out of the screen along x and y, 35 degrees to turn
and 5 more between two orientations of one axis. Leaving tablet mode
turns the screen back to normal. With a base accelerometer too the
hinge angle is logged. The lock (`Display/RotationLock`, followed live;
`RequestSetRotationLock` with `DisplayRemember`; the Settings Display
page's "Lock rotation"; the rotate-lock key, `KeyCodeRotateLock`, from
intel-vbtn) keeps the picture as it is. `EventDisplayDescribed`'s flags
carry `DisplayCanRotate`, `DisplayRotationLocked` and the rotation
(`DisplayRotationMask`). Not in `<freepascalos/windowing.h>` yet (the
C header lives with mlibc).

The shell (`Server.Shell`): one program may register as the shell
(`RequestRegisterShell`, answered by `EventShellRegistered`; a second is
refused while the first lives). It hears about every top-level window
of the other programs (framed, owned by no window, not a desktop):
`EventShellWindowChanged` with its title, display, state (shown,
minimized, active, which counts its dialog having the keyboard,
maximized, resizable) and the process its program runs as (asked of
the kernel, `CallGetChannelPeer`, when the program connected),
`EventShellWindowGone` when it goes or is given an owner. Rather than every place that changes a window telling the
shell, the server compares each window with what the shell last heard
of it (kept in the window) once per turn of its loop and sends what
differs. `RequestManageWindow` activates, minimizes, restores,
maximizes or asks to close a window (`Manage*`): the shell's for any
window, any program's for its own (`TWindow.Minimize`, `Maximize`,
`Restore`) and for the top-level windows of the programs of its user
(root: of every program), which is how a task manager switches to one
(`Server.WindowList`). Minimizing is a state (`Server.WindowStates`): the window
is hidden with the windows it owns, its program hears it
(`EventVisibilityChanged`), and it stays in the shell's list as
minimized until shown again, by its program or the shell (activating a
minimized window restores it); a program hiding its window itself is
not minimizing. The shell hears `EventDisplaysChanged` when the
displays are laid out again.

Work areas (`Server.WorkAreas`): the shell keeps strips of a display
for itself (`RequestSetWorkArea` with the display's number and the
rectangle left, in logical units of the desktop). Each display keeps
them as the widths of the strips at its four edges, in logical units at
its scale, so they stay the same logical size when the scale or the
mode changes, as a taskbar does. Maximized windows fill the work area
(and are maximized again when it changes), a new framed window is moved
into it as far as it fits (only on a display with strips kept), and any
program can ask for it (`RequestDescribeWorkArea`, answered by
`EventWorkArea`; `DescribeWorkArea` in `Windowing.Displays`). Without a
shell, or when it ends, every display is whole.

Other programs' windows (`Server.WindowList`): any program may list the
top-level windows of the other programs of its user (root: of all;
another user's titles may say what that user is doing) with
`RequestListWindows`, answered by an `EventWindowListed` per window
(its title, state, display, process and icon version) and one for
window 0 that ends the list (`ListOtherWindows` in
`Windowing.WindowList`).

Programs that stop responding (`Server.Responsiveness`): a program says
in its hello that its message loop answers pings (`HelloAnswersPings`;
every libwindowing program does: `Windowing.Connection` sets it and the
loop's `Dispatch` answers). While it has windows, the server sends it
an `EventPing` every 2 seconds, the next only once the last was answered
(`RequestAnswerPing` with the ping's number), so a stuck program's
queue never fills with them; an answer that is 5 seconds late makes it
not responding. Its windows' titles then end in " (Not responding)"
(`NotRespondingTitleSuffix`, drawn by `Server.Frames`), and
`ShellWindowNotResponding` is in their state for the shell and in the
window list, which is how the task manager knows; the first answer
after that makes it responding again. The server never waits for the
answer: its loop's wait is cut to the next ping or deadline. The
windows of a program stuck in a handler are still raised and minimized
by the server, and the kernel ends the program whatever it is doing
(see "Ending other programs").

Closing such a window always works: when the user asks to close a
window of a program that is not responding - its close button, Alt+F4,
the taskbar (`AskToClose` in `Server.WindowStates`, which all three
use) - the server still sends the program `EventCloseRequested`, and
also tells the shell `EventShellEndTaskOffered` (Value: the program's
process, Text: the title). The desktop (`Desktop.EndTask`) asks "TITLE
is not responding" with End task and Wait, and End task ends the
process outright (`TerminateProgram`, 137), one question per program at
a time; the task buttons of such a program say "(Not responding)". The
desktop and the task manager run in the Interactive priority class and
may use the memory reserve, so this works under any load (see
"Priority classes").

Window icons (`Server.WindowIcons`): a program gives its window an icon
as a name of the icon theme (`RequestSetWindowIcon`; `TWindow.IconName`
in libwindowing: every program names its `app-*` icon), or as pictures
of a few sizes (`RequestSetWindowIconPictures`: up to
`MaximumIconPictures` raw BGRA images of at most `MaximumIconSide`
pixels, one after another in a section, as the clipboard's raw images
travel; `TWindow.SetIconPictures`, `TControlWindow.SetIcon(TImage)`
through `Controls.WindowIcons`). The server reads a named icon's file
with libimage (`Controls.IconFiles`: the entry of the frame's pixel
size, else the nearest larger shrunk, else the largest grown, each size
made once) and draws the icon at the left of the title bar at the scale
of the display the window is on, in both themes. A window with no icon
shows its owner's (a dialog its main window's), else its program's
first unowned window's (a dialog made without an owner); one with none at all
gets the generic picture (a little window; both themes have it). Every change gives the window a new icon version, which
`EventShellWindowChanged` and `EventWindowListed` carry (in `Width`);
a program asks for an icon with `RequestDescribeWindowIcon` (any
window it may list; the shell any), answered by
`EventWindowIconDescribed`: whether it is named (and the name) or
pictures, its version, and its picture at the size asked in a section
(`DescribeWindowIcon` in `Windowing.WindowIcons`). The desktop draws it
on each taskbar button (`Desktop.TaskIcons`: a theme name from the
theme's file at the button's size, pictures resized; it logs
`task-icon N NAME`), the task manager on each row of its Programs tab
(`TaskManager.ProgramIcons`).

Keys for the whole desktop (`Server.Hotkeys`): the shell may take a key
with the modifiers that must be held with it (`RequestRegisterHotkey`;
`RegisterHotkey` in `Windowing.Shell`). Pressed with exactly those
(Shift, Ctrl, Alt, AltGr and Super compared, the locks not), it goes to the
shell as `EventHotkey` whatever window is active, and neither it nor
its release reaches a window, so no program sees half a key. The keys
go when the shell does. The desktop takes Ctrl+Shift+Escape for the
task manager, and Super+L and Ctrl+Alt+L to lock the screen. (The
kernel reports either Super key, E0 5B and E0 5C, or a USB keyboard's
GUI modifier bits, as `ModifierSuper`; it types nothing.)

The screen lock (`Server.ScreenLock`): a state the server owns, so no
program can show itself over the lock screen however it misbehaves. A
program running as root (the session manager) locks the screen
(`RequestLockScreen`, answered by `EventScreenLock`; `LockScreen` in
`Windowing.ScreenLock`). While it is locked only that program's windows
are composed, over a plain dark background; every other window is left
out of composing, is never the window under the pointer
(`WindowAt`), cannot be activated or capture the pointer, and gets no
keys; the shell's keys are swallowed (neither the shell nor a window
hears them) and Alt+F4 does nothing. A window moved behind the lock
copies no pixels. Locking ends any drag, capture and hover and takes
the keyboard from the window that had it; unlocking gives it back to
that window. A program that ends while holding the lock leaves the
screen locked, with nothing but the background, until a root program
takes the lock over or unlocks it. Locking a screen another live
program holds is refused. The server also keeps the time of the last
input: `RequestDescribeIdle` (`EventIdleDescribed`, milliseconds;
`IdleMilliseconds`) is how the session manager locks after a while,
and `RequestRepaintDisplays` (`RepaintDisplays`) draws every display
again from the windows, which the session manager asks after waking
from suspend (a display's memory may not keep its picture).

Notification icons (`Server.Notifications`): any program may show a
small icon with a tooltip in the shell's notification area
(`RequestSetNotificationIcon`: its own number for the icon, shown or
taken away, a picture and the tooltip; `Windowing.Notifications`). The
picture is one the shell draws (`NotificationPicture*`: information, a
warning, the volume, the volume muted, the network), so no pixels
travel. The server
keeps the icons, numbered its own way since programs' numbers may
clash, passes them to the shell (`EventNotificationIconChanged`, all of
them when a shell registers) and drops a program's icons when it ends.

Virtual desktops (`Server.VirtualDesktops`, the rules in
`Server.DesktopRules`): the server is the authority on which windows
show. Every window is on one desktop (the one shown when it was made)
or on all of them (`ManageAllDesktops`); a window owned by another is
where its owner is, and the shell's windows, desktop windows and
topmost ones are on every desktop. Only the windows of the desktop
shown are drawn, are under the pointer, take keys and can be active:
`WindowUsable` (`Server.ScreenLock`) asks `IsOnCurrentDesktop` too, so
every place that leaves out windows behind the lock leaves these out
the same way. Programs are not told: their windows stay shown as far as
they know. The shell decides how many there are (one without a shell),
takes one away (its windows join the one before it, the first's the
next; the desktops after it are numbered one less) and shows one
(`RequestDesktops` 48 with `DesktopsSetCount`, `DesktopsRemove`,
`DesktopsSwitch`), and moves windows between them
(`ManageMoveToDesktop`); it hears `EventShellDesktops` (146: the one
shown and how many) after each change and when it registers. Switching
remembers the active window of the desktop left and gives the keyboard
back to the one the new desktop had, else to its top window. Activating
a window from the shell (`ManageActivate`, restore, maximize, snap)
shows its desktop first; a program activating its own window on
another desktop does not switch: the window asks for attention there.
`EventShellWindowChanged` carries the window's desktop (Height) and
`ShellWindowAllDesktops`.

Thumbnails (`Server.Thumbnails`): `RequestDescribeWindowThumbnail` (54)
for a window the program may list (the shell: any) is answered by
`EventWindowThumbnail` (148) with the window's surface as its program
last drew it, shrunk to fit the size asked (each pixel the average of
those it covers, the sides in proportion), in a section, as a window
icon's picture travels; it works for windows that are covered,
minimized or on another desktop, and asking again keeps a preview live
(`Windowing.WindowThumbnails`).

Peek (`Server.Peek`): while the shell asks for it (`RequestPeek` 55:
Value 1 with the window, 0 for the bare desktop; Value 0 ends it) that
window is drawn as it is, even minimized, and every other window of the
programs only as an outline of its frame (the drag outline's colours);
the desktop and the shell's own windows are drawn as always. Composing
asks `DrawPeekedWindow` for each window first; nothing else changes.

What a program's taskbar button shows (`Server.TaskbarStates`, kept with
the window): a progress bar (`RequestSetTaskbarProgress` 49: none,
normal, paused, error, of unknown length, and 0 to 1000), an overlay
(`RequestSetTaskbarOverlay` 50: a name of the icon theme), a request for
attention (`RequestFlashWindow` 51, which ends when the window is
activated: `ShellWindowAttention`), and up to seven thumbnail buttons
(`RequestSetThumbnailButton` 52: a place, the program's number, an icon
and a tooltip, enabled or not). The progress and the attention travel
with the window's state (`EventShellWindowChanged`'s Left and Top, its
flags), an overlay and a button as they change (`EventShellWindowOverlay`
153, `EventShellThumbnailButton` 154; all of them when a shell
registers). A thumbnail button the user presses
(`RequestPressThumbnailButton` 53, the shell's) reaches its program as
`EventThumbnailButtonPressed` (147). `Windowing.TaskbarButtons` wraps
these for programs; `TWindow.OnThumbnailButton` hears the presses.

Snapping (`Server.Snapping`, the geometry in `Server.SnapGeometry`): a
title bar dragged until the pointer touches the left or right edge of
the desktop (not the edge between two displays) shows an outline of
that half of the display's work area, the top of a display an outline
of the work area; let go there, the window snaps or is maximized. A top
border let go at the top of the display, or a double click on the top
or bottom border (`Server.DoubleClicks`' `FramePressIsDoubleClick`),
stretches the window to the work area's height. A snapped window keeps the size it had
(`RestoreBounds`, as a maximized one does); restoring it, snapping it to
the other side, or dragging it away by its title bar gives that back
(a maximized window dragged by its title bar too), the pointer at the
same place along the title bar. The shell snaps windows from the
keyboard (`ManageSnapLeft`, `ManageSnapRight`,
`ManageMaximizeVertically`; `ShellWindowSnapped` in their state; a
full-screen window has `ShellWindowFullScreen`, so the shell puts no
dialog of its own in front of a game) and
places them (`ManagePlace`: cascading, tiling). Shaking a window by its
title bar (`Server.ShakeDetector`: three turns of strokes of at least
24 units within 800 ms) minimizes every other window of the programs on
the desktop shown (`Server.Shaking`); shaking it again brings them back.

The window's menu: a right click on a title bar, or Alt+Space, asks the
shell to show it (`EventShellWindowMenu` 152, with where), so the menu
is the shell's (Restore, Minimize, Maximize, snapping, moving to another
desktop, all desktops, Close).

Keys the shell takes may hold the keyboard (`HotkeyHoldsKeyboard` in
`RequestRegisterHotkey`'s Flags: Alt+Tab): after such a key every key
goes to the shell (`EventHotkey` with `HotkeyHeldKey`, pressed or let
go) until the modifiers it was taken with are all let go, which the
shell hears as `HotkeyReleased`. Up to 64 keys may be taken.

Notifications from programs (`Server.Notifications`): besides icons, a
program may show a message with a picture, a title and a text in a
pop-up by the notification area (`RequestShowNotification` 56, the text
in a section of at most 2048 bytes). The server passes it to the shell
(`EventNotificationShown` 149, with the icon it comes from and the
program's process) and tells the program what became of it
(`EventNotificationAnswered` 150, clicked or gone, from the shell's
`RequestAnswerNotification` 57); a click on an icon the shell does not
answer itself reaches its program (`RequestClickNotificationIcon` 58,
`EventNotificationIconClicked` 151). `EventNotificationIconChanged`
carries each icon's program (its process) and the program's own number
for it, which the shell keeps the user's choices by.

The protocol's numbers: requests 1 to 26 (hello to the window requests
up to `RequestSetScale` = 12; the display requests 13 to 15; then
`RequestSetOwner` = 16, `RequestSetPointerShape` = 17,
`RequestGetMouseSettings` = 18, `RequestSetMouseSettings` = 19,
`RequestRegisterShell` = 20, `RequestSetWorkArea` = 21,
`RequestDescribeWorkArea` = 22, `RequestManageWindow` = 23,
`RequestSetNotificationIcon` = 24, `RequestListWindows` = 25,
`RequestRegisterHotkey` = 26, `RequestGetKeyboardSettings` = 27,
`RequestSetKeyboardSettings` = 28; the screen lock's in a range of
their own: `RequestLockScreen` = 40, `RequestDescribeIdle` = 41,
`RequestRepaintDisplays` = 42; window icons `RequestSetWindowIcon` =
43, `RequestSetWindowIconPictures` = 44, `RequestDescribeWindowIcon` =
45; `RequestAnswerPing` = 46; the clipboard and drag and drop 29 to
36: `RequestOfferData` = 29, `RequestProvideData` = 30,
`RequestAskData` = 31, `RequestWatchClipboard` = 32,
`RequestDescribeClipboard` = 33, `RequestStartDrag` = 34,
`RequestAnswerDrag` = 35, `RequestFinishDrop` = 36), events 101 to 125 (up to
`EventScaleChanged` = 112; `EventDisplayDescribed` = 113,
`EventDisplayMode` = 114, `EventVisibilityChanged` = 115,
`EventMouseSettings` = 116, `EventShellRegistered` = 117,
`EventShellWindowChanged` = 118, `EventShellWindowGone` = 119,
`EventWorkArea` = 120, `EventDisplaysChanged` = 121,
`EventNotificationIconChanged` = 122, `EventWindowListed` = 123,
`EventHotkey` = 124, `EventKeyboardSettings` = 125; the clipboard's
and drags' 126 to 135: `EventDataRender` = 126, `EventDataDelivered` =
127, `EventClipboardChanged` = 128, `EventClipboardFormats` = 129,
`EventClipboardLost` = 130, `EventDragEnter` = 131, `EventDragOver` =
132, `EventDragLeave` = 133, `EventDrop` = 134, `EventDragFinished` =
135; `EventScreenLock` = 140, `EventIdleDescribed` = 141,
`EventWindowIconDescribed` = 142, `EventPing` = 143); the virtual
desktops, the taskbar's buttons, thumbnails, peek and notifications in
48 to 58 (`RequestDesktops` = 48 to `RequestClickNotificationIcon` =
58) and 146 to 154 (`EventShellDesktops` = 146 to
`EventShellThumbnailButton` = 154).

The clipboard (`Server.DataOffers`) is the server's. A program offers
data in one or more formats (`RequestOfferData` with
`DataSourceClipboard`: text as UTF-8, an image as a PNG file or as raw
pixels - `DataFormatBgra`: width and height as 32-bit little-endian
numbers, then blue, green, red, alpha a pixel, straight alpha, lines
from the top - and a file list, the text of `Controls.FileLists`) and
owns the clipboard until another program offers; the old owner hears
`EventClipboardLost` (naming its own number for the offer, so one made
since is kept). Rendering is delayed: the server asks the owner for a
format the first time someone wants it (`EventDataRender`, answered with
`RequestProvideData`), keeps the questions until the bytes come, and
keeps the bytes; when the owner ends, what it gave stays on the
clipboard and what it never gave goes (libwindowing gives every format
before a program ends, so normally all of it stays). Bytes travel in
sections, as surfaces do: the program copies them into a section it
sends with the request, the server copies them out (at most
`MaximumDataBytes`, 64 MiB, a format) and gives every program that asks
(`RequestAskData`, answered by `EventDataDelivered` with a section of
its own and the length) a fresh copy, so nobody changes what another
reads. `RequestDescribeClipboard` tells the formats
(`EventClipboardFormats`); programs that ask (`RequestWatchClipboard`)
hear every change (`EventClipboardChanged`: the formats, whether they
own it, a change count).

Drag and drop (`Server.DataDrag`): a program offers the drag's data the
same way (`DataSourceDrag`, every format given at once) and starts the
drag from its window while button 1 is held (`RequestStartDrag`: the
effects allowed - copy, move, link, `DropEffect*` - and a few words
saying what is dragged). The pointer is then the drag's: no window gets
pointer events or keys; the window under the pointer (its client area,
enabled, usable under the screen lock) hears `EventDragEnter`,
`EventDragOver` (also when Ctrl, Shift or Alt change) and
`EventDragLeave`, each with the pointer in its pixels, the formats, the
effects and the modifiers, and answers what a drop there would do
(`RequestAnswerDrag`). Beside the pointer a label in the tooltip's
colours shows that answer as a sign (a plus to copy, an arrow to move, a
bent arrow to link, a struck red circle for nothing) and the words
(`Server.DragFeedback`, drawn over the windows, under the pointer).
Escape cancels. When button 1 is let go the window under the pointer
hears `EventDrop`, decides again, reads the data (`RequestAskData` with
`DataSourceDrag`) and says what it did (`RequestFinishDrop`), which the
window the drag started from hears (`EventDragFinished`; nothing if
cancelled or dropped on no window). A program that starts its drag just
after the button was let go (it saw the pointer move with the button
held, the release still on its way) has it dropped where the pointer
is. Locking the screen cancels a drag, and none starts from a window the
lock hides.

`clipboard` uses it from the command line: `-c` copies standard input
(`-t FORMAT`: text, png, bgra or files), `-p` pastes to standard output
(status 1 if the clipboard has no such format), `-l` lists the formats,
`-x` empties it, `--copy-image FILE` puts an image (any format libimage
reads) on it as PNG and raw pixels, made only when asked for
(libcontrols' `Controls.ImageClipboard`, which the image viewer uses
too), `--paste-image FILE` saves its image (from
PNG, or `-t bgra`) as a PNG file, `--copy-files PATH...` puts files on it
(a file list, and the paths as text), and `-w` waits for a change and
says what the clipboard holds then. Coretest starts a display server and
checks text, a format not held, files, an image read back by
`imageinfo` from both image formats, and a watch hearing the clipboard
emptied, each after the program that copied has ended.

`wintest` shows a window and prints what happens to it (its place, a
new scale, being shown or hidden; `-b` sets a text beam over its left
half, a pointer area; `-n` puts an icon in the notification area).
The input test starts the server (with `--check-moves`) and two of
them, and with the USB tablet (exact positions) checks the stacking and
the active title bar, the text beam over the pointer area, a drag by
the title bar, a resize by the corner, maximizing, the close button, a
key going to the window left active; then on that window the hot and
pressed title button (and that letting go off it does nothing), the
resize arrow over a border, a double click maximizing and another
restoring, drags partly off the screen and back with every move's
picture the same as a full redraw, left-handed buttons (a right click
arriving as button 1) and the speed doubling a PS/2 mouse's motion; and
the console getting the screen back when the server ends. QEMU there
has a second display (bochs-display, 1024x768) to the right of the
first, and the tablet spans both: the test sets the second to 150%,
drags a window across the edge (still checking every move against a
full redraw) and checks it in a screen dump of that display (HMP
`screendump FILE video1`, the device's id) at 1.5 times its pixels, and
that the program printed its new scale; then it sets the first display
to 1024x768 with a window near its right edge (the screen dump is that
size, the window moved onto it and told the new DPI, the other
display's window still there) and back to 1280x800. `ownertest` shows
three windows (one owned) and takes a step at each key: the input test
checks that a window hidden with its owner is no longer `Visible` in
its program and is shown again with it, and that a window given an
owner later stays above it when the owner is activated, and not once it
has none again.
