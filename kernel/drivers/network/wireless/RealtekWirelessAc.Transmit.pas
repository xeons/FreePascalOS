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
  Frames out (rtw88's tx.c): the packet information of management frames
  (rtw_tx_mgmt_pkt_info_update: the lowest basic rate of the band, no
  fallback, the hardware's sequence number) on the management queue, and
  of data frames (rtw_tx_data_pkt_info_update: the station's highest
  rate, rate ID, bandwidth, STBC and LDPC, the header's sequence number,
  the TID as the queue select) on the access category's queue. The CCMP
  header is the driver's to build (rtw88 asks mac80211 for
  IEEE80211_KEY_FLAG_GENERATE_IV); the hardware encrypts the body with the
  CAM's key and appends the MIC (sec_type 3).
}
unit RealtekWirelessAc.Transmit;

{$mode objfpc}
{$pointermath on}

interface

uses
  RealtekWirelessAc.Device;

{ Dispatch level or below. False when the ring is full. }
function TransmitManagementFrame(Device: PAcDevice; Frame: PByte; Length: Integer): Boolean;
{ Encrypt: with the pairwise key, if one is installed. }
function TransmitDataFrame(Device: PAcDevice; Frame: PByte; Length: Integer; Encrypt: Boolean): Boolean;

implementation

uses
  IntelWireless.Bytes,
  Kernel.PriorityLevel,
  Kernel.SpinLock,
  RealtekWirelessAc.Registers,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.Pci;

const
  SecurityHeaderBytes = 8;
  MicBytes = 8;
  { rtw_tx_pkt_info_update_sec: CCMP. }
  SecurityTypeCcmp = 3;
  { ieee802_1d_to_ac, then rtw_tx_ac_to_hwq. }
  QueueOfTid: array[0..7] of Byte = (RtwTxQueueBe, RtwTxQueueBk, RtwTxQueueBk, RtwTxQueueBe, RtwTxQueueVi,
    RtwTxQueueVi, RtwTxQueueVo, RtwTxQueueVo);

function HeaderLength(Frame: PByte): Integer;
begin
  Result := 24;
  if (Frame[0] and $0C) = $08 then
  begin
    if (Frame[1] and $03) = $03 then
      Inc(Result, 6);
    if (Frame[0] and $80) <> 0 then
    begin
      Inc(Result, 2);
      if (Frame[1] and $80) <> 0 then
        Inc(Result, 4);
    end;
  end;
end;

function LowestBitIndex(Value: LongWord): Byte;
begin
  Result := 0;
  while (Value and 1) = 0 do
  begin
    Value := Value shr 1;
    Inc(Result);
  end;
end;

{ rtw_tx_pkt_info_update_rate. }
procedure ManagementRate(Device: PAcDevice; var Info: TTransmitInfo);
var
  Lowest: Byte;
begin
  if Device^.Band = 0 then
  begin
    Info.RateId := RtwRateidB20m;
    Lowest := DescRate1m;
  end
  else
  begin
    Info.RateId := RtwRateidG;
    Lowest := DescRate6m;
  end;
  if Device^.BasicRates <> 0 then
    Info.Rate := LowestBitIndex(Device^.BasicRates) + Lowest
  else
    Info.Rate := Lowest;
  Info.UseRate := True;
  Info.DisableRateFallback := True;
end;

{ The CCMP header of the next packet number into Buffer, the frame after
  it. TransmitLock held. }
function AddCcmpHeader(Device: PAcDevice; Frame: PByte; Length, Header: Integer): Integer;
var
  Buffer: PByte;
  Pn: QWord;
begin
  Buffer := Device^.TransmitBuffer;
  Move(Frame^, Buffer^, Header);
  Buffer[1] := Buffer[1] or $40;
  Inc(Device^.TransmitPacketNumber);
  Pn := Device^.TransmitPacketNumber;
  Buffer[Header] := Pn and $FF;
  Buffer[Header + 1] := (Pn shr 8) and $FF;
  Buffer[Header + 2] := 0;
  Buffer[Header + 3] := $20 or ((Device^.PairwiseKeyIndex and 3) shl 6);
  Buffer[Header + 4] := (Pn shr 16) and $FF;
  Buffer[Header + 5] := (Pn shr 24) and $FF;
  Buffer[Header + 6] := (Pn shr 32) and $FF;
  Buffer[Header + 7] := (Pn shr 40) and $FF;
  Move(Frame[Header], Buffer[Header + SecurityHeaderBytes], Length - Header);
  Result := Length + SecurityHeaderBytes;
