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
  The WMI events of a station (Linux 7.3.7's wmi.c), as the ath11k_pull_*
  functions read them: scan events, management frames received (the
  frame's place in the event), management TX completions, vdev start
  responses, vdev stopped and deleted, peer deleted, key installed,
  peer association confirmed, roaming (beacon miss), peer kick-out, and
  the regulatory channel lists of WMI_REG_CHAN_LIST_CC(_EXT)_EVENTID
  with their rules. Pure; Table is the caller's WMI_TAG_MAX pointers for
  ath11k_wmi_tlv_parse_alloc. The host test runs Linux's own pull
  functions on the same events (qualcomm_wmi_event_trace.py).
}
unit QualcommWireless.WmiEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Wmi;

type
  TAth11kRegulatoryRules = array[0..MaxRegRules - 1] of TCurRegRule;
  T6GhzRegulatoryRules = array[0..Max6ghzRegRules - 1] of TCurRegRule;

  { struct cur_regulatory_info with the rules in place of their pointers. }
  TAth11kRegulatoryInfo = record
    StatusCode: LongWord;
    NumPhy: Byte;
    PhyId: Byte;
    RegulatoryDomainPair: Word;
    CountryCode: Word;
    Alpha2: array[0..RegAlpha2Len] of Char;
    DfsRegion: LongWord;
    PhyBitmap: LongWord;
    MinimumBandwidth2Ghz, MaximumBandwidth2Ghz: LongWord;
    MinimumBandwidth5Ghz, MaximumBandwidth5Ghz: LongWord;
    Rule2GhzCount, Rule5GhzCount: LongWord;
    Rules2Ghz, Rules5Ghz: TAth11kRegulatoryRules;
    IsExtended: Boolean;
    ClientType: LongWord;
    RnrTpeUsable: Boolean;
    UnspecifiedApUsable: Boolean;
    DomainCode6GhzAp: array[0..WmiRegCurrentMaxApType - 1] of Byte;
    DomainCode6GhzClient: array[0..WmiRegCurrentMaxApType - 1, 0..WmiRegMaxClientType - 1] of Byte;
    DomainCode6GhzSuperId: LongWord;
    MinimumBandwidth6GhzAp, MaximumBandwidth6GhzAp: array[0..WmiRegCurrentMaxApType - 1] of LongWord;
    MinimumBandwidth6GhzClient, MaximumBandwidth6GhzClient:
      array[0..WmiRegCurrentMaxApType - 1, 0..WmiRegMaxClientType - 1] of LongWord;
    Rule6GhzApCount: array[0..WmiRegCurrentMaxApType - 1] of LongWord;
    Rule6GhzClientCount: array[0..WmiRegCurrentMaxApType - 1, 0..WmiRegMaxClientType - 1] of LongWord;
    Rules6GhzAp: array[0..WmiRegCurrentMaxApType - 1] of T6GhzRegulatoryRules;
    Rules6GhzClient: array[0..WmiRegCurrentMaxApType - 1, 0..WmiRegMaxClientType - 1] of T6GhzRegulatoryRules;
  end;
  PAth11kRegulatoryInfo = ^TAth11kRegulatoryInfo;

{ ath11k_pull_scan_ev. }
function Ath11kPullScanEvent(Data: PByte; Length: LongWord; Table: PPointer; out Event: TWmiScanEvent): Integer;
{ ath11k_pull_mgmt_rx_params_tlv: the header, and where the frame is in
  Data (FrameOffset, Header.BufLen bytes). }
function Ath11kPullManagementReceive(Data: PByte; Length: LongWord; out Header: TMgmtRxEventParams;
  out FrameOffset: LongWord): Integer;
{ ath11k_pull_mgmt_tx_compl_param_tlv. }
function Ath11kPullManagementTransmitCompletion(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiMgmtTxComplEvent): Integer;
{ ath11k_pull_vdev_start_resp_tlv. }
function Ath11kPullVdevStartResponse(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiVdevStartRespEvent): Integer;
{ ath11k_pull_vdev_stopped_param_tlv. }
function Ath11kPullVdevStopped(Data: PByte; Length: LongWord; Table: PPointer; out VdevId: LongWord): Integer;
{ ath11k_pull_vdev_del_resp_ev. }
function Ath11kPullVdevDeleteResponse(Data: PByte; Length: LongWord; Table: PPointer; out VdevId: LongWord): Integer;
{ ath11k_pull_peer_del_resp_ev. }
function Ath11kPullPeerDeleteResponse(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiPeerDeleteRespEvent): Integer;
{ ath11k_pull_vdev_install_key_compl_ev (the address copied, not pointed at). }
function Ath11kPullInstallKeyComplete(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiVdevInstallKeyComplEvent): Integer;
{ ath11k_pull_peer_assoc_conf_ev. }
function Ath11kPullPeerAssocConfirm(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiPeerAssocConfEvent): Integer;
{ ath11k_pull_roam_ev. }
function Ath11kPullRoamEvent(Data: PByte; Length: LongWord; Table: PPointer; out Event: TWmiRoamEvent): Integer;
{ ath11k_pull_peer_sta_kickout_ev. }
function Ath11kPullPeerKickout(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiPeerStaKickoutEvent): Integer;
{ ath11k_pull_reg_chan_list_update_ev (Extended False) and
  ath11k_pull_reg_chan_list_ext_update_ev (True). }
function Ath11kPullRegulatoryChannelList(Data: PByte; Length: LongWord; Table: PPointer; Extended: Boolean;
  out Info: TAth11kRegulatoryInfo): Integer;
{ ath11k_wmi_cc_setting_code_to_reg. }
function Ath11kRegulatoryStatusCode(Code: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

const
  TlvHeaderSize = 4;

function Shift(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask and 1) = 0 do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

function FieldGet(Mask, Value: LongWord): LongWord;
begin
  Result := (Value and Mask) shr Shift(Mask);
end;

function Fetch(Data: PByte; Length: LongWord; Table: PPointer; Tag: LongWord; out Fixed: Pointer): Integer;
begin
  Fixed := nil;
  Result := Ath11kWmiTlvParse(Data, Length, Table);
  if Result <> 0 then
    Exit;
  Fixed := Table[Tag];
  if Fixed = nil then
    Result := Ath11kWmiErrorProtocol;
end;

function Ath11kPullScanEvent(Data: PByte; Length: LongWord; Table: PPointer; out Event: TWmiScanEvent): Integer;
var
  Fixed: PWmiScanEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagScanEvent, Pointer(Fixed));
  if Result = 0 then
    Event := Fixed^;
end;

type
  TManagementParse = record
    Fixed: PWmiMgmtRxHdr;
    Frame: PByte;
    FrameDone: Boolean;
  end;
  PManagementParse = ^TManagementParse;

{ ath11k_wmi_tlv_mgmt_rx_parse. }
function ManagementVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Parse: PManagementParse;
begin
  Parse := PManagementParse(Context);
  case Tag of
    WmiTagMgmtRxHdr: Parse^.Fixed := PWmiMgmtRxHdr(Data);
    WmiTagArrayByte:
      if not Parse^.FrameDone then
      begin
        Parse^.Frame := Data;
        Parse^.FrameDone := True;
      end;
  end;
  Result := 0;
end;

function Ath11kPullManagementReceive(Data: PByte; Length: LongWord; out Header: TMgmtRxEventParams;
  out FrameOffset: LongWord): Integer;
var
  Parse: TManagementParse;
  Event: PWmiMgmtRxHdr;
  Index: Integer;
begin
  FillChar(Header, SizeOf(Header), 0);
  FrameOffset := 0;
  FillChar(Parse, SizeOf(Parse), 0);
  Result := Ath11kWmiTlvWalk(Data, Length, @ManagementVisit, @Parse);
  if Result <> 0 then
    Exit;
  Event := Parse.Fixed;
  if (Event = nil) or (Parse.Frame = nil) then
    Exit(Ath11kWmiErrorProtocol);
  { u8 pdev_id, u32 rssi_ctl[] into u8 rssi_ctl[]: truncated as C does. }
  Header.PdevId := Byte(Event^.PdevId);
  Header.ChanFreq := Event^.ChanFreq;
  Header.Channel := Event^.Channel;
  Header.Snr := Event^.Snr;
  Header.Rate := Event^.Rate;
  Header.PhyMode := Event^.PhyMode;
  Header.BufLen := Event^.BufLen;
  Header.Status := LongInt(Event^.Status);
  Header.Flags := Event^.Flags;
  Header.Rssi := Event^.Rssi;
  Header.TsfDelta := Event^.TsfDelta;
  { memcpy(hdr->rssi_ctl, ev->rssi_ctl, sizeof(hdr->rssi_ctl)): the first
    four bytes of the u32 array. }
  for Index := 0 to 3 do
    Header.RssiCtl[Index] := PByte(@Event^.RssiCtl[0])[Index];
  if QWord(Length) < QWord(Parse.Frame - Data) + Header.BufLen then
    Exit(Ath11kWmiErrorProtocol);
  FrameOffset := LongWord(Parse.Frame - Data);
end;

function Ath11kPullManagementTransmitCompletion(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiMgmtTxComplEvent): Integer;
var
  Fixed: PWmiMgmtTxComplEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagMgmtTxComplEvent, Pointer(Fixed));
  if Result <> 0 then
    Exit;
  Event.PdevId := Fixed^.PdevId;
  Event.DescId := Fixed^.DescId;
  Event.Status := Fixed^.Status;
  Event.AckRssi := Fixed^.AckRssi;
