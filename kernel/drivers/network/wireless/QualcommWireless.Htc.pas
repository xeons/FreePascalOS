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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/htc.c and
  pcic.c's ath11k_pcic_map_service_to_pipe, licensed BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  ath11k's HTC (htc.c): the endpoints over the copy engines, the ready
  message and its credits, service connection (with the pipes of the
  chip's service map), the setup-complete message, credit reports in
  trailers, and the endpoints' receive handlers. Waits pump the copy
  engines through the platform until the control response comes.
  Pure.
}
unit QualcommWireless.Htc;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions,
  QualcommWireless.WmiDefinitions;

const
  Ath11kHtcErrorInvalid = -22;
  Ath11kHtcErrorNoEntry = -2;
  Ath11kHtcErrorTryAgain = -11;
  Ath11kHtcErrorTimedOut = -110;
  Ath11kHtcErrorCommunication = -70;
  Ath11kHtcErrorProtocol = -71;

type
  { An endpoint's receive: the payload after the HTC header, trailer
    taken off. }
  TAth11kHtcReceive = procedure(Context: Pointer; Data: PByte; Length: LongWord);
  TAth11kHtcCredits = procedure(Context: Pointer);

  TAth11kHtcPlatform = record
    Context: Pointer;
    { ath11k_ce_send. }
    Send: function(Context: Pointer; Pipe: Integer; Data: PByte; Length: LongWord; TransferId: Word): Integer;
    { Runs the copy engines for up to the time given. }
    Pump: procedure(Context: Pointer; Milliseconds: LongWord);
    Milliseconds: function(Context: Pointer): QWord;
    { ath11k_ce_poll_send_completed. }
    PollSendCompleted: procedure(Context: Pointer; Pipe: Integer);
  end;

  { struct ath11k_htc_svc_conn_req's handlers. }
  TAth11kHtcEndpointHandlers = record
    Context: Pointer;
    Receive: TAth11kHtcReceive;
    Credits: TAth11kHtcCredits;
  end;

  { struct ath11k_htc_ep. }
  TAth11kHtcEndpoint = record
    Handlers: TAth11kHtcEndpointHandlers;
    EndpointId: Integer;
    ServiceId: Word;
    MaximumTransmitQueueDepth: LongWord;
    MaximumMessageLength: LongWord;
    UplinkPipe: Integer;
    DownlinkPipe: Integer;
    SequenceNumber: Byte;
    TransmitCreditFlow: Boolean;
    TransmitCredits: Integer;
  end;
  PAth11kHtcEndpoint = ^TAth11kHtcEndpoint;

  { struct ath11k_htc_svc_tx_credits. }
  TAth11kHtcServiceCredits = record
    ServiceId: Word;
    CreditAllocation: Byte;
  end;

  { struct ath11k_htc with what it reads of ab. }
  TAth11kHtc = record
    Platform: TAth11kHtcPlatform;
    CreditFlow: Boolean;
    SupportsShadowRegisters: Boolean;
    ServiceMap: PAth11kServicePipe;
    ServiceMapLength: Integer;
    Endpoints: array[0..Ath11kHtcEpCount - 1] of TAth11kHtcEndpoint;
    ServiceAllocations: array[0..Ath11kHtcMaxServiceAllocEntries - 1] of TAth11kHtcServiceCredits;
    TotalTransmitCredits: Integer;
    TargetCreditSize: Integer;
    WmiEndpointCount: Integer;
    ControlResponse: array[0..Ath11kHtcMaxCtrlMsgLen - 1] of Byte;
    ControlResponseLength: Integer;
    ControlResponseDone: Boolean;
    SuspendComplete: Boolean;
    SuspendAcknowledged: Boolean;
    Transmit: array[0..Ath11kHtcControlBufferSize + Ath11kHtcMaxLen - 1] of Byte;
  end;
  PAth11kHtc = ^TAth11kHtc;

  { struct ath11k_htc_svc_conn_req and _resp. }
  TAth11kHtcConnectRequest = record
    ServiceId: Word;
    MaximumSendQueueDepth: LongWord;
    Handlers: TAth11kHtcEndpointHandlers;
  end;
  TAth11kHtcConnectResponse = record
    ResponseCode: Byte;
    EndpointId: Integer;
    MaximumMessageLength: Word;
  end;

{ ath11k_htc_init, with the WMI endpoint count of the preferred hardware
  mode ath11k_wmi_attach chose (WMI_HOST_HW_MODE_MAX: the radios;
  WMI_HOST_HW_MODE_SINGLE on single-pdev chips with two RXDMAs: one). }
function Ath11kHtcInitialize(var Htc: TAth11kHtc; const Platform: TAth11kHtcPlatform; CreditFlow,
  SupportsShadowRegisters: Boolean; ServiceMap: PAth11kServicePipe; ServiceMapLength: Integer;
  PreferredHardwareMode, MaximumRadios: LongWord): Integer;
{ ath11k_htc_rx_completion_handler: what a copy engine received. }
procedure Ath11kHtcReceive(var Htc: TAth11kHtc; Data: PByte; Length: LongWord);
{ ath11k_htc_wait_target: the ready message, its credits. }
function Ath11kHtcWaitTarget(var Htc: TAth11kHtc): Integer;
function Ath11kHtcConnectService(var Htc: TAth11kHtc; const Request: TAth11kHtcConnectRequest;
  out Response: TAth11kHtcConnectResponse): Integer;
{ ath11k_htc_start: setup complete. }
function Ath11kHtcStart(var Htc: TAth11kHtc): Integer;
{ ath11k_htc_send: Payload (without the header) on the endpoint. }
function Ath11kHtcSend(var Htc: TAth11kHtc; EndpointId: Integer; Payload: PByte; Length: LongWord): Integer;
{ ath11k_pcic_map_service_to_pipe. }
function Ath11kHtcMapServiceToPipe(ServiceMap: PAth11kServicePipe; Length: Integer; ServiceId: Word;
  out UplinkPipe, DownlinkPipe: Integer): Integer;

implementation

uses
  Runtime.Memory;

function FieldPrepare(Mask: QWord; Value: QWord): LongWord;
var
  Shift: Integer;
begin
  Shift := 0;
  if Mask <> 0 then
    while ((Mask shr Shift) and 1) = 0 do
      Inc(Shift);
  Result := LongWord((Value shl Shift) and Mask);
end;

function FieldGet(Mask: QWord; Value: LongWord): LongWord;
var
  Shift: Integer;
begin
  Shift := 0;
  if Mask <> 0 then
    while ((Mask shr Shift) and 1) = 0 do
      Inc(Shift);
  Result := LongWord((QWord(Value) and Mask) shr Shift);
end;

function Ath11kHtcMapServiceToPipe(ServiceMap: PAth11kServicePipe; Length: Integer; ServiceId: Word;
  out UplinkPipe, DownlinkPipe: Integer): Integer;
var
  Index: Integer;
  UplinkSet, DownlinkSet: Boolean;
begin
  UplinkPipe := -1;
  DownlinkPipe := -1;
  UplinkSet := False;
  DownlinkSet := False;
  for Index := 0 to Length - 1 do
  begin
    if ServiceMap[Index].ServiceId <> ServiceId then
      Continue;
    case ServiceMap[Index].Direction of
      PipedirIn:
        begin
          DownlinkPipe := ServiceMap[Index].PipeNumber;
          DownlinkSet := True;
        end;
      PipedirOut:
        begin
          UplinkPipe := ServiceMap[Index].PipeNumber;
          UplinkSet := True;
        end;
      PipedirInout:
        begin
          DownlinkPipe := ServiceMap[Index].PipeNumber;
          UplinkPipe := ServiceMap[Index].PipeNumber;
          DownlinkSet := True;
          UplinkSet := True;
        end;
    end;
  end;
  if not UplinkSet or not DownlinkSet then
    Exit(Ath11kHtcErrorNoEntry);
  Result := 0;
end;

{ ath11k_htc_reset_endpoint_states. }
procedure ResetEndpoints(var Htc: TAth11kHtc);
var
  Index: Integer;
begin
  for Index := Ath11kHtcEp0 to Ath11kHtcEpCount - 1 do
  begin
    ZeroMemory(@Htc.Endpoints[Index], SizeOf(TAth11kHtcEndpoint));
    Htc.Endpoints[Index].ServiceId := Ath11kHtcSvcIdUnused;
    Htc.Endpoints[Index].EndpointId := Index;
    Htc.Endpoints[Index].TransmitCreditFlow := True;
    Htc.Endpoints[Index].UplinkPipe := -1;
    Htc.Endpoints[Index].DownlinkPipe := -1;
  end;
end;

function Ath11kHtcSend(var Htc: TAth11kHtc; EndpointId: Integer; Payload: PByte; Length: LongWord): Integer;
var
  Endpoint: PAth11kHtcEndpoint;
  Header: PAth11kHtcHdr;
  Credits, Total: Integer;
  CreditFlowEnabled: Boolean;
begin
  if (EndpointId < 0) or (EndpointId >= Ath11kHtcEpCount) then
    Exit(Ath11kHtcErrorNoEntry);
  Endpoint := @Htc.Endpoints[EndpointId];
  Total := Length + SizeOf(TAth11kHtcHdr);
  if Total > SizeOf(Htc.Transmit) then
    Exit(Ath11kHtcErrorInvalid);
  CreditFlowEnabled := Htc.CreditFlow and Endpoint^.TransmitCreditFlow;
  Credits := 0;
  if CreditFlowEnabled then
  begin
    Credits := (Total + Htc.TargetCreditSize - 1) div Htc.TargetCreditSize;
    if Endpoint^.TransmitCredits < Credits then
      Exit(Ath11kHtcErrorTryAgain);
    Dec(Endpoint^.TransmitCredits, Credits);
  end;
  { ath11k_htc_prepare_tx_skb. }
  Header := @Htc.Transmit[0];
  Header^.HtcInfo := FieldPrepare(HtcHdrEndpointid, EndpointId) or FieldPrepare(HtcHdrPayloadlen, Length);
  if Endpoint^.TransmitCreditFlow then
    Header^.HtcInfo := Header^.HtcInfo or FieldPrepare(HtcHdrFlags, Ath11kHtcFlagNeedCreditUpdate);
  Header^.CtrlInfo := FieldPrepare(HtcHdrControlbytes1, Endpoint^.SequenceNumber);
  Inc(Endpoint^.SequenceNumber);
  if Length > 0 then
    CopyMemory(@Htc.Transmit[SizeOf(TAth11kHtcHdr)], Payload, Length);
  Result := Htc.Platform.Send(Htc.Platform.Context, Endpoint^.UplinkPipe, @Htc.Transmit[0], Total, EndpointId);
  if (Result <> 0) and CreditFlowEnabled then
  begin
    Inc(Endpoint^.TransmitCredits, Credits);
    if Assigned(Endpoint^.Handlers.Credits) then
      Endpoint^.Handlers.Credits(Endpoint^.Handlers.Context);
  end;
end;

{ ath11k_htc_process_credit_report. }
procedure ProcessCreditReport(var Htc: TAth11kHtc; Report: PAth11kHtcCreditReport; Length: Integer);
var
  Index, Reports: Integer;
  Endpoint: PAth11kHtcEndpoint;
begin
  Reports := Length div SizeOf(TAth11kHtcCreditReport);
  for Index := 0 to Reports - 1 do
  begin
    if Report[Index].Eid >= Ath11kHtcEpCount then
      Break;
    Endpoint := @Htc.Endpoints[Report[Index].Eid];
    Inc(Endpoint^.TransmitCredits, Report[Index].Credits);
    if Assigned(Endpoint^.Handlers.Credits) then
      Endpoint^.Handlers.Credits(Endpoint^.Handlers.Context);
  end;
end;

{ ath11k_htc_process_trailer. }
function ProcessTrailer(var Htc: TAth11kHtc; Buffer: PByte; Length: Integer): Integer;
var
  Record_: PAth11kHtcRecordHdr;
begin
  Result := 0;
  while Length > 0 do
  begin
    Record_ := PAth11kHtcRecordHdr(Buffer);
    if Length < SizeOf(TAth11kHtcRecordHdr) then
      Exit(Ath11kHtcErrorInvalid);
    if Record_^.Len > Length then
      Exit(Ath11kHtcErrorInvalid);
    if Htc.CreditFlow and (Record_^.Id = Ath11kHtcRecordCredits) then
    begin
      if Record_^.Len < SizeOf(TAth11kHtcCreditReport) then
        Exit(Ath11kHtcErrorInvalid);
      ProcessCreditReport(Htc, PAth11kHtcCreditReport(Buffer + SizeOf(TAth11kHtcRecordHdr)), Record_^.Len);
    end;
    Inc(Buffer, SizeOf(TAth11kHtcRecordHdr) + Record_^.Len);
    Dec(Length, SizeOf(TAth11kHtcRecordHdr) + Record_^.Len);
  end;
end;

procedure Ath11kHtcReceive(var Htc: TAth11kHtc; Data: PByte; Length: LongWord);
var
  Header: PAth11kHtcHdr;
  Endpoint: PAth11kHtcEndpoint;
  EndpointId, PayloadLength, TrailerLength, MessageId: LongWord;
  Body: PByte;
  BodyLength: LongWord;
begin
  if Length < SizeOf(TAth11kHtcHdr) then
    Exit;
  Header := PAth11kHtcHdr(Data);
  Body := Data + SizeOf(TAth11kHtcHdr);
  BodyLength := Length - SizeOf(TAth11kHtcHdr);
  EndpointId := FieldGet(HtcHdrEndpointid, Header^.HtcInfo);
  if EndpointId >= Ath11kHtcEpCount then
    Exit;
  Endpoint := @Htc.Endpoints[EndpointId];
  PayloadLength := FieldGet(HtcHdrPayloadlen, Header^.HtcInfo);
  if PayloadLength + SizeOf(TAth11kHtcHdr) > Ath11kHtcMaxLen then
    Exit;
  if BodyLength < PayloadLength then
    Exit;
  TrailerLength := 0;
  if (FieldGet(HtcHdrFlags, Header^.HtcInfo) and Ath11kHtcFlagTrailerPresent) <> 0 then
  begin
    TrailerLength := FieldGet(HtcHdrControlbytes0, Header^.CtrlInfo);
    if (TrailerLength < SizeOf(TAth11kHtcRecordHdr)) or (TrailerLength > PayloadLength) then
      Exit;
    if ProcessTrailer(Htc, Body + PayloadLength - TrailerLength, TrailerLength) <> 0 then
      Exit;
    { skb_trim(skb, skb->len - trailer_len). }
    BodyLength := BodyLength - TrailerLength;
  end;
  if TrailerLength >= PayloadLength then
    Exit;
  if EndpointId = Ath11kHtcEp0 then
  begin
    if BodyLength < SizeOf(TAth11kHtcMsg) then
      Exit;
    MessageId := FieldGet(HtcMsgMessageid, PAth11kHtcMsg(Body)^.MsgSvcId);
    case MessageId of
      Ath11kHtcMsgReadyId, Ath11kHtcMsgConnectServiceRespId:
        begin
          if Htc.ControlResponseDone then
            Exit;
          Htc.ControlResponseLength := BodyLength;
          if Htc.ControlResponseLength > Ath11kHtcMaxCtrlMsgLen then
            Htc.ControlResponseLength := Ath11kHtcMaxCtrlMsgLen;
          CopyMemory(@Htc.ControlResponse[0], Body, Htc.ControlResponseLength);
          Htc.ControlResponseDone := True;
        end;
      Ath11kHtcMsgSendSuspendComplete:
        begin
          Htc.SuspendAcknowledged := True;
          Htc.SuspendComplete := True;
        end;
      Ath11kHtcMsgNackSuspend:
        begin
          Htc.SuspendAcknowledged := False;
          Htc.SuspendComplete := True;
        end;
    end;
    Exit;
  end;
  if Assigned(Endpoint^.Handlers.Receive) then
    Endpoint^.Handlers.Receive(Endpoint^.Handlers.Context, Body, BodyLength);
  if Assigned(Htc.Platform.PollSendCompleted) then
    Htc.Platform.PollSendCompleted(Htc.Platform.Context, Endpoint^.UplinkPipe);
end;

{ wait_for_completion_timeout on ctl_resp. }
function WaitControlResponse(var Htc: TAth11kHtc; Milliseconds: LongWord): Boolean;
var
  Deadline: QWord;
begin
  Deadline := Htc.Platform.Milliseconds(Htc.Platform.Context) + Milliseconds;
  while not Htc.ControlResponseDone and (Htc.Platform.Milliseconds(Htc.Platform.Context) < Deadline) do
    Htc.Platform.Pump(Htc.Platform.Context, 10);
  Result := Htc.ControlResponseDone;
end;

{ ath11k_htc_setup_target_buffer_assignments. }
function SetupTargetBufferAssignments(var Htc: TAth11kHtc): Integer;
const
  ServiceIds: array[0..2] of Word = (Ath11kHtcSvcIdWmiControl, Ath11kHtcSvcIdWmiControlMac1,
    Ath11kHtcSvcIdWmiControlMac2);
var
  Index, Credits: Integer;
begin
  if (Htc.WmiEndpointCount = 0) or (Htc.WmiEndpointCount > Length(ServiceIds)) then
    Exit(Ath11kHtcErrorInvalid);
  Credits := Htc.TotalTransmitCredits div Htc.WmiEndpointCount;
  for Index := 0 to Htc.WmiEndpointCount - 1 do
  begin
    Htc.ServiceAllocations[Index].ServiceId := ServiceIds[Index];
    Htc.ServiceAllocations[Index].CreditAllocation := Byte(Credits);
  end;
  Result := 0;
end;

function Ath11kHtcWaitTarget(var Htc: TAth11kHtc): Integer;
var
  Ready: PAth11kHtcReady;
  MessageId: LongWord;
begin
  if not WaitControlResponse(Htc, Ath11kHtcWaitTimeoutHz) then
    { "polling..": Linux services every copy engine and waits again. }
    if not WaitControlResponse(Htc, Ath11kHtcWaitTimeoutHz) then
      Exit(Ath11kHtcErrorTimedOut);
  if Htc.ControlResponseLength < SizeOf(TAth11kHtcReady) then
    Exit(Ath11kHtcErrorCommunication);
  Ready := PAth11kHtcReady(@Htc.ControlResponse[0]);
  MessageId := FieldGet(HtcMsgMessageid, Ready^.IdCreditCount);
  if MessageId <> Ath11kHtcMsgReadyId then
    Exit(Ath11kHtcErrorCommunication);
  Htc.TotalTransmitCredits := FieldGet(HtcReadyMsgCreditcount, Ready^.IdCreditCount);
  Htc.TargetCreditSize := FieldGet(HtcReadyMsgCreditsize, Ready^.SizeEp);
  if (Htc.TotalTransmitCredits = 0) or (Htc.TargetCreditSize = 0) then
    Exit(Ath11kHtcErrorCommunication);
  { Firmware with shadow registers takes one command at a time. }
  if Htc.SupportsShadowRegisters then
    Htc.TotalTransmitCredits := 1;
  SetupTargetBufferAssignments(Htc);
  Result := 0;
end;

{ ath11k_htc_get_credit_allocation. }
function CreditAllocation(var Htc: TAth11kHtc; ServiceId: Word): Byte;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to Ath11kHtcMaxServiceAllocEntries - 1 do
    if Htc.ServiceAllocations[Index].ServiceId = ServiceId then
      Result := Htc.ServiceAllocations[Index].CreditAllocation;
end;

function Ath11kHtcConnectService(var Htc: TAth11kHtc; const Request: TAth11kHtcConnectRequest;
  out Response: TAth11kHtcConnectResponse): Integer;
var
  Message: TAth11kHtcConnSvc;
  Reply: TAth11kHtcConnSvcResp;
  AssignedId: Integer;
  MaximumMessageSize, MessageId: LongWord;
  DisableCreditFlow: Boolean;
  Flags: LongWord;
  TransmitAllocation: Byte;
  Endpoint: PAth11kHtcEndpoint;
begin
  ZeroMemory(@Response, SizeOf(Response));
  ZeroMemory(@Reply, SizeOf(Reply));
  DisableCreditFlow := False;
  TransmitAllocation := 0;
  if Request.ServiceId = Ath11kHtcSvcIdRsvdCtrl then
  begin
    DisableCreditFlow := True;
    AssignedId := Ath11kHtcEp0;
    MaximumMessageSize := Ath11kHtcMaxCtrlMsgLen;
  end
  else
  begin
    TransmitAllocation := CreditAllocation(Htc, Request.ServiceId);
    ZeroMemory(@Message, SizeOf(Message));
    Message.MsgSvcId := FieldPrepare(HtcMsgMessageid, Ath11kHtcMsgConnectServiceId);
    Flags := FieldPrepare(Ath11kHtcConnFlagsRecvAlloc, TransmitAllocation);
    if not ((Request.ServiceId = Ath11kHtcSvcIdWmiControl) or (Request.ServiceId = Ath11kHtcSvcIdWmiControlMac1) or
      (Request.ServiceId = Ath11kHtcSvcIdWmiControlMac2)) then
    begin
      Flags := Flags or Ath11kHtcConnFlagsDisableCreditFlowCtrl;
      DisableCreditFlow := True;
    end;
    if not Htc.CreditFlow then
    begin
      Flags := Flags or Ath11kHtcConnFlagsDisableCreditFlowCtrl;
      DisableCreditFlow := True;
    end;
    Message.FlagsLen := FieldPrepare(HtcSvcMsgConnectionflags, Flags);
    Message.MsgSvcId := Message.MsgSvcId or FieldPrepare(HtcSvcMsgServiceId, Request.ServiceId);
    Htc.ControlResponseDone := False;
    Result := Ath11kHtcSend(Htc, Ath11kHtcEp0, @Message, SizeOf(Message));
    if Result <> 0 then
      Exit;
    if not WaitControlResponse(Htc, Ath11kHtcConnSvcTimeoutHz) then
      Exit(Ath11kHtcErrorTimedOut);
    CopyMemory(@Reply, @Htc.ControlResponse[0], SizeOf(Reply));
    MessageId := FieldGet(HtcMsgMessageid, Reply.MsgSvcId);
    if (MessageId <> Ath11kHtcMsgConnectServiceRespId) or (Htc.ControlResponseLength < SizeOf(Reply)) then
      Exit(Ath11kHtcErrorProtocol);
    Response.ResponseCode := FieldGet(HtcSvcRespMsgStatus, Reply.FlagsLen);
    if Response.ResponseCode <> Ath11kHtcConnSvcStatusSuccess then
      Exit(Ath11kHtcErrorProtocol);
    AssignedId := FieldGet(HtcSvcRespMsgEndpointid, Reply.FlagsLen);
    MaximumMessageSize := FieldGet(HtcSvcRespMsgMaxmsgsize, Reply.FlagsLen);
  end;
  if AssignedId >= Ath11kHtcEpCount then
    Exit(Ath11kHtcErrorProtocol);
  if MaximumMessageSize = 0 then
    Exit(Ath11kHtcErrorProtocol);
  Endpoint := @Htc.Endpoints[AssignedId];
  Endpoint^.EndpointId := AssignedId;
  if Endpoint^.ServiceId <> Ath11kHtcSvcIdUnused then
    Exit(Ath11kHtcErrorProtocol);
  Response.EndpointId := AssignedId;
  { Linux reads both from the response; the control endpoint's is the
    zeroed dummy. }
  Response.MaximumMessageLength := FieldGet(HtcSvcRespMsgMaxmsgsize, Reply.FlagsLen);
  Endpoint^.ServiceId := Request.ServiceId;
  Endpoint^.MaximumTransmitQueueDepth := Request.MaximumSendQueueDepth;
  Endpoint^.MaximumMessageLength := FieldGet(HtcSvcRespMsgMaxmsgsize, Reply.FlagsLen);
  Endpoint^.TransmitCredits := TransmitAllocation;
  Endpoint^.Handlers := Request.Handlers;
  Result := Ath11kHtcMapServiceToPipe(Htc.ServiceMap, Htc.ServiceMapLength, Endpoint^.ServiceId,
    Endpoint^.UplinkPipe, Endpoint^.DownlinkPipe);
  if Result <> 0 then
    Exit;
  if DisableCreditFlow and Endpoint^.TransmitCreditFlow then
    Endpoint^.TransmitCreditFlow := False;
end;

function Ath11kHtcStart(var Htc: TAth11kHtc): Integer;
var
  Message: TAth11kHtcSetupCompleteExtended;
begin
  ZeroMemory(@Message, SizeOf(Message));
  Message.MsgId := FieldPrepare(HtcMsgMessageid, Ath11kHtcMsgSetupCompleteExId);
  if not Htc.CreditFlow then
    Message.Flags := Message.Flags or Ath11kGlobalDisableCreditFlow;
  Result := Ath11kHtcSend(Htc, Ath11kHtcEp0, @Message, SizeOf(Message));
end;

function Ath11kHtcInitialize(var Htc: TAth11kHtc; const Platform: TAth11kHtcPlatform; CreditFlow,
  SupportsShadowRegisters: Boolean; ServiceMap: PAth11kServicePipe; ServiceMapLength: Integer;
  PreferredHardwareMode, MaximumRadios: LongWord): Integer;
var
  Request: TAth11kHtcConnectRequest;
  Response: TAth11kHtcConnectResponse;
begin
  ZeroMemory(@Htc, SizeOf(Htc));
  Htc.Platform := Platform;
  Htc.CreditFlow := CreditFlow;
  Htc.SupportsShadowRegisters := SupportsShadowRegisters;
  Htc.ServiceMap := ServiceMap;
  Htc.ServiceMapLength := ServiceMapLength;
  ResetEndpoints(Htc);
  case PreferredHardwareMode of
    WmiHostHwModeSingle:
      Htc.WmiEndpointCount := 1;
    WmiHostHwModeDbs, WmiHostHwModeDbsOrSbs:
      Htc.WmiEndpointCount := 2;
    WmiHostHwModeDbsSbs:
      Htc.WmiEndpointCount := 3;
  else
    Htc.WmiEndpointCount := MaximumRadios;
  end;
  ZeroMemory(@Request, SizeOf(Request));
  Request.MaximumSendQueueDepth := Ath11kNumControlTxBuffers;
  Request.ServiceId := Ath11kHtcSvcIdRsvdCtrl;
  Result := Ath11kHtcConnectService(Htc, Request, Response);
  { init_completion: the ready message is waited for next. }
  Htc.ControlResponseDone := False;
end;

end.
