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
  The mSBC decoder (HFP 1.7, 5.7: SBC at 16 kHz, mono, 15 blocks,
  8 subbands, loudness, bitpool 26, the AD header with two reserved
  bytes), in integers as the kernel does no floating point: the CRC,
  the scale factors, the bit allocation of Bluetooth.SbcFrames, the
  samples dequantized to Q12, and the synthesis filter bank of the
  A2DP specification (12.6.4): V shifted by 16, the matrix
  N[k][i] = cos((i + 0.5)(k + 4) pi / 8) taken from the analysis
  matrix of Bluetooth.SbcTables (N[k] is M[k + 8] for k < 8 and
  -M[k - 8] after), U from V, the window D = -8 C, ten taps summed.
}
unit Bluetooth.MsbcDecoder;

{$mode objfpc}
{$pointermath on}

interface

uses
  Bluetooth.SbcFrames;

type
  TMsbcDecoder = record
    V: array[0..159] of Int64;
    FramesDecoded: QWord;
    BadFrames: QWord;
  end;

procedure StartMsbcDecoder(out Decoder: TMsbcDecoder);
{ Decodes the 57-byte frame at Data into MsbcFrameSamples samples.
  False (and silence) if it is no mSBC frame or its CRC is wrong. }
function DecodeMsbcFrame(var Decoder: TMsbcDecoder; Data: PByte; Length: LongWord; Samples: PSmallInt): Boolean;

implementation

uses
  Runtime.Memory,
  Bluetooth.SbcTables;

const
  Subbands = 8;

procedure StartMsbcDecoder(out Decoder: TMsbcDecoder);
begin
  ZeroMemory(@Decoder, SizeOf(Decoder));
end;

function Matrix(K, I: Integer): Int64; inline;
begin
  if K < 8 then
    Result := AnalysisMatrix8[I, K + 8]
  else
    Result := -AnalysisMatrix8[I, K - 8];
end;

{ An arithmetic shift right. }
function ShiftDown(Value: Int64; Count: Integer): Int64; inline;
begin
  if Value >= 0 then
    Result := Value shr Count
  else
    Result := -((-Value - 1) shr Count) - 1;
end;

procedure Synthesize(var Decoder: TMsbcDecoder; Subband: PInt64; Output: PSmallInt);
var
  I, K, J: Integer;
  U: array[0..79] of Int64;
  Sum: Int64;
begin
  for I := 159 downto 16 do
    Decoder.V[I] := Decoder.V[I - 16];
  for K := 0 to 15 do
  begin
    Sum := 0;
    for I := 0 to Subbands - 1 do
      Sum := Sum + Matrix(K, I) * Subband[I];
    Decoder.V[K] := ShiftDown(Sum, 28);
  end;
  for I := 0 to 4 do
    for J := 0 to Subbands - 1 do
    begin
      U[I * 16 + J] := Decoder.V[I * 32 + J];
      U[I * 16 + 8 + J] := Decoder.V[I * 32 + 24 + J];
    end;
  for J := 0 to Subbands - 1 do
  begin
    Sum := 0;
    for I := 0 to 9 do
      Sum := Sum + ShiftDown(U[J + 8 * I] * AnalysisWindow8[J + 8 * I], 31);
    { Times -8, from Q12. }
    Sum := ShiftDown(-Sum * 8, 12);
    if Sum > 32767 then
      Sum := 32767
    else if Sum < -32768 then
      Sum := -32768;
    Output[J] := SmallInt(Sum);
  end;
end;

function DecodeMsbcFrame(var Decoder: TMsbcDecoder; Data: PByte; Length: LongWord; Samples: PSmallInt): Boolean;
var
  Configuration: TSbcConfiguration;
  Reader: TSbcBitReader;
  ScaleFactors, Bits: TSbcChannelValues;
  Crc, Computed: Byte;
  Block, Subband: Integer;
  Quantized: Int64;
  Levels: Int64;
  Row: array[0..Subbands - 1] of Int64;
  Values: array[0..MsbcBlocks - 1, 0..Subbands - 1] of Int64;
begin
  Result := False;
  ZeroMemory(Samples, MsbcFrameSamples * SizeOf(SmallInt));
  if (Length < MsbcFrameLength) or (Data[0] <> MsbcSyncWord) then
  begin
    Inc(Decoder.BadFrames);
    Exit;
  end;
  StartSbcReader(Reader, Data, Length);
  ReadSbcBits(Reader, 8);
  ReadSbcBits(Reader, 16);
  Crc := ReadSbcBits(Reader, 8);
  Computed := $0F;
  UpdateSbcCrc(Computed, LongWord(Data[1]) shl 8 or Data[2], 16);
  ZeroMemory(@ScaleFactors, SizeOf(ScaleFactors));
  for Subband := 0 to Subbands - 1 do
  begin
    ScaleFactors[0, Subband] := ReadSbcBits(Reader, 4);
    UpdateSbcCrc(Computed, LongWord(ScaleFactors[0, Subband]), 4);
  end;
  if Computed <> Crc then
  begin
    Inc(Decoder.BadFrames);
    Exit;
  end;
  Configuration.FrequencyIndex := 0;
  Configuration.Blocks := MsbcBlocks;
  Configuration.ChannelMode := SbcModeMono;
  Configuration.Allocation := SbcAllocationLoudness;
  Configuration.Subbands := Subbands;
  Configuration.Bitpool := MsbcBitpool;
  AllocateSbcBits(Configuration, ScaleFactors, Bits);
  for Block := 0 to MsbcBlocks - 1 do
    for Subband := 0 to Subbands - 1 do
      if Bits[0, Subband] = 0 then
        Values[Block, Subband] := 0
      else
      begin
        Quantized := ReadSbcBits(Reader, Bits[0, Subband]);
        Levels := (Int64(1) shl Bits[0, Subband]) - 1;
        { 2^(sf+1) ((2q + 1) / levels - 1), in Q12. }
        Values[Block, Subband] := ((Quantized * 2 + 1) shl (ScaleFactors[0, Subband] + 13)) div Levels -
          (Int64(1) shl (ScaleFactors[0, Subband] + 13));
      end;
  if Reader.Failed then
  begin
    Inc(Decoder.BadFrames);
    Exit;
  end;
  for Block := 0 to MsbcBlocks - 1 do
  begin
    for Subband := 0 to Subbands - 1 do
      Row[Subband] := Values[Block, Subband];
    Synthesize(Decoder, @Row[0], Samples + Block * Subbands);
  end;
  Inc(Decoder.FramesDecoded);
  Result := True;
end;

end.