end;

function SendProtected(Device: PAcDevice; Queue: Integer; var Info: TTransmitInfo; Frame: PByte;
  Length: Integer): Boolean;
var
  Previous: TPriorityLevel;
  Header, Total: Integer;
begin
  Header := HeaderLength(Frame);
  if (Device^.TransmitBuffer = nil) or (Length + SecurityHeaderBytes + MicBytes + TransmitDescriptorBytes >
    TransmitSlotBytes) then
    Exit(False);
  Previous := AcquireSpinLock(Device^.TransmitLock);
  Total := AddCcmpHeader(Device, Frame, Length, Header);
  Info.SecurityType := SecurityTypeCcmp;
  Result := SendFrame(Device, Queue, Info, Device^.TransmitBuffer, Total);
  if not Result then
    Dec(Device^.TransmitPacketNumber);
  ReleaseSpinLock(Device^.TransmitLock, Previous);
end;

function TransmitManagementFrame(Device: PAcDevice; Frame: PByte; Length: Integer): Boolean;
var
  Info: TTransmitInfo;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.MacId := Device^.MacId;
  ManagementRate(Device, Info);
  Info.DisableQueueSelectSequence := True;
  Info.HardwareSequence := True;
  Info.HardwareSequenceSelect := 0;
  Info.Broadcast := (Frame[4] and 1) <> 0;
  { A robust frame the 802.11 layer marked Protected (management frame
    protection in force): rtw88 has mac80211 encrypt these in software
    (IEEE80211_KEY_FLAG_SW_MGMT_TX); here the hardware does, with the
    CCMP header built as for data. }
  if ((Frame[1] and $40) <> 0) and Device^.PairwiseKeyInstalled and not Info.Broadcast then
    Result := SendProtected(Device, RtwTxQueueMgmt, Info, Frame, Length)
  else
    Result := SendFrame(Device, RtwTxQueueMgmt, Info, Frame, Length);
end;

function TransmitDataFrame(Device: PAcDevice; Frame: PByte; Length: Integer; Encrypt: Boolean): Boolean;
var
  Info: TTransmitInfo;
  Tid: Byte;
begin
  FillChar(Info, SizeOf(Info), 0);
  Info.MacId := Device^.MacId;
  Info.Sequence := (Frame[22] or (Word(Frame[23]) shl 8)) shr 4;
  Info.Rate := DescRate6m;
  Info.RateId := 6;
  Info.Bandwidth := RtwChannelWidth20;
  if Device^.StationAdded then
  begin
    Info.Rate := Device^.StationDataRate;
    Info.RateId := Device^.StationRateId;
    Info.Bandwidth := Device^.StationBandwidth;
    { le32_encode_bits keeps what fits: VHT_STBC_EN (2) lands in the
      STBC field as 2, VHT_LDPC_EN (2) not in the one-bit LDPC field. }
    Info.Stbc := Device^.StationStbc and 3;
    Info.Ldpc := (Device^.StationLdpc and 1) <> 0;
  end;
  Info.Broadcast := (Frame[4] and 1) <> 0;
  Tid := 0;
  { The QoS control after the addresses (an HT control follows it). }
  if (Frame[0] and $80) <> 0 then
  begin
    if (Frame[1] and $03) = $03 then
      Tid := Frame[30] and 7
    else
      Tid := Frame[24] and 7;
  end;
  Info.QueueSelect := Tid;
  Inc(Device^.TransmitCount);
  if Encrypt and Device^.PairwiseKeyInstalled then
    Result := SendProtected(Device, QueueOfTid[Tid], Info, Frame, Length)
  else
    Result := SendFrame(Device, QueueOfTid[Tid], Info, Frame, Length);
end;

end.
