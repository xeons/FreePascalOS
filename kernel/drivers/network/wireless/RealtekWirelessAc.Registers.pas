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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The registers, fields and constants of the rtw88 family as Linux names
  them (reg.h, rtw8821c.h, pci.h, mac.h, fw.h, tx.h, rx.h, sec.h,
  efuse.h, phy.h, ps.h, coex.h, main.h): generated from those headers
  (RealtekWirelessAc.RegisterValues.inc, tools/WirelessTest/
  make-rtw88-tables.py) so the values are Linux's own. REG_SYS_FUNC_EN is
  RegSysFuncEn, BIT_FEN_BB_RSTB is BitFenBbRstb and so on.

  Below them: the RTL8821C's chip information (rtw8821c_hw_spec) and the
  function-like macros the generator leaves out.
}
unit RealtekWirelessAc.Registers;

{$mode objfpc}

interface

{$i RealtekWirelessAc.RegisterValues.inc}

const
  { rtw8821c_hw_spec. }
  ChipTransmitPacketDescriptorBytes = 48;
  ChipTransmitBufferDescriptorBytes = 16;
  ChipReceivePacketDescriptorBytes = 24;
  ChipReceiveBufferDescriptorBytes = 8;
  ChipPhysicalEfuseBytes = 512;
  ChipLogicalEfuseBytes = 512;
  ChipProtectedEfuseBytes = 96;
  ChipTransmitFifoBytes = 65536;
  ChipReceiveFifoBytes = 16384;
  ChipReservedDriverPages = 8;
  ChipMaximumPowerIndex = $3F;
  ChipDigMinimum = $1C;
  ChipSystemFunctionEnable = $D8;
  ChipRfBaseAddress = $2800;
  ChipRfSerialAddress = $C90;
  ChipIqkThreshold = 8;
  ChipC2hRateReportBytes = 7;
  ChipRfeDefinitions = 7;
  { rtw8821c_dig[0]. }
  ChipDigAddress = $C50;
  ChipDigMask = $7F;
  { The ltecoex access registers (rtw8821c_ltecoex_addr). }
  ChipLteCoexControl = LtecoexAccessCtrl;
  ChipLteCoexWriteData = LtecoexWriteData;
  ChipLteCoexReadData = LtecoexReadData;
  { The PCIe RPWM/CPWM bytes (rtw_chip_parameter_setup). }
  PcieRpwmAddress = $03D9;
  PcieCpwmAddress = $03DA;
  { pcie_gen1_param_8821c: MDIO 0x09 = 0x6380 (gen 2: none). }
  PcieGen1MdioAddress = $0009;
  PcieGen1MdioValue = $6380;
  { The PCIe link control bits read from configuration space. }
  PciExpressLinkControlAspmL1 = $0002;
  PciExpressLinkControlClockRequest = $0100;
  PciExpressDeviceControl2CompletionTimeoutDisable = $0010;
  { The firmware file. }
  FirmwareHeaderBytes = 64;
  FirmwareChecksumBytes = 8;
  MaximumFirmwareChunk = $1000;
  { mac.c's DLFW_RESTORE_REG_NUM. }
  DownloadBackupCount = 6;
  { rtw8821c_txscale_tbl's default index (rtw8821c_pwrtrack_init). }
  DefaultOfdmSwingIndex = 24;
  { The reserved page and TX descriptor the firmware download uses. }
  ReservedPageDescriptorBytes = 48;

function TransmitScFields(Sc20, Sc40: Byte): Byte;
function TransmitDmaMap(High, Management, Background, BestEffort, Video, Voice: Byte): Word;

implementation

{ BIT_TXSC_20M | BIT_TXSC_40M. }
function TransmitScFields(Sc20, Sc40: Byte): Byte;
begin
  Result := ((Sc20 and BitMaskTxsc20m) shl BitShiftTxsc20m) or ((Sc40 and BitMaskTxsc40m) shl BitShiftTxsc40m);
end;

{ BIT_TXDMA_HIQ_MAP .. BIT_TXDMA_VOQ_MAP. }
function TransmitDmaMap(High, Management, Background, BestEffort, Video, Voice: Byte): Word;
begin
  Result := ((High and BitMaskTxdmaHiqMap) shl BitShiftTxdmaHiqMap) or
    ((Management and BitMaskTxdmaMgqMap) shl BitShiftTxdmaMgqMap) or
    ((Background and BitMaskTxdmaBkqMap) shl BitShiftTxdmaBkqMap) or
    ((BestEffort and BitMaskTxdmaBeqMap) shl BitShiftTxdmaBeqMap) or
    ((Video and BitMaskTxdmaViqMap) shl BitShiftTxdmaViqMap) or
    ((Voice and BitMaskTxdmaVoqMap) shl BitShiftTxdmaVoqMap);
end;

end.
