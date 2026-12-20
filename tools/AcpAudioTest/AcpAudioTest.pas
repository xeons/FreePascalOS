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
  Host test of the ACP 6.3 microphone driver's decisions
  (Drivers.AcpPdmRules; make acp-audio-test): the power gating states
  and when to ask for power, the soft reset's acknowledgement, which
  pin configurations and ACPI findings mean PDM microphones, the page
  table entries, what of the ring to read as the DMA's counter moves
  (wrapping, restarting, overrunning) and the samples made 16-bit.

  The register offsets are checked against Linux's
  acp63_chip_offset_byte.h and acp63.h, which they were taken from.

  Prints every failed check and exits with 1 if there was one.
}
program AcpAudioTest;

{$mode objfpc}
{$H+}

uses
  SysUtils,
  Drivers.AcpPdmRules;

var
  Failures: Integer = 0;

procedure Check(Condition: Boolean; const Name: string);
begin
  if not Condition then
  begin
    WriteLn('FAIL ', Name);
    Inc(Failures);
  end;
end;

procedure CheckNumber(Actual, Expected: Int64; const Name: string);
begin
  Check(Actual = Expected, Format('%s: %d, expected %d', [Name, Actual, Expected]));
end;

procedure TestRegisters;
begin
  CheckNumber(AcpSoftReset, $1000, 'ACP_SOFT_RESET');
  CheckNumber(AcpControl, $1004, 'ACP_CONTROL');
  CheckNumber(AcpPgfsmControl, $1024, 'ACP_PGFSM_CONTROL');
  CheckNumber(AcpPgfsmStatus, $1028, 'ACP_PGFSM_STATUS');
  CheckNumber(AcpPinConfig, $1440, 'ACP_PIN_CONFIG');
  CheckNumber(AcpWovPdmDmaEnable, $2C08, 'ACP_WOV_PDM_DMA_ENABLE');
  CheckNumber(AcpWovLinearPositionHigh, $2C18, 'ACP_WOV_RX_LINEARPOSITIONCNTR_HIGH');
  CheckNumber(AcpWovLinearPositionLow, $2C1C, 'ACP_WOV_RX_LINEARPOSITIONCNTR_LOW');
  CheckNumber(AcpWovClockControl, $2C60, 'ACP_WOV_CLK_CTRL');
  CheckNumber(AcpScratchRegister0, $10000, 'ACP_SCRATCH_REG_0');
  CheckNumber(AcpRingBytes mod AcpPageBytes, 0, 'the ring is whole pages');
end;

procedure TestPower;
begin
  Check(AcpPowerStateOf(0) = AcpPoweredOn, 'status 0 is on');
  Check(AcpPowerStateOf(1) = AcpPoweringOn, 'status 1 is powering on');
  Check(AcpPowerStateOf(2) = AcpPoweredOff, 'status 2 is off');
  Check(AcpPowerStateOf(3) = AcpPoweringOff, 'status 3 is powering off');
  Check(not AcpPowerOnNeeded(0), 'on: nothing to ask');
  Check(not AcpPowerOnNeeded(1), 'powering on: not asked again');
  Check(AcpPowerOnNeeded(2), 'off: asked');
  Check(AcpPowerOnNeeded(3), 'powering off: asked');
  Check(AcpPowerOnNeeded($100), 'other bits set: asked (Linux writes unless exactly 0)');
  Check(AcpSoftResetAcknowledged($00010001), 'reset acknowledged');
  Check(AcpSoftResetAcknowledged($FFFFFFFF), 'reset acknowledged with other bits');
  Check(not AcpSoftResetAcknowledged($00000001), 'only the request bit: not yet');
  Check(AcpSoftResetReleased($00000000), 'released');
  Check(not AcpSoftResetReleased($00010000), 'not released while the acknowledgement stays');
end;

procedure TestVerdicts;
var
  Config: LongWord;
  Pdm: Boolean;
begin
  for Config := 0 to 15 do
  begin
    Pdm := Config in [4, 5, 6, 7, 8, 10, 11, 12, 13, 14];
    Check(AcpPinConfigHasPdm(Config) = Pdm, 'pin configuration ' + IntToStr(Config));
  end;
  Check(AcpMicrophoneVerdict(4, True, 2) = AcpMicrophonesPresent, 'PDM pins and a PDM device');
  Check(AcpMicrophoneVerdict(2, True, 2) = AcpNoPdmPins, 'SoundWire only');
  Check(AcpMicrophoneVerdict(0, True, 2) = AcpNoPdmPins, 'nothing wired');
  Check(AcpMicrophoneVerdict(5, False, -1) = AcpNoMicrophoneDevice, 'no ACPI device');
  Check(AcpMicrophoneVerdict(5, True, -1) = AcpNotPdmDevice, 'a device without the property');
  Check(AcpMicrophoneVerdict(5, True, 1) = AcpNotPdmDevice, 'a device of another type');
  Check(StrLen(AcpMicrophoneVerdictText(AcpNotPdmDevice)) > 0, 'every verdict has words');
