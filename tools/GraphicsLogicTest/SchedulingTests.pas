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
  Fence order and timeline points (Graphics.TimelinePoints), the
  scheduler's choice (Graphics.SchedulerQueues) and the handle tables
  (Graphics.HandleTables), with pretend fences and jobs: a fence is a
  Boolean saying whether it signalled, a job a record saying whether its
  dependencies did.
}
unit SchedulingTests;

{$mode objfpc}

interface

procedure RunFenceAndTimelineTests;
procedure RunSchedulerTests;
procedure RunHandleTableTests;

implementation

uses
  SysUtils,
  GraphicsTestSupport,
  Graphics.TimelinePoints,
  Graphics.SchedulerQueues,
  Graphics.HandleTables;

{ --- Fences and timelines ---------------------------------------------------------- }

type
  PTestFence = ^Boolean;

function TestFenceSignaled(Fence: Pointer): Boolean;
begin
  Result := PTestFence(Fence)^;
end;

procedure RunFenceAndTimelineTests;
var
  Timeline: TTimeline;
  Points: array[0..4] of TTimelinePoint;
  Fences: array[0..4] of Boolean;
  Signaled: Boolean;
  Found: PTimelinePoint;
  Pruned: PTimelinePoint;
  Count: Integer;
  Index: Integer;
begin
  Check(SequenceIsLater(2, 1), '2 after 1');
  Check(not SequenceIsLater(1, 2), '1 not after 2');
  Check(not SequenceIsLater(5, 5), 'a number not after itself');
  Check(SequenceIsLater32(3, $FFFFFFFE), '3 after FFFFFFFEh across the wrap');
  Check(not SequenceIsLater32($FFFFFFFE, 3), 'FFFFFFFEh before 3 across the wrap');

  InitializeTimeline(Timeline);
  FillChar(Fences, SizeOf(Fences), 0);
  for Index := 0 to 4 do
  begin
    Points[Index].Fence := @Fences[Index];
    Points[Index].Value := (Index + 1) * 10;
  end;
  Check(AddTimelinePoint(Timeline, @Points[0]), 'point 10 added');
  Check(AddTimelinePoint(Timeline, @Points[1]), 'point 20 added');
  Check(AddTimelinePoint(Timeline, @Points[2]), 'point 30 added');
  Points[3].Value := 25;
  Check(not AddTimelinePoint(Timeline, @Points[3]), 'point 25 refused after 30');
  Points[3].Value := 40;
  Check(AddTimelinePoint(Timeline, @Points[3]), 'point 40 added');
  CheckNumber(LastSubmittedPoint(Timeline), 40, 'the last point submitted');
  CheckNumber(LastSignaledPoint(Timeline, @TestFenceSignaled), 0, 'nothing signalled yet');
  Fences[1] := True;
  CheckNumber(LastSignaledPoint(Timeline, @TestFenceSignaled), 0, '20 signalled before 10 counts for nothing');
  Fences[0] := True;
  CheckNumber(LastSignaledPoint(Timeline, @TestFenceSignaled), 20, '10 and 20 signalled');
  Found := FindTimelinePoint(Timeline, 15, @TestFenceSignaled, Signaled);
  Check(Signaled and (Found = nil), 'waiting for 15 is done');
  Found := FindTimelinePoint(Timeline, 25, @TestFenceSignaled, Signaled);
  Check(not Signaled and (Found = @Points[2]), 'waiting for 25 waits for point 30');
  Found := FindTimelinePoint(Timeline, 45, @TestFenceSignaled, Signaled);
  Check(not Signaled and (Found = nil), 'point 45 not submitted yet');
  Pruned := PruneTimeline(Timeline, @TestFenceSignaled);
  Count := 0;
  while Pruned <> nil do
  begin
    Inc(Count);
    Pruned := Pruned^.Next;
  end;
  CheckNumber(Count, 2, 'signalled points pruned');
  CheckNumber(Timeline.SignaledValue, 20, 'the value they leave');
  CheckNumber(LastSignaledPoint(Timeline, @TestFenceSignaled), 20, 'the last signalled point after pruning');
  Points[4].Value := 20;
  Check(not AddTimelinePoint(Timeline, @Points[4]), 'a point at the signalled value refused');
  Fences[2] := True;
  Fences[3] := True;
  PruneTimeline(Timeline, @TestFenceSignaled);
  Check((Timeline.First = nil) and (Timeline.Last = nil), 'every point pruned');
  CheckNumber(LastSignaledPoint(Timeline, @TestFenceSignaled), 40, 'signalled up to 40');
