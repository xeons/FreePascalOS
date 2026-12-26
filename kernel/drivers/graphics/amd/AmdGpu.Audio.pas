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
  The display's side of HDMI and DisplayPort audio on AMD's DCN 3.x and
  4.x, as Linux's DC programs it (dce/dce_audio.c for the azalia
  endpoint, dio/dcn30/dcn30_dio_stream_encoder.c and dcn10's stream
  encoder for the DIG, dcn30/dcn30_afmt.c and dcn31_afmt.c for the
  AFMT, hwss/dce110 and link/hwss/link_hwss_dio.c for the order):

  - hardware init (dce_aud_hw_init, endpoint 0 only): the codec's rate
    capabilities 32/44.1/48 kHz, CLKSTOP and EPSS, with the endpoint's
    clock gating off around it;
  - enable: for HDMI the audio part of the stream attributes (the audio
    InfoFrame on line 2, AVMUTE off), the AFMT's audio clock, the 60958
    channel status and numbers, the audio delay, and the ACR packet
    sent automatically with each base rate's N and CTS for the pixel
    clock and colour depth (get_audio_clock_info's tables); then the
    stream encoder's audio source (the endpoint) and the
    channels the speakers need, the endpoint's sink information (the
    speaker allocation, HDMI or DP, the audio formats and rates the
    monitor takes, high bit rate, lip sync, the monitor's ids and name,
    the port ids), the audio clock's DTO (DTO1 from the DP reference
    clock for DisplayPort, DTO0 from the timing generator's pixel clock
    for HDMI), the endpoint enabled, then for DisplayPort the AFMT's
    audio clock, Naud and the timestamp mode, the 60958 channel status,
    the secondary data packets (ASP, ATP, AIP, then the stream), and
    the samples sent;
  - disable: the samples held (the AFMT's memory powered down), the
    secondary packets off (the stream left on if another packet still
    needs it), the audio clock off, the endpoint disabled.

  The audio info Linux builds from the EDID (dm_helpers_parse_edid_caps,
  dc_stream_construct) is made from the ELD here: the same manufacturer
  and product codes, monitor name, speaker allocation and short audio
  descriptors. As Linux: non-PCM formats get no third byte (DC never
  fills max_bit_rate or vendor_specific), the name length written is the
  name and its terminator, and DisplayPort over 8b/10b SST keeps every
  rate (check_audio_bandwidth_dp checks only MST and 128b/132b). HDMI's
  ACR takes the mode's pixel clock as requested and calculated alike
  (a YCbCr 4:2:0 mode's halving is not made: the encoding is not
  known here).

  Plain Pascal over register routines; tools/DisplayAudioTest compares
  the writes with Linux's sequence. Linux's DC carries this notice:

  Copyright 2012-15 Advanced Micro Devices, Inc.

  Permission is hereby granted, free of charge, to any person obtaining a
  copy of this software and associated documentation files (the "Software"),
  to deal in the Software without restriction, including without limitation
  the rights to use, copy, modify, merge, publish, distribute, sublicense,
  and/or sell copies of the Software, and to permit persons to whom the
  Software is furnished to do so, subject to the following conditions:

  The above copyright notice and this permission notice shall be included in
  all copies or substantial portions of the Software.

  THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
  IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
  FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT.  IN NO EVENT SHALL
  THE COPYRIGHT HOLDER(S) OR AUTHOR(S) BE LIABLE FOR ANY CLAIM, DAMAGES OR
  OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE,
  ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR
  OTHER DEALINGS IN THE SOFTWARE.
}
unit AmdGpu.Audio;

{$mode objfpc}

interface

uses
  Graphics.Eld;

