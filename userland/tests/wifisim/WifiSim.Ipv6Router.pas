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
  The IPv6 side of a simulated access point's router (RFC 4861, 4862):

    - its addresses: the link-local fe80::ff:fe00:99NN (EUI-64 of the
      router's MAC 02:00:00:00:99:NN), 2001:db8:0:N::1 on the link's
      prefix 2001:db8:0:N::/64, and 2001:db8:ffff::1, a host "beyond"
      it that is reached through the default route;
    - a router solicitation is answered with an advertisement to all
      nodes: router lifetime 1800 s, its link-layer address, the prefix
      on the link and for SLAAC (L and A), no DHCPv6 (M and O clear);
    - a neighbour solicitation for one of its addresses is answered
      with a solicited advertisement (router, override, its link-layer
      address);
    - ICMPv6 echo to any of its addresses is answered;
    - TCP to port 7 of any of its addresses is an echo service: the
      handshake, each segment's data sent back, a FIN answered with a
      FIN (one connection at a time).

  Like a router whose neighbour entry for the station is gone, it
  learns where a station's address is only from a neighbour
  advertisement that answers its own multicast solicitation to the
  address's solicited-node group (33:33:ff and the address's last 24
  bits): an answer waits until then. It does not take the station's
  link-layer address from the station's own solicitations or
  datagrams, so the solicited-node groups must pass the station's
  multicast filter (the AX210 that pinged nothing over IPv6 had only
  its link-local address's group in its filter).
}
unit WifiSim.Ipv6Router;

{$mode objfpc}
{$H+}

interface

type
  TMac6 = array[0..5] of Byte;
  TIpv6Bytes = array[0..15] of Byte;
  TFrame = array of Byte;
  TFrameList = array of TFrame;

  TIpv6Neighbor = record
    Address: TIpv6Bytes;
    Mac: TMac6;
  end;

  { An answer waiting for the neighbour advertisement of Address. }
  TWaitingFrame = record
    Address: TIpv6Bytes;
    Frame: TFrame;
  end;

  TTcpEcho = record
    Open: Boolean;
    Peer: TIpv6Bytes;
    Local: TIpv6Bytes;
    PeerPort: Word;
    SendNext: LongWord;
    ReceiveNext: LongWord;
  end;

  TIpv6Router = record
    Mac: TMac6;
    Subnet: Byte;
    Neighbors: array of TIpv6Neighbor;
    Waiting: array of TWaitingFrame;
    Tcp: TTcpEcho;
    { What it did, for the log. }
    Events: array of string;
  end;

procedure StartIpv6Router(var Router: TIpv6Router; const Mac: TMac6; Subnet: Byte);
{ An Ethernet frame (EtherType 86DD) from a station: the frames to send
  back go to Output, what happened to Router.Events. }
procedure AnswerIpv6(var Router: TIpv6Router; Frame: PByte; Length: Integer; var Output: TFrameList);

implementation

uses
  SysUtils;

const
  EthernetHeaderBytes = 14;
  Ipv6HeaderBytes = 40;
  NextHeaderTcp = 6;
  NextHeaderIcmpv6 = 58;
  IcmpEchoRequest = 128;
  IcmpEchoReply = 129;
  IcmpRouterSolicitation = 133;
  IcmpRouterAdvertisement = 134;
  IcmpNeighborSolicitation = 135;
  IcmpNeighborAdvertisement = 136;
  TcpFin = $01;
  TcpSyn = $02;
  TcpReset = $04;
  TcpPush = $08;
  TcpAck = $10;
  EchoPort = 7;
  InitialSequence = 1000;
  MaximumWaiting = 16;

  AllNodes: TIpv6Bytes = ($FF, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1);
  RemoteHost: TIpv6Bytes = ($20, 1, $D, $B8, $FF, $FF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1);

function Equal(const First, Second: TIpv6Bytes): Boolean;
begin
  Result := CompareByte(First[0], Second[0], 16) = 0;
end;

function AddressAt(Data: PByte): TIpv6Bytes;
begin
  Move(Data^, Result[0], 16);
end;

function AddressText(const Address: TIpv6Bytes): string;
var
  Index: Integer;
