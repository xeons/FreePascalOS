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
  USB4 control packets (USB4 specification 6.4): how the connection
  manager reads and writes the configuration spaces of routers, and how
  routers tell it of hot plugs and errors.

  A control packet is a list of DWORDs sent big-endian, followed by its
  CRC-32C (over those bytes, also big-endian). Which packet it is comes
  from the frame's protocol defined field (PDF), which the host
  interface puts in the descriptor (its SOF and EOF fields), not from
  the bytes. Every packet starts with the route string of the router it
  goes to or comes from: DWORD 0 holds bits 53:32 of the route (bit 31
  is set in packets a router sends), DWORD 1 bits 31:0.

    Read request (PDF 1)    route, address
    Read response (PDF 1)   route, address, the DWORDs read
    Write request (PDF 2)   route, address, the DWORDs to write
    Write response (PDF 2)  route, address
    Notification (PDF 3)    route, event code (bits 7:0), adapter
                            (13:8), PG (31:30): errors, hot plug
                            acknowledgments, other notifications
    Notification ack (PDF 4) route
    Hot plug event (PDF 5)  route, adapter (5:0), unplug (bit 31)

  The address DWORD: DWORD offset (12:0), DWORD count (18:13), adapter
  (24:19), configuration space (26:25: 0 path, 1 adapter, 2 router, 3
  counters), sequence number (28:27). A response carries the request's
  sequence number; the adapter field of a response is the upstream
  adapter of the router that answered.

  The connection manager answers a hot plug event with a notification
  packet (PDF 3) of event code 7, the adapter and PG 2 (plug) or 3
  (unplug); any other notification a router sends (link errors, DP
  bandwidth, router operation completion...) with a notification ack.

  Plain Pascal, host tested (make usb4-test).
}
unit Usb4.ControlPackets;

{$mode objfpc}
{$pointermath on}

interface

uses
  Usb4.Routes;

