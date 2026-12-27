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
  The target's HTT messages (ath10k_htt_t2h_msg_handler): the version,
  receive indications (in ring order and in order), peer map and unmap
  (ath10k_peer_map_event, ath10k_peer_unmap_event), transmit
  completions and the security indication that ends a key install.
}
unit AtherosWireless.HttEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types,
  AtherosWireless.WmiConstants;

{ The HTT endpoint's messages (dispatch level). }
procedure HttMessageReceived(Device: PAtherosDevice; Data: PByte; Length: Integer);
{ The peer with a vdev and address; -1 if none. The peer lock held. }
function FindPeer(Device: PAtherosDevice; VdevId: LongWord; const Address: TWmiAddressBytes): Integer;

implementation

uses
  AtherosWireless.Bytes,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Events,
  Debug.Output,
  AtherosWireless.ReceiveDescriptors,
  AtherosWireless.HttMessages,
  AtherosWireless.HttReceive,
  AtherosWireless.HttReceiveRing,
  AtherosWireless.HttTransmit;

function FindPeer(Device: PAtherosDevice; VdevId: LongWord; const Address: TWmiAddressBytes): Integer;
var
  Index, Position: Integer;
  Same: Boolean;
begin
  for Index := 0 to MaximumPeers - 1 do
    if Device^.Peers[Index].Used and (Device^.Peers[Index].VdevId = VdevId) then
    begin
      Same := True;
      for Position := 0 to 5 do
        if Device^.Peers[Index].Address[Position] <> Address[Position] then
          Same := False;
      if Same then
        Exit(Index);
    end;
  Result := -1;
end;

{ ath10k_peer_map_event. }
procedure PeerMapped(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  Address: TWmiAddressBytes;
  VdevId: Byte;
  PeerId: Word;
  Slot, Index: Integer;
  PreviousLevel: TPriorityLevel;
begin
  { htt_rx_peer_map: vdev_id, le16 peer_id, addr[6]. }
  if Length < 10 then
    Exit;
  VdevId := Data[1];
  PeerId := ReadLe16(Data + 2);
  Move(Data[4], Address[0], 6);
  PreviousLevel := AcquireSpinLock(Device^.PeerLock);
  Slot := FindPeer(Device, VdevId, Address);
  if Slot < 0 then
  begin
    Index := 0;
    while (Index < MaximumPeers) and Device^.Peers[Index].Used do
      Inc(Index);
    if Index < MaximumPeers then
    begin
      Slot := Index;
      FillChar(Device^.Peers[Slot], SizeOf(TAtherosPeer), 0);
      Device^.Peers[Slot].Used := True;
      Device^.Peers[Slot].VdevId := VdevId;
      Device^.Peers[Slot].Address := Address;
      for Index := 0 to MaximumPeerIds - 1 do
        Device^.Peers[Slot].PeerIds[Index] := -1;
    end;
  end;
  if Slot >= 0 then
    for Index := 0 to MaximumPeerIds - 1 do
      if Device^.Peers[Slot].PeerIds[Index] = -1 then
      begin
        Device^.Peers[Slot].PeerIds[Index] := PeerId;
        Break;
      end;
  ReleaseSpinLock(Device^.PeerLock, PreviousLevel);
  SignalEvent(Device^.PeerMapped);
end;

{ ath10k_peer_unmap_event: the peer goes with its last id. }
procedure PeerUnmapped(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  PeerId: Word;
  Slot, Index: Integer;
  Remaining: Boolean;
  PreviousLevel: TPriorityLevel;
begin
  if Length < 4 then
    Exit;
  PeerId := ReadLe16(Data + 2);
  PreviousLevel := AcquireSpinLock(Device^.PeerLock);
  for Slot := 0 to MaximumPeers - 1 do
    if Device^.Peers[Slot].Used then
    begin
      Remaining := False;
      for Index := 0 to MaximumPeerIds - 1 do
      begin
        if Device^.Peers[Slot].PeerIds[Index] = PeerId then
          Device^.Peers[Slot].PeerIds[Index] := -1;
        if Device^.Peers[Slot].PeerIds[Index] <> -1 then
          Remaining := True;
      end;
      if not Remaining then
        Device^.Peers[Slot].Used := False;
    end;
  ReleaseSpinLock(Device^.PeerLock, PreviousLevel);
  SignalEvent(Device^.PeerMapped);
end;

procedure HandleTransmitCompletion(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  Status: LongWord;
  Count, Index: Integer;
  Ids: PByte;
begin
  if not ParseTransmitCompletion(Data, Length, Status, Count, Ids) then
    Exit;
  if Status <> HttTransmitOk then
  begin
    Device^.TransmitLastFailure := Status;
    if LogDue(Device^.TransmitFailureLogged) then
    begin
      SayDevice(Device, 'tx completion: status ');
      DebugWriteDecimal(Status);
      DebugWrite(' (1 discarded, 2 not acknowledged, 3 postponed) for ');
      DebugWriteDecimal(LongWord(Count));
      DebugWrite(' frames, ');
      DebugWriteDecimal(Device^.TransmitFailed + LongWord(Count));
      DebugWrite(' failed so far, ');
      DebugWriteDecimal(Device^.TransmitAcknowledged);
      DebugWrite(' acknowledged');
      SayEnd;
    end;
  end;
  for Index := 0 to Count - 1 do
    CompleteTransmit(Device, ReadLe16(Ids + Index * 2), Status = HttTransmitOk);
end;

procedure HandleManagementCompletion(Device: PAtherosDevice; Data: PByte; Length: Integer);
begin
  { htt_mgmt_tx_completion: rsvd0, rsvd1, flags, le32 desc_id, status. }
  if Length < 1 + 3 + 8 then
    Exit;
  CompleteTransmit(Device, ReadLe32(Data + 4), ReadLe32(Data + 8) = HttManagementOk);
end;

procedure HttMessageReceived(Device: PAtherosDevice; Data: PByte; Length: Integer);
var
  Mpdus, Index: Integer;
begin
  if Length < 1 then
    Exit;
  case Data[0] of
    HttVersionConfirm:
      if Length >= 3 then
      begin
        Device^.HttMinor := Data[1];
        Device^.HttMajor := Data[2];
        SignalEvent(Device^.HttVersionDone);
      end;
    HttReceiveIndication:
      begin
        Mpdus := ReceiveIndicationMpdus(Data, Length);
        for Index := 1 to Mpdus do
          if HandleAmsdu(Device) <> 0 then
            Break;
        Replenish(Device);
      end;
    HttReceiveInOrder:
      begin
        HandleInOrder(Device, Data, Length);
        Replenish(Device);
      end;
    HttPeerMap:
      PeerMapped(Device, Data, Length);
    HttPeerUnmap:
      PeerUnmapped(Device, Data, Length);
    HttTransmitCompletion:
      HandleTransmitCompletion(Device, Data, Length);
    HttManagementTransmitCompletion:
      HandleManagementCompletion(Device, Data, Length);
    HttSecurityIndication:
      SignalEvent(Device^.InstallKeyDone);
    { Fragments: mac80211 reassembles the rest; ath10k counts them as
      ready MPDUs and pops them in ring order like RX_IND's. }
    HttReceiveFragment:
      begin
        HandleAmsdu(Device);
        Replenish(Device);
      end;
  end;
end;

end.
