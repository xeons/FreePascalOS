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
  An ext3/ext4 journal being written: its record (TExtJournal), reading
  and writing where the journal is (a file of the volume or a device of
  its own), the set of blocks its log holds since its start, and the
  needs-recovery mark in the ext superblock.

  The running transaction lives in the same record
  (FileSystem.Ext.RunningTransaction), committing it in
  FileSystem.Ext.CommitWriting; FileSystem.Ext.Transactions has the
  overview.
}
unit FileSystem.Ext.JournalLog;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  Io.BlockDevice,
  FileSystem.Ext.JournalFormat,
  FileSystem.Ext.FreedBlocks;

type
  { Consecutive journal file blocks that are consecutive on the disk. }
  PJournalRun = ^TJournalRun;
  TJournalRun = record
    LogicalStart: QWord;
    PhysicalStart: QWord;
    Count: QWord;
  end;

  PLoggedBlock = ^TLoggedBlock;
  TLoggedBlock = record
    Block: QWord;
    Data: PByte;
  end;

  PExtJournal = ^TExtJournal;
  TExtJournal = record
    Volume: PVolume;
    Format: TJournalFormat;
    { The journal's own device, or nil for a journal file of the volume.
      On a device, journal block numbers are the device's. }
    Device: PBlockDevice;
    { Where the journal file's blocks are (on a device: all of it). }
    Runs: PJournalRun;
    RunCount: LongWord;
    { The block holding the journal superblock (0 in a journal file). }
    SuperblockBlock: QWord;
    { Journal blocks in all, and the first block of the log. }
    TotalBlocks: QWord;
    FirstLogBlock: QWord;
    { The log wraps here; fast commit blocks (if any) follow it. }
    LogLimit: QWord;
    { The log is used up to (not including) this block. }
    LogEnd: QWord;
    { The journal superblock as last written. }
    Superblock: array[0..JournalSuperblockSize - 1] of Byte;
    { The ext volume's metadata checksums, for its superblock. }
    VolumeHasMetadataChecksums: Boolean;
    { Sequence number of the next transaction, and of the first one in
      the log (the superblock's). }
    Sequence: LongWord;
    LogStartSequence: LongWord;
    { Next free log block. }
    Head: QWord;
    { The file system is marked as needing recovery. }
    IsDirty: Boolean;

    { The running transaction. }
    Depth: LongInt;
    Blocks: PLoggedBlock;
    BlockCount: LongWord;
    MaximumBlocks: LongWord;
    LastFound: LongWord;
    { Where each block of the transaction is in Blocks (a hash table of
      index + 1, 0 for free slots). }
    BlockIndex: PLongWord;
    BlockIndexCapacity: LongWord;
    Revoked: PQWord;
    RevokedCount: LongWord;
    MaximumRevoked: LongWord;
    { The blocks it freed, not to be used again before it commits. }
    Freed: TFreedBlocks;
    { The clock tick of its first change. }
    StartedTicks: QWord;
    { On the commit timer's list (FileSystem.Ext.CommitTimer). }
    IsWatched: Boolean;
    NextWatched: PExtJournal;

    { File system blocks in the log since its start (a hash set holding
      block + 1, 0 for free slots). }
    LoggedSet: PQWord;
    LoggedSetCapacity: LongWord;

    { Writing the log failed: nothing more is written. }
    Failed: Boolean;
    { For tests: the next commit stops before its checkpoint, as if the
      machine crashed there; nothing is written afterwards. }
    StopBeforeCheckpoint: Boolean;
    Halted: Boolean;
  end;

{ The disk position of journal block LogicalBlock, 0 if outside. }
function JournalBlockAddress(Journal: PExtJournal; LogicalBlock: QWord): QWord;
{ Reads or writes (Buffer nil: zeros) bytes where the journal is (its
  device, or the volume), at a byte Address from JournalBlockAddress. }
function ReadJournalBytes(Journal: PExtJournal; Address, ByteCount: QWord; Buffer: Pointer): Boolean;
function WriteJournalBytes(Journal: PExtJournal; Address, ByteCount: QWord; Buffer: Pointer): Boolean;
{ Flushes the volume and the journal's device. }
function FlushJournal(Journal: PExtJournal): Boolean;
{ Writes a block of the log (journal block LogicalBlock). }
function WriteLogBlock(Journal: PExtJournal; LogicalBlock: QWord; Data: PByte): Boolean;
{ Writes the journal superblock (Journal^.Superblock) to the disk. }
function WriteJournalSuperblock(Journal: PExtJournal): Boolean;

{ The file system blocks in the log since its start. }
function IsInLog(Journal: PExtJournal; Block: QWord): Boolean;
procedure AddToLoggedSet(Journal: PExtJournal; Block: QWord);
procedure ClearLoggedSet(Journal: PExtJournal);

{ Sets or clears the needs-recovery feature in the ext superblock at
  Superblock (in memory), or on the volume. }
procedure ApplyNeedsRecovery(Superblock: PByte; NeedsRecovery, HasMetadataChecksums: Boolean);
function SetNeedsRecovery(Volume: PVolume; NeedsRecovery, HasMetadataChecksums: Boolean): Boolean;

implementation

uses
  Runtime.Memory,
  Runtime.Checksums,
  Io.BlockCache,
  FileSystem.Ext.Structures;

const
  SuperblockFeatureIncompatibleOffset = $60;

{ --- The journal file -------------------------------------------------- }

function JournalBlockAddress(Journal: PExtJournal; LogicalBlock: QWord): QWord;
var
  Lower: LongWord;
  Upper: LongWord;
  Middle: LongWord;
  Run: PJournalRun;
begin
  { The runs are in file order (MapJournalFile): a binary search keeps
    recovery of a fragmented journal from turning quadratic. }
  Lower := 0;
  Upper := Journal^.RunCount;
  while Lower < Upper do
  begin
    Middle := Lower + (Upper - Lower) div 2;
    Run := @Journal^.Runs[Middle];
    if LogicalBlock < Run^.LogicalStart then
      Upper := Middle
    else if LogicalBlock >= Run^.LogicalStart + Run^.Count then
      Lower := Middle + 1
    else
      Exit((Run^.PhysicalStart + LogicalBlock - Run^.LogicalStart) * Journal^.Format.BlockSize);
  end;
  Result := 0;
end;

function ReadJournalBytes(Journal: PExtJournal; Address, ByteCount: QWord; Buffer: Pointer): Boolean;
begin
  if Journal^.Device <> nil then
    Result := CachedRead(Journal^.Device, Address, ByteCount, Buffer)
  else
    Result := VolumeRead(Journal^.Volume, Address, ByteCount, Buffer);
end;

function WriteJournalBytes(Journal: PExtJournal; Address, ByteCount: QWord; Buffer: Pointer): Boolean;
begin
  if (Journal^.Device <> nil) and (Buffer = nil) then
    Result := CachedWriteZeros(Journal^.Device, Address, ByteCount)
  else if Journal^.Device <> nil then
    Result := CachedWrite(Journal^.Device, Address, ByteCount, Buffer)
  else if Buffer = nil then
    Result := VolumeWriteZeros(Journal^.Volume, Address, ByteCount)
  else
    Result := VolumeWrite(Journal^.Volume, Address, ByteCount, Buffer);
end;

function FlushJournal(Journal: PExtJournal): Boolean;
begin
  Result := FlushCachedDevice(Journal^.Volume^.Device);
  if Result and (Journal^.Device <> nil) then
    Result := FlushCachedDevice(Journal^.Device);
end;

function WriteLogBlock(Journal: PExtJournal; LogicalBlock: QWord; Data: PByte): Boolean;
var
  Address: QWord;
begin
  Address := JournalBlockAddress(Journal, LogicalBlock);
  Result := (Address <> 0) and WriteJournalBytes(Journal, Address, Journal^.Format.BlockSize, Data);
end;

function WriteJournalSuperblock(Journal: PExtJournal): Boolean;
var
  Address: QWord;
begin
  SetJournalSuperblockChecksum(Journal^.Format, @Journal^.Superblock[0]);
  Address := JournalBlockAddress(Journal, Journal^.SuperblockBlock);
  Result := (Address <> 0) and
    WriteJournalBytes(Journal, Address, JournalSuperblockSize, @Journal^.Superblock[0]);
end;

{ --- Logged block set -------------------------------------------------- }

{$push}{$Q-} { the hash multiplies modulo 2^64 }
function LoggedSetSlot(Journal: PExtJournal; Block: QWord): LongWord;
begin
  Result := LongWord((Block * QWord($9E3779B97F4A7C15)) shr 40) and (Journal^.LoggedSetCapacity - 1);
end;
{$pop}

function IsInLog(Journal: PExtJournal; Block: QWord): Boolean;
var
  Slot: LongWord;
begin
  Slot := LoggedSetSlot(Journal, Block);
  while Journal^.LoggedSet[Slot] <> 0 do
  begin
    if Journal^.LoggedSet[Slot] = Block + 1 then
      Exit(True);
    Slot := (Slot + 1) and (Journal^.LoggedSetCapacity - 1);
  end;
  Result := False;
end;

procedure AddToLoggedSet(Journal: PExtJournal; Block: QWord);
var
  Slot: LongWord;
begin
  Slot := LoggedSetSlot(Journal, Block);
  while Journal^.LoggedSet[Slot] <> 0 do
  begin
    if Journal^.LoggedSet[Slot] = Block + 1 then
      Exit;
    Slot := (Slot + 1) and (Journal^.LoggedSetCapacity - 1);
  end;
  Journal^.LoggedSet[Slot] := Block + 1;
end;

procedure ClearLoggedSet(Journal: PExtJournal);
begin
  FillMemory(Journal^.LoggedSet, Journal^.LoggedSetCapacity * SizeOf(QWord), 0);
end;


{ --- The needs-recovery mark ------------------------------------------- }

procedure ApplyNeedsRecovery(Superblock: PByte; NeedsRecovery, HasMetadataChecksums: Boolean);
var
  Features: PLongWord;
begin
  Features := PLongWord(Superblock + SuperblockFeatureIncompatibleOffset);
  if NeedsRecovery then
    Features^ := Features^ or IncompatibleNeedsRecovery
  else
    Features^ := Features^ and not IncompatibleNeedsRecovery;
  if HasMetadataChecksums then
    PLongWord(Superblock + SuperblockChecksumOffset)^ :=
      Crc32cUpdate(Crc32InitialValue, Superblock, SuperblockChecksumOffset);
end;

function SetNeedsRecovery(Volume: PVolume; NeedsRecovery, HasMetadataChecksums: Boolean): Boolean;
var
  Buffer: array[0..SuperblockSize - 1] of Byte;
begin
  if not VolumeRead(Volume, SuperblockOffset, SuperblockSize, @Buffer[0]) then
    Exit(False);
  ApplyNeedsRecovery(@Buffer[0], NeedsRecovery, HasMetadataChecksums);
  Result := VolumeWrite(Volume, SuperblockOffset, SuperblockSize, @Buffer[0]);
end;

end.
