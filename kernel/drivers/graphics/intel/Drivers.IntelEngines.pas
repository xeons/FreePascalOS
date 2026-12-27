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

  Starting an engine follows Linux's
  drivers/gpu/drm/i915/gt/intel_execlists_submission.c (enable_execlists,
  enable_error_interrupt, reset_csb_pointers) and intel_engine_cs.c (the
  engines' bases, instances and interrupt bits):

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
  The Intel engines (docs/architecture/intel-graphics.md, "Submission"): which the GT has
  and where they are, and starting one for execlists - its hardware
  status page in the GGTT, legacy ring mode off, the ring unstopped,
  instruction errors and the user and context-switch interrupts
  unmasked, the context status buffer's pointers reset and its entries
  marked consumed. Gen9 runs its list through RING_MODE's
  GFX_RUN_LIST_ENABLE and has a six-entry CSB. Submitting is Drivers.IntelExeclists'.
}
unit Drivers.IntelEngines;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

{ Fills in the engines the fuses leave (Gpu^.EngineMask). }
procedure DescribeIntelEngines(Gpu: PIntelGpu);
{ Starts an engine (forcewake held by the caller); False (logged) if its
  status page could not be made. }
function StartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
{ The registers of a started engine written again (after a reset); the
  CSB's pointers reset (the caller resets the ports with them). }
procedure RestartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine);
{ Whether programs are offered engine Index (ENGINE_INFO, GETPARAM):
  present, not failed, and for the video engines allowed. }
function IntelEngineOffered(Gpu: PIntelGpu; Index: LongInt): Boolean;
{ The status page as the kernel reaches it. }
function EngineStatusPage(Engine: PIntelEngine): PLongWord;

implementation

uses
  Kernel.SpinLock,
  Kernel.Mutex,
  Kernel.Timers,
  Debug.Output,
  Graphics.Fences,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelContextStatus,
  Drivers.IntelGgttObjects,
  Drivers.IntelGtIdentity,
  Drivers.IntelGtTopology,
  Drivers.IntelCacheFlush,
  Drivers.IntelGen8Interrupts,
  Drivers.IntelGen9ContextBatch,
  Drivers.IntelGen9Workarounds;

