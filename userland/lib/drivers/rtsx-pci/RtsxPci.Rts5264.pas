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
  The RTS5264 (Linux 7.3.7's drivers/misc/cardreader/rts5264.c and
  rts5264.h): its pcr_ops, init_params and its own clock switch
  (rts5264_pci_switch_clock). One slot, SD Express when the firmware
  saw no link failure, no MMC, three LDOs with over-current protection
  and an over-voltage monitor; version B gets its PHY autoload table
  written at start.
}
unit RtsxPci.Rts5264;

{$mode objfpc}{$H+}

interface

uses
  RtsxPci.Pcr;

procedure Rts5264InitParams(Pcr: TRtsxPcr);
function Rts5264PciSwitchClock(Pcr: TRtsxPcr; CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
  Vpclk: Boolean): LongInt;

implementation

uses
  Abi.SystemCalls,
  RtsxPci.Registers,
  RtsxPci.Rts5264Registers;

{ rts5264.h's setting macros. }

function Rts5264VendorSettingValid(Register: LongWord): Boolean;
begin
  Result := (Register and $010000) <> 0;
end;

function Rts5264RegToAspm(Register: LongWord): Byte;
begin
  Result := Byte(((not Register shr 28) and $02) or ((Register shr 28) and $01));
end;

function Rts5264RegCheckReverseSocket(Register: LongWord): Boolean;
begin
  Result := (Register and $04) <> 0;
end;

function Rts5264RegCheckWpReverse(Register: LongWord): Boolean;
begin
  Result := (Register and $8000) <> 0;
end;

function Rts5264RegToSd30DriveSel1v8(Register: LongWord): Byte;
begin
  Result := (Register shr 22) and $03;
end;

function Rts5264RegToSd30DriveSel3v3(Register: LongWord): Byte;
begin
  Result := (Register shr 16) and $03;
end;

function Rts5264RegToRtd3(Register: LongWord): Byte;
begin
  Result := Register and $08;
end;

{ is_version_higher_than. }
function IsVersionHigherThan(Pcr: TRtsxPcr; Pid: Word; Version: Byte): Boolean;
begin
  Result := (Pcr.DeviceId = Pid) and (Pcr.IcVersion > Version);
end;

function Rts5264GetIcVersion(Pcr: TRtsxPcr): Byte;
var
  Value: Byte;
begin
  Pcr.ReadRegister(DummyRegReset0, Value);
  Result := Value and $0F;
end;

type
  TRts5264Driving = array[0..3, 0..2] of Byte;

const
  Rts5264Driving3v3: TRts5264Driving = (
    ($88, $88, $88),
    ($77, $77, $77),
    ($99, $99, $99),
    ($66, $66, $66));
  Rts5264Driving1v8: TRts5264Driving = (
    ($99, $99, $99),
    ($77, $77, $77),
    ($BB, $BB, $BB),
    ($65, $65, $65));

procedure Rts5264FillDriving(Pcr: TRtsxPcr; Voltage: Byte);
var
  DriveSelect: Byte;
begin
  if Voltage = Output3v3 then
  begin
    DriveSelect := Pcr.Sd30DriveSel3v3;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5264Driving3v3[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5264Driving3v3[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5264Driving3v3[DriveSelect, 2]);
  end
  else
  begin
    DriveSelect := Pcr.Sd30DriveSel1v8;
    Pcr.WriteRegister(Sd30ClkDriveSel, $FF, Rts5264Driving1v8[DriveSelect, 0]);
    Pcr.WriteRegister(Sd30CmdDriveSel, $FF, Rts5264Driving1v8[DriveSelect, 1]);
    Pcr.WriteRegister(Sd30DatDriveSel, $FF, Rts5264Driving1v8[DriveSelect, 2]);
  end;
end;

procedure Rts5264ForcePowerDown(Pcr: TRtsxPcr; PmState: Byte; Runtime: Boolean);
begin
  { Set relink_time to 0. }
  Pcr.WriteRegister(AutoloadCfgBase + 1, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 2, Mask8BitDef, 0);
  Pcr.WriteRegister(AutoloadCfgBase + 3, RelinkTimeMask, 0);
  if PmState = HostEnterS3 then
    Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, D3DelinkModeEn);
  if not Runtime then
  begin
    Pcr.WriteRegister(Rts5264AutoloadCfg1, CdResumeEnMask, 0);
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts5264RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl);
  end
  else
  begin
    Pcr.WriteRegister(Rts5264RegPmeForceCtl, ForcePmControl or ForcePmValue, 0);
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $01);
    Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, 0);
    Pcr.WriteRegister(Rts5264FwCtl, Rts5264InformRtd3Cold, Rts5264InformRtd3Cold);
    Pcr.WriteRegister(Rts5264AutoloadCfg4, Rts5264ForcePrsntLow, Rts5264ForcePrsntLow);
  end;
  Pcr.WriteRegister(Rts5264RegFpdctl, SscPowerDown, SscPowerDown);
