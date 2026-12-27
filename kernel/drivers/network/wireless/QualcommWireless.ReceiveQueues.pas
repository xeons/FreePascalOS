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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/hal_rx.c
  (ath11k_hal_reo_qdesc_size, ath11k_hal_reo_qdesc_setup,
  ath11k_hal_reo_set_desc_hdr), core.h (ath11k_tid_to_ac), dp_rx.c
  (ath11k_peer_rx_tid_setup's first set-up) and dp.c (ath11k_dp_peer_setup),
  licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  A peer's REO queues: the queue descriptor of each TID in DMA memory,
  given to the firmware with WMI_PEER_REORDER_QUEUE_SETUP, and the
  peer's default routing to its REO destination ring.

  A TID set up again goes through the REO command ring
  (ath11k_peer_rx_tid_reo_update), which this unit does not have yet: it
  answers Ath11kReceiveQueueErrorNotSupported. Pure.
}

unit QualcommWireless.ReceiveQueues;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Wmi,
  QualcommWireless.WmiPeerCommands,
  QualcommWireless.Hal,
  QualcommWireless.DataPath,
  QualcommWireless.DataPathTransmit;

const
  Ath11kReceiveQueueErrorNoEntry = -2;
  Ath11kReceiveQueueErrorNoMemory = -12;
  Ath11kReceiveQueueErrorNotSupported = -95;
  { IEEE80211_NUM_TIDS. }
  Ieee80211NumTids = 16;

type
  TAth11kReceiveQueueReport = procedure(Context: Pointer; Text: PChar; Value: Int64);

