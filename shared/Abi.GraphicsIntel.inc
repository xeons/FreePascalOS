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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.

  The names, numbers and record layouts are those of Linux's
  include/uapi/drm/i915_drm.h:

  Copyright 2003 Tungsten Graphics, Inc., Cedar Park, Texas.
  All Rights Reserved.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the
  "Software"), to deal in the Software without restriction, including
  without limitation the rights to use, copy, modify, merge, publish,
  distribute, sub license, and/or sell copies of the Software, and to
  permit persons to whom the Software is furnished to do so, subject to
  the following conditions:

  The above copyright notice and this permission notice (including the
  next paragraph) shall be included in all copies or substantial portions
  of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS
  OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF
  MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NON-INFRINGEMENT.
  IN NO EVENT SHALL TUNGSTEN GRAPHICS AND/OR ITS SUPPLIERS BE LIABLE FOR
  ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT,
  TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE
  SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
}

{
  The i915 driver's own ioctls (Linux's i915_drm.h): the driver range
  (DrmCommandBase + n) of an i915 node, the subset Mesa's iris and ANV use
  on Gen12 (docs/architecture/intel-graphics.md, "The i915 interface served"). Included by
  the unit Abi.Graphics.
}
const
  DrmI915Getparam = $06;
  DrmI915GemBusy = $17;
  DrmI915GemCreate = $1B;
  DrmI915GemSetDomain = $1F;
  DrmI915GemSwFinish = $20;
  DrmI915GemSetTiling = $21;
  DrmI915GemGetTiling = $22;
  DrmI915GemMmapGtt = $24;
  DrmI915GemMadvise = $26;
  DrmI915GemExecbuffer2 = $29;
  DrmI915GemWait = $2C;
  DrmI915GemContextCreate = $2D;
  DrmI915GemContextDestroy = $2E;
  DrmI915GemSetCaching = $2F;
  DrmI915GemGetCaching = $30;
  DrmI915RegRead = $31;
  DrmI915GetResetStats = $32;
  DrmI915GemContextGetparam = $34;
  DrmI915GemContextSetparam = $35;
  DrmI915Query = $39;
  DrmI915GemVmCreate = $3A;
  DrmI915GemVmDestroy = $3B;
  DrmI915GemCreateExt = $3C;

  { The parameters of DrmIoctlI915Getparam. }
  I915ParamIrqActive = 1;
  I915ParamAllowBatchbuffer = 2;
  I915ParamLastDispatch = 3;
  I915ParamChipsetId = 4;
  I915ParamHasGem = 5;
  I915ParamNumFencesAvail = 6;
  I915ParamHasOverlay = 7;
  I915ParamHasPageflipping = 8;
  I915ParamHasExecbuf2 = 9;
  I915ParamHasBsd = 10;
  I915ParamHasBlt = 11;
  I915ParamHasRelaxedFencing = 12;
  I915ParamHasCoherentRings = 13;
  I915ParamHasExecConstants = 14;
  I915ParamHasRelaxedDelta = 15;
  I915ParamHasGen7SolReset = 16;
  I915ParamHasLlc = 17;
  I915ParamHasAliasingPpgtt = 18;
  I915ParamHasWaitTimeout = 19;
  I915ParamHasSemaphores = 20;
  I915ParamHasPrimeVmapFlush = 21;
  I915ParamHasVebox = 22;
  I915ParamHasSecureBatches = 23;
  I915ParamHasPinnedBatches = 24;
  I915ParamHasExecNoReloc = 25;
  I915ParamHasExecHandleLut = 26;
  I915ParamHasWt = 27;
  I915ParamCmdParserVersion = 28;
  I915ParamHasCoherentPhysGtt = 29;
  I915ParamMmapVersion = 30;
  I915ParamHasBsd2 = 31;
  I915ParamRevision = 32;
  I915ParamSubsliceTotal = 33;
  I915ParamEuTotal = 34;
  I915ParamHasGpuReset = 35;
  I915ParamHasResourceStreamer = 36;
  I915ParamHasExecSoftpin = 37;
  I915ParamHasPooledEu = 38;
  I915ParamMinEuInPool = 39;
  I915ParamMmapGttVersion = 40;
  I915ParamHasScheduler = 41;
  I915ParamHucStatus = 42;
  I915ParamHasExecAsync = 43;
  I915ParamHasExecFence = 44;
  I915ParamHasExecCapture = 45;
  I915ParamSliceMask = 46;
  I915ParamSubsliceMask = 47;
  I915ParamHasExecBatchFirst = 48;
  I915ParamHasExecFenceArray = 49;
  I915ParamHasContextIsolation = 50;
  I915ParamCsTimestampFrequency = 51;
  I915ParamMmapGttCoherent = 52;
  I915ParamHasExecSubmitFence = 53;
  I915ParamPerfRevision = 54;
  I915ParamHasExecTimelineFences = 55;
  I915ParamHasUserptrProbe = 56;
  I915ParamOaTimestampFrequency = 57;
  I915ParamPxpStatus = 58;
  I915ParamHasContextFreqHint = 59;

  { DrmI915GemMmapOffset's flags. }
  I915MmapOffsetGtt = 0;
  I915MmapOffsetWc = 1;
  I915MmapOffsetWb = 2;
  I915MmapOffsetUc = 3;
  I915MmapOffsetFixed = 4;

  I915GemDomainCpu = $00000001;
  I915GemDomainRender = $00000002;
  I915GemDomainSampler = $00000004;
  I915GemDomainCommand = $00000008;
  I915GemDomainInstruction = $00000010;
  I915GemDomainVertex = $00000020;
  I915GemDomainGtt = $00000040;
  I915GemDomainWc = $00000080;

  { TDrmI915GemExecObject2.Flags. }
  ExecObjectNeedsFence = $01;
  ExecObjectNeedsGtt = $02;
  ExecObjectWrite = $04;
  ExecObjectSupports48bAddress = $08;
  ExecObjectPinned = $10;
  ExecObjectPadToSize = $20;
  ExecObjectAsync = $40;
  ExecObjectCapture = $80;

  I915ExecFenceWait = $01;
  I915ExecFenceSignal = $02;
  DrmI915GemExecbufferExtTimelineFences = 0;

  { TDrmI915GemExecbuffer2.Flags. }
  I915ExecRingMask = $3F;
  I915ExecDefault = 0;
  I915ExecRender = 1;
  I915ExecBsd = 2;
  I915ExecBlt = 3;
  I915ExecVebox = 4;
  I915ExecGen7SolReset = $100;
  I915ExecSecure = $200;
  I915ExecIsPinned = $400;
  I915ExecNoReloc = $800;
  I915ExecHandleLut = $1000;
  I915ExecBsdShift = 13;
  I915ExecResourceStreamer = $8000;
  I915ExecFenceIn = $10000;
  I915ExecFenceOut = $20000;
  I915ExecBatchFirst = $40000;
  I915ExecFenceArray = $80000;
  I915ExecFenceSubmit = $100000;
  I915ExecUseExtensions = $200000;
  I915ExecContextIdMask = $FFFFFFFF;

  I915CachingNone = 0;
  I915CachingCached = 1;
  I915CachingDisplay = 2;
  I915TilingNone = 0;
  I915TilingX = 1;
  I915TilingY = 2;
  I915Bit6SwizzleNone = 0;
  I915MadvWillneed = 0;
  I915MadvDontneed = 1;

  I915ContextCreateFlagsUseExtensions = $01;
  I915ContextCreateFlagsSingleTimeline = $02;
  I915ContextCreateExtSetparam = 0;
  I915ContextParamBanPeriod = $1;
  I915ContextParamNoZeromap = $2;
  I915ContextParamGttSize = $3;
  I915ContextParamNoErrorCapture = $4;
  I915ContextParamBannable = $5;
  I915ContextParamPriority = $6;
  I915ContextParamSseu = $7;
  I915ContextParamRecoverable = $8;
  I915ContextParamVm = $9;
  I915ContextParamEngines = $A;
  I915ContextParamPersistence = $B;
  I915ContextParamRingsize = $C;
  I915ContextParamProtectedContent = $D;
  I915ContextParamLowLatency = $E;

  { The engine classes (enum drm_i915_gem_engine_class). }
  I915EngineClassRender = 0;
  I915EngineClassCopy = 1;
  I915EngineClassVideo = 2;
  I915EngineClassVideoEnhance = 3;
  I915EngineClassCompute = 4;
  I915EngineInfoHasLogicalInstance = $01;

  I915MemoryClassSystem = 0;
  I915MemoryClassDevice = 1;

  DrmI915QueryTopologyInfo = 1;
  DrmI915QueryEngineInfo = 2;
  DrmI915QueryPerfConfig = 3;
  DrmI915QueryMemoryRegions = 4;
  DrmI915QueryHwconfigBlob = 5;
  DrmI915QueryGeometrySubslices = 6;
  DrmI915QueryGucSubmissionVersion = 7;

  I915GemCreateExtFlagNeedsCpuAccess = $01;
  I915GemCreateExtMemoryRegions = 0;
  I915GemCreateExtProtectedContent = 1;
  I915GemCreateExtSetPat = 2;

  DrmIoctlI915Getparam = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915Getparam);
  DrmIoctlI915GemBusy = DrmIoctlDirectionReadWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemBusy);
  DrmIoctlI915GemCreate = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemCreate);
  DrmIoctlI915GemSetDomain = DrmIoctlDirectionWrite or (12 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemSetDomain);
  DrmIoctlI915GemSwFinish = DrmIoctlDirectionWrite or (4 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemSwFinish);
  DrmIoctlI915GemSetTiling = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemSetTiling);
  DrmIoctlI915GemGetTiling = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemGetTiling);
  DrmIoctlI915GemMmapOffset = DrmIoctlDirectionReadWrite or (32 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemMmapGtt);
  DrmIoctlI915GemMadvise = DrmIoctlDirectionReadWrite or (12 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemMadvise);
  DrmIoctlI915GemExecbuffer2 = DrmIoctlDirectionWrite or (64 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemExecbuffer2);
  DrmIoctlI915GemExecbuffer2Wr = DrmIoctlDirectionReadWrite or (64 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemExecbuffer2);
  DrmIoctlI915GemWait = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemWait);
  DrmIoctlI915GemContextCreateExt = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemContextCreate);
  DrmIoctlI915GemContextDestroy = DrmIoctlDirectionWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemContextDestroy);
  DrmIoctlI915GemSetCaching = DrmIoctlDirectionWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemSetCaching);
  DrmIoctlI915GemGetCaching = DrmIoctlDirectionReadWrite or (8 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemGetCaching);
  DrmIoctlI915RegRead = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915RegRead);
  DrmIoctlI915GetResetStats = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GetResetStats);
  DrmIoctlI915GemContextGetparam = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemContextGetparam);
  DrmIoctlI915GemContextSetparam = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemContextSetparam);
  DrmIoctlI915Query = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915Query);
  DrmIoctlI915GemVmCreate = DrmIoctlDirectionReadWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemVmCreate);
  DrmIoctlI915GemVmDestroy = DrmIoctlDirectionWrite or (16 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemVmDestroy);
  DrmIoctlI915GemCreateExt = DrmIoctlDirectionReadWrite or (24 shl DrmIoctlSizeShift) or DrmIoctlType or
    (DrmCommandBase + DrmI915GemCreateExt);

