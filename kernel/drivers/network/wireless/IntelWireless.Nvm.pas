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

  Translated in part from Linux's iwlwifi driver
  (drivers/net/wireless/intel/iwlwifi), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (C) 2005-2014, 2018-2025 Intel Corporation
  Copyright (C) 2013-2015 Intel Mobile Communications GmbH
  Copyright (C) 2016-2017 Intel Deutschland GmbH
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in
     the documentation and/or other materials provided with the
     distribution.
   * Neither the name Intel Corporation nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  OWNER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  What the firmware's NVM says about the adapter (NVM_GET_INFO, response
  version 4: iwl_nvm_get_info_rsp_v4; iwl-nvm-parse.c's
  iwl_get_nvm and iwl_init_channel_map): the bands and standards the SKU
  enables, the antennas, and a profile for each of 110 channels (the
  2.4 GHz channels 1-14, 37 of 5 GHz, 59 of 6 GHz) - valid, active
  (probing allowed), radar, indoor only, the widths allowed. From it the
  driver's TWirelessCapabilities: the channels and rates of each band
  and the HT, VHT and HE capability elements of a 2x2, 160 MHz AX210.
  Options take parts away (6 GHz, HT, VHT, HE). Pure.
}
unit IntelWireless.Nvm;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters;

const
  SkuBand24 = $01;
  SkuBand5 = $02;
  SkuHt = $04;
  SkuVht = $08;
  SkuHe = $10;
  SkuMimoDisabled = $20;

