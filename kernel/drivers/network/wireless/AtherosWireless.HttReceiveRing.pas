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
  HTT's receive ring and its buffers (htt_rx.c): the ring of 2048 buffer
  addresses the firmware fills from (ath10k_htt_rx_ring_fill_n, kept
  half empty, 100 buffers a refill with the 50 ms and 5 ms retries), the
  pool the buffers come from, and taking MSDUs back in ring order for
  RX_IND (ath10k_htt_rx_netbuf_pop, ath10k_htt_rx_amsdu_pop) or by
  address for the in-order indication (ath10k_htt_rx_find_skb_paddr).
}
unit AtherosWireless.HttReceiveRing;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

const
  ErrorNoMemory = -12;
  ErrorIo = -5;
  ErrorNotFound = -2;
  MaximumAmsduBuffers = 64;

type
  TBufferList = record
    Count: Integer;
    Buffers: array[0..MaximumAmsduBuffers - 1] of Word;
    Lengths: array[0..MaximumAmsduBuffers - 1] of Word;
    { Buffers that carry a descriptor (not a chained one's rest). }
    HasDescriptor: array[0..MaximumAmsduBuffers - 1] of Boolean;
  end;

{ ath10k_htt_rx_alloc: False when memory is short. }
function AllocateHttReceive(Device: PAtherosDevice): Boolean;
{ The ring empty again, every buffer the pool's (before a firmware
  start). }
procedure ResetHttReceive(Device: PAtherosDevice);
{ ath10k_htt_rx_ring_refill: 0 or -ENOMEM. }
function RefillHttRing(Device: PAtherosDevice): Integer;
{ ath10k_htt_rx_msdu_buff_replenish. }
procedure Replenish(Device: PAtherosDevice);
{ The refill retry timer's routine. }
procedure HttRefillRoutine(Context: Pointer);

function BufferAddress(Device: PAtherosDevice; Buffer: Integer): PByte; inline;
function BufferBusAddress(Device: PAtherosDevice; Buffer: Integer): LongWord; inline;
{ ath10k_htt_rx_find_skb_paddr: the buffer at Address, -1 if none. }
function BufferOfBusAddress(Device: PAtherosDevice; Address: LongWord): Integer;
{ A buffer back to the pool, the receive lock held. }
procedure ReturnBuffer(Device: PAtherosDevice; Buffer: Integer);
{ ath10k_htt_rx_netbuf_pop, the receive lock held: -1 if none. }
function PopRing(Device: PAtherosDevice): Integer;
{ Every buffer of List back to the pool (takes the receive lock). }
procedure ReturnList(Device: PAtherosDevice; var List: TBufferList);
function AddToList(var List: TBufferList; Buffer: Integer; Length: LongWord; Descriptor: Boolean): Boolean;
{ ath10k_htt_rx_amsdu_pop, the receive lock held: 0, 1 (chained
  buffers) or a negated error. }
function PopAmsdu(Device: PAtherosDevice; var List: TBufferList): Integer;

implementation

uses
  AtherosWireless.Bytes,
  Runtime.Atomic,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Timers,
  Memory.KernelHeap,
  Io.Dma,
  AtherosWireless.ReceiveDescriptors;

const
  ChunkBytes = HttBuffersPerChunk * HttBufferBytes;
  { ath10k_htt_rx_msdu_size: what the first buffer holds after its
    descriptor. }
  FirstBufferPayload = HttBufferBytes - ReceiveDescriptorBytes;
  NoBuffer = $FFFF;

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

end.
