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
  The copy engines of ath10k (ce.c, ce.h, pci.c), pure: the rings'
  bookkeeping and descriptors, the host's and the target's copy engine
  configuration and the service to pipe map, as pci.c has them for the
  QCA6174 family (ath10k_pci_override_ce_config applied: copy engine 5
  unused by the host, an output pipe of 2048 bytes for the target, HTT
  received on pipe 1).

  A ring is a power of two of 8-byte descriptors (le32 address, le16
  byte count, le16 flags: bit 0 gather, bit 1 byte swap, bits 15:2 the
  transfer id). The host fills source descriptors at its write index
  and the engine reports the ones done by its read index; for a
  destination ring the host posts buffers at its write index and takes
  the ones the engine filled (a non-zero byte count) at its own index.
}
unit AtherosWireless.CopyEngine;

{$mode objfpc}
{$pointermath on}

interface

const
  CopyEngineDescriptorBytes = 8;
  CopyEngineDescriptorGather = $0001;
  CopyEngineDescriptorByteSwap = $0002;
  CopyEngineDescriptorAlignment = 8;
  CopyEngineSendGather = $00010000;

  { ce_attr flags. }
  CopyEngineAttributeDisableInterrupt = $08;
  CopyEngineAttributePoll = $10;

  PipeDirectionNone = 0;
  PipeDirectionIn = 1;
  PipeDirectionOut = 2;
  PipeDirectionInOut = 3;

  { HTC services (htc.h's SVC(group, index)). }
  ServiceReserved = $0000;
  ServiceReservedControl = $0001;
  ServiceWmiControl = $0100;
  ServiceWmiDataBestEffort = $0101;
  ServiceWmiDataBackground = $0102;
  ServiceWmiDataVideo = $0103;
  ServiceWmiDataVoice = $0104;
  ServiceHttData = $0300;
  ServiceTestRawStreams = $FE00;

  DiagCopyEngine = 7;
  BmiCopyEngineToTarget = 0;
  BmiCopyEngineToHost = 1;
  HttTransmitCopyEngine = 4;
  HostCopyEngineCount = 8;

type
  { ce_attr. }
  TCopyEngineAttributes = record
    Flags: LongWord;
    SourceEntries: LongWord;
    SourceMaximumBytes: LongWord;
    DestinationEntries: LongWord;
  end;

  TCopyEngineRing = record
    Descriptors: PByte;
    DeviceAddress: QWord;
    Count: LongWord;
    Mask: LongWord;
    SoftwareIndex: LongWord;
    WriteIndex: LongWord;
    { Source rings: the engine's read index last read. }
    HardwareIndex: LongWord;
    Contexts: PPointer;
  end;

const
  { pci_host_ce_config_wlan with ath10k_pci_override_ce_config. }
  HostCopyEngineAttributes: array[0..HostCopyEngineCount - 1] of TCopyEngineAttributes = (
    (Flags: 0; SourceEntries: 16; SourceMaximumBytes: 256; DestinationEntries: 0),
    (Flags: 0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 512),
    (Flags: 0; SourceEntries: 0; SourceMaximumBytes: 2048; DestinationEntries: 128),
    (Flags: 0; SourceEntries: 32; SourceMaximumBytes: 2048; DestinationEntries: 0),
    (Flags: CopyEngineAttributeDisableInterrupt; SourceEntries: 8192; SourceMaximumBytes: 256; DestinationEntries: 0),
    (Flags: 0; SourceEntries: 0; SourceMaximumBytes: 0; DestinationEntries: 0),
    (Flags: 0; SourceEntries: 0; SourceMaximumBytes: 0; DestinationEntries: 0),
    (Flags: CopyEngineAttributePoll; SourceEntries: 2; SourceMaximumBytes: 2048; DestinationEntries: 2));

  TargetPipeConfigurationBytes = 7 * 24;
  ServiceMapEntries = 17;
  ServiceMapBytes = ServiceMapEntries * 12;

{ roundup_pow_of_two. }
function RoundUpPowerOfTwo(Value: LongWord): LongWord;
{ CE_RING_DELTA. }
function CopyEngineRingDelta(Mask, FromIndex, ToIndex: LongWord): LongWord;
{ A descriptor's flags field: the transfer id (meta data) and the
  gather and byte swap bits. }
function CopyEngineDescriptorFlags(TransferId: LongWord; Gather, ByteSwap: Boolean): Word;
procedure WriteCopyEngineDescriptor(Descriptor: PByte; Address: LongWord; Bytes: Word; Flags: Word);
function DescriptorAddress(Descriptor: PByte): LongWord;
function DescriptorBytes(Descriptor: PByte): Word;
function DescriptorFlags(Descriptor: PByte): Word;

{ ath10k_ce_init_src_ring/dest_ring's bookkeeping: the descriptors
  cleared, the indices taken from the engine's (ReadIndex, WriteIndex
  as its registers say). }
procedure ResetCopyEngineRing(var Ring: TCopyEngineRing; ReadIndex, WriteIndex: LongWord);
{ _ath10k_ce_send_nolock: False (-ENOSR) when the ring is full; else the
  descriptor is written, Context kept, the write index advanced. The
  register is written unless Gather (UpdateRegister). }
function QueueCopyEngineSource(var Ring: TCopyEngineRing; Context: Pointer; Address: LongWord; Bytes: Word;
  TransferId: LongWord; SendFlags: LongWord; out UpdateRegister: Boolean): Boolean;
{ __ath10k_ce_send_revert's bookkeeping: the last queued descriptor
  taken back. }
procedure RevertCopyEngineSource(var Ring: TCopyEngineRing);
{ The space ath10k_pci_hif_tx_sg checks (CE_RING_DELTA to sw_index - 1). }
function CopyEngineSourceSpace(const Ring: TCopyEngineRing): LongWord;
{ _ath10k_ce_completed_send_next_nolock: HardwareReadIndex is the
  engine's read index (read again only when the cached one is caught
  up: NeedHardwareIndex says so first). }
function NeedHardwareIndex(const Ring: TCopyEngineRing): Boolean;
function CompleteCopyEngineSource(var Ring: TCopyEngineRing; out Context: Pointer): Boolean;
{ __ath10k_ce_rx_post_buf: False (-ENOSPC) when the ring is full. }
function PostCopyEngineDestination(var Ring: TCopyEngineRing; Context: Pointer; Address: LongWord): Boolean;
{ __ath10k_ce_rx_num_free_bufs. }
function CopyEngineFreeDestinations(const Ring: TCopyEngineRing): LongWord;
{ _ath10k_ce_completed_recv_next_nolock: False while the descriptor at
  the software index has no byte count yet. }
function CompleteCopyEngineDestination(var Ring: TCopyEngineRing; out Context: Pointer; out Bytes: LongWord): Boolean;

{ The target's pipe configuration (7 entries of le32 pipenum, pipedir,
  nentries, nbytes_max, flags, reserved) and the service map (17 entries
  of le32 service id, pipedir, pipenum), as init_config writes them. }
