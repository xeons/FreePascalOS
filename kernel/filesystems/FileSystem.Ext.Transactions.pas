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
  Journaled transactions for ext3 and ext4.

  Every driver call that changes a journaled volume, such as creating a
  file, joins the running transaction (BeginTransaction and
  EndTransaction bracket it; nested brackets join it too). Metadata
  (inodes, bitmaps, group descriptors, the superblock, directory, extent
  and block pointer blocks) is not written in place: each block a call
  changes is copied into the transaction, which reads see in place of
  the disk. The transaction gathers the calls of a while and is
  committed as one ("group commit", as jbd2 does) when

    - it is older than the commit interval (5 seconds, or the mount
      option commit=), at the end of a call or by the cache writer's
      round (FileSystem.Ext.CommitTimer) on an idle volume;
    - it grows near the most it may hold (at the end of a call; a call
      that fills it alone commits part way and goes on in a new one);
    - a file is synced (fsync, fdatasync: when its inode is in the
      transaction), the volume is synced (sync, unmounting, remounting
      read-only, shutting down, suspending: MarkJournalClean commits
      first);
    - the allocator needs space only the transaction's frees would give.

  Committing:

    1. its blocks are written to the log, after a descriptor block naming
       where each belongs, followed by a revoke block if needed;
    2. the disk is flushed (the logged blocks, and the file data written
       in place, are on it), the commit block written, and flushed again:
       from now on the change survives a crash, as recovery replays it.
       These two flushes are all a commit costs; the journal superblock
       and the needs-recovery mark, when they change, are written before
       the first one and go with it. (jbd2's async_commit, which leaves
       the first flush out and has recovery check the transaction's
       checksum instead, is not used: in ordered mode the flush is what
       puts the file data on the disk before the commit that makes it
       part of a file, and no checksum covers that data.)
    3. the blocks are written in place ("checkpointed") through the
       cache, which writes them out in its own time.

  File data is not journaled ("ordered" mode): it is written in place
  right away, so it is on the disk before the commit that makes it part
  of a file. A data write to a block the transaction also holds (freed
  metadata used again for data) goes into its copy too, so the
  checkpoint does not undo it.

  Transactions follow one another in the log, and the log is reset to
  its start when the next one does not fit (all earlier ones are already
  checkpointed). Recovery would replay every transaction since the
  reset, so a metadata block freed and then used for file data must not
  get its old contents back: freeing a block that is in the log adds a
  revoke record to the transaction, and recovery skips older copies of
  revoked blocks. A block freed in the running transaction is not handed
  out again until it commits (FileSystem.Ext.FreedBlocks).

  While the log holds anything, the file system is marked as needing
  recovery and the journal superblock names the log's start; marking it
  clean (when the volume is synced or unmounted) undoes both.

  Volumes without a journal (ext2) have no TExtJournal: their writes go
  straight to the disk, as before.

  The work is split over these units:
    FileSystem.Ext.JournalLog          the journal record, journal I/O,
                                       the log's block set, the
                                       needs-recovery mark
    FileSystem.Ext.RunningTransaction  the running transaction's tables
    FileSystem.Ext.CommitWriting       committing and checkpointing
    FileSystem.Ext.Transactions        (this unit) calls joining the
                                       transaction, when it is due,
                                       reading and writing through it
}
unit FileSystem.Ext.Transactions;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Types,
  FileSystem.Ext.JournalLog;

{ A call joins the running transaction (starting one if there is none). }
procedure BeginTransaction(Journal: PExtJournal);
{ Ends a call begun with BeginTransaction. When the outermost one ends,
  the transaction is committed if it is due (old or big enough, see
  JournalCommitIsDue), otherwise left running for the calls after it. }
function EndTransaction(Journal: PExtJournal): TFileSystemStatus;
{ Commits the running transaction now, if it holds anything. }
function CommitRunningTransaction(Journal: PExtJournal): TFileSystemStatus;
{ The running transaction is to be committed: older than the commit
  interval, near its size limit, or a simulated crash waits for it. }
function JournalCommitIsDue(Journal: PExtJournal): Boolean;

{ Reads through the running transaction. Journal may be nil. }
function JournalRead(Journal: PExtJournal; Volume: PVolume; Offset, ByteCount: QWord;
  Buffer: Pointer): Boolean;
{ Writes metadata (Buffer nil: zeros) into the running transaction, or
  in place without one. }
function JournalWriteMetadata(Journal: PExtJournal; Volume: PVolume; Offset, ByteCount: QWord;
  Buffer: Pointer): Boolean;
{ Writes file data (Buffer nil: zeros) in place, or into the running
  transaction for blocks it holds. }
function JournalWriteData(Journal: PExtJournal; Volume: PVolume; Offset, ByteCount: QWord;
  Buffer: Pointer): Boolean;
{ Block is about to be freed: its older copies in the log must not be
  replayed, and it is not used again before the transaction commits.
  False if memory is short (it must then stay in use). }
