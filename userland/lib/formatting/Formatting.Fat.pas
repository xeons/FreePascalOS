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
  Making a FAT12, FAT16 or FAT32 volume on a block target
  (Formatting.FatLayout decides its shape).

  Written: the boot sector (BIOS parameter block, a serial number from
  the random source, the label, boot code that says there is no system
  and the 55AA signature); for FAT32 the FSInfo sector with the free
  cluster count, and copies of both at sectors 6 and 7; both FATs,
  their first entries (media F8h, the clean flags, the root folder's
  end of chain on FAT32); the root folder (its fixed region, or cluster
  2 on FAT32), holding the label's entry when there is a label. The
  reserved region and the FATs are zeroed first, so nothing of what was
  there stays in them.
}
unit Formatting.Fat;

{$mode objfpc}{$H+}
{$pointermath on}

interface

uses
  Formatting.Targets,
  Formatting.Options;

procedure CreateFat(Target: TBlockTarget; Kind: TFileSystemKind; const Options: TFormatOptions;
  out Report: TFormatReport);
{ The label as FAT keeps it: 11 bytes, upper case, padded with spaces;
  raises EFormatError for characters FAT does not allow. }
function FatLabelOf(const VolumeLabel: string): string;

implementation

uses
  SysUtils,
  DateUtils,
  Formatting.Bytes,
  Formatting.Identifiers,
  Formatting.BootCode,
  Formatting.FatLayout;

const
  MediaFixedDisk = $F8;
  AttributeVolumeLabel = $08;
  NoLabel = 'NO NAME    ';

function FatLabelOf(const VolumeLabel: string): string;
var
  Index: Integer;
begin
  if Length(VolumeLabel) > 11 then
    raise EFormatError.Create('a FAT label has at most 11 characters');
  Result := UpperCase(VolumeLabel);
  for Index := 1 to Length(Result) do
    if (Result[Index] < ' ') or (Result[Index] > '~') or (Pos(Result[Index], '"*+,./:;<=>?[\]|') > 0) then
      raise EFormatError.CreateFmt('a FAT label cannot hold "%s"', [Result[Index]]);
  while Length(Result) < 11 do
    Result := Result + ' ';
end;

procedure DosTimeOf(UnixTime: Int64; out Date, Time: Word);
var
  Year, Month, Day, Hour, Minute, Second, Millisecond: Word;
begin
  DecodeDateTime(UnixToDateTime(UnixTime), Year, Month, Day, Hour, Minute, Second, Millisecond);
  if Year < 1980 then
  begin
    Year := 1980;
    Month := 1;
    Day := 1;
  end;
  Date := Word(((Year - 1980) shl 9) or (Month shl 5) or Day);
  Time := Word((Hour shl 11) or (Minute shl 5) or (Second div 2));
end;

procedure BuildBootSector(const Geometry: TFatGeometry; Serial: LongWord; const FatLabel: string;
  Sector: PByte);
var
  Is32: Boolean;
  ExtendedOffset: Word;
begin
  FillChar(Sector^, Geometry.BytesPerSector, 0);
  Is32 := Geometry.Kind = FileSystemFat32;
  Sector[0] := $EB;
  if Is32 then
    Sector[1] := $58
  else
    Sector[1] := $3C;
  Sector[2] := $90;
  PutText(Sector, 3, 'FPOS    ', 8, Ord(' '));
  PutLittle16(Sector, 11, Geometry.BytesPerSector);
  Sector[13] := Geometry.SectorsPerCluster;
  PutLittle16(Sector, 14, Geometry.ReservedSectors);
  Sector[16] := FatCount;
  PutLittle16(Sector, 17, Geometry.RootEntries);
  if (Geometry.TotalSectors < $10000) and not Is32 then
    PutLittle16(Sector, 19, Word(Geometry.TotalSectors))
  else
    PutLittle32(Sector, 32, LongWord(Geometry.TotalSectors));
  Sector[21] := MediaFixedDisk;
  if not Is32 then
    PutLittle16(Sector, 22, Geometry.SectorsPerFat);
  PutLittle16(Sector, 24, 63);               { sectors per track }
  PutLittle16(Sector, 26, 255);              { heads }
  if Is32 then
  begin
    PutLittle32(Sector, 36, Geometry.SectorsPerFat);
    PutLittle32(Sector, 44, 2);              { root folder cluster }
    PutLittle16(Sector, 48, Fat32InformationSector);
    PutLittle16(Sector, 50, Fat32BackupBootSector);
    ExtendedOffset := 64;
  end
  else
    ExtendedOffset := 36;
  Sector[ExtendedOffset] := $80;             { drive number }
  Sector[ExtendedOffset + 2] := $29;         { extended boot signature }
  PutLittle32(Sector, ExtendedOffset + 3, Serial);
  PutText(Sector, ExtendedOffset + 7, FatLabel, 11, Ord(' '));
  case Geometry.Kind of
    FileSystemFat12: PutText(Sector, ExtendedOffset + 18, 'FAT12', 8, Ord(' '));
    FileSystemFat16: PutText(Sector, ExtendedOffset + 18, 'FAT16', 8, Ord(' '));
  else
    PutText(Sector, ExtendedOffset + 18, 'FAT32', 8, Ord(' '));
  end;
  PutNoSystemBootCode(Sector, ExtendedOffset + 26, 510);
  Sector[510] := $55;
  Sector[511] := $AA;
end;

