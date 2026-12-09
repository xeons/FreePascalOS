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
  The rate adaptation the firmware is given for the access point
  (phy.c's rtw89_phy_ra_sta_update for a station): the modes and the
  rate mask from its HT, VHT and HE capabilities and the legacy rates
  agreed on (get_mcs_ra_mask, get_he_ra_mask, the two-stream masks, the
  RSSI floor), the bandwidth, short guard interval, STBC and LDPC; the
  element bytes come from the association response. Pure: host tested.
}
unit RealtekWireless.RateSelection;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWireless.CommandLayouts;

const
  { enum rtw89_ra_mode. }
  RateModeCck = $01;
  RateModeOfdm = $02;
  RateModeHt = $04;
  RateModeVht = $08;
  RateModeHe = $10;

{ Elements: the access point's (response) elements; LegacyRates: a bit
  per rate of the band in rtw89's order (2.4 GHz: 1, 2, 5.5, 11, then
  the eight OFDM rates; 5 GHz: the eight OFDM rates); Width the
  association's RealtekWidth*; RawRssi as rtw89 averages it (0 when
  unknown: no floor). }
procedure SelectRates(Elements: PByte; ElementsLength: Integer; Band2Ghz: Boolean; LegacyRates: LongWord;
  Width, MacId, RawRssi: Byte; UseHt, UseVht, UseHe: Boolean; out Info: TRateAdaptation);
{ get_mcs_ra_mask. }
function McsRateMask(McsMap: Word; HighestMcs, Gap: Byte): QWord;

implementation

uses
  IntelWireless.Bytes,
  RealtekWireless.Descriptors;

const
  MaskCckRates = $F;
  MaskOfdmRates = $FF0;
  MaskSubCckRates = $5;
  MaskSubOfdmRates = $10;
  HtRateMasks: array[0..1] of QWord = ($FF000, $FF000000);
  VhtRateMasks: array[0..1] of QWord = ($3FF000, $3FF000000);
  HeRateMasks: array[0..1] of QWord = ($FFF000, $FFF000000);
  TransmitStreams = 2;

function BitsUpTo(Highest: Integer): QWord;
begin
  if Highest < 0 then
    Exit(0);
  Result := (QWord(1) shl (Highest + 1)) - 1;
end;

function McsRateMask(McsMap: Word; HighestMcs, Gap: Byte): QWord;
var
  Index, Shift: Integer;
begin
  Result := 0;
  Shift := 12;
  for Index := 0 to 3 do
  begin
    case McsMap and 3 of
      2: Result := Result or (BitsUpTo(HighestMcs) shl Shift);
      1: Result := Result or (BitsUpTo(HighestMcs - Gap) shl Shift);
      0: Result := Result or (BitsUpTo(HighestMcs - Gap * 2) shl Shift);
    end;
    McsMap := McsMap shr 2;
    Inc(Shift, 12);
  end;
end;

function FindElement(Elements: PByte; Length: Integer; Identifier, Extension: Byte; out Body: PByte;
  out BodyLength: Integer): Boolean;
var
  Position: Integer;
begin
  Position := 0;
  while Position + 2 <= Length do
  begin
    BodyLength := Elements[Position + 1];
    if Position + 2 + BodyLength > Length then
      Break;
    if (Elements[Position] = Identifier) and
      ((Identifier <> 255) or ((BodyLength > 0) and (Elements[Position + 2] = Extension))) then
    begin
      Body := Elements + Position + 2;
      if Identifier = 255 then
      begin
        Inc(Body);
        Dec(BodyLength);
      end;
      Exit(True);
    end;
    Inc(Position, 2 + BodyLength);
  end;
  Body := nil;
  BodyLength := 0;
  Result := False;
end;

{ rtw89_phy_ra_mask_rssi. }
function RssiFloor(RawRssi: Byte): QWord;
const
  Levels: array[0..6] of Byte = (30, 44, 48, 52, 56, 60, 100);
var
  Level, Index: Integer;
  Rssi: Byte;
begin
  Rssi := RawRssi shr 1;
  Level := 0;
  for Index := 0 to 6 do
    if Rssi < Levels[Index] + 3 then
    begin
      Level := Index;
      Break;
    end;
  case Level of
    0: Result := QWord($FFFFFFFFFFFFFFFF);
    1: Result := QWord($FFFFFFFFFFFFFFF0);
    2: Result := QWord($FFFFFFFFFFFFEFE0);
    3: Result := QWord($FFFFFFFFFFFFCFC0);
    4: Result := QWord($FFFFFFFFFFFF8F80);
  else
    Result := QWord($FFFFFFFFFFFF0F00);
  end;
end;

procedure SelectRates(Elements: PByte; ElementsLength: Integer; Band2Ghz: Boolean; LegacyRates: LongWord;
  Width, MacId, RawRssi: Byte; UseHt, UseVht, UseHe: Boolean; out Info: TRateAdaptation);
