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
  Runtime power management of the MT7921 family (mt792x's pm:
  mt76_connac_power_save_sched, mt792x_pm_power_save_work,
  mt792x_pm_wake_work; MT792x_PM_TIMEOUT): when nothing has happened
  for 83 ms - no command, no frame sent or received, no scan or
  remain-on-channel - the worker hands the chip to the firmware (LPCR
  set own), which then keeps the connection alone (beacons, its deep
  sleep). Anything that needs the chip wakes it: a command (the device
  wakes it first), a frame to send (refused for now, the layer is told
  to try again once awake), an interrupt (the firmware has something
  for us). Waking is LPCR clear own, the WFDMA set up again if the
  firmware says it lost it, and the rings serviced.

  mt7921.runtimepm=off (or mt7921.powersave=off) keeps the chip awake.
}
unit MediatekWireless.PowerManagement;

{$mode objfpc}

interface

uses
  MediatekWireless.Adapter;

const
  { MT792x_PM_TIMEOUT (HZ / 12). }
  RuntimeIdleMilliseconds = 83;

{ The device's wake request (any level): wakes the worker. }
procedure RequestMediatekWake(Context: Pointer);
{ The worker: wakes the chip when asked (Wake), else puts it to sleep
  when idle. }
procedure CheckMediatekIdle(Adapter: PMediatekAdapter; Wake: Boolean);
{ Wakes the chip now (passive level). }
procedure WakeMediatekAdapter(Adapter: PMediatekAdapter);

implementation

uses
  Wireless.Devices,
  MediatekWireless.Device,
  MediatekWireless.Worker;

procedure RequestMediatekWake(Context: Pointer);
begin
  QueueMediatekWork(PMediatekAdapter(Context), WorkWake);
end;

procedure WakeMediatekAdapter(Adapter: PMediatekAdapter);
begin
  if not Adapter^.Device.Asleep then
    Exit;
  WakeDevice(@Adapter^.Device);
  if not Adapter^.Device.Asleep and Adapter^.TokensExhausted and (Adapter^.Wireless <> nil) then
  begin
    Adapter^.TokensExhausted := False;
    WirelessTransmitReady(Adapter^.Wireless);
  end;
end;

procedure CheckMediatekIdle(Adapter: PMediatekAdapter; Wake: Boolean);
begin
  if Wake then
  begin
    WakeMediatekAdapter(Adapter);
    Exit;
  end;
  if not Adapter^.RuntimePowerManagement or not Adapter^.Running or Adapter^.Failed or Adapter^.ScanRunning or
    Adapter^.RocActive or (Adapter^.Joined and not Adapter^.Associated) then
    Exit;
  SleepDevice(@Adapter^.Device, RuntimeIdleMilliseconds);
end;

end.
