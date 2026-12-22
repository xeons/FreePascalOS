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
  The rate the host gives a frame of its own in the TX command, as
  iwlwifi's iwl_mvm_set_tx_params (mvm/tx.c:552) does for the AX210
  family (the new TX API): iwl_mvm_use_host_rate (tx.c:514) - a data
  frame of an authorized station is left to the firmware's rate scaling,
  every other frame (management frames, data before the port opens)
  gets IWL_TX_FLAGS_CMD_RATE on a device before Bz - with the rate of
  iwl_mvm_get_tx_rate_n_flags (tx.c:380): the lowest basic rate of the
  BSS (iwl_mvm_mac_ctxt_get_lowest_rate, mac-ctxt.c:872; CCK first on
  2.4 GHz), legacy CCK or OFDM (iwl_mvm_convert_rate_idx, tx.c:266) on
  one antenna (iwl_mvm_get_tx_ant, tx.c:249), in the firmware's
  rate_n_flags version (iwl_mvm_v3_rate_to_fw, utils.c:1328). The
  antenna moves to the next valid one when such a frame fails
  (iwl_mvm_toggle_tx_ant, mvm.h:1796; iwl_mvm_next_antenna,
  utils.c:236), and once before the first use (ops.c:894, sta.c:1835).
  Pure: the host test checks it.
}
unit IntelWireless.TransmitRates;

{$mode objfpc}

interface

const
  { enum iwl_tx_cmd_flags (fw/api/tx.h). }
  TxFlagCommandRate = $0001;
  TxFlagEncryptionOff = $0002;
  TxFlagHighPriority = $0004;
  { IWL_RATE_*M_INDEX. }
  Rate1MbpsIndex = 0;
  Rate6MbpsIndex = 4;
  FirstOfdmRateIndex = 4;
  LegacyRateCount = 12;
  { fw/api/rs.h. }
  RateAntennaShift = 14;
  RateModulationOfdm = $00000100;
  RateCckVersion1 = $00000200;
  { MAX_ANT_NUM (utils.c:226). }
  MaximumAntennas = 2;

{ iwl_mvm_use_host_rate for a station's frame on a device before Bz:
  all but an authorized station's data. }
function UseHostRate(IsData, Authorized: Boolean): Boolean;
{ iwl_mvm_mac_ctxt_get_lowest_rate: the lowest of the BSS's basic rates
  (firmware rate indices, bit 0 for 1 Mbps), a CCK one first on 2.4 GHz;
  1 or 6 Mbps without any. }
function LowestBasicRate(BasicHardwareRates: Word; TwoGigahertz: Boolean): Integer;
{ rate_n_flags for a legacy rate index on antenna AntennaIndex, in the
  firmware's rate format (Version 1, 2 or 3). }
function LegacyRateFlags(RateIndex: Integer; AntennaIndex: Byte; Version: Integer): LongWord;
{ iwl_mvm_next_antenna: the next valid antenna's index after Last. }
function NextAntenna(Valid: Byte; Last: Byte): Byte;

implementation

const
  { fw_rate_idx_to_plcp (utils.c:21) for the version 1 format. }
  RatePlcp: array[0..LegacyRateCount - 1] of Byte = (10, 20, 55, 110, 13, 15, 5, 7, 9, 11, 1, 3);

function UseHostRate(IsData, Authorized: Boolean): Boolean;
begin
  Result := not (IsData and Authorized);
end;

function LowestBasicRate(BasicHardwareRates: Word; TwoGigahertz: Boolean): Integer;
var
  Index, LowestCck, LowestOfdm: Integer;
begin
  LowestCck := LegacyRateCount;
  LowestOfdm := LegacyRateCount;
  for Index := 0 to LegacyRateCount - 1 do
    if (BasicHardwareRates and (1 shl Index)) <> 0 then
    begin
      if Index >= FirstOfdmRateIndex then
      begin
        if LowestOfdm > Index then
          LowestOfdm := Index;
      end
      else if LowestCck > Index then
        LowestCck := Index;
    end;
  if TwoGigahertz then
  begin
    if LowestCck <> LegacyRateCount then
      Result := LowestCck
    else if LowestOfdm <> LegacyRateCount then
      Result := LowestOfdm
    else
      Result := Rate1MbpsIndex;
  end
  else if LowestOfdm <> LegacyRateCount then
    Result := LowestOfdm
  else
    Result := Rate6MbpsIndex;
end;

function LegacyRateFlags(RateIndex: Integer; AntennaIndex: Byte; Version: Integer): LongWord;
begin
  if (RateIndex < 0) or (RateIndex >= LegacyRateCount) then
    RateIndex := Rate1MbpsIndex;
  Result := LongWord(1 shl AntennaIndex) shl RateAntennaShift;
  if Version > 1 then
  begin
    { Versions 2 and 3 alike for a legacy rate: the index within CCK or
      OFDM (iwl_mvm_rate_idx_to_fw_idx) and the modulation type. }
    if RateIndex >= FirstOfdmRateIndex then
      Result := Result or RateModulationOfdm or LongWord(RateIndex - FirstOfdmRateIndex)
    else
      Result := Result or LongWord(RateIndex);
  end
  else
  begin
    { Version 1: the PLCP value, and the CCK bit. }
    Result := Result or RatePlcp[RateIndex];
    if RateIndex < FirstOfdmRateIndex then
      Result := Result or RateCckVersion1;
  end;
end;

function NextAntenna(Valid: Byte; Last: Byte): Byte;
var
  Index: Integer;
  Next: Byte;
begin
  Next := Last;
  for Index := 1 to MaximumAntennas do
  begin
    Next := (Next + 1) mod MaximumAntennas;
    if (Valid and (1 shl Next)) <> 0 then
      Exit(Next);
  end;
  Result := Last;
end;

end.
