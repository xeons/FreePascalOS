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
  An HDMI or DisplayPort pin's stream set up as Linux's HDMI codec
  driver prepares a PCM (sound/hda/codecs/hdmi/hdmi.c's
  generic_hdmi_pcm_prepare and snd_hda_hdmi_setup_audio_infoframe,
  sound/hda/core/hdmi_chmap.c, atihdmi.c, eld.c):

  - what the monitor takes (snd_hdmi_eld_update_pcm_info): 32, 44.1
    and 48 kHz, 16 bits and two channels always, plus the rates, sizes
    and channels of its PCM short audio descriptors;
  - the pin's output amplifier unmuted (Haswell and later need it each
    time), the channel allocation (CA 0 for stereo), the converter's
    channel count when it differs, the eight channel slots
    (hdmi_channel_mapping for the CA: the standard slot verb, or AMD's
    multichannel verbs, paired before revision 3), the audio infoframe
    (rewritten only when what the pin sends is not it already: HDMI's
    84h 01h 0Ah with its checksum, DisplayPort's 84h 1Bh 44h; AMD
    takes the CA through its own verb instead), the pin out, the AMD
    converter's ramp rate (revision 3 on), the Intel converter's IEC
    coding type (not HBR), and the stream.
  - at the codec's start, AMD's pins get no downmix and (revision 3 on)
    the channel-wise remap mode (atihdmi_init).

  Only stereo PCM is set up (the outputs are 16-bit stereo at 48 kHz).
}
unit Drivers.HdAudio.HdmiStream;

{$mode objfpc}

interface

uses
  Graphics.Eld,
  Drivers.HdAudio.Verbs;

