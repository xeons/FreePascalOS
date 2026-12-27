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

  What execbuffer accepts follows Linux's
  drivers/gpu/drm/i915/gem/i915_gem_execbuffer.c (the flags, softpinned
  objects, the batch's place, the fence array, the timeline fences
  extension, FENCE_IN and FENCE_OUT):

  Copyright 2008, 2010 Intel Corporation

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
  DRM_IOCTL_I915_GEM_EXECBUFFER2 (docs/architecture/intel-graphics.md, "The i915 interface
  served"): a job of a context on an engine of it (the ring bits: an
  engines map index or the legacy selectors). Every object must be
  softpinned (EXEC_OBJECT_PINNED: Mesa chooses the addresses on Gen12;
  relocations are refused) and is bound at its address in the context's
  address space; the batch is the last object (the first with
  BATCH_FIRST). The job waits for each object's last writer (implicit
  synchronization, unless EXEC_OBJECT_ASYNC), the FENCE_IN sync file and
  the fence array's or timeline extension's sync objects marked WAIT; its
  finished fence becomes the written objects' last writer, goes into the
  sync objects marked SIGNAL (as a timeline point when a value is given)
  and into a FENCE_OUT sync file. Then the job goes to the engine's
  scheduler.
}
unit Drivers.IntelExecbuffer;

{$mode objfpc}

interface

uses
  Graphics.Types;

function HandleExecbuffer2(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap,
  Io.Requester,
  Debug.Output,
  Graphics.Fences,
  Graphics.BufferObjects,
  Graphics.SyncObjects,
  Graphics.Sharing,
  Graphics.Scheduler,
  Graphics.BufferFences,
  Drivers.IntelGpuState,
  Drivers.IntelBuffers,
  Drivers.IntelGemDomains,
  Drivers.IntelEngineTypes,
  Drivers.IntelRingCommands,
  Drivers.IntelVmBindings,
  Drivers.IntelSubmission,
  Drivers.IntelContextIoctls,
  Drivers.IntelExecChecks,
  Drivers.IntelHardwareContexts;

const
  AddressMask = QWord($0000FFFFFFFFFFFF);
  AddressLimit = QWord(1) shl 48;
  MaximumFences = 64;
  MaximumExtensions = 4;

type
  TSignal = record
    SyncObject: PGraphicsSyncObject;
    Point: QWord;
  end;

  { What one execbuffer collects before the job is pushed. }
  TSubmission = record
    Job: PGraphicsJob;
    Signals: array[0..MaximumFences - 1] of TSignal;
    SignalCount: LongWord;
    Written: array[0..MaximumJobBuffers - 1] of Boolean;
  end;
  PSubmission = ^TSubmission;

var
  RelocationRefusalLogged: Boolean;

procedure LogOnce(var Logged: Boolean; What: PChar);
begin
  if Logged then
    Exit;
  Logged := True;
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ A sync object to wait for (Point 0: binary) or to signal. }
function AddFence(Submission: PSubmission; File_: PGraphicsFile; Handle, Flags: LongWord; Point: QWord): LongInt;
var
  SyncObject: PGraphicsSyncObject;
  Fence: PGraphicsFence;
begin
  if (Flags and not LongWord(I915ExecFenceWait or I915ExecFenceSignal)) <> 0 then
    Exit(ErrorInvalidArgument);
  SyncObject := LookupSyncObjectHandle(File_, Handle);
  if SyncObject = nil then
    Exit(ErrorNotFound);
  Result := ErrorNone;
  if (Flags and I915ExecFenceWait) <> 0 then
  begin
    Result := FindSyncObjectFence(SyncObject, Point, Fence);
    if Result = ErrorNone then
    begin
      AddJobDependency(Submission^.Job, Fence);
      DereferenceFence(Fence);
    end;
  end;
  if (Result = ErrorNone) and ((Flags and I915ExecFenceSignal) <> 0) then
  begin
    if Submission^.SignalCount = MaximumFences then
      Result := ErrorInvalidArgument
    else
    begin
      Submission^.Signals[Submission^.SignalCount].SyncObject := SyncObject;
      Submission^.Signals[Submission^.SignalCount].Point := Point;
      Inc(Submission^.SignalCount);
      Exit;
    end;
  end;
  DereferenceSyncObject(SyncObject);
end;

