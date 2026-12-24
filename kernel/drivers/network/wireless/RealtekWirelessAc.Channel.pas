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
  rtw88's rtw_set_channel around the 8821C's set_channel: the band
  switch notice to the coexistence side, the transmit power level for
  the channel, and need_rfk for a channel set outside a scan
  (rtw_chip_prepare_tx calibrates before the connection's frames). Also
  the frequency and width conversions for the 802.11 layer's channels.
}
unit RealtekWirelessAc.Channel;

{$mode objfpc}

interface

uses
  RealtekWirelessAc.Device;

{ The channel number of a 2.4 or 5 GHz frequency (MHz); 0 if neither. }
function FrequencyChannel(Frequency: LongWord): Byte;
{ RTW_CHANNEL_WIDTH_* for a width in MHz (20 for anything not 40 or
  80: the RTL8821C does no 160 MHz). }
function ChannelWidthOf(Megahertz: LongWord): Byte;
function WidthMegahertz(Width: Byte): LongWord;
{ rtw_set_channel: False if the channel is not one of the chip's. }
function TuneChannel(Device: PAcDevice; Frequency, CenterFrequency, WidthMhz: LongWord): Boolean;
{ The centre frequency of the channel tuned to (0 before the first). }
function CenterFrequencyOf(Device: PAcDevice): LongWord;
{ rtw_chip_prepare_tx (from mgd_prepare_tx, after
  rtw_coex_connect_notify(COEX_ASSOCIATE_START)). }
procedure PrepareTransmit(Device: PAcDevice);

implementation

uses
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Phy,
  RealtekWirelessAc.TransmitPower,
  RealtekWirelessAc.Coexistence;

function FrequencyChannel(Frequency: LongWord): Byte;
begin
  if Frequency = 2484 then
    Result := 14
  else if (Frequency >= 2412) and (Frequency <= 2472) then
    Result := (Frequency - 2407) div 5
  else if (Frequency >= 5180) and (Frequency <= 5885) then
    Result := (Frequency - 5000) div 5
  else
    Result := 0;
end;

function ChannelWidthOf(Megahertz: LongWord): Byte;
begin
  case Megahertz of
    40: Result := RtwChannelWidth40;
    80: Result := RtwChannelWidth80;
  else
    Result := RtwChannelWidth20;
  end;
end;

function WidthMegahertz(Width: Byte): LongWord;
begin
  case Width of
    RtwChannelWidth40: Result := 40;
    RtwChannelWidth80: Result := 80;
  else
    Result := 20;
  end;
end;

function TuneChannel(Device: PAcDevice; Frequency, CenterFrequency, WidthMhz: LongWord): Boolean;
var
  Primary, Center, Width: Byte;
begin
  Primary := FrequencyChannel(Frequency);
  Width := ChannelWidthOf(WidthMhz);
  if Width = RtwChannelWidth20 then
    Center := Primary
  else
    Center := FrequencyChannel(CenterFrequency);
  if (Primary = 0) or (Center = 0) or ((Primary <= 14) and (Width = RtwChannelWidth80)) then
    Exit(False);
  SetChannel(Device, Primary, Center, Width);
  Device^.Frequency := Frequency;
  if Device^.Band = 1 then
    CoexSwitchBandNotify(Device, CoexSwitchBandTo5g)
  else if Device^.Scanning then
    CoexSwitchBandNotify(Device, CoexSwitchBandTo24g)
  else
    CoexSwitchBandNotify(Device, CoexSwitchBandTo24gNotForScan);
  SetTransmitPowerLevel(Device, Center);
  if not Device^.Scanning then
    Device^.NeedCalibration := True;
  Result := True;
end;

function CenterFrequencyOf(Device: PAcDevice): LongWord;
begin
  if Device^.CenterChannel > 14 then
    Result := 5000 + LongWord(Device^.CenterChannel) * 5
  else if Device^.CenterChannel = 14 then
    Result := 2484
  else if Device^.CenterChannel <> 0 then
    Result := 2407 + LongWord(Device^.CenterChannel) * 5
  else
    Result := 0;
end;

procedure PrepareTransmit(Device: PAcDevice);
begin
  CoexConnectNotify(Device, CoexAssociateStart);
  if Device^.NeedCalibration then
  begin
    Device^.NeedCalibration := False;
    CalibratePhy(Device, Device^.Associated);
  end;
end;

end.
