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
  drivers/platform/x86/intel/pmc/tgl.c, written by
  scripts/intel-pmc-maps.py from that file and core.h: the IP block
  names and bits, LTR registers, low power mode maps and register
  offsets are the reference's. Do not edit; run the script again.
}
unit Drivers.IntelPmcTgl;

{$mode objfpc}

interface

uses
  Drivers.IntelPmcTypes,
  Drivers.IntelPmcCnp;

const
  TglPfearMap: array[0..7] of TPmcBitMap = (
    (Name: 'PSF9'; Mask: $1; Block: 0),
    (Name: 'RES_66'; Mask: $2; Block: 0),
    (Name: 'RES_67'; Mask: $4; Block: 0),
    (Name: 'RES_68'; Mask: $8; Block: 0),
    (Name: 'RES_69'; Mask: $10; Block: 0),
    (Name: 'RES_70'; Mask: $20; Block: 0),
    (Name: 'TBTLSX'; Mask: $40; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  ExtTglPfearMap: array[0..2] of PPmcBitMap = (
    @CnpPfearMap[0],
    @TglPfearMap[0],
    nil);

  TglClocksourceStatusMap: array[0..12] of TPmcBitMap = (
    (Name: 'USB2PLL_OFF_STS'; Mask: $40000; Block: 0),
    (Name: 'PCIe/USB3.1_Gen2PLL_OFF_STS'; Mask: $80000; Block: 0),
    (Name: 'PCIe_Gen3PLL_OFF_STS'; Mask: $100000; Block: 0),
    (Name: 'OPIOPLL_OFF_STS'; Mask: $200000; Block: 0),
    (Name: 'OCPLL_OFF_STS'; Mask: $400000; Block: 0),
    (Name: 'MainPLL_OFF_STS'; Mask: $800000; Block: 0),
    (Name: 'MIPIPLL_OFF_STS'; Mask: $1000000; Block: 0),
    (Name: 'Fast_XTAL_Osc_OFF_STS'; Mask: $2000000; Block: 0),
    (Name: 'AC_Ring_Osc_OFF_STS'; Mask: $4000000; Block: 0),
    (Name: 'MC_Ring_Osc_OFF_STS'; Mask: $8000000; Block: 0),
    (Name: 'SATAPLL_OFF_STS'; Mask: $20000000; Block: 0),
    (Name: 'XTAL_USB2PLL_OFF_STS'; Mask: $80000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  TglPowerGatingStatusMap: array[0..24] of TPmcBitMap = (
    (Name: 'CSME_PG_STS'; Mask: $1; Block: 0),
    (Name: 'SATA_PG_STS'; Mask: $2; Block: 0),
    (Name: 'xHCI_PG_STS'; Mask: $4; Block: 0),
    (Name: 'UFSX2_PG_STS'; Mask: $8; Block: 0),
    (Name: 'OTG_PG_STS'; Mask: $20; Block: 0),
    (Name: 'SPA_PG_STS'; Mask: $40; Block: 0),
    (Name: 'SPB_PG_STS'; Mask: $80; Block: 0),
    (Name: 'SPC_PG_STS'; Mask: $100; Block: 0),
    (Name: 'SPD_PG_STS'; Mask: $200; Block: 0),
    (Name: 'SPE_PG_STS'; Mask: $400; Block: 0),
    (Name: 'SPF_PG_STS'; Mask: $800; Block: 0),
    (Name: 'LSX_PG_STS'; Mask: $2000; Block: 0),
    (Name: 'P2SB_PG_STS'; Mask: $4000; Block: 0),
    (Name: 'PSF_PG_STS'; Mask: $8000; Block: 0),
    (Name: 'SBR_PG_STS'; Mask: $10000; Block: 0),
    (Name: 'OPIDMI_PG_STS'; Mask: $20000; Block: 0),
    (Name: 'THC0_PG_STS'; Mask: $40000; Block: 0),
    (Name: 'THC1_PG_STS'; Mask: $80000; Block: 0),
    (Name: 'GBETSN_PG_STS'; Mask: $100000; Block: 0),
    (Name: 'GBE_PG_STS'; Mask: $200000; Block: 0),
    (Name: 'LPSS_PG_STS'; Mask: $400000; Block: 0),
    (Name: 'MMP_UFSX2_PG_STS'; Mask: $800000; Block: 0),
    (Name: 'MMP_UFSX2B_PG_STS'; Mask: $1000000; Block: 0),
    (Name: 'FIA_PG_STS'; Mask: $2000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  TglD3StatusMap: array[0..11] of TPmcBitMap = (
    (Name: 'ADSP_D3_STS'; Mask: $1; Block: 0),
    (Name: 'SATA_D3_STS'; Mask: $2; Block: 0),
    (Name: 'xHCI0_D3_STS'; Mask: $4; Block: 0),
    (Name: 'xDCI1_D3_STS'; Mask: $20; Block: 0),
    (Name: 'SDX_D3_STS'; Mask: $40; Block: 0),
    (Name: 'EMMC_D3_STS'; Mask: $80; Block: 0),
    (Name: 'IS_D3_STS'; Mask: $100; Block: 0),
    (Name: 'THC0_D3_STS'; Mask: $200; Block: 0),
    (Name: 'THC1_D3_STS'; Mask: $400; Block: 0),
    (Name: 'GBE_D3_STS'; Mask: $800; Block: 0),
    (Name: 'GBE_TSN_D3_STS'; Mask: $1000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  TglVnnReqStatusMap: array[0..21] of TPmcBitMap = (
    (Name: 'GPIO_COM0_VNN_REQ_STS'; Mask: $2; Block: 0),
    (Name: 'GPIO_COM1_VNN_REQ_STS'; Mask: $4; Block: 0),
    (Name: 'GPIO_COM2_VNN_REQ_STS'; Mask: $8; Block: 0),
    (Name: 'GPIO_COM3_VNN_REQ_STS'; Mask: $10; Block: 0),
    (Name: 'GPIO_COM4_VNN_REQ_STS'; Mask: $20; Block: 0),
    (Name: 'GPIO_COM5_VNN_REQ_STS'; Mask: $40; Block: 0),
    (Name: 'Audio_VNN_REQ_STS'; Mask: $80; Block: 0),
    (Name: 'ISH_VNN_REQ_STS'; Mask: $100; Block: 0),
    (Name: 'CNVI_VNN_REQ_STS'; Mask: $200; Block: 0),
    (Name: 'eSPI_VNN_REQ_STS'; Mask: $400; Block: 0),
    (Name: 'Display_VNN_REQ_STS'; Mask: $800; Block: 0),
    (Name: 'DTS_VNN_REQ_STS'; Mask: $1000; Block: 0),
    (Name: 'SMBUS_VNN_REQ_STS'; Mask: $4000; Block: 0),
    (Name: 'CSME_VNN_REQ_STS'; Mask: $8000; Block: 0),
    (Name: 'SMLINK0_VNN_REQ_STS'; Mask: $10000; Block: 0),
    (Name: 'SMLINK1_VNN_REQ_STS'; Mask: $20000; Block: 0),
    (Name: 'CLINK_VNN_REQ_STS'; Mask: $100000; Block: 0),
    (Name: 'DCI_VNN_REQ_STS'; Mask: $200000; Block: 0),
    (Name: 'ITH_VNN_REQ_STS'; Mask: $400000; Block: 0),
    (Name: 'CSME_VNN_REQ_STS'; Mask: $1000000; Block: 0),
    (Name: 'GBE_VNN_REQ_STS'; Mask: $2000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  TglVnnMiscStatusMap: array[0..12] of TPmcBitMap = (
    (Name: 'CPU_C10_REQ_STS_0'; Mask: $1; Block: 0),
    (Name: 'PCIe_LPM_En_REQ_STS_3'; Mask: $8; Block: 0),
    (Name: 'ITH_REQ_STS_5'; Mask: $20; Block: 0),
    (Name: 'CNVI_REQ_STS_6'; Mask: $40; Block: 0),
    (Name: 'ISH_REQ_STS_7'; Mask: $80; Block: 0),
    (Name: 'USB2_SUS_PG_Sys_REQ_STS_10'; Mask: $400; Block: 0),
    (Name: 'PCIe_Clk_REQ_STS_12'; Mask: $1000; Block: 0),
    (Name: 'MPHY_Core_DL_REQ_STS_16'; Mask: $10000; Block: 0),
    (Name: 'Break-even_En_REQ_STS_17'; Mask: $20000; Block: 0),
    (Name: 'Auto-demo_En_REQ_STS_18'; Mask: $40000; Block: 0),
    (Name: 'MPHY_SUS_REQ_STS_22'; Mask: $400000; Block: 0),
    (Name: 'xDCI_attached_REQ_STS_24'; Mask: $1000000; Block: 0),
    (Name: nil; Mask: 0; Block: 0));

  TglSignalStatusMap: array[0..32] of TPmcBitMap = (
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
    (Name: 'Intel_Se_IO_Wake0_En_STS'; Mask: $10000; Block: 0),
    (Name: 'Intel_Se_IO_Wake0_Pol_STS'; Mask: $20000; Block: 0),
    (Name: 'Intel_Se_IO_Wake1_En_STS'; Mask: $40000; Block: 0),
    (Name: 'Intel_Se_IO_Wake1_Pol_STS'; Mask: $80000; Block: 0),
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

  TglLpmMaps: array[0..6] of PPmcBitMap = (
    @TglClocksourceStatusMap[0],
    @TglPowerGatingStatusMap[0],
    @TglD3StatusMap[0],
    @TglVnnReqStatusMap[0],
    @TglVnnMiscStatusMap[0],
    @TglSignalStatusMap[0],
    nil);

  TglRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtTglPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @CnpLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @TglLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2000;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 9;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 23;
    PmVric1Offset: 0;
    S0ixBlockerOffset: 0;
    S0ixBlockerCount: 0;
    BlockerRequirementOffset: 0;
    LpmMapCount: 6;
    LpmModeCount: 0;
    LpmResidencyCounterStepX2: 61;
    LpmStatusLatchEnableOffset: $1C34;
    LpmEnableOffset: $1C78;
    LpmPriorityOffset: $1C7C;
    LpmResidencyOffset: $1C80;
    LpmStatusOffset: $1C3C;
    LpmLiveStatusOffset: $1C5C;
    Etr3Offset: $1048;
    LpmRegisterIndex: nil;
    PsonResidencyOffset: 0;
    PsonResidencyCounterStep: 0;
    LpmRequirementGuid: 0);

  TglHRegMap: TPmcRegisterMap = (
    PfearStatus: @ExtTglPfearMap[0];
    MphyStatus: nil;
    PllStatus: nil;
    SlpS0DebugMaps: nil;
    LtrShowStatus: @CnpLtrShowMap[0];
    MsrStatus: @Drivers.IntelPmcTypes.MsrMap[0];
    LpmStatus: @TglLpmMaps[0];
    S0ixBlockerMaps: nil;
    SlpS0Offset: $193C;
    SlpS0ResidencyCounterStep: 122;
    LtrIgnoreOffset: $1B0C;
    RegisterMapLength: $2000;
    Ppfear0Offset: $1D90;
    PpfearBuckets: 9;
    PmConfigurationOffset: $1818;
    PmReadDisableBit: 22;
    SlpS0DebugOffset: 0;
    LtrIgnoreMaximum: 23;
    PmVric1Offset: 0;
    S0ixBlockerOffset: 0;
    S0ixBlockerCount: 0;
    BlockerRequirementOffset: 0;
    LpmMapCount: 6;
    LpmModeCount: 0;
    LpmResidencyCounterStepX2: 61;
    LpmStatusLatchEnableOffset: $1C34;
    LpmEnableOffset: $1C78;
    LpmPriorityOffset: $1C7C;
    LpmResidencyOffset: $1C80;
    LpmStatusOffset: $1C3C;
    LpmLiveStatusOffset: $1C5C;
    Etr3Offset: $1048;
    LpmRegisterIndex: nil;
    PsonResidencyOffset: $18F8;
    PsonResidencyCounterStep: 122;
    LpmRequirementGuid: 0);



  TglLPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: nil;
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 0;
    PmcList: nil;
    RegisterMapList: nil;
    Map: @TglRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: True;
    Setup: PmcInitializeTigerLake;
    Requirements: PmcRequirementsNone;
    SsramHidden: False;
    DieC6Offset: 0;
    D3DeviceCount: 0;
    D3Devices: ($0000, $0000, $0000, $0000));

  TglPmcDev: TPmcDeviceInfo = (
    DieManagementGuids: nil;
    PackageCStateGuid: 0;
    PackageCLtrBlockerOffset: 0;
    PackageCBlockerOffset: 0;
    PmcCount: 0;
    PmcList: nil;
    RegisterMapList: nil;
    Map: @TglHRegMap;
    PackageCLtrBlockerCounters: nil;
    PackageCBlockerCounters: nil;
    SuspendCannonLake: True;
    Setup: PmcInitializeTigerLake;
    Requirements: PmcRequirementsNone;
    SsramHidden: False;
    DieC6Offset: 0;
    D3DeviceCount: 0;
    D3Devices: ($0000, $0000, $0000, $0000));

implementation

end.
