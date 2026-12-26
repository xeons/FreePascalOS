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
  The r8152 chip code shared by the versions (Linux 7.3.7's
  drivers/net/usb/r8152.c, from r8152b_reset_packet_filter to
  r8156a_post_firmware_1): the NIC reset, receive gating, the enable and
  disable paths, the receive early timeout and size, the power cut, UPS
  and U1U2/U2P3 settings, the runtime suspend settings, teredo, the
  BMU reset, EEE, ALDPS, the OOB entry and exit of the RTL8152 and
  RTL8153, the firmware's pre and post routines, the eFuse, the
  multicast filter. Each routine is the Linux function its comment
  names, in the same order of requests.
}
unit Drivers.R8152Hardware;

{$mode objfpc}
{$pointermath on}

interface

uses
  Drivers.R8152Registers,
  Drivers.R8152Access;

procedure R8152bResetPacketFilter(Chip: PR8152);
procedure Rtl8152NicReset(Chip: PR8152);
procedure SetTxQlen(Chip: PR8152);
function Rtl8152GetSpeed(Chip: PR8152): Word;
procedure RtlEeePlusEn(Chip: PR8152; Enable: Boolean);
procedure RtlSetEeePlus(Chip: PR8152);
procedure RxdyGatedEn(Chip: PR8152; Enable: Boolean);
procedure RtlSetIfg(Chip: PR8152; Speed: Word);
procedure R8153bRxAggChgIndicate(Chip: PR8152);
function RtlEnable(Chip: PR8152): LongInt;
function Rtl8152Enable(Chip: PR8152): LongInt;
procedure R8153SetRxEarlyTimeout(Chip: PR8152);
function RxReservedSize(Chip: PR8152; Mtu: LongWord): LongWord;
procedure R8153SetRxEarlySize(Chip: PR8152);
function Rtl8153Enable(Chip: PR8152): LongInt;
procedure RtlDisable(Chip: PR8152);
procedure R8152PowerCutEn(Chip: PR8152; Enable: Boolean);
procedure RtlRxVlanEn(Chip: PR8152; Enable: Boolean);
function RtlGetWol(Chip: PR8152): LongWord;
procedure RtlSetWol(Chip: PR8152; WolOptions: LongWord);
procedure R8153MacClkSpeedDown(Chip: PR8152; Enable: Boolean);
procedure R8156MacClkSpd(Chip: PR8152; Enable: Boolean);
procedure R8153U1u2en(Chip: PR8152; Enable: Boolean);
procedure R8153bU1u2en(Chip: PR8152; Enable: Boolean);
procedure R8153U2p3en(Chip: PR8152; Enable: Boolean);
function R8157U2p3en(Chip: PR8152; Enable: Boolean): LongInt;
procedure R8153bUpsFlags(Chip: PR8152);
procedure R8156UpsFlags(Chip: PR8152);
procedure RtlGreenEn(Chip: PR8152; Enable: Boolean);
procedure R8153bGreenEn(Chip: PR8152; Enable: Boolean);
function R8153PhyStatus(Chip: PR8152; Desired: Word): Word;
procedure R8153bUpsEn(Chip: PR8152; Enable: Boolean);
procedure R8153cUpsEn(Chip: PR8152; Enable: Boolean);
procedure R8156UpsEn(Chip: PR8152; Enable: Boolean);
procedure R8153PowerCutEn(Chip: PR8152; Enable: Boolean);
procedure R8153bPowerCutEn(Chip: PR8152; Enable: Boolean);
procedure R8157PowerCutEn(Chip: PR8152; Enable: Boolean);
procedure R8153QueueWake(Chip: PR8152; Enable: Boolean);
procedure RtlRuntimeSuspendEnable(Chip: PR8152; Enable: Boolean);
procedure Rtl8153RuntimeEnable(Chip: PR8152; Enable: Boolean);
procedure Rtl8153bRuntimeEnable(Chip: PR8152; Enable: Boolean);
procedure Rtl8153cRuntimeEnable(Chip: PR8152; Enable: Boolean);
procedure Rtl8156RuntimeEnable(Chip: PR8152; Enable: Boolean);
procedure Rtl8157RuntimeEnable(Chip: PR8152; Enable: Boolean);
procedure R8153TeredoOff(Chip: PR8152);
procedure RtlResetBmu(Chip: PR8152);
procedure R8152AldpsEn(Chip: PR8152; Enable: Boolean);
function R8152MmdRead(Chip: PR8152; Device, RegisterNumber: Word): Word;
procedure R8152MmdWrite(Chip: PR8152; Device, RegisterNumber, Data: Word);
procedure R8152EeeEn(Chip: PR8152; Enable: Boolean);
procedure R8153EeeEn(Chip: PR8152; Enable: Boolean);
procedure R8156EeeEn(Chip: PR8152; Enable: Boolean);
procedure RtlEeeEnable(Chip: PR8152; Enable: Boolean);
procedure R8152bEnableFc(Chip: PR8152);
procedure Rtl8152Disable(Chip: PR8152);
procedure WaitOobLinkListReady(Chip: PR8152);
procedure R8156bWaitLoadingFlash(Chip: PR8152);
procedure R8152bExitOob(Chip: PR8152);
procedure R8152bEnterOob(Chip: PR8152);
procedure R8153AldpsEn(Chip: PR8152; Enable: Boolean);
function R8152EfuseRead(Chip: PR8152; Address: Byte): LongWord;
{ rtl_fw's pre_fw/post_fw. }
procedure RunFirmwareHook(Chip: PR8152; Hook: TR8152FirmwareHook);
{ _rtl8152_set_rx_mode's register values: PLA_RCR from Rcr, the hash
  (mc_filter[0] and [1]). Addresses: Count 6-byte addresses. }
procedure Rtl8152RxModeValues(Promiscuous, AllMulticast: Boolean; Addresses: PByte; Count: LongWord;
  var Rcr: LongWord; out Filter0, Filter1: LongWord);
procedure Rtl8152SetRxMode(Chip: PR8152; Promiscuous, AllMulticast: Boolean; Addresses: PByte; Count: LongWord);
{ ether_crc. }
function EtherCrc(Data: PByte; Length: LongWord): LongWord;

implementation

uses
  Drivers.R8152Firmware,
  Drivers.R8152Chips;

const
  MulticastFilterLimit = 32;

procedure R8152bResetPacketFilter(Chip: PR8152);
begin
  OcpWordClearBits(Chip, McuTypePla, PlaFmc, FmcFcrMcuEn);
  OcpWordSetBits(Chip, McuTypePla, PlaFmc, FmcFcrMcuEn);
end;

procedure Rtl8152NicReset(Chip: PR8152);
var
  Index: LongInt;
begin
  case Chip^.Version of
    RtlTest01, RtlVer10, RtlVer11:
      begin
        OcpByteClearBits(Chip, McuTypePla, PlaCr, CrTe);
        OcpWordClearBits(Chip, McuTypeUsb, UsbBmuReset, BmuResetEpIn);
        OcpWordSetBits(Chip, McuTypeUsb, UsbUsbCtrl, CdcEcmEn);
        OcpByteClearBits(Chip, McuTypePla, PlaCr, CrRe);
        OcpWordSetBits(Chip, McuTypeUsb, UsbBmuReset, BmuResetEpIn);
        OcpWordClearBits(Chip, McuTypeUsb, UsbUsbCtrl, CdcEcmEn);
      end;
    RtlVer16, RtlVer17:
      OcpByteClearBits(Chip, McuTypePla, PlaCr, CrRe or CrTe);
  else
    OcpWriteByte(Chip, McuTypePla, PlaCr, CrRst);
    for Index := 0 to 999 do
    begin
      if TestFlag(Chip, FlagInaccessible) then
        Break;
      if (OcpReadByte(Chip, McuTypePla, PlaCr) and CrRst) = 0 then
        Break;
      ChipSleepRange(Chip, 100, 400);
    end;
  end;
end;

procedure SetTxQlen(Chip: PR8152);
begin
  Chip^.TxQueueLength := AggBufferBytes div (MtuToSize(Chip^.Mtu) + Chip^.TxDescSize);
end;

function Rtl8152GetSpeed(Chip: PR8152): Word;
begin
  Result := OcpReadWord(Chip, McuTypePla, PlaPhystatus);
end;

procedure RtlEeePlusEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypePla, PlaEeepCr, EeepCrEeepTx)
  else
    OcpWordClearBits(Chip, McuTypePla, PlaEeepCr, EeepCrEeepTx);