end;

function Ath11kPullVdevStartResponse(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiVdevStartRespEvent): Integer;
var
  Fixed: PWmiVdevStartRespEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagVdevStartResponseEvent, Pointer(Fixed));
  if Result = 0 then
    Event := Fixed^;
end;

function Ath11kPullVdevStopped(Data: PByte; Length: LongWord; Table: PPointer; out VdevId: LongWord): Integer;
var
  Fixed: PWmiVdevStoppedEvent;
begin
  VdevId := 0;
  Result := Fetch(Data, Length, Table, WmiTagVdevStoppedEvent, Pointer(Fixed));
  if Result = 0 then
    VdevId := Fixed^.VdevId;
end;

function Ath11kPullVdevDeleteResponse(Data: PByte; Length: LongWord; Table: PPointer; out VdevId: LongWord): Integer;
var
  Fixed: PWmiVdevDeleteRespEvent;
begin
  VdevId := 0;
  Result := Fetch(Data, Length, Table, WmiTagVdevDeleteRespEvent, Pointer(Fixed));
  if Result = 0 then
    VdevId := Fixed^.VdevId;
end;

function Ath11kPullPeerDeleteResponse(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiPeerDeleteRespEvent): Integer;
var
  Fixed: PWmiPeerDeleteRespEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagPeerDeleteRespEvent, Pointer(Fixed));
  if Result <> 0 then
    Exit;
  Event.VdevId := Fixed^.VdevId;
  MoveMemory(@Event.PeerMacaddr.Addr[0], @Fixed^.PeerMacaddr.Addr[0], 6);
