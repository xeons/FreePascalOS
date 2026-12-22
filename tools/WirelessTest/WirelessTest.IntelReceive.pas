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
}

{
  The Intel driver's receive and transmit data path against iwlwifi
  (mvm/rxmq.c, mvm/tx.c, mvm/mld-key.c), as the Framework Laptop 16's
  AX210 needed it: associated, keys in, DHCP over broadcast, and yet no
  unicast frame came through. A decrypted unicast QoS data frame comes
  with 2 bytes of padding after its CCMP header (the firmware aligns the
  payload after the IV); the driver took them from right after the
  802.11 header, cutting the CCMP header's packet number in two, and the
  layer dropped every such frame as a replay. Broadcast frames (no QoS
  control: a 24-byte header, no padding) and the handshake's EAPOL
  frames (no IV) were not touched, which is why they worked.

  Checked here: the descriptor's numbers against iwlwifi's headers, the
  padding, the security status, the duplicate check and A-MSDU
  subframes, the packet number of A-MSDU subframes, the reorder buffer
  (in order, out of order, the NSSN moving, the firmware's frame release
  and its timer, A-MSDU subframes, a full pool), and the bytes of the
  pairwise SEC_KEY_CMD, of SCD_QUEUE_CONFIG_CMD for the data TID and of
  the TX_CMD of a unicast QoS data frame.
}
unit WirelessTest.IntelReceive;

{$mode objfpc}{$H+}

interface

procedure TestIntelReceive;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Replay,
  IntelWireless.Commands,
  IntelWireless.QueueSizes,
  IntelWireless.Notifications,
  IntelWireless.Reorder,
  IntelWireless.ReceiveChecks;

{$i WirelessTest.IntelLayouts.inc}

procedure TestDescriptorNumbers;
begin
  Check((DescriptorLengthOffset = IwlAt_iwl_rx_mpdu_desc_mpdu_len) and
    (DescriptorMacFlags1Offset = IwlAt_iwl_rx_mpdu_desc_mac_flags1) and
    (DescriptorMacFlags2Offset = IwlAt_iwl_rx_mpdu_desc_mac_flags2) and
    (DescriptorAmsduInfoOffset = IwlAt_iwl_rx_mpdu_desc_amsdu_info) and
    (DescriptorPhyInfoOffset = IwlAt_iwl_rx_mpdu_desc_phy_info) and
    (DescriptorStatusOffset = IwlAt_iwl_rx_mpdu_desc_status) and
    (DescriptorReorderOffset = IwlAt_iwl_rx_mpdu_desc_reorder_data) and
    (ReceiveDescriptorBytes = IwlSize_iwl_rx_mpdu_desc), 'iwl_rx_mpdu_desc: the offsets the driver reads');
  Check((MpduStatusCrcOk = IwlValue_IWL_RX_MPDU_STATUS_CRC_OK) and
    (MpduStatusOverrunOk = IwlValue_IWL_RX_MPDU_STATUS_OVERRUN_OK) and
    (MpduStatusKeyValid = IwlValue_IWL_RX_MPDU_STATUS_KEY_VALID) and
    (MpduStatusIcvOk = IwlValue_IWL_RX_MPDU_STATUS_ICV_OK) and
    (MpduStatusMicOk = IwlValue_IWL_RX_MPDU_STATUS_MIC_OK) and
    (MpduStatusReplayError = IwlValue_IWL_RX_MPDU_STATUS_REPLAY_ERROR) and
    (MpduStatusSecurityMask = IwlValue_IWL_RX_MPDU_STATUS_SEC_MASK) and
    (MpduSecurityNone = IwlValue_IWL_RX_MPDU_STATUS_SEC_NONE) and
    (MpduSecurityWep = IwlValue_IWL_RX_MPDU_STATUS_SEC_WEP) and
    (MpduSecurityCcm = IwlValue_IWL_RX_MPDU_STATUS_SEC_CCM) and
    (MpduSecurityTkip = IwlValue_IWL_RX_MPDU_STATUS_SEC_TKIP) and
    (MpduSecurityExtendedEncryption = IwlValue_IWL_RX_MPDU_STATUS_SEC_EXT_ENC) and
    (MpduSecurityGcm = IwlValue_IWL_RX_MPDU_STATUS_SEC_GCM) and
    (MpduSecurityUnknown = IwlValue_IWL_RX_MPDU_STATUS_SEC_UNKNOWN) and
    (MpduStatusDecrypted = IwlValue_IWL_RX_MPDU_STATUS_DECRYPTED) and
    (MpduStatusDuplicate = IwlValue_IWL_RX_MPDU_STATUS_DUPLICATE), 'enum iwl_rx_mpdu_status');
  Check((MacFlags1MicCrcLengthMask = IwlValue_IWL_RX_MPDU_MFLG1_MIC_CRC_LEN_MASK) and
    (MacFlags2Pad = IwlValue_IWL_RX_MPDU_MFLG2_PAD) and (MacFlags2Amsdu = IwlValue_IWL_RX_MPDU_MFLG2_AMSDU) and
    (AmsduSubframeIndexMask = IwlValue_IWL_RX_MPDU_AMSDU_SUBFRAME_IDX_MASK) and
    (AmsduLastSubframe = IwlValue_IWL_RX_MPDU_AMSDU_LAST_SUBFRAME) and
    (PhyInfoAmpdu = IwlValue_IWL_RX_MPDU_PHY_AMPDU), 'the descriptor''s flags');
  Check((TransmitStatusMask = IwlValue_TX_STATUS_MSK) and (TransmitStatusSuccess = IwlValue_TX_STATUS_SUCCESS) and
    (TransmitStatusDirectDone = IwlValue_TX_STATUS_DIRECT_DONE), 'enum iwl_tx_status');
