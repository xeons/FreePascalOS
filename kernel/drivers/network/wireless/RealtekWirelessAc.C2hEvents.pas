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
  The firmware's C2H packets (rtw88's fw.c): rtw_fw_c2h_cmd_rx_irqsafe in
  the receive deferred call - C2H_BT_MP_INFO (the coexistence's
  request answered) and C2H_WLAN_RFON (LPS left) at once, the rest
  queued for the worker, which runs rtw_fw_c2h_cmd_handle with the
  wireless lock held: the CCX TX reports, BT info, the firmware's Wi-Fi
  debug info, C2H_HALMAC's CCX report and the RA report. BT HID info
  (no MIMO power save on the 8821C, so nothing to do), the beacon
  filter (not in this firmware) and adaptivity (debug output only) are
  dropped as rtw88 ends up doing.
}
unit RealtekWirelessAc.C2hEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ The C2H handler of the receive path (dispatch level). }
procedure ReceiveC2h(Device: PAcDevice; Id: Byte; Payload: PByte; Length: Integer);
{ rtw_c2h_work: every queued C2H (the worker, wireless lock held). }
procedure HandleQueuedC2h(Device: PAcDevice);
{ rtw_core_stop's cancel_work_sync(c2h_work): the queue dropped. }
procedure ClearC2hQueue(Device: PAcDevice);

implementation

uses
  IntelWireless.Bytes,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.DeviceState,
  RealtekWirelessAc.PowerSave,
  RealtekWirelessAc.CoexistenceBluetooth,
  RealtekWirelessAc.TransmitReport;

procedure ReceiveC2h(Device: PAcDevice; Id: Byte; Payload: PByte; Length: Integer);
var
  Previous: TPriorityLevel;
  Entry: ^TAcC2hEntry;
begin
  case Id of
    C2hBtMpInfo:
      begin
        CoexInfoResponse(Device, Payload, Length);
        Exit;
      end;
    C2hWlanRfon:
      begin
        NoteRfOn(Device);
        Exit;
      end;
    { The hardware scan is not used. }
    C2hScanResult:
      Exit;
  end;
  if (Length < 0) or (Length > C2hPayloadBytes) then
    Exit;
  Previous := AcquireSpinLock(Device^.C2hQueue.Lock);
  if Device^.C2hQueue.Tail - Device^.C2hQueue.Head >= C2hQueueEntries then
    Inc(Device^.C2hQueue.Dropped)
  else
  begin
    Entry := @Device^.C2hQueue.Entries[Device^.C2hQueue.Tail mod C2hQueueEntries];
    Entry^.Id := Id;
    Entry^.Length := Length;
    if Length > 0 then
      Move(Payload^, Entry^.Payload[0], Length);
    Inc(Device^.C2hQueue.Tail);
  end;
  ReleaseSpinLock(Device^.C2hQueue.Lock, Previous);
  if Assigned(Device^.WakeWorkerHandler) then
    Device^.WakeWorkerHandler(Device);
end;

function TakeC2h(Device: PAcDevice; out Entry: TAcC2hEntry): Boolean;
var
  Previous: TPriorityLevel;
begin
  Previous := AcquireSpinLock(Device^.C2hQueue.Lock);
  Result := Device^.C2hQueue.Head <> Device^.C2hQueue.Tail;
  if Result then
  begin
    Entry := Device^.C2hQueue.Entries[Device^.C2hQueue.Head mod C2hQueueEntries];
    Inc(Device^.C2hQueue.Head);
  end;
  ReleaseSpinLock(Device^.C2hQueue.Lock, Previous);
end;

procedure ClearC2hQueue(Device: PAcDevice);
var
  Previous: TPriorityLevel;
begin
  Previous := AcquireSpinLock(Device^.C2hQueue.Lock);
  Device^.C2hQueue.Head := Device^.C2hQueue.Tail;
  ReleaseSpinLock(Device^.C2hQueue.Lock, Previous);
end;

{ rtw_fw_ra_report_handle and rtw_fw_ra_report_iter. }
procedure HandleRateReport(Device: PAcDevice; Payload: PByte; Length: Integer);
begin
  if Length < ChipC2hRateReportBytes then
    Exit;
  Device^.TransmitRate := Payload[0] and RtwC2hRaRptRate;
  if not Device^.StationAdded or (Payload[1] <> Device^.MacId) then
    Exit;
  Device^.ReportedRate := Payload[0] and RtwC2hRaRptRate;
  Device^.ReportedShortGi := (Payload[0] and RtwC2hRaRptSgi) <> 0;
  { offsetofend(rtw_c2h_ra_rpt, bw) is 7. }
  if Length >= 7 then
    Device^.ReportedBandwidth := Payload[6]
  else
    Device^.ReportedBandwidth := Device^.StationBandwidth;
  Device^.RateReported := True;
end;

procedure HandleQueuedC2h(Device: PAcDevice);
var
  Entry: TAcC2hEntry;
begin
  while TakeC2h(Device, Entry) do
  begin
    if not Device^.Running then
      Continue;
    case Entry.Id of
      C2hCcxTxRpt:
        HandleTransmitReport(Device, @Entry.Payload[0], Entry.Length, False);
      C2hBtInfo:
        BluetoothInfoNotify(Device, @Entry.Payload[0], Entry.Length);
      C2hWlanInfo:
        WlanInfoNotify(Device, @Entry.Payload[0], Entry.Length);
      C2hHalmac:
        { rtw_fw_c2h_cmd_handle_ext: the sub command first. }
        if (Entry.Length >= 1) and (Entry.Payload[0] = C2hCcxRpt) then
          HandleTransmitReport(Device, @Entry.Payload[0], Entry.Length, True);
      C2hRaRpt:
        HandleRateReport(Device, @Entry.Payload[0], Entry.Length);
    end;
  end;
end;

end.
