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
  The Realtek rtw88 driver's pure parts (the RTL8821CE):
  RealtekWirelessAc.EfuseMap (rtw_dump_logical_efuse_map's headers,
  rtw8821c_read_efuse's offsets and rtw_chip_efuse_info_setup's
  defaults on a made-up physical map), RealtekWirelessAc.FirmwareFile
  against linux-firmware's rtw8821c_fw.bin, RealtekWirelessAc.Descriptors
  (rtw_tx_fill_tx_desc's words, rtw_rx_query_rx_desc and the 8821C's PHY
  status pages, rtw_phy_rf_power_2_rssi with db_invert_table as Linux
  has it), RealtekWirelessAc.PhyTables (rtw_parse_tbl_phy_cond's
  branches) and RealtekWirelessAc.RateSelection (rtw_update_sta_info's
  mask and rate ID, the bit rates).
}
unit WirelessTest.RealtekAc;

{$mode objfpc}{$H+}

interface

procedure TestRealtekAc(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  RealtekWirelessAc.EfuseMap,
  RealtekWirelessAc.FirmwareFile,
  RealtekWirelessAc.Descriptors,
  RealtekWirelessAc.PhyTables,
  RealtekWirelessAc.RateSelection;

procedure TestEfuse;
const
  { Block 0 word 0 (one-byte header), blocks 23-26 (two-byte headers:
    0xB8-0xD5), then the end. }
  Physical: array[0..46] of Byte = (
    $0E, $29, $81,
    $EF, $20, $20, $2A, $1D, $FF, $FF, $FF, $FF, $FF,
    $0F, $30, $FF, $21, $FF, $01, $FF, $FF, $FF, $FF,
    $2F, $30, $FF, $FF, $22, $55, $53, $FF, $FF, $FF,
    $4F, $38, $00, $E0, $4C, $88, $21, $C0,
    $FF, $FF, $FF, $FF, $FF, $FF);
var
  Map, Logical: array[0..EfusePhysicalBytes - 1] of Byte;
  Efuse: TAcEfuse;
  Broadcast: array[0..5] of Byte;
begin
  FillChar(Map, SizeOf(Map), $FF);
  Move(Physical, Map, SizeOf(Physical));
  Check(BuildLogicalMap(@Map[0], EfusePhysicalBytes, EfuseProtectedBytes, @Logical[0], EfuseLogicalBytes),
    'rtw88: the efuse logical map is built');
  Check((Logical[0] = $29) and (Logical[1] = $81) and (Logical[2] = $FF), 'rtw88: a one-byte header''s word');
  Check((Logical[$B8] = $20) and (Logical[$BF] = $FF) and (Logical[$CA] = $22) and (Logical[$D5] = $C0),
    'rtw88: two-byte headers'' blocks (0xB8, 0xCA, 0xD5)');
  Check(Logical[$D6] = $FF, 'rtw88: a word left out by word_en stays 0xFF');
  ParseLogicalMap(@Logical[0], Efuse);
  Check(Efuse.RtlId = $8129, 'rtw88: the efuse''s RTL ID');
  Check((Efuse.ChannelPlan = $20) and (Efuse.CrystalCap = $2A) and (Efuse.ThermalMeter = $1D),
    'rtw88: channel plan 0xB8, crystal 0xB9, thermal meter 0xBA');
  Check((Efuse.PaType2g = 0) and (Efuse.LnaType2g = 0) and (Efuse.LnaType5g = 0),
    'rtw88: unprogrammed PA and LNA types become 0');
  Check((Efuse.RfBoardOption = $21) and (Efuse.Regulatory = 1) and Efuse.BluetoothCoexistence,
    'rtw88: board option 0xC1 (regd 1, Bluetooth coexistence)');
  Check(Efuse.SharedAntenna and (Efuse.BluetoothSetting = 1), 'rtw88: BT setting bit 0 is a shared antenna');
  Check((Efuse.RfeOption = 2) and (Efuse.PackageType = 1) and Efuse.RfeBtg, 'rtw88: RFE option 2, package 1, BTG');
  Check((Efuse.CountryCode[0] = 'U') and (Efuse.CountryCode[1] = 'S'), 'rtw88: the country code');
  Check(Efuse.AddressValid and (Efuse.Address[0] = $00) and (Efuse.Address[5] = $C0),
    'rtw88: the MAC address at 0xD0');
  Check(RfeSupported(0) and RfeSupported(2) and RfeSupported(4) and RfeSupported(6) and not RfeSupported(1) and
    not RfeSupported(7), 'rtw88: rtw8821c_rfe_defs has RFE 0, 2, 4 and 6');
  Check(RfeUsesAgcBtgType2(2) and RfeUsesAgcBtgType2(4) and not RfeUsesAgcBtgType2(0),
    'rtw88: RFE 2 and 4 take the AGC BTG type 2 table');
  FillChar(Broadcast, SizeOf(Broadcast), $FF);
  Check(not ValidEthernetAddress(@Broadcast[0]), 'rtw88: a broadcast MAC address is not valid');
  FillChar(Broadcast, SizeOf(Broadcast), 0);
  Check(not ValidEthernetAddress(@Broadcast[0]), 'rtw88: a zero MAC address is not valid');
  Map[0] := $FF;
  BuildLogicalMap(@Map[0], EfusePhysicalBytes, EfuseProtectedBytes, @Logical[0], EfuseLogicalBytes);
  ParseLogicalMap(@Logical[0], Efuse);
  Check(not Efuse.AddressValid and (Efuse.CrystalCap = 0) and (Efuse.ChannelPlan = $7F),
    'rtw88: an empty efuse: no address (a random one is made), crystal 0, channel plan 0x7F');
end;

procedure TestFirmware(const Folder: string);
var
  Name: string;
  Stream: TMemoryStream;
  Header: TAcFirmwareHeader;
begin
  Name := IncludeTrailingPathDelimiter(Folder) + 'rtw88/rtw8821c_fw.bin';
  if not FileExists(Name) then
  begin
    WriteLn('SKIP rtw88: ', Name, ' not there (make wifi-firmware)');
    Exit;
  end;
  Stream := TMemoryStream.Create;
  try
    Stream.LoadFromFile(Name);
    Check(ParseFirmwareHeader(Stream.Memory, Stream.Size, Header), 'rtw88: rtw8821c_fw.bin''s header');
    Check(Header.Signature = $8821, 'rtw88: the firmware''s signature is 0x8821');
    Check((Header.Version = 24) and (Header.SubVersion = 11) and (Header.SubIndex = 0),
      'rtw88: firmware version 24.11.0');
    Check(Header.Features = FeatureSignature or FeatureLpsC2h or FeatureLclk,
      'rtw88: features SIG, LPS_C2H, LCLK (no NOTIFY_SCAN, no SCAN_OFFLOAD)');
    Check((Header.Year = 2022) and (Header.Month = 1) and (Header.Day = 10), 'rtw88: built 2022-01-10');
    Check((Header.DmemAddress = $80200000) and (Header.ImemAddress = $80030000) and
      (Header.EmemAddress = $80100000), 'rtw88: the DMEM, IMEM and EMEM addresses');
    Check((Header.DmemBytes = $7CE8 + 8) and (Header.ImemBytes = $F708 + 8) and (Header.EmemBytes = $AC88 + 8),
      'rtw88: the sections with their checksums');
    Check(FirmwareSizeValid(Header, Stream.Size), 'rtw88: header + DMEM + IMEM + EMEM is the file''s size');
    Check(not FirmwareSizeValid(Header, Stream.Size - 1), 'rtw88: a short file is refused');
  finally
    Stream.Free;
  end;
end;

procedure TestTransmitDescriptor;
var
  Info: TTransmitInfo;
  Descriptor: array[0..TransmitDescriptorBytes - 1] of Byte;
begin
  { A management frame as rtw_tx_mgmt_pkt_info_update fills it. }
  FillChar(Info, SizeOf(Info), 0);
  Info.PacketSize := 100;
  Info.Offset := TransmitDescriptorBytes;
  Info.LastSegment := True;
  Info.DisableQueueSelectSequence := True;
  Info.QueueSelect := $12;
  Info.UseRate := True;
  Info.DisableRateFallback := True;
  Info.HardwareSequence := True;
  FillChar(Descriptor, SizeOf(Descriptor), $AA);
  FillTransmitDescriptor(@Descriptor[0], Info);
  CheckBytes(@Descriptor[0], TransmitDescriptorBytes,
    '64003084' + '00120000' + '00000000' + '00050000' + '00000000' + '00000000' +
    '00000000' + '00000000' + '00800000' + '00000000' + '00000000' + '00000000',
    'rtw88: a management frame''s TX descriptor');
  { Every other field: the high queue's MORE_DATA, RTS at 24M, the TIM. }
  FillChar(Info, SizeOf(Info), 0);
  Info.PacketSize := $5DC;
  Info.Offset := TransmitDescriptorBytes;
  Info.Broadcast := True;
  Info.LastSegment := True;
  Info.MacId := 1;
  Info.QueueSelect := $11;
  Info.RateId := 4;
  Info.SecurityType := 3;
  Info.PacketOffset := 1;
  Info.AmpduEnable := True;
  Info.Report := True;
  Info.AmpduDensity := 5;
  Info.BluetoothNull := True;
  Info.HardwareSequenceSelect := 1;
  Info.Rts := True;
  Info.NavUseHeader := True;
  Info.AmpduFactor := 3;
  Info.Rate := $13;
  Info.ShortGi := True;
  Info.Bandwidth := 1;
  Info.Ldpc := True;
  Info.Stbc := 1;
  Info.SoftwareDefine := $ABC;
  Info.Sequence := $123;
  Info.TimOffset := 5;
  FillTransmitDescriptor(@Descriptor[0], Info);
  CheckBytes(@Descriptor[0], TransmitDescriptorBytes,
    'DC053005' + '0111C421' + '0010D800' + '40900600' + '13000008' + 'B0110000' +
    'BC0A0000' + '00000000' + '00000000' + '85301200' + '00000000' + '00000000',
    'rtw88: every TX descriptor field');
end;

procedure PutWord(Data: PByte; Index: Integer; Value: LongWord);
begin
  Data[Index * 4] := Value and $FF;
  Data[Index * 4 + 1] := (Value shr 8) and $FF;
  Data[Index * 4 + 2] := (Value shr 16) and $FF;
  Data[Index * 4 + 3] := Value shr 24;
end;

procedure TestReceiveDescriptor;
var
  Buffer: array[0..127] of Byte;
  Status: TReceiveStatus;
begin
  { An OFDM MCS 7 frame with PHY status page 1: PWDB A 70 (-40 dBm),
    HT RXSC 9 (40 MHz). }
  FillChar(Buffer, SizeOf(Buffer), 0);
  PutWord(@Buffer[0], 0, 100 or (4 shl 16) or (4 shl 20) or (1 shl 26));
  PutWord(@Buffer[0], 1, 3);
  PutWord(@Buffer[0], 3, $13);
  PutWord(@Buffer[0], 5, $12345678);
  PutWord(@Buffer[ReceiveDescriptorBytes], 0, 1 or (70 shl 8));
  PutWord(@Buffer[ReceiveDescriptorBytes], 1, 9 shl 12);
  Check(QueryReceiveDescriptor(@Buffer[0], 0, Status), 'rtw88: an RX descriptor with PHY status');
  Check((Status.PacketLength = 100) and Status.Decrypted and (Status.CamId = 3) and (Status.Rate = $13) and
    (Status.TsfLow = $12345678), 'rtw88: length, decrypted (AES, no SWDEC), CAM 3, rate, TSF');
  Check((Status.DriverInfoSize = 32) and (ReceiveFrameOffset(Status) = ReceiveDescriptorBytes + 32),
    'rtw88: the frame after 24 descriptor and 32 driver info bytes');
  Check((Status.RxPower = -40) and (Status.Rssi = 60) and (Status.Bandwidth = 1) and (Status.SignalPower = -40),
    'rtw88: page 1: -40 dBm, RSSI 60, 40 MHz');
  { CCK, page 0: LNA 3 (RFE 0: -22) and VGA 4: -30 dBm. }
  FillChar(Buffer, SizeOf(Buffer), 0);
  PutWord(@Buffer[0], 0, 60 or (4 shl 16) or (1 shl 26) or (1 shl 27) or (4 shl 20));
  PutWord(@Buffer[0], 3, 2);
  PutWord(@Buffer[ReceiveDescriptorBytes], 3, (4 shl 8) or (3 shl 13));
  Check(QueryReceiveDescriptor(@Buffer[0], 0, Status), 'rtw88: a CCK frame''s RX descriptor');
  Check(not Status.Decrypted, 'rtw88: SWDEC: not decrypted by the hardware');
  Check((Status.RxPower = -30) and (Status.Bandwidth = 0), 'rtw88: page 0: LNA gain - 2 x VGA');
  { db_invert_table[8][5] is 1000000 in Linux, so -30 dBm reads as RSSI 60. }
  Check(Status.Rssi = 60, 'rtw88: RSSI of -30 dBm is 60, as Linux''s table has it');
  Check((RfPowerToRssi(-40) = 60) and (RfPowerToRssi(-55) = 45) and (RfPowerToRssi(0) = 96) and
    (RfPowerToRssi(-100) = 1), 'rtw88: rtw_phy_rf_power_2_rssi');
  PutWord(@Buffer[0], 0, 60 or (2 shl 16) or (1 shl 26));
  Check(not QueryReceiveDescriptor(@Buffer[0], 0, Status), 'rtw88: a driver info size other than 4 is refused');
  PutWord(@Buffer[0], 0, 4 or (1 shl 26) or (4 shl 16));
  Check(not QueryReceiveDescriptor(@Buffer[0], 0, Status), 'rtw88: a frame of only the FCS is refused');
  PutWord(@Buffer[0], 0, 16);
  PutWord(@Buffer[0], 2, 1 shl 28);
  Check(QueryReceiveDescriptor(@Buffer[0], 0, Status) and Status.IsC2h, 'rtw88: a C2H packet');
end;

var
  Written: array[0..15] of LongWord;
  WrittenCount: Integer;

procedure RecordPair(Context: Pointer; Address, Data: LongWord);
begin
  if WrittenCount <= High(Written) then
    Written[WrittenCount] := Data;
  Inc(WrittenCount);
end;

procedure TestPhyTables;
const
  { if RFE 2 (PCIe) / elif RFE 0 / else / endif, as rtw8821c_table.c
    writes its branches. }
  Table: array[0..17] of LongWord = (
    $80000102, 0, $40000000, 0, $00000800, 1,
    $90000000, 0, $40000000, 0, $00000800, 2,
    $A0000000, 0, $00000800, 3,
    $B0000000, 0);
  Tail: array[0..1] of LongWord = ($00000804, 4);
var
  Whole: array[0..19] of LongWord;
begin
  Move(Table, Whole, SizeOf(Table));
  Move(Tail, Whole[18], SizeOf(Tail));
  Check(MakePhyCondition(0, 0, 2) = $0F04F102, 'rtw88: the driver''s condition (cut 15, package 15, PCIe, RFE 2)');
  WrittenCount := 0;
  Check(WalkPhyTable(@Whole[0], 10, MakePhyCondition(0, 0, 2), @RecordPair, nil) = 2, 'rtw88: RFE 2 takes the if');
  Check((Written[0] = 1) and (Written[1] = 4), 'rtw88: the if branch, then the common pair');
  WrittenCount := 0;
  WalkPhyTable(@Whole[0], 10, MakePhyCondition(0, 0, 0), @RecordPair, nil);
  Check((WrittenCount = 2) and (Written[0] = 2), 'rtw88: RFE 0 takes the elif');
  WrittenCount := 0;
  WalkPhyTable(@Whole[0], 10, MakePhyCondition(0, 0, 6), @RecordPair, nil);
  Check((WrittenCount = 2) and (Written[0] = 3), 'rtw88: RFE 6 takes the else');
  Check(not ConditionMatches($02000102, MakePhyCondition(1, 0, 2)),
    'rtw88: a cut in the table must be the chip''s');
end;

procedure TestRates;
const
  { HT capabilities: SGI 20, A-MPDU 0x17, MCS 0-7. }
  HtElement: array[0..27] of Byte = (45, 26, $20, $00, $17, $FF, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0);
var
  Peer: TPeerCapabilities;
  Rates: TRateAdaptation;
begin
  ParsePeerCapabilities(@HtElement[0], SizeOf(HtElement), False, Peer);
  Check(Peer.HasHt and not Peer.HasVht and (Peer.HtReceiveMask[0] = $FF) and ((Peer.HtCapability and $20) <> 0),
    'rtw88: an access point''s HT capabilities');
  SelectRates(Peer, 0, $FFF, 0, 1, 0, Rates);
  Check(Rates.Mask = $FF015, 'rtw88: 2.4 GHz HT 1SS mask: MCS 0-7, CCK 1M/5.5M, OFDM 6M (RA_MASK_*_IN_HT)');
  Check((Rates.RateId = 3) and Rates.ShortGi and (Rates.Bandwidth = 0) and (Rates.DataRate = $13),
    'rtw88: RATEID_BGN_20M_1SS, short GI, data at MCS 7');
  SelectRates(Peer, 0, $FFF, 0, 1, 2, Rates);
  Check(Rates.Mask = $FE000, 'rtw88: RSSI level 2 drops the lowest rates (0xffffffffffffefe0)');
  FillChar(Peer, SizeOf(Peer), 0);
  SelectRates(Peer, 0, $F, 0, 1, 0, Rates);
  Check((Rates.RateId = 8) and (Rates.Mask = $F) and (Rates.DataRate = 3), 'rtw88: an 11b access point (RATEID_B_20M, 11M)');
  Check((DescriptorRateBitrate(3, 0, False) = 110) and (DescriptorRateBitrate($13, 0, False) = 650) and
    (DescriptorRateBitrate($13, 0, True) = 722) and (DescriptorRateBitrate($35, 2, True) = 4333),
    'rtw88: bit rates of 11M, MCS 7 (long and short GI), VHT 1SS MCS 9 at 80 MHz');
end;

procedure TestRealtekAc(const Folder: string);
begin
  TestEfuse;
  TestFirmware(Folder);
  TestTransmitDescriptor;
  TestReceiveDescriptor;
  TestPhyTables;
  TestRates;
end;

end.
