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
  The Intel driver's transport rings and transmit parameters against
  iwlwifi (the numbers from WirelessTest.IntelLayouts.inc, built from
  Linux's headers):
    - a receive buffer holds one packet on the AX210 family
      (iwl_pcie_rx_handle_rb, pcie/gen1_2/rx.c:1413): what follows the
      first packet, left from an earlier use of the buffer, is not taken;
    - a packet spread over several buffers (IWL_RX_CD_FLAGS_FRAGMENTED)
      is passed over to its last buffer (iwl_pcie_rx_handle, rx.c:1553);
    - the reclaim of a transmit queue takes the SSN modulo the window and
      refuses an index whose entry before it is not in use
      (iwl_pcie_reclaim, tx.c:2343);
    - the TX response with other than one frame is refused
      (iwl_mvm_rx_tx_cmd, mvm/tx.c:1894);
    - management frames and data before the port opens go at the BSS's
      lowest basic rate on one antenna, with IWL_TX_FLAGS_CMD_RATE
      (iwl_mvm_set_tx_params, iwl_mvm_mac_ctxt_get_lowest_rate,
      iwl_mvm_v3_rate_to_fw);
    - a retried management frame from the AP is a duplicate as a data
      frame is (iwl_mvm_is_dup, mvm/rxmq.c:550).
}
unit WirelessTest.IntelTransport;

{$mode objfpc}{$H+}

interface

procedure TestIntelTransport;

implementation

uses
  SysUtils,
  TestChecks,
  IntelWireless.Bytes,
  IntelWireless.Commands,
  IntelWireless.Notifications,
  IntelWireless.ReceiveChecks,
  IntelWireless.RingIndices,
  IntelWireless.TransmitRates;

{$i WirelessTest.IntelLayouts.inc}

procedure TestReceiveBuffers;
var
  Buffer: array[0..4095] of Byte;
  Length: Integer;
  Descriptor: array[0..31] of Byte;
  NextIsFragment: Boolean;
begin
  Check((ReceiveFrameSizeMask = IwlValue_FH_RSCSR_FRAME_SIZE_MSK) and
    (ReceiveFrameInvalid = IwlValue_FH_RSCSR_FRAME_INVALID) and (ReceiveFrameAlign = IwlValue_FH_RSCSR_FRAME_ALIGN),
    'the receive buffer''s length word: FH_RSCSR_* as iwl-trans.h has them');
  Check((CompletionDescriptorBytes = IwlSize_iwl_rx_completion_desc) and
    (CompletionBufferIdOffset = IwlAt_iwl_rx_completion_desc_rbid) and
    (CompletionFlagsOffset = IwlAt_iwl_rx_completion_desc_flags) and
    (CompletionFlagFragmented = IwlValue_IWL_RX_CD_FLAGS_FRAGMENTED),
    'iwl_rx_completion_desc: its size, the rbid and flags offsets, the fragmented flag');
  { A 100-byte packet (length word 96 + status flags in the high bits),
    then what an earlier, longer use of the buffer left: another
    plausible packet header 128 bytes in. }
  FillChar(Buffer, SizeOf(Buffer), 0);
  PutLong(@Buffer[0], 0, 96);
  PutLong(@Buffer[0], 128, 40);
  Check(ReceiveBufferPacket(@Buffer[0], SizeOf(Buffer), Length) and (Length = 96),
    'the first packet of a buffer: its length without the status word');
  PutLong(@Buffer[0], 0, $55550000);
  Check(not ReceiveBufferPacket(@Buffer[0], SizeOf(Buffer), Length), 'FH_RSCSR_FRAME_INVALID: no packet');
  PutLong(@Buffer[0], 0, 2);
  Check(not ReceiveBufferPacket(@Buffer[0], SizeOf(Buffer), Length), 'shorter than a packet header: not taken');
  PutLong(@Buffer[0], 0, 4093);
  Check(not ReceiveBufferPacket(@Buffer[0], SizeOf(Buffer), Length), 'longer than the buffer once aligned: not taken');
  PutLong(@Buffer[0], 0, 4092);
  Check(ReceiveBufferPacket(@Buffer[0], SizeOf(Buffer), Length) and (Length = 4092), 'filling the buffer exactly');
  { Fragmented buffers: a packet in buffers 1 (flag), 2 (flag), 3 (no
    flag, the last); then a whole one. }
  FillChar(Descriptor, SizeOf(Descriptor), 0);
  NextIsFragment := False;
  Descriptor[CompletionFlagsOffset] := 1;
  Check(not TakeCompletedBuffer(@Descriptor[0], NextIsFragment) and NextIsFragment,
    'the first buffer of a spread packet is passed over');
  Check(not TakeCompletedBuffer(@Descriptor[0], NextIsFragment) and NextIsFragment, 'so is the middle one');
  Descriptor[CompletionFlagsOffset] := 0;
  Check(not TakeCompletedBuffer(@Descriptor[0], NextIsFragment) and not NextIsFragment,
    'and the last one (no flag, but it follows a fragment)');
  Check(TakeCompletedBuffer(@Descriptor[0], NextIsFragment), 'the buffer after it is handled');
