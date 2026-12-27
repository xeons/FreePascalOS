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
  The relay's trace ring: every control message and its answer, every
  request and completion, interrupt delivery and acknowledge, grant
  call, failure and restart of one relayed device, with the time, while
  tracing is on (drivers trace ID on; off by default).

  A ring of TraceCapacity entries: the oldest are overwritten. Each
  entry has a sequence number (counted from 0 since the relay was
  made), so a reader asks for the entries from the one after the last
  it read, and learns how many it missed. Adding takes a spin lock and
  never waits: callable up to DispatchLevel (not from an interrupt
  handler).
}
unit Relay.Trace;

{$mode objfpc}

interface

uses
  Abi.SystemCalls,
  Kernel.SpinLock;

const
  TraceCapacity = 256;

type
  TRelayTrace = record
    Lock: TSpinLock;
    IsOn: Boolean;
    { Sequence number of the next entry. }
    NextSequence: QWord;
    Entries: array[0..TraceCapacity - 1] of TAbiRelayTraceEntry;
  end;

procedure InitializeTrace(out Trace: TRelayTrace);
procedure SetTraceOn(var Trace: TRelayTrace; IsOn: Boolean);
procedure AddTraceEntry(var Trace: TRelayTrace; Kind, Detail: LongWord; RequestId: QWord; Value: Int64;
  Status: LongInt; Length: LongWord);
{ Fills Read.Entries from Read.Next on (sequence numbers, wrapping at
  32 bits for the record's field): Count, Lost and the next Next. }
procedure ReadTrace(var Trace: TRelayTrace; var Read: TAbiRelayTraceRead);

implementation

uses
  Runtime.Memory,
  Kernel.Clock,
  Kernel.PriorityLevel;

procedure InitializeTrace(out Trace: TRelayTrace);
begin
  FillMemory(@Trace, SizeOf(Trace), 0);
  InitializeSpinLock(Trace.Lock);
end;

procedure SetTraceOn(var Trace: TRelayTrace; IsOn: Boolean);
begin
  Trace.IsOn := IsOn;
end;

procedure AddTraceEntry(var Trace: TRelayTrace; Kind, Detail: LongWord; RequestId: QWord; Value: Int64;
  Status: LongInt; Length: LongWord);
var
  PreviousLevel: TPriorityLevel;
  Entry: ^TAbiRelayTraceEntry;
begin
  if not Trace.IsOn then
    Exit;
  PreviousLevel := AcquireSpinLock(Trace.Lock);
  Entry := @Trace.Entries[Trace.NextSequence mod TraceCapacity];
  Entry^.Time := ClockNanoseconds div 1000;
  Entry^.Kind := Kind;
  Entry^.Detail := Detail;
  Entry^.RequestId := RequestId;
  Entry^.Value := Value;
  Entry^.Status := Status;
  Entry^.Length := Length;
  Inc(Trace.NextSequence);
  ReleaseSpinLock(Trace.Lock, PreviousLevel);
end;

procedure ReadTrace(var Trace: TRelayTrace; var Read: TAbiRelayTraceRead);
var
  PreviousLevel: TPriorityLevel;
  First: QWord;
  Oldest: QWord;
  Wanted: QWord;
begin
  Read.Count := 0;
  Read.Lost := 0;
  PreviousLevel := AcquireSpinLock(Trace.Lock);
  if Trace.NextSequence > TraceCapacity then
    Oldest := Trace.NextSequence - TraceCapacity
  else
    Oldest := 0;
  Wanted := Read.Next;
  First := Wanted;
  if First < Oldest then
  begin
    Read.Lost := LongWord(Oldest - First);
    First := Oldest;
  end;
  while (First < Trace.NextSequence) and (Read.Count < RelayTraceReadEntries) do
  begin
    Read.Entries[Read.Count] := Trace.Entries[First mod TraceCapacity];
    Inc(Read.Count);
    Inc(First);
  end;
  Read.Next := LongWord(First);
  ReleaseSpinLock(Trace.Lock, PreviousLevel);
end;

end.
