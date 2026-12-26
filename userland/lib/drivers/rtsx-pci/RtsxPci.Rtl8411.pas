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
  The RTL8411, RTL8411B and RTL8402 (Linux 7.3.7's drivers/misc/
  cardreader/rtl8411.c): their pcr_ops and init_params. Two slots
  sharing one power switch (BPP), so the card detect is deglitched
  (rtl8411_cd_deglitch: with both a card in each, the power is let on
  a little to see which one answers); the SSC's divider N is 4/5 of the
  clock (rtl8411_conv_clk_and_div_n). The RTL8411B in its QFN48 package
  has its own pull-control tables.
}
unit RtsxPci.Rtl8411;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rtl8411InitParams(Pcr: TRtsxPcr);
procedure Rtl8411bInitParams(Pcr: TRtsxPcr);
procedure Rtl8402InitParams(Pcr: TRtsxPcr);

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers;

function Rtl8411GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(SysVer, Value);
  Result := Value and $0F;
end;

function Rtl8411bIsQfn48(Pcr: TRtsxPcr): Boolean;
var
  Value: Byte;
begin
  Value := 0;
  Pcr.ReadRegister(Rtl8411bPackageMode, Value);
  Result := (Value and $2) <> 0;
end;

procedure Rtl8411FetchVendorSettings(Pcr: TRtsxPcr);
var
  Reg1: LongWord;
  Reg3: Byte;
begin
  Reg1 := 0;
  Reg3 := 0;
  Pcr.ReadConfigDword(PcrSettingReg1, Reg1);
  if not RtsxVendorSettingValid(Reg1) then
    Exit;
  Pcr.AspmEn := RtsxRegToAspm(Reg1);
  Pcr.Sd30DriveSel1v8 := MapSdDrive(RtsxRegToSd30DriveSel1v8(Reg1));
  Pcr.CardDriveSelect := Pcr.CardDriveSelect and $3F;
  Pcr.CardDriveSelect := Pcr.CardDriveSelect or RtsxRegToCardDriveSel(Reg1);
  Pcr.ReadConfigByte(PcrSettingReg3, Reg3);
  Pcr.Sd30DriveSel3v3 := Rtl8411RegToSd30DriveSel3v3(Reg3);
end;

procedure Rtl8411bFetchVendorSettings(Pcr: TRtsxPcr);
var
  Reg: LongWord;
begin
  Reg := 0;
  Pcr.ReadConfigDword(PcrSettingReg1, Reg);
  if not RtsxVendorSettingValid(Reg) then
    Exit;
  Pcr.AspmEn := RtsxRegToAspm(Reg);
  Pcr.Sd30DriveSel1v8 := MapSdDrive(RtsxRegToSd30DriveSel1v8(Reg));
  Pcr.Sd30DriveSel3v3 := MapSdDrive(Rtl8411bRegToSd30DriveSel3v3(Reg));
end;

procedure Rtl8411ForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  Pcr.WriteRegister(Fpdctl, $07, $07);
end;

function Rtl8411ExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, Sd30DriveSel, $FF, Pcr.Sd30DriveSel3v3);
  Pcr.AddCmd(WriteRegCmd, CdPadCtl, CdDisableMask or CdAutoDisable, CdEnable);
  Result := Pcr.SendCmd(100);
end;

function Rtl8411bExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.InitCmd;
  if Rtl8411bIsQfn48(Pcr) then
    Pcr.AddCmd(WriteRegCmd, CardPullCtl3, $FF, $F5);
  Pcr.AddCmd(WriteRegCmd, Sd30DriveSel, $FF, Pcr.Sd30DriveSel3v3);
  Pcr.AddCmd(WriteRegCmd, CdPadCtl, CdDisableMask or CdAutoDisable, CdEnable);
  Pcr.AddCmd(WriteRegCmd, FuncForceCtl, $06, $00);
  Result := Pcr.SendCmd(100);
end;

function Rtl8411TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardGpio, $01, $00);
end;

