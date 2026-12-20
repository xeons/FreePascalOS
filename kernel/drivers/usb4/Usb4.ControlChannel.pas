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
  Configuration reads and writes as control packets through a host
  interface's control rings (USB4 specification 6.4): the kernel's
  Usb4.Access.

  One request is outstanding at a time (only the connection manager's
  thread uses a channel). A request waits 100 ms for its answer and is
  sent again up to three times, with the retry's number as its
  sequence number (so an answer that comes late is not taken for the
  next request's). An error notification answers the request too: from
  the router asked or one on the way ("adapter not connected" when the
  router went away).

  Everything else that arrives while waiting is a router speaking on its
  own: hot plug events are acknowledged at once (or the router sends
  them again) and queued; notifications that need it are acknowledged
  and queued; the connection manager takes them with TakeChannelEvent.
}
unit Usb4.ControlChannel;

{$mode objfpc}
{$pointermath on}

interface

uses
  Usb4.Routes,
  Usb4.ControlPackets,
  Usb4.Access,
  Drivers.Usb4HostInterface;

const
  ChannelEventCapacity = 32;
  ChannelTimeoutMs = 100;
  ChannelTries = 4;

type
  TUsb4ControlChannel = record
    Host: PUsb4HostInterface;
    Events: array[0..ChannelEventCapacity - 1] of TUsb4Packet;
    EventHead: Integer;
    EventCount: Integer;
    EventsLost: Integer;
    LastErrorEvent: Byte;
    LastErrorRoute: TUsb4Route;
    Requests: QWord;
    Retries: QWord;
    Failures: QWord;
    { The adapter field of the last read response (whose upstream
      adapter answered). }
    LastResponseAdapter: Byte;
  end;
  PUsb4ControlChannel = ^TUsb4ControlChannel;

procedure InitializeControlChannel(out Channel: TUsb4ControlChannel; Host: PUsb4HostInterface);
function ChannelAccess(Channel: PUsb4ControlChannel): TUsb4Access;
{ Receives for up to TimeoutMs (or until an event came); True if an
  event is queued. }
function WaitForChannelEvent(var Channel: TUsb4ControlChannel; TimeoutMs: LongWord): Boolean;
function TakeChannelEvent(var Channel: TUsb4ControlChannel; out Packet: TUsb4Packet): Boolean;

implementation

uses
  Runtime.Memory,
  Kernel.Scheduler,
  Kernel.Clock,
  Debug.Output;

procedure InitializeControlChannel(out Channel: TUsb4ControlChannel; Host: PUsb4HostInterface);
begin
  ZeroMemory(@Channel, SizeOf(Channel));
  Channel.Host := Host;
end;

procedure QueueEvent(var Channel: TUsb4ControlChannel; constref Packet: TUsb4Packet);
begin
  if Channel.EventCount >= ChannelEventCapacity then
  begin
    Inc(Channel.EventsLost);
    Exit;
  end;
  Channel.Events[(Channel.EventHead + Channel.EventCount) mod ChannelEventCapacity] := Packet;
  Inc(Channel.EventCount);
end;

function TakeChannelEvent(var Channel: TUsb4ControlChannel; out Packet: TUsb4Packet): Boolean;
begin
  Result := Channel.EventCount > 0;
  if not Result then
  begin
    ZeroMemory(@Packet, SizeOf(Packet));
    Exit;
  end;
  Packet := Channel.Events[Channel.EventHead];
  Channel.EventHead := (Channel.EventHead + 1) mod ChannelEventCapacity;
  Dec(Channel.EventCount);
end;

function SendPacket(var Channel: TUsb4ControlChannel; constref Packet: TUsb4Packet): Boolean;
var
  Frame: array[0..Usb4MaximumFrameBytes - 1] of Byte;
  Size: Integer;
begin
  Size := EncodeFrame(Packet, @Frame[0], SizeOf(Frame));
  Result := (Size > 0) and SendUsb4Frame(Channel.Host, Packet.Kind, @Frame[0], Size);
end;

{ Notifications a router waits to have acknowledged (USB4 6.4.2.5). }
function NeedsAck(Event: Byte): Boolean;
begin
  Result := Event in [Usb4EventDpBandwidth, Usb4EventRouterOperationComplete, Usb4EventPortOperationComplete,
    Usb4EventPcieWake, Usb4EventDpConnectionChange, Usb4EventDptxDiscovery, Usb4EventLinkRecovery,
    Usb4EventAsymmetricLink];
end;

{ A packet nobody asked for. }
procedure HandleUnasked(var Channel: TUsb4ControlChannel; constref Packet: TUsb4Packet);
var
  Plug: TUsb4HotPlugEvent;
  Notification: TUsb4Notification;
  Ack: TUsb4Packet;
begin
  case Packet.Kind of
    Usb4PacketHotPlug:
      if ReadHotPlugEvent(Packet, Plug) then
      begin
        MakeHotPlugAck(Ack, Plug.Route, Plug.Adapter, Plug.Unplugged);
        SendPacket(Channel, Ack);
        QueueEvent(Channel, Packet);
      end;
    Usb4PacketNotification:
      if ReadNotification(Packet, Notification) then
      begin
        if NeedsAck(Notification.Event) then
        begin
          MakeNotificationAck(Ack, Notification.Route);
          SendPacket(Channel, Ack);
        end;
        QueueEvent(Channel, Packet);
      end;
  else
    { Inter-domain packets: no other hosts are served. }
  end;
end;

{ One frame in, decoded; False when nothing (good) came in TimeoutMs. }
function ReceivePacket(var Channel: TUsb4ControlChannel; out Packet: TUsb4Packet; TimeoutMs: LongWord): Boolean;
var
  Frame: array[0..Usb4FrameBufferBytes - 1] of Byte;
  Pdf: Byte;
  Bytes: Integer;
