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
  The running transaction of an ext3/ext4 journal: its tables (the
  copies of the metadata blocks it changed, found again through a hash
  table, its revoke records and the blocks it freed), set up with the
  journal, emptied when it commits or fails.
}
unit FileSystem.Ext.RunningTransaction;

{$mode objfpc}
{$pointermath on}

interface

uses
  FileSystem.Ext.JournalLog;

{ Prepares Journal (its format, runs, geometry, Superblock and Sequence
  filled in by the caller) for transactions; False if memory is short. }
function StartJournal(Journal: PExtJournal): Boolean;
procedure FreeJournal(Journal: PExtJournal);
{ Forgets the running transaction (committed, or failed). }
procedure DropTransaction(Journal: PExtJournal);

{ The running transaction holds changes. }
function HasRunningTransaction(Journal: PExtJournal): Boolean;
{ Before each change: the first one starts the transaction's age. }
procedure NoteChange(Journal: PExtJournal);

{ The transaction's copy of Block, nil if it has none. }
function FindLoggedBlock(Journal: PExtJournal; Block: QWord): PLoggedBlock;
{ Enters Journal^.Blocks[Index] in the lookup table. }
procedure IndexLoggedBlock(Journal: PExtJournal; Index: LongWord);
{ Block (metadata) is changed in the running transaction. }
function TransactionHoldsBlock(Journal: PExtJournal; Block: QWord): Boolean;
{ Block was freed in the running transaction: it may not be used again
  before that commits. Journal may be nil. }
function BlockIsFreedUncommitted(Journal: PExtJournal; Block: QWord): Boolean;

{ The revoke records of the running transaction. }
function IsRevoked(Journal: PExtJournal; Block: QWord): Boolean;
procedure CancelRevoke(Journal: PExtJournal; Block: QWord);

implementation

uses
  Runtime.Memory,
  Memory.KernelHeap,
  Kernel.Clock,
  FileSystem.Ext.FreedBlocks,
  FileSystem.Discards;

const
  { The log space used (journals can be much larger; the rest stays
    unused, which only means resetting the log more often). }
  MaximumUsedLogBlocks = 8192;
  MaximumTransactionBlocks = 2048;
  MinimumTransactionBlocks = 16;

{ --- Setting up ------------------------------------------------------- }

function StartJournal(Journal: PExtJournal): Boolean;
var
  LogBlocks: QWord;
begin
  LogBlocks := Journal^.LogLimit - Journal^.FirstLogBlock;
  if LogBlocks > MaximumUsedLogBlocks then
    LogBlocks := MaximumUsedLogBlocks;
  Journal^.LogEnd := Journal^.FirstLogBlock + LogBlocks;
  Journal^.Head := Journal^.FirstLogBlock;
  Journal^.LogStartSequence := Journal^.Sequence;

  { A quarter of the log, so that a transaction (with its descriptor,
    revoke and commit blocks) always fits in a freshly reset log. }
  Journal^.MaximumBlocks := LongWord(LogBlocks div 4);
  if Journal^.MaximumBlocks > MaximumTransactionBlocks then
    Journal^.MaximumBlocks := MaximumTransactionBlocks;
  Journal^.MaximumRevoked := Journal^.MaximumBlocks;

  Journal^.LoggedSetCapacity := 1;
  while Journal^.LoggedSetCapacity < 2 * LogBlocks do
    Journal^.LoggedSetCapacity := Journal^.LoggedSetCapacity * 2;
  Journal^.BlockIndexCapacity := 1;
  while Journal^.BlockIndexCapacity < 2 * Journal^.MaximumBlocks do
    Journal^.BlockIndexCapacity := Journal^.BlockIndexCapacity * 2;

  Journal^.Blocks := PLoggedBlock(AllocateZeroedKernelMemory(Journal^.MaximumBlocks * SizeOf(TLoggedBlock)));
  Journal^.Revoked := PQWord(AllocateZeroedKernelMemory(Journal^.MaximumRevoked * SizeOf(QWord)));
  Journal^.LoggedSet := PQWord(AllocateZeroedKernelMemory(Journal^.LoggedSetCapacity * SizeOf(QWord)));
  Journal^.BlockIndex := PLongWord(AllocateZeroedKernelMemory(Journal^.BlockIndexCapacity * SizeOf(LongWord)));
  Result := (Journal^.MaximumBlocks >= MinimumTransactionBlocks) and (Journal^.Blocks <> nil) and
    (Journal^.Revoked <> nil) and (Journal^.LoggedSet <> nil) and (Journal^.BlockIndex <> nil);
end;

procedure DropTransaction(Journal: PExtJournal);
var
  Index: LongWord;
begin
  for Index := 1 to Journal^.BlockCount do
    FreeKernelMemory(Journal^.Blocks[Index - 1].Data);
  if (Journal^.BlockCount > 0) and (Journal^.BlockIndex <> nil) then
    FillMemory(Journal^.BlockIndex, Journal^.BlockIndexCapacity * SizeOf(LongWord), 0);
  Journal^.BlockCount := 0;
  Journal^.RevokedCount := 0;
  Journal^.LastFound := 0;
  ClearFreedBlocks(Journal^.Freed);
  { Released already if it committed; otherwise its frees did not happen. }
  if Journal^.Volume <> nil then
    DropUncommittedDiscards(Journal^.Volume);
end;

procedure FreeJournal(Journal: PExtJournal);
begin
  if Journal = nil then
    Exit;
  if Journal^.Blocks <> nil then
    DropTransaction(Journal);
  FreeKernelMemory(Journal^.Blocks);
  FreeKernelMemory(Journal^.Revoked);
  FreeKernelMemory(Journal^.LoggedSet);
  FreeKernelMemory(Journal^.BlockIndex);
  ReleaseFreedBlocks(Journal^.Freed);
  FreeKernelMemory(Journal^.Runs);
  FreeKernelMemory(Journal);
end;


function HasRunningTransaction(Journal: PExtJournal): Boolean;
begin
  Result := (Journal <> nil) and
    ((Journal^.BlockCount > 0) or (Journal^.RevokedCount > 0) or (Journal^.Freed.Count > 0));
end;

{ The transaction's first change: its age counts from here. }
procedure NoteChange(Journal: PExtJournal);
begin
  if not HasRunningTransaction(Journal) then
    Journal^.StartedTicks := ClockTickCount;
end;

{ --- Looking blocks up --------------------------------------------------- }

{$push}{$Q-} { the hash multiplies modulo 2^64 }
function BlockIndexSlot(Journal: PExtJournal; Block: QWord): LongWord;
begin
  Result := LongWord((Block * QWord($9E3779B97F4A7C15)) shr 40) and (Journal^.BlockIndexCapacity - 1);
end;
{$pop}

function FindLoggedBlock(Journal: PExtJournal; Block: QWord): PLoggedBlock;
var
  Slot: LongWord;
  Index: LongWord;
begin
  if Journal^.BlockCount = 0 then
    Exit(nil);
  if (Journal^.LastFound < Journal^.BlockCount) and
     (Journal^.Blocks[Journal^.LastFound].Block = Block) then
    Exit(@Journal^.Blocks[Journal^.LastFound]);
  Slot := BlockIndexSlot(Journal, Block);
  while Journal^.BlockIndex[Slot] <> 0 do
  begin
    Index := Journal^.BlockIndex[Slot] - 1;
    if Journal^.Blocks[Index].Block = Block then
    begin
      Journal^.LastFound := Index;
      Exit(@Journal^.Blocks[Index]);
    end;
    Slot := (Slot + 1) and (Journal^.BlockIndexCapacity - 1);
  end;
  Result := nil;
end;

procedure IndexLoggedBlock(Journal: PExtJournal; Index: LongWord);
var
  Slot: LongWord;
begin
  Slot := BlockIndexSlot(Journal, Journal^.Blocks[Index].Block);
  while Journal^.BlockIndex[Slot] <> 0 do
    Slot := (Slot + 1) and (Journal^.BlockIndexCapacity - 1);
  Journal^.BlockIndex[Slot] := Index + 1;
end;

function TransactionHoldsBlock(Journal: PExtJournal; Block: QWord): Boolean;
begin
  Result := (Journal <> nil) and (FindLoggedBlock(Journal, Block) <> nil);
end;

function BlockIsFreedUncommitted(Journal: PExtJournal; Block: QWord): Boolean;
begin
  Result := (Journal <> nil) and FreedBlocksContain(Journal^.Freed, Block);
end;

procedure CancelRevoke(Journal: PExtJournal; Block: QWord);
var
  Index: LongWord;
begin
  Index := 0;
  while Index < Journal^.RevokedCount do
  begin
    if Journal^.Revoked[Index] = Block then
    begin
      Journal^.Revoked[Index] := Journal^.Revoked[Journal^.RevokedCount - 1];
      Dec(Journal^.RevokedCount);
      Exit;
    end;
    Inc(Index);
  end;
end;

function IsRevoked(Journal: PExtJournal; Block: QWord): Boolean;
var
  Index: LongWord;
begin
  for Index := 1 to Journal^.RevokedCount do
    if Journal^.Revoked[Index - 1] = Block then
      Exit(True);
  Result := False;
end;

end.