end;

{ A QoS data frame from the access point to us (from DS): 26-byte
  header, sequence Sequence, TID Tid, the Protected bit if Protect. }
procedure MakeQosData(Frame: PByte; Protect: Boolean; Sequence: Word; Tid: Byte);
var
  Index: Integer;
begin
  FillChar(Frame^, 26, 0);
  Frame[0] := $88;
  Frame[1] := $02;
  if Protect then
    Frame[1] := Frame[1] or $40;
  for Index := 0 to 5 do
  begin
    Frame[4 + Index] := $A0 + Index;
    Frame[10 + Index] := $B0 + Index;
    Frame[16 + Index] := $C0 + Index;
  end;
  Frame[22] := (Sequence shl 4) and $F0;
  Frame[23] := Sequence shr 4;
  Frame[24] := Tid;
end;

procedure TestPadding;
var
  Frame, Output: array[0..127] of Byte;
  Index, Length, KeyIndex: Integer;
  PacketNumber: QWord;
begin
  { What the AX210 hands up for a decrypted unicast QoS data frame: the
    header, the CCMP header (PN 0x0000_0000_0102: PN0 2, PN1 1, ExtIV,
    key 0), the 2 bytes of padding, the LLC/SNAP and the body. }
  MakeQosData(@Frame[0], True, 7, 0);
  Frame[26] := $02;
  Frame[27] := $01;
  Frame[28] := 0;
  Frame[29] := $20;
  for Index := 30 to 33 do
    Frame[Index] := 0;
  Frame[34] := $EE;
  Frame[35] := $EE;
  for Index := 0 to 19 do
    Frame[36 + Index] := $40 + Index;
  FillChar(Output, SizeOf(Output), $55);
  Length := StripReceivedFrame(@Frame[0], 56, True, CcmpHeaderLength, 0, @Output[0]);
  Check(Length = 54, 'a padded MPDU is 2 bytes shorter than its descriptor says, got ' + IntToStr(Length));
  Check(CompareByte(Output[0], Frame[0], 34) = 0, 'the header and the whole CCMP header are kept');
  Check(SecurityHeaderPacketNumber(@Output[26], PacketNumber, KeyIndex) and (PacketNumber = $0102) and (KeyIndex = 0),
    'the CCMP header still reads: Extended IV set, packet number 0x102');
  Check((Output[34] = $40) and (Output[53] = $53) and (Output[54] = $55),
    'the padding after the CCMP header is gone, the body follows it, nothing written past it');
  { The old way (the padding taken from right after the 802.11 header)
    left PN2 where the key byte belongs: no Extended IV, a "replay". }
  Move(Frame[0], Output[0], 26);
  Move(Frame[28], Output[26], 28);
  Check(not SecurityHeaderPacketNumber(@Output[26], PacketNumber, KeyIndex),
    'cutting the 2 bytes after the 802.11 header breaks the CCMP header (what the laptop did)');
  { Unprotected (the EAPOL frames of the handshake): the padding is right
    after the header. }
  MakeQosData(@Frame[0], False, 8, 0);
  Frame[26] := $EE;
  Frame[27] := $EE;
  for Index := 0 to 9 do
    Frame[28 + Index] := $60 + Index;
  Length := StripReceivedFrame(@Frame[0], 38, True, 0, 0, @Output[0]);
  Check((Length = 36) and (Output[26] = $60) and (Output[35] = $69), 'unprotected: the padding after the header goes');
  { Not padded: copied as it is; the MIC/CRC bytes the RADA left come off. }
  Length := StripReceivedFrame(@Frame[0], 38, False, 0, 0, @Output[0]);
  Check((Length = 38) and (CompareByte(Output[0], Frame[0], 38) = 0), 'no padding: the frame as it came');
  Check(MicCrcLength($40) = 8, 'mac_flags1''s MIC/CRC length is in 2-byte units (bits 4-7)');
  Check(StripReceivedFrame(@Frame[0], 38, False, 0, MicCrcLength($20), @Output[0]) = 34,
    'the bytes of MIC or FCS the RADA left come off the end');
  Check(StripReceivedFrame(@Frame[0], 30, True, CcmpHeaderLength, 0, @Output[0]) = -1,
    'too short for the header, the CCMP header and the padding');
  { A non-QoS group frame (24-byte header) is not padded. }
  Frame[0] := $08;
  Check(ReceivedHeaderLength(@Frame[0], 38) = 24, 'data without QoS: a 24-byte header');
  Frame[0] := $88;
  Frame[1] := $83;
  Check(ReceivedHeaderLength(@Frame[0], 60) = 36, 'QoS data with four addresses and an HT control: 36 bytes');
