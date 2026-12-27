# Driver framework: user-mode drivers, U2 as built

<!-- summary: user-mode drivers stage U2 as built: USB stream pools, isochronous transfers through bus rings, alternate settings with bandwidth refusal, a grant's function interfaces, the camera class relay and its restart, usb-video in dual mode, the virtual UVC camera, usbisotest on QEMU's usb-audio, frame rate, drops, latency and processor time in both modes, tests, what to try on the laptops' webcams, corrections to the design -->

Status: **built** (stage U2 of the
[user-mode drivers](driver-framework-user-mode.md) design, its
"Migration" section), on top of [U1](driver-framework-user-mode-u1.md).
This note says what exists, how it was tested, what it measured, and
where building it changed the design.

| Stage | State | Where |
|---|---|---|
| U0 | built | [U0 as built](driver-framework-user-mode-u0.md) |
| U1 | built | [U1 as built](driver-framework-user-mode-u1.md) |
| **U2** | built: host tests and QEMU tests pass; streams through rings run on QEMU's xHCI (isochronous OUT, usb-audio); the camera streams from the relay's virtual UVC camera at the full rate in both modes, also while crashing every 2 s; real webcams untested | `kernel/relay` (`Relay.UsbStreams`, `Relay.CameraClass`, `Relay.VirtualCamera`, `Relay.VirtualCameraModel`, changes in `Relay.UsbDevices`, `Relay.BusRing`, `Relay.UsbPolicy`, `Relay.Grants`), `kernel/drivers/usb` (`Drivers.UvcModes`, `Drivers.UsbFunctionInterfaces`, `Drivers.UsbVideo*` as usb-video), `kernel/io/Io.Cameras.pas`, `Io.CameraBuffers.pas`, `userland/lib/driver` (`Driver.UsbBus`, `Driver.GrantUsbBus`, `Driver.UsbReplay`), `userland/lib/drivers/{usb-video,usbisotest}` |
| U3 | built: [U3 as built](driver-framework-user-mode-u3.md) | |
| U4 to U6 | built: [U4](driver-framework-user-mode-u4.md), [U5](driver-framework-user-mode-u5.md), [U6](driver-framework-user-mode-u6.md) | |

## What exists

- **Protocol 1.2** (`DriverProtocolMinor = 2`, `shared/Abi.Drivers.inc`):
  the stream pool, isochronous transfers, alternate settings, bulk
  transfers in the pool (`DriverEntryStreamPool`), the interfaces a
  grant claims with its own, the camera class and class pools.
