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
  The access points an adapter has heard (its BSS table): each beacon or
  probe response updates its entry - the SSID (a hidden network's from a
  probe response), the channel, the signal (smoothed), the security and
  capabilities its elements show, and a copy of the elements - and a
  reduced neighbour report adds the 6 GHz access points it names, to be
  probed. Entries not heard for EntryLifetimeMilliseconds are dropped.

  Choosing an access point for a network (SelectBss): the SSID and the
  key management asked for must match; of those the one with the best
  score wins: the signal, plus a bonus for 5 and 6 GHz when the signal
  is good enough to use them, minus a penalty for an access point that
  just refused us.

  Pure apart from the clock reading given by the caller (the wireless
  lock held); the host tests use it.
}
unit Wireless.BssTable;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Definitions,
  Wireless.Elements;

const
  { A crowded place has more than 64 access points in reach on 2.4 and
    5 GHz (the Framework Laptop 16 filled 64 in one scan). }
  MaximumBssEntries = 128;
  BssElementsCapacity = 1024;
  EntryLifetimeMilliseconds = 90000;

  BssFlagPrivacy = $0001;
  BssFlagRsn = $0002;
  BssFlagWpaOnly = $0004;
  BssFlagHidden = $0008;
  BssFlagManagementRequired = $0010;
  BssFlagManagementCapable = $0020;
  BssFlagHashToElement = $0040;
  BssFlagHashToElementOnly = $0080;
  BssFlagOweTransition = $0100;
  BssFlagFromNeighborReport = $0200;

type
  PBssEntry = ^TBssEntry;
  TBssEntry = record
    InUse: Boolean;
    Bssid: TWirelessAddress;
    SsidLength: Integer;
    Ssid: array[0..31] of Char;
    Frequency: LongWord;
    Channel: LongWord;
    Band: LongWord;
    ChannelWidth: LongWord;
    CenterFrequency: LongWord;
    { dBm; Signal is smoothed (an average over the last few). }
    SignalDbm: LongInt;
    Capability: Word;
    BeaconInterval: Word;
    DtimPeriod: Byte;
    Flags: LongWord;
    Standard: LongWord;
    KeyManagement: LongWord;
    PairwiseCiphers: LongWord;
    GroupCipher: LongWord;
    ManagementGroupCipher: LongWord;
    RsnCapabilities: Word;
    MaximumRate: LongWord;
    HasHt, HasVht, HasHe, HasWmm: Boolean;
    HasCountry: Boolean;
    Country: array[0..1] of Char;
    LastSeen: QWord;
    { When it last refused or ignored us (0: never). }
    RefusedAt: QWord;
    { What a reduced neighbour report said of it (6 GHz): its TBTT
      BSS parameters and 20 MHz PSD (NeighborPsdNone: none). }
    HasNeighborParameters: Boolean;
    NeighborParameters: Byte;
    HasNeighborPsd: Boolean;
    NeighborPsd: ShortInt;
    ElementsLength: Integer;
    Elements: array[0..BssElementsCapacity - 1] of Byte;
  end;

  TBssTable = record
    Entries: array[0..MaximumBssEntries - 1] of TBssEntry;
  end;
  PBssTable = ^TBssTable;

  TBssCriteria = record
    SsidLength: Integer;
    Ssid: array[0..31] of Char;
    { Zeros: any. }
    Bssid: TWirelessAddress;
    { The AKM suite number asked for, 0 for an open network (no RSN,
      no privacy). }
    KeyManagement: LongWord;
    PairwiseCipher: LongWord;
    RequireManagementProtection: Boolean;
    { Leave this one out (roaming away from it). }
    ExcludeBssid: TWirelessAddress;
    UseExclude: Boolean;
  end;

{ A beacon's or probe response's fixed fields (timestamp, interval,
  capability) and elements, from Bssid on Frequency at Signal. Returns
  the entry. }
function UpdateBss(var Table: TBssTable; const Bssid: TWirelessAddress; Frequency: LongWord; SignalDbm: LongInt;
  IsProbeResponse: Boolean; Body: PByte; BodyLength: Integer; Now: QWord): PBssEntry;
