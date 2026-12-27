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
  The copy engines as pci.c and ce.c run them: allocation
  (ath10k_pci_alloc_pipes, ath10k_ce_alloc_pipe), initialisation of the
  rings' registers (ath10k_ce_init_src_ring, init_dest_ring), sending a
  gather list (ath10k_pci_hif_tx_sg), receive buffers
  (ath10k_pci_rx_post_pipe) and the per-engine service
  (ath10k_ce_per_engine_service and _any, with ath10k_pci_htt_htc_rx_cb's
  CE4 poll first). The rings' spin lock is ce_lock.
}
unit AtherosWireless.Pipes;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

const
  { Transfer contexts of CE4's control messages: ControlContext + slot. }
  ControlContext = $A7C00000;

type
  TPipeItem = record
    Context: Pointer;
    Address: LongWord;
    Length: LongWord;
    TransferId: LongWord;
  end;

{ ath10k_pci_alloc_pipes; False when memory is short. }
function AllocatePipes(Device: PAtherosDevice): Boolean;
{ ath10k_pci_init_pipes. }
procedure InitializePipes(Device: PAtherosDevice);
{ ath10k_pci_ce_deinit: every engine's ring base, size, dmax and high
  watermark zero. }
procedure DeinitializePipes(Device: PAtherosDevice);
{ ath10k_pci_hif_tx_sg: False (-ENOBUFS) when the ring has no room for
  all of them. Takes the pipe lock. }
function SendItems(Device: PAtherosDevice; Pipe: Integer; const Items: array of TPipeItem; Count: Integer): Boolean;
{ Free source descriptors of Pipe (ath10k_pci_hif_get_free_queue_number). }
function PipeFreeSlots(Device: PAtherosDevice; Pipe: Integer): LongWord;
{ A send pipe's bounce slot for the descriptor to be written next. }
function BounceSlot(Device: PAtherosDevice; Pipe: Integer; out Address: LongWord): PByte;
{ ath10k_pci_rx_post (every receive pipe filled). }
procedure PostAllReceiveBuffers(Device: PAtherosDevice);
{ ath10k_ce_per_engine_service. Dispatch level. }
procedure ServiceEngine(Device: PAtherosDevice; Engine: Integer);
{ ath10k_ce_per_engine_service_any. }
procedure ServiceAllEngines(Device: PAtherosDevice);
{ ath10k_pci_hif_send_complete_check. }
procedure CheckSendCompletions(Device: PAtherosDevice; Pipe: Integer; Force: Boolean);

{ ath10k_pci_irq_disable / ath10k_pci_irq_enable. }
procedure DisableInterrupts(Device: PAtherosDevice);
procedure EnableInterrupts(Device: PAtherosDevice);

{ _ath10k_ce_send_nolock for one item, the pipe lock held. }
function SendItemLocked(Device: PAtherosDevice; Pipe: PAtherosPipe; const Item: TPipeItem; Flags: LongWord): Boolean;

implementation

uses
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Memory.KernelHeap,
  Io.Dma,
  AtherosWireless.Registers,
  AtherosWireless.CopyEngine,
  AtherosWireless.Device;

const
  SlotChunkBytes = 64 * 1024;

{ --- Allocation ---------------------------------------------------------------- }

function AllocateRing(Device: PAtherosDevice; var Ring: TCopyEngineRing; var Memory: TDmaBuffer;
  Entries: LongWord): Boolean;
begin
  Ring.Count := RoundUpPowerOfTwo(Entries);
  Ring.Mask := Ring.Count - 1;
  Result := AllocateDmaBuffer(Device^.Dma, Ring.Count * CopyEngineDescriptorBytes, DmaShared, Memory);
  if not Result then
    Exit;
  Ring.Descriptors := Memory.Address;
  Ring.DeviceAddress := Memory.DeviceAddress;
  Ring.Contexts := AllocateZeroedKernelMemory(Ring.Count * SizeOf(Pointer));
  Result := Ring.Contexts <> nil;
end;

function AllocatePipes(Device: PAtherosDevice): Boolean;
var
  Engine, Chunk, Chunks: Integer;
  Pipe: PAtherosPipe;
begin
  Result := False;
  for Engine := 0 to HostCopyEngineCount - 1 do
  begin
    Pipe := @Device^.Pipes[Engine];
    Pipe^.Number := Engine;
    Pipe^.Attributes := HostCopyEngineAttributes[Engine];
    Pipe^.Base := CopyEngineBase(Engine);
    if (Pipe^.Attributes.SourceEntries > 0) and
      not AllocateRing(Device, Pipe^.Source, Pipe^.SourceMemory, Pipe^.Attributes.SourceEntries) then
      Exit;
    if (Pipe^.Attributes.DestinationEntries > 0) and
      not AllocateRing(Device, Pipe^.Destination, Pipe^.DestinationMemory, Pipe^.Attributes.DestinationEntries) then
      Exit;
    { pci_host_ce_config_wlan's callbacks. }
    Pipe^.HasSendCallback := Engine in [0, 3, 4];
    Pipe^.HasReceiveCallback := Engine in [1, 2, 5];
    if Engine = DiagCopyEngine then
      Continue;
    { pipe->buf_sz; the host's send pipes CE0 and CE3 copy each message
      into a slot of their own. }
    if (Pipe^.Attributes.DestinationEntries > 0) and (Pipe^.Attributes.SourceMaximumBytes > 0) then
    begin
      Pipe^.SlotBytes := Pipe^.Attributes.SourceMaximumBytes;
      Chunks := (Pipe^.Destination.Count * Pipe^.SlotBytes + SlotChunkBytes - 1) div SlotChunkBytes;
      if Chunks > MaximumPipeChunks then
        Exit;
      for Chunk := 0 to Chunks - 1 do
        if not AllocateDmaBuffer(Device^.Dma, SlotChunkBytes, DmaShared, Pipe^.SlotChunks[Chunk]) then
          Exit;
      Pipe^.SlotChunkCount := Chunks;
    end;
    if (Engine in [0, 3]) and (Pipe^.Source.Count > 0) then
    begin
      Pipe^.BounceBytes := Pipe^.Attributes.SourceMaximumBytes;
      if not AllocateDmaBuffer(Device^.Dma, Pipe^.Source.Count * Pipe^.BounceBytes, DmaShared, Pipe^.Bounce) then
        Exit;
    end;
  end;
  Result := AllocateDmaBuffer(Device^.Dma, DiagTransferLimit, DmaShared, Device^.DiagMemory) and
    AllocateDmaBuffer(Device^.Dma, 4096, DmaShared, Device^.BmiRequest) and
    AllocateDmaBuffer(Device^.Dma, 4096, DmaShared, Device^.BmiResponse);
end;

{ --- Ring registers ------------------------------------------------------------- }

procedure SetField(Device: PAtherosDevice; Engine: Integer; Offset, Mask, Value: LongWord);
begin
  WriteEngine(Device, Engine, Offset, (ReadEngine(Device, Engine, Offset) and not Mask) or (Value and Mask));
end;

procedure InitializePipes(Device: PAtherosDevice);
var
  Engine: Integer;
  Pipe: PAtherosPipe;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  for Engine := 0 to HostCopyEngineCount - 1 do
  begin
    Pipe := @Device^.Pipes[Engine];
    if Pipe^.Attributes.SourceEntries > 0 then
    begin
      ResetCopyEngineRing(Pipe^.Source, ReadEngine(Device, Engine, CopyEngineCurrentSourceReadIndex),
        ReadEngine(Device, Engine, CopyEngineSourceWriteIndex));
      WriteEngine(Device, Engine, CopyEngineSourceRingBase, LongWord(Pipe^.Source.DeviceAddress));
      WriteEngine(Device, Engine, CopyEngineSourceRingSize, Pipe^.Source.Count);
      SetField(Device, Engine, CopyEngineControl1, CopyEngineControl1DmaxMask, Pipe^.Attributes.SourceMaximumBytes);
      SetField(Device, Engine, CopyEngineControl1, CopyEngineControl1SourceSwap, 0);
      SetField(Device, Engine, CopyEngineSourceWatermark, CopyEngineWatermarkLowMask, 0);
      SetField(Device, Engine, CopyEngineSourceWatermark, CopyEngineWatermarkHighMask, Pipe^.Source.Count);
    end;
    if Pipe^.Attributes.DestinationEntries > 0 then
    begin
      ResetCopyEngineRing(Pipe^.Destination, ReadEngine(Device, Engine, CopyEngineCurrentDestinationReadIndex),
        ReadEngine(Device, Engine, CopyEngineDestinationWriteIndex));
      WriteEngine(Device, Engine, CopyEngineDestinationRingBase, LongWord(Pipe^.Destination.DeviceAddress));
      WriteEngine(Device, Engine, CopyEngineDestinationRingSize, Pipe^.Destination.Count);
      SetField(Device, Engine, CopyEngineControl1, CopyEngineControl1DestinationSwap, 0);
      SetField(Device, Engine, CopyEngineDestinationWatermark, CopyEngineWatermarkLowMask, 0);
      SetField(Device, Engine, CopyEngineDestinationWatermark, CopyEngineWatermarkHighMask,
        Pipe^.Destination.Count);
    end;
  end;
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
end;

procedure DeinitializePipes(Device: PAtherosDevice);
var
  Engine: Integer;
begin
  for Engine := 0 to HostCopyEngineCount - 1 do
  begin
    { ath10k_ce_deinit_src_ring. }
    WriteEngine(Device, Engine, CopyEngineSourceRingBase, 0);
    WriteEngine(Device, Engine, CopyEngineSourceRingSize, 0);
    SetField(Device, Engine, CopyEngineControl1, CopyEngineControl1DmaxMask, 0);
    SetField(Device, Engine, CopyEngineSourceWatermark, CopyEngineWatermarkHighMask, 0);
    { ath10k_ce_deinit_dest_ring. }
    WriteEngine(Device, Engine, CopyEngineDestinationRingBase, 0);
    WriteEngine(Device, Engine, CopyEngineDestinationRingSize, 0);
    SetField(Device, Engine, CopyEngineDestinationWatermark, CopyEngineWatermarkHighMask, 0);
  end;
end;

{ --- Sending -------------------------------------------------------------------- }

function SendItemLocked(Device: PAtherosDevice; Pipe: PAtherosPipe; const Item: TPipeItem; Flags: LongWord): Boolean;
var
  Update: Boolean;
begin
  Result := QueueCopyEngineSource(Pipe^.Source, Item.Context, Item.Address, Word(Item.Length), Item.TransferId,
    Flags, Update);
  if Result and Update then
    WriteEngine(Device, Pipe^.Number, CopyEngineSourceWriteIndex, Pipe^.Source.WriteIndex);
end;

function SendItems(Device: PAtherosDevice; Pipe: Integer; const Items: array of TPipeItem; Count: Integer): Boolean;
var
  State: PAtherosPipe;
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  State := @Device^.Pipes[Pipe];
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  Result := CopyEngineSourceSpace(State^.Source) >= LongWord(Count);
  if Result then
  begin
    for Index := 0 to Count - 2 do
      SendItemLocked(Device, State, Items[Index], CopyEngineSendGather);
    SendItemLocked(Device, State, Items[Count - 1], 0);
  end;
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
end;

function PipeFreeSlots(Device: PAtherosDevice; Pipe: Integer): LongWord;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  Result := CopyEngineSourceSpace(Device^.Pipes[Pipe].Source);
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
end;

function BounceSlot(Device: PAtherosDevice; Pipe: Integer; out Address: LongWord): PByte;
var
  State: PAtherosPipe;
begin
  State := @Device^.Pipes[Pipe];
  Result := State^.Bounce.Address + State^.Source.WriteIndex * State^.BounceBytes;
  Address := LongWord(State^.Bounce.DeviceAddress) + State^.Source.WriteIndex * State^.BounceBytes;
end;

{ --- Receiving ------------------------------------------------------------------ }

function SlotAddress(Pipe: PAtherosPipe; Slot: LongWord; out DeviceAddress: LongWord): PByte;
var
  Offset: LongWord;
  Chunk: Integer;
begin
  Offset := Slot * Pipe^.SlotBytes;
  Chunk := Offset div SlotChunkBytes;
  Offset := Offset mod SlotChunkBytes;
  Result := Pipe^.SlotChunks[Chunk].Address + Offset;
  DeviceAddress := LongWord(Pipe^.SlotChunks[Chunk].DeviceAddress) + Offset;
end;

procedure PostReceiveBuffers(Device: PAtherosDevice; Pipe: PAtherosPipe);
var
  Free: LongInt;
  Slot, Address: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  if (Pipe^.SlotBytes = 0) or (Pipe^.Destination.Count = 0) then
    Exit;
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  { ath10k_pci_rx_post_pipe: until the ring refuses one. Slot n is the
    descriptor n's buffer. }
  Free := CopyEngineFreeDestinations(Pipe^.Destination);
  while Free >= 0 do
  begin
    Slot := Pipe^.Destination.WriteIndex;
    SlotAddress(Pipe, Slot, Address);
    if not PostCopyEngineDestination(Pipe^.Destination, Pointer(PtrUInt(Slot) + 1), Address) then
      Break;
    WriteEngine(Device, Pipe^.Number, CopyEngineDestinationWriteIndex, Pipe^.Destination.WriteIndex);
    Dec(Free);
  end;
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
end;

procedure PostAllReceiveBuffers(Device: PAtherosDevice);
var
  Engine: Integer;
begin
  for Engine := 0 to HostCopyEngineCount - 1 do
    if Engine <> DiagCopyEngine then
      PostReceiveBuffers(Device, @Device^.Pipes[Engine]);
end;

procedure ReceiveCompletions(Device: PAtherosDevice; Pipe: PAtherosPipe);
var
  Context: Pointer;
  Bytes, Slot, Address: LongWord;
  Data: PByte;
  PreviousLevel: TPriorityLevel;
  Got: Boolean;
begin
  { ath10k_pci_process_rx_cb: each buffer the engine filled goes to
    HTC, then the ring is filled again. }
  repeat
    PreviousLevel := AcquireSpinLock(Device^.PipeLock);
    Got := CompleteCopyEngineDestination(Pipe^.Destination, Context, Bytes);
    ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
    if not Got then
      Break;
    if Context = nil then
      Continue;
    Slot := LongWord(PtrUInt(Context) - 1);
    Data := SlotAddress(Pipe, Slot, Address);
    if Bytes > Pipe^.SlotBytes then
      Continue;
    Inc(Pipe^.Received);
    if Assigned(Device^.PipeReceived) then
      Device^.PipeReceived(Device, Data, Bytes);
  until False;
  PostReceiveBuffers(Device, Pipe);
end;

procedure SendCompletions(Device: PAtherosDevice; Pipe: PAtherosPipe);
var
  Context: Pointer;
  Index: LongWord;
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.PipeLock);
  repeat
    if NeedHardwareIndex(Pipe^.Source) then
    begin
      Index := ReadEngine(Device, Pipe^.Number, CopyEngineCurrentSourceReadIndex);
      if Index = $FFFFFFFF then
        Break;
      Pipe^.Source.HardwareIndex := Index and Pipe^.Source.Mask;
    end;
    if not CompleteCopyEngineSource(Pipe^.Source, Context) then
      Break;
    { CE4's HTT control messages give their slot back (the data items
      carry none: their slots wait for HTT's completion). }
    if (PtrUInt(Context) >= ControlContext) and (PtrUInt(Context) < ControlContext + ControlSlotCount) then
      Device^.ControlBusy[PtrUInt(Context) - ControlContext] := False;
  until False;
  ReleaseSpinLock(Device^.PipeLock, PreviousLevel);
end;

procedure ServiceEngine(Device: PAtherosDevice; Engine: Integer);
var
  Pipe: PAtherosPipe;
begin
  Pipe := @Device^.Pipes[Engine];
  ClearEngineInterrupt(Device, Engine);
  if Pipe^.HasReceiveCallback then
  begin
    { ath10k_pci_htt_htc_rx_cb, ath10k_pci_htt_rx_cb: CE4 is polled
      whenever the pipe of HTT's messages is. }
    if Engine in [1, 5] then
      ServiceEngine(Device, HttTransmitCopyEngine);
    if Pipe^.Destination.Count > 0 then
      ReceiveCompletions(Device, Pipe);
  end;
  if Pipe^.HasSendCallback and (Pipe^.Source.Count > 0) then
    SendCompletions(Device, Pipe);
end;

procedure ServiceAllEngines(Device: PAtherosDevice);
var
  Summary: LongWord;
  Engine: Integer;
begin
  Summary := EngineInterruptSummary(Device);
  Engine := 0;
  while (Summary <> 0) and (Engine < HostCopyEngineCount) do
  begin
    if (Summary and (LongWord(1) shl Engine)) <> 0 then
    begin
      Summary := Summary and not (LongWord(1) shl Engine);
      ServiceEngine(Device, Engine);
    end;
    Inc(Engine);
  end;
end;

procedure CheckSendCompletions(Device: PAtherosDevice; Pipe: Integer; Force: Boolean);
begin
  if not Force and (PipeFreeSlots(Device, Pipe) > Device^.Pipes[Pipe].Attributes.SourceEntries shr 1) then
    Exit;
  ServiceEngine(Device, Pipe);
end;

{ --- Interrupts ------------------------------------------------------------------- }

procedure DisableInterrupts(Device: PAtherosDevice);
var
  Engine: Integer;
begin
  for Engine := 0 to HostCopyEngineCount - 1 do
    if (Device^.Pipes[Engine].Attributes.Flags and CopyEngineAttributePoll) = 0 then
      DisableEngineInterrupt(Device, Engine);
  DisableAndClearLineInterrupt(Device);
  MaskFirmwareMessageInterrupt(Device);
end;

procedure EnableInterrupts(Device: PAtherosDevice);
var
  Engine: Integer;
  Pipe: PAtherosPipe;
begin
  for Engine := 0 to HostCopyEngineCount - 1 do
  begin
    Pipe := @Device^.Pipes[Engine];
    if (Pipe^.Attributes.Flags and CopyEngineAttributePoll) <> 0 then
      Continue;
    AdjustEngineInterrupt(Device, Engine, ((Pipe^.Attributes.Flags and CopyEngineAttributeDisableInterrupt) = 0) and
      (Pipe^.HasSendCallback or Pipe^.HasReceiveCallback));
  end;
  EnableLineInterrupt(Device);
  UnmaskFirmwareMessageInterrupt(Device);
end;

end.
