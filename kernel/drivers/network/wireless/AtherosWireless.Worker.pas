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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  The driver's work queue (ar->workqueue's jobs a station meets): the
  scan timeout's abort (ath10k_scan_timeout_work), mac80211's next scan
  band, the radio state an rfkill event gives the firmware
  (ath10k_mac_rfkill_enable_radio), the crash report and restart
  (the PCI dump work, ath10k_core_restart), the start after system
  resume. The bring-up thread runs it once the adapter is up.
}
unit AtherosWireless.Worker;

{$mode objfpc}

interface

uses
  AtherosWireless.Types;

{ Runs the jobs QueueAtherosWork asks for; does not return. Passive
  level. }
procedure RunAtherosWorker(Device: PAtherosDevice);

implementation

uses
  Runtime.Atomic,
  Kernel.Mutex,
  Kernel.Events,
  AtherosWireless.WmiConstants,
  AtherosWireless.Commands,
  AtherosWireless.Restart,
  AtherosWireless.Scan,
  AtherosWireless.StationEvents;

procedure RunAtherosWorker(Device: PAtherosDevice);
var
  Work: PtrUInt;
  Value: LongWord;
  Status: Integer;
begin
  Device^.WorkerStarted := True;
  repeat
    WaitForEvent(Device^.WorkEvent);
    if Device^.Stopping then
      Break;
    Work := AtomicExchange(Device^.WorkPending, 0);
    if (Work and (WorkCrashed or WorkRecovery)) <> 0 then
    begin
      RecoverDevice(Device, (Work and WorkCrashed) <> 0);
      Continue;
    end;
    if (Work and WorkResume) <> 0 then
      StartAfterResume(Device);
    if Device^.Crashed or not Device^.Running then
      Continue;
    AcquireMutex(Device^.ConfigurationMutex);
    if (Work and WorkScanTimeout) <> 0 then
      AbortScan(Device);
    if (Work and WorkScanNextBand) <> 0 then
      ContinueScan(Device);
    if (Work and WorkRfkill) <> 0 then
    begin
      if Device^.HardwareRadioOn then
        Value := RfkillEnableRadioOn
      else
        Value := RfkillEnableRadioOff;
      Status := SetPdevParameter(Device, PdevRfkillEnable, Value);
      if Status <> 0 then
        ReportNumber(Device, 'failed to set rfkill enable param: ', Status);
    end;
    ReleaseMutex(Device^.ConfigurationMutex);
  until Device^.Stopping;
end;

end.
