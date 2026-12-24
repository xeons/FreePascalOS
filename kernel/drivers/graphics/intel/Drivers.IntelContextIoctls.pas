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

  The parameters and their rules follow Linux's
  drivers/gpu/drm/i915/gem/i915_gem_context.c:

  Copyright 2011-2012 Intel Corporation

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
  i915 contexts and address spaces of a file (docs/architecture/intel-graphics.md, "The i915
  interface served"): GEM_CONTEXT_CREATE_EXT (with SETPARAM extensions),
  DESTROY, GETPARAM and SETPARAM, GEM_VM_CREATE and DESTROY, and
  GET_RESET_STATS. A context keeps what programs set (its address space,
  priority, recoverability, engines map) and, once it ran a job on an
  engine, its hardware context there (made by AcquireJobContext). An
  address space is a PPGTT with its bindings (Drivers.IntelVmBindings),
  shared by the contexts given it; a context without one gets its own at
  its first job. Id 0 is every file's default context. A context going
  (destroyed, or its file closed) cancels its queued jobs; the jobs on the
  hardware keep their hardware context until they are done.
}
unit Drivers.IntelContextIoctls;

{$mode objfpc}

interface

uses
  Graphics.Types,
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes,
  Drivers.IntelVmBindings;

{ The driver operations: a file's state made and freed. }
function OpenIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile): LongInt;
procedure CloseIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile);

function HandleContextCreateExt(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleContextDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleContextGetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleContextSetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleVmCreate(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleVmDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
function HandleGetResetStats(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;

{ The hardware context a job of context ContextId runs in, on the engine
  execbuffer's flags choose (the ring bits: an engines map index, or
  the legacy render, copy, BSD and VEBOX selectors), referenced for the job; and the
  context's address space (referenced too). ErrorNone, ErrorNotFound (no
  such context), ErrorInvalidArgument (no such engine), ErrorNoDevice
  (the engine is not running), ErrorCanceled (the context is guilty),
  ErrorOutOfMemory. }
function AcquireJobContext(Gpu: PIntelGpu; File_: PGraphicsFile; ContextId, Flags: LongWord;
  out Hardware: PIntelHardwareContext; out Vm: PIntelVm): LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Mutex,
  Memory.KernelHeap,
  Io.Requester,
  Graphics.Scheduler,
  Graphics.SchedulerQueues,
  Drivers.IntelHardwareContexts,
  Drivers.IntelRingCommands;

const
  { A 48-bit address space per context. }
  PpgttSize = QWord(1) shl 48;
  MaximumExtensions = 16;
  DefaultContext = 0;
  NoEngine = -1;

function FileState(File_: PGraphicsFile): PIntelFile;
begin
  Result := PIntelFile(File_^.DriverData);
end;

procedure SetDefaults(var Context: TIntelContext);
var
  Index: LongInt;
begin
  ZeroMemory(@Context, SizeOf(Context));
  Context.InUse := True;
  Context.Recoverable := True;
  Context.Bannable := True;
  Context.Persistence := True;
  for Index := 0 to MaximumIntelEngineMap - 1 do
    Context.EngineMap[Index] := NoEngine;
end;

{ What a context holds goes (its queued jobs canceled). }
procedure ReleaseContext(Gpu: PIntelGpu; var Context: TIntelContext);
var
  Index: LongInt;
  Hardware: PIntelHardwareContext;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Hardware := Context.Hardware[Index];
    if Hardware = nil then
      Continue;
    if Hardware^.HasEntity then
      DestroyGraphicsSchedulerEntity(@Hardware^.Entity);
    DereferenceHardwareContext(Gpu, Hardware);
    Context.Hardware[Index] := nil;
  end;
  DereferenceIntelVm(Context.Vm);
  Context.Vm := nil;
  Context.InUse := False;
end;

function OpenIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile): LongInt;
var
  State: PIntelFile;
begin
  State := AllocateZeroedKernelMemory(SizeOf(TIntelFile));
  if State = nil then
    Exit(ErrorOutOfMemory);
  SetDefaults(State^.Contexts[DefaultContext]);
  File_^.DriverData := State;
  Result := ErrorNone;
end;

procedure CloseIntelFile(Device: PGraphicsDevice; File_: PGraphicsFile);
var
  State: PIntelFile;
  Index: LongInt;
begin
  State := FileState(File_);
  if State = nil then
    Exit;
  for Index := 0 to MaximumIntelContexts - 1 do
    if State^.Contexts[Index].InUse then
      ReleaseContext(IntelGpuOf(Device), State^.Contexts[Index]);
  for Index := 1 to MaximumIntelVms do
    DereferenceIntelVm(State^.Vms[Index]);
  FreeKernelMemory(State);
  File_^.DriverData := nil;