function FindBss(var Table: TBssTable; const Bssid: TWirelessAddress): PBssEntry;
procedure ExpireBss(var Table: TBssTable; Now: QWord);
procedure ClearBssTable(var Table: TBssTable);
{ The best entry for Criteria, nil if none fits. Now and the signal's
  floor (dBm) for 5/6 GHz bonuses. }
function SelectBss(var Table: TBssTable; const Criteria: TBssCriteria; Now: QWord): PBssEntry;
function BssMatches(const Entry: TBssEntry; const Criteria: TBssCriteria): Boolean;
function BssScore(const Entry: TBssEntry; Now: QWord): LongInt;

implementation

uses
  Runtime.Memory;

const
  RefusalPenaltyMilliseconds = 30000;

procedure ClearBssTable(var Table: TBssTable);
var
  Index: Integer;
begin
  for Index := 0 to MaximumBssEntries - 1 do
    Table.Entries[Index].InUse := False;
end;

function FindBss(var Table: TBssTable; const Bssid: TWirelessAddress): PBssEntry;
var
  Index: Integer;
begin
  for Index := 0 to MaximumBssEntries - 1 do
    if Table.Entries[Index].InUse and AddressesEqual(Table.Entries[Index].Bssid, Bssid) then
      Exit(@Table.Entries[Index]);
  Result := nil;
end;

{ Whether First goes before Second when the table is full: an access
  point only a neighbour report named before one heard, then the weaker
  signal, then the one heard longer ago. (Taking the oldest alone threw
  out the 2.4 GHz networks: a scan hears them first, and the 5 GHz
  beacons and the 6 GHz neighbours they name came after.) }
function EvictedBefore(const First, Second: TBssEntry): Boolean;
var
  FirstNamed, SecondNamed: Boolean;
begin
  FirstNamed := (First.Flags and BssFlagFromNeighborReport) <> 0;
  SecondNamed := (Second.Flags and BssFlagFromNeighborReport) <> 0;
  if FirstNamed <> SecondNamed then
    Exit(FirstNamed);
  if First.SignalDbm <> Second.SignalDbm then
    Exit(First.SignalDbm < Second.SignalDbm);
  Result := First.LastSeen < Second.LastSeen;
end;

{ A free entry, or the one EvictedBefore puts first. For a neighbour
  report's access point (Heard False) only a free entry or another one
  a report named: nil when there is none. }
function TakeEntry(var Table: TBssTable; Heard: Boolean): PBssEntry;
var
  Index: Integer;
  Victim: Integer;
begin
  Victim := 0;
  for Index := 0 to MaximumBssEntries - 1 do
  begin
    if not Table.Entries[Index].InUse then
      Exit(@Table.Entries[Index]);
    if EvictedBefore(Table.Entries[Index], Table.Entries[Victim]) then
      Victim := Index;
  end;
  if not Heard and ((Table.Entries[Victim].Flags and BssFlagFromNeighborReport) = 0) then
    Exit(nil);
  Result := @Table.Entries[Victim];
end;

function SsidIsHidden(const Summary: TElementSummary): Boolean;
var
  Index: Integer;
begin
  if not Summary.HasSsid or (Summary.SsidLength = 0) then
    Exit(True);
  for Index := 0 to Summary.SsidLength - 1 do
    if Summary.Ssid[Index] <> #0 then
      Exit(False);
  Result := True;
end;

