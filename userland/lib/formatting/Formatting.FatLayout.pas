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
  The shape of a new FAT volume: which FAT (by cluster count: FAT12
  below 4085 clusters, FAT16 below 65525, FAT32 from there on, as the
  specification decides it), the cluster size, the reserved sectors,
  the size of each of the two FATs and where the data starts. The data
  region starts on a multiple of the cluster size from the volume's
  start (the reserved sectors grow to make it so), which keeps
  clusters on flash pages.

  Default cluster sizes by volume size are the usual ones: FAT32 512
  bytes up to 260 MiB, 4 KiB to 8 GiB, 8 KiB to 16 GiB, 16 KiB to 32
  GiB and 32 KiB above; FAT16 2 KiB up to 128 MiB doubling with the
  size; FAT12 the smallest that keeps under 4085 clusters.
}
unit Formatting.FatLayout;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  Formatting.Targets,
  Formatting.Options;

const
  Fat12MaximumClusters = 4084;
  Fat16MaximumClusters = 65524;
  Fat32MaximumClusters = $0FFFFFF5 - 2;
  FatRootEntries = 512;
  FatDirectoryEntrySize = 32;
  FatCount = 2;
  Fat32ReservedSectors = 32;
  Fat32InformationSector = 1;
  Fat32BackupBootSector = 6;

type
  TFatGeometry = record
    Kind: TFileSystemKind;
    BytesPerSector: LongWord;
    SectorsPerCluster: LongWord;
    TotalSectors: QWord;
    ReservedSectors: LongWord;
    SectorsPerFat: LongWord;
    RootEntries: LongWord;
    RootSectors: LongWord;
    FirstDataSector: QWord;
    ClusterCount: LongWord;
  end;

{ The geometry for TotalSectors sectors of BytesPerSector; Kind may be
  FileSystemFat (choose) or a FAT; ClusterSize 0 for the default. }
function ComputeFatGeometry(TotalSectors: QWord; BytesPerSector: LongWord; Kind: TFileSystemKind;
  ClusterSize: LongWord): TFatGeometry;
function FatKindOfClusterCount(ClusterCount: QWord): TFileSystemKind;

implementation

uses
  Formatting.Bytes;

function FatKindOfClusterCount(ClusterCount: QWord): TFileSystemKind;
begin
  if ClusterCount <= Fat12MaximumClusters then
    Result := FileSystemFat12
  else if ClusterCount <= Fat16MaximumClusters then
    Result := FileSystemFat16
  else
    Result := FileSystemFat32;
end;

function DefaultClusterBytes(Kind: TFileSystemKind; VolumeBytes: QWord): LongWord;
const
  MiB = QWord(1) shl 20;
  GiB = QWord(1) shl 30;
begin
  case Kind of
    FileSystemFat32:
      if VolumeBytes <= 260 * MiB then
        Result := 512
      else if VolumeBytes <= 8 * GiB then
        Result := 4096
      else if VolumeBytes <= 16 * GiB then
        Result := 8192
      else if VolumeBytes <= 32 * GiB then
        Result := 16384
      else
        Result := 32768;
    FileSystemFat16:
      begin
        Result := 2048;
        while (Result < 65536) and (VolumeBytes > QWord(Result) * 65536) do
          Result := Result * 2;
      end;
  else
    Result := 512;
  end;
end;

{ Fills in the rest of Geometry for its kind and cluster size. }
procedure LayOut(var Geometry: TFatGeometry);
var
  Bits, AlignSectors: QWord;
  FatSectors, NewFatSectors, DataSectors, Clusters: QWord;
  Pass: Integer;
begin
  if Geometry.Kind = FileSystemFat32 then
  begin
    Bits := 32;
    Geometry.ReservedSectors := Fat32ReservedSectors;
    Geometry.RootEntries := 0;
  end
  else
  begin
    if Geometry.Kind = FileSystemFat16 then
      Bits := 16
    else
      Bits := 12;
    Geometry.ReservedSectors := 1;
    Geometry.RootEntries := FatRootEntries;
  end;
  Geometry.RootSectors := LongWord(DivideRoundingUp(Geometry.RootEntries * FatDirectoryEntrySize,
    Geometry.BytesPerSector));
  AlignSectors := Geometry.SectorsPerCluster;

  FatSectors := 1;
  for Pass := 1 to 16 do
  begin
    { The reserved sectors grow so that the data starts aligned. }
    Geometry.FirstDataSector := AlignUp(QWord(Geometry.ReservedSectors) + FatCount * FatSectors +
      Geometry.RootSectors, AlignSectors);
    if Geometry.FirstDataSector >= Geometry.TotalSectors then
      raise EFormatError.Create('the volume is too small for FAT');
    DataSectors := Geometry.TotalSectors - Geometry.FirstDataSector;
    Clusters := DataSectors div Geometry.SectorsPerCluster;
    NewFatSectors := DivideRoundingUp(((Clusters + 2) * Bits + 7) div 8, Geometry.BytesPerSector);
    if NewFatSectors <= FatSectors then
      Break;
    FatSectors := NewFatSectors;
  end;
  Geometry.SectorsPerFat := LongWord(FatSectors);
  Geometry.ReservedSectors := LongWord(Geometry.FirstDataSector - FatCount * FatSectors - Geometry.RootSectors);
  Geometry.ClusterCount := LongWord(Clusters);
