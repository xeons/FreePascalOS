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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  HTT's receive side (htt_rx.c): the ring of 2048 buffer addresses the
  firmware fills from (ath10k_htt_rx_ring_fill_n, kept half empty, 100
  buffers a refill with the 50 ms and 5 ms retries), taking MSDUs back
  in ring order for RX_IND (ath10k_htt_rx_amsdu_pop) or by address for
  the in-order indication (pop_paddr32_list), and the frames made of
  the MSDUs for the 802.11 layer (ath10k_htt_rx_h_mpdu and its
  undecap).
}
unit AtherosWireless.HttReceive;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

{ ath10k_htt_rx_alloc: False when memory is short. }
function AllocateHttReceive(Device: PAtherosDevice): Boolean;
{ The ring empty again, every buffer the pool's (before a firmware
  start). }
procedure ResetHttReceive(Device: PAtherosDevice);
{ ath10k_htt_rx_ring_refill: 0 or -ENOMEM. }
function RefillHttRing(Device: PAtherosDevice): Integer;
{ ath10k_htt_rx_handle_amsdu: one MPDU of an RX_IND from the ring. }
function HandleAmsdu(Device: PAtherosDevice): Integer;
{ ath10k_htt_rx_in_ord_ind (the message from its type byte). }
procedure HandleInOrder(Device: PAtherosDevice; Data: PByte; Length: Integer);
{ ath10k_htt_rx_msdu_buff_replenish. }
procedure Replenish(Device: PAtherosDevice);
{ The refill retry timer's routine. }
procedure HttRefillRoutine(Context: Pointer);

implementation

uses
  AtherosWireless.Bytes,
  Runtime.Atomic,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Timers,
  Memory.KernelHeap,
  Io.Dma,
  Wireless.Adapters,
  Wireless.Devices,
  AtherosWireless.ReceiveDescriptors,
  AtherosWireless.HttMessages,
  AtherosWireless.StationEvents,
  AtherosWireless.FirmwareFile;

const
  ErrorNoMemory = -12;
  ErrorIo = -5;
  ErrorNotFound = -2;
  ChunkBytes = HttBuffersPerChunk * HttBufferBytes;
  MaximumAmsduBuffers = 64;
  { ath10k_htt_rx_msdu_size: what the first buffer holds after its
    descriptor. }
  FirstBufferPayload = HttBufferBytes - ReceiveDescriptorBytes;
  NoBuffer = $FFFF;
  { sizeof(struct htt_rx_offload_msdu). }
  OffloadHeaderBytes = 7;
  FrameProtectedHigh = $40;

type
  TBufferList = record
    Count: Integer;
    Buffers: array[0..MaximumAmsduBuffers - 1] of Word;
    Lengths: array[0..MaximumAmsduBuffers - 1] of Word;
    { Buffers that carry a descriptor (not a chained one's rest). }
    HasDescriptor: array[0..MaximumAmsduBuffers - 1] of Boolean;
  end;

function BufferAddress(Device: PAtherosDevice; Buffer: Integer): PByte; inline;
begin
  Result := Device^.HttChunks[Buffer div HttBuffersPerChunk].Address + (Buffer mod HttBuffersPerChunk) *
    HttBufferBytes;
end;

function BufferBusAddress(Device: PAtherosDevice; Buffer: Integer): LongWord; inline;
begin
  Result := LongWord(Device^.HttChunks[Buffer div HttBuffersPerChunk].DeviceAddress) +
    LongWord(Buffer mod HttBuffersPerChunk) * HttBufferBytes;
end;

{ ath10k_htt_rx_find_skb_paddr. }
function BufferOfBusAddress(Device: PAtherosDevice; Address: LongWord): Integer;
var
  Chunk: Integer;
  Base, Offset: LongWord;
begin
  for Chunk := 0 to HttPoolChunks - 1 do
  begin
    Base := LongWord(Device^.HttChunks[Chunk].DeviceAddress);
    if (Address >= Base) and (Address < Base + ChunkBytes) then
    begin
      Offset := Address - Base;
      if (Offset mod HttBufferBytes) <> 0 then
        Exit(-1);
      Exit(Chunk * HttBuffersPerChunk + Integer(Offset div HttBufferBytes));
    end;
  end;
  Result := -1;
end;

function AllocateHttReceive(Device: PAtherosDevice): Boolean;
var
  Chunk: Integer;
begin
  Result := False;
  if not AllocateDmaBuffer(Device^.Dma, HttRingSize * 4, DmaShared, Device^.RingMemory) then
    Exit;
  if not AllocateDmaBuffer(Device^.Dma, 64, DmaShared, Device^.AllocationIndexMemory) then
    Exit;
  for Chunk := 0 to HttPoolChunks - 1 do
    if not AllocateDmaBuffer(Device^.Dma, ChunkBytes, DmaShared, Device^.HttChunks[Chunk]) then
      Exit;
  if Device^.RxFrame = nil then
    Device^.RxFrame := AllocateKernelMemory(MaximumReceivedFrame);
  if Device^.RxChain = nil then
    Device^.RxChain := AllocateKernelMemory(MaximumReceivedFrame);
  if (Device^.RxFrame = nil) or (Device^.RxChain = nil) then
    Exit;
  ResetHttReceive(Device);
  Result := True;
end;

procedure ResetHttReceive(Device: PAtherosDevice);
var
  Index: Integer;
begin
  FillChar(Device^.RingMemory.Address^, HttRingSize * 4, 0);
  FillChar(Device^.AllocationIndexMemory.Address^, 4, 0);
  for Index := 0 to HttRingSize - 1 do
    Device^.RingBuffers[Index] := NoBuffer;
  for Index := 0 to HttPoolBuffers - 1 do
  begin
    Device^.BufferPosted[Index] := False;
    Device^.FreeBuffers[Index] := HttPoolBuffers - 1 - Index;
  end;
  Device^.FreeBufferCount := HttPoolBuffers;
  Device^.FillCount := 0;
  Device^.ReadIndex := 0;
  Device^.RxConfused := False;
end;

procedure ReturnBuffer(Device: PAtherosDevice; Buffer: Integer);
begin
  Device^.BufferPosted[Buffer] := False;
  Device^.FreeBuffers[Device^.FreeBufferCount] := Buffer;
  Inc(Device^.FreeBufferCount);
end;

{ __ath10k_htt_rx_ring_fill_n, the receive lock held. }
function FillRing(Device: PAtherosDevice; Count: Integer): Integer;
var
  Index: LongWord;
  Buffer: Integer;
  Ring: PLongWord;
begin
  Result := 0;
  Ring := PLongWord(Device^.RingMemory.Address);
  Index := PLongWord(Device^.AllocationIndexMemory.Address)^;
  if Index >= HttRingSize then
  begin
    Index := Index and HttRingMask;
    Count := 0;
    Result := ErrorNoMemory;
  end;
  while Count > 0 do
  begin
    if Device^.FreeBufferCount = 0 then
    begin
      Result := ErrorNoMemory;
      Break;
    end;
    Dec(Device^.FreeBufferCount);
    Buffer := Device^.FreeBuffers[Device^.FreeBufferCount];
    { The attention word cleared before the buffer is posted. }
    PLongWord(BufferAddress(Device, Buffer) + AttentionOffset)^ := 0;
    Device^.BufferPosted[Buffer] := True;
    Device^.RingBuffers[Index] := Buffer;
    Ring[Index] := BufferBusAddress(Device, Buffer);
    Inc(Device^.FillCount);
    Dec(Count);
    Index := (Index + 1) and HttRingMask;
  end;
  { The buffers before the index (mb()). }
  FullMemoryBarrier;
  PLongWord(Device^.AllocationIndexMemory.Address)^ := Index;
end;

function RefillHttRing(Device: PAtherosDevice): Integer;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.RxLock);
  Result := FillRing(Device, HttRingFillLevel - Device^.FillCount);
  ReleaseSpinLock(Device^.RxLock, PreviousLevel);
end;

{ ath10k_htt_rx_msdu_buff_replenish. }
procedure Replenish(Device: PAtherosDevice);
var
  Deficit, Count, Outcome: Integer;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.RxLock);
  Deficit := HttRingFillLevel - Device^.FillCount;
  Count := Deficit;
  if Count > HttMaximumRefill then
    Count := HttMaximumRefill;
  Dec(Deficit, Count);
  Outcome := FillRing(Device, Count);
  ReleaseSpinLock(Device^.RxLock, PreviousLevel);
  if Outcome = ErrorNoMemory then
    SetTimer(Device^.RefillTimer, HttRefillRetryMilliseconds, Device^.RefillCall)
  else if Deficit > 0 then
    SetTimer(Device^.RefillTimer, HttRefillReschedMilliseconds, Device^.RefillCall);
end;

procedure HttRefillRoutine(Context: Pointer);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  if Device^.Running then
    Replenish(Device);
end;

{ ath10k_htt_rx_netbuf_pop, the receive lock held. }
function PopRing(Device: PAtherosDevice): Integer;
var
  Index: LongWord;
begin
  if Device^.FillCount = 0 then
    Exit(-1);
  Index := Device^.ReadIndex;
  Result := Device^.RingBuffers[Index];
  Device^.RingBuffers[Index] := NoBuffer;
  PLongWord(Device^.RingMemory.Address)[Index] := 0;
  Device^.ReadIndex := (Index + 1) and HttRingMask;
  Dec(Device^.FillCount);
  if (Result = NoBuffer) or not Device^.BufferPosted[Result] then
    Result := -1;
end;

procedure ReturnList(Device: PAtherosDevice; var List: TBufferList);
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.RxLock);
  for Index := 0 to List.Count - 1 do
    ReturnBuffer(Device, List.Buffers[Index]);
  ReleaseSpinLock(Device^.RxLock, PreviousLevel);
  List.Count := 0;
