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
  Partition table discovery.

  Reads the partition table of a whole disk and registers a block device
  for every partition, named after the disk ("disk0p1", "disk0p2", ...).
  Two formats are understood:

    GPT  The GUID partition table. Recognized by the protective MBR entry
         (type 0xEE) and the "EFI PART" header in block 1. The header and
         entry array checksums are verified. A primary table whose
         header or entries do not check out gives way to the backup
         (the block the primary header names, else the disk's last
         block), as the UEFI specification and Linux do, and the log
         says which was used. An entry array whose checksum is wrong is
         read a second time first, and the log says whether that read
         was right (the first read returned wrong data), the same (the
         entries on the disk are damaged) or different again.
    MBR  The classic table in block 0 with four primary entries, plus
         logical partitions inside an extended partition (numbered from 5).
}
unit Io.Partitions;

{$mode objfpc}
{$pointermath on}

interface

uses
  Io.BlockDevice;

{ Returns the number of partitions found on Disk. }
function ScanPartitions(Disk: PBlockDevice): Integer;

implementation

uses
  Runtime.Memory,
  Runtime.Checksums,
  Memory.KernelHeap,
  Debug.Output;

const
  MbrSignatureOffset = 510;
  MbrSignature = $AA55;
  MbrPartitionTableOffset = $1BE;
  MbrPrimaryEntryCount = 4;

  MbrTypeEmpty = $00;
  MbrTypeExtendedChs = $05;
  MbrTypeExtendedLba = $0F;
  MbrTypeExtendedLinux = $85;
  MbrTypeGptProtective = $EE;

  FirstLogicalPartitionNumber = 5;
  MaximumLogicalPartitions = 64;

  GptHeaderSignature = QWord($5452415020494645); { 'EFI PART' }
  MaximumGptEntries = 256;

type
  TMbrEntry = packed record
    Status: Byte;
    FirstChs: array[0..2] of Byte;
    PartitionType: Byte;
    LastChs: array[0..2] of Byte;
    FirstLba: LongWord;
    SectorCount: LongWord;
  end;
  PMbrEntry = ^TMbrEntry;

  TGptHeader = packed record
    Signature: QWord;
    Revision: LongWord;
    HeaderSize: LongWord;
    HeaderChecksum: LongWord;
    Reserved: LongWord;
    CurrentLba: QWord;
    BackupLba: QWord;
    FirstUsableLba: QWord;
    LastUsableLba: QWord;
    DiskGuid: array[0..15] of Byte;
    EntryArrayLba: QWord;
    EntryCount: LongWord;
    EntrySize: LongWord;
    EntryArrayChecksum: LongWord;
  end;
  PGptHeader = ^TGptHeader;

  TGptEntry = packed record
    TypeGuid: array[0..15] of Byte;
    UniqueGuid: array[0..15] of Byte;
    FirstLba: QWord;
    LastLba: QWord;
    Attributes: QWord;
    Name: array[0..35] of Word;
  end;
  PGptEntry = ^TGptEntry;

function ReadBlockIntoBuffer(Disk: PBlockDevice; Block: QWord; Buffer: Pointer): Boolean;
begin
  Result := ReadBlocks(Disk, Block, 1, Buffer);
end;

function MbrEntryAt(Sector: PByte; Index: Integer): PMbrEntry;
begin
  Result := PMbrEntry(Sector + MbrPartitionTableOffset + Index * SizeOf(TMbrEntry));
end;

function IsExtendedType(PartitionType: Byte): Boolean;
begin
  Result := (PartitionType = MbrTypeExtendedChs) or (PartitionType = MbrTypeExtendedLba) or
    (PartitionType = MbrTypeExtendedLinux);
end;

function GuidIsZero(const Guid: array of Byte): Boolean;
var
  Index: Integer;
begin
  for Index := 0 to High(Guid) do
  begin
    if Guid[Index] <> 0 then
      Exit(False);
  end;
  Result := True;
end;

function AddPartition(Disk: PBlockDevice; Number: LongWord; FirstBlock, BlockCount: QWord;
  PartitionGuid: PByte = nil): Boolean;
