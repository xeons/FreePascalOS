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
  The driver of Qualcomm Atheros QCA6174, QCA6164 and QCA9377 Wi-Fi
  adapters (ath10k's PCI chips with TLV firmware), by device ID. The
  probe as ath10k_pci_probe does it (BAR 0, 32-bit DMA, the interrupt,
  the chip reset, SOC_CHIP_ID); then a thread does ath10k_core_probe_fw
  and ath10k_start: power up, BMI target information, firmware and
  board files, the board id from OTP, ath10k_core_start, the radio, the
  station vdev, and registers the adapter with the 802.11 layer.

  Options: ath10k.disable leaves the adapters alone; ath10k.stage=N
  stops after stage N (1 the probe, 2 the BMI download, 3 the WMI
  service ready, 4 the services and HTT up but no adapter registered).

  Stopping (restart, rebind, unbind) follows ath10k_pci_remove: the
  bring-up thread and the worker it becomes end (a firmware request
  still held is withdrawn), ath10k_core_unregister's
  ath10k_mac_unregister before HTC and HIF stop ("we must unregister
  from mac80211 before we stop HTC and HIF"): the adapter leaves the
  802.11 layer, then ath10k_stop's ath10k_halt as system sleep does it
  (the scan aborted, the vdev deleted, the peers forgotten,
  ath10k_core_stop with the pdev suspend, hif_stop's warm reset), then
  ath10k_pci_free_irq; the removal frees the pipes, the HTT rings and
  the firmware and board files and unmaps BAR 0 (AtherosWireless.Teardown).
}
unit Drivers.AtherosWireless;

{$mode objfpc}
{$pointermath on}

interface

procedure RegisterAtherosWirelessDriver;

implementation

uses
  AtherosWireless.Bytes,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.Clock,
  Io.Pci,
  Io.Dma,
  Io.NodeDma,
  Processes.Thread,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Io.PowerManagement,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  AtherosWireless.Types,
  AtherosWireless.Registers,
  AtherosWireless.FirmwareFile,
  AtherosWireless.Regulatory,
  AtherosWireless.Capabilities,
  AtherosWireless.Device,
  AtherosWireless.Pipes,
  AtherosWireless.Bmi,
  AtherosWireless.Htc,
  AtherosWireless.HttReceiveRing,
  AtherosWireless.HttTransmit,
  AtherosWireless.Service,
  AtherosWireless.Boot,
  AtherosWireless.FirmwareFetch,
  AtherosWireless.CoreStart,
  AtherosWireless.Channels,
  AtherosWireless.Scan,
  AtherosWireless.Station,
  AtherosWireless.Transmit,
  AtherosWireless.Restart,
  AtherosWireless.Teardown,
  AtherosWireless.Worker,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Wireless.AdapterRemoval;

const
  AtherosVendorId = $168C;
  { The ciphers the 802.11 layer may use (suite numbers): CCMP in the
    firmware, BIP-CMAC in software. }
  OfferedCiphers = (1 shl 4) or (1 shl 6);
  ErrorNoDevice = -19;

function StageOption: Integer;
var
  Value: array[0..7] of Char;
begin
  Result := StageFull;
  if GetKernelOptionValue('ath10k.stage', @Value[0], SizeOf(Value)) and (Value[0] in ['1'..'9']) then
    Result := Ord(Value[0]) - Ord('0');
end;

procedure FillAdapterCapabilities(Device: PAtherosDevice);
var
  Caps: PWirelessCapabilities;
  Mfp: Boolean;
  Index: Integer;
const
  Rates24: array[0..11] of Byte = (2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108);
  Rates5: array[0..7] of Byte = (12, 18, 24, 36, 48, 72, 96, 108);
begin
  Caps := @Device^.Capabilities;
  { ATH10K_FW_FEATURE_MFP_SUPPORT: the peer's WMI_PEER_PMF flag only. }
  Mfp := HasFeature(Device^.Firmware, FeatureManagementFrameProtection);
  BuildOwnCapabilities(Device^.HtCapabilities, Device^.VhtCapabilities, Device^.RfChains, Device^.ChainMask, Mfp,
    Device^.Own);
  BuildCapabilityElements(Device^.Own, Caps^.Bands[1].ChannelCount > 0, Device^.Capabilities);
  if Caps^.Bands[0].ChannelCount > 0 then
  begin
    Caps^.Bands[0].RateCount := Length(Rates24);
    for Index := 0 to High(Rates24) do
      Caps^.Bands[0].Rates[Index] := Rates24[Index];
  end;
  if Caps^.Bands[1].ChannelCount > 0 then
  begin
    Caps^.Bands[1].RateCount := Length(Rates5);
    for Index := 0 to High(Rates5) do
      Caps^.Bands[1].Rates[Index] := Rates5[Index];
  end;
  Caps^.Flags := Caps^.Flags or CapabilityReportsBeaconLoss or CapabilityScanWhileAssociated;
  { ath10k_mac_register sets IEEE80211_HW_MFP_CAPABLE whatever the
    firmware: unicast robust frames are CCMP in hardware with the header
    mac80211 makes (IEEE80211_KEY_FLAG_GENERATE_IV_MGMT), BIP is in
    software, SAE is the supplicant's. }
  Caps^.Flags := Caps^.Flags or CapabilityProtectedManagement or CapabilitySae;
  Caps^.Ciphers := OfferedCiphers;
  Caps^.MaximumScanSsids := MaximumScanSsids;
  Move(Device^.Firmware.Version[0], Caps^.FirmwareVersion[0], SizeOf(Caps^.FirmwareVersion) - 1);
  Caps^.FirmwareVersion[High(Caps^.FirmwareVersion)] := #0;
end;

procedure RegisterAdapter(Device: PAtherosDevice);
var
  Routines: TWirelessDriverRoutines;
  Address: TWirelessAddress;
begin
  FillChar(Routines, SizeOf(Routines), 0);
  Routines.StartScan := @AtherosStartScan;
  Routines.StopScan := @AtherosStopScan;
  Routines.Join := @AtherosJoin;
  Routines.Leave := @AtherosLeave;
  Routines.Associated := @AtherosAssociated;
  Routines.PortAuthorized := @AtherosPortAuthorized;
  Routines.TransmitManagement := @AtherosTransmitManagement;
  Routines.TransmitData := @AtherosTransmitData;
  Routines.SetKey := @AtherosSetKey;
  Routines.RemoveKeys := @AtherosRemoveKeys;
  Routines.SetRadio := @AtherosSetRadio;
  Routines.SetPowerSave := @AtherosSetPowerSave;
  Routines.GetLinkInfo := @AtherosGetLinkInfo;
  Move(Device^.MacAddress, Address, 6);
  Device^.Running := True;
  Device^.Wireless := RegisterWirelessAdapter(Routines, Device, Address, Device^.Chip^.Name, Device^.Capabilities);
  if Device^.Wireless = nil then
  begin
    Device^.Running := False;
    Report(Device, 'the wireless adapter could not be registered');
    Exit;
  end;
  if not Device^.HardwareRadioOn then
    WirelessRadioChanged(Device^.Wireless, True);
  if not IsAtherosWorldDomain(Device^.Regulatory) then
    WirelessRegulatoryHint(Device^.Wireless, Device^.Regulatory.Alpha2[0], Device^.Regulatory.Alpha2[1]);
end;

procedure ReportFirmware(Device: PAtherosDevice);
begin
  SayDevice(Device, Device^.Chip^.Name);
  DebugWrite(' target 0x');
  DebugWriteHex(Device^.TargetVersion, 8);
  DebugWrite(' chip_id 0x');
  DebugWriteHex(Device^.ChipId, 8);
  DebugWrite(' sub ');
  DebugWriteHex(Device^.Identity.SubsystemVendor, 4);
  DebugWrite(':');
  DebugWriteHex(Device^.Identity.SubsystemDevice, 4);
  SayEnd;
  SayDevice(Device, 'firmware ver ');
  DebugWrite(@Device^.Firmware.Version[0]);
  DebugWrite(' api ');
  DebugWriteDecimal(Device^.FirmwareApi);
  DebugWrite(' features 0x');
  DebugWriteHex(Device^.Firmware.Features, 8);
  DebugWrite(' board api ');
  DebugWriteDecimal(Device^.BoardApi);
  DebugWrite(', ');
  DebugWriteDecimal(Device^.BoardLength);
  DebugWrite(' bytes');
  SayEnd;
end;

{ The firmware fetch's wait (no system volume yet) after which the chip
  is powered up again: ours, Linux has the files at once. }
const
  FirmwareWaitResetMilliseconds = 1000;

{ ath10k_hif_power_up and ath10k_bmi_get_target_info. }
function PowerUpAndIdentify(Device: PAtherosDevice; out Version, TargetType: LongWord): Integer;
begin
  Version := 0;
  TargetType := 0;
  Result := PowerUp(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not power on hif bus: ', Result);
    Exit;
  end;
  Result := BmiGetTargetInformation(Device, Version, TargetType);
  if Result <> 0 then
    ReportNumber(Device, 'could not get target info: ', Result);
end;

{ ath10k_core_probe_fw up to the firmware's start. }
function ProbeFirmware(Device: PAtherosDevice): Integer;
var
  Version, TargetType, AgainVersion, AgainType: LongWord;
  PoweredAt, Waited: QWord;
begin
  Result := PowerUpAndIdentify(Device, Version, TargetType);
  if Result <> 0 then
    Exit;
  PoweredAt := UptimeMilliseconds;
  Device^.TargetVersion := Version;
  Device^.TargetType := TargetType;
  Device^.Chip := FindAtherosChip(Device^.Pci^.DeviceId, Version);
  if Device^.Chip = nil then
  begin
    SayDevice(Device, 'Unsupported hardware version: 0x');
    DebugWriteHex(Version, 8);
    SayEnd;
    Exit(ErrorNoDevice);
  end;
  Result := FetchFirmwareFiles(Device);
  if Result <> 0 then
    Exit;
  if Device^.Firmware.WmiOpVersion <> WmiOpVersionTlv then
  begin
    ReportNumber(Device, 'firmware is not TLV (wmi op version): ', Device^.Firmware.WmiOpVersion);
    Exit(ErrorNoDevice);
  end;
  { The files came seconds after the power-up (the system volume was
    not there yet): the target sat in its BMI loop all that time, which
    it never does under Linux. It is reset and powered up again, so the
    OTP runs on a target just out of power-up, as Linux's does; the
    saved ASPM bits back first, as hif_start would have them. }
  Waited := UptimeMilliseconds - PoweredAt;
  if Waited > FirmwareWaitResetMilliseconds then
  begin
    ReportNumber(Device, 'firmware files ready only now, powering up again; ms since the power-up: ', Waited);
    RestoreLinkPowerManagement(Device);
    Result := PowerUpAndIdentify(Device, AgainVersion, AgainType);
    if Result <> 0 then
      Exit;
    if AgainVersion <> Version then
    begin
      ReportNumber(Device, 'the target version changed after the power-up: ', AgainVersion);
      Exit(ErrorNoDevice);
    end;
  end;
  Result := ReadBoardIdFromOtp(Device);
  if (Result <> 0) and (Result <> -95) then
  begin
    ReportNumber(Device, 'failed to get board id from otp: ', Result);
    Exit;
  end;
  CheckSmbiosVariant(Device);
  Result := FetchBoardFile(Device);
  if Result <> 0 then
    Exit;
  ReportFirmware(Device);
  Result := StartCore(Device);
  if Result <> 0 then
    ReportNumber(Device, 'could not init core: ', Result);
end;

procedure RunBringUp(Context: Pointer);
var
  Device: PAtherosDevice;
  Status: Integer;
begin
  Device := PAtherosDevice(Context);
  Status := ProbeFirmware(Device);
  if Status <> 0 then
  begin
    StopServicing(Device);
    Exit;
  end;
  if Device^.Stage <= StageFirmware then
  begin
    Report(Device, 'stopped before the WMI init (ath10k.stage)');
    Exit;
  end;
  if not InitializeAtherosRegulatory(Word(Device^.EepromRegulatoryDomain), Device^.Regulatory) then
  begin
    ReportNumber(Device, 'failed to initialise regulatory, eeprom domain 0x', Device^.EepromRegulatoryDomain);
    StopServicing(Device);
    Exit;
  end;
  FillBands(Device);
  Status := StartRadio(Device);
  if Status = 0 then
    Status := AddStationInterface(Device);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'could not start the radio: ', Status);
    StopServicing(Device);
    Exit;
  end;
  FillAdapterCapabilities(Device);
  SayDevice(Device, 'up, address ');
  DebugWriteHex(Device^.MacAddress[0], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.MacAddress[1], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.MacAddress[2], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.MacAddress[3], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.MacAddress[4], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.MacAddress[5], 2);
  DebugWrite(', ');
  DebugWriteDecimal(Device^.Capabilities.Bands[0].ChannelCount + Device^.Capabilities.Bands[1].ChannelCount);
  DebugWrite(' channels, htt ');
  DebugWriteDecimal(Device^.HttMajor);
  DebugWrite('.');
  DebugWriteDecimal(Device^.HttMinor);
  if Device^.MessageInterrupt then
    DebugWrite(', MSI')
  else if Device^.LineInterrupt then
    DebugWrite(', INTx')
  else
    DebugWrite(', polled');
  SayEnd;
  if Device^.Stage <= StageServices then
  begin
    Report(Device, 'stopped before registering (ath10k.stage)');
    Exit;
  end;
  if Device^.Stopping then
    Exit;
  RegisterAdapter(Device);
  if Device^.Running then
    RunAtherosWorker(Device);
end;

{ The bring-up thread, the worker after it: it ends as the kernel's
  before it says so (a driver's stop waits for that). }
procedure BringUp(Context: Pointer);
begin
  RunBringUp(Context);
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(PAtherosDevice(Context)^.ThreadEnded);
end;

{ ath10k_pci_claim and the rest of ath10k_pci_probe. }
function StartAdapter(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Device: PAtherosDevice;
  Bar: TPciBar;
  Status: Integer;
begin
  Result := False;
  Device := AllocateZeroedKernelMemory(SizeOf(TAtherosDevice));
  if Device = nil then
    Exit;
  Device^.Pci := Pci;
  Device^.Node := Node;
  Device^.Stage := StageOption;
  InitializeEvent(Device^.ThreadEnded, EventKindNotification, False);
  Node^.DriverContext := Device;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort or (Bar.SizeInBytes = 0) then
  begin
    Report(Device, 'failed to map BAR 0');
    Exit;
  end;
  GetPciFunctionDmaAttributes(Pci, Device^.Dma);
  { The target's copy engines address 32 bits only. }
  LimitDmaBusAddresses(Device^.Dma, QWord($100000000));
  PciEnableDevice(Pci, True);
  Device^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  if Device^.Registers = nil then
  begin
    Report(Device, 'failed to iomap BAR 0');
    Exit;
  end;
  Device^.RegistersBytes := Bar.SizeInBytes;
  Device^.PipeReceived := @HtcReceive;
  InitializeAtherosDevice(Device);
  { System sleep without WoW (mac80211's ath10k_stop and ath10k_start;
    ath10k_pci_suspend and ath10k_pci_resume). }
  RegisterPowerHandler('ath10k', PowerStageDevices, @SuspendAtheros, @ResumeAtheros, Device);
  if not AllocatePipes(Device) or not AllocateHttReceive(Device) or not AllocateHttTransmit(Device) then
  begin
    Report(Device, 'out of memory for the copy engines and HTT');
    Exit;
  end;
  ForceWake(Device);
  DeinitializePipes(Device);
  DisableInterrupts(Device);
  if ConnectAtherosInterrupt(Device) = InterruptNone then
    Report(Device, 'no interrupt; polled');
  Status := ResetChip(Device);
  if Status <> 0 then
  begin
    ReportNumber(Device, 'failed to reset chip: ', Status);
    Exit;
  end;
  Device^.ChipId := ReadSoc(Device, SocChipIdAddress);
  if Device^.ChipId = $FFFFFFFF then
  begin
    Report(Device, 'failed to read chip id (device gone?)');
    Exit;
  end;
  if not AtherosChipSupported(Pci^.DeviceId, Device^.ChipId) then
  begin
    SayDevice(Device, 'device ');
    DebugWriteHex(Pci^.DeviceId, 4);
    DebugWrite(' with chip_id 0x');
    DebugWriteHex(Device^.ChipId, 8);
    DebugWrite(' isn''t supported');
    SayEnd;
    Exit;
  end;
  SayDevice(Device, 'chip_id 0x');
  DebugWriteHex(Device^.ChipId, 8);
  DebugWrite(' (revision ');
  DebugWriteDecimal((Device^.ChipId and SocChipIdRevisionMask) shr SocChipIdRevisionShift);
  DebugWrite('), BAR 0 ');
  DebugWriteDecimal(Bar.SizeInBytes div 1024);
  DebugWrite(' KiB');
  SayEnd;
  Result := True;
  if Device^.Stage <= StageProbe then
  begin
    Report(Device, 'stopped after the probe (ath10k.stage)');
    Exit;
  end;
  Device^.ThreadRunning := CreateSystemThread(@BringUp, Device, 12, 'ath10k', False) <> nil;
  if not Device^.ThreadRunning then
  begin
    Report(Device, 'could not start the bring-up thread');
    Result := False;
  end;
end;

{ --- Stopping ---------------------------------------------------------------------- }

const
  ThreadEndMilliseconds = 7000;

function StopAtherosWirelessDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Device: PAtherosDevice;
begin
  Result := True;
  Device := PAtherosDevice(Node^.DriverContext);
  if Device = nil then
    Exit;
  { cancel_work_sync(&ar->register_work): the bring-up and the worker
    end first. }
  Device^.Stopping := True;
  SignalEvent(Device^.WorkEvent);
  if Device^.ThreadRunning and
    (WaitForEventWithOptions(Device^.ThreadEnded, ThreadEndMilliseconds, False) <> WaitSignaled) then
  begin
    Report(Device, 'the bring-up did not end; not stopped');
    Exit(False);
  end;
  Device^.ThreadRunning := False;
  { ath10k_mac_unregister. }
  if Device^.Wireless <> nil then
    UnregisterWirelessAdapter(Device^.Wireless);
  Device^.Wireless := nil;
  { Its drv_stop: ath10k_stop (ath10k_halt), as ieee80211_suspend has it
    without WoW (AtherosWireless.Restart's SuspendAtheros). }
  AcquireMutex(Device^.ConfigurationMutex);
  HaltAtheros(Device);
  Device^.Running := False;
  ReleaseMutex(Device^.ConfigurationMutex);
  { ath10k_pci_free_irq, ath10k_pci_deinit_irq. }
  DisconnectAtherosInterrupt(Device);
  Report(Device, 'stopped');
end;

procedure RemoveAtherosWirelessDevice(Node: PDeviceNode);
var
  Device: PAtherosDevice;
begin
  Device := PAtherosDevice(Node^.DriverContext);
  if Device = nil then
    Exit;
  FreeAtherosMemory(Device);
  FreeAtherosFirmwareFiles(Device);
  if Device^.Registers <> nil then
    UnmapDeviceMemory(Device^.Registers, Device^.RegistersBytes);
  Device^.Registers := nil;
  Node^.DriverContext := nil;
  FreeKernelMemory(Device);
end;

var
  AtherosWirelessMatches: array[0..3] of TDeviceMatch;
  AtherosWirelessDescription: TDriverDescription;

function StartAtherosWirelessDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if KernelOptionIsSet('ath10k.disable') then
  begin
    DebugBeginMessage;
    DebugWriteTag('ath10k');
    DebugWrite('168c:');
    DebugWriteHex(Pci^.DeviceId, 4);
    DebugWriteLine(' left alone (ath10k.disable)');
    DebugEndMessage;
    SetNodeReason(Node, 'left alone (ath10k.disable)');
    Exit(DeviceStartDeclined);
  end;
  if StartAdapter(Node, Pci) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

procedure RegisterAtherosWirelessDriver;
begin
  AtherosWirelessMatches[0] := PciDeviceMatch(AtherosVendorId, Qca6174DeviceId, nil);
  AtherosWirelessMatches[1] := PciDeviceMatch(AtherosVendorId, Qca6164DeviceId, nil);
  AtherosWirelessMatches[2] := PciDeviceMatch(AtherosVendorId, Qca9377DeviceId, nil);
  AtherosWirelessMatches[3] := EndOfMatches;
  RegisterPciDriver(AtherosWirelessDescription, 'ath10k', @AtherosWirelessMatches[0], DeviceServiceIoSystem,
    @StartAtherosWirelessDevice);
  AtherosWirelessDescription.StopDevice := @StopAtherosWirelessDevice;
  AtherosWirelessDescription.RemoveDevice := @RemoveAtherosWirelessDevice;
end;

end.
