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
  The HID host for BR/EDR keyboards, mice and game controllers (the
  Bluetooth HID profile): two L2CAP channels, control (PSM 11h) and
  interrupt (PSM 13h), opened by us after pairing or by a bonded device
  that comes back on its own (a keyboard that wakes), as Linux's hidp
  keeps them in the kernel. The report descriptor is the device's SDP
  record's, which the Bluetooth service reads and gives (as bluetoothd
  gives HIDPCONNADD's rd_data; ControlBluetoothLoadHidDescriptor) and
  stores with the bond, so a bonded keyboard comes back and types with
  the service down; one with no descriptor yet asks the service
  (BluetoothEventHidDescriptorWanted) and waits for it. Input
  reports (DATA, type input: A1h, then the report) go to
  Bluetooth.HidInput, output reports (keyboard lights, rumble) go back
  on the interrupt channel (A2h), feature reports as SET_REPORT on the
  control channel.

  The log says what each became:

    [bluetooth] HID 'Keyboard K380' connected: keyboard, control keys
}
unit Bluetooth.HidHost;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Connections;

procedure StartHidHost;
{ Connects the profile to a paired HID device. }
procedure ConnectHid(Connection: PConnection);
procedure StopHidOnConnection(Connection: PConnection);
{ The service gave the device's descriptor: a waiting connection goes
  on. }
procedure HidDescriptorLoaded(Connection: PConnection);
{ Io.BuiltinDrivers: the HID host as the stack's HID profile
  (Bluetooth.ProfileDrivers). }
procedure RegisterBluetoothHidProfile;

implementation

uses
  Abi.SystemCalls,
  Runtime.Memory,
  Memory.KernelHeap,
  Bluetooth.Definitions,
  Bluetooth.Controller,
  Bluetooth.Devices,
  Bluetooth.L2cap,
  PendingBluetoothAbi,
  Bluetooth.HidInput,
  Bluetooth.UserEvents,
  Drivers.GamepadHosts,
  Debug.Output,
  Bluetooth.ProfileDrivers;

const
  HidData = $A0;
  HidSetReport = $50;
  HidControl = $10;
  HidControlVirtualCableUnplug = $05;
  MaximumOutput = 128;

type
  PHidHost = ^THidHost;
  THidHost = record
    Connection: PConnection;
    Control: PL2capChannel;
    Interrupt: PL2capChannel;
    Input: TBluetoothHidInput;
    Started: Boolean;
    { We open the channels once the descriptor is there (the user
      connected); the service was asked for the descriptor. }
    WantsChannels: Boolean;
    DescriptorAsked: Boolean;
  end;

const
  MaximumHosts = 8;

var
  Hosts: array[0..MaximumHosts - 1] of PHidHost;
  ControlHandlers: TChannelHandlers;
  InterruptHandlers: TChannelHandlers;

{ Hosts are kept once made (the lights and gamepad threads may look at
  one after its link went) and reused when idle. }
function HostOf(Connection: PConnection): PHidHost;
var
  Index: Integer;
  Gamepad: PGamepadHost;
begin
  Result := PHidHost(Connection^.Hid);
  if Result <> nil then
    Exit;
  for Index := 0 to MaximumHosts - 1 do
  begin
    if Hosts[Index] = nil then
    begin
      Hosts[Index] := PHidHost(AllocateZeroedKernelMemory(SizeOf(THidHost)));
      Result := Hosts[Index];
      Break;
    end;
    if (Hosts[Index]^.Connection = nil) and not Hosts[Index]^.Input.Active and
       ((Hosts[Index]^.Input.Gamepad = nil) or HostIsIdle(Hosts[Index]^.Input.Gamepad)) then
    begin
      Result := Hosts[Index];
      Gamepad := Result^.Input.Gamepad;
      ZeroMemory(@Result^, SizeOf(THidHost));
      Result^.Input.Gamepad := Gamepad;
      Break;
    end;
  end;
  if Result = nil then
    Exit;
  Result^.Connection := Connection;
  Connection^.Hid := Result;
end;

