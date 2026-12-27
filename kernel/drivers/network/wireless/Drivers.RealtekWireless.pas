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
  Wireless.Devices,
  RealtekWireless.AdapterBringUp;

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
