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

  The answers follow Linux's drivers/gpu/drm/i915/i915_getparam.c and
  i915_query.c:

  Copyright 2018 Intel Corporation

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice (including the next
  paragraph) shall be included in all copies or substantial portions of the
  Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
  LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
  FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
  IN THE SOFTWARE.
}

{
  What an i915 node says about the GPU (docs/architecture/intel-graphics.md, "The i915
  interface served"): GETPARAM's parameters, QUERY's items (the topology
  from the fuses, the engines the fuses leave, system memory as the one
  memory region; the GuC's hardware configuration blob is absent:
  ENODEV, as Linux says without the GuC) and REG_READ of the render
  engine's timestamp, the only register Linux lets programs read.
}
unit Drivers.IntelQueryIoctls;

{$mode objfpc}

interface

uses
  Graphics.Types;

function HandleGetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleQuery(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleRegRead(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Memory.Layout,
  Memory.PhysicalPages,
  Io.Requester,
  Drivers.IntelGpuState,
  Drivers.IntelGtTopology,
  Drivers.IntelGtPower,
  Drivers.IntelRingCommands,
  Drivers.IntelEngineTypes,
  Drivers.IntelEngines,
  Drivers.IntelGtIdentity,
  Drivers.IntelForcewake,
  Drivers.IntelMmio;

const
  { I915_SCHEDULER_CAP_*. }
  SchedulerCapabilityEnabled = $01;
  SchedulerCapabilityPriority = $02;
  { Linux's INTEL_PPGTT_FULL. }
  FullPpgtt = 2;
  { The render engine's timestamp (RING_TIMESTAMP of 0x2000) and the
    flag of an 8-byte read (I915_REG_READ_8B_WA). }
  RenderTimestamp = $2358;
  RenderTimestampHigh = $235C;
  EightByteRead = $1;
  MaximumQueryItems = 16;
  UserClasses: array[TIntelEngineClass] of Word = (I915EngineClassRender, I915EngineClassCopy, I915EngineClassVideo,
    I915EngineClassVideoEnhance);

function CountBits(Value: LongWord): LongInt;
begin
  Result := 0;
  while Value <> 0 do
  begin
    Inc(Result, Value and 1);
    Value := Value shr 1;
  end;
end;

{ intel_engines_has_context_isolation: the user classes whose engines
  have a default image (a context starts from a clean recorded state). }
function ContextIsolationClasses(Gpu: PIntelGpu): LongInt;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to MaximumIntelEngines - 1 do
    if IntelEngineOffered(Gpu, Index) and (Gpu^.Engines[Index].DefaultImage <> nil) then
      Result := Result or (1 shl UserClasses[Gpu^.Engines[Index].EngineClass]);
end;

{ The value of a parameter; ErrorInvalidArgument if it is not one of the
  driver's, ErrorNoDevice where i915_getparam has nothing to say. }
function ParameterValue(Gpu: PIntelGpu; Parameter: LongInt; out Value: LongInt): LongInt;
begin
  Result := ErrorNone;
  Value := 0;
  case Parameter of
    I915ParamChipsetId: Value := Gpu^.Pci^.DeviceId;
    I915ParamRevision: Value := Gpu^.Pci^.Revision;
    I915ParamHasGem, I915ParamHasExecbuf2, I915ParamHasWaitTimeout, I915ParamHasExecNoReloc,
    I915ParamHasExecHandleLut, I915ParamHasExecSoftpin, I915ParamHasExecAsync,
    I915ParamHasExecFence, I915ParamHasExecCapture, I915ParamHasExecBatchFirst, I915ParamHasExecFenceArray,
    I915ParamHasExecSubmitFence, I915ParamHasExecTimelineFences:
      Value := 1;
    I915ParamHasLlc: Value := Ord(Gpu^.Facts.HasLlc);
    { HAS_WT is HAS_EDRAM (neither the Gen12 parts nor Gen9 LP have it);
      no Gen11 or later part, nor Gen9 LP, has a coherent GGTT. }
    I915ParamHasWt, I915ParamMmapGttCoherent: Value := 0;
    I915ParamHasPooledEu: Value := Ord(Gpu^.Topology.HasPooledEu);
    I915ParamMinEuInPool: Value := LongInt(Gpu^.Topology.MinEuInPool);
    I915ParamHasBlt: Value := Ord(IntelEngineOffered(Gpu, IntelEngineCopyIndex));
    I915ParamHasBsd: Value := Ord(IntelEngineOffered(Gpu, IntelEngineVideo0Index) or
      IntelEngineOffered(Gpu, IntelEngineVideo2Index));
    I915ParamHasBsd2: Value := Ord(IntelEngineOffered(Gpu, IntelEngineVideo0Index) and
      IntelEngineOffered(Gpu, IntelEngineVideo2Index));
    I915ParamHasVebox: Value := Ord(IntelEngineOffered(Gpu, IntelEngineVideoEnhancementIndex));
    I915ParamHasAliasingPpgtt: Value := FullPpgtt;
    I915ParamMmapVersion: Value := 1;
    I915ParamMmapGttVersion: Value := 4;
    I915ParamHasScheduler: Value := SchedulerCapabilityEnabled or SchedulerCapabilityPriority;
    I915ParamHasContextIsolation: Value := ContextIsolationClasses(Gpu);
    I915ParamCsTimestampFrequency: Value := LongInt(Gpu^.TimestampFrequency);
    I915ParamSliceMask: Value := LongInt(Gpu^.Topology.SliceMask);
    { The first slice's subslices. }
    I915ParamSubsliceMask: Value := LongInt(Gpu^.Topology.SubsliceMask);
    I915ParamSubsliceTotal: Value := LongInt(Gpu^.Topology.SubsliceCount);
    I915ParamEuTotal: Value := LongInt(Gpu^.Topology.EuTotal);
    { A full reset and per-engine resets (Linux counts both). }
    I915ParamHasGpuReset: Value := 2;
    I915ParamHucStatus, I915ParamHasUserptrProbe, I915ParamCmdParserVersion,
    I915ParamPerfRevision:
      Value := 0;
    { This system's: the GT's frequencies and RC6 residency. }
    DrmFposI915ParamActualFrequency: Value := LongInt(IntelGtFrequency(Gpu, GtFrequencyActual));
    DrmFposI915ParamRequestedFrequency: Value := LongInt(IntelGtFrequency(Gpu, GtFrequencyRequested));
    DrmFposI915ParamMinimumFrequency: Value := LongInt(IntelGtFrequency(Gpu, GtFrequencyMinimum));
    DrmFposI915ParamMaximumFrequency: Value := LongInt(IntelGtFrequency(Gpu, GtFrequencyMaximum));
    DrmFposI915ParamRp0Frequency: Value := LongInt(IntelGtFrequency(Gpu, GtFrequencyRp0));
    DrmFposI915ParamRpnFrequency: Value := LongInt(IntelGtFrequency(Gpu, GtFrequencyRpn));
    DrmFposI915ParamRp1Frequency: Value := LongInt(IntelGtFrequency(Gpu, GtFrequencyRp1));
    DrmFposI915ParamRc6ResidencyMs: Value := LongInt(IntelGtFrequency(Gpu, GtRc6ResidencyMilliseconds));
  else
    Result := ErrorInvalidArgument;
  end;
  case Parameter of
    I915ParamSliceMask, I915ParamSubsliceMask, I915ParamSubsliceTotal, I915ParamEuTotal:
      if Value = 0 then
        Result := ErrorNoDevice;
  end;
end;

function HandleGetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915Getparam;
  Value: LongInt;
begin
  Request := Data;
  Result := ParameterValue(IntelGpuOf(Device), Request^.Param, Value);
  if Result <> ErrorNone then
    Exit;
  Result := CopyToRequester(Request^.Value, @Value, SizeOf(Value));
end;

{ --- QUERY ----------------------------------------------------------------- }

{ Gives Length bytes at Source for Item: its length when asked for (0),
  the copy when there is room, -EINVAL when there is not. }
function Answer(var Item: TDrmI915QueryItem; Source: Pointer; Length: LongInt): LongInt;
begin
  Result := ErrorNone;
  if Item.Length = 0 then
    Item.Length := Length
  else if Item.Length < Length then
    Item.Length := -ErrorInvalidArgument
  else
  begin
    Result := CopyToRequester(Item.DataPtr, Source, Length);
    if Result = ErrorNone then
      Item.Length := Length;
  end;
end;

function AnswerTopology(Gpu: PIntelGpu; var Item: TDrmI915QueryItem): LongInt;
var
  Buffer: array[0..63] of Byte;
begin
  { fill_topology_info: no shape known, no answer. }
  if Gpu^.Topology.MaxSlices = 0 then
  begin
    Item.Length := -ErrorNoDevice;
    Exit(ErrorNone);
  end;
  BuildTopologyQuery(Gpu^.Topology, @Buffer[0]);
  Result := Answer(Item, @Buffer[0], TopologyQueryBytes(Gpu^.Topology));
end;

function AnswerEngines(Gpu: PIntelGpu; var Item: TDrmI915QueryItem): LongInt;
type
  TEngineAnswer = record
    Header: TDrmI915QueryEngineInfo;
    Engines: array[0..4] of TDrmI915EngineInfo;
  end;
var
  Reply: TEngineAnswer;
  Index: LongInt;
  Engine: PIntelEngine;
begin
  ZeroMemory(@Reply, SizeOf(Reply));
  { The engines programs may use, numbered from 0 in each class as Linux
    numbers them (vcs2 in hardware is the second video engine). }
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not IntelEngineOffered(Gpu, Index) then
      Continue;
    Reply.Engines[Reply.Header.NumEngines].Engine.EngineClass := UserClasses[Engine^.EngineClass];
    Reply.Engines[Reply.Header.NumEngines].Engine.EngineInstance := Engine^.UserInstance;
    Reply.Engines[Reply.Header.NumEngines].Flags := I915EngineInfoHasLogicalInstance;
    Reply.Engines[Reply.Header.NumEngines].LogicalInstance := Engine^.UserInstance;
    Inc(Reply.Header.NumEngines);
  end;
  Result := Answer(Item, @Reply, SizeOf(TDrmI915QueryEngineInfo) +
    LongInt(Reply.Header.NumEngines) * SizeOf(TDrmI915EngineInfo));
end;

function AnswerMemoryRegions(var Item: TDrmI915QueryItem): LongInt;
type
  TRegionAnswer = record
    Header: TDrmI915QueryMemoryRegions;
    Region: TDrmI915MemoryRegionInfo;
  end;
var
  Reply: TRegionAnswer;
  Statistics: TPhysicalMemoryStatistics;
begin
  ZeroMemory(@Reply, SizeOf(Reply));
  GetPhysicalMemoryStatistics(Statistics);
  Reply.Header.NumRegions := 1;
  Reply.Region.Region.MemoryClass := I915MemoryClassSystem;
  Reply.Region.ProbedSize := Statistics.TotalUsablePages * PageSize;
  Reply.Region.UnallocatedSize := Statistics.FreePages * PageSize;
  Result := Answer(Item, @Reply, SizeOf(Reply));
end;

function HandleQuery(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915Query;
  Gpu: PIntelGpu;
  Index: LongWord;
  Item: TDrmI915QueryItem;
  Address: QWord;
begin
  Request := Data;
  Gpu := IntelGpuOf(Device);
  if (Request^.Flags <> 0) or (Request^.NumItems > MaximumQueryItems) then
    Exit(ErrorInvalidArgument);
  Result := ErrorNone;
  for Index := 1 to Request^.NumItems do
  begin
    Address := Request^.ItemsPtr + (Index - 1) * SizeOf(Item);
    Result := CopyFromRequester(@Item, Address, SizeOf(Item));
    if Result <> ErrorNone then
      Exit;
    if Item.Flags <> 0 then
      Item.Length := -ErrorInvalidArgument
    else
      case Item.QueryId of
        DrmI915QueryTopologyInfo: Result := AnswerTopology(Gpu, Item);
        DrmI915QueryEngineInfo: Result := AnswerEngines(Gpu, Item);
        DrmI915QueryMemoryRegions: Result := AnswerMemoryRegions(Item);
        DrmI915QueryHwconfigBlob, DrmI915QueryGeometrySubslices, DrmI915QueryGucSubmissionVersion:
          Item.Length := -ErrorNoDevice;
      else
        Item.Length := -ErrorInvalidArgument;
      end;
    if Result <> ErrorNone then
      Exit;
    Result := CopyToRequester(Address, @Item, SizeOf(Item));
    if Result <> ErrorNone then
      Exit;
  end;
end;

function HandleRegRead(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915RegRead;
  Gpu: PIntelGpu;
  Low: LongWord;
  High: LongWord;
  Again: LongWord;
begin
  Request := Data;
  Gpu := IntelGpuOf(Device);
  if (Request^.Offset and not QWord(EightByteRead)) <> RenderTimestamp then
    Exit(ErrorInvalidArgument);
  if not AcquireIntelForcewake(Gpu) then
    Exit(ErrorIo);
  { The high half read around the low one, so a carry is not torn. }
  repeat
    High := IntelRead32(Gpu^.Mmio, RenderTimestampHigh);
    Low := IntelRead32(Gpu^.Mmio, RenderTimestamp);
    Again := IntelRead32(Gpu^.Mmio, RenderTimestampHigh);
  until Again = High;
  ReleaseIntelForcewake(Gpu);
  Request^.Val := (QWord(High) shl 32) or Low;
  Result := ErrorNone;
end;

end.
