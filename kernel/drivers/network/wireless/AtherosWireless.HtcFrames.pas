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
  HTC's wire format (htc.h) and the parts of htc.c that only read or
  write it: the 8-byte header, the trailer's records (each behind a
  4-byte struct ath10k_ath10k_htc_record_hdr: id, len, two pad bytes),
  the credit reports they return, the READY message and its extended
  form, CONNECT_SERVICE and its response, SETUP_COMPLETE_EX, and the
  credits a message takes (DIV_ROUND_UP of its length, header counted,
  by the endpoint's credit size). No kernel state: the host test runs
  the credit flow on these.
}
unit AtherosWireless.HtcFrames;

{$mode objfpc}
{$pointermath on}

interface

const
  { enum ath10k_htc_ep_id: ATH10K_HTC_EP_0 .. ATH10K_HTC_EP_8. }
  HtcEndpointCount = 9;
  HtcControlEndpoint = 0;
  { sizeof(struct ath10k_htc_hdr), ATH10K_HTC_MAX_LEN,
    ATH10K_HTC_MAX_CTRL_MSG_LEN. }
  HtcHeaderBytes = 8;
  HtcMaximumLength = 4096;
  HtcControlResponseCapacity = 256;
  { sizeof(struct ath10k_ath10k_htc_record_hdr), of
    ath10k_htc_credit_report, ath10k_htc_lookahead_report and
    ath10k_htc_lookahead_bundle. }
  HtcRecordHeaderBytes = 4;
  HtcCreditReportBytes = 4;
  HtcLookaheadReportBytes = 12;
  HtcLookaheadBundleBytes = 4;
  { HTC_HOST_MAX_MSG_PER_RX_BUNDLE. }
  HtcHostMaximumMessagesPerReceiveBundle = 32;
  { enum ath10k_htc_tx_flags, ath10k_htc_rx_flags. }
  HtcFlagNeedCreditUpdate = $01;
  HtcFlagSendBundle = $02;
  HtcFlagReceiveOneMoreBlock = $01;
  HtcFlagTrailerPresent = $02;
  { enum ath10k_ath10k_htc_msg_id. }
  HtcMessageReady = 1;
  HtcMessageConnectService = 2;
  HtcMessageConnectServiceResponse = 3;
  HtcMessageSetupComplete = 4;
  HtcMessageSetupCompleteExtended = 5;
  HtcMessageSendSuspendComplete = 6;
  { enum ath10k_ath10k_htc_record_id. }
  HtcRecordNull = 0;
  HtcRecordCredits = 1;
  HtcRecordLookahead = 2;
  HtcRecordLookaheadBundle = 3;
  { enum ath10k_htc_conn_flags. }
  HtcConnectReduceCreditDribble = $0004;
  HtcConnectDisableCreditFlow = $0008;
  HtcConnectReceiveAllocationMask = $FF00;
  HtcConnectReceiveAllocationShift = 8;
  { enum ath10k_htc_conn_svc_status. }
  HtcConnectStatusSuccess = 0;
  HtcConnectStatusNotFound = 1;
  HtcConnectStatusFailed = 2;
  HtcConnectStatusNoResources = 3;
  HtcConnectStatusNoMoreEndpoints = 4;
  { ATH10K_HTC_MSG_READY_EXT_ALT_DATA_MASK. }
  HtcReadyExtendedAlternateDataMask = $FFF;
  { Message sizes, the 2-byte message id counted: struct ath10k_htc_ready,
    ath10k_htc_ready_extended, ath10k_htc_conn_svc,
    ath10k_htc_conn_svc_response, ath10k_htc_setup_complete_extended. }
  HtcReadyMessageBytes = 2 + 6;
  HtcReadyExtendedMessageBytes = 2 + 10;
  HtcConnectServiceMessageBytes = 2 + 6;
  HtcConnectServiceResponseBytes = 2 + 6;
  HtcSetupCompleteExtendedBytes = 2 + 10;

  HtcFrameOk = 0;
  HtcFrameInvalid = -22;
  HtcFrameCommunication = -70;
  HtcFrameProtocol = -71;

type
  { Credits a trailer gave back, by endpoint. }
  THtcCreditReturn = array[0..HtcEndpointCount - 1] of LongInt;

  THtcReady = record
    TotalCredits: LongInt;
    CreditSize: LongInt;
    MaximumEndpoints: Byte;
    Extended: Boolean;
    HtcVersion: Byte;
    MaximumMessagesPerBundle: Byte;
    AlternateCreditSize: LongInt;
  end;

  THtcConnectResponse = record
    Service: Word;
    Status: Byte;
    Endpoint: Byte;
    MaximumMessageSize: Word;
  end;