end;

{ The file's context Id, or nil. File's Lock held. }
function ContextOf(State: PIntelFile; Id: LongWord): PIntelContext;
begin
  Result := nil;
  if (State <> nil) and (Id < MaximumIntelContexts) and State^.Contexts[Id].InUse then
    Result := @State^.Contexts[Id];
end;

function VmOf(State: PIntelFile; Id: QWord): PIntelVm;
begin
  Result := nil;
  if (Id >= 1) and (Id <= MaximumIntelVms) then
    Result := State^.Vms[Id];
end;

function VmIdOf(State: PIntelFile; Vm: PIntelVm): LongWord;
var
  Id: LongWord;
begin
  Result := 0;
  if Vm = nil then
    Exit;
  for Id := 1 to MaximumIntelVms do
    if State^.Vms[Id] = Vm then
      Exit(Id);
end;

{ The engine index of a class and instance (as programs number them), or
  NoEngine. }
function EngineOf(Gpu: PIntelGpu; EngineClass, Instance: Word): LongInt;
var
  Index: LongInt;
  Wanted: TIntelEngineClass;
begin
  Result := NoEngine;
  case EngineClass of
    I915EngineClassRender: Wanted := IntelRenderClass;
    I915EngineClassCopy: Wanted := IntelCopyClass;
    I915EngineClassVideo: Wanted := IntelVideoClass;
    I915EngineClassVideoEnhance: Wanted := IntelVideoEnhancementClass;
  else
    Exit;
  end;
  for Index := 0 to MaximumIntelEngines - 1 do
    if Gpu^.Engines[Index].Present and (Gpu^.Engines[Index].EngineClass = Wanted) and
       (Gpu^.Engines[Index].UserInstance = Instance) then
      Exit(Index);
end;

{ Reads an engines map (I915_CONTEXT_PARAM_ENGINES: an extensions word,
  then class/instance pairs). }
function ReadEngineMap(Gpu: PIntelGpu; var Context: TIntelContext; Address: QWord; Size: LongWord): LongInt;
var
  Count: LongWord;
  Index: LongWord;
  Engines: array[0..MaximumIntelEngineMap - 1] of TI915EngineClassInstance;
  Extensions: QWord;
begin
  if Size = 0 then
  begin
    Context.EngineCount := 0;
    Exit(ErrorNone);
  end;
  if (Size < SizeOf(QWord)) or ((Size - SizeOf(QWord)) mod SizeOf(TI915EngineClassInstance) <> 0) then
    Exit(ErrorInvalidArgument);
  Count := (Size - SizeOf(QWord)) div SizeOf(TI915EngineClassInstance);
  if Count > MaximumIntelEngineMap then
    Exit(ErrorInvalidArgument);
  Result := CopyFromRequester(@Extensions, Address, SizeOf(Extensions));
  if Result <> ErrorNone then
    Exit;
  { Load balancing and bonding extensions are not offered. }
  if Extensions <> 0 then
    Exit(ErrorNoDevice);
  if Count > 0 then
  begin
    Result := CopyFromRequester(@Engines[0], Address + QWord(SizeOf(QWord)), Count * SizeOf(TI915EngineClassInstance));
    if Result <> ErrorNone then
      Exit;
  end;
  for Index := 0 to MaximumIntelEngineMap - 1 do
    Context.EngineMap[Index] := NoEngine;
  for Index := 1 to Count do
    Context.EngineMap[Index - 1] := EngineOf(Gpu, Engines[Index - 1].EngineClass, Engines[Index - 1].EngineInstance);
  Context.EngineCount := Count;
end;

{ Whether the context ran a job on any engine. }
function ContextHasRun(const Context: TIntelContext): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
    if Context.Hardware[Index] <> nil then
      Exit(True);
  Result := False;
end;

{ Sets one parameter of a context; ErrorNone or an Abi error. }
function SetParameter(Gpu: PIntelGpu; State: PIntelFile; var Context: TIntelContext;
  const Parameter: TDrmI915GemContextParam): LongInt;
const
  { sizeof(struct drm_i915_gem_context_param_sseu). }
  ContextParamSseuBytes = 32;
var
  Vm: PIntelVm;
