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
  The channel as rtw89 describes it (struct rtw89_chan, chan.c's
  rtw89_chan_create): the centre and primary channels, band, width,
  subband, the primary 20 MHz channel's index in the wide channel; and
  the numbers derived from it that the set-channel routines write
  (rtw89_phy_get_txsc, rtw89_encode_chan_idx, the 885xB's SCO
  compensation, the gain bands). Pure: host tested.
}
unit RealtekWireless.ChannelPlan;

{$mode objfpc}

interface

const
  { enum rtw89_band. }
  RealtekBand2Ghz = 0;
  RealtekBand5Ghz = 1;
  RealtekBand6Ghz = 2;

  { enum rtw89_bandwidth. }
  RealtekWidth20 = 0;
  RealtekWidth40 = 1;
  RealtekWidth80 = 2;
  RealtekWidth160 = 3;

  { enum rtw89_subband. }
  Subband2Ghz = 0;
  Subband5GhzBand1 = 1;
  Subband5GhzBand3 = 3;
  Subband5GhzBand4 = 4;
  Subband6GhzFirst = 5;

  { enum rtw89_sc_offset (the primary channel in a wide one). }
  SubchannelDontCare = 0;
  Subchannel20Upper = 1;
  Subchannel20Lower = 2;
  Subchannel20Upmost = 3;
  Subchannel20Lowest = 4;

  { enum rtw89_phy_bb_gain_band. }
  GainBand2Ghz = 0;
  GainBand5GhzLow = 1;
  GainBand5GhzMid = 2;
  GainBand5GhzHigh = 3;
  GainBandCount = 8;

  { enum rtw89_gain_offset. }
  GainOffset2GhzCck = 0;
  GainOffset2GhzOfdm = 1;
  GainOffset5GhzLow = 2;
  GainOffset5GhzMid = 3;
  GainOffset5GhzHigh = 4;
  GainOffsetCount = 13;

type
  TRealtekChannel = record
    Valid: Boolean;
    { The centre channel of the whole width and the primary 20 MHz one. }
    Channel: Byte;
    PrimaryChannel: Byte;
    Band: Byte;
    Width: Byte;
    { MHz. }
    Frequency: Word;
    PrimaryFrequency: Word;
    Subband: Byte;
    PrimaryIndex: Byte;
    PrimarySubbandIndex: Byte;
  end;

