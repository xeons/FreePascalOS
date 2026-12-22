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
  The little network behind a simulated access point: the router at
  192.168.N.1 (N from the SSID's number), answering ARP for it, ICMP
  echo to it, and DHCP (discover/offer, request/ack) handing out
  192.168.N.100. Every access point of one SSID is the same router
  (one MAC address), so a station that roams keeps its address. Its
  IPv6 side is WifiSim.Ipv6Router (2001:db8:0:N::/64).
}
unit WifiSim.Network;

{$mode objfpc}
{$H+}

interface

uses
  WifiSim.Ipv6Router;

type
  TBytes6 = array[0..5] of Byte;

  TRouter = record
    Subnet: Byte;
    Address: TBytes6;
    Leases: Integer;
    Pings: Integer;
    Ipv6: TIpv6Router;
  end;

{ Answers an Ethernet frame from a station; Reply gets the Ethernet frame
  to send back (ReplyLength 0: none). }
procedure AnswerEthernet(var Router: TRouter; Frame: PByte; Length: Integer; Reply: PByte; out ReplyLength: Integer);

implementation

function Checksum(Data: PByte; Length: Integer; Start: LongWord = 0): Word;
var
  Sum: LongWord;
  Index: Integer;
begin
  Sum := Start;
  Index := 0;
  while Index + 1 < Length do
  begin
    Inc(Sum, (LongWord(Data[Index]) shl 8) or Data[Index + 1]);
    Inc(Index, 2);
  end;
  if Index < Length then
    Inc(Sum, LongWord(Data[Index]) shl 8);
  while (Sum shr 16) <> 0 do
    Sum := (Sum and $FFFF) + (Sum shr 16);
  Result := not Word(Sum);
end;

procedure PutWord(Bytes: PByte; Value: Word);
begin
  Bytes[0] := Value shr 8;
  Bytes[1] := Value and $FF;
end;

procedure RouterIp(const Router: TRouter; Output: PByte; Host: Byte);
begin
  Output[0] := 192;
  Output[1] := 168;
  Output[2] := Router.Subnet;
  Output[3] := Host;
end;

function IsRouterIp(const Router: TRouter; Address: PByte): Boolean;
begin
  Result := (Address[0] = 192) and (Address[1] = 168) and (Address[2] = Router.Subnet) and (Address[3] = 1);
end;

procedure AnswerArp(var Router: TRouter; Frame: PByte; Length: Integer; Reply: PByte; out ReplyLength: Integer);
begin
  ReplyLength := 0;
  if (Length < 42) or (Frame[20] <> 0) or (Frame[21] <> 1) or not IsRouterIp(Router, Frame + 38) then
    Exit;
  Move(Frame[6], Reply[0], 6);
  Move(Router.Address[0], Reply[6], 6);
  Reply[12] := $08;
  Reply[13] := $06;
  Move(Frame[14], Reply[14], 6);
  Reply[20] := 0;
  Reply[21] := 2;
  Move(Router.Address[0], Reply[22], 6);
  RouterIp(Router, Reply + 28, 1);
  Move(Frame[22], Reply[32], 10);
  ReplyLength := 42;
end;

procedure FinishIp(Reply: PByte; PayloadLength: Integer; Protocol: Byte);
begin
  Reply[14] := $45;
  Reply[15] := 0;
  PutWord(Reply + 16, 20 + PayloadLength);
  PutWord(Reply + 18, 0);
  PutWord(Reply + 20, 0);
  Reply[22] := 64;
  Reply[23] := Protocol;
  PutWord(Reply + 24, 0);
  PutWord(Reply + 24, Checksum(Reply + 14, 20));
end;

procedure AnswerPing(var Router: TRouter; Frame: PByte; Length: Integer; Reply: PByte; out ReplyLength: Integer);
var
  IpLength: Integer;
begin
  ReplyLength := 0;
  IpLength := (Frame[16] shl 8) or Frame[17];
  if (Frame[34] <> 8) or (14 + IpLength > Length) or not IsRouterIp(Router, Frame + 30) then
    Exit;
  Move(Frame[6], Reply[0], 6);
  Move(Router.Address[0], Reply[6], 6);
  Reply[12] := $08;
  Reply[13] := $00;
  Move(Frame[34], Reply[34], IpLength - 20);
  Reply[34] := 0;
  PutWord(Reply + 36, 0);
  PutWord(Reply + 36, Checksum(Reply + 34, IpLength - 20));
  RouterIp(Router, Reply + 26, 1);
  Move(Frame[26], Reply[30], 4);
  FinishIp(Reply, IpLength - 20, 1);
  ReplyLength := 14 + IpLength;
  Inc(Router.Pings);
