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

{
  The Realtek rtw89 driver's descriptors, quotas and download pieces:
  RealtekWireless.Descriptors against the sizes and words rtw89's own
  headers give (WirelessTest.RealtekLayouts.inc, made by
  make-rtw89-layouts.py), RealtekWireless.Quotas (every layout fills the
  FIFO, the register values), and the firmware-download header and
  pieces of linux-firmware's RTL8852B file.
}
unit WirelessTest.RealtekDescriptors;

{$mode objfpc}{$H+}

interface

procedure TestRealtekDescriptors(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  RealtekWireless.Models,
  RealtekWireless.FirmwareFile,
  RealtekWireless.Descriptors,
  RealtekWireless.Quotas;

{$I WirelessTest.RealtekLayouts.inc}

function Hex(Value: LongWord): string;
begin
  Result := '0x' + IntToHex(Value, 8);
end;

procedure TestSizes;
begin
  Check(TransmitBodyBytes = LinuxSizeTxwdBody, 'rtw89: the TX WD body is 24 bytes');
  Check(TransmitBodyV1Bytes = LinuxSizeTxwdBodyV1, 'rtw89: the v1 TX WD body is 32 bytes');
  Check(TransmitInfoBytes = LinuxSizeTxwdInfo, 'rtw89: the TX WD info is 24 bytes');
  Check(TransmitBdBytes = LinuxSizeTxBd, 'rtw89: a TX BD is 8 bytes');
  Check(ReceiveBdBytes = LinuxSizeRxBd, 'rtw89: an RX BD is 8 bytes');
  Check(TransmitWpInfoBytes = LinuxSizeWpInfo, 'rtw89: the WP info is 8 bytes');
  Check(TransmitAddressInfoBytes = LinuxSizeAddressInfo, 'rtw89: the address info is 8 bytes');
  Check(ShortReceiveDescriptorBytes = LinuxSizeRxdShort, 'rtw89: the short RX descriptor is 16 bytes');
  Check(LongReceiveDescriptorBytes = LinuxSizeRxdLong, 'rtw89: the long RX descriptor is 32 bytes');
  Check(C2hHeaderBytes = LinuxSizeC2hHeader, 'rtw89: the C2H header is 8 bytes');
end;

procedure TestTransmit;
var
  Description: TTransmitDescription;
  Buffer: array[0..63] of Byte;
  Bytes: Integer;
begin
  FillChar(Description, SizeOf(Description), 0);
  with Description do
  begin
    WpOffset := 3;
    WdInfo := True;
    ChannelDma := 8;
    HeaderLlcLength := 12;
    WdPage := True;
    HardwareSequenceSelect := 2;
    HardwareSequenceMode := 1;
    TidIndicate := True;
    Qsel := $12;
    PacketSize := 1234;
    MacId := 5;
    Sequence := $345;
    AggregationEnable := True;
    UseRate := True;
    DataBandwidth := 2;
    GiLtf := 3;
    DataRate := $1A5;
    DisableDataFallback := True;
    Port := 2;
    MaximumAggregation := 17;
    SecurityType := 4;
    SecurityEnable := True;
    SecurityCamIndex := 9;
    Report := True;
    Broadcast := False;
    SoftwareDefine := 6;
  end;
  FillChar(Buffer, SizeOf(Buffer), $AA);
  Bytes := FillTransmitDescriptor(@Buffer[0], Description, False);
  Check(Bytes = 48, 'rtw89 TX WD: body and info make 48 bytes');
  Check(GetLong(@Buffer[0], 0) = LinuxSampleBody0, 'rtw89 TX WD: body word 0 ' + Hex(GetLong(@Buffer[0], 0)));
  Check(GetLong(@Buffer[0], 4) = 0, 'rtw89 TX WD: body word 1 is zero');
  Check(GetLong(@Buffer[0], 8) = LinuxSampleBody2, 'rtw89 TX WD: body word 2 ' + Hex(GetLong(@Buffer[0], 8)));
  Check(GetLong(@Buffer[0], 12) = LinuxSampleBody3, 'rtw89 TX WD: body word 3 ' + Hex(GetLong(@Buffer[0], 12)));
  Check(GetLong(@Buffer[0], 24) = LinuxSampleInfo0, 'rtw89 TX WD: info word 0 ' + Hex(GetLong(@Buffer[0], 24)));
  Check(GetLong(@Buffer[0], 28) = LinuxSampleInfo1, 'rtw89 TX WD: info word 1');
  Check(GetLong(@Buffer[0], 32) = LinuxSampleInfo2, 'rtw89 TX WD: info word 2 ' + Hex(GetLong(@Buffer[0], 32)));
  Check(GetLong(@Buffer[0], 36) = LinuxSampleInfo3, 'rtw89 TX WD: info word 3');
  Check(GetLong(@Buffer[0], 40) = LinuxSampleInfo4, 'rtw89 TX WD: info word 4 ' + Hex(GetLong(@Buffer[0], 40)));
  Check(GetLong(@Buffer[0], 44) = 0, 'rtw89 TX WD: info word 5 is zero');
  FillTransmitBd(@Buffer[0], 300, $12345678AB);
  Check((GetWord(@Buffer[0], 0) = 300) and (GetWord(@Buffer[0], 2) = ($4000 or ($12 shl 6))) and
    (GetLong(@Buffer[0], 4) = $345678AB), 'rtw89 TX BD: length, LS and the address''s high byte');
  FillAddressInfo(@Buffer[0], 1500, $0187654320);
  Check((GetWord(@Buffer[0], 0) = 1500) and (GetWord(@Buffer[0], 2) = ($8000 or (1 shl 6) or 1)) and
    (GetLong(@Buffer[0], 4) = $87654320), 'rtw89 address info: MSDU LS, one address');
  FillWpInfo(@Buffer[0], 33);
  Check((GetWord(@Buffer[0], 0) = $8021) and (GetWord(@Buffer[0], 2) = 0), 'rtw89 WP info: the valid sequence');
end;

procedure TestCommandHeaders;
var
  Header: array[0..7] of Byte;
  Category, ClassId, FunctionId: Byte;
  Length: Word;
begin
  FillH2cHeader(@Header[0], 2, 8, 1, 4, 100, True, True, False);
  Check(GetLong(@Header[0], 0) = LinuxSampleH2c0, 'rtw89 H2C header word 0 ' + Hex(GetLong(@Header[0], 0)));
  Check(GetLong(@Header[0], 4) = LinuxSampleH2c1, 'rtw89 H2C header word 1 ' + Hex(GetLong(@Header[0], 4)));
  FillH2cHeader(@Header[0], 2, 8, 1, 4, 100, True, True, True);
  Check(GetLong(@Header[0], 4) = 108, 'rtw89 H2C header: a download header asks no acknowledgement');
  PutLong(@Header[0], 0, 2 or (8 shl 2) or (7 shl 8));
  PutLong(@Header[0], 4, 40);
  ReadC2hHeader(@Header[0], Category, ClassId, FunctionId, Length);
  Check((Category = 2) and (ClassId = 8) and (FunctionId = 7) and (Length = 40),
    'rtw89 C2H header: category, class, function, length');
end;

procedure TestReceive;
var
  Buffer: array[0..63] of Byte;
  Description: TReceiveDescription;
  Report: TReleaseReport;
  Info: TReceiveInfoWord;
begin
  FillChar(Buffer, SizeOf(Buffer), 0);
  PutLong(@Buffer[0], 0, $8000 or $4000 or 1600 or (LongWord(77) shl 16));
  ReadReceiveInfo(@Buffer[0], Info);
  Check(Info.FirstSegment and Info.LastSegment and (Info.WrittenBytes = 1600) and (Info.Tag = 77),
    'rtw89 RX info word: first, last, size, tag');
  PutLong(@Buffer[0], 4, LinuxSampleRx0);
  PutLong(@Buffer[0], 8, LinuxSampleRx1);
  PutLong(@Buffer[0], 16, LinuxSampleRx3);
  PutLong(@Buffer[0], 20, LinuxSampleRx4);
  PutLong(@Buffer[0], 24, LinuxSampleRx5);
  PutLong(@Buffer[0], 32, LinuxSampleRx7);
  ReadReceiveDescriptor(@Buffer[0], 4, False, Description);
  with Description do
  begin
    Check((PacketSize = 1500) and (PacketType = ReceiveTypeWifi) and LongDescriptor and (DriverInfoSize = 2) and
      MacInfoValid, 'rtw89 RX descriptor: size, type, long, driver info');
    Check((DataRate = $1A5) and (GiLtf = 3) and (Bandwidth = 2) and (PpduCount = 5) and (PpduType = 3),
      'rtw89 RX descriptor: rate, GI/LTF, bandwidth, PPDU');
    Check(HardwareDecrypted and Address1Match and Ampdu and not Crc32Error and not IcvError,
      'rtw89 RX descriptor: decrypted, A1 match');
    Check((FrameType = 2) and (MacId = 7) and (AddressCamId = 3) and AddressCamValid and (SecurityCamId = 11) and
      (SecurityType = 4), 'rtw89 RX descriptor: frame type, MAC ID, CAMs, security type ' + IntToStr(SecurityType));
    Check(Offset = 4 + 32 + 16, 'rtw89 RX descriptor: the packet follows the descriptor and driver info');
  end;
  PutLong(@Buffer[0], 0, LinuxSampleRpp);
  ReadReleaseReport(@Buffer[0], Report);
  Check((Report.Sequence = 33) and (Report.Status = 1) and (Report.Qsel = $12) and (Report.MacId = 5),
    'rtw89 release report: sequence, status, queue, MAC ID');
end;

procedure TestQuotas;
var
  Chip, Mode: Integer;
  Quotas: PChipQuotas;
  WdeValue, PleValue: LongWord;
  Values: array[0..11] of LongWord;
  Hfc: THfcRegisterValues;
begin
  for Chip := ChipRtl8852a to ChipRtl8852c do
  begin
    Quotas := ChipQuotasFor(Chip);
    for Mode := QuotaRunning to QuotaDownload do
      Check(DleUsedBytes(Quotas^.Layouts[Mode]) = DleExpectedBytes(Quotas^, Mode),
        'DLE: chip ' + IntToStr(Chip) + ' layout ' + IntToStr(Mode) + ' fills its FIFO');
    Check(HfcProblem(Quotas^) = nil, 'HFC: chip ' + IntToStr(Chip) + ' passes hfc_ch_cfg_chk and hfc_pub_cfg_chk');
  end;
  Quotas := ChipQuotasFor(ChipRtl8852b);
  Check(DleBufferValues(Quotas^.Layouts[QuotaDownload], 0, 0, WdeValue, PleValue) and (WdeValue = 0) and
    (PleValue = (1 or (8 shl 8) or (64 shl 16))), 'DLE: the RTL8852B''s download layout (PLE from 64 KiB, 64 pages)');
  Check(DleBufferValues(Quotas^.Layouts[QuotaRunning], $FFFFFFFF, 0, WdeValue, PleValue) and
    (WdeValue = (($FFFFFFFF and not LongWord($1FFF3F03)) or (510 shl 16))) and (PleValue = (1 or (4 shl 8) or (496 shl 16))),
    'DLE: the RTL8852B''s running layout keeps the other bits');
  WdeQuotaValues(Quotas^.Layouts[QuotaDownload], Quotas^.Layouts[QuotaRunning].WdeMinimum.WlanCpu, Values);
  Check(Values[1] = 48, 'DLE: while downloading the WLAN CPU keeps the running minimum (wde_qt7)');
  PleQuotaValues(Quotas^.Layouts[QuotaRunning], Values);
  Check((Values[0] = (147 or (147 shl 16))) and (Values[6] = (89 or (229 shl 16))) and (Values[10] = (8 or (24 shl 16))),
    'DLE: the RTL8852B''s PLE quotas (ple_qt18/ple_qt58)');
  HfcValues(Quotas^, Hfc);
  Check((Hfc.ChannelControl[0] = (5 or (341 shl 16))) and (Hfc.ChannelControl[8] = (4 or (342 shl 16))) and
    (Hfc.PublicControl1 = 446) and (Hfc.ChannelPageControl = (2 or (40 shl 16))) and (Hfc.PublicControl2 = 446),
    'HFC: the RTL8852B''s channel and public pages');
  Check(HfcControlValue(0, Quotas^.Precost, HfcModePcie) = (1 shl 4), 'HFC: the control register''s full conditions');
  Hfc.ChannelControl[4] := 0;
  HfcValues(ChipQuotasFor(ChipRtl8852a)^, Hfc);
  Check(Hfc.ChannelControl[4] = (128 or (1896 shl 16) or $80000000), 'HFC: the RTL8852A''s ACH4 in group 1');
end;

procedure TestDownload(const Folder: string);
var
  Stream: TFileStream;
  Data: TBytes;
  Image: TRealtekImage;
  Header: array[0..511] of Byte;
  Length, Index, Pieces: Integer;
  Path: string;
begin
  Path := IncludeTrailingPathDelimiter(Folder) + 'rtw89/rtw8852b_fw-2.bin';
  if not FileExists(Path) then
  begin
    WriteLn('skip rtw89 download pieces (make wifi-firmware)');
    Exit;
  end;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
  Check(SelectRealtekImage(@Data[0], System.Length(Data), FirmwareTypeNormalCe, 1, Image), 'rtw8852b_fw-2.bin: image 5');
  Length := DownloadHeader(Image, @Header[0], SizeOf(Header));
  Check(Length = 32 + Image.SectionCount * 16, 'download header: the base header without the dynamic part');
  Check((Header[28] or (Header[29] shl 8)) = 2020, 'download header: part size 2020 in word 7');
  Check(GetLong(@Header[0], 28) shr 16 = GetLong(Image.Data, 28) shr 16, 'download header: word 7''s upper half kept');
  Pieces := 0;
  for Index := 0 to Image.SectionCount - 1 do
    if not Image.Sections[Index].Ignore then
      Inc(Pieces, (Image.Sections[Index].Length + 2019) div 2020);
  Check((DownloadPieceCount(Image) = Pieces) and (Pieces > 100),
    'download: ' + IntToStr(Pieces) + ' pieces of 2020 bytes, ignored sections left out');
end;

procedure TestRealtekDescriptors(const Folder: string);
begin
  TestSizes;
  TestTransmit;
  TestCommandHeaders;
  TestReceive;
  TestQuotas;
  TestDownload(Folder);
end;

end.
