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
  Intel Wi-Fi 6/6E adapters of the AX210 family: the AX210 (8086:2725)
  and the AX211 CNVi of Alder Lake and later platforms (8086:51F0,
  51F1, 54F0, 7A70, 7AF0, 7F70).

  Probing: each function found is opened (BAR 0), its MAC and radio read
  (CSR_HW_REV, CSR_HW_RF_ID), prepared and reset for its MAC address, and
  registered with the 802.11 layer at once as wlanN (its channels come
  later, from the NVM). The firmware - intel/iwlwifi/<stem>-NN.ucode, the
  highest API from 89 down to 59 (below 77 without the MLD interface), and <stem>.pnvm - is asked for through
  Io.Firmware; when it arrives a thread ("iwlwifi") brings it up
  (IntelWireless.Operation), so the boot does not wait for it.

  The radio switch is polled every second as well as signalled; suspend
  to RAM stops the firmware and waking brings it up again (the layer
  sees the connection lost and the service joins again).

  Boot options: iwl.disable=1 (leave the adapters alone), iwl.6ghz=off,
  iwl.ht=off, iwl.vht=off, iwl.he=off, iwl.powersave=off, iwl.ap=off (no
  access point or P2P routines).

  Stopping (restart, rebind, unbind) follows iwl_pci_remove: iwl_drv_stop
  waits for the firmware's answers and the bring-up after them
  (request_firmware_complete; a request still held is withdrawn), then
  iwl_op_mode_mvm_stop: ieee80211_unregister_hw (the adapter leaves the
  802.11 layer; its drv_stop iwl_mvm_mac_stop stops the device as
  suspend does), the worker ended; the radio switch's poll stopped,
  iwl_trans_pcie_free's free_irq. The removal frees the queues, rings
  and boot copies, the image and the firmware and PNVM files, and
  unmaps BAR 0 (IntelWireless.Teardown).
}
unit Drivers.IntelWireless;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of Intel's Wi-Fi 6/6E/7 adapters (iwlwifi's MVM ones), by
  device ID; iwl.disable leaves them alone. }
procedure RegisterIntelWirelessDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Abi.SystemCalls,
  Kernel.Options,
  Kernel.DeferredCalls,
  Kernel.Timers,
  Io.Pci,
  Io.PciMessageInterrupts,
  Io.Firmware,
  Io.PowerManagement,
  Processes.Thread,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  IntelWireless.Bytes,
  IntelWireless.Registers,
  IntelWireless.Models,
  IntelWireless.FirmwareFile,
  IntelWireless.Nvm,
  IntelWireless.Transport,
  IntelWireless.Operation,
  IntelWireless.Receive,
  IntelWireless.Commands,
  IntelWireless.WakeOnWireless,
  IntelWireless.AccessPoint,
  IntelWireless.Worker,
  IntelWireless.Teardown,
  Kernel.Clock,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Wireless.AdapterRemoval,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus;

const
  RfKillPollMilliseconds = 1000;

type
  PIntelAdapter = ^TIntelAdapter;
  TIntelAdapter = record
    Device: TIntelDevice;
    RfKillTimer: TTimer;
    RfKillCall: TDeferredCall;
    { A driver's stop: no more firmware asked for or bring-up started;
      BringUpEnded is signalled when the firmware's answers and the
      bring-up after them are done. }
    Stopping: Boolean;
    BringUpEnded: TEvent;
  end;

