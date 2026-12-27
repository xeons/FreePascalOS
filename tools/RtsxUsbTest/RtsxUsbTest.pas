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
  Host test of the pure parts of the Realtek USB card reader driver
  (make rtsx-usb-test; Drivers.RtsxUsb.Commands, values from Linux's
  rtsx_usb.c, rtsx_usb_sdmmc.c and rtsx_usb_ms.c): the command buffer's
  encoding, the endpoint 0 register request, the card status word, the
  SSC clock settings, the pull control tables, SD response parsing and
  the tuning's phase choice; and the mmc core's UHS-I switch function
  (Drivers.Mmc.SdSwitch: CMD6's argument and status, the bus speed and
  current limit choice, the SCR, as Linux's sd.c and sd_ops.c) and the
  Memory Stick protocol (Drivers.Memstick.Protocol: the register window,
  the identity match, the parameter register, the attribute table and
  the system and device information, as memstick.c and mspro_block.c);
  and the SDHCI driver's supply voltage (Drivers.Sdhci.Registers:
  ocr_avail from the capabilities and sdhci_get_vdd_value, as sdhci.c).

  Prints every failed check and exits with 1 if there was one.
}
program RtsxUsbTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Drivers.RtsxUsb.Registers,
  Drivers.RtsxUsb.Commands,
  Drivers.Mmc.SdSwitch,
  Drivers.Memstick.Protocol,
  Drivers.Sdhci.Registers;

var
  Failures: Integer = 0;
  Checks: Integer = 0;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('FAIL: ', What);
  end;
end;

procedure TestCommandBuffer;
var
  Buffer: TRtsxCommandBuffer;
  Length: LongWord;
  Index: Integer;
begin
  InitializeCommands(Buffer);
  Check((Buffer.Bytes[0] = Ord('R')) and (Buffer.Bytes[1] = Ord('T')) and (Buffer.Bytes[2] = Ord('C')) and
    (Buffer.Bytes[3] = Ord('R')), 'header tag RTCR');
  Check(Buffer.Bytes[OffsetPacketType] = PacketBatch, 'batch packet type');
  AddCommand(Buffer, CommandWrite, RegisterSdCmd0, $FF, $51);
  AddCommand(Buffer, CommandCheck, RegisterSdTransfer, SdTransferEnd, SdTransferEnd);
  AddCommand(Buffer, CommandRead, RegisterCardExist, 0, 0);
  Check((Buffer.Bytes[8] = $7D) and (Buffer.Bytes[9] = $A9) and (Buffer.Bytes[10] = $FF) and (Buffer.Bytes[11] = $51),
    'write command FDA9');
  Check((Buffer.Bytes[12] = $BD) and (Buffer.Bytes[13] = $B3) and (Buffer.Bytes[14] = $40) and (Buffer.Bytes[15] = $40),
    'check command FDB3');
  Check((Buffer.Bytes[16] = $3D) and (Buffer.Bytes[17] = $6F) and (Buffer.Bytes[18] = 0), 'read command FD6F');
  Length := FinishCommands(Buffer, ModeCommandsResponse);
  Check(Length = 20, 'three commands are 20 bytes');
  Check((Buffer.Bytes[OffsetCountHigh] = 0) and (Buffer.Bytes[OffsetCountLow] = 3), 'command count');
  Check(Buffer.Bytes[OffsetStageFlag] = StageResponse, 'stage flag MODE_CR');
  InitializeCommands(Buffer);
  for Index := 1 to 300 do
    AddCommand(Buffer, CommandWrite, RegisterSdCfg1, $FF, Byte(Index));
  Check(Buffer.Count = 254, 'at most (1024 - 8) / 4 commands');
  Length := FinishCommands(Buffer, ModeCommands);
  Check(Length = 1024, 'a full buffer is 1024 bytes');
  Check((Buffer.Bytes[OffsetCountHigh] = 0) and (Buffer.Bytes[OffsetCountLow] = 254), 'full count');
  Check((ModeCommandsDataInResponse = 3) and (ModeCommandsDataOutResponse = 5), 'MODE_CDIR and MODE_CDOR');
