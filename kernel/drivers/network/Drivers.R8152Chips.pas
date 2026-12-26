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
  The r8152 chip versions' routines (Linux 7.3.7's drivers/net/usb/
  r8152.c): rtl_ops for each family (init, enable, disable, up, down,
  unload, in_nway, hw_phy_cfg, autosuspend_en, change_mtu) dispatched
  by TR8152.Ops as rtl_ops_init sets them, rtl8152_set_speed,
  set_carrier, the PHY settings of the RTL8152, RTL8153, RTL8153B and
  RTL8153C, and the inits of the RTL8152 and RTL8153 families. The
  RTL8156 and RTL8157 PHY settings and init are Drivers.R8152Chips8156.
}
unit Drivers.R8152Chips;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.R8152Registers,
  Drivers.R8152Access;

{ tp->rtl_ops.*. }
procedure RtlOpsInit(Chip: PR8152);
function RtlOpsEnable(Chip: PR8152): LongInt;
procedure RtlOpsDisable(Chip: PR8152);
procedure RtlOpsUp(Chip: PR8152);
procedure RtlOpsDown(Chip: PR8152);
procedure RtlOpsUnload(Chip: PR8152);
function RtlOpsInNway(Chip: PR8152): Boolean;
procedure RtlOpsHwPhyCfg(Chip: PR8152);
procedure RtlOpsAutosuspendEn(Chip: PR8152; Enable: Boolean);
procedure RtlOpsChangeMtu(Chip: PR8152);

function Rtl8152SetSpeed(Chip: PR8152; Autoneg: Byte; Speed: LongWord; Duplex: Byte;
  Advertising: LongWord): LongInt;
{ set_carrier: the link from BMSR, the carrier on (enable, receiving,
  the filter) or off (disable). }
procedure SetCarrier(Chip: PR8152);
procedure RtlTallyReset(Chip: PR8152);
procedure R8153FirstInit(Chip: PR8152);
procedure R8153EnterOob(Chip: PR8152);
procedure Rtl8153Disable(Chip: PR8152);
procedure R8156FcParameter(Chip: PR8152);
function Rtl8156Enable(Chip: PR8152): LongInt;
procedure Rtl8156Disable(Chip: PR8152);
procedure R8156MdioForceMode(Chip: PR8152);
procedure Rtl8153ChangeMtu(Chip: PR8152);
procedure Rtl8156ChangeMtu(Chip: PR8152);

implementation

uses
  Drivers.R8152Hardware,
  Drivers.R8152Firmware,
  Drivers.R8152Chips8156;

{ --- rtl8152_set_speed ----------------------------------------------------------- }

function Rtl8152SetSpeed(Chip: PR8152; Autoneg: Byte; Speed: LongWord; Duplex: Byte;
  Advertising: LongWord): LongInt;
var
  Bmcr, Original, Value: Word;
  Support: LongWord;
  Index: LongInt;
begin
  Result := 0;
  Bmcr := 0;
  if Autoneg = AutonegDisable then
  begin
    if (Duplex <> DuplexHalf) and (Duplex <> DuplexFull) then
      Exit(ErrorInvalid);
    case Speed of
      Speed10:
        begin
          Bmcr := BmcrSpeed10;
          if Duplex = DuplexFull then
          begin
            Bmcr := Bmcr or BmcrFullDuplex;
            Chip^.UpsInfo.SpeedDuplex := Force10MFull;
          end
          else
            Chip^.UpsInfo.SpeedDuplex := Force10MHalf;
        end;
      Speed100:
        begin
          Bmcr := BmcrSpeed100;
          if Duplex = DuplexFull then
          begin
            Bmcr := Bmcr or BmcrFullDuplex;
            Chip^.UpsInfo.SpeedDuplex := Force100MFull;
          end
          else
            Chip^.UpsInfo.SpeedDuplex := Force100MHalf;
        end;
      Speed1000:
        if Chip^.SupportsGmii then
        begin
          Bmcr := BmcrSpeed1000 or BmcrFullDuplex;
          Chip^.UpsInfo.SpeedDuplex := Nway1000MFull;
        end
        else
          Exit(ErrorInvalid);
    else
      Exit(ErrorInvalid);
    end;
  end
  else
  begin
    Support := RtlAdvertised10Half or RtlAdvertised10Full or RtlAdvertised100Half or RtlAdvertised100Full;
    if Chip^.SupportsGmii then
    begin
      Support := Support or RtlAdvertised1000Full;
      if Chip^.Support2500Full then
        Support := Support or RtlAdvertised2500Full;
      if Chip^.Support5000Full then
        Support := Support or RtlAdvertised5000Full;
      if Chip^.Support10000Full then
        Support := Support or RtlAdvertised10000Full;
    end;
    Advertising := Advertising and Support;
    if Advertising = 0 then
      Exit(ErrorInvalid);
    Original := R8152MdioRead(Chip, MiiAdvertise);
    Value := Original and not Word(Advertise10Half or Advertise10Full or Advertise100Half or Advertise100Full);
    if (Advertising and RtlAdvertised10Half) <> 0 then
    begin
      Value := Value or Advertise10Half;
      Chip^.UpsInfo.SpeedDuplex := Nway10MHalf;
    end;
    if (Advertising and RtlAdvertised10Full) <> 0 then
    begin
      Value := Value or Advertise10Full;
      Chip^.UpsInfo.SpeedDuplex := Nway10MFull;
    end;
    if (Advertising and RtlAdvertised100Half) <> 0 then
    begin
      Value := Value or Advertise100Half;
      Chip^.UpsInfo.SpeedDuplex := Nway100MHalf;
    end;
    if (Advertising and RtlAdvertised100Full) <> 0 then
    begin
      Value := Value or Advertise100Full;
      Chip^.UpsInfo.SpeedDuplex := Nway100MFull;
    end;
    if Original <> Value then
      R8152MdioWrite(Chip, MiiAdvertise, Value);
    if Chip^.SupportsGmii then
    begin
      Original := R8152MdioRead(Chip, MiiCtrl1000);
      Value := Original and not Word(Advertise1000Full or Advertise1000Half);
      if (Advertising and RtlAdvertised1000Full) <> 0 then
      begin
        Value := Value or Advertise1000Full;
        Chip^.UpsInfo.SpeedDuplex := Nway1000MFull;
      end;
      if Original <> Value then
        R8152MdioWrite(Chip, MiiCtrl1000, Value);
    end;
    if Chip^.Support2500Full or Chip^.Support5000Full or Chip^.Support10000Full then
    begin
      Original := OcpRegRead(Chip, Ocp10gbtCtrl);
      Value := Original and not Word(MdioAn10GbtCtrlAdv2500 or MdioAn10GbtCtrlAdv5G or MdioAn10GbtCtrlAdv10G);
      if (Advertising and RtlAdvertised2500Full) <> 0 then
      begin
        Value := Value or MdioAn10GbtCtrlAdv2500;
        Chip^.UpsInfo.SpeedDuplex := Nway2500MFull;
      end;
      if (Advertising and RtlAdvertised5000Full) <> 0 then
      begin
        Value := Value or MdioAn10GbtCtrlAdv5G;
        Chip^.UpsInfo.SpeedDuplex := Nway5000MFull;
      end;
      if (Advertising and RtlAdvertised10000Full) <> 0 then
      begin
        Value := Value or MdioAn10GbtCtrlAdv10G;
        Chip^.UpsInfo.SpeedDuplex := Nway10000MFull;
      end;
      if Original <> Value then
        OcpRegWrite(Chip, Ocp10gbtCtrl, Value);
    end;
    Bmcr := BmcrAutonegotiationEnable or BmcrAutonegotiationRestart;
  end;
  if TestAndClearFlag(Chip, FlagPhyReset) then
    Bmcr := Bmcr or BmcrReset;
  R8152MdioWrite(Chip, MiiBmcr, Bmcr);
  if (Bmcr and BmcrReset) <> 0 then
    for Index := 0 to 49 do
    begin
      ChipSleepMilliseconds(Chip, 20);
      if (R8152MdioRead(Chip, MiiBmcr) and BmcrReset) = 0 then
        Break;
    end;
