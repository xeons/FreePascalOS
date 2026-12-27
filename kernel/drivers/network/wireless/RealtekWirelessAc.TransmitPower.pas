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
  The RTL8821C's transmit power (rtw88's phy.c and rtw8821c.c):
  rtw_chip_board_info_setup's tables (rtw_phy_init_tx_power, the by-rate
  table rtw8821c_bb_pg and the limits rtw8821c_txpwr_lmt for RFE 0, 2, 4
  and 6, rtw_phy_tx_power_by_rate_config, rtw_phy_tx_power_limit_config),
  rtw_phy_set_tx_power_level (each rate section's index, the CCK section
  only on 2.4 GHz) and rtw8821c_set_tx_power_index (four rates to each
  0x1D00 + rate word, the 2-stream sections skipped).
}
unit RealtekWirelessAc.TransmitPower;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ rtw_chip_board_info_setup's power part. False without memory. }
function SetupTransmitPowerTables(Device: PAcDevice): Boolean;
procedure FreeTransmitPowerTables(Device: PAcDevice);
{ rtw_phy_set_tx_power_level for Channel (the centre channel). }
procedure SetTransmitPowerLevel(Device: PAcDevice; Channel: Byte);
{ rtw_phy_get_tx_power_index for path A, Rate (DESC_RATE*), the current
  bandwidth and centre channel (hal->current_band_width,
  hal->current_channel). }
function PathTransmitPowerIndex(Device: PAcDevice; Rate: Byte): Byte;

implementation

uses
  Memory.KernelHeap,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.PowerLimits,
  RealtekWirelessAc.Tables;

const
  { rtw8821c's offset_txagc[0]. }
  PowerIndexRegisterBase = $1D00;
  SectionHt2s = 3;
  SectionVht2s = 5;
  { __RTW_RATE_SECTION_2SS_MAX. }
  SectionLast2ss = 5;

function SetupTransmitPowerTables(Device: PAcDevice): Boolean;
begin
  if Device^.PowerLimits = nil then
    Device^.PowerLimits := AllocateKernelMemory(SizeOf(TAcPowerTables));
  if Device^.PowerLimits = nil then
    Exit(False);
  InitializePowerTables(Device^.PowerLimits^);
  LoadByRateTable(Device^.PowerLimits^, @Rtl8821cByRateTable[0], Length(Rtl8821cByRateTable) div 6);
  LoadLimitTable(Device^.PowerLimits^, @Rtl8821cPowerLimitTable[0], Length(Rtl8821cPowerLimitTable) div 6);
  ConfigurePowerTables(Device^.PowerLimits^);
  Device^.Regulatory[0] := PowerRegulatoryWorldwide;
  Device^.Regulatory[1] := PowerRegulatoryWorldwide;
  Result := True;
end;

procedure FreeTransmitPowerTables(Device: PAcDevice);
begin
  if Device^.PowerLimits <> nil then
    FreeKernelMemory(Device^.PowerLimits);
  Device^.PowerLimits := nil;
end;

procedure WritePowerIndexes(Device: PAcDevice);
var
  Section, Index: Integer;
  Rate: Byte;
  Word_: LongWord;
begin
  Word_ := 0;
  for Section := 0 to SectionLast2ss do
  begin
    if (Section = SectionHt2s) or (Section = SectionVht2s) then
      Continue;
    for Index := 0 to SectionSize(Section) - 1 do
    begin
      Rate := SectionRate(Section, Index);
      Word_ := Word_ or (LongWord(Device^.PowerIndexTable[Rate]) shl ((Rate and 3) * 8));
      if ((Rate and 3) = 3) or (Rate = RateVht1ssMcs9) then
      begin
        Write32(Device, PowerIndexRegisterBase + (Rate and $FC), Word_);
        Word_ := 0;
      end;
    end;
  end;
end;

procedure SetTransmitPowerLevel(Device: PAcDevice; Channel: Byte);
var
  Section, Index: Integer;
  Rate: Byte;
begin
  if Device^.PowerLimits = nil then
    Exit;
  if Device^.Band = 0 then
    Section := 0
  else
    Section := 1;
  while Section < PowerSectionCount do
  begin
    for Index := 0 to SectionSize(Section) - 1 do
    begin
      Rate := SectionRate(Section, Index);
      Device^.PowerIndexTable[Rate] := TransmitPowerIndex(Device^.PowerLimits^, Device^.Efuse.Power[RfPathA],
        RfPathA, Rate, Device^.Bandwidth, Channel, Device^.Regulatory[Device^.Band and 1], Device^.CenterByBandwidth);
    end;
    Inc(Section);
  end;
  WritePowerIndexes(Device);
  Device^.TransmitPowerLevel := Device^.PowerIndexTable[RateMcs7];
end;

function PathTransmitPowerIndex(Device: PAcDevice; Rate: Byte): Byte;
begin
  if Device^.PowerLimits = nil then
    Exit(0);
  Result := TransmitPowerIndex(Device^.PowerLimits^, Device^.Efuse.Power[RfPathA], RfPathA, Rate, Device^.Bandwidth,
    Device^.CenterChannel, Device^.Regulatory[Device^.Band and 1], Device^.CenterByBandwidth);
end;

end.
