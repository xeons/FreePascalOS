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
  A radio of ath11k as mac.c and reg.c drive it, up to scanning (Linux
  7.3.7): the channels ath11k_mac_setup_channels_rates gives each band,
  the regulatory rules of WMI_REG_CHAN_LIST_CC(_EXT)_EVENTID applied to
  them as cfg80211's handle_channel does for a 20 MHz channel,
  ath11k_mac_op_start's pdev parameters, ath11k_reg_update_chan_list,
  ath11k_mac_op_add_interface for a station, ath11k_mac_op_hw_scan with
  ath11k_start_scan, ath11k_scan_stop, ath11k_scan_abort and the scan
  timeout, and the WMI events that drive them (ath11k_scan_event and its
  state machine, ath11k_mgmt_rx_event into frames for the wireless layer).

  Pure: the WMI commands go through Wmi, waits through Platform.Pump (the
  driver's thread services the interrupt there, and events come back into
  Ath11kMacHandleEvent from inside it), the frames and the scan's end
  through Platform.
}
unit QualcommWireless.Mac;

{$mode objfpc}
{$pointermath on}

interface

uses
  Wireless.Adapters,
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Wmi,
  QualcommWireless.WmiCommands,
  QualcommWireless.WmiPeerCommands,
  QualcommWireless.WmiEvents;

{$I QualcommWireless.MacTables.inc}

