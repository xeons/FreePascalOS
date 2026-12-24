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
  The rtw88 packet descriptors, without the hardware (the host test
  runs them):

    - rtw_tx_fill_tx_desc: the 48-byte TX descriptor from the packet's
      fields (struct rtw_tx_pkt_info), the more-data bit for the high
      queue, the 24M RTS rate when RTS is used; the RTL8821C has no
      old_datarate_fb_limit and PCIe no descriptor checksum;
    - rtw_rx_query_rx_desc: the 24-byte RX descriptor's fields and its
      checks (rate, driver info size 0 or 4, length up to 11454, more
      than the FCS unless a C2H packet);
    - rtw8821c query_phy_status: page 0 (CCK: the LNA and VGA indexes
      through lna_gain_table_0/1) and page 1 (OFDM: PWDB - 110, the
      bandwidth from the RX sub-channel), and rtw_phy_rf_power_2_rssi.
}
unit RealtekWirelessAc.Descriptors;

{$mode objfpc}
{$pointermath on}

interface

const
  TransmitDescriptorBytes = 48;
  ReceiveDescriptorBytes = 24;
  { IEEE80211_MAX_MPDU_LEN_VHT_11454. }
  MaximumReceiveMpdu = 11454;

type
  { struct rtw_tx_pkt_info. }
  TTransmitInfo = record
    PacketSize: Word;
    Offset: Byte;
    Broadcast: Boolean;
    LastSegment: Boolean;
    DisableQueueSelectSequence: Boolean;
    MacId: Byte;
    QueueSelect: Byte;
    RateId: Byte;
    SecurityType: Byte;
    PacketOffset: Byte;
    AmpduEnable: Boolean;
    Report: Boolean;
    AmpduDensity: Byte;
    BluetoothNull: Boolean;
    HardwareSequenceSelect: Byte;
    UseRate: Boolean;
    DisableRateFallback: Boolean;
    Rts: Boolean;
    NavUseHeader: Boolean;
    AmpduFactor: Byte;
    Rate: Byte;
    ShortGi: Boolean;
    Bandwidth: Byte;
    Ldpc: Boolean;
    Stbc: Byte;
    SoftwareDefine: Word;
    HardwareSequence: Boolean;
    Sequence: Word;
    TimOffset: Byte;
  end;

  { struct rtw_rx_pkt_stat. }
  TReceiveStatus = record
    PacketLength: Word;
    CrcError: Boolean;
    IcvError: Boolean;
    { In bytes (drv_info_sz * 8). }
    DriverInfoSize: Byte;
    Shift: Byte;
    PhyStatus: Boolean;
    Decrypted: Boolean;
    EncryptionType: Byte;
    CamId: Byte;
    IsC2h: Boolean;
    PpduCount: Byte;
    Rate: Byte;
    Bandwidth: Byte;
    TsfLow: LongWord;
    { From the PHY status. }
    RxPower: ShortInt;
    SignalPower: ShortInt;
    Rssi: Byte;
    HasSignal: Boolean;
  end;
  PReceiveStatus = ^TReceiveStatus;

