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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The Intel driver's worker thread ("iwlwifi-work"), one per adapter:
  what the firmware tells the deferred routine that needs host commands
  in answer (they wait for the firmware, so they cannot be sent at
  dispatch level) - a new regulatory domain (MCC_CHUB_UPDATE), block-ack
  requests from the access point (ADDBA, DELBA, BAR) - is marked in
  TIntelDevice.WorkPending and done here, under the wireless lock like
  the 802.11 layer's own calls into the driver.
}
unit IntelWireless.Worker;

{$mode objfpc}

interface

uses
  IntelWireless.Operation;

const
  WorkRegulatory = $01;
  WorkBlockAck = $02;
  WorkScan = $04;
  { The firmware stopped with an error: restart it. }
  WorkRestart = $08;
  { The stack's multicast list changed: MCAST_FILTER_CMD again. }
  WorkMulticast = $10;

{ Starts the worker (once; passive level). }
procedure StartIntelWorker(Device: PIntelDevice);
{ Marks work and wakes the worker; any level. }
procedure QueueIntelWork(Device: PIntelDevice; Work: PtrUInt);
{ A driver's stop: the worker ends (cancel_work_sync); False if it did
  not within the time. Passive level, the wireless lock not held. }
function StopIntelWorker(Device: PIntelDevice): Boolean;
{ The adapter's 'firmware' health reporter (driver-framework-
  recovery.md, "Health reporters"), registered at its start. Passive
  level. }
procedure RegisterIntelFirmwareReporter(Device: PIntelDevice; Node: Pointer);
{ The firmware stopped with an error: reported to the reporter, whose
  recovery restarts it (the worker restarts it without one). Passive
  or dispatch level. }
procedure ReportIntelFirmwareError(Device: PIntelDevice; Text: PChar);

implementation

uses
  Runtime.Atomic,
  Runtime.Text,
  Io.TextBuffers,
  Kernel.Events,
  Kernel.Mutex,
  Processes.Thread,
  Kernel.Clock,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Debug.Output,
  Wireless.Devices,
  Io.DeviceNodes,
  Io.HealthReporters,
  IntelWireless.RestartPolicy,
  IntelWireless.Regulatory,
  IntelWireless.BlockAck;

const
  WorkerPriority = 12;
  WorkerStackBytes = 64 * 1024;

procedure Report(Device: PIntelDevice; Text: PChar; Number: Integer);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWrite(Text);
  if Number >= 0 then
    DebugWriteDecimal(Number);
  DebugWriteLine('');
  DebugEndMessage;
end;

{ iwlwifi's restart after a firmware error (iwl_mvm_nic_restart, then
  iwl_mvm_restart_complete): the device stopped, started again with the
  firmware sent anew and configured as at boot; the 802.11 layer hears
  of it (WirelessFirmwareRecovered) so a connection can be tried again.
  Not while the radio is off, and only RestartLimit times in a row
  (IntelWireless.RestartPolicy). The wireless lock held. }
procedure RestartFirmware(Device: PIntelDevice);
begin
  if Device^.Running or not Device^.Failed then
    Exit;
  if (Device^.Wireless <> nil) and (not Device^.Wireless^.RadioEnabled or Device^.Wireless^.HardwareBlocked) then
    Exit;
  if not TakeRestart(Device^.Restarts, UptimeMilliseconds) then
  begin
    Report(Device, 'the firmware failed again; not restarted (turn the radio off and on to try again), restarts: ',
      Device^.Restarts.Count);
    Exit;
  end;
  Report(Device, 'restarting the firmware after its error, restart ', Device^.Restarts.Count);
  ShutDownFirmware(Device);
  if not BringUpFirmware(Device) then
  begin
    Report(Device, 'the firmware did not come back', -1);
    Device^.Failed := True;
    Exit;
  end;
  Report(Device, 'the firmware is running again', -1);
  if Device^.Wireless <> nil then
    WirelessFirmwareRecovered(Device^.Wireless);
end;

{ The reporter's recovery (on the health thread): the restart, under
  the wireless lock like the worker's. False when the firmware did not
  come back or failed too often in a row (IntelWireless.RestartPolicy):
  the device's recovery then restarts the driver around a function
  reset. }
function RecoverFirmware(Node: PDeviceNode; Context: Pointer; Why: PChar): Boolean;
var
  Device: PIntelDevice;
