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
  Connecting the right profiles once a link is secure: HID over GATT
  for an LE device (a peripheral never connects it by itself), the HID
  host or the A2DP stream for a BR/EDR device the user asked to connect
  or pair (a BR/EDR device that came back by itself opens its own
  channels).

  Also making and dropping links on the user's request, one connection
  attempt at a time. A link that is already there, or that the device
  is making to us, is used rather than paging it again
  (Bluetooth.ConnectRules, as Linux's hci_connect_acl).

  Under the stack's lock.
}
unit Bluetooth.Profiles;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Definitions,
  Bluetooth.Devices,
  Bluetooth.Connections;

procedure ProfilesSecured(Connection: PConnection);
{ Connects to Device (pairing it first if Pair): False if another
  attempt is under way or the device is unknown. }
function ConnectDevice(Device: PKnownDevice; Pair: Boolean): Boolean;
{ A link came up (Connection Complete): the request it answers, if
  any, carries on. }
procedure LinkCameUp(Connection: PConnection);
{ The attempt to reach Address failed with Status. }
procedure LinkAttemptFailed(const Address: TBluetoothAddress; Status: Byte);
{ An attempt that never got an answer is given up. }
procedure CheckConnectAttempt;
function AttemptAddress(out Address: TBluetoothAddress): Boolean;
{ We accepted a device's Connection Request: its Connection Complete is
  on the way. }
procedure NoteIncomingLink(const Address: TBluetoothAddress);
{ Its Connection Complete came (success or not). }
procedure ForgetIncomingLink(const Address: TBluetoothAddress);

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Pairing,
  Bluetooth.Discovery,
  Bluetooth.ProfileDrivers,
  Bluetooth.Audio,
  Bluetooth.HandsFree,
  Bluetooth.UserEvents,
  Bluetooth.ConnectRules,
  Debug.Output;

const
  AttemptTimeoutMilliseconds = 20000;

var
  Attempt: record
    Active: Boolean;
    Address: TBluetoothAddress;
    AddressType: Byte;
    Pair: Boolean;
    Started: QWord;
  end;
  { Links devices are making to us. }
  Incoming: array[0..3] of record
    Address: TBluetoothAddress;
    At: QWord;
  end;

procedure NoteIncomingLink(const Address: TBluetoothAddress);
var
  Index, Oldest: Integer;
begin
  Oldest := 0;
  for Index := 0 to High(Incoming) do
  begin
    if SameBluetoothAddress(Incoming[Index].Address, Address) or (Incoming[Index].At = 0) then
    begin
      Oldest := Index;
      Break;
    end;
    if Incoming[Index].At < Incoming[Oldest].At then
      Oldest := Index;
  end;
  Incoming[Oldest].Address := Address;
  Incoming[Oldest].At := UptimeMilliseconds;
end;

procedure ForgetIncomingLink(const Address: TBluetoothAddress);
var
  Index: Integer;
begin
  for Index := 0 to High(Incoming) do
    if (Incoming[Index].At <> 0) and SameBluetoothAddress(Incoming[Index].Address, Address) then
      Incoming[Index].At := 0;
end;

function IncomingAt(const Address: TBluetoothAddress): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to High(Incoming) do
    if (Incoming[Index].At <> 0) and SameBluetoothAddress(Incoming[Index].Address, Address) then
      Result := Incoming[Index].At;
end;

