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
  The Intel PMC core driver's tables for Linux 7.3.7's
  drivers/platform/x86/intel/pmc/spt.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcSpt;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes;

const
  SptPllMap: array[0..4] of TPmcBitMap = (
    (Name: 'MIPI PLL'; Mask: $1; Block: 0),
    (Name: 'GEN2 USB2PCIE2 PLL'; Mask: $2; Block: 0),
    (Name: 'DMIPCIE3 PLL'; Mask: $4; Block: 0),
    (Name: 'SATA PLL'; Mask: $8; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  SptMphyMap: array[0..16] of TPmcBitMap = (
    (Name: 'MPHY CORE LANE 0'; Mask: $1; Block: 0),
    (Name: 'MPHY CORE LANE 1'; Mask: $2; Block: 0),
    (Name: 'MPHY CORE LANE 2'; Mask: $4; Block: 0),
    (Name: 'MPHY CORE LANE 3'; Mask: $8; Block: 0),
    (Name: 'MPHY CORE LANE 4'; Mask: $10; Block: 0),
    (Name: 'MPHY CORE LANE 5'; Mask: $20; Block: 0),
    (Name: 'MPHY CORE LANE 6'; Mask: $40; Block: 0),
    (Name: 'MPHY CORE LANE 7'; Mask: $80; Block: 0),
    (Name: 'MPHY CORE LANE 8'; Mask: $1; Block: 0),
    (Name: 'MPHY CORE LANE 9'; Mask: $2; Block: 0),
    (Name: 'MPHY CORE LANE 10'; Mask: $4; Block: 0),
    (Name: 'MPHY CORE LANE 11'; Mask: $8; Block: 0),
    (Name: 'MPHY CORE LANE 12'; Mask: $10; Block: 0),
    (Name: 'MPHY CORE LANE 13'; Mask: $20; Block: 0),
    (Name: 'MPHY CORE LANE 14'; Mask: $40; Block: 0),
    (Name: 'MPHY CORE LANE 15'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  SptPfearMap: array[0..40] of TPmcBitMap = (
    (Name: 'PMC'; Mask: $1; Block: 0),
    (Name: 'OPI-DMI'; Mask: $2; Block: 0),
    (Name: 'SPI / eSPI'; Mask: $4; Block: 0),
    (Name: 'XHCI'; Mask: $8; Block: 0),
    (Name: 'SPA'; Mask: $10; Block: 0),
    (Name: 'SPB'; Mask: $20; Block: 0),
    (Name: 'SPC'; Mask: $40; Block: 0),
    (Name: 'GBE'; Mask: $80; Block: 0),
    (Name: 'SATA'; Mask: $1; Block: 0),
    (Name: 'HDA-PGD0'; Mask: $2; Block: 0),
    (Name: 'HDA-PGD1'; Mask: $4; Block: 0),
    (Name: 'HDA-PGD2'; Mask: $8; Block: 0),
    (Name: 'HDA-PGD3'; Mask: $10; Block: 0),
    (Name: 'RSVD'; Mask: $20; Block: 0),
    (Name: 'LPSS'; Mask: $40; Block: 0),
    (Name: 'LPC'; Mask: $80; Block: 0),
    (Name: 'SMB'; Mask: $1; Block: 0),
    (Name: 'ISH'; Mask: $2; Block: 0),
    (Name: 'P2SB'; Mask: $4; Block: 0),
    (Name: 'DFX'; Mask: $8; Block: 0),
    (Name: 'SCC'; Mask: $10; Block: 0),
    (Name: 'RSVD'; Mask: $20; Block: 0),
    (Name: 'FUSE'; Mask: $40; Block: 0),
    (Name: 'CAMERA'; Mask: $80; Block: 0),
    (Name: 'RSVD'; Mask: $1; Block: 0),
    (Name: 'USB3-OTG'; Mask: $2; Block: 0),
    (Name: 'EXI'; Mask: $4; Block: 0),
    (Name: 'CSE'; Mask: $8; Block: 0),
    (Name: 'CSME_KVM'; Mask: $10; Block: 0),
    (Name: 'CSME_PMT'; Mask: $20; Block: 0),
    (Name: 'CSME_CLINK'; Mask: $40; Block: 0),
    (Name: 'CSME_PTIO'; Mask: $80; Block: 0),
    (Name: 'CSME_USBR'; Mask: $1; Block: 0),
    (Name: 'CSME_SUSRAM'; Mask: $2; Block: 0),
    (Name: 'CSME_SMT'; Mask: $4; Block: 0),
    (Name: 'RSVD'; Mask: $8; Block: 0),
    (Name: 'CSME_SMS2'; Mask: $10; Block: 0),
    (Name: 'CSME_SMS1'; Mask: $20; Block: 0),
    (Name: 'CSME_RTC'; Mask: $40; Block: 0),
    (Name: 'CSME_PSF'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtSptPfearMap: array[0..1] of PPmcBitMap = (
    @SptPfearMap[0],
    nil);

  SptLtrShowMap: array[0..19] of TPmcBitMap = (
    (Name: 'SOUTHPORT_A'; Mask: $360; Block: 0),
    (Name: 'SOUTHPORT_B'; Mask: $364; Block: 0),
    (Name: 'SATA'; Mask: $368; Block: 0),
    (Name: 'GIGABIT_ETHERNET'; Mask: $36C; Block: 0),
    (Name: 'XHCI'; Mask: $370; Block: 0),
    (Name: 'Reserved'; Mask: $374; Block: 0),
    (Name: 'ME'; Mask: $378; Block: 0),
    (Name: 'EVA'; Mask: $37C; Block: 0),
    (Name: 'SOUTHPORT_C'; Mask: $380; Block: 0),
    (Name: 'HD_AUDIO'; Mask: $384; Block: 0),
    (Name: 'LPSS'; Mask: $38C; Block: 0),
    (Name: 'SOUTHPORT_D'; Mask: $394; Block: 0),
    (Name: 'SOUTHPORT_E'; Mask: $398; Block: 0),
    (Name: 'CAMERA'; Mask: $390; Block: 0),
    (Name: 'ESPI'; Mask: $39C; Block: 0),
    (Name: 'SCC'; Mask: $3A0; Block: 0),
    (Name: 'ISH'; Mask: $3A4; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $350; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $354; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  SptRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtSptPfearMap[0];
    MphyStatus: @SptMphyMap[0];
    PllStatus: @SptPllMap[0];
    SlpS0DebugMaps: nil;
    LtrShowStatus: @SptLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: nil;
    S0ixBlockerMaps: nil;
    SlpS0Offset: $13C;
    SlpS0ResidencyCounterStep: 104;
    LtrIgnoreOffset: $30C;
    RegisterMapLength: $1000;
    Ppfear0Offset: $590;
    PpfearBuckets: 5;
    PmConfigurationOffset: 24;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 17;
    PmVric1Offset: $31C;
    S0ixBlockerOffset: 0;
    S0ixBlockerCount: 0;
    BlockerRequirementOffset: 0;
    LpmMapCount: 0;
    LpmModeCount: 0;
    LpmResidencyCounterStepX2: 0;
    LpmStatusLatchEnableOffset: 0;
    LpmEnableOffset: 0;
    LpmPriorityOffset: 0;
    LpmResidencyOffset: 0;
    LpmStatusOffset: 0;
    LpmLiveStatusOffset: 0;
    Etr3Offset: 0;
    LpmRegisterIndex: nil;
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: 0);


  SptPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: nil;
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 0;
    PmcList: nil;
    RegisterMapList: nil;
    Map: @SptRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: False;
    Setup: PmcInitializeSunrisePoint;
    Requirements: PmcRequirementsNone;
    SsramHidden: False;
    DieC6Offset: 0;
    D3DeviceCount: 0;
    D3Devices: ($0000, $0000, $0000, $0000));

implementation

end.
