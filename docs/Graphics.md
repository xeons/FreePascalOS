# The graphics framework

<!-- summary: GPU framework: GEM, VM binding, command submission, KMS, the Intel and AMD drivers, Mesa -->

This is the design of FreePascalOS's kernel graphics framework: the
part of the kernel that GPU drivers plug into, the interface programs
reach it through, and how the display server and Mesa use it. It is a
DRM-compatible design: the objects, the ioctl numbers and the record
layouts are Linux's, so that libdrm, Mesa's iris/ANV (Intel) and
radeonsi/RADV (AMD) drivers and Mesa's virgl driver can run on it with
small platform patches, and so that the Intel and AMD kernel drivers can
be translated from the MIT-licensed parts of Linux's (`drivers/gpu/drm/i915`,
`drivers/gpu/drm/xe`, `drivers/gpu/drm/amd`) with their structure kept.
Underneath it is this kernel's: the I/O manager's devices and requests,
handles instead of file descriptors, kernel events, deferred calls and
timers, `Io.Dma` for memory devices reach.

The first driver is virtio-gpu, which QEMU emulates, so everything here
is tested without the real hardware; the real GPUs (Intel Iris Xe on
Alder Lake-P, 8086:46A6; AMD Radeon RX 6700 XT, Navi 22, gfx1031; RX
7700S laptop GPU, Navi 33, gfx1102; RX 9070 XT, Navi 48, gfx1201) are
tested by booting real machines.

The sections: the pieces and where they live; the objects (devices and
nodes, files, buffer objects, the memory manager, GPU virtual memory,
fences and sync objects, the scheduler, sharing); KMS; the user-mode
interface (device nodes, ioctls, mapping, events); the display server as
a KMS client; firmware, power and resets; how drivers plug in; virtio-gpu;
user mode (libdrm, Mesa); tests; the order of work; and what is done.

## Where things are