procedure ApplyWidth(Entry: PBssEntry; const Summary: TElementSummary);
begin
  Entry^.ChannelWidth := 20;
  Entry^.CenterFrequency := Entry^.Frequency;
  if Entry^.Band = Band6Gigahertz then
  begin
    case Summary.He6GhzChannelWidth of
      1: Entry^.ChannelWidth := 40;
      2: Entry^.ChannelWidth := 80;
      3: Entry^.ChannelWidth := 160;
    end;
    Exit;
  end;
  if Summary.HasVhtCapabilities and (Summary.VhtChannelWidth >= 1) and (Entry^.Band = Band5Gigahertz) then
  begin
    if (Summary.VhtChannelWidth = 1) and (Summary.VhtCenterSegment1 <> 0) then
      Entry^.ChannelWidth := 160
    else if Summary.VhtChannelWidth = 2 then
      Entry^.ChannelWidth := 160
    else
      Entry^.ChannelWidth := 80;
    if Summary.VhtCenterSegment1 <> 0 then
      Entry^.CenterFrequency := ChannelToFrequency(Summary.VhtCenterSegment1, Band5Gigahertz)
    else if Summary.VhtCenterSegment0 <> 0 then
      Entry^.CenterFrequency := ChannelToFrequency(Summary.VhtCenterSegment0, Band5Gigahertz);
  end
  else if (Summary.HtSecondaryOffset = 1) and Summary.HtChannelWidthAny then
  begin
    Entry^.ChannelWidth := 40;
    Entry^.CenterFrequency := Entry^.Frequency + 10;
  end
  else if (Summary.HtSecondaryOffset = 3) and Summary.HtChannelWidthAny then
  begin
    Entry^.ChannelWidth := 40;
    Entry^.CenterFrequency := Entry^.Frequency - 10;
  end;
end;

procedure ApplySummary(Entry: PBssEntry; const Summary: TElementSummary);
begin
  Entry^.Flags := Entry^.Flags and (BssFlagHidden or BssFlagFromNeighborReport);
  if (Entry^.Capability and CapabilityPrivacy) <> 0 then
    Entry^.Flags := Entry^.Flags or BssFlagPrivacy;
  Entry^.KeyManagement := 0;
  Entry^.PairwiseCiphers := 0;
  Entry^.GroupCipher := 0;
  Entry^.ManagementGroupCipher := 0;
  Entry^.RsnCapabilities := 0;
  if Summary.HasRsn then
  begin
    Entry^.Flags := Entry^.Flags or BssFlagRsn;
    Entry^.KeyManagement := Summary.KeyManagement;
    Entry^.PairwiseCiphers := Summary.PairwiseCiphers;
    Entry^.GroupCipher := Summary.GroupCipher;
    Entry^.ManagementGroupCipher := Summary.ManagementGroupCipher;
    Entry^.RsnCapabilities := Summary.RsnCapabilities;
    if (Summary.RsnCapabilities and RsnCapabilityManagementRequired) <> 0 then
      Entry^.Flags := Entry^.Flags or BssFlagManagementRequired;
    if (Summary.RsnCapabilities and RsnCapabilityManagementCapable) <> 0 then
      Entry^.Flags := Entry^.Flags or BssFlagManagementCapable;
  end
  else if Summary.HasWpa then
    Entry^.Flags := Entry^.Flags or BssFlagWpaOnly;
  if Summary.HasRsnExtension and ((Summary.RsnExtensionCapabilities and RsnExtensionHashToElement) <> 0) then
    Entry^.Flags := Entry^.Flags or BssFlagHashToElement;
  if Summary.HasOweTransition then
    Entry^.Flags := Entry^.Flags or BssFlagOweTransition;
  Entry^.HasHt := Summary.HasHtCapabilities;
  Entry^.HasVht := Summary.HasVhtCapabilities;
  Entry^.HasHe := Summary.HasHeCapabilities;
  Entry^.HasWmm := Summary.HasWmm;
  if Summary.HasHeCapabilities then
    Entry^.Standard := 6
  else if Summary.HasVhtCapabilities and (Entry^.Band <> Band24Gigahertz) then
    Entry^.Standard := 5
  else if Summary.HasHtCapabilities then
    Entry^.Standard := 4
  else
    Entry^.Standard := 0;
  Entry^.MaximumRate := EstimateMaximumRate(Summary, Entry^.Band);
  if Summary.HasDtim then
    Entry^.DtimPeriod := Summary.DtimPeriod;
  Entry^.HasCountry := Summary.HasCountry;
  Entry^.Country[0] := Summary.Country[0];
  Entry^.Country[1] := Summary.Country[1];
  ApplyWidth(Entry, Summary);
end;