type
  TNvmSummary = record
    Valid: Boolean;
    NvmVersion: Word;
    SkuFlags: LongWord;
    TxChains: LongWord;
    RxChains: LongWord;
    LarEnabled: Boolean;
    ChannelCount: Integer;
    ValidChannels: Integer;
  end;

  TNvmOptions = record
    No6Ghz: Boolean;
    NoHt: Boolean;
    NoVht: Boolean;
    NoHe: Boolean;
    { Not the NVM's: iwl.aggregation=off refuses block-ack sessions. }
    NoAggregation: Boolean;
    { iwl.platform=off: the ACPI power tables are not sent. }
    NoPlatformTables: Boolean;
  end;

{ Parses the response (Length bytes after the command header) into
  Summary and the capabilities' bands and elements. }
function ParseNvmInfo(Data: PByte; Length: Integer; const Options: TNvmOptions; out Summary: TNvmSummary;
  var Capabilities: TWirelessCapabilities): Boolean;
{ The channels of the firmware's answer to MCC_UPDATE (its regulatory
  domain under location-aware regulatory: Count flags in the NVM's
  channel order) in place of the NVM's; the number of valid ones. }
function ParseMccChannels(Data: PByte; Count: Integer; SkuFlags: LongWord; const Options: TNvmOptions;
  var Capabilities: TWirelessCapabilities): Integer;
{ Every channel the AX210 family can have, for the time before the NVM
  is read (the driver narrows a scan to the NVM's own channels once it
  has them). }
procedure FillProvisionalChannels(const Options: TNvmOptions; var Capabilities: TWirelessCapabilities);

implementation

uses
  IntelWireless.Bytes,
  Wireless.Definitions;

const
  ChannelValid = $0001;
  ChannelActive = $0008;
  ChannelRadar = $0010;
  ChannelIndoorOnly = $0020;
  Channel40 = $0200;
  Channel80 = $0400;
  Channel160 = $0800;
  NvmChannels: array[0..109] of Byte = (
    1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14,
    36, 40, 44, 48, 52, 56, 60, 64, 68, 72, 76, 80, 84, 88, 92,
    96, 100, 104, 108, 112, 116, 120, 124, 128, 132, 136, 140, 144,
    149, 153, 157, 161, 165, 169, 173, 177, 181,
    1, 5, 9, 13, 17, 21, 25, 29, 33, 37, 41, 45, 49, 53, 57, 61, 65, 69,
    73, 77, 81, 85, 89, 93, 97, 101, 105, 109, 113, 117, 121, 125, 129,
    133, 137, 141, 145, 149, 153, 157, 161, 165, 169, 173, 177, 181, 185,
    189, 193, 197, 201, 205, 209, 213, 217, 221, 225, 229, 233);
  Rates24: array[0..11] of Byte = (2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108);
  Rates5: array[0..7] of Byte = (12, 18, 24, 36, 48, 72, 96, 108);
  HtElement: array[0..27] of Byte = (45, 26, $EF, $01, $17, $FF, $FF, 0, 0, 0, 0, 0, 0, 0, 0, 0, $01, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0);
  VhtElement: array[0..13] of Byte = (191, 12, $F6, $71, $80, $03, $FA, $FF, 0, 0, $FA, $FF, 0, 0);
  HeElement: array[0..27] of Byte = (255, 26, 35, $01, 0, 0, 0, 0, 0, $0E, $20, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    $FA, $FF, $FA, $FF, $FA, $FF, $FA, $FF);
  He6GhzElement: array[0..4] of Byte = (255, 3, 59, $B8, $06);

function ReadLong(Bytes: PByte): LongWord;
begin
  Result := Bytes[0] or (LongWord(Bytes[1]) shl 8) or (LongWord(Bytes[2]) shl 16) or (LongWord(Bytes[3]) shl 24);
end;

procedure AddChannel(var Band: TWirelessBand; Frequency: LongWord; Flags: LongWord);
var
  Mark: Byte;
begin
  if Band.ChannelCount >= MaximumBandChannels then
    Exit;
  Mark := 0;
  if (Flags and ChannelActive) = 0 then
    Mark := Mark or BandChannelPassive;
  if (Flags and ChannelRadar) <> 0 then
    Mark := Mark or BandChannelDfs or BandChannelPassive;
  if (Flags and ChannelIndoorOnly) <> 0 then
    Mark := Mark or BandChannelIndoorOnly;
  if (Flags and Channel40) = 0 then
    Mark := Mark or BandChannelNo40;
  if (Flags and Channel80) = 0 then
    Mark := Mark or BandChannelNo80;
  if (Flags and Channel160) = 0 then
    Mark := Mark or BandChannelNo160;
  Band.Frequencies[Band.ChannelCount] := Frequency;
  Band.ChannelFlags[Band.ChannelCount] := Mark;
  Inc(Band.ChannelCount);
end;

procedure SetRates(var Band: TWirelessBand; const Rates: array of Byte);
var
  Index: Integer;
begin
  Band.RateCount := Length(Rates);
  for Index := 0 to High(Rates) do
    Band.Rates[Index] := Rates[Index];
end;

{ The bands from a list of channel flags in the NVM's order (NVM_GET_INFO,
  the MCC answer); the number of valid channels. }
function BuildChannels(Data: PByte; Count: Integer; SkuFlags: LongWord; const Options: TNvmOptions;
  var Capabilities: TWirelessCapabilities): Integer;
var
  Index: Integer;
  Flags, Frequency, BandNumber: LongWord;
begin
  Result := 0;
  if Count > Length(NvmChannels) then
    Count := Length(NvmChannels);
  for BandNumber := 0 to 2 do
    Capabilities.Bands[BandNumber].ChannelCount := 0;
  for Index := 0 to Count - 1 do
  begin
    Flags := ReadLong(Data + Index * 4);
    if (Flags and ChannelValid) = 0 then
      Continue;
    if Index < 14 then
    begin
      if (NvmChannels[Index] = 14) or ((SkuFlags and SkuBand24) = 0) then
        Continue;
      Frequency := ChannelToFrequency(NvmChannels[Index], Band24Gigahertz);
      AddChannel(Capabilities.Bands[0], Frequency, Flags);
    end
    else if Index < 51 then
    begin
      if (SkuFlags and SkuBand5) = 0 then
        Continue;
      Frequency := ChannelToFrequency(NvmChannels[Index], Band5Gigahertz);
      AddChannel(Capabilities.Bands[1], Frequency, Flags);
    end
    else
    begin
      if Options.No6Ghz then
        Continue;
      Frequency := ChannelToFrequency(NvmChannels[Index], Band6Gigahertz);
      AddChannel(Capabilities.Bands[2], Frequency, Flags);
    end;
    Inc(Result);
  end;
  SetRates(Capabilities.Bands[0], Rates24);
  SetRates(Capabilities.Bands[1], Rates5);
  SetRates(Capabilities.Bands[2], Rates5);
end;

function ParseMccChannels(Data: PByte; Count: Integer; SkuFlags: LongWord; const Options: TNvmOptions;
  var Capabilities: TWirelessCapabilities): Integer;
begin
  Result := BuildChannels(Data, Count, SkuFlags, Options, Capabilities);
end;

procedure FillProvisionalChannels(const Options: TNvmOptions; var Capabilities: TWirelessCapabilities);
var
  Flags: array[0..High(NvmChannels)] of LongWord;
  Index: Integer;
begin
  for Index := 0 to High(Flags) do
    Flags[Index] := ChannelValid or ChannelActive or Channel40 or Channel80 or Channel160;
  BuildChannels(@Flags[0], Length(Flags), SkuBand24 or SkuBand5, Options, Capabilities);
end;

function ParseNvmInfo(Data: PByte; Length: Integer; const Options: TNvmOptions; out Summary: TNvmSummary;
  var Capabilities: TWirelessCapabilities): Boolean;
var
  Count: Integer;
begin
  FillChar(Summary, SizeOf(Summary), 0);
  Result := False;
  if Length < 28 then
    Exit;
  Summary.NvmVersion := Data[4] or (Word(Data[5]) shl 8);
  Summary.SkuFlags := ReadLong(Data + 8);
  Summary.TxChains := ReadLong(Data + 12);
  Summary.RxChains := ReadLong(Data + 16);
  Summary.LarEnabled := ReadLong(Data + 20) <> 0;
  Count := ReadLong(Data + 24);
  if Count > 110 then
    Count := 110;
  if 28 + Count * 4 > Length then
    Count := (Length - 28) div 4;
  Summary.ChannelCount := Count;
  Summary.ValidChannels := BuildChannels(Data + 28, Count, Summary.SkuFlags, Options, Capabilities);
  Capabilities.Flags := Capabilities.Flags and not (CapabilityHighThroughput or CapabilityVeryHighThroughput or
    CapabilityHighEfficiency);
  Capabilities.HtCapabilitiesLength := 0;
  Capabilities.VhtCapabilitiesLength := 0;
  Capabilities.HeCapabilitiesLength := 0;
  Capabilities.He6GhzCapabilitiesLength := 0;
  if ((Summary.SkuFlags and SkuHt) <> 0) and not Options.NoHt then
  begin
    Capabilities.Flags := Capabilities.Flags or CapabilityHighThroughput;
    Capabilities.HtCapabilitiesLength := SizeOf(HtElement);
    Move(HtElement[0], Capabilities.HtCapabilities[0], SizeOf(HtElement));
    if (Summary.SkuFlags and SkuMimoDisabled) <> 0 then
      Capabilities.HtCapabilities[6] := 0;
  end;
  if ((Summary.SkuFlags and SkuVht) <> 0) and not Options.NoVht and not Options.NoHt then
  begin
    Capabilities.Flags := Capabilities.Flags or CapabilityVeryHighThroughput;
    Capabilities.VhtCapabilitiesLength := SizeOf(VhtElement);
    Move(VhtElement[0], Capabilities.VhtCapabilities[0], SizeOf(VhtElement));
  end;
  if ((Summary.SkuFlags and SkuHe) <> 0) and not Options.NoHe then
  begin
    Capabilities.Flags := Capabilities.Flags or CapabilityHighEfficiency;
    Capabilities.HeCapabilitiesLength := SizeOf(HeElement);
    Move(HeElement[0], Capabilities.HeCapabilities[0], SizeOf(HeElement));
    if Capabilities.Bands[2].ChannelCount > 0 then
    begin
      Capabilities.He6GhzCapabilitiesLength := SizeOf(He6GhzElement);
      Move(He6GhzElement[0], Capabilities.He6GhzCapabilities[0], SizeOf(He6GhzElement));
    end;
  end;
  Summary.Valid := Summary.ValidChannels > 0;
  Result := Summary.Valid;
end;

end.
