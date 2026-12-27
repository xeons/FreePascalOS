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

  Translated in part from Linux's ath10k driver
  (drivers/net/wireless/ath/ath10k), licensed ISC:

  Copyright (c) 2005-2011 Atheros Communications Inc.
  Copyright (c) 2011-2017 Qualcomm Atheros, Inc.
  Copyright (c) 2018-2019, The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.

  Permission to use, copy, modify, and/or distribute this software for any
  purpose with or without fee is hereby granted, provided that the above
  copyright notice and this permission notice appear in all copies.

  THE SOFTWARE IS PROVIDED "AS IS" AND THE AUTHOR DISCLAIMS ALL WARRANTIES
  WITH REGARD TO THIS SOFTWARE INCLUDING ALL IMPLIED WARRANTIES OF
  MERCHANTABILITY AND FITNESS. IN NO EVENT SHALL THE AUTHOR BE LIABLE FOR
  ANY SPECIAL, DIRECT, INDIRECT, OR CONSEQUENTIAL DAMAGES OR ANY DAMAGES
  WHATSOEVER RESULTING FROM LOSS OF USE, DATA OR PROFITS, WHETHER IN AN
  ACTION OF CONTRACT, NEGLIGENCE OR OTHER TORTIOUS ACTION, ARISING OUT OF
  OR IN CONNECTION WITH THE USE OR PERFORMANCE OF THIS SOFTWARE.
}

{
  WMI-TLV events, read as wmi-tlv.c's ath10k_wmi_tlv_op_pull_*
  functions read them, pure. ath10k_wmi_tlv_iter's checks come first:
  every TLV's header must fit, its length must fit what is left, and the
  tags in wmi_tlv_policies must be at least their structure's length;
  the last TLV of a tag is the one taken (ath10k_wmi_tlv_iter_parse).
  The service bitmaps are read as WMI_SERVICE_IS_ENABLED and
  WMI_TLV_EXT_SERVICE_IS_ENABLED: the target sets 4 bits of each 32-bit
  word of service ready's map, all 32 of service available's.
}
unit AtherosWireless.WmiEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  AtherosWireless.WmiConstants;

const
  { The parts of the service ready event that must be there. }
  ServiceReadyPartEvent = 1;
  ServiceReadyPartRegulatory = 2;
  ServiceReadyPartBitmap = 4;
  ServiceReadyPartMemoryRequests = 8;
  WmiEventOk = 0;
  WmiEventInvalid = -22;
  WmiEventProtocol = -71;
  WmiEventNoMemory = -12;
  WmiEventNotSupported = -95;
  MaximumMemoryRequests = 16;
  { WMI_CMD_HDR_CMD_ID_MASK. }
  WmiCommandIdMask = $00FFFFFF;
  ServiceBitmapBytes = 128;
  ExtendedServiceBitmapBytes = 16;

