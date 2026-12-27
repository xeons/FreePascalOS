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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/dp_tx.c
  (ath11k_dp_tx, its completion handler, ath11k_dp_tx_htt_h2t_ppdu_stats_req),
  hal_tx.c (ath11k_hal_tx_cmd_desc_setup), dp.c (ath11k_dp_vdev_tx_attach,
  ath11k_dp_update_vdev_search, the shadow pointer timers), dp_rx.c
  (ath11k_dp_htt_htc_t2h_msg_handler's peer messages) and peer.c (the peer
  list, ath11k_peer_map_event, ath11k_peer_unmap_event), licensed
  BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  ath11k's transmit data path at run time and the HTT messages about
  peers.

  A data frame is copied into one of the ring's DMA buffers (an skb by
  reference in Linux; the wireless layer's frame is only valid during the
  call), its QoS control dropped for native Wi-Fi as
  ath11k_dp_tx_encap_nwifi does, and a TCL data command written after the
  ring entry's TLV header. The buffer's slot is the descriptor's MSDU id
  (txbuf_idr's id, the lowest free from 0). The completion ring gives the
  slots back: a firmware release through the HTT completion's status, a
  TQM release with ath11k_dp_tx_status_parse's fields.

  Ath11kDpTransmit may be called at dispatch level: it takes the
  platform's lock around the slots, the ring and the shadow timer, and
  neither logs nor waits. The rest runs on the driver's thread.

  The peer list is ab->peers: the firmware's HTT peer map messages add
  peers (the station's own one when its vdev is created, the access
  point's after WMI_PEER_CREATE), unmap messages remove them.

  Layouts and numbers are QualcommWireless.HalDefinitions'. Pure.
}

unit QualcommWireless.DataPathTransmit;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HardwareTables,
  QualcommWireless.HalDefinitions,
  QualcommWireless.Hal,
  QualcommWireless.DataPath;

const
  Ath11kDpTransmitErrorNoSpace = -28;
  Ath11kDpTransmitErrorNotSupported = -95;
  Ath11kDpTransmitErrorInvalid = -22;
  Ath11kDpTransmitErrorNoMemory = -12;
  Ath11kDpTransmitErrorShutDown = -108;
  { The buffers each TCL ring has (txbuf_idr's ids up to DP_TX_IDR_SIZE
    in Linux; a frame from the wireless layer is copied, so the pool is
    what is in flight at once). }
  Ath11kDpTransmitBuffers = 256;
  { A buffer: the largest frame the wireless layer hands over (an
    802.11 header, LLC and a 2304-byte MSDU). }
  Ath11kDpTransmitBufferSize = 2560;
  { The completions read off the ring in one pass (tx_status's kfifo
    holds DP_TX_COMP_RING_SIZE in Linux; what does not fit stays in the
    ring for the next pass). }
  Ath11kDpCompletionBatch = 128;
  { Peers in the list (TARGET_NUM_PEERS_PDEV_DUAL_STA's station and its
    access point with room to spare). }
  Ath11kMaximumPeers = 32;
  { mac80211's IEEE80211_QOS_CTL_LEN and the frame's fields ath11k
    reads. }
  Ieee80211QosControlLength = 2;
  Ieee80211QosControlTidMask = $0F;

type
  { struct dp_rx_tid: a TID's REO queue descriptor. }
  TAth11kReceiveTid = record
    Active: Boolean;
    Tid: Byte;
    BaWindowSize: LongWord;
    { The allocation and the descriptor in it (HAL_LINK_DESC_ALIGN). }
    Unaligned: PByte;
    UnalignedBus: QWord;
    UnalignedSize: LongWord;
    Descriptor: PByte;
    Bus: QWord;
    Size: LongWord;
  end;

  { struct ath11k_peer, with what the station uses of it. }
  TAth11kPeer = record
    Used: Boolean;
    VdevId: LongInt;
    PeerId: LongWord;
    AstHash: LongWord;
    HardwarePeerId: LongWord;
    Address: array[0..5] of Byte;
    PdevIndex: LongInt;
    { peer->sta: a station of mac80211's (the access point's peer). }
    HasStation: Boolean;
    { hal_encrypt_type of the pairwise and the group key
      (HAL_ENCRYPT_TYPE_OPEN without one). }
    SecurityType: LongWord;
    SecurityTypeGroup: LongWord;
    UnicastKeyIndex: LongWord;
    MulticastKeyIndex: LongWord;
    { The keys installed, by index (peer->keys[]). }
    KeyInstalled: array[0..3] of Boolean;
    KeyPairwise: array[0..3] of Boolean;
    KeyCipher: array[0..3] of LongWord;
    { The REO queues of the TIDs 0 to IEEE80211_NUM_TIDS (rx_tid[]). }
    Tids: array[0..16] of TAth11kReceiveTid;
  end;
  PAth11kPeer = ^TAth11kPeer;

  { What a vdev's frames are sent with (ath11k_vif's tcl_metadata,
    hal_addr_search_flags, search_type, ast_hash, ast_idx and the
    radio's lmac_id and pdev_idx). }
  TAth11kDpVdev = record
    VdevId: LongInt;
    TclMetadata: LongWord;
    AddressSearchFlags: LongWord;
    SearchType: LongWord;
    AstHash: LongWord;
    AstIndex: LongWord;
    LmacId: LongWord;
    PdevIndex: LongWord;
  end;
  PAth11kDpVdev = ^TAth11kDpVdev;

  { struct hal_tx_info. }
  TAth11kTransmitInfo = record
    MetadataFlags: Word;
    RingId: Byte;
    DescriptorId: LongWord;
    DescriptorType: LongWord;
    EncapsulationType: LongWord;
    BusAddress: QWord;
    DataLength: LongWord;
    PacketOffset: LongWord;
    EncryptionType: LongWord;
    Flags0: LongWord;
    Flags1: LongWord;
    AddressSearchFlags: Word;
    BssAstHash: Word;
    BssAstIndex: Word;
    Tid: Byte;
    SearchType: Byte;
    LmacId: Byte;
    DscpTidTableIndex: Byte;
    EnableMesh: Boolean;
    ReturnBufferManager: Byte;
  end;

  { struct hal_tx_status. }
  TAth11kTransmitStatus = record
    ReleaseSource: LongWord;
    Status: LongWord;
    AckRssi: ShortInt;
    Flags: LongWord;
    PpduId: LongWord;
    TryCount: Byte;
    Tid: Byte;
    PeerId: Word;
    RateStats: LongWord;
  end;

  { A frame the wireless layer is told about when it is done: acked or
    not (IEEE80211_TX_STAT_ACK), its ack's RSSI. }
  TAth11kDpTransmitDone = procedure(Context: Pointer; Acked: Boolean; AckRssi: LongInt);
  TAth11kDpReport = procedure(Context: Pointer; Text: PChar; Value: Int64);

  TAth11kDpTransmitPlatform = record
    Context: Pointer;
    { The lock around the slots and the TCL ring (spin_lock_bh's tx_idr
      and srng locks): the level before. }
    Lock: function(Context: Pointer): LongWord;
    Unlock: procedure(Context: Pointer; Previous: LongWord);
    Milliseconds: function(Context: Pointer): QWord;
    { Room again after Ath11kDpTransmit had none (nil: not told). }
    RoomAgain: procedure(Context: Pointer);
    TransmitDone: TAth11kDpTransmitDone;
    { A warning of the driver's thread (ath11k_warn). }
    Report: TAth11kDpReport;
    { A peer was mapped or unmapped (peer_mapping_wq). }
    PeersChanged: procedure(Context: Pointer);
  end;

  { struct ath11k_hp_update_timer, its deadline polled by the driver's
    thread. }
  TAth11kHeadPointerTimer = record
    Initialized: Boolean;
    Started: Boolean;
    TransmitCount: LongWord;
    TimerTransmitCount: LongWord;
    Interval: LongWord;
    RingId: LongWord;
    Deadline: QWord;
  end;

  TAth11kDpTransmitSlot = record
    Data: PByte;
    Bus: QWord;
    Length: LongWord;
    InUse: Boolean;
  end;

  TAth11kDpTransmitCounters = record
    Sent: QWord;
    Completed: QWord;
    Acked: QWord;
    { soc_stats.tx_err's misc_fail and desc_na. }
    MiscellaneousFailures: QWord;
    DescriptorsUnavailable: array[0..DpTclNumRingMax - 1] of QWord;
    TooLong: QWord;
    NotData: QWord;
    UnknownCompletions: QWord;
    HttCompletions: QWord;
  end;

  TAth11kDpTransmit = record
    Platform: TAth11kDpTransmitPlatform;
    Dp: PAth11kDataPath;
    Parameters: PAth11kHardwareParameters;
    { ATH11K_FLAG_CRASH_FLUSH. }
    CrashFlush: Boolean;
    Slots: array[0..DpTclNumRingMax - 1, 0..Ath11kDpTransmitBuffers - 1] of TAth11kDpTransmitSlot;
    SlotMemory: PByte;
    SlotMemoryBus: QWord;
    SlotMemorySize: PtrUInt;
    Timers: array[0..DpTclNumRingMax - 1] of TAth11kHeadPointerTimer;
    { ar->dp.num_tx_pending. }
    Pending: LongInt;
    { A frame found no room since the last completion. }
    WantRoom: Boolean;
    Completions: array[0..Ath11kDpCompletionBatch - 1] of THalWbmReleaseRing;
    Peers: array[0..Ath11kMaximumPeers - 1] of TAth11kPeer;
    Counters: TAth11kDpTransmitCounters;
  end;
  PAth11kDpTransmit = ^TAth11kDpTransmit;

{ ath11k_hal_tx_cmd_desc_setup: Command is the TCL entry past its TLV
  header. }
procedure Ath11kHalTransmitCommandSetup(Command: PHalTclDataCmd; const Info: TAth11kTransmitInfo);
{ ath11k_dp_tx_get_encrypt_type for a cipher suite type (00-0F-AC:n). }
function Ath11kDpEncryptType(CipherSuite: LongWord): LongWord;
{ ath11k_dp_vdev_tx_attach and ath11k_dp_update_vdev_search for a
  station's vdev. }
procedure Ath11kDpVdevTransmitAttach(var Vdev: TAth11kDpVdev; VdevId: LongInt; PdevId, LmacId, PdevIndex: LongWord;
  HttPeerMapV2: Boolean);

{ The slots' DMA buffers and the shadow timers (ath11k_dp_shadow_init_timer
  of each TCL ring, ATH11K_SHADOW_DP_TIMER_INTERVAL). }
function Ath11kDpTransmitInitialize(var Transmit: TAth11kDpTransmit; const Platform: TAth11kDpTransmitPlatform;
  Dp: PAth11kDataPath): Integer;
procedure Ath11kDpTransmitFree(var Transmit: TAth11kDpTransmit);
{ ath11k_dp_tx for a native Wi-Fi data frame: 0, or the error (no room
  is Ath11kDpTransmitErrorNoSpace; RoomAgain follows). Selector is
  get_ring_selector's (the processor's number); QueueMapping is
  skb_get_queue_mapping's access category. Dispatch level. }
function Ath11kDpTransmit(var Transmit: TAth11kDpTransmit; const Vdev: TAth11kDpVdev; Frame: PByte;
  Length: LongWord; Selector, QueueMapping: LongWord): Integer;
{ ath11k_dp_tx_status_parse. }
procedure Ath11kDpTransmitStatusParse(const Descriptor: THalWbmReleaseRing; var Status: TAth11kTransmitStatus);
{ ath11k_dp_tx_completion_handler of TCL ring RingId. }
procedure Ath11kDpTransmitCompletion(var Transmit: TAth11kDpTransmit; RingId: Integer);
{ The shadow timers' handler when their time is up (Now in
  milliseconds); the earliest deadline still armed, 0 if none. }
function Ath11kDpShadowTimers(var Transmit: TAth11kDpTransmit; Now: QWord): QWord;
{ The slots still in flight dropped (ath11k_dp_tx_pending_cleanup). }
procedure Ath11kDpTransmitFlush(var Transmit: TAth11kDpTransmit);

{ ath11k_dp_tx_htt_h2t_ppdu_stats_req for the pdev at PdevIndex. }
function Ath11kDpPpduStatsRequest(var Dp: TAth11kDataPath; PdevIndex: LongWord; Mask: LongWord): Integer;

{ The peer messages of ath11k_dp_htt_htc_t2h_msg_handler; False when
  MessageType is not one of them. }
function Ath11kDpHttPeerMessage(var Transmit: TAth11kDpTransmit; MessageType: LongWord; Data: PByte;
  Length: LongWord): Boolean;
{ ath11k_peer_find, ath11k_peer_find_by_addr, ath11k_peer_find_by_id. }
function Ath11kPeerFind(var Transmit: TAth11kDpTransmit; VdevId: LongInt; const Address: array of Byte): PAth11kPeer;
function Ath11kPeerFindByAddress(var Transmit: TAth11kDpTransmit; const Address: array of Byte): PAth11kPeer;
function Ath11kPeerFindById(var Transmit: TAth11kDpTransmit; PeerId: LongWord): PAth11kPeer;
{ The REO queues of Peer freed (ath11k_dp_rx_tid_mem_free per TID). }
procedure Ath11kPeerFreeTids(var Transmit: TAth11kDpTransmit; var Peer: TAth11kPeer);
{ ath11k_dp_get_mac_addr. }
procedure Ath11kDpMacAddress(Low32, High16: LongWord; out Address: array of Byte);

implementation

uses
  Runtime.Memory;

const
  FrameControlTypeMask = $0C;
  FrameControlTypeData = $08;
  FrameControlSubtypeQos = $80;
  FrameControlToFromDs = $03;

function Ath11kDpEncryptType(CipherSuite: LongWord): LongWord;
begin
  case CipherSuite of
    1: Result := HalEncryptTypeWep40;
    5: Result := HalEncryptTypeWep104;
    2: Result := HalEncryptTypeTkipMic;
    4: Result := HalEncryptTypeCcmp128;
    10: Result := HalEncryptTypeCcmp256;
    8: Result := HalEncryptTypeGcmp128;
    9: Result := HalEncryptTypeAesGcmp256;
  else
    Result := HalEncryptTypeOpen;
  end;
end;

procedure Ath11kHalTransmitCommandSetup(Command: PHalTclDataCmd; const Info: TAth11kTransmitInfo);
begin
  Command^.BufAddrInfo.Info0 := FieldPrepare(BufferAddrInfo0Addr, Info.BusAddress and $FFFFFFFF);
  Command^.BufAddrInfo.Info1 := FieldPrepare(BufferAddrInfo1Addr, Info.BusAddress shr HalAddrMsbRegShift);
  Command^.BufAddrInfo.Info1 := Command^.BufAddrInfo.Info1 or
    FieldPrepare(BufferAddrInfo1RetBufMgr, Info.ReturnBufferManager) or
    FieldPrepare(BufferAddrInfo1SwCookie, Info.DescriptorId);
  Command^.Info0 := FieldPrepare(HalTclDataCmdInfo0DescType, Info.DescriptorType) or
    FieldPrepare(HalTclDataCmdInfo0EncapType, Info.EncapsulationType) or
    FieldPrepare(HalTclDataCmdInfo0EncryptType, Info.EncryptionType) or
    FieldPrepare(HalTclDataCmdInfo0SearchType, Info.SearchType) or
    FieldPrepare(HalTclDataCmdInfo0AddrEn, Info.AddressSearchFlags) or
    FieldPrepare(HalTclDataCmdInfo0CmdNum, Info.MetadataFlags);
  Command^.Info1 := Info.Flags0 or FieldPrepare(HalTclDataCmdInfo1DataLen, Info.DataLength) or
    FieldPrepare(HalTclDataCmdInfo1PktOffset, Info.PacketOffset);
  Command^.Info2 := Info.Flags1 or FieldPrepare(HalTclDataCmdInfo2Tid, Info.Tid) or
    FieldPrepare(HalTclDataCmdInfo2LmacId, Info.LmacId);
  Command^.Info3 := FieldPrepare(HalTclDataCmdInfo3DscpTidTableIdx, Info.DscpTidTableIndex) or
    FieldPrepare(HalTclDataCmdInfo3SearchIndex, Info.BssAstIndex) or
    FieldPrepare(HalTclDataCmdInfo3CacheSetNum, Info.BssAstHash);
  Command^.Info4 := 0;
  { ti->enable_mesh (tx_mesh_enable) is for mesh vdevs only. }
end;

procedure Ath11kDpVdevTransmitAttach(var Vdev: TAth11kDpVdev; VdevId: LongInt; PdevId, LmacId, PdevIndex: LongWord;
  HttPeerMapV2: Boolean);
begin
  Vdev.VdevId := VdevId;
  Vdev.TclMetadata := Vdev.TclMetadata or FieldPrepare(HttTclMetaDataType, 1) or
    FieldPrepare(HttTclMetaDataVdevId, LongWord(VdevId)) or FieldPrepare(HttTclMetaDataPdevId, PdevId);
  { HTT extension valid bit 0 by default. }
  Vdev.TclMetadata := Vdev.TclMetadata and not LongWord(HttTclMetaDataValidHtt);
  { ath11k_dp_update_vdev_search for WMI_VDEV_TYPE_STA. }
  if HttPeerMapV2 then
  begin
    Vdev.AddressSearchFlags := HalTxAddrxEn;
    Vdev.SearchType := HalTxAddrSearchIndex;
  end
  else
  begin
    Vdev.AddressSearchFlags := HalTxAddryEn;
    Vdev.SearchType := HalTxAddrSearchDefault;
  end;
  Vdev.LmacId := LmacId;
  Vdev.PdevIndex := PdevIndex;
end;

function Ath11kDpTransmitInitialize(var Transmit: TAth11kDpTransmit; const Platform: TAth11kDpTransmitPlatform;
  Dp: PAth11kDataPath): Integer;
var
  Ring, Slot, Index: Integer;
  Rings: Integer;
begin
  ZeroMemory(@Transmit, SizeOf(Transmit));
  Transmit.Platform := Platform;
  Transmit.Dp := Dp;
  Transmit.Parameters := Dp^.Parameters;
  for Index := 0 to Ath11kMaximumPeers - 1 do
    Transmit.Peers[Index].VdevId := -1;
  Rings := Dp^.HalParameters^.TransmitRingCount;
  Transmit.SlotMemorySize := PtrUInt(Rings) * Ath11kDpTransmitBuffers * Ath11kDpTransmitBufferSize;
  Transmit.SlotMemory := Dp^.Platform.AllocateDma(Dp^.Platform.Context, Transmit.SlotMemorySize,
    Transmit.SlotMemoryBus);
  if Transmit.SlotMemory = nil then
    Exit(Ath11kDpTransmitErrorNoMemory);
  Index := 0;
  for Ring := 0 to Rings - 1 do
  begin
    for Slot := 0 to Ath11kDpTransmitBuffers - 1 do
    begin
      Transmit.Slots[Ring, Slot].Data := Transmit.SlotMemory + PtrUInt(Index) * Ath11kDpTransmitBufferSize;
      Transmit.Slots[Ring, Slot].Bus := Transmit.SlotMemoryBus + QWord(Index) * Ath11kDpTransmitBufferSize;
      Inc(Index);
    end;
    { ath11k_dp_alloc: the shadow timer of each TCL data ring. }
    if Transmit.Parameters^.SupportsShadowRegisters then
    begin
      Transmit.Timers[Ring].Initialized := True;
      Transmit.Timers[Ring].Interval := Ath11kShadowDpTimerInterval;
      Transmit.Timers[Ring].RingId := Dp^.Transmit[Ring].DataRing.RingId;
    end;
  end;
  Result := 0;
end;

procedure Ath11kDpTransmitFree(var Transmit: TAth11kDpTransmit);
begin
  if Transmit.SlotMemory <> nil then
    Transmit.Dp^.Platform.FreeDma(Transmit.Dp^.Platform.Context, Transmit.SlotMemory, Transmit.SlotMemorySize,
      Transmit.SlotMemoryBus);
  Transmit.SlotMemory := nil;
end;

{ idr_alloc(&tx_ring->txbuf_idr, skb, 0, ...): the lowest free id. }
function SlotAllocate(var Transmit: TAth11kDpTransmit; Ring: Integer): Integer;
var
  Slot: Integer;
begin
  for Slot := 0 to Ath11kDpTransmitBuffers - 1 do
    if not Transmit.Slots[Ring, Slot].InUse then
    begin
      Transmit.Slots[Ring, Slot].InUse := True;
      Exit(Slot);
    end;
  Result := -1;
end;

{ ath11k_dp_shadow_start_timer, the ring's lock held. }
procedure ShadowStartTimer(var Transmit: TAth11kDpTransmit; var Timer: TAth11kHeadPointerTimer);
begin
  if not Transmit.Parameters^.SupportsShadowRegisters then
    Exit;
  Inc(Timer.TransmitCount);
  if Timer.Started then
    Exit;
  Timer.Started := True;
  Timer.TimerTransmitCount := Timer.TransmitCount;
  Timer.Deadline := Transmit.Platform.Milliseconds(Transmit.Platform.Context) + Timer.Interval;
end;

{ ath11k_dp_tx_get_tid for a native Wi-Fi frame. }
function FrameTid(Frame: PByte; HeaderLength: LongWord): LongWord;
begin
  if ((Frame[0] and FrameControlTypeMask) <> FrameControlTypeData) or
    ((Frame[0] and FrameControlSubtypeQos) = 0) then
    Result := HalDescReoNonQosTid
  else
    Result := Frame[HeaderLength] and Ieee80211QosControlTidMask;
end;

function Ath11kDpTransmit(var Transmit: TAth11kDpTransmit; const Vdev: TAth11kDpVdev; Frame: PByte;
  Length: LongWord; Selector, QueueMapping: LongWord): Integer;
var
  Dp: PAth11kDataPath;
  Info: TAth11kTransmitInfo;
  RingCount, RingMap: LongWord;
  PoolId, HeaderLength, QosOffset, Copied: LongWord;
  Slot, Ring: Integer;
  Previous: LongWord;
  TclRing: PAth11kSrng;
  Entry: PLongWord;
  Data: PByte;
  RingRetry: Boolean;
begin
  Dp := Transmit.Dp;
  if Transmit.CrashFlush then
    Exit(Ath11kDpTransmitErrorShutDown);
  if (Length < 24) or ((Frame[0] and FrameControlTypeMask) <> FrameControlTypeData) then
  begin
    Inc(Transmit.Counters.NotData);
    Exit(Ath11kDpTransmitErrorNotSupported);
  end;
  if Length > Ath11kDpTransmitBufferSize then
  begin
    Inc(Transmit.Counters.TooLong);
    Exit(Ath11kDpTransmitErrorInvalid);
  end;
  HeaderLength := 24;
  if (Frame[1] and FrameControlToFromDs) = FrameControlToFromDs then
    HeaderLength := 30;
  if ((Frame[0] and FrameControlSubtypeQos) <> 0) and (Length < HeaderLength + Ieee80211QosControlLength) then
  begin
    Inc(Transmit.Counters.MiscellaneousFailures);
    Exit(Ath11kDpTransmitErrorInvalid);
  end;
  RingCount := Dp^.HalParameters^.TransmitRingCount;
  PoolId := QueueMapping and (Ath11kHwMaxQueues - 1);
  RingMap := 0;
  Previous := Transmit.Platform.Lock(Transmit.Platform.Context);
  repeat
    RingRetry := False;
    ZeroMemory(@Info, SizeOf(Info));
    Info.RingId := Byte(Selector mod RingCount);
    Info.ReturnBufferManager := Byte(Dp^.TclToWbm[Info.RingId].ReturnBufferManager);
    RingMap := RingMap or (LongWord(1) shl Info.RingId);
    Ring := Info.RingId;
    Slot := SlotAllocate(Transmit, Ring);
    if Slot < 0 then
    begin
      if (RingMap = (LongWord(1) shl RingCount) - 1) or not Transmit.Parameters^.TclRingRetry then
      begin
        Inc(Transmit.Counters.MiscellaneousFailures);
        Transmit.WantRoom := True;
        Transmit.Platform.Unlock(Transmit.Platform.Context, Previous);
        Exit(Ath11kDpTransmitErrorNoSpace);
      end;
      Inc(Selector);
      RingRetry := True;
      Continue;
    end;
    Info.DescriptorId := FieldPrepare(DpTxDescIdMacId, Vdev.PdevIndex) or FieldPrepare(DpTxDescIdMsduId,
      LongWord(Slot)) or FieldPrepare(DpTxDescIdPoolId, PoolId);
    Info.EncapsulationType := HalTclEncapTypeNativeWifi;
    Info.MetadataFlags := Word(Vdev.TclMetadata);
    Info.AddressSearchFlags := Word(Vdev.AddressSearchFlags);
    Info.SearchType := Byte(Vdev.SearchType);
    Info.DescriptorType := HalTclDescTypeBuffer;
    Info.PacketOffset := 0;
    Info.LmacId := Byte(Vdev.LmacId);
    Info.BssAstHash := Word(Vdev.AstHash);
    Info.BssAstIndex := Word(Vdev.AstIndex);
    Info.DscpTidTableIndex := 0;
    { The wireless layer's frames are whole (no CHECKSUM_PARTIAL): no
      checksum offload flags. }
    Info.Flags1 := Info.Flags1 or FieldPrepare(HalTclDataCmdInfo2TidOverwrite, 1);
    Info.Tid := Byte(FrameTid(Frame, HeaderLength));
    { ath11k_dp_tx_encap_nwifi: the QoS control dropped, the subtype's
      QoS bit cleared. }
    Data := Transmit.Slots[Ring, Slot].Data;
    if (Frame[0] and FrameControlSubtypeQos) <> 0 then
    begin
      QosOffset := HeaderLength;
      MoveMemory(Data, Frame, QosOffset);
      Copied := Length - QosOffset - Ieee80211QosControlLength;
      MoveMemory(@Data[QosOffset], @Frame[QosOffset + Ieee80211QosControlLength], Copied);
      Copied := Copied + QosOffset;
      Data[0] := Data[0] and not FrameControlSubtypeQos;
    end
    else
    begin
      MoveMemory(Data, Frame, Length);
      Copied := Length;
    end;
    Transmit.Slots[Ring, Slot].Length := Copied;
    Info.BusAddress := Transmit.Slots[Ring, Slot].Bus;
    Info.DataLength := Copied;
    TclRing := @Dp^.Hal^.Srngs[Dp^.Transmit[Ring].DataRing.RingId];
    Ath11kHalAccessBegin(Dp^.Hal^, TclRing^);
    Entry := Ath11kHalSourceNextEntry(TclRing^);
    if Entry = nil then
    begin
      Ath11kHalAccessEnd(Dp^.Hal^, TclRing^);
      Inc(Transmit.Counters.DescriptorsUnavailable[Ring]);
      Transmit.Slots[Ring, Slot].InUse := False;
      if (RingMap <> (LongWord(1) shl RingCount) - 1) and Transmit.Parameters^.TclRingRetry and (RingCount > 1) then
      begin
        Inc(Selector);
        RingRetry := True;
        Continue;
      end;
      Transmit.WantRoom := True;
      Transmit.Platform.Unlock(Transmit.Platform.Context, Previous);
      Exit(Ath11kDpTransmitErrorNoMemory);
    end;
    Ath11kHalTransmitCommandSetup(PHalTclDataCmd(PByte(Entry) + SizeOf(THalTlvHdr)), Info);
    Ath11kHalAccessEnd(Dp^.Hal^, TclRing^);
    ShadowStartTimer(Transmit, Transmit.Timers[Ring]);
  until not RingRetry;
  Inc(Transmit.Pending);
  Inc(Transmit.Counters.Sent);
  Transmit.Platform.Unlock(Transmit.Platform.Context, Previous);
  Result := 0;
end;

function Ath11kDpShadowTimers(var Transmit: TAth11kDpTransmit; Now: QWord): QWord;
var
  Ring: Integer;
  Previous: LongWord;
  Srng: PAth11kSrng;
begin
  Result := 0;
  if not Transmit.Parameters^.SupportsShadowRegisters then
    Exit;
  Previous := Transmit.Platform.Lock(Transmit.Platform.Context);
  for Ring := 0 to DpTclNumRingMax - 1 do
  begin
    if not Transmit.Timers[Ring].Initialized or not Transmit.Timers[Ring].Started then
      Continue;
    if Now >= Transmit.Timers[Ring].Deadline then
    begin
      { ath11k_dp_shadow_timer_handler: the head pointer written only
        when nothing went out during the interval. }
      if Transmit.Timers[Ring].TimerTransmitCount <> Transmit.Timers[Ring].TransmitCount then
      begin
        Transmit.Timers[Ring].TimerTransmitCount := Transmit.Timers[Ring].TransmitCount;
        Transmit.Timers[Ring].Deadline := Now + Transmit.Timers[Ring].Interval;
      end
      else
      begin
        Transmit.Timers[Ring].Started := False;
        Srng := @Transmit.Dp^.Hal^.Srngs[Transmit.Timers[Ring].RingId];
        Ath11kHalShadowUpdate(Transmit.Dp^.Hal^, Srng^);
        Continue;
      end;
    end;
    if (Result = 0) or (Transmit.Timers[Ring].Deadline < Result) then
      Result := Transmit.Timers[Ring].Deadline;
  end;
  Transmit.Platform.Unlock(Transmit.Platform.Context, Previous);
end;

procedure Ath11kDpTransmitStatusParse(const Descriptor: THalWbmReleaseRing; var Status: TAth11kTransmitStatus);
begin
  Status.ReleaseSource := FieldGet(HalWbmReleaseInfo0RelSrcModule, Descriptor.Info0);
  if (Status.ReleaseSource <> HalWbmRelSrcModuleFw) and (Status.ReleaseSource <> HalWbmRelSrcModuleTqm) then
    Exit;
  if Status.ReleaseSource = HalWbmRelSrcModuleFw then
    Exit;
  Status.Status := FieldGet(HalWbmReleaseInfo0TqmReleaseReason, Descriptor.Info0);
  Status.PpduId := FieldGet(HalWbmReleaseInfo1TqmStatusNumber, Descriptor.Info1);
  Status.TryCount := FieldGet(HalWbmReleaseInfo1TransmitCount, Descriptor.Info1);
  Status.AckRssi := ShortInt(FieldGet(HalWbmReleaseInfo2AckFrameRssi, Descriptor.Info2));
  if (Descriptor.Info2 and HalWbmReleaseInfo2FirstMsdu) <> 0 then
    Status.Flags := Status.Flags or HalTxStatusFlagsFirstMsdu;
  Status.PeerId := FieldGet(HalWbmReleaseInfo3PeerId, Descriptor.Info3);
  Status.Tid := FieldGet(HalWbmReleaseInfo3Tid, Descriptor.Info3);
  if (Descriptor.RateStats.Info0 and HalTxRateStatsInfo0Valid) <> 0 then
    Status.RateStats := Descriptor.RateStats.Info0
  else
    Status.RateStats := 0;
end;

{ idr_remove: the slot given back; False if it was not in use. }
function SlotRelease(var Transmit: TAth11kDpTransmit; Ring: Integer; MsduId: LongWord): Boolean;
var
  Previous: LongWord;
begin
  Result := False;
  if MsduId >= Ath11kDpTransmitBuffers then
    Exit;
  Previous := Transmit.Platform.Lock(Transmit.Platform.Context);
  if Transmit.Slots[Ring, MsduId].InUse then
  begin
    Transmit.Slots[Ring, MsduId].InUse := False;
    if Transmit.Pending > 0 then
      Dec(Transmit.Pending);
    Result := True;
  end;
  Transmit.Platform.Unlock(Transmit.Platform.Context, Previous);
end;

procedure Report(var Transmit: TAth11kDpTransmit; Text: PChar; Value: Int64);
begin
  if Assigned(Transmit.Platform.Report) then
    Transmit.Platform.Report(Transmit.Platform.Context, Text, Value);
end;

procedure Done(var Transmit: TAth11kDpTransmit; Acked: Boolean; AckRssi: LongInt);
begin
  Inc(Transmit.Counters.Completed);
  if Acked then
    Inc(Transmit.Counters.Acked);
  if Assigned(Transmit.Platform.TransmitDone) then
    Transmit.Platform.TransmitDone(Transmit.Platform.Context, Acked, AckRssi);
end;

{ ath11k_dp_tx_process_htt_tx_complete and ath11k_dp_tx_htt_tx_complete_buf
  (the frame's status for mac80211: acked, the ack's RSSI). }
procedure HttTransmitComplete(var Transmit: TAth11kDpTransmit; const Descriptor: THalWbmReleaseRing; Ring: Integer;
  MsduId: LongWord);
var
  StatusWords: PLongWord;
  WbmStatus: LongWord;
  Acked: Boolean;
  AckRssi: ShortInt;
begin
  Inc(Transmit.Counters.HttCompletions);
  StatusWords := PLongWord(PByte(@Descriptor) + HttTxWbmCompStatusOffset);
  WbmStatus := FieldGet(HttTxWbmCompInfo0Status, StatusWords[0]);
  case WbmStatus of
    HalWbmRelHttTxCompStatusOk, HalWbmRelHttTxCompStatusDrop, HalWbmRelHttTxCompStatusTtl:
      begin
        Acked := WbmStatus = HalWbmRelHttTxCompStatusOk;
        AckRssi := ShortInt(FieldGet(HttTxWbmCompInfo1AckRssi, StatusWords[1]));
        if not SlotRelease(Transmit, Ring, MsduId) then
        begin
          Inc(Transmit.Counters.UnknownCompletions);
          Report(Transmit, 'htt tx completion for unknown msdu_id ', MsduId);
          Exit;
        end;
        Done(Transmit, Acked, AckRssi);
      end;
    HalWbmRelHttTxCompStatusReinj, HalWbmRelHttTxCompStatusInspect:
      { ath11k_dp_tx_free_txbuf. }
      if not SlotRelease(Transmit, Ring, MsduId) then
      begin
        Inc(Transmit.Counters.UnknownCompletions);
        Report(Transmit, 'tx completion for unknown msdu_id ', MsduId);
      end;
    HalWbmRelHttTxCompStatusMecNotify:
      { WDS offload only. };
  else
    Report(Transmit, 'Unknown htt tx status ', WbmStatus);
  end;
end;

procedure Ath11kDpTransmitCompletion(var Transmit: TAth11kDpTransmit; RingId: Integer);
var
  Dp: PAth11kDataPath;
  StatusRing: PAth11kSrng;
  Descriptor: PLongWord;
  Count, Index: Integer;
  Status: TAth11kTransmitStatus;
  DescriptorId, MsduId: LongWord;
  Acked: Boolean;
  Previous: LongWord;
  WasWaiting: Boolean;
begin
  Dp := Transmit.Dp;
  { The status zeroed once for the whole pass, as Linux declares it. }
  ZeroMemory(@Status, SizeOf(Status));
  StatusRing := @Dp^.Hal^.Srngs[Dp^.Transmit[RingId].CompletionRing.RingId];
  repeat
    Count := 0;
    Ath11kHalAccessBegin(Dp^.Hal^, StatusRing^);
    while Count < Ath11kDpCompletionBatch do
    begin
      Descriptor := Ath11kHalDestinationNextEntry(StatusRing^);
      if Descriptor = nil then
        Break;
      MoveMemory(@Transmit.Completions[Count], Descriptor, SizeOf(THalWbmReleaseRing));
      Inc(Count);
    end;
    Ath11kHalAccessEnd(Dp^.Hal^, StatusRing^);
    for Index := 0 to Count - 1 do
    begin
      Ath11kDpTransmitStatusParse(Transmit.Completions[Index], Status);
      DescriptorId := FieldGet(BufferAddrInfo1SwCookie, Transmit.Completions[Index].BufAddrInfo.Info1);
      MsduId := FieldGet(DpTxDescIdMsduId, DescriptorId);
      if Status.ReleaseSource = HalWbmRelSrcModuleFw then
      begin
        HttTransmitComplete(Transmit, Transmit.Completions[Index], RingId, MsduId);
        Continue;
      end;
      if not SlotRelease(Transmit, RingId, MsduId) then
      begin
        Inc(Transmit.Counters.UnknownCompletions);
        Report(Transmit, 'tx completion for unknown msdu_id ', MsduId);
        Continue;
      end;
      { ath11k_dp_tx_complete_msdu: a TQM release only. }
      if Status.ReleaseSource <> HalWbmRelSrcModuleTqm then
        Continue;
      Acked := Status.Status = HalWbmTqmRelReasonFrameAcked;
      Done(Transmit, Acked, Status.AckRssi);
    end;
  until Count < Ath11kDpCompletionBatch;
  Previous := Transmit.Platform.Lock(Transmit.Platform.Context);
  WasWaiting := Transmit.WantRoom;
  Transmit.WantRoom := False;
  Transmit.Platform.Unlock(Transmit.Platform.Context, Previous);
  if WasWaiting and Assigned(Transmit.Platform.RoomAgain) then
    Transmit.Platform.RoomAgain(Transmit.Platform.Context);
end;

procedure Ath11kDpTransmitFlush(var Transmit: TAth11kDpTransmit);
var
  Ring, Slot: Integer;
  Previous: LongWord;
begin
  Previous := Transmit.Platform.Lock(Transmit.Platform.Context);
  for Ring := 0 to DpTclNumRingMax - 1 do
    for Slot := 0 to Ath11kDpTransmitBuffers - 1 do
      Transmit.Slots[Ring, Slot].InUse := False;
  Transmit.Pending := 0;
  Transmit.Platform.Unlock(Transmit.Platform.Context, Previous);
end;

function Ath11kDpPpduStatsRequest(var Dp: TAth11kDataPath; PdevIndex: LongWord; Mask: LongWord): Integer;
var
  Command: THttPpduStatsCfgCmd;
  Index: Integer;
  PdevMask: LongWord;
begin
  Result := 0;
  for Index := 0 to Integer(Dp.Parameters^.RxdmaPerPdev) - 1 do
  begin
    ZeroMemory(@Command, SizeOf(Command));
    Command.Msg := FieldPrepare(HttPpduStatsCfgMsgType, HttH2tMsgTypePpduStatsCfg);
    PdevMask := Byte(LongWord(1) shl (PdevIndex + LongWord(Index)));
    Command.Msg := Command.Msg or FieldPrepare(HttPpduStatsCfgPdevId, PdevMask);
    Command.Msg := Command.Msg or FieldPrepare(HttPpduStatsCfgTlvTypeBitmask, Mask);
    Result := Dp.Platform.HttSend(Dp.Platform.Context, @Command, SizeOf(Command));
    if Result <> 0 then
      Exit;
  end;
end;

procedure Ath11kDpMacAddress(Low32, High16: LongWord; out Address: array of Byte);
begin
  Address[0] := Byte(Low32);
  Address[1] := Byte(Low32 shr 8);
  Address[2] := Byte(Low32 shr 16);
  Address[3] := Byte(Low32 shr 24);
  Address[4] := Byte(High16);
  Address[5] := Byte(High16 shr 8);
end;

function SameAddress(const A: array of Byte; const B: array of Byte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to 5 do
    if A[Index] <> B[Index] then
      Exit(False);
  Result := True;
end;

function Ath11kPeerFind(var Transmit: TAth11kDpTransmit; VdevId: LongInt; const Address: array of Byte): PAth11kPeer;
var
  Index: Integer;
begin
  for Index := 0 to Ath11kMaximumPeers - 1 do
    if Transmit.Peers[Index].Used and (Transmit.Peers[Index].VdevId = VdevId) and
      SameAddress(Transmit.Peers[Index].Address, Address) then
      Exit(@Transmit.Peers[Index]);
  Result := nil;
end;

function Ath11kPeerFindByAddress(var Transmit: TAth11kDpTransmit; const Address: array of Byte): PAth11kPeer;
var
  Index: Integer;
begin
  for Index := 0 to Ath11kMaximumPeers - 1 do
    if Transmit.Peers[Index].Used and SameAddress(Transmit.Peers[Index].Address, Address) then
      Exit(@Transmit.Peers[Index]);
  Result := nil;
end;

function Ath11kPeerFindById(var Transmit: TAth11kDpTransmit; PeerId: LongWord): PAth11kPeer;
var
  Index: Integer;
begin
  for Index := 0 to Ath11kMaximumPeers - 1 do
    if Transmit.Peers[Index].Used and (Transmit.Peers[Index].PeerId = PeerId) then
      Exit(@Transmit.Peers[Index]);
  Result := nil;
end;

procedure PeerMapEvent(var Transmit: TAth11kDpTransmit; VdevId, PeerId: LongWord; const Address: array of Byte;
  AstHash, HardwarePeerId: LongWord);
var
  Peer: PAth11kPeer;
  Index: Integer;
begin
  Peer := Ath11kPeerFind(Transmit, VdevId, Address);
  if Peer <> nil then
    Exit;
  for Index := 0 to Ath11kMaximumPeers - 1 do
    if not Transmit.Peers[Index].Used then
    begin
      Peer := @Transmit.Peers[Index];
      ZeroMemory(Peer, SizeOf(TAth11kPeer));
      Peer^.Used := True;
      Peer^.VdevId := VdevId;
      Peer^.PeerId := PeerId;
      Peer^.AstHash := AstHash;
      Peer^.HardwarePeerId := HardwarePeerId;
      MoveMemory(@Peer^.Address[0], @Address[0], 6);
      Peer^.PdevIndex := -1;
      Peer^.SecurityType := HalEncryptTypeOpen;
      Peer^.SecurityTypeGroup := HalEncryptTypeOpen;
      if Assigned(Transmit.Platform.PeersChanged) then
        Transmit.Platform.PeersChanged(Transmit.Platform.Context);
      Exit;
    end;
  { kzalloc's failure. }
  Report(Transmit, 'peer map: no room in the peer list for peer id ', PeerId);
end;

{ ath11k_dp_rx_tid_mem_free of every TID still set up: once the peer is
  gone the firmware no longer reaches its REO queues. }
procedure Ath11kPeerFreeTids(var Transmit: TAth11kDpTransmit; var Peer: TAth11kPeer);
var
  Tid: Integer;
begin
  for Tid := 0 to High(Peer.Tids) do
    if Peer.Tids[Tid].Active then
    begin
      Transmit.Dp^.Platform.FreeDma(Transmit.Dp^.Platform.Context, Peer.Tids[Tid].Unaligned,
        Peer.Tids[Tid].UnalignedSize, Peer.Tids[Tid].UnalignedBus);
      Peer.Tids[Tid].Unaligned := nil;
      Peer.Tids[Tid].Active := False;
    end;
end;

procedure PeerUnmapEvent(var Transmit: TAth11kDpTransmit; PeerId: LongWord);
var
  Peer: PAth11kPeer;
begin
  Peer := Ath11kPeerFindById(Transmit, PeerId);
  if Peer = nil then
  begin
    Report(Transmit, 'peer-unmap-event: unknown peer id ', PeerId);
    Exit;
  end;
  Ath11kPeerFreeTids(Transmit, Peer^);
  ZeroMemory(Peer, SizeOf(TAth11kPeer));
  Peer^.VdevId := -1;
  if Assigned(Transmit.Platform.PeersChanged) then
    Transmit.Platform.PeersChanged(Transmit.Platform.Context);
end;

function Ath11kDpHttPeerMessage(var Transmit: TAth11kDpTransmit; MessageType: LongWord; Data: PByte;
  Length: LongWord): Boolean;
var
  Map: PHttT2hPeerMapEvent;
  Unmap: PHttT2hPeerUnmapEvent;
  Address: array[0..5] of Byte;
  VdevId, PeerId: LongWord;
begin
  Result := True;
  case MessageType of
    HttT2hMsgTypePeerMap, HttT2hMsgTypePeerMap2:
      begin
        if Length < SizeOf(THttT2hPeerMapEvent) then
        begin
          Report(Transmit, 'htt peer map message too short: ', Length);
          Exit;
        end;
        Map := PHttT2hPeerMapEvent(Data);
        VdevId := FieldGet(HttT2hPeerMapInfoVdevId, Map^.Info);
        PeerId := FieldGet(HttT2hPeerMapInfoPeerId, Map^.Info);
        Ath11kDpMacAddress(Map^.MacAddrL32, FieldGet(HttT2hPeerMapInfo1MacAddrH16, Map^.Info1), Address);
        if MessageType = HttT2hMsgTypePeerMap then
          PeerMapEvent(Transmit, VdevId, PeerId, Address, 0, 0)
        else
          PeerMapEvent(Transmit, VdevId, PeerId, Address, FieldGet(HttT2hPeerMapInfo2AstHashVal, Map^.Info2),
            FieldGet(HttT2hPeerMapInfo1HwPeerId, Map^.Info1));
      end;
    HttT2hMsgTypePeerUnmap, HttT2hMsgTypePeerUnmap2:
      begin
        if Length < SizeOf(THttT2hPeerUnmapEvent) then
        begin
          Report(Transmit, 'htt peer unmap message too short: ', Length);
          Exit;
        end;
        Unmap := PHttT2hPeerUnmapEvent(Data);
        PeerUnmapEvent(Transmit, FieldGet(HttT2hPeerUnmapInfoPeerId, Unmap^.Info));
      end;
  else
    Result := False;
  end;
end;

end.