const
  EngineInterrupts = GtRenderUserInterrupt or GtContextSwitchInterrupt;
  { The GT's second interrupt dword: VCS(n) bit n, VECS(n) bit 31 - n. }
  VideoBank = 1;

procedure Describe(Engine: PIntelEngine; Name: PChar; EngineClass: TIntelEngineClass;
  Instance, UserInstance, Base: LongWord; Bank, Bit: LongInt; ResetBit, AuxRegister, ContextPages: LongWord);
begin
  Engine^.Present := True;
  Engine^.Name := Name;
  Engine^.EngineClass := EngineClass;
  Engine^.Instance := Instance;
  Engine^.UserInstance := UserInstance;
  Engine^.Base := Base;
  Engine^.InterruptBank := Bank;
  Engine^.InterruptBit := Bit;
  Engine^.EventBit := Bank * 32 + Bit;
  Engine^.ResetBit := ResetBit;
  Engine^.AuxRegister := AuxRegister;
  Engine^.ContextPages := ContextPages;
  Engine^.Gen9 := False;
  Engine^.InterruptShift := 0;
  Engine^.CsbEntries := Gen11CsbEntries;
  Engine^.CsbWriteIndex := StatusPageCsbWrite;
end;

{ Gen9 LP's engines: Gen6's reset domains, no AUX table, the event bit
  their GEN8_MASTER_IRQ bit (Drivers.IntelGen8Interrupts), their
  interrupt bits shifted as logical_ring_default_irqs shifts them, the
  six-entry CSB with its write pointer in dword 1Fh. }
procedure DescribeGen9(Engine: PIntelEngine; Name: PChar; EngineClass: TIntelEngineClass; Base: LongWord;
  Bank, EventBit: LongInt; Shift, ResetBit, ContextPages: LongWord);
begin
  Describe(Engine, Name, EngineClass, 0, 0, Base, Bank, 0, ResetBit, 0, ContextPages);
  Engine^.EventBit := EventBit;
  Engine^.Gen9 := True;
  Engine^.InterruptShift := Shift;
  Engine^.CsbEntries := Gen8CsbEntries;
  Engine^.CsbWriteIndex := Gen8StatusPageCsbWrite;
end;

procedure DescribeGen9Engines(Gpu: PIntelGpu);
begin
  if (Gpu^.EngineMask and IntelEngineRender0) <> 0 then
    DescribeGen9(@Gpu^.Engines[IntelEngineRenderIndex], 'rcs0', IntelRenderClass, RenderEngineBase, 0,
      Gen8RenderEventBit, 0, Gen6ResetRender, Gen9RenderContextPages);
  if (Gpu^.EngineMask and IntelEngineCopy0) <> 0 then
    DescribeGen9(@Gpu^.Engines[IntelEngineCopyIndex], 'bcs0', IntelCopyClass, CopyEngineBase, 0,
      Gen8CopyEventBit, 16, Gen6ResetCopy, OtherContextPages);
  if (Gpu^.EngineMask and IntelEngineVideo0) <> 0 then
    DescribeGen9(@Gpu^.Engines[IntelEngineVideo0Index], 'vcs0', IntelVideoClass, Gen9Video0EngineBase, VideoBank,
      Gen8Video0EventBit, 0, Gen6ResetMedia, OtherContextPages);
  if (Gpu^.EngineMask and IntelEngineVideoEnhancement0) <> 0 then
    DescribeGen9(@Gpu^.Engines[IntelEngineVideoEnhancementIndex], 'vecs0', IntelVideoEnhancementClass,
      Gen9VideoEnhancement0EngineBase, VideoBank, Gen8VideoEnhancementEventBit, 0, Gen6ResetVideoEnhancement,
      OtherContextPages);
end;

procedure DescribeIntelEngines(Gpu: PIntelGpu);
begin
  if Gpu^.Facts.GraphicsVersion < 11 then
  begin
    DescribeGen9Engines(Gpu);
    Exit;
  end;
  if (Gpu^.EngineMask and IntelEngineRender0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineRenderIndex], 'rcs0', IntelRenderClass, 0, 0, RenderEngineBase, 0,
      Gen11SourceRender0, Gen11ResetRender, Gen12RenderAuxInvalidate, RenderContextPages);
  if (Gpu^.EngineMask and IntelEngineCopy0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineCopyIndex], 'bcs0', IntelCopyClass, 0, 0, CopyEngineBase, 0,
      Gen11SourceCopy0, Gen11ResetCopy, Gen12CopyAuxInvalidate, OtherContextPages);
  { The video boxes are VCS0 and VCS2 in hardware; programs see them as
    the first and second video engines (i915's logical instances). }
  if (Gpu^.EngineMask and IntelEngineVideo0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineVideo0Index], 'vcs0', IntelVideoClass, 0, 0, Video0EngineBase, VideoBank, 0,
      Gen11ResetVideo0, Gen12Video0AuxInvalidate, OtherContextPages);
  if (Gpu^.EngineMask and IntelEngineVideo2) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineVideo2Index], 'vcs1', IntelVideoClass, 2, 1, Video2EngineBase, VideoBank, 2,
      Gen11ResetVideo2, Gen12Video2AuxInvalidate, OtherContextPages);
  if (Gpu^.EngineMask and IntelEngineVideoEnhancement0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineVideoEnhancementIndex], 'vecs0', IntelVideoEnhancementClass, 0, 0,
      VideoEnhancement0EngineBase, VideoBank, 31, Gen11ResetVideoEnhancement0, Gen12VideoEnhancement0AuxInvalidate,
      OtherContextPages);
end;

function IntelEngineOffered(Gpu: PIntelGpu; Index: LongInt): Boolean;
var
  Engine: PIntelEngine;
begin
  Engine := @Gpu^.Engines[Index];
  Result := Engine^.Present and not Engine^.Failed and
    ((Engine^.InterruptBank <> VideoBank) or Gpu^.VideoEnginesAllowed) and Gpu^.EnginesAllowed;
end;

function EngineStatusPage(Engine: PIntelEngine): PLongWord;
begin
  Result := GgttObjectAddress(Engine^.StatusPage);
end;

procedure WriteEngine(Gpu: PIntelGpu; Engine: PIntelEngine; Offset, Value: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Engine^.Base + Offset, Value);
end;

function ReadEngine(Gpu: PIntelGpu; Engine: PIntelEngine; Offset: LongWord): LongWord;
begin
  Result := IntelRead32(Gpu^.Mmio, Engine^.Base + Offset);
end;

{ reset_csb_pointers: the read and write pointers at the last entry, the
  entries marked consumed. }
procedure ResetCsbPointers(Gpu: PIntelGpu; Engine: PIntelEngine);
var
  ResetValue: LongWord;
  Page: PLongWord;
  Index: LongInt;
begin
  ResetValue := Engine^.CsbEntries - 1;
  Page := EngineStatusPage(Engine);
  for Index := 0 to LongInt(Engine^.CsbEntries) * 2 - 1 do
    Page[StatusPageCsbFirst + Index] := $FFFFFFFF;
  { reset_csb_pointers: the entries flushed, so the GPU's are seen. }
  FlushCacheRange(@Page[StatusPageCsbFirst], Engine^.CsbEntries * 8);
  WriteEngine(Gpu, Engine, RingContextStatusPointer, $FFFF0000 or (ResetValue shl 8) or ResetValue);
  ReadEngine(Gpu, Engine, RingContextStatusPointer);
  Engine^.CsbHead := ResetValue;
  Page[Engine^.CsbWriteIndex] := ResetValue;
  Page[StatusPagePreemptOffset div 4] := 0;
  { Once more, as reset_csb_pointers does. }
  WriteEngine(Gpu, Engine, RingContextStatusPointer, $FFFF0000 or (ResetValue shl 8) or ResetValue);
  ReadEngine(Gpu, Engine, RingContextStatusPointer);
end;

procedure RestartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine);
var
  Status: LongWord;
