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
  The sync object ioctls (docs/Graphics.md, "Fences, timelines and sync
  objects"), as Linux's: CREATE, DESTROY, HANDLE_TO_FD and FD_TO_HANDLE
  (the object shared as a handle, or its fence as a sync file), WAIT and
  TIMELINE_WAIT (all or any; WAIT_FOR_SUBMIT waits for fences to be put
  in first, WAIT_AVAILABLE only for that; an absolute CLOCK_MONOTONIC
  time; ErrorTimerExpired - ETIME - when it passes), RESET, SIGNAL,
  TIMELINE_SIGNAL, QUERY and TRANSFER.
}
unit Graphics.SyncObjectIoctls;

{$mode objfpc}
{$pointermath on}

interface

uses
  Graphics.Types;

function SyncObjectIoctlTable: PGraphicsIoctl;
function SyncObjectIoctlCount: LongInt;

implementation

uses
  Abi.SystemCalls,
  Abi.Graphics,
  Runtime.Memory,
  Kernel.Events,
  Kernel.Threads,
  Kernel.Clock,
  Memory.KernelHeap,
  Io.Requester,
  Graphics.Fences,
  Graphics.SyncObjects,
  Graphics.Sharing;

const
  { The most handles one wait or array ioctl names. }
  MaximumSyncObjectCount = 256;
  AnyRecheckMilliseconds = 10;

function Supported(Device: PGraphicsDevice): Boolean;
begin
  Result := (Device^.Features and GraphicsFeatureSyncObjects) <> 0;
end;

