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
  Intel I225 and I226 Ethernet (Linux 7.3.7's igc_main.c): the advanced
  receive and transmit descriptor rings (igc_base.h's union
  igc_adv_rx_desc and igc_adv_tx_desc).

  Receive is igc_alloc_rx_buffers and igc_clean_rx_irq with one 2 KiB
  buffer per descriptor (SRRCTL one buffer, RLPML keeps every frame in
  one): the buffer address written, the next descriptor's length
  cleared, the tail written when it moved; done descriptors are those
  with a length, handed up from the buffer (the network layer copies)
  and the buffer given back, a refill every IGC_RX_BUFFER_WRITE.
  Transmit is igc_tx_map for a frame in one buffer (no checksum or
  segmentation offload: the network layer sends finished frames, so no
  context descriptor, as igc_tx_csum leaves it): DTYP_DATA, DEXT, IFCS,
  EOP, RS and the length, PAYLEN in olinfo, the tail written; the queue
  stops below DESC_NEEDED free descriptors and wakes at twice that
  (igc_maybe_stop_tx, igc_clean_tx_irq), and the hang check is
  igc_clean_tx_irq's.

  Pure: the buffers' memory, their DMA syncs and the delivery of frames
  are the owner's (TIgcRingRoutines), the registers go through the
  ring's TIgcHardware. Locking is the caller's.
}
unit Drivers.Igc.Rings;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.Igc.Registers,
  Drivers.Igc.Hardware;