type
  { Where ath10k_wmi_tlv_iter stopped: the byte of the TLV's value, its
    tag and length, the bytes there were and the policy's minimum. }
  TWmiTlvRefusal = record
    Offset, Tag, Length, Left, Minimum: Integer;
  end;

  TWmiMemoryRequest = record
    RequestId: LongWord;
    UnitSize: LongWord;
    UnitInfo: LongWord;
    UnitCount: LongWord;
  end;

  TWmiServiceReady = record
    FirmwareBuild: LongWord;
    SoftwareVersion0: LongWord;
    SoftwareVersion1: LongWord;
    PhyCapability: LongWord;
    RfChainCount: LongWord;
    HtCapabilities: LongWord;
    VhtCapabilities: LongWord;
    VhtSupportedMcs: LongWord;
    MinimumTransmitPower: LongWord;
    MaximumTransmitPower: LongWord;
    SystemCapabilities: LongWord;
    EepromRegulatoryDomain: LongWord;
    Low2GhzChannel, High2GhzChannel, Low5GhzChannel, High5GhzChannel: LongWord;
    MemoryRequestCount: Integer;
    { num_mem_reqs as the event gives it. }
    AnnouncedMemoryRequests: LongWord;
    MemoryRequests: array[0..MaximumMemoryRequests - 1] of TWmiMemoryRequest;
    ServiceBitmapLength: Integer;
    ServiceBitmap: array[0..ServiceBitmapBytes - 1] of Byte;
    { Why a parse failed (for the log): the TLV refused (the event's, or
      the memory requests' at MemoryRequestsOffset), the parts missing
      (ServiceReadyPart* bits), the ABI words. }
    Refusal: TWmiTlvRefusal;
    RefusedInMemoryRequests: Boolean;
    MemoryRequestsOffset: Integer;
    MissingParts: LongWord;
    AbiNamespace: array[0..3] of LongWord;
  end;

  TWmiScanEventData = record
    EventType, Reason, Frequency, RequestId, ScanId, VdevId: LongWord;
  end;

  TWmiManagementReceive = record
    Channel, Snr, Rate, PhyMode, Status: LongWord;
    Rssi: array[0..WmiManagementReceiveRssiCount - 1] of LongWord;
    Frame: PByte;
    FrameLength: LongWord;
  end;

  TWmiVdevStartResponse = record
    VdevId, RequestId, ResponseType, Status: LongWord;
  end;

  TWmiRoamEventData = record
    VdevId, Reason: LongWord;
    Rssi: LongInt;
  end;

  { The services the station looks at, as booleans. }
  TWmiServices = record
    Bitmap: array[0..ServiceBitmapBytes - 1] of Byte;
    BitmapLength: Integer;
    Extended: array[0..ExtendedServiceBitmapBytes - 1] of Byte;
    ExtendedValid: Boolean;
  end;

function ReadLe32At(Data: PByte): LongWord; inline;
{ ath10k_wmi_tlv_iter's checks over a whole event. }
function CheckTlvs(Data: PByte; Length: Integer): Integer;
{ The same, saying where it stopped. }
function ExplainTlvs(Data: PByte; Length: Integer; out Refusal: TWmiTlvRefusal): Integer;
{ The last TLV with Tag (its value and length); False if none. }
function FindTlv(Data: PByte; Length: Integer; Tag: Word; out Value: PByte; out ValueLength: Integer): Boolean;

function ParseServiceReady(Data: PByte; Length: Integer; out Ready: TWmiServiceReady): Integer;
function ParseReady(Data: PByte; Length: Integer; out Address: TWmiAddressBytes; out Status: LongWord): Integer;
function ParseServiceAvailable(Data: PByte; Length: Integer; var Services: TWmiServices): Integer;
function ParseScanEvent(Data: PByte; Length: Integer; out Event: TWmiScanEventData): Integer;
function ParseManagementReceive(Data: PByte; Length: Integer; out Receive: TWmiManagementReceive): Integer;
function ParseVdevStartResponse(Data: PByte; Length: Integer; out Response: TWmiVdevStartResponse): Integer;
function ParsePeerKickout(Data: PByte; Length: Integer; out Address: TWmiAddressBytes): Integer;
function ParseRoamEvent(Data: PByte; Length: Integer; out Roam: TWmiRoamEventData): Integer;
function ParseEcho(Data: PByte; Length: Integer; out Value: LongWord): Integer;

{ wmi_tlv_svc_map and wmi_tlv_svc_map_ext over the TLV numbering. }
procedure SetServiceBitmap(var Services: TWmiServices; const Ready: TWmiServiceReady);
function ServiceEnabled(const Services: TWmiServices; Service: LongWord): Boolean;

implementation

uses
  AtherosWireless.Bytes;

const
  TlvHeaderBytes = 4;
  { sizeof(struct wmi_tlv_svc_rdy_ev): 21 words and hw_bd_info[5]. }
  TagServiceReadyMinimum = 104;
  TagHalRegulatoryMinimum = 36;
  TagHostMemoryRequestMinimum = 16;
  TagReadyMinimum = 36;
  TagScanEventMinimum = 24;
  TagManagementReceiveMinimum = 40;
  TagChannelInfoMinimum = 24;
  TagVdevStartResponseMinimum = 16;
  TagPeerKickoutMinimum = 8;
  TagRoamMinimum = 12;
  TagTransmitPauseMinimum = 20;
  { The rest of wmi_tlv_policies: tags the station does not read, whose
    short TLVs still fail the event. }
  TagWowEventInfo = $31;
  TagHostSwbaEvent = $43;
  TagTimInfo = $44;
  TagP2pNoaInfo = $45;
  TagOffloadBeaconStatus = $DE;
  TagP2pNoaEvent = $DF;
  TagDiagnosticDataEvent = $104;
  { wmi_tlv_wow_event_info, wmi_host_swba_event, wmi_tim_info (4-word
    bitmap), wmi_p2p_noa_info (4 descriptors), wmi_tlv_bcn_tx_status_ev,
    wmi_tlv_p2p_noa_ev, wmi_tlv_diag_data_ev. }
  TagWowEventInfoMinimum = 16;
  TagHostSwbaMinimum = 4;
  TagTimInfoMinimum = 32;
  TagP2pNoaInfoMinimum = 68;
  TagOffloadBeaconStatusMinimum = 8;
  TagP2pNoaEventMinimum = 4;
  TagDiagnosticDataMinimum = 4;
  { WMI_SPECTRAL_NOISE_FLOOR_REF_DEFAULT. }
  SpectralNoiseFloorReference = -96;

function ReadLe32At(Data: PByte): LongWord; inline;
begin
  Result := LongWord(Data[0]) or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or
    (LongWord(Data[3]) shl 24);
end;

function ReadLe16At(Data: PByte): Word; inline;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

function MinimumLength(Tag: Word): Integer;
begin
  case Tag of
    TagScanEvent: Result := TagScanEventMinimum;
    TagManagementReceiveHeader: Result := TagManagementReceiveMinimum;
    TagChannelInfoEvent: Result := TagChannelInfoMinimum;
    TagVdevStartResponse: Result := TagVdevStartResponseMinimum;
    TagPeerStaKickout: Result := TagPeerKickoutMinimum;
    TagServiceReady: Result := TagServiceReadyMinimum;
    TagHalRegulatoryCapabilities: Result := TagHalRegulatoryMinimum;
    TagHostMemoryRequest: Result := TagHostMemoryRequestMinimum;
    TagReady: Result := TagReadyMinimum;
    TagRoamEvent: Result := TagRoamMinimum;
    TagTransmitPauseEvent: Result := TagTransmitPauseMinimum;
    TagWowEventInfo: Result := TagWowEventInfoMinimum;
    TagHostSwbaEvent: Result := TagHostSwbaMinimum;
    TagTimInfo: Result := TagTimInfoMinimum;
    TagP2pNoaInfo: Result := TagP2pNoaInfoMinimum;
    TagOffloadBeaconStatus: Result := TagOffloadBeaconStatusMinimum;
    TagP2pNoaEvent: Result := TagP2pNoaEventMinimum;
    TagDiagnosticDataEvent: Result := TagDiagnosticDataMinimum;
  else
    Result := 0;
  end;
end;

function ExplainTlvs(Data: PByte; Length: Integer; out Refusal: TWmiTlvRefusal): Integer;
var
  Position, TlvLength: Integer;
  Tag: Word;
begin
  Refusal.Offset := 0;
  Refusal.Tag := -1;
  Refusal.Length := 0;
  Refusal.Left := 0;
  Refusal.Minimum := 0;
  Position := 0;
  while Position < Length do
  begin
    if Length - Position < TlvHeaderBytes then
    begin
      Refusal.Offset := Position;
      Refusal.Left := Length - Position;
      Refusal.Minimum := TlvHeaderBytes;
      Exit(WmiEventInvalid);
    end;
    { struct wmi_tlv: the length, then the tag. }
    TlvLength := ReadLe16At(Data + Position);
    Tag := ReadLe16At(Data + Position + 2);
    Inc(Position, TlvHeaderBytes);
    Refusal.Offset := Position;
    Refusal.Tag := Tag;
    Refusal.Length := TlvLength;
    Refusal.Left := Length - Position;
    Refusal.Minimum := MinimumLength(Tag);
    if TlvLength > Length - Position then
      Exit(WmiEventInvalid);
    if TlvLength < MinimumLength(Tag) then
      Exit(WmiEventInvalid);
    Inc(Position, TlvLength);
  end;
  Refusal.Tag := -1;
  Result := WmiEventOk;
end;

function CheckTlvs(Data: PByte; Length: Integer): Integer;
var
  Refusal: TWmiTlvRefusal;
begin
  Result := ExplainTlvs(Data, Length, Refusal);
end;

function FindTlv(Data: PByte; Length: Integer; Tag: Word; out Value: PByte; out ValueLength: Integer): Boolean;
var
  Position, TlvLength: Integer;
begin
  Result := False;
  Value := nil;
  ValueLength := 0;
  Position := 0;
  while Length - Position >= TlvHeaderBytes do
  begin
    TlvLength := ReadLe16At(Data + Position);
    if TlvLength > Length - Position - TlvHeaderBytes then
      Exit;
    if ReadLe16At(Data + Position + 2) = Tag then
    begin
      Value := Data + Position + TlvHeaderBytes;
      ValueLength := TlvLength;
      Result := True;
    end;
    Inc(Position, TlvHeaderBytes + TlvLength);
  end;
end;

function ParseServiceReady(Data: PByte; Length: Integer; out Ready: TWmiServiceReady): Integer;
var
  Position, TlvLength, Inner, InnerLength: Integer;
  Tag: Word;
  Event, Regulatory, Bitmap, Requests: PByte;
  BitmapLength, RequestsLength: Integer;
  Request: PByte;
begin
  FillChar(Ready, SizeOf(Ready), 0);
  Result := ExplainTlvs(Data, Length, Ready.Refusal);
  if Result <> WmiEventOk then
    Exit;
  { ath10k_wmi_tlv_svc_rdy_parse: the first array of 32-bit words is the
    service bitmap, the last array of structures the memory requests. }
  Event := nil;
  Regulatory := nil;
  Bitmap := nil;
  Requests := nil;
  BitmapLength := 0;
  RequestsLength := 0;
  Position := 0;
  while Position < Length do
  begin
    TlvLength := ReadLe16At(Data + Position);
    Tag := ReadLe16At(Data + Position + 2);
    case Tag of
      TagServiceReady: Event := Data + Position + TlvHeaderBytes;
      TagHalRegulatoryCapabilities: Regulatory := Data + Position + TlvHeaderBytes;
      TagArrayStruct:
        begin
          Requests := Data + Position + TlvHeaderBytes;
          RequestsLength := TlvLength;
          Ready.MemoryRequestsOffset := Position + TlvHeaderBytes;
        end;
      TagArrayUint32:
        if Bitmap = nil then
        begin
          Bitmap := Data + Position + TlvHeaderBytes;
          BitmapLength := TlvLength;
        end;
    end;
    Inc(Position, TlvHeaderBytes + TlvLength);
  end;
  if Event = nil then
    Ready.MissingParts := Ready.MissingParts or ServiceReadyPartEvent;
  if Regulatory = nil then
    Ready.MissingParts := Ready.MissingParts or ServiceReadyPartRegulatory;
  if Bitmap = nil then
    Ready.MissingParts := Ready.MissingParts or ServiceReadyPartBitmap;
  if Requests = nil then
    Ready.MissingParts := Ready.MissingParts or ServiceReadyPartMemoryRequests;
  if Ready.MissingParts <> 0 then
    Exit(WmiEventProtocol);
  Ready.SoftwareVersion0 := ReadLe32At(Event + 4);
  Ready.AbiNamespace[0] := ReadLe32At(Event + 12);
  Ready.AbiNamespace[1] := ReadLe32At(Event + 16);
  Ready.AbiNamespace[2] := ReadLe32At(Event + 20);
  Ready.AbiNamespace[3] := ReadLe32At(Event + 24);
  if (ReadLe32At(Event + 4) <> WmiAbiVersion0) or (ReadLe32At(Event + 12) <> WmiAbiNamespace0) or
    (ReadLe32At(Event + 16) <> WmiAbiNamespace1) or (ReadLe32At(Event + 20) <> WmiAbiNamespace2) or
    (ReadLe32At(Event + 24) <> WmiAbiNamespace3) then
    Exit(WmiEventNotSupported);
  Ready.FirmwareBuild := ReadLe32At(Event);
  Ready.SoftwareVersion0 := ReadLe32At(Event + 4);
  Ready.SoftwareVersion1 := ReadLe32At(Event + 8);
  Ready.PhyCapability := ReadLe32At(Event + 28);
  Ready.RfChainCount := ReadLe32At(Event + 36);
  Ready.HtCapabilities := ReadLe32At(Event + 40);
  Ready.VhtCapabilities := ReadLe32At(Event + 44);
  Ready.VhtSupportedMcs := ReadLe32At(Event + 48);
  Ready.MinimumTransmitPower := ReadLe32At(Event + 52);
  Ready.MaximumTransmitPower := ReadLe32At(Event + 56);
  Ready.SystemCapabilities := ReadLe32At(Event + 60);
  Ready.AnnouncedMemoryRequests := ReadLe32At(Event + 72);
  Ready.EepromRegulatoryDomain := ReadLe32At(Regulatory);
  Ready.Low2GhzChannel := ReadLe32At(Regulatory + 20);
  Ready.High2GhzChannel := ReadLe32At(Regulatory + 24);
  Ready.Low5GhzChannel := ReadLe32At(Regulatory + 28);
  Ready.High5GhzChannel := ReadLe32At(Regulatory + 32);
  if BitmapLength > ServiceBitmapBytes then
    BitmapLength := ServiceBitmapBytes;
  Ready.ServiceBitmapLength := BitmapLength;
  Move(Bitmap^, Ready.ServiceBitmap[0], BitmapLength);
  { ath10k_wmi_tlv_parse_mem_reqs over the array. }
  Result := ExplainTlvs(Requests, RequestsLength, Ready.Refusal);
  if Result <> WmiEventOk then
  begin
    Ready.RefusedInMemoryRequests := True;
    Exit;
  end;
  Inner := 0;
  while Inner < RequestsLength do
  begin
    InnerLength := ReadLe16At(Requests + Inner);
    Tag := ReadLe16At(Requests + Inner + 2);
    if Tag <> TagHostMemoryRequest then
    begin
      Ready.RefusedInMemoryRequests := True;
      Ready.Refusal.Offset := Inner + TlvHeaderBytes;
      Ready.Refusal.Tag := Tag;
      Ready.Refusal.Length := InnerLength;
      Exit(WmiEventProtocol);
    end;
    if Ready.MemoryRequestCount >= MaximumMemoryRequests then
      Exit(WmiEventNoMemory);
    Request := Requests + Inner + TlvHeaderBytes;
    with Ready.MemoryRequests[Ready.MemoryRequestCount] do
    begin
      RequestId := ReadLe32At(Request);
      UnitSize := ReadLe32At(Request + 4);
      UnitInfo := ReadLe32At(Request + 8);
      UnitCount := ReadLe32At(Request + 12);
    end;
    Inc(Ready.MemoryRequestCount);
    Inc(Inner, TlvHeaderBytes + InnerLength);
  end;
  Result := WmiEventOk;
end;

function ParseReady(Data: PByte; Length: Integer; out Address: TWmiAddressBytes; out Status: LongWord): Integer;
var
  Event: PByte;
  EventLength: Integer;
begin
  FillChar(Address, SizeOf(Address), 0);
  Status := 0;
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagReady, Event, EventLength) then
    Exit(WmiEventProtocol);
  Move(Event[24], Address[0], 6);
  Status := ReadLe32At(Event + 32);
end;

function ParseServiceAvailable(Data: PByte; Length: Integer; var Services: TWmiServices): Integer;
var
  Event: PByte;
  EventLength, Count: Integer;
begin
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagServiceAvailable, Event, EventLength) or (EventLength < 4) then
    Exit(WmiEventOk);
  { service_map_ext follows its le32 length. }
  Count := EventLength - 4;
  if Count > ExtendedServiceBitmapBytes then
    Count := ExtendedServiceBitmapBytes;
  FillChar(Services.Extended, SizeOf(Services.Extended), 0);
  Move(Event[4], Services.Extended[0], Count);
  Services.ExtendedValid := True;
end;

function ParseScanEvent(Data: PByte; Length: Integer; out Event: TWmiScanEventData): Integer;
var
  Value: PByte;
  ValueLength: Integer;
begin
  FillChar(Event, SizeOf(Event), 0);
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagScanEvent, Value, ValueLength) then
    Exit(WmiEventProtocol);
  Event.EventType := ReadLe32At(Value);
  Event.Reason := ReadLe32At(Value + 4);
  Event.Frequency := ReadLe32At(Value + 8);
  Event.RequestId := ReadLe32At(Value + 12);
  Event.ScanId := ReadLe32At(Value + 16);
  Event.VdevId := ReadLe32At(Value + 20);
