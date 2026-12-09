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
  Connection sharing's pure logic on the host:
    - incremental checksum updates (RFC 1624) against checksums summed
      again whole, UDP's "no checksum" kept;
    - TCP connection following: the handshake, closing either way,
      resets, the ports used again, and each state's time;
    - the connection tracking table: finding by inside and by outside
      endpoint, removing, expiry, a full table giving way;
    - outside ports: endpoint-independent mapping, port preservation,
      one owner a port, the range;
    - address translation of UDP, TCP and ICMP echo both ways with
      every checksum checked, unsolicited datagrams refused, ICMP errors
      translated both ways with the datagram they quote, flows expiring,
      the uplink's address changing;
    - cutting IPv4 datagrams into fragments (copied options, offsets of
      a fragment cut again);
    - which addresses a router passes on.
}
program SharingTest;

{$mode objfpc}
{$H+}
{$pointermath on}

uses
  SysUtils,
  TestChecks,
  Network.ByteOrder,
  Network.Checksums,
  Network.ChecksumAdjustment,
  Network.TcpTracking,
  Network.ConnectionTracking,
  Network.TranslationPorts,
  Network.AddressTranslation,
  Network.Ipv4FragmentBuilder,
  Network.ForwardingRules;

const
  Second = QWord(1000000000);
  InsideHost = $0A2A0064;      { 10.42.0.100 }
  OtherInsideHost = $0A2A0065; { 10.42.0.101 }
  Uplink = $0A00020F;          { 10.0.2.15 }
  NewUplink = $0A000210;       { 10.0.2.16 }
  RemoteHost = $5DB8D822;      { 93.184.216.34 }
  OtherRemote = $01010101;
  Router = $0A000202;

type
  TBuffer = array[0..2047] of Byte;

var
  Table: PConnectionTable;
  Counter: LongWord;

function Address(A, B, C, D: Byte): LongWord;
begin
  Result := (LongWord(A) shl 24) or (LongWord(B) shl 16) or (LongWord(C) shl 8) or D;
end;

{ --- Building datagrams -------------------------------------------------- }

procedure WriteIpHeader(Datagram: PByte; TotalLength: Word; Protocol: Byte; Source, Destination: LongWord);
begin
  FillChar(Datagram^, 20, 0);
  Datagram[0] := $45;
  WriteBigEndian16(Datagram + 2, TotalLength);
  WriteBigEndian16(Datagram + 4, $1234);
  WriteBigEndian16(Datagram + 6, $4000);
  Datagram[8] := 64;
  Datagram[9] := Protocol;
  WriteBigEndian32(Datagram + 12, Source);
  WriteBigEndian32(Datagram + 16, Destination);
  WriteBigEndian16(Datagram + 10, InternetChecksum(Datagram, 20));
end;

function TransportChecksum(Datagram: PByte; Length: LongWord): Word;
var
  Sum: LongWord;
begin
  Sum := PseudoHeaderSum(ReadBigEndian32(Datagram + 12), ReadBigEndian32(Datagram + 16), Datagram[9], Length - 20);
  Result := FinishChecksum(AddToChecksum(Sum, Datagram + 20, Length - 20));
end;

function BuildUdp(var Buffer: TBuffer; Source: LongWord; SourcePort: Word; Destination: LongWord;
  DestinationPort: Word; PayloadLength: Word): LongWord;
var
  Index: Integer;
begin
  Result := 20 + 8 + PayloadLength;
  WriteIpHeader(@Buffer[0], Result, 17, Source, Destination);
  WriteBigEndian16(@Buffer[20], SourcePort);
  WriteBigEndian16(@Buffer[22], DestinationPort);
  WriteBigEndian16(@Buffer[24], 8 + PayloadLength);
  WriteBigEndian16(@Buffer[26], 0);
  for Index := 0 to PayloadLength - 1 do
    Buffer[28 + Index] := Byte(Index * 7 + 3);
  WriteBigEndian16(@Buffer[26], TransportChecksum(@Buffer[0], Result));
end;

function BuildTcp(var Buffer: TBuffer; Source: LongWord; SourcePort: Word; Destination: LongWord;
  DestinationPort: Word; Flags: Byte): LongWord;
begin
  Result := 20 + 20 + 5;
  WriteIpHeader(@Buffer[0], Result, 6, Source, Destination);
  FillChar(Buffer[20], 25, 0);
  WriteBigEndian16(@Buffer[20], SourcePort);
  WriteBigEndian16(@Buffer[22], DestinationPort);
  WriteBigEndian32(@Buffer[24], $01020304);
  Buffer[32] := $50;
  Buffer[33] := Flags;
  WriteBigEndian16(@Buffer[34], 65535);
  Buffer[40] := Ord('h');
  Buffer[41] := Ord('e');
  Buffer[42] := Ord('l');
  Buffer[43] := Ord('l');
  Buffer[44] := Ord('o');
  WriteBigEndian16(@Buffer[36], TransportChecksum(@Buffer[0], Result));