end;

{ --- The scheduler ---------------------------------------------------------------- }

type
  PTestJob = ^TTestJob;
  TTestJob = record
    Link: TSchedulerJobLink;
    Name: Char;
    Ready: Boolean;
  end;

function TestJobReady(Job: Pointer; Context: Pointer): Boolean;
begin
  Result := PTestJob(Job)^.Ready;
end;

procedure MakeJob(out Job: TTestJob; Name: Char; Ready: Boolean);
begin
  FillChar(Job, SizeOf(Job), 0);
  Job.Name := Name;
  Job.Ready := Ready;
  Job.Link.Job := @Job;
end;

{ The names of the jobs chosen, until none is. }
function RunAll(var Queues: TSchedulerQueues): string;
var
  Link: PSchedulerJobLink;
  Entity: PSchedulerEntity;
begin
  Result := '';
  while True do
  begin
    Link := SelectSchedulerJob(Queues, @TestJobReady, nil, Entity);
    if Link = nil then
      Break;
    Result := Result + PTestJob(Link^.Job)^.Name;
    NoteSchedulerJobDone(Queues);
  end;
end;

procedure RunSchedulerTests;
var
  Queues: TSchedulerQueues;
  First: TSchedulerEntity;
  Second: TSchedulerEntity;
  Urgent: TSchedulerEntity;
  Jobs: array[0..7] of TTestJob;
  Link: PSchedulerJobLink;
  Entity: PSchedulerEntity;
begin
  InitializeSchedulerQueues(Queues, 4);
  InitializeSchedulerEntity(First, nil, SchedulerPriorityNormal);
  InitializeSchedulerEntity(Second, nil, SchedulerPriorityNormal);
  InitializeSchedulerEntity(Urgent, nil, SchedulerPriorityHigh);
  AddSchedulerEntity(Queues, @First);
  AddSchedulerEntity(Queues, @Second);
  AddSchedulerEntity(Queues, @Urgent);
  MakeJob(Jobs[0], 'a', True);
  MakeJob(Jobs[1], 'b', True);
  MakeJob(Jobs[2], 'c', True);
  MakeJob(Jobs[3], 'x', True);
  MakeJob(Jobs[4], 'y', True);
  MakeJob(Jobs[5], 'U', True);
  PushSchedulerJob(@First, @Jobs[0].Link);
  PushSchedulerJob(@First, @Jobs[1].Link);
  PushSchedulerJob(@First, @Jobs[2].Link);
  PushSchedulerJob(@Second, @Jobs[3].Link);
  PushSchedulerJob(@Second, @Jobs[4].Link);
  PushSchedulerJob(@Urgent, @Jobs[5].Link);
  Check(RunAll(Queues) = 'Uaxbyc', 'high priority first, then round robin');

  { A job whose dependencies have not signalled holds back its entity
    only. }
  MakeJob(Jobs[0], 'a', False);
  MakeJob(Jobs[1], 'b', True);
  MakeJob(Jobs[3], 'x', True);
  PushSchedulerJob(@First, @Jobs[0].Link);
  PushSchedulerJob(@First, @Jobs[1].Link);
  PushSchedulerJob(@Second, @Jobs[3].Link);
  Check(RunAll(Queues) = 'x', 'only the other entity''s job while a dependency waits');
  Jobs[0].Ready := True;
  Check(RunAll(Queues) = 'ab', 'in order once it is ready');

  { The queue depth: no more than four on the hardware at once. }
  MakeJob(Jobs[0], '1', True);
  MakeJob(Jobs[1], '2', True);
  MakeJob(Jobs[2], '3', True);
  MakeJob(Jobs[3], '4', True);
  MakeJob(Jobs[4], '5', True);
  PushSchedulerJob(@First, @Jobs[0].Link);
  PushSchedulerJob(@First, @Jobs[1].Link);
  PushSchedulerJob(@First, @Jobs[2].Link);
  PushSchedulerJob(@First, @Jobs[3].Link);
  PushSchedulerJob(@First, @Jobs[4].Link);
  CheckNumber(QWord(SelectSchedulerJob(Queues, @TestJobReady, nil, Entity) <> nil) +
    QWord(SelectSchedulerJob(Queues, @TestJobReady, nil, Entity) <> nil) +
    QWord(SelectSchedulerJob(Queues, @TestJobReady, nil, Entity) <> nil) +
    QWord(SelectSchedulerJob(Queues, @TestJobReady, nil, Entity) <> nil), 4, 'jobs given to the hardware');
  Check(SelectSchedulerJob(Queues, @TestJobReady, nil, Entity) = nil, 'none past the queue depth');
  NoteSchedulerJobDone(Queues);
  Link := SelectSchedulerJob(Queues, @TestJobReady, nil, Entity);
  Check((Link <> nil) and (PTestJob(Link^.Job)^.Name = '5') and (Entity = @First), 'the fifth once one finished');
  NoteSchedulerJobDone(Queues);
  NoteSchedulerJobDone(Queues);
  NoteSchedulerJobDone(Queues);
  NoteSchedulerJobDone(Queues);
  CheckNumber(Queues.InFlight, 0, 'nothing in flight');

  { A stopped (guilty) entity is passed over; a removed one is gone. }
  MakeJob(Jobs[0], 'g', True);
  MakeJob(Jobs[1], 'h', True);
  PushSchedulerJob(@First, @Jobs[0].Link);
  PushSchedulerJob(@Second, @Jobs[1].Link);
  First.Stopped := True;
  Check(RunAll(Queues) = 'h', 'a stopped entity''s job not chosen');
  Link := TakeEntityJobs(@First);
  Check((Link = @Jobs[0].Link) and (First.FirstJob = nil), 'its jobs taken off');
  RemoveSchedulerEntity(Queues, @First);
  RemoveSchedulerEntity(Queues, @Second);
  RemoveSchedulerEntity(Queues, @Urgent);
  Check(Queues.RunQueues[SchedulerPriorityNormal].First = nil, 'run queue empty');
