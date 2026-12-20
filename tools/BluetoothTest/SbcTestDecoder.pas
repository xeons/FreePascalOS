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
  A small SBC decoder for the host tests (floating point, after the A2DP
  specification's decoder): it reads what Bluetooth.Sbc wrote - header,
  CRC, join bits, scale factors, the bit allocation and the samples -
  and runs the synthesis filter bank (shift V by 2M, matrix with
  N[k][i] = cos((i + 0.5)(k + M/2) pi / M), take U from V, window with
  D = -M C, sum ten taps), so a round trip measures the encoder.
}
unit SbcTestDecoder;

{$mode objfpc}
{$H+}

interface

uses
  Bluetooth.SbcFrames;

type
  TSbcTestDecoder = record
    V: array[0..1, 0..159] of Double;
    CrcErrors: Integer;
  end;

procedure StartSbcTestDecoder(out Decoder: TSbcTestDecoder);
{ Decodes the frame at Data; Samples gets blocks * subbands samples per
  channel, interleaved. False if it is no frame of Configuration or its
  CRC is wrong. }
function DecodeSbcTestFrame(var Decoder: TSbcTestDecoder; Data: PByte; Length: LongWord;
  out Configuration: TSbcConfiguration; Samples: PDouble): Boolean;

implementation

uses
  Bluetooth.SbcTables;

procedure StartSbcTestDecoder(out Decoder: TSbcTestDecoder);
begin
  FillChar(Decoder, SizeOf(Decoder), 0);
end;

function Window(Subbands, Index: Integer): Double;
begin
  if Subbands = 8 then
    Result := AnalysisWindow8[Index] / 2147483648.0
  else
    Result := AnalysisWindow4[Index] / 2147483648.0;
end;

procedure Synthesize(var Decoder: TSbcTestDecoder; Channel, Subbands: Integer; const Subband: array of Double;
  Output: PDouble; Stride: Integer);
var
  I, K, J: Integer;
  U: array[0..79] of Double;
  Sum: Double;
begin
  for I := 20 * Subbands - 1 downto 2 * Subbands do
    Decoder.V[Channel, I] := Decoder.V[Channel, I - 2 * Subbands];
  for K := 0 to 2 * Subbands - 1 do
  begin
    Sum := 0;
    for I := 0 to Subbands - 1 do
      Sum := Sum + Cos((I + 0.5) * (K + Subbands / 2) * Pi / Subbands) * Subband[I];
    Decoder.V[Channel, K] := Sum;
  end;
  for I := 0 to 4 do
    for J := 0 to Subbands - 1 do
    begin
      U[I * 2 * Subbands + J] := Decoder.V[Channel, I * 4 * Subbands + J];
      U[I * 2 * Subbands + Subbands + J] := Decoder.V[Channel, I * 4 * Subbands + 3 * Subbands + J];
    end;
  for J := 0 to Subbands - 1 do
  begin
    Sum := 0;
    for I := 0 to 9 do
      Sum := Sum + U[J + Subbands * I] * Window(Subbands, J + Subbands * I) * -Subbands;
    Output[J * Stride] := Sum;
  end;
end;

function DecodeSbcTestFrame(var Decoder: TSbcTestDecoder; Data: PByte; Length: LongWord;
  out Configuration: TSbcConfiguration; Samples: PDouble): Boolean;
var
  Reader: TSbcBitReader;
  Second, Joins, Crc: LongWord;
  CrcComputed: Byte;
  ScaleFactors, Bits: TSbcChannelValues;
  Channels, Block, Channel, Subband: Integer;
  Values: array[0..15, 0..1, 0..7] of Double;
  Quantized, Levels: Double;
  Mid, Side: Double;
  Row: array[0..7] of Double;
begin
  Result := False;
  FillChar(Configuration, SizeOf(Configuration), 0);
  StartSbcReader(Reader, Data, Length);
  if ReadSbcBits(Reader, 8) <> SbcSyncWord then
    Exit;
  Second := ReadSbcBits(Reader, 8);
  Configuration.FrequencyIndex := (Second shr 6) and 3;
  Configuration.Blocks := 4 * (((Second shr 4) and 3) + 1);
  Configuration.ChannelMode := (Second shr 2) and 3;
  Configuration.Allocation := (Second shr 1) and 1;
  if (Second and 1) <> 0 then
    Configuration.Subbands := 8
  else
    Configuration.Subbands := 4;
  Configuration.Bitpool := ReadSbcBits(Reader, 8);
  Crc := ReadSbcBits(Reader, 8);
  if Length < SbcFrameLength(Configuration) then
    Exit;
  Channels := SbcChannelCount(Configuration);
  CrcComputed := $0F;
  UpdateSbcCrc(CrcComputed, Second, 8);
  UpdateSbcCrc(CrcComputed, LongWord(Configuration.Bitpool), 8);
  Joins := 0;
  if Configuration.ChannelMode = SbcModeJointStereo then
  begin
    Joins := ReadSbcBits(Reader, Configuration.Subbands);
    UpdateSbcCrc(CrcComputed, Joins, Configuration.Subbands);
  end;
  FillChar(ScaleFactors, SizeOf(ScaleFactors), 0);
  for Channel := 0 to Channels - 1 do
    for Subband := 0 to Configuration.Subbands - 1 do
    begin
      ScaleFactors[Channel, Subband] := ReadSbcBits(Reader, 4);
      UpdateSbcCrc(CrcComputed, LongWord(ScaleFactors[Channel, Subband]), 4);
    end;
  if CrcComputed <> Crc then
  begin
    Inc(Decoder.CrcErrors);
    Exit;
  end;
  AllocateSbcBits(Configuration, ScaleFactors, Bits);
  for Block := 0 to Configuration.Blocks - 1 do
    for Channel := 0 to Channels - 1 do
      for Subband := 0 to Configuration.Subbands - 1 do
        if Bits[Channel, Subband] = 0 then
          Values[Block, Channel, Subband] := 0
        else
        begin
          Quantized := ReadSbcBits(Reader, Bits[Channel, Subband]);
          Levels := (1 shl Bits[Channel, Subband]) - 1;
          Values[Block, Channel, Subband] := (1 shl (ScaleFactors[Channel, Subband] + 1)) *
            ((Quantized * 2 + 1) / Levels - 1);
        end;
  if Reader.Failed then
    Exit;
  if Configuration.ChannelMode = SbcModeJointStereo then
    for Block := 0 to Configuration.Blocks - 1 do
      for Subband := 0 to Configuration.Subbands - 1 do
        if (Joins and (1 shl (Configuration.Subbands - 1 - Subband))) <> 0 then
        begin
          Mid := Values[Block, 0, Subband];
          Side := Values[Block, 1, Subband];
          Values[Block, 0, Subband] := Mid + Side;
          Values[Block, 1, Subband] := Mid - Side;
        end;
  for Block := 0 to Configuration.Blocks - 1 do
    for Channel := 0 to Channels - 1 do
    begin
      for Subband := 0 to Configuration.Subbands - 1 do
        Row[Subband] := Values[Block, Channel, Subband];
      Synthesize(Decoder, Channel, Configuration.Subbands, Row,
        Samples + Block * Configuration.Subbands * Channels + Channel, Channels);
    end;
  Result := True;
end;

end.
