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
  LZNT1, the compression of NTFS compressed attributes (translated from
  ntfs-3g's compress.c, GPL-2.0-or-later).

  A compressed attribute is cut into compression units (16 clusters).
  A unit whose clusters are all allocated is stored as it is; one that
  is wholly a hole reads as zeros; otherwise its allocated clusters
  (the first ones) hold the compressed unit and the rest is a hole.

  The compressed unit is a series of chunks, each of up to 4096 bytes
  of data: a two byte header (bits 0-11: the chunk's size less 3, bit
  15: compressed) and then either the 4096 bytes as they are, or tag
  bytes, each followed by eight tokens: a literal byte (tag bit 0) or a
  two byte back reference (bit 1) whose split between distance and
  length depends on how far into the chunk it is. A zero header ends
  the unit; what is left reads as zeros.
}
unit FileSystem.Ntfs.Compression;

{$mode objfpc}
{$pointermath on}

interface

{ Decompresses one compression unit: Source (SourceLength bytes) into
  Destination (DestinationLength bytes, a multiple of 4096), padding
  with zeros. False if the data is malformed. }
function DecompressLznt1(Source: PByte; SourceLength: LongWord; Destination: PByte;
  DestinationLength: LongWord): Boolean;

implementation

uses
  Runtime.Memory;

const
  ChunkSize = 4096;
  ChunkSizeMask = $0FFF;
  ChunkIsCompressed = $8000;

{ Decompresses the tokens of one compressed chunk (from Source to
  SourceEnd) into Destination (ChunkSize bytes). }
function DecompressChunk(Source, SourceEnd: PByte; Destination: PByte): Boolean;
var
  Written: LongWord;
  Tag: Byte;
  Token: Integer;
  Shift: LongWord;
  Position: LongWord;
  Phrase: Word;
  Distance: LongWord;
  Length: LongWord;
  Index: LongWord;
begin
  Written := 0;
  while Source < SourceEnd do
  begin
    Tag := Source^;
    Inc(Source);
    for Token := 0 to 7 do
    begin
      if Source >= SourceEnd then
        Break;
      if (Tag and 1) = 0 then
      begin
        if Written >= ChunkSize then
          Exit(False);
        Destination[Written] := Source^;
        Inc(Written);
        Inc(Source);
      end
      else
      begin
        { A back reference: not the first token of a chunk. }
        if (Written = 0) or (Source + 1 >= SourceEnd) then
          Exit(False);
        Shift := 0;
        Position := Written - 1;
        while Position >= $10 do
        begin
          Position := Position shr 1;
          Inc(Shift);
        end;
        Phrase := PWord(Source)^;
        Inc(Source, 2);
        Distance := (LongWord(Phrase) shr (12 - Shift)) + 1;
        Length := (LongWord(Phrase) and ($FFF shr Shift)) + 3;
        if (Distance > Written) or (Written + Length > ChunkSize) then
          Exit(False);
        { Byte by byte: the copy may overlap what it writes. }
        Index := 0;
        while Index < Length do
        begin
          Destination[Written] := Destination[Written - Distance];
          Inc(Written);
          Inc(Index);
        end;
      end;
      Tag := Tag shr 1;
    end;
  end;
  { A chunk that ends early is padded with zeros. }
  if Written < ChunkSize then
    ZeroMemory(@Destination[Written], ChunkSize - Written);
  Result := True;
end;

function DecompressLznt1(Source: PByte; SourceLength: LongWord; Destination: PByte;
  DestinationLength: LongWord): Boolean;
var
  SourceEnd: PByte;
  Done: LongWord;
  Header: Word;
  ChunkEnd: PByte;
begin
  SourceEnd := Source + SourceLength;
  Done := 0;
  while Done < DestinationLength do
  begin
    if Source + 2 > SourceEnd then
      Break;
    Header := PWord(Source)^;
    if Header = 0 then
      Break;
    ChunkEnd := Source + (Header and ChunkSizeMask) + 3;
    if (ChunkEnd > SourceEnd) or (Done + ChunkSize > DestinationLength) then
      Exit(False);
    Inc(Source, 2);
    if (Header and ChunkIsCompressed) = 0 then
    begin
      if ChunkEnd - Source <> ChunkSize then
        Exit(False);
      CopyMemory(@Destination[Done], Source, ChunkSize);
    end
    else if not DecompressChunk(Source, ChunkEnd, @Destination[Done]) then
      Exit(False);
    Source := ChunkEnd;
    Done := Done + ChunkSize;
  end;
  if Done < DestinationLength then
    ZeroMemory(@Destination[Done], DestinationLength - Done);
  Result := True;
end;

end.
