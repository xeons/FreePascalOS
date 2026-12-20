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
  Reading the information elements of beacons, probe responses and
  association responses (802.11-2020 9.4.2): what a network is called,
  its channel and width, its rates, its security (the RSN element:
  ciphers, key management, capabilities; the RSN extension: SAE hash to
  element), what it can do (HT, VHT, HE), its country, an OWE transition
  partner and the 6 GHz neighbours of a reduced neighbour report.

  Pure: works on the bytes given, never reads past them, and the host
  tests use it as it is. A malformed element ends the walk; what was
  read before it stays.
}
unit Wireless.Elements;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions;

const
  MaximumRates = 16;
  MaximumNeighbors = 8;
  { IEEE80211_RNR_TBTT_PARAMS_PSD_RESERVED: no PSD given. }
  NeighborPsdNone = -128;
  { IEEE80211_RNR_TBTT_PARAMS_PROBE_ACTIVE: unsolicited probe responses. }
  NeighborParameterUnsolicitedProbe = $20;

type
  { One 6 GHz (or other) access point a reduced neighbour report names. }
  TNeighborAccessPoint = record
    OperatingClass: Byte;
    Channel: Byte;
    HasBssid: Boolean;
    Bssid: TWirelessAddress;
    HasShortSsid: Boolean;
    ShortSsid: LongWord;
    { The neighbour is in the same ESS (co-located, same SSID). }
    SameSsid: Boolean;
    { The TBTT information's BSS parameters (with HasParameters) and 20
      MHz PSD (-128 when not given). }
    HasParameters: Boolean;
    Parameters: Byte;
    Psd: ShortInt;
  end;

  TElementSummary = record
    HasSsid: Boolean;
    SsidLength: Integer;
    Ssid: array[0..31] of Char;
    { Rates in units of 500 kbit/s, with bit 7 for a basic rate. }
    RateCount: Integer;
    Rates: array[0..MaximumRates - 1] of Byte;
    { From the DS parameter set or the HT operation (0: none). }
    Channel: Integer;
    HasRsn: Boolean;
    RsnVersion: Word;
    GroupCipher: LongWord;
    { Masks: bit n for suite 00-0F-AC:n. }
    PairwiseCiphers: LongWord;
    KeyManagement: LongWord;
    RsnCapabilities: Word;
    PmkidCount: Integer;
    ManagementGroupCipher: LongWord;
    { Where the RSN element is (from its identifier) and how long, to
      compare it with the one in message 3 of the 4-way handshake. }
    RsnOffset: Integer;
    RsnLength: Integer;
    HasRsnExtension: Boolean;
    RsnExtensionCapabilities: Byte;
    HasWpa: Boolean;
    { A WMM (QoS) parameter or information element. }
    HasWmm: Boolean;
    HasHtCapabilities: Boolean;
    HtCapabilities: Word;
    { 0, 1 (above) or 3 (below) from the HT operation. }
    HtSecondaryOffset: Byte;
    HtChannelWidthAny: Boolean;
    HasVhtCapabilities: Boolean;
    VhtCapabilities: LongWord;
    { 0: 20/40, 1: 80, 2: 160, 3: 80+80 (VHT operation). }
    VhtChannelWidth: Byte;
    VhtCenterSegment0: Byte;
    VhtCenterSegment1: Byte;
    HasHeCapabilities: Boolean;
    HasHeOperation: Boolean;
    { From the HE operation's 6 GHz information. }
    He6GhzPrimaryChannel: Byte;
    He6GhzChannelWidth: Byte;
    HasCountry: Boolean;
    Country: array[0..1] of Char;
    HasOweTransition: Boolean;
    OweTransitionBssid: TWirelessAddress;
    OweTransitionSsidLength: Integer;
    OweTransitionSsid: array[0..31] of Char;
    HasOweDhParameter: Boolean;
    OweGroup: Word;
    OweDhOffset: Integer;
    OweDhLength: Integer;
    HasDtim: Boolean;
    DtimPeriod: Byte;
    HasBssLoad: Boolean;
    StationCount: Word;
    ChannelUtilization: Byte;
    HasMobilityDomain: Boolean;
    NeighborCount: Integer;
    Neighbors: array[0..MaximumNeighbors - 1] of TNeighborAccessPoint;
  end;

{ Walks Length bytes of elements at Elements into Summary; False if an
  element ran past the end (Summary holds what came before it). }
function ParseElements(Elements: PByte; Length: Integer; out Summary: TElementSummary): Boolean;

{ The first element Identifier (and, for 255, extension Extension) in
  the bytes; nil if there is none. Its length is Result[1]. }
function FindElement(Elements: PByte; Length: Integer; Identifier: Byte; Extension: Byte = 0): PByte;

{ The RSN element's suites as read from Element (pointing at its
  identifier). False if it is malformed. }