const
  VerbSetDipIndex = $730;
  VerbSetDipData = $731;
  VerbSetDipTransmit = $732;
  VerbGetDipData = $F31;
  VerbGetDipTransmit = $F32;
  VerbSetChannelSlot = $734;
  VerbGetChannelCount = $F2D;
  VerbGetDigitalConverter = $F0D;
  VerbSetDigitalConverter3 = $73E;
  VerbGetPinControl = $F07;
  AmdSetRampRate = $770;
  AmdSetChannelAllocation = $771;
  AmdSetDownmixInfo = $772;
  AmdSetMultichannel01 = $777;
  AmdSetMultichannelMode = $789;
  AmdGetHbrControl = $F7C;
  AmdSetHbrControl = $77C;
  DipTransmitDisable = $00;
  DipTransmitBest = $C0;
  WidgetHasOutputAmplifier = $4;
  WidgetHasStripe = $20;
  AmdMultichannelSingle = 1;
  AmdRampRateDefault = 180;
  { sizeof(union audio_infoframe): the HDMI frame's nine bytes. }
  InfoframeBytes = 9;

type
  { Standard: NVIDIA's and the others' (the pin out at each prepare,
    dyn_pin_out). }
  THdmiCodecKind = (HdmiCodecStandard, HdmiCodecIntel, HdmiCodecAmd);

  THdmiPinStream = record
    Pin: LongWord;
    Converter: LongWord;
    DisplayPort: Boolean;
    Kind: THdmiCodecKind;
    { AMD's codec revision 3 or later (full channel remapping). }
    AmdRevision3: Boolean;
    StreamTag: LongWord;
  end;

  TMonitorPcm = record
    { Rate bits as the SADs give them (bit 0 32 kHz ... bit 6 192 kHz). }
    Rates: LongWord;
    { Bit 0 16, bit 1 20, bit 2 24 bits. }
    SampleSizes: LongWord;
    MaximumChannels: LongWord;
  end;

procedure MonitorPcmOf(constref Eld: TEld; out Pcm: TMonitorPcm);
function MonitorTakes(constref Pcm: TMonitorPcm; Rate, Channels, Bits: LongWord): Boolean;
{ The audio infoframe for Channels at allocation Allocation. }
procedure BuildAudioInfoframe(DisplayPort: Boolean; Channels, Allocation: LongWord;
  out Frame: array of Byte);
{ The prepared stream (stereo PCM). }
procedure PrepareHdmiStream(constref Access: THdAudioCodecAccess; constref Stream: THdmiPinStream);
{ atihdmi_init's per-pin writes. }
procedure InitializeAmdHdmiPin(constref Access: THdAudioCodecAccess; Pin: LongWord; AmdRevision3: Boolean);
{ The AMD codec's revision (parameter 02h) is 3 or later. }
function IsAmdRevision3(Revision: LongWord): Boolean;

implementation

const
  SadPcm = 1;
  { hdmi_channel_mapping[0]: stereo, the other slots without a channel. }
  StereoChannelMapping: array[0..7] of Byte = ($00, $11, $F2, $F3, $F4, $F5, $F6, $F7);
  DigitalConverter3CodingTypeMask = $F;
  PinControlEncodedPacketTypeMask = $3;
  PinCanCarryHbr = $8000000;
  AmdHbrCapable = $01;
  AmdHbrEnable = $10;

function IsAmdRevision3(Revision: LongWord): Boolean;
begin
  Result := (Revision and $FF00) >= $0300;
end;

procedure MonitorPcmOf(constref Eld: TEld; out Pcm: TMonitorPcm);
var
  Offset: LongWord;
  Index: LongInt;
  Sad: LongWord;
  Channels: LongWord;
begin
  Pcm.Rates := $07;
  Pcm.SampleSizes := $01;
  Pcm.MaximumChannels := 2;
  if Eld.Length = 0 then
    Exit;
  Offset := EldMonitorNameOffset + EldMonitorNameLength(Eld);
  for Index := 0 to LongInt(EldSadCount(Eld)) - 1 do
  begin
    Sad := Offset + LongWord(Index) * 3;
    if ((Eld.Bytes[Sad] shr 3) and $F) <> SadPcm then
      Continue;
    Channels := (Eld.Bytes[Sad] and 7) + 1;
    if Channels > Pcm.MaximumChannels then
      Pcm.MaximumChannels := Channels;
    Pcm.Rates := Pcm.Rates or (Eld.Bytes[Sad + 1] and $7F);
    Pcm.SampleSizes := Pcm.SampleSizes or (Eld.Bytes[Sad + 2] and $7);
  end;
end;

function MonitorTakes(constref Pcm: TMonitorPcm; Rate, Channels, Bits: LongWord): Boolean;
var
  RateBit: LongWord;
  SizeBit: LongWord;
begin
  case Rate of
    32000: RateBit := $01;
    44100: RateBit := $02;
    48000: RateBit := $04;
    88200: RateBit := $08;
    96000: RateBit := $10;
    176400: RateBit := $20;
    192000: RateBit := $40;
  else
    RateBit := 0;
  end;
  case Bits of
    16: SizeBit := $1;
    20: SizeBit := $2;
    24: SizeBit := $4;
  else
    SizeBit := 0;
  end;
  Result := ((Pcm.Rates and RateBit) <> 0) and ((Pcm.SampleSizes and SizeBit) <> 0) and
    (Channels >= 1) and (Channels <= Pcm.MaximumChannels);
end;

procedure BuildAudioInfoframe(DisplayPort: Boolean; Channels, Allocation: LongWord;
  out Frame: array of Byte);
var
  Index: LongInt;
  Sum: Byte;
begin
  for Index := 0 to High(Frame) do
    Frame[Index] := 0;
  if DisplayPort then
  begin
    Frame[0] := $84;
    Frame[1] := $1B;
    Frame[2] := $11 shl 2;
    Frame[3] := (Channels - 1) and 7;
    Frame[6] := Allocation;
  end
  else
  begin
    Frame[0] := $84;
    Frame[1] := $01;
    Frame[2] := $0A;
    Frame[4] := (Channels - 1) and 7;
    Frame[7] := Allocation;
    { The checksum makes the frame's nine bytes sum to 0. }
    Sum := 0;
    for Index := 0 to 8 do
      Sum := Byte(Sum + Frame[Index]);
    Frame[3] := Byte(-Sum);
  end;
end;

{ hdmi_infoframe_uptodate. }
function InfoframeIsUpToDate(constref Access: THdAudioCodecAccess; Pin: LongWord;
  const Frame: array of Byte): Boolean;
var
  Index: LongInt;
begin
  CodecVerb(Access, Pin, VerbSetDipIndex, 0);
  if CodecVerb(Access, Pin, VerbGetDipTransmit, 0) <> DipTransmitBest then
    Exit(False);
  for Index := 0 to High(Frame) do
    if (CodecVerb(Access, Pin, VerbGetDipData, 0) and $FF) <> Frame[Index] then
      Exit(False);
  Result := True;
end;

procedure WriteInfoframe(constref Access: THdAudioCodecAccess; Pin: LongWord; const Frame: array of Byte);
var
  Index: LongInt;
begin
  if InfoframeIsUpToDate(Access, Pin, Frame) then
    Exit;
  CodecVerb(Access, Pin, VerbSetDipIndex, 0);
  CodecVerb(Access, Pin, VerbSetDipTransmit, DipTransmitDisable);
  CodecVerb(Access, Pin, VerbSetDipIndex, 0);
  for Index := 0 to High(Frame) do
    CodecVerb(Access, Pin, VerbSetDipData, Frame[Index]);
  CodecVerb(Access, Pin, VerbSetDipIndex, 0);
  CodecVerb(Access, Pin, VerbSetDipTransmit, DipTransmitBest);
end;

{ atihdmi_paired_swap_fc_lfe. }
function SwapCentreAndLfe(Slot: LongInt): LongInt;
begin
  case Slot of
    2: Result := 3;
    3: Result := 2;
  else
    Result := Slot;
  end;
end;

{ atihdmi_pin_set_slot_channel. }
procedure SetAmdSlot(constref Access: THdAudioCodecAccess; constref Stream: THdmiPinStream; Slot, Channel: LongInt);
var
  Setup: LongWord;
begin
  if not Stream.AmdRevision3 then
  begin
    Slot := SwapCentreAndLfe(Slot);
    if ((Slot mod 2) <> 0) and (Channel = $F) then
      Exit;
    Slot := Slot - Slot mod 2;
    if Channel <> $F then
      Channel := Channel - Channel mod 2;
  end;
  Setup := 0;
  if Channel <> $F then
    Setup := (LongWord(Channel) shl 4) or 1;
  CodecVerb(Access, Stream.Pin, AmdSetMultichannel01 + LongWord(Slot div 2) + LongWord(Slot mod 2) * $E, Setup);
end;

procedure PrepareHdmiStream(constref Access: THdAudioCodecAccess; constref Stream: THdmiPinStream);
const
  Channels = 2;
  Allocation = 0;
var
  Frame: array[0..InfoframeBytes - 1] of Byte;
  Index: LongInt;
  Value: LongWord;
begin
  { snd_hda_hdmi_setup_audio_infoframe. }
  if (WidgetCapabilities(Access, Stream.Pin) and WidgetHasOutputAmplifier) <> 0 then
    CodecShortVerb(Access, Stream.Pin, VerbSetAmplifier, AmplifierOutput or AmplifierBothSides);
  if (CodecVerb(Access, Stream.Converter, VerbGetChannelCount, 0) and $FF) + 1 <> Channels then
    CodecVerb(Access, Stream.Converter, VerbSetChannelCount, Channels - 1);
  for Index := 0 to 7 do
    if Stream.Kind = HdmiCodecAmd then
      SetAmdSlot(Access, Stream, StereoChannelMapping[Index] and $F, StereoChannelMapping[Index] shr 4)
    else
      CodecVerb(Access, Stream.Pin, VerbSetChannelSlot, StereoChannelMapping[Index]);
  if Stream.Kind = HdmiCodecAmd then
    CodecVerb(Access, Stream.Pin, AmdSetChannelAllocation, Allocation)
  else
  begin
    BuildAudioInfoframe(Stream.DisplayPort, Channels, Allocation, Frame);
    WriteInfoframe(Access, Stream.Pin, Frame);
  end;
  if Stream.Kind = HdmiCodecStandard then
  begin
    { dyn_pin_out: the pin out at each prepare. }
    Value := CodecVerb(Access, Stream.Pin, VerbGetPinControl, 0) and $FF;
    CodecVerb(Access, Stream.Pin, VerbSetPinControl, Value or PinControlOutput);
  end;
  { setup_stream: the AMD ramp rate (atihdmi_setup_stream, before the
    generic setup), no HBR (the pin's encoded packet type native, AMD's
    HBR off), Intel's coding type, the stream. }
  if Stream.Kind = HdmiCodecAmd then
  begin
    if Stream.AmdRevision3 then
      CodecVerb(Access, Stream.Converter, AmdSetRampRate, AmdRampRateDefault);
    Value := CodecVerb(Access, Stream.Pin, AmdGetHbrControl, 0);
    if ((Value and AmdHbrCapable) <> 0) and ((Value and AmdHbrEnable) <> 0) then
      CodecVerb(Access, Stream.Pin, AmdSetHbrControl, Value and not LongWord(AmdHbrEnable));
  end
  else if (PinCapabilities(Access, Stream.Pin) and PinCanCarryHbr) <> 0 then
  begin
    Value := CodecVerb(Access, Stream.Pin, VerbGetPinControl, 0) and $FF;
    if (Value and PinControlEncodedPacketTypeMask) <> 0 then
      CodecVerb(Access, Stream.Pin, VerbSetPinControl, Value and not LongWord(PinControlEncodedPacketTypeMask));
  end;
  if Stream.Kind = HdmiCodecIntel then
  begin
    Value := (CodecVerb(Access, Stream.Converter, VerbGetDigitalConverter, 0) shr 16) and
      not LongWord(DigitalConverter3CodingTypeMask);
    CodecVerb(Access, Stream.Converter, VerbSetDigitalConverter3, Value and $FF);
  end;
  CodecVerb(Access, Stream.Converter, VerbSetStream, Stream.StreamTag shl 4);
  CodecShortVerb(Access, Stream.Converter, VerbSetFormat, FormatStereo16Bit48000);
end;

procedure InitializeAmdHdmiPin(constref Access: THdAudioCodecAccess; Pin: LongWord; AmdRevision3: Boolean);
begin
  CodecVerb(Access, Pin, AmdSetDownmixInfo, 0);
  if AmdRevision3 then
    CodecVerb(Access, Pin, AmdSetMultichannelMode, AmdMultichannelSingle);
end;

end.
