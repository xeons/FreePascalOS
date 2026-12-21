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
  The kernel's pure 802.11 units on the host: Wireless.Definitions,
  Wireless.Elements, Wireless.Frames, Wireless.BssTable and
  Wireless.Regulatory.
}
unit WirelessTest.Kernel;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

procedure TestKernelUnits;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Definitions,
  Wireless.Elements,
  Wireless.Frames,
  Wireless.BssTable,
  Wireless.Regulatory;

procedure TestChannels;
begin
  Check(ChannelToFrequency(1, Band24Gigahertz) = 2412, 'channel 1 is 2412 MHz');
  Check(ChannelToFrequency(14, Band24Gigahertz) = 2484, 'channel 14 is 2484 MHz');
  Check(ChannelToFrequency(36, Band5Gigahertz) = 5180, 'channel 36 is 5180 MHz');
  Check(ChannelToFrequency(165, Band5Gigahertz) = 5825, 'channel 165 is 5825 MHz');
  Check(ChannelToFrequency(5, Band6Gigahertz) = 5975, '6 GHz channel 5 is 5975 MHz');
  Check(ChannelToFrequency(2, Band6Gigahertz) = 5935, '6 GHz channel 2 is 5935 MHz');
  Check(FrequencyToChannel(5975) = 5, '5975 MHz is 6 GHz channel 5');
  Check(FrequencyBand(5975) = Band6Gigahertz, '5975 MHz is 6 GHz');
  Check(FrequencyBand(5825) = Band5Gigahertz, '5825 MHz is 5 GHz');
  Check(FrequencyToChannel(2437) = 6, '2437 MHz is channel 6');
  Check(IsPreferredScanningChannel6Gigahertz(37) and not IsPreferredScanningChannel6Gigahertz(33),
    '6 GHz preferred scanning channels');
end;

{ A beacon body: timestamp, interval 100, capability ESS+privacy, then
  SSID "home", rates, DS channel 6, RSN (CCMP, PSK+SAE, MFP capable),
  RSNXE (H2E), HT capabilities and operation (40 MHz above), country DE,
  a reduced neighbour report naming a 6 GHz access point. }
function SampleBeacon(out Length: Integer): TBytes;
const
  Body: array[0..106] of Byte = (
    0, 0, 0, 0, 0, 0, 0, 0, 100, 0, $11, $00,
    0, 4, Ord('h'), Ord('o'), Ord('m'), Ord('e'),
    1, 8, $82, $84, $8B, $96, $0C, $12, $18, $24,
    3, 1, 6,
    48, 24, 1, 0, $00, $0F, $AC, 4, 1, 0, $00, $0F, $AC, 4, 2, 0, $00, $0F, $AC, 2, $00, $0F, $AC, 8,
      $80, $00,
    244, 1, $20,
    45, 2, $EF, $01,
    61, 3, 6, $05, $00,
    7, 6, Ord('D'), Ord('E'), Ord(' '), 1, 13, 20,
    201, 17, $00, 13, 131, 37, 0, $02, $11, $22, $33, $44, $55, $AA, $BB, $CC, $DD, $02, $00,
    221, 9, $00, $50, $F2, $02, $01, $01, $00, $00, $00);
begin
  Length := SizeOf(Body);
  Result := nil;
  SetLength(Result, Length);
  Move(Body[0], Result[0], Length);
end;

procedure TestElements;
var
  Beacon: TBytes;
  Length: Integer;
  Summary: TElementSummary;