end;

procedure TestSequences;
var
  Buffer: TRtsxCommandBuffer;
begin
  SetSequenceHeader(Buffer, PingPongBuffer2, 512, PacketSequenceWrite);
  Check((Buffer.Bytes[4] = 2) and (Buffer.Bytes[5] = 2) and (Buffer.Bytes[6] = 0) and (Buffer.Bytes[7] = 0) and
    (Buffer.Bytes[8] = $FA) and (Buffer.Bytes[9] = $00), 'sequential write header');
  SetSequenceHeader(Buffer, PingPongBuffer2, 64, PacketSequenceRead);
  Check((Buffer.Bytes[4] = 1) and (Buffer.Bytes[6] = 64) and (Buffer.Bytes[7] = StageResponse),
    'sequential read header');
  Check(SequenceWriteBytes(512) = 524, 'sequential write of 512 bytes');
  Check(SequenceWriteBytes(7) = 20, 'sequential write rounded to four');
  Check((ResponseBytes(1) = 4) and (ResponseBytes(5) = 8) and (ResponseBytes(18) = 20), 'response lengths');
end;

procedure TestEndpointZero;
begin
  Check(Ep0RegisterValue($FDB6, Ep0ReadRegister) = $B6FD, 'endpoint 0 read value');
  Check(Ep0RegisterValue($0123, Ep0WriteRegister) = $23C1, 'endpoint 0 write value carries the operation');
  Check(Ep0WriteIndex($03, $02) = $0203, 'endpoint 0 index: mask, value');
end;

procedure TestCardStatus;
begin
  Check(DecodeCardStatus($04, 0) = StatusSdCard, 'SD card');
  Check(DecodeCardStatus($24, 0) = StatusSdCard or StatusSdWriteProtect, 'SD card write protected');
  Check(DecodeCardStatus($08, 0) = StatusMsCard, 'Memory Stick');
  Check(DecodeCardStatus(0, $83) = $30, 'over current now and ever');
end;

procedure CheckClock(Hertz: LongWord; Depth: Byte; Initial, Double: Boolean; Mhz: LongWord; N, Divider, Mcu,
  Ssc, SdDivider: Byte; const What: string);
var
  Settings: TSscClockSettings;
begin
  Check(ComputeSscClock(Hertz, Depth, Initial, Double, Settings), What + ' valid');
  Check(Settings.InternalMegahertz = Mhz, What + ' internal MHz');
  Check(Settings.DivN = N, What + ' n ' + IntToStr(Settings.DivN));
  Check(Settings.Divider = Divider, What + ' divider ' + IntToStr(Settings.Divider));
  Check(Settings.McuCount = Mcu, What + ' mcu count ' + IntToStr(Settings.McuCount));
  Check(Settings.SscDepth = Ssc, What + ' ssc depth ' + IntToStr(Settings.SscDepth));
  Check(Settings.SdClockDivider = SdDivider, What + ' SD_CFG1 divider');
end;

procedure TestClock;
var
  Settings: TSscClockSettings;
