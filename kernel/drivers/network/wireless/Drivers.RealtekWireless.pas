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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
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
  Realtek 802.11ax PCIe adapters of the rtw89 family: RTL8852AE
  (10ec:8852, a85a), RTL8852BE (10ec:b852, b85b), RTL8852CE (10ec:c852),
  and RTL8922AE (10ec:8922, 892b) recognized.

  The bring-up follows rtw89's probe and rtw89_core_start (pci.c,
  core.c, mac.c, fw.c, phy.c), in stages the log names and
  rtw89.stage=N stops after:

    1 power-on: BAR 2, the chip version, the power-on, the efuse (MAC
      address, RFE type, secure boot);
    2 DLE/HFC: the host interface and DMAC functions, the DLE layout
      for the download, the H2C flow control (RealtekWireless.Mac);
    3 PCIe: the rings, the PHY's tunings, the modes, only the command
      channel open (RealtekWireless.Pci);
    4 firmware: the file (rtw89/rtwNNNNx_fw-N.bin, the highest format
      first), the image for the chip version, the download
      (RealtekWireless.FirmwareDownload);
    5 MAC: the system functions, the DMAC/CMAC/TRX initialisation, the
      interrupts, all channels open;
    6 PHY: the BB and RF register tables of the file written;
    7 calibration;
    8 the wlan adapter registered (scans, joins, data).

  Boot options: rtw89.disable=1 (leave them alone), rtw89.poweron=0
  (do not power the chip on: only the firmware file is checked),
  rtw89.stage=N.

  Stopping (restart, rebind, unbind) follows rtw89_pci_remove: the
  firmware's answer and the bring-up after it waited for (a request
  still held is withdrawn), rtw89_core_unregister (the adapter leaves
  the 802.11 layer, whose stop is rtw89_ops_stop: rtw89_core_stop, the
  host interface stopped, the WLAN CPU disabled and the MAC powered
  off), rtw89_pci_free_irq; the removal frees the rings
  (rtw89_pci_clear_resource), the link, the scan and calibration
  state, unmaps BAR 2 and lets the firmware file go (rtw89_core_deinit).
}
unit Drivers.RealtekWireless;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of Realtek's rtw89 Wi-Fi adapters, by device ID;
  rtw89.disable leaves them alone. }
procedure RegisterRealtekWirelessDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.Scheduler,
  Io.Pci,
  Io.Firmware,
  Processes.Thread,
  RealtekWireless.Registers,
  RealtekWireless.Models,
  RealtekWireless.Quotas,
  RealtekWireless.FirmwareFile,
  RealtekWireless.PhyTables,
  RealtekWireless.Device,
  RealtekWireless.Power,
  RealtekWireless.Mac,
  RealtekWireless.Pci,
  RealtekWireless.FirmwareDownload,
  RealtekWireless.MacInit,
  RealtekWireless.Commands,
  RealtekWireless.Phy,
  RealtekWireless.ChannelPlan,
  RealtekWireless.PowerTables,
  RealtekWireless.Channel,
  RealtekWireless.TransmitPower,
  RealtekWireless.Coexistence,
  RealtekWireless.ReceivePaths,
  RealtekWireless.Calibration,
  RealtekWireless.WlanAdapter,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Wireless.Devices;

type
  PRealtekAdapter = ^TRealtekAdapter;
  TRealtekAdapter = record
    Device: TRealtekDevice;
    StageLimit: Integer;
    FirmwareData: PByte;
    FirmwareSize: QWord;
    Firmware: TRealtekFirmware;
    Image: TRealtekImage;
    RegistersBytes: QWord;
    Stopping: Boolean;
    { Signaled when the firmware's answers and the bring-up after them
      are done (what a stop waits for). }
    BringUpEnded: TEvent;
  end;

function PowerOnDisabled: Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue('rtw89.poweron', @Value[0], SizeOf(Value)) and
    ((Value[0] = '0') or ((Value[0] = 'o') and (Value[1] = 'f')));
