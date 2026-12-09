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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The WFDMA rings of mt76 (dma.c: mt76_dma_alloc_queue,
  mt76_dma_queue_reset, mt76_dma_add_buf, mt76_dma_add_rx_buf,
  mt76_dma_kick_queue, mt76_dma_tx_cleanup, mt76_dma_dequeue).

  A ring is an array of 16-byte descriptors (buf0, ctrl, buf1, info)
  in DMA memory and four registers (the descriptors' base, their
  number, the host's index and the device's index). A descriptor's
  ctrl holds the buffer length (SD_LEN0, bits 29-16), "last segment"
  (bit 30) and DMA_DONE (bit 31), which the device sets when it has
  sent or filled the buffer.

    - transmit rings: each slot has a buffer of its own the message is
      copied into (the firmware's chunks, MCU commands, the data path's
      TXD and TXP); the host moves its index past what it queued, the
      device moves its own past what it has read, and those slots are
      free again;
    - receive rings: every descriptor but one holds an empty buffer;
      the host takes the filled ones in order (DMA_DONE), and gives the
      buffer back at the head.

  The registers are written here; nothing else of the chip is touched.
}
unit MediatekWireless.Rings;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.SpinLock,
  Io.Dma;

const
  MaximumRingEntries = 256;
  RingRegisterBytes = $10;
  DescriptorBytes = 16;
  DescriptorLengthShift = 16;
  DescriptorLengthMask = $3FFF;
  DescriptorLastSegment0 = $40000000;
  DescriptorDmaDone = $80000000;

type
  PMediatekRing = ^TMediatekRing;
  TMediatekRing = record
    Registers: PByte;
    Descriptors: TDmaBuffer;
    Count: Integer;
    Head: Integer;
    Tail: Integer;
    Queued: Integer;
    BufferBytes: Integer;
    Receive: Boolean;
    { Packets taken from a receive ring (diagnostics: which event ring
      the firmware uses before and after the download). }
    Packets: LongWord;
    Buffers: array[0..MaximumRingEntries - 1] of TDmaBuffer;
    Lock: TSpinLock;
  end;

