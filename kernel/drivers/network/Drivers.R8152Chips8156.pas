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
  The RTL8156, RTL8156B, RTL8157 and RTL8159 PHY settings and their
  init (Linux 7.3.7's drivers/net/usb/r8152.c r8156_hw_phy_cfg,
  r8156b_hw_phy_cfg, r8157_hw_phy_cfg, r8159_wait_backup_restore,
  r8156_init), value for value.
}
unit Drivers.R8152Chips8156;

{$mode objfpc}

interface

uses
  Drivers.R8152Registers,
  Drivers.R8152Access;

procedure R8156HwPhyCfg(Chip: PR8152);
procedure R8156bHwPhyCfg(Chip: PR8152);
procedure R8157HwPhyCfg(Chip: PR8152);
procedure R8156Init(Chip: PR8152);

implementation

uses
  Drivers.R8152Hardware,
  Drivers.R8152Firmware,
  Drivers.R8152Chips;

procedure R8156HwPhyCfg(Chip: PR8152);
var
  Data, SwapA, SwapB: Word;
begin

  OcpWordTestAndClearBits(Chip, McuTypeUsb, UsbMisc0, PcutStatus);

  Data := R8153PhyStatus(Chip, 0);
  if Data = PhyStatExtInit then
  begin
    Rtl8152ApplyFirmware(Chip, True);

    OcpRegClearBits(Chip, $A468, (1 shl 3) or (1 shl 1));
  end
  else
    Rtl8152ApplyFirmware(Chip, False);

  { disable ALDPS before updating the PHY parameters }
  R8153AldpsEn(Chip, False);

  { disable EEE before updating the PHY parameters }
  RtlEeeEnable(Chip, False);

  Data := R8153PhyStatus(Chip, PhyStatLanOn);
  if Data <> PhyStatLanOn then
    ChipLog(Chip, 'PHY not in LAN on state', Data);

  OcpWordSetBits(Chip, McuTypePla, PlaPhyPwr, PfmPwmSwitch);

  case Chip^.Version of
    RtlVer10:
    begin
    OcpRegW0w1(Chip, $AD40, $3FF, (1 shl 7) or (1 shl 2));

    OcpRegSetBits(Chip, $AD4E, (1 shl 4));
    OcpRegW0w1(Chip, $AD16, $3FF, $6);
    OcpRegW0w1(Chip, $AD32, $3F, $6);
    OcpRegClearBits(Chip, $AC08, (1 shl 12) or (1 shl 8));
    OcpRegW0w1(Chip, $AC8A, (1 shl 15), (1 shl 12) or (1 shl 13) or (1 shl 14));
    OcpRegSetBits(Chip, $AD18, (1 shl 10));
    OcpRegSetBits(Chip, $AD1A, $3FF);
    OcpRegSetBits(Chip, $AD1C, $3FF);

    SramWriteW0w1(Chip, $80EA, $FF00, $C400);
    SramWriteW0w1(Chip, $80EB, $0700, $0300);
    SramWriteW0w1(Chip, $80F8, $FF00, $1C00);
    SramWriteW0w1(Chip, $80F1, $FF00, $3000);

    SramWriteW0w1(Chip, $80FE, $FF00, $A500);
    SramWriteW0w1(Chip, $8102, $FF00, $5000);
    SramWriteW0w1(Chip, $8015, $FF00, $3300);
    SramWriteW0w1(Chip, $8100, $FF00, $7000);
    SramWriteW0w1(Chip, $8014, $FF00, $F000);
    SramWriteW0w1(Chip, $8016, $FF00, $6500);
    SramWriteW0w1(Chip, $80DC, $FF00, $ED00);
    SramSetBits(Chip, $80DF, (1 shl 8));
    SramClearBits(Chip, $80E1, (1 shl 8));

    OcpRegW0w1(Chip, $BF06, $003F, $0038);

    SramWrite(Chip, $819F, $DDB6);

    OcpRegWrite(Chip, $BC34, $5555);
    OcpRegW0w1(Chip, $BF0A, $0E00, $0A00);

    OcpRegClearBits(Chip, $BD2C, (1 shl 13));
  end;
    RtlVer11:
    begin
    OcpRegSetBits(Chip, $AD16, $3FF);
    OcpRegW0w1(Chip, $AD32, $3F, $6);
    OcpRegClearBits(Chip, $AC08, (1 shl 12) or (1 shl 8));
    OcpRegW0w1(Chip, $ACC0, $3, (1 shl 1));
    OcpRegW0w1(Chip, $AD40, $E7, (1 shl 6) or (1 shl 2));
    OcpRegClearBits(Chip, $AC14, (1 shl 7));
    OcpRegClearBits(Chip, $AC80, (1 shl 8) or (1 shl 9));
    OcpRegW0w1(Chip, $AC5E, $7, (1 shl 1));
    OcpRegWrite(Chip, $AD4C, $00A8);
    OcpRegWrite(Chip, $AC5C, $01FF);
    OcpRegW0w1(Chip, $AC8A, $F0, (1 shl 4) or (1 shl 5));
    Sram2WriteW0w1(Chip, $8157, $FF00, $0500);
    Sram2WriteW0w1(Chip, $8159, $FF00, $0700);

    { AAGC }
    Sram2Write(Chip, $80A2, $0153);
    Sram2Write(Chip, $809C, $0153);

    { EEE parameter }
    OcpWriteWord(Chip, McuTypePla, PlaEeeTxtwsys2p5g, $0056);

    OcpWordSetBits(Chip, McuTypePla, PlaUsbCfg,
        EnXgLip or EnGLip);

    SramWrite(Chip, $8257, $020F); { XG PLL }
    SramWrite(Chip, $80EA, $7843); { GIGA Master }

    if RtlPhyPatchRequest(Chip, True, True) <> 0 then
      Exit;

    { Advance EEE }
    OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl4,
        EeeSpdwnEn);

    OcpRegW0w1(Chip, OcpDownSpeed, EnEee100 or EnEee1000,
      En10mClkdiv);
    Chip^.UpsInfo.TenMegabitClockDivide := True;
    Chip^.UpsInfo.EeePllOff100 := False;
    Chip^.UpsInfo.EeePllOffGiga := False;

    OcpRegClearBits(Chip, OcpPowerCfg, EeeClkdivEn);
    Chip^.UpsInfo.EeeClockDivide := False;

    OcpRegWrite(Chip, OcpSysclkCfg, 0);
    OcpRegWrite(Chip, OcpSysclkCfg, SysclkDivExpo(5));
    Chip^.UpsInfo.Clock250MDivide := False;

    RtlPhyPatchRequest(Chip, False, True);

    { enable ADC Ibias Cal }
    OcpRegSetBits(Chip, $D068, (1 shl 13));

    { enable Thermal Sensor }
    SramClearBits(Chip, $81A2, (1 shl 8));
    OcpRegW0w1(Chip, $B54C, $FF00, $DB00);

    { Nway 2.5G Lite }
    OcpRegClearBits(Chip, $A454, (1 shl 0));

    { CS DSP solution }
    OcpRegSetBits(Chip, Ocp10gbtCtrl, RtlAdv25gFR);
    OcpRegClearBits(Chip, $AD4E, (1 shl 4));
    OcpRegClearBits(Chip, $A86A, (1 shl 0));

    { MDI SWAP }
    if ((OcpReadWord(Chip, McuTypeUsb, UsbUpsCfg) and MidReverse) <> 0) and
      ((OcpRegRead(Chip, $D068) and (1 shl 1)) <> 0) then
    begin
      Data := OcpRegRead(Chip, $D068);
      Data := Data and (not $1F);
      Data := Data or $1; { p0 }
      OcpRegWrite(Chip, $D068, Data);
      SwapA := OcpRegRead(Chip, $D06A);
      Data := Data and (not $18);
      Data := Data or $18; { p3 }
      OcpRegWrite(Chip, $D068, Data);
      SwapB := OcpRegRead(Chip, $D06A);
      Data := Data and not $18; { p0 }
      OcpRegWrite(Chip, $D068, Data);
      OcpRegWrite(Chip, $D06A,
        (SwapA and not $7FF) or (SwapB and $7FF));
      Data := Data or $18; { p3 }
      OcpRegWrite(Chip, $D068, Data);
      OcpRegWrite(Chip, $D06A,
        (SwapB and not $7FF) or (SwapA and $7FF));
      Data := Data and (not $18);
      Data := Data or $08; { p1 }
      OcpRegWrite(Chip, $D068, Data);
      SwapA := OcpRegRead(Chip, $D06A);
      Data := Data and (not $18);
      Data := Data or $10; { p2 }
      OcpRegWrite(Chip, $D068, Data);
      SwapB := OcpRegRead(Chip, $D06A);
      Data := Data and (not $18);
      Data := Data or $08; { p1 }
      OcpRegWrite(Chip, $D068, Data);
      OcpRegWrite(Chip, $D06A,
        (SwapA and not $7FF) or (SwapB and $7FF));
      Data := Data and (not $18);
      Data := Data or $10; { p2 }
      OcpRegWrite(Chip, $D068, Data);
      OcpRegWrite(Chip, $D06A,
        (SwapB and not $7FF) or (SwapA and $7FF));
      SwapA := OcpRegRead(Chip, $BD5A);
      SwapB := OcpRegRead(Chip, $BD5C);
      OcpRegWrite(Chip, $BD5A, (SwapA and not $1F1F) or 
        ((SwapB and $1F) shl 8) or 
        ((SwapB shr 8) and $1F));
      OcpRegWrite(Chip, $BD5C, (SwapB and not $1F1F) or 
        ((SwapA and $1F) shl 8) or 
        ((SwapA shr 8) and $1F));
      SwapA := OcpRegRead(Chip, $BC18);
      SwapB := OcpRegRead(Chip, $BC1A);
      OcpRegWrite(Chip, $BC18, (SwapA and not $1F1F) or 
        ((SwapB and $1F) shl 8) or 
        ((SwapB shr 8) and $1F));
      OcpRegWrite(Chip, $BC1A, (SwapB and not $1F1F) or 
        ((SwapA and $1F) shl 8) or 
        ((SwapA shr 8) and $1F));
    end;

    { Notify the MAC when the speed is changed to force mode. }
    OcpRegSetBits(Chip, OcpIntrEn, IntrSpeedForce);
    end;
  end;

  RtlGreenEn(Chip, TestFlag(Chip, FlagGreenEthernet));

  OcpRegClearBits(Chip, $A428, (1 shl 9));
  OcpRegClearBits(Chip, $A5EA, (1 shl 0));
  Chip^.UpsInfo.LiteMode := 0;

  if Chip^.EeeEnabled then
    RtlEeeEnable(Chip, True);

  R8153AldpsEn(Chip, True);
  R8152bEnableFc(Chip);
  R8153U2p3en(Chip, True);

  SetFlag(Chip, FlagPhyReset);