begin
  Beacon := SampleBeacon(Length);
  Check(ParseElements(@Beacon[12], Length - 12, Summary), 'a beacon''s elements parse');
  Check(Summary.HasSsid and (Summary.SsidLength = 4) and (Summary.Ssid[0] = 'h'), 'the SSID');
  Check(Summary.RateCount = 8, 'eight rates');
  Check(Summary.Channel = 6, 'channel 6 from the DS parameters');
  Check(Summary.HasRsn and (Summary.GroupCipher = 4) and (Summary.PairwiseCiphers = 1 shl 4),
    'RSN ciphers: CCMP');
  Check(Summary.KeyManagement = (1 shl 2) or (1 shl 8), 'RSN key management: PSK and SAE');
  Check((Summary.RsnCapabilities and RsnCapabilityManagementCapable) <> 0, 'RSN: MFP capable');
  Check(Summary.HasRsnExtension and ((Summary.RsnExtensionCapabilities and RsnExtensionHashToElement) <> 0),
    'RSNXE: hash to element');
  Check(Summary.HasHtCapabilities and (Summary.HtSecondaryOffset = 1) and Summary.HtChannelWidthAny,
    'HT: 40 MHz above');
  Check(Summary.HasCountry and (Summary.Country[0] = 'D') and (Summary.Country[1] = 'E'), 'country DE');
  Check(Summary.HasWmm, 'WMM');
  Check((Summary.NeighborCount = 1) and Summary.Neighbors[0].HasBssid and (Summary.Neighbors[0].Channel = 37) and
    (Summary.Neighbors[0].Bssid[5] = $55), 'a reduced neighbour report: 6 GHz channel 37');
  Check(Summary.RsnOffset >= 0, 'where the RSN element is');
  Check(FindElement(@Beacon[12], Length - 12, ElementRsnExtension) <> nil, 'FindElement finds the RSNXE');
  Check(not ParseElements(@Beacon[12], 21, Summary), 'a cut element is noticed');
end;

var
  Received: array[0..3] of TBytes;
  ReceivedCount: Integer;

procedure Collect(Context: Pointer; Ethernet: PByte; Length: Integer);
begin
  if ReceivedCount > High(Received) then
    Exit;
  SetLength(Received[ReceivedCount], Length);
  Move(Ethernet^, Received[ReceivedCount][0], Length);
  Inc(ReceivedCount);
end;

procedure TestFrames;
const
  Bssid: TWirelessAddress = ($02, $00, $00, $00, $00, $01);
var
  Ethernet: array[0..63] of Byte;
  Frame, Scratch: array[0..MaximumWirelessFrameBytes - 1] of Byte;
  Length, Index: Integer;
  Amsdu: array[0..127] of Byte;
  Position: Integer;
begin
  for Index := 0 to 5 do
  begin
    Ethernet[Index] := $10 + Index;
    Ethernet[6 + Index] := $20 + Index;
  end;
  Ethernet[12] := $08;
  Ethernet[13] := $00;
  for Index := 14 to 63 do
    Ethernet[Index] := Index;
  Length := EthernetToData(@Ethernet[0], 64, Bssid, 0, @Frame[0], 5);
  Check(Length = 26 + 8 + 50, 'an Ethernet frame becomes a QoS data frame with SNAP');
  Check((Frame[0] = FrameQosData) and (Frame[1] = FrameFlagToDs), 'QoS data to the DS');
  Check(AddressesEqual(FrameAddress(@Frame[0], 1)^, Bssid) and (Frame[10] = $20) and (Frame[16] = $10),
    'address 1 the access point, 2 the source, 3 the destination');
  Check(FrameSequenceNumber(@Frame[0]) = 5, 'the sequence number');
  Check(DataEthernetType(@Frame[0], Length, 0) = $0800, 'the EtherType after SNAP');
  { Back, as the access point sends it (from DS: 1 = destination, 2 =
    the access point, 3 = the source). }
  Frame[1] := FrameFlagFromDs;
  Move(Ethernet[0], Frame[4], 6);
  Move(Bssid[0], Frame[10], 6);
  Move(Ethernet[6], Frame[16], 6);
  ReceivedCount := 0;
  Check(DataToEthernet(@Frame[0], Length, 0, 0, @Scratch[0], @Collect, nil) = 1, 'a data frame gives one frame');
  Check((System.Length(Received[0]) = 64) and (CompareByte(Received[0][0], Ethernet[0], 64) = 0),
    'the same Ethernet frame comes back');
  { An A-MSDU of two subframes. }
  Frame[24] := $80;
  Position := 0;
  for Index := 0 to 1 do
  begin
    Move(Ethernet[0], Amsdu[Position], 12);
    Amsdu[Position + 12] := 0;
    Amsdu[Position + 13] := 8 + 10;
    Amsdu[Position + 14] := $AA;
    Amsdu[Position + 15] := $AA;
    Amsdu[Position + 16] := 3;
    Amsdu[Position + 17] := 0;
    Amsdu[Position + 18] := 0;
    Amsdu[Position + 19] := 0;
    Amsdu[Position + 20] := $86;
    Amsdu[Position + 21] := $DD;
    FillChar(Amsdu[Position + 22], 10, Index + 1);
    Inc(Position, 32);
  end;
  Move(Amsdu[0], Frame[26], 64);
  ReceivedCount := 0;
  Check(DataToEthernet(@Frame[0], 26 + 64 - 0, 0, 0, @Scratch[0], @Collect, nil) = 2, 'an A-MSDU gives two frames');
  Check((ReceivedCount = 2) and (Received[1][12] = $86) and (Received[1][14] = 2), 'the second subframe');
  Length := BuildAuthentication(@Frame[0], Bssid, Bssid, 3, 1, 126, nil, 0, 7);
  Check((Length = 30) and (FrameKind(@Frame[0]) = FrameAuthentication) and (Frame[24] = 3) and (Frame[28] = 126),
    'an SAE authentication frame');
