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
  What an SBC encoder and decoder share (A2DP specification, Appendix
  B): the configuration and its header bits, the frame length, the bit
  allocation (loudness or SNR, per channel for mono and dual channel,
  over both channels for stereo and joint stereo), the CRC-8 of the
  header and scale factors (x^8 + x^4 + x^3 + x^2 + 1, starting at 0Fh)
  and bit-level writing and reading of the frame, most significant bit
  first.
}
unit Bluetooth.SbcFrames;

{$mode objfpc}
{$pointermath on}

interface

const
  SbcSyncWord = $9C;
  MsbcSyncWord = $AD;
  MsbcBlocks = 15;
  MsbcBitpool = 26;
  MsbcFrameLength = 57;
  MsbcFrameSamples = 120;
  SbcModeMono = 0;
  SbcModeDualChannel = 1;
  SbcModeStereo = 2;
  SbcModeJointStereo = 3;
  SbcAllocationLoudness = 0;
  SbcAllocationSnr = 1;
  SbcMaximumSubbands = 8;
  SbcMaximumBlocks = 16;

type
  PSmallInt = ^SmallInt;

  TSbcConfiguration = record
    { 0: 16 kHz, 1: 32 kHz, 2: 44.1 kHz, 3: 48 kHz. }
    FrequencyIndex: LongInt;
    { 4, 8, 12 or 16 (15 for mSBC). }
    Blocks: LongInt;
    ChannelMode: LongInt;
    Allocation: LongInt;
    { 4 or 8. }
    Subbands: LongInt;
    Bitpool: LongInt;
  end;

  TSbcChannelValues = array[0..1, 0..SbcMaximumSubbands - 1] of LongInt;

  TSbcBitWriter = record
    Data: PByte;
    Capacity: LongWord;
    BitPosition: LongWord;
    Failed: Boolean;
  end;

  TSbcBitReader = record
    Data: PByte;
    Length: LongWord;
    BitPosition: LongWord;
    Failed: Boolean;
  end;

