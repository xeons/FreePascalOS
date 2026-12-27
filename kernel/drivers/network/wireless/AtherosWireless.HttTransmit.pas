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
  HTT's transmit side (htt_tx.c, htt.c): connecting the HTT service,
  its set-up messages (version request and check, the receive ring's
  configuration, A-MPDU and A-MSDU limits), and frames sent as TX_FRM
  (ath10k_htt_tx_32): the 40-byte transmit buffer and the first bytes
  of the frame go on CE4 as a gather list, the firmware fetches the rest
  from the frame's slot, which is the target's until TX_COMPL_IND.
}
unit AtherosWireless.HttTransmit;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

const
  HttVersionMilliseconds = 3000;
  { TARGET_TLV_MGMT_NUM_MSDU_DESC. }
  WmiManagementPendingLimit = 50;

function AllocateHttTransmit(Device: PAtherosDevice): Boolean;
{ Every slot free again (a firmware start). }
procedure ResetHttTransmit(Device: PAtherosDevice);
{ ath10k_htt_connect. }
function HttConnect(Device: PAtherosDevice): Integer;
{ ath10k_htt_setup: VERSION_REQ (3 s), major 2 or 3, RX_RING_CFG,
  AGGR_CFG. }
function HttSetup(Device: PAtherosDevice): Integer;
{ A frame as TX_FRM in Mode (TransmitMode*); Tail more bytes of room
  after it (the CCMP MIC of protected management frames). False: no
  slot or no room on CE4. Dispatch level or below. }
function HttTransmitFrame(Device: PAtherosDevice; Frame: PByte; Length: Integer; Mode: LongWord;
  NoEncrypt: Boolean; Tid: LongWord; Tail: Integer): Boolean;
{ A slot back from the target (TX_COMPL_IND, MGMT_TX_COMPL_IND). }
procedure CompleteTransmit(Device: PAtherosDevice; MsduId: LongWord; Acknowledged: Boolean);
{ ath10k_htt_mgmt_tx (HTT before 3.0): the frame from a slot, its
  first 32 bytes and its address in an HTT MGMT_TX message through HTC;
  Tail more bytes of room after it. MGMT_TX_COMPL_IND frees the slot. }
function HttTransmitManagement(Device: PAtherosDevice; Frame: PByte; Length: Integer; Tail: Integer): Boolean;
{ A transmit slot (its msdu id; -1 when none is free) and its memory.
  ClaimManagementSlot: for a frame WMI sends by reference, at most
  WmiManagementPendingLimit at once; CompleteTransmit frees it. }
function ClaimTransmitSlot(Device: PAtherosDevice; out Buffer: PByte; out BusAddress: LongWord): Integer;
function ClaimManagementSlot(Device: PAtherosDevice; out Buffer: PByte; out BusAddress: LongWord): Integer;

implementation

uses
  AtherosWireless.Bytes,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Kernel.Threads,
  Io.Dma,
  Wireless.Devices,
  AtherosWireless.CopyEngine,
  AtherosWireless.Pipes,
  AtherosWireless.Htc,
  AtherosWireless.HtcFrames,
  AtherosWireless.HttMessages,
  AtherosWireless.HttEvents;

const
  ErrorBusy = -16;
  ErrorTimedOut = -110;
  ErrorNotSupported = -95;
  SlotsPerChunk = 16;

function SlotAddress(Device: PAtherosDevice; Slot: Integer): PByte; inline;
begin
  Result := Device^.TransmitMemory[Slot div SlotsPerChunk].Address + (Slot mod SlotsPerChunk) * TransmitSlotBytes;
end;

function SlotBusAddress(Device: PAtherosDevice; Slot: Integer): LongWord; inline;
begin
  Result := LongWord(Device^.TransmitMemory[Slot div SlotsPerChunk].DeviceAddress) +
    LongWord(Slot mod SlotsPerChunk) * TransmitSlotBytes;
end;

function AllocateHttTransmit(Device: PAtherosDevice): Boolean;
var
  Chunk: Integer;
begin
  Result := False;
  for Chunk := 0 to TransmitSlotCount div SlotsPerChunk - 1 do
    if not AllocateDmaBuffer(Device^.Dma, SlotsPerChunk * TransmitSlotBytes, DmaShared,
      Device^.TransmitMemory[Chunk]) then
      Exit;
  if not AllocateDmaBuffer(Device^.Dma, ControlSlotCount * ControlSlotBytes, DmaShared, Device^.ControlMemory) then
    Exit;
  ResetHttTransmit(Device);
  Result := True;
end;

procedure ResetHttTransmit(Device: PAtherosDevice);
var
  Index: Integer;
begin
  for Index := 0 to TransmitSlotCount - 1 do
    Device^.TransmitBusy[Index] := False;
  for Index := 0 to ControlSlotCount - 1 do
    Device^.ControlBusy[Index] := False;
  for Index := 0 to TransmitSlotCount - 1 do
    Device^.ManagementSlot[Index] := False;
  Device^.ManagementPending := 0;
  Device^.TransmitFree := TransmitSlotCount;
  Device^.TransmitBlocked := False;
