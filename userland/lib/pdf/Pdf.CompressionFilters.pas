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

  As an additional permission under section 7 of the GNU General Public
  License, version 3, this file is covered by the FreePascalOS Platform
  Linking Exception, version 1.0: independent applications targeting
  FreePascalOS may link with it under terms of their choice. See the
  LICENSE.exception file for the exact terms.
}

{
  FlateDecode and LZWDecode (ISO 32000-1, 7.4.4) and their predictors.

  Flate is zlib data, inflated by libcompression's TInflater. Files get
  it wrong in every way: a bad Adler-32, data cut short, a missing zlib
  header (raw deflate). Whatever inflates before the error is kept, and
  data whose header is not zlib's is tried as raw deflate.

  LZW codes start at 9 bits and grow to 12; 256 clears the table, 257
  ends. EarlyChange 1 (the default) widens the codes one entry early,
  as TIFF's old encoders did.

  Predictors (DecodeParms /Predictor): 2 is TIFF's horizontal
  differencing, 10-15 PNG's per-row filters (each row carries its filter
  type, whatever the number says); rows are Colors x BitsPerComponent x
  Columns bits.
}
unit Pdf.CompressionFilters;

{$mode objfpc}
{$H+}
{$pointermath on}

interface

uses
  SysUtils,
  Pdf.ByteBuffers;

type
  TPredictorParameters = record
    Predictor: LongInt;
    Colors: LongInt;
    BitsPerComponent: LongInt;
    Columns: LongInt;
  end;

function DefaultPredictorParameters: TPredictorParameters;
function DecodeFlate(Data: PByte; Count: SizeInt): TBytes;
function DecodeLzw(Data: PByte; Count: SizeInt; EarlyChange: Boolean): TBytes;
{ Undoes the predictor; Data unchanged when there is none. }
function ApplyPredictor(const Data: TBytes; const Parameters: TPredictorParameters): TBytes;

implementation

uses
  Compression.Formats,
  Compression.Inflater;

function DefaultPredictorParameters: TPredictorParameters;
begin
  Result.Predictor := 1;
  Result.Colors := 1;
  Result.BitsPerComponent := 8;
  Result.Columns := 1;
end;

function InflateWith(Format: TCompressionFormat; Data: PByte; Count: SizeInt; out Failed: Boolean): TBytes;
var
  Inflater: TInflater;
  Buffer: TByteBuffer;
  Outcome: TInflateResult;
  Written: SizeInt;
  Room: SizeInt;
begin
  Failed := False;
  StartBuffer(Buffer, Count * 4 + 1024);
  Inflater := TInflater.Create(Format);
  try
    Inflater.SetInput(Data, Count);
    repeat
      Room := Reserve(Buffer, 65536);
      if Room <= 0 then
        Break;
      Written := 0;
      Outcome := Inflater.Decompress(@Buffer.Bytes[Buffer.Count], Room, Written);
      Inc(Buffer.Count, Written);
      if Outcome = InflateFailed then
        Failed := True;
    until Outcome <> InflateOutputFull;
  finally
    Inflater.Free;
  end;
  Result := FinishBuffer(Buffer);
end;

function DecodeFlate(Data: PByte; Count: SizeInt): TBytes;
var
  Failed: Boolean;
  RawResult: TBytes;
begin
  Result := nil;
  if Count <= 0 then
    Exit;
  { A zlib header: the method 8 nibble and a check that divides by 31. }
  if (Count >= 2) and ((Data[0] and $0F) = 8) and ((((Data[0] shl 8) or Data[1]) mod 31) = 0) then
  begin
    Result := InflateWith(FormatZlib, Data, Count, Failed);
    if not Failed or (Length(Result) > 0) then
      Exit;
    { A zlib header with broken data after it: try the data raw. }
    Result := InflateWith(FormatRaw, Data + 2, Count - 2, Failed);
    Exit;
  end;
  RawResult := InflateWith(FormatRaw, Data, Count, Failed);
  Result := RawResult;
end;

function DecodeLzw(Data: PByte; Count: SizeInt; EarlyChange: Boolean): TBytes;
const
  ClearCode = 256;
  EndCode = 257;
  MaximumEntries = 4096;
var
  Buffer: TByteBuffer;
  Prefixes: array[0..MaximumEntries - 1] of Word;
  Suffixes: array[0..MaximumEntries - 1] of Byte;
  Lengths: array[0..MaximumEntries - 1] of Word;
  Stack: array[0..MaximumEntries] of Byte;
  NextEntry, CodeWidth, Code, Previous, Walk, StackSize, Early: LongInt;
  BitBuffer: QWord;
  BitCount: LongInt;
  Position: SizeInt;
  FirstByte: Byte;