function Rtl8411TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardGpio, $01, $01);
end;

function Rtl8411EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardAutoBlink, $FF, $0D);
end;

function Rtl8411DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardAutoBlink, $08, $00);
end;

function Rtl8411CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, BppPowerMask, BppPower5PercentOn);
  Pcr.AddCmd(WriteRegCmd, LdoCtl, BppLdoPowb, BppLdoSuspend);
  Result := Pcr.SendCmd(100);
  if Result < 0 then
    Exit;
  { To avoid too large in-rush current. }
  Pcr.Delay(150);
  Result := Pcr.WriteRegister(CardPwrCtl, BppPowerMask, BppPower10PercentOn);
  if Result < 0 then
    Exit;
  Pcr.Delay(150);
  Result := Pcr.WriteRegister(CardPwrCtl, BppPowerMask, BppPower15PercentOn);
  if Result < 0 then
    Exit;
  Pcr.Delay(150);
  Result := Pcr.WriteRegister(CardPwrCtl, BppPowerMask, BppPowerOn);
  if Result < 0 then
    Exit;
  Result := Pcr.WriteRegister(LdoCtl, BppLdoPowb, BppLdoOn);
end;

function Rtl8411CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Result := Pcr.WriteRegister(CardPwrCtl, BppPowerMask, BppPowerOff);
  if Result < 0 then
    Exit;
  Result := Pcr.WriteRegister(LdoCtl, BppLdoPowb, BppLdoSuspend);
end;

function Rtl8411DoSwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte; BppTuned18Shift: LongInt;
  BppAsic1v8: LongInt): LongInt;
var
  Mask, Value: Byte;
begin
  Mask := Byte((BppRegTuned18 shl BppTuned18Shift) or BppPadMask);
  if Voltage = Output3v3 then
  begin
    Result := Pcr.WriteRegister(Sd30DriveSel, $07, Pcr.Sd30DriveSel3v3);
    if Result < 0 then
      Exit;
    Value := Byte((BppAsic3v3 shl BppTuned18Shift) or BppPad3v3);
  end
  else if Voltage = Output1v8 then
  begin
    Result := Pcr.WriteRegister(Sd30DriveSel, $07, Pcr.Sd30DriveSel1v8);
    if Result < 0 then
      Exit;
    Value := Byte((BppAsic1v8 shl BppTuned18Shift) or BppPad1v8);
  end
  else
    Exit(-ErrorInvalidArgument);
  Result := Pcr.WriteRegister(LdoCtl, Mask, Value);
end;

function Rtl8411SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  Result := Rtl8411DoSwitchOutputVoltage(Pcr, Voltage, BppTuned18Shift8411, BppAsic1v8);
end;

function Rtl8402SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  Result := Rtl8411DoSwitchOutputVoltage(Pcr, Voltage, BppTuned18Shift8402, BppAsic2v0);
end;

function Rtl8411CdDeglitch(Pcr: TRtsxPcr): LongWord;
var
  Present: LongWord;
begin
  Present := Pcr.ReadL(RtsxBipr);
  Present := Present and CardExist;
  if Present = 0 then
  begin
    { Enable card CD. }
    Pcr.WriteRegister(CdPadCtl, CdDisableMask, CdEnable);
    { Enable card interrupt. }
    Pcr.WriteRegister(EfuseContent, $E0, $00);
    Exit(0);
  end;
  { hweight32(card_exist) > 1. }
  if PopCnt(Present) > 1 then
  begin
    Pcr.WriteRegister(CardPwrCtl, BppPowerMask, BppPower5PercentOn);
    Pcr.Delay(100000);
    Present := Pcr.ReadL(RtsxBipr);
    if (Present and MsExist) <> 0 then
      Present := MsExist
    else if (Present and SdExist) <> 0 then
      Present := SdExist
    else
      Present := 0;
    Pcr.WriteRegister(CardPwrCtl, BppPowerMask, BppPowerOff);
  end;
  if (Present and MsExist) <> 0 then
  begin
    { Disable SD interrupt. }
    Pcr.WriteRegister(EfuseContent, $E0, $40);
    Pcr.WriteRegister(CdPadCtl, CdDisableMask, MsCdEnOnly);
  end
  else if (Present and SdExist) <> 0 then
  begin
    { Disable MS interrupt. }
    Pcr.WriteRegister(EfuseContent, $E0, $80);
    Pcr.WriteRegister(CdPadCtl, CdDisableMask, SdCdEnOnly);
  end;
  Result := Present;