end;

function HttConnect(Device: PAtherosDevice): Integer;
var
  Endpoint: Integer;
begin
  Result := HtcConnectService(Device, ServiceHttData, @HttMessageReceived, Endpoint);
  if Result = 0 then
    Device^.HttEndpoint := Endpoint;
end;

{ An HTT message through HTC (ath10k_htc_send on the HTT endpoint) from
  a control slot, which the CE4 completion frees. }
function SendControl(Device: PAtherosDevice; Message: PByte; Length: Integer): Integer;
var
  Slot, Index: Integer;
  Buffer: PByte;
  PreviousLevel: TPriorityLevel;
begin
  if Length + HtcHeaderBytes > ControlSlotBytes then
    Exit(ErrorNotSupported);
  { CE4 runs without interrupts: its completions are reaped here, as
    ath10k_pci_htt_htc_rx_cb does whenever CE1 is serviced. }
  CheckSendCompletions(Device, HttTransmitCopyEngine, True);
  Slot := -1;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  for Index := 0 to ControlSlotCount - 1 do
    if (Slot < 0) and not Device^.ControlBusy[Index] then
    begin
      Slot := Index;
      Device^.ControlBusy[Index] := True;
    end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
  if Slot < 0 then
    Exit(ErrorBusy);
  Buffer := Device^.ControlMemory.Address + Slot * ControlSlotBytes;
  Move(Message^, Buffer[HtcHeaderBytes], Length);
  Result := HtcSendInPlace(Device, Device^.HttEndpoint, Buffer,
    LongWord(Device^.ControlMemory.DeviceAddress) + LongWord(Slot * ControlSlotBytes), Length,
    Pointer(PtrUInt(ControlContext + LongWord(Slot))));
  if Result <> 0 then
    Device^.ControlBusy[Slot] := False;
end;

function HttSetup(Device: PAtherosDevice): Integer;
var
  Message: array[0..63] of Byte;
  FirmwareIndex: LongWord;
begin
  ResetEvent(Device^.HttVersionDone);
  Result := SendControl(Device, @Message[0], BuildVersionRequest(@Message[0]));
  if Result <> 0 then
    Exit;
  if WaitForEventWithOptions(Device^.HttVersionDone, HttVersionMilliseconds, False) <> WaitSignaled then
    Exit(ErrorTimedOut);
  { ath10k_htt_verify_version. }
  if (Device^.HttMajor <> 2) and (Device^.HttMajor <> 3) then
    Exit(ErrorNotSupported);
  { No FRAG_DESC_BANK_CFG: continuous_frag_desc is off for these chips. }
  FirmwareIndex := PLongWord(Device^.AllocationIndexMemory.Address)^;
  Result := SendControl(Device, @Message[0], BuildReceiveRingConfiguration(@Message[0],
    LongWord(Device^.AllocationIndexMemory.DeviceAddress), LongWord(Device^.RingMemory.DeviceAddress), HttRingSize,
    Word(FirmwareIndex)));
  if Result <> 0 then
    Exit;
  Result := SendControl(Device, @Message[0], BuildAggregationConfiguration(@Message[0], HttMaximumAmpdu,
    HttMaximumAmsdu));
end;

