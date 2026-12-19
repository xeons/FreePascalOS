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
  Committing an ext3/ext4 journal's running transaction: descriptor,
  logged, revoke and commit blocks written to the log with the flushes
  around the commit block, the checkpoint, resetting the log, and the
  needs-recovery mark set before the first commit and cleared when the
  journal is emptied (FileSystem.Ext.Transactions has the overview).
}
unit FileSystem.Ext.CommitWriting;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.JournalLog;

{ Writes the running transaction to the log, commits it (two device
  flushes) and checkpoints it; it is dropped either way. }
function CommitTransaction(Journal: PExtJournal): TFileSystemStatus;
{ Commits the running transaction, then empties the log and clears the
  needs-recovery mark. }
function MarkJournalClean(Journal: PExtJournal): TFileSystemStatus;

implementation

uses
  Runtime.Memory,
  Runtime.Checksums,
  Memory.KernelHeap,
  Kernel.Clock,
  FileSystem.Ext.Structures,
  FileSystem.Ext.JournalFormat,
  FileSystem.Ext.RunningTransaction,
  FileSystem.Discards;

{ Points the journal superblock at the start of the log, with the
  sequence number of the next transaction. }
function ResetLog(Journal: PExtJournal): Boolean;
begin
  { Everything checkpointed so far must be on the disk before the log
    that could replay it is given up. }
  Result := FlushJournal(Journal);
  if not Result then
    Exit;
  { The commit's first flush puts the new journal superblock on the disk
    before the commit block that it leads recovery to. Should it get
    there before the transaction's blocks, recovery finds only older
    sequence numbers at the log's start and replays nothing. }
  WriteBigEndian32(@Journal^.Superblock[JournalSuperblockStart], LongWord(Journal^.FirstLogBlock));
  WriteBigEndian32(@Journal^.Superblock[JournalSuperblockSequence], Journal^.Sequence);
  Result := WriteJournalSuperblock(Journal);
  Journal^.Head := Journal^.FirstLogBlock;
  Journal^.LogStartSequence := Journal^.Sequence;
  ClearLoggedSet(Journal);
end;

{ Marks the file system as needing recovery and opens the log, before
  the first transaction is written to it. }
function MarkJournalDirty(Journal: PExtJournal): Boolean;
var
  BlockSize: QWord;
  Logged: PLoggedBlock;
begin
  if Journal^.IsDirty then
    Exit(True);
  { Mark first: a mark without a log only costs a look at the journal. }
  Result := SetNeedsRecovery(Journal^.Volume, True, Journal^.VolumeHasMetadataChecksums) and
    ResetLog(Journal);
  Journal^.IsDirty := Result;
  { A copy of the superblock in the transaction was taken before the
    mark; its checkpoint must not take the mark away again. }
  BlockSize := Journal^.Format.BlockSize;
  Logged := FindLoggedBlock(Journal, SuperblockOffset div BlockSize);
  if Result and (Logged <> nil) then
    ApplyNeedsRecovery(Logged^.Data + SuperblockOffset mod BlockSize, True,
      Journal^.VolumeHasMetadataChecksums);
end;

function MarkJournalClean(Journal: PExtJournal): TFileSystemStatus;
begin
  if Journal = nil then
    Exit(StatusSuccess);
  Result := CommitTransaction(Journal);
  if Result <> StatusSuccess then
    Exit;
  if not Journal^.IsDirty or Journal^.Halted then
    Exit(StatusSuccess);
  { The checkpoints reach the disk before the log is given up; then the
    empty log and the clean mark go together (either one alone already
    keeps recovery from replaying what is in place). }
  if not FlushJournal(Journal) then
    Exit(StatusIoError);
  WriteBigEndian32(@Journal^.Superblock[JournalSuperblockStart], 0);
  WriteBigEndian32(@Journal^.Superblock[JournalSuperblockSequence], Journal^.Sequence);
  if not WriteJournalSuperblock(Journal) or
     not SetNeedsRecovery(Journal^.Volume, False, Journal^.VolumeHasMetadataChecksums) or
     not FlushJournal(Journal) then
    Exit(StatusIoError);
  Journal^.IsDirty := False;
  Journal^.Head := Journal^.FirstLogBlock;
  Journal^.LogStartSequence := Journal^.Sequence;
  ClearLoggedSet(Journal);
  Result := StatusSuccess;
end;

{ --- Committing --------------------------------------------------------- }

function TagsPerDescriptor(Journal: PExtJournal): LongWord;
var
  Space: LongWord;
begin
  Space := Journal^.Format.BlockSize - JournalHeaderSize - TailSize(Journal^.Format) - JournalUuidSize;
  Result := Space div TagSize(Journal^.Format);
end;

function RevokesPerBlock(Journal: PExtJournal): LongWord;
begin
  Result := (Journal^.Format.BlockSize - RevokeHeaderSize - TailSize(Journal^.Format)) div
    RevokeRecordSize(Journal^.Format);
end;

function DivideRoundingUp(Value, Divisor: LongWord): LongWord;
begin
  Result := (Value + Divisor - 1) div Divisor;
end;

{ Log blocks the running transaction needs, its commit block included. }
function LogBlocksNeeded(Journal: PExtJournal): QWord;
begin
  Result := DivideRoundingUp(Journal^.BlockCount, TagsPerDescriptor(Journal)) + Journal^.BlockCount +
    DivideRoundingUp(Journal^.RevokedCount, RevokesPerBlock(Journal)) + 1;
end;

{ Fills in the next tag of a descriptor block, at Position, for Logged
  (Escaped: it is logged with its first word cleared). }
procedure WriteTag(Journal: PExtJournal; Descriptor: PByte; var Position: LongWord;
  const Logged: TLoggedBlock; IsFirst, IsLast, Escaped: Boolean);
var
  Tag: PByte;
  Flags: LongWord;
  FirstWord: LongWord;
begin
  Tag := Descriptor + Position;
  FillMemory(Tag, TagSize(Journal^.Format), 0);
  Flags := 0;
  if not IsFirst then
    Flags := Flags or JournalTagSameUuid;
  if IsLast then
    Flags := Flags or JournalTagLastTag;
  if Escaped then
    Flags := Flags or JournalTagEscaped;
  WriteBigEndian32(Tag + TagBlockLow, LongWord(Logged.Block));
  if HasJournal64Bit(Journal^.Format) then
    WriteBigEndian32(Tag + TagBlockHigh, LongWord(Logged.Block shr 32));
  SetTagFlags(Journal^.Format, Tag, Flags);
  if HasBlockChecksums(Journal^.Format) then
  begin
    { The checksum covers the block as logged, escaped. }
    FirstWord := PLongWord(Logged.Data)^;
    if Escaped then
      PLongWord(Logged.Data)^ := 0;
    SetTagChecksum(Journal^.Format, Tag, LoggedBlockChecksum(Journal^.Format, Journal^.Sequence, Logged.Data));
    PLongWord(Logged.Data)^ := FirstWord;
  end;
  Position := Position + TagSize(Journal^.Format);
  if IsFirst then
  begin
    CopyMemory(Descriptor + Position, @Journal^.Format.Uuid[0], JournalUuidSize);
    Position := Position + JournalUuidSize;
  end;
end;

{ Writes the transaction's descriptor and logged blocks from log block
  Position on, advancing it. }
function WriteLoggedBlocks(Journal: PExtJournal; Descriptor, Escaped: PByte;
  var Position: QWord; var TransactionCrc: LongWord): Boolean;
var
  First: LongWord;
  Count: LongWord;
  Index: LongWord;
  TagPosition: LongWord;
  Logged: PLoggedBlock;
  NeedsEscape: Boolean;
begin
  Result := True;
  First := 0;
  while First < Journal^.BlockCount do
  begin
    Count := Journal^.BlockCount - First;
    if Count > TagsPerDescriptor(Journal) then
      Count := TagsPerDescriptor(Journal);
    FillMemory(Descriptor, Journal^.Format.BlockSize, 0);
    WriteJournalHeader(Descriptor, JournalBlockDescriptor, Journal^.Sequence);
    TagPosition := JournalHeaderSize;
    for Index := 0 to Count - 1 do
    begin
      Logged := @Journal^.Blocks[First + Index];
      NeedsEscape := ReadBigEndian32(Logged^.Data) = JournalMagic;
      WriteTag(Journal, Descriptor, TagPosition, Logged^, Index = 0, Index = Count - 1, NeedsEscape);
    end;
    SetBlockTail(Journal^.Format, Descriptor);
    TransactionCrc := Crc32BigEndianUpdate(TransactionCrc, Descriptor, Journal^.Format.BlockSize);
    if not WriteLogBlock(Journal, Position, Descriptor) then
      Exit(False);
    Inc(Position);
    for Index := 0 to Count - 1 do
    begin
      Logged := @Journal^.Blocks[First + Index];
      { A block that starts like a journal block is logged with its
        first word cleared (the tag says so), so recovery cannot take it
        for one. }
      if ReadBigEndian32(Logged^.Data) = JournalMagic then
      begin
        CopyMemory(Escaped, Logged^.Data, Journal^.Format.BlockSize);
        PLongWord(Escaped)^ := 0;
        TransactionCrc := Crc32BigEndianUpdate(TransactionCrc, Escaped, Journal^.Format.BlockSize);
        Result := WriteLogBlock(Journal, Position, Escaped);
      end
      else
      begin
        TransactionCrc := Crc32BigEndianUpdate(TransactionCrc, Logged^.Data, Journal^.Format.BlockSize);
        Result := WriteLogBlock(Journal, Position, Logged^.Data);
      end;
      if not Result then
        Exit;
      Inc(Position);
    end;
    First := First + Count;
  end;
end;

function WriteRevokeBlocks(Journal: PExtJournal; Buffer: PByte; var Position: QWord): Boolean;
var
  First: LongWord;
  Count: LongWord;
  Index: LongWord;
  RecordSize: LongWord;
  Offset: LongWord;
begin
  Result := True;
  RecordSize := RevokeRecordSize(Journal^.Format);
  First := 0;
  while First < Journal^.RevokedCount do
  begin
    Count := Journal^.RevokedCount - First;
    if Count > RevokesPerBlock(Journal) then
      Count := RevokesPerBlock(Journal);
    FillMemory(Buffer, Journal^.Format.BlockSize, 0);
    WriteJournalHeader(Buffer, JournalBlockRevoke, Journal^.Sequence);
    Offset := RevokeHeaderSize;
    for Index := 0 to Count - 1 do
    begin
      if RecordSize = 8 then
        WriteBigEndian64(Buffer + Offset, Journal^.Revoked[First + Index])
      else
        WriteBigEndian32(Buffer + Offset, LongWord(Journal^.Revoked[First + Index]));
      Offset := Offset + RecordSize;
    end;
    WriteBigEndian32(Buffer + RevokeCount, Offset);
    SetBlockTail(Journal^.Format, Buffer);
    if not WriteLogBlock(Journal, Position, Buffer) then
      Exit(False);
    Inc(Position);
    First := First + Count;
  end;
end;

function WriteCommitBlock(Journal: PExtJournal; Buffer: PByte; Position: QWord;
  TransactionCrc: LongWord): Boolean;
var
  Now: QWord;
begin
  FillMemory(Buffer, Journal^.Format.BlockSize, 0);
  WriteJournalHeader(Buffer, JournalBlockCommit, Journal^.Sequence);
  Now := QWord(CurrentWallClockTime);
  WriteBigEndian64(Buffer + CommitSeconds, Now);
  SetCommitChecksum(Journal^.Format, Buffer, TransactionCrc);
  Result := WriteLogBlock(Journal, Position, Buffer);
end;

function Checkpoint(Journal: PExtJournal): Boolean;
var
  Index: LongWord;
  Logged: PLoggedBlock;
begin
  Result := True;
  for Index := 1 to Journal^.BlockCount do
  begin
    Logged := @Journal^.Blocks[Index - 1];
    if not VolumeWrite(Journal^.Volume, Logged^.Block * Journal^.Format.BlockSize,
      Journal^.Format.BlockSize, Logged^.Data) then
      Result := False;
    AddToLoggedSet(Journal, Logged^.Block);
  end;
end;

function CommitTransaction(Journal: PExtJournal): TFileSystemStatus;
var
  TransactionCrc: LongWord;
  Descriptor: PByte;
  Escaped: PByte;
  Position: QWord;
  Written: Boolean;
begin
  if (Journal^.BlockCount = 0) and (Journal^.RevokedCount = 0) then
    Exit(StatusSuccess);
  if Journal^.Failed or Journal^.Halted then
  begin
    DropTransaction(Journal);
    Exit(StatusIoError);
  end;
  if not MarkJournalDirty(Journal) then
  begin
    Journal^.Failed := True;
    DropTransaction(Journal);
    Exit(StatusIoError);
  end;
  if (Journal^.Head + LogBlocksNeeded(Journal) > Journal^.LogEnd) and not ResetLog(Journal) then
  begin
    Journal^.Failed := True;
    DropTransaction(Journal);
    Exit(StatusIoError);
  end;

  Descriptor := PByte(AllocateKernelMemory(Journal^.Format.BlockSize));
  Escaped := PByte(AllocateKernelMemory(Journal^.Format.BlockSize));
  if (Descriptor = nil) or (Escaped = nil) then
  begin
    FreeKernelMemory(Descriptor);
    FreeKernelMemory(Escaped);
    DropTransaction(Journal);
    Exit(StatusOutOfMemory);
  end;

  Position := Journal^.Head;
  { The commit block goes only after everything before it - the logged
    blocks and the file data written in place - is on the disk. }
  TransactionCrc := Crc32InitialValue;
  Written := WriteLoggedBlocks(Journal, Descriptor, Escaped, Position, TransactionCrc) and
    WriteRevokeBlocks(Journal, Descriptor, Position) and FlushJournal(Journal) and
    WriteCommitBlock(Journal, Descriptor, Position, TransactionCrc) and FlushJournal(Journal);
  FreeKernelMemory(Descriptor);
  FreeKernelMemory(Escaped);
  if not Written then
  begin
    Journal^.Failed := True;
    DropTransaction(Journal);
    Exit(StatusIoError);
  end;
  { Committed: what it freed may be discarded. }
  ReleaseCommittedDiscards(Journal^.Volume);

  if Journal^.StopBeforeCheckpoint then
  begin
    Journal^.Halted := True;
    DropTransaction(Journal);
    Exit(StatusSuccess);
  end;

  Journal^.Head := Position + 1;
  Journal^.Sequence := NextSequence(Journal^.Sequence);
  if not Checkpoint(Journal) then
    Result := StatusIoError
  else
    Result := StatusSuccess;
  DropTransaction(Journal);
end;

end.
