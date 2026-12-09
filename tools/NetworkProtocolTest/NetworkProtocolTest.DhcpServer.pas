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
  The DHCP server of shared interfaces on the host: what the client
  side builds is read back by the server, what the server answers is
  read back by the client side (the two ends of the system talking to
  each other), and the address pool's choices (a client keeps its
  address, gets the one it asks for, the first free one; offers and
  leases run out; declined addresses are kept back; the range).
}
unit NetworkProtocolTest.DhcpServer;

{$mode objfpc}
{$H+}

interface

procedure RunDhcpServerChecks;

implementation

uses
  SysUtils,
  TestChecks,
  Sys.InternetAddresses,
  NetworkService.DhcpMessages,
  NetworkService.DhcpServerMessages,
  NetworkService.DhcpAddressPool;

const
  FirstClient: TEthernetAddress = ($52, $54, $00, $AA, $00, $01);
  SecondClient: TEthernetAddress = ($52, $54, $00, $AA, $00, $02);
  ThirdClient: TEthernetAddress = ($52, $54, $00, $AA, $00, $03);
  FourthClient: TEthernetAddress = ($52, $54, $00, $AA, $00, $04);
  Server = $0A2A0001;  { 10.42.0.1 }

procedure CheckMessages;
var
  Parameters: TDhcpRequestParameters;
  Buffer: array[0..MaximumDhcpMessage - 1] of Byte;
  Length: LongWord;
  Message: TDhcpClientMessage;
  Answer: TDhcpServerAnswer;
  Reply: TDhcpReply;
begin
  Parameters := Default(TDhcpRequestParameters);
  Parameters.Kind := DhcpRequest;
  Parameters.TransactionId := $DEADBEEF;
  Parameters.BroadcastReply := True;
  Parameters.HardwareAddress := FirstClient;
  Parameters.ClientAddress := AnyIpv4Address;
  Parameters.HasRequestedAddress := True;
  Parameters.RequestedAddress := Ipv4Address(10, 42, 0, 100);
  Parameters.HasServerIdentifier := True;
  Parameters.ServerIdentifier := Ipv4Address(10, 42, 0, 1);
  Parameters.HostName := 'client';
  Parameters.AskForParameters := True;
  Check(BuildDhcpMessage(Parameters, @Buffer[0], SizeOf(Buffer), Length), 'dhcp server: the client builds a REQUEST');
  Check(ParseDhcpClientMessage(@Buffer[0], Length, Message), 'dhcp server: and the server reads it');
  Check((Message.Kind = DhcpRequest) and (Message.TransactionId = $DEADBEEF) and
    CompareMem(@Message.HardwareAddress[0], @FirstClient[0], 6), 'dhcp server: its type, transaction and hardware');
  Check(Message.HasRequestedAddress and AddressesAreEqual(Message.RequestedAddress, Ipv4Address(10, 42, 0, 100)),
    'dhcp server: the address asked for');
  Check(Message.HasServerIdentifier and AddressesAreEqual(Message.ServerIdentifier, Ipv4Address(10, 42, 0, 1)),
    'dhcp server: the server chosen');
  Check(Message.HostName = 'client', 'dhcp server: the host name');
  Check((Message.Flags and $8000) <> 0, 'dhcp server: the broadcast flag');
  { The answer, read by the client side. }
  Answer := Default(TDhcpServerAnswer);
  Answer.Kind := DhcpAcknowledge;
  Answer.TransactionId := $DEADBEEF;
  Answer.Flags := $8000;
  Answer.HardwareAddress := FirstClient;
  Answer.ClientAddress := AnyIpv4Address;
  Answer.YourAddress := Ipv4Address(10, 42, 0, 100);
  Answer.ServerIdentifier := Ipv4Address(10, 42, 0, 1);
  Answer.LeaseSeconds := 3600;
  Answer.PrefixLength := 24;
  Answer.Router := Ipv4Address(10, 42, 0, 1);
  SetLength(Answer.DnsServers, 1);
  Answer.DnsServers[0] := Ipv4Address(10, 42, 0, 1);
  Answer.DomainName := 'shared.lan';
  Check(BuildDhcpServerAnswer(Answer, @Buffer[0], SizeOf(Buffer), Length) and (Length >= 300),
    'dhcp server: builds an ACK of at least 300 bytes');
  Check(ParseDhcpReply(@Buffer[0], Length, FirstClient, Reply), 'dhcp server: the client side reads the ACK');
  Check((Reply.Kind = DhcpAcknowledge) and (Reply.TransactionId = $DEADBEEF) and
    AddressesAreEqual(Reply.YourAddress, Ipv4Address(10, 42, 0, 100)), 'dhcp server: its type and address');
  Check(Reply.HasSubnetMask and (Reply.PrefixLength = 24), 'dhcp server: the mask');
  Check((System.Length(Reply.Routers) = 1) and AddressesAreEqual(Reply.Routers[0], Ipv4Address(10, 42, 0, 1)),
    'dhcp server: the router');
  Check((System.Length(Reply.DnsServers) = 1) and AddressesAreEqual(Reply.DnsServers[0], Ipv4Address(10, 42, 0, 1)),
    'dhcp server: the DNS server (the forwarder)');
  Check(Reply.HasLeaseTime and (Reply.LeaseSeconds = 3600) and Reply.HasRenewalTime and
    (Reply.RenewalSeconds = 1800) and Reply.HasRebindingTime and (Reply.RebindingSeconds = 3150),
    'dhcp server: the lease, T1 and T2');
  Check(Reply.HasServerIdentifier and AddressesAreEqual(Reply.ServerIdentifier, Ipv4Address(10, 42, 0, 1)),
    'dhcp server: the server identifier');
  Check(Reply.DomainName = 'shared.lan', 'dhcp server: the domain name');
  Check(not ParseDhcpReply(@Buffer[0], Length, SecondClient, Reply), 'dhcp server: another client ignores it');
  Check(not ParseDhcpClientMessage(@Buffer[0], Length, Message), 'dhcp server: a reply is no client message');
  Answer.Kind := DhcpNegativeAcknowledge;
  BuildDhcpServerAnswer(Answer, @Buffer[0], SizeOf(Buffer), Length);
  Check(ParseDhcpReply(@Buffer[0], Length, FirstClient, Reply) and (Reply.Kind = DhcpNegativeAcknowledge) and
    (System.Length(Reply.Routers) = 0), 'dhcp server: a NAK carries no configuration');
