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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The registers of Intel's Wi-Fi 6 adapters (the AX210 family: AX210,
  AX211) the driver uses: the CSR block (iwl-csr.h), the host bus window
  to the device's memory and peripherals (HBUS), MSI-X causes, the
  context-info boot registers (iwl-context-info-v2.h) and the few
  peripheral (PRPH) registers it touches (iwl-prph.h). Pure constants.
}
unit IntelWireless.Registers;

{$mode objfpc}

interface

const
  CsrHardwareInterfaceConfig = $000;
  CsrInterruptCoalescing = $004;
  CsrInterrupt = $008;
  CsrInterruptMask = $00C;
  CsrFhInterruptStatus = $010;
  CsrReset = $020;
  CsrGeneralControl = $024;
  CsrHardwareRevision = $028;
  CsrFunctionScratch = $02C;
  CsrGio = $03C;
  CsrUcodeDriverGp1 = $054;
  CsrUcodeDriverGp1Set = $058;
  CsrUcodeDriverGp1Clear = $05C;
  CsrMailboxSet = $088;
  CsrHardwareRfId = $09C;
  CsrMacShadowControl = $0A8;
  CsrLtrLongValueAd = $0D4;
  CsrLtrLastMessage = $0DC;
  CsrGioChickenBits = $100;
  CsrContextInfoBootControl = $000;
  CsrContextInfoAddress = $118;
  CsrImlDataAddress = $120;
  CsrImlSize = $128;
  CsrImlResponse = $12C;
  CsrDebugHpetMemory = $240;
  { AX210: the MAC address fuses (CSR_ADDR_BASE 0x380). }
  CsrMacAddressOtp0 = $380;
  CsrMacAddressOtp1 = $384;
  CsrMacAddressStrap0 = $388;
  CsrMacAddressStrap1 = $38C;

  HardwareConfigHapWake = $00080000;
  HardwareConfigNicReady = $00400000;
  HardwareConfigPrepare = $08000000;

  { CSR_GIO_REG: L0s off (iwl_pcie_apm_config). }
  GioL0sDisabled = $00000002;
  { CSR_MBOX_SET_REG: the driver tells the device's management engine
    that an operating system owns it. }
  MailboxOsAlive = $00000020;
  { CSR_LTR_LONG_VAL_AD for the boot of a discrete AX210 (iwl_pcie_set_ltr):
    snoop and no-snoop latency both requested at 250 in units of 1 us
    (scale 2), as the ROM does not set it and the boot stalls on some
    hosts otherwise. }
  LtrBootValue = $88FA88FA;

  ResetSoftware = $00000080;
  ResetMasterDisabled = $00000100;
  ResetStopMaster = $00000200;

  GeneralControlMacClockReady = $00000001;
  GeneralControlInitDone = $00000004;
  GeneralControlMacAccessRequest = $00000008;
  { Set while the radio switch lets the radio on. }
  GeneralControlRfKillSwitch = $08000000;

  Gp1SoftwareRfKill = $00000002;
  Gp1CommandBlocked = $00000004;

  ChickenL1aNoL0sRx = $00800000;
  HpetMemoryValue = $FFFF0000;

  InterruptFhRx = LongWord(1) shl 31;
  InterruptHardwareError = LongWord(1) shl 29;
  InterruptRxPeriodic = LongWord(1) shl 28;
  InterruptFhTx = LongWord(1) shl 27;
  InterruptScheduler = LongWord(1) shl 26;
  InterruptSoftwareError = LongWord(1) shl 25;
  InterruptRfKill = LongWord(1) shl 7;
  InterruptCtKill = LongWord(1) shl 6;
  InterruptSoftwareRx = LongWord(1) shl 3;
  InterruptResetDone = LongWord(1) shl 2;
  InterruptWakeup = LongWord(1) shl 1;
  InterruptAlive = LongWord(1) shl 0;
  InterruptsUsed = InterruptFhRx or InterruptHardwareError or InterruptFhTx or InterruptSoftwareError or
    InterruptRfKill or InterruptCtKill or InterruptSoftwareRx or InterruptAlive or InterruptResetDone or
    InterruptRxPeriodic;

  ContextAutoFunctionBootEnable = $00000002;

  HbusTargetMemoryReadAddress = $40C;
  HbusTargetMemoryWriteAddress = $410;
  HbusTargetMemoryWriteData = $418;
  HbusTargetMemoryReadData = $41C;
  HbusTargetPrphWriteAddress = $444;
  HbusTargetPrphReadAddress = $448;
  HbusTargetPrphWriteData = $44C;
  HbusTargetPrphReadData = $450;
  HbusTargetWritePointer = $460;
  { RFH_Q0_FRBDCB_WIDX_TRG: the free receive-buffer ring's write index
    (multi-queue receive, queue 0). }
  RfhFreeWriteIndex = $1C80;

  MsixBase = $2000;
  MsixFhCauses = MsixBase + $800;
  MsixFhMask = MsixBase + $804;
  MsixHardwareCauses = MsixBase + $808;
  MsixHardwareMask = MsixBase + $80C;
  MsixAutomaskStatus = MsixBase + $810;
  MsixRxIvar = MsixBase + $880;
  MsixIvar = MsixBase + $890;
  MsixHardwareAlive = $00000001;
  MsixHardwareIml = $00000002;
  MsixHardwareResetDone = $00000004;
  MsixHardwareCtKill = $00000040;
  MsixHardwareRfKill = $00000080;
  MsixHardwareSoftwareError = $02000000;
  MsixHardwareError = $20000000;

  { PRPH (peripheral) addresses; the UMAC's are offset by 0x300000. }
  UmacPrphOffset = $300000;
  PrphUmacChicken = $A05C00;
  ChickenMsiEnable = $01000000;
  ChickenMsixEnable = $02000000;
  PrphCpuInitRun = $A05C44;
  PrphDoorbellToIsr6 = $A05C04;
  Isr6Pnvm = $00100000;
  Isr6Nmi = $00000001;
  PrphSecureBootCpu1Status = $A038C0;
  PrphSecureBootCpu2Status = $A038C4;
  PrphUmacCurrentPc = $A05C18;
  PrphLmac1CurrentPc = $A05C1C;
  PrphSecureBootModifyConfig = $A03088;
  PrphLmac1PowerDownNotification = $A0338C;
  PrphSecondaryDeviceState = $A03404;

  { The AX210's MAC types (CSR_HW_REV bits 4-15) and radios (CSR_HW_RF_ID
    bits 12-23). }
  MacTypeSo = $37;
  MacTypeTy = $42;
  MacTypeMa = $44;
  RadioTypeJf2 = $105;
  RadioTypeJf1 = $108;
  RadioTypeHr2 = $10A;
  RadioTypeHr1 = $10C;
  RadioTypeGf = $10D;

function MacTypeOf(HardwareRevision: LongWord): LongWord;
function RadioTypeOf(RadioId: LongWord): LongWord;

implementation

function MacTypeOf(HardwareRevision: LongWord): LongWord;
begin
  Result := (HardwareRevision and $000FFF0) shr 4;
end;

function RadioTypeOf(RadioId: LongWord): LongWord;
begin
  Result := (RadioId and $0FFF000) shr 12;
end;

end.
