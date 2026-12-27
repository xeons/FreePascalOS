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
  Sync objects (docs/Graphics.md, "Fences, timelines and sync objects";
  drm_syncobj in Linux): containers of fences with handles in files.

  Used as a binary object it holds one fence (or none): a submission
  puts its fence in, SYNCOBJ_SIGNAL a signalled one, SYNCOBJ_RESET takes
  it out. Used as a timeline it holds points in rising order
  (Graphics.TimelinePoints), each a fence; its binary fence is then its
  last point's. Whoever waits for a fence to be put in (WAIT_FOR_SUBMIT)
  registers a waiter and is woken on every change.

  A sync object's lock is a spin lock (waiters are woken at up to
  dispatch level); fences are referenced by the object and by whoever
  takes one out.
}
unit Graphics.SyncObjects;

{$mode objfpc}

interface

uses
  Kernel.SpinLock,
  Kernel.Events,
  Graphics.TimelinePoints,
  Graphics.Fences,
  Graphics.Types;

type
  PSyncObjectWaiter = ^TSyncObjectWaiter;
  TSyncObjectWaiter = record
    Next: PSyncObjectWaiter;
    Changed: PEvent;
  end;

  PGraphicsSyncObject = ^TGraphicsSyncObject;
  TGraphicsSyncObject = record
    References: Int64;
    Lock: TSpinLock;
    { The binary fence (referenced); nil: none. }
    Fence: PGraphicsFence;
    { The points, when used as a timeline; each point's fence referenced. }
    Timeline: TTimeline;
    Waiters: PSyncObjectWaiter;
  end;

function CreateSyncObject(Signaled: Boolean): PGraphicsSyncObject;
procedure ReferenceSyncObject(SyncObject: PGraphicsSyncObject);
procedure DereferenceSyncObject(SyncObject: PGraphicsSyncObject);

{ Puts Fence in (referenced again; nil: takes the fence out). }
procedure ReplaceSyncObjectFence(SyncObject: PGraphicsSyncObject; Fence: PGraphicsFence);
{ Adds Fence at Point of the timeline; False if Point is not above the
  last one or memory is short. }
function AddSyncObjectPoint(SyncObject: PGraphicsSyncObject; Point: QWord; Fence: PGraphicsFence): Boolean;
{ What waiting for Point (0: the binary fence) waits for: ErrorNone with
  Fence referenced (nil: nothing to wait for, it has signalled), or
  ErrorInvalidArgument if no fence is there yet (not submitted). }
function FindSyncObjectFence(SyncObject: PGraphicsSyncObject; Point: QWord; out Fence: PGraphicsFence): LongInt;
{ The last signalled point, and the last point added. }
function QuerySyncObjectPoint(SyncObject: PGraphicsSyncObject; LastSubmitted: Boolean): QWord;
procedure AddSyncObjectWaiter(SyncObject: PGraphicsSyncObject; Waiter: PSyncObjectWaiter);
procedure RemoveSyncObjectWaiter(SyncObject: PGraphicsSyncObject; Waiter: PSyncObjectWaiter);

{ Handles in files: a new one (taking a reference), the object a handle
  names (referenced), dropping one, and all of them. }
function CreateSyncObjectHandle(File_: PGraphicsFile; SyncObject: PGraphicsSyncObject): LongWord;
function LookupSyncObjectHandle(File_: PGraphicsFile; Handle: LongWord): PGraphicsSyncObject;
function DestroySyncObjectHandle(File_: PGraphicsFile; Handle: LongWord): Boolean;
procedure DestroyAllSyncObjectHandles(File_: PGraphicsFile);

implementation

uses
  Runtime.Atomic,
  Abi.SystemCalls,
  Kernel.PriorityLevel,
  Kernel.Mutex,
  Memory.KernelHeap,
  Graphics.HandleTables;

function CreateSyncObject(Signaled: Boolean): PGraphicsSyncObject;
begin
  Result := PGraphicsSyncObject(AllocateZeroedKernelMemory(SizeOf(TGraphicsSyncObject)));
  if Result = nil then
    Exit;
  Result^.References := 1;
  InitializeSpinLock(Result^.Lock);
  InitializeTimeline(Result^.Timeline);
  if Signaled then
  begin
    Result^.Fence := CreateSignaledFence;
    if Result^.Fence = nil then
    begin
      FreeKernelMemory(Result);
      Exit(nil);
    end;
  end;
end;

procedure ReferenceSyncObject(SyncObject: PGraphicsSyncObject);
begin
  if SyncObject <> nil then
    AtomicIncrement(SyncObject^.References);
end;

procedure FreePoints(Points: PTimelinePoint);
var
  Next: PTimelinePoint;
begin
  while Points <> nil do
  begin
    Next := Points^.Next;
    DereferenceFence(PGraphicsFence(Points^.Fence));
    FreeKernelMemory(Points);
    Points := Next;
  end;
end;

procedure DereferenceSyncObject(SyncObject: PGraphicsSyncObject);
begin
  if (SyncObject = nil) or (AtomicDecrement(SyncObject^.References) <> 0) then
    Exit;
  DereferenceFence(SyncObject^.Fence);
  FreePoints(TakeAllTimelinePoints(SyncObject^.Timeline));
  FreeKernelMemory(SyncObject);
end;

{ Wakes the waiters for a change; lock held. }
procedure WakeWaitersLocked(SyncObject: PGraphicsSyncObject);
var
  Waiter: PSyncObjectWaiter;
begin
  Waiter := SyncObject^.Waiters;
  while Waiter <> nil do
  begin
    SignalEvent(Waiter^.Changed^);
    Waiter := Waiter^.Next;
  end;
end;

procedure ReplaceSyncObjectFence(SyncObject: PGraphicsSyncObject; Fence: PGraphicsFence);
var
  PreviousLevel: TPriorityLevel;
  Old: PGraphicsFence;
begin
  ReferenceFence(Fence);
  PreviousLevel := AcquireSpinLock(SyncObject^.Lock);
  Old := SyncObject^.Fence;
  SyncObject^.Fence := Fence;
  if Fence <> nil then
    WakeWaitersLocked(SyncObject);
  ReleaseSpinLock(SyncObject^.Lock, PreviousLevel);
  DereferenceFence(Old);
end;

function FenceSignaledQuery(Fence: Pointer): Boolean;
begin
  Result := FenceIsSignaled(PGraphicsFence(Fence));
end;

function AddSyncObjectPoint(SyncObject: PGraphicsSyncObject; Point: QWord; Fence: PGraphicsFence): Boolean;
var
  Node: PTimelinePoint;
  PreviousLevel: TPriorityLevel;
  Pruned: PTimelinePoint;
  Old: PGraphicsFence;
begin
  Node := PTimelinePoint(AllocateZeroedKernelMemory(SizeOf(TTimelinePoint)));
  if Node = nil then
    Exit(False);
  if Fence = nil then
    Fence := CreateSignaledFence
  else
    ReferenceFence(Fence);
  if Fence = nil then
  begin
    FreeKernelMemory(Node);
    Exit(False);
  end;
  Node^.Value := Point;
  Node^.Fence := Fence;
  PreviousLevel := AcquireSpinLock(SyncObject^.Lock);
  Result := AddTimelinePoint(SyncObject^.Timeline, Node);
  Pruned := nil;
  Old := nil;
  if Result then
  begin
    { The binary fence is the last point's. }
    Old := SyncObject^.Fence;
    ReferenceFence(Fence);
    SyncObject^.Fence := Fence;
    Pruned := PruneTimeline(SyncObject^.Timeline, @FenceSignaledQuery);
    WakeWaitersLocked(SyncObject);
  end;
  ReleaseSpinLock(SyncObject^.Lock, PreviousLevel);
  DereferenceFence(Old);
  FreePoints(Pruned);
  if not Result then
  begin
    DereferenceFence(Fence);
    FreeKernelMemory(Node);
  end;
end;

function FindSyncObjectFence(SyncObject: PGraphicsSyncObject; Point: QWord; out Fence: PGraphicsFence): LongInt;
var
  PreviousLevel: TPriorityLevel;
  Found: PTimelinePoint;
  Signaled: Boolean;
begin
  Fence := nil;
  Result := ErrorNone;
  PreviousLevel := AcquireSpinLock(SyncObject^.Lock);
  if Point = 0 then
  begin
    Fence := SyncObject^.Fence;
    if Fence = nil then
      Result := ErrorInvalidArgument;
  end
  else
  begin
    Found := FindTimelinePoint(SyncObject^.Timeline, Point, @FenceSignaledQuery, Signaled);
    if Found <> nil then
      Fence := PGraphicsFence(Found^.Fence)
    else if not Signaled then
      Result := ErrorInvalidArgument;
  end;
  ReferenceFence(Fence);
  ReleaseSpinLock(SyncObject^.Lock, PreviousLevel);
end;

function QuerySyncObjectPoint(SyncObject: PGraphicsSyncObject; LastSubmitted: Boolean): QWord;
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(SyncObject^.Lock);
  if LastSubmitted then
    Result := LastSubmittedPoint(SyncObject^.Timeline)
  else
    Result := LastSignaledPoint(SyncObject^.Timeline, @FenceSignaledQuery);
  ReleaseSpinLock(SyncObject^.Lock, PreviousLevel);
end;

procedure AddSyncObjectWaiter(SyncObject: PGraphicsSyncObject; Waiter: PSyncObjectWaiter);
var
  PreviousLevel: TPriorityLevel;
begin
  PreviousLevel := AcquireSpinLock(SyncObject^.Lock);
  Waiter^.Next := SyncObject^.Waiters;
  SyncObject^.Waiters := Waiter;
  ReleaseSpinLock(SyncObject^.Lock, PreviousLevel);
end;

procedure RemoveSyncObjectWaiter(SyncObject: PGraphicsSyncObject; Waiter: PSyncObjectWaiter);
var
  PreviousLevel: TPriorityLevel;
  Link: ^PSyncObjectWaiter;
begin
  PreviousLevel := AcquireSpinLock(SyncObject^.Lock);
  Link := @SyncObject^.Waiters;
  while (Link^ <> nil) and (Link^ <> Waiter) do
    Link := @Link^^.Next;
  if Link^ = Waiter then
    Link^ := Waiter^.Next;
  ReleaseSpinLock(SyncObject^.Lock, PreviousLevel);
end;

{ --- Handles -------------------------------------------------------------------- }

function CreateSyncObjectHandle(File_: PGraphicsFile; SyncObject: PGraphicsSyncObject): LongWord;
begin
  AcquireMutex(File_^.Lock);
  Result := InsertGraphicsHandle(File_^.SyncObjects, SyncObject);
  if Result <> 0 then
    ReferenceSyncObject(SyncObject);
  ReleaseMutex(File_^.Lock);
end;

function LookupSyncObjectHandle(File_: PGraphicsFile; Handle: LongWord): PGraphicsSyncObject;
begin
  AcquireMutex(File_^.Lock);
  Result := PGraphicsSyncObject(LookupGraphicsHandle(File_^.SyncObjects, Handle));
  ReferenceSyncObject(Result);
  ReleaseMutex(File_^.Lock);
end;

function DestroySyncObjectHandle(File_: PGraphicsFile; Handle: LongWord): Boolean;
var
  SyncObject: PGraphicsSyncObject;
begin
  AcquireMutex(File_^.Lock);
  SyncObject := PGraphicsSyncObject(RemoveGraphicsHandle(File_^.SyncObjects, Handle));
  ReleaseMutex(File_^.Lock);
  Result := SyncObject <> nil;
  DereferenceSyncObject(SyncObject);
end;

procedure DropSyncObject(Handle: LongWord; Value: Pointer; Context: Pointer);
begin
  DereferenceSyncObject(PGraphicsSyncObject(Value));
end;

procedure DestroyAllSyncObjectHandles(File_: PGraphicsFile);
begin
  AcquireMutex(File_^.Lock);
  EmptyHandleTable(File_^.SyncObjects, @DropSyncObject, nil);
  ReleaseMutex(File_^.Lock);
end;

end.