begin
  CheckClock(400000, SscDepth512K, True, True, 30, 118, 2, 5, SscDepth2M, SdClockDivide128, 'initial 400 kHz');
  CheckClock(50000000, SscDepth512K, False, True, 100, 98, 0, 3, SscDepth1M, SdClockDivide0, 'SD 50 MHz');
  CheckClock(25000000, SscDepth512K, False, True, 50, 98, 1, 4, SscDepth1M, SdClockDivide0, 'SD 25 MHz');
  CheckClock(100000000, SscDepth2M, False, False, 100, 98, 0, 3, SscDepth2M, SdClockDivide0, 'SDR50 100 MHz');
  CheckClock(39000000, SscDepth1M, False, True, 78, 76, 0, 3, SscDepth2M, SdClockDivide0, 'MS parallel 39 MHz');
  CheckClock(19000000, SscDepth512K, False, True, 38, 74, 1, 4, SscDepth1M, SdClockDivide0, 'MS serial 19 MHz');
  CheckClock(10000000, SscDepth512K, False, True, 20, 78, 2, 6, SscDepth2M, SdClockDivide0, 'SD 10 MHz');
  Check(not ComputeSscClock(208000000, SscDepth2M, False, True, Settings), '416 MHz SSC refused');
  Check(not ComputeSscClock(2000000, SscDepth2M, False, False, Settings), '2 MHz refused');
  Check((DoubleSscDepth(3) = 2) and (DoubleSscDepth(1) = 1), 'double_ssc_depth');
  Check((ReviseSscDepth(3, 0) = 3) and (ReviseSscDepth(3, 2) = 2) and (ReviseSscDepth(1, 2) = SscDepth2M),
    'revise_ssc_depth');
end;

function TableIs(const Table: TPullControlTable; A, B, C, D, E, F: Byte): Boolean;
begin
  Result := (Table[0] = A) and (Table[1] = B) and (Table[2] = C) and (Table[3] = D) and (Table[4] = E) and
    (Table[5] = F);
end;

procedure TestPullControl;
begin
  Check(TableIs(SdPullControl(PackageLqfp48, True), $AA, $AA, $A9, $55, $55, $A5), 'SD on, LQFP48');
  Check(TableIs(SdPullControl(PackageQfn24, True), $A5, $9A, $A5, $9A, $65, $5A), 'SD on, QFN24');
  Check(TableIs(SdPullControl(PackageLqfp48, False), $55, $55, $95, $55, $55, $A5), 'SD off, LQFP48');
  Check(TableIs(SdPullControl(PackageQfn24, False), $65, $55, $95, $55, $56, $59), 'SD off, QFN24');
  Check(TableIs(MsPullControl(PackageLqfp48, True), $55, $55, $95, $55, $55, $A5), 'MS on, LQFP48');
  Check(TableIs(MsPullControl(PackageQfn24, True), $65, $55, $95, $55, $55, $59), 'MS on, QFN24');
  Check(TableIs(MsPullControl(PackageLqfp48, False), $55, $55, $95, $55, $55, $A5), 'MS off, LQFP48');
  Check(TableIs(MsPullControl(PackageQfn24, False), $65, $55, $95, $55, $56, $59), 'MS off, QFN24');
end;

procedure TestResponses;
var
  Bytes: array[0..19] of Byte;
  Words: array[0..3] of LongWord;
  Index: Integer;
begin
  Check((SdResponseLength(SdResponseTypeR2) = 18) and (SdResponseLength(SdResponseTypeR1) = 7) and
    (SdResponseLength(SdResponseTypeR0) = 2), 'response lengths per type');
  FillChar(Bytes, SizeOf(Bytes), 0);
  Bytes[0] := SdTransferEnd or SdStateIdle;
  Bytes[1] := $11;
  Bytes[2] := $00; Bytes[3] := $00; Bytes[4] := $09; Bytes[5] := $00;
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR1, Words) = SdResponseOk, 'R1 parsed');
  Check(Words[0] = $00000900, 'R1 card status');
  Bytes[6] := SdCrc7Error;
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR1, Words) = SdResponseCrc7Error, 'R1 CRC7 error');
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR3, Words) = SdResponseOk, 'R3 has no CRC7 check');
  Bytes[6] := 0;
  Bytes[1] := $C0;
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR1, Words) = SdResponseBadStartBits, 'start bits');
  Bytes[0] := SdTransferError;
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR1, Words) = SdResponseTransferError, 'transfer error');
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR0, Words) = SdResponseTransferError, 'R0 transfer error');
  Bytes[0] := SdTransferEnd;
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR0, Words) = SdResponseOk, 'R0');
  { R2: the start byte, bits 127-8 as 01h..0Fh, SD_STAT1. }
  Bytes[1] := $3F;
  for Index := 1 to 15 do
    Bytes[1 + Index] := Index;
  Bytes[17] := 0;
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR2, Words) = SdResponseOk, 'R2 parsed');
  Check(Words[3] = $00010203, 'R2 word 3 ' + IntToHex(Words[3], 8));
  Check(Words[2] = $04050607, 'R2 word 2');
  Check(Words[1] = $08090A0B, 'R2 word 1');
  Check(Words[0] = $0C0D0E0F, 'R2 word 0');
  Bytes[17] := SdCrc7Error;
  Check(ParseSdResponse(@Bytes[0], SdResponseTypeR2, Words) = SdResponseCrc7Error, 'R2 CRC7 at index 16');
