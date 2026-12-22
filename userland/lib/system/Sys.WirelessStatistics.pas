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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  Where a wireless adapter's frames went (WirelessGetStatistics): the
  802.11 layer's data path, the driver's counts of what the hardware
  received, dropped and sent, and ARP on the adapter's interface; as
  lines for "wifi stats" and as one line for the wireless service's log.

  How to read them, from the radio up: the driver's "received unicast
  data" says unicast frames reach the host at all; its drops say which
  check stopped them (CRC, MIC, duplicate, reorder); the layer's
  "handed to the stack", "replays" and "not decrypted" say whether they
  got past the packet numbers and the keys; ARP "replies received"
  says the router's answers came all the way through. On the way out,
  "unicast sent" (layer) and "data handed over" (driver) against
  "acknowledged" and "failed" say whether the access point acked them.

  IPv6: the router reaches an address of ours only after we answered
  its neighbour solicitation, which goes to the address's
  solicited-node group (33:33:ff and its last 24 bits). "solicitations
  received" staying at 0 while IPv6 traffic goes out says they never
  get through: compare the driver's multicast filter (how many group
  addresses the firmware holds) with the stack's (how many it handed
  the driver: all-nodes, all-hosts, a solicited-node group per address
  and the groups programs joined). "unanswered" counts our own
  resolutions and probes that got no advertisement; "MLD reports"
  says the groups were announced to snooping switches.
}
unit Sys.WirelessStatistics;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Abi.SystemCalls;

function GetWirelessStatistics(AdapterIndex: LongWord; out Statistics: TAbiWirelessStatistics): Int64;
{ The counters in lines, for people. }
function WirelessStatisticsLines(const Statistics: TAbiWirelessStatistics): TStringArray;
{ One line with the counts that tell where frames stop. }
function WirelessStatisticsSummary(const Statistics: TAbiWirelessStatistics): string;

implementation

uses
  Sys.Wireless;

function GetWirelessStatistics(AdapterIndex: LongWord; out Statistics: TAbiWirelessStatistics): Int64;
begin
  FillChar(Statistics, SizeOf(Statistics), 0);
  Result := WirelessRequest(WirelessGetStatistics, AdapterIndex, @Statistics, SizeOf(Statistics), 0);
end;

{ A multicast filter: never set, all groups, or how many addresses. }
function FilterText(Times, Addresses, PassAll: QWord): string;
begin
  if Times = 0 then
    Result := 'not set'
  else if PassAll <> 0 then
    Result := 'every group passes'
  else
    Result := Format('%d group addresses', [Addresses]);
end;

procedure Add(var Lines: TStringArray; const Text: string);
begin
  SetLength(Lines, Length(Lines) + 1);
  Lines[High(Lines)] := Text;
end;

