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
  SDP over L2CAP (PSM 1): our server answers other devices'
  questions about our records (Bluetooth.SdpElements has them), and the
  client asks a HID device for its report descriptor (attribute 0206h
  of its HID record), kept with the device for the HID host.

  Under the stack's lock.
}
unit Bluetooth.Sdp;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections;

type
  { The query finished; Found if the device's record had what was
    asked for (the descriptor is then the device's). }
  TSdpQueryDone = procedure(Connection: PConnection; Found: Boolean);
  { A service's RFCOMM server channel and supported features. }
  TSdpChannelDone = procedure(Connection: PConnection; Found: Boolean; Channel: Byte; Features: Word);

procedure StartSdpServer;
{ Asks the device for its HID report descriptor. }
function QueryHidDescriptor(Connection: PConnection; Done: TSdpQueryDone): Boolean;
{ Asks the device for the RFCOMM channel of its record of class Uuid. }
function QueryRfcommService(Connection: PConnection; Uuid: Word; Done: TSdpChannelDone): Boolean;
procedure StopSdpOnConnection(Connection: PConnection);

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Bluetooth.Definitions,
  Bluetooth.Packets,
  Bluetooth.Devices,
  Bluetooth.L2cap,
  Bluetooth.SdpElements,
  Bluetooth.SdpServer,
  Debug.Output;

const
  QueryCapacity = 4096;

type
  PSdpQuery = ^TSdpQuery;
  TSdpQuery = record
    Connection: PConnection;
    Channel: PL2capChannel;
    Done: TSdpQueryDone;
    ChannelDone: TSdpChannelDone;
    Uuid: Word;
    First, Last: Word;
    Transaction: Word;
    Received: LongWord;
    Buffer: array[0..QueryCapacity - 1] of Byte;
  end;

var
  ServerHandlers: TChannelHandlers;
  ClientHandlers: TChannelHandlers;
  Answer: array[0..1023] of Byte;

procedure ServerReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
var
  AnswerLength: LongWord;
  Capacity: LongWord;
begin
  Capacity := SizeOf(Answer);
  if Channel^.RemoteMtu < Capacity then
    Capacity := Channel^.RemoteMtu;
  AnswerLength := AnswerSdpRequest(Data, Length, @Answer[0], Capacity);
  if AnswerLength > 0 then
    SendOnChannel(Channel, @Answer[0], AnswerLength);
end;

function AcceptSdp(Channel: PL2capChannel): Boolean;
begin
  Channel^.Handlers := @ServerHandlers;
  Result := True;
end;

procedure StartSdpServer;
begin
  ServerHandlers.Opened := nil;
  ServerHandlers.Received := @ServerReceived;
  ServerHandlers.Closed := nil;
  RegisterL2capServer(PsmSdp, @AcceptSdp);
end;

{ --- Client ------------------------------------------------------------------- }

procedure SendQueryRequest(Query: PSdpQuery; Continuation: PByte; ContinuationLength: Byte);
var
  Writer: TPacketWriter;
  Request: array[0..63] of Byte;
begin
  Inc(Query^.Transaction);
  StartWriter(Writer, @Request[0], SizeOf(Request));
  BuildSdpSearchAttributeRequest(Writer, Query^.Transaction, Query^.Uuid, Query^.First, Query^.Last, 1000,
    Continuation, ContinuationLength);
  SendOnChannel(Query^.Channel, @Request[0], Writer.Length);
end;

procedure FinishQuery(Query: PSdpQuery; Found: Boolean);
var
  Connection: PConnection;
  Done: TSdpQueryDone;
  ChannelDone: TSdpChannelDone;
  Channel: Byte;
  Features: Word;
begin
  Connection := Query^.Connection;
  Done := Query^.Done;
  ChannelDone := Query^.ChannelDone;
  Channel := 0;
  Features := 0;
  if Found and Assigned(ChannelDone) then
    Found := FindSdpRfcommChannel(@Query^.Buffer[0], Query^.Received, Channel, Features);
  Connection^.SdpQuery := nil;
  if Query^.Channel <> nil then
  begin
    Query^.Channel^.Context := nil;
    CloseL2capChannel(Query^.Channel);
  end;
  FreeKernelMemory(Query);
  if Assigned(Done) then
    Done(Connection, Found);
  if Assigned(ChannelDone) then
    ChannelDone(Connection, Found, Channel, Features);
end;

procedure ClientOpened(Channel: PL2capChannel);
begin
  if Channel^.Context <> nil then
    SendQueryRequest(PSdpQuery(Channel^.Context), nil, 0);
end;

procedure ClientReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
var
  Query: PSdpQuery;
  Transaction: Word;
  Lists, Continuation, Descriptor: PByte;
  ListsLength, DescriptorLength: LongWord;
  ContinuationLength: Byte;
  Device: PKnownDevice;
begin
  Query := PSdpQuery(Channel^.Context);
  if Query = nil then
    Exit;
  if not ParseSdpSearchAttributeResponse(Data, Length, Transaction, Lists, ListsLength, Continuation,
    ContinuationLength) or (Query^.Received + ListsLength > QueryCapacity) then
  begin
    FinishQuery(Query, False);
    Exit;
  end;
  CopyMemory(@Query^.Buffer[Query^.Received], Lists, ListsLength);
  Inc(Query^.Received, ListsLength);
  if ContinuationLength > 0 then
  begin
    SendQueryRequest(Query, Continuation, ContinuationLength);
    Exit;
  end;
  if Assigned(Query^.ChannelDone) then
  begin
    FinishQuery(Query, True);
    Exit;
  end;
  Device := Query^.Connection^.Device;
  if (Device <> nil) and FindSdpHidDescriptor(@Query^.Buffer[0], Query^.Received, Descriptor, DescriptorLength) then
  begin
    if Device^.HidDescriptor <> nil then
      FreeKernelMemory(Device^.HidDescriptor);
    Device^.HidDescriptor := AllocateKernelMemory(DescriptorLength);
    if Device^.HidDescriptor <> nil then
    begin
      CopyMemory(Device^.HidDescriptor, Descriptor, DescriptorLength);
      Device^.HidDescriptorLength := DescriptorLength;
      Device^.Flags := Device^.Flags or BluetoothDeviceIsHid;
    end;
    FinishQuery(Query, Device^.HidDescriptor <> nil);
  end
  else
    FinishQuery(Query, False);
end;

procedure ClientClosed(Channel: PL2capChannel);
var
  Query: PSdpQuery;
begin
  Query := PSdpQuery(Channel^.Context);
  if Query = nil then
    Exit;
  Query^.Channel := nil;
  FinishQuery(Query, False);
end;

function StartQuery(Connection: PConnection; Uuid, First, Last: Word; Done: TSdpQueryDone;
  ChannelDone: TSdpChannelDone): Boolean;
var
  Query: PSdpQuery;
begin
  Result := False;
  if Connection^.SdpQuery <> nil then
    Exit;
  ClientHandlers.Opened := @ClientOpened;
  ClientHandlers.Received := @ClientReceived;
  ClientHandlers.Closed := @ClientClosed;
  Query := PSdpQuery(AllocateZeroedKernelMemory(SizeOf(TSdpQuery)));
  if Query = nil then
    Exit;
  Query^.Connection := Connection;
  Query^.Done := Done;
  Query^.ChannelDone := ChannelDone;
  Query^.Uuid := Uuid;
  Query^.First := First;
  Query^.Last := Last;
  Connection^.SdpQuery := Query;
  Query^.Channel := OpenL2capChannel(Connection, PsmSdp, @ClientHandlers, Query);
  if Query^.Channel = nil then
  begin
    Connection^.SdpQuery := nil;
    FreeKernelMemory(Query);
    Exit;
  end;
  Result := True;
end;

function QueryHidDescriptor(Connection: PConnection; Done: TSdpQueryDone): Boolean;
begin
  Result := StartQuery(Connection, UuidHumanInterface, $0200, $0210, Done, nil);
end;

function QueryRfcommService(Connection: PConnection; Uuid: Word; Done: TSdpChannelDone): Boolean;
begin
  Result := StartQuery(Connection, Uuid, AttributeProtocolDescriptorList, AttributeSupportedFeatures, nil, Done);
end;

procedure StopSdpOnConnection(Connection: PConnection);
var
  Query: PSdpQuery;
begin
  Query := PSdpQuery(Connection^.SdpQuery);
  if Query = nil then
    Exit;
  Query^.Done := nil;
  if Query^.Channel <> nil then
    Query^.Channel^.Context := nil;
  Query^.Channel := nil;
  Connection^.SdpQuery := nil;
  FreeKernelMemory(Query);
end;

end.