type
  { The head of every extension record (chained by NextExtension). }
  TI915UserExtension = record
    NextExtension: QWord;
    Name: LongWord;
    Flags: LongWord;
    Rsvd: array[0..3] of LongWord;
  end;

  TI915EngineClassInstance = record
    EngineClass: Word;
    EngineInstance: Word;
  end;

  TDrmI915Getparam = record
    Param: LongInt;
    { The address of an int the value is written to. }
    Value: QWord;
  end;

  TDrmI915GemCreate = record
    Size: QWord;
    Handle: LongWord;
    Pad: LongWord;
  end;

  TDrmI915GemCreateExt = record
    Size: QWord;
    Handle: LongWord;
    Flags: LongWord;
    Extensions: QWord;
  end;

  TDrmI915GemMemoryClassInstance = record
    MemoryClass: Word;
    MemoryInstance: Word;
  end;

  TDrmI915GemCreateExtMemoryRegions = record
    Base: TI915UserExtension;
    Pad: LongWord;
    NumRegions: LongWord;
    Regions: QWord;
  end;

  TDrmI915GemMmapOffset = record
    Handle: LongWord;
    Pad: LongWord;
    Offset: QWord;
    Flags: QWord;
    Extensions: QWord;
  end;

  TDrmI915GemSetDomain = record
    Handle: LongWord;
    ReadDomains: LongWord;
    WriteDomain: LongWord;
  end;

  TDrmI915GemExecObject2 = record
    Handle: LongWord;
    RelocationCount: LongWord;
    RelocsPtr: QWord;
    Alignment: QWord;
    Offset: QWord;
    Flags: QWord;
    Rsvd1: QWord;
    Rsvd2: QWord;
  end;

  TDrmI915GemExecFence = record
    Handle: LongWord;
    Flags: LongWord;
  end;

  TDrmI915GemExecbufferExtTimelineFences = record
    Base: TI915UserExtension;
    FenceCount: QWord;
    HandlesPtr: QWord;
    ValuesPtr: QWord;
  end;

  TDrmI915GemExecbuffer2 = record
    BuffersPtr: QWord;
    BufferCount: LongWord;
    BatchStartOffset: LongWord;
    BatchLen: LongWord;
    Dr1: LongWord;
    Dr4: LongWord;
    NumCliprects: LongWord;
    CliprectsPtr: QWord;
    Flags: QWord;
    Rsvd1: QWord;
    Rsvd2: QWord;
  end;

  TDrmI915GemBusy = record
    Handle: LongWord;
    Busy: LongWord;
  end;

  TDrmI915GemSwFinish = record
    Handle: LongWord;
  end;

  TDrmI915GemCaching = record
    Handle: LongWord;
    Caching: LongWord;
  end;

  TDrmI915GemSetTiling = record
    Handle: LongWord;
    TilingMode: LongWord;
    Stride: LongWord;
    SwizzleMode: LongWord;
  end;

  TDrmI915GemGetTiling = record
    Handle: LongWord;
    TilingMode: LongWord;
    SwizzleMode: LongWord;
    PhysSwizzleMode: LongWord;
  end;

  TDrmI915GemMadvise = record
    Handle: LongWord;
    Madv: LongWord;
    Retained: LongWord;
  end;

  TDrmI915GemWait = record
    BoHandle: LongWord;
    Flags: LongWord;
    TimeoutNs: Int64;
  end;

  TDrmI915GemContextCreateExt = record
    CtxId: LongWord;
    Flags: LongWord;
    Extensions: QWord;
  end;

  TDrmI915GemContextParam = record
    CtxId: LongWord;
    Size: LongWord;
    Param: QWord;
    Value: QWord;
  end;

  TDrmI915GemContextCreateExtSetparam = record
    Base: TI915UserExtension;
    Param: TDrmI915GemContextParam;
  end;

  TDrmI915GemContextDestroy = record
    CtxId: LongWord;
    Pad: LongWord;
  end;

  TDrmI915GemVmControl = record
    Extensions: QWord;
    Flags: LongWord;
    VmId: LongWord;
  end;

  TDrmI915RegRead = record
    Offset: QWord;
    Val: QWord;
  end;

  TDrmI915ResetStats = record
    CtxId: LongWord;
    Flags: LongWord;
    ResetCount: LongWord;
    BatchActive: LongWord;
    BatchPending: LongWord;
    Pad: LongWord;
  end;

  TDrmI915QueryItem = record
    QueryId: QWord;
    Length: LongInt;
    Flags: LongWord;
    DataPtr: QWord;
  end;

  TDrmI915Query = record
    NumItems: LongWord;
    Flags: LongWord;
    ItemsPtr: QWord;
  end;

  { Followed by the slice, subslice and EU masks (Data). }
  TDrmI915QueryTopologyInfo = record
    Flags: Word;
    MaxSlices: Word;
    MaxSubslices: Word;
    MaxEusPerSubslice: Word;
    SubsliceOffset: Word;
    SubsliceStride: Word;
    EuOffset: Word;
    EuStride: Word;
  end;

  TDrmI915EngineInfo = record
    Engine: TI915EngineClassInstance;
    Rsvd0: LongWord;
    Flags: QWord;
    Capabilities: QWord;
    LogicalInstance: Word;
    Rsvd1: array[0..2] of Word;
    Rsvd2: array[0..2] of QWord;
  end;

  { Followed by NumEngines TDrmI915EngineInfo. }
  TDrmI915QueryEngineInfo = record
    NumEngines: LongWord;
    Rsvd: array[0..2] of LongWord;
  end;

  TDrmI915MemoryRegionInfo = record
    Region: TDrmI915GemMemoryClassInstance;
    Rsvd0: LongWord;
    ProbedSize: QWord;
    UnallocatedSize: QWord;
    { Linux's union of these with the CPU-visible sizes of device memory
      (its first two), which system memory does not have. }
    Rsvd1: array[0..7] of QWord;
  end;

  { Followed by NumRegions TDrmI915MemoryRegionInfo. }
  TDrmI915QueryMemoryRegions = record
    NumRegions: LongWord;
    Rsvd: array[0..2] of LongWord;
  end;
