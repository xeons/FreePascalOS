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
  The RTS5228 (Linux 7.3.7's drivers/misc/cardreader/rts5228.c): its
  pcr_ops, init_params and its own clock switch
  (rts5228_pci_switch_clock). One slot, LDO1 with a soft start and
  over-current protection.
}
unit RtsxPci.Rts5228;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5228InitParams(Pcr: TRtsxPcr);
function Rts5228PciSwitchClock(Pcr: TRtsxPcr; CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
  Vpclk: Boolean): LongInt;

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers,
  RtsxPci.Rts5228Registers,
  RtsxPci.Rts5260Registers;

function Rts5228GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(DummyRegReset0, Value);
  Result := Value and IcVersionMask;
end;

type
  TRts5228Driving = array[0..3, 0..2] of Byte;

const
  Rts5228Driving3v3: TRts5228Driving = (
    ($13, $13, $13),
    ($96, $96, $96),
    ($7F, $7F, $7F),
    ($96, $96, $96));
  Rts5228Driving1v8: TRts5228Driving = (
    ($99, $99, $99),
    ($B5, $B5, $B5),
    ($E6, $7E, $FE),
    ($6B, $6B, $6B));

procedure Rts5228FillDriving(Pcr: TRtsxPcr; Voltage: Byte);
var
  DriveSelect: Byte;
begin
  if Voltage = Output3v3 then
  begin
    DriveSelect := Pcr.Sd30DriveSel3v3;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5228Driving3v3[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5228Driving3v3[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5228Driving3v3[DriveSelect, 2]);
  end
  else
  begin
    DriveSelect := Pcr.Sd30DriveSel1v8;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5228Driving1v8[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5228Driving1v8[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5228Driving1v8[DriveSelect, 2]);
  end;
end;

procedure Rts5228FetchVendorSettings(Pcr: TRtsxPcr);
var
  Reg: LongWord;
begin
  { 0x724~0x727. }
  Pcr.ReadConfigDword(PcrSettingReg1, Reg);
  if not RtsxVendorSettingValid(Reg) then
    Exit;
  Pcr.Sd30DriveSel1v8 := RtsxRegToSd30DriveSel1v8(Reg);
  Pcr.AspmEn := RtsxRegToAspm(Reg);
  { 0x814~0x817. }
  Pcr.ReadConfigDword(PcrSettingReg2, Reg);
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

function Rts5228OptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WritePhyRegister($07, $8F40);
end;

procedure Rts5228ForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  { Set relink_time to 0. }
  Pcr.WriteRegister(AutoloadCfgBase + 1, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 2, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 3, RelinkTimeMask, 0);
  Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, D3DelinkModeEn);
  if not Runtime then
  begin
    Pcr.WriteRegister(Rts5228AutoloadCfg1, CdResumeEnMask, 0);
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts5228RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl);
  end;
  Pcr.WriteRegister(Fpdctl, SscPowerDown, SscPowerDown);
end;

function Rts5228EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineEn);
end;

function Rts5228DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineDisable);
end;

function Rts5228TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $02);
end;

function Rts5228TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $00);
end;

const
  Rts5228SdPullCtlEnableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    0);
  Rts5228SdPullCtlDisableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    0);

function Rts5228SdSetSamplePushTimingSd30(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.WriteRegister(SdCfg1, SdModeSelectMask or SdAsyncFifoNotRst, Sd30Mode or SdAsyncFifoNotRst);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, ClkLowFreq);
  Pcr.WriteRegister(CardClkSource, $FF, CrcVarClk0 or Sd30FixClk or SampleVarClk1);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, 0);
  Result := 0;
end;

