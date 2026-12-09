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

  Translated in part from Linux's rtw89 driver
  (drivers/net/wireless/realtek/rtw89), dual licensed GPL-2.0 OR
  BSD-3-Clause, used here under its BSD licence:

  Copyright (c) 2019-2025 Realtek Corporation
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
  The PPDU status reports of the AX chips (core.c's
  rtw89_core_rx_process_mac_ppdu, rtw89_core_rx_process_phy_ppdu and
  rtw89_core_rx_parse_phy_sts): past the MAC info, its users, the RX
  counters and the PLCP, the PHY status header (the average RSSI, the
  IE map) and its IEs - IE00 (CCK) and IE01 (OFDM) give the RPL the
  885xB reports the signal with (__rtw8852bx_convert_rpl_to_rssi) and
  IE01 the channel the frame came on (which a firmware scan does not
  otherwise tell). Pure: host tested.
}
unit RealtekWireless.PhyStatus;

{$mode objfpc}
{$pointermath on}

interface

const
  { enum rtw89_phy_status_bitmap: the first page of received packets. }
  PhyStatusCckPacket = 11;

type
  TPpduStatus = record
    Valid: Boolean;
    { The IE page (rtw89_phy_status_bitmap) the report is for. }
    Page: Byte;
    HasData: Boolean;
    HasBeacon: Boolean;
    { The RSSI as rtw89 keeps it (dBm = value / 2 - 110). }
    RawRssi: Byte;
    RawPathRssi: array[0..1] of Byte;
    HasChannelIndex: Boolean;
    ChannelIndex: Byte;
  end;

{ A PPDU status packet (after its RX descriptor); MacInfoValid from the
  descriptor. }