var
  Partition: PBlockDevice;
begin
  Result := False;
  if (BlockCount = 0) or (FirstBlock >= Disk^.BlockCount) or
     (BlockCount > Disk^.BlockCount - FirstBlock) then
    Exit;
  Partition := CreatePartitionDevice(Disk, Number, FirstBlock, BlockCount, PartitionGuid);
  if Partition = nil then
    Exit;
  WriteBlockDeviceDescription(Partition);
  Result := True;
end;

{ --- GPT ------------------------------------------------------------- }

function HeaderChecksumIsValid(Header: PGptHeader): Boolean;
var
  StoredChecksum: LongWord;
  ComputedChecksum: LongWord;
begin
  if (Header^.HeaderSize < SizeOf(TGptHeader)) or (Header^.HeaderSize > 512) then
    Exit(False);
  StoredChecksum := Header^.HeaderChecksum;
  Header^.HeaderChecksum := 0;
  ComputedChecksum := Crc32(Header, Header^.HeaderSize);
  Header^.HeaderChecksum := StoredChecksum;
  Result := ComputedChecksum = StoredChecksum;
end;

procedure ReportGpt(Disk: PBlockDevice; What: PChar);
begin
  DebugBeginMessage;
  DebugWriteTag('partitions');
  DebugWrite(@Disk^.Name[0]);
  DebugWrite(': ');
  DebugWriteLine(What);
  DebugEndMessage;
end;

{ Reads the GPT header at block Lba into Header: True if it is one
  (signature, checksum, entry size and count that can be used) and says
  it is at Lba. }
function ReadGptHeader(Disk: PBlockDevice; Lba: QWord; Buffer: PByte; out Header: TGptHeader): Boolean;
begin
  FillMemory(@Header, SizeOf(Header), 0);
  Result := False;
  if (Lba = 0) or (Lba >= Disk^.BlockCount) or not ReadBlockIntoBuffer(Disk, Lba, Buffer) or
     (PGptHeader(Buffer)^.Signature <> GptHeaderSignature) then
    Exit;
  if not HeaderChecksumIsValid(PGptHeader(Buffer)) then
  begin
    ReportGpt(Disk, 'a GPT header''s checksum does not match');
    Exit;
  end;
  Header := PGptHeader(Buffer)^;
  Result := (Header.CurrentLba = Lba) and (Header.EntrySize >= SizeOf(TGptEntry)) and
    (Header.EntrySize <= 4096) and (Header.EntryCount <= MaximumGptEntries) and
    (Header.EntryArrayLba > 0) and (Header.EntryArrayLba < Disk^.BlockCount);
end;

{ Reads the entry array Header names into a new buffer (EntryArray, nil
  if it could not be had) and checks its checksum. A wrong checksum
  gets the array read a second time, and what that read showed said. }
function ReadGptEntries(Disk: PBlockDevice; const Header: TGptHeader; out EntryArray: PByte): Boolean;
var
  EntryArrayBytes: QWord;
  EntryArrayBlocks: QWord;
  SecondRead: PByte;
  FirstChecksum: LongWord;
