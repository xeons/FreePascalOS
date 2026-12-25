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
  Synchronous voice links (SCO and eSCO) as Linux's hci_conn.c,
  hci_event.c and sco.c run them, for the hands-free audio gateway:

  - outgoing: Enhanced Setup Synchronous Connection when the controller
    lists it, else Setup Synchronous Connection, with the parameter
    entries of Bluetooth.ScoRules tried in turn when the link fails
    with one of the statuses Linux retries on;
  - incoming requests (SCO or eSCO) from a link whose hands-free
    service level connection is up are accepted with the codec agreed
    (sco_conn_defer_accept), others rejected (0Fh);
  - Synchronous Connection Complete makes the link; the transport is
    told how many links there are and the newest one's air mode
    (hdev->notify: btusb picks its isochronous alternate setting);
    Disconnection Complete of an SCO handle ends it (air mode 0 to the
    transport, as HCI_NOTIFY_DISABLE_SCO);
  - SCO packets (3-byte header: handle with the packet status flags,
    length) go to the user; ours are sent while the controller has SCO
    buffers at all (Linux sends nothing when sco_pkts is 0), with no
    flow control (Linux's default: synchronous flow control off).
}
unit Bluetooth.Sco;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections,
  Bluetooth.ScoRules;

const
  MaximumScoLinks = 2;

type
  TScoLinkState = (ScoLinkFree, ScoLinkConnecting, ScoLinkAccepting, ScoLinkOpen, ScoLinkClosing);

  PScoLink = ^TScoLink;
  TScoLink = record
    State: TScoLinkState;
    Connection: PConnection;
    Handle: Word;
    Codec: TScoCodec;
    Attempt: TScoAttempt;
    AirMode: Byte;
    LinkType: Byte;
    ReceiveLength: Word;
    TransmitLength: Word;
    PacketsReceived: QWord;
    PacketsSent: QWord;
  end;

  TScoHandlers = record
    { An incoming request on Connection: the codec to accept with, or
      False to reject. }
    Accept: function(Connection: PConnection; out Codec: TScoCodec): Boolean;
    Opened: procedure(Link: PScoLink);
    { Setting up the link to Connection failed for good. }
    Failed: procedure(Connection: PConnection; Status: Byte);
    Closed: procedure(Link: PScoLink; Reason: Byte);
    Received: procedure(Link: PScoLink; Data: PByte; Length: LongWord);
  end;

procedure SetScoHandlers(const Handlers: TScoHandlers);
{ Starts an outgoing link on Connection's ACL; False if it could not
  be asked for. }
