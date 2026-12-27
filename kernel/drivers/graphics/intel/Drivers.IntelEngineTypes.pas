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
  The Intel GT's records (docs/architecture/intel-graphics.md, "GT: memory, engines,
  submission"): memory the driver keeps in the GGTT for the hardware
  (status pages, context images, rings), an engine with its execlists
  state (the ports, the contexts with unfinished work, the timeslice and
  preemption timers) and its scheduler, and a hardware context (one GEM
  context on one engine: its image, its ring, its address space, its
  requests in flight with their own timeline and breadcrumb).
}
unit Drivers.IntelEngineTypes;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Timers,
  Kernel.DeferredCalls,
  Memory.Layout,
  Io.Dma,
  Graphics.RangeAllocator,
  Graphics.Fences,
  Graphics.Scheduler,
  Drivers.IntelRingCommands,
  Drivers.IntelContextStatus,
  Drivers.IntelExeclistPlanner,
  Drivers.IntelPpgtt;

const
  MaximumIntelEngines = 5;
  IntelEngineRenderIndex = 0;
  IntelEngineCopyIndex = 1;
  IntelEngineVideo0Index = 2;
  IntelEngineVideo2Index = 3;
  IntelEngineVideoEnhancementIndex = 4;
  IntelRingBytes = 32 * 1024;
  { Requests of one context on the engine at once (the scheduler's depth
    keeps below it). }
  ContextRequestCapacity = 32;
  { The contexts with unfinished work on an engine at once. }
  MaximumRunnableContexts = MaximumPlannedContexts;