end;

procedure RtlSetEeePlus(Chip: PR8152);
begin
  if Chip^.Version = RtlVer17 then
  begin
    RtlEeePlusEn(Chip, False);
    Exit;
  end;
  RtlEeePlusEn(Chip, (Rtl8152GetSpeed(Chip) and Speed10bps) <> 0);
end;

procedure RxdyGatedEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypePla, PlaMisc1, RxdyGatedEnBit)
  else
    OcpWordClearBits(Chip, McuTypePla, PlaMisc1, RxdyGatedEnBit);
end;

procedure RtlSetIfg(Chip: PR8152; Speed: Word);
begin
  if ((Speed and (Speed10bps or Speed100bps)) <> 0) and ((Speed and SpeedFullDuplex) = 0) then
  begin
    OcpWordW0W1(Chip, McuTypePla, PlaTcr1, IfgMask, Ifg144ns);
    OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl4, Tx10MIdleEnPowerControl4);
  end
  else
  begin
    OcpWordW0W1(Chip, McuTypePla, PlaTcr1, IfgMask, Ifg96ns);
    OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl4, Tx10MIdleEnPowerControl4);
  end;
end;

procedure R8153bRxAggChgIndicate(Chip: PR8152);
begin
  OcpWriteByte(Chip, McuTypeUsb, UsbUptRxdmaOwn, OwnUpdate or OwnClear);
end;

function RtlEnable(Chip: PR8152): LongInt;
begin
  R8152bResetPacketFilter(Chip);
  OcpByteSetBits(Chip, McuTypePla, PlaCr, CrRe or CrTe);
  if not (Chip^.Version in [RtlVer01, RtlVer02, RtlVer03, RtlVer04, RtlVer05, RtlVer06, RtlVer07]) then
    R8153bRxAggChgIndicate(Chip);
  RxdyGatedEn(Chip, False);
  Result := 0;
end;

function Rtl8152Enable(Chip: PR8152): LongInt;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit(ErrorNoDevice);
  SetTxQlen(Chip);
  RtlSetEeePlus(Chip);
  Result := RtlEnable(Chip);
end;

procedure R8153SetRxEarlyTimeout(Chip: PR8152);
var
  Data: LongWord;
begin
  Data := Chip^.Coalesce div 8;
  case Chip^.Version of
    RtlVer03, RtlVer04, RtlVer05, RtlVer06:
      OcpWriteWord(Chip, McuTypeUsb, UsbRxEarlyTimeout, Data);
    RtlVer08, RtlVer09, RtlVer14:
      begin
        { The RTL8153B times out on USB_RX_EXTRA_AGGR_TMR; the early
          timeout fixed at 128 ns. }
        OcpWriteWord(Chip, McuTypeUsb, UsbRxEarlyTimeout, 128 div 8);
        OcpWriteWord(Chip, McuTypeUsb, UsbRxExtraAggrTmr, Data);
      end;
    RtlVer10, RtlVer11, RtlVer12, RtlVer13, RtlVer15, RtlVer16, RtlVer17:
      begin
        OcpWriteWord(Chip, McuTypeUsb, UsbRxEarlyTimeout, 640 div 8);
        OcpWriteWord(Chip, McuTypeUsb, UsbRxExtraAggrTmr, Data);
      end;
  end;
end;

function RxReservedSize(Chip: PR8152; Mtu: LongWord): LongWord;
begin
  Result := MtuToSize(Mtu) + Chip^.RxDescSize + Chip^.RxDescAlign;
end;

procedure R8153SetRxEarlySize(Chip: PR8152);
var
  Data: LongWord;
begin
  Data := Chip^.RxBufferSize - RxReservedSize(Chip, Chip^.Mtu);
  case Chip^.Version of
    RtlVer03, RtlVer04, RtlVer05, RtlVer06:
      OcpWriteWord(Chip, McuTypeUsb, UsbRxEarlySize, Data div 4);
    RtlVer08, RtlVer09, RtlVer14:
      OcpWriteWord(Chip, McuTypeUsb, UsbRxEarlySize, Data div 8);
    RtlTest01, RtlVer10, RtlVer11, RtlVer12, RtlVer13, RtlVer15:
      OcpWriteWord(Chip, McuTypeUsb, UsbRxEarlySize, Data div 8);
    RtlVer16, RtlVer17:
      OcpWriteWord(Chip, McuTypeUsb, UsbRxEarlySize, Data div 16);
  end;
end;

function Rtl8153Enable(Chip: PR8152): LongInt;
begin
  if TestFlag(Chip, FlagInaccessible) then
    Exit(ErrorNoDevice);
  SetTxQlen(Chip);
  RtlSetEeePlus(Chip);
  R8153SetRxEarlyTimeout(Chip);
  R8153SetRxEarlySize(Chip);
  RtlSetIfg(Chip, Rtl8152GetSpeed(Chip));
  if Chip^.Version in [RtlVer09, RtlVer14] then
  begin
    OcpWordClearBits(Chip, McuTypeUsb, UsbFwTask, FcPatchTask);
    ChipSleepRange(Chip, 1000, 2000);
    OcpWordSetBits(Chip, McuTypeUsb, UsbFwTask, FcPatchTask);
  end;
  Result := RtlEnable(Chip);