function WirelessStatisticsLines(const Statistics: TAbiWirelessStatistics): TStringArray;
begin
  Result := nil;
  with Statistics.Layer do
  begin
    Add(Result, '802.11 layer:');
    Add(Result, Format('  received: %d handed to the stack, %d EAPOL', [DataReceived, EapolReceived]));
    Add(Result, Format('  dropped: %d from another BSS, %d before the port opened, %d not decrypted, %d replays, ' +
      '%d unparsable', [DataNotFromAccessPoint, DataBeforePort, DecryptFailures, ReplaysDropped, DataUnparsed]));
    Add(Result, Format('  dropped: %d unprotected with a key in place, %d EAPOL to another address', [DataUnprotected,
      EapolNotForUs]));
    Add(Result, Format('  fragments: %d frames put together, %d fragments refused', [FragmentsReassembled,
      FragmentsDropped]));
    Add(Result, Format('  sent: %d unicast, %d group; %d refused by the driver (retried), %d dropped',
      [UnicastSent, GroupSent, SendRefused, SendDropped]));
  end;
  if (Statistics.Flags and WirelessStatisticsDriver) <> 0 then
    with Statistics.Driver do
    begin
      Add(Result, 'driver:');
      Add(Result, Format('  received: %d unicast data, %d group data, %d management, %d other; %d A-MSDU subframes',
        [ReceivedUnicastData, ReceivedGroupData, ReceivedManagement, ReceivedOther, AmsduSubframes]));
      Add(Result, Format('  dropped: %d bad CRC, %d malformed, %d bad MIC, %d unknown security, %d duplicates',
        [DroppedBadCrc, DroppedMalformed, DroppedBadMic, DroppedUnknownSecurity, DroppedDuplicate]));
      Add(Result, Format('  not decrypted: %d; flagged as replays by the firmware: %d', [NotDecrypted, ReplayFlagged]));
      Add(Result, Format('  reorder: %d frames, %d held now, %d dropped (old or duplicate), %d frame releases, ' +
        '%d BAR releases, %d overflows', [ReorderFrames, ReorderHeld, ReorderDropped, ReorderReleases,
        ReorderBarReleases, ReorderOverflows]));
      Add(Result, Format('  sent: %d data handed over, %d queue full, %d without a queue', [TransmitData,
        TransmitQueueFull, TransmitNoQueue]));
      Add(Result, Format('  transmit status: %d acknowledged, %d failed (last status 0x%.2x); aggregates %d sent, ' +
        '%d acknowledged', [TransmitAcknowledged, TransmitFailed, TransmitLastFailure, AggregateFrames,
        AggregateAcknowledged]));
      Add(Result, Format('  management: %d sent, %d failed; commands refused: %d', [ManagementSent, ManagementFailed,
        CommandErrors]));
      Add(Result, Format('  multicast filter: %s (given to the hardware %d times)', [FilterText(
        MulticastFilterSent, MulticastFilterEntries, MulticastFilterPassAll), MulticastFilterSent]));
    end;
  with Statistics.Arp do
    Add(Result, Format('ARP: %d requests sent, %d replies received, %d unanswered; %d requests received, ' +
      '%d replies sent', [RequestsSent, RepliesReceived, Unanswered, RequestsReceived, RepliesSent]));
  with Statistics.Neighbors do
  begin
    Add(Result, Format('IPv6 neighbor discovery: %d solicitations sent, %d advertisements received, ' +
      '%d unanswered; %d solicitations received, %d advertisements sent', [SolicitationsSent,
      AdvertisementsReceived, Unanswered, SolicitationsReceived, AdvertisementsSent]));
    Add(Result, Format('MLD: %d reports sent; the stack''s multicast filter: %s (set %d times)', [MldReportsSent,
      FilterText(FilterUpdates, FilterAddresses, FilterAllMulticast), FilterUpdates]));
  end;
end;

function BoolText(Condition: Boolean; const Text: string): string;
begin
  if Condition then
    Result := Text
  else
    Result := '';
end;

function WirelessStatisticsSummary(const Statistics: TAbiWirelessStatistics): string;
begin
  with Statistics.Layer do
    Result := Format('rx %d to stack (drop: %d undecrypted, %d replay, %d unparsable, %d before port), ' +
      'tx %d unicast %d group (%d refused)', [DataReceived, DecryptFailures, ReplaysDropped, DataUnparsed,
      DataBeforePort, UnicastSent, GroupSent, SendRefused]);
  if (Statistics.Flags and WirelessStatisticsDriver) <> 0 then
    with Statistics.Driver do
      Result := Result + Format('; driver rx %d unicast %d group %d mgmt (drop: %d crc, %d mic, %d dup, ' +
        '%d reorder; %d held, %d releases), tx %d data %d acked %d failed (last 0x%.2x) %d/%d aggregated acked, ' +
        '%d cmd errors', [ReceivedUnicastData, ReceivedGroupData, ReceivedManagement, DroppedBadCrc, DroppedBadMic,
        DroppedDuplicate, ReorderDropped, ReorderHeld, ReorderReleases, TransmitData, TransmitAcknowledged,
        TransmitFailed, TransmitLastFailure, AggregateAcknowledged, AggregateFrames, CommandErrors]);
  if (Statistics.Flags and WirelessStatisticsDriver) <> 0 then
    with Statistics.Driver do
      if MulticastFilterPassAll <> 0 then
        Result := Result + Format(', mcast filter all (%d sent)', [MulticastFilterSent])
      else
        Result := Result + Format(', mcast filter %d (%d sent)', [MulticastFilterEntries, MulticastFilterSent]);
  with Statistics.Arp do
    Result := Result + Format('; arp %d requests %d replies %d unanswered', [RequestsSent, RepliesReceived,
      Unanswered]);
  with Statistics.Neighbors do
    Result := Result + Format('; nd %d ns sent %d na received %d unanswered, %d ns received %d na sent; ' +
      'mld %d reports; stack filter %d addresses%s', [SolicitationsSent, AdvertisementsReceived, Unanswered,
      SolicitationsReceived, AdvertisementsSent, MldReportsSent, FilterAddresses,
      BoolText(FilterAllMulticast <> 0, ' (all)')]);
end;

end.
