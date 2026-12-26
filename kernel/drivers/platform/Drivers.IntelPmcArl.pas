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
  drivers/platform/x86/intel/pmc/arl.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcArl;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcMtl;

const
  ArlLpmRegIndex: array[0..13] of Byte = (0, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 15, 16, 20);

  ArlSocsLtrShowMap: array[0..29] of TPmcBitMap = (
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
    (Name: 'Reserved'; Mask: $1B88; Block: 0),
    (Name: 'IOE_PMC'; Mask: $1C0C; Block: 0),
    (Name: 'DMI3'; Mask: $1BE4; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $1B50; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1B54; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsClocksourceStatusMap: array[0..24] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 0),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 0),
    (Name: 'AON5_OFF_STS'; Mask: $8; Block: 0),
    (Name: 'AON1_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'XTAL_LVM_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'AON3_SPL_OFF_STS'; Mask: $200; Block: 0),
    (Name: 'DMI3FPW_0_PLL_OFF_STS'; Mask: $400; Block: 0),
    (Name: 'DMI3FPW_1_PLL_OFF_STS'; Mask: $800; Block: 0),
    (Name: 'G5X16FPW_0_PLL_OFF_STS'; Mask: $4000; Block: 0),
    (Name: 'G5X16FPW_1_PLL_OFF_STS'; Mask: $8000; Block: 0),
    (Name: 'G5X16FPW_2_PLL_OFF_STS'; Mask: $10000; Block: 0),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 0),
    (Name: 'USB2_PLL_OFF_STS'; Mask: $40000; Block: 0),
    (Name: 'G5X16FPW_3_PLL_OFF_STS'; Mask: $80000; Block: 0),
    (Name: 'BCLK_EXT_INJ_CLK_OFF_STS'; Mask: $100000; Block: 0),
    (Name: 'PHY_OC_EXT_INJ_CLK_OFF_STS'; Mask: $200000; Block: 0),
    (Name: 'FILTER_PLL_OFF_STS'; Mask: $400000; Block: 0),
    (Name: 'FABRIC_PLL_OFF_STS'; Mask: $2000000; Block: 0),
    (Name: 'SOC_PLL_OFF_STS'; Mask: $4000000; Block: 0),
    (Name: 'PCIEFAB_PLL_OFF_STS'; Mask: $8000000; Block: 0),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 0),
    (Name: 'GENLOCK_FILTER_PLL_OFF_STS'; Mask: $40000000; Block: 0),
    (Name: 'RTC_PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsPowerGatingStatus0Map: array[0..32] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'DMI_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'SPC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SATA_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'FIACPCB_P5x16_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'G5x16FPW_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'FIA_D_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'MPFPW2_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SPD_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'LPC_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'P2S_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'DMI3FPW_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'GBETSN1_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'FIACPCB_D_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'FUSEGPSB_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsPowerGatingStatus1Map: array[0..32] of TPmcBitMap = (
    (Name: 'USBR0_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'SUSRAM_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SMT1_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SMS2_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SMS1_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'CSMERTC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SBR0_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'SBR1_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR2_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SBR3_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'MPFPW1_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SBR5_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'FIA_X_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'FIACPCB_X_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SBRG_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'SOC_D2D_PGD1_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'PSF4_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'CNVI_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'UFSX2_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'ENDBG_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'DBG_PSF_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR6_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'SOC_D2D_PGD2_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'NPK_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'DMI3_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'DBG_SBR_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'SOC_D2D_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PSF6_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'PSF7_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'MPFPW3_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsPowerGatingStatus2Map: array[0..24] of TPmcBitMap = (
    (Name: 'PSF8_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FIA_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SOC_D2D_PGD3_PG_STS'; Mask: $4; Block: 0),
    (Name: 'FIA_U_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'GBETSN_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'TBTLSX_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: 'FIA_P5x16_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'GNA_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'ACE_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'ACE_PGD1_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'ACE_PGD2_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'ACE_PGD3_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'ACE_PGD4_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ACE_PGD5_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'ACE_PGD6_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'ACE_PGD7_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'ACE_PGD8_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'FIA_PGS_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FIACPCB_PGS_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'FUSEPMSB_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsD3Status2Map: array[0..15] of TPmcBitMap = (
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
    (Name: 'SUSRAM_D3_STS'; Mask: $4; Block: 0),
    (Name: 'CSE_D3_STS'; Mask: $10; Block: 0),
    (Name: 'KVMCC_D3_STS'; Mask: $20; Block: 0),
    (Name: 'USBR0_D3_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_D3_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_D3_STS'; Mask: $100; Block: 0),
    (Name: 'SMT2_D3_STS'; Mask: $200; Block: 0),
    (Name: 'SMT3_D3_STS'; Mask: $400; Block: 0),
    (Name: 'GNA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'CLINK_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'PTIO_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'PMT_D3_STS'; Mask: $20000; Block: 0),
    (Name: 'SMS1_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_D3_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsD3Status3Map: array[0..4] of TPmcBitMap = (
    (Name: 'GBETSN_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'ACE_D3_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsVnnReqStatus3Map: array[0..2] of TPmcBitMap = (
    (Name: 'DTS0_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'GPIOCOM5_VNN_REQ_STS'; Mask: $800; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlSocsLpmMaps: array[0..14] of PPmcBitMap = (
    @ArlSocsClocksourceStatusMap[0],
    @ArlSocsPowerGatingStatus0Map[0],
    @ArlSocsPowerGatingStatus1Map[0],
    @ArlSocsPowerGatingStatus2Map[0],
    @MtlSocmD3Status0Map[0],
    @MtlSocmD3Status1Map[0],
    @ArlSocsD3Status2Map[0],
    @ArlSocsD3Status3Map[0],
    @MtlSocmVnnReqStatus0Map[0],
    @MtlSocmVnnReqStatus1Map[0],
    @MtlSocmVnnReqStatus2Map[0],
    @ArlSocsVnnReqStatus3Map[0],
    @MtlSocmVnnMiscStatusMap[0],
    @MtlSocmSignalStatusMap[0],
    nil);

  ArlSocsPfearMap: array[0..7] of TPmcBitMap = (
    (Name: 'RSVD64'; Mask: $1; Block: 0),
    (Name: 'RSVD65'; Mask: $2; Block: 0),
    (Name: 'RSVD66'; Mask: $4; Block: 0),
    (Name: 'RSVD67'; Mask: $8; Block: 0),
    (Name: 'RSVD68'; Mask: $10; Block: 0),
    (Name: 'GBETSN'; Mask: $20; Block: 0),
    (Name: 'TBTLSX'; Mask: $40; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtArlSocsPfearMap: array[0..2] of PPmcBitMap = (
    @MtlSocmPfearMap[0],
    @ArlSocsPfearMap[0],
    nil);

  ArlSocsRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtArlSocsPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @ArlSocsLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @ArlSocsLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2708;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 9;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 26;
    PmVric1Offset: 0;
    S0ixBlockerOffset: 0;
    S0ixBlockerCount: 0;
    BlockerRequirementOffset: 0;
    LpmMapCount: 14;
    LpmModeCount: 0;
    LpmResidencyCounterStepX2: 61;
    LpmStatusLatchEnableOffset: $16F8;
    LpmEnableOffset: $1798;
    LpmPriorityOffset: $179C;
    LpmResidencyOffset: $17A0;
    LpmStatusOffset: $1700;
    LpmLiveStatusOffset: $175C;
    Etr3Offset: $1048;
    LpmRegisterIndex: @ArlLpmRegIndex[0];
    PsonResidencyOffset: $18F8;
    PsonResidencyCounterStep: 122;
    LpmRequirementGuid: $8478657);

  ArlPchsLtrShowMap: array[0..29] of TPmcBitMap = (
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
    (Name: 'ESE'; Mask: $1BAC; Block: 0),
    (Name: 'IOE_PMC'; Mask: $1C0C; Block: 0),
    (Name: 'DMI3'; Mask: $1BE4; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $1B50; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1B54; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsClocksourceStatusMap: array[0..31] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 0),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 0),
    (Name: 'AON2_SPL_OFF_STS'; Mask: $8; Block: 0),
    (Name: 'AONL_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'XTAL_LVM_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'AON5_ACRO_OFF_STS'; Mask: $40; Block: 0),
    (Name: 'AON6_ACRO_OFF_STS'; Mask: $80; Block: 0),
    (Name: 'USB3_PLL_OFF_STS'; Mask: $100; Block: 0),
    (Name: 'ACRO_OFF_STS'; Mask: $200; Block: 0),
    (Name: 'AUDIO_PLL_OFF_STS'; Mask: $400; Block: 0),
    (Name: 'MAIN_CRO_OFF_STS'; Mask: $800; Block: 0),
    (Name: 'MAIN_DIVIDER_OFF_STS'; Mask: $1000; Block: 0),
    (Name: 'REF_PLL_NON_OC_OFF_STS'; Mask: $2000; Block: 0),
    (Name: 'DMI_PLL_OFF_STS'; Mask: $4000; Block: 0),
    (Name: 'PHY_EXT_INJ_OFF_STS'; Mask: $8000; Block: 0),
    (Name: 'AON6_MCRO_OFF_STS'; Mask: $10000; Block: 0),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 0),
    (Name: 'USB2_PLL_OFF_STS'; Mask: $40000; Block: 0),
    (Name: 'TSN0_PLL_OFF_STS'; Mask: $80000; Block: 0),
    (Name: 'TSN1_PLL_OFF_STS'; Mask: $100000; Block: 0),
    (Name: 'GBE_PLL_OFF_STS'; Mask: $200000; Block: 0),
    (Name: 'SATA_PLL_OFF_STS'; Mask: $400000; Block: 0),
    (Name: 'PCIE0_PLL_OFF_STS'; Mask: $800000; Block: 0),
    (Name: 'PCIE1_PLL_OFF_STS'; Mask: $1000000; Block: 0),
    (Name: 'PCIE2_PLL_OFF_STS'; Mask: $4000000; Block: 0),
    (Name: 'PCIE3_PLL_OFF_STS'; Mask: $8000000; Block: 0),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 0),
    (Name: 'PCIE4_PLL_OFF_STS'; Mask: $20000000; Block: 0),
    (Name: 'PCIE5_PLL_OFF_STS'; Mask: $40000000; Block: 0),
    (Name: 'REF38P4_PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsPowerGatingStatus0Map: array[0..32] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'DMI_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'SPC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SATA_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'FIA_X_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'MPFPW4_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'EAH_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'MPFPW1_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SPD_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'LPC_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'P2S_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'U3FPW1_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'PECI_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR8_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'EXE_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsPowerGatingStatus1Map: array[0..32] of TPmcBitMap = (
    (Name: 'USBR0_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'SUSRAM_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SMT1_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'SMT4_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SMS2_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SMS1_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'CSMERTC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SBR0_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'SBR1_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR2_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SBR3_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'SBR4_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SBR5_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'MPFPW3_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'PSF1_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'PSF2_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'PSF3_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'PSF4_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'CNVI_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'DMI3_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'ENDBG_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'DBG_SBR_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR6_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'SBR7_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'NPK_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'U3FPW3_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'MPFPW2_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'MPFPW7_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'GBETSN1_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'PSF7_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'FIA2_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsPowerGatingStatus2Map: array[0..23] of TPmcBitMap = (
    (Name: 'U3FPW2_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FIA_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'FIACPCB_X_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'FIA1_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'GBETSN_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'SBR9_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: 'DBC_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'DBG_PSF_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'SPF_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'ACE_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'ACE_PGD1_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'ACE_PGD2_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'ACE_PGD3_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ACE_PGD4_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'ACE_PGD5_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'ACE_PGD6_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'ACE_PGD7_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'SPE_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'MPFPW5_PG_STS'; Mask: $400000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsD3Status0Map: array[0..13] of TPmcBitMap = (
    (Name: 'SPF_D3_STS'; Mask: $1; Block: 0),
    (Name: 'LPSS_D3_STS'; Mask: $8; Block: 0),
    (Name: 'XDCI_D3_STS'; Mask: $10; Block: 0),
    (Name: 'XHCI_D3_STS'; Mask: $20; Block: 0),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'SPC_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'SPD_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'SPE_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'ESPISPI_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SATA_D3_STS'; Mask: $100000; Block: 0),
    (Name: 'PSTH_D3_STS'; Mask: $200000; Block: 0),
    (Name: 'DMI_D3_STS'; Mask: $400000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsD3Status1Map: array[0..5] of TPmcBitMap = (
    (Name: 'GBETSN1_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'GBE_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'ITSS_D3_STS'; Mask: $800000; Block: 0),
    (Name: 'P2S_D3_STS'; Mask: $1000000; Block: 0),
    (Name: 'CNVI_D3_STS'; Mask: $8000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsD3Status2Map: array[0..17] of TPmcBitMap = (
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
    (Name: 'SUSRAM_D3_STS'; Mask: $4; Block: 0),
    (Name: 'CSE_D3_STS'; Mask: $10; Block: 0),
    (Name: 'KVMCC_D3_STS'; Mask: $20; Block: 0),
    (Name: 'USBR0_D3_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_D3_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_D3_STS'; Mask: $100; Block: 0),
    (Name: 'SMT2_D3_STS'; Mask: $200; Block: 0),
    (Name: 'SMT3_D3_STS'; Mask: $400; Block: 0),
    (Name: 'SMT4_D3_STS'; Mask: $800; Block: 0),
    (Name: 'SMT5_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SMT6_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'CLINK_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'PTIO_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'PMT_D3_STS'; Mask: $20000; Block: 0),
    (Name: 'SMS1_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_D3_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsD3Status3Map: array[0..5] of TPmcBitMap = (
    (Name: 'ESE_D3_STS'; Mask: $8; Block: 0),
    (Name: 'GBETSN_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'ACE_D3_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsVnnReqStatus0Map: array[0..2] of TPmcBitMap = (
    (Name: 'FIA_VNN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'ESPISPI_VNN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsVnnReqStatus1Map: array[0..7] of TPmcBitMap = (
    (Name: 'NPK_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'DFXAGG_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'EXI_VNN_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'SMB_VNN_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'LPC_VNN_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: 'CNVI_VNN_REQ_STS'; Mask: $8000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsVnnReqStatus2Map: array[0..14] of TPmcBitMap = (
    (Name: 'FIA2_VNN_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'CSMERTC_VNN_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'CSE_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'ISH_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'SMT4_VNN_REQ_STS'; Mask: $800; Block: 0),
    (Name: 'CLINK_VNN_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'SMS1_VNN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'GPIOCOM4_VNN_REQ_STS'; Mask: $100000; Block: 0),
    (Name: 'GPIOCOM3_VNN_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'GPIOCOM2_VNN_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'GPIOCOM1_VNN_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'GPIOCOM0_VNN_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsVnnReqStatus3Map: array[0..4] of TPmcBitMap = (
    (Name: 'ESE_VNN_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'DTS0_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'GPIOCOM5_VNN_REQ_STS'; Mask: $800; Block: 0),
    (Name: 'FIA1_VNN_REQ_STS'; Mask: $1000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsVnnMiscStatusMap: array[0..26] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'TS_OFF_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'PNDE_MET_REQ_STS'; Mask: $4; Block: 0),
    (Name: 'PCIE_DEEP_PM_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'FW_THROTTLE_ALLOWED_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'ISH_VNNAON_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'IOE_COND_MET_S02I2_0_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'IOE_COND_MET_S02I2_1_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'IOE_COND_MET_S02I2_2_REQ_STS'; Mask: $400; Block: 0),
    (Name: 'PLT_GREATER_REQ_STS'; Mask: $800; Block: 0),
    (Name: 'PMC_IDLE_FB_OCP_REQ_STS'; Mask: $2000; Block: 0),
    (Name: 'PM_SYNC_STATES_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'EA_REQ_STS'; Mask: $8000; Block: 0),
    (Name: 'DMI_CLKREQ_B_REQ_STS'; Mask: $10000; Block: 0),
    (Name: 'BRK_EV_EN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'AUTO_DEMO_EN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'ITSS_CLK_SRC_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'ARC_IDLE_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'DMI_IN_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'FIA_DEEP_PM_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'XDCI_ATTACHED_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: 'ARC_INTERRUPT_WAKE_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'PRE_WAKE0_REQ_STS'; Mask: $8000000; Block: 0),
    (Name: 'PRE_WAKE1_REQ_STS'; Mask: $10000000; Block: 0),
    (Name: 'PRE_WAKE2_EN_REQ_STS'; Mask: $20000000; Block: 0),
    (Name: 'CNVI_V1P05_REQ_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsSignalStatusMap: array[0..16] of TPmcBitMap = (
    (Name: 'LSX_Wake0_STS'; Mask: $1; Block: 0),
    (Name: 'LSX_Wake1_STS'; Mask: $2; Block: 0),
    (Name: 'LSX_Wake2_STS'; Mask: $4; Block: 0),
    (Name: 'LSX_Wake3_STS'; Mask: $8; Block: 0),
    (Name: 'LSX_Wake4_STS'; Mask: $10; Block: 0),
    (Name: 'LSX_Wake5_STS'; Mask: $20; Block: 0),
    (Name: 'LSX_Wake6_STS'; Mask: $40; Block: 0),
    (Name: 'LSX_Wake7_STS'; Mask: $80; Block: 0),
    (Name: 'Int_Timer_SS_Wake0_STS'; Mask: $100; Block: 0),
    (Name: 'Int_Timer_SS_Wake1_STS'; Mask: $200; Block: 0),
    (Name: 'Int_Timer_SS_Wake0_STS'; Mask: $400; Block: 0),
    (Name: 'Int_Timer_SS_Wake1_STS'; Mask: $800; Block: 0),
    (Name: 'Int_Timer_SS_Wake2_STS'; Mask: $1000; Block: 0),
    (Name: 'Int_Timer_SS_Wake3_STS'; Mask: $2000; Block: 0),
    (Name: 'Int_Timer_SS_Wake4_STS'; Mask: $4000; Block: 0),
    (Name: 'Int_Timer_SS_Wake5_STS'; Mask: $8000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ArlPchsLpmMaps: array[0..14] of PPmcBitMap = (
    @ArlPchsClocksourceStatusMap[0],
    @ArlPchsPowerGatingStatus0Map[0],
    @ArlPchsPowerGatingStatus1Map[0],
    @ArlPchsPowerGatingStatus2Map[0],
    @ArlPchsD3Status0Map[0],
    @ArlPchsD3Status1Map[0],
    @ArlPchsD3Status2Map[0],
    @ArlPchsD3Status3Map[0],
    @ArlPchsVnnReqStatus0Map[0],
    @ArlPchsVnnReqStatus1Map[0],
    @ArlPchsVnnReqStatus2Map[0],
    @ArlPchsVnnReqStatus3Map[0],
    @ArlPchsVnnMiscStatusMap[0],
    @ArlPchsSignalStatusMap[0],
    nil);

  ArlPchsRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtArlSocsPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @ArlPchsLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @ArlPchsLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2720;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 9;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 26;
    PmVric1Offset: 0;
    S0ixBlockerOffset: 0;
    S0ixBlockerCount: 0;
    BlockerRequirementOffset: 0;
    LpmMapCount: 14;
    LpmModeCount: 0;
    LpmResidencyCounterStepX2: 61;
    LpmStatusLatchEnableOffset: $16F8;
    LpmEnableOffset: $1798;
    LpmPriorityOffset: $179C;
    LpmResidencyOffset: $17A0;
    LpmStatusOffset: $1700;
    LpmLiveStatusOffset: $175C;
    Etr3Offset: $1048;
    LpmRegisterIndex: @ArlLpmRegIndex[0];
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: $1092101);

  ArlPmcInfoList: array[0..4] of TPmcInfo = (
    (DeviceId: $7ECF; Map: @MtlIoepRegMap),
    (DeviceId: $AE7F; Map: @ArlSocsRegMap),
    (DeviceId: $7F27; Map: @ArlPchsRegMap),
    (DeviceId: $777F; Map: @MtlSocmRegMap),
    (DeviceId: 0; Map: nil));

  ArlPmcList: array[0..2] of Byte = (0, 1, 2);

  ArlHPmcList: array[0..1] of Byte = (0, 1);

  ArlPmtDmuGuids: array[0..1] of LongWord = ($1A06A102, $0);


  ArlHPmtDmuGuids: array[0..2] of LongWord = ($1A06A102, $1A06A101, $0);


  ArlPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: @ArlPmtDmuGuids[0];
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 3;
    PmcList: @ArlPmcList[0];
    RegisterMapList: @ArlPmcInfoList[0];
    Map: @ArlSocsRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: True;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsLpmTable;
    SsramHidden: True;
    DieC6Offset: $F;
    D3DeviceCount: 2;
    D3Devices: ($AD1D, $AE4C, $0000, $0000));

  ArlHPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: @ArlHPmtDmuGuids[0];
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 2;
    PmcList: @ArlHPmcList[0];
    RegisterMapList: @ArlPmcInfoList[0];
    Map: @MtlSocmRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: True;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsLpmTable;
    SsramHidden: True;
    DieC6Offset: $F;
    D3DeviceCount: 2;
    D3Devices: ($7D1D, $774C, $0000, $0000));

implementation

end.