end;

procedure DropQueuedTx(Chip: PR8152);
begin
  if Assigned(Chip^.Host.StopTx) then
    Chip^.Host.StopTx(Chip^.Host.Context);
end;

procedure RtlDisable(Chip: PR8152);
var
  Index: LongInt;
begin
  if TestFlag(Chip, FlagInaccessible) then
  begin
    DropQueuedTx(Chip);
    Exit;
  end;
  OcpDwordClearBits(Chip, McuTypePla, PlaRcr, RcrAcptAll);
  { rtl_drop_queued_tx and the transmit URBs killed. }
  DropQueuedTx(Chip);
  RxdyGatedEn(Chip, True);
  for Index := 0 to 999 do
  begin
    if TestFlag(Chip, FlagInaccessible) then
      Break;
    if (OcpReadByte(Chip, McuTypePla, PlaOobCtrl) and FifoEmpty) = FifoEmpty then
      Break;
    ChipSleepRange(Chip, 1000, 2000);
  end;
  for Index := 0 to 999 do
  begin
    if TestFlag(Chip, FlagInaccessible) then
      Break;
    if (OcpReadWord(Chip, McuTypePla, PlaTcr0) and Tcr0TxEmpty) <> 0 then
      Break;
    ChipSleepRange(Chip, 1000, 2000);
  end;
  if Assigned(Chip^.Host.StopRx) then
    Chip^.Host.StopRx(Chip^.Host.Context);
  Rtl8152NicReset(Chip);
end;

procedure R8152PowerCutEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypeUsb, UsbUpsCtrl, PowerCut)
  else
    OcpWordClearBits(Chip, McuTypeUsb, UsbUpsCtrl, PowerCut);
  OcpWordClearBits(Chip, McuTypeUsb, UsbPmCtrlStatus, ResumeIndicate);
end;

procedure RtlRxVlanEn(Chip: PR8152; Enable: Boolean);
begin
  if Chip^.Version in [RtlVer01, RtlVer02, RtlVer03, RtlVer04, RtlVer05, RtlVer06, RtlVer07, RtlVer08, RtlVer09,
    RtlVer14] then
  begin
    if Enable then
      OcpWordSetBits(Chip, McuTypePla, PlaCpcr, CpcrRxVlan)
    else
      OcpWordClearBits(Chip, McuTypePla, PlaCpcr, CpcrRxVlan);
  end
  else if Enable then
    OcpWordSetBits(Chip, McuTypePla, PlaRcr1, OuterVlan or InnerVlan)
  else
    OcpWordClearBits(Chip, McuTypePla, PlaRcr1, OuterVlan or InnerVlan);
end;

function RtlGetWol(Chip: PR8152): LongWord;
var
  Data: LongWord;
begin
  Result := 0;
  Data := OcpReadWord(Chip, McuTypePla, PlaConfig34);
  if (Data and LinkOnWakeEn) <> 0 then
    Result := Result or WakePhy;
  Data := OcpReadWord(Chip, McuTypePla, PlaConfig5);
  if (Data and UwfEn) <> 0 then
    Result := Result or WakeUcast;
  if (Data and BwfEn) <> 0 then
    Result := Result or WakeBcast;
  if (Data and MwfEn) <> 0 then
    Result := Result or WakeMcast;
  Data := OcpReadWord(Chip, McuTypePla, PlaCfgWol);
  if (Data and MagicEn) <> 0 then
    Result := Result or WakeMagic;
end;

procedure RtlSetWol(Chip: PR8152; WolOptions: LongWord);
var
  Data: Word;
begin
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrConfig);
  if (WolOptions and WakePhy) <> 0 then
    OcpWordSetBits(Chip, McuTypePla, PlaConfig34, LinkOnWakeEn)
  else
    OcpWordClearBits(Chip, McuTypePla, PlaConfig34, LinkOnWakeEn);
  Data := 0;
  if (WolOptions and WakeUcast) <> 0 then
    Data := Data or UwfEn;
  if (WolOptions and WakeBcast) <> 0 then
    Data := Data or BwfEn;
  if (WolOptions and WakeMcast) <> 0 then
    Data := Data or MwfEn;
  OcpWordW0W1(Chip, McuTypePla, PlaConfig5, UwfEn or BwfEn or MwfEn, Data);
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrNoraml);
  if (WolOptions and WakeMagic) <> 0 then
    OcpWordSetBits(Chip, McuTypePla, PlaCfgWol, MagicEn)
  else
    OcpWordClearBits(Chip, McuTypePla, PlaCfgWol, MagicEn);
  if Assigned(Chip^.Host.SetWakeup) then
    Chip^.Host.SetWakeup(Chip^.Host.Context, (WolOptions and WakeAny) <> 0);
end;

procedure R8153MacClkSpeedDown(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypePla, PlaMacPwrCtrl2, MacClkSpdwnEn)
  else
    OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl2, MacClkSpdwnEn);
end;