end;

procedure TestBssTable;
var
  Table: ^TBssTable;
  Beacon: TBytes;
  Length: Integer;
  First, Second, Neighbor: TWirelessAddress;
  Entry: PBssEntry;
  Criteria: TBssCriteria;
begin
  New(Table);
  ClearBssTable(Table^);
  Beacon := SampleBeacon(Length);
  First := BroadcastAddress;
  First[0] := 2;
  Second := First;
  Second[5] := 7;
  Entry := UpdateBss(Table^, First, 2437, -70, False, @Beacon[0], Length, 1000);
  Check((Entry <> nil) and (Entry^.Channel = 6) and (Entry^.SsidLength = 4), 'a BSS from a beacon');
  Check((Entry^.Flags and BssFlagRsn) <> 0, 'its RSN');
  Check(Entry^.ChannelWidth = 40, 'its width (40 MHz)');
  Check(FindBss(Table^, First) <> nil, 'found again');
  UpdateBss(Table^, Second, 2437, -50, False, @Beacon[0], Length, 1000);
  FillChar(Criteria, SizeOf(Criteria), 0);
  Criteria.SsidLength := 4;
  Move(PChar('home')^, Criteria.Ssid[0], 4);
  Criteria.KeyManagement := 8;
  Entry := SelectBss(Table^, Criteria, 1000);
  Check((Entry <> nil) and AddressesEqual(Entry^.Bssid, Second), 'the stronger access point is chosen (SAE)');
  Criteria.KeyManagement := 1;
  Check(SelectBss(Table^, Criteria, 1000) = nil, '802.1X is not offered: nothing chosen');
  Criteria.KeyManagement := 0;
  Check(SelectBss(Table^, Criteria, 1000) = nil, 'an open network is not this one');
  Neighbor[0] := $02;
  Neighbor[1] := $11;
  Neighbor[2] := $22;
  Neighbor[3] := $33;
  Neighbor[4] := $44;
  Neighbor[5] := $55;
  Entry := FindBss(Table^, Neighbor);
  Check((Entry <> nil) and (Entry^.Band = Band6Gigahertz) and ((Entry^.Flags and BssFlagFromNeighborReport) <> 0) and
    (Entry^.SsidLength = 4), 'the neighbour report''s 6 GHz access point is kept to probe');
  ExpireBss(Table^, 1000 + EntryLifetimeMilliseconds + 1);
  Check(FindBss(Table^, First) = nil, 'old entries expire');
  Dispose(Table);
end;