{ ath10k_htt_tx_alloc_msdu_id (idr_alloc: the lowest free id); for
  WMI's frames also the mgmt_pending_tx limit. }
function ClaimSlot(Device: PAtherosDevice; Management: Boolean; out Buffer: PByte; out BusAddress: LongWord): Integer;
var
  Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  Result := -1;
  Buffer := nil;
  BusAddress := 0;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  if (Device^.TransmitFree > 0) and not (Management and (Device^.ManagementPending >= WmiManagementPendingLimit)) then
    for Index := 0 to TransmitSlotCount - 1 do
      if (Result < 0) and not Device^.TransmitBusy[Index] then
      begin
        Result := Index;
        Device^.TransmitBusy[Index] := True;
        Dec(Device^.TransmitFree);
        if Management then
        begin
          Device^.ManagementSlot[Index] := True;
          Inc(Device^.ManagementPending);
        end;
      end;
  if (Result < 0) and not Management then
    Device^.TransmitBlocked := True;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
  if Result >= 0 then
  begin
    Buffer := SlotAddress(Device, Result);
    BusAddress := SlotBusAddress(Device, Result);
  end;
end;

function ClaimTransmitSlot(Device: PAtherosDevice; out Buffer: PByte; out BusAddress: LongWord): Integer;
begin
  Result := ClaimSlot(Device, False, Buffer, BusAddress);
end;

function ClaimManagementSlot(Device: PAtherosDevice; out Buffer: PByte; out BusAddress: LongWord): Integer;
begin
  Result := ClaimSlot(Device, True, Buffer, BusAddress);
end;

procedure ReleaseSlot(Device: PAtherosDevice; Slot: Integer);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  Device^.TransmitBusy[Slot] := False;
  Inc(Device^.TransmitFree);
  Device^.TransmitBlocked := True;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function HttTransmitFrame(Device: PAtherosDevice; Frame: PByte; Length: Integer; Mode: LongWord;
  NoEncrypt: Boolean; Tid: LongWord; Tail: Integer): Boolean;
var
  Slot: Integer;
  Buffer: PByte;
  BusAddress: LongWord;
  Description: TTransmitDescription;
  Items: array[0..1] of TPipeItem;
begin
  if (Length <= 0) or (Length + Tail > TransmitSlotBytes - TransmitFrameOffset) or (Device^.HttEndpoint < 0) then
    Exit(False);
  Slot := ClaimTransmitSlot(Device, Buffer, BusAddress);
  if Slot < 0 then
    Exit(False);
  Move(Frame^, Buffer[TransmitFrameOffset], Length);
  FillChar(Description, SizeOf(Description), 0);
  { ath10k_htt_tx_32 takes the prefetch before the MIC room is added. }
  Description.PrefetchLength := PrefetchLength(Length);
  if Tail > 0 then
    FillChar(Buffer[TransmitFrameOffset + Length], Tail, 0);
  Inc(Length, Tail);
  Description.Endpoint := Device^.HttEndpoint;
  Description.Mode := Mode;
  Description.NoEncrypt := NoEncrypt;
  Description.VdevId := Device^.VdevId;
  Description.Tid := Tid;
  Description.FrameLength := Length;
  Description.MsduId := Slot;
  Description.FrameAddress := SlotBusAddress(Device, Slot) + TransmitFrameOffset;
  Description.BufferAddress := SlotBusAddress(Device, Slot);
  Description.HasFrequency := (Device^.HttMajor >= 3) and (Device^.HttMinor >= 4);
  Description.Frequency := 0;
  BuildTransmitBuffer(Buffer, Description);
  { Both items without a transfer context: the slot waits for HTT's
    completion, not CE4's. }
  Items[0].Context := nil;
  Items[0].Address := Description.BufferAddress + HttTransmitHeaderOffset;
  Items[0].Length := HttTransmitHeaderBytes;
  Items[0].TransferId := 0;
  Items[1].Context := nil;
  Items[1].Address := Description.FrameAddress;
  Items[1].Length := Description.PrefetchLength;
  Items[1].TransferId := 0;
  Result := SendItems(Device, Device^.Endpoints[Device^.HttEndpoint].UplinkPipe, Items, 2);
  if Result then
    Inc(Device^.TransmitFrames)
  else
    ReleaseSlot(Device, Slot);
end;

function HttTransmitManagement(Device: PAtherosDevice; Frame: PByte; Length: Integer; Tail: Integer): Boolean;
var
  Slot: Integer;
  Buffer: PByte;
  BusAddress: LongWord;
  Message: array[0..HttManagementTransmitBytes - 1] of Byte;
begin
  if (Length <= 0) or (Length + Tail > TransmitSlotBytes - TransmitFrameOffset) or (Device^.HttEndpoint < 0) then
    Exit(False);
  Slot := ClaimTransmitSlot(Device, Buffer, BusAddress);
  if Slot < 0 then
    Exit(False);
  Move(Frame^, Buffer[TransmitFrameOffset], Length);
  if Tail > 0 then
    FillChar(Buffer[TransmitFrameOffset + Length], Tail, 0);
  Inc(Length, Tail);
  BuildManagementTransmit(@Message[0], BusAddress + TransmitFrameOffset, Slot, Length, Device^.VdevId,
    Buffer + TransmitFrameOffset);
  Result := SendControl(Device, @Message[0], HttManagementTransmitBytes) = 0;
  if Result then
    Inc(Device^.TransmitFrames)
  else
    ReleaseSlot(Device, Slot);
end;

procedure CompleteTransmit(Device: PAtherosDevice; MsduId: LongWord; Acknowledged: Boolean);
var
  Wake: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  if MsduId >= TransmitSlotCount then
    Exit;
  Wake := False;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  if Device^.TransmitBusy[MsduId] then
  begin
    Device^.TransmitBusy[MsduId] := False;
    if Device^.ManagementSlot[MsduId] then
    begin
      Device^.ManagementSlot[MsduId] := False;
      Dec(Device^.ManagementPending);
    end;
    Inc(Device^.TransmitFree);
    Wake := Device^.TransmitBlocked;
    Device^.TransmitBlocked := False;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
  if Acknowledged then
    Inc(Device^.TransmitAcknowledged)
  else
    Inc(Device^.TransmitFailed);
  if Wake and (Device^.Wireless <> nil) then
    WirelessTransmitReady(Device^.Wireless);
end;

end.
