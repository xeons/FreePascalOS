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
  iwl_mvm_rx_mpdu_mq (mvm/rxmq.c:2095) up to the frame mac80211 gets,
  pure, for the driver (IntelWireless.Receive) and for the host test that
  replays a capture (IntelWireless.Capture) through it: the descriptor's
  CRC and overrun bits (a bad one: dropped, as mac80211 drops a frame
  with RX_FLAG_FAILED_FCS_CRC), the length, the security status
  (iwl_mvm_rx_crypto), the duplicate check for the access point's frames
  (iwl_mvm_is_dup), the A-MSDU bit, the padding after the header and the
  IV and the MIC or FCS at the end (iwl_mvm_create_skb).
}
unit IntelWireless.MpduChecks;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions,
  IntelWireless.ReceiveChecks;

type
  TMpduVerdict = (MpduAccepted, MpduBadCrc, MpduMalformed, MpduBadMic, MpduUnknownSecurity, MpduDuplicate);

  TMpduResult = record
    { The frame without its padding and MIC (in the caller's Output). }
    Frame: PByte;
    FrameLength: Integer;
    { Receive* flags for the layer (Wireless.Adapters). }
    Flags: LongWord;
    { The frame as the descriptor gave it (for counting its kind). }
    Received: PByte;
    { What to count: a protected frame the firmware did not decrypt, the
      firmware's replay flag, a subframe of an A-MSDU. }
    NotDecrypted: Boolean;
    ReplayFlagged: Boolean;
    AmsduSubframe: Boolean;
  end;

{ An RX MPDU notification's payload (the descriptor, then the frame).
  FromAccessPoint: the frame's transmitter is the access point the
  station is added for, whose duplicates Duplicates tracks. Output: room
  for MaximumWirelessFrameBytes. }
function CheckReceivedMpdu(Payload: PByte; Length: Integer; var Duplicates: TDuplicateState; Bssid: PByte;
  StationAdded: Boolean; Output: PByte; out MpduResult: TMpduResult): TMpduVerdict;

implementation

uses
  Wireless.Adapters,
  IntelWireless.Bytes,
  IntelWireless.Commands;

function SameAddress(First, Second: PByte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if First[Index] <> Second[Index] then
      Exit(False);
  Result := True;
end;

function CheckReceivedMpdu(Payload: PByte; Length: Integer; var Duplicates: TDuplicateState; Bssid: PByte;
  StationAdded: Boolean; Output: PByte; out MpduResult: TMpduResult): TMpduVerdict;
var
  FrameLength: Integer;
  CryptLength: Integer = 0;
  Status: LongWord;
  Frame: PByte;
  AllowSamePacketNumber: Boolean;
begin
  MpduResult.Frame := nil;
  MpduResult.FrameLength := 0;
  MpduResult.Flags := 0;
  MpduResult.Received := nil;
  MpduResult.NotDecrypted := False;
  MpduResult.ReplayFlagged := False;
  MpduResult.AmsduSubframe := False;
  if Length < ReceiveDescriptorBytes + 24 then
    Exit(MpduMalformed);
  FrameLength := GetWord(Payload, DescriptorLengthOffset);
  Status := GetLong(Payload, DescriptorStatusOffset);
  if ((Status and MpduStatusCrcOk) = 0) or ((Status and MpduStatusOverrunOk) = 0) then
    Exit(MpduBadCrc);
  if (FrameLength < 24) or (ReceiveDescriptorBytes + FrameLength > Length) or
    (FrameLength > MaximumWirelessFrameBytes) then
    Exit(MpduMalformed);
  Frame := Payload + ReceiveDescriptorBytes;
  MpduResult.Received := Frame;
  case ReceiveSecurityOf(Frame, Status, GetWord(Payload, DescriptorPhyInfoOffset), CryptLength) of
    ReceiveSecurityBadMic: Exit(MpduBadMic);
    ReceiveSecurityUnknownInAggregate: Exit(MpduUnknownSecurity);
    ReceiveSecurityDecrypted: MpduResult.Flags := ReceiveDecrypted or ReceiveSecurityHeaderPresent;
    ReceiveSecurityUnsupported: MpduResult.NotDecrypted := True;
  else
    MpduResult.NotDecrypted := (Frame[1] and $40) <> 0;
  end;
  MpduResult.ReplayFlagged := (Status and MpduStatusReplayError) <> 0;
  if StationAdded and SameAddress(Frame + 10, Bssid) then
  begin
    if IsDuplicateMpdu(Duplicates, Frame, FrameLength, Payload[DescriptorAmsduInfoOffset],
      Payload[DescriptorMacFlags2Offset], AllowSamePacketNumber) then
      Exit(MpduDuplicate);
    if AllowSamePacketNumber then
      MpduResult.Flags := MpduResult.Flags or ReceiveAllowSamePacketNumber;
  end;
  if (Payload[DescriptorMacFlags2Offset] and MacFlags2Amsdu) <> 0 then
  begin
    MpduResult.AmsduSubframe := True;
    ClearAmsduPresent(Frame, FrameLength);
  end;
  FrameLength := StripReceivedFrame(Frame, FrameLength, (Payload[DescriptorMacFlags2Offset] and MacFlags2Pad) <> 0,
    CryptLength, MicCrcLength(Payload[DescriptorMacFlags1Offset]), Output);
  if FrameLength < 24 then
    Exit(MpduMalformed);
  MpduResult.Frame := Output;
  MpduResult.FrameLength := FrameLength;
  Result := MpduAccepted;
end;

end.
