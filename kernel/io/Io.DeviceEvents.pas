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
  The device event stream (docs/architecture/driver-framework.md, "What
  user space sees"): nodes added and removed, drivers bound, starts
  failed, waits begun and ended.

  Every event is numbered (from 1, across the boot) and goes to two
  places: the kernel's ring of the last TimelineCapacity events (the
  timeline, ControlDevicesReadEvents), and the queue of every reader
  (each open of /dev/devices) whose filter takes it. A reader's queue
  that fills up ends with one DeviceEventEventsLost record; nothing more
  is queued for it until it reads, so it knows to read the snapshot
  again rather than missing changes silently.

  Events are posted at passive level (by the device manager and the
  buses), under this unit's mutex; a reader's ready event is signalled
  while its queue holds anything.
}
unit Io.DeviceEvents;

{$mode objfpc}
{$pointermath on}

interface

uses
  Abi.SystemCalls,
  Kernel.Events;

const
  TimelineCapacity = 256;
  ReaderQueueCapacity = 128;
  { How far up the tree an event remembers its node's ancestors, for
    subtree filters. }
  EventAncestorDepth = 12;

type
  TQueuedDeviceEvent = record
    Event: TAbiDeviceEvent;
    { The node's own identifier first, then its parent's, ...; 0 past
      the root. }
    Ancestors: array[0..EventAncestorDepth - 1] of QWord;
  end;
  PQueuedDeviceEvent = ^TQueuedDeviceEvent;

  PDeviceEventReader = ^TDeviceEventReader;
  TDeviceEventReader = record
    Next: PDeviceEventReader;
    Previous: PDeviceEventReader;
    Ready: TEvent;
    Filter: TAbiDevicesEventFilter;
    Start: LongInt;
    Count: LongInt;
    { The lost record is queued; nothing more until the reader reads. }
    Overflowed: Boolean;
    Queue: array[0..ReaderQueueCapacity - 1] of TAbiDeviceEvent;
  end;

procedure InitializeDeviceEvents;

{ Posts an event of Node (a PDeviceNode; nil for none); Driver and Text
  may be nil. }