begin
  StartBuffer(Buffer, Count * 3);
  for Code := 0 to 255 do
  begin
    Prefixes[Code] := 0;
    Suffixes[Code] := Code;
    Lengths[Code] := 1;
  end;
  if EarlyChange then
    Early := 1
  else
    Early := 0;
  NextEntry := 258;
  CodeWidth := 9;
  Previous := -1;
  FirstByte := 0;
  BitBuffer := 0;
  BitCount := 0;
  Position := 0;
  while not Buffer.Overflowed do
  begin
    while (BitCount < CodeWidth) and (Position < Count) do
    begin
      BitBuffer := (BitBuffer shl 8) or Data[Position];
      Inc(Position);
      Inc(BitCount, 8);
    end;
    if BitCount < CodeWidth then
      Break;
    Code := (BitBuffer shr (BitCount - CodeWidth)) and ((1 shl CodeWidth) - 1);
    Dec(BitCount, CodeWidth);
    if Code = ClearCode then
    begin
      NextEntry := 258;
      CodeWidth := 9;
      Previous := -1;
      Continue;
    end;
    if Code = EndCode then
      Break;
    if Previous < 0 then
    begin
      if Code > 255 then
        Break;
      AppendByte(Buffer, Code);
      FirstByte := Code;
      Previous := Code;
      Continue;
    end;
    StackSize := 0;
    if Code < NextEntry then
      Walk := Code
    else if Code = NextEntry then
    begin
      { The entry being made: the previous string and its own first byte. }
      Stack[0] := FirstByte;
      StackSize := 1;
      Walk := Previous;
    end
    else
      Break;
    while Walk > 255 do
    begin
      if StackSize >= MaximumEntries then
        Break;
      Stack[StackSize] := Suffixes[Walk];
      Inc(StackSize);
      Walk := Prefixes[Walk];
    end;
    Stack[StackSize] := Walk;
    Inc(StackSize);
    FirstByte := Walk;
    while StackSize > 0 do
    begin
      Dec(StackSize);
      AppendByte(Buffer, Stack[StackSize]);
    end;
    if NextEntry < MaximumEntries then
    begin
      Prefixes[NextEntry] := Previous;
      Suffixes[NextEntry] := FirstByte;
      Lengths[NextEntry] := Lengths[Previous] + 1;
      Inc(NextEntry);
    end;
    Previous := Code;
    if NextEntry + Early >= 512 then
      CodeWidth := 10;
    if NextEntry + Early >= 1024 then
      CodeWidth := 11;
    if NextEntry + Early >= 2048 then
      CodeWidth := 12;
  end;
  Result := FinishBuffer(Buffer);
end;

function PaethPredictor(Left, Above, UpperLeft: LongInt): LongInt; inline;
var
  Estimate, DistanceLeft, DistanceAbove, DistanceUpperLeft: LongInt;
begin
  Estimate := Left + Above - UpperLeft;
  DistanceLeft := Abs(Estimate - Left);
  DistanceAbove := Abs(Estimate - Above);
  DistanceUpperLeft := Abs(Estimate - UpperLeft);
  if (DistanceLeft <= DistanceAbove) and (DistanceLeft <= DistanceUpperLeft) then
    Result := Left
  else if DistanceAbove <= DistanceUpperLeft then
    Result := Above
  else
    Result := UpperLeft;
end;

function UndoPng(const Data: TBytes; RowBytes, PixelBytes: SizeInt): TBytes;
var
  Buffer: TByteBuffer;
  Previous, Current: TBytes;
  Position, Index: SizeInt;
  Filter: Byte;
  Left, Above, UpperLeft: LongInt;
begin
  StartBuffer(Buffer, Length(Data));
  SetLength(Previous, RowBytes);
  SetLength(Current, RowBytes);
  FillChar(Previous[0], RowBytes, 0);
  Position := 0;
  while Position < Length(Data) do
  begin
    Filter := Data[Position];
    Inc(Position);
    FillChar(Current[0], RowBytes, 0);
    Index := RowBytes;
    if Index > Length(Data) - Position then
      Index := Length(Data) - Position;
    if Index > 0 then
      Move(Data[Position], Current[0], Index);
    Inc(Position, RowBytes);
    for Index := 0 to RowBytes - 1 do
    begin
      if Index >= PixelBytes then
      begin
        Left := Current[Index - PixelBytes];
        UpperLeft := Previous[Index - PixelBytes];
      end
      else
      begin
        Left := 0;
        UpperLeft := 0;
      end;
      Above := Previous[Index];
      case Filter of
        1: Current[Index] := Byte(Current[Index] + Left);
        2: Current[Index] := Byte(Current[Index] + Above);
        3: Current[Index] := Byte(Current[Index] + (Left + Above) div 2);
        4: Current[Index] := Byte(Current[Index] + PaethPredictor(Left, Above, UpperLeft));
      end;
    end;
    AppendBytes(Buffer, @Current[0], RowBytes);
    Move(Current[0], Previous[0], RowBytes);
    if Buffer.Overflowed then
      Break;
  end;
  Result := FinishBuffer(Buffer);
