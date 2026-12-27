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

unit WirelessTest.Atheros;

{ The ath10k driver's pure parts against Linux's values: the copy
  engine tables ath10k_pci_init_config writes, the firmware and board
  files (linux-firmware's, when present), the board name and SMBIOS
  variant, the regulatory domain, WMI TLV commands, the WMM defaults,
  the channel modes, and the receive header lengths. }

{$mode objfpc}{$H+}

interface

procedure TestAtheros(const Folder: string);

implementation

uses
  SysUtils,
  Classes,
  TestChecks,
  Wireless.Definitions,
  AtherosWireless.CopyEngine,
  AtherosWireless.Registers,
  AtherosWireless.BmiMessages,
  AtherosWireless.FirmwareFile,
  AtherosWireless.Regulatory,
  AtherosWireless.WmiConstants,
  AtherosWireless.WmiCommands,
  AtherosWireless.WmiPeerCommands,
  AtherosWireless.Capabilities,
  AtherosWireless.ReceiveDescriptors,
  WirelessTest.AtherosRules,
  WirelessTest.AtherosLayouts,
  WirelessTest.AtherosHtc,
  WirelessTest.AtherosAudit,
  WirelessTest.AtherosJoin;

function LoadFile(const Path: string; out Data: TBytes): Boolean;
var
  Stream: TFileStream;
begin
  Data := nil;
  Result := FileExists(Path);
  if not Result then
    Exit;
  Stream := TFileStream.Create(Path, fmOpenRead);
  try
    SetLength(Data, Stream.Size);
    if Stream.Size > 0 then
      Stream.ReadBuffer(Data[0], Stream.Size);
  finally
    Stream.Free;
  end;
end;

procedure TestCopyEngineTables;
var
  Data: array[0..ServiceMapBytes - 1] of Byte;
  Uplink, Downlink: Byte;
begin
  { pci_target_ce_config_wlan's first seven, CE 5 as
    ath10k_pci_override_ce_config makes it (out, 2048 bytes). }
  BuildTargetPipeConfiguration(@Data[0]);
  CheckBytes(@Data[0], TargetPipeConfigurationBytes,
    '000000000200000020000000000100000000000000000000' +
    '010000000100000020000000000800000000000000000000' +
    '020000000100000040000000000800000000000000000000' +
    '030000000200000020000000000800000000000000000000' +
    '040000000200000000010000000100000000000000000000' +
    '050000000200000020000000000800000000000000000000' +
    '060000000300000020000000001000000000000000000000', 'ath10k target CE configuration');
  BuildServiceMap(@Data[0]);
  CheckBytes(@Data[0], 12 * 4, '040100000200000003000000040100000100000002000000' +
    '020100000200000003000000020100000100000002000000', 'ath10k service map (voice, background)');
  CheckBytes(@Data[15 * 12], 24, '000300000100000001000000000000000000000000000000',
    'ath10k service map: HTT in on pipe 1 (override), then the end');
  Check(MapServiceToPipe($0100, Uplink, Downlink) and (Uplink = 3) and (Downlink = 2), 'ath10k WMI control: pipes 3/2');
  Check(MapServiceToPipe($0300, Uplink, Downlink) and (Uplink = 4) and (Downlink = 1), 'ath10k HTT data: pipes 4/1');
  Check(MapServiceToPipe($0001, Uplink, Downlink) and (Uplink = 0) and (Downlink = 1), 'ath10k HTC control: pipes 0/1');
end;

{ BMI_GET_TARGET_INFO's answer (bmi_resp.get_target_info: le32 len,
  version, type; the type made up) and the hw_params entry it selects. }
procedure TestTargetInformation;
const
  Hw11: array[0..11] of Byte = ($0C, 0, 0, 0, $01, $00, $02, $05, $07, 0, 0, 0);
  Hw10: array[0..11] of Byte = ($0C, 0, 0, 0, $00, $00, $02, $05, $07, 0, 0, 0);
var
  Version, TargetType: LongWord;
  Chip: PAtherosChip;