function JournalNoteFreedBlock(Journal: PExtJournal; Block: QWord): Boolean;

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  FileSystem.Ext.FreedBlocks,
  FileSystem.Ext.RunningTransaction,
  FileSystem.Ext.CommitWriting;

const
  { At the end of a call a transaction this full (in quarters) is
    committed, so that a later call seldom fills it part way. }
  CommitWhenFullQuarters = 3;
  { Or with this many freed ranges kept. }
  CommitWhenFreedRanges = 16384;
  DefaultCommitIntervalSeconds = 5;

procedure BeginTransaction(Journal: PExtJournal);
begin
  if Journal <> nil then
    Inc(Journal^.Depth);
end;

function CommitIntervalTicks(Journal: PExtJournal): QWord;
var
  Seconds: QWord;
begin
  Seconds := Journal^.Volume^.Options.CommitIntervalSeconds;
  if Seconds = 0 then
    Seconds := DefaultCommitIntervalSeconds;
  Result := MillisecondsToTicks(Seconds * 1000);
end;

function JournalCommitIsDue(Journal: PExtJournal): Boolean;
var
  Now: QWord;
begin
  if not HasRunningTransaction(Journal) then
    Exit(False);
  Now := ClockTickCount;
  { A clock that went back (a test's stand-in clock) makes it due too. }
  Result := Journal^.StopBeforeCheckpoint or
    (Journal^.BlockCount >= Journal^.MaximumBlocks div 4 * CommitWhenFullQuarters) or
    (Journal^.RevokedCount >= Journal^.MaximumRevoked div 4 * CommitWhenFullQuarters) or
    (Journal^.Freed.Count >= CommitWhenFreedRanges) or
    (Now < Journal^.StartedTicks) or (Now - Journal^.StartedTicks >= CommitIntervalTicks(Journal));
end;

function EndTransaction(Journal: PExtJournal): TFileSystemStatus;
begin
  if Journal = nil then
    Exit(StatusSuccess);
  Dec(Journal^.Depth);
  if (Journal^.Depth > 0) or not JournalCommitIsDue(Journal) then
    Exit(StatusSuccess);
  Result := CommitTransaction(Journal);
end;

function CommitRunningTransaction(Journal: PExtJournal): TFileSystemStatus;
begin
  if Journal = nil then
    Exit(StatusSuccess);
  Result := CommitTransaction(Journal);
end;

{ --- Reading and writing through the transaction ------------------------ }

{ The transaction's copy of Block, made from the disk if it has none. A
  full transaction is committed first. }
function LoggedCopyOf(Journal: PExtJournal; Block: QWord): PLoggedBlock;
var
  Data: PByte;
begin
  Result := FindLoggedBlock(Journal, Block);
  if Result <> nil then
    Exit;
  if (Journal^.BlockCount = Journal^.MaximumBlocks) and (CommitTransaction(Journal) <> StatusSuccess) then
    Exit(nil);
  Data := PByte(AllocateKernelMemory(Journal^.Format.BlockSize));
  if Data = nil then
    Exit(nil);
  if not VolumeRead(Journal^.Volume, Block * Journal^.Format.BlockSize, Journal^.Format.BlockSize, Data) then
  begin
    FreeKernelMemory(Data);
    Exit(nil);
  end;
  CancelRevoke(Journal, Block);
  NoteChange(Journal);
  Result := @Journal^.Blocks[Journal^.BlockCount];
  Result^.Block := Block;
  Result^.Data := Data;
  IndexLoggedBlock(Journal, Journal^.BlockCount);
  Journal^.LastFound := Journal^.BlockCount;
  Inc(Journal^.BlockCount);
end;

function InTransaction(Journal: PExtJournal): Boolean;
begin
  Result := (Journal <> nil) and (Journal^.Depth > 0);
end;

function JournalRead(Journal: PExtJournal; Volume: PVolume; Offset, ByteCount: QWord;
  Buffer: Pointer): Boolean;
var
  BlockSize: QWord;
  Block: QWord;
  LastBlock: QWord;
  Logged: PLoggedBlock;
  Start: QWord;
  Finish: QWord;
begin
  Result := VolumeRead(Volume, Offset, ByteCount, Buffer);
  if not Result or (Journal = nil) or (Journal^.BlockCount = 0) or (ByteCount = 0) then
    Exit;
  BlockSize := Journal^.Format.BlockSize;
  Block := Offset div BlockSize;
  LastBlock := (Offset + ByteCount - 1) div BlockSize;
  while Block <= LastBlock do
  begin
    Logged := FindLoggedBlock(Journal, Block);
    if Logged <> nil then
    begin
      Start := Block * BlockSize;
      if Start < Offset then
        Start := Offset;
      Finish := (Block + 1) * BlockSize;
      if Finish > Offset + ByteCount then
        Finish := Offset + ByteCount;
      CopyMemory(PByte(Buffer) + (Start - Offset), Logged^.Data + (Start - Block * BlockSize),
        Finish - Start);
    end;
    Inc(Block);
  end;
end;

{ Copies the part of [Offset, Offset + ByteCount) that lies in Block into
  Logged (zeros if Buffer is nil). }
procedure PatchLoggedBlock(Journal: PExtJournal; Logged: PLoggedBlock; Offset, ByteCount: QWord;
  Buffer: Pointer);
var
  BlockSize: QWord;
  Start: QWord;
  Finish: QWord;
begin
  BlockSize := Journal^.Format.BlockSize;
  Start := Logged^.Block * BlockSize;
  if Start < Offset then
    Start := Offset;
  Finish := (Logged^.Block + 1) * BlockSize;
  if Finish > Offset + ByteCount then
    Finish := Offset + ByteCount;
  if Buffer = nil then
    FillMemory(Logged^.Data + (Start - Logged^.Block * BlockSize), Finish - Start, 0)
  else
    CopyMemory(Logged^.Data + (Start - Logged^.Block * BlockSize), PByte(Buffer) + (Start - Offset),
      Finish - Start);
end;

function WriteInPlace(Volume: PVolume; Offset, ByteCount: QWord; Buffer: Pointer): Boolean;
begin
  if Buffer = nil then
    Result := VolumeWriteZeros(Volume, Offset, ByteCount)
  else
    Result := VolumeWrite(Volume, Offset, ByteCount, Buffer);
end;

function JournalWriteMetadata(Journal: PExtJournal; Volume: PVolume; Offset, ByteCount: QWord;
  Buffer: Pointer): Boolean;
var
  Block: QWord;
  LastBlock: QWord;
  Logged: PLoggedBlock;
begin
  if not InTransaction(Journal) then
  begin
    { Outside a call (mounting): what runs is committed first, so that
      its checkpoint cannot undo this write. }
    if HasRunningTransaction(Journal) and (CommitTransaction(Journal) <> StatusSuccess) then
      Exit(False);
    Exit(WriteInPlace(Volume, Offset, ByteCount, Buffer));
  end;
  if Journal^.Failed or Journal^.Halted then
    Exit(False);
  if ByteCount = 0 then
    Exit(True);
  Block := Offset div Journal^.Format.BlockSize;
  LastBlock := (Offset + ByteCount - 1) div Journal^.Format.BlockSize;
  while Block <= LastBlock do
  begin
    Logged := LoggedCopyOf(Journal, Block);
    if Logged = nil then
      Exit(False);
    { Freed and used again in this transaction: this copy is the one to
      replay. }
    if Journal^.RevokedCount > 0 then
      CancelRevoke(Journal, Block);
    PatchLoggedBlock(Journal, Logged, Offset, ByteCount, Buffer);
    Inc(Block);
  end;
  Result := True;
end;

function JournalWriteData(Journal: PExtJournal; Volume: PVolume; Offset, ByteCount: QWord;
  Buffer: Pointer): Boolean;
var
  Block: QWord;
  LastBlock: QWord;
  Logged: PLoggedBlock;
begin
  if (Journal <> nil) and Journal^.Halted then
    Exit(False);
  Result := WriteInPlace(Volume, Offset, ByteCount, Buffer);
  if not Result or (Journal = nil) or (Journal^.BlockCount = 0) or (ByteCount = 0) then
    Exit;
  Block := Offset div Journal^.Format.BlockSize;
  LastBlock := (Offset + ByteCount - 1) div Journal^.Format.BlockSize;
  while Block <= LastBlock do
  begin
    Logged := FindLoggedBlock(Journal, Block);
    if Logged <> nil then
      PatchLoggedBlock(Journal, Logged, Offset, ByteCount, Buffer);
    Inc(Block);
  end;
end;

function JournalNoteFreedBlock(Journal: PExtJournal; Block: QWord): Boolean;
begin
  if not InTransaction(Journal) then
    Exit(True);
  if (IsInLog(Journal, Block) or (FindLoggedBlock(Journal, Block) <> nil)) and not IsRevoked(Journal, Block) then
  begin
    { A full revoke table commits first; the free itself is then part of
      the next transaction. }
    if (Journal^.RevokedCount = Journal^.MaximumRevoked) and (CommitTransaction(Journal) <> StatusSuccess) then
      Exit(False);
    NoteChange(Journal);
    Journal^.Revoked[Journal^.RevokedCount] := Block;
    Inc(Journal^.RevokedCount);
  end;
  NoteChange(Journal);
  Result := AddFreedBlocks(Journal^.Freed, Block, 1);
end;

end.
