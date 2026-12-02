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

  Starting an engine and submitting to it follow Linux's
  drivers/gpu/drm/i915/gt/intel_execlists_submission.c (enable_execlists,
  enable_error_interrupt, reset_csb_pointers, execlists_submit_ports,
  write_desc, the CSB's write pointer) and intel_engine_cs.c (the engines'
  bases):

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
  The Intel engines with execlists (docs/Graphics.md, "Submission:
  execlists first"). Starting an engine: its hardware status page in the
  GGTT, legacy ring mode off, the ring unstopped, instruction errors and
  the user and context-switch interrupts unmasked, the context status
  buffer's pointers reset. Submitting: the job's commands and a
  breadcrumb (the engine's next sequence number written to its status
  page, a user interrupt) appended to the context's ring, the tail put
  in the context image, the context's descriptor written to the engine's
  submit queue and loaded. One job is on an engine at a time (the
  scheduler's queue depth is 1): the next is submitted once the previous
  submission was acknowledged in the status buffer. The interrupt's
  deferred call signals the job's fence when the status page shows its
  sequence number.
}
unit Drivers.IntelEngines;

{$mode objfpc}

interface

uses
  Graphics.Fences,
  Drivers.IntelGpuState,
  Drivers.IntelEngineTypes;

{ Fills in the engines the fuses leave (Gpu^.EngineMask). }
procedure DescribeIntelEngines(Gpu: PIntelGpu);
{ Starts an engine (forcewake held by the caller); False (logged) if its
  status page could not be made. }
function StartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
{ The registers of a started engine written again (after a reset). }
procedure RestartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine);
{ Appends Count dwords of commands and a breadcrumb to Context's ring and
  submits it; returns the job's hardware fence (referenced for the
  caller), nil if the ring had no room or the engine did not take the
  previous submission in time (logged). }
function SubmitToIntelEngine(Gpu: PIntelGpu; Context: PIntelHardwareContext; Commands: PLongWord;
  Count: LongWord): PGraphicsFence;
{ The interrupt's deferred call: engine events (Gen11 dword 0 bits). }
procedure HandleIntelEngineEvents(Gpu: PIntelGpu; Events: LongWord);
{ The sequence number the engine's status page shows. }
function CompletedSeqno(Engine: PIntelEngine): LongWord;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Debug.Output,
  Drivers.IntelRegisters,
  Drivers.IntelMmio,
  Drivers.IntelEngineRegisters,
  Drivers.IntelRingCommands,
  Drivers.IntelContextImage,
  Drivers.IntelGgttObjects,
  Drivers.IntelHardwareContexts,
  Drivers.IntelGtIdentity,
  Drivers.IntelWorkaroundCommands;

const
  AcknowledgementWaitMicroseconds = 2000;
  EngineInterrupts = GtRenderUserInterrupt or GtContextSwitchInterrupt;

var
  FenceOperations: TFenceOperations;

procedure Describe(Engine: PIntelEngine; Name: PChar; EngineClass: TIntelEngineClass; Instance, Base: LongWord;
  InterruptBit: LongInt; ResetBit, AuxRegister, ContextPages: LongWord);
begin
  Engine^.Present := True;
  Engine^.Name := Name;
  Engine^.EngineClass := EngineClass;
  Engine^.Instance := Instance;
  Engine^.Base := Base;
  Engine^.InterruptBit := InterruptBit;
  Engine^.ResetBit := ResetBit;
  Engine^.AuxRegister := AuxRegister;
  Engine^.ContextPages := ContextPages;
end;

procedure DescribeIntelEngines(Gpu: PIntelGpu);
begin
  if (Gpu^.EngineMask and IntelEngineRender0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineRenderIndex], 'rcs0', IntelRenderClass, 0, RenderEngineBase,
      Gen11SourceRender0, Gen11ResetRender, Gen12RenderAuxInvalidate, RenderContextPages);
  if (Gpu^.EngineMask and IntelEngineCopy0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineCopyIndex], 'bcs0', IntelCopyClass, 0, CopyEngineBase,
      Gen11SourceCopy0, Gen11ResetCopy, Gen12CopyAuxInvalidate, OtherContextPages);
  { The video engines' interrupts are in the GT's second dword, which the
    handler does not take yet: described, not started. }
  if (Gpu^.EngineMask and IntelEngineVideo0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineVideo0Index], 'vcs0', IntelVideoClass, 0, Video0EngineBase, -1,
      Gen11ResetVideo0, Gen12Video0AuxInvalidate, OtherContextPages);
  if (Gpu^.EngineMask and IntelEngineVideo2) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineVideo2Index], 'vcs1', IntelVideoClass, 1, Video2EngineBase, -1,
      Gen11ResetVideo2, Gen12Video2AuxInvalidate, OtherContextPages);
  if (Gpu^.EngineMask and IntelEngineVideoEnhancement0) <> 0 then
    Describe(@Gpu^.Engines[IntelEngineVideoEnhancementIndex], 'vecs0', IntelVideoEnhancementClass, 0,
      VideoEnhancement0EngineBase, -1, Gen11ResetVideoEnhancement0, Gen12VideoEnhancement0AuxInvalidate,
      OtherContextPages);
