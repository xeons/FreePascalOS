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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The MediaTek driver's worker thread ("mt76-work"), one per adapter:
  what the deferred routine learns that needs MCU commands in answer
  (they wait for the firmware) is marked in WorkPending and done here,
  under the wireless lock like the 802.11 layer's own calls into the
  driver - block-ack requests from the access point - and, every 20 ms
  while frames are held, the reorder buffer's timeouts (mt76's
  reorder_work) - and the runtime power management: waking the chip
  when asked, handing it to the firmware when idle
  (MediatekWireless.PowerManagement).
}
unit MediatekWireless.Worker;

{$mode objfpc}

interface

uses
  MediatekWireless.Adapter;

const
  WorkBlockAck = $01;
  WorkReorder = $02;
  WorkWake = $04;

{ Starts the worker (once; passive level). }
procedure StartMediatekWorker(Adapter: PMediatekAdapter);
{ Marks work and wakes the worker; any level. }
procedure QueueMediatekWork(Adapter: PMediatekAdapter; Work: PtrUInt);
{ A driver's stop: the worker ends (cancel_delayed_work_sync of
  ps_work, cancel_work_sync of wake_work); False if it did not in time.
  Passive level, the wireless lock not held. }
function StopMediatekWorker(Adapter: PMediatekAdapter): Boolean;

implementation

uses
  Runtime.Atomic,
  Kernel.Events,
  Kernel.Mutex,
  Processes.Thread,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Wireless.Devices,
  MediatekWireless.BlockAck,
  MediatekWireless.PowerManagement;

const
  WorkerPriority = 12;
  WorkerStackBytes = 64 * 1024;
  ReorderTickMilliseconds = 20;
  IdleTickMilliseconds = 100;

procedure RunWorker(Context: Pointer);
var
  Adapter: PMediatekAdapter;
  Work: PtrUInt;
  Wait: LongWord;
begin
  Adapter := PMediatekAdapter(Context);
  Wait := IdleTickMilliseconds;
  repeat
    WaitForEventWithOptions(Adapter^.WorkEvent, Wait, False);
    if Adapter^.WorkerStopping then
      Break;
    Work := AtomicExchange(Adapter^.WorkPending, 0);
    if (Work and WorkWake) <> 0 then
      CheckMediatekIdle(Adapter, True);
    if (Work and WorkBlockAck) <> 0 then
    begin
      AcquireMutex(WirelessLock);
      if Adapter^.Running then
        HandleMediatekBlockAckEvents(Adapter);
      ReleaseMutex(WirelessLock);
    end;
    { Held frames: check their timeouts at the reorder tick. }
    if CheckMediatekReorderTimers(Adapter) then
      Wait := ReorderTickMilliseconds
    else
      Wait := IdleTickMilliseconds;
    if (Work and WorkWake) = 0 then
      CheckMediatekIdle(Adapter, False);
  until Adapter^.WorkerStopping;
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(Adapter^.WorkerEnded);
end;

procedure StartMediatekWorker(Adapter: PMediatekAdapter);
begin
  if Adapter^.WorkerStarted then
    Exit;
  InitializeEvent(Adapter^.WorkEvent, EventKindSynchronization, False);
  InitializeEvent(Adapter^.WorkerEnded, EventKindNotification, False);
  Adapter^.WorkerStarted := CreateSystemThread(@RunWorker, Adapter, WorkerPriority, 'mt76-work', False,
    WorkerStackBytes) <> nil;
end;

procedure QueueMediatekWork(Adapter: PMediatekAdapter; Work: PtrUInt);
begin
  if not Adapter^.WorkerStarted then
    Exit;
  AtomicOr(Adapter^.WorkPending, Work);
  SignalEvent(Adapter^.WorkEvent);
end;

const
  WorkerEndMilliseconds = 5000;

function StopMediatekWorker(Adapter: PMediatekAdapter): Boolean;
begin
  Result := True;
  if not Adapter^.WorkerStarted then
    Exit;
  Adapter^.WorkerStopping := True;
  SignalEvent(Adapter^.WorkEvent);
  Result := WaitForEventWithOptions(Adapter^.WorkerEnded, WorkerEndMilliseconds, False) = WaitSignaled;
  if Result then
    Adapter^.WorkerStarted := False;
end;

end.
