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
  What a new boot entry needs to know of the partition holding the file
  (its GPT entry number, first sector, sector count and partition
  GUID), read from the disk's GUID partition table: a partition device
  diskNpM is entry M of the table on /dev/diskN (Io.Partitions numbers
  them so). Sectors of 512 bytes are tried first, then 4096.
}
unit BootEntries.Partitions;

{$mode objfpc}{$H+}

interface

uses
  Sys.LoadOptions;

{ False (with Problem) when Name is no GPT partition. }
function DescribeGptPartition(const Name: string; out Drive: THardDrivePath; out Problem: string): Boolean;

implementation

uses
  SysUtils;

const
  GptSignature = 'EFI PART';

function SplitPartitionName(const Name: string; out DiskPath: string; out Number: LongWord): Boolean;
var
  Base: string;
  Position: Integer;
begin
  Base := ExtractFileName(Name);
  Position := LastDelimiter('p', Base);
  Result := (Position > 1) and TryStrToDWord(Copy(Base, Position + 1, MaxInt), Number) and (Number > 0);
  if Result then
    DiskPath := '/dev/' + Copy(Base, 1, Position - 1);
end;

function ReadAt(Handle: THandle; Offset: Int64; var Buffer; Count: LongInt): Boolean;
begin
  Result := (FileSeek(Handle, Offset, fsFromBeginning) = Offset) and (FileRead(Handle, Buffer, Count) = Count);
end;

function DescribeGptPartition(const Name: string; out Drive: THardDrivePath; out Problem: string): Boolean;
var
  DiskPath: string;
  Number, SectorSize, EntryCount, EntrySize: LongWord;
  Handle: THandle;
  Header: array[0..511] of Byte;
  Entry: array[0..127] of Byte;
  EntriesLba, FirstLba, LastLba: QWord;
  Candidate: Integer;
  Found: Boolean;
begin
  Drive := Default(THardDrivePath);
  Result := False;
  if not SplitPartitionName(Name, DiskPath, Number) then
  begin
    Problem := Name + ' is not a partition name (diskNpM)';
    Exit;
  end;
  Handle := FileOpen(DiskPath, fmOpenRead);
  if Handle = THandle(-1) then
  begin
    Problem := 'cannot read ' + DiskPath;
    Exit;
  end;
  try
    Found := False;
    SectorSize := 512;
    for Candidate := 0 to 1 do
    begin
      if Candidate = 1 then
        SectorSize := 4096;
      if ReadAt(Handle, SectorSize, Header, SizeOf(Header)) and CompareMem(@Header[0], PChar(GptSignature), 8) then
      begin
        Found := True;
        Break;
      end;
    end;
    if not Found then
    begin
      Problem := DiskPath + ' has no GUID partition table';
      Exit;
    end;
    EntriesLba := PQWord(@Header[72])^;
    EntryCount := PLongWord(@Header[80])^;
    EntrySize := PLongWord(@Header[84])^;
    if (Number > EntryCount) or (EntrySize < 128) then
    begin
      Problem := DiskPath + ' has no partition ' + IntToStr(Number);
      Exit;
    end;
    if not ReadAt(Handle, Int64(EntriesLba * SectorSize + QWord(Number - 1) * EntrySize), Entry, SizeOf(Entry)) then
    begin
      Problem := 'cannot read the partition entries of ' + DiskPath;
      Exit;
    end;
    FirstLba := PQWord(@Entry[32])^;
    LastLba := PQWord(@Entry[40])^;
    if (FirstLba = 0) or (LastLba < FirstLba) then
    begin
      Problem := DiskPath + ' has no partition ' + IntToStr(Number);
      Exit;
    end;
    Drive.PartitionNumber := Number;
    Drive.PartitionStart := FirstLba;
    Drive.PartitionSize := LastLba - FirstLba + 1;
    Move(Entry[16], Drive.PartitionGuid[0], 16);
    Result := True;
  finally
    FileClose(Handle);
  end;
end;

end.