begin
  Result := False;
  EntryArrayBytes := QWord(Header.EntryCount) * Header.EntrySize;
  EntryArrayBlocks := (EntryArrayBytes + Disk^.BlockSize - 1) div Disk^.BlockSize;
  EntryArray := PByte(AllocateKernelMemory(EntryArrayBlocks * Disk^.BlockSize));
  if EntryArray = nil then
    Exit;
  if (EntryArrayBlocks = 0) or (Header.EntryArrayLba + EntryArrayBlocks > Disk^.BlockCount) or
     not ReadBlocks(Disk, Header.EntryArrayLba, LongWord(EntryArrayBlocks), EntryArray) then
  begin
    ReportGpt(Disk, 'a GPT entry array could not be read');
    Exit;
  end;
  FirstChecksum := Crc32(EntryArray, EntryArrayBytes);
  if FirstChecksum = Header.EntryArrayChecksum then
    Exit(True);
  SecondRead := PByte(AllocateKernelMemory(EntryArrayBlocks * Disk^.BlockSize));
  if SecondRead = nil then
    Exit;
  if not ReadBlocks(Disk, Header.EntryArrayLba, LongWord(EntryArrayBlocks), SecondRead) then
    ReportGpt(Disk, 'a GPT entry array''s checksum does not match, and a second read failed')
  else if Crc32(SecondRead, EntryArrayBytes) = Header.EntryArrayChecksum then
  begin
    ReportGpt(Disk, 'a GPT entry array''s checksum did not match on the first read but did on the second: ' +
      'the disk returned wrong data once');
    CopyMemory(EntryArray, SecondRead, EntryArrayBlocks * Disk^.BlockSize);
    Result := True;
  end
  else if MemoryIsEqual(EntryArray, SecondRead, EntryArrayBytes) then
    ReportGpt(Disk, 'a GPT entry array''s checksum does not match, the same on a second read: ' +
      'the entries on the disk are damaged')
  else
    ReportGpt(Disk, 'a GPT entry array''s checksum does not match, and a second read returned other data');
  FreeKernelMemory(SecondRead);
end;

{ Registers the partitions of a checked entry array. }
function AddGptPartitions(Disk: PBlockDevice; const Header: TGptHeader; EntryArray: PByte): Integer;
var
  EntryIndex: LongWord;
  Entry: PGptEntry;
begin
  Result := 0;
  EntryIndex := 0;
  while EntryIndex < Header.EntryCount do
  begin
    Entry := PGptEntry(EntryArray + QWord(EntryIndex) * Header.EntrySize);
    Inc(EntryIndex);
    if GuidIsZero(Entry^.TypeGuid) or (Entry^.LastLba < Entry^.FirstLba) then
      Continue;
    if AddPartition(Disk, EntryIndex, Entry^.FirstLba, Entry^.LastLba - Entry^.FirstLba + 1,
      @Entry^.UniqueGuid[0]) then
      Inc(Result);
  end;
end;

{ The table whose header is at Lba, if it and its entries check out:
  its partitions registered, True. }
function ScanGptAt(Disk: PBlockDevice; Lba: QWord; Buffer: PByte; out Header: TGptHeader;
  out Count: Integer): Boolean;
var
  EntryArray: PByte;
begin
  Count := 0;
  Result := ReadGptHeader(Disk, Lba, Buffer, Header);
  if not Result then
    Exit;
  Result := ReadGptEntries(Disk, Header, EntryArray);
  if Result then
    Count := AddGptPartitions(Disk, Header, EntryArray);
  if EntryArray <> nil then
    FreeKernelMemory(EntryArray);
end;

function ScanGpt(Disk: PBlockDevice; Buffer: PByte): Integer;
var
  Primary: TGptHeader;
  Backup: TGptHeader;
  BackupLba: QWord;
  PrimaryHeaderIsValid: Boolean;
  Found: Boolean;
