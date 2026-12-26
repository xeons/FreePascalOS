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
  The display's side of HDMI/DP audio on modelled registers: the writes
  Drivers.IntelAudio (Tiger Lake, Alder Lake) and AmdGpu.Audio (DCN
  3.1.4, and DCN 3.0, 3.2 and 4.1's AFMT without power routines) make,
  compared with the sequences Linux's i915
  (intel_audio.c: hsw_audio_codec_enable and _disable,
  intel_audio_component_get_power) and DC (dce_audio.c, the DCN 3.x
  stream encoder and AFMT, link_hwss_dio.c) make for the same state.
  The expected strings were worked out from Linux's code, not from ours.
}
program DisplayAudioTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Graphics.Eld,
  Drivers.IntelAudio,
  AmdGpu.Audio;

var
  Checks: Integer = 0;
  Failures: Integer = 0;
  Log: string;

procedure Check(Condition: Boolean; const What: string);
begin
  Inc(Checks);
  if not Condition then
  begin
    Inc(Failures);
    WriteLn('DISPLAY AUDIO TEST: failed: ', What);
  end;
end;

procedure Append(const Text: string);
begin
  if Log <> '' then
    Log := Log + ' ';
  Log := Log + Text;
end;

{ --- Intel ----------------------------------------------------------------- }

var
  IntelOffsets: array[0..31] of LongWord;
  IntelValues: array[0..31] of LongWord;
  IntelCount: Integer;

function IntelSlot(Offset: LongWord): Integer;
begin
  for Result := 0 to IntelCount - 1 do
    if IntelOffsets[Result] = Offset then
      Exit;
  Result := IntelCount;
  IntelOffsets[Result] := Offset;
  IntelValues[Result] := 0;
  Inc(IntelCount);
end;

procedure SetIntel(Offset, Value: LongWord);
begin
  IntelValues[IntelSlot(Offset)] := Value;
end;

function IntelRead(Context: Pointer; Offset: LongWord): LongWord;
begin
  Result := IntelValues[IntelSlot(Offset)];
end;

procedure IntelWrite(Context: Pointer; Offset, Value: LongWord);
begin
  IntelValues[IntelSlot(Offset)] := Value;
  Append('W' + IntToHex(Offset, 5) + '=' + IntToHex(Value, 8));
end;

procedure IntelVblank(Context: Pointer; Transcoder: LongInt);
begin
  Append('V' + IntToStr(Transcoder));
end;

function IntelRegisters: TIntelAudioRegisters;
begin
  Result.Context := nil;
  Result.Read := @IntelRead;
  Result.Write := @IntelWrite;
  Result.WaitVblank := @IntelVblank;
end;

procedure ResetIntel;
begin
  IntelCount := 0;
  Log := '';
end;

function IntelOutput(Transcoder: LongInt; DisplayPort: Boolean; PixelClock, PortClock, Bpp: LongWord):
  TIntelAudioOutput;
begin
  Result.Transcoder := Transcoder;
  Result.DisplayPort := DisplayPort;
  Result.PixelClock := PixelClock;
  Result.PortClock := PortClock;
  Result.PipeBpp := Bpp;
end;