end;

function StageLimitOption: Integer;
var
  Number: QWord;
begin
  if GetKernelOptionNumber('rtw89.stage', Number) and (Number >= 1) and (Number <= StageRegistered) then
    Result := Number
  else
    Result := StageRegistered;
end;

const
  StageNames: array[StagePowerOn..StageRegistered] of PChar = ('power-on', 'DLE/HFC', 'PCIe', 'firmware', 'MAC',
    'PHY', 'calibration', 'registered');

{ Logs a stage reached; True if the bring-up is to stop there. }
function StageDone(Adapter: PRealtekAdapter; Stage: Integer): Boolean;
begin
  Adapter^.Device.Stage := Stage;
  Say(@Adapter^.Device, 'stage ');
  DebugWriteDecimal(Stage);
  DebugWrite(' (');
  DebugWrite(StageNames[Stage]);
  DebugWrite(') done');
  Result := Stage >= Adapter^.StageLimit;
  if Result then
    DebugWrite('; stopping here (rtw89.stage)');
  SayEnd;
end;

procedure CountWrite(Context: Pointer; Address, Data: LongWord);
begin
end;

{ Logs the image chosen and the register tables (counted for the RFE
  type and CV). }
procedure DescribeFirmware(Adapter: PRealtekAdapter);
var
  Device: PRealtekDevice;
  Index, Count, Path, Written: Integer;
  Pairs: PByte;
begin
  Device := @Adapter^.Device;
  Say(Device, 'firmware ');
  DebugWrite(@Device^.FirmwareName[0]);
  with Adapter^.Image do
    if Valid then
    begin
      DebugWrite(': image ');
      DebugWriteDecimal(ImageType);
      DebugWrite(' for CV ');
      DebugWriteDecimal(Cv);
      DebugWrite(', version ');
      DebugWriteDecimal(Major);
      DebugWrite('.');
      DebugWriteDecimal(Minor);
      DebugWrite('.');
      DebugWriteDecimal(SubVersion);
      DebugWrite('.');
      DebugWriteDecimal(SubIndex);
      DebugWrite(', ');
      DebugWriteDecimal(SectionCount);
      DebugWrite(' sections, ');
      DebugWriteDecimal(Adapter^.Firmware.ElementCount);
      DebugWrite(' elements');
    end
    else
    begin
      DebugWrite(': no usable image (');
      if Problem <> nil then
        DebugWrite(Problem);
      DebugWrite(')');
    end;
  SayEnd;
  for Index := 0 to Adapter^.Firmware.ElementCount - 1 do
    if RegisterTableOf(Adapter^.Firmware.Elements[Index], Pairs, Count, Path) then
    begin
      Say(Device, 'register table ');
      DebugWriteDecimal(Adapter^.Firmware.Elements[Index].Identifier);
      if Path >= 0 then
      begin
        DebugWrite(' (RF path ');
        DebugWriteDecimal(Path);
        DebugWrite(')');
      end;
      DebugWrite(': ');
      DebugWriteDecimal(Count);
      DebugWrite(' pairs');
      if WalkPhyTable(Pairs, Count, Device^.RfeType, Device^.Cv, @CountWrite, nil, Written) then
      begin
        DebugWrite(', ');
        DebugWriteDecimal(Written);
        DebugWrite(' writes for RFE ');
        DebugWriteDecimal(Device^.RfeType);
      end
      else
        DebugWrite(', no variant for this RFE type and CV');
      SayEnd;
    end;
end;

function SelectImage(Adapter: PRealtekAdapter): Boolean;
var
  Device: PRealtekDevice;
