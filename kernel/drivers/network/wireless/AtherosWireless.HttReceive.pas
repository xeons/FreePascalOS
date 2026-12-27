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
  HTT's receive side (htt_rx.c): the MSDUs of an RX_IND taken in ring
  order (AtherosWireless.HttReceiveRing) or of an in-order indication by
  address (pop_paddr32_list), chained and offloaded ones, and the frames
  made of them for the 802.11 layer (ath10k_htt_rx_h_mpdu and its
  undecap).
}
unit AtherosWireless.HttReceive;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

{ ath10k_htt_rx_handle_amsdu: one MPDU of an RX_IND from the ring. }
function HandleAmsdu(Device: PAtherosDevice): Integer;
{ ath10k_htt_rx_in_ord_ind (the message from its type byte). }
procedure HandleInOrder(Device: PAtherosDevice; Data: PByte; Length: Integer);

implementation

uses
  AtherosWireless.Bytes,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Wireless.Adapters,
  Wireless.Devices,
  AtherosWireless.ReceiveDescriptors,
  AtherosWireless.HttReceiveRing,
  AtherosWireless.HttMessages,
  AtherosWireless.StationEvents,
  AtherosWireless.FirmwareFile,
  Debug.Output;

const
  { sizeof(struct htt_rx_offload_msdu). }
  OffloadHeaderBytes = 7;
  FrameProtectedHigh = $40;

function ReceiveFrequency(Device: PAtherosDevice): LongWord;
begin
  { ath10k_htt_rx_h_channel: the scan's channel, else the vdev's. }
  Result := 0;
  if (Device^.ScanState in [ScanRunning, ScanAborting]) and (Device^.ScanFrequency <> 0) then
    Result := Device^.ScanFrequency
  else if Device^.VdevStarted then
    Result := Device^.Frequency;
end;

{ A receive drop in the log, at most one every 10 s: why, a value (the
  attention flags or the encrypt type) and the drops so far. }
procedure NoteReceiveDrop(Device: PAtherosDevice; Reason: PChar; Value: LongWord);
begin
  if not LogDue(Device^.RxDropLogged) then
    Exit;
  SayDevice(Device, 'rx dropped: ');
  DebugWrite(Reason);
  DebugWrite(' 0x');
  DebugWriteHex(Value, 8);
  DebugWrite(' (');
  DebugWriteDecimal(Device^.RxDropped);
  DebugWrite(' dropped, ');
  DebugWriteDecimal(Device^.RxNotDecrypted);
  DebugWrite(' not decrypted, ');
  DebugWriteDecimal(Device^.RxFrames);
  DebugWrite(' handed on so far)');
  SayEnd;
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
    Inc(Device^.RxMalformed, List.Count);
    NoteReceiveDrop(Device, 'no channel yet, attention', DescriptorAttention(Last));
    Exit;
  end;
  if not ValidAmsdu(First) then
  begin
    Inc(Device^.RxDropped, List.Count);
    Inc(Device^.RxMalformed, List.Count);
    NoteReceiveDrop(Device, 'invalid A-MSDU, msdu_end', DescriptorMsduEnd(First));
    Exit;
  end;
  DescribeMpdu(First, Last, KeepCryptoHeader,
    HasFeature(Device^.Firmware, FeatureNoNativeWifiFourAddressPadding), Mpdu);
  { RX_FLAG_FAILED_FCS_CRC frames and management frames (WMI brings
    those; HTT's are for monitors only) do not reach mac80211's station. }
  if Mpdu.FcsError or Mpdu.Management then
  begin
    Inc(Device^.RxDropped, List.Count);
    if Mpdu.FcsError then
      Inc(Device^.RxBadCrc, List.Count)
    else
      Inc(Device^.RxManagement, List.Count);
    Exit;
  end;
  { Handed on as Linux does; the layer drops them. }
  if not Mpdu.Decrypted and (Mpdu.EncryptType <> EncryptNone) then
  begin
    Inc(Device^.RxNotDecrypted, List.Count);
    NoteReceiveDrop(Device, 'not decrypted (the layer drops it), attention', DescriptorAttention(Last));
  end;
  if Mpdu.TkipMicError then
    Inc(Device^.RxBadMic, List.Count);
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
      Inc(Device^.RxMalformed);
      NoteReceiveDrop(Device, 'undecap refused, decap format and encrypt type',
        (DescriptorDecapFormat(Descriptor) shl 8) or Mpdu.EncryptType);
      Continue;
    end;
    if (Device^.RxFrame[4] and 1) <> 0 then
      Inc(Device^.RxGroupData)
    else
      Inc(Device^.RxUnicastData);
    Info.Flags := ReceiveFlagsOf(Mpdu, Index);
    Info.MicBytes := 0;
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