end;

function ParseManagementReceive(Data: PByte; Length: Integer; out Receive: TWmiManagementReceive): Integer;
var
  Header, Frame: PByte;
  HeaderLength, FrameLength, Index: Integer;
begin
  FillChar(Receive, SizeOf(Receive), 0);
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagManagementReceiveHeader, Header, HeaderLength) or
    not FindTlv(Data, Length, TagArrayByte, Frame, FrameLength) then
    Exit(WmiEventProtocol);
  Receive.Channel := ReadLe32At(Header);
  Receive.Snr := ReadLe32At(Header + 4);
  Receive.Rate := ReadLe32At(Header + 8);
  Receive.PhyMode := ReadLe32At(Header + 12);
  Receive.FrameLength := ReadLe32At(Header + 16);
  Receive.Status := ReadLe32At(Header + 20);
  for Index := 0 to WmiManagementReceiveRssiCount - 1 do
    Receive.Rssi[Index] := ReadLe32At(Header + 24 + Index * 4);
  { The frame must fit what follows the array's start. }
  if QWord(Frame - Data) + Receive.FrameLength > QWord(Length) then
    Exit(WmiEventProtocol);
  Receive.Frame := Frame;
end;

function ParseVdevStartResponse(Data: PByte; Length: Integer; out Response: TWmiVdevStartResponse): Integer;
var
  Value: PByte;
  ValueLength: Integer;
begin
  FillChar(Response, SizeOf(Response), 0);
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagVdevStartResponse, Value, ValueLength) then
    Exit(WmiEventProtocol);
  Response.VdevId := ReadLe32At(Value);
  Response.RequestId := ReadLe32At(Value + 4);
  Response.ResponseType := ReadLe32At(Value + 8);
  Response.Status := ReadLe32At(Value + 12);
