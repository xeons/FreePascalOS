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
  The data path's sending side (Wireless.Devices): Ethernet frames from the
  network stack made 802.11 data frames to the access point, to our
  access point's stations or along the mesh, EAPOL frames from the
  wireless service, and the data path's state the thread sets.
}
unit Wireless.DeviceTransmit;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Io.NetworkAdapters,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices;

{ The station of our access point with Address (-1: none). }
function FindApStation(Device: PWirelessDevice; const Address: TWirelessAddress): Integer;
function IsMeshPoint(Device: PWirelessDevice): Boolean; inline;
{ A mesh point's group data frame the data path queued for forwarding:
  sent on with us as the transmitter and one hop less to live. For the
  thread (Wireless.Mesh). }
function ForwardMeshGroupFrame(Device: PWirelessDevice; Frame: PByte; Length: Integer): Boolean;
{ An EAPOL frame for a station of our access point. }
function TransmitStationEapol(Device: PWirelessDevice; const Station: TWirelessAddress; Eapol: PByte;
  Length: Integer): Boolean;
function TransmitEthernet(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
procedure ForwardMulticastFilter(Context: Pointer; Addresses: PEthernetAddress; Count: LongWord;
  AllMulticast: Boolean);
function LinkIsUp(Context: Pointer): Boolean;
{ An EAPOL frame from the wireless service: sent unprotected before the
  pairwise key, protected after. }
function TransmitEapolFrame(Device: PWirelessDevice; Eapol: PByte; Length: Integer): Boolean;
{ Sets or clears the data path's state (the thread, the wireless lock
  held): the access point data goes to and whether the port is open. }
procedure SetDataPath(Device: PWirelessDevice; Open, Authorized: Boolean; const Bssid: TWirelessAddress);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  Kernel.Clock,
  Wireless.EventQueues,
  Wireless.Replay,
  Wireless.Defragment,
  Wireless.ManagementProtection,
  Wireless.Frames,
  Wireless.MeshFrames,
  Wireless.DeviceProtection,
  Wireless.DeviceReceive,
  Debug.Output;


function FindApStation(Device: PWirelessDevice; const Address: TWirelessAddress): Integer;
var
  Index: Integer;
begin
  for Index := 0 to MaximumApStations - 1 do
    if Device^.ApStations[Index].InUse and AddressesEqual(Device^.ApStations[Index].Address, Address) then
      Exit(Index);
  Result := -1;
end;

{ Our access point's data: to an authorized station (unicast) or to all
  (group frames); other frames are dropped. }
function IsMeshPoint(Device: PWirelessDevice): Boolean; inline;
begin
  Result := (Device^.ApSettings.Flags and WirelessAccessPointMesh) <> 0;
end;

{ The stack's frame from a mesh point: to the peer it is for, or to every
  peer for a group. Destinations further away need path selection,
  which is not done: dropped. }
function TransmitAsMesh(Device: PWirelessDevice; Frame: PByte; Length: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  DataLength, Station: Integer;
begin
  Result := True;
  if not AddressIsGroup(PWirelessAddress(Frame)^) then
  begin
    Station := FindApStation(Device, PWirelessAddress(Frame)^);
    if (Station < 0) or not Device^.ApStations[Station].Authorized then
      Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToMeshData(Frame, Length, PWirelessAddress(Frame)^, Device^.Address, MeshDefaultTimeToLive,
    Device^.MeshSequence, Device^.TransmitBuffer, Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, 0);
    if Result then
    begin
      Device^.MeshSequence := Device^.MeshSequence + 1;
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
      AtomicIncrement(Device^.FramesSent);
    end;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function ForwardMeshGroupFrame(Device: PWirelessDevice; Frame: PByte; Length: Integer): Boolean;
var
  Info: TMeshDataInfo;
  PreviousLevel: TPriorityLevel;
  TtlOffset: Integer;
begin
  Result := False;
  if not Device^.ApActive or not IsMeshPoint(Device) or (Length > MaximumWirelessFrameBytes) or
    not ParseMeshData(Frame, Length, Info) or not Info.Group or (Info.TimeToLive <= 1) then
    Exit;
  { The Mesh Control field's TTL: after the 24-byte header, QoS control
    (and HT control) and the flags byte. }
  TtlOffset := 24 + 2 + 1;
  if (Frame[1] and $80) <> 0 then
    Inc(TtlOffset, 4);
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  CopyMemory(Device^.TransmitBuffer, Frame, Length);
  CopyMemory(Device^.TransmitBuffer + 10, @Device^.Address[0], 6);
  Device^.TransmitBuffer[TtlOffset] := Info.TimeToLive - 1;
  Device^.TransmitBuffer[22] := (Device^.TransmitSequence shl 4) and $F0;
  Device^.TransmitBuffer[23] := (Device^.TransmitSequence shr 4) and $FF;
  Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, Length, 0);
  if Result then
  begin
    Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
    Inc(Device^.MeshForwarded);
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function TransmitAsAccessPoint(Device: PWirelessDevice; Frame: PByte; Length: LongWord): Boolean;
var
  PreviousLevel: TPriorityLevel;
  DataLength, Station: Integer;