{ The channel number of a frequency (MHz) and its band; False if none. }
function RealtekChannelOf(Frequency: LongWord; out Channel, Band: Byte): Boolean;
{ rtw89_chan_create from frequencies: the primary 20 MHz channel, the
  centre of the whole channel (0: the primary's) and the width in MHz
  (20, 40, 80, 160). }
function MakeRealtekChannel(PrimaryFrequency, CenterFrequency, WidthMhz: LongWord; out Channel: TRealtekChannel):
  Boolean;
{ rtw89_phy_get_txsc: the subchannel index of a DataWidth transmission. }
function TransmitSubchannel(const Channel: TRealtekChannel; DataWidth: Byte): Byte;
{ rtw89_encode_chan_idx. }
function EncodeChannelIndex(CenterChannel, Band: Byte): Byte;
{ rtw8852bx_sco_mapping. }
function ScoCompensation(CenterChannel: Byte): Byte;
{ rtw89_subband_to_bb_gain_band, rtw89_subband_to_gain_offset_band_of_ofdm. }
function BbGainBandOf(Subband: Byte): Byte;
function GainOffsetBandOf(Subband: Byte): Byte;
{ The width in MHz of a RealtekWidth* value. }
function WidthMegahertz(Width: Byte): LongWord;
{ C's >> on a signed value (rounding down). }
function ShiftRightSigned(Value: LongInt; Count: Integer): LongInt;

implementation

uses
  IntelWireless.Bytes;

function RealtekChannelOf(Frequency: LongWord; out Channel, Band: Byte): Boolean;
begin
  Result := True;
  if Frequency = 2484 then
  begin
    Channel := 14;
    Band := RealtekBand2Ghz;
  end
  else if (Frequency >= 2412) and (Frequency <= 2472) then
  begin
    Channel := (Frequency - 2407) div 5;
    Band := RealtekBand2Ghz;
  end
  else if Frequency = 5935 then
  begin
    Channel := 2;
    Band := RealtekBand6Ghz;
  end
  else if (Frequency >= 5955) and (Frequency <= 7115) then
  begin
    Channel := (Frequency - 5950) div 5;
    Band := RealtekBand6Ghz;
  end
  else if (Frequency >= 5160) and (Frequency <= 5885) then
  begin
    Channel := (Frequency - 5000) div 5;
    Band := RealtekBand5Ghz;
  end
  else
  begin
    Channel := 0;
    Band := 0;
    Result := False;
  end;
end;

function SubbandOf(Band, Center: Byte): Byte;
begin
  case Band of
    RealtekBand5Ghz:
      if Center >= 149 then
        Result := Subband5GhzBand4
      else if Center >= 100 then
        Result := Subband5GhzBand3
      else
        Result := Subband5GhzBand1;
    RealtekBand6Ghz:
      if Center >= 225 then
        Result := Subband6GhzFirst + 7
      else if Center >= 33 then
        Result := Subband6GhzFirst + (Center - 1) div 32
      else
        Result := Subband6GhzFirst;
  else
    Result := Subband2Ghz;
  end;
end;

function ShiftRightSigned(Value: LongInt; Count: Integer): LongInt;
begin
  if Value >= 0 then
    Result := Value shr Count
  else
    Result := -LongInt(LongWord(-(Value + 1)) shr Count) - 1;
end;

function WidthMegahertz(Width: Byte): LongWord;
begin
  case Width of
    RealtekWidth40: Result := 40;
    RealtekWidth80: Result := 80;
    RealtekWidth160: Result := 160;
  else
    Result := 20;
  end;
end;

function MakeRealtekChannel(PrimaryFrequency, CenterFrequency, WidthMhz: LongWord; out Channel: TRealtekChannel):
  Boolean;
var
  PrimaryNumber, CenterNumber, Band, CenterBand: Byte;
  Offset: LongWord;
const
  PrimarySubbandBase: array[0..3] of Byte = (0, 2, 6, 14);
begin
  FillChar(Channel, SizeOf(Channel), 0);
  Result := False;
  if CenterFrequency = 0 then
    CenterFrequency := PrimaryFrequency;
  if not RealtekChannelOf(PrimaryFrequency, PrimaryNumber, Band) then
    Exit;
  case WidthMhz of
    40: Channel.Width := RealtekWidth40;
    80: Channel.Width := RealtekWidth80;
    160: Channel.Width := RealtekWidth160;
  else
    Channel.Width := RealtekWidth20;
    CenterFrequency := PrimaryFrequency;
  end;
  if not RealtekChannelOf(CenterFrequency, CenterNumber, CenterBand) or (CenterBand <> Band) then
    Exit;
  Channel.Channel := CenterNumber;
  Channel.PrimaryChannel := PrimaryNumber;
  Channel.Band := Band;
  Channel.Frequency := CenterFrequency;
  Channel.PrimaryFrequency := PrimaryFrequency;
  Channel.Subband := SubbandOf(Band, CenterNumber);
  { rtw89_get_primary_chan_idx. }
  case Channel.Width of
    RealtekWidth40:
      if PrimaryFrequency > CenterFrequency then
        Channel.PrimaryIndex := Subchannel20Upper
      else
        Channel.PrimaryIndex := Subchannel20Lower;
    RealtekWidth80, RealtekWidth160:
      if PrimaryFrequency > CenterFrequency then
      begin
        Offset := (PrimaryFrequency - CenterFrequency - 10) div 20;
        Channel.PrimaryIndex := Subchannel20Upper + Offset * 2;
      end
      else
      begin
        Offset := (CenterFrequency - PrimaryFrequency - 10) div 20;
        Channel.PrimaryIndex := Subchannel20Lower + Offset * 2;
      end;
  else
    Channel.PrimaryIndex := SubchannelDontCare;
  end;
  { rtw89_get_primary_sb_idx. }
  Channel.PrimarySubbandIndex := (PrimarySubbandBase[Channel.Width] + PrimaryNumber - CenterNumber) div 4;
  Channel.Valid := True;
  Result := True;
end;

function TransmitSubchannel(const Channel: TRealtekChannel; DataWidth: Byte): Byte;
var
  Primary, Center, Step: Byte;
begin
  Result := 0;
  Primary := Channel.PrimaryChannel;
  Center := Channel.Channel;
  if (Channel.Width = DataWidth) or (Channel.Width = RealtekWidth20) then
    Exit;
  if Primary > Center then
    Step := (Primary - Center) shr 1
  else
    Step := ((Center - Primary) shr 1) + 1;
  case Channel.Width of
    RealtekWidth40:
      if Primary > Center then
        Result := 1
      else
        Result := 2;
    RealtekWidth80:
      if DataWidth = RealtekWidth20 then
        Result := Step
      else if Primary > Center then
        Result := 9
      else
        Result := 10;
    RealtekWidth160:
      if DataWidth = RealtekWidth20 then
        Result := Step
      else if DataWidth = RealtekWidth40 then
        case Step of
          1, 3: Result := 9;
          5, 7: Result := 11;
          2, 4: Result := 10;
          6, 8: Result := 12;
        end
      else if Primary > Center then
        Result := 13
      else
        Result := 14;
  end;
end;

const
  ChannelBaseTable: array[0..15] of Byte = (1, $FF, 36, 100, 132, 149, $FF, 1, 33, 65, 97, 129, 161, 193, 225, $FF);

function EncodeChannelIndex(CenterChannel, Band: Byte): Byte;
var
  First, Last, Index: Integer;
begin
  case Band of
    RealtekBand2Ghz:
      Exit(CenterChannel and $F);
    RealtekBand5Ghz:
      begin
        First := 2;
        Last := 5;
      end;
    RealtekBand6Ghz:
      begin
        First := 7;
        Last := 14;
      end;
  else
    Exit(0);
  end;
  Index := Last;
  while (Index >= First) and (CenterChannel < ChannelBaseTable[Index]) do
    Dec(Index);
  if Index < First then
    Exit(0);
  Result := (Index shl 4) or (((CenterChannel - ChannelBaseTable[Index]) shr 1) and $F);
end;

function ScoCompensation(CenterChannel: Byte): Byte;
begin
  case CenterChannel of
    1: Result := 109;
    2..6: Result := 108;
    7..10: Result := 107;
    11..14: Result := 106;
    36, 38: Result := 51;
    40..58: Result := 50;
    60..64: Result := 49;
    100, 102: Result := 48;
    104..126: Result := 47;
    128..151: Result := 46;
    153..177: Result := 45;
  else
    Result := 0;
  end;
end;

function BbGainBandOf(Subband: Byte): Byte;
begin
  case Subband of
    Subband5GhzBand1: Result := GainBand5GhzLow;
    Subband5GhzBand3: Result := GainBand5GhzMid;
    Subband5GhzBand4: Result := GainBand5GhzHigh;
    Subband6GhzFirst..Subband6GhzFirst + 7: Result := 4 + (Subband - Subband6GhzFirst) div 2;
  else
    Result := GainBand2Ghz;
  end;
end;

function GainOffsetBandOf(Subband: Byte): Byte;
begin
  case Subband of
    Subband5GhzBand1: Result := GainOffset5GhzLow;
    Subband5GhzBand3: Result := GainOffset5GhzMid;
    Subband5GhzBand4: Result := GainOffset5GhzHigh;
    Subband6GhzFirst..Subband6GhzFirst + 7: Result := 5 + Subband - Subband6GhzFirst;
  else
    Result := GainOffset2GhzOfdm;
  end;
end;

end.
