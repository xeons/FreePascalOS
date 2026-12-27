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
  The RTL8821C's firmware download and the chip information read with
  its help, as rtw88's mac.c and main.c do them:

    - __rtw_download_firmware: the size check, LTE coex register 0x38
      kept, the WLAN CPU off, the six registers backed up and set for
      the download (HIQ to high priority, CR to TX DMA only, H2CQ full,
      0x200 pages to the high queue, the beacon function off), the
      platform reset, DMEM, IMEM (and EMEM) in 4 KiB pieces through the
      reserved page and the DDMA channel 0 with its checksum, the
      registers restored, FW_DW_RDY, the CPU on, 0x38 restored, FW_READY
      waited for, the rings reset;
    - rtw_chip_parameter_setup (SYS_CFG1's cut and RF type),
      rtw_chip_efuse_info_setup (MAC power on, C2H_HW_FEATURE_DUMP, the
      firmware, the physical efuse read as rtw_dump_physical_efuse_map
      does, the logical map, the hardware feature report, the RFE check,
      then power off).
}
unit RealtekWirelessAc.Firmware;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ ltecoex_read_reg and ltecoex_reg_write: the indirect LTE coexistence
  window (0x1700). }
function LteCoexRead(Device: PAcDevice; Offset: Word; out Value: LongWord): Boolean;
function LteCoexWrite(Device: PAcDevice; Offset: Word; Value: LongWord): Boolean;
{ rtw_download_firmware with Device^.FirmwareData. }
function DownloadFirmware(Device: PAcDevice): Boolean;
{ rtw_chip_parameter_setup. }
procedure SetupChipParameters(Device: PAcDevice);
{ rtw_chip_efuse_info_setup: leaves the MAC off. }
function SetupEfuseInformation(Device: PAcDevice): Boolean;

implementation

uses
  Memory.KernelHeap,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.FirmwareFile,
  RealtekWirelessAc.EfuseMap,
  RealtekWirelessAc.Power,
  RealtekWirelessAc.Pci,
  RealtekWirelessAc.Commands;

type
  TBackup = record
    Length: Byte;
    Offset: LongWord;
    Value: LongWord;
  end;

function LteCoexRead(Device: PAcDevice; Offset: Word; out Value: LongWord): Boolean;
begin
  Value := 0;
  if not CheckHardwareReady(Device, ChipLteCoexControl, LtecoexReady, 1) then
    Exit(False);
  Write32(Device, ChipLteCoexControl, $800F0000 or Offset);
  Value := Read32(Device, ChipLteCoexReadData);
  Result := True;
end;

function LteCoexWrite(Device: PAcDevice; Offset: Word; Value: LongWord): Boolean;
begin
  if not CheckHardwareReady(Device, ChipLteCoexControl, LtecoexReady, 1) then
    Exit(False);
  Write32(Device, ChipLteCoexWriteData, Value);
  Write32(Device, ChipLteCoexControl, $C00F0000 or Offset);
  Result := True;
end;

procedure EnableWlanCpu(Device: PAcDevice; Enable: Boolean);
begin
  if Enable then
  begin
    Set8(Device, RegRsvCtrl + 1, BitWlmcuIoif);
    Set8(Device, RegSysFuncEn + 1, BitFenCpuen);
  end
  else
  begin
    Clear8(Device, RegSysFuncEn + 1, BitFenCpuen);
    Clear8(Device, RegRsvCtrl + 1, BitWlmcuIoif);
  end;
end;

procedure BackupRegisters(Device: PAcDevice; out Backup: array of TBackup);
var
  Value: Byte;
begin
  Backup[0].Length := 1;
  Backup[0].Offset := RegTxdmaPqMap + 1;
  Backup[0].Value := Read8(Device, RegTxdmaPqMap + 1);
  Write8(Device, RegTxdmaPqMap + 1, RtwDmaMappingHigh shl 6);
  Backup[1].Length := 1;
  Backup[1].Offset := RegCr;
  Backup[1].Value := Read8(Device, RegCr);
  Backup[2].Length := 4;
  Backup[2].Offset := RegH2cqCsr;
  Backup[2].Value := BitH2cqFull;
  Write8(Device, RegCr, BitHciTxdmaEn or BitTxdmaEn);
  Write32(Device, RegH2cqCsr, BitH2cqFull);
  Backup[3].Length := 2;
  Backup[3].Offset := RegFifopageInfo1;
  Backup[3].Value := Read16(Device, RegFifopageInfo1);
  Backup[4].Length := 4;
  Backup[4].Offset := RegRqpnCtrl2;
  Backup[4].Value := Read32(Device, RegRqpnCtrl2) or BitLdRqpn;
  Write16(Device, RegFifopageInfo1, $200);
  Write32(Device, RegRqpnCtrl2, Backup[4].Value);
  Value := Read8(Device, RegBcnCtrl);
  Backup[5].Length := 1;
  Backup[5].Offset := RegBcnCtrl;
  Backup[5].Value := Value;
  Write8(Device, RegBcnCtrl, (Value and not BitEnBcnFunction) or BitDisTsfUdt);
