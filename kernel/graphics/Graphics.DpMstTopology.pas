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
  The DisplayPort MST topology manager, translated from Linux 7.3.7's
  drm_dp_mst_topology.c (MIT): MST on and off (set_mst: MSTM_CTRL, the
  payload table cleared), the probe (CLEAR_PAYLOAD_ID_TABLE once, then
  LINK_ADDRESS down every message-capable branch, ENUM_PATH_RESOURCES
  for each connected output port, ports and branches added, changed and
  pruned as drm_dp_mst_handle_link_address_port and drm_dp_port_set_pdt
  do), the sideband transmit (48-byte chunks to DOWN_REQ, 16 bytes an
  AUX write, five retries on an AUX error) and receive (DOWN_REP and
  UP_REQ read 16 bytes at a time, chunks assembled), the ESI handling
  (drm_dp_mst_hpd_irq_handle_event: DOWN_REP_MSG_RDY and UP_REQ_MSG_RDY,
  the up ACK, CONNECTION_STATUS_NOTIFY as drm_dp_mst_handle_conn_stat),
  REMOTE_DPCD_READ / WRITE and REMOTE_I2C_READ (the EDID of a sink
  behind a branch), and the payloads: part 1 (start slot, the DPCD
  payload table at the first branch), the ACT poll, part 2
  (ALLOCATE_PAYLOAD to the sink's branch) and removal.

  One manager a DP port that found a branch (DPCD 1.2+, MSTM_CAP's
  MST_CAP). It runs in the thread that owns the port (the hotplug work of
  the GPU driver): a request is sent, then the ESI is polled for its
  reply (as Linux's poll_hpd_irq does) up to 4 s. The manager takes no
  lock of its own: the owner serializes calls, as Linux's probe_lock and
  qlock do. The AUX access, the sleep and the hotplug note are the
  owner's (TDpMstAux).
}
unit Graphics.DpMstTopology;

{$mode objfpc}

interface

uses
  Graphics.DpMstMessages;

const
  DpMstMaximumBranches = 16;
  DpMstMaximumPorts = 16;
  DpMstMaximumPayloads = 8;
  DpMstReplyTimeoutMilliseconds = 4000;
  DpMstActTimeoutMilliseconds = 3000;

  { Errors, as Linux's errno. }
  DpMstErrorIo = -5;
  DpMstErrorInvalid = -22;
  DpMstErrorTimedOut = -110;
  DpMstErrorRemoteIo = -121;
  DpMstErrorNoMemory = -12;

  { enum drm_dp_mst_payload_allocation. }
  DpPayloadAllocationNone = 0;
  DpPayloadAllocationLocal = 1;
  DpPayloadAllocationDfp = 2;
  DpPayloadAllocationRemote = 3;

  DpMstNoBranch = -1;

type
  TDpMstAux = record
    Context: Pointer;
    { Bytes transferred, or a negative error. }
    Read: function(Context: Pointer; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
    Write: function(Context: Pointer; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
    Sleep: procedure(Context: Pointer; Milliseconds: LongWord);
    { The topology changed (drm_kms_helper_hotplug_event). }
    Hotplug: procedure(Context: Pointer);
  end;

  TDpMstPort = record
    InUse: Boolean;
    PortNumber: Byte;
    Input: Boolean;
    PeerDeviceType: Byte;
    MessageCapable: Boolean;
    DisplayPortPlugged: Boolean;
    LegacyPlugged: Boolean;
    DpcdRevision: Byte;
    SdpStreams: Byte;
    SdpStreamSinks: Byte;
    FullPbn: Word;
    FecCapable: Boolean;
    { The branch behind it, an index into the manager's branches. }
    Branch: LongInt;
    { An end device: EDID over REMOTE_I2C_READ. }
    HasI2c: Boolean;
  end;
  PDpMstPort = ^TDpMstPort;

  TDpMstBranch = record
    InUse: Boolean;
    Lct: Byte;
    Rad: array[0..7] of Byte;
    Guid: TDpGuid;
    LinkAddressSent: Boolean;
    { The port it hangs off (DpMstNoBranch for the primary). }
    ParentBranch: LongInt;
    ParentPort: Byte;
    Ports: array[0..DpMstMaximumPorts - 1] of TDpMstPort;
  end;
  PDpMstBranch = ^TDpMstBranch;

  { drm_dp_mst_atomic_payload. }
  TDpMstPayload = record
    InUse: Boolean;
    Branch: LongInt;
    PortNumber: Byte;
    Vcpi: Byte;
    Pbn: LongInt;
    TimeSlots: LongInt;
    VcStartSlot: LongInt;
    Status: LongInt;
  end;
  PDpMstPayload = ^TDpMstPayload;

  PDpMstManager = ^TDpMstManager;
  TDpMstManager = record
    Aux: TDpMstAux;
    MstState: Boolean;
    Dpcd: array[0..15] of Byte;
    Branches: array[0..DpMstMaximumBranches - 1] of TDpMstBranch;
    PayloadIdTableCleared: Boolean;
    SinkCount: LongInt;
    ResetReceiveState: Boolean;
    DownReply: TDpSidebandReceive;
    UpRequest: TDpSidebandReceive;
    { The request waiting for its reply. }
    Waiting: Boolean;
    WaitingBranch: LongInt;
    WaitingType: Byte;
    ReplyReceived: Boolean;
    Reply: TDpSidebandReply;
    { The payload table. }
    TotalSlots: LongInt;
    StartSlot: LongInt;
    PbnDivider: LongWord;
    PayloadCount: LongInt;
    NextStartSlot: LongInt;
    Payloads: array[0..DpMstMaximumPayloads - 1] of TDpMstPayload;
    { Counters, for the log and the tests. }
    Naks: LongInt;
    LastNakReason: Byte;
    GuidsWritten: LongInt;
    { Whether a probe is wanted (CSN, a port change): the owner calls
      DpMstProbe. }
    ProbeWanted: Boolean;
    { Up requests received while a reply was awaited, handled after it
      (Linux's up_req_list and up_req_work). }
    PendingUpCount: LongInt;
    PendingUp: array[0..7] of TDpUpRequest;
    PendingUpHeader: array[0..7] of TDpSidebandHeader;
    ProcessingUp: Boolean;
  end;

procedure InitializeDpMstManager(Manager: PDpMstManager; constref Aux: TDpMstAux);
{ drm_dp_read_mst_cap: 0 SST, 1 MST, 2 SST with sideband messages. }
function DpReadMstCapability(Manager: PDpMstManager): LongInt;
function DpMstSetMst(Manager: PDpMstManager; Enable: Boolean): LongInt;
{ drm_dp_mst_link_probe_work; True when the topology changed. }
function DpMstProbe(Manager: PDpMstManager): Boolean;
{ drm_dp_mst_topology_mgr_suspend: up requests off (MSTM_CTRL MST_EN |
  UPSTREAM_IS_SRC), every branch's LINK_ADDRESS to be sent again. }
procedure DpMstSuspend(Manager: PDpMstManager);
{ drm_dp_mst_topology_mgr_resume with sync: the DPCD caps read, MSTM_CTRL
  written, the primary's GUID read and checked (written when the hub
  forgot it), the topology probed again; -1 when the hub is gone (the
  owner turns MST off, as intel_dp_mst_resume). }
function DpMstResume(Manager: PDpMstManager): LongInt;
{ drm_dp_mst_hpd_irq_handle_event over 4 ESI bytes from SINK_COUNT_ESI;
  Ack gets the bits to write back to ESI0 and up. }
function DpMstHandleEsi(Manager: PDpMstManager; Esi: PByte; Ack: PByte; out Handled: Boolean): LongInt;
{ The ESI read, handled and acknowledged (the poll the reply wait uses). }
function DpMstPollEsi(Manager: PDpMstManager): Boolean;

function DpMstBranchOf(Manager: PDpMstManager; Branch: LongInt): PDpMstBranch;
function DpMstFindPort(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte): PDpMstPort;
{ The end-device ports (sinks), in topology order: Count of them into
  Branches and Ports. }
function DpMstListSinks(Manager: PDpMstManager; out Branches: array of LongInt; out Ports: array of Byte): LongInt;

function DpMstRemoteDpcdRead(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Offset: LongWord;
  Buffer: PByte; Count: Byte): LongInt;
function DpMstRemoteDpcdWrite(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Offset: LongWord;
  Buffer: PByte; Count: Byte): LongInt;
{ An EDID block (128 bytes at Block * 128, through the segment pointer
  0x30 past block 1) of the sink on a port. }
function DpMstReadEdidBlock(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Block: LongInt;
  Buffer: PByte): LongInt;

{ The payload table: the link's slots (drm_dp_mst_update_slots) and
  bandwidth a slot (drm_dp_get_vc_payload_bw). }
procedure DpMstSetLink(Manager: PDpMstManager; LinkRate, LaneCount: LongInt; LinkEncodingCapability: Byte);
{ drm_dp_atomic_find_time_slots plus a VCPI: the payload, or nil if the
  slots are not there (-ENOSPC). }
function DpMstAllocatePayload(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Pbn: LongInt):
  PDpMstPayload;
function DpMstAddPayloadPart1(Manager: PDpMstManager; Payload: PDpMstPayload): LongInt;
function DpMstCheckActStatus(Manager: PDpMstManager): LongInt;
function DpMstAddPayloadPart2(Manager: PDpMstManager; Payload: PDpMstPayload): LongInt;
procedure DpMstRemovePayloadPart1(Manager: PDpMstManager; Payload: PDpMstPayload);
procedure DpMstRemovePayloadPart2(Manager: PDpMstManager; Payload: PDpMstPayload);
procedure DpMstReleasePayload(Manager: PDpMstManager; Payload: PDpMstPayload);
{ drm_dp_dpcd_write_payload. }
function DpDpcdWritePayload(Manager: PDpMstManager; Vcpi, StartSlot, SlotCount: Byte): LongInt;

implementation

uses
  Runtime.Memory;

function AuxRead(Manager: PDpMstManager; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
begin
  Result := Manager^.Aux.Read(Manager^.Aux.Context, Address, Buffer, Count);
end;

function AuxWrite(Manager: PDpMstManager; Address: LongWord; Buffer: PByte; Count: LongInt): LongInt;
begin
  Result := Manager^.Aux.Write(Manager^.Aux.Context, Address, Buffer, Count);
end;

function AuxWriteByte(Manager: PDpMstManager; Address: LongWord; Value: Byte): LongInt;
begin
  Result := AuxWrite(Manager, Address, @Value, 1);
end;

procedure SleepFor(Manager: PDpMstManager; Milliseconds: LongWord);
begin
  if Assigned(Manager^.Aux.Sleep) then
    Manager^.Aux.Sleep(Manager^.Aux.Context, Milliseconds);
end;

procedure InitializeDpMstManager(Manager: PDpMstManager; constref Aux: TDpMstAux);
begin
  ZeroMemory(Manager, SizeOf(Manager^));
  Manager^.Aux := Aux;
  Manager^.WaitingBranch := DpMstNoBranch;
  DpMstUpdateSlots(0, Manager^.TotalSlots, Manager^.StartSlot);
end;

function DpReadMstCapability(Manager: PDpMstManager): LongInt;
var
  Revision: Byte;
  Capability: Byte;
begin
  Result := 0;
  if AuxRead(Manager, 0, @Revision, 1) < 0 then
    Exit;
  if Revision < $12 then
    Exit;
  if AuxRead(Manager, DpcdMstmCapability, @Capability, 1) < 0 then
    Exit;
  if (Capability and DpMstCapable) <> 0 then
    Result := 1
  else if (Capability and DpSingleStreamSidebandMessage) <> 0 then
    Result := 2;
end;

function DpMstBranchOf(Manager: PDpMstManager; Branch: LongInt): PDpMstBranch;
begin
  if (Branch < 0) or (Branch >= DpMstMaximumBranches) or not Manager^.Branches[Branch].InUse then
    Exit(nil);
  Result := @Manager^.Branches[Branch];
end;

function DpMstFindPort(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte): PDpMstPort;
var
  Owner: PDpMstBranch;
  Index: LongInt;
begin
  Result := nil;
  Owner := DpMstBranchOf(Manager, Branch);
  if Owner = nil then
    Exit;
  for Index := 0 to DpMstMaximumPorts - 1 do
    if Owner^.Ports[Index].InUse and (Owner^.Ports[Index].PortNumber = PortNumber) then
      Exit(@Owner^.Ports[Index]);
end;

function AddBranch(Manager: PDpMstManager; Lct: Byte; constref Rad: array of Byte; ParentBranch: LongInt;
  ParentPort: Byte): LongInt;
var
  Index: LongInt;
  Position: LongInt;
begin
  for Index := 0 to DpMstMaximumBranches - 1 do
    if not Manager^.Branches[Index].InUse then
    begin
      ZeroMemory(@Manager^.Branches[Index], SizeOf(TDpMstBranch));
      Manager^.Branches[Index].InUse := True;
      Manager^.Branches[Index].Lct := Lct;
      for Position := 0 to 7 do
        if Position <= High(Rad) then
          Manager^.Branches[Index].Rad[Position] := Rad[Position];
      Manager^.Branches[Index].ParentBranch := ParentBranch;
      Manager^.Branches[Index].ParentPort := ParentPort;
      for Position := 0 to DpMstMaximumPorts - 1 do
        Manager^.Branches[Index].Ports[Position].Branch := DpMstNoBranch;
      Exit(Index);
    end;
  Result := DpMstNoBranch;
end;

procedure RemoveBranch(Manager: PDpMstManager; Branch: LongInt);
var
  Index: LongInt;
begin
  if DpMstBranchOf(Manager, Branch) = nil then
    Exit;
  for Index := 0 to DpMstMaximumPorts - 1 do
    if Manager^.Branches[Branch].Ports[Index].InUse then
      RemoveBranch(Manager, Manager^.Branches[Branch].Ports[Index].Branch);
  Manager^.Branches[Branch].InUse := False;
end;

{ drm_dp_get_mst_branch_device: the branch at LCT and RAD. }
function FindBranch(Manager: PDpMstManager; Lct: Byte; constref Rad: array of Byte): LongInt;
var
  Index: LongInt;
  Depth: LongInt;
  Same: Boolean;
begin
  for Index := 0 to DpMstMaximumBranches - 1 do
  begin
    if not Manager^.Branches[Index].InUse or (Manager^.Branches[Index].Lct <> Lct) then
      Continue;
    Same := True;
    for Depth := 2 to Lct do
      if DpUfpNumberAtLct(Depth, Rad) <> DpUfpNumberAtLct(Depth, Manager^.Branches[Index].Rad) then
        Same := False;
    if Same then
      Exit(Index);
  end;
  Result := DpMstNoBranch;
end;

function FindBranchByGuid(Manager: PDpMstManager; constref Guid: TDpGuid): LongInt;
var
  Index: LongInt;
begin
  for Index := 0 to DpMstMaximumBranches - 1 do
    if Manager^.Branches[Index].InUse and MemoryIsEqual(@Manager^.Branches[Index].Guid[0], @Guid[0], 16) then
      Exit(Index);
  Result := DpMstNoBranch;
end;

{ drm_dp_send_sideband_msg. }
function SendSidebandBytes(Manager: PDpMstManager; Up: Boolean; Message: PByte; Length: LongInt): LongInt;
var
  Base: LongWord;
  ToSend: LongInt;
  Total: LongInt;
  Offset: LongInt;
  Retries: LongInt;
  Status: LongInt;
begin
  if Up then
    Base := DpcdSidebandUpReply
  else
    Base := DpcdSidebandDownRequest;
  Retries := 0;
  repeat
    Total := Length;
    Offset := 0;
    Status := 0;
    repeat
      ToSend := Total;
      if ToSend > 16 then
        ToSend := 16;
      Status := AuxWrite(Manager, Base + LongWord(Offset), @Message[Offset], ToSend);
      if Status < 0 then
        Break;
      Inc(Offset, ToSend);
      Dec(Total, ToSend);
    until Total <= 0;
    if Status >= 0 then
      Exit(0);
    Inc(Retries);
  until (Status <> DpMstErrorIo) or (Retries > 5);
  Result := DpMstErrorIo;
end;

function SendMessage(Manager: PDpMstManager; var Transmit: TDpSidebandTransmit; Up: Boolean): LongInt;
var
  Chunk: array[0..DpSidebandChunkBytes - 1] of Byte;
  Length: LongInt;
  Done: Boolean;
begin
  Transmit.Offset := 0;
  repeat
    Length := NextDpSidebandChunk(Transmit, @Chunk[0], Done);
    Result := SendSidebandBytes(Manager, Up, @Chunk[0], Length);
    if Result < 0 then
      Exit;
  until Done;
  Result := 0;
end;

procedure SetDestination(Manager: PDpMstManager; var Transmit: TDpSidebandTransmit; Branch: LongInt);
begin
  Transmit.Lct := Manager^.Branches[Branch].Lct;
  CopyMemory(@Transmit.Rad[0], @Manager^.Branches[Branch].Rad[0], 8);
end;

{ drm_dp_queue_down_tx and drm_dp_mst_wait_tx_reply: 1 with Reply set,
  or a negative error. }
function Transact(Manager: PDpMstManager; var Transmit: TDpSidebandTransmit; Branch: LongInt): LongInt;
var
  Waited: LongWord;
  Rounds: LongWord;
begin
  SetDestination(Manager, Transmit, Branch);
  Manager^.Waiting := True;
  Manager^.WaitingBranch := Branch;
  Manager^.WaitingType := Transmit.Message[0] and $7F;
  Manager^.ReplyReceived := False;
  Result := SendMessage(Manager, Transmit, False);
  if Result < 0 then
  begin
    Manager^.Waiting := False;
    Exit;
  end;
  Waited := 0;
  Rounds := 0;
  while not Manager^.ReplyReceived and (Rounds < DpMstReplyTimeoutMilliseconds + 256) do
  begin
    Inc(Rounds);
    if not DpMstPollEsi(Manager) then
    begin
      if Waited >= DpMstReplyTimeoutMilliseconds then
        Break;
      SleepFor(Manager, 1);
      Inc(Waited);
    end;
  end;
  Manager^.Waiting := False;
  if not Manager^.ReplyReceived then
    Exit(DpMstErrorTimedOut);
  if Manager^.Reply.ReplyType = DpSidebandReplyNak then
  begin
    Inc(Manager^.Naks);
    Manager^.LastNakReason := Manager^.Reply.NakReason;
  end;
  Result := 1;
end;

{ drm_dp_get_one_sb_msg. }
function ReadOneSidebandMessage(Manager: PDpMstManager; Up: Boolean; out Branch: LongInt): Boolean;
var
  Base: LongWord;
  Block: array[0..15] of Byte;
  Header: TDpSidebandHeader;
  HeaderLength: Byte;
  Receive: ^TDpSidebandReceive;
  Length: LongInt;
  ReplyLength: LongInt;
  Current: LongInt;
begin
  Result := False;
  Branch := DpMstNoBranch;
  if Up then
  begin
    Base := DpcdSidebandUpRequest;
    Receive := @Manager^.UpRequest;
  end
  else
  begin
    Base := DpcdSidebandDownReply;
    Receive := @Manager^.DownReply;
  end;
  Length := 16;
  if AuxRead(Manager, Base, @Block[0], Length) < 0 then
    Exit;
  if not DecodeDpSidebandHeader(Header, @Block[0], Length, HeaderLength) then
    Exit;
  if not Up then
  begin
    Branch := FindBranch(Manager, Header.Lct, Header.Rad);
    if Branch = DpMstNoBranch then
      Exit;
  end;
  if not SetDpSidebandReceiveHeader(Receive^, Header, HeaderLength) then
    Exit;
  ReplyLength := Receive^.ChunkLength;
  if ReplyLength > Length - HeaderLength then
    ReplyLength := Length - HeaderLength;
  if not AppendDpSidebandPayload(Receive^, @Block[HeaderLength], ReplyLength) then
    Exit;
  ReplyLength := LongInt(Receive^.ChunkLength) + LongInt(Receive^.ChunkHeaderLength) - Length;
  Current := Length;
  while ReplyLength > 0 do
  begin
    Length := ReplyLength;
    if Length > 16 then
      Length := 16;
    if AuxRead(Manager, Base + LongWord(Current), @Block[0], Length) < 0 then
      Exit;
    if not AppendDpSidebandPayload(Receive^, @Block[0], Length) then
      Exit;
    Inc(Current, Length);
    Dec(ReplyLength, Length);
  end;
  Result := True;
end;

procedure HandleDownReply(Manager: PDpMstManager);
var
  Branch: LongInt;
begin
  if ReadOneSidebandMessage(Manager, False, Branch) then
  begin
    { A message in several chunks: keep it. }
    if not Manager^.DownReply.HaveEomt then
      Exit;
    if Manager^.Waiting and (Branch = Manager^.WaitingBranch) and not Manager^.ReplyReceived and
       ((Manager^.DownReply.Message[0] and $7F) = Manager^.WaitingType) then
    begin
      ParseDpSidebandReply(Manager^.DownReply, Manager^.Reply);
      Manager^.ReplyReceived := True;
    end;
  end;
  ResetDpSidebandReceive(Manager^.DownReply);
end;

function SendLinkAddress(Manager: PDpMstManager; Branch: LongInt): LongInt; forward;
procedure ProcessUpRequests(Manager: PDpMstManager); forward;
function SendEnumPathResources(Manager: PDpMstManager; Branch: LongInt; Port: PDpMstPort): LongInt; forward;

{ drm_dp_port_set_pdt: 1 when a new branch wants its link address. }
function SetPeerDeviceType(Manager: PDpMstManager; Branch: LongInt; Port: PDpMstPort; NewType: Byte;
  NewMessageCapable: Boolean): LongInt;
var
  Rad: array[0..7] of Byte;
  Lct: Byte;
begin
  Result := 0;
  if (Port^.PeerDeviceType = NewType) and (Port^.MessageCapable = NewMessageCapable) then
    Exit;
  if Port^.PeerDeviceType <> DpPeerDeviceNone then
  begin
    if DpIsEndDevice(Port^.PeerDeviceType, Port^.MessageCapable) then
    begin
      if (NewType <> DpPeerDeviceNone) and DpIsEndDevice(NewType, NewMessageCapable) then
      begin
        Port^.PeerDeviceType := NewType;
        Port^.MessageCapable := NewMessageCapable;
        Exit;
      end;
      Port^.HasI2c := False;
    end
    else
    begin
      RemoveBranch(Manager, Port^.Branch);
      Port^.Branch := DpMstNoBranch;
    end;
  end;
  Port^.PeerDeviceType := NewType;
  Port^.MessageCapable := NewMessageCapable;
  if Port^.PeerDeviceType = DpPeerDeviceNone then
    Exit;
  if DpIsEndDevice(Port^.PeerDeviceType, Port^.MessageCapable) then
    Port^.HasI2c := True
  else
  begin
    Lct := DpCalculateRad(Manager^.Branches[Branch].Lct, Manager^.Branches[Branch].Rad, Port^.PortNumber, Rad);
    Port^.Branch := AddBranch(Manager, Lct, Rad, Branch, Port^.PortNumber);
    if Port^.Branch = DpMstNoBranch then
      Exit(DpMstErrorNoMemory);
    Result := 1;
  end;
end;

{ drm_dp_mst_handle_link_address_port. }
function HandleLinkAddressPort(Manager: PDpMstManager; Branch: LongInt; constref Reply: TDpLinkAddressPort): LongInt;
var
  Port: PDpMstPort;
  Index: LongInt;
  Created: Boolean;
  Changed: Boolean;
  SendLink: Boolean;
  NewType: Byte;
  Status: LongInt;
begin
  Created := False;
  Changed := False;
  SendLink := False;
  Port := DpMstFindPort(Manager, Branch, Reply.PortNumber);
  if Port = nil then
  begin
    for Index := 0 to DpMstMaximumPorts - 1 do
      if not Manager^.Branches[Branch].Ports[Index].InUse then
      begin
        Port := @Manager^.Branches[Branch].Ports[Index];
        Break;
      end;
    if Port = nil then
      Exit(DpMstErrorNoMemory);
    ZeroMemory(Port, SizeOf(Port^));
    Port^.InUse := True;
    Port^.PortNumber := Reply.PortNumber;
    Port^.Branch := DpMstNoBranch;
    Created := True;
    Changed := True;
  end
  else if Port^.Input and not Reply.InputPort then
    Changed := True
  else if not Port^.Input then
    Changed := (Port^.DisplayPortPlugged <> Reply.DisplayPortPlugged) or (Port^.DisplayPortPlugged and
      ((Port^.LegacyPlugged <> Reply.LegacyPlugged) or (Port^.DpcdRevision <> Reply.DpcdRevision) or
      (Port^.MessageCapable <> Reply.MessageCapable) or (Port^.PeerDeviceType <> Reply.PeerDeviceType) or
      (Port^.SdpStreamSinks <> Reply.SdpStreamSinks)));
  Port^.Input := Reply.InputPort;
  NewType := DpPeerDeviceNone;
  if not Port^.Input then
    NewType := Reply.PeerDeviceType;
  Port^.DisplayPortPlugged := Reply.DisplayPortPlugged;
  Port^.LegacyPlugged := Reply.LegacyPlugged;
  Port^.DpcdRevision := Reply.DpcdRevision;
  Port^.SdpStreams := Reply.SdpStreams;
  Port^.SdpStreamSinks := Reply.SdpStreamSinks;
  if Port^.DisplayPortPlugged and not Port^.Input then
  begin
    if SendEnumPathResources(Manager, Branch, Port) = 1 then
      Changed := True;
  end
  else
    Port^.FullPbn := 0;
  Status := SetPeerDeviceType(Manager, Branch, Port, NewType, Reply.MessageCapable);
  if Status = 1 then
    SendLink := True
  else if Status < 0 then
  begin
    Port^.InUse := False;
    Exit(Status);
  end;
  if not Created and (Port^.PeerDeviceType = DpPeerDeviceMstBranching) and Port^.MessageCapable then
    SendLink := True;
  if SendLink and (Port^.Branch <> DpMstNoBranch) then
  begin
    Status := SendLinkAddress(Manager, Port^.Branch);
    if Status = 1 then
      Changed := True
    else if Status < 0 then
      Exit(Status);
  end;
  Result := LongInt(Ord(Changed));
end;

{ drm_dp_check_mstb_guid: a branch without a GUID gets one. }
function CheckBranchGuid(Manager: PDpMstManager; Branch: LongInt; constref Guid: TDpGuid): LongInt;
var
  Owner: PDpMstBranch;
  Zero: TDpGuid;
  Index: LongInt;
  Status: LongInt;
begin
  Owner := @Manager^.Branches[Branch];
  ZeroMemory(@Zero[0], SizeOf(Zero));
  Owner^.Guid := Guid;
  if not MemoryIsEqual(@Guid[0], @Zero[0], 16) then
    Exit(0);
  { guid_gen: a version 4 GUID from the branch's place (no entropy source
    here; unique within the topology, as the hub needs). }
  for Index := 0 to 15 do
    Owner^.Guid[Index] := Byte(Index * 17 + Branch * 31 + Owner^.Lct);
  Owner^.Guid[6] := (Owner^.Guid[6] and $0F) or $40;
  Owner^.Guid[8] := (Owner^.Guid[8] and $3F) or $80;
  Inc(Manager^.GuidsWritten);
  if Owner^.Lct > 1 then
    Status := DpMstRemoteDpcdWrite(Manager, Owner^.ParentBranch, Owner^.ParentPort, DpcdGuid, @Owner^.Guid[0], 16)
  else
    Status := AuxWrite(Manager, DpcdGuid, @Owner^.Guid[0], 16);
  if Status < 0 then
    Result := Status
  else
    Result := 0;
end;

function SendLinkAddress(Manager: PDpMstManager; Branch: LongInt): LongInt;
var
  Transmit: TDpSidebandTransmit;
  Reply: TDpSidebandReply;
  PortMask: LongWord;
  Index: LongInt;
  Changed: Boolean;
  Status: LongInt;
  Owner: PDpMstBranch;
begin
  ZeroMemory(@Transmit, SizeOf(Transmit));
  BuildDpLinkAddress(Transmit);
  Owner := @Manager^.Branches[Branch];
  Owner^.LinkAddressSent := True;
  Changed := False;
  Result := Transact(Manager, Transmit, Branch);
  if (Result > 0) and (Manager^.Reply.ReplyType = DpSidebandReplyNak) then
    Result := DpMstErrorIo;
  if Result > 0 then
  begin
    Reply := Manager^.Reply;
    Result := CheckBranchGuid(Manager, Branch, Reply.Guid);
    PortMask := 0;
    Index := 0;
    while (Result >= 0) and (Index < Reply.PortCount) do
    begin
      PortMask := PortMask or (LongWord(1) shl Reply.Ports[Index].PortNumber);
      Status := HandleLinkAddressPort(Manager, Branch, Reply.Ports[Index]);
      if Status = 1 then
        Changed := True
      else if Status < 0 then
        Result := Status;
      Inc(Index);
    end;
    if Result >= 0 then
      { Ports not in this link address go. }
      for Index := 0 to DpMstMaximumPorts - 1 do
        if Owner^.Ports[Index].InUse and ((PortMask and (LongWord(1) shl Owner^.Ports[Index].PortNumber)) = 0) then
        begin
          RemoveBranch(Manager, Owner^.Ports[Index].Branch);
          Owner^.Ports[Index].InUse := False;
          Changed := True;
        end;
  end;
  if Result < 0 then
  begin
    Owner^.LinkAddressSent := False;
    Exit;
  end;
  Result := LongInt(Ord(Changed));
end;

function SendEnumPathResources(Manager: PDpMstManager; Branch: LongInt; Port: PDpMstPort): LongInt;
var
  Transmit: TDpSidebandTransmit;
begin
  ZeroMemory(@Transmit, SizeOf(Transmit));
  BuildDpEnumPathResources(Transmit, Port^.PortNumber);
  Result := Transact(Manager, Transmit, Branch);
  if Result <= 0 then
    Exit;
  Result := 0;
  if Manager^.Reply.ReplyType = DpSidebandReplyNak then
    Exit;
  if (Port^.FullPbn <> Manager^.Reply.FullPayloadBandwidth) or (Port^.FecCapable <> Manager^.Reply.FecCapable) then
    Result := 1;
  Port^.FullPbn := Manager^.Reply.FullPayloadBandwidth;
  Port^.FecCapable := Manager^.Reply.FecCapable;
end;

procedure SendClearPayloadIdTable(Manager: PDpMstManager; Branch: LongInt);
var
  Transmit: TDpSidebandTransmit;
begin
  ZeroMemory(@Transmit, SizeOf(Transmit));
  BuildDpClearPayloadIdTable(Transmit);
  Transact(Manager, Transmit, Branch);
end;

function CheckAndSendLinkAddress(Manager: PDpMstManager; Branch: LongInt): LongInt;
var
  Index: LongInt;
  Changed: Boolean;
  Status: LongInt;
  Port: PDpMstPort;
begin
  Changed := False;
  if not Manager^.Branches[Branch].LinkAddressSent then
  begin
    Status := SendLinkAddress(Manager, Branch);
    if Status = 1 then
      Changed := True
    else if Status < 0 then
      Exit(Status);
  end;
  for Index := 0 to DpMstMaximumPorts - 1 do
  begin
    Port := @Manager^.Branches[Branch].Ports[Index];
    if not Port^.InUse or Port^.Input or not Port^.DisplayPortPlugged or (Port^.Branch = DpMstNoBranch) then
      Continue;
    Status := CheckAndSendLinkAddress(Manager, Port^.Branch);
    if Status = 1 then
      Changed := True
    else if Status < 0 then
      Exit(Status);
  end;
  Result := LongInt(Ord(Changed));
end;

function DpMstProbe(Manager: PDpMstManager): Boolean;
var
  ClearTable: Boolean;
begin
  Result := False;
  Manager^.ProbeWanted := False;
  if not Manager^.MstState or not Manager^.Branches[0].InUse then
    Exit;
  ClearTable := not Manager^.PayloadIdTableCleared;
  Manager^.PayloadIdTableCleared := True;
  if ClearTable then
    SendClearPayloadIdTable(Manager, 0);
  Result := CheckAndSendLinkAddress(Manager, 0) > 0;
  if Result and Assigned(Manager^.Aux.Hotplug) then
    Manager^.Aux.Hotplug(Manager^.Aux.Context);
  ProcessUpRequests(Manager);
end;

procedure InvalidateBranch(Manager: PDpMstManager; Branch: LongInt);
var
  Index: LongInt;
begin
  Manager^.Branches[Branch].LinkAddressSent := False;
  for Index := 0 to DpMstMaximumPorts - 1 do
    if Manager^.Branches[Branch].Ports[Index].InUse and (Manager^.Branches[Branch].Ports[Index].Branch <> DpMstNoBranch) then
      InvalidateBranch(Manager, Manager^.Branches[Branch].Ports[Index].Branch);
end;

procedure DpMstSuspend(Manager: PDpMstManager);
begin
  AuxWriteByte(Manager, DpcdMstmControl, DpMstEnable or DpUpstreamIsSource);
  { The up requests a wait left queued are handled first (flush_work). }
  ProcessUpRequests(Manager);
  if Manager^.MstState and Manager^.Branches[0].InUse then
    InvalidateBranch(Manager, 0);
end;

function DpMstResume(Manager: PDpMstManager): LongInt;
var
  Guid: TDpGuid;
begin
  Result := -1;
  if not Manager^.Branches[0].InUse then
    Exit;
  if AuxRead(Manager, 0, @Manager^.Dpcd[0], SizeOf(Manager^.Dpcd)) < 0 then
    Exit;
  if AuxWriteByte(Manager, DpcdMstmControl, DpMstEnable or DpUpRequestEnable or DpUpstreamIsSource) < 0 then
    Exit;
  { Some hubs forget their GUIDs over a suspend. }
  if AuxRead(Manager, DpcdGuid, @Guid[0], SizeOf(Guid)) < 0 then
    Exit;
  if CheckBranchGuid(Manager, 0, Guid) <> 0 then
    Exit;
  Manager^.ProbeWanted := True;
  DpMstProbe(Manager);
  Result := 0;
end;

{ drm_dp_mst_handle_conn_stat: True when a probe is wanted. }
function HandleConnectionStatus(Manager: PDpMstManager; Branch: LongInt; constref Request: TDpUpRequest): Boolean;
var
  Port: PDpMstPort;
  OldPlugged: Boolean;
  NewType: Byte;
  Status: LongInt;
begin
  Result := False;
  Port := DpMstFindPort(Manager, Branch, Request.PortNumber);
  if Port = nil then
    Exit;
  if not Port^.Input and Request.InputPort then
  begin
    { An exposed port turned input: thrown out, its parent reprobed. }
    RemoveBranch(Manager, Port^.Branch);
    Port^.InUse := False;
    Manager^.Branches[Branch].LinkAddressSent := False;
    Exit(True);
  end;
  if Port^.Input and not Request.InputPort then
  begin
    { Reprobe the link address for the SDP stream counts. }
    Manager^.Branches[Branch].LinkAddressSent := False;
    Result := True;
  end;
  OldPlugged := Port^.DisplayPortPlugged;
  Port^.Input := Request.InputPort;
  Port^.LegacyPlugged := Request.LegacyPlugged;
  Port^.DisplayPortPlugged := Request.DisplayPortPlugged;
  if OldPlugged <> Port^.DisplayPortPlugged then
  begin
    if Port^.DisplayPortPlugged and not Port^.Input then
      SendEnumPathResources(Manager, Branch, Port)
    else
      Port^.FullPbn := 0;
  end;
  if Port^.Input then
    NewType := DpPeerDeviceNone
  else
    NewType := Request.PeerDeviceType;
  Status := SetPeerDeviceType(Manager, Branch, Port, NewType, Request.MessageCapable);
  if Status = 1 then
    Result := True
  else if Status < 0 then
    Result := False;
end;

procedure SendUpAck(Manager: PDpMstManager; RequestType: Byte);
var
  Transmit: TDpSidebandTransmit;
begin
  ZeroMemory(@Transmit, SizeOf(Transmit));
  EncodeDpUpReply(RequestType, Transmit);
  SetDestination(Manager, Transmit, 0);
  SendMessage(Manager, Transmit, True);
end;

procedure HandleUpRequest(Manager: PDpMstManager);
var
  Request: TDpUpRequest;
  Header: TDpSidebandHeader;
  Unused: LongInt;
begin
  if not ReadOneSidebandMessage(Manager, True, Unused) then
  begin
    ResetDpSidebandReceive(Manager^.UpRequest);
    Exit;
  end;
  if not Manager^.UpRequest.HaveEomt then
    Exit;
  ParseDpUpRequest(Manager^.UpRequest, Request);
  Header := Manager^.UpRequest.InitialHeader;
  ResetDpSidebandReceive(Manager^.UpRequest);
  if (Request.RequestType <> DpConnectionStatusNotify) and (Request.RequestType <> DpResourceStatusNotify) then
    Exit;
  if not Manager^.Branches[0].InUse then
    Exit;
  SendUpAck(Manager, Request.RequestType);
  if Manager^.PendingUpCount > High(Manager^.PendingUp) then
    Exit;
  Manager^.PendingUp[Manager^.PendingUpCount] := Request;
  Manager^.PendingUpHeader[Manager^.PendingUpCount] := Header;
  Inc(Manager^.PendingUpCount);
end;

{ drm_dp_mst_process_up_req. }
procedure ProcessUpRequest(Manager: PDpMstManager; constref Request: TDpUpRequest; constref Header: TDpSidebandHeader);
var
  Branch: LongInt;
  WantProbe: Boolean;
begin
  if Header.Broadcast then
    Branch := FindBranchByGuid(Manager, Request.Guid)
  else
    Branch := FindBranch(Manager, Header.Lct, Header.Rad);
  if Branch = DpMstNoBranch then
    Exit;
  if Request.RequestType <> DpConnectionStatusNotify then
    Exit;
  { A CSN before the probe finished is skipped. }
  if not Manager^.Branches[0].LinkAddressSent then
    Exit;
  WantProbe := HandleConnectionStatus(Manager, Branch, Request);
  if WantProbe then
    Manager^.ProbeWanted := True;
  if Assigned(Manager^.Aux.Hotplug) then
    Manager^.Aux.Hotplug(Manager^.Aux.Context);
end;

{ drm_dp_mst_up_req_work: outside a reply wait, in order. }
procedure ProcessUpRequests(Manager: PDpMstManager);
var
  Request: TDpUpRequest;
  Header: TDpSidebandHeader;
  Index: LongInt;
begin
  if Manager^.Waiting or Manager^.ProcessingUp then
    Exit;
  Manager^.ProcessingUp := True;
  while Manager^.PendingUpCount > 0 do
  begin
    Request := Manager^.PendingUp[0];
    Header := Manager^.PendingUpHeader[0];
    for Index := 1 to Manager^.PendingUpCount - 1 do
    begin
      Manager^.PendingUp[Index - 1] := Manager^.PendingUp[Index];
      Manager^.PendingUpHeader[Index - 1] := Manager^.PendingUpHeader[Index];
    end;
    Dec(Manager^.PendingUpCount);
    ProcessUpRequest(Manager, Request, Header);
  end;
  Manager^.ProcessingUp := False;
end;

function DpMstHandleEsi(Manager: PDpMstManager; Esi: PByte; Ack: PByte; out Handled: Boolean): LongInt;
var
  SinkCount: LongInt;
begin
  Result := 0;
  Handled := False;
  { DP_GET_SINK_COUNT: bit 7 to bit 6, bits 0-5. }
  SinkCount := ((Esi[0] and $80) shr 1) or (Esi[0] and $3F);
  if SinkCount <> Manager^.SinkCount then
  begin
    Manager^.SinkCount := SinkCount;
    Handled := True;
  end;
  if Manager^.ResetReceiveState then
  begin
    Manager^.ResetReceiveState := False;
    ResetDpSidebandReceive(Manager^.DownReply);
    ResetDpSidebandReceive(Manager^.UpRequest);
  end;
  if (Esi[1] and DpDownReplyMessageReady) <> 0 then
  begin
    HandleDownReply(Manager);
    Handled := True;
    Ack[1] := Ack[1] or DpDownReplyMessageReady;
  end;
  if (Esi[1] and DpUpRequestMessageReady) <> 0 then
  begin
    HandleUpRequest(Manager);
    Handled := True;
    Ack[1] := Ack[1] or DpUpRequestMessageReady;
  end;
end;

function DpMstPollEsi(Manager: PDpMstManager): Boolean;
var
  Esi: array[0..3] of Byte;
  Ack: array[0..3] of Byte;
  Handled: Boolean;
begin
  Result := False;
  if AuxRead(Manager, DpcdSinkCountEsi, @Esi[0], 4) < 0 then
    Exit;
  ZeroMemory(@Ack[0], SizeOf(Ack));
  DpMstHandleEsi(Manager, @Esi[0], @Ack[0], Handled);
  { intel_dp_ack_sink_irq_esi: ESI0 and the two after it. }
  if (Ack[1] or Ack[2] or Ack[3]) <> 0 then
    AuxWrite(Manager, DpcdDeviceServiceIrqVectorEsi0, @Ack[1], 3);
  Result := (Ack[1] and (DpDownReplyMessageReady or DpUpRequestMessageReady)) <> 0;
  ProcessUpRequests(Manager);
end;

function DpMstSetMst(Manager: PDpMstManager; Enable: Boolean): LongInt;
var
  Rad: array[0..7] of Byte;
  Index: LongInt;
begin
  Result := 0;
  if Enable = Manager^.MstState then
    Exit;
  Manager^.MstState := Enable;
  if Enable then
  begin
    Result := AuxRead(Manager, 0, @Manager^.Dpcd[0], SizeOf(Manager^.Dpcd));
    if Result < 0 then
      Exit;
    ZeroMemory(@Rad[0], SizeOf(Rad));
    for Index := 0 to DpMstMaximumBranches - 1 do
      Manager^.Branches[Index].InUse := False;
    AddBranch(Manager, 1, Rad, DpMstNoBranch, 0);
    Result := AuxWriteByte(Manager, DpcdMstmControl, DpMstEnable or DpUpRequestEnable or DpUpstreamIsSource);
    if Result < 0 then
      Exit;
    { The reset payload. }
    DpDpcdWritePayload(Manager, 0, 0, $3F);
    Manager^.ProbeWanted := True;
    Result := 0;
  end
  else
  begin
    RemoveBranch(Manager, 0);
    AuxWriteByte(Manager, DpcdMstmControl, 0);
    Manager^.PayloadIdTableCleared := False;
    Manager^.ResetReceiveState := True;
    Result := 0;
  end;
end;

function DpMstListSinks(Manager: PDpMstManager; out Branches: array of LongInt; out Ports: array of Byte): LongInt;
var
  Count: LongInt;

  procedure Walk(Branch: LongInt);
  var
    Index: LongInt;
    Port: PDpMstPort;
  begin
    if DpMstBranchOf(Manager, Branch) = nil then
      Exit;
    for Index := 0 to DpMstMaximumPorts - 1 do
    begin
      Port := @Manager^.Branches[Branch].Ports[Index];
      if not Port^.InUse or Port^.Input then
        Continue;
      if Port^.Branch <> DpMstNoBranch then
        Walk(Port^.Branch)
      else if Port^.DisplayPortPlugged and (Count <= High(Ports)) and (Count <= High(Branches)) then
      begin
        Branches[Count] := Branch;
        Ports[Count] := Port^.PortNumber;
        Inc(Count);
      end;
    end;
  end;

begin
  Count := 0;
  Walk(0);
  Result := Count;
end;

function DpMstRemoteDpcdRead(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Offset: LongWord;
  Buffer: PByte; Count: Byte): LongInt;
var
  Transmit: TDpSidebandTransmit;
begin
  if DpMstBranchOf(Manager, Branch) = nil then
    Exit(DpMstErrorIo);
  ZeroMemory(@Transmit, SizeOf(Transmit));
  BuildDpDpcdRead(Transmit, PortNumber, Offset, Count);
  Result := Transact(Manager, Transmit, Branch);
  if Result < 0 then
    Exit;
  if Manager^.Reply.ReplyType = DpSidebandReplyNak then
    Exit(DpMstErrorIo);
  if Manager^.Reply.PortNumber <> PortNumber then
    Exit(DpMstErrorInvalid);
  if Manager^.Reply.ByteCount <> Count then
    Exit(DpMstErrorInvalid);
  CopyMemory(Buffer, @Manager^.Reply.Bytes[0], Count);
  Result := Count;
end;

function DpMstRemoteDpcdWrite(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Offset: LongWord;
  Buffer: PByte; Count: Byte): LongInt;
var
  Transmit: TDpSidebandTransmit;
begin
  if DpMstBranchOf(Manager, Branch) = nil then
    Exit(DpMstErrorIo);
  ZeroMemory(@Transmit, SizeOf(Transmit));
  BuildDpDpcdWrite(Transmit, PortNumber, Offset, Count, Buffer);
  Result := Transact(Manager, Transmit, Branch);
  if Result < 0 then
    Exit;
  if Manager^.Reply.ReplyType = DpSidebandReplyNak then
    Exit(DpMstErrorIo);
  Result := Count;
end;

function DpMstReadEdidBlock(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Block: LongInt;
  Buffer: PByte): LongInt;
var
  Request: TDpSidebandRequest;
  Transmit: TDpSidebandTransmit;
  Segment: Byte;
  Offset: Byte;
  Count: LongInt;
begin
  if DpMstBranchOf(Manager, Branch) = nil then
    Exit(DpMstErrorIo);
  { drm_do_probe_ddc_edid's messages through drm_dp_mst_i2c_read: the
    segment (when not 0) and the offset written, then 128 bytes read. }
  ZeroMemory(@Request, SizeOf(Request));
  Request.RequestType := DpRemoteI2cRead;
  Request.PortNumber := PortNumber;
  Segment := Block shr 1;
  Offset := Byte((Block and 1) * 128);
  Count := 0;
  if Segment <> 0 then
  begin
    Request.Transactions[Count].DeviceId := $30;
    Request.Transactions[Count].ByteCount := 1;
    Request.Transactions[Count].Bytes := @Segment;
    Request.Transactions[Count].NoStopBit := True;
    Inc(Count);
  end;
  Request.Transactions[Count].DeviceId := $50;
  Request.Transactions[Count].ByteCount := 1;
  Request.Transactions[Count].Bytes := @Offset;
  Request.Transactions[Count].NoStopBit := True;
  Inc(Count);
  Request.TransactionCount := Count;
  Request.ReadDeviceId := $50;
  Request.ReadByteCount := 128;
  ZeroMemory(@Transmit, SizeOf(Transmit));
  EncodeDpSidebandRequest(Request, Transmit);
  Result := Transact(Manager, Transmit, Branch);
  if Result < 0 then
    Exit;
  if Manager^.Reply.ReplyType = DpSidebandReplyNak then
    Exit(DpMstErrorRemoteIo);
  if Manager^.Reply.ByteCount <> 128 then
    Exit(DpMstErrorIo);
  CopyMemory(Buffer, @Manager^.Reply.Bytes[0], 128);
  Result := 128;
end;

procedure DpMstSetLink(Manager: PDpMstManager; LinkRate, LaneCount: LongInt; LinkEncodingCapability: Byte);
begin
  DpMstUpdateSlots(LinkEncodingCapability, Manager^.TotalSlots, Manager^.StartSlot);
  Manager^.PbnDivider := DpVcPayloadBandwidth(LinkRate, LaneCount);
end;

function DpMstAllocatePayload(Manager: PDpMstManager; Branch: LongInt; PortNumber: Byte; Pbn: LongInt):
  PDpMstPayload;
var
  Index: LongInt;
  Slots: LongInt;
  Used: LongInt;
  Vcpi: LongInt;
  Taken: Boolean;
begin
  Result := nil;
  Slots := DpTimeSlotsForPbn(Pbn, Manager^.PbnDivider);
  Used := 0;
  for Index := 0 to DpMstMaximumPayloads - 1 do
    if Manager^.Payloads[Index].InUse then
      Inc(Used, Manager^.Payloads[Index].TimeSlots);
  { drm_dp_mst_atomic_check_payload_alloc_limits. }
  if (Slots <= 0) or (Used + Slots > Manager^.TotalSlots) then
    Exit;
  { The lowest free VCPI from 1 (drm_dp_atomic_find_time_slots). }
  for Vcpi := 1 to DpMstMaximumPayloads do
  begin
    Taken := False;
    for Index := 0 to DpMstMaximumPayloads - 1 do
      if Manager^.Payloads[Index].InUse and (Manager^.Payloads[Index].Vcpi = Vcpi) then
        Taken := True;
    if Taken then
      Continue;
    for Index := 0 to DpMstMaximumPayloads - 1 do
      if not Manager^.Payloads[Index].InUse then
      begin
        Result := @Manager^.Payloads[Index];
        ZeroMemory(Result, SizeOf(Result^));
        Result^.InUse := True;
        Result^.Branch := Branch;
        Result^.PortNumber := PortNumber;
        Result^.Vcpi := Vcpi;
        Result^.Pbn := Pbn;
        Result^.TimeSlots := Slots;
        Result^.VcStartSlot := -1;
        Exit;
      end;
    Exit;
  end;
end;

function DpDpcdWritePayload(Manager: PDpMstManager; Vcpi, StartSlot, SlotCount: Byte): LongInt;
var
  Allocation: array[0..2] of Byte;
  Status: Byte;
  Retries: LongInt;
begin
  AuxWriteByte(Manager, DpcdPayloadTableUpdateStatus, DpPayloadTableUpdated);
  Allocation[0] := Vcpi;
  Allocation[1] := StartSlot;
  Allocation[2] := SlotCount;
  Result := AuxWrite(Manager, DpcdPayloadAllocateSet, @Allocation[0], 3);
  if Result < 0 then
    Exit;
  Retries := 0;
  repeat
    Result := AuxRead(Manager, DpcdPayloadTableUpdateStatus, @Status, 1);
    if Result < 0 then
      Exit;
    if (Status and DpPayloadTableUpdated) <> 0 then
      Exit(0);
    Inc(Retries);
    if Retries >= 20 then
      Exit(DpMstErrorInvalid);
    SleepFor(Manager, 10);
  until False;
end;

function PortIsInTopology(Manager: PDpMstManager; Payload: PDpMstPayload): Boolean;
begin
  Result := DpMstFindPort(Manager, Payload^.Branch, Payload^.PortNumber) <> nil;
end;

function DpMstAddPayloadPart1(Manager: PDpMstManager; Payload: PDpMstPayload): LongInt;
begin
  if Manager^.PayloadCount = 0 then
    Manager^.NextStartSlot := Manager^.StartSlot;
  Payload^.VcStartSlot := Manager^.NextStartSlot;
  Inc(Manager^.PayloadCount);
  Inc(Manager^.NextStartSlot, Payload^.TimeSlots);
  Payload^.Status := DpPayloadAllocationLocal;
  if not PortIsInTopology(Manager, Payload) then
    Exit(DpMstErrorIo);
  Result := DpDpcdWritePayload(Manager, Payload^.Vcpi, Payload^.VcStartSlot, Payload^.TimeSlots);
  if Result < 0 then
    Exit;
  Payload^.Status := DpPayloadAllocationDfp;
end;

function DpMstCheckActStatus(Manager: PDpMstManager): LongInt;
var
  Status: Byte;
  Waited: LongWord;
begin
  { readx_poll_timeout every 200 us up to 3 s: here every 1 ms. }
  Waited := 0;
  repeat
    Result := AuxRead(Manager, DpcdPayloadTableUpdateStatus, @Status, 1);
    if Result < 0 then
      Exit;
    if (Status and DpPayloadActHandled) <> 0 then
      Exit(0);
    if Waited >= DpMstActTimeoutMilliseconds then
      Exit(DpMstErrorInvalid);
    SleepFor(Manager, 1);
    Inc(Waited);
  until False;
end;

{ drm_dp_payload_send_msg. }
function SendPayloadMessage(Manager: PDpMstManager; Payload: PDpMstPayload; Pbn: LongInt): LongInt;
var
  Transmit: TDpSidebandTransmit;
  Port: PDpMstPort;
  SdpStreams: Byte;
begin
  Port := DpMstFindPort(Manager, Payload^.Branch, Payload^.PortNumber);
  if Port = nil then
    Exit(DpMstErrorInvalid);
  SdpStreams := Port^.SdpStreams;
  ZeroMemory(@Transmit, SizeOf(Transmit));
  BuildDpAllocatePayload(Transmit, Payload^.PortNumber, Payload^.Vcpi, Word(Pbn), SdpStreams);
  Result := Transact(Manager, Transmit, Payload^.Branch);
  if Result > 0 then
  begin
    if Manager^.Reply.ReplyType = DpSidebandReplyNak then
      Result := DpMstErrorInvalid
    else
      Result := 0;
  end;
end;

function DpMstAddPayloadPart2(Manager: PDpMstManager; Payload: PDpMstPayload): LongInt;
begin
  if Payload^.Status <> DpPayloadAllocationDfp then
    Exit(DpMstErrorIo);
  Result := SendPayloadMessage(Manager, Payload, Payload^.Pbn);
  if Result >= 0 then
    Payload^.Status := DpPayloadAllocationRemote;
end;

procedure DpMstRemovePayloadPart1(Manager: PDpMstManager; Payload: PDpMstPayload);
begin
  if PortIsInTopology(Manager, Payload) then
  begin
    if Payload^.Status = DpPayloadAllocationRemote then
    begin
      SendPayloadMessage(Manager, Payload, 0);
      Payload^.Status := DpPayloadAllocationDfp;
    end;
    if Payload^.Status = DpPayloadAllocationDfp then
      DpDpcdWritePayload(Manager, Payload^.Vcpi, Payload^.VcStartSlot, 0);
  end;
  Payload^.Status := DpPayloadAllocationLocal;
end;

procedure DpMstRemovePayloadPart2(Manager: PDpMstManager; Payload: PDpMstPayload);
var
  Index: LongInt;
begin
  for Index := 0 to DpMstMaximumPayloads - 1 do
    if Manager^.Payloads[Index].InUse and (@Manager^.Payloads[Index] <> Payload) and
       (Manager^.Payloads[Index].VcStartSlot > Payload^.VcStartSlot) then
      Dec(Manager^.Payloads[Index].VcStartSlot, Payload^.TimeSlots);
  Payload^.VcStartSlot := -1;
  Dec(Manager^.PayloadCount);
  Dec(Manager^.NextStartSlot, Payload^.TimeSlots);
  Payload^.Status := DpPayloadAllocationNone;
end;

procedure DpMstReleasePayload(Manager: PDpMstManager; Payload: PDpMstPayload);
begin
  if Payload <> nil then
    Payload^.InUse := False;
end;

end.
