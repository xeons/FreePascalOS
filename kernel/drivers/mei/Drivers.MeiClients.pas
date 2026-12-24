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
  enumeration found them, the host's clients and their connections,
  flow control credits, reads and writes, and the control messages the
  interrupt thread writes when the host buffer is free. Completions run
  at once rather than from a list at the end of the thread handler;
  their waiters need the device lock anyway, which the handler holds.
  The DMA ring (dma_size 0 for the PCH8 configuration), virtual tags
  and client DMA are not used.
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
function MeiClientIsConnected(Client: PMeiHostClient): Boolean;
function MeiClientMtu(Client: PMeiHostClient): LongWord;
function MeiFindClientByAddress(Device: PMeiDevice; MeAddress, HostAddress: Byte): PMeiHostClient;

procedure MeiInitializeClient(Client: PMeiHostClient; Device: PMeiDevice);
function MeiLinkClient(Client: PMeiHostClient): LongInt;
procedure MeiUnlinkClient(Client: PMeiHostClient);
function MeiAcquireHostBuffer(Device: PMeiDevice): Boolean;
procedure MeiSetClientDisconnected(Client: PMeiHostClient);
procedure MeiDisconnectAllClients(Device: PMeiDevice);

{ Device lock held; these wait for the firmware. }
function MeiConnectClient(Client: PMeiHostClient; MeClient: PMeiMeClient): LongInt;
function MeiDisconnectClient(Client: PMeiHostClient): LongInt;
procedure MeiConnectTimedOut(Client: PMeiHostClient);