end;

{ --- up and down ------------------------------------------------------------------ }

procedure Rtl8152Up(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8152AldpsEn(Chip, False);
  R8152bExitOob(Chip);
  R8152AldpsEn(Chip, True);
end;

procedure DropTx(Chip: PR8152);
begin
  if Assigned(Chip^.Host.StopTx) then
    Chip^.Host.StopTx(Chip^.Host.Context);
end;

procedure Rtl8152Down(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
  begin
    DropTx(Chip);
    Exit;
  end;
  R8152PowerCutEn(Chip, False);
  R8152AldpsEn(Chip, False);
  R8152bEnterOob(Chip);
  R8152AldpsEn(Chip, True);
end;

procedure Rtl8153ChangeMtu(Chip: PR8152);
begin
  OcpWriteWord(Chip, McuTypePla, PlaRms, MtuToSize(Chip^.Mtu));
  OcpWriteByte(Chip, McuTypePla, PlaMtps, MtpsJumbo);
end;

procedure R8153FirstInit(Chip: PR8152);
begin
  RxdyGatedEn(Chip, True);
  R8153TeredoOff(Chip);
  OcpDwordClearBits(Chip, McuTypePla, PlaRcr, RcrAcptAll);
  Rtl8152NicReset(Chip);
  RtlResetBmu(Chip);
  OcpByteClearBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  OcpWordClearBits(Chip, McuTypePla, PlaSffSts7, McuBorwEn);
  WaitOobLinkListReady(Chip);
  OcpWordSetBits(Chip, McuTypePla, PlaSffSts7, ReInitLl);
  WaitOobLinkListReady(Chip);
  RtlRxVlanEn(Chip, Chip^.RxVlanOffload);
  Rtl8153ChangeMtu(Chip);
  OcpWordSetBits(Chip, McuTypePla, PlaTcr0, Tcr0AutoFifo);
  Rtl8152NicReset(Chip);
  { rx share fifo credit full threshold }
  OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl0, RxfifoThr1Normal);
  OcpWriteWord(Chip, McuTypePla, PlaRxfifoCtrl1, RxfifoThr2Normal);
  OcpWriteWord(Chip, McuTypePla, PlaRxfifoCtrl2, RxfifoThr3Normal);
  { TX share fifo free credit full threshold }
  OcpWriteDword(Chip, McuTypePla, PlaTxfifoCtrl, TxfifoThrNormal2);
end;

procedure R8153EnterOob(Chip: PR8152);
begin
  OcpByteClearBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  { RX FIFO settings for OOB }
  OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl0, RxfifoThr1Oob);
  OcpWriteWord(Chip, McuTypePla, PlaRxfifoCtrl1, RxfifoThr2Oob);
  OcpWriteWord(Chip, McuTypePla, PlaRxfifoCtrl2, RxfifoThr3Oob);
  RtlDisable(Chip);
  RtlResetBmu(Chip);
  WaitOobLinkListReady(Chip);
  OcpWordSetBits(Chip, McuTypePla, PlaSffSts7, ReInitLl);
  WaitOobLinkListReady(Chip);
  OcpWriteWord(Chip, McuTypePla, PlaRms, 1522);
  OcpWriteByte(Chip, McuTypePla, PlaMtps, MtpsDefault);
  case Chip^.Version of
    RtlVer03, RtlVer04, RtlVer05, RtlVer06:
      OcpWordClearBits(Chip, McuTypePla, PlaTeredoCfg, TeredoWakeMask);
    RtlVer08, RtlVer09, RtlVer14:
      { The teredo wake type (bits 15 to 8) zero, its write-1-to-clear
        events (7 to 0) cleared. }
      OcpWriteWord(Chip, McuTypePla, PlaTeredoWakeBase, $00FF);
  end;
  RtlRxVlanEn(Chip, True);
  OcpWordSetBits(Chip, McuTypePla, PlaBdcCr, AldpsProxyMode);
  OcpByteSetBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob or DisMcuClroob);
  OcpWordSetBits(Chip, McuTypePla, PlaSffSts7, McuBorwEn);
  RxdyGatedEn(Chip, False);
  OcpDwordSetBits(Chip, McuTypePla, PlaRcr, RcrApm or RcrAm or RcrAb);
