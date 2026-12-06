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

{ Starts the worker (once; passive level). }
procedure StartIntelWorker(Device: PIntelDevice);
{ Marks work and wakes the worker; any level. }
procedure QueueIntelWork(Device: PIntelDevice; Work: PtrUInt);

implementation

uses
  Runtime.Atomic,
  Kernel.Events,
  Kernel.Mutex,
  Processes.Thread,
  Wireless.Devices,
  IntelWireless.Regulatory,
  IntelWireless.BlockAck;

const
  WorkerPriority = 12;
  WorkerStackBytes = 64 * 1024;

procedure RunWorker(Context: Pointer);
var
  Device: PIntelDevice;
  Work: PtrUInt;
begin
  Device := PIntelDevice(Context);
  repeat
    WaitForEventWithOptions(Device^.WorkEvent, 1000, False);
    Work := AtomicExchange(Device^.WorkPending, 0);
    if Work = 0 then
      Continue;
    AcquireMutex(WirelessLock);
    if Device^.Running then
    begin
      if (Work and WorkRegulatory) <> 0 then
        HandleRegulatoryNotification(Device);
      if (Work and WorkBlockAck) <> 0 then
        HandleBlockAckRequests(Device);
      if (Work and WorkScan) <> 0 then
        if not SendPendingSixGhzScan(Device) and (Device^.Wireless <> nil) then
          WirelessScanFinished(Device^.Wireless, False);
    end
    else if ((Work and WorkScan) <> 0) and (Device^.Wireless <> nil) then
      WirelessScanFinished(Device^.Wireless, True);
    ReleaseMutex(WirelessLock);
  until False;
end;

procedure StartIntelWorker(Device: PIntelDevice);
begin
  if Device^.WorkerStarted then
    Exit;
  InitializeEvent(Device^.WorkEvent, EventKindSynchronization, False);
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

end.
