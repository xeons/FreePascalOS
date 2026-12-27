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
  Realtek 802.11ac PCIe adapters of the rtw88 family: the RTL8821CE
  (10ec:c821, as in the Asus VivoBook E210MA).

  The bring-up follows rtw88's rtw_pci_probe and rtw_core_start (pci.c,
  main.c, mac.c, fw.c, efuse.c, phy.c, rtw8821c.c), in stages the log
  names and rtw88.stage=N stops after:

    1 power-on: the rings, rtw_chip_parameter_setup, then
      rtw_chip_efuse_info_setup (the MAC powered on, the firmware
      downloaded once, the efuse read, the hardware feature report, the
      MAC powered off again), the TX power tables
      (rtw_chip_board_info_setup);
    2 PCIe: rtw_pci_phy_cfg (the PHY's MDIO, CLKREQ, ASPM L1; rx_no_aspm
      behind an Intel bridge), the interrupt;
    3 firmware: rtw_power_on's hci_setup, MAC power on and download;
    4 MAC: rtw_mac_init (queues, FIFO pages, H2C queue, protocol and
      WMAC settings);
    5 PHY: rtw8821c_phy_set_param (the MAC, BB, AGC and RF tables), the
      host interface started, the general and PHYDM info, the
      coexistence set-up, the security engine and RCR (rtw_core_start),
      the station interface on channel 1;
    6 calibration: IQK on channel 1;
    7 the wlan adapter registered (scans, joins, data).

  Boot options: rtw88.disable=1 (leave it alone), rtw88.poweron=0 (do not
  power the chip on: only the firmware file is checked), rtw88.stage=N,
  rtw88.disableaspm=1 (rtw_disable_aspm: the PCIe link's ASPM left off).

  Stopping (restart, rebind, unbind) follows rtw_pci_remove: the bring-up
  waited for (rtw_wait_firmware_completion; a firmware request still
  held is withdrawn), rtw_unregister_hw (the adapter leaves the 802.11
  layer, whose stop is rtw_core_stop: the works cancelled, the host
  interface stopped, the coexistence's power-off setting, the MAC
  powered off), rtw_pci_disable_interrupt and rtw_pci_free_irq; the
  removal frees the rings (rtw_pci_deinit), unmaps BAR 2
  (rtw_pci_io_unmapping) and lets the firmware file go
  (rtw_core_deinit). The adapter keeps its wlanN for the next start.
}
unit Drivers.RealtekWirelessAc;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of Realtek's rtw88 Wi-Fi adapters, by device ID;
  rtw88.disable leaves them alone. }
procedure RegisterRealtekWirelessAcDriver;

implementation

uses
  IntelWireless.Bytes,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.Random,
  Io.Pci,
  Io.Firmware,
  Processes.Thread,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.FirmwareFile,
  RealtekWirelessAc.EfuseMap,
  RealtekWirelessAc.Device,
  RealtekWirelessAc.Power,
  RealtekWirelessAc.Pci,
  RealtekWirelessAc.PciLink,
  RealtekWirelessAc.Firmware,
  RealtekWirelessAc.MacInit,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.Phy,
  RealtekWirelessAc.TransmitPower,
  RealtekWirelessAc.Coexistence,
  RealtekWirelessAc.Station,
  RealtekWirelessAc.Channel,
  RealtekWirelessAc.PowerSave,
  RealtekWirelessAc.C2hEvents,
  RealtekWirelessAc.RegulatoryMap,
  RealtekWirelessAc.Link,
  Kernel.Mutex,
  Kernel.Events,
  Kernel.Threads,
  Kernel.LedgerOwners,
  Wireless.Devices,
  RealtekWirelessAc.Scan,
  RealtekWirelessAc.WlanAdapter,
  RealtekWirelessAc.AdapterBringUp;

{ --- Probing ------------------------------------------------------------------------ }

function StartAdapter(Node: PDeviceNode; Pci: PPciDevice): Boolean;
var
  Adapter: PAcAdapter;
  Device: PAcDevice;
  Bar: TPciBar;