procedure BuildInformationSector(const Geometry: TFatGeometry; Sector: PByte);
begin
  FillChar(Sector^, Geometry.BytesPerSector, 0);
  PutLittle32(Sector, 0, $41615252);
  PutLittle32(Sector, 484, $61417272);
  { Every cluster but the root folder's is free; the next to give out
    is 3. }
  PutLittle32(Sector, 488, Geometry.ClusterCount - 1);
  PutLittle32(Sector, 492, 3);
  PutLittle32(Sector, Geometry.BytesPerSector - 4, $AA550000);
end;

{ The first sector of a FAT: the media entry, the end-of-chain entry
  (with the clean bits on FAT16 and FAT32), and FAT32's root folder. }
procedure BuildFirstFatSector(const Geometry: TFatGeometry; Sector: PByte);
begin
  FillChar(Sector^, Geometry.BytesPerSector, 0);
  case Geometry.Kind of
    FileSystemFat12:
      begin
        Sector[0] := MediaFixedDisk;
        Sector[1] := $FF;
        Sector[2] := $FF;
      end;
    FileSystemFat16:
      begin
        PutLittle16(Sector, 0, $FF00 or MediaFixedDisk);
        PutLittle16(Sector, 2, $FFFF);
      end;
  else
    PutLittle32(Sector, 0, $0FFFFF00 or MediaFixedDisk);
    PutLittle32(Sector, 4, $0FFFFFFF);
    PutLittle32(Sector, 8, $0FFFFFFF);
  end;
end;

procedure CreateFat(Target: TBlockTarget; Kind: TFileSystemKind; const Options: TFormatOptions;
  out Report: TFormatReport);
var
  Geometry: TFatGeometry;
  Sector: array of Byte;
  Serial: LongWord;
  FatLabel: string;
  BytesPerSector, FatIndex: LongWord;
  RootOffset, RootBytes: QWord;
  LabelDate, LabelTime: Word;
begin
  BytesPerSector := Target.SectorSize;
  Geometry := ComputeFatGeometry(Target.SizeInBytes div BytesPerSector, BytesPerSector, Kind,
    Options.ClusterSize);
  if Options.VolumeLabel <> '' then
    FatLabel := FatLabelOf(Options.VolumeLabel)
  else
    FatLabel := NoLabel;
  Serial := NewVolumeSerial;
  SetLength(Sector, BytesPerSector);

  { Zeros over the reserved sectors, the FATs and the root folder. }
  if Geometry.Kind = FileSystemFat32 then
    RootBytes := QWord(Geometry.SectorsPerCluster) * BytesPerSector
  else
    RootBytes := QWord(Geometry.RootSectors) * BytesPerSector;
  RootOffset := (QWord(Geometry.ReservedSectors) + FatCount * QWord(Geometry.SectorsPerFat)) * BytesPerSector;
  if Geometry.Kind = FileSystemFat32 then
    RootOffset := Geometry.FirstDataSector * BytesPerSector;
  Target.WriteZeros(0, Geometry.FirstDataSector * BytesPerSector);
  if Geometry.Kind = FileSystemFat32 then
    Target.WriteZeros(RootOffset, RootBytes);

  for FatIndex := 0 to FatCount - 1 do
  begin
    BuildFirstFatSector(Geometry, @Sector[0]);
    Target.WriteAt((QWord(Geometry.ReservedSectors) + FatIndex * QWord(Geometry.SectorsPerFat)) * BytesPerSector,
      @Sector[0], BytesPerSector);
  end;

  if Options.VolumeLabel <> '' then
  begin
    FillChar(Sector[0], BytesPerSector, 0);
    PutText(@Sector[0], 0, FatLabel, 11, Ord(' '));
    Sector[11] := AttributeVolumeLabel;
    DosTimeOf(FormatTime(Options), LabelDate, LabelTime);
    PutLittle16(@Sector[0], 22, LabelTime);
    PutLittle16(@Sector[0], 24, LabelDate);
    Target.WriteAt(RootOffset, @Sector[0], BytesPerSector);
  end;

  if Geometry.Kind = FileSystemFat32 then
  begin
    BuildInformationSector(Geometry, @Sector[0]);
    Target.WriteAt(Fat32InformationSector * BytesPerSector, @Sector[0], BytesPerSector);
    Target.WriteAt((Fat32BackupBootSector + 1) * BytesPerSector, @Sector[0], BytesPerSector);
    BuildBootSector(Geometry, Serial, FatLabel, @Sector[0]);
    PutLittle32(@Sector[0], 28, LongWord(Target.StartSector));
    Target.WriteAt(Fat32BackupBootSector * BytesPerSector, @Sector[0], BytesPerSector);
  end;
  Target.Flush;
  BuildBootSector(Geometry, Serial, FatLabel, @Sector[0]);
  PutLittle32(@Sector[0], 28, LongWord(Target.StartSector));
  Target.WriteAt(0, @Sector[0], BytesPerSector);
  Target.Flush;

  Report := Default(TFormatReport);
  Report.Kind := Geometry.Kind;
  Report.FormatName := FileSystemKindName(Geometry.Kind);
  Report.VolumeLabel := Options.VolumeLabel;
  Report.Identifier := SerialToText(Serial);
  Report.BytesUsed := Geometry.TotalSectors * BytesPerSector;
  Report.ClusterSize := Geometry.SectorsPerCluster * BytesPerSector;
  Report.ClusterCount := Geometry.ClusterCount;
end;

end.
