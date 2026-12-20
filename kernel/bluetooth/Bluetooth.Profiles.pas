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
  attempt at a time.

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

implementation

uses
  Abi.SystemCalls,
  Kernel.Clock,
  Bluetooth.Packets,
  Bluetooth.Controller,
  Bluetooth.Pairing,
  Bluetooth.Discovery,
  Bluetooth.HidHost,
  Bluetooth.Gatt,
  Bluetooth.Audio,
  Bluetooth.HandsFree,
  Bluetooth.UserEvents,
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
    ConnectHogp(Connection);
    Exit;
  end;
  if not Connection^.WantsProfiles then
    Exit;
  Connection^.WantsProfiles := False;
  if (Device^.Flags and BluetoothDeviceIsHid) <> 0 then
    ConnectHid(Connection)
  else if (Device^.Flags and BluetoothDeviceIsAudio) <> 0 then
  begin
    ConnectAudio(Connection);
    ConnectHandsFree(Connection);
  end;
end;

function ConnectDevice(Device: PKnownDevice; Pair: Boolean): Boolean;
var
  Connection: PConnection;
  Parameters: array[0..24] of Byte;
begin
  Result := False;
  if Device = nil then
    Exit;
  Connection := ConnectionForDevice(Device);
  if Connection <> nil then
  begin
    { Already linked: secure it and connect its profiles. }
    Connection^.UserInitiated := True;
    Connection^.WantsPairing := Pair and not IsPaired(Device);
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
    Exit(True);
  end;
  if Attempt.Active then
    Exit;
  Attempt.Active := True;
  Attempt.Address := Device^.Address;
  Attempt.AddressType := Device^.AddressType;
  Attempt.Pair := Pair;
  Attempt.Started := UptimeMilliseconds;
  if Device^.AddressType = BluetoothAddressBrEdr then
  begin
    { Stop looking: paging during an inquiry is slow. }
    if IsScanning then
      StopScan;
    Move(Device^.Address[0], Parameters[0], 6);
    { DM1, DH1, DM3, DH3, DM5, DH5. }
    WriteWordAt(@Parameters[6], $CC18);
    Parameters[8] := Device^.PageScanRepetition;
    if Parameters[8] > 2 then
      Parameters[8] := 1;
    Parameters[9] := 0;
    WriteWordAt(@Parameters[10], Device^.ClockOffset);
    Parameters[12] := 1;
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
begin
  if not Attempt.Active or not SameBluetoothAddress(Attempt.Address, Address) then
    Exit;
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
