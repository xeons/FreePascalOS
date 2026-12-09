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
  Source address translation (masquerading, RFC 3022's NAPT) on whole
  IPv4 datagrams in a buffer, over the connection tracking table.

  Going out (from a shared network to the uplink): the flow of the
  datagram is found by its inside and remote endpoints, or begun - by a
  TCP SYN, any UDP datagram, an ICMP echo request - with an outside
  port from Network.TranslationPorts; then its source becomes the
  uplink's address and the outside port. An ICMP error a host inside
  sends about a datagram that came to it through the translator has
  the datagram it quotes (whose destination is the host) and its own
  source turned back to the outside endpoint.

  Coming in (to the uplink's address): a datagram belongs to a flow if
  it comes from the flow's remote endpoint to its outside endpoint
  (TCP, UDP, an ICMP echo reply to the outside identifier); its
  destination becomes the inside endpoint. An ICMP error about a
  datagram the translator sent out has the quoted datagram's source,
  and the error's destination, turned back to the inside endpoint
  (RFC 5508 REQ-3). Anything else coming in belongs to no flow and is
  this machine's own (so nobody outside can reach a host inside unasked).

  Checksums are updated incrementally (Network.ChecksumAdjustment): the
  IPv4 header's for the address, TCP's and UDP's for the address (in
  the pseudo-header) and port, ICMP's for the identifier. An ICMP
  error's checksum is summed again whole, as the quoted datagram
  changed. A quoted datagram may be cut short: what it does not hold is
  not updated. Datagrams must be whole (not fragments) and their IPv4
  header checked. The caller keeps the time to live and the routing.
  Self-contained, so the host tests use it as it is.
}
unit Network.AddressTranslation;

{$mode objfpc}
{$pointermath on}

interface

uses
  Network.ConnectionTracking;

const
  TranslatedProtocolIcmp = 1;
  TranslatedProtocolTcp = 6;
  TranslatedProtocolUdp = 17;

  UdpUnansweredSeconds = 30;
  UdpAnsweredSeconds = 120;
  { DNS (port 53) is over quickly; RFC 4787 REQ-5 allows the well-known
    ports less than two minutes. }
  UdpDnsSeconds = 30;
  IcmpEchoSeconds = 60;

  NanosecondsPerTranslationSecond = 1000000000;

type
  TTranslationOutcome = (
    { The datagram was rewritten. }
    TranslationDone,
    { It belongs to no flow and cannot begin one: drop it. }
    TranslationRefused);