end;

function Rts5264EnableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineEn);
end;

function Rts5264DisableAutoBlink(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(OltLedCtl, LedShineMask, LedShineDisable);
end;

function Rts5264TurnOnLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $02);
end;

function Rts5264TurnOffLed(Pcr: TRtsxPcr): LongInt;
begin
  Result := Pcr.WriteRegister(GpioCtl, $02, $00);
end;

const
  Rts5264SdPullCtlEnableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $AA,
    (LongWord(CardPullCtl3) shl 16) or $E9,
    0);
  Rts5264SdPullCtlDisableTbl: array[0..2] of LongWord = (
    (LongWord(CardPullCtl2) shl 16) or $55,
    (LongWord(CardPullCtl3) shl 16) or $D5,
    0);

function Rts5264SdSetSamplePushTimingSd30(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.WriteRegister(SdCfg1, SdModeSelectMask or SdAsyncFifoNotRst, Sd30Mode or SdAsyncFifoNotRst);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, ClkLowFreq);
  Pcr.WriteRegister(CardClkSource, $FF, CrcVarClk0 or Sd30FixClk or SampleVarClk1);
  Pcr.WriteRegister(ClkCtl, ClkLowFreq, 0);
  Result := 0;
end;

function Rts5264CardPowerOn(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  if Pcr.Option.OcpEn then
    Pcr.EnableOcp;
  Pcr.WriteRegister(RegCrcDummy0, CfgSdPowAutoPd, CfgSdPowAutoPd);
  Pcr.WriteRegister(Rts5264Ldo1Cfg1, Rts5264Ldo1TuneMask, Rts5264Ldo133);
  Pcr.WriteRegister(Rts5264Ldo1233318PowCtl, Rts5264Ldo1Poweron, Rts5264Ldo1Poweron);
  Pcr.WriteRegister(Rts5264Ldo1233318PowCtl, Rts5264Ldo3318Poweron, Rts5264Ldo3318Poweron);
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
    Rts5264SdSetSamplePushTimingSd30(Pcr);
  Result := 0;
end;

function Rts5264SwitchOutputVoltage(Pcr: TRtsxPcr; Voltage: Byte): LongInt;
begin
  Pcr.WriteRegister(Rts5264CardPwrCtl, Rts5264Pupdc, Rts5264Pupdc);
  case Voltage of
    Output3v3:
      begin
        Pcr.WriteRegister(Rts5264Ldo1233318PowCtl, Rts5264TuneRefLdo3318, Rts5264TuneRefLdo3318);
        Pcr.WriteRegister(Rts5264Dv3318Cfg, Rts5264Dv3318TuneMask, Rts5264Dv331833);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, 0);
      end;
    Output1v8:
      begin
        Pcr.WriteRegister(Rts5264Ldo1233318PowCtl, Rts5264TuneRefLdo3318, Rts5264TuneRefLdo3318Dft);
        Pcr.WriteRegister(Rts5264Dv3318Cfg, Rts5264Dv3318TuneMask, Rts5264Dv331818);
        Pcr.WriteRegister(SdPadCtl, SdIoUsing1v8, SdIoUsing1v8);
      end;
  else
    Exit(-ErrorInvalidArgument);
  end;
  { Set pad drive. }
  Rts5264FillDriving(Pcr, Voltage);
  Result := 0;
end;

procedure Rts5264StopCmd(Pcr: TRtsxPcr);
begin
  Pcr.WriteL(RtsxHcbctlr, StopCmd);
  Pcr.WriteL(RtsxHdbctlr, StopDma);
  Pcr.WriteRegister(Dmactl, DmaRst, DmaRst);
  Pcr.WriteRegister(Rbctl, RbFlush, RbFlush);