type
  { The registers the sequences use; the instance is the endpoint for
    the azalia ones, the DIG (stream encoder) for the encoder's. }
  TAmdAudioRegister = (
    AmdAzEndpointIndex,
    AmdAzEndpointData,
    AmdAzSupportedSizeRates,
    AmdAzPowerStates,
    AmdAzStreamFormats,
    AmdDtoSource,
    AmdDto0Phase,
    AmdDto0Module,
    AmdDto1Phase,
    AmdDto1Module,
    AmdAfmtControl,
    AmdDpSecControl,
    AmdDpSecAudioN,
    AmdDpSecTimestamp,
    AmdAfmtAudioPacketControl,
    AmdAfmtAudioPacketControl2,
    AmdAfmtInfoframeControl0,
    AmdAfmt60958Control0,
    AmdAfmtAudioSourceControl,
    AmdAfmtMemoryPower,
    AmdHdmiAudioPacketControl,
    AmdHdmiAcrPacketControl,
    AmdHdmiAcr32Cts,
    AmdHdmiAcr32N,
    AmdHdmiAcr44Cts,
    AmdHdmiAcr44N,
    AmdHdmiAcr48Cts,
    AmdHdmiAcr48N,
    AmdHdmiInfoframeControl0,
    AmdHdmiInfoframeControl1,
    AmdHdmiGeneralControl,
    AmdAfmt60958Control1,
    AmdAfmt60958Control2);

  TAmdAudioRead = function(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt): LongWord;
  TAmdAudioWrite = procedure(Context: Pointer; Register: TAmdAudioRegister; Instance: LongInt; Value: LongWord);

  TAmdAudioRegisters = record
    Context: Pointer;
    Read: TAmdAudioRead;
    Write: TAmdAudioWrite;
    { The chip's DCCG_AUDIO_DTO_SEL mask ($70, or $30 on DCN 3.0 and 4.1). }
    DtoSelectMask: LongWord;
    { The AFMT has afmt31_poweron and afmt31_powerdown (DCN 3.1.4); the
      others' afmt3_se_audio_setup takes the forced power-off away. }
    AfmtPowerRoutines: Boolean;
  end;

  TAmdAudioSignal = (AmdAudioDisplayPort, AmdAudioHdmi);

  TAmdAudioOutput = record
    Endpoint: LongInt;
    { The DIG: its stream encoder and AFMT. }
    Encoder: LongInt;
    { The timing generator (DTO0's source for HDMI). }
    TimingGenerator: LongInt;
    Signal: TAmdAudioSignal;
    { The mode, for HDMI's bandwidth check, ACR and DTO; BitsPerColour
      (8, 10, 12 or 16) picks the ACR table as the colour depth does. }
    PixelClock100Hz: LongWord;
    HorizontalTotal: LongWord;
    HorizontalActive: LongWord;
    VerticalActive: LongWord;
    Refresh: LongWord;
    BitsPerColour: LongWord;
    { DisplayPort's reference clock (DTO1's module), in kHz. }
    DpReferenceClockKhz: LongWord;
  end;

const
  { Indices of the endpoint's registers (dce_11_0_d.h's ix names). }
  AzChannelSpeaker = $25;
  AzAcpData = $27;
  AzAudioDescriptor0 = $28;
  AzLipSync = $37;
  AzHighBitRate = $38;
  AzSinkInfo0 = $3A;
  AzHotPlugControl = $54;
  AzConfigurationDefault = $56;

  AzHotPlugClockGatingDisable = $00000001;
  AzHotPlugAudioEnabled = $80000000;

  { The port ids Linux writes when the sink has no container id. }
  AmdAudioPortId0 = $5558859E;
  AmdAudioPortId1 = $0D989449;
  AmdAudioDtoPhase = 24 * 10000;

type
  { struct audio_clock_info: the HDMI audio clock regeneration's N and
    CTS for each base rate at a pixel clock. }
  TAmdAudioClockInfo = record
    PixelClock10Khz: LongWord;
    N32: LongWord;
    Cts32: LongWord;
    N44: LongWord;
    Cts44: LongWord;
    N48: LongWord;
    Cts48: LongWord;
  end;

{ get_audio_clock_info: the table entry of the exact pixel clock (in
  10 kHz) for the colour depth, or the HDMI specification's "other"
  (CTS the pixel clock in kHz, N 4096/6272/6144). }
function AmdAudioClockInfo(BitsPerColour, PixelClock100Hz: LongWord): TAmdAudioClockInfo;

procedure AmdAudioHardwareInit(constref Registers: TAmdAudioRegisters; Endpoint: LongInt);
procedure AmdAudioEnable(constref Registers: TAmdAudioRegisters; constref Output: TAmdAudioOutput;
  constref Eld: TEld);
procedure AmdAudioDisable(constref Registers: TAmdAudioRegisters; constref Output: TAmdAudioOutput);

{ The endpoint's registers, through its index and data pair. }
function ReadAzEndpoint(constref Registers: TAmdAudioRegisters; Endpoint: LongInt; Index: LongWord): LongWord;
procedure WriteAzEndpoint(constref Registers: TAmdAudioRegisters; Endpoint: LongInt; Index, Value: LongWord);
{ The AFMT channels a speaker allocation needs (speakers_to_channels). }
function AmdAudioChannels(SpeakerAllocation: Byte): LongWord;
{ An endpoint the board has wired (its configuration default's port
  connectivity is not "none"). }
function AmdAudioEndpointValid(constref Registers: TAmdAudioRegisters; Endpoint: LongInt): Boolean;

implementation

const
  AzEndpointIndexMask = $3FFF;
  AzRateCapabilitiesMask = $00000FFF;
  AzRateCapabilities = $70;
  AzClockStop = $40000000;
  AzEpss = $80000000;

  SpeakerAllocationMask = $7F;
  SpeakerHdmiConnection = $10000;
  SpeakerDpConnection = $20000;
  SpeakerLfePlaybackLevelMask = $3000000;
  SpeakerExtraConnectionShift = 18;
  SpeakerExtraConnectionMask = $FC0000;
  AcpSupportsAi = $40;
  DescriptorMaxChannelsMask = $7;
  DescriptorFrequenciesShift = 8;
  DescriptorFrequenciesMask = $FF00;
  DescriptorByte2Shift = 16;
  DescriptorByte2Mask = $FF0000;
  DescriptorStereoFrequenciesShift = 24;
  DescriptorStereoFrequenciesMask = $FF000000;
  HighBitRateCapable = $1;
  VideoLipSyncMask = $FF;
  AudioLipSyncMask = $FF00;
  SinkDescriptionLengthMask = $FF;
  ConfigurationPortConnectivityShift = 30;

  FormatCount = 14;
  FormatLinearPcm = 1;
  FormatAc3 = 2;
  FormatOneBitAudio = 9;
  FormatDst = 13;
  Rate88200 = $08;
  Rate96000 = $10;
  Rate176400 = $20;
  Rate192000 = $40;
  MaximumNameCharacters = 18;
  StreamFormatsAc3 = $05;

  DtoZeroSourceMask = $7;
  DtoSelectShift = 4;
  DtoTwoUse512FbrDto = $100000;

  AfmtAudioClockEnable = $1;
  DpSecStreamEnable = $1;
  DpSecAspEnable = $10;
  DpSecAtpEnable = $100;
  DpSecAipEnable = $1000;
  DpSecAcmEnable = $10000;
  DpSecAudioNMask = $00FFFFFF;
  DpSecAudioNDefault = $8000;
  DpSecTimestampAutoCalculate = 1;
  AfmtSampleSend = $1;
  Afmt60958ChannelStatusUpdate = $04000000;
  AfmtLayoutOverride = $1;
  AfmtChannelEnableMask = $FF00;
  AfmtChannelEnableShift = 8;
  Afmt60958OsfOverride = $10000000;
  AfmtAudioInfoUpdate = $80;
  Afmt60958ClockAccuracyMask = $30000000;
  AfmtAudioSourceSelectMask = $7;
  AfmtMemoryPowerDisable = $1;
  AfmtMemoryPowerForceMask = $30;
  AfmtMemoryPowerForceShift = 4;
  Afmt60958ChannelNumberLeftMask = $00F00000;
  Afmt60958ChannelNumberLeftShift = 20;
  Afmt60958ChannelNumberRightMask = $00F00000;
  Afmt60958ChannelNumberRightShift = 20;
  { AFMT_60958_2's CHANNEL_NUMBER_2 to _7, four bits each from bit 0. }
  Afmt60958ChannelNumbers2To7Mask = $00FFFFFF;
  Afmt60958ChannelNumbers2To7 = $00876543;
  HdmiAudioDelayEnableMask = $00000030;
  HdmiAudioDelayEnableShift = 4;
  HdmiAcrAutoSend = $00001000;
  HdmiAcrSource = $00000100;
  HdmiAcrAudioPriority = $80000000;
  HdmiAcrCtsMask = $FFFFF000;
  HdmiAcrCtsShift = 12;
  HdmiAcrNMask = $000FFFFF;
  HdmiAudioInfoSend = $00000010;
  HdmiAudioInfoLineMask = $00003F00;
  HdmiAudioInfoLineShift = 8;
  { VBI_LINE_0 + 2. }
  HdmiAudioInfoLine = 2;
  HdmiGeneralControlAvMute = $00000001;

  { dcn10_stream_encoder.c's audio_clock_info_table, _36bpc and _48bpc. }
  AudioClocks24: array[0..15] of TAmdAudioClockInfo = (
    (PixelClock10Khz: 2517; N32: 4576; Cts32: 28125; N44: 7007; Cts44: 31250; N48: 6864; Cts48: 28125),
    (PixelClock10Khz: 2518; N32: 4576; Cts32: 28125; N44: 7007; Cts44: 31250; N48: 6864; Cts48: 28125),
    (PixelClock10Khz: 2520; N32: 4096; Cts32: 25200; N44: 6272; Cts44: 28000; N48: 6144; Cts48: 25200),
    (PixelClock10Khz: 2700; N32: 4096; Cts32: 27000; N44: 6272; Cts44: 30000; N48: 6144; Cts48: 27000),
    (PixelClock10Khz: 2702; N32: 4096; Cts32: 27027; N44: 6272; Cts44: 30030; N48: 6144; Cts48: 27027),
    (PixelClock10Khz: 2703; N32: 4096; Cts32: 27027; N44: 6272; Cts44: 30030; N48: 6144; Cts48: 27027),
    (PixelClock10Khz: 5400; N32: 4096; Cts32: 54000; N44: 6272; Cts44: 60000; N48: 6144; Cts48: 54000),
    (PixelClock10Khz: 5405; N32: 4096; Cts32: 54054; N44: 6272; Cts44: 60060; N48: 6144; Cts48: 54054),
    (PixelClock10Khz: 7417; N32: 11648; Cts32: 210937; N44: 17836; Cts44: 234375; N48: 11648; Cts48: 140625),
    (PixelClock10Khz: 7425; N32: 4096; Cts32: 74250; N44: 6272; Cts44: 82500; N48: 6144; Cts48: 74250),
    (PixelClock10Khz: 14835; N32: 11648; Cts32: 421875; N44: 8918; Cts44: 234375; N48: 5824; Cts48: 140625),
    (PixelClock10Khz: 14850; N32: 4096; Cts32: 148500; N44: 6272; Cts44: 165000; N48: 6144; Cts48: 148500),
    (PixelClock10Khz: 29670; N32: 5824; Cts32: 421875; N44: 4459; Cts44: 234375; N48: 5824; Cts48: 281250),
    (PixelClock10Khz: 29700; N32: 3072; Cts32: 222750; N44: 4704; Cts44: 247500; N48: 5120; Cts48: 247500),
    (PixelClock10Khz: 59340; N32: 5824; Cts32: 843750; N44: 8918; Cts44: 937500; N48: 5824; Cts48: 562500),
    (PixelClock10Khz: 59400; N32: 3072; Cts32: 445500; N44: 9408; Cts44: 990000; N48: 6144; Cts48: 594000));
  AudioClocks36: array[0..13] of TAmdAudioClockInfo = (
    (PixelClock10Khz: 2517; N32: 9152; Cts32: 84375; N44: 7007; Cts44: 48875; N48: 9152; Cts48: 56250),
    (PixelClock10Khz: 2518; N32: 9152; Cts32: 84375; N44: 7007; Cts44: 48875; N48: 9152; Cts48: 56250),
    (PixelClock10Khz: 2520; N32: 4096; Cts32: 37800; N44: 6272; Cts44: 42000; N48: 6144; Cts48: 37800),
    (PixelClock10Khz: 2700; N32: 4096; Cts32: 40500; N44: 6272; Cts44: 45000; N48: 6144; Cts48: 40500),
    (PixelClock10Khz: 2702; N32: 8192; Cts32: 81081; N44: 6272; Cts44: 45045; N48: 8192; Cts48: 54054),
    (PixelClock10Khz: 2703; N32: 8192; Cts32: 81081; N44: 6272; Cts44: 45045; N48: 8192; Cts48: 54054),
    (PixelClock10Khz: 5400; N32: 4096; Cts32: 81000; N44: 6272; Cts44: 90000; N48: 6144; Cts48: 81000),
    (PixelClock10Khz: 5405; N32: 4096; Cts32: 81081; N44: 6272; Cts44: 90090; N48: 6144; Cts48: 81081),
    (PixelClock10Khz: 7417; N32: 11648; Cts32: 316406; N44: 17836; Cts44: 351562; N48: 11648; Cts48: 210937),
    (PixelClock10Khz: 7425; N32: 4096; Cts32: 111375; N44: 6272; Cts44: 123750; N48: 6144; Cts48: 111375),
    (PixelClock10Khz: 14835; N32: 11648; Cts32: 632812; N44: 17836; Cts44: 703125; N48: 11648; Cts48: 421875),
    (PixelClock10Khz: 14850; N32: 4096; Cts32: 222750; N44: 6272; Cts44: 247500; N48: 6144; Cts48: 222750),
    (PixelClock10Khz: 29670; N32: 5824; Cts32: 632812; N44: 8918; Cts44: 703125; N48: 5824; Cts48: 421875),
    (PixelClock10Khz: 29700; N32: 4096; Cts32: 445500; N44: 4704; Cts44: 371250; N48: 5120; Cts48: 371250));
  AudioClocks48: array[0..13] of TAmdAudioClockInfo = (
    (PixelClock10Khz: 2517; N32: 4576; Cts32: 56250; N44: 7007; Cts44: 62500; N48: 6864; Cts48: 56250),
    (PixelClock10Khz: 2518; N32: 4576; Cts32: 56250; N44: 7007; Cts44: 62500; N48: 6864; Cts48: 56250),
    (PixelClock10Khz: 2520; N32: 4096; Cts32: 50400; N44: 6272; Cts44: 56000; N48: 6144; Cts48: 50400),
    (PixelClock10Khz: 2700; N32: 4096; Cts32: 54000; N44: 6272; Cts44: 60000; N48: 6144; Cts48: 54000),
    (PixelClock10Khz: 2702; N32: 4096; Cts32: 54054; N44: 6267; Cts44: 60060; N48: 8192; Cts48: 54054),
    (PixelClock10Khz: 2703; N32: 4096; Cts32: 54054; N44: 6272; Cts44: 60060; N48: 8192; Cts48: 54054),
    (PixelClock10Khz: 5400; N32: 4096; Cts32: 108000; N44: 6272; Cts44: 120000; N48: 6144; Cts48: 108000),
    (PixelClock10Khz: 5405; N32: 4096; Cts32: 108108; N44: 6272; Cts44: 120120; N48: 6144; Cts48: 108108),
    (PixelClock10Khz: 7417; N32: 11648; Cts32: 421875; N44: 17836; Cts44: 468750; N48: 11648; Cts48: 281250),
    (PixelClock10Khz: 7425; N32: 4096; Cts32: 148500; N44: 6272; Cts44: 165000; N48: 6144; Cts48: 148500),
    (PixelClock10Khz: 14835; N32: 11648; Cts32: 843750; N44: 8918; Cts44: 468750; N48: 11648; Cts48: 281250),
    (PixelClock10Khz: 14850; N32: 4096; Cts32: 297000; N44: 6272; Cts44: 330000; N48: 6144; Cts48: 297000),
    (PixelClock10Khz: 29670; N32: 5824; Cts32: 843750; N44: 4459; Cts44: 468750; N48: 5824; Cts48: 562500),
    (PixelClock10Khz: 29700; N32: 3072; Cts32: 445500; N44: 4704; Cts44: 495000; N48: 5120; Cts48: 495000));

function ReadAzEndpoint(constref Registers: TAmdAudioRegisters; Endpoint: LongInt; Index: LongWord): LongWord;
begin
  Registers.Write(Registers.Context, AmdAzEndpointIndex, Endpoint, Index and AzEndpointIndexMask);
  Result := Registers.Read(Registers.Context, AmdAzEndpointData, Endpoint);
end;

procedure WriteAzEndpoint(constref Registers: TAmdAudioRegisters; Endpoint: LongInt; Index, Value: LongWord);
begin
  Registers.Write(Registers.Context, AmdAzEndpointIndex, Endpoint, Index and AzEndpointIndexMask);
  Registers.Write(Registers.Context, AmdAzEndpointData, Endpoint, Value);
end;

{ REG_UPDATE: read, the fields replaced, written (always). }
procedure Update(constref Registers: TAmdAudioRegisters; Register: TAmdAudioRegister; Instance: LongInt;
  Clear, Bits: LongWord);
var
  Value: LongWord;
begin
  Value := Registers.Read(Registers.Context, Register, Instance);
  Registers.Write(Registers.Context, Register, Instance, (Value and not Clear) or (Bits and Clear));
end;

function AmdAudioEndpointValid(constref Registers: TAmdAudioRegisters; Endpoint: LongInt): Boolean;
begin
  Result := (ReadAzEndpoint(Registers, Endpoint, AzConfigurationDefault) shr ConfigurationPortConnectivityShift) <> 1;
end;

procedure AmdAudioHardwareInit(constref Registers: TAmdAudioRegisters; Endpoint: LongInt);
var
  Value: LongWord;
begin
  if Endpoint <> 0 then
    Exit;
  Value := ReadAzEndpoint(Registers, Endpoint, AzHotPlugControl) or AzHotPlugClockGatingDisable;
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value);
  Update(Registers, AmdAzSupportedSizeRates, 0, AzRateCapabilitiesMask, AzRateCapabilities);
  Update(Registers, AmdAzPowerStates, 0, AzClockStop or AzEpss, AzClockStop or AzEpss);
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value and not AzHotPlugClockGatingDisable);
end;

function AmdAudioChannels(SpeakerAllocation: Byte): LongWord;
const
  FrontLeftRight = $01;
  Lfe = $02;
  FrontCentre = $04;
  RearLeftRight = $08;
  RearCentre = $10;
  FrontLeftRightCentre = $20;
  RearLeftRightCentre = $40;
begin
  Result := 0;
  if (SpeakerAllocation and FrontLeftRight) <> 0 then
    Result := Result or $03;
  if (SpeakerAllocation and Lfe) <> 0 then
    Result := Result or $04;
  if (SpeakerAllocation and FrontCentre) <> 0 then
    Result := Result or $08;
  if (SpeakerAllocation and RearLeftRight) <> 0 then
    Result := Result or $30
  else if (SpeakerAllocation and RearCentre) <> 0 then
    Result := Result or $10;
  { The rear centre's channel 7 (with rear left and right) is taken by
    the front or rear left/right centre pair, which Linux assigns after
    it: those two channels are the pair's. }
  if (SpeakerAllocation and (FrontLeftRightCentre or RearLeftRightCentre)) <> 0 then
    Result := Result or $C0;
end;

{ --- The audio info from the ELD --------------------------------------------- }

type
  TAudioMode = record
    Format: LongWord;
    Channels: LongWord;
    Rates: LongWord;
    SampleSize: LongWord;
  end;

  TAudioInfo = record
    SpeakerFlags: LongWord;
    ManufacturerId: LongWord;
    ProductId: LongWord;
    Name: array[0..19] of Char;
    ModeCount: LongInt;
    Modes: array[0..MaximumShortAudioDescriptors - 1] of TAudioMode;
  end;

procedure AudioInfoOf(constref Eld: TEld; out Info: TAudioInfo);
var
  NameLength: LongWord;
  SadOffset: LongWord;
  Index: LongInt;
begin
  Info.SpeakerFlags := Eld.Bytes[EldSpeakerOffset];
  Info.ManufacturerId := Eld.Bytes[EldManufacturerOffset] or (LongWord(Eld.Bytes[EldManufacturerOffset + 1]) shl 8);
  Info.ProductId := Eld.Bytes[EldProductOffset] or (LongWord(Eld.Bytes[EldProductOffset + 1]) shl 8);
  for Index := 0 to High(Info.Name) do
    Info.Name[Index] := #0;
  EldMonitorName(Eld, @Info.Name[0], Length(Info.Name));
  NameLength := EldMonitorNameLength(Eld);
  SadOffset := EldMonitorNameOffset + NameLength;
  Info.ModeCount := EldSadCount(Eld);
  for Index := 0 to Info.ModeCount - 1 do
  begin
    Info.Modes[Index].Format := (Eld.Bytes[SadOffset + LongWord(Index) * 3] shr 3) and $F;
    Info.Modes[Index].Channels := (Eld.Bytes[SadOffset + LongWord(Index) * 3] and 7) + 1;
    Info.Modes[Index].Rates := Eld.Bytes[SadOffset + LongWord(Index) * 3 + 1];
    Info.Modes[Index].SampleSize := Eld.Bytes[SadOffset + LongWord(Index) * 3 + 2];
  end;
end;

{ is_audio_format_supported: the format's mode with the most channels. }
function FindMode(constref Info: TAudioInfo; Format: LongWord; out Found: LongInt): Boolean;
var
  Index: LongInt;
begin
  Found := -1;
  for Index := 0 to Info.ModeCount - 1 do
    if Info.Modes[Index].Format = Format then
      if (Found < 0) or (Info.Modes[Index].Channels > Info.Modes[Found].Channels) then
        Found := Index;
  Result := Found >= 0;
end;

{ check_audio_bandwidth_hdmi (DisplayPort 8b/10b SST keeps every rate). }
function LimitRates(constref Output: TAmdAudioOutput; Channels, Rates: LongWord): LongWord;
var
  Samples: QWord;
  HorizontalBlank: LongInt;
  LimitTo48: Boolean;
  LimitTo88: Boolean;
  LimitTo96: Boolean;
  LimitTo176: Boolean;
begin
  Result := Rates;
  if Output.Signal <> AmdAudioHdmi then
    Exit;
  LimitTo48 := False;
  LimitTo88 := False;
  LimitTo96 := False;
  LimitTo176 := False;
  if Channels > 2 then
  begin
    { Progressive, no pixel repetition. }
    if (Output.PixelClock100Hz <= 270000) and (Output.VerticalActive <= 576) then
      LimitTo48 := True
    else if (Output.PixelClock100Hz <= 540000) and (Output.VerticalActive <= 576) then
      LimitTo176 := True;
  end;
  HorizontalBlank := LongInt(Output.HorizontalTotal) - LongInt(Output.HorizontalActive);
  HorizontalBlank := HorizontalBlank - 58 - 16;
  if HorizontalBlank < 0 then
    HorizontalBlank := 0;
  Samples := QWord(HorizontalBlank) * 10 div 32 * Output.VerticalActive * Output.Refresh div 10;
  case Output.BitsPerColour of
    10: Samples := Samples * 5;
    12: Samples := Samples * 6;
  else
    Samples := Samples * 4;
  end;
  Samples := Samples div 4;
  if Samples < 88200 then
    LimitTo48 := True
  else if Samples < 96000 then
    LimitTo88 := True
  else if Samples < 176400 then
    LimitTo96 := True
  else if Samples < 192000 then
    LimitTo176 := True;
  if LimitTo176 then
    Result := Result and not LongWord(Rate192000);
  if LimitTo96 then
    Result := Result and not LongWord(Rate192000 or Rate176400);
  if LimitTo88 then
    Result := Result and not LongWord(Rate192000 or Rate176400 or Rate96000);
  if LimitTo48 then
    Result := Result and not LongWord(Rate192000 or Rate176400 or Rate96000 or Rate88200);
end;

{ dce_aud_az_configure. }
procedure ConfigureEndpoint(constref Registers: TAmdAudioRegisters; constref Output: TAmdAudioOutput;
  constref Info: TAudioInfo);
var
  Endpoint: LongInt;
  Value: LongWord;
  Field: LongWord;
  FormatIndex: LongWord;
  Format: LongWord;
  Found: LongInt;
  Rates: LongWord;
  Byte2: LongWord;
  Channels: LongWord;
  Ac3: Boolean;
  NameLength: LongWord;
  Group: LongInt;
  Slot: LongInt;
begin
  Endpoint := Output.Endpoint;
  Value := ReadAzEndpoint(Registers, Endpoint, AzHotPlugControl) or AzHotPlugClockGatingDisable;
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value);

  Value := ReadAzEndpoint(Registers, Endpoint, AzChannelSpeaker);
  Value := (Value and not LongWord(SpeakerAllocationMask)) or (Info.SpeakerFlags and SpeakerAllocationMask);
  Value := Value and not LongWord(SpeakerLfePlaybackLevelMask or SpeakerHdmiConnection or SpeakerDpConnection);
  Field := ((Value and SpeakerExtraConnectionMask) shr SpeakerExtraConnectionShift) and not LongWord(1);
  Value := (Value and not LongWord(SpeakerExtraConnectionMask)) or (Field shl SpeakerExtraConnectionShift);
  if Output.Signal = AmdAudioHdmi then
    Value := Value or SpeakerHdmiConnection
  else
    Value := Value or SpeakerDpConnection;
  WriteAzEndpoint(Registers, Endpoint, AzChannelSpeaker, Value);

  Value := ReadAzEndpoint(Registers, Endpoint, AzAcpData) and not LongWord(AcpSupportsAi);
  if (Info.SpeakerFlags and $80) <> 0 then
    Value := Value or AcpSupportsAi;
  WriteAzEndpoint(Registers, Endpoint, AzAcpData, Value);

  Ac3 := False;
  for FormatIndex := 0 to FormatCount - 1 do
  begin
    Format := FormatIndex + 1;
    if (Format = FormatOneBitAudio) or (Format = FormatDst) then
      Continue;
    Value := 0;
    if FindMode(Info, Format, Found) then
    begin
      Rates := Info.Modes[Found].Rates;
      Channels := Info.Modes[Found].Channels;
      Byte2 := 0;
      if Format = FormatLinearPcm then
      begin
        Rates := LimitRates(Output, Channels, Rates);
        Byte2 := Info.Modes[Found].SampleSize;
        Value := Value or ((Rates shl DescriptorStereoFrequenciesShift) and DescriptorStereoFrequenciesMask);
      end
      else if Format = FormatAc3 then
        Ac3 := True;
      Value := Value or ((Channels - 1) and DescriptorMaxChannelsMask) or
        ((Rates shl DescriptorFrequenciesShift) and DescriptorFrequenciesMask) or
        ((Byte2 shl DescriptorByte2Shift) and DescriptorByte2Mask);
    end;
    WriteAzEndpoint(Registers, Endpoint, AzAudioDescriptor0 + FormatIndex, Value);
  end;
  if Ac3 then
    Registers.Write(Registers.Context, AmdAzStreamFormats, 0, StreamFormatsAc3);

  { High bit rate: 192 kHz over 8 channels fits. }
  Value := ReadAzEndpoint(Registers, Endpoint, AzHighBitRate) and not LongWord(HighBitRateCapable);
  if (LimitRates(Output, 8, Rate192000) and Rate192000) <> 0 then
    Value := Value or HighBitRateCapable;
  WriteAzEndpoint(Registers, Endpoint, AzHighBitRate, Value);

  { Lip sync: the video latency, then the audio latency (0 here: DC
    reads them from HDMI's vendor block, DisplayPort sinks have none). }
  Value := ReadAzEndpoint(Registers, Endpoint, AzLipSync) and not LongWord(VideoLipSyncMask);
  WriteAzEndpoint(Registers, Endpoint, AzLipSync, Value);
  Value := ReadAzEndpoint(Registers, Endpoint, AzLipSync) and not LongWord(AudioLipSyncMask);
  WriteAzEndpoint(Registers, Endpoint, AzLipSync, Value);

  WriteAzEndpoint(Registers, Endpoint, AzSinkInfo0, (Info.ManufacturerId and $FFFF) or (Info.ProductId shl 16));
  NameLength := 0;
  repeat
    Inc(NameLength);
  until (Info.Name[NameLength - 1] = #0) or (NameLength >= MaximumNameCharacters);
  WriteAzEndpoint(Registers, Endpoint, AzSinkInfo0 + 1, NameLength and SinkDescriptionLengthMask);
  WriteAzEndpoint(Registers, Endpoint, AzSinkInfo0 + 2, AmdAudioPortId0);
  WriteAzEndpoint(Registers, Endpoint, AzSinkInfo0 + 3, AmdAudioPortId1);
  { SINK_INFO4..8: the name, four characters a register, 18 in all. }
  for Group := 0 to 4 do
  begin
    Value := 0;
    for Slot := 0 to 3 do
      if (Group * 4 + Slot < MaximumNameCharacters) then
        Value := Value or (LongWord(Ord(Info.Name[Group * 4 + Slot])) shl (Slot * 8));
    WriteAzEndpoint(Registers, Endpoint, AzSinkInfo0 + 4 + LongWord(Group), Value);
  end;

  Value := ReadAzEndpoint(Registers, Endpoint, AzHotPlugControl) and not LongWord(AzHotPlugClockGatingDisable);
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value);
end;

{ dce_aud_wall_dto_setup. }
procedure SetUpDto(constref Registers: TAmdAudioRegisters; constref Output: TAmdAudioOutput);
begin
  if Output.Signal = AmdAudioHdmi then
  begin
    Update(Registers, AmdDtoSource, 0, DtoZeroSourceMask or Registers.DtoSelectMask, LongWord(Output.TimingGenerator));
    Update(Registers, AmdDto0Module, 0, $FFFFFFFF, Output.PixelClock100Hz);
    Update(Registers, AmdDto0Phase, 0, $FFFFFFFF, AmdAudioDtoPhase);
  end
  else
  begin
    Update(Registers, AmdDtoSource, 0, Registers.DtoSelectMask, 1 shl DtoSelectShift);
    Update(Registers, AmdDto1Module, 0, $FFFFFFFF, Output.DpReferenceClockKhz * 10);
    Update(Registers, AmdDto1Phase, 0, $FFFFFFFF, AmdAudioDtoPhase);
    Update(Registers, AmdDtoSource, 0, DtoTwoUse512FbrDto, DtoTwoUse512FbrDto);
  end;
end;

procedure EnableEndpoint(constref Registers: TAmdAudioRegisters; Endpoint: LongInt);
var
  Value: LongWord;
begin
  Value := ReadAzEndpoint(Registers, Endpoint, AzHotPlugControl) or AzHotPlugClockGatingDisable or
    AzHotPlugAudioEnabled;
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value);
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value and not AzHotPlugClockGatingDisable);
end;

procedure DisableEndpoint(constref Registers: TAmdAudioRegisters; Endpoint: LongInt);
var
  Value: LongWord;
begin
  Value := ReadAzEndpoint(Registers, Endpoint, AzHotPlugControl) or AzHotPlugClockGatingDisable;
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value);
  Value := Value and not AzHotPlugAudioEnabled;
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value);
  WriteAzEndpoint(Registers, Endpoint, AzHotPlugControl, Value and not AzHotPlugClockGatingDisable);
  ReadAzEndpoint(Registers, Endpoint, AzHotPlugControl);
end;

{ afmt31_poweron / afmt31_powerdown (DCN 3.1.4 sets the AFMT's memory
  low power option); nothing where the AFMT has no such routines. }
procedure PowerAfmt(constref Registers: TAmdAudioRegisters; Encoder: LongInt; PowerOn: Boolean);
begin
  if not Registers.AfmtPowerRoutines then
    Exit;
  if PowerOn then
    Update(Registers, AmdAfmtMemoryPower, Encoder, AfmtMemoryPowerDisable or AfmtMemoryPowerForceMask,
      AfmtMemoryPowerDisable)
  else
    Update(Registers, AmdAfmtMemoryPower, Encoder, AfmtMemoryPowerDisable or AfmtMemoryPowerForceMask,
      1 shl AfmtMemoryPowerForceShift);
end;

procedure MuteAudio(constref Registers: TAmdAudioRegisters; Encoder: LongInt; Mute: Boolean);
begin
  PowerAfmt(Registers, Encoder, not Mute);
  if Mute then
    Update(Registers, AmdAfmtAudioPacketControl, Encoder, AfmtSampleSend, 0)
  else
    Update(Registers, AmdAfmtAudioPacketControl, Encoder, AfmtSampleSend, AfmtSampleSend);
end;

function SearchClocks(const Table: array of TAmdAudioClockInfo; PixelClock10Khz: LongWord;
  out Info: TAmdAudioClockInfo): Boolean;
var
  Index: LongInt;
begin
  for Index := 0 to High(Table) do
  begin
    if Table[Index].PixelClock10Khz > PixelClock10Khz then
      Break;
    if Table[Index].PixelClock10Khz = PixelClock10Khz then
    begin
      Info := Table[Index];
      Exit(True);
    end;
  end;
  Result := False;
end;

function AmdAudioClockInfo(BitsPerColour, PixelClock100Hz: LongWord): TAmdAudioClockInfo;
var
  Found: Boolean;
begin
  case BitsPerColour of
    16: Found := SearchClocks(AudioClocks48, PixelClock100Hz div 100, Result);
    12: Found := SearchClocks(AudioClocks36, PixelClock100Hz div 100, Result);
  else
    Found := SearchClocks(AudioClocks24, PixelClock100Hz div 100, Result);
  end;
  if Found then
    Exit;
  Result.PixelClock10Khz := PixelClock100Hz div 100;
  Result.Cts32 := PixelClock100Hz div 10;
  Result.Cts44 := PixelClock100Hz div 10;
  Result.Cts48 := PixelClock100Hz div 10;
  Result.N32 := 4096;
  Result.N44 := 6272;
  Result.N48 := 6144;
end;

{ enc1_se_enable_audio_clock (the clock-on wait is commented out in
  Linux too). }
procedure EnableAudioClock(constref Registers: TAmdAudioRegisters; Encoder: LongInt; Enable: Boolean);
begin
  if Enable then
    Update(Registers, AmdAfmtControl, Encoder, AfmtAudioClockEnable, AfmtAudioClockEnable)
  else
    Update(Registers, AmdAfmtControl, Encoder, AfmtAudioClockEnable, 0);
end;

{ enc3_se_setup_hdmi_audio with afmt3_setup_hdmi_audio. }
procedure SetUpHdmiAudio(constref Registers: TAmdAudioRegisters; constref Output: TAmdAudioOutput);
var
  Encoder: LongInt;
  Clocks: TAmdAudioClockInfo;
begin
  Encoder := Output.Encoder;
  PowerAfmt(Registers, Encoder, True);
  Update(Registers, AmdAfmtAudioPacketControl, Encoder, Afmt60958ChannelStatusUpdate, Afmt60958ChannelStatusUpdate);
  Update(Registers, AmdAfmtAudioPacketControl2, Encoder, AfmtLayoutOverride or Afmt60958OsfOverride, 0);
  Update(Registers, AmdAfmt60958Control0, Encoder, Afmt60958ChannelNumberLeftMask or Afmt60958ClockAccuracyMask,
    1 shl Afmt60958ChannelNumberLeftShift);
  Update(Registers, AmdAfmt60958Control1, Encoder, Afmt60958ChannelNumberRightMask,
    2 shl Afmt60958ChannelNumberRightShift);
  Update(Registers, AmdAfmt60958Control2, Encoder, Afmt60958ChannelNumbers2To7Mask, Afmt60958ChannelNumbers2To7);
  Update(Registers, AmdHdmiAudioPacketControl, Encoder, HdmiAudioDelayEnableMask, 1 shl HdmiAudioDelayEnableShift);
  Update(Registers, AmdHdmiAcrPacketControl, Encoder, HdmiAcrAutoSend or HdmiAcrSource or HdmiAcrAudioPriority,
    HdmiAcrAutoSend);
  Clocks := AmdAudioClockInfo(Output.BitsPerColour, Output.PixelClock100Hz);
  Update(Registers, AmdHdmiAcr32Cts, Encoder, HdmiAcrCtsMask, Clocks.Cts32 shl HdmiAcrCtsShift);
  Update(Registers, AmdHdmiAcr32N, Encoder, HdmiAcrNMask, Clocks.N32);
  Update(Registers, AmdHdmiAcr44Cts, Encoder, HdmiAcrCtsMask, Clocks.Cts44 shl HdmiAcrCtsShift);
  Update(Registers, AmdHdmiAcr44N, Encoder, HdmiAcrNMask, Clocks.N44);
  Update(Registers, AmdHdmiAcr48Cts, Encoder, HdmiAcrCtsMask, Clocks.Cts48 shl HdmiAcrCtsShift);
  Update(Registers, AmdHdmiAcr48N, Encoder, HdmiAcrNMask, Clocks.N48);
end;

{ The audio part of enc3_stream_encoder_hdmi_set_stream_attribute
  (Linux writes it with the mode; the mode here is the firmware's, so it
  is written when the audio starts): the audio InfoFrame sent, its
  double-buffered registers taken at once, on line 2, AVMUTE off. }
procedure StartHdmiAudioInfoFrame(constref Registers: TAmdAudioRegisters; Encoder: LongInt);
begin
  Update(Registers, AmdHdmiInfoframeControl0, Encoder, HdmiAudioInfoSend, HdmiAudioInfoSend);
  Update(Registers, AmdAfmtInfoframeControl0, Encoder, AfmtAudioInfoUpdate, AfmtAudioInfoUpdate);
  Update(Registers, AmdHdmiInfoframeControl1, Encoder, HdmiAudioInfoLineMask,
    HdmiAudioInfoLine shl HdmiAudioInfoLineShift);
  Update(Registers, AmdHdmiGeneralControl, Encoder, HdmiGeneralControlAvMute, 0);
end;

procedure AmdAudioEnable(constref Registers: TAmdAudioRegisters; constref Output: TAmdAudioOutput;
  constref Eld: TEld);
var
  Info: TAudioInfo;
  Encoder: LongInt;
begin
  AudioInfoOf(Eld, Info);
  Encoder := Output.Encoder;
  if Output.Signal = AmdAudioHdmi then
  begin
    { setup_audio_output: enc3_se_hdmi_audio_setup. }
    StartHdmiAudioInfoFrame(Registers, Encoder);
    EnableAudioClock(Registers, Encoder, True);
    SetUpHdmiAudio(Registers, Output);
  end;
  { afmt3_se_audio_setup (an AFMT with its power routines leaves its
    memory's forced power-off to them). }
  Registers.Write(Registers.Context, AmdAfmtAudioSourceControl, Encoder,
    LongWord(Output.Endpoint) and AfmtAudioSourceSelectMask);
  Update(Registers, AmdAfmtAudioPacketControl2, Encoder, AfmtChannelEnableMask,
    AmdAudioChannels(Info.SpeakerFlags) shl AfmtChannelEnableShift);
  if not Registers.AfmtPowerRoutines then
    Update(Registers, AmdAfmtMemoryPower, Encoder, AfmtMemoryPowerForceMask, 0);
  ConfigureEndpoint(Registers, Output, Info);
  SetUpDto(Registers, Output);
  EnableEndpoint(Registers, Output.Endpoint);
  if Output.Signal = AmdAudioDisplayPort then
  begin
    { enc3_se_dp_audio_enable. }
    EnableAudioClock(Registers, Encoder, True);
    Registers.Write(Registers.Context, AmdDpSecAudioN, Encoder, DpSecAudioNDefault and DpSecAudioNMask);
    Registers.Write(Registers.Context, AmdDpSecTimestamp, Encoder, DpSecTimestampAutoCalculate);
    PowerAfmt(Registers, Encoder, True);
    Update(Registers, AmdAfmtAudioPacketControl, Encoder, Afmt60958ChannelStatusUpdate, Afmt60958ChannelStatusUpdate);
    Update(Registers, AmdAfmtAudioPacketControl2, Encoder, AfmtLayoutOverride or Afmt60958OsfOverride, 0);
    Update(Registers, AmdAfmtInfoframeControl0, Encoder, AfmtAudioInfoUpdate, AfmtAudioInfoUpdate);
    Update(Registers, AmdAfmt60958Control0, Encoder, Afmt60958ClockAccuracyMask, 0);
    Update(Registers, AmdDpSecControl, Encoder, DpSecAspEnable, DpSecAspEnable);
    Update(Registers, AmdDpSecControl, Encoder, DpSecAtpEnable or DpSecAipEnable, DpSecAtpEnable or DpSecAipEnable);
    Update(Registers, AmdDpSecControl, Encoder, DpSecStreamEnable, DpSecStreamEnable);
  end;
  MuteAudio(Registers, Encoder, False);
end;

procedure AmdAudioDisable(constref Registers: TAmdAudioRegisters; constref Output: TAmdAudioOutput);
var
  Encoder: LongInt;
begin
  Encoder := Output.Encoder;
  MuteAudio(Registers, Encoder, True);
  if Output.Signal = AmdAudioDisplayPort then
  begin
    Update(Registers, AmdDpSecControl, Encoder,
      DpSecAspEnable or DpSecAtpEnable or DpSecAipEnable or DpSecAcmEnable or DpSecStreamEnable, 0);
    if Registers.Read(Registers.Context, AmdDpSecControl, Encoder) <> 0 then
      Update(Registers, AmdDpSecControl, Encoder, DpSecStreamEnable, DpSecStreamEnable);
  end
  else
    { enc1_se_hdmi_audio_disable. }
    PowerAfmt(Registers, Encoder, False);
  EnableAudioClock(Registers, Encoder, False);
  DisableEndpoint(Registers, Output.Endpoint);
end;

end.