end;

function StatusPage(Engine: PIntelEngine): PLongWord;
begin
  Result := GgttObjectAddress(Engine^.StatusPage);
end;

function CompletedSeqno(Engine: PIntelEngine): LongWord;
begin
  Result := StatusPage(Engine)[StatusPageSeqnoOffset div 4];
end;

procedure WriteEngine(Gpu: PIntelGpu; Engine: PIntelEngine; Offset, Value: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Engine^.Base + Offset, Value);
end;

function ReadEngine(Gpu: PIntelGpu; Engine: PIntelEngine; Offset: LongWord): LongWord;
begin
  Result := IntelRead32(Gpu^.Mmio, Engine^.Base + Offset);
end;

procedure ResetCsbPointers(Gpu: PIntelGpu; Engine: PIntelEngine);
const
  ResetValue = Gen11CsbEntries - 1;
begin
  WriteEngine(Gpu, Engine, RingContextStatusPointer, $FFFF0000 or (ResetValue shl 8) or ResetValue);
  ReadEngine(Gpu, Engine, RingContextStatusPointer);
  Engine^.CsbHead := ResetValue;
  StatusPage(Engine)[StatusPageCsbWrite] := ResetValue;
  Engine^.AwaitingAcknowledgement := False;
end;

procedure RestartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine);
var
  Status: LongWord;
begin
  WriteEngine(Gpu, Engine, RingStatusPageMask, $FFFFFFFF);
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
  WriteEngine(Gpu, Engine, RingInterruptMask, LongWord($FFFFFFFF) xor (EngineInterrupts or GtCsMasterErrorInterrupt));
  ResetCsbPointers(Gpu, Engine);
end;

