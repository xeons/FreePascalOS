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
  What file system a partition holds, and what resizing it would take.

  ProbeFileSystem looks at the signatures at the start of a partition:
  the ext superblock (EF53h at byte 1080; ext4 by its extent, 64-bit or
  flexible group features, ext3 by its journal), a FAT boot sector (the
  55h AAh mark and "FAT12", "FAT16" or "FAT32" in its type field),
  exFAT and NTFS by their names at byte 3, HFS+ and HFSX ("H+", "HX" at
  byte 1024), APFS ("NXSB" at byte 32) and Linux swap ("SWAPSPACE2" at
  the end of the first 4 KiB page).

  ResizeAbilityOf records what each format allows when its partition
  changes size, for the partitioning tools to warn or refuse with. The
  tools change only the table; no file system is resized in the system
  yet (TODO.md, "Planned: installer image"), so a grown partition keeps
  a file system of the old size, and shrinking one under a file system
  cuts it off.
}
unit Partitions.FileSystems;

{$mode objfpc}
{$H+}

interface

uses
  Partitions.Sectors;

type
  TFileSystemKind = (FileSystemNone, FileSystemExt2, FileSystemExt3, FileSystemExt4, FileSystemFat12,
    FileSystemFat16, FileSystemFat32, FileSystemExFat, FileSystemNtfs, FileSystemHfsPlus, FileSystemApfs,
    FileSystemLinuxSwap);

  TResizeAbility = record
    { The format can be made larger or smaller to follow its partition
      (with the right tool, the volume not mounted). }
    CanGrow: Boolean;
    CanShrink: Boolean;
    { The contents need not be kept (swap: made again at any size). }
    IsDisposable: Boolean;
    { How, or why not. }
    Note: string;
  end;

{ The file system at FirstSector of Device (SectorCount sectors), or
  FileSystemNone if none is recognized. }
function ProbeFileSystem(Device: TSectorDevice; FirstSector, SectorCount: QWord): TFileSystemKind;
function FileSystemName(Kind: TFileSystemKind): string;
function ResizeAbilityOf(Kind: TFileSystemKind): TResizeAbility;

implementation

uses
  SysUtils;

const
  ProbeBytes = 8192;
  ExtSuperblockOffset = 1024;
  ExtMagicOffset = ExtSuperblockOffset + 56;
  ExtCompatibleOffset = ExtSuperblockOffset + $5C;
  ExtIncompatibleOffset = ExtSuperblockOffset + $60;
  ExtHasJournal = $0004;
  ExtExtents = $0040;
  Ext64Bit = $0080;
  ExtFlexibleGroups = $0200;
  SwapPageBytes = 4096;

function TextAt(const Data: TBytes; Offset: Integer; const Text: string): Boolean;
begin
  Result := (Offset + Length(Text) <= Length(Data)) and (CompareByte(Data[Offset], Text[1], Length(Text)) = 0);
end;

function WordAt(const Data: TBytes; Offset: Integer): Word;
begin
  Result := Word(Data[Offset]) or (Word(Data[Offset + 1]) shl 8);
end;

function LongWordAt(const Data: TBytes; Offset: Integer): LongWord;
begin
  Result := LongWord(WordAt(Data, Offset)) or (LongWord(WordAt(Data, Offset + 2)) shl 16);
end;

function ProbeExt(const Data: TBytes): TFileSystemKind;
var
  Incompatible: LongWord;
begin
  Result := FileSystemNone;
  if WordAt(Data, ExtMagicOffset) <> $EF53 then
    Exit;
  Incompatible := LongWordAt(Data, ExtIncompatibleOffset);
  if (Incompatible and (ExtExtents or Ext64Bit or ExtFlexibleGroups)) <> 0 then
    Result := FileSystemExt4
  else if (LongWordAt(Data, ExtCompatibleOffset) and ExtHasJournal) <> 0 then
    Result := FileSystemExt3
  else
    Result := FileSystemExt2;
end;

function ProbeBootSector(const Data: TBytes): TFileSystemKind;
begin
  Result := FileSystemNone;
  if TextAt(Data, 3, 'EXFAT   ') then
    Exit(FileSystemExFat);
  if TextAt(Data, 3, 'NTFS    ') then
    Exit(FileSystemNtfs);
  if (Data[510] <> $55) or (Data[511] <> $AA) then
    Exit;
  if TextAt(Data, 82, 'FAT32') then
    Result := FileSystemFat32
  else if TextAt(Data, 54, 'FAT16') then
    Result := FileSystemFat16
  else if TextAt(Data, 54, 'FAT12') then
    Result := FileSystemFat12;
end;

function ProbeFileSystem(Device: TSectorDevice; FirstSector, SectorCount: QWord): TFileSystemKind;
var
  Sectors: QWord;
  Data: TBytes;
begin
  Result := FileSystemNone;
  Sectors := ProbeBytes div Device.SectorSize;
  if Sectors = 0 then
    Sectors := 1;
  if SectorCount < Sectors then
    Exit;
  Data := Device.ReadSectorBytes(FirstSector, LongWord(Sectors));
  if Length(Data) < ProbeBytes then
    Exit;
  Result := ProbeBootSector(Data);
  if Result <> FileSystemNone then
    Exit;
  Result := ProbeExt(Data);
  if Result <> FileSystemNone then
    Exit;
  if TextAt(Data, 1024, 'H+') or TextAt(Data, 1024, 'HX') then
    Exit(FileSystemHfsPlus);
  if TextAt(Data, 32, 'NXSB') then
    Exit(FileSystemApfs);
  if TextAt(Data, SwapPageBytes - 10, 'SWAPSPACE2') or TextAt(Data, SwapPageBytes - 10, 'SWAP-SPACE') then
    Exit(FileSystemLinuxSwap);
end;

function FileSystemName(Kind: TFileSystemKind): string;
const
  Names: array[TFileSystemKind] of string = ('', 'ext2', 'ext3', 'ext4', 'fat12', 'fat16', 'fat32', 'exfat',
    'ntfs', 'hfsplus', 'apfs', 'swap');
begin
  Result := Names[Kind];
end;

function Ability(CanGrow, CanShrink, IsDisposable: Boolean; const Note: string): TResizeAbility;
begin
  Result.CanGrow := CanGrow;
  Result.CanShrink := CanShrink;
  Result.IsDisposable := IsDisposable;
  Result.Note := Note;
end;

function ResizeAbilityOf(Kind: TFileSystemKind): TResizeAbility;
begin
  case Kind of
    FileSystemNone:
      Result := Ability(True, True, True, 'no file system recognized');
    FileSystemExt2, FileSystemExt3, FileSystemExt4:
      Result := Ability(True, True, False,
        'ext grows and shrinks unmounted (resize2fs does it on Linux); the system has no ext resizer yet');
    FileSystemFat12, FileSystemFat16, FileSystemFat32:
      Result := Ability(True, True, False,
        'FAT can grow and shrink by rewriting its allocation tables; the system has no FAT resizer yet');
    FileSystemExFat:
      Result := Ability(False, False, False,
        'exFAT has no resizer in common use: copy the files off and format it again');
    FileSystemNtfs:
      Result := Ability(True, True, False,
        'NTFS grows and shrinks unmounted (ntfsresize does it on Linux); the system has no NTFS resizer');
    FileSystemHfsPlus, FileSystemApfs:
      Result := Ability(False, False, False, 'only macOS resizes HFS+ and APFS volumes');
    FileSystemLinuxSwap:
      Result := Ability(True, True, True, 'swap is made again at the new size (mkswap)');
  end;
end;

end.