procedure BuildTargetPipeConfiguration(Data: PByte);
procedure BuildServiceMap(Data: PByte);
{ ath10k_pci_hif_map_service_to_pipe; False (-ENOENT) unless both
  directions are mapped. }
function MapServiceToPipe(Service: Word; out UplinkPipe, DownlinkPipe: Byte): Boolean;

implementation

uses
  AtherosWireless.Bytes;

type
  TPipeConfiguration = record
    Pipe, Direction, Entries, MaximumBytes, Flags: LongWord;
  end;
  TServiceMapEntry = record
    Service, Direction, Pipe: LongWord;
  end;

const
  TargetPipes: array[0..6] of TPipeConfiguration = (
    (Pipe: 0; Direction: PipeDirectionOut; Entries: 32; MaximumBytes: 256; Flags: 0),
    (Pipe: 1; Direction: PipeDirectionIn; Entries: 32; MaximumBytes: 2048; Flags: 0),
    (Pipe: 2; Direction: PipeDirectionIn; Entries: 64; MaximumBytes: 2048; Flags: 0),
    (Pipe: 3; Direction: PipeDirectionOut; Entries: 32; MaximumBytes: 2048; Flags: 0),
    (Pipe: 4; Direction: PipeDirectionOut; Entries: 256; MaximumBytes: 256; Flags: 0),
    { ath10k_pci_override_ce_config: an output pipe of 2048 bytes. }
    (Pipe: 5; Direction: PipeDirectionOut; Entries: 32; MaximumBytes: 2048; Flags: 0),
    (Pipe: 6; Direction: PipeDirectionInOut; Entries: 32; MaximumBytes: 4096; Flags: 0));

  ServiceMap: array[0..ServiceMapEntries - 1] of TServiceMapEntry = (
    (Service: ServiceWmiDataVoice; Direction: PipeDirectionOut; Pipe: 3),
    (Service: ServiceWmiDataVoice; Direction: PipeDirectionIn; Pipe: 2),
    (Service: ServiceWmiDataBackground; Direction: PipeDirectionOut; Pipe: 3),
    (Service: ServiceWmiDataBackground; Direction: PipeDirectionIn; Pipe: 2),
    (Service: ServiceWmiDataBestEffort; Direction: PipeDirectionOut; Pipe: 3),
    (Service: ServiceWmiDataBestEffort; Direction: PipeDirectionIn; Pipe: 2),
    (Service: ServiceWmiDataVideo; Direction: PipeDirectionOut; Pipe: 3),
    (Service: ServiceWmiDataVideo; Direction: PipeDirectionIn; Pipe: 2),
    (Service: ServiceWmiControl; Direction: PipeDirectionOut; Pipe: 3),
    (Service: ServiceWmiControl; Direction: PipeDirectionIn; Pipe: 2),
    (Service: ServiceReservedControl; Direction: PipeDirectionOut; Pipe: 0),
    (Service: ServiceReservedControl; Direction: PipeDirectionIn; Pipe: 1),
    (Service: ServiceTestRawStreams; Direction: PipeDirectionOut; Pipe: 0),
    (Service: ServiceTestRawStreams; Direction: PipeDirectionIn; Pipe: 1),
    (Service: ServiceHttData; Direction: PipeDirectionOut; Pipe: 4),
    { ath10k_pci_override_ce_config: serv_to_pipe[15].pipenum = 1. }
    (Service: ServiceHttData; Direction: PipeDirectionIn; Pipe: 1),
    (Service: 0; Direction: 0; Pipe: 0));

