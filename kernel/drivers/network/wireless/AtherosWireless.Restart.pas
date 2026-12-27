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
  The device stopped and started again (core.c, mac.c, pci.c):
  ath10k_core_restart after a firmware crash or ath10k_core_start_recovery
  (the receive ring lost its way), and system sleep without WoW, where
  mac80211 takes the interface down (ath10k_bss_disassoc,
  ath10k_remove_interface, ath10k_stop) and up again on resume
  (ath10k_start, ath10k_add_interface).

  ath10k_halt and ath10k_core_stop: the scan finished, the peers gone,
  the pdev suspend (WMI_PDEV_SUSPEND_AND_DISABLE_INTR, 1 s for HTC's
  SEND_SUSPEND_COMPLETE) unless restarting, then ath10k_pci_hif_stop (the
  interrupts off, the deferred routine synchronised, the warm reset that
  stops the target's DMA, the transmit slots freed). ath10k_start's
  hif_power_up and core_start, the pdev parameters, then the station's
  vdev as ath10k_add_interface makes it.

  ATH10K_STATE_RESTARTED: a crash or failure while restarting wedges the
  device (ATH10K_STATE_WEDGED, "device is wedged, will not restart");
  Linux has no other limit. The 802.11 layer hears WirelessFirmwareFailed
  at the crash and WirelessFirmwareRecovered once the firmware runs
  again (mac80211's ieee80211_restart_hw then reconnects the same way).
  Passive level, from the worker or the power handlers.
}
unit AtherosWireless.Restart;

{$mode objfpc}

interface

uses
  AtherosWireless.Types;

{ The worker's WorkCrashed (Crashed: the dump first) and WorkRecovery. }
procedure RecoverDevice(Device: PAtherosDevice; Crashed: Boolean);
{ mac80211's interface taken down and ath10k_stop (ath10k_halt), for
  system sleep and the driver's stop: the scan aborted, the vdev
  deleted, the peers forgotten, ath10k_core_stop with the pdev suspend.
  The configuration mutex held; True if the device was running. }
function HaltAtheros(Device: PAtherosDevice): Boolean;
{ The worker's WorkResume. }
procedure StartAfterResume(Device: PAtherosDevice);
{ The power handlers (Io.PowerManagement). }
procedure SuspendAtheros(Context: Pointer);
procedure ResumeAtheros(Context: Pointer);

implementation

uses
  AtherosWireless.Bytes,
  Kernel.SpinLock,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Timers,
  Io.Pci,
  Wireless.Devices,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.Wmi,
  AtherosWireless.Device,
  AtherosWireless.Boot,
  AtherosWireless.Pipes,
  AtherosWireless.Service,
  AtherosWireless.CoreStart,
  AtherosWireless.Commands,
  AtherosWireless.HttTransmit,
  AtherosWireless.Scan,
  AtherosWireless.StationEvents,
  AtherosWireless.Station,
  Io.DeviceNodes,
  Io.RecoveryPolicy,
  Io.DeviceRecovery;

const
  { WMI_PDEV_SUSPEND_AND_DISABLE_INTR; ath10k_wait_for_suspend's 1 * HZ. }
  PdevSuspendAndDisableInterrupts = 1;
  TargetSuspendMilliseconds = 1000;
  { The PCI configuration register ath10k_pci_resume puts right again
    (RETRY_TIMEOUT in its second byte). }
  RetryTimeoutConfiguration = $40;

{ ath10k_core_restart's completions and wake-ups. }
procedure ReleaseWaiters(Device: PAtherosDevice);
begin
  SignalEvent(Device^.ScanStarted);
  SignalEvent(Device^.ScanCompleted);
  SignalEvent(Device^.InstallKeyDone);
  SignalEvent(Device^.VdevSetupDone);
  SignalEvent(Device^.VdevDeleteDone);
  SignalEvent(Device^.CreditsReturned);
  SignalEvent(Device^.PeerMapped);
  SignalEvent(Device^.PeerDeleteDone);
  SignalEvent(Device^.BarrierDone);
end;

{ ath10k_halt without the firmware (ath10k_scan_finish,
  ath10k_peer_cleanup_all, the vif's state as mac80211 restarts it). }
procedure ForgetStation(Device: PAtherosDevice);
var
  PreviousLevel: TPriorityLevel;
begin
  Device^.ScanNextBand := -1;
  FinishScan(Device);
  CancelTimer(Device^.ScanTimer);
  CancelTimer(Device^.ConnectionLossTimer);
  Device^.ConnectionLossPending := False;
  PreviousLevel := AcquireSpinLock(Device^.PeerLock);
  FillChar(Device^.Peers, SizeOf(Device^.Peers), 0);
  ReleaseSpinLock(Device^.PeerLock, PreviousLevel);
  Device^.VdevCreated := False;
  Device^.VdevStarted := False;
  Device^.VdevUp := False;
  Device^.BssPeer := False;
  Device^.PairwiseKey := False;
  Device^.Authorized := False;
  Device^.UseManagementProtection := False;
  FillChar(Device^.KeyInstalled, SizeOf(Device^.KeyInstalled), 0);
  Device^.TransmitPaused := 0;
  Device^.UseCtsProtection := False;
  Device^.ShortPreamble := False;
  Device^.ShortSlot := False;
  Device^.TransmitPower := 0;
end;

{ ath10k_core_stop: TrySuspend for a stop that is not a restart. The
  configuration mutex held. }
procedure StopCore(Device: PAtherosDevice; TrySuspend: Boolean);
var
  Buffer: PByte;
  Status: Integer;
  PreviousLevel: TPriorityLevel;
begin
  if TrySuspend then
  begin
    { ath10k_wait_for_suspend. }
    ResetEvent(Device^.TargetSuspended);
    Buffer := WmiBegin(Device);
    Status := WmiSend(Device, WmiPdevSuspendCommand, BuildPdevSuspend(Buffer, PdevSuspendAndDisableInterrupts));
    if Status <> 0 then
      ReportNumber(Device, 'could not suspend target: ', Status)
    else if not WaitForSignal(Device^.TargetSuspended, TargetSuspendMilliseconds) then
      Report(Device, 'suspend timed out - target pause event never came');
  end;
  { ath10k_pci_hif_stop: no interrupt, the deferred routine out of the
    way (ath10k_pci_irq_sync, napi_synchronize), the warm reset. }
  StopServicing(Device);
  Device^.Started := False;
  PreviousLevel := AcquireSpinLock(Device^.ServiceLock);
  ReleaseSpinLock(Device^.ServiceLock, PreviousLevel);
  WarmReset(Device);
  DisableInterrupts(Device);
  { ath10k_htt_tx_stop, ath10k_wmi_detach: nothing in flight any more. }
  ResetHttTransmit(Device);
  Device^.WmiEndpoint := -1;
  Device^.HttEndpoint := -1;
  ResetEvent(Device^.ServiceReadyDone);
end;

{ ath10k_start (hif_power_up, core_start, the pdev parameters) and
  ath10k_add_interface. The configuration mutex held. }
function StartAgain(Device: PAtherosDevice): Integer;
begin
  Device^.Crashed := False;
  Device^.Stopped := False;
  Result := PowerUp(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'Could not init hif: ', Result);
    Exit;
  end;
  Result := StartCore(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'Could not init core: ', Result);
    Exit;
  end;
  Result := StartRadio(Device);
  if Result = 0 then
    Result := AddStationInterface(Device);
  if Result = 0 then
    { ath10k_add_interface's ath10k_mac_vif_setup_ps (the vdev not
      started: power save forced on). }
    Result := SetupPowerSave(Device);
  if Result = 0 then
    Device^.Running := True;
end;

{ The device given up: what is left of it stopped. }
procedure Wedge(Device: PAtherosDevice);
begin
  Device^.Wedged := True;
  Device^.Running := False;
  StopServicing(Device);
  Report(Device, 'device is wedged, will not restart');
  { Linux stops here; the device's recovery (Io.DeviceRecovery) restarts
    the driver around a reset of its function. }
  ReportDeviceFailure(PDeviceNode(Device^.Node), DeviceFailureDeviceError, 'the device is wedged');
end;

procedure RecoverDevice(Device: PAtherosDevice; Crashed: Boolean);
var
  Status: Integer;
begin
  { Not under the configuration mutex: its holder may be waiting for
    what the crash releases. }
  if Crashed then
    ReportFirmwareCrash(Device)
  else
  begin
    Device^.Crashed := True;
    StopServicing(Device);
  end;
  Device^.Running := False;
  ReleaseWaiters(Device);
  if Device^.Wireless <> nil then
    WirelessFirmwareFailed(Device^.Wireless);
  AcquireMutex(Device^.ConfigurationMutex);
  if Device^.Wedged or Device^.Suspended then
  begin
    ReleaseMutex(Device^.ConfigurationMutex);
    Exit;
  end;
  if Device^.Restarting then
  begin
    Wedge(Device);
    ReleaseMutex(Device^.ConfigurationMutex);
    Exit;
  end;
  Device^.Restarting := True;
  ForgetStation(Device);
  StopCore(Device, False);
  Status := StartAgain(Device);
  Device^.Restarting := False;
  if Status <> 0 then
    Wedge(Device)
  else
  begin
    Inc(Device^.Restarts);
    ReportNumber(Device, 'firmware restarted, restart ', Device^.Restarts);
  end;
  ReleaseMutex(Device^.ConfigurationMutex);
  if (Status = 0) and (Device^.Wireless <> nil) then
    WirelessFirmwareRecovered(Device^.Wireless);
end;

function HaltAtheros(Device: PAtherosDevice): Boolean;
var
  Status: Integer;
begin
  Result := Device^.Running and not Device^.Crashed and not Device^.Wedged;
  if not Result then
    Exit;
  Device^.Running := False;
  Device^.ScanNextBand := -1;
  AbortScan(Device);
  if Device^.VdevCreated then
  begin
    Status := DeleteVdev(Device, Device^.VdevId);
    if Status <> 0 then
      ReportNumber(Device, 'failed to delete WMI vdev: ', Status);
    Device^.VdevCreated := False;
  end;
  ForgetStation(Device);
  StopCore(Device, True);
end;

procedure SuspendAtheros(Context: Pointer);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Context);
  if not Device^.WorkerStarted then
    Exit;
  if Device^.Wireless <> nil then
    WirelessConnectionLost(Device^.Wireless);
  { ieee80211_suspend without WoW: the connection and the interface
    gone (ath10k_bss_disassoc, the peer, the vdev stopped, then
    ath10k_remove_interface), then ath10k_stop. }
  AtherosLeave(Device);
  AcquireMutex(Device^.ConfigurationMutex);
  { ath10k_pci_suspend's sleep: the chip is kept awake (no pci_ps). }
  if HaltAtheros(Device) then
    Device^.Suspended := True;
  ReleaseMutex(Device^.ConfigurationMutex);
end;

procedure ResumeAtheros(Context: Pointer);
var
  Device: PAtherosDevice;
  Value: LongWord;
begin
  Device := PAtherosDevice(Context);
  if not Device^.Suspended then
    Exit;
  { ath10k_pci_resume. }
  ForceWake(Device);
  Value := PciRead32(Device^.Pci, RetryTimeoutConfiguration);
  if (Value and $0000FF00) <> 0 then
    PciWrite32(Device^.Pci, RetryTimeoutConfiguration, Value and $FFFF00FF);
  { ath10k_start is mac80211's after the devices resumed: the worker's. }
  QueueAtherosWork(Device, WorkResume);
end;

procedure StartAfterResume(Device: PAtherosDevice);
var
  Status: Integer;
begin
  AcquireMutex(Device^.ConfigurationMutex);
  if not Device^.Suspended then
  begin
    ReleaseMutex(Device^.ConfigurationMutex);
    Exit;
  end;
  Device^.Suspended := False;
  Device^.Restarting := True;
  Status := StartAgain(Device);
  Device^.Restarting := False;
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to start after resume: ', Status);
    Wedge(Device);
  end
  else
    Report(Device, 'started again after resume');
  ReleaseMutex(Device^.ConfigurationMutex);
  if (Status = 0) and (Device^.Wireless <> nil) then
    WirelessTransmitReady(Device^.Wireless);
end;

end.