end;

function BuildEcho(var Buffer: TBuffer; Source, Destination: LongWord; IcmpType: Byte; Identifier: Word): LongWord;
begin
  Result := 20 + 8 + 16;
  WriteIpHeader(@Buffer[0], Result, 1, Source, Destination);
  FillChar(Buffer[20], 24, $AB);
  Buffer[20] := IcmpType;
  Buffer[21] := 0;
  WriteBigEndian16(@Buffer[22], 0);
  WriteBigEndian16(@Buffer[24], Identifier);
  WriteBigEndian16(@Buffer[26], 7);
  WriteBigEndian16(@Buffer[22], InternetChecksum(@Buffer[20], Result - 20));
end;

{ An ICMP error from Source to Destination quoting the first QuoteBytes
  of Original. }
function BuildIcmpError(var Buffer: TBuffer; Source, Destination: LongWord; IcmpType, Code: Byte;
  constref Original: TBuffer; QuoteBytes: LongWord): LongWord;
begin
  Result := 20 + 8 + QuoteBytes;
  WriteIpHeader(@Buffer[0], Result, 1, Source, Destination);
  FillChar(Buffer[20], 8, 0);
  Buffer[20] := IcmpType;
  Buffer[21] := Code;
  Move(Original[0], Buffer[28], QuoteBytes);
  WriteBigEndian16(@Buffer[22], InternetChecksum(@Buffer[20], Result - 20));
end;

{ --- Reading them -------------------------------------------------------- }

function SourceOf(constref Buffer: TBuffer): LongWord;
begin
  Result := ReadBigEndian32(@Buffer[12]);
end;

function DestinationOf(constref Buffer: TBuffer): LongWord;
begin
  Result := ReadBigEndian32(@Buffer[16]);
end;

function SourcePortOf(constref Buffer: TBuffer): Word;
begin
  Result := ReadBigEndian16(@Buffer[20]);
end;

function DestinationPortOf(constref Buffer: TBuffer): Word;
begin
  Result := ReadBigEndian16(@Buffer[22]);
end;

function HeaderChecksumIsRight(Datagram: PByte): Boolean;
begin
  Result := InternetChecksum(Datagram, LongWord(Datagram[0] and $0F) * 4) = 0;
end;

function TransportChecksumIsRight(var Buffer: TBuffer; Length: LongWord): Boolean;
begin
  if Buffer[9] = 1 then
    Result := InternetChecksum(@Buffer[20], Length - 20) = 0
  else
    Result := TransportChecksum(@Buffer[0], Length) = 0;
end;

function ChecksumsAreRight(var Buffer: TBuffer; Length: LongWord): Boolean;
begin
  Result := HeaderChecksumIsRight(@Buffer[0]) and TransportChecksumIsRight(Buffer, Length);
end;

{ --- Checksum adjustment ------------------------------------------------- }

procedure TestChecksumAdjustment;
var
  Buffer: TBuffer;
  Length: LongWord;
  Expected: Word;
  OldAddress: LongWord;
