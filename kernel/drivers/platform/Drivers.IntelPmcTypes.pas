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
  The Intel PMC core driver's types and core.h's constants (Linux 7.3.7's
  drivers/platform/x86/intel/pmc/core.h and core.c): a bit map names
  the IP blocks, lanes, signals or LTR registers behind one register's
  bits (struct pmc_bit_map); a register map is one PMC's offsets and
  maps (struct pmc_reg_map); a device info is one CPU generation's
  (struct pmc_dev_info). The generations' tables are written from
  Linux's files by scripts/intel-pmc-maps.py (Drivers.IntelPmcSpt to
  Drivers.IntelPmcNvl, Drivers.IntelPmcModels). Plain Pascal: the
  host test uses it.
}
unit Drivers.IntelPmcTypes;

{$mode objfpc}

interface

const
  SlpS0ResidencyCounterMask = $FFFFFFFF;
  PmcBaseAddressDefault = $FE000000;
  MaximumPmcCount = 3;
  S0ixBlockSize = 4;

  LpmHeaderOffset = 1;
  LpmRegisterCount = 28;
  LpmModeOffset = 1;

  SptPmcPciDeviceId = $9D21;
  SptPmcBaseAddressOffset = $48;
  SptPmcPmStatusOffset = $1C;
  SptPmcMtpmcOffset = $20;
  SptPmcMfpmcOffset = $38;
  SptPmcMphyCoreStatus0 = $1143;
  SptPmcMphyCoreStatus1 = $1142;
  SptPmcMphyCommonStatus0 = $1155;
  SptPmcMmioRegisterLength = $1000;
  PmcBaseAddressMask = not QWord(SptPmcMmioRegisterLength - 1);
  MtpmcMask = $FFFF0000;
  PpfearMaximumEntries = 13;
  SptPmcMessageFullStatusBit = $18;
  MessageRetries = 100;
  SptPmcVric1SlpS0LowVoltageEnable = LongWord(1) shl 13;
  SptPmcVric1CrystalShutdownQualificationDisable = LongWord(1) shl 22;

  CnpPmcLatchSlpS0Events = LongWord(1) shl 31;

  LtrDecodedValueMask = $3FF;
  LtrDecodedScaleShift = 10;
  LtrDecodedScaleMask = $7;
  LtrRequirementSnoop = LongWord(1) shl 15;
  LtrRequirementNonSnoop = LongWord(1) shl 31;

  LpmMaximumModeCount = 8;
  LpmStatusLatchMode = LongWord(1) shl 31;

  Etr3Cf9GlobalReset = LongWord(1) shl 20;
  Etr3Cf9Lock = LongWord(1) shl 31;
  Etr3ClearLpmEvents = LongWord(1) shl 28;

  PmcIndexMain = 0;
  PmcIndexIoe = 1;
  PmcIndexPch = 2;

  { cnl_suspend: MSR_PKG_CST_CONFIG_CONTROL's NHM_C1_AUTO_DEMOTE
    (arch/x86/include/asm/msr-index.h). }
  MsrPackageCStateConfigurationControl = $E2;
  NehalemC1AutoDemote = QWord(1) shl 26;

  { SSRAM (ssram_telemetry.c). }
  SsramHeaderSize = $100;
  SsramPwrmOffset = $14;
  SsramDvsecOffset = $1C;
  SsramPchOffset = $60;
  SsramIoeOffset = $68;
  SsramDeviceIdOffset = $70;
  SsramBaseAddressMask = not QWord(7);

  { tgl.c: the S0ix _DSM and its low power mode registers' function. }
  S0ixDsmUuid = '57a6512e-3979-4e9d-9708-ff13b2508972';
  S0ixDsmGetLowModeRegisters = 1;

  { The LTR index ignored while suspended (cnl_suspend: the GbE, whose
    LTR blocks PC10 with a cable in) and the one taken back after
    ignoring all (pmc_core_ltr_ignore_all: the ME). }
  CannonLakeGbeLtrIndex = 3;
  MeLtrIndex = 6;

type
  TPmcBitMap = record
    Name: PChar;
    Mask: LongWord;
    Block: Byte;
  end;
  PPmcBitMap = ^TPmcBitMap;
  PPPmcBitMap = ^PPmcBitMap;

  PPmcRegisterMap = ^TPmcRegisterMap;
  TPmcRegisterMap = record
    PfearStatus: PPPmcBitMap;
    MphyStatus: PPmcBitMap;
    PllStatus: PPmcBitMap;
    SlpS0DebugMaps: PPPmcBitMap;
    LtrShowStatus: PPmcBitMap;
    MsrStatus: PPmcBitMap;
    LpmStatus: PPPmcBitMap;
    S0ixBlockerMaps: PPPmcBitMap;
    SlpS0Offset: LongWord;
    SlpS0ResidencyCounterStep: LongInt;
    LtrIgnoreOffset: LongWord;
    RegisterMapLength: LongInt;
    Ppfear0Offset: LongWord;
    PpfearBuckets: LongInt;
    PmConfigurationOffset: LongWord;
    PmReadDisableBit: LongInt;
    SlpS0DebugOffset: LongWord;
    LtrIgnoreMaximum: LongWord;
    PmVric1Offset: LongWord;
    S0ixBlockerOffset: LongWord;
    S0ixBlockerCount: LongWord;
    BlockerRequirementOffset: LongWord;
    LpmMapCount: LongInt;
    LpmModeCount: LongInt;
    LpmResidencyCounterStepX2: LongInt;
    LpmStatusLatchEnableOffset: LongWord;
    LpmEnableOffset: LongWord;
    LpmPriorityOffset: LongWord;
    LpmResidencyOffset: LongWord;
    LpmStatusOffset: LongWord;
    LpmLiveStatusOffset: LongWord;
    Etr3Offset: LongWord;
    LpmRegisterIndex: PByte;
    PsonResidencyOffset: LongWord;
    PsonResidencyCounterStep: LongWord;
    LpmRequirementGuid: LongWord;
  end;

  TPmcInfo = record
    DeviceId: Word;
    Map: PPmcRegisterMap;
  end;
  PPmcInfo = ^TPmcInfo;

  TPmcInitialization = (
    PmcInitializeGeneric,
    { spt_core_init: Coffee Lake has Kaby Lake's CPU and Cannon Lake's
      PCH: without the SPT PMC (8086:9D21) Cannon Point's map is used. }
    PmcInitializeSunrisePoint,
    { tgl_core_init: the requirements from the S0ix _DSM. }
    PmcInitializeTigerLake);

  { How the substate requirements are read (pmc_dev_info.sub_req). }
  TPmcRequirements = (PmcRequirementsNone, PmcRequirementsLpmTable, PmcRequirementsBlockerTable);

  PPmcDeviceInfo = ^TPmcDeviceInfo;
  TPmcDeviceInfo = record
    DieManagementGuids: PLongWord;
    PackageCStateGuid: LongWord;
    PackageCLtrBlockerOffset: LongWord;
    PackageCBlockerOffset: LongWord;
    PmcCount: Byte;
    PmcList: PByte;
    RegisterMapList: PPmcInfo;
    Map: PPmcRegisterMap;
    PackageCLtrBlockerCounters: PPChar;
    PackageCBlockerCounters: PPChar;
    SuspendCannonLake: Boolean;
    Setup: TPmcInitialization;
    Requirements: TPmcRequirements;
    SsramHidden: Boolean;
    DieC6Offset: LongWord;
    { The *_d3_fixup devices (Intel's, set to D3hot when no driver
      has them). }
    D3DeviceCount: Byte;
    D3Devices: array[0..3] of Word;
  end;

  TPmcCpuModel = record
    Family: Byte;
    Model: Byte;
    Info: PPmcDeviceInfo;
  end;

const
  { pmc_lpm_modes. }
  PmcLpmModes: array[0..LpmMaximumModeCount] of PChar = (
    'S0i2.0', 'S0i2.1', 'S0i2.2', 'S0i3.0', 'S0i3.1', 'S0i3.2', 'S0i3.3', 'S0i3.4', nil);

  { msr_map: the package C-state residency MSRs. }
  MsrMap: array[0..7] of TPmcBitMap = (
    (Name: 'Package C2'; Mask: $60D; Block: 0),
    (Name: 'Package C3'; Mask: $3F8; Block: 0),
    (Name: 'Package C6'; Mask: $3F9; Block: 0),
    (Name: 'Package C7'; Mask: $3FA; Block: 0),
    (Name: 'Package C8'; Mask: $630; Block: 0),
    (Name: 'Package C9'; Mask: $631; Block: 0),
    (Name: 'Package C10'; Mask: $632; Block: 0),
    (Name: nil; Mask: 0; Block: 0));
  MsrMapCount = 7;

implementation

end.