{ ath11k_tid_to_ac. }
function Ath11kTidToAccessCategory(Tid: LongWord): LongWord;
{ ath11k_hal_reo_qdesc_size. }
function Ath11kHalReoQueueDescriptorSize(BaWindowSize: LongWord; Tid: Byte): LongWord;
{ ath11k_hal_reo_qdesc_setup. }
procedure Ath11kHalReoQueueDescriptorSetup(Descriptor: PByte; Tid: Integer; BaWindowSize, StartSequence: LongWord;
  PnType: LongWord);
{ ath11k_peer_rx_tid_setup for a TID not set up yet. }
function Ath11kPeerReceiveTidSetup(var Transmit: TAth11kDpTransmit; var Wmi: TAth11kWmi; Radio: Integer;
  const Address: array of Byte; VdevId: LongInt; Tid: Byte; BaWindowSize: LongWord; StartSequence: Word;
  PnType: LongWord; Report: TAth11kReceiveQueueReport; Context: Pointer): Integer;
{ ath11k_dp_peer_setup: the default routing to REO ring MacId + 1 and
  the queues of TIDs 0 to IEEE80211_NUM_TIDS (window 1, sequence 0, no
  PN check); the defragmentation context is the receive side's. }
function Ath11kDpPeerSetup(var Transmit: TAth11kDpTransmit; var Wmi: TAth11kWmi; Radio: Integer; MacId: LongWord;
  VdevId: LongInt; const Address: array of Byte; Report: TAth11kReceiveQueueReport; Context: Pointer): Integer;

implementation

uses
  Runtime.Memory;

const
  WmeAcBe = 0;
  WmeAcBk = 1;
  WmeAcVi = 2;
  WmeAcVo = 3;

function Ath11kTidToAccessCategory(Tid: LongWord): LongWord;
begin
  if (Tid = 0) or (Tid = 3) then
    Result := WmeAcBe
  else if (Tid = 1) or (Tid = 2) then
    Result := WmeAcBk
  else if (Tid = 4) or (Tid = 5) then
    Result := WmeAcVi
  else
    Result := WmeAcVo;
end;

function Ath11kHalReoQueueDescriptorSize(BaWindowSize: LongWord; Tid: Byte): LongWord;
var
  ExtensionCount: LongWord;
begin
  if BaWindowSize <= 1 then
  begin
    if Tid <> HalDescReoNonQosTid then
      ExtensionCount := 1
    else
      ExtensionCount := 0;
  end
  else if BaWindowSize <= 105 then
    ExtensionCount := 1
  else if BaWindowSize <= 210 then
    ExtensionCount := 2
  else
    ExtensionCount := 3;
  Result := SizeOf(THalRxReoQueue) + ExtensionCount * SizeOf(THalRxReoQueueExt);
end;

{ ath11k_hal_reo_set_desc_hdr. }
procedure SetDescriptorHeader(var Header: THalDescHeader; Owner, BufferType, Magic: LongWord);
begin
  Header.Info0 := FieldPrepare(HalDescHdrInfo0Owner, Owner) or FieldPrepare(HalDescHdrInfo0BufType, BufferType);
  Header.Info0 := Header.Info0 or FieldPrepare(HalDescHdrInfo0DbgReserved, Magic);
end;

procedure Ath11kHalReoQueueDescriptorSetup(Descriptor: PByte; Tid: Integer; BaWindowSize, StartSequence: LongWord;
  PnType: LongWord);
var
  Queue: PHalRxReoQueue;
  Extension: PHalRxReoQueueExt;
begin
  Queue := PHalRxReoQueue(Descriptor);
  ZeroMemory(Queue, SizeOf(THalRxReoQueue));
  SetDescriptorHeader(Queue^.DescHdr, HalDescReoOwned, HalDescReoQueueDesc, ReoQueueDescMagicDebugPattern0);
  Queue^.RxQueueNum := FieldPrepare(HalRxReoQueueRxQueueNumber, LongWord(Tid));
  Queue^.Info0 := FieldPrepare(HalRxReoQueueInfo0Vld, 1) or FieldPrepare(HalRxReoQueueInfo0AssocLnkDescCounter, 1) or
    FieldPrepare(HalRxReoQueueInfo0Ac, Ath11kTidToAccessCategory(LongWord(Tid)));
  if BaWindowSize < 1 then
    BaWindowSize := 1;
  if (BaWindowSize = 1) and (Tid <> HalDescReoNonQosTid) then
    Inc(BaWindowSize);
  if BaWindowSize = 1 then
    Queue^.Info0 := Queue^.Info0 or FieldPrepare(HalRxReoQueueInfo0Retry, 1);
  Queue^.Info0 := Queue^.Info0 or FieldPrepare(HalRxReoQueueInfo0BaWindowSize, BaWindowSize - 1);
  if PnType = HalPnTypeWpa then
    Queue^.Info0 := Queue^.Info0 or FieldPrepare(HalRxReoQueueInfo0PnCheck, 1) or
      FieldPrepare(HalRxReoQueueInfo0PnSize, HalRxReoQueuePnSize48);
  { TODO in Linux: the ignore-A-MPDU flag by the window. }
  Queue^.Info0 := Queue^.Info0 or FieldPrepare(HalRxReoQueueInfo0IgnoreAmpduFlg, 1);
  Queue^.Info1 := Queue^.Info1 or FieldPrepare(HalRxReoQueueInfo1Svld, 0);
  if StartSequence <= $FFF then
    Queue^.Info1 := FieldPrepare(HalRxReoQueueInfo1Ssn, StartSequence);
  if Tid = HalDescReoNonQosTid then
    Exit;
  { The extension descriptors of the largest window, for every QoS TID. }
  Extension := PHalRxReoQueueExt(Descriptor + SizeOf(THalRxReoQueue));
  ZeroMemory(Extension, SizeOf(THalRxReoQueueExt));
  SetDescriptorHeader(Extension^.DescHdr, HalDescReoOwned, HalDescReoQueueExtDesc, ReoQueueDescMagicDebugPattern1);
  Inc(Extension);
  ZeroMemory(Extension, SizeOf(THalRxReoQueueExt));
  SetDescriptorHeader(Extension^.DescHdr, HalDescReoOwned, HalDescReoQueueExtDesc, ReoQueueDescMagicDebugPattern2);
  Inc(Extension);
  ZeroMemory(Extension, SizeOf(THalRxReoQueueExt));
  SetDescriptorHeader(Extension^.DescHdr, HalDescReoOwned, HalDescReoQueueExtDesc, ReoQueueDescMagicDebugPattern3);
end;

function Ath11kPeerReceiveTidSetup(var Transmit: TAth11kDpTransmit; var Wmi: TAth11kWmi; Radio: Integer;
  const Address: array of Byte; VdevId: LongInt; Tid: Byte; BaWindowSize: LongWord; StartSequence: Word;
  PnType: LongWord; Report: TAth11kReceiveQueueReport; Context: Pointer): Integer;
var
  Peer: PAth11kPeer;
  Queue: ^TAth11kReceiveTid;
  DescriptorSize: LongWord;
  Dp: PAth11kDataPath;
  Offset: PtrUInt;
begin
  Peer := Ath11kPeerFind(Transmit, VdevId, Address);
  if Peer = nil then
  begin
    if Assigned(Report) then
      Report(Context, 'failed to find the peer to set up rx tid ', Tid);
    Exit(Ath11kReceiveQueueErrorNoEntry);
  end;
  Queue := @Peer^.Tids[Tid];
  if Queue^.Active then
  begin
    { ath11k_peer_rx_tid_reo_update: the REO command ring. }
    if Assigned(Report) then
      Report(Context, 'rx tid update through the REO command ring is not written yet, tid ', Tid);
    Exit(Ath11kReceiveQueueErrorNotSupported);
  end;
  Queue^.Tid := Tid;
  Queue^.BaWindowSize := BaWindowSize;
  if Tid = HalDescReoNonQosTid then
    DescriptorSize := Ath11kHalReoQueueDescriptorSize(BaWindowSize, Tid)
  else
    DescriptorSize := Ath11kHalReoQueueDescriptorSize(DpBaWinSzMax, Tid);
  Dp := Transmit.Dp;
  Queue^.UnalignedSize := DescriptorSize + HalLinkDescAlign - 1;
  Queue^.Unaligned := Dp^.Platform.AllocateDma(Dp^.Platform.Context, Queue^.UnalignedSize, Queue^.UnalignedBus);
  if Queue^.Unaligned = nil then
    Exit(Ath11kReceiveQueueErrorNoMemory);
  Offset := (HalLinkDescAlign - (PtrUInt(Queue^.Unaligned) and (HalLinkDescAlign - 1))) and (HalLinkDescAlign - 1);
  Queue^.Descriptor := Queue^.Unaligned + Offset;
  Queue^.Bus := Queue^.UnalignedBus + Offset;
  Ath11kHalReoQueueDescriptorSetup(Queue^.Descriptor, Tid, BaWindowSize, StartSequence, PnType);
  Queue^.Size := DescriptorSize;
  Queue^.Active := True;
  Result := Ath11kWmiPeerReorderQueueSetup(Wmi, Radio, VdevId, Address, Queue^.Bus, Tid, 1, BaWindowSize);
  if Result <> 0 then
  begin
    if Assigned(Report) then
      Report(Context, 'failed to setup rx reorder queue for peer, tid ', Tid);
    Dp^.Platform.FreeDma(Dp^.Platform.Context, Queue^.Unaligned, Queue^.UnalignedSize, Queue^.UnalignedBus);
    Queue^.Unaligned := nil;
    Queue^.Active := False;
  end;
end;

function Ath11kDpPeerSetup(var Transmit: TAth11kDpTransmit; var Wmi: TAth11kWmi; Radio: Integer; MacId: LongWord;
  VdevId: LongInt; const Address: array of Byte; Report: TAth11kReceiveQueueReport; Context: Pointer): Integer;
var
  Tid: Integer;
  Peer: PAth11kPeer;
begin
  { The REO destination ring's number starts from 1, the MAC id from 0. }
  Result := Ath11kWmiPeerSetParam(Wmi, Radio, Address, LongWord(VdevId), WmiPeerSetDefaultRouting,
    DpRxHashEnable or ((MacId + 1) shl 1));
  if Result <> 0 then
  begin
    if Assigned(Report) then
      Report(Context, 'failed to set default routing, error ', Result);
    Exit;
  end;
  for Tid := 0 to Ieee80211NumTids do
  begin
    Result := Ath11kPeerReceiveTidSetup(Transmit, Wmi, Radio, Address, VdevId, Tid, 1, 0, HalPnTypeNone, Report,
      Context);
    if Result <> 0 then
    begin
      if Assigned(Report) then
        Report(Context, 'failed to setup rxd tid queue for tid ', Tid);
      { peer_clean: the TIDs set up so far deleted. }
      Peer := Ath11kPeerFind(Transmit, VdevId, Address);
      if Peer <> nil then
        Ath11kPeerFreeTids(Transmit, Peer^);
      Exit;
    end;
  end;
  Result := 0;
end;

end.
