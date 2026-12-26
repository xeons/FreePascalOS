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
  The RTS5249, RTS524A and RTS525A (Linux 7.3.7's drivers/misc/
  cardreader/rts5249.c): their pcr_ops and init_params. The RTS524A and
  RTS525A copy their autoload content from eFuse at start
  (rts52xa_save_content_to_autoload_space), use register-mode ASPM and
  over-current protection; the RTS524A's PHY registers from 0x80 are
  at 0x40 (rts524a_write_phy).
}
unit RtsxPci.Rts5249;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5249InitParams(Pcr: TRtsxPcr);
procedure Rts524aInitParams(Pcr: TRtsxPcr);
procedure Rts525aInitParams(Pcr: TRtsxPcr);

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers;

function Rts5249GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(DummyRegReset0, Value);
  Result := Value and $0F;
end;

function IsRts52xa(Pcr: TRtsxPcr): Boolean;
begin
  Result := (Pcr.DeviceId = RtsxPid524A) or (Pcr.DeviceId = RtsxPid525A);
end;

type
  TRts5249Driving = array[0..3, 0..2] of Byte;

const
  Rts5249Driving3v3: TRts5249Driving = (
    ($11, $11, $18),
    ($55, $55, $5C),
    ($FF, $FF, $FF),
    ($96, $96, $96));
  Rts5249Driving1v8: TRts5249Driving = (
    ($C4, $C4, $C4),
    ($3C, $3C, $3C),
    ($FE, $FE, $FE),
    ($B3, $B3, $B3));

procedure Rts5249FillDriving(Pcr: TRtsxPcr; Voltage: Byte);
var
  DriveSelect: Byte;
begin
  if Voltage = Output3v3 then
  begin
    DriveSelect := Pcr.Sd30DriveSel3v3;
    Pcr.AddCmd(WriteRegCmd, Sd30ClkDriveSel, $FF, Rts5249Driving3v3[DriveSelect, 0]);
    Pcr.AddCmd(WriteRegCmd, Sd30CmdDriveSel, $FF, Rts5249Driving3v3[DriveSelect, 1]);
    Pcr.AddCmd(WriteRegCmd, Sd30DatDriveSel, $FF, Rts5249Driving3v3[DriveSelect, 2]);
  end
  else
  begin
    DriveSelect := Pcr.Sd30DriveSel1v8;
    Pcr.AddCmd(WriteRegCmd, Sd30ClkDriveSel, $FF, Rts5249Driving1v8[DriveSelect, 0]);
    Pcr.AddCmd(WriteRegCmd, Sd30CmdDriveSel, $FF, Rts5249Driving1v8[DriveSelect, 1]);
    Pcr.AddCmd(WriteRegCmd, Sd30DatDriveSel, $FF, Rts5249Driving1v8[DriveSelect, 2]);
  end;
end;

procedure RtsxBaseFetchVendorSettings(Pcr: TRtsxPcr);
var
  Reg: LongWord;
begin
  Pcr.ReadConfigDword(PcrSettingReg1, Reg);
  Pcr.WriteConfigDword($718, $0007C000);
  if not RtsxVendorSettingValid(Reg) then
    Exit;
  Pcr.AspmEn := RtsxRegToAspm(Reg);
  Pcr.Sd30DriveSel1v8 := RtsxRegToSd30DriveSel1v8(Reg);
  Pcr.CardDriveSelect := Pcr.CardDriveSelect and $3F;
  Pcr.CardDriveSelect := Pcr.CardDriveSelect or RtsxRegToCardDriveSel(Reg);
  Pcr.ReadConfigDword(PcrSettingReg2, Reg);
  if IsRts52xa(Pcr) then
    Pcr.Rtd3En := RtsxRegToRtd3Uhsii(Reg);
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

procedure Rts5249InitFromCfg(Pcr: TRtsxPcr);
begin
  if IsRts52xa(Pcr) then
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