end;

procedure Rtl8153Disable(Chip: PR8152);
begin
  R8153AldpsEn(Chip, False);
  RtlDisable(Chip);
  RtlResetBmu(Chip);
  R8153AldpsEn(Chip, True);
end;

function AlignTo(Value, Alignment: LongWord): LongWord;
begin
  Result := (Value + Alignment - 1) and not (Alignment - 1);
end;

{ fc_pause_on_auto, fc_pause_off_auto. }
function FcPauseOnAuto(Chip: PR8152): LongWord;
begin
  Result := AlignTo(MtuToSize(Chip^.Mtu), 1024) + 6 * 1024;
end;

function FcPauseOffAuto(Chip: PR8152): LongWord;
begin
  Result := AlignTo(MtuToSize(Chip^.Mtu), 1024) + 14 * 1024;
end;

procedure R8156FcParameter(Chip: PR8152);
var
  PauseOn, PauseOff: LongWord;
begin
  if Chip^.FlowControlPauseOn <> 0 then
    PauseOn := Chip^.FlowControlPauseOn
  else
    PauseOn := FcPauseOnAuto(Chip);
  if Chip^.FlowControlPauseOff <> 0 then
    PauseOff := Chip^.FlowControlPauseOff
  else
    PauseOff := FcPauseOffAuto(Chip);
  OcpWriteWord(Chip, McuTypePla, PlaRxFifoFullStatus, PauseOn div 16);
  OcpWriteWord(Chip, McuTypePla, PlaRxFifoEmpty, PauseOff div 16);
end;

function Rtl8156Enable(Chip: PR8152): LongInt;
var
  Speed: Word;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit(ErrorNoDevice);
  if Chip^.Version < RtlVer12 then
    R8156FcParameter(Chip);
  SetTxQlen(Chip);
  RtlSetEeePlus(Chip);
  if (Chip^.Version >= RtlVer12) and (Chip^.Version <= RtlVer17) then
    OcpWordClearBits(Chip, McuTypeUsb, UsbRxAggrNum, RxAggrNumMask);
  R8153SetRxEarlyTimeout(Chip);
  R8153SetRxEarlySize(Chip);
  Speed := Rtl8152GetSpeed(Chip);
  RtlSetIfg(Chip, Speed);
  if Chip^.Version >= RtlVer16 then
    Exit(RtlEnable(Chip));
  if (Speed and Speed2500bps) <> 0 then
    OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl4, IdleSpdwnEn)
  else
    OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl4, IdleSpdwnEn);
  if Chip^.Version < RtlVer12 then
  begin
    if (Speed and Speed1000bps) <> 0 then
      OcpWriteWord(Chip, McuTypePla, PlaEeeTxtwsys, $11)
    else if (Speed and Speed500bps) <> 0 then
      OcpWriteWord(Chip, McuTypePla, PlaEeeTxtwsys, $3D);
  end;
  if Chip^.UsbSpeed = UsbSpeedHighValue then
  begin
    { USB B45Eh bits 3:0, l1_nyet_hird }
    if IsFlowControl(Speed) then
      OcpWordW0W1(Chip, McuTypeUsb, UsbL1Ctrl, $F, $F)
    else
      OcpWordW0W1(Chip, McuTypeUsb, UsbL1Ctrl, $F, $1);
  end;
  OcpWordClearBits(Chip, McuTypeUsb, UsbFwTask, FcPatchTask);
  ChipSleepRange(Chip, 1000, 2000);
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwTask, FcPatchTask);
  Result := RtlEnable(Chip);
end;

procedure Rtl8156Disable(Chip: PR8152);
begin
  OcpWriteWord(Chip, McuTypePla, PlaRxFifoFullStatus, 0);
  OcpWriteWord(Chip, McuTypePla, PlaRxFifoEmpty, 0);
  Rtl8153Disable(Chip);
end;