end;

procedure TestPhases;
begin
  Check(SearchFinalPhase(0) = NoPhase, 'no phase');
  Check(SearchFinalPhase($FFFF) = 8, 'every phase');
  Check(SearchFinalPhase($00F0) = 6, 'phases 4-7');
  Check(SearchFinalPhase($8001) = 0, 'run across the wrap');
  Check(SearchFinalPhase($0F0E) = 10, 'the longer of two runs');
  Check(PhaseRunLength($FFFF, 3) = 16, 'full run');
end;


procedure TestSwitchArgument;
begin
  { mmc_read_switch: mode 0, group 0, value 0. }
  Check(SdSwitchArgument(SdSwitchCheck, SdGroupBusSpeed, 0) = $00FFFFF0, 'CMD6 check argument');
  Check(SdSwitchArgument(SdSwitchSet, SdGroupBusSpeed, SdBusSpeedHigh) = $80FFFFF1, 'CMD6 high speed');
  Check(SdSwitchArgument(SdSwitchSet, SdGroupBusSpeed, SdBusSpeedSdr50) = $80FFFFF2, 'CMD6 SDR50');
  Check(SdSwitchArgument(SdSwitchSet, SdGroupDriverStrength, 1) = $80FFF1FF, 'CMD6 driver type A');
  Check(SdSwitchArgument(SdSwitchSet, SdGroupCurrentLimit, SdCurrentLimit400) = $80FF1FFF, 'CMD6 400 mA');
  Check(SdSwitchArgument(SdSwitchSet, SdGroupCurrentLimit, SdCurrentLimit800) = $80FF3FFF, 'CMD6 800 mA');
end;

procedure TestSwitchStatus;
var
  Status: array[0..63] of Byte;
  Caps: TSdSwitchCaps;
begin
  FillChar(Status, SizeOf(Status), 0);
  Status[13] := $1F;
  Status[9] := $0F;
  Status[7] := $0F;
  Status[6] := $00;
  Caps := ParseSwitchCaps(@Status[0], True, 0);
  Check(Caps.HighSpeedMaximumHertz = 50000000, 'high speed at 50 MHz');
  Check(Caps.BusModes = $1F, 'SD 3.0 bus modes');
  Check(Caps.DriverTypes = $0F, 'driver types');
  Check(Caps.CurrentLimits = $000F, 'current limits');
  Caps := ParseSwitchCaps(@Status[0], False, 0);
  Check((Caps.BusModes = 0) and (Caps.HighSpeedMaximumHertz = 50000000), 'SD 2.0: high speed only');
  Status[13] := $01;
  Caps := ParseSwitchCaps(@Status[0], True, 0);
  Check(Caps.HighSpeedMaximumHertz = 0, 'no high speed bit');
  Status[16] := $F2;
  Status[15] := $31;
  Check(SwitchResult(@Status[0], SdGroupBusSpeed) = 2, 'bus speed chosen');
  Check(SwitchResult(@Status[0], SdGroupDriverStrength) = 1, 'driver strength chosen');
  Check(SwitchResult(@Status[0], SdGroupCurrentLimit) = 3, 'current limit chosen');