end;

procedure TestReclaim;
begin
  { A 256-entry queue, read 10, write 20: the SSN 15 frees 5. }
  Check(ReclaimCount(10, 20, 15, 256) = 5, 'reclaim up to the SSN');
  Check(ReclaimCount(10, 20, 10, 256) = 0, 'an SSN at the read pointer frees nothing');
  Check(ReclaimCount(10, 20, 20, 256) = 10, 'up to the write pointer');
  Check(ReclaimCount(10, 20, 21, 256) = -1, 'past the write pointer: out of range, nothing freed');
  { The firmware's SSN is a 16-bit counter (iwl_mvm_get_scd_ssn on the
    AX210 family); the queue's index is it modulo the window. }
  Check(ReclaimCount(10, 20, 15 + 256, 256) = 5, 'the SSN modulo the window');
  { Pointers counting past 65535. }
  Check(ReclaimCount(65530, 4, 2, 256) = 8, 'across the 16-bit wrap');
  Check(ReclaimCount(250, 260, 3, 256) = 9, 'across the window''s end');
  Check(EntryInUse(255, 250, 260, 256) and EntryInUse(3, 250, 260, 256) and not EntryInUse(4, 250, 260, 256) and
    not EntryInUse(249, 250, 260, 256), 'iwl_txq_used across the window''s end');
  Check(QueueSpace(10, 20, 256) = 246, 'iwl_txq_space: the window less those in use');
  Check(QueueSpace(65530, 4, 256) = 246, 'iwl_txq_space across the 16-bit wrap');
end;

procedure TestTransmitResponse;
var
  Payload: array[0..63] of Byte;
  Response: TTransmitResponse;
begin
  FillChar(Payload, SizeOf(Payload), 0);
  Payload[IwlAt_iwl_tx_resp_frame_count] := 1;
  PutWord(@Payload[0], IwlAt_iwl_tx_resp_tx_queue, 5);
  PutWord(@Payload[0], IwlAt_iwl_tx_resp_status, IwlValue_TX_STATUS_SUCCESS);
  PutLong(@Payload[0], IwlAt_iwl_tx_resp_status + 4, $00031234);
  Check(DecodeTransmitResponse(@Payload[0], IwlSize_iwl_tx_resp + 4, Response) and (Response.Queue = 5) and
    (Response.Ssn = $1234), 'TX response: the queue, the 16-bit SSN after the one status');
  Check(not DecodeTransmitResponse(@Payload[0], IwlSize_iwl_tx_resp + 3, Response),
    'TX response: shorter than iwl_mvm_tx_resp_min_len');
  Payload[IwlAt_iwl_tx_resp_frame_count] := 0;
  Check(not DecodeTransmitResponse(@Payload[0], IwlSize_iwl_tx_resp + 4, Response), 'TX response: frame_count 0');
  Payload[IwlAt_iwl_tx_resp_frame_count] := 2;
  Check(not DecodeTransmitResponse(@Payload[0], 64, Response),
    'TX response: frame_count 2 is the firmware''s error with the new TX API');
end;

procedure TestHostRates;
var
  Buffer: array[0..255] of Byte;
  Frame: array[0..63] of Byte;
