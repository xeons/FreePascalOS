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
  The registers of an SD host controller (the SD Host Controller
  Simplified Specification, versions 2.00 and 3.00), and the SD commands
  the driver sends (the SD Physical Layer Simplified Specification).
}
unit Drivers.Sdhci.Registers;

{$mode objfpc}

interface

const
  { --- Registers (offsets in a slot's register block) --- }
  SdhciSystemAddress = $00;
  SdhciBlockSize = $04;
  SdhciBlockCount = $06;
  SdhciArgument = $08;
  SdhciTransferMode = $0C;
  SdhciCommand = $0E;
  SdhciResponse = $10;
  SdhciBufferData = $20;
  SdhciPresentState = $24;
  SdhciHostControl1 = $28;
  SdhciPowerControl = $29;
  SdhciClockControl = $2C;
  SdhciTimeoutControl = $2E;
  SdhciSoftwareReset = $2F;
  SdhciInterruptStatus = $30;
  SdhciErrorStatus = $32;
  SdhciInterruptStatusEnable = $34;
  SdhciInterruptSignalEnable = $38;
  SdhciHostControl2 = $3E;
  SdhciCapabilities = $40;
  SdhciCapabilities1 = $44;
  SdhciMaximumCurrent = $48;
  SdhciAdmaErrorStatus = $54;
  SdhciAdmaAddress = $58;
  SdhciAdmaAddressHigh = $5C;
  SdhciHostVersion = $FE;
  SdhciRegisterSpan = $100;

  { Block size: the SDMA boundary bits (512 KiB) above the size. }
  BlockSizeBoundary512K = $7000;

  { Transfer mode. }
  TransferDmaEnable = $0001;
  TransferBlockCountEnable = $0002;
  TransferAutoCommand12 = $0004;
  TransferRead = $0010;
  TransferMultipleBlocks = $0020;

  { Command register: response kinds and checks. }
  CommandResponseNone = $00;
  CommandResponse136 = $01;
  CommandResponse48 = $02;
  CommandResponse48Busy = $03;
  CommandCrcCheck = $08;
  CommandIndexCheck = $10;
  CommandDataPresent = $20;
  CommandTypeAbort = $C0;
  CommandIndexShift = 8;

  { Present state. }
  PresentCommandInhibit = LongWord(1) shl 0;
  PresentDataInhibit = LongWord(1) shl 1;
  PresentCardInserted = LongWord(1) shl 16;
  PresentCardStable = LongWord(1) shl 17;
  PresentWriteEnabled = LongWord(1) shl 19;
  { DAT[0]'s level (SDHCI_DATA_0_LVL_MASK). }
  PresentData0Level = LongWord(1) shl 20;

  { Host control 1. }
  HostControlFourBitBus = $02;
  HostControlHighSpeed = $04;
  { SDHCI_CTRL_8BITBUS (version 3.00 and later). }
  HostControlEightBitBus = $20;
  HostControlDmaMask = $18;
  HostControlAdma32 = $10;

  { Power control. }
  PowerBusOn = $01;
  PowerVoltage33 = $0E;
  PowerVoltage30 = $0C;
  PowerVoltage18 = $0A;
  { Intel's eMMC reset line, in the power control register
    (sdhci_pci_int_hw_reset). }
  PowerIntelHardwareReset = $10;

  { Clock control. }
  ClockInternalEnable = $0001;
  ClockInternalStable = $0002;
  ClockCardEnable = $0004;

  { Timeout control: the longest (TMCLK x 2^27). }
  TimeoutLongest = $0E;

  { Software reset. }
  ResetAll = $01;
  ResetCommandLine = $02;
  ResetDataLine = $04;

  { Interrupt status (normal in the low half, errors in the high half of
    the 32-bit word at SdhciInterruptStatus). }
  InterruptCommandComplete = LongWord(1) shl 0;
  InterruptTransferComplete = LongWord(1) shl 1;
  InterruptDma = LongWord(1) shl 3;
  InterruptBufferWriteReady = LongWord(1) shl 4;
  InterruptBufferReadReady = LongWord(1) shl 5;
  InterruptCardInsertion = LongWord(1) shl 6;
  InterruptCardRemoval = LongWord(1) shl 7;
  InterruptCard = LongWord(1) shl 8;
  InterruptError = LongWord(1) shl 15;
  ErrorCommandTimeout = LongWord(1) shl 16;
  ErrorCommandCrc = LongWord(1) shl 17;
  ErrorCommandEndBit = LongWord(1) shl 18;
  ErrorCommandIndex = LongWord(1) shl 19;
  ErrorDataTimeout = LongWord(1) shl 20;
  ErrorDataCrc = LongWord(1) shl 21;
  ErrorDataEndBit = LongWord(1) shl 22;
  ErrorCurrentLimit = LongWord(1) shl 23;
  ErrorAutoCommand = LongWord(1) shl 24;
  ErrorAdma = LongWord(1) shl 25;
  ErrorsOfCommand = LongWord($000F0000);
  ErrorsOfData = LongWord($03F00000);
  ErrorsAll = LongWord($FFFF0000);
  { Everything but the card interrupt (SDIO; it is level and not
    cleared by writing it). }
  InterruptsUsed = LongWord($FFFF00FF) and not InterruptCard;

  { Host control 2. }
  HostControl2SignalVoltage18 = $0008;
  { The UHS mode select (SDHCI_CTRL_UHS_MASK, _SDR12 .. _DDR50). }
  HostControl2UhsMask = $0007;
  HostControl2UhsSdr12 = $0000;
  HostControl2UhsSdr25 = $0001;
  HostControl2UhsSdr50 = $0002;
  HostControl2UhsSdr104 = $0003;
  HostControl2UhsDdr50 = $0004;
  { Driver strength (SDHCI_CTRL_DRV_TYPE_MASK; B is 0). }
  HostControl2DriverTypeMask = $0030;
  HostControl2DriverTypeB = $0000;
  HostControl2ExecuteTuning = $0040;
  HostControl2TunedClock = $0080;
  HostControl2PresetValueEnable = $8000;

  { Capabilities. }
  CapabilityBaseClockShift = 8;
  CapabilityAdma2 = LongWord(1) shl 19;
  { SDHCI_MAX_BLOCK_MASK, _SHIFT: 512 << n bytes (3 reserved). }
  CapabilityMaximumBlockShift = 16;
  CapabilityMaximumBlockMask = $3;
  CapabilityHighSpeed = LongWord(1) shl 21;
  CapabilityVoltage33 = LongWord(1) shl 24;
  CapabilityVoltage30 = LongWord(1) shl 25;
  CapabilityVoltage18 = LongWord(1) shl 26;

  { Capabilities 1 (version 3.00 and later). }
  Capability1Sdr50 = LongWord($00000001);
  Capability1Sdr104 = LongWord($00000002);
  Capability1Ddr50 = LongWord($00000004);
  Capability1DriverTypeA = LongWord($00000010);
  Capability1DriverTypeC = LongWord($00000020);
  Capability1DriverTypeD = LongWord($00000040);
  { SDHCI_RETUNING_TIMER_COUNT_MASK (bits 11-8), SDHCI_USE_SDR50_TUNING,
    SDHCI_RETUNING_MODE_MASK (bits 15-14). }
  Capability1RetuningTimerShift = 8;
  Capability1RetuningTimerMask = $F;
  Capability1Sdr50Tuning = LongWord($00002000);
  Capability1RetuningModeShift = 14;
  Capability1RetuningModeMask = $3;
  { SDHCI_TUNING_MODE_1: re-tuning by the timer. }
  TuningMode1 = 0;

  { Maximum current (SDHCI_MAX_CURRENT_330/300/180_MASK, in units of
    SDHCI_MAX_CURRENT_MULTIPLIER mA). }
  MaximumCurrent330Shift = 0;
  MaximumCurrent300Shift = 8;
  MaximumCurrent180Shift = 16;
  MaximumCurrentMultiplier = 4;

  { Host version: the specification version in the low byte. }
  SpecificationVersion200 = 1;
  SpecificationVersion300 = 2;

  { ADMA2 descriptor attributes (32-bit descriptors: attribute and
    length, then the address). }
  AdmaValid = $0001;
  AdmaEnd = $0002;
  AdmaTransfer = $0020;
  AdmaDescriptorBytes = 8;
  { What one descriptor moves at most here (its length field has 16
    bits). }
  AdmaPieceBytes = 32 * 1024;

const
  { The OCR's voltage windows (mmc.h's MMC_VDD_*). }
  OcrVdd165To195 = LongWord($00000080);
  OcrVdd29To31 = LongWord($00060000);
  OcrVdd32To34 = LongWord($00300000);

{ sdhci_setup_host's ocr_avail: the OCR windows of the voltages the
  capabilities name (3.3 V MMC_VDD_32_33 | MMC_VDD_33_34, 3.0 V
  MMC_VDD_29_30 | MMC_VDD_30_31, 1.8 V MMC_VDD_165_195); 3.3 V alone for
  Only33 (a slot whose capabilities name no voltage) or capabilities
  that name none. }
function VoltageWindowsOfCapabilities(Capabilities: LongWord; Only33: Boolean): LongWord;
{ sdhci_get_vdd_value: the power control register's voltage for the OCR
  bit Vdd (PowerVoltage18, 30 or 33), 0 for a bit SDHCI has none for. }
function BusPowerOfVdd(Vdd: Integer): Byte;
{ fls(Windows) - 1, as mmc_power_up makes ios.vdd (0 for none). }
function HighestVddOf(Windows: LongWord): Integer;

implementation

function VoltageWindowsOfCapabilities(Capabilities: LongWord; Only33: Boolean): LongWord;
begin
  Result := 0;
  if Only33 then
    Exit(OcrVdd32To34);
  if (Capabilities and CapabilityVoltage33) <> 0 then
    Result := Result or OcrVdd32To34;
  if (Capabilities and CapabilityVoltage30) <> 0 then
    Result := Result or OcrVdd29To31;
  if (Capabilities and CapabilityVoltage18) <> 0 then
    Result := Result or OcrVdd165To195;
  { Linux refuses such a host ("Hardware doesn't report any support
    voltages"); this driver has always given it 3.3 V. }
  if Result = 0 then
    Result := OcrVdd32To34;
end;

function BusPowerOfVdd(Vdd: Integer): Byte;
begin
  case Vdd of
    { MMC_VDD_165_195; MMC_VDD_20_21 (no 2.0 V in SDHCI: 1.8 V). }
    7, 8:
      Result := PowerVoltage18;
    { MMC_VDD_29_30, MMC_VDD_30_31. }
    17, 18:
      Result := PowerVoltage30;
    { MMC_VDD_32_33, MMC_VDD_33_34, MMC_VDD_34_35, MMC_VDD_35_36. }
    20, 21, 22, 23:
      Result := PowerVoltage33;
  else
    Result := 0;
  end;
end;

function HighestVddOf(Windows: LongWord): Integer;
begin
  Result := 31;
  while (Result > 0) and ((Windows and (LongWord(1) shl Result)) = 0) do
    Dec(Result);
end;

end.
