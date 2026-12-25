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
  The chip's reset, mt76's system error recovery for the MT7921 and
  MT7922: what mt792x_reset asks for (a command not answered, a failed
  driver or firmware own) is reported to the device's 'chip' health
  reporter, whose recovery is mt7921_mac_reset_work: the 802.11 layer's
  calls held off (the wireless lock), up to ten tries of
  mt7921e_mac_reset - the chip the driver's, its interrupts off, the
  commands waiting stopped (MT76_MCU_RESET), the WFSYS reset and the
  WFDMA rebuilt (mt792x_wpdma_reset with force), the interrupts back,
  then the firmware run again with the bring-up's commands
  (mt7921_run_firmware, mt7921_mcu_set_eeprom, mt7921_mac_init,
  __mt7921_start) - then a scan in flight ended as aborted and the
  connection given up so the 802.11 layer joins again
  (mt7921_vif_connect_iter's ieee80211_disconnect). A reset that fails
  ten times is the reporter's failed recovery: the device's recovery
  ladder restarts the driver around a reset of the function. The
  reporter's grace period keeps a chip that keeps failing from being
  reset in a loop (devlink's graceful_period; mt76 has none).
}
unit MediatekWireless.Reset;

{$mode objfpc}

interface

uses
  MediatekWireless.Adapter;

{ After the bring-up (hw_init_done): the reporter registered, the
  device's reset requests go to it. Passive level. }
procedure StartMediatekChipReset(Adapter: PMediatekAdapter; Node: Pointer);
{ The driver's stop, first: no reset runs after this returns. Passive
  level. }
procedure StopMediatekChipReset(Adapter: PMediatekAdapter);
{ mt792x_reset's conditions: the bring-up done, no reset running, not
  suspended, not being removed. }
function MediatekResetWanted(Initialized, FullReset, Suspended, Removed: Boolean): Boolean;

implementation

uses
  Kernel.Mutex,
  Kernel.Events,
  Io.DeviceNodes,
  Io.TextBuffers,
  Io.HealthReporters,
  Wireless.Devices,
  MediatekWireless.Device,
  MediatekWireless.BringUp,
  MediatekWireless.BlockAck,
  MediatekWireless.PowerManagement,
  Runtime.Text,
  Debug.Output;

const
  { mt7921_mac_reset_work's tries. }
  ResetTries = 10;
  { The least time between two resets the reporter starts by itself. }
  ResetGraceMilliseconds = 10000;

function MediatekResetWanted(Initialized, FullReset, Suspended, Removed: Boolean): Boolean;
begin
  Result := Initialized and not FullReset and not Suspended and not Removed;
end;

{ mt792x_reset: the device's request. }
procedure RequestReset(Context: Pointer; Text: PChar);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  if (Adapter^.ChipReporter = nil) or
     not MediatekResetWanted(Adapter^.Running, Adapter^.FullReset, Adapter^.Suspended, Adapter^.Stopping) then
    Exit;
  ReportHealth(PHealthReporter(Adapter^.ChipReporter), Text);
end;

{ mt7921e_mac_reset; the wireless lock held. }
function ResetChip(Adapter: PMediatekAdapter): Boolean;
var
  Device: PMediatekDevice;
begin
  Device := @Adapter^.Device;
  { mt792xe_mcu_drv_pmctrl. }
  WakeMediatekAdapter(Adapter);
  { The interrupts off; MT76_MCU_RESET: the command waiting ends, no
    other is sent. }
  WriteChip(Device, HostInterruptEnable, 0);
  WriteChip(Device, PcieMacInterruptEnable, 0);
  Device^.McuResetting := True;
  SignalEvent(Device^.AnswerDone);
  { mt792x_wpdma_reset(force): the rings emptied (their tokens put back),
    the WFSYS reset, the WFDMA set up again - with the interrupts back
    (MT_INT_MCU_CMD with the rings' and MT_PCIE_MAC_INT_ENABLE). }
  Result := ResetDma(Device);
  Device^.McuResetting := False;
  if not Result then
    Exit;
  { mt7921e_driver_own, mt7921_run_firmware, mt7921_mcu_set_eeprom,
    mt7921_mac_init, __mt7921_start: the bring-up's own. }
  Adapter^.Running := False;
  Result := BringUpAdapter(Adapter);
end;

{ The reporter's recovery: mt7921_mac_reset_work. }
function RecoverChip(Node: PDeviceNode; Context: Pointer; Why: PChar): Boolean;
var
  Adapter: PMediatekAdapter;
  Attempt: Integer;
  WasConnected, WasScanning: Boolean;
begin
  Adapter := PMediatekAdapter(Context);
  Result := False;
  if Adapter^.Stopping or Adapter^.Suspended then
    Exit;
  SayDevice(@Adapter^.Device, 'chip reset (');
  DebugWrite(Why);
  DebugWrite(')');
  SayEnd;
  { MT76_RESET, hw_full_reset, ieee80211_stop_queues. }
  AcquireMutex(WirelessLock);
  Adapter^.FullReset := True;
  WasConnected := Adapter^.Joined;
  WasScanning := Adapter^.ScanRunning;
  for Attempt := 1 to ResetTries do
  begin
    if Adapter^.Stopping then
      Break;
    Result := ResetChip(Adapter);
    if Result then
      Break;
  end;
  Inc(Adapter^.Resets);
  { What the firmware knew is gone: the station, its keys and block-ack
    sessions; a scan in flight is ended aborted. }
  EndMediatekBlockAckSessions(Adapter);
  Adapter^.Joined := False;
  Adapter^.Associated := False;
  Adapter^.PairwiseKey := False;
  Adapter^.HaveCcmpKey := False;
  Adapter^.RocActive := False;
  if WasScanning then
  begin
    Adapter^.ScanRunning := False;
    if Adapter^.Wireless <> nil then
      WirelessScanFinished(Adapter^.Wireless, True);
  end;
  Adapter^.FullReset := False;
  ReleaseMutex(WirelessLock);
  if not Result then
  begin
    SayDevice(@Adapter^.Device, 'chip reset failed');
    SayEnd;
    Exit;
  end;
  { mt7921_vif_connect_iter: the connection is joined again. }
  if WasConnected and (Adapter^.Wireless <> nil) then
    WirelessConnectionLost(Adapter^.Wireless);
  SayDevice(@Adapter^.Device, 'chip reset done');
  SayEnd;
end;

procedure DiagnoseChip(Node: PDeviceNode; Context: Pointer; Text: PChar; Capacity: PtrUInt);
var
  Adapter: PMediatekAdapter;
  Number: TNumberText;
begin
  Adapter := PMediatekAdapter(Context);
  CopyText(Text, 'resets ', Capacity);
  AppendText(Text, Capacity, FormatDecimal(Adapter^.Resets, Number));
  AppendText(Text, Capacity, ', MCU commands not answered ');
  AppendText(Text, Capacity, FormatDecimal(LongWord(Adapter^.Device.McuTimeouts), Number));
  if Adapter^.FullReset then
    AppendText(Text, Capacity, ', resetting');
end;

const
  ChipReporterDescription: THealthReporterDescription = (Name: 'chip'; Diagnose: @DiagnoseChip; Dump: nil;
    Recover: @RecoverChip; GraceMilliseconds: ResetGraceMilliseconds; BurstMilliseconds: 0);

procedure StartMediatekChipReset(Adapter: PMediatekAdapter; Node: Pointer);
begin
  Adapter^.Node := Node;
  if Adapter^.ChipReporter = nil then
    Adapter^.ChipReporter := RegisterHealthReporter(PDeviceNode(Node), ChipReporterDescription, Adapter);
  Adapter^.Device.ResetRequest := @RequestReset;
end;

procedure StopMediatekChipReset(Adapter: PMediatekAdapter);
begin
  Adapter^.Device.ResetRequest := nil;
  if Adapter^.ChipReporter <> nil then
    UnregisterHealthReporter(PHealthReporter(Adapter^.ChipReporter));
  Adapter^.ChipReporter := nil;
end;

end.