| Path | What |
|---|---|
| `shared/Abi.Graphics.inc` | The DRM core ABI: ioctl numbers (the mode ioctls' too), capabilities, buffer and sync object records, events (Linux's `drm.h` subset), with Linux's numbers and layouts |
| `shared/Abi.GraphicsModes.inc` | KMS: mode objects, properties, the mode ioctls' records, pixel formats (Linux's `drm_mode.h` and `drm_fourcc.h` subsets) |
| `shared/Abi.GraphicsVirtio.inc` | virtio-gpu's driver-private ioctls (Linux's `virtgpu_drm.h`) |
| `shared/Abi.GraphicsSystem.inc` | This system's additions: `DRM_IOCTL_FPOS_GET_NODE`, plane types, connector states |
| `shared/Abi.Graphics.pas` | The unit that includes the four |
| `shared/Abi.SystemCalls.inc` | `CallControlHandleWithData` (the ioctl path with a record), `ControlDisplayGetGraphicsOutput` |
| `kernel/io/Io.Requester.pas` | A dispatch routine's access to its caller's memory and handles |
| `kernel/drivers/graphics/Graphics.*` | The framework |
| `kernel/drivers/virtio/Drivers.VirtioGpu*` | The virtio-gpu driver |
| `kernel/drivers/graphics/intel/Drivers.Intel*` | The Intel driver (Iris Xe, Gen12; see "The Intel driver") |
| `shared/Abi.GraphicsIntel.inc` | The i915 ioctls (Linux's `i915_drm.h` subset), C header `<freepascalos/drm/i915_drm.h>` |
| `tools/IntelGpuTest` | Host tests of the Intel driver's pure logic (`make intel-gpu-test`) |
| `kernel/drivers/graphics/amd/AmdGpu.*` | The AMD driver (Navi 2x, Navi 3x, Navi 4x; "The AMD driver") |
| `scripts/amd-registers.py`, `kernel/drivers/graphics/amd/registers/*.list` | The AMD register definitions generated from Linux's headers |
| `tools/AmdGpuLogicTest` | Host tests of the AMD driver's pure logic (`make amdgpu-logic-test`) |
| `userland/lib/system/Sys.Graphics.pas`, `Sys.Kms.pas`, `Sys.DisplayKms.pas` | Pascal wrappers of the ioctls; KMS objects and atomic commits; displays driven through KMS (the display server's path) |
| `ports/graphics/libdrm`, `ports/graphics/drmtest` | libdrm with the platform patch, and its check on the system |
| `userland/tests/graphicstest.pas`, `userland/commands/display/kmstest.pas` | The OS test of the framework and a modetest-like tool |
| `tools/GraphicsLogicTest` | Host tests of the pure logic (`make graphics-logic-test`) |
| `toolchain/linux-drm-headers` | Stand-ins that lay the generated headers' layout test out over Linux's own headers |

The C headers `<freepascalos/drm/drm.h>`, `drm_mode.h`, `virtgpu_drm.h`
and `fpos_drm.h` are generated from the four include files
(`scripts/make-c-headers.py`, interfaces `graphics`, `graphics-modes`,
`graphics-virtio`, `graphics-system`) and installed with the C library;
see "The ABI in C".

## The pieces

```
  programs (Mesa, libdrm, the display server, kmstest)
        |  open /dev/dri/card0, /dev/dri/renderD128
        |  ioctl -> CallControlHandle / CallControlHandleWithData
        |  mmap  -> CallMapMemory / CallMapHandle    read/poll: events
  ------+-----------------------------------------------------------------
  Graphics.Types        the records: device, driver operations, files,
                        buffer objects, KMS objects, commits
  Graphics.Devices      registering a GPU, its two nodes, files, power
  Graphics.Ioctls       ioctl table: number -> handler, checks, copy in/out
                        (Graphics.CoreIoctls, SyncObjectIoctls, KmsIoctls,
                        KmsCommitIoctls)
  Graphics.Events       a file's events (flip completions, vblanks)
  Graphics.BufferObjects   GEM-like buffer objects
  Graphics.MemoryManager   placements, eviction (TTM-like)
  Graphics.AddressSpaces   GPU virtual memory (VM binding)
  Graphics.Fences       fences on timelines
  Graphics.SyncObjects  binary and timeline sync objects
  Graphics.Scheduler    a job scheduler per ring
  Graphics.Sharing      buffers and fences as handles (dma-buf, sync_file)
  Graphics.Kms*         modesetting: objects, properties, atomic, vblank
  Graphics.DisplayEmulation   KMS outputs as /dev/displayN (fbdev-like)
  (planned: Graphics.AddressSpaces, Graphics.Reservations,
   Graphics.Firmware, Graphics.Recovery)
  ------+-----------------------------------------------------------------
        |  TGraphicsDriverOperations (one table per driver)
  Drivers.VirtioGpu*   (later: Drivers.Intel*, Drivers.Amd*)
```

## Devices and nodes

A GPU driver describes its device with a `TGraphicsDevice`
(`Graphics.Devices`): its name, date and version (what
`DRM_IOCTL_VERSION` returns, Linux's driver name so that Mesa's loader
picks the right driver: `virtio_gpu`, `i915`, `xe`, `amdgpu`), its
features (`GraphicsFeature*`: modesetting, rendering, GEM, PRIME, sync
objects, timeline sync objects, atomic), its bus identity (PCI address,
vendor, device, subsystem and revision), its driver operations table
(below) and the driver's own context. `RegisterGraphicsDevice` gives it
a minor number and makes its nodes, I/O devices of the driver
`graphics`:

- the **primary node** `cardN` (minor N, from 0): everything, modesetting
  included; mode `rw-rw----` for root and the group `video`;
- the **render node** `renderD(128+N)`: rendering only (buffer objects,
  sync objects, the driver's submission ioctls), no modesetting and no
  authentication, `rw-rw-rw-` as on Linux (it gives no access to the
  screen or other programs' buffers). A device without rendering has no
  render node; one without modesetting no KMS objects.

Programs name them `/dev/dri/card0` and `/dev/dri/renderD128`, as on
Linux: the kernel's path rules map `/dev/dri/NAME` to the device `NAME`
(as `/dev/pts/N` is `ptsN`), so they are also `/dev/card0` in the flat
`/dev`. `DRM_IOCTL_FPOS_GET_NODE` (below) tells a program which node and
which device a handle is, in place of Linux's `st_rdev` and sysfs.

## Files: what an open node holds

Each open of a node is a **graphics file** (`TGraphicsFile` in
`Graphics.Types`, made by `Graphics.Devices`, the device file's
context; `struct drm_file` in
Linux): the node it was opened on, the client capabilities it set
(`DRM_CLIENT_CAP_UNIVERSAL_PLANES`, `_ATOMIC`, `_STEREO_3D`,
`_ASPECT_RATIO`, `_WRITEBACK_CONNECTORS`, `_CURSOR_PLANE_HOTSPOT`), its
**handle tables** (buffer objects; sync objects; both
`Graphics.HandleTables`: small integers from 1, lowest free first, like
Linux's IDR), the framebuffers and property blobs it made (destroyed
when it closes), its **event queue** (page flip and vblank events,
read with `read`), whether it is the **master**, and the driver's own
per-file state (contexts, VMs: the driver's `OpenFile`/`CloseFile`).

**Master.** Modesetting needs the master: the first file opened on the
primary node becomes it, `DRM_IOCTL_DROP_MASTER` gives it up and
`DRM_IOCTL_SET_MASTER` takes it back when nobody has it (root may take it
always, which a session switch would use). Other files on the primary
node may read the KMS state but not change it. There is no
authentication (`DRM_IOCTL_GET_MAGIC`/`AUTH_MAGIC` succeed and do
nothing): the legacy DRI2 handshake is not used; render nodes are how
clients render.

**Events** (`Graphics.Events`): a fixed record per event
(`struct drm_event_vblank`: type, length, user data, time, sequence,
CRTC), queued on the file that asked, at most 4 KiB waiting (Linux's
`event_space`: a commit asking for an event is refused with `ENOMEM`
when there is no room). The file's ready event is signalled while
events wait, so `poll` and `CallWaitForHandles` on the handle work
(the device file's own ready event, `TDeviceFile.ReadyEvent`, which the
kernel's readiness rules prefer to the device's). `read` returns whole
events, blocks (alertably) while there are none, and with `O_NONBLOCK`
fails with `EAGAIN`.

## Buffer objects

A **buffer object** (`TGraphicsBufferObject`, `Graphics.BufferObjects`;
a GEM object in Linux) is memory the GPU uses: a size in pages, where it
lives now (its placement and backing, below), a reference count, the
driver's context (a virtio-gpu resource, an i915 object, an amdgpu BO),
its fake mapping offset, and the sharing object it was exported as.
Files name them with handles; every handle holds a reference, and so do
framebuffers, jobs in flight, mappings and sharing objects, so a buffer
lives until the last of them is gone.

- `DRM_IOCTL_GEM_CLOSE` drops a handle. Flink names (global, guessable
  32-bit names) are not supported (`GEM_FLINK`/`GEM_OPEN` fail with
  `ENODEV`, as on a render node in Linux): buffers are shared with
  PRIME only.
- Dumb buffers (`MODE_CREATE_DUMB`, `MODE_MAP_DUMB`, `MODE_DESTROY_DUMB`)
  are linear buffers for scanout drawn by the processor; every
  modesetting driver has them (the framework makes them with the
  driver's `CreateBuffer` and a linear layout).
- Drivers add their own creation ioctls (`DRM_IOCTL_I915_GEM_CREATE_EXT`,
  `DRM_IOCTL_AMDGPU_GEM_CREATE`, `DRM_IOCTL_VIRTGPU_RESOURCE_CREATE`) on
  top of `CreateGraphicsBufferObject`.

### Backing and placements: the memory manager

`Graphics.MemoryManager` is TTM's job here: where a buffer's memory is
and moving it. A device has **memory domains**, each a
`TGraphicsMemoryDomain` with a kind, a size and a range allocator:

- **System** (`GraphicsDomainSystem`): ordinary pages the GPU cannot reach
  until bound; always there, sized by the commit limit;
- **GTT** (`GraphicsDomainGtt`): pages of system memory the GPU reaches
  through its translation table (the GGTT on Intel, the GART on AMD, the
  guest pages a virtio-gpu resource is backed by): the domain's range
  allocator hands out the aperture's address space, the pages are
  ordinary pages;
- **VRAM** (`GraphicsDomainVram`): the card's own memory (AMD's discrete
  cards; Intel's integrated Iris Xe has none, its "stolen" memory is
  used only for the boot framebuffer), allocated as ranges of the BAR
  (`Graphics.RangeAllocator`, first fit with alignment and a range
  limit, like `drm_mm`).

A buffer has a **placement list**: the domains it may live in, in order
of preference, with flags (`PlacementContiguous`, `PlacementMappable`
for the processor-visible part of VRAM, `PlacementTopDown`).
`ValidateBuffer` puts a buffer where its list allows: in its first
domain if there is room, else **eviction** makes room: the domain's
buffers are kept on a least-recently-used list (a buffer moves to its
end whenever a job uses it), and from its front, skipping pinned
buffers and buffers a job still uses (their fences not signalled; the
eviction waits for them only when nothing else can go), buffers are
moved to the next domain of their own placement list (VRAM to GTT,
GTT to system) until the range fits; if none can, the next domain of
the list is tried; if no domain can, the call fails with `ENOMEM`. The
moving is the driver's (`MoveBuffer`: a copy by the GPU's copy engine
or the processor, and the page tables changed), with a fence the
buffer's next user waits for. **Pinning** keeps a buffer where it is
(scanout buffers while shown, firmware areas); the memory manager never
moves a pinned buffer.

Under memory pressure (`Memory.Pressure`'s callback) the system
domain's idle buffers that are copies of VRAM contents could be given
up; GTT buffers are swapped out by moving them to the system domain.
Swapping system pages to disk is not done (the kernel has no swap).

The logic (placement, LRU order, which buffers to evict, the range
allocator) is pure, in `Graphics.RangeAllocator` and
`Graphics.MemoryManager`, and tested on the host.

### Mapping into programs

**Device memory** (`BufferDeviceMemory`): a discrete GPU scans out
of its own VRAM only, so a buffer can live there instead of in pages:
the driver's `AllocateDeviceMemory` places it and fills its
`DeviceMemory` (the processor's physical address through the BAR, the
kernel's mapping, the device's own address), `FreeDeviceMemory` gives it
back; such a buffer has no pages and the memory manager does not move
it (it is the driver's until the VRAM domain runs). A device that sets
`Kms.ScanoutInDeviceMemory` gets its dumb buffers and its display
emulation's framebuffers made there.

A buffer is mapped with `mmap` on the node's handle at the buffer's
**fake offset** (`MODE_MAP_DUMB` and the drivers' map ioctls return it:
a page-aligned range of a 2^40-sized offset space, given out by a range
allocator per device, as Linux's `drm_vma_offset_manager`), or with
`mmap` on its sharing handle at offset 0. The node's map routine
(`IoFunctionMap`) finds the buffer by the offset and gives the kernel
its pages: system and GTT buffers as a **page list** (`TIoRequest.MapPages`:
each page referenced by the mapping, so pages stay valid while mapped
even if the buffer is destroyed), VRAM buffers as a physical range of the
BAR, write-combined (device memory buffers: their range of the BAR).
A buffer mapped by a program is pinned in a domain
the processor can reach for as long as the mapping lasts: page faults
that move it on demand (Linux's `ttm_bo_vm_fault`) are a later step,
needed for VRAM pressure on AMD.

`CallMapMemory` (mmap) takes device handles for this: a shared mapping
of a device handle is the device's mapping (`MAP_FIXED` refused).

### GPU virtual memory

Modern GPUs run each context in an address space of its own
(`Graphics.AddressSpaces`; `drm_gpuvm` in Linux): a `TGraphicsAddressSpace`
is a range allocator over the GPU's virtual addresses plus the list of
**mappings** (buffer, offset in it, GPU address, size, flags) the driver
turns into page table entries. Binding (`MapRange`) and unbinding
(`UnmapRange`) are the operations the drivers' VM ioctls implement
(amdgpu's `DRM_IOCTL_AMDGPU_GEM_VA`, xe's `DRM_IOCTL_XE_VM_BIND`, i915's
softpin through execbuffer's object offsets); a bind can wait for
fences and signals a fence of its own when the page tables are written
(binds go through the scheduler, like jobs, on a bind queue). Userptr
(GPU access to a program's own pages) is a later step.

## Fences, timelines and sync objects

A **fence** (`TGraphicsFence`, `Graphics.Fences`) is a one-shot signal
that some GPU work is done: it belongs to a **timeline** (a context:
a 64-bit number given out by `AllocateFenceContexts`) and has a
sequence number on it; fences of one timeline signal in order, so
"later than" is a comparison of sequence numbers (wrap-safe). A fence
has a reference count, a signalled flag, an error (`ECANCELED` for work
dropped by a reset, `ETIMEDOUT`), the time it signalled, and a list of
callbacks run when it signals (at up to dispatch level, so a callback may
queue a deferred call or signal a kernel event but not sleep). Waiting
(`WaitForFence`, alertable, with a timeout) attaches a callback that
signals a kernel event. The driver signals hardware fences from its
interrupt's deferred call (`SignalFence`); `EnableSignaling` asks it to
turn its interrupt on when a waiter appears. This is written for this
kernel, not translated from Linux's `dma-fence.c` (GPL-2.0-only).

A **sync object** (`Graphics.SyncObjects`; `drm_syncobj`) is a
container of fences with a handle in a file:

- **binary**: holds one fence (or none); `SYNCOBJ_SIGNAL` puts a
  signalled fence in, `SYNCOBJ_RESET` takes it out, a submission
  replaces it with its own;
- **timeline**: a 64-bit counter with a list of points, each a fence
  (`TGraphicsTimelinePoint`); a point is signalled when its fence is and
  so are all points before it; `SYNCOBJ_QUERY` gives the last signalled
  point, `SYNCOBJ_TIMELINE_SIGNAL` adds signalled points,
  `SYNCOBJ_TRANSFER` copies a point (or a binary fence) to another point
  or object, `SYNCOBJ_TIMELINE_WAIT` waits for points (any or all;
  `WAIT_FOR_SUBMIT` waits for a point's fence to be added first;
  `WAIT_AVAILABLE` only for it to be added). Points are kept in order;
  a point added below the last one is refused (as Linux's chain
  requires). The point logic is pure (`Graphics.TimelinePoints`) and
  tested on the host.

`SYNCOBJ_WAIT` and `SYNCOBJ_TIMELINE_WAIT` take an absolute
`CLOCK_MONOTONIC` time in nanoseconds (Linux's `timeout_nsec`): the
kernel's uptime clock is the same clock (`Kernel.Clock`, `CLOCK_MONOTONIC`
of the C library).

Sync objects can be exported as handles (`SYNCOBJ_HANDLE_TO_FD`,
imported with `SYNCOBJ_FD_TO_HANDLE`) to share them between processes
(Vulkan's opaque fd semaphores), or have their fence exported as a
**sync file** (`DRM_SYNCOBJ_HANDLE_TO_FD_FLAGS_EXPORT_SYNC_FILE`) and a
sync file's fence imported (`..._IMPORT_SYNC_FILE`): see "Sharing".

## The scheduler

Each hardware ring (an engine queue: render, copy, video; amdgpu's
gfx/compute/SDMA rings, i915's engines; virtio-gpu's control queue) has
a **scheduler** (`Graphics.Scheduler`; `drm_sched`, which is MIT in
Linux and the reference for this one):

- A **job** (`TGraphicsJob`) is one submission: the driver's command
  buffer, its **dependencies** (fences: the in-fences of the submission,
  the sync objects it waits for, the buffers' implicit fences) and two
  fences of its own: *scheduled* (it was given to the hardware) and
  *finished* (the hardware fence signalled; this is what sync objects
  and buffers are given, right at submission, before the job runs).
- An **entity** (`TGraphicsSchedulerEntity`) is a context's queue of
  jobs on one scheduler, run in order; each has a priority (kernel, high,
  normal, low).
- The scheduler's thread (one kernel thread per scheduler) picks the
  next job: the highest priority run queue first, round robin among its
  entities with a job at their front, and only a job whose dependencies
  have all signalled (a job waiting for a dependency registers a callback
  that wakes the thread). It calls the driver's `RunJob`, which writes
  the ring and returns the hardware fence; when that signals, the job's
  finished fence signals with its error and the job is freed. At most
  `HardwareQueueDepth` jobs are on the hardware at once (the ring's
  room).
- A **timeout** per job (the driver's, 10 s by default): a job whose
  hardware fence has not signalled by then is reported to the driver's
  `TimedOutJob` (see "Resets").

The selection logic (priority, round robin, dependencies, queue depth)
is pure (`Graphics.SchedulerQueues`) and tested on the host; the threads
and fences are the kernel's.

Implicit synchronization: every buffer has a **reservation**
(`Graphics.Reservations`; `dma_resv`, MIT): the fences of the jobs
writing it (exclusive) and reading it (shared). A submission adds its
finished fence there, and a job using a buffer depends on its earlier
writers (and, writing, on its readers). This is what makes a buffer
rendered by one process and shown by the display server wait for the
rendering, without explicit fences. Drivers whose user-mode drivers do
their own synchronization (Vulkan, amdgpu with explicit sync) skip it
per submission.

## Sharing: buffers and fences between processes

Linux shares with file descriptors (dma-buf, sync_file); here a file
descriptor is a kernel handle, so they are handles of device files of
two unnamed devices of the framework (`Graphics.Sharing`):

- a **shared buffer** (`PRIME_HANDLE_TO_FD`): a device file whose
  context references the buffer object; `PRIME_FD_TO_HANDLE` on the
  same device gives the buffer (the same object: importing a buffer the
  file already has gives its existing handle, as Linux does); `mmap` of
  the handle maps the buffer; closing the last handle drops the
  reference. Between two different GPUs (a later step: the display on
  Intel, rendering on AMD) importing makes an object of the importing
  device on the same pages (system memory only).
- a **sync file**: a device file holding a fence; `poll` on it says
  whether the fence signalled (its ready event); `SYNCOBJ_FD_TO_HANDLE`
  with `IMPORT_SYNC_FILE` takes the fence into a sync object. Linux's
  `SYNC_IOC_MERGE` and `SYNC_IOC_FILE_INFO` ioctls are understood
  (Mesa's `libsync.h` uses them).

They travel like any handle: passed to a child, sent in a channel
message (the display server gets a client's buffer that way), sent with
`SCM_RIGHTS` on a local socket (what Wayland and X compositors do).
`DRM_PRIME_CAP_IMPORT | DRM_PRIME_CAP_EXPORT` is reported.

## KMS: modesetting

The KMS core (`Graphics.Kms*`) is Linux's atomic modesetting with the
same objects, properties and rules, so that programs written for it
(the display server, `kmstest`, Weston or a Wayland compositor later)
work unchanged.

### Objects

Every mode object has an id (`Graphics.KmsObjects`: one id space per
device, from 1) and a type (`DRM_MODE_OBJECT_*`):

- **CRTC**: a scanout engine: it reads its planes and makes a picture
  of a mode (timings) for its encoders;
- **plane**: a picture source of a CRTC: *primary* (the background,
  one per CRTC), *cursor* (small, on top) and *overlay* planes, each
  with the formats (fourcc codes) and modifiers it can show and the
  CRTCs it can serve (`possible_crtcs`);
- **encoder**: turns a CRTC's picture into a signal (TMDS, DisplayPort,
  virtual); `possible_crtcs` and `possible_clones`;
- **connector**: an output (HDMI-A-1, DP-2, Virtual-1): its connection
  status, its modes (from the EDID, `Drivers.Edid` and
  `Drivers.DisplayModes`), physical size, subpixel order, encoders;
- **framebuffer**: up to four buffer objects with the pitches, offsets,
  a fourcc pixel format and a modifier (`ADDFB2`; `ADDFB` for the old
  depth/bpp form); referenced by the planes showing it;
- **property** and **blob** (below).

### Properties

Every object's state is a set of **properties** (`Graphics.KmsProperties`):
named, typed (range, signed range, enum, bitmask, blob, object), with
flags (immutable, atomic-only). The standard ones, created by the core
with Linux's names, are what atomic clients use:

- planes: `type` (immutable enum: Overlay, Primary, Cursor), `FB_ID`,
  `CRTC_ID`, `SRC_X`, `SRC_Y`, `SRC_W`, `SRC_H` (16.16 fixed point),
  `CRTC_X`, `CRTC_Y`, `CRTC_W`, `CRTC_H`, `IN_FENCE_FD`, `rotation`,
  `zpos`, `IN_FORMATS` (a blob of formats and modifiers), `FB_DAMAGE_CLIPS`,
  `HOTSPOT_X`/`HOTSPOT_Y` (cursor planes of virtual drivers);
- CRTCs: `ACTIVE`, `MODE_ID` (a mode blob), `OUT_FENCE_PTR`,
  `VRR_ENABLED`, later `GAMMA_LUT`, `DEGAMMA_LUT`, `CTM`;
- connectors: `CRTC_ID`, `DPMS`, `EDID` (blob), `link-status`,
  `non-desktop`, `TILE`.

Drivers add their own (`max bpc`, `Broadcast RGB`, `content type`...).
A **blob** (`Graphics.KmsObjects`) is an immutable byte string with an id:
a mode (`struct drm_mode_modeinfo`), an EDID, gamma tables, damage
rectangles; programs make them (`CREATEPROPBLOB`) and destroy them;
the core makes the EDID and `IN_FORMATS` blobs.

### Atomic state and commits

The whole configuration is one **atomic state** (`Graphics.KmsState`):
for every CRTC (`active`, `enable`, the mode, the planes and connectors
on it), plane (framebuffer, CRTC, source and destination rectangles,
in-fence, rotation, zpos) and connector (CRTC, encoder). A commit
(`Graphics.KmsAtomic`, `DRM_IOCTL_MODE_ATOMIC`):

1. starts from a copy of the current state of the objects it names,
2. sets the properties it names (`objs`, `count_props`, `props`,
   `prop_values`), each checked against its type,
3. adds what they affect (a CRTC whose mode changes pulls in its
   connectors and planes),
4. is **checked**: the core's rules (`Graphics.KmsChecks`: a plane has
   both a framebuffer and a CRTC or neither; its source rectangle lies
   inside the framebuffer; a format the plane takes; an active CRTC has
   a mode and at least one connector, an inactive one keeps no planes
   shown; a connector names a CRTC its encoder can drive; a mode change
   needs `DRM_MODE_ATOMIC_ALLOW_MODESET`; no object in two commits at
   once), then the driver's `AtomicCheck` (scaling, bandwidth, the
   number of planes, which plane may cover what),
5. with `DRM_MODE_ATOMIC_TEST_ONLY`, stops there and reports;
6. else is **committed**: the driver's `AtomicCommit` makes it so (modes,
   then planes), the new state becomes the current one, and on the next
   vblank the old framebuffers are let go and the events requested
   (`DRM_MODE_PAGE_FLIP_EVENT`: one `DRM_EVENT_FLIP_COMPLETE` per CRTC)
   are queued. `DRM_MODE_ATOMIC_NONBLOCK` returns at once (the commit
   finishes in the commit thread of the device after the in-fences
   signalled); a commit on a CRTC whose previous nonblocking commit
   has not finished fails with `EBUSY`. `OUT_FENCE_PTR` gives a sync
   file signalled when the commit shows.

The checks of step 4 are pure functions of the state and are tested on
the host. **Legacy** ioctls are carried out as atomic commits
(`Graphics.KmsCommitIoctls`, Linux's "atomic helpers"): `SETCRTC` (mode, a
framebuffer on the primary plane, connectors), `PAGE_FLIP` (the primary
plane's framebuffer, at the next vblank, with an event; `DRM_MODE_PAGE_FLIP_ASYNC`
where the driver allows tearing), `SETPLANE`, `CURSOR`/`CURSOR2` (on the
cursor plane: a 64x64 ARGB buffer, the hotspot), `OBJ_SETPROPERTY`,
`DIRTYFB` (damage on a framebuffer: what virtio-gpu copies to the host),
the `GET*` ioctls read the current state. Without
`DRM_CLIENT_CAP_UNIVERSAL_PLANES` a program sees only the overlay
planes, without `DRM_CLIENT_CAP_ATOMIC` no atomic ioctl, as on Linux.

### Vblank and page flips

Each CRTC counts **vblanks** (`Graphics.KmsVblank`): the driver calls
`HandleVblank` from its interrupt (or a timer for virtual hardware: a
CRTC without a vblank interrupt is given one by a timer at the mode's
refresh rate, which virtio-gpu uses, the flip's completion being when the
host has the new picture). It keeps the count and its time, sends the
events waiting for it (flip completions, `WAIT_VBLANK` with
`_DRM_VBLANK_EVENT`, `CRTC_QUEUE_SEQUENCE`), and finishes the commits
waiting for it. `WAIT_VBLANK` and `CRTC_GET_SEQUENCE` read it; the
interrupt is enabled only while someone waits (`EnableVblank`,
`DisableVblank` of the driver, turned off a while after the last
waiter).

### Cursor, gamma, colour

The cursor is a plane (`DRM_PLANE_TYPE_CURSOR`); legacy `CURSOR` and
`CURSOR2` set it. `DRM_CAP_CURSOR_WIDTH`/`HEIGHT` report its size (64).
Gamma (`GAMMA_LUT`, legacy `SETGAMMA`), degamma and the colour
transformation matrix (`CTM`) are properties the Intel and AMD drivers
will add; the core already carries blob properties for them.

### Multiple monitors

Every connector with a monitor is an output; the display server drives
each from its own CRTC with its own primary plane (and its own cursor
plane), in one atomic commit for all of them when they change together.
Connector hotplug (`DRM_MODE_CONNECTED` changing) is reported as a
`HOTPLUG` event on the node: a uevent in Linux, here an event read on
the file with `DRM_EVENT_FPOS_HOTPLUG` when the client asked for it
(`DRM_CLIENT_CAP_FPOS_HOTPLUG_EVENTS`), so the display server can lay
the screens out again.

## Display emulation: /dev/displayN on KMS

The text console, `display`, `displaybench` and programs using
`Sys.Display` know the display devices of "The display device" in
Architecture.md. A KMS driver's connectors are made display devices
too by `Graphics.DisplayEmulation` (Linux's fbdev emulation, a kernel
client of KMS): each gets a framebuffer of contiguous memory big enough
for its largest mode (a buffer object pinned in system memory), shown
with a kernel commit; its `SetMode` is a modeset, its `Flush` a dirty
framebuffer, its cursor the CRTC's cursor plane. A device's emulation
yields to its master: while a program is master of the primary node,
the emulation's commits are skipped (and its display device refuses
to open with `EBUSY`); when the master closes or drops the master, the
emulation's configuration is committed again (Linux's
`drm_client_restore` on last close), so the console comes back after a
display server ends. Bochs and firmware framebuffers stay as they are:
they have no GPU behind them and gain nothing from KMS (a simple
framebuffer KMS driver can be added the same way when a program needs
KMS on them).

`ControlDisplayGetGraphicsOutput` on such a display device gives the
card's minor and the connector id, so the display server can drive that
screen through KMS instead (next section).

## The display server as a KMS client

The display server keeps composing as it does (a back buffer per
screen); what changes is presenting on a screen backed by KMS. Done so
far (`Sys.DisplayKms`, under `Sys.Display`, so `display` and
`displaybench` do the same):

- Each display device is opened as before; one that names a graphics
  output (`ControlDisplayGetGraphicsOutput`) is then driven through its
  card, opened once per program for all of its outputs (`/dev/dri/cardN`;
  the program becomes master): a CRTC, the connector, the primary plane
  and the cursor plane, in the mode the display had, committed
  atomically.
- One dumb buffer per screen is its framebuffer, and a present is the
  damaged rectangles copied into it and named with `DIRTYFB`, which
  virtio-gpu copies to the host.
- The pointer is the cursor plane (legacy `CURSOR2` with the hotspot,
  carried out as immediate cursor commits); modes are atomic modesets.

Next:

- Each screen has **two dumb buffers** (framebuffers): the server copies
  the damaged rectangles into the back one, then commits it to the
  primary plane with `FB_DAMAGE_CLIPS` and a flip event (atomic,
  nonblocking), and goes on composing; the next present waits for the
  flip event first (the event arrives through the card's handle in the
  server's `CallWaitForHandles`). On virtio-gpu a flip with damage clips
  copies only those rectangles to the host. (One buffer and `DIRTYFB`
  is the simple path a driver without flips uses.)
- The pointer is the cursor plane: a 64x64 ARGB dumb buffer and
  `CRTC_X`/`CRTC_Y` (or legacy `CURSOR2`/`MOVECURSOR` for a hotspot).
- Modes are KMS modes (`MODE_ID` with `ALLOW_MODESET`).
- **Zero-copy scanout** (next step): a client that renders with the GPU
  (EGL on the display server's platform, Vulkan WSI) gives its window
  shared buffers instead of a shared section; a full-screen,
  unobscured, opaque window's buffer can be put on the primary plane (or
  an overlay plane) directly, its in-fence the client's rendering, and
  other windows' buffers are composed by the server (by the processor
  today; with the GPU once the server renders with EGL). The protocol's
  `RequestSetSurface` gains a buffer kind (section or shared graphics
  buffer with its format and modifier).

## The user-mode interface

### Ioctls as device control requests

A program's `ioctl(fd, request, argument)` reaches the kernel as one of
two system calls:

- `CallControlHandle(Handle, Code, Argument)` (37) for requests with no
  record (`_IOC_SIZE` 0: `DRM_IOCTL_SET_MASTER`, `DROP_MASTER`);
- `CallControlHandleWithData(Handle, Code, DataAddress, DataBytes,
  Direction)` (277), new: the kernel copies `DataBytes` (at most
  `MaximumControlDataBytes`, 16383 as `_IOC_SIZE` allows) in when
  `Direction` has `ControlDataIn`, sends the control request with the
  kernel copy as its buffer (`TIoRequest.Buffer`, `Length`), and copies
  it back out with `ControlDataOut`.

mlibc's `ioctl` (`terminal.cpp`, the default branch) decodes Linux's
request encoding (`_IOC_DIR`, `_IOC_SIZE`) for every request it does
not know itself and calls the second for any request with a size, the
first otherwise. So the `Code` the graphics node sees is Linux's ioctl
number, and `Graphics.Ioctls` dispatches on its number (bits 0-7) with
type `'d'` (bits 8-15), as `drm_ioctl` does: core ioctls 00h-3Fh and
A0h-D3h, the driver's range `DRM_COMMAND_BASE` (40h) to
`DRM_COMMAND_END` (9Fh), and this system's own at F0h-FFh. Each entry
has its handler, the size of its record and its flags
(`IoctlRender`: allowed on render nodes; `IoctlMaster`: needs the
master; `IoctlModeset`: needs a modesetting device). A record shorter
than the kernel's (an older program) is extended with zeros, a longer
one's tail is ignored (and zero on the way out), as Linux does.

Many DRM records carry addresses of arrays (the ids of
`MODE_GETRESOURCES`, the property lists of `MODE_ATOMIC`, the strings of
`VERSION`, a driver's command buffers). Drivers never touch user
memory themselves: a dispatch routine runs in the calling thread, and
`Io.Requester` gives it the caller's memory through the checked copies of
`Processes.UserAccess` (`CopyFromRequester`, `CopyToRequester`), and
the caller's handles (`OpenRequesterHandle` for a new device file,
`ReferenceRequesterDeviceFile` to look one up) - what PRIME and sync
files need.

### This system's ioctls

- `DRM_IOCTL_FPOS_GET_NODE` (F0h, read): the node's kind (primary,
  render), its minor, the device's bus (PCI or platform), PCI domain,
  bus, device, function, vendor, device, subsystem vendor and device,
  revision. libdrm's platform code builds `drmDevice` from it (Linux
  reads sysfs).

### Mapping and memory

See "Mapping into programs". Mappings are shared; the processor sees
GPU-written data when the driver's caching says so (the drivers choose
cached, write-combined or uncached per buffer: Linux's
`I915_MMAP_OFFSET_WC`/`WB`, amdgpu's `AMDGPU_GEM_CREATE_CPU_GTT_USWC`).

### The ABI in C

`shared/Abi.Graphics.inc` is the Pascal declaration of what programs use,
with Linux's names in this system's style: `DRM_IOCTL_MODE_ATOMIC` is
`DrmIoctlModeAtomic`, `struct drm_mode_atomic` is `TDrmModeAtomic` and
its `count_props` is `CountProps`. `scripts/make-c-headers.py` turns it
back into C with Linux's names (`<freepascalos/drm/drm.h>`), so the
generated header and Linux's `include/uapi/drm/drm.h` name the same
things; libdrm and Mesa keep compiling against their own copies of
Linux's headers (as they do on every system), and `make c-abi-layout-test`
checks ours against Linux's: the layout program the generator writes is
compiled once over the generated header and once over the build
machine's Linux headers (`/usr/include/drm`, when there), and both must
print what the Pascal program prints - sizes, every field's offset and
every ioctl number.

## Firmware

`Graphics.Firmware` loads GPU firmware (`i915/adlp_guc_70.bin`,
`i915/adlp_dmc.bin`, `amdgpu/dimgrey_cavefish_*.bin` for Navi 22's
siblings, `amdgpu/gc_12_0_1_*.bin` for gfx1201) from `/lib/firmware` as
linux-firmware lays it out, through `Io.Firmware` (which delivers files
once the volumes are mounted; a GPU driver brings the display up with
what it has and starts its engines when the firmware arrives). A request
names a list of candidates, newest first (`adlp_guc_70.bin`, then
`adlp_guc_69.0.3.bin`), and the driver is told which one arrived and
checks its header's version against what it needs; the kernel logs
the name and version. The size limit is per request (GPU firmware is up
to a few MiB).

## Power

`Graphics.Power` registers each device with `Io.PowerManagement`: on
suspend the framework stops the schedulers (no new jobs; waits for those
on the hardware), lets the emulation and the master's state be
remembered, calls the driver's `Suspend` (save what the hardware loses;
VRAM contents are evicted to system memory first on AMD); on resume the
driver's `Resume`, the KMS state committed again (a full modeset), the
schedulers started. Runtime power management (an idle GPU's engines off,
display off with DPMS) is the driver's, through `DPMS` and the scheduler
telling the driver when its queues are empty (`QueuesIdle`).

## Resets and hang recovery

`Graphics.Recovery`: a job that does not finish in time is a hang. The
scheduler stops (no new jobs on that ring), calls the driver's
`TimedOutJob(Job)`, which decides: an engine reset (i915's per-engine
reset, amdgpu's soft recovery or queue reset) or a full GPU reset. The
job that hung gets the error `ECANCELED` on its fence and its context
is marked *guilty* (later submissions on it fail with `ECANCELED`;
`AMDGPU_CTX_QUERY2` and i915's `I915_CONTEXT_PARAM_RECOVERABLE` report
it); innocent jobs that were on the hardware are run again; then the
scheduler starts again. A full reset also restores the KMS state.
Resets are logged (`[graphics] virtio_gpu: ring
0 reset, job 17 of context 3 guilty`) and counted per device.

## How drivers plug in

A driver fills a `TGraphicsDriverOperations` record (`Graphics.Types`)
and registers each device it finds (PCI probing stays the driver's:
`Io.Pci`, `ConnectPciInterrupt`, `GetPciDmaAttributes`):

| Operation | What |
|---|---|
| `OpenFile`, `CloseFile` | per-file state (contexts, VMs) |
| `CreateBuffer`, `DestroyBuffer` | the driver's side of a buffer object (dumb buffers, the core's own) |
| `MoveBuffer` | move a buffer between domains (the memory manager), returning a fence |
| `AllocateDeviceMemory`, `FreeDeviceMemory` | place a `BufferDeviceMemory` buffer in the device's own memory (VRAM) and give it back |
| `MapBuffer` | the pages or physical range a mapping gets, and its caching |
| `Ioctls` | the driver's ioctl table (`DRM_COMMAND_BASE` + n) |
| `GetParameter` | driver-specific `GET_CAP` answers |
| `RunJob`, `TimedOutJob`, `FreeJob` | the scheduler's callbacks per ring |
| `AtomicCheck`, `AtomicCommit` | KMS: check and carry out a state |
| `EnableVblank`, `DisableVblank` | KMS: the vblank interrupt |
| `DetectConnector`, `GetModes` | KMS: connector status and modes |
| `Suspend`, `Resume`, `Reset` | power and recovery |

The framework's units are what Linux's `drm_*` helpers are for a driver:
GEM objects, TTM's placement and eviction, `drm_sched`, `drm_syncobj`,
`dma_resv`, `drm_gpuvm`, the atomic helpers, vblank handling, PRIME,
firmware requests. Translating a Linux driver means keeping its own
files' logic (register programming, the command streamer, the display
engine) and replacing the calls into Linux's helpers with these units
(a call into a GPL-2.0-only Linux file, like `dma-fence.c`, is replaced
by its counterpart here, never translated).

### Order of work for the Intel and AMD drivers

Both drivers start with display, because a screen they light is the
first proof that the probe, the MMIO and the interrupts work, and it
gives the user a desktop at native resolution:

1. Probe and MMIO: PCI ids, BARs, the interrupt (MSI), reading the
   hardware's identity; firmware requests (DMC for Intel display;
   PSP/SMU/DMCUB for AMD).
2. KMS on the boot framebuffer's pipe: take over the firmware's mode
   (read the pipe, plane and port state), register CRTCs, primary and
   cursor planes and connectors; flips on the primary plane; vblank
   interrupts; the display server on it. (Intel: `intel_display` parts of
   i915/xe: pipes, planes, DDI ports, DMC, PSR off. AMD: DC with DCN 3.0.2
   for Navi 22, DCN 3.2/3.2.1 for Navi 3x and DCN 4.0.1 for Navi 48,
   through DMUB.)
3. Modesetting: all modes, hotplug, several monitors, DisplayPort link
   training, HDMI.
4. Memory: GTT (the GGTT on Intel; GART and VRAM on AMD, the TTM-like
   manager's domains with eviction), buffer objects and mmap, the
   driver's create/mmap ioctls (`I915_GEM_CREATE_EXT`, `I915_GEM_MMAP_OFFSET`;
   `AMDGPU_GEM_CREATE`, `AMDGPU_GEM_MMAP`), PPGTT/GPUVM address spaces.
5. Engines: firmware loading (GuC/HuC on Intel: GuC submission is the
   way on Gen12; on AMD the PSP loads the RLC, MEC, PFP, ME, SDMA
   firmware, then MES on RDNA4), rings, the scheduler's `RunJob`,
   fences from interrupts, context creation and the execbuffer/CS
   ioctls (`I915_GEM_EXECBUFFER2` or xe's `EXEC`; `AMDGPU_CS`), sync
   objects in submissions.
6. Mesa: iris and ANV (or their xe variants) on Intel, radeonsi and RADV
   on AMD, built in the mesa port with libdrm; `gltest`, `glgears`,
   `vkcube` accelerated; the display server rendering with GPU buffers
   and scanning them out.
7. Resets, power management (RC6/runtime suspend on Intel; BACO and
   GFXOFF on AMD), suspend to RAM.

## The AMD driver (amdgpu)

The driver for AMD's Radeon RX 6700 XT (Navi 22, "navy_flounder": GC
10.3.2 = gfx1031, DCN 3.0.2; PCI 1002:73DF and its siblings 73C0, 73C1,
73C3, 73DA-73DE), the RDNA3 family (Navi 31: GC 11.0.0 = gfx1100, PCI
1002:7440-745F; Navi 32: GC 11.0.3 = gfx1101, 7460-747F; Navi 33: GC
11.0.2 = gfx1102, 7480-749F, which the RX 7600 and the RX 7700S laptop
GPU, 1002:7480, are) and RX 9070 XT (Navi 48: GC 12.0.1 = gfx1201, DCN
4.0.1; PCI 1002:7550 and its siblings 7551, 7590). Linux takes Navi 3x
and 4x by class and IP discovery (`amdgpu_drv.c` has no ids for them);
the driver's ranges are those AMD gave the chips, and IP discovery
decides (`AmdGpu.ChipFamilies`). RDNA3's integrated GPUs (Phoenix: GC
11.0.1, 11.0.4) are not driven: their PCI ids are outside the ranges,
and the probe logs `AMD display device 1002:XXXX ... is not a discrete
Navi 2x, 3x or 4x ...; left alone` for them (and for any other AMD
display device); a GC 11.0.1/11.0.4 that came in anyway is refused by
name at identification. It is a translation
into Pascal, in this kernel's style, of the MIT-licensed parts of
Linux's `drivers/gpu/drm/amd` (amdgpu, the display code DC, swsmu),
with the calls into Linux's DRM helpers replaced by the framework's
units. Every translated unit names the Linux files it comes from and
carries AMD's MIT notice below our GPL header. The reference is Linux
7.3 (downloaded into `~/Downloads/sources/linux`, never committed).

### Structure: a common core and IP blocks per version

An AMD GPU is a set of **IP blocks**, each with its own version: GC
(graphics and compute), SDMA (copy engines), MMHUB and GFXHUB (the
memory hubs: GPU virtual memory), OSSSYS (the interrupt handler, IH),
MP0 (the security processor, PSP), MP1 (the system management unit,
SMU), NBIO/NBIF (the bus interface), HDP (the host data path), DCN
(display, run through the DMCUB microcontroller), VCN (video), UMC
(memory controllers). Linux has one file per IP version
(`gmc_v10_0.c`, `psp_v14_0.c`...) behind tables of functions; so does
this driver, with records of routines instead. Its units, in
`kernel/drivers/graphics/amd`:

| Unit | What | Linux source |
|---|---|---|
| `AmdGpu.Probe` | PCI ids, BARs, options, the worker thread, registration with the framework | `amdgpu_drv.c`, `amdgpu_device.c` |
| `AmdGpu.ChipFamilies` (pure) | the families (Navi 2x, 3x, 4x): PCI id ranges, the generation a GC version picks, the chips' names, RDNA3's integrated GPUs refused | `amdgpu_drv.c`, `amdgpu_discovery.c` |
| `AmdGpu.Device` | the device record: BARs, IP versions and register bases, chip facts | `amdgpu.h` |
| `AmdGpu.Identify` | stage 1: the video BIOS, discovery, the generation, VRAM's place, whether the firmware ran ASIC init, where the console is, the pipes the GOP lit | `amdgpu_discovery.c`, `amdgpu_device.c` (`amdgpu_device_need_post`) |
| `AmdGpu.Registers` | MMIO reads and writes by IP block, the indirect index/data pairs (`MM_INDEX`, SMN through NBIO's `PCIE_INDEX2`), timed register waits | `amdgpu_device.c` (`amdgpu_device_rreg`...), `soc15_common.h` |
| `AmdGpu.Reg.*` | register offsets and fields, generated from Linux's `asic_reg` headers by `scripts/amd-registers.py` (only those used) | `include/asic_reg/*` |
| `AmdGpu.Discovery` (pure), `AmdGpu.DiscoveryRead` | the IP discovery binary: tables, dies, IP entries, base addresses, harvest bits, the GC information table | `amdgpu_discovery.c`, `include/discovery.h` |
| `AmdGpu.VideoBios`, `AmdGpu.AtomTables` (pure) | the video BIOS from the ACPI VFCT table or the expansion ROM; its ATOM ROM header and data tables (firmware information, VRAM information, display objects) | `amdgpu_bios.c`, `amdgpu_atomfirmware.c`, `include/atomfirmware.h` |
| `AmdGpu.FirmwareFiles` (pure), `AmdGpu.FirmwareNames` (pure), `AmdGpu.FirmwareLoad` | firmware headers (the common header, PSP's, the GFX and SDMA ones, the TOC), the files each chip needs (Navi 22 by code name, the later chips by IP version: `psp_13_0_7_sos.bin`, `gc_11_0_2_mes_2.bin`...), reading them | `amdgpu_ucode.c`, `amdgpu_ucode.h`, `amdgpu_mes.c`, `psp_gfx_if.h` |
| `AmdGpu.Common` | stage 2, the bus interface: doorbell aperture, HDP flush remapped; NBIO 3.3 (Navi 22, Linux's `nbio_v2_3`), NBIO 4.3 (Navi 3x), NBIF 6.3.1 (Navi 48); later the interrupt control | `nbio_v2_3.c`, `nbio_v4_3.c`, `nbif_v6_3_1.c`, `nv.c`, `soc21.c`, `soc24.c` |
| `AmdGpu.VramLocation` (pure) | where VRAM is for the GPU: the MMHUB's registers per version (2.0, 3.0.0, 3.0.2, 4.1.0) and the arithmetic from their values | `gmc_v11_0.c`, `mmhub_v3_0.c`, `mmhub_v3_0_2.c`, `amdgpu_gmc.c` |
| `AmdGpu.Gmc*`, `AmdGpu.GfxHub*`, `AmdGpu.MmHub*` | the memory controller: the VRAM, AGP and GART apertures, VMID 0 (the kernel's GART) and VMIDs 1-15 (programs), TLB invalidation, faults | `gmc_v10_0.c`, `gfxhub_v2_1.c`, `mmhub_v2_0.c`; `gmc_v11_0.c`, `gfxhub_v3_0.c`, `mmhub_v3_0.c`, `mmhub_v3_0_2.c`; `gmc_v12_0.c`, `gfxhub_v12_0.c`, `mmhub_v4_1_0.c`; `amdgpu_gmc.c` |
| `AmdGpu.PageTables` (pure) | page directory and page table entries of GMC 10 (also GMC 11's layout) and 12, the levels, fragments | `amdgpu_vm_pt.c`, `gmc_v10_0.c`, `gmc_v11_0.c` and `gmc_v12_0.c` (`get_vm_pde`, `get_vm_pte`) |
| `AmdGpu.Vram`, `AmdGpu.Gart` | VRAM and the GART as the framework's memory domains; the reserved areas (the firmware's framebuffer, the discovery table, the PSP's TMR) | `amdgpu_vram_mgr.c`, `amdgpu_gart.c`, `amdgpu_gtt_mgr.c` |
| `AmdGpu.InterruptRing` (pure), `AmdGpu.Ih*` | the IH ring: read and write pointers, wrap and overflow, the 32-byte entries (client, source, ring, VMID, PASID); OSSSYS 5.2 (Navi 22), 6.0 (Navi 3x) and 7.0 (Navi 48); MSI-X | `navi10_ih.c`, `ih_v6_0.c`, `ih_v7_0.c`, `amdgpu_ih.c`, `amdgpu_irq.c` |
| `AmdGpu.Psp` | the PSP: the bootloader steps (KDB, SPL, system driver, SOS; on PSP 13 and 14 the SoC, interface, debug, RAS, SPDM or key manager drivers), its ring, the trusted memory region, loading every other firmware through it; PSP 11, 13 (13.0.0, 13.0.7, 13.0.10) and 14 | `amdgpu_psp.c`, `psp_v11_0.c`, `psp_v13_0.c`, `psp_v14_0.c`, `psp_gfx_if.h` |
| `AmdGpu.Smu*` | the SMU's message mailbox, its driver table, the features turned on, clock limits | `amdgpu_smu.c`, `smu_v11_0.c`, `sienna_cichlid_ppt.c`; `smu_v13_0.c`, `smu_v13_0_0_ppt.c`, `smu_v13_0_7_ppt.c`; `smu_v14_0.c`, `smu_v14_0_2_ppt.c` |
| `AmdGpu.DisplayRegisters` (pure) | the OTG and HUBP registers of each DCN (3.0.2, 3.2.0, 3.2.1, 4.0.1) in one record, so reading and flipping the pipes is the same code for every chip | `display/dc/hubp/dcn20/dcn20_hubp.c`, `display/dc/optc` |
| `AmdGpu.Kms`, `AmdGpu.Dmub*`, `AmdGpu.Dcn*` | display: the GOP's pipes as KMS (`AmdGpu.Kms`); later the DMCUB firmware, link encoders, AUX, DP link training, HDMI, OTG/HUBP/DPP/MPC, the CRTCs, planes, cursor, vblank; DCN 3.0.2, 3.2.0, 3.2.1 and 4.0.1 | `display/dmub`, `display/dc/{core,dcn30,dcn302,dcn32,dcn321,dcn401,link,...}`, `display/amdgpu_dm` |
| `AmdGpu.Gfx10`, `AmdGpu.Gfx11`, `AmdGpu.Gfx12`, `AmdGpu.Mes11`, `AmdGpu.Mes12`, `AmdGpu.Sdma52`, `AmdGpu.Sdma60`, `AmdGpu.Sdma70` | the engines: CP rings (KIQ on GC 10.3, MES on GC 11 and 12), doorbells, SDMA rings, fences by interrupt | `gfx_v10_0.c`, `gfx_v11_0.c`, `gfx_v12_0.c`, `mes_v11_0.c`, `mes_v12_0.c`, `sdma_v5_2.c`, `sdma_v6_0.c`, `sdma_v7_0.c`, `amdgpu_ring.c`, `amdgpu_fence.c` |
| `AmdGpu.Vm` | per-process GPU address spaces on `Graphics.AddressSpaces`: page tables in VRAM, VMIDs | `amdgpu_vm.c`, `amdgpu_ids.c` |
| `AmdGpu.Ioctls*` | the amdgpu uAPI | `amdgpu_kms.c`, `amdgpu_gem.c`, `amdgpu_ctx.c`, `amdgpu_cs.c`, `amdgpu_bo_list.c` |

`shared/Abi.GraphicsAmd.inc` holds Linux's `amdgpu_drm.h` in Pascal,
generated back into `<freepascalos/drm/amdgpu_drm.h>` and laid out
against Linux's header by `make c-abi-layout-test`.

### Chip facts come from IP discovery

Both chips carry the **IP discovery binary** in VRAM, 64 KiB below the
top (`RCC_CONFIG_MEMSIZE` gives VRAM's size in MiB), read through the
`MM_INDEX`/`MM_INDEX_HI`/`MM_DATA` window, which works before anything
else is set up and does not depend on the VRAM BAR's size. It lists,
per die, every IP block with its hardware id, instance, version
(major.minor.revision, variant, sub-revision), harvest bits and the
base addresses of its register segments; its GC table gives the shader
engines, arrays, render backends, wave size, LDS size and caches that
the INFO ioctl reports to Mesa. Only the PCI ids are known in advance
("a Navi 2x, 3x or 4x"); the IP versions pick the routines, a version
without routines is refused with a log line naming it, and every
register access is `base[IP][instance][segment] + offset`, as Linux's
`SOC15_REG_OFFSET`. `AmdGpu.Discovery` checks the signatures and the
byte-sum checksums of the binary and each table and bounds every
offset, so a damaged table is refused, never followed.

The IP versions the routines are written for (what the user's boards
log is what counts; the table is what Linux's code expects):

| IP | Navi 22 (RX 6700 XT) | Navi 31 (RX 7900) | Navi 32 (RX 7800) | Navi 33 (RX 7600, RX 7700S) | Navi 48 (RX 9070 XT) |
|---|---|---|---|---|---|
| GC | 10.3.2 (gfx1031) | 11.0.0 (gfx1100) | 11.0.3 (gfx1101) | 11.0.2 (gfx1102) | 12.0.1 (gfx1201) |
| SDMA | 5.2.2 | 6.0.0 | 6.0.3 | 6.0.2 | 7.0.1 |
| MMHUB / GFXHUB | 2.1.x / in GC 10.3 | 3.0.0 / 3.0 | 3.0.x / 3.0.3 | 3.0.2 / 3.0 | 4.1.0 / in GC 12.0 |
| OSSSYS (IH) | 5.2.x | 6.0.x | 6.0.x | 6.0.x | 7.0.0 |
| NBIO | 3.3.x (Linux's `nbio_v2_3`) | 4.3.x | 4.3.x | 4.3.x | NBIF 6.3.1 |
| MP0 (PSP) | 11.0.12 | 13.0.0 | 13.0.10 | 13.0.7 | 14.0.3 |
| MP1 (SMU) | 11.0.12 (sienna_cichlid) | 13.0.0 (smu_v13_0_0) | 13.0.10 (smu_v13_0_0) | 13.0.7 (smu_v13_0_7) | 14.0.3 (smu_v14_0_2) |
| DCN | 3.0.2 | 3.2.0 (dcn32) | 3.2.0 (dcn32) | 3.2.1 (dcn321) | 4.0.1 |
| HDP | 5.0.x | 6.0.0 | 6.0.0 | 6.0.0 | 7.0.0 |
| VCN | 3.0.x | 4.0.0 | 4.0.0 | 4.0.4 | 5.0.0 |

On Navi 3x what differs between the chips is chosen by IP version, as
Linux does: MMHUB 3.0.2 (Navi 33, `mmhub_v3_0_2.c`) has the VRAM
location registers at other offsets than MMHUB 3.0.0 (`mmhub_v3_0.c`);
DCN 3.2.1 is Navi 33's (`resource_parse_asic_id`), 3.2.0 the others'
(the pipe registers are at the same places, four pipes); the PSP's
order of the SMU firmware and the TMR depends on MP0 (13.0.0 and 13.0.7
load the SMU firmware before the TMR's setup, 13.0.10 after it); the
firmware files are named by IP version. NBIO 4.3 and HDP 6.0 are the
same for all three; HDP 6.0, like 7.0, has no read cache to invalidate.

### The video BIOS

`AmdGpu.VideoBios` takes the video BIOS from ACPI's **VFCT** table (the
image the firmware ran, matched by PCI bus, device, function, vendor
and device id) and else from the PCI expansion ROM
(`Io.PciExpansionRom`), checks the 55h AAh signature, the PCI data
structure and the "ATOM" string; `AmdGpu.AtomTables` reads its ROM
header and master data table: the firmware information (the firmware
revision, the default clocks, the capabilities), the VRAM information
(type, width), and the display object table for the display (the
board's connectors and encoders). These chips need no ATOM interpreter:
the GOP has posted the card. The driver reads the memory size register (zero:
not posted, nothing more is done) and logs, as Linux's
`amdgpu_device_need_post` decides it, whether the firmware ran the video
BIOS's ASIC init (bit 9 of `BIOS_SCRATCH_7`, the scratch registers
being where the firmware information table's
`bios_scratch_reg_startaddr` says): a laptop's firmware may leave a
discrete GPU that drives no display unposted, which Linux would post
with the ATOM interpreter this driver does not have.

### Memory: VRAM, the GART, GPU addresses

The GPU's **memory controller address space** (MC) holds VRAM at the
MMHUB's `FB_LOCATION_BASE` (as the VBIOS set it), the **AGP aperture**
and the **GART** (a range the driver picks, 512 MiB, backed by a
one-level page table in VRAM: VMID 0, the kernel's context). The PSP,
the IH, the rings and the display read memory by MC address.
`AmdGpu.Vram` is the framework's VRAM domain (`Graphics.MemoryManager`,
a range allocator over VRAM): the processor sees the VRAM BAR (all of
VRAM where the firmware sized a resizable BAR so, else 256 MiB; the
driver does not resize the BAR, which would mean moving the bridges'
windows), and areas are reserved before anything is allocated: the
firmware's framebuffer (until KMS replaces it), the discovery table
and the top of VRAM the firmware keeps (`fw_reserve`, the PSP's TMR).
`AmdGpu.Gart` is the GTT domain: system pages bound into the GART's page
table. Programs' buffers live in an address space per file
(`AmdGpu.Vm`, VMIDs 1-15, four-level page tables in VRAM: GMC 10 and 12
both use 48-bit virtual addresses with 4 KiB pages, fragments up to 2
MiB, and PDEs acting as PTEs for 2 MiB pages).

The framework gains what AMD needs, kept general (the Intel driver uses
the same): buffers placed in VRAM mapped into programs as a physical
range of the BAR, `Graphics.AddressSpaces` for GPU VMs, and
`Graphics.Reservations` for implicit synchronization.

### Interrupts

One MSI-X vector (MSI where there is no MSI-X): the IH writes 32-byte
entries into a ring in system memory and raises the vector; the handler
reads the write pointer (from the write-back word the IH updates,
checking its overflow bit) and queues a deferred call that walks the
entries and dispatches by client and source id: DCN vblank and page
flip (OTG), the CP's end-of-pipe fences, SDMA traps, VM faults (logged
with the address and the client), the SMU's and the PSP's. A source
stays disabled until its handler is set; an overflow of the ring is
logged and recovered by moving the read pointer past the overwritten
entries, as Linux does.

### Firmware: the PSP loads it

All engines' firmware goes through the **PSP** (Linux's
`AMDGPU_FW_LOAD_PSP`): the driver reads the files with `Io.Firmware`
(`/lib/firmware/amdgpu`, which `scripts/gpu-firmware.list` installs),
checks each file's header (`AmdGpu.FirmwareFiles`), then:

1. if the PSP's secure OS (SOS) is not running yet (`C2PMSG_81` zero),
   gives the bootloader its parts in turn (PSP 11: KDB, SPL, system
   driver, SOS; PSP 13: KDB, SPL, system, SoC, interface, debug, RAS and
   SPDM drivers, SOS - `psp_13_0_0_sos.bin` and `psp_13_0_7_sos.bin`
   have an SPL and no drivers, `psp_13_0_10_sos.bin` the drivers and no
   SPL; as Linux's `psp_v13_0` does, the SPL command is given the KDB's
   bytes; PSP 14: KDB, SPL, system, SoC, interface, debug and RAS
   drivers, key manager, SOS - all inside `psp_14_0_3_sos.bin`), each
   copied into a 1 MiB buffer in VRAM, with a timeout on every
   handshake;
2. creates the PSP's **ring** (commands in VRAM) and sets up the
   **trusted memory region** (TMR) the SOS asks for, at the top of VRAM;
3. loads each firmware with `GFX_CMD_ID_LOAD_IP_FW`: first the SMU's
   (`navy_flounder_smc.bin`, `smu_13_0_7.bin`, `smu_14_0_3.bin`), then
   the RLC's, the CP's (Navi 22: CE, PFP, ME, MEC, MEC2; Navi 3x: PFP,
   ME, MEC, MES (`gc_11_0_X_mes_2.bin`), MES1, IMU; Navi 48: PFP, ME,
   MEC, MES, MES1, IMU), SDMA's, the DMCUB's and VCN's; then RLC
   autoload where the chip wants it (GC 11 and 12 start the RLC through
   the IMU);
4. no trusted applications: HDCP and secure display are not done.

The SMU (`AmdGpu.Smu*`) then answers its mailbox: the driver checks the
firmware's interface version against the table layout it was written
for, gives it the driver table's MC address, turns on the features
Linux turns on (DPM for gfx, SoC, memory and the display's clocks;
GFXOFF stays off at first), and reads the clock ranges for the INFO
ioctl. If anything in steps 1-4 fails, the driver stops before it
touches the display or the engines: the GOP's framebuffer keeps working.

### Display: DC through DMCUB

Display is Linux's DC, translated in its minimal path: the DC core
(`dc.c`, `dc_resource.c`, `dc_stream.c`, the link layer for DP and
HDMI), the DCN 3.0/3.0.2 and 4.0.1 resources and hardware sequencers
(OTG/OPTC, HUBP, DPP, MPC, OPP, DIO link encoders, DCCG, the clock
manager), DMUB's service (the DMCUB does the PHY programming, the AUX
transactions and the panel sequencing on these generations), and the
`amdgpu_dm` glue rewritten for the framework's KMS (`AmdGpu.Kms*`:
`AtomicCheck` builds DC's streams and planes and validates the
bandwidth with DC's `dc_validate_global_state`; `AtomicCommit` is
`dc_commit_streams` and `dc_update_planes_and_stream`; a flip writes the
HUBP's surface address with flip on vsync; vblank and flip-done come
from the OTG's interrupts through the IH). The CRTCs are the OTGs (five on
Navi 22's DCN 3.0.2, four on DCN 3.2 and 4.0.1) with a primary plane each (linear and the display's tiled
layouts) and a cursor plane (the hardware has 256x256, 64x64 is
reported), the connectors and encoders come from the VBIOS's display
object table (DP and HDMI; DSC, MST, PSR, FreeSync and HDR later), the
EDIDs over DDC through DMCUB, DP link training by DC's link layer.

**A GPU that drives no display.** On many laptops the discrete GPU has
no outputs of its own (or none connected): the integrated GPU shows the
frames and the firmware's framebuffer (the console) is the integrated
GPU's. The first stage says where the console is (`the firmware's
framebuffer (the console) at 0x... is not in this GPU's VRAM: another
GPU shows the console`) and how many pipes the firmware lit; with none,
the display stage registers no KMS device, says so (`this GPU drives no
display ...; display left alone, going on`) and is not counted as
failed: the GPU's other stages go on, and the console stays where it is.
A display block that is harvested or powered down (registers reading
all ones) counts as having no lit pipe.

**Taking over the GOP's framebuffer**: at start the driver reads the
pipe the GOP lit (the OTG's timing, the HUBP's surface address, pitch
and format) and describes it as the initial KMS state, with the GOP's
framebuffer as a reserved VRAM buffer; a first commit that keeps the
mode only changes the surface address (no blanking), so the console and
the display server take over without a flash. The full modeset path is
taken only for a new mode or a new monitor.

### Graphics and copy engines, and the uAPI

GC 10.3 runs its gfx and compute rings straight from the CP, the KIQ
(kernel interface queue) mapping the compute queues; GC 12 maps every
queue through **MES** (Linux uses MES on all GC 11 and 12 chips): the
driver starts MES (the scheduler pipe and the KIQ pipe), adds the
kernel's gfx, compute and SDMA queues as MES queues, and rings
doorbells. Each ring has a scheduler (`Graphics.Scheduler`) whose
`RunJob` writes the IBs and an end-of-pipe fence (`RELEASE_MEM` with an
interrupt); fences signal from the IH's handler. Hang recovery: the
scheduler's timeout calls `TimedOutJob`, which tries a soft recovery
(killing the waves of the hung VMID), then a queue reset (MES's
`RESET_QUEUE` on GC 12, the CP's pipe reset on GC 10.3), then a full GPU
reset (mode 1 through the PSP), marking the context guilty.

The amdgpu uAPI (`AmdGpu.Ioctls*`) is what libdrm_amdgpu, radeonsi and
RADV use: `GEM_CREATE` (VRAM, GTT, with Linux's flags), `GEM_MMAP`,
`GEM_METADATA`, `GEM_WAIT_IDLE`, `GEM_OP`, `GEM_VA` (map, unmap,
replace, clear in the file's VM), `CTX` (allocate, free, query state,
priorities, stable power state), `BO_LIST`, `CS` (chunks: IBs, fences,
dependencies, sync objects in and out with timeline points, buffer
handles), `WAIT_CS`, `WAIT_FENCES`, `FENCE_TO_HANDLE`, `VM`
(reserve/unreserve a VMID), `SCHED`, and `INFO` with the queries Mesa
asks at start (`ACCEL_WORKING`, `DEV_INFO` filled from the IP
discovery's GC table and the SMU's clocks, `HW_IP_INFO`, `HW_IP_COUNT`,
`FW_VERSION`, `MEMORY`, `VRAM_GTT`, `VRAM_USAGE`, `GTT_USAGE`,
`READ_MMR_REG` for the registers Linux allows, `VIDEO_CAPS`, `SENSOR`,
`TIMESTAMP`, `NUM_HANDLES`). `GEM_USERPTR` and the user queues
(`USERQ`) are later steps.

### Order of bring-up and options

The driver runs on a thread of its own, so the boot never waits for
it; the firmware's framebuffer stays the console until KMS is
registered:

0. identify: the PCI ids, `GraphicsDriverMayStart('amdgpu', ...)`, the
   BARs as the firmware assigned them, the path from the root port, the
   platform's power control, where the console is: configuration space
   and ACPI only (docs/architecture/amd-laptop-graphics.md);
1. probe: the video BIOS, IP discovery, the IP versions checked, posted
   or not (registers at BAR 5, doorbells at BAR 2, VRAM at BAR 0);
2. common: bus mastering, NBIO (the doorbell aperture, the HDP's
   remapping);
3. the IH ring and MSI-X;
4. PSP: bootloader steps, ring, TMR, the SMU's firmware, then the rest;
5. SMU: version, driver table, features;
6. GMC: the GART's table in VRAM, VMID 0, the hubs, TLB flushes; the
   memory domains (VRAM, GTT);
7. display: DMCUB, DC, KMS; the device registered with the framework
   and the display emulation started (the console moves to KMS);
8. engines: gfx, compute, SDMA (MES on GC 12), fences; the render node
   and the uAPI.

Kernel options, besides `gpu.disable=amdgpu` and `gpu.only=amdgpu`:
`amdgpu.stage=N` (stop after step N, logging the state; default 0: no
register of an AMD GPU is read on a boot that did not ask, since stage
1 on the Framework Laptop 16's RX 7700S turned the machine off),
`amdgpu.rombar=on` (the ROM BAR read even on a GPU without the console),
`amdgpu.display=off` (no DCN takeover: the GOP's framebuffer stays),
`amdgpu.gfx=off` (no engines, no render node), `amdgpu.verbose` (the
bring-up's register writes logged), `amdgpu.dumpdiscovery` (the
discovery binary in hex in the log). Before every step the driver logs
what it is about to do and calls `FlushBootLogFile`, so the boot log
on the stick ends where a hang happened. Every wait on the hardware
has a timeout and a log line naming the register and the value seen.
A failed step leaves the GPU as the firmware left it where it can: the
display is touched only in step 7, and a failure there before the
first commit leaves the GOP's pipe alone.

### Tests

- **Host** (`make amdgpu-logic-test`, in `make test`): IP discovery
  parsing (binaries the test builds in the real layout: v1 and v2
  headers, 32- and 64-bit base addresses, damaged checksums, offsets out
  of range), ATOM parsing (a synthetic ROM with the 55h AAh header, the
  PCI data structure, the ROM header, the master data table, firmware
  information, the BIOS scratch registers' place), the VFCT's images,
  firmware headers (the common header, PSP's multi-binary header, the
  TOC), the chip families (the PCI id ranges, the generation each GC
  version picks, Phoenix's GC 11.0.1/11.0.4 refused), Navi 31, 32 and
  33 discovery binaries classified as stage 1 does (generation, chip,
  MMHUB and DCN registers, firmware names), the firmware names of every
  chip (Navi 48's checked against the names the driver used before),
  the MMHUB registers per version and VRAM's place from their values
  (MMHUB 3.0's 16 MiB units, the top from VRAM's size), the DCN
  registers per version, page table entries against values computed
  with Linux's macros (GMC 11 in GMC 10's layout), the IH ring's and
  the rings' pointer arithmetic (wrap, overflow), and the display's
  timing math. linux-firmware's own files are parsed when they are in
  `~/Downloads/sources/linux-firmware` (`make gpu-firmware` fetches
  them) or the folder given as the test program's argument: the Navi 22
  and Navi 48 secure OS files and, for Navi 31, 32 and 33, every file
  `AmdGpu.FirmwareNames` names (36: the common header of each, the
  secure OS files' parts); files that are not there are skipped with a
  line saying how many. When the user's hardware reports bring the real
  VBIOS and discovery binaries, they become test samples too
  (`tools/AmdGpuLogicTest/samples/*-discovery.bin`).
- **In QEMU**: nothing of the driver runs (QEMU emulates no AMD GPU);
  `scripts/test-virtio-gpu.py` checks the framework's changes.
- **On the hardware**: the checklist below.

### Trying the AMD driver on the real cards

On each machine (the Navi 22 and Navi 48 desktops, the RX 7700S
laptop):

1. `make gpu-firmware` (once; it fetches the Navi 3x files too), `make
   usb-image`, write `build/amd64/usb.img` to the stick (README), Secure
   Boot off.
2. Boot "Write a hardware report" once: the report folder
   (`FreePascalOS/reports/report-DATE-TIME`) gets, besides what it had,
   `amdgpu-discovery-BUS-DEV.FN.bin` (the IP discovery binary, read
   through `MM_INDEX`/`MM_DATA` only) and `amdgpu-registers-BUS-DEV.FN.txt`
   (the registers the driver reads first: memory size, the PSP's
   mailboxes, VRAM's place, the display pipes the GOP lit; also in
   report.txt's "AMD GPUs" section), next to the VFCT's video BIOS
   it already saved (`hwreport --no-amdgpu` leaves the GPU alone). Send
   the folder.
3. Boot "AMD graphics: probe only" (`gpu.only=amdgpu amdgpu.stage=1
   amdgpu.dumpdiscovery`): the screen stays the GOP's; the log
   (`/var/log/boot-latest.log` on the stick, or `netlog`) has lines
   tagged `amdgpu 0000:BB:DD.F`: the PCI ids and BARs, the video BIOS
   (where it came from, its part number, version, boot clocks, the VRAM
   the firmware keeps), every IP block with its version and register
   bases, the GC table, VRAM's size and place, the generation, each
   display pipe (on or off, size, totals, pitch, format, the address it
   scans out), and the discovery binary in hex. Send the log.

   On the RX 7700S laptop the lines to look for are: `AMD GPU
   1002:7480 revision .. (by its PCI id Navi 3x (RDNA3))` and `PCI power
   state D0`; `GC 11.0.2, DCN 3.2.1, PSP 13.0.7, SMU 13.0.7, NBIO 4.3.x,
   MMHUB 3.0.2, OSSSYS 6.0.x, HDP 6.0.0, SDMA 6.0.2, VCN 4.0.4: Navi 3x
   (RDNA3), Navi 33`; `VRAM at MC 0x... - 0x...`; `ASIC init done by the
   firmware` (or `NOT done`: then the card is unposted and the later
   stages are expected to fail); `the firmware's framebuffer (the
   console) at 0x... is not in this GPU's VRAM` (the integrated GPU
   shows the console) and `DCN 3.2.1: 4 pipes, 0 lit by the firmware`.
   The integrated Phoenix GPU next to it (1002:15bf) is probed too
   (`RDNA3 integrated (Phoenix)`, DCN 3.1.4). Stage 0's lines say first
   whether the discrete GPU and its bridges are in D0 with the link up
   and what ACPI offers (docs/architecture/amd-laptop-graphics.md).
4. Then the later stages one by one (`amdgpu.stage=4`, `5`, `6`, `7`,
   editing `menu.txt` or the menu's AMD lines), each with the lines it
   logs: PSP (`PSP 13.0.7: the driver sets the TMR up, the SMU firmware
   goes before the TMR's setup` on Navi 33, `amdgpu/psp_13_0_7_sos.bin:
   header v2.0 ...`, the bootloader's parts or `the secure OS already
   runs`, `kernel-mode ring created`, `TMR of ... KiB at MC ...`,
   `loaded the SMU firmware`), SMU (`interface version ...,
   features ...`), memory (`GART at ..., VRAM ... MiB, ... MiB
   visible`), display (`DMCUB running`, each connector with its EDID and
   modes, `taking over the firmware's pipe ...`). On a hang the log file
   still ends at the step that hung: power off, boot the normal choice,
   bring the log.
5. With the display stage (the menu's "AMD graphics: every stage
   written", `amdgpu.stage=8`): the log
   says `KMS: pipe N is CRTC M, WxH at R Hz` and `/dev/dri/cardN`; on a
   laptop whose discrete GPU drives no display it says instead `KMS: no
   pipe the firmware lit scans out of this GPU's VRAM ...` and `stage 7
   (display): this GPU drives no display ...; display left alone, going
   on`, the console staying on the integrated GPU;
   as root, `kmstest` lists the objects, `kmstest -s CONNECTOR:WxH`
   shows colour bars (flipped into VRAM) and the console comes back when
   it ends; `graphicstest` and `drmtest` pass their KMS checks. Later
   (stage 8): the desktop through KMS; with Mesa built, `gltest` and
   `vulkaninfo` naming the GPU, then `glgears` and `vkcube`.

### State of the work

Done (built, host-tested where pure; not yet run on the cards):

- the design above; `scripts/amd-registers.py` and the register lists
  (NBIO 3.3, NBIO 4.3, NBIF 6.3.1, MP 11.0, 13.0.2 and 14.0.2, MMHUB
  2.0, 3.0.0, 3.0.2 and 4.1.0, HDP 5.0, DCN 3.0.2, 3.2.0, 3.2.1 and
  4.1.0);
- Navi 3x (RDNA3: Navi 31, 32, 33) at the level of Navi 2x and 4x in
  every stage below: the PCI ranges, the generation from GC 11.0.0,
  11.0.2 and 11.0.3, MMHUB 3.0.0/3.0.2's VRAM location, DCN 3.2.0/3.2.1's
  pipes, NBIO 4.3, PSP 13 (13.0.0, 13.0.7, 13.0.10) with its bootloader
  parts and the files named by IP version; a GPU that drives no display
  (a laptop's) is said and not counted as a failed stage;
- the pure units with `make amdgpu-logic-test`: IP discovery and the
  chip families, ATOM tables and the VFCT, firmware names, headers and
  the PSP's secure OS packages (checked against linux-firmware's own
  Navi 22, Navi 3x and Navi 48 files), VRAM's place, the display
  registers, page table entries of GMC 10 (and 11) and 12, the IH
  ring's and command rings' arithmetic, register fields;
- stage 0 (identify) and the laptop safety around it
  (docs/architecture/amd-laptop-graphics.md); stage 1 (probe): the
  video BIOS, IP discovery, versions and generation, VRAM's size and
  place, whether the firmware ran ASIC init, where the console is, the
  GOP's pipes - read only; the hardware report's AMD items
  (`AmdGpu.Report`, `hwreport`'s "AMD GPUs");
- stage 2 (common): bus mastering, the HDP flush registers remapped,
  the doorbell aperture; HDP flush and invalidate (HDP 5.0 only: 6.0
  and 7.0 have no read cache);
- stage 4 (PSP): the VRAM window and its early allocator
  (`AmdGpu.VramWindow`), firmware files read and checked
  (`AmdGpu.FirmwareLoad`), the bootloader's parts, the kernel-mode
  ring, commands with fences, the table of contents, the TMR, the SMU's
  firmware (`AmdGpu.Psp`);
- stage 7, first form (`AmdGpu.Kms`): the GOP's lit pipes as a KMS
  device `/dev/dri/cardN` - a CRTC each in the GOP's mode (the OTG's
  totals, the refresh measured from its frame counter), a primary plane
  showing framebuffers in VRAM (dumb buffers there, through the
  framework's device memory buffers), flips by the HUBP's surface address
  latched at vblank, vblank from the framework's timer; no mode change,
  scaling or cursor plane yet; a plane turned off shows the GOP's
  framebuffer again. It runs even when the PSP stage failed (it needs
  neither the PSP nor the SMU). The firmware's display device stays the
  console's and the display server's: replacing `/dev/display` in place
  by the display emulation (so there is one screen, driven through KMS)
  is the next step of the display work; `kmstest`, `graphicstest` and
  `drmtest` use the card meanwhile.

Next, in this order:

1. what the user's first logs and reports say (the IP versions, the
   pipes, whether the secure OS already runs, the bootloader's answers);
2. stage 3: the IH ring (OSSSYS 5.2, 6.0 and 7.0) on MSI-X, with
   `AmdGpu.InterruptRing`;
3. stage 5: the SMU's mailbox (`smu_v11_0`/`sienna_cichlid_ppt`,
   `smu_v13_0`/`smu_v13_0_0_ppt` and `smu_v13_0_7_ppt`,
   `smu_v14_0`/`smu_v14_0_2_ppt`): interface version, driver table,
   features, clock limits;
4. stage 6: GMC (the GART's table, VMID 0, the hubs, TLB invalidation)
   and the memory manager's VRAM and GTT domains, replacing the early
   allocator; the framework's VRAM mapping for programs;
5. stage 7: the rest of the PSP's firmware list (`amdgpu_ucode_init_single_fw`'s
   parts: RLC lists, CP jump tables, MES, IMU, DMCUB; RLC autoload),
   DMCUB, the GOP pipe taken over as KMS state with flips on the HUBP's
   surface address and vblank from the OTG, then DC's modesetting;
6. stage 8: GFX 10.3 with KIQ, GFX 11 and 12 with MES, SDMA 5.2, 6.0
   and 7.0,
   fences, VMs, the uAPI (`shared/Abi.GraphicsAmd.inc`: the C header
   generator first needs variant records for amdgpu_drm.h's unions);
7. Mesa's radeonsi and RADV with libdrm_amdgpu (the ports' changes,
   built once the kernel side can run them);
8. two-stage memory training and PSP 14's firmware reservation update,
   if the logs show the cards need them; posting an unposted card (the
   ATOM interpreter's ASIC init), if a laptop's log says `ASIC init NOT
   done by the firmware`.

## virtio-gpu, the first driver

`Drivers.VirtioGpu*` is a KMS and GEM driver on the framework (written
from the virtio specification and the 2D driver the kernel had; its
units: `Drivers.VirtioGpu` the probe and registration, `VirtioGpuKms`
the commits, `VirtioGpuResources` the host resources, `VirtioGpuCursor`
the cursor plane, `VirtioGpuState` the records, `VirtioGpuQueues` the
control and cursor queues):

- each scanout is a CRTC with a primary plane and a cursor plane, a
  virtual encoder and a `Virtual-N` connector (its modes from the display
  information and the EDID, made into timings at 60 Hz); its vblank is
  the KMS core's timer at the mode's rate;
- a buffer object gets a host resource (2D: `RESOURCE_CREATE_2D`) when
  first shown, of the framebuffer's size and format, backed by the
  buffer's pages (`RESOURCE_ATTACH_BACKING`, its memory entries - one per
  run of contiguous pages - in a descriptor of their own after the
  command: three descriptors a command slot); showing a framebuffer is
  `SET_SCANOUT` (on a change of buffer or source rectangle, then all of
  it copied) and `TRANSFER_TO_HOST_2D` + `RESOURCE_FLUSH` of the damage
  clips; a dumb buffer's lines are its width's (the host copies by the
  resource's width); the cursor plane is the cursor queue
  (`UPDATE_CURSOR`, `MOVE_CURSOR`), the hotspot's place the plane's
  CRTC_X/Y plus HOTSPOT_X/Y;
- commits are done on the control queue, flips complete at the next
  vblank tick after the host answered;
- waking from suspend resets the device, makes every resource again on
  its pages, and the framework's commit shows everything anew;
- planned: the driver-private ioctls of Linux's `virtgpu_drm.h`: `GETPARAM`
  (`3D_FEATURES` 0 without virgl, `CAPSET_QUERY_FIX`, `RESOURCE_BLOB`,
  `HOST_VISIBLE`, `CONTEXT_INIT`), `RESOURCE_CREATE` (2D), `RESOURCE_INFO`,
  `MAP`, `WAIT`, `TRANSFER_TO_HOST`/`FROM_HOST`, `EXECBUFFER`, `GET_CAPS`,
  `CONTEXT_INIT`. Those that need 3D answer `ENODEV` until virgl is done.

**virgl (3D)**, the next step for virtio-gpu: with `VIRTIO_GPU_F_VIRGL`
(QEMU's `-device virtio-vga-gl` with `-display egl-headless` or
`gtk,gl=on`) the driver creates host contexts (`CTX_CREATE`), 3D
resources (`RESOURCE_CREATE_3D`), attaches resources to contexts and
submits command streams (`SUBMIT_3D`) with fences
(`VIRTIO_GPU_FLAG_FENCE`, signalled by the fence id in the answer: the
control queue's answers become the hardware fences of a scheduler for
the control queue); `GET_CAPSET_INFO`/`GET_CAPSET` give Mesa's virgl
driver the host's capabilities. Mesa is then built with
`-Dgallium-drivers=llvmpipe,softpipe,virgl` and its DRI loader on libdrm,
and EGL's platform gains GPU buffers (below).

## The Intel driver (Iris Xe, Gen12)

The first real GPU: the Iris Xe of Alder Lake-P (GT2, 8086:46A6, graphics
version 12 "Xe-LP", display version 13 "ADL-P"; Raptor Lake-P/U and
Alder Lake-N share it) and, where it costs little, Tiger Lake (the same
graphics, display version 12). Linux drives it with i915
(`drivers/gpu/drm/i915`); its xe driver takes it only with
`force_probe`, and Mesa's iris (OpenGL) and ANV (Vulkan) use i915's
interface on these chips, so that is the interface this driver serves.

### Where it comes from

Nearly all of i915 is MIT licensed (the files say `SPDX-License-Identifier:
MIT` or carry Intel's MIT notice); each derived unit keeps the notice
below this system's GPL header and names the files it follows. What is
GPL-2.0-only in Linux is not translated: the early quirks that find the
stolen memory (`arch/x86/kernel/early-quirks.c`) are written from the
register descriptions (BDSM, GGC in Intel's documentation and in i915's
MIT headers), Linux's `dma-fence`, `dma-resv` and IRQ helpers are the
framework's units. Register names, offsets and fields come from i915's
headers (`i915_reg.h`, `gt/intel_gt_regs.h`, `display/*_regs.h`,
`include/drm/intel/*.h`) and Intel's published Programmer's Reference
Manuals for Tiger Lake and Alder Lake.

| Unit (`kernel/drivers/graphics/intel/`) | What | From |
|---|---|---|
| `Drivers.IntelGpu` | probe, bring-up order, registration, the console's display | `i915_driver.c`, `i915_pci.c` |
| `Drivers.IntelPlatforms` | device IDs, platform and display version | `include/drm/intel/pciids.h`, `intel_device_info.c` |
| `Drivers.IntelRegisters`, `Drivers.IntelDisplayRegisters` | register offsets and fields | the headers above |
| `Drivers.IntelMmio` | register access, waits with timeouts, masked bits | `intel_uncore.c` |
| `Drivers.IntelForcewake` | the GT's power domains held awake | `intel_uncore.c` |
| `Drivers.IntelStolen` | stolen memory and the GGTT's size from PCI configuration | the GGC/BDSM descriptions |
| `Drivers.IntelGgtt` | the global GTT: entries, binding, invalidation | `gt/intel_ggtt.c`, `gt/gen8_ppgtt.c` (entry format) |
| `Drivers.IntelPch` | which south bridge (Tiger Point, Alder Point) | `display/intel_pch.c` |
| `Drivers.IntelVbt` | the video BIOS table (read from the OpRegion by `Io.GraphicsOpRegion`): ports, panel, eDP power sequencing | `display/intel_bios.c`, `intel_vbt_defs.h` |
| `Drivers.IntelPowerWells` | the display's power wells | `display/intel_display_power_well.c` |
| `Drivers.IntelInterrupts` | the master interrupt, display and engine interrupts | `i915_irq.c`, `display/intel_display_irq.c`, `gt/intel_gt_irq.c` |
| `Drivers.IntelDisplayReadout` | the firmware's pipes, transcoders, ports and planes read back | `display/intel_display.c` (state readout), `intel_ddi.c` |
| `Drivers.IntelPlanes` | the first universal plane and the cursor, vblank evasion, latching | `display/skl_universal_plane.c`, `intel_cursor.c` |
| `Drivers.IntelKms` | the framework's KMS operations | `display/intel_atomic*.c`, `intel_display.c` |
| `Drivers.IntelBuffers`, `Drivers.IntelCacheFlush` | buffer objects in the GGTT; CLFLUSH of what the display shows | `gem/i915_gem_*.c` |
| `Drivers.IntelGttEntries`, `Drivers.IntelModeTimings`, `Drivers.IntelGtTopology` | pure encodings: GTT entries, timings as modes, the GT's topology and timestamp frequency (host-tested) | `gt/gen8_ppgtt.c`, `display/intel_display.c`, `gt/intel_sseu.c` |
| `Drivers.IntelGtIdentity` | the GT's fuses read and logged | `gt/intel_engine_cs.c`, `gt/intel_sseu.c` |
| `Drivers.IntelIoctls`, `Drivers.IntelGemIoctls`, `Drivers.IntelContextIoctls`, `Drivers.IntelQueryIoctls` | the i915 ioctls | `gem/i915_gem_*.c`, `i915_getparam.c`, `i915_query.c` |
| `Drivers.IntelDiagnostics` | identity, VBT and register dumps in the log | - |
| `Drivers.IntelEngineRegisters`, `Drivers.IntelRingCommands`, `Drivers.IntelContextImage`, `Drivers.IntelWorkaroundCommands` | pure: engine registers, the commands of a job, the logical ring context's layout and descriptor, the context workarounds (host-tested) | `gt/intel_engine_regs.h`, `gen8_engine_cs.c`, `intel_lrc.c`, `intel_workarounds.c` |
| `Drivers.IntelGgttObjects`, `Drivers.IntelPpgtt`, `Drivers.IntelVmBindings` | the hardware's memory in the GGTT; 48-bit PPGTTs; i915 address spaces and their softpinned bindings | `gt/gen8_ppgtt.c` |
| `Drivers.IntelEngines`, `Drivers.IntelEngineTypes`, `Drivers.IntelHardwareContexts` | execlists: starting engines, submitting, retiring; hardware contexts | `gt/intel_execlists_submission.c`, `intel_lrc.c` |
| `Drivers.IntelEngineReset`, `Drivers.IntelSubmission`, `Drivers.IntelGtStart`, `Drivers.IntelWorkarounds` | engine reset, the scheduler's operations, the GT's start and self tests, workarounds, whitelist, MOCS | `gt/intel_reset.c`, `intel_workarounds.c`, `intel_mocs.c` |
| `Drivers.IntelExecbuffer` | `EXECBUFFER2` | `gem/i915_gem_execbuffer.c` |
| `Drivers.IntelDmcFirmware`, `Drivers.IntelDmc` | the DMC firmware parsed (host-tested) and loaded | `display/intel_dmc.c` |
| `Drivers.IntelSelfTests` | the boot self tests: store-dword, blit, render batch; GT faults | `gt/intel_migrate.c`, `gen8_engine_cs.c`, `intel_gt.c` |
| `Drivers.IntelExeclists`, `Drivers.IntelExeclistPlanner`, `Drivers.IntelContextStatus`, `Drivers.IntelGtWorker` | two-port execlists, preemption, timeslices, the CSB (planner and CSB host-tested), the GT worker | `gt/intel_execlists_submission.c` |
| `Drivers.IntelDefaultImage` | the recorded default context image | `gt/intel_gt.c`, `intel_lrc.c` |
| `Drivers.IntelGtPower`, `Drivers.IntelRpsPolicy`, `Drivers.IntelForcewakeRanges` | park/unpark, RC6, host RPS and its policy, the Gen12 forcewake ranges (pure parts host-tested) | `gt/intel_rc6.c`, `intel_rps.c`, `intel_uncore.c` |
| `Drivers.IntelBindingRanges` | address-space binding ranges (host-tested) | - |
| `Drivers.IntelDisplayClocks`, `Drivers.IntelWatermarks`, `Drivers.IntelDpTraining` | combo PLL, CDCLK, M/N, watermarks, DP link training (host-tested) | `display/intel_dpll_mgr.c`, `intel_cdclk.c`, `skl_watermark.c`, `intel_dp_link_training.c` |
| `Drivers.IntelAux`, `Drivers.IntelGmbus`, `Drivers.IntelModeset` | AUX and GMBUS, the modeset probe and mode changes (`intel.modeset=on`) | `display/intel_dp_aux.c`, `intel_gmbus.c` |
| `Drivers.IntelSuspend` | suspend to RAM | `i915_driver.c`, `gt/intel_ggtt.c` |

### Bring-up order

Every step logs (`[intel] ...`), every hardware wait has a timeout, and
any surprise stops the driver with the firmware's framebuffer left as it
was, so the machine always boots to a picture:

1. **Probe**: an Intel display controller (00:02.0) whose ID is in the
   table; `GraphicsDriverMayStart('intel', ...)`; `intel.display=off`,
   `intel.gt=off` and `intel.dmc=off` narrow what it does. BAR 0
   (GTTMMADR, 16 MiB: registers in the low half, the GGTT's entries from
   8 MiB) is mapped uncached; BAR 2 (GMADR, the aperture) is not used.
2. **Identity**: platform, stepping (the revision), display version,
   the south bridge (the ISA bridge at 00:1F.0: Alder Point, Tiger
   Point), the stolen memory (BDSM at configuration offset C0h, its size
   from GGC at 50h: GMS in 32 MiB units, 4 MiB units from F0h; the GGTT's
   from GGMS) and the fuses (the display's `SKL_FUSE_STATUS`).
3. **The video BIOS tables**: the OpRegion (ASLS, read by
   `Io.GraphicsOpRegion`) and its VBT: the child devices (which DDI port
   is eDP, HDMI, DP or Type-C, their AUX channel and DDC pin), the panel
   type, its eDP power sequencing and backlight, the panel's timings.
4. **Display power**: the power wells the firmware turned on are
   requested by the driver too (the driver's request bits are set for
   every well the firmware's request bits name), so they stay on; DC
   states stay off. The DMC firmware (`i915/adlp_dmc.bin`, else
   `adlp_dmc_ver2_16.bin`; `tgl_dmc_ver2_12.bin`) is parsed, checked and
   loaded into the main and pipe microcontrollers, after the boot log
   is flushed; it is only needed for the DC power states, which come
   later, so a missing or refused file changes nothing else.
5. **Interrupts**: MSI (`ConnectPciMessageInterrupt`); the handler
   disables the master interrupt, takes the display pipes' and the
   engines' identity bits, acknowledges them and queues a deferred call
   that runs the vblank handling and the engine completions.
6. **Display takeover** (Linux's "fastboot"): every enabled transcoder
   is read back (timings, the DDI port and mode, the bits per colour,
   the sync polarities, the link M/N), its pipe's first plane (format,
   tiling, stride, the GGTT address it scans) and the GGTT entries
   behind it. The pixel clock is measured from the pipe's frame counter
   against the kernel's clock when the EDID or VBT cannot name it.
   Each enabled pipe becomes a CRTC with a primary plane (and a cursor
   plane), its port a connector (eDP-1, DP-n, HDMI-A-n from the VBT's
   child devices; the eDP panel's EDID through the firmware's boot
   information or AUX), with the read-back mode as its current and
   preferred mode. The GGTT range the firmware's framebuffer occupies
   is kept out of the allocator until the plane stops showing it.
7. **Registration**: the graphics device (`i915`, so libdrm and Mesa
   know it), then the display emulation, whose first commit moves the
   plane from the firmware's framebuffer to the emulation's (the
   console's) without a modeset; the firmware display is then not
   registered (`Drivers.Displays` asks the Intel driver first, as it
   asks Bochs).
8. **GT**, after the display, in a thread of its own so a hang there
   never holds up the boot: forcewake, the GT's workarounds and MOCS,
   the engines' rings, a context switch to prove the render engine runs
   (a store of a value through the GGTT, read back), then the render
   node.

### Display

- **Takeover first, modesetting second.** The first version keeps the
  firmware's mode, link and clocks and owns the planes: page flips on
  the primary plane (the surface address written, latched at the next
  vblank: the vblank interrupt is the KMS core's vblank, and a commit
  counts as shown only once `PLANE_SURFLIVE` says so, the framework's
  `CommitLatched` operation), the cursor plane (64x64 ARGB, its own DDB
  share and watermarks), `ACTIVE=0` as the plane turned off. A commit
  that would need a different mode is refused (`EINVAL`, logged) unless
  `intel.modeset=on`.
- **Full modesetting** (`intel.modeset=on` until it is proven): the DDI
  enable and disable sequences (`intel_ddi.c`), the combo PHYs and the
  Type-C (Dekel) PHYs, the display PLLs (`intel_dpll_mgr.c`), the CDCLK,
  DisplayPort through AUX (`intel_dp_aux.c`: DPCD, EDID over I2C-over-AUX)
  with link training (`intel_dp_link_training.c`: clock recovery, then
  channel equalization, retried at lower rates and lane counts), eDP
  with panel power sequencing (`intel_pps.c`, the VBT's delays) and the
  backlight, HDMI through GMBUS (EDID over DDC) with TMDS clocks and
  the scrambling rules, the DDB and watermarks (`skl_watermark.c`) for
  every plane. PSR stays off.
- **Scanout buffers** are bound into the GGTT at 256 KiB alignment
  (linear and X-tiled; ADL-P scans tiled buffers through a display page
  table, a later step, so it takes linear ones only for now). The
  display does not snoop the processor's caches: buffers drawn by the
  processor are flushed (`clflush`) for the damaged rows on `DIRTYFB`
  and for the whole buffer on a flip without damage.
- **Formats**: XRGB8888, ARGB8888, XBGR8888, ABGR8888 on the primary
  plane (more with overlays later), ARGB8888 on the cursor.

### GT: memory, engines, submission

- **GGTT**: the whole 4 GiB of entries (8 MiB at BAR 0 + 8 MiB), an
  allocator over it (`Graphics.RangeAllocator`) keeping out the
  firmware's framebuffer, the GuC's top (above FEE00000h, unused while
  the GuC is not) and a scratch page every unused entry points at.
  Entries are the page's address with the present bit; after writing
  them the GTT is flushed (`GFX_FLSH_CNTL`).
- **PPGTT**: a 48-bit address space per context (four levels of 512
  entries, `gen8_ppgtt.c`'s format: present, writable, the PAT index
  bits), each level a page of the driver's; unmapped ranges point at a
  scratch page table, so stray accesses read zeros instead of faulting.
  i915's softpin is the binding: execbuffer's objects carry their GPU
  addresses (`EXEC_OBJECT_PINNED`), which the driver maps into the
  context's address space.
- **Submission: execlists first.** Linux defaults to the GuC on
  Alder Lake and to execlists on Tiger Lake; both work on both. Execlists
  (`gt/intel_execlists_submission.c`, `intel_lrc.c`) need no firmware and
  no message protocol with a microcontroller: the driver writes a
  context descriptor to the engine's submit queue and reads the context
  status buffer when the engine switches. The GuC (and the HuC, for
  media) are loaded later when power management (SLPC) or media needs
  them; the firmware files are installed already.
- **Engines**: render (RCS0) first, then the copy engine (BCS0), video
  (VCS0, VCS2) and video enhancement (VECS0). Each has a ring per
  context (in its logical ring context image), a hardware status page,
  and the framework's scheduler (`RunJob` writes the batch start and a
  breadcrumb, the breadcrumb's user interrupt signals the hardware
  fence).
- **Hangs**: the scheduler's timeout (10 s) and a heartbeat; an engine
  reset (`GEN11_GRDOM_RENDER` ...) first, a full GT reset if that fails;
  the guilty context's fence fails with `ECANCELED`.

### The i915 interface served

What Mesa's iris and ANV ask of an i915 node (Linux's `i915_drm.h`,
declared in `shared/Abi.GraphicsIntel.inc`):

| Ioctl | Served as |
|---|---|
| `GETPARAM` | chipset ID, revision, `HAS_EXEC_SOFTPIN`, `HAS_EXEC_FENCE_ARRAY`, `HAS_EXEC_TIMELINE_FENCES`, `HAS_CONTEXT_ISOLATION`, `MMAP_GTT_VERSION`, `MMAP_VERSION`, `CS_TIMESTAMP_FREQUENCY`, `HAS_SCHEDULER`, `SUBSLICE_TOTAL`, `EU_TOTAL`, `HAS_USERPTR_PROBE` 0 ... |
| `QUERY` | `TOPOLOGY_INFO`, `ENGINE_INFO`, `MEMORY_REGIONS`, `HWCONFIG_BLOB` (empty: no GuC) |
| `GEM_CREATE`, `GEM_CREATE_EXT` | a buffer object in system memory (the `MEMORY_REGIONS` extension naming system memory only) |
| `GEM_MMAP_OFFSET` | the fake offset; WB on these LLC chips, WC asked for is given as WB with flushing at scanout |
| `GEM_SET_DOMAIN`, `GEM_SET_CACHING`, `GEM_GET_CACHING`, `GEM_WAIT`, `GEM_BUSY`, `GEM_MADVISE`, `GEM_SET_TILING`/`GET_TILING` | bookkeeping over the framework's buffers and fences |
| `GEM_CONTEXT_CREATE_EXT`, `DESTROY`, `GETPARAM`, `SETPARAM` | a context with its own PPGTT (`VM`), engines map, priority, `RECOVERABLE`, `BAN_PERIOD` |
| `GEM_VM_CREATE`, `GEM_VM_DESTROY` | address spaces shared between contexts |
| `GEM_EXECBUFFER2(_WR)` | a job on the engine's scheduler: softpinned objects, `I915_EXEC_FENCE_ARRAY`/timeline fences from sync objects, `FENCE_IN`/`OUT` sync files, `BATCH_FIRST`, `NO_RELOC` |
| `REG_READ` | the render engine's timestamp |
| `GET_RESET_STATS` | the context's guilty count |

### Tests

- Host (`make intel-gpu-test`): the GGTT and PPGTT entry encoding, the
  stolen-memory decoding, the VBT parser against a made-up VBT with
  every block it reads (and a real VBT a hardware report saved, when
  one is in `tools/IntelGpuTest/data`), the DMC firmware parser against
  linux-firmware's `adlp_dmc.bin` when the download is there, the mode
  read back from transcoder timings, the DisplayPort link training
  state machine against scripted sinks.
- QEMU cannot emulate this GPU: `scripts/test-virtio-gpu.py` and the
  other display tests show that nothing else changed.
- On the laptop: the checklist "Intel graphics on real hardware" in
  "Trying drivers on a real PC" of Architecture.md (the USB image's menu
  choice, the log lines to expect, `intel.dump=on` for a register dump
  in the boot log, what to send back).

### Status of the Intel driver

Written, built, host-tested where pure, not yet run on the hardware:

- Display: steps 1-7 of the bring-up, the takeover with flips, vblank
  interrupts, `CommitLatched`, the cursor plane where the firmware left
  it a DDB share, the display emulation as the console, CLFLUSH of shown
  buffers. The main DMC behind `intel.dmc=on`.
- GT bring-up checked against i915: forcewake per domain (render, GT,
  each media box), the Gen12 workarounds (GT, render engine, context,
  among them SAMPLER_MODE's indirect state override Mesa needs, GARBCNTL,
  RING_CMD_CCTL and Wa_14011060649), the private PAT
  (`tgl_setup_private_ppat`), the register whitelist, the MOCS tables,
  RPCS in render contexts, GT page faults logged with their address.
- Boot self tests (`Drivers.IntelSelfTests`): store-dword on every engine
  (gating), a blit on bcs0 (XY_COLOR_BLT and XY_SRC_COPY_BLT in the
  kernel's PPGTT), a render batch on rcs0 (PIPE_CONTROL post-sync write
  and MI_STORE_DATA_IMM from a batch in the PPGTT); `intel.selftest=off`.
- A recorded default context image per engine (`Drivers.IntelDefaultImage`,
  `__engines_record_defaults`): the kernel context's first request runs
  with restore inhibited and the context workarounds, the saved image is
  checked and kept, new contexts copy it (`intel.defaultimage=off`
  falls back to restore inhibit).
- Execlists (`Drivers.IntelExeclists`, `Drivers.IntelExeclistPlanner`,
  `Drivers.IntelContextStatus`): per-context timelines and breadcrumbs,
  two ports, Gen12 CSB decoding, lite restores, priority preemption with
  i915's preempt busy-wait, 1 ms timeslices among equal priorities, a
  640 ms preemption timeout and the 10 s job timeout resetting the engine
  and blaming the context the CSB says was running (only its requests
  are canceled), a GT worker thread for passive-level work. Options
  `intel.execlists=single`, `intel.preempt=off`, `intel.timeslice=off`.
- The video engines vcs0, vcs1 (VCS2 in hardware) and vecs0 started with
  the GT's second interrupt dword, offered through ENGINE_INFO and the
  BSD/VEBOX selectors (`intel.video=off`).
- Implicit synchronization with readers (`Graphics.BufferFences`), weak
  address-space bindings unbound when a buffer goes, userptr not offered
  (HAS_USERPTR_PROBE 0: the memory manager has no long-term pin of user
  pages that survives copy-on-write and mapped-file eviction).
- Power (`Drivers.IntelGtPower`): the GT awake while busy and parked
  after 100 ms idle (forcewake let go, RC6 entered), RC6 as
  `gen11_rc6_enable` without the GuC, host-driven RPS with i915's policy
  (`Drivers.IntelRpsPolicy`), the system power profile setting the soft
  limits (Power saver caps the GT at RP1), frequencies and RC6 residency
  in the boot log and through GETPARAM (`DRM_FPOS_I915_PARAM_*`,
  Abi.GraphicsSystem). GuC and HuC are not loaded: host submission and
  host RPS, as i915 without the GuC; no media path needs the HuC yet.
  Options `intel.rc6=off`, `intel.rps=off`, `intel.forcewake=hold`.
- Modesetting groundwork behind `intel.modeset=on` (off by default):
  host-tested combo PHY DPLL settings for DP and HDMI with their read
  back, ADL-P's CDCLK, M/N, plane watermarks and DDB split, DP link
  training against scripted sinks; on the hardware AUX (DPCD, EDID),
  GMBUS EDID, a boot probe of every output, and mode changes on a lit
  DP/eDP pipe within the trained link and CDCLK. Not written yet (needs
  register dumps from the laptop): PLL/PHY programming and link training
  at a new rate, the combo PHY calibration, Type-C (Dekel) PHYs and FIA,
  CDCLK changes (pcode), HDMI modes, enabling dark ports, HPD-driven
  hotplug of new monitors, PSR.
- Suspend to RAM (`Drivers.IntelSuspend`): the GT restarted fully, the
  GGTT rewritten; the display replayed from saved registers with eDP fast
  link training (a best effort until full modesetting).
- The render node's ioctls, with `EXECBUFFER2` running softpinned jobs in
  per-context or shared PPGTTs, sync objects (binary and timeline) and
  sync files.
- `make intel-gpu-test`: 365 checks (encodings against i915's, context
  layout, CSB sequences, the planner, forcewake ranges, RPS policy, PLLs,
  CDCLK, M/N, watermarks, link training, bindings, the DMC files);
  `c-abi-layout-test` lays `i915_drm.h` and the system's parameters out.

Next: hardware results from the laptop (`intel-gpu-check`'s report and
the boot log); then full modesetting at new rates and on Type-C ports,
the zero-copy present path, the GuC's SLPC if host RPS proves weak.

**Mesa on the Intel driver.** The Mesa port builds iris and ANV beside
llvmpipe, softpipe and lavapipe, on the DRM path (`system_has_kms_drm`,
libdrm's device discovery through `DRM_IOCTL_FPOS_GET_NODE`). Mesa 26.3
compiles iris's and ANV's internal OpenCL C kernels at build time with
`mesa_clc` and `vtn_bindgen2`, build-machine programs: the port's
`pre_configure` builds SPIRV-LLVM-Translator and a tools-only native Mesa
against the build machine's LLVM and Clang (`files/build-host-tools.sh`)
and the cross build finds them through a meson native file
(`-Dmesa-clc=system`; `-Dintel-rt=disabled`). Patches beyond the
software build's: futexes on the kernel's address waits, the DRM format
modifier field, ANV's `VK_FPOS_window_surface`, the hardware paths of
EGL and the WSI below.

**Presenting GPU frames.** EGL's `freepascalos` platform takes the first
render node whose driver is iris (`LIBGL_ALWAYS_SOFTWARE=1` keeps
software): the driver renders into images of its own (the image loader),
and at `eglSwapBuffers` the back image is mapped for reading and copied
into the window's shared surface, which the display server is told is
damaged; resized windows get new images at the next frame; pbuffers get
a front image. ANV's swapchain images are linear and host visible (the
WSI's CPU image path), and presenting waits for the present submission's
fence before copying them into the window. Without an i915 node (QEMU,
virtio-gpu) both fall back to llvmpipe and lavapipe; `vkcube` loads ANV
only on an i915 render node. Not done yet: the zero-copy path (the
display server taking PRIME buffers with fences from clients and
scanning them out or compositing them on the GPU); the copy path costs
a read-back of each frame.

## User mode

- **libdrm** (`ports/graphics/libdrm`, 2.4.x, MIT): built with its
  core library only (iris and ANV carry their own i915 code; the
  `amdgpu` helper library comes with that driver). The platform patch:
  `__freepascalos__` takes Linux's ioctl macros (`<sys/ioccom.h>` has
  Linux's encoding), and the device discovery (`drmGetDevice2`, `drmGetDevices2`,
  `drmGetNodeTypeFromFd`, `drmGetDeviceNameFromFd2`, `drmGetMinorNameForFD`,
  the PCI information) asks `DRM_IOCTL_FPOS_GET_NODE` (from
  `<freepascalos/drm/fpos_drm.h>`, installed with the C library) and
  tries the card nodes `/dev/dri/card0` and up instead of reading
  sysfs; ioctls go through mlibc's `ioctl`, `mmap` maps buffers. Built
  static, as the ports are; `drmtest` (`ports/graphics/drmtest`, on the
  system disk) checks it on a device.
- **Mesa**: iris and ANV on an i915 render node, presenting by copying
  frames into the display server's windows (see "Presenting GPU frames"
  above); llvmpipe, softpipe and lavapipe otherwise, chosen at start.

## Tests

- **Host** (`make graphics-logic-test`, in `make test`):
  `tools/GraphicsLogicTest` runs the pure units: the range allocator
  (alignment, ranges, fragmentation, freeing), eviction (LRU order,
  pinned and busy buffers skipped, fallback domains), fence order (wrap
  around), timeline points (signalled point, waiting for submit,
  out-of-order refusal, transfer), the scheduler queues (priority, round
  robin, dependencies, queue depth), the handle tables, and the atomic
  checks (planes without a CRTC, source outside the framebuffer,
  inactive CRTC with planes, a connector on a CRTC its encoder cannot
  drive, a modeset without `ALLOW_MODESET`).
- **C ABI**: `make c-abi-layout-test` covers the graphics interfaces
  too, against the generated header and against Linux's headers.
- **In QEMU**: `graphicstest` (`userland/tests`; a line a check; coretest
  runs it without its KMS part, passing when there is no device, the
  virtio-gpu test all of it): version, caps, client
  caps, the node information, dumb buffers created, mapped, written and
  read back, PRIME export/import within the process and to a child
  through a handle passed to it, sync objects (create, signal, wait,
  reset, timeline points, query, transfer, export/import), the KMS
  resources, a framebuffer set on a CRTC with an atomic test-only and a
  real commit, a page flip with its event, the cursor plane. `kmstest`
  (modetest-like) lists the KMS objects and properties and can set a
  mode and show a pattern (`kmstest -s CONNECTOR:WIDTHxHEIGHT`).
  `scripts/test-virtio-gpu.py` boots with a virtio GPU and checks the
  driver's log, `graphicstest`, `drmtest` (libdrm), `kmstest`'s list,
  its picture in the device's screen dump and its flips with events, and
  the display server presenting through KMS, besides what it checked
  before (display devices, displaybench, the hardware cursor, modes,
  suspend to RAM).

## What is done

Done, and tested where it says so:

- **ABI**: the four include files and their generated C headers; `make
  c-abi-layout-test` lays them out over the generated headers and over
  the build machine's Linux headers, and they agree (sizes, offsets,
  every ioctl number and constant). `CallControlHandleWithData` and
  mlibc's `ioctl` forwarding every request with a record; `mmap` of
  device handles; `/dev/dri/NAME`; per-open ready events for poll.
- **Pure logic** (`make graphics-logic-test`, 129 checks): range
  allocator (against a model, 20000 random requests), memory manager
  (placement order, LRU eviction, pinned and busy buffers, fallbacks,
  failed moves), fence order, timeline points, scheduler choice, handle
  tables, KMS checks.
- **Kernel framework**: devices and nodes, files with handle tables,
  events and the master, buffer objects (system memory, contiguous for
  the kernel's own) with fake mmap offsets and page-list mappings,
  fences, binary and timeline sync objects with every sync object ioctl,
  sharing buffers, sync objects and fences as handles (PRIME, sync
  files: poll and import, not yet `SYNC_IOC_MERGE`), the KMS objects,
  standard properties, blobs, framebuffers, atomic commits (test-only,
  nonblocking, flip events, out-fences, in-fences waited in the ioctl),
  vblanks (interrupt or timer), legacy ioctls as commits, cursor commits
  that show at once, the display emulation, the scheduler, suspend and
  resume (the state committed again).
- **virtio-gpu** on the framework (2D): KMS with flips, damage and the
  cursor plane, the display emulation for the console and display
  devices, suspend to RAM; `scripts/test-virtio-gpu.py` passes with all
  of it, including graphicstest (53 checks), kmstest's picture and flips,
  drmtest (30 checks through libdrm) and the display server on KMS.
- **User mode**: `Sys.Graphics`, `Sys.Kms`, `Sys.DisplayKms` (the display
  server, `display` and `displaybench` drive virtio outputs through KMS
  with damage), `graphicstest`, `kmstest`, the libdrm port and drmtest.

Not done yet (next, roughly in order):

- virgl 3D on virtio-gpu (a render node, `GETPARAM`, contexts, 3D
  resources, `EXECBUFFER` through the scheduler with fences from the
  control queue's answers, `GET_CAPS`), then Mesa built with virgl and
  its DRI path on libdrm; the virtio ioctls are declared
  (`Abi.GraphicsVirtio.inc`) but not served.
- Page flips in the display server (two buffers, flip events in its
  wait), zero-copy scanout of client buffers.
- `Graphics.Reservations` (implicit synchronization), `Graphics.AddressSpaces`
  (GPU virtual memory), `Graphics.Firmware` (candidate lists with
  versions over `Io.Firmware`, and a larger size limit), `Graphics.Recovery`
  (the scheduler's timeouts handled: engine reset, guilty contexts),
  hotplug events, gamma and CTM, `SYNC_IOC_MERGE`, nonblocking commits
  that wait for in-fences on the commit thread, buffers moved out of
  VRAM on page faults; PRIME between two devices.
- A render node for devices that render.
