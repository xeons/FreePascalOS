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
  The trace rings of kernel drivers' devices (driver-framework-device-
  manager.md, "The driver detail pane", Checking; drivers trace NODE
  on|off|show|capture FILE): what the framework gave the driver and what
  came back, as a flight recorder for one device at a time.

  DeviceTraceRings rings of DeviceTraceRingLength entries are static
  (nothing is allocated, so a ring is written at any priority level,
  interrupt level included: a completion). A node being traced has
  TraceSlot (1 to DeviceTraceRings). Writing takes the next sequence
  number with an atomic increment and fills that entry; its Sequence is
  stored last, after a barrier, so a reader takes only entries whose
  Sequence is the one their place should hold (an entry being rewritten
  meanwhile is left out, not shown half written). Turning a ring off
  clears the node's slot first, then waits a moment before the slot is
  free again, so a writer that read the slot just before still writes
  into the ring it meant.

  What is recorded, from the framework's own calls (Io.DeviceCounters'
  and Io.DeviceEvents' hooks), so drivers carry no trace code:
    - each request a device queue gives the driver (its function,
      offset, length, control code) and its end (status, bytes, time in
      the driver);
    - each block transfer through the queue's gate and its end;
    - each event of the node (bound, started, failed, recovery steps,
      power changes).
  Payloads are not captured: a request's buffer is the caller's, and
  copying it at interrupt level is what the ring must not do.
}
unit Io.DeviceTrace;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  PendingManagerAbi,
  Io.Manager;

{ Turns Node's ring on (On) or off; Clear empties it. Passive level.
  ErrorNoSpace when every ring is in use. }
function SetDeviceTrace(Node: Pointer; On, Clear: Boolean): LongInt;
function DeviceTraceIsOn(Node: Pointer): Boolean;

{ The hooks (any level). }
procedure TraceRequestStarted(Node: Pointer; constref Request: TIoRequest);
procedure TraceRequestFinished(Node: Pointer; constref Request: TIoRequest; Status: LongInt; Nanoseconds: QWord);
procedure TraceTransfer(Node: Pointer; Finished: Boolean; Status: LongInt; Write: Boolean; Bytes: QWord);
procedure TraceNodeEvent(Node: Pointer; Kind: LongWord);

