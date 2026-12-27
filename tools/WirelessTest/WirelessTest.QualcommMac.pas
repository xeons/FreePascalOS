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
  QualcommWireless.Mac against a modelled WCN6855: the channels of the
  phy's range and the regulatory rules, the commands of
  ath11k_mac_op_start and ath11k_mac_op_add_interface in Linux's order,
  and a scan the firmware starts, reports a beacon in and completes; one
  cancelled; one the firmware never starts.
}
unit WirelessTest.QualcommMac;

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestQualcommMac;

implementation

uses
  SysUtils,
  TestChecks,
  Wireless.Adapters,
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Htc,
  QualcommWireless.Wmi,
  QualcommWireless.WmiEvents,
  QualcommWireless.Mac;

type
  TFirmwareModel = record
    Clock: QWord;
    Commands: string;
    { What the firmware does with a start scan: 0 starts it, 1 says
      nothing. }
    ScanBehaviour: Integer;
    PendingStart, PendingStop: Boolean;
    FramesSeen: Integer;
    LastFrequency: LongWord;
    LastSignal: LongInt;
    LastRate: LongWord;
    LastFlags: LongWord;
    LastFrame: array[0..63] of Byte;
    LastLength: Integer;
    Finished: Integer;
    FinishedAborted: Boolean;
  end;

var
  Model: TFirmwareModel;
  TheMac: ^TAth11kMac;

function Capture(Context: Pointer; Pipe: Integer; Data: PByte; Length: LongWord; TransferId: Word): Integer;
var
  Command, Parameter: LongWord;
begin
  Command := PLongWord(Data + SizeOf(TAth11kHtcHdr))^ and $FFFFFF;
  Model.Commands := Model.Commands + LowerCase(IntToHex(Command, 1));
  { The parameter of a pdev or vdev parameter command (after the TLV
    header and the pdev or vdev id). }
  if (Command = WmiPdevSetParamCmdid) or (Command = WmiVdevSetParamCmdid) or (Command = WmiStaPowersaveParamCmdid) then
  begin
    Parameter := PLongWord(Data + SizeOf(TAth11kHtcHdr) + 12)^;
    Model.Commands := Model.Commands + '/' + LowerCase(IntToHex(Parameter, 1));
  end;
  Model.Commands := Model.Commands + ' ';
  if Command = WmiStartScanCmdid then
    Model.PendingStart := Model.ScanBehaviour = 0;
  if Command = WmiStopScanCmdid then
    Model.PendingStop := Model.ScanBehaviour = 0;
  Result := 0;
end;

procedure HtcPump(Context: Pointer; Milliseconds: LongWord);
begin
end;

function HtcClock(Context: Pointer): QWord;
begin
  Result := Model.Clock;
end;

procedure SendScanEvent(EventType, Reason, Frequency: LongWord);
var
  Data: array[0..63] of Byte;
  Event: PWmiScanEvent;
begin
  FillChar(Data, SizeOf(Data), 0);
  PLongWord(@Data[0])^ := Ath11kWmiTlvHeader(WmiTagScanEvent, SizeOf(TWmiScanEvent));
  Event := PWmiScanEvent(@Data[4]);
  Event^.EventType := EventType;
  Event^.Reason := Reason;
  Event^.ChannelFreq := Frequency;
  Event^.ScanReqId := $A001;
  Event^.ScanId := Ath11kScanId;
  Event^.VdevId := 0;
  Ath11kMacHandleEvent(TheMac^, WmiScanEventid, @Data[0], 4 + SizeOf(TWmiScanEvent));
end;

{ A beacon on channel 6, SNR 40, 1 Mbit/s, as WMI_MGMT_RX_EVENTID. }
procedure SendBeacon;
const
  Beacon: array[0..35] of Byte = ($80, $00, $00, $00, $FF, $FF, $FF, $FF, $FF, $FF, $02, $00, $00, $AA, $BB, $CC,
    $02, $00, $00, $AA, $BB, $CC, $10, $00, 0, 0, 0, 0, 0, 0, 0, 0, $64, $00, $11, $04);
var
  Data: array[0..255] of Byte;
  Header: PWmiMgmtRxHdr;
  Length: Integer;
