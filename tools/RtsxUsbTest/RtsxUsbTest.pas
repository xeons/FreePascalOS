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
  the tuning's phase choice.

  Prints every failed check and exits with 1 if there was one.
}
program RtsxUsbTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Drivers.RtsxUsb.Registers,
  Drivers.RtsxUsb.Commands;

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

begin
  TestCommandBuffer;
  TestSequences;
  TestEndpointZero;
  TestCardStatus;
  TestClock;
  TestPullControl;
  TestResponses;
  TestPhases;
  WriteLn('rtsx-usb-test: ', Checks, ' checks, ', Failures, ' failed');
  if Failures > 0 then
    Halt(1);
end.
