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
  marked consumed. Submitting is Drivers.IntelExeclists'.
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
  Drivers.IntelGtIdentity;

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
end;

procedure DescribeIntelEngines(Gpu: PIntelGpu);
begin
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
const
  ResetValue = Gen11CsbEntries - 1;
var
  Page: PLongWord;
  Index: LongInt;
begin
  Page := EngineStatusPage(Engine);
  for Index := 0 to Gen11CsbEntries * 2 - 1 do
    Page[StatusPageCsbFirst + Index] := $FFFFFFFF;
  WriteEngine(Gpu, Engine, RingContextStatusPointer, $FFFF0000 or (ResetValue shl 8) or ResetValue);
  ReadEngine(Gpu, Engine, RingContextStatusPointer);
  Engine^.CsbHead := ResetValue;
  Page[StatusPageCsbWrite] := ResetValue;
  Page[StatusPagePreemptOffset div 4] := 0;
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
  ResetExeclistPorts(Engine^.Ports);
  Engine^.Paused := False;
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
  RestartIntelEngine(Gpu, Engine);
  Engine^.Started := True;
  Result := True;
end;

end.