begin
  Length := BuildUdp(Buffer, InsideHost, 5353, RemoteHost, 53, 33);
  OldAddress := ReadBigEndian32(@Buffer[12]);
  WriteBigEndian32(@Buffer[12], Uplink);
  AdjustChecksumFieldForAddress(@Buffer[10], OldAddress, Uplink);
  AdjustUdpChecksumFieldForAddress(@Buffer[26], OldAddress, Uplink);
  WriteBigEndian16(@Buffer[20], 40000);
  AdjustUdpChecksumField(@Buffer[26], 5353, 40000);
  Check(HeaderChecksumIsRight(@Buffer[0]), 'checksum: the IPv4 header after an address change');
  Check(TransportChecksumIsRight(Buffer, Length), 'checksum: UDP after address and port changes (odd length)');
  WriteBigEndian16(@Buffer[26], 0);
  AdjustUdpChecksumFieldForAddress(@Buffer[26], Uplink, InsideHost);
  Check(ReadBigEndian16(@Buffer[26]) = 0, 'checksum: UDP without a checksum keeps none');
  Expected := AdjustChecksum($0000, $1234, $1234);
  Check(Expected = $0000, 'checksum: an unchanged word changes nothing');
  { RFC 1624's example: a sum of $DD2F, a word $5555 becoming $3285. }
  { RFC 1624 section 4: HC $DD2F, a word $5555 becoming $3285: $0000
    by equation 3 (equation 2 gave the wrong $FFFF). }
  Check(AdjustChecksum($DD2F, $5555, $3285) = $0000, 'checksum: RFC 1624 section 4''s example');
  { Lowering the time to live (the word holding it and the protocol). }
  Length := BuildTcp(Buffer, InsideHost, 1000, RemoteHost, 80, TcpFlagSyn);
  AdjustChecksumField(@Buffer[10], ReadBigEndian16(@Buffer[8]), ReadBigEndian16(@Buffer[8]) - $0100);
  Buffer[8] := Buffer[8] - 1;
  Check(HeaderChecksumIsRight(@Buffer[0]), 'checksum: the header after the time to live went down');
end;

{ --- TCP following ------------------------------------------------------- }

procedure TestTcpTracking;
var
  Tracking: TTcpTracking;
begin
  Tracking := Default(TTcpTracking);
  TrackTcpSegment(Tracking, TcpFlagAck, True);
  Check(Tracking.State = TcpTrackingNone, 'tcp: an ACK begins nothing');
  TrackTcpSegment(Tracking, TcpFlagSyn, False);
  Check(Tracking.State = TcpTrackingNone, 'tcp: a SYN from outside begins nothing');
  TrackTcpSegment(Tracking, TcpFlagSyn, True);
  Check(Tracking.State = TcpTrackingSynSent, 'tcp: a SYN from inside: SYN_SENT');
  Check(TcpTrackingSeconds(Tracking.State) = TcpSynSeconds, 'tcp: SYN_SENT is kept 120 s');
  TrackTcpSegment(Tracking, TcpFlagSyn or TcpFlagAck, False);
  Check(Tracking.State = TcpTrackingSynReceived, 'tcp: the SYN-ACK: SYN_RECEIVED');
  TrackTcpSegment(Tracking, TcpFlagAck, True);
  Check(Tracking.State = TcpTrackingEstablished, 'tcp: the ACK: ESTABLISHED');
  Check(TcpTrackingSeconds(Tracking.State) >= 7440, 'tcp: ESTABLISHED is kept at least 2 h 4 min (RFC 5382)');
  TrackTcpSegment(Tracking, TcpFlagFin or TcpFlagAck, False);
  Check(Tracking.State = TcpTrackingFinWait, 'tcp: a FIN from outside: FIN_WAIT');
  Check(TcpTrackingSeconds(Tracking.State) >= 240, 'tcp: closing states are kept at least 4 min');
  TrackTcpSegment(Tracking, TcpFlagFin or TcpFlagAck, True);
  Check(Tracking.State = TcpTrackingLastAck, 'tcp: the FIN back: LAST_ACK');
  TrackTcpSegment(Tracking, TcpFlagAck, True);
  Check(Tracking.State = TcpTrackingLastAck, 'tcp: an ACK from the side that closed last changes nothing');
  TrackTcpSegment(Tracking, TcpFlagAck, False);
  Check(Tracking.State = TcpTrackingTimeWait, 'tcp: the last ACK: TIME_WAIT');
  TrackTcpSegment(Tracking, TcpFlagSyn, True);
  Check((Tracking.State = TcpTrackingSynSent) and not Tracking.InsideClosed and not Tracking.OutsideClosed,
    'tcp: a new SYN from inside after TIME_WAIT starts again');
  TrackTcpSegment(Tracking, TcpFlagReset, False);
  Check(Tracking.State = TcpTrackingClosed, 'tcp: a reset: CLOSED');
  Check(TcpTrackingSeconds(Tracking.State) = TcpClosedSeconds, 'tcp: CLOSED is kept 10 s');
  Check(TcpSegmentOpensConnection(TcpFlagSyn) and not TcpSegmentOpensConnection(TcpFlagSyn or TcpFlagAck) and
    not TcpSegmentOpensConnection(TcpFlagSyn or TcpFlagReset), 'tcp: only a bare SYN opens');
end;

{ --- The table ----------------------------------------------------------- }

procedure TestConnectionTable;
var
  Index: Integer;
  First: Integer;
  SecondFlow: Integer;
  Added: Integer;
  Port: Word;
begin
  InitializeConnectionTable(Table^, 12345);
  First := AddConnection(Table^, 17, InsideHost, 5000, RemoteHost, 53, Uplink, 40000, 1, 0, 30 * Second);
  SecondFlow := AddConnection(Table^, 6, InsideHost, 5000, RemoteHost, 80, Uplink, 40001, 2, 0, 60 * Second);
  Check((First <> NoConnection) and (SecondFlow <> NoConnection) and (Table^.Count = 2), 'table: two entries');
  Check(FindInsideConnection(Table^, 17, InsideHost, 5000, RemoteHost, 53) = First, 'table: found by inside endpoint');
  Check(FindInsideConnection(Table^, 17, InsideHost, 5000, RemoteHost, 54) = NoConnection,
    'table: another remote port is another flow');
  Check(FindOutsideConnection(Table^, 6, RemoteHost, 80, Uplink, 40001) = SecondFlow, 'table: found by outside endpoint');
  Check(FindOutsideConnection(Table^, 6, OtherRemote, 80, Uplink, 40001) = NoConnection,
    'table: another remote is not let in');
  Check(FindOutsidePortOwner(Table^, 17, Uplink, 40000) = First, 'table: the owner of an outside port');
  Check(EarliestExpiry(Table^) = 30 * Second, 'table: the earliest expiry');
  Check(CountTaggedConnections(Table^, 2) = 1, 'table: counted by tag');
  Check(ExpireConnections(Table^, 30 * Second) = 1, 'table: one expires');
  Check(FindInsideConnection(Table^, 17, InsideHost, 5000, RemoteHost, 53) = NoConnection,
    'table: the expired one is gone');
  Check(FindOutsideConnection(Table^, 6, RemoteHost, 80, Uplink, 40001) = SecondFlow, 'table: the other stays');
  Check(RemoveTaggedConnections(Table^, 2) = 1, 'table: removed by tag');
  Check(Table^.Count = 0, 'table: empty');
  Added := 0;
  for Index := 0 to MaximumTrackedConnections - 1 do
    if AddConnection(Table^, 17, InsideHost, Word(1000 + Index), RemoteHost, 53, Uplink, Word(33000 + Index), 1, 0,
       QWord(100 + Index) * Second) <> NoConnection then
      Inc(Added);
  Check(Added = MaximumTrackedConnections, 'table: filled');
  First := AddConnection(Table^, 17, OtherInsideHost, 7, RemoteHost, 53, Uplink, 7, 1, 0, 5000 * Second);
  Check((First <> NoConnection) and (Table^.Count = MaximumTrackedConnections),
    'table: full, the one closest to expiring gives way');
  Check(FindInsideConnection(Table^, 17, InsideHost, 1000, RemoteHost, 53) = NoConnection,
    'table: and it was the first');
  Check(FindInsideConnection(Table^, 17, OtherInsideHost, 7, RemoteHost, 53) = First, 'table: the new one is found');
  Check(ExpireConnections(Table^, High(QWord) - 1) = MaximumTrackedConnections, 'table: everything expires');
  { Ports. }
  InitializeConnectionTable(Table^, 777);
  Counter := 0;
  Port := ChooseOutsidePort(Table^, 17, InsideHost, 40000, Uplink, Counter);
  Check(Port = 40000, 'ports: an inside port in the range is kept');
  AddConnection(Table^, 17, InsideHost, 40000, RemoteHost, 53, Uplink, Port, 1, 0, Second);
  Port := ChooseOutsidePort(Table^, 17, InsideHost, 40000, Uplink, Counter);
  Check(Port = 40000, 'ports: the same inside endpoint keeps its port for another remote');
  Port := ChooseOutsidePort(Table^, 17, OtherInsideHost, 40000, Uplink, Counter);
  Check((Port <> 40000) and (Port >= FirstTranslationPort) and (Port <= LastTranslationPort),
    'ports: another host with the same port gets another one in the range');
  Port := ChooseOutsidePort(Table^, 6, OtherInsideHost, 40000, Uplink, Counter);
  Check(Port = 40000, 'ports: each protocol has its own');
  Port := ChooseOutsidePort(Table^, 17, OtherInsideHost, 1234, Uplink, Counter);
  Check((Port >= FirstTranslationPort) and (Port <= LastTranslationPort), 'ports: a low port is moved into the range');
end;

{ --- Translation --------------------------------------------------------- }

procedure TestUdpTranslation;
var
  Buffer: TBuffer;
  Reply: TBuffer;
  Length: LongWord;
  OutsidePort: Word;
  Flow: Integer;
begin
  InitializeConnectionTable(Table^, 99);
  Counter := 0;
  Length := BuildUdp(Buffer, InsideHost, 5353, RemoteHost, 53, 20);
  Check(TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 0) = TranslationDone,
    'udp: a datagram going out is translated');
  OutsidePort := SourcePortOf(Buffer);
  Check(SourceOf(Buffer) = Uplink, 'udp: its source is the uplink''s address');
  Check((OutsidePort >= FirstTranslationPort) and (OutsidePort <= LastTranslationPort), 'udp: from an outside port');
  Check((DestinationOf(Buffer) = RemoteHost) and (DestinationPortOf(Buffer) = 53), 'udp: to the same remote');
  Check(ChecksumsAreRight(Buffer, Length), 'udp: its checksums are right');
  Flow := FindInsideConnection(Table^, 17, InsideHost, 5353, RemoteHost, 53);
  Check((Flow <> NoConnection) and (Table^.Connections[Flow].ExpiresAt = UdpUnansweredSeconds * Second),
    'udp: unanswered, kept 30 s');
  { The answer. }
  Length := BuildUdp(Reply, RemoteHost, 53, Uplink, OutsidePort, 40);
  Flow := FindIncomingFlow(Table^, @Reply[0], Length);
  Check(Flow <> NoConnection, 'udp: the answer belongs to the flow');
  TranslateIncoming(Table^, Flow, @Reply[0], Length, 10 * Second);
  Check((DestinationOf(Reply) = InsideHost) and (DestinationPortOf(Reply) = 5353),
    'udp: the answer goes to the inside endpoint');
  Check((SourceOf(Reply) = RemoteHost) and (SourcePortOf(Reply) = 53), 'udp: from the remote');
  Check(ChecksumsAreRight(Reply, Length), 'udp: the answer''s checksums are right');
  Check(Table^.Connections[Flow].SeenReply and
    (Table^.Connections[Flow].ExpiresAt = 10 * Second + UdpDnsSeconds * Second), 'udp: answered DNS, kept 30 s more');
  Check((Table^.Connections[Flow].PacketsOut = 1) and (Table^.Connections[Flow].PacketsIn = 1), 'udp: counted');
  { Others are not let in. }
  Length := BuildUdp(Reply, OtherRemote, 53, Uplink, OutsidePort, 4);
  Check(FindIncomingFlow(Table^, @Reply[0], Length) = NoConnection, 'udp: another remote to the port is not let in');
  Length := BuildUdp(Reply, RemoteHost, 54, Uplink, OutsidePort, 4);
  Check(FindIncomingFlow(Table^, @Reply[0], Length) = NoConnection, 'udp: nor the remote from another port');
  Length := BuildUdp(Reply, RemoteHost, 53, Uplink, OutsidePort + 1, 4);
  Check(FindIncomingFlow(Table^, @Reply[0], Length) = NoConnection, 'udp: nor to another outside port');
  { The same host to another remote keeps its outside port. }
  Length := BuildUdp(Buffer, InsideHost, 5353, OtherRemote, 123, 4);
  TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 20 * Second);
  Check(SourcePortOf(Buffer) = OutsidePort, 'udp: endpoint-independent mapping');
  { Expiry. }
  Check(ExpireConnections(Table^, 41 * Second) = 1, 'udp: the answered flow expired, the newer one not yet');
  Length := BuildUdp(Reply, RemoteHost, 53, Uplink, OutsidePort, 4);
  Check(FindIncomingFlow(Table^, @Reply[0], Length) = NoConnection, 'udp: an expired flow lets nothing in');
  ExpireConnections(Table^, 51 * Second);
  Check(Table^.Count = 0, 'udp: all expired');
  { A new uplink address: the old translation goes. }
  Length := BuildUdp(Buffer, InsideHost, 6000, RemoteHost, 9, 4);
  TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 0);
  Length := BuildUdp(Buffer, InsideHost, 6000, RemoteHost, 9, 4);
  TranslateOutgoing(Table^, Counter, @Buffer[0], Length, NewUplink, 1, Second);
  Check((SourceOf(Buffer) = NewUplink) and (Table^.Count = 1) and ChecksumsAreRight(Buffer, Length),
    'udp: a changed uplink address makes a new translation');
  { A datagram without a checksum stays without. }
  Length := BuildUdp(Buffer, InsideHost, 6001, RemoteHost, 9, 4);
  WriteBigEndian16(@Buffer[26], 0);
  TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 0);
  Check(ReadBigEndian16(@Buffer[26]) = 0, 'udp: no checksum stays none');
