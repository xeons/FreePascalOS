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
  The display's side of HDMI and DisplayPort audio on Intel's Haswell
  and later displays, as Linux's i915 programs it for display versions
  12 and 13 (Tiger Lake, Alder Lake; display/intel_audio.c,
  intel_audio_regs.h):

  - power (intel_audio_component_get_power): AUD_FREQ_CNTRL restored
    to the driver's value (the BIOS's on Tiger Lake unless it is the
    known broken one, else 8T, no pull clocks, a 96 MHz BCLK), the audio
    pin buffer on; the AUDIO_PLAYBACK power well and a CDCLK of at
    least twice the 96 MHz BCLK are the caller's;
  - enable (hsw_audio_codec_enable): for DisplayPort the transcoder's
    early hblank (AUD_CONFIG_BE), the transcoder's audio output on
    (AUD_PIN_ELD_CP_VLD), a vblank, the hardware ELD marked invalid (the
    ELD goes to the codec driver through the audio component, not the
    ELD buffer), then the transcoder's audio configuration: DisplayPort
    lets the hardware make Maud/Naud; HDMI gets the pixel clock's
    setting and, for the clocks the table has, the N for the sample
    rate, CTS made by the hardware;
  - sync rate (intel_audio_component_sync_audio_rate): HDMI's
    configuration again for the stream's rate;
  - disable (hsw_audio_codec_disable): timestamps off, ELD invalid, two
    vblanks, audio output off.

  Read-modify-writes write only when the value changes, as
  intel_de_rmw. Plain Pascal over register routines (the host test,
  tools/DisplayAudioTest, compares the writes with Linux's sequence).
}
unit Drivers.IntelAudio;

{$mode objfpc}

interface

const
  IntelAudioConfiguration = $65000;
  IntelAudioMCtsEnable = $65028;
  IntelAudioTranscoderStride = $100;
  IntelAudioPinEldCpValid = $650C0;
  IntelAudioFrequencyControl = $65900;
  IntelAudioPinBufferControl = $48414;
  IntelAudioConfigurationBe = $65EF0;

  AudioConfigNValueIndex = LongWord(1) shl 29;
  AudioConfigNProgramEnable = LongWord(1) shl 28;
  AudioConfigUpperNMask = LongWord($FF) shl 20;
  AudioConfigLowerNMask = LongWord($FFF) shl 4;
  AudioConfigPixelClockMask = LongWord($F) shl 16;
  AudioMCtsMValueIndex = LongWord(1) shl 21;
  AudioMCtsMProgramEnable = LongWord(1) shl 20;
  AudioPinBufferEnable = LongWord(1) shl 31;
  { AUD_FREQ_GEN12 and AUD_FREQ_TGL_BROKEN: 8T, pull clocks 0 or 2,
    BCLK 96 MHz. }
  AudioFrequencyGen12 = (2 shl 14) or (0 shl 11) or (1 shl 4);
  AudioFrequencyTigerLakeBroken = (2 shl 14) or (2 shl 11) or (1 shl 4);
  { Twice the 96 MHz BCLK (intel_audio_min_cdclk, display 9 on). }
  IntelAudioMinimumCdclk = 192000;

type
  TIntelAudioRead = function(Context: Pointer; Offset: LongWord): LongWord;
  TIntelAudioWrite = procedure(Context: Pointer; Offset, Value: LongWord);
  TIntelAudioWaitVblank = procedure(Context: Pointer; Transcoder: LongInt);

  TIntelAudioRegisters = record
    Context: Pointer;
    Read: TIntelAudioRead;
    Write: TIntelAudioWrite;
    WaitVblank: TIntelAudioWaitVblank;
  end;

  { The output a port's audio rides on. }
  TIntelAudioOutput = record
    Transcoder: LongInt;
    DisplayPort: Boolean;
    { kHz: the mode's pixel clock and the port's (HDMI: the TMDS clock). }
    PixelClock: LongWord;
    PortClock: LongWord;
    { Bits a pixel (24, 30, 36). }
    PipeBpp: LongWord;
  end;

{ The AUD_FREQ_CNTRL value the driver keeps (intel_audio_component_init),
  from the one the BIOS left. }
function IntelAudioFrequencyFor(Initial: LongWord; DisplayVersion: LongInt; TigerLake: Boolean): LongWord;
procedure IntelAudioPowerUp(constref Registers: TIntelAudioRegisters; DisplayVersion: LongInt;
  Frequency: LongWord);
procedure IntelAudioEnable(constref Registers: TIntelAudioRegisters; DisplayVersion: LongInt;
  constref Output: TIntelAudioOutput; Rate: LongWord);
procedure IntelAudioSyncRate(constref Registers: TIntelAudioRegisters; DisplayVersion: LongInt;
  constref Output: TIntelAudioOutput; Rate: LongWord);
procedure IntelAudioDisable(constref Registers: TIntelAudioRegisters; constref Output: TIntelAudioOutput);

{ AUD_CONFIG's pixel clock field for an HDMI mode (25.2 MHz's when the
  table lacks the clock), and HDMI's N for Rate at the port clock and
  depth (0: let the hardware choose). }