end;

procedure TestBusSpeedChoice;
var
  RtsxCaps: LongWord;
  Setting: TSdBusSpeedSetting;
begin
  RtsxCaps := SwitchCapUhsSdr12 or SwitchCapUhsSdr25 or SwitchCapUhsSdr50;
  Check(ChooseBusSpeed(RtsxCaps, $1F, 0) = SdBusSpeedSdr50, 'rtsx: SDR50');
  Check(ChooseBusSpeed(RtsxCaps or SwitchCapUhsSdr104, $1F, 0) = SdBusSpeedSdr104, 'SDR104');
  Check(ChooseBusSpeed(SwitchCapUhsDdr50, $11, 0) = SdBusSpeedDdr50, 'DDR50');
  Check(ChooseBusSpeed(SwitchCapUhsSdr12 or SwitchCapUhsSdr25, $1F, 0) = SdBusSpeedSdr25, 'SDR25');
  Check(ChooseBusSpeed(RtsxCaps, $01, 0) = SdBusSpeedSdr12, 'a card with SDR12 only');
  Check(ChooseBusSpeed(0, $1F, 7) = 7, 'no UHS-I host: kept');
  Check(ChooseBusSpeed(SwitchCapUhsSdr104, $04, 0) = SdBusSpeedSdr50, 'SDR104 host, SDR50 card');
  Setting := BusSpeedSetting(SdBusSpeedSdr50);
  Check(Setting.Valid and (Setting.TimingIndex = 5) and (Setting.MaximumHertz = 100000000), 'SDR50 setting');
  Setting := BusSpeedSetting(SdBusSpeedSdr104);
  Check(Setting.Valid and (Setting.TimingIndex = 6) and (Setting.MaximumHertz = 208000000), 'SDR104 setting');
  Setting := BusSpeedSetting(SdBusSpeedDdr50);
  Check(Setting.Valid and (Setting.TimingIndex = 7) and (Setting.MaximumHertz = 50000000), 'DDR50 setting');
  Setting := BusSpeedSetting(SdBusSpeedSdr12);
  Check(Setting.Valid and (Setting.TimingIndex = 3) and (Setting.MaximumHertz = 25000000), 'SDR12 setting');
  Check(not BusSpeedSetting(9).Valid, 'unknown speed');
  Check(ChooseCurrentLimit(SdBusSpeedSdr50, 400, $0F) = SdCurrentLimit400, 'rtsx 400 mA at 3.3 V');
  Check(ChooseCurrentLimit(SdBusSpeedSdr50, 800, $0F) = SdCurrentLimit800, '800 mA');
  Check(ChooseCurrentLimit(SdBusSpeedSdr104, 600, $07) = SdCurrentLimit600, '600 mA');
  Check(ChooseCurrentLimit(SdBusSpeedSdr25, 800, $0F) = SdCurrentLimit200, 'SDR25: no limit switch');
  Check(ChooseCurrentLimit(SdBusSpeedSdr50, 400, $01) = SdCurrentLimit200, 'card with 200 mA only');
  Check(ChooseCurrentLimit(SdBusSpeedSdr50, 300, $0F) = SdCurrentLimit200, 'host under 400 mA');
end;

procedure TestScr;
var
  Scr: array[0..7] of Byte;
  Decoded: TSdScr;