procedure TestIntel;
begin
  { HDMI 1080p on transcoder A (display 13): the output enabled (the
    BIOS's ELD valid bit stays until the next step), a vblank, the ELD
    invalidated, AUD_CFG with 148.5 MHz's setting (9) and no N (the
    24-bit table has none at 148.5 MHz), CTS left to the hardware. }
  ResetIntel;
  SetIntel($650C0, $00000001);
  SetIntel($65000, $20000000);
  SetIntel($65028, $00300000);
  IntelAudioEnable(IntelRegisters, 13, IntelOutput(0, False, 148500, 148500, 24), 48000);
  Check(Log = 'W650C0=00000005 V0 W650C0=00000004 W65000=00090000 W65028=00000000',
    'Intel: HDMI enable on A (' + Log + ')');

  { HDMI 4K30 on transcoder B (display 12): 297 MHz's setting (11) and
    N 5120 for 48 kHz with N programming on. }
  ResetIntel;
  IntelAudioEnable(IntelRegisters, 12, IntelOutput(1, False, 297000, 297000, 24), 48000);
  Check(Log = 'W650C0=00000040 V1 W65100=101B4000 W65128=00000000', 'Intel: HDMI 4K30 enable on B (' + Log + ')');

  { A clock the table lacks: 25.2 MHz's setting (index 1). }
  Check(HdmiAudioPixelClockSetting(138500, 13) = (1 shl 16), 'Intel: an unknown clock falls back to 25.2 MHz');
  Check(HdmiAudioN(48000, 594000, 24) = 6144, 'Intel: N 6144 at 594 MHz');
  Check(HdmiAudioN(44100, 148500, 24) = 0, 'Intel: no N where the table has none');

  { DisplayPort on transcoder A: the early hblank bit (24 + A), the
    output enabled, a vblank, AUD_CFG's N value index with the rest
    cleared. }
  ResetIntel;
  SetIntel($65000, $10094000);
  IntelAudioEnable(IntelRegisters, 13, IntelOutput(0, True, 533250, 270000, 24), 48000);
  Check(Log = 'W65EF0=01000000 W650C0=00000004 V0 W65000=20000000', 'Intel: DisplayPort enable on A (' + Log + ')');

  { Its disable: timestamps off (N programming and index), the ELD bit
    already clear (no write), two vblanks, the output off. }
  Log := '';
  IntelAudioDisable(IntelRegisters, IntelOutput(0, True, 533250, 270000, 24));
  Check(Log = 'W65000=30000000 V0 V0 W650C0=00000000', 'Intel: DisplayPort disable on A (' + Log + ')');

  { Power: AUD_FREQ_CNTRL written with the kept value, the pin buffer
    enabled. Tiger Lake keeps the BIOS's value unless it is the broken
    one. }
  ResetIntel;
  IntelAudioPowerUp(IntelRegisters, 13, IntelAudioFrequencyFor($9010, 13, False));
  Check(Log = 'W65900=00008010 W48414=80000000', 'Intel: power up (' + Log + ')');
  Check(IntelAudioFrequencyFor($1234, 12, True) = $1234, 'Intel: Tiger Lake keeps the BIOS''s AUD_FREQ_CNTRL');
  Check(IntelAudioFrequencyFor($9010, 12, True) = $8010, 'Intel: but not the broken value');
end;

{ --- AMD --------------------------------------------------------------------- }

const
  AmdRegisterNames: array[TAmdAudioRegister] of string = ('AZIDX', 'AZDATA', 'SIZERATES', 'POWERSTATES',
    'STREAMFORMATS', 'DTOSRC', 'DTO0PH', 'DTO0MOD', 'DTO1PH', 'DTO1MOD', 'AFMTCNTL', 'DPSEC', 'DPAUDN', 'DPTS',
    'PC', 'PC2', 'INFO0', '60958', 'SRC', 'MEMPWR');

var
  AmdRegisters: array[TAmdAudioRegister, 0..7] of LongWord;
  AmdEndpoints: array[0..7, 0..$7F] of LongWord;

function AmdRead(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt): LongWord;
begin
  if Register = AmdAzEndpointData then
    Result := AmdEndpoints[Instance, AmdRegisters[AmdAzEndpointIndex, Instance] and $7F]
  else
    Result := AmdRegisters[Register, Instance];
end;

procedure AmdWrite(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt; Value: LongWord);
begin
  if Register = AmdAzEndpointData then
  begin
    AmdEndpoints[Instance, AmdRegisters[AmdAzEndpointIndex, Instance] and $7F] := Value;
    Append('AZ' + IntToStr(Instance) + '.' + IntToHex(AmdRegisters[AmdAzEndpointIndex, Instance], 2) + '=' +
      IntToHex(Value, 8));
  end
  else
  begin
    AmdRegisters[Register, Instance] := Value;
    { The index writes are the pairs' halves; the data write names it. }
    if Register <> AmdAzEndpointIndex then
      Append(AmdRegisterNames[Register] + IntToStr(Instance) + '=' + IntToHex(Value, 8));
  end;
end;

{ DCN 3.1.4's: the three-bit DTO select, the AFMT's power routines. }
function AmdAudioRegisters: TAmdAudioRegisters;
begin
  Result.Context := nil;
  Result.Read := @AmdRead;
  Result.Write := @AmdWrite;
  Result.DtoSelectMask := $70;
  Result.AfmtPowerRoutines := True;
end;

{ DCN 3.0's and 4.1's (dcn30_afmt_funcs, a two-bit DTO select); DCN
  3.2's differs only in the select's third bit. }
function AmdDcn30AudioRegisters: TAmdAudioRegisters;
begin
  Result := AmdAudioRegisters;
  Result.DtoSelectMask := $30;
  Result.AfmtPowerRoutines := False;
end;

procedure ResetAmd;
begin
  FillChar(AmdRegisters, SizeOf(AmdRegisters), 0);
  FillChar(AmdEndpoints, SizeOf(AmdEndpoints), 0);
  Log := '';
end;

{ A Dell monitor's ELD: "DELL", stereo speakers, LPCM 2 and 8 channels
  (32-192 kHz, 16-24 bits) and AC-3 at six channels. }
procedure DellEld(out Eld: TEld);
const
  Sads: array[0..8] of Byte = ($09, $7F, $07, $15, $07, $50, $0F, $7F, $07);
var
  Index: Integer;
begin
  FillChar(Eld, SizeOf(Eld), 0);
  Eld.Bytes[EldEdidVersionAndNameLengthOffset] := 4;
  Eld.Bytes[EldSadCountAndConnectionOffset] := (3 shl 4) or EldConnectionDisplayPort;
  Eld.Bytes[EldSpeakerOffset] := $01;
  Eld.Bytes[EldManufacturerOffset] := $10;
  Eld.Bytes[EldManufacturerOffset + 1] := $AC;
  Eld.Bytes[EldProductOffset] := $34;
  Eld.Bytes[EldProductOffset + 1] := $12;
  Eld.Bytes[EldMonitorNameOffset] := Ord('D');
  Eld.Bytes[EldMonitorNameOffset + 1] := Ord('E');
  Eld.Bytes[EldMonitorNameOffset + 2] := Ord('L');
  Eld.Bytes[EldMonitorNameOffset + 3] := Ord('L');
  for Index := 0 to High(Sads) do
    Eld.Bytes[EldMonitorNameOffset + 4 + Index] := Sads[Index];
  Eld.Length := EldMonitorNameOffset + 4 + Length(Sads);
end;

function AmdDisplayPort: TAmdAudioOutput;
begin
  FillChar(Result, SizeOf(Result), 0);
  Result.Endpoint := 1;
  Result.Encoder := 1;
  Result.TimingGenerator := 1;
  Result.Signal := AmdAudioDisplayPort;
  Result.PixelClock100Hz := 5332500;
  Result.HorizontalTotal := 2720;
  Result.HorizontalActive := 2560;
  Result.VerticalActive := 1440;
  Result.Refresh := 120;
  Result.BitsPerColour := 8;
  Result.DpReferenceClockKhz := 600000;
end;

procedure TestAmd;
const
  { dce_aud_az_configure: clock gating off, the speakers (allocation 1,
    the extra connection bit cleared, DP), no AI, the descriptors of the
    fourteen formats but 1-bit audio and DST (LPCM: the eight-channel
    mode, its rates twice and its sizes; AC-3: six channels, no third
    byte), AC-3's stream formats, HBR, the lip syncs, the ids, the
    name's length with its terminator, the port ids, the name, clock
    gating on. }
  Configure = 'AZ1.54=00000001 AZ1.25=00020001 AZ1.27=00000000 AZ1.28=7F077F07 AZ1.29=00000705 ' +
    'AZ1.2A=00000000 AZ1.2B=00000000 AZ1.2C=00000000 AZ1.2D=00000000 AZ1.2E=00000000 AZ1.2F=00000000 ' +
    'AZ1.31=00000000 AZ1.32=00000000 AZ1.33=00000000 AZ1.35=00000000 STREAMFORMATS0=00000005 ' +
    'AZ1.38=00000001 AZ1.37=00000000 AZ1.37=00000000 AZ1.3A=1234AC10 AZ1.3B=00000005 AZ1.3C=5558859E ' +
    'AZ1.3D=0D989449 AZ1.3E=4C4C4544 AZ1.3F=00000000 AZ1.40=00000000 AZ1.41=00000000 AZ1.42=00000000 ' +
    'AZ1.54=00000000';
  { setup_audio_output (afmt3_se_audio_setup), az_configure, the DP
    wall DTO (DTO1: 600 MHz x 10 over 24 MHz x 10000, 512 Fs), az_enable,
    enable_dio_audio_packet (enc3_se_dp_audio_enable, then unmute). }
  Enable = 'SRC1=00000001 PC21=00000300 ' + Configure + ' DTOSRC0=00000013 DTO1MOD0=005B8D80 ' +
    'DTO1PH0=0003A980 DTOSRC0=00100013 AZ1.54=80000001 AZ1.54=80000000 AFMTCNTL1=00000001 DPAUDN1=00008000 ' +
    'DPTS1=00000001 MEMPWR1=00000001 PC1=04000000 PC21=00000300 INFO01=00000080 609581=00000000 ' +
    'DPSEC1=00100010 DPSEC1=00101110 DPSEC1=00101111 MEMPWR1=00000001 PC1=04000001';
  { disable_dio_audio_packet (mute, dp_audio_disable: the GSP still on
    keeps the stream enabled), then az_disable. }
  Disable = 'MEMPWR1=00000010 PC1=04000000 DPSEC1=00100000 DPSEC1=00100001 AFMTCNTL1=00000000 ' +
    'AZ1.54=80000001 AZ1.54=00000001 AZ1.54=00000000';
var
  Eld: TEld;
begin
  ResetAmd;
  AmdAudioHardwareInit(AmdAudioRegisters, 0);
  Check(Log = 'AZ0.54=00000001 SIZERATES0=00000070 POWERSTATES0=C0000000 AZ0.54=00000000',
    'AMD: hardware init (' + Log + ')');
  Log := '';
  AmdAudioHardwareInit(AmdAudioRegisters, 1);
  Check(Log = '', 'AMD: hardware init only for endpoint 0');

  ResetAmd;
  DellEld(Eld);
  AmdEndpoints[1, $25] := $00040000;
  AmdRegisters[AmdDtoSource, 0] := $00000003;
  AmdRegisters[AmdDpSecControl, 1] := $00100000;
  AmdRegisters[AmdAfmtMemoryPower, 1] := $00000010;
  AmdAudioEnable(AmdAudioRegisters, AmdDisplayPort, Eld);
  Check(Log = Enable, 'AMD: DisplayPort enable (' + Log + ')');
  Log := '';
  AmdAudioDisable(AmdAudioRegisters, AmdDisplayPort);
  Check(Log = Disable, 'AMD: DisplayPort disable (' + Log + ')');

  { DCN 3.0, 3.2 and 4.1 (afmt3): afmt3_se_audio_setup takes the
    memory's forced power-off away, the mute control and DP setup have
    no power routine to call; the DTO select keeps bit 6 where the field
    is two bits (DCN 3.0 and 4.1), clears it where it is three (3.2). }
  ResetAmd;
  AmdEndpoints[1, $25] := $00040000;
  AmdRegisters[AmdDtoSource, 0] := $00000043;
  AmdRegisters[AmdDpSecControl, 1] := $00100000;
  AmdRegisters[AmdAfmtMemoryPower, 1] := $00000011;
  AmdAudioEnable(AmdDcn30AudioRegisters, AmdDisplayPort, Eld);
  Check(Log = 'SRC1=00000001 PC21=00000300 MEMPWR1=00000001 ' + Configure +
    ' DTOSRC0=00000053 DTO1MOD0=005B8D80 DTO1PH0=0003A980 DTOSRC0=00100053 AZ1.54=80000001 AZ1.54=80000000 ' +
    'AFMTCNTL1=00000001 DPAUDN1=00008000 DPTS1=00000001 PC1=04000000 PC21=00000300 INFO01=00000080 ' +
    '609581=00000000 DPSEC1=00100010 DPSEC1=00101110 DPSEC1=00101111 PC1=04000001',
    'AMD DCN 3.0: DisplayPort enable (' + Log + ')');
  Log := '';
  AmdAudioDisable(AmdDcn30AudioRegisters, AmdDisplayPort);
  Check(Log = 'PC1=04000000 DPSEC1=00100000 DPSEC1=00100001 AFMTCNTL1=00000000 ' +
    'AZ1.54=80000001 AZ1.54=00000001 AZ1.54=00000000', 'AMD DCN 3.0: DisplayPort disable (' + Log + ')');
  ResetAmd;
  AmdEndpoints[1, $25] := $00040000;
  AmdRegisters[AmdDtoSource, 0] := $00000043;
  AmdAudioEnable(AmdAudioRegisters, AmdDisplayPort, Eld);
  Check(Pos(' DTOSRC0=00000013 ', Log) > 0, 'AMD DCN 3.1.4/3.2: the three-bit DTO select clears bit 6 (' + Log + ')');

  Check(AmdAudioChannels($01) = $03, 'AMD: front left and right');
  Check(AmdAudioChannels($0F) = $3F, 'AMD: 5.1 (FL/FR, LFE, FC, RL/RR)');
  Check(AmdAudioChannels($13) = $17, 'AMD: the rear centre on channel 5 without rear left/right');
  Check(AmdAudioChannels($1B) = $37, 'AMD: the rear centre lost with rear left/right and no centre pair');
  Check(AmdAudioChannels($4F) = $FF, 'AMD: 7.1 with the rear centre pair');
end;

begin
  TestIntel;
  TestAmd;
  if Failures > 0 then
  begin
    WriteLn('display audio test: ', Failures, ' of ', Checks, ' checks FAILED');
    Halt(1);
  end;
  WriteLn('display audio test: passed (', Checks, ' checks)');
end.
