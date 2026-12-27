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
  The Intel driver's records (docs/architecture/intel-graphics.md, "The Intel driver"): the
  device with its registers, GGTT, video BIOS table and pipes, and the
  driver's side of a buffer object. The framework's device record is
  inside the driver's, so either reaches the other.
}
unit Drivers.IntelGpuState;

{$mode objfpc}

interface

uses
  Abi.Graphics,
  Kernel.Mutex,
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Events,
  Io.Pci,
  Io.Dma,
  Graphics.RangeAllocator,
  Graphics.Types,
  Drivers.IntelPlatforms,
  Drivers.IntelMmio,
  Drivers.IntelStolen,
  Drivers.IntelVbt,
  Drivers.IntelGtTopology,
  Drivers.IntelEngineTypes,
  Drivers.IntelVmBindings,
  Drivers.IntelCacheRules,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelGen9State;

const
  { The GPU addresses kept for the GuC at the GGTT's top (Linux's
    GUC_GGTT_TOP), unused until the GuC is. }
  IntelGgttGucTop = QWord($FEE00000);
  { Scanout surfaces are aligned so in the GGTT (linear and X-tiled). }
  IntelScanoutAlignment = 256 * 1024;
  IntelCursorAlignment = 4096;
  IntelCursorSize = 64;
  MaximumIntelEngineMap = 8;