begin
  FillChar(Data, SizeOf(Data), 0);
  PLongWord(@Data[0])^ := Ath11kWmiTlvHeader(WmiTagMgmtRxHdr, SizeOf(TWmiMgmtRxHdr));
  Header := PWmiMgmtRxHdr(@Data[4]);
  Header^.Channel := 6;
  Header^.Snr := 40;
  Header^.Rate := 1000;
  Header^.BufLen := SizeOf(Beacon);
  Header^.ChanFreq := 2437;
  Length := 4 + SizeOf(TWmiMgmtRxHdr);
  PLongWord(@Data[Length])^ := Ath11kWmiTlvHeader(WmiTagArrayByte, SizeOf(Beacon));
  Move(Beacon, Data[Length + 4], SizeOf(Beacon));
  Inc(Length, 4 + SizeOf(Beacon));
  Ath11kMacHandleEvent(TheMac^, WmiMgmtRxEventid, @Data[0], Length);
end;

{ The firmware model's turn: what the thread's wait services. }
procedure MacPump(Context: Pointer; Milliseconds: LongWord);
begin
  Inc(Model.Clock, Milliseconds);
  if Model.PendingStart then
  begin
    Model.PendingStart := False;
    SendScanEvent(WmiScanEventStarted, 0, 0);
  end;
  if Model.PendingStop then
  begin
    Model.PendingStop := False;
    SendScanEvent(WmiScanEventCompleted, WmiScanReasonCancelled, 0);
  end;
end;

function MacClock(Context: Pointer): QWord;
begin
  Result := Model.Clock;
end;

function MacRandom(Context: Pointer): LongWord;
begin
  Result := $12345678;
end;

procedure MacFrame(Context: Pointer; Frame: PByte; Length: Integer; const Info: TWirelessReceiveInfo);
begin
  Inc(Model.FramesSeen);
  Model.LastFrequency := Info.Frequency;
  Model.LastSignal := Info.SignalDbm;
  Model.LastRate := Info.Rate;
  Model.LastFlags := Info.Flags;
  Model.LastLength := Length;
  if Length <= SizeOf(Model.LastFrame) then
    Move(Frame^, Model.LastFrame[0], Length);
end;

procedure MacScanFinished(Context: Pointer; Aborted: Boolean);
begin
  Inc(Model.Finished);
  Model.FinishedAborted := Aborted;
end;

function Hex(Value: LongWord): string;
begin
  Result := LowerCase(IntToHex(Value, 1));
end;

function FindChannel(Frequency: Word): Integer;
var
  Index: Integer;
begin
  for Index := 0 to TheMac^.ChannelCount - 1 do
    if TheMac^.Channels[Index].Frequency = Frequency then
      Exit(Index);
  Result := -1;
end;

procedure SetRule(var Rule: TCurRegRule; StartFrequency, EndFrequency, Bandwidth, Power, Flags: LongWord);
begin
  FillChar(Rule, SizeOf(Rule), 0);
  Rule.StartFreq := StartFrequency;
  Rule.EndFreq := EndFrequency;
  Rule.MaxBw := Bandwidth;
  Rule.RegPower := Power;
  Rule.Flags := Flags;
end;

procedure TestQualcommMac;
var
  Htc: ^TAth11kHtc;
  Wmi: ^TAth11kWmi;
  WmiPlatform: TAth11kWmiPlatform;
  Platform: TAth11kMacPlatform;
  Info: ^TAth11kRegulatoryInfo;
  Capabilities: TWirelessCapabilities;
  Request: TWirelessScanRequest;
  Expected: string;