procedure Rtl8153Up(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153U1u2en(Chip, False);
  R8153U2p3en(Chip, False);
  R8153AldpsEn(Chip, False);
  R8153FirstInit(Chip);
  OcpByteSetBits(Chip, McuTypePla, PlaConfig6, LanwakeClrEn);
  OcpByteClearBits(Chip, McuTypePla, PlaLwakeCtrlReg, LanwakePin);
  OcpWordClearBits(Chip, McuTypeUsb, UsbSsphylink1, DelayPhyPwrChg);
  R8153AldpsEn(Chip, True);
  if not (Chip^.Version in [RtlVer03, RtlVer04]) then
    R8153U2p3en(Chip, True);
  R8153U1u2en(Chip, True);
end;

procedure Rtl8153Down(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
  begin
    DropTx(Chip);
    Exit;
  end;
  OcpByteClearBits(Chip, McuTypePla, PlaConfig6, LanwakeClrEn);
  R8153U1u2en(Chip, False);
  R8153U2p3en(Chip, False);
  R8153PowerCutEn(Chip, False);
  R8153AldpsEn(Chip, False);
  R8153EnterOob(Chip);
  R8153AldpsEn(Chip, True);
end;

procedure Rtl8153bUp(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153bU1u2en(Chip, False);
  R8153U2p3en(Chip, False);
  R8153AldpsEn(Chip, False);
  R8153FirstInit(Chip);
  OcpWriteDword(Chip, McuTypeUsb, UsbRxBufTh, RxThrB);
  OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl3, PlaMcuSpdwnEn);
  R8153AldpsEn(Chip, True);
  if Chip^.UsbSpeed >= UsbSpeedSuperValue then
    R8153bU1u2en(Chip, True);
end;

procedure Rtl8153bDown(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
  begin
    DropTx(Chip);
    Exit;
  end;
  OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl3, PlaMcuSpdwnEn);
  R8153bU1u2en(Chip, False);
  R8153U2p3en(Chip, False);
  R8153bPowerCutEn(Chip, False);
  R8153AldpsEn(Chip, False);
  R8153EnterOob(Chip);
  R8153AldpsEn(Chip, True);
end;

procedure Rtl8153cChangeMtu(Chip: PR8152);
begin
  OcpWriteWord(Chip, McuTypePla, PlaRms, MtuToSize(Chip^.Mtu));
  OcpWriteByte(Chip, McuTypePla, PlaMtps, 10 * 1024 div 64);
  OcpWriteWord(Chip, McuTypePla, PlaTxfifoCtrl, 512 div 64);
  { The transmit FIFO's free credit threshold, else the FIFO is too
    small for a jumbo frame. }
  if Chip^.Mtu < 8000 then
    OcpWriteWord(Chip, McuTypePla, PlaTxfifoFull, 2048 div 8)
  else
    OcpWriteWord(Chip, McuTypePla, PlaTxfifoFull, 900 div 8);
end;

procedure Rtl8153cUp(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153bU1u2en(Chip, False);
  R8153U2p3en(Chip, False);
  R8153AldpsEn(Chip, False);
  RxdyGatedEn(Chip, True);
  R8153TeredoOff(Chip);
  OcpDwordClearBits(Chip, McuTypePla, PlaRcr, RcrAcptAll);
  Rtl8152NicReset(Chip);
  RtlResetBmu(Chip);
  OcpByteClearBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  OcpWordClearBits(Chip, McuTypePla, PlaSffSts7, McuBorwEn);
  WaitOobLinkListReady(Chip);
  OcpWordSetBits(Chip, McuTypePla, PlaSffSts7, ReInitLl);
  WaitOobLinkListReady(Chip);
  RtlRxVlanEn(Chip, Chip^.RxVlanOffload);
  Rtl8153cChangeMtu(Chip);
  Rtl8152NicReset(Chip);
  { rx share fifo credit full threshold }
  OcpWriteByte(Chip, McuTypePla, PlaRxfifoCtrl0, $02);
  OcpWriteByte(Chip, McuTypePla, PlaRxfifoFull, $08);
  OcpWriteWord(Chip, McuTypePla, PlaRxfifoCtrl1, RxfifoThr2Normal);
  OcpWriteWord(Chip, McuTypePla, PlaRxfifoCtrl2, RxfifoThr3Normal);
  OcpWriteDword(Chip, McuTypeUsb, UsbRxBufTh, RxThrB);
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrConfig);
  OcpWordSetBits(Chip, McuTypePla, PlaConfig34, 1 shl 8);
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrNoraml);
  OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl3, PlaMcuSpdwnEn);
  R8153AldpsEn(Chip, True);
  R8153bU1u2en(Chip, True);
end;

procedure Rtl8156ChangeMtu(Chip: PR8152);
var
  RxMaximumSize: LongWord;
begin
  RxMaximumSize := MtuToSize(Chip^.Mtu);
  OcpWriteWord(Chip, McuTypePla, PlaRms, RxMaximumSize);
  OcpWriteByte(Chip, McuTypePla, PlaMtps, MtpsJumbo);
  R8156FcParameter(Chip);
  { TX share fifo free credit full threshold }
  OcpWriteWord(Chip, McuTypePla, PlaTxfifoCtrl, 512 div 64);
  OcpWriteWord(Chip, McuTypePla, PlaTxfifoFull, AlignTo(RxMaximumSize + Chip^.TxDescSize, 1024) div 16);
end;

procedure Rtl8156Up(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153bU1u2en(Chip, False);
  if Chip^.Version < RtlVer16 then
    R8153U2p3en(Chip, False);
  R8153AldpsEn(Chip, False);
  RxdyGatedEn(Chip, True);
  R8153TeredoOff(Chip);
  OcpDwordClearBits(Chip, McuTypePla, PlaRcr, RcrAcptAll);
  Rtl8152NicReset(Chip);
  RtlResetBmu(Chip);
  OcpByteClearBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  if Chip^.Version >= RtlVer16 then
    OcpWordClearBits(Chip, McuTypePla, PlaRcr1, 1 shl 3);
  OcpWordClearBits(Chip, McuTypePla, PlaSffSts7, McuBorwEn);
  RtlRxVlanEn(Chip, Chip^.RxVlanOffload);
  Rtl8156ChangeMtu(Chip);
  if Chip^.Version in [RtlTest01, RtlVer10, RtlVer11] then
    OcpWordSetBits(Chip, McuTypeUsb, UsbBmuConfig, ActOdma);
  { share FIFO settings }
  OcpWordW0W1(Chip, McuTypePla, PlaRxfifoFull, RxfifoFullMask, $08);
  OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl3, PlaMcuSpdwnEn);
  if Chip^.Version < RtlVer16 then
    OcpWordClearBits(Chip, McuTypeUsb, UsbSpeedOption, RgPwrdnEn or AllSpeedOff);
  OcpWriteDword(Chip, McuTypeUsb, UsbRxBufTh, $00600400);
  if Chip^.SavedWolOptions <> RtlGetWol(Chip) then
  begin
    ChipLog(Chip, 'wol setting is changed', 0);
    RtlSetWol(Chip, Chip^.SavedWolOptions);
  end;
  R8153AldpsEn(Chip, True);
  if Chip^.Version < RtlVer16 then
    R8153U2p3en(Chip, True);
  if (Chip^.Version < RtlVer16) and (Chip^.UsbSpeed >= UsbSpeedSuperValue) then
    R8153bU1u2en(Chip, True);
end;