- **The whole configuration descriptor** (`ControlGrantUsbReadConfiguration`):
  the bus driver's copy, `wTotalLength` up to 64 KiB, read in pieces of
  8 KiB (a control call's record is at most 16 KiB); libdriver's
  `ReadConfiguration` puts them together, and usb-video reads its modes
  from it (a camera with many MJPEG and H.264 modes has more than the
  4 KiB a `GET_DESCRIPTOR` through a ring slot moves, which is left as
  the fallback for a bus without the call). Captures record it as a
  `D` line.
- **A grant's function.** A USB interface grant covers one interface;
  a camera or a sound device is a *function* of several (the video
  control interface and its streaming interface). When a video or audio
  control interface is bound (class 0Eh or 01h, subclass 01h), the
  relay claims the interfaces that go with it
  (`Drivers.UsbFunctionInterfaces`, pure: the interface association
  descriptor that holds it, else the UVC or UAC header's
  `baInterfaceNr` list), and the device manager binds nothing else to
  them. A claimed interface's node is started with the claiming
  driver's name but has no relay and no driver choice of its own
  (`UsbInterfaceNodeIsClaimed`): the rematch after the index
  (`Relay.Rematching`) skips it, since it goes and comes with its
  owner. The grant's description says which
  (`TAbiGrantUsbDescription.Claimed`) and how long the configuration
  descriptor is. The policy (`CheckUsbControlOfFunction`) lets the
  driver send class and vendor requests and the reading standard
  requests to a claimed interface as to its own, and `GET_STATUS` and
  class requests to the endpoints of any of their settings.
- **The stream pool** (`ControlGrantUsbOpenStream`, `Relay.UsbStreams`):
  up to 8 MiB a grant, opened once by the host, a section in the node's
  ledger that the host maps; every page is mapped for the controller
  once (`MapDmaPhysical`, through the IOMMU when there is one), not per
  transfer. It lives with the instance; a new instance opens its own.
- **Isochronous transfers through the bus ring**
  (`DriverUsbIsochronousIn`, `...Out`): up to 64 packets a transfer,
  the packet table (`TAbiUsbIsochronousPacket`: offset and length in
  the stream pool) in the ring's pool slot. The relay copies the table
  and checks each packet (`CheckUsbIsochronousPacket`: inside the
  pool, at most what the endpoint moves an interval, an IN packet in
  one page, an OUT one in at most two), then queues it: 16 transfers a
  queue, a queue an open endpoint, up to 4 a grant of either direction
  (a camera's video and metadata at once, a sound function's playback
  and capture). xHCI keeps a stream an endpoint as well (4 a device,
  `MaximumIsochronousStreams`; one an endpoint, not one a direction),
  and each endpoint gets its bandwidth when its setting is selected:
  a second stream that does not fit beside the first is refused
  `ErrorNoSpace` on its own. The controller asks for packets as
  it has room (`NextPacket`, at dispatch level, from xHCI's isochronous
  stream; 64 IN packets kept on the controller, one interrupt every 8)
  and says how each ended (`PacketDone`): the bytes, the status (an
  Abi error, or `DriverUsbPacketMissed` for a service interval the
  controller missed) and the frame number (`MFINDEX`, 1 ms, 11 bits)
  are written back into the table, and the transfer completes through
  the ring once every packet is done (`Value` the bytes, `Offset` when
  the last packet finished, microseconds since boot). Cancels, the
  deadline (`ErrorTimedOut`), an unplug (`ErrorNoDevice`) and the end
  of the instance (`ErrorInterrupted`) complete what is still queued,
  the packets not given to the controller marked so; packets the
  controller holds finish as it gives them back.
- **Bulk transfers in the stream pool** (`DriverEntryStreamPool`, up to
  64 KiB): for bulk-streaming cameras; run on the ring's thread like
  U1's bulk transfers, through a bounce buffer.
- **Alternate settings** (`DriverUsbSetInterface`, `Code` interface and
  setting): only for an interface the grant covers and a setting it
  has (`CheckUsbSetInterface`). The relay closes the interface's
  isochronous queues of the old setting, opens the new setting's
  endpoints into the stream pool (so the pool must be open before an
  isochronous setting is chosen: `ErrorInvalidArgument` otherwise) and
  only then sends `SET_INTERFACE`. When the controller has not the
  bandwidth (its Configure Endpoint fails) the transfer fails with
  `ErrorNoSpace`, Linux's `-ENOSPC`, and the device is not told, so it
  stays on its old setting. At the end of an instance every claimed
  interface goes back to setting 0.
- **The camera class relay** (`Relay.CameraClass`): a camera published
  by a user-mode driver is a camera of `Io.Cameras`, as the kernel's
  driver registers, so `/dev/cameraN` and its ABI do not change. The
  driver says what the camera is and its modes with camera events
  (`DriverControlCameraEvent`, 32 modes an event); the camera
  framework's routines become requests the routine waits for:
  configure (`DriverControlCameraConfigure`, the driver negotiates;
  its completion carries the interval and the frame size), start
  (`...Start`, with the frame pool's serial), stop, get and set a
  control. While streaming the relay keeps two fill reads posted
  (`DriverControlCameraFill`), each naming one of the camera's frame
  buffers; the host maps the camera's buffers as one section
  (`ControlGrantMapClassPool`: the relay made it over the framework's
  pages, `CreateSectionOverPages`, charged to the node), writes the
  frame where the buffer is, and completes the fill when the frame
  ends: the program gets that buffer as its next frame, with no copy
  between host and program.
- **A camera across restarts.** The camera stays registered and its
  programs' handles stay valid; frames in flight are lost. The relay
  keeps what was set (mode and interval, the controls set since) and,
  if the camera was streaming, configures the new instance, sets the
  controls and starts it into the same pool: the stream goes on. If a
  step fails, waiting for a frame fails with `ErrorIo`
  (`CameraStreamInterrupted`) until the program stops and starts the
  stream again. After a removal the camera leaves `/dev`; its record
  stays with the kernel while a program has it open.
- **usb-video in dual mode.** The kernel's UVC driver is now named
  `usb-video` and registered dual mode (`RegisterDualModeDriver`, user
  mode by default); its user-mode build is the `usb-video` package
  (`UsbVideo.Driver`, `UsbVideo.Stream`). What both builds decide alike
  is shared and compiled into the package: the descriptors
  (`Drivers.UvcDescriptors`), probe and commit records and controls
  (`Drivers.UvcControls`), modes, frame sizes settled as Linux settles
  them and the streaming setting (`Drivers.UvcModes`, new: taken out of
  `Drivers.UsbVideo` and `Drivers.UsbVideoStream`), and frame assembly
  (`Drivers.UvcPayload`). The user-mode build reads the configuration
  descriptor with `GET_DESCRIPTOR`, publishes the camera, negotiates
  with the probe, commits, opens the stream pool, selects the setting
  that carries the payload and keeps 6 isochronous transfers of 32
  packets (24 ms at high speed) submitted, each packet a slot of the
  pool; payloads go through the assembler into the frame buffer of the
  oldest fill posted (none: the frame is dropped and counted). Each
  completed fill carries the frame's bytes, flags and PTS, when the bus
  completion that ended it came (the latency stage) and the statistics.
- **The virtual UVC camera** (`driver.test=usb-virtual`): QEMU has no
  USB video device. `Relay.VirtualCameraModel` (pure) is a UVC 1.1
  high-speed camera, 1209:0001: an IAD, the control interface with a
  camera terminal and a processing unit (brightness, contrast), the
  streaming interface with settings 1 to 3 (512, 1024 and 3 x 1024
  bytes a microframe), YUY2 at 160x120, 320x240 and 640x480 at 30
  frames a second and 44 MJPEG frames of 16 intervals each (so the
  descriptor is 4323 bytes: 47 modes), probe and commit, the controls'
  GET and SET, and payloads with FID, EOF, PTS and SCR, each frame
  starting with its number; a second streaming interface (2) with a
  stream-based format, its endpoint 82h moving 64 bytes a microframe:
  a metadata block (UVC payload header, the block's number, PTS,
  exposure, brightness) each frame interval. `Relay.VirtualCamera`
  streams it in real time: a thread wakes every millisecond and serves
  the microframes due of each open stream, through the relay and its
  stream queues in user mode (the bus fits 1050 bytes a microframe over
  both endpoints: 640x480 needs setting 3, `ErrorNoSpace`; 320x240's
  setting 2 leaves no room for the metadata, which is refused while the
  video streams), through the kernel's frame assembler in kernel mode
  (`driver.mode=usb-video:kernel`, YUY2 only).
- **The metadata stream** (`Drivers.UvcMetadata`, pure; `UsbVideo.Metadata`):
  usb-video finds a second streaming interface of its function with a
  stream-based format (`VS_FORMAT_STREAM_BASED`, UVC 1.5's metadata
  beside the video), and when the pictures stream selects its setting
  and keeps 4 isochronous transfers of 32 packets on its endpoint,
  through its own queue, at the same time; blocks (payloads up to EOF,
  FID toggled each) are counted and logged at the stop (`metadata
  stream: N blocks, B bytes, O out of step, L packets lost`). Without
  the bandwidth the video streams alone. The camera ABI has nothing for
  metadata yet, so programs do not see it.
- **usbisotest** (a test driver, `driver.test=usb`): QEMU's USB audio
  device (46F4:0002) from user mode, outranking the kernel's audio
  driver by its id: it opens the stream pool, has a setting the
  interface has not refused, selects setting 1 and sends 64
  isochronous OUT transfers of 32 packets of 192 bytes on the real xHCI
  (a tone), cancels one more, and selects setting 0.
- **libdriver** (`Driver.UsbBus`): transfers carry packets
  (`UsbIsochronousTransfer`), pool offsets (`UsbPoolBulkTransfer`) and
  settings (`UsbSetInterfaceTransfer`); completions carry each
  packet's result; the bus opens the stream pool, maps class pools and
  reads the whole configuration descriptor.
  The model bus (`TModelUsbBus`) has a stream pool and class pools of
  its own and moves time a microframe at a time (`ServeMicroframes`,
  a packet for each endpoint streaming, so two streams of one device
  go side by side);
  the recording and replay buses capture isochronous transfers (`I`,
  `P`) and pool transfers (`B`) with their data, runs folded
  (`CompactHex`, "(0A80*74)").
- **camera stream SECONDS** counts a stream: frames, the rate,
  damaged frames, sequence gaps, numbers missed (`-n`, frames that
  carry their number), the camera's counts, how busy the processors
  were, and how often a failed wait made it start again.
- **Fixed on the way:** `Io.Cameras` knew an open by its device file's
  address, but a close carries a copy of the device file
  (`Io.BoundedRequests`), so the owner of a stream was never let go
  and a second program got `ErrorBusy` until reboot. An open is now
  known by its device file's `Context`, as the virtual gamepads do.

## Tests and measurements

All on the host (KVM, QEMU 11.1.4, 4 processors, high-speed virtual
camera at 160x120 YUY2, 30 frames a second, setting 1).

| | user mode | kernel mode |
|---|---|---|
| frames in 10 s | 300 (30.0 a second) | 300 to 301 (30.0) |
| damaged, gaps, numbers missed, dropped, packets lost | 0 | 0 |
| frame latency, median / 99th / max | 24 to 93 µs / 72 to 270 µs / 94 to 404 µs (two runs) | 7 to 15 µs / 32 to 45 µs / 42 to 228 µs |
| what the latency covers | the bus completion that ended the frame to the frame given to the camera framework (stages: host woken 11 to 47 µs, driver done 16 to 72 µs, relay 18 to 79 µs) | the packet that ended the frame to the frame finished |
| processors busy while streaming (all 4) | 2.3 % | 1.3 % |
| usb-video's host process | 261 processor ms in 10 s (2.6 % of one) | none |

- **Crashing every 2 s while streaming** (`drivers inject usb-video
  crash-every=2`, `camera -m 0 -n stream 12`): 339 of 361 frames came
  (22 lost while instances restarted: 6.1 %, about 120 ms a restart);
  6 restarts; the program saw no error (0 waits failed): each new
  instance took the stream up again into the same buffers. After the
  injection is cleared it streams at 30 frames a second, nothing lost.
- **Bandwidth:** 640x480 (2394 bytes a microframe, setting 3) is
  refused: `camera` fails at the start, the driver logs `setting 3: the
  bus has not the bandwidth`.
- **Two isochronous IN streams of one device** (the virtual camera's
  video and metadata, through two queues of the relay): in the 10 s
  stream 301 metadata blocks beside the 300 frames, 4816 bytes, none
  out of step, no packet lost; usb-video's host then used 373
  processor ms in 10 s (3.2 % of the four processors busy, the second
  stream's wake-ups with it); at 320x240 the metadata is refused for
  bandwidth (`metadata setting 1: the bus has not the bandwidth beside
  the video`) and the video streams at 30 a second. On a real xHCI two
  IN streams of one device are not tested: QEMU has no device with two
  isochronous endpoints.
- **Isochronous OUT on the xHCI** (usbisotest on QEMU's usb-audio, full
  speed): 2048 packets of 192 bytes in 2047 to 2048 ms (a packet a
  frame), none missed or failed, frame numbers in order; the cancelled
  transfer completes `ErrorInterrupted`; a setting the interface has
  not is refused (`ErrorInvalidArgument`); unplugged, the ledger finds
  nothing left of it (`[ledger] ... (usbisotest): nothing left after
  its removal`).
- `make camera-test` (host): the usb-video package against the
  modelled camera (`UvcUserModeTests`): the descriptor past 4 KiB read
  whole, the camera published with its 47 modes in two events, the
  metadata stream found and streamed beside the video (blocks whole,
  none out of step; refused beside 320x240's setting 2 while the video
  streams), probe and commit, 640x480 refused for bandwidth, setting 1
  selected, 6 transfers of 32 packets queued, frames in order and of
  the right size in the frame pool, carrying the bus completion's
  time; brightness read with its range and set, a control the camera
  has not unsupported; packets failed on purpose make frames bad and
  are counted; no fill posted drops frames; stop goes back to setting
  0 with nothing queued; a fill while stopped completes
  `ErrorInterrupted`. Then the same run replayed on its capture
  (`tools/CameraTest/captures/virtual-camera.txt`, 182 KB; `--record`
  writes it anew): every transfer, isochronous ones with their
  packets, as recorded, frames assembled from the recorded payloads.
- `make usb-driver-replay-test` (host, 166 checks): the stream policy
  (claimed interfaces, `SET_INTERFACE` as a control transfer still
  refused, settings, isochronous packets in the pool), the folded hex,
  the usb-video and usbisotest manifests, usbisotest against a
  modelled usb-audio and on its capture
  (`captures/usbisotest-audio.txt`), unplugged in flight.
- `make usb-camera-test` (QEMU, new): the first boot in user mode
  (the figures above, the controls, crash-every, usbisotest and the
  ledger), the second in kernel mode.
- Passed again: `usb-user-mode-driver-test`, `user-mode-driver-test`,
  `usb-nodes-qemu-test`, `usb-ledger-qemu-test`,
  `driver-rebind-qemu-test DRIVERS=usb`, the core boot test.

## What to try on the laptops

The Framework 16's camera module (0BDA:5634, high speed, YUY2 and
MJPEG) and the MSI GE76's webcam (an internal USB 2.0 camera; if it has
an infrared camera too, that is a second video function and gets a
host of its own):

1. `drivers index` lists `usb-video 1.0.0  dual mode, runs in user
   mode`; `drivers` has its relay running with a host; `log show -g
   usb-video` has `UVC ... camera VID:PID, N modes (B bytes of
   descriptors), streaming interface 1 by isochronous transfers`: N
   should be what `camera` lists in kernel mode too. A UVC 1.5 camera
   with a metadata interface adds `metadata stream on interface ...`,
   and after a stream `metadata stream: ... blocks` (the Framework's
   module and the MSI's webcam may have none).
2. `camera` lists the modes; `camera -s 640x480 -f yuy2 -n stream 30`
   (drop `-n`: a real camera's frames do not carry numbers) should give
   the mode's rate with no packets lost; `camera -s 1920x1080 -f mjpg
   stream 30` the same at the largest size; `camera capture shot.jpg`
   a picture.
3. `drivers latency` for the `usb-video` user-mode path; then `drivers
   mode usb-video kernel`, reboot, the same stream and `drivers
   latency` for the kernel path.
4. While `camera stream 60` runs, `drivers inject usb-video
   crash-every=5` (and `clear` after): the stream should go on with a
   few frames lost a restart.
5. `camera get`, `camera set brightness=...`, `exposure-auto=0
   exposure-time=...`: the values read back.
6. The privacy switch (Framework: the camera switch takes the device
   off the bus) and the MSI's camera key while streaming: the stream
   fails with `ErrorNoDevice`, the camera leaves `/dev`, the log has
   `nothing left after its removal`; switched on again it comes back.
7. Two programs: the second `camera stream` while one runs gets
   `ErrorBusy`; after the first ends the second starts.

## Design corrections from U2

- **Stream pools are the grant's and the class's, not one shared
  section.** The design had `SetupStream` make one section shared by
  the client, the kernel framework and the host, the device doing DMA
  into it, with no copy per frame. A UVC frame is not where the device
  writes: packets carry payload headers and a frame spans hundreds of
  packets of varying length, so the bytes must be put together. There
  are two pools: the **stream pool** (the grant's, mapped for the
  controller once, where packets land) and the **class pool** (the
  camera framework's own frame buffers, made into a section by the
  relay and mapped by the host, where frames are put together). The
  host copies each payload once, from packet to frame, as the kernel's
  build does; nothing is copied between host and program.
- **Alternate settings are a ring operation, not a control transfer.**
  `SET_INTERFACE` stays refused as a control transfer;
  `DriverUsbSetInterface` lets the relay open the new setting's
  endpoints (and so learn the bandwidth is there) before the device is
  told, and refuse with `ErrorNoSpace` while the device keeps its old
  setting. The stream pool must be open first.
- **A grant covers a function, not only an interface.** The design's
  USB interface grant is one interface; a camera needs its streaming
  interface too, an audio device its streaming interfaces. The relay
  claims them at bind from the IAD or the class header, and the policy
  treats them as the grant's own (but for `SET_INTERFACE`).
- **Isochronous streams are per endpoint, not per direction.** xHCI
  kept one IN and one OUT stream a device; a UVC 1.5 camera's metadata
  endpoint, or a camera with a microphone in the same grant, needs two
  IN streams at once. xHCI, the relay's bindings and its stream queues
  now keep one an endpoint (4 a device and a grant), and bandwidth is
  asked for each endpoint as its setting is selected.
- **A camera restart is replayed by the relay, not by a restart
  record.** The design kept "a camera's negotiated format" in the
  driver's restart record; the relay already knows the mode, interval
  and controls the program set, and asks the new instance for them.
  When that fails the program sees `ErrorIo` on its wait and starts
  again; the design's "generation" event for camera clients is not
  needed for this.
- **A claimed interface is never looked at on its own.** The rematch
  took a function's streaming interface for a node bound in the other
  mode (a dual-mode driver in user mode, no relay of its own) and
  restarted it alone; nothing matches a streaming interface, so it was
  left without a driver, and the code after the restart read its
  driver through nil (a panic on the Framework 16, its camera module
  0BDA:5634 bound at boot before the index). QEMU missed it because
  the virtual camera is a relay without a USB node. Now the rematch
  skips claimed interfaces, and `usbisotest` has a built-in half
  (`Drivers.UsbIsoTestBinding`, driver.test=usb) that binds QEMU's USB
  audio device at boot to a relay waiting for the package, the
  function's streaming interface claimed: `make usb-camera-test` walks
  the laptop's path through the rematch.
- **The configuration descriptor comes from the grant, whole.** A
  `GET_DESCRIPTOR` through a ring slot moves at most 4 KiB, which many
  webcams pass (dozens of MJPEG and H.264 frame descriptors); the bus
  driver has the whole descriptor from enumeration, so the grant gives
  it (`ControlGrantUsbReadConfiguration`), in pieces since a control
  call's record is at most 16 KiB.
- **QEMU's UVC device does not exist.** The design's `crash-every`
  test "during a camera capture from QEMU's UVC device" runs against
  the relay's virtual camera instead, and the real isochronous path is
  tested with QEMU's usb-audio (OUT only: QEMU has no isochronous IN
  device).
- **A driver host's standard error goes to the log**, not to the serial
  console: tests read a host's lines with `log show -g`.
- **The latency budget holds with room.** User mode adds 10 to 80 µs at
  the median and up to about 400 µs at the worst to a frame that takes
  33 ms; the cost is the host's wake-ups (32 packets, 4 ms a transfer:
  about 250 a second at high speed), 2.6 % of one processor at 160x120
  in QEMU. Fewer, larger transfers (64 packets) halve it if a real
  camera needs that.
