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
  MediaTek connac2 PCIe Wi-Fi adapters of mt76: MT7921 (14c3:7961,
  0608), MT7922 (14c3:7922, 0616) and MT7925 (14c3:7925, 0717).

  The probe, as mt7921_pci_probe does: BAR 0; the chip handed to the
  firmware's power control and back (LPCR); the chip id and revision;
  the WFSYS reset; the WFDMA rings and interrupts
  (MediatekWireless.Device). Then the ROM patch and the RAM code are
  asked for through Io.Firmware and, once both are in, a thread ("mt76")
  downloads them and brings the chip up (MediatekWireless.BringUp);
  the adapter is registered with the 802.11 layer as wlanN when it is
  ready, with the MAC address the firmware gives
  (MediatekWireless.Station for the routines).

  The MT7925 (connac3: another address map, mt7925/pci.c, and the
  mt7925/mcu.c commands) is recognized and its files checked only.

  Boot options:
    mt7921.disable=1     leave the adapters alone;
    mt7925.stage=N       the MT7925: 1 the probe (ownership through the
                         connac3 map, chip id), 2 the WFSYS reset (all
                         that is translated);
    mt7921.stage=N       stop after stage N, to find where a machine
                         hangs: 1 the probe (ownership, chip id), 2 the
                         WFDMA, 3 the ROM patch, 4 the RAM code, 5 the
                         initialisation (not registered);
    mt7921.powersave=off no power save, the firmware's deep sleep off,
                         no runtime power management;
    mt7921.runtimepm=off the chip is not handed to the firmware while
                         idle;
    mt7921.ht=off, mt7921.vht=off, mt7921.he=off;
    mt7921.fwlog=1       the firmware's log events;
    mt7921.ap=off        no access point or P2P modes;
    mt7921.wowlan=on|magic|disconnect
                         Wake-on-WLAN through suspend to RAM (off by
                         default: the connection ends at suspend).

  Stopping (restart, rebind, unbind) follows mt7921_pci_remove's
  mt7921e_unregister_device: the bring-up waited for (cancel_work_sync
  of init_work; a firmware request still held is withdrawn),
  mt76_unregister_device (the adapter leaves the 802.11 layer), the
  worker ended (ps_work, wake_work), the chip taken back from the
  firmware (__mt792x_mcu_drv_pmctrl), mt792x_dma_cleanup's WFDMA stop,
  mt792x_wfsys_reset, then devm_free_irq. The removal frees the rings,
  the tokens, the reorder pool and the firmware files and unmaps BAR 0
  (MediatekWireless.Teardown).
}
unit Drivers.MediatekWireless;

{$mode objfpc}
{$pointermath on}

interface

{ The driver of MediaTek's MT7921/MT7922/MT7925 Wi-Fi adapters, by
  device ID; mt7921.disable leaves them alone. }
procedure RegisterMediatekWirelessDriver;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Options,
  Kernel.Events,
  Io.Pci,
  Io.Firmware,
  Io.PciMessageInterrupts,
  Processes.Thread,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  MediatekWireless.FirmwareFile,
  MediatekWireless.Device,
  MediatekWireless.Adapter,
  MediatekWireless.BringUp,
  MediatekWireless.Station,
  MediatekWireless.BlockAck,
  MediatekWireless.Worker,
  MediatekWireless.PowerManagement,
  MediatekWireless.Suspend,
  MediatekWireless.Reset,
  MediatekWireless.AccessPoint,
  MediatekWireless.Teardown,
  Io.PowerManagement,
  Kernel.Threads,
  Kernel.Mutex,
  Kernel.LedgerOwners,
  Wireless.AdapterRemoval,
  Debug.Output,
  Io.DeviceMatching,
  Io.DeviceNodes,
  Io.DeviceManager,
  Io.PciBus;

function OptionOff(Name: PChar): Boolean;
var
  Value: array[0..7] of Char;
begin
  Result := GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and ((Value[0] = 'o') and (Value[1] = 'f') or
    (Value[0] = '0'));
end;

function StageOption(Name: PChar): Integer;
var
  Value: array[0..7] of Char;