end;

function ParsePeerKickout(Data: PByte; Length: Integer; out Address: TWmiAddressBytes): Integer;
var
  Value: PByte;
  ValueLength: Integer;
begin
  FillChar(Address, SizeOf(Address), 0);
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagPeerStaKickout, Value, ValueLength) then
    Exit(WmiEventProtocol);
  Move(Value^, Address[0], 6);
end;

function ParseRoamEvent(Data: PByte; Length: Integer; out Roam: TWmiRoamEventData): Integer;
var
  Value: PByte;
  ValueLength: Integer;
begin
  FillChar(Roam, SizeOf(Roam), 0);
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagRoamEvent, Value, ValueLength) then
    Exit(WmiEventProtocol);
  Roam.VdevId := ReadLe32At(Value);
  Roam.Reason := ReadLe32At(Value + 4);
  Roam.Rssi := LongInt(ReadLe32At(Value + 8)) + SpectralNoiseFloorReference;
end;

function ParseEcho(Data: PByte; Length: Integer; out Value: LongWord): Integer;
var
  Event: PByte;
  EventLength: Integer;
begin
  Value := 0;
  Result := CheckTlvs(Data, Length);
  if Result <> WmiEventOk then
    Exit;
  if not FindTlv(Data, Length, TagEchoEvent, Event, EventLength) or (EventLength < 4) then
    Exit(WmiEventProtocol);
  Value := ReadLe32At(Event);
