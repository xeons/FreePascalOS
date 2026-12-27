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

  The order follows Linux's drivers/gpu/drm/i915/gt/intel_gt_pm.c
  (intel_gt_resume, gt_sanitize), intel_gt.c (intel_gt_init_hw),
  intel_engine_pm.c (intel_engine_resume) and intel_reset.c
  (gen8_engine_reset_prepare/cancel, gen6_hw_domain_reset,
  __gen6_reset_engines with ALL_ENGINES):

  Copyright 2016-2019 Intel Corporation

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
  The Gen9 LP GT after a suspend to RAM
  (docs/architecture/intel-graphics-gen9.md, "Suspend and resume"), in
  intel_gt_resume's order: the GT sanitized (every engine readied and
  the whole GT reset through GDRST, whatever the firmware left
  running), forcewake, RC6 sanitized, the GT's registers
  (intel_gt_init_hw: the GT workarounds, the PAT, the MOCS L3 table),
  RPS, every started engine (its workarounds and whitelist, then
  execlists_resume: its MOCS, the execlists on, the CSB from the start,
  the ports emptied), the engine interrupts, RC6, and the GT awake. The
  golden render state is not run again (Linux runs it only for the
  default context image, which is kept in memory).
}
unit Drivers.IntelGtResume;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

{ Logged. }
procedure ResumeIntelGen9Gt(Gpu: PIntelGpu);

implementation

uses
  Kernel.Mutex,
  Debug.Output,
  Drivers.IntelMmio,
  Drivers.IntelRegisters,
  Drivers.IntelEngineRegisters,
  Drivers.IntelEngineTypes,
  Drivers.IntelEngines,
  Drivers.IntelExeclists,
  Drivers.IntelHardwareContexts,
  Drivers.IntelForcewake,
  Drivers.IntelGgtt,
  Drivers.IntelWorkarounds,
  Drivers.IntelInterrupts,
  Drivers.IntelGtStart,
  Drivers.IntelGtPower;

const
  ReadyWaitMicroseconds = 700;
  { GEN6_GRDOM_FULL; written twice before 12.70 (gen6_hw_domain_reset),
    acknowledged within 2 ms each, then 50 us to settle. }
  GraphicsResetFull = 1 shl 0;
  ResetLoops = 2;
  ResetAckMicroseconds = 2000;
  ResetSettleMicroseconds = 50;

type
  TEngineContexts = array[0..MaximumIntelEngines - 1] of PIntelHardwareContext;

procedure Log(What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ gen8_engine_reset_prepare: True when the engine is ready for it. }
function PrepareEngineReset(Gpu: PIntelGpu; Engine: PIntelEngine): Boolean;
var
  Control: LongWord;
  Status: LongWord;
begin
  Control := Engine^.Base + RingResetControl;
  Status := IntelRead32(Gpu^.Mmio, Control);
  if (Status and ResetControlCatastrophicError) <> 0 then
  begin
    IntelWrite32(Gpu^.Mmio, Control, MaskedBitEnable(ResetControlCatastrophicError));
    Result := IntelSpinFor(Gpu^.Mmio, Control, ResetControlCatastrophicError, 0, ReadyWaitMicroseconds);
  end
  else if (Status and ResetControlReady) = 0 then
  begin
    IntelWrite32(Gpu^.Mmio, Control, MaskedBitEnable(ResetControlRequest));
    Result := IntelSpinFor(Gpu^.Mmio, Control, ResetControlReady, ResetControlReady, ReadyWaitMicroseconds);
  end
  else
    Result := True;
end;

{ gt_sanitize's __intel_gt_reset(ALL_ENGINES); False if GDRST was not
  acknowledged. }
function ResetWholeGt(Gpu: PIntelGpu; out NotReady: LongInt): Boolean;
var
  Index: LongInt;
  Loop: LongInt;
