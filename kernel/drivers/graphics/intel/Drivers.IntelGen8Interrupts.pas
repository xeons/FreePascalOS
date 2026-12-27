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

  The Gen8-style interrupts of the Gen9 LP chips follow Linux's
  drivers/gpu/drm/i915/i915_irq.c (gen8_irq_handler,
  gen8_master_intr_disable), gt/intel_gt_irq.c (gen8_gt_irq_handler,
  gen8_gt_irq_reset, gen8_gt_irq_postinstall) and
  include/drm/intel/intel_gmd_interrupt_regs.h:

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
  The GT's interrupts before Gen11 (docs/architecture/intel-graphics-gen9.md,
  "Interrupts"): one master register (GEN8_MASTER_IRQ, 44200h) holds the
  GT's banks (bits 0-6), the display pipes (16-18), the display port
  (20) and misc (22) bits with the master enable (31). Each GT bank is an
  ISR/IMR/IIR/IER quadruple at 44300h + 10h * bank: bank 0 the render
  engine (low half) and the copy engine (high half), bank 1 the video
  engines (VCS0 low, VCS1 high), bank 2 power management, bank 3 the
  video enhancement engine. An engine's event bit is its master bit
  (render 0, copy 1, video 2 and 3, video enhancement 6), so the engine
  side sees the same event mask either way. Called from
  Drivers.IntelInterrupts, which keeps the display's part.
}
unit Drivers.IntelGen8Interrupts;

{$mode objfpc}

interface

uses
  Drivers.IntelGpuState;

const
  Gen8MasterInterrupt = $44200;
  Gen8MasterInterruptControl = LongWord($80000000);
  Gen8PcuInterrupt = $40000000;
  Gen8DisplayPchInterrupt = $00800000;
  Gen8DisplayMiscInterrupt = $00400000;
  Gen8DisplayPortInterrupt = $00100000;
  Gen8DisplayPipeAInterrupt = $00010000;
  Gen8GtVideoEnhancementInterrupt = $40;
  Gen8GtGucInterrupt = $20;
  Gen8GtPmInterrupt = $10;
  Gen8GtVideo1Interrupt = $08;
  Gen8GtVideo0Interrupt = $04;
  Gen8GtCopyInterrupt = $02;
  Gen8GtRenderInterrupt = $01;
  Gen8GtInterrupts = $7F;
  { The engines' event bits (their master bits' positions). }
  Gen8RenderEventBit = 0;
  Gen8CopyEventBit = 1;
  Gen8Video0EventBit = 2;
  Gen8Video1EventBit = 3;
  Gen8VideoEnhancementEventBit = 6;

{ gen8_gt_irq_reset: every GT bank masked, disabled, acknowledged. }
procedure QuietGen8GtInterrupts(Gpu: PIntelGpu);
{ gen8_display_irq_reset's sources besides the pipes (EDP_PSR, the
  display port, misc) and gen8_irq_reset's PCU: masked, disabled,
  acknowledged twice (gen3_irq_reset). }
procedure QuietGen8DisplayInterrupts(Gpu: PIntelGpu);
{ gen8_gt_irq_handler: the GT banks Master names, each identity
  acknowledged and turned into engine or power management events.
  Device level: registers and atomics only. }
procedure TakeGen8GtInterrupts(Gpu: PIntelGpu; Master: LongWord);
{ gen8_gt_irq_postinstall's engine part: Bits (GT_RENDER_USER_INTERRUPT
  ...) enabled and unmasked for the render and copy engines (bank 0),
  the video engines present (bank 1) and the video enhancement engine
  (bank 3). }
procedure EnableGen8RenderInterrupts(Gpu: PIntelGpu; Bits: LongWord);
procedure EnableGen8VideoInterrupts(Gpu: PIntelGpu; Bits: LongWord; Video0, Video1, VideoEnhancement0: Boolean);
{ Bank 2: the RPS events enabled, all masked; then which are unmasked
  (gen6_gt_pm_enable_irq / gen6_gt_pm_unmask_irq on GEN8_GT_IMR(2):
  the PM bits unshifted). }
procedure SetGen8PmInterrupts(Gpu: PIntelGpu; Bits: LongWord);
procedure SetGen8PmInterruptMask(Gpu: PIntelGpu; Unmasked: LongWord);

{ bxt_hpd_detection_setup: PCH_PORT_HOTPLUG's detection on for the
  ports A to C that have an output in the VBT (all three without a VBT),
  inverted where the VBT says so; GEN8_DE_PORT_ISR's hotplug bits then
  show what is connected. Broxton and Gemini Lake only. }