function Rts5228CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.EnableOcp;
  Pcr.WriteRegister(RegCrcDummy0, CfgSdPowAutoPd, CfgSdPowAutoPd);
  Pcr.WriteRegister(Rts5228Ldo1Cfg1, Rts5228Ldo1TuneMask, Rts5228Ldo133);
  Pcr.WriteRegister(Rts5228Ldo1233318PowCtl, Rts5228Ldo1PoweronMask, Rts5228Ldo1Softstart);
  Pcr.Delay(2000);
  Pcr.WriteRegister(Rts5228Ldo1233318PowCtl, Rts5228Ldo1PoweronMask, Rts5228Ldo1Fullon);
  Pcr.WriteRegister(Rts5228Ldo1233318PowCtl, Rts5228Ldo3318Poweron, Rts5228Ldo3318Poweron);
  Pcr.Delay(20000);
  Pcr.WriteRegister(CardOe, SdOutputEn, SdOutputEn);
  { Initialize SD_CFG1 register. }
  Pcr.WriteRegister(SdCfg1, $FF, SdClkDivide128 or Sd20Mode or SdBusWidth1bit);
  Pcr.WriteRegister(SdSamplePointCtl, $FF, Sd20RxPosEdge);
  Pcr.WriteRegister(SdPushPointCtl, $FF, 0);
  Pcr.WriteRegister(CardStop, SdStop or SdClrErr, SdStop or SdClrErr);
  { Reset SD_CFG3 register. }
  Pcr.WriteRegister(SdCfg3, Sd30ClkEndEn, 0);
  Pcr.WriteRegister(RegSdStopSdclkCfg, Sd30ClkStopCfgEn or Sd30ClkStopCfg1 or Sd30ClkStopCfg0, 0);
  if ((Pcr.ExtraCaps and ExtraCapsSdSdr50) <> 0) or ((Pcr.ExtraCaps and ExtraCapsSdSdr104) <> 0) then
    Rts5228SdSetSamplePushTimingSd30(Pcr);
  Result := 0;
end;

function Rts5228SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
var
  Value: Word;
begin
  Value := 0;
  Pcr.WriteRegister(Rts5228CardPwrCtl, Rts5228Pupdc, Rts5228Pupdc);
  case Voltage of
    Output3v3:
      begin
        Pcr.ReadPhyRegister(PhyTune, Value);
        Value := Value or PhyTuneSdbus33;
        Result := Pcr.WritePhyRegister(PhyTune, Value);
        if Result < 0 then
          Exit;
        Pcr.WriteRegister(Rts5228Dv3318Cfg, Rts5228Dv3318TuneMask, Rts5228Dv331833);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, 0);
      end;
    Output1v8:
      begin
        Pcr.ReadPhyRegister(PhyTune, Value);
        Value := Value and not Word(PhyTuneSdbus33);
        Result := Pcr.WritePhyRegister(PhyTune, Value);
        if Result < 0 then
          Exit;
        Pcr.WriteRegister(Rts5228Dv3318Cfg, Rts5228Dv3318TuneMask, Rts5228Dv331818);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, SdIoUsing1v8);
      end;
  else
    Exit(-ErrorInvalidArgument);
  end;
  { Set pad drive. }
  Rts5228FillDriving(Pcr, Voltage);
  Result := 0;
end;

procedure Rts5228StopCmd(Pcr: TRtsxPcr);
begin
  Pcr.WriteL(RtsxHcbctlr, StopCmd);
  Pcr.WriteL(RtsxHdbctlr, StopDma);
  Pcr.WriteRegister(Rts5260DmaRstCtl0, Rts5260DmaRst or Rts5260Adma3Rst, Rts5260DmaRst or Rts5260Adma3Rst);
  Pcr.WriteRegister(Rbctl, RbFlush, RbFlush);
end;

procedure Rts5228CardBeforePowerOff(Pcr: TRtsxPcr);
begin
  Rts5228StopCmd(Pcr);
  Rts5228SwitchOutputVoltage(Pcr, Output3v3);
end;

procedure Rts5228EnableOcp(Pcr: TRtsxPcr);
begin
  Pcr.WriteRegister(RegOcpctl, $FF, SdOcpIntEn or SdDetectEn);
  Pcr.WriteRegister(Rts5228Ldo1Cfg0, Rts5228Ldo1OcpEn or Rts5228Ldo1OcpLmtEn,
    Rts5228Ldo1OcpEn or Rts5228Ldo1OcpLmtEn);
