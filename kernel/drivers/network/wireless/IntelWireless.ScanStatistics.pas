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
  What a scan brought back, for the boot log (iwlwifi's scan notifications,
  fw/api/scan.h): the firmware's SCAN_COMPLETE_UMAC (iwl_umac_scan_complete:
  the uid, the last schedule and iteration, the status - 1 completed, 2
  aborted - and the EBS status) and SCAN_ITERATION_COMPLETE_UMAC
  (iwl_umac_scan_iter_complete_notif: the channels scanned, the status,
  the last channel), and the received frames counted by kind while a scan
  runs (beacons, probe responses, other management frames, data, frames
  the hardware marked bad); and where a received frame was heard, from
  its RX MPDU descriptor (iwl_mvm_rx_mpdu_mq). Pure.
}
unit IntelWireless.ScanStatistics;

{$mode objfpc}
{$pointermath on}

interface

const
  ScanCompleteBytes = 8;
  ScanCompleteStatus = 6;
  ScanStatusCompleted = 1;
  ScanStatusAborted = 2;
  ScanIterationBytes = 8;

type
  TScanStatistics = record
    Beacons: LongWord;
    ProbeResponses: LongWord;
    OtherManagement: LongWord;
    Data: LongWord;
    Bad: LongWord;
    Iterations: LongWord;
    ChannelsScanned: LongWord;
    { Beacons and probe responses by band: 2.4, 5, 6 GHz. }
    ByBand: array[0..2] of LongWord;
  end;

  TScanComplete = record
    Uid: LongWord;
    LastSchedule: Byte;
    LastIteration: Byte;
    Status: Byte;
    EbsStatus: Byte;
  end;

  TScanIteration = record
    Uid: LongWord;
    ScannedChannels: Byte;
    Status: Byte;
    LastChannel: Byte;
  end;

procedure ResetScanStatistics(out Statistics: TScanStatistics);
{ A received MPDU (its first frame-control byte); Good False when the
  hardware's CRC or overrun check failed. }
procedure CountScanFrame(var Statistics: TScanStatistics; FrameControl: Byte; Good: Boolean);
function DecodeScanComplete(Payload: PByte; Length: Integer; out Complete: TScanComplete): Boolean;
function DecodeScanIteration(Payload: PByte; Length: Integer; out Iteration: TScanIteration): Boolean;
procedure CountScanIteration(var Statistics: TScanStatistics; const Iteration: TScanIteration);
{ A good beacon or probe response heard at Frequency (MHz), by band. }
procedure CountScanBand(var Statistics: TScanStatistics; FrameControl: Byte; Frequency: LongWord);

{ The frequency of a received frame: the band from the descriptor's
  mac_phy_band (bits 6-7, a PHY_BAND_* number) when the firmware puts it
  there (IWL_UCODE_TLV_API_BAND_IN_RX_DATA), else from the channel number
  (above 14: 5 GHz), as iwlwifi does. }
function ReceivedFrequency(MacPhyBand, Channel: Byte; BandInReceive: Boolean): LongWord;

implementation

uses
  Wireless.Definitions;

function ReceivedFrequency(MacPhyBand, Channel: Byte; BandInReceive: Boolean): LongWord;
var
  Band: LongWord;
begin
  if BandInReceive then
    case MacPhyBand shr 6 of
      1: Band := Band24Gigahertz;
      2: Band := Band6Gigahertz;
    else
      Band := Band5Gigahertz;
    end
  else if Channel > 14 then
    Band := Band5Gigahertz
  else
    Band := Band24Gigahertz;
  Result := ChannelToFrequency(Channel, Band);
end;

function Long(Data: PByte; Offset: Integer): LongWord;
begin
  Result := Data[Offset] or (LongWord(Data[Offset + 1]) shl 8) or (LongWord(Data[Offset + 2]) shl 16) or
    (LongWord(Data[Offset + 3]) shl 24);
end;

procedure ResetScanStatistics(out Statistics: TScanStatistics);
begin
  Statistics.Beacons := 0;
  Statistics.ProbeResponses := 0;
  Statistics.OtherManagement := 0;
  Statistics.Data := 0;
  Statistics.Bad := 0;
  Statistics.Iterations := 0;
  Statistics.ChannelsScanned := 0;
  Statistics.ByBand[0] := 0;
  Statistics.ByBand[1] := 0;
  Statistics.ByBand[2] := 0;
end;

procedure CountScanBand(var Statistics: TScanStatistics; FrameControl: Byte; Frequency: LongWord);
begin
  if (FrameControl <> $80) and (FrameControl <> $50) then
    Exit;
  case FrequencyBand(Frequency) of
    Band24Gigahertz: Inc(Statistics.ByBand[0]);
    Band5Gigahertz: Inc(Statistics.ByBand[1]);
    Band6Gigahertz: Inc(Statistics.ByBand[2]);
  end;
end;

procedure CountScanFrame(var Statistics: TScanStatistics; FrameControl: Byte; Good: Boolean);
begin
  if not Good then
  begin
    Inc(Statistics.Bad);
    Exit;
  end;
  case FrameControl and $0C of
    $00:
      case FrameControl and $F0 of
        $80: Inc(Statistics.Beacons);
        $50: Inc(Statistics.ProbeResponses);
      else
        Inc(Statistics.OtherManagement);
      end;
    $08: Inc(Statistics.Data);
  end;
end;

function DecodeScanComplete(Payload: PByte; Length: Integer; out Complete: TScanComplete): Boolean;
begin
  Complete.Uid := 0;
  Complete.LastSchedule := 0;
  Complete.LastIteration := 0;
  Complete.Status := 0;
  Complete.EbsStatus := 0;
  Result := Length >= ScanCompleteBytes;
  if not Result then
    Exit;
  Complete.Uid := Long(Payload, 0);
  Complete.LastSchedule := Payload[4];
  Complete.LastIteration := Payload[5];
  Complete.Status := Payload[ScanCompleteStatus];
  Complete.EbsStatus := Payload[7];
end;

function DecodeScanIteration(Payload: PByte; Length: Integer; out Iteration: TScanIteration): Boolean;
begin
  Iteration.Uid := 0;
  Iteration.ScannedChannels := 0;
  Iteration.Status := 0;
  Iteration.LastChannel := 0;
  Result := Length >= ScanIterationBytes;
  if not Result then
    Exit;
  Iteration.Uid := Long(Payload, 0);
  Iteration.ScannedChannels := Payload[4];
  Iteration.Status := Payload[5];
  Iteration.LastChannel := Payload[7];
end;

procedure CountScanIteration(var Statistics: TScanStatistics; const Iteration: TScanIteration);
begin
  Inc(Statistics.Iterations);
  Inc(Statistics.ChannelsScanned, Iteration.ScannedChannels);
end;

end.