{ The fence array (I915_EXEC_FENCE_ARRAY): Count records at Address. }
function AddFenceArray(Submission: PSubmission; File_: PGraphicsFile; Address: QWord; Count: LongWord): LongInt;
var
  Fence: TDrmI915GemExecFence;
  Index: LongWord;
begin
  Result := ErrorNone;
  if Count > MaximumFences then
    Exit(ErrorInvalidArgument);
  for Index := 1 to Count do
  begin
    Result := CopyFromRequester(@Fence, Address + (Index - 1) * SizeOf(Fence), SizeOf(Fence));
    if Result = ErrorNone then
      Result := AddFence(Submission, File_, Fence.Handle, Fence.Flags, 0);
    if Result <> ErrorNone then
      Exit;
  end;
end;

{ The extensions (I915_EXEC_USE_EXTENSIONS): timeline fences. }
function AddExtensions(Submission: PSubmission; File_: PGraphicsFile; Address: QWord): LongInt;
var
  Extension: TDrmI915GemExecbufferExtTimelineFences;
  Fence: TDrmI915GemExecFence;
  Value: QWord;
  Index: QWord;
  Count: LongInt;
begin
  Result := ErrorNone;
  Count := 0;
  while Address <> 0 do
  begin
    Inc(Count);
    if Count > MaximumExtensions then
      Exit(ErrorInvalidArgument);
    Result := CopyFromRequester(@Extension, Address, SizeOf(Extension));
    if Result <> ErrorNone then
      Exit;
    if (Extension.Base.Name <> DrmI915GemExecbufferExtTimelineFences) or (Extension.FenceCount > MaximumFences) then
      Exit(ErrorInvalidArgument);
    Index := 0;
    while Index < Extension.FenceCount do
    begin
      Result := CopyFromRequester(@Fence, Extension.HandlesPtr + Index * SizeOf(Fence), SizeOf(Fence));
      if Result = ErrorNone then
        Result := CopyFromRequester(@Value, Extension.ValuesPtr + Index * SizeOf(Value), SizeOf(Value));
      if Result = ErrorNone then
        Result := AddFence(Submission, File_, Fence.Handle, Fence.Flags, Value);
      if Result <> ErrorNone then
        Exit;
      Inc(Index);
    end;
    Address := Extension.Base.NextExtension;
  end;
end;

{ The objects: looked up, checked, bound, their last writers waited for. }
function AddObjects(Device: PGraphicsDevice; File_: PGraphicsFile; Vm: PIntelVm; Data: PIntelJob;
  Submission: PSubmission; const Request: TDrmI915GemExecbuffer2; out BatchAddress: QWord): LongInt;
var
  Fences: array[0..MaximumBufferFences - 1] of Pointer;
  Count: LongWord;
  Fence: LongWord;
  Intel: PIntelBuffer;
  Index: Integer;
  Entry: TDrmI915GemExecObject2;
  Buffer: PGraphicsBufferObject;
  Address: QWord;
  BatchIndex: LongWord;
  BatchLength: QWord;
  Other: LongWord;
