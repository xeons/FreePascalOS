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
  The RTS5261 (Linux 7.3.7's drivers/misc/cardreader/rts5261.c and
  rts5261.h): its pcr_ops, init_params and its own clock switch
  (rts5261_pci_switch_clock). One slot, SD Express when the firmware
  saw no link failure, vendor settings taken from eFuse or
  configuration space (rts5261_init_from_hw), over-current protection
  on LDO1.
}
unit RtsxPci.Rts5261;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5261InitParams(Pcr: TRtsxPcr);
function Rts5261PciSwitchClock(Pcr: TRtsxPcr; CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
  Vpclk: Boolean): LongInt;

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers,
  RtsxPci.Rts5260Registers,
  RtsxPci.Rts5261Registers;

{ rts5261.h's setting macros. }

function Rts5261VendorSettingValid(Register: LongWord): Boolean;
begin
  Result := (Register and $010000) <> 0;
end;

function Rts5261RegToAspm(Register: LongWord): Byte;
begin
  Result := Byte(((not Register shr 28) and $02) or ((Register shr 28) and $01));
end;

function Rts5261RegCheckReverseSocket(Register: LongWord): Boolean;
begin
  Result := (Register and $04) <> 0;
end;

function Rts5261RegToSd30DriveSel1v8(Register: LongWord): Byte;
begin
  Result := (Register shr 22) and $03;
end;

function Rts5261RegToSd30DriveSel3v3(Register: LongWord): Byte;
begin
  Result := (Register shr 16) and $03;
end;

function Rts5261RegToRtd3(Register: LongWord): Byte;
begin
  Result := Register and $08;
end;

function Rts5261RegCheckMmcSupport(Register: LongWord): Boolean;
begin
  Result := (Register and $10) <> 0;
end;

function Rts5261GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(DummyRegReset0, Value);
  Result := Value and IcVersionMask;
end;

{ is_version_higher_than. }
function IsVersionHigherThan(Pcr: TRtsxPcr; Pid: Word; Version: Byte): Boolean;
begin
  Result := (Pcr.DeviceId = Pid) and (Pcr.IcVersion > Version);
end;

type
  TRts5261Driving = array[0..3, 0..2] of Byte;

const
  Rts5261Driving3v3: TRts5261Driving = (
    ($96, $96, $96),
    ($96, $96, $96),
    ($7F, $7F, $7F),
    ($13, $13, $13));
  Rts5261Driving1v8: TRts5261Driving = (
    ($B3, $B3, $B3),
    ($3A, $3A, $3A),
    ($E6, $E6, $E6),
    ($99, $99, $99));

procedure Rts5261FillDriving(Pcr: TRtsxPcr; Voltage: Byte);
var
  DriveSelect: Byte;
begin
  if Voltage = Output3v3 then
  begin
    DriveSelect := Pcr.Sd30DriveSel3v3;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5261Driving3v3[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5261Driving3v3[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5261Driving3v3[DriveSelect, 2]);
  end
  else
  begin
    DriveSelect := Pcr.Sd30DriveSel1v8;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5261Driving1v8[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5261Driving1v8[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5261Driving1v8[DriveSelect, 2]);
  end;
end;

procedure Rts5261ForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  { Set relink_time to 0. }
  Pcr.WriteRegister(AutoloadCfgBase + 1, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 2, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 3, RelinkTimeMask, 0);
  if PmState = HostEnterS3 then
    Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, D3DelinkModeEn);
  if not Runtime then
  begin
    Pcr.WriteRegister(Rts5261AutoloadCfg1, CdResumeEnMask, 0);
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts5261RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl);
  end
  else
  begin
    Pcr.WriteRegister(Rts5261RegPmeForceCtl, ForcePmControl or ForcePmValue, 0);
    Pcr.WriteRegister(Rts5261FwCtl, Rts5261InformRtd3Cold, Rts5261InformRtd3Cold);
    Pcr.WriteRegister(Rts5261AutoloadCfg4, Rts5261ForcePrsntLow, Rts5261ForcePrsntLow);
  end;
  Pcr.WriteRegister(Rts5261RegFpdctl, SscPowerDown, SscPowerDown);
end;

function Rts5261EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineEn);
end;