function HandleCreate(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Create: ^TDrmSyncobjCreate;
  SyncObject: PGraphicsSyncObject;
begin
  Create := Data;
  if not Supported(Device) then
    Exit(ErrorUnsupported);
  if (Create^.Flags and not LongWord(DrmSyncobjCreateSignaled)) <> 0 then
    Exit(ErrorInvalidArgument);
  SyncObject := CreateSyncObject((Create^.Flags and DrmSyncobjCreateSignaled) <> 0);
  if SyncObject = nil then
    Exit(ErrorOutOfMemory);
  Create^.Handle := CreateSyncObjectHandle(File_, SyncObject);
  DereferenceSyncObject(SyncObject);
  if Create^.Handle = 0 then
    Exit(ErrorOutOfMemory);
  Result := ErrorNone;
end;

function HandleDestroy(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Destroy: ^TDrmSyncobjDestroy;
begin
  Destroy := Data;
  if DestroySyncObjectHandle(File_, Destroy^.Handle) then
    Result := ErrorNone
  else
    Result := ErrorInvalidArgument;
end;

function HandleToFd(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmSyncobjHandle;
  SyncObject: PGraphicsSyncObject;
  Fence: PGraphicsFence;
  Shared: Int64;
  Point: QWord;
begin
  Request := Data;
  SyncObject := LookupSyncObjectHandle(File_, Request^.Handle);
  if SyncObject = nil then
    Exit(ErrorNotFound);
  if (Request^.Flags and DrmSyncobjHandleToFdFlagsExportSyncFile) <> 0 then
  begin
    Point := 0;
    if (Request^.Flags and DrmSyncobjHandleToFdFlagsTimeline) <> 0 then
      Point := Request^.Point;
    Result := FindSyncObjectFence(SyncObject, Point, Fence);
    if Result = ErrorNone then
    begin
      Shared := ShareFence(Fence);
      DereferenceFence(Fence);
    end;
  end
  else
  begin
    Result := ErrorNone;
    Shared := ShareSyncObject(SyncObject);
  end;
  DereferenceSyncObject(SyncObject);
  if Result <> ErrorNone then
    Exit;
  if Shared < 0 then
    Exit(LongInt(-Shared));
  Request^.Fd := LongInt(Shared);
end;

function FdToHandle(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmSyncobjHandle;
  SyncObject: PGraphicsSyncObject;
  Fence: PGraphicsFence;
begin
  Request := Data;
  if (Request^.Flags and DrmSyncobjFdToHandleFlagsImportSyncFile) <> 0 then
  begin
    { The sync file's fence goes into an existing object. }
    Fence := ImportSyncFile(Request^.Fd);
    if Fence = nil then
      Exit(ErrorInvalidArgument);
    SyncObject := LookupSyncObjectHandle(File_, Request^.Handle);
    Result := ErrorNone;
    if SyncObject = nil then
      Result := ErrorNotFound
    else if (Request^.Flags and DrmSyncobjFdToHandleFlagsTimeline) <> 0 then
    begin
      if not AddSyncObjectPoint(SyncObject, Request^.Point, Fence) then
        Result := ErrorInvalidArgument;
    end
    else
      ReplaceSyncObjectFence(SyncObject, Fence);
    DereferenceSyncObject(SyncObject);
    DereferenceFence(Fence);
    Exit;
  end;
  SyncObject := ImportSharedSyncObject(Request^.Fd);
  if SyncObject = nil then
    Exit(ErrorInvalidArgument);
  Request^.Handle := CreateSyncObjectHandle(File_, SyncObject);
  DereferenceSyncObject(SyncObject);
  if Request^.Handle = 0 then
    Exit(ErrorOutOfMemory);
  Result := ErrorNone;
end;

{ --- Arrays of handles ------------------------------------------------------- }

type
  TSyncObjectArray = record
    Count: LongWord;
    Objects: ^PGraphicsSyncObject;
    Points: PQWord;
  end;

procedure FreeSyncObjectArray(var List: TSyncObjectArray);
var
  Index: LongWord;
begin
  if List.Objects <> nil then
  begin
    for Index := 1 to List.Count do
      DereferenceSyncObject(List.Objects[Index - 1]);
    FreeKernelMemory(List.Objects);
  end;
  if List.Points <> nil then
    FreeKernelMemory(List.Points);
  List.Objects := nil;
  List.Points := nil;
end;

{ The objects Count handles at HandlesAddress name (and their points at
  PointsAddress, when not 0), each referenced. }
function FetchSyncObjects(File_: PGraphicsFile; HandlesAddress, PointsAddress: QWord; Count: LongWord;
  out List: TSyncObjectArray): LongInt;
var
  Handles: PLongWord;
  Index: LongWord;
begin
  List.Count := 0;
  List.Objects := nil;
  List.Points := nil;
  if (Count = 0) or (Count > MaximumSyncObjectCount) then
    Exit(ErrorInvalidArgument);
  Handles := AllocateKernelMemory(QWord(Count) * SizeOf(LongWord));
  List.Objects := AllocateZeroedKernelMemory(QWord(Count) * SizeOf(Pointer));
  List.Points := AllocateZeroedKernelMemory(QWord(Count) * SizeOf(QWord));
  if (Handles = nil) or (List.Objects = nil) or (List.Points = nil) then
  begin
    if Handles <> nil then
      FreeKernelMemory(Handles);
    FreeSyncObjectArray(List);
    Exit(ErrorOutOfMemory);
  end;
  List.Count := Count;
  Result := CopyFromRequester(Handles, HandlesAddress, QWord(Count) * SizeOf(LongWord));
  if (Result = ErrorNone) and (PointsAddress <> 0) then
    Result := CopyFromRequester(List.Points, PointsAddress, QWord(Count) * SizeOf(QWord));
  if Result = ErrorNone then
    for Index := 0 to Count - 1 do
    begin
      List.Objects[Index] := LookupSyncObjectHandle(File_, Handles[Index]);
      if List.Objects[Index] = nil then
      begin
        Result := ErrorInvalidArgument;
        Break;
      end;
    end;
  FreeKernelMemory(Handles);
  if Result <> ErrorNone then
    FreeSyncObjectArray(List);
end;

{ --- Waiting -------------------------------------------------------------------- }

function DeadlineOf(TimeoutNanoseconds: Int64): QWord;
begin
  if TimeoutNanoseconds <= 0 then
    Exit(FenceDeadlineNow);
  if TimeoutNanoseconds = High(Int64) then
    Exit(FenceDeadlineNever);
  Result := QWord(TimeoutNanoseconds);
end;

{ Whether a fence that is there has signalled (First: its index). }
function SignaledAmongPresent(Fences: PPointer; const List: TSyncObjectArray; out First: LongWord): Boolean;
var
  Index: LongWord;
begin
  for Index := 1 to List.Count do
    if (Fences[Index - 1] <> nil) and FenceIsSignaled(PGraphicsFence(Fences[Index - 1])) then
    begin
      First := Index - 1;
      Exit(True);
    end;
  First := 0;
  Result := False;
end;

{ Waits for the fences of List's points to be put in (WAIT_FOR_SUBMIT),
  then for them to signal (unless AvailableOnly). }
function WaitForSyncObjects(var List: TSyncObjectArray; Flags: LongWord; Deadline: QWord;
  out FirstSignaled: LongWord): LongInt;
var
  Fences: PPointer;
  Waiters: ^TSyncObjectWaiter;
  Changed: TEvent;
  Index: LongWord;
  Missing: Boolean;
  WaitAll: Boolean;
  AnySignaled: Boolean;
  Timeout: QWord;
  Now: QWord;
begin
  FirstSignaled := 0;
  AnySignaled := False;
  WaitAll := (Flags and DrmSyncobjWaitFlagsWaitAll) <> 0;
  Fences := AllocateZeroedKernelMemory(QWord(List.Count) * SizeOf(Pointer));
  Waiters := AllocateZeroedKernelMemory(QWord(List.Count) * SizeOf(TSyncObjectWaiter));
  if (Fences = nil) or (Waiters = nil) then
  begin
    if Fences <> nil then
      FreeKernelMemory(Fences);
    if Waiters <> nil then
      FreeKernelMemory(Waiters);
    Exit(ErrorOutOfMemory);
  end;
  InitializeEvent(Changed, EventKindSynchronization, False);
  for Index := 0 to List.Count - 1 do
  begin
    Waiters[Index].Changed := @Changed;
    AddSyncObjectWaiter(List.Objects[Index], @Waiters[Index]);
  end;
  Result := ErrorNone;
  { The fences, waiting for them to be put in. }
  while True do
  begin
    Missing := False;
    for Index := 0 to List.Count - 1 do
      if (Fences[Index] = nil) and
         (FindSyncObjectFence(List.Objects[Index], List.Points[Index], PGraphicsFence(Fences[Index])) <>
         ErrorNone) then
        Missing := True;
    if not Missing then
      Break;
    { Waiting for any: one that is there and signalled is enough. }
    if not WaitAll and SignaledAmongPresent(Fences, List, FirstSignaled) then
    begin
      AnySignaled := True;
      Break;
    end;
    if (Flags and (DrmSyncobjWaitFlagsWaitForSubmit or DrmSyncobjWaitFlagsWaitAvailable)) = 0 then
    begin
      Result := ErrorInvalidArgument;
      Break;
    end;
    Now := ClockNanoseconds;
    if (Deadline <> FenceDeadlineNever) and (Deadline <= Now) then
    begin
      Result := ErrorTimerExpired;
      Break;
    end;
    if Deadline = FenceDeadlineNever then
      Timeout := High(QWord)
    else
      Timeout := (Deadline - Now + 999999) div 1000000;
    { Waiting for any: a fence that is there may signal meanwhile, which
      no change of the objects tells; look again now and then. }
    if not WaitAll and (Timeout > AnyRecheckMilliseconds) then
      Timeout := AnyRecheckMilliseconds;
    if WaitForEventWithOptions(Changed, Timeout, True) = WaitAlerted then
    begin
      Result := ErrorInterrupted;
      Break;
    end;
  end;
  for Index := 0 to List.Count - 1 do
    RemoveSyncObjectWaiter(List.Objects[Index], @Waiters[Index]);
  if (Result = ErrorNone) and not AnySignaled and ((Flags and DrmSyncobjWaitFlagsWaitAvailable) = 0) then
  begin
    Result := WaitForFences(Fences, List.Count, WaitAll, Deadline, True, FirstSignaled);
    if Result = ErrorTimedOut then
      Result := ErrorTimerExpired;
  end;
  for Index := 0 to List.Count - 1 do
    DereferenceFence(PGraphicsFence(Fences[Index]));
  FreeKernelMemory(Fences);
  FreeKernelMemory(Waiters);
end;

function HandleWait(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Wait: ^TDrmSyncobjWait;
  List: TSyncObjectArray;
begin
  Wait := Data;
  if (Wait^.Flags and not LongWord(DrmSyncobjWaitFlagsWaitAll or DrmSyncobjWaitFlagsWaitForSubmit or
     DrmSyncobjWaitFlagsWaitDeadline)) <> 0 then
    Exit(ErrorInvalidArgument);
  Result := FetchSyncObjects(File_, Wait^.Handles, 0, Wait^.CountHandles, List);
  if Result <> ErrorNone then
    Exit;
  Result := WaitForSyncObjects(List, Wait^.Flags, DeadlineOf(Wait^.TimeoutNsec), Wait^.FirstSignaled);
  FreeSyncObjectArray(List);
end;

function HandleTimelineWait(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Wait: ^TDrmSyncobjTimelineWait;
  List: TSyncObjectArray;
begin
  Wait := Data;
  if (Device^.Features and GraphicsFeatureTimelineSyncObjects) = 0 then
    Exit(ErrorUnsupported);
  Result := FetchSyncObjects(File_, Wait^.Handles, Wait^.Points, Wait^.CountHandles, List);
  if Result <> ErrorNone then
    Exit;
  Result := WaitForSyncObjects(List, Wait^.Flags, DeadlineOf(Wait^.TimeoutNsec), Wait^.FirstSignaled);
  FreeSyncObjectArray(List);
end;

{ --- Changing ------------------------------------------------------------------ }

{ Puts a signalled fence in. }
procedure SignalOne(SyncObject: PGraphicsSyncObject);
var
  Fence: PGraphicsFence;
begin
  Fence := CreateSignaledFence;
  if Fence = nil then
    Exit;
  ReplaceSyncObjectFence(SyncObject, Fence);
  DereferenceFence(Fence);
end;

function HandleReset(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmSyncobjArray;
  List: TSyncObjectArray;
  Index: LongWord;
begin
  Request := Data;
  Result := FetchSyncObjects(File_, Request^.Handles, 0, Request^.CountHandles, List);
  if Result <> ErrorNone then
    Exit;
  for Index := 0 to List.Count - 1 do
    ReplaceSyncObjectFence(List.Objects[Index], nil);
  FreeSyncObjectArray(List);
end;

function HandleSignal(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmSyncobjArray;
  List: TSyncObjectArray;
  Index: LongWord;
  Signaled: PGraphicsFence;
begin
  Request := Data;
  Result := FetchSyncObjects(File_, Request^.Handles, 0, Request^.CountHandles, List);
  if Result <> ErrorNone then
    Exit;
  Signaled := CreateSignaledFence;
  if Signaled = nil then
    Result := ErrorOutOfMemory
  else
    for Index := 0 to List.Count - 1 do
      ReplaceSyncObjectFence(List.Objects[Index], Signaled);
  DereferenceFence(Signaled);
  FreeSyncObjectArray(List);
end;

function HandleTimelineSignal(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmSyncobjTimelineArray;
  List: TSyncObjectArray;
  Index: LongWord;
begin
  Request := Data;
  if (Device^.Features and GraphicsFeatureTimelineSyncObjects) = 0 then
    Exit(ErrorUnsupported);
  Result := FetchSyncObjects(File_, Request^.Handles, Request^.Points, Request^.CountHandles, List);
  if Result <> ErrorNone then
    Exit;
  for Index := 0 to List.Count - 1 do
    if List.Points[Index] = 0 then
      SignalOne(List.Objects[Index])
    else if not AddSyncObjectPoint(List.Objects[Index], List.Points[Index], nil) then
      Result := ErrorInvalidArgument;
  FreeSyncObjectArray(List);
end;

function HandleQuery(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmSyncobjTimelineArray;
  List: TSyncObjectArray;
  Index: LongWord;
begin
  Request := Data;
  if (Device^.Features and GraphicsFeatureTimelineSyncObjects) = 0 then
    Exit(ErrorUnsupported);
  Result := FetchSyncObjects(File_, Request^.Handles, 0, Request^.CountHandles, List);
  if Result <> ErrorNone then
    Exit;
  for Index := 0 to List.Count - 1 do
    List.Points[Index] := QuerySyncObjectPoint(List.Objects[Index],
      (Request^.Flags and DrmSyncobjQueryFlagsLastSubmitted) <> 0);
  Result := CopyToRequester(Request^.Points, List.Points, QWord(List.Count) * SizeOf(QWord));
  FreeSyncObjectArray(List);
end;

function HandleTransfer(Device: PGraphicsDevice; File_: PGraphicsFile; Data: Pointer): LongInt;
var
  Request: ^TDrmSyncobjTransfer;
  Source: PGraphicsSyncObject;
  Target: PGraphicsSyncObject;
  Fence: PGraphicsFence;
begin
  Request := Data;
  Source := LookupSyncObjectHandle(File_, Request^.SrcHandle);
  Target := LookupSyncObjectHandle(File_, Request^.DstHandle);
  Result := ErrorNone;
  if (Source = nil) or (Target = nil) then
    Result := ErrorNotFound
  else
    Result := FindSyncObjectFence(Source, Request^.SrcPoint, Fence);
  if Result = ErrorNone then
  begin
    if Request^.DstPoint <> 0 then
    begin
      if not AddSyncObjectPoint(Target, Request^.DstPoint, Fence) then
        Result := ErrorInvalidArgument;
    end
    else if Fence = nil then
      SignalOne(Target)
    else
      ReplaceSyncObjectFence(Target, Fence);
    DereferenceFence(Fence);
  end;
  DereferenceSyncObject(Source);
  DereferenceSyncObject(Target);
end;

const
  Table: array[0..10] of TGraphicsIoctl = (
    (Code: DrmIoctlSyncobjCreate; Handler: @HandleCreate; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjDestroy; Handler: @HandleDestroy; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjHandleToFd; Handler: @HandleToFd; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjFdToHandle; Handler: @FdToHandle; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjWait; Handler: @HandleWait; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjReset; Handler: @HandleReset; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjSignal; Handler: @HandleSignal; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjTimelineWait; Handler: @HandleTimelineWait; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjQuery; Handler: @HandleQuery; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjTransfer; Handler: @HandleTransfer; Flags: IoctlRender),
    (Code: DrmIoctlSyncobjTimelineSignal; Handler: @HandleTimelineSignal; Flags: IoctlRender));

function SyncObjectIoctlTable: PGraphicsIoctl;
begin
  Result := @Table[0];
end;

function SyncObjectIoctlCount: LongInt;
begin
  Result := Length(Table);
end;

end.