function ParseRsnElement(Element: PByte; out Summary: TElementSummary): Boolean;

{ The highest rate of the summary in units of 100 kbit/s, rough from the
  standards it shows when it has HT/VHT/HE (one to two streams). }
function EstimateMaximumRate(const Summary: TElementSummary; Band: LongWord): LongWord;

{ The 32-bit short SSID of 6 GHz discovery (CRC-32 of the SSID). }
function ShortSsidOf(Ssid: PChar; Length: Integer): LongWord;

implementation

uses
  Runtime.Memory;

const
  RsnOui0 = $00;
  RsnOui1 = $0F;
  RsnOui2 = $AC;
  WfaOui0 = $50;
  WfaOui1 = $6F;
  WfaOui2 = $9A;
  MicrosoftOuiType = 1;
  OweTransitionOuiType = $1C;
  CipherSuiteCcmp128 = 4;

function SuiteBit(Suite: PByte): LongWord;
begin
  if (Suite[0] = RsnOui0) and (Suite[1] = RsnOui1) and (Suite[2] = RsnOui2) and (Suite[3] < 32) then
    Result := LongWord(1) shl Suite[3]
  else
    Result := 0;
end;

function SuiteNumber(Suite: PByte): LongWord;
begin
  if (Suite[0] = RsnOui0) and (Suite[1] = RsnOui1) and (Suite[2] = RsnOui2) then
    Result := Suite[3]
  else
    Result := $FF;
end;

function ReadWord(Bytes: PByte): Word;
begin
  Result := Bytes[0] or (Word(Bytes[1]) shl 8);
end;

function ParseRsnElement(Element: PByte; out Summary: TElementSummary): Boolean;
var
  Body: PByte;
  Remaining: Integer;
  Count: Integer;
  Index: Integer;
begin
  Result := False;
  Body := Element + 2;
  Remaining := Element[1];
  Summary.HasRsn := True;
  { Defaults when fields are left off (9.4.2.24.1): CCMP-128 both ways,
    802.1X key management. }
  Summary.GroupCipher := CipherSuiteCcmp128;
  Summary.PairwiseCiphers := LongWord(1) shl CipherSuiteCcmp128;
  Summary.KeyManagement := LongWord(1) shl 1;
  Summary.ManagementGroupCipher := 0;
  if Remaining < 2 then
    Exit;
  Summary.RsnVersion := ReadWord(Body);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining = 0 then
    Exit(True);
  if Remaining < 4 then
    Exit;
  Summary.GroupCipher := SuiteNumber(Body);
  Inc(Body, 4);
  Dec(Remaining, 4);
  if Remaining = 0 then
    Exit(True);
  if Remaining < 2 then
    Exit;
  Count := ReadWord(Body);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining < Count * 4 then
    Exit;
  Summary.PairwiseCiphers := 0;
  for Index := 0 to Count - 1 do
    Summary.PairwiseCiphers := Summary.PairwiseCiphers or SuiteBit(Body + Index * 4);
  Inc(Body, Count * 4);
  Dec(Remaining, Count * 4);
  if Remaining = 0 then
    Exit(True);
  if Remaining < 2 then
    Exit;
  Count := ReadWord(Body);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining < Count * 4 then
    Exit;
  Summary.KeyManagement := 0;
  for Index := 0 to Count - 1 do
    Summary.KeyManagement := Summary.KeyManagement or SuiteBit(Body + Index * 4);
  Inc(Body, Count * 4);
  Dec(Remaining, Count * 4);
  if Remaining = 0 then
    Exit(True);
  if Remaining < 2 then
    Exit;
  Summary.RsnCapabilities := ReadWord(Body);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining = 0 then
    Exit(True);
  if Remaining < 2 then
    Exit;
  Count := ReadWord(Body);
  Inc(Body, 2);
  Dec(Remaining, 2);
  if Remaining < Count * 16 then
    Exit;
  Summary.PmkidCount := Count;
  Inc(Body, Count * 16);
  Dec(Remaining, Count * 16);
  if Remaining >= 4 then
    Summary.ManagementGroupCipher := SuiteNumber(Body)
  else if (Summary.RsnCapabilities and RsnCapabilityManagementCapable) <> 0 then
    Summary.ManagementGroupCipher := 6;
  Result := True;