end;

procedure Rts5228DisableOcp(Pcr: TRtsxPcr);
begin
  Pcr.WriteRegister(RegOcpctl, SdOcpIntEn or SdDetectEn, 0);
  Pcr.WriteRegister(Rts5228Ldo1Cfg0, Rts5228Ldo1OcpEn or Rts5228Ldo1OcpLmtEn, 0);
end;

function Rts5228CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Rts5228CardBeforePowerOff(Pcr);
  Result := Pcr.WriteRegister(Rts5228Ldo1233318PowCtl, Rts5228LdoPoweronMask, 0);
  Pcr.WriteRegister(RegCrcDummy0, CfgSdPowAutoPd, 0);
  if Pcr.Option.OcpEn then
    Pcr.DisableOcp;
end;

procedure Rts5228InitOcp(Pcr: TRtsxPcr);
var
  Value: Byte;
begin
  if Pcr.Option.OcpEn then
  begin
    Pcr.WriteRegister(Rts5228Ldo1Cfg0, Rts5228Ldo1OcpEn or Rts5228Ldo1OcpLmtEn,
      Rts5228Ldo1OcpEn or Rts5228Ldo1OcpLmtEn);
    Pcr.WriteRegister(Rts5228Ldo1Cfg0, Rts5228Ldo1OcpThdMask, Pcr.Option.Sd800mAOcpThd);
    Pcr.WriteRegister(Rts5228Ldo1Cfg0, Rts5228Ldo1OcpLmtThdMask, Rts5228Ldo1LmtThd1500);
    { Linux reads LDO1_CFG0 here and does not use the value. }
    Value := 0;
    Pcr.ReadRegister(Rts5228Ldo1Cfg0, Value);
    Pcr.WriteRegister(RegOcpglitch, SdOcpGlitchMask, Pcr.HwParam.OcpGlitch);
    Rts5228EnableOcp(Pcr);
  end
  else
    Pcr.WriteRegister(Rts5228Ldo1Cfg0, Rts5228Ldo1OcpEn or Rts5228Ldo1OcpLmtEn, 0);
end;

procedure Rts5228ClearOcpstat(Pcr: TRtsxPcr);
var
  Mask, Value: Byte;
begin
  Mask := SdOcpIntClr or SdOcClr;
  Value := SdOcpIntClr or SdOcClr;
  Pcr.WriteRegister(RegOcpctl, Mask, Value);
  Pcr.Delay(1000);
  Pcr.WriteRegister(RegOcpctl, Mask, 0);
end;

procedure Rts5228ProcessOcp(Pcr: TRtsxPcr);
var
  Status: Byte;
begin
  if not Pcr.Option.OcpEn then
    Exit;
  Status := 0;
  Pcr.GetOcpstat(Status);
  Pcr.OcpStat := Status;
  if (Pcr.OcpStat and (SdOcNow or SdOcEver)) <> 0 then
  begin
    Rts5228ClearOcpstat(Pcr);
    Rts5228CardPowerOff(Pcr, RtsxSdCard);
    Pcr.WriteRegister(CardOe, SdOutputEn, 0);
    Pcr.OcpStat := 0;
  end;
end;

procedure Rts5228InitFromCfg(Pcr: TRtsxPcr);
begin
  if Pcr.CheckDevFlag(AspmL11En or AspmL12En or PmL11En or PmL12En) then
    Pcr.DisableOobsPolling
  else
    Pcr.EnableOobsPolling;
  Pcr.WriteRegister(AspmForceCtl, $FF, 0);
  if Pcr.Option.LtrEn then
  begin
    if Pcr.Option.LtrEnabled then
      Pcr.SetLtrLatency(Pcr.Option.LtrActiveLatency);
  end;
end;