const
  { enum ath11k_scan_state. }
  Ath11kScanIdle = 0;
  Ath11kScanStarting = 1;
  Ath11kScanRunning = 2;
  Ath11kScanAborting = 3;
  { Indexes of TAth11kMac.Channels' bands (enum nl80211_band). }
  Ath11kBand2Ghz = 0;
  Ath11kBand5Ghz = 1;
  Ath11kBand6Ghz = 2;
  Ath11kMacMaximumChannels = Length(Ath11kChannels2Ghz) + Length(Ath11kChannels5Ghz) + Length(Ath11kChannels6Ghz);
  { ath11k_start_scan: 1 s for the started event; 5 s with the 11d
    offload service, 5 more with 6 GHz. }
  Ath11kScanStartedMilliseconds = 1000;
  Ath11kScanStarted11dMilliseconds = 5000;
  { ath11k_scan_stop: 3 s for the completed event. }
  Ath11kScanCompletedMilliseconds = 3000;
  { wiphy->rts_threshold's default, (u32)-1. }
  Ath11kRtsThresholdOff = $FFFFFFFF;
  { The CCMP MIC of a robust management frame the firmware leaves in
    place (mac80211 strips the key's MIC from frames flagged decrypted
    without RX_FLAG_MMIC_STRIPPED). }
  Ath11kManagementMicBytes = 8;

type
  TAth11kMacFrame = procedure(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
  TAth11kMacScanFinished = procedure(Context: Pointer; Aborted: Boolean);
  TAth11kMacReport = procedure(Context: Pointer; Text: PChar; Value: Int64);
  TAth11kMacPump = procedure(Context: Pointer; Milliseconds: LongWord);
  TAth11kMacMilliseconds = function(Context: Pointer): QWord;
  { ath11k_dp_tx_htt_h2t_ppdu_stats_req (HTT_PPDU_STATS_TAG_DEFAULT) and
    ath11k_mac_config_mon_status_default: the data path's parts of
    ath11k_mac_op_start (nil: not done, and said so). }
  TAth11kMacDataPathStep = function(Context: Pointer): Integer;
  { get_random_bytes. }
  TAth11kMacRandom = function(Context: Pointer): LongWord;

  TAth11kMacPlatform = record
    Context: Pointer;
    FrameReceived: TAth11kMacFrame;
    ScanFinished: TAth11kMacScanFinished;
    Report: TAth11kMacReport;
    Pump: TAth11kMacPump;
    Milliseconds: TAth11kMacMilliseconds;
    PpduStatsRequest: TAth11kMacDataPathStep;
    MonitorStatusDefault: TAth11kMacDataPathStep;
    Random: TAth11kMacRandom;
  end;

  { struct ieee80211_channel as ath11k and cfg80211 leave it. }
  TAth11kMacChannel = record
    Frequency: Word;
    Band: Byte;
    Disabled: Boolean;
    NoInitiatingRadiation: Boolean;
    Radar: Boolean;
    NoOfdm: Boolean;
    No40Mhz, No80Mhz, No160Mhz: Boolean;
    { dBm. }
    MaximumPower: LongInt;
    MaximumRegulatoryPower: LongInt;
    MaximumAntennaGain: LongInt;
  end;

  TAth11kMac = record
    Platform: TAth11kMacPlatform;
    Wmi: PAth11kWmi;
    Radio: Integer;
    PdevId: LongWord;
    SupportedBands: LongWord;
    SinglePdevOnly: Boolean;
    IdlePowerSave: Boolean;
    CurrentCountrySupport: Boolean;
    Address: array[0..5] of Byte;
    TransmitChainMask, ReceiveChainMask: LongWord;
    TransmitChains, ReceiveChains: LongWord;
    Supports6Ghz: Boolean;
    BandPresent: array[0..2] of Boolean;
    ChannelCount: Integer;
    Channels: array[0..Ath11kMacMaximumChannels - 1] of TAth11kMacChannel;
    { The regulatory rules last received (reg_info_store). }
    RegulatoryValid: Boolean;
    Regulatory: TAth11kRegulatoryInfo;
    Started: Boolean;
    { The station's vdev (-1: none). }
    VdevId: LongInt;
    { ar->scan. }
    ScanState: Integer;
    ScanVdevId: LongInt;
    ScanStarted: Boolean;
    ScanCompleted: Boolean;
    { ar->scan.timeout's deadline (0: not armed). }
    ScanDeadline: QWord;
    { ar->scan_channel's frequency (0: none). }
    ScanChannel: LongWord;
    ParseTable: array[0..WmiTagMax - 1] of Pointer;
    { A regulatory event's rules as they are read, and a scan's command
      as it is built (no heap here). }
    IncomingRegulatory: TAth11kRegulatoryInfo;
    ScanCommand: TAth11kScanRequest;
  end;
  PAth11kMac = ^TAth11kMac;

{ ath11k_mac_allocate and ath11k_mac_setup_channels_rates for Radio: the
  channels each band has, the chains, no vdev, the scan idle. }
procedure Ath11kMacInitialize(var Mac: TAth11kMac; const Platform: TAth11kMacPlatform; Wmi: PAth11kWmi;
  Radio: Integer; SinglePdevOnly, IdlePowerSave, CurrentCountrySupport: Boolean);
{ The rules of a regulatory channel list event on the channels
  (ath11k_reg_build_regd's rules as cfg80211's handle_channel takes them). }
procedure Ath11kMacApplyRegulatory(var Mac: TAth11kMac; const Info: TAth11kRegulatoryInfo);
{ What the wireless layer is told: the enabled channels and rates of each
  band. }
procedure Ath11kMacCapabilities(var Mac: TAth11kMac; out Capabilities: TWirelessCapabilities);
{ ath11k_mac_op_start. }
function Ath11kMacStart(var Mac: TAth11kMac): Integer;
{ ath11k_reg_update_chan_list (wait false). }
function Ath11kMacUpdateChannelList(var Mac: TAth11kMac): Integer;
{ ath11k_mac_op_add_interface for a station at the radio's address. }
function Ath11kMacAddStation(var Mac: TAth11kMac): Integer;
{ ath11k_mac_op_hw_scan; True when the firmware said it started. }
function Ath11kMacStartScan(var Mac: TAth11kMac; const Request: TWirelessScanRequest): Boolean;
{ ath11k_mac_op_cancel_hw_scan. }
procedure Ath11kMacCancelScan(var Mac: TAth11kMac);
{ The timers: ath11k_scan_timeout_work once the scan's time is up. }
procedure Ath11kMacPoll(var Mac: TAth11kMac);
{ The station events of ath11k_wmi_tlv_op_rx; False: not one of them. }
function Ath11kMacHandleEvent(var Mac: TAth11kMac; Id: LongWord; Data: PByte; Length: LongWord): Boolean;
{ ath11k_mac_bitrate_to_idx's rate of Band: the index of Bitrate (100
  kbit/s) in the band's rates, 0 if none. }
function Ath11kMacBitrateIndex(Band: Integer; Bitrate: LongWord): Integer;

implementation

uses
  Runtime.Memory;

const
  IeeeFrameControlProtected = $4000;
  IeeeFrameTypeMask = $000C;
  IeeeFrameSubtypeMask = $00F0;
  IeeeFrameTypeManagement = $0000;
  IeeeSubtypeAction = $00D0;
  IeeeSubtypeDisassociation = $00A0;
  IeeeSubtypeDeauthentication = $00C0;
  { ieee80211_is_robust_mgmt_frame's action categories that are not
    robust (Public, HT, Unprotected WNM, Self-Protected, Unprotected DMG,
    Vendor-specific; FST and Protected Dual of Public Action are robust). }
  CategoryPublic = 4;
  CategoryHt = 7;
  CategoryUnprotectedWnm = 11;
  CategorySelfProtected = 15;
  CategoryUnprotectedDmg = 20;
  CategoryVendorSpecific = 127;

procedure Say(var Mac: TAth11kMac; Text: PChar; Value: Int64);
begin
  if Assigned(Mac.Platform.Report) then
    Mac.Platform.Report(Mac.Platform.Context, Text, Value);
end;

function Now(var Mac: TAth11kMac): QWord;
begin
  Result := 0;
  if Assigned(Mac.Platform.Milliseconds) then
    Result := Mac.Platform.Milliseconds(Mac.Platform.Context);
end;

function Random(var Mac: TAth11kMac): LongWord;
begin
  Result := 0;
  if Assigned(Mac.Platform.Random) then
    Result := Mac.Platform.Random(Mac.Platform.Context);
end;

function ChainCount(Mask: LongWord): LongWord;
begin
  Result := 0;
  while Mask <> 0 do
  begin
    Inc(Result, Mask and 1);
    Mask := Mask shr 1;
  end;
end;

procedure AddBand(var Mac: TAth11kMac; Band: Integer; const Frequencies: array of Word; Power, Gain: LongInt;
  LowFrequency, HighFrequency: LongWord);
var
  Index: Integer;
begin
  Mac.BandPresent[Band] := True;
  for Index := 0 to High(Frequencies) do
  begin
    ZeroMemory(@Mac.Channels[Mac.ChannelCount], SizeOf(TAth11kMacChannel));
    Mac.Channels[Mac.ChannelCount].Frequency := Frequencies[Index];
    Mac.Channels[Mac.ChannelCount].Band := Band;
    Mac.Channels[Mac.ChannelCount].MaximumPower := Power;
    Mac.Channels[Mac.ChannelCount].MaximumRegulatoryPower := Power;
    Mac.Channels[Mac.ChannelCount].MaximumAntennaGain := Gain;
    { ath11k_mac_update_ch_list: outside the phy's range, disabled. }
    if (LowFrequency <> 0) and (HighFrequency <> 0) and
      ((Frequencies[Index] < LowFrequency) or (Frequencies[Index] > HighFrequency)) then
      Mac.Channels[Mac.ChannelCount].Disabled := True;
    Inc(Mac.ChannelCount);
  end;
end;

{ ath11k_get_phy_id. }
function PhyOfBand(var Mac: TAth11kMac; BandCapability: LongWord): LongWord;
begin
  if (BandCapability and WmiHostWlan2gCap) <> 0 then
    Result := Mac.Wmi^.Pdevs[Mac.Radio].Bands[Ath11kBand2Ghz].PhyId
  else
    Result := Mac.Wmi^.Pdevs[Mac.Radio].Bands[Ath11kBand5Ghz].PhyId;
  if Result >= MaxRadios then
    Result := 0;
end;

procedure Ath11kMacInitialize(var Mac: TAth11kMac; const Platform: TAth11kMacPlatform; Wmi: PAth11kWmi;
  Radio: Integer; SinglePdevOnly, IdlePowerSave, CurrentCountrySupport: Boolean);
var
  Pdev: ^TAth11kPdevCapabilities;
  Capability, Range: PAth11kHalRegCapabilitiesExt;
begin
  ZeroMemory(@Mac, SizeOf(Mac));
  Mac.Platform := Platform;
  Mac.Wmi := Wmi;
  Mac.Radio := Radio;
  Mac.SinglePdevOnly := SinglePdevOnly;
  Mac.IdlePowerSave := IdlePowerSave;
  Mac.CurrentCountrySupport := CurrentCountrySupport;
  Mac.VdevId := -1;
  Mac.ScanVdevId := -1;
  Mac.ScanState := Ath11kScanIdle;
  Pdev := @Wmi^.Pdevs[Radio];
  Mac.PdevId := Pdev^.PdevId;
  Mac.SupportedBands := Pdev^.SupportedBands;
  if Wmi^.PdevsMacAddressValid then
    MoveMemory(@Mac.Address[0], @Pdev^.MacAddress[0], 6)
  else
    MoveMemory(@Mac.Address[0], @Wmi^.MacAddress[0], 6);
  { ath11k_mac_register: cfg_tx_chainmask from the pdev's capabilities. }
  Mac.TransmitChainMask := Pdev^.TransmitChainMask;
  Mac.ReceiveChainMask := Pdev^.ReceiveChainMask;
  Mac.TransmitChains := ChainCount(Mac.TransmitChainMask);
  Mac.ReceiveChains := ChainCount(Mac.ReceiveChainMask);
  Capability := @Wmi^.HalRegisterCapabilities[Radio];
  if (Mac.SupportedBands and WmiHostWlan2gCap) <> 0 then
  begin
    Range := Capability;
    if SinglePdevOnly then
      Range := @Wmi^.HalRegisterCapabilities[PhyOfBand(Mac, WmiHostWlan2gCap)];
    AddBand(Mac, Ath11kBand2Ghz, Ath11kChannels2Ghz, Ath11kChan2GMaximumPower, Ath11kChan2GAntennaGain,
      Range^.Low2ghzChan, Range^.High2ghzChan);
  end;
  if (Mac.SupportedBands and WmiHostWlan5gCap) <> 0 then
  begin
    Range := Capability;
    if SinglePdevOnly then
      Range := @Wmi^.HalRegisterCapabilities[PhyOfBand(Mac, WmiHostWlan5gCap)];
    if Capability^.Low5ghzChan < Ath11kMin6gFreq then
      AddBand(Mac, Ath11kBand5Ghz, Ath11kChannels5Ghz, Ath11kChan5GMaximumPower, Ath11kChan5GAntennaGain,
        Range^.Low5ghzChan, Range^.High5ghzChan);
    if Capability^.High5ghzChan >= Ath11kMin6gFreq then
    begin
      Mac.Supports6Ghz := True;
      AddBand(Mac, Ath11kBand6Ghz, Ath11kChannels6Ghz, Ath11kChan6GMaximumPower, Ath11kChan6GAntennaGain,
        Range^.Low5ghzChan, Range^.High5ghzChan);
    end;
  end;
end;

{ freq_reg_info for 20 MHz: the first rule the whole channel fits in. }
function FindRule(Rules: PCurRegRule; Count: LongWord; Frequency: LongWord): PCurRegRule;
var
  Index: LongWord;
begin
  Result := nil;
  Index := 0;
  while Index < Count do
  begin
    if (Rules[Index].StartFreq + 10 <= Frequency) and (Frequency + 10 <= Rules[Index].EndFreq) then
      Exit(@Rules[Index]);
    Inc(Index);
  end;
end;

procedure Ath11kMacApplyRegulatory(var Mac: TAth11kMac; const Info: TAth11kRegulatoryInfo);
var
  Index: Integer;
  Channel: ^TAth11kMacChannel;
  Rule: PCurRegRule;
  MaximumBandwidth: LongWord;
  Original: LongInt;
  ApType: Integer;
  Rules6Ghz: PCurRegRule;
  Count6Ghz, Bandwidth6Ghz: LongWord;
begin
  Mac.Regulatory := Info;
  Mac.RegulatoryValid := True;
  { ath11k_reg_build_regd for a station: the 6 GHz rules of the default
    client of the AP type (IEEE80211_REG_UNSET_AP gives
    WMI_REG_MAX_AP_TYPE, taken as the indoor AP), the indoor AP's if it
    has none. }
  Rules6Ghz := nil;
  Count6Ghz := 0;
  Bandwidth6Ghz := 0;
  if Info.IsExtended then
  begin
    ApType := WmiRegIndoorAp;
    Count6Ghz := Info.Rule6GhzClientCount[ApType, WmiRegDefaultClient];
    Rules6Ghz := @Info.Rules6GhzClient[ApType, WmiRegDefaultClient][0];
    Bandwidth6Ghz := Info.MaximumBandwidth6GhzClient[ApType, WmiRegDefaultClient];
  end;
  for Index := 0 to Mac.ChannelCount - 1 do
  begin
    Channel := @Mac.Channels[Index];
    case Channel^.Band of
      Ath11kBand2Ghz:
        begin
          Rule := FindRule(@Info.Rules2Ghz[0], Info.Rule2GhzCount, Channel^.Frequency);
          MaximumBandwidth := Info.MaximumBandwidth2Ghz;
          Original := Ath11kChan2GMaximumPower;
        end;
      Ath11kBand5Ghz:
        begin
          Rule := FindRule(@Info.Rules5Ghz[0], Info.Rule5GhzCount, Channel^.Frequency);
          MaximumBandwidth := Info.MaximumBandwidth5Ghz;
          Original := Ath11kChan5GMaximumPower;
        end;
    else
      begin
        Rule := FindRule(Rules6Ghz, Count6Ghz, Channel^.Frequency);
        MaximumBandwidth := Bandwidth6Ghz;
        Original := Ath11kChan6GMaximumPower;
      end;
    end;
    { The flags of the band's limits stay (ath11k_mac_update_ch_list);
      no rule: disabled. }
    if Rule = nil then
    begin
      Channel^.Disabled := True;
      Continue;
    end;
    if Channel^.Disabled then
      Continue;
    { min_t(u16, reg_rule->max_bw, max_bw_<band>). }
    if Rule^.MaxBw < MaximumBandwidth then
      MaximumBandwidth := Rule^.MaxBw;
    Channel^.NoInitiatingRadiation := (Rule^.Flags and RegulatoryChanNoIr) <> 0;
    Channel^.Radar := (Rule^.Flags and RegulatoryChanRadar) <> 0;
    Channel^.NoOfdm := (Rule^.Flags and RegulatoryChanNoOfdm) <> 0;
    Channel^.No40Mhz := ((Rule^.Flags and RegulatoryChanNoHt40) <> 0) or (MaximumBandwidth < 40);
    Channel^.No80Mhz := ((Rule^.Flags and RegulatoryChanNo80mhz) <> 0) or (MaximumBandwidth < 80);
    Channel^.No160Mhz := ((Rule^.Flags and RegulatoryChanNo160mhz) <> 0) or (MaximumBandwidth < 160);
    { handle_channel_single_rule: the power the rule allows, no more than
      the table's; the antenna gain no more than the table's (0). }
    Channel^.MaximumRegulatoryPower := Rule^.RegPower;
    Channel^.MaximumPower := Rule^.RegPower;
    if Original < Channel^.MaximumPower then
      Channel^.MaximumPower := Original;
    Channel^.MaximumAntennaGain := 0;
    if Rule^.AntGain < Channel^.MaximumAntennaGain then
      Channel^.MaximumAntennaGain := Rule^.AntGain;
  end;
end;

procedure Ath11kMacCapabilities(var Mac: TAth11kMac; out Capabilities: TWirelessCapabilities);
var
  Index, Band, Position, Rate, First: Integer;
  Flags: Byte;
begin
  ZeroMemory(@Capabilities, SizeOf(Capabilities));
  Capabilities.MaximumScanSsids := WlanScanParamsMaxSsid;
  if Capabilities.MaximumScanSsids > MaximumScanSsids then
    Capabilities.MaximumScanSsids := MaximumScanSsids;
  Capabilities.Flags := CapabilityReportsBeaconLoss or CapabilityScanWhileAssociated;
  for Index := 0 to Mac.ChannelCount - 1 do
  begin
    if Mac.Channels[Index].Disabled then
      Continue;
    Band := Mac.Channels[Index].Band;
    Position := Capabilities.Bands[Band].ChannelCount;
    if Position >= MaximumBandChannels then
      Continue;
    Flags := 0;
    if Mac.Channels[Index].NoInitiatingRadiation then
      Flags := Flags or BandChannelPassive;
    if Mac.Channels[Index].Radar then
      Flags := Flags or BandChannelDfs or BandChannelPassive;
    if Mac.Channels[Index].No40Mhz then
      Flags := Flags or BandChannelNo40;
    if Mac.Channels[Index].No80Mhz then
      Flags := Flags or BandChannelNo80;
    if Mac.Channels[Index].No160Mhz then
      Flags := Flags or BandChannelNo160;
    Capabilities.Bands[Band].Frequencies[Position] := Mac.Channels[Index].Frequency;
    Capabilities.Bands[Band].ChannelFlags[Position] := Flags;
    Capabilities.Bands[Band].ChannelCount := Position + 1;
  end;
  for Band := 0 to 2 do
  begin
    if not Mac.BandPresent[Band] then
      Continue;
    First := 0;
    if Band <> Ath11kBand2Ghz then
      First := Ath11kARatesFirst;
    for Rate := First to High(Ath11kLegacyRates) do
    begin
      { 100 kbit/s into 500 kbit/s (5.5 Mbit/s: 11). }
      Capabilities.Bands[Band].Rates[Capabilities.Bands[Band].RateCount] := Ath11kLegacyRates[Rate] div 5;
      Inc(Capabilities.Bands[Band].RateCount);
    end;
  end;
end;

function SetPdev(var Mac: TAth11kMac; Parameter, Value: LongWord; What: PChar): Integer;
begin
  Result := Ath11kWmiPdevSetParam(Mac.Wmi^, Mac.Radio, Parameter, Value, Byte(Mac.PdevId));
  if Result <> 0 then
    Say(Mac, What, Result);
end;

function Ath11kMacStart(var Mac: TAth11kMac): Integer;
var
  Seeds4: array[0..4] of LongWord;
  Seeds6: array[0..10] of LongWord;
  Index: Integer;
begin
  if Mac.Started then
  begin
    Say(Mac, 'start refused: the radio is already on: ', -22);
    Exit(-22);
  end;
  Result := SetPdev(Mac, WmiPdevParamPmfQos, 1, 'failed to enable PMF QOS: ');
  if Result <> 0 then
    Exit;
  Result := SetPdev(Mac, WmiPdevParamDynamicBw, 1, 'failed to enable dynamic bw: ');
  if Result <> 0 then
    Exit;
  if Ath11kWmiServiceEnabled(Mac.Wmi^, WmiTlvServiceSpoofMacSupport) then
  begin
    Result := Ath11kWmiScanProbeRequestOui(Mac.Wmi^, Mac.Radio, Mac.Address);
    if Result <> 0 then
    begin
      Say(Mac, 'failed to set prob req oui: ', Result);
      Exit;
    end;
  end;
  Result := SetPdev(Mac, WmiPdevParamArpAcOverride, 0, 'failed to set ac override for ARP: ');
  if Result <> 0 then
    Exit;
  Result := Ath11kWmiDfsPhyErrorOffloadEnable(Mac.Wmi^, Mac.Radio, Mac.PdevId);
  if Result <> 0 then
  begin
    Say(Mac, 'failed to offload radar detection: ', Result);
    Exit;
  end;
  if Assigned(Mac.Platform.PpduStatsRequest) then
  begin
    Result := Mac.Platform.PpduStatsRequest(Mac.Platform.Context);
    if Result <> 0 then
    begin
      Say(Mac, 'failed to req ppdu stats: ', Result);
      Exit;
    end;
  end
  else
    Say(Mac, 'the PPDU stats request waits for the data path at run time: ', 0);
  Result := SetPdev(Mac, WmiPdevParamMeshMcastEnable, 1, 'failed to enable MESH MCAST ENABLE: ');
  if Result <> 0 then
    Exit;
  { __ath11k_set_antenna with the chains of the capabilities. }
  Result := SetPdev(Mac, WmiPdevParamTxChainMask, Mac.TransmitChainMask, 'failed to set tx-chainmask: ');
  if Result <> 0 then
    Exit;
  Result := SetPdev(Mac, WmiPdevParamRxChainMask, Mac.ReceiveChainMask, 'failed to set rx-chainmask: ');
  if Result <> 0 then
    Exit;
  { ath11k_reg_update_chan_list's result is not checked. }
  Ath11kMacUpdateChannelList(Mac);
  if Assigned(Mac.Platform.MonitorStatusDefault) then
  begin
    Result := Mac.Platform.MonitorStatusDefault(Mac.Platform.Context);
    if Result <> 0 then
    begin
      Say(Mac, 'failed to configure monitor status ring with default rx_filter: ', Result);
      Exit;
    end;
  end
  else
    Say(Mac, 'the monitor status ring''s default filter waits for the data path at run time: ', 0);
  { ath11k_wmi_pdev_lro_cfg with get_random_bytes' seeds (its result is
    not checked). }
  for Index := 0 to High(Seeds4) do
    Seeds4[Index] := Random(Mac);
  for Index := 0 to High(Seeds6) do
    Seeds6[Index] := Random(Mac);
  Ath11kWmiPdevLroConfig(Mac.Wmi^, Mac.Radio, Mac.PdevId, @Seeds4[0], @Seeds6[0]);
  if Mac.IdlePowerSave then
  begin
    Result := SetPdev(Mac, WmiPdevParamIdlePsConfig, 1, 'failed to enable idle ps: ');
    if Result <> 0 then
      Exit;
  end;
  Mac.Started := True;
  Result := 0;
end;

function Ath11kMacUpdateChannelList(var Mac: TAth11kMac): Integer;
var
  Parameters: array[0..Ath11kMacMaximumChannels - 1] of TAth11kChannelParameter;
  Index, Count: Integer;
  Channel: ^TAth11kMacChannel;
begin
  Count := 0;
  for Index := 0 to Mac.ChannelCount - 1 do
  begin
    Channel := @Mac.Channels[Index];
    if Channel^.Disabled then
      Continue;
    ZeroMemory(@Parameters[Count], SizeOf(TAth11kChannelParameter));
    Parameters[Count].AllowHt := True;
    Parameters[Count].AllowVht := True;
    Parameters[Count].AllowHe := True;
    Parameters[Count].DfsSet := Channel^.Radar;
    Parameters[Count].Passive := Channel^.NoInitiatingRadiation or Channel^.Radar;
    Parameters[Count].Mhz := Channel^.Frequency;
    Parameters[Count].CenterFrequency1 := Channel^.Frequency;
    Parameters[Count].MinimumPower := 0;
    Parameters[Count].MaximumPower := ShortInt(Channel^.MaximumPower * 2);
    Parameters[Count].MaximumRegulatoryPower := ShortInt(Channel^.MaximumRegulatoryPower * 2);
    Parameters[Count].AntennaMaximum := Byte(Channel^.MaximumAntennaGain * 2);
    if Channel^.Band = Ath11kBand2Ghz then
      Parameters[Count].PhyMode := Mode11g
    else
      Parameters[Count].PhyMode := Mode11a;
    { cfg80211_channel_is_psc: 6 GHz channel numbers 5, 21, 37 ... }
    if (Channel^.Band = Ath11kBand6Ghz) and ((((Channel^.Frequency - 5950) div 5) mod 16) = 5) then
      Parameters[Count].PscChannel := True;
    Inc(Count);
  end;
  if Count = 0 then
  begin
    Say(Mac, 'channel list refused: no channel is enabled: ', -22);
    Exit(-22);
  end;
  Result := Ath11kWmiScanChannelList(Mac.Wmi^, Mac.Radio, Mac.PdevId, @Parameters[0], Count);
  if Result <> 0 then
    Say(Mac, 'failed to send the scan channel list: ', Result);
end;

function SetStationPowerSave(var Mac: TAth11kMac; Parameter, Value: LongWord; What: PChar): Integer;
begin
  Result := Ath11kWmiSetStationPowerSaveParam(Mac.Wmi^, Mac.Radio, LongWord(Mac.VdevId), Parameter, Value);
  if Result <> 0 then
    Say(Mac, What, Result);
end;

function Ath11kMacAddStation(var Mac: TAth11kMac): Integer;
var
  Chains2Ghz, Chains5Ghz: LongWord;
  Nss: LongWord;
begin
  if Mac.VdevId >= 0 then
  begin
    Say(Mac, 'interface refused: the station''s vdev exists already: ', Mac.VdevId);
    Exit(-16);
  end;
  { __ffs64(ab->free_vdev_map): the first vdev of a radio is 0. }
  Chains2Ghz := 0;
  Chains5Ghz := 0;
  if (Mac.SupportedBands and WmiHostWlan2gCap) <> 0 then
    Chains2Ghz := 1;
  if (Mac.SupportedBands and WmiHostWlan5gCap) <> 0 then
    Chains5Ghz := 1;
  Result := Ath11kWmiVdevCreate(Mac.Wmi^, Mac.Radio, Mac.Address, 0, WmiVdevTypeSta, WmiVdevSubtypeNone,
    Mac.PdevId, 0, 0, Mac.TransmitChains * Chains2Ghz, Mac.ReceiveChains * Chains2Ghz,
    Mac.TransmitChains * Chains5Ghz, Mac.ReceiveChains * Chains5Ghz);
  if Result <> 0 then
  begin
    Say(Mac, 'failed to create WMI vdev 0: ', Result);
    Exit;
  end;
  Mac.VdevId := 0;
  { ath11k_mac_op_update_vif_offload: native Wi-Fi both ways
    (ath11k_frame_mode's default). }
  Result := Ath11kWmiVdevSetParam(Mac.Wmi^, Mac.Radio, 0, WmiVdevParamTxEncapType, Ath11kHwTxrxNativeWifi);
  if Result <> 0 then
    Say(Mac, 'failed to set vdev 0 tx encap mode: ', Result);
  Result := Ath11kWmiVdevSetParam(Mac.Wmi^, Mac.Radio, 0, WmiVdevParamRxDecapType, Ath11kHwTxrxNativeWifi);
  if Result <> 0 then
    Say(Mac, 'failed to set vdev 0 rx decap mode: ', Result);
  Nss := Mac.TransmitChains;
  if Nss = 0 then
    Nss := 1;
  Result := Ath11kWmiVdevSetParam(Mac.Wmi^, Mac.Radio, 0, WmiVdevParamNss, Nss);
  if Result = 0 then
    Result := SetStationPowerSave(Mac, WmiStaPsParamRxWakePolicy, WmiStaPsRxWakePolicyWake,
      'failed to set vdev 0 RX wake policy: ');
  if Result = 0 then
    Result := SetStationPowerSave(Mac, WmiStaPsParamTxWakeThreshold, WmiStaPsTxWakeThresholdAlways,
      'failed to set vdev 0 TX wake threshold: ');
  if Result = 0 then
    Result := SetStationPowerSave(Mac, WmiStaPsParamPspollCount, WmiStaPsPspollCountNoMax,
      'failed to set vdev 0 pspoll count: ');
  if Result = 0 then
  begin
    Result := Ath11kWmiSetPowerSaveMode(Mac.Wmi^, Mac.Radio, 0, WmiStaPsModeDisabled);
    if Result <> 0 then
      Say(Mac, 'failed to disable vdev 0 ps mode: ', Result);
  end;
  if Result <> 0 then
  begin
    Say(Mac, 'the station''s vdev is deleted again: ', Result);
    Ath11kWmiVdevDelete(Mac.Wmi^, Mac.Radio, 0);
    Mac.VdevId := -1;
    Exit;
  end;
  { ath11k_mac_txpower_recalc sends nothing while no transmit power is
    set (bss_conf.txpower INT_MIN); the RTS threshold's result is not
    checked. }
  if Ath11kWmiVdevSetParam(Mac.Wmi^, Mac.Radio, 0, WmiVdevParamRtsThreshold, Ath11kRtsThresholdOff) <> 0 then
    Say(Mac, 'failed to set rts threshold for vdev 0: ', -5);
  Result := 0;
end;

{ __ath11k_mac_scan_finish. }
procedure ScanFinish(var Mac: TAth11kMac);
var
  Aborted: Boolean;
begin
  case Mac.ScanState of
    Ath11kScanRunning, Ath11kScanAborting, Ath11kScanStarting:
      begin
        Aborted := (Mac.ScanState = Ath11kScanAborting) or (Mac.ScanState = Ath11kScanStarting);
        Mac.ScanState := Ath11kScanIdle;
        Mac.ScanChannel := 0;
        Mac.ScanDeadline := 0;
        Mac.ScanCompleted := True;
        if Assigned(Mac.Platform.ScanFinished) then
          Mac.Platform.ScanFinished(Mac.Platform.Context, Aborted);
      end;
  end;
end;

{ Waits up to Milliseconds for Flag, the thread servicing the device. }
function WaitFor(var Mac: TAth11kMac; var Flag: Boolean; Milliseconds: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := Now(Mac) + Milliseconds;
  while not Flag and (Now(Mac) < Deadline) and Assigned(Mac.Platform.Pump) do
    Mac.Platform.Pump(Mac.Platform.Context, 10);
  Result := Flag;
end;

{ ath11k_scan_stop. }
function ScanStop(var Mac: TAth11kMac): Integer;
begin
  Mac.ScanCompleted := False;
  Result := Ath11kWmiStopScan(Mac.Wmi^, Mac.Radio, 0, 0, Mac.PdevId, Ath11kScanId, WlanScanCancelSingle);
  if Result <> 0 then
    Say(Mac, 'failed to stop wmi scan: ', Result)
  else if not WaitFor(Mac, Mac.ScanCompleted, Ath11kScanCompletedMilliseconds) then
  begin
    Say(Mac, 'failed to receive scan abort comple: timed out', -110);
    Result := -110;
  end;
  { The state is cleaned up even if the firmware said nothing. }
  if Mac.ScanState <> Ath11kScanIdle then
    ScanFinish(Mac);
end;

{ ath11k_scan_abort. }
procedure ScanAbort(var Mac: TAth11kMac);
var
  Status: Integer;
begin
  case Mac.ScanState of
    Ath11kScanStarting, Ath11kScanAborting:
      Say(Mac, 'refusing scan abortion due to invalid scan state: ', Mac.ScanState);
    Ath11kScanRunning:
      begin
        Mac.ScanState := Ath11kScanAborting;
        Status := ScanStop(Mac);
        if Status <> 0 then
          Say(Mac, 'failed to abort scan: ', Status);
      end;
  end;
end;

function Ath11kMacStartScan(var Mac: TAth11kMac; const Request: TWirelessScanRequest): Boolean;
var
  Scan: PAth11kScanRequest;
  Index, Status: Integer;
  Timeout, StartedTimeout: LongWord;
begin
  Result := False;
  if not Mac.Started or (Mac.VdevId < 0) then
  begin
    Say(Mac, 'scan refused: the radio is not started or has no station vdev: ', Mac.VdevId);
    Exit;
  end;
  if Mac.ScanState <> Ath11kScanIdle then
  begin
    Say(Mac, 'scan refused: a scan is running (-EBUSY), state ', Mac.ScanState);
    Exit;
  end;
  Scan := @Mac.ScanCommand;
  ZeroMemory(Scan, SizeOf(TAth11kScanRequest));
  Scan^.VdevId := LongWord(Mac.VdevId);
  Scan^.PdevId := Mac.PdevId;
  Scan^.SinglePdevOnly := Mac.SinglePdevOnly;
  for Index := 0 to Request.ChannelCount - 1 do
  begin
    if (Index >= Ath11kScanMaximumChannels) or (Index >= MaximumScanChannels) then
      Break;
    Scan^.Frequencies[Scan^.ChannelCount] := Request.Frequencies[Index];
    Inc(Scan^.ChannelCount);
  end;
  for Index := 0 to Request.SsidCount - 1 do
  begin
    if (Index >= WlanScanParamsMaxSsid) or (Index >= MaximumScanSsids) then
      Break;
    Scan^.SsidLengths[Index] := Byte(Request.SsidLengths[Index]);
    if Scan^.SsidLengths[Index] > 32 then
      Scan^.SsidLengths[Index] := 32;
    MoveMemory(@Scan^.Ssids[Index][0], @Request.Ssids[Index][0], Scan^.SsidLengths[Index]);
    Inc(Scan^.SsidCount);
  end;
  if (Request.ProbeElementsLength > 0) and (Request.ProbeElementsLength <= Ath11kScanMaximumElements) then
  begin
    Scan^.ElementsLength := Request.ProbeElementsLength;
    MoveMemory(@Scan^.Elements[0], @Request.ProbeElements[0], Request.ProbeElementsLength);
  end;
  Mac.ScanState := Ath11kScanStarting;
  Mac.ScanVdevId := Mac.VdevId;
  Mac.ScanStarted := False;
  Mac.ScanCompleted := False;
  Status := Ath11kWmiStartScan(Mac.Wmi^, Mac.Radio, Scan^, Timeout);
  if Status = 0 then
  begin
    { ath11k_start_scan. }
    StartedTimeout := Ath11kScanStartedMilliseconds;
    if Ath11kWmiServiceEnabled(Mac.Wmi^, WmiTlvService11dOffload) then
    begin
      StartedTimeout := Ath11kScanStarted11dMilliseconds;
      if Mac.Supports6Ghz then
        Inc(StartedTimeout, Ath11kScanStarted11dMilliseconds);
    end;
    if not WaitFor(Mac, Mac.ScanStarted, StartedTimeout) then
    begin
      Status := ScanStop(Mac);
      if Status <> 0 then
        Say(Mac, 'failed to stop scan: ', Status);
      Status := -110;
    end
    else if Mac.ScanState = Ath11kScanIdle then
      Status := -22;
  end;
  if Status <> 0 then
  begin
    Say(Mac, 'failed to start hw scan: ', Status);
    Mac.ScanState := Ath11kScanIdle;
    Exit;
  end;
  Mac.ScanDeadline := Now(Mac) + Timeout;
  Result := True;
end;

procedure Ath11kMacCancelScan(var Mac: TAth11kMac);
begin
  ScanAbort(Mac);
  Mac.ScanDeadline := 0;
end;

procedure Ath11kMacPoll(var Mac: TAth11kMac);
begin
  if (Mac.ScanDeadline <> 0) and (Now(Mac) >= Mac.ScanDeadline) then
  begin
    Mac.ScanDeadline := 0;
    Say(Mac, 'scan timed out, aborting: ', Mac.ScanState);
    ScanAbort(Mac);
  end;
end;

procedure InvalidScanState(var Mac: TAth11kMac; Text: PChar);
begin
  Say(Mac, Text, Mac.ScanState);
end;

{ ath11k_scan_event. }
procedure ScanEvent(var Mac: TAth11kMac; Data: PByte; Length: LongWord);
var
  Event: TWmiScanEvent;
  Matches: Boolean;
begin
  if Ath11kPullScanEvent(Data, Length, @Mac.ParseTable[0], Event) <> 0 then
  begin
    Say(Mac, 'failed to extract scan event', -71);
    Exit;
  end;
  { A cancelled scan's completion is matched by the aborting (or running)
    scan's vdev; the rest by the vdev. }
  if (Event.EventType = WmiScanEventCompleted) and (Event.Reason = WmiScanReasonCancelled) then
    Matches := ((Mac.ScanState = Ath11kScanAborting) or (Mac.ScanState = Ath11kScanRunning)) and
      (LongInt(Event.VdevId) = Mac.ScanVdevId)
  else
    Matches := LongInt(Event.VdevId) = Mac.VdevId;
  if not Matches then
  begin
    Say(Mac, 'Received scan event for unknown vdev: ', Event.VdevId);
    Exit;
  end;
  case Event.EventType of
    WmiScanEventStarted:
      if Mac.ScanState = Ath11kScanStarting then
      begin
        Mac.ScanState := Ath11kScanRunning;
        Mac.ScanStarted := True;
      end
      else
        InvalidScanState(Mac, 'received scan started event in an invalid scan state: ');
    WmiScanEventCompleted:
      if (Mac.ScanState = Ath11kScanRunning) or (Mac.ScanState = Ath11kScanAborting) then
        ScanFinish(Mac)
      else
        InvalidScanState(Mac, 'received scan completed event in an invalid scan state: ');
    WmiScanEventBssChannel:
      if (Mac.ScanState = Ath11kScanRunning) or (Mac.ScanState = Ath11kScanAborting) then
        Mac.ScanChannel := 0
      else
        InvalidScanState(Mac, 'received scan bss chan event in an invalid scan state: ');
    WmiScanEventForeignChan:
      if (Mac.ScanState = Ath11kScanRunning) or (Mac.ScanState = Ath11kScanAborting) then
        Mac.ScanChannel := Event.ChannelFreq
      else
        InvalidScanState(Mac, 'received scan foreign chan event in an invalid scan state: ');
    WmiScanEventStartFailed:
      begin
        Say(Mac, 'received scan start failure event', 0);
        if Mac.ScanState = Ath11kScanStarting then
        begin
          Mac.ScanStarted := True;
          ScanFinish(Mac);
        end
        else
          InvalidScanState(Mac, 'received scan start failed event in an invalid scan state: ');
      end;
    WmiScanEventDequeued:
      ScanFinish(Mac);
  end;
end;

{ ieee80211_channel_to_frequency for 2.4 and 5 GHz. }
function ChannelFrequency(Channel: LongWord; Band: Integer): LongWord;
begin
  Result := 0;
  if Band = Ath11kBand2Ghz then
  begin
    if Channel = 14 then
      Result := 2484
    else if Channel < 14 then
      Result := 2407 + Channel * 5;
  end
  else if Channel >= 182 then
    Result := 4000 + Channel * 5
  else
    Result := 5000 + Channel * 5;
end;

function Ath11kMacBitrateIndex(Band: Integer; Bitrate: LongWord): Integer;
var
  First, Index: Integer;
begin
  First := 0;
  if Band <> Ath11kBand2Ghz then
    First := Ath11kARatesFirst;
  for Index := First to High(Ath11kLegacyRates) do
    if Ath11kLegacyRates[Index] = Bitrate then
      Exit(Index - First);
  Result := 0;
end;

{ ieee80211_is_robust_mgmt_frame for an unprotected-header frame: the
  deauthentication, disassociation and robust action frames. }
function RobustManagement(Frame: PByte; Length: LongWord): Boolean;
var
  Control: Word;
  Category: Byte;
begin
  Result := False;
  if Length < 24 then
    Exit;
  Control := Frame[0] or (Word(Frame[1]) shl 8);
  if (Control and IeeeFrameTypeMask) <> IeeeFrameTypeManagement then
    Exit;
  case Control and IeeeFrameSubtypeMask of
    IeeeSubtypeDisassociation, IeeeSubtypeDeauthentication:
      Result := True;
    IeeeSubtypeAction:
      begin
        if (Control and IeeeFrameControlProtected) <> 0 then
          Exit(True);
        if Length < 25 then
          Exit;
        Category := Frame[24];
        Result := not (Category in [CategoryPublic, CategoryHt, CategoryUnprotectedWnm, CategorySelfProtected,
          CategoryUnprotectedDmg, CategoryVendorSpecific]);
      end;
  end;
end;

{ ath11k_mgmt_rx_event. }
procedure ManagementReceiveEvent(var Mac: TAth11kMac; Data: PByte; Length: LongWord);
var
  Header: TMgmtRxEventParams;
  Offset: LongWord;
  Info: TWirelessReceiveInfo;
  Band: Integer;
  Frame: PByte;
  Control: Word;
begin
  if Ath11kPullManagementReceive(Data, Length, Header, Offset) <> 0 then
  begin
    Say(Mac, 'failed to extract mgmt rx event', -71);
    Exit;
  end;
  { ath11k_mac_get_ar_by_pdev_id: a single-pdev chip's one radio
    whatever the id. }
  if not Mac.SinglePdevOnly and (Header.PdevId <> Mac.PdevId) then
  begin
    Say(Mac, 'invalid pdev_id in mgmt_rx_event: ', Header.PdevId);
    Exit;
  end;
  if (Header.Status and (WmiRxStatusErrDecrypt or WmiRxStatusErrKeyCacheMiss or WmiRxStatusErrCrc)) <> 0 then
    Exit;
  ZeroMemory(@Info, SizeOf(Info));
  if (Header.Status and WmiRxStatusErrMic) <> 0 then
    Info.Flags := Info.Flags or ReceiveDecryptFailed;
  if (Header.ChanFreq >= Ath11kMin6gFreq) and (Header.ChanFreq <= Ath11kMax6gFreq) then
  begin
    Band := Ath11kBand6Ghz;
    Info.Frequency := Header.ChanFreq;
  end
  else if (Header.Channel >= 1) and (Header.Channel <= 14) then
    Band := Ath11kBand2Ghz
  else if (Header.Channel >= 36) and (Header.Channel <= Ath11kMax5gChan) then
    Band := Ath11kBand5Ghz
  else
  begin
    Say(Mac, 'mgmt rx on a channel of no band: ', Header.Channel);
    Exit;
  end;
  if Band <> Ath11kBand6Ghz then
    Info.Frequency := ChannelFrequency(Header.Channel, Band);
  Info.SignalDbm := LongInt(Header.Snr) + Ath11kDefaultNoiseFloor;
  { status->rate_idx of the band's rates, as the rate it is. }
  Info.Rate := Ath11kLegacyRates[Ath11kMacBitrateIndex(Band, Header.Rate div 100) +
    Ord(Band <> Ath11kBand2Ghz) * Ath11kARatesFirst];
  Frame := Data + Offset;
  if Header.BufLen < 24 then
  begin
    Say(Mac, 'mgmt rx frame shorter than its header: ', Header.BufLen);
    Exit;
  end;
  Control := Frame[0] or (Word(Frame[1]) shl 8);
  { A protected unicast frame came decrypted; one that is not robust has
    lost its security header and MIC and its protected bit too. }
  if ((Control and IeeeFrameControlProtected) <> 0) and ((Frame[4] and 1) = 0) then
  begin
    Info.Flags := Info.Flags or ReceiveDecrypted;
    if not RobustManagement(Frame, Header.BufLen) then
    begin
      Control := Control and not IeeeFrameControlProtected;
      Frame[0] := Byte(Control);
      Frame[1] := Byte(Control shr 8);
    end
    else
    begin
      Info.Flags := Info.Flags or ReceiveSecurityHeaderPresent or ReceiveMicPresent;
      Info.MicBytes := Ath11kManagementMicBytes;
    end;
  end;
  if Assigned(Mac.Platform.FrameReceived) then
    Mac.Platform.FrameReceived(Mac.Platform.Context, Frame, Integer(Header.BufLen), Info);
end;

procedure RegulatoryEvent(var Mac: TAth11kMac; Data: PByte; Length: LongWord; Extended: Boolean);
var
  Info: PAth11kRegulatoryInfo;
  Status: Integer;
begin
  Info := @Mac.IncomingRegulatory;
  Status := Ath11kPullRegulatoryChannelList(Data, Length, @Mac.ParseTable[0], Extended, Info^);
  if Status <> 0 then
    Say(Mac, 'failed to extract regulatory info from received event: ', Status)
  else if Info^.StatusCode <> RegSetCcStatusPass then
    { ath11k_reg_chan_list_event: a failed country set keeps the rules. }
    Say(Mac, 'Failed to set the requested Country regulatory setting: ', Info^.StatusCode)
  else
  begin
    Ath11kMacApplyRegulatory(Mac, Info^);
    { ath11k_regd_update_work's regulatory_set_wiphy_regd, and then
      cfg80211's reg notifier: ath11k_reg_notifier sends the channel list
      again once the radio is on. }
    if Mac.Started then
      Ath11kMacUpdateChannelList(Mac);
  end;
end;

function Ath11kMacHandleEvent(var Mac: TAth11kMac; Id: LongWord; Data: PByte; Length: LongWord): Boolean;
begin
  Result := True;
  case Id of
    WmiScanEventid:
      ScanEvent(Mac, Data, Length);
    WmiMgmtRxEventid:
      ManagementReceiveEvent(Mac, Data, Length);
    WmiRegChanListCcEventid:
      RegulatoryEvent(Mac, Data, Length, False);
    WmiRegChanListCcExtEventid:
      RegulatoryEvent(Mac, Data, Length, True);
  else
    Result := False;
  end;
end;

end.