procedure R8156MacClkSpd(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    { aldps_spdwn_ratio, tp10_spdwn_ratio }
    OcpWriteWord(Chip, McuTypePla, PlaMacPwrCtrl, $0403);
    OcpWordW0W1(Chip, McuTypePla, PlaMacPwrCtrl2, EeeSpdwnRatioMask, MacClkSpdwnEn or $03);
  end
  else
    OcpWordClearBits(Chip, McuTypePla, PlaMacPwrCtrl2, MacClkSpdwnEn);
end;

procedure R8153U1u2en(Chip: PR8152; Enable: Boolean);
var
  U1U2: array[0..7] of Byte;
  Index: Integer;
begin
  for Index := 0 to High(U1U2) do
    if Enable then
      U1U2[Index] := $FF
    else
      U1U2[Index] := 0;
  UsbOcpWrite(Chip, UsbTolerance, ByteEnSixBytes, SizeOf(U1U2), @U1U2[0]);
end;

procedure R8153bU1u2en(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypeUsb, UsbLpmConfig, LpmU1u2En)
  else
    OcpWordClearBits(Chip, McuTypeUsb, UsbLpmConfig, LpmU1u2En);
end;

procedure R8153U2p3en(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypeUsb, UsbU2p3Ctrl, U2p3Enable)
  else
    OcpWordClearBits(Chip, McuTypeUsb, UsbU2p3Ctrl, U2p3Enable);
end;

function R8157U2p3en(Chip: PR8152; Enable: Boolean): LongInt;
begin
  if Enable then
    Result := RtlIpSetBits(Chip, UsbU2p3V2Ctrl, U2p3V2Enable)
  else
    Result := RtlIpClearBits(Chip, UsbU2p3V2Ctrl, U2p3V2Enable);
end;

procedure R8153bUpsFlags(Chip: PR8152);
var
  Flags: LongWord;
begin
  Flags := 0;
  with Chip^.UpsInfo do
  begin
    if Green then Flags := Flags or UpsFlagsEnGreen;
    if Aldps then Flags := Flags or UpsFlagsEnAldps;
    if Eee then Flags := Flags or UpsFlagsEnEee;
    if FlowControl then Flags := Flags or UpsFlagsEnFlowCtr;
    if EeeClockDivide then Flags := Flags or UpsFlagsEnEeeCkdiv;
    if EeeCmodLv then Flags := Flags or UpsFlagsEeeCmodLvEn;
    if RTune then Flags := Flags or UpsFlagsRTune;
    if TenMegabitClockDivide then Flags := Flags or UpsFlagsEn10mCkdiv;
    if EeePllOff100 then Flags := Flags or UpsFlagsEeePlloff100;
    if EeePllOffGiga then Flags := Flags or UpsFlagsEeePlloffGiga;
    if Clock250MDivide then Flags := Flags or UpsFlags250mCkdiv;
    if CtapShortOff then Flags := Flags or UpsFlagsCtapShortDis;
    case SpeedDuplex of
      Nway10MHalf: Flags := Flags or UpsFlagsSpeed(1);
      Nway10MFull: Flags := Flags or UpsFlagsSpeed(2);
      Nway100MHalf: Flags := Flags or UpsFlagsSpeed(3);
      Nway100MFull: Flags := Flags or UpsFlagsSpeed(4);
      Nway1000MFull: Flags := Flags or UpsFlagsSpeed(5);
      Force10MHalf: Flags := Flags or UpsFlagsSpeed(6);
      Force10MFull: Flags := Flags or UpsFlagsSpeed(7);
      Force100MHalf: Flags := Flags or UpsFlagsSpeed(8);
      Force100MFull: Flags := Flags or UpsFlagsSpeed(9);
    end;
  end;
  OcpWriteDword(Chip, McuTypeUsb, UsbUpsFlags, Flags);
end;

procedure R8156UpsFlags(Chip: PR8152);
var
  Flags: LongWord;
begin
  Flags := 0;
  with Chip^.UpsInfo do
  begin
    if Green then Flags := Flags or UpsFlagsEnGreen;
    if Aldps then Flags := Flags or UpsFlagsEnAldps;
    if Eee then Flags := Flags or UpsFlagsEnEee;
    if FlowControl then Flags := Flags or UpsFlagsEnFlowCtr;
    if EeeClockDivide then Flags := Flags or UpsFlagsEnEeeCkdiv;
    if TenMegabitClockDivide then Flags := Flags or UpsFlagsEn10mCkdiv;
    if EeePllOff100 then Flags := Flags or UpsFlagsEeePlloff100;
    if EeePllOffGiga then Flags := Flags or UpsFlagsEeePlloffGiga;
    if Clock250MDivide then Flags := Flags or UpsFlags250mCkdiv;
    case SpeedDuplex of
      Force10MHalf: Flags := Flags or UpsFlagsSpeed(0);
      Force10MFull: Flags := Flags or UpsFlagsSpeed(1);
      Force100MHalf: Flags := Flags or UpsFlagsSpeed(2);
      Force100MFull: Flags := Flags or UpsFlagsSpeed(3);
      Nway10MHalf: Flags := Flags or UpsFlagsSpeed(4);
      Nway10MFull: Flags := Flags or UpsFlagsSpeed(5);
      Nway100MHalf: Flags := Flags or UpsFlagsSpeed(6);
      Nway100MFull: Flags := Flags or UpsFlagsSpeed(7);
      Nway1000MFull: Flags := Flags or UpsFlagsSpeed(8);
      Nway2500MFull: Flags := Flags or UpsFlagsSpeed(9);
    end;
    case LiteMode of
      1: Flags := Flags or (0 shl 5);
      2: Flags := Flags or (2 shl 5);
    else
      Flags := Flags or (1 shl 5);
    end;
  end;
  OcpWriteDword(Chip, McuTypeUsb, UsbUpsFlags, Flags);
end;

procedure RtlGreenEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    SramSetBits(Chip, SramGreenCfg, GreenEthEn)
  else
    SramClearBits(Chip, SramGreenCfg, GreenEthEn);
  Chip^.UpsInfo.Green := Enable;
end;

procedure R8153bGreenEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    SramWrite(Chip, $8045, 0);
    SramWrite(Chip, $804D, $1222);
    SramWrite(Chip, $805D, $0022);
  end
  else
  begin
    SramWrite(Chip, $8045, $2444);
    SramWrite(Chip, $804D, $2444);
    SramWrite(Chip, $805D, $2444);
  end;
  RtlGreenEn(Chip, True);
end;

function R8153PhyStatus(Chip: PR8152; Desired: Word): Word;
var
  Index: LongInt;
begin
  Result := 0;
  for Index := 0 to 499 do
  begin
    Result := OcpRegRead(Chip, OcpPhyStatus) and PhyStatMask;
    if Desired <> 0 then
    begin
      if Result = Desired then
        Break;
    end
    else if (Result = PhyStatLanOn) or (Result = PhyStatPwrdn) or (Result = PhyStatExtInit) then
      Break;
    ChipSleepMilliseconds(Chip, 20);
    if TestFlag(Chip, FlagInaccessible) then
      Break;
  end;
end;

{ The power cut's end in r8153b_ups_en and r8153c_ups_en: the PHY set
  up again once the autoload is done; false: the device is gone. }
function UpsPowerCutRecover(Chip: PR8152; WaitAutoload: Boolean): Boolean;
var
  Index: LongInt;
begin
  Result := True;
  if (OcpReadWord(Chip, McuTypeUsb, UsbMisc0) and PcutStatus) = 0 then
    Exit;
  if WaitAutoload then
    for Index := 0 to 499 do
    begin
      if TestFlag(Chip, FlagInaccessible) then
        Exit(False);
      if (OcpReadWord(Chip, McuTypePla, PlaBootCtrl) and AutoloadDone) <> 0 then
        Break;
      ChipSleepMilliseconds(Chip, 20);
    end;
  RtlOpsHwPhyCfg(Chip);
  Rtl8152SetSpeed(Chip, Chip^.Autoneg, Chip^.Speed, Chip^.Duplex, Chip^.Advertising);
end;

procedure R8153bUpsEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8153bUpsFlags(Chip);
    OcpByteSetBits(Chip, McuTypeUsb, UsbPowerCut, UpsEn or UspPrewake or Phase2En);
    OcpByteSetBits(Chip, McuTypeUsb, UsbMisc2, UpsForcePwrDown);
  end
  else
  begin
    OcpByteClearBits(Chip, McuTypeUsb, UsbPowerCut, UpsEn or UspPrewake);
    OcpByteClearBits(Chip, McuTypeUsb, UsbMisc2, UpsForcePwrDown);
    UpsPowerCutRecover(Chip, True);
  end;
end;

procedure R8153cUpsEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8153bUpsFlags(Chip);
    OcpByteSetBits(Chip, McuTypeUsb, UsbPowerCut, UpsEn or UspPrewake or Phase2En);
    OcpByteW0W1(Chip, McuTypeUsb, UsbMisc2, 1 shl 7, UpsForcePwrDown);
  end
  else
  begin
    OcpByteClearBits(Chip, McuTypeUsb, UsbPowerCut, UpsEn or UspPrewake);
    OcpByteClearBits(Chip, McuTypeUsb, UsbMisc2, UpsForcePwrDown);
    if not UpsPowerCutRecover(Chip, True) then
      Exit;
    OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrConfig);
    OcpWordSetBits(Chip, McuTypePla, PlaConfig34, 1 shl 8);
    OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrNoraml);
  end;