function Rts5228ExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.WriteRegister(Rts5228AutoloadCfg1, CdResumeEnMask, CdResumeEnMask);
  Rts5228InitFromCfg(Pcr);
  Pcr.WriteRegister(L1subConfig1, AuxClkActiveSelMask, MacCkswDone);
  Pcr.WriteRegister(L1subConfig3, $FF, 0);
  Pcr.WriteRegister(FuncForceCtl, FuncForceUpmeXmtDbg, FuncForceUpmeXmtDbg);
  Pcr.WriteRegister(PclkCtl, PclkModeSel, PclkModeSel);
  Pcr.WriteRegister(PmEventDebug, PmeDebug0, PmeDebug0);
  Pcr.WriteRegister(PmClkForceCtl, ClkPmEn, ClkPmEn);
  { LED shine disabled, set initial shine cycle period. }
  Pcr.WriteRegister(OltLedCtl, $0F, $02);
  { Configure driving. }
  Rts5228FillDriving(Pcr, Output3v3);
  if (Pcr.Flags and PcrReverseSocket) <> 0 then
    Pcr.WriteRegister(Petxcfg, $30, $30)
  else
  begin
    Pcr.WriteRegister(Petxcfg, $20, Byte(Pcr.Option.SdCdReverseEn shl 5));
    Pcr.WriteRegister(Petxcfg, $10, Byte(Pcr.Option.SdWpReverseEn shl 4));
  end;
  { If u_force_clkreq_0 is enabled, CLKREQ# PIN will be forced to drive
    low, and we forcibly request clock. }
  if Pcr.Option.ForceClkreq0 then
    Pcr.WriteRegister(Petxcfg, ForceClkreqDelinkMask, ForceClkreqLow)
  else
    Pcr.WriteRegister(Petxcfg, ForceClkreqDelinkMask, ForceClkreqHigh);
  Pcr.WriteRegister(PwdSuspendEn, $FF, $FB);
  if Pcr.Rtd3En <> 0 then
  begin
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $01);
    Pcr.WriteRegister(Rts5228RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl or ForcePmValue);
  end
  else
  begin
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts5228RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl);
  end;
  Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, $00);
  Result := 0;
end;

procedure Rts5228EnableAspm(Pcr: TRtsxPcr; Enable: Boolean);
var
  Value, Mask: Byte;
begin
  if Pcr.AspmEnabled = Enable then
    Exit;
  Mask := ForceAspmValMask or ForceAspmCtl0 or ForceAspmCtl1;
  Value := ForceAspmCtl0 or ForceAspmCtl1;
  Value := Value or (Pcr.AspmEn and $02);
  Pcr.WriteRegister(AspmForceCtl, Mask, Value);
  Pcr.PcieCapabilityClearAndSetWord(PciExpressLinkControl, PciExpressLinkControlAspm, Pcr.AspmEn);
  Pcr.AspmEnabled := Enable;
end;

procedure Rts5228DisableAspm(Pcr: TRtsxPcr; Enable: Boolean);
var
  Value, Mask: Byte;
begin
  if Pcr.AspmEnabled = Enable then
    Exit;
  Pcr.PcieCapabilityClearAndSetWord(PciExpressLinkControl, PciExpressLinkControlAspm, 0);
  Mask := ForceAspmValMask or ForceAspmCtl0 or ForceAspmCtl1;
  Value := ForceAspmCtl0 or ForceAspmCtl1;
  Pcr.WriteRegister(AspmForceCtl, Mask, Value);
  Pcr.WriteRegister(SdCfg1, SdAsyncFifoNotRst, 0);
  Pcr.Delay(10000);
  Pcr.AspmEnabled := Enable;
end;

procedure Rts5228SetAspm(Pcr: TRtsxPcr; Enable: Boolean);
begin
  if Enable then
    Rts5228EnableAspm(Pcr, True)
  else
    Rts5228DisableAspm(Pcr, False);
end;

procedure Rts5228SetL1offCfgSubD0(Pcr: TRtsxPcr; Active: LongInt);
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