function Rts5261DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineDisable);
end;

function Rts5261TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $02);
end;

function Rts5261TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $00);
end;

const
  Rts5261SdPullCtlEnableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    0);
  Rts5261SdPullCtlDisableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    0);

function Rts5261SdSetSamplePushTimingSd30(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.WriteRegister(SdCfg1, SdModeSelectMask or SdAsyncFifoNotRst, Sd30Mode or SdAsyncFifoNotRst);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, ClkLowFreq);
  Pcr.WriteRegister(CardClkSource, $FF, CrcVarClk0 or Sd30FixClk or SampleVarClk1);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, 0);
  Result := 0;
end;

function Rts5261CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.EnableOcp;
  Pcr.WriteRegister(RegCrcDummy0, CfgSdPowAutoPd, CfgSdPowAutoPd);
  Pcr.WriteRegister(Rts5261Ldo1Cfg1, Rts5261Ldo1TuneMask, Rts5261Ldo133);
  Pcr.WriteRegister(Rts5261Ldo1233318PowCtl, Rts5261Ldo1Poweron, Rts5261Ldo1Poweron);
  Pcr.WriteRegister(Rts5261Ldo1233318PowCtl, Rts5261Ldo3318Poweron, Rts5261Ldo3318Poweron);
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
    Rts5261SdSetSamplePushTimingSd30(Pcr);
  Result := 0;
end;

function Rts5261SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
var
  Value: Word;
begin
  Value := 0;
  Pcr.WriteRegister(Rts5261CardPwrCtl, Rts5261Pupdc, Rts5261Pupdc);
  case Voltage of
    Output3v3:
      begin
        Pcr.ReadPhyRegister(PhyTune, Value);
        Value := Value or PhyTuneSdbus33;
        Result := Pcr.WritePhyRegister(PhyTune, Value);
        if Result < 0 then
          Exit;
        Pcr.WriteRegister(Rts5261Dv3318Cfg, Rts5261Dv3318TuneMask, Rts5261Dv331833);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, 0);
      end;
    Output1v8:
      begin
        Pcr.ReadPhyRegister(PhyTune, Value);
        Value := Value and not Word(PhyTuneSdbus33);
        Result := Pcr.WritePhyRegister(PhyTune, Value);
        if Result < 0 then
          Exit;
        Pcr.WriteRegister(Rts5261Dv3318Cfg, Rts5261Dv3318TuneMask, Rts5261Dv331818);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, SdIoUsing1v8);
      end;
  else
    Exit(-ErrorInvalidArgument);
  end;
  { Set pad drive. }
  Rts5261FillDriving(Pcr, Voltage);
  Result := 0;
end;

procedure Rts5261StopCmd(Pcr: TRtsxPcr);
begin
  Pcr.WriteL(RtsxHcbctlr, StopCmd);
  Pcr.WriteL(RtsxHdbctlr, StopDma);
  Pcr.WriteRegister(Rts5260DmaRstCtl0, Rts5260DmaRst or Rts5260Adma3Rst, Rts5260DmaRst or Rts5260Adma3Rst);
  Pcr.WriteRegister(Rbctl, RbFlush, RbFlush);
end;

procedure Rts5261CardBeforePowerOff(Pcr: TRtsxPcr);
begin
  Rts5261StopCmd(Pcr);
  Rts5261SwitchOutputVoltage(Pcr, Output3v3);
end;