end;

procedure AnswerDhcp(var Router: TRouter; Frame: PByte; Length: Integer; Reply: PByte; out ReplyLength: Integer);
var
  Bootp, Out_: PByte;
  Position, MessageType, Option: Integer;
  Options: Integer;
begin
  ReplyLength := 0;
  if Length < 42 + 240 then
    Exit;
  Bootp := Frame + 42;
  if (Bootp[0] <> 1) or (Bootp[236] <> 99) or (Bootp[237] <> 130) or (Bootp[238] <> 83) or (Bootp[239] <> 99) then
    Exit;
  MessageType := 0;
  Position := 240;
  while 42 + Position + 1 < Length do
  begin
    Option := Bootp[Position];
    if Option = 255 then
      Break;
    if Option = 0 then
    begin
      Inc(Position);
      Continue;
    end;
    if (Option = 53) and (Bootp[Position + 1] >= 1) then
      MessageType := Bootp[Position + 2];
    Inc(Position, 2 + Bootp[Position + 1]);
  end;
  if (MessageType <> 1) and (MessageType <> 3) then
    Exit;
  FillChar(Reply^, 42 + 300, 0);
  FillChar(Reply[0], 6, $FF);
  Move(Router.Address[0], Reply[6], 6);
  Reply[12] := $08;
  Reply[13] := $00;
  Out_ := Reply + 42;
  Out_[0] := 2;
  Out_[1] := 1;
  Out_[2] := 6;
  Move(Bootp[4], Out_[4], 4);
  RouterIp(Router, Out_ + 16, 100);
  RouterIp(Router, Out_ + 20, 1);
  Move(Bootp[28], Out_[28], 16);
  Out_[236] := 99;
  Out_[237] := 130;
  Out_[238] := 83;
  Out_[239] := 99;
  Options := 240;
  Out_[Options] := 53;
  Out_[Options + 1] := 1;
  if MessageType = 1 then
    Out_[Options + 2] := 2
  else
    Out_[Options + 2] := 5;
  Inc(Options, 3);
  Out_[Options] := 54;
  Out_[Options + 1] := 4;
  RouterIp(Router, Out_ + Options + 2, 1);
  Inc(Options, 6);
  Out_[Options] := 51;
  Out_[Options + 1] := 4;
  Out_[Options + 2] := 0;
  Out_[Options + 3] := 0;
  Out_[Options + 4] := $0E;
  Out_[Options + 5] := $10;
  Inc(Options, 6);
  Out_[Options] := 1;
  Out_[Options + 1] := 4;
  Out_[Options + 2] := 255;
  Out_[Options + 3] := 255;
  Out_[Options + 4] := 255;
  Out_[Options + 5] := 0;
  Inc(Options, 6);
  Out_[Options] := 3;
  Out_[Options + 1] := 4;
  RouterIp(Router, Out_ + Options + 2, 1);
  Inc(Options, 6);
  Out_[Options] := 255;
  Inc(Options);
  { UDP 67 -> 68, no checksum; IP to the broadcast. }
  PutWord(Reply + 34, 67);
  PutWord(Reply + 36, 68);
  PutWord(Reply + 38, 8 + Options);
  PutWord(Reply + 40, 0);
  RouterIp(Router, Reply + 26, 1);
  FillChar(Reply[30], 4, $FF);
  FinishIp(Reply, 8 + Options, 17);
  ReplyLength := 42 + Options;
  if MessageType = 3 then
    Inc(Router.Leases);
end;

procedure AnswerEthernet(var Router: TRouter; Frame: PByte; Length: Integer; Reply: PByte; out ReplyLength: Integer);
var
  EtherType: Word;
begin
  ReplyLength := 0;
  if Length < 14 then
    Exit;
  EtherType := (Frame[12] shl 8) or Frame[13];
  if EtherType = $0806 then
    AnswerArp(Router, Frame, Length, Reply, ReplyLength)
  else if (EtherType = $0800) and (Length >= 34) then
    case Frame[23] of
      1: AnswerPing(Router, Frame, Length, Reply, ReplyLength);
      17:
        if (Length >= 42) and (Frame[36] = 0) and (Frame[37] = 67) then
          AnswerDhcp(Router, Frame, Length, Reply, ReplyLength);
    end;
end;

end.
