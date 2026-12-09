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
  The descriptors a Realtek 802.11ax chip and the host exchange over
  PCIe (rtw89's core.c, pci.h, txrx.h, fw.c):

    - the TX buffer descriptor (rtw89_pci_tx_bd_32) and the RX one
      (rtw89_pci_rx_bd_32), and the RX buffer's leading info word
      (rtw89_pci_rxbd_info: first/last segment, written size, tag);
    - the TX WiFi descriptor (rtw89_txwd_body and rtw89_txwd_info,
      rtw89_core_fill_txdesc; the RTL8852C's v1 layout), the WP info and
      the address info (rtw89_pci_fill_txaddr_info);
    - the H2C command header (rtw89_h2c_pkt_set_hdr, _fwdl) and the C2H
      one;
    - the RX descriptor (rtw89_core_query_rxdesc: short 16 bytes, long
      32) and the release report (rtw89_pci_parse_rpp).

  Pure: the host test checks them against rtw89's structure layouts.
}
unit RealtekWireless.Descriptors;

{$mode objfpc}
{$pointermath on}

interface

const
  TransmitBdBytes = 8;
  ReceiveBdBytes = 8;
  ReceiveInfoBytes = 4;
  TransmitBodyBytes = 24;
  TransmitBodyV1Bytes = 32;
  TransmitInfoBytes = 24;
  TransmitWpInfoBytes = 8;
  TransmitAddressInfoBytes = 8;
  H2cHeaderBytes = 8;
  C2hHeaderBytes = 8;
  ShortReceiveDescriptorBytes = 16;
  LongReceiveDescriptorBytes = 32;

  { RX packet types (rtw89_core_rx_type). }
  ReceiveTypeWifi = 0;
  ReceiveTypePpduStatus = 1;
  ReceiveTypeTransmitReleaseHost = 7;
  ReceiveTypeC2h = 10;

  { H2C delivery type and categories. }
  CommandTypeH2c = 0;
  CategoryTest = 0;
  CategoryMac = 1;
  CategoryOutsource = 2;

  { TX queue selections (rtw89_tx_qsel). }
  QselBestEffort0 = 0;
  QselBackground0 = 1;
  QselVideo0 = 4;
  QselVoice0 = 6;
  QselBeacon = $10;
  QselHigh = $11;
  QselManagement = $12;

type
  TTransmitDescription = record
    PacketSize: Word;
    Qsel: Byte;
    ChannelDma: Byte;
    MacId: Byte;
    WdPage: Boolean;
    WdInfo: Boolean;
    FirmwareDownload: Boolean;
    HeaderLlcLength: Byte;
    WpOffset: Byte;
    HardwareSequenceMode: Byte;
    HardwareSequenceSelect: Byte;
    Sequence: Word;
    TidIndicate: Boolean;
    AggregationEnable: Boolean;
    { The info part (WdInfo). }
    UseRate: Boolean;
    DataBandwidth: Byte;
    GiLtf: Byte;
    DataRate: Word;
    DisableDataFallback: Boolean;
    Port: Byte;
    MaximumAggregation: Byte;
    { The lowest rate retries fall back to (RTW89_HW_RATE_*). }
    DataRetryLowestRate: Word;
    SecurityEnable: Boolean;
    SecurityType: Byte;
    SecurityCamIndex: Byte;
    SecurityKeyId: Byte;
    Report: Boolean;
    Broadcast: Boolean;
    SoftwareDefine: Byte;
    AddressInfoCount: Byte;
  end;

  TReceiveInfoWord = record
    FirstSegment: Boolean;
    LastSegment: Boolean;
    WrittenBytes: Word;
    Tag: Word;
  end;

  TReceiveDescription = record
    PacketSize: Word;
    DriverInfoSize: Byte;
    LongDescriptor: Boolean;
    PacketType: Byte;
    MacInfoValid: Boolean;
    Bandwidth: Byte;
    DataRate: Word;
    GiLtf: Byte;
    PpduType: Byte;
    PpduCount: Byte;
    Crc32Error: Boolean;
    IcvError: Boolean;
    HardwareDecrypted: Boolean;
    SoftwareDecrypt: Boolean;
    Address1Match: Boolean;
    Ampdu: Boolean;
    FrameType: Byte;
    AddressCamValid: Boolean;
    AddressCamId: Byte;
    SecurityCamId: Byte;
    MacId: Byte;
    SecurityType: Byte;
    { Where the packet starts in the buffer. }
    Offset: Word;
    DescriptorBytes: Word;
  end;

  TReleaseReport = record
    Sequence: Word;
    Qsel: Byte;
    Status: Byte;
    MacId: Byte;
  end;

procedure PutLong(Buffer: PByte; Offset: Integer; Value: LongWord);
function GetLong(Buffer: PByte; Offset: Integer): LongWord;
procedure PutWord(Buffer: PByte; Offset: Integer; Value: Word);
function GetWord(Buffer: PByte; Offset: Integer): Word;

{ A TX BD: Length bytes at DeviceAddress, the last segment. }
procedure FillTransmitBd(Bd: PByte; Length: Word; DeviceAddress: QWord);
procedure FillReceiveBd(Bd: PByte; BufferBytes: Word; DeviceAddress: QWord);
procedure ReadReceiveInfo(Buffer: PByte; out Info: TReceiveInfoWord);
{ The WD body (and info when WdInfo) at Descriptor; V1: the RTL8852C's
  layout (a 32-byte body). Returns the bytes written. }
function FillTransmitDescriptor(Descriptor: PByte; const Description: TTransmitDescription; V1: Boolean): Integer;
procedure FillWpInfo(WpInfo: PByte; Sequence: Word);
procedure FillAddressInfo(AddressInfo: PByte; Length: Word; DeviceAddress: QWord);
{ The H2C header's two words; Length is the payload's (without the
  header). RecordAck is forced on every fourth sequence by the caller. }
procedure FillH2cHeader(Header: PByte; Category, ClassId, FunctionId, Sequence: Byte; Length: Word;
  RecordAck, DoneAck, Download: Boolean);
procedure ReadC2hHeader(Header: PByte; out Category, ClassId, FunctionId: Byte; out Length: Word);
{ The RX descriptor at Data + Start (after the RX info word). }
procedure ReadReceiveDescriptor(Data: PByte; Start: Integer; RtlV1Bandwidth: Boolean;
  out Description: TReceiveDescription);
procedure ReadReleaseReport(Data: PByte; out Report: TReleaseReport);

implementation

uses
  IntelWireless.Bytes;

procedure PutLong(Buffer: PByte; Offset: Integer; Value: LongWord);
begin
  Buffer[Offset] := Value and $FF;
  Buffer[Offset + 1] := (Value shr 8) and $FF;
  Buffer[Offset + 2] := (Value shr 16) and $FF;
  Buffer[Offset + 3] := Value shr 24;
end;

function GetLong(Buffer: PByte; Offset: Integer): LongWord;
begin
  Result := Buffer[Offset] or (LongWord(Buffer[Offset + 1]) shl 8) or (LongWord(Buffer[Offset + 2]) shl 16) or
    (LongWord(Buffer[Offset + 3]) shl 24);
end;

procedure PutWord(Buffer: PByte; Offset: Integer; Value: Word);
begin
  Buffer[Offset] := Value and $FF;
  Buffer[Offset + 1] := Value shr 8;
end;

function GetWord(Buffer: PByte; Offset: Integer): Word;
begin
  Result := Buffer[Offset] or (Word(Buffer[Offset + 1]) shl 8);
end;

function Flag(Value: Boolean; Bit: LongWord): LongWord;
begin
  if Value then
    Result := Bit
  else
    Result := 0;
end;

procedure FillTransmitBd(Bd: PByte; Length: Word; DeviceAddress: QWord);
begin
  PutWord(Bd, 0, Length);
  { RTW89_PCI_TXBD_OPT_LS, the address's bits 39-32 in 13-6. }
  PutWord(Bd, 2, $4000 or ((Word(DeviceAddress shr 32) and $FF) shl 6));
  PutLong(Bd, 4, LongWord(DeviceAddress));
end;

procedure FillReceiveBd(Bd: PByte; BufferBytes: Word; DeviceAddress: QWord);
begin
  PutWord(Bd, 0, BufferBytes);
  PutWord(Bd, 2, (Word(DeviceAddress shr 32) and $FF) shl 6);
  PutLong(Bd, 4, LongWord(DeviceAddress));
end;

procedure ReadReceiveInfo(Buffer: PByte; out Info: TReceiveInfoWord);
var
  Value: LongWord;
begin
  Value := GetLong(Buffer, 0);
  Info.FirstSegment := (Value and $8000) <> 0;
  Info.LastSegment := (Value and $4000) <> 0;
  Info.WrittenBytes := Value and $3FFF;
  Info.Tag := (Value shr 16) and $1FFF;
end;

function FillTransmitDescriptor(Descriptor: PByte; const Description: TTransmitDescription; V1: Boolean): Integer;
var
  Word0, Word2, Word4: LongWord;
  BodyBytes: Integer;
  Info: PByte;
begin
  if V1 then
    BodyBytes := TransmitBodyV1Bytes
  else
    BodyBytes := TransmitBodyBytes;
  FillChar(Descriptor^, BodyBytes, 0);
  with Description do
  begin
    if V1 then
      Word0 := (LongWord(WpOffset) and $1F) shl 24
    else
      Word0 := (LongWord(WpOffset) shl 24) or ((LongWord(HardwareSequenceSelect) and 3) shl 2) or
        (LongWord(HardwareSequenceMode) and 3);
    Word0 := Word0 or Flag(WdInfo, $400000) or Flag(FirmwareDownload, $100000) or
      ((LongWord(ChannelDma) and $F) shl 16) or ((LongWord(HeaderLlcLength) and $1F) shl 11) or Flag(WdPage, $80);
    PutLong(Descriptor, 0, Word0);
    if V1 then
      PutLong(Descriptor, 4, ((LongWord(AddressInfoCount) and $3F) shl 26) or ((LongWord(SecurityKeyId) and 3) shl 4) or
        (LongWord(SecurityType) and $F));
    PutLong(Descriptor, 8, ((LongWord(MacId) and $7F) shl 24) or Flag(TidIndicate, $800000) or
      ((LongWord(Qsel) and $3F) shl 17) or (LongWord(PacketSize) and $3FFF));
    PutLong(Descriptor, 12, (LongWord(Sequence) and $FFF) or Flag(AggregationEnable, $1000));
    if V1 then
      PutLong(Descriptor, 28, Flag(UseRate, $80000000) or ((LongWord(DataBandwidth) and 3) shl 28) or
        ((LongWord(GiLtf) and 7) shl 25) or ((LongWord(DataRate) and $1FF) shl 16));
    Result := BodyBytes;
    if not WdInfo then
      Exit;
    Info := Descriptor + BodyBytes;
    FillChar(Info^, TransmitInfoBytes, 0);
    Word0 := Flag(DisableDataFallback, $400) or ((LongWord(Port) and 7) shl 4);
    if not V1 then
      Word0 := Word0 or Flag(UseRate, $40000000) or ((LongWord(DataBandwidth) and 3) shl 28) or
        ((LongWord(GiLtf) and 7) shl 25) or ((LongWord(DataRate) and $1FF) shl 16);
    PutLong(Info, 0, Word0);
    PutLong(Info, 4, MaximumAggregation or ((LongWord(DataRetryLowestRate) and $1FF) shl 16));
    Word2 := Flag(SecurityEnable, $100) or SecurityCamIndex;
    if not V1 then
      Word2 := Word2 or ((LongWord(SecurityType) and $F) shl 9);
    PutLong(Info, 8, Word2);
    PutLong(Info, 12, Flag(Report, $400));
    Word4 := $80000000 or Flag(not Broadcast, $8000000) or (LongWord(SoftwareDefine) and $F);
    PutLong(Info, 16, Word4);
    Result := BodyBytes + TransmitInfoBytes;
  end;
end;

procedure FillWpInfo(WpInfo: PByte; Sequence: Word);
begin
  FillChar(WpInfo^, TransmitWpInfoBytes, 0);
  { RTW89_PCI_TXWP_VALID. }
  PutWord(WpInfo, 0, Sequence or $8000);
end;

procedure FillAddressInfo(AddressInfo: PByte; Length: Word; DeviceAddress: QWord);
begin
  PutWord(AddressInfo, 0, Length);
  { MSDU_LS, the high bits, one address. }
  PutWord(AddressInfo, 2, $8000 or ((Word(DeviceAddress shr 32) and $FF) shl 6) or 1);
  PutLong(AddressInfo, 4, LongWord(DeviceAddress));
end;

procedure FillH2cHeader(Header: PByte; Category, ClassId, FunctionId, Sequence: Byte; Length: Word;
  RecordAck, DoneAck, Download: Boolean);
var
  Word1: LongWord;
begin
  PutLong(Header, 0, (LongWord(Category) and 3) or ((LongWord(ClassId) and $3F) shl 2) or (LongWord(FunctionId) shl 8) or
    (LongWord(CommandTypeH2c) shl 16) or (LongWord(Sequence) shl 24));
  Word1 := (LongWord(Length) + H2cHeaderBytes) and $3FFF;
  if not Download then
    Word1 := Word1 or Flag(RecordAck, $4000) or Flag(DoneAck, $8000);
  PutLong(Header, 4, Word1);
end;

procedure ReadC2hHeader(Header: PByte; out Category, ClassId, FunctionId: Byte; out Length: Word);
var
  Word0: LongWord;
begin
  Word0 := GetLong(Header, 0);
  Category := Word0 and 3;
  ClassId := (Word0 shr 2) and $3F;
  FunctionId := (Word0 shr 8) and $FF;
  Length := GetLong(Header, 4) and $3FFF;
end;

procedure ReadReceiveDescriptor(Data: PByte; Start: Integer; RtlV1Bandwidth: Boolean;
  out Description: TReceiveDescription);
var
  Word0, Word1, Word3, Word4, Word5, Word7: LongWord;
begin
  FillChar(Description, SizeOf(Description), 0);
  Word0 := GetLong(Data, Start);
  Word1 := GetLong(Data, Start + 4);
  Word3 := GetLong(Data, Start + 12);
  with Description do
  begin
    PacketSize := Word0 and $3FFF;
    MacInfoValid := (Word0 and $800000) <> 0;
    PacketType := (Word0 shr 24) and $F;
    DriverInfoSize := (Word0 shr 28) and 7;
    LongDescriptor := (Word0 and $80000000) <> 0;
    PpduType := Word1 and $F;
    PpduCount := (Word1 shr 4) and 7;
    DataRate := (Word1 shr 16) and $1FF;
    GiLtf := (Word1 shr 25) and 7;
    if RtlV1Bandwidth then
      Bandwidth := (Word1 shr 29) and 7
    else
      Bandwidth := (Word1 shr 30) and 3;
    Address1Match := (Word3 and 1) <> 0;
    SoftwareDecrypt := (Word3 and 2) <> 0;
    HardwareDecrypted := (Word3 and 4) <> 0;
    Ampdu := (Word3 and 8) <> 0;
    Crc32Error := (Word3 and $200) <> 0;
    IcvError := (Word3 and $400) <> 0;
    if LongDescriptor then
      DescriptorBytes := LongReceiveDescriptorBytes
    else
      DescriptorBytes := ShortReceiveDescriptorBytes;
    { The driver info (PHY status, 8-byte units) and the packet follow
      the descriptor; rtw89 reads no shift on the AX chips. }
    Offset := Start + DescriptorBytes + DriverInfoSize * 8;
    if LongDescriptor then
    begin
      Word4 := GetLong(Data, Start + 16);
      Word5 := GetLong(Data, Start + 20);
      Word7 := GetLong(Data, Start + 28);
      FrameType := Word4 and 3;
      SecurityCamId := Word5 and $FF;
      AddressCamId := (Word5 shr 8) and $FF;
      MacId := (Word5 shr 16) and $FF;
      AddressCamValid := (Word5 and $10000000) <> 0;
      SecurityType := (Word7 shr 17) and $F;
    end;
  end;
end;

procedure ReadReleaseReport(Data: PByte; out Report: TReleaseReport);
var
  Value: LongWord;
begin
  Value := GetLong(Data, 0);
  Report.Sequence := (Value shr 16) and $7FFF;
  Report.Status := (Value shr 13) and 7;
  Report.Qsel := (Value shr 8) and $1F;
  Report.MacId := Value and $FF;
end;

end.