end;

procedure TestPageTable;
var
  Entry: TAcpPageTableEntry;
begin
  Entry := AcpPageTableEntryFor($0000000123456000);
  CheckNumber(Entry.Low, $23456000, 'entry low word');
  CheckNumber(Entry.High, $80000001, 'entry high word, valid bit');
  Entry := AcpPageTableEntryFor($7F000);
  CheckNumber(Entry.High, $80000000, 'below 4 GiB');
  CheckNumber(AcpMiscControlWithGain(0), $18, 'gain 3 in bits 4:3');
  CheckNumber(AcpMiscControlWithGain($FFFFFFFF), $FFFFFFFF, 'other bits kept');
  CheckNumber(AcpMiscControlWithGain($00000008), $18, 'gain replaced');
end;

procedure TestSpans;
var
  Start: QWord;
  Lost: Boolean;
  Bytes: QWord;
begin
  Bytes := AcpCaptureSpan(1000, 1000, Start, Lost);
  Check((Bytes = 0) and not Lost and (Start = 1000), 'nothing new');
  Bytes := AcpCaptureSpan(800, 4000, Start, Lost);
  Check((Bytes = 3200) and not Lost and (Start = 800), 'new bytes');
  Bytes := AcpCaptureSpan(800, 4004, Start, Lost);
  Check((Bytes = 3200) and (Start = 800), 'a part frame waits');
  Bytes := AcpCaptureSpan($FFFFFFF8, $100000008, Start, Lost);
  Check((Bytes = 16) and not Lost, 'across the low word''s wrap');
  Bytes := AcpCaptureSpan(8000, 4096, Start, Lost);
  Check((Bytes = 4096) and (Start = 0) and not Lost, 'the counter started again: from 0');
  Bytes := AcpCaptureSpan(0, 10 * AcpRingBytes, Start, Lost);
  Check(Lost and (Bytes = AcpRingBytes - AcpPageBytes) and (Start = 10 * AcpRingBytes - Bytes),
    'an overrun keeps the latest ring less a page');
  Bytes := AcpCaptureSpan(0, AcpRingBytes - AcpPageBytes, Start, Lost);
  Check(not Lost and (Bytes = AcpRingBytes - AcpPageBytes), 'just under an overrun');
end;

procedure TestSamples;
const
  Frames = 4;
var
  Source: array[0..Frames * 2 - 1] of LongInt;
  Target: array[0..Frames * 2 - 1] of SmallInt;
begin
  Source[0] := $12340000;
  Source[1] := -$12340000;
  Source[2] := $7FFFFFFF;
  Source[3] := LongInt($80000000);
  Source[4] := $0000FFFF;
  Source[5] := -$00010000;
  Source[6] := $40000000;
  Source[7] := -$40000000;
  ConvertPdmSamples(@Source[0], @Target[0], Frames, 80, 80);
  CheckNumber(Target[0], $1234, 'the top 16 bits');
  CheckNumber(Target[1], -$1234, 'negative');
  CheckNumber(Target[2], 32767, 'largest');
  CheckNumber(Target[3], -32768, 'smallest');
  CheckNumber(Target[4], 0, 'below one step');
  CheckNumber(Target[5], -1, 'one step down');
  ConvertPdmSamples(@Source[0], @Target[0], Frames, 160, 80);
  CheckNumber(Target[0], $2468, 'doubled');
  CheckNumber(Target[6], 32767, 'doubled saturates');
  CheckNumber(Target[7], -32768, 'doubled saturates below');
  ConvertPdmSamples(@Source[0], @Target[0], Frames, 0, 80);
  CheckNumber(Target[0], 0, 'gain 0 is silence');
end;

begin
  TestRegisters;
  TestPower;
  TestVerdicts;
  TestPageTable;
  TestSpans;
  TestSamples;
  if Failures > 0 then
  begin
    WriteLn('ACP AUDIO TEST: ', Failures, ' checks failed');
    Halt(1);
  end;
  WriteLn('ACP AUDIO TEST: all checks passed');
end.
