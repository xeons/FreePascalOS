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
  IPv4 forwarding (RFC 1812 5.2-5.3) and the way through the
  translator of a connection share.

  A datagram that is not for this machine is forwarded if its arrival
  interface allows it (Network.ConnectionSharing) and its addresses may
  be (Network.ForwardingRules; never a subnet broadcast, RFC 2644).
  Then, in this order:
    - a time to live of 1 or less: ICMP time exceeded;
    - no route (or one through lo): ICMP network unreachable;
    - from a share's uplink to its downstream network: dropped unless
      the share allows it (answers come the other way, below);
    - leaving by a share's uplink from its downstream interface: a
      fragment waits for the rest of its datagram (Network.Fragments),
      the whole one is translated (Network.AddressTranslation) or, if it
      belongs to no flow and can begin none, dropped;
    - larger than the next link's MTU: with "don't fragment", ICMP
      fragmentation needed with that MTU (RFC 1191), else cut into
      fragments (Network.Ipv4FragmentBuilder);
    - the time to live goes down by one (the header checksum adjusted,
      RFC 1624) and the datagram is sent to the next hop through ARP.
  ICMP errors quote the datagram as it arrived and go from the address
  of the interface that leads back to its source.

  A datagram to a share's uplink address that answers a translated flow
  (ForwardTranslatedAnswer, asked before local delivery, after
  reassembly) has its time to live and the next link's MTU checked the
  same way, is translated back to the inside endpoint and forwarded.
  Everything else to that address is this machine's own.
}
unit Network.Ipv4Forwarding;

{$mode objfpc}
{$pointermath on}

interface

uses
  Network.IpDatagrams;

{ A datagram not for this machine (Datagram from Ipv4Input, its header
  checked). True if forwarding took it (sent, answered with an error,
  or dropped by its rules); False if its arrival interface does not
  forward. }
function ForwardIpv4Datagram(var Datagram: TIpDatagram): Boolean;
{ A datagram to this machine: True if it answered a translated flow and
  went on to the inside host. }
function ForwardTranslatedAnswer(constref Datagram: TIpDatagram): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Network.Addresses,
  Network.ByteOrder,
  Network.Checksums,
  Network.ChecksumAdjustment,
  Network.Packets,
  Network.Interfaces,
  Network.Routing,
  Network.Arp,
  Network.Ipv4,
  Network.Icmp,
  Network.Fragments,
  Network.Core,
  Network.Statistics,
  Network.ConnectionTracking,
  Network.AddressTranslation,
  Network.Ipv4FragmentBuilder,
  Network.ForwardingRules,
  Network.ConnectionSharing;

const
  FlagDontFragment = $4000;
  FlagMoreFragments = $2000;
  FragmentOffsetMask = $1FFF;

function IsSubnetBroadcast(Destination: TIpv4Address): Boolean;
var
  Position: Integer;
  Candidate: PNetworkInterface;
begin
  for Position := 0 to NetworkInterfaceCount - 1 do
  begin
    Candidate := NetworkInterfaceAt(Position);
    if Candidate^.HasAddress and (Candidate^.PrefixLength < 31) and
       (Destination = InterfaceBroadcastAddress(Candidate)) then
      Exit(True);
  end;
  Result := False;
end;

{ Lowers the time to live by one, the header checksum with it. }
procedure LowerTimeToLive(Header: PByte);
var
  OldWord: Word;
begin
  OldWord := ReadBigEndian16(Header + 8);
  Header[8] := Header[8] - 1;
  AdjustChecksumField(Header + 10, OldWord, ReadBigEndian16(Header + 8));
end;

{ A reassembled datagram's header says time to live 1: it gets the one
  its last fragment had. }
procedure RestoreTimeToLive(Header: PByte; TimeToLive: Byte);
var
  OldWord: Word;
begin
  if Header[8] = TimeToLive then
    Exit;
  OldWord := ReadBigEndian16(Header + 8);
  Header[8] := TimeToLive;
  AdjustChecksumField(Header + 10, OldWord, ReadBigEndian16(Header + 8));
end;

function SendForwardedPacket(NetworkInterface: PNetworkInterface; NextHop: TIpv4Address; Data: PByte;
  Length: LongWord): Boolean;
var
  Packet: PPacket;
  Space: PByte;
begin
  Packet := AllocatePacket(PacketHeadroom);
  if Packet = nil then
    Exit(False);
  Space := AppendToPacket(Packet, Length);
  if Space = nil then
  begin
    FreePacket(Packet);
    Exit(False);
  end;
  CopyMemory(Space, Data, Length);
  Packet^.NetworkInterface := NetworkInterface;
  SendToNeighbour(NetworkInterface, NextHop, Packet);
  Result := True;