begin
  NotReady := 0;
  for Index := 0 to MaximumIntelEngines - 1 do
    if Gpu^.Engines[Index].Present and not PrepareEngineReset(Gpu, @Gpu^.Engines[Index]) then
      Inc(NotReady);
  Result := True;
  for Loop := 1 to ResetLoops do
  begin
    IntelWrite32(Gpu^.Mmio, Gen6GraphicsResetDomains, GraphicsResetFull);
    if not IntelSpinFor(Gpu^.Mmio, Gen6GraphicsResetDomains, GraphicsResetFull, 0, ResetAckMicroseconds) then
    begin
      Result := False;
      Break;
    end;
  end;
  IntelDelayMicroseconds(ResetSettleMicroseconds);
  { gen8_engine_reset_cancel. }
  for Index := 0 to MaximumIntelEngines - 1 do
    if Gpu^.Engines[Index].Present then
      IntelWrite32(Gpu^.Mmio, Gpu^.Engines[Index].Base + RingResetControl, MaskedBitDisable(ResetControlRequest));
end;

procedure StopSubmission(Gpu: PIntelGpu; out Guilty: TEngineContexts);
var
  Index: LongInt;
  Engine: PIntelEngine;
begin
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Guilty[Index] := nil;
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    AcquireMutex(Engine^.SubmitLock);
    { A context still running at the suspend (the wait for idle timed
      out) lost its state: its requests are canceled. }
    Guilty[Index] := BeginIntelEngineReset(Engine);
  end;
end;

procedure RestartEngines(Gpu: PIntelGpu; const Guilty: TEngineContexts; out Canceled: LongInt);
var
  Index: LongInt;
  Engine: PIntelEngine;
begin
  Canceled := 0;
  for Index := 0 to MaximumIntelEngines - 1 do
  begin
    Engine := @Gpu^.Engines[Index];
    if not Engine^.Started then
      Continue;
    { intel_engine_resume: the workarounds and the whitelist, then
      execlists_resume. }
    ApplyEngineWorkarounds(Gpu, Engine);
    RestartIntelEngine(Gpu, Engine);
    FinishIntelEngineReset(Engine, Guilty[Index]);
    ReleaseMutex(Engine^.SubmitLock);
    if Guilty[Index] <> nil then
    begin
      Inc(Canceled);
      DereferenceHardwareContext(Gpu, Guilty[Index]);
    end;
  end;
end;

procedure ResumeIntelGen9Gt(Gpu: PIntelGpu);
var
  Guilty: TEngineContexts;
  NotReady: LongInt;
  Reset: Boolean;
  Canceled: LongInt;
begin
  if not Gpu^.GtStarted then
    Exit;
  if not AcquireIntelForcewake(Gpu) then
  begin
    Log('resume: the GT would not wake: the engines stay off');
    Exit;
  end;
  StopSubmission(Gpu, Guilty);
  Reset := ResetWholeGt(Gpu, NotReady);
  SanitizeIntelGtPowerForResume(Gpu);
  ApplyGtWorkarounds(Gpu);
  ProgramPrivatePat(Gpu);
  ProgramMocs(Gpu);
  EnableIntelRpsForResume(Gpu);
  RestartEngines(Gpu, Guilty, Canceled);
  EnableIntelRenderInterrupts(Gpu, IntelEngineInterruptBits(Gpu));
  if Gpu^.VideoEnginesAllowed then
    EnableIntelVideoInterrupts(Gpu, IntelEngineInterruptBits(Gpu), Gpu^.Engines[IntelEngineVideo0Index].Started,
      Gpu^.Engines[IntelEngineVideo2Index].Started, Gpu^.Engines[IntelEngineVideoEnhancementIndex].Started);
  { This forcewake hold becomes the awake GT's. }
  FinishIntelGtPowerResume(Gpu);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('resume: GT ');
  if Reset then
    DebugWrite('reset (GDRST full)')
  else
    DebugWrite('reset not acknowledged (GDRST), going on');
  if NotReady > 0 then
  begin
    DebugWrite(', ');
    DebugWriteDecimal(NotReady);
    DebugWrite(' engines not ready for it');
  end;
  DebugWrite('; workarounds, PAT, MOCS, RPS, engines restarted');
  if Canceled > 0 then
  begin
    DebugWrite(' (');
    DebugWriteDecimal(Canceled);
    DebugWrite(' contexts still running at the suspend canceled)');
  end;
  DebugWriteLine(', RC6');
  DebugEndMessage;
end;

end.
