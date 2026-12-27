{
  FreePascalOS
  Copyright (C) 2026 Brandon Scott

  This program is free software: you can redistribute it and/or modify
  it under the terms of the GNU General Public License as published by
  the Free Software Foundation, either version 3 of the License, or
  (at your option) any later version.

  This program is distributed in the hope that it will be useful,
  but WITHOUT ANY WARRANTY; without even the implied warranty of
  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
  GNU General Public License for more details.

  You should have received a copy of the GNU General Public License
  along with this program.  If not, see <https://www.gnu.org/licenses/>.
}

{
  The graphics framework's records (docs/Graphics.md): a GPU device and
  the operations its driver gives, the files opened on its nodes, buffer
  objects, and the KMS objects (CRTCs, planes, encoders, connectors,
  framebuffers, property blobs). What a driver needs to plug in is here
  and in the units that work on these records: Graphics.Devices
  (registering), Graphics.BufferObjects, Graphics.Fences,
  Graphics.SyncObjects, Graphics.Scheduler, Graphics.Kms* and
  Graphics.Ioctls.

  Locks: a device's Lock guards its files, the master and the KMS
  objects and state (one modesetting lock, like Linux's mode_config
  mutex); its BufferLock the memory manager and mapping offsets; a
  file's Lock its handle tables; a file's EventLock (a spin lock) its
  events, which vblank handling queues at dispatch level.
}
unit Graphics.Types;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Memory.Layout,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.Events,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Io.Manager,
  Io.Dma,
  Graphics.RangeAllocator,
  Graphics.MemoryManager,
  Graphics.HandleTables,
  Graphics.KmsState,
  Graphics.Fences;

