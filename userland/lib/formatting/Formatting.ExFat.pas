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
  Making an exFAT volume on a block target.

  The boot region (sectors 0-11: boot sector, eight extended boot
  sectors, the OEM parameters, a reserved sector and the checksum
  sector repeating the region's checksum) and its copy (12-23), one
  FAT, and the cluster heap: the allocation bitmap from cluster 2, then
  the up-case table, then the root folder (one cluster) holding the
  label, bitmap and up-case table entries. Their clusters are chained
  in the FAT too.

  Cluster sizes by volume size: 4 KiB up to 256 MiB, 32 KiB up to 32
  GiB, 128 KiB above. The FAT and the heap start on cluster boundaries.
}
unit Formatting.ExFat;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.Targets,
  Formatting.Options;

const
  ExFatBootRegionSectors = 12;

type
  TExFatGeometry = record
    BytesPerSector: LongWord;
    SectorsPerCluster: LongWord;
    VolumeSectors: QWord;
    FatOffset: LongWord;
    FatLength: LongWord;
    ClusterHeapOffset: LongWord;
    ClusterCount: LongWord;
  end;

function ComputeExFatGeometry(VolumeSectors: QWord; BytesPerSector, ClusterSize: LongWord): TExFatGeometry;
procedure CreateExFat(Target: TBlockTarget; const Options: TFormatOptions; out Report: TFormatReport);
{ The checksum of a boot region (sectors 0-10, VolumeFlags and
  PercentInUse left out). }
function ExFatBootChecksum(Region: PByte; BytesPerSector: LongWord): LongWord;

implementation

uses
  SysUtils,
  Formatting.Bytes,
  Formatting.Identifiers,
  Formatting.BootCode,
  Formatting.ExFatUpcase;

const
  EntrySize = 32;
  EntryTypeBitmap = $81;
  EntryTypeUpcase = $82;
  EntryTypeLabel = $83;
  MaximumLabelCharacters = 11;
  EndOfChain = $FFFFFFFF;

function ExFatBootChecksum(Region: PByte; BytesPerSector: LongWord): LongWord;
var
  Index: Integer;
begin
  Result := 0;
  for Index := 0 to 11 * BytesPerSector - 1 do
    if (Index <> 106) and (Index <> 107) and (Index <> 112) then
      Result := ((Result and 1) shl 31) + (Result shr 1) + Region[Index];
end;

function ShiftOf(Value: LongWord): Byte;
begin
  Result := 0;
  while (LongWord(1) shl Result) < Value do
    Inc(Result);
end;

function ComputeExFatGeometry(VolumeSectors: QWord; BytesPerSector, ClusterSize: LongWord): TExFatGeometry;
const
  MiB = QWord(1) shl 20;
  GiB = QWord(1) shl 30;
var
  VolumeBytes, Clusters: QWord;
  Pass: Integer;
begin
  Result := Default(TExFatGeometry);
  if (BytesPerSector < 512) or (BytesPerSector > 4096) or ((BytesPerSector and (BytesPerSector - 1)) <> 0) then
    raise EFormatError.CreateFmt('sectors of %d bytes cannot hold exFAT', [BytesPerSector]);
  VolumeBytes := VolumeSectors * BytesPerSector;
  if ClusterSize = 0 then
    if VolumeBytes <= 256 * MiB then
      ClusterSize := 4096
    else if VolumeBytes <= 32 * GiB then
      ClusterSize := 32768
    else
      ClusterSize := 131072;
  if ClusterSize < BytesPerSector then
    ClusterSize := BytesPerSector;
  if ((ClusterSize and (ClusterSize - 1)) <> 0) or (ClusterSize > 32 * MiB) then
    raise EFormatError.CreateFmt('exFAT clusters of %d bytes are not possible', [ClusterSize]);
  Result.BytesPerSector := BytesPerSector;
  Result.SectorsPerCluster := ClusterSize div BytesPerSector;
  Result.VolumeSectors := VolumeSectors;

  Result.FatOffset := LongWord(AlignUp(2 * ExFatBootRegionSectors, Result.SectorsPerCluster));
  Result.FatLength := 1;
  for Pass := 1 to 16 do
  begin
    Result.ClusterHeapOffset := LongWord(AlignUp(QWord(Result.FatOffset) + Result.FatLength,
      Result.SectorsPerCluster));
    if Result.ClusterHeapOffset + 4 * QWord(Result.SectorsPerCluster) > VolumeSectors then
      raise EFormatError.CreateFmt('%d bytes is too small for exFAT', [VolumeBytes]);
    Clusters := (VolumeSectors - Result.ClusterHeapOffset) div Result.SectorsPerCluster;
    if Clusters > $FFFFFFF5 - 2 then
      Clusters := $FFFFFFF5 - 2;
    Result.ClusterCount := LongWord(Clusters);
    if DivideRoundingUp((Clusters + 2) * 4, BytesPerSector) <= Result.FatLength then
      Break;
    Result.FatLength := LongWord(DivideRoundingUp((Clusters + 2) * 4, BytesPerSector));
  end;
