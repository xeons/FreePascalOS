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
  The SD memory card commands and their arguments (the SD Physical
  Layer specification; Linux's include/linux/mmc/mmc.h and sd.h, and
  the R1 card status of mmc.h).
}
unit Drivers.Mmc.Commands;

{$mode objfpc}

interface

const
  MmcGoIdleState = 0;
  MmcAllSendCid = 2;
  SdSendRelativeAddress = 3;
  SdSwitchFunction = 6;
  MmcSelectCard = 7;
  SdSendInterfaceCondition = 8;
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

implementation

end.