const
  { TGraphicsDevice.Features. }
  GraphicsFeatureModeset = $01;
  GraphicsFeatureRender = $02;
  GraphicsFeaturePrime = $04;
  GraphicsFeatureSyncObjects = $08;
  GraphicsFeatureTimelineSyncObjects = $10;
  GraphicsFeatureAtomic = $20;

  MaximumGraphicsDevices = 16;
  GraphicsNameLength = 32;
  GraphicsDescriptionLength = 64;

  { TGraphicsIoctl.Flags. }
  IoctlRender = $01;   { allowed on a render node }
  IoctlMaster = $02;   { needs the master (modesetting) }
  IoctlModeset = $04;  { needs a modesetting device }
  IoctlLocked = $08;   { runs with the device's Lock held }

  { The client capabilities a file set (TGraphicsFile.ClientCaps bits). }
  ClientCapStereo3d = $01;
  ClientCapUniversalPlanes = $02;
  ClientCapAtomic = $04;
  ClientCapAspectRatio = $08;
  ClientCapWritebackConnectors = $10;
  ClientCapCursorPlaneHotspot = $20;

  { The bytes of events a file may have waiting (Linux's event_space). }
  MaximumEventBytes = 4096;

  MaximumConnectorModes = 48;
  MaximumEdidBytes = 512;
  MaximumKmsEncoders = 16;
  MaximumFramebufferPlanes = 4;
  { Mode objects and properties of a device (their ids). }
  MaximumPropertyEnums = 16;

  { TGraphicsBufferObject.Flags. }
  { Physically contiguous (the kernel's own framebuffers: the display
    emulation's, which the console draws in). }
  BufferContiguous = $01;
  { Made by the kernel for itself (no handle, never mapped by programs
    unless shared). }
  BufferKernel = $02;
  { A dumb buffer: linear, drawn by the processor, for scanout. }
  BufferDumb = $04;
  { In the device's own memory (a discrete GPU's VRAM), which the
    processor reaches through a BAR: no pages; DeviceMemory says where,
    the driver's AllocateDeviceMemory gives it. }
  BufferDeviceMemory = $08;

type
  PGraphicsDevice = ^TGraphicsDevice;
  PGraphicsFile = ^TGraphicsFile;
  PGraphicsBufferObject = ^TGraphicsBufferObject;
  PKmsFramebuffer = ^TKmsFramebuffer;
  PKmsBlob = ^TKmsBlob;
  PKmsProperty = ^TKmsProperty;
  PKmsCommit = ^TKmsCommit;
  PGraphicsEvent = ^TGraphicsEvent;
  PDrmModeRect = ^TDrmModeRect;
  PDrmModeModeinfo = ^TDrmModeModeinfo;

  { --- Buffer objects -------------------------------------------------------- }

  { Where a BufferDeviceMemory buffer is. }
  TGraphicsDeviceMemory = record
    { The processor's physical address of it (in a BAR): mappings into
      programs are of this range, write-combined. }
    Physical: QWord;
    { The kernel's mapping of it. }
    Kernel: PByte;
    { The device's own address of it (an AMD GPU's MC address). }
    DeviceAddress: QWord;
    { The driver's (its allocation). }
    Allocation: Pointer;
  end;

  TGraphicsBufferObject = record
    References: Int64;
    Device: PGraphicsDevice;
    Flags: LongWord;
    Size: QWord;
    PageCount: QWord;
    { The pages (system memory and GTT): PageCount physical addresses.
      Contiguous buffers have them too (one run). }
    Pages: PPhysicalAddress;
    { BufferContiguous: the run, and where the kernel reaches it. }
    ContiguousMemory: TDmaBuffer;
    { BufferDeviceMemory: where it is (Pages is nil). }
    DeviceMemory: TGraphicsDeviceMemory;
    { Where the memory manager keeps it. }
    Placed: TPlacedBuffer;
    { Its fake offset for mmap on the node (in pages; not allocated until
      first asked for). }
    MapOffset: TRangeNode;
    { The last write's fence and the fences of the jobs reading it since
      (implicit synchronization, Graphics.BufferFences), referenced. }
    WriteFence: PGraphicsFence;
    ReadFences: PPointer;
    ReadFenceCount: LongWord;
    ReadFenceCapacity: LongWord;
    { Dumb buffers: the pitch, width and height. }
    Pitch: LongWord;
    Width: LongWord;
    Height: LongWord;
    { The driver's (a virtio-gpu resource, an i915 object...). }
    DriverData: Pointer;
  end;

  { --- KMS objects ------------------------------------------------------------- }

  TKmsObjectKind = (KmsObjectCrtc, KmsObjectConnector, KmsObjectEncoder, KmsObjectPlane, KmsObjectFramebuffer,
    KmsObjectProperty, KmsObjectBlob);

  PKmsObject = ^TKmsObject;
  { The start of every mode object record. }
  TKmsObject = record
    Id: LongWord;
    Kind: TKmsObjectKind;
  end;

  { How a CRTC counts its vblanks (Graphics.KmsVblank). }
  TKmsVblank = record
    Count: QWord;
    { ClockNanoseconds of the last one. }
    Time: QWord;
    { The waiters that keep the interrupt (or the timer) on. }
    Users: LongWord;
    Enabled: Boolean;
    { A CRTC without a vblank interrupt: a timer at the mode's rate. }
    UsesTimer: Boolean;
    TimerPeriodNanoseconds: QWord;
    Timer: TTimer;
    TimerCall: TDeferredCall;
    { Events waiting for a vblank (TVblankWaiter, Graphics.KmsVblank) and
      the commit waiting for the next one. }
    PendingEvents: Pointer;
    PendingCommit: PKmsCommit;
    { The timer's state: running, and told to stop. }
    TimerRunning: Boolean;
  end;

  PKmsCrtc = ^TKmsCrtc;
  TKmsCrtc = record
    Header: TKmsObject;
    Index: LongInt;
    GammaSize: LongWord;
    Vblank: TKmsVblank;
    { The commit being carried out on it (nonblocking), else nil. }
    CommitInFlight: PKmsCommit;
    Device: PGraphicsDevice;
  end;

  PKmsPlane = ^TKmsPlane;
  TKmsPlane = record
    Header: TKmsObject;
    Index: LongInt;
    { The IN_FORMATS blob. }
    FormatsBlob: PKmsBlob;
  end;

  PKmsEncoder = ^TKmsEncoder;
  TKmsEncoder = record
    Header: TKmsObject;
    Index: LongInt;
    EncoderType: LongWord;
    PossibleCrtcs: LongWord;
    PossibleClones: LongWord;
  end;

  PKmsConnector = ^TKmsConnector;
  TKmsConnector = record
    Header: TKmsObject;
    Index: LongInt;
    ConnectorType: LongWord;
    ConnectorTypeId: LongWord;
    { DrmConnection*. }
    Status: LongWord;
    WidthMillimetres: LongWord;
    HeightMillimetres: LongWord;
    Subpixel: LongWord;
    EncoderIndex: LongInt;
    Modes: array[0..MaximumConnectorModes - 1] of TDrmModeModeinfo;
    ModeCount: LongInt;
    { The EDID, and the EDID property's blob of it (nil: none). }
    Edid: array[0..MaximumEdidBytes - 1] of Byte;
    EdidBytes: LongWord;
    EdidBlob: PKmsBlob;
  end;

  TKmsFramebuffer = record
    Header: TKmsObject;
    References: Int64;
    Device: PGraphicsDevice;
    Width: LongWord;
    Height: LongWord;
    PixelFormat: LongWord;
    Flags: LongWord;
    Buffers: array[0..MaximumFramebufferPlanes - 1] of PGraphicsBufferObject;
    Pitches: array[0..MaximumFramebufferPlanes - 1] of LongWord;
    Offsets: array[0..MaximumFramebufferPlanes - 1] of LongWord;
    Modifier: QWord;
    { The file that made it (nil: the kernel's), and the next of its. }
    Owner: PGraphicsFile;
    NextOfOwner: PKmsFramebuffer;
    { Removed by its owner (RMFB) but still shown. }
    Removed: Boolean;
    DriverData: Pointer;
  end;

  TKmsBlob = record
    Header: TKmsObject;
    References: Int64;
    Length: LongWord;
    Data: PByte;
    Owner: PGraphicsFile;
    NextOfOwner: PKmsBlob;
  end;

  TKmsPropertyEnum = record
    Value: QWord;
    Name: array[0..DrmPropNameLen - 1] of Char;
  end;

  { Which state field a standard property is. }
  TKmsPropertyRole = (KmsRoleNone, KmsRolePlaneType, KmsRoleFbId, KmsRoleCrtcId, KmsRoleSrcX, KmsRoleSrcY,
    KmsRoleSrcW, KmsRoleSrcH, KmsRoleCrtcX, KmsRoleCrtcY, KmsRoleCrtcW, KmsRoleCrtcH, KmsRoleInFenceFd,
    KmsRoleRotation, KmsRoleZpos, KmsRoleInFormats, KmsRoleDamageClips, KmsRoleHotspotX, KmsRoleHotspotY,
    KmsRoleActive, KmsRoleModeId, KmsRoleOutFencePtr, KmsRoleVrrEnabled, KmsRoleConnectorCrtcId, KmsRoleDpms,
    KmsRoleEdid, KmsRoleLinkStatus, KmsRoleNonDesktop);

  TKmsProperty = record
    Header: TKmsObject;
    Name: array[0..DrmPropNameLen - 1] of Char;
    { DrmModeProp*. }
    Flags: LongWord;
    Role: TKmsPropertyRole;
    { Range: the lowest and highest value; object: the object type. }
    Minimum: Int64;
    Maximum: Int64;
    ObjectType: LongWord;
    Enums: array[0..MaximumPropertyEnums - 1] of TKmsPropertyEnum;
    EnumCount: LongInt;
  end;

  { --- Commits --------------------------------------------------------------- }

  { One KMS commit, from the ioctl to its completion. }
  TKmsCommit = record
    Device: PGraphicsDevice;
    File_: PGraphicsFile;
    { The state the commit makes (whole device; Changed marks what it
      touches), and the one it starts from. }
    State: TKmsState;
    Previous: TKmsState;
    Flags: LongWord;
    { The CRTCs it touches, as bits. }
    Crtcs: LongWord;
    { CRTCs still to see the vblank that shows the commit. }
    CrtcsPending: LongWord;
    { Signalled once the commit shows (a waiter of a blocking commit). }
    Done: TEvent;
    DoneSignaled: Boolean;
    References: Int64;
    { The fence an OUT_FENCE_PTR sync file gets. }
    OutFence: PGraphicsFence;
    { The flip completion event of each CRTC that asked for one (its room
      promised in File_'s events). }
    Events: array[0..MaximumKmsCrtcs - 1] of PGraphicsEvent;
    Next: PKmsCommit;
  end;

  { --- The driver -------------------------------------------------------------- }

  { An ioctl handler: works on Data, the kernel's copy of the record. Returns
    ErrorNone or an Abi error. }
  TGraphicsIoctlHandler = function(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;

  TGraphicsIoctl = record
    { The full ioctl number (Linux's: direction, size, type, number). }
    Code: QWord;
    Handler: TGraphicsIoctlHandler;
    Flags: LongWord;
  end;
  PGraphicsIoctl = ^TGraphicsIoctl;

  { What a driver gives (docs/Graphics.md, "How drivers plug in"); nil
    entries mean nothing to do, or unsupported. }
  TGraphicsDriverOperations = record
    { Per-file state (contexts, address spaces). }
    OpenFile: function(Device: PGraphicsDevice; File_: PGraphicsFile): LongInt;
    CloseFile: procedure(Device: PGraphicsDevice; File_: PGraphicsFile);
    { The driver's side of a new buffer object (its pages are there) and
      of one going. }
    CreateBuffer: function(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject): LongInt;
    DestroyBuffer: procedure(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject);
    { Moves a buffer between memory domains (Graphics.MemoryManager). }
    MoveBuffer: TMoveBufferRoutine;
    { The device memory of a BufferDeviceMemory buffer (Size bytes: it
      sets Buffer^.DeviceMemory), and giving it back. }
    AllocateDeviceMemory: function(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject): LongInt;
    FreeDeviceMemory: procedure(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject);
    { mmap of Length bytes from Inside of a buffer by its fake offset of
      kind Kind (TGraphicsDevice.MapOffsetKinds): the device memory
      (Physical) or the pages (Pages) and how the processor caches them;
      ErrorNone or an Abi error. nil: the pages write-back, device memory
      write-combined. }
    MapBuffer: function(Device: PGraphicsDevice; Buffer: PGraphicsBufferObject; Kind: LongWord;
      Inside, Length: QWord; out Physical: QWord; out Pages: Pointer;
      out WriteCombining, Uncached: Boolean): LongInt;
    { Its ioctls (DrmCommandBase + n). }
    Ioctls: PGraphicsIoctl;
    IoctlCount: LongInt;
    { GET_CAP answers of its own; False: not one of its. }
    GetCapability: function(Device: PGraphicsDevice; Capability: QWord; out Value: QWord): Boolean;
    { KMS: checks a proposed state after the core's checks (ErrorNone or
      an Abi error), and carries one out. The commit's State is the new
      state, Previous the old one. Commit returns when the hardware has
      been told; the core finishes the commit at the next vblank. }
    AtomicCheck: function(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
    AtomicCommit: function(Device: PGraphicsDevice; Commit: PKmsCommit): LongInt;
    { Damage on a framebuffer that is shown (DIRTYFB; FB_DAMAGE_CLIPS):
      virtual hardware copies those rectangles. Clips nil: all of it. }
    DirtyFramebuffer: function(Device: PGraphicsDevice; Framebuffer: PKmsFramebuffer; Clips: PDrmModeRect;
      ClipCount: LongWord): LongInt;
    { KMS: the vblank interrupt of a CRTC on and off (nil: the core uses a
      timer at the mode's rate). }
    EnableVblank: function(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
    DisableVblank: procedure(Device: PGraphicsDevice; Crtc: LongInt);
    { KMS: whether what the last commit wrote for a CRTC has reached the
      screen (double-buffered registers latch at a vblank; a commit made
      just after one shows at the next), asked at each vblank while a
      commit waits; False keeps it waiting for the next vblank. nil: the
      first vblank shows it. Dispatch level, VblankLock held. }
    CommitLatched: function(Device: PGraphicsDevice; Crtc: LongInt): Boolean;
    { Power. }
    Suspend: procedure(Device: PGraphicsDevice);
    Resume: procedure(Device: PGraphicsDevice);
  end;
  PGraphicsDriverOperations = ^TGraphicsDriverOperations;

  TGraphicsBusIdentity = record
    { DrmNodeBus*. }
    Bus: LongWord;
    PciDomain: LongWord;
    PciBus: Byte;
    PciDevice: Byte;
    PciFunction: Byte;
    PciRevision: Byte;
    VendorId: Word;
    DeviceId: Word;
    SubvendorId: Word;
    SubdeviceId: Word;
  end;

  { The KMS side of a device. }
  TKmsDevice = record
    Description: TKmsDescription;
    { The state shown (or being shown). }
    State: TKmsState;
    Crtcs: array[0..MaximumKmsCrtcs - 1] of TKmsCrtc;
    Planes: array[0..MaximumKmsPlanes - 1] of TKmsPlane;
    Encoders: array[0..MaximumKmsEncoders - 1] of TKmsEncoder;
    EncoderCount: LongInt;
    Connectors: array[0..MaximumKmsConnectors - 1] of TKmsConnector;
    { Every mode object by id. }
    Objects: THandleTable;
    { The standard properties by role. }
    Properties: array[TKmsPropertyRole] of PKmsProperty;
    MinimumWidth: LongWord;
    MaximumWidth: LongWord;
    MinimumHeight: LongWord;
    MaximumHeight: LongWord;
    CursorWidth: LongWord;
    CursorHeight: LongWord;
    PreferredDepth: LongWord;
    PreferShadow: Boolean;
    { What a dumb buffer's lines are aligned to (bytes; virtual hardware
      that copies by the width wants 1). }
    DumbPitchAlignment: LongWord;
    { Scanout needs the device's own memory (a discrete GPU): dumb
      buffers and the display emulation's framebuffers are made there
      (BufferDeviceMemory). }
    ScanoutInDeviceMemory: Boolean;
    { Scanout reads one physically contiguous run (a display engine with
      no page tables of its own, the Raspberry Pi's HVS): dumb buffers
      are made contiguous (BufferContiguous), as the display
      emulation's are. }
    ScanoutContiguous: Boolean;
    AsyncPageFlip: Boolean;
    { A display emulation of the kernel's (Graphics.DisplayEmulation) and
      its state, committed again when the master lets go. }
    Emulation: Pointer;
  end;

  TGraphicsDevice = record
    Name: array[0..GraphicsNameLength - 1] of Char;
    { The driver's name in the graphics options (Drivers.GraphicsOptions:
      gpu.disable=, gpu.only=), shown with its displays. }
    DriverOptionName: PChar;
    Date: array[0..GraphicsNameLength - 1] of Char;
    Description: array[0..GraphicsDescriptionLength - 1] of Char;
    VersionMajor: LongInt;
    VersionMinor: LongInt;
    VersionPatchlevel: LongInt;
    Features: LongWord;
    BusIdentity: TGraphicsBusIdentity;
    { How the device reaches memory (contiguous buffers are allocated
      for it, pages translated). }
    Dma: TDmaAttributes;
    Operations: PGraphicsDriverOperations;
    { The driver's. }
    Context: Pointer;
    Minor: LongInt;
    PrimaryNode: PDeviceObject;
    RenderNode: PDeviceObject;
    Lock: TMutex;
    Master: PGraphicsFile;
    Files: PGraphicsFile;
    FileCount: LongWord;
    BufferLock: TMutex;
    Memory: TGraphicsMemoryManager;
    { Fake mmap offsets, in pages. }
    MapOffsets: TRangeAllocator;
    { How many fake offsets a buffer has, one after the other (the
      driver's kinds of mapping, i915's mmap types); 0 means 1. }
    MapOffsetKinds: LongWord;
    BufferCount: QWord;
    BufferBytes: QWord;
    Kms: TKmsDevice;
    { Timelines for the KMS commits' out-fences. }
    CommitFenceContext: QWord;
    CommitFenceSequence: QWord;
    { Guards every CRTC's vblank record and the finished commits (vblank
      handling runs at dispatch level). }
    VblankLock: TSpinLock;
    { Commits that have shown, for the device's commit thread to let go
      of what they replaced (at passive level). }
    FinishedCommits: PKmsCommit;
    CommitWork: TEvent;
    { Signalled at every vblank of any CRTC (WAIT_VBLANK waits on it). }
    VblankSeen: TEvent;
    Suspended: Boolean;
    { Its driver stops (Graphics.DeviceUnplug, Linux's drm_dev_unplug):
      no call reaches it any more and its files are husks. }
    Unplugged: Boolean;
    { The device node whose driver registered it, and whether a lit
      CRTC holds that node up (runtime power: a display on). }
    OwnerNode: LongWord;
    DisplaysLitHeld: Boolean;
    { The commit thread is told to end, and has. }
    CommitsStopping: Boolean;
    CommitThreadEnded: TEvent;
    { Device memory programs may map by physical address (a BAR the
      driver hands out ranges of; 0 bytes: none): pointed elsewhere when
      the device is unplugged. }
    ApertureBase: QWord;
    ApertureBytes: QWord;
  end;

  { --- Files -------------------------------------------------------------- }

  TGraphicsNodeKind = (GraphicsNodePrimary, GraphicsNodeRender);

  TGraphicsEvent = record
    Next: PGraphicsEvent;
    { The bytes read (a TDrmEventVblank or the like). }
    Length: LongWord;
    Data: array[0..47] of Byte;
  end;

  TGraphicsFile = record
    Device: PGraphicsDevice;
    Node: TGraphicsNodeKind;
    OpenFile: PDeviceFile;
    Lock: TMutex;
    Buffers: THandleTable;
    SyncObjects: THandleTable;
    ClientCaps: LongWord;
    IsMaster: Boolean;
    { Events waiting to be read, oldest first, and their bytes. }
    EventLock: TSpinLock;
    FirstEvent: PGraphicsEvent;
    LastEvent: PGraphicsEvent;
    EventBytes: LongWord;
    { Bytes promised to events asked for and not queued yet. }
    EventBytesReserved: LongWord;
    { Signalled while events wait (the device file's ReadyEvent). }
    Ready: TEvent;
    Framebuffers: PKmsFramebuffer;
    Blobs: PKmsBlob;
    { The driver's per-file state. }
    DriverData: Pointer;
    { Its device was unplugged: everything of it let go, the record kept
      until the program closes it (ErrorNoDevice to all else). }
    Husk: Boolean;
    Previous: PGraphicsFile;
    Next: PGraphicsFile;
  end;

implementation

end.
