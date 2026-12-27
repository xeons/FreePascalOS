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

  The order of the handler follows Linux's drivers/gpu/drm/i915/i915_irq.c
  (gen11_irq_handler), display/intel_display_irq.c and gt/intel_gt_irq.c
  (gen11_gt_identity_handler):

  Copyright 2003 Tungsten Graphics, Inc., Cedar Park, Texas.
  Copyright 2019 Intel Corporation
  All Rights Reserved.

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
  The Intel GPU's interrupt (docs/architecture/intel-graphics.md, "Bring-up order"), one MSI
  vector. Before Gen11 (Gen9 LP) the master register and the GT's banks
  are Gen8's (Drivers.IntelGen8Interrupts); the pipes' are the same. The handler runs at device level: it turns the master interrupt
  off, takes each display pipe's identity bits (acknowledging them) and
  each GT source's identity (through the selector, acknowledging it),
  remembers them, turns the master back on and queues a deferred call;
  that call (dispatch level) hands vblanks and flips to the KMS side and
  engine completions to the GT side through the routines given here, and
  counts and logs FIFO underruns.

  A pipe's interrupts are enabled (IER) for vblank, plane 1's flip and
  underruns from the start and masked (IMR) but the underrun; vblanks are
  unmasked while someone wants them.
}
unit Drivers.IntelInterrupts;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

type
  TIntelPipeEventRoutine = procedure(Gpu: PIntelGpu; Pipe: LongInt; Events: LongWord);
  TIntelEngineEventRoutine = procedure(Gpu: PIntelGpu; Events: QWord);

{ Quiets every interrupt source, then connects the MSI vector and turns
  the display's interrupts on. False (logged) without MSI. }
function ConnectIntelInterrupts(Gpu: PIntelGpu; PipeEvents: TIntelPipeEventRoutine;
  EngineEvents: TIntelEngineEventRoutine): Boolean;
{ Unmasks / masks the vblank interrupt of Pipe (any level up to
  dispatch). }
procedure UnmaskIntelPipeVblank(Gpu: PIntelGpu; Pipe: LongInt);
procedure MaskIntelPipeVblank(Gpu: PIntelGpu; Pipe: LongInt);
{ Enables an engine source's interrupt bits (render and copy share one
  register: the render engine's in the high half). }
procedure EnableIntelRenderInterrupts(Gpu: PIntelGpu; Bits: LongWord);
{ The video engines' (VCS0/VCS1 pair, VCS2/VCS3 pair, VECS0/VECS1 pair)
  for the pairs with an engine present. }
procedure EnableIntelVideoInterrupts(Gpu: PIntelGpu; Bits: LongWord; Video0, Video2, VideoEnhancement0: Boolean);
{ The GT power management interrupt bits enabled (RPS thresholds; 0:
  none), all masked; then which are unmasked. }
procedure SetIntelPmInterrupts(Gpu: PIntelGpu; Bits: LongWord);
procedure SetIntelPmInterruptMask(Gpu: PIntelGpu; Unmasked: LongWord);
{ The display's interrupts on again as at start (after waking). }
procedure ReenableIntelInterrupts(Gpu: PIntelGpu);
{ Everything off (before the device is given up or suspended). On Gen9
  LP (gen8_irq_reset) the pipes powered, the display port, misc and
  PCU sources too. }
procedure QuietIntelInterrupts(Gpu: PIntelGpu);
{ intel_irq_uninstall: quieted, the vector disconnected (the handler has
  returned when this does), the deferred call cancelled. Passive level. }
procedure DisconnectIntelInterrupts(Gpu: PIntelGpu);
{ gen8_irq_power_well_post_enable / _pre_disable: the interrupt
  registers of the pipes in PipeMask (bit = pipe), which a power well
  holds, written again after it came on and reset before it goes off.
  Passive level. }
procedure RestoreIntelPipeInterrupts(Gpu: PIntelGpu; PipeMask: LongWord);
procedure ResetIntelPipeInterrupts(Gpu: PIntelGpu; PipeMask: LongWord);

implementation

uses
  Runtime.Atomic,
  Kernel.Interrupts,
  Kernel.Arch.TrapFrame,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Events,
  Io.PciMessageInterrupts,
  Debug.Output,
  Drivers.IntelRegisters,
  Drivers.IntelDisplayRegisters,
  Drivers.IntelMmio,
  Drivers.IntelTypecDisplay,
  Drivers.IntelGen8Interrupts;

const
  PipeEnabledEvents = PipeInterruptVblank or PipeInterruptPlane1FlipDone or PipeInterruptFifoUnderrun;
  IdentityWaitMicroseconds = 100;
  UnderrunsToLog = 8;
  AllMasked = LongWord($FFFFFFFF);
  { HSW_PWR_WELL_CTL_STATE(SKL_PW_CTL_IDX_PW_2). }
  Gen9PowerWell2State = LongWord(1) shl 30;

var
  PipeEventRoutine: TIntelPipeEventRoutine;
  EngineEventRoutine: TIntelEngineEventRoutine;

{ Before Gen11 the master register is the display's control register's
  place (44200h), with the GT's banks in its low bits. }
function HasGen8Interrupts(Gpu: PIntelGpu): Boolean;
begin
  Result := Gpu^.Facts.GraphicsVersion < 11;
end;

{ Gen9 LP: pipes B and C are in power well 2 (its state bit in
  HSW_PWR_WELL_CTL2). }
function PipePowered(Gpu: PIntelGpu; Pipe: LongInt): Boolean;
begin
  Result := not Gpu^.Facts.IsGen9LowPower or (Pipe = 0) or
    ((IntelRead32(Gpu^.Mmio, PowerWellDriverRequests) and Gen9PowerWell2State) <> 0);
end;

procedure ResetPipeRegisters(Gpu: PIntelGpu; Pipe: LongInt);
begin
  IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptMask, Pipe), AllMasked);
  IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptEnable, Pipe), 0);
  IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptIdentity, Pipe), AllMasked);
  IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptIdentity, Pipe), AllMasked);