end;

{ rtw_restore_reg. }
procedure RestoreRegisters(Device: PAcDevice; constref Backup: array of TBackup);
var
  Index: Integer;
begin
  for Index := 0 to High(Backup) do
    case Backup[Index].Length of
      1: Write8(Device, Backup[Index].Offset, Byte(Backup[Index].Value));
      2: Write16(Device, Backup[Index].Offset, Word(Backup[Index].Value));
      4: Write32(Device, Backup[Index].Offset, Backup[Index].Value);
    end;
end;

procedure ResetPlatform(Device: PAcDevice);
begin
  Clear8(Device, RegCpuDmemCon + 2, BitWlPlatformRst shr 16);
  Clear8(Device, RegSysClkCtrl + 1, BitCpuClkEn shr 8);
  Set8(Device, RegCpuDmemCon + 2, BitWlPlatformRst shr 16);
  Set8(Device, RegSysClkCtrl + 1, BitCpuClkEn shr 8);
end;

function DownloadThroughDdma(Device: PAcDevice; Source, Destination, Length: LongWord; First: Boolean): Boolean;
var
  Control: LongWord;
begin
  if not CheckHardwareReady(Device, RegDdmaCh0ctrl, BitDdmach0Own, 0) then
    Exit(False);
  Control := BitDdmach0ChksumEn or BitDdmach0Own or (Length and BitMaskDdmach0Dlen);
  if not First then
    Control := Control or BitDdmach0ChksumCont;
  Write32(Device, RegDdmaCh0sa, Source);
  Write32(Device, RegDdmaCh0da, Destination);
  Write32(Device, RegDdmaCh0ctrl, Control);
  Result := CheckHardwareReady(Device, RegDdmaCh0ctrl, BitDdmach0Own, 0);
end;

function CheckChecksum(Device: PAcDevice; Address: LongWord): Boolean;
var
  Control: Byte;
begin
  Control := Read8(Device, RegMcufwCtrl);
  if (Read32(Device, RegDdmaCh0ctrl) and BitDdmach0ChksumSts) <> 0 then
  begin
    if Address < OcpbaseDmem88xx then
      Control := (Control or BitImemDwOk) and not BitImemChksumOk
    else
      Control := (Control or BitDmemDwOk) and not BitDmemChksumOk;
    Write8(Device, RegMcufwCtrl, Control);
    SayLine(Device, 'invalid fw checksum');
    Exit(False);
  end;
  if Address < OcpbaseDmem88xx then
    Control := Control or BitImemDwOk or BitImemChksumOk
  else
    Control := Control or BitDmemDwOk or BitDmemChksumOk;
  Write8(Device, RegMcufwCtrl, Control);
  Result := True;
end;

function DownloadToMemory(Device: PAcDevice; Data: PByte; Source, Destination, Size: LongWord): Boolean;
var
  Offset, Residue, PacketSize: LongWord;
  First: Boolean;
begin
  Offset := 0;
  First := True;
  Residue := Size;
  Write32(Device, RegDdmaCh0ctrl, Read32(Device, RegDdmaCh0ctrl) or BitDdmach0ResetChksumSts);
  while Residue <> 0 do
  begin
    if Residue >= MaximumFirmwareChunk then
      PacketSize := MaximumFirmwareChunk
    else
      PacketSize := Residue;
    if not WriteReservedPageData(Device, Word(Source shr 7), Data + Offset, PacketSize) then
    begin
      SayLine(Device, 'failed to download rsvd page');
      Exit(False);
    end;
    if not DownloadThroughDdma(Device, OcpbaseTxbuf88xx + Source + ChipTransmitPacketDescriptorBytes,
      Destination + Offset, PacketSize, First) then
      Exit(False);
    First := False;
    Inc(Offset, PacketSize);
    Dec(Residue, PacketSize);
  end;
  Result := CheckChecksum(Device, Destination);
