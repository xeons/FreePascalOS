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
}

{
  The SD memory card and MMC (eMMC) commands and their arguments (the
  SD Physical Layer specification, JEDEC's eMMC standard; Linux's
  include/linux/mmc/mmc.h and sd.h, and the R1 card status of mmc.h),
  and the extended CSD's bytes the mmc core reads and switches.
}
unit Drivers.Mmc.Commands;

{$mode objfpc}

interface

const
  MmcGoIdleState = 0;
  MmcSendOperatingCondition = 1;
  MmcAllSendCid = 2;
  SdSendRelativeAddress = 3;
  { MMC: the host gives the card its address (MMC_SET_RELATIVE_ADDR). }
  MmcSetRelativeAddress = 3;
  SdSwitchFunction = 6;
  { MMC: write a byte of the extended CSD (MMC_SWITCH, R1b). }
  MmcSwitch = 6;
  MmcSelectCard = 7;
  SdSendInterfaceCondition = 8;
  { MMC: read the extended CSD (MMC_SEND_EXT_CSD, 512 bytes). }
  MmcSendExtendedCsd = 8;
  MmcSendCsd = 9;
  MmcStopTransmission = 12;
  MmcSendStatus = 13;
  MmcSetBlockLength = 16;
  MmcReadSingleBlock = 17;
  MmcReadMultipleBlocks = 18;
  MmcWriteBlock = 24;
  MmcWriteMultipleBlocks = 25;
  MmcApplicationCommand = 55;
  { After MmcApplicationCommand. }
  SdAppSetBusWidth = 6;
  SdAppSendOperatingCondition = 41;
  SdAppSendScr = 51;

  { CMD8's argument: 2.7-3.6 V and the check pattern. }
  SdInterfaceConditionArgument = $1AA;
  { ACMD41: high capacity supported (SD_OCR_CCS), 2.7-3.6 V, ready. }
  SdOcrHighCapacity = LongWord(1) shl 30;
  SdOcrVoltages = LongWord($00FF8000);
  SdOcrReady = LongWord(1) shl 31;

  { ACMD6's argument (SD_BUS_WIDTH_4). }
  SdBusWidth4 = 2;
  { CMD6: switch (mode 1), function group 1 to function 1 (high speed). }
  SdSwitchHighSpeedArgument = LongWord($80FFFFF1);
  SdSwitchStatusBytes = 64;
  SdScrBytes = 8;

  SdBlockSize = 512;

  { MMC's OCR: sector addressing offered and answered (bit 30), the card
    done powering up (MMC_CARD_BUSY). }
  MmcOcrSectorMode = LongWord(1) shl 30;
  MmcOcrReady = LongWord(1) shl 31;
  { MMC_SWITCH's argument: MMC_SWITCH_MODE_WRITE_BYTE, the byte's index
    and value, EXT_CSD_CMD_SET_NORMAL. }
  MmcSwitchWriteByte = 3;
  MmcCommandSetNormal = 1;
  { The R1 status's switch error (R1_SWITCH_ERROR). }
  MmcStatusSwitchError = LongWord(1) shl 7;

  MmcExtendedCsdBytes = 512;
  { Extended CSD bytes (EXT_CSD_*). }
  ExtCsdPartitionSupport = 160;
  ExtCsdEraseGroupDefinition = 175;
  ExtCsdPartitionConfig = 179;
  ExtCsdErasedMemoryContent = 181;
  ExtCsdBusWidth = 183;
  ExtCsdHighSpeedTiming = 185;
  ExtCsdRevision = 192;
  ExtCsdStructure = 194;
  ExtCsdCardType = 196;
  ExtCsdPowerClass52At195 = 200;
  ExtCsdPowerClass26At195 = 201;
  ExtCsdPowerClass52At360 = 202;
  ExtCsdPowerClass26At360 = 203;
  ExtCsdSectorCount = 212;
  ExtCsdSleepAwakeTimeout = 217;
  ExtCsdHighCapacityWriteProtectGroupSize = 221;
  ExtCsdEraseTimeoutMultiplier = 223;
  ExtCsdHighCapacityEraseGroupSize = 224;
  ExtCsdSecureTrimMultiplier = 229;
  ExtCsdSecureEraseMultiplier = 230;
  ExtCsdSecureFeatureSupport = 231;
  ExtCsdTrimMultiplier = 232;
  ExtCsdPowerClass200At195 = 236;
  ExtCsdPowerClass200At360 = 237;
  ExtCsdPowerClassDdr52At195 = 238;
  ExtCsdPowerClassDdr52At360 = 239;
  ExtCsdPowerClassDdr200At360 = 253;
  { EXT_CSD_PART_CONFIG_ACC_MASK: the partition accessed (0: user). }
  ExtCsdPartitionAccessMask = 7;
  { EXT_CSD_CARD_TYPE_HS_26, _HS_52. }
  ExtCsdCardTypeHigh26 = 1;
  ExtCsdCardTypeHigh52 = 2;
  { EXT_CSD_BUS_WIDTH_1, _4, _8; EXT_CSD_TIMING_HS. }
  ExtCsdBusWidth1 = 0;
  ExtCsdBusWidth4 = 1;
  ExtCsdBusWidth8 = 2;
  ExtCsdTimingHighSpeed = 1;

implementation

end.
