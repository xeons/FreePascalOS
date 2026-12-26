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
  The WMI commands ath11k's mac.c and reg.c send for a station up to
  scanning (Linux 7.3.7's wmi.c): pdev and vdev parameters, vdev create
  and delete, the probe request OUI, the DFS phy error offload, the LRO
  seeds, the scan channel list, scan start (with
  ath11k_wmi_start_scan_init and the fields ath11k_mac_op_hw_scan fills)
  and stop, the station power save parameters and the current country.
  Pure: each builds the command in TAth11kWmi's buffer and sends it with
  Ath11kWmiSend; the host test compares every byte with Linux's own
  functions (qualcomm_wmi_command_trace.py).
}
unit QualcommWireless.WmiCommands;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Wmi;

const
  Ath11kScanMaximumChannels = 128;
  Ath11kScanMaximumElements = 512;

type
  { struct channel_param, the fields reg.c fills. }
  TAth11kChannelParameter = record
    Mhz: LongWord;
    HalfRate, QuarterRate, DfsSet, Passive, AllowHt, AllowVht, AllowHe, PscChannel: Boolean;
    PhyMode: LongWord;
    CenterFrequency1, CenterFrequency2: LongWord;
    { char in Linux: signed on x86. }
    MaximumPower, MinimumPower, MaximumRegulatoryPower: ShortInt;
    AntennaMaximum: Byte;
    RegulatoryClass: Byte;
  end;
  PAth11kChannelParameter = ^TAth11kChannelParameter;

  { What ath11k_mac_op_hw_scan takes from cfg80211_scan_request. }
  TAth11kScanRequest = record
    VdevId: LongWord;
    PdevId: LongWord;
    SinglePdevOnly: Boolean;
    ChannelCount: Integer;
    Frequencies: array[0..Ath11kScanMaximumChannels - 1] of LongWord;
    { 6 GHz channels that are not PSC with NL80211_SCAN_FLAG_COLOCATED_6GHZ. }
    OnlyIfRnr: array[0..Ath11kScanMaximumChannels - 1] of Boolean;
    SsidCount: Integer;
    SsidLengths: array[0..WlanScanParamsMaxSsid - 1] of Byte;
    Ssids: array[0..WlanScanParamsMaxSsid - 1, 0..31] of Byte;
    ElementsLength: Integer;
    Elements: array[0..Ath11kScanMaximumElements - 1] of Byte;
    RandomAddress: Boolean;
    Address, AddressMask: array[0..5] of Byte;
    { Milliseconds; 0: the defaults. }
    Duration: LongWord;
    { ar->state_11d == ATH11K_11D_PREPARING. }
    Preparing11d: Boolean;
  end;
  PAth11kScanRequest = ^TAth11kScanRequest;

{ ath11k_wmi_pdev_set_param. }
function Ath11kWmiPdevSetParam(var Wmi: TAth11kWmi; Radio: Integer; ParamId, ParamValue: LongWord;
  PdevId: Byte): Integer;
{ ath11k_wmi_vdev_set_param_cmd. }
function Ath11kWmiVdevSetParam(var Wmi: TAth11kWmi; Radio: Integer; VdevId, ParamId, ParamValue: LongWord): Integer;
{ ath11k_wmi_vdev_create: chains by band (0 2 GHz, 1 5 GHz), transmit then receive. }
function Ath11kWmiVdevCreate(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  VdevId, VdevType, VdevSubtype, PdevId, MbssidFlags, MbssidTransmitVdev: LongWord;
  TransmitChains2g, ReceiveChains2g, TransmitChains5g, ReceiveChains5g: LongWord): Integer;
{ ath11k_wmi_vdev_delete. }
function Ath11kWmiVdevDelete(var Wmi: TAth11kWmi; Radio: Integer; VdevId: Byte): Integer;
{ ath11k_wmi_scan_prob_req_oui. }
function Ath11kWmiScanProbeRequestOui(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte): Integer;
{ ath11k_wmi_send_dfs_phyerr_offload_enable_cmd. }
function Ath11kWmiDfsPhyErrorOffloadEnable(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord): Integer;
{ ath11k_wmi_pdev_lro_cfg with the seeds get_random_bytes gave. }
function Ath11kWmiPdevLroConfig(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord;
  Ipv4Seeds, Ipv6Seeds: PLongWord): Integer;
{ ath11k_wmi_send_scan_chan_list_cmd: as many commands as the radio's
  largest message takes. }