end;

procedure Rts5264CardBeforePowerOff(Pcr: TRtsxPcr);
begin
  Rts5264StopCmd(Pcr);
  Rts5264SwitchOutputVoltage(Pcr, Output3v3);
end;

function Rts5264CardPowerOff(Pcr: TRtsxPcr; Card: LongInt): LongInt;
begin
  Rts5264CardBeforePowerOff(Pcr);
  Result := Pcr.WriteRegister(Rts5264Ldo1233318PowCtl, Rts5264LdoPoweronMask, 0);
  Pcr.WriteRegister(RegCrcDummy0, CfgSdPowAutoPd, 0);
  if Pcr.Option.OcpEn then
    Pcr.DisableOcp;
end;

procedure Rts5264EnableOcp(Pcr: TRtsxPcr);
var
  Mask: Byte;
begin
  Pcr.WriteRegister(Rts5264Ldo1Cfg0, Rts5264Ldo1OcpEn or Rts5264Ldo1OcpLmtEn,
    Rts5264Ldo1OcpEn or Rts5264Ldo1OcpLmtEn);
  Pcr.WriteRegister(Rts5264Ldo2Cfg0, Rts5264Ldo2OcpEn or Rts5264Ldo2OcpLmtEn,
    Rts5264Ldo2OcpEn or Rts5264Ldo2OcpLmtEn);
  Pcr.WriteRegister(Rts5264Ldo3Cfg0, Rts5264Ldo3OcpEn or Rts5264Ldo3OcpLmtEn,
    Rts5264Ldo3OcpEn or Rts5264Ldo3OcpLmtEn);
  Pcr.WriteRegister(Rts5264OvpDet, Rts5264PowVdet, Rts5264PowVdet);
  Mask := SdOcpIntEn or SdDetectEn;
  Mask := Mask or SdvioOcpIntEn or SdvioDetectEn;
  Pcr.WriteRegister(RegOcpctl, Mask, Mask);
  Mask := SdVdd3OcpIntEn or SdVdd3DetectEn;
  Pcr.WriteRegister(Rts5264OcpVdd3Ctl, Mask, Mask);
  Mask := Rts5264OvpIntEn or Rts5264OvpDetectEn;
  Pcr.WriteRegister(Rts5264OvpCtl, Mask, Mask);
end;

procedure Rts5264DisableOcp(Pcr: TRtsxPcr);
var
  Mask: Byte;
begin
  Mask := SdOcpIntEn or SdDetectEn;
  Mask := Mask or SdvioOcpIntEn or SdvioDetectEn;
  Pcr.WriteRegister(RegOcpctl, Mask, 0);
  Mask := SdVdd3OcpIntEn or SdVdd3DetectEn;
  Pcr.WriteRegister(Rts5264OcpVdd3Ctl, Mask, 0);
  Mask := Rts5264OvpIntEn or Rts5264OvpDetectEn;
  Pcr.WriteRegister(Rts5264OvpCtl, Mask, 0);
  Pcr.WriteRegister(Rts5264Ldo1Cfg0, Rts5264Ldo1OcpEn or Rts5264Ldo1OcpLmtEn, 0);
  Pcr.WriteRegister(Rts5264Ldo2Cfg0, Rts5264Ldo2OcpEn or Rts5264Ldo2OcpLmtEn, 0);
  Pcr.WriteRegister(Rts5264Ldo3Cfg0, Rts5264Ldo3OcpEn or Rts5264Ldo3OcpLmtEn, 0);
  Pcr.WriteRegister(Rts5264OvpDet, Rts5264PowVdet, 0);
end;