procedure Rtl8156Down(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
  begin
    DropTx(Chip);
    Exit;
  end;
  OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl3, PlaMcuSpdwnEn);
  R8153bU1u2en(Chip, False);
  if Chip^.Version < RtlVer16 then
  begin
    R8153U2p3en(Chip, False);
    R8153bPowerCutEn(Chip, False);
  end;
  R8153AldpsEn(Chip, False);
  OcpByteClearBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  { RX FIFO settings for OOB }
  OcpWriteWord(Chip, McuTypePla, PlaRxfifoFull, 64 div 16);
  OcpWriteWord(Chip, McuTypePla, PlaRxFifoFullStatus, 1024 div 16);
  OcpWriteWord(Chip, McuTypePla, PlaRxFifoEmpty, 4096 div 16);
  RtlDisable(Chip);
  RtlResetBmu(Chip);
  OcpWriteWord(Chip, McuTypePla, PlaRms, 1522);
  OcpWriteByte(Chip, McuTypePla, PlaMtps, MtpsDefault);
  { The teredo wake event cleared. }
  OcpWriteWord(Chip, McuTypePla, PlaTeredoWakeBase, $00FF);
  OcpByteSetBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  OcpWordSetBits(Chip, McuTypePla, PlaSffSts7, McuBorwEn);
  RtlRxVlanEn(Chip, True);
  RxdyGatedEn(Chip, False);
  OcpDwordSetBits(Chip, McuTypePla, PlaRcr, RcrApm or RcrAm or RcrAb);
  R8153AldpsEn(Chip, True);
end;

function Rtl8152InNway(Chip: PR8152): Boolean;
var
  NwayState: Word;
begin
  OcpWriteWord(Chip, McuTypePla, PlaOcpGphyBase, $2000);
  Chip^.OcpBase := $2000;
  { the PHY state }
  OcpWriteByte(Chip, McuTypePla, $B014, $4C);
  NwayState := OcpReadWord(Chip, McuTypePla, $B01A);
  { bit 15: TXDIS_STATE, bit 14: ABD_STATE }
  Result := (NwayState and $C000) = 0;
end;

function Rtl8153InNway(Chip: PR8152): Boolean;
var
  PhyState: Word;
begin
  PhyState := OcpRegRead(Chip, OcpPhyState) and $FF;
  Result := not ((PhyState = TxdisState) or (PhyState = AbdState));
end;

procedure R8156MdioForceMode(Chip: PR8152);
var
  Data: Word;
begin
  { A5B4h bit 15: 0 MDIO force mode, 1 MMD force mode. }
  Data := OcpRegRead(Chip, $A5B4);
  if (Data and (1 shl 15)) <> 0 then
  begin
    Data := Data and not Word(1 shl 15);
    OcpRegWrite(Chip, $A5B4, Data);
  end;
end;

procedure SetCarrier(Chip: PR8152);
begin
  if (R8152MdioRead(Chip, MiiBmsr) and BmsrLinkStatus) <> 0 then
  begin
    if not Chip^.CarrierOk then
    begin
      RtlOpsEnable(Chip);
      Chip^.CarrierOk := True;
      if Assigned(Chip^.Host.Carrier) then
        Chip^.Host.Carrier(Chip^.Host.Context, True);
      if Assigned(Chip^.Host.StartRx) then
        Chip^.Host.StartRx(Chip^.Host.Context);
      ClearFlag(Chip, FlagSetRxMode);
      if Assigned(Chip^.Host.ApplyRxMode) then
        Chip^.Host.ApplyRxMode(Chip^.Host.Context);
      ChipLog(Chip, 'carrier on', 0);
    end;
  end
  else
  begin
    if Chip^.CarrierOk then
    begin
      Chip^.CarrierOk := False;
      if Assigned(Chip^.Host.Carrier) then
        Chip^.Host.Carrier(Chip^.Host.Context, False);
      RtlOpsDisable(Chip);
      ChipLog(Chip, 'carrier off', 0);
    end;
    if (Rtl8152GetSpeed(Chip) and SpeedLinkStatus) <> 0 then
    begin
      SetFlag(Chip, FlagLinkChange);
      if Assigned(Chip^.Host.ScheduleLinkChange) then
        Chip^.Host.ScheduleLinkChange(Chip^.Host.Context);
    end;
  end;
end;

procedure RtlTallyReset(Chip: PR8152);
begin
  OcpWordSetBits(Chip, McuTypePla, PlaRsttally, TallyReset);
end;

{ --- PHY settings: RTL8152, RTL8153, RTL8153B, RTL8153C ---------------------------- }

procedure R8152bHwPhyCfg(Chip: PR8152);
begin
  Rtl8152ApplyFirmware(Chip, False);
  RtlEeeEnable(Chip, Chip^.EeeEnabled);
  R8152AldpsEn(Chip, True);
  R8152bEnableFc(Chip);
  SetFlag(Chip, FlagPhyReset);
end;

procedure R8153HwPhyCfg(Chip: PR8152);
begin
  { ALDPS and EEE off before the PHY parameters change. }
  R8153AldpsEn(Chip, False);
  RtlEeeEnable(Chip, False);
  Rtl8152ApplyFirmware(Chip, False);
  if Chip^.Version = RtlVer03 then
    OcpRegClearBits(Chip, OcpEeeCfg, CtapShortEn);
  OcpRegSetBits(Chip, OcpPowerCfg, EeeClkdivEn);
  OcpRegSetBits(Chip, OcpDownSpeed, En10mBgoff);
  OcpRegSetBits(Chip, OcpPowerCfg, En10mPlloff);
  SramWrite(Chip, SramImpedance, $0B13);
  OcpWordSetBits(Chip, McuTypePla, PlaPhyPwr, PfmPwmSwitch);
  { LPF corner auto tune }
  SramWrite(Chip, SramLpfCfg, $F70F);
  { 10M amplitude }
  SramWrite(Chip, Sram10mAmp1, $00AF);
  SramWrite(Chip, Sram10mAmp2, $0208);
  if Chip^.EeeEnabled then
    RtlEeeEnable(Chip, True);
  R8153AldpsEn(Chip, True);
  R8152bEnableFc(Chip);
  if not (Chip^.Version in [RtlVer03, RtlVer04]) then
    R8153U2p3en(Chip, True);
  SetFlag(Chip, FlagPhyReset);
