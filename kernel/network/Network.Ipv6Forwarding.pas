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
  IPv6 forwarding (RFC 8200 3, RFC 4443, RFC 4291 2.5.6).

  A unicast datagram that is not for this machine is forwarded if its
  arrival interface allows it (Network.ConnectionSharing) and its
  addresses may be (Network.ForwardingRules: nothing to or from a
  link-local, multicast, loopback or unspecified address; from a
  link-local source, ICMPv6 "beyond scope of source address"). Then:
    - a hop limit of 1 or less: ICMPv6 time exceeded;
    - no route (or one through lo, or to an interface without IPv6):
      ICMPv6 destination unreachable, no route;
    - from a share's uplink to its downstream network: dropped unless
      the share allows it (IPv6 is not translated, so a share keeps
      inbound IPv6 out as it keeps inbound IPv4 out);
    - larger than the next link's MTU: ICMPv6 packet too big with that
      MTU (routers never fragment IPv6);
    - the hop limit goes down by one (IPv6 has no header checksum) and
      the datagram goes to the next hop through the neighbour cache.
  Extension headers are passed on untouched (a hop-by-hop header is
  not looked at). ICMPv6 errors go from this machine's address towards
  the source (Network.Icmpv6).
}
unit Network.Ipv6Forwarding;

{$mode objfpc}
{$pointermath on}

interface

uses
  Network.Interfaces;

{ A unicast datagram (Data, Length bytes from its fixed header, checked)
  not for this machine. True if forwarding took it (sent, answered with
  an error, or dropped by its rules); False if the arrival interface
  does not forward. }
function ForwardIpv6Datagram(Arrival: PNetworkInterface; Data: PByte; Length: LongWord): Boolean;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Network.Packets,
  Network.Ipv6Addresses,
  Network.Ipv6Types,
  Network.Ipv6Routing,
  Network.Ipv6DestinationCache,
  Network.Ipv6,
  Network.Icmpv6,
  Network.NeighborCache,
  Network.Statistics,
  Network.ForwardingRules,
  Network.ConnectionSharing;

const
  FixedHeaderBytes = 40;

function ForwardIpv6Datagram(Arrival: PNetworkInterface; Data: PByte; Length: LongWord): Boolean;
var
  Source: TIpv6Address;
  Destination: TIpv6Address;
  Outgoing: PNetworkInterface;
  NextHop: TIpv6Address;
  Redirected: TIpv6Address;
  Share: PConnectionShare;
  Mtu: LongWord;
  Packet: PPacket;
  Space: PByte;
begin
  if not Ipv6ForwardingAllowedFrom(Arrival) then
    Exit(False);
  Result := True;
  CopyMemory(@Source[0], Data + 8, Ipv6AddressLength);
  CopyMemory(@Destination[0], Data + 24, Ipv6AddressLength);
  case Ipv6ForwardingVerdict(Source, Destination) of
    Ipv6ForwardDropped:
      begin
        Inc(NetworkStatistics.Ipv6.AddressErrors);
        CountReceiveDrop(Arrival);
        Exit;
      end;
    Ipv6ForwardBeyondScope:
      begin
        SendForwardingIcmpv6Error(Data, Length, Icmpv6TypeDestinationUnreachable, Icmpv6CodeBeyondScope, 0, Arrival);
        Exit;
      end;
  end;
  if Data[7] <= 1 then
  begin
    SendForwardingIcmpv6Error(Data, Length, Icmpv6TypeTimeExceeded, Icmpv6CodeHopLimitExceeded, 0, Arrival);
    Exit;
  end;
  if not LookupIpv6Route(Destination, nil, Outgoing, NextHop) or Outgoing^.IsLoopback or
     not InterfaceIsUsable(Outgoing) or (Outgoing^.Ipv6.Mode = Ipv6ModeOff) then
  begin
    Inc(NetworkStatistics.Ipv6.NoRoutes);
    SendForwardingIcmpv6Error(Data, Length, Icmpv6TypeDestinationUnreachable, Icmpv6CodeNoRoute, 0, Arrival);
    Exit;
  end;
  if FindIpv6Redirect(Outgoing, Destination, Redirected) then
    NextHop := Redirected;
  Share := ShareOfDownstream(Outgoing);
  if (Share <> nil) and (Share^.Uplink = Arrival) and ((Share^.Flags and ShareFlagAllowInbound) = 0) then
  begin
    CountReceiveDrop(Arrival);
    Exit;
  end;
  Mtu := Ipv6LinkMtu(Outgoing);
  if Length > Mtu then
  begin
    Inc(NetworkStatistics.Ipv6.SendDiscards);
    SendForwardingIcmpv6Error(Data, Length, Icmpv6TypePacketTooBig, 0, Mtu, Arrival);
    Exit;
  end;
  Packet := AllocatePacket(PacketHeadroom);
  if Packet = nil then
  begin
    Inc(NetworkStatistics.Ipv6.SendDiscards);
    Exit;
  end;
  Space := AppendToPacket(Packet, Length);
  if Space = nil then
  begin
    Inc(NetworkStatistics.Ipv6.SendDiscards);
    FreePacket(Packet);
    Exit;
  end;
  CopyMemory(Space, Data, Length);
  Space[7] := Data[7] - 1;
  Packet^.NetworkInterface := Outgoing;
  Inc(NetworkStatistics.Ipv6.Forwarded);
  SendToIpv6Neighbor(Outgoing, NextHop, Packet);
end;

end.