begin
  Result := ErrorNone;
  { set_proto_ctx_param and ctx_setparam: the flags take no size. }
  case Parameter.Param of
    I915ContextParamPriority, I915ContextParamRecoverable, I915ContextParamBannable,
    I915ContextParamNoErrorCapture, I915ContextParamPersistence:
      if Parameter.Size <> 0 then
        Exit(ErrorInvalidArgument);
  end;
  case Parameter.Param of
    I915ContextParamVm:
      begin
        Vm := VmOf(State, Parameter.Value);
        if Vm = nil then
          Exit(ErrorNotFound);
        { Only before the context ran (Linux: while it is a proto
          context): its hardware contexts point at the address space
          they were made with. }
        if ContextHasRun(Context) then
          Exit(ErrorInvalidArgument);
        ReferenceIntelVm(Vm);
        DereferenceIntelVm(Context.Vm);
        Context.Vm := Vm;
      end;
    { validate_priority: above the default only with CAP_SYS_NICE (the
      administrator here). }
    I915ContextParamPriority:
      if (Int64(Parameter.Value) < -1023) or (Int64(Parameter.Value) > 1023) then
        Result := ErrorInvalidArgument
      else if (Int64(Parameter.Value) > 0) and not RequesterIsAdministrator then
        Result := ErrorNotPermitted
      else
        Context.Priority := Int64(Parameter.Value);
    I915ContextParamRecoverable: Context.Recoverable := Parameter.Value <> 0;
    { Only CAP_SYS_ADMIN may make a context unbannable. }
    I915ContextParamBannable:
      if (Parameter.Value = 0) and not RequesterIsAdministrator then
        Result := ErrorNotPermitted
      else
        Context.Bannable := Parameter.Value <> 0;
    I915ContextParamNoErrorCapture: Context.NoErrorCapture := Parameter.Value <> 0;
    { proto_context_set_persistence: a context is cancelled by
      preempting it to idle, so without preemption it must persist. }
    I915ContextParamPersistence:
      if (Parameter.Value = 0) and not (Gpu^.PreemptionAllowed and Gpu^.ExeclistPairsAllowed) then
        Result := ErrorNoDevice
      else
        Context.Persistence := Parameter.Value <> 0;
    I915ContextParamEngines: Result := ReadEngineMap(Gpu, Context, Parameter.Value, Parameter.Size);
    { set_sseu: only Gen11 may change its slices. }
    I915ContextParamSseu:
      if Parameter.Size < ContextParamSseuBytes then
        Result := ErrorInvalidArgument
      else if Gpu^.Facts.GraphicsVersion <> 11 then
        Result := ErrorNoDevice
      else
        Result := ErrorInvalidArgument;
  else
    { RINGSIZE, BAN_PERIOD, NO_ZEROMAP and the rest are refused. }
    Result := ErrorInvalidArgument;
  end;
end;

function ApplyExtensions(Gpu: PIntelGpu; State: PIntelFile; var Context: TIntelContext; Address: QWord): LongInt;
var
  Extension: TDrmI915GemContextCreateExtSetparam;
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
    if (Extension.Base.Name <> I915ContextCreateExtSetparam) or (Extension.Param.CtxId <> 0) then
      Exit(ErrorInvalidArgument);
    Result := SetParameter(Gpu, State, Context, Extension.Param);
    if Result <> ErrorNone then
      Exit;
    Address := Extension.Base.NextExtension;
  end;
end;