end;

procedure R8153bHwPhyCfg(Chip: PR8152);
var
  Data32, SwrCount: LongWord;
  Data: Word;
begin
  OcpWordTestAndClearBits(Chip, McuTypeUsb, UsbMisc0, PcutStatus);
  R8153AldpsEn(Chip, False);
  RtlEeeEnable(Chip, False);
  { U1/U2/L1 idle timer: 500 us }
  OcpWriteWord(Chip, McuTypeUsb, UsbU1u2Timer, 500);
  Data := R8153PhyStatus(Chip, 0);
  case Data of
    PhyStatPwrdn, PhyStatExtInit:
      begin
        Rtl8152ApplyFirmware(Chip, True);
        R8152MdioClearBit(Chip, MiiBmcr, BmcrPowerDown);
      end;
  else
    Rtl8152ApplyFirmware(Chip, False);
  end;
  R8153bGreenEn(Chip, TestFlag(Chip, FlagGreenEthernet));
  SramSetBits(Chip, SramGreenCfg, RTuneEn);
  OcpRegSetBits(Chip, OcpNctlCfg, PgaReturnEn);
  { ADC bias calibration: eFuse 7Dh's 17 bits without the dummy bit 3,
    to the ADC ioffset. }
  Data32 := R8152EfuseRead(Chip, $7D);
  Data := Word(((Data32 and $1FFF0) shr 1) or (Data32 and $7));
  if Data <> $FFFF then
    OcpRegWrite(Chip, OcpAdcIoffset, Data);
  { UPS mode tx link pulse timing: rg_saw_cnt is C426h bits 13:0,
    swr_cnt_1ms_ini 16000000 / rg_saw_cnt. }
  Data32 := OcpRegRead(Chip, $C426);
  Data32 := Data32 and $3FFF;
  if Data32 <> 0 then
  begin
    SwrCount := (16000000 div Data32) and SawCnt1msMask;
    OcpWordW0W1(Chip, McuTypeUsb, UsbUpsCfg, SawCnt1msMask, SwrCount);
  end;
  OcpWordSetBits(Chip, McuTypePla, PlaPhyPwr, PfmPwmSwitch);
  { Advanced EEE }
  if RtlPhyPatchRequest(Chip, True, True) = 0 then
  begin
    OcpRegSetBits(Chip, OcpPowerCfg, EeeClkdivEn);
    Chip^.UpsInfo.EeeClockDivide := True;
    OcpRegSetBits(Chip, OcpDownSpeed, EnEeeCmode or EnEee1000 or En10mClkdiv);
    Chip^.UpsInfo.EeeCmodLv := True;
    Chip^.UpsInfo.TenMegabitClockDivide := True;
    Chip^.UpsInfo.EeePllOffGiga := True;
    OcpRegWrite(Chip, OcpSysclkCfg, 0);
    OcpRegWrite(Chip, OcpSysclkCfg, ClkDivExpo(5));
    Chip^.UpsInfo.Clock250MDivide := True;
    RtlPhyPatchRequest(Chip, False, True);
  end;
  if Chip^.EeeEnabled then
    RtlEeeEnable(Chip, True);
  R8153AldpsEn(Chip, True);
  R8152bEnableFc(Chip);
  SetFlag(Chip, FlagPhyReset);
end;

procedure R8153cHwPhyCfg(Chip: PR8152);
begin
  R8153bHwPhyCfg(Chip);
  Chip^.UpsInfo.RTune := True;
end;

{ --- inits ---------------------------------------------------------------------- }

procedure R8152bInit(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8152MdioTestAndClearBit(Chip, MiiBmcr, BmcrPowerDown);
  R8152AldpsEn(Chip, False);
  if Chip^.Version = RtlVer01 then
    OcpWordClearBits(Chip, McuTypePla, PlaLedFeature, LedModeMask);
  R8152PowerCutEn(Chip, False);
  OcpWordSetBits(Chip, McuTypePla, PlaPhyPwr, Tx10mIdleEn or PfmPwmSwitch);
  OcpDwordW0W1(Chip, McuTypePla, PlaMacPwrCtrl, McuClkRatioMask, McuClkRatio or D3ClkGatedEn);
  OcpWriteWord(Chip, McuTypePla, PlaGphyIntrImr, GphyStsMsk or SpeedDownMsk or SpdwnRxdvMsk or SpdwnLinkchgMsk);
  RtlTallyReset(Chip);
  { rx aggregation on }
  OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl, RxAggDisable or RxZeroEn);
end;

{ The autoload wait of the inits; false: the device went away (only
  r8153c_init stops there). }
function WaitAutoload(Chip: PR8152; StopWhenGone: Boolean): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  for Index := 0 to 499 do
  begin
    if (OcpReadWord(Chip, McuTypePla, PlaBootCtrl) and AutoloadDone) <> 0 then
      Break;
    ChipSleepMilliseconds(Chip, 20);
    if TestFlag(Chip, FlagInaccessible) then
    begin
      if StopWhenGone then
        Exit(False);
      Break;
    end;
  end;
end;

procedure EnableLpm(Chip: PR8152);
begin
  if Assigned(Chip^.Host.EnableLpm) then
    Chip^.Host.EnableLpm(Chip^.Host.Context);
end;

procedure SetDynamicBurst(Chip: PR8152);
begin
  if OcpReadWord(Chip, McuTypeUsb, UsbBurstSize) = 0 then
    OcpByteClearBits(Chip, McuTypeUsb, UsbCsrDummy1, DynamicBurst)
  else
    OcpByteSetBits(Chip, McuTypeUsb, UsbCsrDummy1, DynamicBurst);
end;