end;

procedure TestSecurity;
var
  Frame: array[0..63] of Byte;
  CryptLength: Integer;
begin
  MakeQosData(@Frame[0], True, 1, 0);
  Check((ReceiveSecurityOf(@Frame[0], MpduSecurityCcm or MpduStatusMicOk or MpduStatusDecrypted, 0, CryptLength) =
    ReceiveSecurityDecrypted) and (CryptLength = 8), 'CCMP with the MIC good: decrypted, an 8-byte CCMP header');
  Check(ReceiveSecurityOf(@Frame[0], MpduSecurityCcm or MpduStatusMicOk, 0, CryptLength) = ReceiveSecurityDecrypted,
    'iwlwifi checks the MIC only (not the DECRYPTED bit)');
  Check(ReceiveSecurityOf(@Frame[0], MpduSecurityGcm or MpduStatusMicOk, 0, CryptLength) = ReceiveSecurityDecrypted,
    'GCMP as CCMP');
  Check(ReceiveSecurityOf(@Frame[0], MpduSecurityCcm, 0, CryptLength) = ReceiveSecurityBadMic,
    'CCMP with a bad MIC is dropped');
  Check(ReceiveSecurityOf(@Frame[0], MpduSecurityUnknown, PhyInfoAmpdu, CryptLength) =
    ReceiveSecurityUnknownInAggregate, 'an unknown security status inside an A-MPDU is dropped');
  Check((ReceiveSecurityOf(@Frame[0], MpduSecurityUnknown, 0, CryptLength) = ReceiveSecurityPlain) and
    (CryptLength = 0), 'outside an aggregate it goes on undecrypted (the layer drops it)');
  Check((ReceiveSecurityOf(@Frame[0], MpduSecurityNone, 0, CryptLength) = ReceiveSecurityPlain), 'not decrypted');
  Check((ReceiveSecurityOf(@Frame[0], MpduSecurityTkip or MpduStatusMicOk, 0, CryptLength) =
    ReceiveSecurityUnsupported) and (CryptLength = 8), 'TKIP: not taken, its IV 8 bytes for the padding');
  MakeQosData(@Frame[0], False, 1, 0);
  Check((ReceiveSecurityOf(@Frame[0], MpduSecurityCcm or MpduStatusMicOk, 0, CryptLength) = ReceiveSecurityPlain) and
    (CryptLength = 0), 'a frame without the Protected bit is plain whatever the status says');
end;

procedure TestDuplicates;
var
  State: TDuplicateState;
  Frame: array[0..63] of Byte;
  Same: Boolean;