procedure Rts5261EnableOcp(Pcr: TRtsxPcr);
begin
  Pcr.WriteRegister(Rts5261Ldo1Cfg0, Rts5261Ldo1OcpEn or Rts5261Ldo1OcpLmtEn,
    Rts5261Ldo1OcpEn or Rts5261Ldo1OcpLmtEn);
  Pcr.WriteRegister(RegOcpctl, $FF, SdOcpIntEn or SdDetectEn);
end;

procedure Rts5261DisableOcp(Pcr: TRtsxPcr);
begin
  Pcr.WriteRegister(RegOcpctl, SdOcpIntEn or SdDetectEn, 0);
  Pcr.WriteRegister(Rts5261Ldo1Cfg0, Rts5261Ldo1OcpEn or Rts5261Ldo1OcpLmtEn, 0);
end;

function Rts5261CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Rts5261CardBeforePowerOff(Pcr);
  Result := Pcr.WriteRegister(Rts5261Ldo1233318PowCtl, Rts5261LdoPoweronMask, 0);
  Pcr.WriteRegister(RegCrcDummy0, CfgSdPowAutoPd, 0);
  if Pcr.Option.OcpEn then
    Pcr.DisableOcp;
end;

procedure Rts5261InitOcp(Pcr: TRtsxPcr);
begin
  if Pcr.Option.OcpEn then
  begin
    Pcr.WriteRegister(Rts5261Ldo1Cfg0, Rts5261Ldo1OcpEn or Rts5261Ldo1OcpLmtEn,
      Rts5261Ldo1OcpEn or Rts5261Ldo1OcpLmtEn);
    Pcr.WriteRegister(Rts5261Ldo1Cfg0, Rts5261Ldo1OcpThdMask, Pcr.Option.Sd800mAOcpThd);
    Pcr.WriteRegister(Rts5261Ldo1Cfg0, Rts5261Ldo1OcpLmtThdMask, Rts5261Ldo1LmtThd2000);
    Pcr.WriteRegister(RegOcpglitch, SdOcpGlitchMask, Pcr.HwParam.OcpGlitch);
    Rts5261EnableOcp(Pcr);
  end
  else
    Pcr.WriteRegister(Rts5261Ldo1Cfg0, Rts5261Ldo1OcpEn or Rts5261Ldo1OcpLmtEn, 0);
end;

procedure Rts5261ClearOcpstat(Pcr: TRtsxPcr);
var
  Mask, Value: Byte;
begin
  Mask := SdOcpIntClr or SdOcClr;
  Value := SdOcpIntClr or SdOcClr;
  Pcr.WriteRegister(RegOcpctl, Mask, Value);
  Pcr.Delay(1000);
  Pcr.WriteRegister(RegOcpctl, Mask, 0);
end;

procedure Rts5261ProcessOcp(Pcr: TRtsxPcr);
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
    Rts5261ClearOcpstat(Pcr);
    Rts5261CardPowerOff(Pcr, RtsxSdCard);
    Pcr.WriteRegister(CardOe, SdOutputEn, 0);
    Pcr.OcpStat := 0;
  end;
end;

procedure Rts5261InitFromHw(Pcr: TRtsxPcr);
var
  Value1, Value2: LongWord;
  Poll: LongInt;
  SettingReg1, SettingReg2: Word;
  Valid, EfuseValid, Status: Byte;