begin
  Result := False;
  ZeroMemory(@Packet, SizeOf(Packet));
  if not ReceiveUsb4Frame(Channel.Host, Pdf, @Frame[0], SizeOf(Frame), Bytes, TimeoutMs) then
    Exit;
  Result := DecodeFrame(Pdf, @Frame[0], Bytes, Packet) = Usb4Decoded;
  if not Result then
    Inc(Channel.Host^.FramesDamaged);
end;

function ErrorResult(Event: Byte): TUsb4Result;
begin
  case Event of
    Usb4EventAdapterNotConnected: Result := Usb4NotConnected;
    Usb4EventLockError: Result := Usb4NotConnected;
  else
    Result := Usb4RouterError;
  end;
end;

{ Sends Request and waits for its answer, retrying. }
function Exchange(var Channel: TUsb4ControlChannel; var Request: TUsb4Packet; out Response: TUsb4Packet): TUsb4Result;
var
  Try_: Integer;
  Start: QWord;
  Elapsed: QWord;
  Received: TUsb4Packet;
  Address: TUsb4ConfigAddress;
  Notification: TUsb4Notification;
begin
  ZeroMemory(@Response, SizeOf(Response));
  Inc(Channel.Requests);
  for Try_ := 0 to ChannelTries - 1 do
  begin
    if Try_ > 0 then
      Inc(Channel.Retries);
    { The sequence number is the try's. }
    if Request.DwordCount >= 3 then
    begin
      Address := DecodeAddress(Request.Dwords[2]);
      Request.Dwords[2] := EncodeAddress(Address.Offset, Address.Length, Address.Adapter, Address.Space, Try_ and 3);
    end;
    if not SendPacket(Channel, Request) then
    begin
      Inc(Channel.Failures);
      Exit(Usb4TransportFailed);
    end;
    Start := UptimeMilliseconds;
    repeat
      Elapsed := UptimeMilliseconds - Start;
      if Elapsed >= ChannelTimeoutMs then
        Break;
      if not ReceivePacket(Channel, Received, ChannelTimeoutMs - Elapsed) then
        Continue;
      if ResponseMatches(Request, Received) then
      begin
        if (Received.Kind = Usb4PacketNotification) and ReadNotification(Received, Notification) then
        begin
          Channel.LastErrorEvent := Notification.Event;
          Channel.LastErrorRoute := Notification.Route;
          Exit(ErrorResult(Notification.Event));
        end;
        Response := Received;
        Exit(Usb4Success);
      end;
      HandleUnasked(Channel, Received);
    until False;
  end;
  Inc(Channel.Failures);
  Result := Usb4TimedOut;
end;

function ChannelRead(Context: Pointer; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word; Count: Integer;
  Data: PLongWord): TUsb4Result;
var
  Channel: PUsb4ControlChannel;
  Request: TUsb4Packet;
  Response: TUsb4Packet;
  Index: Integer;
begin
  Channel := PUsb4ControlChannel(Context);
  if (Count < 1) or (Count > Usb4MaximumTransferDwords) then
    Exit(Usb4BadData);
  MakeReadRequest(Request, Route, Adapter, Space, Offset, Count, 0);
  Result := Exchange(Channel^, Request, Response);
  if Result <> Usb4Success then
    Exit;
  Channel^.LastResponseAdapter := DecodeAddress(Response.Dwords[2]).Adapter;
  for Index := 0 to Count - 1 do
    Data[Index] := Response.Dwords[3 + Index];
end;

function ChannelWrite(Context: Pointer; Route: TUsb4Route; Adapter, Space: Byte; Offset: Word; Count: Integer;
  Data: PLongWord): TUsb4Result;
var
  Request: TUsb4Packet;
  Response: TUsb4Packet;
begin
  if (Count < 1) or (Count > Usb4MaximumTransferDwords) then
    Exit(Usb4BadData);
  MakeWriteRequest(Request, Route, Adapter, Space, Offset, Count, 0, Data);
  Result := Exchange(PUsb4ControlChannel(Context)^, Request, Response);
end;

procedure ChannelDelay(Context: Pointer; Milliseconds: LongWord);
begin
  SleepMilliseconds(Milliseconds);
end;

function ChannelClock(Context: Pointer): QWord;
begin
  Result := UptimeMilliseconds;
end;

function ChannelUpstreamAdapter(Context: Pointer; Route: TUsb4Route; out Adapter: Byte): TUsb4Result;
var
  Value: LongWord;
begin
  Adapter := 0;
  Result := ChannelRead(Context, Route, 0, Usb4SpaceRouter, 0, 1, @Value);
  if Result = Usb4Success then
    Adapter := PUsb4ControlChannel(Context)^.LastResponseAdapter;
end;

function ChannelAccess(Channel: PUsb4ControlChannel): TUsb4Access;
begin
  Result.Context := Channel;
  Result.Read := @ChannelRead;
  Result.Write := @ChannelWrite;
  Result.Delay := @ChannelDelay;
  Result.Clock := @ChannelClock;
  Result.UpstreamAdapter := @ChannelUpstreamAdapter;
end;

function WaitForChannelEvent(var Channel: TUsb4ControlChannel; TimeoutMs: LongWord): Boolean;
var
  Start: QWord;
  Elapsed: QWord;
  Received: TUsb4Packet;
begin
  Start := UptimeMilliseconds;
  while Channel.EventCount = 0 do
  begin
    Elapsed := UptimeMilliseconds - Start;
    if Elapsed >= TimeoutMs then
      Break;
    if ReceivePacket(Channel, Received, TimeoutMs - Elapsed) then
      HandleUnasked(Channel, Received);
  end;
  Result := Channel.EventCount > 0;
end;

end.
