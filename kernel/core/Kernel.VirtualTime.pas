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
  Time slices by the clock, and fairness among the threads of one
  priority: the rules, pure, checked on the host
  (tools/SchedulerPolicyTest).

  * A time slice is SliceNanoseconds of measured running time, ended by
    the processor's clock interrupt set for that moment, not counted in
    100 Hz ticks.
  * Each thread has a virtual run time: the nanoseconds it ran. A
    processor's queue of a priority keeps its threads in the order of
    their virtual run times, so among equals the one that ran least
    lately goes first (an earliest-eligible order, as Linux's EEVDF and
    FreeBSD's ULE favour threads that use little of their share); each
    queue has a floor, the virtual run time of the last thread it gave
    out. A thread entering a queue is held within one slice of its
    floor: one that slept long cannot claim all the time it did not use
    (it gets at most a slice's head start), and one coming from another
    processor, whose floor counts differently, lands among the others
    rather than far behind or ahead. Priorities, boosts and priority
    classes stay on top: this orders threads of one priority only.
}
unit Kernel.VirtualTime;

{$mode objfpc}

interface

const
  DefaultSliceNanoseconds = QWord(20) * 1000 * 1000;

{ Runtime held within Slice of Floor. }
function ClampVirtualRuntime(Runtime, Floor, Slice: QWord): QWord;
{ Whether a thread's slice ending at SliceEnd is over by Now. }
function SliceHasEnded(Now, SliceEnd: QWord): Boolean;
{ Whether a thread of virtual run time Runtime goes before one of Other
  in a queue (ties keep arrival order). }
function RunsBefore(Runtime, Other: QWord): Boolean;

implementation

function ClampVirtualRuntime(Runtime, Floor, Slice: QWord): QWord;
var
  Lowest: QWord;
begin
  if Floor > Slice then
    Lowest := Floor - Slice
  else
    Lowest := 0;
  Result := Runtime;
  if Result < Lowest then
    Result := Lowest;
  if Result > Floor + Slice then
    Result := Floor + Slice;
end;

function SliceHasEnded(Now, SliceEnd: QWord): Boolean;
begin
  Result := Now >= SliceEnd;
end;

function RunsBefore(Runtime, Other: QWord): Boolean;
begin
  Result := Runtime < Other;
end;

end.