function SendHidReport(Context: Pointer; ReportType: Byte; Data: PByte; Length: LongWord): Boolean;
var
  Host: PHidHost;
  Packet: array[0..MaximumOutput] of Byte;
  Taken: Boolean;
begin
  Result := False;
  Host := PHidHost(Context);
  if (Length > MaximumOutput) then
    Exit;
  Taken := LockStack;
  if (Host^.Connection <> nil) and Host^.Started then
  begin
    CopyMemory(@Packet[1], Data, Length);
    if ReportType = HidReportOutput then
    begin
      Packet[0] := HidData or HidReportOutput;
      Result := SendOnChannel(Host^.Interrupt, @Packet[0], Length + 1);
    end
    else
    begin
      Packet[0] := HidSetReport or ReportType;
      Result := SendOnChannel(Host^.Control, @Packet[0], Length + 1);
    end;
  end;
  UnlockStack(Taken);
end;

{ The service reads the device's SDP record and gives the descriptor. }
procedure AskForDescriptor(Host: PHidHost);
var
  Device: PKnownDevice;
begin
  Device := Host^.Connection^.Device;
  if (Device = nil) or Host^.DescriptorAsked then
    Exit;
  Host^.DescriptorAsked := True;
  PostBluetoothEvent(BluetoothEventHidDescriptorWanted, Device^.Address, Device^.AddressType, 0, 0, 0,
    @Device^.Name[0]);
end;

procedure WriteStarted(Host: PHidHost);
var
  Device: PKnownDevice;
begin
  Device := Host^.Connection^.Device;
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWrite('HID ''');
  if Device <> nil then
    DebugWrite(@Device^.Name[0]);
  DebugWrite(''' connected: ');
  WriteBluetoothHidUse(@Host^.Input);
  DebugWriteLine('');
  DebugEndMessage;
end;

procedure StartInput(Host: PHidHost);
var
  Device: PKnownDevice;
begin
  Device := Host^.Connection^.Device;
  if Host^.Started or (Device = nil) or (Device^.HidDescriptor = nil) then
    Exit;
  if not ChannelIsOpen(Host^.Control) or not ChannelIsOpen(Host^.Interrupt) then
    Exit;
  Host^.Started := StartBluetoothHidInput(@Host^.Input, Device^.HidDescriptor, Device^.HidDescriptorLength, 0, 0, 0,
    @Device^.Name[0], @SendHidReport, Host);
  WriteStarted(Host);
  if Host^.Started then
  begin
    Device^.Flags := Device^.Flags or BluetoothDeviceHidActive;
    PostBluetoothEvent(BluetoothEventProfiles, Device^.Address, Device^.AddressType, 0, Device^.Flags, 0,
      @Device^.Name[0]);
  end;
end;

procedure ChannelOpened(Channel: PL2capChannel);
var
  Host: PHidHost;
begin
  Host := PHidHost(Channel^.Context);
  if Host = nil then
    Exit;
  { We open the interrupt channel once the control channel is up. }
  if (Channel = Host^.Control) and (Host^.Interrupt = nil) and Channel^.Outgoing then
    Host^.Interrupt := OpenL2capChannel(Host^.Connection, PsmHidInterrupt, @InterruptHandlers, Host);
  StartInput(Host);
end;

procedure ControlReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
var
  Host: PHidHost;
begin
  Host := PHidHost(Channel^.Context);
  if (Host = nil) or (Length = 0) then
    Exit;
  if Data[0] = (HidControl or HidControlVirtualCableUnplug) then
    DisconnectLink(Host^.Connection, HciRemoteUserTerminated);
end;

procedure InterruptReceived(Channel: PL2capChannel; Data: PByte; Length: LongWord);
var
  Host: PHidHost;
begin
  Host := PHidHost(Channel^.Context);
  if (Host = nil) or not Host^.Started or (Length < 2) then
    Exit;
  if Data[0] = (HidData or HidReportInput) then
    HandleBluetoothHidReport(@Host^.Input, Data + 1, Length - 1);
end;

procedure ChannelClosed(Channel: PL2capChannel);
var
  Host: PHidHost;
begin
  Host := PHidHost(Channel^.Context);
  if Host = nil then
    Exit;
  if Channel = Host^.Control then
    Host^.Control := nil;
  if Channel = Host^.Interrupt then
    Host^.Interrupt := nil;
  if Host^.Started then
  begin
    StopBluetoothHidInput(@Host^.Input);
    Host^.Started := False;
    if Host^.Connection^.Device <> nil then
      Host^.Connection^.Device^.Flags := Host^.Connection^.Device^.Flags and not BluetoothDeviceHidActive;
  end;
end;

function AcceptHid(Channel: PL2capChannel): Boolean;
var
  Host: PHidHost;
  Device: PKnownDevice;
begin
  Result := False;
  Device := Channel^.Connection^.Device;
  { Only bonded devices come back on their own. }
  if not IsPaired(Device) then
    Exit;
  Host := HostOf(Channel^.Connection);
  if Host = nil then
    Exit;
  Channel^.Context := Host;
  if Channel^.Psm = PsmHidControl then
  begin
    if Host^.Control <> nil then
      Exit;
    Host^.Control := Channel;
    Channel^.Handlers := @ControlHandlers;
  end
  else
  begin
    if Host^.Interrupt <> nil then
      Exit;
    Host^.Interrupt := Channel;
    Channel^.Handlers := @InterruptHandlers;
  end;
  if Device^.HidDescriptor = nil then
    AskForDescriptor(Host);
  Result := True;
end;

procedure HidDescriptorLoaded(Connection: PConnection);
var
  Host: PHidHost;
begin
  Host := PHidHost(Connection^.Hid);
  if (Host = nil) or (Connection^.Device = nil) or (Connection^.Device^.HidDescriptor = nil) then
    Exit;
  Host^.DescriptorAsked := False;
  if Host^.Control = nil then
  begin
    if Host^.WantsChannels then
      Host^.Control := OpenL2capChannel(Connection, PsmHidControl, @ControlHandlers, Host);
  end
  else
    StartInput(Host);
end;

procedure ConnectHid(Connection: PConnection);
var
  Host: PHidHost;
  Device: PKnownDevice;
begin
  Device := Connection^.Device;
  if (Device = nil) or Connection^.IsLe then
    Exit;
  Host := HostOf(Connection);
  if (Host = nil) or (Host^.Control <> nil) then
    Exit;
  Host^.WantsChannels := True;
  if Device^.HidDescriptor = nil then
    AskForDescriptor(Host)
  else
    Host^.Control := OpenL2capChannel(Connection, PsmHidControl, @ControlHandlers, Host);
end;

procedure StopHidOnConnection(Connection: PConnection);
var
  Host: PHidHost;
begin
  Host := PHidHost(Connection^.Hid);
  if Host = nil then
    Exit;
  if Host^.Started then
    StopBluetoothHidInput(@Host^.Input);
  Host^.Started := False;
  if Host^.Control <> nil then
    Host^.Control^.Context := nil;
  if Host^.Interrupt <> nil then
    Host^.Interrupt^.Context := nil;
  { The input record may still be looked at by the lights or gamepad
    thread: the host stays allocated, detached from the link. }
  Host^.Connection := nil;
  Host^.Control := nil;
  Host^.Interrupt := nil;
  Connection^.Hid := nil;
end;

procedure StartHidHost;
begin
  ControlHandlers.Opened := @ChannelOpened;
  ControlHandlers.Received := @ControlReceived;
  ControlHandlers.Closed := @ChannelClosed;
  InterruptHandlers.Opened := @ChannelOpened;
  InterruptHandlers.Received := @InterruptReceived;
  InterruptHandlers.Closed := @ChannelClosed;
  RegisterL2capServer(PsmHidControl, @AcceptHid);
  RegisterL2capServer(PsmHidInterrupt, @AcceptHid);
end;

procedure RegisterBluetoothHidProfile;
var
  Operations: THidProfileOperations;
begin
  Operations.Start := @StartHidHost;
  Operations.ConnectClassic := @ConnectHid;
  Operations.StopClassic := @StopHidOnConnection;
  Operations.DescriptorLoaded := @HidDescriptorLoaded;
  RegisterHidProfile(Operations);
end;

end.