begin
  New(Htc);
  New(Wmi);
  New(TheMac);
  New(Info);
  FillChar(Model, SizeOf(Model), 0);
  FillChar(Htc^, SizeOf(Htc^), 0);
  Htc^.Platform.Send := @Capture;
  Htc^.Platform.Pump := @HtcPump;
  Htc^.Platform.Milliseconds := @HtcClock;
  Htc^.Endpoints[1].UplinkPipe := 3;
  Htc^.WmiEndpointCount := 1;
  FillChar(WmiPlatform, SizeOf(WmiPlatform), 0);
  Ath11kWmiAttach(Wmi^, WmiPlatform, Htc, False, True, 2, 3);
  Wmi^.Endpoints[0] := 1;
  Wmi^.MaximumMessageLength[0] := 1488;
  { A WCN6855's one pdev: both bands, two chains, 2.4 GHz from 2402 to
    2484, 5 and 6 GHz from 5150 to 7115. }
  Wmi^.RadioCount := 1;
  Wmi^.Pdevs[0].PdevId := 0;
  Wmi^.Pdevs[0].SupportedBands := WmiHostWlan2gCap or WmiHostWlan5gCap;
  Wmi^.Pdevs[0].TransmitChainMask := 3;
  Wmi^.Pdevs[0].ReceiveChainMask := 3;
  Wmi^.MacAddress[0] := 2;
  Wmi^.MacAddress[5] := $11;
  Wmi^.HalRegisterCapabilities[0].Low2ghzChan := 2402;
  Wmi^.HalRegisterCapabilities[0].High2ghzChan := 2484;
  Wmi^.HalRegisterCapabilities[0].Low5ghzChan := 5150;
  Wmi^.HalRegisterCapabilities[0].High5ghzChan := 7115;
  FillChar(Platform, SizeOf(Platform), 0);
  Platform.FrameReceived := @MacFrame;
  Platform.ScanFinished := @MacScanFinished;
  Platform.Pump := @MacPump;
  Platform.Milliseconds := @MacClock;
  Platform.Random := @MacRandom;
  Ath11kMacInitialize(TheMac^, Platform, Wmi, 0, True, True, True);
  Check((TheMac^.ChannelCount = Length(Ath11kChannels2Ghz) + Length(Ath11kChannels5Ghz) +
    Length(Ath11kChannels6Ghz)) and TheMac^.Supports6Ghz and (TheMac^.VdevId = -1) and
    (TheMac^.ScanState = Ath11kScanIdle) and (TheMac^.TransmitChains = 2),
    'ath11k mac: a WCN6855 has every channel of mac.c''s three tables, two chains, no vdev, the scan idle');
  Check(TheMac^.Channels[FindChannel(2484)].Disabled = False,
    'ath11k mac: channel 14 is inside the phy''s 2.4 GHz range');
  { The rules of a regulatory event: 2402-2482 at 30 dBm; 5170-5250 at
    23; 5250-5330 DFS 80 MHz; the 6 GHz indoor client 5945-6425 at 24,
    no initiating radiation. }
  FillChar(Info^, SizeOf(Info^), 0);
  Info^.IsExtended := True;
  Info^.Rule2GhzCount := 1;
  SetRule(Info^.Rules2Ghz[0], 2402, 2482, 40, 30, 0);
  Info^.MaximumBandwidth2Ghz := 40;
  Info^.Rule5GhzCount := 2;
  SetRule(Info^.Rules5Ghz[0], 5170, 5250, 80, 23, 0);
  SetRule(Info^.Rules5Ghz[1], 5250, 5330, 80, 23, RegulatoryChanRadar);
  Info^.MaximumBandwidth5Ghz := 160;
  Info^.Rule6GhzClientCount[WmiRegIndoorAp, WmiRegDefaultClient] := 1;
  SetRule(Info^.Rules6GhzClient[WmiRegIndoorAp, WmiRegDefaultClient][0], 5945, 6425, 160, 24, RegulatoryChanNoIr);
  Info^.MaximumBandwidth6GhzClient[WmiRegIndoorAp, WmiRegDefaultClient] := 320;
  Ath11kMacApplyRegulatory(TheMac^, Info^);
  Check(TheMac^.Channels[FindChannel(2484)].Disabled and not TheMac^.Channels[FindChannel(2472)].Disabled and
    (TheMac^.Channels[FindChannel(2412)].MaximumPower = 30) and TheMac^.Channels[FindChannel(2412)].No80Mhz,
    'ath11k mac: 2484 MHz outside every rule is disabled, 2412 MHz at the rule''s 30 dBm and no 80 MHz');
  Check(not TheMac^.Channels[FindChannel(5260)].Disabled and TheMac^.Channels[FindChannel(5260)].Radar and
    (TheMac^.Channels[FindChannel(5180)].MaximumPower = 23) and not TheMac^.Channels[FindChannel(5180)].Radar and
    TheMac^.Channels[FindChannel(5180)].No160Mhz and TheMac^.Channels[FindChannel(5500)].Disabled,
    'ath11k mac: 5260 MHz under the DFS rule has radar, 5180 MHz 23 dBm and no 160 MHz, 5500 MHz no rule');
  Check(TheMac^.Channels[FindChannel(5955)].NoInitiatingRadiation and
    TheMac^.Channels[FindChannel(6425 - 10)].Disabled = False,
    'ath11k mac: the 6 GHz indoor client rule is taken, its channels passive');
  Ath11kMacCapabilities(TheMac^, Capabilities);
  Check((Capabilities.Bands[0].ChannelCount = 13) and (Capabilities.Bands[0].RateCount = 12) and
    (Capabilities.Bands[0].Rates[2] = 11) and (Capabilities.Bands[1].RateCount = 8) and
    (Capabilities.Bands[1].Rates[0] = 12) and
    ((Capabilities.Bands[1].ChannelFlags[4] and (BandChannelDfs or BandChannelPassive)) =
    (BandChannelDfs or BandChannelPassive)),
    'ath11k mac: the wireless layer is given 13 channels at 2.4 GHz with 12 rates, 5 GHz from 6 Mbit/s, 5260 DFS');
  { ath11k_mac_op_start, as Linux sends it on a WCN6855 with no spoofing
    service. }
  Model.Commands := '';
  Check(Ath11kMacStart(TheMac^) = 0, 'ath11k mac: the radio starts');
  Expected := Hex(WmiPdevSetParamCmdid) + '/' + Hex(WmiPdevParamPmfQos) + ' ' +
    Hex(WmiPdevSetParamCmdid) + '/' + Hex(WmiPdevParamDynamicBw) + ' ' +
    Hex(WmiPdevSetParamCmdid) + '/' + Hex(WmiPdevParamArpAcOverride) + ' ' +
    Hex(WmiPdevDfsPhyerrOffloadEnableCmdid) + ' ' +
    Hex(WmiPdevSetParamCmdid) + '/' + Hex(WmiPdevParamMeshMcastEnable) + ' ' +
    Hex(WmiPdevSetParamCmdid) + '/' + Hex(WmiPdevParamTxChainMask) + ' ' +
    Hex(WmiPdevSetParamCmdid) + '/' + Hex(WmiPdevParamRxChainMask) + ' ' +
    Hex(WmiScanChanListCmdid) + ' ' + Hex(WmiLroConfigCmdid) + ' ' +
    Hex(WmiPdevSetParamCmdid) + '/' + Hex(WmiPdevParamIdlePsConfig) + ' ';
  Check(Model.Commands = Expected, 'ath11k mac: ath11k_mac_op_start''s commands in Linux''s order');
  if Model.Commands <> Expected then
    WriteLn('  ours: ', Model.Commands, LineEnding, '  Linux: ', Expected);
  Check(Ath11kMacStart(TheMac^) <> 0, 'ath11k mac: a second start is refused');
  Model.Commands := '';
  Check((Ath11kMacAddStation(TheMac^) = 0) and (TheMac^.VdevId = 0), 'ath11k mac: the station''s vdev is 0');
  Expected := Hex(WmiVdevCreateCmdid) + ' ' +
    Hex(WmiVdevSetParamCmdid) + '/' + Hex(WmiVdevParamTxEncapType) + ' ' +
    Hex(WmiVdevSetParamCmdid) + '/' + Hex(WmiVdevParamRxDecapType) + ' ' +
    Hex(WmiVdevSetParamCmdid) + '/' + Hex(WmiVdevParamNss) + ' ' +
    Hex(WmiStaPowersaveParamCmdid) + '/' + Hex(WmiStaPsParamRxWakePolicy) + ' ' +
    Hex(WmiStaPowersaveParamCmdid) + '/' + Hex(WmiStaPsParamTxWakeThreshold) + ' ' +
    Hex(WmiStaPowersaveParamCmdid) + '/' + Hex(WmiStaPsParamPspollCount) + ' ' +
    Hex(WmiStaPowersaveModeCmdid) + ' ' +
    Hex(WmiVdevSetParamCmdid) + '/' + Hex(WmiVdevParamRtsThreshold) + ' ';
  Check(Model.Commands = Expected, 'ath11k mac: ath11k_mac_op_add_interface''s commands for a station');
  if Model.Commands <> Expected then
    WriteLn('  ours: ', Model.Commands, LineEnding, '  Linux: ', Expected);
  { A scan the firmware starts, a beacon in it, its completion. }
  FillChar(Request, SizeOf(Request), 0);
  Request.ChannelCount := 3;
  Request.Frequencies[0] := 2412;
  Request.Frequencies[1] := 2437;
  Request.Frequencies[2] := 5180;
  Model.Commands := '';
  Check(Ath11kMacStartScan(TheMac^, Request) and (TheMac^.ScanState = Ath11kScanRunning) and
    (TheMac^.ScanDeadline > Model.Clock), 'ath11k mac: a scan the firmware started runs, its timeout armed');
  Check(Model.Commands = Hex(WmiStartScanCmdid) + ' ', 'ath11k mac: the scan is one start scan command');
  Check(not Ath11kMacStartScan(TheMac^, Request), 'ath11k mac: a second scan while one runs is refused (-EBUSY)');
  SendScanEvent(WmiScanEventForeignChan, 0, 2437);
  Check(TheMac^.ScanChannel = 2437, 'ath11k mac: the foreign channel event gives the channel scanned');
  SendBeacon;
  Check((Model.FramesSeen = 1) and (Model.LastFrequency = 2437) and (Model.LastSignal = 40 - 95) and
    (Model.LastRate = 10) and (Model.LastLength = 36) and (Model.LastFrame[0] = $80) and (Model.LastFlags = 0),
    'ath11k mac: the beacon reaches the wireless layer on 2437 MHz at -55 dBm, 1 Mbit/s, unchanged');
  SendScanEvent(WmiScanEventCompleted, WmiScanReasonCompleted, 0);
  Check((Model.Finished = 1) and not Model.FinishedAborted and (TheMac^.ScanState = Ath11kScanIdle) and
    (TheMac^.ScanDeadline = 0), 'ath11k mac: the completed event ends the scan, not aborted');
  SendScanEvent(WmiScanEventCompleted, WmiScanReasonCompleted, 0);
  Check(Model.Finished = 1, 'ath11k mac: a completed event with no scan running is only reported');
  { One cancelled: the stop command, the firmware's cancelled completion. }
  Check(Ath11kMacStartScan(TheMac^, Request), 'ath11k mac: a second scan starts');
  Model.Commands := '';
  Ath11kMacCancelScan(TheMac^);
  Check((Model.Commands = Hex(WmiStopScanCmdid) + ' ') and (Model.Finished = 2) and Model.FinishedAborted and
    (TheMac^.ScanState = Ath11kScanIdle), 'ath11k mac: a cancelled scan is stopped and ends aborted');
  { The timeout of a scan whose completion never comes. }
  Check(Ath11kMacStartScan(TheMac^, Request), 'ath11k mac: a third scan starts');
  Model.ScanBehaviour := 1;
  Model.Clock := TheMac^.ScanDeadline;
  Ath11kMacPoll(TheMac^);
  Check((Model.Finished = 3) and Model.FinishedAborted and (TheMac^.ScanState = Ath11kScanIdle),
    'ath11k mac: a scan past its time is aborted, and ended after the 3 s of ath11k_scan_stop without an answer');
  { A scan the firmware never starts: 1 s, then stopped, refused. }
  Model.Commands := '';
  Check(not Ath11kMacStartScan(TheMac^, Request) and (TheMac^.ScanState = Ath11kScanIdle) and
    (Model.Finished = 4) and Model.FinishedAborted,
    'ath11k mac: a scan with no started event fails after ath11k_start_scan''s wait, the stop sent');
  Check(Model.Commands = Hex(WmiStartScanCmdid) + ' ' + Hex(WmiStopScanCmdid) + ' ',
    'ath11k mac: start, then the stop of ath11k_scan_stop');
  Dispose(Info);
  Dispose(TheMac);
  Dispose(Wmi);
  Dispose(Htc);
end;

end.