procedure WriteLe32(Data: PByte; Value: LongWord); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := (Value shr 8) and $FF;
  Data[2] := (Value shr 16) and $FF;
  Data[3] := Value shr 24;
end;

function RoundUpPowerOfTwo(Value: LongWord): LongWord;
begin
  Result := 1;
  while Result < Value do
    Result := Result shl 1;
end;

function CopyEngineRingDelta(Mask, FromIndex, ToIndex: LongWord): LongWord;
begin
  Result := LongWord(LongInt(ToIndex) - LongInt(FromIndex)) and Mask;
end;

function CopyEngineDescriptorFlags(TransferId: LongWord; Gather, ByteSwap: Boolean): Word;
begin
  Result := Word((TransferId shl 2) and $FFFC);
  if Gather then
    Result := Result or CopyEngineDescriptorGather;
  if ByteSwap then
    Result := Result or CopyEngineDescriptorByteSwap;
end;

procedure WriteCopyEngineDescriptor(Descriptor: PByte; Address: LongWord; Bytes: Word; Flags: Word);
begin
  WriteLe32(Descriptor, Address);
  Descriptor[4] := Bytes and $FF;
  Descriptor[5] := Bytes shr 8;
  Descriptor[6] := Flags and $FF;
  Descriptor[7] := Flags shr 8;