begin
  ResetDuplicateState(State);
  MakeQosData(@Frame[0], True, 100, 0);
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same) and not Same, 'the first frame of a TID');
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same), 'the same sequence without the Retry bit goes on');
  Frame[1] := Frame[1] or $08;
  Check(IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same), 'a retry of the last frame is a duplicate');
  { A-MSDU subframes: sequence 101, subframes 0, 1, 2. }
  MakeQosData(@Frame[0], True, 101, 0);
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 0, MacFlags2Amsdu, Same) and not Same, 'the first subframe');
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 1, MacFlags2Amsdu, Same) and Same,
    'the second subframe: the first one''s packet number is allowed again');
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 2 or AmsduLastSubframe, MacFlags2Amsdu, Same) and Same,
    'the last subframe too');
  Frame[1] := Frame[1] or $08;
  Check(IsDuplicateMpdu(State, @Frame[0], 40, 1, MacFlags2Amsdu, Same), 'a retried subframe already seen is dropped');
  MakeQosData(@Frame[0], True, 101, 5);
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same), 'each TID has its own last sequence');
  MakeQosData(@Frame[0], True, 101, 9);
  Check(IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same), 'a TID above 7 is dropped');
  MakeQosData(@Frame[0], True, 101, 0);
  Frame[1] := Frame[1] or $08;
  Frame[4] := $FF;
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same), 'group-addressed frames are not checked');
  MakeQosData(@Frame[0], True, 101, 0);
  Frame[24] := $80;
  ClearAmsduPresent(@Frame[0], 40);
  Check(Frame[24] = 0, 'the A-MSDU Present bit of a split subframe is cleared');
end;

procedure TestSamePacketNumber;
var
  Counters: TReplayCounters;
begin
  ResetReplayCounters(Counters);
  Check(AcceptPacketNumber(Counters, 0, 10), 'the first packet number');
  Check(not AcceptPacketNumber(Counters, 0, 10), 'the same one again is a replay');
  Check(AcceptPacketNumber(Counters, 0, 10, True), 'unless it is a later subframe of the same A-MSDU');
  Check(not AcceptPacketNumber(Counters, 0, 9, True), 'a lower one never');
  Check(AcceptPacketNumber(Counters, 0, 11), 'the next');
  Check((ReceiveAllowSamePacketNumber and (ReceiveDecrypted or ReceiveSecurityHeaderPresent or ReceiveMicPresent or
    ReceiveDecryptFailed or ReceiveFromScan or ReceiveReplayChecked)) = 0, 'the receive flag is a bit of its own');
end;

var
  Delivered: array[0..63] of Word;
  DeliveredCount: Integer;

