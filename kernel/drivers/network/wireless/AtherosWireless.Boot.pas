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
  Bringing the target up to where the firmware runs (pci.c, core.c,
  hw.c): ath10k_pci_qca6174_chip_reset (cold reset, then the warm
  reset's dance), ath10k_pci_init_config (the target's pipe
  configuration, service map, L1 off, early allocation, EARLY_CFG_DONE),
  ath10k_pci_hif_power_up, the board id from the OTP, then
  ath10k_core_start's BMI part: ath10k_init_configure_target, the board
  data and OTP (ath10k_download_and_run_otp), the firmware image (the
  diagnostic window's segmented download, ath10k_hw_diag_fast_download,
  else BMI's LZ stream) and ath10k_init_uart.
}
unit AtherosWireless.Boot;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.Types;

{ ath10k_pci_qca6174_chip_reset. 0 or a negated error. }
function ResetChip(Device: PAtherosDevice): Integer;
{ ath10k_pci_warm_reset (hif_stop's ath10k_pci_safe_chip_reset). }
function WarmReset(Device: PAtherosDevice): Integer;
{ ath10k_pci_hif_power_up (ASPM saved and cleared first). }
function PowerUp(Device: PAtherosDevice): Integer;
{ ath10k_core_get_board_id_from_otp: 0, -95 (no board id: ignored), or
  an error. }
function ReadBoardIdFromOtp(Device: PAtherosDevice): Integer;
{ ath10k_core_start up to and including ath10k_init_uart (BMI). }
function LoadFirmware(Device: PAtherosDevice): Integer;
{ The saved ASPM bits back (ath10k_pci_hif_start). }
procedure RestoreLinkPowerManagement(Device: PAtherosDevice);

implementation

uses
  AtherosWireless.Bytes,
  Io.Pci,
  AtherosWireless.Registers,
  AtherosWireless.CopyEngine,
  AtherosWireless.FirmwareFile,
  AtherosWireless.Device,
  AtherosWireless.Pipes,
  AtherosWireless.TargetAccess,
  AtherosWireless.Service,
  AtherosWireless.Bmi;

const
  ErrorInvalid = -22;
  ErrorIo = -5;
  ErrorNotSupported = -95;
  ErrorNoData = -61;
  { PCI_EXP_LNKCTL and its ASPM bits; the express capability. }
  LinkControlOffset = $10;
  LinkControlAspm = $0003;
  PciCapabilityExpress = $10;
  { CPU_ADDR_MSB_REGION_VAL, REGION_ACCESS_SIZE_MASK. }
  RegionMask = $000FFFFF;
  { BMI_PARAM_GET_EXT_BOARD_ID, ATH10K_BMI_EBOARD_ID_STATUS_MASK. }
  BmiParameterGetExtendedBoardId = $40000;
  ExtendedBoardIdMask = $FF;

function MsbRegion(Address: LongWord): LongWord; inline;
begin
  Result := (Address and $00F00000) shr 20;
end;

function ResetChip(Device: PAtherosDevice): Integer;
begin
  { ath10k_pci_cold_reset. }
  ColdReset(Device);
  { The chip is kept awake (Linux's pci_ps wakes it before each access
    once its 60 ms sleep timer has put it to sleep, as during the
    reset's 40 ms): the wake request again after the reset. }
  ForceWake(Device);
  Result := WaitForTargetInitialized(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to wait for target after cold reset: ', Result);
    Exit;
  end;
  Result := WarmReset(Device);
end;

function WarmReset(Device: PAtherosDevice): Integer;
begin
  DisableInterrupts(Device);
  WarmResetSi0(Device);
  WarmResetCpu(Device);
  InitializePipes(Device);
  WaitForTargetInitialized(Device);
  WarmResetClearLowFrequencyTimer(Device);
  WarmResetCopyEngines(Device);
  WarmResetCpu(Device);
  InitializePipes(Device);
  Result := WaitForTargetInitialized(Device);
  if Result <> 0 then
    ReportNumber(Device, 'failed to wait for target init: ', Result);
end;

{ ath10k_pci_init_config. }
function InitializeConfiguration(Device: PAtherosDevice): Integer;
var
  PcieState, PipeConfiguration, ServiceMap, Flags, Value: LongWord;
  Buffer: array[0..ServiceMapBytes + TargetPipeConfigurationBytes - 1] of Byte;
begin
  Result := DiagRead32(Device, HostInterestAddress + HostInterestInterconnectState, PcieState);
  if Result <> 0 then
    Exit;
  if PcieState = 0 then
    Exit(ErrorIo);
  Result := DiagRead32(Device, PcieState + PcieStatePipeConfiguration, PipeConfiguration);
  if Result <> 0 then
    Exit;
  if PipeConfiguration = 0 then
    Exit(ErrorIo);
  FillChar(Buffer, SizeOf(Buffer), 0);
  BuildTargetPipeConfiguration(@Buffer[0]);
  Result := DiagWrite(Device, PipeConfiguration, @Buffer[0], TargetPipeConfigurationBytes);
  if Result <> 0 then
    Exit;
  Result := DiagRead32(Device, PcieState + PcieStateServiceMap, ServiceMap);
  if Result <> 0 then
    Exit;
  if ServiceMap = 0 then
    Exit(ErrorIo);
  FillChar(Buffer, SizeOf(Buffer), 0);
  BuildServiceMap(@Buffer[0]);
  Result := DiagWrite(Device, ServiceMap, @Buffer[0], ServiceMapBytes);
  if Result <> 0 then
    Exit;
  Result := DiagRead32(Device, PcieState + PcieStateConfigurationFlags, Flags);
  if Result <> 0 then
    Exit;
  Flags := Flags and not PcieConfigurationEnableL1;
  Result := DiagWrite32(Device, PcieState + PcieStateConfigurationFlags, Flags);
  if Result <> 0 then
    Exit;
  { The early allocation: the IRAM banks. }
  Result := DiagRead32(Device, HostInterestAddress + HostInterestEarlyAllocation, Value);
  if Result <> 0 then
    Exit;
  Value := Value or ((EarlyAllocationMagic shl EarlyAllocationMagicShift) and EarlyAllocationMagicMask);
  Value := Value or (AtherosIramBanks(Device^.Pci^.DeviceId, Device^.ChipId) and EarlyAllocationBanksMask);
  Result := DiagWrite32(Device, HostInterestAddress + HostInterestEarlyAllocation, Value);
  if Result <> 0 then
    Exit;
  Result := DiagRead32(Device, HostInterestAddress + HostInterestOptionFlag2, Value);
  if Result <> 0 then
    Exit;
  Value := Value or HostInterestOptionEarlyConfigurationDone;
  Result := DiagWrite32(Device, HostInterestAddress + HostInterestOptionFlag2, Value);
end;

function PowerUp(Device: PAtherosDevice): Integer;
var
  Express: Word;
begin
  Express := FindPciCapability(Device^.Pci, PciCapabilityExpress);
  Device^.ExpressCapability := Express;
  if Express <> 0 then
  begin
    Device^.LinkControl := PciRead16(Device^.Pci, Express + LinkControlOffset);
    PciWrite16(Device^.Pci, Express + LinkControlOffset, Device^.LinkControl and not LinkControlAspm);
  end;
  Result := ResetChip(Device);
  if Result <> 0 then
  begin
    if FirmwareCrashed(Device) then
    begin
      Report(Device, 'firmware crashed during chip reset');
      ClearFirmwareCrashed(Device);
    end;
    ReportNumber(Device, 'failed to reset chip: ', Result);
    Exit;
  end;
  InitializePipes(Device);
  Result := InitializeConfiguration(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to setup init config: ', Result);
    DeinitializePipes(Device);
    Exit;
  end;
  WakeTargetCpu(Device);
end;

procedure RestoreLinkPowerManagement(Device: PAtherosDevice);
var
  Value: Word;
begin
  if Device^.ExpressCapability = 0 then
    Exit;
  Value := PciRead16(Device^.Pci, Device^.ExpressCapability + LinkControlOffset);
  Value := (Value and not LinkControlAspm) or (Device^.LinkControl and LinkControlAspm);
  PciWrite16(Device^.Pci, Device^.ExpressCapability + LinkControlOffset, Value);
end;

function ReadBoardIdFromOtp(Device: PAtherosDevice): Integer;
var
  Outcome: LongWord;
begin
  if (Device^.Firmware.Otp = nil) or (Device^.Firmware.OtpLength = 0) then
  begin
    Report(Device, 'failed to retrieve board id because of invalid otp');
    Exit(ErrorNoData);
  end;
  if Device^.Identity.BmiIdsValid then
    Exit(0);
  Result := BmiFastDownload(Device, PatchLoadAddress, Device^.Firmware.Otp, Device^.Firmware.OtpLength);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not write otp for board id check: ', Result);
    Exit;
  end;
  Result := BmiExecute(Device, PatchLoadAddress, BmiParameterGetEepromBoardId, Outcome);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not execute otp for board id check: ', Result);
    { The target's own account when it stopped there (Linux finds the
      crash only by its interrupt, which is not on yet). }
    if FirmwareCrashed(Device) then
      ReportFirmwareCrash(Device);
    Exit;
  end;
  Device^.ExtendedBoardIdSupported := (Outcome and BmiExtendedBoardIdSupport) <> 0;
  if ((Outcome and BmiBoardIdStatusMask) <> 0) or ((Outcome and BmiBoardIdFromOtpMask) = 0) then
    Exit(ErrorNotSupported);
  Device^.Identity.BmiIdsValid := True;
  Device^.Identity.BmiBoardId := (Outcome and BmiBoardIdFromOtpMask) shr BmiBoardIdFromOtpShift;
  Device^.Identity.BmiChipId := (Outcome and BmiChipIdFromOtpMask) shr BmiChipIdFromOtpShift;
  Result := 0;
end;

{ ath10k_init_configure_target. }
function ConfigureTarget(Device: PAtherosDevice): Integer;
var
  Value: LongWord;
begin
  Result := BmiWriteHostInterest(Device, HostInterestAppHostInterest, HtcProtocolVersion);
  if Result <> 0 then
    Exit;
  Result := BmiReadHostInterest(Device, HostInterestOptionFlag, Value);
  if Result <> 0 then
    Exit;
  Value := Value or (1 shl HostInterestOptionNumberOfDevicesShift) or
    (HostInterestOptionFirmwareModeAccessPoint shl HostInterestOptionFirmwareModeShift) or
    (1 shl HostInterestOptionMacAddressMethodShift);
  Result := BmiWriteHostInterest(Device, HostInterestOptionFlag, Value);
  if Result <> 0 then
    Exit;
  Result := BmiWriteHostInterest(Device, HostInterestBigEndian, 0);
  if Result <> 0 then
    Exit;
  Result := BmiWriteHostInterest(Device, HostInterestFirmwareSwap, 0);
  if Result <> 0 then
    Exit;
  Result := BmiWriteHostInterest(Device, HostInterestUartPowerParametersExtended, Device^.Pci^.DeviceId);
end;

{ ath10k_core_get_ext_board_id_from_otp: 0 (an extended board id),
  -95 (none). }
function ReadExtendedBoardId(Device: PAtherosDevice; out ExtendedId: LongWord): Integer;
var
  Outcome: LongWord;
begin
  ExtendedId := 0;
  if (Device^.Firmware.Otp = nil) or (Device^.Firmware.OtpLength = 0) then
    Exit(ErrorNoData);
  Result := BmiFastDownload(Device, PatchLoadAddress, Device^.Firmware.Otp, Device^.Firmware.OtpLength);
  if Result <> 0 then
    Exit;
  Result := BmiExecute(Device, PatchLoadAddress, BmiParameterGetExtendedBoardId, Outcome);
  if Result <> 0 then
    Exit;
  if Outcome = 0 then
    Exit(ErrorNotSupported);
  ExtendedId := Outcome and ExtendedBoardIdMask;
end;

{ ath10k_download_board_data with ath10k_push_board_ext_data. }
function DownloadBoardData(Device: PAtherosDevice): Integer;
var
  ExtendedAddress, BoardAddress, Length, ExtendedId: LongWord;
begin
  Result := BmiReadHostInterest(Device, HostInterestBoardExtendedData, ExtendedAddress);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not read board ext data addr: ', Result);
    Exit;
  end;
  if ExtendedAddress <> 0 then
  begin
    if Device^.BoardLength <> BoardDataSize + BoardExtendedDataSize then
    begin
      ReportNumber(Device, 'invalid board (ext) data size: ', Device^.BoardLength);
      Exit(ErrorInvalid);
    end;
    Result := BmiWriteMemory(Device, ExtendedAddress, Device^.Board + BoardDataSize, BoardExtendedDataSize);
    if Result <> 0 then
      Exit;
    Result := BmiWriteHostInterest(Device, HostInterestBoardExtendedData + 4, (BoardExtendedDataSize shl 16) or 1);
    if Result <> 0 then
      Exit;
  end;
  Result := BmiReadHostInterest(Device, HostInterestBoardData, BoardAddress);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not read board data addr: ', Result);
    Exit;
  end;
  Length := Device^.BoardLength;
  if Length > BoardDataSize then
    Length := BoardDataSize;
  Result := BmiWriteMemory(Device, BoardAddress, Device^.Board, Length);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not write board data: ', Result);
    Exit;
  end;
  Result := BmiWriteHostInterest(Device, HostInterestBoardDataInitialized, 1);
  if (Result <> 0) or not Device^.ExtendedBoardIdSupported then
    Exit;
  Result := ReadExtendedBoardId(Device, ExtendedId);
  if Result = ErrorNotSupported then
    Exit(0);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to get extended board id: ', Result);
    Exit;
  end;
  { No eboard entry in board-2.bin and no eboard.bin for these chips:
    ath10k_core_fetch_board_file fails the same way. }
  ReportNumber(Device, 'no extended board data for extended board id ', ExtendedId);
  Result := -2;
end;

{ ath10k_download_and_run_otp (the calibration comes from the OTP: no
  pre-cal, cal file, NVMEM, DT or EEPROM data on these machines). }
function RunOtp(Device: PAtherosDevice): Integer;
var
  Outcome: LongWord;
begin
  Result := DownloadBoardData(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to download board data: ', Result);
    Exit;
  end;
  if (Device^.Firmware.Otp = nil) or (Device^.Firmware.OtpLength = 0) then
  begin
    Report(Device, 'Not running otp, calibration will be incorrect!');
    Exit(0);
  end;
  Result := BmiFastDownload(Device, PatchLoadAddress, Device^.Firmware.Otp, Device^.Firmware.OtpLength);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not write otp: ', Result);
    Exit;
  end;
  Result := BmiExecute(Device, PatchLoadAddress, OtpExecuteParameter, Outcome);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'could not execute otp: ', Result);
    if FirmwareCrashed(Device) then
      ReportFirmwareCrash(Device);
    Exit;
  end;
  if not HasFeature(Device^.Firmware, FeatureIgnoreOtpResult) and (Outcome <> 0) then
  begin
    ReportNumber(Device, 'otp calibration failed: ', Outcome);
    Exit(ErrorInvalid);
  end;
end;

{ ath10k_hw_diag_segment_download (with its MSB region switch). }
function DownloadSegment(Device: PAtherosDevice; Data: PByte; Address, Length: LongWord): Integer;
var
  Offset, Size: LongWord;
begin
  if Address < DramBaseAddress + RegionAccessSizeLimit then
    Exit(DiagWrite(Device, Address, Data, Length));
  Offset := Address and RegionMask;
  MapTargetMemory(Device, MsbRegion(Address));
  if Offset + Length > RegionAccessSizeLimit then
  begin
    Size := RegionAccessSizeLimit - Offset;
    Result := DiagWrite(Device, Address, Data, Size);
    if Result = 0 then
    begin
      MapTargetMemory(Device, MsbRegion(Address) + 1);
      Result := DiagWrite(Device, Address and not RegionMask, Data + Size, Length - Size);
    end;
  end
  else
    Result := DiagWrite(Device, Address, Data, Length);
  MapTargetMemory(Device, MsbRegion(DramBaseAddress));
end;

function ReadLe32(Data: PByte): LongWord; inline;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

{ ath10k_hw_diag_fast_download. }
function DiagFastDownload(Device: PAtherosDevice; Data: PByte; Length: LongWord): Integer;
var
  Left, Address, Size: LongWord;
  Position: PByte;
begin
  if Length < 8 then
    Exit(ErrorInvalid);
  if (ReadLe32(Data) <> SegmentedFileMagic) or (ReadLe32(Data + 4) <> 0) then
    Exit(ErrorInvalid);
  Position := Data + 8;
  Left := Length - 8;
  Result := 0;
  while Left > 0 do
  begin
    if Left < 8 then
      Exit(ErrorInvalid);
    Address := ReadLe32(Position);
    Size := ReadLe32(Position + 4);
    Inc(Position, 8);
    Dec(Left, 8);
    case Size of
      SegmentedFileBeginAddress:
        begin
          Result := BmiSetStart(Device, Address);
          Size := 0;
        end;
      SegmentedFileDone:
        Exit(0);
      SegmentedFileBoardData, SegmentedFileExecute:
        Exit(ErrorInvalid);
    else
      if Size > Left then
        Exit(ErrorInvalid);
      Result := DownloadSegment(Device, Position, Address, Size);
      if Result <> 0 then
        ReportNumber(Device, 'failed to download firmware via diag interface: ', Result);
    end;
    if Result <> 0 then
      Exit;
    Inc(Position, Size);
    Dec(Left, Size);
  end;
end;

{ ath10k_download_fw (no code swap image: refused at load). }
function DownloadFirmware(Device: PAtherosDevice): Integer;
begin
  if Device^.Chip^.DiagDownload then
  begin
    Result := DiagFastDownload(Device, Device^.Firmware.Image, Device^.Firmware.ImageLength);
    if Result = 0 then
      Exit;
    ReportNumber(Device, 'failed to download firmware via diag ce, trying BMI: ', Result);
  end;
  Result := BmiFastDownload(Device, PatchLoadAddress, Device^.Firmware.Image, Device^.Firmware.ImageLength);
end;

function LoadFirmware(Device: PAtherosDevice): Integer;
begin
  StartBmi(Device);
  if Device^.Chip^.EnablesPll then
  begin
    Result := EnablePllClock(Device);
    if Result <> 0 then
      ReportNumber(Device, 'failed to enable PLL clock: ', Result);
  end;
  if ConfigureTarget(Device) <> 0 then
  begin
    Report(Device, 'failed to configure target');
    Exit(ErrorInvalid);
  end;
  Result := RunOtp(Device);
  if Result <> 0 then
  begin
    ReportNumber(Device, 'failed to run otp: ', Result);
    Exit;
  end;
  if HasFeature(Device^.Firmware, FeatureSkipClockInit) then
  begin
    Result := BmiWriteHostInterest(Device, HostInterestSkipClockInit, 1);
    if Result <> 0 then
      Exit;
  end;
  Result := DownloadFirmware(Device);
  if Result <> 0 then
    Exit;
  { ath10k_init_uart: the UART prints off (no uart_pin_workaround on
    PCI). }
  Result := BmiWriteHostInterest(Device, HostInterestSerialEnable, 0);
end;

end.