procedure Rts5264InitOcp(Pcr: TRtsxPcr);
begin
  if Pcr.Option.OcpEn then
  begin
    Pcr.WriteRegister(Rts5264Ldo1Cfg0, Rts5264Ldo1OcpThdMask, Pcr.Option.Sd800mAOcpThd);
    Pcr.WriteRegister(Rts5264Ldo1Cfg0, Rts5264Ldo1OcpLmtThdMask, Rts5264Ldo1LmtThd2000);
    Pcr.WriteRegister(Rts5264Ldo2Cfg0, Rts5264Ldo2OcpThdMask, Rts5264Ldo2OcpThd950);
    Pcr.WriteRegister(Rts5264Ldo2Cfg0, Rts5264Ldo2OcpLmtThdMask, Rts5264Ldo2LmtThd2000);
    Pcr.WriteRegister(Rts5264Ldo3Cfg0, Rts5264Ldo3OcpThdMask, Rts5264Ldo3OcpThd710);
    Pcr.WriteRegister(Rts5264Ldo3Cfg0, Rts5264Ldo3OcpLmtThdMask, Rts5264Ldo3LmtThd1500);
    Pcr.WriteRegister(Rts5264OvpDet, Rts5264TuneVrovMask, Rts5264TuneVrov1v6);
    Pcr.WriteRegister(RegOcpglitch, SdOcpGlitchMask or SdvioOcpGlitchMask, Pcr.HwParam.OcpGlitch);
  end
  else
  begin
    Pcr.WriteRegister(Rts5264Ldo1Cfg0, Rts5264Ldo1OcpEn or Rts5264Ldo1OcpLmtEn, 0);
    Pcr.WriteRegister(Rts5264Ldo2Cfg0, Rts5264Ldo2OcpEn or Rts5264Ldo2OcpLmtEn, 0);
    Pcr.WriteRegister(Rts5264Ldo3Cfg0, Rts5264Ldo3OcpEn or Rts5264Ldo3OcpLmtEn, 0);
    Pcr.WriteRegister(Rts5264OvpDet, Rts5264PowVdet, 0);
  end;
end;

function Rts5264GetOcpstat2(Pcr: TRtsxPcr; out Value: Byte): LongInt;
begin
  Result := Pcr.ReadRegister(Rts5264OcpVdd3Sts, Value);
end;

function Rts5264GetOvpstat(Pcr: TRtsxPcr; out Value: Byte): LongInt;
begin
  Result := Pcr.ReadRegister(Rts5264OvpSts, Value);
end;

procedure Rts5264ClearOcpstat(Pcr: TRtsxPcr);
var
  Mask: Byte;
begin
  Mask := SdOcpIntClr or SdOcClr;
  Mask := Mask or SdvioOcpIntClr or SdvioOcClr;
  Pcr.WriteRegister(RegOcpctl, Mask, Mask);
  Pcr.WriteRegister(Rts5264OcpVdd3Ctl, SdVdd3OcpIntClr or SdVdd3OcClr, SdVdd3OcpIntClr or SdVdd3OcClr);
  Pcr.WriteRegister(Rts5264OvpCtl, Rts5264OvpIntClr or Rts5264OvpClr, Rts5264OvpIntClr or Rts5264OvpClr);
  Pcr.Delay(1000);
  Pcr.WriteRegister(RegOcpctl, Mask, 0);
  Pcr.WriteRegister(Rts5264OcpVdd3Ctl, SdVdd3OcpIntClr or SdVdd3OcClr, 0);
  Pcr.WriteRegister(Rts5264OvpCtl, Rts5264OvpIntClr or Rts5264OvpClr, 0);
end;

procedure Rts5264ProcessOcp(Pcr: TRtsxPcr);
var
  Status: Byte;
begin
  if not Pcr.Option.OcpEn then
    Exit;
  Status := 0;
  Pcr.GetOcpstat(Status);
  Pcr.OcpStat := Status;
  Status := 0;
  Rts5264GetOcpstat2(Pcr, Status);
  Pcr.OcpStat2 := Status;
  Status := 0;
  Rts5264GetOvpstat(Pcr, Status);
  Pcr.OvpStat := Status;
  if ((Pcr.OcpStat and (SdOcNow or SdOcEver or SdvioOcNow or SdvioOcEver)) <> 0) or
    ((Pcr.OcpStat2 and (SdVdd3OcNow or SdVdd3OcEver)) <> 0) or
    ((Pcr.OvpStat and (Rts5264OvpNow or Rts5264OvpEver)) <> 0) then
  begin
    Rts5264ClearOcpstat(Pcr);
    Rts5264CardPowerOff(Pcr, RtsxSdCard);
    Pcr.WriteRegister(CardOe, SdOutputEn, 0);
    Pcr.OcpStat := 0;
    Pcr.OcpStat2 := 0;
    Pcr.OvpStat := 0;
  end;
