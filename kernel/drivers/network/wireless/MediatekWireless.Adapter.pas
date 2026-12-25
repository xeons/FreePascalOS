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

  Translated in part from Linux's mt76 driver
  (drivers/net/wireless/mediatek/mt76), licensed BSD-3-Clause-Clear:

  The Clear BSD License

  Copyright (c) 2020-2025 MediaTek Inc.
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted (subject to the limitations in the
  disclaimer below) provided that the following conditions are met:

   * Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.

   * Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.

   * Neither the name of MediaTek Inc. nor the names of its contributors
     may be used to endorse or promote products derived from this
     software without specific prior written permission.

  NO EXPRESS OR IMPLIED LICENSES TO ANY PARTY'S PATENT RIGHTS ARE GRANTED
  BY THIS LICENSE. THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND
  CONTRIBUTORS "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING,
  BUT NOT LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND
  FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE
  COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT,
  INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
  NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF
  USE, DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON
  ANY THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE OF
  THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  The state of a MediaTek adapter between the PCIe side
  (MediatekWireless.Device) and the 802.11 layer: what the firmware
  said (NIC capabilities), the interface's indexes (mt7921's omac 0,
  BSS index 0, the BSS's own WTBL entry 19, the access point's 1, the
  global one 0), the connection, scans, remain-on-channel, the keys; and
  the capabilities given to the 802.11 layer (the channels of mt76's
  bands, the legacy rates in mt76_rates' order, the HT, VHT and HE
  elements as mt7921 sets them up).
}
unit MediatekWireless.Adapter;

{$mode objfpc}
{$pointermath on}

interface

uses
  Kernel.Events,
  Kernel.SpinLock,
  Wireless.Definitions,
  Wireless.Adapters,
  Wireless.Devices,
  MediatekWireless.Commands,
  MediatekWireless.HighEfficiency,
  MediatekWireless.PowerTables,
  MediatekWireless.BlockAckCommands,
  MediatekWireless.Reorder,
  MediatekWireless.Device;