end;

procedure BuildBootSector(const Geometry: TExFatGeometry; StartSector: QWord; RootCluster, Serial: LongWord;
  PercentInUse: Byte; Sector: PByte);
begin
  FillChar(Sector^, Geometry.BytesPerSector, 0);
  Sector[0] := $EB;
  Sector[1] := $76;
  Sector[2] := $90;
  PutText(Sector, 3, 'EXFAT', 8, Ord(' '));
  PutLittle64(Sector, 64, StartSector);
  PutLittle64(Sector, 72, Geometry.VolumeSectors);
  PutLittle32(Sector, 80, Geometry.FatOffset);
  PutLittle32(Sector, 84, Geometry.FatLength);
  PutLittle32(Sector, 88, Geometry.ClusterHeapOffset);
  PutLittle32(Sector, 92, Geometry.ClusterCount);
  PutLittle32(Sector, 96, RootCluster);
  PutLittle32(Sector, 100, Serial);
  PutLittle16(Sector, 104, $0100);           { revision 1.00 }
  Sector[108] := ShiftOf(Geometry.BytesPerSector);
  Sector[109] := ShiftOf(Geometry.SectorsPerCluster);
  Sector[110] := 1;                          { one FAT }
  Sector[111] := $80;                        { drive select }
  Sector[112] := PercentInUse;
  PutNoSystemBootCode(Sector, 120, 510);
  Sector[510] := $55;
  Sector[511] := $AA;
end;

procedure BuildLabelEntry(const VolumeLabel: string; Entry: PByte);
var
  Characters: UnicodeString;
  Index: Integer;
begin
  Characters := UTF8Decode(VolumeLabel);
  if Length(Characters) > MaximumLabelCharacters then
    raise EFormatError.Create('an exFAT label has at most 11 characters');
  FillChar(Entry^, EntrySize, 0);
  Entry[0] := EntryTypeLabel;
  Entry[1] := Length(Characters);
  for Index := 1 to Length(Characters) do
    PutLittle16(Entry, 2 + 2 * (Index - 1), Word(Characters[Index]));
end;

procedure CreateExFat(Target: TBlockTarget; const Options: TFormatOptions; out Report: TFormatReport);
var
  Geometry: TExFatGeometry;
  ClusterBytes, BytesPerSector: LongWord;
  Upcase: TUpcaseTable;
  BitmapBytes, UpcaseBytes: QWord;
  BitmapClusters, UpcaseClusters, UsedClusters: LongWord;
  BitmapCluster, UpcaseCluster, RootCluster: LongWord;
  Buffer: array of Byte;
  Region: array of Byte;
  Fat: array of Byte;
  Index: Integer;
  Serial, Checksum: LongWord;
  EntryOffset: Integer;

  function ClusterOffset(Number: LongWord): QWord;
  begin
    Result := (QWord(Geometry.ClusterHeapOffset) + QWord(Number - 2) * Geometry.SectorsPerCluster) * BytesPerSector;
  end;

  procedure Chain(First, Count: LongWord);
  var
    Number: Integer;
  begin
    for Number := First to First + Count - 1 do
      if Number = First + Count - 1 then
        PutLittle32(@Fat[0], 4 * Number, EndOfChain)
      else
        PutLittle32(@Fat[0], 4 * Number, Number + 1);
  end;

