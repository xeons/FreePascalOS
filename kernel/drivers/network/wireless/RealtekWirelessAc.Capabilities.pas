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
  What the RTL8821CE offers the 802.11 layer, as rtw88 tells mac80211
  (main.c's rtw_set_supported_band, rtw_init_ht_cap, rtw_init_vht_cap,
  rtw_init_wiphy): 2.4 GHz channels 1-14 and 5 GHz 36-64, 100-144,
  149-165 with the legacy rates in bit rate order, HT with one stream
  (40 MHz if the hardware feature report has it), VHT unless the report
  forbids it, CCMP in the hardware and BIP in the layer's software (rtw88
  leaves BIP to mac80211), SAE and management frame protection, and the
  firmware's version.
}
unit RealtekWirelessAc.Capabilities;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  RealtekWirelessAc.Device;

procedure DescribeCapabilities(Device: PAcDevice; out Capabilities: TWirelessCapabilities);

implementation

uses
  Abi.SystemCalls,
  IntelWireless.Bytes,
  Wireless.Definitions,
  RealtekWirelessAc.Registers;

procedure AddBand(var Band: TWirelessBand; Is5Ghz: Boolean; const Channels: array of Byte; const Rates: array of Byte);
var
  Index: Integer;
begin
  Band.ChannelCount := Length(Channels);
  for Index := 0 to High(Channels) do
  begin
    if Is5Ghz then
      Band.Frequencies[Index] := 5000 + Channels[Index] * 5
    else if Channels[Index] = 14 then
      Band.Frequencies[Index] := 2484
    else
      Band.Frequencies[Index] := 2407 + Channels[Index] * 5;
    { DFS channels: listen only (the layer's rules decide too). }
    if Is5Ghz and (Channels[Index] >= 52) and (Channels[Index] <= 144) then
      Band.ChannelFlags[Index] := BandChannelDfs or BandChannelPassive;
    { No 160 MHz on the RTL8821C. }
    Band.ChannelFlags[Index] := Band.ChannelFlags[Index] or BandChannelNo160;
  end;
  Band.RateCount := Length(Rates);
  for Index := 0 to High(Rates) do
    Band.Rates[Index] := Rates[Index];
end;

procedure DescribeCapabilities(Device: PAcDevice; out Capabilities: TWirelessCapabilities);
const
  { rtw_init_ht_cap with one stream, and mac80211's SM power save off:
    cap 0x196E (0x092C without 40 MHz), A-MPDU 64K and density 2 (0x0B),
    MCS 0-7 and 32, 150 Mbit/s, TX MCS set defined. }
  HtCapabilities: array[0..27] of Byte = (45, 26, $6E, $19, $0B, $FF, $00, $00, $00, $01, $00, $00, $00, $00,
    $00, $96, $00, $01, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00);
  { rtw_init_vht_cap: cap 0x03D07122, MCS 0-9 on one stream, 390. }
  VhtCapabilities: array[0..13] of Byte = (191, 12, $22, $71, $D0, $03, $FE, $FF, $86, $01, $FE, $FF, $86, $01);
var
  Position: Integer;

  procedure Append(Text: PChar);
  begin
    while (Text^ <> #0) and (Position < High(Capabilities.FirmwareVersion)) do
    begin
      Capabilities.FirmwareVersion[Position] := Text^;
      Inc(Position);
      Inc(Text);
    end;
  end;

  procedure AppendNumber(Value: Word);
  var
    Digits: array[0..4] of Char;
    Count: Integer;
  begin
    Count := 0;
    repeat
      Digits[Count] := Char(Ord('0') + Value mod 10);
      Value := Value div 10;
      Inc(Count);
    until Value = 0;
    while (Count > 0) and (Position < High(Capabilities.FirmwareVersion)) do
    begin
      Dec(Count);
      Capabilities.FirmwareVersion[Position] := Digits[Count];
      Inc(Position);
    end;
  end;

begin
  FillChar(Capabilities, SizeOf(Capabilities), 0);
  Capabilities.Flags := CapabilityHighThroughput or CapabilityProtectedManagement or CapabilitySae or
    CapabilityScanWhileAssociated;
  AddBand(Capabilities.Bands[0], False, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14],
    [2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108]);
  AddBand(Capabilities.Bands[1], True, [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128,
    132, 136, 140, 144, 149, 153, 157, 161, 165], [12, 18, 24, 36, 48, 72, 96, 108]);
  Capabilities.HtCapabilitiesLength := SizeOf(HtCapabilities);
  Move(HtCapabilities[0], Capabilities.HtCapabilities[0], SizeOf(HtCapabilities));
  if (Device^.HardwareCapabilityBandwidth and (1 shl RtwChannelWidth40)) = 0 then
  begin
    Capabilities.HtCapabilities[2] := $2C;
    Capabilities.HtCapabilities[3] := $09;
  end;
  if (Device^.HardwareCapabilityProtocol = EfuseHwCapIgnore) or
    (Device^.HardwareCapabilityProtocol = EfuseHwCapPtclVht) then
  begin
    Capabilities.Flags := Capabilities.Flags or CapabilityVeryHighThroughput;
    Capabilities.VhtCapabilitiesLength := SizeOf(VhtCapabilities);
    Move(VhtCapabilities[0], Capabilities.VhtCapabilities[0], SizeOf(VhtCapabilities));
  end;
  Capabilities.Ciphers := (1 shl WirelessCipherCcmp128) or (1 shl WirelessCipherBipCmac128);
  Capabilities.MaximumScanSsids := MaximumScanSsids;
  Position := 0;
  Append('rtw88 ');
  AppendNumber(Device^.FirmwareVersion);
  Append('.');
  AppendNumber(Device^.FirmwareSubVersion);
  Append('.');
  AppendNumber(Device^.FirmwareSubIndex);
end;

end.
