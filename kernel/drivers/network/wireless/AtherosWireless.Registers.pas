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
  The registers, addresses and chip parameters of the QCA6174 family
  (QCA6174, QCA6164, QCA9377) that ath10k's hw.c, hw.h, pci.h, ce.h and
  targaddrs.h give: qca6174_regs, qca6174_values, qcax_ce_regs, the host
  interest area, the PLL tables (qca6174_clk) and the hw_params entries
  of the PCI chips (ath10k_hw_params_list), matched as
  ath10k_init_hw_params matches them (the target version BMI reports and
  the PCI device ID).
}
unit AtherosWireless.Registers;

{$mode objfpc}

interface

const
  QualcommAtherosVendor = $168C;
  Qca6174DeviceId = $003E;
  Qca6164DeviceId = $0041;
  Qca9377DeviceId = $0042;

  { qca6174_regs. }
  RtcSocBase = $00000800;
  RtcWmacBase = $00001000;
  SocCoreBase = $0003A000;
  CopyEngineWrapperBase = $00034000;
  CopyEngine0Base = $00034400;
  CopyEngineStride = $400;
  SocResetControlSi0Reset = $00000000;
  SocResetControlCopyEngineReset = $00000001;
  SocResetControlCpuWarmReset = $00000040;
  SocChipIdAddress = $000000F0;
  FirmwareIndicatorAddress = $0003A028;
  PcieLocalBase = $00080000;
  CopyEngineSummaryMessageShift = 8;
  CopyEngineSummaryMessageMask = $0000FF00;
  PcieInterruptFirmwareMask = $00000400;
  PcieInterruptCopyEngineMaskAll = $0007F800;
  PcieInterruptClearAddress = $00000014;
  CpuPllInitAddress = $00404020;
  CpuSpeedAddress = $00404024;
  CoreClockDivideAddress = $00404028;

  { qca6174_values. }
  RtcStateOn = 3;
  CopyEngineCount = 8;
  TargetCopyEngineConfigCount = 7;
  CopyEngineMetaDataMask = $FFFC;
  CopyEngineMetaDataShift = 2;

  { hw.h: the PCIe local and SoC registers. }
  RtcStateAddress = $0000;
  RtcStateMask = $00000007;
  PcieSocWakeAddress = $0004;
  PcieSocWakeOn = $00000001;
  PcieSocWakeReset = $00000000;
  SocGlobalResetAddress = $0008;
  SocResetControlAddress = $00000000;
  SocLowFrequencyTimerControl0 = $00000050;
  SocLowFrequencyTimerEnable = $00000004;
  SocChipIdRevisionShift = 8;
  SocChipIdRevisionMask = $00000F00;
  CoreControlAddress = $0000;
  CoreControlCpuInterrupt = $00002000;
  CoreControlPcieRegister31 = $00000800;
  PcieInterruptEnableAddress = $0008;
  PcieInterruptCauseAddress = $000C;
  FirmwareRamConfigAddress = $0018;
  FirmwareIndicatorEventPending = 1;
  FirmwareIndicatorInitialized = 2;
  DramBaseAddress = $00400000;
  RegionAccessSizeLimit = $100000;

  { The PLL (hw.h, hw.c's ath10k_hw_qca6174_enable_pll_clock). }
  SocCpuClockOffset = $00000020;
  SocCpuClockStandardMask = $00000003;
  SocCoreClockControlOffset = $00000114;
  SocCoreClockControlDivideMask = $00000007;
  EfuseOffset = $0000032C;
  EfuseCrystalSelectShift = 8;
  EfuseCrystalSelectMask = $00000700;
  BasebandPllConfigOffset = $000002F4;
  BasebandPllFractionMask = $0003FFFF;
  BasebandPllOutputDivideShift = 18;
  BasebandPllOutputDivideMask = $001C0000;
  WlanPllSettleOffset = $0018;
  WlanPllSettleTimeMask = $000007FF;
  WlanPllControlOffset = $0014;
  WlanPllControlDivideMask = $000003FF;
  WlanPllControlReferenceDivideShift = 10;
  WlanPllControlReferenceDivideMask = $00003C00;
  WlanPllControlBypassMask = $00010000;
  WlanPllControlNoPowerDownShift = 18;
  WlanPllControlNoPowerDownMask = $00040000;
  RtcSyncStatusOffset = $0244;
  RtcSyncStatusPllChanging = $00000020;

  { qcax_ce_regs: offsets from a copy engine's base. }
  CopyEngineSourceRingBase = $00;
  CopyEngineSourceRingSize = $04;
  CopyEngineDestinationRingBase = $08;
  CopyEngineDestinationRingSize = $0C;
  CopyEngineControl1 = $10;
  CopyEngineHostInterruptEnable = $2C;
  CopyEngineWatermarkStatus = $30;
  CopyEngineMiscInterruptEnable = $34;
  CopyEngineSourceWriteIndex = $3C;
  CopyEngineDestinationWriteIndex = $40;
  CopyEngineCurrentSourceReadIndex = $44;
  CopyEngineCurrentDestinationReadIndex = $48;
  CopyEngineSourceWatermark = $4C;
  CopyEngineDestinationWatermark = $50;
  { CTRL1: dmax in bits 15:0, the byte swap of the source ring bit 16,
    of the destination ring bit 17. }
  CopyEngineControl1DmaxMask = $0000FFFF;
  CopyEngineControl1SourceSwap = $00010000;
  CopyEngineControl1DestinationSwap = $00020000;
  CopyEngineCopyComplete = $00000001;
  CopyEngineWatermarkMask = $0000001E;
  CopyEngineMiscErrorMask = $000007E0;
  { Watermark registers: low mark bits 31:16, high mark 15:0. }
  CopyEngineWatermarkLowMask = $FFFF0000;
  CopyEngineWatermarkHighMask = $0000FFFF;

  { The host interest area (targaddrs.h, QCA988X_HOST_INTEREST_ADDRESS
    and struct host_interest's offsets). }
  HostInterestAddress = $00400800;
  HostInterestAppHostInterest = $00;
  HostInterestOptionFlag = $10;
  HostInterestSerialEnable = $14;
  HostInterestSkipClockInit = $20;
  HostInterestBigEndian = $44;
  HostInterestBoardData = $54;
  HostInterestBoardDataInitialized = $58;
  HostInterestDesiredBaudRate = $60;
  HostInterestDebugUartTransmitPin = $80;
  HostInterestBoardExtendedData = $AC;
  HostInterestUartPowerParametersExtended = $BC;
  HostInterestOptionFlag2 = $CC;
  HostInterestInterconnectState = $F8;
  HostInterestEarlyAllocation = $100;
  HostInterestFirmwareSwap = $104;

  HostInterestOptionNumberOfDevicesShift = 9;
  HostInterestOptionFirmwareModeAccessPoint = 2;
  HostInterestOptionFirmwareModeShift = 12;
  HostInterestOptionMacAddressMethodShift = 3;
  HostInterestOptionFirmwareBridgeShift = 4;
  HostInterestOptionFirmwareSubmodeShift = 20;
  HostInterestOptionEarlyConfigurationDone = $10;
  EarlyAllocationMagic = $6D8A;
  EarlyAllocationMagicShift = 16;
  EarlyAllocationMagicMask = $FFFF0000;
  EarlyAllocationBanksMask = $0000000F;
  HtcProtocolVersion = $0002;
  { struct pcie_state: pipe_cfg_addr, svc_to_pipe_map, ..., config_flags. }
  PcieStatePipeConfiguration = 0;
  PcieStateServiceMap = 4;
  PcieStateConfigurationFlags = 32;
  PcieConfigurationEnableL1 = $00000001;

  { BMI (bmi.h, enum bmi_cmd_id). Named apart from the Bmi* routines:
    inside a function its own name is its result, so a command named
    like its routine sent the result (0) instead. }
  BmiCommandDone = 1;
  BmiCommandReadMemory = 2;
  BmiCommandWriteMemory = 3;
  BmiCommandExecute = 4;
  BmiCommandSetAppStart = 5;
  BmiCommandReadSocRegister = 6;
  BmiCommandWriteSocRegister = 7;
  BmiCommandGetTargetInfo = 8;
  { bmi_resp.get_target_info: le32 len, version, type. }
  BmiTargetInfoResponseBytes = 12;
  BmiTargetInfoVersionOffset = 4;
  BmiTargetInfoTypeOffset = 8;
  BmiCommandLzStreamStart = 13;
  BmiCommandLzData = 14;
  BmiMaximumDataSize = 256;
  BmiTimeoutMilliseconds = 3000;
  BmiParameterGetEepromBoardId = $10;
  BmiBoardIdFromOtpMask = $7C00;
  BmiBoardIdFromOtpShift = 10;
  BmiChipIdFromOtpMask = $18000;
  BmiChipIdFromOtpShift = 15;
  BmiExtendedBoardIdSupport = $40000;
  BmiBoardIdStatusMask = $FF;
  SegmentedFileMagic = $544D4753;
  SegmentedFileDone = $FFFFFFFF;
  SegmentedFileBoardData = $FFFFFFFE;
  SegmentedFileBeginAddress = $FFFFFFFD;
  SegmentedFileExecute = $FFFFFFFC;

  { Chip revisions (hw.h, SOC_CHIP_ID's revision field). }
  Qca6174Revision10 = 0;
  Qca6174Revision11 = 1;
  Qca6174Revision13 = 2;
  Qca6174Revision21 = 4;
  Qca6174Revision22 = 5;
  Qca6174Revision30 = 8;
  Qca6174Revision31 = 9;
  Qca6174Revision32 = 10;
  Qca9377Revision10 = 0;
  Qca9377Revision11 = 1;

  { Timeouts (pci.c, pci.h). }
  TargetWaitMilliseconds = 3000;
  PcieWakeTimeoutMicroseconds = 30000;
  PcieWakeLateMicroseconds = 10000;
  DiagTransferLimit = 2048;
  DiagAccessTimeoutMicroseconds = 10000;
  DiagAccessWaitMicroseconds = 50;

type
  TAtherosClockParameters = record
    ReferenceClock: LongWord;
    Divide: LongWord;
    Fraction: LongWord;
    SettleTime: LongWord;
    ReferenceDivide: LongWord;
    OutputDivide: LongWord;
  end;

  { The hw_params entry of a chip. }
  TAtherosChip = record
    Name: PChar;
    DeviceId: Word;
    TargetVersion: LongWord;
    { hw_params.fw.dir, under /lib/firmware. }
    Directory: PChar;
    { qca6174_ops: enable_pll_clk. }
    EnablesPll: Boolean;
    { fw_diag_ce_download. }
    DiagDownload: Boolean;
    TargetCpuFrequency: LongWord;
    SupportsPeerStatsInfo: Boolean;
  end;
  PAtherosChip = ^TAtherosChip;

const
  PatchLoadAddress = $1234;
  OtpExecuteParameter = 0;
  BoardDataSize = 8192;
  BoardExtendedDataSize = 0;
  CalibrationDataLength = 8124;

  AtherosClockCount = 8;
  AtherosClocks: array[0..AtherosClockCount - 1] of TAtherosClockParameters = (
    (ReferenceClock: 48000000; Divide: $E; Fraction: $2AAA8; SettleTime: 2400; ReferenceDivide: 0; OutputDivide: 1),
    (ReferenceClock: 19200000; Divide: $24; Fraction: $2AAA8; SettleTime: 960; ReferenceDivide: 0; OutputDivide: 1),
    (ReferenceClock: 24000000; Divide: $1D; Fraction: $15551; SettleTime: 1200; ReferenceDivide: 0; OutputDivide: 1),
    (ReferenceClock: 26000000; Divide: $1B; Fraction: $4EC4; SettleTime: 1300; ReferenceDivide: 0; OutputDivide: 1),
    (ReferenceClock: 37400000; Divide: $12; Fraction: $34B49; SettleTime: 1870; ReferenceDivide: 0; OutputDivide: 1),
    (ReferenceClock: 38400000; Divide: $12; Fraction: $15551; SettleTime: 1920; ReferenceDivide: 0; OutputDivide: 1),
    (ReferenceClock: 40000000; Divide: $12; Fraction: $26665; SettleTime: 2000; ReferenceDivide: 0; OutputDivide: 1),
    (ReferenceClock: 52000000; Divide: $1B; Fraction: $4EC4; SettleTime: 2600; ReferenceDivide: 0; OutputDivide: 1));

  AtherosChipCount = 6;
  AtherosChips: array[0..AtherosChipCount - 1] of TAtherosChip = (
    (Name: 'qca6164 hw2.1'; DeviceId: Qca6164DeviceId; TargetVersion: $05010000; Directory: 'ath10k/QCA6174/hw2.1';
      EnablesPll: False; DiagDownload: False; TargetCpuFrequency: 0; SupportsPeerStatsInfo: False),
    (Name: 'qca6174 hw2.1'; DeviceId: Qca6174DeviceId; TargetVersion: $05010000; Directory: 'ath10k/QCA6174/hw2.1';
      EnablesPll: False; DiagDownload: False; TargetCpuFrequency: 0; SupportsPeerStatsInfo: False),
    (Name: 'qca6174 hw3.0'; DeviceId: Qca6174DeviceId; TargetVersion: $05020000; Directory: 'ath10k/QCA6174/hw3.0';
      EnablesPll: False; DiagDownload: False; TargetCpuFrequency: 0; SupportsPeerStatsInfo: False),
    (Name: 'qca6174 hw3.2'; DeviceId: Qca6174DeviceId; TargetVersion: $05030000; Directory: 'ath10k/QCA6174/hw3.0';
      EnablesPll: True; DiagDownload: True; TargetCpuFrequency: 176000000; SupportsPeerStatsInfo: True),
    (Name: 'qca9377 hw1.0'; DeviceId: Qca9377DeviceId; TargetVersion: $05020000; Directory: 'ath10k/QCA9377/hw1.0';
      EnablesPll: False; DiagDownload: False; TargetCpuFrequency: 0; SupportsPeerStatsInfo: False),
    (Name: 'qca9377 hw1.1'; DeviceId: Qca9377DeviceId; TargetVersion: $05020001; Directory: 'ath10k/QCA9377/hw1.0';
      EnablesPll: True; DiagDownload: True; TargetCpuFrequency: 176000000; SupportsPeerStatsInfo: False));

{ ath10k_init_hw_params: the entry for the PCI device and the target
  version; nil if Linux has none. }
function FindAtherosChip(DeviceId: Word; TargetVersion: LongWord): PAtherosChip;
{ ath10k_pci_chip_is_supported (ath10k_pci_supp_chips). }
function AtherosChipSupported(DeviceId: Word; ChipId: LongWord): Boolean;
{ ath10k_pci_get_num_banks. }
function AtherosIramBanks(DeviceId: Word; ChipId: LongWord): LongWord;
{ The registers of copy engine Engine. }
function CopyEngineBase(Engine: Integer): LongWord;
{ ath10k_bmi_get_target_info's reading of the answer (Length bytes came):
  False (-EIO, "invalid get_target_info response length") when it is
  shorter than bmi_resp.get_target_info, else its version and type (the
  words after the length word). }
function DecodeBmiTargetInformation(Response: PByte; Length: LongWord; out Version, TargetType: LongWord): Boolean;

implementation

function ReadLe32(Data: PByte): LongWord;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function DecodeBmiTargetInformation(Response: PByte; Length: LongWord; out Version, TargetType: LongWord): Boolean;
begin
  Version := 0;
  TargetType := 0;
  Result := Length >= BmiTargetInfoResponseBytes;
  if not Result then
    Exit;
  Version := ReadLe32(Response + BmiTargetInfoVersionOffset);
  TargetType := ReadLe32(Response + BmiTargetInfoTypeOffset);
end;

function FindAtherosChip(DeviceId: Word; TargetVersion: LongWord): PAtherosChip;
var
  Index: Integer;
begin
  for Index := 0 to AtherosChipCount - 1 do
    if (AtherosChips[Index].DeviceId = DeviceId) and (AtherosChips[Index].TargetVersion = TargetVersion) then
      Exit(@AtherosChips[Index]);
  Result := nil;
end;

function RevisionOf(ChipId: LongWord): LongWord;
begin
  Result := (ChipId and SocChipIdRevisionMask) shr SocChipIdRevisionShift;
end;

function AtherosChipSupported(DeviceId: Word; ChipId: LongWord): Boolean;
var
  Revision: LongWord;
begin
  Revision := RevisionOf(ChipId);
  case DeviceId of
    Qca6164DeviceId, Qca6174DeviceId:
      Result := Revision in [Qca6174Revision21, Qca6174Revision22, Qca6174Revision30, Qca6174Revision31,
        Qca6174Revision32];
    Qca9377DeviceId:
      Result := Revision in [Qca9377Revision10, Qca9377Revision11];
  else
    Result := False;
  end;
end;

function AtherosIramBanks(DeviceId: Word; ChipId: LongWord): LongWord;
begin
  Result := 1;
  case DeviceId of
    Qca6164DeviceId, Qca6174DeviceId:
      case RevisionOf(ChipId) of
        Qca6174Revision10, Qca6174Revision11, Qca6174Revision21, Qca6174Revision22:
          Result := 3;
        Qca6174Revision13:
          Result := 2;
        Qca6174Revision30, Qca6174Revision31, Qca6174Revision32:
          Result := 9;
      end;
    Qca9377DeviceId:
      Result := 9;
  end;
end;

function CopyEngineBase(Engine: Integer): LongWord;
begin
  Result := CopyEngine0Base + LongWord(Engine) * CopyEngineStride;
end;

end.
