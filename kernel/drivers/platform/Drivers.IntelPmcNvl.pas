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
  drivers/platform/x86/intel/pmc/nvl.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcNvl;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcPtl;

const
  NvlPcdhPfearMap: array[0..98] of TPmcBitMap = (
    (Name: 'PMC_PGD0'; Mask: $1; Block: 0),
    (Name: 'FUSE_OSSE_PGD0'; Mask: $2; Block: 0),
    (Name: 'SPI_PGD0'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0'; Mask: $20; Block: 0),
    (Name: 'MPFPW2_PGD0'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0'; Mask: $80; Block: 0),
    (Name: 'SBR16B20_PGD0'; Mask: $1; Block: 0),
    (Name: 'DBG_SBR_PGD0'; Mask: $2; Block: 0),
    (Name: 'SBR16B7_PGD0'; Mask: $4; Block: 0),
    (Name: 'STRC_PGD0'; Mask: $8; Block: 0),
    (Name: 'SBR16B8_PGD0'; Mask: $10; Block: 0),
    (Name: 'D2D_DISP_PGD1'; Mask: $20; Block: 0),
    (Name: 'LPSS_PGD0'; Mask: $40; Block: 0),
    (Name: 'LPC_PGD0'; Mask: $80; Block: 0),
    (Name: 'SMB_PGD0'; Mask: $1; Block: 0),
    (Name: 'ISH_PGD0'; Mask: $2; Block: 0),
    (Name: 'SBR16B2_PGD0'; Mask: $4; Block: 0),
    (Name: 'NPK_PGD0'; Mask: $8; Block: 0),
    (Name: 'D2D_NOC_PGD1'; Mask: $10; Block: 0),
    (Name: 'DBG_SBR16B_PGD0'; Mask: $20; Block: 0),
    (Name: 'FUSE_PGD0'; Mask: $40; Block: 0),
    (Name: 'SBR16B0_PGD0'; Mask: $80; Block: 0),
    (Name: 'P2SB0_PGD0'; Mask: $1; Block: 0),
    (Name: 'OTG_PGD0'; Mask: $2; Block: 0),
    (Name: 'EXI_PGD0'; Mask: $4; Block: 0),
    (Name: 'CSE_PGD0'; Mask: $8; Block: 0),
    (Name: 'CSME_KVM_PGD0'; Mask: $10; Block: 0),
    (Name: 'CSME_PMT_PGD0'; Mask: $20; Block: 0),
    (Name: 'CSME_CLINK_PGD0'; Mask: $40; Block: 0),
    (Name: 'SBR16B21_PGD0'; Mask: $80; Block: 0),
    (Name: 'CSME_USBR_PGD0'; Mask: $1; Block: 0),
    (Name: 'SBR16B22_PGD0'; Mask: $2; Block: 0),
    (Name: 'CSME_SMT1_PGD0'; Mask: $4; Block: 0),
    (Name: 'MPFPW1_PGD0'; Mask: $8; Block: 0),
    (Name: 'CSME_SMS2_PGD0'; Mask: $10; Block: 0),
    (Name: 'CSME_SMS_PGD0'; Mask: $20; Block: 0),
    (Name: 'CSME_RTC_PGD0'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_PGD0'; Mask: $1; Block: 0),
    (Name: 'ESE_PGD0'; Mask: $2; Block: 0),
    (Name: 'SBR16B6_PGD0'; Mask: $4; Block: 0),
    (Name: 'P2SB1_PGD0'; Mask: $8; Block: 0),
    (Name: 'SBR16B3_PGD0'; Mask: $10; Block: 0),
    (Name: 'OSSE_SMT1_PGD0'; Mask: $20; Block: 0),
    (Name: 'D2D_DISP_PGD0'; Mask: $40; Block: 0),
    (Name: 'SNPS_USB2_A_PGD0'; Mask: $80; Block: 0),
    (Name: 'U3FPW1_PGD0'; Mask: $1; Block: 0),
    (Name: 'FIA_X_PGD0'; Mask: $2; Block: 0),
    (Name: 'PSF4_PGD0'; Mask: $4; Block: 0),
    (Name: 'CNVI_PGD0'; Mask: $8; Block: 0),
    (Name: 'UFSX2_PGD0'; Mask: $10; Block: 0),
    (Name: 'ENDBG_PGD0'; Mask: $20; Block: 0),
    (Name: 'DBC_PGD0'; Mask: $40; Block: 0),
    (Name: 'FIA_PG_PGD0'; Mask: $80; Block: 0),
    (Name: 'D2D_IPU_PGD0'; Mask: $1; Block: 0),
    (Name: 'NPK_PGD1'; Mask: $2; Block: 0),
    (Name: 'FIACPCB_X_PGD0'; Mask: $4; Block: 0),
    (Name: 'SBR8B4_PGD0'; Mask: $8; Block: 0),
    (Name: 'DBG_PSF_PGD0'; Mask: $10; Block: 0),
    (Name: 'PSF6_PGD0'; Mask: $20; Block: 0),
    (Name: 'UFSPW1_PGD0'; Mask: $40; Block: 0),
    (Name: 'FIA_U_PGD0'; Mask: $80; Block: 0),
    (Name: 'PSF8_PGD0'; Mask: $1; Block: 0),
    (Name: 'SBR16B9_PGD0'; Mask: $2; Block: 0),
    (Name: 'PSF0_PGD0'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0'; Mask: $10; Block: 0),
    (Name: 'D2D_NOC_PGD2'; Mask: $20; Block: 0),
    (Name: 'SBR8B2_PGD0'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0'; Mask: $1; Block: 0),
    (Name: 'PMC_PGD1'; Mask: $2; Block: 0),
    (Name: 'DISP_PGA1_PGD0'; Mask: $4; Block: 0),
    (Name: 'TCSS_PGD0'; Mask: $8; Block: 0),
    (Name: 'DISP_PGA_PGD0'; Mask: $10; Block: 0),
    (Name: 'SBR16B1_PGD0'; Mask: $20; Block: 0),
    (Name: 'SBRG_PGD0'; Mask: $40; Block: 0),
    (Name: 'PSF5_PGD0'; Mask: $80; Block: 0),
    (Name: 'SBR8B3_PGD0'; Mask: $1; Block: 0),
    (Name: 'ACE_PGD0'; Mask: $2; Block: 0),
    (Name: 'ACE_PGD1'; Mask: $4; Block: 0),
    (Name: 'ACE_PGD2'; Mask: $8; Block: 0),
    (Name: 'ACE_PGD3'; Mask: $10; Block: 0),
    (Name: 'ACE_PGD4'; Mask: $20; Block: 0),
    (Name: 'ACE_PGD5'; Mask: $40; Block: 0),
    (Name: 'ACE_PGD6'; Mask: $80; Block: 0),
    (Name: 'ACE_PGD7'; Mask: $1; Block: 0),
    (Name: 'ACE_PGD8'; Mask: $2; Block: 0),
    (Name: 'ACE_PGD9'; Mask: $4; Block: 0),
    (Name: 'ACE_PGD10'; Mask: $8; Block: 0),
    (Name: 'FIACPCB_PG_PGD0'; Mask: $10; Block: 0),
    (Name: 'SNPS_USB2_B_PGD0'; Mask: $20; Block: 0),
    (Name: 'OSSE_PGD0'; Mask: $40; Block: 0),
    (Name: 'SBR8B0_PGD0'; Mask: $80; Block: 0),
    (Name: 'SBR16B4_PGD0'; Mask: $1; Block: 0),
    (Name: 'CSME_PTIO_PGD0'; Mask: $2; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtNvlPcdhPfearMap: array[0..1] of PPmcBitMap = (
    @NvlPcdhPfearMap[0],
    nil);

  NvlPcdhClocksourceStatusMap: array[0..24] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 1),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 1),
    (Name: 'AON5_OFF_STS'; Mask: $8; Block: 1),
    (Name: 'AON1_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'XTAL_LVM_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'MPFPW1_0_PLL_OFF_STS'; Mask: $40; Block: 1),
    (Name: 'D2D_PLL_OFF_STS'; Mask: $80; Block: 1),
    (Name: 'USB3_PLL_OFF_STS'; Mask: $100; Block: 1),
    (Name: 'AON3_SPL_OFF_STS'; Mask: $200; Block: 1),
    (Name: 'MPFPW2_0_PLL_OFF_STS'; Mask: $1000; Block: 1),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 1),
    (Name: 'USB2_PLL_OFF_STS'; Mask: $40000; Block: 0),
    (Name: 'DDI2_PLL_OFF_STS'; Mask: $80000; Block: 1),
    (Name: 'SE_TCSS_PLL_OFF_STS'; Mask: $100000; Block: 1),
    (Name: 'DDI_PLL_OFF_STS'; Mask: $200000; Block: 1),
    (Name: 'FILTER_PLL_OFF_STS'; Mask: $400000; Block: 1),
    (Name: 'ACE_PLL_OFF_STS'; Mask: $1000000; Block: 0),
    (Name: 'FABRIC_PLL_OFF_STS'; Mask: $2000000; Block: 1),
    (Name: 'SOC_PLL_OFF_STS'; Mask: $4000000; Block: 1),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 1),
    (Name: 'IMG_PLL_OFF_STS'; Mask: $20000000; Block: 1),
    (Name: 'GENLOCK_FILTER_PLL_OFF_STS'; Mask: $40000000; Block: 1),
    (Name: 'RTC_PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhPowerGatingStatus0Map: array[0..32] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FUSE_OSSE_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 1),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 1),
    (Name: 'MPFPW2_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 1),
    (Name: 'SBR16B20_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'DBG_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR16B7_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'STRC_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'SBR16B8_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'D2D_DISP_PGD1_PG_STS'; Mask: $2000; Block: 1),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 1),
    (Name: 'LPC_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'SBR16B2_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'D2D_NOC_PGD1_PG_STS'; Mask: $100000; Block: 1),
    (Name: 'DBG_SBR16B_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR16B0_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'P2SB0_PGD0_PG_STS'; Mask: $1000000; Block: 1),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 1),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 1),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 1),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 1),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 1),
    (Name: 'SBR16B21_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhPowerGatingStatus1Map: array[0..32] of TPmcBitMap = (
    (Name: 'USBR0_PGD0_PG_STS'; Mask: $1; Block: 1),
    (Name: 'SBR16B22_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SMT1_PGD0_PG_STS'; Mask: $4; Block: 1),
    (Name: 'MPFPW1_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SMS2_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'SMS1_PGD0_PG_STS'; Mask: $20; Block: 1),
    (Name: 'CSMERTC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'ESE_PGD0_PG_STS'; Mask: $200; Block: 1),
    (Name: 'SBR16B6_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'P2SB1_PGD0_PG_STS'; Mask: $800; Block: 1),
    (Name: 'SBR16B3_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'OSSE_SMT1_PGD0_PG_STS'; Mask: $2000; Block: 1),
    (Name: 'D2D_DISP_PGD0_PG_STS'; Mask: $4000; Block: 1),
    (Name: 'SNPA_USB2_A_PGD0_PG_STS'; Mask: $8000; Block: 0),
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

  NvlPcdhPowerGatingStatus2Map: array[0..32] of TPmcBitMap = (
    (Name: 'PSF8_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'SBR16B9_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'PSF0_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'D2D_NOC_PGD2_PG_STS'; Mask: $20; Block: 1),
    (Name: 'SBR8B2_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 1),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 1),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: 'DISP_PGA1_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'TCSS_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'DISP_PGA_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SBR16B1_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'SBRG_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'PSF5_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SBR8B3_PGD0_PG_STS'; Mask: $10000; Block: 0),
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
    (Name: 'SNPS_USB2_B_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'OSSE_PGD0_PG_STS'; Mask: $40000000; Block: 1),
    (Name: 'SBR8B0_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhPowerGatingStatus3Map: array[0..2] of TPmcBitMap = (
    (Name: 'SBR16B4_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $2; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhD3Status0Map: array[0..8] of TPmcBitMap = (
    (Name: 'LPSS_D3_STS'; Mask: $8; Block: 1),
    (Name: 'XDCI_D3_STS'; Mask: $10; Block: 1),
    (Name: 'XHCI_D3_STS'; Mask: $20; Block: 1),
    (Name: 'OSSE_D3_STS'; Mask: $40; Block: 0),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'ESPISPI_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'PSTH_D3_STS'; Mask: $200000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhD3Status1Map: array[0..6] of TPmcBitMap = (
    (Name: 'OSSE_SMT1_D3_STS'; Mask: $1; Block: 0),
    (Name: 'GBE_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'ITSS_D3_STS'; Mask: $800000; Block: 0),
    (Name: 'CNVI_D3_STS'; Mask: $8000000; Block: 0),
    (Name: 'UFSX2_D3_STS'; Mask: $10000000; Block: 0),
    (Name: 'ESE_D3_STS'; Mask: $20000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhD3Status2Map: array[0..14] of TPmcBitMap = (
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
    (Name: 'CSE_D3_STS'; Mask: $10; Block: 0),
    (Name: 'KVMCC_D3_STS'; Mask: $20; Block: 0),
    (Name: 'USBR0_D3_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_D3_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_D3_STS'; Mask: $100; Block: 0),
    (Name: 'SMT2_D3_STS'; Mask: $200; Block: 0),
    (Name: 'SMT3_D3_STS'; Mask: $400; Block: 0),
    (Name: 'OSSE_SMT2_D3_STS'; Mask: $800; Block: 0),
    (Name: 'CLINK_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'PTIO_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'PMT_D3_STS'; Mask: $20000; Block: 0),
    (Name: 'SMS1_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_D3_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhD3Status3Map: array[0..4] of TPmcBitMap = (
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 1),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 1),
    (Name: 'OSSE_SMT3_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'ACE_D3_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhVnnReqStatus0Map: array[0..3] of TPmcBitMap = (
    (Name: 'LPSS_VNN_REQ_STS'; Mask: $8; Block: 1),
    (Name: 'OSSE_VNN_REQ_STS'; Mask: $40; Block: 1),
    (Name: 'ESPISPI_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhVnnReqStatus1Map: array[0..9] of TPmcBitMap = (
    (Name: 'OSSE_SMT1_VNN_REQ_STS'; Mask: $1; Block: 1),
    (Name: 'NPK_VNN_REQ_STS'; Mask: $10; Block: 1),
    (Name: 'DFXAGG_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'EXI_VNN_REQ_STS'; Mask: $200; Block: 1),
    (Name: 'P2D_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $80000; Block: 1),
    (Name: 'SMB_VNN_REQ_STS'; Mask: $2000000; Block: 1),
    (Name: 'LPC_VNN_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: 'ESE_VNN_REQ_STS'; Mask: $20000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhVnnReqStatus2Map: array[0..12] of TPmcBitMap = (
    (Name: 'CSMERTC_VNN_REQ_STS'; Mask: $2; Block: 1),
    (Name: 'CSE_VNN_REQ_STS'; Mask: $10; Block: 1),
    (Name: 'ISH_VNN_REQ_STS'; Mask: $80; Block: 1),
    (Name: 'SMT1_VNN_REQ_STS'; Mask: $100; Block: 1),
    (Name: 'CLINK_VNN_REQ_STS'; Mask: $4000; Block: 1),
    (Name: 'SMS1_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: 'SMS2_VNN_REQ_STS'; Mask: $80000; Block: 1),
    (Name: 'GPIOCOM4_VNN_REQ_STS'; Mask: $100000; Block: 1),
    (Name: 'GPIOCOM3_VNN_REQ_STS'; Mask: $200000; Block: 1),
    (Name: 'DISP_SHIM_VNN_REQ_STS'; Mask: $400000; Block: 1),
    (Name: 'GPIOCOM1_VNN_REQ_STS'; Mask: $800000; Block: 1),
    (Name: 'GPIOCOM0_VNN_REQ_STS'; Mask: $1000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhVnnReqStatus3Map: array[0..2] of TPmcBitMap = (
    (Name: 'DTS0_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'GPIOCOM5_VNN_REQ_STS'; Mask: $800; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhVnnMiscStatusMap: array[0..30] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'TS_OFF_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'PNDE_MET_REQ_STS'; Mask: $4; Block: 1),
    (Name: 'PG5_PMA0_REQ_STS'; Mask: $8; Block: 1),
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
    (Name: 'PG5_PMA1_REQ_STS'; Mask: $400000; Block: 1),
    (Name: 'FIA_DEEP_PM_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'XDCI_ATTACHED_REQ_STS'; Mask: $1000000; Block: 1),
    (Name: 'ARC_INTERRUPT_WAKE_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'D2D_DISP_DDI_QACTIVE_REQ_STS'; Mask: $4000000; Block: 1),
    (Name: 'PRE_WAKE0_REQ_STS'; Mask: $8000000; Block: 1),
    (Name: 'PRE_WAKE1_REQ_STS'; Mask: $10000000; Block: 1),
    (Name: 'PRE_WAKE2_REQ_STS'; Mask: $20000000; Block: 1),
    (Name: 'PG5_PMA2_GVNN'; Mask: $40000000; Block: 1),
    (Name: 'D2D_DISP_EDP_QACTIVE_REQ_STS'; Mask: $80000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhRscStatusMap: array[0..8] of TPmcBitMap = (
    (Name: 'CORE'; Mask: $0; Block: 1),
    (Name: 'Memory'; Mask: $0; Block: 1),
    (Name: 'PRIM_D2D'; Mask: $0; Block: 1),
    (Name: 'PSF0'; Mask: $0; Block: 1),
    (Name: 'PSF4'; Mask: $0; Block: 1),
    (Name: 'PSF6'; Mask: $0; Block: 1),
    (Name: 'PSF8'; Mask: $0; Block: 1),
    (Name: 'SB'; Mask: $0; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdhLpmMaps: array[0..15] of PPmcBitMap = (
    @NvlPcdhClocksourceStatusMap[0],
    @NvlPcdhPowerGatingStatus0Map[0],
    @NvlPcdhPowerGatingStatus1Map[0],
    @NvlPcdhPowerGatingStatus2Map[0],
    @NvlPcdhPowerGatingStatus3Map[0],
    @NvlPcdhD3Status0Map[0],
    @NvlPcdhD3Status1Map[0],
    @NvlPcdhD3Status2Map[0],
    @NvlPcdhD3Status3Map[0],
    @NvlPcdhVnnReqStatus0Map[0],
    @NvlPcdhVnnReqStatus1Map[0],
    @NvlPcdhVnnReqStatus2Map[0],
    @NvlPcdhVnnReqStatus3Map[0],
    @NvlPcdhVnnMiscStatusMap[0],
    @PtlPcdpSignalStatusMap[0],
    nil);

  NvlPcdhBlkMaps: array[0..16] of PPmcBitMap = (
    @NvlPcdhPowerGatingStatus0Map[0],
    @NvlPcdhPowerGatingStatus1Map[0],
    @NvlPcdhPowerGatingStatus2Map[0],
    @NvlPcdhPowerGatingStatus3Map[0],
    @NvlPcdhRscStatusMap[0],
    @NvlPcdhVnnReqStatus0Map[0],
    @NvlPcdhVnnReqStatus1Map[0],
    @NvlPcdhVnnReqStatus2Map[0],
    @NvlPcdhVnnReqStatus3Map[0],
    @NvlPcdhD3Status0Map[0],
    @NvlPcdhD3Status1Map[0],
    @NvlPcdhD3Status2Map[0],
    @NvlPcdhD3Status3Map[0],
    @NvlPcdhClocksourceStatusMap[0],
    @NvlPcdhVnnMiscStatusMap[0],
    @PtlPcdpSignalStatusMap[0],
    nil);

  NvlPcdsPfearMap: array[0..96] of TPmcBitMap = (
    (Name: 'PMC_PGD0'; Mask: $1; Block: 0),
    (Name: 'FUSE_OSSE_PGD0'; Mask: $2; Block: 0),
    (Name: 'SPI_PGD0'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0'; Mask: $20; Block: 0),
    (Name: 'RSVD6'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0'; Mask: $80; Block: 0),
    (Name: 'RSVD8'; Mask: $1; Block: 0),
    (Name: 'RSVD9'; Mask: $2; Block: 0),
    (Name: 'SBR16B7_PGD0'; Mask: $4; Block: 0),
    (Name: 'SBR16B21_PGD0'; Mask: $8; Block: 0),
    (Name: 'RSVD12'; Mask: $10; Block: 0),
    (Name: 'D2D_DISP_PGD1'; Mask: $20; Block: 0),
    (Name: 'LPSS_PGD0'; Mask: $40; Block: 0),
    (Name: 'LPC_PGD0'; Mask: $80; Block: 0),
    (Name: 'SMB_PGD0'; Mask: $1; Block: 0),
    (Name: 'ISH_PGD0'; Mask: $2; Block: 0),
    (Name: 'SBR16B1_PGD0'; Mask: $4; Block: 0),
    (Name: 'NPK_PGD0'; Mask: $8; Block: 0),
    (Name: 'D2D_NOC_PGD1'; Mask: $10; Block: 0),
    (Name: 'DBG_SBR16B_PGD0'; Mask: $20; Block: 0),
    (Name: 'FUSE_PGD0'; Mask: $40; Block: 0),
    (Name: 'RSVD23'; Mask: $80; Block: 0),
    (Name: 'P2SB0_PGD0'; Mask: $1; Block: 0),
    (Name: 'OTG_PGD0'; Mask: $2; Block: 0),
    (Name: 'EXI_PGD0'; Mask: $4; Block: 0),
    (Name: 'CSE_PGD0'; Mask: $8; Block: 0),
    (Name: 'CSME_KVM_PGD0'; Mask: $10; Block: 0),
    (Name: 'CSME_PMT_PGD0'; Mask: $20; Block: 0),
    (Name: 'CSME_CLINK_PGD0'; Mask: $40; Block: 0),
    (Name: 'CSME_PTIO_PGD0'; Mask: $80; Block: 0),
    (Name: 'CSME_USBR_PGD0'; Mask: $1; Block: 0),
    (Name: 'SBR16B22_PGD0'; Mask: $2; Block: 0),
    (Name: 'CSME_SMT1_PGD0'; Mask: $4; Block: 0),
    (Name: 'P2SB1_PGD0'; Mask: $8; Block: 0),
    (Name: 'CSME_SMS2_PGD0'; Mask: $10; Block: 0),
    (Name: 'CSME_SMS_PGD0'; Mask: $20; Block: 0),
    (Name: 'CSME_RTC_PGD0'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_PGD0'; Mask: $1; Block: 0),
    (Name: 'RSVD41'; Mask: $2; Block: 0),
    (Name: 'RSVD42'; Mask: $4; Block: 0),
    (Name: 'RSVD43'; Mask: $8; Block: 0),
    (Name: 'SBR16B2_PGD0'; Mask: $10; Block: 0),
    (Name: 'OSSE_SMT1_PGD0'; Mask: $20; Block: 0),
    (Name: 'D2D_DISP_PGD0'; Mask: $40; Block: 0),
    (Name: 'RSVD47_PGD0'; Mask: $80; Block: 0),
    (Name: 'RSVD48'; Mask: $1; Block: 0),
    (Name: 'DBG_PSF_PGD0'; Mask: $2; Block: 0),
    (Name: 'RSVD50'; Mask: $4; Block: 0),
    (Name: 'CNVI_PGD0'; Mask: $8; Block: 0),
    (Name: 'UFSX2_PGD0'; Mask: $10; Block: 0),
    (Name: 'ENDBG_PGD0'; Mask: $20; Block: 0),
    (Name: 'DBC_PGD0'; Mask: $40; Block: 0),
    (Name: 'SBR16B4_PGD0'; Mask: $80; Block: 0),
    (Name: 'RSVD56'; Mask: $1; Block: 0),
    (Name: 'NPK_PGD1'; Mask: $2; Block: 0),
    (Name: 'RSVD58'; Mask: $4; Block: 0),
    (Name: 'SBR16B20_PGD0'; Mask: $8; Block: 0),
    (Name: 'RSVD60'; Mask: $10; Block: 0),
    (Name: 'SBR8B20_PGD0'; Mask: $20; Block: 0),
    (Name: 'RSVD62'; Mask: $40; Block: 0),
    (Name: 'FIA_U_PGD0'; Mask: $80; Block: 0),
    (Name: 'PSF8_PGD0'; Mask: $1; Block: 0),
    (Name: 'RSVD65'; Mask: $2; Block: 0),
    (Name: 'RSVD66'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0'; Mask: $10; Block: 0),
    (Name: 'D2D_NOC_PGD2'; Mask: $20; Block: 0),
    (Name: 'SBR8B2_PGD0'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0'; Mask: $1; Block: 0),
    (Name: 'PMC_PGD1'; Mask: $2; Block: 0),
    (Name: 'SBR16B3_PGD0'; Mask: $4; Block: 0),
    (Name: 'TCSS_PGD0'; Mask: $8; Block: 0),
    (Name: 'DISP_PGA_PGD0'; Mask: $10; Block: 0),
    (Name: 'RSVD77'; Mask: $20; Block: 0),
    (Name: 'RSVD78'; Mask: $40; Block: 0),
    (Name: 'RSVD79'; Mask: $80; Block: 0),
    (Name: 'SBRG_PGD0'; Mask: $1; Block: 0),
    (Name: 'RSVD81'; Mask: $2; Block: 0),
    (Name: 'SBR16B0_PGD0'; Mask: $4; Block: 0),
    (Name: 'SBR8B0_PGD0'; Mask: $8; Block: 0),
    (Name: 'PSF7_PGD0'; Mask: $10; Block: 0),
    (Name: 'RSVD85'; Mask: $20; Block: 0),
    (Name: 'RSVD86'; Mask: $40; Block: 0),
    (Name: 'RSVD87'; Mask: $80; Block: 0),
    (Name: 'SBR16B6_PGD0'; Mask: $1; Block: 0),
    (Name: 'PSD0_PGD0'; Mask: $2; Block: 0),
    (Name: 'STRC_PGD0'; Mask: $4; Block: 0),
    (Name: 'RSVD91'; Mask: $8; Block: 0),
    (Name: 'DBG_SBR_PGD0'; Mask: $10; Block: 0),
    (Name: 'RSVD93'; Mask: $20; Block: 0),
    (Name: 'OSSE_PGD0'; Mask: $40; Block: 0),
    (Name: 'DISP_PGA1_PGD0'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtNvlPcdsPfearMap: array[0..1] of PPmcBitMap = (
    @NvlPcdsPfearMap[0],
    nil);

  NvlPcdsLtrShowMap: array[0..30] of TPmcBitMap = (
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
    (Name: 'RSVD'; Mask: $1BAC; Block: 0),
    (Name: 'IOE_PMC'; Mask: $1C0C; Block: 0),
    (Name: 'DMI3'; Mask: $1BE4; Block: 0),
    (Name: 'OSSE'; Mask: $1B88; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $1C2C; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1C28; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsClocksourceStatusMap: array[0..21] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 1),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 1),
    (Name: 'AON5_OFF_STS'; Mask: $8; Block: 1),
    (Name: 'AON1_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'XTAL_LVM_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'D2D_OFF_STS'; Mask: $100; Block: 1),
    (Name: 'AON3_SPL_OFF_STS'; Mask: $200; Block: 1),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 1),
    (Name: 'BCLK_EXT_INJ_OFF_STS'; Mask: $40000; Block: 1),
    (Name: 'DDI2_PLL_OFF_STS'; Mask: $80000; Block: 1),
    (Name: 'SE_TCSS_PLL_OFF_STS'; Mask: $100000; Block: 1),
    (Name: 'DDI_PLL_OFF_STS'; Mask: $200000; Block: 1),
    (Name: 'FILTER_PLL_OFF_STS'; Mask: $400000; Block: 1),
    (Name: 'PHY_OC_EXT_INJ_OFF_STS'; Mask: $800000; Block: 1),
    (Name: 'ACE_PLL_OFF_STS'; Mask: $1000000; Block: 0),
    (Name: 'FABRIC_PLL_OFF_STS'; Mask: $2000000; Block: 1),
    (Name: 'SOC_PLL_OFF_STS'; Mask: $4000000; Block: 1),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 1),
    (Name: 'GENLOCK_FILTER_PLL_OFF_STS'; Mask: $40000000; Block: 1),
    (Name: 'RTC_PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsPowerGatingStatus0Map: array[0..32] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FUSE_OSSE_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'RSVD_6'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'RSVD_8'; Mask: $100; Block: 0),
    (Name: 'RSVD_9'; Mask: $200; Block: 0),
    (Name: 'SBR16B7_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SBR16B21_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'RSVD_12'; Mask: $1000; Block: 0),
    (Name: 'D2D_DISP_PGD1_PG_STS'; Mask: $2000; Block: 1),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'LPC_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'SBR16B1_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'D2D_NOC_PGD1_PG_STS'; Mask: $100000; Block: 1),
    (Name: 'DBG_SBR16B_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'RSVD_23'; Mask: $800000; Block: 0),
    (Name: 'P2SB0_PGD0_PG_STS'; Mask: $1000000; Block: 1),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 1),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsPowerGatingStatus1Map: array[0..32] of TPmcBitMap = (
    (Name: 'USBR0_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'SBR16B22_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SMT1_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'P2SB1_PGD0_PG_STS'; Mask: $8; Block: 1),
    (Name: 'SMS2_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SMS1_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'CSMERTC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'RSVD_9'; Mask: $200; Block: 0),
    (Name: 'RSVD_10'; Mask: $400; Block: 0),
    (Name: 'RSVD_11'; Mask: $800; Block: 0),
    (Name: 'SBR16B2_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'OSSE_SMT1_PGD0_PG_STS'; Mask: $2000; Block: 1),
    (Name: 'D2D_DISP_PGD0_PG_STS'; Mask: $4000; Block: 1),
    (Name: 'RSVD_15'; Mask: $8000; Block: 0),
    (Name: 'RSVD_16'; Mask: $10000; Block: 0),
    (Name: 'DBG_PSF_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'RSVD_18'; Mask: $40000; Block: 0),
    (Name: 'CNVI_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'UFSX2_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'ENDBG_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'DBC_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR16B4_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'RSVD_24'; Mask: $1000000; Block: 0),
    (Name: 'NPK_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'RSVD_26'; Mask: $4000000; Block: 0),
    (Name: 'SBR16B20_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'RSVD_28'; Mask: $10000000; Block: 0),
    (Name: 'SBR8B20_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'RSVD_30'; Mask: $40000000; Block: 0),
    (Name: 'FIA_U_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsPowerGatingStatus2Map: array[0..32] of TPmcBitMap = (
    (Name: 'PSF8_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'RSVD_1'; Mask: $2; Block: 0),
    (Name: 'RSVD_2'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'D2D_NOC_PGD2_PG_STS'; Mask: $20; Block: 1),
    (Name: 'SBR8B2_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR16B3_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'TCSS_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'DISP_PGA_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'RSVD_13'; Mask: $2000; Block: 0),
    (Name: 'RSVD_14'; Mask: $4000; Block: 0),
    (Name: 'RSVD_15'; Mask: $8000; Block: 0),
    (Name: 'SBRG_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'RSVD_17'; Mask: $20000; Block: 0),
    (Name: 'SBR16B0_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'SBR8B0_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'PSF7_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'RSVD_21'; Mask: $200000; Block: 0),
    (Name: 'RSVD_22'; Mask: $400000; Block: 0),
    (Name: 'RSVD_23'; Mask: $800000; Block: 0),
    (Name: 'SBR16B6_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'PSF0_PGD0_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'STRC_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'RSVD_27'; Mask: $8000000; Block: 0),
    (Name: 'DBG_SBR_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'RSVD_29'; Mask: $20000000; Block: 0),
    (Name: 'OSSE_PGD0_PG_STS'; Mask: $40000000; Block: 1),
    (Name: 'DISP_PGA1_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsD3Status0Map: array[0..7] of TPmcBitMap = (
    (Name: 'LPSS_D3_STS'; Mask: $8; Block: 1),
    (Name: 'XDCI_D3_STS'; Mask: $10; Block: 1),
    (Name: 'XHCI_D3_STS'; Mask: $20; Block: 1),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'ESPISPI_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'PSTH_D3_STS'; Mask: $200000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsD3Status1Map: array[0..5] of TPmcBitMap = (
    (Name: 'OSSE_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'GBE_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'ITSS_D3_STS'; Mask: $800000; Block: 0),
    (Name: 'CNVI_D3_STS'; Mask: $8000000; Block: 0),
    (Name: 'UFSX2_D3_STS'; Mask: $10000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsD3Status2Map: array[0..14] of TPmcBitMap = (
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
    (Name: 'CSE_D3_STS'; Mask: $10; Block: 0),
    (Name: 'KVMCC_D3_STS'; Mask: $20; Block: 0),
    (Name: 'USBR0_D3_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_D3_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_D3_STS'; Mask: $100; Block: 0),
    (Name: 'SMT2_D3_STS'; Mask: $200; Block: 0),
    (Name: 'SMT3_D3_STS'; Mask: $400; Block: 0),
    (Name: 'OSSE_SMT1_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'CLINK_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'PTIO_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'PMT_D3_STS'; Mask: $20000; Block: 0),
    (Name: 'SMS1_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_D3_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsD3Status3Map: array[0..4] of TPmcBitMap = (
    (Name: 'OSSE_SMT2_D3_STS'; Mask: $1; Block: 0),
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 1),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 1),
    (Name: 'OSSE_SMT3_D3_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsVnnReqStatus0Map: array[0..2] of TPmcBitMap = (
    (Name: 'LPSS_VNN_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'ESPISPI_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsVnnReqStatus1Map: array[0..8] of TPmcBitMap = (
    (Name: 'NPK_VNN_REQ_STS'; Mask: $10; Block: 1),
    (Name: 'DFXAGG_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'EXI_VNN_REQ_STS'; Mask: $200; Block: 1),
    (Name: 'OSSE_VNN_REQ_STS'; Mask: $4000; Block: 1),
    (Name: 'P2D_VNN_REQ_STS'; Mask: $40000; Block: 1),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'SMB_VNN_REQ_STS'; Mask: $2000000; Block: 1),
    (Name: 'LPC_VNN_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsVnnReqStatus2Map: array[0..12] of TPmcBitMap = (
    (Name: 'CSMERTC_VNN_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'CSE_VNN_REQ_STS'; Mask: $10; Block: 1),
    (Name: 'ISH_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'OSSE_SMT1_VNN_REQ_STS'; Mask: $1000; Block: 1),
    (Name: 'CLINK_VNN_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'SMS1_VNN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'GPIOCOM4_VNN_REQ_STS'; Mask: $100000; Block: 0),
    (Name: 'GPIOCOM3_VNN_REQ_STS'; Mask: $200000; Block: 1),
    (Name: 'GPIOCOM1_VNN_REQ_STS'; Mask: $800000; Block: 1),
    (Name: 'GPIOCOM0_VNN_REQ_STS'; Mask: $1000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsVnnReqStatus3Map: array[0..3] of TPmcBitMap = (
    (Name: 'DISP_SHIM_VNN_REQ_STS'; Mask: $10; Block: 1),
    (Name: 'DTS0_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'GPIOCOM5_VNN_REQ_STS'; Mask: $800; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsVnnMiscStatusMap: array[0..27] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'TS_OFF_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'PNDE_MET_REQ_STS'; Mask: $4; Block: 1),
    (Name: 'PG5_PMA0_REQ_STS'; Mask: $8; Block: 1),
    (Name: 'FW_THROTTLE_ALLOWED_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'VNN_SOC_REQ_STS'; Mask: $40; Block: 1),
    (Name: 'ISH_VNNAON_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_CFI_QACTIVE_REQ_STS'; Mask: $100; Block: 1),
    (Name: 'D2D_NOC_GPSB_QACTIVE_REQ_STS'; Mask: $200; Block: 1),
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
    (Name: 'PG5_PMA1_REQ_STS'; Mask: $400000; Block: 1),
    (Name: 'DG5_PMA0_REQ_STS'; Mask: $800000; Block: 1),
    (Name: 'ARC_INTERRUPT_WAKE_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'D2D_DISP_DDI_QACTIVE_REQ_STS'; Mask: $4000000; Block: 1),
    (Name: 'PRE_WAKE0_REQ_STS'; Mask: $8000000; Block: 1),
    (Name: 'PRE_WAKE1_REQ_STS'; Mask: $10000000; Block: 1),
    (Name: 'PRE_WAKE2_REQ_STS'; Mask: $20000000; Block: 1),
    (Name: 'D2D_DISP_EDP_QACTIVE_REQ_STS'; Mask: $80000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsRscStatusMap: array[0..5] of TPmcBitMap = (
    (Name: 'CORE'; Mask: $0; Block: 1),
    (Name: 'Memory'; Mask: $0; Block: 1),
    (Name: 'PRIM_D2D'; Mask: $0; Block: 1),
    (Name: 'PSF0'; Mask: $0; Block: 1),
    (Name: 'SB'; Mask: $0; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPcdsSignalStatusMap: array[0..16] of TPmcBitMap = (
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

  NvlPcdsLpmMaps: array[0..14] of PPmcBitMap = (
    @NvlPcdsClocksourceStatusMap[0],
    @NvlPcdsPowerGatingStatus0Map[0],
    @NvlPcdsPowerGatingStatus1Map[0],
    @NvlPcdsPowerGatingStatus2Map[0],
    @NvlPcdsD3Status0Map[0],
    @NvlPcdsD3Status1Map[0],
    @NvlPcdsD3Status2Map[0],
    @NvlPcdsD3Status3Map[0],
    @NvlPcdsVnnReqStatus0Map[0],
    @NvlPcdsVnnReqStatus1Map[0],
    @NvlPcdsVnnReqStatus2Map[0],
    @NvlPcdsVnnReqStatus3Map[0],
    @NvlPcdsVnnMiscStatusMap[0],
    @NvlPcdsSignalStatusMap[0],
    nil);

  NvlPcdsBlkMaps: array[0..15] of PPmcBitMap = (
    @NvlPcdsPowerGatingStatus0Map[0],
    @NvlPcdsPowerGatingStatus1Map[0],
    @NvlPcdsPowerGatingStatus2Map[0],
    @NvlPcdsRscStatusMap[0],
    @NvlPcdsVnnReqStatus0Map[0],
    @NvlPcdsVnnReqStatus1Map[0],
    @NvlPcdsVnnReqStatus2Map[0],
    @NvlPcdsVnnReqStatus3Map[0],
    @NvlPcdsD3Status0Map[0],
    @NvlPcdsD3Status1Map[0],
    @NvlPcdsD3Status2Map[0],
    @NvlPcdsD3Status3Map[0],
    @NvlPcdsClocksourceStatusMap[0],
    @NvlPcdsVnnMiscStatusMap[0],
    @NvlPcdsSignalStatusMap[0],
    nil);

  NvlPchsPfearMap: array[0..96] of TPmcBitMap = (
    (Name: 'PMC_PGD0'; Mask: $1; Block: 0),
    (Name: 'FIA_D_PGD0'; Mask: $2; Block: 0),
    (Name: 'SPI_PGD0'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0'; Mask: $20; Block: 0),
    (Name: 'MPFPW2_PGD0'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0'; Mask: $80; Block: 0),
    (Name: 'RSVD8'; Mask: $1; Block: 0),
    (Name: 'PSF3_PGD0'; Mask: $2; Block: 0),
    (Name: 'SBR5_PGD0'; Mask: $4; Block: 0),
    (Name: 'SBR0_PGD0'; Mask: $8; Block: 0),
    (Name: 'RSVD12'; Mask: $10; Block: 0),
    (Name: 'D2D_DISP_PGD1'; Mask: $20; Block: 0),
    (Name: 'LPSS_PGD0'; Mask: $40; Block: 0),
    (Name: 'LPC_PGD0'; Mask: $80; Block: 0),
    (Name: 'SMB_PGD0'; Mask: $1; Block: 0),
    (Name: 'ISH_PGD0'; Mask: $2; Block: 0),
    (Name: 'P2SB_PGD0'; Mask: $4; Block: 0),
    (Name: 'NPK_PGD0'; Mask: $8; Block: 0),
    (Name: 'D2D_NOC_PGD1'; Mask: $10; Block: 0),
    (Name: 'EAH_PGD0'; Mask: $20; Block: 0),
    (Name: 'FUSE_PGD0'; Mask: $40; Block: 0),
    (Name: 'SBR8_PGD0'; Mask: $80; Block: 0),
    (Name: 'PSF7_PGD0'; Mask: $1; Block: 0),
    (Name: 'OTG_PGD0'; Mask: $2; Block: 0),
    (Name: 'EXI_PGD0'; Mask: $4; Block: 0),
    (Name: 'CSE_PGD0'; Mask: $8; Block: 0),
    (Name: 'CSME_KVM_PGD0'; Mask: $10; Block: 0),
    (Name: 'CSME_PMT_PGD0'; Mask: $20; Block: 0),
    (Name: 'CSME_CLINK_PGD0'; Mask: $40; Block: 0),
    (Name: 'CSME_PTIO_PGD0'; Mask: $80; Block: 0),
    (Name: 'CSME_USBR_PGD0'; Mask: $1; Block: 0),
    (Name: 'SBR1_PGD0'; Mask: $2; Block: 0),
    (Name: 'CSME_SMT1_PGD0'; Mask: $4; Block: 0),
    (Name: 'MPFPW1_PGD0'; Mask: $8; Block: 0),
    (Name: 'CSME_SMS2_PGD0'; Mask: $10; Block: 0),
    (Name: 'CSME_SMS_PGD0'; Mask: $20; Block: 0),
    (Name: 'CSME_RTC_PGD0'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_PGD0'; Mask: $1; Block: 0),
    (Name: 'ESE_PGD0'; Mask: $2; Block: 0),
    (Name: 'SBR2_PGD0'; Mask: $4; Block: 0),
    (Name: 'SBR3_PGD0'; Mask: $8; Block: 0),
    (Name: 'SBR4_PGD0'; Mask: $10; Block: 0),
    (Name: 'RSVD45'; Mask: $20; Block: 0),
    (Name: 'D2D_DISP_PGD0'; Mask: $40; Block: 0),
    (Name: 'PSF1_PGD0'; Mask: $80; Block: 0),
    (Name: 'U3FPW1_PGD0'; Mask: $1; Block: 0),
    (Name: 'DMI3FPW_PGD0'; Mask: $2; Block: 0),
    (Name: 'PSF4_PGD0'; Mask: $4; Block: 0),
    (Name: 'CNVI_PGD0'; Mask: $8; Block: 0),
    (Name: 'RSVD52'; Mask: $10; Block: 0),
    (Name: 'ENDBG_PGD0'; Mask: $20; Block: 0),
    (Name: 'DBC_PGD0'; Mask: $40; Block: 0),
    (Name: 'SMT4_PGD0'; Mask: $80; Block: 0),
    (Name: 'RSVD56'; Mask: $1; Block: 0),
    (Name: 'NPK_PGD1'; Mask: $2; Block: 0),
    (Name: 'RSVD58'; Mask: $4; Block: 0),
    (Name: 'DMI3_PGD0'; Mask: $8; Block: 0),
    (Name: 'RSVD60'; Mask: $10; Block: 0),
    (Name: 'FIACPCB_D_PGD0'; Mask: $20; Block: 0),
    (Name: 'RSVD62'; Mask: $40; Block: 0),
    (Name: 'FIA_U_PGD0'; Mask: $80; Block: 0),
    (Name: 'FIACPCB_PGS_PGD0'; Mask: $1; Block: 0),
    (Name: 'FIA_PGS_PGD0'; Mask: $2; Block: 0),
    (Name: 'RSVD66'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0'; Mask: $10; Block: 0),
    (Name: 'D2D_NOC_PGD2'; Mask: $20; Block: 0),
    (Name: 'PSF2_PGD0'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0'; Mask: $1; Block: 0),
    (Name: 'PMC_PGD1'; Mask: $2; Block: 0),
    (Name: 'SBR9_PGD0'; Mask: $4; Block: 0),
    (Name: 'U3FPW2_PGD0'; Mask: $8; Block: 0),
    (Name: 'RSVD76'; Mask: $10; Block: 0),
    (Name: 'DBG_PSF_PGD0'; Mask: $20; Block: 0),
    (Name: 'DBG_SBR_PGD0'; Mask: $40; Block: 0),
    (Name: 'SBR6_PGD0'; Mask: $80; Block: 0),
    (Name: 'SPC_PGD0'; Mask: $1; Block: 0),
    (Name: 'ACE_PGD0'; Mask: $2; Block: 0),
    (Name: 'ACE_PGD1'; Mask: $4; Block: 0),
    (Name: 'ACE_PGD2'; Mask: $8; Block: 0),
    (Name: 'ACE_PGD3'; Mask: $10; Block: 0),
    (Name: 'ACE_PGD4'; Mask: $20; Block: 0),
    (Name: 'ACE_PGD5'; Mask: $40; Block: 0),
    (Name: 'ACE_PGD6'; Mask: $80; Block: 0),
    (Name: 'ACE_PGD7'; Mask: $1; Block: 0),
    (Name: 'ACE_PGD8'; Mask: $2; Block: 0),
    (Name: 'ACE_PGD9'; Mask: $4; Block: 0),
    (Name: 'ACE_PGD10'; Mask: $8; Block: 0),
    (Name: 'U3FPW3_PGD0'; Mask: $10; Block: 0),
    (Name: 'SBR7_PGD0'; Mask: $20; Block: 0),
    (Name: 'OSSE_PGD0'; Mask: $40; Block: 0),
    (Name: 'ST_PGD0'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtNvlPchsPfearMap: array[0..1] of PPmcBitMap = (
    @NvlPchsPfearMap[0],
    nil);

  NvlPchsClocksourceStatusMap: array[0..24] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 1),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 0),
    (Name: 'AON2_SPL_OFF_STS'; Mask: $8; Block: 0),
    (Name: 'AONL_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'XTAL_LVM_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'AON5_OFF_STS'; Mask: $40; Block: 0),
    (Name: 'USB3_PLL_OFF_STS'; Mask: $100; Block: 1),
    (Name: 'MAIN_CRO_OFF_STS'; Mask: $800; Block: 0),
    (Name: 'MAIN_DIVIDER_OFF_STS'; Mask: $1000; Block: 1),
    (Name: 'REF_PLL_NON_OC_OFF_STS'; Mask: $2000; Block: 1),
    (Name: 'DMI_PLL_OFF_STS'; Mask: $4000; Block: 1),
    (Name: 'PHY_EXT_INJ_OFF_STS'; Mask: $8000; Block: 1),
    (Name: 'AON6_MCRO_OFF_STS'; Mask: $10000; Block: 0),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 0),
    (Name: 'USB2_PLL_OFF_STS'; Mask: $40000; Block: 1),
    (Name: 'GBE_PLL_OFF_STS'; Mask: $200000; Block: 1),
    (Name: 'SATA_PLL_OFF_STS'; Mask: $400000; Block: 1),
    (Name: 'PCIE0_PLL_OFF_STS'; Mask: $800000; Block: 1),
    (Name: 'PCIE1_PLL_OFF_STS'; Mask: $1000000; Block: 1),
    (Name: 'FABRIC_PLL_OFF_STS'; Mask: $2000000; Block: 1),
    (Name: 'PCIE2_PLL_OFF_STS'; Mask: $4000000; Block: 1),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 1),
    (Name: 'REF38P4_PLL_OFF_STS'; Mask: $80000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsPowerGatingStatus0Map: array[0..32] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FIA_D_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 1),
    (Name: 'MPFPW2_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 1),
    (Name: 'RSVD_8'; Mask: $100; Block: 0),
    (Name: 'PSF3_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR5_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SBR0_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'RSVD_12'; Mask: $1000; Block: 0),
    (Name: 'D2D_DISP_PGD1_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 1),
    (Name: 'LPC_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'P2S_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'D2D_NOC_PGD1_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'EAH_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR8_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'PSF7_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 1),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 1),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 1),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 1),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 1),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $80000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsPowerGatingStatus1Map: array[0..32] of TPmcBitMap = (
    (Name: 'USBR0_PGD0_PG_STS'; Mask: $1; Block: 1),
    (Name: 'SBR1_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SMT1_PGD0_PG_STS'; Mask: $4; Block: 1),
    (Name: 'MPFPW1_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SMS2_PGD0_PG_STS'; Mask: $10; Block: 1),
    (Name: 'SMS1_PGD0_PG_STS'; Mask: $20; Block: 1),
    (Name: 'CSMERTC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'CSMEPSF_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'D2D_NOC_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'ESE_PGD0_PG_STS'; Mask: $200; Block: 1),
    (Name: 'SBR2_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SBR3_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'SBR4_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'RSVD_13'; Mask: $2000; Block: 0),
    (Name: 'D2D_DISP_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'PSF1_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'U3FPW1_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'DMI3FPW_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'PSF4_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'CNVI_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'RSVD_20'; Mask: $100000; Block: 0),
    (Name: 'ENDBG_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'DBC_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SMT4_PGD0_PG_STS'; Mask: $800000; Block: 1),
    (Name: 'RSVD_24'; Mask: $1000000; Block: 0),
    (Name: 'NPK_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'RSVD_26'; Mask: $4000000; Block: 0),
    (Name: 'DMI3_PGD0_PG_STS'; Mask: $8000000; Block: 1),
    (Name: 'RSVD_28'; Mask: $10000000; Block: 0),
    (Name: 'FIACPCB_D_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'RSVD_30'; Mask: $40000000; Block: 0),
    (Name: 'FIA_U_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsPowerGatingStatus2Map: array[0..32] of TPmcBitMap = (
    (Name: 'FIACPCB_PGS_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FIA_PGS_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'RSVD_2'; Mask: $4; Block: 0),
    (Name: 'FIACPCB_U_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'D2D_NOC_PGD2_PG_STS'; Mask: $20; Block: 0),
    (Name: 'PSF2_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 1),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 1),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR9_PGA0_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'U3FPW2_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'RSVD_12'; Mask: $1000; Block: 0),
    (Name: 'DBG_PSF_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'DBG_SBR_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'SBR6_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SPC_PGD0_PG_STS'; Mask: $10000; Block: 1),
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
    (Name: 'U3FPW3_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'SBR7_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'OSSE_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'SATA_PGD0_PG_STS'; Mask: $80000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsD3Status0Map: array[0..8] of TPmcBitMap = (
    (Name: 'LPSS_D3_STS'; Mask: $8; Block: 1),
    (Name: 'XDCI_D3_STS'; Mask: $10; Block: 1),
    (Name: 'XHCI_D3_STS'; Mask: $20; Block: 0),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'SPC_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'ESPISPI_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SATA_D3_STS'; Mask: $100000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsD3Status1Map: array[0..5] of TPmcBitMap = (
    (Name: 'OSSE_D3_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'ITSS_D3_STS'; Mask: $800000; Block: 0),
    (Name: 'P2S_D3_STS'; Mask: $1000000; Block: 0),
    (Name: 'CNVI_D3_STS'; Mask: $8000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsD3Status2Map: array[0..16] of TPmcBitMap = (
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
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

  NvlPchsD3Status3Map: array[0..3] of TPmcBitMap = (
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'ACE_D3_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsVnnReqStatus1Map: array[0..7] of TPmcBitMap = (
    (Name: 'NPK_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'OSSE_VNN_REQ_STS'; Mask: $40; Block: 0),
    (Name: 'DFXAGG_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'EXI_VNN_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'SMB_VNN_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'LPC_VNN_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsVnnReqStatus2Map: array[0..13] of TPmcBitMap = (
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

  NvlPchsVnnMiscStatusMap: array[0..25] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'TS_OFF_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'PNDE_MET_REQ_STS'; Mask: $4; Block: 1),
    (Name: 'PG5_PMA0_GVNN_REQ_STS'; Mask: $8; Block: 1),
    (Name: 'FW_THROTTLE_ALLOWED_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'DMI_IN_L1_REQ_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_VNNAON_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'PLT_GREATER_REQ_STS'; Mask: $800; Block: 1),
    (Name: 'ALL_SBR_IDLE_REQ_STS'; Mask: $1000; Block: 0),
    (Name: 'PMC_IDLE_FB_OCP_REQ_STS'; Mask: $2000; Block: 0),
    (Name: 'PM_SYNC_STATES_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'EA_REQ_STS'; Mask: $8000; Block: 0),
    (Name: 'DMI_CLKREQ_B_REQ_STS'; Mask: $10000; Block: 0),
    (Name: 'BRK_EV_EN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'AUTO_DEMO_EN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'ITSS_CLK_SRC_REQ_STS'; Mask: $80000; Block: 1),
    (Name: 'ARC_IDLE_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'PG5_PMA1_GVNN_REQ_STS'; Mask: $400000; Block: 1),
    (Name: 'FIA_DEEP_PM_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'XDCI_ATTACHED_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: 'ARC_INTERRUPT_WAKE_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'PRE_WAKE0_REQ_STS'; Mask: $8000000; Block: 1),
    (Name: 'PRE_WAKE1_REQ_STS'; Mask: $10000000; Block: 1),
    (Name: 'PRE_WAKE2_EN_REQ_STS'; Mask: $20000000; Block: 0),
    (Name: 'PG5_PMA2_GVNN_REQ_STS'; Mask: $40000000; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsRscStatusMap: array[0..7] of TPmcBitMap = (
    (Name: 'Memory'; Mask: $0; Block: 1),
    (Name: 'Memory_NS'; Mask: $0; Block: 1),
    (Name: 'PSF1'; Mask: $0; Block: 1),
    (Name: 'PSF2'; Mask: $0; Block: 1),
    (Name: 'PSF3'; Mask: $0; Block: 1),
    (Name: 'REF_PLL'; Mask: $0; Block: 1),
    (Name: 'SB'; Mask: $0; Block: 1),
    (Name: nil; Mask: 0; Block: 0));

  NvlPchsLpmMaps: array[0..14] of PPmcBitMap = (
    @NvlPchsClocksourceStatusMap[0],
    @NvlPchsPowerGatingStatus0Map[0],
    @NvlPchsPowerGatingStatus1Map[0],
    @NvlPchsPowerGatingStatus2Map[0],
    @NvlPchsD3Status0Map[0],
    @NvlPchsD3Status1Map[0],
    @NvlPchsD3Status2Map[0],
    @NvlPchsD3Status3Map[0],
    @NvlPcdsVnnReqStatus0Map[0],
    @NvlPchsVnnReqStatus1Map[0],
    @NvlPchsVnnReqStatus2Map[0],
    @NvlPcdhVnnReqStatus3Map[0],
    @NvlPchsVnnMiscStatusMap[0],
    @PtlPcdpSignalStatusMap[0],
    nil);

  NvlPchsBlkMaps: array[0..7] of PPmcBitMap = (
    @NvlPchsPowerGatingStatus0Map[0],
    @NvlPchsPowerGatingStatus1Map[0],
    @NvlPchsPowerGatingStatus2Map[0],
    @NvlPchsRscStatusMap[0],
    @NvlPchsD3Status0Map[0],
    @NvlPchsClocksourceStatusMap[0],
    @NvlPchsVnnMiscStatusMap[0],
    nil);

  NvlPcdhRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtNvlPcdhPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @PtlPcdpLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @NvlPcdhLpmMaps[0];
    S0ixBlockerMaps: @NvlPcdhBlkMaps[0];
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $363C;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 13;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 27;
    PmVric1Offset: 0;
    S0ixBlockerOffset: $2004;
    S0ixBlockerCount: 107;
    BlockerRequirementOffset: 53;
    LpmMapCount: 15;
    LpmModeCount: 0;
    LpmResidencyCounterStepX2: 61;
    LpmStatusLatchEnableOffset: $16F8;
    LpmEnableOffset: $17A0;
    LpmPriorityOffset: $17A4;
    LpmResidencyOffset: $17A8;
    LpmStatusOffset: $1700;
    LpmLiveStatusOffset: $1760;
    Etr3Offset: $1048;
    LpmRegisterIndex: nil;
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: $1093101);

  NvlPcdsRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtNvlPcdsPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @NvlPcdsLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @NvlPcdsLpmMaps[0];
    S0ixBlockerMaps: @NvlPcdsBlkMaps[0];
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $3118;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 12;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 27;
    PmVric1Offset: 0;
    S0ixBlockerOffset: $2004;
    S0ixBlockerCount: 70;
    BlockerRequirementOffset: 18;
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
    LpmRequirementGuid: $1091103);

  NvlPchsRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtNvlPchsPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @PtlPcdpLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @NvlPchsLpmMaps[0];
    S0ixBlockerMaps: @NvlPchsBlkMaps[0];
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $30D8;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 12;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 27;
    PmVric1Offset: 0;
    S0ixBlockerOffset: $2004;
    S0ixBlockerCount: 54;
    BlockerRequirementOffset: 46;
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
    LpmRequirementGuid: $1092101);

  NvlPmcInfoList: array[0..3] of TPmcInfo = (
    (DeviceId: $D37E; Map: @NvlPcdhRegMap),
    (DeviceId: $D47E; Map: @NvlPcdsRegMap),
    (DeviceId: $6E27; Map: @NvlPchsRegMap),
    (DeviceId: 0; Map: nil));

  NvlLtrBlockCounterArr: array[0..5] of PChar = (
    'PKGC_PREVENT_LTR_IADOMAIN',
    'PKGC_PREVENT_LTR_GDIE',
    'PKGC_PREVENT_LTR_PCH',
    'PKGC_PREVENT_LTR_DISPLAY',
    'PKGC_PREVENT_LTR_IPU',
    nil);

  NvlPkgcBlockerResidency: array[0..28] of PChar = (
    'PKGC_BLOCK_RESIDENCY_INVALID',
    'PKGC_BLOCK_RESIDENCY_MISC',
    'PKGC_BLOCK_RESIDENCY_CDIE_MISC',
    'PKGC_BLOCK_RESIDENCY_MEDIA_MISC',
    'PKGC_BLOCK_RESIDENCY_GT_MISC',
    'PKGC_BLOCK_RESIDENCY_HUBATOM_MISC',
    'PKGC_BLOCK_RESIDENCY_IPU_BUSY',
    'PKGC_BLOCK_RESIDENCY_IPU_LTR',
    'PKGC_BLOCK_RESIDENCY_IPU_TIMER',
    'PKGC_BLOCK_RESIDENCY_DISP_BUSY',
    'PKGC_BLOCK_RESIDENCY_DISP_LTR',
    'PKGC_BLOCK_RESIDENCY_DISP_TIMER',
    'PKGC_BLOCK_RESIDENCY_VPU_BUSY',
    'PKGC_BLOCK_RESIDENCY_VPU_TIMER',
    'PKGC_BLOCK_RESIDENCY_PMC_BUSY',
    'PKGC_BLOCK_RESIDENCY_PMC_LTR',
    'PKGC_BLOCK_RESIDENCY_PMC_TIMER',
    'PKGC_BLOCK_RESIDENCY_HUBATOM_ARAT',
    'PKGC_BLOCK_RESIDENCY_CDIE0_ARAT',
    'PKGC_BLOCK_RESIDENCY_CDIE1_ARAT',
    'PKGC_BLOCK_RESIDENCY_GT_ARAT',
    'PKGC_BLOCK_RESIDENCY_MEDIA_ARAT',
    'PKGC_BLOCK_RESIDENCY_DEMOTION',
    'PKGC_BLOCK_RESIDENCY_THERMALS',
    'PKGC_BLOCK_RESIDENCY_SNCU',
    'PKGC_BLOCK_RESIDENCY_SVTU',
    'PKGC_BLOCK_RESIDENCY_IAA',
    'PKGC_BLOCK_RESIDENCY_IOC',
    nil);

  NvlPmcList: array[0..1] of Byte = (0, 2);

  NvlPmtDmuGuids: array[0..1] of LongWord = ($1A000101, $0);



  NvlSPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: @NvlPmtDmuGuids[0];
    PackageCStateGuid: $13000101;
    PackageCLtrBlockerOffset: $40;
    PackageCBlockerOffset: $4;
    PmcCount: 2;
    PmcList: @NvlPmcList[0];
    RegisterMapList: @NvlPmcInfoList[0];
    Map: @NvlPcdsRegMap;
    PackageCLtrBlockerCounters: @NvlLtrBlockCounterArr[0];
    PackageCBlockerCounters: @NvlPkgcBlockerResidency[0];
    SuspendCannonLake: True;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsBlockerTable;
    SsramHidden: False;
    DieC6Offset: $19;
    D3DeviceCount: 1;
    D3Devices: ($D71D, $0000, $0000, $0000));

  NvlHPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: @NvlPmtDmuGuids[0];
    PackageCStateGuid: $13000101;
    PackageCLtrBlockerOffset: $40;
    PackageCBlockerOffset: $4;
    PmcCount: 2;
    PmcList: @NvlPmcList[0];
    RegisterMapList: @NvlPmcInfoList[0];
    Map: @NvlPcdhRegMap;
    PackageCLtrBlockerCounters: @NvlLtrBlockCounterArr[0];
    PackageCBlockerCounters: @NvlPkgcBlockerResidency[0];
    SuspendCannonLake: True;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsBlockerTable;
    SsramHidden: False;
    DieC6Offset: $19;
    D3DeviceCount: 1;
    D3Devices: ($D71D, $0000, $0000, $0000));

implementation

end.
