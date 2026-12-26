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
  The RTS5229 (Linux 7.3.7's drivers/misc/cardreader/rts5229.c): its
  pcr_ops and init_params. Two slots; the IC version in
  DUMMY_REG_RESET_0; version C has its own SD pull-control tables.
}
unit RtsxPci.Rts5229;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5229InitParams(Pcr: TRtsxPcr);

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers;

function Rts5229GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(DummyRegReset0, Value);
  Result := Value and $0F;
end;

procedure Rts5229FetchVendorSettings(Pcr: TRtsxPcr);
var
  Reg: LongWord;
begin
  Pcr.ReadConfigDword(PcrSettingReg1, Reg);
  if not RtsxVendorSettingValid(Reg) then
    Exit;
  Pcr.AspmEn := RtsxRegToAspm(Reg);
  Pcr.Sd30DriveSel1v8 := MapSdDrive(RtsxRegToSd30DriveSel1v8(Reg));
  Pcr.CardDriveSelect := Pcr.CardDriveSelect and $3F;
  Pcr.CardDriveSelect := Pcr.CardDriveSelect or RtsxRegToCardDriveSel(Reg);
  Pcr.ReadConfigDword(PcrSettingReg2, Reg);
  Pcr.Sd30DriveSel3v3 := MapSdDrive(RtsxRegToSd30DriveSel3v3(Reg));
end;

procedure Rts5229ForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  Pcr.WriteRegister(Fpdctl, $03, $03);
end;

function Rts5229ExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.InitCmd;
  { Configure GPIO as output. }
  Pcr.AddCmd(WriteRegCmd, GpioCtl, $02, $02);
  { Reset ASPM state to default value. }
  Pcr.AddCmd(WriteRegCmd, AspmForceCtl, $3F, 0);
  { Force CLKREQ# PIN to drive 0 to request clock. }
  Pcr.AddCmd(WriteRegCmd, Petxcfg, $08, $08);
  { Switch LDO3318 source from DV33 to card_3v3. }
  Pcr.AddCmd(WriteRegCmd, LdoPwrSel, $03, $00);
  Pcr.AddCmd(WriteRegCmd, LdoPwrSel, $03, $01);
  { LED shine disabled, set initial shine cycle period. }
  Pcr.AddCmd(WriteRegCmd, OltLedCtl, $0F, $02);
  { Configure driving. }
  Pcr.AddCmd(WriteRegCmd, Sd30DriveSel, $FF, Pcr.Sd30DriveSel3v3);
  Result := Pcr.SendCmd(100);
end;

function Rts5229OptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  { Optimize RX sensitivity. }
  Result := Pcr.WritePhyRegister($00, $BA42);
end;

function Rts5229TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $02);
end;

function Rts5229TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $00);
end;

function Rts5229EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, $08, $08);
end;

function Rts5229DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, $08, $00);
end;

function Rts5229CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, SdPowerMask, SdPartialPowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $02);
  Result := Pcr.SendCmd(100);
  if Result < 0 then
    Exit;
  { To avoid too large in-rush current. }
  Pcr.Delay(150);
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, SdPowerMask, SdPowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $06);
  Result := Pcr.SendCmd(100);
end;

function Rts5229CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, SdPowerMask or PmosStrgMask, SdPowerOff or PmosStrg400ma);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $00);
  Result := Pcr.SendCmd(100);
end;

function Rts5229SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  if Voltage = Output3v3 then
  begin
    Result := Pcr.WriteRegister(Sd30DriveSel, $07, Pcr.Sd30DriveSel3v3);
    if Result < 0 then
      Exit;
    Result := Pcr.WritePhyRegister($08, $4FC0 or $24);
    if Result < 0 then
      Exit;
  end
  else if Voltage = Output1v8 then
  begin
    Result := Pcr.WriteRegister(Sd30DriveSel, $07, Pcr.Sd30DriveSel1v8);
    if Result < 0 then
      Exit;
    Result := Pcr.WritePhyRegister($08, $4C40 or $24);
    if Result < 0 then
      Exit;
  end
  else
    Exit(-ErrorInvalidArgument);
  Result := 0;
end;

const
  Rts5229SdPullCtlEnableTbl1: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    0);
  Rts5229SdPullCtlEnableTbl2: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $D9,
    0);
  Rts5229SdPullCtlDisableTbl1: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    0);
  Rts5229SdPullCtlDisableTbl2: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $E5,
    0);
  Rts5229MsPullCtlEnableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);
  Rts5229MsPullCtlDisableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);

procedure Rts5229InitParams(Pcr: TRtsxPcr);
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Pcr.NumSlots := 2;
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.FetchVendorSettings := @Rts5229FetchVendorSettings;
  Pcr.Ops.ExtraInitHw := @Rts5229ExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts5229OptimizePhy;
  Pcr.Ops.TurnOnLed := @Rts5229TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rts5229TurnOffLed;
  Pcr.Ops.EnableAutoBlink := @Rts5229EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rts5229DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rts5229CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rts5229CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rts5229SwitchOutputVoltage;
  Pcr.Ops.ForcePowerDown := @Rts5229ForcePowerDown;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := RtsxCardDriveDefault;
  Pcr.Sd30DriveSel1v8 := DriverTypeB;
  Pcr.Sd30DriveSel3v3 := DriverTypeD;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeCfg;
  Pcr.TxInitialPhase := SetClockPhase(27, 27, 15);
  Pcr.RxInitialPhase := SetClockPhase(30, 6, 6);
  Pcr.IcVersion := Rts5229GetIcVersion(Pcr);
  if Pcr.IcVersion = IcVerC then
  begin
    Pcr.SdPullCtlEnableTbl := @Rts5229SdPullCtlEnableTbl2[0];
    Pcr.SdPullCtlDisableTbl := @Rts5229SdPullCtlDisableTbl2[0];
  end
  else
  begin
    Pcr.SdPullCtlEnableTbl := @Rts5229SdPullCtlEnableTbl1[0];
    Pcr.SdPullCtlDisableTbl := @Rts5229SdPullCtlDisableTbl1[0];
  end;
  Pcr.MsPullCtlEnableTbl := @Rts5229MsPullCtlEnableTbl[0];
  Pcr.MsPullCtlDisableTbl := @Rts5229MsPullCtlDisableTbl[0];
end;

end.