procedure EnableGen9HotplugDetection(Gpu: PIntelGpu);
{ gen8_de_irq_handler's GEN8_DE_PORT_IIR part on Broxton and Gemini
  Lake, with bxt_hpd_irq_handler: the identity acknowledged, the
  hotplug pins that pulsed (BXT_DE_PORT_HOTPLUG_MASK) and PCH_PORT_HOTPLUG's
  long-pulse status (written back to clear it) noted in Gpu^.Gen9's
  pending masks. Device level: registers and atomics only; True when a
  pin pulsed. }
function TakeGen9PortInterrupts(Gpu: PIntelGpu): Boolean;
{ bdw_update_port_irq for the hotplug bits: the pins in Pins (bit =
  port A-C) unmasked in GEN8_DE_PORT_IMR, the others masked; the
  hotplug bits enabled in GEN8_DE_PORT_IER (gen8_de_irq_postinstall's
  de_port_enables) after the identity is cleared. }
procedure SetGen9HotplugInterrupts(Gpu: PIntelGpu; Pins: LongWord);

implementation

uses
  Runtime.Atomic,
  Drivers.IntelMmio,
  Drivers.IntelVbt;

const
  Gen8GtInterruptStatus = $44300;
  Gen8GtInterruptMask = $44304;
  Gen8GtInterruptIdentity = $44308;
  Gen8GtInterruptEnable = $4430C;
  GtBankApart = $10;
  GtBanks = 4;
  RenderBank = 0;
  VideoBank = 1;
  PmBank = 2;
  VideoEnhancementBank = 3;
  { GEN8_RCS_IRQ_SHIFT, GEN8_BCS_IRQ_SHIFT, GEN8_VCS0/1_IRQ_SHIFT,
    GEN8_VECS_IRQ_SHIFT. }
  LowHalfShift = 0;
  HighHalfShift = 16;
  HalfMask = $FFFF;
  AllMasked = LongWord($FFFFFFFF);
  { PCH_PORT_HOTPLUG (SHOTPLUG_CTL): PORTx_HOTPLUG_ENABLE and
    BXT_DDIx_HPD_INVERT of ports A, B and C. }
  PortHotplugControl = $C4030;
  HotplugPorts = 3;
  HotplugEnable: array[0..HotplugPorts - 1] of LongWord = (1 shl 28, 1 shl 4, 1 shl 12);
  HotplugInvert: array[0..HotplugPorts - 1] of LongWord = (1 shl 27, 1 shl 3, 1 shl 11);
  { PORTA/B/C_HOTPLUG_LONG_DETECT (the 2 of each status field). }
  HotplugLongDetect: array[0..HotplugPorts - 1] of LongWord = (2 shl 24, 2 shl 0, 2 shl 8);
  { GEN8_DE_PORT_IMR/IIR/IER and GEN8_DE_PORT_HOTPLUG(HPD_PORT_A) =
    bit 3 + port (BXT_DE_PORT_HOTPLUG_MASK: bits 3-5). }
  Gen8DisplayPortImr = $44444;
  Gen8DisplayPortIir = $44448;
  Gen8DisplayPortIer = $4444C;
  Gen8DisplayPortHotplugShift = 3;
  BroxtonDisplayPortHotplugMask = LongWord(7) shl Gen8DisplayPortHotplugShift;

  { EDP_PSR_IMR/IIR; GEN8_DE_MISC_IMR/IIR/IER; GEN8_PCU_IMR/IIR/IER. }
  EdpPsrImr = $64834;
  EdpPsrIir = $64838;
  Gen8DisplayMiscImr = $44464;
  Gen8DisplayMiscIir = $44468;
  Gen8DisplayMiscIer = $4446C;
  Gen8PcuImr = $444E4;
  Gen8PcuIir = $444E8;
  Gen8PcuIer = $444EC;

{ irq_reset / gen3_irq_reset. }
procedure ResetInterruptRegisters(Gpu: PIntelGpu; Imr, Iir, Ier: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, Imr, AllMasked);
  IntelRead32(Gpu^.Mmio, Imr);
  IntelWrite32(Gpu^.Mmio, Ier, 0);
  IntelWrite32(Gpu^.Mmio, Iir, AllMasked);
  IntelRead32(Gpu^.Mmio, Iir);
  IntelWrite32(Gpu^.Mmio, Iir, AllMasked);
  IntelRead32(Gpu^.Mmio, Iir);
end;

