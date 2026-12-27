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
  MEI clients (Linux 7.3.7's client.c): the firmware's clients as the
  enumeration found them (me_clients, the last added first), the
  host's clients (file_list) and their connections. Connects and
  disconnects are request blocks on the device's control lists: on
  ctrl_wr_list until the host buffer takes them, then on ctrl_rd_list
  until the firmware answers; the interrupt thread writes those that
  had to wait (mei_cl_irq_connect, mei_cl_irq_disconnect,
  mei_cl_irq_disconnect_rsp). Device lock held throughout.
}
unit Drivers.MeiClients;

{$mode objfpc}

interface

uses
  Drivers.MeiTypes;

{ The firmware's clients (mei_me_cl_*). }
function MeiAddMeClient(Device: PMeiDevice; constref Properties: TMeiClientProperties; ClientId: Byte): LongInt;
function MeiMeClientById(Device: PMeiDevice; ClientId: Byte): PMeiMeClient;
function MeiMeClientByUuid(Device: PMeiDevice; constref Uuid: TMeiUuid): PMeiMeClient;
procedure MeiRemoveMeClient(Device: PMeiDevice; MeClient: PMeiMeClient);
procedure MeiRemoveAllMeClients(Device: PMeiDevice);

function MeiClientHostAddress(Client: PMeiHostClient): Byte;
function MeiClientMeId(Client: PMeiHostClient): Byte;
function MeiClientIsFixed(Client: PMeiHostClient): Boolean;
function MeiClientIsSingleReceiveBuffer(Client: PMeiHostClient): Boolean;
function MeiClientIsConnected(Client: PMeiHostClient): Boolean;
function MeiClientMtu(Client: PMeiHostClient): LongWord;
{ mei_hbm_cl_find_by_cmd and the read handler's search of file_list. }
function MeiFindClientByAddress(Device: PMeiDevice; MeAddress, HostAddress: Byte): PMeiHostClient;

{ mei_cl_init. }
procedure MeiInitializeClient(Client: PMeiHostClient; Device: PMeiDevice);
{ mei_cl_link and mei_cl_unlink. }
function MeiLinkClient(Client: PMeiHostClient): LongInt;
procedure MeiUnlinkClient(Client: PMeiHostClient);
function MeiAcquireHostBuffer(Device: PMeiDevice): Boolean;
procedure MeiSetClientDisconnected(Client: PMeiHostClient);
procedure MeiDisconnectAllClients(Device: PMeiDevice);
{ mei_cl_wake_all. }
procedure MeiWakeClient(Client: PMeiHostClient);

{ These wait for the firmware (the lock released meanwhile). }
function MeiConnectClient(Client: PMeiHostClient; MeClient: PMeiMeClient; Owner: Pointer): LongInt;
function MeiDisconnectClient(Client: PMeiHostClient): LongInt;

{ The room for a control message of MessageBytes (mei_hbm2slots): 0,
  -EOVERFLOW or -EMSGSIZE. }
function MeiHostSlotsFor(Device: PMeiDevice; MessageBytes: LongWord): LongInt;
{ The interrupt thread's control messages: a request that fails goes
  to Completed. }
function MeiIrqConnect(Client: PMeiHostClient; Request: PMeiRequest; var Completed: TMeiRequestList): LongInt;
function MeiIrqDisconnect(Client: PMeiHostClient; Request: PMeiRequest; var Completed: TMeiRequestList): LongInt;
function MeiIrqDisconnectAnswer(Client: PMeiHostClient; Request: PMeiRequest;
  var Completed: TMeiRequestList): LongInt;

implementation

uses
  Runtime.Memory,
  Drivers.MeiHardware,
  Drivers.MeiHbm,
  Drivers.MeiRequests;

const
  ConnectRequestBytes = 4;

{ --- The firmware's clients ------------------------------------------------- }

function MeiMeClientById(Device: PMeiDevice; ClientId: Byte): PMeiMeClient;
begin
  Result := nil;
  if Device^.MeClients[ClientId].Active then
    Result := @Device^.MeClients[ClientId];
end;

function MeiMeClientByUuid(Device: PMeiDevice; constref Uuid: TMeiUuid): PMeiMeClient;
var
  Index: Integer;
begin
  for Index := 0 to Device^.MeClientCount - 1 do
  begin
    Result := @Device^.MeClients[Device^.MeClientOrder[Index]];
    if MeiUuidEqual(Result^.Properties.ProtocolName, Uuid) then
      Exit;
  end;
  Result := nil;
end;

procedure MeiRemoveMeClient(Device: PMeiDevice; MeClient: PMeiMeClient);
var
  Index, Kept: Integer;
begin
  if not MeClient^.Active then
    Exit;
  MeClient^.Active := False;
  Kept := 0;
  for Index := 0 to Device^.MeClientCount - 1 do
    if Device^.MeClientOrder[Index] <> MeClient^.ClientId then
    begin
      Device^.MeClientOrder[Kept] := Device^.MeClientOrder[Index];
      Inc(Kept);
    end;
  Device^.MeClientCount := Kept;
end;

function MeiAddMeClient(Device: PMeiDevice; constref Properties: TMeiClientProperties; ClientId: Byte): LongInt;
var
  Existing: PMeiMeClient;
  Index: Integer;
begin
  { mei_hbm_me_cl_add: one client per uuid. }
  Existing := MeiMeClientByUuid(Device, Properties.ProtocolName);
  if Existing <> nil then
    MeiRemoveMeClient(Device, Existing);
  { The same id again (enumerated twice): its old entry goes. }
  MeiRemoveMeClient(Device, @Device^.MeClients[ClientId]);
  with Device^.MeClients[ClientId] do
  begin
    Active := True;
    ConnectCount := 0;
    TransmitCredits := 0;
    BusAdded := False;
  end;
  Device^.MeClients[ClientId].Properties := Properties;
  Device^.MeClients[ClientId].ClientId := ClientId;
  { list_add: at the head. }
  for Index := Device^.MeClientCount downto 1 do
    Device^.MeClientOrder[Index] := Device^.MeClientOrder[Index - 1];
  Device^.MeClientOrder[0] := ClientId;
  Inc(Device^.MeClientCount);
  Result := 0;
end;

procedure MeiRemoveAllMeClients(Device: PMeiDevice);
var
  Index: Integer;
begin
  for Index := 0 to MeiClientsMaximum - 1 do
    Device^.MeClients[Index].Active := False;
  Device^.MeClientCount := 0;
end;

{ --- Host clients ------------------------------------------------------------ }

function MeiClientIsFixed(Client: PMeiHostClient): Boolean;
begin
  Result := (Client^.MeClient <> nil) and (Client^.MeClient^.Properties.FixedAddress <> 0);
end;

function MeiClientIsSingleReceiveBuffer(Client: PMeiHostClient): Boolean;
begin
  Result := (Client^.MeClient <> nil) and ((Client^.MeClient^.Properties.Flags and 1) <> 0);
end;

function MeiClientHostAddress(Client: PMeiHostClient): Byte;
begin
  if MeiClientIsFixed(Client) then
    Result := 0
  else
    Result := Client^.HostId;
end;

function MeiClientMeId(Client: PMeiHostClient): Byte;
begin
  Result := 0;
  if Client^.MeClient <> nil then
    Result := Client^.MeClient^.ClientId;
end;

function MeiClientIsConnected(Client: PMeiHostClient): Boolean;
begin
  Result := Client^.State = MeiFileConnected;
end;

function MeiClientMtu(Client: PMeiHostClient): LongWord;
begin
  Result := 0;
  if Client^.MeClient <> nil then
    Result := Client^.MeClient^.Properties.MaximumMessageLength;
end;

function MeiFindClientByAddress(Device: PMeiDevice; MeAddress, HostAddress: Byte): PMeiHostClient;
begin
  Result := Device^.HostClients;
  while Result <> nil do
  begin
    if (MeiClientHostAddress(Result) = HostAddress) and (MeiClientMeId(Result) = MeAddress) then
      Exit;
    Result := Result^.Next;
  end;
end;

procedure MeiInitializeClient(Client: PMeiHostClient; Device: PMeiDevice);
begin
  ZeroMemory(Client, SizeOf(TMeiHostClient));
  MeiInitializeList(Client^.ReadPending);
  MeiInitializeList(Client^.ReadCompleted);
  Client^.WritingState := MeiWriteIdle;
  Client^.State := MeiFileUninitialized;
  Client^.Device := Device;
end;

function MeiLinkClient(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
  Id: Integer;
  Link: ^PMeiHostClient;
begin
  Device := Client^.Device;
  Id := 0;
  while (Id < MeiClientsMaximum) and ((Device^.HostClientMap[Id shr 3] and (1 shl (Id and 7))) <> 0) do
    Inc(Id);
  if Id >= MeiClientsMaximum then
  begin
    MeiSayNumber(Device, 'id exceeded ', MeiClientsMaximum);
    Exit(MeiErrorTooManyFiles);
  end;
  if Device^.OpenHandleCount >= MeiOpenHandlesMaximum then
  begin
    MeiSayNumber(Device, 'open_handle_count exceeded ', MeiOpenHandlesMaximum);
    Exit(MeiErrorTooManyFiles);
  end;
  Inc(Device^.OpenHandleCount);
  Client^.HostId := Id;
  { list_add_tail. }
  Client^.Next := nil;
  Link := @Device^.HostClients;
  while Link^ <> nil do
    Link := @Link^^.Next;
  Link^ := Client;
  Device^.HostClientMap[Id shr 3] := Device^.HostClientMap[Id shr 3] or (1 shl (Id and 7));
  Client^.State := MeiFileInitializing;
  Result := 0;
end;

procedure MeiUnlinkClient(Client: PMeiHostClient);
var
  Device: PMeiDevice;
  Link: ^PMeiHostClient;
begin
  Device := Client^.Device;
  if Client^.State = MeiFileUninitialized then
    Exit;
  if Device^.OpenHandleCount > 0 then
    Dec(Device^.OpenHandleCount);
  { Bit 0 stays: the bus messages' address. }
  if Client^.HostId <> 0 then
    Device^.HostClientMap[Client^.HostId shr 3] := Device^.HostClientMap[Client^.HostId shr 3] and
      not (1 shl (Client^.HostId and 7));
  Link := @Device^.HostClients;
  while Link^ <> nil do
  begin
    if Link^ = Client then
    begin
      Link^ := Client^.Next;
      Break;
    end;
    Link := @Link^^.Next;
  end;
  Client^.Next := nil;
  Client^.State := MeiFileUninitialized;
  Client^.WritingState := MeiWriteIdle;
end;

function MeiAcquireHostBuffer(Device: PMeiDevice): Boolean;
begin
  if (Device^.PowerGateState = MeiPowerGateOn) or MeiPowerGateInTransition(Device) then
    Exit(False);
  if not Device^.HostBufferReady then
    Exit(False);
  Device^.HostBufferReady := False;
  Result := True;
end;

procedure MeiWakeClient(Client: PMeiHostClient);
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  Device^.Wake(Device);
  if Device^.ClientChanged <> nil then
    Device^.ClientChanged(Client);
end;

procedure MeiSetClientDisconnected(Client: PMeiHostClient);
var
  Device: PMeiDevice;
  MeClient: PMeiMeClient;
begin
  Device := Client^.Device;
  if (Client^.State = MeiFileDisconnected) or (Client^.State <= MeiFileInitializing) then
    Exit;
  Client^.State := MeiFileDisconnected;
  MeiFreeClientTransmits(Device^.WriteList, Client, nil);
  MeiFreeClientTransmits(Device^.WriteWaitingList, Client, nil);
  MeiFlushClientList(Device^.ControlReadList, Client);
  MeiFlushClientList(Device^.ControlWriteList, Client);
  MeiWakeClient(Client);
  Client^.ReceiveCredits := 0;
  Client^.TransmitCredits := 0;
  Client^.TimerCount := 0;
  MeClient := Client^.MeClient;
  if MeClient = nil then
    Exit;
  if MeClient^.ConnectCount > 0 then
    Dec(MeClient^.ConnectCount);
  if MeClient^.ConnectCount = 0 then
    MeClient^.TransmitCredits := 0;
  Client^.MeClient := nil;
end;

procedure MeiDisconnectAllClients(Device: PMeiDevice);
var
  Client: PMeiHostClient;
begin
  Client := Device^.HostClients;
  while Client <> nil do
  begin
    MeiSetClientDisconnected(Client);
    Client := Client^.Next;
  end;
end;

function MeiHostSlotsFor(Device: PMeiDevice; MessageBytes: LongWord): LongInt;
var
  Slots: LongInt;
begin
  { mei_hbm2slots: the header and the message. }
  Slots := MeiHostBufferEmptySlots(Device);
  if Slots < 0 then
    Exit(MeiErrorOverflow);
  if LongWord(Slots) < MeiDataToSlots(4 + MessageBytes) then
    Exit(MeiErrorMessageSize);
  Result := 0;
end;

{ --- Disconnecting ------------------------------------------------------------ }

function SendDisconnect(Client: PMeiHostClient; Request: PMeiRequest): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  Result := MeiHbmDisconnectRequest(Device, Client);
  Client^.Status := Result;
  if Result <> 0 then
  begin
    Client^.State := MeiFileDisconnectReply;
    Exit;
  end;
  MeiMoveToList(Request, Device^.ControlReadList);
  Client^.TimerCount := MeiConnectTicks;
  Device^.ScheduleTimer(Device);
end;

function MeiIrqDisconnect(Client: PMeiHostClient; Request: PMeiRequest; var Completed: TMeiRequestList): LongInt;
begin
  Result := MeiHostSlotsFor(Client^.Device, ConnectRequestBytes);
  if Result <> 0 then
    Exit;
  Result := SendDisconnect(Client, Request);
  if Result <> 0 then
    MeiMoveToList(Request, Completed);
end;

function DisconnectArrived(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := PMeiHostClient(Context)^.State in [MeiFileDisconnectReply, MeiFileDisconnected];
end;

{ __mei_cl_disconnect. }
function DisconnectNow(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
  Request: PMeiRequest;
begin
  Device := Client^.Device;
  Client^.State := MeiFileDisconnecting;
  Request := MeiEnqueueControl(Client, 0, MeiOperationDisconnect, nil);
  Result := MeiErrorNoMemory;
  if Request <> nil then
  begin
    Result := 0;
    if MeiAcquireHostBuffer(Device) then
    begin
      Result := SendDisconnect(Client, Request);
      if Result <> 0 then
        MeiSay(Device, 'failed to disconnect.');
    end;
    if Result = 0 then
    begin
      MeiWaitUntil(Device, @DisconnectArrived, Client, MeiClientConnectMilliseconds);
      Result := Client^.Status;
      if not DisconnectArrived(Device, Client) then
        Result := MeiErrorTimerExpired;
    end;
  end;
  { Disconnected on an error too. }
  MeiSetClientDisconnected(Client);
  MeiFreeRequest(Request);
end;

function MeiDisconnectClient(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  if not MeiClientIsConnected(Client) then
    Exit(0);
  if MeiClientIsFixed(Client) or (Device^.State in [MeiStatePoweringDown, MeiStatePowerDown]) then
  begin
    MeiSetClientDisconnected(Client);
    Exit(0);
  end;
  Result := DisconnectNow(Client);
end;

function MeiIrqDisconnectAnswer(Client: PMeiHostClient; Request: PMeiRequest;
  var Completed: TMeiRequestList): LongInt;
begin
  Result := MeiHostSlotsFor(Client^.Device, ConnectRequestBytes);
  if Result <> 0 then
    Exit;
  Result := MeiHbmDisconnectAnswer(Client^.Device, Client);
  MeiMoveToList(Request, Completed);
end;

{ --- Connecting --------------------------------------------------------------- }

function OtherIsConnecting(Client: PMeiHostClient): Boolean;
var
  Request: PMeiRequest;
begin
  Request := Client^.Device^.ControlReadList.First;
  while Request <> nil do
  begin
    if (Request^.Operation = MeiOperationConnect) and (MeiClientMeId(Client) = MeiClientMeId(Request^.Client)) then
      Exit(True);
    Request := Request^.Next;
  end;
  Result := False;
end;

function SendConnect(Client: PMeiHostClient; Request: PMeiRequest): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  Result := MeiHbmConnectRequest(Device, Client);
  Client^.Status := Result;
  if Result <> 0 then
  begin
    Client^.State := MeiFileDisconnectReply;
    Exit;
  end;
  MeiMoveToList(Request, Device^.ControlReadList);
  Client^.TimerCount := MeiConnectTicks;
  Device^.ScheduleTimer(Device);
end;

function MeiIrqConnect(Client: PMeiHostClient; Request: PMeiRequest; var Completed: TMeiRequestList): LongInt;
begin
  if OtherIsConnecting(Client) then
    Exit(0);
  Result := MeiHostSlotsFor(Client^.Device, ConnectRequestBytes);
  if Result <> 0 then
    Exit;
  Result := SendConnect(Client, Request);
  if Result <> 0 then
    MeiMoveToList(Request, Completed);
end;

function ConnectSettled(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := PMeiHostClient(Context)^.State in [MeiFileConnected, MeiFileDisconnected,
    MeiFileDisconnectRequired, MeiFileDisconnectReply];
end;

{ mei_cl_set_connecting. }
function SetConnecting(Client: PMeiHostClient; MeClient: PMeiMeClient): LongInt;
begin
  if (MeClient = nil) or not MeClient^.Active then
    Exit(MeiErrorNoEntry);
  { Only one connection to a fixed address client. }
  if (MeClient^.Properties.FixedAddress <> 0) and (MeClient^.ConnectCount <> 0) then
    Exit(MeiErrorBusy);
  Client^.MeClient := MeClient;
  Client^.State := MeiFileConnecting;
  Inc(MeClient^.ConnectCount);
  Result := 0;
end;

function MeiConnectClient(Client: PMeiHostClient; MeClient: PMeiMeClient; Owner: Pointer): LongInt;
var
  Device: PMeiDevice;
  Request: PMeiRequest;
begin
  Device := Client^.Device;
  Result := SetConnecting(Client, MeClient);
  if (Result = 0) and MeiClientIsFixed(Client) then
    Client^.State := MeiFileConnected
  else if Result = 0 then
  begin
    Request := MeiEnqueueControl(Client, 0, MeiOperationConnect, Owner);
    if Request = nil then
      Result := MeiErrorNoMemory
    else
    begin
      { The host buffer is taken last: nothing to undo. }
      if not OtherIsConnecting(Client) and MeiAcquireHostBuffer(Device) then
        Result := SendConnect(Client, Request);
      if Result = 0 then
      begin
        MeiWaitUntil(Device, @ConnectSettled, Client, MeiClientConnectMilliseconds);
        if not MeiClientIsConnected(Client) and (Client^.State = MeiFileDisconnectRequired) then
        begin
          MeiFlushClientList(Device^.ControlReadList, Client);
          MeiFlushClientList(Device^.ControlWriteList, Client);
          { Its failure ends in a link reset anyway. }
          DisconnectNow(Client);
          Result := MeiErrorFault;
        end
        else
        begin
          { Timed out, or something went really wrong. }
          if not MeiClientIsConnected(Client) and (Client^.Status = 0) then
            Client^.Status := MeiErrorFault;
          Result := Client^.Status;
        end;
      end;
      MeiFreeRequest(Request);
    end;
  end;
  if not MeiClientIsConnected(Client) then
    MeiSetClientDisconnected(Client);
end;

end.