function HandleContextCreateExt(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextCreateExt;
  State: PIntelFile;
  Id: LongWord;
  Context: TIntelContext;
begin
  Request := Data;
  if (Request^.Flags and not LongWord(I915ContextCreateFlagsUseExtensions or
     I915ContextCreateFlagsSingleTimeline)) <> 0 then
    Exit(ErrorInvalidArgument);
  State := FileState(File_);
  SetDefaults(Context);
  AcquireMutex(File_^.Lock);
  if (Request^.Flags and I915ContextCreateFlagsUseExtensions) <> 0 then
  begin
    Result := ApplyExtensions(IntelGpuOf(Device), State, Context, Request^.Extensions);
    if Result <> ErrorNone then
    begin
      DereferenceIntelVm(Context.Vm);
      ReleaseMutex(File_^.Lock);
      Exit;
    end;
  end;
  Result := ErrorTooManyHandles;
  for Id := 1 to MaximumIntelContexts - 1 do
    if not State^.Contexts[Id].InUse then
    begin
      State^.Contexts[Id] := Context;
      Request^.CtxId := Id;
      Result := ErrorNone;
      Break;
    end;
  if Result <> ErrorNone then
    DereferenceIntelVm(Context.Vm);
  ReleaseMutex(File_^.Lock);
end;

function HandleContextDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextDestroy;
  Context: PIntelContext;
begin
  Request := Data;
  if (Request^.Pad <> 0) or (Request^.CtxId = DefaultContext) then
    Exit(ErrorNotFound);
  AcquireMutex(File_^.Lock);
  Context := ContextOf(FileState(File_), Request^.CtxId);
  Result := ErrorNotFound;
  if Context <> nil then
  begin
    ReleaseContext(IntelGpuOf(Device), Context^);
    Result := ErrorNone;
  end;
  ReleaseMutex(File_^.Lock);
end;

function HandleContextGetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextParam;
  Context: PIntelContext;
begin
  Request := Data;
  AcquireMutex(File_^.Lock);
  Context := ContextOf(FileState(File_), Request^.CtxId);
  Result := ErrorNone;
  if Context = nil then
    Result := ErrorNotFound
  else
  begin
    Request^.Size := 0;
    case Request^.Param of
      I915ContextParamGttSize: Request^.Value := PpgttSize;
      I915ContextParamVm: Request^.Value := VmIdOf(FileState(File_), Context^.Vm);
      I915ContextParamPriority: Request^.Value := QWord(Context^.Priority);
      I915ContextParamRecoverable: Request^.Value := Ord(Context^.Recoverable);
      I915ContextParamBannable: Request^.Value := Ord(Context^.Bannable);
      I915ContextParamNoErrorCapture: Request^.Value := Ord(Context^.NoErrorCapture);
      I915ContextParamPersistence: Request^.Value := Ord(Context^.Persistence);
      I915ContextParamBanPeriod: Request^.Value := 0;
    else
      Result := ErrorInvalidArgument;
    end;
  end;
  ReleaseMutex(File_^.Lock);
end;

function HandleContextSetparam(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemContextParam;
  State: PIntelFile;
  Context: PIntelContext;
begin
  Request := Data;
  AcquireMutex(File_^.Lock);
  State := FileState(File_);
  Context := ContextOf(State, Request^.CtxId);
  if Context = nil then
    Result := ErrorNotFound
  else
    Result := SetParameter(IntelGpuOf(Device), State, Context^, Request^);
  ReleaseMutex(File_^.Lock);
end;

function HandleVmCreate(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemVmControl;
  State: PIntelFile;
  Id: LongWord;
  Vm: PIntelVm;
begin
  Request := Data;
  if (Request^.Flags <> 0) or (Request^.Extensions <> 0) then
    Exit(ErrorInvalidArgument);
  Vm := CreateIntelVm(IntelGpuOf(Device)^.CachePlatform);
  if Vm = nil then
    Exit(ErrorOutOfMemory);
  AcquireMutex(File_^.Lock);
  State := FileState(File_);
  Result := ErrorTooManyHandles;
  for Id := 1 to MaximumIntelVms do
    if State^.Vms[Id] = nil then
    begin
      State^.Vms[Id] := Vm;
      Request^.VmId := Id;
      Result := ErrorNone;
      Break;
    end;
  ReleaseMutex(File_^.Lock);
  if Result <> ErrorNone then
    DereferenceIntelVm(Vm);
end;

function HandleVmDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915GemVmControl;
  State: PIntelFile;
  Vm: PIntelVm;
begin
  Request := Data;
  if (Request^.Flags <> 0) or (Request^.Extensions <> 0) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(File_^.Lock);
  State := FileState(File_);
  Vm := VmOf(State, Request^.VmId);
  Result := ErrorNotFound;
  if Vm <> nil then
  begin
    { The contexts using it keep their references. }
    State^.Vms[Request^.VmId] := nil;
    Result := ErrorNone;
  end;
  ReleaseMutex(File_^.Lock);
  if Vm <> nil then
    DereferenceIntelVm(Vm);
end;

function HandleGetResetStats(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmI915ResetStats;
  Context: PIntelContext;
  Index: LongInt;
begin
  Request := Data;
  if (Request^.Flags <> 0) or (Request^.Pad <> 0) then
    Exit(ErrorInvalidArgument);
  AcquireMutex(File_^.Lock);
  Context := ContextOf(FileState(File_), Request^.CtxId);
  if Context = nil then
    Result := ErrorNotFound
  else
  begin
    Request^.ResetCount := 0;
    Request^.BatchActive := 0;
    Request^.BatchPending := 0;
    for Index := 0 to MaximumIntelEngines - 1 do
      if (Context^.Hardware[Index] <> nil) and Context^.Hardware[Index]^.Guilty then
        Request^.BatchActive := 1;
    Result := ErrorNone;
  end;
  ReleaseMutex(File_^.Lock);
end;

{ The engine a job's ring bits choose for Context, or NoEngine. Flags:
  the execbuffer's flags (the ring in bits 0-5, the BSD ring in 13-14). }
function SelectEngine(Gpu: PIntelGpu; const Context: TIntelContext; Flags: LongWord): LongInt;
var
  RingSelector: LongWord;
begin
  RingSelector := Flags and I915ExecRingMask;
  if Context.EngineCount > 0 then
  begin
    if RingSelector >= Context.EngineCount then
      Exit(NoEngine);
    Exit(Context.EngineMap[RingSelector]);
  end;
  case RingSelector of
    I915ExecDefault, I915ExecRender: Result := IntelEngineRenderIndex;
    I915ExecBlt: Result := IntelEngineCopyIndex;
    { I915_EXEC_BSD_RING1/2: the first or second video engine; the
      default is the first (Linux balances between them). }
    I915ExecBsd:
      if ((Flags shr I915ExecBsdShift) and 3) = 2 then
        Result := EngineOf(Gpu, I915EngineClassVideo, 1)
      else
        Result := EngineOf(Gpu, I915EngineClassVideo, 0);
    I915ExecVebox: Result := EngineOf(Gpu, I915EngineClassVideoEnhance, 0);
  else
    Result := NoEngine;
  end;
end;

function PriorityOf(const Context: TIntelContext): TSchedulerPriority;
begin
  if Context.Priority > 0 then
    Result := SchedulerPriorityHigh
  else if Context.Priority < 0 then
    Result := SchedulerPriorityLow
  else
    Result := SchedulerPriorityNormal;
end;

function AcquireJobContext(Gpu: PIntelGpu; File_: PGraphicsFile; ContextId, Flags: LongWord;
  out Hardware: PIntelHardwareContext; out Vm: PIntelVm): LongInt;
var
  Context: PIntelContext;
  EngineIndex: LongInt;
  Engine: PIntelEngine;
begin
  Hardware := nil;
  Vm := nil;
  AcquireMutex(File_^.Lock);
  Context := ContextOf(FileState(File_), ContextId);
  if Context = nil then
  begin
    ReleaseMutex(File_^.Lock);
    Exit(ErrorNotFound);
  end;
  EngineIndex := SelectEngine(Gpu, Context^, Flags);
  if (EngineIndex < 0) or not Gpu^.Engines[EngineIndex].Present then
  begin
    ReleaseMutex(File_^.Lock);
    Exit(ErrorInvalidArgument);
  end;
  Engine := @Gpu^.Engines[EngineIndex];
  if not Engine^.Started then
  begin
    ReleaseMutex(File_^.Lock);
    Exit(ErrorNoDevice);
  end;
  if Context^.Vm = nil then
    Context^.Vm := CreateIntelVm(Gpu^.CachePlatform);
  if Context^.Vm = nil then
  begin
    ReleaseMutex(File_^.Lock);
    Exit(ErrorOutOfMemory);
  end;
  Hardware := Context^.Hardware[EngineIndex];
  if (Hardware <> nil) and Hardware^.Guilty then
  begin
    if not Context^.Recoverable then
    begin
      Hardware := nil;
      ReleaseMutex(File_^.Lock);
      Exit(ErrorCanceled);
    end;
    { A recoverable context starts afresh after a hang: a new image and
      ring (the jobs of the old one still queued are canceled). }
    if Hardware^.HasEntity then
      DestroyGraphicsSchedulerEntity(@Hardware^.Entity);
    DereferenceHardwareContext(Gpu, Hardware);
    Context^.Hardware[EngineIndex] := nil;
  end;
  if Context^.Hardware[EngineIndex] = nil then
  begin
    Context^.Hardware[EngineIndex] := CreateHardwareContext(Gpu, Engine, Context^.Vm^.Ppgtt);
    if Context^.Hardware[EngineIndex] <> nil then
    begin
      InitializeGraphicsSchedulerEntity(@Context^.Hardware[EngineIndex]^.Entity, @Engine^.Scheduler,
        PriorityOf(Context^), Context^.Hardware[EngineIndex]);
      Context^.Hardware[EngineIndex]^.HasEntity := True;
      Context^.Hardware[EngineIndex]^.Priority := HardwarePriorityOf(PriorityOf(Context^));
    end;
  end;
  Hardware := Context^.Hardware[EngineIndex];
  if Hardware = nil then
  begin
    ReleaseMutex(File_^.Lock);
    Exit(ErrorOutOfMemory);
  end;
  ReferenceHardwareContext(Hardware);
  Vm := Context^.Vm;
  ReferenceIntelVm(Vm);
  ReleaseMutex(File_^.Lock);
  Result := ErrorNone;
end;

end.
