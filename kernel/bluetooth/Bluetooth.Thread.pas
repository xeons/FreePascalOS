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
  The controller's thread ("Bluetooth"): it sets the controller up (the
  vendor's firmware, then Bluetooth.ControllerSetup) when it is found,
  after every wake from suspend and after a reset of its USB device,
  then handles what comes, sends what is queued within the controller's
  credits, keeps the timers (command, channel, pairing, scan and
  connection timeouts) and, while the audio output plays, encodes and
  sends audio every few milliseconds.

  As in Linux: turning Bluetooth off closes the controller (the links
  go, then the vendor's shutdown, HCI Reset for Intel) and turning it
  on opens it again (the standard initialization without the vendor's
  setup); a Hardware Error event runs the vendor's part (Intel: HCI
  Reset and the exception info), then closes and opens the controller;
  a command that was not answered in 2 s has the transport reset the
  controller.

  The stack's parts that need no controller (the device file, the SDP
  server, the HID host, the audio output) start with the first
  controller found.
}
unit Bluetooth.Thread;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.Controller;

procedure StartBluetoothThread(Controller: PBluetoothController);

implementation

uses
  Abi.SystemCalls,
  Memory.KernelHeap,
  Io.DeviceNodes,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Threads,
  Kernel.Clock,
  Processes.Thread,
  Io.RadioSwitches,
  Bluetooth.Definitions,
  Bluetooth.ControllerSetup,
  Bluetooth.Connections,
  Bluetooth.Events,
  Bluetooth.L2cap,
  Bluetooth.Smp,
  Bluetooth.ProfileDrivers,
  Bluetooth.Audio,
  Bluetooth.Rfcomm,
  Bluetooth.Sco,
  Bluetooth.HandsFree,
  Bluetooth.Discovery,
  Bluetooth.Profiles,
  Bluetooth.UserEvents,
  Bluetooth.Device,
  Bluetooth.L2capDevice,
  Bluetooth.RfcommDevice,
  Debug.Output;

const
  PacketsPerRound = 32;
  IdleWaitMilliseconds = 500;
  AudioWaitMilliseconds = 4;

var
  StackStarted: Boolean;

procedure StartStack;
begin
  if StackStarted then
    Exit;
  StackStarted := True;
  InitializeBluetoothUserEvents;
  { What the setup is doing shows in the state. }
  SetupProgressChanged := @PostBluetoothStateEvent;
  StartRfcomm;
  if Assigned(HidProfile.Start) then
    HidProfile.Start();
  StartBluetoothAudio;
  StartHandsFree;
  CreateBluetoothDevice;
  CreateL2capDevice;
  CreateRfcommDevice;
end;

procedure BeginSetup(Controller: PBluetoothController; Text: PChar);
begin
  AcquireMutex(Controller^.Lock);
  { Links do not survive a reset. }
  while ConnectionCount > 0 do
    RemoveConnection(FirstConnection, HciLocalHostTerminated);
  Controller^.CommandCount := 0;
  Controller^.AclCount := 0;
  Controller^.CommandCredits := 1;
  Controller^.WaitingOpcode := 0;
  Controller^.ResetDuringSetup := False;
  Controller^.Setup := BluetoothSetupFirmware;
  SetControllerText(Controller^.Message, Text);
  ReleaseMutex(Controller^.Lock);
  PostBluetoothStateEvent;
end;

procedure EndSetup(Controller: PBluetoothController; Ok: Boolean);
begin
  AcquireMutex(Controller^.Lock);
  if Ok then
  begin
    Controller^.Setup := BluetoothSetupReady;
    SetControllerText(Controller^.Message, '');
  end
  else
  begin
    Controller^.Setup := BluetoothSetupFailed;
    Controller^.Powered := False;
    if Controller^.Message[0] = #0 then
      SetControllerText(Controller^.Message, 'the controller could not be set up');
  end;
  ReleaseMutex(Controller^.Lock);
  PostBluetoothStateEvent;
end;

{ Turning off, or a hardware error: closed, and opened again if Reopen. }
procedure CloseAndOpen(Controller: PBluetoothController; Reopen: Boolean);
var
  Ok: Boolean;
begin
  BeginSetup(Controller, 'closing');
  if Controller^.NeedsHardwareError then
  begin
    Controller^.NeedsHardwareError := False;
    if Assigned(Controller^.VendorHardwareError) then
      Controller^.VendorHardwareError(Controller, Controller^.HardwareErrorCode)
    else
    begin
      DebugBeginMessage;
      DebugWriteTag('bluetooth');
      DebugWrite('hardware error ');
      DebugWriteHex(Controller^.HardwareErrorCode, 2);
      DebugWriteLine('');
      DebugEndMessage;
    end;
  end;
  CloseController(Controller);
  if not Reopen then
  begin
    { Off: ready for requests, nothing on the air. }
    EndSetup(Controller, True);
    Exit;
  end;
  Ok := OpenController(Controller);
  EndSetup(Controller, Ok);
end;

procedure SetUp(Controller: PBluetoothController);
var
  Ok: Boolean;
begin
  BeginSetup(Controller, 'starting');
  Ok := True;
  if Assigned(Controller^.VendorSetup) then
    Ok := Controller^.VendorSetup(Controller);
  if Ok then
    Ok := OpenController(Controller);
  EndSetup(Controller, Ok);
end;

procedure RunRound(Controller: PBluetoothController; Packet: PReceivedPacket; out Playing: Boolean);
var
  Count: Integer;