end;

procedure ParseVendor(Body: PByte; Length: Integer; var Summary: TElementSummary);
var
  Remaining: Integer;
  Position: Integer;
begin
  if Length < 4 then
    Exit;
  if (Body[0] = $00) and (Body[1] = $50) and (Body[2] = $F2) and (Body[3] = MicrosoftOuiType) then
    Summary.HasWpa := True
  else if (Body[0] = $00) and (Body[1] = $50) and (Body[2] = $F2) and (Body[3] = 2) then
    Summary.HasWmm := True
  else if (Body[0] = WfaOui0) and (Body[1] = WfaOui1) and (Body[2] = WfaOui2) and
    (Body[3] = OweTransitionOuiType) and (Length >= 11) then
  begin
    { BSSID, SSID length, SSID, then optional band and channel. }
    Remaining := Body[10];
    if 11 + Remaining > Length then
      Exit;
    if Remaining > 32 then
      Exit;
    Summary.HasOweTransition := True;
    CopyMemory(@Summary.OweTransitionBssid[0], Body + 4, 6);
    Summary.OweTransitionSsidLength := Remaining;
    for Position := 0 to Remaining - 1 do
      Summary.OweTransitionSsid[Position] := Char(Body[11 + Position]);
  end;
end;

{ A reduced neighbour report (9.4.2.170): neighbour AP information
  fields, each a header, an operating class, a channel and a list of
  TBTT information fields whose length says what they hold. }
procedure ParseNeighborReport(Body: PByte; Length: Integer; var Summary: TElementSummary);
var
  Position: Integer;
  InfoCount: Integer;
  InfoLength: Integer;
  OperatingClass: Byte;
  Channel: Byte;
  Field: PByte;
  Index: Integer;
  Neighbor: ^TNeighborAccessPoint;
begin
  Position := 0;
  while Position + 4 <= Length do
  begin
    InfoCount := ((Body[Position] shr 4) and $0F) + 1;
    InfoLength := Body[Position + 1];
    OperatingClass := Body[Position + 2];
    Channel := Body[Position + 3];
    Inc(Position, 4);
    if Position + InfoCount * InfoLength > Length then
      Exit;
    for Index := 0 to InfoCount - 1 do
    begin
      Field := Body + Position + Index * InfoLength;
      if Summary.NeighborCount >= MaximumNeighbors then
        Exit;
      Neighbor := @Summary.Neighbors[Summary.NeighborCount];
      FillMemory(Neighbor, SizeOf(Neighbor^), 0);
      Neighbor^.OperatingClass := OperatingClass;
      Neighbor^.Channel := Channel;
      Neighbor^.Psd := NeighborPsdNone;
      { Lengths: 1 (offset), 5 (offset, short SSID), 7 (offset, BSSID),
        8 (+ BSS parameters), 11 (offset, BSSID, short SSID), 12, 13
        (+ BSS parameters, + 20 MHz PSD). }
      case InfoLength of
        5, 6:
          begin
            Neighbor^.HasShortSsid := True;
            Neighbor^.ShortSsid := PLongWord(Field + 1)^;
          end;
        7, 8, 9:
          begin
            Neighbor^.HasBssid := True;
            CopyMemory(@Neighbor^.Bssid[0], Field + 1, 6);
            if InfoLength >= 8 then
            begin
              Neighbor^.HasParameters := True;
              Neighbor^.Parameters := Field[7];
              Neighbor^.SameSsid := (Field[7] and $02) <> 0;
            end;
            if InfoLength = 9 then
              Neighbor^.Psd := ShortInt(Field[8]);
          end;
        11, 12, 13:
          begin
            Neighbor^.HasBssid := True;
            CopyMemory(@Neighbor^.Bssid[0], Field + 1, 6);
            Neighbor^.HasShortSsid := True;
            Neighbor^.ShortSsid := PLongWord(Field + 7)^;
            if InfoLength >= 12 then
            begin
              Neighbor^.HasParameters := True;
              Neighbor^.Parameters := Field[11];
              Neighbor^.SameSsid := (Field[11] and $02) <> 0;
            end;
            if InfoLength >= 13 then
              Neighbor^.Psd := ShortInt(Field[12]);
          end;
      else
        Continue;
      end;
      Inc(Summary.NeighborCount);
    end;
    Inc(Position, InfoCount * InfoLength);
  end;
