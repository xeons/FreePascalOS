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

  What this first stage does, as mt76's mt7921 probe does (mt7921/pci.c,
  mt792x_core.c): maps BAR 0; hands the chip to the firmware's power
  control and takes it back for the driver (the LPCR "own" handshake:
  mt792xe_mcu_fw_pmctrl, __mt792xe_mcu_drv_pmctrl); reads the chip id
  and revision through the L1 remap window; loads the ROM patch and the
  RAM code from linux-firmware and parses them (the patch's regions and
  their download modes, the RAM code's trailer and regions). Logged.

  Not done yet (TODO.md): the WFDMA rings, the MCU message channel, the
  patch semaphore and the patch and RAM download (FW_SCATTER), and
  everything after - the connac2 MCU commands, hardware scan, station
  association, keys, power save, regulatory - so no wlan adapter is
  registered for these chips yet. The MT7925 has another address map:
  for it only the firmware files are checked.

  Boot option: mt7921.disable=1 (all of them left alone).
}
unit Drivers.MediatekWireless;

{$mode objfpc}
{$pointermath on}

interface

function InitializeMediatekWirelessAdapters: Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Memory.KernelHeap,
  Memory.DeviceMapping,
  Kernel.Options,
  Kernel.Scheduler,
  Io.Pci,
  Io.Firmware,
  MediatekWireless.FirmwareFile,
  Debug.Output;

const
  ConnOnLpctl = $7C060010;
  LpcrHostSetOwn = $01;
  LpcrHostClearOwn = $02;
  LpcrHostOwnSync = $04;
  HardwareChipId = $70010200;
  HardwareRevision = $70010204;
  HardwareBound = $70010020;
  OwnRetries = 10;

type
  PMediatekAdapter = ^TMediatekAdapter;
  TMediatekAdapter = record
    Pci: PPciDevice;
    Model: PMediatekModel;
    Registers: PByte;
    ChipId: LongWord;
    Revision: LongWord;
    PatchSeen: Boolean;
  end;