begin
  Device := PIntelDevice(Context);
  AcquireMutex(WirelessLock);
  if not Device^.Failed then
    Result := True
  else if (Device^.Wireless <> nil) and (not Device^.Wireless^.RadioEnabled or Device^.Wireless^.HardwareBlocked) then
    { The radio's off: its firmware starts as it is turned on. }
    Result := True
  else
  begin
    RestartFirmware(Device);
    Result := Device^.Running;
  end;
  ReleaseMutex(WirelessLock);
end;

procedure DiagnoseFirmware(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
var
  Device: PIntelDevice;
  Number: TNumberText;
begin
  Device := PIntelDevice(Context);
  if Device^.Running then
    CopyText(Text, 'firmware running', Capacity)
  else if Device^.Failed then
    CopyText(Text, 'firmware failed', Capacity)
  else
    CopyText(Text, 'firmware not started', Capacity);
  AppendText(Text, Capacity, ', restarts in a row: ');
  AppendText(Text, Capacity, FormatDecimal(Device^.Restarts.Count, Number));
end;

const
  FirmwareReporterDescription: THealthReporterDescription = (Name: 'firmware'; Diagnose: @DiagnoseFirmware;
    Dump: nil; Recover: @RecoverFirmware; GraceMilliseconds: 0; BurstMilliseconds: 0);

procedure RegisterIntelFirmwareReporter(Device: PIntelDevice; Node: Pointer);
begin
  Device^.FirmwareReporter := RegisterHealthReporter(PDeviceNode(Node), FirmwareReporterDescription, Device);
end;

procedure ReportIntelFirmwareError(Device: PIntelDevice; Text: PChar);
begin
  if Device^.FirmwareReporter <> nil then
    ReportHealth(PHealthReporter(Device^.FirmwareReporter), Text)
  else
    QueueIntelWork(Device, WorkRestart);
end;

procedure RunWorker(Context: Pointer);
var
  Device: PIntelDevice;
  Work: PtrUInt;
begin
  Device := PIntelDevice(Context);
  repeat
    WaitForEventWithOptions(Device^.WorkEvent, 1000, False);
    if Device^.WorkerStopping then
      Break;
    Work := AtomicExchange(Device^.WorkPending, 0);
    if Work = 0 then
      Continue;
    AcquireMutex(WirelessLock);
    if (Work and WorkRestart) <> 0 then
      RestartFirmware(Device);
    if Device^.Running then
    begin
      if (Work and WorkRegulatory) <> 0 then
        HandleRegulatoryNotification(Device);
      if (Work and WorkBlockAck) <> 0 then
        HandleBlockAckRequests(Device);
      if (Work and WorkScan) <> 0 then
        if not SendPendingSixGhzScan(Device) and (Device^.Wireless <> nil) then
          WirelessScanFinished(Device^.Wireless, False);
      if (Work and WorkMulticast) <> 0 then
        SendMulticastFilter(Device);
    end
    else if ((Work and WorkScan) <> 0) and (Device^.Wireless <> nil) then
      WirelessScanFinished(Device^.Wireless, True);
    ReleaseMutex(WirelessLock);
  until Device^.WorkerStopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Device^.WorkerEnded);
end;

procedure StartIntelWorker(Device: PIntelDevice);
begin
  if Device^.WorkerStarted then
    Exit;
  InitializeEvent(Device^.WorkEvent, EventKindSynchronization, False);
  InitializeEvent(Device^.WorkerEnded, EventKindNotification, False);
  Device^.WorkerStarted := CreateSystemThread(@RunWorker, Device, WorkerPriority, 'iwlwifi-work', False,
    WorkerStackBytes) <> nil;
end;

procedure QueueIntelWork(Device: PIntelDevice; Work: PtrUInt);
begin
  if not Device^.WorkerStarted then
    Exit;
  AtomicOr(Device^.WorkPending, Work);
  SignalEvent(Device^.WorkEvent);
end;

const
  WorkerEndMilliseconds = 5000;

function StopIntelWorker(Device: PIntelDevice): Boolean;
begin
  Result := True;
  if not Device^.WorkerStarted then
    Exit;
  Device^.WorkerStopping := True;
  SignalEvent(Device^.WorkEvent);
  Result := WaitForEventWithOptions(Device^.WorkerEnded, WorkerEndMilliseconds, False) = WaitSignaled;
  if Result then
    Device^.WorkerStarted := False;
end;

end.