const
  IgcDescriptorBytes = 16;
  { Offsets in a descriptor. }
  IgcReceiveLengthOffset = 12;
  IgcReceiveStatusOffset = 8;
  IgcReceiveRssOffset = 4;
  IgcTransmitCommandOffset = 8;
  IgcTransmitStatusOffset = 12;
  { TX_WAKE_THRESHOLD. }
  IgcTransmitWakeThreshold = DescNeeded * 2;
  { igc_xmit_frame's skb_padto(skb, 17). }
  IgcMinimumTransmitLength = 17;

type
  PIgcSlot = ^TIgcSlot;
  TIgcSlot = record
    Data: PByte;
    DeviceAddress: QWord;
    { Transmit: the frame in flight (next_to_watch), its length and
      when it was queued (time_stamp, milliseconds). }
    InFlight: Boolean;
    Length: LongWord;
    TimeStamp: QWord;
  end;

  { The owner's: each optional. }
  TIgcRingRoutines = record
    Context: Pointer;
    { Before the card may write the slot's buffer; after it wrote Length
      bytes; after Length bytes were put in for the card to read. }
    PrepareReceive: procedure(Context: Pointer; Slot: PIgcSlot);
    FinishReceive: procedure(Context: Pointer; Slot: PIgcSlot; Length: LongWord);
    PrepareTransmit: procedure(Context: Pointer; Slot: PIgcSlot; Length: LongWord);
    { A received frame (Length bytes at Frame), RSS hash and type. }
    Deliver: procedure(Context: Pointer; Frame: PByte; Length: LongWord; RssHash: LongWord; RssType: LongWord);
  end;

  TIgcRingStatistics = record
    Packets: QWord;
    Bytes: QWord;
    { Receive. }
    Drops: QWord;
    ChecksumErrors: QWord;
    Errors: QWord;
    AllocationFailures: QWord;
    { Transmit. }
    RestartQueue: QWord;
    RestartQueue2: QWord;
    Busy: QWord;
  end;

  PIgcRing = ^TIgcRing;
  TIgcRing = record
    Hardware: PIgcHardware;
    Routines: TIgcRingRoutines;
    Count: Word;
    { queue_index, reg_idx. }
    QueueIndex: Byte;
    RegisterIndex: Byte;
    { Count descriptors and their bus address. }
    Descriptors: PByte;
    DescriptorsDeviceAddress: QWord;
    Slots: PIgcSlot;
    NextToUse: Word;
    NextToClean: Word;
    NextToAlloc: Word;
    { Receive: inside a frame spread over several buffers (dropped to
      its end). }
    DroppingPieces: Boolean;
    { IGC_RING_FLAG_RX_ALLOC_FAILED, IGC_RING_FLAG_TX_DETECT_HANG. }
    AllocationFailed: Boolean;
    DetectHang: Boolean;
    { Transmit: the subqueue is stopped (netif_stop_subqueue). }
    Stopped: Boolean;
    Statistics: TIgcRingStatistics;
  end;

  TIgcCleanResult = record
    Packets: LongWord;
    Bytes: LongWord;
    { Transmit: every finished descriptor taken within the budget. }
    Complete: Boolean;
    { Transmit: igc_clean_tx_irq's "Detected Tx Unit Hang". }
    Hang: Boolean;
    { Transmit: the queue woke (tell the network layer). }
    Woke: Boolean;
  end;

{ igc_desc_unused. }
function IgcDescriptorsUnused(constref Ring: TIgcRing): Word;
{ The descriptor's address. }
function IgcDescriptor(constref Ring: TIgcRing; Index: LongWord): PByte;

{ igc_alloc_rx_buffers. }
procedure IgcAllocateReceiveBuffers(var Ring: TIgcRing; CleanedCount: Word);
{ igc_clean_rx_irq: at most Budget frames; Result.Packets is how many
  went up. }
function IgcCleanReceiveRing(var Ring: TIgcRing; Budget: LongWord): TIgcCleanResult;
{ The ring's descriptors and positions emptied (igc_clean_rx_ring, the
  memset of igc_configure_rx_ring). }
procedure IgcResetReceiveRing(var Ring: TIgcRing);

{ igc_xmit_frame_ring and igc_tx_map for one frame. False if the ring
  has no room (NETDEV_TX_BUSY; the queue is stopped). Now: milliseconds. }
function IgcTransmitFrame(var Ring: TIgcRing; Frame: PByte; Length: LongWord; Now: QWord): Boolean;
{ igc_clean_tx_irq: at most WorkLimit frames. Carrier: the link is up
  (netif_carrier_ok); TimeoutMilliseconds: tx_timeout_factor * HZ. }
function IgcCleanTransmitRing(var Ring: TIgcRing; WorkLimit: LongWord; Now: QWord; Carrier: Boolean;
  TimeoutMilliseconds: QWord; IsDown: Boolean): TIgcCleanResult;
{ igc_clean_tx_ring: every frame in flight forgotten, the positions
  zeroed. }
procedure IgcResetTransmitRing(var Ring: TIgcRing);

implementation

uses
  Runtime.Memory,
  Runtime.Atomic;

function IgcDescriptorsUnused(constref Ring: TIgcRing): Word;
var
  Ahead: LongInt;
begin
  if Ring.NextToClean > Ring.NextToUse then
    Ahead := 0
  else
    Ahead := Ring.Count;
  Result := Word(Ahead + LongInt(Ring.NextToClean) - LongInt(Ring.NextToUse) - 1);
end;

function IgcDescriptor(constref Ring: TIgcRing; Index: LongWord): PByte;
begin
  Result := Ring.Descriptors + Index * IgcDescriptorBytes;
end;

{ --- Receive ---------------------------------------------------------------------- }

procedure IgcAllocateReceiveBuffers(var Ring: TIgcRing; CleanedCount: Word);
var
  Index: LongWord;
  Descriptor: PByte;
begin
  { nothing to do }
  if CleanedCount = 0 then
    Exit;
  Index := Ring.NextToUse;
  repeat
    if Assigned(Ring.Routines.PrepareReceive) then
      Ring.Routines.PrepareReceive(Ring.Routines.Context, @Ring.Slots[Index]);
    { Refresh the desc even if buffer_addrs didn't change because each
      write-back erases this info. }
    Descriptor := IgcDescriptor(Ring, Index);
    PQWord(Descriptor)^ := Ring.Slots[Index].DeviceAddress;
    Inc(Index);
    if Index = Ring.Count then
      Index := 0;
    { Clear the length for the next_to_use descriptor. }
    PWord(IgcDescriptor(Ring, Index) + IgcReceiveLengthOffset)^ := 0;
    Dec(CleanedCount);
  until CleanedCount = 0;
  if Ring.NextToUse <> Index then
  begin
    { Record the next descriptor to use. }
    Ring.NextToUse := Index;
    { Update next to alloc since we have filled the ring. }
    Ring.NextToAlloc := Index;
    { Force memory writes to complete before letting h/w know there are
      new descriptors to fetch (wmb). }
    FullMemoryBarrier;
    IgcWrite(Ring.Hardware^, IgcRdt(Ring.RegisterIndex), Index);
  end;
end;

function IgcCleanReceiveRing(var Ring: TIgcRing; Budget: LongWord): TIgcCleanResult;
var
  CleanedCount: Word;
  Descriptor: PByte;
  Size: LongWord;
  StatusError: LongWord;
  Slot: PIgcSlot;
  Offset: LongWord;
begin
  Result.Packets := 0;
  Result.Bytes := 0;
  Result.Complete := True;
  Result.Hang := False;
  Result.Woke := False;
  CleanedCount := IgcDescriptorsUnused(Ring);
  while Result.Packets < Budget do
  begin
    { Return some buffers to hardware, one at a time is too slow. }
    if CleanedCount >= IgcRxBufferWrite then
    begin
      IgcAllocateReceiveBuffers(Ring, CleanedCount);
      CleanedCount := 0;
    end;
    Descriptor := IgcDescriptor(Ring, Ring.NextToClean);
    Size := PWord(Descriptor + IgcReceiveLengthOffset)^;
    if Size = 0 then
      Break;
    { This memory barrier is needed to keep us from reading any other
      fields out of the rx_desc until we know the descriptor has been
      written back (dma_rmb). }
    FullMemoryBarrier;
    StatusError := PLongWord(Descriptor + IgcReceiveStatusOffset)^;
    Slot := @Ring.Slots[Ring.NextToClean];
    if Assigned(Ring.Routines.FinishReceive) then
      Ring.Routines.FinishReceive(Ring.Routines.Context, Slot, Size);
    Offset := 0;
    if (StatusError and IgcRxdadvStatTsip) <> 0 then
    begin
      { The timestamp header the card puts first (not asked for: PTP's
        receive timestamps stay off). }
      Offset := IgcTsHdrLen;
      Size := Size - IgcTsHdrLen;
    end;
    { igc_is_non_eop: a frame larger than one buffer; with RLPML at
      IGC_MAX_FRAME_BUILD_SKB none should come, and one that does is
      dropped whole. }
    if (StatusError and IgcRxdStatEop) = 0 then
    begin
      Ring.DroppingPieces := True;
      Inc(Ring.Statistics.Errors);
    end
    else if Ring.DroppingPieces then
      Ring.DroppingPieces := False
    { igc_cleanup_headers: frames with errors are dropped (NETIF_F_RXALL
      is off). }
    else if (StatusError and IgcRxdextStaterrRxe) <> 0 then
      Inc(Ring.Statistics.Errors)
    else
    begin
      { igc_rx_checksum: the verdict is counted; the network layer
        checks the sums itself. }
      if ((StatusError and IgcRxdStatIxsm) = 0) and
        ((StatusError and (IgcRxdextStaterrL4e or IgcRxdextStaterrIpe)) <> 0) then
        Inc(Ring.Statistics.ChecksumErrors);
      if Assigned(Ring.Routines.Deliver) then
        Ring.Routines.Deliver(Ring.Routines.Context, Slot^.Data + Offset, Size,
          PLongWord(Descriptor + IgcReceiveRssOffset)^, PLongWord(Descriptor)^ and IgcRssTypeMask);
      Inc(Result.Bytes, Size);
      Inc(Result.Packets);
    end;
    Inc(CleanedCount);
    Inc(Ring.NextToClean);
    if Ring.NextToClean >= Ring.Count then
      Ring.NextToClean := 0;
  end;
  Inc(Ring.Statistics.Packets, Result.Packets);
  Inc(Ring.Statistics.Bytes, Result.Bytes);
  if CleanedCount <> 0 then
    IgcAllocateReceiveBuffers(Ring, CleanedCount);
  Result.Complete := Result.Packets < Budget;
end;

procedure IgcResetReceiveRing(var Ring: TIgcRing);
begin
  ZeroMemory(Ring.Descriptors, LongWord(Ring.Count) * IgcDescriptorBytes);
  Ring.NextToUse := 0;
  Ring.NextToClean := 0;
  Ring.NextToAlloc := 0;
  Ring.DroppingPieces := False;
end;

{ --- Transmit --------------------------------------------------------------------- }

{ igc_maybe_stop_tx and __igc_maybe_stop_tx. True if there is room. }
function MaybeStopTransmit(var Ring: TIgcRing; Size: Word): Boolean;
begin
  if IgcDescriptorsUnused(Ring) >= Size then
    Exit(True);
  Ring.Stopped := True;
  { Memory barrier before checking again: the cleaner may have freed
    descriptors meanwhile (smp_mb). }
  FullMemoryBarrier;
  if IgcDescriptorsUnused(Ring) < Size then
    Exit(False);
  { A reprieve! }
  Ring.Stopped := False;
  Inc(Ring.Statistics.RestartQueue2);
  Result := True;
end;

function IgcTransmitFrame(var Ring: TIgcRing; Frame: PByte; Length: LongWord; Now: QWord): Boolean;
var
  Slot: PIgcSlot;
  Descriptor: PByte;
  CommandType: LongWord;
  Index: LongWord;
begin
  { A stopped subqueue gets no frames; the network layer is told when
    it wakes. }
  if Ring.Stopped then
  begin
    Inc(Ring.Statistics.Busy);
    Exit(False);
  end;
  { Need: 1 descriptor per page * PAGE_SIZE/IGC_MAX_DATA_PER_TXD, + 1
    desc for skb_headlen/IGC_MAX_DATA_PER_TXD, + 2 desc gap to keep tail
    from touching head, + 1 desc for context descriptor, + 2 desc for
    inserting an empty packet for launch time: count + 5. }
  if not MaybeStopTransmit(Ring, 1 + 5) then
  begin
    Inc(Ring.Statistics.Busy);
    Exit(False);
  end;
  Index := Ring.NextToUse;
  Slot := @Ring.Slots[Index];
  CopyMemory(Slot^.Data, Frame, Length);
  { The minimum packet size with TCTL.PSP set is 17 so pad the frame
    in order to meet this minimum size requirement. }
  if Length < IgcMinimumTransmitLength then
  begin
    ZeroMemory(@Slot^.Data[Length], IgcMinimumTransmitLength - Length);
    Length := IgcMinimumTransmitLength;
  end;
  if Assigned(Ring.Routines.PrepareTransmit) then
    Ring.Routines.PrepareTransmit(Ring.Routines.Context, Slot, Length);
  { igc_tx_cmd_type, igc_tx_olinfo_status. }
  CommandType := IgcAdvtxdDtypData or IgcAdvtxdDcmdDext or IgcAdvtxdDcmdIfcs;
  Descriptor := IgcDescriptor(Ring, Index);
  PLongWord(Descriptor + 12)^ := Length shl IgcAdvtxdPaylenShift;
  PQWord(Descriptor)^ := Slot^.DeviceAddress;
  { Write last descriptor with RS and EOP bits. }
  CommandType := CommandType or Length or IgcTxdDcmd;
  PLongWord(Descriptor + IgcTransmitCommandOffset)^ := CommandType;
  Slot^.Length := Length;
  Slot^.TimeStamp := Now;
  { Force memory writes to complete before letting h/w know there are
    new descriptors to fetch (wmb); then set the next_to_watch. }
  FullMemoryBarrier;
  Slot^.InFlight := True;
  Inc(Index);
  if Index = Ring.Count then
    Index := 0;
  Ring.NextToUse := Index;
  { Make sure there is space in the ring for the next send. }
  MaybeStopTransmit(Ring, DescNeeded);
  IgcWrite(Ring.Hardware^, IgcTdt(Ring.RegisterIndex), Index);
  Result := True;
end;

function IgcCleanTransmitRing(var Ring: TIgcRing; WorkLimit: LongWord; Now: QWord; Carrier: Boolean;
  TimeoutMilliseconds: QWord; IsDown: Boolean): TIgcCleanResult;
var
  Budget: LongWord;
  Slot: PIgcSlot;
  Descriptor: PByte;
begin
  Result.Packets := 0;
  Result.Bytes := 0;
  Result.Complete := True;
  Result.Hang := False;
  Result.Woke := False;
  if IsDown then
    Exit;
  Budget := WorkLimit;
  repeat
    Slot := @Ring.Slots[Ring.NextToClean];
    { if next_to_watch is not set then there is no work pending }
    if not Slot^.InFlight then
      Break;
    { prevent any other reads prior to eop_desc (smp_rmb) }
    FullMemoryBarrier;
    Descriptor := IgcDescriptor(Ring, Ring.NextToClean);
    { if DD is not set pending work has not been completed }
    if (PLongWord(Descriptor + IgcTransmitStatusOffset)^ and IgcTxdStatDd) = 0 then
      Break;
    { clear next_to_watch to prevent false hangs }
    Slot^.InFlight := False;
    Inc(Result.Bytes, Slot^.Length);
    Inc(Result.Packets);
    Inc(Ring.NextToClean);
    if Ring.NextToClean = Ring.Count then
      Ring.NextToClean := 0;
    Dec(Budget);
  until Budget = 0;
  Inc(Ring.Statistics.Packets, Result.Packets);
  Inc(Ring.Statistics.Bytes, Result.Bytes);
  if Ring.DetectHang then
  begin
    Ring.DetectHang := False;
    { Detect a transmit hang in hardware, this serializes the check with
      the clearing of time_stamp and movement of i. }
    Slot := @Ring.Slots[Ring.NextToClean];
    if Slot^.InFlight and (Now > Slot^.TimeStamp + TimeoutMilliseconds) and
      ((IgcRead(Ring.Hardware^, IgcStatus) and IgcStatusTxoff) = 0) and
      (IgcRead(Ring.Hardware^, IgcTdh(Ring.RegisterIndex)) <> IgcRead(Ring.Hardware^, IgcTdt(Ring.RegisterIndex))) then
    begin
      Ring.Stopped := True;
      Result.Hang := True;
      Exit;
    end;
  end;
  if (Result.Packets <> 0) and Carrier and (IgcDescriptorsUnused(Ring) >= IgcTransmitWakeThreshold) then
  begin
    { Make sure that anybody stopping the queue after this sees the new
      next_to_clean (smp_mb). }
    FullMemoryBarrier;
    if Ring.Stopped then
    begin
      Ring.Stopped := False;
      Inc(Ring.Statistics.RestartQueue);
      Result.Woke := True;
    end;
  end;
  Result.Complete := Budget <> 0;
end;

procedure IgcResetTransmitRing(var Ring: TIgcRing);
var
  Index: Integer;
begin
  for Index := 0 to Integer(Ring.Count) - 1 do
    Ring.Slots[Index].InFlight := False;
  ZeroMemory(Ring.Descriptors, LongWord(Ring.Count) * IgcDescriptorBytes);
  Ring.NextToUse := 0;
  Ring.NextToClean := 0;
end;

end.
