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
  RealtekWirelessAc.WlanAdapter;

const
  RealtekVendorId = $10EC;
  Rtl8821ceDeviceId = $C821;
  FirmwareName = 'rtw88/rtw8821c_fw.bin';
  ModelName = 'Realtek RTL8821CE 802.11ac';
  StageNames: array[StagePowerOn..StageRegistered] of PChar = ('power-on', 'PCIe', 'firmware', 'MAC', 'PHY',
    'calibration', 'registered');

type
  PAcAdapter = ^TAcAdapter;
  TAcAdapter = record
    Device: TAcDevice;
    StageLimit: Integer;
    RegistersBytes: QWord;
    { Signaled when the firmware's callback and the bring-up after it are
      done (what a stop waits for). }
    BringUpEnded: TEvent;
  end;

function OptionIsOff(Name: PChar): Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and
    ((Value[0] = '0') or ((Value[0] = 'o') and (Value[1] = 'f')));
end;

function StageLimitOption: Integer;
var
  Number: QWord;
begin
  if GetKernelOptionNumber('rtw88.stage', Number) and (Number >= 1) and (Number <= StageRegistered) then
    Result := Number
  else
    Result := StageRegistered;
end;

{ Logs a stage reached; True if the bring-up is to stop there. }
function StageDone(Adapter: PAcAdapter; Stage: Integer): Boolean;
begin
  Adapter^.Device.Stage := Stage;
  Say(@Adapter^.Device, 'stage ');
  DebugWriteDecimal(Stage);
  DebugWrite(' (');
  DebugWrite(StageNames[Stage]);
  DebugWrite(') done');
  Result := Stage >= Adapter^.StageLimit;
  if Result then
    DebugWrite('; stopping here (rtw88.stage)');
  SayEnd;
end;

procedure DescribeEfuse(Device: PAcDevice);
var
  Index: Integer;
begin
  Say(Device, 'efuse: RFE ');
  DebugWriteDecimal(Device^.Efuse.RfeOption);
  DebugWrite(', package ');
  DebugWriteDecimal(Device^.Efuse.PackageType);
  DebugWrite(', board option 0x');
  DebugWriteHex(Device^.Efuse.RfBoardOption, 2);
  DebugWrite(', BT setting 0x');
  DebugWriteHex(Device^.Efuse.BluetoothSetting, 2);
  DebugWrite(', crystal 0x');
  DebugWriteHex(Device^.Efuse.CrystalCap, 2);
  DebugWrite(', thermal 0x');
  DebugWriteHex(Device^.Efuse.ThermalMeter, 2);
  DebugWrite(', address ');
  for Index := 0 to 5 do
  begin
    if Index > 0 then
      DebugWrite(':');
    DebugWriteHex(Device^.Address[Index], 2);
  end;
  SayEnd;
  Say(Device, 'hardware: ');
  DebugWriteDecimal(Device^.HardwareCapabilityStreams);
  DebugWrite(' stream(s), bandwidths 0x');
  DebugWriteHex(Device^.HardwareCapabilityBandwidth, 1);
  DebugWrite(', protocol ');
  DebugWriteDecimal(Device^.HardwareCapabilityProtocol);
  DebugWrite(', cut ');
  DebugWriteDecimal(Device^.CutVersion);
  DebugWrite(', firmware ');
  DebugWriteDecimal(Device^.FirmwareVersion);
  DebugWrite('.');
  DebugWriteDecimal(Device^.FirmwareSubVersion);
  DebugWrite('.');
  DebugWriteDecimal(Device^.FirmwareSubIndex);
  DebugWrite(', features 0x');
  DebugWriteHex(Device^.FirmwareFeatures, 2);
  SayEnd;
end;

