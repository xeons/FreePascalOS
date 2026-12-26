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
  The RTS5260 (Linux 7.3.7's drivers/misc/cardreader/rts5260.c): its
  pcr_ops and init_params. Its own card power (the DV331812 regulator),
  over-current protection on both the card supply and the 3.3/1.8 V
  pad supply, a stop_cmd that also resets its DMA, and the L1 power
  saving retention settings.
}
unit RtsxPci.Rts5260;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5260InitParams(Pcr: TRtsxPcr);

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers,
  RtsxPci.Rts5260Registers;

function Rts5260GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(DummyRegReset0, Value);
  Result := Value and IcVersionMask;
end;

type
  TRts5260Driving = array[0..3, 0..2] of Byte;

const
  Rts5260Driving3v3: TRts5260Driving = (
    ($11, $11, $11),
    ($22, $22, $22),
    ($55, $55, $55),
    ($33, $33, $33));
  Rts5260Driving1v8: TRts5260Driving = (
    ($35, $33, $33),
    ($8A, $88, $88),
    ($BD, $BB, $BB),
    ($9B, $99, $99));

procedure Rts5260FillDriving(Pcr: TRtsxPcr; Voltage: Byte);
var
  DriveSelect: Byte;
begin
  if Voltage = Output3v3 then
  begin
    DriveSelect := Pcr.Sd30DriveSel3v3;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5260Driving3v3[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5260Driving3v3[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5260Driving3v3[DriveSelect, 2]);
  end
  else
  begin
    DriveSelect := Pcr.Sd30DriveSel1v8;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5260Driving1v8[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5260Driving1v8[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5260Driving1v8[DriveSelect, 2]);
  end;
end;

procedure Rts5260FetchVendorSettings(Pcr: TRtsxPcr);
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
  if RtsxCheckMmcSupport(Reg) then
    Pcr.ExtraCaps := Pcr.ExtraCaps or ExtraCapsNoMmc;
  Pcr.Sd30DriveSel3v3 := RtsxRegToSd30DriveSel3v3(Reg);
  if RtsxRegCheckReverseSocket(Reg) then
    Pcr.Flags := Pcr.Flags or PcrReverseSocket;
end;

function Rts5260EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineEn);
end;

function Rts5260DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineDisable);
end;

function Rts5260TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(Rts5260RegGpioCtl0, Rts5260RegGpioMask, Rts5260RegGpioOn);
end;

function Rts5260TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(Rts5260RegGpioCtl0, Rts5260RegGpioMask, Rts5260RegGpioOff);
end;

const
  Rts5260SdPullCtlEnableTbl: array[0..4] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $66,
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    (LongWord(CardPullCtl4) shl 16) or $AA,
    0);
  Rts5260SdPullCtlDisableTbl: array[0..4] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $66,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    (LongWord(CardPullCtl4) shl 16) or $55,
    0);
  Rts5260MsPullCtlEnableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl4) shl 16) or $55,
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);
  Rts5260MsPullCtlDisableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl4) shl 16) or $55,
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);

function SdSetSamplePushTimingSd30(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.WriteRegister(SdCfg1, SdModeSelectMask or SdAsyncFifoNotRst, Sd30Mode or SdAsyncFifoNotRst);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, ClkLowFreq);
  Pcr.WriteRegister(CardClkSource, $FF, CrcVarClk0 or Sd30FixClk or SampleVarClk1);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, 0);
  Result := 0;
end;

