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
  MeiTest's checks of the request lists (client.c's request blocks):
  the firmware clients' and host clients' list order, several writes
  in flight and the queue limit, control messages in the order they
  were asked across clients, the connect answer that matches nothing,
  the stall timer after a connect timeout, vtags written and read, a
  fixed address client's messages, the firmware's disconnect request,
  the isolation exit's state check, and no request block left over.
}

procedure ConnectTo(var Host: TMeiHostClient; Address: Byte; const Name: string);
begin
  MeiInitializeClient(@Host, @Device);
  CheckNumber(MeiLinkClient(@Host), 0, Name + ': linked');
  CheckNumber(MeiConnectClient(@Host, @Device.MeClients[Address], nil), 0, Name + ': connected');
end;

procedure DropClient(var Host: TMeiHostClient);
begin
  MeiDisconnectClient(@Host);
  MeiFlushQueues(@Host, nil);
  MeiUnlinkClient(@Host);
end;

procedure CheckListOrder;
var
  First, Second: TMeiHostClient;
begin
  NewDevice;
  Started;
  RunWork;
  CheckNumber(Device.MeClientCount, 3, 'three firmware clients');
  { mei_me_cl_add: list_add, the last enumerated first. }
  CheckNumber(Device.MeClientOrder[0], OtherAddress, 'the last added is first');
  CheckNumber(Device.MeClientOrder[2], DynamicAddress, 'the first added is last');
  MeiInitializeClient(@First, @Device);
  MeiInitializeClient(@Second, @Device);
  MeiLinkClient(@First);
  MeiLinkClient(@Second);
  { mei_cl_link: list_add_tail. }
  Check(Device.HostClients = @First, 'the first linked is first');
  Check(First.Next = @Second, 'the second after it');
  MeiUnlinkClient(@First);
  MeiUnlinkClient(@Second);
  CheckNumber(LiveBlocks, 0, 'no request block left');
end;

procedure CheckWritesInFlight;
var
  Host: TMeiHostClient;
  Data: array[0..2] of Byte;
begin
  NewDevice;
  Started;
  RunWork;
  ConnectTo(Host, DynamicAddress, 'writer');
  Me.GrantCredits := True;
  Me.ClientByteCount := 0;
  Data[1] := 0; Data[2] := 0;
  Data[0] := $A1;
  CheckNumber(MeiSend(@Host, @Data[0], 3, 0, False, False, 100), 3, 'first write');
  Data[0] := $A2;
  CheckNumber(MeiSend(@Host, @Data[0], 3, 0, False, False, 100), 3, 'second write: queued');
  Data[0] := $A3;
  CheckNumber(MeiSend(@Host, @Data[0], 3, 0, False, False, 100), 3, 'third write: queued');
  CheckNumber(Host.TransmitQueued, 3, 'three writes queued (tx_cb_queued)');
  CheckNumber(MeiListCount(Device.WriteWaitingList), 1, 'the first waits for the firmware');
  CheckNumber(MeiListCount(Device.WriteList), 2, 'two wait for a credit');
  Pump;
  CheckNumber(Host.TransmitQueued, 0, 'all three completed');
  CheckNumber(Me.ClientByteCount, 3, 'the firmware got three');
  Check((Me.ClientBytes[0] = $A1) and (Me.ClientBytes[1] = $A2) and (Me.ClientBytes[2] = $A3), 'in order');
  Check(Host.WritingState = MeiWriteComplete, 'MEI_WRITE_COMPLETE');
  Check(ChangedClients > 0, 'the client was told (tx_wait)');
  { The queue limit: a send waits while tx_cb_queued reaches it. }
  Me.GrantCredits := False;
  Device.TransmitQueueLimit := 2;
  Pump;
  CheckNumber(MeiSend(@Host, @Data[0], 3, 0, False, False, 100), 3, 'with the last credit');
  CheckNumber(MeiSend(@Host, @Data[0], 3, 0, False, False, 100), 3, 'no credit: queued');
  CheckNumber(Host.TransmitQueued, 2, 'two queued: at the limit');
  CheckNumber(MeiSend(@Host, @Data[0], 3, 0, False, False, 100), 3, 'waits until one completes');
  CheckNumber(Host.TransmitQueued, 2, 'the first done, the third queued');
  CheckNumber(MeiListCount(Device.WriteList), 2, 'both wait for a credit');
  DropClient(Host);
  CheckNumber(MeiListCount(Device.WriteList), 0, 'the disconnect frees the queued writes');
  CheckNumber(Host.TransmitQueued, 0, 'tx_cb_queued back to 0');
  CheckNumber(LiveBlocks, 0, 'no request block left');
end;

procedure CheckControlOrder;
var
  First, Second: TMeiHostClient;
