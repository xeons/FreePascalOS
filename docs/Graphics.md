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
| `kernel/graphics/Graphics.*` | The framework |
| `kernel/drivers/virtio/Drivers.VirtioGpu*` | The virtio-gpu driver |
| `kernel/drivers/graphics/intel/Drivers.Intel*` | The Intel driver (Iris Xe, Gen12; docs/architecture/intel-graphics.md) |
| `shared/Abi.GraphicsIntel.inc` | The i915 ioctls (Linux's `i915_drm.h` subset), C header `<freepascalos/drm/i915_drm.h>` |
| `tools/IntelGpuTest` | Host tests of the Intel driver's pure logic (`make intel-gpu-test`) |
| `kernel/drivers/graphics/amd/AmdGpu.*` | The AMD driver (Navi 2x, Navi 3x, Navi 4x; docs/architecture/amd-graphics.md) |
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

## The AMD and Intel drivers

The AMD driver (amdgpu: Navi 2x, 3x, 4x and Phoenix) is described in
[docs/architecture/amd-graphics.md](architecture/amd-graphics.md), its
laptop side in [docs/architecture/amd-laptop-graphics.md](architecture/amd-laptop-graphics.md);
the Intel driver (Iris Xe, Gen12) in
[docs/architecture/intel-graphics.md](architecture/intel-graphics.md).

## The Raspberry Pi 5's vc4

The BCM2712's display (the HVS, two pixel valves, two HDMI ports) is
the `vc4` driver, KMS only (V3D is to come):
[docs/architecture/vc4.md](architecture/vc4.md). Its scanout reads one
physically contiguous run, so it sets `TKmsDevice.ScanoutContiguous`
and the framework makes its dumb buffers contiguous; it is a device
tree display, so the console step also tries device tree nodes, and
the firmware's display is held for it whatever its address.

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
  sysfs, a device whose card node it may not open (rw-rw----, the
  `video` group's) by its render node `renderD(128+N)` (so EGL finds the
  EGLDevice of the render node it draws on for any user; before, a user
  outside the group got `freepascalos: no EGLDevice for
  /dev/dri/renderD128`); ioctls go through mlibc's `ioctl`, `mmap` maps buffers. Built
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
