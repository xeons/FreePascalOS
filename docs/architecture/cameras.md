# Cameras

<!-- summary: Camera framework, its device ABI, the USB video class driver, xHCI isochronous IN, the camera command -->

Part of the architecture notes; the index of every section is in
[docs/Architecture.md](../Architecture.md).

## Cameras

The camera framework (`Io.Cameras`, `Io.CameraBuffers`) is the part of
video capture that does not depend on the hardware. A camera driver
fills in a `TCamera` - what it is (`TAbiCameraDescription`), its modes
(`TAbiCameraMode`: a format, a size, the frame intervals) and its
routines (configure a mode, start, stop, get and set a control,
statistics) - and registers it: the camera gets a device file,
`/dev/camera0`, `camera1`... (the first name not taken, so a camera
plugged in again gets its name back). The log says:

    [camera] /dev/camera0: 14 modes, controls 0x3FFE (Port 2-1)

**One streams, any may ask.** Any number of programs open a camera and
ask what it is, its modes and its controls. The first to set a mode owns
the stream until it closes its handle (others setting a mode get
`ErrorBusy`): it gets the frame buffers, starts and stops the stream and
takes the frames. Closing the handle (a program ending, too) stops the
stream and frees its buffers.

**Frame buffers.** Setting a mode negotiates it with the device, which
says the largest frame; the framework then keeps 4 buffers of that size
(fewer, down to 2, if that would pass 64 MiB). They are ordinary pages,
mapped by the owner with `CallMapHandle` at offset 0, one after another,
`BufferBytes` apart. Each buffer is free, being filled, ready or held:
the driver takes a free one for each frame (with none free, the oldest
ready one: that frame is dropped and counted, so the program always gets
the latest), writes the frame in and makes it ready; `ControlCameraWaitFrame`
hands the program the oldest ready one, which is its own until it gives
it back with `ControlCameraReleaseFrame`. A spin lock guards the states:
the driver fills buffers at dispatch level, inside its USB completion. A
mapping takes references to the pages, so a new mode freeing them leaves
what a program still maps alive until it unmaps.

**Unplugged.** The driver calls `CameraWentAway`: streaming stops, a
waiting program wakes (`ErrorNoDevice`), the device leaves `/dev`; the
record stays for the handles still open, whose requests fail.

### The device ABI

`shared/Abi.Cameras.inc` (included by `Abi.SystemCalls.inc`; in the C
headers too). Every request is a control of the camera's handle, most
with a record (`CallControlHandleWithData`):

| Request | Record | What |
| --- | --- | --- |
| `ControlCameraDescribe` (700) | `TAbiCameraDescription` | kind (USB video), vendor, product, class version, mode count, control bits, streaming, location ("Port 2-1") |
| `ControlCameraGetMode` (701) | `TAbiCameraMode` | mode `Index`: FourCC, width, height, largest frame, default interval, up to 16 intervals (a list, or least, most and step) |
| `ControlCameraSetMode` (702) | `TAbiCameraStream` | mode and interval in (0: the default); what was negotiated, buffer count and size, mapping size out |
| `ControlCameraStart`, `Stop` (703, 704) | none | streaming on and off (stopping hands every buffer back) |
| `ControlCameraWaitFrame` (705) | `TAbiCameraFrame` | timeout in (`CameraWaitForever`); buffer, bytes, flags (error, truncated, still image, time stamp), sequence, kernel time, device time stamp out |
| `ControlCameraReleaseFrame` (706) | argument | gives buffer N back |
| `ControlCameraGetControl`, `SetControl` (707, 708) | `TAbiCameraControl` | value; read also gives minimum, maximum, step, default |
| `ControlCameraGetStatistics` (709) | `TAbiCameraStatistics` | frames, bad frames, dropped frames, invalid payloads, lost packets, packets, bytes |

Formats are FourCC codes: `YUY2` (4:2:2, Y0 U Y1 V), `NV12` (the Y
plane, then U and V interleaved at half height), `MJPG` (each frame a
JPEG, often without Huffman tables: the standard ones are meant), `H264`
(listed by no driver yet). Controls (`CameraControl*`): brightness,
contrast, hue, saturation, sharpness, gamma, gain, power line frequency
(0 off, 1 50 Hz, 2 60 Hz, 3 auto), backlight compensation, automatic
white balance (0/1), white balance temperature (kelvin), automatic
exposure (0/1), exposure time (100 us units). Description's `Controls`
has bit N set for control N.