const
  { The protocol defined field of a frame. }
  Usb4PacketRead = 1;
  Usb4PacketWrite = 2;
  Usb4PacketNotification = 3;
  Usb4PacketNotificationAck = 4;
  Usb4PacketHotPlug = 5;
  Usb4PacketInterDomainRequest = 6;
  Usb4PacketInterDomainResponse = 7;
  Usb4PacketReset = 9;

  { Configuration spaces. }
  Usb4SpacePath = 0;
  Usb4SpaceAdapter = 1;
  Usb4SpaceRouter = 2;
  Usb4SpaceCounters = 3;

  { Notification event codes. }
  Usb4EventAdapterNotConnected = $00;
  Usb4EventLinkError = $01;
  Usb4EventAddressError = $02;
  Usb4EventAdapterError = $04;
  Usb4EventHotPlugAck = $07;
  Usb4EventEnumerationError = $08;
  Usb4EventHecError = $0C;
  Usb4EventFlowControlError = $0D;
  Usb4EventLockError = $0F;
  Usb4EventDpBandwidth = $20;
  Usb4EventRouterOperationComplete = $21;
  Usb4EventPortOperationComplete = $22;
  Usb4EventPcieWake = $23;
  Usb4EventDpConnectionChange = $24;
  Usb4EventDptxDiscovery = $25;
  Usb4EventLinkRecovery = $26;
  Usb4EventAsymmetricLink = $27;

  Usb4NotificationPlugAck = 2;
  Usb4NotificationUnplugAck = 3;

  { The most DWORDs one read or write moves. }
  Usb4MaximumTransferDwords = 60;
  { Header, address, data. }
  Usb4MaximumPacketDwords = 2 + 1 + Usb4MaximumTransferDwords;
  { Bytes of the largest frame: the DWORDs and the CRC. }
  Usb4MaximumFrameBytes = Usb4MaximumPacketDwords * 4 + 4;
  { DWORD 0's bit set in packets from a router. }
  Usb4RouteFromRouterBit = LongWord($80000000);

type
  TUsb4Packet = record
    Kind: Byte;
    DwordCount: Integer;
    Dwords: array[0..Usb4MaximumPacketDwords - 1] of LongWord;
  end;

  TUsb4ConfigAddress = record
    Offset: Word;
    Length: Byte;
    Adapter: Byte;
    Space: Byte;
    Sequence: Byte;
  end;

  TUsb4Notification = record
    Route: TUsb4Route;
    Event: Byte;
    Adapter: Byte;
    PlugGroup: Byte;
  end;

  TUsb4HotPlugEvent = record
    Route: TUsb4Route;
    Adapter: Byte;
    Unplugged: Boolean;
  end;

  TUsb4DecodeResult = (Usb4Decoded, Usb4FrameTooShort, Usb4FrameNotDwords, Usb4FrameTooLong,
    Usb4ChecksumWrong);

{ --- Making packets --- }

procedure MakeReadRequest(out Packet: TUsb4Packet; Route: TUsb4Route; Adapter, Space: Byte;
  Offset: Word; Length, Sequence: Byte);
{ Data: Length DWORDs, host order. }
procedure MakeWriteRequest(out Packet: TUsb4Packet; Route: TUsb4Route; Adapter, Space: Byte;
  Offset: Word; Length, Sequence: Byte; Data: PLongWord);
procedure MakeNotificationAck(out Packet: TUsb4Packet; Route: TUsb4Route);
procedure MakeHotPlugAck(out Packet: TUsb4Packet; Route: TUsb4Route; Adapter: Byte; Unplugged: Boolean);

function EncodeAddress(Offset: Word; Length, Adapter, Space, Sequence: Byte): LongWord;
function DecodeAddress(Value: LongWord): TUsb4ConfigAddress;

{ --- Frames on the wire --- }

{ The packet's bytes as sent (big-endian DWORDs, then the CRC) into
  Buffer. Returns the frame's size, or 0 if Capacity is too small. }
function EncodeFrame(constref Packet: TUsb4Packet; Buffer: PByte; Capacity: Integer): Integer;
{ A received frame of FrameBytes (CRC included) with protocol defined
  field Kind, back into DWORDs. }
function DecodeFrame(Kind: Byte; Buffer: PByte; FrameBytes: Integer; out Packet: TUsb4Packet): TUsb4DecodeResult;

{ --- Reading packets --- }

function PacketRoute(constref Packet: TUsb4Packet): TUsb4Route;
function PacketIsFromRouter(constref Packet: TUsb4Packet): Boolean;
function ReadNotification(constref Packet: TUsb4Packet; out Notification: TUsb4Notification): Boolean;
function ReadHotPlugEvent(constref Packet: TUsb4Packet; out Event: TUsb4HotPlugEvent): Boolean;
{ Whether Response answers Request: a read or write response of the same
  kind, route, address and sequence with the expected number of DWORDs,
  or an error notification (from any router on the way). }
function ResponseMatches(constref Request, Response: TUsb4Packet): Boolean;
{ The DWORDs a response to Request carries. }
function ExpectedResponseDwords(constref Request: TUsb4Packet): Integer;
{ Notifications that are errors in answer to a request (as opposed to
  events a router raises on its own). }
function NotificationIsAsynchronous(Event: Byte): Boolean;
function NotificationEventName(Event: Byte): PChar;

implementation

uses
  Runtime.Memory,
  Usb4.Checksums;

const
  RouteHighMask = $003FFFFF;

procedure SetHeader(var Packet: TUsb4Packet; Route: TUsb4Route);
begin
  Packet.Dwords[0] := LongWord(Route shr 32) and RouteHighMask;
  Packet.Dwords[1] := LongWord(Route and $FFFFFFFF);
end;

function EncodeAddress(Offset: Word; Length, Adapter, Space, Sequence: Byte): LongWord;
begin
  Result := (LongWord(Offset) and $1FFF) or ((LongWord(Length) and $3F) shl 13) or
    ((LongWord(Adapter) and $3F) shl 19) or ((LongWord(Space) and 3) shl 25) or
    ((LongWord(Sequence) and 3) shl 27);
end;

function DecodeAddress(Value: LongWord): TUsb4ConfigAddress;
begin
  Result.Offset := Value and $1FFF;
  Result.Length := (Value shr 13) and $3F;
  Result.Adapter := (Value shr 19) and $3F;
  Result.Space := (Value shr 25) and 3;
  Result.Sequence := (Value shr 27) and 3;
end;

procedure MakeReadRequest(out Packet: TUsb4Packet; Route: TUsb4Route; Adapter, Space: Byte;
  Offset: Word; Length, Sequence: Byte);
begin
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Kind := Usb4PacketRead;
  SetHeader(Packet, Route);
  Packet.Dwords[2] := EncodeAddress(Offset, Length, Adapter, Space, Sequence);
  Packet.DwordCount := 3;
end;

procedure MakeWriteRequest(out Packet: TUsb4Packet; Route: TUsb4Route; Adapter, Space: Byte;
  Offset: Word; Length, Sequence: Byte; Data: PLongWord);
var
  Index: Integer;
begin
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Kind := Usb4PacketWrite;
  SetHeader(Packet, Route);
  if Length > Usb4MaximumTransferDwords then
    Length := Usb4MaximumTransferDwords;
  Packet.Dwords[2] := EncodeAddress(Offset, Length, Adapter, Space, Sequence);
  for Index := 0 to Integer(Length) - 1 do
    Packet.Dwords[3 + Index] := Data[Index];
  Packet.DwordCount := 3 + Length;
end;

procedure MakeNotificationAck(out Packet: TUsb4Packet; Route: TUsb4Route);
begin
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Kind := Usb4PacketNotificationAck;
  SetHeader(Packet, Route);
  Packet.DwordCount := 2;
end;

procedure MakeHotPlugAck(out Packet: TUsb4Packet; Route: TUsb4Route; Adapter: Byte; Unplugged: Boolean);
var
  PlugGroup: LongWord;
begin
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Kind := Usb4PacketNotification;
  SetHeader(Packet, Route);
  if Unplugged then
    PlugGroup := Usb4NotificationUnplugAck
  else
    PlugGroup := Usb4NotificationPlugAck;
  Packet.Dwords[2] := Usb4EventHotPlugAck or ((LongWord(Adapter) and $3F) shl 8) or (PlugGroup shl 30);
  Packet.DwordCount := 3;
end;

procedure PutBigEndian(Target: PByte; Value: LongWord);
begin
  Target[0] := Byte(Value shr 24);
  Target[1] := Byte(Value shr 16);
  Target[2] := Byte(Value shr 8);
  Target[3] := Byte(Value);
end;

function GetBigEndian(Source: PByte): LongWord;
begin
  Result := (LongWord(Source[0]) shl 24) or (LongWord(Source[1]) shl 16) or
    (LongWord(Source[2]) shl 8) or LongWord(Source[3]);
end;

function EncodeFrame(constref Packet: TUsb4Packet; Buffer: PByte; Capacity: Integer): Integer;
var
  Index: Integer;
  Bytes: Integer;
begin
  Result := 0;
  if (Packet.DwordCount < 2) or (Packet.DwordCount > Usb4MaximumPacketDwords) then
    Exit;
  Bytes := Packet.DwordCount * 4;
  if Capacity < Bytes + 4 then
    Exit;
  for Index := 0 to Packet.DwordCount - 1 do
    PutBigEndian(Buffer + Index * 4, Packet.Dwords[Index]);
  PutBigEndian(Buffer + Bytes, Crc32c(Buffer, Bytes));
  Result := Bytes + 4;
end;

function DecodeFrame(Kind: Byte; Buffer: PByte; FrameBytes: Integer; out Packet: TUsb4Packet): TUsb4DecodeResult;
var
  Bytes: Integer;
  Index: Integer;
begin
  ZeroMemory(@Packet, SizeOf(Packet));
  Packet.Kind := Kind;
  { At least a route and the CRC. }
  if FrameBytes < 12 then
    Exit(Usb4FrameTooShort);
  if (FrameBytes and 3) <> 0 then
    Exit(Usb4FrameNotDwords);
  Bytes := FrameBytes - 4;
  if Bytes div 4 > Usb4MaximumPacketDwords then
    Exit(Usb4FrameTooLong);
  if GetBigEndian(Buffer + Bytes) <> Crc32c(Buffer, Bytes) then
    Exit(Usb4ChecksumWrong);
  Packet.DwordCount := Bytes div 4;
  for Index := 0 to Packet.DwordCount - 1 do
    Packet.Dwords[Index] := GetBigEndian(Buffer + Index * 4);
  Result := Usb4Decoded;
end;

function PacketRoute(constref Packet: TUsb4Packet): TUsb4Route;
begin
  Result := (TUsb4Route(Packet.Dwords[0] and RouteHighMask) shl 32) or Packet.Dwords[1];
end;

function PacketIsFromRouter(constref Packet: TUsb4Packet): Boolean;
begin
  Result := (Packet.Dwords[0] and Usb4RouteFromRouterBit) <> 0;
end;

function ReadNotification(constref Packet: TUsb4Packet; out Notification: TUsb4Notification): Boolean;
begin
  ZeroMemory(@Notification, SizeOf(Notification));
  Result := (Packet.Kind = Usb4PacketNotification) and (Packet.DwordCount >= 3);
  if not Result then
    Exit;
  Notification.Route := PacketRoute(Packet);
  Notification.Event := Packet.Dwords[2] and $FF;
  Notification.Adapter := (Packet.Dwords[2] shr 8) and $3F;
  Notification.PlugGroup := Packet.Dwords[2] shr 30;
end;

function ReadHotPlugEvent(constref Packet: TUsb4Packet; out Event: TUsb4HotPlugEvent): Boolean;
begin
  ZeroMemory(@Event, SizeOf(Event));
  Result := (Packet.Kind = Usb4PacketHotPlug) and (Packet.DwordCount >= 3);
  if not Result then
    Exit;
  Event.Route := PacketRoute(Packet);
  Event.Adapter := Packet.Dwords[2] and $3F;
  Event.Unplugged := (Packet.Dwords[2] and $80000000) <> 0;
end;

function ExpectedResponseDwords(constref Request: TUsb4Packet): Integer;
begin
  case Request.Kind of
    Usb4PacketRead: Result := 3 + DecodeAddress(Request.Dwords[2]).Length;
    Usb4PacketWrite: Result := 3;
  else
    Result := 2;
  end;
end;

function ResponseMatches(constref Request, Response: TUsb4Packet): Boolean;
var
  Asked: TUsb4ConfigAddress;
  Answered: TUsb4ConfigAddress;
begin
  Result := False;
  { An error may come from a router above the one asked (the adapter
    leading to it not connected), so it answers whatever request is
    outstanding; only one is at a time. }
  if Response.Kind = Usb4PacketNotification then
    Exit((Response.DwordCount >= 3) and not NotificationIsAsynchronous(Response.Dwords[2] and $FF) and
      ((Response.Dwords[2] and $FF) <> Usb4EventHotPlugAck));
  if PacketRoute(Response) <> PacketRoute(Request) then
    Exit;
  if Response.Kind <> Request.Kind then
    Exit;
  if Response.DwordCount <> ExpectedResponseDwords(Request) then
    Exit;
  if (Request.Kind = Usb4PacketRead) or (Request.Kind = Usb4PacketWrite) then
  begin
    Asked := DecodeAddress(Request.Dwords[2]);
    Answered := DecodeAddress(Response.Dwords[2]);
    if (Asked.Sequence <> Answered.Sequence) or (Asked.Offset <> Answered.Offset) or
       (Asked.Length <> Answered.Length) or (Asked.Space <> Answered.Space) then
      Exit;
  end;
  Result := True;
end;

function NotificationIsAsynchronous(Event: Byte): Boolean;
begin
  case Event of
    Usb4EventLinkError, Usb4EventHecError, Usb4EventFlowControlError, Usb4EventDpBandwidth,
    Usb4EventRouterOperationComplete, Usb4EventPortOperationComplete, Usb4EventPcieWake,
    Usb4EventDpConnectionChange, Usb4EventDptxDiscovery, Usb4EventLinkRecovery,
    Usb4EventAsymmetricLink:
      Result := True;
  else
    Result := False;
  end;
end;

function NotificationEventName(Event: Byte): PChar;
begin
  case Event of
    Usb4EventAdapterNotConnected: Result := 'adapter not connected';
    Usb4EventLinkError: Result := 'link error';
    Usb4EventAddressError: Result := 'invalid configuration space or offset';
    Usb4EventAdapterError: Result := 'no such adapter';
    Usb4EventHotPlugAck: Result := 'hot plug acknowledgment';
    Usb4EventEnumerationError: Result := 'route loop';
    Usb4EventHecError: Result := 'HEC error';
    Usb4EventFlowControlError: Result := 'flow control error';
    Usb4EventLockError: Result := 'downstream adapter locked';
    Usb4EventDpBandwidth: Result := 'DP bandwidth';
    Usb4EventRouterOperationComplete: Result := 'router operation complete';
    Usb4EventPortOperationComplete: Result := 'port operation complete';
    Usb4EventPcieWake: Result := 'PCIe wake';
    Usb4EventDpConnectionChange: Result := 'DP connector change';
    Usb4EventDptxDiscovery: Result := 'DPTX discovery';
    Usb4EventLinkRecovery: Result := 'link recovery';
    Usb4EventAsymmetricLink: Result := 'asymmetric link';
  else
    Result := 'unknown notification';
  end;
end;

end.