end;

function StartDownload(Device: PAcDevice; constref Header: TAcFirmwareHeader): Boolean;
var
  Data: PByte;
begin
  Data := Device^.FirmwareData;
  Write16(Device, RegMcufwCtrl, (Read16(Device, RegMcufwCtrl) and $3800) or BitMcufwdlEn);
  Result := DownloadToMemory(Device, Data + FirmwareHeaderSize, 0, Header.DmemAddress and not (LongWord(1) shl 31),
    Header.DmemBytes);
  if not Result then
    Exit;
  Result := DownloadToMemory(Device, Data + FirmwareHeaderSize + Header.DmemBytes, 0,
    Header.ImemAddress and not (LongWord(1) shl 31), Header.ImemBytes);
  if not Result or (Header.EmemBytes = 0) then
    Exit;
  Result := DownloadToMemory(Device, Data + FirmwareHeaderSize + Header.DmemBytes + Header.ImemBytes, 0,
    Header.EmemAddress and not (LongWord(1) shl 31), Header.EmemBytes);
end;

procedure EndDownload(Device: PAcDevice);
var
  Control: Word;
begin
  Write32(Device, RegTxdmaStatus, BtiPageOvf);
  Control := Read16(Device, RegMcufwCtrl);
  if (Control and BitCheckSumOk) <> BitCheckSumOk then
    Exit;
  Write16(Device, RegMcufwCtrl, (Control or BitFwDwRdy) and not BitMcufwdlEn);
end;

function ValidateDownload(Device: PAcDevice): Boolean;
begin
  Result := CheckHardwareReady(Device, RegMcufwCtrl, FwReadyMask, FwReady);
  if not Result then
  begin
    if (Read32(Device, RegFwDbg7) and FwKeyMask) = IllegalKeyGroup then
      SayLine(Device, 'invalid fw key');
    SayValue(Device, 'firmware not ready, MCUFW_CTRL', Read32(Device, RegMcufwCtrl));
  end;
end;

function DownloadFirmware(Device: PAcDevice): Boolean;
var
  Header: TAcFirmwareHeader;
  Backup: array[0..DownloadBackupCount - 1] of TBackup;
  LteCoexSaved: LongWord;
begin
  Result := False;
  if not ParseFirmwareHeader(Device^.FirmwareData, Device^.FirmwareSize, Header) or
    not FirmwareSizeValid(Header, Device^.FirmwareSize) then
  begin
    SayLine(Device, 'invalid firmware size');
    Exit;
  end;
  Device^.FirmwareVersion := Header.Version;
  Device^.FirmwareSubVersion := Header.SubVersion;
  Device^.FirmwareSubIndex := Header.SubIndex;
  Device^.FirmwareFeatures := Header.Features;
  Device^.FirmwareH2cVersion := Header.H2cVersion;
  if not LteCoexRead(Device, LteCoexCtrl, LteCoexSaved) then
  begin
    SayLine(Device, 'LTE coex register 0x38 not ready');
    Exit;
  end;
  EnableWlanCpu(Device, False);
  BackupRegisters(Device, Backup);
  ResetPlatform(Device);
  if StartDownload(Device, Header) then
  begin
    RestoreRegisters(Device, Backup);
    EndDownload(Device);
    EnableWlanCpu(Device, True);
    if LteCoexWrite(Device, LteCoexCtrl, LteCoexSaved) and ValidateDownload(Device) then
    begin
      SetupHostInterface(Device);
      Device^.H2cLastBox := 0;
      Device^.H2cSequence := 0;
      Device^.FirmwareReady := True;
      Exit(True);
    end;
  end;
  Clear8(Device, RegMcufwCtrl, BitMcufwdlEn);
  Set8(Device, RegSysFuncEn + 1, BitFenCpuen);
end;

procedure SetupChipParameters(Device: PAcDevice);
var
  Version: LongWord;
begin
  Version := Read32(Device, RegSysCfg1);
  Device^.CutVersion := (Version shr 12) and $0F;
  if (Version and BitRfTypeId) <> 0 then
  begin
    Device^.RfType := Rf2t2r;
    Device^.RfPathCount := 2;
  end
  else
  begin
    Device^.RfType := Rf1t1r;
    Device^.RfPathCount := 1;
  end;
  Device^.ReceiveConfiguration := Device^.ReceiveConfiguration or BitVhtDack;