`Sys.Cameras` (libsystem) wraps it: `TCameraDevice` opens, describes,
sets a mode and maps the buffers, waits for frames and gives them back,
reads and sets controls; `ListCameraPaths`, `CameraFormatName` and
`CameraControlName` / `CameraControlOfName` ("exposure-auto").

### USB video class driver

`Drivers.UsbVideo` takes USB video class functions (UVC 1.0, 1.1 and
1.5), such as the Framework Laptop 16's webcam (0BDA:5634). It is
offered the video control interface (class 0Eh, subclass 01h), reads
the function's descriptors, claims the streaming interface and
registers a camera. It is split by concern:

- **Descriptors** (`Drivers.UvcDescriptors`, pure): the control
  interface's header (version, clock, streaming interfaces), camera
  terminal (its controls bitmap), processing unit (its controls),
  output terminal, selector, encoding and extension units; the first
  streaming interface's input header (endpoint, still capture method),
  uncompressed (GUID to FourCC, bits per pixel), MJPEG and frame-based
  formats, their frames (size, largest frame, default interval, a list
  or a range of intervals), still image frames, colour matching, and
  every alternate setting's isochronous endpoint (wMaxPacketSize as it
  is, with a high speed endpoint's extra transactions in bits 11-12,
  and a SuperSpeed companion's wBytesPerInterval). Class descriptors
  are read only where they belong (the control interface's setting 0,
  the streaming interface's setting 0); anything cut short or past the
  arrays is counted (`LeftOut`), never read past the end. Streaming
  over bulk is noticed and refused at start.
- **Probe and commit** (`Drivers.UvcControls` encodes and decodes the
  26-, 34- or 48-byte record by class version; `Drivers.UsbVideoStream`
  negotiates): the mode's format, frame and nearest interval go in a
  probe (SET_CUR), the device answers (GET_CUR); the answer must be the
  format and frame asked, with a payload size. The largest frame is the
  device's (the descriptor's if it says 0; for uncompressed formats
  never below width x height x bits). Starting commits that answer,
  chooses the alternate setting with the least bandwidth that still
  carries the bytes the device sends each interval (as Linux's
  uvc_video; the largest, with a log line, if none does: some cameras
  ask for more than they use), selects it (SET_INTERFACE) and opens its
  endpoint. Stopping closes the endpoint and selects setting 0, which
  gives the bus bandwidth back.
- **Payloads to frames** (`Drivers.UvcPayload`, pure): each packet's
  payload header (length, FID, EOF, PTS, SCR, still image, ERR) is
  read; a frame ends at EOF or when FID toggles (a lost EOF); payloads
  with the FID of a frame just finished are its tail and dropped (out
  of sync); with no buffer free the whole frame is dropped; data past
  the buffer is cut (truncated) and marks it bad; ERR, a packet lost or
  missed, or an uncompressed frame not of its exact size marks it bad.
  The first PTS of a frame is its time stamp.
- **Controls** (`Drivers.UsbVideoControls`): each `CameraControl*`
  maps onto a processing unit control (brightness 02h ... white
  balance temperature auto 0Bh) or a camera terminal one (exposure
  mode 02h, exposure time 04h), present if its bit is in the entity's
  bmControls. Reading asks GET_CUR, GET_MIN, GET_MAX, GET_RES and
  GET_DEF (a range the device refuses reads 0); setting sends SET_CUR.
  Automatic exposure is a mode: on takes aperture priority (8, what
  webcams call auto) if GET_RES offers it, else plain auto (2); off is
  manual (1).
- **Packets**: 96 packets queued (12 ms at high speed), each a service
  interval's bytes (up to 3072 for 3 x 1024 at high speed) in its own
  64-byte aligned place in shared DMA pages, every 8th interrupting.
  Each finished packet is handed, at dispatch level under the
  controller's event lock, to the assembler, which copies the payload
  into the camera's buffer. A SuperSpeed alternate setting carrying
  more than a page each interval is not supported (the log says so).
- **Suspend to RAM**: the controller sets the endpoint up again; the
  driver's resume handler commits again, selects the setting and
  queues packets again if it was streaming.
- **Unplugged**: the framework is told first, then the stream closed.

What the log shows, for the laptop:

    [camera] Port 2-1: UVC 1.10 camera 0BDA:5634, 2 formats, 14 modes, 7 streaming settings (up to 3072 bytes)
    [camera] /dev/camera0: 14 modes, controls 0x3FFE (Port 2-1)
    [camera] Port 2-1: streaming 1280x720 interval 333333, setting 7 (3072 bytes an interval, 3072 asked), frames up to 1843200 bytes