{ For Drivers.MeiTransfers: the control messages' room (mei_hbm2slots),
  sending them, and whether another client's connect is in flight. }
function MeiHostSlotsFor(Device: PMeiDevice; MessageBytes: LongWord): LongInt;
function MeiSendConnect(Client: PMeiHostClient): LongInt;
function MeiSendDisconnect(Client: PMeiHostClient): LongInt;
function MeiOtherIsConnecting(Client: PMeiHostClient): Boolean;

implementation

uses
  Runtime.Memory,
  Drivers.MeiHardware,
  Drivers.MeiHbm;

function MeiAddMeClient(Device: PMeiDevice; constref Properties: TMeiClientProperties; ClientId: Byte): LongInt;
var
  Existing: PMeiMeClient;
begin
  Existing := MeiMeClientByUuid(Device, Properties.ProtocolName);
  if Existing <> nil then
    MeiRemoveMeClient(Device, Existing);
  with Device^.MeClients[ClientId] do
  begin
    Active := True;
    ConnectCount := 0;
    TransmitCredits := 0;
    BusAdded := False;
  end;
  Device^.MeClients[ClientId].Properties := Properties;
  Device^.MeClients[ClientId].ClientId := ClientId;
  Device^.MeClientOrder[Device^.MeClientCount] := ClientId;
  Inc(Device^.MeClientCount);
  Result := 0;
end;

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

procedure MeiRemoveAllMeClients(Device: PMeiDevice);
var
  Index: Integer;
begin
  for Index := 0 to MeiClientsMaximum - 1 do
    Device^.MeClients[Index].Active := False;
  Device^.MeClientCount := 0;
end;

function MeiClientIsFixed(Client: PMeiHostClient): Boolean;
begin
  Result := (Client^.MeClient <> nil) and (Client^.MeClient^.Properties.FixedAddress <> 0);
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
  ZeroMemory(Client, SizeOf(TMeiHostClient) - MeiClientBufferBytes);
  Client^.Device := Device;
end;

function MeiLinkClient(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
  Id: Integer;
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
  Client^.Next := Device^.HostClients;
  Device^.HostClients := Client;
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

procedure MeiSetClientDisconnected(Client: PMeiHostClient);
var
  MeClient: PMeiMeClient;
begin
  if (Client^.State = MeiFileDisconnected) or (Client^.State <= MeiFileInitializing) then
    Exit;
  Client^.State := MeiFileDisconnected;
  { The write lists, the control lists. }
  Client^.WriteQueued := False;
  Client^.WriteWaiting := False;
  Client^.ControlWaiting := [];
  Client^.ControlSent := [];
  Client^.ReadPending := False;
  Client^.Device^.Wake(Client^.Device);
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

{ --- Connecting and disconnecting -------------------------------------------- }

function MeiSendDisconnect(Client: PMeiHostClient): LongInt;
begin
  Result := MeiHbmDisconnectRequest(Client^.Device, Client);
  Client^.Status := Result;
  if Result <> 0 then
  begin
    Client^.State := MeiFileDisconnectReply;
    Exit;
  end;
  Exclude(Client^.ControlWaiting, MeiControlDisconnect);
  Include(Client^.ControlSent, MeiControlDisconnect);
  Client^.TimerCount := MeiConnectTicks;
  Client^.Device^.ScheduleTimer(Client^.Device);
end;

function DisconnectArrived(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := PMeiHostClient(Context)^.State in [MeiFileDisconnectReply, MeiFileDisconnected];
end;

function DisconnectNow(Client: PMeiHostClient): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  Client^.State := MeiFileDisconnecting;
  Include(Client^.ControlWaiting, MeiControlDisconnect);
  Result := 0;
  if MeiAcquireHostBuffer(Device) then
  begin
    Result := MeiSendDisconnect(Client);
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
  { Disconnected on an error too. }
  MeiSetClientDisconnected(Client);
  Exclude(Client^.ControlWaiting, MeiControlDisconnect);
  Exclude(Client^.ControlSent, MeiControlDisconnect);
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

function MeiOtherIsConnecting(Client: PMeiHostClient): Boolean;
var
  Other: PMeiHostClient;
begin
  Other := Client^.Device^.HostClients;
  while Other <> nil do
  begin
    if (MeiControlConnect in Other^.ControlSent) and (MeiClientMeId(Other) = MeiClientMeId(Client)) then
      Exit(True);
    Other := Other^.Next;
  end;
  Result := False;
end;

function MeiSendConnect(Client: PMeiHostClient): LongInt;
begin
  Result := MeiHbmConnectRequest(Client^.Device, Client);
  Client^.Status := Result;
  if Result <> 0 then
  begin
    Client^.State := MeiFileDisconnectReply;
    Exit;
  end;
  Exclude(Client^.ControlWaiting, MeiControlConnect);
  Include(Client^.ControlSent, MeiControlConnect);
  Client^.TimerCount := MeiConnectTicks;
  Client^.Device^.ScheduleTimer(Client^.Device);
end;

function ConnectSettled(Device: PMeiDevice; Context: Pointer): Boolean;
begin
  Result := PMeiHostClient(Context)^.State in [MeiFileConnected, MeiFileDisconnected,
    MeiFileDisconnectRequired, MeiFileDisconnectReply];
end;

function MeiConnectClient(Client: PMeiHostClient; MeClient: PMeiMeClient): LongInt;
var
  Device: PMeiDevice;
begin
  Device := Client^.Device;
  if (MeClient = nil) or not MeClient^.Active then
    Exit(MeiErrorNoEntry);
  { Only one connection to a fixed address client. }
  if (MeClient^.Properties.FixedAddress <> 0) and (MeClient^.ConnectCount <> 0) then
    Exit(MeiErrorBusy);
  Client^.MeClient := MeClient;
  Client^.State := MeiFileConnecting;
  Inc(MeClient^.ConnectCount);
  if MeiClientIsFixed(Client) then
  begin
    Client^.State := MeiFileConnected;
    Exit(0);
  end;
  Include(Client^.ControlWaiting, MeiControlConnect);
  Result := 0;
  if not MeiOtherIsConnecting(Client) and MeiAcquireHostBuffer(Device) then
    Result := MeiSendConnect(Client);
  if Result = 0 then
  begin
    MeiWaitUntil(Device, @ConnectSettled, Client, MeiClientConnectMilliseconds);
    if not MeiClientIsConnected(Client) then
    begin
      if Client^.State = MeiFileDisconnectRequired then
      begin
        Client^.ControlWaiting := [];
        Client^.ControlSent := [];
        { A failure there ends in a reset. }
        DisconnectNow(Client);
        Result := MeiErrorFault;
      end
      else
      begin
        { Timed out, or something went really wrong. }
        if Client^.Status = 0 then
          Client^.Status := MeiErrorFault;
        Result := Client^.Status;
      end;
    end
    else
      Result := Client^.Status;
  end;
  Exclude(Client^.ControlWaiting, MeiControlConnect);
  Exclude(Client^.ControlSent, MeiControlConnect);
  if not MeiClientIsConnected(Client) then
    MeiSetClientDisconnected(Client);
end;

procedure MeiConnectTimedOut(Client: PMeiHostClient);
var
  Device: PMeiDevice;
begin
  { mei_connect_timeout. }
  Device := Client^.Device;
  if (Client^.State = MeiFileConnecting) and Device^.FeatureDisconnectOnTimeout then
  begin
    Client^.State := MeiFileDisconnectRequired;
    Device^.Wake(Device);
    Exit;
  end;
  Device^.ScheduleWork(Device, MeiWorkReset);
end;

end.