procedure WriteAttemptNote(Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite(Text);
  DebugWriteLine('');
  DebugEndMessage;
end;

function AttemptAddress(out Address: TBluetoothAddress): Boolean;
begin
  Address := Attempt.Address;
  Result := Attempt.Active;
end;

procedure ProfilesSecured(Connection: PConnection);
var
  Device: PKnownDevice;
begin
  Device := Connection^.Device;
  if Device = nil then
    Exit;
  PostBluetoothEvent(BluetoothEventConnected, Device^.Address, Device^.AddressType, 0, Device^.Flags, 0,
    @Device^.Name[0]);
  if Connection^.IsLe then
  begin
    if Assigned(HidProfile.ConnectLowEnergy) then
      HidProfile.ConnectLowEnergy(Connection);
    Exit;
  end;
  if not Connection^.WantsProfiles then
    Exit;
  Connection^.WantsProfiles := False;
  if (Device^.Flags and BluetoothDeviceIsHid) <> 0 then
  begin
    if Assigned(HidProfile.ConnectClassic) then
      HidProfile.ConnectClassic(Connection);
  end
  else if (Device^.Flags and BluetoothDeviceIsAudio) <> 0 then
  begin
    ConnectAudio(Connection);
    ConnectHandsFree(Connection);
  end;
end;

{ Already linked: secure it and connect its profiles. }
procedure UseLink(Connection: PConnection; Device: PKnownDevice; Pair: Boolean);
begin
  if Connection^.Device = nil then
    Connection^.Device := Device;
  Connection^.UserInitiated := True;
  Connection^.WantsPairing := Pair and not IsPaired(Connection^.Device);
  Connection^.WantsProfiles := True;
  if Connection^.Encrypted then
  begin
    if Connection^.WantsPairing then
      FinishSecurity(Connection, HciSuccess)
    else
      ProfilesSecured(Connection);
  end
  else
    SecureConnection(Connection);
end;

{ The link to Device, filed under it or (BR/EDR) only by its address. }
function LinkOf(Device: PKnownDevice): PConnection;
begin
  Result := ConnectionForDevice(Device);
  if (Result = nil) and (Device^.AddressType = BluetoothAddressBrEdr) then
  begin
    Result := ConnectionByAddress(Device^.Address);
    if (Result <> nil) and Result^.IsLe then
      Result := nil;
  end;
end;

{ The Create Connection's parameters, once an attempt. }
procedure WritePageNote(Device: PKnownDevice; PacketTypes: Word; Repetition: Byte; ClockOffset: Word;
  RoleSwitch: Byte; StoppedScan: Boolean);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('paging ');
  for Index := 5 downto 0 do
  begin
    DebugWriteHex(Device^.Address[Index], 2);
    if Index > 0 then
      DebugWrite(':');
  end;
  DebugWrite(': packet types 0x');
  DebugWriteHex(PacketTypes, 4);
  DebugWrite(', page scan R');
  DebugWriteDecimal(Repetition);
  DebugWrite(', clock offset 0x');
  DebugWriteHex(ClockOffset, 4);
  if Device^.InquiryAt = 0 then
    DebugWrite(' (no inquiry result)')
  else
  begin
    DebugWrite(' (inquiry ');
    DebugWriteDecimal((UptimeMilliseconds - Device^.InquiryAt) div 1000);
    DebugWrite(' s ago)');
  end;
  DebugWrite(', role switch ');
  DebugWriteDecimal(RoleSwitch);
  if StoppedScan then
    DebugWrite(', scan stopped first');
  DebugWriteLine('');
  DebugEndMessage;
end;

function ConnectDevice(Device: PKnownDevice; Pair: Boolean): Boolean;
var
  Connection: PConnection;
  Parameters: array[0..24] of Byte;
  Step: TConnectStep;
  StoppedScan: Boolean;
  Features0, Repetition: Byte;
  PacketTypes, ClockOffset: Word;
begin
  Result := False;
  if Device = nil then
    Exit;
  Connection := LinkOf(Device);
  if Device^.AddressType = BluetoothAddressBrEdr then
    Step := ChooseConnectStep(Connection <> nil, IncomingAt(Device^.Address), UptimeMilliseconds)
  else if Connection <> nil then
    Step := ConnectUseLink
  else
    Step := ConnectPage;
  if Step = ConnectUseLink then
  begin
    UseLink(Connection, Device, Pair);
    Exit(True);
  end;
  if Attempt.Active then
    Exit;
  Attempt.Active := True;
  Attempt.Address := Device^.Address;
  Attempt.AddressType := Device^.AddressType;
  Attempt.Pair := Pair;
  Attempt.Started := UptimeMilliseconds;
  if Step = ConnectWaitForLink then
  begin
    { The device is connecting to us: its link is used when it comes. }
    WriteAttemptNote('connecting: the device is making its link to us, waiting for it');
    Exit(True);
  end;
  if Device^.AddressType = BluetoothAddressBrEdr then
  begin
    { Stop looking (the inquiry, the LE scan and a name request that is
      paging): many controllers refuse or delay a page during them. }
    StoppedScan := IsScanning;
    if StoppedScan then
      StopScan;
    Features0 := BluetoothController^.Init.Features[0, 0];
    Move(Device^.Address[0], Parameters[0], 6);
    PacketTypes := AclPacketTypes(Features0);
    WriteWordAt(@Parameters[6], PacketTypes);
    ChoosePageParameters(Device^.InquiryAt, UptimeMilliseconds, Device^.PageScanRepetition, Device^.ClockOffset,
      Repetition, ClockOffset);
    Parameters[8] := Repetition;
    Parameters[9] := 0;
    WriteWordAt(@Parameters[10], ClockOffset);
    Parameters[12] := AllowRoleSwitch(Features0);
    WritePageNote(Device, PacketTypes, Repetition, ClockOffset, Parameters[12], StoppedScan);
    Result := QueueCommand(OpCreateConnection, @Parameters[0], 13);
  end
  else
  begin
    PauseLeScan;
    WriteWordAt(@Parameters[0], $0060);
    WriteWordAt(@Parameters[2], $0030);
    Parameters[4] := 0;
    Parameters[5] := HciLeAddressType(Device^.AddressType);
    Move(Device^.Address[0], Parameters[6], 6);
    Parameters[12] := 0;
    { 7.5 to 30 ms, no latency, 5 s supervision timeout. }
    WriteWordAt(@Parameters[13], $0006);
    WriteWordAt(@Parameters[15], $0018);
    WriteWordAt(@Parameters[17], 0);
    WriteWordAt(@Parameters[19], $01F4);
    WriteWordAt(@Parameters[21], 0);
    WriteWordAt(@Parameters[23], 0);
    Result := QueueCommand(OpLeCreateConnection, @Parameters[0], 25);
  end;
  if not Result then
    Attempt.Active := False;
end;

procedure LinkCameUp(Connection: PConnection);
begin
  if not Attempt.Active or not SameBluetoothAddress(Attempt.Address, Connection^.Address) then
  begin
    { A device that connected by itself: a bonded LE device is
      encrypted with its key. }
    if Connection^.IsLe and IsPaired(Connection^.Device) then
      SecureConnection(Connection);
    Exit;
  end;
  Attempt.Active := False;
  Connection^.UserInitiated := True;
  Connection^.WantsPairing := Attempt.Pair and not IsPaired(Connection^.Device);
  Connection^.WantsProfiles := True;
  SecureConnection(Connection);
end;

procedure LinkAttemptFailed(const Address: TBluetoothAddress; Status: Byte);
var
  Kind: LongWord;
  Connection: PConnection;
begin
  if not Attempt.Active or not SameBluetoothAddress(Attempt.Address, Address) then
    Exit;
  { The controller has a link to it already (one the device made while
    we paged): use it, or wait for its Connection Complete. }
  if (Status = HciAclConnectionExists) and (Attempt.AddressType = BluetoothAddressBrEdr) then
  begin
    Connection := ConnectionByAddress(Address);
    if (Connection <> nil) and Connection^.IsLe then
      Connection := nil;
    if ChooseAlreadyExistsStep(Connection <> nil) = AlreadyUseLink then
    begin
      Attempt.Active := False;
      WriteAttemptNote('connecting: a link to the device is up already, using it');
      UseLink(Connection, FindKnownDevice(Address, BluetoothAddressBrEdr), Attempt.Pair);
    end
    else
      WriteAttemptNote('connecting: the controller has a link to the device already, waiting for it');
    Exit;
  end;
  Attempt.Active := False;
  if Attempt.Pair then
    Kind := BluetoothEventPairingDone
  else
    Kind := BluetoothEventConnected;
  PostBluetoothEvent(Kind, Attempt.Address, Attempt.AddressType, Status, 0, 0, nil);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('could not connect, status ');
  DebugWriteHex(Status, 2);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure CheckConnectAttempt;
begin
  if not Attempt.Active or (UptimeMilliseconds - Attempt.Started < AttemptTimeoutMilliseconds) then
    Exit;
  if Attempt.AddressType = BluetoothAddressBrEdr then
    QueueCommand(OpCreateConnectionCancel, @Attempt.Address[0], 6)
  else
    QueueCommand(OpLeCreateConnectionCancel, nil, 0);
  LinkAttemptFailed(Attempt.Address, HciPageTimeout);
end;

end.