procedure FillTransmitDescriptor(Descriptor: PByte; constref Info: TTransmitInfo);
{ rtw_rx_query_rx_desc. False when the descriptor is not valid
  (Linux's -EINVAL: the slot is skipped). RfeOption picks the CCK LNA
  table. }
function QueryReceiveDescriptor(Descriptor: PByte; RfeOption: Byte; out Status: TReceiveStatus): Boolean;
{ The offset from the descriptor to the frame (pkt_desc_sz +
  drv_info_sz + shift). }
function ReceiveFrameOffset(constref Status: TReceiveStatus): Integer;
{ rtw_phy_rf_power_2_rssi for one path. }
function RfPowerToRssi(Power: ShortInt): Byte;

implementation

uses
  IntelWireless.Bytes;

const
  DescRateMax = $54;
  DescRate11m = $03;
  DescRateMcs0 = $0C;
  DescRate24m = $08;
  QueueSelectHigh = $11;
  FrameCheckBytes = 4;
  { lna_gain_table_0 / lna_gain_table_1 of rtw8821c.c. }
  LnaGainTable0: array[0..7] of ShortInt = (22, 8, -6, -22, -31, -40, -46, -52);
  LnaGainTable1: array[0..15] of ShortInt = (10, 6, 2, -2, -6, -10, -14, -17, -20, -24, -28, -31, -34, -37, -40, -44);
  DbInvertTable: array[0..11, 0..7] of LongWord = (
    (10, 13, 16, 20, 25, 32, 40, 50),
    (64, 80, 101, 128, 160, 201, 256, 318),
    (401, 505, 635, 800, 1007, 1268, 1596, 2010),
    (316, 398, 501, 631, 794, 1000, 1259, 1585),
    (1995, 2512, 3162, 3981, 5012, 6310, 7943, 10000),
    (12589, 15849, 19953, 25119, 31623, 39811, 50119, 63098),
    (79433, 100000, 125893, 158489, 199526, 251189, 316228, 398107),
    (501187, 630957, 794328, 1000000, 1258925, 1584893, 1995262, 2511886),
    (3162278, 3981072, 5011872, 6309573, 7943282, 1000000, 12589254, 15848932),
    (19952623, 25118864, 31622777, 39810717, 50118723, 63095734, 79432823, 100000000),
    (125892541, 158489319, 199526232, 251188643, 316227766, 398107171, 501187234, 630957345),
    (794328235, 1000000000, 1258925412, 1584893192, 1995262315, 2511886432, 3162277660, 3981071706));
  FractionBits = 3;

function GetWord(Data: PByte; Index: Integer): LongWord; inline;
begin
  Result := PLongWord(Data + Index * 4)^;
end;

procedure PutWord(Data: PByte; Index: Integer; Value: LongWord); inline;
begin
  PLongWord(Data + Index * 4)^ := Value;
end;

function Field(Value, Mask: LongWord): LongWord;
var
  Shift: Integer;
begin
  Shift := 0;
  while (Mask <> 0) and ((Mask and (LongWord(1) shl Shift)) = 0) do
    Inc(Shift);
  Result := (Value shl Shift) and Mask;
end;

function Extract(Value, Mask: LongWord): LongWord;
var
  Shift: Integer;
begin
  Shift := 0;
  while (Mask <> 0) and ((Mask and (LongWord(1) shl Shift)) = 0) do
    Inc(Shift);
  Result := (Value and Mask) shr Shift;
end;

procedure FillTransmitDescriptor(Descriptor: PByte; constref Info: TTransmitInfo);
var
  Word4, Word5, Word9: LongWord;
begin
  FillChar(Descriptor^, TransmitDescriptorBytes, 0);
  PutWord(Descriptor, 0, Field(Info.PacketSize, $FFFF) or Field(Info.Offset, $FF0000) or
    Field(Ord(Info.Broadcast), $1000000) or Field(Ord(Info.LastSegment), $4000000) or
    Field(Ord(Info.DisableQueueSelectSequence), $80000000));
  PutWord(Descriptor, 1, Field(Info.MacId, $FF) or Field(Info.QueueSelect, $1F00) or Field(Info.RateId, $1F0000) or
    Field(Info.SecurityType, $C00000) or Field(Info.PacketOffset, $1F000000) or
    Field(Ord(Info.QueueSelect = QueueSelectHigh), $20000000));
  PutWord(Descriptor, 2, Field(Ord(Info.AmpduEnable), $1000) or Field(Ord(Info.Report), $80000) or
    Field(Info.AmpduDensity, $700000) or Field(Ord(Info.BluetoothNull), $800000));
  PutWord(Descriptor, 3, Field(Info.HardwareSequenceSelect, $C0) or Field(Ord(Info.UseRate), $100) or
    Field(Ord(Info.DisableRateFallback), $400) or Field(Ord(Info.Rts), $1000) or
    Field(Ord(Info.NavUseHeader), $8000) or Field(Info.AmpduFactor, $3E0000));
  Word4 := Field(Info.Rate, $7F);
  Word5 := Field(Ord(Info.ShortGi), $10) or Field(Info.Bandwidth, $60) or Field(Ord(Info.Ldpc), $80) or
    Field(Info.Stbc, $300);
  PutWord(Descriptor, 6, Field(Info.SoftwareDefine, $FFF));
  PutWord(Descriptor, 8, Field(Ord(Info.HardwareSequence), $8000));
  Word9 := Field(Info.Sequence, $FFF000);
  if Info.Rts then
  begin
    Word4 := Word4 or Field(DescRate24m, $1F000000);
    Word5 := Word5 or Field(1, $1000);
  end;
  if Info.TimOffset <> 0 then
    Word9 := Word9 or Field(1, $80) or Field(Info.TimOffset, $7F);
  PutWord(Descriptor, 4, Word4);
  PutWord(Descriptor, 5, Word5);
  PutWord(Descriptor, 9, Word9);
end;

function PowerToDb(Power: ShortInt): Byte;
begin
  if (Power <= -100) or (Power >= 20) then
    Result := 0
  else if Power >= 0 then
    Result := 100
  else
    Result := Byte(100 + Power);
end;

function DbToLinear(PowerDb: Byte): QWord;
var
  Row, Column: Integer;
begin
  if PowerDb > 96 then
    PowerDb := 96
  else if PowerDb < 1 then
    Exit(1);
  Row := (PowerDb - 1) shr 3;
  Column := (PowerDb - 1) - (Row shl 3);
  Result := DbInvertTable[Row][Column];
  if Row > 2 then
    Result := Result shl FractionBits;
end;

function LinearToDb(Linear: QWord): Byte;
var
  Row, Column: Integer;
  Found: Boolean;
begin
  Found := False;
  Row := 0;
  Column := 0;
  while (Row < 12) and not Found do
  begin
    Column := 0;
    while Column < 8 do
    begin
      if ((Row <= 2) and ((Linear shl FractionBits) <= DbInvertTable[Row][Column])) or
        ((Row > 2) and (Linear <= DbInvertTable[Row][Column])) then
      begin
        Found := True;
        Break;
      end;
      Inc(Column);
    end;
    if not Found then
      Inc(Row);
  end;
  if not Found then
    Exit(96);
  if not ((Column = 0) and (Row = 0)) then
  begin
    if Column = 0 then
    begin
      if Row <> 3 then
      begin
        if Int64(DbInvertTable[Row][0]) - Int64(Linear) > Int64(Linear) - Int64(DbInvertTable[Row - 1][7]) then
        begin
          Row := Row - 1;
          Column := 7;
        end;
      end
      else if Int64(DbInvertTable[3][0]) - Int64(Linear) > Int64(Linear) - Int64(DbInvertTable[2][7]) then
      begin
        Row := 2;
        Column := 7;
      end;
    end
    else if Int64(DbInvertTable[Row][Column]) - Int64(Linear) > Int64(Linear) - Int64(DbInvertTable[Row][Column - 1]) then
      Column := Column - 1;
  end;
  Result := (Row shl 3) + Column + 1;
end;

function RfPowerToRssi(Power: ShortInt): Byte;
var
  Sum: QWord;
begin
  Sum := DbToLinear(PowerToDb(Power));
  Sum := (Sum + (1 shl (FractionBits - 1))) shr FractionBits;
  Result := LinearToDb(Sum);
end;

procedure QueryPhyStatusPage0(PhyStatus: PByte; RfeOption: Byte; var Status: TReceiveStatus);
var
  Word3: LongWord;
  Vga, Lna: Byte;
  Power: Integer;
begin
  Word3 := GetWord(PhyStatus, 3);
  Vga := (Word3 shr 8) and $1F;
  Lna := (((Word3 shr 23) and 1) shl 3) or ((Word3 shr 13) and 7);
  if RfeOption = 0 then
  begin
    if Lna > High(LnaGainTable0) then
      Power := -120
    else
      Power := LnaGainTable0[Lna] - 2 * Vga;
  end
  else if Lna > High(LnaGainTable1) then
    Power := -120
  else
    Power := LnaGainTable1[Lna] - 2 * Vga;
  Status.RxPower := ShortInt(Power);
  Status.Rssi := RfPowerToRssi(Status.RxPower);
  Status.Bandwidth := 0;
  Status.SignalPower := Status.RxPower;
end;

procedure QueryPhyStatusPage1(PhyStatus: PByte; var Status: TReceiveStatus);
var
  SubChannel: Byte;
begin
  if (Status.Rate > DescRate11m) and (Status.Rate < DescRateMcs0) then
    SubChannel := (GetWord(PhyStatus, 1) shr 8) and $0F
  else
    SubChannel := (GetWord(PhyStatus, 1) shr 12) and $0F;
  if (SubChannel >= 1) and (SubChannel <= 8) then
    Status.Bandwidth := 0
  else if (SubChannel >= 9) and (SubChannel <= 12) then
    Status.Bandwidth := 1
  else if SubChannel >= 13 then
    Status.Bandwidth := 2
  else
    Status.Bandwidth := (GetWord(PhyStatus, 3) shr 28) and 3;
  Status.RxPower := ShortInt(Integer((GetWord(PhyStatus, 0) shr 8) and $FF) - 110);
  Status.Rssi := RfPowerToRssi(Status.RxPower);
  if Status.RxPower < -120 then
    Status.SignalPower := -120
  else
    Status.SignalPower := Status.RxPower;
end;

function QueryReceiveDescriptor(Descriptor: PByte; RfeOption: Byte; out Status: TReceiveStatus): Boolean;
var
  Word0, EncryptionType: LongWord;
  SoftwareDecrypt: Boolean;
  PhyStatus: PByte;
begin
  FillChar(Status, SizeOf(Status), 0);
  Word0 := GetWord(Descriptor, 0);
  Status.PacketLength := Extract(Word0, $3FFF);
  Status.CrcError := Extract(Word0, $4000) <> 0;
  Status.IcvError := Extract(Word0, $8000) <> 0;
  Status.DriverInfoSize := Extract(Word0, $F0000);
  EncryptionType := Extract(Word0, $700000);
  Status.EncryptionType := EncryptionType;
  Status.Shift := Extract(Word0, $3000000);
  Status.PhyStatus := Extract(Word0, $4000000) <> 0;
  SoftwareDecrypt := Extract(Word0, $8000000) <> 0;
  Status.Decrypted := not SoftwareDecrypt and (EncryptionType <> 0);
  Status.CamId := Extract(GetWord(Descriptor, 1), $7F);
  Status.IsC2h := Extract(GetWord(Descriptor, 2), $10000000) <> 0;
  Status.PpduCount := Extract(GetWord(Descriptor, 2), $60000000);
  Status.Rate := Extract(GetWord(Descriptor, 3), $7F);
  Status.Bandwidth := Extract(GetWord(Descriptor, 4), $30);
  Status.TsfLow := GetWord(Descriptor, 5);
  if Status.Rate >= DescRateMax then
    Exit(False);
  if (Status.DriverInfoSize <> 0) and (Status.DriverInfoSize <> 4) then
    Exit(False);
  if Status.PhyStatus and (Status.DriverInfoSize = 0) then
    Exit(False);
  if Status.PacketLength > MaximumReceiveMpdu then
    Exit(False);
  Status.DriverInfoSize := Status.DriverInfoSize * 8;
  if Status.IsC2h then
    Exit(True);
  if Status.PacketLength <= FrameCheckBytes then
    Exit(False);
  if Status.PhyStatus then
  begin
    PhyStatus := Descriptor + ReceiveDescriptorBytes + Status.Shift;
    case PhyStatus[0] and $0F of
      0: QueryPhyStatusPage0(PhyStatus, RfeOption, Status);
      1: QueryPhyStatusPage1(PhyStatus, Status);
    end;
    Status.HasSignal := True;
  end;
  Result := True;
end;

function ReceiveFrameOffset(constref Status: TReceiveStatus): Integer;
begin
  Result := ReceiveDescriptorBytes + Status.DriverInfoSize + Status.Shift;
end;

end.
