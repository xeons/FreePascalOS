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

unit WirelessTest.AtherosHtc;

{ HTC's credit flow for WMI as the QCA9377 on the Acer runs it: READY
  gives the WMI endpoint its credits, the init command and vdev_create
  use them up, and vdev_delete has to wait until a received message's
  trailer reports them back (htc.c's ath10k_htc_process_trailer, each
  record behind a 4-byte header). The trailer is read with
  AtherosWireless.HtcFrames, the code the driver runs. The driver once
  read 2-byte record headers: every credit report fell on the pad
  bytes, no credit came back, and "wmi command 05002 timed out waiting
  for credits" stopped the boot. }

{$mode objfpc}{$H+}
{$pointermath on}

interface

procedure TestAtherosHtc;

implementation

uses
  SysUtils,
  TestChecks,
  AtherosWireless.HtcFrames,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands;

const
  WmiEndpoint = 1;
  WmiHeaderBytes = 4;

function Zeros(Count: Integer): string;
begin
  Result := StringOfChar('0', Count * 2);
end;

var
  Credits: LongInt;
  CreditSize: LongInt;
  Sent: Integer;

{ A WMI command of Length bytes (its header counted) on the WMI
  endpoint, as HtcSend takes its credits. }
function SendCommand(Length: Integer): Boolean;
begin
  Result := HtcConsumeCredits(Credits, True, Length + WmiHeaderBytes + HtcHeaderBytes, CreditSize);
  if Result then
    Inc(Sent);
end;

{ What HtcReceive does with a received message: the header checked, the
  trailer's credits handed to their endpoints. The payload left over is
  returned. }
function Receive(const Hex: string; var Returned: THtcCreditReturn; MaximumPerBundle: Integer;
  out Status: Integer): Integer;
var
  Bytes: TByteArray;
  Endpoint: Byte;
  PayloadLength, TrailerLength: Integer;
begin
  Bytes := HexToBytes(Hex);
  Result := -1;
  Status := CheckHtcReceive(@Bytes[0], Length(Bytes), Endpoint, PayloadLength, TrailerLength);
  if Status <> HtcFrameOk then
    Exit;
  if TrailerLength > 0 then
  begin
    Status := ProcessHtcTrailer(@Bytes[HtcHeaderBytes + PayloadLength - TrailerLength], TrailerLength,
      MaximumPerBundle, Returned);
    if Status <> HtcFrameOk then
      Exit;
  end;
  Result := PayloadLength - TrailerLength;
end;

procedure TestReady;
var
  Bytes: TByteArray;
  Ready: THtcReady;
begin
  { READY: id 1, 2 credits of 1792 bytes, 9 endpoints, then the
    extended part: HTC 2.1, bundles of 0, alternate size 0. }
  Bytes := HexToBytes('0100' + '0200' + '0007' + '09' + '00' + '01' + '00' + '0000');
  Check(ParseHtcReady(@Bytes[0], Length(Bytes), Ready) = HtcFrameOk, 'htc: READY is parsed');
  Check((Ready.TotalCredits = 2) and (Ready.CreditSize = 1792), 'htc: READY gives 2 credits of 1792 bytes');
  Check(Ready.Extended and (Ready.HtcVersion = 1) and (Ready.MaximumMessagesPerBundle = 0) and
    (Ready.AlternateCreditSize = 0), 'htc: the extended READY');
  Check(ParseHtcReady(@Bytes[0], 7, Ready) <> HtcFrameOk, 'htc: a READY shorter than 8 bytes is refused');
  Bytes := HexToBytes('0100' + '0000' + '0007' + '0900');
  Check(ParseHtcReady(@Bytes[0], Length(Bytes), Ready) <> HtcFrameOk, 'htc: READY without credits is refused');
  Bytes := HexToBytes('0100' + '0400' + '0007' + '0900' + '0120' + '4006');
  Check((ParseHtcReady(@Bytes[0], Length(Bytes), Ready) = HtcFrameOk) and (Ready.MaximumMessagesPerBundle = 32) and
    (Ready.AlternateCreditSize = $640), 'htc: bundles capped at 32, the alternate size masked to 12 bits');
end;

procedure TestCreditFlow;
var
  Returned: THtcCreditReturn;
  Parameters: TWmiInitParameters;
  Command: array[0..2047] of Byte;
  Address: TWmiAddress;
  Status, Payload: Integer;
begin
  Credits := 2;
  CreditSize := 1792;
  Sent := 0;
  FillChar(Parameters, SizeOf(Parameters), 0);
  FillChar(Address, SizeOf(Address), 0);
  Check(SendCommand(BuildInit(@Command[0], Parameters)), 'htc: the init command takes a credit');
  Check(SendCommand(BuildVdevCreate(@Command[0], 0, 2, 0, Address)), 'htc: vdev_create takes the last credit');
  Check(Credits = 0, 'htc: no credit is left');
  Check(not SendCommand(8), 'htc: vdev_delete waits for credits');

  { The ready event on the WMI endpoint (8 bytes of payload) with a
    trailer: one credit record (id 1, len 4, pads) reporting 2 credits
    for endpoint 1. }
  FillChar(Returned, SizeOf(Returned), 0);
  Payload := Receive('01' + '02' + '1000' + '08' + '00' + '0000' + '0200000011223344' + '01040000' + '01020000',
    Returned, 0, Status);
  Check(Status = HtcFrameOk, 'htc: the message with a credit trailer is taken');
  Check(Payload = 8, 'htc: the trailer is cut from the payload');
  Check(Returned[WmiEndpoint] = 2, 'htc: the credit report returns 2 credits to endpoint 1');
  Check(Returned[HtcControlEndpoint] = 0, 'htc: the record header''s pad bytes are no report');
  Inc(Credits, Returned[WmiEndpoint]);
  Check(SendCommand(8), 'htc: vdev_delete goes out once the credits are back');
  Check(Sent = 3, 'htc: three commands sent');

  { A message of only a trailer, on the control endpoint: two records,
    a look-ahead report (12 bytes) and two credit reports. }
  FillChar(Returned, SizeOf(Returned), 0);
  Payload := Receive('00' + '02' + '1C00' + '1C' + '00' + '0000' + '020C0000' + 'AA000000' + '11223344' + '55000000' +
    '01080000' + '01010000' + '08030000', Returned, 0, Status);
  Check((Status = HtcFrameOk) and (Payload = 0), 'htc: a trailer-only message is read, nothing left to deliver');
  Check((Returned[1] = 1) and (Returned[8] = 3), 'htc: both reports, endpoint 8 included (ATH10K_HTC_EP_COUNT 9)');

  { Refused as Linux refuses them. }
  FillChar(Returned, SizeOf(Returned), 0);
  Receive('01' + '02' + '0600' + '02' + '00' + '0000' + '00000000' + '0100', Returned, 0, Status);
  Check(Status <> HtcFrameOk, 'htc: a trailer shorter than a record header is refused');
  Receive('01' + '02' + '0800' + '08' + '00' + '0000' + '01090000' + '01010000', Returned, 0, Status);
  Check(Status <> HtcFrameOk, 'htc: a record longer than the trailer is refused');
  Receive('01' + '02' + '0800' + '08' + '00' + '0000' + '03040000' + '11223344', Returned, 0, Status);
  Check(Status <> HtcFrameOk, 'htc: a look-ahead bundle beyond max_msgs_per_htc_bundle is refused');
  Receive('01' + '02' + '0800' + '08' + '00' + '0000' + '03040000' + '11223344', Returned, 4, Status);
  Check(Status = HtcFrameOk, 'htc: a look-ahead bundle within it is taken');
  Receive('09' + '00' + '0000' + '00' + '00' + '0000', Returned, 0, Status);
  Check(Status <> HtcFrameOk, 'htc: endpoint 9 is refused');
  Receive('01' + '00' + '0800' + '00' + '00' + '0000' + '0000', Returned, 0, Status);
  Check(Status <> HtcFrameOk, 'htc: a payload longer than the message is refused');
  Check(Returned[1] = 0, 'htc: refused trailers return nothing');
end;

procedure TestMessages;
var
  Buffer: array[0..63] of Byte;
  Response: THtcConnectResponse;
  Bytes: TByteArray;
begin
  WriteHtcHeader(@Buffer[0], 1, True, $123, 7);
  CheckBytes(@Buffer[0], HtcHeaderBytes, '01012301' + '00070000', 'htc: header with credit flow');
  WriteHtcHeader(@Buffer[0], 2, False, 4, 255);
  CheckBytes(@Buffer[0], HtcHeaderBytes, '02000400' + '00FF0000', 'htc: header without');
  Check(BuildHtcConnectService(@Buffer[0], $100, 2, False) = 8, 'htc: CONNECT_SERVICE is 8 bytes');
  CheckBytes(@Buffer[0], 8, '0200' + '0001' + '0002' + '0000', 'htc: WMI''s CONNECT_SERVICE: 2 credits');
  BuildHtcConnectService(@Buffer[0], $300, 0, True);
  CheckBytes(@Buffer[0], 8, '0200' + '0003' + '0800' + '0000', 'htc: HTT''s CONNECT_SERVICE: no credit flow');
  Check(BuildHtcSetupCompleteExtended(@Buffer[0]) = 12, 'htc: SETUP_COMPLETE_EX is 12 bytes');
  CheckBytes(@Buffer[0], 12, '0500' + Zeros(10), 'htc: SETUP_COMPLETE_EX');
  Bytes := HexToBytes('0300' + '0001' + '00' + '01' + 'F007');
  Check((ParseHtcConnectResponse(@Bytes[0], Length(Bytes), Response) = HtcFrameOk) and (Response.Service = $100) and
    (Response.Status = 0) and (Response.Endpoint = 1) and (Response.MaximumMessageSize = $7F0),
    'htc: CONNECT_SERVICE_RESP');
  Check(HtcCreditsFor(1792, 1792) = 1, 'htc: a full credit is one');
  Check(HtcCreditsFor(1793, 1792) = 2, 'htc: a byte more is two');
end;

procedure TestAtherosHtc;
begin
  TestReady;
  TestCreditFlow;
  TestMessages;
end;

end.