end;

procedure R8156UpsEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8156UpsFlags(Chip);
    OcpByteSetBits(Chip, McuTypeUsb, UsbPowerCut, UpsEn or UspPrewake or Phase2En);
    OcpByteSetBits(Chip, McuTypeUsb, UsbMisc2, UpsForcePwrDown);
    if Chip^.Version in [RtlVer13, RtlVer15] then
      OcpWordClearBits(Chip, McuTypeUsb, UsbUphyXtal, OobsPolling);
  end
  else
  begin
    OcpByteClearBits(Chip, McuTypeUsb, UsbPowerCut, UpsEn or UspPrewake);
    OcpByteClearBits(Chip, McuTypeUsb, UsbMisc2, UpsForcePwrDown);
    UpsPowerCutRecover(Chip, False);
  end;
end;

procedure R8153PowerCutEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypeUsb, UsbPowerCut, PwrEn or Phase2En)
  else
    OcpWordClearBits(Chip, McuTypeUsb, UsbPowerCut, PwrEn or Phase2En);
  OcpWordClearBits(Chip, McuTypeUsb, UsbMisc0, PcutStatus);
end;

procedure R8153bPowerCutEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpWordSetBits(Chip, McuTypeUsb, UsbPowerCut, PwrEn or Phase2En)
  else
    OcpWordClearBits(Chip, McuTypeUsb, UsbPowerCut, PwrEn);
  OcpWordClearBits(Chip, McuTypeUsb, UsbMisc0, PcutStatus);
end;

procedure R8157PowerCutEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    OcpWordSetBits(Chip, McuTypeUsb, UsbPowerCut, PwrEn or Phase2En);
    OcpByteSetBits(Chip, McuTypeUsb, UsbMisc2, 1 shl 1);
  end
  else
  begin
    OcpWordClearBits(Chip, McuTypeUsb, UsbPowerCut, PwrEn);
    OcpWordClearBits(Chip, McuTypeUsb, UsbMisc0, PcutStatus);
    OcpByteClearBits(Chip, McuTypeUsb, UsbMisc2, 1 shl 1);
  end;
end;

procedure R8153QueueWake(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpByteSetBits(Chip, McuTypePla, PlaIndicateFalg, UpcomingRuntimeD3)
  else
    OcpByteClearBits(Chip, McuTypePla, PlaIndicateFalg, UpcomingRuntimeD3);
  OcpByteClearBits(Chip, McuTypePla, PlaSuspendFlag, LinkChgEvent);
  OcpWordClearBits(Chip, McuTypePla, PlaExtraStatus, LinkChangeFlag);
end;

procedure RtlRuntimeSuspendEnable(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    RtlSetWol(Chip, WakeAny);
    OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrConfig);
    OcpWordSetBits(Chip, McuTypePla, PlaConfig34, LinkOffWakeEn);
    OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrNoraml);
  end
  else
  begin
    RtlSetWol(Chip, Chip^.SavedWolOptions);
    OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrConfig);
    OcpWordClearBits(Chip, McuTypePla, PlaConfig34, LinkOffWakeEn);
    OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrNoraml);
  end;
end;