begin
  BatchAddress := 0;
  if (Request.Flags and I915ExecBatchFirst) <> 0 then
    BatchIndex := 0
  else
    BatchIndex := Request.BufferCount - 1;
  for Index := 0 to Request.BufferCount - 1 do
  begin
    Result := CopyFromRequester(@Entry, Request.BuffersPtr + QWord(Index) * SizeOf(Entry), SizeOf(Entry));
    if Result <> ErrorNone then
      Exit;
    { eb_lookup_vmas: the handle (ENOENT), then eb_validate_vma. }
    Buffer := LookupBufferHandle(File_, Entry.Handle);
    if Buffer = nil then
      Exit(ErrorNotFound);
    Data^.Buffers[Data^.BufferCount] := Buffer;
    Inc(Data^.BufferCount);
    Result := CheckIntelExecObject(Entry, True);
    if Result <> ErrorNone then
      Exit;
    { An object given twice is refused. }
    for Other := 1 to Data^.BufferCount - 1 do { unsigned-loop: BufferCount was just raised to at least 1 }
      if Data^.Buffers[Other - 1] = Buffer then
        Exit(ErrorInvalidArgument);
    if ((Entry.Flags and ExecObjectPinned) = 0) or (Entry.RelocationCount <> 0) then
    begin
      LogOnce(RelocationRefusalLogged, 'execbuffer refused: an object is not softpinned (relocations are not offered)');
      Exit(ErrorInvalidArgument);
    end;
    { The canonical address in its non-canonical form
      (gen8_noncanonical_addr). }
    Address := Entry.Offset and AddressMask;
    if Address + Buffer^.Size > AddressLimit then
      Exit(ErrorInvalidArgument);
    if Index = BatchIndex then
    begin
      Result := CheckIntelBatch(Request, (Entry.Flags and ExecObjectWrite) <> 0, Buffer^.Size, BatchLength);
      if Result <> ErrorNone then
        Exit;
    end;
    Intel := IntelBufferData(Buffer);
    if Intel = nil then
      Exit(ErrorOutOfMemory);
    { Its processor writes flushed if the GPU does not snoop them, then
      bound with its cache level's PAT index. }
    PrepareIntelBufferForGpu(Buffer, Intel);
    if not BindIntelVmBuffer(Vm, Buffer, @Intel^.VmBindings, Address, Intel^.Cache.PatIndex) then
      Exit(ErrorOutOfMemory);
    Submission^.Written[Index] := (Entry.Flags and ExecObjectWrite) <> 0;
    { Implicit synchronization: a writer waits for the last writer and the
      readers since, a reader for the last writer. }
    if (Entry.Flags and ExecObjectAsync) = 0 then
    begin
      AcquireMutex(Device^.BufferLock);
      Count := ReferenceBufferFences(Buffer, Submission^.Written[Index], @Fences[0], Length(Fences));
      ReleaseMutex(Device^.BufferLock);
      for Fence := 1 to Count do
      begin
        AddJobDependency(Submission^.Job, PGraphicsFence(Fences[Fence - 1]));
        DereferenceFence(PGraphicsFence(Fences[Fence - 1]));
      end;
    end;
    if Index = BatchIndex then
      BatchAddress := Address + Request.BatchStartOffset;
  end;
  Result := ErrorNone;
end;

{ The finished fence as each written object's last writer and each read
  one's reader (a reader that cannot be recorded counts as a writer). }
procedure MarkWritten(Device: PGraphicsDevice; Data: PIntelJob; Submission: PSubmission; Finished: PGraphicsFence);
var
  Index: LongWord;
  Buffer: PGraphicsBufferObject;
begin
  AcquireMutex(Device^.BufferLock);
  for Index := 1 to Data^.BufferCount do
  begin
    Buffer := Data^.Buffers[Index - 1];
    if Submission^.Written[Index - 1] or not AddBufferReadFence(Buffer, Finished) then
      SetBufferWriteFence(Buffer, Finished);
  end;
  ReleaseMutex(Device^.BufferLock);
  { The cache domains: the render domain for a write, the GPU's read
    domains in any case. }
  for Index := 1 to Data^.BufferCount do
    MoveIntelBufferToGpu(IntelBufferData(Data^.Buffers[Index - 1]), Submission^.Written[Index - 1]);
end;

procedure SignalSyncObjects(Submission: PSubmission; Finished: PGraphicsFence);
var
  Index: LongWord;
begin
  for Index := 1 to Submission^.SignalCount do
  begin
    if Submission^.Signals[Index - 1].Point = 0 then
      ReplaceSyncObjectFence(Submission^.Signals[Index - 1].SyncObject, Finished)
    else
      AddSyncObjectPoint(Submission^.Signals[Index - 1].SyncObject, Submission^.Signals[Index - 1].Point, Finished);
    DereferenceSyncObject(Submission^.Signals[Index - 1].SyncObject);
  end;
  Submission^.SignalCount := 0;
end;

procedure DropSignals(Submission: PSubmission);
var
  Index: LongWord;
begin
  for Index := 1 to Submission^.SignalCount do
    DereferenceSyncObject(Submission^.Signals[Index - 1].SyncObject);
  Submission^.SignalCount := 0;
end;

{ The job's commands: caches invalidated, the batch started. }
procedure WriteCommands(Data: PIntelJob; BatchAddress: QWord);
var
  Writer: TRingWriter;
begin
  BeginRingWriter(Writer, @Data^.Commands[0], Length(Data^.Commands));
  Writer.Gen9 := Data^.Context^.Engine^.Gen9;
  EmitInvalidate(Writer, Data^.Context^.Engine^.EngineClass, Data^.Context^.Engine^.AuxRegister);
  EmitBatchStart(Writer, BatchAddress);
  Data^.CommandCount := Writer.Count;
end;

function HandleExecbuffer2(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemExecbuffer2;
  Gpu: PIntelGpu;
  Hardware: PIntelHardwareContext;
  Vm: PIntelVm;
  JobData: PIntelJob;
  Submission: PSubmission;
  BatchAddress: QWord;
  Finished: PGraphicsFence;
  InFence: PGraphicsFence;
  OutHandle: Int64;
  Dependencies: LongWord;
begin
  Request := Data;
  Gpu := IntelGpuOf(Device);
  if not Gpu^.GtStarted then
    Exit(ErrorNoDevice);
  { check_buffer_count, then i915_gem_check_execbuffer. }
  if (Request^.BufferCount = 0) or (Request^.BufferCount > MaximumJobBuffers) then
    Exit(ErrorInvalidArgument);
  Result := CheckIntelExecbuffer(Request^, Gpu^.Facts.GraphicsVersion);
  if Result <> ErrorNone then
    Exit;
  Result := AcquireJobContext(Gpu, File_, LongWord(Request^.Rsvd1), LongWord(Request^.Flags),
    Hardware, Vm);
  if Result <> ErrorNone then
    Exit;
  Submission := AllocateZeroedKernelMemory(SizeOf(TSubmission));
  JobData := AllocateZeroedKernelMemory(SizeOf(TIntelJob));
  if JobData <> nil then
    JobData^.Buffers := AllocateZeroedKernelMemory(QWord(Request^.BufferCount) * SizeOf(Pointer));
  Dependencies := Request^.BufferCount + MaximumFences + 1;
  if (Submission <> nil) and (JobData <> nil) and (JobData^.Buffers <> nil) then
    Submission^.Job := CreateGraphicsJob(@Hardware^.Entity, Dependencies);
  if (Submission = nil) or (JobData = nil) or (JobData^.Buffers = nil) or (Submission^.Job = nil) then
  begin
    if JobData <> nil then
    begin
      if JobData^.Buffers <> nil then
        FreeKernelMemory(JobData^.Buffers);
      FreeKernelMemory(JobData);
    end;
    if Submission <> nil then
      FreeKernelMemory(Submission);
    DereferenceHardwareContext(Gpu, Hardware);
    DereferenceIntelVm(Vm);
    Exit(ErrorOutOfMemory);
  end;
  { From here the job owns the references (FreeIntelJob drops them). }
  JobData^.Context := Hardware;
  JobData^.Vm := Vm;
  Submission^.Job^.DriverData := JobData;
  Result := AddObjects(Device, File_, Vm, JobData, Submission, Request^, BatchAddress);
  if (Result = ErrorNone) and ((Request^.Flags and I915ExecFenceIn) <> 0) then
  begin
    InFence := ImportSyncFile(LongInt(Request^.Rsvd2 and $FFFFFFFF));
    if InFence = nil then
      Result := ErrorInvalidArgument
    else
    begin
      AddJobDependency(Submission^.Job, InFence);
      DereferenceFence(InFence);
    end;
  end;
  if (Result = ErrorNone) and ((Request^.Flags and I915ExecFenceArray) <> 0) then
    Result := AddFenceArray(Submission, File_, Request^.CliprectsPtr, Request^.NumCliprects)
  else if (Result = ErrorNone) and ((Request^.Flags and I915ExecUseExtensions) <> 0) then
    Result := AddExtensions(Submission, File_, Request^.CliprectsPtr);
  if Result <> ErrorNone then
  begin
    DropSignals(Submission);
    { Never pushed: freed here, its references with it. }
    DiscardGraphicsJob(Submission^.Job);
    FreeKernelMemory(Submission);
    Exit;
  end;
  WriteCommands(JobData, BatchAddress);
  Finished := PushGraphicsJob(Submission^.Job);
  MarkWritten(Device, JobData, Submission, Finished);
  SignalSyncObjects(Submission, Finished);
  if (Request^.Flags and I915ExecFenceOut) <> 0 then
  begin
    OutHandle := ShareFence(Finished);
    if OutHandle >= 0 then
      Request^.Rsvd2 := (Request^.Rsvd2 and $FFFFFFFF) or (QWord(OutHandle) shl 32)
    else
      Result := ErrorOutOfMemory;
  end;
  DereferenceFence(Finished);
  FreeKernelMemory(Submission);
end;

end.