end;

function ReadPhysicalEfuse(Device: PAcDevice; Map: PByte): Boolean;
var
  Control, Address, Count: LongWord;
begin
  WriteMask32(Device, RegLdoEfuseCtrl, BitMaskEfuseBankSel, 0);
  { rtw8821c_cfg_ldo25(false). }
  Write8(Device, RegLdoEfuseCtrl + 3, Read8(Device, RegLdoEfuseCtrl + 3) and not $80);
  Control := Read32(Device, RegEfuseCtrl);
  for Address := 0 to EfusePhysicalBytes - 1 do
  begin
    Control := Control and not (BitMaskEfData or BitsEfAddr);
    Control := Control or ((Address and BitMaskEfAddr) shl BitShiftEfAddr);
    Write32(Device, RegEfuseCtrl, Control and not BitEfFlag);
    Count := 1000000;
    repeat
      WaitMicroseconds(1);
      Control := Read32(Device, RegEfuseCtrl);
      Dec(Count);
      if Count = 0 then
        Exit(False);
    until (Control and BitEfFlag) <> 0;
    Map[Address] := Byte(Control and BitMaskEfData);
  end;
  Result := True;
end;

{ rtw_hw_config_rf_ant_num and the nss check of rtw_dump_hw_feature. }
function DumpHardwareFeature(Device: PAcDevice): Boolean;
var
  Report: array[0..HardwareFeatureBytes - 1] of Byte;
  Capability: THardwareCapability;
  Index: Integer;
begin
  if Read8(Device, RegC2hevt) <> C2hHwFeatureReport then
  begin
    SayLine(Device, 'failed to read hw feature report');
    Exit(False);
  end;
  for Index := 0 to HardwareFeatureBytes - 1 do
    Report[Index] := Read8(Device, RegC2hevt + 2 + LongWord(Index));
  Write8(Device, RegC2hevt, 0);
  ParseHardwareFeature(@Report[0], Capability);
  Device^.HardwareCapabilityBandwidth := Capability.Bandwidths;
  Device^.HardwareCapabilityInterface := Capability.Interface_;
  Device^.HardwareCapabilityProtocol := Capability.Protocol;
  Device^.HardwareCapabilityAntennas := Capability.AntennaCount;
  if (Capability.AntennaCount <> 0) and (Capability.AntennaCount < Device^.RfPathCount) and
    (Capability.AntennaCount = 1) then
  begin
    Device^.RfType := Rf1t1r;
    Device^.RfPathCount := 1;
  end;
  Device^.HardwareCapabilityStreams := Capability.Streams;
  if (Capability.Streams = 0) or (Capability.Streams > Device^.RfPathCount) then
    Device^.HardwareCapabilityStreams := Device^.RfPathCount;
  Result := True;
end;

function SetupEfuseInformation(Device: PAcDevice): Boolean;
var
  Physical, Logical: PByte;
begin
  Result := False;
  SetupHostInterface(Device);
  if not PowerOnMac(Device) then
    Exit;
  Write8(Device, RegC2hevt, C2hHwFeatureDump);
  if not DownloadFirmware(Device) then
  begin
    SayLine(Device, 'failed to download firmware');
    PowerOffMac(Device);
    Exit;
  end;
  Physical := AllocateKernelMemory(EfusePhysicalBytes);
  Logical := AllocateKernelMemory(EfuseLogicalBytes);
  if (Physical <> nil) and (Logical <> nil) then
  begin
    if not ReadPhysicalEfuse(Device, Physical) then
      SayLine(Device, 'failed to dump efuse physical map')
    else if not BuildLogicalMap(Physical, EfusePhysicalBytes, EfuseProtectedBytes, Logical, EfuseLogicalBytes) then
      SayLine(Device, 'failed to dump efuse logical map')
    else
    begin
      ParseLogicalMap(Logical, Device^.Efuse);
      if DumpHardwareFeature(Device) then
      begin
        if not RfeSupported(Device^.Efuse.RfeOption) then
          SayValue(Device, 'rfe isn''t supported', Device^.Efuse.RfeOption)
        else
          Result := True;
      end;
    end;
  end;
  if Physical <> nil then
    FreeKernelMemory(Physical);
  if Logical <> nil then
    FreeKernelMemory(Logical);
  { rtw_chip_efuse_disable. }
  StopHostInterface(Device);
  PowerOffMac(Device);
  Device^.FirmwareReady := False;
end;

end.
