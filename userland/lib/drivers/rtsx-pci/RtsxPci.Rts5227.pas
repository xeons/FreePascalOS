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
  The RTS5227 and RTS522A (Linux 7.3.7's drivers/misc/cardreader/
  rts5227.c): their pcr_ops and init_params. The RTS522A is the RTS5227
  with its own PHY and hardware setup, register-mode ASPM, LTR, L1
  substate power gating and over-current protection.
}
unit RtsxPci.Rts5227;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5227InitParams(Pcr: TRtsxPcr);
procedure Rts522aInitParams(Pcr: TRtsxPcr);

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers;

function Rts5227GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(DummyRegReset0, Value);
  Result := Value and $0F;
end;

type
  TRts5227Driving = array[0..3, 0..2] of Byte;

const
  Rts5227Driving3v3: TRts5227Driving = (
    ($13, $13, $13),
    ($96, $96, $96),
    ($7F, $7F, $7F),
    ($96, $96, $96));
  Rts5227Driving1v8: TRts5227Driving = (
    ($99, $99, $99),
    ($AA, $AA, $AA),
    ($FE, $FE, $FE),
    ($B3, $B3, $B3));

procedure Rts5227FillDriving(Pcr: TRtsxPcr; Voltage: Byte);
var
  DriveSelect: Byte;
begin
  if Voltage = Output3v3 then
  begin
    DriveSelect := Pcr.Sd30DriveSel3v3;
    Pcr.AddCmd(WriteRegCmd, Sd30ClkDriveSel, $FF, Rts5227Driving3v3[DriveSelect, 0]);
    Pcr.AddCmd(WriteRegCmd, Sd30CmdDriveSel, $FF, Rts5227Driving3v3[DriveSelect, 1]);
    Pcr.AddCmd(WriteRegCmd, Sd30DatDriveSel, $FF, Rts5227Driving3v3[DriveSelect, 2]);
  end
  else
  begin
    DriveSelect := Pcr.Sd30DriveSel1v8;
    Pcr.AddCmd(WriteRegCmd, Sd30ClkDriveSel, $FF, Rts5227Driving1v8[DriveSelect, 0]);
    Pcr.AddCmd(WriteRegCmd, Sd30CmdDriveSel, $FF, Rts5227Driving1v8[DriveSelect, 1]);
    Pcr.AddCmd(WriteRegCmd, Sd30DatDriveSel, $FF, Rts5227Driving1v8[DriveSelect, 2]);
  end;
end;

procedure Rts5227FetchVendorSettings(Pcr: TRtsxPcr);
var
  Reg: LongWord;
begin
  Pcr.ReadConfigDword(PcrSettingReg1, Reg);
  if not RtsxVendorSettingValid(Reg) then
    Exit;
  Pcr.AspmEn := RtsxRegToAspm(Reg);
  Pcr.Sd30DriveSel1v8 := RtsxRegToSd30DriveSel1v8(Reg);
  Pcr.CardDriveSelect := Pcr.CardDriveSelect and $3F;
  Pcr.CardDriveSelect := Pcr.CardDriveSelect or RtsxRegToCardDriveSel(Reg);
  Pcr.ReadConfigDword(PcrSettingReg2, Reg);
  if Pcr.DeviceId = $522A then
    Pcr.Rtd3En := RtsxRegToRtd3(Reg);
  if RtsxCheckMmcSupport(Reg) then
    Pcr.ExtraCaps := Pcr.ExtraCaps or ExtraCapsNoMmc;
  Pcr.Sd30DriveSel3v3 := RtsxRegToSd30DriveSel3v3(Reg);
  if RtsxRegCheckReverseSocket(Reg) then
    Pcr.Flags := Pcr.Flags or PcrReverseSocket;
  if RtsxRegCheckCdReverse(Reg) then
    Pcr.Option.SdCdReverseEn := 1;
  if RtsxRegCheckWpReverse(Reg) then
    Pcr.Option.SdWpReverseEn := 1;
end;

procedure Rts5227InitFromCfg(Pcr: TRtsxPcr);
begin
  if Pcr.DeviceId = $522A then
  begin
    if Pcr.CheckDevFlag(AspmL11En or AspmL12En or PmL11En or PmL12En) then
      Pcr.DisableOobsPolling
    else
      Pcr.EnableOobsPolling;
  end;
  if Pcr.Option.LtrEn then
  begin
    if Pcr.Option.LtrEnabled then
      Pcr.SetLtrLatency(Pcr.Option.LtrActiveLatency);
  end;
