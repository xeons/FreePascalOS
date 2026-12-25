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
  IntelWireless.AdapterBringUp,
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
  RegisterIntelFirmwareReporter(Device, Node);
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