begin
  Pcr.WriteRegister(Rts5261RegPmeForceCtl, RegEfusePor or RegEfusePowerMask, RegEfusePor or RegEfusePoweron);
  Pcr.Delay(1);
  Pcr.WriteRegister(Rts5261EfuseAddr, Rts5261EfuseAddrMask, $00);
  Pcr.WriteRegister(Rts5261EfuseCtl, Rts5261EfuseEnable or Rts5261EfuseModeMask, Rts5261EfuseEnable);
  { Wait transfer end. }
  Poll := 0;
  while Poll < MaxRwRegCnt do
  begin
    Status := 0;
    Pcr.ReadRegister(Rts5261EfuseCtl, Status);
    if (Status and $80) = 0 then
      Break;
    Inc(Poll);
  end;
  Status := 0;
  Pcr.ReadRegister(Rts5261EfuseReadData, Status);
  EfuseValid := (Status and $0C) shr 2;
  Value2 := 0;
  Pcr.ReadConfigDword(PcrSettingReg2, Value2);
  { 0x816. }
  Valid := Byte((Value2 shr 16) and $03);
  Pcr.WriteRegister(Rts5261RegPmeForceCtl, RegEfusePor, 0);
  if (EfuseValid = 2) or (EfuseValid = 3) then
  begin
    if Valid = 3 then
    begin
      { Bypass efuse. }
      SettingReg1 := PcrSettingReg1;
      SettingReg2 := PcrSettingReg2;
    end
    else
    begin
      { Use efuse data. }
      SettingReg1 := PcrSettingReg4;
      SettingReg2 := PcrSettingReg5;
    end;
  end
  else if EfuseValid = 0 then
  begin
    { Default. }
    SettingReg1 := PcrSettingReg1;
    SettingReg2 := PcrSettingReg2;
  end
  else
    Exit;
  Pcr.ReadConfigDword(SettingReg2, Value2);
  if not Rts5261VendorSettingValid(Value2) then
  begin
    { Not support MMC default. }
    Pcr.ExtraCaps := Pcr.ExtraCaps or ExtraCapsNoMmc;
    Exit;
  end;
  if not Rts5261RegCheckMmcSupport(Value2) then
    Pcr.ExtraCaps := Pcr.ExtraCaps or ExtraCapsNoMmc;
  Pcr.Rtd3En := Rts5261RegToRtd3(Value2);
  if Rts5261RegCheckReverseSocket(Value2) then
    Pcr.Flags := Pcr.Flags or PcrReverseSocket;
  Value1 := 0;
  Pcr.ReadConfigDword(SettingReg1, Value1);
  Pcr.AspmEn := Rts5261RegToAspm(Value1);
  Pcr.Sd30DriveSel1v8 := Rts5261RegToSd30DriveSel1v8(Value1);
  Pcr.Sd30DriveSel3v3 := Rts5261RegToSd30DriveSel3v3(Value1);
  if SettingReg1 = PcrSettingReg1 then
  begin
    { Store setting. }
    Pcr.WriteRegister($FF0C, $FF, Byte(Value1 and $FF));
    Pcr.WriteRegister($FF0D, $FF, Byte((Value1 shr 8) and $FF));
    Pcr.WriteRegister($FF0E, $FF, Byte((Value1 shr 16) and $FF));
    Pcr.WriteRegister($FF0F, $FF, Byte((Value1 shr 24) and $FF));
    Pcr.WriteRegister($FF10, $FF, Byte(Value2 and $FF));
    Pcr.WriteRegister($FF11, $FF, Byte((Value2 shr 8) and $FF));
    Pcr.WriteRegister($FF12, $FF, Byte((Value2 shr 16) and $FF));
    Pcr.WriteConfigDword(PcrSettingReg4, Value1);
    Value2 := Value2 and $00FFFFFF;
    Pcr.WriteConfigDword(PcrSettingReg5, Value2);
  end;
end;

procedure Rts5261InitFromCfg(Pcr: TRtsxPcr);
begin
  if Pcr.Option.LtrEn then
  begin
    if Pcr.Option.LtrEnabled then
      Pcr.SetLtrLatency(Pcr.Option.LtrActiveLatency);
  end;
end;

function Rts5261ExtraInitHw(Pcr: TRtsxPcr): LongInt;
var
  Value: LongWord;
