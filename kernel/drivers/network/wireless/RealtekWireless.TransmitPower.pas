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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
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
  The RTL8852B's transmit power (rtw8852bx_set_txpwr and friends): the
  by-rate powers and their offsets, the transmit shape, the limits and
  RU limits of the regulatory domain for the channel, all from the
  firmware file's tables (RealtekWireless.PowerTables), and the BB's
  power references of both paths; the power unit's set-up after the BB
  table (__rtw8852bx_init_txpwr_unit).
}
unit RealtekWireless.TransmitPower;

{$mode objfpc}

interface

uses
  RealtekWireless.Device,
  RealtekWireless.ChannelPlan;

procedure SetTransmitPower(Device: PRealtekDevice; const Channel: TRealtekChannel);
{ __rtw8852bx_init_txpwr_unit. }
procedure InitializeTransmitPowerUnit(Device: PRealtekDevice);
{ __rtw8852bx_set_txpwr_ctrl: the references with no path offset. }
procedure SetTransmitPowerControl(Device: PRealtekDevice);

implementation

uses
  RealtekWireless.PowerTables,
  RealtekWireless.Phy,
  Debug.Output;

const
  RegPwrByRate = $D2C0;
  RegPwrRateOfstCtrl = $D204;
  RegPwrLmt = $D2EC;
  RegPwrRuLmt = $D33C;
  RegPwrRateCtrl = $D200;
  BitPwrRef = $FFFFC00;
  RegPwrUlCtrl2 = $D248;
  RegPwrCoextCtrl = $D220;
  RegPwrUlCtrl0 = $D240;
  RegPwrUlTbCtrl = $D288;
  BitPwrUlTbCtrlEn = $80000000;
  RegPwrUlTb1t = $D28C;
  RegPwrUlTb2t = $D290;
  BitPwrUlTbMask = $1F;
  BitDpdAll = $7FFFFFF;
  RegDcfoOpt = $4494;
  BitTxshapeTriangularCfg = $3000000;
  RegTxfir0 = $2300;
  PathPowerBase: array[0..1] of LongWord = ($5800, $7800);

  { rtw8852bx_bb_set_tx_shape_dfir. }
  ShapeFlat: array[0..7] of LongWord = ($023D23FF, $0029B354, $000FC1C8, $00FDB053, $00F86F9A, $06FAEF92,
    $00FE5FCC, $00FFDFF5);
  ShapeSharp: array[0..7] of LongWord = ($023D83FF, $002C636A, $0013F204, $00008090, $00F87FB0, $06F99F83,
    $00FDBFBA, $00003FF5);
  ShapeSharpChannel14: array[0..7] of LongWord = ($023B13FF, $001C42DE, $00FDB0AD, $00F60F6E, $00FD8F92,
    $0602D011, $0001C02C, $00FFF00A);

{ rtw8852bx_set_txpwr_ref with the path offset (1/8 dB, A minus B). }
procedure SetReference(Device: PRealtekDevice; PathOffset: SmallInt);
var
  Decrease: array[0..1] of Word;
  Path: Integer;
begin
  WriteMask32(Device, RegPwrRateCtrl, BitPwrRef, 0);
  if PathOffset > 0 then
  begin
    Decrease[0] := 0;
    Decrease[1] := PathOffset;
  end
  else
  begin
    Decrease[0] := -PathOffset;
    Decrease[1] := 0;
  end;
  for Path := 0 to 1 do
    BbWriteMask32(Device, PathPowerBase[Path] + 4, BitDpdAll, TxPowerReference(0, Decrease[Path]));
  for Path := 0 to 1 do
    BbWriteMask32(Device, PathPowerBase[Path] + 8, BitDpdAll, TxPowerReference(0, Decrease[Path]));
end;

procedure SetTxShape(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  CckShape, OfdmShape: Byte;
  Index: Integer;
begin
  CckShape := TxShapeIndex(Device^.PowerTables, Channel.Band, RateSectionCck, Device^.Regulatory[Channel.Band]);
  OfdmShape := TxShapeIndex(Device^.PowerTables, Channel.Band, RateSectionOfdm, Device^.Regulatory[Channel.Band]);
  if Channel.Band = RealtekBand2Ghz then
    for Index := 0 to 7 do
      if Channel.Channel = 14 then
        BbWrite32(Device, RegTxfir0 + LongWord(Index) * 4, ShapeSharpChannel14[Index])
      else if CckShape = 0 then
        BbWrite32(Device, RegTxfir0 + LongWord(Index) * 4, ShapeFlat[Index])
      else
        BbWrite32(Device, RegTxfir0 + LongWord(Index) * 4, ShapeSharp[Index]);
  BbWriteMask32(Device, RegDcfoOpt, BitTxshapeTriangularCfg, OfdmShape);
end;

procedure SetTransmitPower(Device: PRealtekDevice; const Channel: TRealtekChannel);
var
  Words: TPowerWords;
  Index, TxCount: Integer;
  Address: LongWord;
begin
  if not Device^.PowerTables.ByRate.Present then
    SayLine(Device, 'TX power: the firmware file has no by-rate table; the power stays at the BB defaults');
  ByRateWordsOf(Device^.PowerTables, Channel.Band, Words);
  for Index := 0 to ByRateWords - 1 do
    Write32(Device, RegPwrByRate + LongWord(Index) * 4, Words[Index]);
  WriteMask32(Device, RegPwrRateOfstCtrl, $FFFFF, RateOffsetWord(Device^.PowerTables, Channel.Band));
  SetTxShape(Device, Channel);
  Address := RegPwrLmt;
  for TxCount := 0 to 1 do
  begin
    LimitWordsOf(Device^.PowerTables, Channel, TxCount, Device^.Regulatory[Channel.Band], Words);
    for Index := 0 to LimitWords - 1 do
    begin
      Write32(Device, Address, Words[Index]);
      Inc(Address, 4);
    end;
  end;
  Address := RegPwrRuLmt;
  for TxCount := 0 to 1 do
  begin
    LimitRuWordsOf(Device^.PowerTables, Channel, TxCount, Device^.Regulatory[Channel.Band], Words);
    for Index := 0 to LimitRuWords - 1 do
    begin
      Write32(Device, Address, Words[Index]);
      Inc(Address, 4);
    end;
  end;
  { rtw8852bx_set_txpwr_diff: no antenna gain or SAR difference. }
  SetReference(Device, 0);
end;

procedure InitializeTransmitPowerUnit(Device: PRealtekDevice);
begin
  Write32(Device, RegPwrUlCtrl2, $07763333);
  Write32(Device, RegPwrCoextCtrl, $01EBF000);
  Write32(Device, RegPwrUlCtrl0, $0002F8FF);
  { __rtw8852bx_set_txpwr_ul_tb_offset(0). }
  Set32(Device, RegPwrUlTbCtrl, BitPwrUlTbCtrlEn);
  WriteMask32(Device, RegPwrUlTb1t, BitPwrUlTbMask, 0);
  WriteMask32(Device, RegPwrUlTb2t, BitPwrUlTbMask, LongWord(-3) and BitPwrUlTbMask);
end;

procedure SetTransmitPowerControl(Device: PRealtekDevice);
begin
  SetReference(Device, 0);
end;

end.
