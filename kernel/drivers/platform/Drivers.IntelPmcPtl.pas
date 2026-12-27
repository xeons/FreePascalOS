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
  drivers/platform/x86/intel/pmc/ptl.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcPtl;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes;

const
  PtlPcdpPfearMap: array[0..96] of TPmcBitMap = (
    (Name: 'PMC_0'; Mask: $1; Block: 0),
    (Name: 'FUSE_OSSE'; Mask: $2; Block: 0),
    (Name: 'ESPISPI'; Mask: $4; Block: 0),
    (Name: 'XHCI'; Mask: $8; Block: 0),
    (Name: 'SPA'; Mask: $10; Block: 0),
    (Name: 'SPB'; Mask: $20; Block: 0),
    (Name: 'MPFPW2'; Mask: $40; Block: 0),
    (Name: 'GBE'; Mask: $80; Block: 0),
    (Name: 'SBR16B20'; Mask: $1; Block: 0),
    (Name: 'SBR8B20'; Mask: $2; Block: 0),
    (Name: 'SBR16B21'; Mask: $4; Block: 0),
    (Name: 'DBG_SBR16B'; Mask: $8; Block: 0),
    (Name: 'OSSE_HOTHAM'; Mask: $10; Block: 0),
    (Name: 'D2D_DISP_1'; Mask: $20; Block: 0),
    (Name: 'LPSS'; Mask: $40; Block: 0),
    (Name: 'LPC'; Mask: $80; Block: 0),
    (Name: 'SMB'; Mask: $1; Block: 0),
    (Name: 'ISH'; Mask: $2; Block: 0),
    (Name: 'SBR16B2'; Mask: $4; Block: 0),
    (Name: 'NPK_0'; Mask: $8; Block: 0),
    (Name: 'D2D_NOC_1'; Mask: $10; Block: 0),
    (Name: 'SBR8B2'; Mask: $20; Block: 0),
    (Name: 'FUSE'; Mask: $40; Block: 0),
    (Name: 'SBR16B0'; Mask: $80; Block: 0),
    (Name: 'PSF0'; Mask: $1; Block: 0),
    (Name: 'XDCI'; Mask: $2; Block: 0),
    (Name: 'EXI'; Mask: $4; Block: 0),
    (Name: 'CSE'; Mask: $8; Block: 0),
    (Name: 'KVMCC'; Mask: $10; Block: 0),
    (Name: 'PMT'; Mask: $20; Block: 0),
    (Name: 'CLINK'; Mask: $40; Block: 0),
    (Name: 'PTIO'; Mask: $80; Block: 0),
    (Name: 'USBR0'; Mask: $1; Block: 0),
    (Name: 'SUSRAM'; Mask: $2; Block: 0),
    (Name: 'SMT1'; Mask: $4; Block: 0),
    (Name: 'MPFPW1'; Mask: $8; Block: 0),
    (Name: 'SMS2'; Mask: $10; Block: 0),
    (Name: 'SMS1'; Mask: $20; Block: 0),
    (Name: 'CSMERTC'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_0'; Mask: $1; Block: 0),
    (Name: 'ESE'; Mask: $2; Block: 0),
    (Name: 'P2SB8B'; Mask: $4; Block: 0),
    (Name: 'SBR16B7'; Mask: $8; Block: 0),
    (Name: 'SBR16B3'; Mask: $10; Block: 0),
    (Name: 'OSSE_SMT1'; Mask: $20; Block: 0),
    (Name: 'D2D_DISP'; Mask: $40; Block: 0),
    (Name: 'DBG_SBR'; Mask: $80; Block: 0),
    (Name: 'U3FPW1'; Mask: $1; Block: 0),
    (Name: 'FIA_X'; Mask: $2; Block: 0),
    (Name: 'PSF4'; Mask: $4; Block: 0),
    (Name: 'CNVI'; Mask: $8; Block: 0),
    (Name: 'UFSX2'; Mask: $10; Block: 0),
    (Name: 'ENDBG'; Mask: $20; Block: 0),
    (Name: 'DBC'; Mask: $40; Block: 0),
    (Name: 'FIA_PG'; Mask: $80; Block: 0),
    (Name: 'D2D_IPU'; Mask: $1; Block: 0),
    (Name: 'NPK1'; Mask: $2; Block: 0),
    (Name: 'FIACPCB_X'; Mask: $4; Block: 0),
    (Name: 'SBR8B4'; Mask: $8; Block: 0),
    (Name: 'DBG_PSF'; Mask: $10; Block: 0),
    (Name: 'PSF6'; Mask: $20; Block: 0),
    (Name: 'UFSPW1'; Mask: $40; Block: 0),
    (Name: 'FIA_U'; Mask: $80; Block: 0),
    (Name: 'PSF8'; Mask: $1; Block: 0),
    (Name: 'SBR16B4'; Mask: $2; Block: 0),
    (Name: 'SBR16B5'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U'; Mask: $8; Block: 0),
    (Name: 'TAM'; Mask: $10; Block: 0),
    (Name: 'D2D_NOC_2'; Mask: $20; Block: 0),
    (Name: 'TBTLSX'; Mask: $40; Block: 0),
    (Name: 'THC0'; Mask: $80; Block: 0),
    (Name: 'THC1'; Mask: $1; Block: 0),
    (Name: 'PMC_1'; Mask: $2; Block: 0),
    (Name: 'SBR8B1'; Mask: $4; Block: 0),
    (Name: 'TCSS'; Mask: $8; Block: 0),
    (Name: 'DISP_PGA'; Mask: $10; Block: 0),
    (Name: 'SBR16B1'; Mask: $20; Block: 0),
    (Name: 'SBRG'; Mask: $40; Block: 0),
    (Name: 'PSF5'; Mask: $80; Block: 0),
    (Name: 'P2SB16B'; Mask: $1; Block: 0),
    (Name: 'ACE_0'; Mask: $2; Block: 0),
    (Name: 'ACE_1'; Mask: $4; Block: 0),
    (Name: 'ACE_2'; Mask: $8; Block: 0),
    (Name: 'ACE_3'; Mask: $10; Block: 0),
    (Name: 'ACE_4'; Mask: $20; Block: 0),
    (Name: 'ACE_5'; Mask: $40; Block: 0),
    (Name: 'ACE_6'; Mask: $80; Block: 0),
    (Name: 'ACE_7'; Mask: $1; Block: 0),
    (Name: 'ACE_8'; Mask: $2; Block: 0),
    (Name: 'ACE_9'; Mask: $4; Block: 0),
    (Name: 'ACE_10'; Mask: $8; Block: 0),
    (Name: 'FIACPCB_PG'; Mask: $10; Block: 0),
    (Name: 'SBR16B6'; Mask: $20; Block: 0),
    (Name: 'OSSE'; Mask: $40; Block: 0),
    (Name: 'SBR8B0'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtPtlPcdpPfearMap: array[0..1] of PPmcBitMap = (
    @PtlPcdpPfearMap[0],
    nil);

  PtlPcdpLtrShowMap: array[0..30] of TPmcBitMap = (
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
    (Name: 'OSSE'; Mask: $1B88; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $1C2C; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1C28; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpClocksourceStatusMap: array[0..22] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 1),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 1),
    (Name: 'AON5_OFF_STS'; Mask: $8; Block: 1),
    (Name: 'AON1_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'XTAL_LVM_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'MPFPW1_0_PLL_OFF_STS'; Mask: $40; Block: 1),
    (Name: 'USB3_PLL_OFF_STS'; Mask: $100; Block: 1),
    (Name: 'AON3_SPL_OFF_STS'; Mask: $200; Block: 1),
    (Name: 'MPFPW2_0_PLL_OFF_STS'; Mask: $1000; Block: 1),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 1),
    (Name: 'USB2_PLL_OFF_STS'; Mask: $40000; Block: 0),
    (Name: 'SAF_PLL_OFF_STS'; Mask: $80000; Block: 1),
    (Name: 'SE_TCSS_PLL_OFF_STS'; Mask: $100000; Block: 1),
    (Name: 'DDI_PLL_OFF_STS'; Mask: $200000; Block: 1),
    (Name: 'FILTER_PLL_OFF_STS'; Mask: $400000; Block: 1),
    (Name: 'ACE_PLL_OFF_STS'; Mask: $1000000; Block: 0),
    (Name: 'FABRIC_PLL_OFF_STS'; Mask: $2000000; Block: 1),
    (Name: 'SOC_PLL_OFF_STS'; Mask: $4000000; Block: 1),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 1),
    (Name: 'IMG_PLL_OFF_STS'; Mask: $20000000; Block: 1),
    (Name: 'RTC_PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpPowerGatingStatus0Map: array[0..32] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FUSE_OSSE_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 1),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 1),
    (Name: 'MPFPW2_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 1),
    (Name: 'SBR16B20_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'SBR8B20_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR16B21_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'DBG_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'OSSE_HOTHAM_PGD0_PG_STS'; Mask: $1000; Block: 1),
    (Name: 'D2D_DISP_PGD1_PG_STS'; Mask: $2000; Block: 1),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 1),
    (Name: 'LPC_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'SBR16B2_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'D2D_NOC_PGD1_PG_STS'; Mask: $100000; Block: 1),
    (Name: 'SBR8B2_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR16B0_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'PSF0_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 1),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 1),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 1),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 1),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 1),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $80000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpPowerGatingStatus1Map: array[0..32] of TPmcBitMap = (
    (Name: 'USBR0_PGD0_PG_STS'; Mask: $1; Block: 1),
    (Name: 'SUSRAM_PGD0_PG_STS'; Mask: $2; Block: 1),
    (Name: 'SMT1_PGD0_PG_STS'; Mask: $4; Block: 1),
    (Name: 'MPFPW1_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SMS2_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'SMS1_PGD0_PG_STS'; Mask: $20; Block: 1),
    (Name: 'CSMERTC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'ESE_PGD0_PG_STS'; Mask: $200; Block: 1),
    (Name: 'P2SB8B_PGD0_PG_STS'; Mask: $400; Block: 1),
    (Name: 'SBR16B7_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'SBR16B3_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'OSSE_SMT1_PGD0_PG_STS'; Mask: $2000; Block: 1),
    (Name: 'D2D_DISP_PGD0_PG_STS'; Mask: $4000; Block: 1),
    (Name: 'DBG_SBR_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'U3FPW1_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'FIA_X_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'PSF4_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'CNVI_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'UFSX2_PGD0_PG_STS'; Mask: $100000; Block: 1),
    (Name: 'ENDBG_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'DBC_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'FIA_PG_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'D2D_IPU_PGD0_PG_STS'; Mask: $1000000; Block: 1),
    (Name: 'NPK_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'FIACPCB_X_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'SBR8B4_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'DBG_PSF_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PSF6_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'UFSPW1_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'FIA_U_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpPowerGatingStatus2Map: array[0..32] of TPmcBitMap = (
    (Name: 'PSF8_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'SBR16B4_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SBR16B5_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'D2D_NOC_PGD0_PG_STS'; Mask: $20; Block: 1),
    (Name: 'TBTLSX_PGD0_PG_STS'; Mask: $40; Block: 1),
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 1),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 1),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR8B1_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'TCSS_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'DISP_PGA_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SBR16B1_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'SBRG_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'PSF5_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'P2SB16B_PGD0_PG_STS'; Mask: $10000; Block: 1),
    (Name: 'ACE_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'ACE_PGD1_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'ACE_PGD2_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'ACE_PGD3_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'ACE_PGD4_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'ACE_PGD5_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'ACE_PGD6_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'ACE_PGD7_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'ACE_PGD8_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'ACE_PGD9_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'ACE_PGD10_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'FIACPCB_PG_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'SBR16B6_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'OSSE_PGD0_PG_STS'; Mask: $40000000; Block: 1),
    (Name: 'SBR8B0_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpD3Status0Map: array[0..9] of TPmcBitMap = (
    (Name: 'LPSS_D3_STS'; Mask: $8; Block: 1),
    (Name: 'XDCI_D3_STS'; Mask: $10; Block: 1),
    (Name: 'XHCI_D3_STS'; Mask: $20; Block: 1),
    (Name: 'OSSE_D3_STS'; Mask: $40; Block: 0),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'ESPISPI_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'PSTH_D3_STS'; Mask: $200000; Block: 0),
    (Name: 'OSSE_SMT1_D3_STS'; Mask: $40000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpD3Status1Map: array[0..6] of TPmcBitMap = (
    (Name: 'GBE_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'ITSS_D3_STS'; Mask: $800000; Block: 0),
    (Name: 'CNVI_D3_STS'; Mask: $8000000; Block: 0),
    (Name: 'UFSX2_D3_STS'; Mask: $10000000; Block: 1),
    (Name: 'OSSE_HOTHAM_D3_STS'; Mask: $20000000; Block: 0),
    (Name: 'ESE_D3_STS'; Mask: $40000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpD3Status2Map: array[0..15] of TPmcBitMap = (
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
    (Name: 'SUSRAM_D3_STS'; Mask: $4; Block: 0),
    (Name: 'CSE_D3_STS'; Mask: $10; Block: 0),
    (Name: 'KVMCC_D3_STS'; Mask: $20; Block: 0),
    (Name: 'USBR0_D3_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_D3_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_D3_STS'; Mask: $100; Block: 0),
    (Name: 'SMT2_D3_STS'; Mask: $200; Block: 0),
    (Name: 'SMT3_D3_STS'; Mask: $400; Block: 0),
    (Name: 'OSSE_SMT2_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'CLINK_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'PTIO_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'PMT_D3_STS'; Mask: $20000; Block: 0),
    (Name: 'SMS1_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_D3_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpD3Status3Map: array[0..4] of TPmcBitMap = (
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 1),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 1),
    (Name: 'OSSE_SMT3_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'ACE_D3_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpVnnReqStatus0Map: array[0..4] of TPmcBitMap = (
    (Name: 'LPSS_VNN_REQ_STS'; Mask: $8; Block: 1),
    (Name: 'OSSE_VNN_REQ_STS'; Mask: $40; Block: 1),
    (Name: 'ESPISPI_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: 'OSSE_SMT1_VNN_REQ_STS'; Mask: $40000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpVnnReqStatus1Map: array[0..8] of TPmcBitMap = (
    (Name: 'NPK_VNN_REQ_STS'; Mask: $10; Block: 1),
    (Name: 'DFXAGG_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'EXI_VNN_REQ_STS'; Mask: $200; Block: 1),
    (Name: 'P2D_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $80000; Block: 1),
    (Name: 'SMB_VNN_REQ_STS'; Mask: $2000000; Block: 1),
    (Name: 'LPC_VNN_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: 'ESE_VNN_REQ_STS'; Mask: $40000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpVnnReqStatus2Map: array[0..12] of TPmcBitMap = (
    (Name: 'CSMERTC_VNN_REQ_STS'; Mask: $2; Block: 1),
    (Name: 'CSE_VNN_REQ_STS'; Mask: $10; Block: 1),
    (Name: 'ISH_VNN_REQ_STS'; Mask: $80; Block: 1),
    (Name: 'SMT1_VNN_REQ_STS'; Mask: $100; Block: 1),
    (Name: 'CLINK_VNN_REQ_STS'; Mask: $4000; Block: 1),
    (Name: 'SMS1_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: 'SMS2_VNN_REQ_STS'; Mask: $80000; Block: 1),
    (Name: 'GPIOCOM4_VNN_REQ_STS'; Mask: $100000; Block: 1),
    (Name: 'GPIOCOM3_VNN_REQ_STS'; Mask: $200000; Block: 1),
    (Name: 'GPIOCOM1_VNN_REQ_STS'; Mask: $800000; Block: 1),
    (Name: 'GPIOCOM0_VNN_REQ_STS'; Mask: $1000000; Block: 1),
    (Name: 'DISP_SHIM_VNN_REQ_STS'; Mask: $4000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpVnnReqStatus3Map: array[0..2] of TPmcBitMap = (
    (Name: 'DTS0_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'GPIOCOM5_VNN_REQ_STS'; Mask: $800; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpVnnMiscStatusMap: array[0..29] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'TS_OFF_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'PNDE_MET_REQ_STS'; Mask: $4; Block: 1),
    (Name: 'PG5_PMA0_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'FW_THROTTLE_ALLOWED_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'VNN_SOC_REQ_STS'; Mask: $40; Block: 1),
    (Name: 'ISH_VNNAON_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_CFI_QACTIVE_REQ_STS'; Mask: $100; Block: 1),
    (Name: 'D2D_NOC_GPSB_QACTIVE_REQ_STS'; Mask: $200; Block: 1),
    (Name: 'D2D_IPU_QACTIVE_REQ_STS'; Mask: $400; Block: 1),
    (Name: 'PLT_GREATER_REQ_STS'; Mask: $800; Block: 1),
    (Name: 'ALL_SBR_IDLE_REQ_STS'; Mask: $1000; Block: 0),
    (Name: 'PMC_IDLE_FB_OCP_REQ_STS'; Mask: $2000; Block: 0),
    (Name: 'PM_SYNC_STATES_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'EA_REQ_STS'; Mask: $8000; Block: 0),
    (Name: 'MPHY_CORE_OFF_REQ_STS'; Mask: $10000; Block: 0),
    (Name: 'BRK_EV_EN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'AUTO_DEMO_EN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'ITSS_CLK_SRC_REQ_STS'; Mask: $80000; Block: 1),
    (Name: 'ARC_IDLE_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'PG5_PMA1_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'FIA_DEEP_PM_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'XDCI_ATTACHED_REQ_STS'; Mask: $1000000; Block: 1),
    (Name: 'ARC_INTERRUPT_WAKE_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'D2D_DISP_DDI_QACTIVE_REQ_STS'; Mask: $4000000; Block: 1),
    (Name: 'PRE_WAKE0_REQ_STS'; Mask: $8000000; Block: 1),
    (Name: 'PRE_WAKE1_REQ_STS'; Mask: $10000000; Block: 1),
    (Name: 'PRE_WAKE2_REQ_STS'; Mask: $20000000; Block: 1),
    (Name: 'D2D_DISP_EDP_QACTIVE_REQ_STS'; Mask: $80000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpSignalStatusMap: array[0..16] of TPmcBitMap = (
    (Name: 'LSX_Wake0_STS'; Mask: $1; Block: 0),
    (Name: 'LSX_Wake1_STS'; Mask: $2; Block: 0),
    (Name: 'LSX_Wake2_STS'; Mask: $4; Block: 0),
    (Name: 'LSX_Wake3_STS'; Mask: $8; Block: 0),
    (Name: 'LSX_Wake4_STS'; Mask: $10; Block: 0),
    (Name: 'LSX_Wake5_STS'; Mask: $20; Block: 0),
    (Name: 'LSX_Wake6_STS'; Mask: $40; Block: 0),
    (Name: 'LSX_Wake7_STS'; Mask: $80; Block: 0),
    (Name: 'LPSS_Wake0_STS'; Mask: $100; Block: 1),
    (Name: 'LPSS_Wake1_STS'; Mask: $200; Block: 1),
    (Name: 'Int_Timer_SS_Wake0_STS'; Mask: $400; Block: 1),
    (Name: 'Int_Timer_SS_Wake1_STS'; Mask: $800; Block: 1),
    (Name: 'Int_Timer_SS_Wake2_STS'; Mask: $1000; Block: 1),
    (Name: 'Int_Timer_SS_Wake3_STS'; Mask: $2000; Block: 1),
    (Name: 'Int_Timer_SS_Wake4_STS'; Mask: $4000; Block: 1),
    (Name: 'Int_Timer_SS_Wake5_STS'; Mask: $8000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpRscStatusMap: array[0..8] of TPmcBitMap = (
    (Name: 'Memory'; Mask: $0; Block: 1),
    (Name: 'PSF0'; Mask: $0; Block: 1),
    (Name: 'PSF4'; Mask: $0; Block: 1),
    (Name: 'PSF5'; Mask: $0; Block: 1),
    (Name: 'PSF6'; Mask: $0; Block: 1),
    (Name: 'PSF8'; Mask: $0; Block: 1),
    (Name: 'SAF_CFI_LINK'; Mask: $0; Block: 1),
    (Name: 'SB'; Mask: $0; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  PtlPcdpLpmMaps: array[0..14] of PPmcBitMap = (
    @PtlPcdpClocksourceStatusMap[0],
    @PtlPcdpPowerGatingStatus0Map[0],
    @PtlPcdpPowerGatingStatus1Map[0],
    @PtlPcdpPowerGatingStatus2Map[0],
    @PtlPcdpD3Status0Map[0],
    @PtlPcdpD3Status1Map[0],
    @PtlPcdpD3Status2Map[0],
    @PtlPcdpD3Status3Map[0],
    @PtlPcdpVnnReqStatus0Map[0],
    @PtlPcdpVnnReqStatus1Map[0],
    @PtlPcdpVnnReqStatus2Map[0],
    @PtlPcdpVnnReqStatus3Map[0],
    @PtlPcdpVnnMiscStatusMap[0],
    @PtlPcdpSignalStatusMap[0],
    nil);

  PtlPcdpBlkMaps: array[0..15] of PPmcBitMap = (
    @PtlPcdpPowerGatingStatus0Map[0],
    @PtlPcdpPowerGatingStatus1Map[0],
    @PtlPcdpPowerGatingStatus2Map[0],
    @PtlPcdpRscStatusMap[0],
    @PtlPcdpVnnReqStatus0Map[0],
    @PtlPcdpVnnReqStatus1Map[0],
    @PtlPcdpVnnReqStatus2Map[0],
    @PtlPcdpVnnReqStatus3Map[0],
    @PtlPcdpD3Status0Map[0],
    @PtlPcdpD3Status1Map[0],
    @PtlPcdpD3Status2Map[0],
    @PtlPcdpD3Status3Map[0],
    @PtlPcdpClocksourceStatusMap[0],
    @PtlPcdpVnnMiscStatusMap[0],
    @PtlPcdpSignalStatusMap[0],
    nil);

  PtlPcdpRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtPtlPcdpPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @PtlPcdpLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @PtlPcdpLpmMaps[0];
    S0ixBlockerMaps: @PtlPcdpBlkMaps[0];
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $31A8;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 12;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 27;
    PmVric1Offset: 0;
    S0ixBlockerOffset: $2004;
    S0ixBlockerCount: 106;
    BlockerRequirementOffset: 55;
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
    LpmRegisterIndex: nil;
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: $47179370);

  PtlPmcInfoList: array[0..2] of TPmcInfo = (
    (DeviceId: $E37F; Map: @PtlPcdpRegMap),
    (DeviceId: $E47F; Map: @PtlPcdpRegMap),
    (DeviceId: 0; Map: nil));

  PtlPmcList: array[0..0] of Byte = (0);


  PtlPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: nil;
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 1;
    PmcList: @PtlPmcList[0];
    RegisterMapList: @PtlPmcInfoList[0];
    Map: @PtlPcdpRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: True;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsBlockerTable;
    SsramHidden: True;
    DieC6Offset: 0;
    D3DeviceCount: 2;
    D3Devices: ($B05D, $B03E, $0000, $0000));

implementation

end.