begin
  Result := False;
  Adapter := AllocateZeroedKernelMemory(SizeOf(TAcAdapter));
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  Device^.Owner := Adapter;
  Device^.Pci := Pci;
  InitializeEvent(Adapter^.BringUpEnded, EventKindNotification, False);
  Adapter^.StageLimit := StageLimitOption;
  { rtw_pci_probe: atomic_set(&rtwpci->link_usage, 1). }
  Device^.LinkUsage := 1;
  { rtw_core_init's hal->rcr. }
  Device^.ReceiveConfiguration := BitAppFcs or BitAppMic or BitAppIcv or BitPktctlDlen or BitHtcLocCtrl or
    BitAppPhysts or BitAb or BitAm or BitApm;
  if not PciReadBar(Pci, 2, Bar) or Bar.IsIoPort then
  begin
    SayLine(Device, 'no memory BAR 2');
    FreeKernelMemory(Adapter);
    Exit;
  end;
  PciEnableDevice(Pci, True);
  Device^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  if Device^.Registers = nil then
  begin
    FreeKernelMemory(Adapter);
    Exit;
  end;
  Adapter^.RegistersBytes := Bar.SizeInBytes;
  Node^.DriverContext := Adapter;
  Say(Device, ModelName);
  DebugWrite(', revision ');
  DebugWriteDecimal(PciRead8(Pci, $08));
  DebugWrite(', subsystem ');
  DebugWriteHex(PciRead16(Pci, $2C), 4);
  DebugWrite(':');
  DebugWriteHex(PciRead16(Pci, $2E), 4);
  SayEnd;
  RequestFirmware(FirmwareName, @FirmwareArrived, Adapter);
  Result := True;
end;

{ --- Stopping ---------------------------------------------------------------------- }

const
  { rtw_wait_firmware_completion: a firmware answer being delivered, and
    the bring-up after it, within the stop's deadline. }
  BringUpWaitMilliseconds = 7000;

function StopRealtekWirelessAcDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Adapter: PAcAdapter;
  Device: PAcDevice;
begin
  Result := True;
  Adapter := PAcAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  if not EventIsSignaled(Adapter^.BringUpEnded) and (WithdrawFirmwareRequests(Adapter) = 0) and
    (WaitForEventWithOptions(Adapter^.BringUpEnded, BringUpWaitMilliseconds, False) <> WaitSignaled) then
  begin
    SayLine(Device, 'the bring-up did not end; not stopped');
    Exit(False);
  end;
  { rtw_unregister_hw: ieee80211_unregister_hw, whose drv_stop is
    rtw_ops_stop (rtw_core_stop under rtwdev->mutex). }
  if not StopAcAdapter(Device) then
  begin
    SayLine(Device, 'the worker did not end; not stopped');
    Exit(False);
  end;
  AcquireMutex(WirelessLock);
  CoreStop(Device);
  ReleaseMutex(WirelessLock);
  { rtw_pci_disable_interrupt, rtw_pci_free_irq. }
  DisconnectInterrupt(Device);
  SayLine(Device, 'stopped; the chip is powered off');
end;

procedure RemoveRealtekWirelessAcDevice(Node: PDeviceNode);
var
  Adapter: PAcAdapter;
  Device: PAcDevice;
begin
  Adapter := PAcAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  FreeAcAdapter(Device);
  FreeScan(Device);
  FreeTransmitPowerTables(Device);
  { rtw_pci_destroy: rtw_pci_deinit (the rings), rtw_pci_io_unmapping. }
  FreeRings(Device);
  if Device^.Registers <> nil then
    UnmapDeviceMemory(Device^.Registers, Adapter^.RegistersBytes);
  Device^.Registers := nil;
  { rtw_core_deinit: release_firmware. }
  if Device^.FirmwareData <> nil then
    ReleaseFirmware(Device^.FirmwareData);
  Device^.FirmwareData := nil;
  Node^.DriverContext := nil;
  FreeKernelMemory(Adapter);
end;

var
  AcMatches: array[0..1] of TDeviceMatch;
  AcDescription: TDriverDescription;

function StartRealtekWirelessAcDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if KernelOptionIsSet('rtw88.disable') then
  begin
    DebugBeginMessage;
    DebugWriteTag('rtw88');
    DebugWrite('10ec:');
    DebugWriteHex(Pci^.DeviceId, 4);
    DebugWriteLine(' left alone (rtw88.disable)');
    DebugEndMessage;
    SetNodeReason(Node, 'left alone (rtw88.disable)');
    Exit(DeviceStartDeclined);
  end;
  if StartAdapter(Node, Pci) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

procedure RegisterRealtekWirelessAcDriver;
begin
  AcMatches[0] := PciDeviceMatch(RealtekVendorId, Rtl8821ceDeviceId, nil);
  AcMatches[1] := EndOfMatches;
  RegisterPciDriver(AcDescription, 'rtw88', @AcMatches[0], DeviceServiceIoSystem, @StartRealtekWirelessAcDevice);
  AcDescription.StopDevice := @StopRealtekWirelessAcDevice;
  AcDescription.RemoveDevice := @RemoveRealtekWirelessAcDevice;
end;

end.
