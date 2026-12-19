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
  What a new file system should be like (TFormatOptions) and what was
  made (TFormatReport), for every format libformatting makes.
}
unit Formatting.Options;

{$mode objfpc}{$H+}

interface

uses
  SysUtils,
  DateUtils;

type
  TFileSystemKind = (
    FileSystemExt4,
    { FAT12, FAT16 or FAT32, whichever suits the size. }
    FileSystemFat,
    FileSystemFat12,
    FileSystemFat16,
    FileSystemFat32,
    FileSystemExFat);

  TFormatOptions = record
    VolumeLabel: string;
    { Bytes per cluster (FAT, exFAT) or block (ext4); 0 for the
      format's choice by size. }
    ClusterSize: LongWord;
    { ext4: write zeros over the inode tables now (slow on large disks)
      instead of leaving them to be zeroed as inodes are taken. Not
      needed when the target reads as zero. }
    ZeroInodeTables: Boolean;
    { ext4: no journal. }
    WithoutJournal: Boolean;
    { Seconds since 1970 (UTC) for the volume's times; 0 for now. }
    CreationTime: Int64;
  end;

  TFormatReport = record
    Kind: TFileSystemKind;
    { "ext4", "FAT32", ... }
    FormatName: string;
    VolumeLabel: string;
    { The UUID (ext4) or serial number (FAT, exFAT) as text. }
    Identifier: string;
    BytesUsed: QWord;
    ClusterSize: LongWord;
    ClusterCount: QWord;
    { ext4 only. }
    InodeCount: QWord;
    GroupCount: LongWord;
    JournalBlocks: LongWord;
  end;

procedure DefaultFormatOptions(out Options: TFormatOptions);
function FormatTime(const Options: TFormatOptions): Int64;
{ ext4, fat, fat12, fat16, fat32, vfat, exfat; False for anything else. }
function ParseFileSystemKind(const Name: string; out Kind: TFileSystemKind): Boolean;
function FileSystemKindName(Kind: TFileSystemKind): string;

implementation

procedure DefaultFormatOptions(out Options: TFormatOptions);
begin
  Options := Default(TFormatOptions);
end;

function FormatTime(const Options: TFormatOptions): Int64;
begin
  if Options.CreationTime <> 0 then
    Result := Options.CreationTime
  else
    Result := DateTimeToUnix(Now, False);
end;

function ParseFileSystemKind(const Name: string; out Kind: TFileSystemKind): Boolean;
var
  Lower: string;
begin
  Lower := LowerCase(Name);
  Result := True;
  if Lower = 'ext4' then
    Kind := FileSystemExt4
  else if (Lower = 'fat') or (Lower = 'vfat') or (Lower = 'msdos') then
    Kind := FileSystemFat
  else if Lower = 'fat12' then
    Kind := FileSystemFat12
  else if Lower = 'fat16' then
    Kind := FileSystemFat16
  else if Lower = 'fat32' then
    Kind := FileSystemFat32
  else if Lower = 'exfat' then
    Kind := FileSystemExFat
  else
    Result := False;
end;

function FileSystemKindName(Kind: TFileSystemKind): string;
begin
  case Kind of
    FileSystemExt4: Result := 'ext4';
    FileSystemFat: Result := 'FAT';
    FileSystemFat12: Result := 'FAT12';
    FileSystemFat16: Result := 'FAT16';
    FileSystemFat32: Result := 'FAT32';
    FileSystemExFat: Result := 'exFAT';
  end;
end;

end.