var
  Body: PByte;
  BodyLength, Index, Streams: Integer;
  Mask, Backup, HighMask: QWord;
  HtCapability: Word;
  VhtCapability: LongWord;
  HighMasks: array[0..1] of QWord;
  Mode: Byte;
begin
  FillChar(Info, SizeOf(Info), 0);
  Mask := 0;
  Mode := 0;
  Streams := 1;
  HighMasks := HtRateMasks;
  HtCapability := 0;
  VhtCapability := 0;
  if FindElement(Elements, ElementsLength, 45, 0, Body, BodyLength) and (BodyLength >= 26) then
    HtCapability := Body[0] or (Word(Body[1]) shl 8)
  else
    UseHt := False;
  if FindElement(Elements, ElementsLength, 191, 0, Body, BodyLength) and (BodyLength >= 12) then
    VhtCapability := GetLong(Body, 0)
  else
    UseVht := False;
  if UseHe and FindElement(Elements, ElementsLength, 255, 35, Body, BodyLength) and (BodyLength >= 21) then
  begin
    { HE MAC (6), PHY (11) capabilities, then the RX MCS map of <= 80 MHz. }
    Mode := Mode or RateModeHe;
    Mask := Mask or McsRateMask(Body[17] or (Word(Body[18]) shl 8), 11, 2);
    HighMasks := HeRateMasks;
    Info.Stbc := (Body[6 + 2] and $80) <> 0;
    Info.Ldpc := (Body[6 + 1] and $20) <> 0;
    Info.Dcm := (Body[6 + 3] and $10) <> 0;
  end
  else if UseVht then
  begin
    FindElement(Elements, ElementsLength, 191, 0, Body, BodyLength);
    Mode := Mode or RateModeVht;
    if Width = 0 then
      Mask := Mask or McsRateMask(Body[4] or (Word(Body[5]) shl 8), 8, 1)
    else
      Mask := Mask or McsRateMask(Body[4] or (Word(Body[5]) shl 8), 9, 1);
    HighMasks := VhtRateMasks;
    Info.Stbc := (VhtCapability and $700) <> 0;
    Info.Ldpc := (VhtCapability and $10) <> 0;
  end
  else if UseHt then
  begin
    FindElement(Elements, ElementsLength, 45, 0, Body, BodyLength);
    Mode := Mode or RateModeHt;
    Mask := Mask or (QWord(Body[3 + 3]) shl 48) or (QWord(Body[3 + 2]) shl 36) or (QWord(Body[3 + 1]) shl 24) or
      (QWord(Body[3]) shl 12);
    Info.Stbc := (HtCapability and $300) <> 0;
    Info.Ldpc := (HtCapability and $1) <> 0;
  end;
  { The streams the access point receives (from the masks). }
  if (Mask and QWord($FFF000000)) <> 0 then
    Streams := 2;
  if Band2Ghz then
  begin
    Mask := Mask or (LegacyRates and $FFF);
    if (LegacyRates and $F) <> 0 then
      Mode := Mode or RateModeCck;
    if (LegacyRates and $FF0) <> 0 then
      Mode := Mode or RateModeOfdm;
  end
  else
  begin
    Mask := Mask or (QWord(LegacyRates and $FF) shl 4);
    Mode := Mode or RateModeOfdm;
  end;
  Backup := Mask;
  if Mode >= RateModeHt then
  begin
    HighMask := 0;
    for Index := 0 to TransmitStreams - 1 do
      HighMask := HighMask or HighMasks[Index];
    if (Mode and RateModeOfdm) <> 0 then
      HighMask := HighMask or MaskSubOfdmRates;
    if (Mode and RateModeCck) <> 0 then
      HighMask := HighMask or MaskSubCckRates;
    Mask := Mask and HighMask;
  end
  else if (Mode and RateModeOfdm) <> 0 then
    Mask := Mask and (MaskOfdmRates or MaskSubCckRates);
  if (Mode <> RateModeCck) and (RawRssi <> 0) then
    Mask := Mask and RssiFloor(RawRssi);
  { rtw89_phy_ra_mask_recover. }
  if (Mask and not QWord(MaskCckRates or MaskOfdmRates)) = 0 then
    Mask := Mask or (Backup and not QWord(MaskCckRates or MaskOfdmRates));
  if Mask = 0 then
    Mask := Backup and (MaskCckRates or MaskOfdmRates);
  Info.Mode := Mode;
  Info.BandwidthCapability := Width;
  Info.MacId := MacId;
  Info.Mask := Mask;
  if Streams > TransmitStreams then
    Streams := TransmitStreams;
  Info.Streams := Streams - 1;
  case Width of
    1: Info.ShortGuardInterval := UseHt and ((HtCapability and $40) <> 0);
    2: Info.ShortGuardInterval := UseVht and ((VhtCapability and $20) <> 0);
    3: Info.ShortGuardInterval := UseVht and ((VhtCapability and $40) <> 0);
  else
    Info.ShortGuardInterval := UseHt and ((HtCapability and $20) <> 0);
  end;
end;

end.
