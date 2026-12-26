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
  The RTS5209 (Linux 7.3.7's drivers/misc/cardreader/rts5209.c): its
  pcr_ops and init_params. Two slots (SD and Memory Stick), the IC
  version in MMIO byte 0x1C, the vendor settings in configuration
  registers 0x724 and 0x814 (PCR_SETTING_REG1, _REG2).
}
unit RtsxPci.Rts5209;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5209InitParams(Pcr: TRtsxPcr);

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers;

function Rts5209GetIcVersion(Pcr: TRtsxPcr): Byte;
begin
  Result := Pcr.ReadB($1C) and $0F;
end;

procedure Rts5209FetchVendorSettings(Pcr: TRtsxPcr);
var
  Reg: LongWord;
begin
  Pcr.ReadConfigDword(PcrSettingReg1, Reg);
  if Rts5209VendorSetting1Valid(Reg) then
  begin
    if Rts5209RegCheckMsPmos(Reg) then
      Pcr.Flags := Pcr.Flags or PcrMsPmos;
    Pcr.AspmEn := Rts5209RegToAspm(Reg);
  end;
  Pcr.ReadConfigDword(PcrSettingReg2, Reg);
  if Rts5209VendorSetting2Valid(Reg) then
  begin
    Pcr.Sd30DriveSel1v8 := Rts5209RegToSd30DriveSel1v8(Reg);
    Pcr.Sd30DriveSel3v3 := Rts5209RegToSd30DriveSel3v3(Reg);
    Pcr.CardDriveSelect := Rts5209RegToCardDriveSel(Reg);
  end;
end;

procedure Rts5209ForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  Pcr.WriteRegister(Fpdctl, $07, $07);
end;

function Rts5209ExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.InitCmd;
  { Turn off LED. }
  Pcr.AddCmd(WriteRegCmd, CardGpio, $FF, $03);
  { Reset ASPM state to default value. }
  Pcr.AddCmd(WriteRegCmd, AspmForceCtl, $3F, 0);
  { Force CLKREQ# PIN to drive 0 to request clock. }
  Pcr.AddCmd(WriteRegCmd, Petxcfg, $08, $08);
  { Configure GPIO as output. }
  Pcr.AddCmd(WriteRegCmd, CardGpioDir, $FF, $03);
  { Configure driving. }
  Pcr.AddCmd(WriteRegCmd, Sd30DriveSel, $FF, Pcr.Sd30DriveSel3v3);
  Result := Pcr.SendCmd(100);
end;

function Rts5209OptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WritePhyRegister($00, $B966);
end;

function Rts5209TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardGpio, $01, $00);
end;

function Rts5209TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardGpio, $01, $01);
end;

function Rts5209EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardAutoBlink, $FF, $0D);
end;

function Rts5209DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(CardAutoBlink, $08, $00);
end;

function Rts5209CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
var
  PowerMask, PartialPowerOn, PowerOn: Byte;
begin
  PowerMask := SdPowerMask;
  PartialPowerOn := SdPartialPowerOn;
  PowerOn := SdPowerOn;
  if ((Pcr.Flags and PcrMsPmos) <> 0) and (Card = RtsxMsCard) then
  begin
    PowerMask := MsPowerMask;
    PartialPowerOn := MsPartialPowerOn;
    PowerOn := MsPowerOn;
  end;
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, PowerMask, PartialPowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $04);
  Result := Pcr.SendCmd(100);
  if Result < 0 then
    Exit;
  { To avoid too large in-rush current. }
  Pcr.Delay(150);
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, PowerMask, PowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $00);
  Result := Pcr.SendCmd(100);
end;

function Rts5209CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
var
  PowerMask, PowerOff: Byte;
begin
  PowerMask := SdPowerMask;
  PowerOff := SdPowerOff;
  if ((Pcr.Flags and PcrMsPmos) <> 0) and (Card = RtsxMsCard) then
  begin
    PowerMask := MsPowerMask;
    PowerOff := MsPowerOff;
  end;
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, PowerMask or PmosStrgMask, PowerOff or PmosStrg400ma);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $06);
  Result := Pcr.SendCmd(100);
end;

function Rts5209SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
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
  Rts5209SdPullCtlEnableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $AA,
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    0);
  Rts5209SdPullCtlDisableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $55,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    0);
  Rts5209MsPullCtlEnableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl4) shl 16) or $55,
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);
  Rts5209MsPullCtlDisableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl4) shl 16) or $55,
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);

procedure Rts5209InitParams(Pcr: TRtsxPcr);
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104 or ExtraCapsMmc8bit;
  Pcr.NumSlots := 2;
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.FetchVendorSettings := @Rts5209FetchVendorSettings;
  Pcr.Ops.ExtraInitHw := @Rts5209ExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts5209OptimizePhy;
  Pcr.Ops.TurnOnLed := @Rts5209TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rts5209TurnOffLed;
  Pcr.Ops.EnableAutoBlink := @Rts5209EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rts5209DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rts5209CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rts5209CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rts5209SwitchOutputVoltage;
  Pcr.Ops.ForcePowerDown := @Rts5209ForcePowerDown;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := Rts5209CardDriveDefault;
  Pcr.Sd30DriveSel1v8 := DriverTypeB;
  Pcr.Sd30DriveSel3v3 := DriverTypeD;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeCfg;
  Pcr.TxInitialPhase := SetClockPhase(27, 27, 16);
  Pcr.RxInitialPhase := SetClockPhase(24, 6, 5);
  Pcr.IcVersion := Rts5209GetIcVersion(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rts5209SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rts5209SdPullCtlDisableTbl[0];
  Pcr.MsPullCtlEnableTbl := @Rts5209MsPullCtlEnableTbl[0];
  Pcr.MsPullCtlDisableTbl := @Rts5209MsPullCtlDisableTbl[0];
end;

end.