function Ath11kWmiScanChannelList(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord;
  Channels: PAth11kChannelParameter; Count: Integer): Integer;
{ ath11k_mac_op_hw_scan's scan_req_params (with
  ath11k_wmi_start_scan_init) and ath11k_wmi_send_scan_start_cmd; the
  timeout ath11k_mac_op_hw_scan arms, in milliseconds. }
function Ath11kWmiStartScan(var Wmi: TAth11kWmi; Radio: Integer; const Request: TAth11kScanRequest;
  out TimeoutMilliseconds: LongWord): Integer;
{ ath11k_wmi_send_scan_stop_cmd with struct scan_cancel_param's fields
  (ath11k_scan_stop leaves the requester and vdev at 0). }
function Ath11kWmiStopScan(var Wmi: TAth11kWmi; Radio: Integer; Requester, VdevId, PdevId, ScanId,
  RequestType: LongWord): Integer;
{ ath11k_wmi_set_sta_ps_param. }
function Ath11kWmiSetStationPowerSaveParam(var Wmi: TAth11kWmi; Radio: Integer; VdevId, Param, Value: LongWord): Integer;
{ ath11k_wmi_send_set_current_country_cmd. }
function Ath11kWmiSetCurrentCountry(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord; Alpha0, Alpha1: Char): Integer;

implementation

uses
  Runtime.Memory;

const
  TlvHeaderSize = 4;
  { mac.c's ATH11K_SCAN_ID, ATH11K_SCAN_CHANNEL_SWITCH_WMI_EVT_OVERHEAD
    and ATH11K_MAC_SCAN_CMD_EVT_OVERHEAD. }
  ScanChannelSwitchOverhead = 10;
  ScanCommandOverhead = 200;

function Shift(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask and 1) = 0 do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

function Prepare(Mask: LongWord; Value: QWord): LongWord;
begin
  Result := LongWord((Value shl Shift(Mask)) and Mask);
end;

function SendFixed(var Wmi: TAth11kWmi; Radio: Integer; CommandId: LongWord; Buffer: PByte; Length: LongWord): Integer;
begin
  Result := Ath11kWmiSend(Wmi, Radio, CommandId, Buffer, Length);
end;

function Ath11kWmiPdevSetParam(var Wmi: TAth11kWmi; Radio: Integer; ParamId, ParamValue: LongWord;
  PdevId: Byte): Integer;
var
  Command: PWmiPdevSetParamCmd;
  Length: LongWord;
begin
  Command := PWmiPdevSetParamCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPdevSetParamCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagPdevSetParamCmd, SizeOf(TWmiPdevSetParamCmd) - TlvHeaderSize);
  Command^.PdevId := PdevId;
  Command^.ParamId := ParamId;
  Command^.ParamValue := ParamValue;
  Result := SendFixed(Wmi, Radio, WmiPdevSetParamCmdid, PByte(Command), Length);
end;

function Ath11kWmiVdevSetParam(var Wmi: TAth11kWmi; Radio: Integer; VdevId, ParamId, ParamValue: LongWord): Integer;
var
  Command: PWmiVdevSetParamCmd;
  Length: LongWord;
begin
  Command := PWmiVdevSetParamCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevSetParamCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagVdevSetParamCmd, SizeOf(TWmiVdevSetParamCmd) - TlvHeaderSize);
  Command^.VdevId := VdevId;
  Command^.ParamId := ParamId;
  Command^.ParamValue := ParamValue;
  Result := SendFixed(Wmi, Radio, WmiVdevSetParamCmdid, PByte(Command), Length);
end;

