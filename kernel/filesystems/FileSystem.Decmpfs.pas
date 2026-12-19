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
  Files compressed by the Mac (decmpfs), on HFS+ and APFS alike: the
  file has the "compressed" BSD flag and no data of its own; its
  com.apple.decmpfs extended attribute starts with a little-endian
  header ("fpmc", the compression type, the size of the data) and
  either holds the compressed data itself (inline types) or says it is
  in the resource fork, cut in chunks of 64 KiB of output each:

    zlib, raw (4, 10)   a Resource Manager fork: a 256-byte header, at
                        $100 the length of the "cmpf" resource and in it
                        the number of chunks and a table of offsets and
                        lengths (little-endian, from $104), then a
                        50-byte resource map
    LZVN, LZFSE (8, 12) a table of chunk offsets from the fork's start
                        (little-endian, one more than chunks)

  A chunk (or inline data) that starts with the kind's marker is stored
  as it is after it ($xF for zlib, $06 for LZVN, $FF for LZFSE; the raw
  kinds' first byte, $CC as the Mac writes it, is always such a
  marker). As the format was learnt from other implementations (7-Zip's
  HFS reader and Linux's APFS driver were read, not translated), anything
  else is
  refused as unsupported: dedup (5) and LZBITMAP (13, 14) kinds among
  them.

  Reading decodes one chunk at a time and keeps the last one decoded.
}
unit FileSystem.Decmpfs;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types;

const
  DecmpfsAttributeName = 'com.apple.decmpfs';
  DecmpfsResourceForkName = 'com.apple.ResourceFork';
  DecmpfsMagic = $636D7066;
  DecmpfsHeaderSize = 16;
  DecmpfsChunkSize = 65536;
  { The BSD flag of compressed files. }
  CompressedFileFlag = $20;
  { Inline data decoded at once may be this large at most. }
  MaximumInlineOutput = 4 * 1024 * 1024;
  { The most chunks a file may have (64 GiB). }
  MaximumChunks = 1024 * 1024;