type
  { The GT's power domains forcewake holds awake (intel_uncore.c's
    FW_DOMAIN_ID_*): render, the GT's common part, the media boxes
    (Gen11+), and Gen9's one media domain. }
  TIntelForcewakeDomain = (ForcewakeRender, ForcewakeGt, ForcewakeVideo0, ForcewakeVideo2,
    ForcewakeVideoEnhancement0, ForcewakeMedia);
  TIntelForcewakeDomains = set of TIntelForcewakeDomain;

  TIntelGgtt = record
    { The entries (BAR 0 + 8 MiB), one per 4 KiB of GPU addresses. }
    Entries: PQWord;
    EntryCount: QWord;
    { GPU addresses, in bytes. }
    Allocator: TRangeAllocator;
    Lock: TMutex;
    { The page unused entries point at. }
    Scratch: TDmaBuffer;
    { The firmware's framebuffer while a plane may still show it, and the
      GuC's top. }
    FirmwareFramebuffer: TRangeNode;
    FirmwareFramebufferKept: Boolean;
    GucTop: TRangeNode;
  end;

  { What the firmware left lit on a pipe, read back. }
  TIntelPipeReadout = record
    Lit: Boolean;
    { The transcoder feeding the port (the pipe's own, or
      IntelTranscoderEdp on display 9 to 11). }
    Transcoder: LongInt;
    { The DDI port feeding it (port A = 0) and how (DdiMode*), bits per
      colour, DP lanes. }
    Port: LongInt;
    DdiMode: LongWord;
    BitsPerColour: LongWord;
    LaneCount: LongWord;
    DdiFunction: LongWord;
    Mode: TDrmModeModeinfo;
    { How the clock was found: 'EDID', 'VBT', 'measured'. }
    ClockSource: PChar;
    { The pipe's source size (differs from the mode when a scaler
      stretches it). }
    SourceWidth: LongWord;
    SourceHeight: LongWord;
    Scaled: Boolean;
    { Display 9/10: the first commit shows the mode unscaled
      (Drivers.IntelPipeUnscale), with these plane 1 watermarks. }
    Unscale: Boolean;
    UnscaledWatermarks: array[0..7] of LongWord;
    UnscaledTransition: LongWord;
    { Plane 1 as the firmware left it. }
    PlaneControl: LongWord;
    { PLANE_CTL's format as display 11's five bits (27:23) read it. }
    PlaneFormat: LongWord;
    PlaneColorControl: LongWord;
    PlaneSurface: LongWord;
    PlaneStrideBytes: LongWord;
    PlaneWidth: LongWord;
    PlaneHeight: LongWord;
    PlaneBufferStart: LongWord;
    PlaneBufferEnd: LongWord;
    CursorBufferStart: LongWord;
    CursorBufferEnd: LongWord;
    CursorWatermark0: LongWord;
  end;

  TIntelPipe = record
    Readout: TIntelPipeReadout;
    { The KMS objects (indices) this pipe is, -1 if none. }
    Crtc: LongInt;
    PrimaryPlane: LongInt;
    CursorPlane: LongInt;
    Connector: LongInt;
    { The surface last written to PLANE_SURF, waited for in PLANE_SURFLIVE
      before a commit counts as shown (0: nothing waited for). }
    ExpectedSurface: LongWord;
    ExpectedCursor: LongWord;
    { Vblanks the commit has waited for its surface (given up after a
      few, logged once). }
    LatchWaits: LongInt;
    LatchGiveUpLogged: Boolean;
    { The framebuffer the primary plane shows and from where (the KMS
      state holds its reference; its buffer is bound in the GGTT). }
    ShownFramebuffer: PKmsFramebuffer;
    ShownSourceX: LongWord;
    ShownSourceY: LongWord;
    { Plane 1's size as the firmware left it (the unscale makes the
      readout's the mode's): what the stop shows its framebuffer at. }
    FirmwarePlaneWidth: LongWord;
    FirmwarePlaneHeight: LongWord;
    PlaneOn: Boolean;
    CursorOn: Boolean;
    { Vblank interrupts wanted. }
    VblankEnabled: Boolean;
  end;

  PIntelGpu = ^TIntelGpu;
  TIntelGpu = record
    Graphics: TGraphicsDevice;
    Pci: PPciDevice;
    PciIndex: LongInt;
    Facts: TIntelPlatformFacts;
    { The caching rules' platform (from the facts: LLC or not). }
    CachePlatform: TIntelCachePlatform;
    Mmio: TIntelMmio;
    Stolen: TIntelStolenMemory;
    SouthBridge: TIntelSouthBridge;
    SouthBridgeId: Word;
    Ggtt: TIntelGgtt;
    Vbt: TIntelVbt;
    Dma: TDmaAttributes;
    Pipes: array[0..MaximumIntelPipes - 1] of TIntelPipe;
    { The options: what the driver may do. }
    DisplayAllowed: Boolean;
    ModesetAllowed: Boolean;
    CursorAllowed: Boolean;
    DmcAllowed: Boolean;
    GtAllowed: Boolean;
    DumpRegisters: Boolean;
    { intel.backlight (Gen9 LP's BXT PWM backlight as the system's). }
    BacklightAllowed: Boolean;
    EnginesAllowed: Boolean;
    SelfTestsAllowed: Boolean;
    ExeclistPairsAllowed: Boolean;
    PreemptionAllowed: Boolean;
    TimeslicingAllowed: Boolean;
    DefaultImageAllowed: Boolean;
    VideoEnginesAllowed: Boolean;
    Rc6Allowed: Boolean;
    RpsAllowed: Boolean;
    ForcewakeHeldForGood: Boolean;
    { The GT worker (Drivers.IntelGtWorker): woken for work that needs
      passive level (resets asked for by timers, contexts let go). }
    WorkerWakeup: TEvent;
    WorkerRunning: Boolean;
    WorkerEnded: TEvent;
    { The driver stops (Drivers.IntelGpuStop): its threads end (each
      signals its Ended event), and commits show the firmware's
      framebuffer on every pipe instead of turning planes off. }
    ThreadsStopping: Boolean;
    ShowFirmwarePlanes: Boolean;
    { The GT start's thread runs: the driver cannot stop until it is
      done. }
    GtStartRunning: Boolean;
    { The display audio's state (Drivers.IntelAudioPorts), nil if none. }
    AudioState: Pointer;
    { Interrupts: what the handler saw (atomic bit sets), for the
      deferred call; the pipe interrupts unmasked. }
    InterruptsConnected: Boolean;
    PendingPipeEvents: array[0..MaximumIntelPipes - 1] of PtrUInt;
    { Bit Engine^.EventBit: an engine's user interrupt or context switch
      (bank 0 bits 0-31, bank 1 bits 32-63). }
    PendingEngineEvents: PtrUInt;
    { The GT power management identity bits not yet handled (RPS). }
    PendingPmEvents: PtrUInt;
    InterruptCall: TDeferredCall;
    PipeInterruptsUnmasked: array[0..MaximumIntelPipes - 1] of LongWord;
    PipeInterruptLock: TSpinLock;
    InterruptCount: Int64;
    UnderrunCount: Int64;
    UnderrunsLogged: LongInt;
    { The firmware's framebuffer, as the boot information said (the
      aperture address the console drew at). }
    FirmwareFramebufferPhysical: QWord;
    { Where BAR 2 (the aperture, GGTT addresses seen by the processor)
      is. }
    ApertureBase: QWord;
    FirmwareEdid: array[0..127] of Byte;
    HasFirmwareEdid: Boolean;
    DmcLoaded: Boolean;
    { Broxton / Gemini Lake: the resistor calibration (GRC) the PHYs
      without the resistor copied (display->state.bxt_phy_grc). }
    BroxtonPhyGrc: LongWord;
    { Gen9 LP's mode setting, panel power and backlight. }
    Gen9: TIntelGen9Display;
    { One GMBUS transfer and one AUX transaction at a time (gmbus_mutex,
      the AUX channel's lock): the mode set, hotplug and the audio poll
      all talk to monitors. }
    GmbusLock: TMutex;
    AuxLock: TMutex;
    { Forcewake holds (Drivers.IntelForcewake). }
    ForcewakeLock: TMutex;
    ForcewakeHolds: array[TIntelForcewakeDomain] of LongInt;
    { The GT as its fuses describe it (Drivers.IntelGtIdentity). }
    GtIdentified: Boolean;
    Topology: TIntelGtTopology;
    TimestampFrequency: LongWord;
    EngineMask: LongWord;
    { Display 11-13's Type-C ports and MST (Drivers.IntelTypecDisplay),
      nil if none: its thread's wakeup and end, and the HPD pins the
      interrupt took (Type-C port bits, atomic). }
    TypecDisplay: Pointer;
    TypecWakeup: TEvent;
    TypecEnded: TEvent;
    TypecThreadStarted: Boolean;
    PendingTypecPins: PtrUInt;
    PendingTypecLong: PtrUInt;
    { The engines (Drivers.IntelEngines), started when the GT is. }
    Engines: array[0..MaximumIntelEngines - 1] of TIntelEngine;
    GtStarted: Boolean;
    { Software context ids given out (Drivers.IntelHardwareContexts). }
    NextContextId: LongWord;
    { The 'engine' health reporter (Drivers.IntelEngineReset). }
    EngineReporter: Pointer;
  end;

  { A buffer object's Intel side (TGraphicsBufferObject.DriverData). }
  PIntelBuffer = ^TIntelBuffer;
  TIntelBuffer = record
    { Where it is in the GGTT while bound (scanout). }
    GgttNode: TRangeNode;
    GgttBound: Boolean;
    { Its cache level, PAT index and cache domains
      (Drivers.IntelGemDomains), under Lock. }
    Cache: TIntelCacheState;
    Lock: TMutex;
    { What programs said of it (I915Tiling*, its stride). }
    Tiling: LongWord;
    TilingStride: LongWord;
    { The address spaces it is bound in (Drivers.IntelVmBindings). }
    VmBindings: TIntelBufferBindings;
  end;

  PIntelContext = ^TIntelContext;
  { A GEM context of a file (i915's I915_CONTEXT_PARAM_*). }
  TIntelContext = record
    InUse: Boolean;
    { The address space (0: the context's own). }
    VmId: LongWord;
    Priority: Int64;
    Recoverable: Boolean;
    Bannable: Boolean;
    NoErrorCapture: Boolean;
    Persistence: Boolean;
    { The engines map (I915_CONTEXT_PARAM_ENGINES; EngineCount 0: the
      legacy ring selectors), as engine indices (-1: an invalid slot). }
    EngineCount: LongWord;
    EngineMap: array[0..MaximumIntelEngineMap - 1] of LongInt;
    { Its address space, referenced (made at its first job when it has
      none of its own choosing), and its state on each engine. }
    Vm: PIntelVm;
    Hardware: array[0..MaximumIntelEngines - 1] of PIntelHardwareContext;
  end;

const
  MaximumIntelContexts = 64;
  MaximumIntelVms = 64;

type
  { A file's driver state (TGraphicsFile.DriverData): its contexts (id 0
    the default one) and address spaces (ids from 1). }
  PIntelFile = ^TIntelFile;
  TIntelFile = record
    Contexts: array[0..MaximumIntelContexts - 1] of TIntelContext;
    Vms: array[1..MaximumIntelVms] of PIntelVm;
  end;

{ The driver's device of a framework device. }
function IntelGpuOf(Device: PGraphicsDevice): PIntelGpu;
{ 'A' for pipe 0... (for the log). }
function PipeLetter(Pipe: LongInt): PChar;
{ 'A' for port 0 ... ; the Type-C ports' names depend on the display
  version (TC1 is port D on display 12 and 13). }
function PortName(Port: LongInt): PChar;

implementation

function IntelGpuOf(Device: PGraphicsDevice): PIntelGpu;
begin
  Result := PIntelGpu(Device^.Context);
end;

function PipeLetter(Pipe: LongInt): PChar;
const
  Letters: array[0..MaximumIntelPipes - 1] of PChar = ('A', 'B', 'C', 'D');
begin
  if (Pipe < 0) or (Pipe >= MaximumIntelPipes) then
    Exit('?');
  Result := Letters[Pipe];
end;

function PortName(Port: LongInt): PChar;
const
  Names: array[0..MaximumIntelPorts - 1] of PChar = ('A', 'B', 'C', 'D (TC1)', 'E (TC2)', 'F (TC3)', 'G (TC4)',
    'H (TC5, display 13: D)', 'I (TC6, display 13: E)');
begin
  if (Port < 0) or (Port >= MaximumIntelPorts) then
    Exit('none');
  Result := Names[Port];
end;

end.
