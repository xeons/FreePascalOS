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

  The register offsets and fields are those of Linux's
  drivers/gpu/drm/i915/i915_reg.h, gt/intel_gt_regs.h,
  gt/uc/intel_guc_reg.h, include/drm/intel/i915_drm.h and
  include/drm/intel/intel_gmd_interrupt_regs.h:

  Copyright 2003 Tungsten Graphics, Inc., Cedar Park, Texas.
  Copyright 2019-2023 Intel Corporation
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
  The Gen12 registers outside the display engine the Intel driver uses
  (docs/architecture/intel-graphics.md, "The Intel driver"): PCI configuration words, the
  master interrupt, forcewake, the GGTT's flush, the GT's interrupt
  identities. The display's are in Drivers.IntelDisplayRegisters.
}
unit Drivers.IntelRegisters;

{$mode objfpc}

interface

const
  { --- PCI configuration space of the display controller ----------------- }

  { GGC, the graphics control word (SNB_GMCH_CTRL): GGMS (the GGTT's
    stolen size, 2^GGMS MiB), GMS (the data stolen memory's). }
  IntelConfigGraphicsControl = $50;
  IntelGgmsShift = 6;
  IntelGgmsMask = $3;
  IntelGmsShift = 8;
  IntelGmsMask = $FF;
  IntelVgaDisable = $02;
  { BDSM, the base of the data stolen memory (64 bits from Gen11). }
  IntelConfigStolenBaseLow = $C0;
  IntelConfigStolenBaseHigh = $C4;
  { Before Gen11 BDSM is one dword at 5Ch (INTEL_BSM). }
  IntelConfigGen9StolenBase = $5C;
  IntelStolenBaseMask = $FFF00000;
  { ASLS, the OpRegion's physical address. }
  IntelConfigOpRegion = $FC;

  { The BARs. }
  IntelRegistersBar = 0;
  IntelApertureBar = 2;
  { The GGTT's entries are in the upper half of BAR 0. }
  IntelGgttOffsetInBar = 8 * 1024 * 1024;
  IntelRegistersSize = 4 * 1024 * 1024;

  { --- The master interrupt (Gen11+) --------------------------------------- }

  Gen11GraphicsMasterInterrupt = $190010;
  Gen11MasterInterruptEnable = LongWord($80000000);
  Gen11PcuInterrupt = $40000000;
  Gen11GuMiscInterrupt = $20000000;
  Gen11DisplayInterrupt = $00010000;
  Gen11GtDword1Interrupt = $00000002;
  Gen11GtDword0Interrupt = $00000001;

  Gen11GuMiscIir = $444F8;
  Gen11GuMiscIer = $444FC;

  { The GT's interrupts: two dwords of pending sources, each source's
    identity read through the selector. }
  Gen11GtInterruptDword0 = $190018;
  Gen11GtInterruptDword1 = $19001C;
  Gen11InterruptSelector0 = $190070;
  Gen11InterruptSelector1 = $190074;
  Gen11InterruptIdentity0 = $190060;
  Gen11InterruptIdentity1 = $190064;
  Gen11InterruptDataValid = LongWord($80000000);
  Gen11InterruptEngineMask = $FFFF;
  { Bits of dword 0. }
  Gen11SourceRender0 = 0;
  Gen11SourceCopy0 = 15;
  Gen11SourceGuc = 25;
  Gen11SourceGtPm = 16;
  { Enables (high half: the first engine, low half: the second) and masks. }
  Gen11RenderCopyInterruptEnable = $190030;
  Gen11VideoInterruptEnable = $190034;
  Gen11GucInterruptEnable = $190038;
  Gen11GpmInterruptEnable = $19003C;
  Gen11CryptoInterruptEnable = $190040;
  Gen11GunitInterruptEnable = $190044;
  Gen12ComputeInterruptEnable = $190048;
  Gen11RenderInterruptMask = $190090;
  Gen11CopyInterruptMask = $1900A0;
  Gen11Video01InterruptMask = $1900A8;
  Gen11Video23InterruptMask = $1900AC;
  Gen11VideoEnhancement01InterruptMask = $1900D0;
  Gen11GucInterruptMask = $1900E8;
  Gen11GpmInterruptMask = $1900EC;
  Gen11CryptoInterruptMask = $1900F0;
  Gen11GunitInterruptMask = $1900F4;
  { An engine's interrupt bits (in its identity and its enable/mask):
    i915_reg.h's GT_RENDER_USER_INTERRUPT, GT_CONTEXT_SWITCH_INTERRUPT,
    GT_WAIT_SEMAPHORE_INTERRUPT (bit 11) and GT_CS_MASTER_ERROR_INTERRUPT
    (bit 3). }
  GtRenderUserInterrupt = $0001;
  GtContextSwitchInterrupt = $0100;
  GtWaitOnSemaphoreInterrupt = $0800;
  GtCsMasterErrorInterrupt = $0008;

  { --- Forcewake ------------------------------------------------------------- }

  ForcewakeRenderRequest = $A278;
  ForcewakeRenderAcknowledge = $0D84;
  ForcewakeGtRequest = $A188;
  ForcewakeGtAcknowledge = $130044;
  ForcewakeVideoRequestBase = $A540;
  ForcewakeVideoAcknowledgeBase = $0D50;
  ForcewakeVideoEnhancementRequestBase = $A560;
  ForcewakeVideoEnhancementAcknowledgeBase = $0D70;
  { Gen9: FORCEWAKE_MEDIA_GEN9 and FORCEWAKE_ACK_MEDIA_GEN9. }
  Gen9ForcewakeMediaRequest = $A270;
  Gen9ForcewakeMediaAcknowledge = $0D88;
  ForcewakeKernel = $0001;
  ForcewakeKernelFallback = $8000;

  { --- Memory and the GGTT --------------------------------------------------- }

  { The GGTT's write buffer flushed and its TLBs invalidated. }
  Gen6GraphicsFlushControl = $101008;
  Gen6GraphicsFlushEnable = $1;
  Gen12GucTlbInvalidate = $CEE8;
  Gen6StolenReserved = $1082C0;
  Gen6DataStolenBase = $1080C0;

  { The private PAT (GEN12_PAT_INDEX): the caching each PAT index of a
    GTT entry means (tgl_setup_private_ppat). }
  Gen12PatIndexBase = $4800;
  Gen12PatIndexCount = 8;
  Gen8PatUncached = 0;
  Gen8PatWriteCombining = 1;
  Gen8PatWriteThrough = 2;
  Gen8PatWriteBack = 3;

  { The GT's page faults (gen8_check_faults with Gen12's registers): the
    fault register (valid in bit 0, the engine and source above), the
    address in the two TLB data registers. }
  Gen12RingFault = $CEC4;
  RingFaultValid = $1;
  Gen12FaultTlbData0 = $CEB8;
  Gen12FaultTlbData1 = $CEBC;
  { Below Gen12 (gen8_check_faults). }
  Gen8RingFault = $4094;
  Gen8FaultTlbData0 = $4B10;
  Gen8FaultTlbData1 = $4B14;

  { The GT's identity and fuses (gt/intel_gt_regs.h). }
  Gen12GtGeometryDssEnable = $913C;
  Gen11EuDisable = $9134;
  Gen11GtVideoDisable = $9140;
  Gen12GtComputeDssEnable = $9144;
  { The command streamer's timestamp frequency (from the crystal). }
  Gen11RpmConfig0 = $D00;
  Gen9TimestampOverride = $44074;
  CtcMode = $A26C;
  CtcSourceDivideLogic = $1;
  { The GT's current frequency (bits 19:11, in 50/3 MHz units). }
  Gen12RpStatus1 = $1381B4;

{ A masked register's value that sets / clears Bits (the upper half says
  which bits the write touches). }
function MaskedBitEnable(Bits: LongWord): LongWord;
function MaskedBitDisable(Bits: LongWord): LongWord;

implementation

function MaskedBitEnable(Bits: LongWord): LongWord;
begin
  Result := (Bits shl 16) or Bits;
end;

function MaskedBitDisable(Bits: LongWord): LongWord;
begin
  Result := Bits shl 16;
end;

end.