function SbcChannelCount(const Configuration: TSbcConfiguration): LongInt;
{ The frame's length in bytes. }
function SbcFrameLength(const Configuration: TSbcConfiguration): LongWord;
{ Samples per channel a frame codes (blocks times subbands). }
function SbcFrameSamples(const Configuration: TSbcConfiguration): LongWord;
{ False for a configuration SBC does not allow (the bitpool above 16
  times the subbands per channel, say). }
function SbcConfigurationValid(const Configuration: TSbcConfiguration): Boolean;
{ The bits for each subband's samples from the scale factors. }
procedure AllocateSbcBits(const Configuration: TSbcConfiguration; const ScaleFactors: TSbcChannelValues;
  out Bits: TSbcChannelValues);
{ Feeds Count bits of Value (most significant first) into Crc. }
procedure UpdateSbcCrc(var Crc: Byte; Value: LongWord; Count: LongInt);

procedure StartSbcWriter(out Writer: TSbcBitWriter; Data: PByte; Capacity: LongWord);
procedure WriteSbcBits(var Writer: TSbcBitWriter; Value: LongWord; Count: LongInt);
procedure StartSbcReader(out Reader: TSbcBitReader; Data: PByte; Length: LongWord);
function ReadSbcBits(var Reader: TSbcBitReader; Count: LongInt): LongWord;

implementation

uses
  Runtime.Memory,
  Bluetooth.SbcTables;

function SbcChannelCount(const Configuration: TSbcConfiguration): LongInt;
begin
  if Configuration.ChannelMode = SbcModeMono then
    Result := 1
  else
    Result := 2;
end;

function SbcFrameLength(const Configuration: TSbcConfiguration): LongWord;
var
  Channels, Bits: LongInt;
begin
  Channels := SbcChannelCount(Configuration);
  Result := 4 + LongWord(4 * Configuration.Subbands * Channels) div 8;
  case Configuration.ChannelMode of
    SbcModeMono, SbcModeDualChannel:
      Bits := Configuration.Blocks * Channels * Configuration.Bitpool;
    SbcModeStereo:
      Bits := Configuration.Blocks * Configuration.Bitpool;
  else
    Bits := Configuration.Subbands + Configuration.Blocks * Configuration.Bitpool;
  end;
  Result := Result + LongWord(Bits + 7) div 8;
end;

function SbcFrameSamples(const Configuration: TSbcConfiguration): LongWord;
begin
  Result := LongWord(Configuration.Blocks * Configuration.Subbands);
end;

function SbcConfigurationValid(const Configuration: TSbcConfiguration): Boolean;
var
  Limit: LongInt;
begin
  Result := False;
  if (Configuration.FrequencyIndex < 0) or (Configuration.FrequencyIndex > 3) then
    Exit;
  if not (Configuration.Blocks in [4, 8, 12, 16]) or not (Configuration.Subbands in [4, 8]) then
    Exit;
  if (Configuration.ChannelMode < 0) or (Configuration.ChannelMode > 3) then
    Exit;
  if Configuration.ChannelMode in [SbcModeMono, SbcModeDualChannel] then
    Limit := 16 * Configuration.Subbands
  else
    Limit := 32 * Configuration.Subbands;
  if Limit > 250 then
    Limit := 250;
  Result := (Configuration.Bitpool >= 2) and (Configuration.Bitpool <= Limit);
end;

function LoudnessOffset(const Configuration: TSbcConfiguration; Subband: LongInt): LongInt;
begin
  if Configuration.Subbands = 4 then
    Result := LoudnessOffset4[Configuration.FrequencyIndex, Subband]
  else
    Result := LoudnessOffset8[Configuration.FrequencyIndex, Subband];
end;

procedure ComputeBitNeed(const Configuration: TSbcConfiguration; const ScaleFactors: TSbcChannelValues;
  Channel: LongInt; var BitNeed: TSbcChannelValues);
var
  Subband, Loudness: LongInt;
begin
  for Subband := 0 to Configuration.Subbands - 1 do
    if Configuration.Allocation = SbcAllocationSnr then
      BitNeed[Channel, Subband] := ScaleFactors[Channel, Subband]
    else if ScaleFactors[Channel, Subband] = 0 then
      BitNeed[Channel, Subband] := -5
    else
    begin
      Loudness := ScaleFactors[Channel, Subband] - LoudnessOffset(Configuration, Subband);
      if Loudness > 0 then
        BitNeed[Channel, Subband] := Loudness div 2
      else
        BitNeed[Channel, Subband] := Loudness;
    end;
end;

{ The allocation over the channels First to Last together (one for mono
  and dual channel, both for stereo). }
procedure AllocateOver(const Configuration: TSbcConfiguration; const BitNeed: TSbcChannelValues;
  First, Last: LongInt; var Bits: TSbcChannelValues);
var
  Channel, Subband, MaximumNeed, BitCount, SliceCount, BitSlice: LongInt;
begin
  MaximumNeed := 0;
  for Channel := First to Last do
    for Subband := 0 to Configuration.Subbands - 1 do
      if BitNeed[Channel, Subband] > MaximumNeed then
        MaximumNeed := BitNeed[Channel, Subband];
  BitCount := 0;
  SliceCount := 0;
  BitSlice := MaximumNeed + 1;
  repeat
    Dec(BitSlice);
    BitCount := BitCount + SliceCount;
    SliceCount := 0;
    for Channel := First to Last do
      for Subband := 0 to Configuration.Subbands - 1 do
        if (BitNeed[Channel, Subband] > BitSlice + 1) and (BitNeed[Channel, Subband] < BitSlice + 16) then
          Inc(SliceCount)
        else if BitNeed[Channel, Subband] = BitSlice + 1 then
          Inc(SliceCount, 2);
  until BitCount + SliceCount >= Configuration.Bitpool;
  if BitCount + SliceCount = Configuration.Bitpool then
  begin
    BitCount := BitCount + SliceCount;
    Dec(BitSlice);
  end;
  for Channel := First to Last do
    for Subband := 0 to Configuration.Subbands - 1 do
      if BitNeed[Channel, Subband] < BitSlice + 2 then
        Bits[Channel, Subband] := 0
      else
      begin
        Bits[Channel, Subband] := BitNeed[Channel, Subband] - BitSlice;
        if Bits[Channel, Subband] > 16 then
          Bits[Channel, Subband] := 16;
      end;
  { What is left of the bitpool, subband by subband (channel by channel
    within one). }
  Subband := 0;
  Channel := First;
  while (BitCount < Configuration.Bitpool) and (Subband < Configuration.Subbands) do
  begin
    if (Bits[Channel, Subband] >= 2) and (Bits[Channel, Subband] < 16) then
    begin
      Inc(Bits[Channel, Subband]);
      Inc(BitCount);
    end
    else if (BitNeed[Channel, Subband] = BitSlice + 1) and (Configuration.Bitpool > BitCount + 1) then
    begin
      Bits[Channel, Subband] := 2;
      Inc(BitCount, 2);
    end;
    if Channel = Last then
    begin
      Channel := First;
      Inc(Subband);
    end
    else
      Inc(Channel);
  end;
  Subband := 0;
  Channel := First;
  while (BitCount < Configuration.Bitpool) and (Subband < Configuration.Subbands) do
  begin
    if Bits[Channel, Subband] < 16 then
    begin
      Inc(Bits[Channel, Subband]);
      Inc(BitCount);
    end;
    if Channel = Last then
    begin
      Channel := First;
      Inc(Subband);
    end
    else
      Inc(Channel);
  end;
end;

procedure AllocateSbcBits(const Configuration: TSbcConfiguration; const ScaleFactors: TSbcChannelValues;
  out Bits: TSbcChannelValues);
var
  BitNeed: TSbcChannelValues;
  Channel: LongInt;
begin
  ZeroMemory(@Bits, SizeOf(Bits));
  ZeroMemory(@BitNeed, SizeOf(BitNeed));
  for Channel := 0 to SbcChannelCount(Configuration) - 1 do
    ComputeBitNeed(Configuration, ScaleFactors, Channel, BitNeed);
  if Configuration.ChannelMode in [SbcModeStereo, SbcModeJointStereo] then
    AllocateOver(Configuration, BitNeed, 0, 1, Bits)
  else
    for Channel := 0 to SbcChannelCount(Configuration) - 1 do
      AllocateOver(Configuration, BitNeed, Channel, Channel, Bits);
end;

procedure UpdateSbcCrc(var Crc: Byte; Value: LongWord; Count: LongInt);
var
  Bit: LongInt;
  Incoming, Top: Byte;
begin
  for Bit := Count - 1 downto 0 do
  begin
    Incoming := (Value shr Bit) and 1;
    Top := (Crc shr 7) and 1;
    Crc := Byte(Crc shl 1);
    if (Top xor Incoming) <> 0 then
      Crc := Crc xor $1D;
  end;
end;

procedure StartSbcWriter(out Writer: TSbcBitWriter; Data: PByte; Capacity: LongWord);
var
  Index: LongWord;
begin
  Writer.Data := Data;
  Writer.Capacity := Capacity;
  Writer.BitPosition := 0;
  Writer.Failed := False;
  if Capacity > 0 then
    for Index := 0 to Capacity - 1 do
      Data[Index] := 0;
end;

procedure WriteSbcBits(var Writer: TSbcBitWriter; Value: LongWord; Count: LongInt);
var
  Bit: LongInt;
  ByteIndex: LongWord;
begin
  for Bit := Count - 1 downto 0 do
  begin
    ByteIndex := Writer.BitPosition shr 3;
    if ByteIndex >= Writer.Capacity then
    begin
      Writer.Failed := True;
      Exit;
    end;
    if ((Value shr Bit) and 1) <> 0 then
      Writer.Data[ByteIndex] := Writer.Data[ByteIndex] or Byte($80 shr (Writer.BitPosition and 7));
    Inc(Writer.BitPosition);
  end;
end;

procedure StartSbcReader(out Reader: TSbcBitReader; Data: PByte; Length: LongWord);
begin
  Reader.Data := Data;
  Reader.Length := Length;
  Reader.BitPosition := 0;
  Reader.Failed := False;
end;

function ReadSbcBits(var Reader: TSbcBitReader; Count: LongInt): LongWord;
var
  Bit: LongInt;
  ByteIndex: LongWord;
begin
  Result := 0;
  for Bit := 1 to Count do
  begin
    ByteIndex := Reader.BitPosition shr 3;
    if ByteIndex >= Reader.Length then
    begin
      Reader.Failed := True;
      Exit;
    end;
    Result := (Result shl 1) or ((Reader.Data[ByteIndex] shr (7 - (Reader.BitPosition and 7))) and 1);
    Inc(Reader.BitPosition);
  end;
end;

end.