procedure TakeNeighborParameters(Entry: PBssEntry; const Neighbor: TNeighborAccessPoint);
begin
  if Neighbor.HasParameters then
  begin
    Entry^.HasNeighborParameters := True;
    Entry^.NeighborParameters := Neighbor.Parameters;
  end;
  if Neighbor.Psd <> NeighborPsdNone then
  begin
    Entry^.HasNeighborPsd := True;
    Entry^.NeighborPsd := Neighbor.Psd;
  end;
end;

procedure AddNeighbors(var Table: TBssTable; const Summary: TElementSummary; const Source: TBssEntry; Now: QWord);
var
  Index: Integer;
  Neighbor: ^TNeighborAccessPoint;
  Entry: PBssEntry;
  Frequency: LongWord;
begin
  for Index := 0 to Summary.NeighborCount - 1 do
  begin
    Neighbor := @Summary.Neighbors[Index];
    { Operating classes 131-137 are 6 GHz. }
    if not Neighbor^.HasBssid or (Neighbor^.OperatingClass < 131) or (Neighbor^.OperatingClass > 137) then
      Continue;
    Frequency := ChannelToFrequency(Neighbor^.Channel, Band6Gigahertz);
    if Frequency = 0 then
      Continue;
    Entry := FindBss(Table, Neighbor^.Bssid);
    if Entry <> nil then
    begin
      TakeNeighborParameters(Entry, Neighbor^);
      Continue;
    end;
    Entry := TakeEntry(Table, False);
    if Entry = nil then
      Exit;
    FillMemory(Entry, SizeOf(TBssEntry) - BssElementsCapacity, 0);
    TakeNeighborParameters(Entry, Neighbor^);
    Entry^.InUse := True;
    Entry^.Bssid := Neighbor^.Bssid;
    Entry^.Frequency := Frequency;
    Entry^.Channel := Neighbor^.Channel;
    Entry^.Band := Band6Gigahertz;
    Entry^.SignalDbm := -100;
    Entry^.Flags := BssFlagFromNeighborReport;
    if Neighbor^.SameSsid then
    begin
      Entry^.SsidLength := Source.SsidLength;
      CopyMemory(@Entry^.Ssid[0], @Source.Ssid[0], Source.SsidLength);
    end;
    Entry^.LastSeen := Now;
  end;
end;

function UpdateBss(var Table: TBssTable; const Bssid: TWirelessAddress; Frequency: LongWord; SignalDbm: LongInt;
  IsProbeResponse: Boolean; Body: PByte; BodyLength: Integer; Now: QWord): PBssEntry;
var
  Summary: TElementSummary;
  Entry: PBssEntry;
  Fresh: Boolean;
  Hidden: Boolean;