begin
  Result := '';
  for Index := 0 to 7 do
  begin
    if Index > 0 then
      Result := Result + ':';
    Result := Result + LowerCase(IntToHex((Address[Index * 2] shl 8) or Address[Index * 2 + 1], 1));
  end;
end;

procedure Note(var Router: TIpv6Router; const Text: string);
begin
  SetLength(Router.Events, System.Length(Router.Events) + 1);
  Router.Events[High(Router.Events)] := Text;
end;

function LinkLocal(const Router: TIpv6Router): TIpv6Bytes;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result[0] := $FE;
  Result[1] := $80;
  Result[8] := Router.Mac[0] xor 2;
  Result[9] := Router.Mac[1];
  Result[10] := Router.Mac[2];
  Result[11] := $FF;
  Result[12] := $FE;
  Result[13] := Router.Mac[3];
  Result[14] := Router.Mac[4];
  Result[15] := Router.Mac[5];
end;

{ 2001:db8:0:N::/64 and its ::1. }
function Prefix(const Router: TIpv6Router): TIpv6Bytes;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result[0] := $20;
  Result[1] := $01;
  Result[2] := $0D;
  Result[3] := $B8;
  Result[7] := Router.Subnet;
end;

function Global(const Router: TIpv6Router): TIpv6Bytes;
begin
  Result := Prefix(Router);
  Result[15] := 1;
end;

function IsOurs(const Router: TIpv6Router; const Address: TIpv6Bytes): Boolean;
begin
  Result := Equal(Address, LinkLocal(Router)) or Equal(Address, Global(Router)) or Equal(Address, RemoteHost);
end;

{ The address an answer to Destination goes from: of its scope. }
function SourceFor(const Router: TIpv6Router; const Destination: TIpv6Bytes): TIpv6Bytes;
begin
  if (Destination[0] = $FE) and ((Destination[1] and $C0) = $80) then
    Result := LinkLocal(Router)
  else
    Result := Global(Router);
end;

function SolicitedNode(const Address: TIpv6Bytes): TIpv6Bytes;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result[0] := $FF;
  Result[1] := 2;
  Result[11] := 1;
  Result[12] := $FF;
  Result[13] := Address[13];
  Result[14] := Address[14];
  Result[15] := Address[15];
end;

function MulticastMac(const Group: TIpv6Bytes): TMac6;
begin
  Result[0] := $33;
  Result[1] := $33;
  Result[2] := Group[12];
  Result[3] := Group[13];
  Result[4] := Group[14];
  Result[5] := Group[15];
end;

procedure PutWord(Data: PByte; Value: Word);
begin
  Data[0] := Value shr 8;
  Data[1] := Value and $FF;
end;

procedure PutLong(Data: PByte; Value: LongWord);
begin
  PutWord(Data, Value shr 16);
  PutWord(Data + 2, Value and $FFFF);
end;

function ReadWord(Data: PByte): Word;
begin
  Result := (Data[0] shl 8) or Data[1];
end;

function ReadLong(Data: PByte): LongWord;
begin
  Result := (LongWord(ReadWord(Data)) shl 16) or ReadWord(Data + 2);
end;

{ The Internet checksum of an upper-layer message with IPv6's
  pseudo-header (RFC 8200 8.1). }
function UpperChecksum(const Source, Destination: TIpv6Bytes; NextHeader: Byte; Data: PByte; Length: Integer): Word;
var
  Sum: QWord;
  Index: Integer;
begin
  Sum := 0;
  for Index := 0 to 7 do
    Inc(Sum, (Source[Index * 2] shl 8) or Source[Index * 2 + 1]);
  for Index := 0 to 7 do
    Inc(Sum, (Destination[Index * 2] shl 8) or Destination[Index * 2 + 1]);
  Inc(Sum, LongWord(Length));
  Inc(Sum, NextHeader);
  Index := 0;
  while Index + 1 < Length do
  begin
    Inc(Sum, (Data[Index] shl 8) or Data[Index + 1]);
    Inc(Index, 2);
  end;
  if Index < Length then
    Inc(Sum, Data[Index] shl 8);
  while (Sum shr 16) <> 0 do
    Sum := (Sum and $FFFF) + (Sum shr 16);
  Result := not Word(Sum);
