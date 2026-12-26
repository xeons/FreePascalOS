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
  drivers/platform/x86/intel/pmc/adl.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcAdl;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcTgl;

const
  AdlPfearMap: array[0..34] of TPmcBitMap = (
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
    (Name: 'SMB'; Mask: $1; Block: 0),
    (Name: 'ISH'; Mask: $2; Block: 0),
    (Name: 'ITH'; Mask: $8; Block: 0),
    (Name: 'XDCI'; Mask: $2; Block: 0),
    (Name: 'DCI'; Mask: $4; Block: 0),
    (Name: 'CSE'; Mask: $8; Block: 0),
    (Name: 'CSME_KVM'; Mask: $10; Block: 0),
    (Name: 'CSME_PMT'; Mask: $20; Block: 0),
    (Name: 'CSME_CLINK'; Mask: $40; Block: 0),
    (Name: 'CSME_PTIO'; Mask: $80; Block: 0),
    (Name: 'CSME_USBR'; Mask: $1; Block: 0),
    (Name: 'CSME_SUSRAM'; Mask: $2; Block: 0),
    (Name: 'CSME_SMT1'; Mask: $4; Block: 0),
    (Name: 'CSME_SMS2'; Mask: $10; Block: 0),
    (Name: 'CSME_SMS1'; Mask: $20; Block: 0),
    (Name: 'CSME_RTC'; Mask: $40; Block: 0),
    (Name: 'CSME_PSF'; Mask: $80; Block: 0),
    (Name: 'CNVI'; Mask: $8; Block: 0),
    (Name: 'HDA_PGD4'; Mask: $4; Block: 0),
    (Name: 'HDA_PGD5'; Mask: $8; Block: 0),
    (Name: 'HDA_PGD6'; Mask: $10; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtAdlPfearMap: array[0..1] of PPmcBitMap = (
    @AdlPfearMap[0],
    nil);

  AdlLtrShowMap: array[0..26] of TPmcBitMap = (
    (Name: 'SOUTHPORT_A'; Mask: $1B60; Block: 0),
    (Name: 'SOUTHPORT_B'; Mask: $1B64; Block: 0),
    (Name: 'SATA'; Mask: $1B68; Block: 0),
    (Name: 'GIGABIT_ETHERNET'; Mask: $1B6C; Block: 0),
    (Name: 'XHCI'; Mask: $1B70; Block: 0),
    (Name: 'SOUTHPORT_F'; Mask: $1C00; Block: 0),
    (Name: 'ME'; Mask: $1B78; Block: 0),
    (Name: 'SATA1'; Mask: $1B7C; Block: 0),
    (Name: 'SOUTHPORT_C'; Mask: $1B80; Block: 0),
    (Name: 'HD_AUDIO'; Mask: $1B84; Block: 0),
    (Name: 'CNV'; Mask: $1BF0; Block: 0),
    (Name: 'LPSS'; Mask: $1B8C; Block: 0),
    (Name: 'SOUTHPORT_D'; Mask: $1B94; Block: 0),
    (Name: 'SOUTHPORT_E'; Mask: $1B98; Block: 0),
    (Name: 'SATA2'; Mask: $1B90; Block: 0),
    (Name: 'ESPI'; Mask: $1B9C; Block: 0),
    (Name: 'SCC'; Mask: $1BA0; Block: 0),
    (Name: 'ISH'; Mask: $1BA4; Block: 0),
    (Name: 'UFSX2'; Mask: $1BF8; Block: 0),
    (Name: 'EMMC'; Mask: $1BF4; Block: 0),
    (Name: 'WIGIG'; Mask: $1BFC; Block: 0),
    (Name: 'THC0'; Mask: $1C04; Block: 0),
    (Name: 'THC1'; Mask: $1C08; Block: 0),
    (Name: 'SOUTHPORT_G'; Mask: $1B74; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $1B50; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1B54; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlClocksourceStatusMap: array[0..24] of TPmcBitMap = (
    (Name: 'CLKPART1_OFF_STS'; Mask: $1; Block: 0),
    (Name: 'CLKPART2_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'CLKPART3_OFF_STS'; Mask: $4; Block: 0),
    (Name: 'CLKPART4_OFF_STS'; Mask: $8; Block: 0),
    (Name: 'CLKPART5_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'CLKPART6_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'CLKPART7_OFF_STS'; Mask: $40; Block: 0),
    (Name: 'CLKPART8_OFF_STS'; Mask: $80; Block: 0),
    (Name: 'PCIE0PLL_OFF_STS'; Mask: $400; Block: 0),
    (Name: 'PCIE1PLL_OFF_STS'; Mask: $800; Block: 0),
    (Name: 'PCIE2PLL_OFF_STS'; Mask: $1000; Block: 0),
    (Name: 'PCIE3PLL_OFF_STS'; Mask: $2000; Block: 0),
    (Name: 'PCIE4PLL_OFF_STS'; Mask: $4000; Block: 0),
    (Name: 'PCIE5PLL_OFF_STS'; Mask: $8000; Block: 0),
    (Name: 'PCIE6PLL_OFF_STS'; Mask: $10000; Block: 0),
    (Name: 'USB2PLL_OFF_STS'; Mask: $40000; Block: 0),
    (Name: 'OCPLL_OFF_STS'; Mask: $400000; Block: 0),
    (Name: 'AUDIOPLL_OFF_STS'; Mask: $800000; Block: 0),
    (Name: 'GBEPLL_OFF_STS'; Mask: $1000000; Block: 0),
    (Name: 'Fast_XTAL_Osc_OFF_STS'; Mask: $2000000; Block: 0),
    (Name: 'AC_Ring_Osc_OFF_STS'; Mask: $4000000; Block: 0),
    (Name: 'MC_Ring_Osc_OFF_STS'; Mask: $8000000; Block: 0),
    (Name: 'SATAPLL_OFF_STS'; Mask: $20000000; Block: 0),
    (Name: 'USB3PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlPowerGatingStatus0Map: array[0..26] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'DMI_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'SPC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SATA_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'DSP_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'DSP_PGD1_PG_STS'; Mask: $400; Block: 0),
    (Name: 'DSP_PGD2_PG_STS'; Mask: $800; Block: 0),
    (Name: 'DSP_PGD3_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SPD_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'PECI_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlPowerGatingStatus1Map: array[0..8] of TPmcBitMap = (
    (Name: 'USBR0_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'SMT1_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'CSMERTC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'CNVI_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'DSP_PGD4_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'SPG_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'SPE_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlPowerGatingStatus2Map: array[0..3] of TPmcBitMap = (
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'SPF_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlD3Status0Map: array[0..12] of TPmcBitMap = (
    (Name: 'ISH_D3_STS'; Mask: $4; Block: 0),
    (Name: 'LPSS_D3_STS'; Mask: $8; Block: 0),
    (Name: 'XDCI_D3_STS'; Mask: $10; Block: 0),
    (Name: 'XHCI_D3_STS'; Mask: $20; Block: 0),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'SPC_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'SPD_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'SPE_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'DSP_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'SATA_D3_STS'; Mask: $100000; Block: 0),
    (Name: 'DMI_D3_STS'; Mask: $400000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlD3Status1Map: array[0..2] of TPmcBitMap = (
    (Name: 'GBE_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'CNVI_D3_STS'; Mask: $8000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlD3Status2Map: array[0..7] of TPmcBitMap = (
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
    (Name: 'CSE_D3_STS'; Mask: $10; Block: 0),
    (Name: 'KVMCC_D3_STS'; Mask: $20; Block: 0),
    (Name: 'USBR0_D3_STS'; Mask: $40; Block: 0),
    (Name: 'SMT1_D3_STS'; Mask: $100; Block: 0),
    (Name: 'PTIO_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'PMT_D3_STS'; Mask: $20000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlD3Status3Map: array[0..2] of TPmcBitMap = (
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlVnnReqStatus0Map: array[0..3] of TPmcBitMap = (
    (Name: 'ISH_VNN_REQ_STS'; Mask: $4; Block: 0),
    (Name: 'ESPISPI_VNN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'DSP_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlVnnReqStatus1Map: array[0..5] of TPmcBitMap = (
    (Name: 'NPK_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'EXI_VNN_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'SMB_VNN_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'CNVI_VNN_REQ_STS'; Mask: $8000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlVnnReqStatus2Map: array[0..9] of TPmcBitMap = (
    (Name: 'CSMERTC_VNN_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'CSE_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'SMT1_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'CLINK_VNN_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'GPIOCOM4_VNN_REQ_STS'; Mask: $100000; Block: 0),
    (Name: 'GPIOCOM3_VNN_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'GPIOCOM2_VNN_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'GPIOCOM1_VNN_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'GPIOCOM0_VNN_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlVnnReqStatus3Map: array[0..1] of TPmcBitMap = (
    (Name: 'GPIOCOM5_VNN_REQ_STS'; Mask: $800; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlVnnMiscStatusMap: array[0..11] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'PCIe_LPM_En_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'ITH_REQ_STS'; Mask: $20; Block: 0),
    (Name: 'CNVI_REQ_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'USB2_SUS_PG_Sys_REQ_STS'; Mask: $400; Block: 0),
    (Name: 'PCIe_Clk_REQ_STS'; Mask: $1000; Block: 0),
    (Name: 'MPHY_Core_DL_REQ_STS'; Mask: $10000; Block: 0),
    (Name: 'Break-even_En_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'MPHY_SUS_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'xDCI_attached_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  AdlLpmMaps: array[0..14] of PPmcBitMap = (
    @AdlClocksourceStatusMap[0],
    @AdlPowerGatingStatus0Map[0],
    @AdlPowerGatingStatus1Map[0],
    @AdlPowerGatingStatus2Map[0],
    @AdlD3Status0Map[0],
    @AdlD3Status1Map[0],
    @AdlD3Status2Map[0],
    @AdlD3Status3Map[0],
    @AdlVnnReqStatus0Map[0],
    @AdlVnnReqStatus1Map[0],
    @AdlVnnReqStatus2Map[0],
    @AdlVnnReqStatus3Map[0],
    @AdlVnnMiscStatusMap[0],
    @TglSignalStatusMap[0],
    nil);

  AdlRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtAdlPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @AdlLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @AdlLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: $1098;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2000;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 8;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 23;
    PmVric1Offset: 0;
    S0ixBlockerOffset: 0;
    S0ixBlockerCount: 0;
    BlockerRequirementOffset: 0;
    LpmMapCount: 14;
    LpmModeCount: 2;
    LpmResidencyCounterStepX2: 61;
    LpmStatusLatchEnableOffset: $1704;
    LpmEnableOffset: $179C;
    LpmPriorityOffset: $17A0;
    LpmResidencyOffset: $17A4;
    LpmStatusOffset: $170C;
    LpmLiveStatusOffset: $1764;
    Etr3Offset: $1048;
    LpmRegisterIndex: nil;
    PsonResidencyOffset: $18F8;
    PsonResidencyCounterStep: 122;
    LpmRequirementGuid: 0);


  AdlPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: nil;
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 0;
    PmcList: nil;
    RegisterMapList: nil;
    Map: @AdlRegMap;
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