end;

procedure SetServiceBitmap(var Services: TWmiServices; const Ready: TWmiServiceReady);
begin
  FillChar(Services.Bitmap, SizeOf(Services.Bitmap), 0);
  Move(Ready.ServiceBitmap[0], Services.Bitmap[0], Ready.ServiceBitmapLength);
  Services.BitmapLength := Ready.ServiceBitmapLength;
end;

function ServiceEnabled(const Services: TWmiServices; Service: LongWord): Boolean;
var
  Word32: LongWord;
  Extended: LongWord;
begin
  if Service < WmiMaximumService then
  begin
    { WMI_SERVICE_IS_ENABLED: (id < len) and word[id / 4] bit (id % 4). }
    if Service >= LongWord(Services.BitmapLength) then
      Exit(False);
    if (Service div 4) * 4 + 3 >= LongWord(Services.BitmapLength) then
      Exit(False);
    Word32 := ReadLe32At(@Services.Bitmap[(Service div 4) * 4]);
    Exit((Word32 and (LongWord(1) shl (Service mod 4))) <> 0);
  end;
  { WMI_TLV_EXT_SERVICE_IS_ENABLED with len WMI_TLV_MAX_SERVICE. }
  if not Services.ExtendedValid or (Service >= WmiMaximumExtendedService) then
    Exit(False);
  Extended := Service - WmiMaximumService;
  if (Extended div 32) * 4 + 3 >= ExtendedServiceBitmapBytes then
    Exit(False);
  Word32 := ReadLe32At(@Services.Extended[(Extended div 32) * 4]);
  Result := (Word32 and (LongWord(1) shl (Extended mod 32))) <> 0;
end;

end.