procedure Rts52xaForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  { Set relink_time to 0. }
  Pcr.WriteRegister(AutoloadCfgBase + 1, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 2, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 3, RelinkTimeMask, 0);
  Pcr.WriteRegister(Rts524aPmCtrl3, D3DelinkModeEn, D3DelinkModeEn);
  if not Runtime then
  begin
    Pcr.WriteRegister(Rts524aAutoloadCfg1, CdResumeEnMask, 0);
    Pcr.WriteRegister(Rts524aPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts524aPmeForceCtl, $30, $20);
  end;
  Pcr.WriteRegister(Fpdctl, AllPowerDown, AllPowerDown);
end;

{ Starts an eFuse read at Address and waits (up to 1024 polls) for it. }
function Rts52xaReadEfuse(Pcr: TRtsxPcr; Address: Byte): Byte;
var
  Poll: LongInt;
  Status: Byte;
begin
  Pcr.WriteRegister(Rts525aEfuseAdd, RegEfuseAddMask, Address);
  Pcr.WriteRegister(Rts525aEfuseCtl, RegEfuseEnable or RegEfuseMode, RegEfuseEnable);
  { Wait transfer end. }
  Poll := 0;
  while Poll < 1024 do
  begin
    Status := 0;
    Pcr.ReadRegister(Rts525aEfuseCtl, Status);
    if (Status and $80) = 0 then
      Break;
    Inc(Poll);
  end;
  Result := 0;
  Pcr.ReadRegister(Rts525aEfuseData, Result);
end;

procedure Rts52xaWriteIds(Pcr: TRtsxPcr);
begin
  Pcr.WriteRegister($FF04, $FF, Byte(Pcr.VendorId));
  Pcr.WriteRegister($FF05, $FF, Byte(Pcr.VendorId shr 8));
  Pcr.WriteRegister($FF06, $FF, Byte(Pcr.DeviceId));
  Pcr.WriteRegister($FF07, $FF, Byte(Pcr.DeviceId shr 8));
end;

procedure Rts52xaSaveContentFromEfuse(Pcr: TRtsxPcr);
var
  Count, Saved, Value: Byte;
  Index: LongInt;
begin
  Pcr.WriteRegister(Rts524aPmeForceCtl, RegEfuseBypass or RegEfusePor, RegEfusePor);
  Pcr.Delay(1);
  Value := Rts52xaReadEfuse(Pcr, $00);
  Count := Value and $0F;
  Saved := Value and $10;
  if Saved <> 0 then
  begin
    for Index := 0 to 3 do
    begin
      Value := Rts52xaReadEfuse(Pcr, $04 + Index);
      Pcr.WriteRegister($FF04 + Index, $FF, Value);
    end;
  end
  else
    Rts52xaWriteIds(Pcr);
  Index := 0;
  while Index < LongInt(Count) * 4 do
  begin
    if Saved <> 0 then
      Value := Rts52xaReadEfuse(Pcr, $08 + Index)
    else
      Value := Rts52xaReadEfuse(Pcr, $04 + Index);
    Pcr.WriteRegister($FF08 + Index, $FF, Value);
    Inc(Index);
  end;
  Pcr.WriteRegister($FF00, $FF, (Count and $7F) or $80);
  Pcr.WriteRegister(Rts524aPmeForceCtl, RegEfuseBypass or RegEfusePor, RegEfuseBypass);
end;

procedure Rts52xaSaveContentToAutoloadSpace(Pcr: TRtsxPcr);
var
  Value: Byte;
begin
  Value := 0;
  Pcr.ReadRegister(ResetLoadReg, Value);
  if (Value and $02) <> 0 then
  begin
    Pcr.ReadRegister(Rts525aBiosCfg, Value);
    if (Value and Rts525aLoadBiosFlag) <> 0 then
    begin
      Pcr.WriteRegister(Rts525aBiosCfg, Rts525aLoadBiosFlag, Rts525aClearBiosFlag);
      Pcr.WriteRegister(Rts524aPmeForceCtl, RegEfusePowerMask, RegEfusePoweron);
      Pcr.Delay(1000);
      Rts52xaSaveContentFromEfuse(Pcr);
    end
    else
    begin
      Pcr.ReadRegister(Rts524aPmeForceCtl, Value);
      if (Value and $08) = 0 then
        Rts52xaSaveContentFromEfuse(Pcr);
    end;
  end
  else
  begin
    Pcr.WriteRegister($FF00, $FF, $80);
    Rts52xaWriteIds(Pcr);
  end;