end;

procedure TestTcpTranslation;
var
  Buffer: TBuffer;
  Length: LongWord;
  OutsidePort: Word;
  Flow: Integer;
begin
  InitializeConnectionTable(Table^, 4242);
  Counter := 0;
  Length := BuildTcp(Buffer, InsideHost, 1025, RemoteHost, 80, TcpFlagAck);
  Check(TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 0) = TranslationRefused,
    'tcp: a segment of no connection is refused');
  Length := BuildTcp(Buffer, InsideHost, 1025, RemoteHost, 80, TcpFlagSyn);
  Check(TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 0) = TranslationDone,
    'tcp: a SYN begins a connection');
  OutsidePort := SourcePortOf(Buffer);
  Check((SourceOf(Buffer) = Uplink) and ChecksumsAreRight(Buffer, Length), 'tcp: the SYN translated, checksums right');
  Length := BuildTcp(Buffer, RemoteHost, 80, Uplink, OutsidePort, TcpFlagSyn or TcpFlagAck);
  Flow := FindIncomingFlow(Table^, @Buffer[0], Length);
  Check(Flow <> NoConnection, 'tcp: the SYN-ACK belongs to it');
  TranslateIncoming(Table^, Flow, @Buffer[0], Length, Second);
  Check((DestinationOf(Buffer) = InsideHost) and (DestinationPortOf(Buffer) = 1025) and
    ChecksumsAreRight(Buffer, Length), 'tcp: the SYN-ACK goes to the host, checksums right');
  Length := BuildTcp(Buffer, InsideHost, 1025, RemoteHost, 80, TcpFlagAck);
  TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, Second);
  Check(Table^.Connections[Flow].Tcp.State = TcpTrackingEstablished, 'tcp: established after the handshake');
  Check(Table^.Connections[Flow].ExpiresAt = Second + TcpEstablishedSeconds * Second,
    'tcp: established, kept 7440 s');
  Length := BuildTcp(Buffer, RemoteHost, 80, Uplink, OutsidePort, TcpFlagReset);
  Flow := FindIncomingFlow(Table^, @Buffer[0], Length);
  TranslateIncoming(Table^, Flow, @Buffer[0], Length, 2 * Second);
  Check(Table^.Connections[Flow].Tcp.State = TcpTrackingClosed, 'tcp: a reset closes it');
  Check(ExpireConnections(Table^, 12 * Second) = 1, 'tcp: and it expires 10 s later');
  Length := BuildTcp(Buffer, RemoteHost, 80, Uplink, OutsidePort, TcpFlagSyn);
  Check(FindIncomingFlow(Table^, @Buffer[0], Length) = NoConnection, 'tcp: a SYN from outside finds no way in');