procedure PostDeviceEvent(Node: Pointer; Kind: LongWord; Driver: PChar; Text: PChar);
{ A class device's event (Io.ClassDevices): ClassDeviceId set. }
procedure PostClassDeviceEvent(Node: Pointer; Kind: LongWord; ClassDeviceId: LongWord; Text: PChar);
function LastDeviceEventSequence: QWord;

{ A reader for an open (freed by CloseDeviceEventReader); nil if memory
  is short. }
function OpenDeviceEventReader: PDeviceEventReader;
procedure CloseDeviceEventReader(Reader: PDeviceEventReader);
procedure SetDeviceEventFilter(Reader: PDeviceEventReader; constref Filter: TAbiDevicesEventFilter);
{ Moves up to Capacity events into Events; returns how many. }
function TakeDeviceEvents(Reader: PDeviceEventReader; Events: PAbiDeviceEvent; Capacity: LongInt): LongInt;

{ The timeline: events after AfterSequence into Page (Count, Lost). }
procedure ReadDeviceTimeline(var Page: TAbiDevicesEventPage);

implementation

uses
  Runtime.Memory,
  Runtime.Text,
  Kernel.Mutex,
  Kernel.Clock,
  Memory.KernelHeap,
  Io.DeviceNodes,
  Io.DeviceTrace;

var
  Lock: TMutex;
  Timeline: array[0..TimelineCapacity - 1] of TAbiDeviceEvent;
  { Timeline[(TimelineStart + I) mod TimelineCapacity] for I below
    TimelineCount, oldest first. }
  TimelineStart: LongInt;
  TimelineCount: LongInt;
  Sequence: QWord;
  Readers: PDeviceEventReader;

procedure InitializeDeviceEvents;
begin
  InitializeMutex(Lock);
  TimelineStart := 0;
  TimelineCount := 0;
  Sequence := 0;
  Readers := nil;
end;

function LastDeviceEventSequence: QWord;
begin
  Result := Sequence;
end;

function FilterTakes(constref Filter: TAbiDevicesEventFilter; constref Queued: TQueuedDeviceEvent): Boolean;
var
  Index: LongInt;
begin
  if (Filter.KindMask <> 0) and (Queued.Event.Kind < 64) and
     ((Filter.KindMask and (QWord(1) shl Queued.Event.Kind)) = 0) then
    Exit(False);
  if Filter.Subtree = 0 then
    Exit(True);
  for Index := 0 to EventAncestorDepth - 1 do
    if Queued.Ancestors[Index] = Filter.Subtree then
      Exit(True);
  Result := False;
end;

procedure QueueForReader(Reader: PDeviceEventReader; constref Event: TAbiDeviceEvent);
var
  Lost: TAbiDeviceEvent;
begin
  if Reader^.Overflowed then
    Exit;
  if Reader^.Count >= ReaderQueueCapacity - 1 then
  begin
    ZeroMemory(@Lost, SizeOf(Lost));
    Lost.Sequence := Event.Sequence;
    Lost.Time := Event.Time;
    Lost.Kind := DeviceEventEventsLost;
    CopyText(@Lost.Text[0], 'events lost: read the snapshot again', SizeOf(Lost.Text));
    Reader^.Queue[(Reader^.Start + Reader^.Count) mod ReaderQueueCapacity] := Lost;
    Inc(Reader^.Count);
    Reader^.Overflowed := True;
  end
  else
  begin
    Reader^.Queue[(Reader^.Start + Reader^.Count) mod ReaderQueueCapacity] := Event;
    Inc(Reader^.Count);
  end;
  SignalEvent(Reader^.Ready);
end;

procedure PostEvent(Node: Pointer; Kind: LongWord; ClassDeviceId: LongWord; Driver: PChar; Text: PChar);
var
  Queued: TQueuedDeviceEvent;
  Walk: PDeviceNode;
  Depth: LongInt;
  Reader: PDeviceEventReader;
begin
  if (Node <> nil) and (PDeviceNode(Node)^.TraceSlot <> 0) then
    TraceNodeEvent(Node, Kind);
  ZeroMemory(@Queued, SizeOf(Queued));
  Queued.Event.Time := UptimeMilliseconds;
  Queued.Event.Kind := Kind;
  Queued.Event.ClassDeviceId := ClassDeviceId;
  if Driver <> nil then
    CopyText(@Queued.Event.Driver[0], Driver, SizeOf(Queued.Event.Driver));
  if Text <> nil then
    CopyText(@Queued.Event.Text[0], Text, SizeOf(Queued.Event.Text));
  Walk := PDeviceNode(Node);
  if Walk <> nil then
  begin
    Queued.Event.NodeId := Walk^.Id;
    Queued.Event.State := Walk^.State;
    Queued.Event.StatusCode := Walk^.StatusCode;
  end;
  Depth := 0;
  while (Walk <> nil) and (Depth < EventAncestorDepth) do
  begin
    Queued.Ancestors[Depth] := Walk^.Id;
    Walk := Walk^.Parent;
    Inc(Depth);
  end;
  AcquireMutex(Lock);
  Inc(Sequence);
  Queued.Event.Sequence := Sequence;
  if TimelineCount < TimelineCapacity then
    Inc(TimelineCount)
  else
    TimelineStart := (TimelineStart + 1) mod TimelineCapacity;
  Timeline[(TimelineStart + TimelineCount - 1) mod TimelineCapacity] := Queued.Event;
  Reader := Readers;
  while Reader <> nil do
  begin
    if FilterTakes(Reader^.Filter, Queued) then
      QueueForReader(Reader, Queued.Event);
    Reader := Reader^.Next;
  end;
  ReleaseMutex(Lock);
end;

procedure PostDeviceEvent(Node: Pointer; Kind: LongWord; Driver: PChar; Text: PChar);
begin
  PostEvent(Node, Kind, 0, Driver, Text);
end;

procedure PostClassDeviceEvent(Node: Pointer; Kind: LongWord; ClassDeviceId: LongWord; Text: PChar);
begin
  PostEvent(Node, Kind, ClassDeviceId, nil, Text);
end;

function OpenDeviceEventReader: PDeviceEventReader;
begin
  Result := PDeviceEventReader(AllocateZeroedKernelMemory(SizeOf(TDeviceEventReader)));
  if Result = nil then
    Exit;
  InitializeEvent(Result^.Ready, EventKindNotification, False);
  AcquireMutex(Lock);
  Result^.Next := Readers;
  if Readers <> nil then
    Readers^.Previous := Result;
  Readers := Result;
  ReleaseMutex(Lock);
end;

procedure CloseDeviceEventReader(Reader: PDeviceEventReader);
begin
  if Reader = nil then
    Exit;
  AcquireMutex(Lock);
  if Reader^.Previous = nil then
    Readers := Reader^.Next
  else
    Reader^.Previous^.Next := Reader^.Next;
  if Reader^.Next <> nil then
    Reader^.Next^.Previous := Reader^.Previous;
  ReleaseMutex(Lock);
  FreeKernelMemory(Reader);
end;

procedure SetDeviceEventFilter(Reader: PDeviceEventReader; constref Filter: TAbiDevicesEventFilter);
begin
  AcquireMutex(Lock);
  Reader^.Filter := Filter;
  ReleaseMutex(Lock);
end;

function TakeDeviceEvents(Reader: PDeviceEventReader; Events: PAbiDeviceEvent; Capacity: LongInt): LongInt;
begin
  Result := 0;
  AcquireMutex(Lock);
  while (Result < Capacity) and (Reader^.Count > 0) do
  begin
    Events[Result] := Reader^.Queue[Reader^.Start];
    Reader^.Start := (Reader^.Start + 1) mod ReaderQueueCapacity;
    Dec(Reader^.Count);
    Inc(Result);
  end;
  if Reader^.Count = 0 then
  begin
    Reader^.Overflowed := False;
    ResetEvent(Reader^.Ready);
  end;
  ReleaseMutex(Lock);
end;

procedure ReadDeviceTimeline(var Page: TAbiDevicesEventPage);
var
  Index: LongInt;
  Event: PAbiDeviceEvent;
  OldestSequence: QWord;
begin
  Page.Count := 0;
  Page.Lost := 0;
  AcquireMutex(Lock);
  if TimelineCount > 0 then
  begin
    OldestSequence := Timeline[TimelineStart].Sequence;
    if Page.AfterSequence + 1 < OldestSequence then
      Page.Lost := LongWord(OldestSequence - Page.AfterSequence - 1);
  end;
  for Index := 0 to TimelineCount - 1 do
  begin
    Event := @Timeline[(TimelineStart + Index) mod TimelineCapacity];
    if Event^.Sequence <= Page.AfterSequence then
      Continue;
    if Page.Count >= DevicesEventPageSize then
      Break;
    Page.Events[Page.Count] := Event^;
    Inc(Page.Count);
  end;
  ReleaseMutex(Lock);
end;

end.
