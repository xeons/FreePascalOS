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
  The device-level commands iwlmvm sends besides the station's, as
  values:
    SHARED_MEM_CFG_CMD (system group, fw/smem.c iwl_get_shared_mem_conf):
      a query right after the firmware is up; the answer's LMAC count,
      TX FIFO sizes and RX FIFO sizes are kept (iwlwifi sizes A-MSDUs and
      debug dumps by them).
    TEMP_REPORTING_THRESHOLDS_CMD (PHY group, mvm/tt.c): empty (no
      thermal zone trips) when the firmware does CT-kill itself
      (capabilities CT_KILL_BY_FW and TEMP_THS_REPORT_SUPPORT); sending
      it at all hands the CT-kill to the firmware.
    LEDS_CMD (long group, mvm/led.c): the LED on while the radio is up
      (the "radio" trigger), with capability LED_CMD_SUPPORT.
    SYSTEM_STATISTICS_CMD (system group, mvm/utils.c): at association an
      on-demand report (cleared counters wanted: ON_DEMAND only, else
      RESET too) of the operational and part-1 statistics, waited for
      with SYSTEM_STATISTICS_END_NOTIF; then the periodic ones every
      5 s; at disassociation the periodic ones off.
    MCAST_FILTER_CMD (long group, mvm/mac80211.c): the multicast
      addresses the stack wants for the associated BSS (port 0), all of
      them when there are more than 256 or the stack asks for all.
    AP_TX_POWER_CONSTRAINTS_CMD (PHY group, mvm/mld-mac80211.c): on
      6 GHz, the access point's power type and transmit power envelope
      (IntelWireless.PowerEnvelope).
  Pure: the host test checks the bytes.
}
unit IntelWireless.DeviceCommands;

{$mode objfpc}
{$pointermath on}

interface