end;

function Ath11kPullInstallKeyComplete(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiVdevInstallKeyComplEvent): Integer;
var
  Fixed: PWmiVdevInstallKeyComplEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagVdevInstallKeyCompleteEvent, Pointer(Fixed));
  if Result <> 0 then
    Exit;
  Event.VdevId := Fixed^.VdevId;
  MoveMemory(@Event.PeerMacaddr.Addr[0], @Fixed^.PeerMacaddr.Addr[0], 6);
  Event.KeyIdx := Fixed^.KeyIdx;
  Event.KeyFlags := Fixed^.KeyFlags;
  Event.Status := Fixed^.Status;
end;

function Ath11kPullPeerAssocConfirm(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiPeerAssocConfEvent): Integer;
var
  Fixed: PWmiPeerAssocConfEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagPeerAssocConfEvent, Pointer(Fixed));
  if Result <> 0 then
    Exit;
  Event.VdevId := Fixed^.VdevId;
  MoveMemory(@Event.PeerMacaddr.Addr[0], @Fixed^.PeerMacaddr.Addr[0], 6);
end;

function Ath11kPullRoamEvent(Data: PByte; Length: LongWord; Table: PPointer; out Event: TWmiRoamEvent): Integer;
var
  Fixed: PWmiRoamEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagRoamEvent, Pointer(Fixed));
  if Result = 0 then
    Event := Fixed^;