begin
  FillChar(Scr, SizeOf(Scr), 0);
  Scr[0] := $02;
  Scr[1] := $35;
  Scr[2] := $80;
  Scr[3] := $03;
  Check(DecodeScr(@Scr[0], Decoded), 'SD 3.0 SCR accepted');
  Check(Decoded.SpecificationVersion = 2, 'sda_vsn 2');
  Check(Decoded.BusWidths = 5, 'bus widths 1 and 4');
  Check(Decoded.Specification3 and not Decoded.Specification4, 'sda_spec3');
  Check(Decoded.Commands = 3, 'CMD20/CMD23 support');
  Check(Decoded.ErasedByte = 0, 'erased to 0');
  Scr[2] := $87;
  Scr[3] := $CB;
  Check(DecodeScr(@Scr[0], Decoded) and Decoded.Specification4, 'sda_spec4');
  Check(Decoded.SpecificationX = $F, 'sda_specx');
  Check(Decoded.Commands = $B, 'four command bits with spec4');
  Scr[1] := $B5;
  DecodeScr(@Scr[0], Decoded);
  Check(Decoded.ErasedByte = $FF, 'erased to FFh');
  Scr[0] := $01;
  Check(DecodeScr(@Scr[0], Decoded) and not Decoded.Specification3, 'SD 1.10: no spec3');
  Scr[0] := $12;
  Check(not DecodeScr(@Scr[0], Decoded), 'SCR structure 1 refused');
  Scr[0] := $02;
  Scr[1] := $31;
  Check(not DecodeScr(@Scr[0], Decoded), 'no 4-bit width refused');
end;

procedure PutBigEndian32(Data: PByte; Value: LongWord);
begin
  Data[0] := Byte(Value shr 24);
  Data[1] := Byte(Value shr 16);
  Data[2] := Byte(Value shr 8);
  Data[3] := Byte(Value);
end;

procedure PutEntry(Page: PByte; Index: Integer; Address, Size: LongWord; Id: Byte);
var
  Entry: PByte;
begin
  Entry := Page + 16 + Index * 12;
  PutBigEndian32(Entry, Address);
  PutBigEndian32(Entry + 4, Size);
  Entry[8] := Id;
end;

procedure TestMemstickRegisters;
var
  Bytes: array[0..7] of Byte;
  Id: TMemstickId;
begin
  EncodeRegisterAddress(MemstickStatusOffset, MemstickStatusBytes, MemstickParameterOffset, MsproParameterBytes,
    @Bytes[0]);
  Check((Bytes[0] = 0) and (Bytes[1] = 4) and (Bytes[2] = 16) and (Bytes[3] = 8), 'mspro register window');
  EncodeRegisterAddress(MemstickIdOffset, MemstickIdBytes, MemstickIdOffset, MemstickIdBytes, @Bytes[0]);
  Check((Bytes[0] = 4) and (Bytes[1] = 4) and (Bytes[2] = 4) and (Bytes[3] = 4), 'ID register window');
  Bytes[0] := $01; Bytes[1] := $00; Bytes[2] := $00; Bytes[3] := $00;
  Id := DecodeMemstickId(@Bytes[0]);
  Check(MemstickCardKind(Id) = MemstickCardPro, 'PRO Duo matched');
  Bytes[0] := $FF; Bytes[1] := $01; Bytes[2] := $FF; Bytes[3] := $01;
  Id := DecodeMemstickId(@Bytes[0]);
  Check((Id.InterfaceMode = 1) and (MemstickCardKind(Id) = MemstickCardLegacy), 'legacy ROM stick');
  Bytes[3] := $FF;
  Check(MemstickCardKind(DecodeMemstickId(@Bytes[0])) = MemstickCardLegacy, 'legacy flash stick');
  Bytes[3] := $04;
  Check(MemstickCardKind(DecodeMemstickId(@Bytes[0])) = MemstickCardUnknown, 'class 4 not taken');
  Bytes[0] := $01; Bytes[2] := $10; Bytes[3] := $00;
  Check(MemstickCardKind(DecodeMemstickId(@Bytes[0])) = MemstickCardUnknown, 'PRO IO card not taken');
  EncodeMsproParameter(MemstickSystemParallel4, 3, $12345678, @Bytes[0]);
  Check((Bytes[0] = 0) and (Bytes[1] = 0) and (Bytes[2] = 3) and (Bytes[3] = $12) and (Bytes[4] = $34) and
    (Bytes[5] = $56) and (Bytes[6] = $78) and (Bytes[7] = 0), 'parameter register');
  EncodeMsproParameter(MemstickSystemSerial, 0, 0, @Bytes[0]);
  Check((Bytes[0] = $80) and (Bytes[2] = 0), 'serial interface parameter');
  Check(TpcWrites(MsTpcWriteRegister) and TpcWrites(MsTpcSetCommand) and TpcWrites(MsTpcWriteLongData) and
    TpcWrites(MsTpcSetReadWriteRegisterAddress), 'write TPCs');
  Check(not TpcWrites(MsTpcReadRegister) and not TpcWrites(MsTpcGetInterrupt) and
    not TpcWrites(MsTpcReadLongData), 'read TPCs');
  Check(TpcNeedsInterrupt(MsTpcSetCommand) and TpcNeedsInterrupt(MsTpcExSetCommand) and
    not TpcNeedsInterrupt(MsTpcGetInterrupt), 'INT after SET_CMD');