function HdmiAudioPixelClockSetting(PixelClock: LongWord; DisplayVersion: LongInt): LongWord;
function HdmiAudioN(Rate, PortClock, PipeBpp: LongWord): LongWord;
function AudioOutputEnableBit(Transcoder: LongInt): LongWord;
function AudioEldValidBit(Transcoder: LongInt): LongWord;

implementation

type
  TPixelClockSetting = record
    Clock: LongWord;
    Setting: LongWord;
  end;

  TAudioN = record
    Rate: LongWord;
    Clock: LongWord;
    N: LongWord;
  end;

const
  { hdmi_audio_clock: the field's value is the index. }
  PixelClocks: array[0..13] of LongWord = (25175, 25200, 27000, 27027, 54000, 54054, 74176, 74250, 148352, 148500,
    296703, 297000, 593407, 594000);
  DefaultPixelClockIndex = 1;

  { hdmi_aud_ncts_24bpp, _30bpp and _36bpp: the N of each (CTS is the
    hardware's). }
  AudioN24: array[0..27] of TAudioN = (
    (Rate: 32000; Clock: 296703; N: 5824), (Rate: 32000; Clock: 297000; N: 3072),
    (Rate: 32000; Clock: 593407; N: 5824), (Rate: 32000; Clock: 594000; N: 3072),
    (Rate: 44100; Clock: 296703; N: 4459), (Rate: 44100; Clock: 297000; N: 4704),
    (Rate: 44100; Clock: 593407; N: 8918), (Rate: 44100; Clock: 594000; N: 9408),
    (Rate: 88200; Clock: 296703; N: 8918), (Rate: 88200; Clock: 297000; N: 9408),
    (Rate: 88200; Clock: 593407; N: 17836), (Rate: 88200; Clock: 594000; N: 18816),
    (Rate: 176400; Clock: 296703; N: 17836), (Rate: 176400; Clock: 297000; N: 18816),
    (Rate: 176400; Clock: 593407; N: 35672), (Rate: 176400; Clock: 594000; N: 37632),
    (Rate: 48000; Clock: 296703; N: 5824), (Rate: 48000; Clock: 297000; N: 5120),
    (Rate: 48000; Clock: 593407; N: 5824), (Rate: 48000; Clock: 594000; N: 6144),
    (Rate: 96000; Clock: 296703; N: 11648), (Rate: 96000; Clock: 297000; N: 10240),
    (Rate: 96000; Clock: 593407; N: 11648), (Rate: 96000; Clock: 594000; N: 12288),
    (Rate: 192000; Clock: 296703; N: 23296), (Rate: 192000; Clock: 297000; N: 20480),
    (Rate: 192000; Clock: 593407; N: 23296), (Rate: 192000; Clock: 594000; N: 24576));
  AudioN30: array[0..13] of TAudioN = (
    (Rate: 32000; Clock: 370878; N: 5824), (Rate: 32000; Clock: 371250; N: 6144),
    (Rate: 44100; Clock: 370878; N: 8918), (Rate: 44100; Clock: 371250; N: 4704),
    (Rate: 88200; Clock: 370878; N: 17836), (Rate: 88200; Clock: 371250; N: 9408),
    (Rate: 176400; Clock: 370878; N: 35672), (Rate: 176400; Clock: 371250; N: 18816),
    (Rate: 48000; Clock: 370878; N: 11648), (Rate: 48000; Clock: 371250; N: 5120),
    (Rate: 96000; Clock: 370878; N: 23296), (Rate: 96000; Clock: 371250; N: 10240),
    (Rate: 192000; Clock: 370878; N: 46592), (Rate: 192000; Clock: 371250; N: 20480));
  AudioN36: array[0..13] of TAudioN = (
    (Rate: 32000; Clock: 445054; N: 5824), (Rate: 32000; Clock: 445500; N: 4096),
    (Rate: 44100; Clock: 445054; N: 8918), (Rate: 44100; Clock: 445500; N: 4704),
    (Rate: 88200; Clock: 445054; N: 17836), (Rate: 88200; Clock: 445500; N: 9408),
    (Rate: 176400; Clock: 445054; N: 35672), (Rate: 176400; Clock: 445500; N: 18816),
    (Rate: 48000; Clock: 445054; N: 5824), (Rate: 48000; Clock: 445500; N: 5120),
    (Rate: 96000; Clock: 445054; N: 11648), (Rate: 96000; Clock: 445500; N: 10240),
    (Rate: 192000; Clock: 445054; N: 23296), (Rate: 192000; Clock: 445500; N: 20480));

function ConfigurationOf(Transcoder: LongInt): LongWord;
begin
  Result := IntelAudioConfiguration + LongWord(Transcoder) * IntelAudioTranscoderStride;
end;

function MCtsOf(Transcoder: LongInt): LongWord;
begin
  Result := IntelAudioMCtsEnable + LongWord(Transcoder) * IntelAudioTranscoderStride;
end;

function AudioOutputEnableBit(Transcoder: LongInt): LongWord;
begin
  Result := LongWord(1 shl 2) shl (Transcoder * 4);
end;

function AudioEldValidBit(Transcoder: LongInt): LongWord;
begin
  Result := LongWord(1) shl (Transcoder * 4);
end;

{ intel_de_rmw: written only when it changes. }
procedure Modify(constref Registers: TIntelAudioRegisters; Offset, Clear, Bits: LongWord);
var
  Old: LongWord;
  Value: LongWord;
begin
  Old := Registers.Read(Registers.Context, Offset);
  Value := (Old and not Clear) or Bits;
  if Value <> Old then
    Registers.Write(Registers.Context, Offset, Value);
end;

function IntelAudioFrequencyFor(Initial: LongWord; DisplayVersion: LongInt; TigerLake: Boolean): LongWord;
begin
  if DisplayVersion >= 12 then
    Result := AudioFrequencyGen12
  else
    Result := Initial;
  if TigerLake and (Initial <> AudioFrequencyTigerLakeBroken) then
    Result := Initial;
end;

procedure IntelAudioPowerUp(constref Registers: TIntelAudioRegisters; DisplayVersion: LongInt;
  Frequency: LongWord);
begin
  if DisplayVersion >= 9 then
    Registers.Write(Registers.Context, IntelAudioFrequencyControl, Frequency);
  if DisplayVersion >= 10 then
    Modify(Registers, IntelAudioPinBufferControl, 0, AudioPinBufferEnable);
end;

function HdmiAudioPixelClockSetting(PixelClock: LongWord; DisplayVersion: LongInt): LongWord;
var
  Index: LongInt;
  Found: LongInt;
begin
  Found := DefaultPixelClockIndex;
  for Index := 0 to High(PixelClocks) do
    if PixelClocks[Index] = PixelClock then
    begin
      Found := Index;
      Break;
    end;
  if (DisplayVersion < 12) and (PixelClock > 148500) then
    Found := DefaultPixelClockIndex;
  Result := LongWord(Found) shl 16;
end;

function FindN(const Table: array of TAudioN; Rate, PortClock: LongWord): LongWord;
var
  Index: LongInt;
begin
  for Index := 0 to High(Table) do
    if (Table[Index].Rate = Rate) and (Table[Index].Clock = PortClock) then
      Exit(Table[Index].N);
  Result := 0;
end;

function HdmiAudioN(Rate, PortClock, PipeBpp: LongWord): LongWord;
begin
  case PipeBpp of
    36: Result := FindN(AudioN36, Rate, PortClock);
    30: Result := FindN(AudioN30, Rate, PortClock);
  else
    Result := FindN(AudioN24, Rate, PortClock);
  end;
end;

{ hsw_dp_audio_config_update and hsw_hdmi_audio_config_update. }
procedure UpdateConfiguration(constref Registers: TIntelAudioRegisters; constref Output: TIntelAudioOutput;
  DisplayVersion: LongInt; Rate: LongWord);
var
  Value: LongWord;
  N: LongWord;
begin
  if Output.DisplayPort then
  begin
    Modify(Registers, ConfigurationOf(Output.Transcoder), AudioConfigNValueIndex or AudioConfigPixelClockMask or
      AudioConfigUpperNMask or AudioConfigLowerNMask or AudioConfigNProgramEnable, AudioConfigNValueIndex);
    Exit;
  end;
  Value := Registers.Read(Registers.Context, ConfigurationOf(Output.Transcoder));
  Value := Value and not (AudioConfigNValueIndex or AudioConfigPixelClockMask or AudioConfigNProgramEnable);
  Value := Value or HdmiAudioPixelClockSetting(Output.PixelClock, DisplayVersion);
  N := HdmiAudioN(Rate, Output.PortClock, Output.PipeBpp);
  if N <> 0 then
  begin
    Value := Value and not (AudioConfigUpperNMask or AudioConfigLowerNMask);
    Value := Value or (((N shr 12) and $FF) shl 20) or ((N and $FFF) shl 4) or AudioConfigNProgramEnable;
  end;
  Registers.Write(Registers.Context, ConfigurationOf(Output.Transcoder), Value);
  Value := Registers.Read(Registers.Context, MCtsOf(Output.Transcoder));
  Value := Value and not (AudioMCtsMProgramEnable or AudioMCtsMValueIndex);
  Registers.Write(Registers.Context, MCtsOf(Output.Transcoder), Value);
end;

procedure IntelAudioEnable(constref Registers: TIntelAudioRegisters; DisplayVersion: LongInt;
  constref Output: TIntelAudioOutput; Rate: LongWord);
var
  Value: LongWord;
begin
  { enable_audio_dsc_wa: the early hblank (no compression here, so not
    the DSC counts). }
  if Output.DisplayPort and (DisplayVersion >= 11) then
  begin
    Value := Registers.Read(Registers.Context, IntelAudioConfigurationBe);
    if DisplayVersion = 11 then
      Value := Value or (LongWord(1) shl (20 - Output.Transcoder))
    else
      Value := Value or (LongWord(1) shl (24 + Output.Transcoder));
    Registers.Write(Registers.Context, IntelAudioConfigurationBe, Value);
  end;
  Modify(Registers, IntelAudioPinEldCpValid, 0, AudioOutputEnableBit(Output.Transcoder));
  Registers.WaitVblank(Registers.Context, Output.Transcoder);
  Modify(Registers, IntelAudioPinEldCpValid, AudioEldValidBit(Output.Transcoder), 0);
  UpdateConfiguration(Registers, Output, DisplayVersion, Rate);
end;

procedure IntelAudioSyncRate(constref Registers: TIntelAudioRegisters; DisplayVersion: LongInt;
  constref Output: TIntelAudioOutput; Rate: LongWord);
begin
  if Output.DisplayPort then
    Exit;
  UpdateConfiguration(Registers, Output, DisplayVersion, Rate);
end;

procedure IntelAudioDisable(constref Registers: TIntelAudioRegisters; constref Output: TIntelAudioOutput);
var
  Bits: LongWord;
begin
  Bits := AudioConfigNProgramEnable;
  if Output.DisplayPort then
    Bits := Bits or AudioConfigNValueIndex;
  Modify(Registers, ConfigurationOf(Output.Transcoder), AudioConfigNValueIndex or AudioConfigUpperNMask or
    AudioConfigLowerNMask, Bits);
  Modify(Registers, IntelAudioPinEldCpValid, AudioEldValidBit(Output.Transcoder), 0);
  Registers.WaitVblank(Registers.Context, Output.Transcoder);
  Registers.WaitVblank(Registers.Context, Output.Transcoder);
  Modify(Registers, IntelAudioPinEldCpValid, AudioOutputEnableBit(Output.Transcoder), 0);
end;

end.