end;

function Rtl8411ConvClkAndDivN(Input, Direction: LongInt): LongInt;
begin
  if Direction = ClkToDivN then
    Result := Input * 4 div 5 - 2
  else
    Result := (Input + 2) * 5 div 4;
end;

const
  Rtl8411SdPullCtlEnableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $AA,
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $A9,
    (LongWord(CardPullCtl4) shl 16) or $09,
    (LongWord(CardPullCtl5) shl 16) or $09,
    (LongWord(CardPullCtl6) shl 16) or $04,
    0);
  Rtl8411SdPullCtlDisableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $65,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $95,
    (LongWord(CardPullCtl4) shl 16) or $09,
    (LongWord(CardPullCtl5) shl 16) or $05,
    (LongWord(CardPullCtl6) shl 16) or $04,
    0);
  Rtl8411MsPullCtlEnableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $65,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $95,
    (LongWord(CardPullCtl4) shl 16) or $05,
    (LongWord(CardPullCtl5) shl 16) or $05,
    (LongWord(CardPullCtl6) shl 16) or $04,
    0);
  Rtl8411MsPullCtlDisableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $65,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $95,
    (LongWord(CardPullCtl4) shl 16) or $09,
    (LongWord(CardPullCtl5) shl 16) or $05,
    (LongWord(CardPullCtl6) shl 16) or $04,
    0);
  Rtl8411bQfn64SdPullCtlEnableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $AA,
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $09 or $D0,
    (LongWord(CardPullCtl4) shl 16) or $09 or $50,
    (LongWord(CardPullCtl5) shl 16) or $05 or $50,
    (LongWord(CardPullCtl6) shl 16) or $04 or $11,
    0);
  Rtl8411bQfn48SdPullCtlEnableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $69 or $90,
    (LongWord(CardPullCtl6) shl 16) or $08 or $11,
    0);
  Rtl8411bQfn64SdPullCtlDisableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $65,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $05 or $D0,
    (LongWord(CardPullCtl4) shl 16) or $09 or $50,
    (LongWord(CardPullCtl5) shl 16) or $05 or $50,
    (LongWord(CardPullCtl6) shl 16) or $04 or $11,
    0);
  Rtl8411bQfn48SdPullCtlDisableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $65 or $90,
    (LongWord(CardPullCtl6) shl 16) or $04 or $11,
    0);
  Rtl8411bQfn64MsPullCtlEnableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $65,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $05 or $D0,
    (LongWord(CardPullCtl4) shl 16) or $05 or $50,
    (LongWord(CardPullCtl5) shl 16) or $05 or $50,
    (LongWord(CardPullCtl6) shl 16) or $04 or $11,
    0);
  Rtl8411bQfn48MsPullCtlEnableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $65 or $90,
    (LongWord(CardPullCtl6) shl 16) or $04 or $11,
    0);
  Rtl8411bQfn64MsPullCtlDisableTbl: array[0..6] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $65,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $05 or $D0,
    (LongWord(CardPullCtl4) shl 16) or $09 or $50,
    (LongWord(CardPullCtl5) shl 16) or $05 or $50,
    (LongWord(CardPullCtl6) shl 16) or $04 or $11,
    0);
  Rtl8411bQfn48MsPullCtlDisableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $65 or $90,
    (LongWord(CardPullCtl6) shl 16) or $04 or $11,
    0);