end;

function DescriptorAddress(Descriptor: PByte): LongWord;
begin
  Result := LongWord(Descriptor[0]) or (LongWord(Descriptor[1]) shl 8) or (LongWord(Descriptor[2]) shl 16) or
    (LongWord(Descriptor[3]) shl 24);
end;

function DescriptorBytes(Descriptor: PByte): Word;
begin
  Result := Word(Descriptor[4]) or (Word(Descriptor[5]) shl 8);
end;

function DescriptorFlags(Descriptor: PByte): Word;
begin
  Result := Word(Descriptor[6]) or (Word(Descriptor[7]) shl 8);
end;

procedure ResetCopyEngineRing(var Ring: TCopyEngineRing; ReadIndex, WriteIndex: LongWord);
var
  Index: LongWord;
begin
  FillChar(Ring.Descriptors^, Ring.Count * CopyEngineDescriptorBytes, 0);
  Ring.SoftwareIndex := ReadIndex and Ring.Mask;
  Ring.HardwareIndex := Ring.SoftwareIndex;
  Ring.WriteIndex := WriteIndex and Ring.Mask;
  if Ring.Contexts <> nil then
    for Index := 1 to Ring.Count do
      Ring.Contexts[Index - 1] := nil;
end;

function QueueCopyEngineSource(var Ring: TCopyEngineRing; Context: Pointer; Address: LongWord; Bytes: Word;
  TransferId: LongWord; SendFlags: LongWord; out UpdateRegister: Boolean): Boolean;
var
  Gather: Boolean;
begin
  UpdateRegister := False;
  if CopyEngineRingDelta(Ring.Mask, Ring.WriteIndex, Ring.SoftwareIndex + Ring.Mask) = 0 then
    Exit(False);
  Gather := (SendFlags and CopyEngineSendGather) <> 0;
  WriteCopyEngineDescriptor(Ring.Descriptors + Ring.WriteIndex * CopyEngineDescriptorBytes, Address, Bytes,
    CopyEngineDescriptorFlags(TransferId, Gather, False));
  Ring.Contexts[Ring.WriteIndex] := Context;
  Ring.WriteIndex := (Ring.WriteIndex + 1) and Ring.Mask;
  { The WORKAROUND of _ath10k_ce_send_nolock: the index register is
    written with the last item of a gather list only. }
  UpdateRegister := not Gather;
  Result := True;
end;

procedure RevertCopyEngineSource(var Ring: TCopyEngineRing);
begin
  Ring.WriteIndex := (Ring.WriteIndex + Ring.Mask) and Ring.Mask;
  Ring.Contexts[Ring.WriteIndex] := nil;
end;

function CopyEngineSourceSpace(const Ring: TCopyEngineRing): LongWord;
begin
  Result := CopyEngineRingDelta(Ring.Mask, Ring.WriteIndex, Ring.SoftwareIndex + Ring.Mask);
end;

function NeedHardwareIndex(const Ring: TCopyEngineRing): Boolean;
begin
  Result := Ring.HardwareIndex = Ring.SoftwareIndex;
end;

function CompleteCopyEngineSource(var Ring: TCopyEngineRing; out Context: Pointer): Boolean;
var
  Descriptor: PByte;
begin
  Context := nil;
  if Ring.HardwareIndex = Ring.SoftwareIndex then
    Exit(False);
  Context := Ring.Contexts[Ring.SoftwareIndex];
  Ring.Contexts[Ring.SoftwareIndex] := nil;
  Descriptor := Ring.Descriptors + Ring.SoftwareIndex * CopyEngineDescriptorBytes;
  Descriptor[4] := 0;
  Descriptor[5] := 0;
  Ring.SoftwareIndex := (Ring.SoftwareIndex + 1) and Ring.Mask;
  Result := True;
end;