end;

{ An Ethernet frame with an IPv6 datagram around Payload (its checksum
  filled at ChecksumOffset). }
function BuildDatagram(const Router: TIpv6Router; const DestinationMac: TMac6; const Source, Destination: TIpv6Bytes;
  NextHeader, HopLimit: Byte; const Payload: array of Byte; ChecksumOffset: Integer): TFrame;
var
  Ip, Upper: PByte;
  Sum: Word;
begin
  Result := nil;
  SetLength(Result, EthernetHeaderBytes + Ipv6HeaderBytes + System.Length(Payload));
  Move(DestinationMac[0], Result[0], 6);
  Move(Router.Mac[0], Result[6], 6);
  Result[12] := $86;
  Result[13] := $DD;
  Ip := @Result[EthernetHeaderBytes];
  FillChar(Ip^, Ipv6HeaderBytes, 0);
  Ip[0] := $60;
  PutWord(Ip + 4, System.Length(Payload));
  Ip[6] := NextHeader;
  Ip[7] := HopLimit;
  Move(Source[0], Ip[8], 16);
  Move(Destination[0], Ip[24], 16);
  Upper := Ip + Ipv6HeaderBytes;
  if System.Length(Payload) > 0 then
    Move(Payload[0], Upper^, System.Length(Payload));
  PutWord(Upper + ChecksumOffset, 0);
  Sum := UpperChecksum(Source, Destination, NextHeader, Upper, System.Length(Payload));
  PutWord(Upper + ChecksumOffset, Sum);
end;

procedure Emit(var Output: TFrameList; const Frame: TFrame);
begin
  SetLength(Output, System.Length(Output) + 1);
  Output[High(Output)] := Frame;
end;

function FindNeighbor(const Router: TIpv6Router; const Address: TIpv6Bytes; out Mac: TMac6): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Router.Neighbors) do
    if Equal(Router.Neighbors[Index].Address, Address) then
    begin
      Mac := Router.Neighbors[Index].Mac;
      Exit(True);
    end;
  FillChar(Mac, SizeOf(Mac), 0);
  Result := False;
end;

{ A multicast solicitation for Target, to its solicited-node group. }
procedure Solicit(var Router: TIpv6Router; const Target: TIpv6Bytes; var Output: TFrameList);
var
  Message: array[0..31] of Byte;
  Group: TIpv6Bytes;
begin
  FillChar(Message, SizeOf(Message), 0);
  Message[0] := IcmpNeighborSolicitation;
  Move(Target[0], Message[8], 16);
  Message[24] := 1;
  Message[25] := 1;
  Move(Router.Mac[0], Message[26], 6);
  Group := SolicitedNode(Target);
  Emit(Output, BuildDatagram(Router, MulticastMac(Group), SourceFor(Router, Target), Group, NextHeaderIcmpv6, 255,
    Message, 2));
  Note(Router, Format('neighbour solicitation for %s to %s', [AddressText(Target), AddressText(Group)]));
end;

{ Sends an answer to Destination: at once if its link-layer address is
  known, else after the advertisement for it. Frame's Ethernet
  destination is filled in then. }
procedure SendTo(var Router: TIpv6Router; const Destination: TIpv6Bytes; Frame: TFrame; var Output: TFrameList);
var
  Mac: TMac6;
  Index: Integer;
  AlreadyAsked: Boolean;
begin
  if FindNeighbor(Router, Destination, Mac) then
  begin
    Move(Mac[0], Frame[0], 6);
    Emit(Output, Frame);
    Exit;
  end;
  AlreadyAsked := False;
  for Index := 0 to High(Router.Waiting) do
    if Equal(Router.Waiting[Index].Address, Destination) then
      AlreadyAsked := True;
  if System.Length(Router.Waiting) >= MaximumWaiting then
    Delete(Router.Waiting, 0, 1);
  SetLength(Router.Waiting, System.Length(Router.Waiting) + 1);
  Router.Waiting[High(Router.Waiting)].Address := Destination;
  Router.Waiting[High(Router.Waiting)].Frame := Frame;
  if not AlreadyAsked then
    Solicit(Router, Destination, Output);
end;

