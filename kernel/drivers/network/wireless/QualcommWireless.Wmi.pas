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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/wmi.c and
  hw.c's wmi_init_config operations, licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  ath11k's WMI (wmi.c) up to the unified ready event: attach and the
  control services of every radio over HTC, the command header and send
  with the wait for credits, the TLV walk with wmi.c's minimum lengths
  (generated), the service ready, service ready ext and ext2, service
  available and ready events into the target's capabilities, the radios
  (pdevs), the regulatory capabilities and the preferred hardware mode,
  the init command with hw.c's resource configuration, and the set
  hardware mode command. Other events go to the platform's handler.
  Every layout is QualcommWireless.WmiDefinitions' (gcc's offsets of
  wmi.h). Pure.
}
unit QualcommWireless.Wmi;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions,
  QualcommWireless.Htc;

const
  Ath11kWmiErrorInvalid = -22;
  Ath11kWmiErrorProtocol = -71;
  Ath11kWmiErrorNoBuffers = -105;
  Ath11kWmiErrorNoMemory = -12;
  Ath11kWmiErrorTimedOut = -110;
  Ath11kWmiErrorTryAgain = -11;
  Ath11kWmiErrorShutdown = -108;
  { The largest command the driver sends (the init command with every
    memory chunk). }
  Ath11kWmiMaximumCommand = 2048;
  Ath11kWmiServiceWords = (WmiMaxExt2Service + 31) div 32;
  { The phys of every hardware mode the firmware lists. }
  Ath11kWmiMaximumMacPhys = 16;