end;

procedure TestEchoTranslation;
var
  Buffer: TBuffer;
  Length: LongWord;
  OutsideIdentifier: Word;
  Flow: Integer;
begin
  InitializeConnectionTable(Table^, 5);
  Counter := 0;
  Length := BuildEcho(Buffer, InsideHost, RemoteHost, 8, 77);
  Check(TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 0) = TranslationDone,
    'echo: a request going out is translated');
  OutsideIdentifier := ReadBigEndian16(@Buffer[24]);
  Check((SourceOf(Buffer) = Uplink) and ChecksumsAreRight(Buffer, Length) and
    (OutsideIdentifier >= FirstTranslationPort), 'echo: from the uplink with an outside identifier, checksums right');
  Length := BuildEcho(Buffer, RemoteHost, Uplink, 0, OutsideIdentifier);
  Flow := FindIncomingFlow(Table^, @Buffer[0], Length);
  Check(Flow <> NoConnection, 'echo: the reply belongs to it');
  TranslateIncoming(Table^, Flow, @Buffer[0], Length, Second);
  Check((DestinationOf(Buffer) = InsideHost) and (ReadBigEndian16(@Buffer[24]) = 77) and
    ChecksumsAreRight(Buffer, Length), 'echo: the reply goes to the host with its identifier, checksums right');
  Length := BuildEcho(Buffer, RemoteHost, Uplink, 8, OutsideIdentifier);
  Check(FindIncomingFlow(Table^, @Buffer[0], Length) = NoConnection, 'echo: a request from outside is not let in');
  Length := BuildEcho(Buffer, InsideHost, RemoteHost, 0, 77);
  Check(TranslateOutgoing(Table^, Counter, @Buffer[0], Length, Uplink, 1, 0) = TranslationRefused,
    'echo: a reply going out answers nothing that came through');
  Check(ExpireConnections(Table^, Second + IcmpEchoSeconds * Second) = 1, 'echo: kept 60 s');