end;

function Rts5249ExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Rts5249InitFromCfg(Pcr);
  Pcr.InitCmd;
  if IsRts52xa(Pcr) then
    Rts52xaSaveContentToAutoloadSpace(Pcr);
  { Rest L1SUB Config. }
  Pcr.AddCmd(WriteRegCmd, L1subConfig3, $FF, $00);
  { Configure GPIO as output. }
  Pcr.AddCmd(WriteRegCmd, GpioCtl, $02, $02);
  { Reset ASPM state to default value. }
  Pcr.AddCmd(WriteRegCmd, AspmForceCtl, $3F, 0);
  { Switch LDO3318 source from DV33 to card_3v3. }
  Pcr.AddCmd(WriteRegCmd, LdoPwrSel, $03, $00);
  Pcr.AddCmd(WriteRegCmd, LdoPwrSel, $03, $01);
  { LED shine disabled, set initial shine cycle period. }
  Pcr.AddCmd(WriteRegCmd, OltLedCtl, $0F, $02);
  { Configure driving. }
  Rts5249FillDriving(Pcr, Output3v3);
  if (Pcr.Flags and PcrReverseSocket) <> 0 then
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $30, $30)
  else
  begin
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $20, Byte(Pcr.Option.SdCdReverseEn shl 5));
    Pcr.AddCmd(WriteRegCmd, Petxcfg, $10, Byte(Pcr.Option.SdWpReverseEn shl 4));
  end;
  Pcr.SendCmd(CmdTimeoutDef);
  if IsRts52xa(Pcr) then
  begin
    Pcr.WriteRegister(RegVref, PwdSuspndEn, PwdSuspndEn);
    Pcr.WriteRegister(Rts524aAutoloadCfg1, CdResumeEnMask, CdResumeEnMask);
  end;
  if Pcr.Rtd3En <> 0 then
  begin
    if IsRts52xa(Pcr) then
    begin
      Pcr.WriteRegister(Rts524aPmCtrl3, $01, $01);
      Pcr.WriteRegister(Rts524aPmeForceCtl, $30, $30);
    end
    else
    begin
      Pcr.WriteRegister(PmCtrl3, $01, $01);
      Pcr.WriteRegister(PmeForceCtl, $FF, $33);
    end;
  end
  else
  begin
    if IsRts52xa(Pcr) then
    begin
      Pcr.WriteRegister(Rts524aPmCtrl3, $01, $00);
      Pcr.WriteRegister(Rts524aPmeForceCtl, $30, $20);
    end
    else
    begin
      Pcr.WriteRegister(PmeForceCtl, $FF, $30);
      Pcr.WriteRegister(PmCtrl3, $01, $00);
    end;
  end;
  { If u_force_clkreq_0 is enabled, CLKREQ# PIN will be forced to drive
    low, and we forcibly request clock. }
  if Pcr.Option.ForceClkreq0 then
    Pcr.WriteRegister(Petxcfg, ForceClkreqDelinkMask, ForceClkreqLow)
  else
    Pcr.WriteRegister(Petxcfg, ForceClkreqDelinkMask, ForceClkreqHigh);
  Pcr.WriteRegister(Pcr.RegPmCtrl3, $10, $00);
  if IsRts52xa(Pcr) then
    Pcr.WriteRegister(Rts524aPmeForceCtl, RegEfusePowerMask, RegEfusePoweroff);
  Result := 0;
end;