{ A datagram (Length bytes, header first) from a shared network leaving
  by the uplink, whose address is OutsideAddress. Tag goes into new
  entries; Counter is the port search's. }
function TranslateOutgoing(var Table: TConnectionTable; var Counter: LongWord; Datagram: PByte;
  Length: LongWord; OutsideAddress: LongWord; Tag: LongWord; Now: QWord): TTranslationOutcome;
{ The flow a datagram that came to the uplink's address belongs to, or
  NoConnection (it is this machine's). Changes nothing. }
function FindIncomingFlow(constref Table: TConnectionTable; Datagram: PByte; Length: LongWord): Integer;
{ Rewrites the datagram for the flow FindIncomingFlow found: its
  destination becomes the inside endpoint (Table.Connections[Flow]). }
procedure TranslateIncoming(var Table: TConnectionTable; Flow: Integer; Datagram: PByte; Length: LongWord;
  Now: QWord);
{ How long the flow is kept from now, in seconds. }
function FlowSeconds(constref Entry: TTrackedConnection): LongWord;

implementation

uses
  Network.ByteOrder,
  Network.Checksums,
  Network.ChecksumAdjustment,
  Network.TcpTracking,
  Network.TranslationPorts;

const
  MinimumIpv4HeaderBytes = 20;
  IcmpHeaderBytes = 8;
  TcpMinimumBytes = 20;
  UdpHeaderBytes = 8;

  IcmpEchoReply = 0;
  IcmpDestinationUnreachable = 3;
  IcmpEchoRequest = 8;
  IcmpTimeExceeded = 11;
  IcmpParameterProblem = 12;

function HeaderLengthOf(Datagram: PByte): LongWord;
begin
  Result := LongWord(Datagram[0] and $0F) * 4;
end;

function IsFragment(Datagram: PByte): Boolean;
begin
  Result := (ReadBigEndian16(Datagram + 6) and $3FFF) <> 0;
end;

function IsIcmpError(IcmpType: Byte): Boolean;
begin
  Result := IcmpType in [IcmpDestinationUnreachable, IcmpTimeExceeded, IcmpParameterProblem];
end;

{ The ports of a datagram's transport header (Available bytes of it):
  TCP's and UDP's; an ICMP echo request's identifier as its source
  port (destination 0), a reply's as its destination port (source 0).
  False for anything else, or too short to hold them. }
function ReadPorts(Protocol: Byte; Transport: PByte; Available: LongWord; out SourcePort, DestinationPort: Word): Boolean;
begin
  SourcePort := 0;
  DestinationPort := 0;
  case Protocol of
    TranslatedProtocolTcp, TranslatedProtocolUdp:
      begin
        if Available < 4 then
          Exit(False);
        SourcePort := ReadBigEndian16(Transport);
        DestinationPort := ReadBigEndian16(Transport + 2);
        Result := True;
      end;
    TranslatedProtocolIcmp:
      begin
        if Available < 6 then
          Exit(False);
        case Transport[0] of
          IcmpEchoRequest: SourcePort := ReadBigEndian16(Transport + 4);
          IcmpEchoReply: DestinationPort := ReadBigEndian16(Transport + 4);
        else
          Exit(False);
        end;
        Result := True;
      end;
  else
    Result := False;
  end;
end;

{ Changes the datagram's source (IsSource) or destination address to
  NewAddress and, with ChangePort, the port on that side (an ICMP
  echo's identifier) to NewPort, updating the checksums that Available
  bytes of the datagram hold. }
procedure RewriteEndpoint(Datagram: PByte; Available: LongWord; IsSource: Boolean; NewAddress: LongWord;
  ChangePort: Boolean; NewPort: Word);
var
  HeaderLength: LongWord;
  AddressField: PByte;
  OldAddress: LongWord;
  Transport: PByte;
  TransportAvailable: LongWord;
  PortField: PByte;
  OldPort: Word;
begin
  HeaderLength := HeaderLengthOf(Datagram);
  AddressField := Datagram + 16;
  if IsSource then
    AddressField := Datagram + 12;
  OldAddress := ReadBigEndian32(AddressField);
  WriteBigEndian32(AddressField, NewAddress);
  AdjustChecksumFieldForAddress(Datagram + 10, OldAddress, NewAddress);
  if Available <= HeaderLength then
    Exit;
  Transport := Datagram + HeaderLength;
  TransportAvailable := Available - HeaderLength;
  case Datagram[9] of
    TranslatedProtocolTcp, TranslatedProtocolUdp:
      begin
        PortField := Transport + 2;
        if IsSource then
          PortField := Transport;
        OldPort := 0;
        if ChangePort and (TransportAvailable >= 4) then
        begin
          OldPort := ReadBigEndian16(PortField);
          WriteBigEndian16(PortField, NewPort);
        end;
        if (Datagram[9] = TranslatedProtocolTcp) and (TransportAvailable >= 18) then
        begin
          AdjustChecksumFieldForAddress(Transport + 16, OldAddress, NewAddress);
          if ChangePort then
            AdjustChecksumField(Transport + 16, OldPort, NewPort);
        end
        else if (Datagram[9] = TranslatedProtocolUdp) and (TransportAvailable >= 8) then
        begin
          AdjustUdpChecksumFieldForAddress(Transport + 6, OldAddress, NewAddress);
          if ChangePort then
            AdjustUdpChecksumField(Transport + 6, OldPort, NewPort);
        end;
      end;
    TranslatedProtocolIcmp:
      if ChangePort and (TransportAvailable >= 6) then
      begin
        OldPort := ReadBigEndian16(Transport + 4);
        WriteBigEndian16(Transport + 4, NewPort);
        if TransportAvailable >= 4 then
          AdjustChecksumField(Transport + 2, OldPort, NewPort);
      end;
  end;
end;

{ Sums an ICMP message's checksum again (its quoted datagram changed). }
procedure ResumIcmpChecksum(Message: PByte; Length: LongWord);
begin
  WriteBigEndian16(Message + 2, 0);
  WriteBigEndian16(Message + 2, InternetChecksum(Message, Length));
end;

function FlowSeconds(constref Entry: TTrackedConnection): LongWord;
begin
  case Entry.Protocol of
    TranslatedProtocolTcp: Result := TcpTrackingSeconds(Entry.Tcp.State);
    TranslatedProtocolUdp:
      if not Entry.SeenReply then
        Result := UdpUnansweredSeconds
      else if Entry.RemotePort = 53 then
        Result := UdpDnsSeconds
      else
        Result := UdpAnsweredSeconds;
  else
    Result := IcmpEchoSeconds;
  end;
end;

procedure Refresh(var Entry: TTrackedConnection; Now: QWord);
begin
  Entry.ExpiresAt := Now + QWord(FlowSeconds(Entry)) * NanosecondsPerTranslationSecond;
end;

{ The quoted datagram of an ICMP error (Message, Length bytes from the
  ICMP header); False if it does not hold a header and 4 bytes after. }
function FindQuoted(Message: PByte; Length: LongWord; out Quoted: PByte; out QuotedAvailable: LongWord): Boolean;
var
  QuotedHeaderLength: LongWord;
begin
  Quoted := nil;
  QuotedAvailable := 0;
  if Length < IcmpHeaderBytes + MinimumIpv4HeaderBytes then
    Exit(False);
  Quoted := Message + IcmpHeaderBytes;
  QuotedAvailable := Length - IcmpHeaderBytes;
  QuotedHeaderLength := HeaderLengthOf(Quoted);
  Result := ((Quoted[0] shr 4) = 4) and (QuotedHeaderLength >= MinimumIpv4HeaderBytes) and
    (QuotedAvailable >= QuotedHeaderLength + 4) and not IsFragment(Quoted);
end;

{ An ICMP error from inside about a datagram that came in through the
  translator (quoted: from the remote to the inside endpoint). }
function TranslateOutgoingError(var Table: TConnectionTable; Datagram: PByte; Length: LongWord;
  OutsideAddress: LongWord): TTranslationOutcome;
var
  HeaderLength: LongWord;
  Message: PByte;
  Quoted: PByte;
  QuotedAvailable: LongWord;
  QuotedHeaderLength: LongWord;
  RemotePort: Word;
  InsidePort: Word;
  Flow: Integer;
  Entry: PTrackedConnection;
begin
  HeaderLength := HeaderLengthOf(Datagram);
  Message := Datagram + HeaderLength;
  if not FindQuoted(Message, Length - HeaderLength, Quoted, QuotedAvailable) then
    Exit(TranslationRefused);
  QuotedHeaderLength := HeaderLengthOf(Quoted);
  if not ReadPorts(Quoted[9], Quoted + QuotedHeaderLength, QuotedAvailable - QuotedHeaderLength, RemotePort,
     InsidePort) then
    Exit(TranslationRefused);
  if ReadBigEndian32(Quoted + 16) <> ReadBigEndian32(Datagram + 12) then
    Exit(TranslationRefused);
  Flow := FindInsideConnection(Table, Quoted[9], ReadBigEndian32(Quoted + 16), InsidePort,
    ReadBigEndian32(Quoted + 12), RemotePort);
  if (Flow = NoConnection) or (Table.Connections[Flow].OutsideAddress <> OutsideAddress) then
    Exit(TranslationRefused);
  Entry := @Table.Connections[Flow];
  RewriteEndpoint(Quoted, QuotedAvailable, False, Entry^.OutsideAddress, True, Entry^.OutsidePort);
  RewriteEndpoint(Datagram, HeaderLength, True, Entry^.OutsideAddress, False, 0);
  ResumIcmpChecksum(Message, Length - HeaderLength);
  Inc(Entry^.PacketsOut);
  Result := TranslationDone;
end;

function TranslateOutgoing(var Table: TConnectionTable; var Counter: LongWord; Datagram: PByte;
  Length: LongWord; OutsideAddress: LongWord; Tag: LongWord; Now: QWord): TTranslationOutcome;
var
  HeaderLength: LongWord;
  Protocol: Byte;
  Transport: PByte;
  TransportLength: LongWord;
  Source: LongWord;
  Destination: LongWord;
  SourcePort: Word;
  DestinationPort: Word;
  OutsidePort: Word;
  Flow: Integer;
  Entry: PTrackedConnection;
  TcpFlags: Byte;
begin
  Result := TranslationRefused;
  if Length < MinimumIpv4HeaderBytes then
    Exit;
  HeaderLength := HeaderLengthOf(Datagram);
  if (HeaderLength < MinimumIpv4HeaderBytes) or (HeaderLength > Length) or IsFragment(Datagram) then
    Exit;
  Protocol := Datagram[9];
  Transport := Datagram + HeaderLength;
  TransportLength := Length - HeaderLength;
  TcpFlags := 0;
  case Protocol of
    TranslatedProtocolTcp:
      begin
        if TransportLength < TcpMinimumBytes then
          Exit;
        TcpFlags := Transport[13];
      end;
    TranslatedProtocolUdp:
      if TransportLength < UdpHeaderBytes then
        Exit;
    TranslatedProtocolIcmp:
      begin
        if TransportLength < IcmpHeaderBytes then
          Exit;
        if IsIcmpError(Transport[0]) then
          Exit(TranslateOutgoingError(Table, Datagram, Length, OutsideAddress));
      end;
  else
    Exit;
  end;
  if not ReadPorts(Protocol, Transport, TransportLength, SourcePort, DestinationPort) then
    Exit;
  { An echo reply going out answers nothing that came through here. }
  if (Protocol = TranslatedProtocolIcmp) and (Transport[0] <> IcmpEchoRequest) then
    Exit;
  Source := ReadBigEndian32(Datagram + 12);
  Destination := ReadBigEndian32(Datagram + 16);
  Flow := FindInsideConnection(Table, Protocol, Source, SourcePort, Destination, DestinationPort);
  if (Flow <> NoConnection) and (Table.Connections[Flow].OutsideAddress <> OutsideAddress) then
  begin
    { The uplink's address changed: the old translation is no use. }
    RemoveConnection(Table, Flow);
    Flow := NoConnection;
  end;
  if Flow = NoConnection then
  begin
    if (Protocol = TranslatedProtocolTcp) and not TcpSegmentOpensConnection(TcpFlags) then
      Exit;
    OutsidePort := ChooseOutsidePort(Table, Protocol, Source, SourcePort, OutsideAddress, Counter);
    if OutsidePort = 0 then
      Exit;
    Flow := AddConnection(Table, Protocol, Source, SourcePort, Destination, DestinationPort, OutsideAddress,
      OutsidePort, Tag, Now, Now);
    if Flow = NoConnection then
      Exit;
  end;
  Entry := @Table.Connections[Flow];
  if Protocol = TranslatedProtocolTcp then
    TrackTcpSegment(Entry^.Tcp, TcpFlags, True);
  Inc(Entry^.PacketsOut);
  Refresh(Entry^, Now);
  RewriteEndpoint(Datagram, Length, True, OutsideAddress, True, Entry^.OutsidePort);
  Result := TranslationDone;
end;

function FindIncomingError(constref Table: TConnectionTable; Datagram: PByte; Length: LongWord): Integer;
var
  HeaderLength: LongWord;
  Quoted: PByte;
  QuotedAvailable: LongWord;
  QuotedHeaderLength: LongWord;
  OutsidePort: Word;
  RemotePort: Word;
begin
  Result := NoConnection;
  HeaderLength := HeaderLengthOf(Datagram);
  if not FindQuoted(Datagram + HeaderLength, Length - HeaderLength, Quoted, QuotedAvailable) then
    Exit;
  QuotedHeaderLength := HeaderLengthOf(Quoted);
  if not ReadPorts(Quoted[9], Quoted + QuotedHeaderLength, QuotedAvailable - QuotedHeaderLength, OutsidePort,
     RemotePort) then
    Exit;
  { The quoted datagram went out from the outside endpoint. }
  if ReadBigEndian32(Quoted + 12) <> ReadBigEndian32(Datagram + 16) then
    Exit;
  Result := FindOutsideConnection(Table, Quoted[9], ReadBigEndian32(Quoted + 16), RemotePort,
    ReadBigEndian32(Quoted + 12), OutsidePort);
end;

function FindIncomingFlow(constref Table: TConnectionTable; Datagram: PByte; Length: LongWord): Integer;
var
  HeaderLength: LongWord;
  Protocol: Byte;
  Transport: PByte;
  TransportLength: LongWord;
  SourcePort: Word;
  DestinationPort: Word;
begin
  Result := NoConnection;
  if Length < MinimumIpv4HeaderBytes then
    Exit;
  HeaderLength := HeaderLengthOf(Datagram);
  if (HeaderLength < MinimumIpv4HeaderBytes) or (HeaderLength > Length) or IsFragment(Datagram) then
    Exit;
  Protocol := Datagram[9];
  Transport := Datagram + HeaderLength;
  TransportLength := Length - HeaderLength;
  case Protocol of
    TranslatedProtocolTcp:
      if TransportLength < TcpMinimumBytes then
        Exit;
    TranslatedProtocolUdp:
      if TransportLength < UdpHeaderBytes then
        Exit;
    TranslatedProtocolIcmp:
      begin
        if TransportLength < IcmpHeaderBytes then
          Exit;
        if IsIcmpError(Transport[0]) then
          Exit(FindIncomingError(Table, Datagram, Length));
        if Transport[0] <> IcmpEchoReply then
          Exit;
      end;
  else
    Exit;
  end;
  if not ReadPorts(Protocol, Transport, TransportLength, SourcePort, DestinationPort) then
    Exit;
  Result := FindOutsideConnection(Table, Protocol, ReadBigEndian32(Datagram + 12), SourcePort,
    ReadBigEndian32(Datagram + 16), DestinationPort);
end;

procedure TranslateIncoming(var Table: TConnectionTable; Flow: Integer; Datagram: PByte; Length: LongWord;
  Now: QWord);
var
  Entry: PTrackedConnection;
  HeaderLength: LongWord;
  Message: PByte;
  Quoted: PByte;
  QuotedAvailable: LongWord;
begin
  if (Flow < 0) or (Flow >= MaximumTrackedConnections) or not Table.Connections[Flow].InUse then
    Exit;
  Entry := @Table.Connections[Flow];
  HeaderLength := HeaderLengthOf(Datagram);
  Message := Datagram + HeaderLength;
  if (Datagram[9] = TranslatedProtocolIcmp) and IsIcmpError(Message[0]) then
  begin
    if not FindQuoted(Message, Length - HeaderLength, Quoted, QuotedAvailable) then
      Exit;
    RewriteEndpoint(Quoted, QuotedAvailable, True, Entry^.InsideAddress, True, Entry^.InsidePort);
    RewriteEndpoint(Datagram, HeaderLength, False, Entry^.InsideAddress, False, 0);
    ResumIcmpChecksum(Message, Length - HeaderLength);
    Inc(Entry^.PacketsIn);
    Exit;
  end;
  if Entry^.Protocol = TranslatedProtocolTcp then
    TrackTcpSegment(Entry^.Tcp, Message[13], False);
  Entry^.SeenReply := True;
  Inc(Entry^.PacketsIn);
  Refresh(Entry^, Now);
  RewriteEndpoint(Datagram, Length, False, Entry^.InsideAddress, True, Entry^.InsidePort);
end;

end.