end;

function Ath11kPullPeerKickout(Data: PByte; Length: LongWord; Table: PPointer;
  out Event: TWmiPeerStaKickoutEvent): Integer;
var
  Fixed: PWmiPeerStaKickoutEvent;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := Fetch(Data, Length, Table, WmiTagPeerStaKickoutEvent, Pointer(Fixed));
  if Result = 0 then
    MoveMemory(@Event.PeerMacaddr.Addr[0], @Fixed^.PeerMacaddr.Addr[0], 6);
end;

function Ath11kRegulatoryStatusCode(Code: LongWord): LongWord;
begin
  case Code of
    WmiRegSetCcStatusPass: Result := RegSetCcStatusPass;
    WmiRegCurrentAlpha2NotFound: Result := RegCurrentAlpha2NotFound;
    WmiRegInitAlpha2NotFound: Result := RegInitAlpha2NotFound;
    WmiRegSetCcChangeNotAllowed: Result := RegSetCcChangeNotAllowed;
    WmiRegSetCcStatusNoMemory: Result := RegSetCcStatusNoMemory;
  else
    Result := RegSetCcStatusFail;
  end;
end;

{ create_reg_rules_from_wmi. }
procedure CopyRules(Source: PWmiRegulatoryRuleStruct; Count: LongWord; Target: PCurRegRule);
var
  Index: LongWord;
begin
  Index := 0;
  while Index < Count do
  begin
    FillChar(Target[Index], SizeOf(TCurRegRule), 0);
    Target[Index].StartFreq := FieldGet(RegRuleStartFreq, Source[Index].FreqInfo);
    Target[Index].EndFreq := FieldGet(RegRuleEndFreq, Source[Index].FreqInfo);
    Target[Index].MaxBw := FieldGet(RegRuleMaxBw, Source[Index].BwPwrInfo);
    Target[Index].RegPower := FieldGet(RegRuleRegPwr, Source[Index].BwPwrInfo);
    Target[Index].AntGain := FieldGet(RegRuleAntGain, Source[Index].BwPwrInfo);
    Target[Index].Flags := FieldGet(RegRuleFlags, Source[Index].FlagInfo);
    Inc(Index);
  end;
end;

{ create_ext_reg_rules_from_wmi. }
procedure CopyExtendedRules(Source: PWmiRegulatoryExtRule; Count: LongWord; Target: PCurRegRule);
var
  Index: LongWord;
begin
  Index := 0;
  while Index < Count do
  begin
    FillChar(Target[Index], SizeOf(TCurRegRule), 0);
    Target[Index].StartFreq := FieldGet(RegRuleStartFreq, Source[Index].FreqInfo);
    Target[Index].EndFreq := FieldGet(RegRuleEndFreq, Source[Index].FreqInfo);
    Target[Index].MaxBw := FieldGet(RegRuleMaxBw, Source[Index].BwPwrInfo);
    Target[Index].RegPower := FieldGet(RegRuleRegPwr, Source[Index].BwPwrInfo);
    Target[Index].AntGain := FieldGet(RegRuleAntGain, Source[Index].BwPwrInfo);
    Target[Index].Flags := FieldGet(RegRuleFlags, Source[Index].FlagInfo);
    Target[Index].PsdFlag := FieldGet(RegRulePsdInfo, Source[Index].PsdPowerInfo) <> 0;
    Target[Index].PsdEirp := ShortInt(FieldGet(RegRulePsdEirp, Source[Index].PsdPowerInfo));
    Inc(Index);
  end;
