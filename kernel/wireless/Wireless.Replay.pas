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
  Replay detection for received protected frames (802.11-2020 12.5.3.4.4
  for CCMP, 12.5.5.4.4 for GCMP), for drivers whose hardware decrypts
  but does not check the packet numbers (no CapabilityReplayCheckInHardware)
  and leaves the CCMP/GCMP header in the frame: the 48-bit packet number
  of each frame must be above the last one taken on the same counter -
  one per TID for QoS data (other data shares TID 0's, as mac80211's
  security_idx has it), one for protected management frames, for the
  pairwise key and for each group key index alike. Pure; checked by the
  host test.
}
unit Wireless.Replay;

{$mode objfpc}
{$pointermath on}

interface

const
  { TReplayCounters indexes besides the TIDs 0-15 (16 is not used: data
    without QoS counts on TID 0). }
  ReplayCounterManagement = 17;
  ReplayCounterCount = 18;
  { The group keys' counters, by key index 0-3. }
  GroupReplayCounterCount = 4;

  SecurityHeaderExtendedIv = $20;

type
  { The last packet number taken on each counter, as mac80211 keeps a
    key's rx_pn: 0 for a new pairwise key, the RSC for a group key, and a
    frame's must be above it (the same only for a later subframe of an
    A-MSDU), so packet number 0 is never taken (ieee80211_crypto_ccmp_
    decrypt, net/mac80211/wpa.c). }
  TReplayCounters = record
    Last: array[0..ReplayCounterCount - 1] of QWord;
  end;

  { A group key's counters, by key index, one per TID and one for
    management frames as for the pairwise key (mac80211 keeps rx_pn per
    security_idx for every key). }
  TGroupReplayCounters = record
    Last: array[0..GroupReplayCounterCount - 1, 0..ReplayCounterCount - 1] of QWord;
  end;

{ The packet number and key index of a CCMP or GCMP header (8 bytes);
  False if the Extended IV bit is clear (not CCMP/GCMP). }
function SecurityHeaderPacketNumber(Header: PByte; out PacketNumber: QWord; out KeyIndex: Integer): Boolean;
{ A 48-bit number, least significant byte first (an RSC, an IPN). }
function LoadPacketNumber(Bytes: PByte): QWord;
procedure StorePacketNumber(Bytes: PByte; Value: QWord);

procedure ResetReplayCounters(out Counters: TReplayCounters);
{ True (and the counter moves on) when PacketNumber is above the last
  one taken on that counter; False for a replay. AllowSame: the last
  one is taken again too (the later subframes of an A-MSDU the hardware
  split carry the first one's, mac80211's RX_FLAG_ALLOW_SAME_PN). }
function AcceptPacketNumber(var Counters: TReplayCounters; Counter: Integer; PacketNumber: QWord;
  AllowSame: Boolean = False): Boolean;

procedure ResetGroupReplayCounters(out Counters: TGroupReplayCounters);
{ The group key KeyIndex was installed with the receive sequence counter
  Sequence (6 bytes, least significant first; frames up to and including
  it were sent before). }
procedure SetGroupReplayCounter(var Counters: TGroupReplayCounters; KeyIndex: Integer; Sequence: PByte);
function AcceptGroupPacketNumber(var Counters: TGroupReplayCounters; KeyIndex, Counter: Integer;
  PacketNumber: QWord): Boolean;

implementation

uses
  Runtime.Memory;

function LoadPacketNumber(Bytes: PByte): QWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 5 downto 0 do
    Result := (Result shl 8) or Bytes[Index];
end;

procedure StorePacketNumber(Bytes: PByte; Value: QWord);
var
  Index: Integer;
begin
  for Index := 0 to 5 do
  begin
    Bytes[Index] := Byte(Value);
    Value := Value shr 8;
  end;
end;

function SecurityHeaderPacketNumber(Header: PByte; out PacketNumber: QWord; out KeyIndex: Integer): Boolean;
begin
  PacketNumber := 0;
  KeyIndex := Header[3] shr 6;
  if (Header[3] and SecurityHeaderExtendedIv) = 0 then
    Exit(False);
  PacketNumber := QWord(Header[0]) or (QWord(Header[1]) shl 8) or (QWord(Header[4]) shl 16) or
    (QWord(Header[5]) shl 24) or (QWord(Header[6]) shl 32) or (QWord(Header[7]) shl 40);
  Result := True;
end;

procedure ResetReplayCounters(out Counters: TReplayCounters);
begin
  FillMemory(@Counters, SizeOf(Counters), 0);
end;

function AcceptPacketNumber(var Counters: TReplayCounters; Counter: Integer; PacketNumber: QWord;
  AllowSame: Boolean): Boolean;
begin
  if (Counter < 0) or (Counter >= ReplayCounterCount) then
    Exit(False);
  if (PacketNumber < Counters.Last[Counter]) or ((PacketNumber = Counters.Last[Counter]) and not AllowSame) then
    Exit(False);
  Counters.Last[Counter] := PacketNumber;
  Result := True;
end;

procedure ResetGroupReplayCounters(out Counters: TGroupReplayCounters);
begin
  FillMemory(@Counters, SizeOf(Counters), 0);
end;

procedure SetGroupReplayCounter(var Counters: TGroupReplayCounters; KeyIndex: Integer; Sequence: PByte);
var
  Counter: Integer;
  Number: QWord;
begin
  if (KeyIndex < 0) or (KeyIndex >= GroupReplayCounterCount) then
    Exit;
  { ieee80211_key_alloc: the RSC for every counter. }
  Number := LoadPacketNumber(Sequence);
  for Counter := 0 to ReplayCounterCount - 1 do
    Counters.Last[KeyIndex, Counter] := Number;
end;

function AcceptGroupPacketNumber(var Counters: TGroupReplayCounters; KeyIndex, Counter: Integer;
  PacketNumber: QWord): Boolean;
begin
  if (KeyIndex < 0) or (KeyIndex >= GroupReplayCounterCount) or (Counter < 0) or (Counter >= ReplayCounterCount) then
    Exit(False);
  if PacketNumber <= Counters.Last[KeyIndex, Counter] then
    Exit(False);
  Counters.Last[KeyIndex, Counter] := PacketNumber;
  Result := True;
end;

end.