end;

procedure QuietIntelInterrupts(Gpu: PIntelGpu);
var
  Pipe: LongInt;
begin
  if not HasGen8Interrupts(Gpu) then
    IntelWrite32(Gpu^.Mmio, Gen11GraphicsMasterInterrupt, 0);
  IntelWrite32(Gpu^.Mmio, DisplayInterruptControl, 0);
  for Pipe := 0 to Gpu^.Facts.PipeCount - 1 do
    if PipePowered(Gpu, Pipe) then
      ResetPipeRegisters(Gpu, Pipe);
  if HasGen8Interrupts(Gpu) then
  begin
    QuietGen8GtInterrupts(Gpu);
    if Gpu^.Facts.IsGen9LowPower then
      QuietGen8DisplayInterrupts(Gpu);
    Exit;
  end;
  IntelWrite32(Gpu^.Mmio, Gen11RenderCopyInterruptEnable, 0);
  IntelWrite32(Gpu^.Mmio, Gen11RenderInterruptMask, AllMasked);
  IntelWrite32(Gpu^.Mmio, Gen11CopyInterruptMask, AllMasked);
  IntelWrite32(Gpu^.Mmio, Gen11VideoInterruptEnable, 0);
  IntelWrite32(Gpu^.Mmio, Gen11Video01InterruptMask, AllMasked);
  IntelWrite32(Gpu^.Mmio, Gen11Video23InterruptMask, AllMasked);
  IntelWrite32(Gpu^.Mmio, Gen11VideoEnhancement01InterruptMask, AllMasked);
  IntelWrite32(Gpu^.Mmio, Gen11GpmInterruptEnable, 0);
  IntelWrite32(Gpu^.Mmio, Gen11GpmInterruptMask, AllMasked);
end;

{ One GT source's identity (gen11_gt_engine_identity): selected, then
  valid within a few microseconds; acknowledged by writing it back. }
function TakeGtIdentity(Gpu: PIntelGpu; Bank, Bit: LongInt): LongWord;
var
  Selector: LongWord;
  Identity: LongWord;