function ConnectSco(Connection: PConnection; Codec: TScoCodec): Boolean;
procedure DisconnectSco(Link: PScoLink);
function ScoLinkFor(Connection: PConnection): PScoLink;
function SendScoData(Link: PScoLink; Data: PByte; Length: LongWord): Boolean;
procedure HandleSynchronousConnectionComplete(Parameters: PByte; Length: LongWord);
procedure HandleSynchronousConnectionChanged(Parameters: PByte; Length: LongWord);
{ A Connection Request for an SCO or eSCO link. }
procedure HandleScoConnectionRequest(Parameters: PByte; Length: LongWord);
{ Disconnection Complete: True if Handle was an SCO link's. }
function HandleScoDisconnection(Handle: Word; Reason: Byte): Boolean;
{ Command Status with an error for one of the synchronous commands. }
procedure ScoCommandFailed(Opcode: Word; Status: Byte);
procedure HandleScoPacket(Packet: PByte; Length: LongWord);
{ The ACL link went: its SCO links are forgotten. }
procedure StopScoOnConnection(Connection: PConnection);

implementation

uses
  Runtime.Memory,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Debug.Output;

var
  Links: array[0..MaximumScoLinks - 1] of TScoLink;
  Users: TScoHandlers;
  HaveUsers: Boolean;
  SendBuffer: array[0..258] of Byte;

procedure SetScoHandlers(const Handlers: TScoHandlers);
begin
  Users := Handlers;
  HaveUsers := True;
end;

procedure WriteSco(Link: PScoLink; Text: PChar; Value: LongWord);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  if Link^.LinkType = LinkTypeEsco then
    DebugWrite('eSCO ')
  else
    DebugWrite('SCO ');
  DebugWrite(Text);
  DebugWriteHex(Value, 4);
  DebugWriteLine('');
  DebugEndMessage;
end;

function ScoLinkFor(Connection: PConnection): PScoLink;
var
  Index: Integer;
begin
  for Index := 0 to MaximumScoLinks - 1 do
    if (Links[Index].State <> ScoLinkFree) and (Links[Index].Connection = Connection) then
      Exit(@Links[Index]);
  Result := nil;
end;

function LinkByHandle(Handle: Word): PScoLink;
var
  Index: Integer;
begin
  for Index := 0 to MaximumScoLinks - 1 do
    if (Links[Index].State in [ScoLinkOpen, ScoLinkClosing]) and (Links[Index].Handle = Handle) then
      Exit(@Links[Index]);
  Result := nil;
end;

{ The link being set up with the peer at Address. }
function PendingLinkFor(Address: PByte): PScoLink;
var
  Index: Integer;
begin
  for Index := 0 to MaximumScoLinks - 1 do
    if (Links[Index].State in [ScoLinkConnecting, ScoLinkAccepting]) and
       MemoryIsEqual(@Links[Index].Connection^.Address[0], Address, 6) then
      Exit(@Links[Index]);
  Result := nil;
end;

function FreeLink: PScoLink;
var
  Index: Integer;
begin
  for Index := 0 to MaximumScoLinks - 1 do
    if Links[Index].State = ScoLinkFree then
    begin
      ZeroMemory(@Links[Index], SizeOf(TScoLink));
      Exit(@Links[Index]);
    end;
  Result := nil;
end;

{ hdev->notify: the open links' count and handles, the air mode of
  this change (0 when a link went). }
procedure NotifyTransport(AirMode: Byte);
var
  Controller: PBluetoothController;
  Handles: array[0..MaximumScoLinks - 1] of Word;
  Count, Index: Integer;
begin
  Controller := BluetoothController;
  if (Controller = nil) or not Assigned(Controller^.Transport.ScoLinksChanged) then
    Exit;
  Count := 0;
  for Index := 0 to MaximumScoLinks - 1 do
    if Links[Index].State in [ScoLinkOpen, ScoLinkClosing] then
    begin
      Handles[Count] := Links[Index].Handle;
      Inc(Count);
    end;
  Controller^.Transport.ScoLinksChanged(Controller^.Transport.Context, Count, AirMode,
    Controller^.Init.VoiceSetting, @Handles[0]);
end;

{ hci_setup_sync: the next parameter entry, by the enhanced command
  if the controller lists it and it is not broken
  (enhanced_sync_conn_capable). }
function SendSetup(Link: PScoLink): Boolean;
var
  Controller: PBluetoothController;
  Parameters: TScoParameters;
  Command: array[0..EnhancedSetupSynchronousLength - 1] of Byte;
  VoiceSetting: Word;
begin
  Result := False;
  Controller := BluetoothController;
  if (Controller = nil) or not NextScoParameters(Link^.Attempt, Parameters) then
    Exit;
  if EnhancedSetupUsable(Controller^.Init.Commands[29], Controller^.Quirks, BluetoothQuirkBrokenEnhancedSetupSync) then
  begin
    BuildEnhancedSetupSynchronous(Link^.Connection^.Handle, Link^.Codec, Parameters, @Command[0]);
    Result := QueueCommand(OpEnhancedSetupSynchronousConnection, @Command[0], EnhancedSetupSynchronousLength);
  end
  else
  begin
    if Link^.Codec = ScoCodecTransparent then
      VoiceSetting := VoiceSettingTransparent
    else
      VoiceSetting := VoiceSettingCvsd;
    BuildSetupSynchronous(Link^.Connection^.Handle, VoiceSetting, Parameters, @Command[0]);
    Result := QueueCommand(OpSetupSynchronousConnection, @Command[0], SetupSynchronousLength);
  end;
end;

function ConnectSco(Connection: PConnection; Codec: TScoCodec): Boolean;
var
  Link: PScoLink;
begin
  Result := False;
  if (Connection = nil) or Connection^.IsLe or (ScoLinkFor(Connection) <> nil) then
    Exit;
  Link := FreeLink;
  if Link = nil then
    Exit;
  Link^.Connection := Connection;
  Link^.Codec := Codec;
  Link^.State := ScoLinkConnecting;
  StartScoAttempt(Link^.Attempt, Codec, @Connection^.RemoteFeatures[0]);
  Result := SendSetup(Link);
  if not Result then
    Link^.State := ScoLinkFree;
end;

procedure DisconnectSco(Link: PScoLink);
var
  Parameters: array[0..2] of Byte;
begin
  if (Link = nil) or (Link^.State <> ScoLinkOpen) then
    Exit;
  Link^.State := ScoLinkClosing;
  WriteWordAt(@Parameters[0], Link^.Handle);
  Parameters[2] := HciRemoteUserTerminated;
  QueueCommand(OpDisconnect, @Parameters[0], 3);
end;

function SendScoData(Link: PScoLink; Data: PByte; Length: LongWord): Boolean;
var
  Controller: PBluetoothController;
begin
  Result := False;
  Controller := BluetoothController;
  if (Link = nil) or (Link^.State <> ScoLinkOpen) or (Controller = nil) or (Length > 255) or
     not Assigned(Controller^.Transport.SendSco) or (Controller^.ScoTotal = 0) then
    Exit;
  WriteWordAt(@SendBuffer[0], Link^.Handle);
  SendBuffer[2] := Length;
  Move(Data^, SendBuffer[3], Length);
  Result := Controller^.Transport.SendSco(Controller^.Transport.Context, @SendBuffer[0], Length + 3);
  if Result then
    Inc(Link^.PacketsSent);
end;

procedure FailLink(Link: PScoLink; Status: Byte);
var
  Connection: PConnection;
begin
  Connection := Link^.Connection;
  Link^.State := ScoLinkFree;
  WriteSco(Link, 'setup failed, status ', Status);
  if HaveUsers and Assigned(Users.Failed) then
    Users.Failed(Connection, Status);
end;

procedure HandleSynchronousConnectionComplete(Parameters: PByte; Length: LongWord);
var
  Link: PScoLink;
  Status: Byte;
begin
  if Length < 17 then
    Exit;
  Status := Parameters[0];
  Link := PendingLinkFor(Parameters + 3);
  if Link = nil then
  begin
    { Nobody asked for it: drop it. }
    if Status = HciSuccess then
    begin
      SendBuffer[0] := Parameters[1];
      SendBuffer[1] := Parameters[2];
      SendBuffer[2] := HciRemoteUserTerminated;
      QueueCommand(OpDisconnect, @SendBuffer[0], 3);
    end;
    Exit;
  end;
  Link^.LinkType := Parameters[9];
  if Status <> HciSuccess then
  begin
    if (Link^.State = ScoLinkConnecting) and IsScoRetryStatus(Status) and SendSetup(Link) then
      Exit;
    FailLink(Link, Status);
    Exit;
  end;
  Link^.Handle := ReadWordAt(Parameters + 1) and $0FFF;
  Link^.ReceiveLength := ReadWordAt(Parameters + 12);
  Link^.TransmitLength := ReadWordAt(Parameters + 14);
  Link^.AirMode := Parameters[16];
  Link^.State := ScoLinkOpen;
  WriteSco(Link, 'link up, air mode ', Link^.AirMode);
  NotifyTransport(Link^.AirMode);
  if HaveUsers and Assigned(Users.Opened) then
    Users.Opened(Link);
end;

procedure HandleSynchronousConnectionChanged(Parameters: PByte; Length: LongWord);
var
  Link: PScoLink;
begin
  if (Length < 9) or (Parameters[0] <> HciSuccess) then
    Exit;
  Link := LinkByHandle(ReadWordAt(Parameters + 1) and $0FFF);
  if Link = nil then
    Exit;
  Link^.ReceiveLength := ReadWordAt(Parameters + 5);
  Link^.TransmitLength := ReadWordAt(Parameters + 7);
end;

procedure HandleScoConnectionRequest(Parameters: PByte; Length: LongWord);
var
  Connection: PConnection;
  Controller: PBluetoothController;
  Link: PScoLink;
  Codec: TScoCodec;
  VoiceSetting: Word;
  Command: array[0..AcceptSynchronousLength - 1] of Byte;
  Address: TBluetoothAddress;
begin
  if Length < 10 then
    Exit;
  Move(Parameters^, Address[0], 6);
  Connection := ConnectionByAddress(Address);
  Controller := BluetoothController;
  Link := nil;
  if (Connection <> nil) and (Controller <> nil) and HaveUsers and (ScoLinkFor(Connection) = nil) and
     Users.Accept(Connection, Codec) then
    Link := FreeLink;
  if Link = nil then
  begin
    Move(Address[0], Command[0], 6);
    Command[6] := ScoRejectReason;
    QueueCommand(OpRejectSynchronousConnection, @Command[0], 7);
    Exit;
  end;
  Link^.Connection := Connection;
  Link^.Codec := Codec;
  Link^.State := ScoLinkAccepting;
  Link^.LinkType := Parameters[9];
  if Codec = ScoCodecTransparent then
    VoiceSetting := VoiceSettingTransparent
  else
    VoiceSetting := VoiceSettingCvsd;
  BuildAcceptSynchronous(@Address[0], IncomingPacketType(Parameters[9], @Controller^.Init.Features[0, 0]),
    VoiceSetting, @Command[0]);
  QueueCommand(OpAcceptSynchronousConnection, @Command[0], AcceptSynchronousLength);
end;

function HandleScoDisconnection(Handle: Word; Reason: Byte): Boolean;
var
  Link: PScoLink;
begin
  Link := LinkByHandle(Handle and $0FFF);
  Result := Link <> nil;
  if not Result then
    Exit;
  Link^.State := ScoLinkFree;
  WriteSco(Link, 'link down, reason ', Reason);
  NotifyTransport(0);
  if HaveUsers and Assigned(Users.Closed) then
    Users.Closed(Link, Reason);
end;

procedure ScoCommandFailed(Opcode: Word; Status: Byte);
var
  Index: Integer;
begin
  { hci_cs_setup_sync_conn and its kin: the link being set up fails. }
  for Index := 0 to MaximumScoLinks - 1 do
    if ((Links[Index].State = ScoLinkConnecting) and ((Opcode = OpSetupSynchronousConnection) or
       (Opcode = OpEnhancedSetupSynchronousConnection))) or
       ((Links[Index].State = ScoLinkAccepting) and (Opcode = OpAcceptSynchronousConnection)) then
    begin
      FailLink(@Links[Index], Status);
      Exit;
    end;
end;

procedure HandleScoPacket(Packet: PByte; Length: LongWord);
var
  Link: PScoLink;
  DataLength: LongWord;
begin
  if Length < 3 then
    Exit;
  Link := LinkByHandle(ReadWordAt(Packet) and $0FFF);
  DataLength := Packet[2];
  if (Link = nil) or (DataLength + 3 > Length) then
    Exit;
  Inc(Link^.PacketsReceived);
  if HaveUsers and Assigned(Users.Received) then
    Users.Received(Link, Packet + 3, DataLength);
end;

procedure StopScoOnConnection(Connection: PConnection);
var
  Index: Integer;
  WasOpen: Boolean;
begin
  WasOpen := False;
  for Index := 0 to MaximumScoLinks - 1 do
    if (Links[Index].State <> ScoLinkFree) and (Links[Index].Connection = Connection) then
    begin
      WasOpen := WasOpen or (Links[Index].State in [ScoLinkOpen, ScoLinkClosing]);
      Links[Index].State := ScoLinkFree;
    end;
  if WasOpen then
    NotifyTransport(0);
end;

end.