begin
  Result := StageFull;
  if GetKernelOptionValue(Name, @Value[0], SizeOf(Value)) and (Value[0] in ['1'..'9']) then
    Result := Ord(Value[0]) - Ord('0');
end;

procedure Report(Adapter: PMediatekAdapter; Text: PChar);
begin
  SayDevice(@Adapter^.Device, Text);
  SayEnd;
end;

procedure RegisterAdapter(Adapter: PMediatekAdapter);
var
  Routines: TWirelessDriverRoutines;
  Extensions: TWirelessDriverExtensions;
  OfferModes: Boolean;
begin
  { Access point and P2P (mt7921's AP and P2P GO/client interfaces). }
  OfferModes := not OptionOff('mt7921.ap');
  if OfferModes then
    Adapter^.Capabilities.Flags := Adapter^.Capabilities.Flags or CapabilityAccessPoint or CapabilityPeerToPeer;
  FillMemory(@Routines, SizeOf(Routines), 0);
  Routines.StartScan := @MediatekStartScan;
  Routines.StopScan := @MediatekStopScan;
  Routines.Join := @MediatekJoin;
  Routines.Leave := @MediatekLeave;
  Routines.Associated := @MediatekAssociated;
  Routines.PortAuthorized := @MediatekPortAuthorized;
  Routines.TransmitManagement := @MediatekRoutedTransmitManagement;
  Routines.TransmitData := @MediatekRoutedTransmitData;
  Routines.SetKey := @MediatekRoutedSetKey;
  Routines.RemoveKeys := @MediatekRemoveKeys;
  Routines.SetRadio := @MediatekSetRadio;
  Routines.SetPowerSave := @MediatekSetPowerSave;
  Routines.GetLinkInfo := @MediatekGetLinkInfo;
  Adapter^.Wireless := RegisterWirelessAdapter(Routines, Adapter, Adapter^.Address, Adapter^.Name,
    Adapter^.Capabilities);
  if Adapter^.Wireless = nil then
  begin
    Report(Adapter, 'the wireless adapter could not be registered');
    Exit;
  end;
  if OfferModes then
  begin
    MediatekDriverExtensions(Extensions);
    SetWirelessDriverExtensions(Adapter^.Wireless, Extensions);
  end;
end;

procedure RunBringUp(Context: Pointer);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Context);
  if Adapter^.Stopping then
    Exit;
  if not BringUpAdapter(Adapter) then
  begin
    Adapter^.Failed := True;
    Exit;
  end;
  if not Adapter^.Running then
    Exit;
  if Adapter^.Stage <= StageInitialized then
  begin
    Report(Adapter, 'stopped before registering (mt7921.stage)');
    Exit;
  end;
  if Adapter^.Stopping then
    Exit;
  StartMediatekWorker(Adapter);
  RegisterAdapter(Adapter);
  { hw_init_done: mt792x_reset's requests go to the reset work. }
  StartMediatekChipReset(Adapter, Adapter^.Node);
  RegisterPowerHandler('mt76', PowerStageDevices, @SuspendMediatekAdapter, @ResumeMediatekAdapter, Adapter);
end;

{ The bring-up thread: it ends as the kernel's before it says so. }
procedure BringUp(Context: Pointer);
begin
  RunBringUp(Context);
  EnterLedgerOwner(LedgerOwnerKernel);
  SignalEvent(PMediatekAdapter(Context)^.BringUpEnded);
end;

procedure RamArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PMediatekAdapter;
  Firmware: TMediatekFirmware;
begin
  Adapter := PMediatekAdapter(Context);
  if Adapter^.Stopping then
  begin
    if Data <> nil then
      ReleaseFirmware(Data);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  if Data = nil then
  begin
    SayDevice(@Adapter^.Device, 'no RAM code found (');
    DebugWrite(Adapter^.Device.Model^.RamFile);
    DebugWrite('; make wifi-firmware, then make system-disk)');
    SayEnd;
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  SayDevice(@Adapter^.Device, 'RAM code ');
  if not ParseMediatekRam(Data, Size, Firmware) then
  begin
    DebugWrite(Firmware.Problem);
    SayEnd;
    FreeKernelMemory(Data);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  DebugWrite(@Firmware.Version[0]);
  DebugWrite(', built ');
  DebugWrite(@Firmware.BuildDate[0]);
  DebugWrite(', chip 0x');
  DebugWriteHex(Firmware.ChipId, 2);
  DebugWrite(' ECO ');
  DebugWriteDecimal(Firmware.EcoCode);
  DebugWrite(', ');
  DebugWriteDecimal(Firmware.RegionCount);
  DebugWrite(' regions');
  SayEnd;
  MoveMemory(@Adapter^.FirmwareVersion[0], @Firmware.Version[0], SizeOf(Firmware.Version));
  Adapter^.RamData := Data;
  Adapter^.RamSize := Size;
  if (Adapter^.PatchData = nil) or not Adapter^.Device.Model^.Mt7921Map or (Adapter^.Stage <= StageDma) then
  begin
    if not Adapter^.Device.Model^.Mt7921Map then
      Report(Adapter, 'stage one only for the MT7925 (connac3 is not translated yet)')
    else if Adapter^.Stage <= StageDma then
      Report(Adapter, 'stopped after the WFDMA (mt7921.stage)');
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  if CreateSystemThread(@BringUp, Adapter, 12, 'mt76', False) = nil then
  begin
    RunBringUp(Adapter);
    SignalEvent(Adapter^.BringUpEnded);
  end;
end;

procedure PatchArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PMediatekAdapter;
  Firmware: TMediatekFirmware;
begin
  Adapter := PMediatekAdapter(Context);
  if Adapter^.Stopping then
  begin
    if Data <> nil then
      ReleaseFirmware(Data);
    SignalEvent(Adapter^.BringUpEnded);
    Exit;
  end;
  if Data = nil then
  begin
    SayDevice(@Adapter^.Device, 'no ROM patch found (');
    DebugWrite(Adapter^.Device.Model^.PatchFile);
    DebugWrite(')');
    SayEnd;
  end
  else
  begin
    SayDevice(@Adapter^.Device, 'ROM patch ');
    if ParseMediatekPatch(Data, Size, Firmware) then
    begin
      DebugWrite('version 0x');
      DebugWriteHex(Firmware.PatchVersion, 8);
      DebugWrite(', hardware/software 0x');
      DebugWriteHex(Firmware.HardwareSoftwareVersion, 8);
      DebugWrite(', built ');
      DebugWrite(@Firmware.BuildDate[0]);
      DebugWrite(', ');
      DebugWriteDecimal(Firmware.RegionCount);
      DebugWrite(' regions');
      Adapter^.PatchData := Data;
      Adapter^.PatchSize := Size;
    end
    else
    begin
      DebugWrite(Firmware.Problem);
      FreeKernelMemory(Data);
    end;
    SayEnd;
  end;
  RequestFirmware(Adapter^.Device.Model^.RamFile, @RamArrived, Adapter);
end;

{ The MT7925 (connac3) as far as it is translated: its address map
  (MediatekWireless.Connac3Map), the LPCR ownership handshake, the chip
  id and revision, the WFSYS reset (mt7925.stage=2). Its WFDMA layout
  (data ring 0, commands 15, download 16; events on receive ring 0,
  data on 2), the connac3 MCU commands (mt7925/mcu.c) and TXD/RXD are
  not yet: False stops here, the firmware files are still checked. }
function ProbeConnac3(Adapter: PMediatekAdapter): Boolean;
var
  Device: PMediatekDevice;
begin
  Device := @Adapter^.Device;
  Result := False;
  if not TakeOwnership(Device) then
  begin
    Report(Adapter, 'the driver/firmware ownership handshake failed (LPCR); send this log');
    Exit;
  end;
  ReadChipRevision(Device);
  SayDevice(Device, 'driver owns the chip (connac3 map); ASIC revision 0x');
  DebugWriteHex(Device^.Revision, 8);
  SayEnd;
  if Adapter^.Stage <= StageProbe then
  begin
    Report(Adapter, 'stopped after the probe (mt7925.stage)');
    Exit(True);
  end;
  if not ResetWfsys(Device) then
    Report(Adapter, 'the WFSYS reset did not complete (connac3, 0x7c000140)')
  else
    Report(Adapter, 'WFSYS reset done (connac3); the WFDMA and commands are not translated yet');
  Result := True;
end;

function StartAdapter(Node: PDeviceNode; Pci: PPciDevice; Model: PMediatekModel): Boolean;
var
  Adapter: PMediatekAdapter;
  Device: PMediatekDevice;
begin
  Result := False;
  Adapter := AllocateZeroedKernelMemory(SizeOf(TMediatekAdapter));
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  InitializeEvent(Adapter^.BringUpEnded, EventKindNotification, False);
  Node^.DriverContext := Adapter;
  if not OpenDevice(Device, Pci, Model) then
  begin
    DebugBeginMessage;
    DebugWriteTag('mt76');
    DebugWriteLine('BAR 0 could not be mapped');
    DebugEndMessage;
    Exit;
  end;
  Adapter^.Name := Model^.Name;
  if Model^.Mt7921Map then
    Adapter^.Stage := StageOption('mt7921.stage')
  else
    Adapter^.Stage := StageOption('mt7925.stage');
  Adapter^.NoHt := OptionOff('mt7921.ht');
  Adapter^.NoVht := OptionOff('mt7921.vht');
  Adapter^.NoHe := OptionOff('mt7921.he');
  Adapter^.PowerSaveAllowed := not OptionOff('mt7921.powersave');
  Adapter^.RuntimePowerManagement := Adapter^.PowerSaveAllowed and not OptionOff('mt7921.runtimepm');
  Adapter^.FirmwareLog := KernelOptionIsSet('mt7921.fwlog');
  Adapter^.LastSignal := -90;
  Adapter^.Scratch := AllocateKernelMemory(ScratchBytes);
  InitializeEvent(Adapter^.RocDone, EventKindSynchronization, False);
  InitializeMediatekBlockAck(Adapter);
  Device^.EventHandler := @HandleMediatekEvent;
  Device^.PacketHandler := @HandleMediatekPacket;
  Device^.WakeRequest := @RequestMediatekWake;
  Device^.HandlerContext := Adapter;
  Adapter^.Node := Node;
  SayDevice(Device, Model^.Name);
  DebugWrite(', subsystem ');
  DebugWriteHex(PciRead16(Pci, $2C), 4);
  DebugWrite(':');
  DebugWriteHex(PciRead16(Pci, $2E), 4);
  SayEnd;
  if Model^.Mt7921Map then
  begin
    if not TakeOwnership(Device) then
    begin
      Report(Adapter, 'the driver/firmware ownership handshake failed (LPCR); send this log');
      Exit;
    end;
    ReadChipRevision(Device);
    SayDevice(Device, 'driver owns the chip; ASIC revision 0x');
    DebugWriteHex(Device^.Revision, 8);
    SayEnd;
    if Adapter^.Stage <= StageProbe then
    begin
      Report(Adapter, 'stopped after the probe (mt7921.stage)');
      SignalEvent(Adapter^.BringUpEnded);
      Exit(True);
    end;
    if not ResetWfsys(Device) then
    begin
      Report(Adapter, 'the WFSYS reset did not complete');
      Exit;
    end;
    if not StartDma(Device) then
      Exit;
    SayDevice(Device, 'WFDMA up: ');
    case Device^.InterruptKind of
      PciInterruptExtendedMessage: DebugWrite('MSI-X');
      PciInterruptMessage: DebugWrite('MSI');
    else
      DebugWrite('no interrupt, polled');
    end;
    DebugWrite(', ');
    DebugWriteDecimal(DataRingEntries);
    DebugWrite(' data, ');
    DebugWriteDecimal(McuRingEntries);
    DebugWrite(' command, ');
    DebugWriteDecimal(FirmwareRingEntries);
    DebugWrite(' download descriptors');
    SayEnd;
  end
  else if not ProbeConnac3(Adapter) then
  begin
    SignalEvent(Adapter^.BringUpEnded);
    Exit(True);
  end;
  RequestFirmware(Model^.PatchFile, @PatchArrived, Adapter);
  Result := True;
end;

var
  MediatekWirelessMatches: array[0..MediatekModelCount] of TDeviceMatch;
  MediatekWirelessDescription: TDriverDescription;

function StartMediatekWirelessDevice(Node: PDeviceNode): TDeviceStartStatus;
var
  Pci: PPciDevice;
begin
  Pci := PciOfNode(Node);
  if KernelOptionIsSet('mt7921.disable') then
  begin
    DebugBeginMessage;
    DebugWriteTag('mt76');
    DebugWrite('14c3:');
    DebugWriteHex(Pci^.DeviceId, 4);
    DebugWriteLine(' left alone (mt7921.disable)');
    DebugEndMessage;
    SetNodeReason(Node, 'left alone (mt7921.disable)');
    Exit(DeviceStartDeclined);
  end;
  if StartAdapter(Node, Pci, PMediatekModel(Node^.Match^.Data)) then
    Result := DeviceStartOk
  else
    Result := DeviceStartFailed;
end;

{ --- Stopping ---------------------------------------------------------------------- }

const
  BringUpWaitMilliseconds = 10000;

function StopMediatekWirelessDevice(Node: PDeviceNode; Reason: TDeviceStopReason): Boolean;
var
  Adapter: PMediatekAdapter;
  Device: PMediatekDevice;
begin
  Result := True;
  Adapter := PMediatekAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  Device := @Adapter^.Device;
  Adapter^.Stopping := True;
  { cancel_work_sync(&dev->reset_work). }
  StopMediatekChipReset(Adapter);
  { cancel_work_sync(&dev->init_work). }
  if not EventIsSignaled(Adapter^.BringUpEnded) and (WithdrawFirmwareRequests(Adapter) = 0) and
    (WaitForEventWithOptions(Adapter^.BringUpEnded, BringUpWaitMilliseconds, False) <> WaitSignaled) then
  begin
    Report(Adapter, 'the bring-up did not end; not stopped');
    Exit(False);
  end;
  { mt76_unregister_device. }
  if Adapter^.Wireless <> nil then
    UnregisterWirelessAdapter(Adapter^.Wireless);
  { cancel_delayed_work_sync(&pm->ps_work), cancel_work_sync(&pm->wake_work). }
  if not StopMediatekWorker(Adapter) then
  begin
    Report(Adapter, 'the worker did not end; not stopped');
    Exit(False);
  end;
  UnregisterPowerHandlersWith(Adapter);
  { __mt792x_mcu_drv_pmctrl: the chip the driver's again. }
  AcquireMutex(WirelessLock);
  WakeMediatekAdapter(Adapter);
  Adapter^.Running := False;
  ReleaseMutex(WirelessLock);
  if Device^.RingsAllocated then
  begin
    { mt792x_dma_cleanup's WFDMA stop, mt792x_wfsys_reset. }
    StopDma(Device);
    ResetWfsys(Device);
  end;
  { devm_free_irq. }
  DisconnectDeviceInterrupt(Device);
  Report(Adapter, 'stopped');
end;

procedure RemoveMediatekWirelessDevice(Node: PDeviceNode);
var
  Adapter: PMediatekAdapter;
begin
  Adapter := PMediatekAdapter(Node^.DriverContext);
  if Adapter = nil then
    Exit;
  FreeMediatekAdapter(Adapter);
  Node^.DriverContext := nil;
  FreeKernelMemory(Adapter);
end;

procedure RegisterMediatekWirelessDriver;
var
  Index: Integer;
  Count: Integer;
begin
  Count := 0;
  for Index := 0 to MediatekModelCount - 1 do
    if MediatekModels[Index].Name <> nil then
    begin
      MediatekWirelessMatches[Count] := PciDeviceMatch(MediatekVendorId, MediatekModels[Index].DeviceId,
        @MediatekModels[Index]);
      Inc(Count);
    end;
  MediatekWirelessMatches[Count] := EndOfMatches;
  RegisterPciDriver(MediatekWirelessDescription, 'mt7921', @MediatekWirelessMatches[0], DeviceServiceIoSystem,
    @StartMediatekWirelessDevice);
  MediatekWirelessDescription.StopDevice := @StopMediatekWirelessDevice;
  MediatekWirelessDescription.RemoveDevice := @RemoveMediatekWirelessDevice;
end;

end.