begin
  NewDevice;
  Started;
  RunWork;
  ConnectTo(First, DynamicAddress, 'first');
  ConnectTo(Second, OtherAddress, 'second');
  Pump;
  { The host buffer is busy: both reads wait on ctrl_wr_list. }
  Device.HostBufferReady := False;
  CheckNumber(MeiStartRead(@Second, 1, nil), 0, 'the second client''s read waits');
  CheckNumber(MeiStartRead(@First, 1, nil), 0, 'the first client''s read waits');
  CheckNumber(MeiListCount(Device.ControlWriteList), 2, 'two control messages queued');
  Check(Device.ControlWriteList.First^.Client = @Second, 'the one asked first is first');
  CheckNumber(Device.ControlWriteList.First^.Size, 512, 'a read gets at least the mtu');
  Me.SentCount := 0;
  RaiseInterrupt;
  Pump;
  CheckNumber(Me.SentCount, 2, 'both written');
  CheckNumber(Me.Sent[0][1], $00020908, 'flow control for client 9 first');
  CheckNumber(Me.Sent[1][1], $00010308, 'then for client 3');
  CheckNumber(MeiListCount(First.ReadPending), 1, 'the read is pending (rd_pending)');
  DropClient(First);
  DropClient(Second);
  CheckNumber(LiveBlocks, 0, 'no request block left');
end;

procedure CheckUnmatchedAnswer;
var
  Host: TMeiHostClient;
  Request: PMeiRequest;
  Reply: array[0..3] of Byte;
begin
  NewDevice;
  Started;
  RunWork;
  MeiInitializeClient(@Host, @Device);
  MeiLinkClient(@Host);
  Host.MeClient := @Device.MeClients[DynamicAddress];
  Host.State := MeiFileConnecting;
  Request := MeiAllocateRequest(@Host, 0, MeiOperationDisconnect, nil);
  MeiMoveToList(Request, Device.ControlReadList);
  { A connect answer for client 5, host 9: nobody asked. }
  Reply[0] := HbmConnectAnswer; Reply[1] := 5; Reply[2] := 9; Reply[3] := 0;
  Answer(0, 0, Reply, 4);
  Deliver;
  Check(Host.State = MeiFileConnected, 'Linux: the last request''s client takes it');
  CheckNumber(MeiListCount(Device.ControlReadList), 1, 'and its request stays');
  MeiFreeRequest(Request);
  Host.MeClient := nil;
  Host.State := MeiFileDisconnected;
  MeiUnlinkClient(@Host);
  CheckNumber(LiveBlocks, 0, 'no request block left');
end;

procedure CheckTimerAfterTimeout;
var
  First, Second: TMeiHostClient;
begin
  NewDevice;
  Started;
  MeiInitializeClient(@First, @Device);
  MeiInitializeClient(@Second, @Device);
  MeiLinkClient(@First);
  MeiLinkClient(@Second);
  First.TimerCount := 2;
  Second.State := MeiFileConnecting;
  Second.TimerCount := 1;
  Check(MeiTimer(@Device), 'a timeout, and the timer again for the other client');
  Check(Second.State = MeiFileDisconnectRequired, 'the second must disconnect');
  CheckNumber(First.TimerCount, 1, 'the first still counts');
  MeiUnlinkClient(@First);
  MeiUnlinkClient(@Second);
end;

procedure PushVtagMessage(HostAddress, Vtag, Value: Byte);
begin
  PushWord(MeiHeader(DynamicAddress, HostAddress, 12, True) or MeiHeaderExtended);
  PushWord($00000101);
  PushWord($00000101 or (LongWord(Vtag) shl 16));
  PushWord(Value);
  RaiseInterrupt;
end;

procedure CheckVtags;
var
  Host: TMeiHostClient;
  Request: PMeiRequest;
  Data: array[0..2] of Byte;
  Owner: Integer;