const
  GlobalWlanIndex = 0;
  AccessPointWlanIndex = 1;
  BssWlanIndex = 19;
  BssIndex = 0;
  OwnMacIndex = 0;
  WtblSize = 20;
  ScratchBytes = 16384;

  { mt7921.stage: stop after this stage (hardware bisecting). }
  StageProbe = 1;
  StageDma = 2;
  StagePatch = 3;
  StageRam = 4;
  StageInitialized = 5;
  StageFull = 99;

  BlockAckQueueSize = 8;
  { An access point's clients: WTBL entries 2-17. }
  MaximumClients = 16;
  FirstClientWlanIndex = 2;

type
  { A block-ack action frame from the access point, for the worker. }
  TBlockAckEvent = record
    Delete: Boolean;
    Request: TAddBlockAckRequest;
  end;

  TMediatekClient = record
    Used: Boolean;
    HasKey: Boolean;
    WlanIndex: Word;
    Address: TWirelessAddress;
  end;

  PMediatekAdapter = ^TMediatekAdapter;
  TMediatekAdapter = record
    Device: TMediatekDevice;
    Wireless: PWirelessDevice;
    Name: PChar;
    Address: TWirelessAddress;
    Capabilities: TWirelessCapabilities;
    Nic: TNicCapabilities;
    AntennaMask: Byte;
    Stage: Integer;
    NoHt: Boolean;
    NoVht: Boolean;
    NoHe: Boolean;
    { Our HE capabilities (when offered). }
    OwnHe: THeCapabilities;
    PowerSaveAllowed: Boolean;
    { mt792x's runtime power management (MediatekWireless.PowerManagement). }
    RuntimePowerManagement: Boolean;
    { Suspend to RAM (MediatekWireless.Suspend). }
    Suspended: Boolean;
    WakeArmed: Boolean;
    FirmwareLog: Boolean;

    PatchData: PByte;
    PatchSize: QWord;
    RamData: PByte;
    RamSize: QWord;
    Running: Boolean;
    Failed: Boolean;
    FirmwareVersion: array[0..31] of Char;

    { The country (MediatekWireless.Country): the CLC tables (pointing
      into the RAM code, which is kept), the UNII bands the firmware
      allowed, what was sent. }
    Clc: TClcTables;
    ClcChannelConfig: Byte;
    CountrySent: Boolean;
    Country: array[0..1] of Char;
    PowerType: Byte;

    { The connection. }
    Joined: Boolean;
    Associated: Boolean;
    Bssid: TWirelessAddress;
    Channel: TMediatekChannel;
    BasicRateIndex: Integer;
    BasicRates: LongWord;
    SupportedRates: LongWord;
    ManagementProtection: Boolean;
    PairwiseKey: Boolean;
    HaveCcmpKey: Boolean;
    CcmpKey: array[0..15] of Byte;
    CcmpKeyIndex: Byte;
    PowerSave: Boolean;
    LastSignal: LongInt;
    TokensExhausted: Boolean;

    { The mode (WirelessMode*) and, as an access point or group owner,
      the BSS and its clients (MediatekWireless.AccessPoint). }
    Mode: LongWord;
    ApActive: Boolean;
    ApStarting: Boolean;
    ApGroupKey: Boolean;
    ApBeaconInterval: Word;
    ApDtimPeriod: Byte;
    Clients: array[0..MaximumClients - 1] of TMediatekClient;

    { Scans. }
    ScanRunning: Boolean;
    ScanSequence: Byte;

    { Remain-on-channel (mt7921_set_roc). }
    RocToken: Byte;
    RocActive: Boolean;
    RocGranted: Boolean;
    RocUntil: QWord;
    RocRequested: QWord;
    RocKind: Byte;
    RocDone: TEvent;

    { The worker thread (MediatekWireless.Worker). }
    WorkerStarted: Boolean;
    WorkEvent: TEvent;
    WorkPending: PtrUInt;
    { A driver's stop: the worker ends at WorkerStopping and says so with
      WorkerEnded, as the kernel's; no more firmware asked for or
      bring-up started at Stopping, and BringUpEnded is signalled when
      the firmware's answers and the bring-up after them are done. }
    WorkerStopping: Boolean;
    WorkerEnded: TEvent;
    Stopping: Boolean;
    BringUpEnded: TEvent;

    { The chip's reset (MediatekWireless.Reset, mt7921_mac_reset_work):
      the device node and its 'chip' health reporter, whose recovery is
      the reset; FullReset while one runs (hw_full_reset), Resets done. }
    Node: Pointer;
    ChipReporter: Pointer;
    FullReset: Boolean;
    Resets: LongWord;

    { Block-ack sessions (MediatekWireless.BlockAck): the reorder state
      per TID, its frames, and the action frames waiting for the worker,
      under ReorderLock. }
    ReorderLock: TSpinLock;
    Reorder: array[0..7] of TMediatekReorderTid;
    ReorderPool: PMediatekReorderPool;
    BlockAckQueue: array[0..BlockAckQueueSize - 1] of TBlockAckEvent;
    BlockAckCount: Integer;
    { mac80211's unexpected_agg: one DELBA for a TID without a session. }
    UnexpectedBlockAck: TUnexpectedBlockAck;
    { sta->last_seq_ctrl of the access point (IEEE80211_NUM_TIDS + 1):
      mac80211's ieee80211_rx_h_check_dup for frames outside a session. }
    LastSequenceControl: array[0..16] of Word;
    { Frames are built here by the worker. }
    WorkerFrame: array[0..63] of Byte;

    { The receive path's buffer for frames given back with their
      security header (under the device's service lock). }
    Scratch: PByte;
    { Commands are built here (under the wireless lock or the bring-up). }
    CommandBuffer: array[0..2047] of Byte;
  end;

{ The capabilities before the NIC capability answer, then with it. }
procedure FillAdapterCapabilities(Adapter: PMediatekAdapter);
{ A channel by frequency and width (MHz) and centre (MHz, 0: the
  channel itself). }
function MediatekChannelOf(Frequency, Width, Center: LongWord): TMediatekChannel;

implementation

uses
  IntelWireless.Bytes,
  MediatekWireless.Messages;

const
  Channels24: array[0..12] of Byte = (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13);
  Channels5: array[0..27] of Byte = (36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120, 124, 128,
    132, 136, 140, 144, 149, 153, 157, 161, 165, 169, 173, 177);
  Rates24: array[0..11] of Byte = (2, 4, 11, 22, 12, 18, 24, 36, 48, 72, 96, 108);
  Rates5: array[0..7] of Byte = (12, 18, 24, 36, 48, 72, 96, 108);

function MediatekChannelOf(Frequency, Width, Center: LongWord): TMediatekChannel;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Channel := FrequencyToChannel(Frequency);
  case FrequencyBand(Frequency) of
    Band24Gigahertz: Result.Band := 1;
    Band6Gigahertz: Result.Band := 3;
  else
    Result.Band := 2;
  end;
  if Center = 0 then
    Center := Frequency;
  Result.CenterChannel := FrequencyToChannel(Center);
  case Width of
    40: Result.Width := CommandWidth40;
    80: Result.Width := CommandWidth80;
    160: Result.Width := CommandWidth160;
  else
    Result.Width := CommandWidth20;
    Result.CenterChannel := Result.Channel;
  end;
end;

procedure AddBand(var Band: TWirelessBand; const Channels: array of Byte; Kind: LongWord; const Rates: array of Byte);
var
  Index: Integer;
  Channel: Byte;
begin
  Band.ChannelCount := 0;
  for Index := 0 to High(Channels) do
  begin
    if Band.ChannelCount >= MaximumBandChannels then
      Break;
    Channel := Channels[Index];
    Band.Frequencies[Band.ChannelCount] := ChannelToFrequency(Channel, Kind);
    Band.ChannelFlags[Band.ChannelCount] := 0;
    if (Kind = Band5Gigahertz) and (((Channel >= 52) and (Channel <= 64)) or ((Channel >= 100) and (Channel <= 144))) then
      Band.ChannelFlags[Band.ChannelCount] := BandChannelDfs or BandChannelPassive;
    if Kind = Band6Gigahertz then
      Band.ChannelFlags[Band.ChannelCount] := BandChannelPassive;
    Inc(Band.ChannelCount);
  end;
  Band.RateCount := Length(Rates);
  for Index := 0 to High(Rates) do
    Band.Rates[Index] := Rates[Index];
end;

procedure FillAdapterCapabilities(Adapter: PMediatekAdapter);
var
  Caps: ^TWirelessCapabilities;
  Channels6: array[0..58] of Byte;
  Index: Integer;
  Streams: Byte;
  HtInfo: Word;
  VhtInfo: LongWord;
  McsMap: Word;
begin
  Caps := @Adapter^.Capabilities;
  FillChar(Caps^, SizeOf(Caps^), 0);
  Streams := Adapter^.Nic.Streams;
  if (Streams < 1) or (Streams > 2) then
    Streams := 2;
  Adapter^.AntennaMask := (1 shl Streams) - 1;
  { The software checks BIP and packet numbers (the frames come back
    with their CCMP header restored); the firmware reports beacon loss
    once the beacon filter is on. }
  Caps^.Flags := CapabilityProtectedManagement or CapabilitySae or CapabilityReportsBeaconLoss or
    CapabilityScanWhileAssociated;
  Caps^.Ciphers := (1 shl 4) or (1 shl 6) or (1 shl 8) or (1 shl 9) or (1 shl 10);
  Caps^.MaximumScanSsids := 4;
  if not Adapter^.Nic.HasPhy or Adapter^.Nic.Has2Ghz then
    AddBand(Caps^.Bands[0], Channels24, Band24Gigahertz, Rates24);
  if not Adapter^.Nic.HasPhy or Adapter^.Nic.Has5Ghz then
    AddBand(Caps^.Bands[1], Channels5, Band5Gigahertz, Rates5);
  if Adapter^.Nic.Has6Ghz then
  begin
    for Index := 0 to High(Channels6) do
      Channels6[Index] := 1 + Index * 4;
    AddBand(Caps^.Bands[2], Channels6, Band6Gigahertz, Rates5);
  end;
  if not Adapter^.NoHt then
  begin
    { mt76_init_stream_cap with mt7921's additions: LDPC, 20/40, SM
      power save off, SGI 20/40, TX STBC (two streams), RX STBC 1,
      7935-byte A-MSDU; A-MPDU 64 KiB. }
    HtInfo := $0001 or $0002 or $000C or $0020 or $0040 or $0100 or $0800;
    if Streams > 1 then
      HtInfo := HtInfo or $0080;
    Caps^.Flags := Caps^.Flags or CapabilityHighThroughput;
    Caps^.HtCapabilitiesLength := 28;
    Caps^.HtCapabilities[0] := 45;
    Caps^.HtCapabilities[1] := 26;
    PutWord(@Caps^.HtCapabilities[0], 2, HtInfo);
    Caps^.HtCapabilities[4] := $03;
    Caps^.HtCapabilities[5] := $FF;
    if Streams > 1 then
      Caps^.HtCapabilities[6] := $FF;
    Caps^.HtCapabilities[17] := $01;
  end;
  if not Adapter^.NoVht and not Adapter^.NoHt then
  begin
    { 11454-byte MPDUs, RX LDPC, SGI 80, TX STBC, RX STBC 1, SU and MU
      beamformee with 4 STS, A-MPDU exponent 7, the antenna patterns
      constant (mt76_init_stream_cap); the MT7922 adds 160 MHz. }
    VhtInfo := $00000002 or $10 or $20 or $100 or $1000 or $80000 or (3 shl 13) or (7 shl 23) or $10000000 or
      $20000000;
    if Streams > 1 then
      VhtInfo := VhtInfo or $80;
    if Adapter^.Device.Model^.Chip = 2 then
      VhtInfo := VhtInfo or $04 or $40;
    if Streams > 1 then
      McsMap := $FFFA
    else
      McsMap := $FFFE;
    Caps^.Flags := Caps^.Flags or CapabilityVeryHighThroughput;
    Caps^.VhtCapabilitiesLength := 14;
    Caps^.VhtCapabilities[0] := 191;
    Caps^.VhtCapabilities[1] := 12;
    PutLong(@Caps^.VhtCapabilities[0], 2, VhtInfo);
    PutWord(@Caps^.VhtCapabilities[0], 6, McsMap);
    PutWord(@Caps^.VhtCapabilities[0], 10, McsMap);
  end;
  FillChar(Adapter^.OwnHe, SizeOf(Adapter^.OwnHe), 0);
  if Adapter^.Nic.HasHe and not Adapter^.NoHe and not Adapter^.NoHt then
  begin
    { mt7921_set_stream_he_caps. }
    Adapter^.OwnHe := OwnHeCapabilities(Adapter^.Device.Model^.Chip, Streams);
    Caps^.Flags := Caps^.Flags or CapabilityHighEfficiency;
    Caps^.HeCapabilitiesLength := BuildOwnHeCapabilities(@Caps^.HeCapabilities[0], Adapter^.Device.Model^.Chip,
      Streams);
    { From the 5 GHz band's HT and VHT capabilities: density 0, the
      A-MPDU exponent 7, 11454-byte MPDUs, the antenna patterns. }
    if Adapter^.Nic.Has6Ghz then
      Caps^.He6GhzCapabilitiesLength := BuildOwnHe6GhzCapabilities(@Caps^.He6GhzCapabilities[0], 0,
        $00000002 or (7 shl 23) or $10000000 or $20000000);
  end;
  Move(Adapter^.FirmwareVersion[0], Caps^.FirmwareVersion[0], SizeOf(Caps^.FirmwareVersion));
end;

end.