begin
  Selector := Gen11InterruptSelector0 + LongWord(Bank) * 4;
  Identity := Gen11InterruptIdentity0 + LongWord(Bank) * 4;
  IntelWrite32(Gpu^.Mmio, Selector, LongWord(1) shl Bit);
  if not IntelSpinFor(Gpu^.Mmio, Identity, Gen11InterruptDataValid, Gen11InterruptDataValid,
     IdentityWaitMicroseconds) then
    Exit(0);
  Result := IntelRead32(Gpu^.Mmio, Identity);
  IntelWrite32(Gpu^.Mmio, Identity, Gen11InterruptDataValid);
end;

{ gen11_gt_bank_handler: every source pending in the bank's dword, its
  identity taken; the dword cleared after. Engine sources become event
  bits (bank * 32 + bit), the GT's power management source a PM event. }
procedure TakeGtBank(Gpu: PIntelGpu; Bank: LongInt);
var
  Pending: LongWord;
  Bit: LongInt;
  Identity: LongWord;
  Dword: LongWord;
begin
  Dword := Gen11GtInterruptDword0 + LongWord(Bank) * 4;
  Pending := IntelRead32(Gpu^.Mmio, Dword);
  if Pending = 0 then
    Exit;
  for Bit := 0 to 31 do
    if (Pending and (LongWord(1) shl Bit)) <> 0 then
    begin
      Identity := TakeGtIdentity(Gpu, Bank, Bit);
      if (Bank = 0) and (Bit = Gen11SourceGtPm) then
      begin
        { gen11_rps_irq_handler: masked until the GT worker has served
          them. }
        IntelWrite32(Gpu^.Mmio, Gen11GpmInterruptMask, $FFFF0000);
        AtomicOr(Gpu^.PendingPmEvents, PtrUInt(Identity and Gen11InterruptEngineMask));
      end
      else if (Identity and Gen11InterruptEngineMask) <> 0 then
        AtomicOr(Gpu^.PendingEngineEvents, PtrUInt(1) shl (Bank * 32 + Bit));
    end;
  IntelWrite32(Gpu^.Mmio, Dword, Pending);
end;

{ The pipes' identities the control (or Gen8 master) word names. }
procedure TakePipeIdentities(Gpu: PIntelGpu; Control: LongWord);
var
  Pipe: LongInt;
  Identity: LongWord;
begin
  for Pipe := 0 to Gpu^.Facts.PipeCount - 1 do
    if (Control and (DisplayInterruptPipeA shl Pipe)) <> 0 then
    begin
      Identity := IntelRead32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptIdentity, Pipe));
      if Identity <> 0 then
      begin
        IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptIdentity, Pipe), Identity);
        AtomicOr(Gpu^.PendingPipeEvents[Pipe], Identity);
      end;
    end;
end;

procedure TakeDisplayInterrupts(Gpu: PIntelGpu);
var
  Control: LongWord;
begin
  Control := IntelRead32(Gpu^.Mmio, DisplayInterruptControl);
  if Control = 0 then
    Exit;
  IntelWrite32(Gpu^.Mmio, DisplayInterruptControl, 0);
  TakePipeIdentities(Gpu, Control);
  TakeIntelTypecInterrupts(Gpu, Control);
  IntelWrite32(Gpu^.Mmio, DisplayInterruptControl, DisplayInterruptEnable);
end;