begin
  BytesPerSector := Target.SectorSize;
  Geometry := ComputeExFatGeometry(Target.SizeInBytes div BytesPerSector, BytesPerSector, Options.ClusterSize);
  ClusterBytes := Geometry.SectorsPerCluster * BytesPerSector;
  Serial := NewVolumeSerial;
  Upcase := BuildCompressedUpcaseTable;

  BitmapBytes := DivideRoundingUp(Geometry.ClusterCount, 8);
  UpcaseBytes := 2 * QWord(Length(Upcase));
  BitmapClusters := LongWord(DivideRoundingUp(BitmapBytes, ClusterBytes));
  UpcaseClusters := LongWord(DivideRoundingUp(UpcaseBytes, ClusterBytes));
  BitmapCluster := 2;
  UpcaseCluster := BitmapCluster + BitmapClusters;
  RootCluster := UpcaseCluster + UpcaseClusters;
  UsedClusters := BitmapClusters + UpcaseClusters + 1;
  if UsedClusters >= Geometry.ClusterCount then
    raise EFormatError.Create('the volume is too small for exFAT');

  { Zeros over the boot regions and the FAT, then the FAT's first
    sectors: the media entry, the end entry and the three chains. }
  Target.WriteZeros(0, QWord(Geometry.FatOffset + Geometry.FatLength) * BytesPerSector);
  SetLength(Fat, AlignUp(4 * QWord(RootCluster + 1), BytesPerSector));
  FillChar(Fat[0], Length(Fat), 0);
  PutLittle32(@Fat[0], 0, $FFFFFFF8);
  PutLittle32(@Fat[0], 4, $FFFFFFFF);
  Chain(BitmapCluster, BitmapClusters);
  Chain(UpcaseCluster, UpcaseClusters);
  Chain(RootCluster, 1);
  Target.WriteAt(QWord(Geometry.FatOffset) * BytesPerSector, @Fat[0], Length(Fat));

  { The allocation bitmap: the first UsedClusters bits set. }
  SetLength(Buffer, QWord(BitmapClusters) * ClusterBytes);
  FillChar(Buffer[0], Length(Buffer), 0);
  for Index := 0 to UsedClusters - 1 do
    Buffer[Index shr 3] := Buffer[Index shr 3] or (1 shl (Index and 7));
  Target.WriteAt(ClusterOffset(BitmapCluster), @Buffer[0], Length(Buffer));

  SetLength(Buffer, QWord(UpcaseClusters) * ClusterBytes);
  FillChar(Buffer[0], Length(Buffer), 0);
  for Index := 0 to High(Upcase) do
    PutLittle16(@Buffer[0], 2 * Index, Upcase[Index]);
  Target.WriteAt(ClusterOffset(UpcaseCluster), @Buffer[0], Length(Buffer));

  { The root folder. }
  SetLength(Buffer, ClusterBytes);
  FillChar(Buffer[0], Length(Buffer), 0);
  EntryOffset := 0;
  if Options.VolumeLabel <> '' then
  begin
    BuildLabelEntry(Options.VolumeLabel, @Buffer[EntryOffset]);
    Inc(EntryOffset, EntrySize);
  end;
  Buffer[EntryOffset] := EntryTypeBitmap;
  PutLittle32(@Buffer[0], EntryOffset + 20, BitmapCluster);
  PutLittle64(@Buffer[0], EntryOffset + 24, BitmapBytes);
  Inc(EntryOffset, EntrySize);
  Buffer[EntryOffset] := EntryTypeUpcase;
  PutLittle32(@Buffer[0], EntryOffset + 4, UpcaseTableChecksum(Upcase));
  PutLittle32(@Buffer[0], EntryOffset + 20, UpcaseCluster);
  PutLittle64(@Buffer[0], EntryOffset + 24, UpcaseBytes);
  Target.WriteAt(ClusterOffset(RootCluster), @Buffer[0], Length(Buffer));

  { The boot regions, last. }
  SetLength(Region, ExFatBootRegionSectors * BytesPerSector);
  FillChar(Region[0], Length(Region), 0);
  BuildBootSector(Geometry, Target.StartSector, RootCluster, Serial,
    Byte(QWord(UsedClusters) * 100 div Geometry.ClusterCount), @Region[0]);
  for Index := 1 to 8 do
    PutLittle32(@Region[0], Index * BytesPerSector + BytesPerSector - 4, $AA550000);
  Checksum := ExFatBootChecksum(@Region[0], BytesPerSector);
  for Index := 0 to BytesPerSector div 4 - 1 do
    PutLittle32(@Region[0], 11 * BytesPerSector + 4 * Index, Checksum);
  Target.WriteAt(ExFatBootRegionSectors * QWord(BytesPerSector), @Region[0], Length(Region));
  Target.Flush;
  Target.WriteAt(0, @Region[0], Length(Region));
  Target.Flush;

  Report := Default(TFormatReport);
  Report.Kind := FileSystemExFat;
  Report.FormatName := 'exFAT';
  Report.VolumeLabel := Options.VolumeLabel;
  Report.Identifier := SerialToText(Serial);
  Report.BytesUsed := Geometry.VolumeSectors * BytesPerSector;
  Report.ClusterSize := ClusterBytes;
  Report.ClusterCount := Geometry.ClusterCount;
end;

end.