{ Allocates Count descriptors and a buffer of BufferBytes for each, for
  the ring whose registers are at Registers (the BAR's mapping plus the
  ring's base); then resets it. }
function AllocateRing(var Ring: TMediatekRing; constref Attributes: TDmaAttributes; Registers: PByte;
  Count, BufferBytes: Integer; Receive: Boolean): Boolean;
procedure FreeRing(var Ring: TMediatekRing; constref Attributes: TDmaAttributes);
{ mt76_dma_queue_reset: every descriptor marked done, both indexes 0,
  the base and number written; a receive ring is then filled. }
procedure ResetRing(var Ring: TMediatekRing);

{ Copies Length bytes into the next slot and kicks the ring; False if
  the ring is full or the message too long. The caller holds Lock. }
function QueueTransmit(var Ring: TMediatekRing; Data: PByte; Length: Integer): Boolean;
{ Queues a buffer the caller owns (DeviceAddress, Length) instead. }
function QueueTransmitAddress(var Ring: TMediatekRing; DeviceAddress: QWord; Length: Integer): Boolean;
{ The next free slot's buffer, to build a message in place, then
  CommitTransmit(Length); nil if the ring is full. }
function NextTransmitBuffer(var Ring: TMediatekRing): PByte;
procedure CommitTransmit(var Ring: TMediatekRing; Length: Integer);
{ mt76_dma_tx_cleanup: frees the slots the device has read. Returns how
  many. The caller holds Lock. }
function CleanTransmitRing(var Ring: TMediatekRing): Integer;
function TransmitRingFree(const Ring: TMediatekRing): Integer;

{ The oldest filled receive buffer: its data, length and whether more
  segments of the same packet follow; False if none. Then
  ReturnReceived gives the buffer back to the device. The caller holds
  Lock. }
function TakeReceived(var Ring: TMediatekRing; out Data: PByte; out Length: Integer; out More: Boolean): Boolean;
procedure ReturnReceived(var Ring: TMediatekRing);

{ The device's index (dma_idx). }
function RingDeviceIndex(const Ring: TMediatekRing): LongWord;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Kernel.PriorityLevel;

const
  RegisterBase = 0;
  RegisterCount = 4;
  RegisterHostIndex = 8;
  RegisterDeviceIndex = 12;

procedure WriteRingRegister(const Ring: TMediatekRing; Offset, Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Ring.Registers + Offset)^ := Value;
end;

function ReadRingRegister(const Ring: TMediatekRing; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Ring.Registers + Offset)^;
  FullMemoryBarrier;
end;

function Descriptor(const Ring: TMediatekRing; Index: Integer): PLongWord;
begin
  Result := PLongWord(Ring.Descriptors.Address + Index * DescriptorBytes);
end;

function RingDeviceIndex(const Ring: TMediatekRing): LongWord;
begin
  Result := ReadRingRegister(Ring, RegisterDeviceIndex);
end;

function AllocateRing(var Ring: TMediatekRing; constref Attributes: TDmaAttributes; Registers: PByte;
  Count, BufferBytes: Integer; Receive: Boolean): Boolean;
var
  Index: Integer;
begin
  Result := False;
  if (Count < 2) or (Count > MaximumRingEntries) then
    Exit;
  InitializeSpinLock(Ring.Lock);
  Ring.Registers := Registers;
  Ring.Count := Count;
  Ring.BufferBytes := BufferBytes;
  Ring.Receive := Receive;
  if not AllocateDmaBuffer(Attributes, Count * DescriptorBytes, DmaShared, Ring.Descriptors) then
    Exit;
  { 0: the caller queues buffers of its own (QueueTransmitAddress). }
  if BufferBytes > 0 then
    for Index := 0 to Count - 1 do
      if not AllocateDmaBuffer(Attributes, BufferBytes, DmaShared, Ring.Buffers[Index]) then
        Exit;
  ResetRing(Ring);
  Result := True;
end;

procedure FreeRing(var Ring: TMediatekRing; constref Attributes: TDmaAttributes);
var
  Index: Integer;
begin
  for Index := 0 to Ring.Count - 1 do
    if Ring.Buffers[Index].Address <> nil then
      FreeDmaBuffer(Ring.Buffers[Index]);
  if Ring.Descriptors.Address <> nil then
    FreeDmaBuffer(Ring.Descriptors);
  Ring.Count := 0;
end;

procedure ArmReceive(var Ring: TMediatekRing; Index: Integer);
var
  Entry: PLongWord;
begin
  Entry := Descriptor(Ring, Index);
  Entry[0] := LongWord(Ring.Buffers[Index].DeviceAddress);
  { buf1: the address's bits 35-32 (MT_DMA_CTL_SDP0_H). }
  Entry[2] := LongWord(Ring.Buffers[Index].DeviceAddress shr 32) and $0F;
  Entry[3] := 0;
  FullMemoryBarrier;
  Entry[1] := (LongWord(Ring.BufferBytes) and DescriptorLengthMask) shl DescriptorLengthShift;
end;

procedure ResetRing(var Ring: TMediatekRing);
var
  Index: Integer;
begin
  for Index := 0 to Ring.Count - 1 do
    Descriptor(Ring, Index)[1] := DescriptorDmaDone;
  WriteRingRegister(Ring, RegisterHostIndex, 0);
  WriteRingRegister(Ring, RegisterDeviceIndex, 0);
  { mt76_dma_sync_idx. }
  WriteRingRegister(Ring, RegisterCount, Ring.Count);
  WriteRingRegister(Ring, RegisterBase, LongWord(Ring.Descriptors.DeviceAddress));
  Ring.Head := ReadRingRegister(Ring, RegisterDeviceIndex);
  if Ring.Head >= Ring.Count then
    Ring.Head := 0;
  Ring.Tail := Ring.Head;
  Ring.Queued := 0;
  if not Ring.Receive then
    Exit;
  { mt76_dma_rx_fill: all but one. }
  while Ring.Queued < Ring.Count - 1 do
  begin
    ArmReceive(Ring, Ring.Head);
    Ring.Head := (Ring.Head + 1) mod Ring.Count;
    Inc(Ring.Queued);
  end;
  WriteRingRegister(Ring, RegisterHostIndex, Ring.Head);
end;

function TransmitRingFree(const Ring: TMediatekRing): Integer;
begin
  Result := Ring.Count - 1 - Ring.Queued;
end;

function NextTransmitBuffer(var Ring: TMediatekRing): PByte;
begin
  if Ring.Queued + 1 >= Ring.Count - 1 then
    Exit(nil);
  Result := Ring.Buffers[Ring.Head].Address;
end;

procedure WriteTransmitDescriptor(var Ring: TMediatekRing; DeviceAddress: QWord; Length: Integer);
var
  Entry: PLongWord;
begin
  Entry := Descriptor(Ring, Ring.Head);
  Entry[0] := LongWord(DeviceAddress);
  Entry[2] := 0;
  { info: MT_DMA_CTL_SDP0_H. }
  Entry[3] := LongWord(DeviceAddress shr 32) and $0F;
  FullMemoryBarrier;
  Entry[1] := ((LongWord(Length) and DescriptorLengthMask) shl DescriptorLengthShift) or DescriptorLastSegment0;
  Ring.Head := (Ring.Head + 1) mod Ring.Count;
  Inc(Ring.Queued);
  { mt76_dma_kick_queue. }
  WriteRingRegister(Ring, RegisterHostIndex, Ring.Head);
end;

procedure CommitTransmit(var Ring: TMediatekRing; Length: Integer);
begin
  WriteTransmitDescriptor(Ring, Ring.Buffers[Ring.Head].DeviceAddress, Length);
end;

function QueueTransmit(var Ring: TMediatekRing; Data: PByte; Length: Integer): Boolean;
var
  Target: PByte;
begin
  Result := False;
  if (Length <= 0) or (Length > Ring.BufferBytes) or (Length > DescriptorLengthMask) then
    Exit;
  Target := NextTransmitBuffer(Ring);
  if Target = nil then
    Exit;
  MoveMemory(Target, Data, Length);
  CommitTransmit(Ring, Length);
  Result := True;
end;

function QueueTransmitAddress(var Ring: TMediatekRing; DeviceAddress: QWord; Length: Integer): Boolean;
begin
  Result := False;
  if (Length <= 0) or (Length > DescriptorLengthMask) or (Ring.Queued + 1 >= Ring.Count - 1) then
    Exit;
  WriteTransmitDescriptor(Ring, DeviceAddress, Length);
  Result := True;
end;

function CleanTransmitRing(var Ring: TMediatekRing): Integer;
var
  Last: LongWord;
begin
  Result := 0;
  Last := RingDeviceIndex(Ring);
  if Last >= LongWord(Ring.Count) then
    Exit;
  while (Ring.Queued > 0) and (LongWord(Ring.Tail) <> Last) do
  begin
    Ring.Tail := (Ring.Tail + 1) mod Ring.Count;
    Dec(Ring.Queued);
    Inc(Result);
  end;
end;

function TakeReceived(var Ring: TMediatekRing; out Data: PByte; out Length: Integer; out More: Boolean): Boolean;
var
  Control: LongWord;
begin
  Data := nil;
  Length := 0;
  More := False;
  Result := False;
  if Ring.Queued = 0 then
    Exit;
  Control := Descriptor(Ring, Ring.Tail)[1];
  if (Control and DescriptorDmaDone) = 0 then
    Exit;
  FullMemoryBarrier;
  Length := (Control shr DescriptorLengthShift) and DescriptorLengthMask;
  if Length > Ring.BufferBytes then
    Length := Ring.BufferBytes;
  More := (Control and DescriptorLastSegment0) = 0;
  Data := Ring.Buffers[Ring.Tail].Address;
  Result := True;
end;

procedure ReturnReceived(var Ring: TMediatekRing);
var
  Spare: TDmaBuffer;
begin
  { The buffer just read moves to the head's descriptor (whose own
    buffer, the spare, takes the tail's place). }
  Spare := Ring.Buffers[Ring.Head];
  Ring.Buffers[Ring.Head] := Ring.Buffers[Ring.Tail];
  Ring.Buffers[Ring.Tail] := Spare;
  Descriptor(Ring, Ring.Tail)[1] := 0;
  ArmReceive(Ring, Ring.Head);
  Ring.Tail := (Ring.Tail + 1) mod Ring.Count;
  Ring.Head := (Ring.Head + 1) mod Ring.Count;
  WriteRingRegister(Ring, RegisterHostIndex, Ring.Head);
end;

end.
