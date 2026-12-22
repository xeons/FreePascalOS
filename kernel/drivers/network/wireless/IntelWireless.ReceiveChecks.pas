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
  What iwlwifi's iwl_mvm_rx_mpdu_mq (mvm/rxmq.c) does to a received MPDU
  before mac80211 sees it, for the AX210 family's 64-byte descriptor
  (iwl_rx_mpdu_desc):
    the security status (iwl_mvm_rx_crypto): CCMP and GCMP frames count
      as decrypted when the MIC checked (the 8-byte CCMP/GCMP header
      stays, the MIC is gone), a bad MIC drops the frame, and so does an
      unknown security status inside an A-MPDU;
    the duplicate check (iwl_mvm_is_dup): a retried frame with the
      sequence control and A-MSDU subframe index of the last one of its
      TID is dropped; the later subframes of an A-MSDU may carry the
      packet number of the first (RX_FLAG_ALLOW_SAME_PN);
    the A-MSDU bit: the hardware splits A-MSDUs into one MPDU per
      subframe, copying the 802.11 header; the A-MSDU Present bit of its
      QoS control is cleared, each MPDU then reads as a plain one;
    the padding (iwl_mvm_create_skb): with MFLG2_PAD the firmware put 2
      bytes after the header AND the security header (the IV) - not right
      after the 802.11 header - to align the payload; and the bytes of a
      MIC or FCS the RADA left (MFLG1_MIC_CRC_LEN) come off the end.
  Pure; the host test checks it.
}
unit IntelWireless.ReceiveChecks;

{$mode objfpc}
{$pointermath on}

interface