function PostCopyEngineDestination(var Ring: TCopyEngineRing; Context: Pointer; Address: LongWord): Boolean;
var
  Descriptor: PByte;
begin
  if CopyEngineRingDelta(Ring.Mask, Ring.WriteIndex, Ring.SoftwareIndex + Ring.Mask) = 0 then
    Exit(False);
  Descriptor := Ring.Descriptors + Ring.WriteIndex * CopyEngineDescriptorBytes;
  WriteLe32(Descriptor, Address);
  Descriptor[4] := 0;
  Descriptor[5] := 0;
  Ring.Contexts[Ring.WriteIndex] := Context;
  Ring.WriteIndex := (Ring.WriteIndex + 1) and Ring.Mask;
  Result := True;
end;

function CopyEngineFreeDestinations(const Ring: TCopyEngineRing): LongWord;
begin
  Result := CopyEngineRingDelta(Ring.Mask, Ring.WriteIndex, Ring.SoftwareIndex + Ring.Mask);
end;

function CompleteCopyEngineDestination(var Ring: TCopyEngineRing; out Context: Pointer; out Bytes: LongWord): Boolean;
var
  Descriptor: PByte;
begin
  Context := nil;
  Descriptor := Ring.Descriptors + Ring.SoftwareIndex * CopyEngineDescriptorBytes;
  Bytes := DescriptorBytes(Descriptor);
  if Bytes = 0 then
    Exit(False);
  Descriptor[4] := 0;
  Descriptor[5] := 0;
  Context := Ring.Contexts[Ring.SoftwareIndex];
  Ring.Contexts[Ring.SoftwareIndex] := nil;
  Ring.SoftwareIndex := (Ring.SoftwareIndex + 1) and Ring.Mask;
  Result := True;
end;

procedure BuildTargetPipeConfiguration(Data: PByte);
var
  Index: Integer;
begin
  for Index := 0 to High(TargetPipes) do
  begin
    WriteLe32(Data + Index * 24, TargetPipes[Index].Pipe);
    WriteLe32(Data + Index * 24 + 4, TargetPipes[Index].Direction);
    WriteLe32(Data + Index * 24 + 8, TargetPipes[Index].Entries);
    WriteLe32(Data + Index * 24 + 12, TargetPipes[Index].MaximumBytes);
    WriteLe32(Data + Index * 24 + 16, TargetPipes[Index].Flags);
    WriteLe32(Data + Index * 24 + 20, 0);
  end;
end;

procedure BuildServiceMap(Data: PByte);
var
  Index: Integer;
begin
  for Index := 0 to High(ServiceMap) do
  begin
    WriteLe32(Data + Index * 12, ServiceMap[Index].Service);
    WriteLe32(Data + Index * 12 + 4, ServiceMap[Index].Direction);
    WriteLe32(Data + Index * 12 + 8, ServiceMap[Index].Pipe);
  end;
end;

function MapServiceToPipe(Service: Word; out UplinkPipe, DownlinkPipe: Byte): Boolean;
var
  Index: Integer;
  UplinkSet, DownlinkSet: Boolean;
begin
  UplinkPipe := 0;
  DownlinkPipe := 0;
  UplinkSet := False;
  DownlinkSet := False;
  for Index := 0 to High(ServiceMap) do
  begin
    if ServiceMap[Index].Service <> Service then
      Continue;
    case ServiceMap[Index].Direction of
      PipeDirectionIn:
        begin
          DownlinkPipe := ServiceMap[Index].Pipe;
          DownlinkSet := True;
        end;
      PipeDirectionOut:
        begin
          UplinkPipe := ServiceMap[Index].Pipe;
          UplinkSet := True;
        end;
      PipeDirectionInOut:
        begin
          DownlinkPipe := ServiceMap[Index].Pipe;
          UplinkPipe := ServiceMap[Index].Pipe;
          UplinkSet := True;
          DownlinkSet := True;
        end;
    end;
  end;
  Result := UplinkSet and DownlinkSet;
end;

end.
