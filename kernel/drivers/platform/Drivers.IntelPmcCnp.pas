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
  drivers/platform/x86/intel/pmc/cnp.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcCnp;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes;

const
  CnpPfearMap: array[0..64] of TPmcBitMap = (
    (Name: 'PMC'; Mask: $1; Block: 0),
    (Name: 'OPI-DMI'; Mask: $2; Block: 0),
    (Name: 'SPI/eSPI'; Mask: $4; Block: 0),
    (Name: 'XHCI'; Mask: $8; Block: 0),
    (Name: 'SPA'; Mask: $10; Block: 0),
    (Name: 'SPB'; Mask: $20; Block: 0),
    (Name: 'SPC'; Mask: $40; Block: 0),
    (Name: 'GBE'; Mask: $80; Block: 0),
    (Name: 'SATA'; Mask: $1; Block: 0),
    (Name: 'HDA_PGD0'; Mask: $2; Block: 0),
    (Name: 'HDA_PGD1'; Mask: $4; Block: 0),
    (Name: 'HDA_PGD2'; Mask: $8; Block: 0),
    (Name: 'HDA_PGD3'; Mask: $10; Block: 0),
    (Name: 'SPD'; Mask: $20; Block: 0),
    (Name: 'LPSS'; Mask: $40; Block: 0),
    (Name: 'LPC'; Mask: $80; Block: 0),
    (Name: 'SMB'; Mask: $1; Block: 0),
    (Name: 'ISH'; Mask: $2; Block: 0),
    (Name: 'P2SB'; Mask: $4; Block: 0),
    (Name: 'NPK_VNN'; Mask: $8; Block: 0),
    (Name: 'SDX'; Mask: $10; Block: 0),
    (Name: 'SPE'; Mask: $20; Block: 0),
    (Name: 'Fuse'; Mask: $40; Block: 0),
    (Name: 'SBR8'; Mask: $80; Block: 0),
    (Name: 'CSME_FSC'; Mask: $1; Block: 0),
    (Name: 'USB3_OTG'; Mask: $2; Block: 0),
    (Name: 'EXI'; Mask: $4; Block: 0),
    (Name: 'CSE'; Mask: $8; Block: 0),
    (Name: 'CSME_KVM'; Mask: $10; Block: 0),
    (Name: 'CSME_PMT'; Mask: $20; Block: 0),
    (Name: 'CSME_CLINK'; Mask: $40; Block: 0),
    (Name: 'CSME_PTIO'; Mask: $80; Block: 0),
    (Name: 'CSME_USBR'; Mask: $1; Block: 0),
    (Name: 'CSME_SUSRAM'; Mask: $2; Block: 0),
    (Name: 'CSME_SMT1'; Mask: $4; Block: 0),
    (Name: 'CSME_SMT4'; Mask: $8; Block: 0),
    (Name: 'CSME_SMS2'; Mask: $10; Block: 0),
    (Name: 'CSME_SMS1'; Mask: $20; Block: 0),
    (Name: 'CSME_RTC'; Mask: $40; Block: 0),
    (Name: 'CSME_PSF'; Mask: $80; Block: 0),
    (Name: 'SBR0'; Mask: $1; Block: 0),
    (Name: 'SBR1'; Mask: $2; Block: 0),
    (Name: 'SBR2'; Mask: $4; Block: 0),
    (Name: 'SBR3'; Mask: $8; Block: 0),
    (Name: 'SBR4'; Mask: $10; Block: 0),
    (Name: 'SBR5'; Mask: $20; Block: 0),
    (Name: 'CSME_PECI'; Mask: $40; Block: 0),
    (Name: 'PSF1'; Mask: $80; Block: 0),
    (Name: 'PSF2'; Mask: $1; Block: 0),
    (Name: 'PSF3'; Mask: $2; Block: 0),
    (Name: 'PSF4'; Mask: $4; Block: 0),
    (Name: 'CNVI'; Mask: $8; Block: 0),
    (Name: 'UFS0'; Mask: $10; Block: 0),
    (Name: 'EMMC'; Mask: $20; Block: 0),
    (Name: 'SPF'; Mask: $40; Block: 0),
    (Name: 'SBR6'; Mask: $80; Block: 0),
    (Name: 'SBR7'; Mask: $1; Block: 0),
    (Name: 'NPK_AON'; Mask: $2; Block: 0),
    (Name: 'HDA_PGD4'; Mask: $4; Block: 0),
    (Name: 'HDA_PGD5'; Mask: $8; Block: 0),
    (Name: 'HDA_PGD6'; Mask: $10; Block: 0),
    (Name: 'PSF6'; Mask: $20; Block: 0),
    (Name: 'PSF7'; Mask: $40; Block: 0),
    (Name: 'PSF8'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtCnpPfearMap: array[0..1] of PPmcBitMap = (
    @CnpPfearMap[0],
    nil);

  CnpSlps0Dbg0Map: array[0..9] of TPmcBitMap = (
    (Name: 'AUDIO_D3'; Mask: $1; Block: 0),
    (Name: 'OTG_D3'; Mask: $2; Block: 0),
    (Name: 'XHCI_D3'; Mask: $4; Block: 0),
    (Name: 'LPIO_D3'; Mask: $8; Block: 0),
    (Name: 'SDX_D3'; Mask: $10; Block: 0),
    (Name: 'SATA_D3'; Mask: $20; Block: 0),
    (Name: 'UFS0_D3'; Mask: $40; Block: 0),
    (Name: 'UFS1_D3'; Mask: $80; Block: 0),
    (Name: 'EMMC_D3'; Mask: $100; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  CnpSlps0Dbg1Map: array[0..13] of TPmcBitMap = (
    (Name: 'SDIO_PLL_OFF'; Mask: $1; Block: 0),
    (Name: 'USB2_PLL_OFF'; Mask: $2; Block: 0),
    (Name: 'AUDIO_PLL_OFF'; Mask: $4; Block: 0),
    (Name: 'OC_PLL_OFF'; Mask: $8; Block: 0),
    (Name: 'MAIN_PLL_OFF'; Mask: $10; Block: 0),
    (Name: 'XOSC_OFF'; Mask: $20; Block: 0),
    (Name: 'LPC_CLKS_GATED'; Mask: $40; Block: 0),
    (Name: 'PCIE_CLKREQS_IDLE'; Mask: $80; Block: 0),
    (Name: 'AUDIO_ROSC_OFF'; Mask: $100; Block: 0),
    (Name: 'HPET_XOSC_CLK_REQ'; Mask: $200; Block: 0),
    (Name: 'PMC_ROSC_SLOW_CLK'; Mask: $400; Block: 0),
    (Name: 'AON2_ROSC_GATED'; Mask: $800; Block: 0),
    (Name: 'CLKACKS_DEASSERTED'; Mask: $1000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  CnpSlps0Dbg2Map: array[0..15] of TPmcBitMap = (
    (Name: 'MPHY_CORE_GATED'; Mask: $1; Block: 0),
    (Name: 'CSME_GATED'; Mask: $2; Block: 0),
    (Name: 'USB2_SUS_GATED'; Mask: $4; Block: 0),
    (Name: 'DYN_FLEX_IO_IDLE'; Mask: $8; Block: 0),
    (Name: 'GBE_NO_LINK'; Mask: $10; Block: 0),
    (Name: 'THERM_SEN_DISABLED'; Mask: $20; Block: 0),
    (Name: 'PCIE_LOW_POWER'; Mask: $40; Block: 0),
    (Name: 'ISH_VNNAON_REQ_ACT'; Mask: $80; Block: 0),
    (Name: 'ISH_VNN_REQ_ACT'; Mask: $100; Block: 0),
    (Name: 'CNV_VNNAON_REQ_ACT'; Mask: $200; Block: 0),
    (Name: 'CNV_VNN_REQ_ACT'; Mask: $400; Block: 0),
    (Name: 'NPK_VNNON_REQ_ACT'; Mask: $800; Block: 0),
    (Name: 'PMSYNC_STATE_IDLE'; Mask: $1000; Block: 0),
    (Name: 'ALST_GT_THRES'; Mask: $2000; Block: 0),
    (Name: 'PMC_ARC_PG_READY'; Mask: $4000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  CnpSlps0DbgMaps: array[0..3] of PPmcBitMap = (
    @CnpSlps0Dbg0Map[0],
    @CnpSlps0Dbg1Map[0],
    @CnpSlps0Dbg2Map[0],
    nil);

  CnpLtrShowMap: array[0..25] of TPmcBitMap = (
    (Name: 'SOUTHPORT_A'; Mask: $1B60; Block: 0),
    (Name: 'SOUTHPORT_B'; Mask: $1B64; Block: 0),
    (Name: 'SATA'; Mask: $1B68; Block: 0),
    (Name: 'GIGABIT_ETHERNET'; Mask: $1B6C; Block: 0),
    (Name: 'XHCI'; Mask: $1B70; Block: 0),
    (Name: 'Reserved'; Mask: $1B74; Block: 0),
    (Name: 'ME'; Mask: $1B78; Block: 0),
    (Name: 'EVA'; Mask: $1B7C; Block: 0),
    (Name: 'SOUTHPORT_C'; Mask: $1B80; Block: 0),
    (Name: 'HD_AUDIO'; Mask: $1B84; Block: 0),
    (Name: 'CNV'; Mask: $1BF0; Block: 0),
    (Name: 'LPSS'; Mask: $1B8C; Block: 0),
    (Name: 'SOUTHPORT_D'; Mask: $1B94; Block: 0),
    (Name: 'SOUTHPORT_E'; Mask: $1B98; Block: 0),
    (Name: 'CAMERA'; Mask: $1B90; Block: 0),
    (Name: 'ESPI'; Mask: $1B9C; Block: 0),
    (Name: 'SCC'; Mask: $1BA0; Block: 0),
    (Name: 'ISH'; Mask: $1BA4; Block: 0),
    (Name: 'UFSX2'; Mask: $1BF8; Block: 0),
    (Name: 'EMMC'; Mask: $1BF4; Block: 0),
    (Name: 'WIGIG'; Mask: $1BFC; Block: 0),
    (Name: 'THC0'; Mask: $1C04; Block: 0),
    (Name: 'THC1'; Mask: $1C08; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $1B50; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1B54; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  CnpRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtCnpPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: @CnpSlps0DbgMaps[0];
    LtrShowStatus: @CnpLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: nil;
    S0ixBlockerMaps: nil;
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 104;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2000;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 8;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: $10B4;
    LtrIgnoreMaximum: 19;
    PmVric1Offset: 0;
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
    Etr3Offset: $1048;
    LpmRegisterIndex: nil;
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: 0);


  CnpPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: nil;
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 0;
    PmcList: nil;
    RegisterMapList: nil;
    Map: @CnpRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: True;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsNone;
    SsramHidden: False;
    DieC6Offset: 0;
    D3DeviceCount: 0;
    D3Devices: ($0000, $0000, $0000, $0000));

implementation

end.
