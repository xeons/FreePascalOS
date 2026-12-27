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
  The kernel's port for the driver service, \Ports\drivers
  (DriverServicePortName): how the relays get driver hosts started.

  The kernel is the server. Anyone may connect, but only a process of
  root is kept, and only while no other service connection is open:
  any other connection is closed at once (its client sees the channel
  broken). That is how an ordinary program is kept from the relays'
  control ends: they only ever travel on this channel.

  A relay that needs a host sends DriverServiceStartHost with the
  host's end of a new control channel as the message's handle; the
  service starts /bin/driverhost with it and answers
  DriverServiceHostStarted with the host's process (or the error). A
  relay whose request could not be sent (no service yet) waits, and is
  woken when the service connects.

  One thread serves the port: it waits for connections and for the
  service's messages.
}
unit Relay.Service;

{$mode objfpc}

interface

uses
  Processes.Channels,
  Relay.Types;

procedure StartRelayService;
{ Asks the service for a host for Relay, whose control channel's other
  end is HostEnd (the message takes its own reference). ErrorNotConnected
  if there is no service. }
function RequestHostStart(Relay: PRelay; HostEnd: PChannelEnd): LongInt;
function DriverServiceIsConnected: Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Abi.SystemCalls,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Scheduler,
  Objects.Manager,
  Processes.Handles,
  Processes.Thread,
  Memory.KernelHeap,
  Relay.Registry,
  Relay.SystemPower,
  Relay.Index,
  Relay.Buses,
  Relay.I2cDevices,
  Relay.PciDevices,
  Debug.Output;

type
  PAbiDriverServiceDriver = ^TAbiDriverServiceDriver;

const
  ServiceThreadPriority = 10;

var
  ServicePort: PPort;
  ServiceLock: TMutex;
  ServiceChannel: PChannelEnd;

function DriverServiceIsConnected: Boolean;
begin
  Result := ServiceChannel <> nil;
end;

function RequestHostStart(Relay: PRelay; HostEnd: PChannelEnd): LongInt;
var
  Message: PChannelMessage;
  Body: TAbiDriverServiceMessage;
begin
  FillMemory(@Body, SizeOf(Body), 0);
  Body.Header.Size := SizeOf(Body);
  Body.Header.Kind := DriverServiceStartHost;
  Body.RelayId := Relay^.Id;
  Body.Attempt := Relay^.StartAttempts;
  Body.CheckFlags := Relay^.CheckFlags;
  Body.MemoryLimit := Relay^.MemoryLimit;
  CopyText(@Body.DriverName[0], @Relay^.DriverName[0], DriverNameLength);
  CopyText(@Body.LibraryName[0], @Relay^.LibraryName[0], DriverNameLength);
  AcquireMutex(ServiceLock);
  if ServiceChannel = nil then
    Result := ErrorNotConnected
  else
  begin
    Message := NewMessage(SizeOf(Body), 1);
    if Message = nil then
      Result := ErrorOutOfMemory
    else
    begin
      CopyMemory(@Message^.Data[0], @Body, SizeOf(Body));
      TakeHandleReference(HandleKindChannel, HostEnd);
      Message^.Kinds[0] := HandleKindChannel;
      Message^.Bodies[0] := HostEnd;
      Result := SendMessage(ServiceChannel, Message);
      if Result <> ErrorNone then
      begin
        DropHandleReference(HandleKindChannel, HostEnd);
        FreeMessage(Message);
      end;
    end;
  end;
  ReleaseMutex(ServiceLock);
end;

procedure LoseService;
begin
  AcquireMutex(ServiceLock);
  if ServiceChannel <> nil then
    DereferenceObject(ServiceChannel);
  ServiceChannel := nil;
  ReleaseMutex(ServiceLock);
  WakeAllRelays;
end;

procedure TakeHostReport(const Body: TAbiDriverServiceMessage);
var
  Relay: PRelay;
begin
  Relay := RelayById(Body.RelayId);
  if Relay = nil then
    Exit;
  Relay^.HostReportProcessId := Body.ProcessId;
  Relay^.HostReportStatus := Body.Header.Status;
  Relay^.HostReported := True;
  SignalEvent(Relay^.Work);
end;