procedure Rtl8153RuntimeEnable(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8153U1u2en(Chip, False);
    R8153U2p3en(Chip, False);
    RtlRuntimeSuspendEnable(Chip, True);
  end
  else
  begin
    RtlRuntimeSuspendEnable(Chip, False);
    if not (Chip^.Version in [RtlVer03, RtlVer04]) then
      R8153U2p3en(Chip, True);
    R8153U1u2en(Chip, True);
  end;
end;

procedure Rtl8153bRuntimeEnable(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8153QueueWake(Chip, True);
    R8153bU1u2en(Chip, False);
    R8153U2p3en(Chip, False);
    RtlRuntimeSuspendEnable(Chip, True);
    R8153bUpsEn(Chip, True);
  end
  else
  begin
    R8153bUpsEn(Chip, False);
    R8153QueueWake(Chip, False);
    RtlRuntimeSuspendEnable(Chip, False);
    if Chip^.UsbSpeed >= UsbSpeedSuperValue then
      R8153bU1u2en(Chip, True);
  end;
end;

procedure Rtl8153cRuntimeEnable(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8153QueueWake(Chip, True);
    R8153bU1u2en(Chip, False);
    R8153U2p3en(Chip, False);
    RtlRuntimeSuspendEnable(Chip, True);
    R8153cUpsEn(Chip, True);
  end
  else
  begin
    R8153cUpsEn(Chip, False);
    R8153QueueWake(Chip, False);
    RtlRuntimeSuspendEnable(Chip, False);
    R8153bU1u2en(Chip, True);
  end;
end;

procedure Rtl8156RuntimeEnable(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8153QueueWake(Chip, True);
    R8153bU1u2en(Chip, False);
    R8153U2p3en(Chip, False);
    RtlRuntimeSuspendEnable(Chip, True);
  end
  else
  begin
    R8153QueueWake(Chip, False);
    RtlRuntimeSuspendEnable(Chip, False);
    R8153U2p3en(Chip, True);
    if Chip^.UsbSpeed >= UsbSpeedSuperValue then
      R8153bU1u2en(Chip, True);
  end;
end;

procedure Rtl8157RuntimeEnable(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    R8153QueueWake(Chip, True);
    R8153bU1u2en(Chip, False);
    R8157U2p3en(Chip, False);
    RtlRuntimeSuspendEnable(Chip, True);
  end
  else
  begin
    R8153QueueWake(Chip, False);
    RtlRuntimeSuspendEnable(Chip, False);
    R8157U2p3en(Chip, True);
    if Chip^.UsbSpeed >= UsbSpeedSuperValue then
      R8153bU1u2en(Chip, True);
  end;
end;

procedure R8153TeredoOff(Chip: PR8152);
begin
  if Chip^.Version in [RtlVer01, RtlVer02, RtlVer03, RtlVer04, RtlVer05, RtlVer06, RtlVer07] then
    OcpWordClearBits(Chip, McuTypePla, PlaTeredoCfg, TeredoSel or TeredoRsEventMask or OobTeredoEn)
  else
    { Bits 0 to 7 are write-1-to-clear: all set to disable it. }
    OcpWriteByte(Chip, McuTypePla, PlaTeredoCfg, $FF);
  OcpWriteWord(Chip, McuTypePla, PlaWdt6Ctrl, Wdt6SetMode);
  OcpWriteWord(Chip, McuTypePla, PlaRealwowTimer, 0);
  OcpWriteDword(Chip, McuTypePla, PlaTeredoTimer, 0);
end;

procedure RtlResetBmu(Chip: PR8152);
begin
  OcpByteClearBits(Chip, McuTypeUsb, UsbBmuReset, BmuResetEpIn or BmuResetEpOut);
  OcpByteSetBits(Chip, McuTypeUsb, UsbBmuReset, BmuResetEpIn or BmuResetEpOut);
end;

procedure R8152AldpsEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
    OcpRegWrite(Chip, OcpAldpsConfig, Enpwrsave or Enpdnps or Linkena or DisSdsave)
  else
  begin
    OcpRegWrite(Chip, OcpAldpsConfig, Enpdnps or Linkena or DisSdsave);
    ChipSleepMilliseconds(Chip, 20);
  end;
end;

{ r8152_mmd_indirect. }
procedure R8152MmdIndirect(Chip: PR8152; Device, RegisterNumber: Word);
begin
  OcpRegWrite(Chip, OcpEeeAr, FunAddr or Device);
  OcpRegWrite(Chip, OcpEeeData, RegisterNumber);
  OcpRegWrite(Chip, OcpEeeAr, FunData or Device);
end;

function R8152MmdRead(Chip: PR8152; Device, RegisterNumber: Word): Word;
begin
  R8152MmdIndirect(Chip, Device, RegisterNumber);
  Result := OcpRegRead(Chip, OcpEeeData);
  OcpRegWrite(Chip, OcpEeeAr, $0000);
end;

procedure R8152MmdWrite(Chip: PR8152; Device, RegisterNumber, Data: Word);
begin
  R8152MmdIndirect(Chip, Device, RegisterNumber);
  OcpRegWrite(Chip, OcpEeeData, Data);
  OcpRegWrite(Chip, OcpEeeAr, $0000);
end;

procedure R8152EeeEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    OcpWordSetBits(Chip, McuTypePla, PlaEeeCr, EeeRxEn or EeeTxEn);
    OcpRegW0W1(Chip, OcpEeeConfig1, SdRiseTimeMask, Eee10Cap or EeeNwayEn or TxQuietEn or RxQuietEn or
      SdRiseTime(1));
    OcpRegSetBits(Chip, OcpEeeConfig2, RgDacquietEn or RgLdvquietEn);
    OcpRegW0W1(Chip, OcpEeeConfig3, FastSnrMask, FastSnr(42));
  end
  else
  begin
    OcpWordClearBits(Chip, McuTypePla, PlaEeeCr, EeeRxEn or EeeTxEn);
    OcpRegW0W1(Chip, OcpEeeConfig1, SdRiseTimeMask or Eee10Cap or EeeNwayEn or TxQuietEn or RxQuietEn,
      SdRiseTime(7));
    OcpRegClearBits(Chip, OcpEeeConfig2, RgDacquietEn or RgLdvquietEn);
    OcpRegW0W1(Chip, OcpEeeConfig3, FastSnrMask, FastSnr(511));
  end;
end;

procedure R8153EeeEn(Chip: PR8152; Enable: Boolean);
begin
  if Enable then
  begin
    OcpWordSetBits(Chip, McuTypePla, PlaEeeCr, EeeRxEn or EeeTxEn);
    OcpRegSetBits(Chip, OcpEeeCfg, Eee10En);
  end
  else
  begin
    OcpWordClearBits(Chip, McuTypePla, PlaEeeCr, EeeRxEn or EeeTxEn);
    OcpRegClearBits(Chip, OcpEeeCfg, Eee10En);
  end;
  Chip^.UpsInfo.Eee := Enable;
end;

procedure R8156EeeEn(Chip: PR8152; Enable: Boolean);
var
  Config: Word;
begin
  R8153EeeEn(Chip, Enable);
  Config := OcpRegRead(Chip, OcpEeeAdv2);
  if Enable and ((Chip^.EeeAdvertise2 and MdioEee2500T) <> 0) then
    Config := Config or MdioEee2500T
  else
    Config := Config and not Word(MdioEee2500T);
  if Enable and ((Chip^.EeeAdvertise2 and MdioEee5GT) <> 0) then
    Config := Config or MdioEee5GT
  else
    Config := Config and not Word(MdioEee5GT);
  OcpRegWrite(Chip, OcpEeeAdv2, Config);
end;

procedure RtlEeeEnable(Chip: PR8152; Enable: Boolean);
begin
  case Chip^.Version of
    RtlVer01, RtlVer02, RtlVer07:
      if Enable then
      begin
        R8152EeeEn(Chip, True);
        R8152MmdWrite(Chip, MdioMmdAn, MdioAnEeeAdv, Chip^.EeeAdvertise);
      end
      else
      begin
        R8152EeeEn(Chip, False);
        R8152MmdWrite(Chip, MdioMmdAn, MdioAnEeeAdv, 0);
      end;
    RtlVer03, RtlVer04, RtlVer05, RtlVer06, RtlVer08, RtlVer09, RtlVer14:
      if Enable then
      begin
        R8153EeeEn(Chip, True);
        OcpRegWrite(Chip, OcpEeeAdv, Chip^.EeeAdvertise);
      end
      else
      begin
        R8153EeeEn(Chip, False);
        OcpRegWrite(Chip, OcpEeeAdv, 0);
      end;
    RtlVer10, RtlVer11, RtlVer12, RtlVer13, RtlVer15, RtlVer16, RtlVer17:
      if Enable then
      begin
        R8156EeeEn(Chip, True);
        OcpRegWrite(Chip, OcpEeeAdv, Chip^.EeeAdvertise);
      end
      else
      begin
        R8156EeeEn(Chip, False);
        OcpRegWrite(Chip, OcpEeeAdv, 0);
      end;
  end;
end;

procedure R8152bEnableFc(Chip: PR8152);
begin
  R8152MdioSetBit(Chip, MiiAdvertise, AdvertisePauseCap or AdvertisePauseAsym);
  Chip^.UpsInfo.FlowControl := True;
end;

procedure Rtl8152Disable(Chip: PR8152);
begin
  R8152AldpsEn(Chip, False);
  RtlDisable(Chip);
  R8152AldpsEn(Chip, True);
end;

procedure WaitOobLinkListReady(Chip: PR8152);
var
  Index: LongInt;
begin
  for Index := 0 to 999 do
  begin
    if TestFlag(Chip, FlagInaccessible) then
      Break;
    if (OcpReadByte(Chip, McuTypePla, PlaOobCtrl) and LinkListReady) <> 0 then
      Break;
    ChipSleepRange(Chip, 1000, 2000);
  end;
end;

procedure R8156bWaitLoadingFlash(Chip: PR8152);
var
  Index: LongInt;
begin
  if ((OcpReadWord(Chip, McuTypePla, PlaGphyCtrl) and GphyFlash) <> 0) and
     ((OcpReadWord(Chip, McuTypeUsb, UsbGphyCtrl) and BypassFlash) = 0) then
    for Index := 0 to 99 do
    begin
      if TestFlag(Chip, FlagInaccessible) then
        Break;
      if (OcpReadWord(Chip, McuTypeUsb, UsbGphyCtrl) and GphyPatchDone) <> 0 then
        Break;
      ChipSleepRange(Chip, 1000, 2000);
    end;
end;

procedure R8152bExitOob(Chip: PR8152);
begin
  OcpDwordClearBits(Chip, McuTypePla, PlaRcr, RcrAcptAll);
  RxdyGatedEn(Chip, True);
  R8153TeredoOff(Chip);
  OcpWriteByte(Chip, McuTypePla, PlaCrwecr, CrwecrNoraml);
  OcpWriteByte(Chip, McuTypePla, PlaCr, $00);
  OcpByteClearBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  OcpWordClearBits(Chip, McuTypePla, PlaSffSts7, McuBorwEn);
  WaitOobLinkListReady(Chip);
  OcpWordSetBits(Chip, McuTypePla, PlaSffSts7, ReInitLl);
  WaitOobLinkListReady(Chip);
  Rtl8152NicReset(Chip);
  { rx share fifo credit full threshold }
  OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl0, RxfifoThr1Normal);
  if (Chip^.UsbSpeed = UsbSpeedFullValue) or (Chip^.UsbSpeed = UsbSpeedLowValue) then
  begin
    OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl1, RxfifoThr2Full);
    OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl2, RxfifoThr3Full);
  end
  else
  begin
    OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl1, RxfifoThr2High);
    OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl2, RxfifoThr3High);
  end;
  { TX share fifo free credit full threshold }
  OcpWriteDword(Chip, McuTypePla, PlaTxfifoCtrl, TxfifoThrNormal2);
  OcpWriteByte(Chip, McuTypeUsb, UsbTxAgg, TxAggMaxThreshold);
  OcpWriteDword(Chip, McuTypeUsb, UsbRxBufTh, RxThrHigh);
  OcpWriteDword(Chip, McuTypeUsb, UsbTxDma, TestModeDisable or TxSizeAdjust1);
  RtlRxVlanEn(Chip, Chip^.RxVlanOffload);
  OcpWriteWord(Chip, McuTypePla, PlaRms, Rtl8152Rms);
  OcpWordSetBits(Chip, McuTypePla, PlaTcr0, Tcr0AutoFifo);