function StartIntelEngine(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
begin
  Result := False;
  if not Engine^.Present or (Engine^.InterruptBit < 0) then
    Exit;
  InitializeSpinLock(Engine^.Lock);
  InitializeMutex(Engine^.SubmitLock);
  Engine^.Gpu := Gpu;
  if not CreateGgttObject(Gpu, 4096, Engine^.StatusPage) then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite(Engine^.Name);
    DebugWriteLine(': no status page');
    DebugEndMessage;
    Exit;
  end;
  Engine^.FenceContext := AllocateFenceContexts(1);
  RestartIntelEngine(Gpu, Engine);
  Engine^.Started := True;
  Result := True;
end;

{ Whether the engine took the last submission (the status buffer's write
  pointer moved since). }
function TakeAcknowledgement(Engine: PIntelEngine): Boolean;
var
  Write: LongWord;
begin
  Write := StatusPage(Engine)[StatusPageCsbWrite] and $FF;
  if (Write < Gen11CsbEntries) and (Write <> Engine^.CsbHead) then
  begin
    Engine^.CsbHead := Write;
    Engine^.AwaitingAcknowledgement := False;
  end;
  Result := not Engine^.AwaitingAcknowledgement;
end;

function WaitForAcknowledgement(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
var
  Waited: LongWord;
begin
  Waited := 0;
  while not TakeAcknowledgement(Engine) do
  begin
    if Waited >= AcknowledgementWaitMicroseconds then
      Exit(False);
    IntelDelayMicroseconds(10);
    Inc(Waited, 10);
  end;
  Result := True;
end;

{ Writes Count dwords at the ring's tail, wrapping with no-ops when they
  would cross its end. }
function WriteRing(Context: PIntelHardwareContext; Commands: PLongWord; Count: LongWord): Boolean;
var
  Ring: PLongWord;
  Tail: LongWord;
  Index: LongWord;
begin
  Ring := GgttObjectAddress(Context^.Ring);
  Tail := Context^.Tail div 4;
  if (Tail + Count) * 4 > IntelRingBytes then
  begin
    while Tail * 4 < IntelRingBytes do
    begin
      Ring[Tail] := MiNoop;
      Inc(Tail);
    end;
    Tail := 0;
  end;
  for Index := 0 to Count - 1 do
    Ring[Tail + Index] := Commands[Index];
  Context^.Tail := ((Tail + Count) * 4) mod IntelRingBytes;
  Result := True;
end;

function SubmitToIntelEngine(Gpu: PIntelGpu; Context: PIntelHardwareContext; Commands: PLongWord;
  Count: LongWord): PGraphicsFence;
var
  Engine: PIntelEngine;
  Buffer: array[0..MaximumJobDwords * 2 - 1] of LongWord;
  Writer: TRingWriter;
  Index: LongWord;
  Seqno: LongWord;
  Descriptor: QWord;
  Fence: PGraphicsFence;
  PreviousLevel: TPriorityLevel;
begin
  Result := nil;
  Engine := Context^.Engine;
  if Count > MaximumJobDwords then
    Exit;
  AcquireMutex(Engine^.SubmitLock);
  if not WaitForAcknowledgement(Gpu, Engine) then
  begin
    ReleaseMutex(Engine^.SubmitLock);
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWrite(Engine^.Name);
    DebugWriteLine(': the previous submission was never acknowledged');
    DebugEndMessage;
    Exit;
  end;
  Seqno := Engine^.Seqno + 1;
  BeginRingWriter(Writer, @Buffer[0], Length(Buffer));
  { A context's first job starts with its context workarounds. }
  if not Context^.WorkaroundsWritten then
    EmitContextWorkarounds(Writer, Engine^.EngineClass);
  for Index := 1 to Count do
    EmitDword(Writer, Commands[Index - 1]);
  EmitBreadcrumb(Writer, Engine^.EngineClass, Engine^.StatusPage.Address + StatusPageSeqnoOffset, Seqno);
  if Writer.Overflowed or not WriteRing(Context, @Buffer[0], Writer.Count) then
  begin
    ReleaseMutex(Engine^.SubmitLock);
    Exit;
  end;
  Fence := CreateFence(Engine^.FenceContext, Seqno, @FenceOperations);
  if Fence = nil then
  begin
    ReleaseMutex(Engine^.SubmitLock);
    Exit;
  end;
  Engine^.Seqno := Seqno;
  Context^.WorkaroundsWritten := True;
  ContextRegisterState(Context)[ContextRingTail] := Context^.Tail;
  ReferenceFence(Fence);
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  Engine^.RunningSeqno := Seqno;
  Engine^.RunningFence := Fence;
  Engine^.RunningContext := Context;
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  Descriptor := ContextDescriptor(Context^.State.Address, Context^.Id, Engine^.EngineClass, Engine^.Instance);
  { Port 1 empty, port 0 the context; then load. }
  WriteEngine(Gpu, Engine, RingExeclistSubmitQueue + 8, 0);
  WriteEngine(Gpu, Engine, RingExeclistSubmitQueue + 12, 0);
  WriteEngine(Gpu, Engine, RingExeclistSubmitQueue, LongWord(Descriptor));
  WriteEngine(Gpu, Engine, RingExeclistSubmitQueue + 4, LongWord(Descriptor shr 32));
  Engine^.AwaitingAcknowledgement := True;
  WriteEngine(Gpu, Engine, RingExeclistControl, ExeclistControlLoad);
  ReleaseMutex(Engine^.SubmitLock);
  Result := Fence;
end;

{ Signals the running job's fence if the status page shows it done. }
procedure RetireEngine(Engine: PIntelEngine);
var
  PreviousLevel: TPriorityLevel;
  Fence: PGraphicsFence;
begin
  Fence := nil;
  PreviousLevel := AcquireSpinLock(Engine^.Lock);
  if (Engine^.RunningFence <> nil) and (LongInt(CompletedSeqno(Engine) - Engine^.RunningSeqno) >= 0) then
  begin
    Fence := Engine^.RunningFence;
    Engine^.RunningFence := nil;
    Engine^.RunningContext := nil;
  end;
  ReleaseSpinLock(Engine^.Lock, PreviousLevel);
  if Fence <> nil then
  begin
    SignalFence(Fence, ErrorNone);
    DereferenceFence(Fence);
  end;
end;

procedure HandleIntelEngineEvents(Gpu: PIntelGpu; Events: LongWord);
var
  Index: LongInt;
  Engine: PIntelEngine;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started or (Engine^.InterruptBit < 0) or
       ((Events and (LongWord(1) shl Engine^.InterruptBit)) = 0) then
      Continue;
    RetireEngine(Engine);
  end;
end;

end.
