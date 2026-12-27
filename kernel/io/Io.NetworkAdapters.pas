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
  Network adapters: the part of networking that does not depend on the
  hardware. A network driver registers each adapter it has
  (RegisterNetworkAdapter) with the routines that send a frame and report
  the link, and calls back when a frame arrives, when the link changes,
  and when it has room to send again. Frames are Ethernet II frames from
  the destination address on, without the frame check sequence.
}
unit Io.NetworkAdapters;

{$mode objfpc}
{$pointermath on}

interface

const
  EthernetAddressLength = 6;
  { An Ethernet frame without its check sequence: 14 header bytes and up
    to 1500 of payload. }
  MaximumFrameBytes = 1514;
  MinimumFrameBytes = 60;

  NetworkAdapterKindEthernet = 1;
  NetworkAdapterKindLoopback = 2;
  { An 802.11 adapter (kernel/wireless): Ethernet frames to the network
    layer, named wlan0, wlan1, ... }
  NetworkAdapterKindWireless = 3;

type
  TEthernetAddress = array[0..EthernetAddressLength - 1] of Byte;
  PEthernetAddress = ^TEthernetAddress;

  TNetworkDriverRoutines = record
    { Sends one frame (Length bytes at Frame, at most MaximumFrameBytes;
      the driver pads short frames). The driver copies the frame before
      returning. False if the driver has no room now (the frame was not
      taken); it then calls NetworkTransmitReady once it has room.
      Called at dispatch level or below; must not wait. }
    Transmit: function(Context: Pointer; Frame: PByte; Length: LongWord): Boolean;
    { Whether the link is up now. }
    LinkUp: function(Context: Pointer): Boolean;
    { NetworkAdapterKind*. }
    Kind: LongWord;
    { nil, or the receive filter for multicast: the frames for these
      Count Ethernet addresses (at Addresses) are to be taken, or every
      multicast frame if AllMulticast. Called at passive level with the
      network lock held; must not wait. A driver without it takes all
      multicast. }
    SetMulticastFilter: procedure(Context: Pointer; Addresses: PEthernetAddress; Count: LongWord;
      AllMulticast: Boolean);
  end;

  PNetworkAdapter = ^TNetworkAdapter;
  TNetworkAdapter = record
    Routines: TNetworkDriverRoutines;
    Context: Pointer;
    Address: TEthernetAddress;
    { "eth0", "eth1", ... ("wlan0" ... for wireless) given at
      registration. }
    Name: array[0..15] of Char;
    { "Intel 82574L", "virtio network device", ... }
    Description: array[0..47] of Char;
    { Private to the network layer. }
    State: Pointer;
    { The device node its driver registered it for (the resource
      ledger's owner), and whether the driver is stopped
      (docs/architecture/stop-and-start.md): AdapterAttached, or held
      (frames wait in the network layer) or failing (frames are
      dropped) while it is stopped. }
    OwnerNode: LongWord;
    Detached: PtrUInt;
    { Calls into the driver running now (AdapterTransmit and the rest). }
    CallsInDriver: Int64;
    DroppedWhileDetached: Int64;
  end;

const
  AdapterAttached = 0;
  AdapterHeld = 1;
  AdapterFailing = 2;

{ Registers an adapter and names it (eth0, eth1, ... in the order they
  register; wlan0, wlan1, ... for wireless ones). nil if memory is
  short. Called while the system starts, or as a driver starts, at
  passive level. A driver starting again on a node whose adapter it
  stopped (a restart, a rebind) gets that adapter back: the same name,
  interface, addresses and routes, with its new routines. }
function RegisterNetworkAdapter(const Routines: TNetworkDriverRoutines; Context: Pointer;
  const Address: TEthernetAddress; Description: PChar): PNetworkAdapter;
{ For the driver, at dispatch level or below (its deferred routine): a
  frame arrived. The network layer copies it before returning. }
procedure NetworkFrameReceived(Adapter: PNetworkAdapter; Frame: PByte; Length: LongWord);
{ For the driver: the link went up or down (LinkUp tells which). }
procedure NetworkLinkChanged(Adapter: PNetworkAdapter);
{ For the driver: after Transmit returned False, it has room again. }
procedure NetworkTransmitReady(Adapter: PNetworkAdapter);
{ How many adapters registered. }
function NetworkAdapterCount: Integer;

{ The network layer's calls into the driver, which a stop fences: a
  held adapter refuses frames (they wait, NetworkTransmitReady comes
  when the driver is back), a failing one drops them; both say the
  link is down. }
function AdapterTransmit(Adapter: PNetworkAdapter; Frame: PByte; Length: LongWord): Boolean;
function AdapterLinkUp(Adapter: PNetworkAdapter): Boolean;
procedure AdapterSetMulticastFilter(Adapter: PNetworkAdapter; Addresses: PEthernetAddress; Count: LongWord;
  AllMulticast: Boolean);

{ The class's part in a driver's stop (Io.DeviceClassHolds). }
procedure RegisterNetworkAdapterHolds;

implementation

{
  The adapter's State is its network interface (Network.Interfaces).
  Registering sets the network layer up first if nothing has yet (the
  loopback interface comes first, so it is always number 1); frames
  that arrive before the network thread runs wait in the receive queue.
}

uses
  Runtime.Memory,
  Runtime.Text,
  Runtime.Atomic,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.TextBuffers,
  Io.DeviceClassHolds,
  Abi.SystemCalls,
  Memory.KernelHeap,
  Kernel.LedgerOwners,
  Io.ResourceLedger,
  Network.Packets,
  Network.Core,
  Network.Interfaces,
  Network.Startup,
  Debug.Output;

var
  RegisteredAdapterCount: Integer;
  EthernetAdapterCount: Integer;
  WirelessAdapterCount: Integer;

procedure NameAdapter(Adapter: PNetworkAdapter);
var
  Number: TNumberText;
begin
  if Adapter^.Routines.Kind = NetworkAdapterKindWireless then
  begin
    CopyText(@Adapter^.Name[0], 'wlan', SizeOf(Adapter^.Name));
    CopyText(@Adapter^.Name[4], FormatDecimal(WirelessAdapterCount, Number), SizeOf(Adapter^.Name) - 4);
    Inc(WirelessAdapterCount);
    Exit;
  end;
  CopyText(@Adapter^.Name[0], 'eth', SizeOf(Adapter^.Name));
  CopyText(@Adapter^.Name[3], FormatDecimal(EthernetAdapterCount, Number), SizeOf(Adapter^.Name) - 3);
  Inc(EthernetAdapterCount);
end;

procedure WriteAdapterDescription(Adapter: PNetworkAdapter);
var
  Index: Integer;
begin
  DebugBeginMessage;
  DebugWriteTag('network');
  DebugWrite(@Adapter^.Name[0]);
  DebugWrite(': ');
  DebugWrite(@Adapter^.Description[0]);
  DebugWrite(', address ');
  for Index := 0 to EthernetAddressLength - 1 do
  begin
    if Index > 0 then
      DebugWriteCharacter(':');
    DebugWriteHex(Adapter^.Address[Index], 2);
  end;
  DebugWriteLine('');
  DebugEndMessage;
end;

const
  MaximumAdapters = 32;

var
  Adapters: array[0..MaximumAdapters - 1] of PNetworkAdapter;
  KnownAdapterCount: Integer;

{ A stopped adapter of the current owner's, nil if none. }
function DetachedAdapterOfCurrentOwner(Kind: LongWord): PNetworkAdapter;
var
  Index: Integer;
  Owner: LongWord;
begin
  Result := nil;
  Owner := CurrentLedgerOwner;
  if Owner = LedgerOwnerKernel then
    Exit;
  for Index := 0 to KnownAdapterCount - 1 do
    if (Adapters[Index]^.OwnerNode = Owner) and (Adapters[Index]^.Detached <> AdapterAttached) and
       (Adapters[Index]^.Routines.Kind = Kind) then
      Exit(Adapters[Index]);
end;

function ReattachAdapter(Adapter: PNetworkAdapter; const Routines: TNetworkDriverRoutines; Context: Pointer;
  const Address: TEthernetAddress; Description: PChar): PNetworkAdapter;
begin
  Adapter^.Routines := Routines;
  Adapter^.Context := Context;
  Adapter^.Address := Address;
  CopyText(@Adapter^.Description[0], Description, SizeOf(Adapter^.Description));
  LedgerHandOver(DeviceLedgerNetworkAdapter, PtrUInt(Adapter), CurrentLedgerOwner);
  FullMemoryBarrier;
  AtomicExchange(Adapter^.Detached, AdapterAttached);
  DebugBeginMessage;
  DebugWriteTag('network');
  DebugWrite(@Adapter^.Name[0]);
  DebugWriteLine(': back with its driver');
  DebugEndMessage;
  NetworkLinkChanged(Adapter);
  NetworkTransmitReady(Adapter);
  Result := Adapter;
end;

function RegisterNetworkAdapter(const Routines: TNetworkDriverRoutines; Context: Pointer;
  const Address: TEthernetAddress; Description: PChar): PNetworkAdapter;
var
  NetworkInterface: PNetworkInterface;
  Previous: TLedgerOwner;
begin
  Result := DetachedAdapterOfCurrentOwner(Routines.Kind);
  if Result <> nil then
    Exit(ReattachAdapter(Result, Routines, Context, Address, Description));
  { The network stack (its threads, the loopback interface) is the
    kernel's, though the first card's start begins it. }
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  InitializeNetworking;
  LeaveLedgerOwner(Previous);
  Result := PNetworkAdapter(AllocateZeroedKernelMemory(SizeOf(TNetworkAdapter)));
  if Result = nil then
    Exit;
  Result^.Routines := Routines;
  Result^.Context := Context;
  Result^.Address := Address;
  Result^.OwnerNode := CurrentLedgerOwner;
  CopyText(@Result^.Description[0], Description, SizeOf(Result^.Description));
  NameAdapter(Result);
  { The interface is the network layer's: it outlives a driver's stop. }
  Previous := EnterLedgerOwner(LedgerOwnerKernel);
  LockNetwork;
  NetworkInterface := CreateNetworkInterface(Result, False);
  UnlockNetwork;
  LeaveLedgerOwner(Previous);
  if NetworkInterface = nil then
  begin
    FreeKernelMemory(Result);
    Exit(nil);
  end;
  Result^.State := NetworkInterface;
  Inc(RegisteredAdapterCount);
  WriteAdapterDescription(Result);
  { The adapter is the network layer's from now on (interfaces are
    never taken away yet); its driver's node holds its registration. }
  SetKernelMemoryOwner(Result, LedgerOwnerKernel);
  LedgerTake(DeviceLedgerNetworkAdapter, PtrUInt(Result), 0, @Result^.Name[0]);
  if KnownAdapterCount < MaximumAdapters then
  begin
    Adapters[KnownAdapterCount] := Result;
    Inc(KnownAdapterCount);
  end;
end;

function AdapterTransmit(Adapter: PNetworkAdapter; Frame: PByte; Length: LongWord): Boolean;
begin
  AtomicIncrement(Adapter^.CallsInDriver);
  case Adapter^.Detached of
    AdapterAttached: Result := Adapter^.Routines.Transmit(Adapter^.Context, Frame, Length);
    AdapterHeld: Result := False;
  else
    begin
      AtomicIncrement(Adapter^.DroppedWhileDetached);
      Result := True;
    end;
  end;
  AtomicDecrement(Adapter^.CallsInDriver);
end;

function AdapterLinkUp(Adapter: PNetworkAdapter): Boolean;
begin
  AtomicIncrement(Adapter^.CallsInDriver);
  Result := (Adapter^.Detached = AdapterAttached) and Adapter^.Routines.LinkUp(Adapter^.Context);
  AtomicDecrement(Adapter^.CallsInDriver);
end;

procedure AdapterSetMulticastFilter(Adapter: PNetworkAdapter; Addresses: PEthernetAddress; Count: LongWord;
  AllMulticast: Boolean);
begin
  AtomicIncrement(Adapter^.CallsInDriver);
  if (Adapter^.Detached = AdapterAttached) and Assigned(Adapter^.Routines.SetMulticastFilter) then
    Adapter^.Routines.SetMulticastFilter(Adapter^.Context, Addresses, Count, AllMulticast);
  AtomicDecrement(Adapter^.CallsInDriver);
end;

{ --- A driver's stop --------------------------------------------------- }

procedure ForgetAdapterDriver(Adapter: PNetworkAdapter);
var
  Kind: LongWord;
begin
  Kind := Adapter^.Routines.Kind;
  ZeroMemory(@Adapter^.Routines, SizeOf(Adapter^.Routines));
  Adapter^.Routines.Kind := Kind;
  Adapter^.Context := nil;
end;

function HoldAdapters(Node: LongWord; Mode: TClassHoldMode; Milliseconds: QWord): Boolean;
var
  Index: Integer;
  Adapter: PNetworkAdapter;
  GiveUpAt: QWord;
begin
  Result := True;
  for Index := 0 to KnownAdapterCount - 1 do
  begin
    Adapter := Adapters[Index];
    if (Adapter^.OwnerNode <> Node) or (Adapter^.Detached <> AdapterAttached) then
      Continue;
    if Mode = ClassHoldWait then
      AtomicExchange(Adapter^.Detached, AdapterHeld)
    else
      AtomicExchange(Adapter^.Detached, AdapterFailing);
    { The calls that came in before are waited for. }
    GiveUpAt := UptimeMilliseconds + Milliseconds;
    while Adapter^.CallsInDriver <> 0 do
    begin
      if UptimeMilliseconds > GiveUpAt then
      begin
        Result := False;
        Break;
      end;
      SleepMilliseconds(1);
    end;
    { No call is in the driver and none starts (it is detached): its
      routines and context go, its kind stays (the driver's next start
      finds the adapter by it), so that nothing names a module unloaded
      or swapped meanwhile. }
    if Adapter^.CallsInDriver = 0 then
      ForgetAdapterDriver(Adapter);
    LedgerHandOver(DeviceLedgerNetworkAdapter, PtrUInt(Adapter), LedgerOwnerKernel);
    NetworkLinkChanged(Adapter);
    DebugBeginMessage;
    DebugWriteTag('network');
    DebugWrite(@Adapter^.Name[0]);
    if Mode = ClassHoldWait then
      DebugWriteLine(': held while its driver stops (frames wait)')
    else
      DebugWriteLine(': its driver is gone; frames are dropped until one is bound');
    DebugEndMessage;
  end;
end;

procedure SettleAdapters(Node: LongWord);
var
  Index: Integer;
begin
  for Index := 0 to KnownAdapterCount - 1 do
    if (Adapters[Index]^.OwnerNode = Node) and (Adapters[Index]^.Detached = AdapterHeld) then
    begin
      AtomicExchange(Adapters[Index]^.Detached, AdapterFailing);
      { What waited in the network layer is dropped now. }
      NetworkTransmitReady(Adapters[Index]);
    end;
end;

function DescribeAdapterUsers(Node: LongWord; Users: PAbiDeviceUser; Capacity: LongInt): LongInt;
var
  Index: Integer;
  Adapter: PNetworkAdapter;
begin
  Result := 0;
  for Index := 0 to KnownAdapterCount - 1 do
  begin
    Adapter := Adapters[Index];
    if (Adapter^.OwnerNode <> Node) or (Result >= Capacity) then
      Continue;
    ZeroMemory(@Users[Result], SizeOf(TAbiDeviceUser));
    Users[Result].Kind := DeviceUserNetworkInterface;
    Users[Result].NodeId := Node;
    Users[Result].Count := 1;
    CopyText(@Users[Result].Name[0], @Adapter^.Name[0], SizeOf(Users[Result].Name));
    CopyText(@Users[Result].Text[0], @Adapter^.Name[0], SizeOf(Users[Result].Text));
    if (Adapter^.State <> nil) and PNetworkInterface(Adapter^.State)^.LinkIsUp then
      AppendText(@Users[Result].Text[0], SizeOf(Users[Result].Text), ': link up, its traffic waits or drops')
    else
      AppendText(@Users[Result].Text[0], SizeOf(Users[Result].Text), ': link down');
    Inc(Result);
  end;
end;

var
  HoldRoutines: TClassHoldRoutines;

procedure RegisterNetworkAdapterHolds;
begin
  HoldRoutines.Name := 'network';
  HoldRoutines.Hold := @HoldAdapters;
  HoldRoutines.Settle := @SettleAdapters;
  HoldRoutines.DescribeUsers := @DescribeAdapterUsers;
  RegisterClassHolds(@HoldRoutines);
end;

procedure NetworkFrameReceived(Adapter: PNetworkAdapter; Frame: PByte; Length: LongWord);
var
  NetworkInterface: PNetworkInterface;
  Packet: PPacket;
  PreviousOwner: TLedgerOwner;
begin
  NetworkInterface := PNetworkInterface(Adapter^.State);
  if (NetworkInterface = nil) or (Length > MaximumFrameBytes) or (Length = 0) then
    Exit;
  { The network stack's, not the card's node's: a packet may stay in a
    socket long after (and past its driver's removal). }
  PreviousOwner := EnterLedgerOwner(LedgerOwnerKernel);
  Packet := AllocatePacket(0);
  LeaveLedgerOwner(PreviousOwner);
  if Packet = nil then
  begin
    AtomicIncrement(NetworkInterface^.QueueDrops);
    Exit;
  end;
  CopyMemory(@Packet^.Bytes[0], Frame, Length);
  Packet^.Length := Length;
  Packet^.NetworkInterface := NetworkInterface;
  if not QueueReceivedPacket(Packet) then
    AtomicIncrement(NetworkInterface^.QueueDrops);
end;

procedure NetworkLinkChanged(Adapter: PNetworkAdapter);
begin
  if Adapter^.State <> nil then
    PostInterfaceEvent(PNetworkInterface(Adapter^.State), InterfaceEventLinkChanged);
end;

procedure NetworkTransmitReady(Adapter: PNetworkAdapter);
begin
  if Adapter^.State <> nil then
    PostInterfaceEvent(PNetworkInterface(Adapter^.State), InterfaceEventTransmitReady);
end;

function NetworkAdapterCount: Integer;
begin
  Result := RegisteredAdapterCount;
end;

end.
