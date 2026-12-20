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

{ The SBC encoder: frame lengths, then a round trip through the test
  decoder for the configurations A2DP uses, measured as signal to noise
  after finding the filter banks' delay. }
unit BluetoothTest.Sbc;

{$mode objfpc}
{$H+}

interface

{ With Output, the joint stereo stream is also written there (for
  scripts/check-sbc.sh, which decodes it with another decoder). }
procedure TestSbc(const Output: string);

implementation

uses
  SysUtils,
  Classes,
  Math,
  TestChecks,
  Bluetooth.SbcFrames,
  Bluetooth.Sbc,
  SbcTestDecoder;

type
  TSmallIntDynArray = array of SmallInt;

const
  TestSeconds = 1;

function MakeConfiguration(Frequency, Blocks, Mode, Allocation, Subbands, Bitpool: LongInt): TSbcConfiguration;
begin
  Result.FrequencyIndex := Frequency;
  Result.Blocks := Blocks;
  Result.ChannelMode := Mode;
  Result.Allocation := Allocation;
  Result.Subbands := Subbands;
  Result.Bitpool := Bitpool;
end;

function SampleRate(Index: LongInt): LongInt;
const
  Rates: array[0..3] of LongInt = (16000, 32000, 44100, 48000);
begin
  Result := Rates[Index];
end;

{ Two tones a channel, a slow sweep and a little noise. }
procedure MakeSignal(Rate, Channels, Count: LongInt; out Samples: TSmallIntDynArray);
var
  Index, Channel: LongInt;
  Time, Value: Double;
begin
  SetLength(Samples, Count * Channels);
  RandSeed := 12345;
  for Index := 0 to Count - 1 do
  begin
    Time := Index / Rate;
    for Channel := 0 to Channels - 1 do
    begin
      Value := 9000 * Sin(2 * Pi * (440 + 220 * Channel) * Time) + 5000 * Sin(2 * Pi * (3000 + 1500 * Channel) * Time) +
        3000 * Sin(2 * Pi * (100 + 2000 * Time) * Time) + (Random - 0.5) * 400;
      Samples[Index * Channels + Channel] := SmallInt(Round(Value));
    end;
  end;
end;

{ Signal to noise (dB) of Decoded against Original, over the best delay
  0-200 samples, gain held at 1. }
function MeasureSnr(const Original: TSmallIntDynArray; const Decoded: array of Double; Channels, Count: LongInt;
  out Delay: LongInt): Double;
var
  Candidate, Index, Channel, First, Last: LongInt;
  Signal, Noise, Difference, Best: Double;
begin
  Best := -1;
  Result := 0;
  Delay := -1;
  First := 2000;
  Last := Count - 300;
  for Candidate := 0 to 200 do
  begin
    Signal := 0;
    Noise := 0;
    for Index := First to Last do
      for Channel := 0 to Channels - 1 do
      begin
        Difference := Decoded[(Index + Candidate) * Channels + Channel] - Original[Index * Channels + Channel];
        Signal := Signal + Sqr(Double(Original[Index * Channels + Channel]));
        Noise := Noise + Sqr(Difference);
      end;
    if (Best < 0) or (Noise < Best) then
    begin
      Best := Noise;
      Delay := Candidate;
      Result := 10 * Log10(Signal / Max(Noise, 1e-9));
    end;
  end;
end;

procedure RoundTrip(const Name: string; const Configuration: TSbcConfiguration; Minimum: Double;
  const Output: string);
var
  Encoder: TSbcEncoder;
  Decoder: TSbcTestDecoder;
  Channels, FrameSamples, Frames, Frame, Count: LongInt;
  Original: TSmallIntDynArray;
  Decoded: array of Double;
  Buffer: array[0..1023] of Byte;
  Length: LongWord;
  Parsed: TSbcConfiguration;
  Delay: LongInt;
  Snr: Double;
  AllDecoded, LengthsRight: Boolean;
  Stream: TFileStream;
begin
  Check(StartSbcEncoder(Encoder, Configuration), Name + ': the configuration is valid');
  Channels := SbcChannelCount(Configuration);
  FrameSamples := SbcFrameSamples(Configuration);
  Frames := (SampleRate(Configuration.FrequencyIndex) * TestSeconds) div FrameSamples;
  Count := Frames * FrameSamples;
  MakeSignal(SampleRate(Configuration.FrequencyIndex), Channels, Count, Original);
  SetLength(Decoded, Count * Channels);
  StartSbcTestDecoder(Decoder);
  AllDecoded := True;
  LengthsRight := True;
  Stream := nil;
  if Output <> '' then
    Stream := TFileStream.Create(Output, fmCreate);
  try
    for Frame := 0 to Frames - 1 do
    begin
      Length := EncodeSbcFrame(Encoder, @Original[Frame * FrameSamples * Channels], @Buffer[0], SizeOf(Buffer));
      if Length <> SbcFrameLength(Configuration) then
        LengthsRight := False;
      if Stream <> nil then
        Stream.WriteBuffer(Buffer[0], Length);
      if not DecodeSbcTestFrame(Decoder, @Buffer[0], Length, Parsed, @Decoded[Frame * FrameSamples * Channels]) then
        AllDecoded := False;
    end;
  finally
    Stream.Free;
  end;
  if Output <> '' then
  begin
    { The samples encoded, beside the stream (16-bit little endian). }
    Stream := TFileStream.Create(Output + '.pcm', fmCreate);
    try
      Stream.WriteBuffer(Original[0], System.Length(Original) * SizeOf(SmallInt));
    finally
      Stream.Free;
    end;
  end;
  Check(LengthsRight, Format('%s: every frame %d bytes', [Name, SbcFrameLength(Configuration)]));
  Check(AllDecoded and (Decoder.CrcErrors = 0), Name + ': every frame decodes, CRCs right');
  Check((Parsed.Bitpool = Configuration.Bitpool) and (Parsed.ChannelMode = Configuration.ChannelMode) and
    (Parsed.Subbands = Configuration.Subbands) and (Parsed.Blocks = Configuration.Blocks), Name + ': header read back');
  Snr := MeasureSnr(Original, Decoded, Channels, Count, Delay);
  Check((Snr >= Minimum) and (Delay = 10 * Configuration.Subbands - Configuration.Subbands + 1),
    Format('%s: %.1f dB signal to noise (at least %.0f), delay %d samples', [Name, Snr, Minimum, Delay]));
end;

procedure TestSbc(const Output: string);
var
  Configuration: TSbcConfiguration;
begin
  { A2DP's usual high quality: 48 kHz joint stereo, 16 blocks, 8
    subbands, loudness, bitpool 53: 119-byte frames. }
  Configuration := MakeConfiguration(3, 16, SbcModeJointStereo, SbcAllocationLoudness, 8, 53);
  Check(SbcFrameLength(Configuration) = 119, 'SBC 48 kHz joint stereo bitpool 53: 119-byte frames');
  Check(SbcFrameLength(MakeConfiguration(2, 16, SbcModeJointStereo, SbcAllocationLoudness, 8, 51)) = 115,
    'SBC 44.1 kHz joint stereo bitpool 51: 115-byte frames');
  Check(SbcFrameLength(MakeConfiguration(3, 16, SbcModeMono, SbcAllocationLoudness, 8, 31)) = 70,
    'SBC mono bitpool 31: 70-byte frames');
  Check(not SbcConfigurationValid(MakeConfiguration(3, 16, SbcModeMono, SbcAllocationLoudness, 4, 65)),
    'a bitpool above 16 per subband is refused for mono');

  RoundTrip('joint stereo 48 kHz bitpool 53', Configuration, 25, Output);
  RoundTrip('stereo 44.1 kHz SNR bitpool 51', MakeConfiguration(2, 16, SbcModeStereo, SbcAllocationSnr, 8, 51), 20, '');
  RoundTrip('dual channel 48 kHz 4 subbands', MakeConfiguration(3, 8, SbcModeDualChannel, SbcAllocationLoudness, 4, 32),
    20, '');
  RoundTrip('mono 32 kHz 4 subbands 12 blocks', MakeConfiguration(1, 12, SbcModeMono, SbcAllocationSnr, 4, 28), 18, '');
end;

end.