begin
  Result := nil;
  if BodyLength < 12 then
    Exit;
  ParseElements(Body + 12, BodyLength - 12, Summary);
  Entry := FindBss(Table, Bssid);
  Fresh := Entry = nil;
  if Fresh then
  begin
    Entry := TakeEntry(Table, True);
    FillMemory(Entry, SizeOf(TBssEntry) - BssElementsCapacity, 0);
    Entry^.InUse := True;
    Entry^.Bssid := Bssid;
    Entry^.SignalDbm := SignalDbm;
  end
  else
  begin
    if (Entry^.Flags and BssFlagFromNeighborReport) <> 0 then
      Entry^.SignalDbm := SignalDbm
    else
      Entry^.SignalDbm := (Entry^.SignalDbm * 3 + SignalDbm) div 4;
    Entry^.Flags := Entry^.Flags and not BssFlagFromNeighborReport;
  end;
  { The channel the elements name beats the one it was heard on (2.4
    GHz channels overlap). }
  Entry^.Frequency := Frequency;
  if (Summary.Channel > 0) and (FrequencyBand(Frequency) <> 0) then
    if ChannelToFrequency(Summary.Channel, FrequencyBand(Frequency)) <> 0 then
      Entry^.Frequency := ChannelToFrequency(Summary.Channel, FrequencyBand(Frequency));
  Entry^.Band := FrequencyBand(Entry^.Frequency);
  Entry^.Channel := FrequencyToChannel(Entry^.Frequency);
  Entry^.BeaconInterval := Body[8] or (Word(Body[9]) shl 8);
  Entry^.Capability := Body[10] or (Word(Body[11]) shl 8);
  Hidden := SsidIsHidden(Summary);
  if Hidden then
  begin
    { A hidden network's beacon: keep the name a probe response gave. }
    Entry^.Flags := Entry^.Flags or BssFlagHidden;
  end
  else
  begin
    if not IsProbeResponse then
      Entry^.Flags := Entry^.Flags and not BssFlagHidden;
    Entry^.SsidLength := Summary.SsidLength;
    CopyMemory(@Entry^.Ssid[0], @Summary.Ssid[0], Summary.SsidLength);
  end;
  ApplySummary(Entry, Summary);
  if not Hidden or Fresh or (Entry^.ElementsLength = 0) then
  begin
    Entry^.ElementsLength := BodyLength - 12;
    if Entry^.ElementsLength > BssElementsCapacity then
      Entry^.ElementsLength := BssElementsCapacity;
    CopyMemory(@Entry^.Elements[0], Body + 12, Entry^.ElementsLength);
  end;
  Entry^.LastSeen := Now;
  if Summary.NeighborCount > 0 then
    AddNeighbors(Table, Summary, Entry^, Now);
  Result := Entry;
end;

procedure ExpireBss(var Table: TBssTable; Now: QWord);
var
  Index: Integer;
begin
  for Index := 0 to MaximumBssEntries - 1 do
    if Table.Entries[Index].InUse and (Now > Table.Entries[Index].LastSeen + EntryLifetimeMilliseconds) then
      Table.Entries[Index].InUse := False;
end;

function BssMatches(const Entry: TBssEntry; const Criteria: TBssCriteria): Boolean;
begin
  Result := False;
  if not Entry.InUse or ((Entry.Flags and BssFlagFromNeighborReport) <> 0) then
    Exit;
  if (Entry.SsidLength <> Criteria.SsidLength) or
    not MemoryIsEqual(@Entry.Ssid[0], @Criteria.Ssid[0], Criteria.SsidLength) then
    Exit;
  if not AddressIsZero(Criteria.Bssid) and not AddressesEqual(Entry.Bssid, Criteria.Bssid) then
    Exit;
  if Criteria.UseExclude and AddressesEqual(Entry.Bssid, Criteria.ExcludeBssid) then
    Exit;
  if Criteria.KeyManagement = 0 then
    Exit((Entry.Flags and (BssFlagPrivacy or BssFlagRsn)) = 0);
  if (Entry.Flags and BssFlagRsn) = 0 then
    Exit;
  if (Entry.KeyManagement and (LongWord(1) shl Criteria.KeyManagement)) = 0 then
    Exit;
  if (Criteria.PairwiseCipher <> 0) and ((Entry.PairwiseCiphers and (LongWord(1) shl Criteria.PairwiseCipher)) = 0) then
    Exit;
  if Criteria.RequireManagementProtection and ((Entry.Flags and BssFlagManagementCapable) = 0) then
    Exit;
  Result := True;
end;

function BssScore(const Entry: TBssEntry; Now: QWord): LongInt;
begin
  Result := Entry.SignalDbm;
  if Entry.SignalDbm > -70 then
    case Entry.Band of
      Band5Gigahertz: Inc(Result, 6);
      Band6Gigahertz: Inc(Result, 9);
    end;
  if (Entry.RefusedAt <> 0) and (Now < Entry.RefusedAt + RefusalPenaltyMilliseconds) then
    Dec(Result, 40);
end;

function SelectBss(var Table: TBssTable; const Criteria: TBssCriteria; Now: QWord): PBssEntry;
var
  Index: Integer;
  Best: LongInt;
  Score: LongInt;
begin
  Result := nil;
  Best := Low(LongInt);
  for Index := 0 to MaximumBssEntries - 1 do
    if BssMatches(Table.Entries[Index], Criteria) then
    begin
      Score := BssScore(Table.Entries[Index], Now);
      if Score > Best then
      begin
        Best := Score;
        Result := @Table.Entries[Index];
      end;
    end;
end;

end.
