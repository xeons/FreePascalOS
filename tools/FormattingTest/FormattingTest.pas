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
  libformatting on the host (make formatting-test runs it through
  check-images.py):

    FormattingTest make KIND SIZE IMAGE [LABEL] [OPTION]...
        makes a KIND (ext4, fat, fat12, fat16, fat32, exfat) file system
        on a new image file of SIZE bytes and prints its report.
        Options: cluster=BYTES (ext4: block size), nojournal, zero (ext4:
        zero the inode tables), garbage (fill the image with a pattern
        first, so nothing on it reads as zero: the formatter must write
        every zero it relies on)
    FormattingTest bounds IMAGE
        prints how far the volume on IMAGE could shrink and grow
    FormattingTest units
        checks the library's pure parts: CRC-32C, the block runs, the
        ext4 geometry and journal sizes, the FAT geometry
}
program FormattingTest;

{$mode objfpc}{$H+}

uses
  SysUtils,
  Formatting.Targets,
  Formatting.Options,
  Formatting.Creation,
  Formatting.Crc32c,
  Formatting.BlockRuns,
  Formatting.Ext4Layout,
  Formatting.FatLayout,
  Formatting.Bounds,
  Formatting.Resizing;

var
  Failures: Integer = 0;

procedure Expect(Condition: Boolean; const What: string);
begin
  if Condition then
    WriteLn('ok   ', What)
  else
  begin
    WriteLn('FAIL ', What);
    Inc(Failures);
  end;
end;

{ An image of Size bytes full of a pattern, not zeros. }
procedure WriteGarbageImage(const Path: string; Size: QWord);
const
  ChunkSize = 1024 * 1024;
var
  Handle: THandle;
  Chunk: array of Byte;
  Index: Integer;
  Written, Part: QWord;
begin
  Chunk := nil;
  SetLength(Chunk, ChunkSize);
  for Index := 0 to High(Chunk) do
    Chunk[Index] := Byte((Index * 131 + 7) xor (Index shr 9));
  Handle := FileCreate(Path);
  if Handle = THandle(-1) then
    raise EFormatError.Create('cannot create ' + Path);
  try
    Written := 0;
    while Written < Size do
    begin
      Part := Size - Written;
      if Part > ChunkSize then
        Part := ChunkSize;
      if FileWrite(Handle, Chunk[0], Part) <> LongInt(Part) then
        raise EFormatError.Create('cannot write ' + Path);
      Inc(Written, Part);
    end;
  finally
    FileClose(Handle);
  end;
end;

procedure MakeImage(const KindName, SizeText, Path: string; FirstOption: Integer);
var
  Kind: TFileSystemKind;
  Options: TFormatOptions;
  Report: TFormatReport;
  Target: TFileBlockTarget;
  Size: QWord;
  Index: Integer;
  Option: string;
  Garbage: Boolean;
begin
  if not ParseFileSystemKind(KindName, Kind) then
    raise EFormatError.Create('unknown kind ' + KindName);
  DefaultFormatOptions(Options);
  Size := StrToQWord(SizeText);
  Garbage := False;
  for Index := FirstOption to ParamCount do
  begin
    Option := ParamStr(Index);
    if Copy(Option, 1, 8) = 'cluster=' then
      Options.ClusterSize := StrToInt(Copy(Option, 9, MaxInt))
    else if Option = 'nojournal' then
      Options.WithoutJournal := True
    else if Option = 'zero' then
      Options.ZeroInodeTables := True
    else if Option = 'garbage' then
      Garbage := True
    else if Copy(Option, 1, 6) = 'label=' then
      Options.VolumeLabel := Copy(Option, 7, MaxInt)
    else
      raise EFormatError.Create('unknown option ' + Option);
  end;
  if FileExists(Path) then
    DeleteFile(Path);
  if Garbage then
  begin
    WriteGarbageImage(Path, Size);
    Target := TFileBlockTarget.Create(Path);
  end
  else
    Target := TFileBlockTarget.Create(Path, Size);
  try
    CreateFileSystem(Target, Kind, Options, Report);
  finally
    Target.Free;
  end;
  WriteLn(Report.FormatName, ' ', Report.Identifier, ' cluster=', Report.ClusterSize,
    ' clusters=', Report.ClusterCount, ' groups=', Report.GroupCount, ' journal=', Report.JournalBlocks);
end;

procedure PrintBounds(const Path: string);
var
  Target: TFileBlockTarget;
  Bounds: TResizeBounds;
begin
  Target := TFileBlockTarget.Create(Path);
  try
    Bounds := GetResizeBounds(Target);
  finally
    Target.Free;
  end;
  WriteLn(Bounds.FormatName, ' current=', Bounds.CurrentBytes, ' used=', Bounds.UsedBytes,
    ' minimum=', Bounds.MinimumBytes, ' minimum-in-place=', Bounds.MinimumInPlaceBytes,
    ' maximum-in-place=', Bounds.MaximumInPlaceBytes, ' maximum=', Bounds.MaximumBytes);