{ DIV_ROUND_UP(len, tx_credit_size): Length counts the HTC header. }
function HtcCreditsFor(Length, CreditSize: LongInt): LongInt;
{ ath10k_htc_consume_credit with consume: Credits lowered by what a
  message of Length bytes (header counted) takes, or False (-EAGAIN)
  when there are too few. Without credit flow, always True. }
function HtcConsumeCredits(var Credits: LongInt; CreditFlow: Boolean; Length, CreditSize: LongInt): Boolean;
{ ath10k_htc_prepare_tx_skb: the header in front of PayloadLength bytes. }
procedure WriteHtcHeader(Buffer: PByte; Endpoint: Byte; CreditFlow: Boolean; PayloadLength: Word; Sequence: Byte);
{ ath10k_htc_process_trailer (with ath10k_htc_process_credit_report,
  _lookahead and _lookahead_bundle): Returned gets each endpoint's
  credits added. HtcFrameOk or HtcFrameInvalid; the reports before a bad
  record count, as in Linux. }
function ProcessHtcTrailer(Buffer: PByte; Length: Integer; MaximumMessagesPerBundle: Integer;
  var Returned: THtcCreditReturn): Integer;
{ ath10k_htc_rx_completion_handler's checks of a received message: the
  endpoint, the payload's length and the trailer's. TrailerLength is 0
  without one. HtcFrameOk, or HtcFrameInvalid for a message Linux drops. }
function CheckHtcReceive(Data: PByte; Length: Integer; out Endpoint: Byte; out PayloadLength, TrailerLength: Integer): Integer;
{ ath10k_htc_wait_target's reading of READY (Message starts at the
  message id). use_fw_tx_credits holds for QCA6174 and QCA9377. }
