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
  Realtek's PCI Express card readers (rtsx_pci, U5): the RTS5228's own registers and values,
  every #define of Linux 7.3.7's drivers/misc/cardreader/rts5228.h
  that is a constant, generated from the source (its values exactly as
  there). The names are Linux's in CamelCase (RTSX_HCBAR is RtsxHcbar;
  a name Linux begins with an underscore, such as the second PHY's
  _PHY_FLD0, begins with Alternate), so each one is found in Linux by
  its comment; the function-like macros are routines of the units that
  use them.
}
unit RtsxPci.Rts5228Registers;

{$mode objfpc}

interface

uses
  RtsxPci.Registers;

const
  { RTS5228_AUTOLOAD_CFG0 }
  Rts5228AutoloadCfg0 = $FF7B;
  { RTS5228_AUTOLOAD_CFG1 }
  Rts5228AutoloadCfg1 = $FF7C;
  { RTS5228_AUTOLOAD_CFG2 }
  Rts5228AutoloadCfg2 = $FF7D;
  { RTS5228_AUTOLOAD_CFG3 }
  Rts5228AutoloadCfg3 = $FF7E;
  { RTS5228_AUTOLOAD_CFG4 }
  Rts5228AutoloadCfg4 = $FF7F;
  { RTS5228_REG_VREF }
  Rts5228RegVref = $FE97;
  { RTS5228_PWD_SUSPND_EN }
  Rts5228PwdSuspndEn = (1 shl 4);
  { RTS5228_PAD_H3L1 }
  Rts5228PadH3l1 = $FF79;
  { PAD_GPIO_H3L1 }
  PadGpioH3l1 = (1 shl 3);
  { RTS5228_SSC_DEPTH_MASK }
  Rts5228SscDepthMask = $07;
  { RTS5228_SSC_DEPTH_DISALBE }
  Rts5228SscDepthDisalbe = $00;
  { RTS5228_SSC_DEPTH_8M }
  Rts5228SscDepth8m = $01;
  { RTS5228_SSC_DEPTH_4M }
  Rts5228SscDepth4m = $02;
  { RTS5228_SSC_DEPTH_2M }
  Rts5228SscDepth2m = $03;
  { RTS5228_SSC_DEPTH_1M }
  Rts5228SscDepth1m = $04;
  { RTS5228_SSC_DEPTH_512K }
  Rts5228SscDepth512k = $05;
  { RTS5228_SSC_DEPTH_256K }
  Rts5228SscDepth256k = $06;
  { RTS5228_SSC_DEPTH_128K }
  Rts5228SscDepth128k = $07;
  { RTS5228_DMA_PACK_SIZE_MASK }
  Rts5228DmaPackSizeMask = $F0;
  { RTS5228_REG_LDO12_CFG }
  Rts5228RegLdo12Cfg = $FF6E;
  { RTS5228_LDO12_VO_TUNE_MASK }
  Rts5228Ldo12VoTuneMask = ($07 shl 1);
  { RTS5228_LDO12_100 }
  Rts5228Ldo12100 = ($00 shl 1);
  { RTS5228_LDO12_105 }
  Rts5228Ldo12105 = ($01 shl 1);
  { RTS5228_LDO12_110 }
  Rts5228Ldo12110 = ($02 shl 1);
  { RTS5228_LDO12_115 }
  Rts5228Ldo12115 = ($03 shl 1);
  { RTS5228_LDO12_120 }
  Rts5228Ldo12120 = ($04 shl 1);
  { RTS5228_LDO12_125 }
  Rts5228Ldo12125 = ($05 shl 1);
  { RTS5228_LDO12_130 }
  Rts5228Ldo12130 = ($06 shl 1);
  { RTS5228_LDO12_135 }
  Rts5228Ldo12135 = ($07 shl 1);
  { RTS5228_REG_PWD_LDO12 }
  Rts5228RegPwdLdo12 = ($01 shl 0);
  { RTS5228_REG_LDO12_L12 }
  Rts5228RegLdo12L12 = $FF6F;
  { RTS5228_LDO12_L12_MASK }
  Rts5228Ldo12L12Mask = ($07 shl 4);
  { RTS5228_LDO12_L12_120 }
  Rts5228Ldo12L12120 = ($04 shl 4);
  { RTS5228_CARD_PWR_CTL }
  Rts5228CardPwrCtl = $FD50;
  { RTS5228_PUPDC }
  Rts5228Pupdc = ($01 shl 5);
  { RTS5228_LDO1233318_POW_CTL }
  Rts5228Ldo1233318PowCtl = $FF70;
  { RTS5228_LDO3318_POWERON }
  Rts5228Ldo3318Poweron = ($01 shl 3);
  { RTS5228_LDO1_POWEROFF }
  Rts5228Ldo1Poweroff = ($00 shl 0);
  { RTS5228_LDO1_SOFTSTART }
  Rts5228Ldo1Softstart = ($01 shl 0);
  { RTS5228_LDO1_FULLON }
  Rts5228Ldo1Fullon = ($03 shl 0);
  { RTS5228_LDO1_POWERON_MASK }
  Rts5228Ldo1PoweronMask = ($03 shl 0);
  { RTS5228_LDO_POWERON_MASK }
  Rts5228LdoPoweronMask = ($0F shl 0);
  { RTS5228_DV3318_CFG }
  Rts5228Dv3318Cfg = $FF71;
  { RTS5228_DV3318_TUNE_MASK }
  Rts5228Dv3318TuneMask = ($07 shl 4);
  { RTS5228_DV3318_17 }
  Rts5228Dv331817 = ($00 shl 4);
  { RTS5228_DV3318_1V75 }
  Rts5228Dv33181v75 = ($01 shl 4);
  { RTS5228_DV3318_18 }
  Rts5228Dv331818 = ($02 shl 4);
  { RTS5228_DV3318_1V85 }
  Rts5228Dv33181v85 = ($03 shl 4);
  { RTS5228_DV3318_19 }
  Rts5228Dv331819 = ($04 shl 4);
  { RTS5228_DV3318_33 }
  Rts5228Dv331833 = ($07 shl 4);
  { RTS5228_DV3318_SR_MASK }
  Rts5228Dv3318SrMask = ($03 shl 2);
  { RTS5228_DV3318_SR_0 }
  Rts5228Dv3318Sr0 = ($00 shl 2);
  { RTS5228_DV3318_SR_250 }
  Rts5228Dv3318Sr250 = ($01 shl 2);
  { RTS5228_DV3318_SR_500 }
  Rts5228Dv3318Sr500 = ($02 shl 2);
  { RTS5228_DV3318_SR_1000 }
  Rts5228Dv3318Sr1000 = ($03 shl 2);
  { RTS5228_LDO1_CFG0 }
  Rts5228Ldo1Cfg0 = $FF72;
  { RTS5228_LDO1_OCP_THD_MASK }
  Rts5228Ldo1OcpThdMask = ($07 shl 5);
  { RTS5228_LDO1_OCP_EN }
  Rts5228Ldo1OcpEn = ($01 shl 4);
  { RTS5228_LDO1_OCP_LMT_THD_MASK }
  Rts5228Ldo1OcpLmtThdMask = ($03 shl 2);
  { RTS5228_LDO1_OCP_LMT_EN }
  Rts5228Ldo1OcpLmtEn = ($01 shl 1);
  { RTS5228_LDO1_OCP_THD_730 }
  Rts5228Ldo1OcpThd730 = ($00 shl 5);
  { RTS5228_LDO1_OCP_THD_780 }
  Rts5228Ldo1OcpThd780 = ($01 shl 5);
  { RTS5228_LDO1_OCP_THD_860 }
  Rts5228Ldo1OcpThd860 = ($02 shl 5);
  { RTS5228_LDO1_OCP_THD_930 }
  Rts5228Ldo1OcpThd930 = ($03 shl 5);
  { RTS5228_LDO1_OCP_THD_1000 }
  Rts5228Ldo1OcpThd1000 = ($04 shl 5);
  { RTS5228_LDO1_OCP_THD_1070 }
  Rts5228Ldo1OcpThd1070 = ($05 shl 5);
  { RTS5228_LDO1_OCP_THD_1140 }
  Rts5228Ldo1OcpThd1140 = ($06 shl 5);
  { RTS5228_LDO1_OCP_THD_1220 }
  Rts5228Ldo1OcpThd1220 = ($07 shl 5);
  { RTS5228_LDO1_LMT_THD_450 }
  Rts5228Ldo1LmtThd450 = ($00 shl 2);
  { RTS5228_LDO1_LMT_THD_1000 }
  Rts5228Ldo1LmtThd1000 = ($01 shl 2);
  { RTS5228_LDO1_LMT_THD_1500 }
  Rts5228Ldo1LmtThd1500 = ($02 shl 2);
  { RTS5228_LDO1_LMT_THD_2000 }
  Rts5228Ldo1LmtThd2000 = ($03 shl 2);
  { RTS5228_LDO1_CFG1 }
  Rts5228Ldo1Cfg1 = $FF73;
  { RTS5228_LDO1_SR_TIME_MASK }
  Rts5228Ldo1SrTimeMask = ($03 shl 6);
  { RTS5228_LDO1_SR_0_0 }
  Rts5228Ldo1Sr00 = ($00 shl 6);
  { RTS5228_LDO1_SR_0_25 }
  Rts5228Ldo1Sr025 = ($01 shl 6);
  { RTS5228_LDO1_SR_0_5 }
  Rts5228Ldo1Sr05 = ($02 shl 6);
  { RTS5228_LDO1_SR_1_0 }
  Rts5228Ldo1Sr10 = ($03 shl 6);
  { RTS5228_LDO1_TUNE_MASK }
  Rts5228Ldo1TuneMask = ($07 shl 1);
  { RTS5228_LDO1_18 }
  Rts5228Ldo118 = ($05 shl 1);
  { RTS5228_LDO1_33 }
  Rts5228Ldo133 = ($07 shl 1);
  { RTS5228_LDO1_PWD_MASK }
  Rts5228Ldo1PwdMask = ($01 shl 0);
  { RTS5228_AUXCLK_GAT_CTL }
  Rts5228AuxclkGatCtl = $FF74;
  { RTS5228_REG_RREF_CTL_0 }
  Rts5228RegRrefCtl0 = $FF75;
  { RTS5228_FORCE_RREF_EXTL }
  Rts5228ForceRrefExtl = ($01 shl 7);
  { RTS5228_REG_BG33_MASK }
  Rts5228RegBg33Mask = ($07 shl 0);
  { RTS5228_RREF_12_1V }
  Rts5228Rref121v = ($04 shl 0);
  { RTS5228_RREF_12_3V }
  Rts5228Rref123v = ($05 shl 0);
  { RTS5228_REG_RREF_CTL_1 }
  Rts5228RegRrefCtl1 = $FF76;
  { RTS5228_REG_RREF_CTL_2 }
  Rts5228RegRrefCtl2 = $FF77;
  { RTS5228_TEST_INTL_RREF }
  Rts5228TestIntlRref = ($01 shl 7);
  { RTS5228_DGLCH_TIME_MASK }
  Rts5228DglchTimeMask = ($03 shl 5);
  { RTS5228_DGLCH_TIME_50 }
  Rts5228DglchTime50 = ($00 shl 5);
  { RTS5228_DGLCH_TIME_75 }
  Rts5228DglchTime75 = ($01 shl 5);
  { RTS5228_DGLCH_TIME_100 }
  Rts5228DglchTime100 = ($02 shl 5);
  { RTS5228_DGLCH_TIME_125 }
  Rts5228DglchTime125 = ($03 shl 5);
  { RTS5228_REG_REXT_TUNE_MASK }
  Rts5228RegRextTuneMask = ($1F shl 0);
  { RTS5228_REG_PME_FORCE_CTL }
  Rts5228RegPmeForceCtl = $FF78;
  { FORCE_PM_CONTROL }
  ForcePmControl = $20;
  { FORCE_PM_VALUE }
  ForcePmValue = $10;
  { DEFAULT_SINGLE }
  DefaultSingle = 0;
  { SD_LUN }
  SdLun = 1;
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