{ gen8_irq_handler: the master off, its level indications sampled, the
  GT's banks and the display pipes taken, the master on again. }
procedure HandleGen8Interrupt(Gpu: PIntelGpu);
var
  Master: LongWord;
begin
  IntelWrite32(Gpu^.Mmio, Gen8MasterInterrupt, 0);
  Master := IntelRead32(Gpu^.Mmio, Gen8MasterInterrupt) and not Gen8MasterInterruptControl;
  if Master <> 0 then
  begin
    AtomicIncrement(Gpu^.InterruptCount);
    TakeGen8GtInterrupts(Gpu, Master);
    if (Master and not LongWord(Gen8GtInterrupts)) <> 0 then
      TakePipeIdentities(Gpu, Master);
    if ((Master and Gen8DisplayPortInterrupt) <> 0) and Gpu^.Facts.IsGen9LowPower then
      TakeGen9PortInterrupts(Gpu);
  end;
  IntelWrite32(Gpu^.Mmio, Gen8MasterInterrupt, Gen8MasterInterruptControl);
  if Master <> 0 then
    QueueDeferredCall(Gpu^.InterruptCall);
end;

procedure HandleIntelInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Gpu: PIntelGpu;
  Master: LongWord;
begin
  Gpu := PIntelGpu(Context);
  if HasGen8Interrupts(Gpu) then
  begin
    HandleGen8Interrupt(Gpu);
    Exit;
  end;
  IntelWrite32(Gpu^.Mmio, Gen11GraphicsMasterInterrupt, 0);
  Master := IntelRead32(Gpu^.Mmio, Gen11GraphicsMasterInterrupt);
  if Master <> 0 then
  begin
    AtomicIncrement(Gpu^.InterruptCount);
    if (Master and Gen11GtDword0Interrupt) <> 0 then
      TakeGtBank(Gpu, 0);
    if (Master and Gen11GtDword1Interrupt) <> 0 then
      TakeGtBank(Gpu, 1);
    if (Master and Gen11DisplayInterrupt) <> 0 then
      TakeDisplayInterrupts(Gpu);
  end;
  IntelWrite32(Gpu^.Mmio, Gen11GraphicsMasterInterrupt, Gen11MasterInterruptEnable);
  if Master <> 0 then
    QueueDeferredCall(Gpu^.InterruptCall);
end;

procedure LogUnderrun(Gpu: PIntelGpu; Pipe: LongInt);
begin
  AtomicIncrement(Gpu^.UnderrunCount);
  if Gpu^.UnderrunsLogged >= UnderrunsToLog then
    Exit;
  Inc(Gpu^.UnderrunsLogged);
  DebugBeginMessage;
  DebugWriteTag('intel');
  DebugWrite('pipe ');
  DebugWrite(PipeLetter(Pipe));
  DebugWrite(' FIFO underrun');
  if Gpu^.UnderrunsLogged = UnderrunsToLog then
    DebugWrite(' (no more will be logged)');
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure RunInterruptCall(Context: Pointer);
var
  Gpu: PIntelGpu;
  Pipe: LongInt;
  Events: LongWord;
  EngineEvents: QWord;
  PmEvents: LongWord;
begin
  Gpu := PIntelGpu(Context);
  for Pipe := 0 to MaximumIntelPipes - 1 do
  begin
    Events := LongWord(AtomicExchange(Gpu^.PendingPipeEvents[Pipe], 0));
    if Events = 0 then
      Continue;
    if (Events and PipeInterruptFifoUnderrun) <> 0 then
      LogUnderrun(Gpu, Pipe);
    if Assigned(PipeEventRoutine) then
      PipeEventRoutine(Gpu, Pipe, Events);
  end;
  EngineEvents := QWord(AtomicExchange(Gpu^.PendingEngineEvents, 0));
  if (EngineEvents <> 0) and Assigned(EngineEventRoutine) then
    EngineEventRoutine(Gpu, EngineEvents);
  PmEvents := LongWord(AtomicExchange(Gpu^.PendingPmEvents, 0));
  if PmEvents <> 0 then
    SignalEvent(Gpu^.WorkerWakeup);
  { The hotplug thread takes the pins (intel_hpd_irq_handler's work). }
  if Gpu^.Gen9.PendingHotplugPins <> 0 then
    SignalEvent(Gpu^.Gen9.HotplugWakeup);
  if Gpu^.PendingTypecPins <> 0 then
    SignalEvent(Gpu^.TypecWakeup);
end;

procedure WritePipeMask(Gpu: PIntelGpu; Pipe: LongInt);
begin
  IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptMask, Pipe),
    not Gpu^.PipeInterruptsUnmasked[Pipe]);
end;

procedure UnmaskIntelPipeVblank(Gpu: PIntelGpu; Pipe: LongInt);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLockAtLevel(Gpu^.PipeInterruptLock, DeviceLevelHighest);
  Gpu^.PipeInterruptsUnmasked[Pipe] := Gpu^.PipeInterruptsUnmasked[Pipe] or PipeInterruptVblank;
  WritePipeMask(Gpu, Pipe);
  ReleaseSpinLock(Gpu^.PipeInterruptLock, PreviousLevel);
end;

procedure MaskIntelPipeVblank(Gpu: PIntelGpu; Pipe: LongInt);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLockAtLevel(Gpu^.PipeInterruptLock, DeviceLevelHighest);
  Gpu^.PipeInterruptsUnmasked[Pipe] := Gpu^.PipeInterruptsUnmasked[Pipe] and not LongWord(PipeInterruptVblank);
  WritePipeMask(Gpu, Pipe);
  ReleaseSpinLock(Gpu^.PipeInterruptLock, PreviousLevel);
end;

procedure EnableIntelRenderInterrupts(Gpu: PIntelGpu; Bits: LongWord);
begin
  if HasGen8Interrupts(Gpu) then
  begin
    EnableGen8RenderInterrupts(Gpu, Bits);
    Exit;
  end;
  { Both halves enabled (render high, copy low); both engines' masks
    take the high half, as gen11_gt_irq_postinstall writes them. }
  IntelWrite32(Gpu^.Mmio, Gen11RenderCopyInterruptEnable, (Bits shl 16) or Bits);
  IntelWrite32(Gpu^.Mmio, Gen11RenderInterruptMask, not (Bits shl 16));
  IntelWrite32(Gpu^.Mmio, Gen11CopyInterruptMask, not (Bits shl 16));
end;

procedure EnableIntelVideoInterrupts(Gpu: PIntelGpu; Bits: LongWord; Video0, Video2, VideoEnhancement0: Boolean);
begin
  if HasGen8Interrupts(Gpu) then
  begin
    { Gen9's second video engine is VCS1 (none on Gen9 LP). }
    EnableGen8VideoInterrupts(Gpu, Bits, Video0, Video2, VideoEnhancement0);
    Exit;
  end;
  { gen11_gt_irq_postinstall: both halves enabled; the masks of the pairs
    with an engine present opened for both halves. }
  IntelWrite32(Gpu^.Mmio, Gen11VideoInterruptEnable, (Bits shl 16) or Bits);
  if Video0 then
    IntelWrite32(Gpu^.Mmio, Gen11Video01InterruptMask, not ((Bits shl 16) or Bits));
  if Video2 then
    IntelWrite32(Gpu^.Mmio, Gen11Video23InterruptMask, not ((Bits shl 16) or Bits));
  if VideoEnhancement0 then
    IntelWrite32(Gpu^.Mmio, Gen11VideoEnhancement01InterruptMask, not ((Bits shl 16) or Bits));
end;

procedure SetIntelPmInterrupts(Gpu: PIntelGpu; Bits: LongWord);
begin
  if HasGen8Interrupts(Gpu) then
  begin
    SetGen8PmInterrupts(Gpu, Bits);
    Exit;
  end;
  { The GT's power management events (GEN11_GPM_WGBOXPERF): the PM
    bits in the upper half (intel_gt_pm_irq.c); masked until asked. }
  IntelWrite32(Gpu^.Mmio, Gen11GpmInterruptEnable, (Bits and $FFFF) shl 16);
  IntelWrite32(Gpu^.Mmio, Gen11GpmInterruptMask, $FFFF0000);
end;

procedure SetIntelPmInterruptMask(Gpu: PIntelGpu; Unmasked: LongWord);
begin
  if HasGen8Interrupts(Gpu) then
  begin
    SetGen8PmInterruptMask(Gpu, Unmasked);
    Exit;
  end;
  IntelWrite32(Gpu^.Mmio, Gen11GpmInterruptMask, ((not Unmasked) and $FFFF) shl 16);
end;

procedure RestoreIntelPipeInterrupts(Gpu: PIntelGpu; PipeMask: LongWord);
var
  Pipe: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  if not Gpu^.InterruptsConnected then
    Exit;
  PreviousLevel := AcquireSpinLockAtLevel(Gpu^.PipeInterruptLock, DeviceLevelHighest);
  for Pipe := 0 to Gpu^.Facts.PipeCount - 1 do
    if (PipeMask and (LongWord(1) shl Pipe)) <> 0 then
    begin
      IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptEnable, Pipe), PipeEnabledEvents);
      WritePipeMask(Gpu, Pipe);
      IntelRead32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptMask, Pipe));
    end;
  ReleaseSpinLock(Gpu^.PipeInterruptLock, PreviousLevel);
