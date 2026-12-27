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
  drivers/platform/x86/intel/pmc/mtl.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcMtl;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes;

const
  MtlLpmRegIndex: array[0..13] of Byte = (0, 4, 5, 6, 8, 9, 10, 11, 12, 13, 14, 15, 16, 20);

  MtlSocmPfearMap: array[0..64] of TPmcBitMap = (
    (Name: 'PMC'; Mask: $1; Block: 0),
    (Name: 'OPI'; Mask: $2; Block: 0),
    (Name: 'SPI'; Mask: $4; Block: 0),
    (Name: 'XHCI'; Mask: $8; Block: 0),
    (Name: 'SPA'; Mask: $10; Block: 0),
    (Name: 'SPB'; Mask: $20; Block: 0),
    (Name: 'SPC'; Mask: $40; Block: 0),
    (Name: 'GBE'; Mask: $80; Block: 0),
    (Name: 'SATA'; Mask: $1; Block: 0),
    (Name: 'DSP0'; Mask: $2; Block: 0),
    (Name: 'DSP1'; Mask: $4; Block: 0),
    (Name: 'DSP2'; Mask: $8; Block: 0),
    (Name: 'DSP3'; Mask: $10; Block: 0),
    (Name: 'SPD'; Mask: $20; Block: 0),
    (Name: 'LPSS'; Mask: $40; Block: 0),
    (Name: 'LPC'; Mask: $80; Block: 0),
    (Name: 'SMB'; Mask: $1; Block: 0),
    (Name: 'ISH'; Mask: $2; Block: 0),
    (Name: 'P2SB'; Mask: $4; Block: 0),
    (Name: 'NPK_VNN'; Mask: $8; Block: 0),
    (Name: 'SDX'; Mask: $10; Block: 0),
    (Name: 'SPE'; Mask: $20; Block: 0),
    (Name: 'FUSE'; Mask: $40; Block: 0),
    (Name: 'SBR8'; Mask: $80; Block: 0),
    (Name: 'RSVD24'; Mask: $1; Block: 0),
    (Name: 'OTG'; Mask: $2; Block: 0),
    (Name: 'EXI'; Mask: $4; Block: 0),
    (Name: 'CSE'; Mask: $8; Block: 0),
    (Name: 'CSME_KVM'; Mask: $10; Block: 0),
    (Name: 'CSME_PMT'; Mask: $20; Block: 0),
    (Name: 'CSME_CLINK'; Mask: $40; Block: 0),
    (Name: 'CSME_PTIO'; Mask: $80; Block: 0),
    (Name: 'CSME_USBR'; Mask: $1; Block: 0),
    (Name: 'CSME_SUSRAM'; Mask: $2; Block: 0),
    (Name: 'CSME_SMT1'; Mask: $4; Block: 0),
    (Name: 'RSVD35'; Mask: $8; Block: 0),
    (Name: 'CSME_SMS2'; Mask: $10; Block: 0),
    (Name: 'CSME_SMS'; Mask: $20; Block: 0),
    (Name: 'CSME_RTC'; Mask: $40; Block: 0),
    (Name: 'CSME_PSF'; Mask: $80; Block: 0),
    (Name: 'SBR0'; Mask: $1; Block: 0),
    (Name: 'SBR1'; Mask: $2; Block: 0),
    (Name: 'SBR2'; Mask: $4; Block: 0),
    (Name: 'SBR3'; Mask: $8; Block: 0),
    (Name: 'SBR4'; Mask: $10; Block: 0),
    (Name: 'SBR5'; Mask: $20; Block: 0),
    (Name: 'RSVD46'; Mask: $40; Block: 0),
    (Name: 'PSF1'; Mask: $80; Block: 0),
    (Name: 'PSF2'; Mask: $1; Block: 0),
    (Name: 'PSF3'; Mask: $2; Block: 0),
    (Name: 'PSF4'; Mask: $4; Block: 0),
    (Name: 'CNVI'; Mask: $8; Block: 0),
    (Name: 'UFSX2'; Mask: $10; Block: 0),
    (Name: 'EMMC'; Mask: $20; Block: 0),
    (Name: 'SPF'; Mask: $40; Block: 0),
    (Name: 'SBR6'; Mask: $80; Block: 0),
    (Name: 'SBR7'; Mask: $1; Block: 0),
    (Name: 'NPK_AON'; Mask: $2; Block: 0),
    (Name: 'HDA4'; Mask: $4; Block: 0),
    (Name: 'HDA5'; Mask: $8; Block: 0),
    (Name: 'HDA6'; Mask: $10; Block: 0),
    (Name: 'PSF6'; Mask: $20; Block: 0),
    (Name: 'RSVD62'; Mask: $40; Block: 0),
    (Name: 'RSVD63'; Mask: $80; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtMtlSocmPfearMap: array[0..1] of PPmcBitMap = (
    @MtlSocmPfearMap[0],
    nil);

  MtlSocmLtrShowMap: array[0..28] of TPmcBitMap = (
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
    (Name: 'CURRENT_PLATFORM'; Mask: $1B50; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1B54; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmClocksourceStatusMap: array[0..22] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 0),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 0),
    (Name: 'AON5_OFF_STS'; Mask: $8; Block: 0),
    (Name: 'AON1_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'XTAL_LVM_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'MPFPW1_0_PLL_OFF_STS'; Mask: $40; Block: 0),
    (Name: 'MPFPW1_1_PLL_OFF_STS'; Mask: $80; Block: 0),
    (Name: 'USB3_PLL_OFF_STS'; Mask: $100; Block: 0),
    (Name: 'AON3_SPL_OFF_STS'; Mask: $200; Block: 0),
    (Name: 'MPFPW2_0_PLL_OFF_STS'; Mask: $1000; Block: 0),
    (Name: 'MPFPW3_0_PLL_OFF_STS'; Mask: $2000; Block: 0),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 0),
    (Name: 'USB2_PLL_OFF_STS'; Mask: $40000; Block: 0),
    (Name: 'FILTER_PLL_OFF_STS'; Mask: $400000; Block: 0),
    (Name: 'ACE_PLL_OFF_STS'; Mask: $1000000; Block: 0),
    (Name: 'FABRIC_PLL_OFF_STS'; Mask: $2000000; Block: 0),
    (Name: 'SOC_PLL_OFF_STS'; Mask: $4000000; Block: 0),
    (Name: 'PCIFAB_PLL_OFF_STS'; Mask: $8000000; Block: 0),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 0),
    (Name: 'IMG_PLL_OFF_STS'; Mask: $20000000; Block: 0),
    (Name: 'RTC_PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmPowerGatingStatus0Map: array[0..32] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'DMI_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'ESPISPI_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'XHCI_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'SPC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'GBE_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SATA_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'PSF13_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SOC_D2D_PGD3_PG_STS'; Mask: $400; Block: 0),
    (Name: 'MPFPW3_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'ESE_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SPD_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'LPSS_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'LPC_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SMB_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ISH_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'P2S_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'NPK_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'DBG_SBR_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'SBRG_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR8_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'SOC_D2D_PGD2_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'XDCI_PGD0_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'EXI_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'CSE_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'KVMCC_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PMT_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'CLINK_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'PTIO_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmPowerGatingStatus1Map: array[0..32] of TPmcBitMap = (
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
    (Name: 'U3FPW1_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SBR5_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'MPFPW1_PGD0_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'UFSPW1_PGD0_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'FIA_X_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'SOC_D2D_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'MPFPW2_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'CNVI_PGD0_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'UFSX2_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'ENDBG_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'DBG_PSF_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'SBR6_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'SBR7_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'NPK_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'FIACPCB_X_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'DBC_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'FUSEGPSB_PGD0_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PSF6_PGD0_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'PSF7_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'GBETSN1_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmPowerGatingStatus2Map: array[0..23] of TPmcBitMap = (
    (Name: 'PSF8_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'FIA_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SOC_D2D_PGD1_PG_STS'; Mask: $4; Block: 0),
    (Name: 'FIA_U_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'GBETSN_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'TBTLSX_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'THC0_PGD0_PG_STS'; Mask: $80; Block: 0),
    (Name: 'THC1_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: 'GNA_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'ACE_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'ACE_PGD1_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'ACE_PGD2_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'ACE_PGD3_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'ACE_PGD4_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'ACE_PGD5_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'ACE_PGD6_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'ACE_PGD7_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'ACE_PGD8_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'FIA_PGS_PGD0_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'FIACPCB_PGS_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSEPMSB_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmD3Status0Map: array[0..11] of TPmcBitMap = (
    (Name: 'LPSS_D3_STS'; Mask: $8; Block: 0),
    (Name: 'XDCI_D3_STS'; Mask: $10; Block: 0),
    (Name: 'XHCI_D3_STS'; Mask: $20; Block: 0),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'SPC_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'SPD_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'ESPISPI_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SATA_D3_STS'; Mask: $100000; Block: 0),
    (Name: 'PSTH_D3_STS'; Mask: $200000; Block: 0),
    (Name: 'DMI_D3_STS'; Mask: $400000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmD3Status1Map: array[0..6] of TPmcBitMap = (
    (Name: 'GBETSN1_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'GBE_D3_STS'; Mask: $80000; Block: 0),
    (Name: 'ITSS_D3_STS'; Mask: $800000; Block: 0),
    (Name: 'P2S_D3_STS'; Mask: $1000000; Block: 0),
    (Name: 'CNVI_D3_STS'; Mask: $8000000; Block: 0),
    (Name: 'UFSX2_D3_STS'; Mask: $10000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmD3Status2Map: array[0..15] of TPmcBitMap = (
    (Name: 'GNA_D3_STS'; Mask: $1; Block: 0),
    (Name: 'CSMERTC_D3_STS'; Mask: $2; Block: 0),
    (Name: 'SUSRAM_D3_STS'; Mask: $4; Block: 0),
    (Name: 'CSE_D3_STS'; Mask: $10; Block: 0),
    (Name: 'KVMCC_D3_STS'; Mask: $20; Block: 0),
    (Name: 'USBR0_D3_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_D3_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_D3_STS'; Mask: $100; Block: 0),
    (Name: 'SMT2_D3_STS'; Mask: $200; Block: 0),
    (Name: 'SMT3_D3_STS'; Mask: $400; Block: 0),
    (Name: 'CLINK_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'PTIO_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'PMT_D3_STS'; Mask: $20000; Block: 0),
    (Name: 'SMS1_D3_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_D3_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmD3Status3Map: array[0..5] of TPmcBitMap = (
    (Name: 'ESE_D3_STS'; Mask: $4; Block: 0),
    (Name: 'GBETSN_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'THC0_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'THC1_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'ACE_D3_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmVnnReqStatus0Map: array[0..3] of TPmcBitMap = (
    (Name: 'LPSS_VNN_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'FIA_VNN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'ESPISPI_VNN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmVnnReqStatus1Map: array[0..7] of TPmcBitMap = (
    (Name: 'NPK_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'DFXAGG_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'EXI_VNN_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'P2D_VNN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'SMB_VNN_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'LPC_VNN_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmVnnReqStatus2Map: array[0..12] of TPmcBitMap = (
    (Name: 'CSMERTC_VNN_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'CSE_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'ISH_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'SMT1_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'CLINK_VNN_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'SMS1_VNN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'SMS2_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'GPIOCOM4_VNN_REQ_STS'; Mask: $100000; Block: 0),
    (Name: 'GPIOCOM3_VNN_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'GPIOCOM2_VNN_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'GPIOCOM1_VNN_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'GPIOCOM0_VNN_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmVnnReqStatus3Map: array[0..3] of TPmcBitMap = (
    (Name: 'ESE_VNN_REQ_STS'; Mask: $4; Block: 0),
    (Name: 'DTS0_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'GPIOCOM5_VNN_REQ_STS'; Mask: $800; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmVnnMiscStatusMap: array[0..32] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'TS_OFF_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'PNDE_MET_REQ_STS'; Mask: $4; Block: 0),
    (Name: 'PCIE_DEEP_PM_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'PMC_CLK_THROTTLE_EN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'NPK_VNNAON_REQ_STS'; Mask: $20; Block: 0),
    (Name: 'VNN_SOC_REQ_STS'; Mask: $40; Block: 0),
    (Name: 'ISH_VNNAON_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'IOE_COND_MET_S02I2_0_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'IOE_COND_MET_S02I2_1_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'IOE_COND_MET_S02I2_2_REQ_STS'; Mask: $400; Block: 0),
    (Name: 'PLT_GREATER_REQ_STS'; Mask: $800; Block: 0),
    (Name: 'PCIE_CLKREQ_REQ_STS'; Mask: $1000; Block: 0),
    (Name: 'PMC_IDLE_FB_OCP_REQ_STS'; Mask: $2000; Block: 0),
    (Name: 'PM_SYNC_STATES_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'EA_REQ_STS'; Mask: $8000; Block: 0),
    (Name: 'MPHY_CORE_OFF_REQ_STS'; Mask: $10000; Block: 0),
    (Name: 'BRK_EV_EN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'AUTO_DEMO_EN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'ITSS_CLK_SRC_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'LPC_CLK_SRC_REQ_STS'; Mask: $100000; Block: 0),
    (Name: 'ARC_IDLE_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'MPHY_SUS_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'FIA_DEEP_PM_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'UXD_CONNECTED_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: 'ARC_INTERRUPT_WAKE_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'USB2_VNNAON_ACT_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: 'PRE_WAKE0_REQ_STS'; Mask: $8000000; Block: 0),
    (Name: 'PRE_WAKE1_REQ_STS'; Mask: $10000000; Block: 0),
    (Name: 'PRE_WAKE2_EN_REQ_STS'; Mask: $20000000; Block: 0),
    (Name: 'WOV_REQ_STS'; Mask: $40000000; Block: 0),
    (Name: 'CNVI_V1P05_REQ_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmSignalStatusMap: array[0..32] of TPmcBitMap = (
    (Name: 'LSX_Wake0_En_STS'; Mask: $1; Block: 0),
    (Name: 'LSX_Wake0_Pol_STS'; Mask: $2; Block: 0),
    (Name: 'LSX_Wake1_En_STS'; Mask: $4; Block: 0),
    (Name: 'LSX_Wake1_Pol_STS'; Mask: $8; Block: 0),
    (Name: 'LSX_Wake2_En_STS'; Mask: $10; Block: 0),
    (Name: 'LSX_Wake2_Pol_STS'; Mask: $20; Block: 0),
    (Name: 'LSX_Wake3_En_STS'; Mask: $40; Block: 0),
    (Name: 'LSX_Wake3_Pol_STS'; Mask: $80; Block: 0),
    (Name: 'LSX_Wake4_En_STS'; Mask: $100; Block: 0),
    (Name: 'LSX_Wake4_Pol_STS'; Mask: $200; Block: 0),
    (Name: 'LSX_Wake5_En_STS'; Mask: $400; Block: 0),
    (Name: 'LSX_Wake5_Pol_STS'; Mask: $800; Block: 0),
    (Name: 'LSX_Wake6_En_STS'; Mask: $1000; Block: 0),
    (Name: 'LSX_Wake6_Pol_STS'; Mask: $2000; Block: 0),
    (Name: 'LSX_Wake7_En_STS'; Mask: $4000; Block: 0),
    (Name: 'LSX_Wake7_Pol_STS'; Mask: $8000; Block: 0),
    (Name: 'LPSS_Wake0_En_STS'; Mask: $10000; Block: 0),
    (Name: 'LPSS_Wake0_Pol_STS'; Mask: $20000; Block: 0),
    (Name: 'LPSS_Wake1_En_STS'; Mask: $40000; Block: 0),
    (Name: 'LPSS_Wake1_Pol_STS'; Mask: $80000; Block: 0),
    (Name: 'Int_Timer_SS_Wake0_En_STS'; Mask: $100000; Block: 0),
    (Name: 'Int_Timer_SS_Wake0_Pol_STS'; Mask: $200000; Block: 0),
    (Name: 'Int_Timer_SS_Wake1_En_STS'; Mask: $400000; Block: 0),
    (Name: 'Int_Timer_SS_Wake1_Pol_STS'; Mask: $800000; Block: 0),
    (Name: 'Int_Timer_SS_Wake2_En_STS'; Mask: $1000000; Block: 0),
    (Name: 'Int_Timer_SS_Wake2_Pol_STS'; Mask: $2000000; Block: 0),
    (Name: 'Int_Timer_SS_Wake3_En_STS'; Mask: $4000000; Block: 0),
    (Name: 'Int_Timer_SS_Wake3_Pol_STS'; Mask: $8000000; Block: 0),
    (Name: 'Int_Timer_SS_Wake4_En_STS'; Mask: $10000000; Block: 0),
    (Name: 'Int_Timer_SS_Wake4_Pol_STS'; Mask: $20000000; Block: 0),
    (Name: 'Int_Timer_SS_Wake5_En_STS'; Mask: $40000000; Block: 0),
    (Name: 'Int_Timer_SS_Wake5_Pol_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlSocmLpmMaps: array[0..14] of PPmcBitMap = (
    @MtlSocmClocksourceStatusMap[0],
    @MtlSocmPowerGatingStatus0Map[0],
    @MtlSocmPowerGatingStatus1Map[0],
    @MtlSocmPowerGatingStatus2Map[0],
    @MtlSocmD3Status0Map[0],
    @MtlSocmD3Status1Map[0],
    @MtlSocmD3Status2Map[0],
    @MtlSocmD3Status3Map[0],
    @MtlSocmVnnReqStatus0Map[0],
    @MtlSocmVnnReqStatus1Map[0],
    @MtlSocmVnnReqStatus2Map[0],
    @MtlSocmVnnReqStatus3Map[0],
    @MtlSocmVnnMiscStatusMap[0],
    @MtlSocmSignalStatusMap[0],
    nil);

  MtlSocmRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtMtlSocmPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @MtlSocmLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @MtlSocmLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2708;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 8;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 25;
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
    LpmRegisterIndex: @MtlLpmRegIndex[0];
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: $2625030);

  MtlIoepPfearMap: array[0..74] of TPmcBitMap = (
    (Name: 'PMC_0'; Mask: $1; Block: 0),
    (Name: 'OPI'; Mask: $2; Block: 0),
    (Name: 'TCSS'; Mask: $4; Block: 0),
    (Name: 'RSVD3'; Mask: $8; Block: 0),
    (Name: 'SPA'; Mask: $10; Block: 0),
    (Name: 'SPB'; Mask: $20; Block: 0),
    (Name: 'SPC'; Mask: $40; Block: 0),
    (Name: 'IOE_D2D_3'; Mask: $80; Block: 0),
    (Name: 'RSVD8'; Mask: $1; Block: 0),
    (Name: 'RSVD9'; Mask: $2; Block: 0),
    (Name: 'SPE'; Mask: $4; Block: 0),
    (Name: 'RSVD11'; Mask: $8; Block: 0),
    (Name: 'RSVD12'; Mask: $10; Block: 0),
    (Name: 'SPD'; Mask: $20; Block: 0),
    (Name: 'ACE_7'; Mask: $40; Block: 0),
    (Name: 'RSVD15'; Mask: $80; Block: 0),
    (Name: 'ACE_0'; Mask: $1; Block: 0),
    (Name: 'FIACPCB_P'; Mask: $2; Block: 0),
    (Name: 'P2S'; Mask: $4; Block: 0),
    (Name: 'RSVD19'; Mask: $8; Block: 0),
    (Name: 'ACE_8'; Mask: $10; Block: 0),
    (Name: 'IOE_D2D_0'; Mask: $20; Block: 0),
    (Name: 'FUSE'; Mask: $40; Block: 0),
    (Name: 'RSVD23'; Mask: $80; Block: 0),
    (Name: 'FIACPCB_P5'; Mask: $1; Block: 0),
    (Name: 'ACE_3'; Mask: $2; Block: 0),
    (Name: 'RSF5'; Mask: $4; Block: 0),
    (Name: 'ACE_2'; Mask: $8; Block: 0),
    (Name: 'ACE_4'; Mask: $10; Block: 0),
    (Name: 'RSVD29'; Mask: $20; Block: 0),
    (Name: 'RSF10'; Mask: $40; Block: 0),
    (Name: 'MPFPW5'; Mask: $80; Block: 0),
    (Name: 'PSF9'; Mask: $1; Block: 0),
    (Name: 'MPFPW4'; Mask: $2; Block: 0),
    (Name: 'RSVD34'; Mask: $4; Block: 0),
    (Name: 'RSVD35'; Mask: $8; Block: 0),
    (Name: 'RSVD36'; Mask: $10; Block: 0),
    (Name: 'RSVD37'; Mask: $20; Block: 0),
    (Name: 'RSVD38'; Mask: $40; Block: 0),
    (Name: 'RSVD39'; Mask: $80; Block: 0),
    (Name: 'SBR0'; Mask: $1; Block: 0),
    (Name: 'SBR1'; Mask: $2; Block: 0),
    (Name: 'SBR2'; Mask: $4; Block: 0),
    (Name: 'SBR3'; Mask: $8; Block: 0),
    (Name: 'SBR4'; Mask: $10; Block: 0),
    (Name: 'SBR5'; Mask: $20; Block: 0),
    (Name: 'RSVD46'; Mask: $40; Block: 0),
    (Name: 'RSVD47'; Mask: $80; Block: 0),
    (Name: 'RSVD48'; Mask: $1; Block: 0),
    (Name: 'FIA_P5'; Mask: $2; Block: 0),
    (Name: 'RSVD50'; Mask: $4; Block: 0),
    (Name: 'RSVD51'; Mask: $8; Block: 0),
    (Name: 'RSVD52'; Mask: $10; Block: 0),
    (Name: 'RSVD53'; Mask: $20; Block: 0),
    (Name: 'RSVD54'; Mask: $40; Block: 0),
    (Name: 'ACE_1'; Mask: $80; Block: 0),
    (Name: 'RSVD56'; Mask: $1; Block: 0),
    (Name: 'ACE_5'; Mask: $2; Block: 0),
    (Name: 'RSVD58'; Mask: $4; Block: 0),
    (Name: 'G5FPW1'; Mask: $8; Block: 0),
    (Name: 'RSVD60'; Mask: $10; Block: 0),
    (Name: 'ACE_6'; Mask: $20; Block: 0),
    (Name: 'RSVD62'; Mask: $40; Block: 0),
    (Name: 'GBETSN1'; Mask: $80; Block: 0),
    (Name: 'RSVD64'; Mask: $1; Block: 0),
    (Name: 'FIA'; Mask: $2; Block: 0),
    (Name: 'RSVD66'; Mask: $4; Block: 0),
    (Name: 'FIA_P'; Mask: $8; Block: 0),
    (Name: 'TAM'; Mask: $10; Block: 0),
    (Name: 'GBETSN'; Mask: $20; Block: 0),
    (Name: 'IOE_D2D_2'; Mask: $40; Block: 0),
    (Name: 'IOE_D2D_1'; Mask: $80; Block: 0),
    (Name: 'SPF'; Mask: $1; Block: 0),
    (Name: 'PMC_1'; Mask: $2; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtMtlIoepPfearMap: array[0..1] of PPmcBitMap = (
    @MtlIoepPfearMap[0],
    nil);

  MtlIoepLtrShowMap: array[0..26] of TPmcBitMap = (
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
    (Name: 'Reserved'; Mask: $1BA4; Block: 0),
    (Name: 'UFSX2'; Mask: $1BF8; Block: 0),
    (Name: 'EMMC'; Mask: $1BF4; Block: 0),
    (Name: 'WIGIG'; Mask: $1BFC; Block: 0),
    (Name: 'THC0'; Mask: $1C04; Block: 0),
    (Name: 'THC1'; Mask: $1C08; Block: 0),
    (Name: 'SOUTHPORT_G'; Mask: $1B74; Block: 0),
    (Name: 'CURRENT_PLATFORM'; Mask: $1B50; Block: 0),
    (Name: 'AGGREGATED_SYSTEM'; Mask: $1B54; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepClocksourceStatusMap: array[0..19] of TPmcBitMap = (
    (Name: 'AON2_OFF_STS'; Mask: $1; Block: 0),
    (Name: 'AON3_OFF_STS'; Mask: $2; Block: 0),
    (Name: 'AON4_OFF_STS'; Mask: $4; Block: 0),
    (Name: 'AON5_OFF_STS'; Mask: $8; Block: 0),
    (Name: 'AON1_OFF_STS'; Mask: $10; Block: 0),
    (Name: 'TBT_PLL_OFF_STS'; Mask: $20; Block: 0),
    (Name: 'TMU_PLL_OFF_STS'; Mask: $40; Block: 0),
    (Name: 'BCLK_PLL_OFF_STS'; Mask: $80; Block: 0),
    (Name: 'D2D_PLL_OFF_STS'; Mask: $100; Block: 0),
    (Name: 'AON3_SPL_OFF_STS'; Mask: $200; Block: 0),
    (Name: 'MPFPW4_0_PLL_OFF_STS'; Mask: $1000; Block: 0),
    (Name: 'MPFPW5_0_PLL_OFF_STS'; Mask: $2000; Block: 0),
    (Name: 'G5FPW_0_PLL_OFF_STS'; Mask: $4000; Block: 0),
    (Name: 'G5FPW_1_PLL_OFF_STS'; Mask: $8000; Block: 0),
    (Name: 'XTAL_AGGR_OFF_STS'; Mask: $20000; Block: 0),
    (Name: 'FABRIC_PLL_OFF_STS'; Mask: $2000000; Block: 0),
    (Name: 'SOC_PLL_OFF_STS'; Mask: $4000000; Block: 0),
    (Name: 'REF_PLL_OFF_STS'; Mask: $10000000; Block: 0),
    (Name: 'RTC_PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepPowerGatingStatus0Map: array[0..23] of TPmcBitMap = (
    (Name: 'PMC_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'DMI_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'TCSS_PGD0_PG_STS'; Mask: $4; Block: 0),
    (Name: 'SPA_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'SPB_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'SPC_PGD0_PG_STS'; Mask: $40; Block: 0),
    (Name: 'IOE_D2D_PGD3_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SPE_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SPD_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'ACE_PGD7_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'ACE_PGD0_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'FIACPCB_P_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'P2S_PGD0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'ACE_PGD8_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'IOE_D2D_PGD0_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'FUSE_PGD0_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'FIACPCB_P5_PGD0_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'ACE_PGD3_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'PSF5_PGD0_PG_STS'; Mask: $4000000; Block: 0),
    (Name: 'ACE_PGD2_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'ACE_PGD4_PG_STS'; Mask: $10000000; Block: 0),
    (Name: 'PSF10_PGD0_PG_STS'; Mask: $40000000; Block: 0),
    (Name: 'MPFPW5_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepPowerGatingStatus1Map: array[0..14] of TPmcBitMap = (
    (Name: 'PSF9_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'MPFPW4_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SBR0_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'SBR1_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR2_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SBR3_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'SBR4_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'SBR5_PGD0_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'FIA_P5_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'ACE_PGD1_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'ACE_PGD5_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'G5FPW1_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'ACE_PGD6_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'GBETSN1_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepPowerGatingStatus2Map: array[0..8] of TPmcBitMap = (
    (Name: 'FIA_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'FIA_P_PGD0_PG_STS'; Mask: $8; Block: 0),
    (Name: 'TAM_PGD0_PG_STS'; Mask: $10; Block: 0),
    (Name: 'GBETSN_PGD0_PG_STS'; Mask: $20; Block: 0),
    (Name: 'IOE_D2D_PGD2_PG_STS'; Mask: $40; Block: 0),
    (Name: 'IOE_D2D_PGD1_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SPF_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'PMC_PGD1_PG_STS'; Mask: $200; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepD3Status0Map: array[0..7] of TPmcBitMap = (
    (Name: 'SPF_D3_STS'; Mask: $1; Block: 0),
    (Name: 'SPA_D3_STS'; Mask: $1000; Block: 0),
    (Name: 'SPB_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'SPC_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'SPD_D3_STS'; Mask: $8000; Block: 0),
    (Name: 'SPE_D3_STS'; Mask: $10000; Block: 0),
    (Name: 'DMI_D3_STS'; Mask: $400000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepD3Status1Map: array[0..2] of TPmcBitMap = (
    (Name: 'GBETSN1_D3_STS'; Mask: $4000; Block: 0),
    (Name: 'P2S_D3_STS'; Mask: $1000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepD3Status2Map: array[0..0] of TPmcBitMap = (
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepD3Status3Map: array[0..2] of TPmcBitMap = (
    (Name: 'GBETSN_D3_STS'; Mask: $2000; Block: 0),
    (Name: 'ACE_D3_STS'; Mask: $800000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepVnnReqStatus0Map: array[0..1] of TPmcBitMap = (
    (Name: 'FIA_VNN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepVnnReqStatus1Map: array[0..1] of TPmcBitMap = (
    (Name: 'DFXAGG_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepVnnReqStatus2Map: array[0..0] of TPmcBitMap = (
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepVnnReqStatus3Map: array[0..2] of TPmcBitMap = (
    (Name: 'DTS0_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'DISP_VNN_REQ_STS'; Mask: $80000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepVnnMiscStatusMap: array[0..31] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS'; Mask: $1; Block: 0),
    (Name: 'TS_OFF_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'PNDE_MET_REQ_STS'; Mask: $4; Block: 0),
    (Name: 'PCIE_DEEP_PM_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'PMC_CLK_THROTTLE_EN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'NPK_VNNAON_REQ_STS'; Mask: $20; Block: 0),
    (Name: 'VNN_SOC_REQ_STS'; Mask: $40; Block: 0),
    (Name: 'USB_DEVICE_ATTACHED_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'FIA_EXIT_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'USB2_SUS_PG_REQ_STS'; Mask: $400; Block: 0),
    (Name: 'PLT_GREATER_REQ_STS'; Mask: $800; Block: 0),
    (Name: 'PCIE_CLKREQ_REQ_STS'; Mask: $1000; Block: 0),
    (Name: 'PMC_IDLE_FB_OCP_REQ_STS'; Mask: $2000; Block: 0),
    (Name: 'PM_SYNC_STATES_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'EA_REQ_STS'; Mask: $8000; Block: 0),
    (Name: 'MPHY_CORE_OFF_REQ_STS'; Mask: $10000; Block: 0),
    (Name: 'BRK_EV_EN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'AUTO_DEMO_EN_REQ_STS'; Mask: $40000; Block: 0),
    (Name: 'ITSS_CLK_SRC_REQ_STS'; Mask: $80000; Block: 0),
    (Name: 'LPC_CLK_SRC_REQ_STS'; Mask: $100000; Block: 0),
    (Name: 'ARC_IDLE_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'MPHY_SUS_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'FIA_DEEP_PM_REQ_STS'; Mask: $800000; Block: 0),
    (Name: 'UXD_CONNECTED_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: 'ARC_INTERRUPT_WAKE_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: 'USB2_VNNAON_ACT_REQ_STS'; Mask: $4000000; Block: 0),
    (Name: 'PRE_WAKE0_REQ_STS'; Mask: $8000000; Block: 0),
    (Name: 'PRE_WAKE1_REQ_STS'; Mask: $10000000; Block: 0),
    (Name: 'PRE_WAKE2_EN_REQ_STS'; Mask: $20000000; Block: 0),
    (Name: 'WOV_REQ_STS'; Mask: $40000000; Block: 0),
    (Name: 'CNVI_V1P05_REQ_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoepLpmMaps: array[0..14] of PPmcBitMap = (
    @MtlIoepClocksourceStatusMap[0],
    @MtlIoepPowerGatingStatus0Map[0],
    @MtlIoepPowerGatingStatus1Map[0],
    @MtlIoepPowerGatingStatus2Map[0],
    @MtlIoepD3Status0Map[0],
    @MtlIoepD3Status1Map[0],
    @MtlIoepD3Status2Map[0],
    @MtlIoepD3Status3Map[0],
    @MtlIoepVnnReqStatus0Map[0],
    @MtlIoepVnnReqStatus1Map[0],
    @MtlIoepVnnReqStatus2Map[0],
    @MtlIoepVnnReqStatus3Map[0],
    @MtlIoepVnnMiscStatusMap[0],
    @MtlSocmSignalStatusMap[0],
    nil);

  MtlIoepRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtMtlIoepPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @MtlIoepLtrShowMap[0];
    MsrStatus: nil;
    LpmStatus: @MtlIoepLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: 0;
    SlpS0ResidencyCounterStep: 0;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $23A4;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 10;
    PmConfigurationOffset: 0;
    PmReadDisableBit: 0;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 23;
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
    Etr3Offset: 0;
    LpmRegisterIndex: @MtlLpmRegIndex[0];
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: $5077612);

  MtlIoemPfearMap: array[0..74] of TPmcBitMap = (
    (Name: 'PMC_0'; Mask: $1; Block: 0),
    (Name: 'OPI'; Mask: $2; Block: 0),
    (Name: 'TCSS'; Mask: $4; Block: 0),
    (Name: 'RSVD3'; Mask: $8; Block: 0),
    (Name: 'SPA'; Mask: $10; Block: 0),
    (Name: 'SPB'; Mask: $20; Block: 0),
    (Name: 'SPC'; Mask: $40; Block: 0),
    (Name: 'IOE_D2D_3'; Mask: $80; Block: 0),
    (Name: 'RSVD8'; Mask: $1; Block: 0),
    (Name: 'RSVD9'; Mask: $2; Block: 0),
    (Name: 'SPE'; Mask: $4; Block: 0),
    (Name: 'RSVD11'; Mask: $8; Block: 0),
    (Name: 'RSVD12'; Mask: $10; Block: 0),
    (Name: 'SPD'; Mask: $20; Block: 0),
    (Name: 'ACE_7'; Mask: $40; Block: 0),
    (Name: 'RSVD15'; Mask: $80; Block: 0),
    (Name: 'ACE_0'; Mask: $1; Block: 0),
    (Name: 'FIACPCB_P'; Mask: $2; Block: 0),
    (Name: 'P2S'; Mask: $4; Block: 0),
    (Name: 'RSVD19'; Mask: $8; Block: 0),
    (Name: 'ACE_8'; Mask: $10; Block: 0),
    (Name: 'IOE_D2D_0'; Mask: $20; Block: 0),
    (Name: 'FUSE'; Mask: $40; Block: 0),
    (Name: 'RSVD23'; Mask: $80; Block: 0),
    (Name: 'FIACPCB_P5'; Mask: $1; Block: 0),
    (Name: 'ACE_3'; Mask: $2; Block: 0),
    (Name: 'RSF5'; Mask: $4; Block: 0),
    (Name: 'ACE_2'; Mask: $8; Block: 0),
    (Name: 'ACE_4'; Mask: $10; Block: 0),
    (Name: 'RSVD29'; Mask: $20; Block: 0),
    (Name: 'RSF10'; Mask: $40; Block: 0),
    (Name: 'MPFPW5'; Mask: $80; Block: 0),
    (Name: 'PSF9'; Mask: $1; Block: 0),
    (Name: 'MPFPW4'; Mask: $2; Block: 0),
    (Name: 'RSVD34'; Mask: $4; Block: 0),
    (Name: 'RSVD35'; Mask: $8; Block: 0),
    (Name: 'RSVD36'; Mask: $10; Block: 0),
    (Name: 'RSVD37'; Mask: $20; Block: 0),
    (Name: 'RSVD38'; Mask: $40; Block: 0),
    (Name: 'RSVD39'; Mask: $80; Block: 0),
    (Name: 'SBR0'; Mask: $1; Block: 0),
    (Name: 'SBR1'; Mask: $2; Block: 0),
    (Name: 'SBR2'; Mask: $4; Block: 0),
    (Name: 'SBR3'; Mask: $8; Block: 0),
    (Name: 'SBR4'; Mask: $10; Block: 0),
    (Name: 'RSVD45'; Mask: $20; Block: 0),
    (Name: 'RSVD46'; Mask: $40; Block: 0),
    (Name: 'RSVD47'; Mask: $80; Block: 0),
    (Name: 'RSVD48'; Mask: $1; Block: 0),
    (Name: 'FIA_P5'; Mask: $2; Block: 0),
    (Name: 'RSVD50'; Mask: $4; Block: 0),
    (Name: 'RSVD51'; Mask: $8; Block: 0),
    (Name: 'RSVD52'; Mask: $10; Block: 0),
    (Name: 'RSVD53'; Mask: $20; Block: 0),
    (Name: 'RSVD54'; Mask: $40; Block: 0),
    (Name: 'ACE_1'; Mask: $80; Block: 0),
    (Name: 'RSVD56'; Mask: $1; Block: 0),
    (Name: 'ACE_5'; Mask: $2; Block: 0),
    (Name: 'RSVD58'; Mask: $4; Block: 0),
    (Name: 'G5FPW1'; Mask: $8; Block: 0),
    (Name: 'RSVD60'; Mask: $10; Block: 0),
    (Name: 'ACE_6'; Mask: $20; Block: 0),
    (Name: 'RSVD62'; Mask: $40; Block: 0),
    (Name: 'GBETSN1'; Mask: $80; Block: 0),
    (Name: 'RSVD64'; Mask: $1; Block: 0),
    (Name: 'FIA'; Mask: $2; Block: 0),
    (Name: 'RSVD66'; Mask: $4; Block: 0),
    (Name: 'FIA_P'; Mask: $8; Block: 0),
    (Name: 'TAM'; Mask: $10; Block: 0),
    (Name: 'GBETSN'; Mask: $20; Block: 0),
    (Name: 'IOE_D2D_2'; Mask: $40; Block: 0),
    (Name: 'IOE_D2D_1'; Mask: $80; Block: 0),
    (Name: 'SPF'; Mask: $1; Block: 0),
    (Name: 'PMC_1'; Mask: $2; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtMtlIoemPfearMap: array[0..1] of PPmcBitMap = (
    @MtlIoemPfearMap[0],
    nil);

  MtlIoemPowerGatingStatus1Map: array[0..13] of TPmcBitMap = (
    (Name: 'PSF9_PGD0_PG_STS'; Mask: $1; Block: 0),
    (Name: 'MPFPW4_PGD0_PG_STS'; Mask: $2; Block: 0),
    (Name: 'SBR0_PGD0_PG_STS'; Mask: $100; Block: 0),
    (Name: 'SBR1_PGD0_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SBR2_PGD0_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SBR3_PGD0_PG_STS'; Mask: $800; Block: 0),
    (Name: 'SBR4_PGD0_PG_STS'; Mask: $1000; Block: 0),
    (Name: 'FIA_P5_PGD0_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'ACE_PGD1_PGD0_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'ACE_PGD5_PGD1_PG_STS'; Mask: $2000000; Block: 0),
    (Name: 'G5FPW1_PGD0_PG_STS'; Mask: $8000000; Block: 0),
    (Name: 'ACE_PGD6_PG_STS'; Mask: $20000000; Block: 0),
    (Name: 'GBETSN1_PGD0_PG_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  MtlIoemLpmMaps: array[0..14] of PPmcBitMap = (
    @MtlIoepClocksourceStatusMap[0],
    @MtlIoepPowerGatingStatus0Map[0],
    @MtlIoemPowerGatingStatus1Map[0],
    @MtlIoepPowerGatingStatus2Map[0],
    @MtlIoepD3Status0Map[0],
    @MtlIoepD3Status1Map[0],
    @MtlIoepD3Status2Map[0],
    @MtlIoepD3Status3Map[0],
    @MtlIoepVnnReqStatus0Map[0],
    @MtlIoepVnnReqStatus1Map[0],
    @MtlIoepVnnReqStatus2Map[0],
    @MtlIoepVnnReqStatus3Map[0],
    @MtlIoepVnnMiscStatusMap[0],
    @MtlSocmSignalStatusMap[0],
    nil);

  MtlIoemRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtMtlIoemPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @MtlIoepLtrShowMap[0];
    MsrStatus: nil;
    LpmStatus: @MtlIoemLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: 0;
    SlpS0ResidencyCounterStep: 0;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $23A4;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 10;
    PmConfigurationOffset: 0;
    PmReadDisableBit: 0;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 23;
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
    Etr3Offset: 0;
    LpmRegisterIndex: @MtlLpmRegIndex[0];
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: $4357464);

  MtlPmcInfoList: array[0..3] of TPmcInfo = (
    (DeviceId: $7E7F; Map: @MtlSocmRegMap),
    (DeviceId: $7ECF; Map: @MtlIoepRegMap),
    (DeviceId: $7EBF; Map: @MtlIoemRegMap),
    (DeviceId: 0; Map: nil));

  MtlPmcList: array[0..1] of Byte = (0, 1);

  MtlPmtDmuGuids: array[0..1] of LongWord = ($1A067102, $0);


  MtlPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: @MtlPmtDmuGuids[0];
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 2;
    PmcList: @MtlPmcList[0];
    RegisterMapList: @MtlPmcInfoList[0];
    Map: @MtlSocmRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: True;
    Setup: PmcInitializeGeneric;
    Requirements: PmcRequirementsLpmTable;
    SsramHidden: True;
    DieC6Offset: $F;
    D3DeviceCount: 3;
    D3Devices: ($7E4C, $7D19, $7D1D, $0000));

implementation

end.