end;

procedure R8156bHwPhyCfg(Chip: PR8152);
var
  Data: Word;
begin

  case Chip^.Version of
    RtlVer12:
    begin
    OcpRegWrite(Chip, $BF86, $9000);
    OcpRegSetBits(Chip, $C402, (1 shl 10));
    OcpRegClearBits(Chip, $C402, (1 shl 10));
    OcpRegWrite(Chip, $BD86, $1010);
    OcpRegWrite(Chip, $BD88, $1010);
    OcpRegW0w1(Chip, $BD4E, (1 shl 10) or (1 shl 11), (1 shl 11));
    OcpRegW0w1(Chip, $BF46, $F00, $700);
  end;
    RtlVer13, RtlVer15:
    begin
    R8156bWaitLoadingFlash(Chip);
    end;
  end;

  OcpWordTestAndClearBits(Chip, McuTypeUsb, UsbMisc0, PcutStatus);

  Data := R8153PhyStatus(Chip, 0);
  if Data = PhyStatExtInit then
  begin
    Rtl8152ApplyFirmware(Chip, True);

    OcpRegClearBits(Chip, $A466, (1 shl 0));
    OcpRegClearBits(Chip, $A468, (1 shl 3) or (1 shl 1));
  end
  else
    Rtl8152ApplyFirmware(Chip, False);

  R8152MdioTestAndClearBit(Chip, MiiBmcr, BmcrPowerDown);

  { disable ALDPS before updating the PHY parameters }
  R8153AldpsEn(Chip, False);

  { disable EEE before updating the PHY parameters }
  RtlEeeEnable(Chip, False);

  Data := R8153PhyStatus(Chip, PhyStatLanOn);
  if Data <> PhyStatLanOn then
    ChipLog(Chip, 'PHY not in LAN on state', Data);

  OcpWordSetBits(Chip, McuTypePla, PlaPhyPwr, PfmPwmSwitch);

  case Chip^.Version of
    RtlVer12:
    begin
    OcpRegSetBits(Chip, $BC08, (1 shl 3) or (1 shl 2));

    SramWriteW0w1(Chip, $8FFF, $FF00, $0400);

    OcpRegSetBits(Chip, $ACDA, $FF00);
    OcpRegSetBits(Chip, $ACDE, $F000);
    OcpRegWrite(Chip, $AC8C, $0FFC);
    OcpRegWrite(Chip, $AC46, $B7B4);
    OcpRegWrite(Chip, $AC50, $0FBC);
    OcpRegWrite(Chip, $AC3C, $9240);
    OcpRegWrite(Chip, $AC4E, $0DB4);
    OcpRegWrite(Chip, $ACC6, $0707);
    OcpRegWrite(Chip, $ACC8, $A0D3);
    OcpRegWrite(Chip, $AD08, $0007);

    Sram2Write(Chip, $8560, $19CC);
    Sram2Write(Chip, $8562, $19CC);
    Sram2Write(Chip, $8564, $19CC);
    Sram2Write(Chip, $8566, $147D);
    Sram2Write(Chip, $8568, $147D);
    Sram2Write(Chip, $856A, $147D);
    Sram2Write(Chip, $8FFE, $0907);
    Sram2Write(Chip, $80D6, $2801);
    Sram2Write(Chip, $80F2, $2801);
    Sram2Write(Chip, $80F4, $6077);
    OcpRegWrite(Chip, $B506, $01E7);

    Sram2Write(Chip, $8013, $0700);
    Sram2Write(Chip, $8FB9, $2801);
    Sram2Write(Chip, $8FBA, $0100);
    Sram2Write(Chip, $8FBC, $1900);
    Sram2Write(Chip, $8FBE, $E100);
    Sram2Write(Chip, $8FC0, $0800);
    Sram2Write(Chip, $8FC2, $E500);
    Sram2Write(Chip, $8FC4, $0F00);
    Sram2Write(Chip, $8FC6, $F100);
    Sram2Write(Chip, $8FC8, $0400);
    Sram2Write(Chip, $8FCA, $F300);
    Sram2Write(Chip, $8FCC, $FD00);
    Sram2Write(Chip, $8FCE, $FF00);
    Sram2Write(Chip, $8FD0, $FB00);
    Sram2Write(Chip, $8FD2, $0100);
    Sram2Write(Chip, $8FD4, $F400);
    Sram2Write(Chip, $8FD6, $FF00);
    Sram2Write(Chip, $8FD8, $F600);

    OcpByteSetBits(Chip, McuTypePla, PlaUsbCfg,
        EnXgLip or EnGLip);

    Sram2Write(Chip, $813D, $390E);
    Sram2Write(Chip, $814F, $790E);
    Sram2Write(Chip, $80B0, $0F31);
    OcpRegSetBits(Chip, $BF4C, (1 shl 1));
    OcpRegSetBits(Chip, $BCCA, (1 shl 9) or (1 shl 8));
    Sram2Write(Chip, $8141, $320E);
    Sram2Write(Chip, $8153, $720E);
    Sram2Write(Chip, $8529, $050E);
    OcpRegClearBits(Chip, OcpEeeCfg, CtapShortEn);

    SramWrite(Chip, $816C, $C4A0);
    SramWrite(Chip, $8170, $C4A0);
    SramWrite(Chip, $8174, $04A0);
    SramWrite(Chip, $8178, $04A0);
    SramWrite(Chip, $817C, $0719);
    SramWrite(Chip, $8FF4, $0400);
    SramWrite(Chip, $8FF1, $0404);

    OcpRegWrite(Chip, $BF4A, $001B);
    Sram2Write(Chip, $8033, $7C13);
    Sram2Write(Chip, $8037, $7C13);
    Sram2Write(Chip, $803B, $FC32);
    Sram2Write(Chip, $803F, $7C13);
    Sram2Write(Chip, $8043, $7C13);
    Sram2Write(Chip, $8047, $7C13);

    Sram2Write(Chip, $8145, $370E);
    Sram2Write(Chip, $8157, $770E);
    Sram2Write(Chip, $8169, $0D0A);
    Sram2Write(Chip, $817B, $1D0A);

    SramWriteW0w1(Chip, $8217, $FF00, $5000);
    SramWriteW0w1(Chip, $821A, $FF00, $5000);
    SramWrite(Chip, $80DA, $0403);
    SramWriteW0w1(Chip, $80DC, $FF00, $1000);
    SramWrite(Chip, $80B3, $0384);
    SramWrite(Chip, $80B7, $2007);
    SramWriteW0w1(Chip, $80BA, $FF00, $6C00);
    SramWrite(Chip, $80B5, $F009);
    SramWriteW0w1(Chip, $80BD, $FF00, $9F00);
    SramWrite(Chip, $80C7, $F083);
    SramWrite(Chip, $80DD, $03F0);
    SramWriteW0w1(Chip, $80DF, $FF00, $1000);
    SramWrite(Chip, $80CB, $2007);
    SramWriteW0w1(Chip, $80CE, $FF00, $6C00);
    SramWrite(Chip, $80C9, $8009);
    SramWriteW0w1(Chip, $80D1, $FF00, $8000);
    SramWrite(Chip, $80A3, $200A);
    SramWrite(Chip, $80A5, $F0AD);
    SramWrite(Chip, $809F, $6073);
    SramWrite(Chip, $80A1, $000B);
    SramWriteW0w1(Chip, $80A9, $FF00, $C000);

    if RtlPhyPatchRequest(Chip, True, True) <> 0 then
      Exit;

    OcpRegClearBits(Chip, $B896, (1 shl 0));
    OcpRegClearBits(Chip, $B892, $FF00);
    OcpRegWrite(Chip, $B88E, $C23E);
    OcpRegWrite(Chip, $B890, $0000);
    OcpRegWrite(Chip, $B88E, $C240);
    OcpRegWrite(Chip, $B890, $0103);
    OcpRegWrite(Chip, $B88E, $C242);
    OcpRegWrite(Chip, $B890, $0507);
    OcpRegWrite(Chip, $B88E, $C244);
    OcpRegWrite(Chip, $B890, $090B);
    OcpRegWrite(Chip, $B88E, $C246);
    OcpRegWrite(Chip, $B890, $0C0E);
    OcpRegWrite(Chip, $B88E, $C248);
    OcpRegWrite(Chip, $B890, $1012);
    OcpRegWrite(Chip, $B88E, $C24A);
    OcpRegWrite(Chip, $B890, $1416);
    OcpRegSetBits(Chip, $B896, (1 shl 0));

    RtlPhyPatchRequest(Chip, False, True);

    OcpRegSetBits(Chip, $A86A, (1 shl 0));
    OcpRegSetBits(Chip, $A6F0, (1 shl 0));

    OcpRegWrite(Chip, $BFA0, $D70D);
    OcpRegWrite(Chip, $BFA2, $4100);
    OcpRegWrite(Chip, $BFA4, $E868);
    OcpRegWrite(Chip, $BFA6, $DC59);
    OcpRegWrite(Chip, $B54C, $3C18);
    OcpRegClearBits(Chip, $BFA4, (1 shl 5));
    SramSetBits(Chip, $817D, (1 shl 12));
  end;
    RtlVer13, RtlVer15:
    begin
    if Chip^.Version = RtlVer13 then
    begin
      { 2.5G INRX }
      OcpRegW0w1(Chip, $AC46, $00F0, $0090);
      OcpRegW0w1(Chip, $AD30, $0003, $0001);
    end;
    { EEE parameter }
    Sram2Write(Chip, $80F5, $760E);
    Sram2Write(Chip, $8107, $360E);
    Sram2WriteW0w1(Chip, $8551, $FF00, $0800);

    { ADC_PGA parameter }
    OcpRegW0w1(Chip, $BF00, $E000, $A000);
    OcpRegW0w1(Chip, $BF46, $0F00, $0300);

    { Green Table-PGA, 1G full viterbi }
    SramWrite(Chip, $8044, $2417);
    SramWrite(Chip, $804A, $2417);
    SramWrite(Chip, $8050, $2417);
    SramWrite(Chip, $8056, $2417);
    SramWrite(Chip, $805C, $2417);
    SramWrite(Chip, $8062, $2417);
    SramWrite(Chip, $8068, $2417);
    SramWrite(Chip, $806E, $2417);
    SramWrite(Chip, $8074, $2417);
    SramWrite(Chip, $807A, $2417);

    { XG PLL }
    OcpRegW0w1(Chip, $BF84, $E000, $A000);
    end;
  end;

  { Notify the MAC when the speed is changed to force mode. }
  OcpRegSetBits(Chip, OcpIntrEn, IntrSpeedForce);

  if RtlPhyPatchRequest(Chip, True, True) <> 0 then
    Exit;

  OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl4, EeeSpdwnEn);

  OcpRegW0w1(Chip, OcpDownSpeed, EnEee100 or EnEee1000,
    En10mClkdiv);
  Chip^.UpsInfo.TenMegabitClockDivide := True;
  Chip^.UpsInfo.EeePllOff100 := False;
  Chip^.UpsInfo.EeePllOffGiga := False;

  OcpRegClearBits(Chip, OcpPowerCfg, EeeClkdivEn);
  Chip^.UpsInfo.EeeClockDivide := False;

  RtlPhyPatchRequest(Chip, False, True);

  RtlGreenEn(Chip, TestFlag(Chip, FlagGreenEthernet));

  OcpRegClearBits(Chip, $A428, (1 shl 9));
  OcpRegClearBits(Chip, $A5EA, (1 shl 0));
  Chip^.UpsInfo.LiteMode := 0;

  if Chip^.EeeEnabled then
    RtlEeeEnable(Chip, True);

  R8153AldpsEn(Chip, True);
  R8152bEnableFc(Chip);
  R8153U2p3en(Chip, True);

  SetFlag(Chip, FlagPhyReset);