end;

procedure R8152bEnterOob(Chip: PR8152);
begin
  OcpByteClearBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob);
  OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl0, RxfifoThr1Oob);
  OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl1, RxfifoThr2Oob);
  OcpWriteDword(Chip, McuTypePla, PlaRxfifoCtrl2, RxfifoThr3Oob);
  RtlDisable(Chip);
  WaitOobLinkListReady(Chip);
  OcpWordSetBits(Chip, McuTypePla, PlaSffSts7, ReInitLl);
  WaitOobLinkListReady(Chip);
  OcpWriteWord(Chip, McuTypePla, PlaRms, Rtl8152Rms);
  RtlRxVlanEn(Chip, True);
  OcpWordSetBits(Chip, McuTypePla, PlaBdcCr, AldpsProxyMode);
  OcpByteSetBits(Chip, McuTypePla, PlaOobCtrl, NowIsOob or DisMcuClroob);
  RxdyGatedEn(Chip, False);
  OcpDwordSetBits(Chip, McuTypePla, PlaRcr, RcrApm or RcrAm or RcrAb);
end;

function R8153PreFirmware1(Chip: PR8152): LongInt;
var
  Index: LongInt;
  Data: LongWord;
begin
  { The WDT timer is ready in at most 104 ms. }
  for Index := 0 to 103 do
  begin
    Data := OcpReadByte(Chip, McuTypeUsb, UsbWdt1Ctrl);
    if TestFlag(Chip, FlagInaccessible) then
      Exit(ErrorNoDevice);
    if (Data and Wtd1En) = 0 then
      Break;
    ChipSleepRange(Chip, 1000, 2000);
  end;
  Result := 0;
end;

procedure R8153PostFirmware1(Chip: PR8152);
begin
  { USB_BP_4 for SuperSpeed only }
  if (OcpReadByte(Chip, McuTypeUsb, UsbCstmr) and ForceSuper) <> 0 then
    OcpWriteWord(Chip, McuTypeUsb, UsbBp4, Bp4SuperOnly);
  { the UPHY timer to 36 ms }
  OcpWriteWord(Chip, McuTypePla, PlaUphyTimer, 36000 div 16);
end;

procedure R8153PreFirmware2(Chip: PR8152);
begin
  R8153PreFirmware1(Chip);
  OcpWordClearBits(Chip, McuTypeUsb, UsbFwFixEn0, FwFixSuspend);
end;

procedure R8153PostFirmware2(Chip: PR8152);
begin
  { bp0 for SuperSpeed only }
  if (OcpReadByte(Chip, McuTypeUsb, UsbCstmr) and ForceSuper) <> 0 then
    OcpWordSetBits(Chip, McuTypePla, PlaBpEn, 1 shl 0);
  OcpWriteWord(Chip, McuTypePla, PlaUphyTimer, 36000 div 16);
  { the U3P3 check, the counter 4 }
  OcpWriteWord(Chip, McuTypePla, PlaExtraStatus, U3p3CheckEn or 4);
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwFixEn0, FwFixSuspend);
  OcpByteSetBits(Chip, McuTypeUsb, UsbUsb2phy, Usb2phyL1 or Usb2phySuspend);
end;