procedure Learn(var Router: TIpv6Router; const Address: TIpv6Bytes; const Mac: TMac6; var Output: TFrameList);
var
  Index: Integer;
  Known: TMac6;
  Frame: TFrame;
begin
  if not FindNeighbor(Router, Address, Known) then
  begin
    SetLength(Router.Neighbors, System.Length(Router.Neighbors) + 1);
    Router.Neighbors[High(Router.Neighbors)].Address := Address;
  end;
  for Index := 0 to High(Router.Neighbors) do
    if Equal(Router.Neighbors[Index].Address, Address) then
      Router.Neighbors[Index].Mac := Mac;
  Index := 0;
  while Index <= High(Router.Waiting) do
    if Equal(Router.Waiting[Index].Address, Address) then
    begin
      Frame := Router.Waiting[Index].Frame;
      Move(Mac[0], Frame[0], 6);
      Emit(Output, Frame);
      Delete(Router.Waiting, Index, 1);
    end
    else
      Inc(Index);
end;

{ The link-layer address option of Type in an ND message's options. }
function FindLinkOption(Options: PByte; Length: Integer; OptionType: Byte; out Mac: TMac6): Boolean;
var
  Position, OptionLength: Integer;
begin
  Position := 0;
  while Position + 8 <= Length do
  begin
    OptionLength := Options[Position + 1] * 8;
    if OptionLength = 0 then
      Break;
    if (Options[Position] = OptionType) and (OptionLength >= 8) then
    begin
      Move(Options[Position + 2], Mac[0], 6);
      Exit(True);
    end;
    Inc(Position, OptionLength);
  end;
  FillChar(Mac, SizeOf(Mac), 0);
  Result := False;
end;

procedure Advertise(var Router: TIpv6Router; var Output: TFrameList);
const
  RouterLifetime = 1800;
  ValidLifetime = 86400;
  PreferredLifetime = 14400;
var
  Message: array[0..55] of Byte;
  Network: TIpv6Bytes;
begin
  FillChar(Message, SizeOf(Message), 0);
  Message[0] := IcmpRouterAdvertisement;
  Message[4] := 64;
  Message[5] := 0;
  PutWord(@Message[6], RouterLifetime);
  { Source link-layer address. }
  Message[16] := 1;
  Message[17] := 1;
  Move(Router.Mac[0], Message[18], 6);
  { Prefix information: on the link and for autoconfiguration. }
  Message[24] := 3;
  Message[25] := 4;
  Message[26] := 64;
  Message[27] := $C0;
  PutLong(@Message[28], ValidLifetime);
  PutLong(@Message[32], PreferredLifetime);
  Network := Prefix(Router);
  Move(Network[0], Message[40], 16);
  Emit(Output, BuildDatagram(Router, MulticastMac(AllNodes), LinkLocal(Router), AllNodes, NextHeaderIcmpv6, 255,
    Message, 2));
  Note(Router, Format('router advertisement of %s/64 sent', [AddressText(Network)]));
end;

procedure AnswerSolicitation(var Router: TIpv6Router; const Source: TIpv6Bytes; const SourceMac: TMac6;
  Message: PByte; Length: Integer; var Output: TFrameList);
var
  Target: TIpv6Bytes;
  Answer: array[0..31] of Byte;
  Destination: TIpv6Bytes;
  DestinationMac: TMac6;
  Unspecified: TIpv6Bytes;
begin
  if Length < 24 then
    Exit;
  Target := AddressAt(Message + 8);
  if not IsOurs(Router, Target) or Equal(Target, RemoteHost) then
    Exit;
  FillChar(Unspecified, SizeOf(Unspecified), 0);
  FillChar(Answer, SizeOf(Answer), 0);
  Answer[0] := IcmpNeighborAdvertisement;
  Answer[4] := $E0;
  Move(Target[0], Answer[8], 16);
  Answer[24] := 2;
  Answer[25] := 1;
  Move(Router.Mac[0], Answer[26], 6);
  if Equal(Source, Unspecified) then
  begin
    { Duplicate address detection of our address: to all nodes. }
    Answer[4] := $A0;
    Destination := AllNodes;
    DestinationMac := MulticastMac(AllNodes);
  end
  else
  begin
    { Answered to the asker's link-layer address (the frame's source):
      it is not kept as the asker's neighbour entry. }
    Destination := Source;
    DestinationMac := SourceMac;
  end;
  Emit(Output, BuildDatagram(Router, DestinationMac, Target, Destination, NextHeaderIcmpv6, 255, Answer, 2));
  Note(Router, Format('neighbour advertisement of %s to %s', [AddressText(Target), AddressText(Destination)]));
end;

procedure TakeAdvertisement(var Router: TIpv6Router; Message: PByte; Length: Integer; var Output: TFrameList);
var
  Target: TIpv6Bytes;
  Mac: TMac6;
begin
  if Length < 24 then
    Exit;
  Target := AddressAt(Message + 8);
  if not FindLinkOption(Message + 24, Length - 24, 2, Mac) then
    Exit;
  Note(Router, Format('neighbour advertisement from %s', [AddressText(Target)]));
  Learn(Router, Target, Mac, Output);
end;

procedure AnswerEcho(var Router: TIpv6Router; const Source, Destination: TIpv6Bytes; Message: PByte; Length: Integer;
  var Output: TFrameList);
var
  Reply: array of Byte;
  None: TMac6;
begin
  Reply := nil;
  SetLength(Reply, Length);
  Move(Message^, Reply[0], Length);
  Reply[0] := IcmpEchoReply;
  FillChar(None, SizeOf(None), 0);
  Note(Router, Format('IPv6 ping to %s answered', [AddressText(Destination)]));
  SendTo(Router, Source, BuildDatagram(Router, None, Destination, Source, NextHeaderIcmpv6, 64, Reply, 2), Output);
end;

{ A segment from the echo service. }
procedure SendSegment(var Router: TIpv6Router; Flags: Byte; Data: PByte; Length: Integer; var Output: TFrameList);
var
  Segment: array of Byte;
  None: TMac6;
begin
  Segment := nil;
  SetLength(Segment, 20 + Length);
  FillChar(Segment[0], 20, 0);
  PutWord(@Segment[0], EchoPort);
  PutWord(@Segment[2], Router.Tcp.PeerPort);
  PutLong(@Segment[4], Router.Tcp.SendNext);
  PutLong(@Segment[8], Router.Tcp.ReceiveNext);
  Segment[12] := 5 shl 4;
  Segment[13] := Flags;
  PutWord(@Segment[14], 65535);
  if Length > 0 then
    Move(Data^, Segment[20], Length);
  FillChar(None, SizeOf(None), 0);
  SendTo(Router, Router.Tcp.Peer, BuildDatagram(Router, None, Router.Tcp.Local, Router.Tcp.Peer, NextHeaderTcp, 64,
    Segment, 16), Output);
end;

procedure AnswerTcp(var Router: TIpv6Router; const Source, Destination: TIpv6Bytes; Segment: PByte; Length: Integer;
  var Output: TFrameList);
var
  HeaderLength, DataLength: Integer;
  Flags: Byte;
  Sequence: LongWord;
  Reply: Byte;
begin
  if Length < 20 then
    Exit;
  HeaderLength := (Segment[12] shr 4) * 4;
  if (HeaderLength < 20) or (HeaderLength > Length) or (ReadWord(Segment + 2) <> EchoPort) then
    Exit;
  Flags := Segment[13];
  Sequence := ReadLong(Segment + 4);
  DataLength := Length - HeaderLength;
  if (Flags and TcpReset) <> 0 then
  begin
    Router.Tcp.Open := False;
    Exit;
  end;
  if (Flags and TcpSyn) <> 0 then
  begin
    Router.Tcp.Open := True;
    Router.Tcp.Peer := Source;
    Router.Tcp.Local := Destination;
    Router.Tcp.PeerPort := ReadWord(Segment);
    Router.Tcp.SendNext := InitialSequence;
    {$push}{$Q-}{$R-} { sequence numbers wrap }
    Router.Tcp.ReceiveNext := Sequence + 1;
    {$pop}
    SendSegment(Router, TcpSyn or TcpAck, nil, 0, Output);
    Inc(Router.Tcp.SendNext);
    Note(Router, Format('TCP connection to [%s]:7 from port %d', [AddressText(Destination), Router.Tcp.PeerPort]));
    Exit;
  end;
  if not Router.Tcp.Open or not Equal(Source, Router.Tcp.Peer) or (ReadWord(Segment) <> Router.Tcp.PeerPort) then
    Exit;
  if (DataLength = 0) and ((Flags and TcpFin) = 0) then
    Exit;
  if Sequence <> Router.Tcp.ReceiveNext then
  begin
    { Out of step (a retransmission): acknowledge what was taken. }
    SendSegment(Router, TcpAck, nil, 0, Output);
    Exit;
  end;
  {$push}{$Q-}{$R-} { sequence numbers wrap }
  Router.Tcp.ReceiveNext := Router.Tcp.ReceiveNext + LongWord(DataLength);
  Reply := TcpAck;
  if DataLength > 0 then
    Reply := Reply or TcpPush;
  if (Flags and TcpFin) <> 0 then
  begin
    Router.Tcp.ReceiveNext := Router.Tcp.ReceiveNext + 1;
    Reply := Reply or TcpFin;
  end;
  SendSegment(Router, Reply, Segment + HeaderLength, DataLength, Output);
  Router.Tcp.SendNext := Router.Tcp.SendNext + LongWord(DataLength);
  if (Reply and TcpFin) <> 0 then
    Router.Tcp.SendNext := Router.Tcp.SendNext + 1;
  {$pop}
  if DataLength > 0 then
    Note(Router, Format('TCP echoed %d bytes', [DataLength]));
  if (Reply and TcpFin) <> 0 then
  begin
    Router.Tcp.Open := False;
    Note(Router, 'TCP connection closed');
  end;
end;

procedure StartIpv6Router(var Router: TIpv6Router; const Mac: TMac6; Subnet: Byte);
begin
  Router := Default(TIpv6Router);
  Router.Mac := Mac;
  Router.Subnet := Subnet;
end;

procedure AnswerIpv6(var Router: TIpv6Router; Frame: PByte; Length: Integer; var Output: TFrameList);
var
  Ip, Upper: PByte;
  PayloadLength: Integer;
  Source, Destination: TIpv6Bytes;
  SourceMac: TMac6;
  ForUs: Boolean;
begin
  if Length < EthernetHeaderBytes + Ipv6HeaderBytes then
    Exit;
  Ip := Frame + EthernetHeaderBytes;
  if (Ip[0] shr 4) <> 6 then
    Exit;
  PayloadLength := ReadWord(Ip + 4);
  if EthernetHeaderBytes + Ipv6HeaderBytes + PayloadLength > Length then
    Exit;
  Source := AddressAt(Ip + 8);
  Destination := AddressAt(Ip + 24);
  Move(Frame[6], SourceMac[0], 6);
  Upper := Ip + Ipv6HeaderBytes;
  ForUs := IsOurs(Router, Destination);
  if Ip[6] = NextHeaderIcmpv6 then
  begin
    if (PayloadLength < 4) or (UpperChecksum(Source, Destination, NextHeaderIcmpv6, Upper, PayloadLength) <> 0) then
    begin
      Note(Router, Format('ICMPv6 from %s with a bad checksum dropped', [AddressText(Source)]));
      Exit;
    end;
    case Upper[0] of
      IcmpRouterSolicitation:
        Advertise(Router, Output);
      IcmpNeighborSolicitation:
        if Ip[7] = 255 then
          AnswerSolicitation(Router, Source, SourceMac, Upper, PayloadLength, Output);
      IcmpNeighborAdvertisement:
        if Ip[7] = 255 then
          TakeAdvertisement(Router, Upper, PayloadLength, Output);
      IcmpEchoRequest:
        if ForUs then
          AnswerEcho(Router, Source, Destination, Upper, PayloadLength, Output);
    end;
  end
  else if (Ip[6] = NextHeaderTcp) and ForUs then
  begin
    if UpperChecksum(Source, Destination, NextHeaderTcp, Upper, PayloadLength) <> 0 then
    begin
      Note(Router, Format('TCP from %s with a bad checksum dropped', [AddressText(Source)]));
      Exit;
    end;
    AnswerTcp(Router, Source, Destination, Upper, PayloadLength, Output);
  end;
end;

end.