type
  { Physically contiguous memory bound into the GGTT for the hardware. }
  TIntelGgttObject = record
    Memory: TDmaBuffer;
    Pages: PPhysicalAddress;
    PageCount: QWord;
    Node: TRangeNode;
    { Its GGTT address (Node.Allocated: made). }
    Address: LongWord;
  end;

  PIntelEngine = ^TIntelEngine;

  { One request of a context in its ring: its sequence number on the
    context's timeline, its hardware fence, where it ends in the ring. }
  TIntelRequest = record
    Seqno: LongWord;
    Fence: PGraphicsFence;
    RingEnd: LongWord;
  end;

  { One GEM context's state on one engine. }
  PIntelHardwareContext = ^TIntelHardwareContext;
  TIntelHardwareContext = record
    Engine: PIntelEngine;
    { The file's reference, one for each job of it not yet freed, and the
      engine's while the context has work or sits in a port. }
    References: Int64;
    { Its scheduler entity was set up (the engine runs a scheduler). }
    HasEntity: Boolean;
    { The per-process status page and the register state, then the rest
      of the image, then a page of the driver's (the breadcrumb). }
    State: TIntelGgttObject;
    Ring: TIntelGgttObject;
    Tail: LongWord;
    Ppgtt: PIntelPpgtt;
    { The software id in the descriptor (1..2046). }
    Id: LongWord;
    { A job of it hung (later jobs fail with ECANCELED). }
    Guilty: Boolean;
    { Its context workarounds were written into its ring (or came with
      the recorded default image). }
    WorkaroundsWritten: Boolean;
    { It was made from the engine's recorded default image. }
    FromDefaultImage: Boolean;
    Entity: TGraphicsSchedulerEntity;
    { Its timeline: fences of its own context, the last seqno given; the
      breadcrumb's GGTT address. }
    FenceContext: QWord;
    Seqno: LongWord;
    BreadcrumbAddress: LongWord;
    { The requests in its ring not yet retired (a ring buffer). }
    Requests: array[0..ContextRequestCapacity - 1] of TIntelRequest;
    RequestHead: LongWord;
    RequestCount: LongWord;
    { Where the engine has certainly finished reading its ring. }
    RingHead: LongWord;
    { Execlists: its priority (higher first), its order among equals, the
      tail last given to the engine (-1: never), whether it is among the
      engine's runnable contexts and whether the engine holds a reference
      to it. }
    Priority: LongInt;
    Order: QWord;
    SubmittedTail: Int64;
    Runnable: Boolean;
    EngineHolds: Boolean;
  end;

  TIntelEngine = record
    Present: Boolean;
    Started: Boolean;
    { It failed its self test or would not reset: never offered again. }
    Failed: Boolean;
    Name: PChar;
    EngineClass: TIntelEngineClass;
    { The instance in hardware terms (the descriptor, the CSB) and as
      programs see it (ENGINE_INFO: vcs2 is the second video engine). }
    Instance: LongWord;
    UserInstance: LongWord;
    Base: LongWord;
    { Its bit in the GT's interrupt dwords: bank 0 (render 0, copy 15) or
      bank 1 (the video boxes: VCS(n) n, VECS(n) 31 - n); EventBit is
      bank * 32 + bit, its bit in Gpu^.PendingEngineEvents. }
    InterruptBank: LongInt;
    InterruptBit: LongInt;
    EventBit: LongInt;
    ResetBit: LongWord;
    AuxRegister: LongWord;
    ContextPages: LongWord;
    { Gen9 (execlists through the ELSP, Gen8's CSB, the Gen9 context
      image and commands): its interrupt bits' shift in its bank (copy
      16), the CSB's size and write pointer's dword. }
    Gen9: Boolean;
    InterruptShift: LongWord;
    CsbEntries: LongWord;
    CsbWriteIndex: LongWord;
    { Gen9's render engine: the indirect context batch (a page, the
      L3 workaround's scratch in the next) and its length; the power
      clock state its contexts ask for. }
    IndirectContextBatch: TIntelGgttObject;
    IndirectContextBytes: LongWord;
    RenderPowerClockState: LongWord;
    StatusPage: TIntelGgttObject;
    { Execlists, under Lock (dispatch level): the CSB's next entry, the
      ports, the contexts with unfinished work, the next order given, the
      engine paused at its requests' ends (a preemption under way), a
      reset under way. }
    Lock: TSpinLock;
    CsbHead: LongWord;
    Ports: TExeclistPorts;
    Runnable: array[0..MaximumRunnableContexts - 1] of PIntelHardwareContext;
    RunnableCount: LongInt;
    NextOrder: QWord;
    Paused: Boolean;
    Resetting: Boolean;
    { Contexts the engine let go, dereferenced by the GT worker (passive
      level). }
    Released: array[0..MaximumRunnableContexts * 2 - 1] of PIntelHardwareContext;
    { The contexts the engine holds a reference to. }
    Held: array[0..MaximumRunnableContexts * 2 - 1] of PIntelHardwareContext;
    HeldCount: LongInt;
    ReleasedCount: LongInt;
    { A reset asked for at dispatch level (preemption timeout, a CSB
      event that does not fit), done by the GT worker. }
    ResetRequested: Boolean;
    ResetReason: PChar;
    { The options, and the timers. }
    PairsAllowed: Boolean;
    PreemptionAllowed: Boolean;
    TimeslicingAllowed: Boolean;
    TimesliceTimer: TTimer;
    TimesliceCall: TDeferredCall;
    TimesliceArmed: Boolean;
    PreemptTimer: TTimer;
    PreemptCall: TDeferredCall;
    PreemptArmed: Boolean;
    { Counts for the log. }
    Submissions: QWord;
    Preemptions: QWord;
    Timeslices: QWord;
    Scheduler: TGraphicsScheduler;
    SchedulerStarted: Boolean;
    { The kernel's own context on it (the self tests, the default image's
      recording). }
    KernelContext: PIntelHardwareContext;
    { The recorded default context image (ContextPages pages; nil: new
      contexts start with restore inhibited). }
    DefaultImage: PByte;
    Resets: LongWord;
    { Writing rings and resets. }
    SubmitLock: TMutex;
    Gpu: Pointer;
  end;

implementation

end.