const
  ReceiveDescriptorBytes = 64;
  { iwl_rx_mpdu_desc: mpdu_len, mac_flags1, mac_flags2, amsdu_info,
    phy_info (16 bits, unaligned), status, reorder_data. }
  DescriptorLengthOffset = 0;
  DescriptorMacFlags1Offset = 2;
  DescriptorMacFlags2Offset = 3;
  DescriptorAmsduInfoOffset = 4;
  DescriptorPhyInfoOffset = 5;
  DescriptorStatusOffset = 12;
  DescriptorReorderOffset = 16;

  { enum iwl_rx_mpdu_status. }
  MpduStatusCrcOk = $00000001;
  MpduStatusOverrunOk = $00000002;
  MpduStatusKeyValid = $00000008;
  MpduStatusIcvOk = $00000020;
  MpduStatusMicOk = $00000040;
  MpduStatusReplayError = $00000080;
  MpduStatusSecurityMask = $00000700;
  MpduSecurityNone = $00000000;
  MpduSecurityWep = $00000100;
  MpduSecurityCcm = $00000200;
  MpduSecurityTkip = $00000300;
  MpduSecurityExtendedEncryption = $00000400;
  MpduSecurityGcm = $00000500;
  MpduSecurityUnknown = $00000700;
  MpduStatusDecrypted = $00000800;
  MpduStatusDuplicate = $00400000;
  { enum iwl_rx_mpdu_mac_flags1 / 2, iwl_rx_mpdu_amsdu_info,
    iwl_rx_mpdu_phy_info. }
  MacFlags1MicCrcLengthMask = $F0;
  MacFlags1MicCrcLengthShift = 4;
  MacFlags2Pad = $20;
  MacFlags2Amsdu = $40;
  AmsduSubframeIndexMask = $7F;
  AmsduLastSubframe = $80;
  PhyInfoAmpdu = $0020;

  { IEEE80211_CCMP_HDR_LEN (also GCMP's and TKIP's IV), WEP's IV. }
  CcmpHeaderLength = 8;
  WepIvLength = 4;
  { The duplicate state's slot of frames without QoS (IWL_MAX_TID_COUNT). }
  NonQosDuplicateSlot = 8;

type
  TReceiveSecurity = (
    { No protection, or the firmware did not decrypt it (no key): the
      802.11 layer decides. }
    ReceiveSecurityPlain,
    { Decrypted, the MIC checked; the CCMP/GCMP header still there. }
    ReceiveSecurityDecrypted,
    { Dropped: the MIC failed. }
    ReceiveSecurityBadMic,
    { Dropped: an unknown security status in an A-MPDU. }
    ReceiveSecurityUnknownInAggregate,
    { Protected with a cipher the driver does not offer (WEP, TKIP):
      not decrypted for the layer, the IV's length for the padding. }
    ReceiveSecurityUnsupported);

  { iwl_mvm_rxq_dup_data: the last sequence control and A-MSDU subframe
    index per TID, and for frames without QoS. }
  TDuplicateState = record
    LastSequence: array[0..NonQosDuplicateSlot] of Word;
    LastSubframe: array[0..NonQosDuplicateSlot] of Byte;
  end;

{ The 802.11 header's length (24, 26 with QoS, +6 with four addresses,
  +4 with an HT control in a QoS data frame); 0 if Length is short. }
function ReceivedHeaderLength(Frame: PByte; Length: Integer): Integer;
{ iwl_mvm_rx_crypto for the frame and the descriptor's status and
  phy_info; CryptLength: the security header's bytes after the 802.11
  header (what the padding follows). }
function ReceiveSecurityOf(Frame: PByte; Status: LongWord; PhyInfo: Word; out CryptLength: Integer):
  TReceiveSecurity;
{ The bytes of MIC or FCS the RADA left at the end (mac_flags1). }
function MicCrcLength(MacFlags1: Byte): Integer;
{ iwl_mvm_create_skb: the frame without the 2 bytes of padding that
  follow the header and CryptLength bytes of security header (when
  Padded), and without MicCrc bytes at the end; copied to Output.
  The length, or -1 if the frame is too short for it. }
function StripReceivedFrame(Frame: PByte; FrameLength: Integer; Padded: Boolean; CryptLength, MicCrc: Integer;
  Output: PByte): Integer;

{ iwl_mvm_add_sta: every last sequence 0xFFFF (none yet). }
procedure ResetDuplicateState(out State: TDuplicateState);
{ iwl_mvm_is_dup for a unicast frame from the access point: True to
  drop it (a retry seen already, or a TID above 7). AllowSamePacketNumber:
  a later subframe of the A-MSDU the last frame started. }
function IsDuplicateMpdu(var State: TDuplicateState; Frame: PByte; Length: Integer; AmsduInfo, MacFlags2: Byte;
  out AllowSamePacketNumber: Boolean): Boolean;
{ Clears the A-MSDU Present bit of a QoS data frame's QoS control. }
procedure ClearAmsduPresent(Frame: PByte; Length: Integer);

implementation

uses
  IntelWireless.Bytes;

const
  FrameTypeMaskBits = $0C;
  FrameTypeManagementBits = $00;
  FrameTypeControlBits = $04;
  FrameTypeDataBits = $08;
  QosSubtypeBit = $80;
  { Null-function subtypes carry no data (ieee80211_is_any_nullfunc). }
  NullFunctionBit = $40;
  FlagProtected = $40;
  FlagRetry = $08;
  FlagOrder = $80;
  FlagsBothDs = $03;
  QosAmsduPresentBit = $80;

function IsQosData(Frame: PByte): Boolean;
begin
  Result := ((Frame[0] and FrameTypeMaskBits) = FrameTypeDataBits) and ((Frame[0] and QosSubtypeBit) <> 0);
end;

function ReceivedHeaderLength(Frame: PByte; Length: Integer): Integer;
begin
  Result := 0;
  if Length < 24 then
    Exit;
  Result := 24;
  if (Frame[0] and FrameTypeMaskBits) = FrameTypeDataBits then
  begin
    if (Frame[1] and FlagsBothDs) = FlagsBothDs then
      Inc(Result, 6);
    if (Frame[0] and QosSubtypeBit) <> 0 then
    begin
      Inc(Result, 2);
      if (Frame[1] and FlagOrder) <> 0 then
        Inc(Result, 4);
    end;
  end
  else if ((Frame[0] and FrameTypeMaskBits) = FrameTypeManagementBits) and ((Frame[1] and FlagOrder) <> 0) then
    Inc(Result, 4);
  if Result > Length then
    Result := 0;
end;

function ReceiveSecurityOf(Frame: PByte; Status: LongWord; PhyInfo: Word; out CryptLength: Integer):
  TReceiveSecurity;
var
  Security: LongWord;
begin
  CryptLength := 0;
  Result := ReceiveSecurityPlain;
  Security := Status and MpduStatusSecurityMask;
  { Unknown frames in an aggregate are dropped (outside monitor mode). }
  if ((PhyInfo and PhyInfoAmpdu) <> 0) and (Security = MpduSecurityUnknown) then
    Exit(ReceiveSecurityUnknownInAggregate);
  if ((Frame[1] and FlagProtected) = 0) or (Security = MpduSecurityNone) then
    Exit;
  case Security of
    MpduSecurityCcm, MpduSecurityGcm:
      begin
        { "alg is CCM: check MIC only". }
        if (Status and MpduStatusMicOk) = 0 then
          Exit(ReceiveSecurityBadMic);
        CryptLength := CcmpHeaderLength;
        Result := ReceiveSecurityDecrypted;
      end;
    MpduSecurityTkip:
      begin
        CryptLength := CcmpHeaderLength;
        Result := ReceiveSecurityUnsupported;
      end;
    MpduSecurityWep:
      begin
        CryptLength := WepIvLength;
        Result := ReceiveSecurityUnsupported;
      end;
  end;
end;

function MicCrcLength(MacFlags1: Byte): Integer;
begin
  { u8_get_bits(mac_flags1, MIC_CRC_LEN_MASK) << 1. }
  Result := ((MacFlags1 and MacFlags1MicCrcLengthMask) shr MacFlags1MicCrcLengthShift) shl 1;
end;

function StripReceivedFrame(Frame: PByte; FrameLength: Integer; Padded: Boolean; CryptLength, MicCrc: Integer;
  Output: PByte): Integer;
var
  HeaderLength, PadLength: Integer;
begin
  Result := -1;
  HeaderLength := ReceivedHeaderLength(Frame, FrameLength);
  if HeaderLength = 0 then
    Exit;
  PadLength := 0;
  if Padded then
    PadLength := 2;
  { len -= 2 for the padding, then the MIC/CRC bytes when the frame is
    longer than them. }
  Result := FrameLength - PadLength;
  if Result > MicCrc then
    Dec(Result, MicCrc);
  Inc(HeaderLength, CryptLength);
  if Result < HeaderLength then
    Exit(-1);
  Move(Frame^, Output^, HeaderLength);
  if Result > HeaderLength then
    Move(Frame[HeaderLength + PadLength], Output[HeaderLength], Result - HeaderLength);
end;

procedure ResetDuplicateState(out State: TDuplicateState);
var
  Slot: Integer;
begin
  for Slot := 0 to NonQosDuplicateSlot do
  begin
    State.LastSequence[Slot] := $FFFF;
    State.LastSubframe[Slot] := 0;
  end;
end;

function IsDuplicateMpdu(var State: TDuplicateState; Frame: PByte; Length: Integer; AmsduInfo, MacFlags2: Byte;
  out AllowSamePacketNumber: Boolean): Boolean;
var
  HeaderLength, Slot: Integer;
  SequenceControl: Word;
  Subframe: Byte;
begin
  Result := False;
  AllowSamePacketNumber := False;
  HeaderLength := ReceivedHeaderLength(Frame, Length);
  if HeaderLength = 0 then
    Exit;
  { Control frames, null functions and group-addressed frames are not
    checked. }
  if ((Frame[0] and FrameTypeMaskBits) = FrameTypeControlBits) or (((Frame[0] and FrameTypeMaskBits) =
    FrameTypeDataBits) and ((Frame[0] and NullFunctionBit) <> 0)) or ((Frame[4] and 1) <> 0) then
    Exit;
  if IsQosData(Frame) then
  begin
    { The QoS control comes before an HT control. }
    if (Frame[1] and FlagOrder) <> 0 then
      Slot := Frame[HeaderLength - 6] and $0F
    else
      Slot := Frame[HeaderLength - 2] and $0F;
    if Slot >= NonQosDuplicateSlot then
      Exit(True);
  end
  else
    Slot := NonQosDuplicateSlot;
  SequenceControl := Frame[22] or (Word(Frame[23]) shl 8);
  Subframe := AmsduInfo and AmsduSubframeIndexMask;
  if ((Frame[1] and FlagRetry) <> 0) and (State.LastSequence[Slot] = SequenceControl) and
    (State.LastSubframe[Slot] >= Subframe) then
    Exit(True);
  AllowSamePacketNumber := (State.LastSequence[Slot] = SequenceControl) and (Subframe > State.LastSubframe[Slot]) and
    ((MacFlags2 and MacFlags2Amsdu) <> 0);
  State.LastSequence[Slot] := SequenceControl;
  State.LastSubframe[Slot] := Subframe;
end;

procedure ClearAmsduPresent(Frame: PByte; Length: Integer);
var
  HeaderLength, Position: Integer;
begin
  if not IsQosData(Frame) then
    Exit;
  HeaderLength := ReceivedHeaderLength(Frame, Length);
  if HeaderLength = 0 then
    Exit;
  Position := HeaderLength - 2;
  if (Frame[1] and FlagOrder) <> 0 then
    Dec(Position, 4);
  Frame[Position] := Frame[Position] and not QosAmsduPresentBit;
end;

end.