{ DevicePartTrace. }
procedure DescribeNodeTrace(Node: Pointer; var Trace: TAbiDeviceTrace);
{ ControlDevicesAction's DeviceActionTrace (root). }
function RunTraceAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;

implementation

uses
  Runtime.Memory,
  Runtime.Atomic,
  Runtime.Text,
  Kernel.Clock,
  Kernel.Scheduler,
  Io.DeviceNodes;

type
  TTraceRing = record
    { The node it belongs to (0: free), and the sequence written last. }
    OwnerId: QWord;
    Written: Int64;
    Entries: array[0..DeviceTraceRingLength - 1] of TAbiDeviceTraceEntry;
  end;
  PTraceRing = ^TTraceRing;

var
  Rings: array[0..DeviceTraceRings - 1] of TTraceRing;
  { Rings being freed: not given out again until the pause is over. }
  Freeing: array[0..DeviceTraceRings - 1] of Boolean;

function RingOf(Node: Pointer): PTraceRing; inline;
var
  Slot: LongInt;
begin
  Result := nil;
  if Node = nil then
    Exit;
  Slot := PDeviceNode(Node)^.TraceSlot;
  if (Slot >= 1) and (Slot <= DeviceTraceRings) then
    Result := @Rings[Slot - 1];
end;

function DeviceTraceIsOn(Node: Pointer): Boolean;
begin
  Result := RingOf(Node) <> nil;
end;

function SetDeviceTrace(Node: Pointer; On, Clear: Boolean): LongInt;
var
  Index: LongInt;
  Ring: PTraceRing;
begin
  Result := ErrorNone;
  Ring := RingOf(Node);
  if Clear then
  begin
    if Ring <> nil then
    begin
      { Emptied: every entry's sequence cleared; writers go on from the
        same counter, so a reader asking After an old sequence sees only
        what comes now. }
      for Index := 0 to DeviceTraceRingLength - 1 do
        Ring^.Entries[Index].Sequence := 0;
    end;
    Exit;
  end;
  if On then
  begin
    if Ring <> nil then
      Exit;
    { A ring whose node was removed (its slot went with it) is free. }
    for Index := 0 to DeviceTraceRings - 1 do
      if (Rings[Index].OwnerId <> 0) and not Freeing[Index] and (FindDeviceNode(Rings[Index].OwnerId) = nil) then
        Rings[Index].OwnerId := 0;
    for Index := 0 to DeviceTraceRings - 1 do
      if (Rings[Index].OwnerId = 0) and not Freeing[Index] then
      begin
        Rings[Index].OwnerId := PDeviceNode(Node)^.Id;
        Rings[Index].Written := 0;
        ZeroMemory(@Rings[Index].Entries[0], SizeOf(Rings[Index].Entries));
        FullMemoryBarrier;
        PDeviceNode(Node)^.TraceSlot := Index + 1;
        Exit;
      end;
    Exit(ErrorNoSpace);
  end;
  if Ring = nil then
    Exit;
  Index := PDeviceNode(Node)^.TraceSlot - 1;
  Freeing[Index] := True;
  PDeviceNode(Node)^.TraceSlot := 0;
  FullMemoryBarrier;
  { A writer that read the slot before it was cleared finishes its
    entry in this ring, not in the next owner's. }
  SleepMilliseconds(20);
  Rings[Index].OwnerId := 0;
  Freeing[Index] := False;
end;

function NextEntry(Ring: PTraceRing; out Sequence: QWord): PAbiDeviceTraceEntry; inline;
begin
  Sequence := QWord(AtomicIncrement(Ring^.Written));
  Result := @Ring^.Entries[(Sequence - 1) mod DeviceTraceRingLength];
end;

procedure Publish(Entry: PAbiDeviceTraceEntry; Sequence: QWord); inline;
begin
  FullMemoryBarrier;
  Entry^.Sequence := Sequence;
end;

procedure TraceRequestStarted(Node: Pointer; constref Request: TIoRequest);
var
  Ring: PTraceRing;
  Entry: PAbiDeviceTraceEntry;
  Sequence: QWord;
begin
  Ring := RingOf(Node);
  if Ring = nil then
    Exit;
  Entry := NextEntry(Ring, Sequence);
  Entry^.Sequence := 0;
  Entry^.Time := ClockNanoseconds;
  Entry^.Kind := DeviceTraceRequestStarted;
  Entry^.Operation := LongWord(Ord(Request.Operation));
  Entry^.Status := 0;
  Entry^.Flags := 0;
  Entry^.Offset := Request.Offset;
  Entry^.Length := Request.Length;
  Entry^.Value := Request.ControlCode;
  Publish(Entry, Sequence);
end;

procedure TraceRequestFinished(Node: Pointer; constref Request: TIoRequest; Status: LongInt; Nanoseconds: QWord);
var
  Ring: PTraceRing;
  Entry: PAbiDeviceTraceEntry;
  Sequence: QWord;
begin
  Ring := RingOf(Node);
  if Ring = nil then
    Exit;
  Entry := NextEntry(Ring, Sequence);
  Entry^.Sequence := 0;
  Entry^.Time := ClockNanoseconds;
  Entry^.Kind := DeviceTraceRequestFinished;
  Entry^.Operation := LongWord(Ord(Request.Operation));
  Entry^.Status := Status;
  Entry^.Flags := 0;
  Entry^.Offset := Request.Offset;
  if Request.Information > 0 then
    Entry^.Length := QWord(Request.Information)
  else
    Entry^.Length := 0;
  Entry^.Value := Nanoseconds;
  Publish(Entry, Sequence);
end;

procedure TraceTransfer(Node: Pointer; Finished: Boolean; Status: LongInt; Write: Boolean; Bytes: QWord);
var
  Ring: PTraceRing;
  Entry: PAbiDeviceTraceEntry;
  Sequence: QWord;
begin
  Ring := RingOf(Node);
  if Ring = nil then
    Exit;
  Entry := NextEntry(Ring, Sequence);
  Entry^.Sequence := 0;
  Entry^.Time := ClockNanoseconds;
  if Finished then
    Entry^.Kind := DeviceTraceTransferFinished
  else
    Entry^.Kind := DeviceTraceTransferStarted;
  Entry^.Operation := 0;
  Entry^.Status := Status;
  Entry^.Flags := Ord(Write);
  Entry^.Offset := 0;
  Entry^.Length := Bytes;
  Entry^.Value := 0;
  Publish(Entry, Sequence);
end;

procedure TraceNodeEvent(Node: Pointer; Kind: LongWord);
var
  Ring: PTraceRing;
  Entry: PAbiDeviceTraceEntry;
  Sequence: QWord;
begin
  Ring := RingOf(Node);
  if Ring = nil then
    Exit;
  Entry := NextEntry(Ring, Sequence);
  Entry^.Sequence := 0;
  Entry^.Time := ClockNanoseconds;
  Entry^.Kind := DeviceTraceEvent;
  Entry^.Operation := Kind;
  Entry^.Status := 0;
  Entry^.Flags := 0;
  Entry^.Offset := 0;
  Entry^.Length := 0;
  Entry^.Value := 0;
  Publish(Entry, Sequence);
end;

procedure DescribeNodeTrace(Node: Pointer; var Trace: TAbiDeviceTrace);
var
  Ring: PTraceRing;
  Written, First, Sequence: QWord;
  Entry: TAbiDeviceTraceEntry;
  Count: LongWord;
begin
  Trace.Enabled := 0;
  Trace.Count := 0;
  Trace.More := 0;
  Trace.Written := 0;
  Ring := RingOf(Node);
  if Ring = nil then
    Exit;
  Trace.Enabled := 1;
  Written := QWord(Ring^.Written);
  Trace.Written := Written;
  First := Trace.After + 1;
  if (Written > DeviceTraceRingLength) and (First <= Written - DeviceTraceRingLength) then
    First := Written - DeviceTraceRingLength + 1;
  Count := 0;
  Sequence := First;
  while (Sequence <= Written) and (Count < DeviceTraceEntriesPerPart) do
  begin
    Entry := Ring^.Entries[(Sequence - 1) mod DeviceTraceRingLength];
    FullMemoryBarrier;
    { Only a whole entry of its place's sequence: a writer clears the
      sequence before it fills the entry, so one being written now or
      rewritten by a later turn of the ring while it was copied is left
      out. }
    if (Entry.Sequence = Sequence) and (Ring^.Entries[(Sequence - 1) mod DeviceTraceRingLength].Sequence = Sequence) then
    begin
      Trace.Entries[Count] := Entry;
      Inc(Count);
    end;
    Inc(Sequence);
  end;
  Trace.Count := Count;
  { After the last looked at (an entry left out included), so the next
    part goes on from there. }
  Trace.After := Sequence - 1;
  if Sequence <= Written then
    Trace.More := 1;
end;

function RunTraceAction(var Action: TAbiDeviceAction; Administrator: Boolean): LongInt;
var
  Node: PDeviceNode;
begin
  Action.Done := 0;
  Action.Reason[0] := #0;
  Action.Severity := DeviceImpactNone;
  Action.AffectedCount := 0;
  Action.UserCount := 0;
  if Action.Count > 2 then
    Exit(ErrorInvalidArgument);
  if not Administrator then
    Exit(ErrorNotPermitted);
  Node := FindDeviceNode(Action.NodeId);
  if Node = nil then
    Exit(ErrorNotFound);
  Result := SetDeviceTrace(Node, Action.Count = 1, Action.Count = 2);
  if Result = ErrorNoSpace then
    CopyText(@Action.Reason[0], 'every trace ring is in use: turn one off first', SizeOf(Action.Reason))
  else if Result = ErrorNone then
  begin
    Action.Done := 1;
    if DeviceTraceIsOn(Node) then
      CopyText(@Action.Reason[0], 'its trace ring is on', SizeOf(Action.Reason))
    else
      CopyText(@Action.Reason[0], 'its trace ring is off', SizeOf(Action.Reason));
  end;
end;

end.