begin
  Check(DecodeBmiTargetInformation(@Hw11[0], SizeOf(Hw11), Version, TargetType) and (Version = $05020001) and
    (TargetType = 7), 'ath10k target info: the version after the length word');
  Chip := FindAtherosChip(Qca9377DeviceId, Version);
  Check((Chip <> nil) and (StrPas(Chip^.Name) = 'qca9377 hw1.1') and (StrPas(Chip^.Directory) = 'ath10k/QCA9377/hw1.0')
    and Chip^.EnablesPll and Chip^.DiagDownload and (Chip^.TargetCpuFrequency = 176000000),
    'ath10k QCA9377 hw1.1 from target version 0x05020001');
  Check(not DecodeBmiTargetInformation(@Hw11[0], 8, Version, TargetType),
    'ath10k target info: an answer shorter than 12 bytes refused');
  Check(DecodeBmiTargetInformation(@Hw10[0], SizeOf(Hw10), Version, TargetType), 'ath10k target info hw1.0');
  Chip := FindAtherosChip(Qca9377DeviceId, Version);
  Check((Chip <> nil) and (StrPas(Chip^.Name) = 'qca9377 hw1.0') and not Chip^.EnablesPll and not Chip^.DiagDownload,
    'ath10k QCA9377 hw1.0 from target version 0x05020000');
  { The length word itself is no version (it was read as one). }
  Check(FindAtherosChip(Qca9377DeviceId, $0000000C) = nil, 'ath10k: version 0xC matches no chip');
  Check(AtherosChipSupported(Qca9377DeviceId, $003821FF) and (AtherosIramBanks(Qca9377DeviceId, $003821FF) = 9),
    'ath10k QCA9377 chip id 0x003821ff (revision 1): supported, 9 IRAM banks');
end;

procedure TestFirmware(const Folder, Path, Version: string; Feature: Integer; ExpectMfp: Boolean);
var
  Data: TBytes;
  Firmware: TAtherosFirmwareFile;