function Rts5260CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.EnableOcp;
  Pcr.WriteRegister(LdoConfig2, Dv331812Vdd1, Dv331812Vdd1);
  Pcr.WriteRegister(LdoVccCfg0, Rts5260DvccTuneMask, Rts5260Dvcc33);
  Pcr.WriteRegister(LdoVccCfg1, LdoPowSdvdd1Mask, LdoPowSdvdd1On);
  Pcr.WriteRegister(LdoConfig2, Dv331812Poweron, Dv331812Poweron);
  Pcr.Delay(20000);
  if ((Pcr.ExtraCaps and ExtraCapsSdSdr50) <> 0) or ((Pcr.ExtraCaps and ExtraCapsSdSdr104) <> 0) then
    SdSetSamplePushTimingSd30(Pcr);
  { Initialize SD_CFG1 register. }
  Pcr.WriteRegister(SdCfg1, $FF, SdClkDivide128 or Sd20Mode);
  Pcr.WriteRegister(SdSamplePointCtl, $FF, Sd20RxPosEdge);
  Pcr.WriteRegister(SdPushPointCtl, $FF, 0);
  Pcr.WriteRegister(CardStop, SdStop or SdClrErr, SdStop or SdClrErr);
  { Reset SD_CFG3 register. }
  Pcr.WriteRegister(SdCfg3, Sd30ClkEndEn, 0);
  Pcr.WriteRegister(RegSdStopSdclkCfg, Sd30ClkStopCfgEn or Sd30ClkStopCfg1 or Sd30ClkStopCfg0, 0);
  Pcr.WriteRegister(RegPreRwMode, EnInfiniteMode, 0);
  Result := 0;
end;

function Rts5260SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  case Voltage of
    Output3v3:
      begin
        Pcr.WriteRegister(LdoConfig2, Dv331812Vdd1, Dv331812Vdd1);
        Pcr.WriteRegister(LdoDv18Cfg, Dv331812Mask, Dv33181233);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, 0);
      end;
    Output1v8:
      begin
        Pcr.WriteRegister(LdoConfig2, Dv331812Vdd1, Dv331812Vdd1);
        Pcr.WriteRegister(LdoDv18Cfg, Dv331812Mask, Dv33181217);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, SdIoUsing1v8);
      end;
  else
    Exit(-ErrorInvalidArgument);
  end;
  { Set pad drive. }
  Rts5260FillDriving(Pcr, Voltage);
  Result := 0;
end;

procedure Rts5260StopCmd(Pcr: TRtsxPcr);
begin
  Pcr.WriteL(RtsxHcbctlr, StopCmd);
  Pcr.WriteL(RtsxHdbctlr, StopDma);
  Pcr.WriteRegister(Rts5260DmaRstCtl0, Rts5260DmaRst or Rts5260Adma3Rst, Rts5260DmaRst or Rts5260Adma3Rst);
  Pcr.WriteRegister(Rbctl, RbFlush, RbFlush);
end;

procedure Rts5260CardBeforePowerOff(Pcr: TRtsxPcr);
begin
  Rts5260StopCmd(Pcr);
  Rts5260SwitchOutputVoltage(Pcr, Output3v3);
end;

function Rts5260CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Rts5260CardBeforePowerOff(Pcr);
  Pcr.WriteRegister(LdoVccCfg1, LdoPowSdvdd1Mask, LdoPowSdvdd1Off);
  Result := Pcr.WriteRegister(LdoConfig2, Dv331812Poweron, Dv331812Poweroff);
  if Pcr.Option.OcpEn then
    Pcr.DisableOcp;
end;

procedure Rts5260EnableOcp(Pcr: TRtsxPcr);
begin
  Pcr.WriteRegister(RegOcpctl, $FF, SdOcpIntEn or SdDetectEn);
end;

procedure Rts5260DisableOcp(Pcr: TRtsxPcr);
begin
  Pcr.WriteRegister(RegOcpctl, SdOcpIntEn or SdDetectEn, 0);
end;

procedure Rts5260InitOcp(Pcr: TRtsxPcr);
begin
  if Pcr.Option.OcpEn then
  begin
    Pcr.WriteRegister(Rts5260DvccCtrl, Rts5260DvccOcpThdMask, Pcr.Option.Sd800mAOcpThd);
    Pcr.WriteRegister(Rts5260Dv331812Cfg, Rts5260Dv331812OcpThdMask, Rts5260Dv331812OcpThd270);
    Pcr.WriteRegister(RegOcpglitch, SdOcpGlitchMask, Pcr.HwParam.OcpGlitch);
    Pcr.WriteRegister(Rts5260DvccCtrl, Rts5260DvccOcpEn or Rts5260DvccOcpClEn,
      Rts5260DvccOcpEn or Rts5260DvccOcpClEn);
    Pcr.EnableOcp;
  end
  else
    Pcr.WriteRegister(Rts5260DvccCtrl, Rts5260DvccOcpEn or Rts5260DvccOcpClEn, 0);