begin
  AcquireMutex(Controller^.Lock);
  Count := 0;
  while (Count < PacketsPerRound) and TakeReceivedPacket(Controller, Packet^) do
  begin
    if Packet^.Kind = HciEventPacket then
      HandleHciEvent(Controller, @Packet^.Data[0], Packet^.Length)
    else if Packet^.Kind = HciAclPacket then
      HandleAclPacket(@Packet^.Data[0], Packet^.Length)
    else if Packet^.Kind = HciScoPacket then
      HandleScoPacket(@Packet^.Data[0], Packet^.Length);
    Inc(Count);
  end;
  CheckCommandTimeout(Controller);
  CheckL2capTimeouts;
  CheckL2capDeviceTimeouts;
  CheckRfcommDeviceTimeouts;
  CheckSmpTimeouts;
  CheckScan;
  CheckConnectAttempt;
  Playing := ServiceBluetoothAudio;
  ServiceHandsFree;
  SendQueuedCommands(Controller);
  SendQueuedAcl(Controller);
  ReleaseMutex(Controller^.Lock);
  if Count = PacketsPerRound then
    WakeController(Controller);
end;

procedure RunBluetooth(Context: Pointer);
var
  Controller: PBluetoothController;
  Packet: PReceivedPacket;
  Playing: Boolean;
  Blocked: Boolean;
begin
  Controller := PBluetoothController(Context);
  Packet := AllocateKernelMemory(SizeOf(TReceivedPacket));
  { hci0's switch (hci_register_dev's rfkill, type bluetooth). }
  Blocked := False;
  Controller^.RadioSwitch := RegisterRadioSwitch(PDeviceNode(Controller^.Node), 'hci0', RadioTypeBluetooth, False, @SetBluetoothRadioBlocked,
    Controller, Blocked);
  Controller^.RadioBlocked := Blocked;
  while (Packet <> nil) and not Controller^.Gone do
  begin
    { Set up while blocked: powered off again. }
    if Controller^.RadioBlocked and Controller^.Powered and (Controller^.Setup = BluetoothSetupReady) then
      SetBluetoothRadioBlocked(Controller, True);
    if Controller^.NeedsSetup then
    begin
      Controller^.NeedsSetup := False;
      Controller^.NeedsClose := False;
      Controller^.NeedsOpen := False;
      Controller^.NeedsHardwareError := False;
      SetUp(Controller);
      Continue;
    end;
    if Controller^.CommandTimedOut then
    begin
      { hdev->reset: the transport resets the controller (a USB reset
        sets it up again). }
      Controller^.CommandTimedOut := False;
      if Assigned(Controller^.Transport.Reset) then
        Controller^.Transport.Reset(Controller^.Transport.Context);
      Continue;
    end;
    if Controller^.NeedsHardwareError and (Controller^.Setup = BluetoothSetupReady) then
    begin
      Controller^.NeedsClose := False;
      CloseAndOpen(Controller, True);
      Continue;
    end;
    if Controller^.NeedsClose and (Controller^.Setup = BluetoothSetupReady) and
       ((ConnectionCount = 0) or (UptimeMilliseconds >= Controller^.CloseDeadline)) then
    begin
      Controller^.NeedsClose := False;
      CloseAndOpen(Controller, False);
      Continue;
    end;
    if Controller^.NeedsOpen and (Controller^.Setup = BluetoothSetupReady) and not Controller^.NeedsClose then
    begin
      Controller^.NeedsOpen := False;
      BeginSetup(Controller, 'opening');
      EndSetup(Controller, OpenController(Controller));
      Continue;
    end;
    if Controller^.Setup <> BluetoothSetupReady then
    begin
      { Failed: wait for a wake from suspend (or unplugging). }
      while TakeReceivedPacket(Controller, Packet^) do
        ;
      WaitForEventWithOptions(Controller^.Work, IdleWaitMilliseconds, False);
      Continue;
    end;
    RunRound(Controller, Packet, Playing);
    if Playing then
      WaitForEventWithOptions(Controller^.Work, AudioWaitMilliseconds, False)
    else
      WaitForEventWithOptions(Controller^.Work, IdleWaitMilliseconds, False);
  end;
  AcquireMutex(Controller^.Lock);
  while ConnectionCount > 0 do
    RemoveConnection(FirstConnection, HciConnectionTimeout);
  Controller^.Setup := BluetoothSetupNone;
  Controller^.Powered := False;
  ReleaseMutex(Controller^.Lock);
  DebugBeginMessage;
  DebugWriteTag('bluetooth');
  DebugWriteLine('the controller went away');
  DebugEndMessage;
  PostBluetoothStateEvent;
  UnregisterRadioSwitch(PRadioSwitch(Controller^.RadioSwitch));
  Controller^.RadioSwitch := nil;
  if Packet <> nil then
    FreeKernelMemory(Packet);
  Controller^.ThreadDone := True;
  SignalEvent(Controller^.Ended);
end;

procedure StartBluetoothThread(Controller: PBluetoothController);
begin
  StartStack;
  { The ACPI calls of the Intel setup run AML: a large stack. }
  if CreateSystemThread(@RunBluetooth, Controller, DefaultThreadPriority, 'Bluetooth', False, 256 * 1024) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWriteLine('could not start the thread');
    DebugEndMessage;
    { Nothing runs for it: a stop has nothing to wait for. }
    Controller^.ThreadDone := True;
    SignalEvent(Controller^.Ended);
  end;
end;

end.
