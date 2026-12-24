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

  The context's memory follows Linux's drivers/gpu/drm/i915/gt/intel_lrc.c
  (lrc_alloc, lrc_init_state with and without the engine's default
  state, __lrc_init_regs: the image, a page after it, the ring):

  Copyright 2014 Intel Corporation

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
  Hardware contexts (docs/architecture/intel-graphics.md, "GT: memory, engines, submission"):
  for one GEM context on one engine, the logical ring context image (the
  per-process status page, the register state, the rest the engine saves)
  plus one page of the driver's (the context's breadcrumb: the seqno of
  its last finished request, at offset 0), and a ring, all in the GGTT.
  A new context's image is a copy of the engine's recorded default image
  when there is one (Drivers.IntelDefaultImage: the engine's state after
  the context workarounds, as i915 does), with the context's own ring and
  address space written in; otherwise it is laid out with restore
  inhibited, so its first submission starts from whatever state the
  engine holds and carries the context workarounds itself. The engine
  saves the whole image at every switch after that. Passive level.
}
unit Drivers.IntelHardwareContexts;

{$mode objfpc}

interface

uses
  Graphics.SchedulerQueues,
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes,
  Drivers.IntelPpgtt;

{ A context of Engine running in Ppgtt (referenced for it); nil if memory
  or the GGTT ran out (logged). }
function CreateHardwareContext(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): PIntelHardwareContext;
procedure ReferenceHardwareContext(Context: PIntelHardwareContext);
{ Drops a reference; the last frees the context. }
procedure DereferenceHardwareContext(Gpu: PIntelGpu; Context: PIntelHardwareContext);
{ Its register state page. }
function ContextRegisterState(Context: PIntelHardwareContext): PLongWord;
{ The execlists priority of a scheduler priority (higher runs first). }
function HardwarePriorityOf(Priority: TSchedulerPriority): LongInt;

const
  { The kernel's contexts come before every program's. }
  PriorityKernel = 3;

implementation

uses
  Runtime.Atomic,
  Runtime.Memory,
  Graphics.Fences,
  Memory.KernelHeap,
  Debug.Output,
  Drivers.IntelGttEntries,
  Drivers.IntelRingCommands,
  Drivers.IntelEngineRegisters,
  Drivers.IntelContextImage,
  Drivers.IntelGgttObjects;

const
  MaximumContextId = 2047;
  { The per-process status page comes first. }
  RegisterStatePage = 1;
  WorkaroundBatchPages = 1;

function ContextRegisterState(Context: PIntelHardwareContext): PLongWord;
begin
  Result := GgttObjectAddress(Context^.State) + RegisterStatePage * (GttPageSize div 4);
end;

function NextId(Gpu: PIntelGpu): LongWord;
begin
  Inc(Gpu^.NextContextId);
  if (Gpu^.NextContextId = 0) or (Gpu^.NextContextId > MaximumContextId) then
    Gpu^.NextContextId := 1;
  Result := Gpu^.NextContextId;
end;

function CreateHardwareContext(Gpu: PIntelGpu; Engine: PIntelEngine; Ppgtt: PIntelPpgtt): PIntelHardwareContext;
var
  State: PRegisterState;
begin
  Result := AllocateZeroedKernelMemory(SizeOf(TIntelHardwareContext));
  if Result = nil then
    Exit;
  if not CreateGgttObject(Gpu, QWord(Engine^.ContextPages + WorkaroundBatchPages) * GttPageSize, Result^.State) or
     not CreateGgttObject(Gpu, IntelRingBytes, Result^.Ring) then
  begin
    FreeGgttObject(Gpu, Result^.State);
    FreeKernelMemory(Result);
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWriteLine('no memory or GGTT room for a hardware context');
    DebugEndMessage;
    Exit(nil);
  end;
  Result^.Engine := Engine;
  Result^.References := 1;
  Result^.Ppgtt := Ppgtt;
  ReferencePpgtt(Ppgtt);
  Result^.Id := NextId(Gpu);
  Result^.FenceContext := AllocateFenceContexts(1);
  Result^.BreadcrumbAddress := Result^.State.Address + Engine^.ContextPages * GttPageSize;
  Result^.SubmittedTail := -1;
  Result^.Priority := PriorityKernel;
  ZeroMemory(GgttObjectAddress(Result^.State) + QWord(Engine^.ContextPages) * (GttPageSize div 4), GttPageSize);
  State := PRegisterState(ContextRegisterState(Result));
  if Engine^.DefaultImage <> nil then
  begin
    CopyMemory(GgttObjectAddress(Result^.State), Engine^.DefaultImage, QWord(Engine^.ContextPages) * GttPageSize);
    InitializeRegisterState(State^, Result^.Ring.Address, IntelRingBytes, Ppgtt^.Pml4, False, Engine^.Gen9);
    Result^.FromDefaultImage := True;
    Result^.WorkaroundsWritten := True;
  end
  else
  begin
    LayOutRegisterState(State^, Engine^.EngineClass, Engine^.Base, Engine^.Gen9);
    InitializeRegisterState(State^, Result^.Ring.Address, IntelRingBytes, Ppgtt^.Pml4, True, Engine^.Gen9);
  end;
  { init_wa_bb_regs. }
  if Engine^.IndirectContextBytes <> 0 then
    SetIndirectContextBatch(State^, Engine^.IndirectContextBatch.Address, Engine^.IndirectContextBytes);
  if (Engine^.EngineClass = IntelRenderClass) and Engine^.Gen9 then
    SetRenderPowerClockState(State^, Engine^.RenderPowerClockState)
  else if Engine^.EngineClass = IntelRenderClass then
    SetRenderPowerClockState(State^);
end;

function HardwarePriorityOf(Priority: TSchedulerPriority): LongInt;
begin
  Result := Ord(High(TSchedulerPriority)) - Ord(Priority);
end;

procedure ReferenceHardwareContext(Context: PIntelHardwareContext);
begin
  AtomicIncrement(Context^.References);
end;

procedure DereferenceHardwareContext(Gpu: PIntelGpu; Context: PIntelHardwareContext);
begin
  if (Context = nil) or (AtomicDecrement(Context^.References) <> 0) then
    Exit;
  FreeGgttObject(Gpu, Context^.Ring);
  FreeGgttObject(Gpu, Context^.State);
  DereferencePpgtt(Context^.Ppgtt);
  FreeKernelMemory(Context);
end;

end.