end;

type
  TRts5264AutoloadByte = record
    Address: Word;
    Value: Byte;
  end;

const
  { rts5264_init_from_hw: version B's autoload table when its eFuse
    holds none (efuse_len 0), 0xFF14 to 0xFF23. }
  Rts5264DefaultAutoload: array[0..15] of TRts5264AutoloadByte = (
    (Address: $FF14; Value: $79), (Address: $FF15; Value: $FF),
    (Address: $FF16; Value: $3D), (Address: $FF17; Value: $FE),
    (Address: $FF18; Value: $5B), (Address: $FF19; Value: $FF),
    (Address: $FF1A; Value: $3E), (Address: $FF1B; Value: $FE),
    (Address: $FF1C; Value: $00), (Address: $FF1D; Value: $FF),
    (Address: $FF1E; Value: $3F), (Address: $FF1F; Value: $FE),
    (Address: $FF20; Value: $81), (Address: $FF21; Value: $FF),
    (Address: $FF22; Value: $3C), (Address: $FF23; Value: $FE));

procedure Rts5264InitFromHw(Pcr: TRtsxPcr);
var
  Value1, Value2: LongWord;
  Poll, Index: LongInt;
  SettingReg1, SettingReg2, PhyValue: Word;
  Valid, EfuseValid, Status, EfuseLength: Byte;
begin
  Pcr.WriteRegister(Rts5264RegPmeForceCtl, RegEfusePor or RegEfusePowerMask, RegEfusePor or RegEfusePoweron);
  Pcr.Delay(1);
  Pcr.WriteRegister(Rts5264EfuseAddr, Rts5264EfuseAddrMask, $00);
  Pcr.WriteRegister(Rts5264EfuseCtl, Rts5264EfuseEnable or Rts5264EfuseModeMask, Rts5264EfuseEnable);
  { Wait transfer end. }
  Poll := 0;
  while Poll < MaxRwRegCnt do
  begin
    Status := 0;
    Pcr.ReadRegister(Rts5264EfuseCtl, Status);
    if (Status and $80) = 0 then
      Break;
    Inc(Poll);
  end;
  Status := 0;
  Pcr.ReadRegister(Rts5264EfuseReadData, Status);
  EfuseLength := (Status and $70) shr 4;
  EfuseValid := (Status and $0C) shr 2;
  Value2 := 0;
  Pcr.ReadConfigDword(PcrSettingReg2, Value2);
  { 0x816. }
  Valid := Byte((Value2 shr 16) and $03);
  Pcr.WriteRegister(Rts5264RegPmeForceCtl, RegEfusePor, 0);
  if Pcr.IsVersion(RtsxPid5264, Rts5264IcVerB) then
  begin
    Pcr.WriteConfigDword($718, $0007C000);
    Pcr.WriteRegister(AutoloadCfgBase, $FF, $88);
    PhyValue := 0;
    Pcr.ReadPhyRegister(AlternatePhyRev0, PhyValue);
    PhyValue := PhyValue and $FFFD;
    if EfuseLength = 0 then
    begin
      Pcr.WriteRegister(Rts5264FwCfgInfo2, $0F, $0F);
      for Index := Low(Rts5264DefaultAutoload) to High(Rts5264DefaultAutoload) do
        Pcr.WriteRegister(Rts5264DefaultAutoload[Index].Address, $FF, Rts5264DefaultAutoload[Index].Value);
    end;
    Pcr.WriteRegister($FF24, $FF, $79);
    Pcr.WriteRegister($FF25, $FF, $5B);
    Pcr.WriteRegister($FF26, $FF, $00);
    Pcr.WriteRegister($FF27, $FF, $40);
    Pcr.WriteRegister($FF28, $FF, Byte(PhyValue));
    Pcr.WriteRegister($FF29, $FF, Byte(PhyValue shr 8));
    Pcr.WriteRegister($FF2A, $FF, $19);
    Pcr.WriteRegister($FF2B, $FF, $40);
    Pcr.WriteRegister($FF2C, $FF, $20);
    Pcr.WriteRegister($FF2D, $FF, $DA);
    Pcr.WriteRegister($FF2E, $FF, $0A);
    Pcr.WriteRegister($FF2F, $FF, $40);
    Pcr.WriteRegister($FF30, $FF, $20);
    Pcr.WriteRegister($FF31, $FF, $D2);
    Pcr.WriteRegister($FF32, $FF, $0A);
    Pcr.WriteRegister($FF33, $FF, $40);
  end
  else
    Pcr.WriteRegister(AutoloadCfgBase, $80, $80);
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
  if not Rts5264VendorSettingValid(Value2) then
    Exit;
  Pcr.Rtd3En := Rts5264RegToRtd3(Value2);
  if Rts5264RegCheckReverseSocket(Value2) then
  begin
    if IsVersionHigherThan(Pcr, RtsxPid5264, Rts5264IcVerB) then
      Pcr.Option.SdCdReverseEn := 1
    else
      Pcr.Flags := Pcr.Flags or PcrReverseSocket;
  end;
  if Rts5264RegCheckWpReverse(Value2) and IsVersionHigherThan(Pcr, RtsxPid5264, Rts5264IcVerB) then
    Pcr.Option.SdWpReverseEn := 1;
  Value1 := 0;
  Pcr.ReadConfigDword(SettingReg1, Value1);
  Pcr.AspmEn := Rts5264RegToAspm(Value1);
  Pcr.Sd30DriveSel1v8 := Rts5264RegToSd30DriveSel1v8(Value1);
  Pcr.Sd30DriveSel3v3 := Rts5264RegToSd30DriveSel3v3(Value1);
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