begin
  if not LoadFile(Folder + '/ath10k/' + Path, Data) then
  begin
    WriteLn('skip ath10k ', Path, ' (not in ', Folder, ')');
    Exit;
  end;
  Check(ParseAtherosFirmware(@Data[0], Length(Data), Firmware) = FirmwareOk, 'ath10k ' + Path + ' parses');
  Check(StrPas(@Firmware.Version[0]) = Version, 'ath10k ' + Path + ' version ' + Version);
  { No HTT op version (hw2.1's firmware-5): ath10k_core_init_firmware_features
    takes TLV for a TLV WMI. }
  Check((Firmware.WmiOpVersion = WmiOpVersionTlv) and (Firmware.HttOpVersion in [HttOpVersionUnset, HttOpVersionTlv]),
    'ath10k ' + Path + ' is TLV (wmi op 4, htt op 3 or unset)');
  Check((Firmware.Image <> nil) and (Firmware.ImageLength > 400000) and (Firmware.Otp <> nil) and
    (Firmware.OtpLength > 20000), 'ath10k ' + Path + ' has its image and OTP');
  Check(HasFeature(Firmware, Feature), 'ath10k ' + Path + ' feature ' + IntToStr(Feature));
  Check(HasFeature(Firmware, FeatureManagementFrameProtection) = ExpectMfp, 'ath10k ' + Path + ' MFP (WPA3) ' +
    BoolToStr(ExpectMfp, True));
end;

function ReadWord(const Message: array of Byte; Offset: Integer): LongWord;
begin
  Result := LongWord(Message[Offset]) or (LongWord(Message[Offset + 1]) shl 8) or
    (LongWord(Message[Offset + 2]) shl 16) or (LongWord(Message[Offset + 3]) shl 24);
end;

{ The messages of ath10k_bmi_fast_download for Length bytes of Data:
  their count, whether each is well formed (the stream start at Address
  first, then LZ_DATA of whole words of at most BMI_MAX_DATA_SIZE bytes,
  the stream start at 0 last) and the payload they carry. }
function CheckFastDownload(Data: PByte; Length, Address: LongWord; out Payload: TBytes; out Count: Integer): Boolean;
var
  Download: TFastDownload;
  Message: array[0..BmiMessageCapacity - 1] of Byte;
  MessageLength, DataLength: LongWord;
  Last: LongWord;
begin
  Result := True;
  Payload := nil;
  Count := 0;
  Last := $FFFFFFFF;
  StartFastDownload(Download, Address, Data, Length);
  repeat
    FillChar(Message, SizeOf(Message), $AA);
    MessageLength := NextFastDownloadMessage(Download, @Message[0]);
    if MessageLength = 0 then
      Break;
    Inc(Count);
    if MessageLength > BmiMaximumDataSize then
      Exit(False);
    if Count = 1 then
    begin
      if (MessageLength <> 8) or (ReadWord(Message, 0) <> BmiCommandLzStreamStart) or (ReadWord(Message, 4) <> Address) then
        Exit(False);
      Continue;
    end;
    Last := ReadWord(Message, 0);
    if Last = BmiCommandLzStreamStart then
    begin
      if (MessageLength <> 8) or (ReadWord(Message, 4) <> 0) then
        Exit(False);
      Continue;
    end;
    DataLength := ReadWord(Message, 4);
    if (Last <> BmiCommandLzData) or (DataLength + 8 <> MessageLength) or ((DataLength and 3) <> 0) or (DataLength = 0) then
      Exit(False);
    SetLength(Payload, System.Length(Payload) + Integer(DataLength));
    Move(Message[8], Payload[System.Length(Payload) - Integer(DataLength)], DataLength);
  until Count > 100000;
  Result := Last = BmiCommandLzStreamStart;
end;

{ Each command's id as bmi.h's enum bmi_cmd_id has it, and its words
  (the routines once sent their own result, 0, as the id). }
procedure TestBmiCommands;
var
  Message: array[0..BmiMessageCapacity - 1] of Byte;
begin
  Check((BuildDoneMessage(@Message[0]) = 4) and (ReadWord(Message, 0) = 1), 'BMI_DONE is 1, 4 bytes');
  Check((BuildReadMemoryMessage(@Message[0], $1234, 16) = 12) and (ReadWord(Message, 0) = 2) and
    (ReadWord(Message, 4) = $1234) and (ReadWord(Message, 8) = 16), 'BMI_READ_MEMORY is 2: address, length');
  Check((BuildWriteMemoryHeader(@Message[0], $1234, 8) = 12) and (ReadWord(Message, 0) = 3) and
    (ReadWord(Message, 4) = $1234) and (ReadWord(Message, 8) = 8), 'BMI_WRITE_MEMORY is 3: address, length, data at 12');
  Check((BuildExecuteMessage(@Message[0], PatchLoadAddress, BmiParameterGetEepromBoardId) = 12) and
    (ReadWord(Message, 0) = 4) and (ReadWord(Message, 4) = $1234) and (ReadWord(Message, 8) = $10),
    'BMI_EXECUTE is 4: address 0x1234, parameter 0x10 (the board id OTP)');
  Check((BuildSetAppStartMessage(@Message[0], $1000) = 8) and (ReadWord(Message, 0) = 5) and
    (ReadWord(Message, 4) = $1000), 'BMI_SET_APP_START is 5: address');
  Check((BuildReadSocRegisterMessage(@Message[0], $80000) = 8) and (ReadWord(Message, 0) = 6) and
    (ReadWord(Message, 4) = $80000), 'BMI_READ_SOC_REGISTER is 6: address');
  Check((BuildWriteSocRegisterMessage(@Message[0], $80000, 7) = 12) and (ReadWord(Message, 0) = 7) and
    (ReadWord(Message, 4) = $80000) and (ReadWord(Message, 8) = 7), 'BMI_WRITE_SOC_REGISTER is 7: address, value');
  Check((BuildGetTargetInfoMessage(@Message[0]) = 4) and (ReadWord(Message, 0) = 8), 'BMI_GET_TARGET_INFO is 8');
end;

procedure TestFastDownload(const Folder: string);
var
  Data, Payload: TBytes;
  Firmware: TAtherosFirmwareFile;
  Count: Integer;
  Synthetic: array[0..10] of Byte;
  Index: Integer;
  Same: Boolean;
begin
  for Index := 0 to High(Synthetic) do
    Synthetic[Index] := Index + 1;
  Check(CheckFastDownload(@Synthetic[0], 8, $1234, Payload, Count) and (Count = 3) and (System.Length(Payload) = 8) and
    (Payload[7] = 8), 'ath10k fast download of 8 bytes: start, one LZ_DATA, start at 0');
  Check(CheckFastDownload(@Synthetic[0], 11, $1234, Payload, Count) and (Count = 4) and
    (System.Length(Payload) = 12) and (Payload[8] = 9) and (Payload[10] = 11) and (Payload[11] = 0),
    'ath10k fast download of 11 bytes: the last 3 in a word padded with a zero');
  if not LoadFile(Folder + '/ath10k/QCA9377/hw1.0/firmware-6.bin', Data) then
  begin
    WriteLn('skip ath10k fast download of the QCA9377 OTP (not in ', Folder, ')');
    Exit;
  end;
  Check(ParseAtherosFirmware(@Data[0], System.Length(Data), Firmware) = FirmwareOk, 'ath10k QCA9377 firmware-6.bin parses');
  { The OTP element of WLAN.TF.2.1-00021-QCARMSWP-1: 24193 bytes, the
    third element after the magic (version, timestamp). }
  Check((Firmware.OtpLength = 24193) and (Firmware.Otp = @Data[68]),
    'ath10k QCA9377 OTP image: 24193 bytes at offset 68 of firmware-6.bin');
  Check(CheckFastDownload(Firmware.Otp, Firmware.OtpLength, PatchLoadAddress, Payload, Count),
    'ath10k fast download of the QCA9377 OTP: well formed');
  { 1 start, 98 LZ_DATA for the 24192-byte head (97 of 248 bytes, one
    of 136), 1 for the trailer word, 1 start at 0. }
  Check(Count = 101, 'ath10k fast download of the QCA9377 OTP: 101 messages (' + IntToStr(Count) + ')');
  Same := System.Length(Payload) = 24196;
  if Same then
  begin
    Same := CompareByte(Payload[0], Firmware.Otp^, Firmware.OtpLength) = 0;
    for Index := Integer(Firmware.OtpLength) to 24195 do
      Same := Same and (Payload[Index] = 0);
  end;
  Check(Same, 'ath10k fast download of the QCA9377 OTP carries the image, then 3 zero bytes');
end;

procedure TestBoardFiles(const Folder: string);
var
  Data: TBytes;
  Identity: TAtherosBoardIdentity;
  Name: array[0..BoardNameCapacity - 1] of Char;
  Board: PByte;
  BoardLength: LongWord;
begin
  FillChar(Identity, SizeOf(Identity), 0);
  Identity.Vendor := $168C;
  Identity.Device := $0042;
  Identity.SubsystemVendor := $168C;
  Identity.SubsystemDevice := $334F;
  BuildAtherosBoardName(Identity, False, @Name[0], SizeOf(Name));
  Check(StrPas(@Name[0]) = 'bus=pci,vendor=168c,device=0042,subsystem-vendor=168c,subsystem-device=334f',
    'ath10k board name from PCI ids');
  Identity.Variant := 'TEST';
  BuildAtherosBoardName(Identity, True, @Name[0], SizeOf(Name));
  Check(StrPas(@Name[0]) = 'bus=pci,vendor=168c,device=0042,subsystem-vendor=168c,subsystem-device=334f,variant=TEST',
    'ath10k board name with the variant');
  Identity.BmiIdsValid := True;
  Identity.BmiChipId := 0;
  Identity.BmiBoardId := 7;
  Identity.Variant[0] := #0;
  BuildAtherosBoardName(Identity, False, @Name[0], SizeOf(Name));
  Check(StrPas(@Name[0]) = 'bus=pci,bmi-chip-id=0,bmi-board-id=7', 'ath10k board name from the OTP ids');
  if not LoadFile(Folder + '/ath10k/QCA9377/hw1.0/board-2.bin', Data) then
  begin
    WriteLn('skip ath10k board-2.bin (not in ', Folder, ')');
    Exit;
  end;
  Check(FindAtherosBoardData(@Data[0], Length(Data),
    'bus=pci,vendor=168c,device=0042,subsystem-vendor=168c,subsystem-device=334f', Board, BoardLength) = FirmwareOk,
    'ath10k QCA9377 board-2.bin has 168c:334f');
  Check(BoardLength = 8124, 'ath10k QCA9377 board data 8124 bytes');
  { The Acer Spin SP111-31's module (11ad:08a6): the name the board file
    is looked up by when the OTP has no board id. }
  Check((FindAtherosBoardData(@Data[0], Length(Data),
    'bus=pci,vendor=168c,device=0042,subsystem-vendor=11ad,subsystem-device=08a6', Board, BoardLength) = FirmwareOk) and
    (BoardLength = 8124), 'ath10k QCA9377 board-2.bin has 11ad:08a6, 8124 bytes');
  Check(FindAtherosBoardData(@Data[0], Length(Data), 'bus=pci,vendor=168c,device=0042,subsystem-vendor=ffff,' +
    'subsystem-device=ffff', Board, BoardLength) <> FirmwareOk, 'ath10k QCA9377 board-2.bin: unknown board refused');
end;

procedure TestSmbiosVariant;
const
  { A type 0 structure, ath10k's type 0xF8 (length 9, enabled at 8,
    "BDF_TEST"), the end. }
  Table: array[0..37] of Byte = ($00, $04, $00, $00, $00, $00,
    $F8, $09, $01, $00, $00, $00, $00, $00, $01, Ord('B'), Ord('D'), Ord('F'), Ord('_'), Ord('T'), Ord('E'),
    Ord('S'), Ord('T'), $00, $00,
    $7F, $04, $02, $00, $00, $00, $00, $00, $00, $00, $00, $00, $00);
  Short: array[0..20] of Byte = ($F8, $09, $01, $00, $00, $00, $00, $00, $01, Ord('B'), Ord('D'), Ord('F'), $00,
    $00, $7F, $04, $02, $00, $00, $00, $00);
