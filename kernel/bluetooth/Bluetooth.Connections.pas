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
  ACL links: one per connected device, BR/EDR or LE, by the handle the
  controller gave it. Each reassembles the L2CAP frames its ACL
  fragments carry (Bluetooth.AclReassembly) and hands them to
  Bluetooth.L2cap; frames going out are cut into fragments the
  controller's buffers take and queued (Bluetooth.Controller).

  A link remembers its security (encrypted, authenticated with MITM
  protection, key size) and the profile state hung on it: the LE
  security manager's pairing, the ATT client, the HID host, the audio
  stream.

  Under the stack's lock.
}
unit Bluetooth.Connections;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Definitions,
  Bluetooth.AclReassembly,
  Bluetooth.Devices;

const
  MaximumConnections = 8;
  ReassemblyBytes = 2048;
  { The largest L2CAP frame sent, header included. }
  MaximumOutgoingFrame = 2048;

type
  PConnection = ^TConnection;
  TConnection = record
    InUse: Boolean;
    Handle: Word;
    Address: TBluetoothAddress;
    { BluetoothAddress*. }
    AddressType: Byte;
    IsLe: Boolean;
    { We are central (we connected), or peripheral. }
    IsCentral: Boolean;
    Device: PKnownDevice;
    Encrypted: Boolean;
    Authenticated: Boolean;
    { Asked for encryption (authentication first on BR/EDR) and waiting. }
    SecurityPending: Boolean;
    { Pairing the user asked for, so a just-works question needs no
      confirmation. }
    UserInitiated: Boolean;
    { The user asked to pair: when it is done, say so. }
    WantsPairing: Boolean;
    { Connect the profiles once secure (the user asked to connect). }
    WantsProfiles: Boolean;
    NextIdentifier: Byte;
    Reassembly: TL2capReassembly;
    ReassemblyBuffer: array[0..ReassemblyBytes - 1] of Byte;
    { The LE peer's pairing (Bluetooth.Smp), ATT client
      (Bluetooth.Gatt), HID host, audio stream, SDP query. }
    Smp: Pointer;
    Gatt: Pointer;
    Hid: Pointer;
    Audio: Pointer;
    SdpQuery: Pointer;
    ConnectedTime: QWord;
    RemoteIoCapability: Byte;
    { Read Remote Supported Features (page 0), read when the link came
      up as Linux does. }
    RemoteFeatures: array[0..7] of Byte;
    HasRemoteFeatures: Boolean;
    { The hands-free audio gateway on this link (Bluetooth.HandsFree). }
    HandsFree: Pointer;
    RemoteAuthentication: Byte;
  end;

var
  Connections: array[0..MaximumConnections - 1] of TConnection;

function ConnectionByHandle(Handle: Word): PConnection;
function ConnectionCount: Integer;
function FirstConnection: PConnection;
function ConnectionByAddress(const Address: TBluetoothAddress): PConnection;
function ConnectionForDevice(Device: PKnownDevice): PConnection;
function AddConnection(Handle: Word; const Address: TBluetoothAddress; AddressType: Byte; IsLe,
  IsCentral: Boolean): PConnection;
{ The link went: every profile on it is told, then it is forgotten. }
procedure RemoveConnection(Connection: PConnection; Reason: Byte);
{ An ACL packet came (header first). }
procedure HandleAclPacket(Packet: PByte; Length: LongWord);
{ Sends an L2CAP frame (header added) on Channel; False if the queue
  has no room for all of its fragments. }
function SendL2capFrame(Connection: PConnection; Channel: Word; Data: PByte; Length: LongWord): Boolean;
{ A signalling identifier (1-255). }
function NextSignalIdentifier(Connection: PConnection): Byte;
{ Asks the controller to drop the link. }
procedure DisconnectLink(Connection: PConnection; Reason: Byte);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Kernel.Clock,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.L2cap,
  Bluetooth.Smp,
  Bluetooth.ProfileDrivers,
  Bluetooth.Audio,
  Bluetooth.Sco,
  Bluetooth.Rfcomm,
  Bluetooth.HandsFree,
  Bluetooth.Sdp,
  Bluetooth.UserEvents,
  Debug.Output;

var
  OutgoingFrame: array[0..MaximumOutgoingFrame - 1] of Byte;

function ConnectionByHandle(Handle: Word): PConnection;
var
  Index: Integer;
begin
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse and (Connections[Index].Handle = Handle) then
      Exit(@Connections[Index]);
  Result := nil;
end;

function ConnectionCount: Integer;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse then
      Inc(Result);
end;

function FirstConnection: PConnection;
var
  Index: Integer;
begin
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse then
      Exit(@Connections[Index]);
  Result := nil;
end;

function ConnectionByAddress(const Address: TBluetoothAddress): PConnection;
var
  Index: Integer;
begin
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse and SameBluetoothAddress(Connections[Index].Address, Address) then
      Exit(@Connections[Index]);
  Result := nil;
end;

function ConnectionForDevice(Device: PKnownDevice): PConnection;
var
  Index: Integer;
begin
  Result := nil;
  if Device = nil then
    Exit;
  for Index := 0 to MaximumConnections - 1 do
    if Connections[Index].InUse and (Connections[Index].Device = Device) then
      Exit(@Connections[Index]);
end;