begin
  Check((TxFlagCommandRate = IwlValue_IWL_TX_FLAGS_CMD_RATE) and (TxFlagEncryptionOff = IwlValue_IWL_TX_FLAGS_ENCRYPT_DIS)
    and (TxFlagHighPriority = IwlValue_IWL_TX_FLAGS_HIGH_PRI), 'IWL_TX_FLAGS_*');
  Check((RateAntennaShift = IwlValue_RATE_MCS_ANT_POS) and (RateModulationOfdm = IwlValue_RATE_MCS_MOD_TYPE_LEGACY_OFDM)
    and (RateCckVersion1 = IwlValue_RATE_MCS_CCK_MSK_V1) and (FirstOfdmRateIndex = IwlValue_IWL_FIRST_OFDM_RATE) and
    (Rate1MbpsIndex = IwlValue_IWL_RATE_1M_INDEX) and (Rate6MbpsIndex = IwlValue_IWL_RATE_6M_INDEX),
    'rate_n_flags fields and the rate indices');
  { iwl_mvm_use_host_rate on a device before Bz. }
  Check(UseHostRate(False, False) and UseHostRate(False, True) and UseHostRate(True, False) and
    not UseHostRate(True, True), 'the host''s rate: all but authorized data');
  { iwl_mvm_mac_ctxt_get_lowest_rate: firmware indices, bit 0 = 1 Mbps. }
  Check(LowestBasicRate($0003 or $0150, True) = 0, '2.4 GHz: the lowest CCK basic rate (1 Mbps)');
  Check(LowestBasicRate($0150, True) = 4, '2.4 GHz without CCK basic rates: the lowest OFDM one (6 Mbps)');
  Check(LowestBasicRate($0140, True) = 6, '2.4 GHz, 12 and 24 Mbps basic: 12 Mbps');
  Check(LowestBasicRate(0, True) = 0, '2.4 GHz without basic rates: 1 Mbps');
  Check(LowestBasicRate($0003 or $0150, False) = 4, '5 GHz: OFDM only');
  Check(LowestBasicRate(0, False) = 4, '5 GHz without basic rates: 6 Mbps');
  { iwl_mvm_v3_rate_to_fw. }
  Check(LegacyRateFlags(0, 0, 3) = IwlValue_RATE_MCS_ANT_A_MSK or IwlValue_RATE_MCS_MOD_TYPE_CCK,
    '1 Mbps on antenna A, version 3: CCK, index 0');
  Check(LegacyRateFlags(4, 1, 3) = IwlValue_RATE_MCS_ANT_B_MSK or IwlValue_RATE_MCS_MOD_TYPE_LEGACY_OFDM,
    '6 Mbps on antenna B, version 3: OFDM, index 0');
  Check(LegacyRateFlags(11, 0, 2) = IwlValue_RATE_MCS_ANT_A_MSK or IwlValue_RATE_MCS_MOD_TYPE_LEGACY_OFDM or 7,
    '54 Mbps, version 2 (legacy as version 3): OFDM, index 7');
  Check(LegacyRateFlags(0, 0, 1) = IwlValue_RATE_MCS_ANT_A_MSK or IwlValue_RATE_MCS_CCK_MSK_V1 or
    IwlValue_IWL_RATE_1M_PLCP, '1 Mbps, version 1: the CCK bit and the PLCP value');
  Check(LegacyRateFlags(4, 1, 1) = IwlValue_RATE_MCS_ANT_B_MSK or IwlValue_IWL_RATE_6M_PLCP,
    '6 Mbps, version 1: the PLCP value');
  Check((LegacyRateFlags(3, 0, 1) and $FF) = IwlValue_IWL_RATE_11M_PLCP, '11 Mbps, version 1');
  Check((LegacyRateFlags(10, 0, 1) and $FF) = IwlValue_IWL_RATE_48M_PLCP, '48 Mbps, version 1');
  { iwl_mvm_next_antenna. }
  Check((NextAntenna(3, 0) = 1) and (NextAntenna(3, 1) = 0), 'two antennas alternate');
  Check((NextAntenna(1, 0) = 0) and (NextAntenna(2, 1) = 1) and (NextAntenna(2, 0) = 1),
    'one valid antenna is kept');
  { A management frame at the host's rate: CMD_RATE | ENCRYPT_DIS and the
    rate. }
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $B0;
  FillChar(Buffer, SizeOf(Buffer), $CC);
  EncodeTransmitCommand(@Buffer[0], @Frame[0], 30, 24, TxFlagCommandRate or TxFlagEncryptionOff,
    LegacyRateFlags(LowestBasicRate($000F, True), NextAntenna(3, 0), 3));
  Check(GetWord(@Buffer[0], IwlAt_iwl_tx_cmd_flags) = IwlValue_IWL_TX_FLAGS_CMD_RATE or
    IwlValue_IWL_TX_FLAGS_ENCRYPT_DIS, 'TX_CMD for an authentication frame: CMD_RATE and ENCRYPT_DIS, no HIGH_PRI');
  Check(GetLong(@Buffer[0], IwlAt_iwl_tx_cmd_rate_n_flags) = IwlValue_RATE_MCS_ANT_B_MSK or
    IwlValue_RATE_MCS_MOD_TYPE_CCK, 'TX_CMD for an authentication frame: 1 Mbps CCK on antenna B (toggled once)');
end;

procedure TestManagementDuplicates;
var
  State: TDuplicateState;
  Frame: array[0..63] of Byte;
  Same: Boolean;
begin
  ResetDuplicateState(State);
  FillChar(Frame, SizeOf(Frame), 0);
  Frame[0] := $10; { association response }
  Frame[4] := $02;
  PutWord(@Frame[0], 22, 77 shl 4);
  Check(not IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same), 'a management frame from the AP');
  Frame[1] := $08;
  Check(IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same), 'its retry is a duplicate (the non-QoS slot)');
  Frame[0] := $08;
  Check(IsDuplicateMpdu(State, @Frame[0], 40, 0, 0, Same),
    'non-QoS data shares that slot (IWL_MAX_TID_COUNT for both)');
end;

procedure TestIntelTransport;
begin
  TestReceiveBuffers;
  TestReclaim;
  TestTransmitResponse;
  TestHostRates;
  TestManagementDuplicates;
end;

end.