var
  Variant: array[0..BoardVariantCapacity - 1] of Char;
begin
  Check(FindAtherosBoardVariant(@Table[0], 31, @Variant[0], SizeOf(Variant)) and (StrPas(@Variant[0]) = 'TEST'),
    'ath10k SMBIOS 0xF8 variant TEST');
  { Enabled, but its string is "BDF" without the underscore of
    ATH10K_SMBIOS_BDF_EXT_MAGIC: "bdf variant magic does not match". }
  Check(not FindAtherosBoardVariant(@Short[0], SizeOf(Short), @Variant[0], SizeOf(Variant)) and (Variant[0] = #0),
    'ath10k SMBIOS 0xF8 "BDF": no variant');
end;

procedure TestRegulatory;
var
  Regulatory: TAtherosRegulatory;
begin
  Check(InitializeAtherosRegulatory($6C, Regulatory) and IsAtherosWorldDomain(Regulatory), 'ath10k 0x6C is a world domain');
  Check(InitializeAtherosRegulatory($8000 or 840, Regulatory) and not IsAtherosWorldDomain(Regulatory) and
    (Regulatory.Alpha2[0] = 'U') and (Regulatory.Alpha2[1] = 'S') and (Regulatory.Pair.Domain = $3A) and
    (Regulatory.Pair.Control2Ghz = $10) and (Regulatory.Pair.Control5Ghz = $10), 'ath10k country 840: US, FCC3_FCCA');
  Check(FindAtherosCountryByName('D', 'E') = 276, 'ath10k DE is country 276');
end;

procedure TestWmiCommands;
var
  Buffer: array[0..255] of Byte;
  Count: Integer;
begin
  Count := BuildPdevSetParameter(@Buffer[0], PdevRfkillEnable, RfkillEnableRadioOff);
  CheckBytes(@Buffer[0], Count, '0C005200' + '00000000' + '2E000000' + '01000000', 'ath10k pdev rfkill_enable off');
  Count := BuildPdevSetParameter(@Buffer[0], PdevHardwareRfkillConfig, RfkillConfiguration);
  CheckBytes(@Buffer[0], Count, '0C005200' + '00000000' + '31000000' + '50000000', 'ath10k pdev hw_rfkill_config');
  Count := BuildStopScan(@Buffer[0], 1, 0, 0);
  CheckBytes(@Buffer[0], Count, '10004E00' + '01A00000' + '00A00000' + '00000000' + '00000000',
    'ath10k stop scan (requestor and scan id prefixes)');
  Count := BuildPdevSetQuietMode(@Buffer[0], 100, 0, 10, 0);
  CheckBytes(@Buffer[0], Count, '14005500' + '00000000' + '64000000' + '00000000' + '0A000000' + '00000000',
    'ath10k pdev quiet mode off (thermal)');
  Check((WmiPdevSetQuietModeCommand = $400A) and (WmiRfkillStateChangeEvent = $1E004), 'ath10k quiet mode and rfkill ids');
end;

procedure TestWmmDefaults;
var
  Parameters: TWmiWmmAccessCategory;
begin
  { ieee80211_set_wmm_default with QoS: VO, VI, BE, BK. }
  DefaultWmmParameters(0, True, False, Parameters);
  Check((Parameters.ContentionWindowMinimum = 3) and (Parameters.ContentionWindowMaximum = 7) and
    (Parameters.Aifs = 2) and (Parameters.Txop = 47), 'ath10k WMM default voice 3/7/2/47');
  DefaultWmmParameters(1, True, False, Parameters);
  Check((Parameters.ContentionWindowMinimum = 7) and (Parameters.ContentionWindowMaximum = 15) and
    (Parameters.Aifs = 2) and (Parameters.Txop = 94), 'ath10k WMM default video 7/15/2/94');
  DefaultWmmParameters(2, True, False, Parameters);
  Check((Parameters.ContentionWindowMinimum = 15) and (Parameters.ContentionWindowMaximum = 1023) and
    (Parameters.Aifs = 3) and (Parameters.Txop = 0), 'ath10k WMM default best effort 15/1023/3/0');
  DefaultWmmParameters(3, True, False, Parameters);
  Check((Parameters.Aifs = 7) and (Parameters.ContentionWindowMinimum = 15), 'ath10k WMM default background aifs 7');
  DefaultWmmParameters(0, True, True, Parameters);
  Check((Parameters.ContentionWindowMinimum = 7) and (Parameters.ContentionWindowMaximum = 15) and
    (Parameters.Txop = 102), 'ath10k WMM default voice on 11b 7/15/102');
  DefaultWmmParameters(2, False, False, Parameters);
  Check((Parameters.Aifs = 2) and (Parameters.ContentionWindowMinimum = 15) and
    (Parameters.ContentionWindowMaximum = 1023) and (Parameters.Txop = 0), 'ath10k WMM without QoS 15/1023/2/0');
end;

procedure TestModesAndHeaders;
const
  QosData: array[0..1] of Byte = ($88, $01);
  Data: array[0..1] of Byte = ($08, $01);
  FourAddressQos: array[0..1] of Byte = ($88, $03);
begin
  Check(ChannelPhyMode(Band24Gigahertz, 0, False) = Mode11G, 'ath10k 2.4 GHz without HT: 11G');
  Check(ChannelPhyMode(Band24Gigahertz, 0, True) = Mode11B, 'ath10k 2.4 GHz without OFDM: 11B');
  Check(ChannelPhyMode(Band24Gigahertz, 20, False) = Mode11NgHt20, 'ath10k 2.4 GHz HT20');
  Check(ChannelPhyMode(Band24Gigahertz, 40, False) = Mode11NgHt40, 'ath10k 2.4 GHz HT40');
  Check(ChannelPhyMode(Band5Gigahertz, 0, False) = Mode11A, 'ath10k 5 GHz without HT: 11A');
  Check(ChannelPhyMode(Band5Gigahertz, 20, False) = Mode11NaHt20, 'ath10k 5 GHz HT20');
  Check(ChannelPhyMode(Band5Gigahertz, 40, False) = Mode11NaHt40, 'ath10k 5 GHz HT40');
  Check(ChannelPhyMode(Band5Gigahertz, 80, False) = Mode11AcVht80, 'ath10k 5 GHz VHT80');
  Check(Ieee80211HeaderLength(@Data[0]) = 24, 'ath10k data header 24');
  Check(Ieee80211HeaderLength(@QosData[0]) = 26, 'ath10k QoS data header 26');
  Check(Ieee80211HeaderLength(@FourAddressQos[0]) = 32, 'ath10k four-address QoS header 32');
  Check((CryptoParameterLength(EncryptCcmp) = 8) and (CryptoMicLength(EncryptCcmp) = 8) and
    (CryptoIcvLength(EncryptCcmp) = 0), 'ath10k CCMP 8/8/0');
  Check((CryptoParameterLength(EncryptTkip) = 8) and (CryptoIcvLength(EncryptTkip) = 4), 'ath10k TKIP 8, ICV 4');
end;

procedure TestAtheros(const Folder: string);
begin
  TestCopyEngineTables;
  TestTargetInformation;
  TestFirmware(Folder, 'QCA9377/hw1.0/firmware-6.bin', 'WLAN.TF.2.1-00021-QCARMSWP-1', FeatureIgnoreOtpResult, False);
  TestFirmware(Folder, 'QCA6174/hw3.0/firmware-6.bin', 'WLAN.RM.4.4.1-00309-', FeatureIgnoreOtpResult, True);
  TestFirmware(Folder, 'QCA6174/hw2.1/firmware-5.bin', 'SW_RM.1.1.1-00157-QCARMSWPZ-1', FeatureIgnoreOtpResult, False);
  TestBoardFiles(Folder);
  TestBmiCommands;
  TestFastDownload(Folder);
  TestSmbiosVariant;
  TestRegulatory;
  TestWmiCommands;
  TestWmmDefaults;
  TestModesAndHeaders;
  TestAtherosRules;
  TestAtherosLayouts;
  TestAtherosHtc;
  TestAtherosAudit;
  TestAtherosJoin;
end;

end.