end;

function Rts5227ExtraInitHw(Pcr: TRtsxPcr): LongInt;
var
  Capability: Word;
begin
  Rts5227InitFromCfg(Pcr);
  Pcr.InitCmd;
  { Configure GPIO as output. }
  Pcr.AddCmd(WriteRegCmd, GpioCtl, $02, $02);
  { Reset ASPM state to default value. }
  Pcr.AddCmd(WriteRegCmd, AspmForceCtl, $3F, 0);
  { Switch LDO3318 source from DV33 to card_3v3. }
  Pcr.AddCmd(WriteRegCmd, LdoPwrSel, $03, $00);
  Pcr.AddCmd(WriteRegCmd, LdoPwrSel, $03, $01);
  { LED shine disabled, set initial shine cycle period. }
  Pcr.AddCmd(WriteRegCmd, OltLedCtl, $0F, $02);
  { Configure LTR. }
  Capability := 0;
  Pcr.PcieCapabilityReadWord(PciExpressDeviceControl2, Capability);
  if (Capability and PciExpressDeviceControl2Ltr) <> 0 then
    Pcr.AddCmd(WriteRegCmd, LtrCtl, $FF, $A3);
  { Configure OBFF. }
  Pcr.AddCmd(WriteRegCmd, ObffCfg, $03, $03);
  { Configure driving. }
  Rts5227FillDriving(Pcr, Output3v3);
  { Configure force_clock_req. }
  if (Pcr.Flags and PcrReverseSocket) <> 0 then
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $30, $30)
  else
  begin
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $20, Byte(Pcr.Option.SdCdReverseEn shl 5));
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $10, Byte(Pcr.Option.SdWpReverseEn shl 4));
  end;
  if Pcr.DeviceId = $522A then
    Pcr.AddCmd(WriteRegCmd, Rts522aAutoloadCfg1, CdResumeEnMask, CdResumeEnMask);
  if Pcr.Rtd3En <> 0 then
  begin
    if Pcr.DeviceId = $522A then
    begin
      Pcr.AddCmd(WriteRegCmd, Rts522aPmCtrl3, $01, $01);
      Pcr.AddCmd(WriteRegCmd, Rts522aPmeForceCtl, $30, $30);
    end
    else
    begin
      Pcr.AddCmd(WriteRegCmd, PmCtrl3, $01, $01);
      Pcr.AddCmd(WriteRegCmd, PmeForceCtl, $FF, $33);
    end;
  end
  else
  begin
    if Pcr.DeviceId = $522A then
    begin
      Pcr.AddCmd(WriteRegCmd, Rts522aPmCtrl3, $01, $00);
      Pcr.AddCmd(WriteRegCmd, Rts522aPmeForceCtl, $30, $20);
    end
    else
    begin
      Pcr.AddCmd(WriteRegCmd, PmeForceCtl, $FF, $30);
      Pcr.AddCmd(WriteRegCmd, PmCtrl3, $01, $00);
    end;
  end;
  if Pcr.Option.ForceClkreq0 then
    Pcr.AddCmd(WriteRegCmd, Petxcfg, ForceClkreqDelinkMask, ForceClkreqLow)
  else
    Pcr.AddCmd(WriteRegCmd, Petxcfg, ForceClkreqDelinkMask, ForceClkreqHigh);
  Pcr.AddCmd(WriteRegCmd, Pcr.RegPmCtrl3, $10, $00);
  Result := Pcr.SendCmd(100);
end;

function Rts5227OptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(PmCtrl3, D3DelinkModeEn, $00);
  if Result < 0 then
    Exit;
  { Optimize RX sensitivity. }
  Result := Pcr.WritePhyRegister($00, $BA42);
end;

function Rts5227TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $02);
end;

function Rts5227TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $00);
end;

function Rts5227EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, $08, $08);
end;

function Rts5227DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, $08, $00);
end;