end;

procedure R8157HwPhyCfg(Chip: PR8152);
var
  Data: Word;
begin

  R8156bWaitLoadingFlash(Chip);

  OcpWordTestAndClearBits(Chip, McuTypeUsb, UsbMisc0, PcutStatus);

  Data := R8153PhyStatus(Chip, 0);
  if Data = PhyStatExtInit then
  begin
    Rtl8152ApplyFirmware(Chip, True);
    OcpRegClearBits(Chip, $A466, (1 shl 0));
    OcpRegClearBits(Chip, $A468, (1 shl 3) or (1 shl 1));
  end
  else
    Rtl8152ApplyFirmware(Chip, False);

  R8152MdioTestAndClearBit(Chip, MiiBmcr, BmcrPowerDown);

  R8153AldpsEn(Chip, False);
  RtlEeeEnable(Chip, False);

  Data := R8153PhyStatus(Chip, PhyStatLanOn);
  if Data <> PhyStatLanOn then
    ChipLog(Chip, 'PHY not in LAN on state', Data);

  { PFM mode }
  OcpWordClearBits(Chip, McuTypePla, PlaPhyPwr, PfmPwmSwitch);

  { Advanced Power Saving parameter }
  OcpRegSetBits(Chip, $A430, (1 shl 0) or (1 shl 1));

  { Disable ALDPS force mode }
  OcpRegClearBits(Chip, $A44A, (1 shl 2));

  case Chip^.Version of
    RtlVer16:
    begin
    { XG_INRX parameter }
    SramWriteW0w1(Chip, $8183, $FF00, $5900);
    OcpRegSetBits(Chip, $A654, (1 shl 11));
    OcpRegSetBits(Chip, $B648, (1 shl 14));
    OcpRegClearBits(Chip, $AD2C, (1 shl 15));
    OcpRegSetBits(Chip, $AD94, (1 shl 5));
    OcpRegSetBits(Chip, $ADA0, (1 shl 1));
    OcpRegW0w1(Chip, $AE06, $FC00, $7C00);
    Sram2WriteW0w1(Chip, $8647, $FF00, $E600);
    Sram2WriteW0w1(Chip, $8036, $FF00, $3000);
    Sram2WriteW0w1(Chip, $8078, $FF00, $3000);

    { green mode }
    Sram2WriteW0w1(Chip, $89E9, $FF00, 0);
    Sram2WriteW0w1(Chip, $8FFD, $FF00, $0100);
    Sram2WriteW0w1(Chip, $8FFE, $FF00, $0200);
    Sram2WriteW0w1(Chip, $8FFF, $FF00, $0400);

    { recognize AQC/Bcom function }
    SramWriteW0w1(Chip, $8018, $FF00, $7700);
    OcpRegWrite(Chip, OcpSramAddr, $8F9C);
    OcpRegWrite(Chip, OcpSramData, $0005);
    OcpRegWrite(Chip, OcpSramData, $0000);
    OcpRegWrite(Chip, OcpSramData, $00ED);
    OcpRegWrite(Chip, OcpSramData, $0502);
    OcpRegWrite(Chip, OcpSramData, $0B00);
    OcpRegWrite(Chip, OcpSramData, $D401);
    SramWriteW0w1(Chip, $8FA8, $FF00, $2900);

    { RFI_corr_thd 5g }
    Sram2WriteW0w1(Chip, $814B, $FF00, $1100);
    Sram2WriteW0w1(Chip, $814D, $FF00, $1100);
    Sram2WriteW0w1(Chip, $814F, $FF00, $0B00);
    Sram2WriteW0w1(Chip, $8142, $FF00, $0100);
    Sram2WriteW0w1(Chip, $8144, $FF00, $0100);
    Sram2WriteW0w1(Chip, $8150, $FF00, $0100);

    { RFI_corr_thd 2p5g }
    Sram2WriteW0w1(Chip, $8118, $FF00, $0700);
    Sram2WriteW0w1(Chip, $811A, $FF00, $0700);
    Sram2WriteW0w1(Chip, $811C, $FF00, $0500);
    Sram2WriteW0w1(Chip, $810F, $FF00, $0100);
    Sram2WriteW0w1(Chip, $8111, $FF00, $0100);
    Sram2WriteW0w1(Chip, $811D, $FF00, $0100);

    { RFI parameter }
    OcpRegClearBits(Chip, $AD1C, (1 shl 8));
    OcpRegW0w1(Chip, $ADE8, $FFC0, $1400);
    Sram2WriteW0w1(Chip, $864B, $FF00, $9D00);
    Sram2WriteW0w1(Chip, $862C, $FF00, $1200);
    OcpRegWrite(Chip, OcpSramAddr, $8566);
    OcpRegWrite(Chip, OcpSramData, $003F);
    OcpRegWrite(Chip, OcpSramData, $3F02);
    OcpRegWrite(Chip, OcpSramData, $023C);
    OcpRegWrite(Chip, OcpSramData, $3B0A);
    OcpRegWrite(Chip, OcpSramData, $1C00);
    OcpRegWrite(Chip, OcpSramData, $0000);
    OcpRegWrite(Chip, OcpSramData, $0000);
    OcpRegWrite(Chip, OcpSramData, $0000);
    OcpRegWrite(Chip, OcpSramData, $0000);

    { RFI-color noise gen parameter 5g }
    OcpRegSetBits(Chip, $AD9C, (1 shl 5));
    Sram2WriteW0w1(Chip, $8122, $FF00, $0C00);
    OcpRegWrite(Chip, OcpSram2Addr, $82C8);
    OcpRegWrite(Chip, OcpSram2Data, $03ED);
    OcpRegWrite(Chip, OcpSram2Data, $03FF);
    OcpRegWrite(Chip, OcpSram2Data, $0009);
    OcpRegWrite(Chip, OcpSram2Data, $03FE);
    OcpRegWrite(Chip, OcpSram2Data, $000B);
    OcpRegWrite(Chip, OcpSram2Data, $0021);
    OcpRegWrite(Chip, OcpSram2Data, $03F7);
    OcpRegWrite(Chip, OcpSram2Data, $03B8);
    OcpRegWrite(Chip, OcpSram2Data, $03E0);
    OcpRegWrite(Chip, OcpSram2Data, $0049);
    OcpRegWrite(Chip, OcpSram2Data, $0049);
    OcpRegWrite(Chip, OcpSram2Data, $03E0);
    OcpRegWrite(Chip, OcpSram2Data, $03B8);
    OcpRegWrite(Chip, OcpSram2Data, $03F7);
    OcpRegWrite(Chip, OcpSram2Data, $0021);
    OcpRegWrite(Chip, OcpSram2Data, $000B);
    OcpRegWrite(Chip, OcpSram2Data, $03FE);
    OcpRegWrite(Chip, OcpSram2Data, $0009);
    OcpRegWrite(Chip, OcpSram2Data, $03FF);
    OcpRegWrite(Chip, OcpSram2Data, $03ED);

    { RFI-color noise gen parameter 2p5g }
    Sram2WriteW0w1(Chip, $80EF, $FF00, $0C00);
    OcpRegWrite(Chip, OcpSram2Addr, $82A0);
    OcpRegWrite(Chip, OcpSram2Data, $000E);
    OcpRegWrite(Chip, OcpSram2Data, $03FE);
    OcpRegWrite(Chip, OcpSram2Data, $03ED);
    OcpRegWrite(Chip, OcpSram2Data, $0006);
    OcpRegWrite(Chip, OcpSram2Data, $001A);
    OcpRegWrite(Chip, OcpSram2Data, $03F1);
    OcpRegWrite(Chip, OcpSram2Data, $03D8);
    OcpRegWrite(Chip, OcpSram2Data, $0023);
    OcpRegWrite(Chip, OcpSram2Data, $0054);
    OcpRegWrite(Chip, OcpSram2Data, $0322);
    OcpRegWrite(Chip, OcpSram2Data, $00DD);
    OcpRegWrite(Chip, OcpSram2Data, $03AB);
    OcpRegWrite(Chip, OcpSram2Data, $03DC);
    OcpRegWrite(Chip, OcpSram2Data, $0027);
    OcpRegWrite(Chip, OcpSram2Data, $000E);
    OcpRegWrite(Chip, OcpSram2Data, $03E5);
    OcpRegWrite(Chip, OcpSram2Data, $03F9);
    OcpRegWrite(Chip, OcpSram2Data, $0012);
    OcpRegWrite(Chip, OcpSram2Data, $0001);
    OcpRegWrite(Chip, OcpSram2Data, $03F1);

    { modify thermal speed down threshold }
    OcpRegW0w1(Chip, $B54C, $FFC0, $3700);

    { XG compatibility modification }
    OcpRegSetBits(Chip, $B648, (1 shl 6));
    Sram2WriteW0w1(Chip, $8082, $FF00, $5D00);
    Sram2WriteW0w1(Chip, $807C, $FF00, $5000);
    Sram2WriteW0w1(Chip, $809D, $FF00, $5000);
  end;

    RtlVer17:
    begin
    { Disable bypass turn off clk in ALDPS }
    OcpByteClearBits(Chip, McuTypePla, $D3C8, (1 shl 0));

    { Power level tuning; test mode power level }
    SramWriteW0w1(Chip, $8415, $FF00, $9300);
    { normal link power level 10G, 5G, 2.5G }
    SramWriteW0w1(Chip, $81A3, $FF00, $0F00);
    SramWriteW0w1(Chip, $81AE, $FF00, $0F00);
    SramWriteW0w1(Chip, $81B9, $FF00, $B900);
    { normal link TX filter }
    Sram2WriteW0w1(Chip, $83B0, $0E00, 0);
    Sram2WriteW0w1(Chip, $83C5, $0E00, 0);
    Sram2WriteW0w1(Chip, $83DA, $0E00, 0);
    Sram2WriteW0w1(Chip, $83EF, $0E00, 0);

    { AFE power saving for 2.5G and 5G }
    SramWrite(Chip, $8173, $8620);
    SramWrite(Chip, $8175, $8671);

    SramWriteW0w1(Chip, $817C, 0, (1 shl 13));
    SramWriteW0w1(Chip, $8187, 0, (1 shl 13));
    SramWriteW0w1(Chip, $8192, 0, (1 shl 13));
    SramWriteW0w1(Chip, $819D, 0, (1 shl 13));
    SramWriteW0w1(Chip, $81A8, (1 shl 13), 0);
    SramWriteW0w1(Chip, $81B3, (1 shl 13), 0);
    SramWriteW0w1(Chip, $81BE, 0, (1 shl 13));

    SramWriteW0w1(Chip, $817D, $FF00, $A600);
    SramWriteW0w1(Chip, $8188, $FF00, $A600);
    SramWriteW0w1(Chip, $8193, $FF00, $A600);
    SramWriteW0w1(Chip, $819E, $FF00, $A600);
    SramWriteW0w1(Chip, $81A9, $FF00, $1400);
    SramWriteW0w1(Chip, $81B4, $FF00, $1400);
    SramWriteW0w1(Chip, $81BF, $FF00, $A600);

    { RFI parameter; disable preset FBE }
    OcpRegClearBits(Chip, $AEAA, (1 shl 5) or (1 shl 3));
    { modify PGA for 5G and 10G }
    Sram2Write(Chip, $84F0, $201C);
    Sram2Write(Chip, $84F2, $3117);
    { RFI parameter }
    OcpRegWrite(Chip, $AEC6, $0000);
    OcpRegWrite(Chip, $AE20, $FFFF);
    OcpRegWrite(Chip, $AECE, $FFFF);
    OcpRegWrite(Chip, $AED2, $FFFF);
    OcpRegWrite(Chip, $AEC8, $0000);
    OcpRegClearBits(Chip, $AED0, (1 shl 0));
    OcpRegWrite(Chip, $ADB8, $0150);
    Sram2WriteW0w1(Chip, $8197, $FF00, $5000);
    Sram2WriteW0w1(Chip, $8231, $FF00, $5000);
    Sram2WriteW0w1(Chip, $82CB, $FF00, $5000);
    Sram2WriteW0w1(Chip, $82CD, $FF00, $5700);
    Sram2WriteW0w1(Chip, $8233, $FF00, $5700);
    Sram2WriteW0w1(Chip, $8199, $FF00, $5700);

    Sram2Write(Chip, $815A, $0150);
    Sram2Write(Chip, $81F4, $0150);
    Sram2Write(Chip, $828E, $0150);
    Sram2Write(Chip, $81B1, $0000);
    Sram2Write(Chip, $824B, $0000);
    Sram2Write(Chip, $82E5, $0000);

    Sram2WriteW0w1(Chip, $84F7, $FF00, $2800);
    OcpRegSetBits(Chip, $AEC2, (1 shl 12));
    Sram2WriteW0w1(Chip, $81B3, $FF00, $AD00);
    Sram2WriteW0w1(Chip, $824D, $FF00, $AD00);
    Sram2WriteW0w1(Chip, $82E7, $FF00, $AD00);
    OcpRegW0w1(Chip, $AE4E, $000F, $0001);
    Sram2WriteW0w1(Chip, $82CE, $F000, $4000);

    { 5G shift sel, default = 04; 10G shift sel, default = 03 }
    Sram2WriteW0w1(Chip, $83A5, $FF00, $0400);
    Sram2WriteW0w1(Chip, $83A6, $FF00, $0400);
    Sram2WriteW0w1(Chip, $83A7, $FF00, $0400);
    Sram2WriteW0w1(Chip, $83A8, $FF00, $0400);

    { XG INRX parameters; RC coefficients }
    Sram2Write(Chip, $84AC, $0000);
    Sram2Write(Chip, $84AE, $0000);
    Sram2Write(Chip, $84B0, $F818);
    Sram2WriteW0w1(Chip, $84B2, $FF00, $6000);
    { Training AAGC PAR (with uc2 patch) }
    Sram2Write(Chip, $8FFC, $6008);
    Sram2Write(Chip, $8FFE, $F450);
    { DAC BGK }
    Sram2WriteW0w1(Chip, $8015, 0, (1 shl 9));
    Sram2WriteW0w1(Chip, $8016, 0, (1 shl 11));
    Sram2WriteW0w1(Chip, $8FE6, $FF00, $0800);
    Sram2Write(Chip, $8FE4, $2114);
    { 10G PBO table }
    Sram2Write(Chip, $8647, $A7B1);
    Sram2Write(Chip, $8649, $BBCA);
    Sram2WriteW0w1(Chip, $864B, $FF00, $DC00);
    { 2.5G ado power window size }
    Sram2WriteW0w1(Chip, $8154, $C000, $4000);
    Sram2WriteW0w1(Chip, $8158, $C000, 0);
    { 10G lock far }
    Sram2Write(Chip, $826C, $FFFF);
    Sram2Write(Chip, $826E, $FFFF);
    { XG INRX parameter }
    Sram2WriteW0w1(Chip, $8872, $FF00, $0E00);
    SramWriteW0w1(Chip, $8012, 0, (1 shl 11));
    SramWriteW0w1(Chip, $8012, 0, (1 shl 14));
    OcpRegSetBits(Chip, $B576, (1 shl 0));
    SramWriteW0w1(Chip, $834A, $FF00, $0700);
    Sram2WriteW0w1(Chip, $8217, $3F00, $2A00);
    SramWriteW0w1(Chip, $81B1, $FF00, $0B00);
    Sram2WriteW0w1(Chip, $8FED, $FF00, $4E00);
    { Slave about EC mu of datamode AAGC and DAC BG }
    Sram2WriteW0w1(Chip, $88AC, $FF00, $2300);
    { improve UBE }
    OcpRegSetBits(Chip, $BF0C, $7 shl 11);
    { close Sparse NEC, improve connect 5EUU cable performance }
    Sram2WriteW0w1(Chip, $88DE, $FF00, 0);
    { 5G slave compatibility issue }
    Sram2Write(Chip, $80B4, $5195);

    { XG Test Mode; XgtstmMapTbl for MdiCapSel }
    SramWrite(Chip, $8370, $8671);
    SramWrite(Chip, $8372, $86C8);
    { XgtstmAmpMapTbl for REG_IBX_UP_SHIFT_L }
    SramWrite(Chip, $8401, $86C8);
    SramWrite(Chip, $8403, $86DA);
    SramWriteW0w1(Chip, $8406, $1800, $1000);
    SramWriteW0w1(Chip, $8408, $1800, $1000);
    SramWriteW0w1(Chip, $840A, $1800, $1000);
    SramWriteW0w1(Chip, $840C, $1800, $1000);
    SramWriteW0w1(Chip, $840E, $1800, $1000);
    SramWriteW0w1(Chip, $8410, $1800, $1000);
    SramWriteW0w1(Chip, $8412, $1800, $1000);
    SramWriteW0w1(Chip, $8414, $1800, $1000);
    SramWriteW0w1(Chip, $8416, $1800, $1000);

    { Cable Test Patch }
    SramWrite(Chip, $82BD, $1F40);

    { Thermal sensor parameters }
    OcpRegW0w1(Chip, $BFB4, $07FF, $0328);
    OcpRegWrite(Chip, $BFB6, $3E14);

    { spdchg_gtx_shape_100M }
    OcpRegWrite(Chip, OcpSramAddr, $81C4);
    OcpRegWrite(Chip, OcpSramData, $003B);
    OcpRegWrite(Chip, OcpSramData, $0086);
    OcpRegWrite(Chip, OcpSramData, $00B7);
    OcpRegWrite(Chip, OcpSramData, $00DB);
    OcpRegWrite(Chip, OcpSramData, $00FE);
    OcpRegWrite(Chip, OcpSramData, $00FE);
    OcpRegWrite(Chip, OcpSramData, $00FE);
    OcpRegWrite(Chip, OcpSramData, $00FE);
    OcpRegWrite(Chip, OcpSramData, $00C3);
    OcpRegWrite(Chip, OcpSramData, $0078);
    OcpRegWrite(Chip, OcpSramData, $0047);
    OcpRegWrite(Chip, OcpSramData, $0023);

    { LsbmskParameters; RL6961_lsbmsk_parameter_250207 }
    Sram2Write(Chip, $88D7, $01A0);
    Sram2Write(Chip, $88D9, $01A0);
    Sram2Write(Chip, $8FFA, $002A);

    Sram2Write(Chip, $8FEE, $FFDF);
    Sram2Write(Chip, $8FF0, $FFFF);
    Sram2Write(Chip, $8FF2, $0A4A);
    Sram2Write(Chip, $8FF4, $AA5A);
    Sram2Write(Chip, $8FF6, $0A4A);
    Sram2Write(Chip, $8FF8, $AA5A);

    Sram2WriteW0w1(Chip, $88D5, $FF00, $0200);
  end;
  end;

  if RtlPhyPatchRequest(Chip, True, True) <> 0 then
    Exit;

  OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl4, EeeSpdwnEn);

  OcpRegW0w1(Chip, OcpDownSpeed, EnEee100 or EnEee1000, En10mClkdiv);

  Chip^.UpsInfo.TenMegabitClockDivide := True;
  Chip^.UpsInfo.EeePllOff100 := False;
  Chip^.UpsInfo.EeePllOffGiga := False;

  OcpRegSetBits(Chip, OcpPowerCfg, EeeClkdivEn);
  Chip^.UpsInfo.EeeClockDivide := True;

  RtlPhyPatchRequest(Chip, False, True);

  RtlGreenEn(Chip, TestFlag(Chip, FlagGreenEthernet));

  OcpRegClearBits(Chip, $A428, (1 shl 9));
  OcpRegClearBits(Chip, $A5EA, (1 shl 0) or (1 shl 1));
  Chip^.UpsInfo.LiteMode := 0;

  if Chip^.EeeEnabled then
    RtlEeeEnable(Chip, True);

  R8153AldpsEn(Chip, True);
  R8152bEnableFc(Chip);

  SetFlag(Chip, FlagPhyReset);
