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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Realtek's PCI Express card readers (rtsx_pci, U5): the RTS5264's own registers and values,
  every #define of Linux 7.3.7's drivers/misc/cardreader/rts5264.h
  that is a constant, generated from the source (its values exactly as
  there). The names are Linux's in CamelCase (RTSX_HCBAR is RtsxHcbar;
  a name Linux begins with an underscore, such as the second PHY's
  _PHY_FLD0, begins with Alternate), so each one is found in Linux by
  its comment; the function-like macros are routines of the units that
  use them.
}
unit RtsxPci.Rts5264Registers;

{$mode objfpc}

interface

uses
  RtsxPci.Registers;

const
  { RTS5264_AUTOLOAD_CFG0 }
  Rts5264AutoloadCfg0 = $FF7B;
  { RTS5264_AUTOLOAD_CFG1 }
  Rts5264AutoloadCfg1 = $FF7C;
  { RTS5264_AUTOLOAD_CFG3 }
  Rts5264AutoloadCfg3 = $FF7E;
  { RTS5264_AUTOLOAD_CFG4 }
  Rts5264AutoloadCfg4 = $FF7F;
  { RTS5264_FORCE_PRSNT_LOW }
  Rts5264ForcePrsntLow = (1 shl 6);
  { RTS5264_AUX_CLK_16M_EN }
  Rts5264AuxClk16mEn = (1 shl 5);
  { RTS5264_F_HIGH_RC_MASK }
  Rts5264FHighRcMask = (1 shl 4);
  { RTS5264_F_HIGH_RC_1_6M }
  Rts5264FHighRc16m = (1 shl 4);
  { RTS5264_F_HIGH_RC_400K }
  Rts5264FHighRc400k = (0 shl 4);
  { RTS5264_SSC_DEPTH_MASK }
  Rts5264SscDepthMask = $07;
  { RTS5264_SSC_DEPTH_DISALBE }
  Rts5264SscDepthDisalbe = $00;
  { RTS5264_SSC_DEPTH_8M }
  Rts5264SscDepth8m = $01;
  { RTS5264_SSC_DEPTH_4M }
  Rts5264SscDepth4m = $02;
  { RTS5264_SSC_DEPTH_2M }
  Rts5264SscDepth2m = $03;
  { RTS5264_SSC_DEPTH_1M }
  Rts5264SscDepth1m = $04;
  { RTS5264_SSC_DEPTH_512K }
  Rts5264SscDepth512k = $05;
  { RTS5264_SSC_DEPTH_256K }
  Rts5264SscDepth256k = $06;
  { RTS5264_SSC_DEPTH_128K }
  Rts5264SscDepth128k = $07;
  { RTS5264_CARD_CLK_SRC2 }
  Rts5264CardClkSrc2 = $FC2F;
  { RTS5264_REG_BIG_KVCO_A }
  Rts5264RegBigKvcoA = $20;
  { RTS5264_EFUSE_CTL }
  Rts5264EfuseCtl = $FC30;
  { RTS5264_EFUSE_ENABLE }
  Rts5264EfuseEnable = $80;
  { RTS5264_EFUSE_MODE_MASK }
  Rts5264EfuseModeMask = $40;
  { RTS5264_EFUSE_PROGRAM }
  Rts5264EfuseProgram = $40;
  { RTS5264_EFUSE_ADDR }
  Rts5264EfuseAddr = $FC31;
  { RTS5264_EFUSE_ADDR_MASK }
  Rts5264EfuseAddrMask = $3F;
  { RTS5264_EFUSE_WRITE_DATA }
  Rts5264EfuseWriteData = $FC32;
  { RTS5264_EFUSE_READ_DATA }
  Rts5264EfuseReadData = $FC34;
  { RTS5264_SYS_DUMMY_1 }
  Rts5264SysDummy1 = $FC35;
  { RTS5264_REG_BIG_KVCO }
  Rts5264RegBigKvco = $04;
  { RTS5264_DMA_PACK_SIZE_MASK }
  Rts5264DmaPackSizeMask = $70;
  { RTS5264_FW_CFG_INFO2 }
  Rts5264FwCfgInfo2 = $FF52;
  { RTS5264_FW_CFG1 }
  Rts5264FwCfg1 = $FF55;
  { RTS5264_SYS_CLK_SEL_MCU_CLK }
  Rts5264SysClkSelMcuClk = ($01 shl 7);
  { RTS5264_CRC_CLK_SEL_MCU_CLK }
  Rts5264CrcClkSelMcuClk = ($01 shl 6);
  { RTS5264_FAKE_MCU_CLOCK_GATING }
  Rts5264FakeMcuClockGating = ($01 shl 5);
  { RTS5264_MCU_BUS_SEL_MASK }
  Rts5264McuBusSelMask = ($01 shl 4);
  { RTS5264_FW_STATUS }
  Rts5264FwStatus = $FF56;
  { RTS5264_EXPRESS_LINK_FAIL_MASK }
  Rts5264ExpressLinkFailMask = ($01 shl 7);
  { RTS5264_FW_CTL }
  Rts5264FwCtl = $FF5F;
  { RTS5264_INFORM_RTD3_COLD }
  Rts5264InformRtd3Cold = ($01 shl 5);
  { RTS5264_REG_FPDCTL }
  Rts5264RegFpdctl = $FF60;
  { RTS5264_REG_LDO12_CFG }
  Rts5264RegLdo12Cfg = $FF6E;
  { RTS5264_LDO12_SR_MASK }
  Rts5264Ldo12SrMask = ($03 shl 6);
  { RTS5264_LDO12_SR_1_0_MS }
  Rts5264Ldo12Sr10Ms = ($03 shl 6);
  { RTS5264_LDO12_SR_0_5_MS }
  Rts5264Ldo12Sr05Ms = ($02 shl 6);
  { RTS5264_LDO12_SR_0_2_5_MS }
  Rts5264Ldo12Sr025Ms = ($01 shl 6);
  { RTS5264_LDO12_SR_0_0_MS }
  Rts5264Ldo12Sr00Ms = ($00 shl 6);
  { RTS5264_LDO12_VO_TUNE_MASK }
  Rts5264Ldo12VoTuneMask = ($07 shl 1);
  { RTS5264_LDO12_115 }
  Rts5264Ldo12115 = ($03 shl 1);
  { RTS5264_LDO12_120 }
  Rts5264Ldo12120 = ($04 shl 1);
  { RTS5264_LDO12_125 }
  Rts5264Ldo12125 = ($05 shl 1);
  { RTS5264_LDO12_130 }
  Rts5264Ldo12130 = ($06 shl 1);
  { RTS5264_LDO12_135 }
  Rts5264Ldo12135 = ($07 shl 1);
  { RTS5264_CARD_PWR_CTL }
  Rts5264CardPwrCtl = $FD50;
  { RTS5264_SD_CLK_ISO }
  Rts5264SdClkIso = ($01 shl 7);
  { RTS5264_PAD_SD_DAT_FW_CTRL }
  Rts5264PadSdDatFwCtrl = ($01 shl 6);
  { RTS5264_PUPDC }
  Rts5264Pupdc = ($01 shl 5);
  { RTS5264_SD_CMD_ISO }
  Rts5264SdCmdIso = ($01 shl 4);
  { RTS5264_OCP_VDD3_CTL }
  Rts5264OcpVdd3Ctl = $FD89;
  { SD_VDD3_DETECT_EN }
  SdVdd3DetectEn = $08;
  { SD_VDD3_OCP_INT_EN }
  SdVdd3OcpIntEn = $04;
  { SD_VDD3_OCP_INT_CLR }
  SdVdd3OcpIntClr = $02;
  { SD_VDD3_OC_CLR }
  SdVdd3OcClr = $01;
  { RTS5264_OCP_VDD3_STS }
  Rts5264OcpVdd3Sts = $FD8A;
  { SD_VDD3_OCP_DETECT }
  SdVdd3OcpDetect = $08;
  { SD_VDD3_OC_NOW }
  SdVdd3OcNow = $04;
  { SD_VDD3_OC_EVER }
  SdVdd3OcEver = $02;
  { RTS5264_OVP_CTL }
  Rts5264OvpCtl = $FD8D;
  { RTS5264_OVP_TIME_MASK }
  Rts5264OvpTimeMask = $F0;
  { RTS5264_OVP_TIME_DFT }
  Rts5264OvpTimeDft = $50;
  { RTS5264_OVP_DETECT_EN }
  Rts5264OvpDetectEn = $08;
  { RTS5264_OVP_INT_EN }
  Rts5264OvpIntEn = $04;
  { RTS5264_OVP_INT_CLR }
  Rts5264OvpIntClr = $02;
  { RTS5264_OVP_CLR }
  Rts5264OvpClr = $01;
  { RTS5264_OVP_STS }
  Rts5264OvpSts = $FD8E;
  { RTS5264_OVP_GLTCH_TIME_MASK }
  Rts5264OvpGltchTimeMask = $F0;
  { RTS5264_OVP_GLTCH_TIME_DFT }
  Rts5264OvpGltchTimeDft = $50;
  { RTS5264_VOVER_DET }
  Rts5264VoverDet = $08;
  { RTS5264_OVP_NOW }
  Rts5264OvpNow = $04;
  { RTS5264_OVP_EVER }
  Rts5264OvpEver = $02;
  { RTS5264_CMD_OE_START_EARLY }
  Rts5264CmdOeStartEarly = $FDCB;
  { RTS5264_CMD_OE_EARLY_LEAVE }
  Rts5264CmdOeEarlyLeave = $08;
  { RTS5264_CMD_OE_EARLY_CYCLE_MASK }
  Rts5264CmdOeEarlyCycleMask = $06;
  { RTS5264_CMD_OE_EARLY_4CYCLE }
  Rts5264CmdOeEarly4cycle = $06;
  { RTS5264_CMD_OE_EARLY_3CYCLE }
  Rts5264CmdOeEarly3cycle = $04;
  { RTS5264_CMD_OE_EARLY_2CYCLE }
  Rts5264CmdOeEarly2cycle = $02;
  { RTS5264_CMD_OE_EARLY_1CYCLE }
  Rts5264CmdOeEarly1cycle = $00;
  { RTS5264_CMD_OE_EARLY_EN }
  Rts5264CmdOeEarlyEn = $01;
  { RTS5264_DAT_OE_START_EARLY }
  Rts5264DatOeStartEarly = $FDCC;
  { RTS5264_DAT_OE_EARLY_LEAVE }
  Rts5264DatOeEarlyLeave = $08;
  { RTS5264_DAT_OE_EARLY_CYCLE_MASK }
  Rts5264DatOeEarlyCycleMask = $06;
  { RTS5264_DAT_OE_EARLY_4CYCLE }
  Rts5264DatOeEarly4cycle = $06;
  { RTS5264_DAT_OE_EARLY_3CYCLE }
  Rts5264DatOeEarly3cycle = $04;
  { RTS5264_DAT_OE_EARLY_2CYCLE }
  Rts5264DatOeEarly2cycle = $02;
  { RTS5264_DAT_OE_EARLY_1CYCLE }
  Rts5264DatOeEarly1cycle = $00;
  { RTS5264_DAT_OE_EARLY_EN }
  Rts5264DatOeEarlyEn = $01;
  { RTS5264_LDO1233318_POW_CTL }
  Rts5264Ldo1233318PowCtl = $FF70;
  { RTS5264_TUNE_REF_LDO3318 }
  Rts5264TuneRefLdo3318 = ($03 shl 6);
  { RTS5264_TUNE_REF_LDO3318_DFT }
  Rts5264TuneRefLdo3318Dft = ($02 shl 6);
  { RTS5264_LDO3318_POWERON }
  Rts5264Ldo3318Poweron = ($01 shl 3);
  { RTS5264_LDO3_POWERON }
  Rts5264Ldo3Poweron = ($01 shl 2);
  { RTS5264_LDO2_POWERON }
  Rts5264Ldo2Poweron = ($01 shl 1);
  { RTS5264_LDO1_POWERON }
  Rts5264Ldo1Poweron = ($01 shl 0);
  { RTS5264_LDO_POWERON_MASK }
  Rts5264LdoPoweronMask = ($0F shl 0);
  { RTS5264_DV3318_CFG }
  Rts5264Dv3318Cfg = $FF71;
  { RTS5264_DV3318_TUNE_MASK }
  Rts5264Dv3318TuneMask = ($07 shl 4);
  { RTS5264_DV3318_18 }
  Rts5264Dv331818 = ($02 shl 4);
  { RTS5264_DV3318_19 }
  Rts5264Dv331819 = ($04 shl 4);
  { RTS5264_DV3318_33 }
  Rts5264Dv331833 = ($07 shl 4);
  { RTS5264_LDO1_CFG0 }
  Rts5264Ldo1Cfg0 = $FF72;
  { RTS5264_LDO1_OCP_THD_MASK }
  Rts5264Ldo1OcpThdMask = ($07 shl 5);
  { RTS5264_LDO1_OCP_EN }
  Rts5264Ldo1OcpEn = ($01 shl 4);
  { RTS5264_LDO1_OCP_LMT_THD_MASK }
  Rts5264Ldo1OcpLmtThdMask = ($03 shl 2);
  { RTS5264_LDO1_OCP_LMT_EN }
  Rts5264Ldo1OcpLmtEn = ($01 shl 1);
  { RTS5264_LDO1_OCP_THD_850 }
  Rts5264Ldo1OcpThd850 = ($00 shl 5);
  { RTS5264_LDO1_OCP_THD_950 }
  Rts5264Ldo1OcpThd950 = ($01 shl 5);
  { RTS5264_LDO1_OCP_THD_1050 }
  Rts5264Ldo1OcpThd1050 = ($02 shl 5);
  { RTS5264_LDO1_OCP_THD_1100 }
  Rts5264Ldo1OcpThd1100 = ($03 shl 5);
  { RTS5264_LDO1_OCP_THD_1150 }
  Rts5264Ldo1OcpThd1150 = ($04 shl 5);
  { RTS5264_LDO1_OCP_THD_1200 }
  Rts5264Ldo1OcpThd1200 = ($05 shl 5);
  { RTS5264_LDO1_OCP_THD_1300 }
  Rts5264Ldo1OcpThd1300 = ($06 shl 5);
  { RTS5264_LDO1_OCP_THD_1350 }
  Rts5264Ldo1OcpThd1350 = ($07 shl 5);
  { RTS5264_LDO1_LMT_THD_1700 }
  Rts5264Ldo1LmtThd1700 = ($00 shl 2);
  { RTS5264_LDO1_LMT_THD_1800 }
  Rts5264Ldo1LmtThd1800 = ($01 shl 2);
  { RTS5264_LDO1_LMT_THD_1900 }
  Rts5264Ldo1LmtThd1900 = ($02 shl 2);
  { RTS5264_LDO1_LMT_THD_2000 }
  Rts5264Ldo1LmtThd2000 = ($03 shl 2);
  { RTS5264_LDO1_CFG1 }
  Rts5264Ldo1Cfg1 = $FF73;
  { RTS5264_LDO1_TUNE_MASK }
  Rts5264Ldo1TuneMask = ($07 shl 1);
  { RTS5264_LDO1_18 }
  Rts5264Ldo118 = ($05 shl 1);
  { RTS5264_LDO1_33 }
  Rts5264Ldo133 = ($07 shl 1);
  { RTS5264_LDO1_PWD_MASK }
  Rts5264Ldo1PwdMask = ($01 shl 0);
  { RTS5264_LDO2_CFG0 }
  Rts5264Ldo2Cfg0 = $FF74;
  { RTS5264_LDO2_OCP_THD_MASK }
  Rts5264Ldo2OcpThdMask = ($07 shl 5);
  { RTS5264_LDO2_OCP_EN }
  Rts5264Ldo2OcpEn = ($01 shl 4);
  { RTS5264_LDO2_OCP_LMT_THD_MASK }
  Rts5264Ldo2OcpLmtThdMask = ($03 shl 2);
  { RTS5264_LDO2_OCP_LMT_EN }
  Rts5264Ldo2OcpLmtEn = ($01 shl 1);
  { RTS5264_LDO2_OCP_THD_750 }
  Rts5264Ldo2OcpThd750 = ($00 shl 5);
  { RTS5264_LDO2_OCP_THD_850 }
  Rts5264Ldo2OcpThd850 = ($01 shl 5);
  { RTS5264_LDO2_OCP_THD_900 }
  Rts5264Ldo2OcpThd900 = ($02 shl 5);
  { RTS5264_LDO2_OCP_THD_950 }
  Rts5264Ldo2OcpThd950 = ($03 shl 5);
  { RTS5264_LDO2_OCP_THD_1050 }
  Rts5264Ldo2OcpThd1050 = ($04 shl 5);
  { RTS5264_LDO2_OCP_THD_1100 }
  Rts5264Ldo2OcpThd1100 = ($05 shl 5);
  { RTS5264_LDO2_OCP_THD_1150 }
  Rts5264Ldo2OcpThd1150 = ($06 shl 5);
  { RTS5264_LDO2_OCP_THD_1200 }
  Rts5264Ldo2OcpThd1200 = ($07 shl 5);
  { RTS5264_LDO2_LMT_THD_1700 }
  Rts5264Ldo2LmtThd1700 = ($00 shl 2);
  { RTS5264_LDO2_LMT_THD_1800 }
  Rts5264Ldo2LmtThd1800 = ($01 shl 2);
  { RTS5264_LDO2_LMT_THD_1900 }
  Rts5264Ldo2LmtThd1900 = ($02 shl 2);
  { RTS5264_LDO2_LMT_THD_2000 }
  Rts5264Ldo2LmtThd2000 = ($03 shl 2);
  { RTS5264_LDO2_CFG1 }
  Rts5264Ldo2Cfg1 = $FF75;
  { RTS5264_LDO2_TUNE_MASK }
  Rts5264Ldo2TuneMask = ($07 shl 1);
  { RTS5264_LDO2_18 }
  Rts5264Ldo218 = ($02 shl 1);
  { RTS5264_LDO2_185 }
  Rts5264Ldo2185 = ($03 shl 1);
  { RTS5264_LDO2_19 }
  Rts5264Ldo219 = ($04 shl 1);
  { RTS5264_LDO2_195 }
  Rts5264Ldo2195 = ($05 shl 1);
  { RTS5264_LDO2_33 }
  Rts5264Ldo233 = ($07 shl 1);
  { RTS5264_LDO2_PWD_MASK }
  Rts5264Ldo2PwdMask = ($01 shl 0);
  { RTS5264_LDO3_CFG0 }
  Rts5264Ldo3Cfg0 = $FF76;
  { RTS5264_LDO3_OCP_THD_MASK }
  Rts5264Ldo3OcpThdMask = ($07 shl 5);
  { RTS5264_LDO3_OCP_EN }
  Rts5264Ldo3OcpEn = ($01 shl 4);
  { RTS5264_LDO3_OCP_LMT_THD_MASK }
  Rts5264Ldo3OcpLmtThdMask = ($03 shl 2);
  { RTS5264_LDO3_OCP_LMT_EN }
  Rts5264Ldo3OcpLmtEn = ($01 shl 1);
  { RTS5264_LDO3_OCP_THD_610 }
  Rts5264Ldo3OcpThd610 = ($00 shl 5);
  { RTS5264_LDO3_OCP_THD_630 }
  Rts5264Ldo3OcpThd630 = ($01 shl 5);
  { RTS5264_LDO3_OCP_THD_670 }
  Rts5264Ldo3OcpThd670 = ($02 shl 5);
  { RTS5264_LDO3_OCP_THD_710 }
  Rts5264Ldo3OcpThd710 = ($03 shl 5);
  { RTS5264_LDO3_OCP_THD_750 }
  Rts5264Ldo3OcpThd750 = ($04 shl 5);
  { RTS5264_LDO3_OCP_THD_770 }
  Rts5264Ldo3OcpThd770 = ($05 shl 5);
  { RTS5264_LDO3_OCP_THD_810 }
  Rts5264Ldo3OcpThd810 = ($06 shl 5);
  { RTS5264_LDO3_OCP_THD_850 }
  Rts5264Ldo3OcpThd850 = ($07 shl 5);
  { RTS5264_LDO3_LMT_THD_1200 }
  Rts5264Ldo3LmtThd1200 = ($00 shl 2);
  { RTS5264_LDO3_LMT_THD_1300 }
  Rts5264Ldo3LmtThd1300 = ($01 shl 2);
  { RTS5264_LDO3_LMT_THD_1400 }
  Rts5264Ldo3LmtThd1400 = ($02 shl 2);
  { RTS5264_LDO3_LMT_THD_1500 }
  Rts5264Ldo3LmtThd1500 = ($03 shl 2);
  { RTS5264_LDO3_CFG1 }
  Rts5264Ldo3Cfg1 = $FF77;
  { RTS5264_LDO3_TUNE_MASK }
  Rts5264Ldo3TuneMask = ($07 shl 1);
  { RTS5264_LDO3_12 }
  Rts5264Ldo312 = ($02 shl 1);
  { RTS5264_LDO3_125 }
  Rts5264Ldo3125 = ($03 shl 1);
  { RTS5264_LDO3_13 }
  Rts5264Ldo313 = ($04 shl 1);
  { RTS5264_LDO3_135 }
  Rts5264Ldo3135 = ($05 shl 1);
  { RTS5264_LDO3_33 }
  Rts5264Ldo333 = ($07 shl 1);
  { RTS5264_LDO3_PWD_MASK }
  Rts5264Ldo3PwdMask = ($01 shl 0);
  { RTS5264_REG_PME_FORCE_CTL }
  Rts5264RegPmeForceCtl = $FF78;
  { FORCE_PM_CONTROL }
  ForcePmControl = $20;
  { FORCE_PM_VALUE }
  ForcePmValue = $10;
  { REG_EFUSE_BYPASS }
  RegEfuseBypass = $08;
  { REG_EFUSE_POR }
  RegEfusePor = $04;
  { REG_EFUSE_POWER_MASK }
  RegEfusePowerMask = $03;
  { REG_EFUSE_POWERON }
  RegEfusePoweron = $03;
  { REG_EFUSE_POWEROFF }
  RegEfusePoweroff = $00;
  { RTS5264_PWR_CUT }
  Rts5264PwrCut = $FF81;
  { RTS5264_CFG_MEM_PD }
  Rts5264CfgMemPd = $F0;
  { RTS5264_OVP_DET }
  Rts5264OvpDet = $FF8A;
  { RTS5264_POW_VDET }
  Rts5264PowVdet = $04;
  { RTS5264_TUNE_VROV_MASK }
  Rts5264TuneVrovMask = $03;
  { RTS5264_TUNE_VROV_2V }
  Rts5264TuneVrov2v = $03;
  { RTS5264_TUNE_VROV_1V8 }
  Rts5264TuneVrov1v8 = $02;
  { RTS5264_TUNE_VROV_1V6 }
  Rts5264TuneVrov1v6 = $01;
  { RTS5264_TUNE_VROV_1V4 }
  Rts5264TuneVrov1v4 = $00;
  { RTS5264_CKMUX_MBIAS_PWR }
  Rts5264CkmuxMbiasPwr = $FF8B;
  { RTS5264_NON_XTAL_SEL }
  Rts5264NonXtalSel = $80;
  { RTS5264_POW_CKMUX }
  Rts5264PowCkmux = $40;
  { RTS5264_LVD_MASK }
  Rts5264LvdMask = $04;
  { RTS5264_POW_PSW_MASK }
  Rts5264PowPswMask = $03;
  { RTS5264_POW_PSW_DFT }
  Rts5264PowPswDft = $03;
  { DEFAULT_SINGLE }
  DefaultSingle = 0;
  { SD_LUN }
  SdLun = 1;
  { SD_EXPRESS_LUN }
  SdExpressLun = 2;
  { RTS5264_IC_VER_A }
  Rts5264IcVerA = 0;
  { RTS5264_IC_VER_B }
  Rts5264IcVerB = 2;
  { RTS5264_IC_VER_C }
  Rts5264IcVerC = 3;

implementation

end.