end;

procedure CheckCrc32c;
const
  Digits: string = '123456789';
var
  Zeros: array[0..31] of Byte;
begin
  { RFC 3720 B.4: CRC-32C of "123456789" is E3069283; of 32 zero bytes
    8A9136AA. The raw register runs from ~0 and is inverted at the end. }
  Expect(not Crc32cContinue($FFFFFFFF, PByte(PChar(Digits)), 9) = $E3069283, 'CRC-32C of 123456789');
  FillChar(Zeros, SizeOf(Zeros), 0);
  Expect(not Crc32cContinue($FFFFFFFF, @Zeros[0], 32) = $8A9136AA, 'CRC-32C of 32 zero bytes');
end;

procedure CheckBlockRuns;
var
  Runs: TBlockRuns;
  First, Count: QWord;
begin
  Runs := TBlockRuns.Create(0, 100);
  try
    Runs.Take(10, 5);
    Runs.Take(20, 5);
    Runs.Take(15, 5);
    Expect(Runs.CountUsed(0, 100) = 15, 'taken runs merge and count');
    Expect(not Runs.IsFree(12, 1) and Runs.IsFree(25, 75), 'IsFree');
    Expect(Runs.FindFree(12, 10, First, Count) and (First = 25) and (Count = 10), 'FindFree after a used run');
    Expect(Runs.FindFree(95, 10, First, Count) and (First = 95) and (Count = 5), 'FindFree at the end');
    Expect(Runs.TakeRun(0, 10) = 0, 'TakeRun from the start');
    Expect(Runs.CountUsed(0, 100) = 25, 'TakeRun took its run');
  finally
    Runs.Free;
  end;
end;

procedure CheckExt4Geometry;
var
  Geometry: TExt4Geometry;
begin
  Geometry := ComputeExt4Geometry(QWord(1) shl 30, 0, True);
  Expect((Geometry.BlockSize = 4096) and (Geometry.BlockCount = 262144) and (Geometry.GroupCount = 8),
    '1 GiB: 4 KiB blocks in 8 groups');
  Expect(Ext4GroupHasSuperblock(0) and Ext4GroupHasSuperblock(1) and Ext4GroupHasSuperblock(25) and
    Ext4GroupHasSuperblock(49) and not Ext4GroupHasSuperblock(4) and not Ext4GroupHasSuperblock(10),
    'sparse superblocks: groups 0, 1 and powers of 3, 5, 7');
  Expect(Ext4DefaultJournalBlocks(262144, 4096) = 8192, '1 GiB: 32 MiB journal');
  Expect(Ext4DefaultJournalBlocks(1024, 4096) = 0, 'no journal on a tiny volume');
  Geometry := ComputeExt4Geometry(8 * 1024 * 1024, 1024, True);
  Expect((Geometry.BlockSize = 1024) and (Geometry.BlockCount = 8192) and (Geometry.FirstDataBlock = 1),
    '1 KiB blocks start at block 1');
end;

procedure CheckFatGeometry;
var
  Geometry: TFatGeometry;
begin
  Geometry := ComputeFatGeometry(2880, 512, FileSystemFat, 0);
  Expect(Geometry.Kind = FileSystemFat12, 'a floppy is FAT12');
  Geometry := ComputeFatGeometry(QWord(2) shl 21, 512, FileSystemFat, 0);
  Expect((Geometry.Kind = FileSystemFat32) and (Geometry.SectorsPerCluster = 8), '2 GiB: FAT32, 4 KiB clusters');
  Expect(FatKindOfClusterCount(4084) = FileSystemFat12, '4084 clusters are FAT12');
  Expect(FatKindOfClusterCount(4085) = FileSystemFat16, '4085 clusters are FAT16');
  Expect(FatKindOfClusterCount(65525) = FileSystemFat32, '65525 clusters are FAT32');
end;

procedure CheckUnits;
begin
  CheckCrc32c;
  CheckBlockRuns;
  CheckExt4Geometry;
  CheckFatGeometry;
  if Failures > 0 then
  begin
    WriteLn(Failures, ' failed');
    Halt(1);
  end;
  WriteLn('units: all passed');
end;

begin
  try
    if (ParamCount = 1) and (ParamStr(1) = 'units') then
      CheckUnits
    else if (ParamCount = 2) and (ParamStr(1) = 'bounds') then
      PrintBounds(ParamStr(2))
    else if (ParamCount >= 4) and (ParamStr(1) = 'make') then
      MakeImage(ParamStr(2), ParamStr(3), ParamStr(4), 5)
    else
    begin
      WriteLn('usage: FormattingTest make KIND SIZE IMAGE [OPTION]... | bounds IMAGE | units');
      Halt(2);
    end;
  except
    on Error: Exception do
    begin
      WriteLn('FormattingTest: ', Error.Message);
      Halt(1);
    end;
  end;
end.