end;

procedure ParseExtension(Body: PByte; Length: Integer; Offset: Integer; var Summary: TElementSummary);
var
  Parameters: LongWord;
  Position: Integer;
begin
  if Length < 1 then
    Exit;
  case Body[0] of
    ExtensionHeCapabilities:
      Summary.HasHeCapabilities := True;
    ExtensionHeOperation:
      begin
        Summary.HasHeOperation := True;
        { HE operation parameters (3 bytes), BSS colour (1), MCS set (2),
          then the optional VHT operation (3), co-hosted BSSID (1) and
          6 GHz operation information (5). }
        if Length >= 7 then
        begin
          Parameters := Body[1] or (LongWord(Body[2]) shl 8) or (LongWord(Body[3]) shl 16);
          Position := 7;
          if (Parameters and $004000) <> 0 then
            Inc(Position, 3);
          if (Parameters and $008000) <> 0 then
            Inc(Position, 1);
          if ((Parameters and $020000) <> 0) and (Position + 5 <= Length) then
          begin
            Summary.He6GhzPrimaryChannel := Body[Position];
            Summary.He6GhzChannelWidth := Body[Position + 1] and $03;
            Summary.Channel := Body[Position];
          end;
        end;
      end;
    ExtensionOweDhParameter:
      if Length >= 3 then
      begin
        Summary.HasOweDhParameter := True;
        Summary.OweGroup := ReadWord(Body + 1);
        Summary.OweDhOffset := Offset;
        Summary.OweDhLength := Length + 2;
      end;
  end;
end;

function ParseElements(Elements: PByte; Length: Integer; out Summary: TElementSummary): Boolean;
var
  Position: Integer;
  Identifier: Byte;
  ElementLength: Integer;
  Body: PByte;
  Index: Integer;