end;

procedure TestMemstickAttributes;
var
  Page: array[0..511] of Byte;
  Count: Integer;
  Entry: TMsproAttributeEntry;
  Range: TMsproAttributeRange;
  Info: array[0..95] of Byte;
  System: TMsproSystemInfo;
  Device: TMsproDeviceInfo;
begin
  FillChar(Page, SizeOf(Page), 0);
  Check(not ParseAttributeHeader(@Page[0], Count), 'no signature');
  Page[0] := $A5;
  Page[1] := $C3;
  Page[4] := 4;
  PutEntry(@Page[0], 0, $140, 96, MsproAttributeSystemInfo);
  PutEntry(@Page[0], 1, $1F0, 16, MsproAttributeDeviceInfo);
  PutEntry(@Page[0], 2, $300, 48, MsproAttributeModelName);
  PutEntry(@Page[0], 3, 1000, 100, $20);
  Check(ParseAttributeHeader(@Page[0], Count) and (Count = 4), 'four entries');
  Entry := ParseAttributeEntry(@Page[0], 0);
  Check((Entry.Address = $140) and (Entry.Size = 96) and (Entry.Id = $10), 'system information entry');
  Check(AttributeInPage(Entry, 0, 512), 'system information in the first page');
  Entry := ParseAttributeEntry(@Page[0], 1);
  Check(AttributeInPage(Entry, 0, 512), 'device information ends at the page end');
  Entry := ParseAttributeEntry(@Page[0], 2);
  Check(not AttributeInPage(Entry, 0, 512), 'model name outside');
  Range := AttributeRange(Entry, 512);
  Check((Range.Offset = 512) and (Range.Length = 512), 'model name page');
  Check(AttributeInPage(Entry, 512, 512), 'model name in the page read');
  Entry := ParseAttributeEntry(@Page[0], 3);
  Range := AttributeRange(Entry, 512);
  Check((Range.Offset = 512) and (Range.Length = 1024), 'an entry across two pages');
  Page[4] := 60;
  Check(ParseAttributeHeader(@Page[0], Count) and (Count = MsproMaximumAttributes), 'at most 41 entries');

  FillChar(Info, SizeOf(Info), 0);
  Info[0] := 2;
  Info[2] := $00; Info[3] := $20;
  Info[4] := $0F; Info[5] := $00;
  Info[6] := $0E; Info[7] := $E0;
  Info[8] := $02; Info[9] := $00;
  PutBigEndian32(@Info[20], $DEADBEEF);
  Info[44] := $02; Info[45] := $00;
  Info[51] := 1;
  Info[56] := 3;
  System := ParseSystemInfo(@Info[0]);
  Check((System.CardClass = 2) and (System.BlockSize = 32) and (System.BlockCount = $0F00) and
    (System.UserBlockCount = $0EE0) and (System.PageSize = 512), 'system information fields');
  Check(System.SerialNumber = $DEADBEEF, 'serial number');
  Check((System.UnitSize = 512) and (System.InterfaceType = 1) and (System.DeviceType = 3), 'unit size and types');
  Check(MsproCapacitySectors(System) = QWord($0EE0) * 32, 'capacity in sectors');
  Info[44] := $08;
  System := ParseSystemInfo(@Info[0]);
  Check(MsproCapacitySectors(System) = QWord($0EE0) * 32 * 4, 'capacity with 2 KiB units');
  FillChar(Info, SizeOf(Info), 0);
  Info[0] := $03; Info[1] := $C0;
  Info[2] := $00; Info[3] := $10;
  Info[6] := $02; Info[7] := $00;
  Info[8] := $00; Info[9] := $3F;
  Device := ParseDeviceInfo(@Info[0]);
  Check((Device.Cylinders = $3C0) and (Device.Heads = 16) and (Device.BytesPerSector = 512) and
    (Device.SectorsPerTrack = 63), 'device information');
