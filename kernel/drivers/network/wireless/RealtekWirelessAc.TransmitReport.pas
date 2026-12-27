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
  TX reports (rtw88's tx.c: rtw_tx_report_enable, _enqueue, _handle and
  the purge timer): a frame sent with SPE_RPT and a sequence number in
  SW_DEFINE is answered by the firmware's CCX report (C2H_CCX_TX_RPT, or
  C2H_HALMAC's C2H_CCX_RPT), acked or not; reports not back within
  RTW_TX_PROBE_TIMEOUT_SHORT (500 ms on PCIe) are dropped. mac80211
  takes the result as the frame's TX status; the 802.11 layer has no TX
  status, so the driver keeps the outcome (the scan's null frames read
  it) and counts.
}
unit RealtekWirelessAc.TransmitReport;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device,
  RealtekWirelessAc.Descriptors;

{ rtw_tx_report_enable and rtw_tx_report_enqueue: Info's report flag
  and sequence number set, the frame waiting for its report. Any level
  up to dispatch. }
procedure RequestTransmitReport(Device: PAcDevice; var Info: TTransmitInfo);
{ rtw_tx_report_handle (the worker). }
procedure HandleTransmitReport(Device: PAcDevice; Payload: PByte; Length: Integer; Version1: Boolean);
{ rtw_tx_report_purge_timer (the worker, every pass). }
procedure PurgeTransmitReports(Device: PAcDevice);
{ The outcome of the frame with report Sequence: True once reported. }
function TransmitReported(Device: PAcDevice; Sequence: Byte; out Acked: Boolean): Boolean;

implementation

uses
  Kernel.Clock,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  RealtekWirelessAc.DeviceState,
  RealtekWirelessAc.CommandLayouts;

const
  { RTW_TX_PROBE_TIMEOUT_SHORT. }
  PurgeNanoseconds = 500 * 1000000;

procedure RequestTransmitReport(Device: PAcDevice; var Info: TTransmitInfo);
var
  Previous: TPriorityLevel;
  Index, Slot: Integer;
  Sequence: Byte;
begin
  Previous := AcquireSpinLock(Device^.Reports.Lock);
  Inc(Device^.Reports.Sequence);
  Sequence := TransmitReportSequence(Device^.Reports.Sequence);
  Slot := -1;
  for Index := 0 to TransmitReportSlots - 1 do
    if not Device^.Reports.Slots[Index].InUse then
    begin
      Slot := Index;
      Break;
    end;
  if Slot < 0 then
  begin
    { Full: the oldest gives way. }
    Slot := 0;
    for Index := 1 to TransmitReportSlots - 1 do
      if Device^.Reports.Slots[Index].Due < Device^.Reports.Slots[Slot].Due then
        Slot := Index;
    Inc(Device^.Reports.Purged);
  end;
  Device^.Reports.Slots[Slot].InUse := True;
  Device^.Reports.Slots[Slot].Sequence := Sequence;
  Device^.Reports.Slots[Slot].Due := ClockNanoseconds + PurgeNanoseconds;
  Device^.Reports.PurgeDue := Device^.Reports.Slots[Slot].Due;
  ReleaseSpinLock(Device^.Reports.Lock, Previous);
  Info.SoftwareDefine := Sequence;
  Info.Report := True;
end;

procedure HandleTransmitReport(Device: PAcDevice; Payload: PByte; Length: Integer; Version1: Boolean);
var
  Previous: TPriorityLevel;
  Sequence: Byte;
  Acked: Boolean;
  Index: Integer;
begin
  if not ParseTransmitReport(Payload, Length, Version1, Sequence, Acked) then
    Exit;
  Previous := AcquireSpinLock(Device^.Reports.Lock);
  for Index := 0 to TransmitReportSlots - 1 do
    if Device^.Reports.Slots[Index].InUse and (Device^.Reports.Slots[Index].Sequence = Sequence) then
    begin
      Device^.Reports.Slots[Index].InUse := False;
      Device^.Reports.LastSequence := Sequence;
      Device^.Reports.LastAcked := Acked;
      Inc(Device^.Reports.LastCount);
      if Acked then
        Inc(Device^.Reports.Acked)
      else
        Inc(Device^.Reports.Failed);
      Break;
    end;
  ReleaseSpinLock(Device^.Reports.Lock, Previous);
end;

procedure PurgeTransmitReports(Device: PAcDevice);
var
  Previous: TPriorityLevel;
  Index, Count: Integer;
begin
  if (Device^.Reports.PurgeDue = 0) or (ClockNanoseconds < Device^.Reports.PurgeDue) then
    Exit;
  Count := 0;
  Previous := AcquireSpinLock(Device^.Reports.Lock);
  Device^.Reports.PurgeDue := 0;
  for Index := 0 to TransmitReportSlots - 1 do
    if Device^.Reports.Slots[Index].InUse then
    begin
      Device^.Reports.Slots[Index].InUse := False;
      Inc(Count);
    end;
  Inc(Device^.Reports.Purged, Count);
  ReleaseSpinLock(Device^.Reports.Lock, Previous);
  if Count > 0 then
    SayLine(Device, 'failed to get tx report from firmware');
end;

function TransmitReported(Device: PAcDevice; Sequence: Byte; out Acked: Boolean): Boolean;
var
  Previous: TPriorityLevel;
  Index: Integer;
begin
  Previous := AcquireSpinLock(Device^.Reports.Lock);
  Result := True;
  for Index := 0 to TransmitReportSlots - 1 do
    if Device^.Reports.Slots[Index].InUse and (Device^.Reports.Slots[Index].Sequence = Sequence) then
      Result := False;
  Acked := Result and (Device^.Reports.LastSequence = Sequence) and Device^.Reports.LastAcked;
  ReleaseSpinLock(Device^.Reports.Lock, Previous);
end;

end.