procedure QuietGen8DisplayInterrupts(Gpu: PIntelGpu);
begin
  IntelWrite32(Gpu^.Mmio, EdpPsrImr, AllMasked);
  IntelWrite32(Gpu^.Mmio, EdpPsrIir, AllMasked);
  ResetInterruptRegisters(Gpu, Gen8DisplayPortImr, Gen8DisplayPortIir, Gen8DisplayPortIer);
  ResetInterruptRegisters(Gpu, Gen8DisplayMiscImr, Gen8DisplayMiscIir, Gen8DisplayMiscIer);
  ResetInterruptRegisters(Gpu, Gen8PcuImr, Gen8PcuIir, Gen8PcuIer);
end;

function BankRegister(Base: LongWord; Bank: LongInt): LongWord;
begin
  Result := Base + LongWord(Bank) * GtBankApart;
end;

procedure QuietGen8GtInterrupts(Gpu: PIntelGpu);
var
  Bank: LongInt;
begin
  for Bank := 0 to GtBanks - 1 do
  begin
    IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptMask, Bank), AllMasked);
    IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptEnable, Bank), 0);
    { Twice, as gen3_irq_reset does: the IIR can hold a second event
      queued behind the first. }
    IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, Bank), AllMasked);
    IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, Bank), AllMasked);
  end;
end;

procedure NoteEngine(Gpu: PIntelGpu; Identity: LongWord; EventBit: LongInt);
begin
  if (Identity and HalfMask) <> 0 then
    AtomicOr(Gpu^.PendingEngineEvents, PtrUInt(1) shl EventBit);
end;

procedure TakeGen8GtInterrupts(Gpu: PIntelGpu; Master: LongWord);
var
  Identity: LongWord;
begin
  if (Master and (Gen8GtRenderInterrupt or Gen8GtCopyInterrupt)) <> 0 then
  begin
    Identity := IntelRead32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, RenderBank));
    if Identity <> 0 then
    begin
      NoteEngine(Gpu, Identity shr LowHalfShift, Gen8RenderEventBit);
      NoteEngine(Gpu, Identity shr HighHalfShift, Gen8CopyEventBit);
      IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, RenderBank), Identity);
    end;
  end;
  if (Master and (Gen8GtVideo0Interrupt or Gen8GtVideo1Interrupt)) <> 0 then
  begin
    Identity := IntelRead32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, VideoBank));
    if Identity <> 0 then
    begin
      NoteEngine(Gpu, Identity shr LowHalfShift, Gen8Video0EventBit);
      NoteEngine(Gpu, Identity shr HighHalfShift, Gen8Video1EventBit);
      IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, VideoBank), Identity);
    end;
  end;
  if (Master and Gen8GtVideoEnhancementInterrupt) <> 0 then
  begin
    Identity := IntelRead32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, VideoEnhancementBank));
    if Identity <> 0 then
    begin
      NoteEngine(Gpu, Identity shr LowHalfShift, Gen8VideoEnhancementEventBit);
      IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, VideoEnhancementBank), Identity);
    end;
  end;
  if (Master and (Gen8GtPmInterrupt or Gen8GtGucInterrupt)) <> 0 then
  begin
    Identity := IntelRead32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, PmBank));
    if Identity <> 0 then
    begin
      { gen6_rps_irq_handler: masked until the GT worker has served
        them (the GuC's high half is never enabled). }
      IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptMask, PmBank), AllMasked);
      AtomicOr(Gpu^.PendingPmEvents, PtrUInt(Identity and HalfMask));
      IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptIdentity, PmBank), Identity);
    end;
  end;
end;

procedure EnableGen8RenderInterrupts(Gpu: PIntelGpu; Bits: LongWord);
var
  Both: LongWord;
begin
  Both := (Bits shl LowHalfShift) or (Bits shl HighHalfShift);
  IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptEnable, RenderBank), Both);
  IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptMask, RenderBank), not Both);
end;

procedure EnableGen8VideoInterrupts(Gpu: PIntelGpu; Bits: LongWord; Video0, Video1, VideoEnhancement0: Boolean);
var
  Video: LongWord;
begin
  Video := 0;
  if Video0 then
    Video := Video or (Bits shl LowHalfShift);
  if Video1 then
    Video := Video or (Bits shl HighHalfShift);
  IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptEnable, VideoBank), Video);
  IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptMask, VideoBank), not Video);
  if VideoEnhancement0 then
  begin
    IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptEnable, VideoEnhancementBank), Bits shl LowHalfShift);
    IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptMask, VideoEnhancementBank), not (Bits shl LowHalfShift));
  end;