end;

function Rts5260GetOcpstat(Pcr: TRtsxPcr; out Value: Byte): LongInt;
begin
  Result := Pcr.ReadRegister(RegOcpstat, Value);
end;

function Rts5260GetOcpstat2(Pcr: TRtsxPcr; out Value: Byte): LongInt;
begin
  Result := Pcr.ReadRegister(RegDv3318Ocpstat, Value);
end;

procedure Rts5260ClearOcpstat(Pcr: TRtsxPcr);
var
  Mask, Value: Byte;
begin
  Mask := SdOcpIntClr or SdOcClr;
  Value := SdOcpIntClr or SdOcClr;
  Pcr.WriteRegister(RegOcpctl, Mask, Value);
  Pcr.WriteRegister(RegDv3318Ocpctl, Dv3318OcpIntClr or Dv3318OcpClr, Dv3318OcpIntClr or Dv3318OcpClr);
  Pcr.Delay(10);
  Pcr.WriteRegister(RegOcpctl, Mask, 0);
  Pcr.WriteRegister(RegDv3318Ocpctl, Dv3318OcpIntClr or Dv3318OcpClr, 0);
end;

procedure Rts5260ProcessOcp(Pcr: TRtsxPcr);
var
  Status: Byte;
begin
  if not Pcr.Option.OcpEn then
    Exit;
  Status := 0;
  Pcr.GetOcpstat(Status);
  Pcr.OcpStat := Status;
  Status := 0;
  Rts5260GetOcpstat2(Pcr, Status);
  Pcr.OcpStat2 := Status;
  if ((Pcr.OcpStat and (SdOcNow or SdOcEver)) <> 0) or
    ((Pcr.OcpStat2 and (Dv3318OcpNow or Dv3318OcpEver)) <> 0) then
  begin
    Pcr.CardPowerOff(RtsxSdCard);
    Pcr.WriteRegister(CardOe, SdOutputEn, 0);
    Pcr.ClearOcpstat;
    Pcr.OcpStat := 0;
    Pcr.OcpStat2 := 0;
  end;
end;

function Rts5260InitHw(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, L1subConfig1, AuxClkActiveSelMask, MacCkswDone);
  { Rest L1SUB Config. }
  Pcr.AddCmd(WriteRegCmd, L1subConfig3, $FF, $00);
  Pcr.AddCmd(WriteRegCmd, PmClkForceCtl, ClkPmEn, ClkPmEn);
  Pcr.AddCmd(WriteRegCmd, PwdSuspendEn, $FF, $FF);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, PwrGateEn, PwrGateEn);
  Pcr.AddCmd(WriteRegCmd, RegVref, PwdSuspndEn, PwdSuspndEn);
  Pcr.AddCmd(WriteRegCmd, Rbctl, UAutoDmaEnMask, UAutoDmaDisable);
  if (Pcr.Flags and PcrReverseSocket) <> 0 then
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $B0, $B0)
  else
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $B0, $80);
  Pcr.AddCmd(WriteRegCmd, ObffCfg, ObffEnMask, ObffDisable);
  Result := Pcr.SendCmd(CmdTimeoutDef);
  if Result < 0 then
    Exit;
  Pcr.InitOcp;
  Result := 0;
end;

procedure Rts5260PwrSavingSetting(Pcr: TRtsxPcr);
var
  LssL11, LssL12: Boolean;