{ rtw_chip_info_setup. }
function SetupChip(Device: PAcDevice): Boolean;
begin
  Result := False;
  SetupChipParameters(Device);
  if not SetupEfuseInformation(Device) then
    Exit;
  if Device^.Efuse.AddressValid then
    Move(Device^.Efuse.Address[0], Device^.Address[0], 6)
  else
  begin
    { eth_random_addr. }
    FillRandom(@Device^.Address[0], 6);
    Device^.Address[0] := (Device^.Address[0] and $FE) or $02;
    SayLine(Device, 'efuse MAC invalid, using random');
  end;
  DescribeEfuse(Device);
  if not SetupTransmitPowerTables(Device) then
  begin
    SayLine(Device, 'no memory for the TX power tables');
    Exit;
  end;
  Result := True;
end;

{ rtw_power_on to the MAC: stages 3 and 4. }
function PowerOnToMac(Adapter: PAcAdapter): Boolean;
var
  Device: PAcDevice;
begin
  Result := False;
  Device := @Adapter^.Device;
  SetupHostInterface(Device);
  if not PowerOnMac(Device) then
  begin
    SayLine(Device, 'failed to power on mac');
    Exit;
  end;
  if not DownloadFirmware(Device) then
  begin
    SayLine(Device, 'failed to download firmware');
    Exit;
  end;
  if StageDone(Adapter, StageFirmware) then
    Exit;
  if not InitializeMac(Device) then
  begin
    SayLine(Device, 'failed to configure mac');
    Exit;
  end;
  if StageDone(Adapter, StageMac) then
    Exit;
  Result := True;
end;

{ The rest of rtw_power_on (from phy_set_param) and of rtw_core_start. }
procedure StartCore(Device: PAcDevice);
begin
  SetPhyParameters(Device);
  StartHostInterface(Device);
  SendGeneralInfo(Device);
  SendPhydmInfo(Device);
  CoexPowerOnSetting(Device);
  CoexInitHardwareConfig(Device, not Device^.Efuse.BluetoothCoexistence);
  EnableSecurityEngine(Device);
  UpdateDeepMode(Device);
  { The RCR is reset by the power on. }
  Write32(Device, RegRcr, Device^.ReceiveConfiguration);
end;

{ rtw_core_start for IPS and the firmware recovery: True when the chip
  is back up. }
function CoreStart(Context: Pointer): Boolean;
var
  Device: PAcDevice;
begin
  Device := PAcDevice(Context);
  Result := False;
  SetupHostInterface(Device);
  if not PowerOnMac(Device) then
    Exit;
  if not DownloadFirmware(Device) then
  begin
    SayLine(Device, 'failed to download firmware');
    PowerOffMac(Device);
    Exit;
  end;
  if not InitializeMac(Device) then
  begin
    SayLine(Device, 'failed to configure mac');
    PowerOffMac(Device);
    Exit;
  end;
  StartCore(Device);
  Result := True;
end;