end;

function AddToList(var List: TBufferList; Buffer: Integer; Length: LongWord; Descriptor: Boolean): Boolean;
begin
  if List.Count >= MaximumAmsduBuffers then
    Exit(False);
  List.Buffers[List.Count] := Buffer;
  List.Lengths[List.Count] := Length;
  List.HasDescriptor[List.Count] := Descriptor;
  Inc(List.Count);
  Result := True;
end;

{ ath10k_htt_rx_amsdu_pop: 0, 1 (chained buffers) or a negated error. }
function PopAmsdu(Device: PAtherosDevice; var List: TBufferList): Integer;
var
  Buffer: Integer;
  Descriptor: PByte;
  Attention, Chained: LongWord;
  Remaining, Taken: LongInt;
  LastMsdu: Boolean;
begin
  Result := 0;
  List.Count := 0;
  repeat
    Buffer := PopRing(Device);
    if Buffer < 0 then
      Exit(ErrorNotFound);
    Descriptor := BufferAddress(Device, Buffer);
    Attention := DescriptorAttention(Descriptor);
    if (Attention and AttentionMsduDone) = 0 then
    begin
      AddToList(List, Buffer, 0, True);
      Exit(ErrorIo);
    end;
    Remaining := DescriptorMsduLength(Descriptor);
    if (Attention and (AttentionMpduLengthError or AttentionMsduLengthError)) <> 0 then
      Remaining := 0;
    Chained := DescriptorChainedBuffers(Descriptor);
    Taken := Remaining;
    if Taken > FirstBufferPayload then
      Taken := FirstBufferPayload;
    if not AddToList(List, Buffer, Taken, True) then
      Exit(ErrorIo);
    Dec(Remaining, Taken);
    { Chained buffers carry no descriptor. }
    while Chained > 0 do
    begin
      Dec(Chained);
      Buffer := PopRing(Device);
      if Buffer < 0 then
        Exit(ErrorNotFound);
      Taken := Remaining;
      if Taken > HttBufferBytes then
        Taken := HttBufferBytes;
      if Taken < 0 then
        Taken := 0;
      if not AddToList(List, Buffer, Taken, False) then
        Exit(ErrorIo);
      Dec(Remaining, Taken);
      Result := 1;
    end;
    LastMsdu := (DescriptorMsduEnd(Descriptor) and MsduEndLastMsdu) <> 0;
  until LastMsdu;