begin
  Device := @Adapter^.Device;
  Result := False;
  if not ParseRealtekContainer(Adapter^.FirmwareData, Adapter^.FirmwareSize, Adapter^.Firmware) then
  begin
    SayLine(Device, 'the firmware file is not a valid container');
    Exit;
  end;
  if not (Device^.Model^.PreferCeImage and SelectRealtekImage(Adapter^.FirmwareData, Adapter^.FirmwareSize,
    FirmwareTypeNormalCe, Device^.Cv, Adapter^.Image)) then
    SelectRealtekImage(Adapter^.FirmwareData, Adapter^.FirmwareSize, FirmwareTypeNormal, Device^.Cv, Adapter^.Image);
  DescribeFirmware(Adapter);
  Result := Adapter^.Image.Valid;
  if Result then
  begin
    Device^.FirmwareMajor := Adapter^.Image.Major;
    Device^.FirmwareMinor := Adapter^.Image.Minor;
    Device^.FirmwareSubVersion := Adapter^.Image.SubVersion;
    Device^.FirmwareSubIndex := Adapter^.Image.SubIndex;
    ChooseRealtekPowerTables(Adapter^.Firmware, Device^.RfeType, Device^.PowerTables);
    { The efuse's country (when programmed) chooses the limits' domain. }
    if RegulatoryForCountry(Adapter^.Firmware, Device^.Efuse.CountryCode[0], Device^.Efuse.CountryCode[1],
      Device^.Regulatory) then
    begin
      Say(Device, 'TX power limits of the efuse''s country ');
      DebugWriteCharacter(Device^.Efuse.CountryCode[0]);
      DebugWriteCharacter(Device^.Efuse.CountryCode[1]);
      DebugWrite(' (domains ');
      DebugWriteDecimal(Device^.Regulatory[0]);
      DebugWrite('/');
      DebugWriteDecimal(Device^.Regulatory[1]);
      DebugWrite(')');
      SayEnd;
    end;
    Say(Device, 'TX power tables for RFE ');
    DebugWriteDecimal(Device^.RfeType);
    DebugWrite(': by rate ');
    DebugWriteDecimal(Ord(Device^.PowerTables.ByRate.Present));
    DebugWrite(', limits 2.4/5 GHz ');
    DebugWriteDecimal(Ord(Device^.PowerTables.Limit[0].Present));
    DebugWrite('/');
    DebugWriteDecimal(Ord(Device^.PowerTables.Limit[1].Present));
    DebugWrite(', RU limits ');
    DebugWriteDecimal(Ord(Device^.PowerTables.LimitRu[0].Present));
    DebugWrite('/');
    DebugWriteDecimal(Ord(Device^.PowerTables.LimitRu[1].Present));
    SayEnd;
  end;
end;