procedure R8153PostFirmware3(Chip: PR8152);
begin
  OcpByteSetBits(Chip, McuTypeUsb, UsbUsb2phy, Usb2phyL1 or Usb2phySuspend);
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwFixEn1, FwIpResetEn);
end;

procedure R8153bPreFirmware1(Chip: PR8152);
begin
  { the fc timer on, 1 second }
  OcpWriteWord(Chip, McuTypeUsb, UsbFcTimer, CtrlTimerEn or (1000 div 8));
end;

procedure R8153bPostFirmware1(Chip: PR8152);
begin
  { bp0 for the RTL8153-BND }
  if (OcpReadByte(Chip, McuTypeUsb, UsbMisc1) and BndMask) <> 0 then
    OcpWordSetBits(Chip, McuTypePla, PlaBpEn, 1 shl 0);
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwCtrl, FlowCtrlPatchOpt);
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwTask, FcPatchTask);
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwFixEn1, FwIpResetEn);
end;

procedure R8153cPostFirmware1(Chip: PR8152);
begin
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwCtrl, FlowCtrlPatch2);
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwTask, FcPatchTask);
end;

procedure R8156aPostFirmware1(Chip: PR8152);
begin
  OcpWordSetBits(Chip, McuTypeUsb, UsbFwFixEn1, FwIpResetEn);
  { the U3PHY parameter for a compatibility issue }
  OcpWriteDword(Chip, McuTypeUsb, UsbUphy3Mdcmdio, $4026840E);
  OcpWriteDword(Chip, McuTypeUsb, UsbUphy3Mdcmdio, $4001ACC9);
end;

procedure RunFirmwareHook(Chip: PR8152; Hook: TR8152FirmwareHook);
begin
  case Hook of
    R8152Hook8153Pre1: R8153PreFirmware1(Chip);
    R8152Hook8153Post1: R8153PostFirmware1(Chip);
    R8152Hook8153Pre2: R8153PreFirmware2(Chip);
    R8152Hook8153Post2: R8153PostFirmware2(Chip);
    R8152Hook8153Post3: R8153PostFirmware3(Chip);
    R8152Hook8153BPre1: R8153bPreFirmware1(Chip);
    R8152Hook8153BPost1: R8153bPostFirmware1(Chip);
    R8152Hook8153CPost1: R8153cPostFirmware1(Chip);
    R8152Hook8156APost1: R8156aPostFirmware1(Chip);
  end;
end;

procedure R8153AldpsEn(Chip: PR8152; Enable: Boolean);
var
  Index: LongInt;
begin
  if Enable then
    OcpRegSetBits(Chip, OcpPowerCfg, EnAldps)
  else
  begin
    OcpRegClearBits(Chip, OcpPowerCfg, EnAldps);
    for Index := 0 to 19 do
    begin
      if TestFlag(Chip, FlagInaccessible) then
        Exit;
      ChipSleepRange(Chip, 1000, 2000);
      if (OcpReadWord(Chip, McuTypePla, $E000) and $0100) <> 0 then
        Break;
    end;
  end;
  Chip^.UpsInfo.Aldps := Enable;
end;

function R8152EfuseRead(Chip: PR8152; Address: Byte): LongWord;
begin
  OcpWriteWord(Chip, McuTypePla, PlaEfuseCmd, EfuseReadCmd or Address);
  Result := OcpReadWord(Chip, McuTypePla, PlaEfuseCmd);
  { the data's bit 16 }
  Result := (Result and EfuseDataBit16) shl 9;
  Result := Result or OcpReadWord(Chip, McuTypePla, PlaEfuseData);
end;

function EtherCrc(Data: PByte; Length: LongWord): LongWord;
var
  Index, Bit: LongWord;
  Octet: Byte;
begin
  { ether_crc: the big endian CRC-32 (polynomial 04C11DB7h). }
  Result := $FFFFFFFF;
  Index := 0;
  while Index < Length do
  begin
    Octet := Data[Index];
    for Bit := 0 to 7 do
    begin
      if ((Result shr 31) xor (Octet and 1)) <> 0 then
        Result := (Result shl 1) xor $04C11DB7
      else
        Result := Result shl 1;
      Octet := Octet shr 1;
    end;
    Inc(Index);
  end;
end;

function Swab32(Value: LongWord): LongWord;
begin
  Result := (Value shr 24) or ((Value shr 8) and $FF00) or ((Value shl 8) and $FF0000) or (Value shl 24);
end;

procedure Rtl8152RxModeValues(Promiscuous, AllMulticast: Boolean; Addresses: PByte; Count: LongWord;
  var Rcr: LongWord; out Filter0, Filter1: LongWord);
var
  Index, BitNumber: LongWord;
begin
  Rcr := Rcr and not LongWord(RcrAcptAll);
  Rcr := Rcr or RcrAb or RcrApm;
  if Promiscuous then
  begin
    Rcr := Rcr or RcrAm or RcrAap;
    Filter1 := $FFFFFFFF;
    Filter0 := $FFFFFFFF;
  end
  else if (Count > MulticastFilterLimit) or AllMulticast then
  begin
    { Too many to filter perfectly: all multicasts. }
    Rcr := Rcr or RcrAm;
    Filter1 := $FFFFFFFF;
    Filter0 := $FFFFFFFF;
  end
  else
  begin
    Filter1 := 0;
    Filter0 := 0;
    Index := 0;
    while Index < Count do
    begin
      BitNumber := EtherCrc(@Addresses[Index * 6], 6) shr 26;
      if (BitNumber shr 5) = 0 then
        Filter0 := Filter0 or (LongWord(1) shl (BitNumber and 31))
      else
        Filter1 := Filter1 or (LongWord(1) shl (BitNumber and 31));
      Rcr := Rcr or RcrAm;
      Inc(Index);
    end;
  end;
end;

{ _rtl8152_set_rx_mode. }
procedure Rtl8152SetRxMode(Chip: PR8152; Promiscuous, AllMulticast: Boolean; Addresses: PByte; Count: LongWord);
var
  Rcr, Filter0, Filter1: LongWord;
  Bytes: array[0..7] of Byte;
  Value: LongWord;
  Index: LongInt;
begin
  Rcr := OcpReadDword(Chip, McuTypePla, PlaRcr);
  Rtl8152RxModeValues(Promiscuous, AllMulticast, Addresses, Count, Rcr, Filter0, Filter1);
  Value := Swab32(Filter1);
  for Index := 0 to 3 do
    Bytes[Index] := Byte(Value shr (Index * 8));
  Value := Swab32(Filter0);
  for Index := 0 to 3 do
    Bytes[4 + Index] := Byte(Value shr (Index * 8));
  PlaOcpWrite(Chip, PlaMar, ByteEnDword, 8, @Bytes[0]);
  OcpWriteDword(Chip, McuTypePla, PlaRcr, Rcr);
end;

end.