function Rts5227CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.EnableOcp;
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, SdPowerMask, SdPartialPowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $02);
  Result := Pcr.SendCmd(100);
  if Result < 0 then
    Exit;
  { To avoid too large in-rush current. }
  Pcr.Delay(20000);
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, SdPowerMask, SdPowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $06);
  Pcr.AddCmd(WriteRegCmd, CardOe, SdOutputEn, SdOutputEn);
  Pcr.AddCmd(WriteRegCmd, CardOe, MsOutputEn, MsOutputEn);
  Result := Pcr.SendCmd(100);
end;

function Rts5227CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.DisableOcp;
  Pcr.WriteRegister(CardPwrCtl, SdPowerMask or PmosStrgMask, SdPowerOff or PmosStrg400ma);
  Pcr.WriteRegister(PwrGateCtrl, Ldo3318PwrMask, $00);
  Result := 0;
end;

function Rts5227SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  if Voltage = Output3v3 then
  begin
    Result := Pcr.WritePhyRegister($08, $4FC0 or $24);
    if Result < 0 then
      Exit;
  end
  else if Voltage = Output1v8 then
  begin
    Result := Pcr.WritePhyRegister($11, $3C02);
    if Result < 0 then
      Exit;
    Result := Pcr.WritePhyRegister($08, $4C80 or $24);
    if Result < 0 then
      Exit;
  end
  else
    Exit(-ErrorInvalidArgument);
  { Set pad drive. }
  Pcr.InitCmd;
  Rts5227FillDriving(Pcr, Voltage);
  Result := Pcr.SendCmd(100);
end;

const
  Rts5227SdPullCtlEnableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    0);
  Rts5227SdPullCtlDisableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    0);
  Rts5227MsPullCtlEnableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);
  Rts5227MsPullCtlDisableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);

