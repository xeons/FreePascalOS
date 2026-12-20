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
  The SBC encoder (the A2DP specification's Appendix B, written for this
  system; SBC is royalty free): what A2DP sends Bluetooth headphones.

  Each block of M samples (M = 4 or 8 subbands) per channel goes through
  the analysis filter bank: the newest samples are shifted into a FIFO
  of 10M, windowed by C (Bluetooth.SbcTables), folded into 2M partial
  sums Y and turned into M subband samples by the cosine matrix. Every
  subband's scale factor is the smallest x with |sample| < 2^(x+1) over
  the frame's blocks; joint stereo codes a subband (all but the last)
  as mid and side, (L+R)/2 and (L-R)/2, when that needs smaller scale
  factors. The bit allocation (Bluetooth.SbcFrames) gives each subband
  its bits, and each sample is quantized to
  floor((s / 2^(x+1) + 1) * (2^bits - 1) / 2).

  The kernel does no floating point, so the arithmetic is integer: the
  window in Q31 against 16-bit samples gives Y in 64 bits, Y is taken to
  Q11 and the matrix (Q28) gives subband samples in Q12, the precision
  the scale factors and quantizer work with.
}
unit Bluetooth.Sbc;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.SbcFrames;

const
  { Subband samples carry this many fractional bits. }
  SbcSampleFraction = 12;

