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

  Translated in part from Linux's rtw88 driver
  (drivers/net/wireless/realtek/rtw88), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2018-2019 Realtek Corporation
  All rights reserved.

  Redistribution and use in source and binary forms, with or without
  modification, are permitted provided that the following conditions
  are met:

  1. Redistributions of source code must retain the above copyright
     notice, this list of conditions and the following disclaimer.
  2. Redistributions in binary form must reproduce the above copyright
     notice, this list of conditions and the following disclaimer in the
     documentation and/or other materials provided with the distribution.
  3. Neither the name of the copyright holder nor the names of its
     contributors may be used to endorse or promote products derived
     from this software without specific prior written permission.

  THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS
  "AS IS" AND ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT
  LIMITED TO, THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR
  A PARTICULAR PURPOSE ARE DISCLAIMED. IN NO EVENT SHALL THE COPYRIGHT
  HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
  SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
  LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
  DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
  THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
  (INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
  OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.
}

{
  rtw88's H2C commands for power save and coexistence as bytes (fw.c and
  fw.h: SET_PWR_MODE, RSVD_PAGE, QUERY_BT_MP_INFO, IGNORE_WLAN_ACTION),
  the CCX TX report's fields (GET_CCX_REPORT_*), and the reserved page
  layout of a station (rtw_add_rsvd_page_sta with the dummy page in
  front: rtw_build_rsvd_page's page counting). Pure: the host test
  checks them.
}
unit RealtekWirelessAc.CommandLayouts;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Registers;

