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
  Targets for libcompression: the streaming decoders (deflate, zlib,
  gzip, Brotli, Zstandard) with the input in uneven pieces and a small
  output buffer, and the whole-buffer image decoders (xz, gzip, zstd).
  Output past 64 MiB stops a decoder (a bomb is not a finding by
  itself: the callers bound what they take).
}
unit Fuzz.Compression;

{$mode objfpc}
{$H+}

interface

uses
  SysUtils;

procedure FuzzCompression(const Data: TBytes);

implementation

uses
  Compression.Formats, Compression.Errors, Compression.Inflater, Compression.StreamingDecoders,
  Compression.BrotliDecoder, Compression.ZstdDecoder, Compression.DecodeResults, Compression.MemoryImages;

const
  OutputLimit = 64 shl 20;

{ Piece sizes from the data itself, so a finding repeats. }
function PieceSize(const Data: TBytes; Step: LongInt): LongInt;
begin
  if Length(Data) = 0 then
    Exit(1);
  Result := 1 + (Data[(Step * 7919) mod Length(Data)] * 37) mod 4096;
end;

procedure RunInflater(const Data: TBytes; Format: TCompressionFormat);
var
  Inflater: TInflater;
  Output: array[0..999] of Byte;
  Offset, Count, Step: LongInt;
  Written: SizeInt;
  Outcome: TInflateResult;
  Total: Int64;
begin
  Inflater := TInflater.Create(Format);
  try
    Offset := 0;
    Step := 0;
    Total := 0;
    repeat
      Count := PieceSize(Data, Step);
      Inc(Step);
      if Count > Length(Data) - Offset then
        Count := Length(Data) - Offset;
      if Count > 0 then
        Inflater.SetInput(@Data[Offset], Count)
      else
        Inflater.SetInput(nil, 0);
      Inc(Offset, Count);
      repeat
        Outcome := Inflater.Decompress(@Output[0], SizeOf(Output), Written);
        Inc(Total, Written);
      until (Outcome <> InflateOutputFull) or (Total > OutputLimit);
    until (Outcome <> InflateNeedsInput) or (Offset >= Length(Data)) or (Total > OutputLimit);
  finally
    Inflater.Free;
  end;
end;

procedure RunStreaming(const Data: TBytes; Decoder: TStreamingDecoder);
var
  Output: array[0..1499] of Byte;
  Offset, Count, Step: LongInt;
  Written: SizeInt;
  Outcome: TDecompressResult;
  Total: Int64;
begin
  try
    Offset := 0;
    Step := 3;
    Total := 0;
    repeat
      Count := PieceSize(Data, Step);
      Inc(Step);
      if Count > Length(Data) - Offset then
        Count := Length(Data) - Offset;
      if Count > 0 then
        Decoder.SetInput(@Data[Offset], Count)
      else
        Decoder.SetInput(nil, 0);
      Inc(Offset, Count);
      repeat
        Outcome := Decoder.Decompress(@Output[0], SizeOf(Output), Written);
        Inc(Total, Written);
      until (Outcome <> DecompressOutputFull) or (Total > OutputLimit);
    until (Outcome <> DecompressNeedsInput) or (Offset >= Length(Data)) or (Total > OutputLimit);
  finally
    Decoder.Free;
  end;
end;

procedure RunImage(const Data: TBytes);
var
  Workspace: TDecompressionWorkspace;
  Kind: TCompressedImageKind;
  Size: QWord;
  Output: TBytes;
begin
  if Length(Data) = 0 then
    Exit;
  Kind := DetectCompressedImage(@Data[0], Length(Data));
  if Kind = ImageNotCompressed then
    Exit;
  if CompressedImageSize(Kind, @Data[0], Length(Data), Size) <> DecodeSucceeded then
    Exit;
  if Size > OutputLimit then
    Exit;
  SetLength(Output, Size + 1);
  FillChar(Workspace, SizeOf(Workspace), 0);
  DecompressImage(Workspace, Kind, @Data[0], Length(Data), @Output[0], Size);
end;

procedure FuzzCompression(const Data: TBytes);
begin
  RunInflater(Data, FormatAutomatic);
  RunInflater(Data, FormatRaw);
  RunStreaming(Data, TBrotliDecoder.Create);
  RunStreaming(Data, TZstdDecoder.Create);
  RunImage(Data);
end;

end.