begin
  LssL11 := Pcr.CheckDevFlag(AspmL11En) or Pcr.CheckDevFlag(PmL11En);
  LssL12 := Pcr.CheckDevFlag(AspmL12En) or Pcr.CheckDevFlag(PmL12En);
  Pcr.WriteRegister(AspmForceCtl, $FF, 0);
  if LssL12 then
  begin
    Pcr.WriteRegister(PwrGlobalCtrl, $FF, PcieL12En);
    Pcr.WriteRegister(Rts5260DvccCtrl, Rts5260DvccOcpEn or Rts5260DvccOcpClEn,
      Rts5260DvccOcpEn or Rts5260DvccOcpClEn);
    Pcr.WriteRegister(PwrFeCtl, $FF, PcieL12PdFeEn);
  end
  else if LssL11 then
  begin
    Pcr.WriteRegister(PwrGlobalCtrl, $FF, PcieL11En);
    Pcr.WriteRegister(PwrFeCtl, $FF, PcieL11PdFeEn);
  end
  else
  begin
    Pcr.WriteRegister(PwrGlobalCtrl, $FF, PcieL10En);
    Pcr.WriteRegister(PwrFeCtl, $FF, PcieL10PdFeEn);
  end;
  Pcr.WriteRegister(CfgL10PcieDphyRetValue, $FF, CfgL10RetValueDefault);
  Pcr.WriteRegister(CfgL10PcieMacRetValue, $FF, CfgL10RetValueDefault);
  Pcr.WriteRegister(CfgL10CrcSd30RetValue, $FF, CfgL10RetValueDefault);
  Pcr.WriteRegister(CfgL10CrcSd40RetValue, $FF, CfgL10RetValueDefault);
  Pcr.WriteRegister(CfgL10SysRetValue, $FF, CfgL10RetValueDefault);
  { Option cut APHY. }
  Pcr.WriteRegister(CfgPcieAphyOff0, $FF, CfgPcieAphyOff0Default);
  Pcr.WriteRegister(CfgPcieAphyOff1, $FF, CfgPcieAphyOff1Default);
  Pcr.WriteRegister(CfgPcieAphyOff2, $FF, CfgPcieAphyOff2Default);
  Pcr.WriteRegister(CfgPcieAphyOff3, $FF, CfgPcieAphyOff3Default);
  { CDR DEC. }
  Pcr.WriteRegister(PwcCdr, $FF, PwcCdrDefault);
  { PWMPFM. }
  Pcr.WriteRegister(CfgLpFpwmValue, $FF, CfgLpFpwmValueDefault);
  { No Power Saving WA. }
  Pcr.WriteRegister(CfgL10CrcMiscRetValue, $FF, CfgL10CrcMiscRetValueDefault);
end;

procedure Rts5260InitFromCfg(Pcr: TRtsxPcr);
begin
  Rts5260PwrSavingSetting(Pcr);
  if Pcr.Option.LtrEn then
  begin
    if Pcr.Option.LtrEnabled then
      Pcr.SetLtrLatency(Pcr.Option.LtrActiveLatency);
  end;
end;

function Rts5260ExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  { Set mcu_cnt to 7 to ensure data can be sampled properly. }
  Pcr.WriteRegister($FC03, $7F, $07);
  Pcr.WriteRegister(SscDivN0, $FF, $5D);
  Rts5260InitFromCfg(Pcr);
  { Force no MDIO. }
  Pcr.WriteRegister(Rts5260AutoloadCfg4, $FF, Rts5260MimoDisable);
  { Modify SDVCC Tune Default Parameters! }
  Pcr.WriteRegister(LdoVccCfg0, Rts5260DvccTuneMask, Rts5260Dvcc33);
  Pcr.WriteRegister(PclkCtl, PclkModeSel, PclkModeSel);
  Rts5260InitHw(Pcr);
  { If u_force_clkreq_0 is enabled, CLKREQ# PIN will be forced to drive
    low, and we forcibly request clock. }
  if Pcr.Option.ForceClkreq0 then
    Pcr.WriteRegister(Petxcfg, ForceClkreqDelinkMask, ForceClkreqLow)
  else
    Pcr.WriteRegister(Petxcfg, ForceClkreqDelinkMask, ForceClkreqHigh);
  Pcr.WriteRegister(Pcr.RegPmCtrl3, $10, $00);
  Result := 0;
end;