type
  { Reads Length bytes at Offset of the file's resource fork. }
  TResourceReader = function(Context: Pointer; Offset: QWord; Length: QWord; Buffer: PByte): TFileSystemStatus;

  TCompressionState = record
    Kind: LongWord;
    UncompressedSize: QWord;
    UsesResourceFork: Boolean;
    { Inline kinds: the data after the header (owned). }
    InlineData: PByte;
    InlineLength: LongWord;
    { Resource fork kinds: where each chunk is in the fork. }
    ChunkOffsets: PQWord;
    ChunkLengths: PLongWord;
    ChunkCount: LongWord;
    { The last chunk decoded (index ChunkCacheIndex, -1 for none); inline
      kinds keep their whole output here as chunk 0. }
    ChunkCache: PByte;
    ChunkCacheIndex: LongInt;
    ChunkCacheLength: LongWord;
  end;

{ Takes the decmpfs attribute's value: StatusUnsupported for a kind not
  read, StatusCorrupted for a damaged header. The resource fork's chunk
  table is read next (LoadChunkTable) for the kinds that use it. }
function ParseDecmpfs(Value: PByte; ValueLength: LongWord; out State: TCompressionState): TFileSystemStatus;
{ Reads the chunk table of a resource fork kind (ResourceSize bytes). }
function LoadChunkTable(var State: TCompressionState; ResourceSize: QWord; Reader: TResourceReader;
  Context: Pointer): TFileSystemStatus;
{ Reads the uncompressed bytes. }
function ReadCompressed(var State: TCompressionState; Offset: QWord; Buffer: PByte; ByteCount: QWord;
  out BytesRead: QWord; Reader: TResourceReader; Context: Pointer): TFileSystemStatus;
procedure FreeCompressionState(var State: TCompressionState);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Runtime.Inflate,
  Runtime.Lzvn,
  Runtime.Lzfse;

const
  KindUncompressedInline = 1;
  KindZlibInline = 3;
  KindZlibResource = 4;
  KindLzvnInline = 7;
  KindLzvnResource = 8;
  KindRawInline = 9;
  KindRawResource = 10;
  KindLzfseInline = 11;
  KindLzfseResource = 12;

  ResourceHeaderSize = $100;
  ResourceMapSize = 50;
  LzvnRawMarker = $06;
  LzfseRawMarker = $FF;

function Load32(Data: PByte): LongWord; inline;
begin
  Result := Data[0] or (LongWord(Data[1]) shl 8) or (LongWord(Data[2]) shl 16) or (LongWord(Data[3]) shl 24);
end;

function Load64(Data: PByte): QWord; inline;
begin
  Result := QWord(Load32(Data)) or (QWord(Load32(Data + 4)) shl 32);
end;

function LoadBig32(Data: PByte): LongWord; inline;
begin
  Result := (LongWord(Data[0]) shl 24) or (LongWord(Data[1]) shl 16) or (LongWord(Data[2]) shl 8) or Data[3];
end;

procedure FreeCompressionState(var State: TCompressionState);
begin
  FreeKernelMemory(State.InlineData);
  FreeKernelMemory(State.ChunkOffsets);
  FreeKernelMemory(State.ChunkLengths);
  FreeKernelMemory(State.ChunkCache);
  ZeroMemory(@State, SizeOf(State));
  State.ChunkCacheIndex := -1;
end;

function ParseDecmpfs(Value: PByte; ValueLength: LongWord; out State: TCompressionState): TFileSystemStatus;
begin
  ZeroMemory(@State, SizeOf(State));
  State.ChunkCacheIndex := -1;
  if (ValueLength < DecmpfsHeaderSize) or (Load32(Value) <> DecmpfsMagic) then
    Exit(StatusCorrupted);
  State.Kind := Load32(Value + 4);
  State.UncompressedSize := Load64(Value + 8);
  case State.Kind of
    KindZlibResource, KindLzvnResource, KindRawResource, KindLzfseResource:
      begin
        State.UsesResourceFork := True;
        Exit(StatusSuccess);
      end;
    KindUncompressedInline, KindZlibInline, KindLzvnInline, KindRawInline, KindLzfseInline:
      ;
  else
    Exit(StatusUnsupported);
  end;
  if State.UncompressedSize > MaximumInlineOutput then
    Exit(StatusUnsupported);
  State.InlineLength := ValueLength - DecmpfsHeaderSize;
  State.InlineData := PByte(AllocateKernelMemory(State.InlineLength + 1));
  if State.InlineData = nil then
    Exit(StatusOutOfMemory);
  if State.InlineLength > 0 then
    MoveMemory(State.InlineData, @Value[DecmpfsHeaderSize], State.InlineLength);
  Result := StatusSuccess;
end;

function ChunkCountFor(Size: QWord): QWord; inline;
begin
  Result := (Size + DecmpfsChunkSize - 1) div DecmpfsChunkSize;
end;

function AllocateTable(var State: TCompressionState; Count: LongWord): Boolean;
begin
  State.ChunkCount := Count;
  State.ChunkOffsets := PQWord(AllocateKernelMemory(QWord(Count + 1) * SizeOf(QWord)));
  State.ChunkLengths := PLongWord(AllocateKernelMemory(QWord(Count + 1) * SizeOf(LongWord)));
  Result := (State.ChunkOffsets <> nil) and (State.ChunkLengths <> nil);
end;

function LoadZlibTable(var State: TCompressionState; ResourceSize: QWord; Reader: TResourceReader;
  Context: Pointer): TFileSystemStatus;
var
  Header: array[0..15] of Byte;
  Counts: array[0..7] of Byte;
  DataOffset, DataLength, ResourceLength: LongWord;
  Count: LongWord;
  Table: PByte;
  Index: LongWord;
  Offset, Length: LongWord;
begin
  if ResourceSize < ResourceHeaderSize + 8 then
    Exit(StatusCorrupted);
  Result := Reader(Context, 0, SizeOf(Header), @Header[0]);
  if Result = StatusSuccess then
    Result := Reader(Context, ResourceHeaderSize, SizeOf(Counts), @Counts[0]);
  if Result <> StatusSuccess then
    Exit;
  DataOffset := LoadBig32(@Header[0]);
  DataLength := LoadBig32(@Header[8]);
  ResourceLength := LoadBig32(@Counts[0]);
  Count := Load32(@Counts[4]);
  if (DataOffset <> ResourceHeaderSize) or (QWord(DataOffset) + DataLength > ResourceSize) or
     (ResourceLength + 4 <> DataLength) or (Count <> ChunkCountFor(State.UncompressedSize)) or
     (Count > MaximumChunks) or (QWord(Count) * 8 + 4 > ResourceLength) then
    Exit(StatusCorrupted);
  if not AllocateTable(State, Count) then
    Exit(StatusOutOfMemory);
  Table := PByte(AllocateKernelMemory(QWord(Count) * 8 + 1));
  if Table = nil then
    Exit(StatusOutOfMemory);
  Result := Reader(Context, ResourceHeaderSize + 8, QWord(Count) * 8, Table);
  for Index := 1 to Count do
  begin
    if Result <> StatusSuccess then
      Break;
    Offset := Load32(Table + 8 * (Index - 1));
    Length := Load32(Table + 8 * (Index - 1) + 4);
    if (Length = 0) or (Length > DecmpfsChunkSize + 1) or (QWord(Offset) + Length > ResourceLength) then
      Result := StatusCorrupted;
    { Offsets count from the chunk count, after the resource's length. }
    State.ChunkOffsets[Index - 1] := ResourceHeaderSize + 4 + QWord(Offset);
    State.ChunkLengths[Index - 1] := Length;
  end;
  FreeKernelMemory(Table);
end;

function LoadOffsetTable(var State: TCompressionState; ResourceSize: QWord; Reader: TResourceReader;
  Context: Pointer): TFileSystemStatus;
var
  Count: LongWord;
  Table: PByte;
  Index: LongWord;
  Start, Finish: LongWord;
begin
  Count := LongWord(ChunkCountFor(State.UncompressedSize));
  if (ChunkCountFor(State.UncompressedSize) > MaximumChunks) or (QWord(Count + 1) * 4 > ResourceSize) then
    Exit(StatusCorrupted);
  if not AllocateTable(State, Count) then
    Exit(StatusOutOfMemory);
  Table := PByte(AllocateKernelMemory(QWord(Count + 1) * 4));
  if Table = nil then
    Exit(StatusOutOfMemory);
  Result := Reader(Context, 0, QWord(Count + 1) * 4, Table);
  if (Result = StatusSuccess) and (Load32(Table) <> (Count + 1) * 4) then
    Result := StatusCorrupted;
  for Index := 1 to Count do
  begin
    if Result <> StatusSuccess then
      Break;
    Start := Load32(Table + 4 * (Index - 1));
    Finish := Load32(Table + 4 * Index);
    if (Finish <= Start) or (Finish > ResourceSize) or (Finish - Start > DecmpfsChunkSize + 1) then
      Result := StatusCorrupted;
    State.ChunkOffsets[Index - 1] := Start;
    State.ChunkLengths[Index - 1] := Finish - Start;
  end;
  FreeKernelMemory(Table);
end;

function LoadChunkTable(var State: TCompressionState; ResourceSize: QWord; Reader: TResourceReader;
  Context: Pointer): TFileSystemStatus;
begin
  if not State.UsesResourceFork or (State.UncompressedSize = 0) then
    Exit(StatusSuccess);
  if (State.Kind = KindZlibResource) or (State.Kind = KindRawResource) then
    Result := LoadZlibTable(State, ResourceSize, Reader, Context)
  else
    Result := LoadOffsetTable(State, ResourceSize, Reader, Context);
end;

{ Decodes one chunk (or the inline data) of Kind into Output, which
  must come out exactly Expected bytes long. }
function DecodeChunk(Kind: LongWord; Data: PByte; Length: LongWord; Output: PByte; Expected: LongWord): Boolean;
var
  Produced: PtrUInt;
  Distance: PtrUInt;
  Marker: Integer;
begin
  Result := False;
  if Length = 0 then
    Exit(Expected = 0);
  case Kind of
    KindZlibInline, KindZlibResource:
      if (Data[0] and $0F) = $0F then
        Marker := Data[0]
      else
        Marker := -1;
    KindLzvnInline, KindLzvnResource: Marker := LzvnRawMarker;
    KindLzfseInline, KindLzfseResource: Marker := LzfseRawMarker;
    { The stored kinds' first byte is a marker whatever it holds. }
    KindRawInline, KindRawResource: Marker := Data[0];
  else
    Marker := -1;
  end;
  if Kind = KindUncompressedInline then
  begin
    if Length < Expected then
      Exit;
    MoveMemory(Output, Data, Expected);
    Exit(True);
  end;
  if (Marker >= 0) and (Data[0] = Marker) and (Length = Expected + 1) then
  begin
    MoveMemory(Output, @Data[1], Expected);
    Exit(True);
  end;
  case Kind of
    KindZlibInline, KindZlibResource:
      Result := InflateZlib(Data, Length, Output, Expected, Produced);
    KindLzvnInline, KindLzvnResource:
      begin
        Distance := 0;
        Result := DecodeLzvn(Data, Length, Output, Expected, 0, Distance, False, Produced);
      end;
    KindLzfseInline, KindLzfseResource:
      Result := DecodeLzfse(Data, Length, Output, Expected, Produced);
    KindRawInline, KindRawResource:
      begin
        if Length < Expected then
          Exit;
        MoveMemory(Output, Data, Expected);
        Produced := Expected;
        Result := True;
      end;
  end;
  Result := Result and (Produced = Expected);
end;

function LoadChunk(var State: TCompressionState; Index: LongWord; Reader: TResourceReader;
  Context: Pointer): TFileSystemStatus;
var
  Expected: QWord;
  Compressed: PByte;
begin
  if LongInt(Index) = State.ChunkCacheIndex then
    Exit(StatusSuccess);
  State.ChunkCacheIndex := -1;
  if State.UsesResourceFork then
  begin
    Expected := State.UncompressedSize - QWord(Index) * DecmpfsChunkSize;
    if Expected > DecmpfsChunkSize then
      Expected := DecmpfsChunkSize;
  end
  else
    Expected := State.UncompressedSize;
  if State.ChunkCache = nil then
  begin
    if State.UsesResourceFork then
      State.ChunkCache := PByte(AllocateKernelMemory(DecmpfsChunkSize))
    else
      State.ChunkCache := PByte(AllocateKernelMemory(State.UncompressedSize + 1));
    if State.ChunkCache = nil then
      Exit(StatusOutOfMemory);
  end;
  if not State.UsesResourceFork then
  begin
    if not DecodeChunk(State.Kind, State.InlineData, State.InlineLength, State.ChunkCache, LongWord(Expected)) then
      Exit(StatusCorrupted);
  end
  else
  begin
    Compressed := PByte(AllocateKernelMemory(State.ChunkLengths[Index] + 1));
    if Compressed = nil then
      Exit(StatusOutOfMemory);
    Result := Reader(Context, State.ChunkOffsets[Index], State.ChunkLengths[Index], Compressed);
    if (Result = StatusSuccess) and
       not DecodeChunk(State.Kind, Compressed, State.ChunkLengths[Index], State.ChunkCache, LongWord(Expected)) then
      Result := StatusCorrupted;
    FreeKernelMemory(Compressed);
    if Result <> StatusSuccess then
      Exit;
  end;
  State.ChunkCacheIndex := Index;
  State.ChunkCacheLength := LongWord(Expected);
  Result := StatusSuccess;
end;

function ReadCompressed(var State: TCompressionState; Offset: QWord; Buffer: PByte; ByteCount: QWord;
  out BytesRead: QWord; Reader: TResourceReader; Context: Pointer): TFileSystemStatus;
var
  Index: QWord;
  Within, Piece: QWord;
begin
  BytesRead := 0;
  Result := StatusSuccess;
  if Offset >= State.UncompressedSize then
    Exit;
  if ByteCount > State.UncompressedSize - Offset then
    ByteCount := State.UncompressedSize - Offset;
  while BytesRead < ByteCount do
  begin
    if State.UsesResourceFork then
    begin
      Index := (Offset + BytesRead) div DecmpfsChunkSize;
      Within := (Offset + BytesRead) mod DecmpfsChunkSize;
      if Index >= State.ChunkCount then
        Exit(StatusCorrupted);
    end
    else
    begin
      Index := 0;
      Within := Offset + BytesRead;
    end;
    Result := LoadChunk(State, LongWord(Index), Reader, Context);
    if Result <> StatusSuccess then
      Exit;
    Piece := State.ChunkCacheLength - Within;
    if Piece > ByteCount - BytesRead then
      Piece := ByteCount - BytesRead;
    MoveMemory(@Buffer[BytesRead], @State.ChunkCache[Within], Piece);
    Inc(BytesRead, Piece);
  end;
end;

end.
