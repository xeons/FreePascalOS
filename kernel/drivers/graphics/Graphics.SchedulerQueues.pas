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
  Which job a ring runs next (docs/Graphics.md, "The scheduler"; the
  choosing part of Linux's drm_sched, written for this kernel).

  An entity is one context's queue of jobs on one ring, run in the
  order they came. Entities sit in run queues by priority. The next job
  is the front job of an entity of the highest priority that has one
  ready (its dependencies signalled; IsReady tells), taking that
  priority's entities in turn (round robin from the one after the last
  chosen), and none while the ring already has QueueDepth jobs on the
  hardware. A job that is not ready holds back only its own entity.

  Entities and jobs are nodes the caller keeps (inside its context and
  job records). No locking: the scheduler's lock is the caller's. Pure
  logic, tested on the host (tools/GraphicsLogicTest).
}
unit Graphics.SchedulerQueues;

{$mode objfpc}

interface

type
  TSchedulerPriority = (SchedulerPriorityKernel, SchedulerPriorityHigh, SchedulerPriorityNormal,
    SchedulerPriorityLow);

  PSchedulerJobLink = ^TSchedulerJobLink;
  TSchedulerJobLink = record
    Next: PSchedulerJobLink;
    { The job this is part of. }
    Job: Pointer;
  end;

  PSchedulerEntity = ^TSchedulerEntity;
  TSchedulerEntity = record
    Priority: TSchedulerPriority;
    FirstJob: PSchedulerJobLink;
    LastJob: PSchedulerJobLink;
    JobCount: QWord;
    { In its run queue. }
    Previous: PSchedulerEntity;
    Next: PSchedulerEntity;
    Queued: Boolean;
    { A guilty context's entity: its jobs are never chosen. }
    Stopped: Boolean;
    { The context this is part of. }
    Owner: Pointer;
  end;

  TSchedulerRunQueue = record
    First: PSchedulerEntity;
    Last: PSchedulerEntity;
    { The entity chosen last (round robin goes on after it). }
    Current: PSchedulerEntity;
  end;

  TSchedulerQueues = record
    RunQueues: array[TSchedulerPriority] of TSchedulerRunQueue;
    { Jobs on the hardware, and how many it takes at once. }
    InFlight: LongWord;
    QueueDepth: LongWord;
  end;

  TJobReadyQuery = function(Job: Pointer; Context: Pointer): Boolean;

procedure InitializeSchedulerQueues(out Queues: TSchedulerQueues; QueueDepth: LongWord);
procedure InitializeSchedulerEntity(out Entity: TSchedulerEntity; Owner: Pointer; Priority: TSchedulerPriority);
procedure AddSchedulerEntity(var Queues: TSchedulerQueues; Entity: PSchedulerEntity);
{ Takes the entity out (its jobs stay on it: the caller frees them). }
procedure RemoveSchedulerEntity(var Queues: TSchedulerQueues; Entity: PSchedulerEntity);
{ Queues a job at the end of its entity. }
procedure PushSchedulerJob(Entity: PSchedulerEntity; Link: PSchedulerJobLink);
{ Takes the next job to run off its entity (counting it in flight) and
  says whose it was; nil if none may run now. }
function SelectSchedulerJob(var Queues: TSchedulerQueues; IsReady: TJobReadyQuery; Context: Pointer;
  out Entity: PSchedulerEntity): PSchedulerJobLink;
{ A job left the hardware. }
procedure NoteSchedulerJobDone(var Queues: TSchedulerQueues);
{ Takes every job off an entity (it is being destroyed, or was found
  guilty); returns them as a list by Next. }
function TakeEntityJobs(Entity: PSchedulerEntity): PSchedulerJobLink;

implementation

uses
  Runtime.Memory;

procedure InitializeSchedulerQueues(out Queues: TSchedulerQueues; QueueDepth: LongWord);
begin
  ZeroMemory(@Queues, SizeOf(Queues));
  if QueueDepth = 0 then
    QueueDepth := 1;
  Queues.QueueDepth := QueueDepth;
end;

procedure InitializeSchedulerEntity(out Entity: TSchedulerEntity; Owner: Pointer; Priority: TSchedulerPriority);
begin
  ZeroMemory(@Entity, SizeOf(Entity));
  Entity.Owner := Owner;
  Entity.Priority := Priority;
end;

procedure AddSchedulerEntity(var Queues: TSchedulerQueues; Entity: PSchedulerEntity);
var
  RunQueue: ^TSchedulerRunQueue;
begin
  if Entity^.Queued then
    Exit;
  RunQueue := @Queues.RunQueues[Entity^.Priority];
  Entity^.Next := nil;
  Entity^.Previous := RunQueue^.Last;
  if RunQueue^.Last = nil then
    RunQueue^.First := Entity
  else
    RunQueue^.Last^.Next := Entity;
  RunQueue^.Last := Entity;
  Entity^.Queued := True;
end;

procedure RemoveSchedulerEntity(var Queues: TSchedulerQueues; Entity: PSchedulerEntity);
var
  RunQueue: ^TSchedulerRunQueue;
begin
  if not Entity^.Queued then
    Exit;
  RunQueue := @Queues.RunQueues[Entity^.Priority];
  if RunQueue^.Current = Entity then
    RunQueue^.Current := Entity^.Previous;
  if Entity^.Previous = nil then
    RunQueue^.First := Entity^.Next
  else
    Entity^.Previous^.Next := Entity^.Next;
  if Entity^.Next = nil then
    RunQueue^.Last := Entity^.Previous
  else
    Entity^.Next^.Previous := Entity^.Previous;
  Entity^.Previous := nil;
  Entity^.Next := nil;
  Entity^.Queued := False;
end;

procedure PushSchedulerJob(Entity: PSchedulerEntity; Link: PSchedulerJobLink);
begin
  Link^.Next := nil;
  if Entity^.LastJob = nil then
    Entity^.FirstJob := Link
  else
    Entity^.LastJob^.Next := Link;
  Entity^.LastJob := Link;
  Inc(Entity^.JobCount);
end;

function PopFrontJob(Entity: PSchedulerEntity): PSchedulerJobLink;
begin
  Result := Entity^.FirstJob;
  Entity^.FirstJob := Result^.Next;
  if Entity^.FirstJob = nil then
    Entity^.LastJob := nil;
  Result^.Next := nil;
  Dec(Entity^.JobCount);
end;

function SelectSchedulerJob(var Queues: TSchedulerQueues; IsReady: TJobReadyQuery; Context: Pointer;
  out Entity: PSchedulerEntity): PSchedulerJobLink;
var
  Priority: TSchedulerPriority;
  RunQueue: ^TSchedulerRunQueue;
  Candidate: PSchedulerEntity;
  Start: PSchedulerEntity;
begin
  Result := nil;
  Entity := nil;
  if Queues.InFlight >= Queues.QueueDepth then
    Exit;
  for Priority := Low(TSchedulerPriority) to High(TSchedulerPriority) do
  begin
    RunQueue := @Queues.RunQueues[Priority];
    if RunQueue^.First = nil then
      Continue;
    { From the entity after the one chosen last, around once. }
    if (RunQueue^.Current = nil) or (RunQueue^.Current^.Next = nil) then
      Start := RunQueue^.First
    else
      Start := RunQueue^.Current^.Next;
    Candidate := Start;
    repeat
      if not Candidate^.Stopped and (Candidate^.FirstJob <> nil) and
         IsReady(Candidate^.FirstJob^.Job, Context) then
      begin
        RunQueue^.Current := Candidate;
        Entity := Candidate;
        Result := PopFrontJob(Candidate);
        Inc(Queues.InFlight);
        Exit;
      end;
      Candidate := Candidate^.Next;
      if Candidate = nil then
        Candidate := RunQueue^.First;
    until Candidate = Start;
  end;
end;

procedure NoteSchedulerJobDone(var Queues: TSchedulerQueues);
begin
  if Queues.InFlight > 0 then
    Dec(Queues.InFlight);
end;

function TakeEntityJobs(Entity: PSchedulerEntity): PSchedulerJobLink;
begin
  Result := Entity^.FirstJob;
  Entity^.FirstJob := nil;
  Entity^.LastJob := nil;
  Entity^.JobCount := 0;
end;

end.