end;

procedure TestErrorTranslation;
var
  Original: TBuffer;
  Error: TBuffer;
  Length: LongWord;
  OriginalLength: LongWord;
  OutsidePort: Word;
  Flow: Integer;
  Quoted: PByte;
begin
  InitializeConnectionTable(Table^, 31337);
  Counter := 0;
  { Out through the translator, then a port unreachable about it. }
  OriginalLength := BuildUdp(Original, InsideHost, 5000, RemoteHost, 33434, 12);
  TranslateOutgoing(Table^, Counter, @Original[0], OriginalLength, Uplink, 1, 0);
  OutsidePort := SourcePortOf(Original);
  Length := BuildIcmpError(Error, RemoteHost, Uplink, 3, 3, Original, OriginalLength);
  Flow := FindIncomingFlow(Table^, @Error[0], Length);
  Check(Flow <> NoConnection, 'icmp error: a port unreachable about a translated datagram is found');
  TranslateIncoming(Table^, Flow, @Error[0], Length, Second);
  Quoted := @Error[28];
  Check(DestinationOf(Error) = InsideHost, 'icmp error: it goes to the inside host');
  Check((ReadBigEndian32(Quoted + 12) = InsideHost) and (ReadBigEndian16(Quoted + 20) = 5000),
    'icmp error: the quoted datagram''s source is the inside endpoint again');
  Check(HeaderChecksumIsRight(Quoted), 'icmp error: the quoted header''s checksum is right');
  Check(FinishChecksum(AddToChecksum(PseudoHeaderSum(InsideHost, RemoteHost, 17, OriginalLength - 20),
    Quoted + 20, OriginalLength - 20)) = 0, 'icmp error: the quoted UDP checksum is right');
  Check(ChecksumsAreRight(Error, Length), 'icmp error: the outer checksums are right');
  { Only 8 bytes quoted (RFC 792), from a router on the way. }
  OriginalLength := BuildUdp(Original, InsideHost, 5000, RemoteHost, 33434, 12);
  TranslateOutgoing(Table^, Counter, @Original[0], OriginalLength, Uplink, 1, 0);
  Length := BuildIcmpError(Error, Router, Uplink, 11, 0, Original, 28);
  Flow := FindIncomingFlow(Table^, @Error[0], Length);
  Check(Flow <> NoConnection, 'icmp error: a time exceeded quoting 8 bytes is found');
  TranslateIncoming(Table^, Flow, @Error[0], Length, Second);
  Check((DestinationOf(Error) = InsideHost) and (ReadBigEndian16(@Error[48]) = 5000) and
    ChecksumsAreRight(Error, Length) and HeaderChecksumIsRight(@Error[28]),
    'icmp error: translated, checksums right');
  { About a flow that does not exist. }
  OriginalLength := BuildUdp(Original, Uplink, 41000, RemoteHost, 53, 4);
  Length := BuildIcmpError(Error, RemoteHost, Uplink, 3, 3, Original, OriginalLength);
  Check(FindIncomingFlow(Table^, @Error[0], Length) = NoConnection, 'icmp error: about no flow, it is ours');
  { About an echo request. }
  OriginalLength := BuildEcho(Original, InsideHost, RemoteHost, 8, 99);
  TranslateOutgoing(Table^, Counter, @Original[0], OriginalLength, Uplink, 1, 0);
  Length := BuildIcmpError(Error, Router, Uplink, 11, 0, Original, 28);
  Flow := FindIncomingFlow(Table^, @Error[0], Length);
  Check(Flow <> NoConnection, 'icmp error: a time exceeded about an echo request is found');
  TranslateIncoming(Table^, Flow, @Error[0], Length, Second);
  Check((DestinationOf(Error) = InsideHost) and (ReadBigEndian16(@Error[52]) = 99) and
    ChecksumsAreRight(Error, Length), 'icmp error: the quoted identifier is the inside one again');
  { From inside: a port unreachable about a datagram that came in. }
  InitializeConnectionTable(Table^, 8);
  OriginalLength := BuildUdp(Original, InsideHost, 5000, RemoteHost, 7000, 4);
  TranslateOutgoing(Table^, Counter, @Original[0], OriginalLength, Uplink, 1, 0);
  OutsidePort := SourcePortOf(Original);
  OriginalLength := BuildUdp(Original, RemoteHost, 7000, Uplink, OutsidePort, 4);
  Flow := FindIncomingFlow(Table^, @Original[0], OriginalLength);
  TranslateIncoming(Table^, Flow, @Original[0], OriginalLength, Second);
  Length := BuildIcmpError(Error, InsideHost, RemoteHost, 3, 3, Original, OriginalLength);
  Check(TranslateOutgoing(Table^, Counter, @Error[0], Length, Uplink, 1, Second) = TranslationDone,
    'icmp error from inside: translated');
  Quoted := @Error[28];
  Check((SourceOf(Error) = Uplink) and (ReadBigEndian32(Quoted + 16) = Uplink) and
    (ReadBigEndian16(Quoted + 22) = OutsidePort), 'icmp error from inside: it and its quote show the outside endpoint');
  Check(ChecksumsAreRight(Error, Length) and HeaderChecksumIsRight(Quoted), 'icmp error from inside: checksums right');
  OriginalLength := BuildUdp(Original, RemoteHost, 1, InsideHost, 2, 4);
  Length := BuildIcmpError(Error, InsideHost, RemoteHost, 3, 3, Original, OriginalLength);
  Check(TranslateOutgoing(Table^, Counter, @Error[0], Length, Uplink, 1, Second) = TranslationRefused,
    'icmp error from inside: about no flow, refused');
