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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Forwarding and connection sharing: the requests of
  CallConnectionSharingRequest (Network.ConnectionSharing,
  Processes.SharingCalls). Included at the end of Abi.SystemCalls.inc.

  Forwarding passes datagrams that arrive on an interface and are not
  for this machine on to another interface by the routes (IPv4 and
  IPv6 apart). It is off at first; it is turned on for every interface
  (an empty interface name) or for those named, and a datagram is
  forwarded if its arrival interface allows it.

  Sharing an uplink with a downstream interface makes this machine the
  router of the downstream network: what its hosts send outwards is
  forwarded and leaves by the uplink with the uplink's IPv4 address
  (source address translation, with connection tracking), and only the
  answers come back in. Datagrams from the uplink to the downstream
  network that are not answers are not forwarded (unless
  ShareFlagAllowInbound), even when forwarding is on everywhere. The
  flags also tell the network service to serve DHCP and DNS on the
  downstream interface; the kernel itself does not look at them. The
  downstream interface needs an IPv4 address of its own (the hosts'
  gateway); a later change of the uplink's address is followed.

  Listing is for anyone; changing is root's (ErrorNotPermitted).
}
const
  { (Operation, Address, Length): SharingOperation* below. Returns 0,
    or for a listing how many records there are. }
  CallConnectionSharingRequest = 340;

  { Address: a TAbiConnectionShare (UplinkName, DownstreamName, Flags).
    The downstream interface's share is replaced if it had one.
    ErrorNotFound for a name no interface has, ErrorInvalidArgument for
    loopback, the same interface twice, or a downstream that is the
    uplink of another share; ErrorNoSpace past MaximumConnectionShares. }
  SharingOperationShare = 1;
  { Address: a TAbiConnectionShare of which DownstreamName counts; its
    translations are forgotten. ErrorNotFound if it shares nothing. }
  SharingOperationStopSharing = 2;
  { Address, Length: room for Length TAbiConnectionShare records. }
  SharingOperationListShares = 3;
  { Address: a TAbiForwardingSettings; an empty InterfaceName sets the
    switch for every interface. }
  SharingOperationSetForwarding = 4;
  { Address: a TAbiForwardingSettings whose InterfaceName says which
    (empty: the switch for every interface); Forwarding is filled in. }
  SharingOperationGetForwarding = 5;
  { Address, Length: room for Length TAbiTranslationEntry records, the
    connection tracking table. }
  SharingOperationListTranslations = 6;

  MaximumConnectionShares = 8;

  { TAbiConnectionShare.Flags. }
  { The network service serves DHCP on the downstream interface. }
  ShareFlagDhcpServer = $01;
  { The network service answers DNS on the downstream interface's
    address, asking the system's DNS servers. }
  ShareFlagDnsForwarder = $02;
  { Datagrams from the uplink to the downstream network are forwarded
    too (a routed network rather than a hidden one). }
  ShareFlagAllowInbound = $04;
  { IPv6 that arrives on the downstream interface is forwarded too (by
    the routes, untranslated). }
  ShareFlagIpv6Forwarding = $08;

  { TAbiForwardingSettings.Forwarding. }
  ForwardingIpv4 = $01;
  ForwardingIpv6 = $02;

type
  TAbiConnectionShare = record
    UplinkName: array[0..NetworkInterfaceNameCapacity - 1] of Char;
    DownstreamName: array[0..NetworkInterfaceNameCapacity - 1] of Char;
    { ShareFlag*. }
    Flags: LongWord;
    { Listing: the translations it has now. }
    TranslationCount: LongWord;
    { Listing: the uplink's IPv4 address the downstream hosts appear
      with (all zero while it has none). }
    OutsideAddress: array[0..3] of Byte;
    Reserved: LongWord;
    { Listing: datagrams translated going out and coming in. }
    PacketsOut: QWord;
    PacketsIn: QWord;
  end;
  PAbiConnectionShare = ^TAbiConnectionShare;

  TAbiForwardingSettings = record
    { Empty: every interface. }
    InterfaceName: array[0..NetworkInterfaceNameCapacity - 1] of Char;
    { Forwarding*. Getting an interface's: its own switches with every
      interface's or'ed in, and ForwardingIpv4 while it is a share's
      downstream (ForwardingIpv6 with ShareFlagIpv6Forwarding). }
    Forwarding: LongWord;
    Reserved: LongWord;
  end;
  PAbiForwardingSettings = ^TAbiForwardingSettings;

  { One translated flow (the connection tracking table). }
  TAbiTranslationEntry = record
    { ProtocolTcp, ProtocolUdp or ProtocolIcmp. }
    Protocol: LongWord;
    { TCP: TcpState* (SYN_SENT, SYN_RECEIVED, ESTABLISHED, FIN_WAIT_1
      for one side closed, LAST_ACK for both, TIME_WAIT, CLOSED); 0 for
      the others. }
    State: LongWord;
    InsideAddress: array[0..3] of Byte;
    RemoteAddress: array[0..3] of Byte;
    OutsideAddress: array[0..3] of Byte;
    { An ICMP echo's identifiers in InsidePort and OutsidePort (its
      RemotePort is 0). }
    InsidePort: Word;
    RemotePort: Word;
    OutsidePort: Word;
    { 1: an answer came back. }
    Answered: Word;
    ExpiresInSeconds: LongWord;
    PacketsOut: QWord;
    PacketsIn: QWord;
  end;
  PAbiTranslationEntry = ^TAbiTranslationEntry;
