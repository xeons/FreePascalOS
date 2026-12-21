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
  The resize bounds of a FAT12/16/32 or exFAT volume, from its boot
  sector and its FAT (exFAT: its allocation bitmap).

  Shrinking keeps the volume the FAT it is: never below the cluster
  count that makes it FAT16 or FAT32. MinimumBytes holds the used
  clusters (moved to the front); MinimumInPlaceBytes ends after the
  last used cluster. Growing in place is bounded by the entries the FAT
  (and exFAT's bitmap) already has room for.
}
unit Formatting.FatBounds;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.Targets,
  Formatting.Bounds;

{ BootSector: the volume's first 512 bytes, already read. }
function GetFatBounds(Target: TBlockTarget; BootSector: PByte): TResizeBounds;
function GetExFatBounds(Target: TBlockTarget; BootSector: PByte): TResizeBounds;

implementation

uses
  SysUtils,
  Formatting.Bytes,
  Formatting.Options,
  Formatting.FatLayout;

const
  ReadChunk = 1024 * 1024;

type
  TClusterUse = record
    UsedClusters: QWord;
    { The highest cluster number in use, 1 when none is. }
    HighestUsed: QWord;
  end;

function MinimumClustersOf(Kind: TFileSystemKind): QWord;
begin
  case Kind of
    FileSystemFat16: Result := Fat12MaximumClusters + 1;
    FileSystemFat32: Result := Fat16MaximumClusters + 1;
  else
    Result := 1;
  end;
end;

function MaximumClustersOf(Kind: TFileSystemKind): QWord;
begin
  case Kind of
    FileSystemFat12: Result := Fat12MaximumClusters;
    FileSystemFat16: Result := Fat16MaximumClusters;
  else
    Result := Fat32MaximumClusters;
  end;
end;

{ Clusters 2 .. ClusterCount + 1 of the FAT at Offset. }
function ScanFat(Target: TBlockTarget; Offset: QWord; Kind: TFileSystemKind; ClusterCount: QWord): TClusterUse;
var
  Chunk: array of Byte;
  Bytes, ChunkStart, ChunkLength: QWord;
  Cluster, Entry, Position: QWord;
begin
  Result := Default(TClusterUse);
  Result.HighestUsed := 1;
  case Kind of
    FileSystemFat12: Bytes := ((ClusterCount + 2) * 3 + 1) div 2;
    FileSystemFat16: Bytes := (ClusterCount + 2) * 2;
  else
    Bytes := (ClusterCount + 2) * 4;
  end;
  if Kind = FileSystemFat12 then
  begin
    { Small enough to read at once; entries straddle bytes. }
    SetLength(Chunk, Bytes + 1);
    Target.ReadAt(Offset, @Chunk[0], Bytes);
    for Cluster := 2 to ClusterCount + 1 do
    begin
      Position := Cluster * 3 div 2;
      Entry := GetLittle16(@Chunk[0], Position);
      if (Cluster and 1) <> 0 then
        Entry := Entry shr 4
      else
        Entry := Entry and $FFF;
      if Entry <> 0 then
      begin
        Inc(Result.UsedClusters);
        Result.HighestUsed := Cluster;
      end;
    end;
    Exit;
  end;
  SetLength(Chunk, ReadChunk);
  ChunkStart := 0;
  while ChunkStart < Bytes do
  begin
    ChunkLength := Bytes - ChunkStart;
    if ChunkLength > ReadChunk then
      ChunkLength := ReadChunk;
    Target.ReadAt(Offset + ChunkStart, @Chunk[0], ChunkLength);
    Position := 0;
    while Position < ChunkLength do
    begin
      if Kind = FileSystemFat16 then
      begin
        Cluster := (ChunkStart + Position) div 2;
        Entry := GetLittle16(@Chunk[0], Position);
        Inc(Position, 2);
      end
      else
      begin
        Cluster := (ChunkStart + Position) div 4;
        Entry := GetLittle32(@Chunk[0], Position) and $0FFFFFFF;
        Inc(Position, 4);
      end;
      if (Cluster >= 2) and (Entry <> 0) then
      begin
        Inc(Result.UsedClusters);
        Result.HighestUsed := Cluster;
      end;
    end;
    Inc(ChunkStart, ChunkLength);
  end;
end;

{ Fills in the bounds from the data region's start and the clusters. }
procedure FinishBounds(var Bounds: TResizeBounds; const Use: TClusterUse; DataStart, ClusterBytes,
  ClusterCount, InPlaceClusters, MaximumClusters, MinimumClusters: QWord);
var
  Clusters: QWord;
begin
  Bounds.CurrentBytes := DataStart + ClusterCount * ClusterBytes;
  Bounds.UsedBytes := DataStart + Use.UsedClusters * ClusterBytes;
  Clusters := Use.UsedClusters;
  if Clusters < MinimumClusters then
    Clusters := MinimumClusters;
  Bounds.MinimumBytes := DataStart + Clusters * ClusterBytes;
  Clusters := Use.HighestUsed - 1;
  if Clusters < MinimumClusters then
    Clusters := MinimumClusters;
  Bounds.MinimumInPlaceBytes := DataStart + Clusters * ClusterBytes;
  if InPlaceClusters > MaximumClusters then
    InPlaceClusters := MaximumClusters;
  if InPlaceClusters < ClusterCount then
    InPlaceClusters := ClusterCount;
  Bounds.MaximumInPlaceBytes := DataStart + InPlaceClusters * ClusterBytes;
  Bounds.MaximumBytes := DataStart + MaximumClusters * ClusterBytes;
  if Bounds.MinimumBytes > Bounds.CurrentBytes then
    Bounds.MinimumBytes := Bounds.CurrentBytes;
  if Bounds.MinimumInPlaceBytes > Bounds.CurrentBytes then
    Bounds.MinimumInPlaceBytes := Bounds.CurrentBytes;
end;

function GetFatBounds(Target: TBlockTarget; BootSector: PByte): TResizeBounds;
var
  BytesPerSector, SectorsPerCluster, Reserved, FatCopies, RootEntries: QWord;
  TotalSectors, SectorsPerFat, RootSectors, DataStart, ClusterCount, FatEntries, MaximumSectors: QWord;
  Kind: TFileSystemKind;
  Use: TClusterUse;
begin
  Result := Default(TResizeBounds);
  BytesPerSector := GetLittle16(BootSector, 11);
  SectorsPerCluster := BootSector[13];
  Reserved := GetLittle16(BootSector, 14);
  FatCopies := BootSector[16];
  RootEntries := GetLittle16(BootSector, 17);
  TotalSectors := GetLittle16(BootSector, 19);
  if TotalSectors = 0 then
    TotalSectors := GetLittle32(BootSector, 32);
  SectorsPerFat := GetLittle16(BootSector, 22);
  if SectorsPerFat = 0 then
    SectorsPerFat := GetLittle32(BootSector, 36);
  RootSectors := DivideRoundingUp(RootEntries * FatDirectoryEntrySize, BytesPerSector);
  DataStart := Reserved + FatCopies * SectorsPerFat + RootSectors;
  if (SectorsPerFat = 0) or (DataStart >= TotalSectors) or (TotalSectors * BytesPerSector > Target.SizeInBytes) then
    raise EFormatError.Create('the FAT boot sector does not add up');
  ClusterCount := (TotalSectors - DataStart) div SectorsPerCluster;
  Kind := FatKindOfClusterCount(ClusterCount);
  Result.Kind := Kind;
  Result.FormatName := FileSystemKindName(Kind);
  Use := ScanFat(Target, Reserved * BytesPerSector, Kind, ClusterCount);
  case Kind of
    FileSystemFat12: FatEntries := SectorsPerFat * BytesPerSector * 2 div 3;
    FileSystemFat16: FatEntries := SectorsPerFat * BytesPerSector div 2;
  else
    FatEntries := SectorsPerFat * BytesPerSector div 4;
  end;
  FinishBounds(Result, Use, DataStart * BytesPerSector, SectorsPerCluster * BytesPerSector, ClusterCount,
    FatEntries - 2, MaximumClustersOf(Kind), MinimumClustersOf(Kind));
  { The sector count is 32 bits. }
  MaximumSectors := High(LongWord);
  if Result.MaximumBytes > MaximumSectors * BytesPerSector then
    Result.MaximumBytes := MaximumSectors * BytesPerSector;
  if Result.MaximumInPlaceBytes > Result.MaximumBytes then
    Result.MaximumInPlaceBytes := Result.MaximumBytes;
end;

function GetExFatBounds(Target: TBlockTarget; BootSector: PByte): TResizeBounds;
var
  BytesPerSector, ClusterBytes, FatOffset, FatLength, HeapOffset, ClusterCount, RootCluster: QWord;
  Directory: array of Byte;
  Bitmap: array of Byte;
  Position, BitmapCluster, BitmapLength, Cluster, Index: QWord;
  Use: TClusterUse;

  function ClusterOffset(Number: QWord): QWord;
  begin
    Result := (HeapOffset * BytesPerSector) + (Number - 2) * ClusterBytes;
  end;

  function NextCluster(Number: QWord): QWord;
  var
    Entry: LongWord;
  begin
    Target.ReadAt(FatOffset * BytesPerSector + 4 * Number, @Entry, 4);
    Result := LEtoN(Entry);
  end;

begin
  Result := Default(TResizeBounds);
  Result.Kind := FileSystemExFat;
  Result.FormatName := 'exFAT';
  if (BootSector[108] < 9) or (BootSector[108] > 12) or (BootSector[109] > 25 - BootSector[108]) then
    raise EFormatError.Create('the exFAT boot sector does not add up');
  BytesPerSector := QWord(1) shl BootSector[108];
  ClusterBytes := BytesPerSector shl BootSector[109];
  FatOffset := GetLittle32(BootSector, 80);
  FatLength := GetLittle32(BootSector, 84);
  HeapOffset := GetLittle32(BootSector, 88);
  ClusterCount := GetLittle32(BootSector, 92);
  RootCluster := GetLittle32(BootSector, 96);
  if (RootCluster < 2) or (RootCluster >= ClusterCount + 2) or
    (HeapOffset * BytesPerSector + ClusterCount * ClusterBytes > Target.SizeInBytes) then
    raise EFormatError.Create('the exFAT boot sector does not add up');

  { The allocation bitmap's entry, in the root folder's first cluster. }
  SetLength(Directory, ClusterBytes);
  Target.ReadAt(ClusterOffset(RootCluster), @Directory[0], ClusterBytes);
  BitmapCluster := 0;
  BitmapLength := 0;
  Position := 0;
  while Position + 32 <= ClusterBytes do
  begin
    if Directory[Position] = $81 then
    begin
      BitmapCluster := GetLittle32(@Directory[0], Position + 20);
      BitmapLength := GetLittle64(@Directory[0], Position + 24);
      Break;
    end;
    Inc(Position, 32);
  end;
  if (BitmapCluster < 2) or (BitmapLength < DivideRoundingUp(ClusterCount, 8)) then
    raise EFormatError.Create('the exFAT allocation bitmap is missing');

  SetLength(Bitmap, AlignUp(BitmapLength, ClusterBytes));
  Cluster := BitmapCluster;
  Position := 0;
  while Position < BitmapLength do
  begin
    if (Cluster < 2) or (Cluster >= ClusterCount + 2) then
      raise EFormatError.Create('the exFAT allocation bitmap''s chain is broken');
    Target.ReadAt(ClusterOffset(Cluster), @Bitmap[Position], ClusterBytes);
    Inc(Position, ClusterBytes);
    Cluster := NextCluster(Cluster);
  end;
  Use := Default(TClusterUse);
  Use.HighestUsed := 1;
  for Index := 0 to ClusterCount - 1 do { unsigned-loop: ClusterCount >= 1 (RootCluster < ClusterCount + 2, checked above) }
    if (Bitmap[Index shr 3] and (1 shl (Index and 7))) <> 0 then
    begin
      Inc(Use.UsedClusters);
      Use.HighestUsed := Index + 2;
    end;
  { In place: as many clusters as both the FAT and the bitmap's
    clusters have room for. }
  Index := FatLength * BytesPerSector div 4 - 2;
  if Index > QWord(Length(Bitmap)) * 8 then
    Index := QWord(Length(Bitmap)) * 8;
  FinishBounds(Result, Use, HeapOffset * BytesPerSector, ClusterBytes, ClusterCount, Index,
    $FFFFFFF5 - 2, 1);
end;

end.