type
  TSbcEncoder = record
    Configuration: TSbcConfiguration;
    Channels: LongInt;
    { The analysis FIFO per channel, newest first (X[0]). }
    History: array[0..1, 0..79] of LongInt;
    FramesEncoded: QWord;
    { mSBC (HFP's wideband speech): the AD header with its two reserved
      bytes in place of the configuration. }
    IsMsbc: Boolean;
  end;

  TSbcSubbandSamples = array[0..SbcMaximumBlocks - 1, 0..1, 0..SbcMaximumSubbands - 1] of LongInt;

{ False if the configuration is not one SBC allows. }
function StartSbcEncoder(out Encoder: TSbcEncoder; const Configuration: TSbcConfiguration): Boolean;
{ Encodes one frame from SbcFrameSamples samples per channel,
  interleaved 16-bit (one sample per channel each time step); returns
  the frame's length, 0 if Capacity is too small. }
{ mSBC: 16 kHz, mono, 15 blocks, 8 subbands, loudness, bitpool 26:
  57-byte frames of 120 samples (HFP 1.7, 5.7.4). }
procedure StartMsbcEncoder(out Encoder: TSbcEncoder);
procedure MsbcConfiguration(out Configuration: TSbcConfiguration);
function EncodeSbcFrame(var Encoder: TSbcEncoder; Samples: PSmallInt; Output: PByte; Capacity: LongWord): LongWord;
{ The analysis of one block of one channel (for the tests): M new
  samples in time order into the channel's FIFO, M subband samples out
  (Q12). }
procedure AnalyzeSbcBlock(var Encoder: TSbcEncoder; Channel: LongInt; Samples: PLongInt; Subbands: PLongInt);

implementation

uses
  Runtime.Memory,
  Bluetooth.SbcTables;

{ An arithmetic shift right (rounding toward minus infinity), which shr
  on a signed value is not. }
function ShiftDown(Value: Int64; Count: LongInt): Int64; inline;
begin
  if Value >= 0 then
    Result := Value shr Count
  else
    Result := not ((not Value) shr Count);
end;

function StartSbcEncoder(out Encoder: TSbcEncoder; const Configuration: TSbcConfiguration): Boolean;
begin
  ZeroMemory(@Encoder, SizeOf(Encoder));
  Result := SbcConfigurationValid(Configuration);
  Encoder.Configuration := Configuration;
  Encoder.Channels := SbcChannelCount(Configuration);
end;

procedure MsbcConfiguration(out Configuration: TSbcConfiguration);
begin
  Configuration.FrequencyIndex := 0;
  Configuration.Blocks := MsbcBlocks;
  Configuration.ChannelMode := SbcModeMono;
  Configuration.Allocation := SbcAllocationLoudness;
  Configuration.Subbands := 8;
  Configuration.Bitpool := MsbcBitpool;
end;

procedure StartMsbcEncoder(out Encoder: TSbcEncoder);
begin
  ZeroMemory(@Encoder, SizeOf(Encoder));
  MsbcConfiguration(Encoder.Configuration);
  Encoder.Channels := 1;
  Encoder.IsMsbc := True;
end;

procedure AnalyzeSbcBlock(var Encoder: TSbcEncoder; Channel: LongInt; Samples: PLongInt; Subbands: PLongInt);
var
  Taps, Folds, Index, Fold, Row: LongInt;
  X: PLongInt;
  Partial: array[0..15] of Int64;
  Sum: Int64;
begin
  X := @Encoder.History[Channel, 0];
  if Encoder.Configuration.Subbands = 8 then
    Folds := 16
  else
    Folds := 8;
  Taps := 5 * Folds;
  { Shift in M new samples: the first of them ends up in X[M - 1]. }
  for Index := Taps - 1 downto Encoder.Configuration.Subbands do
    X[Index] := X[Index - Encoder.Configuration.Subbands];
  for Index := 0 to Encoder.Configuration.Subbands - 1 do
    X[Encoder.Configuration.Subbands - 1 - Index] := Samples[Index];
  { Y[i] = sum over j of C[i + j 2M] X[i + j 2M], Q31, then Q11. }
  for Index := 0 to Folds - 1 do
  begin
    Sum := 0;
    for Fold := 0 to 4 do
      if Folds = 16 then
        Sum := Sum + Int64(AnalysisWindow8[Index + Fold * 16]) * X[Index + Fold * 16]
      else
        Sum := Sum + Int64(AnalysisWindow4[Index + Fold * 8]) * X[Index + Fold * 8];
    Partial[Index] := ShiftDown(Sum, 20);
  end;
  { S[i] = sum over k of M[i][k] Y[k]: Q11 times Q28, then Q12. }
  for Row := 0 to Encoder.Configuration.Subbands - 1 do
  begin
    Sum := 0;
    for Index := 0 to Folds - 1 do
      if Folds = 16 then
        Sum := Sum + Int64(AnalysisMatrix8[Row, Index]) * Partial[Index]
      else
        Sum := Sum + Int64(AnalysisMatrix4[Row, Index]) * Partial[Index];
    Subbands[Row] := LongInt(ShiftDown(Sum, 27));
  end;
end;

{ The smallest x (0-15) with every |sample| < 2^(x+1) (Q12). }
function ScaleFactorOf(const Samples: TSbcSubbandSamples; Blocks, Channel, Subband: LongInt): LongInt;
var
  Block: LongInt;
  Peak, Magnitude: LongWord;
begin
  Peak := 0;
  for Block := 0 to Blocks - 1 do
  begin
    if Samples[Block, Channel, Subband] < 0 then
      Magnitude := LongWord(-Samples[Block, Channel, Subband])
    else
      Magnitude := LongWord(Samples[Block, Channel, Subband]);
    if Magnitude > Peak then
      Peak := Magnitude;
  end;
  Result := 0;
  while (Result < 15) and (Peak >= (LongWord(1) shl (Result + 1 + SbcSampleFraction))) do
    Inc(Result);
end;

{ Keeps every sample of the subband inside what its scale factor can
  carry (only the loudest input, past 2^16, needs it). }
procedure ClampToScale(var Samples: TSbcSubbandSamples; Blocks, Channel, Subband, Scale: LongInt);
var
  Block, Limit: LongInt;
begin
  Limit := (LongInt(1) shl (Scale + 1 + SbcSampleFraction)) - 1;
  for Block := 0 to Blocks - 1 do
    if Samples[Block, Channel, Subband] > Limit then
      Samples[Block, Channel, Subband] := Limit
    else if Samples[Block, Channel, Subband] < -Limit then
      Samples[Block, Channel, Subband] := -Limit;
end;

{ Joint stereo: codes subbands as mid and side where that needs fewer
  bits of scale; returns the join bits (subband 0 the highest). }
function ChooseJoins(const Configuration: TSbcConfiguration; var Samples: TSbcSubbandSamples;
  var ScaleFactors: TSbcChannelValues): LongWord;
var
  Joined: TSbcSubbandSamples;
  Subband, Block, Left, Right: LongInt;
  MidScale, SideScale: LongInt;
begin
  Result := 0;
  for Subband := 0 to Configuration.Subbands - 2 do
  begin
    for Block := 0 to Configuration.Blocks - 1 do
    begin
      Left := Samples[Block, 0, Subband];
      Right := Samples[Block, 1, Subband];
      Joined[Block, 0, Subband] := LongInt(ShiftDown(Int64(Left) + Right, 1));
      Joined[Block, 1, Subband] := LongInt(ShiftDown(Int64(Left) - Right, 1));
    end;
    MidScale := ScaleFactorOf(Joined, Configuration.Blocks, 0, Subband);
    SideScale := ScaleFactorOf(Joined, Configuration.Blocks, 1, Subband);
    if MidScale + SideScale < ScaleFactors[0, Subband] + ScaleFactors[1, Subband] then
    begin
      Result := Result or (LongWord(1) shl (Configuration.Subbands - 1 - Subband));
      ScaleFactors[0, Subband] := MidScale;
      ScaleFactors[1, Subband] := SideScale;
      for Block := 0 to Configuration.Blocks - 1 do
      begin
        Samples[Block, 0, Subband] := Joined[Block, 0, Subband];
        Samples[Block, 1, Subband] := Joined[Block, 1, Subband];
      end;
    end;
  end;
end;

function Quantize(Sample, Scale, Bits: LongInt): LongWord;
var
  Levels: Int64;
  Value: Int64;
begin
  Levels := (Int64(1) shl Bits) - 1;
  Value := (Int64(Sample) + (Int64(1) shl (Scale + 1 + SbcSampleFraction))) * Levels;
  Value := Value shr (Scale + 2 + SbcSampleFraction);
  if Value < 0 then
    Value := 0
  else if Value > Levels - 1 then
    Value := Levels - 1;
  Result := LongWord(Value);
end;

procedure WriteHeader(var Writer: TSbcBitWriter; const Configuration: TSbcConfiguration; IsMsbc: Boolean;
  out Crc: Byte);
var
  Second: LongWord;
begin
  if IsMsbc then
  begin
    { The CRC still covers the two (reserved, zero) bytes. }
    WriteSbcBits(Writer, MsbcSyncWord, 8);
    WriteSbcBits(Writer, 0, 16);
    WriteSbcBits(Writer, 0, 8);
    Crc := $0F;
    UpdateSbcCrc(Crc, 0, 16);
    Exit;
  end;
  Second := (LongWord(Configuration.FrequencyIndex) shl 6) or (LongWord(Configuration.Blocks div 4 - 1) shl 4) or
    (LongWord(Configuration.ChannelMode) shl 2) or (LongWord(Configuration.Allocation) shl 1);
  if Configuration.Subbands = 8 then
    Second := Second or 1;
  WriteSbcBits(Writer, SbcSyncWord, 8);
  WriteSbcBits(Writer, Second, 8);
  WriteSbcBits(Writer, LongWord(Configuration.Bitpool), 8);
  { The CRC's place, filled in once the scale factors are known. }
  WriteSbcBits(Writer, 0, 8);
  Crc := $0F;
  UpdateSbcCrc(Crc, Second, 8);
  UpdateSbcCrc(Crc, LongWord(Configuration.Bitpool), 8);
end;

function EncodeSbcFrame(var Encoder: TSbcEncoder; Samples: PSmallInt; Output: PByte; Capacity: LongWord): LongWord;
var
  Configuration: TSbcConfiguration;
  SubbandSamples: TSbcSubbandSamples;
  ScaleFactors, Bits: TSbcChannelValues;
  BlockInput: array[0..SbcMaximumSubbands - 1] of LongInt;
  Writer: TSbcBitWriter;
  Crc: Byte;
  Block, Channel, Subband, Index: LongInt;
  Joins: LongWord;
begin
  Result := 0;
  Configuration := Encoder.Configuration;
  if Capacity < SbcFrameLength(Configuration) then
    Exit;
  for Block := 0 to Configuration.Blocks - 1 do
    for Channel := 0 to Encoder.Channels - 1 do
    begin
      for Index := 0 to Configuration.Subbands - 1 do
        BlockInput[Index] := Samples[(Block * Configuration.Subbands + Index) * Encoder.Channels + Channel];
      AnalyzeSbcBlock(Encoder, Channel, @BlockInput[0], @SubbandSamples[Block, Channel, 0]);
    end;
  ZeroMemory(@ScaleFactors, SizeOf(ScaleFactors));
  for Channel := 0 to Encoder.Channels - 1 do
    for Subband := 0 to Configuration.Subbands - 1 do
    begin
      ScaleFactors[Channel, Subband] := ScaleFactorOf(SubbandSamples, Configuration.Blocks, Channel, Subband);
      ClampToScale(SubbandSamples, Configuration.Blocks, Channel, Subband, ScaleFactors[Channel, Subband]);
    end;
  Joins := 0;
  if Configuration.ChannelMode = SbcModeJointStereo then
    Joins := ChooseJoins(Configuration, SubbandSamples, ScaleFactors);
  AllocateSbcBits(Configuration, ScaleFactors, Bits);

  StartSbcWriter(Writer, Output, Capacity);
  WriteHeader(Writer, Configuration, Encoder.IsMsbc, Crc);
  if Configuration.ChannelMode = SbcModeJointStereo then
  begin
    WriteSbcBits(Writer, Joins, Configuration.Subbands);
    UpdateSbcCrc(Crc, Joins, Configuration.Subbands);
  end;
  for Channel := 0 to Encoder.Channels - 1 do
    for Subband := 0 to Configuration.Subbands - 1 do
    begin
      WriteSbcBits(Writer, LongWord(ScaleFactors[Channel, Subband]), 4);
      UpdateSbcCrc(Crc, LongWord(ScaleFactors[Channel, Subband]), 4);
    end;
  Output[3] := Crc;
  for Block := 0 to Configuration.Blocks - 1 do
    for Channel := 0 to Encoder.Channels - 1 do
      for Subband := 0 to Configuration.Subbands - 1 do
        if Bits[Channel, Subband] > 0 then
          WriteSbcBits(Writer, Quantize(SubbandSamples[Block, Channel, Subband], ScaleFactors[Channel, Subband],
            Bits[Channel, Subband]), Bits[Channel, Subband]);
  if Writer.Failed then
    Exit;
  Inc(Encoder.FramesEncoded);
  Result := SbcFrameLength(Configuration);
end;

end.