procedure Rts5227InitParams(Pcr: TRtsxPcr);
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Pcr.NumSlots := 2;
  { rts5227_pcr_ops. }
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.FetchVendorSettings := @Rts5227FetchVendorSettings;
  Pcr.Ops.ExtraInitHw := @Rts5227ExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts5227OptimizePhy;
  Pcr.Ops.TurnOnLed := @Rts5227TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rts5227TurnOffLed;
  Pcr.Ops.EnableAutoBlink := @Rts5227EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rts5227DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rts5227CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rts5227CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rts5227SwitchOutputVoltage;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := RtsxCardDriveDefault;
  Pcr.Sd30DriveSel1v8 := CfgDriverTypeB;
  Pcr.Sd30DriveSel3v3 := CfgDriverTypeB;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeCfg;
  Pcr.TxInitialPhase := SetClockPhase(27, 27, 15);
  Pcr.RxInitialPhase := SetClockPhase(30, 7, 7);
  Pcr.IcVersion := Rts5227GetIcVersion(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rts5227SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rts5227SdPullCtlDisableTbl[0];
  Pcr.MsPullCtlEnableTbl := @Rts5227MsPullCtlEnableTbl[0];
  Pcr.MsPullCtlDisableTbl := @Rts5227MsPullCtlDisableTbl[0];
  Pcr.RegPmCtrl3 := PmCtrl3;
  Pcr.Option.SdCdReverseEn := 0;
  Pcr.Option.SdWpReverseEn := 0;
end;

function Rts522aOptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(Rts522aPmCtrl3, D3DelinkModeEn, $00);
  if Result < 0 then
    Exit;
  if Pcr.IsVersion($522A, IcVerA) then
  begin
    Result := Pcr.WritePhyRegister(PhyRcr2, PhyRcr2Init27s);
    if Result <> 0 then
      Exit;
    Pcr.WritePhyRegister(PhyRcr1, PhyRcr1Init27s);
    Pcr.WritePhyRegister(PhyFld0, PhyFld0Init27s);
    Pcr.WritePhyRegister(PhyFld3, PhyFld3Init27s);
    Pcr.WritePhyRegister(PhyFld4, PhyFld4Init27s);
  end;
  Result := 0;
end;

function Rts522aExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Rts5227ExtraInitHw(Pcr);
  { Power down OCP for power consumption. }
  if Pcr.CardsPresent = 0 then
    Pcr.WriteRegister(Fpdctl, OcPowerDown, OcPowerDown);
  Pcr.WriteRegister(FuncForceCtl, FuncForceUpmeXmtDbg, FuncForceUpmeXmtDbg);
  Pcr.WriteRegister(PclkCtl, $04, $04);
  Pcr.WriteRegister(PmEventDebug, PmeDebug0, PmeDebug0);
  Pcr.WriteRegister(PmClkForceCtl, $FF, $11);
  Result := 0;
end;

function Rts522aSwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  if Voltage = Output3v3 then
  begin
    Result := Pcr.WritePhyRegister($08, $57E4);
    if Result < 0 then
      Exit;
  end
  else if Voltage = Output1v8 then
  begin
    Result := Pcr.WritePhyRegister($11, $3C02);
    if Result < 0 then
      Exit;
    Result := Pcr.WritePhyRegister($08, $54A4);
    if Result < 0 then
      Exit;
  end
  else
    Exit(-ErrorInvalidArgument);
  { Set pad drive. }
  Pcr.InitCmd;
  Rts5227FillDriving(Pcr, Voltage);
  Result := Pcr.SendCmd(100);
end;

procedure Rts522aForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  { Set relink_time to 0. }
  Pcr.WriteRegister(AutoloadCfgBase + 1, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 2, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 3, RelinkTimeMask, 0);
  Pcr.WriteRegister(Rts522aPmCtrl3, D3DelinkModeEn, D3DelinkModeEn);
  if not Runtime then
  begin
    Pcr.WriteRegister(Rts522aAutoloadCfg1, CdResumeEnMask, 0);
    Pcr.WriteRegister(Rts522aPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts522aPmeForceCtl, $30, $20);
  end;
  Pcr.WriteRegister(Fpdctl, AllPowerDown, AllPowerDown);
end;

procedure Rts522aSetL1offCfgSubD0(Pcr: TRtsxPcr; Active: LongInt);
var
  AspmL11, AspmL12: Boolean;
  Value: Byte;
begin
  Value := 0;
  AspmL11 := Pcr.CheckDevFlag(AspmL11En);
  AspmL12 := Pcr.CheckDevFlag(AspmL12En);
  if Active <> 0 then
  begin
    { Run, latency: 60us. }
    if AspmL11 then
      Value := Pcr.Option.LtrL1offSnoozeSspwrgate;
  end
  else
  begin
    { L1off, latency: 300us. }
    if AspmL12 then
      Value := Pcr.Option.LtrL1offSspwrgate;
  end;
  Pcr.SetL1offSub(Value);
end;

procedure Rts522aInitParams(Pcr: TRtsxPcr);
begin
  Rts5227InitParams(Pcr);
  { rts522a_pcr_ops: rts5227's but for the PHY and hardware setup. }
  Pcr.Ops.ExtraInitHw := @Rts522aExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts522aOptimizePhy;
  Pcr.Ops.SwitchOutputVoltage := @Rts522aSwitchOutputVoltage;
  Pcr.Ops.ForcePowerDown := @Rts522aForcePowerDown;
  Pcr.Ops.SetL1offCfgSubD0 := @Rts522aSetL1offCfgSubD0;
  Pcr.AspmMode := AspmModeReg;
  Pcr.TxInitialPhase := SetClockPhase(20, 20, 11);
  Pcr.RegPmCtrl3 := Rts522aPmCtrl3;
  Pcr.Option.DevFlags := LtrL1ssPwrGateEn;
  Pcr.Option.LtrEn := True;
  { Init latency of active, idle, L1OFF to 60us, 300us, 3ms. }
  Pcr.Option.LtrActiveLatency := LtrActiveLatencyDef;
  Pcr.Option.LtrIdleLatency := LtrIdleLatencyDef;
  Pcr.Option.LtrL1offLatency := LtrL1offLatencyDef;
  Pcr.Option.L1SnoozeDelay := L1SnoozeDelayDef;
  Pcr.Option.LtrL1offSspwrgate := $7F;
  Pcr.Option.LtrL1offSnoozeSspwrgate := $78;
  Pcr.Option.OcpEn := True;
  if Pcr.Option.OcpEn then
    Pcr.HwParam.InterruptEn := Pcr.HwParam.InterruptEn or SdOcIntEn;
  Pcr.HwParam.OcpGlitch := SdOcpGlitch10m;
  Pcr.Option.Sd800mAOcpThd := Rts522aOcpThd800;
end;

end.