procedure Rts5264InitFromCfg(Pcr: TRtsxPcr);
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

function Rts5264ExtraInitHw(Pcr: TRtsxPcr): LongInt;
begin
  Pcr.WriteRegister(Rts5264AutoloadCfg1, CdResumeEnMask, CdResumeEnMask);
  Pcr.WriteRegister(RegVref, PwdSuspndEn, PwdSuspndEn);
  Rts5264InitFromCfg(Pcr);
  Rts5264InitFromHw(Pcr);
  { Power off efuse. }
  Pcr.WriteRegister(Rts5264RegPmeForceCtl, RegEfusePowerMask, RegEfusePoweroff);
  Pcr.WriteRegister(Rts5264AutoloadCfg2, Rts5264ChipRstNSel, 0);
  Pcr.WriteRegister(Rts5264RegLdo12Cfg, Rts5264Ldo12SrMask, Rts5264Ldo12Sr00Ms);
  Pcr.WriteRegister(Cdgw, $FF, $01);
  Pcr.WriteRegister(Rts5264CkmuxMbiasPwr, Rts5264PowCkmux, Rts5264PowCkmux);
  Pcr.WriteRegister(Rts5264CmdOeStartEarly, Rts5264CmdOeEarlyEn or Rts5264CmdOeEarlyCycleMask,
    Rts5264CmdOeEarlyEn);
  Pcr.WriteRegister(Rts5264DatOeStartEarly, Rts5264DatOeEarlyEn or Rts5264DatOeEarlyCycleMask,
    Rts5264DatOeEarlyEn);
  Pcr.WriteRegister(SscDivN0, $FF, $5D);
  Pcr.WriteRegister(Rts5264PwrCut, Rts5264CfgMemPd, Rts5264CfgMemPd);
  Pcr.WriteRegister(L1subConfig1, AuxClkActiveSelMask, MacCkswDone);
  Pcr.WriteRegister(L1subConfig3, $FF, 0);
  Pcr.WriteRegister(Rts5264AutoloadCfg4, Rts5264AuxClk16mEn, 0);
  { Release PRSNT#. }
  Pcr.WriteRegister(Rts5264AutoloadCfg4, Rts5264ForcePrsntLow, 0);
  Pcr.WriteRegister(PclkCtl, PclkModeSel, PclkModeSel);
  { LED shine disabled, set initial shine cycle period. }
  Pcr.WriteRegister(OltLedCtl, $0F, $02);
  { Configure driving. }
  Rts5264FillDriving(Pcr, Output3v3);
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
  Pcr.WriteRegister(PwdSuspendEn, $FF, $FF);
  Pcr.WriteRegister(Rbctl, UAutoDmaEnMask, 0);
  Pcr.WriteRegister(Rts5264AutoloadCfg4, Rts5264FHighRcMask, Rts5264FHighRc400k);
  if Pcr.Rtd3En <> 0 then
  begin
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts5264RegPmeForceCtl, ForcePmControl or ForcePmValue, 0);
  end
  else
  begin
    Pcr.WriteRegister(Pcr.RegPmCtrl3, $01, $00);
    Pcr.WriteRegister(Rts5264RegPmeForceCtl, ForcePmControl or ForcePmValue, ForcePmControl);
  end;
  Pcr.WriteRegister(Pcr.RegPmCtrl3, D3DelinkModeEn, $00);
  { Clear Enter RTD3_cold Information. }
  Pcr.WriteRegister(Rts5264FwCtl, Rts5264InformRtd3Cold, 0);
  Result := 0;
