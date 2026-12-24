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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The RTL8821CE's tie to the 802.11 layer: its wireless device, and the
  worker thread's wake-up (rtw88's work items on mac80211's workqueue
  become flags the worker looks at).
}
unit RealtekWirelessAc.Link;

{$mode objfpc}

interface

uses
  Kernel.Events,
  Wireless.Devices,
  RealtekWirelessAc.Device;

const
  WorkScan = $01;
  WorkC2h = $02;
  WorkRecovery = $04;
  WorkBlockAck = $08;

type
  PAcLink = ^TAcLink;
  TAcLink = record
    Device: PAcDevice;
    Wireless: PWirelessDevice;
    WorkEvent: TEvent;
    WorkPending: PtrUInt;
    { The driver's stop: the worker ends (Stopping, then WorkEvent) and
      says so (WorkerEnded) once it is the kernel's. }
    Stopping: Boolean;
    WorkerRunning: Boolean;
    WorkerEnded: TEvent;
  end;

var
  { The adapter for the receive and transmit callbacks (one RTL8821CE). }
  CurrentLink: PAcLink;

{ Any level up to dispatch. }
procedure QueueWork(Link: PAcLink; Work: PtrUInt);
{ Device^.WakeWorkerHandler: the C2H queue has entries. }
procedure WakeWorkerForC2h(Device: PAcDevice);

implementation

uses
  Runtime.Atomic;

procedure QueueWork(Link: PAcLink; Work: PtrUInt);
begin
  if Link = nil then
    Exit;
  AtomicOr(Link^.WorkPending, Work);
  SignalEvent(Link^.WorkEvent);
end;

procedure WakeWorkerForC2h(Device: PAcDevice);
begin
  if (CurrentLink <> nil) and (CurrentLink^.Device = Device) then
    QueueWork(CurrentLink, WorkC2h);
end;

end.