end;

function ReceiveFrequency(Device: PAtherosDevice): LongWord;
begin
  { ath10k_htt_rx_h_channel: the scan's channel, else the vdev's. }
  Result := 0;
  if (Device^.ScanState in [ScanRunning, ScanAborting]) and (Device^.ScanFrequency <> 0) then
    Result := Device^.ScanFrequency
  else if Device^.VdevStarted then
    Result := Device^.Frequency;
end;

{ ath10k_htt_rx_h_ppdu, _filter, _mpdu and _enqueue for the MSDUs of one
  A-MSDU (List; every buffer has a descriptor). Chained: List's one MSDU
  unchained into Device^.RxChain, ChainedLength bytes. }
procedure DeliverAmsdu(Device: PAtherosDevice; const List: TBufferList; KeepCryptoHeader: Boolean;
  Chained: Boolean = False; ChainedLength: LongWord = 0);
var
  Mpdu: TAtherosMpdu;
  First, Last, Descriptor: PByte;
  Info: TWirelessReceiveInfo;
  Index: Integer;
  OutputLength, PayloadLength: LongWord;
  Payload: PByte;
begin
  if List.Count = 0 then
    Exit;
  First := BufferAddress(Device, List.Buffers[0]);
  Last := BufferAddress(Device, List.Buffers[List.Count - 1]);
  { The signal comes with the first MPDU of a PPDU (ppdu_start). }
  if (DescriptorAttention(First) and AttentionFirstMpdu) <> 0 then
    Device^.LastSignal := DescriptorSignal(First);
  FillChar(Info, SizeOf(Info), 0);
  Info.Frequency := ReceiveFrequency(Device);
  Info.SignalDbm := Device^.LastSignal;
  if Info.Frequency = 0 then
  begin
    Inc(Device^.RxDropped, List.Count);
    Exit;
  end;
  if not ValidAmsdu(First) then
  begin
    Inc(Device^.RxDropped, List.Count);
    Exit;
  end;
  DescribeMpdu(First, Last, KeepCryptoHeader,
    HasFeature(Device^.Firmware, FeatureNoNativeWifiFourAddressPadding), Mpdu);
  { RX_FLAG_FAILED_FCS_CRC frames and management frames (WMI brings
    those; HTT's are for monitors only) do not reach mac80211's station. }
  if Mpdu.FcsError or Mpdu.Management then
  begin
    Inc(Device^.RxDropped, List.Count);
    Exit;
  end;
  for Index := 0 to List.Count - 1 do
  begin
    Descriptor := BufferAddress(Device, List.Buffers[Index]);
    Payload := Descriptor + PayloadOffset;
    PayloadLength := List.Lengths[Index];
    if Chained then
    begin
      Payload := Device^.RxChain;
      PayloadLength := ChainedLength;
    end;
    if not BuildReceivedFrame(Mpdu, Descriptor, Payload, PayloadLength, Device^.RxFrame, OutputLength) then
    begin
      Inc(Device^.RxDropped);
      Continue;
    end;
    Info.Flags := 0;
    Info.MicBytes := 0;
    if Mpdu.Decrypted then
    begin
      Info.Flags := ReceiveDecrypted;
      if KeepCryptoHeader then
        { MIC and ICV stripped, the IV kept: the layer checks its PN. }
        Info.Flags := Info.Flags or ReceiveSecurityHeaderPresent
      else
        { The in-order firmware reorders and checks the PN itself. }
        Info.Flags := Info.Flags or ReceiveReplayChecked;
      if Index > 0 then
        Info.Flags := Info.Flags or ReceiveAllowSamePacketNumber;
    end
    else if Mpdu.EncryptType <> EncryptNone then
      Info.Flags := ReceiveDecryptFailed;
    if Mpdu.TkipMicError then
      Info.Flags := Info.Flags or ReceiveDecryptFailed;
    Inc(Device^.RxFrames);
    if Device^.Wireless <> nil then
      WirelessFrameReceived(Device^.Wireless, Device^.RxFrame, OutputLength, Info);
  end;
end;

{ ath10k_htt_rx_h_unchain and ath10k_unchain_msdu: only one raw MSDU
  with all its ring2_more_count buffers is put back together (in
  Device^.RxChain); other chains are dropped as Linux drops them. }
procedure DeliverChained(Device: PAtherosDevice; const List: TBufferList);
var
  First: PByte;
  Index: Integer;
  Total: LongWord;
  Source: PByte;
begin
  First := BufferAddress(Device, List.Buffers[0]);
  if (DescriptorDecapFormat(First) <> DecapRaw) or
    (List.Count <> 1 + Integer(DescriptorChainedBuffers(First))) then
  begin
    Inc(Device^.RxDropped, List.Count);
    Exit;
  end;
  Total := 0;
  for Index := 0 to List.Count - 1 do
  begin
    if Total + List.Lengths[Index] > MaximumReceivedFrame then
    begin
      { pskb_expand_head's failure: the whole chain goes. }
      Inc(Device^.RxDropped, List.Count);
      Exit;
    end;
    Source := BufferAddress(Device, List.Buffers[Index]);
    if Index = 0 then
      Source := Source + PayloadOffset;
    Move(Source^, Device^.RxChain[Total], List.Lengths[Index]);
    Inc(Total, List.Lengths[Index]);
  end;
  Inc(Device^.RxUnchained, List.Count - 1);
  DeliverAmsdu(Device, List, True, True, Total);
end;

{ ath10k_htt_rx_handle_amsdu. }
function HandleAmsdu(Device: PAtherosDevice): Integer;
var
  List: TBufferList;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.RxLock);
  if Device^.RxConfused then
  begin
    ReleaseSpinLock(Device^.RxLock, PreviousLevel);
    Exit(ErrorIo);
  end;
  Result := PopAmsdu(Device, List);
  ReleaseSpinLock(Device^.RxLock, PreviousLevel);
  if Result < 0 then
  begin
    Device^.RxConfused := True;
    ReturnList(Device, List);
    ReportNumber(Device, 'rx ring became corrupted: ', Result);
    QueueAtherosWork(Device, WorkRecovery);
    Exit;
  end;
  if Result = 0 then
    DeliverAmsdu(Device, List, True)
  else
    DeliverChained(Device, List);
  ReturnList(Device, List);
  Result := 0;
end;

{ ath10k_htt_rx_h_rx_offload for one buffer: struct htt_rx_offload_msdu
  (le16 msdu_len, le16 peer_id, vdev_id, tid, fw_desc) before a native
  Wi-Fi frame the firmware decrypted (ath10k_htt_rx_h_rx_offload_prot
  clears its Protected bit), no signal (RX_FLAG_NO_SIGNAL_VAL). }
procedure DeliverOffloaded(Device: PAtherosDevice; Buffer: PByte);
var
  Length: LongWord;
  Info: TWirelessReceiveInfo;
begin
  Length := ReadLe16(Buffer);
  if Length > HttBufferBytes - OffloadHeaderBytes then
  begin
    Report(Device, 'dropping frame: offloaded rx msdu is too long!');
    Inc(Device^.RxDropped);
    Exit;
  end;
  FillChar(Info, SizeOf(Info), 0);
  Info.Frequency := ReceiveFrequency(Device);
  Info.SignalDbm := Device^.LastSignal;
  if (Info.Frequency = 0) or (Length < 24) then
  begin
    Inc(Device^.RxDropped);
    Exit;
  end;
  Move(Buffer[OffloadHeaderBytes], Device^.RxFrame^, Length);
  if (Device^.RxFrame[1] and FrameProtectedHigh) <> 0 then
  begin
    Device^.RxFrame[1] := Device^.RxFrame[1] and not FrameProtectedHigh;
    { RX_FLAG_DECRYPTED, _IV_STRIPPED, _MMIC_STRIPPED. }
    Info.Flags := ReceiveDecrypted or ReceiveReplayChecked;
  end;
  Inc(Device^.RxFrames);
  if Device^.Wireless <> nil then
    WirelessFrameReceived(Device^.Wireless, Device^.RxFrame, Length, Info);
end;

{ ath10k_htt_rx_in_ord_ind with pop_paddr32_list and extract_amsdu. }
procedure HandleInOrder(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  PeerId: Word;
  VdevId: Byte;
  Count, Index, Buffer: Integer;
  Offload, Fragment, Failed: Boolean;
  Descriptors, Descriptor: PByte;
  Address: LongWord;
  MsduLength: Word;
  All, Amsdu: TBufferList;
  PreviousLevel: TPriorityLevel;
begin
  if Device^.RxConfused then
    Exit;
  if not ParseInOrderIndication(Data, Length, PeerId, VdevId, Count, Offload, Fragment, Descriptors) then
    Exit;
  All.Count := 0;
  Failed := False;
  PreviousLevel := AcquireSpinLock(Device^.RxLock);
  for Index := 0 to Count - 1 do
  begin
    Address := ReadLe32(Descriptors + Index * HttInOrderDescriptorBytes);
    MsduLength := ReadLe16(Descriptors + Index * HttInOrderDescriptorBytes + 4);
    Buffer := BufferOfBusAddress(Device, Address);
    if (Buffer < 0) or not Device^.BufferPosted[Buffer] then
    begin
      Failed := True;
      Break;
    end;
    Dec(Device^.FillCount);
    Device^.BufferPosted[Buffer] := False;
    if not AddToList(All, Buffer, MsduLength, True) then
    begin
      ReturnBuffer(Device, Buffer);
      Failed := True;
      Break;
    end;
    if not Offload and ((DescriptorAttention(BufferAddress(Device, Buffer)) and AttentionMsduDone) = 0) then
    begin
      Failed := True;
      Break;
    end;
  end;
  ReleaseSpinLock(Device^.RxLock, PreviousLevel);
  if Failed then
  begin
    Device^.RxConfused := True;
    ReturnList(Device, All);
    Report(Device, 'failed to pop paddr list');
    QueueAtherosWork(Device, WorkRecovery);
    Exit;
  end;
  { Offloaded frames are very different (ath10k_htt_rx_h_rx_offload):
    all of them go that way. }
  if Offload then
  begin
    for Index := 0 to All.Count - 1 do
      DeliverOffloaded(Device, BufferAddress(Device, All.Buffers[Index]));
    ReturnList(Device, All);
    Exit;
  end;
  Index := 0;
  while Index < All.Count do
  begin
    Amsdu.Count := 0;
    repeat
      AddToList(Amsdu, All.Buffers[Index], All.Lengths[Index], True);
      Descriptor := BufferAddress(Device, All.Buffers[Index]);
      Inc(Index);
    until ((DescriptorMsduEnd(Descriptor) and MsduEndLastMsdu) <> 0) or (Index >= All.Count);
    if (DescriptorMsduEnd(Descriptor) and MsduEndLastMsdu) = 0 then
    begin
      { ath10k_htt_rx_extract_amsdu's -EAGAIN: should not happen. }
      Device^.RxConfused := True;
      Report(Device, 'failed to extract amsdu');
      QueueAtherosWork(Device, WorkRecovery);
      Break;
    end;
    DeliverAmsdu(Device, Amsdu, False);
  end;
  ReturnList(Device, All);
end;

end.