end;

{ --- Fragments ----------------------------------------------------------- }

procedure TestFragments;
var
  Datagram: array[0..3999] of Byte;
  Whole: array[0..3999] of Byte;
  Fragment: array[0..1599] of Byte;
  Plan: TIpv4FragmentPlan;
  Index: LongWord;
  Length: LongWord;
  FragmentLength: LongWord;
  Offset: LongWord;
  HeaderLength: LongWord;
  AllRight: Boolean;
  Position: Integer;
begin
  { A 3000-byte datagram with 8 bytes of options: a copied one (security,
    type 130) and one that is not (record route, type 7). }
  Length := 3000;
  FillChar(Datagram, SizeOf(Datagram), 0);
  Datagram[0] := $47;
  WriteBigEndian16(@Datagram[2], Length);
  WriteBigEndian16(@Datagram[4], $BEEF);
  Datagram[8] := 64;
  Datagram[9] := 17;
  WriteBigEndian32(@Datagram[12], InsideHost);
  WriteBigEndian32(@Datagram[16], RemoteHost);
  Datagram[20] := 130;
  Datagram[21] := 4;
  Datagram[22] := $AA;
  Datagram[23] := $BB;
  Datagram[24] := 7;
  Datagram[25] := 3;
  Datagram[26] := 4;
  Datagram[27] := 0;
  for Position := 28 to Length - 1 do
    Datagram[Position] := Byte(Position * 13);
  WriteBigEndian16(@Datagram[10], InternetChecksum(@Datagram[0], 28));
  Check(PlanIpv4Fragments(@Datagram[0], Length, 1500, Plan), 'fragments: planned');
  Check(Plan.FragmentCount = 3, 'fragments: three for 1500 bytes');
  Check(Plan.LaterHeaderBytes = 24, 'fragments: later ones carry the copied option only');
  AllRight := True;
  FillChar(Whole, SizeOf(Whole), 0);
  for Index := 0 to Plan.FragmentCount - 1 do
  begin
    FragmentLength := BuildIpv4Fragment(@Datagram[0], Plan, Index, @Fragment[0]);
    HeaderLength := LongWord(Fragment[0] and $0F) * 4;
    Offset := LongWord(ReadBigEndian16(@Fragment[6]) and $1FFF) * 8;
    if (FragmentLength > 1500) or not HeaderChecksumIsRight(@Fragment[0]) or
       (ReadBigEndian16(@Fragment[2]) <> FragmentLength) or (ReadBigEndian16(@Fragment[4]) <> $BEEF) then
      AllRight := False;
    if (Index + 1 < Plan.FragmentCount) <> ((ReadBigEndian16(@Fragment[6]) and $2000) <> 0) then
      AllRight := False;
    if (Index > 0) and ((Fragment[20] <> 130) or (Fragment[22] <> $AA)) then
      AllRight := False;
    if (Index + 1 < Plan.FragmentCount) and (((FragmentLength - HeaderLength) mod 8) <> 0) then
      AllRight := False;
    Move(Fragment[HeaderLength], Whole[28 + Offset], FragmentLength - HeaderLength);
  end;
  Check(AllRight, 'fragments: within the MTU, checksums, lengths, flags, multiples of eight');
  Check(CompareByte(Whole[28], Datagram[28], Length - 28) = 0, 'fragments: put together they are the payload');
  { A fragment cut again keeps its offset and "more fragments". }
  WriteBigEndian16(@Datagram[6], $2000 or 100);
  PlanIpv4Fragments(@Datagram[0], 1000, 576, Plan);
  FragmentLength := BuildIpv4Fragment(@Datagram[0], Plan, 1, @Fragment[0]);
  Check(((ReadBigEndian16(@Fragment[6]) and $1FFF) = 100 + (Plan.FirstPieceBytes div 8)) and
    ((ReadBigEndian16(@Fragment[6]) and $2000) <> 0), 'fragments: a fragment cut again counts from its offset');
  FragmentLength := BuildIpv4Fragment(@Datagram[0], Plan, Plan.FragmentCount - 1, @Fragment[0]);
  Check((ReadBigEndian16(@Fragment[6]) and $2000) <> 0, 'fragments: its last piece still has more after it');
  Check(not PlanIpv4Fragments(@Datagram[0], 1000, 30, Plan), 'fragments: an MTU too small is refused');
