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

  Translated from Linux 7.3.7's drivers/net/wireless/ath/ath11k/dp.c
  (ath11k_dp_htt_connect), dp_tx.c (ath11k_dp_tx_htt_h2t_ver_req_msg) and
  dp_rx.c (ath11k_dp_htt_htc_t2h_msg_handler's version message), licensed
  BSD-3-Clause-Clear:

  Copyright (c) 2018-2019 The Linux Foundation. All rights reserved.
  Copyright (c) Qualcomm Technologies, Inc. and/or its subsidiaries.
}

{
  ath11k's HTT service as far as the core's start needs it: the HTT data
  message service on HTC, the version request and the target's version
  message. Other target-to-host messages go to the platform's handler (the
  data path's). Layouts and numbers are QualcommWireless.HalDefinitions'.
  Pure.
}
unit QualcommWireless.Htt;

{$mode objfpc}
{$pointermath on}

interface

uses
  QualcommWireless.HalDefinitions,
  QualcommWireless.Htc;

const
  Ath11kHttErrorTimedOut = -110;
  Ath11kHttErrorNotSupported = -95;

type
  { A target-to-host message other than the version's: its type
    (HTT_T2H_MSG_TYPE) and the whole message. }
  TAth11kHttMessage = procedure(Context: Pointer; MessageType: LongWord; Data: PByte; Length: LongWord);

  TAth11kHtt = record
    Htc: PAth11kHtc;
    Context: Pointer;
    Message: TAth11kHttMessage;
    EndpointId: Integer;
    VersionReceived: Boolean;
    TargetMajor: LongWord;
    TargetMinor: LongWord;
  end;
  PAth11kHtt = ^TAth11kHtt;

{ ath11k_dp_htt_connect. }
function Ath11kHttConnect(var Htt: TAth11kHtt; Htc: PAth11kHtc; Context: Pointer; Message: TAth11kHttMessage): Integer;
{ ath11k_dp_htt_htc_t2h_msg_handler. }
procedure Ath11kHttReceive(var Htt: TAth11kHtt; Data: PByte; Length: LongWord);
{ ath11k_dp_tx_htt_h2t_ver_req_msg: the request, the wait, the major
  version check. }
function Ath11kHttVersionRequest(var Htt: TAth11kHtt): Integer;

implementation

uses
  Runtime.Memory;

function Shift(Mask: LongWord): Integer;
begin
  Result := 0;
  while (Mask and 1) = 0 do
  begin
    Mask := Mask shr 1;
    Inc(Result);
  end;
end;

procedure EndpointReceive(Context: Pointer; Data: PByte; Length: LongWord);
begin
  Ath11kHttReceive(PAth11kHtt(Context)^, Data, Length);
end;

function Ath11kHttConnect(var Htt: TAth11kHtt; Htc: PAth11kHtc; Context: Pointer; Message: TAth11kHttMessage): Integer;
var
  Request: TAth11kHtcConnectRequest;
  Response: TAth11kHtcConnectResponse;
begin
  ZeroMemory(@Htt, SizeOf(Htt));
  Htt.Htc := Htc;
  Htt.Context := Context;
  Htt.Message := Message;
  ZeroMemory(@Request, SizeOf(Request));
  Request.ServiceId := Ath11kHtcSvcIdHttDataMsg;
  Request.Handlers.Context := @Htt;
  Request.Handlers.Receive := @EndpointReceive;
  Result := Ath11kHtcConnectService(Htc^, Request, Response);
  if Result = 0 then
    Htt.EndpointId := Response.EndpointId;
end;

procedure Ath11kHttReceive(var Htt: TAth11kHtt; Data: PByte; Length: LongWord);
var
  MessageType, Version: LongWord;
begin
  if Length < SizeOf(LongWord) then
    Exit;
  MessageType := (PLongWord(Data)^ and HttT2hMsgType) shr Shift(HttT2hMsgType);
  if MessageType = HttT2hMsgTypeVersionConf then
  begin
    { struct htt_t2h_version_conf_msg: the version in its first word. }
    Version := PLongWord(Data)^;
    Htt.TargetMajor := (Version and HttT2hVersionConfMajor) shr Shift(HttT2hVersionConfMajor);
    Htt.TargetMinor := (Version and HttT2hVersionConfMinor) shr Shift(HttT2hVersionConfMinor);
    Htt.VersionReceived := True;
  end
  else if Assigned(Htt.Message) then
    Htt.Message(Htt.Context, MessageType, Data, Length);
end;

function Ath11kHttVersionRequest(var Htt: TAth11kHtt): Integer;
var
  Command: THttVerReqCmd;
  Started: QWord;
  Platform: ^TAth11kHtcPlatform;
begin
  Htt.VersionReceived := False;
  ZeroMemory(@Command, SizeOf(Command));
  Command.VerRegInfo := (HttH2tMsgTypeVersionReq shl Shift(HttVerReqInfoMsgId)) and HttVerReqInfoMsgId;
  Result := Ath11kHtcSend(Htt.Htc^, Htt.EndpointId, @Command, SizeOf(Command));
  if Result <> 0 then
    Exit;
  Platform := @Htt.Htc^.Platform;
  Started := Platform^.Milliseconds(Platform^.Context);
  while not Htt.VersionReceived do
  begin
    if Platform^.Milliseconds(Platform^.Context) - Started >= HttTargetVersionTimeoutHz then
      Exit(Ath11kHttErrorTimedOut);
    Platform^.Pump(Platform^.Context, 1);
  end;
  if Htt.TargetMajor <> HttTargetVersionMajor then
    Exit(Ath11kHttErrorNotSupported);
  Result := 0;
end;

end.
