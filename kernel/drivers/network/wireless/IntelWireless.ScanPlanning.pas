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
  Planning a scan the way cfg80211 and iwlwifi do (mvm/scan.c): a scan
  that covers 6 GHz is split in two. The first part takes 2.4 and 5 GHz
  (6 GHz, if any is left in it, only listened to); the second part
  (iwl_mvm_umac_scan_fill_6g_chan_list, iwl_mvm_umac_scan_cfg_channels_v7_6g)
  probes 6 GHz: the short SSIDs of the networks asked for (CRC-32 of
  the name) and those reduced neighbour reports gave, the BSSIDs they
  gave, and per channel a bitmap of which of those to probe for there -
  within the firmware's limits per channel (fewer on a preferred
  scanning channel, fewer with unsolicited probe responses), else the
  channel is only listened to. Non-preferred channels no report names
  are left out when SSIDs were asked for.

  Pure: the host test checks it.
}
unit IntelWireless.ScanPlanning;

{$mode objfpc}

interface

uses
  Wireless.Adapters,
  IntelWireless.Commands;

const
  { IWL_SCAN_CHANNEL_FLAG_*. }
  ScanChannelFlagEbs = $01;
  ScanChannelFlagEbsAccurate = $02;
  ScanChannelFlagCacheAdd = $04;
  ScanChannelFlagEnableChannelOrder = $20;
  ScanChannelFlagPscNoFilter = $40;
  UhbFlagUnsolicitedProbeResponse = $01000000;
  UhbFlagPscNoListen = $02000000;
  UhbFlagForcePassive = $04000000;
  PsdReserved = -128;

{ The short SSID of a name (IEEE 802.11-2020 9.4.2.170.3: CRC-32). }
function ShortSsidOf(Ssid: PChar; Length: Integer): LongWord;