{ What rtw89_core_start does after the tables (rtw89_btc_ntfy_init,
  rtw89_phy_dm_init's parts, the PPDU status reports) and the first
  channel. }
function PrepareRadio(Adapter: PRealtekAdapter): Boolean;
var
  Device: PRealtekDevice;
  Channel: TRealtekChannel;
begin
  Device := @Adapter^.Device;
  Result := False;
  if Device^.Model^.Chip <> ChipRtl8852b then
  begin
    SayLine(Device, 'the channel set-up of this chip is not translated yet (only the RTL8852B''s)');
    Exit;
  end;
  InitializeCoexistence(Device);
  SetBbHardware(Device);
  InitializePhyStatus(Device);
  SetTransmitPowerControl(Device);
  TrimPower(Device);
  MakeRealtekChannel(2412, 0, 20, Channel);
  SetRealtekChannel(Device, Channel);
  ConfigureReceivePaths(Device);
  EnablePpduStatus(Device, True);
  Say(Device, 'tuned to channel ');
  DebugWriteDecimal(Device^.Channel.PrimaryChannel);
  DebugWrite(' (RF 0x18 path A 0x');
  DebugWriteHex(RfRead(Device, 0, $18, $FFFFF), 5);
  DebugWrite(', synthesizer ');
  if RfRead(Device, 0, $C5, $8000) <> 0 then
    DebugWrite('locked)')
  else
    DebugWrite('not locked)');
  SayEnd;
  Result := True;
end;

{ rtw89_mac_partial_init and rtw89_mac_init's first part: stages 2-4. }
function BringUpToFirmware(Adapter: PRealtekAdapter): Boolean;
var
  Device: PRealtekDevice;
begin
  Result := False;
  Device := @Adapter^.Device;
  if not PrepareDmacForDownload(Device) then
    Exit;
  if StageDone(Adapter, StageDleHfc) then
    Exit;
  if not AllocateRings(Device) then
  begin
    SayLine(Device, 'no memory for the DMA rings');
    Exit;
  end;
  ConnectInterrupt(Device);
  if not PreparePcie(Device) then
    Exit;
  if StageDone(Adapter, StagePcie) then
    Exit;
  if not DownloadFirmware(Device, Adapter^.Image) then
    Exit;
  if StageDone(Adapter, StageFirmware) then
    Exit;
  if not InitializeMacAfterFirmware(Device) then
    Exit;
  Device^.C2hHandler := @HandleC2h;
  StartInterrupts(Device);
  if StageDone(Adapter, StageMac) then
    Exit;
  if not InitializePhy(Device, Adapter^.Firmware) then
    Exit;
  if not PrepareRadio(Adapter) then
    Exit;
  if StageDone(Adapter, StagePhy) then
    Exit;
  Result := True;
end;

procedure StopAdapter(Adapter: PRealtekAdapter);
begin
  if Adapter^.Device.Running then
    StopInterrupts(@Adapter^.Device);
  if Adapter^.Device.PoweredOn then
  begin
    DisableWlanCpu(@Adapter^.Device);
    PowerOffChip(@Adapter^.Device);
  end;
end;

procedure RunBringUp(Context: Pointer);
var
  Adapter: PRealtekAdapter;
  Device: PRealtekDevice;
begin
  Adapter := PRealtekAdapter(Context);
  Device := @Adapter^.Device;
  if not Device^.Model^.PowerOnTranslated then
  begin
    SayLine(Device, 'the power-on sequence of this chip is not translated yet; only the firmware file was checked');
    Exit;
  end;
  if PowerOnDisabled then
    Exit;
  if not PowerOnChip(Device) then
  begin
    SayLine(Device, 'the power-on sequence did not complete (send this log)');
    Exit;
  end;
  SayLine(Device, 'MAC powered on');
  if StageDone(Adapter, StagePowerOn) then
  begin
    StopAdapter(Adapter);
    Exit;
  end;
  if not BringUpToFirmware(Adapter) then
  begin
    if Device^.Stage < Adapter^.StageLimit then
      Say(Device, 'the bring-up stopped in stage ')
    else
      Say(Device, 'stopped after stage ');
    DebugWriteDecimal(Device^.Stage + Ord(Device^.Stage < Adapter^.StageLimit));
    DebugWrite('; the chip is powered off again');
    SayEnd;
    StopAdapter(Adapter);
    Exit;
  end;
  Say(Device, 'up to the PHY tables: ');
  DebugWriteDecimal(Device^.InterruptCount);
  DebugWrite(' interrupts, ');
  DebugWriteDecimal(Device^.C2hPackets);
  DebugWrite(' C2H packets, ');
  DebugWriteDecimal(Device^.ReceivedPackets);
  DebugWrite(' packets received so far');
  SayEnd;
  InitializeCalibration(Device);
  if StageDone(Adapter, StageCalibration) or Adapter^.Stopping then
  begin
    StopAdapter(Adapter);
    Exit;
  end;
  if not RegisterRealtekAdapter(Device, Device^.Model^.Name) then
  begin
    SayLine(Device, 'the wlan adapter could not be registered; the chip is powered off again');
    StopAdapter(Adapter);
    Exit;
  end;
  StageDone(Adapter, StageRegistered);
end;

{ The bring-up thread: it ends as the kernel's before it says so. }
procedure BringUp(Context: Pointer);
begin
  RunBringUp(Context);
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(PRealtekAdapter(Context)^.BringUpEnded);
end;

procedure RequestNextFirmware(Adapter: PRealtekAdapter); forward;

procedure FirmwareArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PRealtekAdapter;
  Device: PRealtekDevice;
begin
  Adapter := PRealtekAdapter(Context);
  Device := @Adapter^.Device;
  if Data = nil then
  begin
    Dec(Device^.Format);
    if (Device^.Format >= 0) and not Adapter^.Stopping then
    begin
      RequestNextFirmware(Adapter);
      Exit;
    end;
    Say(Device, 'no firmware found (');
    DebugWrite(Device^.Model^.FirmwareBase);
    DebugWrite('*.bin in /lib/firmware; make wifi-firmware, then make system-disk)');
    SayEnd;
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  Adapter^.FirmwareData := Data;
  Adapter^.FirmwareSize := Size;
  if Adapter^.Stopping or not SelectImage(Adapter) then
  begin
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  if CreateSystemThread(@BringUp, Adapter, 12, 'rtw89', False, 64 * 1024) = nil then
  begin
    RunBringUp(Adapter);
    SignalEvent(Adapter^.BringUpEnded);
  end;
end;

procedure RequestNextFirmware(Adapter: PRealtekAdapter);
begin
  RealtekFirmwareName(Adapter^.Device.Model^, Adapter^.Device.Format, @Adapter^.Device.FirmwareName[0]);
  RequestFirmware(@Adapter^.Device.FirmwareName[0], @FirmwareArrived, Adapter);
end;

{ --- Probing ------------------------------------------------------------------------ }

function StartAdapter(Node: PDeviceNode; Pci: PPciDevice; Model: PRealtekModel): Boolean;
var
  Adapter: PRealtekAdapter;
  Device: PRealtekDevice;
  Bar: TPciBar;
begin
  Result := False;
  Adapter := AllocateZeroedKernelMemory(SizeOf(TRealtekAdapter));
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  Device^.Owner := Adapter;
  Device^.Pci := Pci;
  Device^.Model := Model;
  Device^.Quotas := ChipQuotasFor(Model^.Chip);
  Adapter^.StageLimit := StageLimitOption;
  InitializeEvent(Adapter^.BringUpEnded, EventKindNotification, False);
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
  Device^.Cv := ReadMask32(Device, RegSysCfg1, BitChipVerMask);
  if (Model^.Chip = ChipRtl8852a) and (Device^.Cv <= ChipVersionCbv) then
    if Read32(Device, RegGpio07FuncSel) = RegisterDead then
      Device^.Cv := ChipVersionCav
    else
      Device^.Cv := ChipVersionCbv;
  Say(Device, Model^.Name);
  DebugWrite(', chip version ');
  DebugWriteDecimal(Device^.Cv);
  DebugWrite(' (CV ');
  DebugWriteCharacter(Char(Ord('A') + Device^.Cv));
  DebugWrite('), subsystem ');
  DebugWriteHex(PciRead16(Pci, $2C), 4);
  DebugWrite(':');
  DebugWriteHex(PciRead16(Pci, $2E), 4);
  SayEnd;
  { The efuse is read with the chip powered on once, before the firmware
    file arrives (the RFE type chooses the register tables' variants;
    the first power-on sees RFE 0, as in Linux). }
  if Model^.PowerOnTranslated and not PowerOnDisabled then
  begin
    if PowerOnChip(Device) then
    begin
      ReadEfuse(Device);
      PowerOffChip(Device);
    end
    else
      SayLine(Device, 'the power-on sequence did not complete (send this log)');
  end;
  Device^.Format := Model^.FirmwareFormatMaximum;
  RequestNextFirmware(Adapter);
  Result := True;
end;

var
  RealtekWirelessMatches: array[0..RealtekModelCount] of TDeviceMatch;
  RealtekWirelessDescription: TDriverDescription;

function StartRealtekWirelessDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if KernelOptionIsSet('rtw89.disable') then
  begin
    DebugBeginMessage;
    DebugWriteTag('rtw89');
    DebugWrite('10ec:');
    DebugWriteHex(Pci^.DeviceId, 4);
    DebugWriteLine(' left alone (rtw89.disable)');
    DebugEndMessage;
    SetNodeReason(Node, 'left alone (rtw89.disable)');
    Exit(DeviceStartDeclined);
  end;
  if StartAdapter(Node, Pci, PRealtekModel(Node^.Match^.Data)) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

{ --- Stopping ---------------------------------------------------------------------- }

const
  BringUpWaitMilliseconds = 7000;

function StopRealtekWirelessDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Adapter: PRealtekAdapter;
  Device: PRealtekDevice;
begin
  Result := True;
  Adapter := PRealtekAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  Adapter^.Stopping := True;
  if not EventIsSignaled(Adapter^.BringUpEnded) and (WithdrawFirmwareRequests(Adapter) = 0) and
    (WaitForEventWithOptions(Adapter^.BringUpEnded, BringUpWaitMilliseconds, False) <> WaitSignaled) then
  begin
    SayLine(Device, 'the bring-up did not end; not stopped');
    Exit(False);
  end;
  { rtw89_core_unregister_hw: ieee80211_unregister_hw. }
  if not StopRealtekLink(Device) then
  begin
    SayLine(Device, 'the worker did not end; not stopped');
    Exit(False);
  end;
  { rtw89_ops_stop: rtw89_core_stop under rtwdev->mutex. }
  AcquireMutex(WirelessLock);
  StopAdapter(Adapter);
  ReleaseMutex(WirelessLock);
  { rtw89_pci_free_irq. }
  DisconnectInterrupt(Device);
  SayLine(Device, 'stopped; the chip is powered off');
end;

procedure RemoveRealtekWirelessDevice(Node: PDeviceNode);
var
  Adapter: PRealtekAdapter;
  Device: PRealtekDevice;
begin
  Adapter := PRealtekAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  FreeRealtekLink(Device);
  if Device^.ScanState <> nil then
    FreeKernelMemory(Device^.ScanState);
  Device^.ScanState := nil;
  if Device^.CalibrationState <> nil then
    FreeKernelMemory(Device^.CalibrationState);
  Device^.CalibrationState := nil;
  { rtw89_pci_clear_resource: the rings; rtw89_pci_declaim_device. }
  FreeRings(Device);
  if Device^.Registers <> nil then
    UnmapDeviceMemory(Device^.Registers, Adapter^.RegistersBytes);
  Device^.Registers := nil;
  { rtw89_core_deinit's firmware release. }
  if Adapter^.FirmwareData <> nil then
    ReleaseFirmware(Adapter^.FirmwareData);
  Adapter^.FirmwareData := nil;
  Node^.DriverContext := nil;
  FreeKernelMemory(Adapter);
end;

procedure RegisterRealtekWirelessDriver;
var
  Index: Integer;
begin
  for Index := 0 to RealtekModelCount - 1 do
    RealtekWirelessMatches[Index] := PciDeviceMatch(RealtekVendorId, RealtekModels[Index].DeviceId,
      @RealtekModels[Index]);
  RealtekWirelessMatches[RealtekModelCount] := EndOfMatches;
  RegisterPciDriver(RealtekWirelessDescription, 'rtw89', @RealtekWirelessMatches[0], DeviceServiceIoSystem,
    @StartRealtekWirelessDevice);
  RealtekWirelessDescription.StopDevice := @StopRealtekWirelessDevice;
  RealtekWirelessDescription.RemoveDevice := @RemoveRealtekWirelessDevice;
end;

end.