end;

function Rts5264OptimizePhy(Pcr: TRtsxPcr): LongInt;
var
  Value: Word;
begin
  if (Pcr.SubsystemVendorId = $1028) and (Pcr.SubsystemDeviceId = $0CE1) then
  begin
    Value := 0;
    Pcr.ReadPhyRegister(AlternatePhyRev0, Value);
    if (Value and $FE00) > $3800 then
      Pcr.UpdatePhy(AlternatePhyRev0, $1FF, $3800);
  end;
  if Pcr.IsVersion(RtsxPid5264, Rts5264IcVerB) then
    Pcr.WritePhyRegister($00, $5B79);
  Result := 0;
end;

procedure Rts5264EnableAspm(Pcr: TRtsxPcr; Enable: Boolean);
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

procedure Rts5264DisableAspm(Pcr: TRtsxPcr; Enable: Boolean);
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

procedure Rts5264SetAspm(Pcr: TRtsxPcr; Enable: Boolean);
begin
  if Enable then
    Rts5264EnableAspm(Pcr, True)
  else
    Rts5264DisableAspm(Pcr, False);
end;

procedure Rts5264SetL1offCfgSubD0(Pcr: TRtsxPcr; Active: LongInt);
var
  Interrupt: LongWord;
  Present: Boolean;
  AspmL11, AspmL12: Boolean;
  Value: Byte;
begin
  Interrupt := Pcr.ReadL(RtsxBipr);
  Present := (Interrupt and SdExist) <> 0;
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

const
  { rts5264_pci_switch_clock's depth[], by RTSX_SSC_DEPTH_*; Linux's
    table has no entry past RTSX_SSC_DEPTH_500K, read here as none. }
  Rts5264SscDepths: array[0..4] of Byte = (
    0, Rts5264SscDepth4m, Rts5264SscDepth2m, Rts5264SscDepth1m, Rts5264SscDepth512k);