end;

{ --- Forwarding rules ---------------------------------------------------- }

procedure TestForwardingRules;
const
  Global: array[0..15] of Byte = ($20, $01, $0D, $B8, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1);
  OtherGlobal: array[0..15] of Byte = ($20, $01, $0D, $B8, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2);
  LinkLocal: array[0..15] of Byte = ($FE, $80, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5);
  Multicast: array[0..15] of Byte = ($FF, $0E, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1);
  Unspecified: array[0..15] of Byte = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0);
begin
  Check(Ipv4DatagramMayBeForwarded(InsideHost, RemoteHost), 'rules: an ordinary datagram is forwarded');
  Check(not Ipv4DatagramMayBeForwarded(InsideHost, Address(169, 254, 1, 1)), 'rules: not to 169.254.0.0/16');
  Check(not Ipv4DatagramMayBeForwarded(Address(169, 254, 9, 9), RemoteHost), 'rules: nor from it');
  Check(not Ipv4DatagramMayBeForwarded(InsideHost, Address(127, 0, 0, 1)), 'rules: not to loopback');
  Check(not Ipv4DatagramMayBeForwarded(InsideHost, Address(224, 0, 0, 251)), 'rules: not to multicast');
  Check(not Ipv4DatagramMayBeForwarded(InsideHost, $FFFFFFFF), 'rules: not to the limited broadcast');
  Check(not Ipv4DatagramMayBeForwarded(0, RemoteHost), 'rules: not from 0.0.0.0');
  Check(Ipv6ForwardingVerdict(Global, OtherGlobal) = Ipv6ForwardAllowed, 'rules: IPv6 global to global');
  Check(Ipv6ForwardingVerdict(Global, LinkLocal) = Ipv6ForwardDropped, 'rules: IPv6 never to link-local');
  Check(Ipv6ForwardingVerdict(LinkLocal, Global) = Ipv6ForwardBeyondScope,
    'rules: IPv6 from link-local: beyond scope');
  Check(Ipv6ForwardingVerdict(Global, Multicast) = Ipv6ForwardDropped, 'rules: IPv6 multicast is not routed');
  Check(Ipv6ForwardingVerdict(Unspecified, Global) = Ipv6ForwardDropped, 'rules: IPv6 not from ::');
end;

begin
  New(Table);
  TestChecksumAdjustment;
  TestTcpTracking;
  TestConnectionTable;
  TestUdpTranslation;
  TestTcpTranslation;
  TestEchoTranslation;
  TestErrorTranslation;
  TestFragments;
  TestForwardingRules;
  Dispose(Table);
  FinishChecks('connection sharing');
end.