begin
  NewDevice;
  Started;
  RunWork;
  ConnectTo(Host, DynamicAddress, 'vtag');
  Pump;
  { Without vtag support, a mismatched vtag fails the read. }
  CheckNumber(MeiStartRead(@Host, 1, nil), 0, 'read');
  Host.ReadPending.First^.Vtag := 5;
  Lines.Clear;
  PushVtagMessage(1, 6, $11);
  Deliver;
  Check(Logged('mismatched tag: 6'), '"mismatched tag"');
  Request := MeiCompletedRead(@Host, nil);
  Check((Request <> nil) and (Request^.Status = MeiErrorProtocol), 'the read completes with -EPROTO');
  MeiDeleteCompletedRead(Request);
  { With vtag support: the write carries the vtag header. }
  Device.FeatureVtag := True;
  Device.MeClients[DynamicAddress].Properties.Flags := 2;
  Host.MeClient^.Properties.Flags := 2;
  Me.SentCount := 0;
  Data[0] := 1; Data[1] := 2; Data[2] := 3;
  Me.GrantCredits := True;
  CheckNumber(MeiSend(@Host, @Data[0], 3, 7, False, True, 100), 3, 'a vtag write');
  Pump;
  CheckNumber(Me.Sent[0][0], MeiHeader(DynamicAddress, 1, 8 + 3, True) or MeiHeaderExtended,
    'extended, 8 bytes of header extension');
  CheckNumber(Me.Sent[0][1], $00000101, 'meta: one header of one slot');
  CheckNumber(Me.Sent[0][2], $00070101, 'MEI_EXT_HDR_VTAG, vtag 7');
  { A read's vtag picks the open file (cl->vtag_map). }
  Host.HasVtag := True;
  Host.Vtag := 6;
  Host.VtagOwner := @Owner;
  CheckNumber(MeiStartRead(@Host, 1, @Owner), 0, 'read for the vtag''s file');
  Check(Host.VtagPendingRead, 'pending_read set');
  PushVtagMessage(1, 6, $22);
  Deliver;
  Request := MeiCompletedRead(@Host, @Owner);
  Check((Request <> nil) and (Request^.Status = 0) and (Request^.Data[0] = $22), 'read for the file');
  Check(not Host.VtagPendingRead, 'pending_read reset');
  MeiDeleteCompletedRead(Request);
  CheckNumber(MeiStartRead(@Host, 1, @Owner), 0, 'another read');
  PushVtagMessage(1, 9, $33);
  Deliver;
  Check(MeiCompletedRead(@Host, nil) = nil, 'an unknown vtag is dropped');
  DropClient(Host);
  CheckNumber(LiveBlocks, 0, 'no request block left');
end;

procedure CheckFixedAddressClient;
var
  Host: TMeiHostClient;
begin
  NewDevice;
  Started;
  RunWork;
  ConnectTo(Host, MkhiAddress, 'fixed');
  CheckNumber(MeiClientHostAddress(@Host), 0, 'host address 0');
  PushWord(MeiHeader(MkhiAddress, 0, 4, True));
  PushWord($11);
  PushWord(MeiHeader(MkhiAddress, 0, 4, True));
  PushWord($22);
  RaiseInterrupt;
  Deliver;
  CheckNumber(MeiListCount(Host.ReadCompleted), 2, 'a read block for each message');
  CheckNumber(Host.ReceiveCredits, 0, 'no credits for a fixed address client');
  DropClient(Host);
  CheckNumber(LiveBlocks, 0, 'the completed reads freed');
end;

procedure CheckFirmwareDisconnect;
var
  Host: TMeiHostClient;
  Reply: array[0..3] of Byte;
begin
  NewDevice;
  Started;
  RunWork;
  ConnectTo(Host, DynamicAddress, 'disconnected by the firmware');
  Pump;
  Me.SentCount := 0;
  Reply[0] := HbmDisconnectRequest; Reply[1] := DynamicAddress; Reply[2] := 1; Reply[3] := 0;
  Answer(0, 0, Reply, 4);
  Lines.Clear;
  Pump;
  Check(Logged('fw disconnect request received'), '"fw disconnect request received"');
  CheckNumber(Me.Sent[0][1], $00010387, 'CLIENT_DISCONNECT_RES written');
  Check(Host.State = MeiFileDisconnected, 'disconnected once it is written');
  CheckNumber(LiveBlocks, 0, 'its request block freed');
  MeiUnlinkClient(@Host);
  NewDevice;
  Started;
  RunWork;
  ConnectTo(Host, DynamicAddress, 'no memory');
  FailAllocations := True;
  CheckNumber(MeiStartRead(@Host, 1, nil), MeiErrorNoMemory, 'no memory: -ENOMEM');
  FailAllocations := False;
  DropClient(Host);
end;

procedure CheckIsolationExit;
var
  Reply: array[0..3] of Byte;
begin
  NewDevice;
  Started;
  Device.PowerGateState := MeiPowerGateOn;
  { Already received: neither waited for nor idle. }
  Device.PowerGateEvent := MeiPgEventReceived;
  FillChar(Reply, SizeOf(Reply), 0);
  Reply[0] := HbmIsolationExitRequest;
  Answer(0, 0, Reply, 4);
  Lines.Clear;
  Deliver;
  Check(Logged('hbm: pg exit response: state mismatch'), 'exit while not waiting: mismatch');
  Check(MeiWorkReset in PendingWork, 'a protocol error: reset');
  NewDevice;
  Started;
  Device.PowerGateState := MeiPowerGateOn;
  Device.PowerGateEvent := MeiPgEventWait;
  Answer(0, 0, Reply, 4);
  Lines.Clear;
  Deliver;
  Check(not Logged('state mismatch'), 'exit while waiting: taken');
  CheckNumber(Ord(Device.PowerGateEvent), Ord(MeiPgEventReceived), 'MEI_PG_EVENT_RECEIVED');
end;

procedure CheckQueues;
begin
  CheckListOrder;
  CheckWritesInFlight;
  CheckControlOrder;
  CheckUnmatchedAnswer;
  CheckTimerAfterTimeout;
  CheckVtags;
  CheckFixedAddressClient;
  CheckFirmwareDisconnect;
  CheckIsolationExit;
end;