const
  H2cCommandBytes = 8;
  { The station's reserved packets in rtw_add_rsvd_page_sta's order,
    after rtw_build_rsvd_page's dummy (no beacon on a station). }
  StationReservedPackets = 6;
  StationReservedTypes: array[0..StationReservedPackets - 1] of Byte = (RsvdDummy, RsvdPsPoll, RsvdQosNull,
    RsvdNull, RsvdLpsPgDpk, RsvdLpsPgInfo);
  { struct rtw_lps_pg_dpk_hdr and rtw_lps_pg_info_hdr (packed). }
  LpsPgDpkBytes = 169;
  LpsPgInfoBytes = 16;
  MaximumPgCamBackup = 8;

type
  TH2cCommand = array[0..H2cCommandBytes - 1] of Byte;

  { rtw_build_rsvd_page's result for a station: each packet's page and
    offset in the buffer, and the buffer's size. }
  TReservedPageLayout = record
    Pages: array[0..StationReservedPackets - 1] of Byte;
    Offsets: array[0..StationReservedPackets - 1] of Integer;
    TotalPages: Byte;
    Size: Integer;
  end;

{ le32p_replace_bits on the command's 32-bit word Index. }
procedure SetCommandField(var Command: TH2cCommand; Index: Integer; Mask, Value: LongWord);
{ rtw_fw_set_pwr_mode. }
procedure BuildSetPowerMode(out Command: TH2cCommand; Mode, Rlbm, SmartPs, AwakeInterval, PortId, State: Byte);
{ rtw_send_rsvd_page_h2c: the pages of the probe response, PS-Poll,
  null and QoS null packets. }
procedure BuildReservedPageCommand(out Command: TH2cCommand; ProbeResponse, PsPoll, Null, QosNull: Byte);
{ rtw_fw_query_bt_mp_info (seq 0 as rtw_coex_info_request sends it). }
procedure BuildBluetoothMpInfoQuery(out Command: TH2cCommand; OpCode, Parameter1, Parameter2, Parameter3: Byte);
{ rtw_fw_bt_ignore_wlan_action. }
procedure BuildIgnoreWlanAction(out Command: TH2cCommand; Enable: Boolean);
{ rtw_tx_report_handle's sequence number and status: V0 for
  C2H_CCX_TX_RPT, V1 for C2H_HALMAC's C2H_CCX_RPT. False when the
  payload is too short. Acked is status 0. }
function ParseTransmitReport(Payload: PByte; Length: Integer; Version1: Boolean; out Sequence: Byte;
  out Acked: Boolean): Boolean;
{ rtw_tx_report_enable: the sequence number for the SW_DEFINE field
  from the counter after its increment. }
function TransmitReportSequence(Counter: LongWord): Byte;
{ rtw_build_rsvd_page for the packets' lengths as copied (with the TX
  descriptor rtw_fill_rsvd_page_desc puts in front of all but the first;
  the dummy is 1 byte). False if over DriverPages. }
function LayoutReservedPages(constref Lengths: array of Integer; DriverPages: Integer;
  out Layout: TReservedPageLayout): Boolean;

implementation

uses
  IntelWireless.Bytes;

procedure SetCommandField(var Command: TH2cCommand; Index: Integer; Mask, Value: LongWord);
var
  Word_, Shift: LongWord;
begin
  Word_ := Command[Index * 4] or (LongWord(Command[Index * 4 + 1]) shl 8) or (LongWord(Command[Index * 4 + 2]) shl 16)
    or (LongWord(Command[Index * 4 + 3]) shl 24);
  Shift := 0;
  while (Shift < 31) and (((Mask shr Shift) and 1) = 0) do
    Inc(Shift);
  Word_ := (Word_ and not Mask) or ((Value shl Shift) and Mask);
  Command[Index * 4] := Byte(Word_);
  Command[Index * 4 + 1] := Byte(Word_ shr 8);
  Command[Index * 4 + 2] := Byte(Word_ shr 16);
  Command[Index * 4 + 3] := Byte(Word_ shr 24);
end;

procedure NewCommand(out Command: TH2cCommand; Id: Byte);
begin
  FillChar(Command, SizeOf(Command), 0);
  Command[0] := Id;
end;

procedure BuildSetPowerMode(out Command: TH2cCommand; Mode, Rlbm, SmartPs, AwakeInterval, PortId, State: Byte);
begin
  NewCommand(Command, H2cCmdSetPwrMode);
  SetCommandField(Command, 0, $00007F00, Mode);
  SetCommandField(Command, 0, $000F0000, Rlbm);
  SetCommandField(Command, 0, $00F00000, SmartPs);
  SetCommandField(Command, 0, $FF000000, AwakeInterval);
  SetCommandField(Command, 1, $000000E0, PortId);
  SetCommandField(Command, 1, $0000FF00, State);
end;

procedure BuildReservedPageCommand(out Command: TH2cCommand; ProbeResponse, PsPoll, Null, QosNull: Byte);
begin
  NewCommand(Command, H2cCmdRsvdPage);
  Command[1] := ProbeResponse;
  Command[2] := PsPoll;
  Command[3] := Null;
  Command[4] := QosNull;
end;

procedure BuildBluetoothMpInfoQuery(out Command: TH2cCommand; OpCode, Parameter1, Parameter2, Parameter3: Byte);
begin
  NewCommand(Command, H2cCmdQueryBtMpInfo);
  SetCommandField(Command, 0, $0000F000, 0);
  SetCommandField(Command, 0, $00FF0000, OpCode);
  SetCommandField(Command, 0, $FF000000, Parameter1);
  SetCommandField(Command, 1, $000000FF, Parameter2);
  SetCommandField(Command, 1, $0000FF00, Parameter3);
end;

procedure BuildIgnoreWlanAction(out Command: TH2cCommand; Enable: Boolean);
begin
  NewCommand(Command, H2cCmdIgnoreWlanAction);
  SetCommandField(Command, 0, $00000100, Ord(Enable));
end;

function ParseTransmitReport(Payload: PByte; Length: Integer; Version1: Boolean; out Sequence: Byte;
  out Acked: Boolean): Boolean;
begin
  Sequence := 0;
  Acked := False;
  if Version1 then
  begin
    if Length < 10 then
      Exit(False);
    Sequence := Payload[8] and $FC;
    Acked := (Payload[9] and $C0) = 0;
  end
  else
  begin
    if Length < 7 then
      Exit(False);
    Sequence := Payload[6] and $FC;
    Acked := (Payload[0] and $C0) = 0;
  end;
  Result := True;
end;

function TransmitReportSequence(Counter: LongWord): Byte;
begin
  Result := Byte((Counter shl 2) and $FC);
end;

function PagesOf(Length: Integer): Integer;
begin
  Result := (Length + TxPageSize - 1) div TxPageSize;
end;

function LayoutReservedPages(constref Lengths: array of Integer; DriverPages: Integer;
  out Layout: TReservedPageLayout): Boolean;
var
  Index, Total, Margin: Integer;
begin
  FillChar(Layout, SizeOf(Layout), 0);
  Margin := TxPageSize - ChipTransmitPacketDescriptorBytes;
  Total := 0;
  for Index := 0 to High(Lengths) do
  begin
    if Index > High(Layout.Pages) then
      Exit(False);
    Layout.Pages[Index] := Total;
    if Total = 0 then
    begin
      Layout.Offsets[Index] := 0;
      Inc(Total, PagesOf(Lengths[Index] + ChipTransmitPacketDescriptorBytes));
    end
    else
    begin
      Layout.Offsets[Index] := Margin + TxPageSize * (Total - 1);
      Inc(Total, PagesOf(Lengths[Index]));
    end;
  end;
  Layout.TotalPages := Total;
  if (Total = 0) or (Total > DriverPages) then
    Exit(False);
  Layout.Size := (Total - 1) * TxPageSize + Margin;
  Result := True;
end;

end.