procedure Rts5260SetL1offCfgSubD0(Pcr: TRtsxPcr; Active: LongInt);
var
  Interrupt: LongWord;
  Present: Boolean;
  AspmL11, AspmL12: Boolean;
  Value: Byte;
begin
  Interrupt := Pcr.ReadL(RtsxBipr);
  Present := ((Interrupt and SdExist) or (Interrupt and MsExist)) <> 0;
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
  if AspmL11 or AspmL12 then
  begin
    if Pcr.CheckDevFlag(LtrL1ssPwrGateCheckCardEn) then
    begin
      if Present then
        Value := Value and not L1offMbias2En5250
      else
        Value := Value or L1offMbias2En5250;
    end;
  end;
  Pcr.SetL1offSub(Value);
end;

procedure Rts5260InitParams(Pcr: TRtsxPcr);
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Pcr.NumSlots := 2;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := RtsxCardDriveDefault;
  Pcr.Sd30DriveSel1v8 := CfgDriverTypeB;
  Pcr.Sd30DriveSel3v3 := CfgDriverTypeB;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeReg;
  Pcr.TxInitialPhase := SetClockPhase(27, 29, 11);
  Pcr.RxInitialPhase := SetClockPhase(24, 6, 5);
  Pcr.IcVersion := Rts5260GetIcVersion(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rts5260SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rts5260SdPullCtlDisableTbl[0];
  Pcr.MsPullCtlEnableTbl := @Rts5260MsPullCtlEnableTbl[0];
  Pcr.MsPullCtlDisableTbl := @Rts5260MsPullCtlDisableTbl[0];
  Pcr.RegPmCtrl3 := Rts524aPmCtrl3;
  { rts5260_pcr_ops. }
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.FetchVendorSettings := @Rts5260FetchVendorSettings;
  Pcr.Ops.TurnOnLed := @Rts5260TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rts5260TurnOffLed;
  Pcr.Ops.ExtraInitHw := @Rts5260ExtraInitHw;
  Pcr.Ops.EnableAutoBlink := @Rts5260EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rts5260DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rts5260CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rts5260CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rts5260SwitchOutputVoltage;
  Pcr.Ops.StopCmd := @Rts5260StopCmd;
  Pcr.Ops.SetL1offCfgSubD0 := @Rts5260SetL1offCfgSubD0;
  Pcr.Ops.EnableOcp := @Rts5260EnableOcp;
  Pcr.Ops.DisableOcp := @Rts5260DisableOcp;
  Pcr.Ops.InitOcp := @Rts5260InitOcp;
  Pcr.Ops.ProcessOcp := @Rts5260ProcessOcp;
  Pcr.Ops.GetOcpstat := @Rts5260GetOcpstat;
  Pcr.Ops.ClearOcpstat := @Rts5260ClearOcpstat;
  Pcr.Option.DevFlags := LtrL1ssPwrGateCheckCardEn or LtrL1ssPwrGateEn;
  Pcr.Option.LtrEn := True;
  { Init latency of active, idle, L1OFF to 60us, 300us, 3ms. }
  Pcr.Option.LtrActiveLatency := LtrActiveLatencyDef;
  Pcr.Option.LtrIdleLatency := LtrIdleLatencyDef;
  Pcr.Option.LtrL1offLatency := LtrL1offLatencyDef;
  Pcr.Option.L1SnoozeDelay := L1SnoozeDelayDef;
  Pcr.Option.LtrL1offSspwrgate := LtrL1offSspwrgate5250Def;
  Pcr.Option.LtrL1offSnoozeSspwrgate := LtrL1offSnoozeSspwrgate5250Def;
  Pcr.Option.OcpEn := True;
  if Pcr.Option.OcpEn then
    Pcr.HwParam.InterruptEn := Pcr.HwParam.InterruptEn or SdOcIntEn;
  Pcr.HwParam.OcpGlitch := SdOcpGlitch100u or SdvioOcpGlitch800u;
  Pcr.Option.Sd400mAOcpThd := Rts5260DvccOcpThd550;
  Pcr.Option.Sd800mAOcpThd := Rts5260DvccOcpThd970;
end;

end.