end;

function UndoTiff(const Data: TBytes; const Parameters: TPredictorParameters; RowBytes: SizeInt): TBytes;
var
  Row, RowStart, Column, Component, BitsPerComponent, Colors, Mask: LongInt;
  Rows: SizeInt;
  Sums: array[0..31] of LongWord;
  Output: TBytes;

  function ReadSample(RowBase: SizeInt; SampleIndex: SizeInt): LongWord;
  var
    BitPosition: SizeInt;
    Bit: LongInt;
  begin
    if BitsPerComponent = 8 then
      Exit(Output[RowBase + SampleIndex]);
    if BitsPerComponent = 16 then
      Exit((Output[RowBase + SampleIndex * 2] shl 8) or Output[RowBase + SampleIndex * 2 + 1]);
    Result := 0;
    BitPosition := SampleIndex * BitsPerComponent;
    for Bit := 0 to BitsPerComponent - 1 do
      Result := (Result shl 1) or ((Output[RowBase + (BitPosition + Bit) div 8] shr
        (7 - (BitPosition + Bit) mod 8)) and 1);
  end;

  procedure WriteSample(RowBase: SizeInt; SampleIndex: SizeInt; Value: LongWord);
  var
    BitPosition, ByteIndex: SizeInt;
    Bit, Shift: LongInt;
  begin
    if BitsPerComponent = 8 then
    begin
      Output[RowBase + SampleIndex] := Byte(Value);
      Exit;
    end;
    if BitsPerComponent = 16 then
    begin
      Output[RowBase + SampleIndex * 2] := Byte(Value shr 8);
      Output[RowBase + SampleIndex * 2 + 1] := Byte(Value);
      Exit;
    end;
    BitPosition := SampleIndex * BitsPerComponent;
    for Bit := 0 to BitsPerComponent - 1 do
    begin
      ByteIndex := RowBase + (BitPosition + Bit) div 8;
      Shift := 7 - (BitPosition + Bit) mod 8;
      if ((Value shr (BitsPerComponent - 1 - Bit)) and 1) <> 0 then
        Output[ByteIndex] := Output[ByteIndex] or (1 shl Shift)
      else
        Output[ByteIndex] := Output[ByteIndex] and not (1 shl Shift);
    end;
  end;

begin
  Output := Copy(Data);
  Result := Output;
  BitsPerComponent := Parameters.BitsPerComponent;
  Colors := Parameters.Colors;
  if (Colors > 32) or (RowBytes <= 0) then
    Exit;
  Mask := (1 shl BitsPerComponent) - 1;
  Rows := Length(Data) div RowBytes;
  for Row := 0 to Rows - 1 do
  begin
    RowStart := Row * RowBytes;
    FillChar(Sums, SizeOf(Sums), 0);
    for Column := 0 to Parameters.Columns - 1 do
      for Component := 0 to Colors - 1 do
      begin
        Sums[Component] := (Sums[Component] + ReadSample(RowStart, Column * Colors + Component)) and Mask;
        WriteSample(RowStart, Column * Colors + Component, Sums[Component]);
      end;
  end;
end;

function ApplyPredictor(const Data: TBytes; const Parameters: TPredictorParameters): TBytes;
var
  RowBits: Int64;
  RowBytes, PixelBytes: SizeInt;
begin
  Result := Data;
  if (Parameters.Predictor <= 1) or (Parameters.Colors < 1) or (Parameters.Colors > 64) or
    not (Parameters.BitsPerComponent in [1, 2, 4, 8, 16]) or (Parameters.Columns < 1) or
    (Parameters.Columns > 1 shl 24) then
    Exit;
  RowBits := Int64(Parameters.Colors) * Parameters.BitsPerComponent * Parameters.Columns;
  RowBytes := (RowBits + 7) div 8;
  PixelBytes := (Parameters.Colors * Parameters.BitsPerComponent + 7) div 8;
  if Parameters.Predictor = 2 then
    Result := UndoTiff(Data, Parameters, RowBytes)
  else if Parameters.Predictor >= 10 then
    Result := UndoPng(Data, RowBytes, PixelBytes);
end;

end.