procedure Say(Adapter: PMediatekAdapter; Text: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('mt76');
  DebugWriteHex(Adapter^.Pci^.Bus, 2);
  DebugWrite(':');
  DebugWriteHex(Adapter^.Pci^.Device, 2);
  DebugWrite('.');
  DebugWriteDecimal(Adapter^.Pci^.FunctionNumber);
  DebugWrite(' 14c3:');
  DebugWriteHex(Adapter^.Pci^.DeviceId, 4);
  DebugWrite(': ');
  DebugWrite(Text);
end;

procedure SayEnd;
begin
  DebugWriteLine('');
  DebugEndMessage;
end;

function ReadBar(Adapter: PMediatekAdapter; Offset: LongWord): LongWord;
begin
  Result := PLongWord(Adapter^.Registers + Offset)^;
  FullMemoryBarrier;
end;

procedure WriteBar(Adapter: PMediatekAdapter; Offset, Value: LongWord);
begin
  FullMemoryBarrier;
  PLongWord(Adapter^.Registers + Offset)^ := Value;
end;

{ mt7921_rr / mt7921_wr: chip addresses through the map. }
function ReadChip(Adapter: PMediatekAdapter; Address: LongWord): LongWord;
var
  Offset: LongWord;
  UsesRemap: Boolean;
  Remap: Word;
begin
  Result := $FFFFFFFF;
  if not Mt7921BarOffset(Address, Offset, UsesRemap, Remap) then
    Exit;
  if UsesRemap then
  begin
    WriteBar(Adapter, Mt7921RemapL1, (ReadBar(Adapter, Mt7921RemapL1) and $FFFF0000) or Remap);
    ReadBar(Adapter, Mt7921RemapL1);
  end;
  Result := ReadBar(Adapter, Offset);
end;

procedure WriteChip(Adapter: PMediatekAdapter; Address, Value: LongWord);
var
  Offset: LongWord;
  UsesRemap: Boolean;
  Remap: Word;
begin
  if not Mt7921BarOffset(Address, Offset, UsesRemap, Remap) then
    Exit;
  if UsesRemap then
  begin
    WriteBar(Adapter, Mt7921RemapL1, (ReadBar(Adapter, Mt7921RemapL1) and $FFFF0000) or Remap);
    ReadBar(Adapter, Mt7921RemapL1);
  end;
  WriteBar(Adapter, Offset, Value);
end;

{ mt76_poll_msec_tick: the bits under Mask equal to Value within 50 ms. }
function PollChip(Adapter: PMediatekAdapter; Address, Mask, Value: LongWord): Boolean;
var
  Waited: Integer;
begin
  for Waited := 0 to 50 do
  begin
    if (ReadChip(Adapter, Address) and Mask) = Value then
      Exit(True);
    SleepMilliseconds(1);
  end;
  Result := False;
end;

function TakeOwnership(Adapter: PMediatekAdapter): Boolean;
var
  Attempt: Integer;
begin
  { To the firmware first (mt792xe_mcu_fw_pmctrl), then back to the
    driver (__mt792xe_mcu_drv_pmctrl), as the probe does. }
  Result := False;
  for Attempt := 1 to OwnRetries do
  begin
    WriteChip(Adapter, ConnOnLpctl, LpcrHostSetOwn);
    if PollChip(Adapter, ConnOnLpctl, LpcrHostOwnSync, LpcrHostOwnSync) then
      Break;
  end;
  for Attempt := 1 to OwnRetries do
  begin
    WriteChip(Adapter, ConnOnLpctl, LpcrHostClearOwn);
    if PollChip(Adapter, ConnOnLpctl, LpcrHostOwnSync, 0) then
      Exit(True);
  end;
end;

procedure RamArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PMediatekAdapter;
  Firmware: TMediatekFirmware;
begin
  Adapter := PMediatekAdapter(Context);
  if Data = nil then
  begin
    Say(Adapter, 'no RAM code found (');
    DebugWrite(Adapter^.Model^.RamFile);
    DebugWrite('; make wifi-firmware, then make system-disk)');
    SayEnd;
    Exit;
  end;
  Say(Adapter, 'RAM code ');
  if ParseMediatekRam(Data, Size, Firmware) then
  begin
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
  end
  else
    DebugWrite(Firmware.Problem);
  SayEnd;
  FreeKernelMemory(Data);
  Say(Adapter, 'stage one done; this driver does not run the chip yet (see docs/Architecture.md, "MediaTek Wi-Fi")');
  SayEnd;
end;

procedure PatchArrived(Context: Pointer; Data: PByte; Size: QWord);
var
  Adapter: PMediatekAdapter;
  Firmware: TMediatekFirmware;
begin
  Adapter := PMediatekAdapter(Context);
  if Data = nil then
  begin
    Say(Adapter, 'no ROM patch found (');
    DebugWrite(Adapter^.Model^.PatchFile);
    DebugWrite(')');
    SayEnd;
  end
  else
  begin
    Say(Adapter, 'ROM patch ');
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
    end
    else
      DebugWrite(Firmware.Problem);
    SayEnd;
    FreeKernelMemory(Data);
  end;
  RequestFirmware(Adapter^.Model^.RamFile, @RamArrived, Adapter);
end;

function StartAdapter(Pci: PPciDevice; Model: PMediatekModel): Boolean;
var
  Adapter: PMediatekAdapter;
  Bar: TPciBar;
begin
  Result := False;
  Adapter := AllocateZeroedKernelMemory(SizeOf(TMediatekAdapter));
  if Adapter = nil then
    Exit;
  Adapter^.Pci := Pci;
  Adapter^.Model := Model;
  if not PciReadBar(Pci, 0, Bar) or Bar.IsIoPort then
  begin
    Say(Adapter, 'no memory BAR 0');
    SayEnd;
    Exit;
  end;
  PciEnableDevice(Pci, True);
  Adapter^.Registers := MapDeviceMemory(Bar.PhysicalAddress, Bar.SizeInBytes);
  if Adapter^.Registers = nil then
    Exit;
  Say(Adapter, Model^.Name);
  DebugWrite(', BAR 0 ');
  DebugWriteDecimal(Bar.SizeInBytes div 1024);
  DebugWrite(' KiB, subsystem ');
  DebugWriteHex(PciRead16(Pci, $2C), 4);
  DebugWrite(':');
  DebugWriteHex(PciRead16(Pci, $2E), 4);
  SayEnd;
  if Model^.Mt7921Map then
  begin
    if not TakeOwnership(Adapter) then
    begin
      Say(Adapter, 'the driver/firmware ownership handshake failed (LPCR); send this log');
      SayEnd;
    end
    else
    begin
      Adapter^.ChipId := ReadChip(Adapter, HardwareChipId);
      if (Adapter^.ChipId = $7961) and ((ReadChip(Adapter, HardwareBound) and $80) <> 0) then
        Adapter^.ChipId := $7920;
      Adapter^.Revision := (Adapter^.ChipId shl 16) or (ReadChip(Adapter, HardwareRevision) and $FF);
      Say(Adapter, 'driver owns the chip; ASIC revision 0x');
      DebugWriteHex(Adapter^.Revision, 8);
      SayEnd;
    end;
  end
  else
  begin
    Say(Adapter, 'the MT7925''s address map is not translated yet; only the firmware files are checked');
    SayEnd;
  end;
  RequestFirmware(Model^.PatchFile, @PatchArrived, Adapter);
  Result := True;
end;

function InitializeMediatekWirelessAdapters: Integer;
var
  Index: Integer;
  Pci: PPciDevice;
  Model: PMediatekModel;
begin
  Result := 0;
  for Index := 0 to PciDeviceCount - 1 do
  begin
    Pci := PciDeviceAt(Index);
    if Pci^.VendorId <> MediatekVendorId then
      Continue;
    Model := FindMediatekModel(Pci^.DeviceId);
    if Model = nil then
      Continue;
    if KernelOptionIsSet('mt7921.disable') then
    begin
      DebugBeginMessage;
      DebugWriteTag('mt76');
      DebugWrite('14c3:');
      DebugWriteHex(Pci^.DeviceId, 4);
      DebugWriteLine(' left alone (mt7921.disable)');
      DebugEndMessage;
      Continue;
    end;
    if StartAdapter(Pci, Model) then
      Inc(Result);
  end;
end;

end.