end;

procedure SetGen8PmInterrupts(Gpu: PIntelGpu; Bits: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptEnable, PmBank), Bits and HalfMask);
  IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptMask, PmBank), AllMasked);
end;

procedure SetGen8PmInterruptMask(Gpu: PIntelGpu; Unmasked: LongWord);
begin
  IntelWrite32(Gpu^.Mmio, BankRegister(Gen8GtInterruptMask, PmBank), not (Unmasked and HalfMask));
end;

procedure EnableGen9HotplugDetection(Gpu: PIntelGpu);
var
  Port: LongInt;
  Child: PIntelVbtChild;
  Mask: LongWord;
  Enables: LongWord;
begin
  Mask := 0;
  Enables := 0;
  for Port := 0 to HotplugPorts - 1 do
  begin
    Mask := Mask or HotplugEnable[Port] or HotplugInvert[Port];
    { intel_hpd_hotplug_enables: one per encoder, and an encoder per
      VBT output (or per port when the VBT is missing). }
    Child := nil;
    if Gpu^.Vbt.Valid then
    begin
      Child := FindVbtChildOfPort(Gpu^.Vbt, Port);
      if Child = nil then
        Continue;
    end;
    Enables := Enables or HotplugEnable[Port];
    if (Child <> nil) and Child^.HotplugInverted then
      Enables := Enables or HotplugInvert[Port];
  end;
  IntelWrite32(Gpu^.Mmio, PortHotplugControl,
    (IntelRead32(Gpu^.Mmio, PortHotplugControl) and not Mask) or Enables);
end;

function TakeGen9PortInterrupts(Gpu: PIntelGpu): Boolean;
var
  Identity: LongWord;
  Trigger: LongWord;
  Status: LongWord;
  Long: LongWord;
  Port: LongInt;
begin
  Result := False;
  Identity := IntelRead32(Gpu^.Mmio, Gen8DisplayPortIir);
  if Identity = 0 then
    Exit;
  IntelWrite32(Gpu^.Mmio, Gen8DisplayPortIir, Identity);
  Trigger := (Identity and BroxtonDisplayPortHotplugMask) shr Gen8DisplayPortHotplugShift;
  if Trigger = 0 then
    Exit;
  { intel_de_rmw(PCH_PORT_HOTPLUG, 0, 0): the status bits are sticky
    until written back. }
  Status := IntelRead32(Gpu^.Mmio, PortHotplugControl);
  IntelWrite32(Gpu^.Mmio, PortHotplugControl, Status);
  Long := 0;
  for Port := 0 to HotplugPorts - 1 do
    if ((Trigger and (LongWord(1) shl Port)) <> 0) and ((Status and HotplugLongDetect[Port]) <> 0) then
      Long := Long or (LongWord(1) shl Port);
  AtomicOr(Gpu^.Gen9.PendingHotplugLong, Long);
  AtomicOr(Gpu^.Gen9.PendingHotplugPins, Trigger);
  Result := True;
end;

procedure SetGen9HotplugInterrupts(Gpu: PIntelGpu; Pins: LongWord);
var
  Unmasked: LongWord;
begin
  Unmasked := (Pins shl Gen8DisplayPortHotplugShift) and BroxtonDisplayPortHotplugMask;
  if (IntelRead32(Gpu^.Mmio, Gen8DisplayPortIer) and BroxtonDisplayPortHotplugMask) <> BroxtonDisplayPortHotplugMask then
  begin
    IntelWrite32(Gpu^.Mmio, Gen8DisplayPortImr,
      IntelRead32(Gpu^.Mmio, Gen8DisplayPortImr) or BroxtonDisplayPortHotplugMask);
    { Twice, as gen3_irq_reset: a second event can queue behind one. }
    IntelWrite32(Gpu^.Mmio, Gen8DisplayPortIir, BroxtonDisplayPortHotplugMask);
    IntelWrite32(Gpu^.Mmio, Gen8DisplayPortIir, BroxtonDisplayPortHotplugMask);
    IntelWrite32(Gpu^.Mmio, Gen8DisplayPortIer,
      IntelRead32(Gpu^.Mmio, Gen8DisplayPortIer) or BroxtonDisplayPortHotplugMask);
  end;
  IntelWrite32(Gpu^.Mmio, Gen8DisplayPortImr,
    (IntelRead32(Gpu^.Mmio, Gen8DisplayPortImr) and not BroxtonDisplayPortHotplugMask) or
    (BroxtonDisplayPortHotplugMask and not Unmasked));
end;

end.