end;

function PullBasic(Data: PByte; Length: LongWord; Table: PPointer; out Info: TAth11kRegulatoryInfo): Integer;
var
  Header: PWmiRegChanListCcEvent;
  Rules: PWmiRegulatoryRuleStruct;
begin
  Result := Fetch(Data, Length, Table, WmiTagRegChanListCcEvent, Pointer(Header));
  if Result <> 0 then
    Exit;
  Info.Rule2GhzCount := Header^.Num2ghzRegRules;
  Info.Rule5GhzCount := Header^.Num5ghzRegRules;
  if Info.Rule2GhzCount + Info.Rule5GhzCount = 0 then
    Exit(Ath11kWmiErrorInvalid);
  { The fixed arrays hold MAX_REG_RULES (Linux allocates what is said). }
  if (Info.Rule2GhzCount > MaxRegRules) or (Info.Rule5GhzCount > MaxRegRules) then
    Exit(Ath11kWmiErrorInvalid);
  MoveMemory(@Info.Alpha2[0], @Header^.Alpha2, RegAlpha2Len);
  Info.DfsRegion := Header^.DfsRegion;
  Info.PhyBitmap := Header^.Phybitmap;
  Info.NumPhy := Byte(Header^.NumPhy);
  Info.PhyId := Byte(Header^.PhyId);
  Info.CountryCode := Word(Header^.CountryId);
  Info.RegulatoryDomainPair := Word(Header^.DomainCode);
  Info.StatusCode := Ath11kRegulatoryStatusCode(Header^.StatusCode);
  Info.IsExtended := False;
  Info.MinimumBandwidth2Ghz := Header^.MinBw2ghz;
  Info.MaximumBandwidth2Ghz := Header^.MaxBw2ghz;
  Info.MinimumBandwidth5Ghz := Header^.MinBw5ghz;
  Info.MaximumBandwidth5Ghz := Header^.MaxBw5ghz;
  Rules := PWmiRegulatoryRuleStruct(PByte(Header) + SizeOf(TWmiRegChanListCcEvent) + TlvHeaderSize);
  if Info.Rule2GhzCount > 0 then
    CopyRules(Rules, Info.Rule2GhzCount, @Info.Rules2Ghz[0]);
  if Info.Rule5GhzCount > 0 then
    CopyRules(Rules + Info.Rule2GhzCount, Info.Rule5GhzCount, @Info.Rules5Ghz[0]);
end;

function PullExtended(Data: PByte; Length: LongWord; Table: PPointer; out Info: TAth11kRegulatoryInfo): Integer;
var
  Event: PWmiRegChanListCcExtEvent;
  Rules: PWmiRegulatoryExtRule;
  Total, Invalid, Index: LongWord;
  ApType, Client: Integer;