function Ath11kWmiVdevCreate(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte;
  VdevId, VdevType, VdevSubtype, PdevId, MbssidFlags, MbssidTransmitVdev: LongWord;
  TransmitChains2g, ReceiveChains2g, TransmitChains5g, ReceiveChains5g: LongWord): Integer;
var
  Buffer: PByte;
  Command: PWmiVdevCreateCmd;
  Streams: PWmiVdevTxrxStreams;
  Length: LongWord;
begin
  Buffer := Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevCreateCmd) + TlvHeaderSize +
    WmiNumSupportedBandMax * SizeOf(TWmiVdevTxrxStreams), Length);
  Command := PWmiVdevCreateCmd(Buffer);
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagVdevCreateCmd, SizeOf(TWmiVdevCreateCmd) - TlvHeaderSize);
  Command^.VdevId := VdevId;
  Command^.VdevType := VdevType;
  Command^.VdevSubtype := VdevSubtype;
  Command^.NumCfgTxrxStreams := WmiNumSupportedBandMax;
  Command^.PdevId := PdevId;
  Command^.MbssidFlags := MbssidFlags;
  Command^.MbssidTxVdevId := MbssidTransmitVdev;
  MoveMemory(@Command^.VdevMacaddr, @Address[0], 6);
  PLongWord(Buffer + SizeOf(TWmiVdevCreateCmd))^ := Ath11kWmiTlvHeader(WmiTagArrayStruct,
    WmiNumSupportedBandMax * SizeOf(TWmiVdevTxrxStreams));
  Streams := PWmiVdevTxrxStreams(Buffer + SizeOf(TWmiVdevCreateCmd) + TlvHeaderSize);
  Streams^.TlvHeader := Ath11kWmiTlvHeader(WmiTagVdevTxrxStreams, SizeOf(TWmiVdevTxrxStreams) - TlvHeaderSize);
  Streams^.Band := WmiTpcChainmaskConfigBand2g;
  Streams^.SupportedTxStreams := TransmitChains2g;
  Streams^.SupportedRxStreams := ReceiveChains2g;
  Inc(Streams);
  Streams^.TlvHeader := Ath11kWmiTlvHeader(WmiTagVdevTxrxStreams, SizeOf(TWmiVdevTxrxStreams) - TlvHeaderSize);
  Streams^.Band := WmiTpcChainmaskConfigBand5g;
  Streams^.SupportedTxStreams := TransmitChains5g;
  Streams^.SupportedRxStreams := ReceiveChains5g;
  Result := SendFixed(Wmi, Radio, WmiVdevCreateCmdid, Buffer, Length);
end;

function Ath11kWmiVdevDelete(var Wmi: TAth11kWmi; Radio: Integer; VdevId: Byte): Integer;
var
  Command: PWmiVdevDeleteCmd;
  Length: LongWord;
begin
  Command := PWmiVdevDeleteCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiVdevDeleteCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagVdevDeleteCmd, SizeOf(TWmiVdevDeleteCmd) - TlvHeaderSize);
  Command^.VdevId := VdevId;
  Result := SendFixed(Wmi, Radio, WmiVdevDeleteCmdid, PByte(Command), Length);
end;

function Ath11kWmiScanProbeRequestOui(var Wmi: TAth11kWmi; Radio: Integer; const Address: array of Byte): Integer;
var
  Command: PWmiScanProbReqOuiCmd;
  Length: LongWord;
begin
  Command := PWmiScanProbReqOuiCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiScanProbReqOuiCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagScanProbReqOuiCmd, SizeOf(TWmiScanProbReqOuiCmd) - TlvHeaderSize);
  Command^.ProbReqOui := (LongWord(Address[0]) shl 16) or (LongWord(Address[1]) shl 8) or Address[2];
  Result := SendFixed(Wmi, Radio, WmiScanProbReqOuiCmdid, PByte(Command), Length);
end;

function Ath11kWmiDfsPhyErrorOffloadEnable(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord): Integer;
var
  Command: PWmiDfsPhyerrOffloadCmd;
  Length: LongWord;