procedure Say(Pci: PPciDevice; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('iwlwifi');
  DebugWriteHex(Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Pci^.FunctionNumber);
  DebugWrite(' 8086:');
  DebugWriteHex(Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

function OptionOff(Name: PChar): Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and ((Value[0] = 'o') and (Value[1] = 'f') or
    (Value[0] = '0'));
end;

function OptionOn(Name: PChar): Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and ((Value[0] = 'o') and (Value[1] = 'n') or
    (Value[0] = '1'));
end;

{ iwl.wowlan: on (a magic packet or the connection lost), magic,
  disconnect; off (the default) stops the firmware at suspend. }
function WakeOptionFilter: LongWord;
var
  Value: array[0..15] of Char;
begin
  Result := 0;
  if not GetKernelOptionValue('iwl.wowlan', @Value[0], SizeOf(Value)) then
    Exit;
  case Value[0] of
    'o', '1':
      if Value[1] <> 'f' then
        Result := WowlanWakeOnMagicPacket or WowlanWakeOnBeaconMiss or WowlanWakeOnLinkChange;
    'm': Result := WowlanWakeOnMagicPacket;
    'd': Result := WowlanWakeOnBeaconMiss or WowlanWakeOnLinkChange;
  end;
end;

procedure CheckRadioSwitch(Context: Pointer);
var
  Adapter: PIntelAdapter;
  Blocked: Boolean;
begin
  Adapter := PIntelAdapter(Context);
  if Adapter^.Stopping then
    Exit;
  Blocked := (ReadRegister(@Adapter^.Device.Transport, CsrGeneralControl) and GeneralControlRfKillSwitch) = 0;
  if Blocked <> Adapter^.Device.HardwareBlocked then
  begin
    Adapter^.Device.HardwareBlocked := Blocked;
    Say(Adapter^.Device.Transport.Pci, 'radio switch ');
    if Blocked then
      DebugWrite('off (hardware rfkill)')
    else
      DebugWrite('on');
    SayEnd;
    if Adapter^.Device.Wireless <> nil then
      WirelessRadioChanged(Adapter^.Device.Wireless, Blocked or Adapter^.Device.ThermalBlocked);
  end;
  { CT-kill done by the firmware: the block lifts after
    ct_kill_duration (check_exit_ctkill with the thermal handling in the
    firmware). }
  if Adapter^.Device.ThermalBlocked and (UptimeMilliseconds >= Adapter^.Device.ThermalUntil) then
  begin
    Adapter^.Device.ThermalBlocked := False;
    Say(Adapter^.Device.Transport.Pci, 'the critical temperature block ends');
    SayEnd;
    if (Adapter^.Device.Wireless <> nil) and not Blocked then
      WirelessRadioChanged(Adapter^.Device.Wireless, False);
  end;
  SetTimer(Adapter^.RfKillTimer, RfKillPollMilliseconds, Adapter^.RfKillCall);
end;

{ --- Bring-up ----------------------------------------------------------- }

{ The access point and P2P routines, on firmware with the MLD interface
  unless iwl.ap=off (IntelWireless.AccessPoint). }
procedure OfferAccessPoint(Adapter: PIntelAdapter);
var
  Device: PIntelDevice;
  Extensions: TWirelessDriverExtensions;
begin
  Device := @Adapter^.Device;
  Device^.Capabilities.Flags := Device^.Capabilities.Flags and not (CapabilityAccessPoint or CapabilityPeerToPeer);
  if OptionOff('iwl.ap') or (Device^.Wireless = nil) or not IntelDriverExtensions(Device, Extensions) then
    Exit;
  Device^.Capabilities.Flags := Device^.Capabilities.Flags or CapabilityAccessPoint;
  if Assigned(Extensions.RemainOnChannel) then
    Device^.Capabilities.Flags := Device^.Capabilities.Flags or CapabilityPeerToPeer;
  SetWirelessDriverExtensions(Device^.Wireless, Extensions);
end;

procedure BringUp(Context: Pointer);
var
  Adapter: PIntelAdapter;
  Device: PIntelDevice;
begin
  Adapter := PIntelAdapter(Context);
  Device := @Adapter^.Device;
  if BringUpFirmware(Device) then
  begin
    CopyMemory(@Device^.Capabilities.FirmwareVersion[0], @Device^.Image^.VersionText[0], 32);
    OfferAccessPoint(Adapter);
    if Device^.Wireless <> nil then
      UpdateWirelessCapabilities(Device^.Wireless, Device^.Capabilities);
    Say(Device^.Transport.Pci, 'ready: ');
    DebugWrite(Device^.Name);
    DebugWrite(', firmware ');
    DebugWrite(@Device^.Image^.VersionText[0]);
    SayEnd;
  end
  else
  begin
    Device^.Failed := True;
    if Device^.Wireless <> nil then
      WirelessFirmwareFailed(Device^.Wireless);
  end;
end;

{ The bring-up thread: it ends as the kernel's before it says so. }
procedure BringUpThread(Context: Pointer);
begin
  BringUp(Context);
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(PIntelAdapter(Context)^.BringUpEnded);
end;

procedure StartBringUp(Adapter: PIntelAdapter);
begin
  if Adapter^.Stopping then
  begin
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  ResetEvent(Adapter^.BringUpEnded);
  { 256 KiB: the bring-up runs the platform's AML (IntelWireless.PlatformAcpi). }
  if CreateSystemThread(@BringUpThread, Adapter, 12, 'iwlwifi', False, 256 * 1024) = nil then
  begin
    BringUp(Adapter);
    SignalEvent(Adapter^.BringUpEnded);
  end;
end;

procedure RequestNextFirmware(Adapter: PIntelAdapter); forward;

procedure PnvmArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PIntelAdapter;
begin
  Adapter := PIntelAdapter(Context);
  Adapter^.Device.PnvmData := Data;
  Adapter^.Device.PnvmSize := Size;
  StartBringUp(Adapter);
end;

procedure FirmwareArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PIntelAdapter;
  Device: PIntelDevice;
begin
  Adapter := PIntelAdapter(Context);
  Device := @Adapter^.Device;
  if Adapter^.Stopping then
  begin
    { iwl_req_fw_callback's end: what arrived is released at removal. }
    if Data <> nil then
      ReleaseFirmware(Data);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  if Data = nil then
  begin
    Dec(Device^.Api);
    if Device^.Api >= LowestFirmwareApi then
    begin
      RequestNextFirmware(Adapter);
      Exit;
    end;
    Say(Device^.Transport.Pci, 'no firmware found (intel/iwlwifi/');
    DebugWrite(Device^.Stem);
    DebugWrite('-59..89.ucode in /lib/firmware; make wifi-firmware, then make system-disk)');
    SayEnd;
    Device^.Failed := True;
    if Device^.Wireless <> nil then
      WirelessFirmwareFailed(Device^.Wireless);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  ParseFirmwareFile(Data, Size, Device^.Image^);
  if not Device^.Image^.Valid then
  begin
    Say(Device^.Transport.Pci, 'the firmware file is unusable: ');
    DebugWrite(Device^.Image^.Problem);
    SayEnd;
    FreeKernelMemory(Data);
    Device^.Failed := True;
    if Device^.Wireless <> nil then
      WirelessFirmwareFailed(Device^.Wireless);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  Device^.FirmwareData := Data;
  Device^.FirmwareSize := Size;
  Say(Device^.Transport.Pci, 'firmware ');
  DebugWrite(@Device^.Image^.VersionText[0]);
  DebugWrite(' (API ');
  DebugWriteDecimal(Device^.Api);
  DebugWrite('): ');
  DebugWriteDecimal(Device^.Image^.LmacCount);
  DebugWrite(' LMAC, ');
  DebugWriteDecimal(Device^.Image^.UmacCount);
  DebugWrite(' UMAC, ');
  DebugWriteDecimal(Device^.Image^.PagingCount);
  DebugWrite(' paging sections, IML ');
  DebugWriteDecimal(Device^.Image^.ImlLength);
  DebugWrite(' bytes');
  if HasCapability(Device^.Image^, CapabilityMldApi) then
    DebugWrite(', MLD API');
  SayEnd;
  PnvmName(Device^.Stem, @Device^.PnvmFileName[0]);
  RequestFirmware(@Device^.PnvmFileName[0], @PnvmArrived, Adapter);
end;

procedure RequestNextFirmware(Adapter: PIntelAdapter);
begin
  FirmwareName(Adapter^.Device.Stem, Adapter^.Device.Api, @Adapter^.Device.FirmwareName[0]);
  RequestFirmware(@Adapter^.Device.FirmwareName[0], @FirmwareArrived, Adapter);
end;

{ --- Suspend to RAM ------------------------------------------------------- }

procedure SuspendAdapter(Context: Pointer);
var
  Adapter: PIntelAdapter;
begin
  Adapter := PIntelAdapter(Context);
  CancelTimer(Adapter^.RfKillTimer);
  if not Adapter^.Device.Running then
    Exit;
  { Wake-on-WLAN: the firmware stays up watching the connection; the
    layer hears of the connection's end after waking. }
  if ArmWakeOnWireless(@Adapter^.Device) then
  begin
    Adapter^.Device.Running := False;
    Exit;
  end;
  if Adapter^.Device.Wireless <> nil then
    WirelessConnectionLost(Adapter^.Device.Wireless);
  ShutDownFirmware(@Adapter^.Device);
  Adapter^.Device.Failed := False;
end;

procedure ResumeAdapter(Context: Pointer);
var
  Adapter: PIntelAdapter;
begin
  Adapter := PIntelAdapter(Context);
  SetTimer(Adapter^.RfKillTimer, RfKillPollMilliseconds, Adapter^.RfKillCall);
  if Adapter^.Device.WakeArmed then
  begin
    ReadWakeReason(@Adapter^.Device);
    { The connection is joined again on a fresh firmware. }
    Adapter^.Device.Running := True;
    ShutDownFirmware(@Adapter^.Device);
    if Adapter^.Device.Wireless <> nil then
      WirelessConnectionLost(Adapter^.Device.Wireless);
  end;
  if (Adapter^.Device.FirmwareData <> nil) and not Adapter^.Device.Failed then
    StartBringUp(Adapter);
end;

{ --- Probing ------------------------------------------------------------------ }

function StartAdapter(Node: PDeviceNode; Pci: PPciDevice; Model: PIntelWirelessModel): Boolean;
var
  Adapter: PIntelAdapter;
  Device: PIntelDevice;
  Routines: TWirelessDriverRoutines;
  Stem: PChar;
begin
  Result := False;
  Adapter := PIntelAdapter(AllocateZeroedKernelMemory(SizeOf(TIntelAdapter)));
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  InitializeEvent(Adapter^.BringUpEnded, EventKindNotification, False);
  Node^.DriverContext := Adapter;
  InitializeIntelDevice(Device);
  Device^.Model := Model;
  Device^.Image := PFirmwareImage(AllocateZeroedKernelMemory(SizeOf(TFirmwareImage)));
  if (Device^.Image = nil) or not OpenTransport(@Device^.Transport, Pci) then
  begin
    Say(Pci, 'the registers could not be mapped');
    SayEnd;
    Exit;
  end;
  Stem := FirmwareStem(Device^.Transport.MacType, Device^.Transport.RadioType);
  Device^.Name := RadioName(Device^.Transport.MacType, Device^.Transport.RadioType, Model^.Name);
  Say(Pci, Device^.Name);
  DebugWrite(', hardware revision 0x');
  DebugWriteHex(Device^.Transport.HardwareRevision, 8);
  DebugWrite(' (MAC type 0x');
  DebugWriteHex(Device^.Transport.MacType, 3);
  DebugWrite('), radio 0x');
  DebugWriteHex(Device^.Transport.RadioId, 8);
  DebugWrite(' (type 0x');
  DebugWriteHex(Device^.Transport.RadioType, 3);
  DebugWrite('), subsystem ');
  DebugWriteHex(PciRead16(Pci, $2C), 4);
  DebugWrite(':');
  DebugWriteHex(PciRead16(Pci, $2E), 4);
  SayEnd;
  if Stem = nil then
  begin
    Say(Pci, 'this MAC and radio combination is not supported (no firmware name known)');
    SayEnd;
    Exit;
  end;
  Device^.Stem := Stem;
  Device^.Options.No6Ghz := OptionOff('iwl.6ghz') or OptionOff('wifi.6ghz');
  Device^.Options.NoHt := OptionOff('iwl.ht');
  Device^.Options.NoVht := OptionOff('iwl.vht');
  Device^.Options.NoHe := OptionOff('iwl.he');
  Device^.Options.NoAggregation := OptionOff('iwl.aggregation');
  Device^.Options.NoPlatformTables := OptionOff('iwl.platform');
  Device^.WakeFilter := WakeOptionFilter;
  Device^.PowerSaveAllowed := not OptionOff('iwl.powersave');
  Device^.Transport.Handler := @HandleFirmwarePacket;
  Device^.Transport.HardwareHandler := @HandleHardwareCauses;
  Device^.Transport.HandlerContext := Device;
  Device^.Transport.WaitGroup := -1;
  Device^.Transport.WaitingIndex := -1;
  Device^.Transport.Integrated := Model^.Integrated;
  if not StartHardware(@Device^.Transport, Device^.Address) then
  begin
    Say(Pci, 'the card could not be started (see above)');
    SayEnd;
    Exit;
  end;
  ConnectTransportInterrupt(@Device^.Transport);
  Say(Pci, 'MAC address ');
  DebugWriteHex(Device^.Address[0], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[1], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[2], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[3], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[4], 2);
  DebugWrite(':');
  DebugWriteHex(Device^.Address[5], 2);
  case Device^.Transport.InterruptKind of
    PciInterruptExtendedMessage: DebugWrite(', interrupts by MSI-X');
    PciInterruptMessage: DebugWrite(', interrupts by MSI');
  else
    DebugWrite(', no interrupt: polled');
  end;
  SayEnd;
  Device^.Capabilities.Flags := CapabilityProtectedManagement or CapabilitySae or CapabilityReportsBeaconLoss or
    CapabilityScanWhileAssociated or Capability6GhzDiscovery;
  Device^.Capabilities.Ciphers := (1 shl 4) or (1 shl 6) or (1 shl 8) or (1 shl 9) or (1 shl 10);
  Device^.Capabilities.MaximumScanSsids := 20;
  { Until the NVM arrives: every channel the family can have, so a scan
    asked for early is built at all (the driver waits for the firmware
    and keeps the NVM's channels of it). }
  FillProvisionalChannels(Device^.Options, Device^.Capabilities);
  FillChar(Routines, SizeOf(Routines), 0);
  Routines.StartScan := @IntelStartScan;
  Routines.StopScan := @IntelStopScan;
  Routines.Join := @IntelJoin;
  Routines.Leave := @IntelLeave;
  Routines.Associated := @IntelAssociated;
  Routines.PortAuthorized := @IntelPortAuthorized;
  Routines.TransmitManagement := @IntelRoutedTransmitManagement;
  Routines.TransmitData := @IntelRoutedTransmitData;
  Routines.SetKey := @IntelRoutedSetKey;
  Routines.RemoveKeys := @IntelRemoveKeys;
  Routines.SetRadio := @IntelSetRadio;
  Routines.SetPowerSave := @IntelSetPowerSave;
  Routines.GetLinkInfo := @IntelGetLinkInfo;
  Routines.SetMulticastFilter := @IntelSetMulticastFilter;
  Routines.GetStatistics := @IntelGetStatistics;
  Device^.Wireless := RegisterWirelessAdapter(Routines, Device, Device^.Address, Device^.Name, Device^.Capabilities);
  if Device^.Wireless = nil then
  begin
    Say(Pci, 'the wireless adapter could not be registered');
    SayEnd;
    Exit;
  end;
  { The data path's capture for debugging (IntelWireless.Capture): wifi
    capture on|off|save, or iwl.capture=on from the start. }
  SetWirelessCaptureRoutine(Device^.Wireless, @IntelCapture);
  if OptionOn('iwl.capture') then
    IntelCapture(Device, WirelessCaptureStart, nil, 0);
  InitializeTimer(Adapter^.RfKillTimer);
  InitializeDeferredCall(Adapter^.RfKillCall, @CheckRadioSwitch, Adapter);
  Device^.HardwareBlocked := (ReadRegister(@Device^.Transport, CsrGeneralControl) and GeneralControlRfKillSwitch) = 0;
  if Device^.HardwareBlocked then
  begin
    Say(Pci, 'the radio switch is off (hardware rfkill)');
    SayEnd;
    WirelessRadioChanged(Device^.Wireless, True);
  end;
  SetTimer(Adapter^.RfKillTimer, RfKillPollMilliseconds, Adapter^.RfKillCall);
  RegisterPowerHandler('iwlwifi', PowerStageDevices, @SuspendAdapter, @ResumeAdapter, Adapter);
  AllowPciLowPowerInIdle(Pci);
  Device^.Api := HighestFirmwareApi;
  RequestNextFirmware(Adapter);
  Result := True;
end;

const
  MaximumIntelWirelessModels = 16;

var
  IntelWirelessMatches: array[0..MaximumIntelWirelessModels] of TDeviceMatch;
  IntelWirelessDescription: TDriverDescription;

function StartIntelWirelessDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if KernelOptionIsSet('iwl.disable') then
  begin
    Say(Pci, 'left alone (iwl.disable)');
    SayEnd;
    SetNodeReason(Node, 'left alone (iwl.disable)');
    Exit(DeviceStartDeclined);
  end;
  if StartAdapter(Node, Pci, PIntelWirelessModel(Node^.Match^.Data)) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

{ --- Stopping ---------------------------------------------------------------------- }

const
  { The bring-up waits out the firmware's ALIVE and the NVM: a stop
    waits for it within its deadline. }
  BringUpWaitMilliseconds = 15000;

function StopIntelWirelessDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Adapter: PIntelAdapter;
  Device: PIntelDevice;
begin
  Result := True;
  Adapter := PIntelAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  Adapter^.Stopping := True;
  { iwl_drv_stop: wait_for_completion(&drv->request_firmware_complete). }
  if not EventIsSignaled(Adapter^.BringUpEnded) and (WithdrawFirmwareRequests(Adapter) = 0) and
    (WaitForEventWithOptions(Adapter^.BringUpEnded, BringUpWaitMilliseconds, False) <> WaitSignaled) then
  begin
    Say(Device^.Transport.Pci, 'the bring-up did not end; not stopped');
    SayEnd;
    Exit(False);
  end;
  { iwl_op_mode_mvm_stop: ieee80211_unregister_hw. }
  if Device^.Wireless <> nil then
    UnregisterWirelessAdapter(Device^.Wireless);
  if not StopIntelWorker(Device) then
  begin
    Say(Device^.Transport.Pci, 'the worker did not end; not stopped');
    SayEnd;
    Exit(False);
  end;
  CancelTimer(Adapter^.RfKillTimer);
  CancelDeferredCall(Adapter^.RfKillCall);
  CancelTimer(Adapter^.RfKillTimer);
  { iwl_mvm_mac_stop: iwl_mvm_stop_device. }
  AcquireMutex(WirelessLock);
  ShutDownFirmware(Device);
  ReleaseMutex(WirelessLock);
  { iwl_trans_pcie_free: free_irq. }
  DisconnectTransportInterrupt(@Device^.Transport);
  Say(Device^.Transport.Pci, 'stopped');
  SayEnd;
end;

procedure RemoveIntelWirelessDevice(Node: PDeviceNode);
var
  Adapter: PIntelAdapter;
begin
  Adapter := PIntelAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  FreeIntelMemory(@Adapter^.Device);
  Node^.DriverContext := nil;
  FreeKernelMemory(Adapter);
end;

procedure RegisterIntelWirelessDriver;
var
  Index: Integer;
  Count: Integer;
begin
  Count := IntelWirelessModelCount;
  if Count > MaximumIntelWirelessModels then
    Count := MaximumIntelWirelessModels;
  for Index := 0 to Count - 1 do
    IntelWirelessMatches[Index] := PciDeviceMatch(IntelVendorId, IntelWirelessModelAt(Index)^.DeviceId,
      IntelWirelessModelAt(Index));
  IntelWirelessMatches[Count] := EndOfMatches;
  RegisterPciDriver(IntelWirelessDescription, 'iwlwifi', @IntelWirelessMatches[0], DeviceServiceIoSystem,
    @StartIntelWirelessDevice);
  IntelWirelessDescription.StopDevice := @StopIntelWirelessDevice;
  IntelWirelessDescription.RemoveDevice := @RemoveIntelWirelessDevice;
end;

end.