begin
  Result := 0;
  if ScanGptAt(Disk, 1, Buffer, Primary, Result) then
    Exit;
  PrimaryHeaderIsValid := Primary.Signature = GptHeaderSignature;
  { The backup the primary header names (an image written to a larger
    disk keeps it where the image ended), else the disk's last block. }
  BackupLba := Disk^.BlockCount - 1;
  if PrimaryHeaderIsValid and (Primary.BackupLba > 1) and (Primary.BackupLba < Disk^.BlockCount) then
    BackupLba := Primary.BackupLba;
  Found := ScanGptAt(Disk, BackupLba, Buffer, Backup, Result);
  if not Found and (BackupLba <> Disk^.BlockCount - 1) then
  begin
    BackupLba := Disk^.BlockCount - 1;
    Found := ScanGptAt(Disk, BackupLba, Buffer, Backup, Result);
  end;
  if not Found then
    BackupLba := 0;
  if BackupLba <> 0 then
  begin
    DebugBeginMessage;
    DebugWriteTag('partitions');
    DebugWrite(@Disk^.Name[0]);
    DebugWrite(': the primary GPT is damaged; the backup at block ');
    DebugWriteDecimal(BackupLba);
    DebugWriteLine(' is used');
    DebugEndMessage;
  end
  else
    ReportGpt(Disk, 'neither the primary GPT nor its backup could be used');
end;

{ --- MBR ------------------------------------------------------------- }

{ Walks the chain of extended boot records. Each one describes a single
  logical partition (relative to itself) and links to the next record
  (relative to the start of the extended partition). }
function ScanLogicalPartitions(Disk: PBlockDevice; ExtendedStart: QWord; Buffer: PByte): Integer;
var
  RecordBlock: QWord;
  Logical: PMbrEntry;
  NextLink: PMbrEntry;
  Number: LongWord;
  RecordsVisited: Integer;
begin
  Result := 0;
  RecordBlock := ExtendedStart;
  Number := FirstLogicalPartitionNumber;

  for RecordsVisited := 1 to MaximumLogicalPartitions do
  begin
    if not ReadBlockIntoBuffer(Disk, RecordBlock, Buffer) then
      Exit;
    if PWord(Buffer + MbrSignatureOffset)^ <> MbrSignature then
      Exit;

    Logical := MbrEntryAt(Buffer, 0);
    NextLink := MbrEntryAt(Buffer, 1);

    if (Logical^.PartitionType <> MbrTypeEmpty) and (Logical^.SectorCount <> 0) then
    begin
      if AddPartition(Disk, Number, RecordBlock + Logical^.FirstLba, Logical^.SectorCount) then
        Inc(Result);
      Inc(Number);
    end;

    if (NextLink^.PartitionType = MbrTypeEmpty) or (NextLink^.FirstLba = 0) then
      Exit;
    RecordBlock := ExtendedStart + NextLink^.FirstLba;
  end;
end;

function ScanMbr(Disk: PBlockDevice; Buffer: PByte): Integer;
var
  EntryIndex: Integer;
  Entries: array[0..MbrPrimaryEntryCount - 1] of TMbrEntry;
begin
  Result := 0;
  for EntryIndex := 0 to MbrPrimaryEntryCount - 1 do
    Entries[EntryIndex] := MbrEntryAt(Buffer, EntryIndex)^;

  for EntryIndex := 0 to MbrPrimaryEntryCount - 1 do
  begin
    if (Entries[EntryIndex].PartitionType = MbrTypeEmpty) or (Entries[EntryIndex].SectorCount = 0) then
      Continue;

    if IsExtendedType(Entries[EntryIndex].PartitionType) then
      Result := Result + ScanLogicalPartitions(Disk, Entries[EntryIndex].FirstLba, Buffer)
    else if AddPartition(Disk, EntryIndex + 1, Entries[EntryIndex].FirstLba,
      Entries[EntryIndex].SectorCount) then
      Inc(Result);
  end;
end;

function HasProtectiveMbr(Sector: PByte): Boolean;
var
  EntryIndex: Integer;
begin
  for EntryIndex := 0 to MbrPrimaryEntryCount - 1 do
  begin
    if MbrEntryAt(Sector, EntryIndex)^.PartitionType = MbrTypeGptProtective then
      Exit(True);
  end;
  Result := False;
end;

function ScanPartitions(Disk: PBlockDevice): Integer;
var
  Buffer: PByte;
begin
  Result := 0;
  if (Disk^.BlockSize < 512) or BlockDeviceIsPartition(Disk) then
    Exit;

  Buffer := PByte(AllocateKernelMemory(Disk^.BlockSize));
  if Buffer = nil then
    Exit;

  if ReadBlockIntoBuffer(Disk, 0, Buffer) and (PWord(Buffer + MbrSignatureOffset)^ = MbrSignature) then
  begin
    if HasProtectiveMbr(Buffer) then
      Result := ScanGpt(Disk, Buffer)
    else
      Result := ScanMbr(Disk, Buffer);
  end;

  FreeKernelMemory(Buffer);
end;

end.
