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
  The wireless thread ("Wireless", priority 13 like the network's): it
  handles, under the wireless lock, what the drivers queued - management
  frames, EAPOL frames, a scan's end, the radio switch, a lost
  connection - and the connection's timers (Wireless.Connection). It
  sleeps until it is woken or the nearest deadline comes, at least once
  a second.

  StartWirelessLayer runs once, before the wireless drivers start
  (Io.Startup); the thread is created then, and drivers that register
  later are picked up as they come.
}
unit Wireless.Thread;

{$mode objfpc}

interface

procedure StartWirelessLayer;

implementation

uses
  Memory.KernelHeap,
  Kernel.Events,
  Kernel.Mutex,
  Kernel.Clock,
  Kernel.Threads,
  Processes.Thread,
  Wireless.Devices,
  Wireless.DeviceReceive,
  Wireless.Connection,
  Debug.Output;

const
  WirelessThreadPriority = 13;
  WirelessThreadStackBytes = 64 * 1024;

var
  Work: TEvent;
  Started: Boolean;
  Scratch: PQueuedFrame;

procedure WakeThread;
begin
  SignalEvent(Work);
end;

procedure ServeDevice(Device: PWirelessDevice);
var
  Count: Integer;
begin
  HandlePendingNotifications(Device);
  Count := 0;
  { A batch at a time, so timers and notifications are not starved. }
  while (Count < 32) and TakeQueuedFrame(Device, Scratch) do
  begin
    HandleQueuedFrame(Device, Scratch);
    Inc(Count);
  end;
  if Count = 32 then
    SignalEvent(Work);
  HandlePendingNotifications(Device);
  RunConnectionTimers(Device);
end;

procedure RunWirelessThread(Context: Pointer);
var
  Index: Integer;
  Next, Deadline, Now: QWord;
begin
  repeat
    Next := UptimeMilliseconds + 1000;
    AcquireMutex(WirelessLock);
    for Index := 0 to WirelessDeviceCount - 1 do
    begin
      ServeDevice(WirelessDevices[Index]);
      Deadline := NextConnectionDeadline(WirelessDevices[Index]);
      if Deadline < Next then
        Next := Deadline;
    end;
    ReleaseMutex(WirelessLock);
    Now := UptimeMilliseconds;
    if Next > Now then
      WaitForEventWithOptions(Work, Next - Now, False);
  until False;
end;

procedure StartWirelessLayer;
begin
  if Started then
    Exit;
  Started := True;
  InitializeWirelessLock;
  InitializeEvent(Work, EventKindSynchronization, False);
  Scratch := PQueuedFrame(AllocateZeroedKernelMemory(SizeOf(TQueuedFrame)));
  WakeWirelessThread := @WakeThread;
  if CreateSystemThread(@RunWirelessThread, nil, WirelessThreadPriority, 'Wireless', False,
    WirelessThreadStackBytes) = nil then
  begin
    DebugBeginMessage;
    DebugWriteTag('wireless');
    DebugWriteLine('the wireless thread could not be started');
    DebugEndMessage;
  end;
end;

end.