const
  { rts5228_pci_switch_clock's depth[], by RTSX_SSC_DEPTH_*; Linux's
    table has no entry past RTSX_SSC_DEPTH_500K, read here as none. }
  Rts5228SscDepths: array[0..4] of Byte = (
    0, Rts5228SscDepth4m, Rts5228SscDepth2m, Rts5228SscDepth1m, Rts5228SscDepth512k);

function Rts5228PciSwitchClock(Pcr: TRtsxPcr; CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
  Vpclk: Boolean): LongInt;
var
  Clock, N: LongInt;
  ClockDivider, McuCount, Divider: Byte;
  DoubledClock: LongInt;
begin
  if InitialMode then
  begin
    { We use 250k(around) here, in initial stage. }
    ClockDivider := SdClkDivide128;
    CardClock := 30000000;
  end
  else
    ClockDivider := SdClkDivide0;
  Result := Pcr.WriteRegister(SdCfg1, SdClkDivideMask, ClockDivider);
  if Result < 0 then
    Exit;
  CardClock := CardClock div 1000000;
  Clock := LongInt(CardClock);
  if (not InitialMode) and DoubleClock then
    Clock := LongInt(CardClock) * 2;
  if LongWord(Clock) = Pcr.CurClock then
    Exit(0);
  if Assigned(Pcr.Ops.ConvClkAndDivN) then
    N := Word(Pcr.Ops.ConvClkAndDivN(Clock, ClkToDivN))
  else
    N := Word(Clock - 4);
  if (Clock <= 4) or (N > 396) then
    Exit(-ErrorInvalidArgument);
  McuCount := Byte(125 div Clock + 3);
  if McuCount > 15 then
    McuCount := 15;
  Divider := ClkDiv1;
  while (N < MinDivNPcr - 4) and (Divider < ClkDiv8) do
  begin
    if Assigned(Pcr.Ops.ConvClkAndDivN) then
    begin
      DoubledClock := Pcr.Ops.ConvClkAndDivN(N, DivNToClk) * 2;
      N := Word(Pcr.Ops.ConvClkAndDivN(DoubledClock, ClkToDivN));
    end
    else
      N := Word((N + 4) * 2 - 4);
    Inc(Divider);
  end;
  N := Word((N div 2) - 1);
  if SscDepth <= High(Rts5228SscDepths) then
    SscDepth := Rts5228SscDepths[SscDepth]
  else
    SscDepth := 0;
  if DoubleClock then
    SscDepth := DoubleSscDepth(SscDepth);
  if SscDepth <> 0 then
  begin
    if Divider = ClkDiv2 then
    begin
      if SscDepth > 1 then
        Dec(SscDepth, 1)
      else
        SscDepth := Rts5228SscDepth8m;
    end
    else if Divider = ClkDiv4 then
    begin
      if SscDepth > 2 then
        Dec(SscDepth, 2)
      else
        SscDepth := Rts5228SscDepth8m;
    end
    else if Divider = ClkDiv8 then
    begin
      if SscDepth > 3 then
        Dec(SscDepth, 3)
      else
        SscDepth := Rts5228SscDepth8m;
    end;
  end
  else
    SscDepth := 0;
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, ClkCtl, ClkLowFreq, ClkLowFreq);
  Pcr.AddCmd(WriteRegCmd, ClkDiv, $FF, Byte((Divider shl 4) or McuCount));
  Pcr.AddCmd(WriteRegCmd, SscCtl1, SscRstb, 0);
  Pcr.AddCmd(WriteRegCmd, SscCtl2, SscDepthMask, SscDepth);
  Pcr.AddCmd(WriteRegCmd, SscDivN0, $FF, Byte(N));
  Pcr.AddCmd(WriteRegCmd, SscCtl1, SscRstb, SscRstb);
  if Vpclk then
  begin
    Pcr.AddCmd(WriteRegCmd, SdVpclk0Ctl, PhaseNotReset, 0);
    Pcr.AddCmd(WriteRegCmd, SdVpclk1Ctl, PhaseNotReset, 0);
    Pcr.AddCmd(WriteRegCmd, SdVpclk0Ctl, PhaseNotReset, PhaseNotReset);
    Pcr.AddCmd(WriteRegCmd, SdVpclk1Ctl, PhaseNotReset, PhaseNotReset);
  end;
  Result := Pcr.SendCmd(2000);
  if Result < 0 then
    Exit;
  { Wait SSC clock stable. }
  Pcr.Delay(SscClockStableWait);
  Result := Pcr.WriteRegister(ClkCtl, ClkLowFreq, 0);
  if Result < 0 then
    Exit;
  Pcr.CurClock := LongWord(Clock);
  Result := 0;