end;

{ r8159_wait_backup_restore: poll_timeout_us(read USB_GPHY_CTRL,
  BACKUP_RESTRORE set, 200 us, 20000 us). }
function R8159WaitBackupRestore(Chip: PR8152): LongInt;
var
  Value: LongWord;
  Expired: Boolean;
  Start: QWord;
begin
  Value := OcpReadWord(Chip, McuTypeUsb, UsbMisc0);
  if (Value and PcutStatus) = 0 then
    Exit(0);
  Start := ChipMicroseconds(Chip);
  repeat
    Expired := ChipMicroseconds(Chip) - Start > 20000;
    Value := OcpReadWord(Chip, McuTypeUsb, UsbGphyCtrl);
    if (Value and BackupRestrore) <> 0 then
      Exit(0);
    if Expired then
      Exit(ErrorTimedOut);
    ChipSleepRange(Chip, (200 shr 2) + 1, 200);
  until False;
end;

procedure R8156Init(Chip: PR8152);
var
  Value: LongWord;
  Data: Word;
  Index: LongInt;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;

  if Chip^.Version in [RtlVer16, RtlVer17] then
  begin
    OcpByteSetBits(Chip, McuTypeUsb, $CFFE, (1 shl 3));
    OcpByteClearBits(Chip, McuTypeUsb, $D3CA, (1 shl 0));
  end;

  OcpByteClearBits(Chip, McuTypeUsb, UsbEcmOp, EnAllSpeed);

  if Chip^.Version < RtlVer16 then
    OcpWriteWord(Chip, McuTypeUsb, UsbSpeedOption, 0);

  OcpWordSetBits(Chip, McuTypeUsb, UsbEcmOption, BypassMacReset);

  if (Chip^.Version >= RtlVer12) and (Chip^.Version <= RtlVer15) then
    OcpWordSetBits(Chip, McuTypeUsb, UsbU2p3Ctrl, RxDetect8);

  R8153bU1u2en(Chip, False);

  case Chip^.Version of
    RtlVer13, RtlVer15, RtlVer16, RtlVer17:
    begin
    R8156bWaitLoadingFlash(Chip);
    end;
  end;

  for Index := 0 to 499 do
  begin
    if (OcpReadWord(Chip, McuTypePla, PlaBootCtrl) and AutoloadDone) <> 0 then
      Break;
    ChipSleepMilliseconds(Chip, 20);
    if TestFlag(Chip, FlagInaccessible) then
      Exit;
  end;

  if (Chip^.Version = RtlVer17) and (R8159WaitBackupRestore(Chip) <> 0) then
  begin
    RtlSetInaccessible(Chip);
    ChipLog(Chip, 'init failed, backup-restore timed out', 0);
    Exit;
  end;

  Data := R8153PhyStatus(Chip, 0);
  if Data = PhyStatExtInit then
  begin
    OcpRegClearBits(Chip, $A468, (1 shl 3) or (1 shl 1));
    if Chip^.Version >= RtlVer12 then
      OcpRegClearBits(Chip, $A466, (1 shl 0));
  end;

  Data := R8152MdioRead(Chip, MiiBmcr);
  if (Data and BmcrPowerDown) <> 0 then
  begin
    Data := Data and (not BmcrPowerDown);
    R8152MdioWrite(Chip, MiiBmcr, Data);
  end;

  Data := R8153PhyStatus(Chip, PhyStatLanOn);

  if Chip^.Version >= RtlVer16 then
    R8157U2p3en(Chip, False)
  else
    R8153U2p3en(Chip, False);

  { MSC timer = $FFF * 8ms = 32760 ms }
  OcpWriteWord(Chip, McuTypeUsb, UsbMscTimer, $0FFF);

  { U1/U2/L1 idle timer. 500 us }
  OcpWriteWord(Chip, McuTypeUsb, UsbU1u2Timer, 500);

  if Chip^.Version >= RtlVer16 then
    R8157PowerCutEn(Chip, False)
  else
    R8153bPowerCutEn(Chip, False);

  R8156UpsEn(Chip, False);
  R8153QueueWake(Chip, False);
  RtlRuntimeSuspendEnable(Chip, False);

  if Chip^.UsbSpeed >= UsbSpeedSuperValue then
    R8153bU1u2en(Chip, True);

  if Assigned(Chip^.Host.EnableLpm) then
    Chip^.Host.EnableLpm(Chip^.Host.Context);

  if (Chip^.Version >= RtlVer12) and (Chip^.Version <= RtlVer15) then
  begin
    OcpWordClearBits(Chip, McuTypePla, PlaRcr, SlotEn);

    OcpWordSetBits(Chip, McuTypePla, PlaCpcr, FlowCtrlEn);

    { enable fc timer and set timer to 600 ms. }
    OcpWriteWord(Chip, McuTypeUsb, UsbFcTimer, CtrlTimerEn or (600 div 8));

    Value := OcpReadWord(Chip, McuTypeUsb, UsbFwCtrl);
    if (OcpReadWord(Chip, McuTypePla, PlaPolGpioCtrl) and DackDetEn) = 0 then
      Value := Value or (FlowCtrlPatch2);
    Value := Value and (not AutoSpeedup);
    OcpWriteWord(Chip, McuTypeUsb, UsbFwCtrl, Value);

    OcpWordSetBits(Chip, McuTypeUsb, UsbFwTask, FcPatchTask);
  end;

  R8156MacClkSpd(Chip, True);

  if Chip^.Version < RtlVer16 then
    OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl3, PlaMcuSpdwnEn);

  Value := OcpReadWord(Chip, McuTypePla, PlaExtraStatus);
  if (Rtl8152GetSpeed(Chip) and SpeedLinkStatus) <> 0 then
    Value := Value or (CurLinkOk)
  else
    Value := Value and (not CurLinkOk);
  Value := Value or (PollLinkChg);
  OcpWriteWord(Chip, McuTypePla, PlaExtraStatus, Value);

  SetFlag(Chip, FlagGreenEthernet);

  { RX aggregation, the 16-byte RX descriptor; bit 11 is the RTL8159's,
    meaning unknown. }
  if Chip^.Version = RtlVer17 then
    OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl,
        RxAggDisable or RxDesc16b or (1 shl 11))
  else if Chip^.Version = RtlVer16 then
    OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl, RxAggDisable or RxDesc16b)
  else
    OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl, RxAggDisable or RxZeroEn);

  if Chip^.Version < RtlVer12 then
    OcpByteSetBits(Chip, McuTypeUsb, UsbBmuConfig, ActOdma);

  if Chip^.Version >= RtlVer16 then
  begin
    { Disable Rx Zero Len }
    RtlBmuClearBits(Chip, $2300, (1 shl 3));
    { TX descriptor Signature }
    OcpByteClearBits(Chip, McuTypeUsb, $D4AE, (1 shl 1));
  end;

  R8156MdioForceMode(Chip);
  RtlTallyReset(Chip);

  Chip^.Coalesce := 15000;  { 15 us }
end;


end.