procedure PollLinkChange(Chip: PR8152);
begin
  if (Rtl8152GetSpeed(Chip) and SpeedLinkStatus) <> 0 then
    OcpWordSetBits(Chip, McuTypePla, PlaExtraStatus, CurLinkOk or PollLinkChg)
  else
    OcpWordW0W1(Chip, McuTypePla, PlaExtraStatus, CurLinkOk, PollLinkChg);
end;

procedure R8153Init(Chip: PR8152);
var
  Data: LongWord;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153U1u2en(Chip, False);
  WaitAutoload(Chip, False);
  R8153PhyStatus(Chip, 0);
  if Chip^.Version in [RtlVer03, RtlVer04, RtlVer05] then
    OcpRegWrite(Chip, OcpAdcCfg, CkadselL or AdcEn or EnEmiL);
  R8152MdioTestAndClearBit(Chip, MiiBmcr, BmcrPowerDown);
  R8153PhyStatus(Chip, PhyStatLanOn);
  R8153U2p3en(Chip, False);
  if Chip^.Version = RtlVer04 then
  begin
    OcpWordW0W1(Chip, McuTypeUsb, UsbSsphylink2, PwdDnScaleMask, PwdDnScale(96));
    OcpByteSetBits(Chip, McuTypeUsb, UsbUsb2phy, Usb2phyL1 or Usb2phySuspend);
  end
  else if Chip^.Version = RtlVer05 then
  begin
    OcpByteClearBits(Chip, McuTypePla, PlaDmyReg0, EcmAldps);
    SetDynamicBurst(Chip);
  end
  else if Chip^.Version = RtlVer06 then
  begin
    SetDynamicBurst(Chip);
    R8153QueueWake(Chip, False);
    PollLinkChange(Chip);
  end;
  OcpByteSetBits(Chip, McuTypeUsb, UsbCsrDummy2, Ep4FullFc);
  OcpWordClearBits(Chip, McuTypeUsb, UsbWdt11Ctrl, Timer11En);
  OcpWordClearBits(Chip, McuTypePla, PlaLedFeature, LedModeMask);
  Data := FifoEmpty1fb or RokExitLpm;
  if (Chip^.Version = RtlVer04) and (Chip^.UsbSpeed < UsbSpeedSuperValue) then
    Data := Data or LpmTimer500ms
  else
    Data := Data or LpmTimer500us;
  OcpWriteByte(Chip, McuTypeUsb, UsbLpmCtrl, Data);
  OcpWordW0W1(Chip, McuTypeUsb, UsbAfeCtrl2, SenValMask, SenValNormal or SelRxidle);
  OcpWriteWord(Chip, McuTypeUsb, UsbConnectTimer, $0001);
  R8153PowerCutEn(Chip, False);
  RtlRuntimeSuspendEnable(Chip, False);
  R8153MacClkSpeedDown(Chip, False);
  R8153U1u2en(Chip, True);
  EnableLpm(Chip);
  OcpByteSetBits(Chip, McuTypePla, PlaConfig6, LanwakeClrEn);
  OcpByteClearBits(Chip, McuTypePla, PlaLwakeCtrlReg, LanwakePin);
  { rx aggregation }
  if Chip^.DellTbRxAggregationBug then
    OcpWordW0W1(Chip, McuTypeUsb, UsbUsbCtrl, RxZeroEn, RxAggDisable)
  else
    OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl, RxAggDisable or RxZeroEn);
  RtlTallyReset(Chip);
  case Chip^.UsbSpeed of
    UsbSpeedSuperValue, UsbSpeedSuperPlusValue: Chip^.Coalesce := CoalesceSuper;
    UsbSpeedHighValue: Chip^.Coalesce := CoalesceHigh;
  else
    Chip^.Coalesce := CoalesceSlow;
  end;
end;

procedure R8153bInit(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153bU1u2en(Chip, False);
  WaitAutoload(Chip, False);
  R8153PhyStatus(Chip, 0);
  R8152MdioTestAndClearBit(Chip, MiiBmcr, BmcrPowerDown);
  R8153PhyStatus(Chip, PhyStatLanOn);
  R8153U2p3en(Chip, False);
  { MSC timer: FFFh * 8 ms = 32760 ms }
  OcpWriteWord(Chip, McuTypeUsb, UsbMscTimer, $0FFF);
  R8153bPowerCutEn(Chip, False);
  R8153bUpsEn(Chip, False);
  R8153QueueWake(Chip, False);
  RtlRuntimeSuspendEnable(Chip, False);
  PollLinkChange(Chip);
  if Chip^.UsbSpeed >= UsbSpeedSuperValue then
    R8153bU1u2en(Chip, True);
  EnableLpm(Chip);
  { MAC clock speed down }
  R8153MacClkSpeedDown(Chip, True);
  OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl3, PlaMcuSpdwnEn);
  if Chip^.Version = RtlVer09 then
    { Test IO off for the 32QFN }
    if (OcpReadByte(Chip, McuTypePla, $DC00) and (1 shl 5)) <> 0 then
      OcpWordSetBits(Chip, McuTypePla, PlaPhyPwr, TestIoOff);
  SetFlag(Chip, FlagGreenEthernet);
  { rx aggregation }
  OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl, RxAggDisable or RxZeroEn);
  RtlTallyReset(Chip);
  { 15 us }
  Chip^.Coalesce := 15000;
end;