function Rts5249OptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(PmCtrl3, D3DelinkModeEn, $00);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyRev, PhyRevResv or PhyRevRxidleLatched or PhyRevP1En or
    PhyRevRxidleEn or PhyRevClkreqTxEn or PhyRevRxPwst or PhyRevClkreqDt10 or PhyRevStopClkrd or
    PhyRevStopClkwr);
  if Result < 0 then
    Exit;
  Pcr.Delay(1000);
  Result := Pcr.WritePhyRegister(PhyBpcr, PhyBpcrIbrxsel or PhyBpcrIbtxsel or PhyBpcrIbFilter or
    PhyBpcrCmirrorEn);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyPcr, PhyPcrForceCode or PhyPcrOobsCali50 or PhyPcrOobsVcm08 or
    PhyPcrOobsSen90 or PhyPcrRssiEn or PhyPcrRx10k);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyRcr2, PhyRcr2EmphaseEn or PhyRcr2Nadjr or PhyRcr2CdrSr2 or
    PhyRcr2Freqsel12 or PhyRcr2CdrSc12p or PhyRcr2CalibLate);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyFld4, PhyFld4FldenSel or PhyFld4ReqRef or PhyFld4RxampOff or
    PhyFld4ReqAdda or PhyFld4BerCount or PhyFld4BerTimer or PhyFld4BerChkEn);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyRdr, PhyRdrRxdsel19 or PhySscAutoPwd);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyRcr1, PhyRcr1AdpTime4 or PhyRcr1VcoCoarse);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyFld3, PhyFld3Timer4 or PhyFld3Timer6 or PhyFld3Rxdelink);
  if Result < 0 then
    Exit;
  Result := Pcr.WritePhyRegister(PhyTune, PhyTuneTuneref10 or PhyTuneVbgsel1252 or PhyTuneSdbus33 or
    PhyTuneTuned18 or PhyTuneTuned12 or PhyTuneTunea12);
end;

function RtsxBaseTurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $02);
end;

function RtsxBaseTurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $00);
end;

function RtsxBaseEnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, $08, $08);
end;

function RtsxBaseDisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, $08, $00);
end;

function RtsxBaseCardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.EnableOcp;
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, SdPowerMask, SdVccPartialPowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $02);
  Result := Pcr.SendCmd(100);
  if Result < 0 then
    Exit;
  Pcr.Delay(5000);
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, CardPwrCtl, SdPowerMask, SdVccPowerOn);
  Pcr.AddCmd(WriteRegCmd, PwrGateCtrl, Ldo3318PwrMask, $06);
  Result := Pcr.SendCmd(100);
end;

function RtsxBaseCardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.DisableOcp;
  Pcr.WriteRegister(CardPwrCtl, SdPowerMask, SdPowerOff);
  Pcr.WriteRegister(PwrGateCtrl, Ldo3318PwrMask, $00);
  Result := 0;
end;

function RtsxBaseSwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
var
  Append: Word;
begin
  case Voltage of
    Output3v3:
      begin
        Result := Pcr.UpdatePhy(PhyTune, PhyTuneVoltageMask, PhyTuneVoltage3v3);
        if Result < 0 then
          Exit;
      end;
    Output1v8:
      begin
        Append := PhyTuneD181v8;
        if Pcr.DeviceId = $5249 then
        begin
          Result := Pcr.UpdatePhy(PhyBacr, PhyBacrBasicMask, 0);
          if Result < 0 then
            Exit;
          Append := PhyTuneD181v7;
        end;
        Result := Pcr.UpdatePhy(PhyTune, PhyTuneVoltageMask, Append);
        if Result < 0 then
          Exit;
      end;
  else
    Exit(-ErrorInvalidArgument);
  end;
  { Set pad drive. }
  Pcr.InitCmd;
  Rts5249FillDriving(Pcr, Voltage);
  Result := Pcr.SendCmd(100);
end;

const
  Rts5249SdPullCtlEnableTbl: array[0..4] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $66,
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    (LongWord(CardPullCtl4) shl 16) or $AA,
    0);
  Rts5249SdPullCtlDisableTbl: array[0..4] of LongWord = (
    (LongWord(CardPullCtl1) shl 16) or $66,
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    (LongWord(CardPullCtl4) shl 16) or $55,
    0);
  Rts5249MsPullCtlEnableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl4) shl 16) or $55,
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);
  Rts5249MsPullCtlDisableTbl: array[0..3] of LongWord = (
    (LongWord(CardPullCtl4) shl 16) or $55,
    (LongWord(CardPullCtl5) shl 16) or $55,
    (LongWord(CardPullCtl6) shl 16) or $15,
    0);