begin
  Pcr.WriteRegister(Rts5261AutoloadCfg1, CdResumeEnMask, CdResumeEnMask);
  Rts5261InitFromCfg(Pcr);
  Rts5261InitFromHw(Pcr);
  { Power off efuse. }
  Pcr.WriteRegister(Rts5261RegPmeForceCtl, RegEfusePowerMask, RegEfusePoweroff);
  Pcr.WriteRegister(L1subConfig1, AuxClkActiveSelMask, MacCkswDone);
  Pcr.WriteRegister(L1subConfig3, $FF, 0);
  if IsVersionHigherThan(Pcr, RtsxPid5261, IcVerB) then
  begin
    Value := Pcr.ReadL(RtsxDumReg);
    Pcr.WriteL(RtsxDumReg, Value or $1);
  end;
  Pcr.WriteRegister(Rts5261AutoloadCfg4, Rts5261AuxClk16mEn, 0);
  { Release PRSNT#. }
  Pcr.WriteRegister(Rts5261AutoloadCfg4, Rts5261ForcePrsntLow, 0);
  Pcr.WriteRegister(FuncForceCtl, FuncForceUpmeXmtDbg, FuncForceUpmeXmtDbg);
  Pcr.WriteRegister(PclkCtl, PclkModeSel, PclkModeSel);
  Pcr.WriteRegister(PmEventDebug, PmeDebug0, PmeDebug0);
  Pcr.WriteRegister(PmClkForceCtl, ClkPmEn, ClkPmEn);
  { LED shine disabled, set initial shine cycle period. }
  Pcr.WriteRegister(OltLedCtl, $0F, $02);
  { Configure driving. }
  Rts5261FillDriving(Pcr, Output3v3);
  if (Pcr.Flags and PcrReverseSocket) <> 0 then
    Pcr.WriteRegister(Petxcfg, $30, $30)
  else
    Pcr.WriteRegister(Petxcfg, $30, $00);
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
    Pcr.WriteRegister(Rts5261RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl or ForcePmValue);
  end
  else
  begin
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts5261RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl);
  end;
  Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, $00);
  { Clear Enter RTD3_cold Information. }
  Pcr.WriteRegister(Rts5261FwCtl, Rts5261InformRtd3Cold, 0);
  Result := 0;
end;

procedure Rts5261EnableAspm(Pcr: TRtsxPcr; Enable: Boolean);
var
  Value, Mask: Byte;
begin
  Value := ForceAspmCtl0 or ForceAspmCtl1;
  Mask := ForceAspmValMask or ForceAspmCtl0 or ForceAspmCtl1;
  if Pcr.AspmEnabled = Enable then
    Exit;
  Value := Value or (Pcr.AspmEn and $02);
  Pcr.WriteRegister(AspmForceCtl, Mask, Value);
  Pcr.PcieCapabilityClearAndSetWord(PciExpressLinkControl, PciExpressLinkControlAspm, Pcr.AspmEn);
  Pcr.AspmEnabled := Enable;
end;

procedure Rts5261DisableAspm(Pcr: TRtsxPcr; Enable: Boolean);
var
  Value, Mask: Byte;
begin
  Value := ForceAspmCtl0 or ForceAspmCtl1;
  Mask := ForceAspmValMask or ForceAspmCtl0 or ForceAspmCtl1;
  if Pcr.AspmEnabled = Enable then
    Exit;
  Pcr.PcieCapabilityClearAndSetWord(PciExpressLinkControl, PciExpressLinkControlAspm, 0);
  Pcr.WriteRegister(AspmForceCtl, Mask, Value);
  Pcr.WriteRegister(SdCfg1, SdAsyncFifoNotRst, 0);
  Pcr.Delay(10);
  Pcr.AspmEnabled := Enable;
end;

procedure Rts5261SetAspm(Pcr: TRtsxPcr; Enable: Boolean);
begin
  if Enable then
    Rts5261EnableAspm(Pcr, True)
  else
    Rts5261DisableAspm(Pcr, False);
end;