end;

procedure ResetIntelPipeInterrupts(Gpu: PIntelGpu; PipeMask: LongWord);
var
  Pipe: LongInt;
  PreviousLevel: TPriorityLevel;
begin
  if not Gpu^.InterruptsConnected then
    Exit;
  PreviousLevel := AcquireSpinLockAtLevel(Gpu^.PipeInterruptLock, DeviceLevelHighest);
  for Pipe := 0 to Gpu^.Facts.PipeCount - 1 do
    if (PipeMask and (LongWord(1) shl Pipe)) <> 0 then
      ResetPipeRegisters(Gpu, Pipe);
  ReleaseSpinLock(Gpu^.PipeInterruptLock, PreviousLevel);
end;

procedure ReenableIntelInterrupts(Gpu: PIntelGpu);
var
  Pipe: LongInt;
begin
  if not Gpu^.InterruptsConnected then
    Exit;
  for Pipe := 0 to Gpu^.Facts.PipeCount - 1 do
    if PipePowered(Gpu, Pipe) then
    begin
      WritePipeMask(Gpu, Pipe);
      IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptEnable, Pipe), PipeEnabledEvents);
    end;
  { Gen8: this is the master's enable. }
  IntelWrite32(Gpu^.Mmio, DisplayInterruptControl, DisplayInterruptEnable);
  if not HasGen8Interrupts(Gpu) then
    IntelWrite32(Gpu^.Mmio, Gen11GraphicsMasterInterrupt, Gen11MasterInterruptEnable);
end;

function ConnectIntelInterrupts(Gpu: PIntelGpu; PipeEvents: TIntelPipeEventRoutine;
  EngineEvents: TIntelEngineEventRoutine): Boolean;
var
  Pipe: LongInt;
begin
  PipeEventRoutine := PipeEvents;
  EngineEventRoutine := EngineEvents;
  InitializeSpinLock(Gpu^.PipeInterruptLock);
  InitializeDeferredCall(Gpu^.InterruptCall, @RunInterruptCall, Gpu);
  QuietIntelInterrupts(Gpu);
  Result := ConnectPciMessageInterrupt(Gpu^.Pci, @HandleIntelInterrupt, Gpu);
  if not Result then
  begin
    DebugBeginMessage;
    DebugWriteTag('intel');
    DebugWriteLine('no MSI vector: vblanks come from the KMS core''s timer');
    DebugEndMessage;
    Exit;
  end;
  for Pipe := 0 to Gpu^.Facts.PipeCount - 1 do
  begin
    Gpu^.PipeInterruptsUnmasked[Pipe] := PipeInterruptFifoUnderrun;
    WritePipeMask(Gpu, Pipe);
    IntelWrite32(Gpu^.Mmio, PipeInterruptRegister(PipeInterruptEnable, Pipe), PipeEnabledEvents);
  end;
  { Gen8: this is the master's enable. }
  IntelWrite32(Gpu^.Mmio, DisplayInterruptControl, DisplayInterruptEnable);
  if not HasGen8Interrupts(Gpu) then
    IntelWrite32(Gpu^.Mmio, Gen11GraphicsMasterInterrupt, Gen11MasterInterruptEnable);
  Gpu^.InterruptsConnected := True;
end;

procedure DisconnectIntelInterrupts(Gpu: PIntelGpu);
begin
  QuietIntelInterrupts(Gpu);
  if not Gpu^.InterruptsConnected then
    Exit;
  DisconnectPciMessageInterrupt(Gpu^.Pci, @HandleIntelInterrupt, Gpu);
  CancelDeferredCall(Gpu^.InterruptCall);
  Gpu^.InterruptsConnected := False;
end;

end.