end;

{ Sends the datagram (header first, time to live already lowered) to
  NextHop, in fragments if it is larger than the interface's MTU. }
procedure TransmitForwarded(NetworkInterface: PNetworkInterface; NextHop: TIpv4Address; Datagram: PByte;
  Length: LongWord);
var
  Plan: TIpv4FragmentPlan;
  Index: LongWord;
  Packet: PPacket;
  Space: PByte;
  Mtu: LongWord;
begin
  Mtu := NetworkInterface^.Mtu;
  if Mtu > PacketCapacity - PacketHeadroom - EthernetHeaderBytes then
    Mtu := PacketCapacity - PacketHeadroom - EthernetHeaderBytes;
  if Length <= Mtu then
  begin
    if SendForwardedPacket(NetworkInterface, NextHop, Datagram, Length) then
      Inc(NetworkStatistics.Ip.Forwarded)
    else
      Inc(NetworkStatistics.Ip.SendDiscards);
    Exit;
  end;
  if not PlanIpv4Fragments(Datagram, Length, Mtu, Plan) then
  begin
    Inc(NetworkStatistics.Ip.SendDiscards);
    Exit;
  end;
  Inc(NetworkStatistics.Ip.FragmentedDatagrams);
  for Index := 0 to Plan.FragmentCount - 1 do
  begin
    Packet := AllocatePacket(PacketHeadroom);
    if Packet = nil then
    begin
      Inc(NetworkStatistics.Ip.SendDiscards);
      Exit;
    end;
    Space := AppendToPacket(Packet, Mtu);
    Packet^.Length := BuildIpv4Fragment(Datagram, Plan, Index, Space);
    Packet^.NetworkInterface := NetworkInterface;
    Inc(NetworkStatistics.Ip.FragmentsCreated);
    SendToNeighbour(NetworkInterface, NextHop, Packet);
  end;
  Inc(NetworkStatistics.Ip.Forwarded);
end;

{ False (and the sender told, if it said "don't fragment") when the
  datagram cannot cross the next link. }
function FitsNextLink(Datagram: PByte; Length: LongWord; NetworkInterface: PNetworkInterface): Boolean;
begin
  if Length <= NetworkInterface^.Mtu then
    Exit(True);
  if (ReadBigEndian16(Datagram + 6) and FlagDontFragment) = 0 then
    Exit(True);
  Inc(NetworkStatistics.Ip.SendDiscards);
  SendIcmpErrorWithParameter(Datagram, Length, IcmpTypeDestinationUnreachable, IcmpCodeFragmentationNeeded,
    NetworkInterface^.Mtu and $FFFF);
  Result := False;
end;

{ Translates and sends a whole datagram leaving by the share's uplink;
  frees nothing. }
procedure TranslateAndTransmit(Share: PConnectionShare; NextHop: TIpv4Address; Datagram: PByte; Length: LongWord);
var
  Table: PConnectionTable;
  CountBefore: Integer;
begin
  Table := TranslationTable;
  if (Table = nil) or not Share^.Uplink^.HasAddress then
  begin
    Inc(NetworkStatistics.Ip.NoRoutes);
    Exit;
  end;
  if not FitsNextLink(Datagram, Length, Share^.Uplink) then
    Exit;
  CountBefore := Table^.Count;
  if TranslateOutgoing(Table^, TranslationCounter^, Datagram, Length, Share^.Uplink^.Address, Share^.Tag,
     NetworkNow) <> TranslationDone then
  begin
    Inc(NetworkStatistics.Ip.SendDiscards);
    Exit;
  end;
  if Table^.Count <> CountBefore then
    ScheduleSharingTimer(NetworkNow);
  LowerTimeToLive(Datagram);
  TransmitForwarded(Share^.Uplink, NextHop, Datagram, Length);
end;

{ A fragment leaving through the translator: put together first. }
procedure TranslateFragment(Share: PConnectionShare; NextHop: TIpv4Address; var Datagram: TIpDatagram);
var
  Flags: Word;
  Whole: PByte;
  WholeLength: LongWord;
begin
  Flags := ReadBigEndian16(Datagram.Header + 6);
  Inc(NetworkStatistics.Ip.ReassemblyFragments);
  if not AddFragment(Datagram, ReadBigEndian16(Datagram.Header + 4), LongWord(Flags and FragmentOffsetMask) * 8,
     (Flags and FlagMoreFragments) <> 0, Whole, WholeLength) then
    Exit;
  Inc(NetworkStatistics.Ip.Reassembled);
  RestoreTimeToLive(Whole, Datagram.TimeToLive);
  TranslateAndTransmit(Share, NextHop, Whole, WholeLength);
  FreeKernelMemory(Whole);
end;

function ForwardIpv4Datagram(var Datagram: TIpDatagram): Boolean;
var
  Arrival: PNetworkInterface;
  Outgoing: PNetworkInterface;
  NextHop: TIpv4Address;
  Share: PConnectionShare;
  Header: PByte;
begin
  Arrival := Datagram.ArrivalInterface;
  if not Ipv4ForwardingAllowedFrom(Arrival) then
    Exit(False);
  Result := True;
  Header := Datagram.Header;
  if not Ipv4DatagramMayBeForwarded(Datagram.Source, Datagram.Destination) or
     IsSubnetBroadcast(Datagram.Destination) or not Arrival^.HasAddress then
  begin
    Inc(NetworkStatistics.Ip.AddressErrors);
    CountReceiveDrop(Arrival);
    Exit;
  end;
  if Datagram.TimeToLive <= 1 then
  begin
    SendIcmpError(Header, Datagram.TotalLength, IcmpTypeTimeExceeded, IcmpCodeTimeToLiveExceeded);
    Exit;
  end;
  if not LookupRoute(Datagram.Destination, Outgoing, NextHop) or Outgoing^.IsLoopback or not Outgoing^.IsUp then
  begin
    Inc(NetworkStatistics.Ip.NoRoutes);
    SendIcmpError(Header, Datagram.TotalLength, IcmpTypeDestinationUnreachable, IcmpCodeNetworkUnreachable);
    Exit;
  end;
  { Hosts behind a share are reached from its uplink only by answers. }
  Share := ShareOfDownstream(Outgoing);
  if (Share <> nil) and (Share^.Uplink = Arrival) and ((Share^.Flags and ShareFlagAllowInbound) = 0) then
  begin
    CountReceiveDrop(Arrival);
    Exit;
  end;
  Share := ShareOfDownstream(Arrival);
  if (Share <> nil) and (Share^.Uplink = Outgoing) then
  begin
    if (ReadBigEndian16(Header + 6) and (FlagMoreFragments or FragmentOffsetMask)) <> 0 then
      TranslateFragment(Share, NextHop, Datagram)
    else
      TranslateAndTransmit(Share, NextHop, Header, Datagram.TotalLength);
    Exit;
  end;
  if not FitsNextLink(Header, Datagram.TotalLength, Outgoing) then
    Exit;
  LowerTimeToLive(Header);
  TransmitForwarded(Outgoing, NextHop, Header, Datagram.TotalLength);
end;

function ForwardTranslatedAnswer(constref Datagram: TIpDatagram): Boolean;
var
  Arrival: PNetworkInterface;
  Table: PConnectionTable;
  Flow: Integer;
  Outgoing: PNetworkInterface;
  NextHop: TIpv4Address;
  Header: PByte;
begin
  Arrival := Datagram.ArrivalInterface;
  Table := TranslationTable;
  if (Table = nil) or (Table^.Count = 0) or not Arrival^.HasAddress or
     (Datagram.Destination <> Arrival^.Address) or not IsSharedUplink(Arrival) then
    Exit(False);
  Header := Datagram.Header;
  Flow := FindIncomingFlow(Table^, Header, Datagram.TotalLength);
  if Flow = NoConnection then
    Exit(False);
  Result := True;
  RestoreTimeToLive(Header, Datagram.TimeToLive);
  if Datagram.TimeToLive <= 1 then
  begin
    SendIcmpError(Header, Datagram.TotalLength, IcmpTypeTimeExceeded, IcmpCodeTimeToLiveExceeded);
    Exit;
  end;
  if not LookupRoute(Table^.Connections[Flow].InsideAddress, Outgoing, NextHop) or Outgoing^.IsLoopback or
     not Outgoing^.IsUp then
  begin
    Inc(NetworkStatistics.Ip.NoRoutes);
    Exit;
  end;
  if not FitsNextLink(Header, Datagram.TotalLength, Outgoing) then
    Exit;
  TranslateIncoming(Table^, Flow, Header, Datagram.TotalLength, NetworkNow);
  LowerTimeToLive(Header);
  TransmitForwarded(Outgoing, NextHop, Header, Datagram.TotalLength);
end;

end.