begin
  Command := PWmiDfsPhyerrOffloadCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiDfsPhyerrOffloadCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagPdevDfsPhyerrOffloadEnableCmd,
    SizeOf(TWmiDfsPhyerrOffloadCmd) - TlvHeaderSize);
  Command^.PdevId := PdevId;
  Result := SendFixed(Wmi, Radio, WmiPdevDfsPhyerrOffloadEnableCmdid, PByte(Command), Length);
end;

function Ath11kWmiPdevLroConfig(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord;
  Ipv4Seeds, Ipv6Seeds: PLongWord): Integer;
var
  Command: PAth11kWmiPdevLroConfigCmd;
  Length: LongWord;
  Index: Integer;
begin
  Command := PAth11kWmiPdevLroConfigCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TAth11kWmiPdevLroConfigCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagLroInfoCmd, SizeOf(TAth11kWmiPdevLroConfigCmd) - TlvHeaderSize);
  for Index := 0 to Ath11kIpv4ThSeedSize - 1 do
    Command^.Th4[Index] := Ipv4Seeds[Index];
  for Index := 0 to Ath11kIpv6ThSeedSize - 1 do
    Command^.Th6[Index] := Ipv6Seeds[Index];
  Command^.PdevId := PdevId;
  Result := SendFixed(Wmi, Radio, WmiLroConfigCmdid, PByte(Command), Length);
end;

function Ath11kWmiScanChannelList(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord;
  Channels: PAth11kChannelParameter; Count: Integer): Integer;
var
  Buffer: PByte;
  Command: PWmiScanChanListCmd;
  Channel: PWmiChannel;
  Parameter: PAth11kChannelParameter;
  Length, Limit, SendCount, Sends: LongWord;
  Remaining, Index: Integer;