end;

{ sdhci_setup_host's ocr_avail and mmc_power_up's ios.vdd (fls - 1),
  then the power control register's voltage for it. }
procedure TestSdhciVoltage;
const
  { Capabilities naming 1.8 V alone, as an Intel Apollo Lake or Gemini
    Lake eMMC host's do (made up apart from the voltage bits). }
  OnlyOneEight = LongWord(1) shl 26;
  { QEMU's sdhci-pci (3.3 V and 1.8 V). }
  QemuCapabilities = LongWord($057834B4);
var
  Windows: LongWord;
begin
  Windows := VoltageWindowsOfCapabilities(OnlyOneEight, False);
  Check(Windows = $00000080, 'sdhci: a 1.8 V host offers MMC_VDD_165_195 only');
  Check(HighestVddOf(Windows) = 7, 'sdhci: its ios.vdd is bit 7');
  Check(BusPowerOfVdd(HighestVddOf(Windows)) = PowerVoltage18, 'sdhci: powered at 1.8 V (SDHCI_POWER_180)');
  Windows := VoltageWindowsOfCapabilities(QemuCapabilities, False);
  Check(Windows = $00300080, 'sdhci: QEMU''s host offers 3.3 V and 1.8 V');
  Check(BusPowerOfVdd(HighestVddOf(Windows)) = PowerVoltage33, 'sdhci: QEMU''s host powered at 3.3 V');
  Windows := VoltageWindowsOfCapabilities(LongWord(1) shl 25, False);
  Check((Windows = $00060000) and (BusPowerOfVdd(HighestVddOf(Windows)) = PowerVoltage30), 'sdhci: 3.0 V only');
  Check(VoltageWindowsOfCapabilities(0, False) = $00300000, 'sdhci: no voltage named: 3.3 V');
  Check(VoltageWindowsOfCapabilities(OnlyOneEight, True) = $00300000, 'sdhci: QuirkVoltage33Only: 3.3 V');
  Check((BusPowerOfVdd(8) = PowerVoltage18) and (BusPowerOfVdd(18) = PowerVoltage30) and
    (BusPowerOfVdd(23) = PowerVoltage33) and (BusPowerOfVdd(15) = 0), 'sdhci_get_vdd_value');
end;

begin
  TestCommandBuffer;
  TestSequences;
  TestEndpointZero;
  TestCardStatus;
  TestClock;
  TestPullControl;
  TestResponses;
  TestPhases;
  TestSwitchArgument;
  TestSwitchStatus;
  TestBusSpeedChoice;
  TestScr;
  TestMemstickRegisters;
  TestMemstickAttributes;
  TestSdhciVoltage;
  WriteLn('rtsx-usb-test: ', Checks, ' checks, ', Failures, ' failed');
  if Failures > 0 then
    Halt(1);
end.