procedure Deliver(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
begin
  if DeliveredCount <= High(Delivered) then
    Delivered[DeliveredCount] := Frame[0] or (Word(Frame[1]) shl 8);
  Inc(DeliveredCount);
end;

function Offer(var Session: TReorderSession; Sn, Nssn: Word; Amsdu, Last: Boolean): TReorderVerdict;
var
  Frame: array[0..31] of Byte;
  Info: TWirelessReceiveInfo;
begin
  FillChar(Frame, SizeOf(Frame), 0);
  FillChar(Info, SizeOf(Info), 0);
  Frame[0] := Sn and $FF;
  Frame[1] := Sn shr 8;
  Result := ReorderFrame(Session, Sn, Nssn, False, False, Amsdu, Last, @Frame[0], SizeOf(Frame), Info, @Deliver, nil);
  if Result in [ReorderPassOn, ReorderOverflowed] then
    Deliver(nil, @Frame[0], SizeOf(Frame), Info);
end;

procedure TestReorderReleases;
var
  Session: TReorderSession;
  Pool: PReorderPool;
  Sn: Integer;
begin
  New(Pool);
  { Session starting at 1, as the laptop's (TID 0, BAID 0, window 64). }
  StartReorderSession(Session, Pool, 0, 64, 1);
  DeliveredCount := 0;
  Check((Offer(Session, 1, 2, False, False) = ReorderPassOn) and (Offer(Session, 2, 3, False, False) = ReorderPassOn),
    'in order: each frame goes on at once');
  Check((Session.HeadSn = 3) and (DeliveredCount = 2), 'the head follows the NSSN');
  { 4 and 5 arrive, 3 is lost: the firmware's reorder timer gives up on
    it and sends FRAME_RELEASE with NSSN 6. }
  Check((Offer(Session, 4, 3, False, False) = ReorderStored) and (Offer(Session, 5, 3, False, False) = ReorderStored),
    'frames after a hole are held');
  Check(Session.StoredCount = 2, 'two held');
  ReleaseReorderFrames(Session, 6, @Deliver, nil);
  Check((DeliveredCount = 4) and (Delivered[2] = 4) and (Delivered[3] = 5) and (Session.StoredCount = 0) and
    (Session.HeadSn = 6), 'the frame release (the timer) hands them on in order and moves the head');
  { A late 3 is old now: the firmware marks it so. }
  Check(ReorderFrame(Session, 3, 6, True, False, False, False, @Pool^[0].Bytes[0], 8, Pool^[0].Info, @Deliver, nil) =
    ReorderDropped, 'the late frame the firmware calls old is dropped');
  { After a timer release the NSSN may lag behind the head: the next
    frame at the head still goes on at once. }
  Check(Offer(Session, 6, 5, False, False) = ReorderPassOn, 'the head''s frame with a lagging NSSN');
  Check(Session.HeadSn = 7, 'and the head moves on by one');
  { A-MSDU: the NSSN of a subframe that is not the last is not trusted. }
  Check(Offer(Session, 8, 7, False, False) = ReorderStored, 'a frame after a hole');
  Check(Offer(Session, 7, 9, True, False) = ReorderStored, 'the hole''s first subframe is held');
  Check(DeliveredCount = 5, 'nothing released on a subframe that is not the last');
  Check(Offer(Session, 7, 9, True, True) = ReorderStored, 'the last subframe');
  Check((DeliveredCount = 8) and (Delivered[5] = 7) and (Delivered[6] = 7) and (Delivered[7] = 8),
    'then both subframes of 7 and the frame 8 go on, in order');
  { A BAR's release (BAR_FRAME_RELEASE) moves the window the same way. }
  Check(Offer(Session, 11, 9, False, False) = ReorderStored, 'held behind 9 and 10');
  ReleaseReorderFrames(Session, 12, @Deliver, nil);
  Check((DeliveredCount = 9) and (Delivered[8] = 11), 'the BAR''s NSSN releases it');
  { A full pool: what was held goes on, then the frame. }
  StartReorderSession(Session, Pool, 0, 64, 0);
  DeliveredCount := 0;
  for Sn := 1 to ReorderPoolFrames do
    Offer(Session, Sn and $FFF, 0, True, False);
  Check((Session.StoredCount = ReorderPoolFrames) and (DeliveredCount = 0), 'the pool fills');
  Check(Offer(Session, ReorderPoolFrames + 1, 0, False, False) = ReorderOverflowed,
    'one more: the pool overflows (counted by the driver)');
  Check((DeliveredCount = ReorderPoolFrames + 1) and (Session.StoredCount = 0), 'everything went on');
  Dispose(Pool);
end;

procedure TestTransmitCommands;
var
  Buffer: array[0..255] of Byte;
  Frame: array[0..63] of Byte;
  Key: array[0..15] of Byte;
  Index, Length: Integer;
begin
  { iwl_mvm_mld_send_key for the pairwise CCMP key of the AP station
    (fw id 0): ADD, sta_mask BIT(0), key_id 0, CIPHER_CCMP only (no
    MCAST), the key, tkip keys 0, rx_seq 0, tx_seq 0 (a new key). }
  for Index := 0 to 15 do
    Key[Index] := $10 + Index;
  FillChar(Buffer, SizeOf(Buffer), $CC);
  Length := EncodeSecurityKey(@Buffer[0], 1 shl AccessPointStationId, 0, 4, False, @Key[0], 16, 0);
  Check(Length = IwlSize_iwl_sec_key_cmd, 'SEC_KEY_CMD: the whole iwl_sec_key_cmd');
  Check(GetLong(@Buffer[0], IwlAt_iwl_sec_key_cmd_action) = IwlValue_FW_CTXT_ACTION_ADD, 'SEC_KEY pairwise: ADD');
  Check(GetLong(@Buffer[0], IwlAt_iwl_sec_key_cmd_u_add_sta_mask) = 1, 'SEC_KEY pairwise: the AP station''s bit');
  Check(GetLong(@Buffer[0], IwlAt_iwl_sec_key_cmd_u_add_key_id) = 0, 'SEC_KEY pairwise: key id 0');
  Check(GetLong(@Buffer[0], IwlAt_iwl_sec_key_cmd_u_add_key_flags) = IwlValue_IWL_SEC_KEY_FLAG_CIPHER_CCMP,
    'SEC_KEY pairwise: CIPHER_CCMP, no MCAST, no MFP');
  Check(CompareByte(Buffer[IwlAt_iwl_sec_key_cmd_u_add_key], Key[0], 16) = 0, 'SEC_KEY pairwise: the key');
  for Index := IwlAt_iwl_sec_key_cmd_u_add_key + 16 to IwlSize_iwl_sec_key_cmd - 1 do
    if Buffer[Index] <> 0 then
    begin
      Check(False, 'SEC_KEY pairwise: byte ' + IntToStr(Index) + ' is not 0 (the key''s rest, TKIP keys, sequences)');
      Break;
    end;
  { iwl_mvm_tvqm_enable_txq for TID 0 of the AP station with HE: ADD,
    sta_mask, the TID, flags 0, cb_size TFD_QUEUE_CB_SIZE(1024) = 7. }
  FillChar(Buffer, SizeOf(Buffer), $CC);
  Length := EncodeQueueAdd(@Buffer[0], 1 shl AccessPointStationId, 0, QueueSizeCode(StationQueueSize(True)), $1000,
    $2000);
  Check((Length = IwlSize_iwl_scd_queue_cfg_cmd) and (GetLong(@Buffer[0], IwlAt_iwl_scd_queue_cfg_cmd_operation) = 0)
    and (GetLong(@Buffer[0], IwlAt_iwl_scd_queue_cfg_cmd_u_add_sta_mask) = 1) and
    (GetLong(@Buffer[0], IwlAt_iwl_scd_queue_cfg_cmd_u_add_tid) = 0) and
    (GetLong(@Buffer[0], IwlAt_iwl_scd_queue_cfg_cmd_u_add_flags) = 0) and
    (GetLong(@Buffer[0], IwlAt_iwl_scd_queue_cfg_cmd_u_add_cb_size) = 7),
    'SCD_QUEUE_CONFIG for the data TID: the AP station, TID 0, 1024 entries');
  { iwl_mvm_set_tx_params (AX210): a protected unicast QoS data frame
    once authorized: flags 0 (encrypted, the firmware's rate), the MAC
    header of 26 bytes (13 words) with the pad bit, the frame's length,
    the header copied and padded to 4 bytes. }
  MakeQosData(@Frame[0], True, 3, 0);
  Frame[1] := $41;
  FillChar(Buffer, SizeOf(Buffer), $CC);
  Length := EncodeTransmitCommand(@Buffer[0], @Frame[0], 60, 26, 0, 0);
  Check(Length = IwlSize_iwl_tx_cmd + 28, 'TX_CMD: the command, the 26-byte header and 2 bytes of padding');
  Check((GetWord(@Buffer[0], IwlAt_iwl_tx_cmd_len) = 60) and (GetWord(@Buffer[0], IwlAt_iwl_tx_cmd_flags) = 0),
    'TX_CMD: the length, no flags for authorized data');
  Check(GetLong(@Buffer[0], IwlAt_iwl_tx_cmd_offload_assist) = (13 shl IwlValue_TX_CMD_OFFLD_MH_SIZE) or
    (1 shl IwlValue_TX_CMD_OFFLD_PAD), 'TX_CMD: offload_assist (MH size in words, the pad bit)');
  Check(GetLong(@Buffer[0], IwlAt_iwl_tx_cmd_rate_n_flags) = 0, 'TX_CMD: the firmware picks the rate');
  Check((CompareByte(Buffer[IwlAt_iwl_tx_cmd_hdr], Frame[0], 26) = 0) and (Buffer[IwlAt_iwl_tx_cmd_hdr + 26] = 0) and
    (Buffer[IwlAt_iwl_tx_cmd_hdr + 27] = 0), 'TX_CMD: the header (To DS, Protected) and its padding');
  Check((IwlValue_IWL_TX_FLAGS_ENCRYPT_DIS = 2) and (IwlValue_IWL_TX_FLAGS_HIGH_PRI = 4),
    'the TX flags the driver uses (encryption off, high priority)');
end;

procedure TestIntelReceive;
begin
  TestDescriptorNumbers;
  TestPadding;
  TestSecurity;
  TestDuplicates;
  TestSamePacketNumber;
  TestReorderReleases;
  TestTransmitCommands;
end;

end.