begin
  Result := Fetch(Data, Length, Table, WmiTagRegChanListCcExtEvent, Pointer(Event));
  if Result <> 0 then
    Exit;
  Info.Rule2GhzCount := Event^.Num2ghzRegRules;
  Info.Rule5GhzCount := Event^.Num5ghzRegRules;
  Info.Rule6GhzApCount[WmiRegIndoorAp] := Event^.Num6ghzRegRulesApLpi;
  Info.Rule6GhzApCount[WmiRegStandardPowerAp] := Event^.Num6ghzRegRulesApSp;
  Info.Rule6GhzApCount[WmiRegVeryLowPowerAp] := Event^.Num6ghzRegRulesApVlp;
  for Client := 0 to WmiRegMaxClientType - 1 do
  begin
    Info.Rule6GhzClientCount[WmiRegIndoorAp, Client] := Event^.Num6ghzRegRulesClientLpi[Client];
    Info.Rule6GhzClientCount[WmiRegStandardPowerAp, Client] := Event^.Num6ghzRegRulesClientSp[Client];
    Info.Rule6GhzClientCount[WmiRegVeryLowPowerAp, Client] := Event^.Num6ghzRegRulesClientVlp[Client];
  end;
  if (Info.Rule2GhzCount > MaxRegRules) or (Info.Rule5GhzCount > MaxRegRules) then
    Exit(Ath11kWmiErrorInvalid);
  Total := Info.Rule2GhzCount + Info.Rule5GhzCount;
  for ApType := 0 to WmiRegCurrentMaxApType - 1 do
  begin
    if Info.Rule6GhzApCount[ApType] > Max6ghzRegRules then
      Exit(Ath11kWmiErrorInvalid);
    Inc(Total, Info.Rule6GhzApCount[ApType]);
  end;
  for Client := 0 to WmiRegMaxClientType - 1 do
    for ApType := 0 to WmiRegCurrentMaxApType - 1 do
    begin
      Inc(Total, Info.Rule6GhzClientCount[ApType, Client]);
      if Info.Rule6GhzClientCount[ApType, Client] > Max6ghzRegRules then
        Exit(Ath11kWmiErrorInvalid);
    end;
  if Total = 0 then
    Exit(Ath11kWmiErrorInvalid);
  MoveMemory(@Info.Alpha2[0], @Event^.Alpha2, RegAlpha2Len);
  Info.DfsRegion := Event^.DfsRegion;
  Info.PhyBitmap := Event^.Phybitmap;
  Info.NumPhy := Byte(Event^.NumPhy);
  Info.PhyId := Byte(Event^.PhyId);
  Info.CountryCode := Word(Event^.CountryId);
  Info.RegulatoryDomainPair := Word(Event^.DomainCode);
  Info.StatusCode := Ath11kRegulatoryStatusCode(Event^.StatusCode);
  Info.IsExtended := True;
  Info.MinimumBandwidth2Ghz := Event^.MinBw2ghz;
  Info.MaximumBandwidth2Ghz := Event^.MaxBw2ghz;
  Info.MinimumBandwidth5Ghz := Event^.MinBw5ghz;
  Info.MaximumBandwidth5Ghz := Event^.MaxBw5ghz;
  Info.MinimumBandwidth6GhzAp[WmiRegIndoorAp] := Event^.MinBw6ghzApLpi;
  Info.MaximumBandwidth6GhzAp[WmiRegIndoorAp] := Event^.MaxBw6ghzApLpi;
  Info.MinimumBandwidth6GhzAp[WmiRegStandardPowerAp] := Event^.MinBw6ghzApSp;
  Info.MaximumBandwidth6GhzAp[WmiRegStandardPowerAp] := Event^.MaxBw6ghzApSp;
  Info.MinimumBandwidth6GhzAp[WmiRegVeryLowPowerAp] := Event^.MinBw6ghzApVlp;
  Info.MaximumBandwidth6GhzAp[WmiRegVeryLowPowerAp] := Event^.MaxBw6ghzApVlp;
  for Client := 0 to WmiRegMaxClientType - 1 do
  begin
    Info.MinimumBandwidth6GhzClient[WmiRegIndoorAp, Client] := Event^.MinBw6ghzClientLpi[Client];
    Info.MaximumBandwidth6GhzClient[WmiRegIndoorAp, Client] := Event^.MaxBw6ghzClientLpi[Client];
    Info.MinimumBandwidth6GhzClient[WmiRegStandardPowerAp, Client] := Event^.MinBw6ghzClientSp[Client];
    Info.MaximumBandwidth6GhzClient[WmiRegStandardPowerAp, Client] := Event^.MaxBw6ghzClientSp[Client];
    Info.MinimumBandwidth6GhzClient[WmiRegVeryLowPowerAp, Client] := Event^.MinBw6ghzClientVlp[Client];
    Info.MaximumBandwidth6GhzClient[WmiRegVeryLowPowerAp, Client] := Event^.MaxBw6ghzClientVlp[Client];
  end;
  Rules := PWmiRegulatoryExtRule(PByte(Event) + SizeOf(TWmiRegChanListCcExtEvent) + TlvHeaderSize);
  if Info.Rule2GhzCount > 0 then
    CopyExtendedRules(Rules, Info.Rule2GhzCount, @Info.Rules2Ghz[0]);
  Inc(Rules, Info.Rule2GhzCount);
  { 6 GHz rules some firmware repeats in the 5 GHz list are left out. }
  Invalid := 0;
  Index := 0;
  while Index < Info.Rule5GhzCount do
  begin
    if FieldGet(RegRuleStartFreq, Rules[Index].FreqInfo) >= Ath11kMin6gFreq then
      Inc(Invalid);
    Inc(Index);
  end;
  Info.Rule5GhzCount := Info.Rule5GhzCount - Invalid;
  if Info.Rule5GhzCount > 0 then
    CopyExtendedRules(Rules, Info.Rule5GhzCount, @Info.Rules5Ghz[0]);
  Inc(Rules, Info.Rule5GhzCount + Invalid);
  for ApType := 0 to WmiRegCurrentMaxApType - 1 do
  begin
    CopyExtendedRules(Rules, Info.Rule6GhzApCount[ApType], @Info.Rules6GhzAp[ApType][0]);
    Inc(Rules, Info.Rule6GhzApCount[ApType]);
  end;
  for ApType := 0 to WmiRegCurrentMaxApType - 1 do
    for Client := 0 to WmiRegMaxClientType - 1 do
    begin
      CopyExtendedRules(Rules, Info.Rule6GhzClientCount[ApType, Client], @Info.Rules6GhzClient[ApType, Client][0]);
      Inc(Rules, Info.Rule6GhzClientCount[ApType, Client]);
    end;
  Info.ClientType := Event^.ClientType;
  Info.RnrTpeUsable := Event^.RnrTpeUsable <> 0;
  Info.UnspecifiedApUsable := Event^.UnspecifiedApUsable <> 0;
  Info.DomainCode6GhzAp[WmiRegIndoorAp] := Byte(Event^.DomainCode6ghzApLpi);
  Info.DomainCode6GhzAp[WmiRegStandardPowerAp] := Byte(Event^.DomainCode6ghzApSp);
  Info.DomainCode6GhzAp[WmiRegVeryLowPowerAp] := Byte(Event^.DomainCode6ghzApVlp);
  for Client := 0 to WmiRegMaxClientType - 1 do
  begin
    Info.DomainCode6GhzClient[WmiRegIndoorAp, Client] := Byte(Event^.DomainCode6ghzClientLpi[Client]);
    Info.DomainCode6GhzClient[WmiRegStandardPowerAp, Client] := Byte(Event^.DomainCode6ghzClientSp[Client]);
    Info.DomainCode6GhzClient[WmiRegVeryLowPowerAp, Client] := Byte(Event^.DomainCode6ghzClientVlp[Client]);
  end;
  Info.DomainCode6GhzSuperId := Event^.DomainCode6ghzSuperId;
end;

function Ath11kPullRegulatoryChannelList(Data: PByte; Length: LongWord; Table: PPointer; Extended: Boolean;
  out Info: TAth11kRegulatoryInfo): Integer;
begin
  FillChar(Info, SizeOf(Info), 0);
  if Extended then
    Result := PullExtended(Data, Length, Table, Info)
  else
    Result := PullBasic(Data, Length, Table, Info);
end;

end.