{ A crowded place: a scan hears its 2.4 GHz access points first, then
  more 5 GHz ones than the table holds, each naming 6 GHz neighbours. The
  table keeps the stronger ones it heard, whatever the band, and a
  neighbour report never pushes out an access point that was heard. }
procedure TestCrowdedBssTable;
var
  Table: ^TBssTable;
  Body: array[0..17] of Byte;
  Address: TWirelessAddress;
  Index, Heard, NamedOnly: Integer;
  Beacon: TBytes;
  Length: Integer;
  Home: TWirelessAddress;
begin
  New(Table);
  ClearBssTable(Table^);
  FillChar(Body, SizeOf(Body), 0);
  Body[8] := 100;
  Body[12] := 0;
  Body[13] := 4;
  Move(PChar('cafe')^, Body[14], 4);
  Home := BroadcastAddress;
  Home[0] := $0A;
  UpdateBss(Table^, Home, 2437, -45, False, @Body[0], SizeOf(Body), 1000);
  Address := BroadcastAddress;
  Address[0] := $0E;
  for Index := 0 to MaximumBssEntries + 20 do
  begin
    Address[4] := Index shr 8;
    Address[5] := Index and $FF;
    UpdateBss(Table^, Address, 5180, -60 - (Index mod 30), False, @Body[0], SizeOf(Body), 2000 + Index);
  end;
  Check(FindBss(Table^, Home) <> nil, 'a full table keeps the strong 2.4 GHz access point heard first');
  { Beacons that name 6 GHz neighbours, into a table full of heard ones. }
  Beacon := SampleBeacon(Length);
  Address[0] := $1E;
  UpdateBss(Table^, Address, 2437, -40, False, @Beacon[0], Length, 5000);
  Heard := 0;
  NamedOnly := 0;
  for Index := 0 to MaximumBssEntries - 1 do
    if Table^.Entries[Index].InUse then
      if (Table^.Entries[Index].Flags and BssFlagFromNeighborReport) <> 0 then
        Inc(NamedOnly)
      else
        Inc(Heard);
  Check((Heard = MaximumBssEntries) and (NamedOnly = 0),
    'a neighbour report does not push out an access point that was heard');
  Dispose(Table);
end;

procedure TestRegulatory;
var
  Us, De, World: Integer;
begin
  Us := FindRegulatoryCountry('U', 'S');
  De := FindRegulatoryCountry('d', 'e');
  World := FindRegulatoryCountry('0', '0');
  Check((Us > 0) and (De > 0) and (World = 0), 'countries are found');
  Check(ChannelPermission(Us, 5180) = ChannelActive, 'US: channel 36 active');
  Check(ChannelPermission(Us, 5260) = ChannelPassive, 'US: channel 52 is DFS, passive');
  Check(ChannelPermission(Us, 2467) = ChannelDisabled, 'US: channel 12 is not allowed');
  Check(ChannelPermission(De, 2472) = ChannelActive, 'DE: channel 13 active');
  Check(ChannelPermission(World, 2412) = ChannelActive, 'world: channel 1 active');
  Check(ChannelPermission(World, 2472) = ChannelPassive, 'world: channel 13 passive');
  Check(ChannelPermission(World, 5180) = ChannelPassive, 'world: channel 36 passive');
  Check(ChannelPermission(Us, 5975) = ChannelPassive, 'US: 6 GHz channel 5 listen only (NO-IR)');
  Check(ChannelPermission(Us, 2462) = ChannelActive, 'US: channel 11 active');
  SetUserCountry('U', 'S');
  Check(CurrentCountryIndex = Us, 'the user''s country is in force');
  SetUserCountry('0', '0');
  SetAccessPointCountry('D', 'E');
  Check(CurrentCountrySource = CountrySourceAccessPoint, 'else the access point''s');
  ClearAccessPointCountry;
  Check(CurrentCountryIndex = 0, 'else the world''s');
end;

procedure TestKernelUnits;
begin
  TestChannels;
  TestElements;
  TestFrames;
  TestBssTable;
  TestCrowdedBssTable;
  TestRegulatory;
end;

end.