function ParsePpduStatus(Data: PByte; Length: Integer; MacInfoValid: Boolean; out Status: TPpduStatus): Boolean;
{ RTW89_RSSI_RAW_TO_DBM. }
function RawRssiToDbm(Raw: Byte): LongInt;
{ rtw89_decode_chan_idx: the primary channel and band of IE01's index. }
procedure DecodeChannelIndex(Index: Byte; out Channel, Band: Byte);

implementation

uses
  IntelWireless.Bytes,
  RealtekWireless.Descriptors,
  RealtekWireless.ChannelPlan;

const
  MacInfoBytes = 8;
  MacInfoUserBytes = 4;
  RxCounterBytes = 96;
  PhyStatusHeaderBytes = 8;
  VariableLength = $FF;
  IeLengths: array[0..31] of Byte = (16, 32, 24, 24, 8, 8, 8, 8, VariableLength, 8, VariableLength, 176,
    VariableLength, VariableLength, VariableLength, VariableLength, VariableLength, VariableLength, 16, 24,
    VariableLength, VariableLength, VariableLength, 0, 24, 24, 24, 24, 32, 32, 32, 32);

function RawRssiToDbm(Raw: Byte): LongInt;
begin
  Result := LongInt(Raw shr 1) - 110;
end;

procedure DecodeChannelIndex(Index: Byte; out Channel, Band: Byte);
const
  Bases: array[0..15] of Byte = (1, $FF, 36, 100, 132, 149, $FF, 1, 33, 65, 97, 129, 161, 193, 225, $FF);
var
  Base, Offset: Byte;
begin
  Base := Index shr 4;
  Offset := Index and $F;
  if Base = 0 then
  begin
    Band := RealtekBand2Ghz;
    Channel := Offset;
    Exit;
  end;
  if Base <= 5 then
    Band := RealtekBand5Ghz
  else
    Band := RealtekBand6Ghz;
  Channel := Byte(Bases[Base] + (Offset shl 1));
end;

function ParsePpduStatus(Data: PByte; Length: Integer; MacInfoValid: Boolean; out Status: TPpduStatus): Boolean;
var
  Word0, Word1, User: LongWord;
  Users, Index, Position, Size, IeLength, Rpl: Integer;
  PhyStatus: PByte;
  Ie: Byte;
  HasRpl: Boolean;
begin
  Result := False;
  FillChar(Status, SizeOf(Status), 0);
  Position := 0;
  if MacInfoValid then
  begin
    if Length < MacInfoBytes then
      Exit;
    { rtw89_rxinfo: w0 3:0 users, 29 RX counters valid; w1 23:16 the
      PLCP length (8-byte units); then a word per user. }
    Word0 := GetLong(Data, 0);
    Word1 := GetLong(Data, 4);
    Users := Word0 and $F;
    if Users > 4 then
      Exit;
    for Index := 0 to Users - 1 do
    begin
      if MacInfoBytes + (Index + 1) * MacInfoUserBytes > Length then
        Exit;
      User := GetLong(Data, MacInfoBytes + Index * MacInfoUserBytes);
      { RTW89_RXINFO_USER_MAC_ID_VALID 0, DATA 1, BCN 4. }
      if (User and 1) = 0 then
        Continue;
      Status.HasData := (User and 2) <> 0;
      Status.HasBeacon := (User and $10) <> 0;
      Break;
    end;
    Position := MacInfoBytes + Users * MacInfoUserBytes;
    if (Users and 1) <> 0 then
      Inc(Position, MacInfoUserBytes);
    if (Word0 and $20000000) <> 0 then
      Inc(Position, RxCounterBytes);
    Inc(Position, ((Word1 shr 16) and $FF) * 8);
  end;
  if Position + PhyStatusHeaderBytes > Length then
    Exit;
  PhyStatus := Data + Position;
  Size := Length - Position;
  { rtw89_phy_sts_hdr: w0 4:0 the IE page, 5 a second header, 7 valid,
    15:8 the length (8-byte units), 31:24 the average RSSI; w1 the
    paths' RSSI. }
  Word0 := GetLong(PhyStatus, 0);
  Word1 := GetLong(PhyStatus, 4);
  if (Word0 and $80) = 0 then
    Exit;
  if Integer(((Word0 shr 8) and $FF) * 8) <> Size then
    Exit;
  Status.Page := Word0 and $1F;
  Status.RawRssi := Word0 shr 24;
  Status.RawPathRssi[0] := Word1 and $FF;
  Status.RawPathRssi[1] := (Word1 shr 8) and $FF;
  Status.Valid := True;
  Result := True;
  if Status.Page < PhyStatusCckPacket then
    Exit;
  Position := PhyStatusHeaderBytes;
  if (Word0 and $20) <> 0 then
    Inc(Position, PhyStatusHeaderBytes);
  HasRpl := False;
  Rpl := 0;
  while Position + 4 <= Size do
  begin
    Word0 := GetLong(PhyStatus, Position);
    Ie := Word0 and $1F;
    if IeLengths[Ie] <> VariableLength then
      IeLength := IeLengths[Ie]
    else
      IeLength := ((Word0 shr 5) and $7F) * 8;
    if (IeLength = 0) or (Position + IeLength > Size) then
      Break;
    case Ie of
      0:
        begin
          { IE00 w0 15:7 the RPL. }
          Rpl := ((Word0 shr 7) and $1FF) shr 1;
          HasRpl := True;
        end;
      1:
        begin
          { IE01 w0 15:8 the average RSSI (frequency domain), 23:16 the
            channel index. }
          Rpl := (Word0 shr 8) and $FF;
          HasRpl := True;
          Status.ChannelIndex := (Word0 shr 16) and $FF;
          Status.HasChannelIndex := True;
        end;
    end;
    Inc(Position, IeLength);
  end;
  if HasRpl then
  begin
    { __rtw8852bx_convert_rpl_to_rssi. }
    for Index := 0 to 1 do
      Status.RawPathRssi[Index] := Byte(Status.RawPathRssi[Index] + Byte(Rpl - Status.RawRssi));
    Status.RawRssi := Rpl;
  end;
end;

end.
