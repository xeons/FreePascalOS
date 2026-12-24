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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The RTL8821C's baseband and radio (rtw88's rtw8821c.c and phy.c):

    - rtw8821c_phy_set_param: the BB/RF domains on, the BB reset
      toggled, RF on, the tables (MAC, BB, AGC, the AGC BTG type 2 table
      for RFE 2 and 4, RF path A) through rtw_parse_tbl_phy_cond with
      rtw_phy_cfg_mac/bb/agc/rf (and their delay addresses), the crystal
      cap, the CCK filter parameters kept, rtw_phy_init (IGI history,
      IQK not done), the CCK PD default, rtw8821c_pwrtrack_init's swing
      index and rtw8821c_phy_bf_init;
    - rtw_update_channel and rtw8821c_set_channel (BB, BB swing, MAC
      (rtw_set_channel_mac), RF 0x18 with the band switch, RX DFIR);
    - rtw8821c_do_iqk (the firmware's IQK, RF 0x08 polled for 0xABCDE
      every 20 ms up to 300 times).

  The initial gain (DIG) is in RealtekWirelessAc.InitialGain, the power
  tracking in RealtekWirelessAc.PowerTracking.

  rtw_regd_srrc is false here: the regulatory domain stays worldwide.
}
unit RealtekWirelessAc.Phy;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ rtw8821c_phy_set_param. }
procedure SetPhyParameters(Device: PAcDevice);
{ rtw_set_channel without the transmit power and coexistence notices
  (the caller does those): PrimaryChannel, Bandwidth (RTW_CHANNEL_WIDTH_*)
  and the whole channel's centre. }
procedure SetChannel(Device: PAcDevice; PrimaryChannel, CenterChannel, Bandwidth: Byte);
{ rtw8821c_phy_calibration. }
procedure CalibratePhy(Device: PAcDevice; Associated: Boolean);

implementation

uses
  IntelWireless.Bytes,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.PhyTables,
  RealtekWirelessAc.EfuseMap,
  RealtekWirelessAc.Commands,
  RealtekWirelessAc.Tables,
  RealtekWirelessAc.PowerTracking;

const
  SwitchToBluetooth = 0;
  SwitchToBtg = 1;
  SwitchToWlanA = 2;
  SwitchToWlanG = 3;

{ --- Tables ----------------------------------------------------------------- }

procedure ApplyMacPair(Context: Pointer; Address, Data: LongWord);
begin
  Write8(PAcDevice(Context), Address, Byte(Data));
end;

procedure ApplyAgcPair(Context: Pointer; Address, Data: LongWord);
begin
  Write32(PAcDevice(Context), Address, Data);
end;

procedure ApplyBbPair(Context: Pointer; Address, Data: LongWord);
begin
  case Address of
    $FE: WaitMilliseconds(50);
    $FD: WaitMicroseconds(5000);
    $FC: WaitMicroseconds(1000);
    $FB: WaitMicroseconds(50);
    $FA: WaitMicroseconds(5);
    $F9: WaitMicroseconds(1);
  else
    Write32(PAcDevice(Context), Address, Data);
  end;
end;

procedure ApplyRfPair(Context: Pointer; Address, Data: LongWord);
begin
  if Address = $FFE then
    WaitMilliseconds(50)
  else if Address = $FE then
    WaitMicroseconds(100)
  else
  begin
    WriteRf(PAcDevice(Context), RfPathA, Address, RfregMask, Data);
    WaitMicroseconds(1);
  end;
end;

{ rtw_phy_load_tables. }
procedure LoadTables(Device: PAcDevice);
var
  Condition: TPhyCondition;
begin
  Condition := MakePhyCondition(Device^.CutVersion, Device^.Efuse.PackageType, Device^.Efuse.RfeOption);
  WalkPhyTable(@Rtl8821cMacTable[0], Length(Rtl8821cMacTable) div 2, Condition, @ApplyMacPair, Device);
  WalkPhyTable(@Rtl8821cBbTable[0], Length(Rtl8821cBbTable) div 2, Condition, @ApplyBbPair, Device);
  WalkPhyTable(@Rtl8821cAgcTable[0], Length(Rtl8821cAgcTable) div 2, Condition, @ApplyAgcPair, Device);
  if RfeUsesAgcBtgType2(Device^.Efuse.RfeOption) then
    WalkPhyTable(@Rtl8821cAgcBtgType2Table[0], Length(Rtl8821cAgcBtgType2Table) div 2, Condition,
      @ApplyAgcPair, Device);
  WalkPhyTable(@Rtl8821cRfATable[0], Length(Rtl8821cRfATable) div 2, Condition, @ApplyRfPair, Device);
end;

{ --- Set up ----------------------------------------------------------------- }

{ rtw_bf_phy_init and the grouping bitmap. }
procedure InitializeBeamforming(Device: PAcDevice);
var
  Value: LongWord;
begin
  Value := Read32(Device, RegMuTxCtl);
  Value := Value or BitMuP1WaitStateEn;
  Value := (Value and not BitMaskRMuRl) or (($A shl BitShiftRMuRl) and BitMaskRMuRl);
  Value := Value and not BitEnMuMimo;
  Value := Value and not BitMaskRMuTableValid;
  Write32(Device, RegMuTxCtl, Value);
  Write8(Device, RegWmacMuBfOption, (3 shl BitShiftWmacTxmuAckpolicy) or BitWmacTxmuAckpolicyEn);
  Write16(Device, RegWmacMuBfCtl, 0);
  Set32(Device, RegTxbfCtrl, BitUseNdpaParameter);
  Write8(Device, RegNdpaOptCtrl, $10);
  WriteMask32(Device, RegBbpsfCtrl, BitMaskCsiRate, DescRate6m);
  Write32(Device, $1C94, $AFFFAFFF);
end;

procedure SetPhyParameters(Device: PAcDevice);
var
  Value, CrystalCap: Byte;
begin
  Value := Read8(Device, RegSysFuncEn) or BitFenPciea;
  Write8(Device, RegSysFuncEn, Value);
  Value := Value or BitFenBbRstb or BitFenBbGlbRst;
  Write8(Device, RegSysFuncEn, Value);
  Value := Value and not (BitFenBbRstb or BitFenBbGlbRst);
  Write8(Device, RegSysFuncEn, Value);
  Value := Value or BitFenBbRstb or BitFenBbGlbRst;
  Write8(Device, RegSysFuncEn, Value);
  Write8(Device, RegRfCtrl, BitRfEn or BitRfRstb or BitRfSdmRstb);
  WaitMicroseconds(10);
  Write8(Device, RegWlrf1 + 3, BitRfEn or BitRfRstb or BitRfSdmRstb);
  WaitMicroseconds(10);
  Clear32(Device, RegRxpsel, BitRxPselRst);
  LoadTables(Device);
  CrystalCap := Device^.Efuse.CrystalCap and $3F;
  WriteMask32(Device, RegAfeXtalCtrl, $7E000000, CrystalCap);
  WriteMask32(Device, RegAfePllCtrl, $7E, CrystalCap);
  WriteMask32(Device, RegCck0Fareport, (1 shl 18) or (1 shl 22), 0);
  Set32(Device, RegRxpsel, BitRxPselRst);
  Device^.ChannelParameters[0] := Read32(Device, RegTxsf2);
  Device^.ChannelParameters[1] := Read32(Device, RegTxsf6);
  Device^.ChannelParameters[2] := Read32(Device, RegTxfilter);
  { rtw_phy_init. }
  FillChar(Device^.FalseAlarmHistory, SizeOf(Device^.FalseAlarmHistory), 0);
  FillChar(Device^.GainHistory, SizeOf(Device^.GainHistory), 0);
  Device^.GainBitmap := 0;
  Device^.GainHistory[0] := ReadMask32(Device, ChipDigAddress, ChipDigMask);
  Device^.IqkDone := False;
  Device^.CckPdDefault := Read8(Device, RegCsratio) and $1F;
  { rtw_phy_cck_pd_init (in rtw_phy_init). }
  Device^.CckPdLevel := CckPdLv0;
  Device^.CckFalseAlarmAverage := CckFaAvgReset;
  InitializePowerTracking(Device);
  InitializeBeamforming(Device);
end;

{ --- Channels --------------------------------------------------------------- }

procedure SwitchRfSet(Device: PAcDevice; RfSet: Byte);
var
  Value: LongWord;
begin
  Set32(Device, RegDmemCtrl, BitWlRst);
  Set32(Device, RegSysCtrl, BitFenEn);
  Value := Read32(Device, RegRfectl);
  case RfSet of
    SwitchToBtg:
      begin
        Value := (Value or BBtgSwitch) and not (BCtrlSwitch or BWlSwitch or BWlgSwitch or BWlaSwitch);
        WriteMask32(Device, RegEnrxcca, Maskbyte2, BtgCca);
        WriteMask32(Device, RegEntxcck, Masklword, BtgLna);
      end;
    SwitchToWlanG:
      begin
        Value := (Value or BWlSwitch or BWlgSwitch) and not (BBtgSwitch or BCtrlSwitch or BWlaSwitch);
        WriteMask32(Device, RegEnrxcca, Maskbyte2, WlgCca);
        WriteMask32(Device, RegEntxcck, Masklword, WlgLna);
      end;
    SwitchToWlanA:
      Value := (Value or BWlSwitch or BWlaSwitch) and not (BBtgSwitch or BCtrlSwitch or BWlgSwitch);
  end;
  Write32(Device, RegRfectl, Value);
end;

procedure SetChannelRf(Device: PAcDevice; Channel, Bandwidth: Byte);
var
  Value: LongWord;
begin
  Value := ReadRf(Device, RfPathA, $18, RfregMask);
  Value := Value and not (Rf18BandMask or Rf18ChannelMask or Rf18RfsiMask or Rf18BwMask);
  if Channel <= 14 then
    Value := Value or Rf18Band2g
  else
    Value := Value or Rf18Band5g;
  Value := Value or (Channel and Rf18ChannelMask);
  if (Channel >= 100) and (Channel <= 140) then
    Value := Value or Rf18RfsiGe
  else if Channel > 140 then
    Value := Value or Rf18RfsiGt;
  case Bandwidth of
    RtwChannelWidth40: Value := Value or Rf18Bw40m;
    RtwChannelWidth80: Value := Value or Rf18Bw80m;
  else
    Value := Value or Rf18Bw20m;
  end;
  if Channel <= 14 then
  begin
    if Device^.Efuse.RfeBtg then
      SwitchRfSet(Device, SwitchToBtg)
    else
      SwitchRfSet(Device, SwitchToWlanG);
    WriteRf(Device, RfPathA, RfLutdbg, 1 shl 6, 1);
    WriteRf(Device, RfPathA, $64, $F, $F);
  end
  else
  begin
    SwitchRfSet(Device, SwitchToWlanA);
    WriteRf(Device, RfPathA, RfLutdbg, 1 shl 6, 0);
  end;
  WriteRf(Device, RfPathA, $18, RfregMask, Value);
  WriteRf(Device, RfPathA, RfXtalx2, 1 shl 19, 0);
  WriteRf(Device, RfPathA, RfXtalx2, 1 shl 19, 1);
end;

procedure SetChannelReceiveFilter(Device: PAcDevice; Bandwidth: Byte);
begin
  WriteMask32(Device, RegAcbb0, (1 shl 29) or (1 shl 28), 2);
  case Bandwidth of
    RtwChannelWidth40:
      begin
        WriteMask32(Device, RegAcbbrxfir, (1 shl 29) or (1 shl 28), 2);
        WriteMask32(Device, RegTxdfir, LongWord(1) shl 31, 0);
        WriteMask32(Device, RegChfir, LongWord(1) shl 31, 0);
      end;
    RtwChannelWidth80:
      begin
        WriteMask32(Device, RegAcbbrxfir, (1 shl 29) or (1 shl 28), 1);
        WriteMask32(Device, RegTxdfir, LongWord(1) shl 31, 0);
        WriteMask32(Device, RegChfir, LongWord(1) shl 31, 1);
      end;
  else
    WriteMask32(Device, RegAcbbrxfir, (1 shl 29) or (1 shl 28), 2);
    WriteMask32(Device, RegTxdfir, LongWord(1) shl 31, 1);
    WriteMask32(Device, RegChfir, LongWord(1) shl 31, 0);
  end;
end;

procedure SetChannelBaseband(Device: PAcDevice; Channel, Bandwidth, PrimaryIndex: Byte);
var
  Value: LongWord;
begin
  if Channel <= 14 then
  begin
    WriteMask32(Device, RegRxpsel, 1 shl 28, 1);
    WriteMask32(Device, RegCckCheck, 1 shl 7, 0);
    WriteMask32(Device, RegEntxcck, 1 shl 18, 0);
    WriteMask32(Device, RegRxccamsk, $0000FC00, 15);
    WriteMask32(Device, RegTxscaleA, $F00, 0);
    WriteMask32(Device, RegClktrk, $1FFE0000, $96A);
    if Channel = 14 then
    begin
      Write32(Device, RegTxsf2, $0000B81C);
      WriteMask32(Device, RegTxsf6, Masklword, 0);
      Write32(Device, RegTxfilter, $00003667);
    end
    else
    begin
      Write32(Device, RegTxsf2, Device^.ChannelParameters[0]);
      WriteMask32(Device, RegTxsf6, Masklword, Device^.ChannelParameters[1] and Masklword);
      Write32(Device, RegTxfilter, Device^.ChannelParameters[2]);
    end;
  end
  else if Channel > 35 then
  begin
    WriteMask32(Device, RegEntxcck, 1 shl 18, 1);
    WriteMask32(Device, RegCckCheck, 1 shl 7, 1);
    WriteMask32(Device, RegRxpsel, 1 shl 28, 0);
    WriteMask32(Device, RegRxccamsk, $0000FC00, 15);
    if Channel <= 64 then
      WriteMask32(Device, RegTxscaleA, $F00, 1)
    else if (Channel >= 100) and (Channel <= 144) then
      WriteMask32(Device, RegTxscaleA, $F00, 2)
    else if Channel >= 149 then
      WriteMask32(Device, RegTxscaleA, $F00, 3);
    if Channel <= 48 then
      WriteMask32(Device, RegClktrk, $1FFE0000, $494)
    else if (Channel >= 52) and (Channel <= 64) then
      WriteMask32(Device, RegClktrk, $1FFE0000, $453)
    else if (Channel >= 100) and (Channel <= 116) then
      WriteMask32(Device, RegClktrk, $1FFE0000, $452)
    else if (Channel >= 118) and (Channel <= 177) then
      WriteMask32(Device, RegClktrk, $1FFE0000, $412);
  end;
  case Bandwidth of
    RtwChannelWidth40:
      begin
        if PrimaryIndex = 1 then
          Set32(Device, RegRxsb, 1 shl 4)
        else
          Clear32(Device, RegRxsb, 1 shl 4);
        Value := Read32(Device, RegAdcclk) and $FF3FF300;
        Value := Value or $20020000 or ((LongWord(PrimaryIndex) and $F) shl 2) or RtwChannelWidth40;
        Write32(Device, RegAdcclk, Value);
      end;
    RtwChannelWidth80:
      begin
        Value := Read32(Device, RegAdcclk) and $FCFFCF00;
        Value := Value or $40040000 or ((LongWord(PrimaryIndex) and $F) shl 2) or RtwChannelWidth80;
        Write32(Device, RegAdcclk, Value);
      end;
  else
    Value := Read32(Device, RegAdcclk) and $FFCFFC00;
    Write32(Device, RegAdcclk, Value or $10010000);
  end;
  WriteMask32(Device, RegAdc160, 1 shl 30, 1);
end;

{ rtw8821c_get_bb_swing. }
function BasebandSwing(Device: PAcDevice; Channel: Byte): LongWord;
const
  SwingSettings: array[0..3] of LongWord = ($200, $16A, $101, $0B6);
var
  Swing: Byte;
begin
  if Channel <= 14 then
    Swing := Device^.Efuse.TransmitSwing2g
  else
    Swing := Device^.Efuse.TransmitSwing5g;
  if Swing > 9 then
    Swing := 0;
  Result := SwingSettings[Swing div 3];
end;

procedure SetChannelMac(Device: PAcDevice; Channel, Bandwidth, PrimaryIndex: Byte);
var
  Sc40: Byte;
  Value: LongWord;
  Value8: Byte;
begin
  Sc40 := 0;
  if Bandwidth = RtwChannelWidth80 then
  begin
    if (PrimaryIndex = RtwSc20Upper) or (PrimaryIndex = RtwSc20Upmost) then
      Sc40 := RtwSc40Upper
    else
      Sc40 := RtwSc40Lower;
  end;
  Write8(Device, RegDataSc, TransmitScFields(PrimaryIndex, Sc40));
  Value := Read32(Device, RegWmacTrxptclCtl) and not BitRfmod;
  case Bandwidth of
    RtwChannelWidth80: Value := Value or BitRfmod80m;
    RtwChannelWidth40: Value := Value or BitRfmod40m;
  end;
  Write32(Device, RegWmacTrxptclCtl, Value);
  Value := Read32(Device, RegAfeCtrl1) and not BitMacClkSel;
  Value := Value or (MacClkHwDef80m shl BitShiftMacClkSel);
  Write32(Device, RegAfeCtrl1, Value);
  Write8(Device, RegUstimeTsf, MacClkSpeed);
  Write8(Device, RegUstimeEdca, MacClkSpeed);
  Value8 := Read8(Device, RegCckCheck) and not BitCheckCckEn;
  if Channel > 14 then
    Value8 := Value8 or BitCheckCckEn;
  Write8(Device, RegCckCheck, Value8);
end;

function ChannelFrequency(Channel: Byte): LongWord;
begin
  if Channel <= 14 then
  begin
    if Channel = 14 then
      Result := 2484
    else
      Result := 2407 + LongWord(Channel) * 5;
  end
  else
    Result := 5000 + LongWord(Channel) * 5;
end;

procedure SetChannel(Device: PAcDevice; PrimaryChannel, CenterChannel, Bandwidth: Byte);
var
  CenterFrequency, PrimaryFrequency: LongWord;
  PrimaryIndex: Byte;
begin
  CenterFrequency := ChannelFrequency(CenterChannel);
  PrimaryFrequency := ChannelFrequency(PrimaryChannel);
  Device^.CenterByBandwidth[RtwChannelWidth20] := PrimaryChannel;
  if Bandwidth <= RtwChannelWidth80 then
    Device^.CenterByBandwidth[Bandwidth] := CenterChannel;
  case Bandwidth of
    RtwChannelWidth40:
      if PrimaryFrequency > CenterFrequency then
        PrimaryIndex := RtwSc20Upper
      else
        PrimaryIndex := RtwSc20Lower;
    RtwChannelWidth80:
      if PrimaryFrequency > CenterFrequency then
      begin
        if PrimaryFrequency - CenterFrequency = 10 then
          PrimaryIndex := RtwSc20Upper
        else
          PrimaryIndex := RtwSc20Upmost;
        Device^.CenterByBandwidth[RtwChannelWidth40] := CenterChannel + 4;
      end
      else
      begin
        if CenterFrequency - PrimaryFrequency = 10 then
          PrimaryIndex := RtwSc20Lower
        else
          PrimaryIndex := RtwSc20Lowest;
        Device^.CenterByBandwidth[RtwChannelWidth40] := CenterChannel - 4;
      end;
  else
    PrimaryIndex := RtwScDontCare;
  end;
  Device^.PrimaryChannelIndex := PrimaryIndex;
  Device^.Bandwidth := Bandwidth;
  Device^.Channel := PrimaryChannel;
  Device^.CenterChannel := CenterChannel;
  if CenterChannel > 14 then
    Device^.Band := 1
  else
    Device^.Band := 0;
  { rtw8821c_set_channel. }
  SetChannelBaseband(Device, CenterChannel, Bandwidth, PrimaryIndex);
  WriteMask32(Device, RegTxscaleA, $FFE00000, BasebandSwing(Device, CenterChannel));
  InitializePowerTracking(Device);
  SetChannelMac(Device, CenterChannel, Bandwidth, PrimaryIndex);
  SetChannelRf(Device, CenterChannel, Bandwidth);
  SetChannelReceiveFilter(Device, Bandwidth);
end;

{ --- Calibration and tracking ----------------------------------------------- }

procedure CalibratePhy(Device: PAcDevice; Associated: Boolean);
var
  Counter: Integer;
begin
  SendIqk(Device, False, Associated);
  Counter := 0;
  while Counter < 300 do
  begin
    if ReadRf(Device, RfPathA, RfDtxlok, RfregMask) = $ABCDE then
      Break;
    WaitMilliseconds(20);
    Inc(Counter);
  end;
  WriteRf(Device, RfPathA, RfDtxlok, RfregMask, 0);
  Device^.IqkDone := True;
  Device^.IqkCounter := Counter;
  Device^.IqkFailMask := ReadMask32(Device, RegIqkfailmsk, $FF);
end;

end.