function AddConnection(Handle: Word; const Address: TBluetoothAddress; AddressType: Byte; IsLe,
  IsCentral: Boolean): PConnection;
var
  Index: Integer;
begin
  Result := nil;
  for Index := 0 to MaximumConnections - 1 do
    if not Connections[Index].InUse then
    begin
      Result := @Connections[Index];
      Break;
    end;
  if Result = nil then
    Exit;
  ZeroMemory(@Result^, SizeOf(TConnection));
  Result^.InUse := True;
  Result^.Handle := Handle;
  Result^.Address := Address;
  Result^.AddressType := AddressType;
  Result^.IsLe := IsLe;
  Result^.IsCentral := IsCentral;
  Result^.NextIdentifier := 1;
  Result^.ConnectedTime := UptimeMilliseconds;
  StartReassembly(Result^.Reassembly, @Result^.ReassemblyBuffer[0], ReassemblyBytes);
  if IsLe then
    Result^.Device := ResolveLeDevice(Address, AddressType)
  else
    Result^.Device := FindKnownDevice(Address, AddressType);
  if Result^.Device = nil then
    Result^.Device := FindOrAddKnownDevice(Address, AddressType);
  if Result^.Device <> nil then
    Result^.Device^.Flags := Result^.Device^.Flags or BluetoothDeviceConnected;
end;

procedure RemoveConnection(Connection: PConnection; Reason: Byte);
var
  Controller: PBluetoothController;
  Hid: THidProfileOperations;
begin
  Controller := BluetoothController;
  StopAudioOnConnection(Connection);
  StopHandsFreeOnConnection(Connection);
  StopScoOnConnection(Connection);
  StopRfcommOnConnection(Connection);
  Hid := HidProfile;
  if Assigned(Hid.StopClassic) then
    Hid.StopClassic(Connection);
  if Assigned(Hid.StopLowEnergy) then
    Hid.StopLowEnergy(Connection);
  StopSmpOnConnection(Connection);
  StopSdpOnConnection(Connection);
  CloseConnectionChannels(Connection);
  if Controller <> nil then
    ForgetAclHandle(Controller, Connection^.Handle);
  if Connection^.Device <> nil then
  begin
    Connection^.Device^.Flags := Connection^.Device^.Flags and
      not (BluetoothDeviceConnected or BluetoothDeviceEncrypted or BluetoothDeviceHidActive or
      BluetoothDeviceAudioActive);
    PostBluetoothEvent(BluetoothEventDisconnected, Connection^.Device^.Address, Connection^.Device^.AddressType,
      Reason, 0, 0, @Connection^.Device^.Name[0]);
  end;
  Connection^.InUse := False;
end;

procedure HandleAclPacket(Packet: PByte; Length: LongWord);
var
  Header: TAclHeader;
  Connection: PConnection;
  Outcome: TReassemblyOutcome;
begin
  if not ParseAclHeader(Packet, Length, Header) then
    Exit;
  Connection := ConnectionByHandle(Header.Handle);
  if Connection = nil then
    Exit;
  Outcome := AddAclFragment(Connection^.Reassembly, Header.Boundary, Packet + HciAclHeaderLength, Header.Length);
  if Outcome = ReassemblyComplete then
    HandleL2capFrame(Connection, @Connection^.ReassemblyBuffer[0], Connection^.Reassembly.Received);
end;

function SendL2capFrame(Connection: PConnection; Channel: Word; Data: PByte; Length: LongWord): Boolean;
var
  Total, Offset, Limit, Fragment, Needed: LongWord;
  Boundary, StartFlag: Byte;
begin
  Result := False;
  Total := Length + L2capHeaderLength;
  if (Connection = nil) or not Connection^.InUse or (Total > MaximumOutgoingFrame) then
    Exit;
  Limit := AclFragmentLimit(Connection^.IsLe);
  Needed := (Total + Limit - 1) div Limit;
  if FreeAclSlots < Needed then
    Exit;
  WriteWordAt(@OutgoingFrame[0], Length);
  WriteWordAt(@OutgoingFrame[2], Channel);
  if Length > 0 then
    CopyMemory(@OutgoingFrame[L2capHeaderLength], Data, Length);
  if Connection^.IsLe then
    StartFlag := AclStartNotFlushable
  else
    StartFlag := AclStartFlushable;
  Offset := 0;
  while Offset < Total do
  begin
    CutAclFragment(Total, Offset, Limit, StartFlag, Fragment, Boundary);
    if not QueueAclFragment(Connection^.Handle, Boundary, Connection^.IsLe, @OutgoingFrame[Offset], Fragment) then
      Exit;
    Inc(Offset, Fragment);
  end;
  Result := True;
end;

function NextSignalIdentifier(Connection: PConnection): Byte;
begin
  Result := Connection^.NextIdentifier;
  if Connection^.NextIdentifier = 255 then
    Connection^.NextIdentifier := 1
  else
    Inc(Connection^.NextIdentifier);
end;

procedure DisconnectLink(Connection: PConnection; Reason: Byte);
var
  Parameters: array[0..2] of Byte;
begin
  WriteWordAt(@Parameters[0], Connection^.Handle);
  Parameters[2] := Reason;
  QueueCommand(OpDisconnect, @Parameters[0], 3);
end;

end.