procedure RtsxBaseOps(Pcr: TRtsxPcr);
begin
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.FetchVendorSettings := @RtsxBaseFetchVendorSettings;
  Pcr.Ops.TurnOnLed := @RtsxBaseTurnOnLed;
  Pcr.Ops.TurnOffLed := @RtsxBaseTurnOffLed;
  Pcr.Ops.EnableAutoBlink := @RtsxBaseEnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @RtsxBaseDisableAutoBlink;
  Pcr.Ops.CardPowerOn := @RtsxBaseCardPowerOn;
  Pcr.Ops.CardPowerOff := @RtsxBaseCardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @RtsxBaseSwitchOutputVoltage;
end;

procedure Rts5249InitParams(Pcr: TRtsxPcr);
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Pcr.NumSlots := 2;
  { rts5249_pcr_ops. }
  RtsxBaseOps(Pcr);
  Pcr.Ops.ExtraInitHw := @Rts5249ExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts5249OptimizePhy;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := RtsxCardDriveDefault;
  Pcr.Sd30DriveSel1v8 := CfgDriverTypeB;
  Pcr.Sd30DriveSel3v3 := CfgDriverTypeB;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeCfg;
  Pcr.TxInitialPhase := SetClockPhase(1, 29, 16);
  Pcr.RxInitialPhase := SetClockPhase(24, 6, 5);
  Pcr.IcVersion := Rts5249GetIcVersion(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rts5249SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rts5249SdPullCtlDisableTbl[0];
  Pcr.MsPullCtlEnableTbl := @Rts5249MsPullCtlEnableTbl[0];
  Pcr.MsPullCtlDisableTbl := @Rts5249MsPullCtlDisableTbl[0];
  Pcr.RegPmCtrl3 := PmCtrl3;
  Pcr.Option.DevFlags := LtrL1ssPwrGateCheckCardEn or LtrL1ssPwrGateEn;
  Pcr.Option.LtrEn := True;
  { Init latency of active, idle, L1OFF to 60us, 300us, 3ms. }
  Pcr.Option.LtrActiveLatency := LtrActiveLatencyDef;
  Pcr.Option.LtrIdleLatency := LtrIdleLatencyDef;
  Pcr.Option.LtrL1offLatency := LtrL1offLatencyDef;
  Pcr.Option.L1SnoozeDelay := L1SnoozeDelayDef;
  Pcr.Option.LtrL1offSspwrgate := LtrL1offSspwrgate5249Def;
  Pcr.Option.LtrL1offSnoozeSspwrgate := LtrL1offSnoozeSspwrgate5249Def;
  Pcr.Option.SdCdReverseEn := 0;
  Pcr.Option.SdWpReverseEn := 0;
end;

{ PHY registers from 0x80 are at 0x40 on the RTS524A. }
function Rts524aPhyAddress(Address: Byte): Byte;
begin
  if (Address and $80) <> 0 then
    Result := (Address and $7F) or $40
  else
    Result := Address;
end;

function Rts524aWritePhy(Pcr: TRtsxPcr; Address: Byte; Value: Word): LongInt;
begin
  Result := Pcr.WritePhyRegisterCommon(Rts524aPhyAddress(Address), Value);
end;

function Rts524aReadPhy(Pcr: TRtsxPcr; Address: Byte; out Value: Word): LongInt;
begin
  Result := Pcr.ReadPhyRegisterCommon(Rts524aPhyAddress(Address), Value);
end;

function Rts524aOptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(Rts524aPmCtrl3, D3DelinkModeEn, $00);
  if Result < 0 then
    Exit;
  Pcr.WritePhyRegister(PhyPcr, PhyPcrForceCode or PhyPcrOobsCali50 or PhyPcrOobsVcm08 or
    PhyPcrOobsSen90 or PhyPcrRssiEn);
  Pcr.WritePhyRegister(PhySsccr3, PhySsccr3StepIn or PhySsccr3CheckDelay);
  if Pcr.IsVersion($524A, IcVerA) then
  begin
    Pcr.WritePhyRegister(PhySsccr3, PhySsccr3StepIn or PhySsccr3CheckDelay);
    Pcr.WritePhyRegister(PhySsccr2, PhySsccr2PllNcode or PhySsccr2Time0 or PhySsccr2Time2Width);
    Pcr.WritePhyRegister(PhyAna1a, PhyAna1aTxrLoopback or PhyAna1aRxtBist or PhyAna1aTxrBist or
      PhyAna1aRev);
    Pcr.WritePhyRegister(PhyAna1d, PhyAna1dDebugAddr);
    Pcr.WritePhyRegister(PhyDig1e, PhyDig1eRev or PhyDig1eD0XD1 or PhyDig1eRxOnHost or
      PhyDig1eRclkRefHost or PhyDig1eRclkTxEnKeep or PhyDig1eRclkTxTermKeep or
      PhyDig1eRclkRxEidleOn or PhyDig1eTxTermKeep or PhyDig1eRxTermKeep or PhyDig1eTxEnKeep or
      PhyDig1eRxEnKeep);
  end;
  Pcr.WritePhyRegister(PhyAna08, PhyAna08RxEqDcgain or PhyAna08SelRxEn or PhyAna08RxEqVal or
    PhyAna08Scp or PhyAna08SelIpi);
  Result := 0;
end;

function Rts524aExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Rts5249ExtraInitHw(Pcr);
  Pcr.WriteRegister(FuncForceCtl, ForceAspmL1En, ForceAspmL1En);
  Pcr.WriteRegister(PmEventDebug, PmeDebug0, PmeDebug0);
  Pcr.WriteRegister(LdoVccCfg1, LdoVccLmtEn, LdoVccLmtEn);
  Pcr.WriteRegister(PclkCtl, PclkModeSel, PclkModeSel);
  if Pcr.IsVersion($524A, IcVerA) then
  begin
    Pcr.WriteRegister(LdoDv18Cfg, LdoDv18SrMask, LdoDv18SrDf);
    Pcr.WriteRegister(LdoVccCfg1, LdoVccRefTuneMask, LdoVccRef1v2);
    Pcr.WriteRegister(LdoVioCfg, LdoVioRefTuneMask, LdoVioRef1v2);
    Pcr.WriteRegister(LdoVioCfg, LdoVioSrMask, LdoVioSrDf);
    Pcr.WriteRegister(LdoDv12sCfg, LdoRef12TuneMask, LdoRef12TuneDf);
    Pcr.WriteRegister(Sd40LdoCtl1, Sd40VioTuneMask, Sd40VioTune1v7);
  end;
  Result := 0;
end;

procedure Rts5250SetL1offCfgSubD0(Pcr: TRtsxPcr; Active: LongInt);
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

procedure Rts524aInitParams(Pcr: TRtsxPcr);
begin
  Rts5249InitParams(Pcr);
  Pcr.AspmMode := AspmModeReg;
  Pcr.TxInitialPhase := SetClockPhase(27, 29, 11);
  Pcr.Option.LtrL1offSspwrgate := LtrL1offSspwrgate5250Def;
  Pcr.Option.LtrL1offSnoozeSspwrgate := LtrL1offSnoozeSspwrgate5250Def;
  Pcr.RegPmCtrl3 := Rts524aPmCtrl3;
  { rts524a_pcr_ops. }
  RtsxBaseOps(Pcr);
  Pcr.Ops.WritePhy := @Rts524aWritePhy;
  Pcr.Ops.ReadPhy := @Rts524aReadPhy;
  Pcr.Ops.ExtraInitHw := @Rts524aExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts524aOptimizePhy;
  Pcr.Ops.ForcePowerDown := @Rts52xaForcePowerDown;
  Pcr.Ops.SetL1offCfgSubD0 := @Rts5250SetL1offCfgSubD0;
  Pcr.Option.OcpEn := True;
  if Pcr.Option.OcpEn then
    Pcr.HwParam.InterruptEn := Pcr.HwParam.InterruptEn or SdOcIntEn;
  Pcr.HwParam.OcpGlitch := SdOcpGlitch10m;
  Pcr.Option.Sd800mAOcpThd := Rts524aOcpThd800;
end;

function Rts525aCardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Pcr.WriteRegister(LdoVccCfg1, LdoVccTuneMask, LdoVcc3v3);
  Result := RtsxBaseCardPowerOn(Pcr, Card);
end;

function Rts525aSwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  case Voltage of
    Output3v3:
      begin
        Pcr.WriteRegister(LdoConfig2, LdoD3318Mask, LdoD331833v);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, 0);
      end;
    Output1v8:
      begin
        Pcr.WriteRegister(LdoConfig2, LdoD3318Mask, LdoD331818v);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, SdIoUsing1v8);
      end;
  else
    Exit(-ErrorInvalidArgument);
  end;
  Pcr.InitCmd;
  Rts5249FillDriving(Pcr, Voltage);
  Result := Pcr.SendCmd(100);