procedure Rts5261SetL1offCfgSubD0(Pcr: TRtsxPcr; Active: LongInt);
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
  { rts5261_pci_switch_clock's depth[], by RTSX_SSC_DEPTH_*; Linux's
    table has no entry past RTSX_SSC_DEPTH_500K, read here as none. }
  Rts5261SscDepths: array[0..4] of Byte = (
    0, Rts5261SscDepth4m, Rts5261SscDepth2m, Rts5261SscDepth1m, Rts5261SscDepth512k);

function Rts5261PciSwitchClock(Pcr: TRtsxPcr; CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
  Vpclk: Boolean): LongInt;
var
  Clock, N: LongInt;
  ClockDivider, McuCount, Divider: Byte;
  DoubledClock: LongInt;
begin
  if InitialMode then
  begin
    { We use 250k(around) here, in initial stage. }
    if IsVersionHigherThan(Pcr, RtsxPid5261, IcVerC) then
    begin
      ClockDivider := SdClkDivide256;
      CardClock := 60000000;
    end
    else
    begin
      ClockDivider := SdClkDivide128;
      CardClock := 30000000;
    end;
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
  if SscDepth <= High(Rts5261SscDepths) then
    SscDepth := Rts5261SscDepths[SscDepth]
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
        SscDepth := Rts5261SscDepth8m;
    end
    else if Divider = ClkDiv4 then
    begin
      if SscDepth > 2 then
        Dec(SscDepth, 2)
      else
        SscDepth := Rts5261SscDepth8m;
    end
    else if Divider = ClkDiv8 then
    begin
      if SscDepth > 3 then
        Dec(SscDepth, 3)
      else
        SscDepth := Rts5261SscDepth8m;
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

procedure Rts5261InitParams(Pcr: TRtsxPcr);
var
  Value: Byte;
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Value := 0;
  Pcr.ReadRegister(Rts5261FwStatus, Value);
  if (Value and Rts5261ExpressLinkFailMask) = 0 then
    Pcr.ExtraCaps := Pcr.ExtraCaps or ExtraCapsSdExpress;
  Pcr.NumSlots := 1;
  { rts5261_pcr_ops. }
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.TurnOnLed := @Rts5261TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rts5261TurnOffLed;
  Pcr.Ops.ExtraInitHw := @Rts5261ExtraInitHw;
  Pcr.Ops.EnableAutoBlink := @Rts5261EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rts5261DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rts5261CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rts5261CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rts5261SwitchOutputVoltage;
  Pcr.Ops.ForcePowerDown := @Rts5261ForcePowerDown;
  Pcr.Ops.StopCmd := @Rts5261StopCmd;
  Pcr.Ops.SetAspm := @Rts5261SetAspm;
  Pcr.Ops.SetL1offCfgSubD0 := @Rts5261SetL1offCfgSubD0;
  Pcr.Ops.EnableOcp := @Rts5261EnableOcp;
  Pcr.Ops.DisableOcp := @Rts5261DisableOcp;
  Pcr.Ops.InitOcp := @Rts5261InitOcp;
  Pcr.Ops.ProcessOcp := @Rts5261ProcessOcp;
  Pcr.Ops.ClearOcpstat := @Rts5261ClearOcpstat;
  { rtsx_pci_switch_clock goes to rts5261_pci_switch_clock for this id. }
  Pcr.SwitchClockOfChip := @Rts5261PciSwitchClock;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := RtsxCardDriveDefault;
  Pcr.Sd30DriveSel1v8 := $00;
  Pcr.Sd30DriveSel3v3 := $00;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeReg;
  Pcr.TxInitialPhase := SetClockPhase(27, 27, 11);
  Pcr.RxInitialPhase := SetClockPhase(24, 6, 5);
  Pcr.IcVersion := Rts5261GetIcVersion(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rts5261SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rts5261SdPullCtlDisableTbl[0];
  Pcr.RegPmCtrl3 := Rts5261AutoloadCfg3;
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
  Pcr.Option.Sd800mAOcpThd := Rts5261Ldo1OcpThd1040;
end;

end.