begin
  if IsMeshPoint(Device) then
    Exit(TransmitAsMesh(Device, Frame, Length));
  Result := True;
  if not AddressIsGroup(PWirelessAddress(Frame)^) then
  begin
    Station := FindApStation(Device, PWirelessAddress(Frame)^);
    if (Station < 0) or not Device^.ApStations[Station].Authorized then
      Exit;
  end;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToApData(Frame, Length, Device^.Address, Device^.TransmitBuffer, Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, 0);
    if Result then
    begin
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
      AtomicIncrement(Device^.FramesSent);
    end;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function TransmitStationEapol(Device: PWirelessDevice; const Station: TWirelessAddress; Eapol: PByte;
  Length: Integer): Boolean;
var
  Ethernet: array[0..1513] of Byte;
  PreviousLevel: TPriorityLevel;
  DataLength, Index: Integer;
  Flags: LongWord;
begin
  Result := False;
  Index := FindApStation(Device, Station);
  if not Device^.ApActive or (Index < 0) or (Length <= 0) or (Length > 1500) then
    Exit;
  CopyMemory(@Ethernet[0], @Station[0], 6);
  CopyMemory(@Ethernet[6], @Device^.Address[0], 6);
  Ethernet[12] := EthernetTypeEapol shr 8;
  Ethernet[13] := EthernetTypeEapol and $FF;
  CopyMemory(@Ethernet[14], Eapol, Length);
  Flags := TransmitEapol;
  { Before the station's port opens its frames go unprotected. }
  if not Device^.ApStations[Index].Authorized then
    Flags := Flags or TransmitNoEncryption;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToApData(@Ethernet[0], Length + 14, Device^.Address, Device^.TransmitBuffer,
    Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, Flags);
    if Result then
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

function TransmitEthernet(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
var
  Device: PWirelessDevice;
  PreviousLevel: TPriorityLevel;
  DataLength: Integer;
  Tid: Byte;
begin
  Device := PWirelessDevice(Context);
  Result := True;
  if Device^.ApActive then
  begin
    Result := TransmitAsAccessPoint(Device, Frame, Length);
    Exit;
  end;
  { Before the port is authorized frames are dropped, not refused: the
    stack must not wait for a link that has not come. }
  if not Device^.PortAuthorized or not Device^.DataOpen then
  begin
    AtomicIncrement(Device^.SendDropped);
    Exit;
  end;
  Tid := 0;
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  DataLength := EthernetToData(Frame, Length, Device^.DataBssid, Tid, Device^.TransmitBuffer,
    Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, 0);
    if Result then
    begin
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
      AtomicIncrement(Device^.FramesSent);
      if (Length >= 6) and ((Frame[0] and 1) <> 0) then
        AtomicIncrement(Device^.GroupSent)
      else
        AtomicIncrement(Device^.UnicastSent);
    end
    else
      AtomicIncrement(Device^.SendRefused);
  end
  else
    AtomicIncrement(Device^.SendDropped);
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

{ The network layer's multicast filter, handed to the driver. }
procedure ForwardMulticastFilter(Context: Pointer; Addresses: PEthernetAddress; Count: LongWord;
  AllMulticast: Boolean);
var
  Device: PWirelessDevice;
begin
  Device := PWirelessDevice(Context);
  if Device^.Routines.SetMulticastFilter <> nil then
    Device^.Routines.SetMulticastFilter(Device^.Context, PByte(Addresses), Count, AllMulticast);
end;

function LinkIsUp(Context: Pointer): Boolean;
begin
  Result := PWirelessDevice(Context)^.PortAuthorized or PWirelessDevice(Context)^.ApActive;
end;

function TransmitEapolFrame(Device: PWirelessDevice; Eapol: PByte; Length: Integer): Boolean;
var
  Ethernet: array[0..1513] of Byte;
  PreviousLevel: TPriorityLevel;
  DataLength: Integer;
begin
  Result := False;
  if not Device^.DataOpen or (Length <= 0) or (Length > 1500) then
    Exit;
  CopyMemory(@Ethernet[0], @Device^.DataBssid[0], 6);
  CopyMemory(@Ethernet[6], @Device^.Address[0], 6);
  Ethernet[12] := EthernetTypeEapol shr 8;
  Ethernet[13] := EthernetTypeEapol and $FF;
  CopyMemory(@Ethernet[14], Eapol, Length);
  PreviousLevel := AcquireSpinLock(Device^.TransmitLock);
  { EAPOL goes as voice-class traffic (TID 7), as hostapd expects. }
  DataLength := EthernetToData(@Ethernet[0], Length + 14, Device^.DataBssid, 7, Device^.TransmitBuffer,
    Device^.TransmitSequence);
  if DataLength > 0 then
  begin
    Result := Device^.Routines.TransmitData(Device^.Context, Device^.TransmitBuffer, DataLength, TransmitEapol);
    if Result then
      Device^.TransmitSequence := (Device^.TransmitSequence + 1) and $0FFF;
  end;
  ReleaseSpinLock(Device^.TransmitLock, PreviousLevel);
end;

procedure SetDataPath(Device: PWirelessDevice; Open, Authorized: Boolean; const Bssid: TWirelessAddress);
var
  WasAuthorized: Boolean;
begin
  WasAuthorized := Device^.PortAuthorized;
  Device^.DataBssid := Bssid;
  Device^.DataOpen := Open;
  Device^.PortAuthorized := Open and Authorized;
  if (Device^.Adapter <> nil) and (WasAuthorized <> Device^.PortAuthorized) then
    NetworkLinkChanged(Device^.Adapter);
end;

end.