{ rtw_core_stop: the works cancelled, then rtw_power_off (hci stop, the
  coexistence's power off setting, the MAC off). }
procedure CoreStop(Context: Pointer);
var
  Device: PAcDevice;
begin
  Device := PAcDevice(Context);
  ClearC2hQueue(Device);
  CoexCancelWorks(Device);
  if Device^.Running then
    StopHostInterface(Device);
  if Device^.PoweredOn then
  begin
    CoexPowerOffSetting(Device);
    PowerOffMac(Device);
  end;
  { RTW_FLAG_FW_RUNNING. }
  Device^.FirmwareReady := False;
end;

{ rtw_core_start at the bring-up, and what mac80211 asks next
  (add_interface, the first channel). }
procedure StartRadio(Device: PAcDevice);
begin
  StartCore(Device);
  AddStationInterface(Device);
  TuneChannel(Device, 2412, 2412, 20);
  Say(Device, 'tuned to channel ');
  DebugWriteDecimal(Device^.Channel);
  DebugWrite(' (RF 0x18 0x');
  DebugWriteHex(ReadRf(Device, RfPathA, $18, $FFFFF), 5);
  DebugWrite('), Bluetooth ');
  if Device^.Efuse.BluetoothCoexistence then
  begin
    if Device^.CoexBluetoothDisabled then
      DebugWrite('coexistence on, Bluetooth side off')
    else
      DebugWrite('coexistence on');
  end
  else
    DebugWrite('none (Wi-Fi only)');
  if Device^.Efuse.SharedAntenna then
    DebugWrite(', shared antenna')
  else
    DebugWrite(', separate antennas');
  SayEnd;
end;

procedure StopAdapter(Adapter: PAcAdapter);
begin
  if Adapter^.Device.Running then
    StopHostInterface(@Adapter^.Device);
  if Adapter^.Device.PoweredOn then
  begin
    CoexPowerOffSetting(@Adapter^.Device);
    PowerOffMac(@Adapter^.Device);
  end;
end;

procedure ReportStop(Adapter: PAcAdapter);
var
  Device: PAcDevice;
begin
  Device := @Adapter^.Device;
  if Device^.Stage < Adapter^.StageLimit then
    Say(Device, 'the bring-up stopped in stage ')
  else
    Say(Device, 'stopped after stage ');
  DebugWriteDecimal(Device^.Stage + Ord(Device^.Stage < Adapter^.StageLimit));
  DebugWrite('; the chip is powered off again');
  SayEnd;
  StopAdapter(Adapter);
end;

{ rtw_regd_init and rtw_regd_hint: a country programmed in the efuse is
  hinted to the 802.11 layer and its TX power domains used (what
  rtw_regd_notifier applies once cfg80211 takes the hint). }
procedure HintRegulatory(Device: PAcDevice);
var
  Band2g, Band5g: Byte;
begin
  if LookupRealtekCountry(Device^.Efuse.CountryCode[0], Device^.Efuse.CountryCode[1], Band2g, Band5g) then
  begin
    Device^.Regulatory[0] := Band2g;
    Device^.Regulatory[1] := Band5g;
    Say(Device, 'country domain ');
    DebugWriteCharacter(Device^.Efuse.CountryCode[0]);
    DebugWriteCharacter(Device^.Efuse.CountryCode[1]);
    DebugWrite(' is PGed on efuse (TX power regd ');
    DebugWriteDecimal(Band2g);
    DebugWrite('/');
    DebugWriteDecimal(Band5g);
    DebugWrite(')');
    SayEnd;
    if CurrentLink <> nil then
      WirelessRegulatoryHint(CurrentLink^.Wireless, Device^.Efuse.CountryCode[0], Device^.Efuse.CountryCode[1]);
  end
  else
  begin
    Say(Device, 'no country on efuse (0x');
    DebugWriteHex(Byte(Device^.Efuse.CountryCode[0]), 2);
    DebugWrite(' 0x');
    DebugWriteHex(Byte(Device^.Efuse.CountryCode[1]), 2);
    DebugWrite('): worldwide TX power limits');
    SayEnd;
  end;
end;

procedure RunBringUp(Context: Pointer);
var
  Adapter: PAcAdapter;
  Device: PAcDevice;
begin
  Adapter := PAcAdapter(Context);
  Device := @Adapter^.Device;
  if not AllocateRings(Device) then
  begin
    SayLine(Device, 'no memory for the DMA rings');
    Exit;
  end;
  if not SetupChip(Device) then
  begin
    SayLine(Device, 'the chip information could not be read; left powered off');
    Exit;
  end;
  if StageDone(Adapter, StagePowerOn) then
    Exit;
  Device^.ReceiveNoAspm := BehindIntelBridge(Device);
  Device^.AspmDisabled := KernelOptionIsSet('rtw88.disableaspm');
  ConfigurePciePhy(Device);
  ConnectInterrupt(Device);
  if StageDone(Adapter, StagePcie) then
    Exit;
  if not PowerOnToMac(Adapter) then
  begin
    ReportStop(Adapter);
    Exit;
  end;
  StartRadio(Device);
  if StageDone(Adapter, StagePhy) then
  begin
    ReportStop(Adapter);
    Exit;
  end;
  CalibratePhy(Device, False);
  Device^.NeedCalibration := False;
  Say(Device, 'IQK: ');
  DebugWriteDecimal(Device^.IqkCounter);
  DebugWrite(' polls, fail mask 0x');
  DebugWriteHex(Device^.IqkFailMask, 2);
  DebugWrite('; ');
  DebugWriteDecimal(Device^.InterruptCount);
  DebugWrite(' interrupts, ');
  DebugWriteDecimal(Device^.C2hPackets);
  DebugWrite(' C2H packets, ');
  DebugWriteDecimal(Device^.ReceivedFrames);
  DebugWrite(' frames received so far');
  SayEnd;
  if StageDone(Adapter, StageCalibration) then
  begin
    ReportStop(Adapter);
    Exit;
  end;
  Device^.PowerSave.CoreStart := @CoreStart;
  Device^.PowerSave.CoreStop := @CoreStop;
  Device^.PowerSave.InactiveDisabled := KernelOptionIsSet('rtw88.noips');
  Device^.PowerSave.LeisureDisabled := KernelOptionIsSet('rtw88.nolps');
  if not RegisterAcAdapter(Device, ModelName) then
  begin
    SayLine(Device, 'the wlan adapter could not be registered; the chip is powered off again');
    StopAdapter(Adapter);
    Exit;
  end;
  StageDone(Adapter, StageRegistered);
  AcquireMutex(WirelessLock);
  HintRegulatory(Device);
  { IEEE80211_CONF_IDLE until the first scan or connection. }
  if not Device^.PowerSave.Joined and not Device^.Scanning then
    EnterInactive(Device);
  ReleaseMutex(WirelessLock);
end;

{ True when the bring-up is to run with the firmware delivered. }
function CheckFirmware(Adapter: PAcAdapter; Data: PByte; Size: QWord): Boolean;
var
  Device: PAcDevice;
  Header: TAcFirmwareHeader;
begin
  Result := False;
  Device := @Adapter^.Device;
  if Data = nil then
  begin
    SayLine(Device, 'no firmware found (' + FirmwareName +
      ' in /lib/firmware; make wifi-firmware, then make system-disk)');
    Exit;
  end;
  if not ParseFirmwareHeader(Data, Size, Header) or not FirmwareSizeValid(Header, Size) then
  begin
    SayLine(Device, 'the firmware file is not an RTL8821C image');
    ReleaseFirmware(Data);
    Exit;
  end;
  Device^.FirmwareData := Data;
  Device^.FirmwareSize := Size;
  Device^.FirmwareVersion := Header.Version;
  Device^.FirmwareSubVersion := Header.SubVersion;
  Device^.FirmwareSubIndex := Header.SubIndex;
  Device^.FirmwareH2cVersion := Header.H2cVersion;
  Device^.FirmwareFeatures := Header.Features;
  if OptionIsOff('rtw88.poweron') then
  begin
    SayLine(Device, 'firmware checked; not powered on (rtw88.poweron=0)');
    Exit;
  end;
  Result := True;
end;

{ The bring-up thread: it ends as the kernel's before it says so. }
procedure BringUp(Context: Pointer);
begin
  RunBringUp(Context);
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(PAcAdapter(Context)^.BringUpEnded);
end;

procedure FirmwareArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PAcAdapter;
begin
  Adapter := PAcAdapter(Context);
  if CheckFirmware(Adapter, Data, Size) then
  begin
    if CreateSystemThread(@BringUp, Adapter, 12, 'rtw88', False, 64 * 1024) = nil then
      RunBringUp(Adapter);
    Exit;
  end;
  SignalEvent(Adapter^.BringUpEnded);
end;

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