type
  { struct ath11k_band_cap (core.h). }
  TAth11kBandCapabilities = record
    PhyId: LongWord;
    MaximumBandwidth: LongWord;
    HtCapabilities: LongWord;
    HeCapabilities: array[0..1] of LongWord;
    HeMcs: LongWord;
    HePhyCapabilities: array[0..PsocHostMaxPhySize - 1] of LongWord;
    HePpeThresholds: TAth11kPpeThreshold;
    He6GhzCapabilities: Word;
  end;

  { struct ath11k_pdev_cap and the pdev's id and address. }
  TAth11kPdevCapabilities = record
    PdevId: LongWord;
    SupportedBands: LongWord;
    AmpduDensity: LongWord;
    VhtCapabilities: LongWord;
    VhtMcs: LongWord;
    HeMcs: LongWord;
    TransmitChainMask: LongWord;
    ReceiveChainMask: LongWord;
    TransmitChainMaskShift: LongWord;
    ReceiveChainMaskShift: LongWord;
    Bands: array[0..NumNl80211Bands - 1] of TAth11kBandCapabilities;
    NssRatioEnabled: Boolean;
    NssRatioInfo: Byte;
    MacAddress: array[0..5] of Byte;
  end;

  { struct ath11k_dbring_cap. }
  TAth11kDirectBufferCapability = record
    Id, PdevId, MinimumElements, MinimumBufferSize, MinimumBufferAlignment: LongWord;
  end;

  { What wmi.c's events hand the rest of the driver: an event not handled
    here (Id is its WMI_*_EVENTID, Data its TLVs). }
  TAth11kWmiEvent = procedure(Context: Pointer; Id: LongWord; Data: PByte; Length: LongWord);

  TAth11kWmiPlatform = record
    Context: Pointer;
    Event: TAth11kWmiEvent;
  end;

  { struct ath11k_wmi_base with what wmi.c keeps of ab. }
  TAth11kWmi = record
    Platform: TAth11kWmiPlatform;
    Htc: PAth11kHtc;
    CreditFlow: Boolean;
    SinglePdevOnly: Boolean;
    MaximumRadios: LongWord;
    Endpoints: array[0..MaxRadios - 1] of Integer;
    MaximumMessageLength: array[0..MaxRadios - 1] of LongWord;
    ServiceMap: array[0..Ath11kWmiServiceWords - 1] of LongWord;
    ServiceReady: Boolean;
    UnifiedReady: Boolean;
    CrashFlush: Boolean;
    PreferredHardwareMode: LongWord;
    ResourceConfiguration: TTargetResourceConfig;
    TargetCapabilities: TAth11kTargCap;
    ServiceExtParameters: TAth11kServiceExtParam;
    RadioCount: Integer;
    Pdevs: array[0..MaxRadios - 1] of TAth11kPdevCapabilities;
    TargetPdevCount: Integer;
    { core.h keeps these as u8. }
    TargetPdevIds: array[0..MaxRadios - 1] of record
      SupportedBands: Byte;
      PdevId: Byte;
    end;
    HalRegisterCapabilities: array[0..MaxRadios - 1] of TAth11kHalRegCapabilitiesExt;
    DirectBufferCount: Integer;
    DirectBuffers: array[0..15] of TAth11kDirectBufferCapability;
    MacAddress: array[0..5] of Byte;
    PdevsMacAddressValid: Boolean;
    PacketLogChecksum: LongWord;
    LastError: Integer;
    { The service ready ext event's copy of the mac_phy capabilities
      (Linux's kzalloc_objs for the event). }
    MacPhyCaps: array[0..Ath11kWmiMaximumMacPhys - 1] of TWmiMacPhyCapabilities;
    Command: array[0..Ath11kWmiMaximumCommand - 1] of Byte;
  end;
  PAth11kWmi = ^TAth11kWmi;

  { The TLV walk's callback (ath11k_wmi_tlv_iter). }
  TAth11kWmiTlvVisit = function(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;

{ ath11k_wmi_attach. }
procedure Ath11kWmiAttach(var Wmi: TAth11kWmi; const Platform: TAth11kWmiPlatform; Htc: PAth11kHtc;
  CreditFlow, SinglePdevOnly: Boolean; RxdmaPerPdev, MaximumRadios: LongWord);
{ ath11k_wmi_connect: a control service per WMI endpoint of HTC. }
function Ath11kWmiConnect(var Wmi: TAth11kWmi): Integer;
{ ath11k_wmi_tlv_op_rx: what a WMI endpoint received. }
procedure Ath11kWmiReceive(var Wmi: TAth11kWmi; Data: PByte; Length: LongWord);
{ ath11k_wmi_tlv_iter with wmi.c's minimum lengths. }
function Ath11kWmiTlvWalk(Data: PByte; Length: LongWord; Visit: TAth11kWmiTlvVisit; Context: Pointer): Integer;
{ ath11k_wmi_tlv_parse: the last TLV of each tag (below WMI_TAG_MAX)
  into Table, nil where none. }
function Ath11kWmiTlvParse(Data: PByte; Length: LongWord; Table: PPointer): Integer;
{ ath11k_wmi_cmd_send: Payload (Length bytes, TLVs) as CommandId on the
  radio's endpoint; waits up to WMI_SEND_TIMEOUT_HZ for credits. }
function Ath11kWmiSend(var Wmi: TAth11kWmi; Radio: Integer; CommandId: LongWord; Payload: PByte;
  Length: LongWord): Integer;
{ ath11k_wmi_alloc_skb's buffer: Length rounded up to 4, zeroed. }
function Ath11kWmiCommandBuffer(var Wmi: TAth11kWmi; Length: LongWord; out Rounded: LongWord): PByte;
function Ath11kWmiWaitServiceReady(var Wmi: TAth11kWmi): Integer;
function Ath11kWmiWaitUnifiedReady(var Wmi: TAth11kWmi): Integer;
function Ath11kWmiServiceEnabled(const Wmi: TAth11kWmi; Service: LongWord): Boolean;
{ hw.c's wmi_init_config (Ath11kHardwareOperation*). }
procedure Ath11kWmiInitConfiguration(const Wmi: TAth11kWmi; Operation: Byte; VdevCount, PeerCount: LongWord;
  out Configuration: TTargetResourceConfig);
{ ath11k_wmi_cmd_init with the chip's wmi_init_config. }
function Ath11kWmiCommandInit(var Wmi: TAth11kWmi; Operation: Byte; VdevCount, PeerCount: LongWord): Integer;
{ ath11k_wmi_set_hw_mode. }
function Ath11kWmiSetHardwareMode(var Wmi: TAth11kWmi; Mode: LongWord): Integer;
function Ath11kWmiTlvHeader(Tag, Length: LongWord): LongWord;

implementation

uses
  Runtime.Memory;

const
  { wmi.c's ath11k_hw_mode_pri_map. }
  HardwareModePriorities: array[0..WmiHostHwModeMax] of LongWord = (WmiHostHwModeSinglePri,
    WmiHostHwModeDbsPri, WmiHostHwModeSbsPassivePri, WmiHostHwModeSbsPri, WmiHostHwModeDbsSbsPri,
    WmiHostHwModeDbsOrSbsPri, WmiHostHwModeMaxPri);
  ServiceControlIds: array[0..2] of Word = (Ath11kHtcSvcIdWmiControl, Ath11kHtcSvcIdWmiControlMac1,
    Ath11kHtcSvcIdWmiControlMac2);

function FieldShift(Mask: QWord): Integer;
begin
  Result := 0;
  while (Mask and 1) = 0 do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

function FieldGet(Mask, Value: QWord): LongWord;
begin
  Result := (Value and Mask) shr FieldShift(Mask);
end;

function FieldPrep(Mask, Value: QWord): LongWord;
begin
  Result := (Value shl FieldShift(Mask)) and Mask;
end;

function Ath11kWmiTlvHeader(Tag, Length: LongWord): LongWord;
begin
  Result := FieldPrep(WmiTlvTag, Tag) or FieldPrep(WmiTlvLen, Length);
end;

procedure SetServiceBit(var Wmi: TAth11kWmi; Bit: LongWord);
begin
  if Bit < WmiMaxExt2Service then
    Wmi.ServiceMap[Bit shr 5] := Wmi.ServiceMap[Bit shr 5] or (LongWord(1) shl (Bit and 31));
end;

function Ath11kWmiServiceEnabled(const Wmi: TAth11kWmi; Service: LongWord): Boolean;
begin
  Result := (Service < WmiMaxExt2Service) and
    ((Wmi.ServiceMap[Service shr 5] and (LongWord(1) shl (Service and 31))) <> 0);
end;

{ --- TLVs ----------------------------------------------------------------- }

function Ath11kWmiTlvWalk(Data: PByte; Length: LongWord; Visit: TAth11kWmiTlvVisit; Context: Pointer): Integer;
var
  Header: LongWord;
  Tag, TlvLength: Word;
begin
  while Length > 0 do
  begin
    if Length < SizeOf(TWmiTlv) then
      Exit(Ath11kWmiErrorInvalid);
    Header := PWmiTlv(Data)^.Header;
    Tag := FieldGet(WmiTlvTag, Header);
    TlvLength := FieldGet(WmiTlvLen, Header);
    Inc(Data, SizeOf(TWmiTlv));
    Dec(Length, SizeOf(TWmiTlv));
    if TlvLength > Length then
      Exit(Ath11kWmiErrorInvalid);
    if (Tag < Ath11kWmiTlvPolicyCount) and (Ath11kWmiTlvMinimumLengths[Tag] <> 0) and
      (Ath11kWmiTlvMinimumLengths[Tag] > TlvLength) then
      Exit(Ath11kWmiErrorInvalid);
    Result := Visit(Context, Tag, TlvLength, Data);
    if Result <> 0 then
      Exit;
    Inc(Data, TlvLength);
    Dec(Length, TlvLength);
  end;
  Result := 0;
end;

function ParseVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
begin
  { ath11k_wmi_tlv_iter_parse: tb[tag] = ptr, the last of a tag kept. }
  if Tag < WmiTagMax then
    PPointer(Context)[Tag] := Data;
  Result := 0;
end;

function Ath11kWmiTlvParse(Data: PByte; Length: LongWord; Table: PPointer): Integer;
begin
  ZeroMemory(Table, WmiTagMax * SizeOf(Pointer));
  Result := Ath11kWmiTlvWalk(Data, Length, @ParseVisit, Table);
end;

{ --- Commands ------------------------------------------------------------- }

function Ath11kWmiCommandBuffer(var Wmi: TAth11kWmi; Length: LongWord; out Rounded: LongWord): PByte;
begin
  Rounded := (Length + 3) and not LongWord(3);
  if Rounded + SizeOf(TWmiCmdHdr) > SizeOf(Wmi.Command) then
    Exit(nil);
  Result := @Wmi.Command[SizeOf(TWmiCmdHdr)];
  ZeroMemory(Result, Rounded);
end;

function Ath11kWmiSend(var Wmi: TAth11kWmi; Radio: Integer; CommandId: LongWord; Payload: PByte;
  Length: LongWord): Integer;
var
  Started: QWord;
  Htc: PAth11kHtc;
begin
  if (Radio < 0) or (Radio >= MaxRadios) or (Length + SizeOf(TWmiCmdHdr) > SizeOf(Wmi.Command)) then
    Exit(Ath11kWmiErrorInvalid);
  { ath11k_wmi_cmd_send_nowait: the header pushed before the TLVs. }
  if Payload <> @Wmi.Command[SizeOf(TWmiCmdHdr)] then
    MoveMemory(@Wmi.Command[SizeOf(TWmiCmdHdr)], Payload, Length);
  PWmiCmdHdr(@Wmi.Command[0])^.CmdId := FieldPrep(WmiCmdHdrCmdId, CommandId);
  Htc := Wmi.Htc;
  Started := Htc^.Platform.Milliseconds(Htc^.Platform.Context);
  repeat
    Result := Ath11kHtcSend(Htc^, Wmi.Endpoints[Radio], @Wmi.Command[0], Length + SizeOf(TWmiCmdHdr));
    if (Result <> 0) and Wmi.CrashFlush then
      Result := Ath11kWmiErrorShutdown;
    { Credit flow waits for credits (-EAGAIN), the rest for copy engine
      descriptors (-ENOBUFS). }
    if (Wmi.CreditFlow and (Result <> Ath11kHtcErrorTryAgain)) or
      (not Wmi.CreditFlow and (Result <> Ath11kWmiErrorNoBuffers)) then
      Exit;
    Htc^.Platform.Pump(Htc^.Platform.Context, 1);
  until Htc^.Platform.Milliseconds(Htc^.Platform.Context) - Started >= WmiSendTimeoutHz;
end;

function WaitFor(var Wmi: TAth11kWmi; var Flag: Boolean): Integer;
var
  Started: QWord;
  Htc: PAth11kHtc;
begin
  Htc := Wmi.Htc;
  Started := Htc^.Platform.Milliseconds(Htc^.Platform.Context);
  while not Flag do
  begin
    if Htc^.Platform.Milliseconds(Htc^.Platform.Context) - Started >= WmiServiceReadyTimeoutHz then
      Exit(Ath11kWmiErrorTimedOut);
    Htc^.Platform.Pump(Htc^.Platform.Context, 1);
  end;
  Result := 0;
end;

function Ath11kWmiWaitServiceReady(var Wmi: TAth11kWmi): Integer;
begin
  Result := WaitFor(Wmi, Wmi.ServiceReady);
end;

function Ath11kWmiWaitUnifiedReady(var Wmi: TAth11kWmi): Integer;
begin
  Result := WaitFor(Wmi, Wmi.UnifiedReady);
end;

{ --- Attach and connect --------------------------------------------------- }

procedure EndpointReceive(Context: Pointer; Data: PByte; Length: LongWord);
begin
  Ath11kWmiReceive(PAth11kWmi(Context)^, Data, Length);
end;

procedure Ath11kWmiAttach(var Wmi: TAth11kWmi; const Platform: TAth11kWmiPlatform; Htc: PAth11kHtc;
  CreditFlow, SinglePdevOnly: Boolean; RxdmaPerPdev, MaximumRadios: LongWord);
begin
  ZeroMemory(@Wmi, SizeOf(Wmi));
  Wmi.Platform := Platform;
  Wmi.Htc := Htc;
  Wmi.CreditFlow := CreditFlow;
  Wmi.SinglePdevOnly := SinglePdevOnly;
  Wmi.MaximumRadios := MaximumRadios;
  Wmi.PreferredHardwareMode := WmiHostHwModeMax;
  { It's overwritten when service_ext_ready is handled. }
  if SinglePdevOnly and (RxdmaPerPdev > 1) then
    Wmi.PreferredHardwareMode := WmiHostHwModeSingle;
end;

{ ath11k_connect_pdev_htc_service. }
function ConnectRadio(var Wmi: TAth11kWmi; Radio: Integer): Integer;
var
  Request: TAth11kHtcConnectRequest;
  Response: TAth11kHtcConnectResponse;
begin
  ZeroMemory(@Request, SizeOf(Request));
  Request.ServiceId := ServiceControlIds[Radio];
  Request.Handlers.Context := @Wmi;
  Request.Handlers.Receive := @EndpointReceive;
  Result := Ath11kHtcConnectService(Wmi.Htc^, Request, Response);
  if Result <> 0 then
    Exit;
  Wmi.Endpoints[Radio] := Response.EndpointId;
  Wmi.MaximumMessageLength[Radio] := Response.MaximumMessageLength;
end;

function Ath11kWmiConnect(var Wmi: TAth11kWmi): Integer;
var
  Radio: Integer;
begin
  if (Wmi.Htc^.WmiEndpointCount > Integer(Wmi.MaximumRadios)) or (Wmi.Htc^.WmiEndpointCount > MaxRadios) then
    Exit(-1);
  { Linux goes on past a radio that fails to connect. }
  for Radio := 0 to Wmi.Htc^.WmiEndpointCount - 1 do
    ConnectRadio(Wmi, Radio);
  Result := 0;
end;

{ --- Service ready -------------------------------------------------------- }

type
  { struct wmi_tlv_svc_ready_parse. }
  TServiceReadyParse = record
    Wmi: PAth11kWmi;
    BitmapDone: Boolean;
  end;
  PServiceReadyParse = ^TServiceReadyParse;

function ServiceReadyVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Parse: PServiceReadyParse;
  Event: PWmiServiceReadyEvent;
  Caps: ^TAth11kTargCap;
  Word_, Bit: LongWord;
begin
  Parse := PServiceReadyParse(Context);
  Result := 0;
  case Tag of
    WmiTagServiceReadyEvent:
      begin
        Event := PWmiServiceReadyEvent(Data);
        Caps := @Parse^.Wmi^.TargetCapabilities;
        Caps^.PhyCapability := Event^.PhyCapability;
        Caps^.MaxFragEntry := Event^.MaxFragEntry;
        Caps^.NumRfChains := Event^.NumRfChains;
        Caps^.HtCapInfo := Event^.HtCapInfo;
        Caps^.VhtCapInfo := Event^.VhtCapInfo;
        Caps^.VhtSuppMcs := Event^.VhtSuppMcs;
        Caps^.HwMinTxPower := Event^.HwMinTxPower;
        Caps^.HwMaxTxPower := Event^.HwMaxTxPower;
        Caps^.SysCapInfo := Event^.SysCapInfo;
        Caps^.MinPktSizeEnable := Event^.MinPktSizeEnable;
        Caps^.MaxBcnIeSize := Event^.MaxBcnIeSize;
        Caps^.MaxNumScanChannels := Event^.MaxNumScanChannels;
        Caps^.MaxSupportedMacs := Event^.MaxSupportedMacs;
        Caps^.WmiFwSubFeatCaps := Event^.WmiFwSubFeatCaps;
        Caps^.TxrxChainmask := Event^.TxrxChainmask;
        Caps^.DefaultDbsHwModeIndex := Event^.DefaultDbsHwModeIndex;
        Caps^.NumMsduDesc := Event^.NumMsduDesc;
      end;
    WmiTagArrayUint32:
      if not Parse^.BitmapDone then
      begin
        if Length < WmiServiceBmSize * SizeOf(LongWord) then
          Exit(Ath11kWmiErrorInvalid);
        { ath11k_wmi_service_bitmap_copy: four services in each word's
          low bits. }
        Bit := 0;
        Word_ := 0;
        while (Word_ < WmiServiceBmSize) and (Bit < WmiMaxService) do
        begin
          repeat
            if (PLongWord(Data)[Word_] and (LongWord(1) shl (Bit mod WmiServiceBitsInSize32))) <> 0 then
              SetServiceBit(Parse^.Wmi^, Bit);
            Inc(Bit);
          until Bit mod WmiServiceBitsInSize32 = 0;
          Inc(Word_);
        end;
        Parse^.BitmapDone := True;
      end;
  end;
end;

{ ath11k_wmi_tlv_services_parser. }
function ServicesVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Wmi: PAth11kWmi;
  Index, Bit, Limit: LongWord;
  Words: PLongWord;
begin
  Wmi := PAth11kWmi(Context);
  Result := 0;
  if Tag = WmiTagServiceAvailableEvent then
  begin
    Words := @PWmiServiceAvailableEvent(Data)^.WmiServiceSegmentBitmap[0];
    Bit := WmiMaxService;
    Limit := WmiMaxExtService;
  end
  else if Tag = WmiTagArrayUint32 then
  begin
    Words := PLongWord(Data);
    Bit := WmiMaxExtService;
    Limit := WmiMaxExt2Service;
  end
  else
    Exit;
  Index := 0;
  while (Index < WmiServiceSegmentBmSize32) and (Bit < Limit) do
  begin
    repeat
      if (Words[Index] and (LongWord(1) shl (Bit mod WmiAvailServiceBitsInSize32))) <> 0 then
        SetServiceBit(Wmi^, Bit);
      Inc(Bit);
    until Bit mod WmiAvailServiceBitsInSize32 = 0;
    Inc(Index);
  end;
end;

{ --- Service ready ext ---------------------------------------------------- }

type
  { struct wmi_tlv_svc_rdy_ext_parse. }
  TServiceReadyExtParse = record
    Wmi: PAth11kWmi;
    Parameters: TAth11kServiceExtParam;
    HardwareCaps: PWmiSocMacPhyHwModeCaps;
    HardwareModeCaps: PWmiHwModeCapabilities;
    HardwareModeCount: LongWord;
    TotalPhyIds: LongWord;
    PreferredModeCaps: TWmiHwModeCapabilities;
    MacPhyCaps: PWmiMacPhyCapabilities;
    MacPhyCount: LongWord;
    SocHalRegCaps: PWmiSocHalRegCapabilities;
    ExtHalRegCaps: PWmiHalRegCapabilitiesExt;
    ExtHalRegCount: LongWord;
    DmaRingCount: LongWord;
    HardwareModeDone, MacPhyDone, ExtHalRegDone, ChainmaskComboDone, ChainmaskCapabilityDone,
      OemDmaRingDone, DmaRingDone: Boolean;
  end;
  PServiceReadyExtParse = ^TServiceReadyExtParse;

function HardwareModeVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Parse: PServiceReadyExtParse;
  Map: LongWord;
begin
  Parse := PServiceReadyExtParse(Context);
  if Tag <> WmiTagHwModeCapabilities then
    Exit(Ath11kWmiErrorProtocol);
  if Parse^.HardwareModeCount >= Parse^.Parameters.NumHwModes then
    Exit(Ath11kWmiErrorNoBuffers);
  Inc(Parse^.HardwareModeCount);
  { container_of(ptr, struct wmi_hw_mode_capabilities, hw_mode_id). }
  Map := PWmiHwModeCapabilities(Data - SizeOf(LongWord))^.PhyIdMap;
  while Map <> 0 do
  begin
    Inc(Parse^.TotalPhyIds);
    Map := Map shr 1;
  end;
  Result := 0;
end;

{ ath11k_wmi_tlv_hw_mode_caps. }
function HardwareModes(Parse: PServiceReadyExtParse; Length: Word; Data: PByte): Integer;
var
  Index, Mode, Preferred: LongWord;
  Caps: PWmiHwModeCapabilities;
begin
  Parse^.HardwareModeCount := 0;
  Parse^.HardwareModeCaps := PWmiHwModeCapabilities(Data);
  Result := Ath11kWmiTlvWalk(Data, Length, @HardwareModeVisit, Parse);
  if Result <> 0 then
    Exit;
  Index := 0;
  while Index < Parse^.HardwareModeCount do
  begin
    Caps := @Parse^.HardwareModeCaps[Index];
    Mode := Caps^.HwModeId;
    Preferred := Parse^.Wmi^.PreferredHardwareMode;
    if (Mode <= WmiHostHwModeMax) and (HardwareModePriorities[Mode] < HardwareModePriorities[Preferred]) then
    begin
      Parse^.PreferredModeCaps := Caps^;
      Parse^.Wmi^.PreferredHardwareMode := Mode;
    end;
    Inc(Index);
  end;
  if Parse^.Wmi^.PreferredHardwareMode = WmiHostHwModeMax then
    Exit(Ath11kWmiErrorInvalid);
  Result := 0;
end;

function MacPhyVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Parse: PServiceReadyExtParse;
  Size: LongWord;
begin
  Parse := PServiceReadyExtParse(Context);
  if Tag <> WmiTagMacPhyCapabilities then
    Exit(Ath11kWmiErrorProtocol);
  if Parse^.MacPhyCount >= Parse^.TotalPhyIds then
    Exit(Ath11kWmiErrorNoBuffers);
  if Parse^.MacPhyCount = 0 then
  begin
    { kzalloc_objs: the event's copy. }
    if Parse^.TotalPhyIds > Ath11kWmiMaximumMacPhys then
      Exit(Ath11kWmiErrorNoMemory);
    Parse^.MacPhyCaps := @Parse^.Wmi^.MacPhyCaps[0];
    ZeroMemory(Parse^.MacPhyCaps, Parse^.TotalPhyIds * SizeOf(TWmiMacPhyCapabilities));
  end;
  Size := Length;
  if Size > SizeOf(TWmiMacPhyCapabilities) then
    Size := SizeOf(TWmiMacPhyCapabilities);
  CopyMemory(@Parse^.MacPhyCaps[Parse^.MacPhyCount], Data, Size);
  Inc(Parse^.MacPhyCount);
  Result := 0;
end;

function FirstBit(Value: LongWord): LongWord;
begin
  Result := 0;
  while (Result < 32) and ((Value and (LongWord(1) shl Result)) = 0) do
    Inc(Result);
end;

procedure CopyBand(var Band: TAth11kBandCapabilities; MaximumBandwidth, HtCaps, HeCaps, HeCapsExt, HeMcs: LongWord;
  const PhyInfo: array of LongWord; const Ppet: TWmiPpeThreshold);
var
  Index: Integer;
begin
  Band.MaximumBandwidth := MaximumBandwidth;
  Band.HtCapabilities := HtCaps;
  Band.HeCapabilities[0] := HeCaps;
  Band.HeCapabilities[1] := HeCapsExt;
  Band.HeMcs := HeMcs;
  for Index := 0 to PsocHostMaxPhySize - 1 do
    Band.HePhyCapabilities[Index] := PhyInfo[Index];
  CopyMemory(@Band.HePpeThresholds, @Ppet, SizeOf(TAth11kPpeThreshold));
end;

{ ath11k_pull_mac_phy_cap_svc_ready_ext. }
function PullMacPhy(Parse: PServiceReadyExtParse; HardwareModeId, PhyId: LongWord;
  var Pdev: TAth11kPdevCapabilities): Integer;
var
  Wmi: PAth11kWmi;
  Caps: PWmiMacPhyCapabilities;
  HardwareIndex, PhyIndex, Map: LongWord;
begin
  Wmi := Parse^.Wmi;
  if (Parse^.HardwareCaps = nil) or (Parse^.HardwareModeCaps = nil) or (Parse^.SocHalRegCaps = nil) then
    Exit(Ath11kWmiErrorInvalid);
  PhyIndex := 0;
  HardwareIndex := 0;
  while HardwareIndex < Parse^.HardwareCaps^.NumHwModes do
  begin
    if HardwareModeId = Parse^.HardwareModeCaps[HardwareIndex].HwModeId then
      Break;
    Map := Parse^.HardwareModeCaps[HardwareIndex].PhyIdMap;
    while Map <> 0 do
    begin
      Map := Map shr 1;
      Inc(PhyIndex);
    end;
    Inc(HardwareIndex);
  end;
  if HardwareIndex = Parse^.HardwareCaps^.NumHwModes then
    Exit(Ath11kWmiErrorInvalid);
  Inc(PhyIndex, PhyId);
  if PhyId >= Parse^.SocHalRegCaps^.NumPhy then
    Exit(Ath11kWmiErrorInvalid);
  { Linux reads past the copy when the firmware sent fewer; the copy
    holds MacPhyCount. }
  if (Parse^.MacPhyCaps = nil) or (PhyIndex >= Parse^.MacPhyCount) then
    Exit(Ath11kWmiErrorInvalid);
  Caps := @Parse^.MacPhyCaps[PhyIndex];
  Pdev.PdevId := Caps^.PdevId;
  Pdev.SupportedBands := Pdev.SupportedBands or Caps^.SupportedBands;
  Pdev.AmpduDensity := Caps^.AmpduDensity;
  if Wmi^.TargetPdevCount < MaxRadios then
  begin
    Wmi^.TargetPdevIds[Wmi^.TargetPdevCount].SupportedBands := Caps^.SupportedBands;
    Wmi^.TargetPdevIds[Wmi^.TargetPdevCount].PdevId := Caps^.PdevId;
    Inc(Wmi^.TargetPdevCount);
  end;
  if (Caps^.SupportedBands and (WmiHostWlan2gCap or WmiHostWlan5gCap)) = 0 then
    Exit(Ath11kWmiErrorInvalid);
  if (Caps^.SupportedBands and WmiHostWlan2gCap) <> 0 then
  begin
    Pdev.TransmitChainMask := Caps^.TxChainMask2g;
    Pdev.ReceiveChainMask := Caps^.RxChainMask2g;
  end;
  if (Caps^.SupportedBands and WmiHostWlan5gCap) <> 0 then
  begin
    Pdev.VhtCapabilities := Caps^.VhtCapInfo5g;
    Pdev.VhtMcs := Caps^.VhtSuppMcs5g;
    Pdev.HeMcs := Caps^.HeSuppMcs5g;
    Pdev.TransmitChainMask := Caps^.TxChainMask5g;
    Pdev.ReceiveChainMask := Caps^.RxChainMask5g;
    Pdev.NssRatioEnabled := FieldGet(WmiNssRatioEnableDisableBitpos, Caps^.NssRatio) <> 0;
    Pdev.NssRatioInfo := FieldGet(WmiNssRatioInfoBitpos, Caps^.NssRatio);
  end;
  Pdev.TransmitChainMaskShift := FirstBit(Pdev.TransmitChainMask);
  Pdev.ReceiveChainMaskShift := FirstBit(Pdev.ReceiveChainMask);
  if (Caps^.SupportedBands and WmiHostWlan2gCap) <> 0 then
  begin
    Pdev.Bands[Nl80211Band2ghz].PhyId := Caps^.PhyId;
    CopyBand(Pdev.Bands[Nl80211Band2ghz], Caps^.MaxBwSupported2g, Caps^.HtCapInfo2g, Caps^.HeCapInfo2g,
      Caps^.HeCapInfo2gExt, Caps^.HeSuppMcs2g, Caps^.HeCapPhyInfo2g, Caps^.HePpet2g);
  end;
  if (Caps^.SupportedBands and WmiHostWlan5gCap) <> 0 then
  begin
    Pdev.Bands[Nl80211Band5ghz].PhyId := Caps^.PhyId;
    CopyBand(Pdev.Bands[Nl80211Band5ghz], Caps^.MaxBwSupported5g, Caps^.HtCapInfo5g, Caps^.HeCapInfo5g,
      Caps^.HeCapInfo5gExt, Caps^.HeSuppMcs5g, Caps^.HeCapPhyInfo5g, Caps^.HePpet5g);
    { The 6 GHz band takes the 5 GHz capabilities, not its phy id. }
    CopyBand(Pdev.Bands[Nl80211Band6ghz], Caps^.MaxBwSupported5g, Caps^.HtCapInfo5g, Caps^.HeCapInfo5g,
      Caps^.HeCapInfo5gExt, Caps^.HeSuppMcs5g, Caps^.HeCapPhyInfo5g, Caps^.HePpet5g);
  end;
  Result := 0;
end;

{ ath11k_wmi_tlv_ext_soc_hal_reg_caps_parse. }
function SocHalRegisterCaps(Parse: PServiceReadyExtParse; Data: PByte): Integer;
var
  Wmi: PAth11kWmi;
  Map: LongWord;
  PdevIndex: Integer;
begin
  Wmi := Parse^.Wmi;
  Parse^.SocHalRegCaps := PWmiSocHalRegCapabilities(Data);
  Parse^.Parameters.NumPhy := Parse^.SocHalRegCaps^.NumPhy;
  Wmi^.RadioCount := 0;
  Wmi^.TargetPdevCount := 0;
  PdevIndex := 0;
  Map := Parse^.PreferredModeCaps.PhyIdMap;
  while (Map <> 0) and (Wmi^.RadioCount < MaxRadios) do
  begin
    Result := PullMacPhy(Parse, Byte(Parse^.PreferredModeCaps.HwModeId), Wmi^.RadioCount, Wmi^.Pdevs[PdevIndex]);
    if Result <> 0 then
      Exit;
    Inc(Wmi^.RadioCount);
    { For QCA6390, the mac_phy capabilities in the same pdev. }
    if Wmi^.SinglePdevOnly then
      PdevIndex := 0
    else
      PdevIndex := Wmi^.RadioCount;
    Map := Map shr 1;
  end;
  { QCA6390: one radio, 2 and 5 GHz in one pdev, pdev_id 0 (the SoC). }
  if Wmi^.SinglePdevOnly then
  begin
    Wmi^.RadioCount := 1;
    Wmi^.Pdevs[0].PdevId := 0;
  end;
  Result := 0;
end;

function ExtHalRegisterVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Parse: PServiceReadyExtParse;
begin
  Parse := PServiceReadyExtParse(Context);
  if Tag <> WmiTagHalRegCapabilitiesExt then
    Exit(Ath11kWmiErrorProtocol);
  if Parse^.ExtHalRegCount >= Parse^.Parameters.NumPhy then
    Exit(Ath11kWmiErrorNoBuffers);
  Inc(Parse^.ExtHalRegCount);
  Result := 0;
end;

{ ath11k_wmi_tlv_ext_hal_reg_caps and ath11k_pull_reg_cap_svc_rdy_ext. }
function ExtHalRegisterCaps(Parse: PServiceReadyExtParse; Length: Word; Data: PByte): Integer;
var
  Index: LongWord;
  Source: PWmiHalRegCapabilitiesExt;
  Capability: TAth11kHalRegCapabilitiesExt;
begin
  Parse^.ExtHalRegCount := 0;
  Parse^.ExtHalRegCaps := PWmiHalRegCapabilitiesExt(Data);
  Result := Ath11kWmiTlvWalk(Data, Length, @ExtHalRegisterVisit, Parse);
  if Result <> 0 then
    Exit;
  Index := 0;
  while Index < Parse^.Parameters.NumPhy do
  begin
    if (Parse^.SocHalRegCaps = nil) or (Index >= Parse^.SocHalRegCaps^.NumPhy) then
      Exit(Ath11kWmiErrorInvalid);
    Source := @Parse^.ExtHalRegCaps[Index];
    ZeroMemory(@Capability, SizeOf(Capability));
    Capability.PhyId := Source^.PhyId;
    Capability.EepromRegDomain := Source^.EepromRegDomain;
    Capability.EepromRegDomainExt := Source^.EepromRegDomainExt;
    Capability.Regcap1 := Source^.Regcap1;
    Capability.Regcap2 := Source^.Regcap2;
    Capability.Low2ghzChan := Source^.Low2ghzChan;
    Capability.High2ghzChan := Source^.High2ghzChan;
    Capability.Low5ghzChan := Source^.Low5ghzChan;
    Capability.High5ghzChan := Source^.High5ghzChan;
    if Capability.PhyId >= MaxRadios then
      Exit(Ath11kWmiErrorInvalid);
    Parse^.Wmi^.HalRegisterCapabilities[Capability.PhyId] := Capability;
    Inc(Index);
  end;
  Result := 0;
end;

function DmaRingVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
begin
  if Tag <> WmiTagDmaRingCapabilities then
    Exit(Ath11kWmiErrorProtocol);
  Inc(PLongWord(Context)^);
  Result := 0;
end;

{ ath11k_wmi_tlv_dma_ring_caps. }
function DmaRingCaps(Wmi: PAth11kWmi; Length: Word; Data: PByte): Integer;
var
  Count: LongWord;
  Index: Integer;
  Caps: PWmiDmaRingCapabilities;
begin
  Count := 0;
  Caps := PWmiDmaRingCapabilities(Data);
  Result := Ath11kWmiTlvWalk(Data, Length, @DmaRingVisit, @Count);
  if (Result <> 0) or (Count = 0) or (Wmi^.DirectBufferCount <> 0) then
    Exit;
  if Count > High(Wmi^.DirectBuffers) + 1 then
    Exit(Ath11kWmiErrorNoMemory);
  for Index := 0 to Integer(Count) - 1 do
  begin
    if Caps[Index].ModuleId >= WmiDirectBufMax then
    begin
      Wmi^.DirectBufferCount := 0;
      Exit(Ath11kWmiErrorInvalid);
    end;
    Wmi^.DirectBuffers[Index].Id := Caps[Index].ModuleId;
    { DP_HW2SW_MACID. }
    if Caps[Index].PdevId > 0 then
      Wmi^.DirectBuffers[Index].PdevId := Caps[Index].PdevId - 1
    else
      Wmi^.DirectBuffers[Index].PdevId := 0;
    Wmi^.DirectBuffers[Index].MinimumElements := Caps[Index].MinElem;
    Wmi^.DirectBuffers[Index].MinimumBufferSize := Caps[Index].MinBufSz;
    Wmi^.DirectBuffers[Index].MinimumBufferAlignment := Caps[Index].MinBufAlign;
  end;
  Wmi^.DirectBufferCount := Count;
end;

function ServiceReadyExtVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Parse: PServiceReadyExtParse;
  Event: PWmiServiceReadyExtEvent;
begin
  Parse := PServiceReadyExtParse(Context);
  Result := 0;
  case Tag of
    WmiTagServiceReadyExtEvent:
      begin
        Event := PWmiServiceReadyExtEvent(Data);
        Parse^.Parameters.DefaultConcScanConfigBits := Event^.DefaultConcScanConfigBits;
        Parse^.Parameters.DefaultFwConfigBits := Event^.DefaultFwConfigBits;
        Parse^.Parameters.HeCapInfo := Event^.HeCapInfo;
        Parse^.Parameters.MpduDensity := Event^.MpduDensity;
        Parse^.Parameters.MaxBssidRxFilters := Event^.MaxBssidRxFilters;
        CopyMemory(@Parse^.Parameters.Ppet, @Event^.Ppet, SizeOf(Parse^.Parameters.Ppet));
      end;
    WmiTagSocMacPhyHwModeCaps:
      begin
        Parse^.HardwareCaps := PWmiSocMacPhyHwModeCaps(Data);
        Parse^.Parameters.NumHwModes := Parse^.HardwareCaps^.NumHwModes;
      end;
    WmiTagSocHalRegCapabilities:
      Result := SocHalRegisterCaps(Parse, Data);
    WmiTagArrayStruct:
      if not Parse^.HardwareModeDone then
      begin
        Result := HardwareModes(Parse, Length, Data);
        Parse^.HardwareModeDone := Result = 0;
      end
      else if not Parse^.MacPhyDone then
      begin
        Parse^.MacPhyCount := 0;
        Result := Ath11kWmiTlvWalk(Data, Length, @MacPhyVisit, Parse);
        Parse^.MacPhyDone := Result = 0;
      end
      else if not Parse^.ExtHalRegDone then
      begin
        Result := ExtHalRegisterCaps(Parse, Length, Data);
        Parse^.ExtHalRegDone := Result = 0;
      end
      else if not Parse^.ChainmaskComboDone then
        Parse^.ChainmaskComboDone := True
      else if not Parse^.ChainmaskCapabilityDone then
        Parse^.ChainmaskCapabilityDone := True
      else if not Parse^.OemDmaRingDone then
        Parse^.OemDmaRingDone := True
      else if not Parse^.DmaRingDone then
      begin
        Result := DmaRingCaps(Parse^.Wmi, Length, Data);
        Parse^.DmaRingDone := Result = 0;
      end;
  end;
end;

function ServiceReadyExt2Visit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
begin
  Result := 0;
  if (Tag = WmiTagArrayStruct) and not PBoolean(PByte(Context) + SizeOf(Pointer))^ then
  begin
    Result := DmaRingCaps(PPointer(Context)^, Length, Data);
    PBoolean(PByte(Context) + SizeOf(Pointer))^ := Result = 0;
  end;
end;

{ --- Ready ---------------------------------------------------------------- }

type
  TReadyParse = record
    Wmi: PAth11kWmi;
    ExtraAddresses: LongWord;
  end;
  PReadyParse = ^TReadyParse;

function ReadyVisit(Context: Pointer; Tag, Length: Word; Data: PByte): Integer;
var
  Parse: PReadyParse;
  Fixed: TWmiReadyEvent;
  Radio: Integer;
  Wmi: PAth11kWmi;
begin
  Parse := PReadyParse(Context);
  Wmi := Parse^.Wmi;
  case Tag of
    WmiTagReadyEvent:
      begin
        ZeroMemory(@Fixed, SizeOf(Fixed));
        if Length < SizeOf(Fixed) then
          CopyMemory(@Fixed, Data, Length)
        else
          CopyMemory(@Fixed, Data, SizeOf(Fixed));
        Parse^.ExtraAddresses := Fixed.ReadyEventMin.NumExtraMacAddr;
        CopyMemory(@Wmi^.MacAddress[0], @Fixed.ReadyEventMin.MacAddr.Addr[0], 6);
        Wmi^.PacketLogChecksum := Fixed.PktlogDefsChecksum;
      end;
    WmiTagArrayFixedStruct:
      if (Wmi^.RadioCount > 1) and (Parse^.ExtraAddresses >= LongWord(Wmi^.RadioCount)) then
      begin
        for Radio := 0 to Wmi^.RadioCount - 1 do
          CopyMemory(@Wmi^.Pdevs[Radio].MacAddress[0], @PWmiMacAddr(Data)[Radio].Addr[0], 6);
        Wmi^.PdevsMacAddressValid := True;
      end;
  end;
  Result := 0;
end;

{ --- Receive -------------------------------------------------------------- }

procedure Ath11kWmiReceive(var Wmi: TAth11kWmi; Data: PByte; Length: LongWord);
var
  Id: LongWord;
  ServiceReady: TServiceReadyParse;
  Ext: TServiceReadyExtParse;
  Ext2: record
    Wmi: PAth11kWmi;
    Done: Boolean;
  end;
  Ready: TReadyParse;
begin
  if Length < SizeOf(TWmiCmdHdr) then
    Exit;
  Id := FieldGet(WmiCmdHdrCmdId, PWmiCmdHdr(Data)^.CmdId);
  Inc(Data, SizeOf(TWmiCmdHdr));
  Dec(Length, SizeOf(TWmiCmdHdr));
  case Id of
    WmiServiceReadyEventid:
      begin
        ServiceReady.Wmi := @Wmi;
        ServiceReady.BitmapDone := False;
        Wmi.LastError := Ath11kWmiTlvWalk(Data, Length, @ServiceReadyVisit, @ServiceReady);
      end;
    WmiServiceReadyExtEventid:
      begin
        ZeroMemory(@Ext, SizeOf(Ext));
        Ext.Wmi := @Wmi;
        Wmi.LastError := Ath11kWmiTlvWalk(Data, Length, @ServiceReadyExtVisit, @Ext);
        Wmi.ServiceExtParameters := Ext.Parameters;
        if (Wmi.LastError = 0) and not Ath11kWmiServiceEnabled(Wmi, WmiTlvServiceExt2Msg) then
          Wmi.ServiceReady := True;
        if Wmi.LastError <> 0 then
          Wmi.DirectBufferCount := 0;
      end;
    WmiServiceReadyExt2Eventid:
      begin
        Ext2.Wmi := @Wmi;
        Ext2.Done := False;
        Wmi.LastError := Ath11kWmiTlvWalk(Data, Length, @ServiceReadyExt2Visit, @Ext2);
        if Wmi.LastError = 0 then
          Wmi.ServiceReady := True
        else
          Wmi.DirectBufferCount := 0;
      end;
    WmiReadyEventid:
      begin
        Ready.Wmi := @Wmi;
        Ready.ExtraAddresses := 0;
        Wmi.LastError := Ath11kWmiTlvWalk(Data, Length, @ReadyVisit, @Ready);
        if Wmi.LastError = 0 then
          Wmi.UnifiedReady := True;
      end;
    WmiServiceAvailableEventid:
      Wmi.LastError := Ath11kWmiTlvWalk(Data, Length, @ServicesVisit, @Wmi);
  else
    if Assigned(Wmi.Platform.Event) then
      Wmi.Platform.Event(Wmi.Platform.Context, Id, Data, Length);
  end;
end;

{ --- Init ----------------------------------------------------------------- }

procedure Ath11kWmiInitConfiguration(const Wmi: TAth11kWmi; Operation: Byte; VdevCount, PeerCount: LongWord;
  out Configuration: TTargetResourceConfig);
var
  Chains: LongWord;
  PdevPeers: LongWord;
begin
  ZeroMemory(@Configuration, SizeOf(Configuration));
  Chains := (LongWord(1) shl Wmi.TargetCapabilities.NumRfChains) - 1;
  if Operation = Ath11kHardwareOperationInitWmiConfigQca6390 then
  begin
    { ath11k_init_wmi_config_qca6390. }
    Configuration.NumVdevs := VdevCount;
    Configuration.NumPeers := 16;
    Configuration.NumTids := 32;
    Configuration.NumOffloadPeers := 3;
    Configuration.NumOffloadReorderBuffs := 3;
    Configuration.NumPeerKeys := TargetNumPeerKeys;
    Configuration.AstSkidLimit := TargetAstSkidLimit;
    Configuration.TxChainMask := Chains;
    Configuration.RxChainMask := Chains;
    Configuration.RxTimeoutPri[0] := TargetRxTimeoutLoPri;
    Configuration.RxTimeoutPri[1] := TargetRxTimeoutLoPri;
    Configuration.RxTimeoutPri[2] := TargetRxTimeoutLoPri;
    Configuration.RxTimeoutPri[3] := TargetRxTimeoutHiPri;
    Configuration.RxDecapMode := TargetDecapModeNativeWifi;
    Configuration.ScanMaxPendingReq := TargetScanMaxPendingReqs;
    Configuration.BmissOffloadMaxVdev := TargetBmissOffloadMaxVdev;
    Configuration.RoamOffloadMaxVdev := TargetRoamOffloadMaxVdev;
    Configuration.RoamOffloadMaxApProfiles := TargetRoamOffloadMaxApProfiles;
    Configuration.TxDbgLogSize := TargetTxDbgLogSize;
    Configuration.VowConfig := TargetVowConfig;
    Configuration.GtkOffloadMaxVdev := 2;
    Configuration.NumMsduDesc := $400;
    Configuration.RxBatchmode := TargetRxBatchmode;
    Configuration.PeerMapUnmapV2Support := 0;
    Configuration.UsePdevId := 1;
    Configuration.MaxFragEntries := $A;
    Configuration.NumTdlsVdevs := 1;
    Configuration.NumTdlsConnTableEntries := 8;
    Configuration.BeaconTxOffloadMaxVdev := 2;
    Configuration.NumMulticastFilterEntries := $20;
    Configuration.NumWowFilters := $16;
    Configuration.NumKeepAlivePattern := 0;
    Configuration.Flag1 := Configuration.Flag1 or WmiRsrcCfgFlag1BssChannelInfo64;
  end
  else
  begin
    { ath11k_init_wmi_config_ipq8074 (raw mode is not offered). }
    Configuration.NumVdevs := LongWord(Wmi.RadioCount) * VdevCount;
    PdevPeers := PeerCount + VdevCount;
    case Wmi.RadioCount of
      2: Configuration.NumPeers := 2 * PdevPeers;
      3: Configuration.NumPeers := 3 * PdevPeers;
    else
      Configuration.NumPeers := PdevPeers;
    end;
    Configuration.NumTids := 2 * Configuration.NumPeers + 4 * VdevCount + 8;
    Configuration.NumOffloadPeers := TargetNumOffldPeers;
    Configuration.NumOffloadReorderBuffs := TargetNumOffldReorderBuffs;
    Configuration.NumPeerKeys := TargetNumPeerKeys;
    Configuration.AstSkidLimit := TargetAstSkidLimit;
    Configuration.TxChainMask := Chains;
    Configuration.RxChainMask := Chains;
    Configuration.RxTimeoutPri[0] := TargetRxTimeoutLoPri;
    Configuration.RxTimeoutPri[1] := TargetRxTimeoutLoPri;
    Configuration.RxTimeoutPri[2] := TargetRxTimeoutLoPri;
    Configuration.RxTimeoutPri[3] := TargetRxTimeoutHiPri;
    Configuration.RxDecapMode := TargetDecapModeNativeWifi;
    Configuration.ScanMaxPendingReq := TargetScanMaxPendingReqs;
    Configuration.BmissOffloadMaxVdev := TargetBmissOffloadMaxVdev;
    Configuration.RoamOffloadMaxVdev := TargetRoamOffloadMaxVdev;
    Configuration.RoamOffloadMaxApProfiles := TargetRoamOffloadMaxApProfiles;
    Configuration.NumMcastGroups := TargetNumMcastGroups;
    Configuration.NumMcastTableElems := TargetNumMcastTableElems;
    Configuration.Mcast2ucastMode := TargetMcast2ucastMode;
    Configuration.TxDbgLogSize := TargetTxDbgLogSize;
    Configuration.NumWdsEntries := TargetNumWdsEntries;
    Configuration.DmaBurstSize := TargetDmaBurstSize;
    Configuration.RxSkipDefragTimeoutDupDetectionCheck := TargetRxSkipDefragTimeoutDupDetectionCheck;
    Configuration.VowConfig := TargetVowConfig;
    Configuration.GtkOffloadMaxVdev := TargetGtkOffloadMaxVdev;
    Configuration.NumMsduDesc := TargetNumMsduDesc;
    Configuration.BeaconTxOffloadMaxVdev := LongWord(Wmi.RadioCount) * TargetMaxBcnOffld;
    Configuration.RxBatchmode := TargetRxBatchmode;
    Configuration.PeerMapUnmapV2Support := 1;
    Configuration.TwtApPdevCount := Wmi.RadioCount;
    Configuration.TwtApStaCount := 1000;
    Configuration.Flag1 := Configuration.Flag1 or WmiRsrcCfgFlag1BssChannelInfo64 or WmiRsrcCfgFlag1AckRssi;
    Configuration.EmaMaxVapCnt := Wmi.RadioCount;
    Configuration.EmaMaxProfilePeriod := TargetEmaMaxProfilePeriod;
    Inc(Configuration.BeaconTxOffloadMaxVdev, Configuration.EmaMaxVapCnt);
  end;
end;

{ ath11k_wmi_copy_resource_config. }
procedure CopyResourceConfiguration(var Target: TWmiResourceConfig; const Source: TTargetResourceConfig);
begin
  Target.NumVdevs := Source.NumVdevs;
  Target.NumPeers := Source.NumPeers;
  Target.NumOffloadPeers := Source.NumOffloadPeers;
  Target.NumOffloadReorderBuffs := Source.NumOffloadReorderBuffs;
  Target.NumPeerKeys := Source.NumPeerKeys;
  Target.NumTids := Source.NumTids;
  Target.AstSkidLimit := Source.AstSkidLimit;
  Target.TxChainMask := Source.TxChainMask;
  Target.RxChainMask := Source.RxChainMask;
  Target.RxTimeoutPri[0] := Source.RxTimeoutPri[0];
  Target.RxTimeoutPri[1] := Source.RxTimeoutPri[1];
  Target.RxTimeoutPri[2] := Source.RxTimeoutPri[2];
  Target.RxTimeoutPri[3] := Source.RxTimeoutPri[3];
  Target.RxDecapMode := Source.RxDecapMode;
  Target.ScanMaxPendingReq := Source.ScanMaxPendingReq;
  Target.BmissOffloadMaxVdev := Source.BmissOffloadMaxVdev;
  Target.RoamOffloadMaxVdev := Source.RoamOffloadMaxVdev;
  Target.RoamOffloadMaxApProfiles := Source.RoamOffloadMaxApProfiles;
  Target.NumMcastGroups := Source.NumMcastGroups;
  Target.NumMcastTableElems := Source.NumMcastTableElems;
  Target.Mcast2ucastMode := Source.Mcast2ucastMode;
  Target.TxDbgLogSize := Source.TxDbgLogSize;
  Target.NumWdsEntries := Source.NumWdsEntries;
  Target.DmaBurstSize := Source.DmaBurstSize;
  Target.MacAggrDelim := Source.MacAggrDelim;
  Target.RxSkipDefragTimeoutDupDetectionCheck := Source.RxSkipDefragTimeoutDupDetectionCheck;
  Target.VowConfig := Source.VowConfig;
  Target.GtkOffloadMaxVdev := Source.GtkOffloadMaxVdev;
  Target.NumMsduDesc := Source.NumMsduDesc;
  Target.MaxFragEntries := Source.MaxFragEntries;
  Target.NumTdlsVdevs := Source.NumTdlsVdevs;
  Target.NumTdlsConnTableEntries := Source.NumTdlsConnTableEntries;
  Target.BeaconTxOffloadMaxVdev := Source.BeaconTxOffloadMaxVdev;
  Target.NumMulticastFilterEntries := Source.NumMulticastFilterEntries;
  Target.NumWowFilters := Source.NumWowFilters;
  Target.NumKeepAlivePattern := Source.NumKeepAlivePattern;
  Target.KeepAlivePatternSize := Source.KeepAlivePatternSize;
  Target.MaxTdlsConcurrentSleepSta := Source.MaxTdlsConcurrentSleepSta;
  Target.MaxTdlsConcurrentBufferSta := Source.MaxTdlsConcurrentBufferSta;
  Target.WmiSendSeparate := Source.WmiSendSeparate;
  Target.NumOcbVdevs := Source.NumOcbVdevs;
  Target.NumOcbChannels := Source.NumOcbChannels;
  Target.NumOcbSchedules := Source.NumOcbSchedules;
  Target.BpfInstructionSize := Source.BpfInstructionSize;
  Target.MaxBssidRxFilters := Source.MaxBssidRxFilters;
  Target.UsePdevId := Source.UsePdevId;
  Target.Flag1 := Source.Flag1;
  Target.PeerMapUnmapV2Support := Source.PeerMapUnmapV2Support;
  Target.SchedParams := Source.SchedParams;
  Target.TwtApPdevCount := Source.TwtApPdevCount;
  Target.TwtApStaCount := Source.TwtApStaCount;
  Target.HostServiceFlags := Target.HostServiceFlags and not (LongWord(1) shl WmiCfgHostServiceFlagRegCcExt);
  Target.HostServiceFlags := Target.HostServiceFlags or
    (LongWord(Source.IsRegCcExtEventSupported) shl WmiCfgHostServiceFlagRegCcExt);
  Target.Flags2 := WmiRsrcCfgFlag2CalcNextDtimCountSet;
  Target.EmaMaxVapCnt := Source.EmaMaxVapCnt;
  Target.EmaMaxProfilePeriod := Source.EmaMaxProfilePeriod;
end;

function Ath11kWmiCommandInit(var Wmi: TAth11kWmi; Operation: Byte; VdevCount, PeerCount: LongWord): Integer;
var
  HardwareMode: LongWord;
  BandToMac: array[0..MaxRadios - 1] of TWmiHostPdevBandToMac;
  Radio, Index: Integer;
  Length, Rounded, HardwareModeLength: LongWord;
  Buffer, Pointer_: PByte;
  Command: PWmiInitCmd;
  Configuration: PWmiResourceConfig;
  Mode: PWmiPdevSetHwModeCmdParam;
  Band: PWmiPdevBandToMac;
  Capability: ^TAth11kHalRegCapabilitiesExt;
begin
  Ath11kWmiInitConfiguration(Wmi, Operation, VdevCount, PeerCount, Wmi.ResourceConfiguration);
  if Ath11kWmiServiceEnabled(Wmi, WmiTlvServiceRegCcExtEventSupport) then
    Wmi.ResourceConfiguration.IsRegCcExtEventSupported := 1;
  HardwareMode := Wmi.PreferredHardwareMode;
  if Wmi.SinglePdevOnly then
    HardwareMode := WmiHostHwModeMax;
  { ath11k_fill_band_to_mac_param. }
  ZeroMemory(@BandToMac, SizeOf(BandToMac));
  for Radio := 0 to Wmi.RadioCount - 1 do
  begin
    Capability := @Wmi.HalRegisterCapabilities[Radio];
    BandToMac[Radio].PdevId := Wmi.Pdevs[Radio].PdevId;
    case Wmi.Pdevs[Radio].SupportedBands of
      WmiHostWlan2g5gCap:
        begin
          BandToMac[Radio].StartFreq := Capability^.Low2ghzChan;
          BandToMac[Radio].EndFreq := Capability^.High5ghzChan;
        end;
      WmiHostWlan2gCap:
        begin
          BandToMac[Radio].StartFreq := Capability^.Low2ghzChan;
          BandToMac[Radio].EndFreq := Capability^.High2ghzChan;
        end;
      WmiHostWlan5gCap:
        begin
          BandToMac[Radio].StartFreq := Capability^.Low5ghzChan;
          BandToMac[Radio].EndFreq := Capability^.High5ghzChan;
        end;
    end;
  end;
  { ath11k_init_cmd_send; no host memory chunks (ath11k asks for none). }
  HardwareModeLength := 0;
  if HardwareMode <> WmiHostHwModeMax then
    HardwareModeLength := SizeOf(TWmiPdevSetHwModeCmdParam) + TlvHdrSize +
      LongWord(Wmi.RadioCount) * SizeOf(TWmiPdevBandToMac);
  Length := SizeOf(TWmiInitCmd) + TlvHdrSize + SizeOf(TWmiResourceConfig) + HardwareModeLength;
  Buffer := Ath11kWmiCommandBuffer(Wmi, Length, Rounded);
  if Buffer = nil then
    Exit(Ath11kWmiErrorNoMemory);
  Command := PWmiInitCmd(Buffer);
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagInitCmd, SizeOf(TWmiInitCmd) - TlvHdrSize);
  Pointer_ := Buffer + SizeOf(TWmiInitCmd);
  Configuration := PWmiResourceConfig(Pointer_);
  CopyResourceConfiguration(Configuration^, Wmi.ResourceConfiguration);
  Configuration^.TlvHeader := Ath11kWmiTlvHeader(WmiTagResourceConfig, SizeOf(TWmiResourceConfig) - TlvHdrSize);
  Inc(Pointer_, SizeOf(TWmiResourceConfig));
  Command^.NumHostMemChunks := 0;
  PLongWord(Pointer_)^ := Ath11kWmiTlvHeader(WmiTagArrayStruct, 0);
  Inc(Pointer_, TlvHdrSize);
  if HardwareMode <> WmiHostHwModeMax then
  begin
    Mode := PWmiPdevSetHwModeCmdParam(Pointer_);
    Mode^.TlvHeader := Ath11kWmiTlvHeader(WmiTagPdevSetHwModeCmd, SizeOf(TWmiPdevSetHwModeCmdParam) - TlvHdrSize);
    Mode^.HwModeIndex := HardwareMode;
    Mode^.NumBandToMac := Wmi.RadioCount;
    Inc(Pointer_, SizeOf(TWmiPdevSetHwModeCmdParam));
    PLongWord(Pointer_)^ := Ath11kWmiTlvHeader(WmiTagArrayStruct,
      LongWord(Wmi.RadioCount) * SizeOf(TWmiPdevBandToMac));
    Inc(Pointer_, TlvHdrSize);
    for Index := 0 to Wmi.RadioCount - 1 do
    begin
      Band := PWmiPdevBandToMac(Pointer_);
      Band^.TlvHeader := Ath11kWmiTlvHeader(WmiTagPdevBandToMac, SizeOf(TWmiPdevBandToMac) - TlvHdrSize);
      Band^.PdevId := BandToMac[Index].PdevId;
      Band^.StartFreq := BandToMac[Index].StartFreq;
      Band^.EndFreq := BandToMac[Index].EndFreq;
      Inc(Pointer_, SizeOf(TWmiPdevBandToMac));
    end;
  end;
  Result := Ath11kWmiSend(Wmi, 0, WmiInitCmdid, Buffer, Rounded);
end;

function Ath11kWmiSetHardwareMode(var Wmi: TAth11kWmi; Mode: LongWord): Integer;
var
  Buffer: PByte;
  Rounded: LongWord;
  Command: PWmiPdevSetHwModeCmdParam;
begin
  Buffer := Ath11kWmiCommandBuffer(Wmi, SizeOf(TWmiPdevSetHwModeCmdParam), Rounded);
  Command := PWmiPdevSetHwModeCmdParam(Buffer);
  Command^.TlvHeader := Ath11kWmiTlvHeader(WmiTagPdevSetHwModeCmd, SizeOf(TWmiPdevSetHwModeCmdParam) - TlvHdrSize);
  Command^.PdevId := WmiPdevIdSoc;
  Command^.HwModeIndex := Mode;
  Result := Ath11kWmiSend(Wmi, 0, WmiPdevSetHwModeCmdid, Buffer, Rounded);
end;

end.