end;

function Rts525aOptimizePhy(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(Rts524aPmCtrl3, D3DelinkModeEn, $00);
  if Result < 0 then
    Exit;
  Pcr.WritePhyRegister(AlternatePhyFld0, AlternatePhyFld0ClkReq20c or AlternatePhyFld0RxIdleEn or
    AlternatePhyFld0BitErrRstn or AlternatePhyFld0BerCount or AlternatePhyFld0BerTimer or
    AlternatePhyFld0CheckEn);
  Pcr.WritePhyRegister(AlternatePhyAna03, AlternatePhyAna03TimerMax or AlternatePhyAna03OobsDebEn or
    AlternatePhyCmuDebugEn);
  if Pcr.IsVersion($525A, IcVerA) then
    Pcr.WritePhyRegister(AlternatePhyRev0, AlternatePhyRev0FilterOut or AlternatePhyRev0CdrBypassPfd or
      AlternatePhyRev0CdrRxIdleBypass);
  Result := 0;
end;

function Rts525aExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Rts5249ExtraInitHw(Pcr);
  Pcr.WriteRegister(Rts5250ClkCfg3, Rts525aCfgMemPd, Rts525aCfgMemPd);
  Pcr.WriteRegister(PclkCtl, PclkModeSel, PclkModeSel);
  if Pcr.IsVersion($525A, IcVerA) then
  begin
    Pcr.WriteRegister(L1subConfig2, L1subAutoCfg, L1subAutoCfg);
    Pcr.WriteRegister(RrefCfg, RrefVbgselMask, RrefVbgsel1v25);
    Pcr.WriteRegister(LdoVioCfg, LdoVioTuneMask, LdoVio1v7);
    Pcr.WriteRegister(LdoDv12sCfg, LdoD12TuneMask, LdoD12TuneDf);
    Pcr.WriteRegister(LdoAv12sCfg, LdoAv12sTuneMask, LdoAv12sTuneDf);
    Pcr.WriteRegister(LdoVccCfg0, LdoVccLmtvthMask, LdoVccLmtvth2a);
    Pcr.WriteRegister(OobsConfig, OobsAutokDis or OobsValMask, $89);
  end;
  Result := 0;
end;

procedure Rts525aInitParams(Pcr: TRtsxPcr);
begin
  Rts5249InitParams(Pcr);
  Pcr.AspmMode := AspmModeReg;
  Pcr.TxInitialPhase := SetClockPhase(25, 29, 11);
  Pcr.Option.LtrL1offSspwrgate := LtrL1offSspwrgate5250Def;
  Pcr.Option.LtrL1offSnoozeSspwrgate := LtrL1offSnoozeSspwrgate5250Def;
  Pcr.RegPmCtrl3 := Rts524aPmCtrl3;
  { rts525a_pcr_ops. }
  RtsxBaseOps(Pcr);
  Pcr.Ops.ExtraInitHw := @Rts525aExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts525aOptimizePhy;
  Pcr.Ops.CardPowerOn := @Rts525aCardPowerOn;
  Pcr.Ops.SwitchOutputVoltage := @Rts525aSwitchOutputVoltage;
  Pcr.Ops.ForcePowerDown := @Rts52xaForcePowerDown;
  Pcr.Ops.SetL1offCfgSubD0 := @Rts5250SetL1offCfgSubD0;
  Pcr.Option.OcpEn := True;
  if Pcr.Option.OcpEn then
    Pcr.HwParam.InterruptEn := Pcr.HwParam.InterruptEn or SdOcIntEn;
  Pcr.HwParam.OcpGlitch := SdOcpGlitch10m;
  Pcr.Option.Sd800mAOcpThd := Rts525aOcpThd800;
end;

end.
