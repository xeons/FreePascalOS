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
  The Intel GT's records (docs/Graphics.md, "GT: memory, engines,
  submission"): memory the driver keeps in the GGTT for the hardware
  (status pages, context images, rings), an engine with its execlists
  state and its scheduler, and a hardware context (one GEM context on
  one engine: its image, its ring, its address space).
}
unit Drivers.IntelEngineTypes;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Kernel.Mutex,
  Memory.Layout,
  Io.Dma,
  Graphics.RangeAllocator,
  Graphics.Fences,
  Graphics.Scheduler,
  Drivers.IntelRingCommands,
  Drivers.IntelPpgtt;

const
  MaximumIntelEngines = 5;
  IntelEngineRenderIndex = 0;
  IntelEngineCopyIndex = 1;
  IntelEngineVideo0Index = 2;
  IntelEngineVideo2Index = 3;
  IntelEngineVideoEnhancementIndex = 4;
  IntelRingBytes = 32 * 1024;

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

  { One GEM context's state on one engine. }
  PIntelHardwareContext = ^TIntelHardwareContext;
  TIntelHardwareContext = record
    Engine: PIntelEngine;
    { The file's reference and one for each job of it not yet freed. }
    References: Int64;
    { Its scheduler entity was set up (the engine runs a scheduler). }
    HasEntity: Boolean;
    { The per-process status page and the register state, then the rest
      of the image. }
    State: TIntelGgttObject;
    Ring: TIntelGgttObject;
    Tail: LongWord;
    Ppgtt: PIntelPpgtt;
    { The software id in the descriptor (1..2047). }
    Id: LongWord;
    { A job of it hung (later jobs fail with ECANCELED). }
    Guilty: Boolean;
    { Its context workarounds were written into its ring. }
    WorkaroundsWritten: Boolean;
    Entity: TGraphicsSchedulerEntity;
  end;

  TIntelEngine = record
    Present: Boolean;
    Started: Boolean;
    Name: PChar;
    EngineClass: TIntelEngineClass;
    Instance: LongWord;
    Base: LongWord;
    { Its bit in GEN11_GT_INTR_DW0 (render 0, copy 15), -1 if it is in
      dword 1 (the video engines: not started yet). }
    InterruptBit: LongInt;
    ResetBit: LongWord;
    AuxRegister: LongWord;
    ContextPages: LongWord;
    StatusPage: TIntelGgttObject;
    { Execlists: the context status buffer's next entry, a submission
      not yet acknowledged. }
    Lock: TSpinLock;
    CsbHead: LongWord;
    AwaitingAcknowledgement: Boolean;
    { The engine's timeline: the last sequence number given and the job
      on the hardware (one at a time), its fence and its context. }
    FenceContext: QWord;
    Seqno: LongWord;
    RunningSeqno: LongWord;
    RunningFence: PGraphicsFence;
    RunningContext: PIntelHardwareContext;
    Scheduler: TGraphicsScheduler;
    { The kernel's own context on it (the self test). }
    KernelContext: PIntelHardwareContext;
    Resets: LongWord;
    SubmitLock: TMutex;
    Gpu: Pointer;
  end;

implementation

end.