function ParseHtcReady(Message: PByte; Length: Integer; out Ready: THtcReady): Integer;
{ CONNECT_SERVICE: Allocation credits, credit flow off unless WMI's. }
function BuildHtcConnectService(Buffer: PByte; Service: Word; Allocation: Byte; DisableCreditFlow: Boolean): Integer;
function ParseHtcConnectResponse(Message: PByte; Length: Integer; out Response: THtcConnectResponse): Integer;
{ SETUP_COMPLETE_EX, flags 0 (the receive bundle flag is SDIO's). }
function BuildHtcSetupCompleteExtended(Buffer: PByte): Integer;

implementation

uses
  AtherosWireless.Bytes;

function GetLe16(Data: PByte): Word; inline;
begin
  Result := Word(Data[0]) or (Word(Data[1]) shl 8);
end;

procedure PutLe16(Data: PByte; Value: Word); inline;
begin
  Data[0] := Value and $FF;
  Data[1] := Value shr 8;
end;

function HtcCreditsFor(Length, CreditSize: LongInt): LongInt;
begin
  Result := (Length + CreditSize - 1) div CreditSize;
end;

function HtcConsumeCredits(var Credits: LongInt; CreditFlow: Boolean; Length, CreditSize: LongInt): Boolean;
var
  Needed: LongInt;
begin
  if not CreditFlow then
    Exit(True);
  Needed := HtcCreditsFor(Length, CreditSize);
  if Credits < Needed then
    Exit(False);
  Dec(Credits, Needed);
  Result := True;
end;

procedure WriteHtcHeader(Buffer: PByte; Endpoint: Byte; CreditFlow: Boolean; PayloadLength: Word; Sequence: Byte);
begin
  FillChar(Buffer^, HtcHeaderBytes, 0);
  Buffer[0] := Endpoint;
  if CreditFlow then
    Buffer[1] := HtcFlagNeedCreditUpdate;
  PutLe16(Buffer + 2, PayloadLength);
  Buffer[5] := Sequence;
end;

procedure ProcessCreditReport(Report: PByte; Length: Integer; var Returned: THtcCreditReturn);
var
  Count, Index: Integer;
  Endpoint: Byte;
begin
  Count := Length div HtcCreditReportBytes;
  for Index := 0 to Count - 1 do
  begin
    Endpoint := Report[Index * HtcCreditReportBytes];
    if Endpoint >= HtcEndpointCount then
      Break;
    Inc(Returned[Endpoint], Report[Index * HtcCreditReportBytes + 1]);
  end;
end;

function ProcessHtcTrailer(Buffer: PByte; Length: Integer; MaximumMessagesPerBundle: Integer;
  var Returned: THtcCreditReturn): Integer;
var
  RecordId, RecordLength, BundleCount: Integer;
begin
  Result := HtcFrameOk;
  while Length > 0 do
  begin
    if Length < HtcRecordHeaderBytes then
      Exit(HtcFrameInvalid);
    RecordId := Buffer[0];
    RecordLength := Buffer[1];
    if RecordLength > Length then
      Exit(HtcFrameInvalid);
    case RecordId of
      HtcRecordCredits:
        begin
          if RecordLength < HtcCreditReportBytes then
            Exit(HtcFrameInvalid);
          ProcessCreditReport(Buffer + HtcRecordHeaderBytes, RecordLength, Returned);
        end;
      { The look-ahead words are SDIO's: PCI passes no place for them,
        so a valid or invalid report is only skipped. }
      HtcRecordLookahead:
        if RecordLength < HtcLookaheadReportBytes then
          Exit(HtcFrameInvalid);
      HtcRecordLookaheadBundle:
        begin
          BundleCount := RecordLength div HtcLookaheadBundleBytes;
          if (BundleCount = 0) or (BundleCount > MaximumMessagesPerBundle) then
            Exit(HtcFrameInvalid);
        end;
    end;
    Inc(Buffer, HtcRecordHeaderBytes + RecordLength);
    Dec(Length, HtcRecordHeaderBytes + RecordLength);
  end;
end;

function CheckHtcReceive(Data: PByte; Length: Integer; out Endpoint: Byte; out PayloadLength, TrailerLength: Integer): Integer;
begin
  Endpoint := 0;
  PayloadLength := 0;
  TrailerLength := 0;
  if Length < HtcHeaderBytes then
    Exit(HtcFrameInvalid);
  Endpoint := Data[0];
  if Endpoint >= HtcEndpointCount then
    Exit(HtcFrameInvalid);
  PayloadLength := GetLe16(Data + 2);
  if PayloadLength + HtcHeaderBytes > HtcMaximumLength then
    Exit(HtcFrameInvalid);
  if Length - HtcHeaderBytes < PayloadLength then
    Exit(HtcFrameInvalid);
  if (Data[1] and HtcFlagTrailerPresent) <> 0 then
  begin
    TrailerLength := Data[4];
    if (TrailerLength < HtcRecordHeaderBytes) or (TrailerLength > PayloadLength) then
      Exit(HtcFrameInvalid);
  end;
  Result := HtcFrameOk;
end;

function ParseHtcReady(Message: PByte; Length: Integer; out Ready: THtcReady): Integer;
begin
  FillChar(Ready, SizeOf(Ready), 0);
  if Length < HtcReadyMessageBytes then
    Exit(HtcFrameCommunication);
  if GetLe16(Message) <> HtcMessageReady then
    Exit(HtcFrameCommunication);
  Ready.TotalCredits := GetLe16(Message + 2);
  Ready.CreditSize := GetLe16(Message + 4);
  Ready.MaximumEndpoints := Message[6];
  if (Ready.TotalCredits = 0) or (Ready.CreditSize = 0) then
    Exit(HtcFrameCommunication);
  { Only its size tells the extended message. }
  if Length >= HtcReadyExtendedMessageBytes then
  begin
    Ready.Extended := True;
    Ready.HtcVersion := Message[8];
    Ready.MaximumMessagesPerBundle := Message[9];
    if Ready.MaximumMessagesPerBundle > HtcHostMaximumMessagesPerReceiveBundle then
      Ready.MaximumMessagesPerBundle := HtcHostMaximumMessagesPerReceiveBundle;
    Ready.AlternateCreditSize := GetLe16(Message + 10) and HtcReadyExtendedAlternateDataMask;
  end;
  Result := HtcFrameOk;
end;

function BuildHtcConnectService(Buffer: PByte; Service: Word; Allocation: Byte; DisableCreditFlow: Boolean): Integer;
var
  Flags: Word;
begin
  FillChar(Buffer^, HtcConnectServiceMessageBytes, 0);
  Flags := (Word(Allocation) shl HtcConnectReceiveAllocationShift) and HtcConnectReceiveAllocationMask;
  if DisableCreditFlow then
    Flags := Flags or HtcConnectDisableCreditFlow;
  PutLe16(Buffer, HtcMessageConnectService);
  PutLe16(Buffer + 2, Service);
  PutLe16(Buffer + 4, Flags);
  Result := HtcConnectServiceMessageBytes;
end;

function ParseHtcConnectResponse(Message: PByte; Length: Integer; out Response: THtcConnectResponse): Integer;
begin
  FillChar(Response, SizeOf(Response), 0);
  if (Length < HtcConnectServiceResponseBytes) or (GetLe16(Message) <> HtcMessageConnectServiceResponse) then
    Exit(HtcFrameProtocol);
  Response.Service := GetLe16(Message + 2);
  Response.Status := Message[4];
  Response.Endpoint := Message[5];
  Response.MaximumMessageSize := GetLe16(Message + 6);
  Result := HtcFrameOk;
end;

function BuildHtcSetupCompleteExtended(Buffer: PByte): Integer;
begin
  FillChar(Buffer^, HtcSetupCompleteExtendedBytes, 0);
  PutLe16(Buffer, HtcMessageSetupCompleteExtended);
  Result := HtcSetupCompleteExtendedBytes;
end;

end.