{ The 6 GHz part: Channels (numbers) of the request, the SSIDs asked for
  (Scan's SsidCount/SsidLengths/Ssids, the broadcast one empty) and the
  neighbours. HiddenSupported: the firmware takes the SSIDs themselves
  as well (IWL_UCODE_TLV_CAPA_HIDDEN_6GHZ_SCAN). Fragmented: the scan
  type is FRAGMENTED. Fills Scan's channels, short SSIDs, BSSIDs and
  flags (keeping the request's SSID count for the general flags);
  False when no channel is left. }
function PlanSixGhzScan(var Scan: TScanParameters; const Channels: array of Byte; ChannelCount: Integer;
  const Request: TWirelessScanRequest; HiddenSupported, Fragmented: Boolean): Boolean;

implementation

uses
  Wireless.Definitions,
  IntelWireless.Bytes;

function ShortSsidOf(Ssid: PChar; Length: Integer): LongWord;
var
  Crc: LongWord;
  Index, Bit: Integer;
begin
  { ~crc32_le(~0, ssid, len): the reflected CRC-32, polynomial
    0xEDB88320. }
  Crc := $FFFFFFFF;
  for Index := 0 to Length - 1 do
  begin
    Crc := Crc xor Byte(Ssid[Index]);
    for Bit := 0 to 7 do
      if (Crc and 1) <> 0 then
        Crc := (Crc shr 1) xor $EDB88320
      else
        Crc := Crc shr 1;
  end;
  Result := not Crc;
end;

function IsPsc(Channel: Byte): Boolean;
begin
  Result := IsPreferredScanningChannel6Gigahertz(Channel);
end;

function PlanSixGhzScan(var Scan: TScanParameters; const Channels: array of Byte; ChannelCount: Integer;
  const Request: TWirelessScanRequest; HiddenSupported, Fragmented: Boolean): Boolean;
var
  ShortSsids: array[0..7] of LongWord;
  DirectLengths: array[0..7] of Byte;
  DirectSsids: array[0..7, 0..31] of Char;
  ShortCount, BssidCount, NamedCount: Integer;
  Index, Neighbor, Known, Total: Integer;
  Channel: Byte;
  ShortBitmap, BssidBitmap, Flags: LongWord;
  ShortUsed, BssidUsed, MaximumShort, MaximumBssids: Integer;
  ForcePassive, AllowPassive, Found, Psc, HasNeighbors, Unsolicited: Boolean;
  Psd: ShortInt;
begin
  ShortCount := 0;
  BssidCount := 0;
  NamedCount := 0;
  FillChar(DirectLengths, SizeOf(DirectLengths), 0);
  Scan.RequestSsidCount := Scan.SsidCount;
  Scan.RequestNamed := False;
  { iwl_mvm_umac_scan_fill_6g_chan_list: the SSIDs asked for in
    cfg80211's order (Scan's are backwards, as iwl_scan_build_ssids puts
    them), then the neighbours' short SSIDs and BSSIDs. }
  for Index := Scan.SsidCount - 1 downto 0 do
  begin
    if (Scan.SsidLengths[Index] = 0) or (ShortCount >= Length(ShortSsids)) then
      Continue;
    ShortSsids[ShortCount] := ShortSsidOf(@Scan.Ssids[Index, 0], Scan.SsidLengths[Index]);
    if HiddenSupported then
    begin
      DirectLengths[ShortCount] := Scan.SsidLengths[Index];
      Move(Scan.Ssids[Index, 0], DirectSsids[ShortCount, 0], Scan.SsidLengths[Index]);
    end;
    Inc(ShortCount);
    Inc(NamedCount);
  end;
  for Neighbor := 0 to Request.NeighborCount - 1 do
  begin
    if Request.Neighbors[Neighbor].HasShortSsid then
    begin
      Found := False;
      for Known := 0 to ShortCount - 1 do
        if ShortSsids[Known] = Request.Neighbors[Neighbor].ShortSsid then
          Found := True;
      if not Found and (ShortCount < Length(ShortSsids)) then
      begin
        ShortSsids[ShortCount] := Request.Neighbors[Neighbor].ShortSsid;
        Inc(ShortCount);
      end;
    end;
    if Request.Neighbors[Neighbor].HasBssid and not AddressIsZero(Request.Neighbors[Neighbor].Bssid) and
      not AddressIsGroup(Request.Neighbors[Neighbor].Bssid) then
    begin
      Found := False;
      for Known := 0 to BssidCount - 1 do
        if AddressesEqual(PWirelessAddress(@Scan.Bssids[Known, 0])^, Request.Neighbors[Neighbor].Bssid) then
          Found := True;
      if not Found and (BssidCount < 16) then
      begin
        Move(Request.Neighbors[Neighbor].Bssid[0], Scan.Bssids[BssidCount, 0], 6);
        Inc(BssidCount);
      end;
    end;
  end;
  { In the 6 GHz request the direct SSIDs line up with the short SSIDs. }
  Scan.ShortSsidCount := ShortCount;
  for Index := 0 to ShortCount - 1 do
    Scan.ShortSsids[Index] := ShortSsids[Index];
  Scan.BssidCount := BssidCount;
  Scan.RequestNamed := NamedCount > 0;
  Scan.SsidCount := ShortCount;
  for Index := 0 to ShortCount - 1 do
  begin
    Scan.SsidLengths[Index] := DirectLengths[Index];
    if DirectLengths[Index] > 0 then
      Move(DirectSsids[Index, 0], Scan.Ssids[Index, 0], DirectLengths[Index]);
  end;
  HasNeighbors := Request.NeighborCount > 0;
  Total := 0;
  for Index := 0 to ChannelCount - 1 do
  begin
    if Total >= Length(Scan.Channels) then
      Break;
    Channel := Channels[Index];
    Psc := IsPsc(Channel);
    { No listening on a non-preferred channel without neighbours unless
      the scan has no SSID at all (never here: the broadcast one is
      always asked for). }
    if not Psc and not HasNeighbors and (Scan.RequestSsidCount > 0) then
      Continue;
    { The neighbours' unsolicited probe responses and the highest 20 MHz
      PSD they give for the channel ("PSC no listen" needs a request
      with one named SSID and no broadcast one, which is never made). }
    Unsolicited := False;
    Psd := PsdReserved;
    for Neighbor := 0 to Request.NeighborCount - 1 do
    begin
      if (FrequencyToChannel(Request.Neighbors[Neighbor].Frequency) <> Channel) or
        (FrequencyBand(Request.Neighbors[Neighbor].Frequency) <> Band6Gigahertz) then
        Continue;
      if Request.Neighbors[Neighbor].UnsolicitedProbe then
        Unsolicited := True;
      if (Request.Neighbors[Neighbor].Psd <> PsdReserved) and
        ((Psd = PsdReserved) or (Psd < Request.Neighbors[Neighbor].Psd)) then
        Psd := Request.Neighbors[Neighbor].Psd;
    end;
    { The limits of iwl_mvm_umac_scan_cfg_channels_v7_6g. }
    if not Fragmented then
    begin
      if not Psc and not Unsolicited then
      begin
        MaximumShort := 3;
        MaximumBssids := 9;
      end
      else
      begin
        MaximumShort := 2;
        MaximumBssids := 6;
      end;
    end
    else if Psc or Unsolicited then
    begin
      MaximumShort := 1;
      MaximumBssids := 3;
    end
    else
    begin
      MaximumShort := 2;
      MaximumBssids := 6;
    end;
    ShortBitmap := 0;
    BssidBitmap := 0;
    ShortUsed := 0;
    BssidUsed := 0;
    ForcePassive := False;
    AllowPassive := True;
    for Neighbor := 0 to Request.NeighborCount - 1 do
    begin
      if FrequencyToChannel(Request.Neighbors[Neighbor].Frequency) <> Channel then
        Continue;
      if FrequencyBand(Request.Neighbors[Neighbor].Frequency) <> Band6Gigahertz then
        Continue;
      Found := False;
      if Request.Neighbors[Neighbor].HasShortSsid and not Request.Neighbors[Neighbor].UnsolicitedProbe then
        for Known := 0 to ShortCount - 1 do
        begin
          if ShortUsed >= MaximumShort then
            Break;
          if ShortSsids[Known] <> Request.Neighbors[Neighbor].ShortSsid then
            Continue;
          if (ShortBitmap and (LongWord(1) shl Known)) <> 0 then
          begin
            Found := True;
            Break;
          end;
          { A short SSID only after enough BSSIDs, unless it is a
            hidden network's name. }
          if (3 * ShortUsed > BssidUsed) and (Scan.SsidLengths[Known] = 0) then
            Break;
          if Scan.SsidLengths[Known] > 0 then
            AllowPassive := False;
          ShortBitmap := ShortBitmap or (LongWord(1) shl Known);
          Inc(ShortUsed);
          Found := True;
          Break;
        end;
      if Found or not Request.Neighbors[Neighbor].HasBssid then
        Continue;
      for Known := 0 to BssidCount - 1 do
        if AddressesEqual(PWirelessAddress(@Scan.Bssids[Known, 0])^, Request.Neighbors[Neighbor].Bssid) then
        begin
          if (BssidBitmap and (LongWord(1) shl Known)) = 0 then
            if BssidUsed < MaximumBssids then
            begin
              BssidBitmap := BssidBitmap or (LongWord(1) shl Known);
              Inc(BssidUsed);
            end
            else
              ForcePassive := True;
          Break;
        end;
    end;
    if (AllowPassive and ForcePassive) or (((BssidBitmap or ShortBitmap) = 0) and not Psc) then
      Flags := UhbFlagForcePassive
    else
      Flags := BssidBitmap or (ShortBitmap shl 16);
    if Unsolicited then
      Flags := Flags or UhbFlagUnsolicitedProbeResponse;
    Scan.Channels[Total].Channel := Channel;
    Scan.Channels[Total].Band := PhyBand6;
    Scan.Channels[Total].Passive := (Flags and UhbFlagForcePassive) <> 0;
    Scan.Channels[Total].SixGhzFlags := Flags;
    Scan.Channels[Total].Psd := Psd;
    Inc(Total);
  end;
  Scan.ChannelCount := Total;
  Scan.SixGhz := True;
  Scan.ChannelParameterFlags := 0;
  if NamedCount = 0 then
    Scan.ChannelParameterFlags := ScanChannelFlagPscNoFilter;
  Result := Total > 0;
end;

end.