end;

procedure CheckPool;
var
  Pool: TDhcpAddressPool;
  First: LongWord;
  Last: LongWord;
  Given: LongWord;
  Second: LongWord;
begin
  Check(DefaultDhcpRange(Server, 24, First, Last) and (First = $0A2A0064) and (Last = $0A2A00C7),
    'pool: a /24 hands out hosts 100-199');
  Check(DefaultDhcpRange($C0A80001, 28, First, Last) and (First = $C0A80001) and (Last = $C0A8000E),
    'pool: a /28 every host');
  Check(not DefaultDhcpRange(Server, 31, First, Last), 'pool: a /31 has no room');
  Pool := TDhcpAddressPool.Create(Server, 24, 3600);
  try
    Given := Pool.Offer(FirstClient, 0, 1000);
    Check(Given = $0A2A0064, 'pool: the first free address is offered');
    Check(Pool.Offer(SecondClient, $0A2A0064, 1000) <> $0A2A0064, 'pool: an offered address is not offered again');
    Check(Pool.Acknowledge(FirstClient, Given, 2000), 'pool: the client takes it');
    Check(not Pool.Acknowledge(SecondClient, Given, 2000), 'pool: nobody else may');
    Check(Pool.Offer(FirstClient, 0, 3000) = Given, 'pool: a client keeps its address');
    Check(Pool.BoundCount(3000) = 1, 'pool: one bound');
    Second := Pool.Offer(ThirdClient, $0A2A0080, 3000);
    Check(Second = $0A2A0080, 'pool: the address asked for, if free');
    Check(Pool.Offer(ThirdClient, $0A2A0001, 4000) = $0A2A0080, 'pool: the server''s own is never given');
    Check(Pool.Offer(ThirdClient, $0A2B0005, 4000) = $0A2A0080, 'pool: nor one outside the range');
    Check(Pool.Acknowledge(ThirdClient, $0A2A0081, 5000), 'pool: a client may move to another free address');
    Check(Pool.Offer(FourthClient, $0A2A0080, 6000) = $0A2A0080, 'pool: and its old one is free again');
    Check(Pool.Offer(SecondClient, $0A2A0090, 6000) <> $0A2A0090, 'pool: a client with an offer keeps it');
    { Offers run out after a minute. }
    Pool.Expire(6000 + OfferSeconds * 1000);
    Check(Pool.Offer(FirstClient, 0, 70000) = Given, 'pool: a lease outlives offers');
    { A declined address is kept back. }
    Pool.Decline(SecondClient, $0A2A0082, 70000);
    Check(Pool.Offer(SecondClient, $0A2A0082, 71000) <> $0A2A0082, 'pool: a declined address is kept back');
    Check(not Pool.Acknowledge(SecondClient, $0A2A0082, 71000), 'pool: and cannot be taken');
    Pool.Expire(71000 + DeclinedSeconds * 1000);
    { Released. }
    Pool.Release(FirstClient, Given);
    Check(Pool.Acknowledge(SecondClient, Given, 80000), 'pool: a released address may be taken');
    { Leases end. }
    Pool.Expire(80000 + 3600 * 1000);
    Check(Pool.BoundCount(80000 + 3600 * 1000) = 0, 'pool: leases end');
  finally
    Pool.Free;
  end;
end;

procedure RunDhcpServerChecks;
begin
  CheckMessages;
  CheckPool;
end;

end.
