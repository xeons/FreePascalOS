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
  The commit timer of ext journals.

  A running transaction is committed at the end of a driver call once it
  is due (FileSystem.Ext.Transactions); on a volume nobody writes any
  more that end does not come. So every round of the block cache's
  writer (twice a second) goes over the journals being written and
  commits each transaction that is due.

  The volume's lock serializes the driver's calls; the round only tries
  to take it, and leaves a volume that is busy to the end of the call
  running on it. The list's own lock is taken first: unmounting (volume
  lock held) waits for it, never the other way round.
}
unit FileSystem.Ext.CommitTimer;

{$mode objfpc}

interface

uses
  FileSystem.Ext.JournalLog,
  FileSystem.Ext.Transactions;

procedure InitializeCommitTimer;
{ Puts the journal of a volume mounted writable on the list (once). }
procedure WatchJournal(Journal: PExtJournal);
{ Takes it off, before the journal is freed. }
procedure UnwatchJournal(Journal: PExtJournal);

implementation

uses
  FileSystem.Types,
  Kernel.Mutex,
  Io.BlockCache;

var
  WatchLock: TMutex;
  FirstWatched: PExtJournal;
  IsInitialized: Boolean;

{ Volume lock held. }
procedure CommitIfDue(Journal: PExtJournal);
var
  Volume: PVolume;
begin
  Volume := Journal^.Volume;
  if Volume^.IsGone or Volume^.IsReadOnly or (Journal^.Depth <> 0) or not JournalCommitIsDue(Journal) then
    Exit;
  CommitRunningTransaction(Journal);
  if Journal^.Halted then
    Volume^.IsReadOnly := True;
end;

procedure CommitDueTransactions;
var
  Journal: PExtJournal;
begin
  AcquireMutex(WatchLock);
  Journal := FirstWatched;
  while Journal <> nil do
  begin
    { Looked at without the volume lock first: most rounds find nothing. }
    if JournalCommitIsDue(Journal) and TryAcquireMutex(Journal^.Volume^.Lock) then
    begin
      CommitIfDue(Journal);
      ReleaseMutex(Journal^.Volume^.Lock);
    end;
    Journal := Journal^.NextWatched;
  end;
  ReleaseMutex(WatchLock);
end;

procedure InitializeCommitTimer;
begin
  if IsInitialized then
    Exit;
  InitializeMutex(WatchLock);
  FirstWatched := nil;
  IsInitialized := True;
  RegisterCacheWriterTask(@CommitDueTransactions);
end;

procedure WatchJournal(Journal: PExtJournal);
begin
  if (Journal = nil) or Journal^.IsWatched then
    Exit;
  AcquireMutex(WatchLock);
  Journal^.NextWatched := FirstWatched;
  FirstWatched := Journal;
  Journal^.IsWatched := True;
  ReleaseMutex(WatchLock);
end;

procedure UnwatchJournal(Journal: PExtJournal);
var
  Link: ^PExtJournal;
begin
  if (Journal = nil) or not Journal^.IsWatched then
    Exit;
  AcquireMutex(WatchLock);
  Link := @FirstWatched;
  while (Link^ <> nil) and (Link^ <> Journal) do
    Link := @Link^^.NextWatched;
  if Link^ = Journal then
    Link^ := Journal^.NextWatched;
  Journal^.IsWatched := False;
  Journal^.NextWatched := nil;
  ReleaseMutex(WatchLock);
end;

end.