procedure R8153cInit(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153bU1u2en(Chip, False);
  { spi_en off }
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrConfig);
  OcpWordClearBits(Chip, McuTypePla, PlaConfig5, 1 shl 3);
  OcpWordSetBits(Chip, McuTypeUsb, $CBF0, 1 shl 1);
  if not WaitAutoload(Chip, True) then
    Exit;
  R8153PhyStatus(Chip, 0);
  R8152MdioTestAndClearBit(Chip, MiiBmcr, BmcrPowerDown);
  R8153PhyStatus(Chip, PhyStatLanOn);
  R8153U2p3en(Chip, False);
  OcpWriteWord(Chip, McuTypeUsb, UsbMscTimer, $0FFF);
  R8153bPowerCutEn(Chip, False);
  R8153cUpsEn(Chip, False);
  R8153QueueWake(Chip, False);
  RtlRuntimeSuspendEnable(Chip, False);
  PollLinkChange(Chip);
  R8153bU1u2en(Chip, True);
  EnableLpm(Chip);
  R8153MacClkSpeedDown(Chip, True);
  OcpByteClearBits(Chip, McuTypeUsb, UsbMisc2, 1 shl 7);
  SetFlag(Chip, FlagGreenEthernet);
  OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl, RxAggDisable or RxZeroEn);
  RtlTallyReset(Chip);
  Chip^.Coalesce := 15000;
end;

procedure Rtl8152Unload(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  if Chip^.Version <> RtlVer01 then
    R8152PowerCutEn(Chip, True);
end;

procedure Rtl8153Unload(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153PowerCutEn(Chip, False);
  if Chip^.Version >= RtlVer16 then
    { interrupt mitigation off }
    OcpByteClearBits(Chip, McuTypeUsb, $CF04, (1 shl 0) or (1 shl 1) or (1 shl 2) or (1 shl 7));
end;

procedure Rtl8153bUnload(Chip: PR8152);
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit;
  R8153bPowerCutEn(Chip, False);
end;

{ --- rtl_ops ------------------------------------------------------------------------- }

procedure RtlOpsInit(Chip: PR8152);
begin
  case Chip^.Ops of
    R8152Ops8152: R8152bInit(Chip);
    R8152Ops8153: R8153Init(Chip);
    R8152Ops8153B: R8153bInit(Chip);
    R8152Ops8153C: R8153cInit(Chip);
    R8152Ops8156, R8152Ops8156B, R8152Ops8157: R8156Init(Chip);
  end;
end;

function RtlOpsEnable(Chip: PR8152): LongInt;
begin
  case Chip^.Ops of
    R8152Ops8152: Result := Rtl8152Enable(Chip);
    R8152Ops8153, R8152Ops8153B, R8152Ops8153C: Result := Rtl8153Enable(Chip);
    R8152Ops8156, R8152Ops8156B, R8152Ops8157: Result := Rtl8156Enable(Chip);
  else
    Result := ErrorNoDevice;
  end;
end;

procedure RtlOpsDisable(Chip: PR8152);
begin
  case Chip^.Ops of
    R8152Ops8152: Rtl8152Disable(Chip);
    R8152Ops8153, R8152Ops8153B, R8152Ops8153C, R8152Ops8156B, R8152Ops8157: Rtl8153Disable(Chip);
    R8152Ops8156: Rtl8156Disable(Chip);
  end;
end;

procedure RtlOpsUp(Chip: PR8152);
begin
  case Chip^.Ops of
    R8152Ops8152: Rtl8152Up(Chip);
    R8152Ops8153: Rtl8153Up(Chip);
    R8152Ops8153B: Rtl8153bUp(Chip);
    R8152Ops8153C: Rtl8153cUp(Chip);
    R8152Ops8156, R8152Ops8156B, R8152Ops8157: Rtl8156Up(Chip);
  end;
end;

procedure RtlOpsDown(Chip: PR8152);
begin
  case Chip^.Ops of
    R8152Ops8152: Rtl8152Down(Chip);
    R8152Ops8153: Rtl8153Down(Chip);
    R8152Ops8153B, R8152Ops8153C: Rtl8153bDown(Chip);
    R8152Ops8156, R8152Ops8156B, R8152Ops8157: Rtl8156Down(Chip);
  end;
end;

procedure RtlOpsUnload(Chip: PR8152);
begin
  case Chip^.Ops of
    R8152Ops8152: Rtl8152Unload(Chip);
    R8152Ops8153, R8152Ops8153C, R8152Ops8156, R8152Ops8156B, R8152Ops8157: Rtl8153Unload(Chip);
    R8152Ops8153B: Rtl8153bUnload(Chip);
  end;
end;

function RtlOpsInNway(Chip: PR8152): Boolean;
begin
  if Chip^.Ops = R8152Ops8152 then
    Result := Rtl8152InNway(Chip)
  else
    Result := Rtl8153InNway(Chip);
end;

procedure RtlOpsHwPhyCfg(Chip: PR8152);
begin
  case Chip^.Ops of
    R8152Ops8152: R8152bHwPhyCfg(Chip);
    R8152Ops8153: R8153HwPhyCfg(Chip);
    R8152Ops8153B: R8153bHwPhyCfg(Chip);
    R8152Ops8153C: R8153cHwPhyCfg(Chip);
    R8152Ops8156: R8156HwPhyCfg(Chip);
    R8152Ops8156B: R8156bHwPhyCfg(Chip);
    R8152Ops8157: R8157HwPhyCfg(Chip);
  end;
end;

procedure RtlOpsAutosuspendEn(Chip: PR8152; Enable: Boolean);
begin
  case Chip^.Ops of
    R8152Ops8152: RtlRuntimeSuspendEnable(Chip, Enable);
    R8152Ops8153: Rtl8153RuntimeEnable(Chip, Enable);
    R8152Ops8153B: Rtl8153bRuntimeEnable(Chip, Enable);
    R8152Ops8153C: Rtl8153cRuntimeEnable(Chip, Enable);
    R8152Ops8156, R8152Ops8156B: Rtl8156RuntimeEnable(Chip, Enable);
    R8152Ops8157: Rtl8157RuntimeEnable(Chip, Enable);
  end;
end;

procedure RtlOpsChangeMtu(Chip: PR8152);
begin
  case Chip^.Ops of
    R8152Ops8153, R8152Ops8153B: Rtl8153ChangeMtu(Chip);
    R8152Ops8153C: Rtl8153cChangeMtu(Chip);
    R8152Ops8156, R8152Ops8156B, R8152Ops8157: Rtl8156ChangeMtu(Chip);
  end;
end;

end.
