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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The RTL8821CE's PCIe host interface (rtw88's pci.c):

    - the rings (rtw_pci_init_trx_ring): the TX buffer descriptor rings
      of BK, BE (256), VI, VO, BCN (1), MGMT, HI0 and H2C (128 each),
      two 8-byte buffer descriptors per entry (the 48-byte packet
      descriptor, then the frame, one buffer); the MPDU RX ring of 512
      buffers of 11478 bytes; all below 4 GiB (rtw88 keeps the default
      32-bit DMA mask);
    - rtw_pci_setup: rtw_pci_reset_buf_desc (the rings' counts and
      addresses, the read and write pointers cleared, the H2C queue's
      indexes reset) and rtw_pci_dma_reset (the TRX DMA reset, RX tags
      on);
    - interrupts (rtw_pci_init's irq_mask, enable/disable_interrupt):
      the handler only writes HIMR0/1/3 to 0 and queues a deferred call,
      which reads and clears HISR0/1/3 as rtw_pci_irq_recognized does,
      frees the sent entries of each queue that reported (rtw_pci_tx_
      isr), reads the RX ring (rtw_pci_rx_napi, its RX tag check, the
      ASPM L1 module off around it below an Intel bridge), and turns
      the interrupts back on; a 20 ms timer does the same, so a lost
      interrupt only slows things down;
    - sending (rtw_pci_tx_write_data): the descriptor before the frame,
      psb_len in 128-byte units (OWN for the beacon queue), the write
      index kicked at once; reserved pages through the beacon queue
      (BCN_WORK's BCNQ flag), H2C packets through the H2C queue.
}
unit RealtekWirelessAc.Pci;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device,
  RealtekWirelessAc.Descriptors;

function AllocateRings(Device: PAcDevice): Boolean;
procedure FreeRings(Device: PAcDevice);
{ rtw_pci_setup (rtw_hci_setup). }
procedure SetupHostInterface(Device: PAcDevice);
procedure ConnectInterrupt(Device: PAcDevice);
{ rtw_pci_disable_interrupt and rtw_pci_free_irq (rtw_pci_remove). }
procedure DisconnectInterrupt(Device: PAcDevice);
{ rtw_pci_start / rtw_pci_stop. }
procedure StartHostInterface(Device: PAcDevice);
procedure StopHostInterface(Device: PAcDevice);
{ rtw_pci_tx_write: Queue is RTW_TX_QUEUE_*; Info's queue select, size
  and offset are filled here. False when the ring is full (the caller
  is told through TransmitReadyHandler when there is room). }
function SendFrame(Device: PAcDevice; Queue: Integer; var Info: TTransmitInfo; Frame: PByte; Length: Integer): Boolean;
{ rtw_pci_write_data_rsvd_page: Data goes to the reserved page the
  caller set up (rtw_fw_write_data_rsvd_page). }
function WriteReservedPage(Device: PAcDevice; Data: PByte; Size: Integer): Boolean;
{ rtw_pci_write_data_h2c: a 32-byte H2C packet. }
function WriteH2cPacket(Device: PAcDevice; Data: PByte; Size: Integer): Boolean;
procedure ServiceRings(Device: PAcDevice);

implementation

uses
  IntelWireless.Bytes,
  Runtime.Atomic,
  Kernel.Arch.TrapFrame,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Pci,
  Io.Dma,
  Io.PciMessageInterrupts,
  Io.PciLineInterrupts,
  Io.NodeDma,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.FirmwareFile,
  RealtekWirelessAc.PciLink,
  RealtekWirelessAc.PowerSave,
  RealtekWirelessAc.Recovery;

const
  PollMilliseconds = 20;
  H2cSlotBytes = 128;

type
  TQueueRegisters = record
    Number, Address, Index: LongWord;
  end;

const
  { rtw_pci_reset_buf_desc's registers and rtw_pci_tx_queue_idx_addr, by
    RTW_TX_QUEUE_*: BK, BE, VI, VO, BCN, MGMT, HI0, H2C. }
  QueueRegisters: array[0..TransmitQueueCount - 1] of TQueueRegisters = (
    (Number: RtkPciTxbdNumBkq; Address: RtkPciTxbdDesaBkq; Index: RtkPciTxbdIdxBkq),
    (Number: RtkPciTxbdNumBeq; Address: RtkPciTxbdDesaBeq; Index: RtkPciTxbdIdxBeq),
    (Number: RtkPciTxbdNumViq; Address: RtkPciTxbdDesaViq; Index: RtkPciTxbdIdxViq),
    (Number: RtkPciTxbdNumVoq; Address: RtkPciTxbdDesaVoq; Index: RtkPciTxbdIdxVoq),
    (Number: 0; Address: RtkPciTxbdDesaBcnq; Index: 0),
    (Number: RtkPciTxbdNumMgmtq; Address: RtkPciTxbdDesaMgmtq; Index: RtkPciTxbdIdxMgmtq),
    (Number: RtkPciTxbdNumHi0q; Address: RtkPciTxbdDesaHi0q; Index: RtkPciTxbdIdxHi0q),
    (Number: RtkPciTxbdNumH2cq; Address: RtkPciTxbdDesaH2cq; Index: RtkPciTxbdIdxH2cq));

{ max_num_of_tx_queue. }
function QueueEntries(Queue: Integer): Word;
begin
  case Queue of
    RtwTxQueueBe: Result := RtkBeqTxDescNum;
    RtwTxQueueBcn: Result := 1;
  else
    Result := RtkDefaultTxDescNum;
  end;
end;

function QueueSlotBytes(Queue: Integer): LongWord;
begin
  case Queue of
    RtwTxQueueBcn: Result := BeaconSlotBytes;
    RtwTxQueueH2c: Result := H2cSlotBytes;
  else
    Result := TransmitSlotBytes;
  end;
end;

procedure ServiceDevice(Context: Pointer); forward;
procedure PollDevice(Context: Pointer); forward;

{ avail_desc. }
function AvailableDescriptors(WritePointer, ReadPointer, Length: Integer): Integer;
begin
  if ReadPointer > WritePointer then
    Result := ReadPointer - WritePointer - 1
  else
    Result := Length - WritePointer + ReadPointer - 1;
end;

{ --- Rings ------------------------------------------------------------------ }

procedure WriteReceiveDescriptor(Device: PAcDevice; Index: Integer);
var
  Descriptor: PByte;
begin
  Descriptor := Device^.Receive.Descriptors.Address + Index * ChipReceiveBufferDescriptorBytes;
  FillChar(Descriptor^, ChipReceiveBufferDescriptorBytes, 0);
  PWord(Descriptor)^ := RtkPciRxBufSize;
  PLongWord(Descriptor + 4)^ := LongWord(Device^.Receive.Buffers[Index].DeviceAddress);
end;

function AllocateRings(Device: PAcDevice): Boolean;
var
  Queue, Index: Integer;
  Ring: PAcTransmitRing;
begin
  Result := False;
  GetPciFunctionDmaAttributes(Device^.Pci, Device^.Dma);
  LimitDmaBusAddresses(Device^.Dma, QWord(1) shl 32);
  InitializeSpinLock(Device^.RingLock);
  InitializeSpinLock(Device^.ServiceLock);
  InitializeDeferredCall(Device^.ServiceCall, @ServiceDevice, Device);
  InitializeDeferredCall(Device^.PollCall, @PollDevice, Device);
  InitializeTimer(Device^.PollTimer);
  for Queue := 0 to TransmitQueueCount - 1 do
  begin
    Ring := @Device^.Rings[Queue];
    FillChar(Ring^, SizeOf(Ring^), 0);
    Ring^.Entries := QueueEntries(Queue);
    Ring^.SlotBytes := QueueSlotBytes(Queue);
    Ring^.NumberRegister := QueueRegisters[Queue].Number;
    Ring^.AddressRegister := QueueRegisters[Queue].Address;
    Ring^.IndexRegister := QueueRegisters[Queue].Index;
    if not AllocateAlignedDmaBuffer(Device^.Dma, LongWord(Ring^.Entries) * ChipTransmitBufferDescriptorBytes, 4096,
      DmaShared, Ring^.Descriptors) then
      Exit;
    if not AllocateAlignedDmaBuffer(Device^.Dma, LongWord(Ring^.Entries) * Ring^.SlotBytes, 4096, DmaShared,
      Ring^.Slots) then
      Exit;
  end;
  if not AllocateAlignedDmaBuffer(Device^.Dma, ReceiveRingEntries * ChipReceiveBufferDescriptorBytes, 4096, DmaShared,
    Device^.Receive.Descriptors) then
    Exit;
  for Index := 0 to ReceiveRingEntries - 1 do
  begin
    if not AllocateAlignedDmaBuffer(Device^.Dma, RtkPciRxBufSize, 64, DmaShared, Device^.Receive.Buffers[Index]) then
      Exit;
    WriteReceiveDescriptor(Device, Index);
  end;
  Device^.RingsAllocated := True;
  Result := True;
end;

procedure FreeRings(Device: PAcDevice);
var
  Queue, Index: Integer;
begin
  for Queue := 0 to TransmitQueueCount - 1 do
  begin
    if Device^.Rings[Queue].Descriptors.Address <> nil then
      FreeDmaBuffer(Device^.Rings[Queue].Descriptors);
    if Device^.Rings[Queue].Slots.Address <> nil then
      FreeDmaBuffer(Device^.Rings[Queue].Slots);
  end;
  if Device^.Receive.Descriptors.Address <> nil then
    FreeDmaBuffer(Device^.Receive.Descriptors);
  for Index := 0 to ReceiveRingEntries - 1 do
    if Device^.Receive.Buffers[Index].Address <> nil then
      FreeDmaBuffer(Device^.Receive.Buffers[Index]);
  Device^.RingsAllocated := False;
end;

{ rtw_pci_reset_buf_desc. }
procedure ResetBufferDescriptors(Device: PAcDevice);
var
  Queue, Index: Integer;
  Ring: PAcTransmitRing;
begin
  Write8(Device, RtkPciCtrl + 3, Read8(Device, RtkPciCtrl + 3) or $F7);
  Write32(Device, RtkPciTxbdDesaBcnq, LongWord(Device^.Rings[RtwTxQueueBcn].Descriptors.DeviceAddress));
  { H2C first, then BK, BE, VO, VI, MGMT, HI0 as Linux writes them. }
  for Index := 0 to 6 do
  begin
    case Index of
      0: Queue := RtwTxQueueH2c;
      1: Queue := RtwTxQueueBk;
      2: Queue := RtwTxQueueBe;
      3: Queue := RtwTxQueueVo;
      4: Queue := RtwTxQueueVi;
      5: Queue := RtwTxQueueMgmt;
    else
      Queue := RtwTxQueueHi0;
    end;
    Ring := @Device^.Rings[Queue];
    Ring^.ReadPointer := 0;
    Ring^.WritePointer := 0;
    Ring^.Stopped := False;
    Write16(Device, Ring^.NumberRegister, Ring^.Entries and TrxBdIdxMask);
    Write32(Device, Ring^.AddressRegister, LongWord(Ring^.Descriptors.DeviceAddress));
  end;
  Device^.Receive.ReadPointer := 0;
  Device^.Receive.WritePointer := 0;
  Write16(Device, RtkPciRxbdNumMpduq, ReceiveRingEntries and TrxBdIdxMask);
  Write32(Device, RtkPciRxbdDesaMpduq, LongWord(Device^.Receive.Descriptors.DeviceAddress));
  Write32(Device, RtkPciTxbdRwptrClr, $FFFFFFFF);
  Set32(Device, RtkPciTxbdH2cqCsr, BitClrH2cqHostIdx or BitClrH2cqHwIdx);
end;

procedure SetupHostInterface(Device: PAcDevice);
var
  Index: Integer;
begin
  ResetBufferDescriptors(Device);
  for Index := 0 to ReceiveRingEntries - 1 do
    WriteReceiveDescriptor(Device, Index);
  { rtw_pci_dma_reset. }
  Set32(Device, RtkPciCtrl, BitRstTrxdmaIntf or BitRxTagEn);
  Device^.ReceiveTag := 0;
end;

{ --- Sending ------------------------------------------------------------------ }

function WriteData(Device: PAcDevice; Queue: Integer; var Info: TTransmitInfo; Data: PByte; Size: Integer;
  Kick: Boolean): Boolean;
var
  Ring: PAcTransmitRing;
  Previous: TPriorityLevel;
  Slot, BufferDescriptor: PByte;
  SlotAddress: QWord;
  PacketBlocks: LongWord;
begin
  Result := False;
  Ring := @Device^.Rings[Queue];
  if (Size <= 0) or (LongWord(Size) + ChipTransmitPacketDescriptorBytes > Ring^.SlotBytes) then
    Exit;
  Previous := AcquireSpinLock(Device^.RingLock);
  if Queue = RtwTxQueueBcn then
    Ring^.WritePointer := 0
  else if AvailableDescriptors(Ring^.WritePointer, Ring^.ReadPointer, Ring^.Entries) = 0 then
  begin
    Ring^.Stopped := True;
    Inc(Device^.Traffic.ReportTransmitRefused);
    ReleaseSpinLock(Device^.RingLock, Previous);
    Exit;
  end;
  { rtw_pci_get_tx_qsel. }
  case Queue of
    RtwTxQueueBcn: Info.QueueSelect := TxDescQselBeacon;
    RtwTxQueueH2c: Info.QueueSelect := TxDescQselH2c;
    RtwTxQueueMgmt: Info.QueueSelect := TxDescQselMgmt;
    RtwTxQueueHi0: Info.QueueSelect := TxDescQselHigh;
  end;
  Slot := Ring^.Slots.Address + LongWord(Ring^.WritePointer) * Ring^.SlotBytes;
  SlotAddress := Ring^.Slots.DeviceAddress + LongWord(Ring^.WritePointer) * Ring^.SlotBytes;
  FillTransmitDescriptor(Slot, Info);
  Move(Data^, Slot[ChipTransmitPacketDescriptorBytes], Size);
  BufferDescriptor := Ring^.Descriptors.Address + LongWord(Ring^.WritePointer) * ChipTransmitBufferDescriptorBytes;
  FillChar(BufferDescriptor^, ChipTransmitBufferDescriptorBytes, 0);
  PacketBlocks := (LongWord(Size) + ChipTransmitPacketDescriptorBytes - 1) div 128 + 1;
  if Queue = RtwTxQueueBcn then
    PacketBlocks := PacketBlocks or (1 shl RtkPciTxbdOwnOffset);
  PWord(BufferDescriptor)^ := ChipTransmitPacketDescriptorBytes;
  PWord(BufferDescriptor + 2)^ := Word(PacketBlocks);
  PLongWord(BufferDescriptor + 4)^ := LongWord(SlotAddress);
  PWord(BufferDescriptor + 8)^ := Word(Size);
  PLongWord(BufferDescriptor + 12)^ := LongWord(SlotAddress + ChipTransmitPacketDescriptorBytes);
  FullMemoryBarrier;
  if Queue <> RtwTxQueueBcn then
  begin
    Inc(Ring^.WritePointer);
    if Ring^.WritePointer >= Ring^.Entries then
      Ring^.WritePointer := 0;
    if Kick then
    begin
      { rtw_pci_tx_kick_off_queue: out of deep PS first, unless the
        firmware wakes for TX itself. }
      if (Device^.FirmwareFeatures and FeatureTransmitWake) = 0 then
        LeaveDeepForTransmit(Device);
      Write16(Device, Ring^.IndexRegister, Ring^.WritePointer and TrxBdIdxMask);
    end;
    if AvailableDescriptors(Ring^.WritePointer, Ring^.ReadPointer, Ring^.Entries) < 2 then
      Ring^.Stopped := True;
  end;
  ReleaseSpinLock(Device^.RingLock, Previous);
  Result := True;
end;

function SendFrame(Device: PAcDevice; Queue: Integer; var Info: TTransmitInfo; Frame: PByte; Length: Integer): Boolean;
begin
  Info.PacketSize := Length;
  Info.Offset := ChipTransmitPacketDescriptorBytes;
  Info.LastSegment := True;
  Result := WriteData(Device, Queue, Info, Frame, Length, True);
end;

function WriteReservedPage(Device: PAcDevice; Data: PByte; Size: Integer): Boolean;
var
  Info: TTransmitInfo;
begin
  { rtw_tx_write_data_rsvd_page_get and rtw_tx_rsvd_page_pkt_info_update
    (RSVD_BEACON): the lowest rate of the band, no fallback, the
    hardware's sequence; bmc from the "header" the data begins with. }
  FillChar(Info, SizeOf(Info), 0);
  if Device^.Band = 0 then
  begin
    Info.RateId := RtwRateidB20m;
    Info.Rate := DescRate1m;
  end
  else
  begin
    Info.RateId := RtwRateidG;
    Info.Rate := DescRate6m;
  end;
  Info.UseRate := True;
  Info.DisableRateFallback := True;
  Info.Broadcast := (Size >= 10) and ((Data[4] and 1) <> 0);
  Info.PacketSize := Size;
  Info.Offset := ChipTransmitPacketDescriptorBytes;
  Info.LastSegment := True;
  Info.DisableQueueSelectSequence := True;
  Info.HardwareSequence := True;
  Info.HardwareSequenceSelect := 0;
  Result := WriteData(Device, RtwTxQueueBcn, Info, Data, Size, False);
  if Result then
    Write8(Device, RtkPciTxbdBcnWork, Read8(Device, RtkPciTxbdBcnWork) or BitPciBcnqFlag);
end;

function WriteH2cPacket(Device: PAcDevice; Data: PByte; Size: Integer): Boolean;
var
  Info: TTransmitInfo;
begin
  { rtw_tx_write_data_h2c_get: only the size. }
  FillChar(Info, SizeOf(Info), 0);
  Info.PacketSize := Size;
  Result := WriteData(Device, RtwTxQueueH2c, Info, Data, Size, True);
end;

{ --- Completion and receiving ----------------------------------------------- }

{ rtw_pci_tx_isr. True when a stopped ring has room again. }
function CompleteQueue(Device: PAcDevice; Queue: Integer): Boolean;
var
  Ring: PAcTransmitRing;
  HardwareRead: Word;
begin
  Result := False;
  Ring := @Device^.Rings[Queue];
  AcquireSpinLockAtCurrentLevel(Device^.RingLock);
  HardwareRead := (Read32(Device, Ring^.IndexRegister) shr 16) and TrxBdIdxMask;
  if HardwareRead < Ring^.Entries then
    Ring^.ReadPointer := HardwareRead;
  if Ring^.Stopped and (AvailableDescriptors(Ring^.WritePointer, Ring^.ReadPointer, Ring^.Entries) > 4) then
  begin
    Ring^.Stopped := False;
    Result := True;
  end;
  ReleaseSpinLockAtCurrentLevel(Device^.RingLock);
end;

function HardwareReceiveCount(Device: PAcDevice): Integer;
var
  HardwareWrite: Integer;
begin
  HardwareWrite := (Read32(Device, RtkPciRxbdIdxMpduq) and TrxBdHwIdxMask) shr 16;
  if HardwareWrite >= Device^.Receive.WritePointer then
    Result := HardwareWrite - Device^.Receive.WritePointer
  else
    Result := ReceiveRingEntries - (Device^.Receive.WritePointer - HardwareWrite);
end;

procedure ReceiveFrames(Device: PAcDevice);
var
  Count, Current, Offset: Integer;
  Descriptor, Buffer: PByte;
  TotalSize: Word;
  Status: TReceiveStatus;
begin
  Count := HardwareReceiveCount(Device);
  Current := Device^.Receive.ReadPointer;
  while Count > 0 do
  begin
    Dec(Count);
    { rtw_pci_dma_check. }
    Descriptor := Device^.Receive.Descriptors.Address + Current * ChipReceiveBufferDescriptorBytes;
    TotalSize := PWord(Descriptor + 2)^;
    if TotalSize <> Device^.ReceiveTag then
      Inc(Device^.ReceiveErrors);
    Device^.ReceiveTag := (Device^.ReceiveTag + 1) mod RxTagMax;
    Buffer := Device^.Receive.Buffers[Current].Address;
    if QueryReceiveDescriptor(Buffer, Device^.Efuse.RfeOption, Status) then
    begin
      Offset := ReceiveFrameOffset(Status);
      if Offset + Status.PacketLength <= RtkPciRxBufSize then
      begin
        if Status.IsC2h then
        begin
          Inc(Device^.C2hPackets);
          { struct rtw_c2h_cmd: id, seq, payload; len = size - 2. }
          if (Status.PacketLength >= 2) and Assigned(Device^.C2hHandler) then
            Device^.C2hHandler(Device, Buffer[Offset], Buffer + Offset + 2, Status.PacketLength - 2);
        end
        else
        begin
          Inc(Device^.ReceivedFrames);
          if Assigned(Device^.FrameHandler) then
            Device^.FrameHandler(Device, @Status, Buffer + Offset, Status.PacketLength);
        end;
      end;
    end;
    WriteReceiveDescriptor(Device, Current);
    Inc(Current);
    if Current >= ReceiveRingEntries then
      Current := 0;
  end;
  Device^.Receive.ReadPointer := Current;
  Device^.Receive.WritePointer := Current;
  Write16(Device, RtkPciRxbdIdxMpduq, Current);
end;

procedure ServiceRings(Device: PAcDevice);
var
  Queue: Integer;
  Ready: Boolean;
begin
  if not Device^.RingsAllocated then
    Exit;
  if not TryAcquireSpinLockAtCurrentLevel(Device^.ServiceLock) then
    Exit;
  Ready := False;
  for Queue := 0 to TransmitQueueCount - 1 do
    if (Queue <> RtwTxQueueBcn) and CompleteQueue(Device, Queue) then
      Ready := True;
  if Device^.ReceiveNoAspm then
    LinkPowerSave(Device, False);
  ReceiveFrames(Device);
  if Device^.ReceiveNoAspm then
    LinkPowerSave(Device, True);
  ReleaseSpinLockAtCurrentLevel(Device^.ServiceLock);
  if Ready and Assigned(Device^.TransmitReadyHandler) then
    Device^.TransmitReadyHandler(Device);
end;

{ --- Interrupts ---------------------------------------------------------------- }

procedure DisableInterrupts(Device: PAcDevice);
begin
  Write32(Device, RtkPciHimr0, 0);
  Write32(Device, RtkPciHimr1, 0);
  Write32(Device, RtkPciHimr3, 0);
end;

procedure EnableInterrupts(Device: PAcDevice);
begin
  Write32(Device, RtkPciHimr0, Device^.InterruptMask0);
  Write32(Device, RtkPciHimr1, Device^.InterruptMask1);
  Write32(Device, RtkPciHimr3, Device^.InterruptMask3);
end;

procedure HandleInterrupt(Frame: PTrapFrame; Context: Pointer);
var
  Device: PAcDevice;
begin
  Device := PAcDevice(Context);
  if not Device^.Running then
    Exit;
  DisableInterrupts(Device);
  Inc(Device^.InterruptCount);
  QueueDeferredCall(Device^.ServiceCall);
end;

procedure ServiceDevice(Context: Pointer);
var
  Device: PAcDevice;
  Status0, Status1, Status3: LongWord;
begin
  Device := PAcDevice(Context);
  if not Device^.Running then
    Exit;
  { rtw_pci_irq_recognized. }
  Status0 := Read32(Device, RtkPciHisr0) and Device^.InterruptMask0;
  Status1 := Read32(Device, RtkPciHisr1) and Device^.InterruptMask1;
  Status3 := Read32(Device, RtkPciHisr3) and Device^.InterruptMask3;
  Write32(Device, RtkPciHisr0, Status0);
  Write32(Device, RtkPciHisr1, Status1);
  Write32(Device, RtkPciHisr3, Status3);
  ServiceRings(Device);
  if (Status0 and ImrC2hcmd) <> 0 then
  begin
    { rtw_fw_c2h_cmd_isr. }
    if Read8(Device, RegMcuTstCfg) = ValFwTrigger then
      NoteFirmwareTrigger(Device)
    else
    begin
      { Logged by the worker. }
      AtomicOr(Device^.Recovery.Unhandled, 1);
      if Assigned(Device^.WakeWorkerHandler) then
        Device^.WakeWorkerHandler(Device);
    end;
  end;
  if Device^.Running then
    EnableInterrupts(Device);
end;

procedure PollDevice(Context: Pointer);
var
  Device: PAcDevice;
begin
  Device := PAcDevice(Context);
  if not Device^.Running then
    Exit;
  ServiceRings(Device);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
end;

procedure ConnectInterrupt(Device: PAcDevice);
begin
  { rtw_pci_init. }
  Device^.InterruptMask0 := ImrHighdok or ImrMgntdok or ImrBkdok or ImrBedok or ImrVidok or ImrVodok or ImrRok or
    ImrBcndmaintE or ImrC2hcmd;
  Device^.InterruptMask1 := ImrTxfovw;
  Device^.InterruptMask3 := ImrH2cdok;
  DisableInterrupts(Device);
  Device^.InterruptKind := ConnectPciInterrupt(Device^.Pci, @HandleInterrupt, Device);
  if Device^.InterruptKind = PciInterruptNone then
    SayLine(Device, 'no interrupt: the rings are polled every 20 ms');
end;

procedure DisconnectInterrupt(Device: PAcDevice);
begin
  DisableInterrupts(Device);
  if Device^.InterruptKind <> PciInterruptNone then
    DisconnectPciInterrupt(Device^.Pci, @HandleInterrupt, Device);
  Device^.InterruptKind := PciInterruptNone;
  CancelTimer(Device^.PollTimer);
  CancelDeferredCall(Device^.PollCall);
  CancelDeferredCall(Device^.ServiceCall);
end;

procedure StartHostInterface(Device: PAcDevice);
begin
  Device^.Running := True;
  EnableInterrupts(Device);
  SetTimer(Device^.PollTimer, PollMilliseconds, Device^.PollCall);
end;

procedure StopHostInterface(Device: PAcDevice);
begin
  Device^.Running := False;
  DisableInterrupts(Device);
  CancelTimer(Device^.PollTimer);
  CancelDeferredCall(Device^.PollCall);
  CancelDeferredCall(Device^.ServiceCall);
  { rtw_pci_dma_release. }
  ResetBufferDescriptors(Device);
end;

end.
