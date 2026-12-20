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
  vendor's firmware, then Bluetooth.ControllerSetup) when it is found
  and after every wake from suspend, then handles what comes, sends what
  is queued within the controller's credits, keeps the timers (command,
  channel, pairing, scan and connection timeouts) and, while the audio
  output plays, encodes and sends audio every few milliseconds.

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
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Threads,
  Processes.Thread,
  Bluetooth.Definitions,
  Bluetooth.ControllerSetup,
  Bluetooth.Connections,
  Bluetooth.Events,
  Bluetooth.L2cap,
  Bluetooth.Smp,
  Bluetooth.Sdp,
  Bluetooth.HidHost,
  Bluetooth.Audio,
  Bluetooth.Discovery,
  Bluetooth.Profiles,
  Bluetooth.UserEvents,
  Bluetooth.Device,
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
  StartSdpServer;
  StartHidHost;
  StartBluetoothAudio;
  CreateBluetoothDevice;
end;

procedure SetUp(Controller: PBluetoothController);
var
  Ok: Boolean;
begin
  AcquireMutex(Controller^.Lock);
  { Links do not survive a reset. }
  while ConnectionCount > 0 do
    RemoveConnection(FirstConnection, HciLocalHostTerminated);
  Controller^.CommandCount := 0;
  Controller^.AclCount := 0;
  Controller^.CommandCredits := 1;
  Controller^.WaitingOpcode := 0;
  Controller^.Setup := BluetoothSetupFirmware;
  SetControllerText(Controller^.Message, 'starting');
  ReleaseMutex(Controller^.Lock);
  PostBluetoothStateEvent;
  Ok := True;
  if Assigned(Controller^.VendorSetup) then
    Ok := Controller^.VendorSetup(Controller);
  if Ok then
    Ok := InitializeController(Controller);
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
      HandleAclPacket(@Packet^.Data[0], Packet^.Length);
    Inc(Count);
  end;
  CheckCommandTimeout(Controller);
  CheckL2capTimeouts;
  CheckSmpTimeouts;
  CheckScan;
  CheckConnectAttempt;
  Playing := ServiceBluetoothAudio;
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
begin
  Controller := PBluetoothController(Context);
  Packet := AllocateKernelMemory(SizeOf(TReceivedPacket));
  while (Packet <> nil) and not Controller^.Gone do
  begin
    if Controller^.NeedsSetup then
    begin
      Controller^.NeedsSetup := False;
      SetUp(Controller);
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
  if Packet <> nil then
    FreeKernelMemory(Packet);
  Controller^.ThreadDone := True;
end;

procedure StartBluetoothThread(Controller: PBluetoothController);
begin
  StartStack;
  if CreateSystemThread(@RunBluetooth, Controller, DefaultThreadPriority, 'Bluetooth', False, 64 * 1024) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('bluetooth');
    DebugWriteLine('could not start the thread');
    DebugEndMessage;
  end;
end;

end.