end;

{ --- Handle tables ------------------------------------------------------------- }

function AllocateChunk(Bytes: QWord): Pointer;
begin
  Result := GetMem(Bytes);
end;

procedure FreeChunk(Block: Pointer);
begin
  FreeMem(Block);
end;

var
  Visited: Integer;

procedure CountVisit(Handle: LongWord; Value: Pointer; Context: Pointer);
begin
  Inc(Visited);
end;

procedure RunHandleTableTests;
var
  Table: THandleTable;
  Values: array[0..999] of Integer;
  Handles: array[0..999] of LongWord;
  Index: Integer;
  Mismatch: Boolean;
begin
  InitializeHandleTable(Table, @AllocateChunk, @FreeChunk);
  for Index := 0 to High(Values) do
    Handles[Index] := InsertGraphicsHandle(Table, @Values[Index]);
  CheckNumber(Handles[0], 1, 'the first handle');
  CheckNumber(Handles[999], 1000, 'the thousandth handle');
  Mismatch := False;
  for Index := 0 to High(Values) do
    if LookupGraphicsHandle(Table, Handles[Index]) <> @Values[Index] then
      Mismatch := True;
  Check(not Mismatch, 'every handle names its value');
  Check(RemoveGraphicsHandle(Table, 300) = @Values[299], 'handle 300 removed');
  Check(RemoveGraphicsHandle(Table, 300) = nil, 'handle 300 removed twice');
  Check(LookupGraphicsHandle(Table, 300) = nil, 'handle 300 names nothing');
  RemoveGraphicsHandle(Table, 7);
  CheckNumber(InsertGraphicsHandle(Table, @Values[6]), 7, 'the lowest free handle again');
  CheckNumber(InsertGraphicsHandle(Table, @Values[299]), 300, 'then the next free one');
  CheckNumber(InsertGraphicsHandle(Table, @Values[0]), 1001, 'then past the end');
  CheckNumber(FindGraphicsHandle(Table, @Values[499]), 500, 'a handle found by its value');
  Check(not InsertGraphicsHandleAt(Table, 500, @Values[0]), 'a handle in use cannot be taken');
  Check(LookupGraphicsHandle(Table, 0) = nil, 'handle 0 names nothing');
  Check(LookupGraphicsHandle(Table, 70000) = nil, 'a handle past the table names nothing');
  Visited := 0;
  EmptyHandleTable(Table, @CountVisit, nil);
  CheckNumber(Visited, 1001, 'handles visited when the table is emptied');
  CheckNumber(Table.Count, 0, 'an empty table');
end;

end.
