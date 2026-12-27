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
  Realtek's PCI Express card readers (rtsx_pci, U5): the RTS5261's own registers and values,
  every #define of Linux 7.3.7's drivers/misc/cardreader/rts5261.h
  that is a constant, generated from the source (its values exactly as
  there). The names are Linux's in CamelCase (RTSX_HCBAR is RtsxHcbar;
  a name Linux begins with an underscore, such as the second PHY's
  _PHY_FLD0, begins with Alternate), so each one is found in Linux by
  its comment; the function-like macros are routines of the units that
  use them.
}
unit RtsxPci.Rts5261Registers;

{$mode objfpc}

interface

uses
  RtsxPci.Registers;

const
  { RTS5261_AUTOLOAD_CFG0 }
  Rts5261AutoloadCfg0 = $FF7B;
  { RTS5261_AUTOLOAD_CFG1 }
  Rts5261AutoloadCfg1 = $FF7C;
  { RTS5261_AUTOLOAD_CFG2 }
  Rts5261AutoloadCfg2 = $FF7D;
  { RTS5261_AUTOLOAD_CFG3 }
  Rts5261AutoloadCfg3 = $FF7E;
  { RTS5261_AUTOLOAD_CFG4 }
  Rts5261AutoloadCfg4 = $FF7F;
  { RTS5261_FORCE_PRSNT_LOW }
  Rts5261ForcePrsntLow = (1 shl 6);
  { RTS5261_AUX_CLK_16M_EN }
  Rts5261AuxClk16mEn = (1 shl 5);
  { RTS5261_REG_VREF }
  Rts5261RegVref = $FE97;
  { RTS5261_PWD_SUSPND_EN }
  Rts5261PwdSuspndEn = (1 shl 4);
  { RTS5261_PAD_H3L1 }
  Rts5261PadH3l1 = $FF79;
  { PAD_GPIO_H3L1 }
  PadGpioH3l1 = (1 shl 3);
  { RTS5261_SSC_DEPTH_MASK }
  Rts5261SscDepthMask = $07;
  { RTS5261_SSC_DEPTH_DISALBE }
  Rts5261SscDepthDisalbe = $00;
  { RTS5261_SSC_DEPTH_8M }
  Rts5261SscDepth8m = $01;
  { RTS5261_SSC_DEPTH_4M }
  Rts5261SscDepth4m = $02;
  { RTS5261_SSC_DEPTH_2M }
  Rts5261SscDepth2m = $03;
  { RTS5261_SSC_DEPTH_1M }
  Rts5261SscDepth1m = $04;
  { RTS5261_SSC_DEPTH_512K }
  Rts5261SscDepth512k = $05;
  { RTS5261_SSC_DEPTH_256K }
  Rts5261SscDepth256k = $06;
  { RTS5261_SSC_DEPTH_128K }
  Rts5261SscDepth128k = $07;
  { RTS5261_EFUSE_CTL }
  Rts5261EfuseCtl = $FC30;
  { RTS5261_EFUSE_ENABLE }
  Rts5261EfuseEnable = $80;
  { RTS5261_EFUSE_MODE_MASK }
  Rts5261EfuseModeMask = $40;
  { RTS5261_EFUSE_PROGRAM }
  Rts5261EfuseProgram = $40;
  { RTS5261_EFUSE_ADDR }
  Rts5261EfuseAddr = $FC31;
  { RTS5261_EFUSE_ADDR_MASK }
  Rts5261EfuseAddrMask = $3F;
  { RTS5261_EFUSE_WRITE_DATA }
  Rts5261EfuseWriteData = $FC32;
  { RTS5261_EFUSE_READ_DATA }
  Rts5261EfuseReadData = $FC34;
  { RTS5261_DMA_PACK_SIZE_MASK }
  Rts5261DmaPackSizeMask = $F0;
  { RTS5261_FW_STATUS }
  Rts5261FwStatus = $FF56;
  { RTS5261_EXPRESS_LINK_FAIL_MASK }
  Rts5261ExpressLinkFailMask = ($01 shl 7);
  { RTS5261_FW_CTL }
  Rts5261FwCtl = $FF5F;
  { RTS5261_INFORM_RTD3_COLD }
  Rts5261InformRtd3Cold = ($01 shl 5);
  { RTS5261_REG_FPDCTL }
  Rts5261RegFpdctl = $FF60;
  { RTS5261_REG_LDO12_CFG }
  Rts5261RegLdo12Cfg = $FF6E;
  { RTS5261_LDO12_VO_TUNE_MASK }
  Rts5261Ldo12VoTuneMask = ($07 shl 1);
  { RTS5261_LDO12_115 }
  Rts5261Ldo12115 = ($03 shl 1);
  { RTS5261_LDO12_120 }
  Rts5261Ldo12120 = ($04 shl 1);
  { RTS5261_LDO12_125 }
  Rts5261Ldo12125 = ($05 shl 1);
  { RTS5261_LDO12_130 }
  Rts5261Ldo12130 = ($06 shl 1);
  { RTS5261_LDO12_135 }
  Rts5261Ldo12135 = ($07 shl 1);
  { RTS5261_CARD_PWR_CTL }
  Rts5261CardPwrCtl = $FD50;
  { RTS5261_SD_CLK_ISO }
  Rts5261SdClkIso = ($01 shl 7);
  { RTS5261_PAD_SD_DAT_FW_CTRL }
  Rts5261PadSdDatFwCtrl = ($01 shl 6);
  { RTS5261_PUPDC }
  Rts5261Pupdc = ($01 shl 5);
  { RTS5261_SD_CMD_ISO }
  Rts5261SdCmdIso = ($01 shl 4);
  { RTS5261_SD_DAT_ISO_MASK }
  Rts5261SdDatIsoMask = ($0F shl 0);
  { RTS5261_LDO1233318_POW_CTL }
  Rts5261Ldo1233318PowCtl = $FF70;
  { RTS5261_LDO3318_POWERON }
  Rts5261Ldo3318Poweron = ($01 shl 3);
  { RTS5261_LDO3_POWERON }
  Rts5261Ldo3Poweron = ($01 shl 2);
  { RTS5261_LDO2_POWERON }
  Rts5261Ldo2Poweron = ($01 shl 1);
  { RTS5261_LDO1_POWERON }
  Rts5261Ldo1Poweron = ($01 shl 0);
  { RTS5261_LDO_POWERON_MASK }
  Rts5261LdoPoweronMask = ($0F shl 0);
  { RTS5261_DV3318_CFG }
  Rts5261Dv3318Cfg = $FF71;
  { RTS5261_DV3318_TUNE_MASK }
  Rts5261Dv3318TuneMask = ($07 shl 4);
  { RTS5261_DV3318_18 }
  Rts5261Dv331818 = ($02 shl 4);
  { RTS5261_DV3318_19 }
  Rts5261Dv331819 = ($04 shl 4);
  { RTS5261_DV3318_33 }
  Rts5261Dv331833 = ($07 shl 4);
  { RTS5261_LDO1_OCP_THD_740 }
  Rts5261Ldo1OcpThd740 = ($00 shl 5);
  { RTS5261_LDO1_OCP_THD_800 }
  Rts5261Ldo1OcpThd800 = ($01 shl 5);
  { RTS5261_LDO1_OCP_THD_860 }
  Rts5261Ldo1OcpThd860 = ($02 shl 5);
  { RTS5261_LDO1_OCP_THD_920 }
  Rts5261Ldo1OcpThd920 = ($03 shl 5);
  { RTS5261_LDO1_OCP_THD_980 }
  Rts5261Ldo1OcpThd980 = ($04 shl 5);
  { RTS5261_LDO1_OCP_THD_1040 }
  Rts5261Ldo1OcpThd1040 = ($05 shl 5);
  { RTS5261_LDO1_OCP_THD_1100 }
  Rts5261Ldo1OcpThd1100 = ($06 shl 5);
  { RTS5261_LDO1_OCP_THD_1160 }
  Rts5261Ldo1OcpThd1160 = ($07 shl 5);
  { RTS5261_LDO1_LMT_THD_450 }
  Rts5261Ldo1LmtThd450 = ($00 shl 2);
  { RTS5261_LDO1_LMT_THD_1000 }
  Rts5261Ldo1LmtThd1000 = ($01 shl 2);
  { RTS5261_LDO1_LMT_THD_1500 }
  Rts5261Ldo1LmtThd1500 = ($02 shl 2);
  { RTS5261_LDO1_LMT_THD_2000 }
  Rts5261Ldo1LmtThd2000 = ($03 shl 2);
  { RTS5261_LDO1_CFG1 }
  Rts5261Ldo1Cfg1 = $FF73;
  { RTS5261_LDO1_TUNE_MASK }
  Rts5261Ldo1TuneMask = ($07 shl 1);
  { RTS5261_LDO1_18 }
  Rts5261Ldo118 = ($05 shl 1);
  { RTS5261_LDO1_33 }
  Rts5261Ldo133 = ($07 shl 1);
  { RTS5261_LDO1_PWD_MASK }
  Rts5261Ldo1PwdMask = ($01 shl 0);
  { RTS5261_LDO2_CFG0 }
  Rts5261Ldo2Cfg0 = $FF74;
  { RTS5261_LDO2_OCP_THD_MASK }
  Rts5261Ldo2OcpThdMask = ($07 shl 5);
  { RTS5261_LDO2_OCP_EN }
  Rts5261Ldo2OcpEn = ($01 shl 4);
  { RTS5261_LDO2_OCP_LMT_THD_MASK }
  Rts5261Ldo2OcpLmtThdMask = ($03 shl 2);
  { RTS5261_LDO2_OCP_LMT_EN }
  Rts5261Ldo2OcpLmtEn = ($01 shl 1);
  { RTS5261_LDO2_OCP_THD_620 }
  Rts5261Ldo2OcpThd620 = ($00 shl 5);
  { RTS5261_LDO2_OCP_THD_650 }
  Rts5261Ldo2OcpThd650 = ($01 shl 5);
  { RTS5261_LDO2_OCP_THD_680 }
  Rts5261Ldo2OcpThd680 = ($02 shl 5);
  { RTS5261_LDO2_OCP_THD_720 }
  Rts5261Ldo2OcpThd720 = ($03 shl 5);
  { RTS5261_LDO2_OCP_THD_750 }
  Rts5261Ldo2OcpThd750 = ($04 shl 5);
  { RTS5261_LDO2_OCP_THD_780 }
  Rts5261Ldo2OcpThd780 = ($05 shl 5);
  { RTS5261_LDO2_OCP_THD_810 }
  Rts5261Ldo2OcpThd810 = ($06 shl 5);
  { RTS5261_LDO2_OCP_THD_840 }
  Rts5261Ldo2OcpThd840 = ($07 shl 5);
  { RTS5261_LDO2_CFG1 }
  Rts5261Ldo2Cfg1 = $FF75;
  { RTS5261_LDO2_TUNE_MASK }
  Rts5261Ldo2TuneMask = ($07 shl 1);
  { RTS5261_LDO2_18 }
  Rts5261Ldo218 = ($05 shl 1);
  { RTS5261_LDO2_33 }
  Rts5261Ldo233 = ($07 shl 1);
  { RTS5261_LDO2_PWD_MASK }
  Rts5261Ldo2PwdMask = ($01 shl 0);
  { RTS5261_LDO3_CFG0 }
  Rts5261Ldo3Cfg0 = $FF76;
  { RTS5261_LDO3_OCP_THD_MASK }
  Rts5261Ldo3OcpThdMask = ($07 shl 5);
  { RTS5261_LDO3_OCP_EN }
  Rts5261Ldo3OcpEn = ($01 shl 4);
  { RTS5261_LDO3_OCP_LMT_THD_MASK }
  Rts5261Ldo3OcpLmtThdMask = ($03 shl 2);
  { RTS5261_LDO3_OCP_LMT_EN }
  Rts5261Ldo3OcpLmtEn = ($01 shl 1);
  { RTS5261_LDO3_OCP_THD_620 }
  Rts5261Ldo3OcpThd620 = ($00 shl 5);
  { RTS5261_LDO3_OCP_THD_650 }
  Rts5261Ldo3OcpThd650 = ($01 shl 5);
  { RTS5261_LDO3_OCP_THD_680 }
  Rts5261Ldo3OcpThd680 = ($02 shl 5);
  { RTS5261_LDO3_OCP_THD_720 }
  Rts5261Ldo3OcpThd720 = ($03 shl 5);
  { RTS5261_LDO3_OCP_THD_750 }
  Rts5261Ldo3OcpThd750 = ($04 shl 5);
  { RTS5261_LDO3_OCP_THD_780 }
  Rts5261Ldo3OcpThd780 = ($05 shl 5);
  { RTS5261_LDO3_OCP_THD_810 }
  Rts5261Ldo3OcpThd810 = ($06 shl 5);
  { RTS5261_LDO3_OCP_THD_840 }
  Rts5261Ldo3OcpThd840 = ($07 shl 5);
  { RTS5261_LDO3_CFG1 }
  Rts5261Ldo3Cfg1 = $FF77;
  { RTS5261_LDO3_TUNE_MASK }
  Rts5261Ldo3TuneMask = ($07 shl 1);
  { RTS5261_LDO3_18 }
  Rts5261Ldo318 = ($05 shl 1);
  { RTS5261_LDO3_33 }
  Rts5261Ldo333 = ($07 shl 1);
  { RTS5261_LDO3_PWD_MASK }
  Rts5261Ldo3PwdMask = ($01 shl 0);
  { RTS5261_REG_PME_FORCE_CTL }
  Rts5261RegPmeForceCtl = $FF78;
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
  { DEFAULT_SINGLE }
  DefaultSingle = 0;
  { SD_LUN }
  SdLun = 1;
  { SD_EXPRESS_LUN }
  SdExpressLun = 2;
  { MULTIPLY_BY_1 }
  MultiplyBy1 = $00;
  { MULTIPLY_BY_2 }
  MultiplyBy2 = $01;
  { MULTIPLY_BY_3 }
  MultiplyBy3 = $02;
  { MULTIPLY_BY_4 }
  MultiplyBy4 = $03;
  { MULTIPLY_BY_5 }
  MultiplyBy5 = $04;
  { MULTIPLY_BY_6 }
  MultiplyBy6 = $05;
  { MULTIPLY_BY_7 }
  MultiplyBy7 = $06;
  { MULTIPLY_BY_8 }
  MultiplyBy8 = $07;
  { MULTIPLY_BY_9 }
  MultiplyBy9 = $08;
  { MULTIPLY_BY_10 }
  MultiplyBy10 = $09;
  { DIVIDE_BY_2 }
  DivideBy2 = $01;
  { DIVIDE_BY_3 }
  DivideBy3 = $02;
  { DIVIDE_BY_4 }
  DivideBy4 = $03;
  { DIVIDE_BY_5 }
  DivideBy5 = $04;
  { DIVIDE_BY_6 }
  DivideBy6 = $05;
  { DIVIDE_BY_7 }
  DivideBy7 = $06;
  { DIVIDE_BY_8 }
  DivideBy8 = $07;
  { DIVIDE_BY_9 }
  DivideBy9 = $08;
  { DIVIDE_BY_10 }
  DivideBy10 = $09;

implementation

end.