end;

function ClustersFit(const Geometry: TFatGeometry): Boolean;
begin
  case Geometry.Kind of
    FileSystemFat12: Result := Geometry.ClusterCount <= Fat12MaximumClusters;
    FileSystemFat16: Result := (Geometry.ClusterCount > Fat12MaximumClusters) and
      (Geometry.ClusterCount <= Fat16MaximumClusters);
  else
    Result := (Geometry.ClusterCount > Fat16MaximumClusters) and (Geometry.ClusterCount <= Fat32MaximumClusters);
  end;
end;

function ComputeFatGeometry(TotalSectors: QWord; BytesPerSector: LongWord; Kind: TFileSystemKind;
  ClusterSize: LongWord): TFatGeometry;
var
  VolumeBytes: QWord;
  ClusterBytes: LongWord;
  Direction, Wanted: Integer;
begin
  Result := Default(TFatGeometry);
  if (BytesPerSector < 512) or (BytesPerSector > 4096) or ((BytesPerSector and (BytesPerSector - 1)) <> 0) then
    raise EFormatError.CreateFmt('sectors of %d bytes cannot hold FAT', [BytesPerSector]);
  if TotalSectors > High(LongWord) then
    TotalSectors := High(LongWord);
  VolumeBytes := TotalSectors * BytesPerSector;
  if Kind = FileSystemFat then
    if VolumeBytes < QWord(16) shl 20 then
      Kind := FileSystemFat12
    else if VolumeBytes < QWord(512) shl 20 then
      Kind := FileSystemFat16
    else
      Kind := FileSystemFat32;
  Result.Kind := Kind;
  Result.BytesPerSector := BytesPerSector;
  Result.TotalSectors := TotalSectors;

  if ClusterSize <> 0 then
  begin
    if (ClusterSize < BytesPerSector) or (ClusterSize > 65536) or ((ClusterSize and (ClusterSize - 1)) <> 0) then
      raise EFormatError.CreateFmt('clusters of %d bytes are not possible here', [ClusterSize]);
    Result.SectorsPerCluster := ClusterSize div BytesPerSector;
    LayOut(Result);
    if not ClustersFit(Result) then
      raise EFormatError.CreateFmt('%d clusters of %d bytes do not make %s', [Result.ClusterCount, ClusterSize,
        FileSystemKindName(Kind)]);
    Exit;
  end;

  ClusterBytes := DefaultClusterBytes(Kind, VolumeBytes);
  if ClusterBytes < BytesPerSector then
    ClusterBytes := BytesPerSector;
  Direction := 0;
  repeat
    Result.SectorsPerCluster := ClusterBytes div BytesPerSector;
    LayOut(Result);
    if ClustersFit(Result) then
      Exit;
    { Too many clusters: larger ones; too few: smaller ones, as far as
      one sector. Turning back means no size fits. }
    if FatKindOfClusterCount(Result.ClusterCount) > Kind then
      Wanted := 1
    else
      Wanted := -1;
    if (Direction <> 0) and (Wanted <> Direction) then
      Break;
    Direction := Wanted;
    if (Wanted > 0) and (ClusterBytes >= 32768) then
      Break;
    if (Wanted < 0) and (ClusterBytes <= BytesPerSector) then
      Break;
    if Wanted > 0 then
      ClusterBytes := ClusterBytes * 2
    else
      ClusterBytes := ClusterBytes div 2;
  until False;
  raise EFormatError.CreateFmt('%d bytes cannot hold %s (%d clusters of %d bytes)',
    [VolumeBytes, FileSystemKindName(Kind), Result.ClusterCount, ClusterBytes]);
end;

end.