end;

procedure Rts5228InitParams(Pcr: TRtsxPcr);
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Pcr.NumSlots := 1;
  { rts5228_pcr_ops. }
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.FetchVendorSettings := @Rts5228FetchVendorSettings;
  Pcr.Ops.TurnOnLed := @Rts5228TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rts5228TurnOffLed;
  Pcr.Ops.ExtraInitHw := @Rts5228ExtraInitHw;
  Pcr.Ops.EnableAutoBlink := @Rts5228EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rts5228DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rts5228CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rts5228CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rts5228SwitchOutputVoltage;
  Pcr.Ops.ForcePowerDown := @Rts5228ForcePowerDown;
  Pcr.Ops.StopCmd := @Rts5228StopCmd;
  Pcr.Ops.SetAspm := @Rts5228SetAspm;
  Pcr.Ops.SetL1offCfgSubD0 := @Rts5228SetL1offCfgSubD0;
  Pcr.Ops.EnableOcp := @Rts5228EnableOcp;
  Pcr.Ops.DisableOcp := @Rts5228DisableOcp;
  Pcr.Ops.InitOcp := @Rts5228InitOcp;
  Pcr.Ops.ProcessOcp := @Rts5228ProcessOcp;
  Pcr.Ops.ClearOcpstat := @Rts5228ClearOcpstat;
  Pcr.Ops.OptimizePhy := @Rts5228OptimizePhy;
  { rtsx_pci_switch_clock goes to rts5228_pci_switch_clock for this id. }
  Pcr.SwitchClockOfChip := @Rts5228PciSwitchClock;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := RtsxCardDriveDefault;
  Pcr.Sd30DriveSel1v8 := CfgDriverTypeB;
  Pcr.Sd30DriveSel3v3 := CfgDriverTypeB;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeReg;
  Pcr.TxInitialPhase := SetClockPhase(28, 27, 11);
  Pcr.RxInitialPhase := SetClockPhase(24, 6, 5);
  Pcr.IcVersion := Rts5228GetIcVersion(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rts5228SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rts5228SdPullCtlDisableTbl[0];
  Pcr.RegPmCtrl3 := Rts5228AutoloadCfg3;
  Pcr.Option.DevFlags := LtrL1ssPwrGateCheckCardEn or LtrL1ssPwrGateEn;
  Pcr.Option.LtrEn := True;
  { Init latency of active, idle, L1OFF to 60us, 300us, 3ms. }
  Pcr.Option.LtrActiveLatency := LtrActiveLatencyDef;
  Pcr.Option.LtrIdleLatency := LtrIdleLatencyDef;
  Pcr.Option.LtrL1offLatency := LtrL1offLatencyDef;
  Pcr.Option.L1SnoozeDelay := L1SnoozeDelayDef;
  Pcr.Option.LtrL1offSspwrgate := $7F;
  Pcr.Option.LtrL1offSnoozeSspwrgate := $78;
  Pcr.Option.OcpEn := True;
  Pcr.HwParam.InterruptEn := Pcr.HwParam.InterruptEn or SdOcIntEn;
  Pcr.HwParam.OcpGlitch := SdOcpGlitch800u;
  Pcr.Option.Sd800mAOcpThd := Rts5228Ldo1OcpThd930;
  Pcr.Option.SdCdReverseEn := 0;
  Pcr.Option.SdWpReverseEn := 0;
end;

end.