procedure Rtl8411CommonOps(Pcr: TRtsxPcr);
begin
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.FetchVendorSettings := @Rtl8411FetchVendorSettings;
  Pcr.Ops.ExtraInitHw := @Rtl8411ExtraInitHw;
  Pcr.Ops.TurnOnLed := @Rtl8411TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rtl8411TurnOffLed;
  Pcr.Ops.EnableAutoBlink := @Rtl8411EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rtl8411DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rtl8411CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rtl8411CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rtl8411SwitchOutputVoltage;
  Pcr.Ops.CdDeglitch := @Rtl8411CdDeglitch;
  Pcr.Ops.ConvClkAndDivN := @Rtl8411ConvClkAndDivN;
  Pcr.Ops.ForcePowerDown := @Rtl8411ForcePowerDown;
end;

procedure Rtl8411InitCommonParams(Pcr: TRtsxPcr);
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Pcr.NumSlots := 2;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := Rtl8411CardDriveDefault;
  Pcr.Sd30DriveSel1v8 := DriverTypeB;
  Pcr.Sd30DriveSel3v3 := DriverTypeD;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeCfg;
  Pcr.TxInitialPhase := SetClockPhase(23, 7, 14);
  Pcr.RxInitialPhase := SetClockPhase(4, 3, 10);
  Pcr.IcVersion := Rtl8411GetIcVersion(Pcr);
end;

procedure Rtl8411InitParams(Pcr: TRtsxPcr);
begin
  Rtl8411InitCommonParams(Pcr);
  { rtl8411_pcr_ops. }
  Rtl8411CommonOps(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rtl8411SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rtl8411SdPullCtlDisableTbl[0];
  Pcr.MsPullCtlEnableTbl := @Rtl8411MsPullCtlEnableTbl[0];
  Pcr.MsPullCtlDisableTbl := @Rtl8411MsPullCtlDisableTbl[0];
end;

procedure Rtl8411bInitParams(Pcr: TRtsxPcr);
begin
  Rtl8411InitCommonParams(Pcr);
  { rtl8411b_pcr_ops. }
  Rtl8411CommonOps(Pcr);
  Pcr.Ops.FetchVendorSettings := @Rtl8411bFetchVendorSettings;
  Pcr.Ops.ExtraInitHw := @Rtl8411bExtraInitHw;
  if Rtl8411bIsQfn48(Pcr) then
  begin
    Pcr.SdPullCtlEnableTbl := @Rtl8411bQfn48SdPullCtlEnableTbl[0];
    Pcr.SdPullCtlDisableTbl := @Rtl8411bQfn48SdPullCtlDisableTbl[0];
    Pcr.MsPullCtlEnableTbl := @Rtl8411bQfn48MsPullCtlEnableTbl[0];
    Pcr.MsPullCtlDisableTbl := @Rtl8411bQfn48MsPullCtlDisableTbl[0];
  end
  else
  begin
    Pcr.SdPullCtlEnableTbl := @Rtl8411bQfn64SdPullCtlEnableTbl[0];
    Pcr.SdPullCtlDisableTbl := @Rtl8411bQfn64SdPullCtlDisableTbl[0];
    Pcr.MsPullCtlEnableTbl := @Rtl8411bQfn64MsPullCtlEnableTbl[0];
    Pcr.MsPullCtlDisableTbl := @Rtl8411bQfn64MsPullCtlDisableTbl[0];
  end;
end;

procedure Rtl8402InitParams(Pcr: TRtsxPcr);
begin
  Rtl8411InitCommonParams(Pcr);
  { rtl8402_pcr_ops. }
  Rtl8411CommonOps(Pcr);
  Pcr.Ops.SwitchOutputVoltage := @Rtl8402SwitchOutputVoltage;
  Pcr.SdPullCtlEnableTbl := @Rtl8411SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rtl8411SdPullCtlDisableTbl[0];
  Pcr.MsPullCtlEnableTbl := @Rtl8411MsPullCtlEnableTbl[0];
  Pcr.MsPullCtlDisableTbl := @Rtl8411MsPullCtlDisableTbl[0];
end;

end.