and, when it is not taken, why (`video interface 0 not used: ...`), or
when a stream does not start (`the probe request failed`, `the camera
refused its streaming setting`, `the controller would not open the
streaming endpoint (bandwidth?)`). Linux's drivers/media/usb/uvc
(GPL-2.0-only) was read for behaviour only.

The driver is dual mode (`usb-video`, user mode by default): its
user-mode build is the `usb-video` package, which shares the pure
units above and streams through its grant's bus ring into the camera's
frame buffers through the camera class relay, the device ABI unchanged
([user-mode drivers: U2 as built](driver-framework-user-mode-u2.md));
`drivers mode usb-video kernel` selects this build.

QEMU has no USB video device, so the driver is checked on the host
(and in QEMU against the relay's virtual camera, `make usb-camera-test`):
`make camera-test` reads a UVC 1.1 webcam's descriptors modelled on the
specification's example camera with the high-bandwidth alternate
settings of real webcams (every field, the endpoint contexts each
setting gets), the same cut short at every length and randomly mutated
in guarded memory, probe and commit records, the controls' mapping, and
frame assembly through every case above.

### Isochronous IN on xHCI

`Drivers.XhciIsochronous` streams packets on an isochronous endpoint,
OUT (USB audio) and IN (cameras), following the behaviour of Linux's
xhci-ring.c:

- Each packet is a transfer descriptor: an isochronous TRB started as
  soon as possible (SIA), with its burst fields - TBC (bursts - 1) and
  TLBPC (packets in the last burst - 1): on high speed, one burst of
  up to 3 packets a microframe (TLBPC 2 for 3 x 1024); on SuperSpeed,
  bursts of Max Burst + 1 packets (`IsochronousBurstFields`); not
  before xHCI 1.0.
- IN packets are one piece of shared DMA memory and are marked to
  interrupt on a short packet (ISP), so the event's residue is exact;
  OUT packets may cross a page (a chained normal TRB).
- Every TD asks for its event (IOC), but all except every Nth block the
  interrupt (BEI): a camera's 8000 packets a second interrupt 1000
  times. The events still come; the next unblocked one interrupts.
- `Drivers.XhciIsochronousTracking` (pure) keeps the TDs in flight in
  order and decides what an event finishes: the TD it names (success,
  short packet: length minus residue; a transaction error or other
  failure: failed, with what moved), and every older TD still in
  flight, which the controller passed by (missed: missed service,
  overrun and underrun skip TDs without an event of their own). An
  event naming nothing in flight (a ring overrun or underrun) finishes
  nothing. Stopping finishes what is left as stopped.
- `UsbOpenIsochronousIn(Device, Address, RawMaximumPacket, Interval,
  Limit, InterruptEvery, Routines, Context)` opens the endpoint of the
  alternate setting by its raw wMaxPacketSize (alternate settings
  share the endpoint address and the low 11 bits; the endpoint context
  is built from the exact descriptor). `UsbCloseIsochronous` stops the
  endpoint, finishes what was in flight as stopped and drops the
  endpoint from the device's context (Configure Endpoint with its drop
  flag), so another alternate setting's can be added; a gone device's
  rings go with it. `UsbDeviceDma` gives class drivers the controller's
  DMA attributes for their packet memory.

`make camera-test` checks the tracking (packets missed before an event,
short packets, errors, ring overruns, stopping, wrapping) and the burst
fields; `make usb-descriptor-test` the endpoint contexts.

### The camera command

`camera` lists the cameras (location, controls, every mode with its
frame rates), prints or sets controls (`camera get`, `camera set
brightness=10 exposure-auto=0 exposure-time=300`), and takes a picture:
`camera capture shot.png` picks the largest mode (MJPEG first among
equal sizes; `-s 640x480`, `-f yuy2`, `-m N`, `-r 15` choose), lets 10
frames pass while the exposure settles (`-k`), skips damaged frames,
converts the frame (YUY2 and NV12 with BT.601 studio range,
`Image.Yuv`; MJPEG with the JPEG decoder, which takes the standard
Huffman tables when a frame has none) and saves PNG, or JPEG for `.jpg`.
`-o FILE` also writes the frame as it came. It prints the frame and the
stream's counts:

    /dev/camera0: 1280 x 720 MJPG, frame 11 of 61234 bytes, 0 bad, 0 dropped, 0 packets lost -> shot.png

`camera stream SECONDS` streams and counts: frames and the rate, damaged
frames, sequence gaps, the camera's counts and how busy the processors
were; `-n` checks frames that carry their number (the virtual camera's),
and a failed wait (a driver restart that could not take the stream up
again) stops and starts the stream, counted.