function Rts5264PciSwitchClock(Pcr: TRtsxPcr; CardClock: LongWord; SscDepth: Byte; InitialMode, DoubleClock,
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
  if SscDepth <= High(Rts5264SscDepths) then
    SscDepth := Rts5264SscDepths[SscDepth]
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
        SscDepth := Rts5264SscDepth8m;
    end
    else if Divider = ClkDiv4 then
    begin
      if SscDepth > 2 then
        Dec(SscDepth, 2)
      else
        SscDepth := Rts5264SscDepth8m;
    end
    else if Divider = ClkDiv8 then
    begin
      if SscDepth > 3 then
        Dec(SscDepth, 3)
      else
        SscDepth := Rts5264SscDepth8m;
    end;
  end
  else
    SscDepth := 0;
  Pcr.InitCmd;
  Pcr.AddCmd(WriteRegCmd, ClkCtl, ChangeClk, ChangeClk);
  Pcr.AddCmd(WriteRegCmd, ClkDiv, $FF, Byte((Divider shl 4) or McuCount));
  Pcr.AddCmd(WriteRegCmd, SscCtl1, SscRstb, 0);
  Pcr.AddCmd(WriteRegCmd, SscCtl2, SscDepthMask, SscDepth);
  Pcr.AddCmd(WriteRegCmd, SscDivN0, $FF, Byte(N));
  if Pcr.IsVersion(RtsxPid5264, Rts5264IcVerA) then
  begin
    Pcr.AddCmd(WriteRegCmd, SscCtl1, SscRstb, 0);
    Pcr.AddCmd(WriteRegCmd, Rts5264CardClkSrc2, Rts5264RegBigKvcoA, 0);
  end
  else
  begin
    Pcr.AddCmd(WriteRegCmd, SscCtl1, SscRstb, SscRstb);
    Pcr.AddCmd(WriteRegCmd, Rts5264SysDummy1, Rts5264RegBigKvco, 0);
  end;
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
  Result := Pcr.WriteRegister(ClkCtl, ChangeClk, 0);
  if Result < 0 then
    Exit;
  Pcr.CurClock := LongWord(Clock);
  Result := 0;
end;

procedure Rts5264InitParams(Pcr: TRtsxPcr);
var
  Value: Byte;
begin
  Pcr.ExtraCaps := ExtraCapsSdSdr50 or ExtraCapsSdSdr104;
  Pcr.ExtraCaps := Pcr.ExtraCaps or ExtraCapsNoMmc;
  Value := 0;
  Pcr.ReadRegister(Rts5264FwStatus, Value);
  if (Value and Rts5264ExpressLinkFailMask) = 0 then
    Pcr.ExtraCaps := Pcr.ExtraCaps or ExtraCapsSdExpress;
  Pcr.NumSlots := 1;
  { rts5264_pcr_ops. }
  Pcr.Ops := Default(TRtsxPcrOperations);
  Pcr.Ops.TurnOnLed := @Rts5264TurnOnLed;
  Pcr.Ops.TurnOffLed := @Rts5264TurnOffLed;
  Pcr.Ops.ExtraInitHw := @Rts5264ExtraInitHw;
  Pcr.Ops.OptimizePhy := @Rts5264OptimizePhy;
  Pcr.Ops.EnableAutoBlink := @Rts5264EnableAutoBlink;
  Pcr.Ops.DisableAutoBlink := @Rts5264DisableAutoBlink;
  Pcr.Ops.CardPowerOn := @Rts5264CardPowerOn;
  Pcr.Ops.CardPowerOff := @Rts5264CardPowerOff;
  Pcr.Ops.SwitchOutputVoltage := @Rts5264SwitchOutputVoltage;
  Pcr.Ops.ForcePowerDown := @Rts5264ForcePowerDown;
  Pcr.Ops.StopCmd := @Rts5264StopCmd;
  Pcr.Ops.SetAspm := @Rts5264SetAspm;
  Pcr.Ops.SetL1offCfgSubD0 := @Rts5264SetL1offCfgSubD0;
  Pcr.Ops.EnableOcp := @Rts5264EnableOcp;
  Pcr.Ops.DisableOcp := @Rts5264DisableOcp;
  Pcr.Ops.InitOcp := @Rts5264InitOcp;
  Pcr.Ops.ProcessOcp := @Rts5264ProcessOcp;
  Pcr.Ops.ClearOcpstat := @Rts5264ClearOcpstat;
  { rtsx_pci_switch_clock goes to rts5264_pci_switch_clock for this id. }
  Pcr.SwitchClockOfChip := @Rts5264PciSwitchClock;
  Pcr.Flags := 0;
  Pcr.CardDriveSelect := RtsxCardDriveDefault;
  Pcr.Sd30DriveSel1v8 := $00;
  Pcr.Sd30DriveSel3v3 := $00;
  Pcr.AspmEn := AspmL1En;
  Pcr.AspmMode := AspmModeReg;
  Pcr.TxInitialPhase := SetClockPhase(24, 24, 11);
  Pcr.RxInitialPhase := SetClockPhase(24, 6, 5);
  Pcr.IcVersion := Rts5264GetIcVersion(Pcr);
  Pcr.SdPullCtlEnableTbl := @Rts5264SdPullCtlEnableTbl[0];
  Pcr.SdPullCtlDisableTbl := @Rts5264SdPullCtlDisableTbl[0];
  Pcr.RegPmCtrl3 := Rts5264AutoloadCfg3;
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
  Pcr.HwParam.InterruptEn := Pcr.HwParam.InterruptEn or (SdOcIntEn or SdOvpIntEn);
  Pcr.HwParam.OcpGlitch := SdOcpGlitch800u or SdvioOcpGlitch800u;
  Pcr.Option.Sd800mAOcpThd := Rts5264Ldo1OcpThd1150;
  Pcr.Option.SdCdReverseEn := 0;
  Pcr.Option.SdWpReverseEn := 0;
end;

end.