begin
  Parameter := Channels;
  Remaining := Count;
  Sends := 0;
  Result := 0;
  while Remaining > 0 do
  begin
    Length := SizeOf(TWmiScanChanListCmd) + TlvHeaderSize;
    { u16 max_chan_limit in Linux. }
    Limit := Word((Wmi.MaximumMessageLength[Radio] - Length) div SizeOf(TWmiChannel));
    if LongWord(Remaining) > Limit then
      SendCount := Limit
    else
      SendCount := LongWord(Remaining);
    if SendCount = 0 then
      Exit(Ath11kWmiErrorInvalid);
    Dec(Remaining, SendCount);
    Inc(Length, SizeOf(TWmiChannel) * SendCount);
    Buffer := Ath11kWmiCommandBuffer(Wmi, Length, Length);
    if Buffer = nil then
      Exit(Ath11kWmiErrorNoMemory);
    Command := PWmiScanChanListCmd(Buffer);
    Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagScanChanListCmd, SizeOf(TWmiScanChanListCmd) - TlvHeaderSize);
    Command^.PdevId := PdevId;
    Command^.NumScanChans := SendCount;
    if Sends <> 0 then
      Command^.Flags := Command^.Flags or WmiAppendToExistingChanListFlag;
    { Linux's array TLV says four bytes less than the channels take. }
    PLongWord(Buffer + SizeOf(TWmiScanChanListCmd))^ := Ath11kWmiTlvHeader(WmiTagArrayStruct,
      SizeOf(TWmiChannel) * SendCount - TlvHeaderSize);
    Channel := PWmiChannel(Buffer + SizeOf(TWmiScanChanListCmd) + TlvHeaderSize);
    for Index := 0 to Integer(SendCount) - 1 do
    begin
      ZeroMemory(Channel, SizeOf(TWmiChannel));
      Channel^.TlvHeader := Ath11kWmiTlvHeader(WmiTagChannel, SizeOf(TWmiChannel) - TlvHeaderSize);
      Channel^.Mhz := Parameter^.Mhz;
      Channel^.BandCenterFreq1 := Parameter^.CenterFrequency1;
      Channel^.BandCenterFreq2 := Parameter^.CenterFrequency2;
      if Parameter^.Passive then
        Channel^.Info := Channel^.Info or WmiChanInfoPassive;
      if Parameter^.AllowHe then
        Channel^.Info := Channel^.Info or WmiChanInfoAllowHe
      else if Parameter^.AllowVht then
        Channel^.Info := Channel^.Info or WmiChanInfoAllowVht
      else if Parameter^.AllowHt then
        Channel^.Info := Channel^.Info or WmiChanInfoAllowHt;
      if Parameter^.HalfRate then
        Channel^.Info := Channel^.Info or WmiChanInfoHalfRate;
      if Parameter^.QuarterRate then
        Channel^.Info := Channel^.Info or WmiChanInfoQuarterRate;
      if Parameter^.PscChannel then
        Channel^.Info := Channel^.Info or WmiChanInfoPsc;
      if Parameter^.DfsSet then
        Channel^.Info := Channel^.Info or WmiChanInfoDfs;
      Channel^.Info := Channel^.Info or Prepare(WmiChanInfoMode, Parameter^.PhyMode);
      { FIELD_PREP of a char: sign-extended, then masked. }
      Channel^.RegInfo1 := Prepare(WmiChanRegInfo1MinPwr, QWord(Int64(Parameter^.MinimumPower))) or
        Prepare(WmiChanRegInfo1MaxPwr, QWord(Int64(Parameter^.MaximumPower))) or
        Prepare(WmiChanRegInfo1MaxRegPwr, QWord(Int64(Parameter^.MaximumRegulatoryPower))) or
        Prepare(WmiChanRegInfo1RegCls, Parameter^.RegulatoryClass);
      Channel^.RegInfo2 := Prepare(WmiChanRegInfo2AntMax, Parameter^.AntennaMaximum) or
        Prepare(WmiChanRegInfo2MaxTxPwr, QWord(Int64(Parameter^.MaximumRegulatoryPower)));
      Inc(Channel);
      Inc(Parameter);
    end;
    Result := SendFixed(Wmi, Radio, WmiScanChanListCmdid, Buffer, Length);
    if Result <> 0 then
      Exit;
    Inc(Sends);
  end;
end;

function Ath11kWmiStartScan(var Wmi: TAth11kWmi; Radio: Integer; const Request: TAth11kScanRequest;
  out TimeoutMilliseconds: LongWord): Integer;
var
  Buffer, At: PByte;
  Command: PWmiStartScanCmd;
  Ssid: PWmiSsid;
  Length, ElementsPadded, ChannelCount, SsidCount, Dwell, MaximumRest, MaximumScan, Value: LongWord;
  Index: Integer;
  ControlFlags, ControlFlagsExt: LongWord;
begin
  TimeoutMilliseconds := 0;
  if (Request.ChannelCount < 0) or (Request.ChannelCount > Ath11kScanMaximumChannels) or
    (Request.SsidCount < 0) or (Request.SsidCount > WlanScanParamsMaxSsid) or
    (Request.ElementsLength < 0) or (Request.ElementsLength > Ath11kScanMaximumElements) then
    Exit(Ath11kWmiErrorInvalid);
  ChannelCount := LongWord(Request.ChannelCount);
  SsidCount := LongWord(Request.SsidCount);
  ElementsPadded := 0;
  if Request.ElementsLength > 0 then
    ElementsPadded := (LongWord(Request.ElementsLength) + 3) and not LongWord(3);
  { num_bssid is 1 (ath11k_wmi_start_scan_init's broadcast address). }
  Length := SizeOf(TWmiStartScanCmd) + TlvHeaderSize + ChannelCount * 4 + TlvHeaderSize +
    SsidCount * SizeOf(TWmiSsid) + TlvHeaderSize + SizeOf(TWmiMacAddr) + TlvHeaderSize + ElementsPadded;
  Buffer := Ath11kWmiCommandBuffer(Wmi, Length, Length);
  if Buffer = nil then
    Exit(Ath11kWmiErrorNoMemory);
  Command := PWmiStartScanCmd(Buffer);
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagStartScanCmd, SizeOf(TWmiStartScanCmd) - TlvHeaderSize);
  Command^.ScanId := Ath11kScanId;
  Command^.ScanReqId := 1;
  Command^.VdevId := Request.VdevId;
  if Request.Preparing11d then
    Command^.ScanPriority := WmiScanPriorityMedium
  else
    Command^.ScanPriority := WmiScanPriorityLow;
  Command^.NotifyScanEvents := WmiScanEventStarted or WmiScanEventCompleted or WmiScanEventBssChannel or
    WmiScanEventForeignChan or WmiScanEventDequeued;
  { ath11k_wmi_copy_scan_event_cntrl_flags: no scan_ev_* bit is set. }
  ControlFlags := WmiScanChanStatEvent;
  if Request.SinglePdevOnly then
    ControlFlags := ControlFlags or WmiScanFilterProbeReq;
  if Request.SsidCount = 0 then
    ControlFlags := ControlFlags or WmiScanFlagPassive;
  if Request.RandomAddress then
    ControlFlags := ControlFlags or WmiScanAddSpoofMacInProbeReq;
  { WMI_SCAN_SET_DWELL_MODE with SCAN_DWELL_MODE_DEFAULT (0). }
  Command^.ScanCtrlFlags := ControlFlags;
  ControlFlagsExt := 0;
  if Ath11kWmiServiceEnabled(Wmi, WmiTlvServicePassiveScanStartTimeEnhance) then
    ControlFlagsExt := WmiScanFlagExtPassiveScanStartTimeEnhance;
  Command^.ScanCtrlFlagsExt := ControlFlagsExt;
  MaximumRest := 500;
  MaximumScan := 20000;
  if Request.Duration <> 0 then
  begin
    Dwell := Request.Duration;
    Command^.DwellTimeActive := Dwell;
    Command^.DwellTimeActive2g := Dwell;
    Command^.DwellTimeActive6g := Dwell;
    Command^.DwellTimePassive := Dwell;
    Command^.DwellTimePassive6g := Dwell;
    Command^.BurstDuration := Dwell;
    TimeoutMilliseconds := MaximumRest * (ChannelCount - 1) + (Dwell + ScanChannelSwitchOverhead) * ChannelCount;
    if TimeoutMilliseconds > MaximumScan then
      TimeoutMilliseconds := MaximumScan;
  end
  else
  begin
    Command^.DwellTimeActive := 50;
    Command^.DwellTimeActive2g := 0;
    Command^.DwellTimePassive := 150;
    Command^.DwellTimeActive6g := 40;
    Command^.DwellTimePassive6g := 30;
    TimeoutMilliseconds := MaximumScan;
  end;
  Inc(TimeoutMilliseconds, ScanCommandOverhead);
  Command^.MinRestTime := 50;
  Command^.MaxRestTime := MaximumRest;
  Command^.MaxScanTime := MaximumScan;
  Command^.ProbeDelay := 5;
  Command^.NumChan := ChannelCount;
  Command^.NumBssid := 1;
  Command^.NumSsids := SsidCount;
  Command^.IeLen := LongWord(Request.ElementsLength);
  if Request.RandomAddress then
  begin
    MoveMemory(@Command^.MacAddr, @Request.Address[0], 6);
    MoveMemory(@Command^.MacMask, @Request.AddressMask[0], 6);
  end;
  At := Buffer + SizeOf(TWmiStartScanCmd);
  PLongWord(At)^ := Ath11kWmiTlvHeader(WmiTagArrayUint32, ChannelCount * 4);
  Inc(At, TlvHeaderSize);
  for Index := 0 to Request.ChannelCount - 1 do
  begin
    if Ath11kWmiServiceEnabled(Wmi, WmiTlvServiceScanConfigPerChannel) then
    begin
      Value := Prepare(WmiScanConfigPerChannelMask, Request.Frequencies[Index]);
      if Request.OnlyIfRnr[Index] then
        Value := Value or WmiScanChFlagScanOnlyIfRnrFound;
    end
    else
      Value := Request.Frequencies[Index];
    PLongWord(At)[Index] := Value;
  end;
  Inc(At, ChannelCount * 4);
  PLongWord(At)^ := Ath11kWmiTlvHeader(WmiTagArrayFixedStruct, SsidCount * SizeOf(TWmiSsid));
  Inc(At, TlvHeaderSize);
  Ssid := PWmiSsid(At);
  for Index := 0 to Request.SsidCount - 1 do
  begin
    Ssid^.SsidLen := Request.SsidLengths[Index];
    MoveMemory(@Ssid^.Ssid, @Request.Ssids[Index, 0], Request.SsidLengths[Index]);
    Inc(Ssid);
  end;
  Inc(At, SsidCount * SizeOf(TWmiSsid));
  PLongWord(At)^ := Ath11kWmiTlvHeader(WmiTagArrayFixedStruct, SizeOf(TWmiMacAddr));
  Inc(At, TlvHeaderSize);
  FillMemory(At, 6, $FF);
  Inc(At, SizeOf(TWmiMacAddr));
  PLongWord(At)^ := Ath11kWmiTlvHeader(WmiTagArrayByte, ElementsPadded);
  Inc(At, TlvHeaderSize);
  if ElementsPadded > 0 then
    MoveMemory(At, @Request.Elements[0], Request.ElementsLength);
  Result := SendFixed(Wmi, Radio, WmiStartScanCmdid, Buffer, Length);
end;

function Ath11kWmiStopScan(var Wmi: TAth11kWmi; Radio: Integer; Requester, VdevId, PdevId, ScanId,
  RequestType: LongWord): Integer;
var
  Command: PWmiStopScanCmd;
  Length: LongWord;
begin
  Command := PWmiStopScanCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiStopScanCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagStopScanCmd, SizeOf(TWmiStopScanCmd) - TlvHeaderSize);
  Command^.VdevId := VdevId;
  Command^.Requestor := Requester;
  Command^.ScanId := ScanId;
  Command^.PdevId := PdevId;
  case RequestType of
    WlanScanCancelPdevAll:
      Command^.ReqType := WmiScanStopAll;
    WlanScanCancelVdevAll:
      Command^.ReqType := WmiScnStopVapAll;
    WlanScanCancelSingle:
      Command^.ReqType := WmiScanStopOne;
  else
    Exit(Ath11kWmiErrorInvalid);
  end;
  Result := SendFixed(Wmi, Radio, WmiStopScanCmdid, PByte(Command), Length);
end;

function Ath11kWmiSetStationPowerSaveParam(var Wmi: TAth11kWmi; Radio: Integer; VdevId, Param, Value: LongWord): Integer;
var
  Command: PWmiStaPowersaveParamCmd;
  Length: LongWord;
begin
  Command := PWmiStaPowersaveParamCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiStaPowersaveParamCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagStaPowersaveParamCmd,
    SizeOf(TWmiStaPowersaveParamCmd) - TlvHeaderSize);
  Command^.VdevId := VdevId;
  Command^.Param := Param;
  Command^.Value := Value;
  Result := SendFixed(Wmi, Radio, WmiStaPowersaveParamCmdid, PByte(Command), Length);
end;

function Ath11kWmiSetCurrentCountry(var Wmi: TAth11kWmi; Radio: Integer; PdevId: LongWord; Alpha0, Alpha1: Char): Integer;
var
  Command: PWmiSetCurrentCountryCmd;
  Length: LongWord;
begin
  Command := PWmiSetCurrentCountryCmd(Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiSetCurrentCountryCmd), Length));
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagSetCurrentCountryCmd,
    SizeOf(TWmiSetCurrentCountryCmd) - TlvHeaderSize);
  Command^.PdevId := PdevId;
  { memcpy of the three bytes of the alpha2 (the third is NUL). }
  Command^.NewAlpha2 := Ord(Alpha0) or (LongWord(Ord(Alpha1)) shl 8);
  Result := SendFixed(Wmi, Radio, WmiSetCurrentCountryCmdid, PByte(Command), Length);
end;

end.