begin
  { execlists_resume: Gen9's MOCS tables are the engine's own, written
    first; then enable_execlists. }
  if Engine^.Gen9 then
    ProgramGen9EngineMocs(Gpu, Engine);
  WriteEngine(Gpu, Engine, RingStatusPageMask, $FFFFFFFF);
  if Engine^.Gen9 then
    WriteEngine(Gpu, Engine, RingModeGen7, MaskedBitEnable(GfxRunListEnable))
  else
    WriteEngine(Gpu, Engine, RingModeGen7, MaskedBitEnable(Gen11DisableLegacyMode));
  WriteEngine(Gpu, Engine, RingMiMode, MaskedBitDisable(StopRing));
  WriteEngine(Gpu, Engine, RingStatusPageAddress, Engine^.StatusPage.Address);
  ReadEngine(Gpu, Engine, RingStatusPageAddress);
  WriteEngine(Gpu, Engine, RingErrorMask, $FFFFFFFF);
  WriteEngine(Gpu, Engine, RingErrorIdentity, $FFFFFFFF);
  Status := ReadEngine(Gpu, Engine, RingErrorStatus);
  if Status <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite(Engine^.Name);
    DebugWrite(': still in error after starting: 0x');
    DebugWriteHex(Status, 8);
    DebugWriteLine('');
    DebugEndMessage;
  end;
  WriteEngine(Gpu, Engine, RingErrorMask, LongWord($FFFFFFFF) xor ErrorInstruction);
  if Engine^.Gen9 then
    { irq_enable_mask and irq_keep_mask, shifted to the engine's half. }
    WriteEngine(Gpu, Engine, RingInterruptMask, not ((EngineInterrupts or GtCsMasterErrorInterrupt or
      GtWaitOnSemaphoreInterrupt) shl Engine^.InterruptShift))
  else
    WriteEngine(Gpu, Engine, RingInterruptMask, LongWord($FFFFFFFF) xor (EngineInterrupts or GtCsMasterErrorInterrupt));
  ResetCsbPointers(Gpu, Engine);
  ResetExeclistPorts(Engine^.Ports);
  Engine^.Paused := False;
end;

{ lrc_init_wa_ctx for Gen9's render engine: the indirect context batch
  in a GGTT page, the L3 workaround's scratch in the next (Linux keeps it
  in the GT's scratch page); and the power clock state its contexts ask
  for. Without the batch the engine runs on, as Linux's does. }
procedure CreateIndirectContextBatch(Gpu: PIntelGpu; Engine: PIntelEngine);
const
  BatchPages = 2;
var
  Batch: PLongWord;
begin
  Engine^.RenderPowerClockState := Gen9RenderPowerClockState(Gpu^.Topology);
  Engine^.IndirectContextBytes := 0;
  if not CreateGgttObject(Gpu, BatchPages * 4096, Engine^.IndirectContextBatch) then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite(Engine^.Name);
    DebugWriteLine(': no room for the context switch workaround batch: going on without it');
    DebugEndMessage;
    Exit;
  end;
  Batch := GgttObjectAddress(Engine^.IndirectContextBatch);
  Engine^.IndirectContextBytes := BuildGen9IndirectContextBatch(Batch,
    Engine^.IndirectContextBatch.Address + 4096 + Gen9CoherentL3ScratchOffset, Gpu^.Topology.HasPooledEu);
  FlushCacheRange(Batch, BatchPages * 4096);
end;

function StartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
begin
  Result := False;
  if not Engine^.Present then
    Exit;
  if (Engine^.InterruptBank = VideoBank) and not Gpu^.VideoEnginesAllowed then
    Exit;
  InitializeSpinLock(Engine^.Lock);
  InitializeMutex(Engine^.SubmitLock);
  InitializeTimer(Engine^.TimesliceTimer);
  InitializeTimer(Engine^.PreemptTimer);
  Engine^.Gpu := Gpu;
  Engine^.PairsAllowed := Gpu^.ExeclistPairsAllowed;
  Engine^.PreemptionAllowed := Gpu^.PreemptionAllowed and Gpu^.ExeclistPairsAllowed;
  Engine^.TimeslicingAllowed := Gpu^.TimeslicingAllowed and Engine^.PreemptionAllowed;
  if not CreateGgttObject(Gpu, 4096, Engine^.StatusPage) then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite(Engine^.Name);
    DebugWriteLine(': no status page');
    DebugEndMessage;
    Exit;
  end;
  if Engine^.Gen9 and (Engine^.EngineClass = IntelRenderClass) then
    CreateIndirectContextBatch(Gpu, Engine);
  RestartIntelEngine(Gpu, Engine);
  Engine^.Started := True;
  Result := True;
end;

end.