const
  { Command and notification numbers. }
  CommandSharedMemoryConfig = $00;
  { SHARED_MEM_CFG and REPLY_THERMAL_MNG_BACKOFF (long group). }
  CommandSharedMemoryConfigLegacy = $25;
  CommandThermalBackoff = $7E;
  CommandSystemStatistics = $0F;
  NotificationSystemStatisticsEnd = $FD;
  CommandTemperatureThresholds = $04;
  CommandApTxPowerConstraints = $0C;
  CommandCtKillNotification = $FE;
  CommandTemperatureNotification = $FF;
  CommandLeds = $48;
  CommandMulticastFilter = $D0;
  CommandTlcUpdateNotification = $F7;
  GroupStatistics = $10;
  NotificationOperationalStatistics = $00;
  NotificationOperationalStatisticsPart1 = $01;

  { iwl_statistics_cfg_flags and iwl_statistics_notify_type_id. }
  StatisticsDisableNotifications = $01;
  StatisticsOnDemand = $02;
  StatisticsReset = $04;
  StatisticsTypeOperational = $01;
  StatisticsTypeOperationalPart1 = $02;
  { PERIODIC_STAT_RATE. }
  PeriodicStatisticsSeconds = 5;
  { SYSTEM_STATISTICS_END_NOTIF's wait (HZ / 2). }
  StatisticsWaitMilliseconds = 500;

  { MAX_MCAST_FILTERING_ADDRESSES. }
  MaximumMulticastFilterAddresses = 256;
  MulticastFilterHeaderBytes = 12;

  TemperatureThresholdsBytes = 20;
  SystemStatisticsBytes = 12;
  LedsBytes = 4;
  ApTxPowerConstraintsBytes = 28;
  { The default TPE value: no limit. }
  NoTransmitPowerLimit = $7F;

  SharedMemoryLmacBytes = 72;
  SharedMemoryLmacOffset = 36;
  { sizeof(struct iwl_shared_mem_cfg): three LMACs and the RXF2 control. }
  SharedMemoryMinimumBytes = SharedMemoryLmacOffset + 3 * SharedMemoryLmacBytes + 8;
  TxFifoCount = 15;

type
  TSharedMemory = record
    LmacCount: LongWord;
    TxFifoSizes: array[0..1, 0..TxFifoCount - 1] of LongWord;
    RxFifo1Sizes: array[0..1] of LongWord;
    RxFifo2Size: LongWord;
  end;

  { AP_TX_POWER_CONSTRAINTS_CMD's values (iwl_txpower_constraints_cmd):
    the access point's type (0 LPI, 1 SP, 2 VLP), the EIRP per width
    (20, 40, 80, 160, 320 MHz) and the PSD per 20 MHz, in 0.5 dB steps. }
  TTxPowerConstraints = record
    ApType: Word;
    Eirp: array[0..4] of ShortInt;
    Psd: array[0..15] of ShortInt;
  end;

function EncodeTemperatureThresholds(Buffer: PByte): Integer;
function EncodeLeds(Buffer: PByte; TurnOn: Boolean): Integer;
function EncodeSystemStatistics(Buffer: PByte; ConfigMask, Seconds, TypeMask: LongWord): Integer;
{ iwl_mvm_request_system_statistics: on demand, cleared or not. }
function EncodeStatisticsRequest(Buffer: PByte; Clear: Boolean): Integer;
{ iwl_mvm_request_periodic_system_statistics. }
function EncodePeriodicStatistics(Buffer: PByte; Enable: Boolean): Integer;
{ MCAST_FILTER_CMD for the BSS Bssid: Count addresses at Addresses, or
  pass_all (the list then empty). }
function EncodeMulticastFilter(Buffer: PByte; const Bssid: array of Byte; PassAll: Boolean; Addresses: PByte;
  Count: Integer): Integer;
function EncodeApTxPowerConstraints(Buffer: PByte; LinkId: Word; const Constraints: TTxPowerConstraints): Integer;
{ The SHARED_MEM_CFG_CMD answer (SHARED_MEM_ALLOC_API_S_VER_4); False
  when it is short or names more LMACs than two. }
function DecodeSharedMemory(Payload: PByte; Length: Integer; out Memory: TSharedMemory): Boolean;

implementation

uses
  IntelWireless.Bytes,
  IntelWireless.Commands;

function EncodeTemperatureThresholds(Buffer: PByte): Integer;
begin
  { num_temps 0, the eight thresholds 0. }
  FillChar(Buffer^, TemperatureThresholdsBytes, 0);
  Result := TemperatureThresholdsBytes;
end;

function EncodeLeds(Buffer: PByte; TurnOn: Boolean): Integer;
begin
  PutLong(Buffer, 0, Ord(TurnOn));
  Result := LedsBytes;
end;

function EncodeSystemStatistics(Buffer: PByte; ConfigMask, Seconds, TypeMask: LongWord): Integer;
begin
  PutLong(Buffer, 0, ConfigMask);
  PutLong(Buffer, 4, Seconds);
  PutLong(Buffer, 8, TypeMask);
  Result := SystemStatisticsBytes;
end;

function EncodeStatisticsRequest(Buffer: PByte; Clear: Boolean): Integer;
var
  Mask: LongWord;
begin
  if Clear then
    Mask := StatisticsOnDemand
  else
    Mask := StatisticsReset or StatisticsOnDemand;
  Result := EncodeSystemStatistics(Buffer, Mask, 0, StatisticsTypeOperational or StatisticsTypeOperationalPart1);
end;

function EncodePeriodicStatistics(Buffer: PByte; Enable: Boolean): Integer;
begin
  if Enable then
    Result := EncodeSystemStatistics(Buffer, 0, PeriodicStatisticsSeconds,
      StatisticsTypeOperational or StatisticsTypeOperationalPart1)
  else
    Result := EncodeSystemStatistics(Buffer, StatisticsDisableNotifications, 0, 0);
end;

function EncodeMulticastFilter(Buffer: PByte; const Bssid: array of Byte; PassAll: Boolean; Addresses: PByte;
  Count: Integer): Integer;
begin
  if PassAll or (Count > MaximumMulticastFilterAddresses) or (Count < 0) then
  begin
    PassAll := True;
    Count := 0;
  end;
  Result := (MulticastFilterHeaderBytes + Count * 6 + 3) and not 3;
  FillChar(Buffer^, Result, 0);
  { filter_own 0, port_id 0 (the first associated station), count,
    pass_all, the BSSID, reserved, the list. }
  Buffer[2] := Count;
  Buffer[3] := Ord(PassAll);
  Move(Bssid[0], Buffer[4], 6);
  if Count > 0 then
    Move(Addresses^, Buffer[MulticastFilterHeaderBytes], Count * 6);
end;

function EncodeApTxPowerConstraints(Buffer: PByte; LinkId: Word; const Constraints: TTxPowerConstraints): Integer;
var
  Index: Integer;
begin
  FillChar(Buffer^, ApTxPowerConstraintsBytes, 0);
  PutWord(Buffer, 0, LinkId);
  PutWord(Buffer, 2, Constraints.ApType);
  for Index := 0 to 4 do
    Buffer[4 + Index] := Byte(Constraints.Eirp[Index]);
  for Index := 0 to 15 do
    Buffer[9 + Index] := Byte(Constraints.Psd[Index]);
  Result := ApTxPowerConstraintsBytes;
end;

function DecodeSharedMemory(Payload: PByte; Length: Integer; out Memory: TSharedMemory): Boolean;
var
  Lmac, Fifo, Base: Integer;
begin
  FillChar(Memory, SizeOf(Memory), 0);
  Result := False;
  if Length < SharedMemoryMinimumBytes then
    Exit;
  Memory.LmacCount := GetLong(Payload, 32);
  if Memory.LmacCount > 2 then
    Exit;
  Memory.RxFifo2Size := GetLong(Payload, 20);
  for Lmac := 0 to Integer(Memory.LmacCount) - 1 do
  begin
    Base := SharedMemoryLmacOffset + Lmac * SharedMemoryLmacBytes;
    for Fifo := 0 to TxFifoCount - 1 do
      Memory.TxFifoSizes[Lmac, Fifo] := GetLong(Payload, Base + 4 + Fifo * 4);
    Memory.RxFifo1Sizes[Lmac] := GetLong(Payload, Base + 68);
  end;
  Result := True;
end;

end.