{ The service's messages, until none waits. }
{ A package's manifest, as the driver service read it: into the driver
  index; a user-mode only driver's description is registered. }
procedure TakeDriverRegistration(Message: PChannelMessage);
var
  Entry: PAbiDriverServiceDriver;
  Driver: PIndexedDriver;
  Error: LongInt;
begin
  if Message^.Length < SizeOf(TAbiDriverServiceDriver) then
    Exit;
  Entry := AllocateKernelMemory(SizeOf(TAbiDriverServiceDriver));
  if Entry = nil then
    Exit;
  CopyMemory(Entry, @Message^.Data[0], SizeOf(TAbiDriverServiceDriver));
  Driver := AddIndexedDriver(Entry^, Error);
  if (Driver <> nil) and (Driver^.MatchCount > 0) and (Driver^.Matches[0].Bus = DeviceBusI2c) then
    RegisterUserModeI2cDriver(Driver)
  else if (Driver <> nil) and (Driver^.MatchCount > 0) and (Driver^.Matches[0].Bus = DeviceBusPci) then
    RegisterUserModePciDriver(Driver)
  else if Driver <> nil then
  begin
    if Assigned(RelayUsbBus.RegisterUserModeDriver) then
      RelayUsbBus.RegisterUserModeDriver(Driver);
  end
  else
  begin
    Entry^.Name[DriverNameLength - 1] := #0;
    DebugBeginMessage;
    DebugWriteTag('relay');
    DebugWrite('the driver index refused ');
    DebugWrite(@Entry^.Name[0]);
    DebugWrite(' (error ');
    DebugWriteDecimal(QWord(-Error));
    DebugWriteLine(')');
    DebugEndMessage;
  end;
  FreeKernelMemory(Entry);
  WakeAllRelays;
end;

{ 1.5: a PCI driver's grant policy, before its entry. }
procedure TakePciPolicy(Message: PChannelMessage);
var
  Entry: PAbiDriverServicePciPolicy;
begin
  if Message^.Length < SizeOf(TAbiDriverServicePciPolicy) then
    Exit;
  Entry := AllocateKernelMemory(SizeOf(TAbiDriverServicePciPolicy));
  if Entry = nil then
    Exit;
  CopyMemory(Entry, @Message^.Data[0], SizeOf(TAbiDriverServicePciPolicy));
  if not SetPciPolicy(Entry^) then
  begin
    DebugBeginMessage;
    DebugWriteTag('relay');
    DebugWriteLine('the PCI grant policy table is full');
    DebugEndMessage;
  end
  else
  begin
    Entry^.Name[DriverNameLength - 1] := #0;
    PciPolicyArrived(@Entry^.Name[0]);
  end;
  FreeKernelMemory(Entry);
end;

procedure ReadServiceMessages;
var
  Message: PChannelMessage;
  Needed: LongWord;
  NeededHandles: LongWord;
  Error: LongInt;
  Index: LongWord;
  Body: TAbiDriverServiceMessage;
begin
  repeat
    Error := ReceiveMessage(ServiceChannel, MaximumMessageBytes, MaximumMessageHandles, Message, Needed,
      NeededHandles);
    if Error = ErrorBrokenPipe then
    begin
      LoseService;
      Exit;
    end;
    if Error <> ErrorNone then
      Exit;
    for Index := 1 to Message^.HandleCount do
      DropHandleReference(Message^.Kinds[Index - 1], Message^.Bodies[Index - 1]);
    FillMemory(@Body, SizeOf(Body), 0);
    if Message^.Length >= SizeOf(TAbiDriverMessageHeader) then
    begin
      if Message^.Length < SizeOf(Body) then
        CopyMemory(@Body, @Message^.Data[0], Message^.Length)
      else
        CopyMemory(@Body, @Message^.Data[0], SizeOf(Body));
      if Body.Header.Kind = DriverServiceHostStarted then
        TakeHostReport(Body)
      else if Body.Header.Kind = DriverServiceRegisterDriver then
        TakeDriverRegistration(Message)
      else if Body.Header.Kind = DriverServiceRegisterPciPolicy then
        TakePciPolicy(Message)
      else if Body.Header.Kind = DriverServiceIndexDone then
      begin
        MarkIndexComplete;
        WakeAllRelays;
        { The devices matched before the index was: again. }
        if Assigned(RelayUsbBus.AskForRematching) then
          RelayUsbBus.AskForRematching();
      end;
    end;
    FreeMessage(Message);
  until False;
end;

procedure AcceptConnections;
var
  Channel: PChannelEnd;
  Peer: TAbiChannelPeer;
  Server: TAbiChannelPeer;
  Kept: Boolean;
begin
  FillMemory(@Server, SizeOf(Server), 0);
  CopyText(@Server.ProcessName[0], 'kernel', ChannelPeerNameCapacity);
  while AcceptConnection(ServicePort, Server, Channel) = ErrorNone do
  begin
    Kept := False;
    if GetChannelPeer(Channel, Peer) and (Peer.UserId = 0) then
    begin
      AcquireMutex(ServiceLock);
      if ServiceChannel = nil then
      begin
        ServiceChannel := Channel;
        Kept := True;
      end;
      ReleaseMutex(ServiceLock);
    end;
    if Kept then
    begin
      DebugBeginMessage;
      DebugWriteTag('relay');
      DebugWrite('driver service connected (process ');
      DebugWriteDecimal(Peer.ProcessId);
      DebugWriteLine(')');
      DebugEndMessage;
      WakeAllRelays;
    end
    else
      { Closed: the client finds the channel broken. }
      DereferenceObject(Channel);
  end;
end;

procedure ServiceThreadMain(Context: Pointer);
var
  Events: array[0..1] of PEvent;
  Count: LongInt;
  Index: LongInt;
begin
  repeat
    Events[0] := @ServicePort^.Pending;
    Count := 1;
    if ServiceChannel <> nil then
    begin
      Events[1] := @ServiceChannel^.Readable;
      Count := 2;
    end;
    WaitForAnyEvent(@Events[0], Count, InfiniteTimeout, False, Index);
    AcceptConnections;
    if ServiceChannel <> nil then
      ReadServiceMessages;
  until False;
end;

procedure StartRelayService;
begin
  InitializeMutex(ServiceLock);
  RegisterRelaySystemPower;
  ServiceChannel := nil;
  if Assigned(RelayUsbBus.StartRematching) then
    RelayUsbBus.StartRematching();
  if CreatePort(DriverServicePortName, 0, 0, ServicePort) <> ErrorNone then
  begin
    ServicePort := nil;
    Exit;
  end;
  CreateSystemThread(@ServiceThreadMain, nil, ServiceThreadPriority, 'DriverService', False);
end;

end.
