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
  Timer slack: how long a thread's timed wait may end after its due
  time, so the clock can end several waits with one interrupt instead
  of waking the processor for each (Linux's timer slack, other systems'
  timer coalescing). Pure, checked on the host
  (tools/SchedulerPolicyTest).

  A timed wait has a soft due time (when it may end) and a hard one
  (soft + slack: when it must). A processor's clock interrupt comes at
  the earliest hard due time of its sleepers, and then ends every wait
  whose soft due time has come - the ones that could wait longer go
  along with the one that could not.

  The slack: none for kernel threads (the kernel's own timing, its self
  tests' precision) and real-time threads; for the others what their
  quality of service gives (Kernel.ThreadQos: 50 us by default, none for
  Interactive, up to 50 ms for Maintenance).
}
unit Kernel.TimerSlack;

{$mode objfpc}

interface

function TimerSlackFor(IsKernelThread, IsRealTime: Boolean; Qos: LongWord): QWord;
{ Soft + Slack, without passing never (High(QWord)). }
function LatestWakeUp(Soft, Slack: QWord): QWord;

implementation

uses
  Kernel.ThreadQos;

function TimerSlackFor(IsKernelThread, IsRealTime: Boolean; Qos: LongWord): QWord;
begin
  if IsKernelThread or IsRealTime then
    Exit(0);
  Result := QosTimerSlackNanoseconds(Qos);
end;

function LatestWakeUp(Soft, Slack: QWord): QWord;
begin
  if Soft > High(QWord) - Slack then
    Result := High(QWord)
  else
    Result := Soft + Slack;
end;

end.