begin
  FillMemory(@Summary, SizeOf(Summary), 0);
  Summary.RsnOffset := -1;
  Summary.OweDhOffset := -1;
  Position := 0;
  Result := True;
  while Position + 2 <= Length do
  begin
    Identifier := Elements[Position];
    ElementLength := Elements[Position + 1];
    if Position + 2 + ElementLength > Length then
      Exit(False);
    Body := Elements + Position + 2;
    case Identifier of
      ElementSsid:
        if not Summary.HasSsid and (ElementLength <= 32) then
        begin
          Summary.HasSsid := True;
          Summary.SsidLength := ElementLength;
          for Index := 0 to ElementLength - 1 do
            Summary.Ssid[Index] := Char(Body[Index]);
        end;
      ElementSupportedRates, ElementExtendedRates:
        for Index := 0 to ElementLength - 1 do
          if Summary.RateCount < MaximumRates then
          begin
            Summary.Rates[Summary.RateCount] := Body[Index];
            Inc(Summary.RateCount);
          end;
      ElementDsParameters:
        if ElementLength >= 1 then
          Summary.Channel := Body[0];
      ElementTim:
        if ElementLength >= 2 then
        begin
          Summary.HasDtim := True;
          Summary.DtimPeriod := Body[1];
        end;
      ElementCountry:
        if ElementLength >= 2 then
        begin
          Summary.HasCountry := True;
          Summary.Country[0] := Char(Body[0]);
          Summary.Country[1] := Char(Body[1]);
        end;
      ElementBssLoad:
        if ElementLength >= 5 then
        begin
          Summary.HasBssLoad := True;
          Summary.StationCount := ReadWord(Body);
          Summary.ChannelUtilization := Body[2];
        end;
      ElementHtCapabilities:
        if ElementLength >= 2 then
        begin
          Summary.HasHtCapabilities := True;
          Summary.HtCapabilities := ReadWord(Body);
        end;
      ElementHtOperation:
        if ElementLength >= 2 then
        begin
          if Summary.Channel = 0 then
            Summary.Channel := Body[0];
          Summary.HtSecondaryOffset := Body[1] and $03;
          Summary.HtChannelWidthAny := (Body[1] and $04) <> 0;
        end;
      ElementRsn:
        if not Summary.HasRsn then
        begin
          Summary.RsnOffset := Position;
          Summary.RsnLength := ElementLength + 2;
          if not ParseRsnElement(Elements + Position, Summary) then
            Summary.HasRsn := False;
        end;
      ElementRsnExtension:
        if ElementLength >= 1 then
        begin
          Summary.HasRsnExtension := True;
          Summary.RsnExtensionCapabilities := Body[0];
        end;
      ElementMobilityDomain:
        Summary.HasMobilityDomain := True;
      ElementVhtCapabilities:
        if ElementLength >= 4 then
        begin
          Summary.HasVhtCapabilities := True;
          Summary.VhtCapabilities := PLongWord(Body)^;
        end;
      ElementVhtOperation:
        if ElementLength >= 3 then
        begin
          Summary.VhtChannelWidth := Body[0];
          Summary.VhtCenterSegment0 := Body[1];
          Summary.VhtCenterSegment1 := Body[2];
        end;
      ElementReducedNeighborReport:
        ParseNeighborReport(Body, ElementLength, Summary);
      ElementVendor:
        ParseVendor(Body, ElementLength, Summary);
      ElementExtension:
        ParseExtension(Body, ElementLength, Position, Summary);
    end;
    Inc(Position, 2 + ElementLength);
  end;
end;

function FindElement(Elements: PByte; Length: Integer; Identifier: Byte; Extension: Byte): PByte;
var
  Position: Integer;
  ElementLength: Integer;
begin
  Position := 0;
  while Position + 2 <= Length do
  begin
    ElementLength := Elements[Position + 1];
    if Position + 2 + ElementLength > Length then
      Exit(nil);
    if Elements[Position] = Identifier then
      if (Identifier <> ElementExtension) or ((ElementLength >= 1) and (Elements[Position + 2] = Extension)) then
        Exit(Elements + Position);
    Inc(Position, 2 + ElementLength);
  end;
  Result := nil;
end;

function EstimateMaximumRate(const Summary: TElementSummary; Band: LongWord): LongWord;
var
  Index: Integer;
  Rate: LongWord;
begin
  Result := 0;
  for Index := 0 to Summary.RateCount - 1 do
  begin
    Rate := LongWord(Summary.Rates[Index] and $7F) * 5;
    if Rate > Result then
      Result := Rate;
  end;
  { Two spatial streams, the widest channel the operation elements show:
    HT 300 Mbit/s at 40 MHz (144 at 20), VHT 867 at 80 (1733 at 160),
    HE 1201 at 80 (2402 at 160; 574 at 20 on 2.4 GHz). }
  if Summary.HasHeCapabilities then
  begin
    if Band = Band24Gigahertz then
      Result := 5740
    else if (Summary.VhtChannelWidth >= 2) or (Summary.He6GhzChannelWidth = 3) then
      Result := 24020
    else
      Result := 12010;
  end
  else if Summary.HasVhtCapabilities and (Band <> Band24Gigahertz) then
  begin
    if Summary.VhtChannelWidth >= 2 then
      Result := 17330
    else
      Result := 8670;
  end
  else if Summary.HasHtCapabilities then
  begin
    if Summary.HtSecondaryOffset <> 0 then
      Result := 3000
    else
      Result := 1444;
  end;
end;

function ShortSsidOf(Ssid: PChar; Length: Integer): LongWord;
var
  Index: Integer;
  Bit: Integer;
  Crc: LongWord;
begin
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

end.
