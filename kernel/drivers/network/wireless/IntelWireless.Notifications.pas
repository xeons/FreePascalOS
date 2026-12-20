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
  The firmware's notifications that the receive path reads directly, as
  iwlwifi lays them out for firmware 89 on the AX210 (the host test checks
  every offset against iwlwifi's headers):
    TX_CMD's answer (iwl_tx_resp, TX_RSP v6-9: frame_count at 0,
      initial_rate at 4, tx_queue at 36, the first agg_tx_status at 40,
      the scheduler's SSN after the frame_count statuses, 16 bits on the
      AX210 - iwl_mvm_get_scd_ssn);
    the missed-beacon notifications (iwl_missed_beacons_notif_v4 in the
      long group, iwl_missed_beacons_notif v5 in the MAC configuration
      group: consec_missed_beacons_since_last_rx at 4 in both);
    REPLY_ERROR (iwl_error_resp: error_type at 0, cmd_id at 4,
      bad_cmd_seq_num at 6);
    the answer to SCD_QUEUE_CONFIG_CMD and to the legacy SCD_QUEUE_CFG
      (iwl_tx_queue_cfg_rsp: queue_number at 0, write_pointer at 4).
  RX_BAID_ALLOCATION_CONFIG_CMD's answer is one 32-bit BAID
  (iwl_rx_baid_cfg_resp).
  Pure.
}
unit IntelWireless.Notifications;

{$mode objfpc}
{$pointermath on}

interface

type
  TTransmitResponse = record
    FrameCount: Integer;
    InitialRate: LongWord;
    Queue: Word;
    Status: Word;
    Ssn: Word;
  end;

  TCommandError = record
    ErrorType: LongWord;
    Command: Byte;
    Sequence: Word;
  end;

const
  TransmitResponseBytes = 44;
  TransmitResponseQueueOffset = 36;
  TransmitResponseStatusOffset = 40;
  MissedBeaconsBytes = 12;
  CommandErrorBytes = 8;
  QueueResponseBytes = 8;

function DecodeTransmitResponse(Payload: PByte; Length: Integer; out Response: TTransmitResponse): Boolean;
{ consec_missed_beacons_since_last_rx; False if the notification is short. }
function DecodeMissedBeacons(Payload: PByte; Length: Integer; out SinceLastReceived: LongWord): Boolean;
function DecodeCommandError(Payload: PByte; Length: Integer; out Error: TCommandError): Boolean;
function DecodeQueueResponse(Payload: PByte; Length: Integer; out QueueId, WritePointer: Word): Boolean;

implementation

uses
  IntelWireless.Commands;

function DecodeTransmitResponse(Payload: PByte; Length: Integer; out Response: TTransmitResponse): Boolean;
var
  SsnOffset: Integer;
begin
  Response.FrameCount := 0;
  Response.InitialRate := 0;
  Response.Queue := 0;
  Response.Status := 0;
  Response.Ssn := 0;
  Result := False;
  if Length < TransmitResponseBytes then
    Exit;
  Response.FrameCount := Payload[0];
  Response.InitialRate := GetLong(Payload, 4);
  Response.Queue := GetWord(Payload, TransmitResponseQueueOffset);
  Response.Status := GetWord(Payload, TransmitResponseStatusOffset);
  SsnOffset := TransmitResponseStatusOffset + Response.FrameCount * 4;
  if SsnOffset + 4 > Length then
    Exit;
  Response.Ssn := GetLong(Payload, SsnOffset) and $FFFF;
  Result := True;
end;

function DecodeMissedBeacons(Payload: PByte; Length: Integer; out SinceLastReceived: LongWord): Boolean;
begin
  SinceLastReceived := 0;
  Result := Length >= MissedBeaconsBytes;
  if Result then
    SinceLastReceived := GetLong(Payload, 4);
end;

function DecodeCommandError(Payload: PByte; Length: Integer; out Error: TCommandError): Boolean;
begin
  Error.ErrorType := 0;
  Error.Command := 0;
  Error.Sequence := 0;
  Result := Length >= CommandErrorBytes;
  if not Result then
    Exit;
  Error.ErrorType := GetLong(Payload, 0);
  Error.Command := Payload[4];
  Error.Sequence := GetWord(Payload, 6);
end;

function DecodeQueueResponse(Payload: PByte; Length: Integer; out QueueId, WritePointer: Word): Boolean;
begin
  QueueId := 0;
  WritePointer := 0;
  Result := Length >= QueueResponseBytes;
  if not Result then
    Exit;
  QueueId := GetWord(Payload, 0);
  WritePointer := GetWord(Payload, 4);
end;

end.
